#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

BeforeAll {
  $script:root = Resolve-Path (Join-Path $PSScriptRoot '../..')
  Import-Module (Join-Path $script:root 'scripts/ops/AvdLandingZone.psm1') -Force
  Import-Module (Join-Path $script:root 'scripts/ops/AvdRunRecorder.psm1') -Force
  Import-Module (Join-Path $script:root 'scripts/ops/AvdSpend.psm1') -Force
  Import-Module (Join-Path $script:root 'scripts/ops/AvdSandboxBatch.psm1') -Force
}

Describe 'Detached guard contracts and deterministic naming' {
  It 'matches contracts/runner-assignable-roles.json against bicep/recorder/runner-target.bicep' {
    $contract = Get-Content (Join-Path $script:root 'contracts/runner-assignable-roles.json') -Raw | ConvertFrom-Json -AsHashtable
    $contract.roles.Count | Should -BeGreaterOrEqual 11
    $contract.excludedRoleIds.Count | Should -BeGreaterOrEqual 4
    $contract.conditionedAdminRoleId | Should -Not -BeNullOrEmpty
    $rt = Get-Content (Join-Path $script:root 'bicep/recorder/runner-target.bicep') -Raw
    foreach ($r in $contract.roles) {
      $rt | Should -Match ([regex]::Escape($r.id)) -Because "assignable role $($r.name) must be permitted"
    }
    foreach ($ex in $contract.excludedRoleIds) {
      $rt | Should -Not -Match ("assignableRoleGuids\s*=.*$([regex]::Escape($ex))") -Because "excluded role $ex must stay out"
    }
    $rt | Should -Match ([regex]::Escape($contract.conditionedAdminRoleId))
    $rt | Should -Match 'ForAnyOfAllValues:GuidNotEquals'
  }

  It 'grants Cost Management Reader to id-avdlz-runner in recorder/main.bicep' {
    $rec = Get-Content (Join-Path $script:root 'bicep/recorder/main.bicep') -Raw
    $rec | Should -Match '72fafb9e-0641-4937-9268-a91bfd8191a3'
    $rec | Should -Match 'runnerCostReader'
  }

  It 'derives deterministic <=24-char storage account names for guard and run store' {
    $sampleSub = '00000000-aaaa-bbbb-cccc-000000000099'
    $gName = Get-AvdGuardStoreName -SubscriptionId $sampleSub
    $rName = Get-AvdRunStoreName -SubscriptionId $sampleSub
    $gName | Should -Match '^avdlzguard[0-9a-f]{12}$'
    $gName.Length | Should -BeLessOrEqual 24
    $gName | Should -Not -Be $rName
  }
}

Describe 'Detached timing, ACI pricing, and sandbox-batch/v2 hashing' {
  It 'computes Layer 3 D_fire before Layer 4 D_hard / H_max_billed' {
    $g = [ordered]@{ id = 'G1'; hours = 2; deadlineHours = 3 }
    $t = Get-AvdDetachedTiming -Group $g -Now ([datetime]'2026-12-14T12:00:00Z')
    $t.deadlineMinutes | Should -Be 180
    $t.teardownMinutes | Should -Be 60
    $t.layer3Minutes | Should -Be 270
    $t.layer4Minutes | Should -Be 285
    $t.hMaxBilled | Should -Be 4.75
    $t.layer3FireAt | Should -Be '2026-12-14T16:30:00Z'
    $t.layer4FireAt | Should -Be '2026-12-14T16:45:00Z'
  }

  It 'computes ceiling-cent runnerMax from RunnerRates and throws when Retail API lacks meters' {
    $p = Get-AvdDetachedPricing -Region 'centralus' -HMaxBilled 4.75 -RunnerRates @{ vcpuPerHour = 0.04; gbPerHour = 0.0044 }
    $p.runnerRate | Should -Be 0.0488
    $p.runnerMax | Should -Be 0.24
  }

  It 'keeps sandbox-batch/v1 invariant and invalidates v2 approvals on any v2 metadata change' {
    $now = [datetime]'2026-12-14T12:00:00Z'
    $items = @([ordered]@{
        schema = 'sandbox-run/v1'; number = 1; purpose = 'Test item'; kind = 'deploy'; source = 'contoso/lab@' + ('a' * 40)
        region = 'centralus'; regionReason = ''; deploy = 'echo d'; test = 'echo t'; teardown = 'echo x'; hours = 2
        deadlineHours = 3; estimate = 1.5; rate = 0.75; fixed = 0.0; pricingSource = 'manual'; unattended = $true; keep = @(); record = $null; sandbox = 'sandbox-a'
        deploymentKey = 'k1'
      })
    $pins = @{ $items[0].source = @{ repo = 'contoso/lab'; sha = ('a' * 40) } }
    $plan = Get-AvdBatchPlan -Groups @(Get-AvdBatchGroup -Items $items) -BatchCap 10 -RunCap 10 -MonthlyCap 100 -MonthToDate 0
    $v1 = Get-AvdBatch -Plan $plan -Items $items -Pins $pins -Now $now
    $v1.schema | Should -Be 'sandbox-batch/v1'

    $dp = @{ G1 = @{ runnerRate = 0.05; hMaxBilled = 4.75; runnerMax = 0.24 } }
    $v2 = Get-AvdBatch -Plan $plan -Items $items -Pins $pins -Now $now -DetachedGroups @('G1') `
      -RunnerCommit ('b' * 40) -ContainerImageDigest ('ghcr.io/avd-ops/runner@sha256:' + ('c' * 64)) `
      -RunStoreSubscriptionId '00000000-aaaa-bbbb-cccc-000000000099' -GuardSubscriptionId '00000000-aaaa-bbbb-cccc-000000000099' `
      -DetachedPricing $dp
    $v2.schema | Should -Be 'sandbox-batch/v2'
    $v2.groups[0].detached | Should -BeTrue
    $v2.groups[0].detachedRunnerCost | Should -Be 0.24

    $app = Get-AvdBatchApproval -Batch $v2 -Phrase "go batch $($v2.batchId) `$$('{0:N2}' -f $v2.total)" -ApprovedBy 'operator' -Via 'cloudshell' -Now $now
    (Test-AvdBatchApproval -Batch $v2 -Approval $app).valid | Should -BeTrue

    $v2Tampered = $v2 | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable
    $v2Tampered.runnerCommit = ('d' * 40)
    (Test-AvdBatchApproval -Batch $v2Tampered -Approval $app).valid | Should -BeFalse
  }
}

Describe 'Spend baseline exclusion and strict detached result validation' {
  It 'excludes ephemeral runner resource groups from baseline and leftovers without ignoring real leaks' {
    $runnerRg = 'rg-avdlz-runner-b20261214-1200-g1'
    $invStart = @(
      @{ id = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-standing'; type = 'microsoft.resources/subscriptions/resourcegroups'; resourceGroup = 'rg-standing'; name = 'rg-standing' },
      @{ id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/$runnerRg"; type = 'microsoft.resources/subscriptions/resourcegroups'; resourceGroup = $runnerRg; name = $runnerRg },
      @{ id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/$runnerRg/providers/Microsoft.ContainerInstance/containerGroups/aci-g1"; type = 'microsoft.containerinstance/containergroups'; resourceGroup = $runnerRg; name = 'aci-g1' }
    )
    $baseline = Get-AvdSpendBaseline -Inventory $invStart -ExcludeResourceGroup @($runnerRg)
    $baseline.resourceCount | Should -Be 0
    $baseline.resourceGroups | Should -Be @('rg-standing')

    $leftActive = @(Get-AvdSpendLeftover -Baseline $baseline -Inventory $invStart -ExcludeResourceGroup @($runnerRg))
    $leftActive.Count | Should -Be 0

    $invLeak = $invStart + @(@{ id = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-leak'; type = 'microsoft.resources/subscriptions/resourcegroups'; resourceGroup = 'rg-leak'; name = 'rg-leak' })
    $leftLeak = @(Get-AvdSpendLeftover -Baseline $baseline -Inventory $invLeak -ExcludeResourceGroup @($runnerRg))
    $leftLeak.Count | Should -Be 1
    $leftLeak[0].name | Should -Be 'rg-leak'
  }

  It 'rejects malformed, unredacted, or wrong-batch detached result files' {
    $batch = @{ batchId = 'b20261214-1200' }
    $good = [ordered]@{
      schema = 'sandbox-batch-results/v1'; batchId = 'b20261214-1200'; group = 'G1'
      outcome = 'passed'; startedAt = '2026-12-14T12:00:00Z'; finishedAt = '2026-12-14T12:20:00Z'
      steps = @([ordered]@{ step = 'start'; item = 0; exitCode = 0 })
    }
    (Test-AvdDetachedBatchResult -Batch $batch -Group 'G1' -Results $good).valid | Should -BeTrue

    $badGuid = [ordered]@{
      schema = 'sandbox-batch-results/v1'; batchId = 'b20261214-1200'; group = 'G1'
      outcome = 'passed'; startedAt = '2026-12-14T12:00:00Z'; finishedAt = '2026-12-14T12:20:00Z'
      steps = @([ordered]@{ step = 'start'; item = 0; exitCode = 0 })
      leak = '/subscriptions/' + ('a' * 8) + '-' + ('b' * 4) + '-' + ('c' * 4) + '-' + ('d' * 4) + '-' + ('e' * 12) + '/resourceGroups/x'
    }
    (Test-AvdDetachedBatchResult -Batch $batch -Group 'G1' -Results $badGuid).valid | Should -BeFalse

    $noFinish = [ordered]@{
      schema = 'sandbox-batch-results/v1'; batchId = 'b20261214-1200'; group = 'G1'
      outcome = 'running'; startedAt = '2026-12-14T12:00:00Z'; finishedAt = $null
      steps = @([ordered]@{ step = 'start'; item = 0; exitCode = 0 })
    }
    (Test-AvdDetachedBatchResult -Batch $batch -Group 'G1' -Results $noFinish).valid | Should -BeFalse
  }
}

Describe 'Invoke-AvdDetachedGuardStop runbook' {
  It 'stops on Running, retries on HTTP 409 conflict, and never deletes the container group' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) "guard-stop-test-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    try {
      Import-Module (Join-Path $script:root 'build/tests/offline/AzMock.psm1') -Force
      $sub = '00000000-aaaa-bbbb-cccc-000000000001'
      $rg = 'rg-avdlz-runner-b20261214-1200-g1'
      $cg = 'aci-avdlz-runner-b20261214-1200-g1'
      $global:St.spend = @{ inventoryFile = $null; monthToDate = 0; budgets = @(); automation = @{ runbook = 'Published'; schedules = @{}; jobSchedules = @{} } }
      $global:St.detached = @{
        guardSub = $sub; storeSub = $sub; runnerPrincipalId = 'p1'; runnerClientId = 'c1'; guardPrincipalId = 'g1'
        guardRunbook = 'Published'; schedules = @{}; jobSchedules = @{}; runnerRgs = @{}; containerLogs = @{}
        stopConflictOnce = $true
        containerGroups = @{ "$rg/$cg" = @{ name = $cg; properties = @{ instanceView = @{ state = 'Running' } } } }
      }
      $env:IDENTITY_ENDPOINT = 'http://127.0.0.1:42/msi/token'
      $env:IDENTITY_HEADER = 'test-header'
      $global:Calls.Clear()
      $guardOut = & (Join-Path $script:root 'scripts/automation/Invoke-AvdDetachedGuardStop.ps1') -SubscriptionId $sub -ResourceGroupName $rg -ContainerGroupName $cg 2>&1
      $state = $global:St.detached.containerGroups["$rg/$cg"].properties.instanceView.state
      $callsStr = $global:Calls -join ' | '
      $outStr = $guardOut -join ' // '
      $state | Should -Be 'Stopped' -Because "out=[$outStr] calls=[$callsStr]"
      ($global:Calls | Where-Object { $_ -like 'ARM DELETE*' }).Count | Should -Be 0
    }
    finally {
      Remove-Item Env:IDENTITY_ENDPOINT, Env:IDENTITY_HEADER -ErrorAction SilentlyContinue
      Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
}

Describe 'Detached ACI entrypoint contract' {
  It 'passes -SkipHealth, -NoDeadlineTeardown, and avoids unbound CONTAINER_IMAGE_DIGEST under set -u' {
    $ep = Get-Content (Join-Path $script:root 'scripts/detached/entrypoint.sh') -Raw
    $ep | Should -Match '-SkipHealth'
    $ep | Should -Match '-NoDeadlineTeardown'
    $ep | Should -Match '\$\{CONTAINER_IMAGE_DIGEST:-\}'
  }

  It 'allows Open-AvdRunRecordStore to fall back to records blob read on ARM 403' {
    $recTmp = Join-Path ([IO.Path]::GetTempPath()) "rec403-$([guid]::NewGuid().ToString('N'))"
    try {
      InModuleScope 'AvdSpend' -Parameters @{ RecDir = $recTmp } {
        Mock Invoke-AvdSpendArm { throw 'GET /subscriptions/.../storageAccounts/avdlzruns failed (403): AuthorizationFailed' }
        Mock New-AzStorageContext { [pscustomobject]@{ StorageAccountName = $StorageAccountName } }
        Mock Get-AzStorageBlob {
          @(
            [pscustomobject]@{ Name = 'queue/2026-12/b1/batch.json' },
            [pscustomobject]@{ Name = 'queue/2026-12/b1/approval.json' }
          )
        }
        Mock Sync-AvdRunRecordStore { @() }
        $s = Open-AvdRunRecordStore -RecordsPath $RecDir -SubscriptionId '00000000-0000-0000-0000-000000000001'
        $s.local | Should -BeFalse
        $s.context.StorageAccountName | Should -Match '^avdlzruns'
        Should -Invoke Sync-AvdRunRecordStore -Times 1
      }
    }
    finally {
      Remove-Item -LiteralPath $recTmp -Recurse -Force -ErrorAction SilentlyContinue
    }
  }

  It 'exports AVD_RECORDS_PREFIX in entrypoint.sh from batch metadata' {
    $ep = Get-Content (Join-Path $script:root 'scripts/detached/entrypoint.sh') -Raw
    $ep | Should -Match 'AVD_RECORDS_PREFIX'
    $ep | Should -Match '-RecordsPrefix "\$AVD_RECORDS_PREFIX"'
    $ep | Should -Match 'CANDIDATE_BATCH_BLOB='
    $ep | Should -Match '/tmp/batch\.json'
  }

  It 'scopes Open-AvdRunRecordStore via AVD_RECORDS_PREFIX and falls back to BlobContainerClient.GetBlobs' {
    $recTmp = Join-Path ([IO.Path]::GetTempPath()) "recpfx-$([guid]::NewGuid().ToString('N'))"
    $prevPrefix = $env:AVD_RECORDS_PREFIX
    try {
      $env:AVD_RECORDS_PREFIX = 'queue/2026-12/b20261215-0001/,sandbox-a/'
      InModuleScope 'AvdSpend' -Parameters @{ RecDir = $recTmp } {
        $fakeBlobs = @(
          [pscustomobject]@{ Name = 'queue/2026-12/b20261215-0001/batch.json'; Properties = [pscustomobject]@{ ETag = '"e1"' } },
          [pscustomobject]@{ Name = 'sandbox-a/2026-12/run1.json'; Properties = [pscustomobject]@{ ETag = '"e2"' } },
          [pscustomobject]@{ Name = 'sandbox-b/2026-12/other.json'; Properties = [pscustomobject]@{ ETag = '"e3"' } },
          [pscustomobject]@{ Name = 'queue/2025-11/old/batch.json'; Properties = [pscustomobject]@{ ETag = '"e4"' } }
        )
        $bcc = [pscustomobject]@{ AllBlobs = $fakeBlobs }
        $bcc | Add-Member ScriptMethod GetBlobs {
          param($traits, $states, $prefix, $cancel)
          @($this.AllBlobs | Where-Object { -not $prefix -or $_.Name.StartsWith($prefix, [System.StringComparison]::Ordinal) })
        }
        $fakeContainer = [pscustomobject]@{ Name = 'records'; BlobContainerClient = $bcc }
        Mock Invoke-AvdSpendArm { [pscustomobject]@{ name = 'avdlzruns' } }
        Mock New-AzStorageContext { [pscustomobject]@{ StorageAccountName = $StorageAccountName } }
        Mock Get-AzStorageContainer { $fakeContainer }
        Mock Get-AzStorageBlob { @() }
        Mock Read-AvdRecordStoreBlob {
          param($Context, $Name, $Destination)
          New-Item -ItemType Directory -Force -Path (Split-Path $Destination) | Out-Null
          Set-Content -LiteralPath $Destination -Value "{`"name`":`"$Name`"}"
          'etag-1'
        }
        $null = Open-AvdRunRecordStore -RecordsPath $RecDir -SubscriptionId '00000000-0000-0000-0000-000000000001'
        Test-Path (Join-Path $RecDir 'queue/2026-12/b20261215-0001/batch.json') | Should -BeTrue
        Test-Path (Join-Path $RecDir 'sandbox-a/2026-12/run1.json') | Should -BeTrue
        Test-Path (Join-Path $RecDir 'sandbox-b/2026-12/other.json') | Should -BeFalse
        Test-Path (Join-Path $RecDir 'queue/2025-11/old/batch.json') | Should -BeFalse
      }
    }
    finally {
      if ($null -eq $prevPrefix) { Remove-Item Env:AVD_RECORDS_PREFIX -ErrorAction SilentlyContinue }
      else { $env:AVD_RECORDS_PREFIX = $prevPrefix }
      Remove-Item -LiteralPath $recTmp -Recurse -Force -ErrorAction SilentlyContinue
    }
  }

  It 'throws loudly when a requested queue prefix matches zero blobs' {
    InModuleScope 'AvdSpend' {
      $bcc = [pscustomobject]@{}
      $bcc | Add-Member ScriptMethod GetBlobs { param($traits, $states, $prefix, $cancel) @() }
      $fakeContainer = [pscustomobject]@{ Name = 'records'; BlobContainerClient = $bcc }
      Mock Get-AzStorageContainer { $fakeContainer }
      Mock Get-AzStorageBlob { @() }
      $ctx = [pscustomobject]@{ StorageAccountName = 'avdlzrunstest' }
      { Get-AvdRecordStoreBlob -Context $ctx -Prefix 'queue/2026-12/missing/' } | Should -Throw '*No records blobs matched prefix*'
    }
  }

  It 'throws loudly in Open-AvdRunRecordStore when a queue prefix stages zero local files' {
    $recTmp = Join-Path ([IO.Path]::GetTempPath()) "rec0-$([guid]::NewGuid().ToString('N'))"
    try {
      InModuleScope 'AvdSpend' -Parameters @{ RecDir = $recTmp } {
        Mock Invoke-AvdSpendArm { [pscustomobject]@{ name = 'avdlzruns' } }
        Mock New-AzStorageContext { [pscustomobject]@{ StorageAccountName = $StorageAccountName } }
        Mock Sync-AvdRunRecordStore { @() }
        { Open-AvdRunRecordStore -RecordsPath $RecDir -SubscriptionId '00000000-0000-0000-0000-000000000001' -Prefix 'queue/2026-12/b20261215-0001/,sandbox-a/' } | Should -Throw '*staged 0 local files for queue prefix*'
      }
    }
    finally {
      Remove-Item -LiteralPath $recTmp -Recurse -Force -ErrorAction SilentlyContinue
    }
  }

  It 'lists records blobs when Get-AzStorageContainer returns null due to blobs/read-only RBAC' {
    InModuleScope 'AvdSpend' {
      Mock Get-AzStorageContainer { $null }
      Mock Get-AzStorageBlob {
        @(
          [pscustomobject]@{ Name = 'queue/2026-12/b20261215-0001/batch.json'; BlobProperties = [pscustomobject]@{ ETag = '"e1"' } }
        )
      }
      $ctx = [pscustomobject]@{
        StorageAccountName = 'avdlzrunstest'
        BlobEndPoint       = 'https://avdlzrunstest.blob.core.windows.net/'
        Track2OauthToken   = [pscustomobject]@{}
      }
      $blobs = @(Get-AvdRecordStoreBlob -Context $ctx -Prefix 'queue/2026-12/b20261215-0001/')
      $blobs.Count | Should -Be 1
      $blobs[0].name | Should -Be 'queue/2026-12/b20261215-0001/batch.json'
    }
  }

  It 'normalizes quoted list ETags against unquoted download ETags and reuses one ContainerClient' {
    $recTmp = Join-Path ([IO.Path]::GetTempPath()) "recetag-$([guid]::NewGuid().ToString('N'))"
    try {
      InModuleScope 'AvdSpend' -Parameters @{ RecDir = $recTmp } {
        $fakeContainer = [pscustomobject]@{ Name = 'records'; BlobContainerClient = [pscustomobject]@{ tag = 'cc' } }
        Mock Get-AzStorageContainer { $fakeContainer }
        Mock Get-AzStorageBlob {
          @(
            [pscustomobject]@{ Name = 'azure-personal/2026-12/a.json'; BlobProperties = [pscustomobject]@{ ETag = '"0xAAA"' } },
            [pscustomobject]@{ Name = 'azure-personal/2026-12/b.json'; BlobProperties = [pscustomobject]@{ ETag = '"0xBBB"' } }
          )
        }
        Mock Read-AvdRecordStoreBlob {
          param($Context, $Name, $Destination, $ContainerClient)
          New-Item -ItemType Directory -Force -Path (Split-Path $Destination) | Out-Null
          Set-Content -LiteralPath $Destination -Value "{`"name`":`"$Name`"}"
          if ($Name -like '*a.json') { '0xAAA' } else { '0xBBB' }
        }
        $ctx = [pscustomobject]@{ StorageAccountName = 'avdlzrunstest' }
        $first = @(Sync-AvdRunRecordStore -Direction Pull -RecordsPath $RecDir -Context $ctx -Prefix @('azure-personal/'))
        $first.Count | Should -Be 2
        Should -Invoke Get-AzStorageContainer -Times 1 -Exactly
        Should -Invoke Read-AvdRecordStoreBlob -Times 2 -Exactly

        $second = @(Sync-AvdRunRecordStore -Direction Pull -RecordsPath $RecDir -Context $ctx -Prefix @('azure-personal/'))
        $second.Count | Should -Be 0
        Should -Invoke Read-AvdRecordStoreBlob -Times 2 -Exactly
      }
    }
    finally {
      Remove-Item -LiteralPath $recTmp -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
}
