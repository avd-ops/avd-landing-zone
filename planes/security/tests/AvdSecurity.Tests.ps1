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
            $compiled | Should -Not -Match '"StorageWrite"'

            $out2 = az bicep build-params --file (Join-Path $repoRoot 'parameters/near-zero-siem-lab.bicepparam') --outfile $paramOut 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out2 -join "`n")
            $paramsDoc = Get-Content -Path $paramOut -Raw | ConvertFrom-Json
            $paramsDoc.parameters.enableSentinel.value | Should -BeFalse
            $paramsDoc.parameters.enableNearZeroSiem.value | Should -BeTrue
            $paramsDoc.parameters.dailyQuotaGb.value | Should -Be '0.05'
        }
        finally {
            if (Test-Path $tempOut) { Remove-Item $tempOut -Force }
            if (Test-Path $paramOut) { Remove-Item $paramOut -Force }
        }
    }
}

Describe 'Near-zero SIEM preflight, path validation, and teardown' {
    It 'blocks enableSentinel when Defender portal or Data Lake is active and detects lake self-logging' {
        $scriptPath = Join-Path $repoRoot 'scripts/Test-AvdNearZeroSiemPreflight.ps1'
        $bad = & $scriptPath -EnableSentinel -DailyQuotaGb 0.05 -State @{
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

    It 'parses valid Azure Monitor PT1H.json paths and rejects traversal/glob/leading-hyphen inputs' {
        $scriptPath = Join-Path $repoRoot 'scripts/Test-AvdBlobLogPath.ps1'
        $goodPath = 'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/rg-avd-sec/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv-avd-01/y=2026/m=12/d=11/h=09/m=00/PT1H.json'
        $parsed = & $scriptPath -BlobPath $goodPath
        $parsed.valid | Should -BeTrue
        $parsed.container | Should -Be 'insights-logs-keyvault'
        $parsed.month | Should -Be 12
        $parsed.hour | Should -Be 9
        $parsed.azPrefixArg | Should -Match '^--prefix=resourceId=/SUBSCRIPTIONS/'

        foreach ($bad in @(
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/../PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/rg/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/{kv}/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/not-a-guid/RESOURCEGROUPS/rg/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv/y=2026/m=12/d=11/h=09/m=00/PT1H.json',
            'insights-logs-KeyVault/resourceId=/SUBSCRIPTIONS/11111111-2222-3333-4444-555555555555/RESOURCEGROUPS/-bad/PROVIDERS/MICROSOFT.KEYVAULT/VAULTS/kv/y=2026/m=12/d=11/h=09/m=00/PT1H.json'
        )) {
            { & $scriptPath -BlobPath $bad } | Should -Throw
        }
    }

    It 'aborts Remove-AvdNearZeroSiem.ps1 before Step 1 when sole-copy proof is missing, and runs ordered teardown with -DiscardLastCopy' {
        $scriptPath = Join-Path $repoRoot 'scripts/Remove-AvdNearZeroSiem.ps1'
        $called = [System.Collections.Generic.List[string]]::new()
        $manifest = @{
            diagnosticSettings     = @('sub-activity')
            activityLogAlerts      = @('avd-sec-admin-security-change')
            logAnalyticsWorkspaces = @('avd-sec-law')
            storageAccounts        = @('stavdsec')
            customRbacRoles        = @('compacted-writeonce')
            hasLockedImmutability  = $false
            sentinelOffboardLocked = $false
            operatorRbacVerified   = $true
            sentinelEnabled        = $false
        }

        { & $scriptPath -ResourceManifest $manifest -Confirm:$false -InvokeStep { param($s, $t, $a) $called.Add($s) } } | Should -Throw '*sole-copy*'
        $called.Count | Should -Be 0

        $res = & $scriptPath -ResourceManifest $manifest -DiscardLastCopy -Confirm:$false -InvokeStep { param($s, $t, $a) $called.Add($s) }
        $res.status | Should -Be 'completed'
        $called[0] | Should -Be 'Step1-Exporter'
        $called[1] | Should -Be 'Step2-Alert'
        $called[2] | Should -Be 'Step3-Sink'
        $called[-1] | Should -Be 'Step3-Identity'
    }

    It 'protects pre-existing Standard Defender plans in Remove-AvdSecurityTier.ps1 unless -ForceDowngradeAll is passed' {
        $scriptPath = Join-Path $repoRoot 'scripts/Remove-AvdSecurityTier.ps1'
        $whatIfOut = & $scriptPath -SubscriptionId '11111111-2222-3333-4444-555555555555' -PreExistingTiers @{ VirtualMachines = 'Standard' } -WhatIf 4>&1
        ($whatIfOut -join "`n") | Should -Not -Match 'pricings/VirtualMachines'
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
            coldLakeContainers              = @('raw-logs')
            compactionEnabled               = $false
            auxTablesEnabled                = $false
            activityLogAlertRulePreflightOk = $true
            defenderPortalLinked            = $false
            sentinelDataLakeAttached        = $false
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

    It 'evaluates near-zero SIEM C11 telemetry and emits valid nearZeroSiem posture summary' {
        $scriptPath = Join-Path $repoRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/avd-security-posture.schema.json'
        $c11Pass = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans   = @{ VirtualMachines = 'Standard' }
                    policy          = @{ assignments = 6; doNotEnforce = 0 }
                    storageAccounts = @(
                        @{ id = 'st-00000001'; sharedKeyAccess = $false; selfTargetingDiagnostics = $false }
                    )
                    logAnalytics    = @{
                        dailyQuotaGb                 = 0.05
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
        $okReport.summary.total | Should -Be 9
        $okReport.summary.pass | Should -Be 9
        $okReport.nearZeroSiem.dailyQuotaGb | Should -Be 0.05
        $okReport.nearZeroSiem.quotaSaturatedDetected | Should -BeFalse

        $c11Pass.subscriptions[0].logAnalytics.quotaSaturatedEvents = 2
        $c11Pass.subscriptions[0].storageAccounts[0].selfTargetingDiagnostics = $true
        $failReport = & $scriptPath -C11Facts $c11Pass
        $failReport.summary.fail | Should -Be 2
        $failReport.nearZeroSiem.quotaSaturatedDetected | Should -BeTrue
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
