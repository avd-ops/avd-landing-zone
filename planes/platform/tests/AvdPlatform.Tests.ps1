#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

BeforeAll {
    $planeRoot = Split-Path -Parent $PSScriptRoot
}

Describe 'planes/platform Bicep alert paging parity' {
    It 'lints all Bicep templates with zero warnings or errors and compiles cleanly' {
        $bicepFiles = @(
            'bicep/main.bicep'
            'bicep/modules/alert-paging.bicep'
            'bicep/modules/staging-telemetry.bicep'
            'bicep/modules/workload-paging-bridge.bicep'
        )
        foreach ($rel in $bicepFiles) {
            $path = Join-Path $planeRoot $rel
            $sarifLines = az bicep lint --file $path --diagnostics-format sarif
            $LASTEXITCODE | Should -Be 0 -Because "bicep lint failed on $rel`: $($sarifLines -join "`n")"
            $sarif = ($sarifLines -join "`n") | ConvertFrom-Json
            $results = @($sarif.runs[0].results | Where-Object { $_ })
            $results.Count | Should -Be 0 -Because "Unexpected Bicep lint diagnostics on $rel`: $($results | ConvertTo-Json -Compress)"
        }
    }

    It 'compiles alert-paging module enforcing split-surface Flex Consumption, RBAC, and zero secrets' {
        $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) "avd-platform-ap-$([guid]::NewGuid()).json"
        try {
            $out = az bicep build --file (Join-Path $planeRoot 'bicep/modules/alert-paging.bicep') --outfile $tempOut 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
            $raw = Get-Content -Path $tempOut -Raw

            # Flex Consumption FC1 512 MB + Python 3.12 + alwaysReady empty by default
            $raw | Should -Match '"name"\s*:\s*"FC1"'
            $raw | Should -Match '"tier"\s*:\s*"FlexConsumption"'
            $raw | Should -Match '"instanceMemoryMB"\s*:\s*512'
            $raw | Should -Match '"name"\s*:\s*"python"'
            $raw | Should -Match '"allowSharedKeyAccess"\s*:\s*false'
            $raw | Should -Match '"defaultToOAuthAuthentication"\s*:\s*true'
            $raw | Should -Match '"enableRbacAuthorization"\s*:\s*true'

            # Easy Auth / UseAadAuth & Ack log suppression
            $raw | Should -Match '"unauthenticatedClientAction"\s*:\s*"Return401"'
            $raw | Should -Match '"unauthenticatedClientAction"\s*:\s*"RedirectToLoginPage"'
            $raw | Should -Match 'Microsoft\.Web/sites/config'
            $raw | Should -Match "'logs'"
            $raw | Should -Match '"httpLogs"'

            # Budgets, Action Groups, APRs, and Activity Log single-equals guards
            $raw | Should -Match 'ag-paging-webhook'
            $raw | Should -Match 'ag-paging-fallback-free'
            $raw | Should -Match 'ag-paging-canary'
            $raw | Should -Match 'ag-paging-budget-warn'
            $raw | Should -Match 'ag-paging-budget-stop'
            $raw | Should -Match 'apr-budget-halt'
            $raw | Should -Match 'apr-budget-halt-fallback'
            $raw | Should -Match 'Microsoft\.Web/sites/stop/action'
            $raw | Should -Match 'Microsoft\.Web/sites/delete'
            $raw | Should -Not -Match '"containsAny"'
            $raw | Should -Not -Match '"anyOf"'

            # Flex Consumption FC1 platform metrics only (Http5xx/Http401 are rejected by ARM on FC1)
            $raw | Should -Not -Match '"Http5xx"'
            $raw | Should -Not -Match '"Http401"'
            $raw | Should -Match '"OnDemandFunctionExecutionCount"'
            $raw | Should -Match '"OnDemandFunctionExecutionUnits"'
        }
        finally {
            if (Test-Path $tempOut) { Remove-Item $tempOut -Force }
        }
    }

    It 'compiles lab and usgov-lab parameter files via az bicep build-params' {
        foreach ($pfile in @('parameters/lab.bicepparam', 'parameters/usgov-lab.bicepparam')) {
            $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) "avd-platform-param-$([guid]::NewGuid()).json"
            try {
                $out = az bicep build-params --file (Join-Path $planeRoot $pfile) --outfile $tempOut 2>&1
                $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
                $doc = Get-Content -Path $tempOut -Raw | ConvertFrom-Json
                $doc.parameters.alwaysReadyHttpInstances.value | Should -Be 0
                $doc.parameters.storageReplicationType.value | Should -Be 'LRS'
                $doc.parameters.budgetStopAmount.value | Should -BeGreaterThan $doc.parameters.budgetWarnAmount.value
            }
            finally {
                if (Test-Path $tempOut) { Remove-Item $tempOut -Force }
            }
        }
    }
}

Describe 'Contracts, outputs export, and bundle pin verification' {
    It 'validates contracts/paging-python-pin.json against schema' {
        $pinFile = Join-Path $planeRoot 'contracts/paging-python-pin.json'
        $schemaFile = Join-Path $planeRoot 'contracts/paging-app-release-pin.schema.json'
        $ok = Test-Json -Path $pinFile -SchemaFile $schemaFile
        $ok | Should -BeTrue
    }

    It 'emits schema-valid redacted outputs and replaces accidental GUIDs' {
        $scriptPath = Join-Path $planeRoot 'scripts/Export-AvdPlatformPagingOutputs.ps1'
        $schemaFile = Join-Path $planeRoot 'contracts/avd-platform-paging-outputs.schema.json'
        $outPath = Join-Path ([System.IO.Path]::GetTempPath()) "avd-platform-out-$([guid]::NewGuid()).json"
        try {
            $res = & $scriptPath `
                -CloudProfile 'commercial' `
                -NamePrefix 'avd' `
                -StorageReplicationType 'LRS' `
                -AlwaysReadyEnabled $false `
                -StagingTelemetryEnabled $false `
                -IntakeAppName 'func-avd-paging-intake-00000000-0000-0000-0000-000000000099' `
                -AckAppName 'func-avd-paging-ack-abc123' `
                -GuardAppName 'func-avd-paging-guard-abc123' `
                -HubStorageName 'stavdhubabc123' `
                -AckStorageName 'stavdackabc123' `
                -OpsStorageName 'stavdopsabc123' `
                -KeyVaultName 'kv-avd-pg-abc123' `
                -ActionGroupNames @('/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Insights/actionGroups/ag-paging-webhook') `
                -OutputPath $outPath

            $res.appNames.intake | Should -Match '<redacted-guid>'
            $res.actionGroupNames | Should -Contain 'ag-paging-webhook'
            (Test-Json -Path $outPath -SchemaFile $schemaFile) | Should -BeTrue
        }
        finally {
            if (Test-Path $outPath) { Remove-Item $outPath -Force }
        }
    }

    It 'pins 64-hex SHA-256 digests and rejects mismatched zip digests' {
        $pin = Get-Content -Path (Join-Path $planeRoot 'contracts/paging-python-pin.json') -Raw | ConvertFrom-Json
        foreach ($appKey in @('intake', 'ack', 'guard')) {
            $pin.apps.$appKey.sha256 | Should -Match '^[0-9a-f]{64}$'
        }

        $scriptPath = Join-Path $planeRoot 'scripts/Install-AvdPlatformPaging.ps1'
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "avd-platform-zip-$([guid]::NewGuid())"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            Set-Content -Path (Join-Path $tempDir 'func-paging-intake-python.zip') -Value 'stub'
            { & $scriptPath -SubscriptionId '00000000-0000-0000-0000-000000000001' -ResourceGroupName 'rg-lab' -Location 'westus2' -BundleDirectory $tempDir -VerifyBundleOnly } | Should -Throw '*SHA-256 mismatch*'
        }
        finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Ordered Steps (1)-(6) teardown, lock recovery, and circuit breaker reset' {
    It 'blocks empty manifests and unexported deletions without -DiscardLastCopy or verified SHA-256' {
        $removeScript = Join-Path $planeRoot 'scripts/Remove-AvdPlatformPaging.ps1'
        { & $removeScript -ResourceManifest @{} -Confirm:$false } | Should -Throw '*ResourceManifest is empty*'

        $manifest = @{
            healthAlerts       = @('alert-http5xx')
            functionApps       = @('/sub/rg/sites/func-intake')
            servicePlans       = @('/sub/rg/serverfarms/asp-intake')
            storageAccounts    = @('/sub/rg/storageAccounts/stavdhub')
            budgetActionGroups = @('/sub/rg/actionGroups/ag-paging-budget-stop')
            budgets            = @('/sub/rg/budgets/budget-avd-paging-stop')
        }
        { & $removeScript -ResourceManifest $manifest -Confirm:$false } | Should -Throw '*Last-copy guard blocked teardown*'

        $backupFile = Join-Path ([System.IO.Path]::GetTempPath()) "avd-platform-bk-$([guid]::NewGuid()).json"
        Set-Content -Path $backupFile -Value '{"snapshot":true}'
        try {
            { & $removeScript -ResourceManifest $manifest -VerifiedBackupPath $backupFile -VerifiedBackupHash ('0' * 64) -Confirm:$false } | Should -Throw '*Backup integrity check failed*'
        }
        finally {
            Remove-Item -Path $backupFile -Force -ErrorAction SilentlyContinue
        }
    }

    It 'enforces Steps (1)->(6) teardown ordering and blocks Step (6) if leftovers remain' {
        $removeScript = Join-Path $planeRoot 'scripts/Remove-AvdPlatformPaging.ps1'
        $calls = [System.Collections.Generic.List[string]]::new()
        $manifest = @{
            healthAlerts       = @('a1')
            functionApps       = @('f1')
            servicePlans       = @('p1')
            workloadBridges    = @('w1')
            storageAccounts    = @('s1')
            keyVaults          = @('k1')
            budgetActionGroups = @('bag1')
            budgets            = @('b1')
        }
        $backupFile = Join-Path ([System.IO.Path]::GetTempPath()) "avd-platform-ok-$([guid]::NewGuid()).json"
        Set-Content -Path $backupFile -Value '{"ok":true}'
        $goodHash = (Get-FileHash -Path $backupFile -Algorithm SHA256).Hash
        try {
            $res = & $removeScript -ResourceManifest $manifest -VerifiedBackupPath $backupFile -VerifiedBackupHash $goodHash -InvokeStep {
                param($Step, $Target)
                $calls.Add("$Step`:$Target")
            } -CheckLeftovers { @() } -Confirm:$false

            $res.status | Should -Be 'completed'
            $calls[0] | Should -Be 'Step1-DisableHealthAlert:a1'
            $calls[1] | Should -Be 'Step2-StopFunctionApp:f1'
            $calls[2] | Should -Be 'Step3-DetachWorkload:w1'
            $calls[-2] | Should -Be 'Step6-DeleteBudgetActionGroup:bag1'
            $calls[-1] | Should -Be 'Step6-DeleteBudget:b1'

            {
                & $removeScript -ResourceManifest $manifest -DiscardLastCopy -InvokeStep { param($Step, $Target) } -CheckLeftovers { @('still-here') } -Confirm:$false
            } | Should -Throw '*Step (6) blocked*'
        }
        finally {
            Remove-Item -Path $backupFile -Force -ErrorAction SilentlyContinue
        }
    }

    It 'executes break-glass lock recovery and circuit-breaker reset cleanly' {
        $lockScript = Join-Path $planeRoot 'scripts/Invoke-AvdPlatformLockRecovery.ps1'
        $resetScript = Join-Path $planeRoot 'scripts/Reset-AvdPlatformCircuitBreaker.ps1'
        $dedup = 'a' * 64
        $lockRes = & $lockScript -HubStorageAccount 'stavdhubabc123' -DedupKey $dedup -WriteResolvedTombstone -ExecuteTableOp {
            param($OpName, $Account, $RowKey, $ReasonText, $TombstoneFlag)
            $null = $OpName, $Account, $ReasonText, $TombstoneFlag
            return "${RowKey}_inst1"
        } -Confirm:$false
        $lockRes.status | Should -Be 'archived'
        $lockRes.historyKey | Should -Be "${dedup}_inst1"

        $resetRes = & $resetScript -SubscriptionId '00000000-0000-0000-0000-000000000001' -ResourceGroupName 'rg-lab' -OpsStorageAccount 'stavdopsabc123' -AprIds @('apr1') -HealthRuleIds @('h1') -IntakeAppName 'func-in' -AckAppName 'func-ack' -ExecuteResetOp {
            param($StepName, $TargetId)
            $null = $StepName, $TargetId
        } -Confirm:$false
        $resetRes.status | Should -Be 'reset'
        $resetRes.steps[0] | Should -Be 'DisableApr:apr1'
        $resetRes.steps[-1] | Should -Be 'ClearBreaker:stavdopsabc123'
    }
}
