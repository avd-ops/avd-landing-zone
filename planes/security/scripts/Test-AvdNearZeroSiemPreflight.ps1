#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Runs Phase A near-zero SIEM preflight checks against live or injected estate state.
.DESCRIPTION
    Enforces:
      - C1: refuses enableSentinel = true when Defender portal or Sentinel Data Lake is already active.
      - C2: rejects any diagnostic setting on the cold-lake storage account targeting itself.
      - M1: verifies billing-account 5 GB/month PAYG Log Analytics headroom (drops recommended cap to 0.02 + warning if unverified).
      - M2: verifies all-types subscription Activity Log Alert count leaves headroom below 100 (default < 80).
#>
[CmdletBinding()]
param(
    [hashtable]$State,

    [switch]$EnableSentinel,

    [switch]$AttestDefenderPortalState,

    [double]$DailyQuotaGb = 0.05,

    [double]$EstimatedBurstGb = 0.25,

    [int]$PlannedActivityLogAlerts = 1,

    [int]$ActivityLogAlertCeiling = 80,

    [switch]$BlockOnUnverifiedBillingRead
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($null -eq $State) {
    throw 'Provide -State hashtable from live discovery or test fixture.'
}

foreach ($requiredKey in @('activityLogAlertCount', 'defenderPortalLinked', 'sentinelDataLakeAttached', 'lakeSelfLoggingDetected')) {
    if (-not $State.ContainsKey($requiredKey)) {
        throw "Required preflight state key missing: '$requiredKey'."
    }
}

$findings = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()

$defenderPortalLinked = if ($null -eq $State['defenderPortalLinked']) { $null } else { [bool]$State['defenderPortalLinked'] }
$sentinelDataLakeAttached = if ($null -eq $State['sentinelDataLakeAttached']) { $null } else { [bool]$State['sentinelDataLakeAttached'] }
if ($EnableSentinel) {
    if (-not $AttestDefenderPortalState) {
        $findings.Add('Refusing enableSentinel=true: operator -AttestDefenderPortalState confirmation is required before enabling Sentinel.')
    }
    if ($true -eq $defenderPortalLinked -or $true -eq $sentinelDataLakeAttached) {
        $findings.Add('Refusing enableSentinel=true: tenant Defender portal linkage or Sentinel Data Lake attachment is already active (offboarding Data Lake requires a support request).')
    }
    elseif ($null -eq $defenderPortalLinked -or $null -eq $sentinelDataLakeAttached) {
        $findings.Add('Refusing enableSentinel=true: Defender portal linkage or Sentinel Data Lake state is unknown.')
    }
}

$uncappedWorkspaces = if ($State.ContainsKey('uncappedWorkspaces') -and $null -ne $State['uncappedWorkspaces']) { [int]$State['uncappedWorkspaces'] } else { 0 }
if ($uncappedWorkspaces -gt 0) {
    $findings.Add("Detected $uncappedWorkspaces Log Analytics workspace(s) without a positive dailyQuotaGb cap.")
}

$billingReadOk = if ($State.ContainsKey('billingAccountReadAccess')) { [bool]$State.billingAccountReadAccess } else { $false }
$existingBillingGb = if ($State.ContainsKey('billingAccountExistingPaygGb') -and $null -ne $State.billingAccountExistingPaygGb) { [double]$State.billingAccountExistingPaygGb } else { 0.0 }
$projectedMonthlyGb = $existingBillingGb + ($DailyQuotaGb * 31.0) + $EstimatedBurstGb
$headroomStatus = 'ok'
$recommendedCapGb = $DailyQuotaGb

if (-not $billingReadOk) {
    $recommendedCapGb = [Math]::Min($DailyQuotaGb, 0.02)
    if ($BlockOnUnverifiedBillingRead) {
        $headroomStatus = 'exceeded'
        $findings.Add("Billing Account Reader access unavailable and -BlockOnUnverifiedBillingRead is set; lowering recommended dailyQuotaGb to $recommendedCapGb.")
    }
    else {
        $headroomStatus = 'warning-unverified-billing-read'
        $warnings.Add("Billing Account Reader access unavailable; lowering recommended dailyQuotaGb to $recommendedCapGb and requiring go batch budget sign-off.")
    }
}
elseif ($projectedMonthlyGb -gt 5.0) {
    $headroomStatus = 'exceeded'
    $findings.Add("Projected billing-account PAYG ingestion ($('{0:N2}' -f $projectedMonthlyGb) GB/mo) exceeds the 5.00 GB/mo free grant.")
}

if ($null -eq $State['activityLogAlertCount']) {
    throw "Required preflight state key 'activityLogAlertCount' cannot be null."
}
$alertCount = [int]$State['activityLogAlertCount']
$projectedAlerts = $alertCount + $PlannedActivityLogAlerts
if ($projectedAlerts -gt $ActivityLogAlertCeiling) {
    $findings.Add("Subscription Activity Log Alert count ($alertCount existing + $PlannedActivityLogAlerts planned including Service/Resource Health) exceeds preflight ceiling ($ActivityLogAlertCeiling of 100 hard limit).")
}

if ($null -eq $State['lakeSelfLoggingDetected']) {
    throw "Required preflight state key 'lakeSelfLoggingDetected' cannot be null."
}
$lakeSelfLogging = [bool]$State['lakeSelfLoggingDetected']
if ($lakeSelfLogging) {
    $findings.Add('Cold-lake storage account has a self-targeting diagnostic setting (StorageRead/Write/Delete -> self), risking a $0.25/GB Platform Logs Data Processed loop.')
}

$budgetConfigured = if ($State.ContainsKey('budgetConfigured')) { [bool]$State.budgetConfigured } else { $false }
if (-not $budgetConfigured) {
    $warnings.Add('Subscription Cost Management budget with action group is not configured.')
}

return [ordered]@{
    passed                        = ($findings.Count -eq 0)
    findings                      = @($findings)
    warnings                      = @($warnings)
    billingAccountHeadroomStatus  = $headroomStatus
    recommendedDailyQuotaGb       = $recommendedCapGb
    projectedBillingAccountGb     = [Math]::Round($projectedMonthlyGb, 3)
    activityLogAlertCount         = $alertCount
    activityLogAlertPreflightOk   = ($projectedAlerts -le $ActivityLogAlertCeiling)
    uncappedWorkspaces            = $uncappedWorkspaces
    defenderPortalLinked          = $defenderPortalLinked
    sentinelDataLakeAttached      = $sentinelDataLakeAttached
    lakeSelfLoggingDetected       = $lakeSelfLogging
}
