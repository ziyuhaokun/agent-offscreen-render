#requires -Version 7.0
# 宿主工具链统一接口（build-system seam）：收拢 dotnet 与 cargo 两个 adapter 的生命周期操作。
. (Join-Path $PSScriptRoot 'DotnetHost.ps1')
. (Join-Path $PSScriptRoot 'CargoHost.ps1')

function Get-HostToolchainProjectMarkers {
    @('RenderHarness.csproj', 'Cargo.toml')
}

function Get-HostToolchainPlan {
    param(
        [Parameter(Mandatory)]$Profile,
        [string[]]$AssemblyPath = @(),
        [string]$TargetFramework,
        [string]$Platform,
        [string]$FactoryFile,
        [string]$CargoManifest,
        [string]$Package,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        [string[]]$Features = @(),
        [bool]$NoDefaultFeatures = $false
    )
    switch ($Profile.BuildSystem) {
        'cargo' {
            return Get-CargoHostPlan -Profile $Profile -CargoManifest $CargoManifest -Package $Package `
                -ViewFactory $ViewFactory -AssetsFactory $AssetsFactory -Features $Features `
                -NoDefaultFeatures $NoDefaultFeatures -FactoryFile $FactoryFile
        }
        'dotnet' {
            return Get-DotnetHostPlan -Profile $Profile -AssemblyPath $AssemblyPath `
                -TargetFramework $TargetFramework -Platform $Platform -FactoryFile $FactoryFile
        }
        default { throw "未知宿主构建系统：$($Profile.BuildSystem)" }
    }
}

function New-HostToolchainHarness {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)]$Profile,
        [string[]]$AssemblyPath = @(),
        [string]$ViewType,
        [string]$Xaml,
        [string]$DataContextType,
        [string]$DataContextFactory,
        [string[]]$ResourceDictionary = @(),
        [string]$FactoryFile,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations = 'live'
    )
    switch ($Plan.BuildSystem) {
        'cargo' {
            return New-CargoHarness -WorkDir $WorkDir -HostInfo $Plan.HostInfo -ViewFactory $ViewFactory `
                -AssetsFactory $AssetsFactory -FactoryFile $FactoryFile -Steps $Steps `
                -ContinueOnError $ContinueOnError -Animations $Animations
        }
        'dotnet' {
            return New-DotnetHarness -WorkDir $WorkDir -Plan $Plan -Profile $Profile -AssemblyPath $AssemblyPath `
                -ViewType $ViewType -Xaml $Xaml -DataContextType $DataContextType -DataContextFactory $DataContextFactory `
                -ResourceDictionary $ResourceDictionary -FactoryFile $FactoryFile -Steps $Steps `
                -ContinueOnError $ContinueOnError -Animations $Animations
        }
        default { throw "未知宿主构建系统：$($Plan.BuildSystem)" }
    }
}

function Sync-CachedHostHarness {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)][string]$StampPath,
        [string[]]$AssemblyPath = @(),
        [string]$ViewType,
        [string]$Xaml,
        [string]$DataContextType,
        [string]$DataContextFactory,
        [string[]]$ResourceDictionary = @(),
        [string]$FactoryFile,
        [string]$ViewFactory,
        [string]$AssetsFactory,
        $Steps,
        [bool]$ContinueOnError,
        [string]$Animations = 'live'
    )
    switch ($Plan.BuildSystem) {
        'cargo' {
            return Sync-CargoCachedHarness -Plan $Plan -WorkDir $WorkDir -ViewFactory $ViewFactory `
                -AssetsFactory $AssetsFactory -FactoryFile $FactoryFile -Steps $Steps `
                -ContinueOnError $ContinueOnError -Animations $Animations
        }
        'dotnet' {
            return Sync-DotnetCachedHarness -Plan $Plan -WorkDir $WorkDir -StampPath $StampPath `
                -AssemblyPath $AssemblyPath -ViewType $ViewType -Xaml $Xaml -DataContextType $DataContextType `
                -DataContextFactory $DataContextFactory -ResourceDictionary $ResourceDictionary -FactoryFile $FactoryFile `
                -Steps $Steps -ContinueOnError $ContinueOnError -Animations $Animations
        }
        default { throw "未知宿主构建系统：$($Plan.BuildSystem)" }
    }
}

function Invoke-HostToolchainBuild {
    param(
        [Parameter(Mandatory)][string]$HarnessDir,
        [Parameter(Mandatory)][string]$OutDir,
        [switch]$NoBuild
    )
    if (Test-Path -LiteralPath (Join-Path $HarnessDir 'Cargo.toml')) {
        return Invoke-CargoBuild -HarnessDir $HarnessDir -OutDir $OutDir -NoBuild:$NoBuild
    }
    if (Test-Path -LiteralPath (Join-Path $HarnessDir 'RenderHarness.csproj')) {
        return Invoke-DotnetBuild -HarnessDir $HarnessDir -OutDir $OutDir -NoBuild:$NoBuild
    }
    throw "工程不存在：$(Join-Path $HarnessDir 'RenderHarness.csproj') 或 $(Join-Path $HarnessDir 'Cargo.toml')"
}
