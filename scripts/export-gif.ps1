#requires -Version 7.0
# 将已有的渲染帧或有序 PNG 导出为循环 GIF。
[CmdletBinding(DefaultParameterSetName = 'Render')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Render')][string]$RenderDir,
    [Parameter(ParameterSetName = 'Render')][string[]]$Step,
    [Parameter(Mandatory, ParameterSetName = 'Png')][ValidateNotNullOrEmpty()][string[]]$FramePaths,
    [Parameter(Mandatory)][string]$OutputPath,
    [ValidateRange(10, 60000)][int]$FrameDelayMs = 80,
    [int[]]$FrameDurationsMs,
    [ValidateRange(0, 60000)][int]$StartHoldMs = 0,
    [ValidateRange(0, 60000)][int]$EndHoldMs = 0,
    [ValidatePattern('^[1-9][0-9]*:[1-9][0-9]*:[0-9]+:[0-9]+$')][string]$Crop,
    [string]$FfmpegPath
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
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

$frames = [Collections.Generic.List[object]]::new()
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
$width = $sourceSize.Width
$height = $sourceSize.Height
$normalizationFilter = 'format=rgba'
if ($Crop) {
    $width, $height, $x, $y = $Crop.Split(':') | ForEach-Object { [int]$_ }
    if ([long]$x + $width -gt $sourceSize.Width -or [long]$y + $height -gt $sourceSize.Height) {
        throw "裁剪范围超出截图尺寸（$($sourceSize.Width)×$($sourceSize.Height)）：$Crop"
    }
    $normalizationFilter = "crop=${Crop}:exact=1,format=rgba"
}
$paletteFilter = '[0:v]split[stats][pixels];[stats]palettegen=stats_mode=full[palette];[pixels][palette]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle'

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
    $concat = [Collections.Generic.List[string]]::new()
    $concat.Add('ffconcat version 1.0')
    $cumulativeMs = 0L
    $previousCentiseconds = 0L
    for ($i = 0; $i -lt $frames.Count; $i++) {
        # 固定的相对文件名可用于 concat 清单，即使原路径含空格、引号或中文。
        $file = 'frame-{0:000000}.png' -f $i
        $source = 'source-{0:000000}.png' -f $i
        [IO.File]::Copy($frames[$i].Path, (Join-Path $work $source))
        $cumulativeMs += $frames[$i].Duration
        $centiseconds = [long][math]::Round($cumulativeMs / 10.0, [MidpointRounding]::AwayFromZero)
        $delay = $centiseconds - $previousCentiseconds
        $previousCentiseconds = $centiseconds
        $concat.Add("file $file")
        $concat.Add('option framerate 100')
        $concat.Add('duration ' + ($delay / 100.0).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture))
    }
    $list = Join-Path $work 'frames.ffconcat'
    [IO.File]::WriteAllLines($list, $concat)

    # 调色板滤镜会缓存整段动画，先把每帧解码成 RGBA，避免像素格式变化重建滤镜并丢掉缓存。
    $null = Invoke-GifFfmpeg 'PNG 解码' @(
        '-err_detect', 'explode', '-filter_threads', '2', '-framerate', '100', '-start_number', '0',
        '-i', (Join-Path $work 'source-%06d.png'), '-vf', $normalizationFilter,
        '-fps_mode', 'passthrough', '-c:v', 'png', '-compression_level', '1', '-threads', '2',
        '-start_number', '0', '-n', (Join-Path $work 'frame-%06d.png')
    )
    $normalizedCount = @([IO.Directory]::EnumerateFiles($work, 'frame-*.png')).Count
    if ($normalizedCount -ne $frames.Count) { throw "PNG 解码帧数不符：预期 $($frames.Count)，实际 $normalizedCount。" }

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
    if ($actualCount -ne $frames.Count) { throw "GIF 解码帧数不符：预期 $($frames.Count)，实际 $actualCount。" }

    [IO.File]::Move($temporaryGif, $OutputPath)
    [ordered]@{
        status = 'ok'
        gif = $OutputPath
        frameCount = $actualCount
        durationMs = $previousCentiseconds * 10
        pixelSize = "${width}x${height}"
    } | ConvertTo-Json
}
finally {
    if ([IO.File]::Exists($temporaryGif)) { [IO.File]::Delete($temporaryGif) }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
