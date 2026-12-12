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

    [double]$DailyQuotaGb = 0.05,

    [double]$EstimatedBurstGb = 0.25,

    [int]$ActivityLogAlertCeiling = 80
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($null -eq $State) {
    throw 'Provide -State hashtable from live discovery or test fixture.'
}

$findings = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()

$defenderPortalLinked = if ($State.ContainsKey('defenderPortalLinked')) { [bool]$State['defenderPortalLinked'] } else { $false }
$sentinelDataLakeAttached = if ($State.ContainsKey('sentinelDataLakeAttached')) { [bool]$State['sentinelDataLakeAttached'] } else { $false }
if ($EnableSentinel -and ($defenderPortalLinked -or $sentinelDataLakeAttached)) {
    $findings.Add('Refusing enableSentinel=true: tenant Defender portal linkage or Sentinel Data Lake attachment is already active (offboarding Data Lake requires a support request).')
}

$billingReadOk = if ($State.ContainsKey('billingAccountReadAccess')) { [bool]$State.billingAccountReadAccess } else { $false }
$existingBillingGb = if ($State.ContainsKey('billingAccountExistingPaygGb') -and $null -ne $State.billingAccountExistingPaygGb) { [double]$State.billingAccountExistingPaygGb } else { 0.0 }
$projectedMonthlyGb = $existingBillingGb + ($DailyQuotaGb * 31.0) + $EstimatedBurstGb
$headroomStatus = 'ok'
$recommendedCapGb = $DailyQuotaGb

if (-not $billingReadOk) {
    $headroomStatus = 'warning-unverified-billing-read'
    $recommendedCapGb = [Math]::Min($DailyQuotaGb, 0.02)
    $warnings.Add("Billing Account Reader access unavailable; lowering recommended dailyQuotaGb to $recommendedCapGb and requiring go batch budget sign-off.")
}
elseif ($projectedMonthlyGb -gt 5.0) {
    $headroomStatus = 'exceeded'
    $findings.Add("Projected billing-account PAYG ingestion ($('{0:N2}' -f $projectedMonthlyGb) GB/mo) exceeds the 5.00 GB/mo free grant.")
}

$alertCount = if ($State.ContainsKey('activityLogAlertCount') -and $null -ne $State.activityLogAlertCount) { [int]$State.activityLogAlertCount } else { 0 }
if ($alertCount -ge $ActivityLogAlertCeiling) {
    $findings.Add("Subscription Activity Log Alert count ($alertCount including Service/Resource Health) meets or exceeds preflight ceiling ($ActivityLogAlertCeiling of 100 hard limit).")
}

$lakeSelfLogging = if ($State.ContainsKey('lakeSelfLoggingDetected')) { [bool]$State['lakeSelfLoggingDetected'] } else { $false }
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
    activityLogAlertPreflightOk   = ($alertCount -lt $ActivityLogAlertCeiling)
    defenderPortalLinked          = $defenderPortalLinked
    sentinelDataLakeAttached      = $sentinelDataLakeAttached
    lakeSelfLoggingDetected       = $lakeSelfLogging
}
