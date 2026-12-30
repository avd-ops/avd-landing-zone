# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.

<#
.SYNOPSIS
Deploys AVD and optional Windows 365 Intune baselines, compliance policies, and assignment filters.

.DESCRIPTION
Idempotently deploys Settings Catalog, Custom OMA-URI, device compliance, assignment filters, and optional
Windows 365 Cloud PC policies to Microsoft Intune using Microsoft Graph, pinned by cloud and tenant boundaries.

.PARAMETER EntraManifestPath
Path to the entra-manifest.json handoff file.

.PARAMETER OutputPath
Path where intune-manifest.json is written.

.PARAMETER RunManifestPath
Path where intune-run-manifest.json is written for teardown and audit tracking.

.PARAMETER ProfilesDirectory
Optional override directory containing settings-catalog, compliance, custom-oma-uri, filters, and win365 templates.

.PARAMETER Prefix
Optional naming prefix override for stamped Intune objects.

.PARAMETER Cloud
Target cloud environment ('commercial' or 'usgov').

.PARAMETER TenantId
Optional Entra tenant ID to pin Graph and Az contexts and record in intune-run-manifest.json.

.PARAMETER ComplianceProfile
Optional compliance profile override ('standard' or 'itar-cui').

.PARAMETER DeployAssignmentFilters
Deploy Intune platform assignment filters and require resolved filters on policy assignments.

.PARAMETER IncludeWin365
Include Windows 365 Cloud PC scopes, preflight checks, assignment filters, and provisioning policies.

.PARAMETER Win365AncId
Optional Windows 365 Azure Network Connection ID.

.PARAMETER Win365NetworkMode
Optional Windows 365 network mode ('anc' or 'mhn').

.PARAMETER Win365ProvisioningMode
Windows 365 provisioning mode ('enterprise', 'frontlineDedicated', or 'frontlineShared').

.PARAMETER IncludeGpuProfile
Include the optional GPU graphics encoding Settings Catalog profile.

.PARAMETER IncludeStaffAiGovernance
Include optional staff AI governance Settings Catalog profiles.

.PARAMETER SyncApps
Run Sync-EvergreenApps.ps1 after Intune deployment completes.

.PARAMETER AppsOutputPath
Output path passed to Sync-EvergreenApps.ps1 when -SyncApps is specified.

.PARAMETER DryRun
Simulate Graph operations without mutating Intune.

.PARAMETER GraphInvoker
Optional scriptblock invoker used for offline unit testing.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()][string]$EntraManifestPath = './entra-manifest.json',
    [Parameter()][string]$OutputPath = './intune-manifest.json',
    [Parameter()][string]$RunManifestPath = './intune-run-manifest.json',
    [Parameter()][string]$ProfilesDirectory = '',
    [Parameter()][string]$Prefix = '',
    [Parameter()][ValidateSet('commercial', 'usgov')][string]$Cloud = 'commercial',
    [Parameter()][string]$TenantId = '',
    [Parameter()][ValidateSet('standard', 'itar-cui')][string]$ComplianceProfile = '',
    [Parameter()][switch]$DeployAssignmentFilters,
    [Parameter()][switch]$IncludeWin365,
    [Parameter()][string]$Win365AncId = '',
    [Parameter()][ValidateSet('anc', 'mhn')][string]$Win365NetworkMode = '',
    [Parameter()][ValidateSet('enterprise', 'frontlineDedicated', 'frontlineShared')][string]$Win365ProvisioningMode = 'enterprise',
    [Parameter()][switch]$IncludeGpuProfile,
    [Parameter()][switch]$IncludeStaffAiGovernance,
    [Parameter()][switch]$SyncApps,
    [Parameter()][string]$AppsOutputPath = './evergreen-apps-resolved.json',
    [Parameter()][switch]$DryRun,
    [Parameter()][scriptblock]$GraphInvoker
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:UseMgGraph = $false
$script:Win365Active = $false

function Resolve-AvdCloudEnvironment {
    param(
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$CloudName
    )
    $contractPath = Join-Path $PSScriptRoot '../contracts/cloud-environments.json'
    if (-not (Test-Path -LiteralPath $contractPath)) {
        throw "Cloud environments contract (C26) not found at '$contractPath'."
    }
    $contract = Get-Content -LiteralPath $contractPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -ne $contract.PSObject.Properties['clouds'] -and $null -ne $contract.clouds.PSObject.Properties[$CloudName]) {
        return $contract.clouds.$CloudName
    }
    $matched = @($contract.environments | Where-Object { $_.id -eq $CloudName } | Select-Object -First 1)
    if ($matched.Count -eq 0 -or $null -eq $matched[0]) {
        throw "Cloud environment '$CloudName' not found in '$contractPath'."
    }
    return $matched[0]
}

function Assert-AvdCloudContextMatch {
    param(
        [Parameter(Mandatory)][object]$CloudEnv,
        [Parameter(Mandatory)][string]$TargetCloud,
        [Parameter()][string]$ExpectedTenantId = '',
        [Parameter()][bool]$SkipSessionCheck = $false
    )
    $normalizedExpectedTenant = if (-not [string]::IsNullOrWhiteSpace($ExpectedTenantId)) { $ExpectedTenantId.Trim() } else { '' }
    $getAzCtxCmd = Get-Item -LiteralPath 'Function:Get-AzContext' -ErrorAction SilentlyContinue
    if ($null -eq $getAzCtxCmd -and -not $SkipSessionCheck -and $null -ne (Get-Module -Name 'Az.Accounts')) {
        $getAzCtxCmd = Get-Command 'Get-AzContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $getAzCtxCmd) {
        $azCtx = & $getAzCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $azCtx -and $null -ne $azCtx.PSObject.Properties['Environment'] -and $null -ne $azCtx.Environment) {
            $activeAzEnv = [string]$azCtx.Environment.Name
            if (-not [string]::IsNullOrWhiteSpace($activeAzEnv) -and $activeAzEnv -ne [string]$CloudEnv.psEnvironmentName) {
                throw "Cloud boundary mismatch: active Az PowerShell environment is '$activeAzEnv', but target cloud '$TargetCloud' requires '$($CloudEnv.psEnvironmentName)'."
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($normalizedExpectedTenant) -and $null -ne $azCtx -and $null -ne $azCtx.PSObject.Properties['Tenant'] -and $null -ne $azCtx.Tenant -and $null -ne $azCtx.Tenant.PSObject.Properties['Id']) {
            $activeAzTenant = [string]$azCtx.Tenant.Id
            if (-not [string]::IsNullOrWhiteSpace($activeAzTenant) -and $activeAzTenant.Trim() -ne $normalizedExpectedTenant) {
                throw "Tenant boundary mismatch: active Az PowerShell tenant is '$activeAzTenant', but target tenant '$normalizedExpectedTenant' is pinned."
            }
        }
    }
    $getMgCtxCmd = Get-Item -LiteralPath 'Function:Get-MgContext' -ErrorAction SilentlyContinue
    if ($null -eq $getMgCtxCmd -and -not $SkipSessionCheck -and $null -ne (Get-Module -Name 'Microsoft.Graph.Authentication')) {
        $getMgCtxCmd = Get-Command 'Get-MgContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $getMgCtxCmd) {
        $mgCtx = & $getMgCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $mgCtx -and $null -ne $mgCtx.PSObject.Properties['Environment']) {
            $activeMgEnv = [string]$mgCtx.Environment
            if (-not [string]::IsNullOrWhiteSpace($activeMgEnv) -and $activeMgEnv -ne [string]$CloudEnv.entraEnvironment) {
                throw "Cloud boundary mismatch: active MgGraph environment is '$activeMgEnv', but target cloud '$TargetCloud' requires '$($CloudEnv.entraEnvironment)' (Connect-MgGraph -Environment $($CloudEnv.entraEnvironment))."
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($normalizedExpectedTenant) -and $null -ne $mgCtx -and $null -ne $mgCtx.PSObject.Properties['TenantId']) {
            $activeMgTenant = [string]$mgCtx.TenantId
            if (-not [string]::IsNullOrWhiteSpace($activeMgTenant) -and $activeMgTenant.Trim() -ne $normalizedExpectedTenant) {
                throw "Tenant boundary mismatch: active MgGraph tenant is '$activeMgTenant', but target tenant '$normalizedExpectedTenant' is pinned (Connect-MgGraph -TenantId $normalizedExpectedTenant)."
            }
        }
    }
    if (Test-Path -LiteralPath 'Alias:Invoke-GraphRequest') {
        Remove-Item -LiteralPath 'Alias:Invoke-GraphRequest' -Force -ErrorAction SilentlyContinue
    }
}

function Get-StampedName {
    param(
        [Parameter(Mandatory)][string]$RawName,
        [Parameter(Mandatory)][string]$StampPrefix
    )
    if ($RawName -match '^\[avd-ops[^\]]*\]\s*(.+)$') {
        return "$StampPrefix $($Matches[1])"
    }
    return "$StampPrefix $RawName"
}

function New-GroupAssignmentPayload {
    param(
        [Parameter(Mandatory)][object]$PolicyObject,
        [Parameter(Mandatory)][string]$TargetGroupId,
        [Parameter()][System.Collections.IDictionary]$AssignmentFilterMap = @{},
        [Parameter()][bool]$RequireResolvedFilters = $false
    )
    $requestedFilters = @('avd-multisession')
    if ($null -ne $PolicyObject.PSObject.Properties['targetFilters'] -and $null -ne $PolicyObject.targetFilters) {
        $requestedFilters = @($PolicyObject.targetFilters | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
    $mustResolveFilters = $RequireResolvedFilters -or ($AssignmentFilterMap.Count -gt 0)
    if ($mustResolveFilters) {
        if ($requestedFilters.Count -eq 0) {
            throw 'Assignment filter required by policy could not be resolved: targetFilters is empty.'
        }
        foreach ($filterKey in $requestedFilters) {
            if (-not $AssignmentFilterMap.Contains($filterKey) -or [string]::IsNullOrWhiteSpace([string]$AssignmentFilterMap[$filterKey])) {
                throw "Assignment filter '$filterKey' required by policy could not be resolved in AssignmentFilterMap."
            }
        }
    }
    $matchedFilters = @($requestedFilters | Where-Object { $AssignmentFilterMap.Contains($_) -and -not [string]::IsNullOrWhiteSpace([string]$AssignmentFilterMap[$_]) })
    $assignments = @()
    if ($matchedFilters.Count -eq 1) {
        $assignments += [ordered]@{
            target = [ordered]@{
                '@odata.type'                              = '#microsoft.graph.groupAssignmentTarget'
                groupId                                    = $TargetGroupId
                deviceAndAppManagementAssignmentFilterId   = [string]$AssignmentFilterMap[$matchedFilters[0]]
                deviceAndAppManagementAssignmentFilterType = 'include'
            }
        }
    } elseif ($matchedFilters.Count -gt 1) {
        # Intune /assign rejects duplicate groupId entries in assignments. When multiple VDI filters
        # are requested on one group, exclude physical-desktop if present, else include the primary filter.
        if ($AssignmentFilterMap.Contains('physical-desktop') -and -not [string]::IsNullOrWhiteSpace([string]$AssignmentFilterMap['physical-desktop']) -and ($matchedFilters -notcontains 'physical-desktop')) {
            $assignments += [ordered]@{
                target = [ordered]@{
                    '@odata.type'                              = '#microsoft.graph.groupAssignmentTarget'
                    groupId                                    = $TargetGroupId
                    deviceAndAppManagementAssignmentFilterId   = [string]$AssignmentFilterMap['physical-desktop']
                    deviceAndAppManagementAssignmentFilterType = 'exclude'
                }
            }
        } else {
            $assignments += [ordered]@{
                target = [ordered]@{
                    '@odata.type'                              = '#microsoft.graph.groupAssignmentTarget'
                    groupId                                    = $TargetGroupId
                    deviceAndAppManagementAssignmentFilterId   = [string]$AssignmentFilterMap[$matchedFilters[0]]
                    deviceAndAppManagementAssignmentFilterType = 'include'
                }
            }
        }
    }
    if ($assignments.Count -eq 0) {
        if ($mustResolveFilters) {
            throw 'Assignment filter required by policy could not be resolved.'
        }
        $assignments = @(
            [ordered]@{
                target = [ordered]@{
                    '@odata.type' = '#microsoft.graph.groupAssignmentTarget'
                    groupId       = $TargetGroupId
                }
            }
        )
    }
    return [ordered]@{
        assignments = $assignments
    }
}

function ConvertTo-GraphSettingInstance {
    param(
        [Parameter(Mandatory)][object]$SettingNode
    )
    if ($null -ne $SettingNode.PSObject.Properties['settingInstance']) {
        return $SettingNode.settingInstance
    }

    $settingId = [string]$SettingNode.settingId
    $val = $SettingNode.value
    $childInstances = @()
    if ($null -ne $SettingNode.PSObject.Properties['children'] -and $null -ne $SettingNode.children) {
        foreach ($child in $SettingNode.children) {
            $childInstances += ConvertTo-GraphSettingInstance -SettingNode $child
        }
    }

    if ($val -is [int] -or $val -is [long] -or $val -is [double]) {
        return [ordered]@{
            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
            settingDefinitionId = $settingId
            simpleSettingValue  = [ordered]@{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationIntegerSettingValue'
                value         = [int]$val
            }
        }
    }

    $strVal = [string]$val
    if ($settingId -like '*_multisz' -or $strVal.StartsWith('\\')) {
        return [ordered]@{
            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
            settingDefinitionId = $settingId
            simpleSettingValue  = [ordered]@{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                value         = $strVal
            }
        }
    }

    return [ordered]@{
        '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
        settingDefinitionId = $settingId
        choiceSettingValue  = [ordered]@{
            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'
            value         = $strVal
            children      = $childInstances
        }
    }
}

function ConvertTo-GraphConfigurationPolicyPayload {
    param(
        [Parameter(Mandatory)][object]$ProfileObject,
        [Parameter(Mandatory)][string]$StampedName
    )
    $graphSettings = @()
    foreach ($item in $ProfileObject.settings) {
        $instance = ConvertTo-GraphSettingInstance -SettingNode $item
        $graphSettings += [ordered]@{
            '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
            settingInstance = $instance
        }
    }

    $platforms = if ($null -ne $ProfileObject.PSObject.Properties['platforms']) { [string]$ProfileObject.platforms } else { 'windows10' }
    $technologies = if ($null -ne $ProfileObject.PSObject.Properties['technologies']) { [string]$ProfileObject.technologies } else { 'mdm' }
    $description = if ($null -ne $ProfileObject.PSObject.Properties['description']) { [string]$ProfileObject.description } else { '' }

    return [ordered]@{
        name         = $StampedName
        description  = $description
        platforms    = $platforms
        technologies = $technologies
        settings     = $graphSettings
    }
}

function Get-DeterministicDryRunId {
    param(
        [Parameter(Mandatory)][string]$Seed
    )
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Seed)
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    $hex = -join ($hash[0..15] | ForEach-Object { $_.ToString('x2') })
    return '{0}-{1}-{2}-{3}-{4}' -f $hex.Substring(0, 8), $hex.Substring(8, 4), $hex.Substring(12, 4), $hex.Substring(16, 4), $hex.Substring(20, 12)
}

function Initialize-IntuneGraphSession {
    param(
        [Parameter(Mandatory)][object]$CloudEnv,
        [Parameter()][bool]$IncludeWin365Scopes = $false,
        [Parameter()][string]$ExpectedTenantId = ''
    )
    $normalizedExpectedTenant = if (-not [string]::IsNullOrWhiteSpace($ExpectedTenantId)) { $ExpectedTenantId.Trim() } else { '' }
    $requiredScopes = @(
        'Organization.Read.All',
        'DeviceManagementServiceConfig.ReadWrite.All',
        'DeviceManagementConfiguration.ReadWrite.All'
    )
    if ($IncludeWin365Scopes) {
        $requiredScopes += 'CloudPC.ReadWrite.All'
    }

    $invokeMgCmd = Get-Command -Name 'Invoke-MgGraphRequest' -ErrorAction SilentlyContinue
    if ($null -eq $invokeMgCmd) {
        $mod = Get-Module -ListAvailable -Name 'Microsoft.Graph.Authentication' | Select-Object -First 1
        if ($null -ne $mod) {
            Import-Module -Name 'Microsoft.Graph.Authentication' -ErrorAction Stop
            $invokeMgCmd = Get-Command -Name 'Invoke-MgGraphRequest' -ErrorAction SilentlyContinue
        }
    }
    if ($null -eq $invokeMgCmd) {
        return $false
    }

    $getMgCtxCmd = Get-Command -Name 'Get-MgContext' -ErrorAction SilentlyContinue
    $mgCtx = if ($null -ne $getMgCtxCmd) { & $getMgCtxCmd -ErrorAction SilentlyContinue } else { $null }

    $needsConnect = ($null -eq $mgCtx)
    if (-not $needsConnect) {
        $grantedScopes = @()
        if ($null -ne $mgCtx.PSObject.Properties['Scopes'] -and $null -ne $mgCtx.Scopes) {
            $grantedScopes = @($mgCtx.Scopes | ForEach-Object { ([string]$_).ToLowerInvariant() })
        }
        foreach ($scope in $requiredScopes) {
            if ($grantedScopes -notcontains $scope.ToLowerInvariant()) {
                $needsConnect = $true
                break
            }
        }
        if (-not $needsConnect -and -not [string]::IsNullOrWhiteSpace($normalizedExpectedTenant)) {
            $activeTenant = if ($null -ne $mgCtx.PSObject.Properties['TenantId']) { ([string]$mgCtx.TenantId).Trim() } else { '' }
            if (-not [string]::IsNullOrWhiteSpace($activeTenant) -and $activeTenant -ne $normalizedExpectedTenant) {
                throw "Tenant boundary mismatch: active MgGraph tenant is '$activeTenant', but target tenant '$normalizedExpectedTenant' is pinned (Connect-MgGraph -TenantId $normalizedExpectedTenant)."
            }
            if ([string]::IsNullOrWhiteSpace($activeTenant)) {
                $needsConnect = $true
            }
        }
    }

    if ($needsConnect) {
        $connectMgCmd = Get-Command -Name 'Connect-MgGraph' -ErrorAction SilentlyContinue
        if ($null -eq $connectMgCmd) {
            return $false
        }
        $connectParams = @{
            Environment = [string]$CloudEnv.entraEnvironment
            Scopes      = $requiredScopes
            NoWelcome   = $true
        }
        if (-not [string]::IsNullOrWhiteSpace($normalizedExpectedTenant)) {
            $connectParams['TenantId'] = $normalizedExpectedTenant
        }
        & $connectMgCmd @connectParams | Out-Null
        $mgCtx = if ($null -ne $getMgCtxCmd) { & $getMgCtxCmd -ErrorAction SilentlyContinue } else { $null }
    }

    if ($null -ne $mgCtx -and -not [string]::IsNullOrWhiteSpace($normalizedExpectedTenant)) {
        $postConnectTenant = if ($null -ne $mgCtx.PSObject.Properties['TenantId']) { ([string]$mgCtx.TenantId).Trim() } else { '' }
        if ($postConnectTenant -ne $normalizedExpectedTenant) {
            throw "Tenant boundary mismatch: active MgGraph tenant is '$postConnectTenant', but target tenant '$normalizedExpectedTenant' is pinned."
        }
    }

    return [bool]($null -ne $mgCtx)
}

function Invoke-GraphRequest {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PATCH', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [Parameter()][object]$Body = $null,
        [Parameter()][bool]$IsDryRun = $false,
        [Parameter()][scriptblock]$CustomInvoker = $null,
        [Parameter()][string]$GraphResource = '',
        [Parameter()][bool]$UseMgGraph = ([bool](Get-Variable -Name 'UseMgGraph' -Scope Script -ValueOnly -ErrorAction SilentlyContinue)),
        [Parameter()][bool]$Win365Active = ([bool](Get-Variable -Name 'Win365Active' -Scope Script -ValueOnly -ErrorAction SilentlyContinue))
    )
    if ($null -ne $CustomInvoker) {
        return (& $CustomInvoker $Method $Uri $Body)
    }

    if ($IsDryRun) {
        if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {
            return [pscustomobject]@{
                value = @(
                    [pscustomobject]@{
                        skuPartNumber    = 'SPE_E5'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(
                            [pscustomobject]@{
                                servicePlanName    = 'INTUNE_A'
                                provisioningStatus = 'Success'
                            }
                        )
                    }
                )
            }
        }
        if ($Method -eq 'GET' -and $Uri -like '*/deviceEnrollmentConfigurations*') {
            return [pscustomobject]@{
                value = @(
                    [pscustomobject]@{
                        '@odata.type'      = '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration'
                        id                 = '00000000-0000-0000-0000-000000000001'
                        displayName        = 'Default Enrollment Restrictions'
                        windowsRestriction = [pscustomobject]@{
                            platformBlocked                 = $false
                            personalDeviceEnrollmentBlocked = $false
                        }
                    }
                )
            }
        }
        if ($Method -eq 'GET') {
            return [pscustomobject]@{ value = @() }
        }
        if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {
            $nameSeed = if ($null -ne $Body -and $null -ne $Body['name']) {
                [string]$Body['name']
            } elseif ($null -ne $Body -and $null -ne $Body['displayName']) {
                [string]$Body['displayName']
            } else {
                $Uri
            }
            return [pscustomobject]@{
                id = (Get-DeterministicDryRunId -Seed $nameSeed)
            }
        }
        return [pscustomobject]@{ status = 'ok' }
    }

    if ($UseMgGraph) {
        $mgParams = @{
            Method      = $Method
            Uri         = $Uri
            OutputType  = 'PSObject'
            ErrorAction = 'Stop'
        }
        if ($null -ne $Body) {
            $mgParams['ContentType'] = 'application/json'
            $mgParams['Body'] = ($Body | ConvertTo-Json -Depth 20 -Compress)
        }
        $resp = Invoke-MgGraphRequest @mgParams
        if ($null -eq $resp) {
            return [pscustomobject]@{}
        }
        return $resp
    }

    if ($Win365Active -or $Uri -match '/virtualEndpoint/') {
        throw 'Win365 Graph operations require Microsoft.Graph (Connect-MgGraph); az rest fallback is disabled.'
    }

    $azArgs = @('rest', '--method', $Method, '--uri', $Uri)
    if (-not [string]::IsNullOrWhiteSpace($GraphResource)) {
        $azArgs += @('--resource', $GraphResource)
    }
    $tempFile = $null
    try {
        if ($null -ne $Body) {
            $tempFile = [System.IO.Path]::GetTempFileName()
            $jsonBody = $Body | ConvertTo-Json -Depth 20 -Compress
            [System.IO.File]::WriteAllText($tempFile, $jsonBody, [System.Text.UTF8Encoding]::new($false))
            $azArgs += @('--headers', 'Content-Type=application/json', '--body', "@$tempFile")
        }
        $rawOut = & az @azArgs
        if ($LASTEXITCODE -ne 0) {
            throw "az rest failed ($Method $Uri) with exit code $LASTEXITCODE. Azure CLI tokens do not include Intune (DeviceManagement*) or Windows 365 (CloudPC*) Graph scopes; install Microsoft.Graph.Authentication and run Connect-MgGraph."
        }
        if ([string]::IsNullOrWhiteSpace(($rawOut -join ''))) {
            return [pscustomobject]@{}
        }
        return (($rawOut -join "`n") | ConvertFrom-Json)
    } finally {
        if ($null -ne $tempFile -and (Test-Path -LiteralPath $tempFile)) {
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Resolve-PythonExecutable {
    foreach ($candidate in @('python3', 'python')) {
        $cmd = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($null -ne $cmd -and $cmd.Source -notlike '*\WindowsApps\*') {
            return $cmd.Source
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $wildcard = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python*\python.exe'
        $localPythons = @(Get-Item -Path $wildcard -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)
        if ($localPythons.Count -gt 0) {
            return $localPythons[0].FullName
        }
    }
    foreach ($candidate in @('python3', 'python')) {
        $cmd = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($null -ne $cmd) {
            return $cmd.Source
        }
    }
    throw 'Python 3 executable was not found.'
}

$isDryRun = $DryRun.IsPresent -or ($env:AVD_OPS_DRY_RUN -eq '1')
$EntraManifestPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($EntraManifestPath)
$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$RunManifestPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunManifestPath)

if (-not (Test-Path -LiteralPath $EntraManifestPath)) {
    throw "Entra handoff manifest not found at '$EntraManifestPath'."
}

$entraManifest = Get-Content -LiteralPath $EntraManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

$environment = [string]$entraManifest.environment
if ($environment -notin @('dev', 'test', 'prod')) {
    throw "Invalid or missing environment '$environment' in '$EntraManifestPath'. Expected dev, test, or prod."
}

$manifestCloud = if ($null -ne $entraManifest.PSObject.Properties['cloud'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.cloud)) {
    ([string]$entraManifest.cloud).Trim().ToLowerInvariant()
} else {
    ''
}
$resolvedCloud = if ($PSBoundParameters.ContainsKey('Cloud')) {
    $Cloud.Trim().ToLowerInvariant()
} elseif (-not [string]::IsNullOrWhiteSpace($manifestCloud)) {
    $manifestCloud
} else {
    $Cloud.Trim().ToLowerInvariant()
}
if (-not [string]::IsNullOrWhiteSpace($manifestCloud) -and $manifestCloud -ne $resolvedCloud) {
    throw "Cloud boundary mismatch: entra-manifest.json declares cloud='$manifestCloud', but Deploy-AvdIntune.ps1 was invoked with -Cloud '$resolvedCloud'."
}

$cloudEnv = Resolve-AvdCloudEnvironment -CloudName $resolvedCloud
$graphBaseUri = ([string]$cloudEnv.graphEndpoint).TrimEnd('/')
$manifestTenantId = if ($null -ne $entraManifest.PSObject.Properties['tenantId'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.tenantId)) {
    ([string]$entraManifest.tenantId).Trim()
} else {
    ''
}
$paramTenantId = if (-not [string]::IsNullOrWhiteSpace($TenantId)) { $TenantId.Trim() } else { '' }
if (-not [string]::IsNullOrWhiteSpace($paramTenantId) -and -not [string]::IsNullOrWhiteSpace($manifestTenantId) -and $paramTenantId -ne $manifestTenantId) {
    throw "Tenant boundary mismatch: entra-manifest.json declares tenantId='$manifestTenantId', but Deploy-AvdIntune.ps1 was invoked with -TenantId '$paramTenantId'."
}
$expectedTenantId = if (-not [string]::IsNullOrWhiteSpace($paramTenantId)) {
    $paramTenantId
} else {
    $manifestTenantId
}
$script:Win365Active = $IncludeWin365.IsPresent
Assert-AvdCloudContextMatch -CloudEnv $cloudEnv -TargetCloud $resolvedCloud -ExpectedTenantId $expectedTenantId -SkipSessionCheck ($isDryRun -or $null -ne $GraphInvoker)

$manifestComplianceProfile = if ($null -ne $entraManifest.PSObject.Properties['complianceProfile'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.complianceProfile)) {
    ([string]$entraManifest.complianceProfile).Trim().ToLowerInvariant()
} else {
    ''
}
$resolvedComplianceProfile = if ($PSBoundParameters.ContainsKey('ComplianceProfile') -and -not [string]::IsNullOrWhiteSpace($ComplianceProfile)) {
    $ComplianceProfile.Trim().ToLowerInvariant()
} elseif (-not [string]::IsNullOrWhiteSpace($manifestComplianceProfile)) {
    $manifestComplianceProfile
} elseif ($resolvedCloud -eq 'usgov') {
    'itar-cui'
} else {
    'standard'
}

$resolvedPrefix = if (-not [string]::IsNullOrWhiteSpace($Prefix)) {
    $Prefix.Trim()
} elseif ($null -ne $entraManifest.PSObject.Properties['prefix'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.prefix)) {
    ([string]$entraManifest.prefix).Trim()
} else {
    'avd'
}

if ($null -eq $entraManifest.PSObject.Properties['groups'] -or $null -eq $entraManifest.groups) {
    throw "Missing 'groups' object in '$EntraManifestPath'."
}

$targetDeviceGroupId = [string]$entraManifest.groups.sessionHostsDynamicGroupId
$avdUsersGroupId = [string]$entraManifest.groups.avdUsersGroupId

if ([string]::IsNullOrWhiteSpace($targetDeviceGroupId)) {
    throw "Missing 'groups.sessionHostsDynamicGroupId' in '$EntraManifestPath'."
}
if ([string]::IsNullOrWhiteSpace($avdUsersGroupId)) {
    throw "Missing 'groups.avdUsersGroupId' in '$EntraManifestPath'."
}

$resolvedProfilesDir = if (-not [string]::IsNullOrWhiteSpace($ProfilesDirectory)) {
    $ProfilesDirectory
} else {
    Join-Path $PSScriptRoot '../profiles'
}

$stampPrefix = "[avd-ops-$resolvedPrefix-$environment]"

# Capability-driven Windows 365 Government preflight checks (C26)
$resolvedWin365AncId = if (-not [string]::IsNullOrWhiteSpace($Win365AncId)) {
    $Win365AncId.Trim()
} elseif ($null -ne $entraManifest.PSObject.Properties['win365AncId'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.win365AncId)) {
    ([string]$entraManifest.win365AncId).Trim()
} else {
    ''
}

if ($IncludeWin365.IsPresent) {
    $caps = $cloudEnv.capabilities
    $mhnSupported = if ($null -ne $caps.PSObject.Properties['win365MicrosoftHostedNetwork']) {
        ($caps.win365MicrosoftHostedNetwork -eq $true)
    } elseif ($null -ne $caps.PSObject.Properties['win365MhnSupported']) {
        ($caps.win365MhnSupported -eq $true)
    } else {
        $true
    }
    $ancSupported = if ($null -ne $caps.PSObject.Properties['win365AzureNetworkConnection']) {
        ($caps.win365AzureNetworkConnection -eq $true)
    } else {
        $true
    }
    $requiresAnc = if ($null -ne $caps.PSObject.Properties['win365RequiresAnc']) {
        ($caps.win365RequiresAnc -ne $false)
    } else {
        ($ancSupported -and -not $mhnSupported)
    }
    $frontlineDedicatedSupported = if ($null -ne $caps.PSObject.Properties['win365Frontline']) {
        ($caps.win365Frontline -eq $true)
    } elseif ($null -ne $caps.PSObject.Properties['win365FrontlineSupported']) {
        ($caps.win365FrontlineSupported -eq $true)
    } else {
        $false
    }
    $frontlineSharedSupported = if ($null -ne $caps.PSObject.Properties['win365FrontlineShared']) {
        ($caps.win365FrontlineShared -eq $true)
    } else {
        $false
    }

    if ($Win365NetworkMode -eq 'mhn' -and -not $mhnSupported) {
        throw "Windows 365 Microsoft Hosted Network (MHN) is not supported in cloud '$resolvedCloud' (C26 win365MicrosoftHostedNetwork=false). Provide an Azure Network Connection (-Win365AncId)."
    }
    if ($Win365ProvisioningMode -eq 'frontlineDedicated' -and -not $frontlineDedicatedSupported) {
        throw "Windows 365 Frontline Dedicated mode ('frontlineDedicated') is not supported in cloud '$resolvedCloud' (C26 win365Frontline must be true)."
    }
    if ($Win365ProvisioningMode -eq 'frontlineShared' -and -not $frontlineSharedSupported) {
        throw "Windows 365 Frontline Shared mode ('frontlineShared') is not supported in cloud '$resolvedCloud' (C26 win365FrontlineShared must be true)."
    }
    if ($requiresAnc -and [string]::IsNullOrWhiteSpace($resolvedWin365AncId)) {
        throw "Windows 365 in cloud '$resolvedCloud' requires an Azure Network Connection (C26 win365RequiresAnc=true / win365MicrosoftHostedNetwork=false). Pass -Win365AncId or provide win365AncId in entra-manifest.json."
    }
}

if (-not $PSCmdlet.ShouldProcess("Microsoft Intune ($stampPrefix, cloud=$resolvedCloud)", 'Deploy AVD Settings Catalog and compliance profiles')) {
    return
}

if (-not $isDryRun -and $null -eq $GraphInvoker) {
    $script:UseMgGraph = Initialize-IntuneGraphSession -CloudEnv $cloudEnv -IncludeWin365Scopes $IncludeWin365.IsPresent -ExpectedTenantId $expectedTenantId
    Assert-AvdCloudContextMatch -CloudEnv $cloudEnv -TargetCloud $resolvedCloud -ExpectedTenantId $expectedTenantId -SkipSessionCheck $false
    if ($IncludeWin365.IsPresent -and -not $script:UseMgGraph) {
        throw 'Win365 Graph operations require Microsoft.Graph (Connect-MgGraph); az rest fallback is disabled.'
    }
}

$resolvedTenantId = $expectedTenantId
if ([string]::IsNullOrWhiteSpace($resolvedTenantId)) {
    $getMgCtxCmd = Get-Item -LiteralPath 'Function:Get-MgContext' -ErrorAction SilentlyContinue
    if ($null -eq $getMgCtxCmd -and -not $isDryRun -and $null -ne (Get-Module -Name 'Microsoft.Graph.Authentication')) {
        $getMgCtxCmd = Get-Command 'Get-MgContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $getMgCtxCmd) {
        $mgCtxNow = & $getMgCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $mgCtxNow -and $null -ne $mgCtxNow.PSObject.Properties['TenantId'] -and -not [string]::IsNullOrWhiteSpace([string]$mgCtxNow.TenantId)) {
            $resolvedTenantId = ([string]$mgCtxNow.TenantId).Trim()
        }
    }
}
if ([string]::IsNullOrWhiteSpace($resolvedTenantId)) {
    $getAzCtxCmd = Get-Item -LiteralPath 'Function:Get-AzContext' -ErrorAction SilentlyContinue
    if ($null -eq $getAzCtxCmd -and -not $isDryRun -and $null -ne (Get-Module -Name 'Az.Accounts')) {
        $getAzCtxCmd = Get-Command 'Get-AzContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $getAzCtxCmd) {
        $azCtxNow = & $getAzCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $azCtxNow -and $null -ne $azCtxNow.PSObject.Properties['Tenant'] -and $null -ne $azCtxNow.Tenant -and $null -ne $azCtxNow.Tenant.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$azCtxNow.Tenant.Id)) {
            $resolvedTenantId = ([string]$azCtxNow.Tenant.Id).Trim()
        }
    }
}

# 1. Preflight check: Intune licensing (read-only check; never purchases licenses)
$skusResponse = Invoke-GraphRequest -Method 'GET' -Uri "$graphBaseUri/v1.0/subscribedSkus" -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
$hasIntunePlan = $false
if ($null -ne $skusResponse -and $null -ne $skusResponse.PSObject.Properties['value']) {
    foreach ($sku in $skusResponse.value) {
        if ($sku.capabilityStatus -ne 'Enabled') {
            continue
        }
        foreach ($plan in $sku.servicePlans) {
            if ($plan.servicePlanName -like 'INTUNE_A*' -and $plan.provisioningStatus -eq 'Success') {
                $hasIntunePlan = $true
                break
            }
        }
        if ($hasIntunePlan) {
            break
        }
    }
}
if (-not $hasIntunePlan) {
    throw 'Intune license preflight failed: no enabled SKU with an active INTUNE_A* service plan was found in the tenant.'
}

# 2. Preflight check: MDM auto-enrollment and Windows multi-session device enrollment restrictions
$enrollmentConfigs = Invoke-GraphRequest -Method 'GET' -Uri "$graphBaseUri/beta/deviceManagement/deviceEnrollmentConfigurations" -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
if ($null -ne $enrollmentConfigs -and $null -ne $enrollmentConfigs.PSObject.Properties['value']) {
    foreach ($cfg in $enrollmentConfigs.value) {
        if ($null -ne $cfg.PSObject.Properties['windowsRestriction'] -and $null -ne $cfg.windowsRestriction) {
            if ($cfg.windowsRestriction.platformBlocked -eq $true) {
                throw "MDM enrollment check failed: Windows device enrollment is blocked by configuration '$($cfg.displayName)' ($($cfg.id))."
            }
        }
    }
}

# 2a. Preflight check: Windows 365 license/API access and ANC health (read-only; before any writes)
if ($IncludeWin365.IsPresent) {
    try {
        $ancResp = Invoke-GraphRequest -Method 'GET' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/onPremisesConnections" -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
    } catch {
        if ($_.Exception.Message -match '403|Forbidden|accessDenied') {
            throw "Windows 365 preflight failed (403 Forbidden on virtualEndpoint/onPremisesConnections): verify an active Windows 365 Enterprise or Frontline license and CloudPC.ReadWrite.All scope, or omit -IncludeWin365 and pass -DeployAssignmentFilters for Intune-only deployment. Underlying error: $($_.Exception.Message)"
        }
        throw
    }
    if ($null -ne $ancResp -and $null -ne $ancResp.PSObject.Properties['value']) {
        foreach ($anc in $ancResp.value) {
            if ($null -ne $anc.PSObject.Properties['healthCheckStatus'] -and $anc.healthCheckStatus -eq 'failed') {
                throw "Windows 365 Azure Network Connection (ANC) '$($anc.displayName)' ($($anc.id)) has healthCheckStatus='failed'."
            }
        }
    }
}

$settingsCatalogDir = Join-Path $resolvedProfilesDir 'settings-catalog'
$complianceDir = Join-Path $resolvedProfilesDir 'compliance'

$allSettingsCatalogFiles = @(Get-ChildItem -Path $settingsCatalogDir -Filter '*.json' -File | Sort-Object Name)
$settingsCatalogFiles = @()
foreach ($scf in $allSettingsCatalogFiles) {
    if (-not $IncludeGpuProfile.IsPresent -and $scf.Name -eq 'avd-gpu-graphics-encoding.json') {
        continue
    }
    if (-not $IncludeStaffAiGovernance.IsPresent -and $scf.Name -in @('avd-staff-ai-edge-lockdown.json', 'avd-staff-ai-tenant-restrictions-v2.json')) {
        continue
    }
    $scfObj = Get-Content -LiteralPath $scf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $profCompliance = if ($null -ne $scfObj.PSObject.Properties['complianceProfile'] -and -not [string]::IsNullOrWhiteSpace([string]$scfObj.complianceProfile)) {
        ([string]$scfObj.complianceProfile).Trim().ToLowerInvariant()
    } else {
        'standard'
    }
    if ($profCompliance -eq 'itar-cui' -and $resolvedComplianceProfile -ne 'itar-cui') {
        continue
    }
    $settingsCatalogFiles += $scf
}
$complianceFiles = @(Get-ChildItem -Path $complianceDir -Filter '*.json' -File | Sort-Object Name)

if ($settingsCatalogFiles.Count -eq 0) {
    throw "No Settings Catalog profile JSON templates found in '$settingsCatalogDir'."
}
if ($complianceFiles.Count -eq 0) {
    throw "No compliance policy JSON templates found in '$complianceDir'."
}

$settingsCatalogPolicyIds = @()
$deviceConfigPolicyIds = @()
$runManifestResources = @()
$assignmentFilterMap = [ordered]@{}
$useAssignmentFilters = $DeployAssignmentFilters.IsPresent -or $IncludeWin365.IsPresent

try {
# 2b. Optional Platform Assignment Filters deployment (avd-multisession, avd-personal, win365-cloudpc, physical-desktop)
if ($useAssignmentFilters) {
    $filtersDir = Join-Path $resolvedProfilesDir 'filters'
    if (Test-Path -LiteralPath $filtersDir) {
        $filterFiles = @(Get-ChildItem -Path $filtersDir -Filter '*.json' -File | Sort-Object Name)
        foreach ($filterFile in $filterFiles) {
            $filterObj = Get-Content -LiteralPath $filterFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $stampedFilterName = Get-StampedName -RawName ([string]$filterObj.displayName) -StampPrefix $stampPrefix
            $filterPayload = [ordered]@{
                displayName = $stampedFilterName
                description = [string]$filterObj.description
                platform    = [string]$filterObj.platform
                rule        = [string]$filterObj.rule
            }
            # Graph assignmentFilters does not support OData $filter=displayName; list and filter client-side.
            $filterQueryUri = "$graphBaseUri/beta/deviceManagement/assignmentFilters"
            $existingFilterResp = Invoke-GraphRequest -Method 'GET' -Uri $filterQueryUri -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $matchedFilter = $null
            if ($null -ne $existingFilterResp -and $null -ne $existingFilterResp.PSObject.Properties['value']) {
                $matchedFilter = @($existingFilterResp.value | Where-Object { $_.displayName -eq $stampedFilterName } | Select-Object -First 1)
            }
            $filterCreated = $false
            $filterId = ''
            if ($null -ne $matchedFilter -and $matchedFilter.Count -gt 0 -and $null -ne $matchedFilter[0]) {
                $filterId = [string]$matchedFilter[0].id
                $patchFilterUri = "$graphBaseUri/beta/deviceManagement/assignmentFilters/$filterId"
                $patchFilterPayload = [ordered]@{
                    displayName = $stampedFilterName
                    description = [string]$filterObj.description
                    rule        = [string]$filterObj.rule
                }
                $null = Invoke-GraphRequest -Method 'PATCH' -Uri $patchFilterUri -Body $patchFilterPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
                $filterCreated = $false
            } else {
                $postFilterUri = "$graphBaseUri/beta/deviceManagement/assignmentFilters"
                $createdFilter = Invoke-GraphRequest -Method 'POST' -Uri $postFilterUri -Body $filterPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
                $filterId = [string]$createdFilter.id
                $filterCreated = $true
            }
            $assignmentFilterMap[$filterFile.BaseName] = $filterId
            $runManifestResources += [ordered]@{
                resourceType = 'assignmentFilter'
                id           = $filterId
                displayName  = $stampedFilterName
                sourceFile   = $filterFile.Name
                created      = $filterCreated
                assignedTo   = 'tenant'
            }
        }
    }
}

# 3. Idempotent Settings Catalog profiles deployment & assignment
foreach ($profileFile in $settingsCatalogFiles) {
    $profileObj = Get-Content -LiteralPath $profileFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $stampedName = Get-StampedName -RawName ([string]$profileObj.name) -StampPrefix $stampPrefix
    $payload = ConvertTo-GraphConfigurationPolicyPayload -ProfileObject $profileObj -StampedName $stampedName

    $escapedName = $stampedName.Replace("'", "''")
    $encodedFilter = [System.Uri]::EscapeDataString("name eq '$escapedName'")
    $filterUri = "$graphBaseUri/beta/deviceManagement/configurationPolicies?`$filter=$encodedFilter"
    $existingResp = Invoke-GraphRequest -Method 'GET' -Uri $filterUri -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri

    $matchedPolicy = $null
    if ($null -ne $existingResp -and $null -ne $existingResp.PSObject.Properties['value']) {
        $matchedPolicy = @($existingResp.value | Where-Object { $_.name -eq $stampedName } | Select-Object -First 1)
    }

    $wasCreated = $false
    $policyId = ''
    if ($null -ne $matchedPolicy -and $matchedPolicy.Count -gt 0 -and $null -ne $matchedPolicy[0]) {
        $policyId = [string]$matchedPolicy[0].id
        $patchUri = "$graphBaseUri/beta/deviceManagement/configurationPolicies/$policyId"
        $patchPayload = [ordered]@{
            name        = $payload.name
            description = $payload.description
        }
        $null = Invoke-GraphRequest -Method 'PATCH' -Uri $patchUri -Body $patchPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $wasCreated = $false
    } else {
        $postUri = "$graphBaseUri/beta/deviceManagement/configurationPolicies"
        $createdPolicy = Invoke-GraphRequest -Method 'POST' -Uri $postUri -Body $payload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $policyId = [string]$createdPolicy.id
        $wasCreated = $true
    }

    $assignPayload = New-GroupAssignmentPayload -PolicyObject $profileObj -TargetGroupId $targetDeviceGroupId -AssignmentFilterMap $assignmentFilterMap -RequireResolvedFilters $useAssignmentFilters
    $assignUri = "$graphBaseUri/beta/deviceManagement/configurationPolicies/$policyId/assign"
    $null = Invoke-GraphRequest -Method 'POST' -Uri $assignUri -Body $assignPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri

    $settingsCatalogPolicyIds += $policyId
    $runManifestResources += [ordered]@{
        resourceType = 'configurationPolicy'
        id           = $policyId
        displayName  = $stampedName
        sourceFile   = $profileFile.Name
        created      = $wasCreated
        assignedTo   = $targetDeviceGroupId
    }
}

# 3b. Idempotent Custom OMA-URI (deviceConfigurations) profiles deployment & assignment
$customOmaDir = Join-Path $resolvedProfilesDir 'custom-oma-uri'
if (Test-Path -LiteralPath $customOmaDir) {
    $customOmaFiles = @(Get-ChildItem -Path $customOmaDir -Filter '*.json' -File | Sort-Object Name)
    foreach ($omaFile in $customOmaFiles) {
        $omaObj = Get-Content -LiteralPath $omaFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $stampedOmaName = Get-StampedName -RawName ([string]$omaObj.displayName) -StampPrefix $stampPrefix
        $omaPayload = [ordered]@{
            '@odata.type' = '#microsoft.graph.windows10CustomConfiguration'
            displayName   = $stampedOmaName
            description   = [string]$omaObj.description
            omaSettings   = @($omaObj.omaSettings)
        }
        $escapedOmaName = $stampedOmaName.Replace("'", "''")
        $encodedOmaFilter = [System.Uri]::EscapeDataString("displayName eq '$escapedOmaName'")
        $omaQueryUri = "$graphBaseUri/v1.0/deviceManagement/deviceConfigurations?`$filter=$encodedOmaFilter"
        $existingOmaResp = Invoke-GraphRequest -Method 'GET' -Uri $omaQueryUri -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $matchedOma = $null
        if ($null -ne $existingOmaResp -and $null -ne $existingOmaResp.PSObject.Properties['value']) {
            $matchedOma = @($existingOmaResp.value | Where-Object { $_.displayName -eq $stampedOmaName } | Select-Object -First 1)
        }
        $omaCreated = $false
        $omaId = ''
        if ($null -ne $matchedOma -and $matchedOma.Count -gt 0 -and $null -ne $matchedOma[0]) {
            $omaId = [string]$matchedOma[0].id
            $patchOmaUri = "$graphBaseUri/v1.0/deviceManagement/deviceConfigurations/$omaId"
            $null = Invoke-GraphRequest -Method 'PATCH' -Uri $patchOmaUri -Body $omaPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $omaCreated = $false
        } else {
            $postOmaUri = "$graphBaseUri/v1.0/deviceManagement/deviceConfigurations"
            $createdOma = Invoke-GraphRequest -Method 'POST' -Uri $postOmaUri -Body $omaPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $omaId = [string]$createdOma.id
            $omaCreated = $true
        }
        $omaAssignPayload = New-GroupAssignmentPayload -PolicyObject $omaObj -TargetGroupId $targetDeviceGroupId -AssignmentFilterMap $assignmentFilterMap -RequireResolvedFilters $useAssignmentFilters
        $omaAssignUri = "$graphBaseUri/v1.0/deviceManagement/deviceConfigurations/$omaId/assign"
        $null = Invoke-GraphRequest -Method 'POST' -Uri $omaAssignUri -Body $omaAssignPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri

        $deviceConfigPolicyIds += $omaId
        $runManifestResources += [ordered]@{
            resourceType = 'deviceConfiguration'
            id           = $omaId
            displayName  = $stampedOmaName
            sourceFile   = $omaFile.Name
            created      = $omaCreated
            assignedTo   = $targetDeviceGroupId
        }
    }
}

# 4. Idempotent Compliance Policy deployment & assignment
# Ensure tenant-wide 'no policy = noncompliant' (secureByDefault = true, avd-assess methods/intune.md step 6)
$dmUri = "$graphBaseUri/v1.0/deviceManagement"
$dmSettingsUri = "$dmUri/settings"
$dmSettings = Invoke-GraphRequest -Method 'GET' -Uri $dmSettingsUri -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
$isSecureByDefault = ($null -ne $dmSettings -and $null -ne $dmSettings.PSObject.Properties['secureByDefault'] -and $dmSettings.secureByDefault -eq $true)
if (-not $isSecureByDefault) {
    $null = Invoke-GraphRequest -Method 'PATCH' -Uri $dmUri -Body ([ordered]@{ settings = [ordered]@{ secureByDefault = $true } }) -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
}

$compliancePolicyIds = @()
foreach ($compFile in $complianceFiles) {
    $compObj = Get-Content -LiteralPath $compFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $stampedDisplayName = Get-StampedName -RawName ([string]$compObj.displayName) -StampPrefix $stampPrefix

    $compPayload = [ordered]@{}
    foreach ($prop in $compObj.PSObject.Properties) {
        $compPayload[$prop.Name] = $prop.Value
    }
    $compPayload['displayName'] = $stampedDisplayName

    $escapedDisplayName = $stampedDisplayName.Replace("'", "''")
    $encodedCompFilter = [System.Uri]::EscapeDataString("displayName eq '$escapedDisplayName'")
    $filterUri = "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies?`$filter=$encodedCompFilter"
    $existingResp = Invoke-GraphRequest -Method 'GET' -Uri $filterUri -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri

    $matchedComp = $null
    if ($null -ne $existingResp -and $null -ne $existingResp.PSObject.Properties['value']) {
        $matchedComp = @($existingResp.value | Where-Object { $_.displayName -eq $stampedDisplayName } | Select-Object -First 1)
    }

    $wasCreated = $false
    $compPolicyId = ''
    if ($null -ne $matchedComp -and $matchedComp.Count -gt 0 -and $null -ne $matchedComp[0]) {
        $compPolicyId = [string]$matchedComp[0].id
        $patchUri = "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies/$compPolicyId"
        $compPatchPayload = [ordered]@{}
        foreach ($key in $compPayload.Keys) {
            if ($key -ne 'scheduledActionsForRule') {
                $compPatchPayload[$key] = $compPayload[$key]
            }
        }
        $null = Invoke-GraphRequest -Method 'PATCH' -Uri $patchUri -Body $compPatchPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $wasCreated = $false
    } else {
        $postUri = "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies"
        $createdComp = Invoke-GraphRequest -Method 'POST' -Uri $postUri -Body $compPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $compPolicyId = [string]$createdComp.id
        $wasCreated = $true
    }

    $assignPayload = New-GroupAssignmentPayload -PolicyObject $compObj -TargetGroupId $targetDeviceGroupId -AssignmentFilterMap $assignmentFilterMap -RequireResolvedFilters $useAssignmentFilters
    $assignUri = "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies/$compPolicyId/assign"
    $null = Invoke-GraphRequest -Method 'POST' -Uri $assignUri -Body $assignPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri

    $compliancePolicyIds += $compPolicyId
    $runManifestResources += [ordered]@{
        resourceType = 'deviceCompliancePolicy'
        id           = $compPolicyId
        displayName  = $stampedDisplayName
        sourceFile   = $compFile.Name
        created      = $wasCreated
        assignedTo   = $targetDeviceGroupId
    }
}

# 4b. Optional Windows 365 Cloud PC Provisioning Policies and User Settings (-IncludeWin365)
$win365ProvisioningPolicyIds = @()
$win365UserSettingsIds = @()
if ($IncludeWin365.IsPresent) {
    $win365UsersGroupId = if ($null -ne $entraManifest.groups.PSObject.Properties['win365UsersGroupId'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.groups.win365UsersGroupId)) {
        [string]$entraManifest.groups.win365UsersGroupId
    } else {
        $avdUsersGroupId
    }

    $win365Dir = Join-Path $resolvedProfilesDir 'win365'
    $provFile = Join-Path $win365Dir 'provisioning-policy.json'
    if (Test-Path -LiteralPath $provFile) {
        $provObj = Get-Content -LiteralPath $provFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $stampedProvName = Get-StampedName -RawName ([string]$provObj.displayName) -StampPrefix $stampPrefix
        $provPayload = [ordered]@{}
        foreach ($prop in $provObj.PSObject.Properties) {
            $provPayload[$prop.Name] = $prop.Value
        }
        $provPayload['displayName'] = $stampedProvName
        if (-not [string]::IsNullOrWhiteSpace($resolvedWin365AncId)) {
            $provPayload['domainJoinConfigurations'] = @(
                [ordered]@{
                    domainJoinType         = 'azureADJoin'
                    onPremisesConnectionId = $resolvedWin365AncId
                }
            )
        }

        $existingProvResp = Invoke-GraphRequest -Method 'GET' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies" -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $matchedProv = $null
        if ($null -ne $existingProvResp -and $null -ne $existingProvResp.PSObject.Properties['value']) {
            $matchedProv = @($existingProvResp.value | Where-Object { $_.displayName -eq $stampedProvName } | Select-Object -First 1)
        }
        $provCreated = $false
        $provId = ''
        if ($null -ne $matchedProv -and $matchedProv.Count -gt 0 -and $null -ne $matchedProv[0]) {
            $provId = [string]$matchedProv[0].id
            $null = Invoke-GraphRequest -Method 'PATCH' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies/$provId" -Body $provPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $provCreated = $false
        } else {
            $createdProv = Invoke-GraphRequest -Method 'POST' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies" -Body $provPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $provId = [string]$createdProv.id
            $provCreated = $true
        }
        $provAssignPayload = [ordered]@{
            assignments = @(
                [ordered]@{
                    target = [ordered]@{
                        '@odata.type' = '#microsoft.graph.cloudPcManagementGroupAssignmentTarget'
                        groupId       = $win365UsersGroupId
                    }
                }
            )
        }
        $null = Invoke-GraphRequest -Method 'POST' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies/$provId/assign" -Body $provAssignPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $win365ProvisioningPolicyIds += $provId
        $runManifestResources += [ordered]@{
            resourceType = 'cloudPcProvisioningPolicy'
            id           = $provId
            displayName  = $stampedProvName
            sourceFile   = 'provisioning-policy.json'
            created      = $provCreated
            assignedTo   = $win365UsersGroupId
        }
    }

    $userSettingFile = Join-Path $win365Dir 'user-setting.json'
    if (Test-Path -LiteralPath $userSettingFile) {
        $usObj = Get-Content -LiteralPath $userSettingFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $stampedUsName = Get-StampedName -RawName ([string]$usObj.displayName) -StampPrefix $stampPrefix
        $usPayload = [ordered]@{}
        foreach ($prop in $usObj.PSObject.Properties) {
            $usPayload[$prop.Name] = $prop.Value
        }
        $usPayload['displayName'] = $stampedUsName

        $existingUsResp = Invoke-GraphRequest -Method 'GET' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/userSettings" -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $matchedUs = $null
        if ($null -ne $existingUsResp -and $null -ne $existingUsResp.PSObject.Properties['value']) {
            $matchedUs = @($existingUsResp.value | Where-Object { $_.displayName -eq $stampedUsName } | Select-Object -First 1)
        }
        $usCreated = $false
        $usId = ''
        if ($null -ne $matchedUs -and $matchedUs.Count -gt 0 -and $null -ne $matchedUs[0]) {
            $usId = [string]$matchedUs[0].id
            $null = Invoke-GraphRequest -Method 'PATCH' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/userSettings/$usId" -Body $usPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $usCreated = $false
        } else {
            $createdUs = Invoke-GraphRequest -Method 'POST' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/userSettings" -Body $usPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $usId = [string]$createdUs.id
            $usCreated = $true
        }
        $usAssignPayload = [ordered]@{
            assignments = @(
                [ordered]@{
                    target = [ordered]@{
                        '@odata.type' = '#microsoft.graph.cloudPcManagementGroupAssignmentTarget'
                        groupId       = $win365UsersGroupId
                    }
                }
            )
        }
        $null = Invoke-GraphRequest -Method 'POST' -Uri "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/userSettings/$usId/assign" -Body $usAssignPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $win365UserSettingsIds += $usId
        $runManifestResources += [ordered]@{
            resourceType = 'cloudPcUserSetting'
            id           = $usId
            displayName  = $stampedUsName
            sourceFile   = 'user-setting.json'
            created      = $usCreated
            assignedTo   = $win365UsersGroupId
        }
    }

    $win365CompFile = Join-Path $win365Dir 'compliance-policy.json'
    if (Test-Path -LiteralPath $win365CompFile) {
        $cloudPcDeviceGroupId = if ($null -ne $entraManifest.groups.PSObject.Properties['cloudPcDynamicGroupId'] -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest.groups.cloudPcDynamicGroupId)) {
            [string]$entraManifest.groups.cloudPcDynamicGroupId
        } else {
            $targetDeviceGroupId
        }

        $win365CompObj = Get-Content -LiteralPath $win365CompFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $stampedWin365CompName = Get-StampedName -RawName ([string]$win365CompObj.displayName) -StampPrefix $stampPrefix
        $win365CompPayload = [ordered]@{}
        foreach ($prop in $win365CompObj.PSObject.Properties) {
            $win365CompPayload[$prop.Name] = $prop.Value
        }
        $win365CompPayload['displayName'] = $stampedWin365CompName

        $escapedWin365CompName = $stampedWin365CompName.Replace("'", "''")
        $encodedWin365CompFilter = [System.Uri]::EscapeDataString("displayName eq '$escapedWin365CompName'")
        $existingWin365CompResp = Invoke-GraphRequest -Method 'GET' -Uri "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies?`$filter=$encodedWin365CompFilter" -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $matchedWin365Comp = $null
        if ($null -ne $existingWin365CompResp -and $null -ne $existingWin365CompResp.PSObject.Properties['value']) {
            $matchedWin365Comp = @($existingWin365CompResp.value | Where-Object { $_.displayName -eq $stampedWin365CompName } | Select-Object -First 1)
        }
        $win365CompCreated = $false
        $win365CompId = ''
        if ($null -ne $matchedWin365Comp -and $matchedWin365Comp.Count -gt 0 -and $null -ne $matchedWin365Comp[0]) {
            $win365CompId = [string]$matchedWin365Comp[0].id
            $win365CompPatchPayload = [ordered]@{}
            foreach ($key in $win365CompPayload.Keys) {
                if ($key -ne 'scheduledActionsForRule') {
                    $win365CompPatchPayload[$key] = $win365CompPayload[$key]
                }
            }
            $null = Invoke-GraphRequest -Method 'PATCH' -Uri "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies/$win365CompId" -Body $win365CompPatchPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $win365CompCreated = $false
        } else {
            $createdWin365Comp = Invoke-GraphRequest -Method 'POST' -Uri "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies" -Body $win365CompPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
            $win365CompId = [string]$createdWin365Comp.id
            $win365CompCreated = $true
        }

        $win365CompTarget = [ordered]@{
            '@odata.type' = '#microsoft.graph.groupAssignmentTarget'
            groupId       = $cloudPcDeviceGroupId
        }
        if ($useAssignmentFilters -and $assignmentFilterMap.Contains('win365-cloudpc')) {
            $win365CompTarget['deviceAndAppManagementAssignmentFilterId'] = [string]$assignmentFilterMap['win365-cloudpc']
            $win365CompTarget['deviceAndAppManagementAssignmentFilterType'] = 'include'
        }
        $win365CompAssignPayload = [ordered]@{
            assignments = @(
                [ordered]@{
                    target = $win365CompTarget
                }
            )
        }
        $null = Invoke-GraphRequest -Method 'POST' -Uri "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies/$win365CompId/assign" -Body $win365CompAssignPayload -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
        $runManifestResources += [ordered]@{
            resourceType = 'deviceCompliancePolicy'
            id           = $win365CompId
            displayName  = $stampedWin365CompName
            sourceFile   = 'compliance-policy.json'
            created      = $win365CompCreated
            assignedTo   = $cloudPcDeviceGroupId
        }
    }
}
} finally {
    if ($runManifestResources.Count -gt 0) {
        $partialManifest = [ordered]@{
            schema                          = 'avd-ops-intune-run-manifest/v1'
            stampPrefix                     = $stampPrefix
            environment                     = $environment
            cloud                           = $resolvedCloud
            complianceProfile               = $resolvedComplianceProfile
            prefix                          = $resolvedPrefix
            targetDeviceGroupId             = $targetDeviceGroupId
            avdUsersGroupId                 = $avdUsersGroupId
            tenantComplianceSecureByDefault = $true
            generatedAtUtc                  = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            dryRun                          = [bool]$isDryRun
            resources                       = $runManifestResources
        }
        if (-not [string]::IsNullOrWhiteSpace($resolvedTenantId)) {
            $partialManifest['tenantId'] = $resolvedTenantId
        }
        $partialJson = $partialManifest | ConvertTo-Json -Depth 10
        $partialParent = Split-Path -Parent $RunManifestPath
        if ($partialParent -and -not (Test-Path -LiteralPath $partialParent)) {
            $null = New-Item -ItemType Directory -Path $partialParent -Force
        }
        [System.IO.File]::WriteAllText($RunManifestPath, $partialJson + "`n", [System.Text.UTF8Encoding]::new($false))
    }
}

# 5. Write intune-run-manifest.json and intune-manifest.json
$runManifest = [ordered]@{
    schema                        = 'avd-ops-intune-run-manifest/v1'
    stampPrefix                   = $stampPrefix
    environment                   = $environment
    cloud                         = $resolvedCloud
    complianceProfile             = $resolvedComplianceProfile
    prefix                        = $resolvedPrefix
    targetDeviceGroupId           = $targetDeviceGroupId
    avdUsersGroupId               = $avdUsersGroupId
    tenantComplianceSecureByDefault = $true
    generatedAtUtc                = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    dryRun                        = [bool]$isDryRun
    resources                     = $runManifestResources
}
if (-not [string]::IsNullOrWhiteSpace($resolvedTenantId)) {
    $runManifest['tenantId'] = $resolvedTenantId
}

$runJson = $runManifest | ConvertTo-Json -Depth 10
$runParent = Split-Path -Parent $RunManifestPath
if ($runParent -and -not (Test-Path -LiteralPath $runParent)) {
    $null = New-Item -ItemType Directory -Path $runParent -Force
}
[System.IO.File]::WriteAllText($RunManifestPath, $runJson + "`n", [System.Text.UTF8Encoding]::new($false))

$handoffManifest = [ordered]@{
    schema                  = 'avd-ops-intune-manifest/v1'
    environment             = $environment
    cloud                   = $resolvedCloud
    complianceProfile       = $resolvedComplianceProfile
    targetDeviceGroupId     = $targetDeviceGroupId
    settingsCatalogProfiles = @($settingsCatalogPolicyIds)
    compliancePolicyId      = [string]$compliancePolicyIds[0]
}
if ($deviceConfigPolicyIds.Count -gt 0) {
    $handoffManifest['deviceConfigurationProfiles'] = @($deviceConfigPolicyIds)
}
if ($assignmentFilterMap.Count -gt 0) {
    $handoffManifest['assignmentFilters'] = $assignmentFilterMap
}
if ($IncludeWin365.IsPresent) {
    $handoffManifest['win365'] = [ordered]@{
        provisioningPolicyIds = @($win365ProvisioningPolicyIds)
        userSettingsIds       = @($win365UserSettingsIds)
    }
}

$handoffJson = $handoffManifest | ConvertTo-Json -Depth 10
$outputParent = Split-Path -Parent $OutputPath
if ($outputParent -and -not (Test-Path -LiteralPath $outputParent)) {
    $null = New-Item -ItemType Directory -Path $outputParent -Force
}
[System.IO.File]::WriteAllText($OutputPath, $handoffJson + "`n", [System.Text.UTF8Encoding]::new($false))

$pythonExe = Resolve-PythonExecutable
$validateScript = Join-Path $PSScriptRoot 'validate.py'
& $pythonExe $validateScript --manifest $OutputPath
if ($LASTEXITCODE -ne 0) {
    throw "Contract validation failed for '$OutputPath'."
}

if ($SyncApps.IsPresent) {
    $syncScript = Join-Path $PSScriptRoot 'Sync-EvergreenApps.ps1'
    $syncParams = @{ OutputPath = $AppsOutputPath }
    if ($isDryRun) { $syncParams['DryRun'] = $true }
    & $syncScript @syncParams
}
