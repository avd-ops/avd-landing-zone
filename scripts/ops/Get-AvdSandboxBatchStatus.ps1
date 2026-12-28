#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Where your sandbox batches stand: approved or not, each group's outcome, open spend runs, and the
  Cloud Shell block to continue anything that stopped part way (docs/sandbox-runs.md).

.DESCRIPTION
  Read-only. Pulls your records from the run store first (or reads -RecordsPath with -Local), so a
  new Cloud Shell session sees what the last one wrote.

.PARAMETER BatchId
  Optional batch ID filter (`bYYYYMMDD-HHMM` or `bYYYYMMDD-<alnum>`).

.PARAMETER SubscriptionId
  Target sandbox subscription ID for resolving the run store when `-RunStoreSubscriptionId` is omitted.

.PARAMETER RunStoreSubscriptionId
  Central run store subscription ID (defaults to `$env:AVD_RUNSTORE_SUBSCRIPTION_ID`).

.PARAMETER GuardSubscriptionId
  Guard subscription ID for detached batch status checks (defaults to `$env:AVD_GUARD_SUBSCRIPTION_ID`).

.PARAMETER RecordsPath
  Local records cache directory.

.PARAMETER Local
  Read records from local disk only without pulling from the Azure run store.

.PARAMETER Json
  Emit machine-readable JSON status output.

.PARAMETER Fix
  Install missing PowerShell modules (`CurrentUser` scope) if needed.

.EXAMPLE
  ./scripts/ops/Get-AvdSandboxBatchStatus.ps1

.EXAMPLE
  ./scripts/ops/Get-AvdSandboxBatchStatus.ps1 -BatchId b20261021-1700
#>
[CmdletBinding()]
param(
  [ValidatePattern('^b\d{8}-(?:\d{4}|[a-z0-9]{2,8})$')][string] $BatchId,
  [string] $SubscriptionId,
  [string] $RunStoreSubscriptionId = $env:AVD_RUNSTORE_SUBSCRIPTION_ID,
  [string] $GuardSubscriptionId = $env:AVD_GUARD_SUBSCRIPTION_ID,
  [string] $RecordsPath,
  [switch] $Local,
  [switch] $Json,
  [switch] $Fix
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSpend.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSandboxBatch.psm1') -Force
if (-not $RecordsPath) { $RecordsPath = Get-AvdRecordsDefaultPath }

$storeSubId = $null
if (-not $Local) {
  if ($Json) {
    $subId = (& { (Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Fix:$Fix).Subscription.Id } 6>$null)
    $storeSubId = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
    $null = (& { Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $storeSubId } 6>$null)
  }
  else {
    $subId = (Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Fix:$Fix).Subscription.Id
    $storeSubId = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
    $null = Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $storeSubId
  }
}
$batches = @(Get-ChildItem -Path (Join-Path $RecordsPath 'queue') -Recurse -Filter 'batch.json' -ErrorAction SilentlyContinue |
    Where-Object { -not $BatchId -or $_.Directory.Name -eq $BatchId } | Sort-Object { $_.Directory.Name })
if (-not $batches.Count -and -not $Json) { Write-Host "No batches in $RecordsPath$(if ($BatchId) { " named $BatchId" })."; return }

$read = { param($p) if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json -Depth 30 -AsHashtable } else { $null } }
$todo = [System.Collections.Generic.List[string]]::new()
$batchRows = [System.Collections.Generic.List[object]]::new()
foreach ($f in $batches) {
  $batch = & $read $f.FullName
  $dir = $f.DirectoryName
  $approval = & $read (Join-Path $dir 'approval.json')
  $check = Test-AvdBatchApproval -Batch $batch -Approval $approval
  $state = if ($check.valid) { "approved by $($approval.approvedBy) via $($approval.via)" } elseif ($approval) { "approval void: $($check.reasons -join ' ')" } else { 'waiting for a go' }
  if (-not $Json) {
    Write-Host ''
    Write-Host ('Batch {0}: {1} group(s), {2}. {3}' -f $batch.batchId, @($batch.groups).Count, (Format-AvdBatchMoney $batch.total), $state) -ForegroundColor Cyan
  }
  if (-not $approval) { $todo.Add("./scripts/ops/Approve-AvdSandboxBatch.ps1 -BatchId $($batch.batchId)") }
  $blocked = $false
  $groupRows = [System.Collections.Generic.List[object]]::new()
  foreach ($g in @($batch.groups)) {
    $r = & $read (Join-Path $dir "results-$($g.id).json")
    $line = if (-not $r -or -not @(@($r.steps) | Where-Object { $_ }).Count) { 'not started' }
    elseif ($r.finishedAt) { "$($r.outcome) at $(Format-AvdBatchTime $r.finishedAt)" }
    else {
      $last = @($r.steps | Where-Object { $_ }) | Select-Object -Last 1
      "stopped part way: last step $($last.step)$(if ($last.item) { " (#$($last.item))" }) $(if ($null -eq $last.exitCode) { 'was interrupted' } else { "exited $($last.exitCode)" })"
    }
    if (-not $Json) {
      Write-Host ('  {0}  {1,-28} {2,10}  {3}' -f $g.id, (($g.items | ForEach-Object { "#$_" }) -join ' '), (Format-AvdBatchMoney $g.estimate), $line)
    }
    # The deadline teardown (decision 0021): armed, or what it did when it fired.
    $fired = & $read (Join-Path $dir "deadline-$($g.id).json")
    if ($fired -and -not $Json) {
      Write-Host ('        deadline teardown ran at {0}: {1}{2}' -f (Format-AvdBatchTime $fired.firedAt), $fired.outcome, $(if (@($fired.remaining).Count) { ", left: $(@($fired.remaining) -join ', ')" } else { '' })) -ForegroundColor $(if ($fired.outcome -in 'not-needed', 'torn-down') { 'DarkGray' } else { 'Yellow' })
    }
    elseif ($r -and $r.Contains('deadline') -and $r.deadline -and $r.deadline.armed -and -not $r.finishedAt -and -not $Json) {
      Write-Host ('        deadline teardown armed for {0} ({1} {2}*)' -f (Format-AvdBatchTime $r.deadline.fireAt), $r.deadline.action, $r.deadline.resourceGroupPrefix) -ForegroundColor DarkGray
    }
    $groupRows.Add([ordered]@{
        id                = $g.id
        items             = @($g.items)
        estimate          = $g.estimate
        state             = $line
        outcome           = if ($r -and $r.Contains('outcome')) { $r.outcome } else { $null }
        finishedAt        = if ($r -and $r.Contains('finishedAt')) { $r.finishedAt } else { $null }
        deadlineFired     = [bool]$fired
        deadlineOutcome   = if ($fired) { $fired.outcome } else { $null }
        deadlineRemaining = if ($fired -and $fired.remaining) { @($fired.remaining) } else { @() }
        deadlineArmed     = [bool]($r -and $r.Contains('deadline') -and $r.deadline -and $r.deadline.armed -and -not $r.finishedAt)
        deadlineFireAt    = if ($r -and $r.Contains('deadline') -and $r.deadline) { $r.deadline.fireAt } else { $null }
        deadlineAction    = if ($r -and $r.Contains('deadline') -and $r.deadline) { $r.deadline.action } else { $null }
        deadlinePrefix    = if ($r -and $r.Contains('deadline') -and $r.deadline) { $r.deadline.resourceGroupPrefix } else { $null }
      })
    # A group that stopped part way may still be billing: always say how to finish or clean it up.
    if ($r -and -not $r.finishedAt -and @(@($r.steps) | Where-Object { $_ }).Count) {
      $how = if ($fired -and $fired.outcome -ne 'not-needed') { '-TeardownOnly   # the deadline teardown ran: this closes the spend run with evidence' }
      else { '-Resume   # or -TeardownOnly to stop and clean up; the next group''s block also tears it down once its runner is past its deadline' }
      $todo.Add("./scripts/ops/Invoke-AvdSandboxBatch.ps1 -BatchId $($batch.batchId) -Group $($g.id) $how")
      $blocked = $true
    }
    elseif ($blocked -or -not $check.valid) { continue }
    elseif ($r -and $r.outcome -eq 'stop-batch') { $blocked = $true }
    elseif (-not $r -or -not @(@($r.steps) | Where-Object { $_ }).Count) {
      $todo.Add("./scripts/ops/Invoke-AvdSandboxBatch.ps1 -BatchId $($batch.batchId) -Group $($g.id)")
      $blocked = $true
    }
  }
  $batchRows.Add([ordered]@{
      batchId         = $batch.batchId
      targetSandbox   = if ($batch.Contains('targetSandbox')) { $batch.targetSandbox } else { $null }
      groupCount      = @($batch.groups).Count
      total           = $batch.total
      approvalState   = $state
      approvalValid   = [bool]$check.valid
      approvalReasons = @($check.reasons)
      approvedBy      = if ($approval) { $approval.approvedBy } else { $null }
      via             = if ($approval) { $approval.via } else { $null }
      groups          = @($groupRows)
    })
}
$sandboxes = @(Get-ChildItem -LiteralPath $RecordsPath -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'queue' })
$open = @($sandboxes | ForEach-Object { Get-AvdSpendRun -RecordsPath $RecordsPath -Sandbox $_.Name } | Where-Object { $_.status -in 'open', 'leftovers' })
if ($open.Count -and -not $Json) {
  Write-Host ''
  Write-Host 'Spend runs not closed clean (these may still be billing):' -ForegroundColor Yellow
  foreach ($s in $open) { Write-Host "  $($s.sandbox) / $($s.runId): $($s.status), started $(Format-AvdBatchTime $s.startedAt), $($s.purpose)" }
}
$stillBilling = [ordered]@{
  runnerGroups       = @()
  activeSchedules    = @()
  uncollectedStopped = @()
  postFireResiduals  = @()
}
if (-not $Local -and $subId) {
  $nowUtc = (Get-Date).ToUniversalTime()
  $rgs = @(Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourceGroups?api-version=2024-03-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
  foreach ($rg in @($rgs | Where-Object { $_.name -like 'rg-avdlz-runner-*' })) {
    $cgs = @(Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourceGroups/$($rg.name)/providers/Microsoft.ContainerInstance/containerGroups?api-version=2023-05-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
    $state = if ($cgs.Count -and $cgs[0].properties.instanceView) { "$($cgs[0].properties.instanceView.state)" } elseif ($cgs.Count) { "$($cgs[0].properties.provisioningState)" } else { 'no-container' }
    $hbPath = Join-Path (Join-Path $RecordsPath 'queue') '*/*/results-*.json'
    $latestHb = $null
    $matchingRes = @(Get-ChildItem -Path $hbPath -ErrorAction SilentlyContinue | ForEach-Object { & $read $_.FullName } | Where-Object { $_ -and $_.Contains('runnerResourceGroup') -and $_.runnerResourceGroup -eq $rg.name })
    if ($matchingRes.Count -and $matchingRes[0].Contains('heartbeatAt') -and $matchingRes[0].heartbeatAt) { $latestHb = ([datetime]$matchingRes[0].heartbeatAt).ToUniversalTime() }
    $stale = ($state -eq 'Running') -and (-not $latestHb -or ($nowUtc - $latestHb).TotalMinutes -gt 20)
    $stillBilling.runnerGroups += [ordered]@{
      resourceGroup = $rg.name
      state         = $state
      stuck         = [bool]$stale
      heartbeatAt   = if ($latestHb) { $latestHb.ToString('o') } else { $null }
    }
    if ($state -ne 'Running' -and $matchingRes.Count -and -not $matchingRes[0].finishedAt) {
      $stillBilling.uncollectedStopped += $rg.name
    }
  }
  foreach ($aaPair in @(
      @{ sub = $storeSubId; rg = 'avdlz-runs-rg'; aa = 'aa-avdlz-runs' },
      @{ sub = $GuardSubscriptionId; rg = 'rg-avdlz-guard'; aa = 'aa-avdlz-guard' }
    )) {
    if (-not $aaPair.sub) { continue }
    $scheds = @(Invoke-AvdSpendArm -Path "/subscriptions/$($aaPair.sub)/resourceGroups/$($aaPair.rg)/providers/Microsoft.Automation/automationAccounts/$($aaPair.aa)/schedules?api-version=2023-11-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
    foreach ($sc in $scheds) {
      if ($sc.properties.isEnabled -and $sc.properties.nextRun -and ([datetime]$sc.properties.nextRun).ToUniversalTime() -gt $nowUtc) {
        $stillBilling.activeSchedules += [ordered]@{ account = $aaPair.aa; name = $sc.name; nextRun = $sc.properties.nextRun }
      }
    }
  }
  $inv = $null
  foreach ($f in $batches) {
    $b = & $read $f.FullName
    foreach ($g in @($b.groups)) {
      $fired = & $read (Join-Path $f.DirectoryName "deadline-$($g.id).json")
      if ($fired -and $fired.outcome -eq 'deallocated' -and $fired.resourceGroupPrefix) {
        if ($null -eq $inv) { $inv = @(Get-AvdSpendInventory -SubscriptionId $subId) }
        $nonVm = @($inv | Where-Object { $_.resourceGroup -like "$($fired.resourceGroupPrefix)*" -and $_.type -notin @('microsoft.resources/subscriptions/resourcegroups', 'microsoft.compute/virtualmachines') })
        if ($nonVm.Count) {
          $stillBilling.postFireResiduals += [ordered]@{ batchId = $b.batchId; group = $g.id; prefix = $fired.resourceGroupPrefix; resourceCount = $nonVm.Count }
        }
      }
    }
  }
  if (-not $Json -and ($stillBilling.runnerGroups.Count -or $stillBilling.activeSchedules.Count -or $stillBilling.uncollectedStopped.Count -or $stillBilling.postFireResiduals.Count)) {
    Write-Host ''
    Write-Host 'Still billing:' -ForegroundColor Yellow
    foreach ($rgRow in $stillBilling.runnerGroups) {
      Write-Host "  runner RG $($rgRow.resourceGroup): state=$($rgRow.state)$(if ($rgRow.stuck) { ' [stuck >20m without heartbeat]' })"
    }
    foreach ($sc in $stillBilling.activeSchedules) {
      Write-Host "  schedule $($sc.account)/$($sc.name): nextRun=$($sc.nextRun)"
    }
    foreach ($u in $stillBilling.uncollectedStopped) {
      Write-Host "  uncollected stopped runner RG: $u (run Complete-AvdDetachedRun.ps1)"
    }
    foreach ($pr in $stillBilling.postFireResiduals) {
      Write-Host "  post-D_fire non-VM residuals for $($pr.batchId)/$($pr.group) ($($pr.prefix)*): $($pr.resourceCount) resource(s)"
    }
  }
}
$nextCmds = @($todo | ForEach-Object { $c, $note = $_ -split '   # '; "pwsh -NoLogo -Command 'Set-Location ~/avd-landing-zone; $c'$(if ($note) { "   # $note" })" })
if ($todo.Count -and -not $Json) {
  Write-Host ''
  Write-Host "Next (add -MonthlyCap and -RunCap$(if ($Local) { ' and -Local' })):" -ForegroundColor Green
  # One line each that runs the same from Cloud Shell's PowerShell or Bash prompt.
  foreach ($cmdLine in $nextCmds) { Write-Host "  $cmdLine" }
}
if ($Json) {
  $openRows = @($open | ForEach-Object {
      [ordered]@{
        sandbox   = $_.sandbox
        runId     = $_.runId
        status    = $_.status
        startedAt = $_.startedAt
        purpose   = $_.purpose
      }
    })
  [ordered]@{
    recordsPath   = $RecordsPath
    local         = [bool]$Local
    batches       = @($batchRows)
    openSpendRuns = @($openRows)
    stillBilling  = $stillBilling
    nextCommands  = @($nextCmds)
  } | ConvertTo-Json -Depth 20
}
