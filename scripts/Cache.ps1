#requires -Version 7.0
# 宿主缓存的键、构建戳与过期清理 —— render.ps1 使用，缓存策略只在这里定义。
# 策略：同一组 程序集路径 + TFM + 位数 + 工具版本 复用 %TEMP%\agent-render-cache 下的同一宿主；
# 缓存目录名为 16 位十六进制键；同一键的并发渲染由 Local\agent-render-<键> 互斥量保护（render.ps1 持有）。

# 工具版本键：生成器与宿主模板的内容哈希，加 TFM / 位数 / Avalonia 包版本 / 工厂 / 程序集 / 编排脚本。
# 模板或脚本更新后自动换新缓存。
# AssetsDirs 是模板目录列表（技术栈自己的目录加共享目录），不再是单一的 assets 根；调用方必须传绝对路径。
# ToolScripts 是编排层自身的脚本与 VERSION：只改推断规则（TFM、位数、Avalonia 基线）而不改模板时，
# 旧宿主也必须失效，否则修复要等到业务 dll 变化才生效。
# 通用缓存键：生成器与宿主模板的内容哈希，加工具链归一化键片段、输入路径与编排脚本。
function Get-AgentRenderCacheKey([string]$GeneratorPath, [string[]]$AssetsDirs,
    [string[]]$KeyParts = @(), [string[]]$InputPaths = @(), [string[]]$ToolScripts = @()) {
    $toolFiles = @($GeneratorPath) + @($AssetsDirs | ForEach-Object {
            Get-ChildItem -LiteralPath $_ -File -Recurse | Where-Object { $_.Extension -in '.cs', '.rs', '.toml' -and $_.FullName -notmatch '\\target\\' }
        } | Sort-Object FullName | ForEach-Object FullName) +
        @($ToolScripts | Sort-Object)
    $keySource = [Text.StringBuilder]::new()
    foreach ($file in $toolFiles) { $null = $keySource.AppendLine((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash) }
    $normalized = @($KeyParts | ForEach-Object { $_.Trim().ToLowerInvariant() })
    $null = $keySource.AppendLine(($normalized -join ';'))
    foreach ($inputPath in $InputPaths | Sort-Object) { $null = $keySource.AppendLine($inputPath.ToLowerInvariant()) }
    $keyStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($keySource.ToString()))
    (Get-FileHash -InputStream $keyStream -Algorithm SHA256).Hash.Substring(0, 16).ToLowerInvariant()
}

# 兼容既有 .NET 调用方与测试：按 TFM / 位数 / Avalonia 版本 / 工厂拼出键片段并委托 Get-AgentRenderCacheKey。
function Get-WpfRenderCacheKey([string]$GeneratorPath, [string[]]$AssetsDirs,
    [string]$TargetFramework, [string]$Platform, [string]$AvaloniaVersion, [string]$FactoryFile, [string[]]$AssemblyPaths,
    [string[]]$ToolScripts = @()) {
    Get-AgentRenderCacheKey $GeneratorPath $AssetsDirs `
        @("tfm=$TargetFramework", "platform=$Platform", "avalonia=$AvaloniaVersion", "factory=$FactoryFile") `
        $AssemblyPaths $ToolScripts
}

# 构建会连同依赖一起复制，所以记录业务程序集所在目录中全部 dll / exe 的大小与修改时间；
# ViewFactory.cs 编进宿主：内容变化时需要重新构建。
function Get-WpfRenderBuildStamps([string[]]$AssemblyPaths, [string]$FactorySource) {
    @($AssemblyPaths | ForEach-Object { Split-Path -Parent $_ } | Sort-Object -Unique |
        ForEach-Object { Get-ChildItem -LiteralPath $_ -File | Where-Object Extension -in '.dll', '.exe' } |
        Sort-Object FullName | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) +
    "factory|$((Get-FileHash -LiteralPath $FactorySource -Algorithm SHA256).Hash)"
}

# 清理过期缓存与渲染结果。只删除能立即拿到互斥量的目录：拿不到说明另一个进程正在使用它。
# 只处理本工具创建的缓存目录（16 位十六进制名称且含 cache.json 或 RenderHarness.csproj）：-CacheRoot 可能指向共享目录。
function Remove-ExpiredWpfRenderCache([string]$CacheRoot, [string]$CurrentWorkDir, [int]$RetentionDays,
    [string[]]$ProjectMarkers = @('RenderHarness.csproj', 'Cargo.toml')) {
    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    foreach ($dir in Get-ChildItem -LiteralPath $CacheRoot -Directory) {
        if ($dir.FullName -eq $CurrentWorkDir -or $dir.Name -notmatch '^[0-9a-f]{16}$') { continue }
        $stamp = Join-Path $dir.FullName 'cache.json'
        $hasStamp = Test-Path -LiteralPath $stamp
        $hasProject = [bool]($ProjectMarkers | Where-Object { Test-Path -LiteralPath (Join-Path $dir.FullName $_) } | Select-Object -First 1)
        if (-not $hasStamp -and -not $hasProject) { continue }
        $lastUsed = if ($hasStamp) { (Get-Item -LiteralPath $stamp).LastWriteTime } else { $dir.LastWriteTime }
        if ($lastUsed -ge $cutoff) { continue }
        $lock = [Threading.Mutex]::new($false, "Local\agent-render-$($dir.Name)")
        try {
            $acquired = try { $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $true }
            if ($acquired) {
                try { Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue }
                finally { $lock.ReleaseMutex() }
            }
        }
        finally { $lock.Dispose() }
    }
    Get-ChildItem -LiteralPath $CurrentWorkDir -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'render-*' -or $_.Name -like 'matrix-*' } |
        Where-Object { $_.LastWriteTime -lt $cutoff } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}

# -NoCache 的一次性宿主（%TEMP%\agent-render-<32 位 hex>）、构建失败保留的日志、hook 的状态目录都不在缓存根里，
# 以前只增不减。只动本工具自己的命名，且只删超过保留天数没有写过的。
function Remove-ExpiredRenderScratch([int]$RetentionDays) {
    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    $temp = [IO.Path]::GetTempPath()
    foreach ($dir in @(Get-ChildItem -LiteralPath $temp -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^agent-render-[0-9a-f]{32}$' -and $_.LastWriteTime -lt $cutoff })) {
        try { Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
    Get-ChildItem -LiteralPath $temp -File -Filter 'agent-render-build-*.log' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } | Remove-Item -Force -ErrorAction SilentlyContinue
}
