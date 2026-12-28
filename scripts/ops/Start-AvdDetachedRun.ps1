#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Starts a gated detached ACI runner for a single batch group and waits for initial smoke heartbeat.

.DESCRIPTION
  Verifies gate-<Group>.json (<24h, matching batchHash), re-checks approvals, holds, and unclaimed
  results-<Group>.json, arms Layer 4 aa-avdlz-guard hard stop before ACI creation, provisions an
  ephemeral ACI container with id-avdlz-runner (zero secrets in container env), and polls up to
  HeartbeatTimeoutMinutes (default 15) for smoke verification. On start failure before claim, cleans
  up the runner RG, writes failed-start-$Group.json ($0.00 unapproved), sets hold-<item>.json, and exits 2.

.PARAMETER BatchId
  Batch ID (`bYYYYMMDD-HHMM` or `bYYYYMMDD-<alnum>`) to launch.

.PARAMETER BatchPath
  Path to an explicit `batch.json` file instead of resolving by `-BatchId`.

.PARAMETER Group
  Batch group ID (for example `G1`).

.PARAMETER MonthlyCap
  Monthly sandbox spend cap in USD (defaults to `$env:SPEND_MONTHLY_CAP`).

.PARAMETER RunCap
  Per-run spend cap in USD (defaults to `$env:SPEND_RUN_CAP`).

.PARAMETER SubscriptionId
  Target sandbox subscription ID.

.PARAMETER RunStoreSubscriptionId
  Central run store subscription ID when separated from `-SubscriptionId`.

.PARAMETER GuardSubscriptionId
  Guard subscription ID hosting the approvals store and `aa-avdlz-guard`.

.PARAMETER RunnerRepo
  Repository (`owner/repo`) cloned inside the detached ACI runner container.

.PARAMETER RecordsPath
  Local records cache directory.

.PARAMETER HeartbeatTimeoutMinutes
  Minutes to wait for initial runner heartbeat before failing start (`1..30`, defaults to `15`).

.PARAMETER PollIntervalSeconds
  Seconds between heartbeat polling checks (`1..60`, defaults to `20`).

.PARAMETER NoWait
  Provision the detached runner and exit without waiting for initial heartbeat.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, ParameterSetName = 'Id')][ValidatePattern('^b\d{8}-(?:\d{4}|[a-z0-9]{2,8})$')][string] $BatchId,
  [Parameter(Mandatory, ParameterSetName = 'Path')][string] $BatchPath,
  [Parameter(Mandatory)][ValidatePattern('^G\d+$')][string] $Group,
  [double] $MonthlyCap = $(if ($env:SPEND_MONTHLY_CAP) { [double]$env:SPEND_MONTHLY_CAP } else { 0 }),
  [double] $RunCap = $(if ($env:SPEND_RUN_CAP) { [double]$env:SPEND_RUN_CAP } else { 0 }),
  [string] $SubscriptionId,
  [string] $RunStoreSubscriptionId = $env:AVD_RUNSTORE_SUBSCRIPTION_ID,
  [string] $GuardSubscriptionId = $env:AVD_GUARD_SUBSCRIPTION_ID,
  [string] $RunnerRepo = 'avd-ops/avd-landing-zone',
  [string] $RecordsPath,
  [ValidateRange(1, 30)][int] $HeartbeatTimeoutMinutes = 15,
  [ValidateRange(1, 60)][int] $PollIntervalSeconds = 20,
  [switch] $NoWait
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
$store = Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $initStoreSub
if ($PSCmdlet.ParameterSetName -eq 'Id') {
  $BatchPath = Get-ChildItem -Path (Join-Path $RecordsPath 'queue') -Recurse -Filter 'batch.json' -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq $BatchId } | Select-Object -First 1 -ExpandProperty FullName
  if (-not $BatchPath) { throw "No batch $BatchId in $RecordsPath." }
}
$batchDir = Split-Path $BatchPath
$batch = Get-Content -LiteralPath $BatchPath -Raw | ConvertFrom-Json -Depth 30 -AsHashtable
if ($batch.schema -ne 'sandbox-batch/v2') { throw "Batch $($batch.batchId) uses schema $($batch.schema); Start-AvdDetachedRun.ps1 requires sandbox-batch/v2." }
$g = @($batch.groups | Where-Object { $_.id -eq $Group }) | Select-Object -First 1
if (-not $g -or -not ($g.Contains('detached') -and $g.detached)) { throw "Group $Group in $($batch.batchId) is not configured for detached execution." }

$storeSubId = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
$guardSubId = $GuardSubscriptionId
if (-not $guardSubId -or $subId -eq $guardSubId -or $subId -eq $storeSubId) {
  throw 'Target subscription must be separate from guard and run-store subscriptions (pass -GuardSubscriptionId / -RunStoreSubscriptionId).'
}
if ($batch.Contains('runStoreSubscriptionHash') -and $batch.runStoreSubscriptionHash -ne (Get-AvdSpendHash $storeSubId)) {
  throw 'RunStoreSubscriptionId does not match batch runStoreSubscriptionHash.'
}
if ($batch.Contains('guardSubscriptionHash') -and $batch.guardSubscriptionHash -ne (Get-AvdSpendHash $guardSubId)) {
  throw 'GuardSubscriptionId does not match batch guardSubscriptionHash.'
}
$runStore = Get-AvdRunStoreName -SubscriptionId $storeSubId
$guardStore = Get-AvdGuardStoreName -SubscriptionId $guardSubId
$guardCtx = New-AzStorageContext -StorageAccountName $guardStore -UseConnectedAccount
$runCtx = New-AzStorageContext -StorageAccountName $runStore -UseConnectedAccount

# 1. Verify gate record (<24h, matching hash, passed).
$gateTmp = Join-Path ([IO.Path]::GetTempPath()) "gate-$($batch.batchId)-$Group.json"
$gate = $null
try {
  $null = Get-AzStorageBlobContent -Container 'approvals' -Blob "$($batch.batchId)/gate-$Group.json" -Destination $gateTmp -Context $guardCtx -Force -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $gateTmp) { $gate = Get-Content -LiteralPath $gateTmp -Raw | ConvertFrom-Json -Depth 10 -AsHashtable }
}
finally { Remove-Item -LiteralPath $gateTmp -ErrorAction SilentlyContinue }
if (-not $gate -or -not $gate.passed -or $gate.batchHash -ne $batch.hash -or ([datetime]$gate.expiresAt).ToUniversalTime() -lt (Get-Date).ToUniversalTime()) {
  Write-Host "Not starting: missing, failed, stale, or expired gate record for $($batch.batchId)/$Group. Run Test-AvdDetachedGate.ps1 first." -ForegroundColor Red
  exit 2
}

# 2. Live re-checks right before provisioning: approval, zero holds, unclaimed results-$Group.json.
$approval = Get-Content -LiteralPath (Join-Path $batchDir 'approval.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json -Depth 5 -AsHashtable
$appCheck = Test-AvdBatchApproval -Batch $batch -Approval $approval
if (-not $appCheck.valid) { Write-Host "Not starting: $($appCheck.reasons -join ' ')" -ForegroundColor Red; exit 2 }
foreach ($itemNum in @($g.items)) {
  if (Get-AzStorageBlob -Container 'approvals' -Blob "hold-$itemNum.json" -Context $guardCtx -ErrorAction SilentlyContinue) {
    Write-Host "Not starting: item #$itemNum has an active hold (hold-$itemNum.json)." -ForegroundColor Red
    exit 2
  }
}
$resRel = ("queue/$(([datetime]$batch.createdAt).ToUniversalTime().ToString('yyyy-MM'))/$($batch.batchId)/results-$Group.json")
if (Get-AzStorageBlob -Container 'records' -Blob $resRel -Context $runCtx -ErrorAction SilentlyContinue) {
  Write-Host "Not starting: $resRel already exists in $runStore (group already claimed; never auto-retry)." -ForegroundColor Red
  exit 2
}

$runnerRg = ("rg-avdlz-runner-$($batch.batchId)-$Group").ToLowerInvariant()
$cgName = ("aci-avdlz-runner-$($batch.batchId)-$Group").ToLowerInvariant()
$now = (Get-Date).ToUniversalTime()
$timing = Get-AvdDetachedTiming -Group $g -Now $now
$timeoutMinutes = [int]($timing.deadlineMinutes + $timing.teardownMinutes)

# 3. Arm Layer 4 stop runbook (aa-avdlz-guard) and Layer 3 deadline teardown (aa-avdlz-runs) before creating ACI.
$guardAa = "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.Automation/automationAccounts/aa-avdlz-guard"
$runsAa = "/subscriptions/$storeSubId/resourceGroups/avdlz-runs-rg/providers/Microsoft.Automation/automationAccounts/aa-avdlz-runs"
$apiAa = '2023-11-01'
$guardBook = Invoke-AvdSpendArm -Path "$guardAa/runbooks/Invoke-AvdDetachedGuardStop?api-version=$apiAa" -AllowNotFound
if (-not $guardBook -or $guardBook.properties.state -ne 'Published') {
  Write-Host 'Not starting: Layer 4 Invoke-AvdDetachedGuardStop runbook is not Published in aa-avdlz-guard.' -ForegroundColor Red
  exit 2
}
$runsBook = Invoke-AvdSpendArm -Path "$runsAa/runbooks/Invoke-AvdSandboxDeadline?api-version=$apiAa" -AllowNotFound
if (-not $runsBook -or $runsBook.properties.state -ne 'Published') {
  Write-Host 'Not starting: Layer 3 Invoke-AvdSandboxDeadline runbook is not Published in aa-avdlz-runs.' -ForegroundColor Red
  exit 2
}
$schedName = "guard-$($batch.batchId)-$Group"
$jobSchedId = [guid]::NewGuid().ToString()
$null = Invoke-AvdSpendArm -Method DELETE -Path "$guardAa/schedules/$($schedName)?api-version=$apiAa" -AllowNotFound
$null = Invoke-AvdSpendArm -Method PUT -Path "$guardAa/schedules/$($schedName)?api-version=$apiAa" -Body @{
  name       = $schedName
  properties = @{ description = "Layer 4 ACI stop for $($batch.batchId) $Group"; startTime = $timing.layer4FireAt; frequency = 'OneTime'; timeZone = 'UTC' }
}
$null = Invoke-AvdSpendArm -Method PUT -Path "$guardAa/jobSchedules/$($jobSchedId)?api-version=$apiAa" -Body @{
  properties = @{
    schedule   = @{ name = $schedName }
    runbook    = @{ name = 'Invoke-AvdDetachedGuardStop' }
    parameters = @{
      SubscriptionId     = $subId
      ResourceGroupName  = $runnerRg
      ContainerGroupName = $cgName
    }
  }
}

$groupNamePrefix = Get-AvdBatchNamePrefix -BatchId $batch.batchId -GroupId $Group -Group $g
$dlPlan = Get-AvdBatchDeadline -Batch $batch -Group $g -Now $now.AddMinutes($timing.startupMinutes) -SubscriptionId $subId -StorageAccount $runStore -ResultsBlob $resRel -NamePrefix $groupNamePrefix
$dlSchedName = $dlPlan.scheduleName
$dlJobSchedId = [guid]::NewGuid().ToString()
$null = Invoke-AvdSpendArm -Method DELETE -Path "$runsAa/schedules/$($dlSchedName)?api-version=$apiAa" -AllowNotFound
$null = Invoke-AvdSpendArm -Method PUT -Path "$runsAa/schedules/$($dlSchedName)?api-version=$apiAa" -Body @{
  name       = $dlSchedName
  properties = @{ description = "Layer 3 deadline teardown for $($batch.batchId) $Group"; startTime = $timing.layer3FireAt; frequency = 'OneTime'; timeZone = 'UTC' }
}
$null = Invoke-AvdSpendArm -Method PUT -Path "$runsAa/jobSchedules/$($dlJobSchedId)?api-version=$apiAa" -Body @{
  properties = @{
    schedule   = @{ name = $dlSchedName }
    runbook    = @{ name = 'Invoke-AvdSandboxDeadline' }
    parameters = $dlPlan.parameters
  }
}

$idRes = Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-avdlz-runner?api-version=2023-01-31"
$runnerId = "$($idRes.id)"
$runnerClientId = "$($idRes.properties.clientId)"

function Invoke-FailedStartCleanup([string] $Reason) {
  Write-Host "Detached runner failed before claim: $Reason" -ForegroundColor Red
  $logBlob = "queue/$($batch.batchId)/$Group/failed-start.log"
  $tmpLog = Join-Path ([IO.Path]::GetTempPath()) "failed-start-$($batch.batchId)-$Group.log"
  $rawLog = ''
  try {
    $logsResp = Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourceGroups/$runnerRg/providers/Microsoft.ContainerInstance/containerGroups/$cgName/containers/runner/logs?tail=500&api-version=2023-05-01" -AllowNotFound
    if ($logsResp -and $logsResp.content) { $rawLog = "$($logsResp.content)" }
  } catch { $null = $_ }
  (Hide-AvdSpendId "$Reason`n`n$rawLog") | Set-Content -LiteralPath $tmpLog -Encoding utf8NoBOM
  try { $null = Set-AzStorageBlobContent -File $tmpLog -Container 'detached-logs' -Blob $logBlob -Context $runCtx -Force -ErrorAction SilentlyContinue } catch { $null = $_ }
  Remove-Item -LiteralPath $tmpLog -ErrorAction SilentlyContinue

  $null = Invoke-AvdSpendArm -Method DELETE -Path "/subscriptions/$subId/resourceGroups/$($runnerRg)?api-version=2024-03-01" -AllowNotFound
  $null = Invoke-AvdSpendArm -Method DELETE -Path "$guardAa/jobSchedules/$($jobSchedId)?api-version=$apiAa" -AllowNotFound
  $null = Invoke-AvdSpendArm -Method DELETE -Path "$guardAa/schedules/$($schedName)?api-version=$apiAa" -AllowNotFound
  $null = Invoke-AvdSpendArm -Method DELETE -Path "$runsAa/jobSchedules/$($dlJobSchedId)?api-version=$apiAa" -AllowNotFound
  $null = Invoke-AvdSpendArm -Method DELETE -Path "$runsAa/schedules/$($dlSchedName)?api-version=$apiAa" -AllowNotFound

  $fsDoc = [ordered]@{
    schema     = 'detached-failed-start/v1'
    batchId    = $batch.batchId
    group      = $Group
    failedAt   = (Get-Date).ToUniversalTime().ToString('o')
    actualCost = 0.00
    note       = 'unapproved: failed-start before claim ($0.00 ACU billed before S_ok)'
    reason     = Hide-AvdSpendId $Reason
    logBlob    = $logBlob
  }
  (Hide-AvdSpendId ($fsDoc | ConvertTo-Json -Depth 10)) | Set-Content -LiteralPath (Join-Path $batchDir "failed-start-$Group.json") -Encoding utf8NoBOM
  Save-AvdRunRecordStore -Store $store -Only "queue/$(([datetime]$batch.createdAt).ToUniversalTime().ToString('yyyy-MM'))/$($batch.batchId)/failed-start-$Group.json"

  foreach ($itemNum in @($g.items)) {
    $holdPath = Join-Path ([IO.Path]::GetTempPath()) "hold-$itemNum.json"
    $hold = [ordered]@{
      schema   = 'detached-hold/v1'
      item     = [int]$itemNum
      batchId  = $batch.batchId
      group    = $Group
      heldAt   = (Get-Date).ToUniversalTime().ToString('o')
      reason   = Hide-AvdSpendId $Reason
      logBlob  = $logBlob
      nextStep = "./scripts/ops/Clear-AvdDetachedHold.ps1 -Item $itemNum -Reason '<fix summary>'"
    }
    try {
      (Hide-AvdSpendId ($hold | ConvertTo-Json -Depth 10)) | Set-Content -LiteralPath $holdPath -Encoding utf8NoBOM
      $null = Set-AzStorageBlobContent -File $holdPath -Container 'approvals' -Blob "hold-$itemNum.json" -Context $guardCtx -Force -ErrorAction Stop
    } finally { Remove-Item -LiteralPath $holdPath -ErrorAction SilentlyContinue }
  }
}

# 4. Provision ephemeral runner RG + ACI container group (zero secrets in env).
$null = Invoke-AvdSpendArm -Method PUT -Path "/subscriptions/$subId/resourceGroups/$($runnerRg)?api-version=2024-03-01" -Body @{
  location = $g.region
  tags     = @{ 'avdlz-component' = 'detached-runner'; 'batch-id' = $batch.batchId; 'batch-group' = $Group; 'expire-on' = $timing.layer4FireAt }
}
$bootstrap = "set -e; git clone -q https://github.com/$RunnerRepo.git /tmp/avd-lz && git -C /tmp/avd-lz checkout -q --detach $($batch.runnerCommit) && test `"`$(git -C /tmp/avd-lz rev-parse HEAD)`" = `"$($batch.runnerCommit)`" && exec /bin/bash /tmp/avd-lz/scripts/detached/entrypoint.sh"
$envList = @(
  @{ name = 'BATCH_ID'; value = $batch.batchId },
  @{ name = 'GROUP_ID'; value = $Group },
  @{ name = 'BATCH_HASH'; value = $batch.hash },
  @{ name = 'TARGET_SUBSCRIPTION_ID'; value = $subId },
  @{ name = 'RUNSTORE_SUBSCRIPTION_ID'; value = $storeSubId },
  @{ name = 'GUARD_SUBSCRIPTION_ID'; value = $guardSubId },
  @{ name = 'RUNSTORE_ACCOUNT'; value = $runStore },
  @{ name = 'GUARD_ACCOUNT'; value = $guardStore },
  @{ name = 'RUNNER_RG'; value = $runnerRg },
  @{ name = 'CONTAINER_GROUP'; value = $cgName },
  @{ name = 'MONTHLY_CAP'; value = "$MonthlyCap" },
  @{ name = 'RUN_CAP'; value = "$RunCap" },
  @{ name = 'RUNNER_CLIENT_ID'; value = $runnerClientId },
  @{ name = 'RUNNER_COMMIT'; value = "$($batch.runnerCommit)" },
  @{ name = 'CONTAINER_IMAGE_DIGEST'; value = "$($batch.containerImageDigest)" },
  @{ name = 'RUNNER_REPO'; value = $RunnerRepo },
  @{ name = 'TIMEOUT_MINUTES'; value = "$timeoutMinutes" }
)
$cgBody = @{
  location   = $g.region
  tags       = @{ 'avdlz-component' = 'detached-runner'; 'batch-id' = $batch.batchId; 'batch-group' = $Group }
  identity   = @{ type = 'UserAssigned'; userAssignedIdentities = @{ $runnerId = @{} } }
  properties = @{
    osType        = 'Linux'
    restartPolicy = 'Never'
    containers    = @(
      @{
        name       = 'runner'
        properties = @{
          image                = "$($batch.containerImageDigest)"
          command              = @('/bin/bash', '-lc', $bootstrap)
          environmentVariables = $envList
          resources            = @{ requests = @{ cpu = 1.0; memoryInGB = 2.0 } }
        }
      }
    )
  }
}
try {
  $null = Invoke-AvdSpendArm -Method PUT -Path "/subscriptions/$subId/resourceGroups/$runnerRg/providers/Microsoft.ContainerInstance/containerGroups/$($cgName)?api-version=2023-05-01" -Body $cgBody
}
catch {
  Invoke-FailedStartCleanup "ACI creation failed: $($_.Exception.Message)"
  exit 2
}

Write-Host "Started detached ACI runner $runnerRg/$cgName (Layer 4 stop armed for $($timing.layer4FireAt))." -ForegroundColor Cyan
if ($NoWait) { return }

# 5. Wait up to S = HeartbeatTimeoutMinutes for initial smoke heartbeat.
$hbBlob = "queue/$($batch.batchId)/$Group/heartbeat.json"
$deadline = (Get-Date).ToUniversalTime().AddMinutes($HeartbeatTimeoutMinutes)
while ((Get-Date).ToUniversalTime() -lt $deadline) {
  $hb = Get-AzStorageBlob -Container 'detached-logs' -Blob $hbBlob -Context $runCtx -ErrorAction SilentlyContinue
  if ($hb) {
    Write-Host "Smoke heartbeat received ($hbBlob). Container is running unattended; run Complete-AvdDetachedRun.ps1 once finished." -ForegroundColor Green
    exit 0
  }
  $cg = Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourceGroups/$runnerRg/providers/Microsoft.ContainerInstance/containerGroups/$($cgName)?api-version=2023-05-01" -AllowNotFound
  $st = if ($cg -and $cg.properties.instanceView) { "$($cg.properties.instanceView.state)" } else { '' }
  if ($st -in @('Terminated', 'Failed')) {
    $claimed = Get-AzStorageBlob -Container 'records' -Blob $resRel -Context $runCtx -ErrorAction SilentlyContinue
    if (-not $claimed) {
      Invoke-FailedStartCleanup "Container entered $st before claiming results-$Group.json."
      exit 2
    }
    Write-Host "Container reached $st after claiming $resRel. Run Complete-AvdDetachedRun.ps1." -ForegroundColor Yellow
    exit 0
  }
  Start-Sleep -Seconds $PollIntervalSeconds
}
$claimedLate = Get-AzStorageBlob -Container 'records' -Blob $resRel -Context $runCtx -ErrorAction SilentlyContinue
if (-not $claimedLate) {
  Invoke-FailedStartCleanup "Timed out after $HeartbeatTimeoutMinutes min with no smoke heartbeat or claim."
  exit 2
}
Write-Host "Claimed $resRel; waiting ended at $HeartbeatTimeoutMinutes min. Monitor with Get-AvdSandboxBatchStatus.ps1." -ForegroundColor Yellow
exit 0
