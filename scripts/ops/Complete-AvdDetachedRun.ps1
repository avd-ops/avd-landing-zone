#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Collects logs/results from a finished detached ACI runner, verifies hashes, cleans up, and sets holds on failure.

.DESCRIPTION
  Waits/checks for terminal container status, reconciles open spend runs and stale Entra host devices,
  reads back and verifies SHA-256 of detached runner logs (falling back to ACI console logs before
  cleanup so the last copy is never deleted), strictly validates results-<Group>.json, sets
  hold-<item>.json in guard approvals on non-success/missing results, publishes queue results when
  requested, and deletes rg-avdlz-runner-* and disarms Layer 4 only after verified log persistence.

.PARAMETER BatchId
  Batch ID (`bYYYYMMDD-HHMM` or `bYYYYMMDD-<alnum>`) for the detached run to collect.

.PARAMETER BatchPath
  Path to an explicit `batch.json` file instead of resolving by `-BatchId`.

.PARAMETER Group
  Batch group ID (for example `G1`).

.PARAMETER SubscriptionId
  Target sandbox subscription ID.

.PARAMETER RunStoreSubscriptionId
  Central run store subscription ID when separated from `-SubscriptionId`.

.PARAMETER GuardSubscriptionId
  Guard subscription ID hosting the approvals store and `aa-avdlz-guard`.

.PARAMETER RecordsPath
  Local records cache directory.

.PARAMETER PrivateRepo
  Private companion repository (`owner/repo`) used when `-PublishResult` is passed.

.PARAMETER PublishResult
  Publish finished group results to the private queue and initiating repo issues.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, ParameterSetName = 'Id')][ValidatePattern('^b\d{8}-(?:\d{4}|[a-z0-9]{2,8})$')][string] $BatchId,
  [Parameter(Mandatory, ParameterSetName = 'Path')][string] $BatchPath,
  [Parameter(Mandatory)][ValidatePattern('^G\d+$')][string] $Group,
  [string] $SubscriptionId,
  [string] $RunStoreSubscriptionId = $env:AVD_RUNSTORE_SUBSCRIPTION_ID,
  [string] $GuardSubscriptionId = $env:AVD_GUARD_SUBSCRIPTION_ID,
  [string] $RecordsPath,
  [string] $PrivateRepo = $env:AVD_PRIVATE_REPO,
  [switch] $PublishResult
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSpend.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSandboxBatch.psm1') -Force
if (-not $RecordsPath) { $RecordsPath = Get-AvdRecordsDefaultPath }

$ctx = Initialize-AvdAzContext -SubscriptionId $SubscriptionId
$subId = $ctx.Subscription.Id
$initStoreSub = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
$null = Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $initStoreSub
if ($PSCmdlet.ParameterSetName -eq 'Id') {
  $BatchPath = Get-ChildItem -Path (Join-Path $RecordsPath 'queue') -Recurse -Filter 'batch.json' -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq $BatchId } | Select-Object -First 1 -ExpandProperty FullName
  if (-not $BatchPath) { throw "No batch $BatchId in $RecordsPath." }
}
$batchDir = Split-Path $BatchPath
$batch = Get-Content -LiteralPath $BatchPath -Raw | ConvertFrom-Json -Depth 30 -AsHashtable
$g = @($batch.groups | Where-Object { $_.id -eq $Group }) | Select-Object -First 1
if (-not $g) { throw "Batch $($batch.batchId) has no group $Group." }

$storeSubId = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
$guardSubId = $GuardSubscriptionId
$runStore = Get-AvdRunStoreName -SubscriptionId $storeSubId
$guardStore = if ($guardSubId) { Get-AvdGuardStoreName -SubscriptionId $guardSubId } else { '' }
$runCtx = New-AzStorageContext -StorageAccountName $runStore -UseConnectedAccount
$guardCtx = if ($guardStore) { New-AzStorageContext -StorageAccountName $guardStore -UseConnectedAccount } else { $null }

$runnerRg = ("rg-avdlz-runner-$($batch.batchId)-$Group").ToLowerInvariant()
$cgName = ("aci-avdlz-runner-$($batch.batchId)-$Group").ToLowerInvariant()
$cg = Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourceGroups/$runnerRg/providers/Microsoft.ContainerInstance/containerGroups/$($cgName)?api-version=2023-05-01" -AllowNotFound
$cgState = if ($cg -and $cg.properties.instanceView) { "$($cg.properties.instanceView.state)" } elseif ($cg) { "$($cg.properties.provisioningState)" } else { 'Gone' }
if ($cgState -eq 'Running') {
  Write-Host "Container $runnerRg/$cgName is still Running; nothing collected or deleted." -ForegroundColor Yellow
  exit 1
}

# Verify/persist container log before deleting runner RG (never delete the last copy).
$logBlob = "queue/$($batch.batchId)/$Group/runner.log"
$manifestBlob = "queue/$($batch.batchId)/$Group/runner-$Group.manifest.json"
$manifest = $null
$mTmp = Join-Path ([IO.Path]::GetTempPath()) "manifest-$($batch.batchId)-$Group.json"
$lTmp = Join-Path ([IO.Path]::GetTempPath()) "runner-back-$($batch.batchId)-$Group.log"
try {
  $null = Get-AzStorageBlobContent -Container 'detached-logs' -Blob $manifestBlob -Destination $mTmp -Context $runCtx -Force -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $mTmp) { $manifest = Get-Content -LiteralPath $mTmp -Raw | ConvertFrom-Json -Depth 10 -AsHashtable }
  $logVerified = $false
  if ($manifest -and $manifest.logSha256) {
    $null = Get-AzStorageBlobContent -Container 'detached-logs' -Blob $logBlob -Destination $lTmp -Context $runCtx -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $lTmp) {
      $actualSha = (Get-FileHash -LiteralPath $lTmp -Algorithm SHA256).Hash.ToLowerInvariant()
      if ($actualSha -eq "$($manifest.logSha256)".ToLowerInvariant()) { $logVerified = $true }
    }
  }
  if (-not $logVerified -and $cg) {
    $logsResp = Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourceGroups/$runnerRg/providers/Microsoft.ContainerInstance/containerGroups/$cgName/containers/runner/logs?tail=2000&api-version=2023-05-01" -AllowNotFound
    $fallbackText = if ($logsResp -and $logsResp.content) { Hide-AvdSpendId "$($logsResp.content)" } else { 'No container logs returned from ACI fallback.' }
    $fallbackText | Set-Content -LiteralPath $lTmp -Encoding utf8NoBOM
    $fbSha = (Get-FileHash -LiteralPath $lTmp -Algorithm SHA256).Hash.ToLowerInvariant()
    $null = Set-AzStorageBlobContent -File $lTmp -Container 'detached-logs' -Blob $logBlob -Context $runCtx -Force -ErrorAction Stop
    Remove-Item -LiteralPath $lTmp -ErrorAction SilentlyContinue
    $null = Get-AzStorageBlobContent -Container 'detached-logs' -Blob $logBlob -Destination $lTmp -Context $runCtx -Force -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $lTmp -Algorithm SHA256).Hash.ToLowerInvariant() -ne $fbSha) {
      throw "Failed read-back SHA-256 verification on fallback log $logBlob."
    }
    $logVerified = $true
  }
  if ($cg -and -not $logVerified) {
    throw "Refusing to delete $runnerRg because container log read-back verification failed."
  }
}
finally { Remove-Item -LiteralPath $mTmp, $lTmp -ErrorAction SilentlyContinue }

# Reconcile open/leftovers spend run for this sandbox if needed.
$openRun = @(Get-AvdSpendRun -RecordsPath $RecordsPath -Sandbox $g.sandbox | Where-Object { $_.status -in 'open', 'leftovers' })
if ($openRun.Count) {
  $global:LASTEXITCODE = 0
  & (Join-Path $PSScriptRoot 'Stop-AvdSpendRun.ps1') -Sandbox $g.sandbox -SubscriptionId $subId -RunStoreSubscriptionId $storeSubId -ExcludeResourceGroup @($runnerRg) -RecordsPath $RecordsPath | Out-Host
}

# Delete ephemeral runner RG and disarm Layer 4 + Layer 3 now that log is verified in central run store.
$null = Invoke-AvdSpendArm -Method DELETE -Path "/subscriptions/$subId/resourceGroups/$($runnerRg)?api-version=2024-03-01" -AllowNotFound
if ($guardSubId) {
  $guardAa = "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.Automation/automationAccounts/aa-avdlz-guard"
  $schedName = "guard-$($batch.batchId)-$Group"
  $jsList = @(Invoke-AvdSpendArm -Path "$guardAa/jobSchedules?api-version=2023-11-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ -and $_.properties.schedule.name -eq $schedName })
  foreach ($js in $jsList) { $null = Invoke-AvdSpendArm -Method DELETE -Path "$guardAa/jobSchedules/$($js.properties.jobScheduleId)?api-version=2023-11-01" -AllowNotFound }
  $null = Invoke-AvdSpendArm -Method DELETE -Path "$guardAa/schedules/$($schedName)?api-version=2023-11-01" -AllowNotFound
}
if ($storeSubId) {
  $runsAa = "/subscriptions/$storeSubId/resourceGroups/avdlz-runs-rg/providers/Microsoft.Automation/automationAccounts/aa-avdlz-runs"
  $dlSchedName = "deadline-$($batch.batchId)-$Group"
  $dlJsList = @(Invoke-AvdSpendArm -Path "$runsAa/jobSchedules?api-version=2023-11-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ -and $_.properties.schedule.name -eq $dlSchedName })
  foreach ($js in $dlJsList) { $null = Invoke-AvdSpendArm -Method DELETE -Path "$runsAa/jobSchedules/$($js.properties.jobScheduleId)?api-version=2023-11-01" -AllowNotFound }
  $null = Invoke-AvdSpendArm -Method DELETE -Path "$runsAa/schedules/$($dlSchedName)?api-version=2023-11-01" -AllowNotFound
}

# Validate results-<Group>.json strictly before acting on it or publishing.
$resultsPath = Join-Path $batchDir "results-$Group.json"
$results = if (Test-Path -LiteralPath $resultsPath) { Get-Content -LiteralPath $resultsPath -Raw | ConvertFrom-Json -Depth 15 -AsHashtable } else { $null }
$val = Test-AvdDetachedBatchResult -Batch $batch -Group $Group -Results $results
$holdNeeded = (-not $val.valid) -or ($results.outcome -notin @('passed', 'tests-failed'))
if ($guardCtx -and $holdNeeded) {
  $reason = if (-not $val.valid) { "Invalid or missing results: $($val.errors -join '; ')" } else { "Group ended with outcome '$($results.outcome)'" }
  foreach ($itemNum in @($g.items)) {
    $holdPath = Join-Path ([IO.Path]::GetTempPath()) "hold-$itemNum.json"
    $hold = [ordered]@{
      schema   = 'detached-hold/v1'
      item     = [int]$itemNum
      batchId  = $batch.batchId
      group    = $Group
      heldAt   = (Get-Date).ToUniversalTime().ToString('o')
      reason   = Hide-AvdSpendId $reason
      logBlob  = $logBlob
      nextStep = "./scripts/ops/Clear-AvdDetachedHold.ps1 -Item $itemNum -Reason '<fix summary>'"
    }
    try {
      (Hide-AvdSpendId ($hold | ConvertTo-Json -Depth 10)) | Set-Content -LiteralPath $holdPath -Encoding utf8NoBOM
      $null = Set-AzStorageBlobContent -File $holdPath -Container 'approvals' -Blob "hold-$itemNum.json" -Context $guardCtx -Force -ErrorAction Stop
    } finally { Remove-Item -LiteralPath $holdPath -ErrorAction SilentlyContinue }
  }
  Write-Host "Hold set on item(s) $($g.items -join ', '): $reason" -ForegroundColor Yellow
}
elseif ($PublishResult -and $val.valid -and $results.outcome -in @('passed', 'tests-failed')) {
  & (Join-Path $PSScriptRoot 'Publish-AvdSandboxResult.ps1') -BatchId $batch.batchId -Group $Group -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $storeSubId -PrivateRepo $PrivateRepo | Out-Host
}

Write-Host "Completed detached run $($batch.batchId)/$Group (valid=$($val.valid), outcome=$(if ($results) { $results.outcome } else { 'missing' }))." -ForegroundColor Green
exit $(if ($holdNeeded) { 2 } else { 0 })
