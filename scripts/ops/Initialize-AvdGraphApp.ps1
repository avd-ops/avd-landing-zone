#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
  Manages the lifecycle of the hardened delegated Microsoft Graph operator apps
  (avd-opsbot for read-write and avd-opsbot-ro for read-only) per decision 0016 v2.

.DESCRIPTION
  Provisions, audits, or safely removes single-tenant, public-client, delegated
  Microsoft Graph operator app registrations defined by scripts/ops/graph-delegated-scopes.json:

  - Mode Initialize: creates or reuses avd-opsbot (RW) and avd-opsbot-ro (RO) with
    no secrets, no certificates, no federated identity credentials, exact loopback + WAM
    broker redirect URIs, a GA v1.0 appManagementPolicy attached to BOTH application
    and service principal before consent, appRoleAssignmentRequired enabled, tenant-wide
    delegated consent (AllPrincipals), and caller/group assignment. Checkpoints every
    created ID atomically into graph-apps.json.
  - Mode Test: read-only audit verifying clean credentials/FICs/owners/redirects,
    policy attachment and retroactive enforcement on both app and SP, assignment
    requirement, scope coverage, strict RO allowlist compliance, and orphaned policies.
  - Mode Remove: tenant-pinned, ID-verified safe reverse teardown (grants -> role
    assignments -> service principal -> application -> policy if unused). Permanent
    deleted-item purge requires -DiscardLastCopy.

  Runs bootstrap/audit/remove sessions under -ContextScope Process using Microsoft's
  shared command-line app (14d82eec-204b-4c2f-b7e8-296a70dab67e). Consent granted to
  that shared app persists in the tenant until explicitly revoked in Entra ID.

  Requires PowerShell 7.2+ and Microsoft.Graph.Authentication >= 2.36.1.
  Covers commercial and GCC High (usgov with -AllowUntestedUsGov). DoD L5 is out of scope.

.PARAMETER Mode
  Lifecycle operation to run: Initialize (default), Test (read-only audit), or Remove (reverse teardown).

.PARAMETER Target
  Which operator app identity to act on: rw, ro, or all (default).

.PARAMETER Cloud
  Target cloud environment: commercial (default, or $env:AVD_CLOUD) or usgov (GCC High).

.PARAMETER AllowUntestedUsGov
  Required acknowledgment when targeting -Cloud usgov (GCC High). DoD L5 is out of scope.

.PARAMETER TenantId
  Explicit Entra tenant ID (canonical GUID). Defaults to the active Az context tenant when present.

.PARAMETER OperatorsGroup
  Group display name or object ID assigned to the operator app(s) during Initialize. Default: 'AVD Admins'.

.PARAMETER RwAppName
  Display name for the read-write operator app registration. Default: 'avd-opsbot'. Alias: -AppName.

.PARAMETER RoAppName
  Display name for the read-only operator app registration. Default: 'avd-opsbot-ro'.

.PARAMETER IncludeWin365
  Opt in to the win365 profile (CloudPC.Read.All, CloudPC.ReadWrite.All) on the RW app.

.PARAMETER IncludeConditionalAccess
  Opt in to the conditionalAccess profile (Policy.ReadWrite.ConditionalAccess) on the RW app.

.PARAMETER IncludeKerberosSetup
  Opt in to the kerberos profile (Application.ReadWrite.All, DelegatedPermissionGrant.ReadWrite.All) on the RW app.

.PARAMETER IncludeLabUserAdmin
  Opt in to the labUserAdmin profile (User.ReadWrite.All, LicenseAssignment.ReadWrite.All, Policy.ReadWrite.AuthenticationMethod, DeviceManagementManagedDevices.PrivilegedOperations.All) on the RW app.

.PARAMETER IncludeSecurityAudit
  Opt in to the securityAudit profile (AuditLog.Read.All, UserAuthenticationMethod.Read.All) on both RW and RO apps.

.PARAMETER SkipRoApp
  Skip creating or updating the read-only app (avd-opsbot-ro) during Initialize.

.PARAMETER PruneScopes
  Remove extra/legacy delegated scopes and colliding Principal-scoped grants during Initialize. Never bypasses clean-app security checks.

.PARAMETER SaveToProfile
  Write $env:AVD_GRAPH_CLIENT_ID (and $env:AVD_GRAPH_RO_CLIENT_ID when created) to your PowerShell $PROFILE after canonical GUID validation.

.PARAMETER ConfigPath
  Path to non-secret graph-apps.json state. Defaults to ~/clouddrive/.avd-ops/graph-apps.json if Cloud Shell storage is mounted, else ~/.avd-ops/graph-apps.json.

.PARAMETER DiscardLastCopy
  With -Mode Remove, permanently purge soft-deleted application and service principal objects from Entra deleted items.

.PARAMETER Fix
  Install missing or outdated Microsoft.Graph.Authentication (>= 2.36.1) via Assert-AvdModule. Does not bypass clean-app security checks.

.EXAMPLE
  ./scripts/ops/Initialize-AvdGraphApp.ps1 -Mode Initialize -SaveToProfile

.EXAMPLE
  ./scripts/ops/Initialize-AvdGraphApp.ps1 -Mode Test -Target all

.EXAMPLE
  ./scripts/ops/Initialize-AvdGraphApp.ps1 -Mode Remove -Target all -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
  [ValidateSet('Initialize', 'Test', 'Remove')]
  [string] $Mode = 'Initialize',

  [ValidateSet('rw', 'ro', 'all')]
  [string] $Target = 'all',

  [ValidateSet('commercial', 'usgov')]
  [string] $Cloud = $(if ($env:AVD_CLOUD -in @('commercial', 'usgov')) { $env:AVD_CLOUD } else { 'commercial' }),
  [switch] $AllowUntestedUsGov,

  [string] $TenantId,
  [string] $OperatorsGroup = 'AVD Admins',
  [Alias('AppName')][string] $RwAppName = 'avd-opsbot',
  [string] $RoAppName = 'avd-opsbot-ro',

  [switch] $IncludeWin365,
  [switch] $IncludeConditionalAccess,
  [switch] $IncludeKerberosSetup,
  [switch] $IncludeLabUserAdmin,
  [switch] $IncludeSecurityAudit,

  [switch] $SkipRoApp,
  [switch] $PruneScopes,
  [switch] $SaveToProfile,
  [string] $ConfigPath,
  [switch] $DiscardLastCopy,
  [switch] $Fix
)

$ErrorActionPreference = 'Stop'
$expectedModulePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'AvdLandingZone.psm1'))
$loadedModule = Get-Module -Name AvdLandingZone | Select-Object -First 1
if (-not $loadedModule) {
  Import-Module $expectedModulePath -ErrorAction Stop
}
elseif (-not [System.StringComparer]::OrdinalIgnoreCase.Equals([System.IO.Path]::GetFullPath($loadedModule.Path), $expectedModulePath)) {
  Import-Module $expectedModulePath -Force -ErrorAction Stop
}

$script:failed = 0
$defaultAccessRoleId = '00000000-0000-0000-0000-000000000000'
$defaultGraphAppId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
$retroactiveCutoff = '2020-01-01T00:00:00Z'
$minAuthVersion = [version]'2.36.1'
$legacyRwAppName = 'AVD Landing Zone Operator'
$restrictionTypes = @('passwordAddition', 'customPasswordAddition', 'symmetricKeyAddition')

function Write-Step {
  param(
    [ValidateSet('Pass', 'Fixed', 'Fail', 'Warn', 'Skip')][string] $Status,
    [string] $Check,
    [string] $Detail = '',
    [string] $Remediation = ''
  )
  $color = @{ Pass = 'Green'; Fixed = 'Cyan'; Fail = 'Red'; Warn = 'Yellow'; Skip = 'DarkGray' }[$Status]
  Write-Host ('  [{0,-5}] {1}' -f $Status.ToUpper(), $Check) -ForegroundColor $color
  if ($Detail) { Write-Host "          $Detail" -ForegroundColor DarkGray }
  if ($Remediation) { Write-Host "          -> $Remediation" -ForegroundColor DarkYellow }
  if ($Status -eq 'Fail') { $script:failed++ }
}

function Test-IsNotFoundError {
  param([string] $Message)
  return $Message -match '404|NotFound|ResourceNotFound|does not exist|Request_ResourceNotFound'
}

function Get-TargetRoleList {
  param(
    [string] $RequestedTarget,
    [switch] $SkipRo,
    [string] $RunMode
  )
  switch ($RequestedTarget) {
    'rw' { return @('rw') }
    'ro' { return @('ro') }
    default {
      if ($RunMode -eq 'Initialize' -and $SkipRo) { return @('rw') }
      return @('rw', 'ro')
    }
  }
}

function Get-RequestedProfilesForRole {
  param(
    [ValidateSet('rw', 'ro')][string] $Role,
    [switch] $Win365,
    [switch] $ConditionalAccess,
    [switch] $KerberosSetup,
    [switch] $LabUserAdmin,
    [switch] $SecurityAudit
  )
  $list = [System.Collections.Generic.List[string]]::new()
  if ($Role -eq 'rw') {
    if ($Win365) { $list.Add('win365') }
    if ($ConditionalAccess) { $list.Add('conditionalAccess') }
    if ($KerberosSetup) { $list.Add('kerberos') }
    if ($LabUserAdmin) { $list.Add('labUserAdmin') }
  }
  if ($SecurityAudit) { $list.Add('securityAudit') }
  return @($list.ToArray())
}

function Save-AppCheckpoint {
  param(
    [Parameter(Mandatory)] $Store,
    [Parameter(Mandatory)][string] $TenantKey,
    [Parameter(Mandatory)][string] $CloudKey,
    [string] $LoginHint,
    [Parameter(Mandatory)][ValidateSet('rw', 'ro')][string] $Role,
    [Parameter(Mandatory)][string] $DisplayName,
    [string[]] $Profiles = @(),
    [string] $ClientId,
    [string] $AppObjectId,
    [string] $SpId,
    [string] $PolicyId,
    [Parameter(Mandatory)][string] $Path
  )
  if (-not $Store['tenants'].Contains($TenantKey)) {
    $Store['tenants'][$TenantKey] = [ordered]@{
      cloud      = $CloudKey
      loginHint  = $LoginHint
      updatedUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
  }
  $tEntry = $Store['tenants'][$TenantKey]
  $tEntry['cloud'] = $CloudKey
  if ($LoginHint) { $tEntry['loginHint'] = $LoginHint }
  $tEntry['updatedUtc'] = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
  if (-not $tEntry.Contains($Role) -or -not $tEntry[$Role]) {
    $tEntry[$Role] = [ordered]@{
      displayName = $DisplayName
      clientId    = $null
      appObjectId = $null
      spId        = $null
      policyId    = $null
      profiles    = @($Profiles)
    }
  }
  $rEntry = $tEntry[$Role]
  $rEntry['displayName'] = $DisplayName
  if ($ClientId) { $rEntry['clientId'] = ConvertTo-AvdCanonicalGuid -Value $ClientId -Label "$Role.clientId" }
  if ($AppObjectId) { $rEntry['appObjectId'] = ConvertTo-AvdCanonicalGuid -Value $AppObjectId -Label "$Role.appObjectId" }
  if ($SpId) { $rEntry['spId'] = ConvertTo-AvdCanonicalGuid -Value $SpId -Label "$Role.spId" }
  if ($PolicyId) { $rEntry['policyId'] = ConvertTo-AvdCanonicalGuid -Value $PolicyId -Label "$Role.policyId" }
  $rEntry['profiles'] = @($Profiles)
  $null = Write-AvdGraphAppsStore -Store $Store -ConfigPath $Path
}

function Clear-AppCheckpointField {
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)] $Store,
    [Parameter(Mandatory)][string] $TenantKey,
    [Parameter(Mandatory)][ValidateSet('rw', 'ro')][string] $Role,
    [Parameter(Mandatory)][string[]] $Fields,
    [Parameter(Mandatory)][string] $Path
  )
  if (-not $Store['tenants'].Contains($TenantKey)) { return }
  $tEntry = $Store['tenants'][$TenantKey]
  if (-not $tEntry.Contains($Role) -or -not $tEntry[$Role]) { return }
  $rEntry = $tEntry[$Role]
  if (-not $PSCmdlet.ShouldProcess($Path, "Clear checkpoint field(s) $($Fields -join ', ') for $Role")) { return }
  foreach ($f in $Fields) { $rEntry[$f] = $null }
  $hasAny = @('clientId', 'appObjectId', 'spId', 'policyId' | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$rEntry[$_]) }).Count -gt 0
  if (-not $hasAny) { $tEntry.Remove($Role) }
  $hasRole = @('rw', 'ro' | Where-Object { $tEntry.Contains($_) -and $tEntry[$_] }).Count -gt 0
  if (-not $hasRole) { $Store['tenants'].Remove($TenantKey) }
  else { $tEntry['updatedUtc'] = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
  $null = Write-AvdGraphAppsStore -Store $Store -ConfigPath $Path
}

function Get-AppCleanStateInput {
  param(
    [Parameter(Mandatory)][string] $AppObjectId,
    [string] $SpId
  )
  $safeAppId = ConvertTo-AvdCanonicalGuid -Value $AppObjectId -Label 'appObjectId'
  $fullApp = Invoke-AvdGraph -Uri "v1.0/applications/$safeAppId`?`$select=id,appId,displayName,signInAudience,isFallbackPublicClient,publicClient,web,spa,identifierUris,requiredResourceAccess,passwordCredentials,keyCredentials"
  $fics = @(Invoke-AvdGraph -Uri "v1.0/applications/$safeAppId/federatedIdentityCredentials?`$select=id,name")
  $appOwners = @(Invoke-AvdGraph -Uri "v1.0/applications/$safeAppId/owners?`$select=id,userPrincipalName,displayName")
  $fullSp = $null
  $spOwners = @()
  if ($SpId) {
    $safeSpId = ConvertTo-AvdCanonicalGuid -Value $SpId -Label 'spId'
    $fullSp = Invoke-AvdGraph -Uri "v1.0/servicePrincipals/$safeSpId`?`$select=id,appId,displayName,appRoleAssignmentRequired,accountEnabled,passwordCredentials,keyCredentials"
    $spOwners = @(Invoke-AvdGraph -Uri "v1.0/servicePrincipals/$safeSpId/owners?`$select=id,userPrincipalName,displayName")
  }
  return [pscustomobject]@{
    Application                  = $fullApp
    ServicePrincipal             = $fullSp
    FederatedIdentityCredentials = $fics
    AppOwners                    = $appOwners
    SpOwners                     = $spOwners
  }
}

function Get-ExistingRoleAssignmentList {
  param([Parameter(Mandatory)][string] $SpId)
  $safeSpId = ConvertTo-AvdCanonicalGuid -Value $SpId -Label 'spId'
  return @(Invoke-AvdGraph -Uri "v1.0/servicePrincipals/$safeSpId/appRoleAssignedTo?`$select=id,principalId,principalDisplayName,principalType")
}

function Get-NoSecretsPolicyBody {
  param([Parameter(Mandatory)][string] $DisplayName)
  $creds = @(foreach ($t in $restrictionTypes) {
      [ordered]@{
        restrictionType                     = $t
        state                               = 'enabled'
        maxLifetime                         = $null
        restrictForAppsCreatedAfterDateTime = $retroactiveCutoff
      }
    })
  return [ordered]@{
    displayName  = "$DisplayName no secrets"
    description  = "Blocks client secrets and symmetric keys on $DisplayName (decision 0016 v2)."
    isEnabled    = $true
    restrictions = [ordered]@{
      passwordCredentials = $creds
    }
  }
}

# ---- Gate checks & environment setup ----
if ($Cloud -eq 'usgov' -and -not $AllowUntestedUsGov) {
  throw 'Targeting -Cloud usgov (GCC High) requires -AllowUntestedUsGov. DoD L5 (USGovDoD) is out of scope in v1.'
}
$cloudCfg = Resolve-AvdCloudEnvironment -Cloud $Cloud
$contract = Get-AvdGraphScopeContract
$graphAppId = ConvertTo-AvdCanonicalGuid -Value ([string]$contract.graphServicePrincipalAppId) -Label 'graphServicePrincipalAppId'
$resolvedConfigPath = Get-AvdGraphConfigPath -ConfigPath $ConfigPath
$roles = @(Get-TargetRoleList -RequestedTarget $Target -SkipRo:$SkipRoApp -RunMode $Mode)

# Validate config store safety before touching Graph (fails closed on symlink or git working tree writes).
if ($Mode -in @('Initialize', 'Remove')) {
  Assert-AvdGraphConfigPathSafe -Path $resolvedConfigPath -ForWrite
}
$store = Get-AvdGraphAppsStore -ConfigPath $resolvedConfigPath

# Resolve target tenant ID before connecting.
$targetTenantId = $null
if (-not [string]::IsNullOrWhiteSpace($TenantId)) {
  $targetTenantId = ConvertTo-AvdCanonicalGuid -Value $TenantId -Label 'TenantId'
}
elseif (Get-Command Get-AzContext -ErrorAction SilentlyContinue) {
  $azCtx = Get-AzContext
  if ($azCtx -and $azCtx.Tenant -and $azCtx.Tenant.Id) {
    $targetTenantId = ConvertTo-AvdCanonicalGuid -Value ([string]$azCtx.Tenant.Id) -Label 'AzContext.Tenant.Id'
  }
}

Write-Host ''
Write-Host "== Delegated Microsoft Graph operator apps ($Mode, target=$($roles -join '+'), cloud=$($cloudCfg.Cloud))" -ForegroundColor White
Assert-AvdModule -Names @('Microsoft.Graph.Authentication') -MinimumVersion $minAuthVersion -Fix:$Fix -Hint 'Module {0} is required: Install-Module {0} -Scope CurrentUser (or pass -Fix)'
Import-Module Microsoft.Graph.Authentication -ErrorAction Stop

$lifecycleScopes = switch ($Mode) {
  'Initialize' { @($contract.bootstrapScopes) }
  'Test' { @($contract.testScopes) }
  'Remove' { @($contract.removeScopes) }
}
$connectParams = @{
  Scopes       = $lifecycleScopes
  ContextScope = 'Process'
  NoWelcome    = $true
  ErrorAction  = 'Stop'
}
if ($targetTenantId) { $connectParams.TenantId = $targetTenantId }
if ($cloudCfg.Cloud -eq 'usgov') { $connectParams.Environment = $cloudCfg.MgEnvironment }
if (Test-AvdCloudShell) {
  $connectParams.UseDeviceCode = $true
  $deviceLoginUrl = if ($cloudCfg.Cloud -eq 'usgov') { 'https://microsoft.com/deviceloginus' } else { 'https://microsoft.com/devicelogin' }
  Write-Host "  ACTION NEEDED: open $deviceLoginUrl and enter the code below, as an administrator. The script waits until you sign in." -ForegroundColor Yellow
}
Write-Host "  Connecting to Microsoft Graph with ContextScope=Process ($($lifecycleScopes -join ', '))" -ForegroundColor DarkGray
# Never | Out-Null: that hides the device code (lesson 0007).
Connect-MgGraph @connectParams | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }

# ---- Post-connect tenant pinning ----
$org = Invoke-AvdGraph -Uri 'v1.0/organization?$select=id,displayName' | Select-Object -First 1
if (-not $org -or -not $org.id) {
  Write-Step Fail 'Tenant verification' -Detail 'GET v1.0/organization returned no tenant ID.'
  exit 1
}
$liveTenantId = ConvertTo-AvdCanonicalGuid -Value ([string]$org.id) -Label 'organization.id'
if ($targetTenantId -and $liveTenantId -ne $targetTenantId) {
  Write-Step Fail 'Tenant pinning' -Detail "Connected tenant '$liveTenantId' does not match requested tenant '$targetTenantId'." -Remediation 'Sign in to the target tenant or pass the matching -TenantId.'
  exit 1
}
$mgCtx = Get-MgContext
if ($mgCtx -and $mgCtx.TenantId -and (Test-AvdGuid ([string]$mgCtx.TenantId))) {
  $ctxTenantId = ConvertTo-AvdCanonicalGuid -Value ([string]$mgCtx.TenantId) -Label 'MgContext.TenantId'
  if ($ctxTenantId -ne $liveTenantId) {
    Write-Step Fail 'Tenant pinning' -Detail "Get-MgContext.TenantId '$ctxTenantId' disagrees with organization.id '$liveTenantId'."
    exit 1
  }
}
$targetTenantId = $liveTenantId

$me = Invoke-AvdGraph -Uri 'v1.0/me?$select=id,userPrincipalName'
if (-not $me -or -not $me.id) {
  Write-Step Fail 'Caller identity' -Detail 'GET v1.0/me returned no signed-in user.'
  exit 1
}
$callerId = ConvertTo-AvdCanonicalGuid -Value ([string]$me.id) -Label 'me.id'
$callerUpn = [string]$me.userPrincipalName
Write-Step Pass "Signed in as $callerUpn (tenant $targetTenantId)"

$callerRoles = @()
try {
  $callerRoles = @(Invoke-AvdGraph -Uri 'v1.0/me/memberOf/microsoft.graph.directoryRole?$select=displayName' | ForEach-Object { [string]$_.displayName })
}
catch {
  Write-Step Warn 'Caller directory role check' -Detail "Could not list caller directory roles: $($_.Exception.Message)"
}
$hasAdminRole = @($callerRoles | Where-Object { $_ -in @('Global Administrator', 'Privileged Role Administrator', 'Cloud Application Administrator', 'Application Administrator') }).Count -gt 0
if ($Mode -eq 'Initialize' -and -not $hasAdminRole) {
  Write-Step Warn 'Caller directory roles' -Detail "Active roles ($($callerRoles -join ', ')) do not include Cloud Application Administrator, Application Administrator, Privileged Role Administrator, or Global Administrator." -Remediation 'Granting AllPrincipals consent for privileged scopes typically requires Privileged Role Administrator or Global Administrator.'
}

# =====================================================================
# MODE: TEST (read-only)
# =====================================================================
if ($Mode -eq 'Test') {
  $tenantEntry = if ($store['tenants'].Contains($targetTenantId)) { $store['tenants'][$targetTenantId] } else { $null }
  $checkedPolicies = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($role in $roles) {
    $displayName = if ($role -eq 'ro') { $RoAppName } else { $RwAppName }
    $envName = if ($role -eq 'ro') { 'AVD_GRAPH_RO_CLIENT_ID' } else { 'AVD_GRAPH_CLIENT_ID' }
    $roleEntry = if ($tenantEntry -and $tenantEntry.Contains($role)) { $tenantEntry[$role] } else { $null }
    $recordedClientId = if ($roleEntry -and $roleEntry['clientId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$roleEntry['clientId']) -Label "$role.clientId" } else { $null }
    $envClientId = Get-AvdGraphClientId -ReadOnly:($role -eq 'ro')
    $lookupClientId = if ($recordedClientId) { $recordedClientId } else { $envClientId }
    if (-not $lookupClientId) {
      Write-Step Fail "$role app '$displayName'" -Detail "No client ID recorded in $resolvedConfigPath or `$$envName." -Remediation "Run Initialize-AvdGraphApp.ps1 -Mode Initialize -Target $role."
      continue
    }
    $apps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection applications -Filter "appId eq '$lookupClientId'" -Select 'id,appId,displayName'))
    if ($apps.Count -ne 1) {
      Write-Step Fail "$role app lookup ($lookupClientId)" -Detail "Expected 1 application for appId '$lookupClientId', found $($apps.Count)."
      continue
    }
    $appObjId = ConvertTo-AvdCanonicalGuid -Value ([string]$apps[0].id) -Label "$role.appObjectId"
    if ($roleEntry -and $roleEntry['appObjectId']) {
      $recAppObjId = ConvertTo-AvdCanonicalGuid -Value ([string]$roleEntry['appObjectId']) -Label "$role.appObjectId"
      if ($recAppObjId -ne $appObjId) {
        Write-Step Fail "$role app object ID match" -Detail "Live id '$appObjId' differs from recorded '$recAppObjId'."
        continue
      }
    }
    $sps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "appId eq '$lookupClientId'" -Select 'id,appId,displayName,appRoleAssignmentRequired,accountEnabled,passwordCredentials,keyCredentials'))
    $spObjId = if ($sps.Count -eq 1) { ConvertTo-AvdCanonicalGuid -Value ([string]$sps[0].id) -Label "$role.spId" } else { $null }
    if ($sps.Count -ne 1) {
      Write-Step Fail "$role service principal ($lookupClientId)" -Detail "Expected 1 service principal, found $($sps.Count)."
    }

    $state = Get-AppCleanStateInput -AppObjectId $appObjId -SpId $spObjId
    try {
      Assert-AvdGraphAppClean -Application $state.Application -ServicePrincipal $state.ServicePrincipal -FederatedIdentityCredentials $state.FederatedIdentityCredentials -AppOwners $state.AppOwners -SpOwners $state.SpOwners -CallerId $callerId
      Write-Step Pass "$role clean-state audit ($($state.Application.displayName))" -Detail "appId=$lookupClientId; zero creds/FICs/unexpected owners/disallowed URIs."
    }
    catch {
      Write-Step Fail "$role clean-state audit ($($state.Application.displayName))" -Detail $_.Exception.Message
    }

    if ($state.Application.isFallbackPublicClient -eq $true) {
      Write-Step Pass "$role isFallbackPublicClient"
    }
    else {
      Write-Step Fail "$role isFallbackPublicClient" -Detail "Expected true, got '$($state.Application.isFallbackPublicClient)'."
    }

    if ($state.ServicePrincipal) {
      if ($state.ServicePrincipal.appRoleAssignmentRequired -eq $true) {
        Write-Step Pass "$role appRoleAssignmentRequired"
      }
      else {
        Write-Step Fail "$role appRoleAssignmentRequired" -Detail 'Expected true.'
      }
    }

    # Check appManagementPolicy attachment on BOTH application and servicePrincipal.
    $appPolicies = @(Invoke-AvdGraph -Uri "v1.0/applications/$appObjId/appManagementPolicies")
    $spPolicies = if ($spObjId) { @(Invoke-AvdGraph -Uri "v1.0/servicePrincipals/$spObjId/appManagementPolicies") } else { @() }
    if ($appPolicies.Count -ne 1) {
      Write-Step Fail "$role app policy attachment" -Detail "Expected 1 attached appManagementPolicy on application, found $($appPolicies.Count)."
    }
    if ($spObjId -and $spPolicies.Count -ne 1) {
      Write-Step Fail "$role SP policy attachment" -Detail "Expected 1 attached appManagementPolicy on servicePrincipal, found $($spPolicies.Count)."
    }
    if ($appPolicies.Count -eq 1 -and $spPolicies.Count -eq 1) {
      $appPolId = [string]$appPolicies[0].id
      $spPolId = [string]$spPolicies[0].id
      if ($appPolId -ne $spPolId) {
        Write-Step Fail "$role policy consistency" -Detail "Application policy '$appPolId' differs from SP policy '$spPolId'."
      }
      else {
        [void]$checkedPolicies.Add($appPolId)
        $polDetail = Invoke-AvdGraph -Uri "v1.0/policies/appManagementPolicies/$(ConvertTo-AvdCanonicalGuid -Value $appPolId -Label 'policyId')"
        $verdict = Test-AvdGraphAppManagementPolicy -Policy $polDetail
        if ($verdict.Passed) {
          Write-Step Pass "$role appManagementPolicy (app + SP)" -Detail "Policy $appPolId enabled retroactively with zero exclusions."
        }
        else {
          Write-Step Fail "$role appManagementPolicy (app + SP)" -Detail ($verdict.Issues -join ' ')
        }
      }
    }

    # Check delegated oauth2PermissionGrants & RO allowlist.
    if ($spObjId) {
      $graphSp = Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "appId eq '$graphAppId'" -Select 'id') | Select-Object -First 1
      $grants = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection oauth2PermissionGrants -Filter "clientId eq '$spObjId'"))
      $allGrant = @($grants | Where-Object { $_.consentType -eq 'AllPrincipals' -and $graphSp -and $_.resourceId -eq $graphSp.id }) | Select-Object -First 1
      if (-not $allGrant) {
        Write-Step Fail "$role oauth2PermissionGrants" -Detail 'Missing AllPrincipals Microsoft Graph delegated grant.'
      }
      else {
        $grantedScopes = @(([string]$allGrant.scope -split ' ') | Where-Object { $_ })
        $profilesToCheck = @(if ($roleEntry -and $roleEntry['profiles']) { @($roleEntry['profiles']) } else { Get-RequestedProfilesForRole -Role $role -Win365:$IncludeWin365 -ConditionalAccess:$IncludeConditionalAccess -KerberosSetup:$IncludeKerberosSetup -LabUserAdmin:$IncludeLabUserAdmin -SecurityAudit:$IncludeSecurityAudit })
        $expectedScopes = @(Get-AvdGraphScope -Purpose SignIn -ReadOnly:($role -eq 'ro') -Profiles $profilesToCheck)
        $missingScopes = @($expectedScopes | Where-Object { $_ -notin $grantedScopes })
        if ($missingScopes.Count) {
          Write-Step Fail "$role delegated grant coverage" -Detail "Missing scope(s): $($missingScopes -join ', ')."
        }
        else {
          Write-Step Pass "$role delegated grant coverage" -Detail "Covers $($expectedScopes.Count) expected scope(s)."
        }
        if ($role -eq 'ro') {
          $nonSignIn = @($grantedScopes | Where-Object { $_ -notin @($contract.signInScopes) })
          $badRo = @($nonSignIn | Where-Object { -not (Test-AvdGraphRoScope -Scope $_ -Contract $contract) })
          if ($badRo.Count) {
            Write-Step Fail "$role RO scope allowlist" -Detail "Disallowed RO scope(s) granted: $($badRo -join ', ')."
          }
          else {
            Write-Step Pass "$role RO scope allowlist" -Detail "All $($nonSignIn.Count) resource scope(s) pass positive allowlist and denylist."
          }
        }
      }

      # Check caller assignment (direct or via assigned group).
      $assignedList = Get-ExistingRoleAssignmentList -SpId $spObjId
      $directMatch = @($assignedList | Where-Object { [string]$_.principalId -eq $callerId }).Count -gt 0
      $groupMatch = $false
      if (-not $directMatch) {
        $groupIds = @($assignedList | Where-Object { $_.principalType -eq 'Group' -and $_.principalId } | ForEach-Object { [string]$_.principalId })
        if ($groupIds.Count) {
          try {
            $resp = Invoke-AvdGraph -Method POST -Uri "v1.0/users/$callerId/checkMemberGroups" -Body @{ groupIds = $groupIds }
            $groupMatch = @($resp.value | Where-Object { $_ }).Count -gt 0
          }
          catch {
            Write-Step Warn "$role group assignment check" -Detail "Could not evaluate group membership: $($_.Exception.Message)"
          }
        }
      }
      if ($directMatch -or $groupMatch) {
        Write-Step Pass "$role caller assignment" -Detail $(if ($directMatch) { 'Directly assigned.' } else { 'Assigned via group.' })
      }
      else {
        Write-Step Fail "$role caller assignment" -Detail "Caller '$callerUpn' is not assigned to $displayName."
      }
    }
  }

  # Warn on orphaned "<displayName> no secrets" policies with empty appliesTo.
  foreach ($role in $roles) {
    $polName = "$(if ($role -eq 'ro') { $RoAppName } else { $RwAppName }) no secrets"
    $matching = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection 'policies/appManagementPolicies' -Filter "displayName eq '$($polName.Replace("'", "''"))'" -Select 'id,displayName'))
    foreach ($p in $matching) {
      $pid_ = ConvertTo-AvdCanonicalGuid -Value ([string]$p.id) -Label 'policyId'
      $applies = @(Invoke-AvdGraph -Uri "v1.0/policies/appManagementPolicies/$pid_/appliesTo?`$select=id")
      if (-not $applies.Count) {
        Write-Step Warn "Orphaned policy '$polName'" -Detail "Policy $pid_ has zero appliesTo targets." -Remediation 'Remove it once confirmed unused.'
      }
    }
  }

  Write-Host ''
  if ($script:failed) {
    Write-Host "== Test FAILED: $($script:failed) check(s) failed." -ForegroundColor Red
    exit 1
  }
  Write-Host '== Test PASSED: all operator app checks succeeded.' -ForegroundColor Green
  exit 0
}

# =====================================================================
# MODE: REMOVE (safe reverse teardown)
# =====================================================================
if ($Mode -eq 'Remove') {
  if (-not $store['tenants'].Contains($targetTenantId)) {
    Write-Step Fail 'Config lookup' -Detail "No entry for tenant '$targetTenantId' in '$resolvedConfigPath'." -Remediation 'Pass the matching -ConfigPath or -TenantId.'
    exit 1
  }
  $tenantEntry = $store['tenants'][$targetTenantId]
  $removedProfileVars = [System.Collections.Generic.List[string]]::new()

  foreach ($role in $roles) {
    if (-not $tenantEntry.Contains($role) -or -not $tenantEntry[$role]) {
      Write-Step Skip "$role remove" -Detail "No recorded '$role' entry for tenant $targetTenantId."
      continue
    }
    $rEntry = $tenantEntry[$role]
    $clientId = if ($rEntry['clientId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$rEntry['clientId']) -Label "$role.clientId" } else { $null }
    $appObjId = if ($rEntry['appObjectId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$rEntry['appObjectId']) -Label "$role.appObjectId" } else { $null }
    $spId = if ($rEntry['spId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$rEntry['spId']) -Label "$role.spId" } else { $null }
    $policyId = if ($rEntry['policyId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$rEntry['policyId']) -Label "$role.policyId" } else { $null }
    $envVar = if ($role -eq 'ro') { 'AVD_GRAPH_RO_CLIENT_ID' } else { 'AVD_GRAPH_CLIENT_ID' }

    # Verify live id AND appId match before deleting anything when both are recorded.
    if ($clientId -and $appObjId) {
      $liveApps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection applications -Filter "appId eq '$clientId'" -Select 'id,appId,displayName'))
      if ($liveApps.Count -gt 1) {
        Write-Step Fail "$role ID verification" -Detail "Ambiguous live applications for appId '$clientId' ($($liveApps.Count) found). Refusing to delete."
        continue
      }
      if ($liveApps.Count -eq 1) {
        $liveId = ConvertTo-AvdCanonicalGuid -Value ([string]$liveApps[0].id) -Label 'live application.id'
        $liveAppId = ConvertTo-AvdCanonicalGuid -Value ([string]$liveApps[0].appId) -Label 'live application.appId'
        if ($liveId -ne $appObjId -or $liveAppId -ne $clientId) {
          Write-Step Fail "$role ID verification" -Detail "Live application (id=$liveId, appId=$liveAppId) does not match recorded (id=$appObjId, appId=$clientId). Refusing to delete."
          continue
        }
      }
    }

    # 1. Delete oauth2PermissionGrants (Principal and AllPrincipals) for spId.
    if ($spId) {
      $grants = @(try { Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection oauth2PermissionGrants -Filter "clientId eq '$spId'") } catch { if (Test-IsNotFoundError "$_") { @() } else { throw } })
      foreach ($g in $grants) {
        if ($PSCmdlet.ShouldProcess("oauth2PermissionGrant $($g.id)", "Delete ($role)")) {
          Invoke-AvdGraph -Method DELETE -Uri "v1.0/oauth2PermissionGrants/$(ConvertTo-AvdSafeGraphId -Value ([string]$g.id) -Label 'grant.id')" | Out-Null
          Write-Step Fixed "$role oauth2PermissionGrant deleted" -Detail "$($g.id) ($($g.consentType))"
        }
      }

      # 2. Delete appRoleAssignedTo entries on servicePrincipal.
      $assignments = @(try { Get-ExistingRoleAssignmentList -SpId $spId } catch { if (Test-IsNotFoundError "$_") { @() } else { throw } })
      foreach ($a in $assignments) {
        if ($PSCmdlet.ShouldProcess("appRoleAssignment $($a.id) on SP $spId", "Delete ($role)")) {
          try {
            Invoke-AvdGraph -Method DELETE -Uri "v1.0/servicePrincipals/$spId/appRoleAssignedTo/$(ConvertTo-AvdSafeGraphId -Value ([string]$a.id) -Label 'assignment.id')" | Out-Null
            Write-Step Fixed "$role role assignment deleted" -Detail "$($a.id)"
          }
          catch { if (-not (Test-IsNotFoundError "$_")) { throw } }
        }
      }

      # 3. Delete servicePrincipal.
      if ($PSCmdlet.ShouldProcess("servicePrincipal $spId", "Delete ($role)")) {
        try {
          Invoke-AvdGraph -Method DELETE -Uri "v1.0/servicePrincipals/$spId" | Out-Null
          Write-Step Fixed "$role servicePrincipal deleted" -Detail $spId
        }
        catch {
          if (-not (Test-IsNotFoundError "$_")) { throw }
          Write-Step Pass "$role servicePrincipal already absent" -Detail $spId
        }
        Clear-AppCheckpointField -Store $store -TenantKey $targetTenantId -Role $role -Fields @('spId') -Path $resolvedConfigPath -Confirm:$false
      }
    }

    # 4. Delete application.
    if ($appObjId) {
      if ($PSCmdlet.ShouldProcess("application $appObjId", "Delete ($role)")) {
        try {
          Invoke-AvdGraph -Method DELETE -Uri "v1.0/applications/$appObjId" | Out-Null
          Write-Step Fixed "$role application deleted" -Detail $appObjId
        }
        catch {
          if (-not (Test-IsNotFoundError "$_")) { throw }
          Write-Step Pass "$role application already absent" -Detail $appObjId
        }
        Clear-AppCheckpointField -Store $store -TenantKey $targetTenantId -Role $role -Fields @('appObjectId', 'clientId') -Path $resolvedConfigPath -Confirm:$false
      }
    }
    elseif ($clientId) {
      $apps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection applications -Filter "appId eq '$clientId'" -Select 'id,appId'))
      if ($apps.Count -eq 1) {
        $resolvedAppObjId = ConvertTo-AvdCanonicalGuid -Value ([string]$apps[0].id) -Label 'application.id'
        if ($PSCmdlet.ShouldProcess("application $resolvedAppObjId", "Delete ($role)")) {
          Invoke-AvdGraph -Method DELETE -Uri "v1.0/applications/$resolvedAppObjId" | Out-Null
          Write-Step Fixed "$role application deleted" -Detail $resolvedAppObjId
          Clear-AppCheckpointField -Store $store -TenantKey $targetTenantId -Role $role -Fields @('appObjectId', 'clientId') -Path $resolvedConfigPath -Confirm:$false
        }
      }
    }

    # 5. Detach and delete appManagementPolicy ONLY if appliesTo is empty.
    if ($policyId) {
      if ($appObjId) {
        try { Invoke-AvdGraph -Method DELETE -Uri "v1.0/applications/$appObjId/appManagementPolicies/$policyId/`$ref" | Out-Null } catch { if (-not (Test-IsNotFoundError "$_")) { Write-Step Warn "$role app policy detach" -Detail $_.Exception.Message } }
      }
      if ($spId) {
        try { Invoke-AvdGraph -Method DELETE -Uri "v1.0/servicePrincipals/$spId/appManagementPolicies/$policyId/`$ref" | Out-Null } catch { if (-not (Test-IsNotFoundError "$_")) { Write-Step Warn "$role SP policy detach" -Detail $_.Exception.Message } }
      }
      $applies = @(try { Invoke-AvdGraph -Uri "v1.0/policies/appManagementPolicies/$policyId/appliesTo?`$select=id" } catch { if (Test-IsNotFoundError "$_") { @() } else { throw } })
      if ($applies.Count -gt 0) {
        Write-Step Warn "$role appManagementPolicy kept" -Detail "Policy $policyId is still applied to $($applies.Count) object(s)."
      }
      elseif ($PSCmdlet.ShouldProcess("appManagementPolicy $policyId", "Delete ($role)")) {
        try {
          Invoke-AvdGraph -Method DELETE -Uri "v1.0/policies/appManagementPolicies/$policyId" | Out-Null
          Write-Step Fixed "$role appManagementPolicy deleted" -Detail $policyId
        }
        catch {
          if (-not (Test-IsNotFoundError "$_")) { throw }
          Write-Step Pass "$role appManagementPolicy already absent" -Detail $policyId
        }
        Clear-AppCheckpointField -Store $store -TenantKey $targetTenantId -Role $role -Fields @('policyId') -Path $resolvedConfigPath -Confirm:$false
      }
    }

    # 6. Permanent deleted-item purge ONLY with -DiscardLastCopy.
    if ($DiscardLastCopy) {
      foreach ($delItem in @(@{ Kind = 'application'; Id = $appObjId }, @{ Kind = 'servicePrincipal'; Id = $spId })) {
        if (-not $delItem.Id) { continue }
        if ($PSCmdlet.ShouldProcess("deleted $($delItem.Kind) $($delItem.Id)", "Permanently purge (-DiscardLastCopy)")) {
          try {
            Invoke-AvdGraph -Method DELETE -Uri "v1.0/directory/deletedItems/$($delItem.Id)" | Out-Null
            Write-Step Fixed "$role deleted $($delItem.Kind) purged" -Detail $delItem.Id
          }
          catch {
            if (-not (Test-IsNotFoundError "$_")) { throw }
            Write-Step Pass "$role deleted $($delItem.Kind) already purged" -Detail $delItem.Id
          }
        }
      }
    }

    $removedProfileVars.Add($envVar)
  }

  if ($removedProfileVars.Count -and $PROFILE) {
    if (Remove-AvdProfileGraphClientId -ProfilePath $PROFILE -VarNames @($removedProfileVars.ToArray())) {
      Write-Step Fixed 'Removed client ID line(s) from $PROFILE' -Detail "$PROFILE ($($removedProfileVars -join ', '))"
    }
  }

  Write-Host ''
  if ($script:failed) {
    Write-Host "== Remove finished with $($script:failed) failure(s)." -ForegroundColor Red
    exit 1
  }
  Write-Host '== Done. Run Disconnect-MgGraph -ContextScope CurrentUser to clear cached user tokens.' -ForegroundColor Green
  Write-Host "   Note: delegated consents granted to Microsoft Graph Command Line Tools ($defaultGraphAppId) during bootstrap are NOT removed automatically." -ForegroundColor DarkGray
  exit 0
}

# =====================================================================
# MODE: INITIALIZE
# =====================================================================
$graphSp = Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "appId eq '$graphAppId'" -Select 'id,oauth2PermissionScopes') | Select-Object -First 1
if (-not $graphSp -or -not $graphSp.id) {
  Write-Step Fail 'Microsoft Graph service principal' -Detail "No service principal found for appId $graphAppId."
  exit 1
}
$graphSpId = ConvertTo-AvdCanonicalGuid -Value ([string]$graphSp.id) -Label 'graphSp.id'

# Check default tenant app management policy for stricter keyCredentials restrictions to warn operators.
try {
  $defaultPol = Invoke-AvdGraph -Uri 'v1.0/policies/defaultAppManagementPolicy'
  $defKeyRules = if ($defaultPol -and $defaultPol.applicationRestrictions) { @($defaultPol.applicationRestrictions.keyCredentials | Where-Object { $_.state -eq 'enabled' }) } else { @() }
  if ($defKeyRules.Count) {
    Write-Step Warn 'Default tenant app management policy' -Detail 'Custom appManagementPolicies override only explicitly defined restriction types (passwordCredentials here) and fall back to defaultAppManagementPolicy for unconfigured restrictions such as keyCredentials. Review tenant defaults if stricter certificate controls are needed.'
  }
}
catch {
  Write-Step Warn 'Default tenant app management policy' -Detail "Could not inspect defaultAppManagementPolicy: $($_.Exception.Message)"
}

$createdClientIds = @{}
foreach ($role in $roles) {
  $displayName = if ($role -eq 'ro') { $RoAppName } else { $RwAppName }
  $envVar = if ($role -eq 'ro') { 'AVD_GRAPH_RO_CLIENT_ID' } else { 'AVD_GRAPH_CLIENT_ID' }
  $roleProfiles = @(Get-RequestedProfilesForRole -Role $role -Win365:$IncludeWin365 -ConditionalAccess:$IncludeConditionalAccess -KerberosSetup:$IncludeKerberosSetup -LabUserAdmin:$IncludeLabUserAdmin -SecurityAudit:$IncludeSecurityAudit)
  $resourceScopes = @(Get-AvdGraphScope -Purpose SignIn -ReadOnly:($role -eq 'ro') -Profiles $roleProfiles)
  $signInScopes = @($contract.signInScopes)
  $grantScopes = @($signInScopes) + @($resourceScopes | Where-Object { $_ -notin $signInScopes })

  if ($role -eq 'rw' -and $roleProfiles -contains 'kerberos') {
    Write-Step Warn 'Self-consent risk (kerberos profile)' -Detail 'Persisting Application.ReadWrite.All + DelegatedPermissionGrant.ReadWrite.All in CurrentUser allows assigned users with an application role to modify redirects/FICs and consent scopes. appManagementPolicy does not block that.'
  }

  # Resolve Graph permission IDs (lesson 0030: unlisted scopes remain grant-only; OIDC scopes added to RRA only if listed).
  $scopeIds = [ordered]@{}
  foreach ($s in $grantScopes) {
    $def = @($graphSp.oauth2PermissionScopes | Where-Object value -eq $s) | Select-Object -First 1
    if ($def -and $def.id) { $scopeIds[$s] = [string]$def.id }
  }
  $unlisted = @($grantScopes | Where-Object { -not $scopeIds.Contains($_) })
  if ($unlisted.Count) {
    Write-Step Pass "$role Graph permissions resolved" -Detail "Not listed on Graph SP (granted by name only; OIDC scopes omitted from requiredResourceAccess): $($unlisted -join ', ')"
  }

  Write-Host ''
  Write-Host "-- Configuring $role app '$displayName'" -ForegroundColor Cyan

  # 1. Lookup by recorded ID / env var first; fall back to exact displayName only when unrecorded.
  $tenantEntry = if ($store['tenants'].Contains($targetTenantId)) { $store['tenants'][$targetTenantId] } else { $null }
  $roleEntry = if ($tenantEntry -and $tenantEntry.Contains($role)) { $tenantEntry[$role] } else { $null }
  $recordedClientId = if ($roleEntry -and $roleEntry['clientId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$roleEntry['clientId']) -Label "$role.clientId" } else { $null }
  $envClientId = Get-AvdGraphClientId -ReadOnly:($role -eq 'ro')
  $preferredId = if ($recordedClientId) { $recordedClientId } else { $envClientId }

  $app = $null
  if ($preferredId) {
    $apps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection applications -Filter "appId eq '$preferredId'" -Select 'id,appId,displayName,signInAudience,isFallbackPublicClient,publicClient,requiredResourceAccess'))
    if ($apps.Count -gt 1) {
      Write-Step Fail "$role app '$displayName'" -Detail "Ambiguous match: $($apps.Count) applications have appId '$preferredId'."
      continue
    }
    $app = $apps | Select-Object -First 1
    if (-not $app) {
      Write-Step Fail "$role app '$displayName'" -Detail "Recorded/env appId '$preferredId' was not found in tenant $targetTenantId." -Remediation "Clear `$$envVar or remove stale entry from $resolvedConfigPath."
      continue
    }
  }
  else {
    $escapedName = $displayName.Replace("'", "''")
    $apps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection applications -Filter "displayName eq '$escapedName'" -Select 'id,appId,displayName,signInAudience,isFallbackPublicClient,publicClient,requiredResourceAccess'))
    if ($apps.Count -gt 1) {
      Write-Step Fail "$role app '$displayName'" -Detail "$($apps.Count) apps share displayName '$displayName': $(($apps | ForEach-Object appId) -join ', ')." -Remediation 'Delete duplicates or specify a unique app name.'
      continue
    }
    $app = $apps | Select-Object -First 1
    if (-not $app -and $role -eq 'rw') {
      $legacyEsc = $legacyRwAppName.Replace("'", "''")
      $legacy = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection applications -Filter "displayName eq '$legacyEsc'" -Select 'id,appId,displayName,signInAudience,isFallbackPublicClient,publicClient,requiredResourceAccess'))
      if ($legacy.Count -gt 1) {
        Write-Step Fail "$role legacy app lookup" -Detail "$($legacy.Count) apps share legacy displayName '$legacyRwAppName'."
        continue
      }
      if ($legacy.Count -eq 1 -and $PSCmdlet.ShouldProcess($legacy[0].displayName, "Rename to $displayName")) {
        Invoke-AvdGraph -Method PATCH -Uri "v1.0/applications/$(ConvertTo-AvdCanonicalGuid -Value ([string]$legacy[0].id) -Label 'legacy.id')" -Body @{ displayName = $displayName } | Out-Null
        $app = $legacy[0]
        Write-Step Fixed "$role app registration '$displayName'" -Detail "Renamed from '$legacyRwAppName'. Client ID unchanged: $($app.appId)"
      }
    }
  }

  $wantAccess = @($scopeIds.Values | ForEach-Object { @{ id = $_; type = 'Scope' } })
  $isNewApp = $false
  if (-not $app) {
    if ($PSCmdlet.ShouldProcess($displayName, "Create single-tenant public client app ($role)")) {
      $isNewApp = $true
      $app = Invoke-AvdGraph -Method POST -Uri 'v1.0/applications' -Body @{
        displayName            = $displayName
        description            = "Delegated Microsoft Graph operator sign-in ($role) for avd-landing-zone. Public client: no secret, no certificate."
        signInAudience         = 'AzureADMyOrg'
        isFallbackPublicClient = $true
        publicClient           = @{ redirectUris = @('http://localhost') }
        requiredResourceAccess = @(@{ resourceAppId = $graphAppId; resourceAccess = $wantAccess })
      }
      $appObjId = ConvertTo-AvdCanonicalGuid -Value ([string]$app.id) -Label "$role.appObjectId"
      $appClientId = ConvertTo-AvdCanonicalGuid -Value ([string]$app.appId) -Label "$role.clientId"
      Save-AppCheckpoint -Store $store -TenantKey $targetTenantId -CloudKey $cloudCfg.Cloud -LoginHint $callerUpn -Role $role -DisplayName $displayName -Profiles $roleProfiles -ClientId $appClientId -AppObjectId $appObjId -Path $resolvedConfigPath
      Write-Step Fixed "$role app registration '$displayName'" -Detail "Created. Client ID $appClientId (checkpoint saved)."
    }
    else {
      Write-Step Skip "$role app registration '$displayName'" -Detail 'Would be created.'
      continue
    }
  }

  $appObjId = ConvertTo-AvdCanonicalGuid -Value ([string]$app.id) -Label "$role.appObjectId"
  $appClientId = ConvertTo-AvdCanonicalGuid -Value ([string]$app.appId) -Label "$role.clientId"
  $expectedUris = @(Get-AvdGraphExpectedRedirectUri -AppId $appClientId)

  # Resolve existing service principal before clean-state audit on adopted apps.
  $sp = Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "appId eq '$appClientId'" -Select 'id,appId,displayName,appRoleAssignmentRequired,accountEnabled') | Select-Object -First 1
  $spObjId = if ($sp) { ConvertTo-AvdCanonicalGuid -Value ([string]$sp.id) -Label "$role.spId" } else { $null }

  if (-not $isNewApp) {
    $cleanState = Get-AppCleanStateInput -AppObjectId $appObjId -SpId $spObjId
    try {
      Assert-AvdGraphAppClean -Application $cleanState.Application -ServicePrincipal $cleanState.ServicePrincipal -FederatedIdentityCredentials $cleanState.FederatedIdentityCredentials -AppOwners $cleanState.AppOwners -SpOwners $cleanState.SpOwners -CallerId $callerId
      Write-Step Pass "$role clean-state audit (adopted app)"
    }
    catch {
      Write-Step Fail "$role clean-state audit (adopted app)" -Detail $_.Exception.Message -Remediation 'Remediate unexpected credentials, FICs, owners, or redirect URIs manually before retrying.'
      continue
    }
    $app = $cleanState.Application
    $sp = $cleanState.ServicePrincipal
    Save-AppCheckpoint -Store $store -TenantKey $targetTenantId -CloudKey $cloudCfg.Cloud -LoginHint $callerUpn -Role $role -DisplayName $displayName -Profiles $roleProfiles -ClientId $appClientId -AppObjectId $appObjId -SpId $spObjId -Path $resolvedConfigPath
  }

  # Ensure isFallbackPublicClient, exact allowlist redirect URIs (loopback + WAM), and requiredResourceAccess.
  $currentUris = if ($app.publicClient) { @($app.publicClient.redirectUris | Where-Object { $_ }) } else { @() }
  $missingUris = @($expectedUris | Where-Object { $u = $_; -not ($currentUris | Where-Object { ([string]$_).Equals($u, [System.StringComparison]::OrdinalIgnoreCase) }) })
  $graphRra = @($app.requiredResourceAccess | Where-Object resourceAppId -eq $graphAppId) | Select-Object -First 1
  $haveIds = if ($graphRra) { @($graphRra.resourceAccess | Where-Object type -eq 'Scope' | ForEach-Object id) } else { @() }
  $missingIds = @($scopeIds.Keys | Where-Object { $haveIds -notcontains $scopeIds[$_] })
  $patch = @{}
  $changes = @()
  if ($app.isFallbackPublicClient -ne $true) { $patch.isFallbackPublicClient = $true; $changes += 'isFallbackPublicClient' }
  if ($missingUris.Count) {
    $patch.publicClient = @{ redirectUris = @($currentUris) + @($missingUris) }
    $changes += "redirect URIs ($($missingUris -join ', '))"
  }
  if ($missingIds.Count) {
    $otherRra = @($app.requiredResourceAccess | Where-Object resourceAppId -ne $graphAppId)
    $keepRra = if ($graphRra) { @($graphRra.resourceAccess | Where-Object { $_ }) } else { @() }
    $addRra = @($missingIds | ForEach-Object { @{ id = $scopeIds[$_]; type = 'Scope' } })
    $patch.requiredResourceAccess = @($otherRra) + @(@{ resourceAppId = $graphAppId; resourceAccess = @($keepRra) + $addRra })
    $changes += "permissions ($($missingIds -join ', '))"
  }
  if ($changes.Count) {
    if ($PSCmdlet.ShouldProcess($displayName, "Patch application: $($changes -join '; ')")) {
      Invoke-AvdGraph -Method PATCH -Uri "v1.0/applications/$appObjId" -Body $patch | Out-Null
      Write-Step Fixed "$role app configuration" -Detail "Updated: $($changes -join '; ')"
    }
  }
  else {
    Write-Step Pass "$role app configuration" -Detail "Client ID $appClientId"
  }

  # 2. Service principal (assignment required, accountEnabled).
  if (-not $sp) {
    if ($PSCmdlet.ShouldProcess($displayName, 'Create service principal with appRoleAssignmentRequired=true')) {
      $sp = Invoke-AvdGraphWithReplication -What "$role service principal" -Action {
        Invoke-AvdGraph -Method POST -Uri 'v1.0/servicePrincipals' -Body @{
          appId                     = $appClientId
          appRoleAssignmentRequired = $true
          accountEnabled            = $true
          tags                      = @('WindowsAzureActiveDirectoryIntegratedApp')
        }
      }
      $spObjId = ConvertTo-AvdCanonicalGuid -Value ([string]$sp.id) -Label "$role.spId"
      Save-AppCheckpoint -Store $store -TenantKey $targetTenantId -CloudKey $cloudCfg.Cloud -LoginHint $callerUpn -Role $role -DisplayName $displayName -Profiles $roleProfiles -ClientId $appClientId -AppObjectId $appObjId -SpId $spObjId -Path $resolvedConfigPath
      Write-Step Fixed "$role service principal" -Detail "Created $spObjId (checkpoint saved)."
    }
    else {
      Write-Step Skip "$role service principal" -Detail 'Would be created.'
      continue
    }
  }
  else {
    $spPatch = @{}
    if ($sp.displayName -ne $displayName) { $spPatch.displayName = $displayName }
    if ($sp.appRoleAssignmentRequired -ne $true) { $spPatch.appRoleAssignmentRequired = $true }
    if ($sp.PSObject.Properties['accountEnabled'] -and $sp.accountEnabled -ne $true) { $spPatch.accountEnabled = $true }
    if ($spPatch.Count) {
      if ($PSCmdlet.ShouldProcess($displayName, "Patch service principal: $($spPatch.Keys -join ', ')")) {
        Invoke-AvdGraph -Method PATCH -Uri "v1.0/servicePrincipals/$spObjId" -Body $spPatch | Out-Null
        Write-Step Fixed "$role service principal" -Detail "Updated: $($spPatch.Keys -join ', ')"
      }
    }
    else {
      Write-Step Pass "$role service principal" -Detail "Assignment required ($spObjId)."
    }
  }

  # 3. GA v1.0 appManagementPolicy (lookup by recorded policyId first; attach to BOTH app & SP BEFORE consent).
  $existingAppPol = @(Invoke-AvdGraph -Uri "v1.0/applications/$appObjId/appManagementPolicies")
  $existingSpPol = @(Invoke-AvdGraph -Uri "v1.0/servicePrincipals/$spObjId/appManagementPolicies")
  $recordedPolicyId = if ($roleEntry -and $roleEntry['policyId']) { ConvertTo-AvdCanonicalGuid -Value ([string]$roleEntry['policyId']) -Label "$role.policyId" } else { $null }
  $policy = $null
  if ($recordedPolicyId) {
    try {
      $policy = Invoke-AvdGraph -Uri "v1.0/policies/appManagementPolicies/$recordedPolicyId"
    }
    catch {
      if (-not (Test-IsNotFoundError "$_")) { throw }
      $policy = $null
    }
  }
  if (-not $policy -and $existingAppPol.Count -eq 1) {
    $candPolId = ConvertTo-AvdCanonicalGuid -Value ([string]$existingAppPol[0].id) -Label 'existingAppPolicy.id'
    $candPol = Invoke-AvdGraph -Uri "v1.0/policies/appManagementPolicies/$candPolId"
    if ((Test-AvdGraphAppManagementPolicy -Policy $candPol).Passed) { $policy = $candPol }
  }
  if (-not $policy) {
    if ($PSCmdlet.ShouldProcess("$displayName no secrets", 'Create v1.0 appManagementPolicy')) {
      $policy = Invoke-AvdGraph -Method POST -Uri 'v1.0/policies/appManagementPolicies' -Body (Get-NoSecretsPolicyBody -DisplayName $displayName)
      $policyId = ConvertTo-AvdCanonicalGuid -Value ([string]$policy.id) -Label "$role.policyId"
      Save-AppCheckpoint -Store $store -TenantKey $targetTenantId -CloudKey $cloudCfg.Cloud -LoginHint $callerUpn -Role $role -DisplayName $displayName -Profiles $roleProfiles -ClientId $appClientId -AppObjectId $appObjId -SpId $spObjId -PolicyId $policyId -Path $resolvedConfigPath
      Write-Step Fixed "$role appManagementPolicy" -Detail "Created $policyId (retroactive cutoff $retroactiveCutoff, checkpoint saved)."
    }
    else {
      Write-Step Skip "$role appManagementPolicy" -Detail 'Would be created and attached to both app and SP.'
      continue
    }
  }
  else {
    $policyId = ConvertTo-AvdCanonicalGuid -Value ([string]$policy.id) -Label "$role.policyId"
    $polVerdict = Test-AvdGraphAppManagementPolicy -Policy $policy
    if (-not $polVerdict.Passed) {
      Write-Step Fail "$role appManagementPolicy ($policyId)" -Detail ($polVerdict.Issues -join ' ') -Remediation 'Fix the policy restrictions or detach it and re-run Initialize.'
      continue
    }
    Save-AppCheckpoint -Store $store -TenantKey $targetTenantId -CloudKey $cloudCfg.Cloud -LoginHint $callerUpn -Role $role -DisplayName $displayName -Profiles $roleProfiles -ClientId $appClientId -AppObjectId $appObjId -SpId $spObjId -PolicyId $policyId -Path $resolvedConfigPath
    Write-Step Pass "$role appManagementPolicy" -Detail "Validated $policyId."
  }

  # Inspect existing grants BEFORE policy attach so we can emit a CRITICAL warning on fail-closed upgrade failure.
  $existingAllGrants = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection oauth2PermissionGrants -Filter "clientId eq '$spObjId'"))
  $allGrant = @($existingAllGrants | Where-Object { $_.consentType -eq 'AllPrincipals' -and $_.resourceId -eq $graphSpId }) | Select-Object -First 1

  $policyRefBody = @{ '@odata.id' = "$($cloudCfg.GraphEndpoint)/v1.0/policies/appManagementPolicies/$policyId" }
  $attachFailed = $false
  foreach ($targetObj in @(
      @{ Label = 'application'; Uri = "v1.0/applications/$appObjId/appManagementPolicies/`$ref"; Current = $existingAppPol }
      @{ Label = 'servicePrincipal'; Uri = "v1.0/servicePrincipals/$spObjId/appManagementPolicies/`$ref"; Current = $existingSpPol }
    )) {
    $cur = @($targetObj.Current | Where-Object { $_ })
    if ($cur.Count -eq 1 -and [string]$cur[0].id -eq $policyId) {
      Write-Step Pass "$role policy attached to $($targetObj.Label)" -Detail $policyId
      continue
    }
    if ($cur.Count -ge 1 -and [string]$cur[0].id -ne $policyId) {
      $attachFailed = $true
      Write-Step Fail "$role policy attach ($($targetObj.Label))" -Detail "Conflicting appManagementPolicy '$($cur[0].id)' already attached (Graph allows 1 policy per object)."
      continue
    }
    if ($PSCmdlet.ShouldProcess("$role $($targetObj.Label)", "Attach appManagementPolicy $policyId")) {
      try {
        Invoke-AvdGraphWithReplication -What "$role policy attach ($($targetObj.Label))" -Action {
          Invoke-AvdGraph -Method POST -Uri $targetObj.Uri -Body $policyRefBody | Out-Null
        }
        Write-Step Fixed "$role policy attached to $($targetObj.Label)" -Detail $policyId
      }
      catch {
        $attachFailed = $true
        Write-Step Fail "$role policy attach ($($targetObj.Label))" -Detail $_.Exception.Message
      }
    }
  }
  if ($attachFailed) {
    if ($allGrant) {
      Write-Host "  CRITICAL: appManagementPolicy attach failed on '$displayName' which ALREADY holds AllPrincipals grant '$($allGrant.id)'. Do NOT leave this app unprotected." -ForegroundColor Red
    }
    continue
  }

  # 4. Delegated oauth2PermissionGrants (AllPrincipals, clientId = spObjId).
  $haveScopes = if ($allGrant) { @(([string]$allGrant.scope -split ' ') | Where-Object { $_ }) } else { @() }
  $missingScopes = @($grantScopes | Where-Object { $_ -notin $haveScopes })
  $extraScopes = @($haveScopes | Where-Object { $_ -notin $grantScopes })
  $principalGrants = @($existingAllGrants | Where-Object { $_.consentType -eq 'Principal' -and $_.resourceId -eq $graphSpId })

  if ($extraScopes.Count -and -not $PruneScopes) {
    Write-Step Warn "$role extra granted scopes" -Detail "Kept existing extra scope(s): $($extraScopes -join ', ')." -Remediation 'Re-run with -PruneScopes to remove extra scopes.'
  }
  if ($principalGrants.Count -and -not $PruneScopes) {
    Write-Step Warn "$role Principal-scoped grants" -Detail "Found $($principalGrants.Count) legacy Principal-scoped Graph grant(s)." -Remediation 'Re-run with -PruneScopes to remove colliding Principal grants.'
  }
  if ($PruneScopes -and $principalGrants.Count) {
    foreach ($pg in $principalGrants) {
      if ($PSCmdlet.ShouldProcess("Principal grant $($pg.id)", "Remove colliding Principal grant ($role)")) {
        Invoke-AvdGraph -Method DELETE -Uri "v1.0/oauth2PermissionGrants/$(ConvertTo-AvdSafeGraphId -Value ([string]$pg.id) -Label 'grant.id')" | Out-Null
        Write-Step Fixed "$role Principal grant removed" -Detail "$($pg.id)"
      }
    }
  }

  $unlistedSignIn = @($signInScopes | Where-Object { -not $scopeIds.Contains($_) })
  $targetGrantScopes = if ($PruneScopes) { $grantScopes } else { @($haveScopes) + @($missingScopes) }
  $needsGrantUpdate = (-not $allGrant) -or ($missingScopes.Count -gt 0) -or ($PruneScopes -and $extraScopes.Count -gt 0)
  if (-not $needsGrantUpdate) {
    Write-Step Pass "$role admin consent (AllPrincipals)" -Detail "Covers $($grantScopes.Count) scope(s)."
  }
  elseif ($PSCmdlet.ShouldProcess($displayName, "Set AllPrincipals consent: $($targetGrantScopes -join ' ')")) {
    $effectiveGrantScopes = @($targetGrantScopes)
    try {
      if ($allGrant) {
        $gid = ConvertTo-AvdSafeGraphId -Value ([string]$allGrant.id) -Label 'grant.id'
        Invoke-AvdGraph -Method PATCH -Uri "v1.0/oauth2PermissionGrants/$gid" -Body @{ scope = ($effectiveGrantScopes -join ' ') } | Out-Null
      }
      else {
        Invoke-AvdGraphWithReplication -What "$role oauth2PermissionGrants" -Action {
          Invoke-AvdGraph -Method POST -Uri 'v1.0/oauth2PermissionGrants' -Body @{
            clientId    = $spObjId
            consentType = 'AllPrincipals'
            resourceId  = $graphSpId
            scope       = ($effectiveGrantScopes -join ' ')
          }
        } | Out-Null
      }
    }
    catch {
      if ($unlistedSignIn.Count -gt 0 -and "$_" -match '400|BadRequest|Invalid|scope') {
        $fallbackScopes = @($effectiveGrantScopes | Where-Object { $_ -notin $unlistedSignIn })
        if ($allGrant) {
          $gid = ConvertTo-AvdSafeGraphId -Value ([string]$allGrant.id) -Label 'grant.id'
          Invoke-AvdGraph -Method PATCH -Uri "v1.0/oauth2PermissionGrants/$gid" -Body @{ scope = ($fallbackScopes -join ' ') } | Out-Null
        }
        else {
          Invoke-AvdGraphWithReplication -What "$role oauth2PermissionGrants (OIDC fallback)" -Action {
            Invoke-AvdGraph -Method POST -Uri 'v1.0/oauth2PermissionGrants' -Body @{
              clientId    = $spObjId
              consentType = 'AllPrincipals'
              resourceId  = $graphSpId
              scope       = ($fallbackScopes -join ' ')
            }
          } | Out-Null
        }
        $effectiveGrantScopes = $fallbackScopes
        Write-Step Warn "$role unlisted OIDC scopes omitted from grant" -Detail "Retried without unlisted OIDC scope(s): $($unlistedSignIn -join ', ')"
      }
      else {
        throw
      }
    }
    Write-Step Fixed "$role admin consent (AllPrincipals)" -Detail "Scope set: $($effectiveGrantScopes -join ' ')"
  }

  # 5. Assign caller + optional -OperatorsGroup (appRoleId = default access GUID).
  $assignedIds = @(Get-ExistingRoleAssignmentList -SpId $spObjId | ForEach-Object { [string]$_.principalId })
  $principals = @(@{ id = $callerId; name = $callerUpn; kind = 'you' })
  if ($OperatorsGroup) {
    if (Test-AvdGuid $OperatorsGroup) {
      $gid = ConvertTo-AvdCanonicalGuid -Value $OperatorsGroup -Label 'OperatorsGroup'
      $g = try { Invoke-AvdGraph -Uri "v1.0/groups/$gid`?`$select=id,displayName" } catch { $null }
      if ($g) { $principals += @{ id = [string]$g.id; name = [string]$g.displayName; kind = 'group' } }
      else { Write-Step Warn "Operators group '$OperatorsGroup'" -Detail 'Not found; only you are assigned.' }
    }
    else {
      $gEsc = $OperatorsGroup.Replace("'", "''")
      $groups = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection groups -Filter "displayName eq '$gEsc'" -Select 'id,displayName'))
      if ($groups.Count -eq 1) {
        $principals += @{ id = [string]$groups[0].id; name = [string]$groups[0].displayName; kind = 'group' }
      }
      elseif ($groups.Count -gt 1) {
        Write-Step Fail "Operators group '$OperatorsGroup'" -Detail "$($groups.Count) groups share this displayName; refusing ambiguous assignment." -Remediation 'Pass -OperatorsGroup with the group object ID.'
        continue
      }
      else {
        Write-Step Warn "Operators group '$OperatorsGroup'" -Detail 'Not found; only you are assigned.' -Remediation 'Create the group or pass -OperatorsGroup and re-run.'
      }
    }
  }
  foreach ($principal in $principals) {
    $label = if ($principal.kind -eq 'you') { "$role assignment for $($principal.name)" } else { "$role assignment for group '$($principal.name)'" }
    if ($assignedIds -contains $principal.id) {
      Write-Step Pass $label
      continue
    }
    if (-not $PSCmdlet.ShouldProcess($principal.name, "Assign to $displayName")) { continue }
    try {
      Invoke-AvdGraphWithReplication -What "$role appRoleAssignedTo" -Action {
        Invoke-AvdGraph -Method POST -Uri "v1.0/servicePrincipals/$spObjId/appRoleAssignedTo" -Body @{
          principalId = $principal.id
          resourceId  = $spObjId
          appRoleId   = $defaultAccessRoleId
        }
      } | Out-Null
      Write-Step Fixed $label -Detail 'Assigned.'
    }
    catch {
      # Assigning a group to an app needs Microsoft Entra ID P1; report what Graph said (lesson 0012).
      $fixHint = if ($principal.kind -eq 'group') {
        'Assigning groups needs Microsoft Entra ID P1. Without it, assign each operator individually in Entra ID > Enterprise applications > Users and groups.'
      }
      else {
        'Assign yourself in Entra ID > Enterprise applications > Users and groups.'
      }
      Write-Step Fail $label -Detail $_.Exception.Message -Remediation $fixHint
    }
  }

  $createdClientIds[$role] = $appClientId
}

if ($SaveToProfile -and $createdClientIds.Count -and $PROFILE) {
  $rwCid = if ($createdClientIds.ContainsKey('rw')) { $createdClientIds['rw'] } else { '' }
  $roCid = if ($createdClientIds.ContainsKey('ro')) { $createdClientIds['ro'] } else { '' }
  if (Update-AvdProfileGraphClientId -ProfilePath $PROFILE -RwClientId $rwCid -RoClientId $roCid) {
    Write-Step Fixed 'PowerShell profile updated' -Detail "$PROFILE"
  }
  else {
    Write-Step Pass 'PowerShell profile already up to date' -Detail "$PROFILE"
  }
}

Write-Host ''
if ($script:failed) {
  Write-Host "== $($script:failed) step(s) failed. Fix them and re-run; partial IDs were checkpointed to $resolvedConfigPath." -ForegroundColor Red
  exit 1
}
Write-Host "== Done. Config saved to $resolvedConfigPath" -ForegroundColor Green
Write-Host "   Sticky bootstrap consent notice: delegated grants consented to Microsoft Graph Command Line Tools ($defaultGraphAppId) during this run persist in the tenant even after the Process session exits. Inspect/revoke them in Entra ID > Enterprise applications > Microsoft Graph Command Line Tools > Permissions if desired." -ForegroundColor Yellow
Write-Host '   Conditional Access note: CA policies target resources (for example, "All resources (formerly All cloud apps)"), not public client applications themselves. Verify CA policies targeting "All resources (formerly All cloud apps)" cover operator sign-ins; public clients cannot be added directly to a CA app inclusion list.' -ForegroundColor Yellow
Write-Host '   Connect next:' -ForegroundColor White
Write-Host '     ./scripts/ops/Connect-AvdLandingZone.ps1' -ForegroundColor White
if ($createdClientIds.ContainsKey('ro')) {
  Write-Host '     ./scripts/ops/Connect-AvdLandingZone.ps1 -ReadOnly' -ForegroundColor White
}
exit 0
