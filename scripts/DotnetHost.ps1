#requires -Version 7.0
# .NET（WPF / Avalonia / WinForms）宿主工具链 adapter：推断、生成、缓存同步与构建定位。

function Get-DotnetHostPlan {
    param(
        [Parameter(Mandatory)]$Profile,
        [string[]]$AssemblyPath = @(),
        [string]$TargetFramework,
        [string]$Platform,
        [string]$FactoryFile
    )
    $stack = $Profile.Stack
    $avaloniaVersion = $null
    if ($stack -eq 'avalonia') {
        if (-not (Get-Command Get-AvaloniaHostInfo -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'Stack.ps1') }
        $inferred = Get-AvaloniaHostInfo $AssemblyPath $TargetFramework $Platform
        $tf = $inferred.TargetFramework
        $plat = $inferred.Platform
        $avaloniaVersion = $inferred.AvaloniaVersion
    }
    else {
        if (-not (Get-Command Get-HostFrameworks -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'HostFrameworks.ps1') }
        $inferred = Get-HostFrameworks $AssemblyPath $TargetFramework $Platform
        $tf = $inferred.TargetFramework
        $plat = $inferred.Platform
    }
    $assetDirs = @((Join-Path $PSScriptRoot "..\assets\$($Profile.HostDir)"), (Join-Path $PSScriptRoot '..\assets\shared')) |
        ForEach-Object { [IO.Path]::GetFullPath($_) }
    $hostInfo = [pscustomobject]@{
        TargetFramework = $tf
        Platform = $plat
        AvaloniaVersion = $avaloniaVersion
    }
    [pscustomobject]@{
        BuildSystem = 'dotnet'
        Stack = $stack
        ProjectMarker = 'RenderHarness.csproj'
        AssetDirs = $assetDirs
        CacheKeyParts = @("tfm=$tf", "platform=$plat", "avalonia=$avaloniaVersion", "factory=$FactoryFile")
        InputPaths = @($AssemblyPath)
        HostInfo = $hostInfo
        InferSummary = $hostInfo
    }
}

function New-DotnetHarness {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)]$Profile,
        [string[]]$AssemblyPath = @(),
        [string]$ViewType,
        [string]$Xaml,
        [string]$DataContextType,
        [string]$DataContextFactory,
        [string[]]$ResourceDictionary = @(),
        [string]$FactoryFile,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations = 'live'
    )
    $stack = $Profile.Stack
    $targetFramework = $Plan.HostInfo.TargetFramework
    $platform = $Plan.HostInfo.Platform
    $avaloniaVersion = $Plan.HostInfo.AvaloniaVersion
    $isFramework = $stack -in 'wpf', 'winforms' -and $targetFramework -like 'net4*'

    $targets = foreach ($assembly in $AssemblyPath) {
        $resolved = (Resolve-Path -LiteralPath $assembly).ProviderPath
        if ([IO.Path]::GetExtension($resolved) -notin '.dll', '.exe') { throw "需要 DLL / EXE 引用：$resolved" }
        [pscustomobject]@{ Path = $resolved; Name = [Security.SecurityElement]::Escape([IO.Path]::GetFileNameWithoutExtension($resolved)) }
    }
    $references = foreach ($target in $targets) {
        $resolved = $target.Path
        $name = [Security.SecurityElement]::Escape([IO.Path]::GetFileNameWithoutExtension($resolved))
        $hint = [Security.SecurityElement]::Escape($resolved)
        "    <Reference Include=`"$name`"><HintPath>$hint</HintPath><Private>true</Private></Reference>"
    }
    $isAvalonia = $stack -eq 'avalonia'
    $packageReferences = if ($isAvalonia) {
        (@('Avalonia', 'Avalonia.Markup.Xaml.Loader', 'Avalonia.Themes.Fluent', 'Avalonia.Headless', 'Avalonia.Skia', 'Avalonia.Fonts.Inter') |
            ForEach-Object { "    <PackageReference Include=`"$_`" Version=`"$avaloniaVersion`" />" }) -join [Environment]::NewLine
    } else { '' }
    $project = @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>$targetFramework</TargetFramework>
    $(if ($stack -eq 'winforms') { '<UseWindowsForms>true</UseWindowsForms>' } elseif (-not $isAvalonia) { '<UseWPF>true</UseWPF>' })
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
    <LangVersion>latest</LangVersion>
    <PlatformTarget>$platform</PlatformTarget>
    <!-- .NET Framework 直接运行 RenderHarness.exe；.NET 在固定位数时用 apphost 选对应架构的运行时，否则 dotnet RenderHarness.dll -->
    <UseAppHost>$(if ($isFramework -or $platform -ne 'AnyCPU') { 'true' } else { 'false' })</UseAppHost>
    <RollForward>Major</RollForward>
    <EnableDefaultPageItems>false</EnableDefaultPageItems>
    <DefaultItemExcludes>`$(DefaultItemExcludes);out/**;render-*/**;matrix-*/**</DefaultItemExcludes>
  </PropertyGroup>
  <ItemGroup>
$($references -join [Environment]::NewLine)$(if ($isFramework) { [Environment]::NewLine + '    <Reference Include="System.Runtime.Serialization" />' })
$packageReferences
  </ItemGroup>
</Project>
"@
    $utf8 = [Text.UTF8Encoding]::new($false)
    $null = New-Item -ItemType Directory -Path $WorkDir
    [IO.File]::WriteAllText((Join-Path $WorkDir 'RenderHarness.csproj'), $project, $utf8)
    # 截断向上查找，避免 WorkDir 位于业务仓库内时继承其构建配置与集中包管理。
    $isolation = '<Project><!-- 隔离上层目录的 MSBuild 配置 --></Project>'
    foreach ($file in 'Directory.Build.props', 'Directory.Build.targets') {
        [IO.File]::WriteAllText((Join-Path $WorkDir $file), $isolation, $utf8)
    }
    [IO.File]::WriteAllText((Join-Path $WorkDir 'Directory.Packages.props'),
        '<Project><PropertyGroup><ManagePackageVersionsCentrally>false</ManagePackageVersionsCentrally></PropertyGroup></Project>', $utf8)
    [IO.File]::WriteAllText((Join-Path $WorkDir 'global.json'), '{}', $utf8)
    if ($isFramework) {
        [IO.File]::WriteAllText((Join-Path $WorkDir 'App.config'), @"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <startup>
    <supportedRuntime version="v4.0" />
  </startup>
  <runtime>
    <!-- 业务程序集可能位于网络盘或被标记为「来自网络」的目录，不打开时 .NET Framework 直接拒绝加载。 -->
    <loadFromRemoteSources enabled="true" />
  </runtime>
</configuration>
"@, $utf8)
    }
    $configPath = Join-Path $WorkDir 'harness.json'
    . (Join-Path $PSScriptRoot 'HarnessConfig.ps1')
    Write-HarnessConfig -Path $configPath -Stack $stack -ViewType $ViewType -Xaml $Xaml -DataContextType $DataContextType `
        -DataContextFactory $DataContextFactory -ResourceDictionary $ResourceDictionary -AssemblyPath @($targets | ForEach-Object { $_.Path }) `
        -Steps $Steps -ContinueOnError $ContinueOnError -Animations $Animations
    $hostDir = '..\assets\' + $Profile.HostDir
    foreach ($dir in @($hostDir, '..\assets\shared')) {
        Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot $dir) -Filter '*.cs' | Copy-Item -Destination $WorkDir
    }
    if ($FactoryFile) { Copy-Item -LiteralPath $FactoryFile -Destination (Join-Path $WorkDir 'ViewFactory.cs') -Force }
    [pscustomobject]@{
        WorkDir = $WorkDir; ProjectPath = Join-Path $WorkDir 'RenderHarness.csproj'; ConfigPath = $configPath
        TargetFramework = $targetFramework; Platform = $platform
    }
}

function Sync-DotnetCachedHarness {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)][string]$StampPath,
        [string[]]$AssemblyPath = @(),
        [string]$ViewType,
        [string]$Xaml,
        [string]$DataContextType,
        [string]$DataContextFactory,
        [string[]]$ResourceDictionary = @(),
        [string]$FactoryFile,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations = 'live'
    )
    $stack = $Plan.Stack
    $hostInfo = $Plan.HostInfo
    $factorySource = if ($FactoryFile) { $FactoryFile } else { Join-Path $PSScriptRoot "..\assets\$stack\ViewFactory.cs" }
    $stamps = Get-WpfRenderBuildStamps $AssemblyPath $factorySource
    $projectPath = Join-Path $WorkDir 'RenderHarness.csproj'
    $noBuild = $false
    if (Test-Path -LiteralPath $projectPath) {
        $cache = if (Test-Path -LiteralPath $StampPath) { try { Get-Content -LiteralPath $StampPath -Raw | ConvertFrom-Json } catch { $null } }
        $noBuild = [bool]($cache -and $cache.built -and ((@($cache.stamps) -join "`n") -eq ($stamps -join "`n")))
        if (-not $noBuild) {
            $current = ([xml](Get-Content -LiteralPath $projectPath -Raw)).Project.PropertyGroup
            $avaloniaStale = $stack -eq 'avalonia' -and $hostInfo.AvaloniaVersion -and
                -not (Select-String -LiteralPath $projectPath -SimpleMatch "Include=`"Avalonia`" Version=`"$($hostInfo.AvaloniaVersion)`"" -Quiet)
            if ("$($current.TargetFramework)".Trim() -ne $hostInfo.TargetFramework -or "$($current.PlatformTarget)".Trim() -ne $hostInfo.Platform -or $avaloniaStale) {
                Remove-Item -LiteralPath $WorkDir -Recurse -Force
            }
        }
    }
    if (Test-Path -LiteralPath $projectPath) {
        . (Join-Path $PSScriptRoot 'HarnessConfig.ps1')
        Write-HarnessConfig -Path (Join-Path $WorkDir 'harness.json') -Stack $stack -ViewType $ViewType -Xaml $Xaml `
            -DataContextType $DataContextType -DataContextFactory $DataContextFactory -ResourceDictionary $ResourceDictionary `
            -AssemblyPath $AssemblyPath -Steps $Steps -ContinueOnError $ContinueOnError -Animations $Animations
        Copy-Item -LiteralPath $factorySource -Destination (Join-Path $WorkDir 'ViewFactory.cs') -Force
        return [pscustomobject]@{ NeedsGenerate = $false; NoBuild = $noBuild; Stamps = $stamps }
    }
    [pscustomobject]@{ NeedsGenerate = $true; NoBuild = $false; Stamps = $stamps }
}

function Invoke-DotnetBuild {
    param(
        [Parameter(Mandatory)][string]$HarnessDir,
        [Parameter(Mandatory)][string]$OutDir,
        [switch]$NoBuild
    )
    $projectPath = Join-Path $HarnessDir 'RenderHarness.csproj'
    $binDir = Join-Path $HarnessDir 'out'
    if (-not $NoBuild) {
        if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
            return [pscustomobject]@{ Ok = $false; Stage = 'build'; ErrorMessage = '找不到 dotnet：需要安装 .NET 8 或更高版本的 SDK，并确保 dotnet 在 PATH 中。' }
        }
        Push-Location -LiteralPath $HarnessDir
        try { & dotnet build $projectPath -c Debug --nologo -o $binDir *> (Join-Path $OutDir 'build.log'); $buildCode = $LASTEXITCODE }
        finally { Pop-Location }
        if ($buildCode -ne 0) {
            return [pscustomobject]@{ Ok = $false; Stage = 'build'; ErrorMessage = $null }
        }
    }
    $properties = ([xml](Get-Content -LiteralPath $projectPath -Raw)).Project.PropertyGroup
    $useAppHost = "$($properties.TargetFramework)" -like 'net4*' -or "$($properties.UseAppHost)".Trim() -eq 'true'
    $entry = Join-Path $binDir ($(if ($useAppHost) { 'RenderHarness.exe' } else { 'RenderHarness.dll' }))
    if (-not (Test-Path -LiteralPath $entry)) {
        $legacy = Get-ChildItem -LiteralPath (Join-Path $HarnessDir 'bin\Debug') -Filter ([IO.Path]::GetFileName($entry)) -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $legacy) {
            return [pscustomobject]@{ Ok = $false; Stage = 'locate'; ErrorMessage = "渲染程序集不存在：$entry（使用了 -NoBuild 但尚未构建？）" }
        }
        $entry = $legacy.FullName
    }
    [pscustomobject]@{ Ok = $true; Entry = $entry; UseAppHost = $useAppHost }
}
