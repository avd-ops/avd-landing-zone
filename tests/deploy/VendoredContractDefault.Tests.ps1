# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:FederalModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:MissionLzScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-MissionLzDeploy.ps1'
    $script:FederalDeployScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-FederalAvdDeploy.ps1'
    $script:ConverterScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1'

    $script:ValidFederalCfgFixture = Join-Path $PSScriptRoot 'fixtures/deploy-config.valid.json'
    $script:ValidMlzCfgFixture = Join-Path $PSScriptRoot 'fixtures/missionlz-config.valid.json'
    $script:FixedNowStr = '2026-12-28T22:00:00Z'
    $script:FixedNow = [DateTimeOffset]::Parse($script:FixedNowStr, [System.Globalization.CultureInfo]::InvariantCulture)
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:SubId = '11111111-1111-1111-1111-111111111111'

    Import-Module -Name $script:FederalModulePath -Force

    $rand = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
    $script:TempRoot = New-HardenedDirectory -Path ([System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-vendored-$rand")))

    function script:New-IsolatedVendoredRepoCopy {
        param([Parameter(Mandatory)][string]$Name)
        $dest = Join-Path $script:TempRoot $Name
        $scriptsDest = Join-Path $dest 'scripts/deploy'
        $contractsDest = Join-Path $dest 'contracts/deploy'
        [void][System.IO.Directory]::CreateDirectory($scriptsDest)
        [void][System.IO.Directory]::CreateDirectory($contractsDest)

        foreach ($f in (Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'scripts/deploy') -File)) {
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $scriptsDest $f.Name) -Force
        }
        foreach ($f in (Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'contracts/deploy') -File)) {
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $contractsDest $f.Name) -Force
        }
        return $dest
    }

    function script:New-ValidIntakeJson {
        param([Parameter(Mandatory)][string]$Path)
        $doc = [ordered]@{
            schema              = 'avd-intake/v2'
            estate              = 'est-0a1b2c3d'
            answeredOn          = '2026-12-27'
            cloud               = 'commercial'
            complianceProfile   = 'standard'
            isolationClass      = 'standard'
            residency           = [ordered]@{ required = $false; regions = @() }
            preferredRegions    = @('eastus2')
            existingHub         = 'none'
            identityConstraints = 'entra-only'
            workingHours        = [ordered]@{
                start    = '08:00'
                end      = '18:00'
                days     = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri')
                timeZone = 'America/Chicago'
            }
            infraPosture        = 'near-zero'
            profileSolution     = 'fslogix'
            profileStorageType  = 'azure-files'
            sampleBand          = '10-25'
            waivers             = @()
            interrogation       = [ordered]@{
                ruleSetSha256     = 'sha256:' + ('1' * 64)
                designFingerprint = 'sha256:' + ('2' * 64)
                status            = 'aligned'
                costGuardOutcome  = 'positive'
            }
        }
        $json = (($doc | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"
        [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
    }

    function script:Set-TamperedLockSha {
        param([Parameter(Mandatory)][string]$LockPath)
        $obj = Read-DeployJsonSafe -Path $LockPath
        $obj['rawLfSha256'] = 'sha256:' + ('0' * 64)
        $json = (($obj | ConvertTo-Json -Depth 5) -replace "`r`n", "`n") + "`n"
        [System.IO.File]::WriteAllText($LockPath, $json, [System.Text.UTF8Encoding]::new($false))
    }
}

AfterAll {
    if ($script:TempRoot -and (Test-Path -LiteralPath $script:TempRoot)) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Standalone Vendored contracts/deploy/ Auto-Resolution' {
    It 'resolves contracts/deploy/ automatically in avd-landing-zone when -ContractRoot and -RepoRoot are omitted' {
        $workDir = New-HardenedDirectory -Path (Join-Path $script:TempRoot 'real-repo-omit')

        # 1. Invoke-MissionLzDeploy.ps1 -EstimateOnly without -ContractRoot or -RepoRoot
        $mlzCfg = Read-DeployJsonSafe -Path $script:ValidMlzCfgFixture
        $mlzCfg['teardownDeadlineUtc'] = '2026-12-29T22:00:00Z'
        $mlzCfg['horizonHours'] = 24
        $mlzCfgPath = Join-Path $workDir 'mlz-cfg.json'
        [System.IO.File]::WriteAllText($mlzCfgPath, ((($mlzCfg | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

        $mlzOut = & pwsh -NoProfile -NonInteractive -Command "& '$($script:MissionLzScriptPath)' -ConfigFile '$mlzCfgPath' -EstimateOnly -NowUtc '$($script:FixedNowStr)' 3>`$null"
        $LASTEXITCODE | Should -Be 0 -Because ($mlzOut -join "`n")
        $mlzEst = (($mlzOut | ForEach-Object { [string]$_ }) -join "`n") | ConvertFrom-Json
        $mlzEst.canApproveGoBatch | Should -BeTrue
        [decimal]$mlzEst.totalCeilingUsd | Should -BeGreaterThan 0

        # 2. ConvertFrom-AvdIntakeToDeployConfig.ps1 without -ContractRoot or -RepoRoot
        $intakePath = Join-Path $workDir 'intake.json'
        New-ValidIntakeJson -Path $intakePath
        $compiledCfgPath = Join-Path $workDir 'compiled-deploy-config.json'
        $pinnedSha = [string](Get-DeployContract).Contract['pinnedSha40']

        $convOut = & pwsh -NoProfile -NonInteractive -File $script:ConverterScriptPath `
            -Path $intakePath -TenantId $script:TenantId -TargetSubscriptionId $script:SubId `
            -ApprovedSubscriptions @($script:SubId) -Location 'eastus2' `
            -Identifier 'avdvend' -VirtualMachineNamePrefix 'avdvend' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $pinnedSha `
            -LabRunId 'lab-20261228-vend' -NowUtc $script:FixedNowStr `
            -IdentitySolution 'EntraKerberos-CloudOnly' -OutputPath $compiledCfgPath 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($convOut -join "`n")
        Test-Path -LiteralPath $compiledCfgPath -PathType Leaf | Should -BeTrue

        # 3. Invoke-FederalAvdDeploy.ps1 -EstimateOnly without -ContractRoot or -RepoRoot
        $fedOutDir = New-HardenedDirectory -Path (Join-Path $workDir 'fed-est-out')
        $fedOut = & pwsh -NoProfile -NonInteractive -File $script:FederalDeployScriptPath `
            -ConfigFile $compiledCfgPath -EstimateOnly -NowUtc $script:FixedNowStr -OutputPath $fedOutDir 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($fedOut -join "`n")
        $writtenEstPath = Join-Path $fedOutDir 'written-cost-estimate.json'
        Test-Path -LiteralPath $writtenEstPath -PathType Leaf | Should -BeTrue
        $writtenEst = Read-DeployJsonSafe -Path $writtenEstPath
        $writtenEst['schema'] | Should -Be 'written-cost-estimate/v2'
        [decimal]$writtenEst['totalCeilingUsd'] | Should -BeGreaterThan 0
    }

    It 'succeeds in an isolated temp repo copy with contracts/deploy/ and without site/deploy/ when -ContractRoot and -RepoRoot are omitted' {
        $iso = New-IsolatedVendoredRepoCopy -Name 'iso-positive'
        $workDir = New-HardenedDirectory -Path (Join-Path $script:TempRoot 'iso-pos-work')

        $mlzCfg = Read-DeployJsonSafe -Path $script:ValidMlzCfgFixture
        $mlzCfg['teardownDeadlineUtc'] = '2026-12-29T22:00:00Z'
        $mlzCfg['horizonHours'] = 24
        $mlzCfgPath = Join-Path $workDir 'mlz-cfg.json'
        [System.IO.File]::WriteAllText($mlzCfgPath, ((($mlzCfg | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

        $mlzScript = Join-Path $iso 'scripts/deploy/Invoke-MissionLzDeploy.ps1'
        $fedScript = Join-Path $iso 'scripts/deploy/Invoke-FederalAvdDeploy.ps1'
        $convScript = Join-Path $iso 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1'

        $mlzOut = & pwsh -NoProfile -NonInteractive -Command "& '$mlzScript' -ConfigFile '$mlzCfgPath' -EstimateOnly -NowUtc '$($script:FixedNowStr)' 3>`$null"
        $LASTEXITCODE | Should -Be 0 -Because ($mlzOut -join "`n")

        $intakePath = Join-Path $workDir 'intake.json'
        New-ValidIntakeJson -Path $intakePath
        $compiledCfgPath = Join-Path $workDir 'compiled-deploy-config.json'
        $pinnedSha = [string](Get-DeployContract -RepoRoot $iso).Contract['pinnedSha40']

        $convOut = & pwsh -NoProfile -NonInteractive -File $convScript `
            -Path $intakePath -TenantId $script:TenantId -TargetSubscriptionId $script:SubId `
            -ApprovedSubscriptions @($script:SubId) -Location 'eastus2' `
            -Identifier 'avdiso1' -VirtualMachineNamePrefix 'avdiso1' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $pinnedSha `
            -LabRunId 'lab-20261228-iso1' -NowUtc $script:FixedNowStr `
            -IdentitySolution 'EntraKerberos-CloudOnly' -OutputPath $compiledCfgPath 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($convOut -join "`n")

        $fedOut = & pwsh -NoProfile -NonInteractive -File $fedScript -ConfigFile $compiledCfgPath -EstimateOnly -NowUtc $script:FixedNowStr 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($fedOut -join "`n")
    }

    It 'fails closed in an isolated temp copy when any vendored lockfile is tampered with or probe-contract.json / caf-binding.schema.json is deleted' {
        $workDir = New-HardenedDirectory -Path (Join-Path $script:TempRoot 'iso-neg-work')
        $intakePath = Join-Path $workDir 'intake.json'
        New-ValidIntakeJson -Path $intakePath
        $fedCfg = Read-DeployJsonSafe -Path $script:ValidFederalCfgFixture
        $fedCfg['teardownDeadlineUtc'] = '2027-01-03T04:00:00Z'
        $fedCfg['horizonDays'] = 7
        $fedCfgPath = Join-Path $workDir 'fed-cfg.json'
        [System.IO.File]::WriteAllText($fedCfgPath, ((($fedCfg | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

        $mlzCfg = Read-DeployJsonSafe -Path $script:ValidMlzCfgFixture
        $mlzCfg['teardownDeadlineUtc'] = '2026-12-29T22:00:00Z'
        $mlzCfg['horizonHours'] = 24
        $mlzCfgPath = Join-Path $workDir 'mlz-cfg.json'
        [System.IO.File]::WriteAllText($mlzCfgPath, ((($mlzCfg | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

        $pinnedSha = [string](Get-DeployContract).Contract['pinnedSha40']

        # 1. Tamper deploy-contract.lock.json -> Invoke-FederalAvdDeploy.ps1 fails closed
        $iso1 = New-IsolatedVendoredRepoCopy -Name 'tamper-deploy-lock'
        Set-TamperedLockSha -LockPath (Join-Path $iso1 'contracts/deploy/deploy-contract.lock.json')
        $out1 = & pwsh -NoProfile -NonInteractive -File (Join-Path $iso1 'scripts/deploy/Invoke-FederalAvdDeploy.ps1') -ConfigFile $fedCfgPath -EstimateOnly -NowUtc $script:FixedNowStr 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out1 -join "`n") | Should -Match 'rawLfSha256 mismatch|E_CONTRACT_INTEGRITY'

        # 2. Tamper retail-prices.lock.json -> Invoke-FederalAvdDeploy.ps1 fails closed
        $iso2 = New-IsolatedVendoredRepoCopy -Name 'tamper-retail-lock'
        Set-TamperedLockSha -LockPath (Join-Path $iso2 'contracts/deploy/retail-prices.lock.json')
        $out2 = & pwsh -NoProfile -NonInteractive -File (Join-Path $iso2 'scripts/deploy/Invoke-FederalAvdDeploy.ps1') -ConfigFile $fedCfgPath -EstimateOnly -NowUtc $script:FixedNowStr 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out2 -join "`n") | Should -Match 'rawLfSha256 mismatch|E_PRICING_INTEGRITY'

        # 3. Tamper missionlz-contract.lock.json -> Invoke-MissionLzDeploy.ps1 fails closed
        $iso3 = New-IsolatedVendoredRepoCopy -Name 'tamper-mlz-contract-lock'
        Set-TamperedLockSha -LockPath (Join-Path $iso3 'contracts/deploy/missionlz-contract.lock.json')
        $out3 = & pwsh -NoProfile -NonInteractive -File (Join-Path $iso3 'scripts/deploy/Invoke-MissionLzDeploy.ps1') -ConfigFile $mlzCfgPath -EstimateOnly -NowUtc $script:FixedNowStr 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out3 -join "`n") | Should -Match 'rawLfSha256 mismatch|E_CONTRACT_INTEGRITY'

        # 4. Tamper missionlz-retail-prices.lock.json -> Invoke-MissionLzDeploy.ps1 fails closed
        $iso4 = New-IsolatedVendoredRepoCopy -Name 'tamper-mlz-prices-lock'
        Set-TamperedLockSha -LockPath (Join-Path $iso4 'contracts/deploy/missionlz-retail-prices.lock.json')
        $out4 = & pwsh -NoProfile -NonInteractive -File (Join-Path $iso4 'scripts/deploy/Invoke-MissionLzDeploy.ps1') -ConfigFile $mlzCfgPath -EstimateOnly -NowUtc $script:FixedNowStr 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out4 -join "`n") | Should -Match 'rawLfSha256 mismatch|E_PRICING_INTEGRITY|E_CONTRACT_INTEGRITY'

        # 5. Tamper retail-catalog.lock.json -> ConvertFrom-AvdIntakeToDeployConfig.ps1 fails closed
        $iso5 = New-IsolatedVendoredRepoCopy -Name 'tamper-catalog-lock'
        Set-TamperedLockSha -LockPath (Join-Path $iso5 'contracts/deploy/retail-catalog.lock.json')
        $out5 = & pwsh -NoProfile -NonInteractive -File (Join-Path $iso5 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1') `
            -Path $intakePath -TenantId $script:TenantId -TargetSubscriptionId $script:SubId `
            -ApprovedSubscriptions @($script:SubId) -Location 'eastus2' `
            -Identifier 'avdtmp5' -VirtualMachineNamePrefix 'avdtmp5' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $pinnedSha `
            -LabRunId 'lab-20261228-tmp5' -NowUtc $script:FixedNowStr `
            -IdentitySolution 'EntraKerberos-CloudOnly' 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out5 -join "`n") | Should -Match 'E_CATALOG_INTEGRITY'

        # 6. Delete probe-contract.json -> Get-ProbeContract fails closed (no $PSScriptRoot fallback)
        $iso6 = New-IsolatedVendoredRepoCopy -Name 'delete-probe-contract'
        Remove-Item -LiteralPath (Join-Path $iso6 'contracts/deploy/probe-contract.json') -Force
        $iso6Mod = Join-Path $iso6 'scripts/deploy/FederalAvdDeploy.psm1'
        $out6 = & pwsh -NoProfile -NonInteractive -Command "Import-Module '$iso6Mod' -Force; Get-ProbeContract -ForceReload" 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out6 -join "`n") | Should -Match 'Missing required probe-contract\.json'

        # 7. Delete caf-binding.schema.json -> ConvertFrom-AvdIntakeToDeployConfig.ps1 fails closed
        $iso7 = New-IsolatedVendoredRepoCopy -Name 'delete-caf-schema'
        Remove-Item -LiteralPath (Join-Path $iso7 'contracts/deploy/caf-binding.schema.json') -Force
        $out7 = & pwsh -NoProfile -NonInteractive -File (Join-Path $iso7 'scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1') `
            -Path $intakePath -TenantId $script:TenantId -TargetSubscriptionId $script:SubId `
            -ApprovedSubscriptions @($script:SubId) -Location 'eastus2' `
            -Identifier 'avdtmp7' -VirtualMachineNamePrefix 'avdtmp7' `
            -TeardownDeadlineUtc '2027-01-03T04:00:00Z' -FederalAvdRef $pinnedSha `
            -LabRunId 'lab-20261228-tmp7' -NowUtc $script:FixedNowStr `
            -IdentitySolution 'EntraKerberos-CloudOnly' 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($out7 -join "`n") | Should -Match 'caf-binding\.schema\.json'
    }
}
