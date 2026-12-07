#requires -Version 7.0
[CmdletBinding()]
param(
    # .NET Framework 4.7.2 / 4.8 / 4.8.1，或 .NET 5 及以上的 -windows TFM（可带平台版本）。
    # 省略时按 -AssemblyPath 的 TargetFrameworkAttribute 推断，没有业务程序集时为 net8.0-windows。
    [ValidatePattern('^(net472|net48|net481|net([5-9]|[1-9][0-9])\.0(-windows([0-9]+(\.[0-9]+){1,3})?)?)$')]
    [string]$TargetFramework,
    [ValidateSet('wpf', 'avalonia', 'winforms', 'gpui')][string]$Stack = 'wpf',
    # 省略时按 -AssemblyPath 的 PE 头推断：存在仅 x86 / x64 的程序集就跟随它，否则 AnyCPU。
    [ValidateSet('AnyCPU', 'x86', 'x64', 'ARM64')]
    [string]$Platform,
    [string]$WorkDir,
    [string[]]$AssemblyPath = @(),
    # 以下参数写入 harness.json，可免改 ViewFactory.cs；之后直接编辑 harness.json 无需重新构建。
    [string]$ViewType,
    [string]$Xaml,
    [string]$DataContextType,
    # 无参静态工厂方法 "Namespace.Type.Method"，与 -DataContextType 二选一。
    [string]$DataContextFactory,
    [string[]]$ResourceDictionary = @(),
    # 用这个文件替换生成工程中的 ViewFactory.cs（或 GPUI 的 view_factory.rs）。
    [string]$FactoryFile,
    # Rust / GPUI 宿主参数：业务 Cargo.toml 路径、package 名称、视图工厂函数路径、可选 AssetSource 表达式与 Cargo features。
    [string]$CargoManifest,
    [string]$Package,
    [string]$ViewFactory,
    [string]$AssetsFactory,
    [string[]]$Features = @(),
    [switch]$NoDefaultFeatures,
    # 交互步骤：JSON 数组字符串或文件路径（见 docs/design/interaction-steps.md），写入 harness.json，改动无需重新构建。
    [string]$Steps,
    # 某步失败后继续执行其余步骤（默认停止）。
    [switch]$ContinueOnError,
    # live：保持动画原样；settle：每次截图前把事件触发器启动的 Storyboard 跳到结束状态。
    [ValidateSet('live', 'settle')][string]$Animations = 'live',
    # 只推断并返回 TargetFramework / Platform，不生成工程（render.ps1 用来判断缓存宿主是否需要重新生成）。
    [switch]$InferOnly
)
$ErrorActionPreference = 'Stop'
# 能力门禁与渲染器同源（Stack.ps1 的能力表）：生成工程前就拒绝，避免生成一个注定失败的宿主。
if (-not (Get-Command Get-AgentRenderStackProfile -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'Stack.ps1') }
$profile = Get-AgentRenderStackProfile $Stack
$ResourceDictionary = @(Assert-AgentRenderStackInputs -Profile $profile -ViewType $ViewType -Xaml $Xaml `
    -DataContextType $DataContextType -DataContextFactory $DataContextFactory `
    -ResourceDictionary $ResourceDictionary -TargetFramework $TargetFramework)
. (Join-Path $PSScriptRoot 'Steps.ps1')
$normalizedSteps = @(ConvertTo-HarnessSteps $Steps $FactoryFile $Stack) # 先校验（含 custom 步骤的工厂实现检查），写法有误时在生成工程前报错
# ProviderPath：UNC 路径（\\server\share）的 .Path 带 PowerShell 提供程序前缀，.NET API 无法使用。
if ($FactoryFile) { $FactoryFile = (Resolve-Path -LiteralPath $FactoryFile).ProviderPath }
if ($Xaml) { $Xaml = (Resolve-Path -LiteralPath $Xaml).ProviderPath }

# 通过统一宿主工具链 seam（HostToolchain.ps1）执行推断与工程生成（dotnet / cargo 对等）。
. (Join-Path $PSScriptRoot 'HostToolchain.ps1')
$plan = Get-HostToolchainPlan -Profile $profile -AssemblyPath $AssemblyPath -TargetFramework $TargetFramework `
    -Platform $Platform -FactoryFile $FactoryFile -CargoManifest $CargoManifest -Package $Package `
    -ViewFactory $ViewFactory -AssetsFactory $AssetsFactory -Features $Features -NoDefaultFeatures ([bool]$NoDefaultFeatures)
if ($InferOnly) { return $plan.InferSummary }

if (-not $WorkDir) {
    $WorkDir = Join-Path ([IO.Path]::GetTempPath()) ('agent-render-' + [guid]::NewGuid().ToString('N'))
}
# 相对路径按 PowerShell 当前位置解析（[IO.Path]::GetFullPath 用的是进程工作目录，Set-Location 不会改变它）。
$WorkDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($WorkDir)
if (Test-Path -LiteralPath $WorkDir) { throw "拒绝覆盖已有目录：$WorkDir" }

New-HostToolchainHarness -WorkDir $WorkDir -Plan $plan -Profile $profile -AssemblyPath $AssemblyPath `
    -ViewType $ViewType -Xaml $Xaml -DataContextType $DataContextType -DataContextFactory $DataContextFactory `
    -ResourceDictionary $ResourceDictionary -FactoryFile $FactoryFile -ViewFactory $ViewFactory `
    -AssetsFactory $AssetsFactory -Steps $normalizedSteps -ContinueOnError $ContinueOnError -Animations $Animations
