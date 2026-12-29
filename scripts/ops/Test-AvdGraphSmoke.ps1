#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
  Runs an offline-safe read-only smoke check or full isolated lifecycle smoke test
  against Microsoft Graph operator apps (decision 0016 v2).

.DESCRIPTION
  Verifies delegated Microsoft Graph operator sign-in and core Graph v1.0 endpoints using
  -ContextScope Process so cached CurrentUser tokens are never altered:

  - Mode ReadOnly (default): performs zero Entra/Graph writes. Connects with
    Connect-AvdGraph -Purpose SignIn -ContextScope Process and queries v1.0/organization,
    v1.0/me, caller directory roles, the Microsoft Graph first-party service principal,
    Conditional Access policies (warning on 403), and groups. When smoke apps
    (<AppPrefix>-rw / <AppPrefix>-ro) or configured operator apps exist, also verifies that
    oauth2PermissionGrants and appRoleAssignedTo IDs pass opaque Graph ID validation
    (^[A-Za-z0-9_-]{1,128}$ or ConvertTo-AvdSafeGraphId when present).

  - Mode Lifecycle: gated by SupportsShouldProcess (-WhatIf / -Confirm). Delegates to
    Initialize-AvdGraphApp.ps1 using isolated names (<AppPrefix>-rw, <AppPrefix>-ro) and an
    isolated ConfigPath (defaulting to a temporary file) to run Initialize (-Confirm:$false),
    Test plus opaque grant/assignment ID verification, and reverse teardown Remove
    (-Confirm:$false) in a guarded try/finally block.
    Live -Mode Lifecycle teardown against non-GUID opaque Graph IDs relies on
    Initialize-AvdGraphApp.ps1's ConvertTo-AvdSafeGraphId support.

.PARAMETER Mode
  Smoke test mode: ReadOnly (default, zero Graph/Entra writes) or Lifecycle (Initialize -> Test -> Remove).

.PARAMETER AppPrefix
  Isolated app name prefix for smoke apps (<AppPrefix>-rw and <AppPrefix>-ro). Default: 'avdlz-smoke'.
  Colliding names matching 'avd-opsbot' or 'avd-opsbot-ro' are rejected.

.PARAMETER Cloud
  Target cloud environment: commercial (default, or $env:AVD_CLOUD) or usgov (GCC High).

.PARAMETER AllowUntestedUsGov
  Required acknowledgment when targeting -Cloud usgov (GCC High). DoD L5 is out of scope.

.PARAMETER TenantId
  Optional explicit Entra tenant ID override. Defaults to active Az or Graph context when present.

.PARAMETER ClientId
  Optional explicit operator app client ID override for ReadOnly mode.

.PARAMETER ReadOnly
  In ReadOnly mode, connect through avd-opsbot-ro (-ContextScope Process). Fails closed if no RO client ID is configured.

.PARAMETER UseDefaultApp
  In ReadOnly mode, connect through Microsoft's shared default command-line app. Cannot be combined with -ReadOnly.

.PARAMETER Profiles
  Optional opt-in scope profiles from graph-delegated-scopes.json.

.PARAMETER ConfigPath
  Optional path to non-secret graph-apps.json state. In ReadOnly mode defaults via Get-AvdGraphConfigPath;
  in Lifecycle mode defaults to a unique temporary file under the system temp directory.

.PARAMETER SkipCleanup
  In Lifecycle mode, skip -Mode Remove teardown so <AppPrefix>-rw and <AppPrefix>-ro remain for inspection.
  When using an auto-generated temp ConfigPath, preserves the file and prints its path.

.PARAMETER DiscardLastCopy
  In Lifecycle mode cleanup, forward -DiscardLastCopy to Initialize-AvdGraphApp.ps1 -Mode Remove to permanently purge soft-deleted objects.

.EXAMPLE
  ./scripts/ops/Test-AvdGraphSmoke.ps1

.EXAMPLE
  ./scripts/ops/Test-AvdGraphSmoke.ps1 -Mode ReadOnly -ReadOnly

.EXAMPLE
  ./scripts/ops/Test-AvdGraphSmoke.ps1 -Mode Lifecycle -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
  [ValidateSet('ReadOnly', 'Lifecycle')]
  [string] $Mode = 'ReadOnly',

  [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{1,31}$')]
  [string] $AppPrefix = 'avdlz-smoke',

  [ValidateSet('commercial', 'usgov')]
  [string] $Cloud = $(if ($env:AVD_CLOUD -in @('commercial', 'usgov')) { $env:AVD_CLOUD } else { 'commercial' }),

  [switch] $AllowUntestedUsGov,
  [string] $TenantId,
  [string] $ClientId,
  [switch] $ReadOnly,
  [switch] $UseDefaultApp,

  [AllowEmptyCollection()]
  [ValidateSet('win365', 'conditionalAccess', 'kerberos', 'labUserAdmin', 'securityAudit')]
  [string[]] $Profiles = @(),

  [string] $ConfigPath,
  [switch] $SkipCleanup,
  [switch] $DiscardLastCopy
)

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot 'AvdLandingZone.psm1'
$resolvedModulePath = (Resolve-Path -LiteralPath $modulePath).Path
$loadedModule = Get-Module -Name AvdLandingZone
if (-not $loadedModule -or $loadedModule.Path -ne $resolvedModulePath) {
  Import-Module $resolvedModulePath -Force -ErrorAction Stop
}

if ($Cloud -eq 'usgov' -and -not $AllowUntestedUsGov) {
  throw 'Targeting -Cloud usgov (GCC High) requires -AllowUntestedUsGov. DoD L5 (USGovDoD) is out of scope in v1.'
}
if ($ReadOnly -and $UseDefaultApp) {
  throw '-UseDefaultApp cannot be combined with -ReadOnly. Provision avd-opsbot-ro with Initialize-AvdGraphApp.ps1 -Target ro.'
}
if ($AppPrefix -in @('avd-opsbot', 'avd-opsbot-ro') -or "$AppPrefix-rw" -in @('avd-opsbot', 'avd-opsbot-ro') -or "$AppPrefix-ro" -in @('avd-opsbot', 'avd-opsbot-ro')) {
  throw "AppPrefix '$AppPrefix' collides with production operator app names ('avd-opsbot' / 'avd-opsbot-ro'). Use an isolated prefix such as 'avdlz-smoke'."
}

if (-not (Get-Command Invoke-AvdSmokeInitScript -ErrorAction SilentlyContinue)) {
  function Invoke-AvdSmokeInitScript {
    [CmdletBinding()]
    param(
      [Parameter(Mandatory)][string] $ScriptPath,
      [Parameter(Mandatory)][hashtable] $Arguments
    )
    & $ScriptPath @Arguments
  }
}

function Test-AvdSmokeOpaqueId {
  param([string] $Value)
  if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
  $trimmed = $Value.Trim()
  if (Get-Command ConvertTo-AvdSafeGraphId -ErrorAction SilentlyContinue) {
    try {
      $null = ConvertTo-AvdSafeGraphId -Value $trimmed -Label 'graphId'
      return $true
    }
    catch {
      return $false
    }
  }
  return ($trimmed -match '^[A-Za-z0-9_-]{1,128}$')
}

function Test-AvdSmokeOpaqueIdsForSp {
  param(
    [Parameter(Mandatory)][string] $SpId,
    [Parameter(Mandatory)][string] $Label
  )
  $grants = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection oauth2PermissionGrants -Filter "clientId eq '$SpId'"))
  $badGrants = @($grants | Where-Object { -not (Test-AvdSmokeOpaqueId -Value ([string]$_.id)) } | ForEach-Object { [string]$_.id })
  if ($badGrants.Count) {
    Add-AvdCheckResult 'Microsoft Graph' "$Label oauth2PermissionGrants IDs" 'Fail' -Detail "Invalid grant ID(s): $($badGrants -join ', ')"
  }
  else {
    Add-AvdCheckResult 'Microsoft Graph' "$Label oauth2PermissionGrants IDs" 'Pass' -Detail "$($grants.Count) grant(s) validated"
  }

  $assignments = @(Invoke-AvdGraph -Uri "v1.0/servicePrincipals/$SpId/appRoleAssignedTo?`$select=id,principalId,principalDisplayName,principalType")
  $badAssignments = @($assignments | Where-Object { -not (Test-AvdSmokeOpaqueId -Value ([string]$_.id)) } | ForEach-Object { [string]$_.id })
  if ($badAssignments.Count) {
    Add-AvdCheckResult 'Microsoft Graph' "$Label appRoleAssignedTo IDs" 'Fail' -Detail "Invalid assignment ID(s): $($badAssignments -join ', ')"
  }
  else {
    Add-AvdCheckResult 'Microsoft Graph' "$Label appRoleAssignedTo IDs" 'Pass' -Detail "$($assignments.Count) assignment(s) validated"
  }
}

$activeProfiles = @($Profiles | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$resolvedTenantId = if (-not [string]::IsNullOrWhiteSpace($TenantId)) { $TenantId.Trim() } else { '' }
if (-not $resolvedTenantId -and (Get-Command Get-AzContext -ErrorAction SilentlyContinue)) {
  $azCtx = Get-AzContext
  if ($azCtx -and $azCtx.Tenant -and $azCtx.Tenant.Id) {
    $resolvedTenantId = [string]$azCtx.Tenant.Id
  }
}
if (-not $resolvedTenantId -and (Get-Command Get-MgContext -ErrorAction SilentlyContinue)) {
  $mgPreCtx = Get-MgContext
  if ($mgPreCtx -and $mgPreCtx.TenantId) {
    $resolvedTenantId = [string]$mgPreCtx.TenantId
  }
}

Clear-AvdCheckResult

# =====================================================================
# MODE: READONLY (zero Entra/Graph writes)
# =====================================================================
if ($Mode -eq 'ReadOnly') {
  Write-AvdSection "Microsoft Graph smoke check (ReadOnly, cloud=$Cloud)"
  $resolvedCfgPath = Get-AvdGraphConfigPath -ConfigPath $ConfigPath
  $resolvedRoCfg = $null

  if ($ReadOnly) {
    $hasExplicitRo = (-not [string]::IsNullOrWhiteSpace($ClientId)) -or (-not [string]::IsNullOrWhiteSpace($env:AVD_GRAPH_RO_CLIENT_ID))
    if (-not $hasExplicitRo -and -not $resolvedTenantId) {
      Add-AvdCheckResult 'Microsoft Graph' 'Resolve read-only operator app configuration' 'Fail' `
        -Detail 'Could not determine tenant ID for avd-opsbot-ro lookup and neither -ClientId nor $env:AVD_GRAPH_RO_CLIENT_ID is set.' `
        -Remediation 'Pass -TenantId <tenant-id>, sign in with Connect-AzAccount, or pass -ClientId <ro-client-id> / set $env:AVD_GRAPH_RO_CLIENT_ID.'
      $null = Write-AvdSummary
      exit 1
    }
    try {
      $cfgArgs = @{ ReadOnly = $true; ConfigPath = $resolvedCfgPath }
      if ($resolvedTenantId) { $cfgArgs.TenantId = $resolvedTenantId }
      if (-not [string]::IsNullOrWhiteSpace($ClientId)) { $cfgArgs.ClientId = $ClientId }
      if ($activeProfiles.Count) { $cfgArgs.Profiles = $activeProfiles }
      $resolvedRoCfg = Get-AvdGraphClientConfig @cfgArgs
    }
    catch {
      Add-AvdCheckResult 'Microsoft Graph' 'Resolve read-only operator app configuration' 'Fail' `
        -Detail $_.Exception.Message `
        -Remediation 'Pass -TenantId <tenant-id>, sign in with Connect-AzAccount, or pass -ClientId <ro-client-id> / set $env:AVD_GRAPH_RO_CLIENT_ID.'
      $null = Write-AvdSummary
      exit 1
    }
  }

  $connectArgs = @{
    Purpose      = 'SignIn'
    Cloud        = $Cloud
    ContextScope = 'Process'
  }
  if ($resolvedTenantId) { $connectArgs.TenantId = $resolvedTenantId }
  if (-not [string]::IsNullOrWhiteSpace($ClientId)) { $connectArgs.ClientId = $ClientId }
  if ($ReadOnly) { $connectArgs.ReadOnly = $true }
  if ($UseDefaultApp) { $connectArgs.UseDefaultApp = $true }
  if ($activeProfiles.Count) { $connectArgs.Profiles = $activeProfiles }
  if ($resolvedCfgPath) { $connectArgs.ConfigPath = $resolvedCfgPath }

  try {
    Connect-AvdGraph @connectArgs
  }
  catch {
    Add-AvdCheckResult 'Microsoft Graph' 'Connect to Microsoft Graph (Process scope)' 'Fail' `
      -Detail $_.Exception.Message `
      -Remediation 'Verify your operator app configuration and sign in again.'
    $null = Write-AvdSummary
    exit 1
  }

  $mgCtx = if (Get-Command Get-MgContext -ErrorAction SilentlyContinue) { Get-MgContext } else { $null }
  if ($mgCtx -and $mgCtx.PSObject.Properties['ContextScope'] -and $mgCtx.ContextScope -and $mgCtx.ContextScope -ne 'Process') {
    Add-AvdCheckResult 'Microsoft Graph' 'Verify Process ContextScope' 'Fail' -Detail "Expected ContextScope 'Process', got '$($mgCtx.ContextScope)'."
  }
  else {
    $cidDetail = if ($mgCtx -and $mgCtx.ClientId) { "ClientId=$($mgCtx.ClientId)" } elseif ($resolvedRoCfg -and $resolvedRoCfg.ClientId) { "ClientId=$($resolvedRoCfg.ClientId)" } else { 'ContextScope=Process' }
    Add-AvdCheckResult 'Microsoft Graph' 'Connect to Microsoft Graph (Process scope)' 'Pass' -Detail $cidDetail
  }

  try {
    $org = Invoke-AvdGraph -Uri 'v1.0/organization?$select=id,displayName' | Select-Object -First 1
    if ($org -and $org.id) {
      Add-AvdCheckResult 'Microsoft Graph' 'Read organization (v1.0/organization)' 'Pass' -Detail "$($org.displayName) ($($org.id))"
    }
    else {
      Add-AvdCheckResult 'Microsoft Graph' 'Read organization (v1.0/organization)' 'Fail' -Detail 'GET v1.0/organization returned no tenant.'
    }
  }
  catch {
    Add-AvdCheckResult 'Microsoft Graph' 'Read organization (v1.0/organization)' 'Fail' -Detail $_.Exception.Message
  }

  try {
    $me = Invoke-AvdGraph -Uri 'v1.0/me?$select=id,userPrincipalName'
    if ($me -and ($me.id -or $me.userPrincipalName)) {
      Add-AvdCheckResult 'Microsoft Graph' 'Read caller identity (v1.0/me)' 'Pass' -Detail "$($me.userPrincipalName)"
    }
    else {
      Add-AvdCheckResult 'Microsoft Graph' 'Read caller identity (v1.0/me)' 'Fail' -Detail 'GET v1.0/me returned no user object.'
    }
  }
  catch {
    Add-AvdCheckResult 'Microsoft Graph' 'Read caller identity (v1.0/me)' 'Fail' -Detail $_.Exception.Message
  }

  try {
    $dirRoles = @(Invoke-AvdGraph -Uri 'v1.0/me/memberOf/microsoft.graph.directoryRole?$select=displayName' | ForEach-Object { [string]$_.displayName } | Where-Object { $_ })
    Add-AvdCheckResult 'Microsoft Graph' 'Read caller directory roles' 'Pass' -Detail $(if ($dirRoles.Count) { $dirRoles -join ', ' } else { '0 active directory roles' })
  }
  catch {
    if ("$_" -match '403|Forbidden|Authorization_RequestDenied') {
      Add-AvdCheckResult 'Microsoft Graph' 'Read caller directory roles' 'Warn' -Detail $_.Exception.Message -Remediation 'Grant Directory.Read.All or RoleManagement.Read.Directory if directory role verification is needed.'
    }
    else {
      Add-AvdCheckResult 'Microsoft Graph' 'Read caller directory roles' 'Fail' -Detail $_.Exception.Message
    }
  }

  $graphAppId = '00000003-0000-0000-c000-000000000000'
  try {
    $graphSp = Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "appId eq '$graphAppId'" -Select 'id,appId,displayName,oauth2PermissionScopes') | Select-Object -First 1
    if ($graphSp -and $graphSp.id) {
      Add-AvdCheckResult 'Microsoft Graph' 'Read Microsoft Graph service principal' 'Pass' -Detail "id=$($graphSp.id)"
    }
    else {
      Add-AvdCheckResult 'Microsoft Graph' 'Read Microsoft Graph service principal' 'Fail' -Detail "No service principal returned for appId $graphAppId."
    }
  }
  catch {
    Add-AvdCheckResult 'Microsoft Graph' 'Read Microsoft Graph service principal' 'Fail' -Detail $_.Exception.Message
  }

  try {
    $caPolicies = @(Invoke-AvdGraph -Uri 'v1.0/identity/conditionalAccess/policies')
    Add-AvdCheckResult 'Microsoft Graph' 'Read Conditional Access policies' 'Pass' -Detail "$($caPolicies.Count) policy(ies)"
  }
  catch {
    if ("$_" -match '403|Forbidden|Authorization_RequestDenied') {
      Add-AvdCheckResult 'Microsoft Graph' 'Read Conditional Access policies' 'Warn' -Detail "Access denied (403): $($_.Exception.Message)" -Remediation 'Needs Policy.Read.All and Security Reader / Conditional Access Reader.'
    }
    else {
      Add-AvdCheckResult 'Microsoft Graph' 'Read Conditional Access policies' 'Fail' -Detail $_.Exception.Message
    }
  }

  try {
    $groups = @(Invoke-AvdGraph -Uri 'v1.0/groups?$select=id,displayName,securityEnabled&$top=5')
    Add-AvdCheckResult 'Microsoft Graph' 'Read groups (v1.0/groups)' 'Pass' -Detail "$($groups.Count) group(s)"
  }
  catch {
    Add-AvdCheckResult 'Microsoft Graph' 'Read groups (v1.0/groups)' 'Fail' -Detail $_.Exception.Message
  }

  # Inspect opaque oauth2PermissionGrants / appRoleAssignedTo IDs when smoke or configured operator SPs exist.
  $inspectedSpIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($candidateName in @("$AppPrefix-rw", "$AppPrefix-ro")) {
    try {
      $escaped = $candidateName.Replace("'", "''")
      $sps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "displayName eq '$escaped'" -Select 'id,appId,displayName'))
      foreach ($sp in $sps) {
        if ($sp -and $sp.id -and $inspectedSpIds.Add([string]$sp.id)) {
          Test-AvdSmokeOpaqueIdsForSp -SpId ([string]$sp.id) -Label ([string]$sp.displayName)
        }
      }
    }
    catch {
      if ("$_" -match '403|Forbidden|Authorization_RequestDenied') {
        Add-AvdCheckResult 'Microsoft Graph' "Inspect SP '$candidateName'" 'Warn' -Detail $_.Exception.Message
      }
      else {
        Add-AvdCheckResult 'Microsoft Graph' "Inspect SP '$candidateName'" 'Fail' -Detail $_.Exception.Message
      }
    }
  }

  $candidateClientIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  if (-not [string]::IsNullOrWhiteSpace($ClientId)) { [void]$candidateClientIds.Add($ClientId.Trim()) }
  if ($resolvedRoCfg -and $resolvedRoCfg.ClientId) { [void]$candidateClientIds.Add([string]$resolvedRoCfg.ClientId) }
  if ($mgCtx -and $mgCtx.ClientId) { [void]$candidateClientIds.Add([string]$mgCtx.ClientId) }
  foreach ($cid in $candidateClientIds) {
    if (-not (Test-AvdGuid -Value $cid)) { continue }
    try {
      $sps = @(Invoke-AvdGraph -Uri (Get-AvdGraphFilterUri -Collection servicePrincipals -Filter "appId eq '$cid'" -Select 'id,appId,displayName'))
      foreach ($sp in $sps) {
        if ($sp -and $sp.id -and $inspectedSpIds.Add([string]$sp.id)) {
          $label = if ($sp.displayName) { [string]$sp.displayName } else { $cid }
          Test-AvdSmokeOpaqueIdsForSp -SpId ([string]$sp.id) -Label $label
        }
      }
    }
    catch {
      if ("$_" -match '403|Forbidden|Authorization_RequestDenied') {
        Add-AvdCheckResult 'Microsoft Graph' "Inspect operator SP '$cid'" 'Warn' -Detail $_.Exception.Message
      }
      else {
        Add-AvdCheckResult 'Microsoft Graph' "Inspect operator SP '$cid'" 'Fail' -Detail $_.Exception.Message
      }
    }
  }

  if ($inspectedSpIds.Count -eq 0) {
    Add-AvdCheckResult 'Microsoft Graph' 'Opaque grant/assignment ID check' 'Skip' -Detail "No '$AppPrefix-rw'/'$AppPrefix-ro' or configured operator service principals found."
  }

  $summary = Write-AvdSummary
  if ($summary.Failed) { exit 1 }
  exit 0
}

# =====================================================================
# MODE: LIFECYCLE (Initialize -> Test -> Remove)
# =====================================================================
$rwAppName = "$AppPrefix-rw"
$roAppName = "$AppPrefix-ro"
Write-AvdSection "Microsoft Graph smoke test (Lifecycle, prefix=$AppPrefix, cloud=$Cloud)"

if (-not $PSCmdlet.ShouldProcess("Entra apps '$rwAppName' and '$roAppName'", 'Create, verify, and remove smoke test apps')) {
  Add-AvdCheckResult 'Lifecycle' 'Smoke test lifecycle' 'Skip' -Detail 'Skipped by ShouldProcess (-WhatIf or declined confirmation).'
  $null = Write-AvdSummary
  exit 0
}

$isTempConfig = [string]::IsNullOrWhiteSpace($ConfigPath)
$resolvedCfgPath = if ($isTempConfig) {
  Join-Path ([IO.Path]::GetTempPath()) "avdlz-graph-smoke-$([guid]::NewGuid().ToString('N')).json"
}
else {
  $ConfigPath
}

$initScriptPath = Join-Path $PSScriptRoot 'Initialize-AvdGraphApp.ps1'
$commonArgs = @{
  Cloud      = $Cloud
  RwAppName  = $rwAppName
  RoAppName  = $roAppName
  ConfigPath = $resolvedCfgPath
}
if ($AllowUntestedUsGov) { $commonArgs.AllowUntestedUsGov = $true }
if ($resolvedTenantId) { $commonArgs.TenantId = $resolvedTenantId }

$profileSwitches = @{}
foreach ($p in $activeProfiles) {
  switch ($p) {
    'win365' { $profileSwitches.IncludeWin365 = $true }
    'conditionalAccess' { $profileSwitches.IncludeConditionalAccess = $true }
    'kerberos' { $profileSwitches.IncludeKerberosSetup = $true }
    'labUserAdmin' { $profileSwitches.IncludeLabUserAdmin = $true }
    'securityAudit' { $profileSwitches.IncludeSecurityAudit = $true }
  }
}

$cfgExistedBefore = Test-Path -LiteralPath $resolvedCfgPath
$preRunCfgRaw = if ($cfgExistedBefore) {
  Get-Content -LiteralPath $resolvedCfgPath -Raw -Encoding utf8
}
else {
  $null
}

$initExecuted = $false
try {
  $initArgs = @{}
  foreach ($k in $commonArgs.Keys) { $initArgs[$k] = $commonArgs[$k] }
  foreach ($k in $profileSwitches.Keys) { $initArgs[$k] = $profileSwitches[$k] }
  $initArgs.Mode = 'Initialize'
  $initArgs.Target = 'all'
  $initArgs.Confirm = $false

  $global:LASTEXITCODE = 0
  $initExecuted = $true
  Invoke-AvdSmokeInitScript -ScriptPath $initScriptPath -Arguments $initArgs
  if ($LASTEXITCODE -ne 0) {
    throw "Initialize-AvdGraphApp.ps1 -Mode Initialize exited with code $LASTEXITCODE."
  }
  Add-AvdCheckResult 'Lifecycle' 'Initialize smoke apps' 'Pass' -Detail "Created/verified '$rwAppName' and '$roAppName'."

  $testArgs = @{}
  foreach ($k in $commonArgs.Keys) { $testArgs[$k] = $commonArgs[$k] }
  foreach ($k in $profileSwitches.Keys) { $testArgs[$k] = $profileSwitches[$k] }
  $testArgs.Mode = 'Test'
  $testArgs.Target = 'all'

  $global:LASTEXITCODE = 0
  Invoke-AvdSmokeInitScript -ScriptPath $initScriptPath -Arguments $testArgs
  if ($LASTEXITCODE -ne 0) {
    throw "Initialize-AvdGraphApp.ps1 -Mode Test exited with code $LASTEXITCODE."
  }
  Add-AvdCheckResult 'Lifecycle' 'Test smoke apps' 'Pass' -Detail "Verified '$rwAppName' and '$roAppName'."

  if ((Get-Command Get-MgContext -ErrorAction SilentlyContinue) -and (Get-MgContext) -and (Test-Path -LiteralPath $resolvedCfgPath)) {
    $cfgObj = Get-Content -LiteralPath $resolvedCfgPath -Raw -Encoding utf8 | ConvertFrom-Json -Depth 20
    if ($cfgObj -and $cfgObj.tenants) {
      foreach ($tProp in $cfgObj.tenants.PSObject.Properties) {
        $tVal = $tProp.Value
        foreach ($role in @('rw', 'ro')) {
          if ($tVal.PSObject.Properties[$role] -and $tVal.$role -and $tVal.$role.spId) {
            Test-AvdSmokeOpaqueIdsForSp -SpId ([string]$tVal.$role.spId) -Label "$AppPrefix-$role"
          }
        }
      }
    }
  }
}
catch {
  Add-AvdCheckResult 'Lifecycle' 'Smoke test lifecycle' 'Fail' -Detail $_.Exception.Message
}
finally {
  $hasCheckpoint = $false
  if ($initExecuted -and (Test-Path -LiteralPath $resolvedCfgPath)) {
    try {
      $currentCfgRaw = Get-Content -LiteralPath $resolvedCfgPath -Raw -Encoding utf8
      $cfgChangedThisRun = (-not $cfgExistedBefore) -or ($currentCfgRaw -ne $preRunCfgRaw)
      if ($cfgChangedThisRun) {
        $cfgObj = $currentCfgRaw | ConvertFrom-Json -Depth 20
        if ($cfgObj -and $cfgObj.tenants) {
          foreach ($tProp in $cfgObj.tenants.PSObject.Properties) {
            $tVal = $tProp.Value
            if (-not $tVal) { continue }
            foreach ($role in @('rw', 'ro')) {
              if (-not ($tVal.PSObject.Properties[$role] -and $tVal.$role)) { continue }
              $roleObj = $tVal.$role
              $expectedName = if ($role -eq 'ro') { $roAppName } else { $rwAppName }
              $hasDisplayName = ($roleObj.PSObject.Properties['displayName'] -and -not [string]::IsNullOrWhiteSpace([string]$roleObj.displayName))
              if ($hasDisplayName -and ([string]$roleObj.displayName -ne $expectedName)) { continue }
              if ($roleObj.PSObject.Properties['appObjectId'] -or $roleObj.PSObject.Properties['clientId']) {
                $hasCheckpoint = $true
                break
              }
            }
            if ($hasCheckpoint) { break }
          }
        }
      }
    }
    catch {
      $hasCheckpoint = $false
    }
  }

  if ($SkipCleanup) {
    if ($hasCheckpoint) {
      Add-AvdCheckResult 'Lifecycle' 'Remove smoke apps' 'Skip' -Detail "Skipped due to -SkipCleanup."
    }
    if ($isTempConfig -and (Test-Path -LiteralPath $resolvedCfgPath)) {
      Write-Host "  Preserved temporary smoke config for manual teardown: $resolvedCfgPath" -ForegroundColor Yellow
    }
  }
  else {
    if ($hasCheckpoint) {
      $removeArgs = @{}
      foreach ($k in $commonArgs.Keys) { $removeArgs[$k] = $commonArgs[$k] }
      $removeArgs.Mode = 'Remove'
      $removeArgs.Target = 'all'
      $removeArgs.Confirm = $false
      if ($DiscardLastCopy) { $removeArgs.DiscardLastCopy = $true }

      try {
        $global:LASTEXITCODE = 0
        Invoke-AvdSmokeInitScript -ScriptPath $initScriptPath -Arguments $removeArgs
        if ($LASTEXITCODE -ne 0) {
          Add-AvdCheckResult 'Lifecycle' 'Remove smoke apps' 'Fail' -Detail "Initialize-AvdGraphApp.ps1 -Mode Remove exited with code $LASTEXITCODE."
        }
        else {
          Add-AvdCheckResult 'Lifecycle' 'Remove smoke apps' 'Pass' -Detail "Removed '$rwAppName' and '$roAppName'."
        }
      }
      catch {
        Add-AvdCheckResult 'Lifecycle' 'Remove smoke apps' 'Fail' -Detail $_.Exception.Message
      }
    }
    if ($isTempConfig -and (Test-Path -LiteralPath $resolvedCfgPath)) {
      Remove-Item -LiteralPath $resolvedCfgPath -Force -ErrorAction SilentlyContinue
    }
  }
}

$summary = Write-AvdSummary
if ($summary.Failed) { exit 1 }
exit 0
