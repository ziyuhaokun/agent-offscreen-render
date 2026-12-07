#requires -Version 7.0
# 技术栈判定与 Avalonia 宿主推断的单一 module。
# 判定：显式 -Stack 优先；未指定时按程序集的 AssemblyRef 识别 Avalonia / WPF / WinForms，
# Avalonia 与 WPF 同时出现则报错（WPF 程序常顺带引用 WinForms，保持旧行为）。
# Avalonia 宿主：TFM 跟随业务程序集（不低于 net8.0）；包版本按业务程序集引用的主版本选基线，
# 同一主版本内跟随更高的引用版本。
. (Join-Path $PSScriptRoot 'HostFrameworks.ps1')

# 技术栈清单与能力表：ValidateSet、渲染前的参数门禁、宿主目录都以此为唯一来源。
# 以前同一组限制分散在 render.ps1 / new-agent-harness.ps1 / Steps.ps1 三处 if 与一个宿主目录 switch，
# 加新栈或改限制时极易只改一处（new-agent-harness 的 default 分支还会静默回落成 WPF 宿主）。
$script:AgentRenderStacks = @('wpf', 'avalonia', 'winforms', 'gpui')

function Get-AgentRenderStackProfile([string]$Stack) {
    switch ("$Stack".ToLowerInvariant()) {
        'wpf' {
            return [pscustomobject]@{
                Stack = 'wpf'; DisplayName = 'WPF'; HostDir = 'wpf'; BuildSystem = 'dotnet'
                RequiresWindows = $true
                SupportsXaml = $true; SupportsResourceDictionary = $true; SupportsPackDictionary = $true
                SupportsWindowHost = $true; SupportsSteps = $true; SupportsDarkTheme = $true; SupportsBindingTrace = $true
                DefaultMatrixThemes = @('light', 'dark')
                SupportedStepActions = @('set', 'setData', 'invoke', 'command', 'state', 'focus', 'animate', 'custom')
                SupportsWaitFor = $true; AnimateMode = 'storyboard'
                DefaultFactoryFile = 'ViewFactory.cs'; CustomStepSymbolPattern = 'RunStepAsync'
                CustomStepSignatureHint = 'RunStepAsync(FrameworkElement view, string action, IReadOnlyDictionary<string, string> args)'
            }
        }
        'avalonia' {
            return [pscustomobject]@{
                Stack = 'avalonia'; DisplayName = 'Avalonia'; HostDir = 'avalonia'; BuildSystem = 'dotnet'
                RequiresWindows = $false
                # 资源字典走 avares:// 或文件路径；WPF 的 pack:// 由脚本层直接拒绝。
                SupportsXaml = $true; SupportsResourceDictionary = $true; SupportsPackDictionary = $false
                SupportsWindowHost = $false; SupportsSteps = $false; SupportsDarkTheme = $true; SupportsBindingTrace = $true
                DefaultMatrixThemes = @('light', 'dark')
                SupportedStepActions = @(); SupportsWaitFor = $false; AnimateMode = $null
                DefaultFactoryFile = 'ViewFactory.cs'; CustomStepSymbolPattern = $null; CustomStepSignatureHint = $null
            }
        }
        'winforms' {
            return [pscustomobject]@{
                Stack = 'winforms'; DisplayName = 'WinForms'; HostDir = 'winforms'; BuildSystem = 'dotnet'
                RequiresWindows = $true
                # WinForms 没有松散 XAML / 资源字典 / 通用主题切换，windowHost 与交互步骤也不支持。
                SupportsXaml = $false; SupportsResourceDictionary = $false; SupportsPackDictionary = $false
                SupportsWindowHost = $false; SupportsSteps = $false; SupportsDarkTheme = $false; SupportsBindingTrace = $true
                DefaultMatrixThemes = @('light')
                SupportedStepActions = @(); SupportsWaitFor = $false; AnimateMode = $null
                DefaultFactoryFile = 'ViewFactory.cs'; CustomStepSymbolPattern = $null; CustomStepSignatureHint = $null
            }
        }
        'gpui' {
            return [pscustomobject]@{
                Stack = 'gpui'; DisplayName = 'GPUI (Rust)'; HostDir = 'gpui'; BuildSystem = 'cargo'
                RequiresWindows = $true
                # GPUI 为 Rust 编译期强类型 UI：无 XAML / 资源字典 / 运行时绑定跟踪；通过屏外 PopUp 窗口截图，支持 animate 实时录帧、custom 步骤与延时截图。
                SupportsXaml = $false; SupportsResourceDictionary = $false; SupportsPackDictionary = $false
                SupportsWindowHost = $false; SupportsSteps = $true; SupportsDarkTheme = $true; SupportsBindingTrace = $false
                DefaultMatrixThemes = @('light', 'dark')
                SupportedStepActions = @('animate', 'custom'); SupportsWaitFor = $false; AnimateMode = 'realtime'
                DefaultFactoryFile = 'view_factory.rs'; CustomStepSymbolPattern = '\bfn\s+run_step\b'
                CustomStepSignatureHint = 'pub fn run_step(root: &Entity<V>, action: &str, args: &HashMap<String, String>, window: &mut Window, cx: &mut App) -> Result<(), String>'
            }
        }
        default { throw "未知技术栈：$Stack（可选 $($script:AgentRenderStacks -join ' / ')）" }
    }
}

# 统一的生成/渲染前置能力门禁与资源字典路径归一：render.ps1 与 new-agent-harness.ps1 共用同一份校验。
function Assert-AgentRenderStackInputs {
    param(
        [Parameter(Mandatory)]$Profile,
        [string]$ViewType,
        [string]$Xaml,
        [string]$DataContextType,
        [string]$DataContextFactory,
        [string[]]$ResourceDictionary = @(),
        [string]$TargetFramework
    )
    if (-not $IsWindows -and $Profile.RequiresWindows) {
        throw "$($Profile.DisplayName) 渲染需要 Windows。"
    }
    if ($Profile.Stack -eq 'avalonia' -and $TargetFramework -and $TargetFramework -like 'net*-windows*') {
        throw 'Avalonia 宿主使用不带 -windows 的 TFM，例如 net8.0。'
    }
    if (-not $Profile.SupportsPackDictionary -and @($ResourceDictionary | Where-Object { $_ -match '^pack:' }).Count -gt 0) {
        throw "$($Profile.DisplayName) 不支持 WPF pack:// 资源字典，请改用 avares:// 或文件路径。"
    }
    if (-not $Profile.SupportsXaml -and $Xaml) {
        throw "$($Profile.DisplayName) 宿主不支持松散 XAML：请用 -ViewType 指定视图类型。"
    }
    if (-not $Profile.SupportsResourceDictionary -and @($ResourceDictionary).Count -gt 0) {
        throw "$($Profile.DisplayName) 宿主不支持资源字典，请去掉 -ResourceDictionary。"
    }
    if ($ViewType -and $Xaml) { throw '-ViewType 与 -Xaml 只能二选一。' }
    if ($DataContextType -and $DataContextFactory) { throw '-DataContextType 与 -DataContextFactory 只能二选一。' }
    if (($DataContextType -or $DataContextFactory) -and -not ($ViewType -or $Xaml)) {
        throw '-DataContextType / -DataContextFactory 需要配合 -ViewType 或 -Xaml。'
    }
    # 资源字典：pack URI（/Asm;component/...）与绝对路径保持原样；存在的相对路径按当前位置解析（{theme} 按 light 检查）。
    @($ResourceDictionary | ForEach-Object {
            if ([IO.Path]::IsPathRooted($_) -or $_ -like '*;component/*' -or $_ -match '^(pack|avares|file|https?)://' -or
                -not (Test-Path -LiteralPath $_.Replace('{theme}', 'light'))) { $_ }
            else { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($_) }
        })
}
# 每个主版本钉一个已验证的包版本；未列出的主版本明确拒绝。
# 12 已用 12.0.1 / 12.1.0 / 12.1.4 的真实业务视图验证，宿主源码同时兼容 11 / 12。
$script:AvaloniaHostBaselines = [ordered]@{
    '11' = [version]'11.3.22'
    '12' = [version]'12.1.4'
}
# 没有业务程序集（纯松散 AXAML）时的默认主版本：跟随当前稳定版。
$script:AvaloniaDefaultMajor = 12

# 读取程序集的 AssemblyRef 名称与版本，不加载程序集。
function Get-AssemblyReferences([string]$Path) {
    $stream = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).ProviderPath)
    try {
        $pe = [Reflection.PortableExecutable.PEReader]::new($stream)
        try {
            if (-not $pe.HasMetadata) { return @() }
            $reader = [Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
            foreach ($handle in $reader.AssemblyReferences) {
                $reference = $reader.GetAssemblyReference($handle)
                [pscustomobject]@{ Name = $reader.GetString($reference.Name); Version = $reference.Version }
            }
        }
        finally { $pe.Dispose() }
    }
    finally { $stream.Dispose() }
}

function Get-AgentRenderStack([string[]]$AssemblyPath, [string]$RequestedStack, [string]$CargoManifest) {
    if ($RequestedStack) {
        $requested = $RequestedStack.ToLowerInvariant()
        if ($requested -notin $script:AgentRenderStacks) { throw "未知的技术栈 $RequestedStack：只支持 $($script:AgentRenderStacks -join '、')。" }
        return $requested
    }
    if ($CargoManifest) { return 'gpui' }
    $avalonia = [Collections.Generic.List[string]]::new()
    $wpf = [Collections.Generic.List[string]]::new()
    $winforms = [Collections.Generic.List[string]]::new()
    foreach ($path in $AssemblyPath) {
        $names = @(Get-AssemblyReferences $path | ForEach-Object Name)
        if ($names | Where-Object { $_ -match '^Avalonia(\.|$)' }) { $avalonia.Add($path) }
        # 只看 PresentationFramework：WindowsBase 等被很多非 UI 库引用，不能作为 WPF 的依据。
        if ($names -contains 'PresentationFramework') { $wpf.Add($path) }
        # 同理只看 System.Windows.Forms：WPF 程序也可能引用它，有 PresentationFramework 时仍按 WPF 处理。
        if ($names -contains 'System.Windows.Forms') { $winforms.Add($path) }
    }
    if ($avalonia.Count -gt 0 -and $wpf.Count -gt 0) {
        throw "-AssemblyPath 同时引用了 Avalonia（$($avalonia -join '、')）与 WPF（$($wpf -join '、')），无法判定技术栈：请分别渲染，或用 -Stack 显式指定。"
    }
    if ($avalonia.Count -gt 0) { return 'avalonia' }
    if ($wpf.Count -eq 0 -and $winforms.Count -gt 0) { return 'winforms' }
    'wpf'
}

# 推断 Avalonia 宿主的 TFM / 位数 / Avalonia 包版本。显式 TFM 不能低于业务程序集所需版本。
function Get-AvaloniaHostInfo([string[]]$AssemblyPath, [string]$TargetFramework, [string]$Platform) {
    $targets = @(foreach ($assembly in $AssemblyPath) {
            $resolved = (Resolve-Path -LiteralPath $assembly).ProviderPath
            if ([IO.Path]::GetExtension($resolved) -notin '.dll', '.exe') { throw "需要 DLL / EXE 引用：$resolved" }
            Get-AssemblyTarget $resolved
        })

    $required = $null
    foreach ($target in $targets) {
        $info = ConvertTo-FrameworkInfo $target.Framework
        if (-not $info) { continue }
        if ($info.Family -eq 'framework') {
            throw "$($target.Path) 面向 $($target.Framework)：Avalonia 宿主运行在 .NET 8 及以上，不能加载 .NET Framework 程序集。"
        }
        if (-not $required -or $info.Version -gt $required.Version) { $required = $info }
    }
    $minimumMajor = 8
    if ($TargetFramework) {
        if ($TargetFramework -notmatch '^net([5-9]|[1-9][0-9])\.0$') { throw "Avalonia 宿主只支持不带 -windows 的 net5.0 及以上 TFM：$TargetFramework" }
        if ($required -and [int]$Matches[1] -lt $required.Version.Major) {
            throw "-TargetFramework $TargetFramework 不能引用面向 $($required.Display) 的业务程序集；省略该参数可自动推断。"
        }
    }
    else { $TargetFramework = 'net{0}.0' -f [math]::Max($minimumMajor, $(if ($required) { $required.Version.Major } else { 0 })) }

    $platforms = @($targets.Platform | Where-Object { $_ -and $_ -ne 'AnyCPU' } | Select-Object -Unique)
    if ($platforms.Count -gt 1) { throw "-AssemblyPath 的位数要求冲突：$($platforms -join ', ')" }
    if ($Platform) {
        if ($platforms.Count -eq 1 -and $Platform -ne $platforms[0]) { throw "-Platform $Platform 与业务程序集要求的 $($platforms[0]) 不一致。" }
    }
    else { $Platform = if ($platforms.Count -eq 1) { $platforms[0] } else { 'AnyCPU' } }

    # Avalonia 包版本：按业务程序集引用的主版本选基线；同一主版本内跟随更高的引用版本。
    $references = @(foreach ($assembly in $AssemblyPath) {
            $base = Get-AssemblyReferences $assembly | Where-Object Name -eq 'Avalonia.Base' | Select-Object -First 1
            if (-not $base) { continue }
            [pscustomobject]@{
                Path = $assembly
                Version = [version]::new($base.Version.Major, $base.Version.Minor, [math]::Max($base.Version.Build, 0))
            }
        })
    $majors = @($references | ForEach-Object { $_.Version.Major } | Select-Object -Unique)
    if ($majors.Count -gt 1) {
        throw "-AssemblyPath 同时引用了 Avalonia $(($majors | Sort-Object) -join ' 与 ').x（$($references.Path -join '、')）：一个宿主只能使用一个主版本，请分别渲染。"
    }
    $major = if ($majors.Count -eq 1) { "$($majors[0])" } else { "$($script:AvaloniaDefaultMajor)" }
    if (-not $script:AvaloniaHostBaselines.Contains($major)) {
        throw "宿主只支持 Avalonia $(($script:AvaloniaHostBaselines.Keys | Sort-Object) -join ' / ').x：业务程序集引用了 Avalonia $major.x。"
    }
    $package = $script:AvaloniaHostBaselines[$major]
    foreach ($reference in $references) {
        if ($reference.Version -gt $package) { $package = $reference.Version }
    }
    [pscustomobject]@{ TargetFramework = $TargetFramework; Platform = $Platform; AvaloniaVersion = $package.ToString() }
}
