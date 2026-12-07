#requires -Version 7.0
# GIF 导出纯规划模块（in-process，不依赖 FFmpeg）：
# 负责帧选择、路径边界检查、PNG IHDR 尺寸校验、DPI 元素裁剪、滤镜构造与厘秒级 ffconcat 时间轴量化。
. (Join-Path $PSScriptRoot 'Results.ps1')

function Resolve-RenderCapture([string]$Path, [string]$OriginalDir, [string]$CurrentDir) {
    $relative = if ([IO.Path]::IsPathRooted($Path)) {
        [IO.Path]::GetRelativePath($OriginalDir, $Path)
    } else { $Path }
    $resolved = [IO.Path]::GetFullPath($relative, $CurrentDir)
    $location = [IO.Path]::GetRelativePath($CurrentDir, $resolved)
    if ([IO.Path]::IsPathRooted($location) -or $location -eq '..' -or $location -match '^\.\.[/\\]') {
        throw "截图路径不在渲染输出目录中：$Path"
    }
    $resolved
}

function Get-PngSize([string]$Path) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try { $header = $reader.ReadBytes(24) }
    finally { $reader.Dispose() }
    if ($header.Length -lt 24 -or [Convert]::ToBase64String($header, 0, 8) -ne 'iVBORw0KGgo=' -or
        [Text.Encoding]::ASCII.GetString($header, 12, 4) -ne 'IHDR') {
        throw "不是有效的 PNG 截图：$Path"
    }
    [pscustomobject]@{
        Width = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($header, 16))
        Height = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($header, 20))
    }
}

function Resolve-ElementCrop([string]$ElementName, [int]$PaddingDip, [string]$CurrentDir, [object[]]$SelectedFrames, [int]$SourceWidth, [int]$SourceHeight) {
    $manifestPath = Join-Path $CurrentDir 'manifest.json'
    $manifest = $null
    $dpi = 96.0
    if (Test-Path -LiteralPath $manifestPath) {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($manifest.dpi) { $dpi = [double]$manifest.dpi }
    }
    $scale = $dpi / 96.0
    $rect = $null
    $candidates = [Collections.Generic.List[string]]::new()
    $layoutPaths = [Collections.Generic.List[string]]::new()
    foreach ($frame in $SelectedFrames) {
        $dir = [IO.Path]::GetDirectoryName($frame.Path)
        $stepLayout = Join-Path $dir 'layout.json'
        if ((Test-Path -LiteralPath $stepLayout) -and -not $layoutPaths.Contains($stepLayout)) {
            $layoutPaths.Add($stepLayout)
        }
    }
    $rootLayout = Join-Path $CurrentDir 'layout.json'
    if ((Test-Path -LiteralPath $rootLayout) -and -not $layoutPaths.Contains($rootLayout)) {
        $layoutPaths.Add($rootLayout)
    }
    foreach ($layoutPath in $layoutPaths) {
        $layout = Get-Content -LiteralPath $layoutPath -Raw | ConvertFrom-Json
        foreach ($node in @($layout.nodes)) {
            if ($node.name -and -not $candidates.Contains($node.name)) { $candidates.Add($node.name) }
            if ($node.name -ceq $ElementName) {
                $rect = @($node.rect)
                break
            }
        }
        if ($null -ne $rect) { break }
    }
    if ($null -eq $rect -and $null -ne $manifest -and $manifest.element -eq $ElementName -and $manifest.elementRectDip) {
        $rect = @($manifest.elementRectDip)
    }
    if ($null -eq $rect) {
        $available = if ($candidates.Count -gt 0) { ($candidates | Select-Object -First 30) -join ', ' } else { '无' }
        throw "在渲染布局中找不到 x:Name 为 $ElementName 的元素。可用名称：$available"
    }
    if ($rect.Count -ne 4 -or [double]$rect[2] -le 0 -or [double]$rect[3] -le 0) {
        throw "元素 $ElementName 当前渲染尺寸为空，无法裁剪。"
    }
    $padPx = [int][math]::Ceiling($PaddingDip * $scale)
    $x = [math]::Max(0, [int][math]::Floor([double]$rect[0] * $scale) - $padPx)
    $y = [math]::Max(0, [int][math]::Floor([double]$rect[1] * $scale) - $padPx)
    $right = [math]::Min($SourceWidth, [int][math]::Ceiling(([double]$rect[0] + [double]$rect[2]) * $scale) + $padPx)
    $bottom = [math]::Min($SourceHeight, [int][math]::Ceiling(([double]$rect[1] + [double]$rect[3]) * $scale) + $padPx)
    $w = $right - $x
    $h = $bottom - $y
    if ($w -le 0 -or $h -le 0) {
        throw "元素 $ElementName 裁剪范围超出视口（${SourceWidth}×${SourceHeight}）。"
    }
    "${w}:${h}:${x}:${y}"
}

function New-GifExportPlan {
    param(
        [string]$RenderDir,
        [string[]]$Step,
        [string]$Element,
        [int]$Padding = 0,
        [bool]$HasPadding = $false,
        [string[]]$FramePaths,
        [int]$FrameDelayMs = 80,
        [bool]$HasExplicitFrameDelay = $false,
        [int[]]$FrameDurationsMs,
        [bool]$HasFrameDurations = $false,
        [int]$StartHoldMs = 0,
        [int]$EndHoldMs = 0,
        [string]$Crop,
        [int]$MaxWidth = 0,
        [ValidateSet('full', 'diff')][string]$PaletteMode = 'full',
        [ValidateSet('bayer', 'floyd_steinberg', 'sierra2_4a', 'none')][string]$Dither = 'bayer'
    )
    if ($HasPadding -and -not $Element) { throw '-Padding 需配合 -Element 使用。' }
    if ($Element -and $Crop) { throw '-Element 与 -Crop 不能同时使用。' }
    if ($MaxWidth -gt 0 -and $MaxWidth -lt 16) { throw '-MaxWidth 至少为 16 像素。' }

    $frames = [Collections.Generic.List[object]]::new()
    $currentDir = $null
    if ($RenderDir) {
        $currentDir = (Resolve-Path -LiteralPath $RenderDir).ProviderPath
        $result = Read-WpfRenderResult $currentDir
        if ($result.kind -ne 'render') { throw '请指定单次渲染结果目录。矩阵结果可选择其中一个组合的 outDir。' }
        $summary = $result.raw
        $originalDir = if ($summary.outDir) { $summary.outDir } else { $currentDir }
        $capturedSteps = @($summary.steps | Where-Object { $_.status -eq 'ok' -and ($_.frames -or $_.snapshot) })
        $selectedSteps = if ($Step) {
            foreach ($name in $Step) {
                $stepMatches = @($capturedSteps | Where-Object { $_.name -ceq $name })
                if ($stepMatches.Count -ne 1) { throw "没有找到唯一且带截图的成功步骤：$name" }
                $stepMatches[0]
            }
        } else {
            if ($summary.snapshot) {
                $frames.Add([pscustomobject]@{ Path = Resolve-RenderCapture $summary.snapshot $originalDir $currentDir; Duration = $FrameDelayMs })
            }
            $capturedSteps
        }
        foreach ($entry in $selectedSteps) {
            if ($entry.frames) {
                $shots = @($entry.frames)
                for ($i = 0; $i -lt $shots.Count; $i++) {
                    $duration = $FrameDelayMs
                    if (-not $HasExplicitFrameDelay -and $i + 1 -lt $shots.Count) {
                        $duration = [math]::Max(10, $shots[$i + 1].atMs - $shots[$i].atMs)
                    }
                    $frames.Add([pscustomobject]@{ Path = Resolve-RenderCapture $shots[$i].snapshot $originalDir $currentDir; Duration = $duration })
                }
            } else {
                $frames.Add([pscustomobject]@{ Path = Resolve-RenderCapture $entry.snapshot $originalDir $currentDir; Duration = $FrameDelayMs })
            }
        }
    } else {
        foreach ($path in $FramePaths) {
            $frames.Add([pscustomobject]@{ Path = (Resolve-Path -LiteralPath $path).ProviderPath; Duration = $FrameDelayMs })
        }
    }
    if ($frames.Count -lt 2) { throw '导出动图需要至少两帧 PNG。' }
    if ($HasFrameDurations) {
        if ($FrameDurationsMs.Count -ne $frames.Count) { throw 'FrameDurationsMs 的项目数必须等于帧数。' }
        for ($i = 0; $i -lt $frames.Count; $i++) {
            if ($FrameDurationsMs[$i] -lt 10 -or $FrameDurationsMs[$i] -gt 60000) { throw '每帧时长必须在 10 至 60000 毫秒之间。' }
            $frames[$i].Duration = $FrameDurationsMs[$i]
        }
    }
    $frames[0].Duration += $StartHoldMs
    $frames[-1].Duration += $EndHoldMs

    $sourceSize = Get-PngSize $frames[0].Path
    foreach ($frame in $frames | Select-Object -Skip 1) {
        $size = Get-PngSize $frame.Path
        if ($size.Width -ne $sourceSize.Width -or $size.Height -ne $sourceSize.Height) { throw "截图尺寸与首帧不一致：$($frame.Path)" }
    }
    $resolvedCrop = $Crop
    if ($Element) {
        $resolvedCrop = Resolve-ElementCrop $Element $Padding $currentDir $frames.ToArray() $sourceSize.Width $sourceSize.Height
    }
    $width = $sourceSize.Width
    $height = $sourceSize.Height
    $filters = [Collections.Generic.List[string]]::new()
    if ($resolvedCrop) {
        $width, $height, $x, $y = $resolvedCrop.Split(':') | ForEach-Object { [int]$_ }
        if ([long]$x + $width -gt $sourceSize.Width -or [long]$y + $height -gt $sourceSize.Height) {
            throw "裁剪范围超出截图尺寸（$($sourceSize.Width)×$($sourceSize.Height)）：$resolvedCrop"
        }
        $filters.Add("crop=${resolvedCrop}:exact=1")
    }
    $filters.Add('format=rgba')
    if ($MaxWidth -gt 0 -and $width -gt $MaxWidth) {
        $scaledHeight = [math]::Max(1, [int][math]::Round($height * ($MaxWidth / [double]$width)))
        $width = $MaxWidth
        $height = $scaledHeight
        $filters.Add("scale=${width}:${height}:flags=lanczos")
    }
    $ditherOption = switch ($Dither) {
        'bayer' { 'dither=bayer:bayer_scale=3' }
        default { "dither=$Dither" }
    }
    [pscustomobject]@{
        Frames = $frames.ToArray()
        Width = $width
        Height = $height
        Crop = if ($resolvedCrop) { $resolvedCrop } else { $null }
        NormalizationFilter = $filters -join ','
        PaletteFilter = "[0:v]split[stats][pixels];[stats]palettegen=stats_mode=${PaletteMode}[palette];[pixels][palette]paletteuse=${ditherOption}:diff_mode=rectangle"
    }
}

# 按厘秒（10ms）量化累计时间轴，并可选按相邻哈希合并静止帧；返回 ffconcat 行、末帧延时与总时长。
function Build-GifConcatTimeline {
    param(
        [Parameter(Mandatory)][object[]]$Entries,
        [switch]$MergeStaticFrames
    )
    $timeline = [Collections.Generic.List[object]]::new()
    foreach ($entry in $Entries) {
        if ($MergeStaticFrames) {
            if ($timeline.Count -gt 0 -and $timeline[-1].Hash -eq $entry.Hash) {
                $timeline[-1].Duration += $entry.Duration
                continue
            }
            $timeline.Add([pscustomobject]@{ File = $entry.File; Duration = [long]$entry.Duration; Hash = $entry.Hash })
        } else {
            $timeline.Add([pscustomobject]@{ File = $entry.File; Duration = [long]$entry.Duration })
        }
    }
    if ($MergeStaticFrames -and $timeline.Count -lt 2) {
        throw '合并静止帧后不足两帧（画面未发生变化），无法导出动图。'
    }

    $concat = [Collections.Generic.List[string]]::new()
    $concat.Add('ffconcat version 1.0')
    $cumulativeMs = 0L
    $previousCentiseconds = 0L
    $delay = 0L
    foreach ($item in $timeline) {
        $cumulativeMs += $item.Duration
        $centiseconds = [long][math]::Round($cumulativeMs / 10.0, [MidpointRounding]::AwayFromZero)
        $delay = $centiseconds - $previousCentiseconds
        $previousCentiseconds = $centiseconds
        $concat.Add("file $($item.File)")
        $concat.Add('option framerate 100')
        $concat.Add('duration ' + ($delay / 100.0).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture))
    }
    [pscustomobject]@{
        Timeline = $timeline.ToArray()
        ConcatLines = $concat.ToArray()
        FinalDelayCentiseconds = $delay
        TotalDurationMs = $previousCentiseconds * 10
    }
}
