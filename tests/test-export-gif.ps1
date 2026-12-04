#requires -Version 7.0
# 独立验证 GIF 导出脚本。需要 PATH 中有 FFmpeg 和 ffprobe。
[CmdletBinding()]
param([string]$ArtifactsDir)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$exporter = Join-Path $root 'scripts/export-gif.ps1'
if (-not $ArtifactsDir) { $ArtifactsDir = Join-Path ([IO.Path]::GetTempPath()) ('agent-render-gif-tests-' + [guid]::NewGuid().ToString('N')) }
$ArtifactsDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ArtifactsDir)
if (Test-Path -LiteralPath $ArtifactsDir) { throw "测试目录已存在：$ArtifactsDir" }
$ffmpeg = (Get-Command ffmpeg -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$ffprobe = (Get-Command ffprobe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source

function Assert-GifFrames([string]$Path, [int[]]$ExpectedMs, [string]$ExpectedSize) {
    $metadata = & $ffprobe -v error -show_entries 'stream=width,height:frame=pts_time,duration_time,pkt_duration_time' -of json $Path | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw "ffprobe 无法读取：$Path" }
    $actualSize = "$($metadata.streams[0].width)x$($metadata.streams[0].height)"
    if ($actualSize -ne $ExpectedSize) { throw "尺寸应为 $ExpectedSize，实际为 $actualSize" }
    $actualMs = @(foreach ($frame in $metadata.frames) {
        $duration = $frame.duration_time ?? $frame.pkt_duration_time
        [int][math]::Round([double]::Parse($duration, [Globalization.CultureInfo]::InvariantCulture) * 1000)
    })
    if (($actualMs -join ',') -ne ($ExpectedMs -join ',')) { throw "时长应为 $ExpectedMs，实际为 $actualMs 毫秒" }
}

function Get-FrameHashes([string]$Path) {
    $output = & $ffmpeg -nostdin -hide_banner -loglevel error -i $Path `
        -fps_mode passthrough -pix_fmt rgb24 -f framemd5 -
    if ($LASTEXITCODE -ne 0) { throw "无法读取测试图像：$Path" }
    $output | Where-Object { $_ -match '^\d+,' } | ForEach-Object { ($_ -split ',')[-1].Trim() }
}

[void][IO.Directory]::CreateDirectory($ArtifactsDir)
try {
    $a = Join-Path $root 'docs/images/sample-dark.png'
    $b = Join-Path $root 'docs/images/sample-light.png'
    $direct = Join-Path $ArtifactsDir '逐帧动画.gif'
    $result = & $exporter -FramePaths $a, $b, $a -FrameDurationsMs 33, 33, 33 -StartHoldMs 80 -EndHoldMs 100 `
        -Crop '127:95:3:5' -OutputPath $direct | ConvertFrom-Json
    if ($result.frameCount -ne 3 -or $result.durationMs -ne 280) { throw 'GIF 导出摘要与输入不符。' }
    Assert-GifFrames $direct @(110, 40, 130) '127x95'
    $hash = (Get-FileHash -LiteralPath $direct).Hash
    try {
        & $exporter -FramePaths $a, $b -OutputPath $direct
        throw '脚本覆盖了已有文件。'
    } catch {
        if ($_.Exception.Message -notlike '*输出路径已存在*') { throw }
    }
    if ((Get-FileHash -LiteralPath $direct).Hash -ne $hash) { throw '已有文件的内容发生变化。' }

    $render = Join-Path $ArtifactsDir "移动后的 render '结果'"
    $original = Join-Path $ArtifactsDir '最初的渲染目录'
    [void][IO.Directory]::CreateDirectory((Join-Path $render 'steps'))
    [IO.File]::Copy($a, (Join-Path $render 'snapshot.png'))
    [IO.File]::Copy($b, (Join-Path $render 'steps/frame-0000ms.png'))
    [IO.File]::Copy($a, (Join-Path $render 'steps/frame-0030ms.png'))
    [IO.File]::Copy($b, (Join-Path $render 'steps/frame-0100ms.png'))
    @{
        outDir = $original
        snapshot = Join-Path $original 'snapshot.png'
        steps = @(
            @{ name = '展开'; status = 'ok'; snapshot = 'steps/frame-0100ms.png'; frames = @(
                @{ atMs = 0; snapshot = Join-Path $original 'steps/frame-0000ms.png' }
                @{ atMs = 30; snapshot = 'steps/frame-0030ms.png' }
                @{ atMs = 100; snapshot = 'steps/frame-0100ms.png' }
            ) }
            @{ name = '省略截图'; status = 'ok' }
            @{ name = '失败'; status = 'failed'; snapshot = '未生成.png' }
        )
    } | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath (Join-Path $render 'summary.json') -Encoding utf8
    $animation = Join-Path $ArtifactsDir '展开.gif'
    $null = & $exporter -RenderDir $render -Step '展开' -EndHoldMs 140 -Crop '128:96:8:4' -OutputPath $animation
    Assert-GifFrames $animation @(30, 70, 220) '128x96'

    $all = Join-Path $ArtifactsDir '整段.gif'
    $null = & $exporter -RenderDir $render -FrameDelayMs 40 -Crop '128:96:8:4' -OutputPath $all
    Assert-GifFrames $all @(40, 40, 40, 40) '128x96'

    # 验证 -Element + -Padding 按 DPI（144 DPI = 1.5x）自动裁剪，以及 -MaxWidth 缩放与 -PaletteMode diff。
    @{ dpi = 144 } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $render 'manifest.json') -Encoding utf8
    @{ nodes = @(
        @{ name = 'TargetCard'; rect = @(10.0, 20.0, 80.0, 40.0) }
    ) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $render 'steps/layout.json') -Encoding utf8
    $autoCrop = Join-Path $ArtifactsDir '自动裁剪.gif'
    $autoResult = & $exporter -RenderDir $render -Step '展开' -Element 'TargetCard' -Padding 4 -MaxWidth 66 `
        -PaletteMode diff -Dither floyd_steinberg -OutputPath $autoCrop | ConvertFrom-Json
    # 80×1.5=120 + 左右各 4×1.5=6 -> 132×72，再按 MaxWidth=66 等比缩成 66×36。
    if ($autoResult.crop -ne '132:72:9:24' -or $autoResult.pixelSize -ne '66x36') {
        throw "自动裁剪或缩放结果不符：$($autoResult | ConvertTo-Json -Compress)"
    }
    Assert-GifFrames $autoCrop @(30, 70, 80) '66x36'

    # 验证 -MergeStaticFrames 合并相邻相同帧并累加时长。
    $merged = Join-Path $ArtifactsDir '合并静止帧.gif'
    $mergedResult = & $exporter -FramePaths $a, $a, $b, $b -FrameDurationsMs 30, 50, 40, 60 `
        -MergeStaticFrames -Dither none -OutputPath $merged | ConvertFrom-Json
    if ($mergedResult.frameCount -ne 2 -or $mergedResult.sourceFrameCount -ne 4) {
        throw "静止帧合并摘要不符：$($mergedResult | ConvertTo-Json -Compress)"
    }
    Assert-GifFrames $merged @(80, 100) "$((& $ffprobe -v error -show_entries stream=width -of default=nw=1:nk=1 $a).Trim())x$((& $ffprobe -v error -show_entries stream=height -of default=nw=1:nk=1 $a).Trim())"

    try {
        & $exporter -FramePaths $a, $a -MergeStaticFrames -OutputPath (Join-Path $ArtifactsDir '全静止.gif')
        throw '全静止帧合并后不足两帧应报错。'
    } catch {
        if ($_.Exception.Message -notlike '*不足两帧*') { throw }
    }
    try {
        & $exporter -RenderDir $render -Element 'TargetCard' -Crop '32:32:0:0' -OutputPath (Join-Path $ArtifactsDir '互斥.gif')
        throw '-Element 与 -Crop 互斥应报错。'
    } catch {
        if ($_.Exception.Message -notlike '*不能同时使用*') { throw }
    }

    $mixedPaths = @(foreach ($image in @(
        @{ Name = 'red'; Format = 'rgb24' }
        @{ Name = 'lime'; Format = 'rgba' }
        @{ Name = 'white'; Format = 'gray' }
        @{ Name = 'blue'; Format = 'rgb24' }
    )) {
        $path = Join-Path $ArtifactsDir "$($image.Name).png"
        & $ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=$($image.Name):s=64x64" `
            -vf "format=$($image.Format)" -frames:v 1 -threads 1 -update 1 -n $path
        if ($LASTEXITCODE -ne 0) { throw "无法生成 PNG 测试帧：$path" }
        $path
    })
    $mixed = Join-Path $ArtifactsDir '混合像素格式.gif'
    $mixedResult = & $exporter -FramePaths $mixedPaths -FrameDurationsMs 30, 50, 70, 90 `
        -OutputPath $mixed -FfmpegPath $ffmpeg | ConvertFrom-Json
    if ($mixedResult.frameCount -ne 4) { throw '混合 PNG 的 GIF 帧数摘要不符。' }
    Assert-GifFrames $mixed @(30, 50, 70, 90) '64x64'
    $expectedHashes = @(foreach ($path in $mixedPaths) { Get-FrameHashes $path })
    $actualHashes = @(Get-FrameHashes $mixed)
    if (($actualHashes -join ',') -ne ($expectedHashes -join ',')) {
        throw '混合 PNG 导出的四帧应按顺序保留源图颜色。'
    }

    $truncated = Join-Path $ArtifactsDir '截断.png'
    # 保留 PNG 签名和尺寸，验证像素数据损坏会在解码阶段被拦住。
    [IO.File]::WriteAllBytes($truncated, [byte[]]([IO.File]::ReadAllBytes($a)[0..23]))
    $badOutput = Join-Path $ArtifactsDir '损坏帧.gif'
    try {
        & $exporter -FramePaths $a, $b, $truncated, $a, $b -OutputPath $badOutput
        throw '应拒绝含损坏 PNG 的帧序列。'
    } catch {
        if ($_.Exception.Message -notlike '*PNG 解码失败*') { throw }
    }
    if (Test-Path -LiteralPath $badOutput) { throw '损坏 PNG 导致导出失败时仍写出了 GIF。' }
    Write-Host 'GIF 导出回归通过。' -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $ArtifactsDir -Recurse -Force
}
