# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
<#
.SYNOPSIS
    Deploys the AVD Day-2 Power Platform environment, DLP policy, optional VNet
    subnet injection, and packed solution.
.DESCRIPTION
    Validates C26 cloud boundaries, checks Power Automate/Power Platform license
    plans, optionally deploys and links a Power Platform VNet subnet injection
    enterprise policy (preferring Microsoft.PowerPlatform.EnterprisePolicies
    with Bicep fallback, while skipping unsupported US Gov regions fail-closed),
    provisions the BAP environment with async Operation-Location and
    provisioningState polling, applies the strict DLP baseline, runs a Dataverse
    Database capacity preflight before environment creation and pac solution import, and emits
    power-platform-manifest.json and power-platform-run-manifest.json.
.PARAMETER Cloud
    Target cloud environment profile (commercial or usgov) resolved via C26.
.PARAMETER EntraManifestPath
    Path to the Entra handoff manifest JSON produced by planes/entra.
.PARAMETER AzureOutputsPath
    Path to the Azure outputs JSON containing location, resource group, host pool
    ARM ID, and optional delegated subnet ID.
.PARAMETER OutputPath
    Destination path for avd-ops-power-platform-manifest/v1.
.PARAMETER RunManifestPath
    Destination path for avd-ops-power-platform-run-manifest/v1 teardown ledger.
.PARAMETER SolutionSourcePath
    Path to the unpacked Power Platform solution folder to pack and import.
.PARAMETER PackedSolutionZipPath
    Destination path for the generated solution zip archive.
.PARAMETER ProvisioningTimeoutSeconds
    Maximum seconds to wait for async BAP environment provisioning to reach Succeeded.
.PARAMETER ProvisioningPollIntervalSeconds
    Seconds between async BAP environment provisioning polls.
.PARAMETER MinDataverseCapacityMb
    Minimum available tenant Dataverse Database capacity (MB) required before
    creating an environment or running pac solution import.
.PARAMETER SecondaryDelegatedSubnetId
    Optional second delegated subnet ARM resource ID for paired-region Power
    Platform VNet subnet injection policies.
.PARAMETER SkipCapacityPreflight
    Skip the tenant Dataverse Database capacity preflight before environment creation and solution import.
.PARAMETER DryRun
    Simulate Azure, BAP, and pac CLI calls without mutating tenant resources.
.EXAMPLE
    ./Deploy-AvdPowerPlatform.ps1 -EntraManifestPath ./entra-manifest.json -AzureOutputsPath ./azure-outputs.json -DryRun
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()][ValidateSet('commercial', 'usgov')][string]$Cloud = 'commercial',
    [Parameter()][string]$EntraManifestPath = './entra-manifest.json',
    [Parameter()][string]$AzureOutputsPath = './azure-outputs.json',
    [Parameter()][string]$OutputPath = './power-platform-manifest.json',
    [Parameter()][string]$RunManifestPath = './power-platform-run-manifest.json',
    [Parameter()][string]$SolutionSourcePath = '',
    [Parameter()][string]$PackedSolutionZipPath = '',
    [Parameter()][int]$ProvisioningTimeoutSeconds = 900,
    [Parameter()][int]$ProvisioningPollIntervalSeconds = 10,
    [Parameter()][int]$MinDataverseCapacityMb = 1024,
    [Parameter()][string]$SecondaryDelegatedSubnetId = '',
    [Parameter()][switch]$SkipCapacityPreflight,
    [Parameter()][switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($SolutionSourcePath)) {
    $SolutionSourcePath = Join-Path $repoRoot 'solutions/AvdDay2Automation'
}
if ([string]::IsNullOrWhiteSpace($PackedSolutionZipPath)) {
    $outDir = Split-Path -Parent ([System.IO.Path]::GetFullPath($OutputPath))
    $PackedSolutionZipPath = Join-Path $outDir 'AvdDay2Automation.zip'
}

$isDryRun = $DryRun.IsPresent -or ($env:AVD_OPS_DRY_RUN -eq '1')
$cloudExplicit = $PSBoundParameters.ContainsKey('Cloud')

function Get-ContractPropertyValue {
    param(
        [Parameter()][object]$InputObject,
        [Parameter(Mandatory)][string]$Name
    )
    if ($null -eq $InputObject) {
        return $null
    }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $prop) {
        return $null
    }
    $val = $prop.Value
    if ($null -ne $val -and $val -is [pscustomobject] -and $null -ne $val.PSObject.Properties['value']) {
        return $val.value
    }
    return $val
}

function Resolve-AvdCloudEnvironment {
    param(
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$CloudProfile,
        [Parameter()][string]$ContractPath = (Join-Path $repoRoot 'contracts/cloud-environments.json')
    )
    if (-not (Test-Path -LiteralPath $ContractPath)) {
        throw "Cloud environments contract (C26) not found at '$ContractPath'."
    }
    $c26 = Get-Content -LiteralPath $ContractPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $entry = $null
    if ($null -ne $c26.PSObject.Properties['clouds'] -and $null -ne $c26.clouds.PSObject.Properties[$CloudProfile]) {
        $entry = $c26.clouds.$CloudProfile
    }
    if ($null -eq $entry -and $null -ne $c26.PSObject.Properties['environments']) {
        $entry = @($c26.environments | Where-Object { $_.id -eq $CloudProfile }) | Select-Object -First 1
    }
    if ($null -eq $entry) {
        throw "Cloud profile '$CloudProfile' not found in '$ContractPath'."
    }

    $bapEndpoint = [string]$entry.powerPlatform.bapEndpoint
    $pacCloud = [string]$entry.powerPlatform.pacCloud
    $dataverseSuffixes = @($entry.powerPlatform.dataverseSuffixes | ForEach-Object { [string]$_ })
    $flowEndpoint = [string]$entry.powerPlatform.flowEndpoint
    $powerPlatformSuffix = [string]$entry.powerPlatform.powerPlatformSuffix

    $vnetRegions = @()
    $hasVnetProp = $false
    if ($null -ne $entry.PSObject.Properties['capabilities'] -and $null -ne $entry.capabilities) {
        $vnetProp = $entry.capabilities.PSObject.Properties['powerPlatformVnetInjectionRegions']
        if ($null -ne $vnetProp -and $null -ne $vnetProp.Value) {
            $vnetRegions = @($vnetProp.Value | ForEach-Object { [string]$_ })
            $hasVnetProp = $true
        }
    }
    if (-not $hasVnetProp) {
        if ($CloudProfile -eq 'commercial') {
            $vnetRegions = @($entry.allowedRegions | ForEach-Object { [string]$_ })
        }
        elseif ($CloudProfile -eq 'usgov') {
            # Fallback until upstream avd-assess C26 publishes capabilities.powerPlatformVnetInjectionRegions
            $vnetRegions = @('usgovtexas', 'usgovvirginia')
        }
    }

    return [pscustomobject]@{
        id                                = $CloudProfile
        azCloudName                       = [string]$entry.azCloudName
        psEnvironmentName                 = [string]$entry.psEnvironmentName
        entraEnvironment                  = [string]$entry.entraEnvironment
        armEndpoint                       = [string]$entry.armEndpoint
        loginEndpoint                     = [string]$entry.loginEndpoint
        graphEndpoint                     = [string]$entry.graphEndpoint
        bapEndpoint                       = $bapEndpoint
        bapCanonicalEndpoint              = $bapEndpoint
        pacCloud                          = $pacCloud
        dataverseSuffixes                 = $dataverseSuffixes
        flowEndpoint                      = $flowEndpoint
        powerPlatformSuffix               = $powerPlatformSuffix
        allowedRegions                    = @($entry.allowedRegions | ForEach-Object { [string]$_ })
        defaultRegions                    = @($entry.defaultRegions | ForEach-Object { [string]$_ })
        powerPlatformVnetInjectionRegions = $vnetRegions
    }
}

function Assert-AvdCloudBoundary {
    param(
        [Parameter(Mandatory)][pscustomobject]$CloudEnv,
        [Parameter()][object]$EntraManifest,
        [Parameter()][object]$AzureRaw,
        [Parameter()][object]$AzureOutputs,
        [Parameter()][bool]$IsDryRun = $false
    )
    $entraCloud = [string](Get-ContractPropertyValue -InputObject $EntraManifest -Name 'cloud')
    $azureCloud = [string](Get-ContractPropertyValue -InputObject $AzureRaw -Name 'cloud')
    if ([string]::IsNullOrWhiteSpace($azureCloud)) {
        $azureCloud = [string](Get-ContractPropertyValue -InputObject $AzureOutputs -Name 'cloud')
    }

    if (-not [string]::IsNullOrWhiteSpace($entraCloud) -and $entraCloud -ne $CloudEnv.id) {
        throw "Cloud mismatch: entra-manifest.json declares cloud '$entraCloud', which does not match target cloud '$($CloudEnv.id)'."
    }
    if (-not [string]::IsNullOrWhiteSpace($azureCloud) -and $azureCloud -ne $CloudEnv.id) {
        throw "Cloud mismatch: azure-outputs.json declares cloud '$azureCloud', which does not match target cloud '$($CloudEnv.id)'."
    }
    if (-not [string]::IsNullOrWhiteSpace($entraCloud) -and -not [string]::IsNullOrWhiteSpace($azureCloud) -and $entraCloud -ne $azureCloud) {
        throw "Cloud mismatch: entra-manifest.json cloud '$entraCloud' does not match azure-outputs.json cloud '$azureCloud'."
    }

    $azCtxCmd = Get-Item -LiteralPath 'Function:Get-AzContext' -ErrorAction SilentlyContinue
    if ($null -eq $azCtxCmd -and -not $IsDryRun -and $null -ne (Get-Module -Name 'Az.Accounts')) {
        $azCtxCmd = Get-Command -Name 'Get-AzContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $azCtxCmd) {
        $azCtx = & $azCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $azCtx -and $azCtx.PSObject.Properties['Environment'] -and $null -ne $azCtx.Environment -and $azCtx.Environment.PSObject.Properties['Name'] -and -not [string]::IsNullOrWhiteSpace([string]$azCtx.Environment.Name)) {
            if ([string]$azCtx.Environment.Name -ne $CloudEnv.psEnvironmentName) {
                throw "Cloud mismatch: active Az PowerShell environment '$($azCtx.Environment.Name)' does not match expected '$($CloudEnv.psEnvironmentName)' for cloud '$($CloudEnv.id)'."
            }
        }
    }

    $mgCtxCmd = Get-Item -LiteralPath 'Function:Get-MgContext' -ErrorAction SilentlyContinue
    if ($null -eq $mgCtxCmd -and -not $IsDryRun -and $null -ne (Get-Module -Name 'Microsoft.Graph.Authentication')) {
        $mgCtxCmd = Get-Command -Name 'Get-MgContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $mgCtxCmd) {
        $mgCtx = & $mgCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $mgCtx -and $mgCtx.PSObject.Properties['Environment'] -and -not [string]::IsNullOrWhiteSpace([string]$mgCtx.Environment)) {
            if ([string]$mgCtx.Environment -ne $CloudEnv.entraEnvironment) {
                throw "Cloud mismatch: active Microsoft Graph environment '$($mgCtx.Environment)' does not match expected '$($CloudEnv.entraEnvironment)' for cloud '$($CloudEnv.id)'."
            }
        }
    }

    if (-not $IsDryRun -and (Get-Command -Name 'az' -ErrorAction SilentlyContinue)) {
        $activeAzCloudRaw = & az cloud show --query name -o tsv 2>$null
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($activeAzCloudRaw)) {
            $activeAzCloud = $activeAzCloudRaw.Trim()
            if ($activeAzCloud -ne $CloudEnv.azCloudName) {
                throw "Cloud mismatch: active Azure CLI cloud '$activeAzCloud' does not match expected '$($CloudEnv.azCloudName)' for cloud '$($CloudEnv.id)'."
            }
        }
    }
}

function ConvertFrom-SubnetArmId {
    param(
        [Parameter(Mandatory)][string]$SubnetId
    )
    if ($SubnetId -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/virtualNetworks/([^/]+)/subnets/([^/]+)$') {
        throw "Invalid delegated subnet ARM resource ID format: '$SubnetId'."
    }
    $subId = $Matches[1]
    $rgName = $Matches[2]
    $vnetName = $Matches[3]
    $subnetName = $Matches[4]
    return [pscustomobject]@{
        subscriptionId = $subId
        resourceGroup  = $rgName
        vnetName       = $vnetName
        vnetId         = "/subscriptions/$subId/resourceGroups/$rgName/providers/Microsoft.Network/virtualNetworks/$vnetName"
        subnetName     = $subnetName
    }
}

function Wait-BapEnvironmentProvisioning {
    param(
        [Parameter(Mandatory)][string]$BapBase,
        [Parameter(Mandatory)][string]$EnvironmentDisplayName,
        [Parameter()][string]$EnvironmentId = '',
        [Parameter()][string]$OperationLocation = '',
        [Parameter()][string]$InitialProvisioningState = '',
        [Parameter()][int]$TimeoutSeconds = 900,
        [Parameter()][int]$PollIntervalSeconds = 10
    )

    if ([string]::IsNullOrWhiteSpace($OperationLocation) -and
        ([string]::IsNullOrWhiteSpace($InitialProvisioningState) -or $InitialProvisioningState -eq 'Succeeded')) {
        return [pscustomobject]@{
            id                = $EnvironmentId
            provisioningState = 'Succeeded'
            instanceUrl       = $null
        }
    }

    $deadline = (Get-Date).AddSeconds([Math]::Max(1, $TimeoutSeconds))
    $currentOpUrl = $OperationLocation
    $currentEnvId = $EnvironmentId
    $resolvedInstanceUrl = $null
    $failedStates = @('failed', 'canceled', 'cancelled', 'error')

    while ($true) {
        if (-not [string]::IsNullOrWhiteSpace($currentOpUrl)) {
            $opRaw = & az rest --method GET --url $currentOpUrl --resource $BapBase -o json
            if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($opRaw)) {
                throw "Failed polling BAP Operation-Location '$currentOpUrl' for environment '$EnvironmentDisplayName'."
            }
            $opObj = $opRaw | ConvertFrom-Json
            $opState = [string](Get-ContractPropertyValue -InputObject $opObj -Name 'status')
            if ([string]::IsNullOrWhiteSpace($opState)) {
                $opState = [string](Get-ContractPropertyValue -InputObject $opObj -Name 'state')
            }
            if ([string]::IsNullOrWhiteSpace($opState) -and $null -ne $opObj.PSObject.Properties['properties']) {
                $opState = [string](Get-ContractPropertyValue -InputObject $opObj.properties -Name 'provisioningState')
            }
            if ($opState.ToLowerInvariant() -in $failedStates) {
                throw "BAP environment provisioning operation failed with state '$opState' for '$EnvironmentDisplayName': $opRaw"
            }
            if ($opState -eq 'Succeeded') {
                $currentOpUrl = ''
            }
        }

        $envDetail = $null
        if (-not [string]::IsNullOrWhiteSpace($currentEnvId)) {
            $getEnvUrl = "$BapBase/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments/$($currentEnvId)?api-version=2023-06-01"
            $envRaw = & az rest --method GET --url $getEnvUrl --resource $BapBase -o json
            if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($envRaw)) {
                $envDetail = $envRaw | ConvertFrom-Json
            }
        }
        else {
            $listUrl = "$BapBase/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01"
            $listRaw = & az rest --method GET --url $listUrl --resource $BapBase -o json
            if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($listRaw)) {
                $listObj = $listRaw | ConvertFrom-Json
                $envDetail = @($listObj.value | Where-Object { $_.properties.displayName -eq $EnvironmentDisplayName }) | Select-Object -First 1
                if ($null -ne $envDetail -and -not [string]::IsNullOrWhiteSpace([string]$envDetail.name)) {
                    $currentEnvId = [string]$envDetail.name
                }
            }
        }

        $envState = ''
        if ($null -ne $envDetail -and $null -ne $envDetail.PSObject.Properties['properties'] -and $null -ne $envDetail.properties) {
            $envState = [string](Get-ContractPropertyValue -InputObject $envDetail.properties -Name 'provisioningState')
            $linkedMeta = Get-ContractPropertyValue -InputObject $envDetail.properties -Name 'linkedEnvironmentMetadata'
            if ($null -ne $linkedMeta) {
                $metaUrl = [string](Get-ContractPropertyValue -InputObject $linkedMeta -Name 'instanceUrl')
                if (-not [string]::IsNullOrWhiteSpace($metaUrl)) {
                    $resolvedInstanceUrl = $metaUrl.TrimEnd('/')
                }
            }
        }

        if ($envState.ToLowerInvariant() -in $failedStates) {
            throw "Power Platform environment '$EnvironmentDisplayName' ($currentEnvId) entered failed provisioningState '$envState'."
        }
        if ($envState -eq 'Succeeded' -or ([string]::IsNullOrWhiteSpace($currentOpUrl) -and [string]::IsNullOrWhiteSpace($envState) -and -not [string]::IsNullOrWhiteSpace($currentEnvId))) {
            return [pscustomobject]@{
                id                = $currentEnvId
                provisioningState = 'Succeeded'
                instanceUrl       = $resolvedInstanceUrl
            }
        }

        if ((Get-Date) -ge $deadline) {
            throw "Timed out after ${TimeoutSeconds}s waiting for Power Platform environment '$EnvironmentDisplayName' ($currentEnvId) provisioningState to reach 'Succeeded' (last state: '$envState')."
        }
        if ($PollIntervalSeconds -gt 0) {
            Start-Sleep -Seconds $PollIntervalSeconds
        }
    }
}

function Test-DataverseCapacityPreflight {
    param(
        [Parameter(Mandatory)][pscustomobject]$CloudEnv,
        [Parameter()][object[]]$Environments = @(),
        [Parameter()][int]$MinRequiredMb = 1024,
        [Parameter()][bool]$IsDryRun = $false,
        [Parameter()][bool]$SkipCheck = $false
    )

    if ($IsDryRun) {
        return [ordered]@{
            checked         = $false
            status          = 'dry-run-skipped'
            minRequiredMb   = $MinRequiredMb
            totalDatabaseMb = $null
            usedDatabaseMb  = $null
            availableMb     = $null
        }
    }
    if ($SkipCheck) {
        return [ordered]@{
            checked         = $false
            status          = 'skipped-by-flag'
            minRequiredMb   = $MinRequiredMb
            totalDatabaseMb = $null
            usedDatabaseMb  = $null
            availableMb     = $null
        }
    }

    $ppApiBase = "https://api.$($CloudEnv.powerPlatformSuffix)"
    $capUrl = "$ppApiBase/licensing/tenantCapacity?api-version=2024-10-01"
    $capRaw = & az rest --method GET --url $capUrl --resource $ppApiBase -o json
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($capRaw)) {
        Write-Warning "Dataverse capacity preflight unavailable from '$capUrl' (exit code $LASTEXITCODE); continuing."
        return [ordered]@{
            checked         = $false
            status          = 'unavailable-in-response'
            minRequiredMb   = $MinRequiredMb
            totalDatabaseMb = $null
            usedDatabaseMb  = $null
            availableMb     = $null
        }
    }

    $capObj = $capRaw | ConvertFrom-Json
    $tenantCaps = Get-ContractPropertyValue -InputObject $capObj -Name 'tenantCapacities'
    if ($null -eq $tenantCaps -or @($tenantCaps).Count -eq 0) {
        Write-Warning "Dataverse capacity preflight returned no tenantCapacities entries from '$capUrl'; continuing."
        return [ordered]@{
            checked         = $false
            status          = 'unavailable-in-response'
            minRequiredMb   = $MinRequiredMb
            totalDatabaseMb = $null
            usedDatabaseMb  = $null
            availableMb     = $null
        }
    }

    $dbEntry = @($tenantCaps | Where-Object { $_.capacityType -eq 'Database' }) | Select-Object -First 1
    if ($null -eq $dbEntry) {
        return [ordered]@{
            checked         = $false
            status          = 'unavailable-in-response'
            minRequiredMb   = $MinRequiredMb
            totalDatabaseMb = $null
            usedDatabaseMb  = $null
            availableMb     = $null
        }
    }

    $totalDbMb = [double]$dbEntry.totalCapacity
    $consumedDbMb = 0.0
    foreach ($envItem in @($Environments)) {
        if ($null -eq $envItem -or $null -eq $envItem.PSObject.Properties['properties']) {
            continue
        }
        $envCaps = Get-ContractPropertyValue -InputObject $envItem.properties -Name 'capacity'
        foreach ($capItem in @($envCaps)) {
            if ($null -ne $capItem -and $capItem.capacityType -eq 'Database' -and $null -ne $capItem.actualConsumption) {
                $consumedDbMb += [double]$capItem.actualConsumption
            }
        }
    }

    $availableDbMb = [Math]::Round($totalDbMb - $consumedDbMb, 2)
    if ($availableDbMb -lt $MinRequiredMb) {
        throw "Dataverse capacity preflight failed: available Database capacity (${availableDbMb} MB) is below the required minimum (${MinRequiredMb} MB) for solution import."
    }

    return [ordered]@{
        checked         = $true
        status          = 'sufficient'
        minRequiredMb   = $MinRequiredMb
        totalDatabaseMb = $totalDbMb
        usedDatabaseMb  = $consumedDbMb
        availableMb     = $availableDbMb
    }
}

function ConvertTo-PackedSolutionZip {
    param(
        [Parameter(Mandatory)][string]$SourceFolder,
        [Parameter(Mandatory)][string]$DestinationZip,
        [Parameter(Mandatory)][string]$UsersGroupId,
        [Parameter(Mandatory)][string]$HostPoolArmId
    )
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $stageDir = Join-Path ([System.IO.Path]::GetTempPath()) ("avd-pp-pack-" + [guid]::NewGuid().ToString('N'))
    try {
        Copy-Item -Path $SourceFolder -Destination $stageDir -Recurse -Force

        # Inject avd_UsersGroupId
        $usersXmlPath = Join-Path $stageDir 'environmentvariabledefinitions/avd_UsersGroupId/environmentvariabledefinition.xml'
        if (Test-Path -LiteralPath $usersXmlPath) {
            [xml]$usersXml = Get-Content -LiteralPath $usersXmlPath -Raw -Encoding UTF8
            $usersXml.environmentvariabledefinition.defaultvalue = $UsersGroupId
            $usersXml.Save($usersXmlPath)
        }
        $usersJsonPath = Join-Path $stageDir 'environmentvariabledefinitions/avd_UsersGroupId/environmentvariablevalues.json'
        if (Test-Path -LiteralPath $usersJsonPath) {
            $usersJson = Get-Content -LiteralPath $usersJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $usersJson.environmentvariablevalues.environmentvariablevalue.value = $UsersGroupId
            $usersJson | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $usersJsonPath -Encoding UTF8
        }

        # Inject avd_HostPoolArmId
        $hpXmlPath = Join-Path $stageDir 'environmentvariabledefinitions/avd_HostPoolArmId/environmentvariabledefinition.xml'
        if (Test-Path -LiteralPath $hpXmlPath) {
            [xml]$hpXml = Get-Content -LiteralPath $hpXmlPath -Raw -Encoding UTF8
            $hpXml.environmentvariabledefinition.defaultvalue = $HostPoolArmId
            $hpXml.Save($hpXmlPath)
        }
        $hpJsonPath = Join-Path $stageDir 'environmentvariabledefinitions/avd_HostPoolArmId/environmentvariablevalues.json'
        if (Test-Path -LiteralPath $hpJsonPath) {
            $hpJson = Get-Content -LiteralPath $hpJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $hpJson.environmentvariablevalues.environmentvariablevalue.value = $HostPoolArmId
            $hpJson | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $hpJsonPath -Encoding UTF8
        }

        $destParent = Split-Path -Parent ([System.IO.Path]::GetFullPath($DestinationZip))
        if (-not [string]::IsNullOrWhiteSpace($destParent) -and -not (Test-Path -LiteralPath $destParent)) {
            New-Item -ItemType Directory -Path $destParent -Force | Out-Null
        }
        if (Test-Path -LiteralPath $DestinationZip) {
            Remove-Item -LiteralPath $DestinationZip -Force
        }

        $zipFullPath = [System.IO.Path]::GetFullPath($DestinationZip)
        $stageFullPath = [System.IO.Path]::GetFullPath($stageDir)
        $zipStream = [System.IO.File]::Open($zipFullPath, [System.IO.FileMode]::Create)
        try {
            $archive = New-Object System.IO.Compression.ZipArchive($zipStream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
            try {
                $files = Get-ChildItem -LiteralPath $stageFullPath -Recurse -File
                foreach ($file in $files) {
                    $relPath = $file.FullName.Substring($stageFullPath.Length).TrimStart('\', '/').Replace('\', '/')
                    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                        $archive,
                        $file.FullName,
                        $relPath,
                        [System.IO.Compression.CompressionLevel]::Optimal
                    ) | Out-Null
                }
            }
            finally {
                $archive.Dispose()
            }
        }
        finally {
            $zipStream.Dispose()
        }
    }
    finally {
        if (Test-Path -LiteralPath $stageDir) {
            Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# 0. Parse input manifests and resolve cloud profile
if (-not (Test-Path -LiteralPath $EntraManifestPath)) {
    throw "Entra manifest file not found at '$EntraManifestPath'."
}
if (-not (Test-Path -LiteralPath $AzureOutputsPath)) {
    throw "Azure outputs file not found at '$AzureOutputsPath'."
}

$entraManifest = Get-Content -LiteralPath $EntraManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$azureRaw = Get-Content -LiteralPath $AzureOutputsPath -Raw -Encoding UTF8 | ConvertFrom-Json
$azureOutputs = if ($null -ne $azureRaw.PSObject.Properties['outputs'] -and $azureRaw.outputs -is [pscustomobject]) {
    $azureRaw.outputs
}
else {
    $azureRaw
}

if (-not $cloudExplicit) {
    $manifestCloud = [string](Get-ContractPropertyValue -InputObject $entraManifest -Name 'cloud')
    if ([string]::IsNullOrWhiteSpace($manifestCloud)) {
        $manifestCloud = [string](Get-ContractPropertyValue -InputObject $azureRaw -Name 'cloud')
    }
    if ([string]::IsNullOrWhiteSpace($manifestCloud)) {
        $manifestCloud = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'cloud')
    }
    if ($manifestCloud -in @('commercial', 'usgov')) {
        $Cloud = $manifestCloud
    }
    elseif (Get-Command -Name 'Get-AzContext' -ErrorAction SilentlyContinue) {
        $azCtx = Get-AzContext -ErrorAction SilentlyContinue
        if ($null -ne $azCtx -and $azCtx.PSObject.Properties['Environment'] -and $null -ne $azCtx.Environment -and $azCtx.Environment.PSObject.Properties['Name'] -and [string]$azCtx.Environment.Name -eq 'AzureUSGovernment') {
            $Cloud = 'usgov'
        }
    }
}

$cloudEnv = Resolve-AvdCloudEnvironment -CloudProfile $Cloud
Assert-AvdCloudBoundary -CloudEnv $cloudEnv -EntraManifest $entraManifest -AzureRaw $azureRaw -AzureOutputs $azureOutputs -IsDryRun $isDryRun

$environment = [string](Get-ContractPropertyValue -InputObject $entraManifest -Name 'environment')
if ([string]::IsNullOrWhiteSpace($environment)) {
    $environment = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'environment')
}
if ([string]::IsNullOrWhiteSpace($environment)) {
    $environment = 'dev'
}
if ($environment -notin @('dev', 'test', 'prod')) {
    throw "Invalid environment '$environment'. Expected one of: dev, test, prod."
}

$prefix = [string](Get-ContractPropertyValue -InputObject $entraManifest -Name 'prefix')
if ([string]::IsNullOrWhiteSpace($prefix)) {
    $prefix = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'prefix')
}
if ([string]::IsNullOrWhiteSpace($prefix)) {
    $prefix = 'avd'
}

$avdUsersGroupId = $null
$groupsObj = Get-ContractPropertyValue -InputObject $entraManifest -Name 'groups'
if ($null -ne $groupsObj) {
    $avdUsersGroupId = [string](Get-ContractPropertyValue -InputObject $groupsObj -Name 'avdUsersGroupId')
}
if ([string]::IsNullOrWhiteSpace($avdUsersGroupId)) {
    $avdUsersGroupId = [string](Get-ContractPropertyValue -InputObject $entraManifest -Name 'avdUsersGroupId')
}
if ([string]::IsNullOrWhiteSpace($avdUsersGroupId)) {
    throw "groups.avdUsersGroupId is required in '$EntraManifestPath'."
}

$location = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'location')
if ([string]::IsNullOrWhiteSpace($location)) {
    $location = if ($Cloud -eq 'usgov') { [string]$cloudEnv.defaultRegions[0] } else { 'eastus' }
}

$resourceGroupName = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'resourceGroupName')
if ([string]::IsNullOrWhiteSpace($resourceGroupName)) {
    $rgsObj = Get-ContractPropertyValue -InputObject $azureOutputs -Name 'resourceGroups'
    if ($null -ne $rgsObj) {
        $resourceGroupName = [string](Get-ContractPropertyValue -InputObject $rgsObj -Name 'controlPlane')
        if ([string]::IsNullOrWhiteSpace($resourceGroupName)) {
            $resourceGroupName = [string](Get-ContractPropertyValue -InputObject $rgsObj -Name 'network')
        }
    }
}
if ([string]::IsNullOrWhiteSpace($resourceGroupName)) {
    $resourceGroupName = "rg-$prefix-$environment"
}

$hostPoolArmId = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'hostPoolArmId')
if ([string]::IsNullOrWhiteSpace($hostPoolArmId)) {
    $hostPoolArmId = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'hostPoolResourceId')
}
if ([string]::IsNullOrWhiteSpace($hostPoolArmId)) {
    $hostPoolsArr = Get-ContractPropertyValue -InputObject $azureOutputs -Name 'hostPools'
    if ($null -ne $hostPoolsArr -and @($hostPoolsArr).Count -gt 0) {
        $firstPool = @($hostPoolsArr)[0]
        $poolId = Get-ContractPropertyValue -InputObject $firstPool -Name 'id'
        if ([string]::IsNullOrWhiteSpace([string]$poolId)) {
            $poolId = Get-ContractPropertyValue -InputObject $firstPool -Name 'resourceId'
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$poolId)) {
            $hostPoolArmId = [string]$poolId
        }
        else {
            $poolName = [string](Get-ContractPropertyValue -InputObject $firstPool -Name 'name')
            if (-not [string]::IsNullOrWhiteSpace($poolName)) {
                $hostPoolArmId = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/$resourceGroupName/providers/Microsoft.DesktopVirtualization/hostPools/$poolName"
            }
        }
    }
}
if ([string]::IsNullOrWhiteSpace($hostPoolArmId)) {
    throw "hostPoolArmId (or hostPoolResourceId / hostPools[0]) is required in '$AzureOutputsPath'."
}

$delegatedSubnetId = [string](Get-ContractPropertyValue -InputObject $azureOutputs -Name 'powerPlatformDelegatedSubnetId')
if ([string]::IsNullOrWhiteSpace($delegatedSubnetId)) {
    $networkObj = Get-ContractPropertyValue -InputObject $azureOutputs -Name 'network'
    if ($null -ne $networkObj) {
        $delegatedSubnetId = [string](Get-ContractPropertyValue -InputObject $networkObj -Name 'powerPlatformDelegatedSubnetId')
    }
}

$stamp = "[avd-ops-$prefix-$environment]"
$environmentDisplayName = "$stamp AVD Day-2 Automation"
$dlpPolicyDisplayName = "$stamp AVD Day-2 Automation Strict DLP Policy"
$enterprisePolicyName = "ep-avd-$prefix-$environment"
$dataverseSuffix = [string]$cloudEnv.dataverseSuffixes[0]
$dataverseUrl = "https://$prefix-$environment.$dataverseSuffix"
$ppPolicyEndpoint = if ($Cloud -eq 'usgov') { 'usgovhigh' } else { 'prod' }
$ppPolicyLocation = if ($Cloud -eq 'usgov') { 'usgov' } else { 'unitedstates' }

$existingRunManifest = $null
if (Test-Path -LiteralPath $RunManifestPath) {
    try {
        $existingRunManifest = Get-Content -LiteralPath $RunManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        $existingRunManifest = $null
    }
}

if (-not $PSCmdlet.ShouldProcess($environmentDisplayName, "Deploy Power Platform environment ($Cloud), VNet policy, strict DLP policy, and packed solution")) {
    return
}

# Step 1: Preflight SKU Check (Power Automate / Power Platform service plans)
$detectedSkus = @()
if ($isDryRun) {
    $detectedSkus = @('FLOW_FREE')
}
else {
    $skuUrl = "$($cloudEnv.graphEndpoint)/v1.0/subscribedSkus"
    $skuResponseRaw = & az rest --method GET --url $skuUrl -o json
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($skuResponseRaw)) {
        throw "Failed to query Microsoft Graph subscribedSkus at '$skuUrl' during preflight check."
    }
    $skuResponse = $skuResponseRaw | ConvertFrom-Json
    foreach ($sku in @($skuResponse.value)) {
        if ($sku.capabilityStatus -eq 'Enabled') {
            foreach ($plan in @($sku.servicePlans)) {
                if ($plan.servicePlanName -match '^(FLOW_|POWERAPPS_|POWER_AUTOMATE)') {
                    $detectedSkus += [string]$plan.servicePlanName
                }
            }
        }
    }
    $detectedSkus = @($detectedSkus | Select-Object -Unique)
}

# Step 2: Optional VNet Subnet Injection (prefer Microsoft.PowerPlatform.EnterprisePolicies; fallback to Bicep)
$enterprisePolicyStatus = 'not-configured'
$enterprisePolicyRecord = [ordered]@{
    status              = 'not-configured'
    reason              = $null
    deployed            = $false
    created             = $false
    provider            = $null
    linkedToEnvironment = $false
    linkStatus          = 'not-configured'
    name                = $enterprisePolicyName
    resourceGroupName   = $resourceGroupName
    id                  = $null
    delegatedSubnetId   = $null
}

$vnetSupportedInRegion = ($location -in $cloudEnv.powerPlatformVnetInjectionRegions)
if ($Cloud -eq 'usgov' -and -not $vnetSupportedInRegion) {
    $enterprisePolicyStatus = 'skipped: unsupported-in-usgov'
    $enterprisePolicyRecord = [ordered]@{
        status              = 'skipped'
        reason              = 'unsupported-in-usgov'
        deployed            = $false
        created             = $false
        provider            = $null
        linkedToEnvironment = $false
        linkStatus          = 'skipped: unsupported-in-usgov'
        name                = $enterprisePolicyName
        resourceGroupName   = $resourceGroupName
        id                  = $null
        delegatedSubnetId   = $delegatedSubnetId
    }
}
elseif (-not [string]::IsNullOrWhiteSpace($delegatedSubnetId)) {
    if ($isDryRun) {
        $alreadyExisted = (
            $null -ne $existingRunManifest -and
            $null -ne $existingRunManifest.PSObject.Properties['enterprisePolicy'] -and
            $existingRunManifest.enterprisePolicy.deployed -eq $true -and
            $existingRunManifest.enterprisePolicy.name -eq $enterprisePolicyName
        )
        $epId = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/$resourceGroupName/providers/Microsoft.PowerPlatform/enterprisePolicies/$enterprisePolicyName"
        $enterprisePolicyStatus = 'deployed'
        $enterprisePolicyRecord = [ordered]@{
            status              = 'deployed'
            reason              = $null
            deployed            = $true
            created             = (-not $alreadyExisted)
            provider            = 'Microsoft.PowerPlatform.EnterprisePolicies'
            linkedToEnvironment = $true
            linkStatus          = 'dry-run'
            name                = $enterprisePolicyName
            resourceGroupName   = $resourceGroupName
            id                  = $epId
            delegatedSubnetId   = $delegatedSubnetId
        }
    }
    else {
        $existingEpRaw = & az resource show --resource-group $resourceGroupName --resource-type 'Microsoft.PowerPlatform/enterprisePolicies' --name $enterprisePolicyName -o json 2>$null
        $epExisted = ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($existingEpRaw))
        $epId = ''
        $epProvider = 'bicep-fallback'

        $newEpCmd = Get-Command -Name 'New-SubnetInjectionEnterprisePolicy' -ErrorAction SilentlyContinue
        if ($null -ne $newEpCmd) {
            $subnetInfo = ConvertFrom-SubnetArmId -SubnetId $delegatedSubnetId
            $resolvedTenantId = [string](Get-ContractPropertyValue -InputObject $entraManifest -Name 'tenantId')
            if ([string]::IsNullOrWhiteSpace($resolvedTenantId) -and (Get-Command -Name 'Get-AzContext' -ErrorAction SilentlyContinue)) {
                $azCtxForEp = Get-AzContext -ErrorAction SilentlyContinue
                if ($null -ne $azCtxForEp -and $null -ne $azCtxForEp.PSObject.Properties['Tenant'] -and $null -ne $azCtxForEp.Tenant -and $null -ne $azCtxForEp.Tenant.PSObject.Properties['Id']) {
                    $resolvedTenantId = [string]$azCtxForEp.Tenant.Id
                }
            }
            if ([string]::IsNullOrWhiteSpace($resolvedTenantId) -and (Get-Command -Name 'az' -ErrorAction SilentlyContinue)) {
                $azTenantRaw = & az account show --query tenantId -o tsv 2>$null
                if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($azTenantRaw)) {
                    $resolvedTenantId = $azTenantRaw.Trim()
                }
            }
            if ([string]::IsNullOrWhiteSpace($resolvedTenantId)) {
                throw 'Unable to resolve Entra TenantId required by New-SubnetInjectionEnterprisePolicy.'
            }
            $epParams = @{
                SubscriptionId    = $subnetInfo.subscriptionId
                ResourceGroupName = $resourceGroupName
                PolicyName        = $enterprisePolicyName
                PolicyLocation    = $ppPolicyLocation
                VirtualNetworkId  = $subnetInfo.vnetId
                SubnetName        = $subnetInfo.subnetName
                TenantId          = $resolvedTenantId
                AzureEnvironment  = $cloudEnv.psEnvironmentName
            }
            if (-not [string]::IsNullOrWhiteSpace($SecondaryDelegatedSubnetId)) {
                $secInfo = ConvertFrom-SubnetArmId -SubnetId $SecondaryDelegatedSubnetId
                $epParams['VirtualNetworkId2'] = $secInfo.vnetId
                $epParams['SubnetName2'] = $secInfo.subnetName
            }
            $epResource = New-SubnetInjectionEnterprisePolicy @epParams
            $epId = if ($null -ne $epResource -and $null -ne $epResource.PSObject.Properties['Id']) {
                [string]$epResource.Id
            }
            elseif ($null -ne $epResource -and $null -ne $epResource.PSObject.Properties['ResourceId']) {
                [string]$epResource.ResourceId
            }
            else {
                "/subscriptions/$($subnetInfo.subscriptionId)/resourceGroups/$resourceGroupName/providers/Microsoft.PowerPlatform/enterprisePolicies/$enterprisePolicyName"
            }
            $epProvider = 'Microsoft.PowerPlatform.EnterprisePolicies'
        }
        else {
            $bicepTemplatePath = Join-Path $repoRoot 'bicep/main.bicep'
            if (-not (Test-Path -LiteralPath $bicepTemplatePath)) {
                throw "Bicep template not found at '$bicepTemplatePath'."
            }
            $epIdRaw = & az deployment group create `
                --resource-group $resourceGroupName `
                --template-file $bicepTemplatePath `
                --parameters cloud=$Cloud enterprisePolicyName=$enterprisePolicyName location=$location delegatedSubnetId=$delegatedSubnetId `
                --query 'properties.outputs.enterprisePolicyId.value' `
                -o tsv
            if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($epIdRaw)) {
                throw "Failed to deploy Bicep enterprise policy '$enterprisePolicyName' in resource group '$resourceGroupName'."
            }
            $epId = $epIdRaw.Trim()
        }

        $enterprisePolicyStatus = 'deployed'
        $enterprisePolicyRecord = [ordered]@{
            status              = 'deployed'
            reason              = $null
            deployed            = $true
            created             = (-not $epExisted)
            provider            = $epProvider
            linkedToEnvironment = $false
            linkStatus          = 'pending'
            name                = $enterprisePolicyName
            resourceGroupName   = $resourceGroupName
            id                  = $epId
            delegatedSubnetId   = $delegatedSubnetId
        }
    }
}

# Step 3: Provision / Verify Power Platform Environment (with async LRO polling) & Apply DLP Baseline
$dlpBaselinePath = Join-Path $repoRoot 'dlp/avd-dlp-baseline.json'
$dlpBaseline = Get-Content -LiteralPath $dlpBaselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
$businessConnectors = @($dlpBaseline.businessConnectors)

$environmentRecord = [ordered]@{
    id                 = $null
    displayName        = $environmentDisplayName
    location           = $location
    provisioningState  = 'Succeeded'
    bapEndpoint        = $cloudEnv.bapEndpoint
    dataverseUrl       = $dataverseUrl
    dataverseSuffix    = $dataverseSuffix
    flowEndpoint       = $cloudEnv.flowEndpoint
    powerPlatformCloud = $cloudEnv.powerPlatformSuffix
    pacCloud           = $cloudEnv.pacCloud
    created            = $false
}
$dlpPolicyRecord = [ordered]@{
    id                              = $null
    displayName                     = $dlpPolicyDisplayName
    defaultConnectorsClassification = [string]$dlpBaseline.defaultConnectorsClassification
    businessConnectors              = $businessConnectors
    created                         = $false
}
$capacityPreflight = [ordered]@{
    checked         = $false
    status          = 'dry-run-skipped'
    minRequiredMb   = $MinDataverseCapacityMb
    totalDatabaseMb = $null
    usedDatabaseMb  = $null
    availableMb     = $null
}

if ($isDryRun) {
    $envExisted = (
        $null -ne $existingRunManifest -and
        $null -ne $existingRunManifest.PSObject.Properties['powerPlatformEnvironment'] -and
        $existingRunManifest.powerPlatformEnvironment.displayName -eq $environmentDisplayName
    )
    $envId = if ($envExisted -and -not [string]::IsNullOrWhiteSpace([string]$existingRunManifest.powerPlatformEnvironment.id)) {
        [string]$existingRunManifest.powerPlatformEnvironment.id
    }
    else {
        '00000000-0000-0000-0000-000000000301'
    }
    $environmentRecord.id = $envId
    $environmentRecord.created = (-not $envExisted)

    $dlpExisted = (
        $null -ne $existingRunManifest -and
        $null -ne $existingRunManifest.PSObject.Properties['dlpPolicy'] -and
        $existingRunManifest.dlpPolicy.displayName -eq $dlpPolicyDisplayName
    )
    $dlpId = if ($dlpExisted -and -not [string]::IsNullOrWhiteSpace([string]$existingRunManifest.dlpPolicy.id)) {
        [string]$existingRunManifest.dlpPolicy.id
    }
    else {
        '00000000-0000-0000-0000-000000000401'
    }
    $dlpPolicyRecord.id = $dlpId
    $dlpPolicyRecord.created = (-not $dlpExisted)
}
else {
    $bapBase = $cloudEnv.bapEndpoint.TrimEnd('/')
    $envListUrl = "$bapBase/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01&`$expand=properties.capacity"
    $envListRaw = & az rest --method GET --url $envListUrl --resource $bapBase -o json
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($envListRaw)) {
        throw "Failed to list Power Platform environments via BAP REST API ('$envListUrl')."
    }
    $envList = $envListRaw | ConvertFrom-Json
    $allEnvs = @($envList.value)
    $matchedEnv = @($allEnvs | Where-Object { $_.properties.displayName -eq $environmentDisplayName }) | Select-Object -First 1

    # Preflight tenant Dataverse Database capacity before creating an environment or importing solutions
    $capacityPreflight = Test-DataverseCapacityPreflight `
        -CloudEnv $cloudEnv `
        -Environments $allEnvs `
        -MinRequiredMb $MinDataverseCapacityMb `
        -IsDryRun $false `
        -SkipCheck $SkipCapacityPreflight.IsPresent

    if ($null -ne $matchedEnv) {
        $environmentRecord.id = [string]$matchedEnv.name
        $environmentRecord.created = $false
        $existingState = [string](Get-ContractPropertyValue -InputObject $matchedEnv.properties -Name 'provisioningState')
        $waitRes = Wait-BapEnvironmentProvisioning `
            -BapBase $bapBase `
            -EnvironmentDisplayName $environmentDisplayName `
            -EnvironmentId $environmentRecord.id `
            -InitialProvisioningState $existingState `
            -TimeoutSeconds $ProvisioningTimeoutSeconds `
            -PollIntervalSeconds $ProvisioningPollIntervalSeconds
        $environmentRecord.provisioningState = [string]$waitRes.provisioningState
        if (-not [string]::IsNullOrWhiteSpace([string]$waitRes.instanceUrl)) {
            $dataverseUrl = [string]$waitRes.instanceUrl
            $environmentRecord.dataverseUrl = $dataverseUrl
        }
    }
    else {
        $bapLocation = if ($Cloud -eq 'usgov') { 'usgovhigh' } else { 'unitedstates' }
        $createEnvBody = @{
            location   = $bapLocation
            properties = @{
                displayName    = $environmentDisplayName
                environmentSku = 'Sandbox'
                azureRegion    = $location
                domainName     = "$prefix-$environment"
            }
        } | ConvertTo-Json -Depth 10 -Compress
        $createEnvUrl = "$bapBase/providers/Microsoft.BusinessAppPlatform/environments?api-version=2023-06-01"
        $createdEnvRaw = & az rest --method POST --url $createEnvUrl --resource $bapBase --headers 'Content-Type=application/json' --body $createEnvBody -o json
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($createdEnvRaw)) {
            throw "Failed to create Power Platform environment '$environmentDisplayName' via '$createEnvUrl'."
        }
        $createdEnv = $createdEnvRaw | ConvertFrom-Json
        $createdEnvId = [string](Get-ContractPropertyValue -InputObject $createdEnv -Name 'name')
        $opLoc = [string](Get-ContractPropertyValue -InputObject $createdEnv -Name 'operationLocation')
        $initState = ''
        $createdProps = Get-ContractPropertyValue -InputObject $createdEnv -Name 'properties'
        if ($null -ne $createdProps) {
            if ([string]::IsNullOrWhiteSpace($opLoc)) {
                $opLoc = [string](Get-ContractPropertyValue -InputObject $createdProps -Name 'operationLocation')
            }
            $initState = [string](Get-ContractPropertyValue -InputObject $createdProps -Name 'provisioningState')
        }

        $waitRes = Wait-BapEnvironmentProvisioning `
            -BapBase $bapBase `
            -EnvironmentDisplayName $environmentDisplayName `
            -EnvironmentId $createdEnvId `
            -OperationLocation $opLoc `
            -InitialProvisioningState $initState `
            -TimeoutSeconds $ProvisioningTimeoutSeconds `
            -PollIntervalSeconds $ProvisioningPollIntervalSeconds
        $environmentRecord.id = [string]$waitRes.id
        $environmentRecord.provisioningState = [string]$waitRes.provisioningState
        $environmentRecord.created = $true
        if (-not [string]::IsNullOrWhiteSpace([string]$waitRes.instanceUrl)) {
            $dataverseUrl = [string]$waitRes.instanceUrl
            $environmentRecord.dataverseUrl = $dataverseUrl
        }
    }

    # Link VNet enterprise policy to the provisioned environment using official Microsoft.PowerPlatform.EnterprisePolicies module
    if ($enterprisePolicyRecord.deployed -eq $true -and -not [string]::IsNullOrWhiteSpace([string]$enterprisePolicyRecord.id) -and -not [string]::IsNullOrWhiteSpace([string]$environmentRecord.id)) {
        $enableCmd = Get-Command -Name 'Enable-SubnetInjection' -ErrorAction SilentlyContinue
        if ($null -ne $enableCmd) {
            $null = Enable-SubnetInjection `
                -EnvironmentId $environmentRecord.id `
                -PolicyArmId $enterprisePolicyRecord.id `
                -Endpoint $ppPolicyEndpoint `
                -AzureEnvironment $cloudEnv.psEnvironmentName
            $enterprisePolicyRecord.linkedToEnvironment = $true
            $enterprisePolicyRecord.linkStatus = 'linked'
        }
        else {
            Write-Warning "Enterprise policy '$enterprisePolicyName' deployed, but Microsoft.PowerPlatform.EnterprisePolicies (Enable-SubnetInjection) is not installed; install it via Install-Module -Name Microsoft.PowerPlatform.EnterprisePolicies to link the policy to environment '$($environmentRecord.id)'."
            $enterprisePolicyRecord.linkedToEnvironment = $false
            $enterprisePolicyRecord.linkStatus = 'module-not-installed'
        }
    }

    $dlpListUrl = "$bapBase/providers/Microsoft.BusinessAppPlatform/scopes/admin/apiPolicies?api-version=2020-10-01"
    $dlpListRaw = & az rest --method GET --url $dlpListUrl --resource $bapBase -o json
    $matchedDlp = $null
    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($dlpListRaw)) {
        $dlpList = $dlpListRaw | ConvertFrom-Json
        $matchedDlp = @($dlpList.value | Where-Object { $_.properties.displayName -eq $dlpPolicyDisplayName }) | Select-Object -First 1
    }

    if ($null -ne $matchedDlp) {
        $dlpPolicyRecord.id = [string]$matchedDlp.name
        $dlpPolicyRecord.created = $false
    }
    else {
        $policyNameGuid = [guid]::NewGuid().ToString()
        $dlpBody = @{
            properties = @{
                displayName                     = $dlpPolicyDisplayName
                defaultConnectorsClassification = [string]$dlpBaseline.defaultConnectorsClassification
                connectorGroups                 = @(
                    @{
                        classification = 'Confidential'
                        connectors     = @($businessConnectors | ForEach-Object { @{ id = $_; name = ($_ -split '/')[-1]; type = 'Microsoft.PowerApps/apis' } })
                    }
                )
                environments                    = @(
                    @{
                        id   = "/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments/$($environmentRecord.id)"
                        name = $environmentRecord.id
                        type = 'Microsoft.BusinessAppPlatform/scopes/environments'
                    }
                )
            }
        } | ConvertTo-Json -Depth 10 -Compress
        $putDlpUrl = "$bapBase/providers/Microsoft.BusinessAppPlatform/scopes/admin/apiPolicies/$($policyNameGuid)?api-version=2020-10-01"
        & az rest --method PUT --url $putDlpUrl --resource $bapBase --headers 'Content-Type=application/json' --body $dlpBody -o json | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to create DLP policy '$dlpPolicyDisplayName' via '$putDlpUrl'."
        }
        $dlpPolicyRecord.id = $policyNameGuid
        $dlpPolicyRecord.created = $true
    }
}

# Step 4: Pack Solution .zip, Inject Environment Variables, and Import
ConvertTo-PackedSolutionZip `
    -SourceFolder $SolutionSourcePath `
    -DestinationZip $PackedSolutionZipPath `
    -UsersGroupId $avdUsersGroupId `
    -HostPoolArmId $hostPoolArmId

$settingsFilePath = Join-Path (Split-Path -Parent ([System.IO.Path]::GetFullPath($PackedSolutionZipPath))) 'deploymentSettings.json'
$deploymentSettings = [ordered]@{
    EnvironmentVariables = @(
        [ordered]@{
            SchemaName = 'avd_UsersGroupId'
            Value      = $avdUsersGroupId
        },
        [ordered]@{
            SchemaName = 'avd_HostPoolArmId'
            Value      = $hostPoolArmId
        }
    )
    ConnectionReferences = @()
}
$deploymentSettings | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $settingsFilePath -Encoding UTF8

$solutionExisted = (
    $null -ne $existingRunManifest -and
    $null -ne $existingRunManifest.PSObject.Properties['solution'] -and
    $existingRunManifest.solution.uniqueName -eq 'AvdDay2Automation'
)

if (-not $isDryRun) {
    $pacCmd = Get-Command -Name 'pac' -ErrorAction SilentlyContinue
    if ($null -ne $pacCmd) {
        & pac auth create --cloud $cloudEnv.pacCloud --environment $dataverseUrl
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to authenticate pac CLI for cloud '$($cloudEnv.pacCloud)' against '$dataverseUrl'."
        }
        & pac solution import --path $PackedSolutionZipPath --environment $environmentRecord.id --settings-file $settingsFilePath --publish-changes --async
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to import solution '$PackedSolutionZipPath' into environment '$($environmentRecord.id)' via pac CLI."
        }
    }
    else {
        throw "Power Platform CLI ('pac') is required for live solution import when not running in -DryRun mode."
    }
}

$workflowFiles = Get-ChildItem -Path (Join-Path $SolutionSourcePath 'Workflows') -Filter '*.json' -File | Sort-Object Name
$activeWorkflows = @()
foreach ($wfFile in $workflowFiles) {
    $wfJson = Get-Content -LiteralPath $wfFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not [string]::IsNullOrWhiteSpace([string]$wfJson.displayName)) {
        $activeWorkflows += [string]$wfJson.displayName
    }
}

# Step 5: Emit power-platform-manifest.json and power-platform-run-manifest.json
$outputParent = Split-Path -Parent ([System.IO.Path]::GetFullPath($OutputPath))
if (-not [string]::IsNullOrWhiteSpace($outputParent) -and -not (Test-Path -LiteralPath $outputParent)) {
    New-Item -ItemType Directory -Path $outputParent -Force | Out-Null
}

$handoffManifest = [ordered]@{
    schema                       = 'avd-ops-power-platform-manifest/v1'
    cloud                        = $Cloud
    environment                  = $environment
    powerPlatformEnvironmentName = $environmentDisplayName
    dlpPolicyName                = $dlpPolicyDisplayName
    enterprisePolicyStatus       = $enterprisePolicyStatus
    vnetInjectionStatus          = $enterprisePolicyStatus
    enterprisePolicy             = [ordered]@{
        status = [string]$enterprisePolicyRecord.status
        reason = $enterprisePolicyRecord.reason
        id     = $enterprisePolicyRecord.id
        name   = [string]$enterprisePolicyRecord.name
    }
    activeWorkflows              = $activeWorkflows
}
$handoffManifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath -Encoding UTF8

$runParent = Split-Path -Parent ([System.IO.Path]::GetFullPath($RunManifestPath))
if (-not [string]::IsNullOrWhiteSpace($runParent) -and -not (Test-Path -LiteralPath $runParent)) {
    New-Item -ItemType Directory -Path $runParent -Force | Out-Null
}

$runManifest = [ordered]@{
    schema                    = 'avd-ops-power-platform-run-manifest/v1'
    cloud                     = $Cloud
    stamp                     = $stamp
    environment               = $environment
    prefix                    = $prefix
    dryRun                    = [bool]$isDryRun
    preflightSkus             = $detectedSkus
    dataverseCapacityPreflight = $capacityPreflight
    powerPlatformEnvironment  = $environmentRecord
    dlpPolicy                 = $dlpPolicyRecord
    enterprisePolicy          = $enterprisePolicyRecord
    solution                  = [ordered]@{
        uniqueName             = 'AvdDay2Automation'
        version                = '1.0.0.0'
        packedZipPath          = [System.IO.Path]::GetFullPath($PackedSolutionZipPath)
        deploymentSettingsPath = [System.IO.Path]::GetFullPath($settingsFilePath)
        created                = (-not $solutionExisted)
        environmentVariables   = [ordered]@{
            avd_UsersGroupId  = $avdUsersGroupId
            avd_HostPoolArmId = $hostPoolArmId
        }
    }
    activeWorkflows           = $activeWorkflows
}
$runManifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $RunManifestPath -Encoding UTF8

$validateScript = Join-Path $repoRoot 'scripts/validate.py'
$pythonExe = $null
foreach ($candidate in @('python3', 'python', 'py')) {
    $cmd = Get-Command -Name $candidate -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and $cmd.Source -notlike '*WindowsApps*') {
        $pythonExe = $cmd.Source
        break
    }
}
if ($null -ne $pythonExe) {
    & $pythonExe $validateScript --manifest $OutputPath
    if ($LASTEXITCODE -ne 0) {
        throw "Contract validation failed for '$OutputPath'."
    }
}
