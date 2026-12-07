# harness.json 的唯一写入形状。new-agent-harness.ps1 与 render.ps1 的缓存路径都走这里，避免两边各写一遍十一个键。
function Write-HarnessConfig {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Stack,
        [string]$ViewType,
        [string]$Xaml,
        [string]$DataContextType,
        [string]$DataContextFactory,
        [string[]]$ResourceDictionary = @(),
        # 业务程序集的完整路径；写入时只留文件名（不含扩展名）。
        [string[]]$AssemblyPath = @(),
        # Rust / GPUI 宿主字段
        [string]$CargoManifest,
        [string]$Package,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        [string[]]$Features = @(),
        [string]$TargetDir,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations
    )
    $config = [ordered]@{
        stack = $Stack
        viewType = if ($ViewType) { $ViewType } else { $null }
        xaml = if ($Xaml) { $Xaml } else { $null }
        dataContextType = if ($DataContextType) { $DataContextType } else { $null }
        dataContextFactory = if ($DataContextFactory) { $DataContextFactory } else { $null }
        resourceDictionaries = @($ResourceDictionary)
        assemblies = @($AssemblyPath | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
        steps = $Steps
        continueOnError = [bool]$ContinueOnError
        animations = $Animations
    }
    if ($Stack -eq 'gpui') {
        $config.cargoManifest = if ($CargoManifest) { $CargoManifest } else { $null }
        $config.package = if ($Package) { $Package } else { $null }
        $config.viewFactory = if ($ViewFactory) { $ViewFactory } else { $null }
        $config.assetsFactory = if ($AssetsFactory) { $AssetsFactory } else { $null }
        $config.features = @($Features)
        $config.targetDir = if ($TargetDir) { $TargetDir } else { $null }
    }
    [IO.File]::WriteAllText($Path, ($config | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
}
