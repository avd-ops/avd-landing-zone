BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
}

Describe 'avd-security Bicep control plane' {
    It 'compiles bicep/main.bicep without errors' {
        $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) "avd-security-main-$([guid]::NewGuid()).json"
        try {
            $output = az bicep build --file (Join-Path $repoRoot 'bicep/main.bicep') --outfile $tempOut 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
            Test-Path $tempOut | Should -BeTrue
            $compiled = Get-Content -Path $tempOut -Raw
            $compiled | Should -Match 'fe83a0eb-a853-422d-aac2-1bffd182c5d0'
            $compiled | Should -Match '0b60c0b2-2dc2-4e1c-b5c9-abbed971de53'
            $compiled | Should -Match 'c95b54ad-0614-4633-ab29-104b01235cbf'
            $compiled | Should -Match '"teardownManifest"\s*:'
            $compiled | Should -Not -Match '404c3081-a854-4457-ae30-26a93ef943f9'
            $doc = $compiled | ConvertFrom-Json
            $doc.parameters.denySessionHostEastWest.type | Should -Be 'bool'
            $doc.parameters.denySessionHostEastWest.defaultValue | Should -BeTrue
            $doc.outputs.eastWestIsolationEnabled.type | Should -Be 'bool'
            $doc.outputs.eastWestIsolationEnabled.value | Should -Be "[parameters('denySessionHostEastWest')]"
        }
        finally {
            if (Test-Path $tempOut) { Remove-Item $tempOut -Force }
        }
    }

    It 'embeds all four KQL files into compiled sentinel-analytics module' {
        $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) "avd-security-sentinel-$([guid]::NewGuid()).json"
        try {
            $output = az bicep build --file (Join-Path $repoRoot 'bicep/modules/sentinel-analytics.bicep') --outfile $tempOut 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
            $compiled = Get-Content -Path $tempOut -Raw
            $compiled | Should -Match 'WVDConnections'
            $compiled | Should -Match '270efc09-cd0d-444b-a71f-39af4910ec45'
            $compiled | Should -Match 'DeviceFileEvents'
            $compiled | Should -Match 'EventID == 4732'
        }
        finally {
            if (Test-Path $tempOut) { Remove-Item $tempOut -Force }
        }
    }

    It 'ships lab, enterprise, and usgov bicepparam files plus docs and teardown script' {
        Test-Path (Join-Path $repoRoot 'parameters/lab.bicepparam') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'parameters/enterprise.bicepparam') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'parameters/usgov-lab.bicepparam') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'parameters/near-zero-siem-lab.bicepparam') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'scripts/Remove-AvdSecurityTier.ps1') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'scripts/Test-AvdNearZeroSiemPreflight.ps1') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'scripts/Test-AvdBlobLogPath.ps1') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'docs/cost-model.md') | Should -BeTrue
        Test-Path (Join-Path $repoRoot 'docs/usgov-parity.md') | Should -BeTrue
    }

    It 'compiles near-zero SIEM Bicep modules and bicepparam with lab defaults and zero self-logging' {
        $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) "avd-nz-siem-$([guid]::NewGuid()).json"
        $paramOut = Join-Path ([System.IO.Path]::GetTempPath()) "avd-nz-param-$([guid]::NewGuid()).json"
        try {
            $out1 = az bicep build --file (Join-Path $repoRoot 'bicep/modules/near-zero-siem.bicep') --outfile $tempOut 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out1 -join "`n")
            $compiled = Get-Content -Path $tempOut -Raw
            $compiled | Should -Match '"allowSharedKeyAccess"\s*:\s*false'
            $compiled | Should -Match '"defaultAction"\s*:\s*"Deny"'
            $compiled | Should -Match '"bypass"\s*:\s*"AzureServices"'
            $compiled | Should -Match 'raw-logs'
            $compiled | Should -Match 'compacted-parquet'
            $compiled | Should -Match 'blobs/add/action'
            $compiled | Should -Match 'avd-siem-role'
            $compiled | Should -Match 'Microsoft\.Authorization/roleAssignments'
            $compiled | Should -Match 'compacted-writeonce'
            $compiled | Should -Match '"conditionVersion"\s*:\s*"2\.0"'
            $compiled | Should -Not -Match '"StorageWrite"'
            $compiled | Should -Match '"field"\s*:\s*"operationName"'
            $compiled | Should -Match '"field"\s*:\s*"operationName",\s*\r?\n\s*"equals"\s*:'
            $compiled | Should -Match 'Microsoft\.Authorization/roleAssignments/write'
            $compiled | Should -Not -Match '"containsAny"'
            $compiled | Should -Not -Match '"anyOf"'

            $out2 = az bicep build-params --file (Join-Path $repoRoot 'parameters/near-zero-siem-lab.bicepparam') --outfile $paramOut 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out2 -join "`n")
            $paramsDoc = Get-Content -Path $paramOut -Raw | ConvertFrom-Json
            $paramsDoc.parameters.enableSentinel.value | Should -BeFalse
            $paramsDoc.parameters.enableNearZeroSiem.value | Should -BeTrue
            $paramsDoc.parameters.enableRawLogsContainer.value | Should -BeFalse
            $paramsDoc.parameters.dailyQuotaGb.value | Should -Be '0.05'
        }
        finally {
            if (Test-Path $tempOut) { Remove-Item $tempOut -Force }
            if (Test-Path $paramOut) { Remove-Item $paramOut -Force }
        }
    }
}

Describe 'Near-zero SIEM preflight, path validation, and teardown' {
    It 'blocks enableSentinel when Defender portal, Data Lake, or attestation fails and throws on missing keys' {
        $scriptPath = Join-Path $repoRoot 'scripts/Test-AvdNearZeroSiemPreflight.ps1'
        { & $scriptPath -State @{} } | Should -Throw '*Required preflight state key missing*'

        $bad = & $scriptPath -EnableSentinel -AttestDefenderPortalState -DailyQuotaGb 0.05 -State @{
            defenderPortalLinked          = $false
            sentinelDataLakeAttached      = $true
            billingAccountReadAccess      = $true
            billingAccountExistingPaygGb  = 1.0
            activityLogAlertCount         = 82
            lakeSelfLoggingDetected       = $true
            budgetConfigured              = $true
        }
        $bad.passed | Should -BeFalse
        $bad.findings.Count | Should -Be 3

        $noAttest = & $scriptPath -EnableSentinel -DailyQuotaGb 0.05 -State @{
            defenderPortalLinked     = $null
            sentinelDataLakeAttached = $false
            billingAccountReadAccess = $true
            activityLogAlertCount    = 5
            lakeSelfLoggingDetected  = $false
            budgetConfigured         = $true
        }
        $noAttest.passed | Should -BeFalse
        $noAttest.findings.Count | Should -Be 2

        $noBilling = & $scriptPath -DailyQuotaGb 0.05 -State @{
            defenderPortalLinked     = $false
            sentinelDataLakeAttached = $false
            billingAccountReadAccess = $false
            activityLogAlertCount    = 5
            lakeSelfLoggingDetected  = $false
            budgetConfigured         = $true
        }
        $noBilling.passed | Should -BeTrue
        $noBilling.billingAccountHeadroomStatus | Should -Be 'warning-unverified-billing-read'
        $noBilling.recommendedDailyQuotaGb | Should -Be 0.02
    }

    It 'parses valid activity-log and resource-log PT1H.json paths and rejects invalid dates or traversal' {
        $scriptPath = Join-Path $repoRoot 'scripts/Test-AvdBlobLogPath.ps1'
        $actPath = 'insights-activity-logs/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/y=2026/m=12/d=13/h=04/m=00/PT1H.json'
        $actParsed = & $scriptPath -BlobPath $actPath
        $actParsed.valid | Should -BeTrue
        $actParsed.kind | Should -Be 'activity-log'
        $actParsed.container | Should -Be 'insights-activity-logs'
        $actParsed.day | Should -Be 13

        $goodPath = 'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/rg-avd-sec/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv-avd-01/y=2026/m=12/d=11/h=09/m=00/PT1H.json'
        $parsed = & $scriptPath -BlobPath $goodPath
        $parsed.valid | Should -BeTrue
        $parsed.kind | Should -Be 'resource-log'
        $parsed.container | Should -Be 'insights-logs-keyvault'
        $parsed.month | Should -Be 12
        $parsed.hour | Should -Be 9
        $parsed.azPrefixArg | Should -Match '^--prefix=resourceId=/SUBSCRIPTIONS/'

        foreach ($bad in @(
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/../PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/rg/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/{kv}/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/not-a-guid/RESOURCEGROUPS/rg/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/-bad/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-activity-logs/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/y=2026/m=02/d=31/h=04/m=00/PT1H.json'
        )) {
            { & $scriptPath -BlobPath $bad } | Should -Throw
        }
    }

    It 'enforces sole-copy SHA-256 verification, empty-manifest, legal-hold, and leftover checks in Remove-AvdNearZeroSiem.ps1' {
        $scriptPath = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        { & $scriptPath -ResourceManifest @{} -Confirm:$false -InvokeStep { } } | Should -Throw '*zero resources*'

        $called = [System.Collections.Generic.List[string]]::new()
        $manifest = @{
            diagnosticSettings     = @('sub-activity')
            activityLogAlerts      = @('avd-sec-admin-security-change')
            logAnalyticsWorkspaces = @('avd-sec-law')
            storageAccounts        = @('stavdsec')
            customRbacRoles        = @('compacted-writeonce')
            policyAssignments      = @('avd-sec-pol1')
            hasLockedImmutability  = $false
            hasLegalHolds          = $false
            sentinelOffboardLocked = $false
            operatorRbacVerified   = $true
            sentinelEnabled        = $false
        }

        { & $scriptPath -ResourceManifest $manifest -VerifiedBackupHash 'x' -Confirm:$false -InvokeStep { param($s, $t, $a) $called.Add($s) } } | Should -Throw '*VerifiedBackupPath*'
        { & $scriptPath -ResourceManifest $manifest -Confirm:$false -InvokeStep { param($s, $t, $a) $called.Add($s) } } | Should -Throw '*sole-copy*'
        $called.Count | Should -Be 0

        $tmpBackup = Join-Path ([System.IO.Path]::GetTempPath()) "avd-backup-$([guid]::NewGuid()).json"
        try {
            '{"ok":true}' | Set-Content -Path $tmpBackup -Encoding utf8NoBOM
            $sha = (Get-FileHash -Path $tmpBackup -Algorithm SHA256).Hash
            $res = & $scriptPath -ResourceManifest $manifest -VerifiedBackupPath $tmpBackup -VerifiedBackupHash $sha -Confirm:$false -InvokeStep { param($s, $t, $a) $called.Add($s) }
            $res.status | Should -Be 'completed'
            $called[0] | Should -Be 'Step1-Exporter'
            $called[1] | Should -Be 'Step2-Alert'
            $called[2] | Should -Be 'Step3-Sink'
            $called[-1] | Should -Be 'Step3-Identity'
        }
        finally {
            if (Test-Path $tmpBackup) { Remove-Item $tmpBackup -Force }
        }

        { & $scriptPath -ResourceManifest $manifest -DiscardLastCopy -Confirm:$false -InvokeStep { } -CheckLeftovers { @('leftover-setting') } } | Should -Throw '*leftover*'
        (Get-Content -Path $scriptPath -Raw) | Should -Match 'az monitor diagnostic-settings subscription delete[^\r\n]*--yes'
        (Get-Content -Path $scriptPath -Raw) | Should -Not -Match 'az policy assignment delete[^\r\n]*--ids'
        (Get-Content -Path $scriptPath -Raw) | Should -Match 'for \(\$poll = 1; \$poll -le 6; \$poll\+\+\)'

        $azLog = Join-Path ([System.IO.Path]::GetTempPath()) "avd-az-$([guid]::NewGuid()).log"
        $env:AVD_TEST_AZ_LOG = $azLog
        function az {
            Add-Content -Path $env:AVD_TEST_AZ_LOG -Value ($args -join ' ')
            $global:LASTEXITCODE = 0
        }
        try {
            $polId = '/subscriptions/11111111-2222-3333-4444-555555555555/providers/Microsoft.Authorization/policyAssignments/avd-sec-pol1'
            $polOnly = @{
                policyAssignments      = @($polId)
                hasLockedImmutability  = $false
                hasLegalHolds          = $false
                sentinelOffboardLocked = $false
                operatorRbacVerified   = $true
            }
            $polRes = & $scriptPath -ResourceManifest $polOnly -DiscardLastCopy -Confirm:$false -CheckLeftovers { @() }
            $polRes.status | Should -Be 'completed'
            (Get-Content -Path $azLog) | Should -Contain 'policy assignment delete --name avd-sec-pol1 --scope subscriptions/11111111-2222-3333-4444-555555555555'
        }
        finally {
            Remove-Item Function:\az -ErrorAction SilentlyContinue
            Remove-Item Env:AVD_TEST_AZ_LOG -ErrorAction SilentlyContinue
            if (Test-Path $azLog) { Remove-Item $azLog -Force }
        }
    }

    It 'protects pre-existing Standard Defender plans in Remove-AvdSecurityTier.ps1 and refuses empty snapshot' {
        $scriptPath = Join-Path $repoRoot 'scripts/Remove-AvdSecurityTier.ps1'
        { & $scriptPath -SubscriptionId '11111111-2222-3333-4444-555555555555' -WhatIf } | Should -Throw '*PreExistingTiers*'
        $whatIfOut = & $scriptPath -SubscriptionId '11111111-2222-3333-4444-555555555555' -PreExistingTiers @{
            VirtualMachines = 'Standard'
            KeyVaults       = 'Free'
            StorageAccounts = 'Free'
        } -Verbose -WhatIf 4>&1
        ($whatIfOut -join "`n") | Should -Match "Skipping Defender plan 'VirtualMachines'"
        ($whatIfOut -join "`n") | Should -Not -Match "Skipping Defender plan 'KeyVaults'"
    }
}

Describe 'Export-AvdSecurityOutputs.ps1' {
    It 'emits valid avd-security-outputs/v1 matching schema for commercial and usgov and redacts GUIDs' {
        $scriptPath = Join-Path $repoRoot 'scripts/Export-AvdSecurityOutputs.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-outputs.schema.json'
        $sampleId = '/subscriptions/11111111-2222-3333-4444-555555555555/providers/Microsoft.Authorization/policyAssignments/avd-sec-kv-softdelete-11111111-2222-3333-4444-555555555555'
        $nz = @{
            dailyQuotaGb                    = 0.05
            retentionDays                   = 31
            coldLakeEnabled                 = $true
            coldLakeSharedKeysDisabled      = $true
            coldLakeNetworkDefaultAction    = 'Deny'
            coldLakeContainers              = @('insights-activity-logs')
            compactionEnabled               = $false
            auxTablesEnabled                = $false
            activityLogAlertRulePreflightOk = $true
            defenderPortalLinked            = $null
            sentinelDataLakeAttached        = $null
            unsupportedInCloud              = @()
        }
        $result = & $scriptPath -CostProfile 'lab' -CloudProfile 'usgov' -DefenderPlansDeployed $false -DefenderTier 'Unchanged' -PolicyEffect 'Audit' -SentinelEnabled 'false' -PolicyAssignmentIds @($sampleId) -NearZeroSiem $nz

        $json = $result | ConvertTo-Json -Depth 6
        Test-Json -Json $json -SchemaFile $schemaPath | Should -BeTrue
        $result.cloudProfile | Should -Be 'usgov'
        $result.sentinelEnabled | Should -BeFalse
        $result.nearZeroSiem.dailyQuotaGb | Should -Be 0.05
        $result.policyAssignmentNames[0] | Should -Be 'avd-sec-kv-softdelete-<redacted-guid>'
        $json | Should -Not -Match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
    }

    It 'emits optional defensibleArchitecture block matching avd-security-outputs schema' {
        $scriptPath = Join-Path $repoRoot 'scripts/Export-AvdSecurityOutputs.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-outputs.schema.json'
        $da = @{
            egressDefaultDenyEnabled        = $true
            eastWestIsolationEnabled        = $true
            canaryEnabled                   = $true
            preauthorizedContainmentEnabled = $true
            containmentAutoRevertMinutes    = 15
            honeyHostPoolEnabled            = $true
            inSessionCanaryLureEnabled      = $true
            ghostTrapEnabled                = $false
            imdsBlockLabVerified            = $false
            quarantineHoldDefaultRetained   = $true
        }
        $result = & $scriptPath -DefensibleArchitecture $da
        $json = $result | ConvertTo-Json -Depth 6
        Test-Json -Json $json -SchemaFile $schemaPath | Should -BeTrue
        $result.defensibleArchitecture.eastWestIsolationEnabled | Should -BeTrue
        $result.defensibleArchitecture.containmentAutoRevertMinutes | Should -Be 15
        $result.defensibleArchitecture.honeyHostPoolEnabled | Should -BeTrue
        $result.defensibleArchitecture.inSessionCanaryLureEnabled | Should -BeTrue
        $result.defensibleArchitecture.ghostTrapEnabled | Should -BeFalse
        $result.defensibleArchitecture.imdsBlockLabVerified | Should -BeFalse
        $result.defensibleArchitecture.quarantineHoldDefaultRetained | Should -BeTrue
    }

    It 'rejects invalid NamePrefix values' {
        $scriptPath = Join-Path $repoRoot 'scripts/Export-AvdSecurityOutputs.ps1'
        { & $scriptPath -NamePrefix 'Contoso_Prod!' } | Should -Throw
    }
}

Describe 'Invoke-AvdSecurityAudit.ps1 (C11 facts mode)' {
    It 'evaluates a compliant C11 fact bundle as c11-facts mode with 6 pass and matches schema' {
        $scriptPath = Join-Path $repoRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-posture.schema.json'
        $c11 = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans = @{ VirtualMachines = 'Standard' }
                    policy        = @{ assignments = 6; doNotEnforce = 0 }
                    hostPools     = @(
                        @{
                            redirection  = @{ drives = 'off'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 4; trustedLaunch = 4; encryptionAtHost = 4; edrMissing = 0 }
                        }
                    )
                }
            )
        }

        $report = & $scriptPath -C11Facts $c11
        $json = $report | ConvertTo-Json -Depth 6
        Test-Json -Json $json -SchemaFile $schemaPath | Should -BeTrue
        $report.mode | Should -Be 'c11-facts'
        $report.summary.total | Should -Be 6
        $report.summary.pass | Should -Be 6
        $report.summary.fail | Should -Be 0
        $report.summary.unknown | Should -Be 0
    }

    It 'scores missing C11 telemetry as unknown and failing controls as fail' {
        $scriptPath = Join-Path $repoRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        $c11 = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans = @{ VirtualMachines = 'Free' }
                    policy        = @{ assignments = 0; doNotEnforce = 0 }
                    hostPools     = @(
                        @{
                            redirection  = @{ drives = 'on'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 2; trustedLaunch = 1; encryptionAtHost = $null; edrMissing = 1 }
                        }
                    )
                }
            )
        }

        $report = & $scriptPath -C11Facts $c11
        $report.mode | Should -Be 'c11-facts'
        $report.summary.total | Should -Be 6
        $report.summary.fail | Should -Be 5
        $report.summary.unknown | Should -Be 1
    }

    It 'evaluates near-zero SIEM C11 telemetry and enforces cap, query status, unknown states, and cold-lake isolation' {
        $scriptPath = Join-Path $repoRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-posture.schema.json'
        $c11Pass = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans   = @{ VirtualMachines = 'Standard' }
                    policy          = @{ assignments = 6; doNotEnforce = 0 }
                    storageAccounts = @(
                        @{ id = 'st-00000001'; isColdLake = $true; sharedKeyAccess = $false; selfTargetingDiagnostics = $false },
                        @{ id = 'st-fslogix'; isColdLake = $false; sharedKeyAccess = $true; selfTargetingDiagnostics = $false }
                    )
                    logAnalytics    = @{
                        dailyQuotaGb                 = 0.05
                        uncappedWorkspaces           = 0
                        quotaQueryStatus             = 'ok'
                        quotaSaturatedEvents         = 0
                        billingAccountHeadroomStatus = 'ok'
                        sentinelEnabled              = $false
                        defenderPortalLinked         = $false
                        sentinelDataLakeAttached     = $false
                    }
                    monitoring      = @{ activityLogAlerts = 4 }
                    hostPools       = @(
                        @{
                            redirection  = @{ drives = 'off'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 2; trustedLaunch = 2; encryptionAtHost = 2; edrMissing = 0 }
                        }
                    )
                }
            )
        }
        $okReport = & $scriptPath -C11Facts $c11Pass
        $okJson = $okReport | ConvertTo-Json -Depth 6
        Test-Json -Json $okJson -SchemaFile $schemaPath | Should -BeTrue
        $okReport.summary.total | Should -Be 10
        $okReport.summary.pass | Should -Be 10
        $okReport.nearZeroSiem.dailyQuotaGb | Should -Be 0.05
        $okReport.nearZeroSiem.uncappedWorkspaces | Should -Be 0
        $okReport.nearZeroSiem.quotaQueryStatus | Should -Be 'ok'
        $okReport.nearZeroSiem.quotaSaturatedDetected | Should -BeFalse

        $c11Fail = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans   = @{ VirtualMachines = 'Standard' }
                    policy          = @{ assignments = 6; doNotEnforce = 0 }
                    storageAccounts = @(
                        @{ id = 'st-00000001'; isColdLake = $true; sharedKeyAccess = $false; selfTargetingDiagnostics = $true }
                    )
                    logAnalytics    = @{
                        dailyQuotaGb                 = $null
                        uncappedWorkspaces           = 1
                        quotaQueryStatus             = 'failed'
                        quotaSaturatedEvents         = $null
                        billingAccountHeadroomStatus = 'ok'
                        sentinelEnabled              = $false
                        defenderPortalLinked         = $null
                        sentinelDataLakeAttached     = $null
                    }
                    monitoring      = @{ activityLogAlerts = 4 }
                    hostPools       = @(
                        @{
                            redirection  = @{ drives = 'off'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 2; trustedLaunch = 2; encryptionAtHost = 2; edrMissing = 0 }
                        }
                    )
                }
            )
        }
        $failReport = & $scriptPath -C11Facts $c11Fail
        $failJson = $failReport | ConvertTo-Json -Depth 6
        Test-Json -Json $failJson -SchemaFile $schemaPath | Should -BeTrue
        $failReport.summary.fail | Should -Be 2
        $failReport.summary.unknown | Should -Be 1
        $failReport.nearZeroSiem.dailyQuotaGb | Should -BeNullOrEmpty
        $failReport.nearZeroSiem.uncappedWorkspaces | Should -Be 1
        $failReport.nearZeroSiem.quotaQueryStatus | Should -Be 'failed'
        $failReport.nearZeroSiem.quotaSaturatedDetected | Should -BeNullOrEmpty
        $failReport.nearZeroSiem.defenderPortalLinked | Should -BeNullOrEmpty
        $failReport.nearZeroSiem.lakeSelfLoggingDetected | Should -BeTrue
    }
}

Describe 'Invoke-AvdSecurityAudit.ps1 (self-reported mode)' {
    It 'scores a fully compliant estate as 7 pass, 0 warn, 0 fail and matches schema' {
        $scriptPath = Join-Path $repoRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-posture.schema.json'
        $compliant = @{
            trustedLaunchEnabled                 = $true
            rdpRedirectionRestricted             = $true
            screenCaptureProtectionEnabled       = $true
            edrPresent                           = $true
            fslogixAvExclusionsConfigured        = $true
            keyVaultSoftDeleteAndPurgeProtection = $true
            rbacLeastPrivilegeVerified           = $true
        }

        $report = & $scriptPath -InputData $compliant
        $json = $report | ConvertTo-Json -Depth 6
        Test-Json -Json $json -SchemaFile $schemaPath | Should -BeTrue
        $report.mode | Should -Be 'self-reported'
        $report.summary.pass | Should -Be 7
        $report.summary.warn | Should -Be 0
        $report.summary.fail | Should -Be 0
    }

    It 'rejects string-coerced booleans like "false" and unknown keys' {
        $scriptPath = Join-Path $repoRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        $stringFalse = @{
            trustedLaunchEnabled                 = 'false'
            rdpRedirectionRestricted             = $true
            screenCaptureProtectionEnabled       = $true
            edrPresent                           = $true
            fslogixAvExclusionsConfigured        = $true
            keyVaultSoftDeleteAndPurgeProtection = $true
            rbacLeastPrivilegeVerified           = $true
        }
        { & $scriptPath -InputData $stringFalse } | Should -Throw
    }
}

Describe 'AOF defensible architecture modules and deterministic L1 containment (ADR 0047)' {
    BeforeAll {
        $script:subId = '00000000-0000-0000-0000-000000000001'
        $script:hpId = "/subscriptions/$script:subId/resourceGroups/rg-avd-pool/providers/Microsoft.DesktopVirtualization/hostPools/hp-avd-01"
        $script:vm1Id = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Compute/virtualMachines/vm-sh-01"
        $script:vm2Id = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Compute/virtualMachines/vm-sh-02"
        $script:nic1Id = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Network/networkInterfaces/nic-sh-01"
        $script:origNsgId = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Network/networkSecurityGroups/nsg-hosts"
        $script:qNsgId = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Network/networkSecurityGroups/nsg-avd-sec-quarantine"
        $script:aaId = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Automation/automationAccounts/aa-avd-sec-contain"
        $script:stateAaId = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.Automation/automationAccounts/aa-avd-sec-state"
        $script:alert1Id = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.AlertsManagement/alerts/11111111-1111-1111-1111-111111111111"
        $script:alert2Id = "/subscriptions/$script:subId/resourceGroups/rg-avd-hosts/providers/Microsoft.AlertsManagement/alerts/22222222-2222-2222-2222-222222222222"
        $script:containmentScript = Join-Path $repoRoot 'scripts/Invoke-AvdHostContainment.ps1'
        $script:now = [datetime]::Parse('2026-12-20T12:00:00Z').ToUniversalTime()
        $global:AvdTrackAIds = @{
            hpId      = $script:hpId
            vm1Id     = $script:vm1Id
            vm2Id     = $script:vm2Id
            nic1Id    = $script:nic1Id
            aaId      = $script:aaId
            stateAaId = $script:stateAaId
        }

        $script:createdAzTokenStub = $false
        if (-not (Get-Command -Name 'Get-AzAccessToken' -ErrorAction SilentlyContinue)) {
            function global:Get-AzAccessToken { param([string] $ResourceUrl, [string] $ErrorAction) return @{ Token = 'fake-token' } }
            $script:createdAzTokenStub = $true
        }
        $script:createdAutoVarStub = $false
        if (-not (Get-Command -Name 'Get-AutomationVariable' -ErrorAction SilentlyContinue)) {
            function global:Get-AutomationVariable { param([string] $Name) return $null }
            $script:createdAutoVarStub = $true
        }

        function script:New-FakeArmState {
            param(
                [hashtable] $Vm1Tags = @{},
                [hashtable] $Vm2Tags = @{},
                [bool] $Vm1Allow = $true,
                [string] $Nic1NsgId = $script:origNsgId,
                [int] $NicCount = 1,
                [string] $Vm1Etag = '',
                [string] $FailOnMethod = '',
                [string] $RollbackFailOn = '',
                [int] $UsedJobMinutes = 0,
                [hashtable] $AlertResponses = @{},
                [hashtable] $StateVars = @{},
                [bool] $Throw412OnFirstTagPut = $false
            )
            $nics = @(
                @{ id = $script:nic1Id; properties = @{ primary = $true } }
            )
            if ($NicCount -gt 1) {
                $nics += @{ id = "$script:nic1Id-2"; properties = @{ primary = $false } }
            }
            $state = @{
                vm1Tags    = $Vm1Tags.Clone()
                vm2Tags    = $Vm2Tags.Clone()
                vm1Allow   = $Vm1Allow
                nic1NsgId  = $Nic1NsgId
                vm1Etag    = $Vm1Etag
                stateVars  = $StateVars.Clone()
                tagPutHits = 0
                paginateSh = $false
                writes     = [System.Collections.Generic.List[string]]::new()
            }
            $global:AvdTrackAFake = @{
                state = $state
                cfg   = @{
                    nics               = $nics
                    failOnMethod       = $FailOnMethod
                    rollbackFailOn     = $RollbackFailOn
                    usedJobMinutes     = $UsedJobMinutes
                    alertResponses     = $AlertResponses
                    throw412OnFirstPut = $Throw412OnFirstTagPut
                }
            }
            return $state
        }

        function script:Invoke-FakeRestHandler {
            param($Uri, $Method, $Headers, $ContentType, $Body)
            $cfg = $global:AvdTrackAFake.cfg
            $state = $global:AvdTrackAFake.state
            $ids = $global:AvdTrackAIds
            $pathAndQuery = ([uri]$Uri).PathAndQuery
            $bodyObj = if ($Body) { $Body | ConvertFrom-Json } else { $null }

            if ($Method -eq 'GET' -and $pathAndQuery -like "$($ids.vm1Id)`?*") {
                $res = @{ id = $ids.vm1Id; tags = $state.vm1Tags; properties = @{ networkProfile = @{ networkInterfaces = $cfg.nics } } }
                if ($state.vm1Etag) { $res['etag'] = $state.vm1Etag }
                return $res
            }
            if ($Method -eq 'GET' -and $pathAndQuery -like "$($ids.vm2Id)`?*") {
                return @{ id = $ids.vm2Id; tags = $state.vm2Tags; properties = @{ networkProfile = @{ networkInterfaces = @() } } }
            }
            if ($Method -eq 'GET' -and $pathAndQuery -like "$($ids.hpId)/sessionHosts`?*") {
                if ($state.paginateSh) {
                    if ($pathAndQuery -like '*skiptoken=page2*') {
                        return @{
                            value = @(
                                @{ name = 'hp-avd-01/vm-sh-01.contoso.com'; properties = @{ resourceId = $ids.vm1Id; status = 'Available'; allowNewSession = $state.vm1Allow } }
                            )
                        }
                    }
                    return @{
                        value    = @(
                            @{ name = 'hp-avd-01/vm-sh-02.contoso.com'; properties = @{ resourceId = $ids.vm2Id; status = 'Available'; allowNewSession = $true } }
                        )
                        nextLink = "https://management.azure.com$($ids.hpId)/sessionHosts?api-version=2024-04-03&skiptoken=page2"
                    }
                }
                return @{
                    value = @(
                        @{ name = 'hp-avd-01/vm-sh-01.contoso.com'; properties = @{ resourceId = $ids.vm1Id; status = 'Available'; allowNewSession = $state.vm1Allow } },
                        @{ name = 'hp-avd-01/vm-sh-02.contoso.com'; properties = @{ resourceId = $ids.vm2Id; status = 'Available'; allowNewSession = $true } }
                    )
                }
            }
            if ($Method -eq 'GET' -and $pathAndQuery -like "$($ids.nic1Id)`?*") {
                $props = @{}
                if ($state.nic1NsgId) { $props['networkSecurityGroup'] = @{ id = $state.nic1NsgId } }
                return @{ id = $ids.nic1Id; properties = $props }
            }
            if ($Method -eq 'GET' -and $pathAndQuery -like "$($ids.aaId)/usages`?*") {
                return @{ value = @(@{ name = @{ value = 'SubscriptionBasicJobRuntime' }; currentValue = $cfg.usedJobMinutes }) }
            }
            if ($Method -eq 'GET' -and $pathAndQuery -like "*/providers/Microsoft.AlertsManagement/alerts/*") {
                $alertKey = ($pathAndQuery -split '\?')[0]
                if ($cfg.alertResponses.ContainsKey($alertKey)) {
                    return $cfg.alertResponses[$alertKey]
                }
                throw "Alert not found: $alertKey"
            }
            if ($Method -eq 'GET' -and $pathAndQuery -like "$($ids.stateAaId)/variables/*") {
                $vName = (($pathAndQuery -split '\?')[0] -split '/')[-1]
                if ($state.stateVars.ContainsKey($vName)) {
                    return @{ name = $vName; properties = @{ value = $state.stateVars[$vName] } }
                }
                $ex = [System.InvalidOperationException]::new('Not Found')
                $ex.Data['StatusCode'] = 404
                throw $ex
            }
            if ($cfg.failOnMethod -and "$Method $pathAndQuery" -like "*$($cfg.failOnMethod)*") {
                throw "Injected ARM failure on $Method $pathAndQuery"
            }
            if ($cfg.rollbackFailOn -and "$Method $pathAndQuery" -like "*$($cfg.rollbackFailOn)*" -and $state.writes.Count -gt 1) {
                throw "Injected rollback failure on $Method $pathAndQuery"
            }
            if ($Method -eq 'PUT' -and $pathAndQuery -like "$($ids.vm1Id)/providers/Microsoft.Resources/tags/default*") {
                $state.tagPutHits++
                if ($cfg.throw412OnFirstPut -and $state.tagPutHits -eq 1) {
                    $ex = [System.InvalidOperationException]::new('PreconditionFailed (412)')
                    $ex.Data['StatusCode'] = 412
                    throw $ex
                }
                $state.writes.Add("$Method $pathAndQuery")
                $newMap = @{}
                foreach ($p in $bodyObj.properties.tags.PSObject.Properties) { $newMap[$p.Name] = [string]$p.Value }
                $state.vm1Tags = $newMap
                return @{}
            }
            if ($Method -eq 'PUT' -and $pathAndQuery -like "$($ids.stateAaId)/variables/*") {
                $vName = (($pathAndQuery -split '\?')[0] -split '/')[-1]
                $state.writes.Add("$Method $pathAndQuery")
                $state.stateVars[$vName] = [string]$bodyObj.properties.value
                return @{}
            }
            if ($Method -eq 'PATCH' -and $pathAndQuery -like "$($ids.hpId)/sessionHosts/*") {
                $state.writes.Add("$Method $pathAndQuery")
                $state.vm1Allow = [bool]$bodyObj.properties.allowNewSession
                return @{}
            }
            if ($Method -eq 'PUT' -and $pathAndQuery -like "$($ids.nic1Id)`?*") {
                $state.writes.Add("$Method $pathAndQuery")
                $nsgProp = $bodyObj.properties.PSObject.Properties['networkSecurityGroup']
                $state.nic1NsgId = if ($null -ne $nsgProp -and $null -ne $nsgProp.Value) { [string]$nsgProp.Value.id } else { '' }
                return @{}
            }
            if ($Method -eq 'PUT' -and $pathAndQuery -like "$($ids.aaId)/schedules/*") {
                $state.writes.Add("$Method $pathAndQuery")
                return @{}
            }
            if ($Method -eq 'PUT' -and $pathAndQuery -like "$($ids.aaId)/jobSchedules/*") {
                $state.writes.Add("$Method $pathAndQuery")
                return @{}
            }
            if ($Method -eq 'DELETE' -and $pathAndQuery -like "$($ids.aaId)/schedules/*") {
                $state.writes.Add("$Method $pathAndQuery")
                return @{}
            }
            throw "Unexpected ARM call: $Method $pathAndQuery"
        }

        function script:New-ValidSignals {
            param(
                [string] $VmId = $script:vm1Id,
                [string] $Trigger1 = 'DeterministicAlert',
                [string] $Trigger2 = 'DeterministicAlert',
                [string] $Cat1 = 'Host',
                [string] $Cat2 = 'Network',
                [datetime] $Ts1 = $script:now.AddMinutes(-2),
                [datetime] $Ts2 = $script:now.AddMinutes(-1)
            )
            return @{
                Primary   = @{ SourceCategory = $Cat1; ResourceId = $VmId; TimestampUtc = $Ts1.ToString('o'); TriggeredBy = $Trigger1 }
                Secondary = @{ SourceCategory = $Cat2; ResourceId = $VmId; TimestampUtc = $Ts2.ToString('o'); TriggeredBy = $Trigger2 }
            }
        }
    }

    BeforeEach {
        Mock Get-AzAccessToken { return @{ Token = 'fake-token' } }
        Mock Get-AutomationVariable {
            param([string] $Name)
            if ($Name -eq 'ImdsBlockLabVerified') { return $false }
            return $true
        }
        Mock Invoke-RestMethod { Invoke-FakeRestHandler -Uri $Uri -Method $Method -Headers $Headers -ContentType $ContentType -Body $Body }
    }

    AfterAll {
        Remove-Variable -Name 'AvdTrackAFake' -Scope Global -ErrorAction SilentlyContinue
        Remove-Variable -Name 'AvdTrackAIds' -Scope Global -ErrorAction SilentlyContinue
        if ($script:createdAzTokenStub) { Remove-Item Function:\Get-AzAccessToken -ErrorAction SilentlyContinue }
        if ($script:createdAutoVarStub) { Remove-Item Function:\Get-AutomationVariable -ErrorAction SilentlyContinue }
    }

    It 'compiles canary-deception.bicep and preauthorized-containment.bicep with IMDS deny, state account, and 3 least-privilege roles' {
        $tmpCanary = Join-Path ([System.IO.Path]::GetTempPath()) "avd-canary-$([guid]::NewGuid()).json"
        $tmpContain = Join-Path ([System.IO.Path]::GetTempPath()) "avd-contain-$([guid]::NewGuid()).json"
        try {
            $out1 = az bicep build --file (Join-Path $repoRoot 'bicep/modules/canary-deception.bicep') --outfile $tmpCanary 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out1 -join "`n")
            $cRaw = Get-Content -Path $tmpCanary -Raw
            $cRaw | Should -Match 'avd-security-canary'
            $cRaw | Should -Match 'enableRbacAuthorization'
            $cRaw | Should -Match 'Microsoft\.KeyVault/vaults/write'
            $cRaw | Should -Match 'Microsoft\.DesktopVirtualization/hostPools'
            $cRaw | Should -Match '"startVMOnConnect"\s*:\s*false'
            $cRaw | Should -Match '"publicNetworkAccess"\s*:\s*"Disabled"'
            $cRaw | Should -Match 'Microsoft\.DesktopVirtualization/hostPools/write'
            $cRaw | Should -Match 'Microsoft\.DesktopVirtualization/hostPools/sessionHosts/write'
            $cRaw | Should -Match 'Microsoft\.DesktopVirtualization/hostPools/delete'
            $cRaw | Should -Match 'Microsoft\.DesktopVirtualization/hostPools/retrieveRegistrationToken/action'
            $cRaw | Should -Match 'Microsoft\.Insights/dataCollectionRules'
            $cRaw | Should -Match 'Security!\*\[System\[\(EventID=4663\)\]\]'

            $out2 = az bicep build --file (Join-Path $repoRoot 'bicep/modules/preauthorized-containment.bicep') --outfile $tmpContain 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out2 -join "`n")
            $pRaw = Get-Content -Path $tmpContain -Raw
            $pRaw | Should -Match 'Deny-IMDS-Outbound'
            $pRaw | Should -Match '169\.254\.169\.254/32'
            $pRaw | Should -Match 'MonthlyJobMinutesBudget'
            $pRaw | Should -Match 'ContainmentEnabled'
            $pRaw | Should -Match 'ContainmentRunbookName'
            $pRaw | Should -Match 'ImdsBlockLabVerified'
            $pRaw | Should -Match 'RetainQuarantineNsgOnAutoRevert'
            $pRaw | Should -Match 'Microsoft\.Automation/automationAccounts/runbooks'
            $pRaw | Should -Match 'networkSecurityGroups/join/action'
            $pRaw | Should -Match 'containment-state'
            $pDoc = Get-Content -Path $tmpContain -Raw | ConvertFrom-Json
            $pDoc.parameters.imdsBlockLabVerified.type | Should -Be 'bool'
            $pDoc.parameters.imdsBlockLabVerified.defaultValue | Should -BeFalse
            $pDoc.parameters.retainQuarantineNsgOnAutoRevert.type | Should -Be 'bool'
            $pDoc.parameters.retainQuarantineNsgOnAutoRevert.defaultValue | Should -BeTrue
            $pDoc.outputs.imdsBlockLabVerified.value | Should -Be "[parameters('imdsBlockLabVerified')]"
            $pDoc.outputs.retainQuarantineNsgOnAutoRevert.value | Should -Be "[parameters('retainQuarantineNsgOnAutoRevert')]"
            $roles = @($pDoc.resources | Where-Object { $_.type -eq 'Microsoft.Authorization/roleDefinitions' })
            $roles.Count | Should -Be 3
            foreach ($role in $roles) {
                $acts = @($role.properties.permissions[0].actions)
                ($acts | Where-Object { $_ -like 'Microsoft.Authorization/*' -or $_ -eq 'Microsoft.Compute/virtualMachines/delete' -or $_ -eq 'Microsoft.Compute/virtualMachines/deallocate/action' }).Count | Should -Be 0
            }
            $hostActs = @($roles | Where-Object { $_.properties.roleName -like '*l1-host-containment*' }).properties.permissions[0].actions
            $hostActs | Should -Contain 'Microsoft.AlertsManagement/alerts/read'
            $schedActs = @($roles | Where-Object { $_.properties.roleName -like '*scheduler*' }).properties.permissions[0].actions
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/jobs/read'
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/usages/read'
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/schedules/delete'
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/variables/read'
            $schedActs | Should -Not -Contain 'Microsoft.Automation/automationAccounts/variables/write'
            $stateActs = @($roles | Where-Object { $_.properties.roleName -like '*l1-containment-state*' }).properties.permissions[0].actions
            $stateActs | Should -Contain 'Microsoft.Automation/automationAccounts/variables/read'
            $stateActs | Should -Contain 'Microsoft.Automation/automationAccounts/variables/write'
            $stateActs | Should -Contain 'Microsoft.Automation/automationAccounts/variables/delete'
            $stateActs.Count | Should -Be 3
        }
        finally {
            if (Test-Path $tmpCanary) { Remove-Item $tmpCanary -Force }
            if (Test-Path $tmpContain) { Remove-Item $tmpContain -Force }
        }
    }

    It 'refuses Isolate when authoritative Automation kill switch is false even if parameter is true' {
        $fake = New-FakeArmState
        $sigs = New-ValidSignals
        Mock Get-AutomationVariable { return $false }
        $res = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary `
            -ContainmentEnabled $true -NowUtc $script:now
        $res.status | Should -Be 'refused'
        $res.reason | Should -Be 'kill-switch-disabled'
        $fake.writes.Count | Should -Be 0
    }

    It 'refuses Isolate on job-minute breaker, LLM trigger, single signal, duplicate category, mismatch, stale signal, and invalid IDs (including newline and dot segments)' {
        $fake = New-FakeArmState
        $sigs = New-ValidSignals

        $rBudget = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -UsedMonthlyJobMinutes 400 -MonthlyJobMinutesBudget 400 -NowUtc $script:now
        $rBudget.reason | Should -Be 'job-minute-budget-exhausted'

        $llmSigs = New-ValidSignals -Trigger1 'LlmAgent'
        $rLlm = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $llmSigs.Primary -SecondarySignal $llmSigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rLlm.reason | Should -Be 'llm-trigger-forbidden'

        $rSingle = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -ContainmentEnabled $true -NowUtc $script:now
        $rSingle.reason | Should -Be 'single-signal'

        $dupSigs = New-ValidSignals -Cat1 'Host' -Cat2 'Host'
        $rDup = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $dupSigs.Primary -SecondarySignal $dupSigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rDup.reason | Should -Be 'duplicate-source-category'

        $misSigs = New-ValidSignals -VmId $script:vm2Id
        $rMis = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $misSigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rMis.reason | Should -Be 'signal-target-mismatch'

        $staleSigs = New-ValidSignals -Ts1 ($script:now.AddMinutes(-30))
        $rStale = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $staleSigs.Primary -SecondarySignal $staleSigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rStale.reason | Should -Be 'stale-signal'

        foreach ($badId in @(
                "$script:vm1Id;whoami",
                "$script:vm1Id`n",
                "/subscriptions/$script:subId/resourceGroups/../providers/Microsoft.Compute/virtualMachines/vm-sh-01",
                "/subscriptions/$script:subId/resourceGroups/./providers/Microsoft.Compute/virtualMachines/vm-sh-01",
                "/subscriptions/$script:subId/resourceGroups/rg-bad./providers/Microsoft.Compute/virtualMachines/vm-sh-01"
            )) {
            $rBadId = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $badId `
                -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
                -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
            $rBadId.reason | Should -Be 'invalid-resource-id' -Because "badId=[$badId]"
        }
    }

    It 'verifies server-side alert provenance and server-side Automation job-minute usage' {
        $sigs = New-ValidSignals
        $null = New-FakeArmState -UsedJobMinutes 420
        $rSrvBudget = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -AutomationAccountResourceId $script:aaId -MonthlyJobMinutesBudget 400 -NowUtc $script:now
        $rSrvBudget.reason | Should -Be 'job-minute-budget-exhausted'

        $badAlert = @{ properties = @{ essentials = @{ targetResource = $script:vm1Id; monitorService = 'UntrustedBot'; startDateTime = $script:now.AddMinutes(-2).ToString('o') } } }
        $goodAlert1 = @{ properties = @{ essentials = @{ targetResource = $script:vm1Id; monitorService = 'Log Alerts V2'; startDateTime = $script:now.AddMinutes(-2).ToString('o') } } }
        $goodAlert2 = @{ properties = @{ essentials = @{ targetResource = $script:vm1Id; monitorService = 'ActivityLog Administrative'; startDateTime = $script:now.AddMinutes(-1).ToString('o') } } }

        $null = New-FakeArmState -AlertResponses @{ $script:alert1Id = $badAlert; $script:alert2Id = $goodAlert2 }
        $rUnv = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -VerifyAlertProvenance -PrimaryAlertId $script:alert1Id -SecondaryAlertId $script:alert2Id -NowUtc $script:now
        $rUnv.reason | Should -Be 'unverified-alert-provenance'

        $null = New-FakeArmState -AlertResponses @{ $script:alert1Id = $goodAlert1; $script:alert2Id = $goodAlert2 }
        $rVer = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -VerifyAlertProvenance -PrimaryAlertId $script:alert1Id -SecondaryAlertId $script:alert2Id -NowUtc $script:now
        $rVer.status | Should -Be 'isolated'
    }

    It 'refuses Isolate on out-of-scope RG, exclusion tag, already-isolated, concurrency cap, availability floor, and HTTP 412 ETag race' {
        $sigs = New-ValidSignals

        $null = New-FakeArmState
        $rRg = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-other') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rRg.reason | Should -Be 'out-of-scope-rg'

        $null = New-FakeArmState -Vm1Tags @{ 'avd-containment-exclude' = 'true' }
        $rEx = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rEx.reason | Should -Be 'target-excluded'

        $null = New-FakeArmState -Vm1Tags @{ 'avd-quarantine-state' = 'isolated' }
        $rIso = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rIso.reason | Should -Be 'already-isolated'

        $null = New-FakeArmState -Vm2Tags @{ 'avd-quarantine-state' = 'isolated' }
        $rCon = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -MaxConcurrentQuarantined 1 -NowUtc $script:now
        $rCon.reason | Should -Be 'concurrency-limit-reached'

        $null = New-FakeArmState
        $rFloor = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -MinAvailableHosts 2 -NowUtc $script:now
        $rFloor.reason | Should -Be 'availability-floor-breach'

        $null = New-FakeArmState -Vm1Etag 'W/"etag-1"' -Throw412OnFirstTagPut $true
        $rRace = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rRace.status | Should -Be 'refused'
        $rRace.reason | Should -Be 'concurrency-race-detected'
    }

    It 'isolates via dedicated state store, enforces hold expiry <= 7d, reports rollback failures, and warns on Autoscale drain during revert' {
        $fake = New-FakeArmState
        $sigs = New-ValidSignals
        $iso = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -StateAutomationAccountId $script:stateAaId -AutoRevertMinutes 15 -MinAvailableHosts 1 -NowUtc $script:now
        $iso.status | Should -Be 'isolated'
        $iso.details.stateSource | Should -Be 'state-automation-account'
        $fake.stateVars.ContainsKey('avd-q-vm-sh-01') | Should -BeTrue
        $fake.vm1Allow | Should -BeFalse
        $fake.vm1Tags['avd-scaling-exclude'] | Should -Be 'true'
        $fake.vm1Tags['avd-quarantine-state'] | Should -Be 'isolated'
        $fake.nic1NsgId | Should -Be $script:qNsgId
        $fake.vm1Tags['avd-quarantine-prev-nsg'] | Should -Be $script:origNsgId
        $iso.l3Handoff.requiresHumanL3 | Should -BeTrue
        $iso.l3Handoff.readOnlyP4 | Should -BeTrue
        $iso.details.imdsBlockLabVerified | Should -BeFalse
        $iso.details.imdsFallbackRequired | Should -BeTrue
        $iso.details.retainQuarantineNsgOnAutoRevert | Should -BeTrue
        $wireServerIp = @('168', '63', '129', '16') -join '.'
        $imdsIp = @('169', '254', '169', '254') -join '.'
        $iso.details.imdsGuestFirewallFallback | Should -Match ([regex]::Escape($wireServerIp))
        $iso.details.imdsGuestFirewallFallback | Should -Match ([regex]::Escape($imdsIp))
        ($iso.warnings -join ' ') | Should -Match 'imdsBlockLabVerified=false'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Revoke-MgUserSignInSession'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'revokeSignInSessions'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'New-AzWvdRegistrationInfo'
        $iso.l3Handoff.cloudShellBlock | Should -Match '90 min'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'cp1'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'FSLogix snapshot'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Storage account access keys'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Billing Scope'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Key Vault Administrator'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Azure Automation'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Azure Bastion'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Azure Arc'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'CAP 6'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'CAP 7'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'CAP 8'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Tier 0 clean-room rebuild'
        $checklistText = ($iso.l3Handoff.checklist -join "`n")
        $checklistText | Should -Match 'revokeSignInSessions'
        $checklistText | Should -Match '90 minutes'
        $checklistText | Should -Match 'FSLogix snapshot'
        $checklistText | Should -Match 'Storage account access keys'
        $checklistText | Should -Match 'Billing Scope'
        $checklistText | Should -Match 'Tenant Root'
        $checklistText | Should -Match 'CAP 8'
        $checklistText | Should -Match 'Tier 0 clean-room rebuild'

        # SSRF ArmEndpoint refused
        $rSsrf = & $script:containmentScript -Action Status -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ArmEndpoint 'https://evil.example' -NowUtc $script:now
        $rSsrf.reason | Should -Be 'invalid-arm-endpoint'

        # Compensating rollback on partial failure during NIC PUT
        $fakeFail = New-FakeArmState -FailOnMethod "PUT $script:nic1Id"
        $rb = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rb.status | Should -Be 'rolled-back-on-error'
        $fakeFail.vm1Allow | Should -BeTrue
        $fakeFail.vm1Tags.ContainsKey('avd-quarantine-state') | Should -BeFalse

        # Compensating rollback failure surfaces explicit rollback-failed status
        $null = New-FakeArmState -FailOnMethod "PUT $script:nic1Id" -RollbackFailOn "PATCH $script:hpId/sessionHosts/"
        $rbFail = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:now
        $rbFail.status | Should -Be 'rollback-failed'
        $rbFail.reason | Should -Be 'manual-recovery-required'

        # Revert refused before expiry
        $global:AvdTrackAFake = @{
            state = $fake
            cfg   = @{ nics = @(@{ id = $script:nic1Id; properties = @{ primary = $true } }); failOnMethod = ''; rollbackFailOn = ''; usedJobMinutes = 0; alertResponses = @{}; throw412OnFirstPut = $false }
        }
        $rEarly = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -StateAutomationAccountId $script:stateAaId -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(5))
        $rEarly.reason | Should -Be 'not-expired'

        # Hold expiry validation: missing -> hold-expiry-invalid; >7d -> hold-expiry-invalid; valid <=7d -> held; past due -> hold-expired
        $fake.vm1Tags['avd-quarantine-hold'] = 'true'
        $rHoldMissing = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20))
        $rHoldMissing.status | Should -Be 'hold-expiry-invalid'

        $fake.vm1Tags['avd-quarantine-hold-expires-utc'] = $script:now.AddDays(10).ToString('o')
        $rHoldTooLong = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20))
        $rHoldTooLong.status | Should -Be 'hold-expiry-invalid'

        $fake.vm1Tags['avd-quarantine-hold-expires-utc'] = $script:now.AddDays(3).ToString('o')
        $rHoldValid = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20))
        $rHoldValid.status | Should -Be 'held'

        $fake.vm1Tags['avd-quarantine-hold-expires-utc'] = $script:now.AddMinutes(10).ToString('o')
        $rHoldExpired = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20))
        $rHoldExpired.status | Should -Be 'hold-expired'

        # Wave 3 default retains quarantine NSG and allowNewSession = false after AutoRevertMinutes expiry unless -VerifiedFalsePositiveClear or -ForceRevert is supplied
        $fake.vm1Tags.Remove('avd-quarantine-hold')
        $fake.vm1Tags.Remove('avd-quarantine-hold-expires-utc')
        $fake.vm1Tags.Remove('avd-quarantine-prev-nsg')
        $rHeldDefault = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -StateAutomationAccountId $script:stateAaId -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20))
        $rHeldDefault.status | Should -Be 'held'
        $rHeldDefault.reason | Should -Be 'quarantine-nsg-retained-awaiting-release'
        $rHeldDefault.details.quarantineNsgRetained | Should -BeTrue
        $rHeldDefault.details.allowNewSessionRestored | Should -BeFalse
        $fake.nic1NsgId | Should -Be $script:qNsgId
        $fake.vm1Allow | Should -BeFalse

        # Revert succeeds AFTER expiry with -VerifiedFalsePositiveClear even with kill switch FALSE, keeping allowNewSession = false, warning about Autoscale, and reading prev-nsg from state store
        $rRev = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -StateAutomationAccountId $script:stateAaId -ContainmentEnabled $false -VerifiedFalsePositiveClear -NowUtc ($script:now.AddMinutes(20))
        $rRev.status | Should -Be 'reverted'
        $rRev.details.releaseMechanism | Should -Be 'verified-false-positive-clear'
        $fake.nic1NsgId | Should -Be $script:origNsgId
        $fake.vm1Allow | Should -BeFalse
        $rRev.details.allowNewSessionRestored | Should -BeFalse
        ($rRev.warnings -join ' ') | Should -Match 'Autoscale'
        $fake.vm1Tags.ContainsKey('avd-quarantine-reverted-utc') | Should -BeTrue
        $fake.vm1Tags['avd-quarantine-state'] | Should -Be 'reverted-drained'

        # Post-revert cooldown prevents immediate re-isolation ping-pong
        $coolSigs = New-ValidSignals -Ts1 ($script:now.AddMinutes(21)) -Ts2 ($script:now.AddMinutes(22))
        $rCool = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $coolSigs.Primary -SecondarySignal $coolSigs.Secondary -ContainmentEnabled $true `
            -StateAutomationAccountId $script:stateAaId -NowUtc ($script:now.AddMinutes(23))
        $rCool.reason | Should -Be 'post-revert-cooldown'

        # Follow-up Revert without -ReadmitHost refuses; with -ReadmitHost restores allowNewSession and sets state normal
        $rAwait = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -StateAutomationAccountId $script:stateAaId -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(24))
        $rAwait.status | Should -Be 'refused'
        $rAwait.reason | Should -Be 'already-reverted-awaiting-readmit'

        $rReadmit = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -StateAutomationAccountId $script:stateAaId -ContainmentEnabled $false -ReadmitHost -NowUtc ($script:now.AddMinutes(25))
        $rReadmit.status | Should -Be 'reverted'
        $rReadmit.reason | Should -Be 'host-readmitted'
        $rReadmit.details.allowNewSessionRestored | Should -BeTrue
        $fake.vm1Allow | Should -BeTrue
        $fake.vm1Tags.ContainsKey('avd-quarantine-state') | Should -BeFalse

        # Session-host nextLink pagination discovers target VM on page 2
        $fake.paginateSh = $true
        $rPage = & $script:containmentScript -Action Status -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -StateAutomationAccountId $script:stateAaId -NowUtc ($script:now.AddMinutes(26))
        $rPage.status | Should -Be 'ok'
        $rPage.details.inHostPool | Should -BeTrue
        $rPage.details.quarantineState | Should -Be 'normal'
    }

    It 'blocks teardown when quarantine hold is active or Quarantine NSG remains attached' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        { & $rmScript -DiscardLastCopy -ResourceManifest @{ hasQuarantineHold = $true; canaryKeyVaults = @('kv-cn') } -InvokeStep { } } | Should -Throw '*avd-quarantine-hold=true*'
        { & $rmScript -DiscardLastCopy -ResourceManifest @{ quarantineNsgAttached = $true; quarantineNsgs = @('nsg-q') } -InvokeStep { } } | Should -Throw '*Quarantine NSG*'
    }

    It 'removes canaryDcrs before canaryHostPools in Remove-AvdNearZeroSiem.ps1' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        $order = New-Object 'System.Collections.Generic.List[string]'
        $res = & $rmScript -Confirm:$false -DiscardLastCopy -ResourceManifest @{
            canaryDcrs      = @('/subscriptions/sub1/resourceGroups/rg1/providers/Microsoft.Insights/dataCollectionRules/dcr-cn')
            canaryHostPools = @('/subscriptions/sub1/resourceGroups/rg1/providers/Microsoft.DesktopVirtualization/hostPools/hp-cn')
        } -InvokeStep {
            param($Step, $Target)
            $order.Add("$Step|$Target")
        }
        $res.status | Should -Be 'completed'
        $order.Count | Should -Be 2
        $order[0] | Should -BeLike 'Step2-Pipeline|*'
        $order[1] | Should -BeLike 'Step3-Sink|*'
    }

    It 'validates paths and identifiers in Set-AvdInSessionCanaryLure.ps1' {
        $lureScript = Join-Path $repoRoot 'scripts/Set-AvdInSessionCanaryLure.ps1'
        $safeWinPath = 'C:\ProgramData\AvdOpsCanary'
        { & $lureScript -CanaryDirectory '' } | Should -Throw '*empty*'
        { & $lureScript -CanaryDirectory 'relative\canary' } | Should -Throw '*absolute*'
        { & $lureScript -CanaryDirectory 'C:\ProgramData\..\AvdOpsCanary' } | Should -Throw '*traversal*'
        { & $lureScript -CanaryDirectory 'C:\' } | Should -Throw '*drive root*'
        { & $lureScript -CanaryDirectory 'C:\Windows\Temp\canary' } | Should -Throw '*Windows*'
        { & $lureScript -CanaryDirectory 'C:\Users\alice\canary' } | Should -Throw '*user profile*'
        { & $lureScript -CanaryDirectory $safeWinPath -HoneyKeyVaultName "kv-bad`n" } | Should -Throw '*HoneyKeyVaultName*'
        { & $lureScript -CanaryDirectory $safeWinPath -DecoyEndpointUri "https://canary-internal.contoso.invalid/ok`n" } | Should -Throw '*DecoyEndpointUri*'
    }

    It 'creates NotContentIndexed decoy lures with Defender exclusion and cleans up in Set-AvdInSessionCanaryLure.ps1' -Skip:(-not $IsWindows -or ((Split-Path -Parent $PSScriptRoot) -match '^([a-zA-Z]:)\\(Users|Windows)(\\|$)')) {
        $lureScript = Join-Path $repoRoot 'scripts/Set-AvdInSessionCanaryLure.ps1'
        $tempDir = Join-Path $repoRoot ".tmp-avd-lure-$([guid]::NewGuid())"
        $guidPattern = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
        $global:AvdTrackBLureCalls = @{ add = 0; remove = 0 }

        function Add-MpPreference {
            param([string]$ExclusionPath)
            $null = $ExclusionPath
            $global:AvdTrackBLureCalls.add++
        }
        function Remove-MpPreference {
            param([string]$ExclusionPath)
            $null = $ExclusionPath
            $global:AvdTrackBLureCalls.remove++
        }

        try {
            $created = & $lureScript -CanaryDirectory $tempDir -HoneyKeyVaultName 'kv-avd-cn-test' -ExcludeFromDefender
            $created.status | Should -Be 'configured'
            $whatIfCreate = & $lureScript -CanaryDirectory $tempDir -HoneyKeyVaultName 'kv-avd-cn-test' -WhatIf
            $whatIfCreate.status | Should -Be 'whatif'
            $whatIfRemove = & $lureScript -CanaryDirectory $tempDir -Remove -WhatIf
            $whatIfRemove.status | Should -Be 'whatif'
            $created.searchExcluded | Should -BeTrue
            $created.defenderExcluded | Should -BeTrue
            $created.xpathQuery | Should -Be 'Security!*[System[(EventID=4663)]]'
            $global:AvdTrackBLureCalls.add | Should -Be 1

            $dirAttr = (Get-Item -LiteralPath $tempDir -Force).Attributes
            (($dirAttr -band [System.IO.FileAttributes]::NotContentIndexed) -ne 0) | Should -BeTrue

            foreach ($f in $created.lureFiles) {
                Test-Path -LiteralPath $f -PathType Leaf | Should -BeTrue
                $fAttr = (Get-Item -LiteralPath $f -Force).Attributes
                (($fAttr -band [System.IO.FileAttributes]::ReadOnly) -ne 0) | Should -BeTrue
                (($fAttr -band [System.IO.FileAttributes]::NotContentIndexed) -ne 0) | Should -BeTrue
                (Get-Content -LiteralPath $f -Raw) | Should -Not -Match $guidPattern
            }

            $removed = & $lureScript -CanaryDirectory $tempDir -ExcludeFromDefender -Remove
            $removed.status | Should -Be 'removed'
            $global:AvdTrackBLureCalls.remove | Should -Be 1
            Test-Path -LiteralPath $tempDir | Should -BeFalse
        }
        finally {
            Remove-Variable -Name AvdTrackBLureCalls -Scope Global -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $tempDir) {
                Get-ChildItem -LiteralPath $tempDir -Force | ForEach-Object { $_.Attributes = [System.IO.FileAttributes]::Normal }
                Remove-Item -LiteralPath $tempDir -Force -Recurse
            }
        }
    }
}

Describe 'Ghost Trap canary fixture and Stage 3 Snap-Shut (ADR 0047 Track C)' {
    BeforeAll {
        $script:gtSub = '00000000-0000-0000-0000-000000000001'
        $script:gtRg = 'rg-avd-ghost-trap'
        $script:gtHpId = "/subscriptions/$($script:gtSub)/resourceGroups/$($script:gtRg)/providers/Microsoft.DesktopVirtualization/hostPools/hp-gt"
        $script:gtAgId = "/subscriptions/$($script:gtSub)/resourceGroups/$($script:gtRg)/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-gt"
        $script:gtVmId = "/subscriptions/$($script:gtSub)/resourceGroups/$($script:gtRg)/providers/Microsoft.Compute/virtualMachines/vm-gt"
        $script:gtNicId = "/subscriptions/$($script:gtSub)/resourceGroups/$($script:gtRg)/providers/Microsoft.Network/networkInterfaces/nic-gt"
        $script:gtOpenNsgId = "/subscriptions/$($script:gtSub)/resourceGroups/$($script:gtRg)/providers/Microsoft.Network/networkSecurityGroups/nsg-open"
        $script:gtSealNsgId = "/subscriptions/$($script:gtSub)/resourceGroups/$($script:gtRg)/providers/Microsoft.Network/networkSecurityGroups/nsg-seal"
        $script:gtUserOid = '11111111-1111-1111-1111-111111111111'
        $script:gtRaId = "$($script:gtAgId)/providers/Microsoft.Authorization/roleAssignments/22222222-2222-2222-2222-222222222222"
        $script:gtScript = Join-Path $repoRoot 'scripts/Invoke-AvdGhostTrapSnapShut.ps1'

        $global:AvdTrackCFake = @{
            killSwitch   = $true
            vmTags       = @{ 'avd-security-canary' = 'true'; 'avd-containment-exclude' = 'true' }
            nicNsgId     = $script:gtOpenNsgId
            nicEtag      = 'W/"etag-1"'
            calls        = @()
            raDeleted    = $false
            deallocated  = $false
            hpStartOnCon = $true
            vmPowerState = 'PowerState/deallocated'
            vmId         = $script:gtVmId
            nicId        = $script:gtNicId
            agId         = $script:gtAgId
            raId         = $script:gtRaId
            userOid      = $script:gtUserOid
            sealNsgId    = $script:gtSealNsgId
        }

        function Get-AutomationVariable {
            param([string]$Name)
            if ($Name -eq 'SnapShutEnabled') { return $global:AvdTrackCFake.killSwitch }
            return $null
        }

        function Invoke-AzRestMethod {
            param(
                [string]$Method,
                [string]$Path,
                [string]$Payload = '',
                [hashtable]$Headers = $null
            )
            $null = $Payload
            $null = $Headers
            $f = $global:AvdTrackCFake
            $f.calls += "$Method $Path"

            if ($Method -eq 'GET' -and $Path -like '*virtualMachines/vm-gt/instanceView*') {
                $body = @{ statuses = @(@{ code = $f.vmPowerState }) } | ConvertTo-Json -Depth 4 -Compress
                return @{ StatusCode = 200; Content = $body }
            }
            if ($Method -eq 'GET' -and $Path -like '*virtualMachines/vm-gt*') {
                $body = @{
                    id         = $f.vmId
                    tags       = $f.vmTags
                    properties = @{
                        networkProfile = @{
                            networkInterfaces = @(
                                @{ id = $f.nicId; properties = @{ primary = $true } }
                            )
                        }
                    }
                } | ConvertTo-Json -Depth 6 -Compress
                return @{ StatusCode = 200; Content = $body }
            }
            if ($Method -eq 'PATCH' -and $Path -like '*hostPools/hp-gt*') {
                $f.hpStartOnCon = $false
                return @{ StatusCode = 200; Content = '{}' }
            }
            if ($Method -eq 'GET' -and $Path -like '*Microsoft.Authorization/roleAssignments*') {
                $body = @{
                    value = @(
                        @{
                            id         = $f.raId
                            properties = @{
                                scope         = $f.agId
                                principalId   = $f.userOid
                                principalType = 'User'
                            }
                        }
                    )
                } | ConvertTo-Json -Depth 6 -Compress
                return @{ StatusCode = 200; Content = $body }
            }
            if ($Method -eq 'DELETE' -and $Path -like '*roleAssignments/*') {
                $f.raDeleted = $true
                return @{ StatusCode = 200; Content = '{}' }
            }
            if ($Method -eq 'GET' -and $Path -like '*networkInterfaces/nic-gt*') {
                $body = @{
                    location   = 'eastus'
                    etag       = $f.nicEtag
                    properties = @{
                        networkSecurityGroup = @{ id = $f.nicNsgId }
                        ipConfigurations     = @(@{ name = 'ipconfig1' })
                    }
                } | ConvertTo-Json -Depth 6 -Compress
                return @{ StatusCode = 200; Content = $body }
            }
            if ($Method -eq 'PUT' -and $Path -like '*networkInterfaces/nic-gt*') {
                $f.nicNsgId = $f.sealNsgId
                return @{ StatusCode = 200; Content = '{}' }
            }
            if ($Method -eq 'PUT' -and $Path -like '*virtualMachines/vm-gt/providers/Microsoft.Resources/tags/default*') {
                return @{ StatusCode = 200; Content = '{}' }
            }
            if ($Method -eq 'POST' -and $Path -like '*virtualMachines/vm-gt/deallocate*') {
                $f.deallocated = $true
                return @{ StatusCode = 202; Content = '{}' }
            }
            return @{ StatusCode = 404; Content = '{}' }
        }
    }

    BeforeEach {
        $global:AvdTrackCFake.killSwitch = $true
        $global:AvdTrackCFake.vmTags = @{ 'avd-security-canary' = 'true'; 'avd-containment-exclude' = 'true' }
        $global:AvdTrackCFake.nicNsgId = $script:gtOpenNsgId
        $global:AvdTrackCFake.calls = @()
        $global:AvdTrackCFake.raDeleted = $false
        $global:AvdTrackCFake.deallocated = $false
        $global:AvdTrackCFake.hpStartOnCon = $true
        $global:AvdTrackCFake.vmPowerState = 'PowerState/deallocated'
    }

    AfterAll {
        Remove-Variable -Name AvdTrackCFake -Scope Global -ErrorAction SilentlyContinue
    }

    It 'compiles canary-ghost-trap.bicep with zero peering, Open/Seal NSGs, isolated workspace/DCR, auto-shutdown, 3 alerts, and 3 least-privilege roles' {
        $tmpGt = Join-Path ([System.IO.Path]::GetTempPath()) "avd-gt-$([guid]::NewGuid()).json"
        try {
            $out = az bicep build --file (Join-Path $repoRoot 'bicep/modules/canary-ghost-trap.bicep') --outfile $tmpGt 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
            $gtRaw = Get-Content -Path $tmpGt -Raw
            $gtDoc = $gtRaw | ConvertFrom-Json

            $gtRaw | Should -Match 'avd-security-canary'
            $gtRaw | Should -Match 'avd-containment-exclude'
            $gtRaw | Should -Match 'avd-scaling-exclude'
            $gtRaw | Should -Not -Match 'virtualNetworkPeerings'
            $gtRaw | Should -Match 'Allow-WVD-Outbound-443'
            $gtRaw | Should -Match 'Allow-AAD-Outbound-443'
            $gtRaw | Should -Match 'Allow-AzureMonitor-Outbound-443'
            $gtRaw | Should -Match 'Allow-KMS-Outbound-1688'
            $gtRaw | Should -Match 'Deny-Storage-Outbound'
            $gtRaw | Should -Match 'Deny-AzureCloud-443-Outbound'
            $gtRaw | Should -Match 'Deny-IMDS-Outbound'
            $gtRaw | Should -Match 'Deny-WVD-Outbound'
            $gtRaw | Should -Match '169\.254\.169\.254/32'
            $gtRaw | Should -Match 'EventID=4688 or EventID=4663'
            $gtRaw | Should -Match 'EventID=4104'
            $gtRaw | Should -Match 'ComputeVmShutdownTask'
            $gtRaw | Should -Match 'Microsoft\.Compute/virtualMachines/start/action'
            $gtRaw | Should -Match 'Microsoft\.Compute/virtualMachines/runCommand/action'
            $gtRaw | Should -Match 'Microsoft\.Compute/virtualMachines/extensions/write'
            $gtRaw | Should -Match 'Microsoft\.Automation/automationAccounts/runbooks'
            $gtRaw | Should -Match 'SnapShutRunbookName'
            $gtRaw | Should -Match 'AADLoginForWindows'
            $gtRaw | Should -Match 'AzureMonitorWindowsAgent'
            $gtRaw | Should -Match 'Microsoft\.Insights/dataCollectionRuleAssociations'
            $gtRaw | Should -Match 'Microsoft\.Powershell'

            $roles = @($gtDoc.resources | Where-Object { $_.type -eq 'Microsoft.Authorization/roleDefinitions' })
            $roles.Count | Should -Be 3
            foreach ($role in $roles) {
                $acts = @($role.properties.permissions[0].actions)
                ($acts | Where-Object { $_ -eq 'Microsoft.Compute/virtualMachines/delete' -or $_ -eq 'Microsoft.Authorization/roleAssignments/write' }).Count | Should -Be 0
            }
            $ssActs = @($roles | Where-Object { $_.properties.roleName -like '*ghost-trap-snapshut*' }).properties.permissions[0].actions
            $ssActs | Should -Contain 'Microsoft.Compute/virtualMachines/deallocate/action'
            $ssActs | Should -Contain 'Microsoft.DesktopVirtualization/hostPools/write'
            $agActs = @($roles | Where-Object { $_.properties.roleName -like '*ghost-trap-appgroup-unassign*' }).properties.permissions[0].actions
            $agActs | Should -Contain 'Microsoft.Authorization/roleAssignments/read'
            $agActs | Should -Contain 'Microsoft.Authorization/roleAssignments/delete'
            $agActs.Count | Should -Be 2
            $gtSchedActs = @($roles | Where-Object { $_.properties.roleName -like '*ghost-trap-scheduler*' }).properties.permissions[0].actions
            $gtSchedActs | Should -Contain 'Microsoft.Automation/automationAccounts/schedules/write'
            $gtSchedActs | Should -Contain 'Microsoft.Automation/automationAccounts/schedules/delete'
            $gtSchedActs | Should -Contain 'Microsoft.Automation/automationAccounts/jobSchedules/write'
        }
        finally {
            if (Test-Path $tmpGt) { Remove-Item $tmpGt -Force }
        }
    }

    It 'refuses Snap-Shut when kill switch is off, trigger is LLM/agentic, RG is out of scope, or VM lacks canary tags' {
        $global:AvdTrackCFake.killSwitch = $false
        $rOff = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName $script:gtRg `
            -TrapMode ModeB -SnapShutEnabled $true
        $rOff.status | Should -Be 'refused'
        $rOff.reason | Should -Be 'kill-switch-disabled'
        $rOff.sealedUtc | Should -Be ''

        $global:AvdTrackCFake.killSwitch = $true
        $rLlm = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName $script:gtRg `
            -TrapMode ModeB -TriggerSource 'avd-swarm-llm' -SnapShutEnabled $true
        $rLlm.status | Should -Be 'refused'
        $rLlm.reason | Should -Be 'disallowed-trigger-source'

        $rRg = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName 'rg-other' `
            -TrapMode ModeB -SnapShutEnabled $true
        $rRg.status | Should -Be 'refused'
        $rRg.reason | Should -Be 'out-of-scope-resource-group'

        $global:AvdTrackCFake.vmTags = @{ 'avd-security-canary' = 'false' }
        $rTag = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName $script:gtRg `
            -TrapMode ModeB -SnapShutEnabled $true
        $rTag.status | Should -Be 'refused'
        $rTag.reason | Should -Be 'not-a-ghost-trap-vm'
    }

    It 'executes ModeA 5-step Snap-Shut with L3 Entra checklist and ModeB 4-step Snap-Shut' {
        $rA = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName $script:gtRg `
            -TrapMode ModeA -CanaryUserObjectId $script:gtUserOid -SnapShutEnabled $true `
            -MaxDeallocatePollSeconds 1 -DeallocatePollIntervalSeconds 0
        $rA.status | Should -Be 'sealed'
        $rA.sealedUtc | Should -Not -BeNullOrEmpty
        $rA.actionsCompleted.Count | Should -Be 5
        $rA.actionsCompleted[0] | Should -Be 'host-pool-start-vm-on-connect-disabled'
        $rA.actionsCompleted[1] | Should -Be 'appgroup-user-assignments-removed:1'
        $rA.actionsCompleted[2] | Should -Be 'seal-nsg-attached'
        $rA.actionsCompleted[3] | Should -Be 'vm-tagged-sealed'
        $rA.actionsCompleted[4] | Should -Be 'vm-deallocated'
        $gtChecklist = ($rA.l3OperatorChecklist -join "`n")
        $gtChecklist | Should -Match 'Revoke-MgUserSignInSession'
        $gtChecklist | Should -Match 'DART 4582026'
        $gtChecklist | Should -Match '90 minutes'
        $gtChecklist | Should -Match 'Key Vault Administrator'
        $gtChecklist | Should -Match 'Azure Automation'
        $gtChecklist | Should -Match 'CAP 6'
        $global:AvdTrackCFake.raDeleted | Should -BeTrue
        $global:AvdTrackCFake.deallocated | Should -BeTrue

        $global:AvdTrackCFake.raDeleted = $false
        $global:AvdTrackCFake.deallocated = $false
        $rB = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName $script:gtRg `
            -TrapMode ModeB -SnapShutEnabled $true `
            -MaxDeallocatePollSeconds 1 -DeallocatePollIntervalSeconds 0
        $rB.status | Should -Be 'sealed'
        $rB.actionsCompleted.Count | Should -Be 4
        $global:AvdTrackCFake.raDeleted | Should -BeFalse
        $global:AvdTrackCFake.deallocated | Should -BeTrue

        # Unconfirmed async HTTP 202 deallocation must fail rather than claiming vm-deallocated
        $global:AvdTrackCFake.vmPowerState = 'PowerState/running'
        $rUnconf = & $script:gtScript -HostPoolResourceId $script:gtHpId -ApplicationGroupResourceId $script:gtAgId `
            -TargetVmResourceId $script:gtVmId -SealNsgId $script:gtSealNsgId -AllowedResourceGroupName $script:gtRg `
            -TrapMode ModeB -SnapShutEnabled $true `
            -MaxDeallocatePollSeconds 1 -DeallocatePollIntervalSeconds 0
        $rUnconf.status | Should -Be 'failed'
        $rUnconf.reason | Should -Be 'vm-deallocate-not-confirmed'
        $rUnconf.sealedUtc | Should -Be ''
    }

    It 'enforces active-trap check, snapshot sole-copy guard, and 9-step Ghost Trap teardown order in Remove-AvdNearZeroSiem.ps1' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        { & $rmScript -Confirm:$false -DiscardLastCopy -ResourceManifest @{ hasActiveGhostTrap = $true; ghostTrapVms = @($script:gtVmId) } -InvokeStep { } } | Should -Throw '*Ghost Trap VMs remain active*'
        { & $rmScript -Confirm:$false -ResourceManifest @{ ghostTrapSnapshots = @('/subscriptions/s/resourceGroups/rg/providers/Microsoft.Compute/snapshots/snap-gt') } -InvokeStep { } } | Should -Throw '*sole-copy*'

        $order = New-Object 'System.Collections.Generic.List[string]'
        $res = & $rmScript -Confirm:$false -DiscardLastCopy -ResourceManifest @{
            ghostTrapVms        = @('/s/vm')
            ghostTrapNics       = @('/s/nic')
            ghostTrapDisks      = @('/s/disk')
            ghostTrapSnapshots  = @('/s/snap')
            ghostTrapNsgs       = @('/s/nsg')
            ghostTrapHostPools  = @('/s/hp')
            ghostTrapAppGroups  = @('/s/ag')
            ghostTrapWorkspaces = @('/s/ws')
            ghostTrapVnets      = @('/s/vnet')
        } -InvokeStep {
            param($Step, $Target)
            $order.Add("$Step|$Target")
        }
        $res.status | Should -Be 'completed'
        $order.Count | Should -Be 9
        $order[0] | Should -Be 'Step3-GhostTrap|/s/vm'
        $order[1] | Should -Be 'Step3-GhostTrap|/s/nic'
        $order[2] | Should -Be 'Step3-GhostTrap|/s/disk'
        $order[3] | Should -Be 'Step3-GhostTrap|/s/snap'
        $order[4] | Should -Be 'Step3-GhostTrap|/s/hp'
        $order[5] | Should -Be 'Step3-GhostTrap|/s/ag'
        $order[6] | Should -Be 'Step3-GhostTrap|/s/ws'
        $order[7] | Should -Be 'Step3-GhostTrap|/s/vnet'
        $order[8] | Should -Be 'Step3-GhostTrap|/s/nsg'

        # Role assignments must delete before role definitions even when manifest lists definition first
        $rbacOrder = New-Object 'System.Collections.Generic.List[string]'
        $rRbac = & $rmScript -Confirm:$false -DiscardLastCopy -ResourceManifest @{
            customRbacRoles = @(
                '/subscriptions/s/providers/Microsoft.Authorization/roleDefinitions/def1',
                '/subscriptions/s/providers/Microsoft.Authorization/roleAssignments/assign1'
            )
        } -InvokeStep {
            param($Step, $Target)
            $rbacOrder.Add("$Step|$Target")
        }
        $rRbac.status | Should -Be 'completed'
        $rbacOrder.Count | Should -Be 2
        $rbacOrder[0] | Should -BeLike '*roleAssignments*'
        $rbacOrder[1] | Should -BeLike '*roleDefinitions*'
    }

    It 'registers one-shot auto-revert schedule, rolls back schedule/NIC on failure, and deletes pending schedule on ForceRevert' {
        $containmentScript = Join-Path $repoRoot 'scripts/Invoke-AvdHostContainment.ps1'
        $now = [datetime]::Parse('2026-12-20T12:00:00Z').ToUniversalTime()
        $sub = '00000000-0000-0000-0000-000000000001'
        $rg = 'rg-avd-hosts'
        $hpId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.DesktopVirtualization/hostPools/hp-avd-01"
        $vm1Id = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Compute/virtualMachines/vm-sh-01"
        $vm2Id = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Compute/virtualMachines/vm-sh-02"
        $nic1Id = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Network/networkInterfaces/nic-sh-01"
        $qNsgId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Network/networkSecurityGroups/nsg-quarantine"
        $origNsgId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Network/networkSecurityGroups/nsg-hosts"
        $aaId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Automation/automationAccounts/aa-avd-contain"
        $stateAaId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Automation/automationAccounts/aa-avd-state"
        $rbName = 'rb-avd-sec-host-containment'
        $sigs = @{
            Primary   = @{ SourceCategory = 'Host'; ResourceId = $vm1Id; TimestampUtc = $now.AddMinutes(-2).ToString('o'); TriggeredBy = 'DeterministicAlert' }
            Secondary = @{ SourceCategory = 'Network'; ResourceId = $vm1Id; TimestampUtc = $now.AddMinutes(-1).ToString('o'); TriggeredBy = 'DeterministicAlert' }
        }
        $global:AvdP2State = @{
            nicNsgId      = $origNsgId
            vmAllow       = $true
            vmTags        = @{}
            stateVars     = @{}
            writes        = New-Object 'System.Collections.Generic.List[string]'
            failJobSched  = $false
        }
        $global:AvdP2Ids = @{ hpId = $hpId; vm1Id = $vm1Id; vm2Id = $vm2Id; nic1Id = $nic1Id; qNsgId = $qNsgId; origNsgId = $origNsgId; aaId = $aaId; stateAaId = $stateAaId }

        function Get-AutomationVariable {
            param([string]$Name)
            if ($Name -eq 'ContainmentEnabled') { return $true }
            return $null
        }
        function Get-AzAccessToken {
            param([string]$ResourceUrl)
            $null = $ResourceUrl
            return [pscustomobject]@{ Token = 'fake-test-token' }
        }
        function Invoke-RestMethod {
            param($Uri, $Method, $Headers, $ContentType, $Body)
            $null = $Headers; $null = $ContentType
            $st = $global:AvdP2State
            $id = $global:AvdP2Ids
            $pq = ([uri]$Uri).PathAndQuery
            $obj = if ($Body) { $Body | ConvertFrom-Json } else { $null }
            if ($Method -eq 'GET' -and $pq -like "$($id.vm1Id)`?*") {
                return @{ id = $id.vm1Id; tags = $st.vmTags; properties = @{ networkProfile = @{ networkInterfaces = @(@{ id = $id.nic1Id; properties = @{ primary = $true } }) } } }
            }
            if ($Method -eq 'GET' -and $pq -like "$($id.vm2Id)`?*") {
                return @{ id = $id.vm2Id; tags = @{}; properties = @{ networkProfile = @{ networkInterfaces = @() } } }
            }
            if ($Method -eq 'GET' -and $pq -like "$($id.hpId)/sessionHosts`?*") {
                return @{
                    value = @(
                        @{ name = 'hp-avd-01/vm-sh-01.contoso.com'; properties = @{ resourceId = $id.vm1Id; status = 'Available'; allowNewSession = $st.vmAllow } },
                        @{ name = 'hp-avd-01/vm-sh-02.contoso.com'; properties = @{ resourceId = $id.vm2Id; status = 'Available'; allowNewSession = $true } }
                    )
                }
            }
            if ($Method -eq 'GET' -and $pq -like "$($id.nic1Id)`?*") {
                return @{ id = $id.nic1Id; properties = @{ networkSecurityGroup = @{ id = $st.nicNsgId } } }
            }
            if ($Method -eq 'GET' -and $pq -like "$($id.aaId)/usages`?*") {
                return @{ value = @(@{ name = @{ value = 'SubscriptionBasicJobRuntime' }; currentValue = 10 }) }
            }
            if ($Method -eq 'GET' -and $pq -like "$($id.stateAaId)/variables/*") {
                $vn = (($pq -split '\?')[0] -split '/')[-1]
                if ($st.stateVars.ContainsKey($vn)) { return @{ name = $vn; properties = @{ value = $st.stateVars[$vn] } } }
                $ex = [System.InvalidOperationException]::new('Not Found'); $ex.Data['StatusCode'] = 404; throw $ex
            }
            if ($Method -eq 'PUT' -and $pq -like "$($id.aaId)/jobSchedules/*") {
                $st.writes.Add("PUT $pq")
                if ($st.failJobSched) { throw 'Injected jobSchedule failure' }
                return @{}
            }
            if ($Method -eq 'PUT' -and $pq -like "$($id.aaId)/schedules/*") {
                $st.writes.Add("PUT $pq"); return @{}
            }
            if ($Method -eq 'DELETE' -and $pq -like "$($id.aaId)/schedules/*") {
                $st.writes.Add("DELETE $pq"); return @{}
            }
            if ($Method -eq 'PUT' -and $pq -like "$($id.stateAaId)/variables/*") {
                $vn = (($pq -split '\?')[0] -split '/')[-1]
                $st.writes.Add("PUT $pq"); $st.stateVars[$vn] = [string]$obj.properties.value; return @{}
            }
            if ($Method -eq 'PUT' -and $pq -like "$($id.vm1Id)/providers/Microsoft.Resources/tags/default*") {
                $st.writes.Add("PUT $pq")
                $nm = @{}; foreach ($p in $obj.properties.tags.PSObject.Properties) { $nm[$p.Name] = [string]$p.Value }
                $st.vmTags = $nm; return @{}
            }
            if ($Method -eq 'PATCH' -and $pq -like "$($id.hpId)/sessionHosts/*") {
                $st.writes.Add("PATCH $pq"); $st.vmAllow = [bool]$obj.properties.allowNewSession; return @{}
            }
            if ($Method -eq 'PUT' -and $pq -like "$($id.nic1Id)`?*") {
                $st.writes.Add("PUT $pq"); $st.nicNsgId = [string]$obj.properties.networkSecurityGroup.id; return @{}
            }
            throw "Unexpected ARM call: $Method $pq"
        }

        try {
            $env:IDENTITY_HEADER = 'test-header'
            $env:IDENTITY_ENDPOINT = ''
            # 1. JobSchedule failure triggers full rollback including schedule delete and NIC NSG restore
            $global:AvdP2State.failJobSched = $true
            $rFail = & $containmentScript -Action Isolate -HostPoolResourceId $hpId -TargetVmResourceId $vm1Id `
                -QuarantineNsgId $qNsgId -AllowedResourceGroupNames @($rg) `
                -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary `
                -AutomationAccountResourceId $aaId -StateAutomationAccountId $stateAaId -RevertRunbookName $rbName `
                -ContainmentEnabled $true -NowUtc $now
            $rFail.status | Should -Be 'rolled-back-on-error'
            $global:AvdP2State.nicNsgId | Should -Be $origNsgId
            $global:AvdP2State.vmAllow | Should -BeTrue
            @($global:AvdP2State.writes | Where-Object { $_ -like "DELETE $aaId/schedules/*" }).Count | Should -Be 1

            # 2. Successful Isolate registers schedule + jobSchedule, and early ForceRevert deletes the pending schedule
            $global:AvdP2State.failJobSched = $false
            $global:AvdP2State.writes.Clear()
            $rOk = & $containmentScript -Action Isolate -HostPoolResourceId $hpId -TargetVmResourceId $vm1Id `
                -QuarantineNsgId $qNsgId -AllowedResourceGroupNames @($rg) `
                -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary `
                -AutomationAccountResourceId $aaId -StateAutomationAccountId $stateAaId -RevertRunbookName $rbName `
                -ContainmentEnabled $true -NowUtc $now
            $rOk.status | Should -Be 'isolated'
            $rOk.details.revertScheduleName | Should -BeLike 'revert-vm-sh-01-*'
            @($global:AvdP2State.writes | Where-Object { $_ -like "PUT $aaId/schedules/*" }).Count | Should -Be 1
            @($global:AvdP2State.writes | Where-Object { $_ -like "PUT $aaId/jobSchedules/*" }).Count | Should -Be 1

            $global:AvdP2State.writes.Clear()
            $rRev = & $containmentScript -Action Revert -HostPoolResourceId $hpId -TargetVmResourceId $vm1Id `
                -QuarantineNsgId $qNsgId -AllowedResourceGroupNames @($rg) `
                -AutomationAccountResourceId $aaId -StateAutomationAccountId $stateAaId -ForceRevert -NowUtc ($now.AddMinutes(3))
            $rRev.status | Should -Be 'reverted'
            @($global:AvdP2State.writes | Where-Object { $_ -like "DELETE $aaId/schedules/*" }).Count | Should -Be 1
        }
        finally {
            Remove-Item Env:\IDENTITY_HEADER -ErrorAction SilentlyContinue
            Remove-Variable -Name AvdP2State, AvdP2Ids -Scope Global -ErrorAction SilentlyContinue
        }
    }

    It 'discovers containment, canary, and Ghost Trap resources via teardownManifest in Remove-AvdNearZeroSiem.ps1' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        $global:AvdP2AzJson = @{
            properties = @{
                outputs = @{
                    teardownManifest = @{
                        value = @{
                            logAnalyticsWorkspaces = @('/s/law-siem', '/s/law-gt')
                            canaryKeyVaults        = @('/s/kv-cn')
                            canaryHostPools        = @('/s/hp-cn')
                            canaryDcrs             = @('/s/dcr-gt')
                            quarantineNsgs         = @('/s/nsg-q')
                            ghostTrapVms           = @('/s/vm-gt')
                            ghostTrapVnets         = @('/s/vnet-gt')
                            ghostTrapNsgs          = @('/s/nsg-gt')
                        }
                    }
                }
            }
        } | ConvertTo-Json -Depth 8 -Compress

        function az {
            $global:LASTEXITCODE = 0
            return $global:AvdP2AzJson
        }

        try {
            $steps = New-Object 'System.Collections.Generic.List[string]'
            $res = & $rmScript -Confirm:$false -DiscardLastCopy -DeploymentName 'dep-avd-sec' -NamePrefix 'avd-sec' -InvokeStep {
                param($Step, $Target)
                $steps.Add("$Step|$Target")
            }
            $res.status | Should -Be 'completed'
            $steps | Should -Contain 'Step1-Exporter|avd-sec-sub-activity'
            $steps | Should -Contain 'Step2-Pipeline|/s/dcr-gt'
            $steps | Should -Contain 'Step3-Sink|/s/kv-cn'
            $steps | Should -Contain 'Step3-Sink|/s/hp-cn'
            $steps | Should -Contain 'Step3-Network|/s/nsg-q'
            $steps.IndexOf('Step3-GhostTrap|/s/vnet-gt') | Should -BeLessThan ($steps.IndexOf('Step3-GhostTrap|/s/nsg-gt'))
        }
        finally {
            Remove-Variable -Name AvdP2AzJson -Scope Global -ErrorAction SilentlyContinue
        }
    }

    It 'uses non-empty fallback resourceGroup scopes for all conditional RG-scoped modules in main.bicep' {
        $tmpMain = Join-Path ([System.IO.Path]::GetTempPath()) "avd-sec-main-$([guid]::NewGuid()).json"
        try {
            $buildOut = az bicep build --file (Join-Path $repoRoot 'bicep/main.bicep') --outfile $tmpMain 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($buildOut -join "`n")
            $doc = Get-Content -Path $tmpMain -Raw | ConvertFrom-Json
            $doc.variables.fallbackScopeRg | Should -Match 'rg-unused-placeholder'
            foreach ($suffix in @('sentinel-analytics', 'near-zero-siem', 'canary-deception', 'preauth-containment', 'canary-ghost-trap')) {
                $dep = $doc.resources | Where-Object { $_.type -eq 'Microsoft.Resources/deployments' -and $_.name -like "*$suffix*" } | Select-Object -First 1
                $dep | Should -Not -BeNullOrEmpty -Because "Expected conditional deployment *$suffix*"
                $dep.resourceGroup | Should -Match 'ScopeRg' -Because "Deployment *$suffix* must not pass an unguarded empty RG param"
                $dep.resourceGroup | Should -Not -Match "^\[parameters\('(siem|containment|ghostTrap)ResourceGroupName'\)\]$"
            }
        }
        finally {
            if (Test-Path $tmpMain) { Remove-Item $tmpMain -Force }
        }
    }

    It 'serializes ContainmentEnabled as lowercase JSON bool in preauthorized-containment.bicep' {
        $tmpContain = Join-Path ([System.IO.Path]::GetTempPath()) "avd-contain-bool-$([guid]::NewGuid()).json"
        try {
            $buildOut = az bicep build --file (Join-Path $repoRoot 'bicep/modules/preauthorized-containment.bicep') --outfile $tmpContain 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($buildOut -join "`n")
            $doc = Get-Content -Path $tmpContain -Raw | ConvertFrom-Json
            $varRes = $doc.resources | Where-Object { $_.type -eq 'Microsoft.Automation/automationAccounts/variables' -and $_.name -like '*ContainmentEnabled*' } | Select-Object -First 1
            $varRes | Should -Not -BeNullOrEmpty
            $varRes.properties.value | Should -Be "[if(parameters('containmentEnabled'), 'true', 'false')]"
            $varRes.properties.value | Should -Not -Match 'string\(parameters'
        }
        finally {
            if (Test-Path $tmpContain) { Remove-Item $tmpContain -Force }
        }
    }

    It 'blocks canary-only manifests without -DiscardLastCopy and detaches DCR associations before deleting DCRs' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        $canaryManifest = @{
            canaryKeyVaults = @('/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-cn/providers/Microsoft.KeyVault/vaults/kv-cn')
            canaryHostPools = @('/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-cn/providers/Microsoft.DesktopVirtualization/hostPools/hp-cn')
        }
        { & $rmScript -Confirm:$false -ResourceManifest $canaryManifest -SkipLeftoverCheck } | Should -Throw '*sole-copy data guard triggered*'

        $dcrId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-gt/providers/Microsoft.Insights/dataCollectionRules/dcr-gt'
        $assocId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-gt/providers/Microsoft.Compute/virtualMachines/vm-gt/providers/Microsoft.Insights/dataCollectionRuleAssociations/gt-assoc'
        $global:AvdDcrCalls = New-Object 'System.Collections.Generic.List[string]'
        $global:AvdDcrAssocJson = (@{ value = @(@{ id = $assocId }) } | ConvertTo-Json -Depth 4 -Compress)

        function az {
            $joined = ($args -join ' ')
            $global:AvdDcrCalls.Add($joined)
            $global:LASTEXITCODE = 0
            if ($joined -like '*--method GET*/associations*') {
                return $global:AvdDcrAssocJson
            }
            return ''
        }

        try {
            $res = & $rmScript -Confirm:$false -DiscardLastCopy -SkipLeftoverCheck -ResourceManifest @{ canaryDcrs = @($dcrId) }
            $res.status | Should -Be 'completed'
            $getIdx = -1; $delAssocIdx = -1; $delDcrIdx = -1
            for ($i = 0; $i -lt $global:AvdDcrCalls.Count; $i++) {
                if ($global:AvdDcrCalls[$i] -like '*--method GET*/associations*') { $getIdx = $i }
                if ($global:AvdDcrCalls[$i] -like "*--method DELETE*$assocId*") { $delAssocIdx = $i }
                if ($global:AvdDcrCalls[$i] -like "resource delete --ids $dcrId*") { $delDcrIdx = $i }
            }
            $getIdx | Should -BeGreaterOrEqual 0
            $delAssocIdx | Should -BeGreaterThan $getIdx
            $delDcrIdx | Should -BeGreaterThan $delAssocIdx
        }
        finally {
            Remove-Variable -Name AvdDcrCalls, AvdDcrAssocJson -Scope Global -ErrorAction SilentlyContinue
        }
    }

    It 'uses pinned service CLI deletes for Ghost Trap resources and treats already-deleted targets idempotently' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        $sub = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-gt/providers'
        $gtManifest = @{
            ghostTrapVms   = @("$sub/Microsoft.Compute/virtualMachines/vm-gt")
            ghostTrapNics  = @("$sub/Microsoft.Network/networkInterfaces/nic-gt")
            ghostTrapDisks = @("$sub/Microsoft.Compute/disks/osdisk-gt")
            ghostTrapVnets = @("$sub/Microsoft.Network/virtualNetworks/vnet-gt")
            ghostTrapNsgs  = @("$sub/Microsoft.Network/networkSecurityGroups/nsg-gt")
            customRbacRoles = @("$sub/Microsoft.Automation/automationAccounts/aa-gt/providers/Microsoft.Authorization/roleAssignments/00000000-0000-0000-0000-000000000001")
            canaryDcrs     = @("$sub/Microsoft.Insights/dataCollectionRules/dcr-gt")
        }
        $global:AvdIdempCalls = New-Object 'System.Collections.Generic.List[string]'

        function az {
            $joined = ($args -join ' ')
            $global:AvdIdempCalls.Add($joined)
            if ($joined -like 'role assignment delete*') {
                $global:LASTEXITCODE = 3
                return 'ERROR: (ResourceNotFound) The Resource was not found.'
            }
            if ($joined -like 'rest --method GET*/associations*') {
                $global:LASTEXITCODE = 0
                return '{"value":[]}'
            }
            if ($joined -like 'resource delete --ids*dataCollectionRules/dcr-gt*') {
                $global:LASTEXITCODE = 1
                return 'ERROR: Some resources failed to be deleted'
            }
            if ($joined -like 'group exists --name rg-gt*') {
                $global:LASTEXITCODE = 0
                return 'false'
            }
            $global:LASTEXITCODE = 0
            return ''
        }

        try {
            $res = & $rmScript -Confirm:$false -DiscardLastCopy -SkipLeftoverCheck -ResourceManifest $gtManifest
            $res.status | Should -Be 'completed'
            $res.warnings.Count | Should -BeGreaterOrEqual 2

            ($global:AvdIdempCalls | Where-Object { $_ -like 'vm delete --ids *vm-gt*--yes*' }).Count | Should -Be 1
            ($global:AvdIdempCalls | Where-Object { $_ -like 'resource delete --ids *vm-gt*' }).Count | Should -Be 0
            ($global:AvdIdempCalls | Where-Object { $_ -like 'network nic delete --ids *nic-gt*' }).Count | Should -Be 1
            ($global:AvdIdempCalls | Where-Object { $_ -like 'disk delete --ids *osdisk-gt*--yes*' }).Count | Should -Be 1
            ($global:AvdIdempCalls | Where-Object { $_ -like 'network vnet delete --ids *vnet-gt*' }).Count | Should -Be 1
            ($global:AvdIdempCalls | Where-Object { $_ -like 'network nsg delete --ids *nsg-gt*' }).Count | Should -Be 1
        }
        finally {
            Remove-Variable -Name AvdIdempCalls -Scope Global -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Wave 3 IMDS lab-verify flag, WireServer fallback, separated hold, and P4 checklist escaping (ADR 0079)' {
    BeforeAll {
        $script:w3Sub = '00000000-0000-0000-0000-000000000001'
        $script:w3Rg = 'rg-avd-hosts'
        $script:w3HpId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.DesktopVirtualization/hostPools/hp-w3"
        $script:w3VmId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.Compute/virtualMachines/vm-w3-01"
        $script:w3NicId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.Network/networkInterfaces/nic-w3-01"
        $script:w3OrigNsgId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.Network/networkSecurityGroups/nsg-orig"
        $script:w3QNsgId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.Network/networkSecurityGroups/nsg-q"
        $script:w3Script = Join-Path $repoRoot 'scripts/Invoke-AvdHostContainment.ps1'
        $script:w3GtScript = Join-Path $repoRoot 'scripts/Invoke-AvdGhostTrapSnapShut.ps1'
        $script:w3Now = [datetime]::Parse('2026-12-29T12:00:00Z').ToUniversalTime()
    }

    It 'exposes imdsBlockLabVerified=false and retainQuarantineNsgOnAutoRevert=true defaults in compiled main.bicep' {
        $tmpMain = Join-Path ([System.IO.Path]::GetTempPath()) "avd-w3-main-$([guid]::NewGuid()).json"
        try {
            $out = az bicep build --file (Join-Path $repoRoot 'bicep/main.bicep') --outfile $tmpMain 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
            $doc = Get-Content -Path $tmpMain -Raw | ConvertFrom-Json
            $doc.parameters.imdsBlockLabVerified.type | Should -Be 'bool'
            $doc.parameters.imdsBlockLabVerified.defaultValue | Should -BeFalse
            $doc.parameters.retainQuarantineNsgOnAutoRevert.type | Should -Be 'bool'
            $doc.parameters.retainQuarantineNsgOnAutoRevert.defaultValue | Should -BeTrue
            $doc.outputs.imdsBlockLabVerified.value | Should -Be "[parameters('imdsBlockLabVerified')]"
            $doc.outputs.retainQuarantineNsgOnAutoRevert.value | Should -Be "[parameters('retainQuarantineNsgOnAutoRevert')]"
        }
        finally {
            if (Test-Path $tmpMain) { Remove-Item $tmpMain -Force }
        }
    }

    It 'emits WireServer-safe IMDS guest firewall fallback, supports explicit legacy auto-revert opt-out, and escapes single quotes in P4 checklists' {
        $wireServerIp = @('168', '63', '129', '16') -join '.'
        $imdsIp = @('169', '254', '169', '254') -join '.'

        $global:AvdW3State = @{
            vmId        = $script:w3VmId
            healthyVmId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.Compute/virtualMachines/vm-healthy-02"
            hpId        = $script:w3HpId
            nicId       = $script:w3NicId
            origNsgId   = $script:w3OrigNsgId
            qNsgId      = $script:w3QNsgId
            nicNsgId    = $script:w3OrigNsgId
            vmAllow     = $true
            vmTags      = @{}
        }

        function Get-AutomationVariable {
            param([string] $Name)
            if ($Name -eq 'ContainmentEnabled') { return $true }
            if ($Name -eq 'ImdsBlockLabVerified') { return $false }
            if ($Name -eq 'RetainQuarantineNsgOnAutoRevert') { return $null }
            return $null
        }
        function Get-AzAccessToken {
            param([string] $ResourceUrl)
            $null = $ResourceUrl
            return [pscustomobject]@{ Token = 'fake-token' }
        }
        function Invoke-RestMethod {
            param($Uri, $Method, $Headers, $ContentType, $Body)
            $null = $Headers; $null = $ContentType
            $st = $global:AvdW3State
            $pq = ([uri]$Uri).PathAndQuery
            $obj = if ($Body) { $Body | ConvertFrom-Json } else { $null }
            if ($Method -eq 'GET' -and $pq -like "*$($st.healthyVmId)*") {
                return @{ id = $st.healthyVmId; tags = @{}; properties = @{ networkProfile = @{ networkInterfaces = @() } } }
            }
            if ($Method -eq 'GET' -and $pq -like '*/virtualMachines/*') {
                return @{ id = $st.vmId; tags = $st.vmTags; properties = @{ networkProfile = @{ networkInterfaces = @(@{ id = $st.nicId; properties = @{ primary = $true } }) } } }
            }
            if ($Method -eq 'GET' -and $pq -like '*/sessionHosts`?*') {
                return @{
                    value = @(
                        @{ name = "hp-w3/vm';whoami;'.contoso.com"; properties = @{ resourceId = $st.vmId; status = 'Available'; allowNewSession = $st.vmAllow } },
                        @{ name = 'hp-w3/vm-healthy-02.contoso.com'; properties = @{ resourceId = $st.healthyVmId; status = 'Available'; allowNewSession = $true } }
                    )
                }
            }
            if ($Method -eq 'GET' -and $pq -like '*/networkInterfaces/*') {
                return @{ id = $st.nicId; properties = @{ networkSecurityGroup = @{ id = $st.nicNsgId } } }
            }
            if ($Method -eq 'PUT' -and $pq -like '*/tags/default*') {
                $nm = @{}; foreach ($p in $obj.properties.tags.PSObject.Properties) { $nm[$p.Name] = [string]$p.Value }
                $st.vmTags = $nm; return @{}
            }
            if ($Method -eq 'PATCH' -and $pq -like '*/sessionHosts/*') {
                $st.vmAllow = [bool]$obj.properties.allowNewSession; return @{}
            }
            if ($Method -eq 'PUT' -and $pq -like '*/networkInterfaces/*') {
                $st.nicNsgId = [string]$obj.properties.networkSecurityGroup.id; return @{}
            }
            throw "Unexpected ARM call: $Method $pq"
        }

        try {
            $sigs = @{
                Primary   = @{ SourceCategory = 'Host'; ResourceId = $script:w3VmId; TimestampUtc = $script:w3Now.AddMinutes(-2).ToString('o'); TriggeredBy = 'DeterministicAlert' }
                Secondary = @{ SourceCategory = 'Network'; ResourceId = $script:w3VmId; TimestampUtc = $script:w3Now.AddMinutes(-1).ToString('o'); TriggeredBy = 'DeterministicAlert' }
            }

            $iso = & $script:w3Script -Action Isolate -HostPoolResourceId $script:w3HpId -TargetVmResourceId $script:w3VmId `
                -QuarantineNsgId $script:w3QNsgId -AllowedResourceGroupNames @($script:w3Rg) `
                -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:w3Now
            $iso.status | Should -Be 'isolated'
            $iso.details.imdsBlockLabVerified | Should -BeFalse
            $iso.details.imdsFallbackRequired | Should -BeTrue
            $fb = $iso.details.imdsGuestFirewallFallback
            $fb | Should -Match ([regex]::Escape('AVD-Allow-WireServer-TCP-80-32526'))
            $fb | Should -Match ([regex]::Escape($wireServerIp))
            $fb | Should -Match ([regex]::Escape($imdsIp))
            $fb.IndexOf($wireServerIp) | Should -BeLessThan ($fb.IndexOf($imdsIp))
            $fb | Should -Match ([regex]::Escape("--resource-group '$($script:w3Rg)' --name 'vm-w3-01'"))
            $iso.l3Handoff.cloudShellBlock | Should -Match ([regex]::Escape("vm'';whoami;''.contoso.com"))

            # Verify Get-SanitizedControlText + ConvertTo-PsSingleQuoted directly via script AST for injected VM/RG names
            $tokens = $null; $parseErrs = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:w3Script, [ref]$tokens, [ref]$parseErrs)
            $rmNode = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-SanitizedControlText' }, $true) | Select-Object -First 1
            $fnNode = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-PsSingleQuoted' }, $true) | Select-Object -First 1
            $rmNode | Should -Not -BeNullOrEmpty
            $fnNode | Should -Not -BeNullOrEmpty
            $quotedVal = & ([scriptblock]::Create("$($rmNode.Extent.Text)`n$($fnNode.Extent.Text)`nConvertTo-PsSingleQuoted -Value `$args[0]")) "vm';whoami;'"
            $quotedVal | Should -Be "'vm'';whoami;'''"

            # Explicit legacy opt-out (-RetainQuarantineNsgOnAutoRevert $false) permits timed revert after expiry while still keeping allowNewSession = false
            $revLegacy = & $script:w3Script -Action Revert -HostPoolResourceId $script:w3HpId -TargetVmResourceId $script:w3VmId `
                -QuarantineNsgId $script:w3QNsgId -AllowedResourceGroupNames @($script:w3Rg) `
                -RetainQuarantineNsgOnAutoRevert $false -NowUtc ($script:w3Now.AddMinutes(20))
            $revLegacy.status | Should -Be 'reverted'
            $revLegacy.details.releaseMechanism | Should -Be 'timed-auto-revert'
            $global:AvdW3State.nicNsgId | Should -Be $script:w3OrigNsgId
            $global:AvdW3State.vmAllow | Should -BeFalse
        }
        finally {
            Remove-Variable -Name AvdW3State -Scope Global -ErrorAction SilentlyContinue
        }
    }

    It 'emits full P4 DART 4582026 checklist with single-quote escaping in Invoke-AvdGhostTrapSnapShut.ps1' {
        $gtSub = '00000000-0000-0000-0000-000000000001'
        $gtRg = 'rg-avd-gt'
        $gtHpId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.DesktopVirtualization/hostPools/hp';evil;'"
        $gtAgId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-gt"
        $gtVmId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.Compute/virtualMachines/vm';trap;'"
        $gtSealNsgId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.Network/networkSecurityGroups/nsg-seal"

        function Get-AutomationVariable {
            param([string] $Name)
            if ($Name -eq 'SnapShutEnabled') { return $true }
            return $null
        }
        function Invoke-AzRestMethod {
            param([string] $Method, [string] $Path, [string] $Payload = '', [hashtable] $Headers = $null)
            $null = $Payload; $null = $Headers
            if ($Method -eq 'GET' -and $Path -like '*virtualMachines/*') {
                $body = @{
                    id         = $gtVmId
                    tags       = @{ 'avd-security-canary' = 'true'; 'avd-containment-exclude' = 'true' }
                    properties = @{ networkProfile = @{ networkInterfaces = @(@{ id = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.Network/networkInterfaces/nic-gt"; properties = @{ primary = $true } }) } }
                } | ConvertTo-Json -Depth 6 -Compress
                return @{ StatusCode = 200; Content = $body }
            }
            return @{ StatusCode = 404; Content = '{}' }
        }

        $res = & $script:w3GtScript -HostPoolResourceId $gtHpId -ApplicationGroupResourceId $gtAgId `
            -TargetVmResourceId $gtVmId -SealNsgId $gtSealNsgId -AllowedResourceGroupName $gtRg `
            -TrapMode ModeB -SnapShutEnabled $true -WhatIf
        $res.status | Should -Be 'whatif'
        $cl = ($res.l3OperatorChecklist -join "`n")
        $cl | Should -Match 'Revoke-MgUserSignInSession'
        $cl | Should -Match 'revokeSignInSessions'
        $cl | Should -Match 'New-AzWvdRegistrationInfo'
        $cl | Should -Match '90 minutes'
        $cl | Should -Match 'cp1'
        $cl | Should -Match 'FSLogix snapshot'
        $cl | Should -Match 'Storage account access keys'
        $cl | Should -Match 'Billing Scope'
        $cl | Should -Match 'Tenant Root'
        $cl | Should -Match 'Azure Automation'
        $cl | Should -Match 'Azure Bastion'
        $cl | Should -Match 'Azure Arc'
        $cl | Should -Match 'CAP 6'
        $cl | Should -Match 'CAP 7'
        $cl | Should -Match 'CAP 8'
        $cl | Should -Match 'Tier 0 clean-room rebuild'
        $cl | Should -Match "hp'';evil;''"
        $cl | Should -Match "vm'';trap;''"
    }

    It 'strips LF/CR/Unicode line-separators/bidi chars in P4 checklists and prevents comment-breakout CommandAst injection' {
        $lf = [char]0x0A
        $cr = [char]0x0D
        $lsep = [char]0x2028
        $psep = [char]0x2029
        $rlo = [char]0x202E
        $zwsp = [char]0x200B
        $bom = [char]0xFEFF
        $c0 = [char]0x07
        $c1 = [char]0x85

        $poisonedSh = "hp-w3/host01${lf}Write-Output 'INJECTED_VIA_LF'${cr}Invoke-Expression 'pwn'${lsep}Write-Host 'LSEP'${psep}${rlo}${zwsp}${bom}${c0}${c1}#"

        $global:AvdW3InjState = @{
            vmId        = $script:w3VmId
            healthyVmId = "/subscriptions/$($script:w3Sub)/resourceGroups/$($script:w3Rg)/providers/Microsoft.Compute/virtualMachines/vm-healthy-02"
            hpId        = $script:w3HpId
            nicId       = $script:w3NicId
            origNsgId   = $script:w3OrigNsgId
            qNsgId      = $script:w3QNsgId
            nicNsgId    = $script:w3OrigNsgId
            shName      = $poisonedSh
        }

        function Get-AutomationVariable {
            param([string] $Name)
            if ($Name -eq 'ContainmentEnabled') { return $true }
            if ($Name -eq 'ImdsBlockLabVerified') { return $false }
            return $true
        }
        function Get-AzAccessToken {
            param([string] $ResourceUrl)
            $null = $ResourceUrl
            return [pscustomobject]@{ Token = 'fake-token' }
        }
        function Invoke-RestMethod {
            param($Uri, $Method, $Headers, $ContentType, $Body)
            $null = $Headers; $null = $ContentType; $null = $Body
            $st = $global:AvdW3InjState
            $pq = ([uri]$Uri).PathAndQuery
            if ($Method -eq 'GET' -and $pq -like "*$($st.healthyVmId)*") {
                return @{ id = $st.healthyVmId; tags = @{}; properties = @{ networkProfile = @{ networkInterfaces = @() } } }
            }
            if ($Method -eq 'GET' -and $pq -like '*/virtualMachines/*') {
                return @{ id = $st.vmId; tags = @{}; properties = @{ networkProfile = @{ networkInterfaces = @(@{ id = $st.nicId; properties = @{ primary = $true } }) } } }
            }
            if ($Method -eq 'GET' -and $pq -like '*/sessionHosts`?*') {
                return @{
                    value = @(
                        @{ name = $st.shName; properties = @{ resourceId = $st.vmId; status = 'Available'; allowNewSession = $true } },
                        @{ name = 'hp-w3/vm-healthy-02.contoso.com'; properties = @{ resourceId = $st.healthyVmId; status = 'Available'; allowNewSession = $true } }
                    )
                }
            }
            throw "Unexpected ARM call: $Method $pq"
        }

        try {
            $sigs = @{
                Primary   = @{ SourceCategory = 'Host'; ResourceId = $script:w3VmId; TimestampUtc = $script:w3Now.AddMinutes(-2).ToString('o'); TriggeredBy = 'DeterministicAlert' }
                Secondary = @{ SourceCategory = 'Network'; ResourceId = $script:w3VmId; TimestampUtc = $script:w3Now.AddMinutes(-1).ToString('o'); TriggeredBy = 'DeterministicAlert' }
            }

            $res = & $script:w3Script -Action Isolate -HostPoolResourceId $script:w3HpId -TargetVmResourceId $script:w3VmId `
                -QuarantineNsgId $script:w3QNsgId -AllowedResourceGroupNames @($script:w3Rg) `
                -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true -NowUtc $script:w3Now -WhatIf
            $res.status | Should -Be 'whatif'
            $block = $res.l3Handoff.cloudShellBlock
            $block | Should -Not -Match '[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u200B-\u200F\u2028-\u202E\u2060-\u2069\uFEFF]'

            $parseErrs = $null; $tokens = $null
            $parsed = [System.Management.Automation.Language.Parser]::ParseInput($block, [ref]$tokens, [ref]$parseErrs)
            $parseErrs.Count | Should -Be 0
            $cmdNames = @($parsed.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
            $cmdNames | Should -Not -Contain 'Write-Output'
            $cmdNames | Should -Not -Contain 'Invoke-Expression'
            $cmdNames | Should -Not -Contain 'Write-Host'
            $cmdNames | Should -Be @('Connect-MgGraph', 'Revoke-MgUserSignInSession', 'Get-Date', 'New-AzWvdRegistrationInfo', 'Out-Null')

            # Verify Ghost Trap refuses bidi/line-separator characters in identifiers and strips them in ConvertTo-PsSingleQuoted
            $gtSub = '00000000-0000-0000-0000-000000000001'
            $gtRg = 'rg-avd-gt'
            $gtHpId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.DesktopVirtualization/hostPools/hp-gt"
            $gtAgId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-gt"
            $gtSealNsgId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.Network/networkSecurityGroups/nsg-seal"
            $poisonedGtVmId = "/subscriptions/$gtSub/resourceGroups/$gtRg/providers/Microsoft.Compute/virtualMachines/vm${rlo}${lsep}Write-Output"
            $rGtBad = & $script:w3GtScript -HostPoolResourceId $gtHpId -ApplicationGroupResourceId $gtAgId `
                -TargetVmResourceId $poisonedGtVmId -SealNsgId $gtSealNsgId -AllowedResourceGroupName $gtRg `
                -TrapMode ModeB -SnapShutEnabled $true -WhatIf
            $rGtBad.status | Should -Be 'refused'
            $rGtBad.reason | Should -Be 'invalid-vm-id'

            $gtTokens = $null; $gtErrs = $null
            $gtAst = [System.Management.Automation.Language.Parser]::ParseFile($script:w3GtScript, [ref]$gtTokens, [ref]$gtErrs)
            $gtRm = $gtAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-SanitizedControlText' }, $true) | Select-Object -First 1
            $gtFn = $gtAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-PsSingleQuoted' }, $true) | Select-Object -First 1
            $gtQuoted = & ([scriptblock]::Create("$($gtRm.Extent.Text)`n$($gtFn.Extent.Text)`nConvertTo-PsSingleQuoted -Value `$args[0]")) "a${lf}'${cr}${lsep}${psep}${rlo}${zwsp}${bom}b"
            $gtQuoted | Should -Be "'a''b'"
        }
        finally {
            Remove-Variable -Name AvdW3InjState -Scope Global -ErrorAction SilentlyContinue
        }
    }
}
