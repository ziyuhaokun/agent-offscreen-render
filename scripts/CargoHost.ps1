#requires -Version 7.0
# Rust / GPUI 宿主探测、Cargo 工程生成与工具链解析。

function Resolve-CargoCommand {
    $cmd = Get-Command cargo -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @()
    if ($env:CARGO_HOME) { $candidates += Join-Path $env:CARGO_HOME 'bin\cargo.exe' }
    if ($env:USERPROFILE) { $candidates += Join-Path $env:USERPROFILE '.cargo\bin\cargo.exe' }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}

# 读取业务 Cargo.toml 元数据，校验目标 package 存在 lib 目标，并返回生成宿主所需信息。
function Get-CargoHostInfo([string]$CargoManifest, [string]$Package, [string[]]$Features = @(), [bool]$NoDefaultFeatures = $false) {
    $cargo = Resolve-CargoCommand
    if (-not $cargo) {
        throw '找不到 cargo：需要安装 Rust 工具链并确保 cargo 在 PATH（或 CARGO_HOME\bin）中。'
    }
    if (-not $CargoManifest) {
        # 无业务工程时渲染内置 GPUI 样例，共享固定 target 目录避免重复编译 gpui。
        $sharedTarget = Join-Path ([IO.Path]::GetTempPath()) 'agent-render-gpui-target'
        return [pscustomobject]@{
            ManifestPath = $null; WorkspaceRoot = $null; PackageName = $null; LibName = $null
            PackageDir = $null; LockPath = $null; TargetDir = $sharedTarget
            Features = @($Features); NoDefaultFeatures = $NoDefaultFeatures; GpuiVersion = '0.2.2'
        }
    }

    $resolved = (Resolve-Path -LiteralPath $CargoManifest).ProviderPath
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        $resolved = Join-Path $resolved 'Cargo.toml'
    }
    if (-not (Test-Path -LiteralPath $resolved)) { throw "找不到 Cargo.toml：$resolved" }

    $metaRaw = & $cargo metadata --no-deps --format-version 1 --manifest-path $resolved 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "cargo metadata 失败（$resolved）：`n$(($metaRaw | Select-Object -Last 20) -join "`n")"
    }
    $meta = ($metaRaw | Where-Object { $_ -is [string] }) -join "`n" | ConvertFrom-Json
    $workspaceRoot = [IO.Path]::GetFullPath($meta.workspace_root)
    $packages = @($meta.packages)
    if ($packages.Count -eq 0) { throw "在 $resolved 中没有找到任何 Cargo package。" }

    $selected = $null
    if ($Package) {
        $selected = $packages | Where-Object { $_.name -eq $Package } | Select-Object -First 1
        if (-not $selected) {
            $names = ($packages | ForEach-Object name) -join ', '
            throw "在 $resolved 中找不到 package '$Package'。可用：$names"
        }
    }
    elseif ($packages.Count -eq 1) {
        $selected = $packages[0]
    }
    else {
        $names = ($packages | ForEach-Object name) -join ', '
        throw "$resolved 是多 crate workspace，请用 -Package（或预设 package 字段）指定视图所在 crate。可用：$names"
    }

    $libTarget = @($selected.targets | Where-Object { $_.kind -contains 'lib' -or $_.kind -contains 'rlib' }) | Select-Object -First 1
    if (-not $libTarget) {
        throw "crate '$($selected.name)' 没有 lib 目标（只有 bin 目标），外部渲染宿主无法链接。请拆出 src/lib.rs（例如把视图层拆成独立的 UI crate）。"
    }

    $gpuiDep = @($selected.dependencies | Where-Object { $_.name -eq 'gpui' }) | Select-Object -First 1
    $lockPath = Join-Path $workspaceRoot 'Cargo.lock'
    if (-not (Test-Path -LiteralPath $lockPath)) { $lockPath = $null }

    # 复用业务 workspace 的 target 目录，避免每次都从零编译 gpui / 依赖。
    $targetDir = if ($meta.target_directory) { [IO.Path]::GetFullPath($meta.target_directory) } else { Join-Path $workspaceRoot 'target' }

    [pscustomobject]@{
        ManifestPath = $resolved
        WorkspaceRoot = $workspaceRoot
        PackageName = $selected.name
        LibName = $libTarget.name.Replace('-', '_')
        PackageDir = Split-Path -Parent $selected.manifest_path
        LockPath = $lockPath
        TargetDir = $targetDir
        Features = @($Features)
        NoDefaultFeatures = $NoDefaultFeatures
        GpuiVersion = if ($gpuiDep) { $gpuiDep.req } else { '0.2.2' }
    }
}

function ConvertTo-TomlPath([string]$Path) {
    $Path.Replace('\', '/')
}

# 生成独立的 Cargo 宿主工程（位于 WorkDir，不修改业务仓库）。
function New-CargoHarness {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)]$HostInfo,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        [string]$FactoryFile,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations = 'live'
    )
    $utf8 = [Text.UTF8Encoding]::new($false)
    $runtimeDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\assets\gpui\agent-render-gpui'))
    if (-not (Test-Path -LiteralPath (Join-Path $runtimeDir 'Cargo.toml'))) {
        throw "找不到 GPUI 宿主运行时 crate：$runtimeDir"
    }

    $null = New-Item -ItemType Directory -Path (Join-Path $WorkDir 'src') -Force

    $deps = [Collections.Generic.List[string]]::new()
    $deps.Add("agent-render-gpui = { path = `"$(ConvertTo-TomlPath $runtimeDir)`" }")
    $deps.Add('gpui = "0.2.2"')
    if ($HostInfo.PackageName -and $HostInfo.PackageDir) {
        $featList = @($HostInfo.Features | Where-Object { $_ } | ForEach-Object { "`"$_`"" }) -join ', '
        $extras = [Collections.Generic.List[string]]::new()
        if ($HostInfo.NoDefaultFeatures) { $extras.Add('default-features = false') }
        if ($featList) { $extras.Add("features = [$featList]") }
        $extraClause = if ($extras.Count -gt 0) { ', ' + ($extras -join ', ') } else { '' }
        $deps.Add("$($HostInfo.PackageName) = { path = `"$(ConvertTo-TomlPath $HostInfo.PackageDir)`"$extraClause }")
    }

    $cargoToml = @"
[workspace]

[package]
name = "render-harness"
version = "0.1.0"
edition = "2021"
publish = false

[[bin]]
name = "render-harness"
path = "src/main.rs"

[dependencies]
$($deps -join [Environment]::NewLine)
"@
    [IO.File]::WriteAllText((Join-Path $WorkDir 'Cargo.toml'), $cargoToml, $utf8)

    # GPUI debug 元素树较深，Windows MSVC 默认 1 MiB 栈容易溢出；预留 8 MiB（与 Zed/GPUI 默认一致）。
    $buildRs = @"
fn main() {
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let target_env = std::env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();
    if target_os == "windows" && target_env == "msvc" {
        println!("cargo:rustc-link-arg-bins=/STACK:8388608");
    }
}
"@
    [IO.File]::WriteAllText((Join-Path $WorkDir 'build.rs'), $buildRs, $utf8)

    if ($HostInfo.LockPath -and (Test-Path -LiteralPath $HostInfo.LockPath)) {
        Copy-Item -LiteralPath $HostInfo.LockPath -Destination (Join-Path $WorkDir 'Cargo.lock') -Force
    }

    $useCustomFactoryFile = [bool]$FactoryFile -or (-not $ViewFactory)
    $hasStepHandler = $false
    if ($useCustomFactoryFile) {
        if (-not (Get-Command Get-AgentRenderStackProfile -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'Stack.ps1') }
        $gpuiProfile = Get-AgentRenderStackProfile 'gpui'
        $srcFactory = if ($FactoryFile) { $FactoryFile } else { Join-Path $PSScriptRoot "..\assets\$($gpuiProfile.HostDir)\$($gpuiProfile.DefaultFactoryFile)" }
        Copy-Item -LiteralPath $srcFactory -Destination (Join-Path $WorkDir 'src\view_factory.rs') -Force
        $hasStepHandler = $gpuiProfile.CustomStepSymbolPattern -and ((Get-Content -LiteralPath $srcFactory -Raw) -match $gpuiProfile.CustomStepSymbolPattern)
    }

    $factoryExpr = if ($useCustomFactoryFile) { 'view_factory::create' } else { $ViewFactory }
    $modLine = if ($useCustomFactoryFile) { "mod view_factory;`n`n" } else { '' }
    $runCall = if ($AssetsFactory -and $hasStepHandler) {
        "agent_render_gpui::run_with_assets_and_steps($AssetsFactory, $factoryExpr, view_factory::run_step)"
    }
    elseif ($AssetsFactory) {
        "agent_render_gpui::run_with_assets($AssetsFactory, $factoryExpr)"
    }
    elseif ($hasStepHandler) {
        "agent_render_gpui::run_with_steps($factoryExpr, view_factory::run_step)"
    }
    else {
        "agent_render_gpui::run($factoryExpr)"
    }
    $mainRs = @"
${modLine}fn main() {
    $runCall;
}
"@
    [IO.File]::WriteAllText((Join-Path $WorkDir 'src\main.rs'), $mainRs, $utf8)

    $configPath = Join-Path $WorkDir 'harness.json'
    . (Join-Path $PSScriptRoot 'HarnessConfig.ps1')
    Write-HarnessConfig -Path $configPath -Stack 'gpui' -CargoManifest $HostInfo.ManifestPath -Package $HostInfo.PackageName `
        -ViewFactory $ViewFactory -AssetsFactory $AssetsFactory -Features $HostInfo.Features -TargetDir $HostInfo.TargetDir `
        -Steps $Steps -ContinueOnError $ContinueOnError -Animations $Animations

    [pscustomobject]@{
        WorkDir = $WorkDir
        ProjectPath = Join-Path $WorkDir 'Cargo.toml'
        ConfigPath = $configPath
        TargetFramework = 'rust'
        Platform = 'x64'
        TargetDir = $HostInfo.TargetDir
    }
}

function Get-CargoHostPlan {
    param(
        [Parameter(Mandatory)]$Profile,
        [string]$CargoManifest,
        [string]$Package,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        [string[]]$Features = @(),
        [bool]$NoDefaultFeatures = $false,
        [string]$FactoryFile
    )
    $cargoInfo = Get-CargoHostInfo $CargoManifest $Package $Features $NoDefaultFeatures
    $assetDirs = @([IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\assets\$($Profile.HostDir)")))
    $keyParts = @(
        "toolchain=cargo",
        "pkg=$($cargoInfo.PackageName)",
        "vf=$ViewFactory",
        "af=$AssetsFactory",
        "feat=$($Features -join ',')",
        "ndef=$NoDefaultFeatures",
        "gpui=$($cargoInfo.GpuiVersion)",
        "factory=$FactoryFile"
    )
    $inputs = @(if ($cargoInfo.ManifestPath) { $cargoInfo.ManifestPath } else { @() })
    [pscustomobject]@{
        BuildSystem = 'cargo'
        Stack = $Profile.Stack
        ProjectMarker = 'Cargo.toml'
        AssetDirs = $assetDirs
        CacheKeyParts = $keyParts
        InputPaths = $inputs
        HostInfo = $cargoInfo
        InferSummary = [pscustomobject]@{
            TargetFramework = 'rust'; Platform = 'x64'; AvaloniaVersion = $null
            TargetDir = $cargoInfo.TargetDir; PackageName = $cargoInfo.PackageName
        }
    }
}

function Sync-CargoCachedHarness {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][string]$WorkDir,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        [string]$FactoryFile,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations = 'live'
    )
    $cargoInfo = $Plan.HostInfo
    $cargoTomlPath = Join-Path $WorkDir 'Cargo.toml'
    if (Test-Path -LiteralPath $cargoTomlPath) {
        . (Join-Path $PSScriptRoot 'HarnessConfig.ps1')
        Write-HarnessConfig -Path (Join-Path $WorkDir 'harness.json') -Stack $Plan.Stack -CargoManifest $cargoInfo.ManifestPath `
            -Package $cargoInfo.PackageName -ViewFactory $ViewFactory -AssetsFactory $AssetsFactory -Features $cargoInfo.Features `
            -TargetDir $cargoInfo.TargetDir -Steps $Steps -ContinueOnError $ContinueOnError -Animations $Animations
        if ($cargoInfo.LockPath -and (Test-Path -LiteralPath $cargoInfo.LockPath)) {
            Copy-Item -LiteralPath $cargoInfo.LockPath -Destination (Join-Path $WorkDir 'Cargo.lock') -Force
        }
        if ($FactoryFile) {
            Copy-Item -LiteralPath $FactoryFile -Destination (Join-Path $WorkDir 'src\view_factory.rs') -Force
        }
        # Cargo 自带精确增量编译：每次让 cargo build 检查 .rs 变更，未改动时不到 1 秒；多组合矩阵仅首次构建。
        return [pscustomobject]@{ NeedsGenerate = $false; NoBuild = $false; Stamps = @() }
    }
    [pscustomobject]@{ NeedsGenerate = $true; NoBuild = $false; Stamps = @() }
}

function Invoke-CargoBuild {
    param(
        [Parameter(Mandatory)][string]$HarnessDir,
        [Parameter(Mandatory)][string]$OutDir,
        [switch]$NoBuild
    )
    $cargoToml = Join-Path $HarnessDir 'Cargo.toml'
    $cargo = Resolve-CargoCommand
    $harnessCfg = if (Test-Path -LiteralPath (Join-Path $HarnessDir 'harness.json')) {
        Get-Content -LiteralPath (Join-Path $HarnessDir 'harness.json') -Raw | ConvertFrom-Json
    } else { $null }
    $targetDir = if ($harnessCfg -and $harnessCfg.targetDir) { "$($harnessCfg.targetDir)" } else { Join-Path $HarnessDir 'target' }
    if (-not $NoBuild) {
        if (-not $cargo) {
            return [pscustomobject]@{ Ok = $false; Stage = 'build'; ErrorMessage = '找不到 cargo：需要安装 Rust 工具链并确保 cargo 在 PATH 中。' }
        }
        $prevTarget = $env:CARGO_TARGET_DIR
        $env:CARGO_TARGET_DIR = $targetDir
        Push-Location -LiteralPath $HarnessDir
        try { & $cargo build --manifest-path $cargoToml --message-format=short *> (Join-Path $OutDir 'build.log'); $buildCode = $LASTEXITCODE }
        finally {
            Pop-Location
            if ($null -eq $prevTarget) { Remove-Item Env:CARGO_TARGET_DIR -ErrorAction SilentlyContinue } else { $env:CARGO_TARGET_DIR = $prevTarget }
        }
        if ($buildCode -ne 0) {
            return [pscustomobject]@{ Ok = $false; Stage = 'build'; ErrorMessage = $null }
        }
    }
    $entry = Join-Path $targetDir 'debug\render-harness.exe'
    if (-not (Test-Path -LiteralPath $entry)) {
        return [pscustomobject]@{ Ok = $false; Stage = 'locate'; ErrorMessage = "GPUI 渲染可执行文件不存在：$entry（使用了 -NoBuild 但尚未构建？）" }
    }
    [pscustomobject]@{ Ok = $true; Entry = $entry; UseAppHost = $true }
}
