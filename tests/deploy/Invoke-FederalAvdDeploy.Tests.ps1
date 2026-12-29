# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:EntryScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-FederalAvdDeploy.ps1'
    $script:SourceDeployDir = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) {
        Join-Path $script:RepoRoot 'site/deploy'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy'
    }
    $script:SourceProbePath = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'scripts/deploy/probe-contract.json') -PathType Leaf) {
        Join-Path $script:RepoRoot 'scripts/deploy/probe-contract.json'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy/probe-contract.json'
    }
    $script:ContractPath = Join-Path $script:SourceDeployDir 'deploy-contract.json'
    $script:ConfigSchemaPath = Join-Path $script:SourceDeployDir 'deploy-config.schema.json'
    $script:CheckpointSchemaPath = Join-Path $script:SourceDeployDir 'deploy-checkpoint.schema.json'
    $script:HandoffSchemaPath = Join-Path $script:SourceDeployDir 'federalavd-handoff.schema.json'
    $script:ValidConfigFixture = Join-Path $PSScriptRoot 'fixtures/deploy-config.valid.json'
    $script:ValidCheckpointFixture = Join-Path $PSScriptRoot 'fixtures/deploy-checkpoint.valid.json'
    $script:ValidSummaryFixture = Join-Path $PSScriptRoot 'fixtures/summary-public-redacted.md'

    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:ForeignSubId = '99999999-9999-9999-9999-999999999999'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:ForeignTenantId = '88888888-8888-8888-8888-888888888888'

    # Helper to create an isolated temp dir outside the git repo
    function script:New-IsolatedTempDir {
        param([string]$Prefix = 'avdops-pester-')
        $name = $Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) $name
        [void][System.IO.Directory]::CreateDirectory($dir)
        return [System.IO.Path]::GetFullPath($dir)
    }

    # Define stub functions ONLY for absent Az.* cmdlets (plus New-AzSubscriptionDeployment
    # so Pester v5 Mock can bind dynamic template secret parameters without live Az.Resources dynamic params).
    $script:CreatedGlobalStubs = [System.Collections.Generic.List[string]]::new()
    $azStubDefs = [ordered]@{
        'Disable-AzContextAutosave'                 = 'param($Scope, $DefaultProfile)'
        'Connect-AzAccount'                         = 'param($Environment, $Tenant, [switch]$UseDeviceAuthentication, $DefaultProfile)'
        'Set-AzContext'                             = 'param($Name, $Scope, $SubscriptionId, $TenantId, $DefaultProfile)'
        'Get-AzContext'                             = 'param($Name, $DefaultProfile)'
        'Get-AzTenant'                              = 'param($TenantId, $DefaultProfile)'
        'Get-AzSubscription'                        = 'param($SubscriptionId, $DefaultProfile)'
        'Invoke-AzRestMethod'                       = 'param($Method, $Path, $Payload, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentWhatIfResult'  = 'param($Name, $Location, $TemplateFile, $TemplateParameterObject, $TemplateParameterFile, [switch]$SkipTemplateParameterPrompt, $DefaultProfile, $virtualMachineAdminUserName, $virtualMachineAdminPassword, $domainJoinUserPrincipalName, $domainJoinUserPassword)'
        'Get-AzSubscriptionDeployment'              = 'param($Name, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentOperation'     = 'param($DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroupDeploymentOperation'    = 'param($ResourceGroupName, $DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroup'                       = 'param($Name, $Tag, $DefaultProfile)'
        'Remove-AzResourceGroup'                    = 'param($Name, [switch]$Force, $DefaultProfile)'
        'Get-AzResource'                            = 'param($ResourceId, $ResourceGroupName, $ResourceType, $Tag, $DefaultProfile)'
        'Get-AzResourceProvider'                    = 'param($ProviderNamespace, $DefaultProfile)'
        'Update-AzTag'                              = 'param($ResourceId, $Tag, $Operation, $DefaultProfile)'
        'Get-AzResourceLock'                        = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzResourceLock'                     = 'param($LockId, [switch]$Force, $DefaultProfile)'
        'Remove-AzPolicyAssignment'                 = 'param($Id, $DefaultProfile)'
        'Remove-AzPolicyDefinition'                 = 'param($Id, [switch]$Force, $DefaultProfile)'
        'Remove-AzRoleAssignment'                   = 'param($Id, $DefaultProfile)'
        'Get-AzRoleAssignment'                      = 'param($Scope, $DefaultProfile)'
        'Remove-AzRoleDefinition'                   = 'param($Id, [switch]$Force, $DefaultProfile)'
        'Get-AzVMUsage'                             = 'param($Location, $DefaultProfile)'
        'Get-AzComputeResourceSku'                  = 'param($Location, $DefaultProfile)'
        'Get-AzVM'                                  = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzDisk'                                = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzVM'                               = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzDisk'                             = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzMarketplaceTerms'                    = 'param($Publisher, $Product, $Name, $DefaultProfile)'
        'Get-AzVirtualNetwork'                      = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzNetworkUsage'                        = 'param($Location, $DefaultProfile)'
        'Get-AzStorageUsage'                        = 'param($Location, $DefaultProfile)'
        'Get-AzNetworkInterface'                    = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzPublicIpAddress'                     = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzNatGateway'                          = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzNetworkInterface'                 = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPublicIpAddress'                  = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzNatGateway'                       = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPrivateEndpoint'                  = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPrivateDnsVirtualNetworkLink'     = 'param($ResourceGroupName, $ZoneName, $Name, $DefaultProfile)'
        'Get-AzKeyVault'                            = 'param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzKeyVaultSecret'                      = 'param($VaultName, $Name, $DefaultProfile)'
        'Remove-AzKeyVault'                         = 'param($VaultName, $ResourceGroupName, $Location, [switch]$InRemovedState, [switch]$Force, $DefaultProfile)'
        'Get-AzKeyVaultManagedHsm'                  = 'param($Name, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Remove-AzKeyVaultManagedHsm'               = 'param($Name, $ResourceGroupName, [switch]$Force, $DefaultProfile)'
        'Remove-AzWvdHostPool'                      = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzWvdApplicationGroup'              = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzWvdScalingPlan'                   = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzOperationalInsightsWorkspace'        = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzOperationalInsightsWorkspace'     = 'param($ResourceGroupName, $Name, [switch]$ForceDelete, [switch]$Force, $DefaultProfile)'
        'Get-AzRecoveryServicesVault'               = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzRecoveryServicesBackupContainer'     = 'param($ContainerType, $Status, $VaultId, $DefaultProfile)'
        'Get-AzRecoveryServicesBackupItem'          = 'param($WorkloadType, $Container, $VaultId, $DefaultProfile)'
        'Disable-AzRecoveryServicesBackupProtection'= 'param($Item, $VaultId, [switch]$RemoveRecoveryPoints, [switch]$Force, $DefaultProfile)'
        'Remove-AzRecoveryServicesVault'            = 'param($Vault, $DefaultProfile)'
        'Get-AzDataProtectionBackupVault'           = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzDataProtectionBackupInstance'     = 'param($ResourceGroupName, $VaultName, $Name, $DefaultProfile)'
        'Remove-AzDataProtectionBackupVault'        = 'param($ResourceGroupName, $VaultName, $DefaultProfile)'
        'Get-AzNetAppFilesAccount'                  = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzNetAppFilesPool'                     = 'param($ResourceGroupName, $AccountName, $DefaultProfile)'
        'Get-AzNetAppFilesVolume'                   = 'param($ResourceGroupName, $AccountName, $PoolName, $DefaultProfile)'
        'Remove-AzNetAppFilesVolume'                = 'param($ResourceGroupName, $AccountName, $PoolName, $Name, $DefaultProfile)'
        'Remove-AzNetAppFilesPool'                  = 'param($ResourceGroupName, $AccountName, $Name, $DefaultProfile)'
        'Remove-AzNetAppFilesAccount'               = 'param($ResourceGroupName, $Name, $DefaultProfile)'
    }

    # Define untyped global stub functions for ALL Az.* cmdlets in $azStubDefs (removing any conflicting
    # Az aliases) so Pester Mock never binds preinstalled Az 15.x strict parameter types or dynamic params.
    # (Describe 1 runs unmocked inside isolated child pwsh processes unaffected by parent global functions.)
    Remove-Item Alias:\Get-AzSubscriptionDeploymentWhatIfResult -Force -ErrorAction SilentlyContinue
    foreach ($kv in $azStubDefs.GetEnumerator()) {
        if (Test-Path -Path "Alias:\$($kv.Key)") {
            Remove-Item -Path "Alias:\$($kv.Key)" -Force -ErrorAction SilentlyContinue
        }
        $sb = [scriptblock]::Create("[CmdletBinding()]`n$($kv.Value)`nreturn `$null")
        if (-not (Test-Path -Path "Function:\global:$($kv.Key)")) {
            $script:CreatedGlobalStubs.Add($kv.Key)
        }
        Set-Item -Path "Function:\global:$($kv.Key)" -Value $sb
    }

    if (Test-Path -Path 'Alias:\New-AzSubscriptionDeployment') {
        Remove-Item -Path 'Alias:\New-AzSubscriptionDeployment' -Force -ErrorAction SilentlyContinue
    }
    $subDepStub = [scriptblock]::Create(@'
[CmdletBinding()]
param(
    $Name,
    $Location,
    $TemplateFile,
    $TemplateParameterFile,
    $TemplateParameterObject,
    [switch]$SkipTemplateParameterPrompt,
    [switch]$WhatIf,
    $DefaultProfile,
    $virtualMachineAdminUserName,
    $virtualMachineAdminPassword,
    $domainJoinUserPrincipalName,
    $domainJoinUserPassword
)
return $null
'@)
    if (-not (Test-Path -Path 'Function:\global:New-AzSubscriptionDeployment')) {
        $script:CreatedGlobalStubs.Add('New-AzSubscriptionDeployment')
    }
    Set-Item -Path 'Function:\global:New-AzSubscriptionDeployment' -Value $subDepStub

    Import-Module -Name $script:ModulePath -Force

    function script:New-MockAzContext {
        param(
            [string]$SubId = $script:SubId,
            [string]$TenantId = $script:TenantId,
            [string]$EnvName = 'AzureCloud'
        )
        $profType = 'Microsoft.Azure.Commands.Common.Authentication.Models.AzureRmProfile' -as [type]
        if ($null -ne $profType) {
            $subObj = [Microsoft.Azure.Commands.Common.Authentication.Abstractions.AzureSubscription]::new()
            $subObj.Id = $SubId
            $subObj.Name = 'lab-sub'
            $tenObj = [Microsoft.Azure.Commands.Common.Authentication.Abstractions.AzureTenant]::new()
            $tenObj.Id = $TenantId
            $envObj = [Microsoft.Azure.Commands.Common.Authentication.Abstractions.AzureEnvironment]::new()
            $envObj.Name = $EnvName
            $prof = $profType::new()
            $prof | Add-Member -NotePropertyName Name -NotePropertyValue 'avdops-mock' -Force
            $prof | Add-Member -NotePropertyName Subscription -NotePropertyValue $subObj -Force
            $prof | Add-Member -NotePropertyName Tenant -NotePropertyValue $tenObj -Force
            $prof | Add-Member -NotePropertyName Environment -NotePropertyValue $envObj -Force
            return $prof
        }
        return [pscustomobject]@{
            Name         = 'avdops-mock'
            Subscription = [pscustomobject]@{ Id = $SubId; Name = 'lab-sub' }
            Tenant       = [pscustomobject]@{ Id = $TenantId }
            Environment  = [pscustomobject]@{ Name = $EnvName }
        }
    }

    # Reusable synthetic Azure/FederalAVD git checkout factory
    function script:New-MockFederalAvdRepo {
        param(
            [string]$BaseDir,
            [string]$OriginUrl = 'https://github.com/Azure/FederalAVD'
        )
        $repoDir = Join-Path $BaseDir 'FederalAVD'
        $mockRoot = Join-Path $BaseDir 'avdops-mirror'
        [void][System.IO.Directory]::CreateDirectory($repoDir)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $mockRoot 'site/deploy'))

        $realTemplates = @(
            'deployments/networking/networking.json',
            'deployments/sharedServices/sharedServices.json',
            'deployments/hostpoolPoc/hostpoolPoc.json',
            'deployments/hostpools/hostpool.json',
            'deployments/automatedHostPools/automatedHostPool.json'
        )
        foreach ($rel in $realTemplates) {
            $dst = Join-Path $repoDir $rel
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $dst))
            $src = Join-Path $script:RepoRoot (Join-Path 'tests/fixtures/federalavd-snapshot' $rel)
            if (Test-Path -LiteralPath $src) {
                Copy-Item -LiteralPath $src -Destination $dst -Force
            }
            else {
                $fallback = @{
                    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
                    contentVersion = '1.0.0.0'
                    parameters     = @{
                        virtualMachineAdminUserName  = @{ type = 'secureString' }
                        virtualMachineAdminPassword  = @{ type = 'secureString' }
                        domainJoinUserPrincipalName  = @{ type = 'secureString' }
                        domainJoinUserPassword       = @{ type = 'secureString' }
                    }
                    resources      = @()
                    outputs        = @{}
                } | ConvertTo-Json -Depth 6
                [System.IO.File]::WriteAllText($dst, $fallback, [System.Text.UTF8Encoding]::new($false))
            }
        }

        $nullDev = if ($IsWindows) { 'NUL' } else { '/dev/null' }
        $prevNoSys = $env:GIT_CONFIG_NOSYSTEM
        $prevGlobal = $env:GIT_CONFIG_GLOBAL
        $prevPrompt = $env:GIT_TERMINAL_PROMPT
        try {
            $env:GIT_CONFIG_NOSYSTEM = '1'
            $env:GIT_CONFIG_GLOBAL = $nullDev
            $env:GIT_TERMINAL_PROMPT = '0'
            & git -C $repoDir init -q | Out-Null
            & git -C $repoDir config user.name 'avdops-test'
            & git -C $repoDir config user.email 'test@example.com'
            & git -C $repoDir remote add origin $OriginUrl
            & git -C $repoDir add -A
            & git -C $repoDir commit -q -m 'init pinned snapshot'
            $sha = ([string](& git -C $repoDir rev-parse HEAD)).Trim().ToLowerInvariant()
        }
        finally {
            $env:GIT_CONFIG_NOSYSTEM = $prevNoSys
            $env:GIT_CONFIG_GLOBAL = $prevGlobal
            $env:GIT_TERMINAL_PROMPT = $prevPrompt
        }

        # Copy site/deploy files into mockRoot with pinnedSha40 updated to match the temp repo commit
        foreach ($fn in @('deploy-contract.json', 'deploy-config.schema.json', 'deploy-checkpoint.schema.json', 'federalavd-handoff.schema.json', 'federalavd-schema-snapshot.json', 'retail-prices.snapshot.json')) {
            $raw = [System.IO.File]::ReadAllText((Join-Path $script:SourceDeployDir $fn), [System.Text.UTF8Encoding]::new($false))
            if ($fn -eq 'deploy-contract.json') {
                $obj = $raw | ConvertFrom-Json -AsHashtable
                $obj['pinnedSha40'] = $sha
                $raw = $obj | ConvertTo-Json -Depth 12
            }
            elseif ($fn -eq 'federalavd-schema-snapshot.json') {
                $obj = $raw | ConvertFrom-Json -AsHashtable
                $obj['ref'] = $sha
                $raw = $obj | ConvertTo-Json -Depth 12
            }
            $rawLf = $raw -replace "`r`n", "`n" -replace "`r", "`n"
            $dstPath = Join-Path $mockRoot "site/deploy/$fn"
            [System.IO.File]::WriteAllText($dstPath, $rawLf, [System.Text.UTF8Encoding]::new($false))
            if ($fn -in @('deploy-contract.json', 'retail-prices.snapshot.json')) {
                $lockName = if ($fn -eq 'deploy-contract.json') { 'deploy-contract.lock.json' } else { 'retail-prices.lock.json' }
                $rawBytes = [System.IO.File]::ReadAllBytes($dstPath)
                $shaHex = ([System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($rawBytes))).ToLowerInvariant()
                $lockObj = [ordered]@{
                    schema      = 'avd-pricing-catalog-lock/v1'
                    catalogPath = "site/deploy/$fn"
                    pricedAtUtc = '2026-12-29T16:30:00Z'
                    rawLfSha256 = "sha256:$shaHex"
                    bytes       = $rawBytes.LongLength
                }
                $lockJson = (($lockObj | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n"
                [System.IO.File]::WriteAllText((Join-Path $mockRoot "site/deploy/$lockName"), $lockJson, [System.Text.UTF8Encoding]::new($false))
            }
        }

        return [pscustomobject]@{
            RepoDir   = $repoDir
            RepoRoot  = $mockRoot
            CommitSha = $sha
        }
    }
}

AfterAll {
    foreach ($fnName in @($script:CreatedGlobalStubs)) {
        Remove-Item -Path "Function:\global:$fnName" -ErrorAction SilentlyContinue
    }
}

Describe '1. Clean-Environment Az.* Module Check (Unmocked Child Process)' {
    BeforeAll {
        $script:CleanEnvTemp = New-IsolatedTempDir -Prefix 'avdops-azcheck-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:CleanEnvTemp) {
            Remove-Item -LiteralPath $script:CleanEnvTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'detects missing Az.* modules cleanly without stubs and requires zero az CLI' {
        $emptyModDir = Join-Path $script:CleanEnvTemp 'empty-mods'
        [void][System.IO.Directory]::CreateDirectory($emptyModDir)
        $childScript = Join-Path $script:CleanEnvTemp 'check-missing.ps1'
        @"
`$env:PSModulePath = '$emptyModDir'
`$env:PATH = ''
Import-Module '$($script:ModulePath)' -Force
`$res = Test-RequiredAzCommands
`$threw = `$false
try { Test-RequiredAzCommands -ThrowOnMissing | Out-Null } catch { `$threw = `$true }
[pscustomobject]@{
    Ok = `$res.Ok
    AzCliRequired = `$res.AzCliRequired
    MissingCount = `$res.MissingModules.Count
    Threw = `$threw
} | ConvertTo-Json -Compress
"@ | Set-Content -LiteralPath $childScript -Encoding utf8

        $jsonOut = & pwsh -NoProfile -NonInteractive -File $childScript
        $LASTEXITCODE | Should -Be 0
        $parsed = $jsonOut | ConvertFrom-Json
        $parsed.Ok | Should -BeFalse
        $parsed.AzCliRequired | Should -BeFalse
        $parsed.MissingCount | Should -Be 12
        $parsed.Threw | Should -BeTrue
    }

    It 'passes Test-RequiredAzCommands against temporary manifest-only Az.* stub modules with no az CLI' {
        $stubModDir = Join-Path $script:CleanEnvTemp 'stub-mods'
        [void][System.IO.Directory]::CreateDirectory($stubModDir)

        $modMap = [ordered]@{
            'Az.Accounts'              = @('Disable-AzContextAutosave', 'Connect-AzAccount', 'Set-AzContext', 'Get-AzContext', 'Get-AzTenant', 'Get-AzSubscription', 'Invoke-AzRestMethod')
            'Az.Resources'             = @('New-AzSubscriptionDeployment', 'Get-AzSubscriptionDeploymentWhatIfResult', 'Get-AzSubscriptionDeployment', 'Get-AzSubscriptionDeploymentOperation', 'Get-AzResourceGroupDeploymentOperation', 'Get-AzResourceGroup', 'Remove-AzResourceGroup', 'Get-AzResource', 'Get-AzResourceProvider', 'Update-AzTag', 'Get-AzResourceLock', 'Remove-AzResourceLock', 'Remove-AzPolicyAssignment', 'Remove-AzPolicyDefinition', 'Remove-AzRoleAssignment', 'Get-AzRoleAssignment', 'Remove-AzRoleDefinition')
            'Az.Compute'               = @('Get-AzVMUsage', 'Get-AzComputeResourceSku', 'Get-AzVM', 'Get-AzDisk', 'Remove-AzVM', 'Remove-AzDisk')
            'Az.MarketplaceOrdering'   = @('Get-AzMarketplaceTerms')
            'Az.Network'               = @('Get-AzVirtualNetwork', 'Get-AzNetworkInterface', 'Remove-AzNetworkInterface', 'Remove-AzPublicIpAddress', 'Remove-AzNatGateway', 'Remove-AzPrivateEndpoint')
            'Az.PrivateDns'            = @('Remove-AzPrivateDnsVirtualNetworkLink')
            'Az.KeyVault'              = @('Get-AzKeyVault', 'Get-AzKeyVaultSecret', 'Remove-AzKeyVault')
            'Az.DesktopVirtualization' = @('Remove-AzWvdHostPool', 'Remove-AzWvdApplicationGroup', 'Remove-AzWvdScalingPlan')
            'Az.OperationalInsights'   = @('Get-AzOperationalInsightsWorkspace', 'Remove-AzOperationalInsightsWorkspace')
            'Az.RecoveryServices'      = @('Get-AzRecoveryServicesVault', 'Get-AzRecoveryServicesBackupContainer', 'Get-AzRecoveryServicesBackupItem', 'Disable-AzRecoveryServicesBackupProtection', 'Remove-AzRecoveryServicesVault')
            'Az.DataProtection'        = @('Get-AzDataProtectionBackupVault', 'Remove-AzDataProtectionBackupInstance', 'Remove-AzDataProtectionBackupVault')
            'Az.NetAppFiles'           = @('Get-AzNetAppFilesAccount', 'Remove-AzNetAppFilesVolume', 'Remove-AzNetAppFilesPool', 'Remove-AzNetAppFilesAccount')
        }

        foreach ($kv in $modMap.GetEnumerator()) {
            $mDir = Join-Path $stubModDir $kv.Key
            [void][System.IO.Directory]::CreateDirectory($mDir)
            $fnLines = ($kv.Value | ForEach-Object { "function $_ { }" }) -join "`n"
            $exports = ($kv.Value | ForEach-Object { "'$_'" }) -join ', '
            "$fnLines`nExport-ModuleMember -Function $exports" | Set-Content -LiteralPath (Join-Path $mDir "$($kv.Key).psm1") -Encoding utf8
            New-ModuleManifest -Path (Join-Path $mDir "$($kv.Key).psd1") -RootModule "$($kv.Key).psm1" -ModuleVersion '1.0.0' -FunctionsToExport $kv.Value
        }

        $childScript = Join-Path $script:CleanEnvTemp 'check-present.ps1'
        @"
`$env:PSModulePath = '$stubModDir'
`$env:PATH = ''
Import-Module '$($script:ModulePath)' -Force
`$res = Test-RequiredAzCommands -ThrowOnMissing
[pscustomobject]@{
    Ok = `$res.Ok
    AzCliRequired = `$res.AzCliRequired
    MissingModules = `$res.MissingModules.Count
    MissingCommands = `$res.MissingCommands.Count
    ModuleCount = `$res.ModuleVersions.Count
} | ConvertTo-Json -Compress
"@ | Set-Content -LiteralPath $childScript -Encoding utf8

        $jsonOut = & pwsh -NoProfile -NonInteractive -File $childScript
        $LASTEXITCODE | Should -Be 0
        $parsed = $jsonOut | ConvertFrom-Json
        $parsed.Ok | Should -BeTrue
        $parsed.AzCliRequired | Should -BeFalse
        $parsed.MissingModules | Should -Be 0
        $parsed.MissingCommands | Should -Be 0
        $parsed.ModuleCount | Should -Be 12
    }
}

Describe '2. Cross-Language Contract Parity, Schemas, Fixtures, AST Bans, and Help Parity' {
    It 'loads deploy-contract.json matching pinnedSha40, azureDnsSuffixes, meterDefinitions, and regexVectors' {
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot -ForceReload
        $c = $bundle.Contract
        $c['pinnedSha40'] | Should -Be $bundle.Snapshot['ref']
        $c['pinnedRepoUrl'] | Should -Be 'https://github.com/Azure/FederalAVD'
        @($c['azureDnsSuffixes']).Count | Should -Be 14

        foreach ($m in @($c['meterDefinitions'])) {
            $m['billingAggregation'] | Should -BeIn @('activeHourly', 'standingDaily', 'fixedMonthly', 'usageQuantity')
            if ($m['billingAggregation'] -eq 'fixedMonthly') {
                $m['fixedHorizonMode'] | Should -BeIn @('prorateAfterFirstMonth', 'ceilMonth')
            }
            else {
                $m['fixedHorizonMode'] | Should -BeNullOrEmpty
            }
            [decimal]$m['minFloorUsd'] | Should -BeGreaterThan 0
        }

        foreach ($entry in $c['regexVectors'].GetEnumerator()) {
            $rx = Get-DeployContractRegex -Name $entry.Key -RepoRoot $script:RepoRoot
            $rx.MatchTimeout.TotalMilliseconds | Should -Be 100
            foreach ($valid in @($entry.Value['valid'])) {
                $rx.IsMatch([string]$valid) | Should -BeTrue -Because "pattern '$($entry.Key)' must match '$valid'"
            }
            foreach ($invalid in @($entry.Value['invalid'])) {
                $rx.IsMatch([string]$invalid) | Should -BeFalse -Because "pattern '$($entry.Key)' must reject '$invalid'"
            }
        }
    }

    It 'validates shared valid fixtures and enforces Draft 2020-12 schema constraints fail-closed' {
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture

        (Test-DeployJsonSchema -Data $cfg -Schema $bundle.ConfigSchema).Valid | Should -BeTrue
        (Test-DeployJsonSchema -Data $cp -Schema $bundle.CheckpointSchema).Valid | Should -BeTrue

        # additionalProperties: false
        $extra = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $extra['unexpectedFlag'] = $true
        (Test-DeployJsonSchema -Data $extra -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        # Explicitly prohibits all 4 secureString parameter keys
        foreach ($secKey in @('virtualMachineAdminUserName', 'virtualMachineAdminPassword', 'domainJoinUserPrincipalName', 'domainJoinUserPassword')) {
            $badSec = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $badSec[$secKey] = 'plaintext-secret'
            (Test-DeployJsonSchema -Data $badSec -Schema $bundle.ConfigSchema).Valid | Should -BeFalse
        }

        # Conditional allOf/if/then rules
        $autoGov = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $autoGov['path'] = 'automated'
        $autoGov['cloud'] = 'usgov'
        (Test-DeployJsonSchema -Data $autoGov -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $autoEntra = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $autoEntra['path'] = 'automated'
        $autoEntra['identitySolution'] = 'EntraId'
        (Test-DeployJsonSchema -Data $autoEntra -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $prodExt = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $prodExt['isLab'] = $false
        $prodExt['externalAttachEligible'] = $true
        $prodExt['keyVaultEnablePurgeProtection'] = $true
        (Test-DeployJsonSchema -Data $prodExt -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $nvaMissingIp = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $nvaMissingIp['defaultRouting'] = 'nva'
        (Test-DeployJsonSchema -Data $nvaMissingIp -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        # PR-0a.3: allOf then.required rejections and poc exception
        $autoNoDisk = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $autoNoDisk['path'] = 'automated'
        $autoNoDisk.Remove('keyManagementDisks') | Out-Null
        (Test-DeployJsonSchema -Data $autoNoDisk -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $nonLabNoExt = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $nonLabNoExt['isLab'] = $false
        $nonLabNoExt['keyVaultEnablePurgeProtection'] = $true
        $nonLabNoExt.Remove('externalAttachEligible') | Out-Null
        (Test-DeployJsonSchema -Data $nonLabNoExt -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $nonLabNoPurge = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $nonLabNoPurge['isLab'] = $false
        $nonLabNoPurge['externalAttachEligible'] = $false
        $nonLabNoPurge.Remove('keyVaultEnablePurgeProtection') | Out-Null
        (Test-DeployJsonSchema -Data $nonLabNoPurge -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $reuseKvNoPurge = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $reuseKvNoPurge['reuseExistingKeyVault'] = $true
        $reuseKvNoPurge.Remove('keyVaultEnablePurgeProtection') | Out-Null
        (Test-DeployJsonSchema -Data $reuseKvNoPurge -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        $reuseLaNoId = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $reuseLaNoId['reuseExistingLogAnalyticsWorkspace'] = $true
        $reuseLaNoId.Remove('existingLogAnalyticsWorkspaceResourceId') | Out-Null
        (Test-DeployJsonSchema -Data $reuseLaNoId -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        foreach ($reqNetPath in @('standard', 'automated')) {
            $noSubnet = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $noSubnet['path'] = $reqNetPath
            if ($reqNetPath -eq 'automated') { $noSubnet['keyManagementDisks'] = 'CustomerManagedHSM' }
            $noSubnet['deployNetworking'] = $false
            $noSubnet.Remove('existingSubnetResourceId') | Out-Null
            (Test-DeployJsonSchema -Data $noSubnet -Schema $bundle.ConfigSchema).Valid | Should -BeFalse
        }

        $pocNoSubnet = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $pocNoSubnet['path'] = 'poc'
        $pocNoSubnet['deployNetworking'] = $false
        $pocNoSubnet.Remove('existingSubnetResourceId') | Out-Null
        (Test-DeployJsonSchema -Data $pocNoSubnet -Schema $bundle.ConfigSchema).Valid | Should -BeTrue

        $pocNoId = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $pocNoId['path'] = 'poc'
        $pocNoId.Remove('identitySolution') | Out-Null
        (Test-DeployJsonSchema -Data $pocNoId -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        # Optional discriminators omitted (isLab=true): must NOT falsely trigger then.required rules
        $optOmitted = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        foreach ($optKey in @('deployNetworking', 'defaultRouting', 'reuseExistingKeyVault', 'reuseExistingLogAnalyticsWorkspace', 'keyVaultEnablePurgeProtection', 'externalAttachEligible', 'existingSubnetResourceId')) {
            $optOmitted.Remove($optKey) | Out-Null
        }
        (Test-DeployJsonSchema -Data $optOmitted -Schema $bundle.ConfigSchema).Valid | Should -BeTrue
        $pocOptOmitted = Read-DeployJsonSafe -RawText ($optOmitted | ConvertTo-Json -Depth 10)
        $pocOptOmitted['path'] = 'poc'
        (Test-DeployJsonSchema -Data $pocOptOmitted -Schema $bundle.ConfigSchema).Valid | Should -BeTrue

        # PR-0a.2/0a.3 checkpoint parity: blockedRecord.resourceId oneOf accepts armResourceId + subscription-scoped policyOrRoleId, plus extendedDeadlineJustification
        $cpBlocked = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cpBlocked['extendedDeadlineJustification'] = 'Approved 21-day extended lab validation window.'
        $cpBlocked['blockedResources'] = @(
            [ordered]@{ resourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.KeyVault/vaults/kv-1"; reason = 'Purge protection' },
            [ordered]@{ resourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Authorization/roleAssignments/ra-rg"; reason = 'RG-scoped RBAC' },
            [ordered]@{ resourceId = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-sub"; reason = 'Subscription-scoped RBAC' }
        )
        (Test-DeployJsonSchema -Data $cpBlocked -Schema $bundle.CheckpointSchema).Valid | Should -BeTrue
        $cpBlockedBad = Read-DeployJsonSafe -RawText ($cpBlocked | ConvertTo-Json -Depth 12)
        $cpBlockedBad['blockedResources'] = @([ordered]@{ resourceId = 'not-an-arm-id'; reason = 'bad' })
        (Test-DeployJsonSchema -Data $cpBlockedBad -Schema $bundle.CheckpointSchema).Valid | Should -BeFalse

        # exclusiveMinimum: 0
        $zeroCeil = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $zeroCeil['unknownCeilings']['backupVault:Base'] = 0
        (Test-DeployJsonSchema -Data $zeroCeil -Schema $bundle.ConfigSchema).Valid | Should -BeFalse

        # Unsupported JSON Schema keywords fail closed
        $unsupported = [ordered]@{ type = 'object'; patternProperties = @{ '^x_' = @{ type = 'string' } } }
        { Test-DeployJsonSchema -Data @{ x_a = '1' } -Schema $unsupported } | Should -Throw '*Unsupported JSON Schema keyword*'
    }

    It 'validates semantic armResourceId checks and upstream snapshot invariants' {
        $validSubnet = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-1"
        $parsed = Test-ArmResourceIdSemantic -ResourceId $validSubnet -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks/subnets' -ApprovedSubscriptions @($script:SubId) -RepoRoot $script:RepoRoot
        $parsed.SubscriptionId | Should -Be $script:SubId
        $parsed.ResourceGroupName | Should -Be 'rg-net'
        $parsed.ResourceName | Should -Be 'snet-1'

        { Test-ArmResourceIdSemantic -ResourceId "$validSubnet/../escape" -RepoRoot $script:RepoRoot } | Should -Throw
        { Test-ArmResourceIdSemantic -ResourceId "/subscriptions/$($script:ForeignSubId)/resourceGroups/rg-net" -ApprovedSubscriptions @($script:SubId) -RepoRoot $script:RepoRoot } | Should -Throw '*approvedSubscriptions*'
        { Test-ArmResourceIdSemantic -ResourceId $validSubnet -ExpectedProviderAndType 'Microsoft.OperationalInsights/workspaces' -RepoRoot $script:RepoRoot } | Should -Throw "*expected 'Microsoft.OperationalInsights/workspaces'*"

        $netJson = Read-DeployJsonSafe -Path (Join-Path $script:RepoRoot 'tests/fixtures/federalavd-snapshot/deployments/networking/networking.json')
        @($netJson['parameters']['defaultRouting']['allowedValues']) | Should -Be @('default', 'nva', 'nat')
        $ssJson = Read-DeployJsonSafe -Path (Join-Path $script:RepoRoot 'tests/fixtures/federalavd-snapshot/deployments/sharedServices/sharedServices.json')
        $ssJson['parameters']['keyVaultRetentionInDays']['defaultValue'] | Should -Be 90
    }

    It 'enforces AST security bans, parameter set contracts, and Check-PsHelpParity.ps1' {
        foreach ($file in @($script:ModulePath, $script:EntryScriptPath)) {
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
            @($errors).Count | Should -Be 0

            $rawText = [System.IO.File]::ReadAllText($file)
            $rawText | Should -Not -Match '(?im)^\s*#requires\s+-modules\s+Az\.'

            $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
            $whatIfResultCalls = 0
            foreach ($c in $calls) {
                $cmdName = $c.GetCommandName()
                $cmdName | Should -Not -BeIn @('Start-Transcript', 'Invoke-Expression', 'iex', 'Set-AzOperationalInsightsWorkspace')
                if ($cmdName -eq 'ConvertFrom-SecureString') {
                    $c.Extent.Text | Should -Not -Match '(?i)-AsPlainText\b'
                }
                if ($cmdName -eq 'New-AzSubscriptionDeployment') {
                    $hasWhatIfParam = $false
                    $hasTemplateParamObj = $false
                    foreach ($el in $c.CommandElements) {
                        if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                            if ($el.ParameterName -ieq 'WhatIf') { $hasWhatIfParam = $true }
                            if ($el.ParameterName -ieq 'TemplateParameterObject') { $hasTemplateParamObj = $true }
                        }
                    }
                    $hasWhatIfParam | Should -BeFalse -Because 'New-AzSubscriptionDeployment -WhatIf returns null in Az.Resources 10.2.3 and must not be used as a WhatIf gate'
                    $hasTemplateParamObj | Should -BeFalse -Because 'Az.Resources 10.2.3 throws Unable to serialize secure string value when SecureString is passed in -TemplateParameterObject'
                    $c.Extent.Text | Should -Not -Match '(?i)-WhatIf\b'
                }
                if ($cmdName -eq 'Get-AzSubscriptionDeploymentWhatIfResult') {
                    $whatIfResultCalls++
                    $hasDefaultProfile = $false
                    $hasWhatIfParam = $false
                    $hasTemplateParamObj = $false
                    foreach ($el in $c.CommandElements) {
                        if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                            if ($el.ParameterName -ieq 'DefaultProfile') { $hasDefaultProfile = $true }
                            if ($el.ParameterName -ieq 'WhatIf') { $hasWhatIfParam = $true }
                            if ($el.ParameterName -ieq 'TemplateParameterObject') { $hasTemplateParamObj = $true }
                        }
                    }
                    $hasDefaultProfile | Should -BeTrue
                    $hasWhatIfParam | Should -BeFalse
                    $hasTemplateParamObj | Should -BeFalse -Because 'Az.Resources 10.2.3 throws Unable to serialize secure string value when SecureString is passed in -TemplateParameterObject'
                }
            }
            if ($file -eq $script:ModulePath) {
                $whatIfResultCalls | Should -BeGreaterOrEqual 1
            }
            $members = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] }, $true)
            foreach ($m in $members) {
                if ($m.Member.Extent.Text -eq 'Password') {
                    $m.Expression.Extent.Text | Should -Not -Match 'NetworkCredential'
                }
            }
        }

        $cmdInfo = Get-Command -Name $script:EntryScriptPath
        $paramNames = @($cmdInfo.Parameters.Keys)
        foreach ($forbidden in @('virtualMachineAdminUserName', 'virtualMachineAdminPassword', 'domainJoinUserPrincipalName', 'domainJoinUserPassword')) {
            $paramNames | Should -Not -Contain $forbidden
        }
        $cmdInfo.ParameterSets.Name | Should -Contain 'Interactive'
        $cmdInfo.ParameterSets.Name | Should -Contain 'Config'
        $cmdInfo.ParameterSets.Name | Should -Contain 'Resume'
        $cmdInfo.ParameterSets.Name | Should -Contain 'Teardown'
        @($cmdInfo.Parameters['NowUtc'].ParameterSets.Keys).Count | Should -BeGreaterThan 0
        @($cmdInfo.Parameters['AllowExtendedDeadline'].ParameterSets.Keys) | Should -Contain 'Interactive'
        @($cmdInfo.Parameters['AllowExtendedDeadline'].ParameterSets.Keys) | Should -Contain 'Config'
        @($cmdInfo.Parameters['ExtendedDeadlineJustification'].ParameterSets.Keys) | Should -Contain 'Interactive'
        @($cmdInfo.Parameters['ExtendedDeadlineJustification'].ParameterSets.Keys | Sort-Object) | Should -Be @('Config', 'Interactive')
        @($cmdInfo.Parameters['EstimateOnly'].ParameterSets.Keys) | Should -Be @('Config')

        $helpParityScript = Join-Path $script:RepoRoot 'scripts/ops/Check-PsHelpParity.ps1'
        if (Test-Path -LiteralPath $helpParityScript -PathType Leaf) {
            $parityOut = & pwsh -NoProfile -File $helpParityScript -Root $script:RepoRoot -EntryPoints 'scripts/deploy/Invoke-FederalAvdDeploy.ps1,scripts/deploy/ConvertFrom-AvdIntakeToDeployConfig.ps1'
            $LASTEXITCODE | Should -Be 0
            ($parityOut -join "`n") | Should -Match 'RESULT PASS'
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
}

Describe '3. Untrusted JSON Parsing (Read-DeployJsonSafe) and Timestamp Validation' {
    BeforeAll {
        $script:JsonTemp = New-IsolatedTempDir -Prefix 'avdops-json-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:JsonTemp) {
            Remove-Item -LiteralPath $script:JsonTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'rejects oversized files, excessive nesting, comments, trailing commas, invalid UTF-8, and BOM' {
        $bigFile = Join-Path $script:JsonTemp 'big.json'
        [System.IO.File]::WriteAllText($bigFile, ('{"a":"' + ('x' * 524300) + '"}'), [System.Text.UTF8Encoding]::new($false))
        { Read-DeployJsonSafe -Path $bigFile } | Should -Throw '*maximum allowed size*'

        $deep = '1'
        for ($i = 0; $i -lt 15; $i++) { $deep = "{`"a`":$deep}" }
        { Read-DeployJsonSafe -RawText $deep } | Should -Throw '*Invalid JSON*'

        { Read-DeployJsonSafe -RawText '{"a":1, /* comment */ "b":2}' } | Should -Throw '*Invalid JSON*'
        { Read-DeployJsonSafe -RawText '{"a":1,}' } | Should -Throw '*Invalid JSON*'

        $bomFile = Join-Path $script:JsonTemp 'bom.json'
        [System.IO.File]::WriteAllText($bomFile, '{"ok":true}', [System.Text.UTF8Encoding]::new($true))
        { Read-DeployJsonSafe -Path $bomFile } | Should -Throw '*UTF-8 BOM*'

        $badUtf8File = Join-Path $script:JsonTemp 'badutf8.json'
        [System.IO.File]::WriteAllBytes($badUtf8File, [byte[]]@(0x7B, 0xFF, 0x7D))
        { Read-DeployJsonSafe -Path $badUtf8File } | Should -Throw '*Invalid UTF-8*'
    }

    It 'rejects case-insensitive duplicate keys, prototype/PS reserved keys (incl. unicode-escaped), and non-ASCII keys' {
        { Read-DeployJsonSafe -RawText '{"isLab":false,"ISLAB":true}' } | Should -Throw '*Duplicate JSON key*'
        foreach ($rk in @('__proto__', 'constructor', 'prototype', 'psobject', 'psbase', 'psadapted', 'psextended', 'pstypenames', '\u005f\u005fproto\u005f\u005f')) {
            { Read-DeployJsonSafe -RawText "{`"$rk`":1}" } | Should -Throw '*reserved JSON key*'
        }
        { Read-DeployJsonSafe -RawText '{"caf\u00e9":1}' } | Should -Throw '*non-ASCII*'
    }

    It 'validates strict ISO-8601 UTC Z timestamps, leap days, future requirement, and max horizon' {
        $now = [DateTimeOffset]::Parse('2026-12-24T04:00:00Z')
        (Test-IsoUtcTimestamp -Value '2026-12-25T00:00:00Z' -ReferenceUtc $now -RequireFuture -MaxDaysAhead 14).Valid | Should -BeTrue
        (Test-IsoUtcTimestamp -Value '2024-02-29T12:00:00.123Z' -ReferenceUtc $now).Valid | Should -BeTrue
        (Test-IsoUtcTimestamp -Value '2026-02-30T00:00:00Z').Valid | Should -BeFalse
        (Test-IsoUtcTimestamp -Value '2026-12-25T00:00:00+00:00').Valid | Should -BeFalse
        (Test-IsoUtcTimestamp -Value '2026-12-23T00:00:00Z' -ReferenceUtc $now -RequireFuture).Valid | Should -BeFalse
        (Test-IsoUtcTimestamp -Value '2027-01-20T00:00:00Z' -ReferenceUtc $now -RequireFuture -MaxDaysAhead 14).Valid | Should -BeFalse
        $pastResume = Test-IsoUtcTimestamp -Value '2026-12-23T00:00:00Z' -ReferenceUtc $now
        $pastResume.Valid | Should -BeTrue
        $pastResume.IsOverdue | Should -BeTrue
    }
}

Describe '4. Path Safety, Hardened Directory/File ACLs, Repo Guard, and Masked Logger' {
    BeforeAll {
        $script:FsTemp = New-IsolatedTempDir -Prefix 'avdops-fs-'
    }
    AfterAll {
        Close-DeployLogger
        Clear-RunScopedMaskValues
        if (Test-Path -LiteralPath $script:FsTemp) {
            Remove-Item -LiteralPath $script:FsTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'rejects Windows reserved device names (incl. superscripts), ADS, trailing dots/spaces, UNC, and /dev/*' {
        $badPaths = @(
            '',
            '\\server\share\file.json',
            '\\.\NUL',
            '\\?\C:\temp\a.json',
            '/dev/null',
            '/proc/self/environ',
            (Join-Path $script:FsTemp 'CON'),
            (Join-Path $script:FsTemp 'CONIN$'),
            (Join-Path $script:FsTemp 'CONOUT$'),
            (Join-Path $script:FsTemp "COM`u{00B9}.txt"),
            (Join-Path $script:FsTemp "LPT`u{00B2}.json"),
            (Join-Path $script:FsTemp 'bad.'),
            (Join-Path $script:FsTemp 'bad '),
            (Join-Path $script:FsTemp 'file.txt:stream')
        )
        foreach ($bp in $badPaths) {
            { Assert-SafeLocalPath -Path $bp -Purpose 'TestPath' } | Should -Throw
        }
    }

    It 'detects OneDrive paths and git working trees (including symlink/junction dereference)' {
        $prevOd = $env:OneDriveCommercial
        try {
            $odDir = Join-Path $script:FsTemp 'od-test'
            $env:OneDriveCommercial = $odDir
            Test-IsOneDrivePath -Path (Join-Path $odDir 'runs/r1') | Should -BeTrue
            Test-IsOneDrivePath -Path (Join-Path $script:FsTemp 'plain-local') | Should -BeFalse
        }
        finally {
            $env:OneDriveCommercial = $prevOd
        }

        Test-IsInsideGitRepo -Path (Join-Path $script:RepoRoot 'nonexistent-subdir/out') | Should -BeTrue
        Test-IsInsideGitRepo -Path (Join-Path $script:FsTemp 'outside-repo') | Should -BeFalse

        # Symlink / junction into git repo should still be detected
        $linkPath = Join-Path $script:FsTemp 'repo-link'
        $linkCreated = $false
        try {
            New-Item -ItemType SymbolicLink -Path $linkPath -Target $script:RepoRoot -ErrorAction Stop | Out-Null
            $linkCreated = $true
        }
        catch {
            if ($IsWindows) {
                try {
                    New-Item -ItemType Junction -Path $linkPath -Target $script:RepoRoot -ErrorAction Stop | Out-Null
                    $linkCreated = $true
                }
                catch { }
            }
        }
        if ($linkCreated) {
            Test-IsInsideGitRepo -Path (Join-Path $linkPath 'sub') | Should -BeTrue
        }
    }

    It 'creates directories and files with cross-OS hardened permissions, sweeps stale staging dirs, and blocks reparse targets' {
        $hardDir = Join-Path $script:FsTemp 'hardened-run'
        [void](New-HardenedDirectory -Path $hardDir)
        $hardFile = Write-AtomicHardenedFile -Path (Join-Path $hardDir 'secret-free.json') -Content '{"ok":true}' -BaseDirectory $hardDir

        if ($IsWindows) {
            $acl = Get-Acl -LiteralPath $hardDir
            $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should -Be $currentSid
            $badSids = @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545')
            foreach ($r in $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
                if ($r.AccessControlType -eq 'Allow') {
                    $r.IdentityReference.Value | Should -Not -BeIn $badSids
                }
            }
        }
        else {
            $dMode = [System.IO.File]::GetUnixFileMode($hardDir)
            $fMode = [System.IO.File]::GetUnixFileMode($hardFile)
            ([int]$dMode -band 0x3F) | Should -Be 0
            ([int]$fMode -band 0x3F) | Should -Be 0
        }

        # Stale staging sweep
        $staleDir = Join-Path $hardDir '.staging-deadbeef'
        [void][System.IO.Directory]::CreateDirectory($staleDir)
        $staleTmp = Join-Path $hardDir '.tmp.abcdef01.staging'
        [System.IO.File]::WriteAllText($staleTmp, 'x')
        (Clear-StaleStagingDirs -OutputPath $hardDir) | Should -Be 2
        Test-Path -LiteralPath $staleDir | Should -BeFalse
        Test-Path -LiteralPath $staleTmp | Should -BeFalse

        # Symlink target write refusal when symlink creation is allowed
        $symTarget = Join-Path $hardDir 'real.txt'
        $symFile = Join-Path $hardDir 'sym.txt'
        [System.IO.File]::WriteAllText($symTarget, 'orig')
        $symMade = $false
        try {
            New-Item -ItemType SymbolicLink -Path $symFile -Target $symTarget -ErrorAction Stop | Out-Null
            $symMade = $true
        }
        catch { }
        if ($symMade) {
            { Write-AtomicHardenedFile -Path $symFile -Content 'overwrite' -BaseDirectory $hardDir } | Should -Throw '*symlink*'
        }

        # Junction/symlink parent bypass inside OutputPath is rejected by both New-HardenedDirectory and Write-AtomicHardenedFile
        $realSubTarget = Join-Path $script:FsTemp 'real-parent-target'
        [void][System.IO.Directory]::CreateDirectory($realSubTarget)
        $symParentDir = Join-Path $hardDir 'sym-parent'
        $parentLinkCreated = $false
        try {
            New-Item -ItemType SymbolicLink -Path $symParentDir -Target $realSubTarget -ErrorAction Stop | Out-Null
            $parentLinkCreated = $true
        }
        catch {
            if ($IsWindows) {
                try {
                    New-Item -ItemType Junction -Path $symParentDir -Target $realSubTarget -ErrorAction Stop | Out-Null
                    $parentLinkCreated = $true
                }
                catch { }
            }
        }
        if ($parentLinkCreated) {
            { New-HardenedDirectory -Path (Join-Path $symParentDir 'nested') } | Should -Throw '*reparse*'
            { Write-AtomicHardenedFile -Path (Join-Path $symParentDir 'nested.json') -Content '{}' -BaseDirectory $hardDir } | Should -Throw '*reparse*'
        }
    }

    It 'masks JWTs, SAS, AccountKeys, escaped JSON passwords, and exact usernames in write-through logger and refuses -Debug' {
        $logDir = Join-Path $script:FsTemp 'log-test'
        { Initialize-DeployLogger -OutputPath $logDir -DebugRequested } | Should -Throw '*-Debug*'

        $logPath = Initialize-DeployLogger -OutputPath $logDir
        Add-RunScopedMaskValue -Value 'avdadmin_exact'
        $sample = ('eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.sig123456 Bearer abcdefghijklmnopqrstuvwx https://s.blob.core.windows.net/c?sv=2022-11-02&sig=SecretSig99 ' + 'AccountKey=' + 'AbCdEf' + '1234567890==' + ' \"password\":\"EscapedSecret1!\" user=avdadmin_exact')
        Write-DeployLog -Stage 'test' -Message $sample
        Close-DeployLogger

        $logged = [System.IO.File]::ReadAllText($logPath)
        $logged | Should -Not -Match 'eyJhbGci'
        $logged | Should -Not -Match 'abcdefghijklmnopqrstuvwx'
        $logged | Should -Not -Match 'SecretSig99'
        $logged | Should -Not -Match 'AbCdEf1234567890'
        $logged | Should -Not -Match 'EscapedSecret1'
        $logged | Should -Not -Match 'avdadmin_exact'
    }
}

Describe '5. Key Vault Secret Lookup, Template Assertions, and Inert Parameters' {
    BeforeAll {
        $script:KvTemp = New-IsolatedTempDir -Prefix 'avdops-kv-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:KvTemp) {
            Remove-Item -LiteralPath $script:KvTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'builds inert parameters files, maps NVA/subnet/tags, and blocks ARM expressions and secrets' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $stageDir = Join-Path $script:KvTemp 'stage-params'
        [void](New-HardenedDirectory -Path $stageDir)

        $stdParamPath = New-InertParametersFile -Stage 'standard' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $stdParams = Read-DeployJsonSafe -Path $stdParamPath
        $stdParams['parameters']['virtualMachineSubnetResourceId']['value'] | Should -Be $cfg['existingSubnetResourceId']
        $stdParams['parameters']['tags']['value'].Contains('Microsoft.Resources/resourceGroups') | Should -BeTrue
        $stdParams['parameters'].Contains('virtualMachineAdminPassword') | Should -BeFalse

        $cfg['defaultRouting'] = 'nva'
        $cfg['nvaIpAddress'] = '10.0.0.4'
        $netParamPath = New-InertParametersFile -Stage 'networking' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $netParams = Read-DeployJsonSafe -Path $netParamPath
        $netParams['parameters']['defaultRouting']['value'] | Should -Be 'nva'
        $netParams['parameters']['nvaIpAddress']['value'] | Should -Be '10.0.0.4'
        $netParams['parameters']['tags']['value']['avdops-lab-run'] | Should -Be $cfg['labRunId']

        # Rejects ARM expression preceded by Unicode em-space whitespace
        $badExprCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $badExprCfg['appGroupSecurityGroups'] = @("`u{2003}[concat('a','b')]")
        { New-InertParametersFile -Stage 'poc' -Config $badExprCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*ARM expression*'

        # Chained Step 3 subnetResourceIds[0] -> virtualMachineSubnetResourceId, and fail-closed when missing
        $noSubnetCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $noSubnetCfg.Remove('existingSubnetResourceId') | Out-Null
        { New-InertParametersFile -Stage 'standard' -Config $noSubnetCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*virtualMachineSubnetResourceId*'
        { New-InertParametersFile -Stage 'automated' -Config $noSubnetCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*virtualMachineSubnetResourceId*'

        $chainedSnet = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-chained"
        $chainedPath = New-InertParametersFile -Stage 'standard' -Config $noSubnetCfg -StagingDirectory $stageDir -ChainedOutputs @{ subnetResourceIds = @($chainedSnet) } -RepoRoot $script:RepoRoot
        (Read-DeployJsonSafe -Path $chainedPath)['parameters']['virtualMachineSubnetResourceId']['value'] | Should -Be $chainedSnet
    }

    It 'validates template secureString parameter types and Key Vault allowlist, sub/tenant, and expiry' {
        $tplJson = @{
            parameters = @{
                virtualMachineAdminUserName = @{ type = 'secureString' }
                virtualMachineAdminPassword = @{ type = 'secureString' }
                identifier                  = @{ type = 'string' }
            }
        }
        (Assert-TemplateSecureStringParam -TemplateJson $tplJson -ParameterName 'virtualMachineAdminPassword') | Should -BeTrue
        { Assert-TemplateSecureStringParam -TemplateJson $tplJson -ParameterName 'identifier' } | Should -Throw '*secureString*'

        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $ctx = New-MockAzContext
        $now = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $secVal = [System.Security.SecureString]::new()
        'P@ss!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        $script:MockVaultSub = $script:SubId
        $script:MockVaultTenant = $script:TenantId
        $script:MockSecretEnabled = $true
        $script:MockSecretExpires = $now.AddDays(30)
        $script:MockSecretNotBefore = $now.AddDays(-1)

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            [pscustomobject]@{
                VaultName  = 'kv-lab-01'
                ResourceId = "/subscriptions/$($script:MockVaultSub)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"
                TenantId   = $script:MockVaultTenant
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{
                SecretValue = $secVal
                Version     = 'v1'
                Attributes  = [pscustomobject]@{
                    Enabled   = $script:MockSecretEnabled
                    NotBefore = $script:MockSecretNotBefore
                    Expires   = $script:MockSecretExpires
                }
            }
        }

        InModuleScope FederalAvdDeploy -Parameters @{
            Cfg = $cfg
            Tpl = $tplJson
            Ctx = $ctx
            Now = $now
        } {
            # Unapproved vault fails in -Unattended
            { Get-SecretParametersForStage -Stage 'poc' -Config $Cfg -TemplateJson $Tpl -PinnedContext $Ctx -UseKeyVaultLookup -ApprovedKeyVaults @('other-kv') -Unattended -NowUtc $Now } | Should -Throw '*ApprovedKeyVaults*'

            # Valid vault & active secret succeeds
            $out = Get-SecretParametersForStage -Stage 'poc' -Config $Cfg -TemplateJson $Tpl -PinnedContext $Ctx -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -NowUtc $Now
            $out['virtualMachineAdminUserName'] | Should -BeOfType [System.Security.SecureString]
            $out['virtualMachineAdminPassword'] | Should -BeOfType [System.Security.SecureString]
        }

        # Expired secret fails
        $script:MockSecretExpires = $now.AddMinutes(-5)
        InModuleScope FederalAvdDeploy -Parameters @{ Cfg = $cfg; Tpl = $tplJson; Ctx = $ctx; Now = $now } {
            { Get-SecretParametersForStage -Stage 'poc' -Config $Cfg -TemplateJson $Tpl -PinnedContext $Ctx -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -NowUtc $Now } | Should -Throw '*expired*'
        }

        # Disabled secret fails
        $script:MockSecretExpires = $now.AddDays(30)
        $script:MockSecretEnabled = $false
        InModuleScope FederalAvdDeploy -Parameters @{ Cfg = $cfg; Tpl = $tplJson; Ctx = $ctx; Now = $now } {
            { Get-SecretParametersForStage -Stage 'poc' -Config $Cfg -TemplateJson $Tpl -PinnedContext $Ctx -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -NowUtc $Now } | Should -Throw '*disabled*'
        }

        # Foreign subscription vault fails
        $script:MockSecretEnabled = $true
        $script:MockVaultSub = $script:ForeignSubId
        InModuleScope FederalAvdDeploy -Parameters @{ Cfg = $cfg; Tpl = $tplJson; Ctx = $ctx; Now = $now } {
            { Get-SecretParametersForStage -Stage 'poc' -Config $Cfg -TemplateJson $Tpl -PinnedContext $Ctx -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -NowUtc $Now } | Should -Throw '*approvedSubscriptions*'
        }
    }
}

Describe '6. Step 2 Preflight, Live Pricing, Written Cost Estimate v2, and Spend Gate' {
    BeforeAll {
        $script:PfTemp = New-IsolatedTempDir -Prefix 'avdops-pf-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:PfTemp) {
            Remove-Item -LiteralPath $script:PfTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'verifies out-of-band isLab marker via subscription tag or hardened local allowlist and fails closed in -Unattended' {
        $ctx = New-MockAzContext
        $allowFile = Join-Path $script:PfTemp 'lab-dir/lab-subscriptions.json'
        $nonExistAllow = Join-Path $script:PfTemp 'missing/lab-subscriptions.json'

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 404; Content = '' } }

        { Test-IsLabSubscription -SubscriptionId $script:SubId -PinnedContext $ctx -LabSubscriptionsPath $nonExistAllow -Unattended } | Should -Throw '*Out-of-band isLab marker*'

        [void](Write-AtomicHardenedFile -Path $allowFile -Content (@{ subscriptions = @($script:SubId) } | ConvertTo-Json))
        $localOk = Test-IsLabSubscription -SubscriptionId $script:SubId -PinnedContext $ctx -LabSubscriptionsPath $allowFile -Unattended
        $localOk.Verified | Should -BeTrue
        $localOk.Source | Should -Be 'local-allowlist'

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription {
            [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } }
        }
        $tagOk = Test-IsLabSubscription -SubscriptionId $script:SubId -PinnedContext $ctx -LabSubscriptionsPath $nonExistAllow -Unattended
        $tagOk.Verified | Should -BeTrue
        $tagOk.Source | Should -Be 'subscription-tag'
    }

    It 'runs complete Step 2 preflight checks (RP registration, VM vCPU quota, Owner warning, SKU restrictions, deleted vaults)' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $ctx = New-MockAzContext
        $ctxMap = @{ $script:SubId = $ctx }
        $nonExistAllow = Join-Path $script:PfTemp 'no-lab/lab-subscriptions.json'

        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @([pscustomobject]@{ RoleDefinitionName = 'Owner'; Scope = "/subscriptions/$($script:SubId)" }) }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 2; Limit = 20 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }

        $pfPass = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfPass.Passed | Should -BeTrue
        ($pfPass.Warnings -join "`n") | Should -Match 'Owner'

        # Unregistered RP fails when storageBackend='anf' and Microsoft.NetApp is missing
        $anfRpCfg = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 10)
        $anfRpCfg['storageBackend'] = 'anf'
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { @($allRps | Where-Object { $_.ProviderNamespace -ne 'Microsoft.NetApp' }) }
        $pfFailRp = Test-DeployPreflight -Config $anfRpCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFailRp.Passed | Should -BeFalse
        ($pfFailRp.Errors -join "`n") | Should -Match 'Microsoft\.NetApp'

        # Insufficient vCPU quota fails
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 19; Limit = 20 }) }
        $pfFailQuota = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFailQuota.Passed | Should -BeFalse
        ($pfFailQuota.Errors -join "`n") | Should -Match 'Total Regional vCPUs'

        # Per-family vCPU quota failure (when Total Regional vCPUs is sufficient)
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 100 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDAdsv5Family'; LocalizedValue = 'Standard DADSv5 Family vCPUs' }; CurrentValue = 2; Limit = 4 }
            )
        }
        $pfFailFamily = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFailFamily.Passed | Should -BeFalse
        ($pfFailFamily.Errors -join "`n") | Should -Match 'family vCPU quota'

        # Subnet CIDR minimums (/26 Bastion, /27 Gateway, /28 ANF)
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 100 }) }
        $cidrCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cidrCfg['existingVnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1"
        $cidrCfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/GatewaySubnet"
        $cidrCfg['storageBackend'] = 'anf'
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId } }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Subnets = @(
                    [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/AzureBastionSubnet"; Name = 'AzureBastionSubnet'; AddressPrefix = '10.0.1.0/27'; IpConfigurations = @(); Delegations = @() },
                    [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/GatewaySubnet"; Name = 'GatewaySubnet'; AddressPrefix = '10.0.2.0/28'; IpConfigurations = @(); Delegations = @() },
                    [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-anf"; Name = 'snet-anf'; AddressPrefix = '10.0.3.0/29'; IpConfigurations = @(); Delegations = @([pscustomobject]@{ ServiceName = 'Microsoft.NetApp/volumes' }) }
                )
            }
        }
        $pfFailCidr = Test-DeployPreflight -Config $cidrCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFailCidr.Passed | Should -BeFalse
        ($pfFailCidr.Errors -join "`n") | Should -Match '/26 minimum for Azure Bastion'
        ($pfFailCidr.Errors -join "`n") | Should -Match '/27 minimum for VPN/ER Gateway'
        ($pfFailCidr.Errors -join "`n") | Should -Match '/28 minimum for ANF'
    }

    It 'gates optional RPs from resolved config defaults and matches RP namespaces case-insensitively' {
        $ctx = New-MockAzContext
        $ctxMap = @{ $script:SubId = $ctx }
        $nonExistAllow = Join-Path $script:PfTemp 'no-lab/lab-subscriptions.json'

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }

        $coreRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.ManagedIdentity', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        # Case-insensitive RP matching: lowercase microsoft.insights -> registered passes when monitoring is enabled
        $pocMonCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $pocMonCfg['path'] = 'poc'
        $pocMonCfg['deployNetworking'] = $false
        $pocMonCfg['deploySharedServices'] = $false
        $pocMonCfg['enableMonitoring'] = $true
        $pocMonCfg.Remove('storageBackend') | Out-Null
        $pocMonCfg.Remove('usageAssumptions') | Out-Null
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider {
            $coreRps + @(
                [pscustomobject]@{ ProviderNamespace = 'Microsoft.OperationalInsights'; RegistrationState = 'Registered' },
                [pscustomobject]@{ ProviderNamespace = 'microsoft.insights'; RegistrationState = 'registered' }
            )
        }
        $pfCase = Test-DeployPreflight -Config $pocMonCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfCase.Passed | Should -BeTrue

        # PoC with storageBackend != 'anf' (both omitted and 'azureFiles'), enableMonitoring=$false, and no backup passes with ONLY the 7 core RPs
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $coreRps }
        foreach ($backend in @($null, 'azureFiles')) {
            $pocNonAnf = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $pocNonAnf['path'] = 'poc'
            $pocNonAnf['deployNetworking'] = $false
            $pocNonAnf['deploySharedServices'] = $false
            $pocNonAnf['deployFSLogixStorage'] = $true
            $pocNonAnf['enableMonitoring'] = $false
            $pocNonAnf.Remove('usageAssumptions') | Out-Null
            if ($null -eq $backend) { $pocNonAnf.Remove('storageBackend') | Out-Null }
            else { $pocNonAnf['storageBackend'] = $backend }

            $pfNonAnf = Test-DeployPreflight -Config $pocNonAnf -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
            $pfNonAnf.Passed | Should -BeTrue
        }

        # PoC with storageBackend == 'anf' fails when Microsoft.NetApp is missing or unregistered, and passes when Registered
        $pocAnf = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $pocAnf['path'] = 'poc'
        $pocAnf['deployNetworking'] = $false
        $pocAnf['deploySharedServices'] = $false
        $pocAnf['deployFSLogixStorage'] = $true
        $pocAnf['storageBackend'] = 'anf'
        $pocAnf['enableMonitoring'] = $false
        $pocAnf.Remove('usageAssumptions') | Out-Null

        $pfAnfMissing = Test-DeployPreflight -Config $pocAnf -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfAnfMissing.Passed | Should -BeFalse
        ($pfAnfMissing.Errors -join "`n") | Should -Match 'Microsoft\.NetApp'

        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider {
            $coreRps + @([pscustomobject]@{ ProviderNamespace = 'Microsoft.NetApp'; RegistrationState = 'Unregistered' })
        }
        $pfAnfUnreg = Test-DeployPreflight -Config $pocAnf -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfAnfUnreg.Passed | Should -BeFalse
        ($pfAnfUnreg.Errors -join "`n") | Should -Match 'Microsoft\.NetApp.*Unregistered'

        # L5: Duplicate provider rows where Registered precedes NotRegistered must still pass
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider {
            $coreRps + @(
                [pscustomobject]@{ ProviderNamespace = 'Microsoft.NetApp'; RegistrationState = 'Registered' },
                [pscustomobject]@{ ProviderNamespace = 'Microsoft.NetApp'; RegistrationState = 'NotRegistered' }
            )
        }
        $pfDupRp = Test-DeployPreflight -Config $pocAnf -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfDupRp.Passed | Should -BeTrue

        # M5: Explicit $null enableMonitoring on standard must fall back to defaultEnableMonitoring=$true
        $stdNullMon = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $stdNullMon['path'] = 'standard'
        $stdNullMon['enableMonitoring'] = $null
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $coreRps }
        $pfNullMon = Test-DeployPreflight -Config $stdNullMon -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfNullMon.Passed | Should -BeFalse
        ($pfNullMon.Errors -join "`n") | Should -Match 'Microsoft\.OperationalInsights'
        ($pfNullMon.Errors -join "`n") | Should -Match 'Microsoft\.Insights'

        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider {
            $coreRps + @([pscustomobject]@{ ProviderNamespace = 'Microsoft.NetApp'; RegistrationState = 'Registered' })
        }
        $pfAnfOk = Test-DeployPreflight -Config $pocAnf -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfAnfOk.Passed | Should -BeTrue
    }

    It 'checks Storage Account quota for both live Az.Storage string Name and nested Name.Value objects' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg.Remove('storageBackend') | Out-Null
        $cfg.Remove('usageAssumptions') | Out-Null
        $ctx = New-MockAzContext
        $ctxMap = @{ $script:SubId = $ctx }
        $nonExistAllow = Join-Path $script:PfTemp 'no-lab/lab-subscriptions.json'

        $coreRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.ManagedIdentity', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $coreRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }

        # Live Az.Storage PSUsage.Name is System.String under limit
        Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage {
            @([pscustomobject]@{ Name = 'StorageAccounts'; CurrentValue = 0; Limit = 250 })
        }
        $pfOk = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfOk.Passed | Should -BeTrue
        ($pfOk.Warnings -join "`n") | Should -Not -Match 'Storage quota check skipped'

        # Live Az.Storage PSUsage.Name is System.String at limit
        Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage {
            @([pscustomobject]@{ Name = 'StorageAccounts'; CurrentValue = 250; Limit = 250 })
        }
        $pfFullStr = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFullStr.Passed | Should -BeFalse
        ($pfFullStr.Errors -join "`n") | Should -Match 'Insufficient Storage Account quota'

        # Nested Name.Value mock shape at limit
        Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'StorageAccounts' }; CurrentValue = 250; Limit = 250 })
        }
        $pfFullObj = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFullObj.Passed | Should -BeFalse
        ($pfFullObj.Errors -join "`n") | Should -Match 'Insufficient Storage Account quota'
    }

    It 'enforces PR-0a.3 generation-exact VM family matching, Managed HSM usages+404 fallback, gated ANF, Bastion/GW/DDoS/RSV/BV/LA quotas, and OwnershipBaseline' {
        $ctx = New-MockAzContext
        $ctxMap = @{ $script:SubId = $ctx }
        $nonExistAllow = Join-Path $script:PfTemp 'no-lab/lab-subscriptions.json'

        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkUsage { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }

        # 1. VM family v4/v5/v6 generation-exact matching (Standard_D4ads_v5 ignores exhausted v4/v6; Standard_D2as_v6 matches only dasv6; Standard_B2s matches bs not bsv2)
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2as_v6'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2s'; Restrictions = @() }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 100 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDAdsv4Family'; LocalizedValue = 'Standard DADSv4 Family vCPUs' }; CurrentValue = 100; Limit = 100 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDAdsv5Family'; LocalizedValue = 'Standard DADSv5 Family vCPUs' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDAdsv6Family'; LocalizedValue = 'Standard DADSv6 Family vCPUs' }; CurrentValue = 100; Limit = 100 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDAsv6Family'; LocalizedValue = 'Standard DASv6 Family vCPUs' }; CurrentValue = 9; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBsv2Family'; LocalizedValue = 'Standard BSv2 Family vCPUs' }; CurrentValue = 100; Limit = 100 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBSFamily'; LocalizedValue = 'Standard BS Family vCPUs' }; CurrentValue = 0; Limit = 10 },
                # Legacy Get-AzVMUsage HSM entry must be ignored in favor of Microsoft.KeyVault/locations/<loc>/usages
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'managedHsm'; LocalizedValue = 'Managed HSM' }; CurrentValue = 99; Limit = 5 }
            )
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }

        $v5Cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $v5Cfg['virtualMachineSize'] = 'Standard_D4ads_v5'
        $v5Cfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $pfV5 = Test-DeployPreflight -Config $v5Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfV5.Passed | Should -BeTrue
        ($pfV5.Warnings -join "`n") | Should -Match 'Managed HSM quota check unverified'

        $v6Cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $v6Cfg['virtualMachineSize'] = 'Standard_D2as_v6'
        $pfV6 = Test-DeployPreflight -Config $v6Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfV6.Passed | Should -BeFalse
        ($pfV6.Errors -join "`n") | Should -Match 'standardDAsv6Family'

        $b2sCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $b2sCfg['virtualMachineSize'] = 'Standard_B2s'
        $pfB2s = Test-DeployPreflight -Config $b2sCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfB2s.Passed | Should -BeTrue

        # 2. Managed HSM quota via Microsoft.KeyVault/locations/<loc>/usages (exceeded -> fail; 404 -> active+deleted vs limit 5)
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Path -match 'Microsoft\.KeyVault/locations/[^/]+/usages') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content    = '{"value":[{"name":{"value":"managedHsms","localizedValue":"Managed HSMs"},"currentValue":5,"limit":5}]}'
                }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $pfHsmFull = Test-DeployPreflight -Config $v5Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfHsmFull.Passed | Should -BeFalse
        ($pfHsmFull.Errors -join "`n") | Should -Match 'Insufficient Managed HSM regional instance quota'

        # 404 fallback: 3 active + 2 deleted = 5 (+1 needed = 6 > 5) -> fail closed
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Path -match 'Microsoft\.KeyVault/locations/[^/]+/usages') {
                return [pscustomobject]@{ StatusCode = 404; Content = '' }
            }
            if ($Path -match 'Microsoft\.KeyVault/managedHSMs') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content    = '{"value":[{"name":"h1","location":"eastus2"},{"name":"h2","location":"eastus2"},{"name":"h3","location":"eastus2"}]}'
                }
            }
            if ($Path -match 'deletedManagedHSMs') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content    = '{"value":[{"name":"d1"},{"name":"d2"}]}'
                }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $pfHsmFbFail = Test-DeployPreflight -Config $v5Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfHsmFbFail.Passed | Should -BeFalse
        ($pfHsmFbFail.Errors -join "`n") | Should -Match 'active=3.*soft-deleted=2.*limit=5'

        # 404 fallback: 1 active + 1 deleted = 2 (+1 <= 5) -> pass with warning
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Path -match 'Microsoft\.KeyVault/locations/[^/]+/usages') {
                return [pscustomobject]@{ StatusCode = 404; Content = '' }
            }
            if ($Path -match 'Microsoft\.KeyVault/managedHSMs') {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":"h1","location":"eastus2"}]}' }
            }
            if ($Path -match 'deletedManagedHSMs') {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":"d1"}]}' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $pfHsmFbPass = Test-DeployPreflight -Config $v5Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfHsmFbPass.Passed | Should -BeTrue
        ($pfHsmFbPass.Warnings -join "`n") | Should -Match 'verified fallback active=1 \+ soft-deleted=1'

        # Usages HTTP 200 with headroom (4 + 1 <= 5) passes without unverified warning
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Path -match 'Microsoft\.KeyVault/locations/[^/]+/usages') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content    = '{"value":[{"name":{"value":"managedHsms","localizedValue":"Managed HSMs"},"currentValue":4,"limit":5}]}'
                }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $pfHsmOk = Test-DeployPreflight -Config $v5Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfHsmOk.Passed | Should -BeTrue
        ($pfHsmOk.Warnings -join "`n") | Should -Not -Match 'Managed HSM quota check unverified'

        # 404 fallback when managedHSMs list returns 500 degrades to unverified warning cleanly
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Path -match 'Microsoft\.KeyVault/locations/[^/]+/usages') { return [pscustomobject]@{ StatusCode = 404; Content = '' } }
            if ($Path -match 'Microsoft\.KeyVault/managedHSMs') { return [pscustomobject]@{ StatusCode = 500; Content = '' } }
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $pfHsmFbErr = Test-DeployPreflight -Config $v5Cfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfHsmFbErr.Passed | Should -BeTrue
        ($pfHsmFbErr.Warnings -join "`n") | Should -Match 'Managed HSM quota check unverified'

        # 3. ANF quota check strictly gated on deployFSLogixStorage && storageBackend=='anf'; Bastion/GW/DDoS/RSV/BV/LA exceeded fail closed
        $script:SeenUsagePaths = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            $script:SeenUsagePaths.Add($Path)
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $nonAnfCheckCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $nonAnfCheckCfg['deployFSLogixStorage'] = $true
        $nonAnfCheckCfg['storageBackend'] = 'azureFiles'
        $nonAnfCheckCfg['enableMonitoring'] = $true
        $nonAnfCheckCfg['deployDDoSNetworkProtection'] = $true
        $nonAnfCheckCfg['virtualNetworkGatewayOnHub'] = $true
        $nonAnfCheckCfg['usageAssumptions'] = @{ bastionCount = 1 }
        $pfWarnAll = Test-DeployPreflight -Config $nonAnfCheckCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfWarnAll.Passed | Should -BeTrue
        @($script:SeenUsagePaths | Where-Object { $_ -match 'Microsoft\.NetApp' }).Count | Should -Be 0
        ($pfWarnAll.Warnings -join "`n") | Should -Match 'Azure Bastion quota check unverified'
        ($pfWarnAll.Warnings -join "`n") | Should -Match 'VPN/ExpressRoute Gateway quota check unverified'
        ($pfWarnAll.Warnings -join "`n") | Should -Match 'DDoS Protection Plan quota check unverified'
        ($pfWarnAll.Warnings -join "`n") | Should -Match 'Recovery Services Vault quota check unverified'
        ($pfWarnAll.Warnings -join "`n") | Should -Match 'Backup Vault quota check unverified'
        ($pfWarnAll.Warnings -join "`n") | Should -Match 'Log Analytics workspace quota check unverified'

        # deployFSLogixStorage=false with storageBackend='anf' also skips Microsoft.NetApp quota query
        $script:SeenUsagePaths.Clear()
        $fsOffAnfCfg = Read-DeployJsonSafe -RawText ($nonAnfCheckCfg | ConvertTo-Json -Depth 10)
        $fsOffAnfCfg['deployFSLogixStorage'] = $false
        $fsOffAnfCfg['storageBackend'] = 'anf'
        $pfFsOffAnf = Test-DeployPreflight -Config $fsOffAnfCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfFsOffAnf.Passed | Should -BeTrue
        @($script:SeenUsagePaths | Where-Object { $_ -match 'Microsoft\.NetApp' }).Count | Should -Be 0

        # Fail closed when Bastion, GW, DDoS, ANF, RSV, BV, and LA usages exceed limit
        $allQuotaCfg = Read-DeployJsonSafe -RawText ($nonAnfCheckCfg | ConvertTo-Json -Depth 10)
        $allQuotaCfg['storageBackend'] = 'anf'
        $allQuotaCfg['usageAssumptions'] = @{ bastionCount = 1; anfCapacityPoolTiB = 4 }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'BastionHosts' }; CurrentValue = 1; Limit = 1 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'VirtualNetworkGateways' }; CurrentValue = 1; Limit = 1 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'DdosProtectionPlans' }; CurrentValue = 1; Limit = 1 }
            )
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Path -match 'Microsoft\.NetApp/locations/[^/]+/usages') {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":{"value":"totalTiBsPerSubscription"},"currentValue":22,"limit":25}]}' }
            }
            if ($Path -match 'Microsoft\.RecoveryServices/locations/[^/]+/usages') {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":{"value":"vaults"},"currentValue":500,"limit":500}]}' }
            }
            if ($Path -match 'Microsoft\.DataProtection/locations/[^/]+/usages') {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":{"value":"backupVaults"},"currentValue":200,"limit":200}]}' }
            }
            if ($Path -match 'Microsoft\.OperationalInsights/locations/[^/]+/usages') {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":{"value":"workspaces"},"currentValue":1000,"limit":1000}]}' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        $preRes = "/subscriptions/$($script:SubId)/resourceGroups/rg-pre/providers/Microsoft.Storage/storageAccounts/stpre01"
        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            if ($ResourceType -eq 'Microsoft.Storage/storageAccounts') {
                return @([pscustomobject]@{ ResourceId = $preRes; Tags = @{} })
            }
            return @()
        }
        $pfExceeded = Test-DeployPreflight -Config $allQuotaCfg -PinnedContexts $ctxMap -LabSubscriptionsPath $nonExistAllow -Unattended -RepoRoot $script:RepoRoot
        $pfExceeded.Passed | Should -BeFalse
        $errJoined = $pfExceeded.Errors -join "`n"
        $errJoined | Should -Match 'Insufficient Azure Bastion quota'
        $errJoined | Should -Match 'Insufficient VPN/ExpressRoute Gateway quota'
        $errJoined | Should -Match 'Insufficient DDoS Protection Plan quota'
        $errJoined | Should -Match 'Insufficient ANF capacity quota'
        $errJoined | Should -Match 'Insufficient Recovery Services Vault quota'
        $errJoined | Should -Match 'Insufficient Backup Vault quota'
        $errJoined | Should -Match 'Insufficient Log Analytics workspace quota'
        $pfExceeded.OwnershipBaseline['preExistingResourceIds'] | Should -Contain $preRes
    }

    It 'queries live pricing with documented filter/NextPageLink, accepts tierMinimumUnits=0, and falls back atomically on errors' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['usageAssumptions'] = @{}
        $now = [DateTimeOffset]::UtcNow

        $capturedUrls = [System.Collections.Generic.List[string]]::new()
        $requesterOk = {
            param($url, $handler)
            $capturedUrls.Add($url)
            if ($url -notmatch '\$skip=') {
                $next = $url + '&$skip=1'
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{ Items = @(); NextPageLink = $next } | ConvertTo-Json -Depth 5)
                }
            }
            $decoded = [Uri]::UnescapeDataString($url)
            $unit = if ($decoded -match "P10 LRS") { '1/Month' } elseif ($decoded -match "Data Processed|Transfer Out|Data Emitted") { '1 GB' } elseif ($decoded -match "Private Queries") { '1M' } elseif ($decoded -match "Private Zone|Protected Instance") { '1/Month' } else { '1 Hour' }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items = @(
                        @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.21; unitOfMeasure = $unit; tierMinimumUnits = 0 }
                    )
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }

        $liveRes = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $now -HttpRequester $requesterOk -RepoRoot $script:RepoRoot
        $liveRes.UsedLive | Should -BeTrue
        $liveRes.PriceSource | Should -Be 'azure-retail-prices-live'
        $liveRes.Items['vm:Standard_D4ads_v5']['retailPrice'] | Should -Be 0.21D
        $capturedUrls[0] | Should -Match "api-version=2023-01-01-preview"
        $capturedUrls[0] | Should -Match "currencyCode='USD'"
        $capturedUrls[0] | Should -Match "meterRegion='primary'"

        # Untrusted NextPageLink triggers atomic fallback to snapshot
        $requesterBadNext = {
            param($url, $handler)
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.21; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 })
                    NextPageLink = 'https://evil.example/api/retail/prices?api-version=2023-01-01-preview'
                } | ConvertTo-Json -Depth 5)
            }
        }
        $fbRes = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $now -HttpRequester $requesterBadNext -RepoRoot $script:RepoRoot
        $fbRes.UsedLive | Should -BeFalse
        $fbRes.FallbackReason | Should -Match 'NextPageLink'

        # Cached live price TTL honored within 60 min and expires after 60 min
        $freshCache = [ordered]@{
            pricedAtUtc = $now.AddMinutes(-30).ToString('yyyy-MM-ddTHH:mm:ssZ')
            apiVersion  = '2023-01-01-preview'
            items       = @(@{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vm:Standard_D4ads_v5'; unit = '1 Hour'; retailPrice = 0.19 })
        }
        $cacheHit = Get-DeployPrices -Config $cfg -CachedLivePrices $freshCache -NowUtc $now -RepoRoot $script:RepoRoot
        $cacheHit.PriceSource | Should -Be 'cached-live-prices'
        $cacheHit.Items['vm:Standard_D4ads_v5']['retailPrice'] | Should -Be 0.19D

        $expiredCache = [ordered]@{
            pricedAtUtc = $now.AddMinutes(-90).ToString('yyyy-MM-ddTHH:mm:ssZ')
            apiVersion  = '2023-01-01-preview'
            items       = @(@{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vm:Standard_D4ads_v5'; unit = '1 Hour'; retailPrice = 0.19 })
        }
        $cacheMiss = Get-DeployPrices -Config $cfg -CachedLivePrices $expiredCache -NowUtc $now -RepoRoot $script:RepoRoot
        $cacheMiss.UsedLive | Should -BeFalse

        # 429 Retry-After retry succeeds on second attempt; >524288-byte body triggers atomic fallback
        $script:Retry429Attempts = 0
        $requester429 = {
            param($url, $handler)
            $script:Retry429Attempts++
            if ($script:Retry429Attempts -eq 1) {
                return [pscustomobject]@{ StatusCode = 429; RetryAfterSeconds = 0; Body = '' }
            }
            $decoded = [Uri]::UnescapeDataString($url)
            $unit = if ($decoded -match "P10 LRS|Private Zone|Protected Instance") { '1/Month' } elseif ($decoded -match "Private Queries") { '1M' } elseif ($decoded -match "Data Processed|Transfer Out|Data Emitted") { '1 GB' } else { '1 Hour' }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.22; unitOfMeasure = $unit; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }
        $res429 = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $now -HttpRequester $requester429 -RepoRoot $script:RepoRoot
        $res429.UsedLive | Should -BeTrue
        $script:Retry429Attempts | Should -BeGreaterOrEqual 2

        $oversizedBody = '{"Items":[{"note":"' + ('x' * 524300) + '"}]}'
        $requesterOversized = {
            param($url, $handler)
            return [pscustomobject]@{ StatusCode = 200; Body = $oversizedBody }
        }
        $resOver = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $now -HttpRequester $requesterOversized -RepoRoot $script:RepoRoot
        $resOver.UsedLive | Should -BeFalse
        $resOver.FallbackReason | Should -Match '524288'

        # Graduated tierMinimumUnits calculation for usage meter (privateEndpoint:DataProcessed)
        $gradCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $gradCfg['path'] = 'poc'
        $gradCfg['deployNetworking'] = $false
        $gradCfg['deploySharedServices'] = $false
        $gradCfg['deployFSLogixStorage'] = $false
        $gradCfg['enableMonitoring'] = $false
        $gradCfg['usageAssumptions'] = @{ privateEndpointDataProcessedGb = 20 }
        $requesterGrad = {
            param($url, $handler)
            $decoded = [Uri]::UnescapeDataString($url)
            if ($url -match 'Ingress') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.10; unitOfMeasure = '1 GB'; tierMinimumUnits = 0 },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.05; unitOfMeasure = '1 GB'; tierMinimumUnits = 10 }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            $unit = if ($decoded -match "P10 LRS") { '1/Month' } elseif ($decoded -match "Data Processed|Transfer Out|Data Emitted") { '1 GB' } else { '1 Hour' }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.21; unitOfMeasure = $unit; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }
        $resGrad = Get-DeployPrices -Config $gradCfg -LivePricing -NowUtc $now -HttpRequester $requesterGrad -RepoRoot $script:RepoRoot
        $resGrad.UsedLive | Should -BeTrue
        $resGrad.Items['privateEndpoint:DataProcessed']['retailPrice'] | Should -Be 0.075D

        # Snapshot resolves Standard_D2as_v6 in centralus
        $v6Cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $v6Cfg['path'] = 'poc'
        $v6Cfg['location'] = 'centralus'
        $v6Cfg['virtualMachineSize'] = 'Standard_D2as_v6'
        $v6Cfg['deployFSLogixStorage'] = $false
        $v6Cfg['enableMonitoring'] = $true
        $snapV6 = Get-DeployPrices -Config $v6Cfg -NowUtc $now -RepoRoot $script:RepoRoot
        $snapV6.Items['vm:Standard_D2as_v6']['retailPrice'] | Should -Be 0.103D

        # Dynamic live pricing resolves unlisted v6 SKU and disambiguates Spot/Low Priority/Linux/Windows
        $dynCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $dynCfg['path'] = 'poc'
        $dynCfg['location'] = 'centralus'
        $dynCfg['virtualMachineSize'] = 'Standard_D2s_v6'
        $dynCfg['deployFSLogixStorage'] = $false
        $dynCfg['enableMonitoring'] = $false
        $requesterDyn = {
            param($url, $handler)
            if ($url -match 'Standard_D2s_v6') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.02; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'D2s v6 Spot'; meterName = 'D2s v6 Spot'; productName = 'Virtual Machines Dsv6 Series Windows' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.07; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'D2s v6 Low Priority'; meterName = 'D2s v6 Low Priority'; productName = 'Virtual Machines Dsv6 Series Windows' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.096; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'D2s v6'; meterName = 'D2s v6'; productName = 'Virtual Machines Dsv6 Series' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.188; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'D2s v6'; meterName = 'D2s v6'; productName = 'Virtual Machines Dsv6 Series Windows' }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            $decoded = [Uri]::UnescapeDataString($url)
            $unit = if ($decoded -match "P10 LRS|Private Zone|Protected Instance") { '1/Month' } elseif ($decoded -match "Private Queries") { '1M' } elseif ($decoded -match "Data Processed|Transfer Out|Data Emitted") { '1 GB' } else { '1 Hour' }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.045; unitOfMeasure = $unit; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }
        $resDyn = Get-DeployPrices -Config $dynCfg -LivePricing -NowUtc $now -HttpRequester $requesterDyn -RepoRoot $script:RepoRoot
        $resDyn.UsedLive | Should -BeTrue
        $resDyn.Items['vm:Standard_D2s_v6']['retailPrice'] | Should -Be 0.188D

        # PoC appGroupSecurityGroups guid:name converts to FederalAVD entraGroupType and redacts GUID
        $grpGuid = '33333333-3333-3333-3333-333333333333'
        $sgCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $sgCfg['path'] = 'poc'
        $sgCfg['location'] = 'centralus'
        $sgCfg['virtualMachineSize'] = 'Standard_D2as_v6'
        $sgCfg['appGroupSecurityGroups'] = @("${grpGuid}:AVD Users")
        $stageDir = Join-Path $TestDrive 'stage-entra-groups'
        [void](New-HardenedDirectory -Path $stageDir)
        $pocParamPath = New-InertParametersFile -Stage 'poc' -Config $sgCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $pocParams = Read-DeployJsonSafe -Path $pocParamPath
        $pocParams['parameters']['appGroupSecurityGroups']['value'].Count | Should -Be 1
        $pocParams['parameters']['appGroupSecurityGroups']['value'][0]['id'] | Should -Be $grpGuid
        $pocParams['parameters']['appGroupSecurityGroups']['value'][0]['name'] | Should -Be 'AVD Users'
        $redacted = ConvertTo-PublicRedactedText -Text ("group=${grpGuid}:AVD Users") -Config $sgCfg -RepoRoot $script:RepoRoot
        $redacted | Should -Not -Match $grpGuid
    }

    It 'forwards optional fslogixProfileStorageTier and fslogixProfileStorageBillingModel for poc stage and fails closed on invalid values' {
        $configSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).ConfigSchema
        $stageDir = Join-Path $TestDrive 'stage-poc-fslogix-tier'
        [void](New-HardenedDirectory -Path $stageDir)

        # Default omission preserves backward compatibility with hostpoolPoc.json defaults
        $omitCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $omitCfg['path'] = 'poc'
        $omitCfg['deployFSLogixStorage'] = $true
        $omitCfg.Remove('fslogixProfileStorageTier') | Out-Null
        $omitCfg.Remove('fslogixProfileStorageBillingModel') | Out-Null
        $omitPath = New-InertParametersFile -Stage 'poc' -Config $omitCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $omitParams = Read-DeployJsonSafe -Path $omitPath
        $omitParams['parameters'].Contains('fslogixProfileStorageTier') | Should -BeFalse
        $omitParams['parameters'].Contains('fslogixProfileStorageBillingModel') | Should -BeFalse

        # Valid optional overrides pass schema validation and forward verbatim
        $setCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $setCfg['path'] = 'poc'
        $setCfg['deployFSLogixStorage'] = $true
        $setCfg['fslogixProfileStorageTier'] = 'Premium'
        $setCfg['fslogixProfileStorageBillingModel'] = 'ProvisionedV2'
        (Test-DeployJsonSchema -Data $setCfg -Schema $configSchema).Valid | Should -BeTrue
        $setPath = New-InertParametersFile -Stage 'poc' -Config $setCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $setParams = Read-DeployJsonSafe -Path $setPath
        $setParams['parameters']['fslogixProfileStorageTier']['value'] | Should -Be 'Premium'
        $setParams['parameters']['fslogixProfileStorageBillingModel']['value'] | Should -Be 'ProvisionedV2'

        # Invalid enum values fail closed in both schema validation and New-InertParametersFile
        $badTierCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $badTierCfg['path'] = 'poc'
        $badTierCfg['fslogixProfileStorageTier'] = 'Ultra'
        (Test-DeployJsonSchema -Data $badTierCfg -Schema $configSchema).Valid | Should -BeFalse
        { New-InertParametersFile -Stage 'poc' -Config $badTierCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*fslogixProfileStorageTier*'

        $badBillCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $badBillCfg['path'] = 'poc'
        $badBillCfg['fslogixProfileStorageBillingModel'] = 'PayAsYouGo'
        (Test-DeployJsonSchema -Data $badBillCfg -Schema $configSchema).Valid | Should -BeFalse
        { New-InertParametersFile -Stage 'poc' -Config $badBillCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*fslogixProfileStorageBillingModel*'
    }

    It 'forwards optional storagePublicNetworkAccess for poc stage and fails closed on invalid values' {
        $configSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).ConfigSchema
        $stageDir = Join-Path $TestDrive 'stage-poc-storage-pna'
        [void](New-HardenedDirectory -Path $stageDir)

        # Default omission preserves upstream hostpoolPoc.json Disabled default
        $omitCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $omitCfg['path'] = 'poc'
        $omitCfg['deployFSLogixStorage'] = $true
        $omitCfg.Remove('storagePublicNetworkAccess') | Out-Null
        $omitPath = New-InertParametersFile -Stage 'poc' -Config $omitCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $omitParams = Read-DeployJsonSafe -Path $omitPath
        $omitParams['parameters'].Contains('storagePublicNetworkAccess') | Should -BeFalse

        # Valid enum overrides pass schema validation and forward verbatim
        foreach ($mode in @('Disabled', 'Enabled', 'EnabledWithRestrictions')) {
            $setCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $setCfg['path'] = 'poc'
            $setCfg['deployFSLogixStorage'] = $true
            $setCfg['storagePublicNetworkAccess'] = $mode
            (Test-DeployJsonSchema -Data $setCfg -Schema $configSchema).Valid | Should -BeTrue
            $setPath = New-InertParametersFile -Stage 'poc' -Config $setCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
            $setParams = Read-DeployJsonSafe -Path $setPath
            $setParams['parameters']['storagePublicNetworkAccess']['value'] | Should -Be $mode
        }

        # Invalid enum value fails closed in both schema validation and New-InertParametersFile
        $badCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $badCfg['path'] = 'poc'
        $badCfg['storagePublicNetworkAccess'] = 'Public'
        (Test-DeployJsonSchema -Data $badCfg -Schema $configSchema).Valid | Should -BeFalse
        { New-InertParametersFile -Stage 'poc' -Config $badCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*storagePublicNetworkAccess*'
    }

    It 'computes written-cost-estimate/v2 golden multi-horizon vectors and enforces digest-bound SpendGate' {
        $now = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $baseCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $baseCfg['path'] = 'automated'
        $baseCfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $baseCfg['storageBackend'] = 'anf'
        $baseCfg['hsmRetentionDays'] = 7
        $baseCfg['enableMonitoring'] = $true
        $baseCfg['logAnalyticsOverrunUsd'] = 12.5
        $baseCfg['usageAssumptions'] = @{
            privateEndpointDataProcessedGb = 0
            privateDnsZoneCount            = 0
            privateDnsQueryCount           = 0
            natGatewayDataProcessedGb      = 0
            recoveryServicesVaultCount     = 0
            backupVaultCount               = 0
            networkInterAzEgressGb         = 0
            anfFlexibleThroughputMiBps     = 0
            dcrDropProcessingGb            = 0
        }
        $baseCfg['unknownCeilings'] = @{
            'logAnalytics:PerGB2018'      = 15.0
            'anf:capacityPoolTiB'         = 600.0
            'helperVm:Standard_D2ads_v5'  = 100.0
            'managedHsm:StandardB1'       = 3000.0
        }

        $prices = Get-DeployPrices -Config $baseCfg -NowUtc $now -RepoRoot $script:RepoRoot
        foreach ($hDays in @(1, 30, 31, 32, 62, 93)) {
            $cfgH = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
            $cfgH['horizonDays'] = $hDays
            $est = Get-DeployCostEstimate -Config $cfgH -PriceData $prices -GoBatchRef 'go batch lab01 $25000.00' -RepoRoot $script:RepoRoot
            $w = $est.WrittenCostEstimate
            $w['schema'] | Should -Be 'written-cost-estimate/v2'
            $est.HsmRetentionDays | Should -Be 90
            $w['hsmOverrunUsd'] | Should -Be 9642.86D   # automated CMK locks 90 * 24 * (3000 / 672)
            $w['logAnalyticsOverrunUsd'] | Should -Be 12.5
            $w['anfOverrunUsd'] | Should -Be 0.0          # ceilMonth prevents double-counting
            $w['fixedHorizonUsd'] | Should -Be ([math]::Round((600.0D * [decimal][math]::Ceiling($hDays / 31.0)) + (35.84D * [decimal][math]::Max(1.0, $hDays / 31.0)), 2))
            ($est.Lines | Where-Object { $_['meterKey'] -eq 'helperVm:Standard_D2ads_v5' })['qty'] | Should -Be 1
            [math]::Round([double](($est.Lines | Where-Object { $_['meterKey'] -eq 'logAnalytics:PerGB2018' })['qty']), 4) | Should -Be 15.5

            # SpendGate succeeds when all unattended checks match
            $ok = Confirm-SpendGate -EstimateResult $est -Config $cfgH -ApproveEstimate 25000 `
                -ApproveEstimateDigest $est.EstimateDigest -ApprovalExpiresUtc '2027-01-01T00:00:00Z' `
                -ConfirmManagedHsmSoftDeleteBilling -GoBatchRef 'go batch lab01 $25000.00' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot
            $ok | Should -BeTrue
        }

        # Non-automated standard path with purge protection disabled honors explicit hsmRetentionDays=7 -> 750.0
        $stdHsmCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $stdHsmCfg['path'] = 'standard'
        $stdHsmCfg['isLab'] = $true
        $stdHsmCfg['reuseExistingKeyVault'] = $false
        $stdHsmCfg['keyVaultEnablePurgeProtection'] = $false
        $stdHsmCfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $stdHsmCfg['hsmRetentionDays'] = 7
        $stdHsmCfg['enableMonitoring'] = $false
        $stdHsmCfg['unknownCeilings']['managedHsm:StandardB1'] = 3000.0
        $stdHsmEst = Get-DeployCostEstimate -Config $stdHsmCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $stdHsmEst.HsmRetentionDays | Should -Be 7
        $stdHsmEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 750.0

        # Negative SpendGate checks
        $est31 = Get-DeployCostEstimate -Config $baseCfg -PriceData $prices -RepoRoot $script:RepoRoot
        { Confirm-SpendGate -EstimateResult $est31 -Config $baseCfg -ApproveEstimate 25000 -ApproveEstimateDigest ('0' * 64) -ConfirmManagedHsmSoftDeleteBilling -GoBatchRef 'go batch lab01 $25000' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot } | Should -Throw '*ApproveEstimateDigest*priceSource=*'
        { Confirm-SpendGate -EstimateResult $est31 -Config $baseCfg -ApproveEstimate 25000 -ApproveEstimateDigest $est31.EstimateDigest -GoBatchRef 'go batch lab01 $25000' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot } | Should -Throw '*ConfirmManagedHsmSoftDeleteBilling*'
        { Confirm-SpendGate -EstimateResult $est31 -Config $baseCfg -ApproveEstimate 25000 -ApproveEstimateDigest $est31.EstimateDigest -ConfirmManagedHsmSoftDeleteBilling -GoBatchRef 'go' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot } | Should -Throw '*GoBatchRef*'
        { Confirm-SpendGate -EstimateResult $est31 -Config $baseCfg -ApproveEstimate 10 -ApproveEstimateDigest $est31.EstimateDigest -ConfirmManagedHsmSoftDeleteBilling -GoBatchRef 'go batch lab01 $25000' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot } | Should -Throw '*exceeds -ApproveEstimate*priceSource=*'

        # Small unknown ceiling requires explicit opt-in & justification
        $smallCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $smallCfg['unknownCeilings']['anf:capacityPoolTiB'] = 10.0
        $smallEst = Get-DeployCostEstimate -Config $smallCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $smallEst.SmallCeilingWarnings.Count | Should -BeGreaterThan 0
        { Confirm-SpendGate -EstimateResult $smallEst -Config $smallCfg -ApproveEstimate 25000 -ApproveEstimateDigest $smallEst.EstimateDigest -ConfirmManagedHsmSoftDeleteBilling -GoBatchRef 'go batch lab01 $25000' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot } | Should -Throw '*minFloorUsd*'

        # Parity assertions: poc defaults files:Premium_LRS=100 GiB, ddos/vpn/helperVm, 1 GiB/Hour ANF, unknown VM SKU, and estimateDigest invariance without/with goBatchRef
        $pocParityCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $pocParityCfg['path'] = 'poc'
        $pocParityCfg.Remove('usageAssumptions') | Out-Null
        $pocParityCfg['deployDDoSNetworkProtection'] = $true
        $pocParityCfg['virtualNetworkGatewayOnHub'] = $true
        $pocParityCfg['enableHelperVm'] = $true
        $pocParityEst = Get-DeployCostEstimate -Config $pocParityCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $pocParityEstWithGo = Get-DeployCostEstimate -Config $pocParityCfg -PriceData $prices -GoBatchRef 'go batch lab01 $5000.00' -RepoRoot $script:RepoRoot
        $pocParityEst.EstimateDigest | Should -Be $pocParityEstWithGo.EstimateDigest
        ($pocParityEst.Lines | Where-Object { $_['meterKey'] -eq 'files:Premium_LRS' })['qty'] | Should -Be 100
        ($pocParityEst.Lines | Where-Object { $_['meterKey'] -eq 'ddos:NetworkProtection' }) | Should -Not -BeNullOrEmpty
        ($pocParityEst.Lines | Where-Object { $_['meterKey'] -eq 'vpnGateway:VpnGw1' }) | Should -Not -BeNullOrEmpty
        ($pocParityEst.Lines | Where-Object { $_['meterKey'] -eq 'helperVm:Standard_D2ads_v5' }) | Should -Not -BeNullOrEmpty

        $unkVmCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $unkVmCfg['virtualMachineSize'] = 'Standard_E8ads_v5'
        $unkVmEst = Get-DeployCostEstimate -Config $unkVmCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $unkVmEst.UnknownKeys | Should -Contain 'vm:Standard_E8ads_v5'
        $unkVmEst.UnresolvedUnknowns | Should -Contain 'vm:Standard_E8ads_v5'

        $anfGibPrice = [pscustomobject]@{
            PriceSource  = 'azure-retail-prices-live'
            PricedAtUtc  = '2026-12-24T05:00:00Z'
            AgeDays      = 0
            StaleWarning = $false
            UsedLive     = $true
            Items        = @{
                'vm:Standard_D4ads_v5'     = @{ meterKey = 'vm:Standard_D4ads_v5'; unit = '1 Hour'; retailPrice = 0.206D; region = 'eastus2' }
                'natGateway:Standard'      = @{ meterKey = 'natGateway:Standard'; unit = '1 Hour'; retailPrice = 0.045D; region = 'Global' }
                'publicIp:Static'          = @{ meterKey = 'publicIp:Static'; unit = '1 Hour'; retailPrice = 0.006D; region = 'eastus2' }
                'disk:P10_LRS'             = @{ meterKey = 'disk:P10_LRS'; unit = '1/Month'; retailPrice = 17.92D; region = 'eastus2' }
                'privateEndpoint:Standard' = @{ meterKey = 'privateEndpoint:Standard'; unit = '1 Hour'; retailPrice = 0.01D; region = 'Global' }
                'anf:capacityPoolTiB'      = @{ meterKey = 'anf:capacityPoolTiB'; unit = '1 GiB/Hour'; retailPrice = 0.0002D; region = 'eastus2' }
            }
        }
        $anfGibCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $anfGibCfg['storageBackend'] = 'anf'
        $anfGibCfg['usageAssumptions'] = @{
            premiumDiskCount           = 0
            privateDnsZoneCount        = 0
            recoveryServicesVaultCount = 0
            backupVaultCount           = 0
        }
        $anfGibEst = Get-DeployCostEstimate -Config $anfGibCfg -PriceData $anfGibPrice -RepoRoot $script:RepoRoot
        [math]::Round([double]$anfGibEst.WrittenCostEstimate['fixedHorizonUsd'], 2) | Should -Be ([math]::Round((4 * 1024 * 0.0002 * 744), 2))
    }

    It 'keeps EstimateDigest deterministic across live pricedAtUtc timestamps while staying sensitive to priceSource and retailPrice' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $makeLivePrice = {
            param([string]$Ts, [string]$Source = 'azure-retail-prices-live', [decimal]$VmRate = 0.206D)
            [pscustomobject]@{
                PriceSource  = $Source
                PricedAtUtc  = $Ts
                AgeDays      = 0
                StaleWarning = $false
                UsedLive     = ($Source -eq 'azure-retail-prices-live')
                Items        = @{
                    'vm:Standard_D4ads_v5'     = @{ meterKey = 'vm:Standard_D4ads_v5'; unit = '1 Hour'; retailPrice = $VmRate; region = 'eastus2' }
                    'natGateway:Standard'      = @{ meterKey = 'natGateway:Standard'; unit = '1 Hour'; retailPrice = 0.045D; region = 'Global' }
                    'publicIp:Static'          = @{ meterKey = 'publicIp:Static'; unit = '1 Hour'; retailPrice = 0.006D; region = 'eastus2' }
                    'disk:P10_LRS'             = @{ meterKey = 'disk:P10_LRS'; unit = '1/Month'; retailPrice = 17.92D; region = 'eastus2' }
                    'privateEndpoint:Standard' = @{ meterKey = 'privateEndpoint:Standard'; unit = '1 Hour'; retailPrice = 0.01D; region = 'Global' }
                }
            }
        }
        $estA = Get-DeployCostEstimate -Config $cfg -PriceData (& $makeLivePrice '2026-12-25T08:40:10Z') -RepoRoot $script:RepoRoot
        $estB = Get-DeployCostEstimate -Config $cfg -PriceData (& $makeLivePrice '2026-12-25T08:40:15Z') -RepoRoot $script:RepoRoot
        $estA.WrittenCostEstimate['pricedAtUtc'] | Should -Be '2026-12-25T08:40:10Z'
        $estB.WrittenCostEstimate['pricedAtUtc'] | Should -Be '2026-12-25T08:40:15Z'
        $estA.EstimateDigest | Should -Be $estB.EstimateDigest

        $ceil = [math]::Ceiling([decimal]$estA.WrittenCostEstimate['totalCeilingUsd'])
        $ok = Confirm-SpendGate -EstimateResult $estB -Config $cfg -ApproveEstimate $ceil `
            -ApproveEstimateDigest $estA.EstimateDigest -GoBatchRef "go batch lab01 `$$ceil" `
            -Unattended -NowUtc ([DateTimeOffset]::Parse('2026-12-25T08:40:15Z')) -RepoRoot $script:RepoRoot
        $ok | Should -BeTrue

        $estSnap = Get-DeployCostEstimate -Config $cfg -PriceData (& $makeLivePrice '2026-12-25T08:40:15Z' 'azure-retail-prices-snapshot') -RepoRoot $script:RepoRoot
        $estSnap.EstimateDigest | Should -Not -Be $estA.EstimateDigest

        $estRate = Get-DeployCostEstimate -Config $cfg -PriceData (& $makeLivePrice '2026-12-25T08:40:15Z' 'azure-retail-prices-live' 0.250D) -RepoRoot $script:RepoRoot
        $estRate.EstimateDigest | Should -Not -Be $estA.EstimateDigest
    }

    It 'omits natGateway:Standard and publicIp:Static on standard/automated when deployNetworking is false even with defaultRouting nat' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'standard'
        $cfg['deployNetworking'] = $false
        $cfg['defaultRouting'] = 'nat'
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg.Remove('usageAssumptions') | Out-Null

        $prices = Get-DeployPrices -Config $cfg -NowUtc ([DateTimeOffset]::UtcNow) -RepoRoot $script:RepoRoot
        $est = Get-DeployCostEstimate -Config $cfg -PriceData $prices -RepoRoot $script:RepoRoot
        $keys = @($est.Lines | ForEach-Object { $_['meterKey'] })
        $keys | Should -Not -Contain 'natGateway:Standard'
        $keys | Should -Not -Contain 'publicIp:Static'
        $keys | Should -Contain 'disk:P10_LRS'
        $est.WrittenCostEstimate['standingMonthlyUsd'] | Should -Be 17.92D
        $est.WrittenCostEstimate['horizonUsd'] | Should -Be 171.18D
        $est.WrittenCostEstimate['totalCeilingUsd'] | Should -Be 176.18D
    }

    It 'handles armRegionSource empty, logAnalytics $0+$2.76 conservative ceiling, and ddos 1 Hour fixedMonthly scaling' {
        $now = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $true
        $cfg['deployDDoSNetworkProtection'] = $true
        $cfg['usageAssumptions'] = @{ privateDnsZoneCount = 1 }

        $seenUrls = [System.Collections.Generic.List[string]]::new()
        $requester = {
            param($url, $handler)
            $seenUrls.Add($url)
            $decoded = [Uri]::UnescapeDataString($url)
            if ($decoded -match "meterName eq 'Private Zone'") {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.50; unitOfMeasure = '1'; tierMinimumUnits = 0 },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.10; unitOfMeasure = '1'; tierMinimumUnits = 25 }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            if ($decoded -match "serviceName eq 'Log Analytics'") {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.0; unitOfMeasure = '1 GB'; tierMinimumUnits = 0 },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 2.76; unitOfMeasure = '1 GB'; tierMinimumUnits = 5 }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            if ($decoded -match "meterName eq 'Network Protection Plan'") {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 4.032258; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            $decoded = [Uri]::UnescapeDataString($url)
            $unit = if ($decoded -match "P10 LRS|Private Zone|Protected Instance") { '1/Month' } elseif ($decoded -match "Private Queries") { '1M' } elseif ($decoded -match "Data Processed|Transfer Out|Data Emitted") { '1 GB' } else { '1 Hour' }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.206; unitOfMeasure = $unit; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }

        $live = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $now -HttpRequester $requester -RepoRoot $script:RepoRoot
        $live.UsedLive | Should -BeTrue

        $dnsUrl = $seenUrls | Where-Object { [Uri]::UnescapeDataString($_) -match "meterName eq 'Private Zone'" } | Select-Object -First 1
        [Uri]::UnescapeDataString($dnsUrl) | Should -Match "armRegionName eq ''"
        $live.Items['privateDnsZone:Zone']['region'] | Should -Be 'Global'
        $live.Items['privateDnsZone:Zone']['retailPrice'] | Should -Be 0.5D
        $live.Items['logAnalytics:PerGB2018']['retailPrice'] | Should -Be 2.76D
        $live.Items['ddos:NetworkProtection']['unit'] | Should -Be '1 Hour'

        $cfg['horizonDays'] = 31
        $est31 = Get-DeployCostEstimate -Config $cfg -PriceData $live -RepoRoot $script:RepoRoot
        $ddosLine = $est31.Lines | Where-Object { $_['meterKey'] -eq 'ddos:NetworkProtection' }
        $ddosLine['monthlyUsd'] | Should -Be 3000.00D
        $est31.WrittenCostEstimate['fixedHorizonUsd'] | Should -Be 3000.71D

        $cfg['horizonDays'] = 32
        $est32 = Get-DeployCostEstimate -Config $cfg -PriceData $live -RepoRoot $script:RepoRoot
        # ceilMonth (2 * 3000.00) + prorateAfterFirstMonth ((0.50 + 0.206) * 32 / 31)
        $est32.WrittenCostEstimate['fixedHorizonUsd'] | Should -Be 6000.73D
    }

    It 'supports sub-day horizonHours and configurable logAnalyticsDailyQuotaGb in schema and cost estimates' {
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot
        $cfgSchema = $bundle.ConfigSchema
        $cpSchema = $bundle.CheckpointSchema
        $now = [DateTimeOffset]::Parse('2026-12-24T18:00:00Z')

        $baseLab = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $baseLab['path'] = 'poc'
        $baseLab['location'] = 'centralus'
        $baseLab['virtualMachineSize'] = 'Standard_D2as_v6'
        $baseLab['deployFSLogixStorage'] = $false
        $baseLab['enableMonitoring'] = $true
        $baseLab['isLab'] = $true
        $baseLab['unknownCeilings'] = @{ 'logAnalytics:PerGB2018' = 2.0 }
        $baseLab.Remove('horizonDays') | Out-Null

        # Schema acceptance and rejection cases
        $okLab = Read-DeployJsonSafe -RawText ($baseLab | ConvertTo-Json -Depth 12)
        $okLab['horizonHours'] = 2
        $okLab['logAnalyticsDailyQuotaGb'] = 0.5
        (Test-DeployJsonSchema -Data $okLab -Schema $cfgSchema).Valid | Should -BeTrue

        $bothH = Read-DeployJsonSafe -RawText ($okLab | ConvertTo-Json -Depth 12)
        $bothH['horizonDays'] = 1
        (Test-DeployJsonSchema -Data $bothH -Schema $cfgSchema).Valid | Should -BeFalse

        $nonLab = Read-DeployJsonSafe -RawText ($okLab | ConvertTo-Json -Depth 12)
        $nonLab['isLab'] = $false
        (Test-DeployJsonSchema -Data $nonLab -Schema $cfgSchema).Valid | Should -BeFalse

        foreach ($badHh in @(0, 25)) {
            $badCfg = Read-DeployJsonSafe -RawText ($okLab | ConvertTo-Json -Depth 12)
            $badCfg['horizonHours'] = $badHh
            (Test-DeployJsonSchema -Data $badCfg -Schema $cfgSchema).Valid | Should -BeFalse
        }
        foreach ($badQ in @(0.01, 101)) {
            $badCfg = Read-DeployJsonSafe -RawText ($okLab | ConvertTo-Json -Depth 12)
            $badCfg['logAnalyticsDailyQuotaGb'] = $badQ
            (Test-DeployJsonSchema -Data $badCfg -Schema $cfgSchema).Valid | Should -BeFalse
        }

        $prices = Get-DeployPrices -Config $okLab -NowUtc $now -RepoRoot $script:RepoRoot
        $est2h = Get-DeployCostEstimate -Config $okLab -PriceData $prices -RepoRoot $script:RepoRoot
        $est2h.WrittenCostEstimate['horizonHours'] | Should -Be 2
        $est2h.WrittenCostEstimate['horizonDays'] | Should -Be 1
        $est2h.WrittenCostEstimate['retryBufferUsd'] | Should -Be 1.00D
        $laLine = $est2h.Lines | Where-Object { $_['meterKey'] -eq 'logAnalytics:PerGB2018' }
        $laLine['qty'] | Should -Be 15.5D
        (Test-DeployJsonSchema -Data $est2h.WrittenCostEstimate -Schema $cpSchema['$defs']['writtenCostEstimate'] -RootSchema $cpSchema).Valid | Should -BeTrue

        $cfg12h = Read-DeployJsonSafe -RawText ($baseLab | ConvertTo-Json -Depth 12)
        $cfg12h['horizonHours'] = 12
        $est12h = Get-DeployCostEstimate -Config $cfg12h -PriceData $prices -RepoRoot $script:RepoRoot
        $est12h.WrittenCostEstimate['retryBufferUsd'] | Should -Be 2.50D

        $cfg24h = Read-DeployJsonSafe -RawText ($baseLab | ConvertTo-Json -Depth 12)
        $cfg24h['horizonHours'] = 24
        $est24h = Get-DeployCostEstimate -Config $cfg24h -PriceData $prices -RepoRoot $script:RepoRoot

        $cfg1d = Read-DeployJsonSafe -RawText ($baseLab | ConvertTo-Json -Depth 12)
        $cfg1d['horizonDays'] = 1
        $est1d = Get-DeployCostEstimate -Config $cfg1d -PriceData $prices -RepoRoot $script:RepoRoot

        $est24h.WrittenCostEstimate['horizonUsd'] | Should -Be $est1d.WrittenCostEstimate['horizonUsd']
        $est24h.WrittenCostEstimate['retryBufferUsd'] | Should -Be 5.00D
        $est24h.WrittenCostEstimate['totalCeilingUsd'] | Should -Be $est1d.WrittenCostEstimate['totalCeilingUsd']
        $est1d.WrittenCostEstimate.Contains('horizonHours') | Should -BeFalse

        $estOverride = Get-DeployCostEstimate -Config $okLab -PriceData $prices -RetryBufferUsd 3.25 -RepoRoot $script:RepoRoot
        $estOverride.WrittenCostEstimate['retryBufferUsd'] | Should -Be 3.25D
    }

    It 'falls back to snapshot cleanly when a meter defines an unknown armRegionSource (M7)' {
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot
        $pipDef = $bundle.Contract['meterDefinitions'] | Where-Object { [string]$_['meterKey'] -eq 'publicIp:Static' } | Select-Object -First 1
        $pipDef['armFilterSpec']['armRegionSource'] = 'MarsWest'
        Mock -ModuleName FederalAvdDeploy Get-DeployContract { return $bundle }.GetNewClosure()
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['cloud'] = 'commercial'
        $cfg['location'] = 'eastus2'
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $okRequester = {
            [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.206; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }
        $res = Get-DeployPrices -Config $cfg -LivePricing -HttpRequester $okRequester -RepoRoot $script:RepoRoot
        $res.UsedLive | Should -BeFalse
        $res.FallbackReason | Should -Match "Unsupported armRegionSource 'MarsWest'"
    }

    It 'fails closed on unattended -LivePricing fallback for commercial and warns otherwise' {
        $fbData = [pscustomobject]@{
            PriceSource    = 'azure-retail-prices-api-and-usgov-pin'
            UsedLive       = $false
            FallbackReason = 'HTTP 503 returned by Retail Prices API.'
        }
        $commCfg = @{ cloud = 'commercial' }
        { Assert-DeployLivePricingPolicy -PriceData $fbData -Config $commCfg -LivePricing -Unattended } | Should -Throw '*Unattended -LivePricing fell back*HTTP 503*'

        $warns = $null
        Assert-DeployLivePricingPolicy -PriceData $fbData -Config $commCfg -LivePricing -WarningVariable warns -WarningAction SilentlyContinue
        ($warns -join ' ') | Should -Match 'Live pricing fell back to bundled snapshot'

        $govCfg = @{ cloud = 'usgov' }
        $govWarns = $null
        Assert-DeployLivePricingPolicy -PriceData $fbData -Config $govCfg -LivePricing -Unattended -WarningVariable govWarns -WarningAction SilentlyContinue
        ($govWarns -join ' ') | Should -Match 'Live pricing fell back to bundled snapshot'

        $liveData = [pscustomobject]@{
            PriceSource    = 'azure-retail-prices-live'
            UsedLive       = $true
            FallbackReason = $null
        }
        { Assert-DeployLivePricingPolicy -PriceData $liveData -Config $commCfg -LivePricing -Unattended } | Should -Not -Throw
        { Assert-DeployLivePricingPolicy -PriceData $fbData -Config $commCfg -Unattended } | Should -Not -Throw
    }

    It 'enforces PR-0a.1 retention emission, $3.00/hr HSM floor, OS disks, 10 stage-implied meters, ANF 1-TiB vs 4-TiB floor, and LA overrun default' {
        $now = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $stageDir = Join-Path $TestDrive 'stage-pr0a1-retention'
        [void](New-HardenedDirectory -Path $stageDir)

        # 1. keyVaultRetentionInDays emitted on sharedServices/standard/automated (forced 90 when purge protection locked), plus optional hsmRetentionDays/dailyQuotaGb when template declares them
        $retCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $retCfg['isLab'] = $true
        $retCfg['reuseExistingKeyVault'] = $false
        $retCfg['keyVaultRetentionInDays'] = 14
        $retCfg['hsmRetentionDays'] = 14
        $retCfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $ssPath = New-InertParametersFile -Stage 'sharedServices' -Config $retCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        (Read-DeployJsonSafe -Path $ssPath)['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 14
        $stdPath = New-InertParametersFile -Stage 'standard' -Config $retCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        (Read-DeployJsonSafe -Path $stdPath)['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 14

        $lockedCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $lockedCfg['isLab'] = $false
        $lockedCfg['keyVaultEnablePurgeProtection'] = $true
        $lockedCfg['keyVaultRetentionInDays'] = 14
        $lockedCfg['hsmRetentionDays'] = 7
        $lockedSsPath = New-InertParametersFile -Stage 'sharedServices' -Config $lockedCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        (Read-DeployJsonSafe -Path $lockedSsPath)['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 90

        $omittedRetCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $omittedRetCfg['isLab'] = $true
        $omittedRetCfg['reuseExistingKeyVault'] = $false
        $omittedRetCfg.Remove('keyVaultRetentionInDays') | Out-Null
        (Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'sharedServices' -Config $omittedRetCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot))['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 90

        $reuseRetCfg = Read-DeployJsonSafe -RawText ($retCfg | ConvertTo-Json -Depth 10)
        $reuseRetCfg['reuseExistingKeyVault'] = $true
        $reuseRetCfg['keyVaultEnablePurgeProtection'] = $true
        (Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'sharedServices' -Config $reuseRetCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot))['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 90

        $autoRetCfg = Read-DeployJsonSafe -RawText ($retCfg | ConvertTo-Json -Depth 10)
        $autoRetCfg['path'] = 'automated'
        $autoRetCfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $autoFutureTpl = @{ parameters = @{ keyVaultRetentionInDays = @{ type = 'int' }; hsmRetentionDays = @{ type = 'int' } } }
        $autoDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'automated' -Config $autoRetCfg -StagingDirectory $stageDir -TemplateJson $autoFutureTpl -RepoRoot $script:RepoRoot)
        $autoDoc['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 14
        $autoDoc['parameters']['hsmRetentionDays']['value'] | Should -Be 90

        $badRetCfg = Read-DeployJsonSafe -RawText ($retCfg | ConvertTo-Json -Depth 10)
        $badRetCfg['keyVaultRetentionInDays'] = 6
        { New-InertParametersFile -Stage 'sharedServices' -Config $badRetCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*keyVaultRetentionInDays*'
        $badRetCfg['keyVaultRetentionInDays'] = 91
        { New-InertParametersFile -Stage 'sharedServices' -Config $badRetCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*keyVaultRetentionInDays*'

        $futureTpl = @{ parameters = @{ keyVaultRetentionInDays = @{ type = 'int' }; hsmRetentionDays = @{ type = 'int' }; dailyQuotaGb = @{ type = 'string' } } }
        $retCfg['enableMonitoring'] = $true
        $retCfg['logAnalyticsDailyQuotaGb'] = 0.25
        $futPath = New-InertParametersFile -Stage 'sharedServices' -Config $retCfg -StagingDirectory $stageDir -TemplateJson $futureTpl -RepoRoot $script:RepoRoot
        $futDoc = Read-DeployJsonSafe -Path $futPath
        $futDoc['parameters']['hsmRetentionDays']['value'] | Should -Be 14
        $futDoc['parameters']['dailyQuotaGb']['value'] | Should -Be 0.25

        # 2. HSM $3.00/hr soft-delete floor when unresolved, and 90-day lock for isLab=false / reuseExistingKeyVault=true
        $autoUnresolved = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $autoUnresolved['path'] = 'automated'
        $autoUnresolved['keyManagementDisks'] = 'CustomerManagedHSM'
        $prices = Get-DeployPrices -Config $autoUnresolved -NowUtc $now -RepoRoot $script:RepoRoot
        $autoEst = Get-DeployCostEstimate -Config $autoUnresolved -PriceData $prices -RepoRoot $script:RepoRoot
        $autoEst.HsmRetentionDays | Should -Be 90
        $autoEst.HsmSoftDeleteFloorHourlyUsd | Should -Be 3.0D
        $autoEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 6480.0D
        ($autoEst.Warnings -join "`n") | Should -Match '\$3\.00/hr'

        $nonLabHsm = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $nonLabHsm['path'] = 'standard'
        $nonLabHsm['isLab'] = $false
        $nonLabHsm['keyManagementDisks'] = 'CustomerManagedHSM'
        $nonLabHsm['hsmRetentionDays'] = 7
        $nonLabHsm['unknownCeilings']['managedHsm:StandardB1'] = 3000.0
        $nonLabEst = Get-DeployCostEstimate -Config $nonLabHsm -PriceData $prices -RepoRoot $script:RepoRoot
        $nonLabEst.HsmRetentionDays | Should -Be 90
        $nonLabEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 9642.86D

        $reuseKvHsm = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $reuseKvHsm['path'] = 'standard'
        $reuseKvHsm['reuseExistingKeyVault'] = $true
        $reuseKvHsm['keyManagementDisks'] = 'CustomerManagedHSM'
        $reuseKvHsm['hsmRetentionDays'] = 7
        $reuseKvHsm['unknownCeilings']['managedHsm:StandardB1'] = 3000.0
        $reuseKvEst = Get-DeployCostEstimate -Config $reuseKvHsm -PriceData $prices -RepoRoot $script:RepoRoot
        $reuseKvEst.HsmRetentionDays | Should -Be 90
        $reuseKvEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 9642.86D

        $purgeLockHsm = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $purgeLockHsm['path'] = 'standard'
        $purgeLockHsm['isLab'] = $true
        $purgeLockHsm['reuseExistingKeyVault'] = $false
        $purgeLockHsm['keyVaultEnablePurgeProtection'] = $true
        $purgeLockHsm['keyManagementDisks'] = 'CustomerManagedHSM'
        $purgeLockHsm['hsmRetentionDays'] = 7
        $purgeLockHsm['unknownCeilings']['managedHsm:StandardB1'] = 3000.0
        $purgeLockEst = Get-DeployCostEstimate -Config $purgeLockHsm -PriceData $prices -RepoRoot $script:RepoRoot
        $purgeLockEst.HsmRetentionDays | Should -Be 90
        $purgeLockEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 9642.86D

        # 3. OS disks from sessionHostCount + helperVmCount and all 10 stage-implied meters fail closed until priced/zeroed
        $diskCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $diskCfg['sessionHostCount'] = 3
        $diskCfg['enableHelperVm'] = $true
        $diskCfg['deployNetworking'] = $false
        $diskCfg['deploySharedServices'] = $false
        $diskCfg['deployFSLogixStorage'] = $false
        $diskCfg['enableMonitoring'] = $false
        $diskEst = Get-DeployCostEstimate -Config $diskCfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($diskEst.Lines | Where-Object { $_['meterKey'] -eq 'disk:P10_LRS' })['qty'] | Should -Be 4

        $stdSsdCfg = Read-DeployJsonSafe -RawText ($diskCfg | ConvertTo-Json -Depth 10)
        $stdSsdCfg['diskSku'] = 'StandardSSD_LRS'
        $stdSsdEst = Get-DeployCostEstimate -Config $stdSsdCfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($stdSsdEst.Lines | Where-Object { $_['meterKey'] -eq 'disk:E10_LRS' })['qty'] | Should -Be 4

        $allStageCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $allStageCfg['path'] = 'standard'
        $allStageCfg['deployNetworking'] = $true
        $allStageCfg['defaultRouting'] = 'nat'
        $allStageCfg['deploySharedServices'] = $true
        $allStageCfg['deployFSLogixStorage'] = $true
        $allStageCfg['storageBackend'] = 'anf'
        $allStageCfg['enableMonitoring'] = $true
        $allStageCfg.Remove('unknownCeilings') | Out-Null
        $allStageCfg.Remove('usageAssumptions') | Out-Null
        $allStageEst = Get-DeployCostEstimate -Config $allStageCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $lineKeys = @($allStageEst.Lines | ForEach-Object { $_['meterKey'] })
        foreach ($mk in @(
            'privateEndpoint:Standard', 'privateEndpoint:DataProcessed', 'privateDnsZone:Zone',
            'privateDns:Queries', 'natGateway:DataProcessed', 'recoveryServicesVault:Base',
            'backupVault:Base', 'network:InterAzEgress', 'anf:flexibleThroughput', 'dcr:DropProcessing'
        )) {
            $lineKeys | Should -Contain $mk
        }
        $allStageEst.UnresolvedUnknowns | Should -Contain 'privateEndpoint:DataProcessed'
        $allStageEst.UnresolvedUnknowns | Should -Contain 'dcr:DropProcessing'

        # 4. ANF pool sizing: max(actualTiB, effectiveMinTiB) respects 1-TiB Learn min vs 4-TiB FederalAVD floor, gated on storageBackend=anf
        $anf2Cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $anf2Cfg['deployFSLogixStorage'] = $true
        $anf2Cfg['storageBackend'] = 'anf'
        $anf2Cfg['usageAssumptions'] = @{ anfCapacityPoolTiB = 2 }
        $anf2Est = Get-DeployCostEstimate -Config $anf2Cfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($anf2Est.Lines | Where-Object { $_['meterKey'] -eq 'anf:capacityPoolTiB' })['qty'] | Should -Be 2
        ($anf2Est.Warnings -join "`n") | Should -Match '1 TiB.*4 TiB'

        $anfHalfCfg = Read-DeployJsonSafe -RawText ($anf2Cfg | ConvertTo-Json -Depth 10)
        $anfHalfCfg['usageAssumptions'] = @{ anfCapacityPoolTiB = 0.5 }
        $anfHalfEst = Get-DeployCostEstimate -Config $anfHalfCfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($anfHalfEst.Lines | Where-Object { $_['meterKey'] -eq 'anf:capacityPoolTiB' })['qty'] | Should -Be 1

        $nonAnfCfg = Read-DeployJsonSafe -RawText ($anf2Cfg | ConvertTo-Json -Depth 10)
        $nonAnfCfg['deployFSLogixStorage'] = $false
        $nonAnfEst = Get-DeployCostEstimate -Config $nonAnfCfg -PriceData $prices -RepoRoot $script:RepoRoot
        @($nonAnfEst.Lines | ForEach-Object { $_['meterKey'] }) | Should -Not -Contain 'anf:capacityPoolTiB'
        @($nonAnfEst.Lines | ForEach-Object { $_['meterKey'] }) | Should -Not -Contain 'anf:flexibleThroughput'

        $azFilesAnfCfg = Read-DeployJsonSafe -RawText ($anf2Cfg | ConvertTo-Json -Depth 10)
        $azFilesAnfCfg['storageBackend'] = 'azureFiles'
        $azFilesAnfEst = Get-DeployCostEstimate -Config $azFilesAnfCfg -PriceData $prices -RepoRoot $script:RepoRoot
        @($azFilesAnfEst.Lines | ForEach-Object { $_['meterKey'] }) | Should -Not -Contain 'anf:capacityPoolTiB'
        @($azFilesAnfEst.Lines | ForEach-Object { $_['meterKey'] }) | Should -Not -Contain 'anf:flexibleThroughput'

        $anfDefaultCfg = Read-DeployJsonSafe -RawText ($anf2Cfg | ConvertTo-Json -Depth 10)
        $anfDefaultCfg.Remove('usageAssumptions') | Out-Null
        $anfDefaultEst = Get-DeployCostEstimate -Config $anfDefaultCfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($anfDefaultEst.Lines | Where-Object { $_['meterKey'] -eq 'anf:capacityPoolTiB' })['qty'] | Should -Be 4

        $anf6Cfg = Read-DeployJsonSafe -RawText ($anf2Cfg | ConvertTo-Json -Depth 10)
        $anf6Cfg['usageAssumptions'] = @{ anfCapacityPoolTiB = 6 }
        $anf6Est = Get-DeployCostEstimate -Config $anf6Cfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($anf6Est.Lines | Where-Object { $_['meterKey'] -eq 'anf:capacityPoolTiB' })['qty'] | Should -Be 6

        # 4b. Explicit usageAssumptions=0 suppresses all 10 stage-implied meters + OS disks; disabled stages omit them too
        $zeroStageCfg = Read-DeployJsonSafe -RawText ($allStageCfg | ConvertTo-Json -Depth 10)
        $zeroStageCfg['usageAssumptions'] = @{
            premiumDiskCount               = 0
            privateEndpointCount           = 0
            privateEndpointDataProcessedGb = 0
            privateDnsZoneCount            = 0
            privateDnsQueryCount           = 0
            natGatewayDataProcessedGb      = 0
            recoveryServicesVaultCount     = 0
            backupVaultCount               = 0
            networkInterAzEgressGb         = 0
            anfFlexibleThroughputMiBps     = 0
            dcrDropProcessingGb            = 0
        }
        $zeroStageEst = Get-DeployCostEstimate -Config $zeroStageCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $zeroKeys = @($zeroStageEst.Lines | ForEach-Object { $_['meterKey'] })
        foreach ($suppressed in @(
            'disk:P10_LRS', 'privateEndpoint:Standard', 'privateEndpoint:DataProcessed', 'privateDnsZone:Zone',
            'privateDns:Queries', 'natGateway:DataProcessed', 'recoveryServicesVault:Base',
            'backupVault:Base', 'network:InterAzEgress', 'anf:flexibleThroughput', 'dcr:DropProcessing'
        )) {
            $zeroKeys | Should -Not -Contain $suppressed
            $zeroStageEst.UnresolvedUnknowns | Should -Not -Contain $suppressed
        }

        $disabledStageCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $disabledStageCfg['deployNetworking'] = $false
        $disabledStageCfg['deploySharedServices'] = $false
        $disabledStageCfg['deployFSLogixStorage'] = $false
        $disabledStageCfg['enableMonitoring'] = $false
        $disabledStageCfg['keyManagementDisks'] = 'PlatformManaged'
        $disabledStageEst = Get-DeployCostEstimate -Config $disabledStageCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $disabledKeys = @($disabledStageEst.Lines | ForEach-Object { $_['meterKey'] })
        foreach ($mk in @(
            'privateEndpoint:Standard', 'privateEndpoint:DataProcessed', 'privateDnsZone:Zone',
            'privateDns:Queries', 'natGateway:DataProcessed', 'recoveryServicesVault:Base',
            'backupVault:Base', 'network:InterAzEgress', 'anf:flexibleThroughput', 'dcr:DropProcessing'
        )) {
            $disabledKeys | Should -Not -Contain $mk
        }
        $disabledStageEst.WrittenCostEstimate['logAnalyticsOverrunUsd'] | Should -Be 0.0D

        # 5. logAnalyticsOverrunUsd defaults to 5.0 when monitoring enabled on new workspace, honors explicit 0 override, and stays 0 when workspace reused
        $laDefCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $laDefCfg['enableMonitoring'] = $true
        $laDefCfg['reuseExistingLogAnalyticsWorkspace'] = $false
        $laDefCfg.Remove('logAnalyticsOverrunUsd') | Out-Null
        (Get-DeployCostEstimate -Config $laDefCfg -PriceData $prices -RepoRoot $script:RepoRoot).WrittenCostEstimate['logAnalyticsOverrunUsd'] | Should -Be 5.0D
        $laDefCfg['logAnalyticsOverrunUsd'] = 0
        (Get-DeployCostEstimate -Config $laDefCfg -PriceData $prices -RepoRoot $script:RepoRoot).WrittenCostEstimate['logAnalyticsOverrunUsd'] | Should -Be 0.0D
        $laReusedCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $laReusedCfg['enableMonitoring'] = $true
        $laReusedCfg['reuseExistingLogAnalyticsWorkspace'] = $true
        $laReusedCfg.Remove('logAnalyticsOverrunUsd') | Out-Null
        (Get-DeployCostEstimate -Config $laReusedCfg -PriceData $prices -RepoRoot $script:RepoRoot).WrittenCostEstimate['logAnalyticsOverrunUsd'] | Should -Be 0.0D

        # 6. PowerShell Get-DeployCostEstimate vs JS deploy-core.js estimateCost parity on PR-0a.1 meters/overruns
        $parityCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $parityCfg['path'] = 'standard'
        $parityCfg['sessionHostCount'] = 2
        $parityCfg['enableHelperVm'] = $true
        $parityCfg['enableMonitoring'] = $true
        $parityCfg['reuseExistingLogAnalyticsWorkspace'] = $false
        $parityCfg.Remove('logAnalyticsOverrunUsd') | Out-Null
        $parityCfg['deployFSLogixStorage'] = $true
        $parityCfg['storageBackend'] = 'anf'
        $parityCfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $parityCfg['hsmRetentionDays'] = 7
        $parityCfg['usageAssumptions'] = @{
            anfCapacityPoolTiB             = 2
            privateEndpointDataProcessedGb = 0
            privateDnsZoneCount            = 0
            privateDnsQueryCount           = 0
            natGatewayDataProcessedGb      = 0
            recoveryServicesVaultCount     = 0
            backupVaultCount               = 0
            networkInterAzEgressGb         = 0
            anfFlexibleThroughputMiBps     = 0
            dcrDropProcessingGb            = 0
        }
        $parityCfg['unknownCeilings'] = @{
            'logAnalytics:PerGB2018' = 15.0
            'anf:capacityPoolTiB'    = 600.0
            'managedHsm:StandardB1'  = 3000.0
        }
        $psParity = Get-DeployCostEstimate -Config $parityCfg -PriceData $prices -RepoRoot $script:RepoRoot
        [decimal]$psParity.WrittenCostEstimate['totalCeilingUsd'] | Should -BeGreaterThan 0
        [decimal]$psParity.WrittenCostEstimate['hsmOverrunUsd'] | Should -BeGreaterThan 0
        [decimal]$psParity.WrittenCostEstimate['logAnalyticsOverrunUsd'] | Should -BeGreaterThan 0
        @($psParity.UnresolvedUnknowns) | Should -Be @('helperVm:Standard_D2ads_v5')

        $deployCoreJs = Join-Path $script:RepoRoot 'site/deploy/deploy-core.js'
        if (Test-Path -LiteralPath $deployCoreJs -PathType Leaf) {
            $cfgJson = $parityCfg | ConvertTo-Json -Depth 10 -Compress
            $jsParityScript = @'
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const D = require('./site/deploy/deploy-core.js');
const snap = JSON.parse(readFileSync('./site/deploy/retail-prices.snapshot.json', 'utf8'));
const cfg = JSON.parse(process.env.AVDOPS_PARITY_CFG);
const res = D.estimateCost(cfg, snap, { now: '2026-12-24T05:00:00Z', informedConsentChecked: true });
console.log(JSON.stringify({
  horizonUsd: res.horizonUsd,
  hsmRetentionDays: res.hsmRetentionDays,
  hsmOverrunUsd: res.hsmOverrunUsd,
  logAnalyticsOverrunUsd: res.logAnalyticsOverrunUsd,
  maxCleanupOverrunUsd: res.maxCleanupOverrunUsd,
  totalCeilingUsd: res.totalCeilingUsd,
  unresolvedUnknowns: res.unresolvedUnknowns,
  lines: res.lines.map((l) => ({ key: l.key, qty: l.qty }))
}));
'@
            Push-Location $script:RepoRoot
            $jsOut = try { $env:AVDOPS_PARITY_CFG = $cfgJson; $jsParityScript | & node --input-type=module - } finally { Remove-Item Env:AVDOPS_PARITY_CFG -ErrorAction SilentlyContinue; Pop-Location }
            $LASTEXITCODE | Should -Be 0
            $jsParity = $jsOut | ConvertFrom-Json
            [decimal]$psParity.WrittenCostEstimate['horizonUsd'] | Should -Be ([math]::Round([decimal]$jsParity.horizonUsd, 2))
            [int]$psParity.HsmRetentionDays | Should -Be ([int]$jsParity.hsmRetentionDays)
            [decimal]$psParity.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be ([math]::Round([decimal]$jsParity.hsmOverrunUsd, 2))
            [decimal]$psParity.WrittenCostEstimate['logAnalyticsOverrunUsd'] | Should -Be ([math]::Round([decimal]$jsParity.logAnalyticsOverrunUsd, 2))
            [decimal]$psParity.WrittenCostEstimate['maxCleanupOverrunUsd'] | Should -Be ([math]::Round([decimal]$jsParity.maxCleanupOverrunUsd, 2))
            [decimal]$psParity.WrittenCostEstimate['totalCeilingUsd'] | Should -Be ([math]::Round([decimal]$jsParity.totalCeilingUsd, 2))
            @($psParity.UnresolvedUnknowns) | Should -Be @($jsParity.unresolvedUnknowns)
            @($psParity.Lines | ForEach-Object { "$($_['meterKey']):$($_['qty'])" } | Sort-Object) | Should -Be @(
                $jsParity.lines | ForEach-Object { "$($_.key):$($_.qty)" } | Sort-Object
            )
        }
    }

    It 'enforces Gate 2 regressions: lab purge protection lock, no HSM-to-KV retention fallback, 0.023 double precision, $3/hr HSM floor with small ceiling warnings, and fail-closed overrides' {
        $baseCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $now = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $prices = Get-DeployPrices -Config $baseCfg -NowUtc $now -RepoRoot $script:RepoRoot

        # 1. Lab config with keyVaultEnablePurgeProtection = $true emits $true and forces retention 90
        $outDir = New-IsolatedTempDir -Prefix 'avdops-gate2-'
        try {
            $stageDir = Join-Path $outDir 'staging'
            [void](New-HardenedDirectory -Path $stageDir)
            $hsmTpl = @{ parameters = @{ keyVaultRetentionInDays = @{ type = 'int' }; hsmRetentionDays = @{ type = 'int' }; dailyQuotaGb = @{ type = 'number' } } }
            foreach ($st in @('sharedServices', 'standard')) {
                $lpCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
                $lpCfg['path'] = 'standard'
                $lpCfg['isLab'] = $true
                $lpCfg['reuseExistingKeyVault'] = $false
                $lpCfg['keyVaultEnablePurgeProtection'] = $true
                $lpCfg['keyVaultRetentionInDays'] = 14
                $lpCfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
                $lpPath = New-InertParametersFile -Stage $st -Config $lpCfg -StagingDirectory $stageDir -TemplateJson $hsmTpl -RepoRoot $script:RepoRoot
                $lpDoc = Read-DeployJsonSafe -Path $lpPath
                $lpDoc['parameters']['keyVaultEnablePurgeProtection']['value'] | Should -BeTrue
                $lpDoc['parameters']['keyVaultRetentionInDays']['value'] | Should -Be 90
                $lpDoc['parameters']['hsmRetentionDays']['value'] | Should -Be 90
            }

            # 2. Omitted hsmRetentionDays does NOT fall back to keyVaultRetentionInDays < 90
            $noFbCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
            $noFbCfg['path'] = 'standard'
            $noFbCfg['isLab'] = $true
            $noFbCfg['reuseExistingKeyVault'] = $false
            $noFbCfg['keyVaultEnablePurgeProtection'] = $false
            $noFbCfg['keyVaultRetentionInDays'] = 14
            $noFbCfg['keyManagementDisks'] = 'CustomerManagedHSM'
            $noFbCfg['enableMonitoring'] = $false
            $noFbCfg.Remove('hsmRetentionDays') | Out-Null
            $noFbEst = Get-DeployCostEstimate -Config $noFbCfg -PriceData $prices -RepoRoot $script:RepoRoot
            $noFbEst.HsmRetentionDays | Should -Be 90
            $noFbEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 6480.0D

            # 3. [double]0.023 logAnalyticsDailyQuotaGb passes precision check cleanly
            $minQCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
            $minQCfg['enableMonitoring'] = $true
            $minQCfg['reuseExistingLogAnalyticsWorkspace'] = $false
            $minQCfg['logAnalyticsDailyQuotaGb'] = [double]0.023
            $minQEst = Get-DeployCostEstimate -Config $minQCfg -PriceData $prices -RepoRoot $script:RepoRoot
            ($minQEst.Lines | Where-Object { $_['meterKey'] -eq 'logAnalytics:PerGB2018' })['qty'] | Should -Be 0.713D
            $minQPath = New-InertParametersFile -Stage 'sharedServices' -Config $minQCfg -StagingDirectory $stageDir -TemplateJson $hsmTpl -RepoRoot $script:RepoRoot
            $minQDoc = Read-DeployJsonSafe -Path $minQPath
            [double]$minQDoc['parameters']['dailyQuotaGb']['value'] | Should -Be 0.023

            # 4. Small unknownCeilings['managedHsm:StandardB1'] = 10 enforces $3.00/hr floor AND triggers SmallCeilingWarnings
            $smallHsmCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
            $smallHsmCfg['path'] = 'standard'
            $smallHsmCfg['isLab'] = $true
            $smallHsmCfg['reuseExistingKeyVault'] = $false
            $smallHsmCfg['keyVaultEnablePurgeProtection'] = $false
            $smallHsmCfg['keyManagementDisks'] = 'CustomerManagedHSM'
            $smallHsmCfg['hsmRetentionDays'] = 7
            $smallHsmCfg['enableMonitoring'] = $false
            $smallHsmCfg['usageAssumptions'] = @{
                privateEndpointDataProcessedGb = 0
                privateDnsZoneCount            = 0
                privateDnsQueryCount           = 0
                natGatewayDataProcessedGb      = 0
                recoveryServicesVaultCount     = 0
                backupVaultCount               = 0
                networkInterAzEgressGb         = 0
            }
            $smallHsmCfg['unknownCeilings'] = @{ 'managedHsm:StandardB1' = 10.0 }
            $smallHsmEst = Get-DeployCostEstimate -Config $smallHsmCfg -PriceData $prices -RepoRoot $script:RepoRoot
            $smallHsmEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 504.0D
            @($smallHsmEst.SmallCeilingWarnings | Where-Object { $_ -match 'managedHsm:StandardB1' -and $_ -match '2016' }).Count | Should -Be 1
            { Confirm-SpendGate -EstimateResult $smallHsmEst -Config $smallHsmCfg -ApproveEstimate 25000 -ApproveEstimateDigest $smallHsmEst.EstimateDigest -ConfirmManagedHsmSoftDeleteBilling -GoBatchRef 'go batch lab01 $25000' -Unattended -NowUtc $now -RepoRoot $script:RepoRoot } | Should -Throw '*minFloorUsd*'

            # 5. Negative, NaN, Infinity, boolean, and non-numeric overrides fail closed
            foreach ($badLa in @(-1, [double]::NaN, [double]::PositiveInfinity, 'abc', $true)) {
                $badLaCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
                $badLaCfg['logAnalyticsOverrunUsd'] = $badLa
                { Get-DeployCostEstimate -Config $badLaCfg -PriceData $prices -RepoRoot $script:RepoRoot } | Should -Throw
            }
            foreach ($badShc in @(-1, [double]::NaN, [double]::PositiveInfinity, 'abc', $true)) {
                $badShcCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
                $badShcCfg['sessionHostCount'] = $badShc
                { Get-DeployCostEstimate -Config $badShcCfg -PriceData $prices -RepoRoot $script:RepoRoot } | Should -Throw
            }
            { Get-DeployCostEstimate -Config $baseCfg -PriceData $prices -RetryBufferUsd -1 -RepoRoot $script:RepoRoot } | Should -Throw '*RetryBufferUsd*'
        }
        finally {
            Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'enforces PR #1 Option 2: automated CustomerManaged $0 HSM overrun, sessionHostVmApplications guards, parameter forwarding, and helperVm/LA >= 0.5 parity' {
        $baseCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $now = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $prices = Get-DeployPrices -Config $baseCfg -NowUtc $now -RepoRoot $script:RepoRoot
        $roSub = '44444444-4444-4444-4444-444444444444'
        $vmApp1 = [ordered]@{
            packageReferenceId             = "/subscriptions/$($script:SubId)/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal1/applications/app1/versions/1.0.0"
            order                          = 1
            treatFailureAsDeploymentFailure = $true
        }
        $vmAppRo = [ordered]@{
            packageReferenceId             = "/subscriptions/$roSub/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal2/applications/app2/versions/2.1.0"
            order                          = 2
            treatFailureAsDeploymentFailure = $false
        }

        # 1. Automated + CustomerManaged yields $0 HSM overrun, no managedHsm:StandardB1 unknown, unconditional helperVm, and dailyQuotaGb >= 0.5
        $autoCm = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $autoCm['schema'] = 'deploy-config/v2'
        $autoCm['path'] = 'automated'
        $autoCm['isLab'] = $true
        $autoCm['keyManagementDisks'] = 'CustomerManaged'
        $autoCm['fslogixKeyManagementStorage'] = 'PlatformManaged'
        $autoCm['enableMonitoring'] = $true
        $autoCm['reuseExistingLogAnalyticsWorkspace'] = $false
        $autoCm['readOnlyPlatformSubscriptions'] = @($roSub)
        $autoCm['sessionHostVmApplications'] = @($vmApp1, $vmAppRo)
        $autoCm['unknownCeilings'] = @{
            'logAnalytics:PerGB2018'      = 15.0
            'helperVm:Standard_D2ads_v5'  = 100.0
            'privateEndpoint:DataProcessed' = 0.0
            'natGateway:DataProcessed'    = 0.0
            'network:InterAzEgress'       = 0.0
            'dcr:DropProcessing'          = 0.0
        }

        $cmEst = Get-DeployCostEstimate -Config $autoCm -PriceData $prices -RepoRoot $script:RepoRoot
        $cmEst.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 0.0D
        $cmEst.UnresolvedUnknowns | Should -Not -Contain 'managedHsm:StandardB1'
        ($cmEst.Lines | Where-Object { $_['meterKey'] -eq 'helperVm:Standard_D2ads_v5' })['qty'] | Should -Be 1
        ($cmEst.Lines | Where-Object { $_['meterKey'] -eq 'disk:P10_LRS' })['qty'] | Should -Be 2
        ($cmEst.Lines | Where-Object { $_['meterKey'] -eq 'logAnalytics:PerGB2018' })['qty'] | Should -Be 15.5D
        ($cmEst.Warnings -join "`n") | Should -Match 'pre-PATCH'

        # Automated lab monitoring rejects dailyQuotaGb < 0.5
        $lowLa = Read-DeployJsonSafe -RawText ($autoCm | ConvertTo-Json -Depth 10)
        $lowLa['logAnalyticsDailyQuotaGb'] = 0.05
        { Get-DeployCostEstimate -Config $lowLa -PriceData $prices -RepoRoot $script:RepoRoot } | Should -Throw '*0.5*'

        # CustomerManagedHSM on automated remains HSM-gated with 90-day retention
        $autoHsm = Read-DeployJsonSafe -RawText ($autoCm | ConvertTo-Json -Depth 10)
        $autoHsm['keyManagementDisks'] = 'CustomerManagedHSM'
        $autoHsm['hsmRetentionDays'] = 7
        $autoHsm['enableMonitoring'] = $false
        $hsmEst = Get-DeployCostEstimate -Config $autoHsm -PriceData $prices -RepoRoot $script:RepoRoot
        $hsmEst.HsmRetentionDays | Should -Be 90
        $hsmEst.UnresolvedUnknowns | Should -Contain 'managedHsm:StandardB1'

        # 2. New-InertParametersFile forwards sessionHostVmApplications, enableMonitoring, and deployFSLogixStorage when declared
        $stageDir = Join-Path $TestDrive 'pr1-inert-forward'
        [void](New-HardenedDirectory -Path $stageDir)
        $autoTpl = @{
            parameters = @{
                keyVaultRetentionInDays    = @{ type = 'int' }
                dailyQuotaGb               = @{ type = 'string' }
                enableMonitoring           = @{ type = 'bool' }
                deployFSLogixStorage       = @{ type = 'bool' }
                sessionHostVmApplications  = @{ type = 'array' }
            }
        }
        $autoCm['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $autoParamPath = New-InertParametersFile -Stage 'automated' -Config $autoCm -StagingDirectory $stageDir -TemplateJson $autoTpl -RepoRoot $script:RepoRoot
        $autoParamDoc = Read-DeployJsonSafe -Path $autoParamPath
        $autoParamDoc['parameters']['keyManagementDisks']['value'] | Should -Be 'CustomerManaged'
        $autoParamDoc['parameters']['enableMonitoring']['value'] | Should -BeTrue
        $autoParamDoc['parameters']['deployFSLogixStorage']['value'] | Should -BeTrue
        $autoParamDoc['parameters']['sessionHostVmApplications']['value'].Count | Should -Be 2
        [double]$autoParamDoc['parameters']['dailyQuotaGb']['value'] | Should -Be 0.5

        $stdCm = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $stdCm['path'] = 'standard'
        $stdCm['keyManagementDisks'] = 'CustomerManaged'
        $stdCm['enableMonitoring'] = $false
        $stdCm['deployFSLogixStorage'] = $false
        $stdCm['existingSubnetResourceId'] = $autoCm['existingSubnetResourceId']
        $stdParamPath = New-InertParametersFile -Stage 'standard' -Config $stdCm -StagingDirectory $stageDir -TemplateJson $autoTpl -RepoRoot $script:RepoRoot
        $stdParamDoc = Read-DeployJsonSafe -Path $stdParamPath
        $stdParamDoc['parameters']['keyManagementDisks']['value'] | Should -Be 'CustomerManaged'
        $stdParamDoc['parameters']['enableMonitoring']['value'] | Should -BeFalse
        $stdParamDoc['parameters']['deployFSLogixStorage']['value'] | Should -BeFalse
        $stdParamDoc['parameters'].Contains('sessionHostVmApplications') | Should -BeFalse

        # 3. sessionHostVmApplications semantic & schema validation guards
        { Test-SessionHostVmApplications -SessionHostVmApplications @($vmApp1) -Path 'standard' -ApprovedSubscriptions @($script:SubId) } | Should -Throw '*automated*'
        { New-InertParametersFile -Stage 'poc' -Config @{ path = 'poc'; keyManagementDisks = 'CustomerManaged'; identifier = 'avd'; virtualMachineNamePrefix = 'avdsh'; approvedSubscriptions = @($script:SubId); targetSubscriptionId = $script:SubId; labRunId = 'lab-1'; teardownDeadlineUtc = '2027-01-15T00:00:00Z'; isLab = $true } -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*CustomerManaged*poc*'
        { Test-SessionHostVmApplications -SessionHostVmApplications @(@{ packageReferenceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal1/applications/app1/versions/latest"; order = 1; treatFailureAsDeploymentFailure = $true }) -Path 'automated' -ApprovedSubscriptions @($script:SubId) } | Should -Throw '*SemVer*'
        { Test-SessionHostVmApplications -SessionHostVmApplications @(@{ packageReferenceId = "/subscriptions/99999999-9999-9999-9999-999999999999/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal1/applications/app1/versions/1.0.0"; order = 1; treatFailureAsDeploymentFailure = $true }) -Path 'automated' -ApprovedSubscriptions @($script:SubId) -ReadOnlyPlatformSubscriptions @($roSub) } | Should -Throw '*approvedSubscriptions*'
        { Test-SessionHostVmApplications -SessionHostVmApplications @($vmApp1, @{ packageReferenceId = $vmAppRo['packageReferenceId']; order = 1; treatFailureAsDeploymentFailure = $false }) -Path 'automated' -ApprovedSubscriptions @($script:SubId) -ReadOnlyPlatformSubscriptions @($roSub) } | Should -Throw '*Duplicate order*'
        { Test-SessionHostVmApplications -SessionHostVmApplications @($vmApp1, @{ packageReferenceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal1/applications/app1/versions/2.0.0"; order = 2; treatFailureAsDeploymentFailure = $false }) -Path 'automated' -ApprovedSubscriptions @($script:SubId) } | Should -Throw '*Duplicate Gallery application definition ID*'

        # 4. Callouts recommend CustomerManaged on automated
        $retailSnap = Read-DeployJsonSafe -Path (Join-Path $script:SourceDeployDir 'retail-prices.snapshot.json')
        $callouts = Get-ExpensiveComponentCallouts -Config $autoHsm -RetailSnapshot $retailSnap
        @($callouts | Where-Object { $_['recommendedAlternative'] -eq 'keyManagementDisks: "CustomerManaged"' }).Count | Should -Be 1
    }
}

Describe '7. Hardened Git Checkout Guard (Test-FederalAvdCheckout)' {
    BeforeAll {
        $script:GitTemp = New-IsolatedTempDir -Prefix 'avdops-git-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:GitTemp) {
            Remove-Item -LiteralPath $script:GitTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'verifies clean pinned checkout and rejects forbidden local git config, wrong origin, dirty tree, assume-unchanged, and .git file' {
        $caseDir = Join-Path $script:GitTemp 'valid-case'
        [void][System.IO.Directory]::CreateDirectory($caseDir)
        $mockRepo = New-MockFederalAvdRepo -BaseDir $caseDir

        $res = Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly
        $res.Verified | Should -BeTrue
        $res.HeadSha | Should -Be $mockRepo.CommitSha

        # Forbidden local git config (url.*.insteadOf, includeIf.*, core.sshCommand)
        & git -C $mockRepo.RepoDir config --local 'url.https://evil.example/.insteadOf' 'https://github.com/'
        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*Forbidden local git config*'
        & git -C $mockRepo.RepoDir config --local --unset 'url.https://evil.example/.insteadOf'

        & git -C $mockRepo.RepoDir config --local 'includeif.gitdir:foo.path' 'evil.cfg'
        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*Forbidden local git config*'
        & git -C $mockRepo.RepoDir config --local --unset 'includeif.gitdir:foo.path'

        & git -C $mockRepo.RepoDir config --local 'core.sshCommand' 'evil-cmd'
        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*Forbidden local git config*'
        & git -C $mockRepo.RepoDir config --local --unset 'core.sshCommand'

        # assume-unchanged index flag
        & git -C $mockRepo.RepoDir update-index --assume-unchanged 'deployments/hostpoolPoc/hostpoolPoc.json'
        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*assume-unchanged*'
        & git -C $mockRepo.RepoDir update-index --no-assume-unchanged 'deployments/hostpoolPoc/hostpoolPoc.json'

        # Dirty working tree
        $dirtyFile = Join-Path $mockRepo.RepoDir 'deployments/hostpoolPoc/extra.ps1'
        [System.IO.File]::WriteAllText($dirtyFile, 'Write-Host 1')
        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*dirty*'
        Remove-Item -LiteralPath $dirtyFile -Force

        # Unexpected origin
        & git -C $mockRepo.RepoDir remote set-url origin 'https://github.com/evil/FederalAVD'
        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*Unexpected FederalAVD origin*'
        & git -C $mockRepo.RepoDir remote set-url origin 'https://github.com/Azure/FederalAVD'

        # .git file (gitdir:) instead of real directory
        $badGitDir = Join-Path $script:GitTemp 'gitfile-case'
        [void][System.IO.Directory]::CreateDirectory($badGitDir)
        [System.IO.File]::WriteAllText((Join-Path $badGitDir '.git'), 'gitdir: ../elsewhere')
        { Test-FederalAvdCheckout -FederalAvdPath $badGitDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*.git must be a real directory*'
    }

    It 'accepts Windows core.autocrlf=true CRLF checkout of LF blobs while still rejecting content tampering' -Skip:(-not $IsWindows) {
        $caseDir = Join-Path $script:GitTemp 'crlf-case'
        [void][System.IO.Directory]::CreateDirectory($caseDir)
        $mockRepo = New-MockFederalAvdRepo -BaseDir $caseDir

        $tplPath = Join-Path $mockRepo.RepoDir 'deployments/hostpoolPoc/hostpoolPoc.json'
        $origBytes = [System.IO.File]::ReadAllBytes($tplPath)
        $origText = [System.Text.Encoding]::UTF8.GetString($origBytes)
        $origText.Contains("`n") | Should -BeTrue
        $origText.Contains("`r`n") | Should -BeFalse

        # Simulate a Git for Windows default checkout (LF blob in index, CRLF bytes on disk).
        & git -C $mockRepo.RepoDir -c core.autocrlf=true rm --cached -r -q .
        $LASTEXITCODE | Should -Be 0
        & git -C $mockRepo.RepoDir -c core.autocrlf=true reset --hard -q HEAD
        $LASTEXITCODE | Should -Be 0

        if ($IsWindows) {
            $diskText = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($tplPath))
            $diskText.Contains("`r`n") | Should -BeTrue
        }

        $res = Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly
        $res.Verified | Should -BeTrue
        $res.HeadSha | Should -Be $mockRepo.CommitSha

        # Flip 1 printable ASCII byte while keeping exact file length and a non-racy LastWriteTimeUtc
        # so git status stat-cache treats the file as clean and only blob-hash verification catches it.
        $preTime = [System.DateTime]::UtcNow.AddSeconds(-5)
        [System.IO.File]::SetLastWriteTimeUtc($tplPath, $preTime)
        & git -C $mockRepo.RepoDir -c core.autocrlf=true update-index --refresh -q | Out-Null
        $preBytes = [System.IO.File]::ReadAllBytes($tplPath)
        $preTime = [System.IO.File]::GetLastWriteTimeUtc($tplPath)
        $tamperedText = [System.Text.Encoding]::UTF8.GetString($preBytes)
        $tamperedText = $tamperedText -replace 'Standard_D4ads_v5', 'Standard_D4ads_v6'
        $tamperedBytes = [System.Text.Encoding]::UTF8.GetBytes($tamperedText)
        $tamperedBytes.Length | Should -Be $preBytes.Length
        ($tamperedText -cne [System.Text.Encoding]::UTF8.GetString($preBytes)) | Should -BeTrue
        [System.IO.File]::WriteAllBytes($tplPath, $tamperedBytes)
        [System.IO.File]::SetLastWriteTimeUtc($tplPath, $preTime)

        { Test-FederalAvdCheckout -FederalAvdPath $mockRepo.RepoDir -RepoRoot $mockRepo.RepoRoot -OfflineOnly } | Should -Throw '*Blob hash mismatch*'
    }
}

Describe '8. Multi-Stage Execution, Recursive Op Capture, LA Cap, Resume, and Exit-Code Precedence' {
    BeforeAll {
        $script:RunTemp = New-IsolatedTempDir -Prefix 'avdops-run-'
        $script:MockRepo = New-MockFederalAvdRepo -BaseDir (Join-Path $script:RunTemp 'repo')
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:RunTemp) {
            Remove-Item -LiteralPath $script:RunTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'enforces exit-code precedence 1 > 4 > 3 > 2 > 0' {
        (Resolve-DeployExitCodePrecedence -CurrentCode 0 -CandidateCode 2) | Should -Be 2
        (Resolve-DeployExitCodePrecedence -CurrentCode 2 -CandidateCode 3) | Should -Be 3
        (Resolve-DeployExitCodePrecedence -CurrentCode 3 -CandidateCode 4) | Should -Be 4
        (Resolve-DeployExitCodePrecedence -CurrentCode 4 -CandidateCode 1) | Should -Be 1
        (Resolve-DeployExitCodePrecedence -CurrentCode 1 -CandidateCode 2) | Should -Be 1
    }

    It 'blocks WhatIf Delete/Modify on referenced resources, captures recursive RG ops, and enforces LA 0.05/30 read-back' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:MockRepo.CommitSha
        $cfg['existingVnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-ext/providers/Microsoft.Network/virtualNetworks/vnet-ext"
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-ext/providers/Microsoft.Network/virtualNetworks/vnet-ext/subnets/snet-hp"
        $outDir = Join-Path $script:RunTemp 'stage-test'
        [void](New-HardenedDirectory -Path $outDir)
        $cpPath = Join-Path $outDir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:RunTemp 'hmac-keys'
        $ctx = New-MockAzContext
        $checkout = Test-FederalAvdCheckout -FederalAvdPath $script:MockRepo.RepoDir -RepoRoot $script:MockRepo.RepoRoot -OfflineOnly

        $cpData = [ordered]@{
            schema                 = 'deploy-checkpoint/v1'
            labRunId               = $cfg['labRunId']
            federalAvdRef          = $script:MockRepo.CommitSha
            path                   = 'standard'
            cloud                  = 'commercial'
            tenantId               = $script:TenantId
            approvedSubscriptions  = @($script:SubId)
            isLab                  = $true
            teardownDeadlineUtc    = $cfg['teardownDeadlineUtc']
            resolvedConfig         = $cfg
            resolvedConfigDigest   = (Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg))
            estimateDigest         = ('a' * 64)
            startedAtUtc           = '2026-12-24T04:00:00Z'
            stages                 = @()
            createdResourceGroups  = @()
            taggedOwnedResources   = @()
            roleAssignmentIds      = @()
            roleDefinitionIds      = @()
            policyAssignmentIds    = @()
            policyDefinitionIds    = @()
            locksCreated           = @()
            keyVaults              = @()
            managedHsms            = @()
            blockedResources       = @()
            blockedResourceGroups  = @()
            completedTeardownSteps = @()
            writtenCostEstimate    = (Read-DeployJsonSafe -Path $script:ValidCheckpointFixture)['writtenCostEstimate']
        }

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } }
        }
        Mock -ModuleName FederalAvdDeploy Set-AzContext { $ctx }

        # WhatIf fail-closed gates: null, non-Succeeded status, Error masking, Delete, and referenced-not-owned Modify (+ empty-$resId negative check)
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/d1"; Outputs = @{} }
        }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { $null }
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*returned null*'

        foreach ($badStatus in @('Failed', '')) {
            $statusVal = $badStatus
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
                [pscustomobject]@{ Status = $statusVal; Changes = @() }
            }.GetNewClosure()
            {
                Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                    -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                    -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
            } | Should -Throw '*is not Succeeded*'
        }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{
                Status  = 'Failed'
                Error   = [pscustomobject]@{ Code = "InvalidTemplate`e[31m"; Message = 'secret leak password=WhatIfTopSecret999!' }
                Changes = @()
            }
        }
        $errThrown = $null
        try {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        }
        catch { $errThrown = $_.Exception.Message }
        $errThrown | Should -Match 'WhatIf check failed'
        $errThrown | Should -Not -Match 'WhatIfTopSecret999'
        $errThrown | Should -Not -Match "`e"

        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{
                Status  = 'Succeeded'
                Changes = @([pscustomobject]@{ ChangeType = 'Delete'; FullyQualifiedResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-ext" })
            }
        }
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*WhatIf reported unexpected Delete*'

        # Referenced-not-owned Modify blocks for existingVnetResourceId, existingSubnetResourceId, and existingLogAnalyticsWorkspaceResourceId
        $laRefId = "/subscriptions/$($script:SubId)/resourceGroups/rg-ext/providers/Microsoft.OperationalInsights/workspaces/law-ext"
        $cfgWithLa = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 12)
        $cfgWithLa['existingLogAnalyticsWorkspaceResourceId'] = $laRefId
        foreach ($refTarget in @($cfgWithLa['existingVnetResourceId'], $cfgWithLa['existingSubnetResourceId'], $laRefId)) {
            $upperTarget = $refTarget.ToUpperInvariant()
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
                [pscustomobject]@{
                    Status  = 'Succeeded'
                    Changes = @([pscustomobject]@{ ChangeType = 'Modify'; FullyQualifiedResourceId = $upperTarget })
                }
            }.GetNewClosure()
            {
                Invoke-FederalAvdStage -Stage 'standard' -Config $cfgWithLa -CheckoutInfo $checkout -PinnedContext $ctx `
                    -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                    -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
            } | Should -Throw '*WhatIf reported Modify on referenced-not-owned resource*'
        }

        # H3: Unsupported and blank ChangeType fail closed in -Unattended
        foreach ($badType in @('Unsupported', '')) {
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
                [pscustomobject]@{
                    Status  = 'Succeeded'
                    Changes = @([pscustomobject]@{ ChangeType = $badType; FullyQualifiedResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp" })
                }
            }.GetNewClosure()
            {
                Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                    -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                    -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
            } | Should -Throw '*unsupported or unknown change type*'
        }

        # M1: Child subnet under existingVnetResourceId, parent VNet of existingSubnetResourceId, and trailing slash
        $vnetId = "/subscriptions/$($script:SubId)/resourceGroups/rg-ext/providers/Microsoft.Network/virtualNetworks/vnet-ext"
        $subnetId = "$vnetId/subnets/snet-hp"
        $cfgRefs = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 12)
        $cfgRefs['existingVnetResourceId'] = "$vnetId/"
        $cfgRefs['existingSubnetResourceId'] = $subnetId
        foreach ($targetId in @("$vnetId/subnets/snet-other", $vnetId, "$subnetId/")) {
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
                [pscustomobject]@{
                    Status  = 'Succeeded'
                    Changes = @([pscustomobject]@{ ChangeType = 'Modify'; FullyQualifiedResourceId = $targetId })
                }
            }.GetNewClosure()
            {
                Invoke-FederalAvdStage -Stage 'standard' -Config $cfgRefs -CheckoutInfo $checkout -PinnedContext $ctx `
                    -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                    -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
            } | Should -Throw '*WhatIf reported Modify on referenced-not-owned resource*'
        }

        # M2: Modify with empty/null resourceId MUST fail closed when existing*ResourceId IS configured
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{
                Status  = 'Succeeded'
                Changes = @([pscustomobject]@{ ChangeType = 'Modify'; FullyQualifiedResourceId = $null; RelativeResourceId = '' })
            }
        }
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfgRefs -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*Modify with empty resource ID*'

        # Negative test: Modify with empty/null resourceId when existing*ResourceId is omitted must NOT false-positive
        $noRefDir = Join-Path $script:RunTemp 'stage-noref-modify'
        [void](New-HardenedDirectory -Path $noRefDir)
        $noRefCpPath = Join-Path $noRefDir 'deploy-checkpoint.json'
        $noRefCfg = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 12)
        $noRefCfg.Remove('existingVnetResourceId') | Out-Null
        $noRefCfg.Remove('existingSubnetResourceId') | Out-Null
        $noRefCfg.Remove('existingLogAnalyticsWorkspaceResourceId') | Out-Null
        $noRefCp = Read-DeployJsonSafe -RawText ($cpData | ConvertTo-Json -Depth 12)
        $noRefCp['stages'] = @()
        $noRefCp['outputs'] = @{ subnetResourceIds = @("/subscriptions/$($script:SubId)/resourceGroups/rg-ext/providers/Microsoft.Network/virtualNetworks/vnet-ext/subnets/snet-hp") }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{
                Status  = 'Succeeded'
                Changes = @([pscustomobject]@{ ChangeType = 'Modify'; FullyQualifiedResourceId = $null; RelativeResourceId = '' })
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @() }
        $noRefOut = Invoke-FederalAvdStage -Stage 'standard' -Config $noRefCfg -CheckoutInfo $checkout -PinnedContext $ctx `
            -OutputPath $noRefDir -CheckpointPath $noRefCpPath -CheckpointData $noRefCp `
            -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        $noRefOut['status'] | Should -Be 'succeeded'

        # Valid deployment + recursive RG operation capture + Log Analytics 0.05/30 read-back failure vs success
        $laWsId = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp/providers/Microsoft.OperationalInsights/workspaces/law-lab"
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId             = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1" }
                    hostResourceGroupId            = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp" }
                    logAnalyticsWorkspaceResourceId = @{ Value = $laWsId }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @(
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp/providers/Microsoft.Resources/deployments/nested-hp" }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroupDeploymentOperation {
            @(
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1" },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp/providers/Microsoft.KeyVault/vaults/kv-lab-01" },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-nested-01" }
            )
        }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        $script:LaPatchCalls = [System.Collections.Generic.List[string]]::new()
        $script:LaPatchStatus = 200
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'PATCH' -and $Path -match '/providers/Microsoft\.OperationalInsights/workspaces/') {
                $script:LaPatchCalls.Add("$Path|$Payload")
                return [pscustomobject]@{ StatusCode = $script:LaPatchStatus; Content = '{}' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{}' }
        }

        # LA PATCH HTTP 400 fails closed
        $script:LaPatchStatus = 400
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 0.05 }; RetentionInDays = 30 }
        }
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*HTTP 400*'

        # LA read-back mismatch triggers hard blocker
        $script:LaPatchStatus = 200
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 1.0 }; RetentionInDays = 30 }
        }
        $cpData['stages'] = @()
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*dailyQuotaGb=0.05*'

        # LA read-back passes cleanly via REST PATCH with fractional 0.05 float and persists recursive RG resources + outputs
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 0.05 }; RetentionInDays = 30 }
        }
        $cpData['stages'] = @()
        $stageOut = Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
            -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
            -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot

        $script:LaPatchCalls.Count | Should -BeGreaterOrEqual 1
        $lastLaPatch = $script:LaPatchCalls[$script:LaPatchCalls.Count - 1]
        $lastLaPatch | Should -Match 'api-version=2023-09-01'
        $lastLaPatch | Should -Match '"dailyQuotaGb":0\.05'
        $lastLaPatch | Should -Match '"retentionInDays":30'

        # Custom logAnalyticsDailyQuotaGb (0.5 GB/day) patches and verifies read-back against 0.5
        $customLaCfg = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 12)
        $customLaCfg['logAnalyticsDailyQuotaGb'] = 0.5
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 0.05 }; RetentionInDays = 30 }
        }
        $cpData['stages'] = @()
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $customLaCfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*dailyQuotaGb=0.5*'

        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 0.5 }; RetentionInDays = 30 }
        }
        $cpData['stages'] = @()
        $customStageOut = Invoke-FederalAvdStage -Stage 'standard' -Config $customLaCfg -CheckoutInfo $checkout -PinnedContext $ctx `
            -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData `
            -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        $customStageOut['status'] | Should -Be 'succeeded'
        $customLaPatch = $script:LaPatchCalls[$script:LaPatchCalls.Count - 1]
        $customLaPatch | Should -Match '"dailyQuotaGb":0\.5'
        $customLaPatch | Should -Match '"retentionInDays":30'

        $stageOut['status'] | Should -Be 'succeeded'
        $cpData['createdResourceGroups'] | Should -Contain "/subscriptions/$($script:SubId)/resourceGroups/rg-lab-hp"
        $cpData['roleAssignmentIds'] | Should -Contain "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-nested-01"
        $cpData['keyVaults'].Count | Should -BeGreaterThan 0
        Test-Path -LiteralPath $cpPath | Should -BeTrue

        # Automated path refuses pure PlatformManaged (upstream automatedHostPool.bicep omits it)
        $badAutoCfg = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 12)
        $badAutoCfg['path'] = 'automated'
        $badAutoCfg['keyManagementDisks'] = 'PlatformManaged'
        {
            [void](New-InertParametersFile -Stage 'automated' -Config $badAutoCfg -StagingDirectory $outDir -RepoRoot $script:MockRepo.RepoRoot)
        } | Should -Throw "*PlatformManaged*automated*"

        # try/finally partial capture + TaggedOwnedResources tagging in Step 1 non-created RG when deployment throws mid-stage
        $partialDir = Join-Path $script:RunTemp 'stage-partial'
        [void](New-HardenedDirectory -Path $partialDir)
        $partialCpPath = Join-Path $partialDir 'deploy-checkpoint.json'
        $partialCp = Read-DeployJsonSafe -RawText ($cpData | ConvertTo-Json -Depth 12)
        $partialCp['stages'] = @()
        $partialCp['createdResourceGroups'] = @()
        $partialCp['taggedOwnedResources'] = @()
        $script:TaggedTargets = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            throw 'Simulated mid-deployment ARM error'
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @(
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-step1-existing/providers/Microsoft.Network/privateEndpoints/pe-owned" }
            )
        }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $script:TaggedTargets.Add($ResourceId) }
        {
            Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $partialDir -CheckpointPath $partialCpPath -CheckpointData $partialCp `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*Simulated mid-deployment ARM error*'
        $script:TaggedTargets | Should -Contain "/subscriptions/$($script:SubId)/resourceGroups/rg-step1-existing/providers/Microsoft.Network/privateEndpoints/pe-owned"
        $persistedPartial = Read-DeployJsonSafe -Path $partialCpPath
        $persistedPartial['stages'][-1]['status'] | Should -Be 'failed'
    }

    It 'passes inert TemplateParameterFile plus dynamic SecureString params (no TemplateParameterObject), sets SkipTemplateParameterPrompt only without secrets, and fails closed on missing required params' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:MockRepo.CommitSha
        $paramDir = Join-Path $script:RunTemp 'stage-param-binding'
        [void](New-HardenedDirectory -Path $paramDir)
        $cpPath = Join-Path $paramDir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:RunTemp 'hmac-keys-params'
        $ctx = New-MockAzContext
        $checkout = Test-FederalAvdCheckout -FederalAvdPath $script:MockRepo.RepoDir -RepoRoot $script:MockRepo.RepoRoot -OfflineOnly

        $cpBase = [ordered]@{
            schema                 = 'deploy-checkpoint/v1'
            labRunId               = $cfg['labRunId']
            federalAvdRef          = $script:MockRepo.CommitSha
            path                   = 'standard'
            cloud                  = 'commercial'
            tenantId               = $script:TenantId
            approvedSubscriptions  = @($script:SubId)
            isLab                  = $true
            teardownDeadlineUtc    = $cfg['teardownDeadlineUtc']
            resolvedConfig         = $cfg
            resolvedConfigDigest   = (Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg))
            estimateDigest         = ('b' * 64)
            startedAtUtc           = '2026-12-24T04:00:00Z'
            stages                 = @()
            outputs                = @{ subnetResourceIds = @("/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp") }
            createdResourceGroups  = @()
            taggedOwnedResources   = @()
            roleAssignmentIds      = @()
            roleDefinitionIds      = @()
            policyAssignmentIds    = @()
            policyDefinitionIds    = @()
            locksCreated           = @()
            keyVaults              = @()
            managedHsms            = @()
            blockedResources       = @()
            blockedResourceGroups  = @()
            completedTeardownSteps = @()
            writtenCostEstimate    = (Read-DeployJsonSafe -Path $script:ValidCheckpointFixture)['writtenCostEstimate']
        }

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        # 1. Stage WITH secrets (standard): dynamic SecureString splatting, no TemplateParameterObject, no SkipTemplateParameterPrompt
        $script:CapturedWiSec = $null
        $script:CapturedDepSec = $null
        $script:CapturedWiSecDoc = $null
        $script:CapturedDepSecDoc = $null
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            $script:CapturedWiSec = @{
                TemplateParameterFile       = $TemplateParameterFile
                TemplateParameterObject     = $TemplateParameterObject
                SkipTemplateParameterPrompt = [bool]$SkipTemplateParameterPrompt
                virtualMachineAdminUserName = $virtualMachineAdminUserName
                virtualMachineAdminPassword = $virtualMachineAdminPassword
            }
            if (-not [string]::IsNullOrWhiteSpace($TemplateParameterFile) -and (Test-Path -LiteralPath $TemplateParameterFile)) {
                $script:CapturedWiSecDoc = Read-DeployJsonSafe -Path $TemplateParameterFile
            }
            [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            $script:CapturedDepSec = @{
                TemplateParameterFile       = $TemplateParameterFile
                TemplateParameterObject     = $TemplateParameterObject
                SkipTemplateParameterPrompt = [bool]$SkipTemplateParameterPrompt
                virtualMachineAdminUserName = $virtualMachineAdminUserName
                virtualMachineAdminPassword = $virtualMachineAdminPassword
            }
            if (-not [string]::IsNullOrWhiteSpace($TemplateParameterFile) -and (Test-Path -LiteralPath $TemplateParameterFile)) {
                $script:CapturedDepSecDoc = Read-DeployJsonSafe -Path $TemplateParameterFile
            }
            [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"; Outputs = @{} }
        }

        $resSec = Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
            -OutputPath $paramDir -CheckpointPath $cpPath -CheckpointData $cpBase `
            -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        $resSec['status'] | Should -Be 'succeeded'

        foreach ($cap in @($script:CapturedWiSec, $script:CapturedDepSec)) {
            $cap['TemplateParameterObject'] | Should -BeNullOrEmpty
            $cap['TemplateParameterFile'] | Should -Not -BeNullOrEmpty
            [bool]$cap['SkipTemplateParameterPrompt'] | Should -BeFalse
            $cap['virtualMachineAdminUserName'] | Should -BeOfType [System.Security.SecureString]
            $cap['virtualMachineAdminPassword'] | Should -BeOfType [System.Security.SecureString]
        }
        foreach ($doc in @($script:CapturedWiSecDoc, $script:CapturedDepSecDoc)) {
            $doc | Should -Not -BeNullOrEmpty
            $doc['parameters'].Contains('virtualMachineAdminUserName') | Should -BeFalse
            $doc['parameters'].Contains('virtualMachineAdminPassword') | Should -BeFalse
        }

        # 2. Stage WITHOUT secrets (networking): SkipTemplateParameterPrompt = $true, no TemplateParameterObject
        $netDir = Join-Path $script:RunTemp 'stage-param-binding-net'
        [void](New-HardenedDirectory -Path $netDir)
        $netCpPath = Join-Path $netDir 'deploy-checkpoint.json'
        $netCp = Read-DeployJsonSafe -RawText ($cpBase | ConvertTo-Json -Depth 12)
        $netCp['stages'] = @()
        $script:CapturedWiNet = $null
        $script:CapturedDepNet = $null
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            $script:CapturedWiNet = @{
                TemplateParameterFile       = $TemplateParameterFile
                TemplateParameterObject     = $TemplateParameterObject
                SkipTemplateParameterPrompt = [bool]$SkipTemplateParameterPrompt
            }
            [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            $script:CapturedDepNet = @{
                TemplateParameterFile       = $TemplateParameterFile
                TemplateParameterObject     = $TemplateParameterObject
                SkipTemplateParameterPrompt = [bool]$SkipTemplateParameterPrompt
            }
            [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"; Outputs = @{} }
        }

        $resNet = Invoke-FederalAvdStage -Stage 'networking' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
            -OutputPath $netDir -CheckpointPath $netCpPath -CheckpointData $netCp `
            -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        $resNet['status'] | Should -Be 'succeeded'

        foreach ($cap in @($script:CapturedWiNet, $script:CapturedDepNet)) {
            $cap['TemplateParameterObject'] | Should -BeNullOrEmpty
            $cap['TemplateParameterFile'] | Should -Not -BeNullOrEmpty
            [bool]$cap['SkipTemplateParameterPrompt'] | Should -BeTrue
        }

        # 3. Missing required template parameter (no defaultValue) fails closed before WhatIf or deploy
        $badTpl = Read-DeployJsonSafe -RawText ($checkout.VerifiedTemplates['networking'].TemplateJson | ConvertTo-Json -Depth 32)
        $badTpl['parameters']['missingReqParam'] = @{ type = 'string' }
        $badVerified = @{} + $checkout.VerifiedTemplates
        $badVerified['networking'] = [pscustomobject]@{
            FullPath     = $checkout.VerifiedTemplates['networking'].FullPath
            TemplateJson = $badTpl
        }
        $badCheckout = [pscustomobject]@{
            HeadSha           = $checkout.HeadSha
            VerifiedTemplates = $badVerified
        }
        $badDir = Join-Path $script:RunTemp 'stage-param-binding-missing'
        [void](New-HardenedDirectory -Path $badDir)
        $badCpPath = Join-Path $badDir 'deploy-checkpoint.json'
        $badCp = Read-DeployJsonSafe -RawText ($cpBase | ConvertTo-Json -Depth 12)
        $badCp['stages'] = @()
        $script:CalledAfterMissing = 0
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { $script:CalledAfterMissing++; [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment { $script:CalledAfterMissing++; [pscustomobject]@{ Id = 'd'; Outputs = @{} } }

        {
            Invoke-FederalAvdStage -Stage 'networking' -Config $cfg -CheckoutInfo $badCheckout -PinnedContext $ctx `
                -OutputPath $badDir -CheckpointPath $badCpPath -CheckpointData $badCp `
                -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*missing required template parameter*missingReqParam*'
        $script:CalledAfterMissing | Should -Be 0
    }

    It 'alerts and recommends -Teardown -Resume without destructive cleanup when post-creation LA quota patching fails' {
        $laFailDir = Join-Path $script:RunTemp 'stage-la-alert'
        [void](New-HardenedDirectory -Path $laFailDir)
        $laCpPath = Join-Path $laFailDir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:RunTemp 'hmac-la-alert'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:MockRepo.CommitSha
        $cfg['enableMonitoring'] = $true
        $cfg['reuseExistingLogAnalyticsWorkspace'] = $false
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $ctx = New-MockAzContext
        $checkout = Test-FederalAvdCheckout -FederalAvdPath $script:MockRepo.RepoDir -RepoRoot $script:MockRepo.RepoRoot -OfflineOnly
        $cpBase = [ordered]@{
            schema                 = 'deploy-checkpoint/v1'
            labRunId               = [string]$cfg['labRunId']
            federalAvdRef          = $checkout.HeadSha
            path                   = 'standard'
            cloud                  = 'commercial'
            tenantId               = $script:TenantId
            approvedSubscriptions  = @($script:SubId)
            isLab                  = $true
            teardownDeadlineUtc    = [string]$cfg['teardownDeadlineUtc']
            resolvedConfig         = $cfg
            resolvedConfigDigest   = (Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg))
            estimateDigest         = ('a' * 64)
            stages                 = @()
            createdResourceGroups  = @()
            taggedOwnedResources   = @()
            roleAssignmentIds      = @()
            roleDefinitionIds      = @()
            policyAssignmentIds    = @()
            policyDefinitionIds    = @()
            locksCreated           = @()
            keyVaults              = @()
            managedHsms            = @()
            blockedResources       = @()
            blockedResourceGroups  = @()
            completedTeardownSteps = @()
            writtenCostEstimate    = (Read-DeployJsonSafe -Path $script:ValidCheckpointFixture)['writtenCostEstimate']
        }

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        $laId = "/subscriptions/$($script:SubId)/resourceGroups/rg-ss/providers/Microsoft.OperationalInsights/workspaces/law-01"
        $script:AutoDeleteCalled = $false

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{ logAnalyticsWorkspaceResourceId = @{ Value = $laId } }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-ss" }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 500; Content = 'QuotaPatchFailed' } }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $script:AutoDeleteCalled = $true }
        Mock -ModuleName FederalAvdDeploy Remove-AzOperationalInsightsWorkspace { $script:AutoDeleteCalled = $true }

        $logPath = Initialize-DeployLogger -OutputPath $laFailDir
        $threwLa = $false
        $warns = @()
        try {
            $warns = & {
                try {
                    [void](Invoke-FederalAvdStage -Stage 'sharedServices' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                        -OutputPath $laFailDir -CheckpointPath $laCpPath -CheckpointData $cpBase `
                        -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:MockRepo.RepoRoot)
                }
                catch {
                    $script:LaAlertThrew = $true
                }
            } 3>&1
            $threwLa = [bool]$script:LaAlertThrew
        }
        finally {
            $script:LaAlertThrew = $null
            Close-DeployLogger
        }

        $threwLa | Should -BeTrue
        $script:AutoDeleteCalled | Should -BeFalse
        (($warns | ForEach-Object { "$_" }) -join "`n") | Should -Match '-Teardown -Resume'
        ([System.IO.File]::ReadAllText($logPath)) | Should -Match '-Teardown -Resume'
    }

    It 'executes end-to-end unattended -ConfigFile run, generates handoffs/reports, and blocks Read-Host + duplicate labRunId' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:MockRepo.CommitSha
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $cfgFile = Join-Path $script:RunTemp 'cli-config.json'
        [System.IO.File]::WriteAllText($cfgFile, ($cfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $outDir = Join-Path $script:RunTemp 'cli-out'

        $prices = Get-DeployPrices -Config $cfg -RepoRoot $script:MockRepo.RepoRoot
        $est = Get-DeployCostEstimate -Config $cfg -PriceData $prices -GoBatchRef 'go batch lab01 $300.00' -RepoRoot $script:MockRepo.RepoRoot

        $ctx = New-MockAzContext
        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        Mock -ModuleName FederalAvdDeploy Read-Host { throw 'Read-Host is strictly forbidden in -Unattended!' }
        Mock -ModuleName FederalAvdDeploy Disable-AzContextAutosave { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Set-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            param($VaultName, [switch]$InRemovedState)
            if ($InRemovedState) { return @() }
            [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } }
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc/providers/Microsoft.DesktopVirtualization/hostPools/hp-poc" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc" }
                    virtualMachineNames = @{ Value = @('avdsh-0') }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc"; Timestamp = [DateTimeOffset]::UtcNow })
        }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        $code = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -FederalAvdPath $script:MockRepo.RepoDir `
            -ApprovedKeyVaults @('kv-lab-01') -OutputPath $outDir -Log -Unattended -UseKeyVaultLookup `
            -ApproveEstimate 300 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab01 $300.00' `
            -RepoRoot $script:MockRepo.RepoRoot

        $code | Should -Be 0
        Test-Path -LiteralPath (Join-Path $outDir 'deploy-checkpoint.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'federalavd-handoff-local-attach.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'federalavd-handoff-public-redacted.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'summary.md') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'summary-public-redacted.md') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'deploy.log.jsonl') | Should -BeTrue

        # Duplicate labRunId collision refused on second fresh run
        $dupCode = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -FederalAvdPath $script:MockRepo.RepoDir `
            -ApprovedKeyVaults @('kv-lab-01') -OutputPath $outDir -Unattended -UseKeyVaultLookup `
            -ApproveEstimate 300 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab01 $300.00' `
            -RepoRoot $script:MockRepo.RepoRoot 2>$null
        $dupCode | Should -Be 1

        # Inside git repo without -AllowInRepo fails; with -AllowInRepo writes ONLY summary-public-redacted.md
        $inRepoOut = Join-Path $script:RepoRoot '.tmp-pester-allowinrepo'
        try {
            $failRepo = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -FederalAvdPath $script:MockRepo.RepoDir `
                -ApprovedKeyVaults @('kv-lab-01') -OutputPath $inRepoOut -Unattended -UseKeyVaultLookup `
                -ApproveEstimate 300 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab01 $300.00' `
                -RepoRoot $script:MockRepo.RepoRoot 2>$null
            $failRepo | Should -Be 1

            $okRepo = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -FederalAvdPath $script:MockRepo.RepoDir `
                -ApprovedKeyVaults @('kv-lab-01') -OutputPath $inRepoOut -AllowInRepo -Unattended -UseKeyVaultLookup `
                -ApproveEstimate 300 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab01 $300.00' `
                -RepoRoot $script:MockRepo.RepoRoot
            $okRepo | Should -Be 0
            Test-Path -LiteralPath (Join-Path $inRepoOut 'summary-public-redacted.md') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $inRepoOut 'summary.md') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $inRepoOut 'deploy-checkpoint.json') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $inRepoOut 'federalavd-handoff-local-attach.json') | Should -BeFalse
        }
        finally {
            if (Test-Path -LiteralPath $inRepoOut) {
                Remove-Item -LiteralPath $inRepoOut -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'reconciles -Resume across Succeeded (0), Overdue (3), Nonterminal Timeout (4), QueryError (1), and rejects tampered digests/HMAC' {
        $resumeDir = Join-Path $script:RunTemp 'resume-main'
        [void](New-HardenedDirectory -Path $resumeDir)
        $cpPath = Join-Path $resumeDir 'resume-cp.json'
        $cpObj = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cpObj['federalAvdRef'] = $script:MockRepo.CommitSha
        $cpObj['resolvedConfig']['federalAvdRef'] = $script:MockRepo.CommitSha
        $cpObj['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cpObj['resolvedConfig']['teardownDeadlineUtc'] = $cpObj['teardownDeadlineUtc']
        $cpObj['resolvedConfigDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cpObj['resolvedConfig'])

        $prices = Get-DeployPrices -Config $cpObj['resolvedConfig'] -RepoRoot $script:MockRepo.RepoRoot
        $est = Get-DeployCostEstimate -Config $cpObj['resolvedConfig'] -PriceData $prices -GoBatchRef 'go batch lab-20261224-01 $300.00' -RepoRoot $script:MockRepo.RepoRoot
        $cpObj['writtenCostEstimate'] = $est.WrittenCostEstimate
        $cpObj['estimateDigest'] = $est.EstimateDigest

        $hmacDir = Join-Path $script:RunTemp 'resume-hmac'
        $forHmac = [ordered]@{}
        foreach ($k in $cpObj.Keys) { $forHmac[$k] = $cpObj[$k] }
        $cpObj['checkpointHmac'] = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $forHmac) -KeyDirectory $hmacDir -CreateKeyIfMissing
        $jsonOpts = [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true }
        [System.IO.File]::WriteAllText($cpPath, [System.Text.Json.JsonSerializer]::Serialize($cpObj, [object], $jsonOpts), [System.Text.UTF8Encoding]::new($false))

        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        # Tampered HMAC throws
        $badCpPath = Join-Path $resumeDir 'resume-bad-hmac.json'
        $badObj = Read-DeployJsonSafe -Path $cpPath
        $badObj['checkpointHmac'] = ('f' * 64)
        [System.IO.File]::WriteAllText($badCpPath, [System.Text.Json.JsonSerializer]::Serialize($badObj, [object], $jsonOpts), [System.Text.UTF8Encoding]::new($false))
        {
            Resume-FederalAvdDeploy -CheckpointPath $badCpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Unattended -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:MockRepo.RepoRoot
        } | Should -Throw '*HMAC*'

        # Succeeded -> ExitCode 0
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        $r0 = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
            -PollMaxAttempts 2 -PollIntervalSeconds 0 -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:MockRepo.RepoRoot
        $r0.ExitCode | Should -Be 0

        # Nonterminal Running timeout -> ExitCode 4
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Running' } }
        $r4 = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
            -PollMaxAttempts 2 -PollIntervalSeconds 0 -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:MockRepo.RepoRoot
        $r4.ExitCode | Should -Be 4

        # QueryError -> ExitCode 1
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { throw 'Transient ARM 503' }
        $r1 = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
            -PollMaxAttempts 1 -PollIntervalSeconds 0 -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:MockRepo.RepoRoot
        $r1.ExitCode | Should -Be 1

        # Overdue deadline -> ExitCode 3
        $r3 = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
            -NowUtc ([DateTimeOffset]::UtcNow.AddDays(10)) -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:MockRepo.RepoRoot
        $r3.ExitCode | Should -Be 3
        $r3.Overdue | Should -BeTrue

        # Resume stage continuation: networking succeeded -> executes standard stage (chaining subnet) + Step 6 exports
        $contDir = Join-Path $script:RunTemp 'resume-cont'
        [void](New-HardenedDirectory -Path $contDir)
        $contCpPath = Join-Path $contDir 'deploy-checkpoint.json'
        $contObj = Read-DeployJsonSafe -Path $cpPath
        $contObj['resolvedConfig']['deploySharedServices'] = $false
        $contObj['resolvedConfig'].Remove('existingSubnetResourceId') | Out-Null
        $contObj['resolvedConfigDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $contObj['resolvedConfig'])
        $contEst = Get-DeployCostEstimate -Config $contObj['resolvedConfig'] -PriceData (Get-DeployPrices -Config $contObj['resolvedConfig'] -RepoRoot $script:MockRepo.RepoRoot) -RepoRoot $script:MockRepo.RepoRoot
        $contObj['writtenCostEstimate'] = $contEst.WrittenCostEstimate
        $contObj['estimateDigest'] = $contEst.EstimateDigest
        $contObj['stages'] = @($contObj['stages'][0])
        $contObj.Remove('checkpointHmac') | Out-Null
        $contObj['checkpointHmac'] = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $contObj) -KeyDirectory $hmacDir
        [System.IO.File]::WriteAllText($contCpPath, [System.Text.Json.JsonSerializer]::Serialize($contObj, [object], $jsonOpts), [System.Text.UTF8Encoding]::new($false))

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-avdlab" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp" }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp" }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        $rCont = Resume-FederalAvdDeploy -CheckpointPath $contCpPath -FederalAvdPath $script:MockRepo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -UseKeyVaultLookup -ApproveEstimate 500 -ApproveEstimateDigest $contEst.EstimateDigest `
            -GoBatchRef 'go batch lab-20261224-01 $500.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:MockRepo.RepoRoot
        $rCont.ExitCode | Should -Be 0
        @($rCont.CheckpointData['stages']).Count | Should -Be 2
        Test-Path -LiteralPath (Join-Path $contDir 'federalavd-handoff-local-attach.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $contDir 'federalavd-handoff-public-redacted.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $contDir 'summary-public-redacted.md') | Should -BeTrue
    }

    It 'enforces direct CLI entry-point -Log -Debug refusal and deterministic exit code 1' {
        $errOut = & pwsh -NoProfile -NonInteractive -File $script:EntryScriptPath -Log -Debug 2>&1
        $LASTEXITCODE | Should -Be 1
        ($errOut -join "`n") | Should -Match 'Cannot combine -Log with -Debug'

        $missingCfg = Join-Path $script:RunTemp 'does-not-exist.json'
        $nullOut = & pwsh -NoProfile -NonInteractive -File $script:EntryScriptPath -ConfigFile $missingCfg -Unattended 2>&1
        $LASTEXITCODE | Should -Be 1
    }

    It 'runs -EstimateOnly offline with Test-DeployJsonSchema and Get-DeployCostEstimate without Az mutations or sign-in' {
        $estDir = New-HardenedDirectory -Path (Join-Path $script:RunTemp 'estimate-only-run')
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['teardownDeadlineUtc'] = '2026-12-30T04:00:00Z'
        $cfg['horizonDays'] = 7
        $cfgFile = Join-Path $estDir 'est-config.json'
        [System.IO.File]::WriteAllText($cfgFile, ($cfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))

        Mock -ModuleName FederalAvdDeploy Connect-AzAccount { throw 'Connect-AzAccount must not be called during -EstimateOnly' }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment { throw 'New-AzSubscriptionDeployment must not be called during -EstimateOnly' }

        $outDir = New-HardenedDirectory -Path (Join-Path $estDir 'out')
        $fixedNow = [DateTimeOffset]::Parse('2026-12-24T04:00:00Z')
        $estExit = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -EstimateOnly -OutputPath $outDir -NowUtc $fixedNow -RepoRoot $script:RepoRoot
        $estExit | Should -Be 0
        Should -Invoke -ModuleName FederalAvdDeploy Connect-AzAccount -Times 0 -Exactly
        Should -Invoke -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment -Times 0 -Exactly

        $writtenEstPath = Join-Path $outDir 'written-cost-estimate.json'
        Test-Path -LiteralPath $writtenEstPath | Should -BeTrue
        $writtenEst = Read-DeployJsonSafe -Path $writtenEstPath
        $writtenEst['schema'] | Should -Be 'written-cost-estimate/v2'
        [decimal]$writtenEst['totalCeilingUsd'] | Should -BeGreaterThan 0

        $cliHostOut = & pwsh -NoProfile -NonInteractive -File $script:EntryScriptPath -ConfigFile $cfgFile -EstimateOnly -NowUtc $fixedNow 2>&1
        $LASTEXITCODE | Should -Be 0
        ($cliHostOut -join "`n") | Should -Match '"estimateDigest"'
    }

    It 'enforces PR-0a.3 horizon vs deadline invariants, deterministic -NowUtc, and 14-day cap across Interactive and Config with persisted justification' {
        $dlTemp = Join-Path $script:RunTemp 'deadline-cap-tests'
        [void](New-HardenedDirectory -Path $dlTemp)
        $nowFixed = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')

        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
        $ctx = New-MockAzContext
        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        Mock -ModuleName FederalAvdDeploy Disable-AzContextAutosave { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Set-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2as_v6'; Restrictions = @() }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            if ($InRemovedState) { return @() }
            [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } }
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc/providers/Microsoft.DesktopVirtualization/hostPools/hp-poc" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc" }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc"; Timestamp = $nowFixed }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        $baseCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $baseCfg['federalAvdRef'] = $script:MockRepo.CommitSha
        $baseCfg['path'] = 'poc'
        $baseCfg['deployNetworking'] = $false
        $baseCfg['deploySharedServices'] = $false
        $baseCfg['deployFSLogixStorage'] = $false
        $baseCfg['enableMonitoring'] = $false

        # 1. horizonDays < ceil((teardownDeadlineUtc - nowUtc)/24h) fails closed
        $shortHorizonCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $shortHorizonCfg['horizonDays'] = 3
        $shortHorizonCfg['teardownDeadlineUtc'] = $nowFixed.AddDays(3).AddHours(2).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $shortHorizonFile = Join-Path $dlTemp 'short-horizon.json'
        [System.IO.File]::WriteAllText($shortHorizonFile, ($shortHorizonCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $errShort = $null
        $codeShort = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $shortHorizonFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-short') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 300 -ApproveEstimateDigest ('0' * 64) -GoBatchRef 'go batch d01 $300.00' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errShort -ErrorAction SilentlyContinue
        $codeShort | Should -Be 1
        ($errShort -join "`n") | Should -Match 'horizonDays \(3\) must be >= 4'

        # 2. Sub-day horizonHours: teardownDeadlineUtc > nowUtc.AddHours(horizonHours) fails closed
        $subDayCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $subDayCfg.Remove('horizonDays') | Out-Null
        $subDayCfg['horizonHours'] = 4
        $subDayCfg['teardownDeadlineUtc'] = $nowFixed.AddHours(5).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $subDayFile = Join-Path $dlTemp 'subday-over.json'
        [System.IO.File]::WriteAllText($subDayFile, ($subDayCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $errSubDay = $null
        $codeSubDay = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $subDayFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-subday') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 300 -ApproveEstimateDigest ('0' * 64) -GoBatchRef 'go batch d01 $300.00' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errSubDay -ErrorAction SilentlyContinue
        $codeSubDay | Should -Be 1
        ($errSubDay -join "`n") | Should -Match 'exceeds sub-day horizonHours \(4h'

        # 3. 14-day cap enforced on interactive Config (without -Unattended) and on Interactive ParameterSet
        $extCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $extCfg['horizonDays'] = 25
        $extCfg['teardownDeadlineUtc'] = $nowFixed.AddDays(20).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $extFile = Join-Path $dlTemp 'ext-cfg.json'
        [System.IO.File]::WriteAllText($extFile, ($extCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))

        Mock -ModuleName FederalAvdDeploy Read-Host {
            if ($AsSecureString) { return $secVal }
            if ($Prompt -match 'Teardown deadline UTC') { return $nowFixed.AddDays(20).ToString('yyyy-MM-ddTHH:mm:ssZ') }
            if ($Prompt -match 'Deployment path') { return 'poc' }
            if ($Prompt -match 'Cloud') { return 'commercial' }
            if ($Prompt -match 'Azure region') { return 'eastus2' }
            if ($Prompt -match 'Tenant GUID') { return $script:TenantId }
            if ($Prompt -match 'Target Subscription GUID') { return $script:SubId }
            if ($Prompt -match 'Short identifier') { return 'avdlab' }
            if ($Prompt -match 'VM name prefix') { return 'avdsh' }
            if ($Prompt -match 'Azure/FederalAVD') { return $script:MockRepo.RepoDir }
            if ($Prompt -match 'monthly USD ceiling') { return '5' }
            if ($Prompt -match 'go batch') { return 'go batch d01 $500.00' }
            if ($Prompt -match 'UserName') { return 'labadmin' }
            return ''
        }

        $errCfgInter = $null
        $codeCfgInter = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $extFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-cfg-inter') -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -GoBatchRef 'go batch d01 $500.00' -NowUtc $nowFixed -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errCfgInter -ErrorAction SilentlyContinue
        $codeCfgInter | Should -Be 1
        ($errCfgInter -join "`n") | Should -Match 'exceeds maximum 14-day horizon'

        $errInter = $null
        $codeInter = Invoke-FederalAvdCli -ParameterSetName 'Interactive' -OutputPath (Join-Path $dlTemp 'out-inter-14') `
            -NowUtc $nowFixed -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errInter -ErrorAction SilentlyContinue
        $codeInter | Should -Be 1
        ($errInter -join "`n") | Should -Match 'exceeds maximum 14-day horizon'

        # 4. -AllowExtendedDeadline without non-empty -ExtendedDeadlineJustification fails closed
        $errNoJust = $null
        $codeNoJust = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $extFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-nojust') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 500 -ApproveEstimateDigest ('0' * 64) -GoBatchRef 'go batch d01 $500.00' `
            -AllowExtendedDeadline -ExtendedDeadlineJustification '   ' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errNoJust -ErrorAction SilentlyContinue
        $codeNoJust | Should -Be 1
        ($errNoJust -join "`n") | Should -Match 'ExtendedDeadlineJustification is required'

        # 5. Valid -AllowExtendedDeadline + -ExtendedDeadlineJustification succeeds and persists justification + ownershipManifest in checkpoint
        $pricesExt = Get-DeployPrices -Config $extCfg -NowUtc $nowFixed -RepoRoot $script:MockRepo.RepoRoot
        $estExt = Get-DeployCostEstimate -Config $extCfg -PriceData $pricesExt -GoBatchRef 'go batch d01 $500.00' -RepoRoot $script:MockRepo.RepoRoot
        $outExtOk = Join-Path $dlTemp 'out-ext-ok'
        $codeExtOk = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $extFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath $outExtOk -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 500 -ApproveEstimateDigest $estExt.EstimateDigest -GoBatchRef 'go batch d01 $500.00' `
            -AllowExtendedDeadline -ExtendedDeadlineJustification 'Long-soak lab benchmark approved' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot
        $codeExtOk | Should -Be 0
        $savedCp = Read-DeployJsonSafe -Path (Join-Path $outExtOk 'deploy-checkpoint.json')
        $savedCp['extendedDeadlineJustification'] | Should -Be 'Long-soak lab benchmark approved'
        $savedCp['ownershipManifest']['labRunId'] | Should -Be $extCfg['labRunId']
        (Test-DeployJsonSchema -Data $savedCp -Schema (Get-DeployContract -RepoRoot $script:MockRepo.RepoRoot).CheckpointSchema).Valid | Should -BeTrue

        # 6. -Unattended Config > 14 days without -AllowExtendedDeadline fails closed; omitted horizonDays (default 31) with 32d deadline fails closed
        $errUnatt14 = $null
        $codeUnatt14 = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $extFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-unatt-14') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 500 -ApproveEstimateDigest $estExt.EstimateDigest -GoBatchRef 'go batch d01 $500.00' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errUnatt14 -ErrorAction SilentlyContinue
        $codeUnatt14 | Should -Be 1
        ($errUnatt14 -join "`n") | Should -Match 'exceeds maximum 14-day horizon'

        $omitHorizonCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $omitHorizonCfg.Remove('horizonDays') | Out-Null
        $omitHorizonCfg['teardownDeadlineUtc'] = $nowFixed.AddDays(32).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $omitHorizonFile = Join-Path $dlTemp 'omit-horizon-32d.json'
        [System.IO.File]::WriteAllText($omitHorizonFile, ($omitHorizonCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $errOmit32 = $null
        $codeOmit32 = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $omitHorizonFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-omit-32d') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 500 -ApproveEstimateDigest ('0' * 64) -GoBatchRef 'go batch d01 $500.00' `
            -AllowExtendedDeadline -ExtendedDeadlineJustification '32d test' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errOmit32 -ErrorAction SilentlyContinue
        $codeOmit32 | Should -Be 1
        ($errOmit32 -join "`n") | Should -Match 'horizonDays \(31\) must be >= 32'

        # 7. Sub-day horizonHours exact boundary (4h <= 4h) succeeds, while past deadline fails closed
        $subOkCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $subOkCfg.Remove('horizonDays') | Out-Null
        $subOkCfg['horizonHours'] = 4
        $subOkCfg['teardownDeadlineUtc'] = $nowFixed.AddHours(4).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $subOkFile = Join-Path $dlTemp 'subday-ok.json'
        [System.IO.File]::WriteAllText($subOkFile, ($subOkCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $pricesSubOk = Get-DeployPrices -Config $subOkCfg -NowUtc $nowFixed -RepoRoot $script:MockRepo.RepoRoot
        $estSubOk = Get-DeployCostEstimate -Config $subOkCfg -PriceData $pricesSubOk -GoBatchRef 'go batch d01 $300.00' -RepoRoot $script:MockRepo.RepoRoot
        $codeSubOk = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $subOkFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-subday-ok') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 300 -ApproveEstimateDigest $estSubOk.EstimateDigest -GoBatchRef 'go batch d01 $300.00' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot
        $codeSubOk | Should -Be 0

        $subPastCfg = Read-DeployJsonSafe -RawText ($subOkCfg | ConvertTo-Json -Depth 10)
        $subPastCfg['teardownDeadlineUtc'] = $nowFixed.AddMinutes(-5).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $subPastFile = Join-Path $dlTemp 'subday-past.json'
        [System.IO.File]::WriteAllText($subPastFile, ($subPastCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $errSubPast = $null
        $codeSubPast = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $subPastFile -FederalAvdPath $script:MockRepo.RepoDir `
            -OutputPath (Join-Path $dlTemp 'out-subday-past') -Unattended -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -ApproveEstimate 300 -ApproveEstimateDigest ('0' * 64) -GoBatchRef 'go batch d01 $300.00' -NowUtc $nowFixed `
            -RepoRoot $script:MockRepo.RepoRoot -ErrorVariable errSubPast -ErrorAction SilentlyContinue
        $codeSubPast | Should -Be 1
        ($errSubPast -join "`n") | Should -Match 'must be in the future'
    }
}

Describe '9. Step 7 Ordered Teardown & Residual Verification' {
    BeforeAll {
        $script:TdTemp = New-IsolatedTempDir -Prefix 'avdops-td-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:TdTemp) {
            Remove-Item -LiteralPath $script:TdTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'runs dry-run by default without mutations and blocks -Execute without -DiscardLastCopy or deployment-op proof' {
        $tdDir = Join-Path $script:TdTemp 'gates'
        [void](New-HardenedDirectory -Path $tdDir)
        $cpPath = Join-Path $tdDir 'deploy-checkpoint.json'
        Copy-Item -LiteralPath $script:ValidCheckpointFixture -Destination $cpPath -Force

        $dry = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -RepoRoot $script:RepoRoot
        $dry.DryRun | Should -BeTrue
        $dry.ExitCode | Should -Be 0
        ($dry.Plan -join "`n") | Should -Match '7\.3 Unregister/stop Recovery Services'

        { Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Execute -Unattended -RepoRoot $script:RepoRoot } | Should -Throw '*DiscardLastCopy*'

        # Missing/pruned deployment-op history fails closed (never tag-only fallback)
        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { throw 'DeploymentNotFound' }

        {
            Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*unable to verify live deployment operation history*'

        # Step 7 refuses -Unattended RG deletion when a live non-owned resource exists inside the RG
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            @([pscustomobject]@{ ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.Compute/virtualMachines/vm-stranger"; Tags = @{} })
        }
        {
            Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*not attributable to labRunId*'
    }

    It 'executes exact Step 7.1 -> 7.7 order (backup BEFORE VM/storage, HSM REST fallback, custom role check) and expanded residual checks' {
        $tdDir = Join-Path $script:TdTemp 'ordered-exec'
        [void](New-HardenedDirectory -Path $tdDir)
        $cpPath = Join-Path $tdDir 'deploy-checkpoint.json'
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cp['locksCreated'] = @("/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.Authorization/locks/lock-harness")
        $cp['policyAssignmentIds'] = @("/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/policyAssignments/pa-1")
        $cp['policyDefinitionIds'] = @("/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/policyDefinitions/pd-1")
        $cp['roleDefinitionIds'] = @("/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleDefinitions/rd-custom-1")
        $cp['managedHsms'] = @(@{
            resourceId     = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.KeyVault/managedHSMs/mhsm-lab-01"
            name           = 'mhsm-lab-01'
            location       = 'eastus2'
            subscriptionId = $script:SubId
        })
        $cp['outputs']['sessionHostManagementResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-avdlab/sessionHostManagements/default"
        $cp['outputs']['scalingPlanResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.DesktopVirtualization/scalingPlans/sp-1"
        [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

        $script:OrderLog = [System.Collections.Generic.List[string]]::new()
        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @(
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-1" },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Network/privateEndpoints/pe-1" },
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Network/privateDnsZones/privatelink.wvd.microsoft.com/virtualNetworkLinks/lnk-1" }
            )
        }

        # 7.1 Locks & policies (plus an extra non-harness lock that must NOT be deleted and must stay blocked!)
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceLock { $script:OrderLog.Add('7.1:Remove-Lock') }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @([pscustomobject]@{ LockId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Authorization/locks/manual-lock" }) }
        Mock -ModuleName FederalAvdDeploy Remove-AzPolicyAssignment { $script:OrderLog.Add('7.1:Remove-PolicyAssign') }
        Mock -ModuleName FederalAvdDeploy Remove-AzPolicyDefinition { $script:OrderLog.Add('7.1:Remove-PolicyDef') }

        # 7.2 Pause Automated controllers & 7.5/7.7 REST calls
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'DELETE') {
                if ($Path -match 'roleAssignments/') { $script:OrderLog.Add('7.7:Remove-RoleAssign') }
                else { $script:OrderLog.Add('7.2:Delete-Controller') }
            }
            elseif ($Method -eq 'POST' -and $Path -match 'deletedManagedHSMs/.*/purge') { $script:OrderLog.Add('7.5:Purge-ManagedHsm-Rest') }
            return [pscustomobject]@{ StatusCode = 200; Content = '' }
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzWvdScalingPlan { $script:OrderLog.Add('7.2:Remove-ScalingPlan') }

        # 7.3 Backup protection BEFORE VM deletion (using Get-AzRecoveryServicesBackupContainer/Item + Disable -Item)
        Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault {
            if ($script:OrderLog -contains '7.7:Remove-RG') { return @() }
            @([pscustomobject]@{ ID = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp/providers/Microsoft.RecoveryServices/vaults/rsv-1" })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesBackupContainer {
            if ($ContainerType -eq 'AzureVM') { return @([pscustomobject]@{ Name = 'vm-container' }) }
            return @()
        }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesBackupItem { @([pscustomobject]@{ Name = 'vm-backup-item' }) }
        Mock -ModuleName FederalAvdDeploy Disable-AzRecoveryServicesBackupProtection { $script:OrderLog.Add('7.3:Disable-RSV') }
        Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }

        # 7.4 AVD + VMs + NICs + Disks
        Mock -ModuleName FederalAvdDeploy Remove-AzWvdApplicationGroup { $script:OrderLog.Add('7.4:Remove-AppGroup') }
        Mock -ModuleName FederalAvdDeploy Remove-AzWvdHostPool { $script:OrderLog.Add('7.4:Remove-HostPool') }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { @([pscustomobject]@{ Name = 'avdsh-0' }) }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM { $script:OrderLog.Add('7.4:Remove-VM') }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }

        # 7.5 Key Vault & Managed HSM
        $script:KvPurged = $false
        Mock -ModuleName FederalAvdDeploy Remove-AzKeyVault {
            if ($InRemovedState) {
                $script:OrderLog.Add('7.5:Purge-KV')
                $script:KvPurged = $true
            }
            else {
                $script:OrderLog.Add('7.5:Delete-KV')
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            if ($InRemovedState) {
                if ($script:KvPurged) { return @() }
                return @([pscustomobject]@{ VaultName = 'kv-lab-01' })
            }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzKeyVaultManagedHsm { $script:OrderLog.Add('7.5:Delete-ManagedHsm') }

        # 7.6 ANF, Private Endpoints, Private DNS links
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount {
            if ($script:OrderLog -contains '7.7:Remove-RG') { return @() }
            @([pscustomobject]@{ Name = 'anf-acc'; Id = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.NetApp/netAppAccounts/anf-acc" })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesPool { @([pscustomobject]@{ Name = 'pool-1' }) }
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesVolume { @([pscustomobject]@{ Name = 'vol-1' }) }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetAppFilesVolume { $script:OrderLog.Add('7.6:Remove-ANF-Vol') }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetAppFilesPool { $script:OrderLog.Add('7.6:Remove-ANF-Pool') }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetAppFilesAccount { $script:OrderLog.Add('7.6:Remove-ANF-Account') }
        Mock -ModuleName FederalAvdDeploy Remove-AzPrivateEndpoint { $script:OrderLog.Add('7.6:Remove-PE') }
        Mock -ModuleName FederalAvdDeploy Remove-AzPrivateDnsVirtualNetworkLink { $script:OrderLog.Add('7.6:Remove-DnsLink') }

        # 7.7 RBAC (foreign assignment blocks custom role deletion) & unblocked RG delete
        Mock -ModuleName FederalAvdDeploy Remove-AzRoleAssignment { $script:OrderLog.Add('7.7:Remove-RoleAssign') }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment {
            @([pscustomobject]@{ RoleDefinitionId = 'rd-custom-1'; RoleAssignmentId = 'foreign-ra-99' })
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzRoleDefinition { $script:OrderLog.Add('7.7:Remove-RoleDef') }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $script:OrderLog.Add('7.7:Remove-RG') }

        # Residual checks (return empty except blocked resources)
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }

        $tdOut = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot

        # Non-harness lock + foreign custom role assignment cause known blocked resources -> ExitCode 2
        $tdOut.ExitCode | Should -Be 2
        $tdOut.BlockedResources.Count | Should -BeGreaterOrEqual 2
        $script:OrderLog | Should -Not -Contain '7.7:Remove-RoleDef'

        # Verify strict causal ordering across phases
        $idxLock = $script:OrderLog.IndexOf('7.1:Remove-Lock')
        $idxCtrl = $script:OrderLog.IndexOf('7.2:Delete-Controller')
        $idxRsv  = $script:OrderLog.IndexOf('7.3:Disable-RSV')
        $idxHp   = $script:OrderLog.IndexOf('7.4:Remove-HostPool')
        $idxVm   = $script:OrderLog.IndexOf('7.4:Remove-VM')
        $idxHsmD = $script:OrderLog.IndexOf('7.5:Delete-ManagedHsm')
        $idxHsmP = $script:OrderLog.IndexOf('7.5:Purge-ManagedHsm-Rest')
        $idxAnfV = $script:OrderLog.IndexOf('7.6:Remove-ANF-Vol')
        $idxAnfA = $script:OrderLog.IndexOf('7.6:Remove-ANF-Account')
        $idxRa   = $script:OrderLog.IndexOf('7.7:Remove-RoleAssign')

        $idxLock | Should -BeGreaterThan -1
        $idxCtrl | Should -BeGreaterThan $idxLock
        $idxRsv  | Should -BeGreaterThan $idxCtrl
        $idxHp   | Should -BeGreaterThan $idxRsv   # Backup BEFORE host pool & VMs!
        $idxVm   | Should -BeGreaterThan $idxHp
        $idxHsmD | Should -BeGreaterThan $idxVm
        $idxHsmP | Should -BeGreaterThan $idxHsmD
        $idxAnfV | Should -BeGreaterThan $idxHsmP
        $idxAnfA | Should -BeGreaterThan $idxAnfV
        $idxRa   | Should -BeGreaterThan $idxAnfA
    }

    It 'permanently deletes lab-owned Log Analytics workspaces (-ForceDelete) and skips reused workspaces' {
        $laDir = Join-Path $script:TdTemp 'la-force-delete'
        [void](New-HardenedDirectory -Path $laDir)
        try {
            $cpPath = Join-Path $laDir 'deploy-checkpoint.json'
            $ownedLaId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-ss/providers/Microsoft.OperationalInsights/workspaces/law-owned"
            $reusedLaId = "/subscriptions/$($script:SubId)/resourceGroups/rg-shared/providers/Microsoft.OperationalInsights/workspaces/law-reused"
            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $cp['resolvedConfig']['isLab'] = $true
            $cp['resolvedConfig']['reuseExistingLogAnalyticsWorkspace'] = $false
            $cp['resolvedConfig']['existingLogAnalyticsWorkspaceResourceId'] = $reusedLaId
            $cp['resolvedConfigDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cp['resolvedConfig'])
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = $ownedLaId
            $cp['createdResourceGroups'] = @("/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-ss")
            $cp['taggedOwnedResources'] = @($ownedLaId, $reusedLaId)
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @()
            $cp['roleAssignmentIds'] = @()
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }

            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
                @(
                    [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-ss"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') },
                    [pscustomobject]@{ TargetResource = $ownedLaId; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:02:00Z') },
                    [pscustomobject]@{ TargetResource = $reusedLaId; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:02:00Z') }
                )
            }
            Mock -ModuleName FederalAvdDeploy Get-AzResource { @([pscustomobject]@{ ResourceId = $ownedLaId }) }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }
            Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }

            $script:DeletedLa = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName FederalAvdDeploy Remove-AzOperationalInsightsWorkspace {
                $script:DeletedLa.Add("$ResourceGroupName/$Name/$ForceDelete")
            }

            $res = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot

            $res.ExitCode | Should -Be 0
            $script:DeletedLa | Should -Contain 'rg-avdlab-ss/law-owned/True'
            $script:DeletedLa | Should -Not -Contain 'rg-shared/law-reused/True'

            # Verify REST DELETE ?force=true fallback when Remove-AzOperationalInsightsWorkspace lacks -ForceDelete
            $script:RestLaDel = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName FederalAvdDeploy Get-Command -ParameterFilter { $Name -eq 'Remove-AzOperationalInsightsWorkspace' } { $null }
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
                if ($Method -eq 'DELETE' -and $Path -match 'Microsoft\.OperationalInsights/workspaces/') {
                    $script:RestLaDel.Add($Path)
                }
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
            }
            $res2 = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $res2.ExitCode | Should -Be 0
            @($script:RestLaDel | Where-Object { $_ -match 'law-owned\?api-version=2023-09-01&force=true' }).Count | Should -Be 1
            @($script:RestLaDel | Where-Object { $_ -match 'law-reused' }).Count | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $laDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'accepts resource-scoped role assignments, owned inline OS disks, child extensions, and preserves host pool name across app group removal' {
        $rsDir = Join-Path $script:TdTemp 'resource-scoped-rbac'
        [void](New-HardenedDirectory -Path $rsDir)
        try {
            $cpPath = Join-Path $rsDir 'deploy-checkpoint.json'
            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $rgId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp"
            $agId = "$rgId/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-lab"
            $hpId = "$rgId/providers/Microsoft.DesktopVirtualization/hostPools/hp-avdlab"
            $vmId = "$rgId/providers/Microsoft.Compute/virtualMachines/vm01"
            $osDiskId = "$rgId/providers/Microsoft.Compute/disks/vm01-osdisk"
            $extId = "$vmId/extensions/GuestAttestation"
            $foreignDiskId = "$rgId/providers/Microsoft.Compute/disks/foreign-disk"
            $foreignVmId = "$rgId/providers/Microsoft.Compute/virtualMachines/foreign-vm"
            $raExtId = "$agId/providers/Microsoft.Authorization/roleAssignments/22222222-2222-2222-2222-222222222222"
            $raRgId = "$rgId/providers/Microsoft.Authorization/roleAssignments/33333333-3333-3333-3333-333333333333"

            $cp['createdResourceGroups'] = @($rgId)
            $cp['taggedOwnedResources'] = @($agId, $hpId, $vmId)
            $cp['roleAssignmentIds'] = @($raExtId, $raRgId)
            $cp['roleDefinitionIds'] = @()
            $cp['policyAssignmentIds'] = @()
            $cp['policyDefinitionIds'] = @()
            $cp['locksCreated'] = @()
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @()
            $cp['outputs']['hostPoolResourceId'] = $hpId
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = ''
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            # Schema validation + dry-run accept resource-scoped and RG-scoped role assignments
            $schema = (Get-DeployContract -RepoRoot $script:RepoRoot).CheckpointSchema
            $cpLoaded = Read-DeployJsonSafe -Path $cpPath
            $val = Test-DeployJsonSchema -Data $cpLoaded -Schema $schema
            $val.Valid | Should -BeTrue -Because ($val.Errors -join '; ')

            $dry = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -RepoRoot $script:RepoRoot
            $dry.DryRun | Should -BeTrue
            $dry.ExitCode | Should -Be 0

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }
            $diskTags = [System.Collections.Generic.Dictionary[string, string]]::new()
            $diskTags['cm-resource-parent'] = $hpId
            $emptyTags = [System.Collections.Generic.Dictionary[string, string]]::new()

            $script:CapturedAgCalls = [System.Collections.Generic.List[string]]::new()
            $script:CapturedHpCalls = [System.Collections.Generic.List[string]]::new()

            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
                @(
                    [pscustomobject]@{ TargetResource = $rgId; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') },
                    [pscustomobject]@{ TargetResource = $agId },
                    [pscustomobject]@{ TargetResource = $hpId },
                    [pscustomobject]@{ TargetResource = $vmId }
                )
            }
            Mock -ModuleName FederalAvdDeploy Get-AzResource {
                @(
                    [pscustomobject]@{ ResourceId = $vmId; Tags = $emptyTags; ManagedBy = $null },
                    [pscustomobject]@{ ResourceId = $osDiskId; Tags = $diskTags; ManagedBy = $vmId },
                    [pscustomobject]@{ ResourceId = $extId; Tags = $emptyTags; ManagedBy = $null }
                )
            }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzWvdApplicationGroup {
                $script:CapturedAgCalls.Add("${ResourceGroupName}/${Name}")
            }
            Mock -ModuleName FederalAvdDeploy Remove-AzWvdHostPool {
                $script:CapturedHpCalls.Add("${ResourceGroupName}/${Name}")
            }
            Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }

            $tdOut = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $tdOut.ExitCode | Should -Be 0
            $script:CapturedAgCalls | Should -Contain 'rg-avdlab-hp/ag-lab'
            $script:CapturedHpCalls | Should -Contain 'rg-avdlab-hp/hp-avdlab'

            # Negative guard: unrelated disk with foreign ManagedBy and Dictionary<string,string> Tags lacking avdops-lab-run is still refused
            Mock -ModuleName FederalAvdDeploy Get-AzResource {
                @(
                    [pscustomobject]@{ ResourceId = $foreignDiskId; Tags = $diskTags; ManagedBy = $foreignVmId }
                )
            }
            {
                Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                    -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            } | Should -Throw '*not attributable to labRunId*'
        }
        finally {
            Remove-Item -LiteralPath $rsDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'suppresses Remove-Az* response objects so Invoke-FederalAvdTeardown and Invoke-FederalAvdCli return cleanly without ExitCode errors' {
        $pipeDir = Join-Path $script:TdTemp 'pipeline-suppression'
        [void](New-HardenedDirectory -Path $pipeDir)
        try {
            $cpPath = Join-Path $pipeDir 'deploy-checkpoint.json'
            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $rgId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-pipe"
            $agId = "$rgId/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-pipe"
            $hpId = "$rgId/providers/Microsoft.DesktopVirtualization/hostPools/hp-pipe"
            $vmId = "$rgId/providers/Microsoft.Compute/virtualMachines/vm-pipe"
            $nicId = "$rgId/providers/Microsoft.Network/networkInterfaces/nic-pipe"
            $diskId = "$rgId/providers/Microsoft.Compute/disks/disk-pipe"
            $lockId = "$rgId/providers/Microsoft.Authorization/locks/lk-pipe"
            $paId = "$rgId/providers/Microsoft.Authorization/policyAssignments/pa-pipe"
            $pdId = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/policyDefinitions/pd-pipe"
            $rdId = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleDefinitions/44444444-4444-4444-4444-444444444444"

            $cp['createdResourceGroups'] = @($rgId)
            $cp['taggedOwnedResources'] = @($agId, $hpId, $vmId, $nicId, $diskId)
            $cp['locksCreated'] = @($lockId)
            $cp['policyAssignmentIds'] = @($paId)
            $cp['policyDefinitionIds'] = @($pdId)
            $cp['roleAssignmentIds'] = @()
            $cp['roleDefinitionIds'] = @($rdId)
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @()
            $cp['outputs']['hostPoolResourceId'] = $hpId
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = ''
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }

            Mock -ModuleName FederalAvdDeploy Test-RequiredAzCommands { [pscustomobject]@{ Ok = $true; MissingModules = @(); MissingCommands = @() } }
            Mock -ModuleName FederalAvdDeploy Initialize-DeployAzContext { $ctx }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
                @(
                    [pscustomobject]@{ TargetResource = $rgId; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') },
                    [pscustomobject]@{ TargetResource = $agId },
                    [pscustomobject]@{ TargetResource = $hpId },
                    [pscustomobject]@{ TargetResource = $vmId },
                    [pscustomobject]@{ TargetResource = $nicId },
                    [pscustomobject]@{ TargetResource = $diskId }
                )
            }
            Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
            $script:PipeRgRemoved = $false
            Mock -ModuleName FederalAvdDeploy Get-AzVM {
                if ($script:PipeRgRemoved) { return @() }
                @([pscustomobject]@{ Name = 'vm-pipe'; Id = $vmId })
            }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface {
                if ($script:PipeRgRemoved) { return @() }
                @([pscustomobject]@{ Name = 'nic-pipe'; Id = $nicId })
            }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk {
                if ($script:PipeRgRemoved) { return @() }
                @([pscustomobject]@{ Name = 'disk-pipe'; Id = $diskId })
            }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }

            # Realistic Az cmdlet outputs that would otherwise pollute the PowerShell output pipeline
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceLock { $true }
            Mock -ModuleName FederalAvdDeploy Remove-AzPolicyAssignment { $true }
            Mock -ModuleName FederalAvdDeploy Remove-AzPolicyDefinition { $true }
            Mock -ModuleName FederalAvdDeploy Remove-AzWvdApplicationGroup { [pscustomobject]@{ Status = 'Succeeded' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzWvdHostPool { [pscustomobject]@{ Status = 'Succeeded' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzVM { [pscustomobject]@{ Status = 'Succeeded'; IsSuccessStatusCode = $true } }
            Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface { [pscustomobject]@{ Status = 'Succeeded' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzDisk { [pscustomobject]@{ Status = 'Succeeded' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzRoleDefinition { [pscustomobject]@{ Status = 'Succeeded' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $script:PipeRgRemoved = $true; $true }

            $tdOut = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            @($tdOut).Count | Should -Be 1
            ($tdOut -is [pscustomobject]) | Should -BeTrue
            $tdOut.ExitCode | Should -Be 0

            # Reset flag so Invoke-FederalAvdCli also exercises Remove-Az* response suppression under StrictMode
            $script:PipeRgRemoved = $false
            $cliExit = Invoke-FederalAvdCli -ParameterSetName 'Teardown' -Resume $cpPath -TenantId $script:TenantId `
                -ApprovedSubscriptions @($script:SubId) -Teardown -Execute -DiscardLastCopy -Unattended -RepoRoot $script:RepoRoot
            ($cliExit -is [int]) | Should -BeTrue
            $cliExit | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $pipeDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'surfaces redacted unexpected residual and blocked resource warnings when teardown exits non-zero' {
        $diagDir = Join-Path $script:TdTemp 'teardown-diagnostics'
        [void](New-HardenedDirectory -Path $diagDir)
        try {
            $cpPath = Join-Path $diagDir 'deploy-checkpoint.json'
            $resId = "/subscriptions/$($script:SubId)/resourceGroups/rg-helper-kv"
            $blkId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-blk/providers/Microsoft.KeyVault/vaults/kv-blk"
            $blkReason = "Purge blocked for $($script:TenantId)"

            Mock -ModuleName FederalAvdDeploy Test-RequiredAzCommands { [pscustomobject]@{ Ok = $true; MissingModules = @(); MissingCommands = @() } }
            Mock -ModuleName FederalAvdDeploy Invoke-FederalAvdTeardown {
                [pscustomobject]@{
                    ExitCode            = 1
                    DryRun              = $false
                    BlockedResources    = @()
                    UnexpectedResiduals = @($resId)
                }
            }

            $warn1 = $null
            $exit1 = Invoke-FederalAvdCli -ParameterSetName 'Teardown' -Resume $cpPath -TenantId $script:TenantId `
                -ApprovedSubscriptions @($script:SubId) -Teardown -Execute -DiscardLastCopy -Unattended -RepoRoot $script:RepoRoot `
                -WarningVariable warn1 -WarningAction SilentlyContinue
            ($exit1 -is [int]) | Should -BeTrue
            $exit1 | Should -Be 1
            $warnText1 = (@($warn1) | ForEach-Object { [string]$_ }) -join "`n"
            $warnText1 | Should -Match 'rg-helper-kv'
            $warnText1 | Should -Match '/subscriptions/<subscription-id>/resourceGroups/rg-helper-kv'
            $warnText1.Contains($script:SubId) | Should -BeFalse

            Mock -ModuleName FederalAvdDeploy Invoke-FederalAvdTeardown {
                [pscustomobject]@{
                    ExitCode            = 2
                    DryRun              = $false
                    BlockedResources    = @([ordered]@{ resourceId = $blkId; reason = $blkReason })
                    UnexpectedResiduals = @()
                }
            }

            $warn2 = $null
            $exit2 = Invoke-FederalAvdCli -ParameterSetName 'Teardown' -Resume $cpPath -TenantId $script:TenantId `
                -ApprovedSubscriptions @($script:SubId) -Teardown -Execute -DiscardLastCopy -Unattended -RepoRoot $script:RepoRoot `
                -WarningVariable warn2 -WarningAction SilentlyContinue
            ($exit2 -is [int]) | Should -BeTrue
            $exit2 | Should -Be 2
            $warnText2 = (@($warn2) | ForEach-Object { [string]$_ }) -join "`n"
            $warnText2 | Should -Match 'kv-blk'
            $warnText2 | Should -Match 'Purge blocked'
            $warnText2 | Should -Match '/subscriptions/<subscription-id>/resourceGroups/rg-avdlab-blk/providers/Microsoft\.KeyVault/vaults/kv-blk'
            $warnText2 | Should -Match '<guid>'
            $warnText2.Contains($script:SubId) | Should -BeFalse
            $warnText2.Contains($script:TenantId) | Should -BeFalse
        }
        finally {
            Remove-Item -LiteralPath $diagDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'records Step 7.4, 7.6, and 7.7 deletion failures (including REST HTTP 403/500) via BlockedResources and exits 2' {
        $failDir = Join-Path $script:TdTemp 'step7-delete-failures'
        [void](New-HardenedDirectory -Path $failDir)
        try {
            $cpPath = Join-Path $failDir 'deploy-checkpoint.json'
            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $rgNet = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net"
            $rgHp = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp"
            $hpId = "$rgHp/providers/Microsoft.DesktopVirtualization/hostPools/hp-avdlab"
            $agId = "$rgHp/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-1"
            $peId = "$rgNet/providers/Microsoft.Network/privateEndpoints/pe-1"
            $lnkId = "$rgNet/providers/Microsoft.Network/privateDnsZones/privatelink.wvd.microsoft.com/virtualNetworkLinks/lnk-1"
            $crossRg = "/subscriptions/$($script:SubId)/resourceGroups/rg-cross-shared"
            $crossPeId = "$crossRg/providers/Microsoft.Network/privateEndpoints/pe-cross-1"
            $crossLnkId = "$crossRg/providers/Microsoft.Network/privateDnsZones/privatelink.file.core.windows.net/virtualNetworkLinks/lnk-cross-1"
            $raId = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-01"
            $raNullId = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-null-resp"
            $rdId = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleDefinitions/rd-custom-1"

            $cp['createdResourceGroups'] = @($rgNet, $rgHp)
            $cp['taggedOwnedResources'] = @($agId, $hpId, $peId, $lnkId, $crossPeId, $crossLnkId)
            $cp['roleAssignmentIds'] = @($raId, $raNullId)
            $cp['roleDefinitionIds'] = @($rdId)
            $cp['policyAssignmentIds'] = @()
            $cp['policyDefinitionIds'] = @()
            $cp['locksCreated'] = @()
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @()
            $cp['outputs']['hostPoolResourceId'] = $hpId
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = ''
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }

            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
                @(
                    [pscustomobject]@{ TargetResource = $rgNet; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') },
                    [pscustomobject]@{ TargetResource = $rgHp; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') },
                    [pscustomobject]@{ TargetResource = $agId },
                    [pscustomobject]@{ TargetResource = $hpId },
                    [pscustomobject]@{ TargetResource = $peId },
                    [pscustomobject]@{ TargetResource = $lnkId },
                    [pscustomobject]@{ TargetResource = $crossPeId },
                    [pscustomobject]@{ TargetResource = $crossLnkId }
                )
            }
            Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }

            # Step 7.4 failures: app group, host pool, VM, NIC, disk
            Mock -ModuleName FederalAvdDeploy Remove-AzWvdApplicationGroup { throw 'AppGroup locked' }
            Mock -ModuleName FederalAvdDeploy Remove-AzWvdHostPool { throw 'HostPool in use' }
            Mock -ModuleName FederalAvdDeploy Get-AzVM {
                if ($ResourceGroupName -eq 'rg-avdlab-hp') { return @([pscustomobject]@{ Name = 'avdsh-0' }) }
                return @()
            }
            Mock -ModuleName FederalAvdDeploy Remove-AzVM { throw 'VM delete conflict' }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface {
                if ($ResourceGroupName -eq 'rg-avdlab-hp') { return @([pscustomobject]@{ Name = 'nic-0' }) }
                return @()
            }
            Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface { throw 'NIC attached' }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk {
                if ($ResourceGroupName -eq 'rg-avdlab-hp') { return @([pscustomobject]@{ Name = 'disk-0' }) }
                return @()
            }
            Mock -ModuleName FederalAvdDeploy Remove-AzDisk { throw 'Disk lease active' }

            # Step 7.6 failures: ANF volume/pool/account, PE, DNS link
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount {
                if ($ResourceGroupName -eq 'rg-avdlab-net') { return @([pscustomobject]@{ Name = 'anf-acc' }) }
                return @()
            }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesPool { @([pscustomobject]@{ Name = 'pool-1' }) }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesVolume { @([pscustomobject]@{ Name = 'vol-1' }) }
            Mock -ModuleName FederalAvdDeploy Remove-AzNetAppFilesVolume { throw 'ANF vol busy' }
            Mock -ModuleName FederalAvdDeploy Remove-AzNetAppFilesPool { throw 'ANF pool non-empty' }
            Mock -ModuleName FederalAvdDeploy Remove-AzNetAppFilesAccount { throw 'ANF acc non-empty' }
            Mock -ModuleName FederalAvdDeploy Remove-AzPrivateEndpoint { throw 'PE delete forbidden' }
            Mock -ModuleName FederalAvdDeploy Remove-AzPrivateDnsVirtualNetworkLink { throw 'DNS link delete failed' }

            # Step 7.7 failures: REST DELETE 403 / null response on roleAssignments + Remove-AzRoleDefinition failure
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
                if ($Method -eq 'DELETE' -and $Path -match 'roleAssignments/ra-null-resp') {
                    return $null
                }
                if ($Method -eq 'DELETE' -and $Path -match 'roleAssignments/') {
                    return [pscustomobject]@{ StatusCode = 403; Content = 'AuthorizationFailed' }
                }
                return [pscustomobject]@{ StatusCode = 200; Content = '' }
            }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzRoleDefinition { throw 'RoleDef delete failed' }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { throw 'Should not delete blocked RGs' }

            # Residual queries clean (both RGs blocked so RG-level checks skipped)
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { @() }

            $res = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot

            $res.ExitCode | Should -Be 2
            $res.UnexpectedResiduals.Count | Should -Be 0
            $blockedIds = @($res.BlockedResources | ForEach-Object { $_['resourceId'] })
            $blockedIds | Should -Contain $agId
            $blockedIds | Should -Contain $hpId
            $blockedIds | Should -Contain "$rgHp/providers/Microsoft.Compute/virtualMachines/avdsh-0"
            $blockedIds | Should -Contain "$rgHp/providers/Microsoft.Network/networkInterfaces/nic-0"
            $blockedIds | Should -Contain "$rgHp/providers/Microsoft.Compute/disks/disk-0"
            $blockedIds | Should -Contain "$rgNet/providers/Microsoft.NetApp/netAppAccounts/anf-acc/capacityPools/pool-1/volumes/vol-1"
            $blockedIds | Should -Contain "$rgNet/providers/Microsoft.NetApp/netAppAccounts/anf-acc/capacityPools/pool-1"
            $blockedIds | Should -Contain "$rgNet/providers/Microsoft.NetApp/netAppAccounts/anf-acc"
            $blockedIds | Should -Contain $peId
            $blockedIds | Should -Contain $lnkId
            $blockedIds | Should -Contain $crossPeId
            $blockedIds | Should -Contain $crossLnkId
            $blockedIds | Should -Contain $raId
            $blockedIds | Should -Contain $raNullId
            $blockedIds | Should -Contain $rdId
        }
        finally {
            Remove-Item -LiteralPath $failDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'fails closed with ExitCode 1 when residual queries error or deletedManagedHSMs returns non-200 or malformed JSON (preserving empty 200 Content)' {
        $rqDir = Join-Path $script:TdTemp 'residual-fail-closed'
        [void](New-HardenedDirectory -Path $rqDir)
        try {
            $cpPath = Join-Path $rqDir 'deploy-checkpoint.json'
            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $rgHp = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp"
            $cp['createdResourceGroups'] = @($rgHp)
            $cp['taggedOwnedResources'] = @()
            $cp['roleAssignmentIds'] = @()
            $cp['roleDefinitionIds'] = @()
            $cp['policyAssignmentIds'] = @()
            $cp['policyDefinitionIds'] = @()
            $cp['locksCreated'] = @()
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @(@{
                resourceId     = "$rgHp/providers/Microsoft.KeyVault/managedHSMs/mhsm-lab-01"
                name           = 'mhsm-lab-01'
                location       = 'eastus2'
                subscriptionId = $script:SubId
            })
            $cp['outputs']['hostPoolResourceId'] = ''
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = ''
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }

            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $rgHp; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') }) }
            Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzKeyVaultManagedHsm { $null }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }
            Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }

            # Case 1: Get-AzResourceGroup throws -> ExitCode 1
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { throw 'ARM 503' }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { @() }
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
            $rRgErr = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rRgErr.ExitCode | Should -Be 1
            ($rRgErr.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:Get-AzResourceGroup'

            # Case 2: Get-AzKeyVault -InRemovedState throws -> ExitCode 1
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { throw 'KeyVault query 403' }
            $rKvErr = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rKvErr.ExitCode | Should -Be 1
            ($rKvErr.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:Get-AzKeyVault'

            # Case 3: Get-AzKeyVaultManagedHsm -InRemovedState throws -> ExitCode 1
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { throw 'ManagedHSM query 500' }
            $rHsmCmdErr = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rHsmCmdErr.ExitCode | Should -Be 1
            ($rHsmCmdErr.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:Get-AzKeyVaultManagedHsm'

            # Case 4: REST deletedManagedHSMs fallback: StatusCode 200 + empty Content passes; 500 and malformed JSON fail closed
            Mock -ModuleName FederalAvdDeploy Get-Command -ParameterFilter { $Name -eq 'Get-AzKeyVaultManagedHsm' } { $null }
            Mock -ModuleName FederalAvdDeploy Get-Command -ParameterFilter { $Name -eq 'Remove-AzKeyVaultManagedHsm' } { $null }
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
            $rEmpty200 = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rEmpty200.ExitCode | Should -Be 0

            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
                if ($Method -eq 'GET' -and $Path -match 'deletedManagedHSMs') {
                    return [pscustomobject]@{ StatusCode = 500; Content = 'ServerError' }
                }
                return [pscustomobject]@{ StatusCode = 200; Content = '' }
            }
            $rRest500 = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rRest500.ExitCode | Should -Be 1
            ($rRest500.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:deletedManagedHSMs'

            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
                if ($Method -eq 'GET' -and $Path -match 'deletedManagedHSMs') {
                    return [pscustomobject]@{ StatusCode = 200; Content = '{not-valid-json' }
                }
                return [pscustomobject]@{ StatusCode = 200; Content = '' }
            }
            $rBadJson = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rBadJson.ExitCode | Should -Be 1
            ($rBadJson.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:deletedManagedHSMs'

            # Case 5: REST deletedManagedHSMs returning non-empty JSON detects residual soft-deleted HSM -> ExitCode 1
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
                if ($Method -eq 'GET' -and $Path -match 'deletedManagedHSMs') {
                    return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":"mhsm-lab-01"}]}' }
                }
                return [pscustomobject]@{ StatusCode = 200; Content = '' }
            }
            $rSoftHsmFound = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rSoftHsmFound.ExitCode | Should -Be 1
            $rSoftHsmFound.UnexpectedResiduals | Should -Contain 'soft-deleted-hsm:mhsm-lab-01'

            # Case 6: Get-AzRoleAssignment throwing during residual scan -> ExitCode 1
            $cp['roleAssignmentIds'] = @("/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-01")
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { throw 'Graph RBAC 503' }
            $rRaErr = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rRaErr.ExitCode | Should -Be 1
            ($rRaErr.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:Get-AzRoleAssignment'
        }
        finally {
            Remove-Item -LiteralPath $rqDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'scans expanded run-owned residual types across approvedSubscriptions while ignoring pre-existing/reused resources and foreign role assignments' {
        $expDir = Join-Path $script:TdTemp 'expanded-residuals'
        [void](New-HardenedDirectory -Path $expDir)
        try {
            $cpPath = Join-Path $expDir 'deploy-checkpoint.json'
            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $rgLab = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net"
            $rgReused = "/subscriptions/$($script:SubId)/resourceGroups/rg-shared-preexisting"
            $reusedVnet = "$rgReused/providers/Microsoft.Network/virtualNetworks/vnet-shared"
            $reusedSa = "$rgReused/providers/Microsoft.Storage/storageAccounts/sapreexisting"
            $reusedKv = "$rgReused/providers/Microsoft.KeyVault/vaults/kv-preexisting"
            $reusedBastion = "$rgReused/providers/Microsoft.Network/bastionHosts/bas-preexisting"
            $otherRunPe = "$rgReused/providers/Microsoft.Network/privateEndpoints/pe-other-run"
            $foreignSubSa = "/subscriptions/$($script:ForeignSubId)/resourceGroups/rg-other/providers/Microsoft.Storage/storageAccounts/saforeignsub"

            $ownedPe = "$rgReused/providers/Microsoft.Network/privateEndpoints/pe-run-owned"
            $ownedBastion = "$rgLab/providers/Microsoft.Network/bastionHosts/bas-run-owned"
            $ownedGw = "$rgLab/providers/Microsoft.Network/virtualNetworkGateways/vgw-run-owned"
            $ownedErGw = "$rgLab/providers/Microsoft.Network/virtualNetworkGateways/ergw-run-owned"
            $ownedDdos = "$rgLab/providers/Microsoft.Network/ddosProtectionPlans/ddos-run-owned"
            $ownedSa = "$rgReused/providers/Microsoft.Storage/storageAccounts/sarunowned"
            $ownedKv = "$rgReused/providers/Microsoft.KeyVault/vaults/kv-run-owned"
            $ownedHsm = "$rgReused/providers/Microsoft.KeyVault/managedHSMs/mhsm-run-owned"
            $ownedRa = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-01"

            $cp['resolvedConfig']['existingVnetResourceId'] = $reusedVnet
            $cp['resolvedConfigDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cp['resolvedConfig'])
            $cp['createdResourceGroups'] = @($rgLab)
            $cp['taggedOwnedResources'] = @($ownedPe, $reusedVnet)
            $cp['roleAssignmentIds'] = @($ownedRa)
            $cp['roleDefinitionIds'] = @()
            $cp['policyAssignmentIds'] = @()
            $cp['policyDefinitionIds'] = @()
            $cp['locksCreated'] = @()
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @()
            $cp['outputs']['hostPoolResourceId'] = ''
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = ''
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }

            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $rgLab; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') }) }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzPrivateEndpoint { $null }
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { @() }

            $runTag = @{ 'avdops-lab-run' = [string]$cp['labRunId'] }
            $otherRunTag = @{ 'avdops-lab-run' = 'lab-other-999' }

            # First pass: ONLY pre-existing/unowned/foreign resources returned -> ExitCode 0
            Mock -ModuleName FederalAvdDeploy Get-AzResource {
                if ($ResourceGroupName) { return @() }
                switch ($ResourceType) {
                    'Microsoft.Storage/storageAccounts' {
                        return @(
                            [pscustomobject]@{ ResourceId = $reusedSa; Tags = @{} },
                            [pscustomobject]@{ ResourceId = $foreignSubSa; Tags = $runTag }
                        )
                    }
                    'Microsoft.Network/privateEndpoints' {
                        return @([pscustomobject]@{ ResourceId = $otherRunPe; Tags = $otherRunTag })
                    }
                    'Microsoft.Network/bastionHosts' {
                        return @([pscustomobject]@{ ResourceId = $reusedBastion; Tags = @{} })
                    }
                    'Microsoft.KeyVault/vaults' {
                        return @([pscustomobject]@{ ResourceId = $reusedKv; Tags = @{} })
                    }
                    default { return @() }
                }
            }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment {
                @([pscustomobject]@{ RoleAssignmentId = 'foreign-ra-99'; RoleDefinitionId = 'rd-other' })
            }

            $rClean = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rClean.ExitCode | Should -Be 0
            $rClean.UnexpectedResiduals.Count | Should -Be 0

            # Second pass: run-owned residuals across all 7 resource types (incl. VPN & ExpressRoute gateways) + run-owned roleAssignment -> all detected (ExitCode 1)
            Mock -ModuleName FederalAvdDeploy Get-AzResource {
                if ($ResourceGroupName) { return @() }
                switch ($ResourceType) {
                    'Microsoft.Network/privateEndpoints'       { return @([pscustomobject]@{ ResourceId = $ownedPe; Tags = $runTag }) }
                    'Microsoft.Network/bastionHosts'           { return @([pscustomobject]@{ ResourceId = $ownedBastion; Tags = $runTag }, [pscustomobject]@{ ResourceId = $reusedBastion; Tags = @{} }) }
                    'Microsoft.Network/virtualNetworkGateways' { return @([pscustomobject]@{ ResourceId = $ownedGw; Tags = $runTag }, [pscustomobject]@{ ResourceId = $ownedErGw; Tags = $runTag }) }
                    'Microsoft.Network/ddosProtectionPlans'    { return @([pscustomobject]@{ ResourceId = $ownedDdos; Tags = $runTag }) }
                    'Microsoft.Storage/storageAccounts'        { return @([pscustomobject]@{ ResourceId = $ownedSa; Tags = $runTag }, [pscustomobject]@{ ResourceId = $reusedSa; Tags = @{} }) }
                    'Microsoft.KeyVault/vaults'                { return @([pscustomobject]@{ ResourceId = $ownedKv; Tags = $runTag }, [pscustomobject]@{ ResourceId = $reusedKv; Tags = @{} }) }
                    'Microsoft.KeyVault/managedHSMs'           { return @([pscustomobject]@{ ResourceId = $ownedHsm; Tags = $runTag }) }
                    default { return @() }
                }
            }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment {
                @(
                    [pscustomobject]@{ RoleAssignmentId = 'foreign-ra-99'; RoleDefinitionId = 'rd-other' },
                    [pscustomobject]@{ RoleAssignmentId = 'ra-01'; RoleDefinitionId = 'rd-lab' }
                )
            }

            $rDirty = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rDirty.ExitCode | Should -Be 1
            foreach ($expected in @($ownedPe, $ownedBastion, $ownedGw, $ownedErGw, $ownedDdos, $ownedSa, $ownedKv, $ownedHsm, $ownedRa)) {
                $rDirty.UnexpectedResiduals | Should -Contain $expected
            }
            $rDirty.UnexpectedResiduals | Should -Not -Contain $reusedSa
            $rDirty.UnexpectedResiduals | Should -Not -Contain $reusedKv
            $rDirty.UnexpectedResiduals | Should -Not -Contain $reusedBastion
            $rDirty.UnexpectedResiduals | Should -Not -Contain $foreignSubSa
            $rDirty.UnexpectedResiduals | Should -Not -Contain $otherRunPe
            $rDirty.UnexpectedResiduals | Should -Not -Contain 'foreign-ra-99'

            # Third pass: checkpoint ownershipManifest.preExistingResourceIds also excludes pre-existing resources even if tagged or listed
            $cp['ownershipManifest'] = [ordered]@{
                labRunId               = [string]$cp['labRunId']
                approvedSubscriptions  = @($script:SubId)
                preExistingResourceIds = @($ownedSa)
                capturedAtUtc          = '2026-12-24T04:00:00Z'
            }
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
            $rWithManifest = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rWithManifest.ExitCode | Should -Be 1
            $rWithManifest.UnexpectedResiduals | Should -Not -Contain $ownedSa
            $rWithManifest.UnexpectedResiduals | Should -Contain $ownedPe

            # Fourth pass: foreign-ra-99 blocks custom roleDefinition deletion (BlockedResources -> ExitCode 2), without escalating to ExitCode 1
            [void]$cp.Remove('ownershipManifest')
            $cp['roleDefinitionIds'] = @("/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleDefinitions/rd-custom-1")
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
            Mock -ModuleName FederalAvdDeploy Get-AzResource {
                if ($ResourceGroupName) { return @() }
                if ($ResourceType -eq 'Microsoft.Storage/storageAccounts') { return @([pscustomobject]@{ ResourceId = $reusedSa; Tags = @{} }) }
                return @()
            }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment {
                @([pscustomobject]@{ RoleAssignmentId = 'foreign-ra-99'; RoleDefinitionId = 'rd-custom-1' })
            }
            $rForeignBlock = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $rForeignBlock.ExitCode | Should -Be 2
            $rForeignBlock.UnexpectedResiduals.Count | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $expDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'records non-404 Remove-AzPolicyAssignment failures in BlockedResources while ignoring 404/NotFound' {
        $paDir = Join-Path $script:TdTemp 'policy-assign-blocked'
        [void](New-HardenedDirectory -Path $paDir)
        try {
            $cpPath = Join-Path $paDir 'deploy-checkpoint.json'
            $rgId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-pa"
            $pa404 = "$rgId/providers/Microsoft.Authorization/policyAssignments/pa-gone"
            $pa500 = "$rgId/providers/Microsoft.Authorization/policyAssignments/pa-locked"

            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $cp['createdResourceGroups'] = @($rgId)
            $cp['taggedOwnedResources'] = @()
            $cp['policyAssignmentIds'] = @($pa404, $pa500)
            $cp['policyDefinitionIds'] = @()
            $cp['roleAssignmentIds'] = @()
            $cp['roleDefinitionIds'] = @()
            $cp['locksCreated'] = @()
            $cp['keyVaults'] = @()
            $cp['managedHsms'] = @()
            $cp['outputs']['hostPoolResourceId'] = ''
            $cp['outputs']['logAnalyticsWorkspaceResourceId'] = ''
            [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

            $ctx = New-MockAzContext
            $pinFn = { param($s, $t, $c) return $ctx }

            Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $rgId; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') }) }
            Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Remove-AzPolicyAssignment {
                if ($Id -like '*pa-gone') { throw 'PolicyAssignmentNotFound: 404 NotFound' }
                throw 'AuthorizationFailed: 403 Forbidden deleting policy assignment'
            }

            $res = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot
            $res.ExitCode | Should -Be 2
            @($res.BlockedResources | Where-Object { $_['resourceId'] -eq $pa500 }).Count | Should -Be 1
            @($res.BlockedResources | Where-Object { $_['resourceId'] -eq $pa404 }).Count | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $paDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe '10. Step 6 Handoffs, Public Redaction Parity, Byte-Level Leak Gate, and ADR 0046 Footer' {
    BeforeAll {
        $script:RedTemp = New-IsolatedTempDir -Prefix 'avdops-red-'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:RedTemp) {
            Remove-Item -LiteralPath $script:RedTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'redacts GUIDs (with zero PUBLIC_IDS exemption), RFC1918/public IPs, IPv6, all 14 azureDnsSuffixes, macOS/Linux/Win home paths, ANF mounts, and known[]' {
        $contract = (Get-DeployContract -RepoRoot $script:RepoRoot).Contract
        $dnsSamples = @($contract['azureDnsSuffixes'] | ForEach-Object { "svc1.$_" })
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $raw = @(
            "sub=$($script:SubId)",
            'builtin=00000003-0000-0000-c000-000000000000',
            'priv=10.0.0.4/24 pub=198.51.100.10',
            'v6a=2001:db8::1 v6b=::1',
            'upn=admin@contoso.mail.onmicrosoft.us',
            ($dnsSamples -join ' '),
            'mac=/Users/alice/work linux=/home/bob/run win=C:\Users\charlie\docs',
            'anf=\\10.0.0.5\vol1',
            "vm=avdsh-0 run=$($cfg['labRunId'])"
        ) -join ' '

        $red = ConvertTo-PublicRedactedText -Text $raw -Config $cfg -VirtualMachineNames @('avdsh-0') -RepoRoot $script:RepoRoot
        $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
        (Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes($red.Text)) -KnownValues $red.KnownValues -RepoRoot $script:RepoRoot -ContextLabel 'unit-test') | Should -BeTrue

        foreach ($leak in @($script:SubId, '00000003-0000-0000-c000-000000000000', '10.0.0.4', '198.51.100.10', '2001:db8::1', 'alice', 'bob', 'charlie', 'vol1', 'avdsh-0', $cfg['labRunId']) + $dnsSamples) {
            $red.Text.Contains($leak) | Should -BeFalse -Because "leaked '$leak' in '$($red.Text)'"
        }

        # Final-byte fail-closed gate rejects surviving GUID, RFC1918 IP, ANSI escape, unredacted SAS/AccountKey, or 3-4 char known identifier
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes("leak $($script:SubId)")) -RepoRoot $script:RepoRoot } | Should -Throw '*raw GUID*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes('leak 10.0.0.4')) -RepoRoot $script:RepoRoot } | Should -Throw '*IPv4*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes("leak `e[31mred`e[0m")) -RepoRoot $script:RepoRoot } | Should -Throw '*ANSI*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes('leak ?sv=2022-11-02&sig=RealSigValue123')) -RepoRoot $script:RepoRoot } | Should -Throw '*secret/token*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes('leak AccountKey=RealKeyValue123==')) -RepoRoot $script:RepoRoot } | Should -Throw '*secret/token*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes('leak avdlab')) -KnownValues @('avdlab') -RepoRoot $script:RepoRoot } | Should -Throw '*known identifier*'

        # Already-redacted SAS/AccountKey placeholders pass; 3-4 char known[] uses token-boundary matching (avd/ab12 redacted, FederalAVD preserved)
        $shortInput = 'FederalAVD ran avd and ab12 with ?sv=<secret>&sig=<secret> AccountKey=<secret>'
        $shortRed = ConvertTo-PublicRedactedText -Text $shortInput -ExtraKnown @('avd', 'ab12') -RepoRoot $script:RepoRoot
        $shortRed.Text | Should -Match 'FederalAVD'
        $shortRed.Text | Should -Not -Match '\bavd\b'
        $shortRed.Text | Should -Not -Match '\bab12\b'
        (Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes($shortRed.Text)) -KnownValues $shortRed.KnownValues -RepoRoot $script:RepoRoot) | Should -BeTrue
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes('Standalone ab12 token')) -KnownValues @('ab12') -RepoRoot $script:RepoRoot } | Should -Throw '*known identifier*'
    }

    It 'exports schema-valid local-attach & public-redacted handoffs and writes summary reports with ADR 0046 provenance footer' {
        $outDir = Join-Path $script:RedTemp 'exports'
        [void](New-HardenedDirectory -Path $outDir)
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['isLab'] = $false
        $cfg['externalAttachEligible'] = $true
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture

        $handoffs = Export-FederalAvdHandoff -Config $cfg -CheckpointData $cp -OutputPath $outDir -RepoRoot $script:RepoRoot
        $localDoc = Read-DeployJsonSafe -Path $handoffs.localAttach
        $pubDoc = Read-DeployJsonSafe -Path $handoffs.publicRedacted
        $handoffSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).HandoffSchema

        (Test-DeployJsonSchema -Data $localDoc -Schema $handoffSchema).Valid | Should -BeTrue
        (Test-DeployJsonSchema -Data $pubDoc -Schema $handoffSchema).Valid | Should -BeTrue
        $localDoc['externalAttachEligible'] | Should -BeFalse
        $pubDoc['externalAttachEligible'] | Should -BeFalse
        ([System.IO.File]::ReadAllText($handoffs.publicRedacted)) | Should -Not -Match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

        $start = [DateTimeOffset]::Parse('2026-12-24T04:00:00Z')
        $end = [DateTimeOffset]::Parse('2026-12-24T04:12:34Z')
        $reports = Write-DeploySummaryReport -Config $cfg -CheckpointData $cp -OutputPath $outDir `
            -StartUtc $start -EndUtc $end -WarningCount 1 -GoBatchRef 'go batch lab01 $300.00' -RepoRoot $script:RepoRoot

        $internalMd = [System.IO.File]::ReadAllText($reports.summary)
        $publicMd = [System.IO.File]::ReadAllText($reports.summaryPublicRedacted)

        $internalMd | Should -Match '^INTERNAL -- contains tenant identifiers; share summary-public-redacted\.md instead'
        $publicMd | Should -Not -Match 'INTERNAL -- contains tenant identifiers'

        foreach ($md in @($internalMd, $publicMd)) {
            $md | Should -Match 'ScriptVersion / Commit SHA'
            $md | Should -Match 'EstimateDigest'
            $md | Should -Match 'GoBatchRef'
            $md | Should -Match 'StartUtc'
            $md | Should -Match 'EndUtc'
            $md | Should -Match 'Duration'
            $md | Should -Match 'PowerShell'
            $md | Should -Match 'ExecutionHost'
            $md | Should -Match 'AzModules'
            $md | Should -Match 'WarningCount'
            $md | Should -Match '(?m)^Report Complete\s*$'
        }
    }

    It 'coerces JArray or enumerable ARM output elements to strings for checkpoint, handoff, and summary exports' {
        $outDir = Join-Path $script:RedTemp 'exports-jarray'
        [void](New-HardenedDirectory -Path $outDir)
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $sub = [string]$cfg['targetSubscriptionId']
        $subnetId = "/subscriptions/$sub/resourceGroups/rg-avd-net/providers/Microsoft.Network/virtualNetworks/vnet-avd/subnets/snet-sh"
        $stId = "/subscriptions/$sub/resourceGroups/rg-avd-st/providers/Microsoft.Storage/storageAccounts/stavd01"

        $jArrayType = 'Newtonsoft.Json.Linq.JArray' -as [type]
        if ($null -ne $jArrayType) {
            $subnetArr = $jArrayType::Parse("[`"$subnetId`"]")
            $stArr = $jArrayType::Parse("[`"$stId`"]")
            $vmArr = $jArrayType::Parse('["vm-0","vm-1"]')
        }
        else {
            # Fallback wrapper mimicking Newtonsoft JValue (IEnumerable whose ToString() yields scalar string)
            if (-not ('AvdOpsTest.EnumerableScalarToken' -as [type])) {
                Add-Type -TypeDefinition @'
using System.Collections;
namespace AvdOpsTest {
    public sealed class EnumerableScalarToken : IEnumerable {
        private readonly string _val;
        public EnumerableScalarToken(string val) { _val = val; }
        public IEnumerator GetEnumerator() { yield break; }
        public override string ToString() { return _val; }
    }
}
'@
            }
            $subnetArr = @([AvdOpsTest.EnumerableScalarToken]::new($subnetId))
            $stArr = @([AvdOpsTest.EnumerableScalarToken]::new($stId))
            $vmArr = @([AvdOpsTest.EnumerableScalarToken]::new('vm-0'), [AvdOpsTest.EnumerableScalarToken]::new('vm-1'))
        }

        if (-not $cp.Contains('outputs') -or $null -eq $cp['outputs']) { $cp['outputs'] = [ordered]@{} }
        $cp['outputs']['subnetResourceIds'] = $subnetArr
        $cp['outputs']['fslogixLocalProfileStorageAccountResourceIds'] = $stArr
        $cp['outputs']['virtualMachineNames'] = $vmArr

        $handoffs = Export-FederalAvdHandoff -Config $cfg -CheckpointData $cp -OutputPath $outDir -RepoRoot $script:RepoRoot
        $localRaw = [System.IO.File]::ReadAllText($handoffs.localAttach)
        $localRaw | Should -Not -Match '\[\s*\[\s*\]'
        $localDoc = Read-DeployJsonSafe -Path $handoffs.localAttach
        $pubDoc = Read-DeployJsonSafe -Path $handoffs.publicRedacted
        $handoffSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).HandoffSchema
        (Test-DeployJsonSchema -Data $localDoc -Schema $handoffSchema).Valid | Should -BeTrue
        (Test-DeployJsonSchema -Data $pubDoc -Schema $handoffSchema).Valid | Should -BeTrue
        @($localDoc['outputs']['subnetResourceIds']) | Should -Be @($subnetId)
        @($localDoc['outputs']['fslogixLocalProfileStorageAccountResourceIds']) | Should -Be @($stId)

        $reports = Write-DeploySummaryReport -Config $cfg -CheckpointData $cp -OutputPath $outDir `
            -StartUtc ([DateTimeOffset]::Parse('2026-12-25T08:40:00Z')) `
            -EndUtc ([DateTimeOffset]::Parse('2026-12-25T08:41:00Z')) `
            -GoBatchRef 'go batch lab01 $300.00' -RepoRoot $script:RepoRoot
        [System.IO.File]::ReadAllText($reports.summaryPublicRedacted) | Should -Not -Match '\bvm-0\b'
    }
}

Describe 'FederalAvdDeploy C37 Hub-Routing Wiring (networking stage)' {
    BeforeAll {
        $script:C37HubTemp = New-IsolatedTempDir -Prefix 'avdops-c37hub-'
        $script:HubWriteSub = '33333333-3333-3333-3333-333333333333'
        $script:HubRoSub = '44444444-4444-4444-4444-444444444444'
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:C37HubTemp) {
            Remove-Item -LiteralPath $script:C37HubTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'emits customDNSServers (exact casing), includeAvdBypassRoutes, virtualNetworkGatewayOnHub, hubVnetResourceId (when writable), and maps 9-from-16 Private DNS zones' {
        $stageDir = Join-Path $script:C37HubTemp 'writable-hub'
        [void](New-HardenedDirectory -Path $stageDir)
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['approvedSubscriptions'] = @($script:SubId, $script:HubWriteSub)
        $cfg['defaultRouting'] = 'nva'
        $cfg['nvaIpAddress'] = '10.0.128.4'
        $cfg['includeAvdBypassRoutes'] = $true
        $cfg['customDnsServers'] = @('10.0.128.4', '10.0.128.4', '10.0.128.5')
        $cfg['virtualNetworkGatewayOnHub'] = $true
        $cfg['hubVnetResourceId'] = "/subscriptions/$($script:HubWriteSub)/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub"
        $cfg['privateDnsZonesSubscriptionId'] = $script:HubWriteSub

        $zones16 = [ordered]@{}
        foreach ($zk in @('agentSvc','azureAutomation','websites','websitesScm','avdFeed','avdGlobalFeed','file','queue','table','blob','vault','monitor','ods','oms','sql','backup')) {
            $zones16[$zk] = "/subscriptions/$($script:HubWriteSub)/resourceGroups/rg-hub/providers/Microsoft.Network/privateDnsZones/privatelink.$zk.example"
        }
        $cfg['existingPrivateDnsZoneResourceIds'] = $zones16

        $pFile = New-InertParametersFile -Stage 'networking' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $doc = Read-DeployJsonSafe -Path $pFile
        $p = $doc['parameters']

        $p['defaultRouting']['value'] | Should -Be 'nva'
        $p['nvaIpAddress']['value'] | Should -Be '10.0.128.4'
        $p['includeAvdBypassRoutes']['value'] | Should -BeTrue
        $p.Contains('customDNSServers') | Should -BeTrue
        @($p['customDNSServers']['value']) | Should -Be @('10.0.128.4', '10.0.128.5')
        $p['virtualNetworkGatewayOnHub']['value'] | Should -BeTrue
        $p['hubVnetResourceId']['value'] | Should -Be $cfg['hubVnetResourceId']
        $p['privateDNSZonesSubscriptionId']['value'] | Should -Be $script:HubWriteSub
        $p['linkPrivateDnsZonesToNewVnet']['value'] | Should -BeTrue

        # Exact 9 FederalAVD-supported zone parameters emitted
        $p['backupPrivateDnsZoneResourceId']['value'] | Should -Be $zones16['backup']
        $p['blobPrivateDnsZoneResourceId']['value'] | Should -Be $zones16['blob']
        $p['filePrivateDnsZoneResourceId']['value'] | Should -Be $zones16['file']
        $p['queuePrivateDnsZoneResourceId']['value'] | Should -Be $zones16['queue']
        $p['tablePrivateDnsZoneResourceId']['value'] | Should -Be $zones16['table']
        $p['vaultPrivateDnsZoneResourceId']['value'] | Should -Be $zones16['vault']
        $p['avdFeedZoneId']['value'] | Should -Be $zones16['avdFeed']
        $p['avdGlobalFeedZoneId']['value'] | Should -Be $zones16['avdGlobalFeed']
        $p['websitesPrivateDnsZoneResourceId']['value'] | Should -Be $zones16['websites']

        # Non-FederalAVD union keys are NOT emitted
        foreach ($extraK in @('agentSvc', 'azureAutomation', 'websitesScm', 'monitor', 'ods', 'oms', 'sql')) {
            $p.Contains($extraK) | Should -BeFalse
        }
    }

    It 'rejects includeAvdBypassRoutes=true when defaultRouting is not nva' {
        $stageDir = Join-Path $script:C37HubTemp 'bad-bypass'
        [void](New-HardenedDirectory -Path $stageDir)
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['defaultRouting'] = 'nat'
        $cfg['includeAvdBypassRoutes'] = $true
        { New-InertParametersFile -Stage 'networking' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*includeAvdBypassRoutes=true requires defaultRouting=''nva''*'
    }

    It 'gates hubVnetResourceId on Hub peering writability and omits cross-sub Private DNS write params with diagnostic notice when readOnlyPlatformSubscriptions contains Hub/DNS sub' {
        $stageDir = Join-Path $script:C37HubTemp 'ro-hub-dns'
        [void](New-HardenedDirectory -Path $stageDir)
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['approvedSubscriptions'] = @($script:SubId)
        $cfg['readOnlyPlatformSubscriptions'] = @($script:HubRoSub)
        $cfg['defaultRouting'] = 'nva'
        $cfg['nvaIpAddress'] = '10.0.128.4'
        $cfg['customDnsServers'] = @('10.0.128.4')
        $cfg['hubVnetResourceId'] = "/subscriptions/$($script:HubRoSub)/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub"
        $cfg['privateDnsZonesSubscriptionId'] = $script:HubRoSub
        $cfg['resourceGroupOverrides'] = [ordered]@{
            vnetResourceGroupName            = 'rg-avd-net'
            privateDNSZonesResourceGroupName = 'rg-hub-dns'
        }
        $cfg['existingPrivateDnsZoneResourceIds'] = [ordered]@{
            blob    = "/subscriptions/$($script:HubRoSub)/resourceGroups/rg-hub-dns/providers/Microsoft.Network/privateDnsZones/privatelink.blob.core.windows.net"
            avdFeed = "/subscriptions/$($script:HubRoSub)/resourceGroups/rg-hub-dns/providers/Microsoft.Network/privateDnsZones/privatelink.wvd.microsoft.com"
        }

        $warns = @()
        $pFile = New-InertParametersFile -Stage 'networking' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot -WarningVariable warns
        $doc = Read-DeployJsonSafe -Path $pFile
        $p = $doc['parameters']

        $p.Contains('hubVnetResourceId') | Should -BeFalse
        $p.Contains('privateDNSZonesSubscriptionId') | Should -BeFalse
        $p.Contains('privateDNSZonesResourceGroupName') | Should -BeFalse
        $p.Contains('blobPrivateDnsZoneResourceId') | Should -BeFalse
        $p.Contains('avdFeedZoneId') | Should -BeFalse
        $p.Contains('linkPrivateDnsZonesToNewVnet') | Should -BeFalse
        $p['vnetResourceGroupName']['value'] | Should -Be 'rg-avd-net'
        @($p['customDNSServers']['value']) | Should -Be @('10.0.128.4')

        $warnText = ($warns | ForEach-Object { [string]$_ }) -join "`n"
        $warnText | Should -Match 'hubVnetResourceId.*read-only'
        $warnText | Should -Match 'Hub DINE policy or platform DNS admin'
    }
}

Describe 'Wave 2A: -ContractRoot Dual-Layout Resolution & Fail-Closed SHA-256 Lockfiles' {
    BeforeAll {
        $script:CrTemp = New-IsolatedTempDir -Prefix 'avdops-cr-'

        function script:New-LockFileForJson {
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

        function script:New-TestContractRoot {
            param(
                [Parameter(Mandatory)][string]$RootDir,
                [Parameter(Mandatory)][ValidateSet('repo', 'flat')][string]$Layout,
                [string]$CustomPinnedSha40 = ''
            )
            $deployDest = if ($Layout -eq 'repo') { Join-Path $RootDir 'site/deploy' } else { $RootDir }
            $probeDest = if ($Layout -eq 'repo') { Join-Path $RootDir 'scripts/deploy/probe-contract.json' } else { Join-Path $RootDir 'probe-contract.json' }
            [void][System.IO.Directory]::CreateDirectory($deployDest)
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $probeDest))

            $files = @(
                'deploy-contract.json',
                'deploy-config.schema.json',
                'deploy-checkpoint.schema.json',
                'federalavd-handoff.schema.json',
                'byo-deployer-handoff.schema.json',
                'federalavd-schema-snapshot.json',
                'retail-prices.snapshot.json',
                'caf-binding.schema.json'
            )
            foreach ($fn in $files) {
                $raw = [System.IO.File]::ReadAllText((Join-Path $script:SourceDeployDir $fn), [System.Text.UTF8Encoding]::new($false))
                if ($fn -eq 'deploy-contract.json' -and -not [string]::IsNullOrWhiteSpace($CustomPinnedSha40)) {
                    $obj = $raw | ConvertFrom-Json -AsHashtable
                    $obj['pinnedSha40'] = $CustomPinnedSha40
                    $raw = $obj | ConvertTo-Json -Depth 12
                }
                $rawLf = $raw -replace "`r`n", "`n" -replace "`r", "`n"
                [System.IO.File]::WriteAllText((Join-Path $deployDest $fn), $rawLf, [System.Text.UTF8Encoding]::new($false))
            }
            New-LockFileForJson -TargetPath (Join-Path $deployDest 'deploy-contract.json') -LockPath (Join-Path $deployDest 'deploy-contract.lock.json') -CatalogPathLabel 'site/deploy/deploy-contract.json'
            New-LockFileForJson -TargetPath (Join-Path $deployDest 'retail-prices.snapshot.json') -LockPath (Join-Path $deployDest 'retail-prices.lock.json') -CatalogPathLabel 'site/deploy/retail-prices.snapshot.json'

            $probeRaw = ([System.IO.File]::ReadAllText($script:SourceProbePath, [System.Text.UTF8Encoding]::new($false))) -replace "`r`n", "`n" -replace "`r", "`n"
            [System.IO.File]::WriteAllText($probeDest, $probeRaw, [System.Text.UTF8Encoding]::new($false))
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:CrTemp) {
            Remove-Item -LiteralPath $script:CrTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'resolves both repo-shaped and flat vendored -ContractRoot layouts and isolates cached bundles across roots' {
        $repoSha = 'a' * 40
        $flatSha = 'b' * 40
        $repoShapeRoot = Join-Path $script:CrTemp 'repo-shaped'
        $flatRoot = Join-Path $script:CrTemp 'flat-vendored'
        New-TestContractRoot -RootDir $repoShapeRoot -Layout 'repo' -CustomPinnedSha40 $repoSha
        New-TestContractRoot -RootDir $flatRoot -Layout 'flat' -CustomPinnedSha40 $flatSha

        # Default repo load first
        $defBundle = Get-DeployContract -RepoRoot $script:RepoRoot -ForceReload
        $defBundle.ContractRoot | Should -BeNullOrEmpty
        $expectedDefaultLayout = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) { 'repo' } else { 'flat' }
        $defBundle.ContractLayout | Should -Be $expectedDefaultLayout

        # Switching to repo-shaped -ContractRoot does not return stale default cache
        $repoBundle = Get-DeployContract -ContractRoot $repoShapeRoot
        $repoBundle.ContractLayout | Should -Be 'repo'
        $repoBundle.ContractRoot | Should -Be ([System.IO.Path]::GetFullPath($repoShapeRoot))
        $repoBundle.Contract['pinnedSha40'] | Should -Be $repoSha

        # Switching to flat -ContractRoot does not return stale repo-shaped cache
        $flatBundle = Get-DeployContract -ContractRoot $flatRoot
        $flatBundle.ContractLayout | Should -Be 'flat'
        $flatBundle.ContractRoot | Should -Be ([System.IO.Path]::GetFullPath($flatRoot))
        $flatBundle.Contract['pinnedSha40'] | Should -Be $flatSha

        # Probe contract resolves cleanly in both layouts and caches by SourcePath
        $pRepo = Get-ProbeContract -ContractRoot $repoShapeRoot
        $pFlat = Get-ProbeContract -ContractRoot $flatRoot
        $pRepo['schema'] | Should -Be 'federalavd-probe-contract/v1'
        $pFlat['schema'] | Should -Be 'federalavd-probe-contract/v1'

        # Restore default cache cleanly
        [void](Get-DeployContract -RepoRoot $script:RepoRoot -ForceReload)
    }

    It 'executes Invoke-FederalAvdDeploy.ps1 -EstimateOnly end-to-end against both repo-shaped and flat -ContractRoot' {
        $flatCliRoot = Join-Path $script:CrTemp 'cli-flat'
        New-TestContractRoot -RootDir $flatCliRoot -Layout 'flat'
        $repoCliRoot = Join-Path $script:CrTemp 'cli-repo'
        New-TestContractRoot -RootDir $repoCliRoot -Layout 'repo'

        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['teardownDeadlineUtc'] = '2027-01-03T04:00:00Z'
        $cfg['horizonDays'] = 7
        $cfgFile = Join-Path $script:CrTemp 'cli-cfg.json'
        $cfgLf = (($cfg | ConvertTo-Json -Depth 12) -replace "`r`n", "`n") + "`n"
        [System.IO.File]::WriteAllText($cfgFile, $cfgLf, [System.Text.UTF8Encoding]::new($false))

        $flatOut = & pwsh -NoProfile -NonInteractive -File $script:EntryScriptPath -ConfigFile $cfgFile -EstimateOnly -NowUtc '2026-12-27T04:00:00Z' -ContractRoot $flatCliRoot 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($flatOut -join "`n")

        $repoOut = & pwsh -NoProfile -NonInteractive -File $script:EntryScriptPath -ConfigFile $cfgFile -EstimateOnly -NowUtc '2026-12-27T04:00:00Z' -ContractRoot $repoCliRoot 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($repoOut -join "`n")
    }

    It 'fails closed on missing lockfiles, tampered SHA-256, byte-length mismatch, CR bytes, missing files, symlinked ContractRoot, and missing probe-contract' {
        # 1. Missing deploy-contract.lock.json
        $missContractLock = Join-Path $script:CrTemp 'neg-miss-contract-lock'
        New-TestContractRoot -RootDir $missContractLock -Layout 'flat'
        Remove-Item -LiteralPath (Join-Path $missContractLock 'deploy-contract.lock.json') -Force
        { Get-DeployContract -ContractRoot $missContractLock -ForceReload } | Should -Throw '*E_CONTRACT_INTEGRITY*'

        # 2. Missing retail-prices.lock.json
        $missPriceLock = Join-Path $script:CrTemp 'neg-miss-price-lock'
        New-TestContractRoot -RootDir $missPriceLock -Layout 'flat'
        Remove-Item -LiteralPath (Join-Path $missPriceLock 'retail-prices.lock.json') -Force
        { Get-DeployContract -ContractRoot $missPriceLock -ForceReload } | Should -Throw '*E_PRICING_INTEGRITY*'

        # 3. Tampered rawLfSha256 in deploy-contract.lock.json
        $tamperHash = Join-Path $script:CrTemp 'neg-tamper-hash'
        New-TestContractRoot -RootDir $tamperHash -Layout 'flat'
        $lockPath = Join-Path $tamperHash 'deploy-contract.lock.json'
        $lockDoc = Read-DeployJsonSafe -Path $lockPath
        $lockDoc['rawLfSha256'] = 'sha256:' + ('0' * 64)
        [System.IO.File]::WriteAllText($lockPath, ((($lockDoc | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
        { Get-DeployContract -ContractRoot $tamperHash -ForceReload } | Should -Throw '*rawLfSha256 mismatch*'

        # 4. Byte-length mismatch in retail-prices.lock.json
        $tamperBytes = Join-Path $script:CrTemp 'neg-tamper-bytes'
        New-TestContractRoot -RootDir $tamperBytes -Layout 'flat'
        $pLockPath = Join-Path $tamperBytes 'retail-prices.lock.json'
        $pLockDoc = Read-DeployJsonSafe -Path $pLockPath
        $pLockDoc['bytes'] = [int64]$pLockDoc['bytes'] + 1
        [System.IO.File]::WriteAllText($pLockPath, ((($pLockDoc | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
        { Get-DeployContract -ContractRoot $tamperBytes -ForceReload } | Should -Throw '*byte length mismatch*'

        # 5. CR byte (0x0D) rejection even when lockfile matches CR bytes
        $crDir = Join-Path $script:CrTemp 'neg-cr-byte'
        New-TestContractRoot -RootDir $crDir -Layout 'flat'
        $crTarget = Join-Path $crDir 'deploy-contract.json'
        $crText = ([System.IO.File]::ReadAllText($crTarget, [System.Text.UTF8Encoding]::new($false))) -replace "`n", "`r`n"
        [System.IO.File]::WriteAllText($crTarget, $crText, [System.Text.UTF8Encoding]::new($false))
        New-LockFileForJson -TargetPath $crTarget -LockPath (Join-Path $crDir 'deploy-contract.lock.json') -CatalogPathLabel 'site/deploy/deploy-contract.json'
        { Get-DeployContract -ContractRoot $crDir -ForceReload } | Should -Throw '*CR bytes*'

        # 6. Get-ProbeContract fails closed with no $PSScriptRoot fallback when -ContractRoot lacks probe-contract.json
        $noProbeDir = Join-Path $script:CrTemp 'neg-no-probe'
        New-TestContractRoot -RootDir $noProbeDir -Layout 'flat'
        Remove-Item -LiteralPath (Join-Path $noProbeDir 'probe-contract.json') -Force
        { Get-ProbeContract -ContractRoot $noProbeDir -ForceReload } | Should -Throw '*Missing required probe-contract.json*'

        # 7. Symlink / junction ContractRoot rejection
        $realTargetDir = Join-Path $script:CrTemp 'sym-real-target'
        New-TestContractRoot -RootDir $realTargetDir -Layout 'flat'
        $linkDir = Join-Path $script:CrTemp 'sym-contract-root'
        $linkCreated = $false
        try {
            New-Item -ItemType SymbolicLink -Path $linkDir -Target $realTargetDir -ErrorAction Stop | Out-Null
            $linkCreated = $true
        }
        catch {
            if ($IsWindows) {
                try {
                    New-Item -ItemType Junction -Path $linkDir -Target $realTargetDir -ErrorAction Stop | Out-Null
                    $linkCreated = $true
                }
                catch { }
            }
        }
        if ($linkCreated) {
            { Get-DeployContract -ContractRoot $linkDir -ForceReload } | Should -Throw '*reparse*'
            { Get-ProbeContract -ContractRoot $linkDir -ForceReload } | Should -Throw '*reparse*'
        }

        # 8. Post-cache disk tamper fails closed on next Get-DeployContract call WITHOUT -ForceReload
        $cachedTamperRoot = Join-Path $script:CrTemp 'neg-cached-tamper'
        New-TestContractRoot -RootDir $cachedTamperRoot -Layout 'flat'
        $warmBundle = Get-DeployContract -ContractRoot $cachedTamperRoot -ForceReload
        $warmBundle.ContractLayout | Should -Be 'flat'
        $cachedLockPath = Join-Path $cachedTamperRoot 'deploy-contract.lock.json'
        $cachedLockDoc = Read-DeployJsonSafe -Path $cachedLockPath
        $cachedLockDoc['rawLfSha256'] = 'sha256:' + ('f' * 64)
        [System.IO.File]::WriteAllText($cachedLockPath, ((($cachedLockDoc | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
        { Get-DeployContract -ContractRoot $cachedTamperRoot } | Should -Throw '*rawLfSha256 mismatch*'

        $cachedPriceTamperRoot = Join-Path $script:CrTemp 'neg-cached-price-tamper'
        New-TestContractRoot -RootDir $cachedPriceTamperRoot -Layout 'flat'
        $warmPriceBundle = Get-DeployContract -ContractRoot $cachedPriceTamperRoot -ForceReload
        $warmPriceBundle.ContractLayout | Should -Be 'flat'
        $cachedPriceTarget = Join-Path $cachedPriceTamperRoot 'retail-prices.snapshot.json'
        $origPriceText = [System.IO.File]::ReadAllText($cachedPriceTarget, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($cachedPriceTarget, ($origPriceText + ' '), [System.Text.UTF8Encoding]::new($false))
        { Get-DeployContract -ContractRoot $cachedPriceTamperRoot } | Should -Throw '*E_PRICING_INTEGRITY*'

        # Restore default cache cleanly
        [void](Get-DeployContract -RepoRoot $script:RepoRoot -ForceReload)
    }
}
