# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:ConverterScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1'
    $script:DeployScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-FederalAvdDeploy.ps1'
    $script:SourceDeployDir = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) {
        Join-Path $script:RepoRoot 'site/deploy'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy'
    }
    $script:SourceCatalogPath = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'data/pricing/retail-catalog.snapshot.json') -PathType Leaf) {
        Join-Path $script:RepoRoot 'data/pricing/retail-catalog.snapshot.json'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy/retail-catalog.snapshot.json'
    }
    $script:JcsVectorsPath = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'fixtures/interrogation-jcs-vectors.json') -PathType Leaf) {
        Join-Path $PSScriptRoot 'fixtures/interrogation-jcs-vectors.json'
    }
    else {
        Join-Path $script:RepoRoot 'migration-factory/tests/fixtures/interrogation-jcs-vectors.json'
    }

    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:SubId2 = '33333333-3333-3333-3333-333333333333'
    $script:FixedNow = [DateTimeOffset]::Parse('2026-12-27T04:00:00Z')
    $script:ValidHash = 'sha256:' + ('a' * 64)

    Import-Module -Name $script:ModulePath -Force

    $script:PinnedSha40 = [string](Get-DeployContract -RepoRoot $script:RepoRoot).Contract['pinnedSha40']

    function script:New-TestHardenedDir {
        param([string]$Prefix = 'avdops-ws3-')
        $name = $Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
        $dir = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) $name))
        return (New-HardenedDirectory -Path $dir)
    }

    function script:New-ValidIntakeV2 {
        param(
            [string]$Cloud = 'commercial',
            [string]$IdentityConstraints = 'entra-ds',
            [string]$ExistingHub = 'none',
            [string]$Status = 'aligned',
            [string]$CostGuardOutcome = 'positive',
            [string]$InfraPosture = 'near-zero',
            [string]$ComplianceProfile = 'standard',
            [string]$IsolationClass = 'standard',
            [string]$ProfileSolution = 'fslogix',
            [string]$ProfileStorageType = 'azure-files',
            [string]$SampleBand = '26-100',
            [object[]]$Waivers = @(),
            [bool]$ResidencyRequired = $false,
            [string[]]$ResidencyRegions = @()
        )
        return [ordered]@{
            schema              = 'avd-intake/v2'
            estate              = 'est-0a1b2c3d'
            answeredOn          = '2026-12-27'
            cloud               = $Cloud
            complianceProfile   = $ComplianceProfile
            isolationClass      = $IsolationClass
            residency           = [ordered]@{
                required = $ResidencyRequired
                regions  = @($ResidencyRegions)
            }
            preferredRegions    = @(if ($Cloud -eq 'usgov') { 'usgovvirginia' } else { 'eastus2' })
            existingHub         = $ExistingHub
            identityConstraints = $IdentityConstraints
            workingHours        = [ordered]@{
                start    = '08:00'
                end      = '18:00'
                days     = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri')
                timeZone = 'America/Chicago'
            }
            infraPosture        = $InfraPosture
            profileSolution     = $ProfileSolution
            profileStorageType  = $ProfileStorageType
            sampleBand          = $SampleBand
            waivers             = @($Waivers)
            interrogation       = [ordered]@{
                ruleSetSha256     = 'sha256:' + ('1' * 64)
                designFingerprint = 'sha256:' + ('2' * 64)
                status            = $Status
                costGuardOutcome  = $CostGuardOutcome
            }
        }
    }

    function script:Write-IntakeJsonFile {
        param(
            [Parameter(Mandatory)][System.Collections.IDictionary]$Intake,
            [Parameter(Mandatory)][string]$Directory,
            [string]$FileName = 'intake-v2.json'
        )
        $target = Join-Path $Directory $FileName
        $json = [System.Text.Json.JsonSerializer]::Serialize(
            $Intake,
            [object],
            [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true }
        )
        return (Write-AtomicHardenedFile -Path $target -Content ($json + "`n") -BaseDirectory $Directory)
    }

    $script:TestTempRoot = New-TestHardenedDir -Prefix 'avdops-ws3-root-'
}

AfterAll {
    if (Test-Path -LiteralPath $script:TestTempRoot) {
        Remove-Item -LiteralPath $script:TestTempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'ConvertFrom-AvdIntakeToDeployConfig Help Parity and AST Safety' {
    It 'passes Check-PsHelpParity.ps1 for both ConvertFrom-AvdIntakeToDeployConfig.ps1 and Invoke-FederalAvdDeploy.ps1' {
        $parityScript = Join-Path $script:RepoRoot 'scripts/ops/Check-PsHelpParity.ps1'
        if (Test-Path -LiteralPath $parityScript -PathType Leaf) {
            $out = & pwsh -NoProfile -File $parityScript -Root $script:RepoRoot -EntryPoints 'scripts/deploy/Invoke-FederalAvdDeploy.ps1,scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1'
            $LASTEXITCODE | Should -Be 0
            ($out -join "`n") | Should -Match 'RESULT PASS 2 PowerShell entry-point script\(s\) verified'
        }
        else {
            foreach ($relScript in @('scripts/deploy/Invoke-FederalAvdDeploy.ps1', 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1')) {
                $sp = Join-Path $script:RepoRoot $relScript
                $t = $null; $e = $null
                $sAst = [System.Management.Automation.Language.Parser]::ParseFile($sp, [ref]$t, [ref]$e)
                @($e).Count | Should -Be 0
                $hdrEnd = if ($sAst.ParamBlock) { $sAst.ParamBlock.Extent.StartOffset } else { $sAst.Extent.Text.Length }
                $hdrText = $sAst.Extent.Text.Substring(0, $hdrEnd)
                $hdrText | Should -Not -Match '(?m)^[ \t]*#[^\r\n]*\r?\n[ \t]*<#'
                $helpObj = Get-Help -Name $sp -Full
                $syn = ("$($helpObj.Synopsis)").Trim()
                $syn | Should -Not -BeNullOrEmpty
                $syn | Should -Not -Match '\.ps1(\s|$)'
                $declared = @($sAst.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
                $rawDocParams = @([regex]::Matches($hdrText, '(?im)^\s*\.PARAMETER\s+([A-Za-z0-9_]+)') | ForEach-Object { $_.Groups[1].Value })
                $helpMap = @{}
                foreach ($hp in @($helpObj.parameters.parameter)) { $helpMap["$($hp.name)"] = $hp }
                foreach ($pname in $declared) {
                    ($rawDocParams -contains $pname) | Should -BeTrue -Because "$relScript missing .PARAMETER $pname"
                    $helpMap.ContainsKey($pname) | Should -BeTrue -Because "$relScript Get-Help missing $pname"
                }
                foreach ($dp in $rawDocParams) {
                    ($declared -contains $dp) | Should -BeTrue -Because "$relScript orphaned .PARAMETER $dp"
                }
            }
        }
    }

    It 'parses cleanly with zero AST syntax errors or banned commands' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ConverterScriptPath, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0

        $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($c in $calls) {
            $cmdName = $c.GetCommandName()
            $cmdName | Should -Not -BeIn @('Start-Transcript', 'Invoke-Expression', 'iex', 'Set-AzOperationalInsightsWorkspace')
            if ($cmdName -eq 'ConvertFrom-SecureString') {
                $c.Extent.Text | Should -Not -Match '(?i)-AsPlainText\b'
            }
        }
    }
}

Describe 'Golden Repeatability, Deterministic -NowUtc, and Schema / Estimate Parity' {
    It 'produces byte-for-byte identical deploy-config/v1 outputs with fixed -NowUtc and varies horizonDays deterministically' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'golden')
        $intakePath = Write-IntakeJsonFile -Directory $dir -Intake (New-ValidIntakeV2 -IdentityConstraints 'entra-ds' -InfraPosture 'enterprise' -ComplianceProfile 'itar-cui' -IsolationClass 'regulated-itar-cui' -ProfileStorageType 'anf')
        $out1 = Join-Path $dir 'deploy-config-1.json'
        $out2 = Join-Path $dir 'deploy-config-2.json'

        $commonArgs = @{
            Path                    = $intakePath
            TenantId                = $script:TenantId
            TargetSubscriptionId    = $script:SubId
            ApprovedSubscriptions   = @($script:SubId, $script:SubId2)
            Location                = 'eastus2'
            Identifier              = 'avdlab'
            VirtualMachineNamePrefix = 'avdsh'
            TeardownDeadlineUtc     = '2027-01-03T04:00:00Z'
            FederalAvdRef           = $script:PinnedSha40
            LabRunId                = 'lab-20261227-ws3'
            NowUtc                  = $script:FixedNow
            RepoRoot                = $script:RepoRoot
        }

        $cfg1 = & $script:ConverterScriptPath @commonArgs -OutputPath $out1
        $cfg2 = & $script:ConverterScriptPath @commonArgs -OutputPath $out2

        $bytes1 = [System.IO.File]::ReadAllBytes($out1)
        $bytes2 = [System.IO.File]::ReadAllBytes($out2)
        [System.Convert]::ToHexString($bytes1) | Should -Be ([System.Convert]::ToHexString($bytes2))

        $schema = (Get-DeployContract -RepoRoot $script:RepoRoot).ConfigSchema
        (Test-DeployJsonSchema -Data $cfg1 -Schema $schema -ThrowOnError).Valid | Should -BeTrue
        $cfg1['horizonDays'] | Should -Be 7
        $cfg1['identitySolution'] | Should -Be 'EntraDomainServices'
        $cfg1['isLab'] | Should -BeTrue
        $cfg1['externalAttachEligible'] | Should -BeTrue
        $cfg1['keyVaultEnablePurgeProtection'] | Should -BeFalse
        $cfg1['keyVaultRetentionInDays'] | Should -Be 7
        $cfg1['hsmRetentionDays'] | Should -Be 7
        $cfg1['enableMonitoring'] | Should -BeTrue
        [decimal]$cfg1['logAnalyticsOverrunUsd'] | Should -BeGreaterThan 0
        $cfg1['storageBackend'] | Should -Be 'anf'
        $cfg1['usageAssumptions']['anfCapacityPoolTiB'] | Should -Be 4
        $cfg1['unknownCeilings'].Contains('managedHsm:StandardB1') | Should -BeTrue
        $cfg1['unknownCeilings'].Contains('anf:capacityPoolTiB') | Should -BeTrue
        $cfg1['unknownCeilings'].Contains('logAnalytics:PerGB2018') | Should -BeTrue

        # Deterministic shift when -NowUtc advances by 2 days and 1 hour
        $laterNow = [DateTimeOffset]::Parse('2026-12-29T05:00:00Z')
        $cfgLater = & $script:ConverterScriptPath @commonArgs -NowUtc $laterNow
        $cfgLater['horizonDays'] | Should -Be 5

        # Offline estimate via Invoke-FederalAvdDeploy.ps1 -EstimateOnly succeeds cleanly
        $estOutDir = New-HardenedDirectory -Path (Join-Path $dir 'est-out')
        $deployOut = & pwsh -NoProfile -NonInteractive -File $script:DeployScriptPath -ConfigFile $out1 -EstimateOnly -NowUtc $script:FixedNow -OutputPath $estOutDir 2>&1
        $LASTEXITCODE | Should -Be 0
        $writtenEst = Read-DeployJsonSafe -Path (Join-Path $estOutDir 'written-cost-estimate.json')
        $writtenEst['schema'] | Should -Be 'written-cost-estimate/v2'
        [decimal]$writtenEst['totalCeilingUsd'] | Should -BeGreaterThan 0
        [decimal]$writtenEst['logAnalyticsOverrunUsd'] | Should -BeGreaterThan 0
        ($deployOut -join "`n") | Should -Match '"written-cost-estimate/v2"'
    }

    It 'executes Invoke-FederalAvdDeploy.ps1 -EstimateOnly with mocked Az calls cleanly and enforces unresolved unknowns' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'est-mock')
        $intakePath = Write-IntakeJsonFile -Directory $dir -Intake (New-ValidIntakeV2 -IdentityConstraints 'entra-only' -InfraPosture 'near-zero' -SampleBand '10-25')
        $cfgPath = Join-Path $dir 'poc-config.json'

        $cfg = & $script:ConverterScriptPath -Path $intakePath -TenantId $script:TenantId `
            -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
            -Location 'eastus2' -Identifier 'avdpoc' -VirtualMachineNamePrefix 'avdpocsh' `
            -TeardownDeadlineUtc '2026-12-30T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
            -LabRunId 'lab-20261227-poc' -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' `
            -OutputPath $dir -RepoRoot $script:RepoRoot
        $cfg['path'] | Should -Be 'poc'
        $cfg['horizonDays'] | Should -Be 3

        $writtenCfgPath = Join-Path $dir 'deploy-config.json'
        Test-Path -LiteralPath $writtenCfgPath | Should -BeTrue

        $cliCode = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $writtenCfgPath -EstimateOnly -NowUtc $script:FixedNow -RepoRoot $script:RepoRoot
        $cliCode | Should -Be 0

        # Unresolved unknown ceiling fails closed with exit code 1 under -EstimateOnly
        $badCfg = Read-DeployJsonSafe -Path $writtenCfgPath
        $badCfg.Remove('unknownCeilings') | Out-Null
        $badCfgPath = Write-IntakeJsonFile -Directory $dir -FileName 'bad-est.json' -Intake $badCfg
        $badCode = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $badCfgPath -EstimateOnly -NowUtc $script:FixedNow -RepoRoot $script:RepoRoot 2>$null
        $badCode | Should -Be 1
    }
}

Describe 'Fail-Closed Readiness, Cost Guard, Waivers, Identity, Subscriptions, and Safety Defaults' {
    It 'fails closed on missing or non-aligned interrogation status and unacknowledged costGuardOutcome' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'readiness')
        $baseArgs = @{
            TenantId                 = $script:TenantId
            TargetSubscriptionId     = $script:SubId
            ApprovedSubscriptions    = @($script:SubId)
            Location                 = 'eastus2'
            Identifier               = 'avdlab'
            VirtualMachineNamePrefix = 'avdsh'
            TeardownDeadlineUtc      = '2026-12-30T04:00:00Z'
            FederalAvdRef            = $script:PinnedSha40
            LabRunId                 = 'lab-20261227-r1'
            NowUtc                   = $script:FixedNow
            RepoRoot                 = $script:RepoRoot
        }

        foreach ($badStatus in @('aligned-with-blockers', 'incomplete', 'blocked', 'unsupported-environment')) {
            $iDoc = New-ValidIntakeV2 -Status $badStatus
            $p = Write-IntakeJsonFile -Directory $dir -FileName "status-$badStatus.json" -Intake $iDoc
            { & $script:ConverterScriptPath @baseArgs -Path $p } | Should -Throw '*interrogation.status*'
        }

        $v1Doc = New-ValidIntakeV2
        $v1Doc['schema'] = 'avd-intake/v1'
        $pV1 = Write-IntakeJsonFile -Directory $dir -FileName 'v1.json' -Intake $v1Doc
        { & $script:ConverterScriptPath @baseArgs -Path $pV1 } | Should -Throw '*avd-intake/v2*'

        foreach ($badCg in @('unknown', 'non-positive')) {
            $cgDoc = New-ValidIntakeV2 -CostGuardOutcome $badCg
            $pCg = Write-IntakeJsonFile -Directory $dir -FileName "cg-$badCg.json" -Intake $cgDoc
            { & $script:ConverterScriptPath @baseArgs -Path $pCg } | Should -Throw '*AcknowledgeCostGuardTension*'
            $okCg = & $script:ConverterScriptPath @baseArgs -Path $pCg -AcknowledgeCostGuardTension
            $okCg['schema'] | Should -Be 'deploy-config/v2'
        }
    }

    It 'validates waivers against evaluationDate (-NowUtc) and fails closed on expired, future, missing, or malformed entries' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'waivers')
        $baseArgs = @{
            TenantId                 = $script:TenantId
            TargetSubscriptionId     = $script:SubId
            ApprovedSubscriptions    = @($script:SubId)
            Location                 = 'eastus2'
            Identifier               = 'avdlab'
            VirtualMachineNamePrefix = 'avdsh'
            TeardownDeadlineUtc      = '2027-01-02T04:00:00Z'
            FederalAvdRef            = $script:PinnedSha40
            LabRunId                 = 'lab-20261227-w1'
            RepoRoot                 = $script:RepoRoot
        }

        $activeWaiver = [ordered]@{
            checkId      = 'asm-files-private-endpoint'
            scopeId      = 'sub-1a2b3c4d'
            reasonCode   = 'third-party-equivalent'
            approverRole = 'security-architect'
            expiryDays   = 30
            approvedOn   = '2026-12-01'
            evidenceHash = $script:ValidHash
        }
        $pActive = Write-IntakeJsonFile -Directory $dir -FileName 'waiver-active.json' -Intake (New-ValidIntakeV2 -Waivers @($activeWaiver))

        # Active on 2026-12-27 and exact expiry boundary 2026-12-31
        (& $script:ConverterScriptPath @baseArgs -Path $pActive -NowUtc ([DateTimeOffset]::Parse('2026-12-27T12:00:00Z')))['schema'] | Should -Be 'deploy-config/v2'
        (& $script:ConverterScriptPath @baseArgs -Path $pActive -NowUtc ([DateTimeOffset]::Parse('2026-12-31T23:59:59Z')))['schema'] | Should -Be 'deploy-config/v2'

        # Expired on 2027-01-01
        { & $script:ConverterScriptPath @baseArgs -Path $pActive -NowUtc ([DateTimeOffset]::Parse('2027-01-01T00:00:00Z')) } | Should -Throw '*expired*'

        # Future approvedOn relative to evaluationDate fails closed
        $futureWaiver = [ordered]@{
            checkId      = 'asm-files-private-endpoint'
            scopeId      = 'sub-1a2b3c4d'
            reasonCode   = 'accepted-risk'
            approverRole = 'risk-owner'
            expiryDays   = 90
            approvedOn   = '2026-12-28'
            evidenceHash = $script:ValidHash
        }
        $pFuture = Write-IntakeJsonFile -Directory $dir -FileName 'waiver-future.json' -Intake (New-ValidIntakeV2 -Waivers @($futureWaiver))
        { & $script:ConverterScriptPath @baseArgs -Path $pFuture -NowUtc $script:FixedNow } | Should -Throw '*in the future*'

        # Missing/malformed fields fail closed
        $badWaivers = @(
            @{ checkId = 'asm-files-private-endpoint'; scopeId = 'sub-1a2b3c4d'; reasonCode = 'accepted-risk'; expiryDays = 30; evidenceHash = $script:ValidHash; approvedOn = '2026-12-01' },
            @{ checkId = 'asm-files-private-endpoint'; scopeId = 'sub-1a2b3c4d'; reasonCode = 'accepted-risk'; approverRole = 'security-architect'; expiryDays = 30; evidenceHash = $script:ValidHash },
            @{ checkId = 'asm-files-private-endpoint'; scopeId = 'sub-1a2b3c4d'; reasonCode = 'accepted-risk'; approverRole = 'security-architect'; expiryDays = 45; approvedOn = '2026-12-01'; evidenceHash = $script:ValidHash },
            @{ checkId = 'asm-files-private-endpoint'; scopeId = 'sub-1a2b3c4d'; reasonCode = 'accepted-risk'; approverRole = 'security-architect'; expiryDays = 30; approvedOn = '2026-02-30'; evidenceHash = $script:ValidHash },
            @{ checkId = 'asm-files-private-endpoint'; scopeId = 'sub-1a2b3c4d'; reasonCode = 'accepted-risk'; approverRole = 'security-architect'; expiryDays = 30; approvedOn = '2026-12-01'; evidenceHash = 'sha256:bad' },
            @{ checkId = 'asm-files-private-endpoint'; scopeId = 'sub-1a2b3c4d'; reasonCode = 'accepted-risk'; approverRole = 'security-architect'; expiryDays = 30; approvedOn = '2026-12-01'; evidenceHash = $script:ValidHash; expired = $false }
        )
        for ($i = 0; $i -lt $badWaivers.Count; $i++) {
            $pBad = Write-IntakeJsonFile -Directory $dir -FileName "waiver-bad-$i.json" -Intake (New-ValidIntakeV2 -Waivers @($badWaivers[$i]))
            { & $script:ConverterScriptPath @baseArgs -Path $pBad -NowUtc $script:FixedNow } | Should -Throw
        }
    }

    It 'enforces strict identity mapping, subscription checks, non-lab opt-in, and output confinement' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'identity-confinement')
        $baseArgs = @{
            TenantId                 = $script:TenantId
            TargetSubscriptionId     = $script:SubId
            ApprovedSubscriptions    = @($script:SubId)
            Location                 = 'eastus2'
            Identifier               = 'avdlab'
            VirtualMachineNamePrefix = 'avdsh'
            TeardownDeadlineUtc      = '2027-01-03T04:00:00Z'
            FederalAvdRef            = $script:PinnedSha40
            LabRunId                 = 'lab-20261227-id1'
            NowUtc                   = $script:FixedNow
            RepoRoot                 = $script:RepoRoot
        }

        # Ambiguous identityConstraints fail without explicit compatible -IdentitySolution
        foreach ($amb in @('entra-only', 'hybrid-ad', 'undecided')) {
            $pAmb = Write-IntakeJsonFile -Directory $dir -FileName "id-$amb.json" -Intake (New-ValidIntakeV2 -IdentityConstraints $amb)
            { & $script:ConverterScriptPath @baseArgs -Path $pAmb } | Should -Throw
        }

        $pEntra = Write-IntakeJsonFile -Directory $dir -FileName 'id-entra-check.json' -Intake (New-ValidIntakeV2 -IdentityConstraints 'entra-only' -InfraPosture 'enterprise')
        { & $script:ConverterScriptPath @baseArgs -Path $pEntra -IdentitySolution 'EntraDomainServices' } | Should -Throw '*Incompatible*'
        (& $script:ConverterScriptPath @baseArgs -Path $pEntra -IdentitySolution 'EntraId')['identitySolution'] | Should -Be 'EntraId'

        $pHybrid = Write-IntakeJsonFile -Directory $dir -FileName 'id-hybrid-check.json' -Intake (New-ValidIntakeV2 -IdentityConstraints 'hybrid-ad')
        { & $script:ConverterScriptPath @baseArgs -Path $pHybrid -IdentitySolution 'EntraId' } | Should -Throw '*Incompatible*'
        (& $script:ConverterScriptPath @baseArgs -Path $pHybrid -IdentitySolution 'EntraKerberos-Hybrid')['identitySolution'] | Should -Be 'EntraKerberos-Hybrid'

        # Subscription validation: duplicates, empties, non-GUIDs, target missing from approved
        $pDs = Write-IntakeJsonFile -Directory $dir -FileName 'id-ds.json' -Intake (New-ValidIntakeV2 -IdentityConstraints 'entra-ds')
        { & $script:ConverterScriptPath @baseArgs -Path $pDs -ApprovedSubscriptions @($script:SubId, $script:SubId.ToUpperInvariant()) } | Should -Throw '*Duplicate*'
        { & $script:ConverterScriptPath @baseArgs -Path $pDs -ApprovedSubscriptions @($script:SubId, '') } | Should -Throw '*empty*'
        { & $script:ConverterScriptPath @baseArgs -Path $pDs -ApprovedSubscriptions @($script:SubId, 'not-a-guid') } | Should -Throw '*not a valid GUID*'
        { & $script:ConverterScriptPath @baseArgs -Path $pDs -ApprovedSubscriptions @($script:SubId2) } | Should -Throw '*must be included in ApprovedSubscriptions*'

        # Non-lab requires -NonLabOptIn and forces externalAttachEligible=$false & keyVaultEnablePurgeProtection=$true
        { & $script:ConverterScriptPath @baseArgs -Path $pDs -IsLab:$false } | Should -Throw '*NonLabOptIn*'
        $nonLabCfg = & $script:ConverterScriptPath @baseArgs -Path $pDs -IsLab:$false -NonLabOptIn
        $nonLabCfg['isLab'] | Should -BeFalse
        $nonLabCfg['externalAttachEligible'] | Should -BeFalse
        $nonLabCfg['keyVaultEnablePurgeProtection'] | Should -BeTrue
        $nonLabCfg['keyVaultRetentionInDays'] | Should -Be 90
        (Test-DeployJsonSchema -Data $nonLabCfg -Schema (Get-DeployContract -RepoRoot $script:RepoRoot).ConfigSchema -ThrowOnError).Valid | Should -BeTrue

        # Git-working-tree confinement & OneDrive refusal
        $inRepoTarget = Join-Path $script:RepoRoot '.tmp-ws3-blocked/deploy-config.json'
        { & $script:ConverterScriptPath @baseArgs -Path $pDs -OutputPath $inRepoTarget } | Should -Throw '*git working tree*'

        $prevOd = $env:OneDriveCommercial
        try {
            $odDir = Join-Path $dir 'od-sync'
            $env:OneDriveCommercial = $odDir
            { & $script:ConverterScriptPath @baseArgs -Path $pDs -OutputPath (Join-Path $odDir 'cfg.json') } | Should -Throw '*OneDrive*'
        }
        finally {
            $env:OneDriveCommercial = $prevOd
        }

        # Symlink target write refusal
        $symTarget = Join-Path $dir 'real.json'
        $symLink = Join-Path $dir 'sym.json'
        [void](Write-AtomicHardenedFile -Path $symTarget -Content '{}' -BaseDirectory $dir)
        $symMade = $false
        try {
            New-Item -ItemType SymbolicLink -Path $symLink -Target $symTarget -ErrorAction Stop | Out-Null
            $symMade = $true
        }
        catch { }
        if ($symMade) {
            { & $script:ConverterScriptPath @baseArgs -Path $pDs -OutputPath $symLink } | Should -Throw '*symlink*'
        }
    }
}

Describe 'RFC 8785 JCS Parity (PowerShell, Node.js, Python) and ADR 0065 Gate' {
    It 'matches interrogation-jcs-vectors.json 100% in PowerShell and Node.js and gates ADR 0065 status on Python parity' {
        $raw = [System.IO.File]::ReadAllText($script:JcsVectorsPath, [System.Text.UTF8Encoding]::new($false))
        $vectors = ConvertFrom-Json -InputObject $raw -AsHashtable

        # 1. PowerShell RFC 8785 JCS parity (edgeVectors, rejectedEdgeValues, designFingerprintVector, assessmentScopeDigestVector)
        foreach ($ev in $vectors['edgeVectors']) {
            $actual = ConvertTo-AvdJcsJson -InputObject $ev['input']
            $actual | Should -BeExactly $ev['expectedJcs'] -Because "PS edge vector '$($ev['name'])' must match RFC 8785 JCS"
        }

        { ConvertTo-AvdJcsJson -InputObject ([long]9007199254740992) } | Should -Throw '*safe integer*'
        { ConvertTo-AvdJcsJson -InputObject ([long]-9007199254740992) } | Should -Throw '*safe integer*'
        { ConvertTo-AvdJcsJson -InputObject ([double]9007199254740992) } | Should -Throw '*safe integer*'
        { ConvertTo-AvdJcsJson -InputObject ([double]-9007199254740992) } | Should -Throw '*safe integer*'
        { ConvertTo-AvdJcsJson -InputObject ([double]1e21) } | Should -Throw '*safe integer*'
        { ConvertTo-AvdJcsJson -InputObject ([double]::NaN) } | Should -Throw '*Non-finite*'
        { ConvertTo-AvdJcsJson -InputObject ([double]::PositiveInfinity) } | Should -Throw '*Non-finite*'
        { ConvertTo-AvdJcsJson -InputObject ([double]::NegativeInfinity) } | Should -Throw '*Non-finite*'
        { ConvertTo-AvdJcsJson -InputObject ([string][char]0xD800) } | Should -Throw '*surrogate*'
        { ConvertTo-AvdJcsJson -InputObject ([string][char]0xDFFF) } | Should -Throw '*surrogate*'

        $dfVec = $vectors['designFingerprintVector']
        $dfObj = [ordered]@{
            activeWaivers        = @(Resolve-AvdJcsSortedItems -Items $dfVec['activeWaivers'])
            resolvedScopeVectors = @(Resolve-AvdJcsSortedItems -Items $dfVec['resolvedScopeVectors'])
        }
        (ConvertTo-AvdJcsJson -InputObject $dfObj) | Should -BeExactly $dfVec['expectedJcs']
        (Get-AvdJcsSha256 -InputObject $dfObj) | Should -BeExactly $dfVec['expectedSha256']

        $asVec = $vectors['assessmentScopeDigestVector']
        $asObj = [ordered]@{
            scopes  = @(Resolve-AvdJcsSortedItems -Items $asVec['scopes'])
            waivers = @(Resolve-AvdJcsSortedItems -Items $asVec['waivers'])
        }
        (ConvertTo-AvdJcsJson -InputObject $asObj) | Should -BeExactly $asVec['expectedJcs']
        (Get-AvdJcsSha256 -InputObject $asObj) | Should -BeExactly $asVec['expectedSha256']

        # 2. Node.js RFC 8785 JCS parity (against sibling avd-current-state interrogate-core.mjs when present, plus standalone Node check in CI)
        $nodeHelper = Join-Path $script:TestTempRoot 'jcs_node_check.mjs'
        $siblingCore = Join-Path (Split-Path -Parent $script:RepoRoot) 'avd-current-state/site/interrogate/interrogate-core.mjs'
        $nodeScript = @'
import { readFileSync, existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { pathToFileURL } from 'node:url';

const [vecPath, siblingCorePath] = process.argv.slice(2);
const v = JSON.parse(readFileSync(vecPath, 'utf8'));

function jcsEscape(s) {
  let out = '"';
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c === 0x08) out += '\\b';
    else if (c === 0x09) out += '\\t';
    else if (c === 0x0a) out += '\\n';
    else if (c === 0x0c) out += '\\f';
    else if (c === 0x0d) out += '\\r';
    else if (c === 0x22) out += '\\"';
    else if (c === 0x5c) out += '\\\\';
    else if (c < 0x20) out += '\\u' + c.toString(16).padStart(4, '0');
    else if (c >= 0xd800 && c <= 0xdbff) {
      const next = i + 1 < s.length ? s.charCodeAt(i + 1) : 0;
      if (next >= 0xdc00 && next <= 0xdfff) { out += s[i] + s[i + 1]; i += 1; }
      else throw new RangeError('lone high surrogate');
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      throw new RangeError('lone low surrogate');
    } else out += s[i];
  }
  return out + '"';
}
function utf16Cmp(a, b) { return a < b ? -1 : a > b ? 1 : 0; }
function jcsLocal(obj) {
  if (obj === null) return 'null';
  if (typeof obj === 'boolean') return obj ? 'true' : 'false';
  if (typeof obj === 'number') {
    if (!Number.isFinite(obj)) throw new RangeError('non-finite');
    if (Object.is(obj, -0) || obj === 0) return '0';
    if (Number.isInteger(obj) && (obj < -9007199254740991 || obj > 9007199254740991)) throw new RangeError('unsafe int');
    return JSON.stringify(obj);
  }
  if (typeof obj === 'bigint') throw new RangeError('bigint');
  if (typeof obj === 'string') return jcsEscape(obj);
  if (Array.isArray(obj)) return '[' + obj.map(jcsLocal).join(',') + ']';
  const keys = Object.keys(obj).sort(utf16Cmp);
  return '{' + keys.map((k) => `${jcsEscape(k)}:${jcsLocal(obj[k])}`).join(',') + '}';
}

let jcsFn = jcsLocal;
let shaFn = async (o) => 'sha256:' + createHash('sha256').update(jcsLocal(o), 'utf8').digest('hex');
if (siblingCorePath && existsSync(siblingCorePath)) {
  const core = await import(pathToFileURL(siblingCorePath).href);
  jcsFn = core.jcsDumps;
  shaFn = core.sha256JcsHex;
}

for (const ev of v.edgeVectors) {
  const got = jcsFn(ev.input);
  if (got !== ev.expectedJcs) throw new Error(`JS edge ${ev.name}: ${got} !== ${ev.expectedJcs}`);
}
for (const bad of [BigInt(v.rejectedEdgeValues.unsafeInt), BigInt(v.rejectedEdgeValues.unsafeNegativeInt), 9007199254740992, -9007199254740992, 1e21, NaN, Infinity, -Infinity, String.fromCharCode(0xD800), String.fromCharCode(0xDFFF)]) {
  let threw = false;
  try { jcsFn(bad); } catch { threw = true; }
  if (!threw) throw new Error(`JS failed to reject ${String(bad)}`);
}
const dfObj = {
  activeWaivers: [...v.designFingerprintVector.activeWaivers].sort((a, b) => utf16Cmp(jcsFn(a), jcsFn(b))),
  resolvedScopeVectors: [...v.designFingerprintVector.resolvedScopeVectors].sort((a, b) => utf16Cmp(jcsFn(a), jcsFn(b))),
};
if (jcsFn(dfObj) !== v.designFingerprintVector.expectedJcs) throw new Error('JS DF JCS mismatch');
if ((await shaFn(dfObj)) !== v.designFingerprintVector.expectedSha256) throw new Error('JS DF SHA mismatch');

const asObj = {
  scopes: [...v.assessmentScopeDigestVector.scopes].sort((a, b) => utf16Cmp(jcsFn(a), jcsFn(b))),
  waivers: [...v.assessmentScopeDigestVector.waivers].sort((a, b) => utf16Cmp(jcsFn(a), jcsFn(b))),
};
if (jcsFn(asObj) !== v.assessmentScopeDigestVector.expectedJcs) throw new Error('JS AS JCS mismatch');
if ((await shaFn(asObj)) !== v.assessmentScopeDigestVector.expectedSha256) throw new Error('JS AS SHA mismatch');
'@
        [System.IO.File]::WriteAllText($nodeHelper, $nodeScript, [System.Text.UTF8Encoding]::new($false))
        & node $nodeHelper $script:JcsVectorsPath $siblingCore
        $LASTEXITCODE | Should -Be 0

        # 3. Python scripts/interrogation/interrogate.py JCS parity + ADR 0065 status consistency (when avd-ops tree is present)
        $interrogatePy = Join-Path $script:RepoRoot 'scripts/interrogation/interrogate.py'
        $adr0065Path = Join-Path $script:RepoRoot 'docs/knowledge/decisions/0065-cross-repo-interrogation-integration.md'
        if ((Test-Path -LiteralPath $interrogatePy -PathType Leaf) -and (Test-Path -LiteralPath $adr0065Path -PathType Leaf)) {
            $pyHelper = Join-Path $script:TestTempRoot 'jcs_py_check.py'
            $pyScript = @'
import json, sys
from pathlib import Path

repo_root = Path(sys.argv[1])
vec_path = Path(sys.argv[2])
sys.path.insert(0, str(repo_root))
from scripts.interrogation.interrogate import jcs_dumps, sha256_jcs

v = json.loads(vec_path.read_text(encoding="utf-8"))
for ev in v["edgeVectors"]:
    got = jcs_dumps(ev["input"])
    assert got == ev["expectedJcs"], f"{ev['name']}: {got!r} != {ev['expectedJcs']!r}"

for bad in [int(v["rejectedEdgeValues"]["unsafeInt"]), int(v["rejectedEdgeValues"]["unsafeNegativeInt"]), float("nan"), float("inf"), float("-inf")]:
    try:
        jcs_dumps(bad)
        raise AssertionError(f"Python failed to reject {bad!r}")
    except ValueError:
        pass

df = v["designFingerprintVector"]
df_obj = {
    "activeWaivers": sorted(df["activeWaivers"], key=lambda x: jcs_dumps(x).encode("utf-16-be")),
    "resolvedScopeVectors": sorted(df["resolvedScopeVectors"], key=lambda x: jcs_dumps(x).encode("utf-16-be")),
}
assert jcs_dumps(df_obj) == df["expectedJcs"]
assert "sha256:" + sha256_jcs(df_obj) == df["expectedSha256"]

asv = v["assessmentScopeDigestVector"]
as_obj = {
    "scopes": sorted(asv["scopes"], key=lambda x: jcs_dumps(x).encode("utf-16-be")),
    "waivers": sorted(asv["waivers"], key=lambda x: jcs_dumps(x).encode("utf-16-be")),
}
assert jcs_dumps(as_obj) == asv["expectedJcs"]
assert "sha256:" + sha256_jcs(as_obj) == asv["expectedSha256"]

rejected_failures = []
for label, val in [
    ("unsafeIntegralFloat:9007199254740992", 9007199254740992.0),
    ("unsafeIntegralFloat:-9007199254740992", -9007199254740992.0),
    ("unsafeIntegralFloat:1e21", 1e21),
    ("loneSurrogate:D800", "\ud800"),
    ("loneSurrogate:DFFF", "\udfff"),
]:
    try:
        jcs_dumps(val)
        rejected_failures.append(label)
    except Exception:
        pass

print(json.dumps({"rejectedEdgeFailures": rejected_failures}))
'@
            [System.IO.File]::WriteAllText($pyHelper, $pyScript, [System.Text.UTF8Encoding]::new($false))
            $pyJson = if (Get-Command 'py' -ErrorAction SilentlyContinue) {
                & py -3 $pyHelper $script:RepoRoot $script:JcsVectorsPath
            }
            else {
                & python3 $pyHelper $script:RepoRoot $script:JcsVectorsPath
            }
            $LASTEXITCODE | Should -Be 0
            $pyParsed = $pyJson | ConvertFrom-Json

            $adr0065 = [System.IO.File]::ReadAllText($adr0065Path)
            if (@($pyParsed.rejectedEdgeFailures).Count -gt 0) {
                $adr0065 | Should -Match '(?m)^status:\s*proposed\s*$'
            }
            else {
                $adr0065 | Should -Match '(?m)^status:\s*accepted\s*$'
            }
        }
    }
}

Describe 'C37 CAF Bindings, Audit Retention Gate, and StrictNaming Parity' {
    It 'merges org + stamp C37 bindings, enforces readOnlyPlatformSubscriptions disjointness, and emits namingConvention/tags/RG overrides' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'c37-merge')
        $subRo = '44444444-4444-4444-4444-444444444444'
        $orgDoc = [ordered]@{
            schema = 'avd-caf-binding/v1'
            layer = 'org'
            profileName = 'contoso-org'
            tenantId = $script:TenantId
            approvedSubscriptions = @($script:SubId, $script:SubId2)
            monitoringSubscription = [ordered]@{
                subscriptionId = $subRo
                readOnlyPlatformSubscription = $true
            }
            naming = [ordered]@{
                components = @('resourceType', 'workload', 'purpose', 'environment', 'location')
                delimiter = '-'
                workload = 'avd'
                environment = 'prod'
                resourceTypeCodes = [ordered]@{
                    hostPools = 'vdpool'
                }
            }
            tagging = [ordered]@{
                requiredTagKeys = @('environment', 'workload', 'owner', 'costCenter')
                standardTags = [ordered]@{
                    environment = 'prod'
                    workload = 'avd'
                    owner = 'platform-team'
                    costCenter = 'cc-1000'
                }
                customTags = [ordered]@{
                    orgUnit = 'vdi'
                }
            }
            resourceGroups = [ordered]@{
                strategy = 'layered'
            }
            subscriptionGovernance = [ordered]@{
                allowedLocations = @('eastus2', 'centralus')
            }
        }
        $stampDoc = [ordered]@{
            schema = 'avd-caf-binding/v1'
            layer = 'stamp'
            profileName = 'contoso-eus2-stamp'
            targetSubscriptionId = $script:SubId
            identifier = 'avd01'
            virtualMachineNamePrefix = 'avdvm'
            naming = [ordered]@{
                components = @('resourceType', 'workload', 'purpose', 'customToken1', 'location')
                delimiter = '-'
                customToken1 = 'eus2'
                locationAbbreviation = 'eus2'
            }
            tagging = [ordered]@{
                requiredTagKeys = @('environment', 'workload', 'owner', 'costCenter', 'stamp')
                standardTags = [ordered]@{
                    owner = 'stamp-team'
                }
                customTags = [ordered]@{
                    stamp = 'eus2-01'
                }
            }
            resourceGroups = [ordered]@{
                strategy = 'layered'
                overrides = [ordered]@{
                    vnetResourceGroupName = 'rg-contoso-net-eus2'
                }
            }
            platformReferences = [ordered]@{
                existingVnetResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-contoso-net-eus2/providers/Microsoft.Network/virtualNetworks/vnet-contoso-eus2"
                existingSubnetResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-contoso-net-eus2/providers/Microsoft.Network/virtualNetworks/vnet-contoso-eus2/subnets/snet-hosts"
            }
        }
        $orgPath = Write-IntakeJsonFile -Directory $dir -FileName 'org.json' -Intake $orgDoc
        $stampPath = Write-IntakeJsonFile -Directory $dir -FileName 'stamp.json' -Intake $stampDoc
        $intakePath = Write-IntakeJsonFile -Directory $dir -Intake (New-ValidIntakeV2 -IdentityConstraints 'hybrid-ad' -ExistingHub 'azure-hub' -InfraPosture 'enterprise' -ComplianceProfile 'itar-cui' -IsolationClass 'regulated-itar-cui' -ProfileStorageType 'anf' -ResidencyRequired $true -ResidencyRegions @('eastus2', 'centralus'))

        $cfg = & $script:ConverterScriptPath -Path $intakePath -Location 'eastus2' `
            -TeardownDeadlineUtc '2027-01-10T04:00:00Z' -LabRunId 'prod-c37-01' `
            -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
            -IsLab:$false -NonLabOptIn -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
            -AuditRetentionDays 365 -EstimatedMonthlyIngestionGb 10.0 -RepoRoot $script:RepoRoot

        $cfg['tenantId'] | Should -Be $script:TenantId
        $cfg['targetSubscriptionId'] | Should -Be $script:SubId
        $cfg['identifier'] | Should -Be 'avd01'
        $cfg['virtualMachineNamePrefix'] | Should -Be 'avdvm'
        @($cfg['readOnlyPlatformSubscriptions']) | Should -Be @($subRo)
        $cfg['monitoringSubscriptionId'] | Should -Be $subRo
        $cfg['tags']['owner'] | Should -Be 'stamp-team'
        $cfg['tags']['stamp'] | Should -Be 'eus2-01'
        @($cfg['requiredTagKeys']) | Should -Be @('costCenter', 'environment', 'owner', 'stamp', 'workload')
        $cfg['resourceGroupOverrides']['vnetResourceGroupName'] | Should -Be 'rg-contoso-net-eus2'
        $cfg['auditRetentionDays'] | Should -Be 365
        $cfg['estimatedMonthlyIngestionGb'] | Should -Be 10.0
        $cfg['usageAssumptions']['logAnalyticsExtendedRetentionGb'] | Should -Be ([math]::Round(10.0 * ((365 - 31) / 30.4375), 4))
        $cfg['unknownCeilings']['logAnalytics:ExtendedRetention'] | Should -Be 1.0

        # -StrictNaming fails closed when template projection warnings exist
        {
            & $script:ConverterScriptPath -Path $intakePath -Location 'eastus2' `
                -TeardownDeadlineUtc '2027-01-10T04:00:00Z' -LabRunId 'prod-c37-strict' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
                -AuditRetentionDays 365 -EstimatedMonthlyIngestionGb 10.0 -StrictNaming -RepoRoot $script:RepoRoot
        } | Should -Throw '*E_STRICT_NAMING*'

        # Lab auditRetentionDays > 31 fails closed
        {
            & $script:ConverterScriptPath -Path $intakePath -Location 'eastus2' `
                -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -LabRunId 'lab-c37-ret' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$true -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
                -AuditRetentionDays 90 -RepoRoot $script:RepoRoot
        } | Should -Throw '*E_CAF_AUDIT_RETENTION_LAB_GATE*'

        # Non-lab auditRetentionDays > 31 without EstimatedMonthlyIngestionGb fails closed
        {
            & $script:ConverterScriptPath -Path $intakePath -Location 'eastus2' `
                -TeardownDeadlineUtc '2027-01-10T04:00:00Z' -LabRunId 'prod-c37-noing' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
                -AuditRetentionDays 90 -RepoRoot $script:RepoRoot
        } | Should -Throw '*E_CAF_AUDIT_RETENTION_INGESTION_REQUIRED*'

        # Overlapping read-only subscription fails closed
        $badOrg = [ordered]@{} + $orgDoc
        $badOrg['monitoringSubscription'] = [ordered]@{ subscriptionId = $script:SubId2; readOnlyPlatformSubscription = $true }
        $badOrgPath = Write-IntakeJsonFile -Directory $dir -FileName 'bad-org.json' -Intake $badOrg
        {
            & $script:ConverterScriptPath -Path $intakePath -Location 'eastus2' `
                -TeardownDeadlineUtc '2027-01-10T04:00:00Z' -LabRunId 'prod-c37-ro' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -OrgCafBindingPath $badOrgPath -CafBindingPath $stampPath `
                -RepoRoot $script:RepoRoot
        } | Should -Throw '*E_SUB_DISJOINTNESS*'

        # Reserved lab tag fails closed
        $badStamp = [ordered]@{} + $stampDoc
        $badStamp['tagging'] = [ordered]@{ customTags = [ordered]@{ 'avdops-lab-run' = 'spoof' } }
        $badStampPath = Write-IntakeJsonFile -Directory $dir -FileName 'bad-stamp.json' -Intake $badStamp
        {
            & $script:ConverterScriptPath -Path $intakePath -Location 'eastus2' `
                -TeardownDeadlineUtc '2027-01-10T04:00:00Z' -LabRunId 'prod-c37-tag' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -OrgCafBindingPath $orgPath -CafBindingPath $badStampPath `
                -RepoRoot $script:RepoRoot
        } | Should -Throw '*E_RESERVED_LAB_TAG*'
    }
}

Describe 'Wave 2A Option 1 BYO-Deployer Handoff (-HandoffOutputPath, -AllowByoHandoff, Exit Codes 3/0/1)' {
    It 'emits schema-valid byo-deployer-handoff/v1 with exit 3 default, exit 0 with -AllowByoHandoff, untouched -OutputPath, and stderr-only notices' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'byo-handoff')
        $byoSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).ByoHandoffSchema

        foreach ($hp in @('azure-local', 'avd-hybrid', 'mixed')) {
            $intake = New-ValidIntakeV2 -ProfileStorageType 'azureFiles'
            $intake['hostPlacement'] = $hp
            $intake['connectivity'] = 'connected'
            $intakePath = Write-IntakeJsonFile -Directory $dir -FileName "byo-$hp.json" -Intake $intake
            $staleOut = Join-Path $dir "stale-$hp.json"
            $staleSentinel = '{"stale":true}' + "`n"
            [void](Write-AtomicHardenedFile -Path $staleOut -Content $staleSentinel -BaseDirectory $dir)
            $handoffOut = Join-Path $dir "handoff-$hp.json"

            $psi = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
            $psi.ArgumentList.Add('-NoProfile')
            $psi.ArgumentList.Add('-NonInteractive')
            $psi.ArgumentList.Add('-File')
            $psi.ArgumentList.Add($script:ConverterScriptPath)
            $psi.ArgumentList.Add('-Path')
            $psi.ArgumentList.Add($intakePath)
            $psi.ArgumentList.Add('-NowUtc')
            $psi.ArgumentList.Add('2026-12-27T04:00:00Z')
            $psi.ArgumentList.Add('-OutputPath')
            $psi.ArgumentList.Add($staleOut)
            $psi.ArgumentList.Add('-HandoffOutputPath')
            $psi.ArgumentList.Add($handoffOut)
            $psi.ArgumentList.Add('-RepoRoot')
            $psi.ArgumentList.Add($script:RepoRoot)
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.UseShellExecute = $false
            $proc = [System.Diagnostics.Process]::Start($psi)
            $stdout = $proc.StandardOutput.ReadToEnd()
            $stderr = $proc.StandardError.ReadToEnd()
            $proc.WaitForExit()

            $proc.ExitCode | Should -Be 3 -Because "BYO handoff for $hp must default to exit 3 (stderr: $stderr)"
            $stdout.Trim() | Should -Be ''
            $stderr | Should -Match 'byo-deployer-handoff/v1'
            [System.IO.File]::ReadAllText($staleOut) | Should -BeExactly $staleSentinel

            $doc = Read-DeployJsonSafe -Path $handoffOut
            (Test-DeployJsonSchema -Data $doc -Schema $byoSchema -ThrowOnError).Valid | Should -BeTrue
            $doc['deployerContract'] | Should -Be 'none'
            $doc['hostPlacement'] | Should -Be $hp
            $doc['profileStorageType'] | Should -Be 'azure-files'
            $doc['billingDisclosures'].Count | Should -Be 5
            $doc['teardownDisclosures'].Count | Should -Be 10
        }

        # -AllowByoHandoff returns exit 0 and emits pure JSON on stdout when -HandoffOutputPath is omitted
        $hybridPath = Join-Path $dir 'byo-avd-hybrid.json'
        $psi0 = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
        foreach ($arg in @('-NoProfile', '-NonInteractive', '-File', $script:ConverterScriptPath, '-Path', $hybridPath, '-NowUtc', '2026-12-27T04:00:00Z', '-AllowByoHandoff', '-RepoRoot', $script:RepoRoot)) {
            $psi0.ArgumentList.Add($arg)
        }
        $psi0.RedirectStandardOutput = $true
        $psi0.RedirectStandardError = $true
        $psi0.UseShellExecute = $false
        $proc0 = [System.Diagnostics.Process]::Start($psi0)
        $stdout0 = $proc0.StandardOutput.ReadToEnd()
        $stderr0 = $proc0.StandardError.ReadToEnd()
        $proc0.WaitForExit()
        $proc0.ExitCode | Should -Be 0
        $stderr0 | Should -Match 'byo-deployer-handoff/v1'
        $parsed0 = Read-DeployJsonSafe -RawText $stdout0
        (Test-DeployJsonSchema -Data $parsed0 -Schema $byoSchema -ThrowOnError).Valid | Should -BeTrue
    }

    It 'fails closed exit 1 on L3 disconnected, azure + local-smb, expired waiver pre-branch, and -OutputPath == -HandoffOutputPath' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'byo-fail')

        # 1. L3 disconnected
        $l3 = New-ValidIntakeV2
        $l3['hostPlacement'] = 'azure-local'
        $l3['connectivity'] = 'disconnected'
        $l3Path = Write-IntakeJsonFile -Directory $dir -FileName 'l3.json' -Intake $l3

        # 2. azure + local-smb
        $azSmb = New-ValidIntakeV2 -ProfileStorageType 'local-smb'
        $azSmb['hostPlacement'] = 'azure'
        $azSmbPath = Write-IntakeJsonFile -Directory $dir -FileName 'az-smb.json' -Intake $azSmb

        # 3. Expired waiver before BYO branch
        $expByo = New-ValidIntakeV2 -Waivers @(
            [ordered]@{
                checkId      = 'asm-files-private-endpoint'
                scopeId      = 'sub-1a2b3c4d'
                reasonCode   = 'third-party-equivalent'
                approverRole = 'security-architect'
                expiryDays   = 30
                approvedOn   = '2026-10-01'
                evidenceHash = $script:ValidHash
            }
        )
        $expByo['hostPlacement'] = 'azure-local'
        $expPath = Write-IntakeJsonFile -Directory $dir -FileName 'exp-byo.json' -Intake $expByo

        foreach ($pair in @(@($l3Path, 'disconnected'), @($azSmbPath, 'local-smb'), @($expPath, 'expired'))) {
            $psiErr = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
            foreach ($arg in @('-NoProfile', '-NonInteractive', '-File', $script:ConverterScriptPath, '-Path', $pair[0], '-NowUtc', '2026-12-27T04:00:00Z', '-RepoRoot', $script:RepoRoot)) {
                $psiErr.ArgumentList.Add($arg)
            }
            $psiErr.RedirectStandardOutput = $true
            $psiErr.RedirectStandardError = $true
            $psiErr.UseShellExecute = $false
            $procErr = [System.Diagnostics.Process]::Start($psiErr)
            $outErr = $procErr.StandardOutput.ReadToEnd()
            $errText = $procErr.StandardError.ReadToEnd()
            $procErr.WaitForExit()
            $procErr.ExitCode | Should -Be 1
            $outErr.Trim() | Should -Be ''
            $errText | Should -Match $pair[1]
        }

        # 4. -OutputPath == -HandoffOutputPath collision
        $validByo = New-ValidIntakeV2
        $validByo['hostPlacement'] = 'azure-local'
        $validByoPath = Write-IntakeJsonFile -Directory $dir -FileName 'valid-byo.json' -Intake $validByo
        $collideFile = Join-Path $dir 'collide.json'
        $psiCol = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
        foreach ($arg in @('-NoProfile', '-NonInteractive', '-File', $script:ConverterScriptPath, '-Path', $validByoPath, '-NowUtc', '2026-12-27T04:00:00Z', '-OutputPath', $collideFile, '-HandoffOutputPath', $collideFile, '-RepoRoot', $script:RepoRoot)) {
            $psiCol.ArgumentList.Add($arg)
        }
        $psiCol.RedirectStandardOutput = $true
        $psiCol.RedirectStandardError = $true
        $psiCol.UseShellExecute = $false
        $procCol = [System.Diagnostics.Process]::Start($psiCol)
        $null = $procCol.StandardOutput.ReadToEnd()
        $errCol = $procCol.StandardError.ReadToEnd()
        $procCol.WaitForExit()
        $procCol.ExitCode | Should -Be 1
        $errCol | Should -Match 'same path'
        Test-Path -LiteralPath $collideFile | Should -BeFalse
    }
}

Describe 'PR #1 Option 2: Automated Lab CustomerManaged Default, Overrides, and sessionHostVmApplications' {
    It 'defaults automated lab to CustomerManaged ($0 HSM overrun, LA >= 0.5), honors overrides, and validates sessionHostVmApplications' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:TestTempRoot 'pr1-auto-cm')
        $intake = New-ValidIntakeV2 -IdentityConstraints 'hybrid-ad' -InfraPosture 'enterprise' -ProfileStorageType 'azure-files' -SampleBand '26-100'
        $intakePath = Write-IntakeJsonFile -Directory $dir -FileName 'auto-lab-intake.json' -Intake $intake

        $vmApps = @(
            [ordered]@{
                packageReferenceId             = "/subscriptions/$($script:SubId)/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal1/applications/guest/versions/1.0.0"
                order                          = 1
                treatFailureAsDeploymentFailure = $true
            }
        )

        # 1. Automated lab default -> CustomerManaged, PlatformManaged FSLogix, no hsmRetentionDays, LA >= 0.5, sessionHostVmApplications
        $cfgAutoLab = & $script:ConverterScriptPath -Path $intakePath -TenantId $script:TenantId `
            -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
            -Location 'eastus2' -Identifier 'avdacm' -VirtualMachineNamePrefix 'avdacm1' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
            -LabRunId 'lab-20261227-acm' -NowUtc $script:FixedNow -PathOverride 'automated' `
            -IdentitySolution 'EntraKerberos-Hybrid' -IsLab:$true -SessionHostVmApplications $vmApps `
            -RepoRoot $script:RepoRoot
        $cfgAutoLab['path'] | Should -Be 'automated'
        $cfgAutoLab['keyManagementDisks'] | Should -Be 'CustomerManaged'
        $cfgAutoLab['fslogixKeyManagementStorage'] | Should -Be 'PlatformManaged'
        $cfgAutoLab.Contains('hsmRetentionDays') | Should -BeFalse
        [decimal]$cfgAutoLab['logAnalyticsDailyQuotaGb'] | Should -BeGreaterOrEqual 0.5D
        $cfgAutoLab['sessionHostVmApplications'].Count | Should -Be 1

        # 2. Explicit overrides: CustomerManagedHSM on automated lab & CustomerManaged on standard lab
        $cfgAutoHsm = & $script:ConverterScriptPath -Path $intakePath -TenantId $script:TenantId `
            -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
            -Location 'eastus2' -Identifier 'avdahsm' -VirtualMachineNamePrefix 'avdahsm1' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
            -LabRunId 'lab-20261227-ahsm' -NowUtc $script:FixedNow -PathOverride 'automated' `
            -IdentitySolution 'EntraKerberos-Hybrid' -IsLab:$true -KeyManagementDisks 'CustomerManagedHSM' `
            -RepoRoot $script:RepoRoot
        $cfgAutoHsm['keyManagementDisks'] | Should -Be 'CustomerManagedHSM'
        $cfgAutoHsm['hsmRetentionDays'] | Should -Be 90

        $cfgStdCm = & $script:ConverterScriptPath -Path $intakePath -TenantId $script:TenantId `
            -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
            -Location 'eastus2' -Identifier 'avdscm' -VirtualMachineNamePrefix 'avdscm1' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
            -LabRunId 'lab-20261227-scm' -NowUtc $script:FixedNow -PathOverride 'standard' `
            -IdentitySolution 'EntraKerberos-Hybrid' -IsLab:$true -KeyManagementDisks 'CustomerManaged' `
            -RepoRoot $script:RepoRoot
        $cfgStdCm['keyManagementDisks'] | Should -Be 'CustomerManaged'

        # 3. Automated non-lab defaults to CustomerManagedHSM
        $cfgAutoProd = & $script:ConverterScriptPath -Path $intakePath -TenantId $script:TenantId `
            -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
            -Location 'eastus2' -Identifier 'avdapd' -VirtualMachineNamePrefix 'avdapd1' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
            -LabRunId 'prod-20261227-apd' -NowUtc $script:FixedNow -PathOverride 'automated' `
            -IdentitySolution 'EntraKerberos-Hybrid' -IsLab:$false -NonLabOptIn -RepoRoot $script:RepoRoot
        $cfgAutoProd['keyManagementDisks'] | Should -Be 'CustomerManagedHSM'

        # 4. Reject PlatformManaged on automated, CustomerManaged on poc, and invalid sessionHostVmApplications
        {
            & $script:ConverterScriptPath -Path $intakePath -TenantId $script:TenantId `
                -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
                -Location 'eastus2' -Identifier 'avdpm' -VirtualMachineNamePrefix 'avdpm1' `
                -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
                -LabRunId 'lab-20261227-pm' -NowUtc $script:FixedNow -PathOverride 'automated' `
                -IdentitySolution 'EntraKerberos-Hybrid' -IsLab:$true -KeyManagementDisks 'PlatformManaged' `
                -RepoRoot $script:RepoRoot
        } | Should -Throw '*PlatformManaged*automated*'

        $pocIntakePath = Write-IntakeJsonFile -Directory $dir -FileName 'poc-intake.json' -Intake (New-ValidIntakeV2 -IdentityConstraints 'entra-only' -InfraPosture 'near-zero' -SampleBand '10-25')
        {
            & $script:ConverterScriptPath -Path $pocIntakePath -TenantId $script:TenantId `
                -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
                -Location 'eastus2' -Identifier 'avdpcm' -VirtualMachineNamePrefix 'avdpcm1' `
                -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 `
                -LabRunId 'lab-20261227-pcm' -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' `
                -KeyManagementDisks 'CustomerManaged' -RepoRoot $script:RepoRoot
        } | Should -Throw '*CustomerManaged*poc*'
    }
}

Describe 'Wave 2A: ConvertFrom-AvdIntakeToDeployConfig -ContractRoot Dual-Layout & Catalog Lock Parity' {
    BeforeAll {
        $script:ConvCrTemp = New-TestHardenedDir -Prefix 'avdops-convcr-'

        function script:New-LockJson {
            param(
                [Parameter(Mandatory)][string]$TargetPath,
                [Parameter(Mandatory)][string]$LockPath,
                [Parameter(Mandatory)][string]$CatalogPathLabel
            )
            $rawBytes = [System.IO.File]::ReadAllBytes($TargetPath)
            $shaHex = ([System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($rawBytes))).ToLowerInvariant()
            $lockObj = [ordered]@{
                schema      = 'avd-pricing-catalog-lock/v1'
                catalogPath = $CatalogPathLabel
                pricedAtUtc = '2026-12-29T16:30:00Z'
                rawLfSha256 = "sha256:$shaHex"
                bytes       = $rawBytes.LongLength
            }
            $lockJson = (($lockObj | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n"
            [System.IO.File]::WriteAllText($LockPath, $lockJson, [System.Text.UTF8Encoding]::new($false))
        }

        function script:New-ConverterContractRoot {
            param(
                [Parameter(Mandatory)][string]$RootDir,
                [Parameter(Mandatory)][ValidateSet('repo', 'flat')][string]$Layout
            )
            $deployDest = if ($Layout -eq 'repo') { Join-Path $RootDir 'site/deploy' } else { $RootDir }
            [void][System.IO.Directory]::CreateDirectory($deployDest)
            foreach ($fn in @(
                'deploy-contract.json',
                'deploy-config.schema.json',
                'deploy-checkpoint.schema.json',
                'federalavd-handoff.schema.json',
                'byo-deployer-handoff.schema.json',
                'federalavd-schema-snapshot.json',
                'retail-prices.snapshot.json',
                'caf-binding.schema.json'
            )) {
                $rawLf = ([System.IO.File]::ReadAllText((Join-Path $script:SourceDeployDir $fn), [System.Text.UTF8Encoding]::new($false))) -replace "`r`n", "`n" -replace "`r", "`n"
                [System.IO.File]::WriteAllText((Join-Path $deployDest $fn), $rawLf, [System.Text.UTF8Encoding]::new($false))
            }
            New-LockJson -TargetPath (Join-Path $deployDest 'deploy-contract.json') -LockPath (Join-Path $deployDest 'deploy-contract.lock.json') -CatalogPathLabel 'site/deploy/deploy-contract.json'
            New-LockJson -TargetPath (Join-Path $deployDest 'retail-prices.snapshot.json') -LockPath (Join-Path $deployDest 'retail-prices.lock.json') -CatalogPathLabel 'site/deploy/retail-prices.snapshot.json'

            if ($Layout -eq 'repo') {
                $pricingDest = Join-Path $RootDir 'data/pricing'
                [void][System.IO.Directory]::CreateDirectory($pricingDest)
                $catLf = ([System.IO.File]::ReadAllText($script:SourceCatalogPath, [System.Text.UTF8Encoding]::new($false))) -replace "`r`n", "`n" -replace "`r", "`n"
                [System.IO.File]::WriteAllText((Join-Path $pricingDest 'retail-catalog.snapshot.json'), $catLf, [System.Text.UTF8Encoding]::new($false))
                New-LockJson -TargetPath (Join-Path $pricingDest 'retail-catalog.snapshot.json') -LockPath (Join-Path $pricingDest 'retail-catalog.lock.json') -CatalogPathLabel 'data/pricing/retail-catalog.snapshot.json'
            }
        }
    }

    AfterAll {
        if ($script:ConvCrTemp -and (Test-Path -LiteralPath $script:ConvCrTemp)) {
            Remove-Item -LiteralPath $script:ConvCrTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'compiles C19 + C37 bindings cleanly against both repo-shaped and flat -ContractRoot layouts and enforces fail-closed caf-binding and retail-catalog locks' {
        $dir = Join-Path $script:ConvCrTemp 'cases'
        [void](New-HardenedDirectory -Path $dir)

        $repoCr = Join-Path $dir 'cr-repo'
        $flatCr = Join-Path $dir 'cr-flat'
        New-ConverterContractRoot -RootDir $repoCr -Layout 'repo'
        New-ConverterContractRoot -RootDir $flatCr -Layout 'flat'

        $intakePath = Write-IntakeJsonFile -Directory $dir -FileName 'intake.json' -Intake (New-ValidIntakeV2 -IdentityConstraints 'entra-only')
        $orgBinding = [ordered]@{
            schema                = 'avd-caf-binding/v1'
            layer                 = 'org'
            profileName           = 'contoso-org'
            tenantId              = $script:TenantId
            approvedSubscriptions = @($script:SubId)
        }
        $orgPath = Join-Path $dir 'org-caf.json'
        [System.IO.File]::WriteAllText($orgPath, ((($orgBinding | ConvertTo-Json -Depth 6) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

        # 1. Repo-shaped -ContractRoot positive
        $cfgRepo = & $script:ConverterScriptPath -Path $intakePath -OrgCafBindingPath $orgPath -AllowInRepo `
            -TargetSubscriptionId $script:SubId -Location 'eastus2' -Identifier 'avdcr1' -VirtualMachineNamePrefix 'avdcr1' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 -LabRunId 'lab-20261227-cr1' `
            -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' -ContractRoot $repoCr
        $cfgRepo['schema'] | Should -Be 'deploy-config/v2'

        # 2. Flat vendored -ContractRoot positive (without retail-catalog.* present)
        $cfgFlat = & $script:ConverterScriptPath -Path $intakePath -OrgCafBindingPath $orgPath -AllowInRepo `
            -TargetSubscriptionId $script:SubId -Location 'eastus2' -Identifier 'avdcr2' -VirtualMachineNamePrefix 'avdcr2' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 -LabRunId 'lab-20261227-cr2' `
            -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' -ContractRoot $flatCr
        $cfgFlat['schema'] | Should -Be 'deploy-config/v2'

        # 3. Flat -ContractRoot missing caf-binding.schema.json fails closed
        $flatNoCaf = Join-Path $dir 'cr-flat-nocaf'
        New-ConverterContractRoot -RootDir $flatNoCaf -Layout 'flat'
        Remove-Item -LiteralPath (Join-Path $flatNoCaf 'caf-binding.schema.json') -Force
        {
            & $script:ConverterScriptPath -Path $intakePath -AllowInRepo `
                -TenantId $script:TenantId -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
                -Location 'eastus2' -Identifier 'avdcr3' -VirtualMachineNamePrefix 'avdcr3' `
                -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 -LabRunId 'lab-20261227-cr3' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' -ContractRoot $flatNoCaf
        } | Should -Throw '*caf-binding.schema.json*'

        # 4. Repo-shaped -ContractRoot missing retail-catalog.* fails closed when -PricesPath is omitted
        $repoNoCat = Join-Path $dir 'cr-repo-nocat'
        New-ConverterContractRoot -RootDir $repoNoCat -Layout 'repo'
        Remove-Item -LiteralPath (Join-Path $repoNoCat 'data/pricing/retail-catalog.lock.json') -Force
        Remove-Item -LiteralPath (Join-Path $repoNoCat 'data/pricing/retail-catalog.snapshot.json') -Force
        {
            & $script:ConverterScriptPath -Path $intakePath -AllowInRepo `
                -TenantId $script:TenantId -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
                -Location 'eastus2' -Identifier 'avdcr4' -VirtualMachineNamePrefix 'avdcr4' `
                -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 -LabRunId 'lab-20261227-cr4' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' -ContractRoot $repoNoCat
        } | Should -Throw '*E_CATALOG_INTEGRITY*'

        # 5. Flat -ContractRoot with tampered retail-catalog.lock.json fails closed
        $flatBadCat = Join-Path $dir 'cr-flat-badcat'
        New-ConverterContractRoot -RootDir $flatBadCat -Layout 'flat'
        $catSnapSrc = ([System.IO.File]::ReadAllText($script:SourceCatalogPath, [System.Text.UTF8Encoding]::new($false))) -replace "`r`n", "`n" -replace "`r", "`n"
        [System.IO.File]::WriteAllText((Join-Path $flatBadCat 'retail-catalog.snapshot.json'), $catSnapSrc, [System.Text.UTF8Encoding]::new($false))
        $badCatLock = [ordered]@{
            schema      = 'avd-pricing-catalog-lock/v1'
            catalogPath = 'retail-catalog.snapshot.json'
            pricedAtUtc = '2026-12-29T16:30:00Z'
            rawLfSha256 = 'sha256:' + ('0' * 64)
            bytes       = 10
        }
        [System.IO.File]::WriteAllText((Join-Path $flatBadCat 'retail-catalog.lock.json'), ((($badCatLock | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
        {
            & $script:ConverterScriptPath -Path $intakePath -AllowInRepo `
                -TenantId $script:TenantId -TargetSubscriptionId $script:SubId -ApprovedSubscriptions @($script:SubId) `
                -Location 'eastus2' -Identifier 'avdcr5' -VirtualMachineNamePrefix 'avdcr5' `
                -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $script:PinnedSha40 -LabRunId 'lab-20261227-cr5' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-CloudOnly' -ContractRoot $flatBadCat
        } | Should -Throw '*E_CATALOG_INTEGRITY*'
    }
}
