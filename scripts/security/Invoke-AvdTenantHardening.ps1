#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
  Cross-plane Microsoft tenant and control-plane hardening audit, two-tier remediation, and rollback orchestrator.

.DESCRIPTION
  Evaluates Entra ID (ENTRA-01..16), Intune and Windows 365 (INTUNE-01..06), Microsoft 365
  (M365-01..07), and read-only Azure subscription posture (AZURE-01..06) against declarative plane
  baselines under planes/. Defaults to read-only audit mode with zero write scopes and a strict
  mutation choke point.

  Mutations require explicit -Apply (Tier A safe/additive changes) or -Apply -IncludeDisruptiveChanges
  (Tier B disruptive changes) alongside -ExpectedTenantId, and write immutable pre-change-snapshot.json,
  append-only apply-journal.jsonl, and apply-receipt.json artifacts outside unignored git paths.
  Outputs (scorecard.json, scorecard.md, manual-portal-checklist.md) are redacted by default.

.PARAMETER Domains
  One or more planes to evaluate: entra, intune, m365, azure. Defaults to all four domains.

.PARAMETER Posture
  Target hardening posture: standard (default) or itar-cui.

.PARAMETER Cloud
  Target cloud environment: commercial (default, or $env:AVD_CLOUD) or usgov.

.PARAMETER ControlIds
  Optional filter restricting evaluation/remediation to specific control IDs (for example ENTRA-08, INTUNE-01).
  Never bypasses -IncludeDisruptiveChanges for Tier B properties.

.PARAMETER Apply
  Enables Tier A safe/additive remediation. Requires -ExpectedTenantId and delegated user authentication.

.PARAMETER IncludeDisruptiveChanges
  Enables Tier B disruptive remediation when combined with -Apply.

.PARAMETER RollbackFromSnapshot
  Path to a pre-change-snapshot.json file to roll back changes with drift detection and unsafe-revert guards.

.PARAMETER ExpectedSnapshotSha256
  Expected SHA-256 hex digest of the snapshot file passed to -RollbackFromSnapshot.

.PARAMETER SnapshotPath
  Directory for pre-change snapshots, apply journals, and receipts. Defaults outside git working trees.

.PARAMETER OutputDir
  Directory for scorecard.json, scorecard.md, and manual-portal-checklist.md. Defaults outside git working trees.

.PARAMETER IncludeRawIdentifiers
  Disables identifier redaction in exported scorecards while still masking secrets and tokens.

.PARAMETER IncludeExoChecks
  Enables Exchange Online PowerShell checks (M365-04, M365-06, M365-07) using the active EXO session.

.PARAMETER IncludeTeamsChecks
  Enables Microsoft Teams PowerShell checks (M365-05) using the active Teams session.

.PARAMETER IncludeDnsChecks
  Enables cross-platform DNS checks (SPF/DMARC/DKIM) for M365-07 on verified tenant domains.

.PARAMETER BreakGlassUserIds
  Object IDs of cloud-only Member break-glass Global Administrators for ENTRA-13 CA exclusions.

.PARAMETER BreakGlassGroupId
  Object ID of a break-glass exclusion group whose transitive members are validated for ENTRA-13.

.PARAMETER AdminConsentReviewerGroupIds
  Object IDs of Entra groups designated as reviewers for ENTRA-10 admin consent request workflow.

.PARAMETER ExcludedAvdKerberosAppIds
  Application (client) IDs (appId) for Azure Files Entra Kerberos shares excluded from ENTRA-13 compliant-device CA.

.PARAMETER NoEntraKerberosShares
  Confirms the tenant has no Azure Files Entra Kerberos shares requiring exclusion in ENTRA-13.

.PARAMETER AllowedDomainGuidsForSyncApp
  Allowed domain GUIDs required before enabling SharePoint OneDrive sync app domain restriction in M365-01.

.PARAMETER HandoffPath
  Optional path to a m365-greenfield-handoff/v1 JSON contract file. Strictly read-only across audit, -WhatIf, and -Apply; surfaces UTCM monitor, drift, and snapshot job evidence into capabilities and control warnings without changing report schema or mutating tenant state.

.PARAMETER ExemptHoneyKeyVaultResourceIds
  Exact ARM resource IDs of canary/deception Key Vaults exempt from AZURE-05 drift findings.

.PARAMETER ExpectedTenantId
  Expected Entra tenant ID GUID. Mandatory for -Apply and -RollbackFromSnapshot.

.PARAMETER EntraTier
  Optional Entra ID license override (free, p1, p2) when /v1.0/subscribedSkus is unavailable or 403.

.PARAMETER M365Tier
  Optional Microsoft 365 license override (none, base, mdo_p1, mdo_p2) when /v1.0/subscribedSkus is unavailable or 403.

.PARAMETER SkipIntuneLicenseCheck
  Treats Intune licensing as present when /v1.0/subscribedSkus is unavailable or 403.

.PARAMETER IncludeWin365
  Enables INTUNE-06 Windows 365 checks alongside automatic CPC_* SKU detection.

.PARAMETER AllowUncoveredDevicesOverride
  Allows INTUNE-01 secureByDefault remediation even if uncovered devices or enabled compliant-device CA policies exist.

.PARAMETER AllowDisableUserConsentWithoutWorkflow
  Allows ENTRA-09 user consent disablement without ENTRA-10 admin consent workflow enabled.

.PARAMETER GraphInvoker
  Optional scriptblock ($Method, $Uri, $Body) overriding Microsoft Graph calls for offline testing.

.PARAMETER ArmInvoker
  Optional scriptblock ($Method, $Path, $Body) overriding ARM calls for offline testing.

.PARAMETER ExoInvoker
  Optional scriptblock ($Command, $Parameters) overriding Exchange Online cmdlets for offline testing.

.PARAMETER TeamsInvoker
  Optional scriptblock ($Command, $Parameters) overriding Microsoft Teams cmdlets for offline testing.

.PARAMETER DnsInvoker
  Optional scriptblock ($Name, $RecordType) overriding DNS resolution for offline testing.

.EXAMPLE
  ./scripts/security/Invoke-AvdTenantHardening.ps1
  Runs a read-only cross-plane audit across all four domains using the standard posture in commercial cloud.

.EXAMPLE
  ./scripts/security/Invoke-AvdTenantHardening.ps1 -Cloud usgov -Posture itar-cui -IncludeExoChecks -IncludeTeamsChecks -IncludeDnsChecks
  Runs an ITAR/CUI read-only audit in Azure US Government including Exchange Online, Teams, and DNS checks.

.EXAMPLE
  ./scripts/security/Invoke-AvdTenantHardening.ps1 -Apply -ExpectedTenantId '<tenant-id>' -AdminConsentReviewerGroupIds @('<group-id>') -BreakGlassUserIds @('<bg1>', '<bg2>') -NoEntraKerberosShares
  Applies safe Tier A hardening changes after verifying break-glass accounts and writing an immutable pre-change snapshot.

.EXAMPLE
  ./scripts/security/Invoke-AvdTenantHardening.ps1 -RollbackFromSnapshot '$env:LOCALAPPDATA\avdlz-hardening\<exec-id>\pre-change-snapshot.json' -ExpectedSnapshotSha256 '<sha256>' -ExpectedTenantId '<tenant-id>'
  Verifies snapshot hash and live state against the apply journal before rolling back changes.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
  [ValidateSet('entra', 'intune', 'm365', 'azure')][string[]] $Domains = @('entra', 'intune', 'm365', 'azure'),
  [ValidateSet('standard', 'itar-cui')][string] $Posture = 'standard',
  [ValidateSet('commercial', 'usgov')][string] $Cloud = $(if ($env:AVD_CLOUD -in @('commercial', 'usgov')) { $env:AVD_CLOUD } else { 'commercial' }),
  [string[]] $ControlIds = @(),
  [switch] $Apply,
  [switch] $IncludeDisruptiveChanges,
  [string] $RollbackFromSnapshot = '',
  [string] $ExpectedSnapshotSha256 = '',
  [string] $SnapshotPath = '',
  [string] $OutputDir = '',
  [switch] $IncludeRawIdentifiers,
  [switch] $IncludeExoChecks,
  [switch] $IncludeTeamsChecks,
  [switch] $IncludeDnsChecks,
  [string[]] $BreakGlassUserIds = @(),
  [string] $BreakGlassGroupId = '',
  [string[]] $AdminConsentReviewerGroupIds = @(),
  [string[]] $ExcludedAvdKerberosAppIds = @(),
  [switch] $NoEntraKerberosShares,
  [string[]] $AllowedDomainGuidsForSyncApp = @(),
  [string] $HandoffPath = '',
  [string[]] $ExemptHoneyKeyVaultResourceIds = @(),
  [string] $ExpectedTenantId = '',
  [ValidateSet('', 'free', 'p1', 'p2')][string] $EntraTier = '',
  [ValidateSet('', 'none', 'base', 'mdo_p1', 'mdo_p2')][string] $M365Tier = '',
  [switch] $SkipIntuneLicenseCheck,
  [switch] $IncludeWin365,
  [switch] $AllowUncoveredDevicesOverride,
  [switch] $AllowDisableUserConsentWithoutWorkflow,
  [scriptblock] $GraphInvoker = $null,
  [scriptblock] $ArmInvoker = $null,
  [scriptblock] $ExoInvoker = $null,
  [scriptblock] $TeamsInvoker = $null,
  [scriptblock] $DnsInvoker = $null
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '../ops/AvdLandingZone.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'AvdTenantHardening.psm1') -Force -ErrorAction Stop

if ($Apply -and $RollbackFromSnapshot) {
  throw 'Cannot combine -Apply and -RollbackFromSnapshot in the same invocation.'
}

$executionId = "hardening-$([datetime]::UtcNow.ToString('yyyyMMdd-HHmmss'))-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$mode = if ($RollbackFromSnapshot) {
  'rollback'
}
elseif ($Apply -and $WhatIfPreference) {
  'whatif'
}
elseif ($Apply) {
  'apply'
}
else {
  'audit'
}

$preflight = Test-TenantHardeningPreflight `
  -Cloud $Cloud `
  -Domains $Domains `
  -Mode $mode `
  -ExpectedTenantId $ExpectedTenantId `
  -OutputDir $OutputDir `
  -SnapshotPath $SnapshotPath `
  -IncludeExoChecks:$IncludeExoChecks `
  -IncludeTeamsChecks:$IncludeTeamsChecks `
  -GraphInvoker $GraphInvoker `
  -ExoInvoker $ExoInvoker `
  -TeamsInvoker $TeamsInvoker

$handoff = $null
if (-not [string]::IsNullOrWhiteSpace($HandoffPath)) {
  $handoff = Import-AvdGreenfieldHandoff `
    -HandoffPath $HandoffPath `
    -Cloud $Cloud `
    -Posture $Posture `
    -Mode $mode `
    -ExpectedTenantId $ExpectedTenantId `
    -GraphTenantId $preflight.TenantId
}

if ($mode -eq 'rollback') {
  if (-not $WhatIfPreference -and -not $PSCmdlet.ShouldProcess("Tenant '$ExpectedTenantId' snapshot '$RollbackFromSnapshot'", 'Roll back tenant hardening changes')) {
    Write-Host 'Rollback canceled by user confirmation.' -ForegroundColor Yellow
    return $null
  }
  $rb = Invoke-TenantHardeningRollback `
    -SnapshotFile $RollbackFromSnapshot `
    -ExpectedSnapshotSha256 $ExpectedSnapshotSha256 `
    -Preflight $preflight `
    -GraphInvoker $GraphInvoker `
    -ExoInvoker $ExoInvoker `
    -TeamsInvoker $TeamsInvoker `
    -WhatIf:$WhatIfPreference `
    -Confirm:$false
  Write-Host "Rollback complete: $($rb.Restored) restored, $($rb.Deleted) deleted, $($rb.Refused.Count) refused." -ForegroundColor Cyan
  return $rb
}

$baselines = Get-TenantHardeningBaseline
$capabilities = Resolve-TenantLicenseCapabilities `
  -Mode 'audit' `
  -GraphInvoker $GraphInvoker `
  -EntraTier $EntraTier `
  -M365Tier $M365Tier `
  -SkipIntuneLicenseCheck:$SkipIntuneLicenseCheck `
  -IncludeWin365:$IncludeWin365

$audit = Invoke-TenantHardeningAudit `
  -Domains $Domains `
  -Posture $Posture `
  -Cloud $Cloud `
  -ControlIds $ControlIds `
  -Preflight $preflight `
  -Capabilities $capabilities `
  -Baselines $baselines `
  -IncludeExoChecks:$IncludeExoChecks `
  -IncludeTeamsChecks:$IncludeTeamsChecks `
  -IncludeDnsChecks:$IncludeDnsChecks `
  -BreakGlassUserIds $BreakGlassUserIds `
  -BreakGlassGroupId $BreakGlassGroupId `
  -AdminConsentReviewerGroupIds $AdminConsentReviewerGroupIds `
  -ExcludedAvdKerberosAppIds $ExcludedAvdKerberosAppIds `
  -NoEntraKerberosShares:$NoEntraKerberosShares `
  -AllowedDomainGuidsForSyncApp $AllowedDomainGuidsForSyncApp `
  -ExemptHoneyKeyVaultResourceIds $ExemptHoneyKeyVaultResourceIds `
  -AllowUncoveredDevicesOverride:$AllowUncoveredDevicesOverride `
  -AllowDisableUserConsentWithoutWorkflow:$AllowDisableUserConsentWithoutWorkflow `
  -GraphInvoker $GraphInvoker `
  -ArmInvoker $ArmInvoker `
  -ExoInvoker $ExoInvoker `
  -TeamsInvoker $TeamsInvoker `
  -DnsInvoker $DnsInvoker `
  -Handoff $handoff

$applyResult = $null
if ($Apply) {
  if (-not $WhatIfPreference) {
    $tierLabel = if ($IncludeDisruptiveChanges) { 'Tier A + Tier B (disruptive)' } else { 'Tier A (safe/additive)' }
    if (-not $PSCmdlet.ShouldProcess("Tenant '$($preflight.TenantId)' ($($Domains -join ', '))", "Apply $tierLabel hardening changes")) {
      Write-Host 'Apply canceled by user confirmation.' -ForegroundColor Yellow
      return $null
    }
  }
  $applyResult = Invoke-TenantHardeningApply `
    -Domains $Domains `
    -Posture $Posture `
    -Cloud $Cloud `
    -ControlIds $ControlIds `
    -IncludeDisruptiveChanges:$IncludeDisruptiveChanges `
    -ExecutionId $executionId `
    -Preflight $preflight `
    -Capabilities $capabilities `
    -Baselines $baselines `
    -AuditResult $audit `
    -IncludeExoChecks:$IncludeExoChecks `
    -IncludeTeamsChecks:$IncludeTeamsChecks `
    -BreakGlassUserIds $BreakGlassUserIds `
    -BreakGlassGroupId $BreakGlassGroupId `
    -AdminConsentReviewerGroupIds $AdminConsentReviewerGroupIds `
    -ExcludedAvdKerberosAppIds $ExcludedAvdKerberosAppIds `
    -NoEntraKerberosShares:$NoEntraKerberosShares `
    -AllowedDomainGuidsForSyncApp $AllowedDomainGuidsForSyncApp `
    -AllowUncoveredDevicesOverride:$AllowUncoveredDevicesOverride `
    -AllowDisableUserConsentWithoutWorkflow:$AllowDisableUserConsentWithoutWorkflow `
    -GraphInvoker $GraphInvoker `
    -ExoInvoker $ExoInvoker `
    -TeamsInvoker $TeamsInvoker `
    -DnsInvoker $DnsInvoker `
    -WhatIf:$WhatIfPreference `
    -Confirm:$false
}

$artifacts = Export-TenantHardeningArtifacts `
  -OutputDir $preflight.OutputDir `
  -ExecutionId $executionId `
  -Mode $mode `
  -Cloud $Cloud `
  -Posture $Posture `
  -Preflight $preflight `
  -Capabilities $capabilities `
  -Controls $audit.Controls `
  -ExtraTerms $audit.ExtraTerms `
  -IncludeRawIdentifiers:$IncludeRawIdentifiers

Write-Host "Tenant hardening $mode completed ($($audit.Controls.Count) controls evaluated)." -ForegroundColor Green
Write-Host "Scorecard JSON: $($artifacts.ScorecardJsonPath)" -ForegroundColor Cyan
Write-Host "Scorecard Markdown: $($artifacts.ScorecardMarkdownPath)" -ForegroundColor Cyan
Write-Host "Manual Checklist: $($artifacts.ManualChecklistPath)" -ForegroundColor Cyan

return [pscustomobject]@{
  ExecutionId  = $executionId
  Mode         = $mode
  Cloud        = $Cloud
  Posture      = $Posture
  Preflight    = $preflight
  Capabilities = $capabilities
  Report       = $artifacts.Report
  Artifacts    = $artifacts
  ApplyResult  = $applyResult
}
