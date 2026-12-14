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
            $compiled | Should -Not -Match '404c3081-a854-4457-ae30-26a93ef943f9'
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
