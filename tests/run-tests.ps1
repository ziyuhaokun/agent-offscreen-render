#requires -Version 7.0
# 端到端回归测试：构建 fixtures 中的样例程序集，逐个生成宿主并渲染，断言退出码、summary 与 manifest。
# 也可用作环境自检：-Quick 只跑内置样例与一个松散 XAML，确认本机 SDK / 运行时可用。
[CmdletBinding()]
param(
    # 测试产物目录；默认在 %TEMP% 新建，通过后删除（-KeepArtifacts 保留）。
    [string]$ArtifactsDir,
    [switch]$KeepArtifacts,
    [switch]$Quick,
    # 只运行名称匹配该通配符的用例。
    [string]$Filter = '*'
)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw '渲染测试需要 Windows。' }

$root = Split-Path -Parent $PSScriptRoot
$generator = Join-Path $root 'scripts\new-agent-harness.ps1'
$renderer = Join-Path $root 'scripts\invoke-agent-render.ps1'
$oneStep = Join-Path $root 'scripts\render.ps1'
$comparer = Join-Path $root 'scripts\compare-snapshots.ps1'
$fixtures = Join-Path $PSScriptRoot 'fixtures'
$userArtifacts = [bool]$ArtifactsDir
if (-not $ArtifactsDir) { $ArtifactsDir = Join-Path ([IO.Path]::GetTempPath()) ('agent-render-tests-' + [guid]::NewGuid().ToString('N')) }
$ArtifactsDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ArtifactsDir)
# 生成器拒绝覆盖已有工程目录，复用非空目录会让用例误报失败。
if ((Test-Path -LiteralPath $ArtifactsDir) -and (Get-ChildItem -LiteralPath $ArtifactsDir -Force | Select-Object -First 1)) {
    throw "产物目录非空：$ArtifactsDir"
}
$null = New-Item -ItemType Directory -Path $ArtifactsDir -Force

# 样例程序集：net472 AnyCPU / net472 x86 / net8.0-windows。--no-incremental 避免同一 obj 目录下切换位数时沿用旧产物。
$sampleProject = Join-Path $fixtures 'SampleViews\SampleViews.csproj'
$samples = @{}
if (-not $Quick) {
    foreach ($variant in @(
            @{ Name = 'net472'; Args = @('-f', 'net472') },
            @{ Name = 'net472-x86'; Args = @('-f', 'net472', '-p:PlatformTarget=x86') },
            @{ Name = 'net8'; Args = @('-f', 'net8.0-windows') })) {
        $out = Join-Path $ArtifactsDir "fixtures\$($variant.Name)"
        $log = Join-Path $ArtifactsDir "fixtures-$($variant.Name).log"
        & dotnet build $sampleProject -c Release --nologo --no-incremental -o $out @($variant.Args) *> $log
        if ($LASTEXITCODE -ne 0) { Get-Content -LiteralPath $log -Tail 30; throw "样例程序集构建失败：$($variant.Name)" }
        $samples[$variant.Name] = Join-Path $out 'SampleViews.dll'
    }

    # WinForms 样例程序集：net48 与 net8.0-windows 两个变体，宿主 TFM 由业务程序集推断。
    $winFormsProject = Join-Path $fixtures 'WinFormsViews\WinFormsViews.csproj'
    foreach ($variant in @(
            @{ Name = 'winforms-net48'; Args = @('-f', 'net48') },
            @{ Name = 'winforms-net8'; Args = @('-f', 'net8.0-windows') })) {
        $out = Join-Path $ArtifactsDir "fixtures\$($variant.Name)"
        $log = Join-Path $ArtifactsDir "fixtures-$($variant.Name).log"
        & dotnet build $winFormsProject -c Release --nologo --no-incremental -o $out @($variant.Args) *> $log
        if ($LASTEXITCODE -ne 0) { Get-Content -LiteralPath $log -Tail 30; throw "WinForms 样例程序集构建失败：$($variant.Name)" }
        $samples[$variant.Name] = Join-Path $out 'WinFormsViews.dll'
    }
}

$layoutProblemKinds = @('text-truncated:TextBlock#TruncatedTitle', 'clipped:Button#ClippedButton', 'overlap:TextBlock#OverlapA',
    'zero-size:TextBlock#ZeroSizeText', 'out-of-viewport:TextBlock#OffscreenNote')
# WinForms 的元素标签用控件类短名（Label#TruncatedTitle），五类问题与 WPF 同一套 kind。
$winFormsLayoutProblemKinds = @('text-truncated:Label#TruncatedTitle', 'clipped:Button#ClippedButton', 'overlap:Label#OverlapA',
    'zero-size:Label#ZeroSizeText', 'out-of-viewport:Label#OffscreenNote')

$cases = @(
    @{ Name = 'sample-light'; Quick = $true
        Expect = @{ exitCode = 0; status = 'ok'; sourceViewType = 'System.Windows.Controls.Border'; pixelSize = '1280x800'; mode = 'layout-only'; layoutIssueCount = 0
            toolVersion = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -TotalCount 1).Trim() } }
    @{ Name = 'xaml-ok'; Quick = $true; Generate = @{ Xaml = Join-Path $fixtures 'ok.xaml' }
        Expect = @{ exitCode = 0; status = 'ok'; sourceViewType = 'System.Windows.Controls.Border'; layoutIssueCount = 0 } }
    @{ Name = 'avalonia'; Kind = 'Avalonia' }
    @{ Name = 'avalonia-layout'; Kind = 'AvaloniaLayout' }
    # WinForms：名称都以 winforms- 开头，都显式指定 Stack = winforms（通用执行器把它传给生成器与渲染器）。
    @{ Name = 'winforms-sample'; Stack = 'winforms'
        Expect = @{ exitCode = 0; status = 'ok'; stack = 'winforms'; sourceViewType = 'System.Windows.Forms.Panel'; layoutIssueCount = 0 } }
    @{ Name = 'winforms-net8-view'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.OrderView'; DataContextType = 'WinFormsViews.OrderPreviewVm' }
        Expect = @{ exitCode = 0; status = 'ok'; stack = 'winforms'; harnessTfm = 'net8.0-windows'; layoutIssueCount = 0
            layoutText = 'Contoso 有限公司' } }
    @{ Name = 'winforms-net48-view'; Stack = 'winforms'; Sample = 'winforms-net48'
        Generate = @{ ViewType = 'WinFormsViews.OrderView'; DataContextType = 'WinFormsViews.OrderPreviewVm' }
        Expect = @{ exitCode = 0; status = 'ok'; harnessTfm = 'net48'; layoutIssueCount = 0; layoutText = 'Contoso 有限公司' } }
    @{ Name = 'winforms-factory-method'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.OrderView'; DataContextFactory = 'WinFormsViews.PreviewData.CreateRemoteOrder' }
        # 工厂返回的 CustomerName 与默认 VM 不同：能读到它才说明工厂结果真的注入了控件。
        Expect = @{ exitCode = 0; status = 'ok'; layoutText = 'Fabrikam 股份有限公司' } }
    @{ Name = 'winforms-broken-binding'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.BrokenBindingView'; DataContextType = 'WinFormsViews.OrderPreviewVm' }
        # 只报那一条：正常绑定不能被误报或误摘（还能读到 Contoso 说明 CustomerBox 仍绑着）。
        Expect = @{ exitCode = 2; bindingIssueCount = 1; layoutText = 'Contoso 有限公司'
            bindingIssuePattern = 'BrokenBox.Text <- DataMember=CustomerNmae（数据源 OrderPreviewVm）' } }
    @{ Name = 'winforms-text-fit'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.TextFitView' }
        # 按钮不换行：文字宽超出时是水平裁切（wrapped:false），不能报成「换行后高度不够」。
        Expect = @{ exitCode = 0; layoutIssueCount = 1; layoutIssues = @('text-truncated:Button#WideButton') } }
    @{ Name = 'winforms-empty-source'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.EmptySourceView' }
        # BindingSource 的 DataSource 还没赋值（运行时才注入）：不能把待赋值的绑定报成成员写错。
        Expect = @{ exitCode = 0; status = 'ok'; bindingIssueCount = 0 } }
    @{ Name = 'winforms-small-viewport'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.OrderView'; DataContextType = 'WinFormsViews.OrderPreviewVm' }
        Render = @{ Width = 640; Height = 360 }; Expect = @{ exitCode = 0; pixelSize = '640x360'; layoutIssueCount = 0 } }
    @{ Name = 'winforms-layout-problems'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.LayoutProblemsView' }
        Expect = @{ exitCode = 0; layoutIssueCount = 5; layoutIssues = $winFormsLayoutProblemKinds } }
    @{ Name = 'winforms-scroll-no-false-positive'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.ScrollListView' }; Expect = @{ exitCode = 0; layoutIssueCount = 0 } }
    @{ Name = 'winforms-form-load'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.OrderForm' }; Expect = @{ exitCode = 0; layoutText = 'Loaded by Form.Load' } }
    # 144 DPI 只把位图放大到 1920x1200，manifest.warning 必须说明这一点；元素截图要与布局矩形、DPI 一致。
    @{ Name = 'winforms-element'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.LayoutProblemsView' }; Render = @{ Element = 'ClippedButton'; Dpi = 144 }
        Expect = @{ exitCode = 0; pixelSize = '1920x1200'; warningPresent = $true
            elementRectDip = '166,64,100,32'; elementPixelWidth = '150' } }
    @{ Name = 'winforms-element-missing'; Stack = 'winforms'; Sample = 'winforms-net8'
        Generate = @{ ViewType = 'WinFormsViews.LayoutProblemsView' }; Render = @{ Element = 'NoSuchElement' }
        Expect = @{ exitCode = 1; errorPattern = 'ClippedButton' } }
    @{ Name = 'winforms-dark-rejected'; Stack = 'winforms'; Render = @{ Theme = 'dark' }
        Expect = @{ exitCode = 1; errorPattern = 'light' } }
    @{ Name = 'winforms-window-host-rejected'; Stack = 'winforms'; Render = @{ WindowHost = $true }
        Expect = @{ exitCode = 1; errorPattern = 'windowHost' } }
    @{ Name = 'winforms-steps-rejected'; Kind = 'WinFormsSteps' }
    @{ Name = 'winforms-xaml-rejected'; Kind = 'WinFormsXamlRejected' }
    @{ Name = 'trust-config'; Kind = 'TrustConfig' }
    @{ Name = 'stack-rules'; Kind = 'StackRules' }
    @{ Name = 'stack-profile'; Kind = 'StackProfile' }
    @{ Name = 'sample-dark-dpi144'; Render = @{ Theme = 'dark'; Dpi = 144; Width = 640; Height = 360 }
        Expect = @{ exitCode = 0; pixelSize = '960x540'; background = '#FF1E1E1E' } }
    @{ Name = 'sample-window-host'; Render = @{ WindowHost = $true; Width = 800; Height = 600 }
        Expect = @{ exitCode = 0; mode = 'window-host'; actualSizeDip = '800x600' } }
    @{ Name = 'sample-transparent'; Render = @{ Background = 'transparent' }; Expect = @{ exitCode = 0; background = 'transparent' } }
    @{ Name = 'sample-net10'; Generate = @{ TargetFramework = 'net10.0-windows' }
        Expect = @{ exitCode = 0; harnessTfm = 'net10.0-windows'; targetFramework = '.NETCoreApp,Version=v10.0' } }
    # 绑定失败时文本为空，截图本来就只有背景色：显式关掉「非空白」检查，免得把预期当 bug。
    @{ Name = 'xaml-binding-error'; NoPixelCheck = $true; Generate = @{ Xaml = Join-Path $fixtures 'binding-error.xaml' }
        Expect = @{ exitCode = 2; status = 'binding-issues'; bindingIssuePattern = 'MissingProperty' } }
    @{ Name = 'net8-view'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.OrderView'; DataContextType = 'SampleViews.OrderPreviewVm' }
        Expect = @{ exitCode = 0; status = 'ok'; sourceViewType = 'SampleViews.OrderView'; harnessTfm = 'net8.0-windows'; harnessPlatform = 'AnyCPU'; layoutIssueCount = 0 } }
    @{ Name = 'net8-broken-binding'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.BrokenBindingView'; DataContextType = 'SampleViews.OrderPreviewVm' }
        Expect = @{ exitCode = 2; bindingIssuePattern = 'TextBlock.Text <- Path=CustomerNmae（数据源 OrderPreviewVm）' } }
    @{ Name = 'net8-layout-problems'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.LayoutProblemsView' }
        Expect = @{ exitCode = 0; layoutIssueCount = 5; layoutIssues = $layoutProblemKinds } }
    @{ Name = 'net8-scroll-no-false-positive'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.ScrollListView' }
        Expect = @{ exitCode = 0; layoutIssueCount = 0 } }
    @{ Name = 'render-cache'; Kind = 'Cache'; OneStep = @{ ViewType = 'SampleViews.OrderView'; DataContextType = 'SampleViews.OrderPreviewVm' } }
    @{ Name = 'render-matrix'; Kind = 'Matrix' }
    @{ Name = 'cache-cleanup'; Kind = 'CacheCleanup' }
    @{ Name = 'render-lock-timeout'; Kind = 'LockTimeout' }
    @{ Name = 'compare-snapshots'; Kind = 'Compare' }
    @{ Name = 'global-json-isolation'; Kind = 'GlobalJson' }
    @{ Name = 'mcp-server'; Kind = 'Mcp' }
    @{ Name = 'factory-method'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.OrderView'; DataContextFactory = 'SampleViews.PreviewData.CreateRemoteOrder' }
        Expect = @{ exitCode = 0; status = 'ok'; layoutText = 'Order #2048' } }
    @{ Name = 'factory-file'; Sample = 'net8'; Generate = @{ FactoryFile = Join-Path $fixtures 'CustomViewFactory.cs' }
        Expect = @{ exitCode = 0; status = 'ok'; sourceViewType = 'SampleViews.OrderView'; layoutText = 'Custom factory order' } }
    @{ Name = 'preset'; Kind = 'Preset' }
    @{ Name = 'preset-merge'; Kind = 'PresetMerge' }
    @{ Name = 'logic-tests'; Kind = 'LogicTests' }
    @{ Name = 'result-reader'; Kind = 'ResultReader' }
    @{ Name = 'cache-key'; Kind = 'CacheKey' }
    @{ Name = 'resource-dictionary'; Kind = 'ResourceDictionary' }
    @{ Name = 'watch-matcher'; Kind = 'WatchMatcher' }
    @{ Name = 'antigravity-install'; Kind = 'AntigravityInstall' }
    @{ Name = 'host-frameworks'; Kind = 'HostFrameworks' }
    @{ Name = 'steps-net8'; Kind = 'Steps'; Sample = 'net8' }
    @{ Name = 'steps-net472'; Kind = 'Steps'; Sample = 'net472' }
    @{ Name = 'steps-layout-only'; Kind = 'StepsLayoutOnly' }
    @{ Name = 'steps-failure'; Kind = 'StepsFailure' }
    @{ Name = 'steps-custom'; Kind = 'StepsCustom' }
    @{ Name = 'stop-hook'; Kind = 'Hook' }
    @{ Name = 'net8-element'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.LayoutProblemsView' }; Render = @{ Element = 'ClippedButton'; Dpi = 144 }
        Expect = @{ exitCode = 0; elementWidthDip = 300; elementPixelWidth = 450 } }
    @{ Name = 'net8-element-offset'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.CenteredView' }; Render = @{ Element = 'CenteredButton' }
        Expect = @{ exitCode = 0; elementRectDip = '450,310,100,30' } }
    @{ Name = 'net8-element-missing'; Sample = 'net8'; Generate = @{ ViewType = 'SampleViews.LayoutProblemsView' }; Render = @{ Element = 'NoSuchElement' }
        Expect = @{ exitCode = 1; errorPattern = 'ClippedButton' } }
    @{ Name = 'net472-view'; Sample = 'net472'; Generate = @{ ViewType = 'SampleViews.OrderView'; DataContextType = 'SampleViews.OrderPreviewVm' }
        Expect = @{ exitCode = 0; status = 'ok'; harnessTfm = 'net472'; harnessPlatform = 'AnyCPU'
            targetFramework = '.NETFramework,Version=v4.7.2'; runtimePattern = '^\.NET Framework'; processArchitecture = 'X64' } }
    @{ Name = 'net472-window-host'; Sample = 'net472'; Generate = @{ ViewType = 'SampleViews.OrderView'; DataContextType = 'SampleViews.OrderPreviewVm' }
        Render = @{ WindowHost = $true }; Expect = @{ exitCode = 0; mode = 'window-host' } }
    @{ Name = 'net472-x86-view'; Sample = 'net472-x86'; Generate = @{ ViewType = 'SampleViews.OrderView'; DataContextType = 'SampleViews.OrderPreviewVm' }
        Expect = @{ exitCode = 0; harnessTfm = 'net472'; harnessPlatform = 'x86'; processArchitecture = 'X86' } }
    @{ Name = 'net472-broken-binding'; Sample = 'net472'; Generate = @{ ViewType = 'SampleViews.BrokenBindingView'; DataContextType = 'SampleViews.OrderPreviewVm' }
        Expect = @{ exitCode = 2; bindingIssuePattern = 'CustomerNmae' } }
    @{ Name = 'net472-layout-problems'; Sample = 'net472'; Generate = @{ ViewType = 'SampleViews.LayoutProblemsView' }
        Expect = @{ exitCode = 0; layoutIssueCount = 5; layoutIssues = $layoutProblemKinds } }
    # 生成器应拒绝的组合：不生成工程，只断言错误信息。
    @{ Name = 'reject-mixed-runtimes'; Samples = @('net472', 'net8'); ExpectGenerateError = '同时包含 .NET Framework 与 .NET' }
    @{ Name = 'reject-lower-tfm'; Sample = 'net8'; Generate = @{ TargetFramework = 'net6.0-windows' }; ExpectGenerateError = '不能引用面向' }
    @{ Name = 'reject-platform-conflict'; Sample = 'net472-x86'; Generate = @{ Platform = 'x64' }; ExpectGenerateError = '不一致' }
)

# PNG 头部 IHDR 中的宽度（大端 4 字节，偏移 16）。先转 int：PowerShell 对 byte 移位结果仍是 byte，会截掉高位。
function Get-PngWidth([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    ([int]$bytes[16] -shl 24) -bor ([int]$bytes[17] -shl 16) -bor ([int]$bytes[18] -shl 8) -bor [int]$bytes[19]
}

function Get-PngHeight([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    ([int]$bytes[20] -shl 24) -bor ([int]$bytes[21] -shl 16) -bor ([int]$bytes[22] -shl 8) -bor [int]$bytes[23]
}

# 采样统计：角像素颜色（背景）、与角像素不同的采样点数、alpha=0 的采样点数。
# 用 LockBits 一次拷完再采样：逐点 GetPixel 在 60 多个用例上会慢到数分钟。
function Get-PngSampleStats([string]$Path) {
    if (-not ('System.Drawing.Bitmap' -as [type])) { Add-Type -AssemblyName System.Drawing }
    $bitmap = [Drawing.Bitmap]::new($Path)
    try {
        $rect = [Drawing.Rectangle]::new(0, 0, $bitmap.Width, $bitmap.Height)
        $data = $bitmap.LockBits($rect, [Drawing.Imaging.ImageLockMode]::ReadOnly, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
        try {
            $stride = [Math]::Abs($data.Stride)
            $bytes = [byte[]]::new($stride * $bitmap.Height)
            [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
            # 采样步长按短边 / 256：12px 高的小字在 12px 步长下会被整行跳过（实测漏掉「Loaded by Form.Load」）。
            $step = [Math]::Max(2, [Math]::Floor([Math]::Min($bitmap.Width, $bitmap.Height) / 256))
            $corner = @([int]$bytes[0], [int]$bytes[1], [int]$bytes[2], [int]$bytes[3])
            $total = 0; $different = 0; $transparent = 0
            :rows for ($y = 0; $y -lt $bitmap.Height; $y += $step) {
                for ($x = 0; $x -lt $bitmap.Width; $x += $step) {
                    $i = $y * $stride + $x * 4
                    $total++
                    if ($bytes[$i + 3] -eq 0) { $transparent++ }
                    if ($bytes[$i] -ne $corner[0] -or $bytes[$i + 1] -ne $corner[1] -or $bytes[$i + 2] -ne $corner[2] -or $bytes[$i + 3] -ne $corner[3]) {
                        $different++
                        # 找到足够证据就停：只有空白图才会扫完整个网格。
                        if ($different -ge 3) { break rows }
                    }
                }
            }
            [pscustomobject]@{ Width = $bitmap.Width; Height = $bitmap.Height; Corner = $corner; Total = $total; Different = $different; Transparent = $transparent }
        }
        finally { $bitmap.UnlockBits($data) }
    }
    finally { $bitmap.Dispose() }
}

# 截图本体校验。以前 pixelSize 只来自 manifest 的算术值（ceil(dip*dpi/96)），宿主出黑图 / 白图 / 空壳也全绿。
function Test-SnapshotPixels($manifest, $summary) {
    $failures = [Collections.Generic.List[string]]::new()
    if (-not $summary.snapshot -or -not (Test-Path -LiteralPath $summary.snapshot)) { return $failures }
    $stats = Get-PngSampleStats $summary.snapshot
    if ("$($stats.Width)x$($stats.Height)" -ne "$($manifest.pixelWidth)x$($manifest.pixelHeight)") {
        $failures.Add("PNG 实际尺寸 $($stats.Width)x$($stats.Height) 与 manifest 的 $($manifest.pixelWidth)x$($manifest.pixelHeight) 不一致")
    }
    # 整张只有背景色 = 一个与角像素不同的采样点都没有。用绝对点数而不是占比：稀疏界面（小块内容 + 大片留白）占比也很低。
    $ratio = if ($stats.Total) { $stats.Different / $stats.Total } else { 0 }
    if ($stats.Different -lt 3) { $failures.Add("截图像是整张背景色（非背景采样点 $($stats.Different)/$($stats.Total)）：宿主可能没画内容") }
    # 背景标为全透明时，PNG 必须真的保留透明通道。
    if ("$($manifest.background)" -match '^#00[0-9A-Fa-f]{6}$' -and $stats.Transparent -eq 0) {
        $failures.Add("background 标为 $($manifest.background)（全透明），但 PNG 中没有 alpha=0 的像素")
    }
    $failures
}

# 过期缓存清理：正被其他进程使用（持有互斥量）的目录不能删除，空闲的过期目录应被删除。
function Test-CacheCleanup($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $cacheRoot = Join-Path $ArtifactsDir "$($case.Name)-cache"
    # 缓存目录名为 16 位十六进制；无关目录（名称不符或没有 cache.json）即使很旧也不能删除。
    $busy = [guid]::NewGuid().ToString('N').Substring(0, 16)
    $idle = [guid]::NewGuid().ToString('N').Substring(0, 16)
    $foreign = Join-Path $cacheRoot 'unrelated-data'
    # 名称恰好是 16 位十六进制、但没有 cache.json / RenderHarness.csproj 的目录同样不属于本工具。
    $hexForeign = Join-Path $cacheRoot ([guid]::NewGuid().ToString('N').Substring(0, 16))
    foreach ($dir in $foreign, $hexForeign) {
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'keep.txt') -Value 1
        (Get-Item -LiteralPath $dir).LastWriteTime = (Get-Date).AddDays(-30)
    }
    foreach ($name in $busy, $idle) {
        $dir = Join-Path $cacheRoot $name
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'cache.json') -Value '{}'
        (Get-Item -LiteralPath (Join-Path $dir 'cache.json')).LastWriteTime = (Get-Date).AddDays(-30)
    }
    # 同一线程可以重入互斥量，因此由另一个进程持有。Start-Process 不给参数加引号，脚本用 -EncodedCommand 传递。
    $signal = Join-Path $ArtifactsDir "$($case.Name)-held"
    $holdScript = "`$m = [Threading.Mutex]::new(`$false, 'Local\agent-render-$busy'); `$null = `$m.WaitOne(); Set-Content -LiteralPath '$signal' -Value 1; Start-Sleep -Seconds 120"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($holdScript))
    $holder = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden -ArgumentList "-NoProfile -EncodedCommand $encoded"
    try {
        $deadline = (Get-Date).AddSeconds(30)
        while (-not (Test-Path -LiteralPath $signal) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
        if (-not (Test-Path -LiteralPath $signal)) { $failures.Add('持有互斥量的进程未就绪'); return $failures }
        $null = & $oneStep -Width 320 -Height 200 -CacheRoot $cacheRoot 6> $null
        if (-not (Test-Path -LiteralPath (Join-Path $cacheRoot $busy))) { $failures.Add('正在使用的过期缓存被删除了') }
        if (Test-Path -LiteralPath (Join-Path $cacheRoot $idle)) { $failures.Add('空闲的过期缓存没有被删除') }
        foreach ($dir in $foreign, $hexForeign) {
            if (-not (Test-Path -LiteralPath (Join-Path $dir 'keep.txt'))) { $failures.Add("缓存根目录下的无关目录被删除了：$dir") }
        }
    }
    finally { Stop-Process -Id $holder.Id -Force -ErrorAction SilentlyContinue }
    $failures
}

# 缓存宿主被占用时，-LockTimeoutSeconds 让 render.ps1 在预算内报出「等待缓存宿主超时」，而不是拖到调用方自己的超时被笼统终止。
function Test-LockTimeout($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $cacheRoot = Join-Path $ArtifactsDir "$($case.Name)-cache"
    # 与 render.ps1 对内置 WPF 样例（无程序集、未指定 TFM / 位数 / 工厂）算出同一个缓存键。
    . (Join-Path $root 'scripts\Cache.ps1')
    . (Join-Path $root 'scripts\HostFrameworks.ps1')
    $assetDirs = @((Join-Path $root 'assets\wpf'), (Join-Path $root 'assets\shared')) | ForEach-Object { [IO.Path]::GetFullPath($_) }
    $hostInfo = Get-HostFrameworks @() '' ''
    $toolScripts = @(Get-ChildItem -LiteralPath (Join-Path $root 'scripts') -Filter '*.ps1' -File | ForEach-Object FullName) +
        @([IO.Path]::GetFullPath((Join-Path $root 'VERSION')))
    $key = Get-WpfRenderCacheKey $generator $assetDirs $hostInfo.TargetFramework $hostInfo.Platform '' '' @() $toolScripts
    $signal = Join-Path $ArtifactsDir "$($case.Name)-held"
    $holdScript = "`$m = [Threading.Mutex]::new(`$false, 'Local\agent-render-$key'); `$null = `$m.WaitOne(); Set-Content -LiteralPath '$signal' -Value 1; Start-Sleep -Seconds 120"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($holdScript))
    $holder = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden -ArgumentList "-NoProfile -EncodedCommand $encoded"
    try {
        $deadline = (Get-Date).AddSeconds(30)
        while (-not (Test-Path -LiteralPath $signal) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
        if (-not (Test-Path -LiteralPath $signal)) { $failures.Add('持有互斥量的进程未就绪'); return $failures }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        try {
            $null = & $oneStep -Stack wpf -Width 320 -Height 200 -CacheRoot $cacheRoot -LockTimeoutSeconds 2 6> $null
            $failures.Add('缓存宿主被占用时应在 -LockTimeoutSeconds 后报错')
        }
        catch {
            if ($_.Exception.Message -notmatch '等待缓存宿主超时（2 秒）') { $failures.Add("错误信息不符：$($_.Exception.Message)") }
        }
        if ($timer.Elapsed.TotalSeconds -gt 30) { $failures.Add("等锁用了 $([int]$timer.Elapsed.TotalSeconds) 秒，没有按 -LockTimeoutSeconds 返回") }
    }
    finally { Stop-Process -Id $holder.Id -Force -ErrorAction SilentlyContinue }
    $failures
}

# render.ps1 多组合：只构建一次，matrix.json 汇总全部组合并生成 overview.png。
function Test-Matrix($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $matrixDir = & $oneStep -Theme light, dark -Dpi 96, 144 -Width 640 -Height 360 -CacheRoot (Join-Path $ArtifactsDir "$($case.Name)-cache") 6> $null
    $exitCode = $LASTEXITCODE
    $matrixPath = Join-Path "$matrixDir" 'matrix.json'
    if (-not (Test-Path -LiteralPath $matrixPath)) { $failures.Add("缺少 matrix.json（返回 $matrixDir）"); return $failures }
    $matrix = Get-Content -LiteralPath $matrixPath -Raw | ConvertFrom-Json
    if ($exitCode -ne 0 -or $matrix.status -ne 'ok') { $failures.Add("期望 ok / 0，实际 $($matrix.status) / $exitCode") }
    if ($matrix.rendered -ne 4) { $failures.Add("期望渲染 4 个组合，实际 $($matrix.rendered)") }
    if (@($matrix.results | Where-Object { $_.bindingTraceVerified -ne $true }).Count -ne 0) { $failures.Add('矩阵结果缺少可信的绑定监听标记') }
    if (-not $matrix.overview -or -not (Test-Path -LiteralPath $matrix.overview)) { $failures.Add('缺少 overview.png') }
    $built = @($matrix.results | Where-Object { Test-Path -LiteralPath (Join-Path $_.outDir 'build.log') })
    if ($built.Count -ne 1) { $failures.Add("期望只构建一次，实际 $($built.Count) 次") }
    $pixel = @($matrix.results | Where-Object dpi -eq 144 | ForEach-Object { Get-PngWidth $_.snapshot } | Select-Object -Unique)
    if ("$pixel" -ne '960') { $failures.Add("144 DPI 截图宽度期望 960，实际 $pixel") }
    $failures
}

# 交互步骤：生成宿主并带 -Steps 渲染，返回摘要、退出码与 steps.json。
function Invoke-Steps([string]$Name, [string]$Sample, $Steps, [hashtable]$Generate = @{}, [hashtable]$Render = @{}) {
    $generateArgs = @{ WorkDir = Join-Path $ArtifactsDir "harness\$Name"; AssemblyPath = $samples[$Sample]; ViewType = 'SampleViews.InteractionView'
        Steps = (ConvertTo-Json -InputObject @($Steps) -Depth 10 -Compress) } + $Generate
    $harness = & $generator @generateArgs
    $outDir = & $renderer -HarnessDir $harness.WorkDir @Render 6> $null
    $exitCode = $LASTEXITCODE
    $summary = Get-Content -LiteralPath (Join-Path "$outDir" 'summary.json') -Raw | ConvertFrom-Json
    $stepsPath = Join-Path "$outDir" 'steps.json'
    [pscustomobject]@{ OutDir = "$outDir"; ExitCode = $exitCode; Summary = $summary
        Steps = if (Test-Path -LiteralPath $stepsPath) { @(Get-Content -LiteralPath $stepsPath -Raw | ConvertFrom-Json) } else { @() } }
}

# 某一步截图对应的 layout.json 中是否有该文本。
function Test-StepText($Step, [string]$Text) {
    if (-not $Step.snapshot) { return $false }
    $layoutPath = Join-Path (Split-Path -Parent $Step.snapshot) 'layout.json'
    if (-not (Test-Path -LiteralPath $layoutPath)) { return $false }
    [bool](@((Get-Content -LiteralPath $layoutPath -Raw | ConvertFrom-Json).nodes) | Where-Object { "$($_.text)" -eq $Text })
}

# 完整流程（窗口模式）：展开、输入、提交（命令 + 提交后出现的错误绑定）、VSM 悬停、动画取帧、WPF 对话框、MessageBox、setData。
function Test-Steps($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $steps = @(
        @{ name = 'initial' }
        @{ name = 'expand'; set = @{ element = 'DetailsExpander'; property = 'IsExpanded'; value = $true } }
        @{ name = 'type'; set = @{ element = 'CustomerBox'; property = 'Text'; value = 'Fabrikam' } }
        @{ name = 'submit'; invoke = 'SubmitButton'; waitFor = 'data:Status=Submitted' }
        @{ name = 'hover'; state = @{ element = 'VsmButton'; state = 'MouseOver' } }
        @{ name = 'fade'; animate = @{ storyboard = 'FadeIn'; atMs = @(0, 150, 300) } }
        @{ name = 'dialog'; invoke = @{ element = @{ text = 'Open dialog' } } }
        @{ name = 'message'; invoke = 'MessageButton' }
        @{ name = 'data'; setData = @{ path = 'Status'; value = 'Done' } }
    )
    $run = Invoke-Steps $case.Name $case.Sample $steps -Render @{ WindowHost = $true }
    $byName = @{}
    foreach ($step in $run.Steps) { $byName[$step.name] = $step }
    if ($run.Summary.status -ne 'binding-issues' -or $run.ExitCode -ne 2) { $failures.Add("期望 binding-issues / 2（提交后的错误绑定），实际 $($run.Summary.status) / $($run.ExitCode)：$($run.Summary.error -join '; ')") }
    $notOk = @($run.Steps | Where-Object status -ne 'ok')
    if ($run.Steps.Count -ne 9 -or $notOk) { $failures.Add("期望 9 步全部 ok，实际 $($run.Steps.Count) 步；失败：$(@($notOk | ForEach-Object { "$($_.name): $($_.status) $($_.error)" }) -join '; ')") }
    if ($run.Steps.Count -ne 9) { return $failures }
    if (Test-StepText $byName.initial 'Order details: 3 items') { $failures.Add('初始画面不应显示折叠的明细') }
    if (-not (Test-StepText $byName.expand 'Order details: 3 items')) { $failures.Add('展开后 layout.json 中应出现明细文本') }
    if (-not $byName.expand.changedBoundsDip) { $failures.Add('展开后应有变化区域') }
    if (-not (Test-StepText $byName.type 'Customer: Fabrikam')) { $failures.Add('输入后双向绑定应更新 CustomerEcho') }
    if (-not (Test-StepText $byName.submit 'Submitted')) { $failures.Add('提交后 StatusText 应为 Submitted') }
    $bindingSteps = @($run.Steps | Where-Object { $_.bindingIssueCount -gt 0 } | ForEach-Object name)
    if ("$bindingSteps" -ne 'submit' -or "$($byName.submit.bindingIssues)" -notlike '*Mesage*') { $failures.Add("错误绑定应只归属到 submit 步：$bindingSteps / $($byName.submit.bindingIssues)") }
    if (-not $byName.hover.changedBoundsDip) { $failures.Add('VSM 悬停后按钮背景应变化') }
    $frames = @($byName.fade.frames)
    if ($frames.Count -ne 3 -or -not $frames[1].changedBoundsDip -or -not $frames[2].changedBoundsDip) {
        $failures.Add("淡入应得到 3 帧且第 2、3 帧各有变化：$($frames.Count) 帧，变化 $(@($frames | ForEach-Object { $_.changedPixels }) -join ',')")
    }
    if ($frames.Count -gt 0 -and -not (Test-Path -LiteralPath (Join-Path (Split-Path $frames[0].snapshot -Parent) 'layout.json'))) {
        $failures.Add('animate 步骤应生成与末帧对应的 layout.json')
    }
    $dialog = @($byName.dialog.dialogs)
    if ($dialog.Count -ne 1 -or $dialog[0].kind -ne 'window' -or $dialog[0].title -ne 'Confirm' -or -not (Test-Path -LiteralPath "$($dialog[0].snapshot)")) { $failures.Add("应截取并关闭 Confirm 对话框：$($dialog | ConvertTo-Json -Compress)") }
    if (-not (Test-StepText $byName.dialog 'Dialog closed')) { $failures.Add('对话框关闭后业务代码应继续执行（Status = Dialog closed）') }
    $message = @($byName.message.dialogs)
    if ($message.Count -ne 1 -or $message[0].kind -ne 'messageBox' -or $message[0].text -ne 'Saved successfully') { $failures.Add("应记录并关闭 MessageBox：$($message | ConvertTo-Json -Compress)") }
    if (-not (Test-StepText $byName.data 'Done')) { $failures.Add('setData 后 StatusText 应为 Done') }
    if (-not $run.Summary.stepsOverview -or -not (Test-Path -LiteralPath $run.Summary.stepsOverview)) { $failures.Add('缺少 steps-overview.png') }
    if (@($byName.dialog.warnings) -notmatch '本地化') { $failures.Add('按文本定位应给出本地化提示') }
    $failures
}

# 默认模式（无窗口）：属性设置与动画取帧不依赖窗口；同样的步骤两次渲染像素一致（取帧可复现）。
function Test-StepsLayoutOnly($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $steps = @(
        @{ name = 'expand'; set = @{ element = 'DetailsExpander'; property = 'IsExpanded'; value = $true } }
        @{ name = 'fade'; animate = @{ storyboard = 'FadeIn'; atMs = @(0, 150, 300) } }
    )
    $first = Invoke-Steps "$($case.Name)-1" 'net8' $steps
    $second = Invoke-Steps "$($case.Name)-2" 'net8' $steps
    if ($first.Summary.status -ne 'ok') { $failures.Add("期望 ok，实际 $($first.Summary.status)：$($first.Summary.error -join '; ')"); return $failures }
    $frames = @($first.Steps[1].frames)
    if ($frames.Count -ne 3 -or -not $frames[1].changedBoundsDip -or -not $frames[2].changedBoundsDip) {
        $failures.Add("默认模式下动画取帧应逐帧变化：$(@($frames | ForEach-Object { $_.changedPixels }) -join ',')")
    }
    $hash = { param($run) @($run.Steps[1].frames | ForEach-Object { (Get-FileHash -LiteralPath $_.snapshot -Algorithm SHA256).Hash }) -join ',' }
    if ((& $hash $first) -ne (& $hash $second)) { $failures.Add('两次渲染的动画帧应完全一致') }

    # 区间采样语法糖 + 重复时刻不覆盖：fromMs..toMs 按 stepMs 展开为 [0, 150, 300]；重复 [0, 150, 150, 300] 应得到 4 张独立文件。
    $rangeRun = Invoke-Steps "$($case.Name)-range" 'net8' @(
        @{ name = 'expand'; set = @{ element = 'DetailsExpander'; property = 'IsExpanded'; value = $true } }
        @{ name = 'fade-range'; animate = @{ storyboard = 'FadeIn'; atMs = @{ fromMs = 0; toMs = 300; stepMs = 150 } } }
        @{ name = 'fade-dup'; animate = @{ storyboard = 'FadeIn'; atMs = @(0, 150, 150, 300) } }
    )
    if ($rangeRun.Summary.status -ne 'ok') { $failures.Add("区间采样失败：$($rangeRun.Summary.error -join '; ')") }
    else {
        $rangeFrames = @($rangeRun.Steps[1].frames)
        $dupFrames = @($rangeRun.Steps[2].frames)
        $dupPaths = @($dupFrames | ForEach-Object { $_.snapshot } | Select-Object -Unique)
        if ("$(@($rangeFrames | ForEach-Object { $_.atMs }) -join ',')" -ne '0,150,300') { $failures.Add('atMs 区间展开应为 0,150,300') }
        if ($dupFrames.Count -ne 4 -or $dupPaths.Count -ne 4) { $failures.Add("重复 atMs 应生成 4 个互不覆盖的文件，实际 $($dupPaths.Count)") }
    }
    $failures
}

# 失败语义：禁用按钮无法调用时停止并记录；continueOnError 时继续；默认主题按钮的悬停给出明确原因。
function Test-StepsFailure($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $stop = Invoke-Steps "$($case.Name)-stop" 'net8' @(
        @{ name = 'disabled'; invoke = 'DisabledButton' }
        @{ name = 'after'; set = @{ element = 'DetailsExpander'; property = 'IsExpanded'; value = $true } }
    )
    if ($stop.Summary.status -ne 'failed:step' -or $stop.ExitCode -ne 3) { $failures.Add("期望 failed:step / 3，实际 $($stop.Summary.status) / $($stop.ExitCode)") }
    if ($stop.Steps[0].status -ne 'failed' -or $stop.Steps[0].error -notlike '*禁用*' -or -not (Test-Path -LiteralPath "$($stop.Steps[0].snapshot)")) { $failures.Add("第 1 步应失败（已禁用）并保留失败画面：$($stop.Steps[0] | ConvertTo-Json -Compress -Depth 4)") }
    if ($stop.Steps[1].status -ne 'skipped') { $failures.Add("失败后应跳过后续步骤：$($stop.Steps[1].status)") }
    if ("$($stop.Summary.error)" -notlike '*步骤 1*') { $failures.Add("摘要 error 应包含失败步骤：$($stop.Summary.error)") }

    $continue = Invoke-Steps "$($case.Name)-continue" 'net8' @(
        @{ name = 'theme-hover'; state = @{ element = 'SubmitButton'; state = 'MouseOver' } }
        @{ name = 'missing'; set = @{ element = 'NoSuchElement'; property = 'IsEnabled'; value = $false } }
        @{ name = 'after'; set = @{ element = 'DetailsExpander'; property = 'IsExpanded'; value = $true } }
    ) -Generate @{ ContinueOnError = $true }
    if ($continue.Steps[0].error -notlike '*样式触发器*') { $failures.Add("默认主题按钮的悬停应说明无法模拟：$($continue.Steps[0].error)") }
    if ($continue.Steps[1].error -notlike '*DetailsExpander*') { $failures.Add("找不到元素时应列出可用名称：$($continue.Steps[1].error)") }
    if ($continue.Steps[2].status -ne 'ok') { $failures.Add("continueOnError 时应继续执行后续步骤：$($continue.Steps[2].status)") }

    try { $null = & $generator -WorkDir (Join-Path $ArtifactsDir "harness\$($case.Name)-bad") -Steps '[{"set":{"element":"x"}}]'; $failures.Add('写法有误的步骤应在生成时报错') }
    catch { if ($_.Exception.Message -notlike '*缺少 property*') { $failures.Add("步骤校验信息不明确：$($_.Exception.Message)") } }
    $failures
}

# custom 步骤：自定义工厂实现 RunStepAsync 时可用；未实现时在生成宿主前即报错（错误左移，不浪费构建）。
function Test-StepsCustom($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $steps = @(@{ name = 'custom'; custom = @{ action = 'SetStatus'; args = @{ status = 'From factory' } } })
    $with = Invoke-Steps "$($case.Name)-with" 'net8' $steps -Generate @{ FactoryFile = Join-Path $fixtures 'StepsViewFactory.cs' }
    if ($with.Summary.status -ne 'ok' -or -not (Test-StepText $with.Steps[0] 'From factory')) { $failures.Add("custom 步骤应调用 RunStepAsync：$($with.Summary.status) $($with.Summary.error -join '; ')") }
    try { $null = Invoke-Steps "$($case.Name)-without" 'net8' $steps; $failures.Add('默认工厂未实现 RunStepAsync 时应在生成期报错') }
    catch { if ($_.Exception.Message -notlike '*RunStepAsync*') { $failures.Add("生成期报错应指明 RunStepAsync：$($_.Exception.Message)") } }
    $failures
}

# 业务仓库锁定了本机没有的 SDK（global.json）：在该仓库目录下运行时，宿主仍应使用本机 SDK 构建。
function Test-GlobalJson($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $repo = Join-Path $ArtifactsDir "$($case.Name)-repo"
    $null = New-Item -ItemType Directory -Path $repo
    Set-Content -LiteralPath (Join-Path $repo 'global.json') -Value '{ "sdk": { "version": "6.0.100", "rollForward": "disable" } }'
    Push-Location -LiteralPath $repo
    try {
        $harness = & $generator -WorkDir (Join-Path $repo 'harness')
        $outDir = & $renderer -HarnessDir $harness.WorkDir -Width 320 -Height 200 6> $null
        $summary = Get-Content -LiteralPath (Join-Path "$outDir" 'summary.json') -Raw | ConvertFrom-Json
        if ($summary.status -ne 'ok') { $failures.Add("期望 ok，实际 $($summary.status)：$(@($summary.buildErrors) + @($summary.error) -join '; ')") }
    }
    finally { Pop-Location }
    $failures
}

# compare-snapshots.ps1：同条件两次渲染应相同；换主题应不同，并报告环境差异。
function Test-Compare($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $harness = & $generator -WorkDir (Join-Path $ArtifactsDir "harness\$($case.Name)")
    $first = & $renderer -HarnessDir $harness.WorkDir -Width 640 -Height 360 6> $null
    $second = & $renderer -HarnessDir $harness.WorkDir -Width 640 -Height 360 -NoBuild 6> $null
    $dark = & $renderer -HarnessDir $harness.WorkDir -Width 640 -Height 360 -Theme dark -NoBuild 6> $null
    $same = & $comparer -Before $first -After $second | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $same.status -ne 'same' -or $same.changedPixels -ne 0) { $failures.Add("同条件渲染应相同：$($same.status)，$($same.changedPixels) 像素") }
    $different = & $comparer -Before $first -After $dark | ConvertFrom-Json
    if ($LASTEXITCODE -ne 1 -or $different.status -ne 'different') { $failures.Add("换主题应判为不同：$($different.status)") }
    if (-not (@($different.environmentDifferences) -match '^theme: light -> dark$')) { $failures.Add("环境差异缺少 theme：$($different.environmentDifferences -join '; ')") }
    if (-not $different.changedBoundsPx -or -not (Test-Path -LiteralPath $different.diff)) { $failures.Add('缺少变化区域或差异图') }
    $failures
}

# MCP 服务器：经 mcp/start.ps1 启动（全新编译缓存），用 MCP 客户端调用全部工具。
function Test-Mcp($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $env:WPF_RENDER_MCP_CACHE = Join-Path $ArtifactsDir "$($case.Name)-cache"
    try {
        $lines = & dotnet run --project (Join-Path $root 'mcp\AgentRender.Tests') -c Release -- --root $root --sample $samples['net8'] 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    }
    finally { Remove-Item Env:WPF_RENDER_MCP_CACHE -ErrorAction SilentlyContinue }
    $lines | Where-Object { $_ -like 'FAIL *' } | ForEach-Object { $failures.Add($_) }
    if ($code -ne 0 -and $failures.Count -eq 0) { $failures.Add("MCP 测试退出码 $code"); $lines | Select-Object -Last 20 | ForEach-Object { $failures.Add("  $_") } }
    $failures
}

# 生成一个业务项目式的预设目录：wpf-render.json 的 build 命令把样例程序集构建到 ./bin。
function New-PresetProject([string]$Name) {
    $dir = Join-Path $ArtifactsDir $Name
    $null = New-Item -ItemType Directory -Path $dir
    $preset = [ordered]@{
        verifyOnStop = $true
        defaults = [ordered]@{
            assemblyPaths = @('bin/SampleViews.dll')
            build = @('dotnet', 'build', $sampleProject, '-f', 'net8.0-windows', '-c', 'Release', '-o', 'bin', '--nologo')
            width = 640; height = 360
            # 视图写了 xaml 时不应继承这里的 viewType（见 Loose 预设）。
            viewType = 'SampleViews.OrderView'
        }
        views = [ordered]@{
            Order = [ordered]@{ viewType = 'SampleViews.OrderView'; dataContextFactory = 'SampleViews.PreviewData.CreateRemoteOrder'; watch = @('src/Order/**') }
            # src/Broken/**/*.txt 也应匹配 src/Broken 下的直接子文件（** 可为零层目录）。
            Broken = [ordered]@{ viewType = 'SampleViews.BrokenBindingView'; dataContextType = 'SampleViews.OrderPreviewVm'; watch = @('src/Broken/**/*.txt') }
            Loose = [ordered]@{ xaml = Join-Path $fixtures 'ok.xaml' }
            Interactive = [ordered]@{ viewType = 'SampleViews.InteractionView'; steps = @(@{ name = 'expand'; set = @{ element = 'DetailsExpander'; property = 'IsExpanded'; value = $true } }) }
            Sized = [ordered]@{ viewType = 'SampleViews.OrderView'; dataContextType = 'SampleViews.OrderPreviewVm'; sizes = @('800x600', '1024x768') }
            Themes = [ordered]@{ viewType = 'SampleViews.OrderView'; dataContextType = 'SampleViews.OrderPreviewVm'; themes = @('light', 'dark') }
        }
    }
    [IO.File]::WriteAllText((Join-Path $dir 'wpf-render.json'), ($preset | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    $dir
}

# 预设：-Build 先构建业务项目；显式参数覆盖预设；多主题预设得到汇总；未知预设列出可用名称。
function Test-Preset($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $dir = New-PresetProject $case.Name
    $cache = Join-Path $ArtifactsDir "$($case.Name)-cache"
    $order = & $oneStep -Config $dir -Preset Order -Build -CacheRoot $cache 6> $null
    $summary = Get-Content -LiteralPath (Join-Path "$order" 'summary.json') -Raw | ConvertFrom-Json
    if ($summary.status -ne 'ok' -or $summary.pixelSize -ne '640x360') { $failures.Add("Order：期望 ok / 640x360，实际 $($summary.status) / $($summary.pixelSize)") }
    $layout = Get-Content -LiteralPath (Join-Path "$order" 'layout.json') -Raw | ConvertFrom-Json
    if (-not (@($layout.nodes) | Where-Object { "$($_.text)" -eq 'Order #2048' })) { $failures.Add('Order：dataContextFactory 未生效') }
    $wide = & $oneStep -Config (Join-Path $dir 'wpf-render.json') -Preset Order -Width 900 -CacheRoot $cache 6> $null
    $wideSummary = Get-Content -LiteralPath (Join-Path "$wide" 'summary.json') -Raw | ConvertFrom-Json
    if ($wideSummary.pixelSize -ne '900x360') { $failures.Add("显式 -Width 应覆盖预设：$($wideSummary.pixelSize)") }
    # 显式 -Width 覆盖预设的 sizes（高度仍取预设默认值），显式 -Xaml 覆盖预设的 viewType。
    $sized = & $oneStep -Config $dir -Preset Sized -Width 700 -CacheRoot $cache 6> $null
    $sizedSummary = Get-Content -LiteralPath (Join-Path "$sized" 'summary.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
    if ($sizedSummary.pixelSize -ne '700x360') { $failures.Add("显式 -Width 应覆盖预设 sizes：$($sizedSummary.pixelSize)（$sized）") }
    try {
        $xamlRun = & $oneStep -Config $dir -Preset Order -Xaml (Join-Path $fixtures 'ok.xaml') -CacheRoot $cache 6> $null
        $xamlSummary = Get-Content -LiteralPath (Join-Path "$xamlRun" 'summary.json') -Raw | ConvertFrom-Json
        if ($xamlSummary.status -ne 'ok' -or $xamlSummary.sourceViewType -ne 'System.Windows.Controls.Border') {
            $failures.Add("显式 -Xaml 应覆盖预设 viewType：$($xamlSummary.status) / $($xamlSummary.sourceViewType)")
        }
        # 视图层的 xaml 同样覆盖 defaults 中的 viewType。
        $looseRun = & $oneStep -Config $dir -Preset Loose -CacheRoot $cache 6> $null
        $looseSummary = Get-Content -LiteralPath (Join-Path "$looseRun" 'summary.json') -Raw | ConvertFrom-Json
        if ($looseSummary.sourceViewType -ne 'System.Windows.Controls.Border') { $failures.Add("视图的 xaml 应覆盖 defaults 的 viewType：$($looseSummary.sourceViewType)") }
    }
    catch { $failures.Add("显式 -Xaml / 视图 xaml 应覆盖 viewType：$($_.Exception.Message)") }
    # 预设中的 steps；与多主题同时使用时报错。
    $interactive = & $oneStep -Config $dir -Preset Interactive -CacheRoot $cache 6> $null
    $interactiveSummary = Get-Content -LiteralPath (Join-Path "$interactive" 'summary.json') -Raw | ConvertFrom-Json
    if ($interactiveSummary.status -ne 'ok' -or @($interactiveSummary.steps).Count -ne 1) { $failures.Add("预设 steps 应执行 1 步：$($interactiveSummary.status) / $(@($interactiveSummary.steps).Count)") }
    try { $null = & $oneStep -Config $dir -Preset Interactive -Theme light, dark -CacheRoot $cache 6> $null; $failures.Add('steps 与多主题同时使用应报错') }
    catch { if ($_.Exception.Message -notlike '*交互步骤不能*') { $failures.Add("steps 与多主题冲突的报错不明确：$($_.Exception.Message)") } }
    $themes = & $oneStep -Config $dir -Preset Themes -CacheRoot $cache 6> $null
    . (Join-Path $root 'scripts\Results.ps1')
    $themesResult = try { Read-WpfRenderResult "$themes" } catch { $null }
    if (-not $themesResult -or @($themesResult.items).Count -ne 2) { $failures.Add("Themes 预设应渲染 2 个组合：$(@($themesResult.items).Count)") }
    $null = & $oneStep -Config $dir -Preset Broken -CacheRoot $cache 6> $null
    if ($LASTEXITCODE -ne 2) { $failures.Add("Broken 预设应以退出码 2 报告绑定问题：$LASTEXITCODE") }
    try { $null = & $oneStep -Config $dir -Preset Missing -CacheRoot $cache 6> $null; $failures.Add('未知预设应报错') }
    catch { if ($_.Exception.Message -notlike '*Order*Broken*' -and $_.Exception.Message -notlike '*Broken*Order*') { $failures.Add("未知预设的报错应列出可用视图：$($_.Exception.Message)") } }
    $failures
}

# Preset.ps1 合并规则：render.ps1 与 list-views.ps1（MCP list_views）共用，互斥键不得在两层各自漂移。
function Test-PresetMerge($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $dir = New-PresetProject $case.Name
    $list = & (Join-Path $root 'scripts\list-views.ps1') -Config $dir | ConvertFrom-Json
    if ("$(@($list.views) | ForEach-Object name | Sort-Object)" -ne 'Broken Interactive Loose Order Sized Themes') {
        $failures.Add("list-views 列出的视图不符：$(@($list.views) | ForEach-Object name | Sort-Object -join ', ')")
    }
    $loose = @($list.views | Where-Object name -eq 'Loose')[0]
    # 视图层的 xaml 覆盖 defaults 的 viewType（互斥），且解析为绝对路径。
    if ($loose.xaml -notlike '*.xaml' -or [IO.Path]::IsPathRooted($loose.xaml) -eq $false -or $loose.viewType) {
        $failures.Add("Loose 应解析 xaml 为绝对路径且不继承 viewType：$($loose | ConvertTo-Json -Compress)")
    }
    $order = @($list.views | Where-Object name -eq 'Order')[0]
    if ($order.viewType -ne 'SampleViews.OrderView' -or -not $order.hasBuild) {
        $failures.Add("Order 应合并 defaults 的 build：$($order | ConvertTo-Json -Compress)")
    }
    $themesView = @($list.views | Where-Object name -eq 'Themes')[0]
    if (@($themesView.themes).Count -ne 2) { $failures.Add("Themes 应列出预设 themes：$($themesView.themes -join ',')") }
    $sized = @($list.views | Where-Object name -eq 'Sized')[0]
    if ("$(@($sized.sizes) -join ',')" -ne '800x600,1024x768') { $failures.Add("Sized 应列出预设 sizes：$($sized.sizes -join ',')") }
    # Merge-WpfRenderPreset 与 list-views 的合并结果一致（同源函数的直接断言）。
    . (Join-Path $root 'scripts\Preset.ps1')
    $file = Read-WpfRenderConfigFile (Join-Path $dir 'wpf-render.json')
    $merged = Merge-WpfRenderPreset $file 'Loose'
    if ($merged.xaml -ne $loose.xaml) { $failures.Add('Merge-WpfRenderPreset 与 list-views 的结果不一致') }
    $failures
}

# Results.ps1（渲染结果读取的单一 module）：matrix 展开 / 单结果包装 / 缺文件与残缺 JSON 报错。
function Test-ResultReader($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\Results.ps1')
    # 单结果：kind=render、items 长度 1。
    $dir = Join-Path $ArtifactsDir "$($case.Name)-single"
    $null = New-Item -ItemType Directory -Path $dir
    Set-Content -LiteralPath (Join-Path $dir 'summary.json') -Value '{"status":"ok","snapshot":"s.png"}'
    $single = Read-WpfRenderResult $dir
    if ($single.kind -ne 'render' -or @($single.items).Count -ne 1 -or $single.items[0].status -ne 'ok') {
        $failures.Add("单结果应包装为长度 1 的 items：$($single | ConvertTo-Json -Compress -Depth 3)")
    }
    # matrix：items 展开 results[]，raw 保留 overview 等元数据。
    $dir = Join-Path $ArtifactsDir "$($case.Name)-matrix"
    $null = New-Item -ItemType Directory -Path $dir
    Set-Content -LiteralPath (Join-Path $dir 'matrix.json') -Value '{"status":"ok","overview":"o.png","results":[{"theme":"light"},{"theme":"dark"}]}'
    $matrix = Read-WpfRenderResult $dir
    if ($matrix.kind -ne 'matrix' -or @($matrix.items).Count -ne 2 -or $matrix.raw.overview -ne 'o.png') {
        $failures.Add("matrix 应展开 results：$($matrix | ConvertTo-Json -Compress -Depth 3)")
    }
    # matrix 缺 results 键：items 应为空，而不是含一个 null（@($null) 的坑）。
    $dir = Join-Path $ArtifactsDir "$($case.Name)-noresults"
    $null = New-Item -ItemType Directory -Path $dir
    Set-Content -LiteralPath (Join-Path $dir 'matrix.json') -Value '{"status":"ok"}'
    $empty = Read-WpfRenderResult $dir
    if ($empty.kind -ne 'matrix' -or @($empty.items).Count -ne 0) { $failures.Add("缺 results 的 matrix 应得到空 items：$(@($empty.items).Count)") }
    # 缺文件与残缺 JSON 都要抛错。
    $dir = Join-Path $ArtifactsDir "$($case.Name)-empty"
    $null = New-Item -ItemType Directory -Path $dir
    try { Read-WpfRenderResult $dir | Out-Null; $failures.Add('没有结果文件时应抛错') } catch { }
    Set-Content -LiteralPath (Join-Path $dir 'summary.json') -Value '{broken'
    try { Read-WpfRenderResult $dir | Out-Null; $failures.Add('残缺 JSON 应抛错') } catch { }
    try { Read-WpfRenderResult (Join-Path $ArtifactsDir 'no-such-dir') | Out-Null; $failures.Add('目录不存在时应抛错') } catch { }
    $failures
}

# Cache.ps1（缓存键的单一 module）：键必须覆盖模板 / 编排脚本 / Avalonia 基线，且对大小写与空格归一。
# 以前资产目录按调用方当前位置解析，CWD 不在 scripts\ 时一个模板文件也哈希不到，模板改了缓存不失效。
function Test-CacheKey($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\Cache.ps1')
    $generator = Join-Path $root 'scripts\new-agent-harness.ps1'
    $assets = Join-Path $root 'assets\wpf'
    $version = Join-Path $root 'VERSION'
    $key = {
        param($Tfm, $Platform, $AvaloniaVersion, $Assets, $Scripts)
        Get-WpfRenderCacheKey $generator @($Assets) $Tfm $Platform $AvaloniaVersion '' @() @($Scripts)
    }

    $baseline = & $key 'net8.0-windows' 'AnyCPU' '' $assets $version
    if ($baseline -notmatch '^[0-9a-f]{16}$') { $failures.Add("缓存键格式不是 16 位十六进制：$baseline") }
    # 大小写 / 空格不同不应建第二份宿主。
    foreach ($variant in @(@('NET8.0-WINDOWS', 'AnyCPU'), @('net8.0-windows ', 'anycpu'))) {
        $actual = & $key $variant[0] $variant[1] '' $assets $version
        if ($actual -ne $baseline) { $failures.Add("-TargetFramework / -Platform 的写法（'$($variant[0])' / '$($variant[1])'）不应换缓存键") }
    }
    # Avalonia 包版本变了（业务程序集升级了引用）必须换宿主，否则会用旧包渲染出错的像素。
    if ((& $key 'net8.0' 'AnyCPU' '11.3.22' $assets $version) -eq (& $key 'net8.0' 'AnyCPU' '12.1.4' $assets $version)) {
        $failures.Add('Avalonia 11 与 12 应得到不同的缓存键')
    }
    # 编排脚本（Stack / HostFrameworks / Steps …）也要进键：改了推断规则就不该复用旧宿主。
    if ((& $key 'net8.0-windows' 'AnyCPU' '' $assets $version) -eq
        (& $key 'net8.0-windows' 'AnyCPU' '' $assets @($version, (Join-Path $root 'README.md')))) {
        $failures.Add('编排脚本变化应改变缓存键')
    }
    # 模板 .cs 也必须进键，且按绝对路径哈希：把资产目录指向另一份目录（内容不同）时键必须不同。
    $tempAsset = Join-Path $ArtifactsDir 'assets-probe'
    $null = New-Item -ItemType Directory -Path $tempAsset -Force
    Set-Content -LiteralPath (Join-Path $tempAsset 'Probe.cs') -Value '// probe' -Encoding utf8
    if ((& $key 'net8.0-windows' 'AnyCPU' '' $tempAsset $version) -eq $baseline) { $failures.Add('模板目录内容应影响缓存键') }
    # render.ps1 必须把资产目录转成绝对路径，否则相对路径会按调用方 CWD 解析、哈希到 0 个文件。
    if (-not (Select-String -LiteralPath (Join-Path $root 'scripts\render.ps1') -Pattern 'GetFullPath' -Quiet)) {
        $failures.Add('render.ps1 不再把资产目录转成绝对路径：模板哈希会因调用方 CWD 而落空')
    }
    $failures
}

# 资源字典与 {theme} 占位符（以前全仓零用例）：同一份字典路径按主题取不同文件，背景颜色必须真的跟着变。
function Test-ResourceDictionary($case) {
    $failures = [Collections.Generic.List[string]]::new()
    if (-not ('System.Drawing.Bitmap' -as [type])) { Add-Type -AssemblyName System.Drawing }
    $dictionary = Join-Path $fixtures 'theme-{theme}.xaml'
    $view = Join-Path $fixtures 'dictionary-view.xaml'
    # 表：主题 → 字典里的背景色（theme-light 为红，theme-dark 为蓝）。
    $table = @(
        @{ Theme = 'light'; Channel = 'R' }
        @{ Theme = 'dark'; Channel = 'B' }
    )
    foreach ($row in $table) {
        $outDir = & $oneStep -Xaml $view -ResourceDictionary $dictionary -Theme $row.Theme -Width 200 -Height 100 -NoCache 6> $null
        $exitCode = $LASTEXITCODE
        $summaryPath = Join-Path "$outDir" 'summary.json'
        if (-not (Test-Path -LiteralPath $summaryPath)) { $failures.Add("$($row.Theme)：缺少 summary.json（outDir=$outDir）"); continue }
        $summary = Get-Content -LiteralPath $summaryPath -Raw | ConvertFrom-Json
        if ($exitCode -ne 0 -or $summary.status -ne 'ok') { $failures.Add("$($row.Theme)：期望 ok / 0，实际 $($summary.status) / $exitCode（$($summary.error -join '; ')）"); continue }
        $bitmap = [Drawing.Bitmap]::new($summary.snapshot)
        try {
            $pixel = $bitmap.GetPixel([int]($bitmap.Width / 2), [int]($bitmap.Height / 2))
            $actual = $pixel.$($row.Channel)
            $other = if ($row.Channel -eq 'R') { $pixel.B } else { $pixel.R }
            # 背景色应是该主题字典里的强调色：通道值高、另一通道值低（远高于容差）。
            if ($actual -lt 150 -or $other -gt 100) { $failures.Add("$($row.Theme)：截图中心颜色 $($pixel.Name) 与 theme-$($row.Theme).xaml 的强调色不符，{theme} 可能没生效") }
        }
        finally { $bitmap.Dispose() }
    }
    # Avalonia 不支持 WPF 的 pack:// 字典，必须在脚本层就拒绝（不是静默忽略）。
    try {
        $null = & $oneStep -Stack avalonia -ResourceDictionary 'pack://application:,,,/App;component/Themes/Dark.xaml' -NoCache 6> $null
        $failures.Add('Avalonia 应拒绝 pack:// 资源字典')
    }
    catch { if ($_.Exception.Message -notmatch 'pack') { $failures.Add("Avalonia pack:// 拒绝的报错不明确：$($_.Exception.Message)") } }
    $failures
}

# 技术栈能力表是限制的唯一来源：渲染前的门禁、生成器的门禁、Steps 的支持判定、宿主目录都读它。
# 顺便把三处 ValidateSet 与表对齐 —— 以前加栈要改 4 个地方，漏一个就是静默回落成 WPF 宿主。
function Test-StackProfile($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\Stack.ps1')

    $expected = @{
        wpf = @{ DisplayName = 'WPF'; HostDir = 'wpf'; Xaml = $true; Dictionary = $true; Pack = $true; WindowHost = $true; Steps = $true; Dark = $true; MatrixThemes = 'light,dark'; AnimateMode = 'storyboard' }
        avalonia = @{ DisplayName = 'Avalonia'; HostDir = 'avalonia'; Xaml = $true; Dictionary = $true; Pack = $false; WindowHost = $false; Steps = $false; Dark = $true; MatrixThemes = 'light,dark'; AnimateMode = '' }
        winforms = @{ DisplayName = 'WinForms'; HostDir = 'winforms'; Xaml = $false; Dictionary = $false; Pack = $false; WindowHost = $false; Steps = $false; Dark = $false; MatrixThemes = 'light'; AnimateMode = '' }
        gpui = @{ DisplayName = 'GPUI (Rust)'; HostDir = 'gpui'; Xaml = $false; Dictionary = $false; Pack = $false; WindowHost = $false; Steps = $true; Dark = $true; MatrixThemes = 'light,dark'; AnimateMode = 'realtime' }
    }
    foreach ($name in $expected.Keys) {
        $profile = Get-AgentRenderStackProfile $name
        $want = $expected[$name]
        $checks = [ordered]@{
            名称 = @($profile.DisplayName, $want.DisplayName); 宿主目录 = @($profile.HostDir, $want.HostDir)
            Xaml = @($profile.SupportsXaml, $want.Xaml); 资源字典 = @($profile.SupportsResourceDictionary, $want.Dictionary)
            pack字典 = @($profile.SupportsPackDictionary, $want.Pack); windowHost = @($profile.SupportsWindowHost, $want.WindowHost)
            交互步骤 = @($profile.SupportsSteps, $want.Steps); 暗色主题 = @($profile.SupportsDarkTheme, $want.Dark)
            默认矩阵主题 = @(($profile.DefaultMatrixThemes -join ','), $want.MatrixThemes); 动画模式 = @("$($profile.AnimateMode)", $want.AnimateMode)
        }
        foreach ($key in $checks.Keys) {
            $actual, $wanted = $checks[$key]
            if ("$actual" -ne "$wanted") { $failures.Add("$name 的 $key 期望 $wanted，实际 $actual") }
        }
        # 大小写不敏感，与 ValidateSet 的行为一致。
        if ((Get-AgentRenderStackProfile ([string]$name).ToUpperInvariant()).HostDir -ne $want.HostDir) { $failures.Add("$name 的能力表查询应忽略大小写") }
    }
    try { $null = Get-AgentRenderStackProfile 'winui'; $failures.Add('未知技术栈应报错') }
    catch { if ($_.Exception.Message -notmatch '未知技术栈') { $failures.Add("未知技术栈的报错不明确：$($_.Exception.Message)") } }

    # ValidateSet 必须与能力表同一份清单。
    foreach ($file in 'render.ps1', 'new-agent-harness.ps1', 'invoke-agent-render.ps1') {
        $text = [IO.File]::ReadAllText((Join-Path $root "scripts\$file"))
        $match = [regex]::Match($text, "ValidateSet\(([^)]*)\)\]\s*\[string\]\`$Stack")
        if (-not $match.Success) { $failures.Add("$file 没有 -Stack 的 ValidateSet（清单应读能力表）"); continue }
        $listed = @([regex]::Matches($match.Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
        $missing = @($expected.Keys | Where-Object { $_ -notin $listed })
        $extra = @($listed | Where-Object { $_ -notin $expected.Keys })
        if ($missing.Count -or $extra.Count) { $failures.Add("$file 的 ValidateSet 与能力表不一致：缺 [$($missing -join ',')]，多 [$($extra -join ',')]") }
    }
    # 生成器不能再用 default 分支静默回落成 WPF 宿主。
    $generatorText = [IO.File]::ReadAllText((Join-Path $root 'scripts\new-agent-harness.ps1'))
    if ($generatorText -match "hostDir = switch[\s\S]{0,200}default") { $failures.Add('生成器的宿主目录又改回了带 default 回落的 switch') }
    $failures
}
# Watches.ps1（watch 匹配的单一 module）：glob 语义、defaults 继承、命中文件返回，表驱动直测。
function Test-WatchMatcher($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\Watches.ps1')
    $base = (Get-Location).Path.Replace('\', '/')
    # 表：watch 模式 → 改动路径 → 是否命中。** 匹配零层是语义核心（src/**/*.xaml 也匹配 src/A.xaml）。
    $table = @(
        @{ Pattern = 'src/Order/**'; Path = "$base/src/Order/a.xaml"; Expect = $true }
        @{ Pattern = 'src/Order/**'; Path = "$base/src/Order/sub/b.xaml"; Expect = $true }
        @{ Pattern = 'src/Broken/**/*.txt'; Path = "$base/src/Broken/b.txt"; Expect = $true }
        @{ Pattern = 'src/Broken/**/*.txt'; Path = "$base/src/Broken/sub/c.txt"; Expect = $true }
        @{ Pattern = 'src/Broken/**/*.txt'; Path = "$base/src/Broken/other.xaml"; Expect = $false }
        @{ Pattern = 'src/*/a.xaml'; Path = "$base/src/Order/a.xaml"; Expect = $true }
        @{ Pattern = 'src/*/a.xaml'; Path = "$base/src/Order/sub/a.xaml"; Expect = $false }
        @{ Pattern = 'src/a?.xaml'; Path = "$base/src/a1.xaml"; Expect = $true }
        @{ Pattern = 'src/a?.xaml'; Path = "$base/src/a12.xaml"; Expect = $false }
        @{ Pattern = 'src/Order/**'; Path = "$base/src/Other/a.xaml"; Expect = $false }
    )
    foreach ($row in $table) {
        $hit = @($row.Path) | Where-Object { $_ -match (ConvertTo-WatchRegex $row.Pattern $base) }
        if ([bool]$hit -ne $row.Expect) { $failures.Add("glob $($row.Pattern) 对 $($row.Path) 应$(if (-not $row.Expect) { '不' })命中") }
    }
    # Select-AffectedViews：defaults 继承、命中文件与视图一起返回。
    $config = @{
        defaults = @{ watch = @('common/**') }
        views = @{
            Order = @{ watch = @('src/Order/**') }
            Broken = @{ watch = @('src/Broken/**/*.txt') }
            Common = @{ }
        }
    }
    $selection = Select-AffectedViews $config $base @("$base/src/Order/a.xaml", "$base/common/x.xaml")
    if ("$(@($selection.Views) | Sort-Object)" -ne 'Common Order') { $failures.Add("应命中 Order 与继承 defaults 的 Common：$(@($selection.Views) -join ', ')") }
    if (@($selection.Hits).Count -ne 2) { $failures.Add("Hits 应含两个命中文件：$(@($selection.Hits) -join ', ')") }
    $none = Select-AffectedViews $config $base @("$base/src/Other/b.xaml")
    if ($none.Views.Count -ne 0) { $failures.Add("无命中时应返回空视图列表：$($none.Views -join ', ')") }
    $failures
}

# AntigravityInstall.ps1（安装 / 卸载的两个 module，直测不跑脚本）：安装与卸载严格互逆，
# 保留用户其他条目，损坏配置备份后重建；skill 挂载 junction 与卸载。
function Test-AntigravityInstall($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\AntigravityInstall.ps1')
    $dir = Join-Path $ArtifactsDir "$($case.Name)-config"
    $null = New-Item -ItemType Directory -Path $dir
    $configPath = Join-Path $dir 'mcp_config.json'

    # 安装到空目录：创建配置与条目。
    Set-McpServerEntry $configPath $true 'C:/plugin/mcp/start.ps1'
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    if ($config.mcpServers['agent-render'].args[-1] -ne 'C:/plugin/mcp/start.ps1') {
        $failures.Add("安装应写入指向 start.ps1 的条目：$($config | ConvertTo-Json -Compress -Depth 5)")
    }

    # 已有其他服务器条目：安装只增我们的键，卸载只删我们的键，其余保留。
    $other = '{"mcpServers":{"other-server":{"command":"node","args":["s.js"]}}}'
    Set-Content -LiteralPath $configPath -Value $other
    Set-McpServerEntry $configPath $true 'C:/plugin/mcp/start.ps1'
    Set-McpServerEntry $configPath $false 'C:/plugin/mcp/start.ps1'
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    if ($config.mcpServers.Contains('agent-render')) { $failures.Add('卸载后不应残留我们的条目') }
    if (-not $config.mcpServers.Contains('other-server')) { $failures.Add('卸载不应影响其他服务器条目') }

    # 原配置损坏：备份为 .bak 后重建，不静默丢弃。
    Set-Content -LiteralPath $configPath -Value '{broken json'
    Set-McpServerEntry $configPath $true 'C:/plugin/mcp/start.ps1'
    if (-not (Test-Path -LiteralPath "$configPath.bak")) { $failures.Add('损坏的配置应备份为 .bak') }
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    if (-not $config.mcpServers.Contains('agent-render')) { $failures.Add('损坏后应重建为有效配置') }

    # skill 挂载：NTFS 上得到 junction；卸载后目标消失、源目录不动。
    $source = Join-Path $ArtifactsDir "$($case.Name)-skill-src"
    $null = New-Item -ItemType Directory -Path $source
    Set-Content -LiteralPath (Join-Path $source 'SKILL.md') -Value '# test'
    $target = Join-Path $dir 'skills\agent-render'
    $mode = Mount-Skill $target $source
    if (-not (Test-Path -LiteralPath (Join-Path $target 'SKILL.md'))) { $failures.Add("挂载后目标应可读（mode=$mode）") }
    Unmount-Skill $target
    if (Test-Path -LiteralPath $target) { $failures.Add('卸载后目标应不存在') }
    if (-not (Test-Path -LiteralPath (Join-Path $source 'SKILL.md'))) { $failures.Add('卸载不应影响源目录') }
    # 目标已是普通目录（copy 回退的结果）时，重复挂载应先清掉旧副本。
    $null = New-Item -ItemType Directory -Path $target
    Set-Content -LiteralPath (Join-Path $target 'stale.txt') -Value 'x'
    Mount-Skill $target $source | Out-Null
    if (Test-Path -LiteralPath (Join-Path $target 'stale.txt')) { $failures.Add('重复挂载应清理旧副本') }
    $failures
}

# HostFrameworks.ps1（宿主 TFM / 位数推断）：fixtures 三变体直测，不必起渲染；错误分支与回落规则一并覆盖。
function Test-HostFrameworks($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\HostFrameworks.ps1')
    # -Quick 不构建 fixtures；这里按需自建三种变体（与用例主体共用同一产物目录）。
    if (-not $samples['net472']) {
        foreach ($variant in @(
                @{ Name = 'net472'; Args = @('-f', 'net472') },
                @{ Name = 'net472-x86'; Args = @('-f', 'net472', '-p:PlatformTarget=x86') },
                @{ Name = 'net8'; Args = @('-f', 'net8.0-windows') })) {
            $out = Join-Path $ArtifactsDir "fixtures\$($variant.Name)"
            $log = Join-Path $ArtifactsDir "fixtures-$($variant.Name).log"
            & dotnet build $sampleProject -c Release --nologo --no-incremental -o $out @($variant.Args) *> $log
            if ($LASTEXITCODE -ne 0) { Get-Content -LiteralPath $log -Tail 30; $failures.Add("样例程序集构建失败：$($variant.Name)"); continue }
            $samples[$variant.Name] = Join-Path $out 'SampleViews.dll'
        }
        if ($failures.Count -gt 0) { return $failures }
    }
    # 表：程序集变体 → 期望 TFM / 位数。
    $table = @(
        @{ Sample = 'net472'; ExpectTfm = 'net472'; ExpectPlatform = 'AnyCPU' }
        @{ Sample = 'net472-x86'; ExpectTfm = 'net472'; ExpectPlatform = 'x86' }
        @{ Sample = 'net8'; ExpectTfm = 'net8.0-windows'; ExpectPlatform = 'AnyCPU' }
    )
    foreach ($row in $table) {
        $actual = Get-HostFrameworks $samples[$row.Sample] $null $null
        if ($actual.TargetFramework -ne $row.ExpectTfm -or $actual.Platform -ne $row.ExpectPlatform) {
            $failures.Add("$($row.Sample)：期望 $($row.ExpectTfm) / $($row.ExpectPlatform)，实际 $($actual.TargetFramework) / $($actual.Platform)")
        }
    }
    # 显式参数可引用时采用；不可引用（版本不足 / 位数不符）时报错。
    $chosen = Get-HostFrameworks $samples['net472'] 'net48' 'x86'
    if ($chosen.TargetFramework -ne 'net48') { $failures.Add("显式 -TargetFramework net48 应采用：$($chosen.TargetFramework)") }
    foreach ($bad in @(@{ Tfm = 'net6.0-windows'; Platform = $null; Expect = '不能引用面向' }, @{ Tfm = $null; Platform = 'x64'; Expect = '不一致' })) {
        try {
            $null = Get-HostFrameworks $samples['net472-x86'] $bad.Tfm $bad.Platform
            $failures.Add("net472-x86 + Tfm=$($bad.Tfm) Platform=$($bad.Platform) 应报错")
        } catch {
            if ($_.Exception.Message -notlike "*$($bad.Expect)*") { $failures.Add("报错信息不明确：$($_.Exception.Message)") }
        }
    }
    # Framework 与 .NET 不得混载。
    try {
        $null = Get-HostFrameworks @($samples['net472'], $samples['net8']) $null $null
        $failures.Add('Framework 与 .NET 程序集混载应报错')
    } catch {
        if ($_.Exception.Message -notlike '*不能在同一宿主中加载*') { $failures.Add("混载报错不明确：$($_.Exception.Message)") }
    }
    # 无业务程序集时默认 net8.0-windows（内置样例路径）。
    $default = Get-HostFrameworks @() $null $null
    if ($default.TargetFramework -ne 'net8.0-windows' -or $default.Platform -ne 'AnyCPU') { $failures.Add("无程序集应默认 net8.0-windows / AnyCPU：$($default.TargetFramework) / $($default.Platform)") }
    $failures
}

# 宿主纯逻辑单元测试（BindingIssues / Json）：改解析与序列化逻辑时先跑这里，快于端到端。
function Test-LogicTests($case) {
    $failures = [Collections.Generic.List[string]]::new()
    # 只看退出码不够：过滤条件写错 / discovery 失效时没跑任何测试也可能返回 0。
    $output = & dotnet test (Join-Path $root 'tests\AgentRenderLogic.Tests\AgentRenderLogic.Tests.csproj') -c Release --nologo 2>&1 | ForEach-Object { "$_" }
    $output | Where-Object { $_ -match '^\s+Failed |error ' } | ForEach-Object { $failures.Add($_) }
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0 -and $failures.Count -eq 0) { $failures.Add("单元测试退出码 $exitCode") }
    # 只在退出码为 0 时校验执行数量：退出码非 0 时已经有失败结论，不必再叠一条。
    $passed = 0
    foreach ($line in $output) {
        if ($line -match 'Passed:\s*(\d+)') { $passed = [int]$Matches[1] }
    }
    if ($exitCode -eq 0 -and $passed -lt 10) { $failures.Add("单元测试实际只执行了 $passed 个用例（期望 ≥10）：dotnet test 可能没真正跑测试") }
    $failures
}

# Stop hook：改动 watch 覆盖的文件后，绑定错误阻止结束；同一份改动不重复拦截；改动正常视图时放行。
function Test-Hook($case) {
    $failures = [Collections.Generic.List[string]]::new()
    # 中文目录：hook 的输入（cwd）与 git 输出必须按 UTF-8 解码，否则找不到 wpf-render.json、匹配不到改动。
    $dir = New-PresetProject "$($case.Name)-中文目录"
    foreach ($file in 'src/Order/a.txt', 'src/Broken/b.txt') {
        $path = Join-Path $dir $file
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
        Set-Content -LiteralPath $path -Value 'v1'
    }
    $null = & git -C $dir init -q 2>&1
    $null = & git -C $dir -c user.name=test -c user.email=test@example.com add -A 2>&1
    $null = & git -C $dir -c user.name=test -c user.email=test@example.com commit -q -m init 2>&1
    $hook = Join-Path $root 'hooks\verify-on-stop.ps1'
    $trustScript = Join-Path $root 'scripts\trust-project.ps1'
    $session = 'test-' + [guid]::NewGuid().ToString('N')
    $payload = @{ cwd = $dir; session_id = $session; stop_hook_active = $false; hook_event_name = 'Stop' } | ConvertTo-Json -Compress
    $invoke = { (($payload | & pwsh -NoProfile -NonInteractive -File $hook) -join "`n").Trim() }
    # 授权记录写到测试目录，不影响本机。
    $previousTrust = $env:WPF_RENDER_TRUST_FILE
    $env:WPF_RENDER_TRUST_FILE = Join-Path $ArtifactsDir "$($case.Name)-trust.json"
    try {

    Set-Content -LiteralPath (Join-Path $dir 'src/Broken/b.txt') -Value 'v2'
    # 未授权：不执行构建与渲染，只提示一次如何授权。
    $untrusted = (((@{ cwd = $dir; session_id = "$session-untrusted" } | ConvertTo-Json -Compress) | & pwsh -NoProfile -NonInteractive -File $hook) -join '').Trim()
    $notice = try { $untrusted | ConvertFrom-Json } catch { $null }
    if ($notice.decision -or $notice.systemMessage -notlike '*trust-project.ps1*') { $failures.Add("未授权时应只提示授权方法：$untrusted") }
    if (Test-Path -LiteralPath (Join-Path $dir 'bin')) { $failures.Add('未授权时不应执行 build') }
    $null = & $trustScript -Path $dir

    $first = & $invoke
    $decision = try { $first | ConvertFrom-Json } catch { $null }
    if ($decision.decision -ne 'block' -or $decision.reason -notlike '*CustomerNmae*') { $failures.Add("改动 Broken 后应阻止结束并给出绑定结论：$first") }
    $second = & $invoke
    # 只看输出为空不够：hook 崩溃时也没有标准输出。
    if ($second -or $LASTEXITCODE -ne 0) { $failures.Add("同一份改动不应重复拦截：$second（退出码 $LASTEXITCODE）") }

    $null = & git -C $dir checkout -q -- src/Broken/b.txt 2>&1
    Set-Content -LiteralPath (Join-Path $dir 'src/Order/a.txt') -Value 'v2'
    $third = & $invoke
    if ($third -like '*"decision"*' -or $third -notlike '*Order*') { $failures.Add("改动正常视图时应放行并报告通过：$third") }

    $unrelated = @{ cwd = $ArtifactsDir; session_id = $session } | ConvertTo-Json -Compress
    $quiet = (($unrelated | & pwsh -NoProfile -NonInteractive -File $hook) -join '').Trim()
    if ($quiet -or $LASTEXITCODE -ne 0) { $failures.Add("没有 wpf-render.json 的目录应静默退出：$quiet（退出码 $LASTEXITCODE）") }

    # 授权后修改配置（例如 build 命令）：授权失效，提示重新授权。
    Add-Content -LiteralPath (Join-Path $dir 'wpf-render.json') -Value ' '
    Set-Content -LiteralPath (Join-Path $dir 'src/Broken/b.txt') -Value 'v3'
    $changed = (((@{ cwd = $dir; session_id = "$session-changed" } | ConvertTo-Json -Compress) | & pwsh -NoProfile -NonInteractive -File $hook) -join '').Trim()
    $changedNotice = try { $changed | ConvertFrom-Json } catch { $null }
    if ($changedNotice.decision -or $changedNotice.systemMessage -notlike '*修改*') { $failures.Add("配置修改后应要求重新授权：$changed") }
    }
    finally { $env:WPF_RENDER_TRUST_FILE = $previousTrust }
    $failures
}

# Avalonia 宿主：松散 AXAML、绑定日志、PNG、stack 摘要，以及本期明确拒绝的 steps。
function Test-Avalonia($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $xaml = Join-Path $ArtifactsDir "$($case.Name).axaml"
    @'
<Border xmlns="https://github.com/avaloniaui" Background="White" Width="400" Height="200">
  <TextBlock Name="BrokenText" FontSize="24" Text="{Binding MissingProperty}" Margin="24" />
</Border>
'@ | Set-Content -LiteralPath $xaml -Encoding utf8

    $outDir = & $oneStep -Stack avalonia -NoCache -Xaml $xaml -DataContextType System.Object -Width 400 -Height 200 6> $null
    $exitCode = $LASTEXITCODE
    $summary = if (Test-Path -LiteralPath (Join-Path "$outDir" 'summary.json')) {
        Get-Content -LiteralPath (Join-Path "$outDir" 'summary.json') -Raw | ConvertFrom-Json
    }
    $manifest = if (Test-Path -LiteralPath (Join-Path "$outDir" 'manifest.json')) {
        Get-Content -LiteralPath (Join-Path "$outDir" 'manifest.json') -Raw | ConvertFrom-Json
    }
    if ($exitCode -ne 2) { $failures.Add("绑定错误渲染退出码期望 2，实际 $exitCode") }
    if ($summary.status -ne 'binding-issues') { $failures.Add("Avalonia status 期望 binding-issues，实际 $($summary.status)") }
    if ($manifest.stack -ne 'avalonia' -or $summary.stack -ne 'avalonia') { $failures.Add('结果未标记 stack=avalonia') }
    if ($summary.bindingTraceVerified -ne $true) { $failures.Add('Avalonia 绑定监听自检未命中') }
    if (-not (@($summary.bindingIssues) -match 'MissingProperty')) { $failures.Add('Avalonia 绑定摘要中没有 MissingProperty') }
    if (-not $summary.snapshot -or -not (Test-Path -LiteralPath $summary.snapshot)) { $failures.Add('Avalonia 缺少 snapshot.png') }

    # -Element 找不到时与 WPF 一致：整次渲染失败（退出码 1），错误中列出可用名称。复用刚生成的宿主，不再构建。
    $missingOut = & $renderer -HarnessDir (Split-Path -Parent "$outDir") -NoBuild -Stack avalonia -Width 400 -Height 200 -Element NoSuchElement 6> $null
    $missingExit = $LASTEXITCODE
    $missing = Get-Content -LiteralPath (Join-Path "$missingOut" 'summary.json') -Raw | ConvertFrom-Json
    if ($missingExit -ne 1 -or "$($missing.status)" -notlike 'failed*' -or -not (@($missing.error) -match 'BrokenText')) {
        $failures.Add("Avalonia -Element 找不到时应失败并列出可用名称，实际 $($missing.status) / $missingExit：$($missing.error)")
    }

    $stepsOut = & $oneStep -Stack avalonia -NoCache -Steps '[{"name":"unsupported","focus":{"element":"x"}}]' 6> $null
    $stepsExit = $LASTEXITCODE
    $stepsSummary = Get-Content -LiteralPath (Join-Path "$stepsOut" 'summary.json') -Raw | ConvertFrom-Json
    if ($stepsExit -ne 3 -or $stepsSummary.status -ne 'failed:step') {
        $failures.Add("Avalonia steps 应返回 failed:step / 3，实际 $($stepsSummary.status) / $stepsExit")
    }
    $failures
}

# Avalonia 布局与像素：模板化控件必须真的画出来；layout.json 的深度、截图坐标与五类问题与 WPF 契约一致。
function Test-AvaloniaLayout($case) {
    $failures = [Collections.Generic.List[string]]::new()
    Add-Type -AssemblyName System.Drawing

    # 内置样例：Button 的底色必须出现在截图里（此前游离控件没有模板，按钮整块空白而状态仍是 ok）。
    $outDir = & $oneStep -Stack avalonia -NoCache -Width 400 -Height 220 6> $null
    $layout = Get-Content -LiteralPath (Join-Path "$outDir" 'layout.json') -Raw | ConvertFrom-Json
    $summary = Get-Content -LiteralPath (Join-Path "$outDir" 'summary.json') -Raw | ConvertFrom-Json
    $button = @($layout.nodes | Where-Object type -eq 'Button')[0]
    if (-not $button) { $failures.Add('layout.json 中没有 Button 节点') }
    else {
        $bitmap = [Drawing.Bitmap]::new($summary.snapshot)
        try {
            $pixel = $bitmap.GetPixel([int]$button.rect[0] + 6, [int]$button.rect[1] + 6)
            if ($pixel.R -gt 245 -and $pixel.G -gt 245 -and $pixel.B -gt 245) { $failures.Add("Button 区域仍是背景色（$($pixel.Name)）：模板化控件没有渲染") }
        }
        finally { $bitmap.Dispose() }
    }
    $maxDepth = ($layout.nodes | Measure-Object -Property depth -Maximum).Maximum
    if ($maxDepth -lt 2) { $failures.Add("layout.json 节点深度应反映视觉树层级，最大深度只有 $maxDepth") }
    $title = @($layout.nodes | Where-Object { $_.type -eq 'TextBlock' })[0]
    if ($title -and ([int]$title.rect[0] -ne 32 -or [int]$title.rect[1] -ne 32)) {
        $failures.Add("TextBlock 的矩形应是截图坐标 32,32，实际 $($title.rect -join ',')")
    }

    # 布局问题夹具：五类问题全部检出，坐标与计数不随 DPI 变化。
    $outDir = & $oneStep -Stack avalonia -NoCache -Xaml (Join-Path $fixtures 'avalonia-layout-problems.axaml') -Width 400 -Height 200 6> $null
    $problems = Get-Content -LiteralPath (Join-Path "$outDir" 'layout.json') -Raw | ConvertFrom-Json
    if ($problems.issueCount -ne 5) { $failures.Add("布局问题期望 5 条，实际 $($problems.issueCount)") }
    $found = @($problems.issues | ForEach-Object { "$($_.kind):$($_.element)" })
    foreach ($item in $layoutProblemKinds) {
        if (-not ($found | Where-Object { $_.StartsWith($item, [StringComparison]::Ordinal) })) { $failures.Add("缺少布局问题 $item") }
    }

    # -Element 成功路径（以前只测了「找不到」）：矩形是截图坐标，位图宽度按 DPI 放大。
    $elementOut = & $oneStep -Stack avalonia -NoCache -Xaml (Join-Path $fixtures 'avalonia-layout-problems.axaml') -Element OkButton -Dpi 144 -Width 400 -Height 200 6> $null
    $elementSummary = Get-Content -LiteralPath (Join-Path "$elementOut" 'summary.json') -Raw | ConvertFrom-Json
    $elementManifest = Get-Content -LiteralPath (Join-Path "$elementOut" 'manifest.json') -Raw | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { $failures.Add("Avalonia -Element 成功渲染的退出码期望 0，实际 $LASTEXITCODE（$($elementSummary.error -join '; ')）") }
    if ((@($elementManifest.elementRectDip) -join ',') -ne '10,110,100,36') {
        $failures.Add("Avalonia 元素矩形期望 10,110,100,36，实际 $(@($elementManifest.elementRectDip) -join ',')")
    }
    if ($elementSummary.elementSnapshot) {
        $elementWidth = Get-PngWidth $elementSummary.elementSnapshot
        if ($elementWidth -ne 150) { $failures.Add("Avalonia element.png 宽度期望 150（100 DIP × 144 DPI），实际 $elementWidth") }
    }
    else { $failures.Add('Avalonia -Element 没有产出 element.png') }
    $failures
}

# WinForms 本期只支持 layout-only：交互步骤由宿主拒绝（failed:step / 3），松散 XAML 在脚本层就拒绝。
function Test-WinFormsSteps($case) {
    $failures = [Collections.Generic.List[string]]::new()
    # 脚本抛异常或产物缺失时不能把整轮用例一起带走（$ErrorActionPreference='Stop'）。
    try {
        $outDir = & $oneStep -Stack winforms -NoCache -Steps '[{"name":"unsupported","focus":{"element":"x"}}]' 6> $null
        $exitCode = $LASTEXITCODE
        $summary = Get-Content -LiteralPath (Join-Path "$outDir" 'summary.json') -Raw | ConvertFrom-Json
        if ($exitCode -ne 3 -or $summary.status -ne 'failed:step') {
            $failures.Add("WinForms steps 应返回 failed:step / 3，实际 $($summary.status) / $exitCode：$($summary.error -join '; ')")
        }
    }
    catch { $failures.Add("WinForms steps 用例失败：$($_.Exception.Message)") }
    $failures
}

# -Xaml 与 winforms 同用：render.ps1 在生成宿主前就报错，不浪费一次构建。
function Test-WinFormsXamlRejected($case) {
    $failures = [Collections.Generic.List[string]]::new()
    try {
        $null = & $oneStep -Stack winforms -NoCache -Xaml (Join-Path $fixtures 'ok.xaml') 6> $null
        $failures.Add('-Xaml 与 winforms 同用应在脚本层报错')
    }
    catch { if ($_.Exception.Message -notmatch 'Xaml') { $failures.Add("XAML 拒绝的报错不明确：$($_.Exception.Message)") } }
    $failures
}

# 授权：agent-render.json 与旧的 wpf-render.json 都能授权、修改后失效、撤销，旧授权库一次性迁入。
function Test-TrustConfig($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $trustScript = Join-Path $root 'scripts\trust-project.ps1'
    $saved = @{ Agent = $env:AGENT_RENDER_TRUST_FILE; Wpf = $env:WPF_RENDER_TRUST_FILE }
    $env:AGENT_RENDER_TRUST_FILE = Join-Path $ArtifactsDir "$($case.Name)-trust.json"
    $env:WPF_RENDER_TRUST_FILE = $null
    try {
        . (Join-Path $root 'scripts\TrustStore.ps1')
        foreach ($name in 'agent-render.json', 'wpf-render.json') {
            $dir = Join-Path $ArtifactsDir "$($case.Name)-$($name -replace '\.json$')"
            $null = New-Item -ItemType Directory -Path $dir -Force
            $config = Join-Path $dir $name
            Set-Content -LiteralPath $config -Value '{ "verifyOnStop": true, "views": {} }'
            $null = & $trustScript -Path $dir
            if ((Get-ProjectTrust $config) -ne 'trusted') { $failures.Add("$name：授权后应为 trusted") }
            Add-Content -LiteralPath $config -Value ' '
            if ((Get-ProjectTrust $config) -ne 'changed') { $failures.Add("$name：修改后应为 changed") }
            $null = & $trustScript -Path $dir -Revoke
            if ((Get-ProjectTrust $config) -ne 'untrusted') { $failures.Add("$name：撤销后应为 untrusted") }
        }
    }
    catch { $failures.Add("授权流程异常：$($_.Exception.Message)") }
    finally { $env:AGENT_RENDER_TRUST_FILE = $saved.Agent; $env:WPF_RENDER_TRUST_FILE = $saved.Wpf }
    $failures
}

# 技术栈判定：显式值校验；Avalonia 宿主的 TFM 推断拒绝 .NET Framework。
function Test-StackRules($case) {
    $failures = [Collections.Generic.List[string]]::new()
    . (Join-Path $root 'scripts\Stack.ps1')
    if ((Get-AgentRenderStack @() 'Avalonia') -ne 'avalonia') { $failures.Add('显式 -Stack 应忽略大小写并优先') }
    if ((Get-AgentRenderStack @() 'WinForms') -ne 'winforms') { $failures.Add('显式 -Stack WinForms 应判为 winforms') }
    if ((Get-AgentRenderStack @() $null) -ne 'wpf') { $failures.Add('没有程序集时默认 wpf') }
    try { $null = Get-AgentRenderStack @() 'winui'; $failures.Add('未知技术栈应报错') } catch { }
    $info = Get-AvaloniaHostInfo @() $null $null
    if ($info.TargetFramework -ne 'net8.0' -or $info.AvaloniaVersion -ne '12.1.4') { $failures.Add("默认宿主应为 net8.0 + Avalonia 12.1.4，实际 $($info.TargetFramework) / $($info.AvaloniaVersion)") }
    try { $null = Get-AvaloniaHostInfo @() 'net8.0-windows' $null; $failures.Add('Avalonia 宿主不应接受 -windows TFM') } catch { }
    # 真实程序集的 AssemblyRef 判定（此前把 MetadataReader 的属性当方法调用，只有传入程序集时才会炸）。
    if ($samples['net8']) {
        $detected = Get-AgentRenderStack @($samples['net8']) $null
        if ($detected -ne 'wpf') { $failures.Add("WPF 样例程序集应判为 wpf，实际 $detected") }
    }
    # 只引用 System.Windows.Forms 的业务程序集判为 winforms；同一程序集若还引用 PresentationFramework 仍按 WPF（上面那条）。
    if ($samples['winforms-net8']) {
        $detected = Get-AgentRenderStack @($samples['winforms-net8']) $null
        if ($detected -ne 'winforms') { $failures.Add("WinForms 样例程序集应判为 winforms，实际 $detected") }
    }
    # 11 / 12 双档：两代程序集各自选中对应基线；混引必须报错。
    # 11 档以前直接 ``continue`` 静默跳过（干净机器上永远不跑），现在缺包先还原，仍缺则算失败。
    $avalonia11 = Join-Path $HOME '.nuget\packages\avalonia\11.3.22\lib\net8.0\Avalonia.Controls.dll'
    $avalonia12 = Join-Path $HOME '.nuget\packages\avalonia\12.1.4\lib\net8.0\Avalonia.Controls.dll'
    if (-not (Test-Path -LiteralPath $avalonia11)) {
        $refsProject = Join-Path $fixtures 'Avalonia11Refs\Avalonia11Refs.csproj'
        $restoreLog = Join-Path $ArtifactsDir 'avalonia11-restore.log'
        & dotnet restore $refsProject --nologo *> $restoreLog
        if (-not (Test-Path -LiteralPath $avalonia11)) {
            $failures.Add("无法准备 Avalonia 11.3.22 程序集（需联网还原，日志 $restoreLog）：11 档用例不可跳过")
        }
    }
    foreach ($row in @(@($avalonia11, '11.3.22'), @($avalonia12, '12.1.4'))) {
        if (-not (Test-Path -LiteralPath $row[0])) { $failures.Add("缺少 Avalonia $($row[1]) 程序集：$($row[0])"); continue }
        $detected = Get-AgentRenderStack @($row[0]) $null
        if ($detected -ne 'avalonia') { $failures.Add("Avalonia $($row[1]) 程序集应判为 avalonia，实际 $detected") }
        $info = Get-AvaloniaHostInfo @($row[0]) $null $null
        if ($info.TargetFramework -ne 'net8.0') { $failures.Add("Avalonia $($row[1]) 程序集的宿主 TFM 期望 net8.0，实际 $($info.TargetFramework)") }
        if ($info.AvaloniaVersion -ne $row[1]) { $failures.Add("Avalonia $($row[1]) 程序集的宿主包版本期望 $($row[1])，实际 $($info.AvaloniaVersion)") }
    }
    if ((Test-Path -LiteralPath $avalonia11) -and (Test-Path -LiteralPath $avalonia12)) {
        try { $null = Get-AvaloniaHostInfo @($avalonia11, $avalonia12) $null $null; $failures.Add('Avalonia 11 与 12 混引应报错') } catch { }
    }
    if ((Test-Path -LiteralPath $avalonia12) -and $samples['net8']) {
        try { $null = Get-AgentRenderStack @($avalonia12, $samples['net8']) $null; $failures.Add('WPF 与 Avalonia 混合引用应报错') } catch { }
    }
    $failures
}

# render.ps1：同一配置第二次应复用缓存宿主并跳过构建；业务程序集更新后应重新构建。
function Test-Cache($case) {
    $failures = [Collections.Generic.List[string]]::new()
    $source = Join-Path $ArtifactsDir "$($case.Name)-src"
    Copy-Item -LiteralPath (Split-Path -Parent $samples['net8']) -Destination $source -Recurse
    $params = @{ AssemblyPath = Join-Path $source 'SampleViews.dll'; CacheRoot = Join-Path $ArtifactsDir "$($case.Name)-cache" } + $case.OneStep
    $runs = foreach ($step in 'first', 'cached', 'changed') {
        if ($step -eq 'changed') { (Get-Item -LiteralPath $params.AssemblyPath).LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(1) }
        $outDir = & $oneStep @params 6> $null
        [pscustomobject]@{ Step = $step; OutDir = "$outDir"; ExitCode = $LASTEXITCODE; Built = Test-Path -LiteralPath (Join-Path "$outDir" 'build.log') }
    }
    foreach ($run in $runs) {
        $expectBuilt = $run.Step -ne 'cached'
        if ($run.ExitCode -ne 0) { $failures.Add("$($run.Step)：退出码 $($run.ExitCode)（outDir=$($run.OutDir)）") }
        if ($run.Built -ne $expectBuilt) { $failures.Add("$($run.Step)：期望$(if ($expectBuilt) { '' } else { '不' })构建，实际$(if ($run.Built) { '' } else { '未' })构建") }
    }
    $harnessDirs = @($runs | ForEach-Object { Split-Path -Parent $_.OutDir } | Select-Object -Unique)
    if ($harnessDirs.Count -ne 1) { $failures.Add("三次渲染应复用同一宿主，实际：$($harnessDirs -join ', ')") }
    $failures
}

function Test-Case($case) {
    if ($case.Kind) { return & "Test-$($case.Kind)" $case }
    $failures = [Collections.Generic.List[string]]::new()
    $generate = @{ WorkDir = Join-Path $ArtifactsDir "harness\$($case.Name)" }
    # 技术栈要同时交给生成器（选宿主源码与 UseWPF / UseWindowsForms）与渲染器（错误摘要里标出实际的栈）。
    if ($case.Stack) { $generate.Stack = $case.Stack }
    if ($case.Generate) { $generate += $case.Generate }
    $assemblies = @($case.Samples) + @($case.Sample) | Where-Object { $_ } | ForEach-Object { $samples[$_] }
    if ($assemblies) { $generate.AssemblyPath = @($assemblies) }

    try { $harness = & $generator @generate }
    catch {
        if ($case.ExpectGenerateError -and $_.Exception.Message -like "*$($case.ExpectGenerateError)*") { return $failures }
        $failures.Add("生成器异常：$($_.Exception.Message)"); return $failures
    }
    if ($case.ExpectGenerateError) { $failures.Add("生成器应报错（$($case.ExpectGenerateError)），但成功生成了工程"); return $failures }

    $render = @{ HarnessDir = $harness.WorkDir }
    if ($case.Stack) { $render.Stack = $case.Stack }
    if ($case.Render) { $render += $case.Render }
    $outDir = & $renderer @render 6> $null
    $exitCode = $LASTEXITCODE
    $summaryPath = Join-Path "$outDir" 'summary.json'
    if (-not (Test-Path -LiteralPath $summaryPath)) { $failures.Add("缺少 summary.json（outDir=$outDir）"); return $failures }
    $summary = Get-Content -LiteralPath $summaryPath -Raw | ConvertFrom-Json
    $manifestPath = Join-Path $outDir 'manifest.json'
    $manifest = if (Test-Path -LiteralPath $manifestPath) { Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json }
    $layoutPath = Join-Path $outDir 'layout.json'
    $layout = if (Test-Path -LiteralPath $layoutPath) { Get-Content -LiteralPath $layoutPath -Raw | ConvertFrom-Json }

    $actual = @{
        exitCode = $exitCode; status = $summary.status; sourceViewType = $summary.sourceViewType; mode = $summary.mode
        pixelSize = $summary.pixelSize; actualSizeDip = $summary.actualSizeDip; background = $summary.background
        harnessTfm = $harness.TargetFramework; harnessPlatform = $harness.Platform
        targetFramework = $manifest.targetFramework; processArchitecture = $manifest.processArchitecture
        layoutIssueCount = $summary.layoutIssueCount; toolVersion = $summary.toolVersion; stack = $summary.stack
        # manifest 自己写的 stack 才算数：summary.stack 在 manifest 缺失时会回落到命令行传入的 -Stack。
        manifestStack = $manifest.stack; bindingIssueCount = $summary.bindingIssueCount
    }
    foreach ($key in $case.Expect.Keys) {
        $expected = $case.Expect[$key]
        switch ($key) {
            'bindingIssuePattern' {
                if (-not (@($summary.bindingIssues) -match [regex]::Escape($expected))) { $failures.Add("绑定问题中没有 $expected") }
            }
            'layoutIssues' {
                # 形如 kind:元素前缀，按 layout.json 的 issues 逐条匹配。
                $found = @($layout.issues | Where-Object { $_ } | ForEach-Object { "$($_.kind):$($_.element)" })
                foreach ($item in $expected) {
                    if (-not ($found | Where-Object { $_.StartsWith($item, [StringComparison]::Ordinal) })) { $failures.Add("缺少布局问题 $item") }
                }
            }
            'elementWidthDip' {
                if ("$(@($manifest.elementRectDip)[2])" -ne "$expected") { $failures.Add("元素宽度期望 $expected，实际 $(@($manifest.elementRectDip)[2])") }
            }
            'elementRectDip' {
                if ((@($manifest.elementRectDip) -join ',') -ne $expected) { $failures.Add("元素矩形期望 $expected，实际 $(@($manifest.elementRectDip) -join ',')") }
            }
            'elementPixelWidth' {
                $width = if ($summary.elementSnapshot) { Get-PngWidth $summary.elementSnapshot }
                if ("$width" -ne "$expected") { $failures.Add("element.png 宽度期望 $expected，实际 $width") }
            }
            'errorPattern' {
                if (-not (@($summary.error) -match [regex]::Escape($expected))) { $failures.Add("error 中没有 $expected") }
            }
            'warningPresent' {
                # DPI ≠ 96 时宿主把位图放大，warning 必须说明「按 96 DPI 布局后缩放」。
                if ("$($summary.warning)" -notmatch '96 DPI') { $failures.Add("summary.warning 应说明按 96 DPI 布局后缩放，实际：$($summary.warning)") }
            }
            'layoutText' {
                if (-not (@($layout.nodes) | Where-Object { "$($_.text)" -like "*$expected*" })) { $failures.Add("layout.json 中没有文本 $expected") }
            }
            'runtimePattern' {
                if ("$($manifest.runtime)" -notmatch $expected) { $failures.Add("runtime：期望匹配 $expected，实际 $($manifest.runtime)") }
            }
            default {
                if ("$($actual[$key])" -ne "$expected") { $failures.Add("$key：期望 $expected，实际 $($actual[$key])") }
            }
        }
    }
    # 成功渲染时必须有 PNG，且绑定监听自检命中。
    if ($exitCode -in 0, 2) {
        if (-not $summary.snapshot -or -not (Test-Path -LiteralPath $summary.snapshot)) { $failures.Add('缺少 snapshot.png') }
        if ($summary.bindingTraceVerified -ne $true) { $failures.Add('绑定监听自检未命中') }
        # 图片本体也要验：尺寸、非空白、透明度。个别用例（如故意全空白的视图）可用 NoPixelCheck 关掉。
        if (-not $case.NoPixelCheck) { foreach ($line in @(Test-SnapshotPixels $manifest $summary)) { $failures.Add($line) } }
    }
    if ($failures.Count -gt 0) {
        $failures.Add("outDir=$outDir")
        foreach ($line in @($summary.error) + @($summary.buildErrors) + @($summary.layoutIssues)) { if ($line) { $failures.Add("  $line") } }
    }
    $failures
}

$results = foreach ($case in $cases) {
    if ($Quick -and -not $case.Quick) { continue }
    if ($case.Name -notlike $Filter) { continue }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $failures = @(Test-Case $case)
    $result = [pscustomobject]@{
        Case = $case.Name; Result = if ($failures.Count) { 'FAIL' } else { 'PASS' }
        Seconds = [math]::Round($timer.Elapsed.TotalSeconds, 1); Details = $failures -join [Environment]::NewLine
    }
    Write-Host ('{0,-4} {1} ({2}s)' -f $result.Result, $result.Case, $result.Seconds)
    if ($failures.Count) { $failures | ForEach-Object { Write-Host "     $_" } }
    $result
}

$failed = @($results | Where-Object Result -eq 'FAIL')
Write-Host ''
Write-Host ("{0} 通过，{1} 失败；产物：{2}" -f ($results.Count - $failed.Count), $failed.Count, $ArtifactsDir)
if (-not $failed -and -not $KeepArtifacts -and -not $userArtifacts) { Remove-Item -LiteralPath $ArtifactsDir -Recurse -Force }
exit $(if ($failed) { 1 } else { 0 })
