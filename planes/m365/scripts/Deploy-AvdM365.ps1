# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
<#
.SYNOPSIS
    Deploys the AVD and Windows 365 Microsoft 365 workplace baseline.
.DESCRIPTION
    Validates required M365 service plans, discovers dynamic tenant context from
    Microsoft Graph, deploys verified Intune Settings Catalog policies for
    OneDrive (Silent Account Config, silent Known Folder Move, Files On-Demand)
    and Microsoft 365 Apps / Outlook (Shared Computer Activation, update channel,
    Cached Exchange Mode), deploys the SlimCore MSIX allowlist OMA-URI policy on
    Commercial clouds (or records WebRTC prerequisites on US Gov), optionally
    targets Intune assignment filters, and patches SharePoint tenant settings.
.PARAMETER EntraManifestPath
    Path to the Entra handoff manifest JSON produced by planes/entra.
.PARAMETER BaselinePath
    Path to the declarative M365 VDI workplace baseline JSON.
.PARAMETER OutputPath
    Destination path for the emitted avd-ops-m365-manifest/v1 contract JSON.
.PARAMETER RunManifestPath
    Destination path for the stateful avd-ops-m365-run-manifest/v1 teardown ledger.
.PARAMETER Cloud
    Target cloud environment profile (commercial or usgov) resolved via C26.
.PARAMETER TenantId
    Optional expected Entra tenant ID used to guard active delegated Graph sessions.
.PARAMETER AssignmentFilterNames
    Optional canonical Intune assignment filter keys to target (for example:
    avd-multisession, avd-personal, win365-cloudpc, physical-desktop).
.PARAMETER UseAssignmentFilters
    Resolve and apply Intune assignment filters on policy assignments.
.PARAMETER IncludeWin365
    Enable assignment filter targeting across avd-multisession, avd-personal,
    and win365-cloudpc when AssignmentFilterNames is not explicitly provided.
.PARAMETER DryRun
    Simulate Graph calls without mutating tenant resources.
.EXAMPLE
    ./Deploy-AvdM365.ps1 -EntraManifestPath ./entra-manifest.json -UseAssignmentFilters -IncludeWin365 -DryRun
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()][string]$EntraManifestPath = './entra-manifest.json',
    [Parameter()][string]$BaselinePath = './baselines/vdi-workplace-baseline.json',
    [Parameter()][string]$OutputPath = './m365-manifest.json',
    [Parameter()][string]$RunManifestPath = './m365-run-manifest.json',
    [Parameter()][ValidateSet('commercial', 'usgov')][string]$Cloud = 'commercial',
    [Parameter()][string]$TenantId = '',
    [Parameter()][string[]]$AssignmentFilterNames = @(),
    [Parameter()][switch]$UseAssignmentFilters,
    [Parameter()][switch]$IncludeWin365,
    [Parameter()][switch]$DryRun
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-PythonCommand {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    foreach ($candidate in @('python3', 'python')) {
        $cmd = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($null -ne $cmd -and $cmd.Source -notlike '*WindowsApps*') {
            return $cmd.Source
        }
    }
    $pyLauncher = Get-Command 'py' -ErrorAction SilentlyContinue
    if ($null -ne $pyLauncher) {
        return $pyLauncher.Source
    }
    $localPy = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'
    if (Test-Path -LiteralPath $localPy) {
        return $localPy
    }
    throw 'Python 3 interpreter not found on PATH.'
}

function Resolve-AvdCloudEnvironment {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable], [System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter()][ValidateSet('commercial', 'usgov')][string]$Cloud = 'commercial',
        [Parameter()][string]$ContractPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'contracts/cloud-environments.json')
    )
    if (-not (Test-Path -LiteralPath $ContractPath)) {
        throw "Cloud environments contract (C26) not found at '$ContractPath'."
    }
    $contract = Get-Content -LiteralPath $ContractPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
    if (-not $contract.ContainsKey('clouds') -or -not $contract['clouds'].ContainsKey($Cloud)) {
        throw "Cloud '$Cloud' not defined in '$ContractPath'."
    }
    $cloudDef = $contract['clouds'][$Cloud]

    if (-not $cloudDef.ContainsKey('m365') -or $null -eq $cloudDef['m365']) {
        $cloudDef['m365'] = @{}
    }
    if (-not $cloudDef['m365'].ContainsKey('sharePointSuffix') -or [string]::IsNullOrWhiteSpace([string]$cloudDef['m365']['sharePointSuffix'])) {
        $cloudDef['m365']['sharePointSuffix'] = if ($Cloud -eq 'usgov') { '.sharepoint.us' } else { '.sharepoint.com' }
    }

    if (-not $cloudDef.ContainsKey('capabilities') -or $null -eq $cloudDef['capabilities']) {
        $cloudDef['capabilities'] = @{}
    }
    if (-not $cloudDef['capabilities'].ContainsKey('teamsVdiDefaultMode') -or [string]::IsNullOrWhiteSpace([string]$cloudDef['capabilities']['teamsVdiDefaultMode'])) {
        $cloudDef['capabilities']['teamsVdiDefaultMode'] = if ($Cloud -eq 'usgov') { 'WebRtc' } else { 'SlimCoreAndWebRtc' }
    }
    if (-not $cloudDef['capabilities'].ContainsKey('teamsVdiOptimizationModes')) {
        $cloudDef['capabilities']['teamsVdiOptimizationModes'] = if ($Cloud -eq 'usgov') {
            @('WebRtc', 'SlimCoreAndWebRtc')
        }
        else {
            @('SlimCore', 'SlimCoreAndWebRtc', 'WebRtc')
        }
    }

    return $cloudDef
}

function Test-AvdM365CloudBoundary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$TargetCloud,
        [Parameter(Mandatory)][hashtable]$CloudConfig,
        [Parameter()][hashtable]$EntraManifest,
        [Parameter()][bool]$IsDryRun = $false
    )

    if ($null -ne $EntraManifest -and $EntraManifest.ContainsKey('cloud') -and -not [string]::IsNullOrWhiteSpace([string]$EntraManifest['cloud'])) {
        $manifestCloud = [string]$EntraManifest['cloud']
        if ($manifestCloud -ne $TargetCloud) {
            throw "Cloud boundary mismatch: entra-manifest.json specifies cloud '$manifestCloud', but target cloud is '$TargetCloud'. Refusing cross-cloud operation."
        }
    }

    $expectedAzEnv = [string]$CloudConfig['psEnvironmentName']
    $expectedEntraEnv = [string]$CloudConfig['entraEnvironment']

    $mockPath = $env:AVD_OPS_MOCK_GRAPH_PATH
    if (-not [string]::IsNullOrWhiteSpace($mockPath) -and (Test-Path -LiteralPath $mockPath)) {
        $mockState = Get-Content -LiteralPath $mockPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        if ($mockState.ContainsKey('azEnvironment') -and -not [string]::IsNullOrWhiteSpace([string]$mockState['azEnvironment'])) {
            $mockAzEnv = [string]$mockState['azEnvironment']
            if ($mockAzEnv -ne $expectedAzEnv) {
                throw "Cloud boundary mismatch: active Az environment '$mockAzEnv' does not match target cloud '$TargetCloud' ('$expectedAzEnv')."
            }
        }
        if ($mockState.ContainsKey('mgEnvironment') -and -not [string]::IsNullOrWhiteSpace([string]$mockState['mgEnvironment'])) {
            $mockMgEnv = [string]$mockState['mgEnvironment']
            if ($mockMgEnv -ne $expectedEntraEnv) {
                throw "Cloud boundary mismatch: active MgGraph environment '$mockMgEnv' does not match target cloud '$TargetCloud' ('$expectedEntraEnv')."
            }
        }
    }

    $skipLiveSessionCheck = $IsDryRun -or -not [string]::IsNullOrWhiteSpace($mockPath)
    $azCtxCmd = Get-Item -LiteralPath 'Function:Get-AzContext' -ErrorAction SilentlyContinue
    if ($null -eq $azCtxCmd -and -not $skipLiveSessionCheck -and $null -ne (Get-Module -Name 'Az.Accounts')) {
        $azCtxCmd = Get-Command 'Get-AzContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $azCtxCmd) {
        $azCtx = & $azCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $azCtx -and $azCtx.PSObject.Properties['Environment'] -and $null -ne $azCtx.Environment -and $azCtx.Environment.PSObject.Properties['Name'] -and -not [string]::IsNullOrWhiteSpace([string]$azCtx.Environment.Name)) {
            $activeAzEnv = [string]$azCtx.Environment.Name
            if ($activeAzEnv -ne $expectedAzEnv) {
                throw "Cloud boundary mismatch: active Az context environment '$activeAzEnv' does not match target cloud '$TargetCloud' ('$expectedAzEnv')."
            }
        }
    }

    $mgCtxCmd = Get-Item -LiteralPath 'Function:Get-MgContext' -ErrorAction SilentlyContinue
    if ($null -eq $mgCtxCmd -and -not $skipLiveSessionCheck -and $null -ne (Get-Module -Name 'Microsoft.Graph.Authentication')) {
        $mgCtxCmd = Get-Command 'Get-MgContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $mgCtxCmd) {
        $mgCtx = & $mgCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $mgCtx -and $mgCtx.PSObject.Properties['Environment'] -and -not [string]::IsNullOrWhiteSpace([string]$mgCtx.Environment)) {
            $activeMgEnv = [string]$mgCtx.Environment
            if ($activeMgEnv -ne $expectedEntraEnv) {
                throw "Cloud boundary mismatch: active MgGraph environment '$activeMgEnv' does not match target cloud '$TargetCloud' ('$expectedEntraEnv'). Use Connect-MgGraph -Environment $expectedEntraEnv."
            }
        }
    }
    if (Test-Path -LiteralPath 'Alias:Invoke-GraphRequest') {
        Remove-Item -LiteralPath 'Alias:Invoke-GraphRequest' -Force -ErrorAction SilentlyContinue
    }
}

function Initialize-M365GraphSession {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][hashtable]$CloudConfig,
        [Parameter()][string]$ExpectedTenantId = ''
    )

    $normalizedExpectedTenant = if (-not [string]::IsNullOrWhiteSpace($ExpectedTenantId)) { $ExpectedTenantId.Trim() } else { '' }
    $expectedEntraEnv = [string]$CloudConfig['entraEnvironment']

    $getMgCtxCmd = Get-Item -LiteralPath 'Function:Get-MgContext' -ErrorAction SilentlyContinue
    $invokeMgCmd = Get-Item -LiteralPath 'Function:Invoke-MgGraphRequest' -ErrorAction SilentlyContinue
    if ($null -eq $getMgCtxCmd -and $null -eq $invokeMgCmd) {
        $authMod = Get-Module -Name 'Microsoft.Graph.Authentication' -ErrorAction SilentlyContinue
        if ($null -eq $authMod) {
            $available = Get-Module -ListAvailable -Name 'Microsoft.Graph.Authentication' | Select-Object -First 1
            if ($null -ne $available) {
                Import-Module -Name 'Microsoft.Graph.Authentication' -ErrorAction SilentlyContinue
            }
        }
        $getMgCtxCmd = Get-Command -Name 'Get-MgContext' -ErrorAction SilentlyContinue
        $invokeMgCmd = Get-Command -Name 'Invoke-MgGraphRequest' -ErrorAction SilentlyContinue
    }

    if ($null -eq $getMgCtxCmd -or $null -eq $invokeMgCmd) {
        return $false
    }

    $mgCtx = & $getMgCtxCmd -ErrorAction SilentlyContinue
    if ($null -eq $mgCtx) {
        return $false
    }

    if ($mgCtx.PSObject.Properties['Environment'] -and -not [string]::IsNullOrWhiteSpace([string]$mgCtx.Environment)) {
        $activeEnv = [string]$mgCtx.Environment
        if ($activeEnv -ne $expectedEntraEnv) {
            throw "Cloud boundary mismatch: active MgGraph environment '$activeEnv' does not match expected '$expectedEntraEnv'. Use Connect-MgGraph -Environment $expectedEntraEnv."
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($normalizedExpectedTenant)) {
        $activeTenant = if ($mgCtx.PSObject.Properties['TenantId']) { ([string]$mgCtx.TenantId).Trim() } else { '' }
        if ($activeTenant -ne $normalizedExpectedTenant) {
            throw "Tenant boundary mismatch: active MgGraph tenant '$activeTenant' does not match expected tenant '$normalizedExpectedTenant'."
        }
    }

    return $true
}

function Invoke-GraphRequest {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable], [System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [Parameter()][hashtable]$Body,
        [Parameter()][bool]$IsDryRun = $false,
        [Parameter()][bool]$UseMgGraph = $false
    )

    $mockPath = $env:AVD_OPS_MOCK_GRAPH_PATH
    if (-not [string]::IsNullOrWhiteSpace($mockPath)) {
        if (-not (Test-Path -LiteralPath $mockPath)) {
            throw "Mock Graph state file not found at '$mockPath'."
        }
        $mockState = Get-Content -LiteralPath $mockPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        if (-not $mockState.ContainsKey('requests')) {
            $mockState['requests'] = @()
        }
        $mockState['requests'] += [ordered]@{
            method = $Method
            uri    = $Uri
            body   = $Body
        }

        $response = $null
        if ($Uri -like '*/v1.0/subscribedSkus*') {
            $skus = if ($mockState.ContainsKey('subscribedSkus')) { $mockState['subscribedSkus'] } else { @() }
            $response = @{ value = $skus }
        }
        elseif ($Uri -like '*/v1.0/organization*') {
            $orgs = if ($mockState.ContainsKey('organization')) {
                $mockState['organization']
            }
            else {
                @(@{
                    id              = '00000000-0000-0000-0000-000000000000'
                    displayName     = 'Contoso Sandbox'
                    verifiedDomains = @(
                        @{ name = 'contoso.onmicrosoft.com'; isInitial = $true }
                    )
                })
            }
            $response = @{ value = $orgs }
        }
        elseif ($Uri -like '*/v1.0/sites/root*') {
            $siteRoot = if ($mockState.ContainsKey('siteRoot')) {
                $mockState['siteRoot']
            }
            else {
                $defaultSpSuffix = if ($Uri -like '*graph.microsoft.us*') { '.sharepoint.us' } else { '.sharepoint.com' }
                @{
                    id     = 'contoso,00000000-0000-0000-0000-000000000000,00000000-0000-0000-0000-000000000000'
                    webUrl = "https://contoso$defaultSpSuffix"
                }
            }
            $response = $siteRoot
        }
        elseif ($Uri -like '*/beta/admin/microsoft365Apps/installationOptions*') {
            $opts = if ($mockState.ContainsKey('installationOptions')) {
                $mockState['installationOptions']
            }
            else {
                @{ updateChannel = 'monthlyEnterprise'; appsForWindows = @{ isMicrosoft365AppsEnabled = $true } }
            }
            $response = $opts
        }
        elseif ($Uri -like '*/v1.0/admin/sharepoint/settings*') {
            $spSettings = if ($mockState.ContainsKey('sharepointSettings')) {
                $mockState['sharepointSettings']
            }
            else {
                @{
                    sharingCapability                    = 'externalUserAndGuestSharing'
                    isUnmanagedSyncAppForTenantRestricted = $false
                    isResharingByExternalUsersEnabled    = $true
                    isFileActivityNotificationEnabled    = $true
                }
            }
            if ($Method -eq 'PATCH' -and $null -ne $Body) {
                foreach ($k in $Body.Keys) {
                    $spSettings[$k] = $Body[$k]
                }
                $mockState['sharepointSettings'] = $spSettings
            }
            $response = $spSettings
        }
        elseif ($Uri -like '*/beta/deviceManagement/assignmentFilters*') {
            $filters = if ($mockState.ContainsKey('assignmentFilters')) { @($mockState['assignmentFilters']) } else { @() }
            $response = @{ value = $filters }
        }
        elseif ($Uri -like '*/beta/deviceManagement/configurationPolicies/*/assign') {
            $response = @{ status = 'assigned' }
        }
        elseif ($Uri -like '*/beta/deviceManagement/configurationPolicies*') {
            if (-not $mockState.ContainsKey('configurationPolicies')) {
                $mockState['configurationPolicies'] = @()
            }
            if ($Method -eq 'GET') {
                $response = @{ value = @($mockState['configurationPolicies']) }
            }
            elseif ($Method -eq 'POST') {
                $idx = @($mockState['configurationPolicies']).Count + 1
                $newId = ('00000000-0000-0000-0000-{0:d12}' -f $idx)
                $createdPolicy = [ordered]@{
                    id           = $newId
                    name         = $Body['name']
                    description  = $Body['description']
                    platforms    = $Body['platforms']
                    technologies = $Body['technologies']
                    settings     = $Body['settings']
                }
                $mockState['configurationPolicies'] = @($mockState['configurationPolicies']) + @($createdPolicy)
                $response = $createdPolicy
            }
            elseif ($Method -eq 'PATCH' -or $Method -eq 'PUT') {
                $policyId = ($Uri -split '/')[-1]
                $updatedList = @()
                $matchedPolicy = $null
                foreach ($pol in @($mockState['configurationPolicies'])) {
                    if ($pol['id'] -eq $policyId) {
                        $pol['name'] = $Body['name']
                        $pol['description'] = $Body['description']
                        if ($Body.ContainsKey('settings')) {
                            $pol['settings'] = $Body['settings']
                        }
                        $matchedPolicy = $pol
                    }
                    $updatedList += $pol
                }
                $mockState['configurationPolicies'] = $updatedList
                $response = if ($null -ne $matchedPolicy) { $matchedPolicy } else { @{ id = $policyId } }
            }
        }
        elseif ($Uri -like '*/v1.0/deviceManagement/deviceConfigurations/*/assign') {
            $response = @{ status = 'assigned' }
        }
        elseif ($Uri -like '*/v1.0/deviceManagement/deviceConfigurations*') {
            if (-not $mockState.ContainsKey('deviceConfigurations')) {
                $mockState['deviceConfigurations'] = @()
            }
            if ($Method -eq 'GET') {
                $response = @{ value = @($mockState['deviceConfigurations']) }
            }
            elseif ($Method -eq 'POST') {
                $idx = @($mockState['deviceConfigurations']).Count + 1
                $newId = ('10000000-0000-0000-0000-{0:d12}' -f $idx)
                $createdCfg = [ordered]@{
                    '@odata.type' = $Body['@odata.type']
                    id            = $newId
                    displayName   = $Body['displayName']
                    description   = $Body['description']
                    omaSettings   = $Body['omaSettings']
                }
                $mockState['deviceConfigurations'] = @($mockState['deviceConfigurations']) + @($createdCfg)
                $response = $createdCfg
            }
            elseif ($Method -eq 'PATCH' -or $Method -eq 'PUT') {
                $cfgId = ($Uri -split '/')[-1]
                $updatedList = @()
                $matchedCfg = $null
                foreach ($cfg in @($mockState['deviceConfigurations'])) {
                    if ($cfg['id'] -eq $cfgId) {
                        $cfg['displayName'] = $Body['displayName']
                        $cfg['description'] = $Body['description']
                        $cfg['omaSettings'] = $Body['omaSettings']
                        $matchedCfg = $cfg
                    }
                    $updatedList += $cfg
                }
                $mockState['deviceConfigurations'] = $updatedList
                $response = if ($null -ne $matchedCfg) { $matchedCfg } else { @{ id = $cfgId } }
            }
        }

        $mockState | ConvertTo-Json -Depth 25 | Set-Content -LiteralPath $mockPath -Encoding utf8
        return $response
    }

    if ($IsDryRun) {
        if ($Uri -like '*/v1.0/subscribedSkus*') {
            return @{
                value = @(
                    @{
                        skuPartNumber    = 'SPE_E5'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(
                            @{ servicePlanName = 'SHAREPOINTENTERPRISE'; provisioningStatus = 'Success' },
                            @{ servicePlanName = 'TEAMS1'; provisioningStatus = 'Success' },
                            @{ servicePlanName = 'OFFICESUBSCRIPTION'; provisioningStatus = 'Success' }
                        )
                    }
                )
            }
        }
        if ($Uri -like '*/v1.0/organization*') {
            $domainSuffix = if ($Uri -like '*graph.microsoft.us*') { '.onmicrosoft.us' } else { '.onmicrosoft.com' }
            return @{
                value = @(
                    @{
                        id              = '00000000-0000-0000-0000-000000000000'
                        displayName     = 'Contoso Lab Tenant'
                        verifiedDomains = @(
                            @{ name = "contoso$domainSuffix"; isInitial = $true }
                        )
                    }
                )
            }
        }
        if ($Uri -like '*/v1.0/sites/root*') {
            $spSuffix = if ($Uri -like '*graph.microsoft.us*') { '.sharepoint.us' } else { '.sharepoint.com' }
            return @{
                id     = 'contoso,00000000-0000-0000-0000-000000000000,00000000-0000-0000-0000-000000000000'
                webUrl = "https://contoso$spSuffix"
            }
        }
        if ($Uri -like '*/beta/admin/microsoft365Apps/installationOptions*') {
            return @{
                updateChannel  = 'monthlyEnterprise'
                appsForWindows = @{ isMicrosoft365AppsEnabled = $true }
            }
        }
        if ($Uri -like '*/v1.0/admin/sharepoint/settings*') {
            if ($Method -eq 'PATCH' -and $null -ne $Body) {
                return $Body
            }
            return @{
                sharingCapability                    = 'externalUserAndGuestSharing'
                isUnmanagedSyncAppForTenantRestricted = $false
                isResharingByExternalUsersEnabled    = $true
                isFileActivityNotificationEnabled    = $true
            }
        }
        if ($Uri -like '*/beta/deviceManagement/assignmentFilters*') {
            return @{
                value = @(
                    @{ id = '00000000-0000-0000-0000-00000000f001'; displayName = '[avd-ops] AVD Multi-Session Hosts'; rule = '(device.operatingSystemSKU -eq "ServerRdsh")' },
                    @{ id = '00000000-0000-0000-0000-00000000f002'; displayName = '[avd-ops] AVD Personal Hosts'; rule = '(device.operatingSystemSKU -in ["Enterprise", "EnterpriseN"]) and (device.deviceName -startsWith "avd-")' },
                    @{ id = '00000000-0000-0000-0000-00000000f003'; displayName = '[avd-ops] Windows 365 Cloud PCs'; rule = '(device.model -startsWith "Cloud PC")' },
                    @{ id = '00000000-0000-0000-0000-00000000f004'; displayName = '[avd-ops] Physical Desktops'; rule = '(device.operatingSystemSKU -ne "ServerRdsh") and (device.model -notContains "Cloud PC") and (device.deviceName -notContains "avd-")' }
                )
            }
        }
        if ($Uri -like '*/beta/deviceManagement/configurationPolicies/*/assign' -or $Uri -like '*/v1.0/deviceManagement/deviceConfigurations/*/assign') {
            return @{ status = 'assigned' }
        }
        if ($Uri -like '*/beta/deviceManagement/configurationPolicies*') {
            if ($Method -eq 'GET') {
                return @{ value = @() }
            }
            if ($Method -eq 'POST') {
                $sha = [System.Security.Cryptography.SHA256]::Create()
                try {
                    $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes([string]$Body['name']))
                }
                finally {
                    $sha.Dispose()
                }
                $suffix = ([System.BitConverter]::ToString($hashBytes[0..5])).Replace('-', '').ToLowerInvariant()
                return @{
                    id          = "00000000-0000-0000-0000-$suffix"
                    name        = $Body['name']
                    description = $Body['description']
                }
            }
            return @{
                id   = ($Uri -split '/')[-1]
                name = $Body['name']
            }
        }
        if ($Uri -like '*/v1.0/deviceManagement/deviceConfigurations*') {
            if ($Method -eq 'GET') {
                return @{ value = @() }
            }
            if ($Method -eq 'POST') {
                $sha = [System.Security.Cryptography.SHA256]::Create()
                try {
                    $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes([string]$Body['displayName']))
                }
                finally {
                    $sha.Dispose()
                }
                $suffix = ([System.BitConverter]::ToString($hashBytes[0..5])).Replace('-', '').ToLowerInvariant()
                return @{
                    id          = "10000000-0000-0000-0000-$suffix"
                    displayName = $Body['displayName']
                    description = $Body['description']
                }
            }
            return @{
                id          = ($Uri -split '/')[-1]
                displayName = $Body['displayName']
            }
        }
        return @{}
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
            $mgParams['Body'] = ($Body | ConvertTo-Json -Depth 25 -Compress)
        }
        try {
            $resp = Invoke-MgGraphRequest @mgParams
        }
        catch {
            throw "Invoke-MgGraphRequest $Method $Uri failed: $($_.Exception.Message)"
        }
        if ($null -eq $resp) {
            return @{}
        }
        if ($resp -is [System.Collections.IDictionary]) {
            return $resp
        }
        $jsonResp = $resp | ConvertTo-Json -Depth 25 -Compress
        if ([string]::IsNullOrWhiteSpace($jsonResp) -or $jsonResp -eq 'null') {
            return @{}
        }
        return ($jsonResp | ConvertFrom-Json -AsHashtable)
    }

    $graphResource = ([uri]$Uri).GetLeftPart([System.UriPartial]::Authority)
    $token = (& az account get-access-token --resource $graphResource --query accessToken -o tsv 2>&1)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($token | Out-String))) {
        throw "az account get-access-token --resource $graphResource failed (sign in via Connect-AvdLandingZone.ps1 or Connect-MgGraph for delegated scopes): $($token -join "`n")"
    }
    $iwrParams = @{
        Method          = $Method
        Uri             = $Uri
        Headers         = @{
            Authorization  = "Bearer $($token.Trim())"
            'Content-Type' = 'application/json'
        }
        UseBasicParsing = $true
        ErrorAction     = 'Stop'
    }
    if ($null -ne $Body) {
        $iwrParams['Body'] = ($Body | ConvertTo-Json -Depth 25 -Compress)
    }
    $resp = Invoke-WebRequest @iwrParams
    if ([string]::IsNullOrWhiteSpace($resp.Content)) {
        return @{}
    }
    return ($resp.Content | ConvertFrom-Json -AsHashtable)
}

function Test-M365SubscribedSku {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GraphEndpoint,
        [Parameter(Mandatory)][bool]$IsDryRun,
        [Parameter()][bool]$UseMgGraph = $false
    )

    $skuResponse = Invoke-GraphRequest -Method 'GET' -Uri "$GraphEndpoint/v1.0/subscribedSkus" -IsDryRun $IsDryRun -UseMgGraph $UseMgGraph
    $enabledPlans = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($sku in @($skuResponse['value'])) {
        if ($null -eq $sku) {
            continue
        }
        $capStatus = [string]$sku['capabilityStatus']
        if ($capStatus -and $capStatus -notin @('Enabled', 'Warning')) {
            continue
        }
        foreach ($plan in @($sku['servicePlans'])) {
            if ($null -ne $plan -and [string]$plan['provisioningStatus'] -ne 'Disabled') {
                $planName = [string]$plan['servicePlanName']
                if (-not [string]::IsNullOrWhiteSpace($planName)) {
                    [void]$enabledPlans.Add($planName)
                }
            }
        }
    }

    $sharePointPlans = @(
        'SHAREPOINTENTERPRISE',
        'SHAREPOINTENTERPRISE_GOV',
        'SHAREPOINTSTANDARD',
        'SHAREPOINTSTANDARD_GOV',
        'SHAREPOINTWAC',
        'SHAREPOINTWAC_GOV',
        'SHAREPOINTDESKLESS',
        'SHAREPOINTDESKLESS_GOV',
        'ONEDRIVESTANDARD',
        'ONEDRIVEENTERPRISE'
    )
    $teamsPlans = @(
        'TEAMS1',
        'TEAMS_GOV',
        'TEAMS_AR_GCCHIGH',
        'TEAMS_AR_DOD',
        'MCOEV'
    )
    $m365AppsPlans = @(
        'OFFICESUBSCRIPTION',
        'OFFICE_BUSINESS',
        'OFFICE_PROPLUS_DEVICE'
    )

    $missingCapabilities = @()
    if (-not ($sharePointPlans | Where-Object { $enabledPlans.Contains($_) })) {
        $missingCapabilities += 'OneDrive/SharePoint (SHAREPOINTENTERPRISE, SHAREPOINTSTANDARD, SHAREPOINTWAC, or GOV/OneDrive equivalent)'
    }
    if (-not ($teamsPlans | Where-Object { $enabledPlans.Contains($_) })) {
        $missingCapabilities += 'Microsoft Teams (TEAMS1, TEAMS_GOV, TEAMS_AR_GCCHIGH, TEAMS_AR_DOD, or MCOEV)'
    }
    if (-not ($m365AppsPlans | Where-Object { $enabledPlans.Contains($_) })) {
        $missingCapabilities += 'Microsoft 365 Apps (OFFICESUBSCRIPTION, OFFICE_BUSINESS, or OFFICE_PROPLUS_DEVICE)'
    }

    if ($missingCapabilities.Count -gt 0) {
        throw "Preflight SKU check failed. Missing required M365 service plans in subscribedSkus (never auto-purchasing licenses): $($missingCapabilities -join '; ')."
    }
}

function Get-TenantOrganizationContext {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable], [System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$GraphEndpoint,
        [Parameter(Mandatory)][string]$SharePointSuffix,
        [Parameter(Mandatory)][bool]$IsDryRun,
        [Parameter()][bool]$UseMgGraph = $false
    )

    $orgResponse = Invoke-GraphRequest -Method 'GET' -Uri "$GraphEndpoint/v1.0/organization?`$select=id,displayName,verifiedDomains" -IsDryRun $IsDryRun -UseMgGraph $UseMgGraph
    $orgs = @($orgResponse['value'])
    if ($orgs.Count -eq 0 -or [string]::IsNullOrWhiteSpace([string]$orgs[0]['id'])) {
        throw 'Unable to resolve dynamic tenant ID from Microsoft Graph organization endpoint.'
    }
    $tenantId = [string]$orgs[0]['id']

    $siteResponse = Invoke-GraphRequest -Method 'GET' -Uri "$GraphEndpoint/v1.0/sites/root?`$select=id,webUrl" -IsDryRun $IsDryRun -UseMgGraph $UseMgGraph
    $webUrl = if ($null -ne $siteResponse -and $siteResponse.ContainsKey('webUrl') -and -not [string]::IsNullOrWhiteSpace([string]$siteResponse['webUrl'])) {
        [string]$siteResponse['webUrl']
    }
    else {
        "https://contoso$SharePointSuffix"
    }

    if (-not $webUrl.EndsWith($SharePointSuffix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "SharePoint/OneDrive tenant root discovery mismatch: site webUrl '$webUrl' does not match expected cloud suffix '$SharePointSuffix'."
    }

    return [ordered]@{
        tenantId         = $tenantId
        sharePointWebUrl = $webUrl
        sharePointSuffix = $SharePointSuffix
    }
}

function Get-ChoiceSettingInstance {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$SettingDefinitionId,
        [Parameter(Mandatory)][string]$Value,
        [Parameter()][array]$Children = @()
    )

    return [ordered]@{
        '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
        settingInstance = [ordered]@{
            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
            settingDefinitionId = $SettingDefinitionId
            choiceSettingValue  = [ordered]@{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'
                value         = $Value
                children      = @($Children)
            }
        }
    }
}

function Get-SimpleStringSettingInstance {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$SettingDefinitionId,
        [Parameter(Mandatory)][string]$Value
    )

    return [ordered]@{
        '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
        settingInstance = [ordered]@{
            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
            settingDefinitionId = $SettingDefinitionId
            simpleSettingValue  = [ordered]@{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                value         = $Value
            }
        }
    }
}

function Get-OneDriveSettingsCatalogBody {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][hashtable]$OneDriveBaseline,
        [Parameter(Mandatory)][string]$TenantId
    )

    $silentVal = if ([bool]$OneDriveBaseline['silentAccountConfig']) {
        'device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_silentaccountconfig_1'
    }
    else {
        'device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_silentaccountconfig_0'
    }

    $kfmFolders = @($OneDriveBaseline['knownFolderMove'] | ForEach-Object { [string]$_ })
    $kfmPrefix = 'device_vendor_msft_policy_config_onedrivengscv2.updates~policy~onedrivengsc_kfmoptinnowizard'
    if ($kfmFolders.Count -gt 0) {
        $desktopBit = if ($kfmFolders -contains 'Desktop') { '1' } else { '0' }
        $documentsBit = if ($kfmFolders -contains 'Documents') { '1' } else { '0' }
        $picturesBit = if ($kfmFolders -contains 'Pictures') { '1' } else { '0' }
        $kfmChildren = @(
            (Get-SimpleStringSettingInstance -SettingDefinitionId "${kfmPrefix}_kfmoptinnowizard_textbox" -Value $TenantId)['settingInstance'],
            (Get-ChoiceSettingInstance -SettingDefinitionId "${kfmPrefix}_kfmoptinnowizard_dropdown" -Value "${kfmPrefix}_kfmoptinnowizard_dropdown_0")['settingInstance'],
            (Get-ChoiceSettingInstance -SettingDefinitionId "${kfmPrefix}_kfmoptinnowizard_desktop_checkbox" -Value "${kfmPrefix}_kfmoptinnowizard_desktop_checkbox_$desktopBit")['settingInstance'],
            (Get-ChoiceSettingInstance -SettingDefinitionId "${kfmPrefix}_kfmoptinnowizard_documents_checkbox" -Value "${kfmPrefix}_kfmoptinnowizard_documents_checkbox_$documentsBit")['settingInstance'],
            (Get-ChoiceSettingInstance -SettingDefinitionId "${kfmPrefix}_kfmoptinnowizard_pictures_checkbox" -Value "${kfmPrefix}_kfmoptinnowizard_pictures_checkbox_$picturesBit")['settingInstance']
        )
        $kfmSetting = Get-ChoiceSettingInstance -SettingDefinitionId $kfmPrefix -Value "${kfmPrefix}_1" -Children $kfmChildren
    }
    else {
        $kfmSetting = Get-ChoiceSettingInstance -SettingDefinitionId $kfmPrefix -Value "${kfmPrefix}_0"
    }

    $fodVal = if ([bool]$OneDriveBaseline['filesOnDemand']) {
        'device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_filesondemandenabled_1'
    }
    else {
        'device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_filesondemandenabled_0'
    }

    return [ordered]@{
        name         = $Name
        description  = $Description
        platforms    = 'windows10'
        technologies = 'mdm'
        settings     = @(
            (Get-ChoiceSettingInstance -SettingDefinitionId 'device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_silentaccountconfig' -Value $silentVal),
            $kfmSetting,
            (Get-ChoiceSettingInstance -SettingDefinitionId 'device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_filesondemandenabled' -Value $fodVal)
        )
    }
}

function Get-M365AppsSettingsCatalogBody {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][hashtable]$M365AppsBaseline
    )

    $scaPrefix = 'device_vendor_msft_policy_config_office16v2~policy~l_microsoftofficemachine~l_licensingsettings_l_sharedcomputerlicensing'
    $scaVal = if ([bool]$M365AppsBaseline['sharedComputerLicensing']) { "${scaPrefix}_1" } else { "${scaPrefix}_0" }

    # Live Graph Settings Catalog ID literally starts with 'pdates~' for the non-deprecated Office Update Channel.
    $updatePrefix = 'pdates~policy~l_microsoftofficemachine~l_updates_l_updatebranch'
    $updateChannelMap = @{
        'MonthlyEnterprise' = "${updatePrefix}_l_updatebranchid_monthlyenterprise"
        'Current'           = "${updatePrefix}_l_updatebranchid_current"
        'SemiAnnual'        = "${updatePrefix}_l_updatebranchid_deferred"
        'SemiAnnualPreview' = "${updatePrefix}_l_updatebranchid_firstreleasedeferred"
    }
    $channelKey = [string]$M365AppsBaseline['updateChannel']
    if (-not $updateChannelMap.ContainsKey($channelKey)) {
        throw "Unsupported m365Apps.updateChannel '$channelKey'. Expected one of: $($updateChannelMap.Keys -join ', ')."
    }
    $updateChannelSetting = Get-ChoiceSettingInstance -SettingDefinitionId $updatePrefix -Value "${updatePrefix}_1" -Children @(
        (Get-ChoiceSettingInstance -SettingDefinitionId "${updatePrefix}_l_updatebranchid" -Value $updateChannelMap[$channelKey])['settingInstance']
    )

    $outlookBase = 'user_vendor_msft_policy_config_outlk16v2~policy~l_microsoftofficeoutlook~l_toolsaccounts~l_exchangesettings~l_cachedexchangemode'
    $syncMonths = [int]$M365AppsBaseline['outlookCachedExchangeSyncMonths']
    $cachedVal = if ($syncMonths -gt 0) { "${outlookBase}_l_configurecachedexchangemode_1" } else { "${outlookBase}_l_configurecachedexchangemode_0" }

    $cachedModeSetting = Get-ChoiceSettingInstance -SettingDefinitionId "${outlookBase}_l_cachedexchangemodefilecachedexchangemode" -Value "${outlookBase}_l_cachedexchangemodefilecachedexchangemode_1" -Children @(
        (Get-ChoiceSettingInstance -SettingDefinitionId "${outlookBase}_l_cachedexchangemodefilecachedexchangemode_l_selectcachedexchangemodefornewprofiles" -Value "${outlookBase}_l_cachedexchangemodefilecachedexchangemode_l_selectcachedexchangemodefornewprofiles_2")['settingInstance']
    )

    return [ordered]@{
        name         = $Name
        description  = $Description
        platforms    = 'windows10'
        technologies = 'mdm'
        settings     = @(
            (Get-ChoiceSettingInstance -SettingDefinitionId $scaPrefix -Value $scaVal),
            $updateChannelSetting,
            (Get-ChoiceSettingInstance -SettingDefinitionId "${outlookBase}_l_configurecachedexchangemode" -Value $cachedVal),
            $cachedModeSetting
        )
    }
}

function Resolve-M365AssignmentFilter {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)][string]$GraphEndpoint,
        [Parameter(Mandatory)][string]$Stamp,
        [Parameter(Mandatory)][string[]]$RequestedFilters,
        [Parameter(Mandatory)][bool]$IsDryRun,
        [Parameter()][bool]$UseMgGraph = $false
    )

    # Intune assignmentFilters rejects OData $filter=displayName; fetch all and match client-side.
    $resp = Invoke-GraphRequest -Method 'GET' -Uri "$GraphEndpoint/beta/deviceManagement/assignmentFilters" -IsDryRun $IsDryRun -UseMgGraph $UseMgGraph
    $items = @($resp['value'])

    $resolved = @{}
    $canonicalPatterns = [ordered]@{
        'avd-multisession' = @{ rule = 'ServerRdsh'; name = 'multi-session|multisession'; excludeRule = '-ne' }
        'avd-personal'     = @{ rule = 'avd-'; name = 'personal'; excludeRule = '-notContains' }
        'win365-cloudpc'   = @{ rule = 'Cloud PC'; name = 'cloud pc|win365|windows 365'; excludeRule = '-notContains' }
        'physical-desktop' = @{ rule = '-notContains'; name = 'physical desktop|physical'; excludeRule = '' }
    }

    foreach ($key in $canonicalPatterns.Keys) {
        $spec = $canonicalPatterns[$key]
        $matchesForKey = @()
        foreach ($item in $items) {
            if ($null -eq $item -or [string]::IsNullOrWhiteSpace([string]$item['id'])) {
                continue
            }
            $disp = [string]$item['displayName']
            $rule = [string]$item['rule']
            $exactKeyMatch = ($disp -ieq $key) -or ($disp -ieq "$Stamp $key")
            $nameMatch = $disp -imatch $spec.name
            $ruleMatch = (-not [string]::IsNullOrWhiteSpace($spec.rule)) -and ($rule -like "*$($spec.rule)*")
            if (-not [string]::IsNullOrWhiteSpace($spec.excludeRule) -and $rule -like "*$($spec.excludeRule)*") {
                $ruleMatch = $false
            }
            if ($exactKeyMatch -or $ruleMatch -or $nameMatch) {
                $matchesForKey += $item
            }
        }
        if ($matchesForKey.Count -gt 0) {
            $stamped = $matchesForKey | Where-Object { ([string]$_['displayName']).StartsWith($Stamp, [System.StringComparison]::Ordinal) } | Select-Object -First 1
            $chosen = if ($null -ne $stamped) { $stamped } else { $matchesForKey | Select-Object -First 1 }
            $resolved[$key] = [string]$chosen['id']
        }
    }

    $missing = @()
    foreach ($req in $RequestedFilters) {
        if (-not $resolved.ContainsKey($req) -or [string]::IsNullOrWhiteSpace([string]$resolved[$req])) {
            $missing += $req
        }
    }
    if ($missing.Count -gt 0) {
        throw "Required Intune assignment filter(s) could not be resolved in tenant: $($missing -join ', '). Deploy filters via planes/intune first."
    }

    return $resolved
}

function Get-M365AssignmentPayload {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string[]]$GroupIds,
        [Parameter()][hashtable]$AssignmentFilterMap = @{},
        [Parameter()][string[]]$RequestedFilters = @(),
        [Parameter()][bool]$ApplyFilters = $false
    )

    $uniqueGroups = @($GroupIds | Select-Object -Unique)
    $assignments = @()
    foreach ($gid in $uniqueGroups) {
        $target = [ordered]@{
            '@odata.type' = '#microsoft.graph.groupAssignmentTarget'
            groupId       = $gid
        }
        if ($ApplyFilters -and $RequestedFilters.Count -gt 0) {
            if ($RequestedFilters.Count -eq 1) {
                $fkey = $RequestedFilters[0]
                if (-not $AssignmentFilterMap.ContainsKey($fkey)) {
                    throw "Assignment filter '$fkey' missing from AssignmentFilterMap."
                }
                $target['deviceAndAppManagementAssignmentFilterId'] = [string]$AssignmentFilterMap[$fkey]
                $target['deviceAndAppManagementAssignmentFilterType'] = 'include'
            }
            elseif ($AssignmentFilterMap.ContainsKey('physical-desktop') -and ($RequestedFilters -notcontains 'physical-desktop')) {
                # Intune /assign rejects duplicate groupId entries; exclude physical-desktop when targeting multiple VDI filters.
                $target['deviceAndAppManagementAssignmentFilterId'] = [string]$AssignmentFilterMap['physical-desktop']
                $target['deviceAndAppManagementAssignmentFilterType'] = 'exclude'
            }
            else {
                $primary = $RequestedFilters[0]
                if (-not $AssignmentFilterMap.ContainsKey($primary)) {
                    throw "Assignment filter '$primary' missing from AssignmentFilterMap."
                }
                $target['deviceAndAppManagementAssignmentFilterId'] = [string]$AssignmentFilterMap[$primary]
                $target['deviceAndAppManagementAssignmentFilterType'] = 'include'
            }
        }
        $assignments += [ordered]@{ target = $target }
    }

    return [ordered]@{ assignments = $assignments }
}

$isDryRun = $DryRun.IsPresent -or ($env:AVD_OPS_DRY_RUN -eq '1')

if (-not (Test-Path -LiteralPath $EntraManifestPath)) {
    throw "Entra handoff manifest not found at '$EntraManifestPath'."
}
if (-not (Test-Path -LiteralPath $BaselinePath)) {
    throw "M365 workplace baseline file not found at '$BaselinePath'."
}

$entraManifest = Get-Content -LiteralPath $EntraManifestPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
$baseline = Get-Content -LiteralPath $BaselinePath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable

$resolvedCloud = if ($PSBoundParameters.ContainsKey('Cloud')) {
    $Cloud
}
elseif ($entraManifest.ContainsKey('cloud') -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest['cloud'])) {
    [string]$entraManifest['cloud']
}
else {
    $Cloud
}

if ($resolvedCloud -notin @('commercial', 'usgov')) {
    throw "Invalid cloud profile '$resolvedCloud' in '$EntraManifestPath'. Expected 'commercial' or 'usgov'."
}

$cloudConfig = Resolve-AvdCloudEnvironment -Cloud $resolvedCloud
Test-AvdM365CloudBoundary -TargetCloud $resolvedCloud -CloudConfig $cloudConfig -EntraManifest $entraManifest -IsDryRun $isDryRun

$useMgGraph = $false
if (-not $isDryRun -and [string]::IsNullOrWhiteSpace($env:AVD_OPS_MOCK_GRAPH_PATH)) {
    $useMgGraph = Initialize-M365GraphSession -CloudConfig $cloudConfig -ExpectedTenantId $TenantId
}

$graphEndpoint = ([string]$cloudConfig['graphEndpoint']).TrimEnd('/')
$sharePointSuffix = [string]$cloudConfig['m365']['sharePointSuffix']
$teamsDefaultMode = [string]$cloudConfig['capabilities']['teamsVdiDefaultMode']

$teamsVdiMode = if ($resolvedCloud -eq 'usgov') {
    $teamsDefaultMode
}
elseif ($baseline.ContainsKey('teamsVdi') -and $baseline['teamsVdi'].ContainsKey('vdiMediaOptimization') -and -not [string]::IsNullOrWhiteSpace([string]$baseline['teamsVdi']['vdiMediaOptimization'])) {
    [string]$baseline['teamsVdi']['vdiMediaOptimization']
}
else {
    $teamsDefaultMode
}

$environment = [string]$entraManifest['environment']
if ($environment -notin @('dev', 'test', 'prod')) {
    throw "Invalid or missing 'environment' in '$EntraManifestPath': '$environment'."
}

$prefix = if ($entraManifest.ContainsKey('prefix') -and -not [string]::IsNullOrWhiteSpace([string]$entraManifest['prefix'])) {
    [string]$entraManifest['prefix']
}
else {
    'avd'
}

$groups = $entraManifest['groups']
if ($null -eq $groups -or [string]::IsNullOrWhiteSpace([string]$groups['avdUsersGroupId']) -or [string]::IsNullOrWhiteSpace([string]$groups['sessionHostsDynamicGroupId'])) {
    throw "Entra manifest '$EntraManifestPath' must include groups.avdUsersGroupId and groups.sessionHostsDynamicGroupId."
}

$avdUsersGroupId = [string]$groups['avdUsersGroupId']
$sessionHostsGroupId = [string]$groups['sessionHostsDynamicGroupId']
$stamp = "[avd-ops-$prefix-$environment]"

$applyAssignmentFilters = $UseAssignmentFilters.IsPresent -or $IncludeWin365.IsPresent -or (@($AssignmentFilterNames).Count -gt 0)
$requestedFilters = if (@($AssignmentFilterNames).Count -gt 0) {
    @($AssignmentFilterNames | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
}
elseif ($IncludeWin365.IsPresent) {
    @('avd-multisession', 'avd-personal', 'win365-cloudpc')
}
elseif ($UseAssignmentFilters.IsPresent) {
    @('avd-multisession')
}
else {
    @()
}

$teamsVdiPrerequisites = [ordered]@{
    mode             = $teamsVdiMode
    csTeamsVdiPolicy = if ($teamsVdiMode -eq 'WebRtc') {
        'Verify GCC High/DoD CsTeamsVdiPolicy parity before enabling SlimCore'
    }
    else {
        'Set-CsTeamsVdiPolicy -VDI2Optimization Enabled (default)'
    }
    hostRegistryKey  = 'HKLM\SOFTWARE\Microsoft\Teams\IsWVDEnvironment=1'
}

if ($PSCmdlet.ShouldProcess("Microsoft 365 tenant ($stamp, cloud=$resolvedCloud)", 'Verify SKUs and deploy OneDrive KFM, Teams VDI, and M365 Apps baselines')) {
    Test-M365SubscribedSku -GraphEndpoint $graphEndpoint -IsDryRun $isDryRun -UseMgGraph $useMgGraph
    $orgContext = Get-TenantOrganizationContext -GraphEndpoint $graphEndpoint -SharePointSuffix $sharePointSuffix -IsDryRun $isDryRun -UseMgGraph $useMgGraph
    $resolvedTenantId = [string]$orgContext['tenantId']
    $sharePointWebUrl = [string]$orgContext['sharePointWebUrl']

    if (-not [string]::IsNullOrWhiteSpace($TenantId) -and $resolvedTenantId -ne $TenantId.Trim()) {
        throw "Tenant boundary mismatch: organization endpoint returned '$resolvedTenantId', expected '$($TenantId.Trim())'."
    }

    try {
        [void](Invoke-GraphRequest -Method 'GET' -Uri "$graphEndpoint/beta/admin/microsoft365Apps/installationOptions" -IsDryRun $isDryRun -UseMgGraph $useMgGraph)
    }
    catch {
        Write-Warning "Optional M365 Apps installationOptions check skipped: $($_.Exception.Message)"
    }

    $assignmentFilterMap = @{}
    if ($applyAssignmentFilters) {
        $assignmentFilterMap = Resolve-M365AssignmentFilter `
            -GraphEndpoint $graphEndpoint `
            -Stamp $stamp `
            -RequestedFilters $requestedFilters `
            -IsDryRun $isDryRun `
            -UseMgGraph $useMgGraph
    }

    $existingPoliciesResponse = Invoke-GraphRequest -Method 'GET' -Uri "$graphEndpoint/beta/deviceManagement/configurationPolicies" -IsDryRun $isDryRun -UseMgGraph $useMgGraph
    $existingPolicies = @($existingPoliciesResponse['value'])

    $oneDriveName = "$stamp M365 OneDrive VDI & KFM Baseline"
    $oneDriveDesc = "Managed by avd-m365 ($stamp). Configures OneDrive Silent Account Configuration, silent Known Folder Move (KFM) against $sharePointSuffix, and Files On-Demand."
    $m365AppsName = "$stamp M365 Apps Shared Computer Activation & Outlook VDI"
    $m365AppsDesc = "Managed by avd-m365 ($stamp). Configures M365 Apps Shared Computer Licensing, update channel, and Outlook Cached Exchange Mode."

    $settingsCatalogSpecs = @(
        [ordered]@{
            pillar      = 'oneDrive'
            displayName = $oneDriveName
            body        = (Get-OneDriveSettingsCatalogBody -Name $oneDriveName -Description $oneDriveDesc -OneDriveBaseline $baseline['oneDrive'] -TenantId $resolvedTenantId)
            targets     = @($sessionHostsGroupId, $avdUsersGroupId)
        },
        [ordered]@{
            pillar      = 'm365Apps'
            displayName = $m365AppsName
            body        = (Get-M365AppsSettingsCatalogBody -Name $m365AppsName -Description $m365AppsDesc -M365AppsBaseline $baseline['m365Apps'])
            targets     = @($sessionHostsGroupId, $avdUsersGroupId)
        }
    )

    $runResources = @()
    foreach ($spec in $settingsCatalogSpecs) {
        $matched = $null
        foreach ($item in $existingPolicies) {
            if ($null -ne $item -and [string]$item['name'] -eq $spec.displayName) {
                $matched = $item
                break
            }
        }

        if ($null -ne $matched) {
            $policyId = [string]$matched['id']
            $uri = "$graphEndpoint/beta/deviceManagement/configurationPolicies/$policyId"
            $patchBody = [ordered]@{
                name        = $spec.body['name']
                description = $spec.body['description']
            }
            [void](Invoke-GraphRequest -Method 'PATCH' -Uri $uri -Body $patchBody -IsDryRun $isDryRun -UseMgGraph $useMgGraph)
            $wasCreated = $false
            $operation = 'updated'
        }
        else {
            $createUri = "$graphEndpoint/beta/deviceManagement/configurationPolicies"
            $createdPolicy = Invoke-GraphRequest -Method 'POST' -Uri $createUri -Body $spec.body -IsDryRun $isDryRun -UseMgGraph $useMgGraph
            $policyId = [string]$createdPolicy['id']
            $uri = "$graphEndpoint/beta/deviceManagement/configurationPolicies/$policyId"
            $wasCreated = $true
            $operation = 'created'
        }

        $uniqueGroups = @($spec.targets | Select-Object -Unique)
        $assignBody = Get-M365AssignmentPayload `
            -GroupIds $uniqueGroups `
            -AssignmentFilterMap $assignmentFilterMap `
            -RequestedFilters $requestedFilters `
            -ApplyFilters $applyAssignmentFilters
        $assignUri = "$graphEndpoint/beta/deviceManagement/configurationPolicies/$policyId/assign"
        [void](Invoke-GraphRequest -Method 'POST' -Uri $assignUri -Body $assignBody -IsDryRun $isDryRun -UseMgGraph $useMgGraph)

        $runResources += [ordered]@{
            id           = $policyId
            displayName  = $spec.displayName
            resourceType = 'deviceManagementConfigurationPolicy'
            pillar       = $spec.pillar
            uri          = $uri
            assignedTo   = $uniqueGroups
            created      = $wasCreated
            operation    = $operation
        }
    }

    # Teams VDI Option A: deploy verified SlimCore MSIX non-admin allowlist OMA-URI in Commercial;
    # attest WebRTC prerequisites only in US Gov (no fabricated Settings Catalog policy).
    if ($teamsVdiMode -in @('SlimCore', 'SlimCoreAndWebRtc')) {
        $existingConfigsResp = Invoke-GraphRequest -Method 'GET' -Uri "$graphEndpoint/v1.0/deviceManagement/deviceConfigurations" -IsDryRun $isDryRun -UseMgGraph $useMgGraph
        $existingConfigs = @($existingConfigsResp['value'])
        $teamsDisplayName = "$stamp M365 Teams VDI SlimCore MSIX Allowlist"
        $teamsBody = [ordered]@{
            '@odata.type' = '#microsoft.graph.windows10CustomConfiguration'
            displayName   = $teamsDisplayName
            description   = "Managed by avd-m365 ($stamp). Allows non-admin SlimCore VDI MSIX installation ($teamsVdiMode); pairs with CsTeamsVdiPolicy (VDI2Optimization=Enabled) and host IsWVDEnvironment=1."
            omaSettings   = @(
                [ordered]@{
                    '@odata.type' = '#microsoft.graph.omaSettingString'
                    displayName   = 'Teams SlimCore VDI Non-Admin MSIX Allowlist'
                    description   = 'Allow Microsoft.Teams.SlimCoreVdi MSIX host and framework packages for non-admin installs (Learn: microsoftteams/vdi-2).'
                    omaUri        = './Device/Vendor/MSFT/Policy/Config/ApplicationManagement/AllowedNonAdminPackageFamilyNameRules'
                    value         = '<enabled/><data id="AllowedNonAdminPackageFamilyNameRulesList" value="Microsoft.Teams.SlimCoreVdi*.*_8wekyb3d8bbwe&#xF000;MicrosoftTeamsSlimCoreVdiAllowRule"/>'
                }
            )
        }

        $matchedCfg = $null
        foreach ($cfg in $existingConfigs) {
            if ($null -ne $cfg -and [string]$cfg['displayName'] -eq $teamsDisplayName) {
                $matchedCfg = $cfg
                break
            }
        }

        if ($null -ne $matchedCfg) {
            $cfgId = [string]$matchedCfg['id']
            $cfgUri = "$graphEndpoint/v1.0/deviceManagement/deviceConfigurations/$cfgId"
            [void](Invoke-GraphRequest -Method 'PATCH' -Uri $cfgUri -Body $teamsBody -IsDryRun $isDryRun -UseMgGraph $useMgGraph)
            $cfgCreated = $false
            $cfgOp = 'updated'
        }
        else {
            $createCfgUri = "$graphEndpoint/v1.0/deviceManagement/deviceConfigurations"
            $createdCfg = Invoke-GraphRequest -Method 'POST' -Uri $createCfgUri -Body $teamsBody -IsDryRun $isDryRun -UseMgGraph $useMgGraph
            $cfgId = [string]$createdCfg['id']
            $cfgUri = "$graphEndpoint/v1.0/deviceManagement/deviceConfigurations/$cfgId"
            $cfgCreated = $true
            $cfgOp = 'created'
        }

        $teamsTargets = @($avdUsersGroupId, $sessionHostsGroupId) | Select-Object -Unique
        $teamsAssignBody = Get-M365AssignmentPayload `
            -GroupIds @($teamsTargets) `
            -AssignmentFilterMap $assignmentFilterMap `
            -RequestedFilters $requestedFilters `
            -ApplyFilters $applyAssignmentFilters
        [void](Invoke-GraphRequest -Method 'POST' -Uri "$cfgUri/assign" -Body $teamsAssignBody -IsDryRun $isDryRun -UseMgGraph $useMgGraph)

        $runResources += [ordered]@{
            id           = $cfgId
            displayName  = $teamsDisplayName
            resourceType = 'deviceConfiguration'
            pillar       = 'teamsVdi'
            uri          = $cfgUri
            assignedTo   = @($teamsTargets)
            created      = $cfgCreated
            operation    = $cfgOp
        }
    }
    else {
        $runResources += [ordered]@{
            id           = 'teams-vdi-webrtc-prerequisites'
            displayName  = "$stamp M365 Teams VDI WebRTC Prerequisites"
            resourceType = 'teamsVdiPrerequisites'
            pillar       = 'teamsVdi'
            uri          = $null
            assignedTo   = @()
            created      = $false
            operation    = 'attested'
        }
    }

    if ($baseline.ContainsKey('sharePoint') -and $null -ne $baseline['sharePoint']) {
        $spUri = "$graphEndpoint/v1.0/admin/sharepoint/settings"
        [void](Invoke-GraphRequest -Method 'GET' -Uri $spUri -IsDryRun $isDryRun -UseMgGraph $useMgGraph)

        $spBaseline = $baseline['sharePoint']
        $spBody = [ordered]@{
            sharingCapability                    = [string]$spBaseline['sharingCapability']
            isUnmanagedSyncAppForTenantRestricted = [bool]$spBaseline['isUnmanagedSyncAppForTenantRestricted']
            isResharingByExternalUsersEnabled    = [bool]$spBaseline['isResharingByExternalUsersEnabled']
            isFileActivityNotificationEnabled    = [bool]$spBaseline['isFileActivityNotificationEnabled']
            idleSessionSignOut                   = [ordered]@{
                isEnabled             = [bool]$spBaseline['idleSessionSignOut']['isEnabled']
                warnAfterInSeconds    = [int]$spBaseline['idleSessionSignOut']['warnAfterInSeconds']
                signOutAfterInSeconds = [int]$spBaseline['idleSessionSignOut']['signOutAfterInSeconds']
            }
            excludedFileExtensionsForSyncApp     = @($spBaseline['excludedFileExtensionsForSyncApp'])
        }
        [void](Invoke-GraphRequest -Method 'PATCH' -Uri $spUri -Body $spBody -IsDryRun $isDryRun -UseMgGraph $useMgGraph)

        $runResources += [ordered]@{
            id           = 'sharepoint-tenant-settings'
            displayName  = "$stamp M365 SharePoint Tenant Settings Baseline"
            resourceType = 'sharepointTenantSettings'
            pillar       = 'sharePoint'
            uri          = $spUri
            assignedTo   = @()
            created      = $false
            operation    = 'updated'
        }
    }

    $runManifest = [ordered]@{
        schema                = 'avd-ops-m365-run-manifest/v1'
        environment           = $environment
        cloud                 = $resolvedCloud
        prefix                = $prefix
        stamp                 = $stamp
        tenantId              = $resolvedTenantId
        sharePointSuffix      = $sharePointSuffix
        sharePointWebUrl      = $sharePointWebUrl
        teamsVdiMode          = $teamsVdiMode
        teamsVdiPrerequisites = $teamsVdiPrerequisites
        assignmentFilters     = $assignmentFilterMap
        resources             = $runResources
    }
    $runManifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $RunManifestPath -Encoding utf8

    $m365Manifest = [ordered]@{
        schema                          = 'avd-ops-m365-manifest/v1'
        environment                     = $environment
        cloud                           = $resolvedCloud
        sharePointSuffix                = $sharePointSuffix
        teamsVdiMode                    = $teamsVdiMode
        oneDriveKfmEnabled              = [bool]($baseline['oneDrive']['silentAccountConfig'] -and (@($baseline['oneDrive']['knownFolderMove']).Count -gt 0))
        teamsVdiOptimizationEnabled     = [bool]($teamsVdiMode -in @('SlimCore', 'SlimCoreAndWebRtc', 'WebRtc'))
        sharedComputerActivationEnabled = [bool]$baseline['m365Apps']['sharedComputerLicensing']
        sharePointBaselineApplied       = [bool]($baseline.ContainsKey('sharePoint') -and $null -ne $baseline['sharePoint'])
    }
    $m365Manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $OutputPath -Encoding utf8

    $pythonExe = Get-PythonCommand
    $validateScript = Join-Path $PSScriptRoot 'validate.py'
    $global:LASTEXITCODE = 0
    & $pythonExe $validateScript --manifest $OutputPath --baseline $BaselinePath
    if ($LASTEXITCODE -ne 0) {
        throw "Contract validation failed for emitted manifest '$OutputPath'."
    }
}
