#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Builds a sandbox batch from the ready queue items: pins sources to commits, groups items that can
  share a deployment, prices the groups, checks the caps, and writes batch.json and batch.md to
  your records (docs/sandbox-runs.md).

.DESCRIPTION
  Run from Azure Cloud Shell (PowerShell). Read-only in Azure: it reads month-to-date cost from Cost
  Management. Nothing runs until a person approves the batch at its exact total
  (Approve-AvdSandboxBatch.ps1).

  Where the items come from, one of:
    -ItemsPath  a folder of sandbox-run/v1 JSON files (no GitHub needed; docs/sandbox-runs.md)
    -Repo       owner/repo whose open issues labeled sandbox-run and queue:ready are the queue
                (the GitHub CLI, signed in)
    -IssuesPath that issue list as JSON (gh issue list --json number,title,body,labels), offline
  Sources pinned as owner/repo@<40-hex commit> need nothing else. owner/repo#PR, short commits and
  Depends on need the GitHub CLI signed in (gh auth login), or -PinsPath offline.

  The run recorder comes from this checkout's own commit, so the approval covers it too.

.PARAMETER ItemsPath
  Folder of `sandbox-run/v1` JSON item files.

.PARAMETER Repo
  Initiating repository (`owner/repo`) queried for open `sandbox-run` + `queue:ready` issues.

.PARAMETER IssuesPath
  Offline JSON export of GitHub queue issues.

.PARAMETER PinsPath
  Offline JSON map of resolved commit pins and dependencies.

.PARAMETER DefaultRegion
  Default Azure region for items that do not specify an override reason.

.PARAMETER BatchCap
  Maximum estimated total cost in USD per batch (defaults to `$env:QUEUE_BATCH_CAP` or `10`).

.PARAMETER MonthlyCap
  Monthly sandbox spend cap in USD (defaults to `$env:SPEND_MONTHLY_CAP`).

.PARAMETER RunCap
  Per-run spend cap in USD (defaults to `$env:SPEND_RUN_CAP`).

.PARAMETER MonthToDate
  Override month-to-date spend in USD instead of querying Cost Management (`-1` queries Azure).

.PARAMETER SubscriptionId
  Target sandbox subscription ID.

.PARAMETER RunStoreSubscriptionId
  Central run store subscription ID when separated from `-SubscriptionId`.

.PARAMETER GuardSubscriptionId
  Guard subscription ID for detached `sandbox-batch/v2` batches.

.PARAMETER Sandbox
  Optional sandbox name to filter items, scope open-run warnings, and bind `targetSandbox`.

.PARAMETER RecordsPath
  Local records cache directory.

.PARAMETER Local
  Write batch artifacts to local disk only without syncing the Azure run store.

.PARAMETER Detached
  Mark unattended groups as detached ACI runs (`sandbox-batch/v2`).

.PARAMETER DetachedGroup
  Specific group IDs (for example `G1`) to mark as detached runs.

.PARAMETER RunnerCommit
  Pinned 40-hex runner commit SHA for detached `sandbox-batch/v2` runs.

.PARAMETER ContainerImageDigest
  Pinned container image digest for detached `sandbox-batch/v2` runs.

.PARAMETER RunnerRates
  Optional ACI pricing override hashtable (`vcpuPerHour`, `gbPerHour`) for dry runs and tests.

.PARAMETER Now
  Override timestamp used when generating the batch ID and pricing metadata.

.PARAMETER RecorderRepo
  Run recorder source repository (`owner/repo`); defaults to the current checkout's origin.

.PARAMETER RecorderSha
  Run recorder commit SHA; defaults to the current checkout's `HEAD`.

.PARAMETER PostIssue
  Open a batch tracking issue in `-Repo` via GitHub CLI.

.PARAMETER DryRun
  Build and validate the batch plan without writing records or opening issues.

.PARAMETER Json
  Emit machine-readable JSON output.

.PARAMETER Fix
  Install missing PowerShell modules (`CurrentUser` scope) if needed.

.EXAMPLE
  ./scripts/ops/New-AvdSandboxBatch.ps1 -ItemsPath ~/clouddrive/queue -MonthlyCap 150 -RunCap 25

.EXAMPLE
  ./scripts/ops/New-AvdSandboxBatch.ps1 -Repo contoso/lab-ops -MonthlyCap 150 -RunCap 25 -DefaultRegion northcentralus
#>
[CmdletBinding()]
param(
  [string] $ItemsPath,
  [string] $Repo,
  [string] $IssuesPath,
  [string] $PinsPath,
  # An item in another region must say why. Empty: any region.
  [string] $DefaultRegion = $env:SPEND_DEFAULT_REGION,
  [double] $BatchCap = $(if ($env:QUEUE_BATCH_CAP) { [double]$env:QUEUE_BATCH_CAP } else { 10 }),
  [double] $MonthlyCap = $(if ($env:SPEND_MONTHLY_CAP) { [double]$env:SPEND_MONTHLY_CAP } else { 0 }),
  [double] $RunCap = $(if ($env:SPEND_RUN_CAP) { [double]$env:SPEND_RUN_CAP } else { 0 }),
  # Month-to-date cost; read from Cost Management when not given.
  [double] $MonthToDate = -1,
  [string] $SubscriptionId,
  # Central run store subscription ID when separated from target sandbox subscription.
  [string] $RunStoreSubscriptionId = $env:AVD_RUNSTORE_SUBSCRIPTION_ID,
  # Plumbing/guard subscription ID when building detached sandbox-batch/v2 batches.
  [string] $GuardSubscriptionId = $env:AVD_GUARD_SUBSCRIPTION_ID,
  # Optional sandbox name to filter items, scope open-run warnings, and bind targetSandbox into batch.json.
  [string] $Sandbox,
  [string] $RecordsPath,
  [switch] $Local,
  # Mark unattended groups as detached ACI runs (writes sandbox-batch/v2).
  [switch] $Detached,
  # Optional subset of group IDs (e.g. G1) to mark detached; implies sandbox-batch/v2.
  [string[]] $DetachedGroup = @(),
  # Pinned runner commit SHA and container image digest for sandbox-batch/v2 detached runs.
  [string] $RunnerCommit = $env:AVD_RUNNER_COMMIT,
  [string] $ContainerImageDigest = $env:AVD_RUNNER_IMAGE_DIGEST,
  # Optional Azure Container Instances pricing override @{ vcpuPerHour = ...; gbPerHour = ... } for dry runs/tests.
  [hashtable] $RunnerRates,
  [datetime] $Now = (Get-Date),
  # Where the run recorder comes from; default: this checkout (its origin and HEAD).
  [string] $RecorderRepo,
  [string] $RecorderSha,
  # Also open a batch issue in -Repo (the GitHub CLI, signed in).
  [switch] $PostIssue,
  [switch] $DryRun,
  [switch] $Json,
  # Install missing PowerShell modules (CurrentUser scope).
  [switch] $Fix
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSpend.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSandboxBatch.psm1') -Force
if (-not $RecordsPath) { $RecordsPath = Get-AvdRecordsDefaultPath }
if (-not ($ItemsPath -or $Repo -or $IssuesPath)) { throw 'Give the queue: -ItemsPath (a folder of sandbox-run/v1 item files), -Repo (owner/repo with sandbox-run issues) or -IssuesPath.' }
if ($PostIssue -and -not $Repo) { throw '-PostIssue needs -Repo.' }
if ($DryRun -and $PostIssue) { throw '-DryRun cannot be combined with -PostIssue.' }

# ---- Items ----
$issues = if ($ItemsPath) {
  if (-not $Json) { Write-Host "Reading queue items from $ItemsPath ..." -ForegroundColor DarkGray }
  @(Get-ChildItem -LiteralPath $ItemsPath -Filter '*.json' -File | Sort-Object Name | ForEach-Object {
      $i = ConvertFrom-AvdBatchItemFile -Item (Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable)
      $i | Add-Member -NotePropertyName labels -NotePropertyValue @([pscustomobject]@{ name = 'queue:ready' }) -PassThru
    })
}
elseif ($IssuesPath) { Get-Content -LiteralPath $IssuesPath -Raw | ConvertFrom-Json -Depth 20 }
else {
  if (-not $Json) { Write-Host "Reading open sandbox-run issues from $Repo ..." -ForegroundColor DarkGray }
  gh issue list -R $Repo --label sandbox-run --state open --limit 100 --json 'number,title,body,labels' | ConvertFrom-Json -Depth 20
  if ($LASTEXITCODE) { throw "gh issue list failed (exit $LASTEXITCODE). Sign in with gh auth login, or use -ItemsPath." }
}
$numbers = @($issues | ForEach-Object { [int]$_.number })
if (@($numbers | Sort-Object -Unique).Count -ne $numbers.Count) { throw 'Two queue items share a number. Each item needs its own.' }
$ready = @($issues | Where-Object { @($_.labels | ForEach-Object { $_.name }) -contains 'queue:ready' })
$items = @($ready | ForEach-Object { Get-AvdBatchItem -Issue $_ -DefaultRegion $DefaultRegion })
if ($ItemsPath) {
  $pricingDir = Join-Path (Split-Path $ItemsPath -Parent) 'pricing'
  foreach ($item in $items) {
    $item.pricingSource = Get-AvdBatchPricingSource -PricingPath $pricingDir -Number $item.number
  }
}
if ($Sandbox) { $items = @($items | Where-Object { $_.sandbox -eq $Sandbox }) }

# ---- Pins and dependencies ----
$offline = if ($PinsPath) { Get-Content -LiteralPath $PinsPath -Raw | ConvertFrom-Json -Depth 10 -AsHashtable } else { $null }
$resolve = {
  param([string] $Ref)
  if ($offline) { if ($offline.ContainsKey($Ref)) { return $offline[$Ref] } ; throw "No pin for $Ref in $PinsPath." }
  # A full commit needs no lookup: the runner checks it out and fails if it isn't there.
  if ($Ref -match '^([\w.-]+/[\w.-]+)@([0-9a-f]{40})$') { return @{ repo = $Matches[1]; sha = $Matches[2]; merged = $true } }
  if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw "Resolving $Ref needs the GitHub CLI. Pin the full commit (owner/repo@<40 hex>) instead." }
  if ($Ref -match '^([\w.-]+/[\w.-]+)#(\d+)$') {
    $j = gh api "repos/$($Matches[1])/pulls/$($Matches[2])" --jq '{sha: .head.sha, merged: .merged}'
    if ($LASTEXITCODE) { throw "gh api could not read $Ref (exit $LASTEXITCODE). Sign in with gh auth login, or pin the full commit." }
    $o = $j | ConvertFrom-Json -AsHashtable; $o.repo = $Matches[1]; return $o
  }
  if ($Ref -match '^([\w.-]+/[\w.-]+)@([0-9a-fA-F]{7,39})$') {
    $sha = gh api "repos/$($Matches[1])/commits/$($Matches[2])" --jq .sha
    if ($LASTEXITCODE) { throw "gh api could not find commit $Ref (exit $LASTEXITCODE). Sign in with gh auth login, or pin the full commit." }
    return @{ repo = $Matches[1]; sha = $sha.Trim(); merged = $true }
  }
  throw "Not a source: $Ref"
}
$pins = @{}
foreach ($i in $items | Where-Object { -not $_.problems.Count }) {
  if (-not $Json) { Write-Host "Pinning $($i.source) and checking what #$($i.number) depends on ..." -ForegroundColor DarkGray }
  $p = & $resolve $i.source
  if (-not $p.sha -or $p.sha -notmatch '^[0-9a-f]{40}$') { $i.problems += "Could not pin $($i.source) to a commit" } else { $pins[$i.source] = $p }
  foreach ($d in $i.dependsOn) { if (-not (& $resolve $d).merged) { $i.problems += "Waits for $d to be merged" } }
}
$blocked = @($items | Where-Object { $_.problems.Count })
$usable = @($items | Where-Object { -not $_.problems.Count })

# ---- The run recorder: this checkout ----
$recorder = $null
$recorderDirty = $false
if (@($usable | Where-Object { $_.record }).Count) {
  if ($offline -and $offline.ContainsKey('recorder')) { $recorder = $offline['recorder'] }
  else {
    $root = Join-Path $PSScriptRoot '../..'
    $own = -not $RecorderSha
    if ($own) { $RecorderSha = "$(git -C $root rev-parse HEAD 2>$null)".Trim() }
    if (-not $RecorderRepo) { $RecorderRepo = "$(git -C $root remote get-url origin 2>$null)".Trim() -replace '^https://github\.com/', '' -replace '^git@github\.com:', '' -replace '\.git$', '' }
    $dirty = "$(git -C $root status --porcelain -- scripts 2>$null)".Trim()
    if ($DryRun) {
      if ($own -and $dirty) { $recorderDirty = $true }
      if ($RecorderSha -notmatch '^[0-9a-f]{40}$') { $RecorderSha = '0' * 40; $recorderDirty = $true }
      if ($RecorderRepo -notmatch '^[\w.-]+/[\w.-]+$') { $RecorderRepo = 'avd-ops/avd-landing-zone' }
      $recorder = @{ repo = $RecorderRepo; sha = $RecorderSha }
    }
    else {
      if ($RecorderSha -notmatch '^[0-9a-f]{40}$' -or $RecorderRepo -notmatch '^[\w.-]+/[\w.-]+$') { throw 'Could not read this checkout''s origin and commit for the run recorder. Pass -RecorderRepo and -RecorderSha.' }
      if ($own -and $dirty) { throw 'This checkout has local changes under scripts/: the run recorder must be a commit the approval can name. Commit or discard them first.' }
      $recorder = @{ repo = $RecorderRepo; sha = $RecorderSha }
    }
  }
  if (-not $Json) { Write-Host "Run recorder: $($recorder.repo)@$($recorder.sha.Substring(0, 12))" -ForegroundColor DarkGray }
}

# ---- Records and month to date ----
$subId = $SubscriptionId
$store = $null
$openSpendRuns = @()
$monthToDateSource = if ($MonthToDate -ge 0) { 'caller' } else { 'cost-management' }
$effectiveMtd = if ($MonthToDate -ge 0) { $MonthToDate } else { 0.0 }
if ($DryRun) {
  if ($RecordsPath -and (Test-Path -LiteralPath $RecordsPath)) {
    $openSpendRuns = @(Get-AvdSpendRun -RecordsPath $RecordsPath -Sandbox $Sandbox | Where-Object { $_.status -in 'open', 'leftovers' })
  }
  if ($MonthToDate -lt 0) {
    if ($Local) {
      $monthToDateSource = 'unavailable'
    }
    else {
      try {
        $subId = (& { (Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Fix:$Fix).Subscription.Id } 6>$null)
        if (-not $Json) { Write-Host 'Reading month-to-date cost from Cost Management ...' -ForegroundColor DarkGray }
        $extraMtd = @($RunStoreSubscriptionId | Where-Object { $_ -and $_ -ne $subId })
        $effectiveMtd = (& { Get-AvdSpendMonthToDate -SubscriptionId $subId -AdditionalSubscriptionId $extraMtd -Now $Now } 6>$null)
        $monthToDateSource = 'cost-management'
      }
      catch {
        $monthToDateSource = 'unavailable'
      }
    }
  }
}
else {
  if (-not ($Local -and $MonthToDate -ge 0)) {
    if ($Json) { $subId = (& { (Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Fix:$Fix).Subscription.Id } 6>$null) }
    else { $subId = (Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Fix:$Fix).Subscription.Id }
  }
  $openPrefix = if ($Sandbox -and -not $env:AVD_RECORDS_PREFIX) { @("$Sandbox/") } else { @() }
  if ($Json) { $store = (& { Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $RunStoreSubscriptionId -Prefix $openPrefix -Local:$Local } 6>$null) }
  else { $store = Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $RunStoreSubscriptionId -Prefix $openPrefix -Local:$Local }
  $openSpendRuns = @(Get-AvdSpendRun -RecordsPath $RecordsPath -Sandbox $Sandbox | Where-Object { $_.status -in 'open', 'leftovers' })
  if ($MonthToDate -lt 0) {
    if (-not $Json) { Write-Host 'Reading month-to-date cost from Cost Management ...' -ForegroundColor DarkGray }
    $extraMtd = @($RunStoreSubscriptionId | Where-Object { $_ -and $_ -ne $subId })
    if ($Json) { $effectiveMtd = (& { Get-AvdSpendMonthToDate -SubscriptionId $subId -AdditionalSubscriptionId $extraMtd -Now $Now } 6>$null) }
    else { $effectiveMtd = Get-AvdSpendMonthToDate -SubscriptionId $subId -AdditionalSubscriptionId $extraMtd -Now $Now }
  }
}

# ---- Plan ----
$candidateGroups = @(Get-AvdBatchGroup -Items $usable)
$detachedIds = @()
$detachedPricing = @{}
if ($Detached -or $DetachedGroup.Count) {
  if (-not $RunnerCommit -and $recorder -and $recorder.sha) { $RunnerCommit = "$($recorder.sha)" }
  if (-not $RunnerCommit) {
    $repoRoot = Split-Path (Split-Path $PSScriptRoot)
    $headSha = "$(git -C $repoRoot rev-parse HEAD 2>$null)".Trim()
    if ($headSha -match '^[0-9a-f]{40}$') { $RunnerCommit = $headSha }
  }
  if (-not $RunStoreSubscriptionId -and $subId) { $RunStoreSubscriptionId = $subId }
  $explicitDetached = [System.Collections.Generic.HashSet[string]]::new([string[]]@($DetachedGroup | Where-Object { $_ }), [System.StringComparer]::OrdinalIgnoreCase)
  foreach ($cg in $candidateGroups) {
    $wantDetached = ($explicitDetached.Count -gt 0 -and $explicitDetached.Contains("$($cg.id)")) -or ($Detached -and $explicitDetached.Count -eq 0 -and $cg.unattended)
    if ($wantDetached) {
      if (-not $cg.unattended) { throw "Group $($cg.id) has attended steps and cannot run detached." }
      $timing = Get-AvdDetachedTiming -Group $cg -Now $Now
      $dp = Get-AvdDetachedPricing -Region $cg.region -HMaxBilled $timing.hMaxBilled -RunnerRates $RunnerRates
      $cg.estimate = [math]::Round([double]$cg.estimate + [double]$dp.runnerMax, 2)
      $cg.estimateIfAlone = [math]::Round([double]$cg.estimateIfAlone + [double]$dp.runnerMax, 2)
      $detachedPricing["$($cg.id)"] = $dp
      $detachedIds += "$($cg.id)"
    }
  }
}
$plan = Get-AvdBatchPlan -Groups $candidateGroups -BatchCap $BatchCap -RunCap $RunCap -MonthlyCap $MonthlyCap -MonthToDate $effectiveMtd
$capCheck = [ordered]@{
  ok                = $true
  monthToDateSource = $monthToDateSource
  monthlyCap        = $MonthlyCap
  runCap            = $RunCap
  batchCap          = $BatchCap
  monthToDate       = $(if ($monthToDateSource -eq 'unavailable') { $null } else { [math]::Round($effectiveMtd, 2) })
  monthlyRemaining  = $plan.monthlyRemaining
  reason            = $null
}
if ($DryRun -and $monthToDateSource -eq 'unavailable' -and $MonthlyCap -gt 0) {
  $capCheck.ok = $false
  $capCheck.reason = 'MonthToDate is unavailable while MonthlyCap > 0 (pass -MonthToDate or sign in to Azure).'
  $plan = [ordered]@{ groups = @(); leftOut = @($plan.leftOut); total = 0.0; batchCap = $BatchCap; monthlyRemaining = $null }
}
$batchArgs = @{ Plan = $plan; Items = $usable; Pins = $pins; Now = $Now; Recorder = $recorder }
if ($recorder) { $batchArgs.RecorderRepo = $recorder.repo }
if ($Sandbox) { $batchArgs.TargetSandbox = $Sandbox }
if ($detachedIds.Count) {
  $batchArgs.DetachedGroups = @($detachedIds)
  $batchArgs.RunnerCommit = $RunnerCommit
  $batchArgs.ContainerImageDigest = $ContainerImageDigest
  $batchArgs.RunStoreSubscriptionId = $RunStoreSubscriptionId
  $batchArgs.GuardSubscriptionId = $GuardSubscriptionId
  $batchArgs.DetachedPricing = $detachedPricing
}
$batch = Get-AvdBatch @batchArgs

$md = @("## Sandbox batch $($batch.batchId)", '')
if (-not $batch.groups.Count) { $md += 'Nothing to run: no ready item fits.', '' }
else {
  if ($Sandbox) { $md += "**Target sandbox:** ``$Sandbox``", '' }
  $md += "**Total $(Format-AvdBatchMoney $batch.total)** (batch cap $(Format-AvdBatchMoney $BatchCap); month to date $(Format-AvdBatchMoney $effectiveMtd)$(if ($MonthlyCap -gt 0) { " of $(Format-AvdBatchMoney $MonthlyCap)" }))", ''
  $md += '| Group | Items | Region | Hours (deadline) | Estimate | Alone it would be | Runs |', '|---|---|---|---|---:|---:|---|'
  foreach ($g in $batch.groups) {
    $names = ($g.members | ForEach-Object { "#$($_.number) $($_.purpose)" }) -join '<br>'
    $region = if ($g.regionReason) { "$($g.region) ($($g.regionReason))" } else { $g.region }
    $isDet = [bool]($g.Contains('detached') -and $g.detached)
    $estLabel = if ($isDet -and $g.Contains('detachedRunnerCost')) {
      "$(Format-AvdBatchMoney $g.estimate) ($($g.pricingSource); runner=aci:1x2:$(Format-AvdBatchMoney $g.detachedRunnerCost))"
    } else {
      "$(Format-AvdBatchMoney $g.estimate) ($($g.pricingSource))"
    }
    $runMode = if ($isDet) { 'detached (ACI)' } elseif ($g.unattended) { 'unattended' } else { 'Cloud Shell' }
    $md += "| $($g.id) | $names | $region | $($g.hours) ($($g.deadlineHours)) | $estLabel | $(Format-AvdBatchMoney $g.estimateIfAlone) | $runMode |"
  }
  $md += '', 'Pinned commits:', ''
  foreach ($m in @($batch.groups | ForEach-Object { $_.members })) { $md += "- #$($m.number): $($m.repo)@$($m.sha.Substring(0, 12)) ($($m.role))" }
  foreach ($g in @($batch.groups | Where-Object { $_.record })) {
    $md += "- $($g.id) is recorded by the run recorder, $($g.record.repo)@$($g.record.sha.Substring(0, 12)), from $($g.record.parameterFile): it refuses to start if its own estimate is more than 10% over $(Format-AvdBatchMoney $g.estimate)"
  }
  $md += '', '### Approve', ''
if ($openSpendRuns.Count) {
  $openDesc = ($openSpendRuns | ForEach-Object { "$($_.runId) ($($_.status))" }) -join ', '
  $md += '> [!WARNING]', "> **Open/leftovers spend run(s) in run store:** $openDesc. \`Start-AvdSpendRun.ps1\` will refuse unless empty leftovers are reconciled or closed with \`./scripts/ops/Stop-AvdSpendRun.ps1 -RunId <id>\`.", ''
}
$md += 'A person approves this batch at this total by running this in Cloud Shell (PowerShell or Bash) and typing the phrase:', ''
  $lz = if ($recorder) { $recorder } else { $null }
  $clone = if ($lz) { "https://github.com/$($lz.repo).git" } else { 'https://github.com/avd-ops/avd-landing-zone.git' }
  $checkout = if ($lz) { "git checkout -q $($lz.sha)" } else { 'git checkout -q master; git pull -q --ff-only' }
  $pre = @("if (-not (Test-Path ~/avd-landing-zone)) { git clone $clone `$HOME/avd-landing-zone }", "Set-Location ~/avd-landing-zone; git fetch -q origin; $checkout")
  $localFlag = if ($Local) { ' -Local' } else { '' }
  # One line that runs the same from Cloud Shell's PowerShell or Bash prompt.
  $block = { param($cmd) "pwsh -NoLogo -Command '$((@($pre) + $cmd) -join '; ')'" }
  $md += '```shell'
  $md += & $block "./scripts/ops/Approve-AvdSandboxBatch.ps1 -BatchId $($batch.batchId)$localFlag"
  $md += '```', '', "It asks for the phrase, which must be exactly ``go batch $($batch.batchId) `$$('{0:N2}' -f $batch.total)``.", ''
  $md += 'If anything changes (an item, a commit, an estimate), the batch has to be rebuilt and approved again. Each group runs once on this approval.', ''
  $md += '### Run (after the go), one Cloud Shell block per group', ''
  $caps = "-MonthlyCap $MonthlyCap -RunCap $RunCap"
  foreach ($g in $batch.groups) {
    $isDet = [bool]($g.Contains('detached') -and $g.detached)
    $md += "**$($g.id)**", '', '```shell'
    if ($isDet) {
      $md += & $block "./scripts/ops/Start-AvdDetachedRun.ps1 -BatchId $($batch.batchId) -Group $($g.id) $caps"
    }
    else {
      # -Local records can't arm the deadline teardown (it reads results from the run store): say so in the block.
      $md += & $block "./scripts/ops/Invoke-AvdSandboxBatch.ps1 -BatchId $($batch.batchId) -Group $($g.id) $caps$(if ($Local) { ' -Local -NoDeadlineTeardown' })"
    }
    $md += '```', ''
  }
  if ($batch.schema -eq 'sandbox-batch/v2') {
    $md += 'Detached ACI runs write an unapproved failed-start cost of `$0.00 (no ACU billed before S_ok)` if preflight or container startup fails, and never automatically retry: fix the root cause and run `./scripts/ops/Clear-AvdDetachedHold.ps1 -Item <N> -Reason ...` before rebuilding.', ''
  }
  if ($Local) { $md += 'These records are on this disk only (`-Local`), so no deadline teardown can be armed: if Cloud Shell dies during a group, it keeps billing until the next block (or `-TeardownOnly`) tears it down.', '' }
  else { $md += 'Teardown is part of each block. A group arms its deadline teardown before it starts: if Cloud Shell dies, the run store''s Automation account tears the group down at its deadline, and the next block closes it (decision 0021).', '' }
  $md += 'If Cloud Shell drops or times out partway and you are still there, run the same block with `-Resume` added: finished steps are skipped and the interrupted one runs again. `./scripts/ops/Get-AvdSandboxBatchStatus.ps1` shows where each group stands.', ''
}
if ($plan.leftOut.Count) {
  $md += '### Left out of this batch', ''
  foreach ($l in $plan.leftOut) { $md += "- $(($l.group.items | ForEach-Object { "#$_" }) -join ', '): $($l.reasons -join '; ')" }
  $md += ''
}
if ($blocked.Count) {
  $md += '### Not ready', ''
  foreach ($b in $blocked) { $md += "- #$($b.number) $($b.purpose): $($b.problems -join '; ')" }
}

# ---- Write ----
if (-not $DryRun) {
  $dir = Join-Path $RecordsPath 'queue' $Now.ToUniversalTime().ToString('yyyy-MM') $batch.batchId
  if ($batch.groups.Count) {
    # The approval is tied to the file's hash, so a private value can't be masked after the fact: refuse it.
    $batchJson = $batch | ConvertTo-Json -Depth 30
    $private = @(Test-AvdSpendPrivateValue $batchJson)
    if ($private.Count) { throw "An item holds $($private -join ' and ') (in its commands or text). Replace it with a variable the command reads at run time, then rebuild." }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $batchJsonPath = Join-Path $dir 'batch.json'
    $batchMdPath = Join-Path $dir 'batch.md'
    $batchJson | Set-Content -Path $batchJsonPath -Encoding utf8NoBOM
    Hide-AvdSpendId ($md -join "`n") | Set-Content -Path $batchMdPath -Encoding utf8NoBOM
    $batchOnly = @(
      ([IO.Path]::GetRelativePath($RecordsPath, $batchJsonPath) -replace '\\', '/'),
      ([IO.Path]::GetRelativePath($RecordsPath, $batchMdPath) -replace '\\', '/')
    )
    Save-AvdRunRecordStore -Store $store -Only $batchOnly
  }
  if (-not $Json) { Write-AvdSpendSummary $md }
  if ($env:GITHUB_OUTPUT -and $batch.groups.Count) { Add-Content -Path $env:GITHUB_OUTPUT -Value "batch_id=$($batch.batchId)" }
  if ($PostIssue -and $batch.groups.Count) {
    if (-not $Json) { Write-Host "Opening the batch issue in $Repo ..." -ForegroundColor DarkGray }
    # gh issue create fails on a label the repo doesn't have yet; create it once.
    gh label create sandbox-batch -R $Repo --color 5319E7 --description 'A sandbox batch waiting for a go' 2>$null
    if ($LASTEXITCODE -and -not $Json) { Write-Host '  Label sandbox-batch already exists.' -ForegroundColor DarkGray }
    $issueTitle = if ($Sandbox) { "Sandbox batch $($batch.batchId) [$Sandbox]: $(Format-AvdBatchMoney $batch.total)" } else { "Sandbox batch $($batch.batchId): $(Format-AvdBatchMoney $batch.total)" }
    gh issue create -R $Repo --title $issueTitle --label sandbox-batch --body-file (Join-Path $dir 'batch.md')
    if ($LASTEXITCODE) { throw "gh issue create failed (exit $LASTEXITCODE). The batch is written to $dir." }
  }
}
elseif (-not $Json) {
  Write-AvdSpendSummary $md
  Write-Host '[dry-run] No batch files written or pushed.' -ForegroundColor DarkGray
}
if ($Json) {
  [ordered]@{
    dryRun            = [bool]$DryRun
    batchId           = $batch.batchId
    targetSandbox     = $(if ($Sandbox) { $Sandbox } else { $null })
    total             = $batch.total
    batchCap          = $BatchCap
    monthlyCap        = $MonthlyCap
    runCap            = $RunCap
    monthToDate       = $capCheck.monthToDate
    monthToDateSource = $monthToDateSource
    capCheck          = $capCheck
    groups            = @($batch.groups)
    leftOut           = @($plan.leftOut)
    blocked           = @($blocked)
    openSpendRuns     = @($openSpendRuns)
    recorder          = $recorder
    recorderDirty     = [bool]$recorderDirty
  } | ConvertTo-Json -Depth 30
}
