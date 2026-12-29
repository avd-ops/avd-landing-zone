#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
  Signs in to Microsoft Graph once for the session using avd-opsbot (RW) or avd-opsbot-ro (RO),
  verifying the sign-in with a real Graph request (decision 0016 v2).

.DESCRIPTION
  Connects to Microsoft Graph using the delegated operator app resolved from:
  -UseDefaultApp (RW only) > -ClientId > $env:AVD_GRAPH_CLIENT_ID / $env:AVD_GRAPH_RO_CLIENT_ID
  > graph-apps.json[tenantId] > Microsoft's default app (RW only; -ReadOnly fails closed).

  Supports commercial and GCC High (usgov with -AllowUntestedUsGov). DoD L5 is out of scope.
  Run ./scripts/ops/Initialize-AvdGraphApp.ps1 once per tenant to provision the operator apps.

.PARAMETER ClientId
  Explicit operator app client ID (canonical GUID). Overrides env vars and graph-apps.json.

.PARAMETER SubscriptionId
  Optional Azure subscription ID to select before reading the active tenant context.

.PARAMETER Cloud
  Target cloud environment: commercial (default, or $env:AVD_CLOUD) or usgov (GCC High).

.PARAMETER AllowUntestedUsGov
  Required acknowledgment when targeting -Cloud usgov (GCC High). DoD L5 is out of scope.

.PARAMETER ReadOnly
  Connect through the read-only operator app (avd-opsbot-ro). Defaults -ContextScope to Process and fails closed if no RO client ID is configured.

.PARAMETER UseDefaultApp
  Explicitly connect through Microsoft's shared default app (14d82eec-204b-4c2f-b7e8-296a70dab67e) without falling through to graph-apps.json. Refused with -ReadOnly.

.PARAMETER TenantId
  Optional explicit Entra tenant ID override (otherwise derived from Get-AzContext).

.PARAMETER ContextScope
  Microsoft Graph SDK token/context scope: CurrentUser (default for RW) or Process (default for -ReadOnly).

.PARAMETER Profiles
  Optional opt-in scope profiles from graph-delegated-scopes.json. Defaults to profiles recorded for this tenant in graph-apps.json.

.PARAMETER ConfigPath
  Path to non-secret graph-apps.json state. Defaults to ~/clouddrive/.avd-ops/graph-apps.json if Cloud Shell storage is mounted, else ~/.avd-ops/graph-apps.json.

.EXAMPLE
  ./scripts/ops/Connect-AvdLandingZone.ps1

.EXAMPLE
  ./scripts/ops/Connect-AvdLandingZone.ps1 -ReadOnly
#>
[CmdletBinding()]
param(
  [string] $ClientId,
  [string] $SubscriptionId,
  [ValidateSet('commercial', 'usgov')][string] $Cloud = $(if ($env:AVD_CLOUD -in @('commercial', 'usgov')) { $env:AVD_CLOUD } else { 'commercial' }),
  [switch] $AllowUntestedUsGov,
  [switch] $ReadOnly,
  [switch] $UseDefaultApp,
  [string] $TenantId,
  [ValidateSet('', 'CurrentUser', 'Process')][string] $ContextScope = '',
  [AllowEmptyCollection()][ValidateSet('win365', 'conditionalAccess', 'kerberos', 'labUserAdmin', 'securityAudit')][string[]] $Profiles = @(),
  [string] $ConfigPath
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

if ($Cloud -eq 'usgov' -and -not $AllowUntestedUsGov) {
  throw 'Targeting -Cloud usgov (GCC High) requires -AllowUntestedUsGov. DoD L5 (USGovDoD) is out of scope in v1.'
}
if ($ReadOnly -and $UseDefaultApp) {
  throw '-UseDefaultApp cannot be combined with -ReadOnly. Provision avd-opsbot-ro with Initialize-AvdGraphApp.ps1 -Target ro.'
}

$env:AVD_CLOUD = $Cloud
$azCtx = Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Cloud $Cloud
Clear-AvdCheckResult

$resolvedTenantId = if (-not [string]::IsNullOrWhiteSpace($TenantId)) { $TenantId } else { [string]$azCtx.Tenant.Id }
$resolvedConfigPath = Get-AvdGraphConfigPath -ConfigPath $ConfigPath
$nonEmptyProfiles = @($Profiles | Where-Object { $_ })
$cfgParams = @{
  TenantId      = $resolvedTenantId
  ClientId      = $ClientId
  ReadOnly      = $ReadOnly.IsPresent
  UseDefaultApp = $UseDefaultApp.IsPresent
  ContextScope  = $ContextScope
  ConfigPath    = $resolvedConfigPath
}
if ($nonEmptyProfiles.Count -gt 0) { $cfgParams.Profiles = $nonEmptyProfiles }
$cfg = Get-AvdGraphClientConfig @cfgParams

if ($ClientId -and -not $UseDefaultApp) {
  if ($ReadOnly) { $env:AVD_GRAPH_RO_CLIENT_ID = $cfg.ClientId }
  else { $env:AVD_GRAPH_CLIENT_ID = $cfg.ClientId }
}

Write-AvdSection 'Microsoft Graph'
$deviceLoginUrl = if ($Cloud -eq 'usgov') { 'https://microsoft.com/deviceloginus' } else { 'https://microsoft.com/devicelogin' }
try {
  $cfgNonEmptyProfiles = @($cfg.Profiles | Where-Object { $_ })
  $connectParams = @{
    Purpose       = 'SignIn'
    Cloud         = $Cloud
    ClientId      = $ClientId
    ReadOnly      = $ReadOnly.IsPresent
    UseDefaultApp = $UseDefaultApp.IsPresent
    TenantId      = $resolvedTenantId
    ContextScope  = $cfg.ContextScope
    ConfigPath    = $resolvedConfigPath
  }
  if ($cfgNonEmptyProfiles.Count -gt 0) { $connectParams.Profiles = $cfgNonEmptyProfiles }
  Connect-AvdGraph @connectParams
}
catch {
  Add-AvdCheckResult 'Microsoft Graph' 'Signed in to Microsoft Graph' 'Fail' -Detail $_.Exception.Message -Remediation "Run this again; the device code lasts 120 seconds. Open $deviceLoginUrl first."
  $null = Write-AvdSummary
  exit 1
}

# A sign-in is only trusted after a real request (lesson 0007).
$ctx = Get-MgContext
$null = Assert-AvdCloudEnvironment -Cloud $Cloud -AzContext $azCtx -MgContext $ctx
$roleLabel = if ($ReadOnly) { 'avd-opsbot-ro' } else { 'avd-opsbot' }
$app = if ($ctx.ClientId -and $cfg.ClientId -and $ctx.ClientId -eq $cfg.ClientId) { "the $roleLabel app ($($ctx.ClientId), source=$($cfg.Source))" }
elseif ($ctx.ClientId -eq '14d82eec-204b-4c2f-b7e8-296a70dab67e') { "Microsoft's default app (Microsoft Graph Command Line Tools)" }
else { "app $($ctx.ClientId)" }
try {
  $me = Invoke-AvdGraph -Uri 'v1.0/me?$select=id,userPrincipalName'
  Add-AvdCheckResult 'Microsoft Graph' "Signed in as $($me.userPrincipalName)" 'Pass' -Detail "Through $app (ContextScope=$($cfg.ContextScope))."
}
catch {
  Add-AvdCheckResult 'Microsoft Graph' 'Signed in to Microsoft Graph' 'Fail' -Detail "GET v1.0/me failed: $($_.Exception.Message)" -Remediation 'Sign in as a user (not a service principal): Disconnect-MgGraph, then run this again.'
}
# The token can come back with fewer scopes than asked for when consent is incomplete.
$expectedScopes = if (@($cfg.Profiles | Where-Object { $_ }).Count) {
  @(Get-AvdGraphScope -Purpose SignIn -ReadOnly:$ReadOnly -Profiles @($cfg.Profiles | Where-Object { $_ }))
}
else {
  @(Get-AvdGraphScope -Purpose SignIn -ReadOnly:$ReadOnly)
}
$missing = @($expectedScopes | Where-Object { $_ -notin @($ctx.Scopes) })
if ($missing.Count) {
  Add-AvdCheckResult 'Microsoft Graph' 'The sign-in has every requested scope' 'Warn' -Detail "Missing: $($missing -join ', ')" -Remediation 'Run scripts/ops/Initialize-AvdGraphApp.ps1 again as an administrator to grant consent, then Disconnect-MgGraph and sign in again.'
}
else {
  Add-AvdCheckResult 'Microsoft Graph' 'The sign-in has every requested scope' 'Pass'
}
Test-AvdSignInMatch

$summary = Write-AvdSummary
if ($summary.Failed) { exit 1 }
exit 0
