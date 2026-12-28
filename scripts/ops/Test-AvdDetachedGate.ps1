#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Runs the 10-point free pre-flight gate (P1-P10) for a detached sandbox batch group.

.DESCRIPTION
  Verifies batch v2 approval, clean holds/spend state, isolated guard RBAC, central run-store
  ABAC (no runner delete, no probe/approval overwrite), target RBAC restrictions, ACI quota,
  costs and caps, pinned runner commit and image digest, sandbox health, and zero conflicting
  runner groups or schedules. Writes redacted gate-<Group>.json to the guard approvals container.

.PARAMETER BatchId
  Batch ID (`bYYYYMMDD-HHMM` or `bYYYYMMDD-<alnum>`) to evaluate.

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

.PARAMETER RecordsPath
  Local records cache directory.

.PARAMETER SkipHealth
  Skip the pre-group `Test-AvdSandboxHealth.ps1` check.

.PARAMETER Json
  Emit machine-readable JSON gate output.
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
  [string] $RecordsPath,
  [switch] $SkipHealth,
  [switch] $Json
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSpend.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSandboxBatch.psm1') -Force
if (-not $RecordsPath) { $RecordsPath = Get-AvdRecordsDefaultPath }

$ctx = Initialize-AvdAzContext -SubscriptionId $SubscriptionId
$subId = $ctx.Subscription.Id

if ($PSCmdlet.ParameterSetName -eq 'Path' -and -not (Test-Path -LiteralPath $BatchPath)) {
  throw "Batch file not found: $BatchPath"
}

$initStoreSub = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
$store = Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $initStoreSub
if ($PSCmdlet.ParameterSetName -eq 'Id') {
  $BatchPath = Get-ChildItem -Path (Join-Path $RecordsPath 'queue') -Recurse -Filter 'batch.json' -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq $BatchId } | Select-Object -First 1 -ExpandProperty FullName
  if (-not $BatchPath) { throw "No batch $BatchId in $RecordsPath." }
}
$batch = Get-Content -LiteralPath $BatchPath -Raw | ConvertFrom-Json -Depth 30 -AsHashtable
$storeSubId = if ($RunStoreSubscriptionId) { $RunStoreSubscriptionId } else { $subId }
$guardSubId = $GuardSubscriptionId
$g = @($batch.groups | Where-Object { $_.id -eq $Group }) | Select-Object -First 1
if (-not $g) { throw "Batch $($batch.batchId) has no group $Group." }

$checks = [System.Collections.Generic.List[object]]::new()
function Add-GateCheck([string] $Id, [string] $Name, [bool] $Passed, [string] $Detail) {
  $checks.Add([ordered]@{ id = $Id; name = $Name; passed = $Passed; detail = Hide-AvdSpendId $Detail })
}

# P1: Schema v2, detached flag, valid approval, matching hashed sub bindings, distinct plumbing subscription.
$approvalPath = Join-Path (Split-Path $BatchPath) 'approval.json'
$approval = if (Test-Path -LiteralPath $approvalPath) { Get-Content -LiteralPath $approvalPath -Raw | ConvertFrom-Json -Depth 5 -AsHashtable } else { $null }
$appCheck = Test-AvdBatchApproval -Batch $batch -Approval $approval
$hashMatch = $true
if ($batch.Contains('runStoreSubscriptionHash') -and $batch.runStoreSubscriptionHash -ne (Get-AvdSpendHash $storeSubId)) { $hashMatch = $false }
if ($batch.Contains('guardSubscriptionHash') -and (-not $guardSubId -or $batch.guardSubscriptionHash -ne (Get-AvdSpendHash $guardSubId))) { $hashMatch = $false }
$p1Ok = ($batch.schema -eq 'sandbox-batch/v2') -and [bool]($g.Contains('detached') -and $g.detached) -and $appCheck.valid -and $hashMatch -and [bool]$guardSubId -and ($guardSubId -ne $subId) -and ($storeSubId -ne $subId)
$p1Detail = if (-not $p1Ok) {
  $r = @($appCheck.reasons)
  if ($batch.schema -ne 'sandbox-batch/v2') { $r += "schema is $($batch.schema), expected sandbox-batch/v2" }
  if (-not ($g.Contains('detached') -and $g.detached)) { $r += "group $Group is not detached" }
  if (-not $hashMatch) { $r += 'RunStoreSubscriptionId or GuardSubscriptionId does not match batch hash' }
  if (-not $guardSubId) { $r += 'GuardSubscriptionId missing (pass -GuardSubscriptionId or set AVD_GUARD_SUBSCRIPTION_ID)' }
  elseif ($guardSubId -eq $subId -or $storeSubId -eq $subId) { $r += 'target subscription must differ from plumbing guard/run-store subscription' }
  $r -join '; '
} else { "v2 approval valid for batch $($batch.batchId) group $Group" }
Add-GateCheck 'P1' 'Batch v2 schema, approval, and separate plumbing subscription' $p1Ok $p1Detail

# P2: No blocking open/leftovers spend runs, no item holds in approvals container.
$runs = @(Get-AvdSpendRun -RecordsPath $RecordsPath -Sandbox $g.sandbox | Where-Object { $_.status -in 'open', 'leftovers' })
$heldItems = [System.Collections.Generic.List[int]]::new()
$guardStore = if ($guardSubId) { Get-AvdGuardStoreName -SubscriptionId $guardSubId } else { '' }
$guardCtx = $null
if ($guardStore) {
  $guardCtx = New-AzStorageContext -StorageAccountName $guardStore -UseConnectedAccount
  foreach ($itemNum in @($g.items)) {
    $hBlob = Get-AzStorageBlob -Container 'approvals' -Blob "hold-$itemNum.json" -Context $guardCtx -ErrorAction SilentlyContinue
    if ($hBlob) { $heldItems.Add([int]$itemNum) }
  }
}
$p2Ok = ($runs.Count -eq 0) -and ($heldItems.Count -eq 0)
Add-GateCheck 'P2' 'No open spend runs or active item holds' $p2Ok $(if ($p2Ok) { 'Clean' } else { "Open runs: $($runs.Count); held items: $($heldItems -join ', ')" })

# P3: Guard scope RBAC, shared-key off, runner read-only on approvals, aa-avdlz-guard ready.
$p3Issues = [System.Collections.Generic.List[string]]::new()
$runnerPrincipalId = ''
$guardPrincipalId = ''
if (-not $guardSubId) {
  $p3Issues.Add('No GuardSubscriptionId.')
}
else {
  $guardSa = Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.Storage/storageAccounts/$($guardStore)?api-version=2023-05-01" -AllowNotFound
  if (-not $guardSa) { $p3Issues.Add("Guard storage $guardStore missing.") }
  elseif ($guardSa.properties.allowSharedKeyAccess -ne $false) { $p3Issues.Add('Guard storage allowSharedKeyAccess must be false.') }
  $idRes = Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-avdlz-runner?api-version=2023-01-31" -AllowNotFound
  if (-not $idRes) { $p3Issues.Add('Managed identity id-avdlz-runner missing.') }
  else { $runnerPrincipalId = "$($idRes.properties.principalId)" }
  $guardAa = Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.Automation/automationAccounts/aa-avdlz-guard?api-version=2023-11-01" -AllowNotFound
  $guardBook = Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.Automation/automationAccounts/aa-avdlz-guard/runbooks/Invoke-AvdDetachedGuardStop?api-version=2023-11-01" -AllowNotFound
  if (-not $guardAa -or -not $guardBook -or $guardBook.properties.state -ne 'Published') { $p3Issues.Add('aa-avdlz-guard or Invoke-AvdDetachedGuardStop runbook not Published.') }
  else { $guardPrincipalId = "$($guardAa.identity.principalId)" }
  if ($runnerPrincipalId) {
    $guardAssignments = @(Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/providers/Microsoft.Authorization/roleAssignments?`$filter=principalId eq '$runnerPrincipalId'&api-version=2022-04-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
    $approvalsReaders = @($guardAssignments | Where-Object { $_.properties.roleDefinitionId -like '*2a2b9908-6ea1-4ae2-8e65-a410df84e7d1*' })
    $guardScopeExtras = @($guardAssignments | Where-Object {
        $_.properties.roleDefinitionId -notlike '*2a2b9908-6ea1-4ae2-8e65-a410df84e7d1*' -and
        ($_.properties.scope -match '/resourceGroups/rg-avdlz-guard' -or ($_.properties.scope -eq "/subscriptions/$guardSubId" -and $_.properties.roleDefinitionId -match '(b24988ac|8e3af657|ba92f5b4|17d1049b|f58310d9|18d7d88d)'))
      })
    if ($guardScopeExtras.Count -gt 0) { $p3Issues.Add("Runner holds non-Reader role(s) in guard scope ($($guardScopeExtras.Count)).") }
    if ($approvalsReaders.Count -eq 0) { $p3Issues.Add('Runner lacks Reader assignment on guard approvals container.') }
  }
}
Add-GateCheck 'P3' 'Guard RBAC, shared-key off, and Layer 4 stop runbook' ($p3Issues.Count -eq 0) $(if ($p3Issues.Count) { $p3Issues -join '; ' } else { 'Verified read-only runner in rg-avdlz-guard' })

# P4: Central run store ABAC + delete exclusion.
$p4Issues = [System.Collections.Generic.List[string]]::new()
$runStore = Get-AvdRunStoreName -SubscriptionId $storeSubId
$runSa = Invoke-AvdSpendArm -Path "/subscriptions/$storeSubId/resourceGroups/avdlz-runs-rg/providers/Microsoft.Storage/storageAccounts/$($runStore)?api-version=2023-05-01" -AllowNotFound
if (-not $runSa) { $p4Issues.Add("Central run store $runStore missing in $storeSubId.") }
elseif ($runnerPrincipalId) {
  $allRsAssigns = @(Invoke-AvdSpendArm -Path "/subscriptions/$storeSubId/providers/Microsoft.Authorization/roleAssignments?`$filter=principalId eq '$runnerPrincipalId'&api-version=2022-04-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
  $costReaders = @($allRsAssigns | Where-Object { $_.properties.roleDefinitionId -like '*72fafb9e-0641-4937-9268-a91bfd8191a3*' -and $_.properties.scope -eq "/subscriptions/$storeSubId" })
  if (-not $costReaders.Count) { $p4Issues.Add('Runner lacks Cost Management Reader on central run store subscription.') }
  $rsAssigns = @($allRsAssigns | Where-Object {
      ($_.properties.roleDefinitionId -notlike '*2a2b9908-6ea1-4ae2-8e65-a410df84e7d1*' -or $_.properties.scope -notmatch '/resourceGroups/rg-avdlz-guard') -and
      ($_.properties.roleDefinitionId -notlike '*72fafb9e-0641-4937-9268-a91bfd8191a3*' -or $_.properties.scope -ne "/subscriptions/$storeSubId")
    })
  if (-not $rsAssigns.Count) { $p4Issues.Add('Runner has no run-store role assignment on central run store subscription.') }
  foreach ($ra in $rsAssigns) {
    $cond = "$($ra.properties.condition)"
    if ($cond -notmatch 'probe/\*' -or $cond -notmatch 'approval\.json') { $p4Issues.Add('Runner run-store ABAC condition missing probe/* or approval.json guard.') }
    $rd = Invoke-AvdSpendArm -Path "$($ra.properties.roleDefinitionId)?api-version=2022-04-01" -AllowNotFound
    $dataActs = @($rd.properties.permissions | ForEach-Object { $_.dataActions } | Where-Object { $_ })
    if (($dataActs -join ',') -match 'delete') { $p4Issues.Add('Runner run-store role includes delete dataAction.') }
  }
}
Add-GateCheck 'P4' 'Central run store ABAC and no-delete role' ($p4Issues.Count -eq 0) $(if ($p4Issues.Count) { $p4Issues -join '; ' } else { "Verified $runStore" })

# P5: Target subscription RBAC conditioned against assignable-role contract & stop-only guard role.
$p5Issues = [System.Collections.Generic.List[string]]::new()
if ($runnerPrincipalId) {
  $contractPath = Join-Path $PSScriptRoot '../../contracts/runner-assignable-roles.json'
  $contract = Get-Content -LiteralPath $contractPath -Raw | ConvertFrom-Json -AsHashtable
  $tAssigns = @(Invoke-AvdSpendArm -Path "/subscriptions/$subId/providers/Microsoft.Authorization/roleAssignments?`$filter=principalId eq '$runnerPrincipalId'&api-version=2022-04-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
  $rbacAssign = @($tAssigns | Where-Object { $_.properties.roleDefinitionId -like "*$($contract.conditionedAdminRoleId)*" } | Select-Object -First 1)[0]
  if (-not $rbacAssign) { $p5Issues.Add('Runner lacks conditioned RBAC Administrator on target subscription.') }
  else {
    $cond = "$($rbacAssign.properties.condition)"
    foreach ($ar in $contract.roles) {
      if ($cond -notmatch $ar.id) { $p5Issues.Add("Target RBAC condition missing $($ar.name) ($($ar.id))."); break }
    }
    if ($cond -notmatch 'GuidNotEquals') { $p5Issues.Add('Target RBAC condition missing GuidNotEquals self-assignment block.') }
  }
  $contrib = @($tAssigns | Where-Object { $_.properties.roleDefinitionId -like '*b24988ac-6180-42a0-ab88-20f7382dd24c*' })
  if (-not $contrib.Count) { $p5Issues.Add('Runner lacks Contributor on target subscription.') }
}
if ($guardPrincipalId) {
  $gAssigns = @(Invoke-AvdSpendArm -Path "/subscriptions/$subId/providers/Microsoft.Authorization/roleAssignments?`$filter=principalId eq '$guardPrincipalId'&api-version=2022-04-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
  if (-not $gAssigns.Count) { $p5Issues.Add('aa-avdlz-guard lacks ACI stop role assignment on target subscription.') }
}
Add-GateCheck 'P5' 'Target subscription conditioned RBAC and guard stop binding' ($p5Issues.Count -eq 0) $(if ($p5Issues.Count) { $p5Issues -join '; ' } else { 'Contract parity and guard stop role verified' })

# P6: Layer 3 & Layer 4 runbooks + ACI vCPU quota.
$p6Issues = [System.Collections.Generic.List[string]]::new()
$deadlineBook = Invoke-AvdSpendArm -Path "/subscriptions/$storeSubId/resourceGroups/avdlz-runs-rg/providers/Microsoft.Automation/automationAccounts/aa-avdlz-runs/runbooks/Invoke-AvdSandboxDeadline?api-version=2023-11-01" -AllowNotFound
if (-not $deadlineBook -or $deadlineBook.properties.state -ne 'Published') { $p6Issues.Add('Layer 3 Invoke-AvdSandboxDeadline not Published in central aa-avdlz-runs.') }
$aciUsage = Invoke-AvdSpendArm -Path "/subscriptions/$subId/providers/Microsoft.ContainerInstance/locations/$($g.region)/usages?api-version=2023-05-01" -AllowNotFound
if ($aciUsage -and $aciUsage.value) {
  $grp = @($aciUsage.value | Where-Object { $_.name.value -match 'ContainerGroups' } | Select-Object -First 1)[0]
  if ($grp -and ([int]$grp.limit - [int]$grp.currentValue) -lt 1) { $p6Issues.Add("ACI ContainerGroups quota exhausted in $($g.region).") }
}
Add-GateCheck 'P6' 'Layer 3/4 runbooks and ACI regional quota' ($p6Issues.Count -eq 0) $(if ($p6Issues.Count) { $p6Issues -join '; ' } else { "Published runbooks and quota OK in $($g.region)" })

# P7: Budget/cap checks + runnerMax pricing check.
$p7Issues = [System.Collections.Generic.List[string]]::new()
$mtd = Get-AvdSpendMonthToDate -SubscriptionId $subId -AdditionalSubscriptionId @($storeSubId, $guardSubId | Where-Object { $_ -and $_ -ne $subId })
if ($RunCap -gt 0 -and [double]$g.estimate -gt $RunCap) { $p7Issues.Add("Group estimate $($g.estimate) exceeds run cap $RunCap.") }
if ($MonthlyCap -gt 0 -and ($mtd + [double]$g.estimate) -gt $MonthlyCap) { $p7Issues.Add("Month-to-date ($mtd) + estimate ($($g.estimate)) exceeds monthly cap $MonthlyCap.") }
if (-not $g.Contains('detachedRunnerCost') -or [double]$g.detachedRunnerCost -le 0) { $p7Issues.Add('Missing detachedRunnerCost in v2 batch.') }
Add-GateCheck 'P7' 'Monthly/run caps and runnerMax cost bounds' ($p7Issues.Count -eq 0) $(if ($p7Issues.Count) { $p7Issues -join '; ' } else { "Estimate $($g.estimate) within caps (MTD $mtd)" })

# P8: Immutable runnerCommit + ContainerImageDigest.
$p8Ok = ("$($batch.runnerCommit)" -match '^[0-9a-f]{40}$') -and ("$($batch.containerImageDigest)" -match '(?:^|@)sha256:[0-9a-f]{64}$')
Add-GateCheck 'P8' 'Pinned runner commit SHA and immutable image digest' $p8Ok $(if ($p8Ok) { "commit $($batch.runnerCommit.Substring(0, 12))" } else { 'Missing 40-char runnerCommit or @sha256 digest' })

# P9: Landing-zone health pre-flight.
$p9Ok = $true
$p9Detail = 'Skipped (-SkipHealth)'
if (-not $SkipHealth) {
  $prefix = Get-AvdBatchNamePrefix -BatchId $batch.batchId -GroupId $Group -Group $g
  $envName = if ($g.record -and $g.record.environment) { "$($g.record.environment)" } else { 'dev' }
  $global:LASTEXITCODE = 0
  & (Join-Path $PSScriptRoot 'Test-AvdSandboxHealth.ps1') -NamePrefix $prefix -Environment $envName -BatchId $batch.batchId -MonthlyCap $MonthlyCap -RunCap $RunCap -Estimate ([double]$g.estimate) -NeedsRunStore -SubscriptionId $subId -RunStoreSubscriptionId $storeSubId | Out-Host
  $p9Ok = ($LASTEXITCODE -eq 0)
  $p9Detail = if ($p9Ok) { "Healthy for $prefix-$envName" } else { "Test-AvdSandboxHealth failed (exit $LASTEXITCODE)" }
}
Add-GateCheck 'P9' 'Target sandbox health pre-flight' $p9Ok $p9Detail

# P10: No existing runner RG or pending Layer 4 schedule for this batch/group.
$runnerRg = ("rg-avdlz-runner-$($batch.batchId)-$Group").ToLowerInvariant()
$existingRunner = Invoke-AvdSpendArm -Path "/subscriptions/$subId/resourcegroups/$($runnerRg)?api-version=2024-03-01" -AllowNotFound
$existingSched = if ($guardSubId) {
  Invoke-AvdSpendArm -Path "/subscriptions/$guardSubId/resourceGroups/rg-avdlz-guard/providers/Microsoft.Automation/automationAccounts/aa-avdlz-guard/schedules/guard-$($batch.batchId)-$($Group)?api-version=2023-11-01" -AllowNotFound
} else { $null }
$p10Ok = (-not $existingRunner) -and (-not ($existingSched -and $existingSched.properties.isEnabled))
Add-GateCheck 'P10' 'No active runner RG or Layer 4 schedule collision' $p10Ok $(if ($p10Ok) { 'Clean' } else { "Collision on $runnerRg or guard schedule" })

$allPassed = (@($checks | Where-Object { -not $_.passed }).Count -eq 0)
$now = (Get-Date).ToUniversalTime()
$gateDoc = [ordered]@{
  schema    = 'detached-gate/v1'
  batchId   = $batch.batchId
  group     = $Group
  batchHash = $batch.hash
  passed    = $allPassed
  checkedAt = $now.ToString('o')
  expiresAt = $now.AddHours(24).ToString('o')
  checks    = @($checks)
}
$gateJson = Hide-AvdSpendId ($gateDoc | ConvertTo-Json -Depth 10)
$leaks = @(Test-AvdSpendPrivateValue -Text $gateJson)
if ($leaks.Count) { throw "Refusing to write gate record: unredacted private value(s): $($leaks -join ', ')." }

if ($guardCtx) {
  $tmpGate = Join-Path ([IO.Path]::GetTempPath()) "gate-$($batch.batchId)-$Group.json"
  try {
    $gateJson | Set-Content -LiteralPath $tmpGate -Encoding utf8NoBOM
    $null = Set-AzStorageBlobContent -File $tmpGate -Container 'approvals' -Blob "$($batch.batchId)/gate-$Group.json" -Context $guardCtx -Force -ErrorAction Stop
  }
  finally { Remove-Item -LiteralPath $tmpGate -ErrorAction SilentlyContinue }
}
$localGate = Join-Path (Split-Path $BatchPath) "gate-$Group.json"
$gateJson | Set-Content -LiteralPath $localGate -Encoding utf8NoBOM
Save-AvdRunRecordStore -Store $store

if ($Json) { $gateJson }
else {
  foreach ($c in $checks) {
    $tag = if ($c.passed) { '[PASS]' } else { '[FAIL]' }
    Write-Host "  $tag $($c.id) $($c.name): $($c.detail)" -ForegroundColor $(if ($c.passed) { 'Green' } else { 'Red' })
  }
  Write-Host "Gate $(if ($allPassed) { 'PASSED' } else { 'FAILED' }): $($batch.batchId)/$Group ($localGate)." -ForegroundColor $(if ($allPassed) { 'Green' } else { 'Red' })
}
exit $(if ($allPassed) { 0 } else { 1 })
