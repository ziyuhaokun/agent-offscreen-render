#requires -Version 7.0
# 预设（wpf-render.json）的查找、解析与合并 —— render.ps1 与 list-views.ps1 共用同一套规则，
# 合并行为只在这里定义；两端不得各自复刻（此前曾在脚本与 MCP 服务器中各写一份而漂移）。
#
# 合并规则：defaults 为底层、视图为顶层；互斥的键在一层中设置了其中一个，
# 就不再从下层继承与之互斥的键；显式参数（render.ps1）永远优先于预设。

# 互斥键：某层设置左侧的键时，右侧的键不再从下层继承。
# 注意只有 width / height 屏蔽 sizes（设置单尺寸时多尺寸列表无意义）；
# 反向不成立：视图设置 sizes 时保留下层的 width / height，显式 -Width 覆盖 sizes 后高度仍取预设默认值。
$script:PresetExclusiveKeys = @{
    viewType         = @('xaml'); xaml = @('viewType')
    dataContextType  = @('dataContextFactory'); dataContextFactory = @('dataContextType')
    width            = @('sizes'); height = @('sizes')
}

# 显式参数与预设中同组键的互斥：显式传了任一个，预设里同组的键都不再生效
# （否则预设的 viewType 与显式的 -Xaml 会冲突，预设的 sizes 会让显式的 -Width / -Height 被忽略）。
# 键名为 render.ps1 的参数名，与 $script:PresetExclusiveKeys 的配置键一一对应。
$script:ExplicitParameterOverrides = @{
    ViewType            = 'Xaml'; Xaml = 'ViewType'
    DataContextType     = 'DataContextFactory'; DataContextFactory = 'DataContextType'
    Width               = 'Size'; Height = 'Size'
}

# 预设 JSON 字段到 render.ps1 参数名的唯一映射（键 = 配置字段，值 = @(参数名, 是否路径)）。
$script:PresetParameterMap = [ordered]@{
    stack = 'Stack', $false; assemblyPaths = 'AssemblyPath', $true; viewType = 'ViewType', $false; xaml = 'Xaml', $true; dataContextType = 'DataContextType', $false
    dataContextFactory = 'DataContextFactory', $false; factoryFile = 'FactoryFile', $true; resourceDictionaries = 'ResourceDictionary', $true
    cargoManifest = 'CargoManifest', $true; package = 'Package', $false; viewFactory = 'ViewFactory', $false; assetsFactory = 'AssetsFactory', $false; features = 'Features', $false; noDefaultFeatures = 'NoDefaultFeatures', $false
    targetFramework = 'TargetFramework', $false; platform = 'Platform', $false; themes = 'Theme', $false; sizes = 'Size', $false; dpis = 'Dpi', $false
    width = 'Width', $false; height = 'Height', $false; background = 'Background', $false; windowHost = 'WindowHost', $false; element = 'Element', $false
    steps = 'Steps', $false; continueOnError = 'ContinueOnError', $false; animations = 'Animations', $false
}

# 从指定目录向上查找 agent-render.json（兼容旧 wpf-render.json），找不到返回 $null（hook 与 Resolve-WpfRenderConfig 共用）。
function Find-WpfRenderConfig([string]$StartDir) {
    $dir = if ($StartDir) { $StartDir } else { (Get-Location).Path }
    while ($dir) {
        $agent = Join-Path $dir 'agent-render.json'
        $legacy = Join-Path $dir 'wpf-render.json'
        if (Test-Path -LiteralPath $agent) { return (Resolve-Path -LiteralPath $agent).ProviderPath }
        if (Test-Path -LiteralPath $legacy) { return (Resolve-Path -LiteralPath $legacy).ProviderPath }
        $dir = Split-Path -Parent $dir
    }
    return $null
}

# 找到配置文件：-Config 是文件或目录；省略时从当前目录向上查找。
function Resolve-WpfRenderConfig([string]$Config) {
    if (-not $Config) {
        $found = Find-WpfRenderConfig (Get-Location).Path
        if ($found) { return $found }
        throw "从 $((Get-Location).Path) 向上没有找到 agent-render.json 或 wpf-render.json，请用 -Config 指定。"
    }
    if (Test-Path -LiteralPath $Config -PathType Container) {
        $preferred = Join-Path $Config 'agent-render.json'
        $Config = if (Test-Path -LiteralPath $preferred) { $preferred } else { Join-Path $Config 'wpf-render.json' }
    }
    if (-not (Test-Path -LiteralPath $Config)) { throw "找不到配置文件 $Config。" }
    return (Resolve-Path -LiteralPath $Config).ProviderPath
}

# 相对路径相对于配置文件所在目录；pack URI（/Asm;component/...）、其他 URI 与绝对路径保持原样。
function Resolve-PresetRelativePath([string]$Value, [string]$ConfigDir) {
    if ([IO.Path]::IsPathRooted($Value) -or $Value -like '*;component/*' -or $Value -match '^(pack|avares|file|https?)://') {
        return $Value
    }
    [IO.Path]::GetFullPath((Join-Path $ConfigDir $Value))
}

# ConvertFrom-Json 与渲染管线一致地容忍注释与尾逗号；解析失败时带上文件路径。
function Read-WpfRenderConfigFile([string]$Path) {
    try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
    catch { throw "无法解析 $Path：$($_.Exception.Message)" }
}

# 合并 defaults 与指定视图，返回设置哈希表；视图不存在时在错误中列出可用名称。
function Merge-WpfRenderPreset($ConfigFile, [string]$PresetName) {
    $views = if ($ConfigFile.views) { $ConfigFile.views } else { @{} }
    $available = @($views.Keys) -join ', '
    if (-not $PresetName) { throw "需要 -Preset。可用视图：$available" }
    if (-not $views.ContainsKey($PresetName)) { throw "没有视图 $PresetName。可用：$available" }
    $settings = @{}
    foreach ($source in @($ConfigFile.defaults, $views[$PresetName])) {
        if (-not $source) { continue }
        foreach ($k in @($source.Keys)) { foreach ($drop in $script:PresetExclusiveKeys[$k]) { $settings.Remove($drop) } }
        foreach ($k in $source.Keys) { $settings[$k] = $source[$k] }
    }
    return $settings
}

# 将合并后的预设设置解析为 render.ps1 参数哈希表，应用显式参数互斥覆盖、相对路径归一、开关转换与 Steps 序列化。
function Resolve-WpfRenderPresetParameters {
    param(
        [Parameter(Mandatory)]$Settings,
        [Parameter(Mandatory)][string]$ConfigDir,
        [string[]]$ExplicitParameters = @()
    )
    $overridden = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $ExplicitParameters) {
        $null = $overridden.Add($name)
        foreach ($other in $script:ExplicitParameterOverrides[$name]) { $null = $overridden.Add($other) }
    }
    $resolved = [ordered]@{}
    foreach ($key in $script:PresetParameterMap.Keys) {
        $parameter, $isPath = $script:PresetParameterMap[$key]
        if (-not $Settings.ContainsKey($key) -or $overridden.Contains($parameter)) { continue }
        $value = $Settings[$key]
        if ($isPath) {
            $value = @($value | ForEach-Object { Resolve-PresetRelativePath $_ $ConfigDir })
            if ($parameter -in 'Xaml', 'FactoryFile', 'CargoManifest') { $value = $value[0] }
        }
        if ($parameter -in 'WindowHost', 'ContinueOnError', 'NoDefaultFeatures') { $value = [switch][bool]$value }
        if ($parameter -eq 'Steps') { $value = ConvertTo-Json -InputObject @($value) -Depth 12 -Compress }
        $resolved[$parameter] = $value
    }
    return $resolved
}
