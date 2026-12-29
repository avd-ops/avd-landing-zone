# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:InterrogateScript = Join-Path $script:RepoRoot 'scripts/interrogation/interrogate.py'
    $script:PyCompilerScript = Join-Path $script:RepoRoot 'scripts/interrogation/compile_deploy_config.py'
    $script:HasPythonInterrogation = (Test-Path -LiteralPath $script:InterrogateScript -PathType Leaf) -and (Test-Path -LiteralPath $script:PyCompilerScript -PathType Leaf)
    $script:PsCompilerScript = Join-Path $script:RepoRoot 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1'
    $script:DeployScript = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-FederalAvdDeploy.ps1'

    $script:TenantId = '11111111-1111-1111-1111-111111111111'
    $script:SubIdA = '22222222-2222-2222-2222-222222222222'
    $script:SubIdB = '33333333-3333-3333-3333-333333333333'
    $script:SubIdRo = '44444444-4444-4444-4444-444444444444'
    $script:FixedNowStr = '2026-12-27T04:00:00Z'
    $script:FixedNow = [DateTimeOffset]::Parse($script:FixedNowStr)
    $script:DeadlineStr = '2027-01-03T04:00:00Z'

    Import-Module -Name $script:ModulePath -Force
    $script:PinnedSha40 = [string](Get-DeployContract -RepoRoot $script:RepoRoot).Contract['pinnedSha40']
    $script:ConfigSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).ConfigSchema

    $rootName = 'avdops-cap-' + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
    $script:CapTempRoot = New-HardenedDirectory -Path ([System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) $rootName)))

    function script:Invoke-PythonTool {
        param([string[]]$ToolArgs)
        if (Get-Command 'py' -ErrorAction SilentlyContinue) {
            & py -3 @ToolArgs
        }
        else {
            & python3 @ToolArgs
        }
        if ($LASTEXITCODE -ne 0) {
            throw "Python command failed with exit code ${LASTEXITCODE}: $($ToolArgs -join ' ')"
        }
    }

    function script:New-StandaloneCapstoneIntakeV2 {
        param(
            [string]$IdentityConstraints = 'entra-only',
            [string]$InfraPosture = 'near-zero',
            [string]$ComplianceProfile = 'standard',
            [string]$IsolationClass = 'standard',
            [string]$ProfileStorageType = 'azure-files',
            [string]$SampleBand = '10-25',
            [string]$ExistingHub = 'none',
            [string]$PreferredRegion = 'centralus',
            [string]$BcdrModel = 'cloud-cache'
        )
        return [ordered]@{
            schema              = 'avd-intake/v2'
            estate              = 'est-0a1b2c3d'
            answeredOn          = '2026-12-27'
            cloud               = 'commercial'
            complianceProfile   = $ComplianceProfile
            isolationClass      = $IsolationClass
            residency           = [ordered]@{
                required = $false
                regions  = @()
            }
            preferredRegions    = @($PreferredRegion)
            existingHub         = $ExistingHub
            identityConstraints = $IdentityConstraints
            workingHours        = [ordered]@{
                start    = '08:00'
                end      = '18:00'
                days     = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri')
                timeZone = 'America/Chicago'
            }
            infraPosture        = $InfraPosture
            profileSolution     = 'fslogix'
            profileStorageType  = $ProfileStorageType
            bcdrModel           = $BcdrModel
            sampleBand          = $SampleBand
            waivers             = @()
            interrogation       = [ordered]@{
                ruleSetSha256     = 'sha256:' + ('1' * 64)
                designFingerprint = 'sha256:' + ('2' * 64)
                status            = 'aligned'
                costGuardOutcome  = 'positive'
            }
        }
    }
}

AfterAll {
    if (Test-Path -LiteralPath $script:CapTempRoot) {
        Remove-Item -LiteralPath $script:CapTempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'End-to-End T6 -> T2 -> T1 $0 Offline Capstone Pipeline' {
    It 'executes T6 interrogate -> C19 v2 -> Python & PowerShell T2 parity -> T1 -EstimateOnly for PoC near-zero' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:CapTempRoot 'poc')
        $ansPath = Join-Path $dir 'answers.json'
        $bundlePath = Join-Path $dir 'bundle.json'
        $intakePath = Join-Path $dir 'intake-v2.json'
        $pyCfgPath = Join-Path $dir 'deploy-config-py.json'
        $psCfgPath = Join-Path $dir 'deploy-config-ps.json'
        $psCfgRepeatPath = Join-Path $dir 'deploy-config-ps-repeat.json'
        $estOutDir = New-HardenedDirectory -Path (Join-Path $dir 'est-out')

        if ($script:HasPythonInterrogation) {
            $answers = [ordered]@{
                cloud = 'commercial'
                isolationClass = 'standard'
                hostPlacement = 'azure'
                connectivity = 'connected'
                identityLane = 'entra-only'
                legacyAuthRequired = 'entra-kerberos-only'
                licenseSku = 'm365-e3'
                licenseTier = 'floor'
                infraPosture = 'near-zero'
                availabilityClass = 'best-effort'
                regulatedData = $false
                endpointPosture = 'managed'
                appMultiSessionCompat = 'compatible'
                poolType = 'pooled'
                hostAgent = 'none'
                gpuVendor = 'none'
                profileAuth = 'aadkerb'
                bcdrModel = 'cloud-cache'
                mediaTier = 'ssd'
                externalB2B = $false
            }
            [void](Write-AtomicHardenedFile -Path $ansPath -Content (($answers | ConvertTo-Json -Depth 5) + "`n") -BaseDirectory $dir)

            # T6
            Invoke-PythonTool -ToolArgs @(
                $script:InterrogateScript,
                '--answers', $ansPath,
                '--cohort-users', '25',
                '--now', '2026-12-27',
                '--estate', 'est-0a1b2c3d',
                '--answered-on', '2026-12-27',
                '--existing-hub', 'none',
                '--preferred-regions', 'centralus',
                '--out', $bundlePath,
                '--out-intake', $intakePath
            )

            $intake = Read-DeployJsonSafe -Path $intakePath
            $intake['schema'] | Should -Be 'avd-intake/v2'
            $intake['interrogation']['status'] | Should -Be 'aligned'
            $intake['interrogation']['costGuardOutcome'] | Should -Be 'positive'
            $intake['sampleBand'] | Should -Be '10-25'

            # T2 (Python)
            Invoke-PythonTool -ToolArgs @(
                $script:PyCompilerScript,
                '--c19', $intakePath,
                '--tenant-id', $script:TenantId,
                '--subscription-id', $script:SubIdA,
                '--approved-subscriptions', $script:SubIdA,
                '--lab-run-id', 'lab-20261227-pscap',
                '--identifier', 'avdcap',
                '--vm-prefix', 'avdcap',
                '--location', 'centralus',
                '--deadline-utc', $script:DeadlineStr,
                '--now-utc', $script:FixedNowStr,
                '--identity-solution', 'EntraKerberos-CloudOnly',
                '--strict-interrogation',
                '--resolve-estimate-ceilings',
                '--out', $pyCfgPath
            )
            $pyCfg = Read-DeployJsonSafe -Path $pyCfgPath
            (Test-DeployJsonSchema -Data $pyCfg -Schema $script:ConfigSchema -ThrowOnError).Valid | Should -BeTrue

            # T2 (PowerShell)
            $psCfg = & $script:PsCompilerScript -Path $intakePath `
                -TenantId $script:TenantId -TargetSubscriptionId $script:SubIdA `
                -ApprovedSubscriptions @($script:SubIdA) -Location 'centralus' `
                -Identifier 'avdcap' -VirtualMachineNamePrefix 'avdcap' `
                -TeardownDeadlineUtc $script:DeadlineStr -FederalAvdRef $script:PinnedSha40 `
                -LabRunId 'lab-20261227-pscap' -NowUtc $script:FixedNow `
                -IdentitySolution 'EntraKerberos-CloudOnly' -OutputPath $psCfgPath -RepoRoot $script:RepoRoot
            (Test-DeployJsonSchema -Data $psCfg -Schema $script:ConfigSchema -ThrowOnError).Valid | Should -BeTrue

            # RFC 8785 JCS SHA-256 identity
            (Get-AvdJcsSha256 -InputObject $pyCfg) | Should -BeExactly (Get-AvdJcsSha256 -InputObject $psCfg)
            $estimateInputCfg = $pyCfgPath
        }
        else {
            $intakeDoc = New-StandaloneCapstoneIntakeV2 -IdentityConstraints 'entra-only' -InfraPosture 'near-zero' -ComplianceProfile 'standard' -IsolationClass 'standard' -ProfileStorageType 'azure-files' -SampleBand '10-25' -ExistingHub 'none' -PreferredRegion 'centralus' -BcdrModel 'cloud-cache'
            [void](Write-AtomicHardenedFile -Path $intakePath -Content (($intakeDoc | ConvertTo-Json -Depth 10) + "`n") -BaseDirectory $dir)

            # T2 (PowerShell standalone: omit -RepoRoot and -ContractRoot to exercise vendored contracts/deploy/ auto-resolution)
            $psCfg = & $script:PsCompilerScript -Path $intakePath `
                -TenantId $script:TenantId -TargetSubscriptionId $script:SubIdA `
                -ApprovedSubscriptions @($script:SubIdA) -Location 'centralus' `
                -Identifier 'avdcap' -VirtualMachineNamePrefix 'avdcap' `
                -TeardownDeadlineUtc $script:DeadlineStr -FederalAvdRef $script:PinnedSha40 `
                -LabRunId 'lab-20261227-pscap' -NowUtc $script:FixedNow `
                -IdentitySolution 'EntraKerberos-CloudOnly' -OutputPath $psCfgPath
            (Test-DeployJsonSchema -Data $psCfg -Schema $script:ConfigSchema -ThrowOnError).Valid | Should -BeTrue

            $psCfgRepeat = & $script:PsCompilerScript -Path $intakePath `
                -TenantId $script:TenantId -TargetSubscriptionId $script:SubIdA `
                -ApprovedSubscriptions @($script:SubIdA) -Location 'centralus' `
                -Identifier 'avdcap' -VirtualMachineNamePrefix 'avdcap' `
                -TeardownDeadlineUtc $script:DeadlineStr -FederalAvdRef $script:PinnedSha40 `
                -LabRunId 'lab-20261227-pscap' -NowUtc $script:FixedNow `
                -IdentitySolution 'EntraKerberos-CloudOnly' -OutputPath $psCfgRepeatPath
            (Get-AvdJcsSha256 -InputObject $psCfg) | Should -BeExactly (Get-AvdJcsSha256 -InputObject $psCfgRepeat)
            $estimateInputCfg = $psCfgPath
        }

        # T1 (-EstimateOnly using standalone vendored contracts/deploy/ auto-resolution)
        $null = & pwsh -NoProfile -NonInteractive -File $script:DeployScript -ConfigFile $estimateInputCfg -EstimateOnly -NowUtc $script:FixedNow -OutputPath $estOutDir 2>&1
        $LASTEXITCODE | Should -Be 0

        $estFile = Join-Path $estOutDir 'written-cost-estimate.json'
        Test-Path -LiteralPath $estFile | Should -BeTrue
        $writtenEst = Read-DeployJsonSafe -Path $estFile
        $writtenEst['schema'] | Should -Be 'written-cost-estimate/v2'
        [decimal]$writtenEst['totalCeilingUsd'] | Should -BeGreaterThan 0
        [string]$writtenEst['estimateDigest'] | Should -Match '^[0-9a-f]{64}$'
    }

    It 'executes T6 -> C19 v2 + C37 -> Python & PowerShell T2 parity -> T1 -EstimateOnly for enterprise standard' {
        $dir = New-HardenedDirectory -Path (Join-Path $script:CapTempRoot 'ent')
        $ansPath = Join-Path $dir 'answers-ent.json'
        $intakePath = Join-Path $dir 'intake-ent-v2.json'
        $orgPath = Join-Path $dir 'org-c37.json'
        $stampPath = Join-Path $dir 'stamp-c37.json'
        $pyCfgPath = Join-Path $dir 'deploy-config-ent-py.json'
        $psCfgPath = Join-Path $dir 'deploy-config-ent-ps.json'
        $psCfgRepeatPath = Join-Path $dir 'deploy-config-ent-ps-repeat.json'
        $estOutDir = New-HardenedDirectory -Path (Join-Path $dir 'est-ent-out')

        $orgDoc = [ordered]@{
            schema = 'avd-caf-binding/v1'
            layer = 'org'
            profileName = 'contoso-org'
            tenantId = $script:TenantId
            approvedSubscriptions = @($script:SubIdA, $script:SubIdB)
            monitoringSubscription = [ordered]@{
                subscriptionId = $script:SubIdRo
                readOnlyPlatformSubscription = $true
            }
            naming = [ordered]@{
                components = @('resourceType', 'workload', 'purpose', 'environment', 'location')
                delimiter = '-'
                workload = 'avd'
                environment = 'prod'
            }
            tagging = [ordered]@{
                requiredTagKeys = @('environment', 'workload', 'owner', 'costCenter')
                standardTags = [ordered]@{
                    environment = 'prod'
                    workload = 'avd'
                    owner = 'platform-team'
                    costCenter = 'cc-1000'
                }
            }
            resourceGroups = [ordered]@{ strategy = 'layered' }
        }
        $stampDoc = [ordered]@{
            schema = 'avd-caf-binding/v1'
            layer = 'stamp'
            profileName = 'contoso-eus2-stamp'
            targetSubscriptionId = $script:SubIdA
            identifier = 'avd01'
            virtualMachineNamePrefix = 'avdvm'
            resourceGroups = [ordered]@{
                strategy = 'layered'
                overrides = [ordered]@{
                    vnetResourceGroupName = 'rg-contoso-net-eus2'
                }
            }
            platformReferences = [ordered]@{
                existingVnetResourceId = "/subscriptions/$($script:SubIdA)/resourceGroups/rg-contoso-net-eus2/providers/Microsoft.Network/virtualNetworks/vnet-contoso-eus2"
                existingSubnetResourceId = "/subscriptions/$($script:SubIdA)/resourceGroups/rg-contoso-net-eus2/providers/Microsoft.Network/virtualNetworks/vnet-contoso-eus2/subnets/snet-hosts"
            }
        }
        [void](Write-AtomicHardenedFile -Path $orgPath -Content (($orgDoc | ConvertTo-Json -Depth 10) + "`n") -BaseDirectory $dir)
        [void](Write-AtomicHardenedFile -Path $stampPath -Content (($stampDoc | ConvertTo-Json -Depth 10) + "`n") -BaseDirectory $dir)

        if ($script:HasPythonInterrogation) {
            $answers = [ordered]@{
                cloud = 'commercial'
                isolationClass = 'regulated-itar-cui'
                hostPlacement = 'azure'
                connectivity = 'connected'
                identityLane = 'hybrid-ad'
                legacyAuthRequired = 'none'
                licenseSku = 'm365-e5'
                licenseTier = 'e5'
                infraPosture = 'enterprise'
                availabilityClass = 'standard-business'
                regulatedData = $true
                endpointPosture = 'managed'
                appMultiSessionCompat = 'compatible'
                poolType = 'pooled'
                hostAgent = 'none'
                gpuVendor = 'none'
                profileAuth = 'ad-ds-smb'
                bcdrModel = 'anf-crr'
                mediaTier = 'ssd'
                externalB2B = $false
            }
            [void](Write-AtomicHardenedFile -Path $ansPath -Content (($answers | ConvertTo-Json -Depth 5) + "`n") -BaseDirectory $dir)

            Invoke-PythonTool -ToolArgs @(
                $script:InterrogateScript,
                '--answers', $ansPath,
                '--cohort-users', '60',
                '--now', '2026-12-27',
                '--estate', 'est-0a1b2c3d',
                '--answered-on', '2026-12-27',
                '--existing-hub', 'azure-hub',
                '--preferred-regions', 'eastus2',
                '--out-intake', $intakePath
            )

            Invoke-PythonTool -ToolArgs @(
                $script:PyCompilerScript,
                '--c19', $intakePath,
                '--org-caf-binding', $orgPath,
                '--caf-binding', $stampPath,
                '--lab-run-id', 'prod-20261227-capent',
                '--location', 'eastus2',
                '--deadline-utc', $script:DeadlineStr,
                '--now-utc', $script:FixedNowStr,
                '--identity-solution', 'EntraKerberos-Hybrid',
                '--production',
                '--audit-retention-days', '365',
                '--estimated-monthly-ingestion-gb', '10',
                '--strict-interrogation',
                '--resolve-estimate-ceilings',
                '--out', $pyCfgPath
            )
            $pyCfg = Read-DeployJsonSafe -Path $pyCfgPath

            $psCfg = & $script:PsCompilerScript -Path $intakePath `
                -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
                -Location 'eastus2' -TeardownDeadlineUtc $script:DeadlineStr `
                -FederalAvdRef $script:PinnedSha40 -LabRunId 'prod-20261227-capent' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -AuditRetentionDays 365 `
                -EstimatedMonthlyIngestionGb 10 -OutputPath $psCfgPath -RepoRoot $script:RepoRoot

            (Get-AvdJcsSha256 -InputObject $pyCfg) | Should -BeExactly (Get-AvdJcsSha256 -InputObject $psCfg)
            $estimateInputCfg = $pyCfgPath
        }
        else {
            $intakeDoc = New-StandaloneCapstoneIntakeV2 -IdentityConstraints 'hybrid-ad' -InfraPosture 'enterprise' -ComplianceProfile 'itar-cui' -IsolationClass 'regulated-itar-cui' -ProfileStorageType 'anf' -SampleBand '26-100' -ExistingHub 'azure-hub' -PreferredRegion 'eastus2' -BcdrModel 'anf-crr'
            [void](Write-AtomicHardenedFile -Path $intakePath -Content (($intakeDoc | ConvertTo-Json -Depth 10) + "`n") -BaseDirectory $dir)

            $psCfg = & $script:PsCompilerScript -Path $intakePath `
                -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
                -Location 'eastus2' -TeardownDeadlineUtc $script:DeadlineStr `
                -FederalAvdRef $script:PinnedSha40 -LabRunId 'prod-20261227-capent' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -AuditRetentionDays 365 `
                -EstimatedMonthlyIngestionGb 10 -OutputPath $psCfgPath
            (Test-DeployJsonSchema -Data $psCfg -Schema $script:ConfigSchema -ThrowOnError).Valid | Should -BeTrue

            $psCfgRepeat = & $script:PsCompilerScript -Path $intakePath `
                -OrgCafBindingPath $orgPath -CafBindingPath $stampPath `
                -Location 'eastus2' -TeardownDeadlineUtc $script:DeadlineStr `
                -FederalAvdRef $script:PinnedSha40 -LabRunId 'prod-20261227-capent' `
                -NowUtc $script:FixedNow -IdentitySolution 'EntraKerberos-Hybrid' `
                -IsLab:$false -NonLabOptIn -AuditRetentionDays 365 `
                -EstimatedMonthlyIngestionGb 10 -OutputPath $psCfgRepeatPath
            (Get-AvdJcsSha256 -InputObject $psCfg) | Should -BeExactly (Get-AvdJcsSha256 -InputObject $psCfgRepeat)
            $estimateInputCfg = $psCfgPath
        }

        $null = & pwsh -NoProfile -NonInteractive -File $script:DeployScript -ConfigFile $estimateInputCfg -EstimateOnly -NowUtc $script:FixedNow -OutputPath $estOutDir 2>&1
        $LASTEXITCODE | Should -Be 0
        $writtenEst = Read-DeployJsonSafe -Path (Join-Path $estOutDir 'written-cost-estimate.json')
        $writtenEst['schema'] | Should -Be 'written-cost-estimate/v2'
        [decimal]$writtenEst['totalCeilingUsd'] | Should -BeGreaterThan 0
        [decimal]$writtenEst['hsmOverrunUsd'] | Should -BeGreaterThan 0
        [string]$writtenEst['estimateDigest'] | Should -Match '^[0-9a-f]{64}$'
    }
}
