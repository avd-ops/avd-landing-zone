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

    It 'emits optional defensibleArchitecture block matching avd-security-outputs schema' {
        $scriptPath = Join-Path $repoRoot 'scripts/Export-AvdSecurityOutputs.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-outputs.schema.json'
        $da = @{
            egressDefaultDenyEnabled        = $true
            eastWestIsolationEnabled        = $true
            canaryEnabled                   = $true
            preauthorizedContainmentEnabled = $true
            containmentAutoRevertMinutes    = 15
        }
        $result = & $scriptPath -DefensibleArchitecture $da
        $json = $result | ConvertTo-Json -Depth 6
        Test-Json -Json $json -SchemaFile $schemaPath | Should -BeTrue
        $result.defensibleArchitecture.eastWestIsolationEnabled | Should -BeTrue
        $result.defensibleArchitecture.containmentAutoRevertMinutes | Should -Be 15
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
        $script:containmentScript = Join-Path $repoRoot 'scripts/Invoke-AvdHostContainment.ps1'
        $script:now = [datetime]::Parse('2026-12-20T12:00:00Z').ToUniversalTime()

        function script:New-FakeArmState {
            param(
                [hashtable] $Vm1Tags = @{},
                [hashtable] $Vm2Tags = @{},
                [bool] $Vm1Allow = $true,
                [string] $Nic1NsgId = $script:origNsgId,
                [int] $NicCount = 1,
                [string] $FailOnMethod = ''
            )
            $nics = @(
                @{ id = $script:nic1Id; properties = @{ primary = $true } }
            )
            if ($NicCount -gt 1) {
                $nics += @{ id = "$script:nic1Id-2"; properties = @{ primary = $false } }
            }
            $hpIdLocal = $script:hpId
            $vm1IdLocal = $script:vm1Id
            $vm2IdLocal = $script:vm2Id
            $nic1IdLocal = $script:nic1Id
            $state = @{
                vm1Tags    = $Vm1Tags.Clone()
                vm2Tags    = $Vm2Tags.Clone()
                vm1Allow   = $Vm1Allow
                nic1NsgId  = $Nic1NsgId
                writes     = [System.Collections.Generic.List[string]]::new()
            }
            $arm = {
                param($Method, $Path, $Body)
                if ($Method -eq 'GET' -and $Path -like "$vm1IdLocal`?*") {
                    return @{ id = $vm1IdLocal; tags = $state.vm1Tags; properties = @{ networkProfile = @{ networkInterfaces = $nics } } }
                }
                if ($Method -eq 'GET' -and $Path -like "$vm2IdLocal`?*") {
                    return @{ id = $vm2IdLocal; tags = $state.vm2Tags; properties = @{ networkProfile = @{ networkInterfaces = @() } } }
                }
                if ($Method -eq 'GET' -and $Path -like "$hpIdLocal/sessionHosts`?*") {
                    return @{
                        value = @(
                            @{ name = 'hp-avd-01/vm-sh-01.contoso.com'; properties = @{ resourceId = $vm1IdLocal; status = 'Available'; allowNewSession = $state.vm1Allow } },
                            @{ name = 'hp-avd-01/vm-sh-02.contoso.com'; properties = @{ resourceId = $vm2IdLocal; status = 'Available'; allowNewSession = $true } }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Path -like "$nic1IdLocal`?*") {
                    $props = @{}
                    if ($state.nic1NsgId) { $props['networkSecurityGroup'] = @{ id = $state.nic1NsgId } }
                    return @{ id = $nic1IdLocal; properties = $props }
                }
                if ($FailOnMethod -and "$Method $Path" -like "*$FailOnMethod*") {
                    throw "Injected ARM failure on $Method $Path"
                }
                $state.writes.Add("$Method $Path")
                if ($Method -eq 'PUT' -and $Path -like "$vm1IdLocal/providers/Microsoft.Resources/tags/default*") {
                    $state.vm1Tags = $Body.properties.tags.Clone()
                    return @{}
                }
                if ($Method -eq 'PATCH' -and $Path -like "$hpIdLocal/sessionHosts/*") {
                    $state.vm1Allow = [bool]$Body.properties.allowNewSession
                    return @{}
                }
                if ($Method -eq 'PUT' -and $Path -like "$nic1IdLocal`?*") {
                    $nsgRef = $Body.properties['networkSecurityGroup']
                    $state.nic1NsgId = if ($null -ne $nsgRef) { $nsgRef.id } else { '' }
                    return @{}
                }
                throw "Unexpected ARM call: $Method $Path"
            }.GetNewClosure()
            return @{ State = $state; Arm = $arm }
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

    It 'compiles canary-deception.bicep and preauthorized-containment.bicep with IMDS deny and least privilege' {
        $tmpCanary = Join-Path ([System.IO.Path]::GetTempPath()) "avd-canary-$([guid]::NewGuid()).json"
        $tmpContain = Join-Path ([System.IO.Path]::GetTempPath()) "avd-contain-$([guid]::NewGuid()).json"
        try {
            $out1 = az bicep build --file (Join-Path $repoRoot 'bicep/modules/canary-deception.bicep') --outfile $tmpCanary 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out1 -join "`n")
            $cRaw = Get-Content -Path $tmpCanary -Raw
            $cRaw | Should -Match 'avd-security-canary'
            $cRaw | Should -Match 'enableRbacAuthorization'
            $cRaw | Should -Match 'Microsoft\.KeyVault/vaults/write'

            $out2 = az bicep build --file (Join-Path $repoRoot 'bicep/modules/preauthorized-containment.bicep') --outfile $tmpContain 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out2 -join "`n")
            $pRaw = Get-Content -Path $tmpContain -Raw
            $pRaw | Should -Match 'Deny-IMDS-Outbound'
            $pRaw | Should -Match '169\.254\.169\.254/32'
            $pRaw | Should -Match 'MonthlyJobMinutesBudget'
            $pRaw | Should -Match 'ContainmentEnabled'
            $pRaw | Should -Match 'networkSecurityGroups/join/action'
            $pDoc = Get-Content -Path $tmpContain -Raw | ConvertFrom-Json
            $roles = @($pDoc.resources | Where-Object { $_.type -eq 'Microsoft.Authorization/roleDefinitions' })
            $roles.Count | Should -Be 2
            foreach ($role in $roles) {
                $acts = @($role.properties.permissions[0].actions)
                ($acts | Where-Object { $_ -like 'Microsoft.Authorization/*' -or $_ -eq 'Microsoft.Compute/virtualMachines/delete' }).Count | Should -Be 0
            }
            $schedActs = @($roles | Where-Object { $_.properties.roleName -like '*scheduler*' }).properties.permissions[0].actions
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/jobs/read'
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/usages/read'
            $schedActs | Should -Contain 'Microsoft.Automation/automationAccounts/schedules/delete'
        }
        finally {
            if (Test-Path $tmpCanary) { Remove-Item $tmpCanary -Force }
            if (Test-Path $tmpContain) { Remove-Item $tmpContain -Force }
        }
    }

    It 'refuses Isolate when authoritative Automation kill switch is false even if parameter is true' {
        $fake = New-FakeArmState
        $sigs = New-ValidSignals
        $res = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary `
            -ContainmentEnabled $true -ReadAutomationVariable { param($n) return $false } `
            -NowUtc $script:now -InvokeArmScript $fake.Arm
        $res.status | Should -Be 'refused'
        $res.reason | Should -Be 'kill-switch-disabled'
        $fake.State.writes.Count | Should -Be 0
    }

    It 'refuses Isolate on job-minute breaker, LLM trigger, single signal, duplicate category, mismatch, stale signal, and invalid ID' {
        $fake = New-FakeArmState
        $sigs = New-ValidSignals

        $rBudget = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -UsedMonthlyJobMinutes 400 -MonthlyJobMinutesBudget 400 -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rBudget.reason | Should -Be 'job-minute-budget-exhausted'

        $llmSigs = New-ValidSignals -Trigger1 'LlmAgent'
        $rLlm = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $llmSigs.Primary -SecondarySignal $llmSigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rLlm.reason | Should -Be 'llm-trigger-forbidden'

        $rSingle = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -ContainmentEnabled $true -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rSingle.reason | Should -Be 'single-signal'

        $dupSigs = New-ValidSignals -Cat1 'Host' -Cat2 'Host'
        $rDup = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $dupSigs.Primary -SecondarySignal $dupSigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rDup.reason | Should -Be 'duplicate-source-category'

        $misSigs = New-ValidSignals -VmId $script:vm2Id
        $rMis = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $misSigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rMis.reason | Should -Be 'signal-target-mismatch'

        $staleSigs = New-ValidSignals -Ts1 ($script:now.AddMinutes(-30))
        $rStale = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $staleSigs.Primary -SecondarySignal $staleSigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rStale.reason | Should -Be 'stale-signal'

        $rBadId = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId "$script:vm1Id;whoami" `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rBadId.reason | Should -Be 'invalid-resource-id'
    }

    It 'refuses Isolate on out-of-scope RG, exclusion tag, already-isolated, concurrency cap, and availability floor' {
        $sigs = New-ValidSignals

        $fakeRg = New-FakeArmState
        $rRg = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-other') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fakeRg.Arm
        $rRg.reason | Should -Be 'out-of-scope-rg'

        $fakeEx = New-FakeArmState -Vm1Tags @{ 'avd-containment-exclude' = 'true' }
        $rEx = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fakeEx.Arm
        $rEx.reason | Should -Be 'target-excluded'

        $fakeIso = New-FakeArmState -Vm1Tags @{ 'avd-quarantine-state' = 'isolated' }
        $rIso = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fakeIso.Arm
        $rIso.reason | Should -Be 'already-isolated'

        $fakeCon = New-FakeArmState -Vm2Tags @{ 'avd-quarantine-state' = 'isolated' }
        $rCon = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -MaxConcurrentQuarantined 1 -NowUtc $script:now -InvokeArmScript $fakeCon.Arm
        $rCon.reason | Should -Be 'concurrency-limit-reached'

        $fakeFloor = New-FakeArmState
        $rFloor = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -MinAvailableHosts 2 -NowUtc $script:now -InvokeArmScript $fakeFloor.Arm
        $rFloor.reason | Should -Be 'availability-floor-breach'
    }

    It 'isolates a single host on valid dual signals, emits L3 handoff, rolls back on partial failure, and safely reverts without re-admitting' {
        # Happy-path Isolate
        $fake = New-FakeArmState
        $sigs = New-ValidSignals
        $iso = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -AutoRevertMinutes 15 -MinAvailableHosts 1 -NowUtc $script:now -InvokeArmScript $fake.Arm
        $iso.status | Should -Be 'isolated'
        $fake.State.vm1Allow | Should -BeFalse
        $fake.State.vm1Tags['avd-scaling-exclude'] | Should -Be 'true'
        $fake.State.vm1Tags['avd-quarantine-state'] | Should -Be 'isolated'
        $fake.State.nic1NsgId | Should -Be $script:qNsgId
        $fake.State.vm1Tags['avd-quarantine-prev-nsg'] | Should -Be $script:origNsgId
        $iso.l3Handoff.requiresHumanL3 | Should -BeTrue
        $iso.l3Handoff.cloudShellBlock | Should -Match 'Revoke-MgUserSignInSession'
        $iso.l3Handoff.cloudShellBlock | Should -Match 'New-AzWvdRegistrationInfo'

        # SSRF ArmEndpoint refused
        $rSsrf = & $script:containmentScript -Action Status -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ArmEndpoint 'https://evil.example' -NowUtc $script:now -InvokeArmScript $fake.Arm
        $rSsrf.reason | Should -Be 'invalid-arm-endpoint'

        # Compensating rollback on partial failure during NIC PUT
        $fakeFail = New-FakeArmState -FailOnMethod "PUT $script:nic1Id"
        $rb = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $sigs.Primary -SecondarySignal $sigs.Secondary -ContainmentEnabled $true `
            -NowUtc $script:now -InvokeArmScript $fakeFail.Arm
        $rb.status | Should -Be 'rolled-back-on-error'
        $fakeFail.State.vm1Allow | Should -BeTrue
        $fakeFail.State.vm1Tags.ContainsKey('avd-quarantine-state') | Should -BeFalse

        # Revert refused before expiry
        $rEarly = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(5)) -InvokeArmScript $fake.Arm
        $rEarly.reason | Should -Be 'not-expired'

        # Hold preserves quarantine and warns when hold has no expiry
        $fake.State.vm1Tags['avd-quarantine-hold'] = 'true'
        $rHold = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20)) -InvokeArmScript $fake.Arm
        $rHold.status | Should -Be 'held'
        $rHold.warnings.Count | Should -BeGreaterThan 0

        # Invalid prev-nsg tag refused (both malformed and equal to QuarantineNsgId)
        $fakeBadPrev = New-FakeArmState -Vm1Tags @{ 'avd-quarantine-state' = 'isolated'; 'avd-quarantine-prev-nsg' = '/subscriptions/bad/nsg'; 'avd-quarantine-expires-utc' = $script:now.AddMinutes(-1).ToString('o') }
        $rBadPrev = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc $script:now -InvokeArmScript $fakeBadPrev.Arm
        $rBadPrev.reason | Should -Be 'invalid-prev-nsg'

        $fakeSelfPrev = New-FakeArmState -Vm1Tags @{ 'avd-quarantine-state' = 'isolated'; 'avd-quarantine-prev-nsg' = $script:qNsgId; 'avd-quarantine-expires-utc' = $script:now.AddMinutes(-1).ToString('o') }
        $rSelfPrev = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc $script:now -InvokeArmScript $fakeSelfPrev.Arm
        $rSelfPrev.reason | Should -Be 'invalid-prev-nsg'

        # Revert succeeds AFTER expiry even with kill switch FALSE, keeping allowNewSession = false and setting cooldown latch
        $fake.State.vm1Tags.Remove('avd-quarantine-hold')
        $rRev = & $script:containmentScript -Action Revert -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -ContainmentEnabled $false -NowUtc ($script:now.AddMinutes(20)) -InvokeArmScript $fake.Arm
        $rRev.status | Should -Be 'reverted'
        $fake.State.nic1NsgId | Should -Be $script:origNsgId
        $fake.State.vm1Allow | Should -BeFalse
        $rRev.details.allowNewSessionRestored | Should -BeFalse
        $fake.State.vm1Tags.ContainsKey('avd-quarantine-reverted-utc') | Should -BeTrue

        # Post-revert cooldown prevents immediate re-isolation ping-pong
        $coolSigs = New-ValidSignals -Ts1 ($script:now.AddMinutes(21)) -Ts2 ($script:now.AddMinutes(22))
        $rCool = & $script:containmentScript -Action Isolate -HostPoolResourceId $script:hpId -TargetVmResourceId $script:vm1Id `
            -QuarantineNsgId $script:qNsgId -AllowedResourceGroupNames @('rg-avd-hosts') `
            -PrimarySignal $coolSigs.Primary -SecondarySignal $coolSigs.Secondary -ContainmentEnabled $true `
            -NowUtc ($script:now.AddMinutes(23)) -InvokeArmScript $fake.Arm
        $rCool.reason | Should -Be 'post-revert-cooldown'
    }

    It 'blocks teardown when quarantine hold is active or Quarantine NSG remains attached' {
        $rmScript = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        { & $rmScript -DiscardLastCopy -ResourceManifest @{ hasQuarantineHold = $true; canaryKeyVaults = @('kv-cn') } -InvokeStep { } } | Should -Throw '*avd-quarantine-hold=true*'
        { & $rmScript -DiscardLastCopy -ResourceManifest @{ quarantineNsgAttached = $true; quarantineNsgs = @('nsg-q') } -InvokeStep { } } | Should -Throw '*Quarantine NSG*'
    }
}
