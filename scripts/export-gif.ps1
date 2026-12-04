#requires -Version 7.0
# 将已有的渲染帧或有序 PNG 导出为循环 GIF。
[CmdletBinding(DefaultParameterSetName = 'Render')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Render')][string]$RenderDir,
    [Parameter(ParameterSetName = 'Render')][string[]]$Step,
    [Parameter(ParameterSetName = 'Render')][string]$Element,
    [Parameter(ParameterSetName = 'Render')][ValidateRange(0, 500)][int]$Padding = 0,
    [Parameter(Mandatory, ParameterSetName = 'Png')][ValidateNotNullOrEmpty()][string[]]$FramePaths,
    [Parameter(Mandatory)][string]$OutputPath,
    [ValidateRange(10, 60000)][int]$FrameDelayMs = 80,
    [int[]]$FrameDurationsMs,
    [ValidateRange(0, 60000)][int]$StartHoldMs = 0,
    [ValidateRange(0, 60000)][int]$EndHoldMs = 0,
    [ValidatePattern('^[1-9][0-9]*:[1-9][0-9]*:[0-9]+:[0-9]+$')][string]$Crop,
    [ValidateRange(0, 6000)][int]$MaxWidth = 0,
    [ValidateSet('full', 'diff')][string]$PaletteMode = 'full',
    [ValidateSet('bayer', 'floyd_steinberg', 'sierra2_4a', 'none')][string]$Dither = 'bayer',
    [switch]$MergeStaticFrames,
    [string]$FfmpegPath
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
. (Join-Path $PSScriptRoot 'Results.ps1')

if ($PSBoundParameters.ContainsKey('Padding') -and -not $Element) {
    throw '-Padding 需配合 -Element 使用。'
}
if ($Element -and $Crop) {
    throw '-Element 与 -Crop 不能同时使用。'
}
if ($MaxWidth -gt 0 -and $MaxWidth -lt 16) {
    throw '-MaxWidth 至少为 16 像素。'
}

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

$frames = [Collections.Generic.List[object]]::new()
$currentDir = $null
$summary = $null
if ($PSCmdlet.ParameterSetName -eq 'Render') {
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
                if (-not $PSBoundParameters.ContainsKey('FrameDelayMs') -and $i + 1 -lt $shots.Count) {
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
if ($PSBoundParameters.ContainsKey('FrameDurationsMs')) {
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
if ($Element) {
    $Crop = Resolve-ElementCrop $Element $Padding $currentDir $frames.ToArray() $sourceSize.Width $sourceSize.Height
}
$width = $sourceSize.Width
$height = $sourceSize.Height
$filters = [Collections.Generic.List[string]]::new()
if ($Crop) {
    $width, $height, $x, $y = $Crop.Split(':') | ForEach-Object { [int]$_ }
    if ([long]$x + $width -gt $sourceSize.Width -or [long]$y + $height -gt $sourceSize.Height) {
        throw "裁剪范围超出截图尺寸（$($sourceSize.Width)×$($sourceSize.Height)）：$Crop"
    }
    $filters.Add("crop=${Crop}:exact=1")
}
$filters.Add('format=rgba')
if ($MaxWidth -gt 0 -and $width -gt $MaxWidth) {
    $scaledHeight = [math]::Max(1, [int][math]::Round($height * ($MaxWidth / [double]$width)))
    $width = $MaxWidth
    $height = $scaledHeight
    $filters.Add("scale=${width}:${height}:flags=lanczos")
}
$normalizationFilter = $filters -join ','
$ditherOption = switch ($Dither) {
    'bayer' { 'dither=bayer:bayer_scale=3' }
    default { "dither=$Dither" }
}
$paletteFilter = "[0:v]split[stats][pixels];[stats]palettegen=stats_mode=${PaletteMode}[palette];[pixels][palette]paletteuse=${ditherOption}:diff_mode=rectangle"

$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
if ([IO.Path]::GetExtension($OutputPath) -ne '.gif') { throw '输出文件名须以 .gif 结尾。' }
if (Test-Path -LiteralPath $OutputPath) { throw "输出路径已存在：$OutputPath" }
$ffmpeg = if ($FfmpegPath) { (Resolve-Path -LiteralPath $FfmpegPath).ProviderPath } else {
    (Get-Command ffmpeg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ffmpeg) { throw '未找到 FFmpeg。请将 ffmpeg 加入 PATH，或用 -FfmpegPath 指定其可执行文件。' }

function Invoke-GifFfmpeg([string]$Phase, [string[]]$Arguments) {
    $log = & $ffmpeg -nostdin -hide_banner -loglevel error -xerror @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg ${Phase}失败：$($log -join [Environment]::NewLine)" }
    $log
}

$work = Join-Path ([IO.Path]::GetTempPath()) ('agent-render-gif-' + [guid]::NewGuid().ToString('N'))
$parent = [IO.Path]::GetDirectoryName($OutputPath)
$temporaryGif = Join-Path $parent ('.agent-render-' + [guid]::NewGuid().ToString('N') + '.gif')
[void][IO.Directory]::CreateDirectory($work)
try {
    [void][IO.Directory]::CreateDirectory($parent)
    for ($i = 0; $i -lt $frames.Count; $i++) {
        $source = 'source-{0:000000}.png' -f $i
        [IO.File]::Copy($frames[$i].Path, (Join-Path $work $source))
    }

    # 调色板滤镜会缓存整段动画，先把每帧解码为无压缩 RGBA（PAM 省去中间 PNG 压缩开销），避免像素格式变化重建滤镜并丢掉缓存。
    $null = Invoke-GifFfmpeg 'PNG 解码' @(
        '-err_detect', 'explode', '-filter_threads', '2', '-framerate', '100', '-start_number', '0',
        '-i', (Join-Path $work 'source-%06d.png'), '-vf', $normalizationFilter,
        '-fps_mode', 'passthrough', '-c:v', 'pam', '-threads', '2',
        '-start_number', '0', '-n', (Join-Path $work 'frame-%06d.pam')
    )
    $normalizedCount = @([IO.Directory]::EnumerateFiles($work, 'frame-*.pam')).Count
    if ($normalizedCount -ne $frames.Count) { throw "PNG 解码帧数不符：预期 $($frames.Count)，实际 $normalizedCount。" }

    $timeline = [Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $frames.Count; $i++) {
        $file = 'frame-{0:000000}.pam' -f $i
        $duration = $frames[$i].Duration
        if ($MergeStaticFrames) {
            $hash = (Get-FileHash -LiteralPath (Join-Path $work $file) -Algorithm SHA256).Hash
            if ($timeline.Count -gt 0 -and $timeline[-1].Hash -eq $hash) {
                $timeline[-1].Duration += $duration
                continue
            }
            $timeline.Add([pscustomobject]@{ File = $file; Duration = $duration; Hash = $hash })
        } else {
            $timeline.Add([pscustomobject]@{ File = $file; Duration = $duration })
        }
    }
    if ($MergeStaticFrames -and $timeline.Count -lt 2) {
        throw '合并静止帧后不足两帧（画面未发生变化），无法导出动图。'
    }

    $concat = [Collections.Generic.List[string]]::new()
    $concat.Add('ffconcat version 1.0')
    $cumulativeMs = 0L
    $previousCentiseconds = 0L
    foreach ($entry in $timeline) {
        $cumulativeMs += $entry.Duration
        $centiseconds = [long][math]::Round($cumulativeMs / 10.0, [MidpointRounding]::AwayFromZero)
        $delay = $centiseconds - $previousCentiseconds
        $previousCentiseconds = $centiseconds
        # 固定的相对文件名可用于 concat 清单，即使原路径含空格、引号或中文。
        $concat.Add("file $($entry.File)")
        $concat.Add('option framerate 100')
        $concat.Add('duration ' + ($delay / 100.0).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture))
    }
    $list = Join-Path $work 'frames.ffconcat'
    [IO.File]::WriteAllLines($list, $concat)

    $null = Invoke-GifFfmpeg 'GIF 编码' @(
        '-filter_complex_threads', '2', '-f', 'concat', '-safe', '0', '-protocol_whitelist', 'file',
        '-i', $list, '-filter_complex', $paletteFilter, '-fps_mode', 'passthrough',
        '-enc_time_base', '1:100', '-loop', '0', '-final_delay', "$delay", '-n', $temporaryGif
    )

    $progress = Invoke-GifFfmpeg 'GIF 校验' @(
        '-ignore_loop', '1', '-min_delay', '0', '-i', $temporaryGif,
        '-fps_mode', 'passthrough', '-progress', 'pipe:1', '-nostats', '-f', 'null', '-'
    )
    $reportedCount = $progress | Select-String -Pattern '^frame=\s*(\d+)\s*$' | Select-Object -Last 1
    if (-not $reportedCount) { throw 'FFmpeg 未返回 GIF 解码帧数。' }
    $actualCount = [int]$reportedCount.Matches[0].Groups[1].Value
    if ($actualCount -ne $timeline.Count) { throw "GIF 解码帧数不符：预期 $($timeline.Count)，实际 $actualCount。" }

    [IO.File]::Move($temporaryGif, $OutputPath)
    [ordered]@{
        status = 'ok'
        gif = $OutputPath
        frameCount = $actualCount
        sourceFrameCount = $frames.Count
        durationMs = $previousCentiseconds * 10
        pixelSize = "${width}x${height}"
        crop = if ($Crop) { $Crop } else { $null }
    } | ConvertTo-Json
}
finally {
    if ([IO.File]::Exists($temporaryGif)) { [IO.File]::Delete($temporaryGif) }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
