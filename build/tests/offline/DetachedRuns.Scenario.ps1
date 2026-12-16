#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '../../..')
$work = Join-Path ([IO.Path]::GetTempPath()) "detached-scenario-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $work -Force | Out-Null

try {
  Import-Module (Join-Path $root 'build/tests/offline/AzMock.psm1') -Force
  $targetSub = '00000000-aaaa-bbbb-cccc-000000000001'
  $plumbingSub = '00000000-aaaa-bbbb-cccc-000000000099'
  $invFile = Join-Path $work 'inventory.json'
  @(@{ id = "/subscriptions/$targetSub/resourceGroups/rg-avdlz-dev-network"; type = 'microsoft.resources/subscriptions/resourcegroups'; resourceGroup = 'rg-avdlz-dev-network'; name = 'rg-avdlz-dev-network' }) |
    ConvertTo-Json | Set-Content $invFile

  $global:St.spend = @{
    inventoryFile = $invFile; monthToDate = 1.00; budgets = @(); runStore = $true
    devices = @(); automation = @{ runbook = 'Published'; schedules = @{}; jobSchedules = @{} }
  }
  $global:St.records = @{}
  $global:St.blobs = @{}
  $global:St.detached = @{
    guardSub = $plumbingSub; storeSub = $plumbingSub
    runnerPrincipalId = '11111111-aaaa-bbbb-cccc-111111111111'
    runnerClientId = '22222222-aaaa-bbbb-cccc-222222222222'
    guardPrincipalId = '33333333-aaaa-bbbb-cccc-333333333333'
    guardRunbook = 'Published'; schedules = @{}; jobSchedules = @{}; runnerRgs = @{}; containerGroups = @{}
    containerLogs = @{}; initialContainerState = 'Running'
  }

  $itemsDir = Join-Path $work 'items'
  $recsDir = Join-Path $work 'records'
  New-Item -ItemType Directory -Path $itemsDir, $recsDir -Force | Out-Null
  @{
    schema = 'sandbox-run/v1'; number = 1; purpose = 'Detached scenario test'; tests = 'Smoke test'
    kind = 'deploy'; source = 'contoso/lab-tests@' + ('a' * 40); region = 'centralus'; regionReason = ''
    shape = 'detached'; deploymentKey = 'k1'; ratePerHour = 0.67; fixedCost = 0.0; hours = 2
    estimateNote = 'manual'; unattended = $true; deploy = 'echo deploy'; test = 'echo test'
    teardown = 'echo teardown -DiscardLastCopy'; evidence = 'logs'; sandbox = 'sandbox-a'
  } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $itemsDir '1.json')

  $pinsFile = Join-Path $work 'pins.json'
  @{ ('contoso/lab-tests@' + ('a' * 40)) = @{ repo = 'contoso/lab-tests'; sha = ('a' * 40) } } | ConvertTo-Json | Set-Content $pinsFile

  $now = [datetime]'2026-12-14T12:00:00Z'
  $commitSha = ('b' * 40)
  $imgDigest = 'ghcr.io/avd-ops/runner@sha256:' + ('c' * 64)

  # 1. Build v2 detached batch (prices ACI 1x2 from AzMock retail prices).
  & (Join-Path $root 'scripts/ops/New-AvdSandboxBatch.ps1') -ItemsPath $itemsDir -PinsPath $pinsFile `
    -RecordsPath $recsDir -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub `
    -Sandbox 'sandbox-a' -BatchCap 20 -MonthlyCap 100 -RunCap 20 -MonthToDate 1.00 -Now $now `
    -Detached -RunnerCommit $commitSha -ContainerImageDigest $imgDigest | Out-Null

  $batchPath = (Get-ChildItem -Path (Join-Path $recsDir 'queue') -Recurse -Filter 'batch.json').FullName
  $batchDir = Split-Path $batchPath
  $batch = Get-Content $batchPath -Raw | ConvertFrom-Json -AsHashtable
  $batchMd = Get-Content (Join-Path $batchDir 'batch.md') -Raw
  "RESULT build schema=$($batch.schema) total=$($batch.total) runnerCost=$($batch.groups[0].detachedRunnerCost) hasNote=$($batchMd -match 'runner=aci:1x2:')"

  # 1b. Environment approval (-Via environment) writes local approval.json but skips guard approvals upload.
  $envDir = Join-Path $work 'env-approve'
  New-Item -ItemType Directory -Path $envDir -Force | Out-Null
  $envBatchPath = Join-Path $envDir 'batch.json'
  Copy-Item -LiteralPath $batchPath -Destination $envBatchPath -Force
  & (Join-Path $root 'scripts/ops/Approve-AvdSandboxBatch.ps1') -BatchPath $envBatchPath -Phrase "go batch $($batch.batchId) `$$('{0:N2}' -f $batch.total)" `
    -ApprovedBy 'ci-runner' -Via 'environment' -GuardSubscriptionId $plumbingSub -Now $now | Out-Null
  $envSaved = Test-Path -LiteralPath (Join-Path $envDir 'approval.json')
  $envInApprovals = ($null -ne $global:St.blobs) -and $global:St.blobs.ContainsKey("approvals/$($batch.batchId)/approval.json")
  "RESULT approve-env saved=$envSaved inApprovals=$envInApprovals"

  # 2. Approve batch -> writes approval.json in records AND guard approvals store.
  & (Join-Path $root 'scripts/ops/Approve-AvdSandboxBatch.ps1') -BatchId $batch.batchId -Phrase "go batch $($batch.batchId) `$$('{0:N2}' -f $batch.total)" `
    -ApprovedBy 'operator' -Via 'cloudshell' -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub `
    -RecordsPath $recsDir -Now $now | Out-Null
  $inApprovals = $global:St.blobs.ContainsKey("approvals/$($batch.batchId)/approval.json")
  "RESULT approve inApprovals=$inApprovals"

  # 3. Gate negative test (shared key true + blob delete) -> FAIL exit 1, then clean -> PASS exit 0.
  $global:St.detached.allowSharedKey = $true
  $global:St.detached.runnerBlobDataActions = @('Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read', 'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/delete')
  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Test-AvdDetachedGate.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir -SkipHealth | Out-Null
  "RESULT gate-bad EXIT=$LASTEXITCODE"

  $global:St.detached.Remove('allowSharedKey')
  $global:St.detached.Remove('runnerBlobDataActions')
  $global:St.detached.omitStoreCostReader = $true
  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Test-AvdDetachedGate.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir -SkipHealth | Out-Null
  "RESULT gate-no-cost-reader EXIT=$LASTEXITCODE"

  $global:St.detached.Remove('omitStoreCostReader')
  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Test-AvdDetachedGate.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir -SkipHealth | Out-Null
  $gateStored = $global:St.blobs.ContainsKey("approvals/$($batch.batchId)/gate-G1.json")
  "RESULT gate-good EXIT=$LASTEXITCODE stored=$gateStored"

  # 4. Failed-start before claim -> $0.00 unapproved failed-start + hold-1.json + P2 blocks until Clear-AvdDetachedHold.
  $global:St.detached.failAciPut = $true
  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Start-AvdDetachedRun.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir | Out-Null
  $fsExit = $LASTEXITCODE
  $fsExists = Test-Path (Join-Path $batchDir 'failed-start-G1.json')
  $fsCost = if ($fsExists) { (Get-Content (Join-Path $batchDir 'failed-start-G1.json') -Raw | ConvertFrom-Json).actualCost } else { -1 }
  $holdCreated = $global:St.blobs.ContainsKey('approvals/hold-1.json')
  "RESULT failed-start EXIT=$fsExit exists=$fsExists cost=$fsCost hold=$holdCreated rgs=$($global:St.detached.runnerRgs.Count) sched=$($global:St.detached.schedules.Count) dlSched=$($global:St.spend.automation.schedules.Count)"

  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Test-AvdDetachedGate.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir -SkipHealth | Out-Null
  "RESULT gate-held EXIT=$LASTEXITCODE"

  & (Join-Path $root 'scripts/ops/Clear-AvdDetachedHold.ps1') -Item 1 -Reason 'Verified quota and retry' -GuardSubscriptionId $plumbingSub -SubscriptionId $targetSub | Out-Null
  "RESULT hold-cleared present=$($global:St.blobs.ContainsKey('approvals/hold-1.json'))"

  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Test-AvdDetachedGate.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir -SkipHealth | Out-Null
  "RESULT gate-after-clear EXIT=$LASTEXITCODE"

  # 5. Start cleanly: check zero secrets in ACI env, verify heartbeat & wait succeeds.
  $global:St.detached.failAciPut = $false
  $runnerRg = ("rg-avdlz-runner-$($batch.batchId)-G1").ToLowerInvariant()
  $cgName = ("aci-avdlz-runner-$($batch.batchId)-G1").ToLowerInvariant()
  $global:St.blobs["detached-logs/queue/$($batch.batchId)/G1/heartbeat.json"] = (@{
      schema = 'detached-heartbeat/v1'; batchId = $batch.batchId; group = 'G1'; phase = 'smoke-passed'
      heartbeatAt = (Get-Date).ToUniversalTime().ToString('o')
    } | ConvertTo-Json)
  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Start-AvdDetachedRun.ps1') -BatchId $batch.batchId -Group 'G1' -MonthlyCap 100 -RunCap 20 `
    -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir | Out-Null
  $cgCreated = $global:St.detached.containerGroups["$runnerRg/$cgName"]
  $envNames = ($cgCreated.properties.containers[0].properties.environmentVariables | ForEach-Object { $_.name }) -join ','
  $hasSecret = ($envNames -match 'TOKEN|SECRET|KEY|PAT|PASSWORD')
  $hasDigest = ($cgCreated.properties.containers[0].properties.environmentVariables | Where-Object { $_.name -eq 'CONTAINER_IMAGE_DIGEST' }).value -eq $imgDigest
  "RESULT start EXIT=$LASTEXITCODE guardSched=$($global:St.detached.schedules.Count) dlSched=$($global:St.spend.automation.schedules.Count) hasSecret=$hasSecret hasDigest=$hasDigest"

  # 6. Status shows Still billing (runner RG + active Layer 4 schedule).
  $statusJson = (& (Join-Path $root 'scripts/ops/Get-AvdSandboxBatchStatus.ps1') -BatchId $batch.batchId -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir -Json) -join "`n" | ConvertFrom-Json
  "RESULT status rgs=$($statusJson.stillBilling.runnerGroups.Count) scheds=$($statusJson.stillBilling.activeSchedules.Count)"

  # 7. Complete refuses while container is still Running.
  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Complete-AvdDetachedRun.ps1') -BatchId $batch.batchId -Group 'G1' -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir | Out-Null
  "RESULT collect-running EXIT=$LASTEXITCODE rgs=$($global:St.detached.runnerRgs.Count)"

  # 8. Simulate container finished with verified log + manifest SHA-256 + valid results-G1.json -> clean collection.
  $global:St.detached.containerGroups["$runnerRg/$cgName"].properties.instanceView.state = 'Terminated'
  $logText = "detached runner clean log`n"
  $tmpSha = Join-Path $work 'log.tmp'
  [IO.File]::WriteAllText($tmpSha, $logText)
  $logSha = (Get-FileHash -LiteralPath $tmpSha -Algorithm SHA256).Hash.ToLowerInvariant()
  $global:St.blobs["detached-logs/queue/$($batch.batchId)/G1/runner.log"] = $logText
  $global:St.blobs["detached-logs/queue/$($batch.batchId)/G1/runner-G1.manifest.json"] = (@{
      schema = 'detached-runner-manifest/v1'; batchId = $batch.batchId; group = 'G1'; exitCode = 0
      logSha256 = $logSha
    } | ConvertTo-Json)
  @{
    schema = 'sandbox-batch-results/v1'; batchId = $batch.batchId; group = 'G1'; approvedBy = 'operator'
    startedAt = '2026-12-14T12:00:00Z'; finishedAt = '2026-12-14T12:30:00Z'; outcome = 'passed'
    steps = @([ordered]@{ step = 'start'; item = 0; exitCode = 0 }, [ordered]@{ step = 'close'; item = 0; exitCode = 0 })
  } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $batchDir 'results-G1.json')

  $global:LASTEXITCODE = 0
  & (Join-Path $root 'scripts/ops/Complete-AvdDetachedRun.ps1') -BatchId $batch.batchId -Group 'G1' -SubscriptionId $targetSub -RunStoreSubscriptionId $plumbingSub -GuardSubscriptionId $plumbingSub -RecordsPath $recsDir | Out-Null
  "RESULT collect-clean EXIT=$LASTEXITCODE rgs=$($global:St.detached.runnerRgs.Count) scheds=$($global:St.detached.schedules.Count) dlSched=$($global:St.spend.automation.schedules.Count) holds=$($global:St.blobs.ContainsKey('approvals/hold-1.json'))"
}
finally {
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
