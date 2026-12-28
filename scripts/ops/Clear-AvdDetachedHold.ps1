#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Displays and clears a detached failure hold (hold-<Item>.json) once the root cause is fixed.

.DESCRIPTION
  Reads hold-<Item>.json from the guard approvals store, prints the batch/group failure reason and
  central log path, requires a non-empty -Reason, and removes the hold blob so the item can be
  included in a future batch build.

.PARAMETER Item
  Numeric queue item ID whose `hold-<Item>.json` record should be cleared.

.PARAMETER Reason
  Non-empty remediation note explaining why the failure hold is safe to clear.

.PARAMETER GuardSubscriptionId
  Guard subscription ID hosting the approvals store (defaults to `$env:AVD_GUARD_SUBSCRIPTION_ID`).

.PARAMETER SubscriptionId
  Fallback subscription ID used when `-GuardSubscriptionId` is omitted.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][ValidateRange(1, 999999)][int] $Item,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string] $Reason,
  [string] $GuardSubscriptionId = $env:AVD_GUARD_SUBSCRIPTION_ID,
  [string] $SubscriptionId
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Reason)) { throw '-Reason must explain what was fixed before clearing the hold.' }

Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force

$null = Initialize-AvdAzContext -SubscriptionId $SubscriptionId
$guardSubId = if ($GuardSubscriptionId) { $GuardSubscriptionId } else { throw 'Pass -GuardSubscriptionId or set AVD_GUARD_SUBSCRIPTION_ID.' }
$guardStore = Get-AvdGuardStoreName -SubscriptionId $guardSubId
$guardCtx = New-AzStorageContext -StorageAccountName $guardStore -UseConnectedAccount
$blobName = "hold-$Item.json"

$existing = Get-AzStorageBlob -Container 'approvals' -Blob $blobName -Context $guardCtx -ErrorAction SilentlyContinue
if (-not $existing) {
  Write-Host "No active hold found for item #$Item ($guardStore/approvals/$blobName)." -ForegroundColor DarkGray
  exit 0
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) "clear-hold-$Item.json"
try {
  $null = Get-AzStorageBlobContent -Container 'approvals' -Blob $blobName -Destination $tmp -Context $guardCtx -Force -ErrorAction Stop
  $hold = Get-Content -LiteralPath $tmp -Raw | ConvertFrom-Json -AsHashtable
  Write-Host "Hold for item #$Item ($($hold.batchId)/$($hold.group)) set at $($hold.heldAt):" -ForegroundColor Yellow
  Write-Host "  Reason : $($hold.reason)"
  Write-Host "  Log    : $($hold.logBlob)"
}
finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }

$null = Remove-AzStorageBlob -Container 'approvals' -Blob $blobName -Context $guardCtx -Force -ErrorAction Stop
Write-Host "Cleared hold for item #$Item. Recorded fix reason: $($Reason.Trim())" -ForegroundColor Green
exit 0
