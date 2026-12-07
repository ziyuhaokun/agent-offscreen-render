#requires -Version 7.0
# 将已有的渲染帧或有序 PNG 导出为循环 GIF（纯规划逻辑在 GifPlan.ps1，本脚本负责 FFmpeg 子进程执行与原子落盘）。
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
. (Join-Path $PSScriptRoot 'GifPlan.ps1')

$plan = New-GifExportPlan -RenderDir $RenderDir -Step $Step -Element $Element `
    -Padding $Padding -HasPadding:$PSBoundParameters.ContainsKey('Padding') `
    -FramePaths $FramePaths -FrameDelayMs $FrameDelayMs -HasExplicitFrameDelay:$PSBoundParameters.ContainsKey('FrameDelayMs') `
    -FrameDurationsMs $FrameDurationsMs -HasFrameDurations:$PSBoundParameters.ContainsKey('FrameDurationsMs') `
    -StartHoldMs $StartHoldMs -EndHoldMs $EndHoldMs -Crop $Crop -MaxWidth $MaxWidth `
    -PaletteMode $PaletteMode -Dither $Dither
$frames = $plan.Frames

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
        '-i', (Join-Path $work 'source-%06d.png'), '-vf', $plan.NormalizationFilter,
        '-fps_mode', 'passthrough', '-c:v', 'pam', '-threads', '2',
        '-start_number', '0', '-n', (Join-Path $work 'frame-%06d.pam')
    )
    $normalizedCount = @([IO.Directory]::EnumerateFiles($work, 'frame-*.pam')).Count
    if ($normalizedCount -ne $frames.Count) { throw "PNG 解码帧数不符：预期 $($frames.Count)，实际 $normalizedCount。" }

    $entries = @(for ($i = 0; $i -lt $frames.Count; $i++) {
        $file = 'frame-{0:000000}.pam' -f $i
        $hash = if ($MergeStaticFrames) { (Get-FileHash -LiteralPath (Join-Path $work $file) -Algorithm SHA256).Hash } else { $null }
        [pscustomobject]@{ File = $file; Duration = $frames[$i].Duration; Hash = $hash }
    })
    $built = Build-GifConcatTimeline -Entries $entries -MergeStaticFrames:$MergeStaticFrames

    $list = Join-Path $work 'frames.ffconcat'
    [IO.File]::WriteAllLines($list, $built.ConcatLines)

    $null = Invoke-GifFfmpeg 'GIF 编码' @(
        '-filter_complex_threads', '2', '-f', 'concat', '-safe', '0', '-protocol_whitelist', 'file',
        '-i', $list, '-filter_complex', $plan.PaletteFilter, '-fps_mode', 'passthrough',
        '-enc_time_base', '1:100', '-loop', '0', '-final_delay', "$($built.FinalDelayCentiseconds)", '-n', $temporaryGif
    )

    $progress = Invoke-GifFfmpeg 'GIF 校验' @(
        '-ignore_loop', '1', '-min_delay', '0', '-i', $temporaryGif,
        '-fps_mode', 'passthrough', '-progress', 'pipe:1', '-nostats', '-f', 'null', '-'
    )
    $reportedCount = $progress | Select-String -Pattern '^frame=\s*(\d+)\s*$' | Select-Object -Last 1
    if (-not $reportedCount) { throw 'FFmpeg 未返回 GIF 解码帧数。' }
    $actualCount = [int]$reportedCount.Matches[0].Groups[1].Value
    if ($actualCount -ne $built.Timeline.Count) { throw "GIF 解码帧数不符：预期 $($built.Timeline.Count)，实际 $actualCount。" }

    [IO.File]::Move($temporaryGif, $OutputPath)
    [ordered]@{
        status = 'ok'
        gif = $OutputPath
        frameCount = $actualCount
        sourceFrameCount = $frames.Count
        durationMs = $built.TotalDurationMs
        pixelSize = "$($plan.Width)x$($plan.Height)"
        crop = $plan.Crop
    } | ConvertTo-Json
}
finally {
    if ([IO.File]::Exists($temporaryGif)) { [IO.File]::Delete($temporaryGif) }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
