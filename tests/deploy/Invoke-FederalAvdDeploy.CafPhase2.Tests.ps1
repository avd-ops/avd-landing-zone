# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:ValidConfigFixture = Join-Path $PSScriptRoot 'fixtures/deploy-config.valid.json'
    $script:ValidCheckpointFixture = Join-Path $PSScriptRoot 'fixtures/deploy-checkpoint.valid.json'

    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:SubWrite2 = '33333333-3333-3333-3333-333333333333'
    $script:SubRo = '44444444-4444-4444-4444-444444444444'
    $script:SubUnrelated = '55555555-5555-5555-5555-555555555555'

    function script:New-CafTempDir {
        param([string]$Prefix = 'avdops-caf2-')
        $name = $Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) $name
        [void][System.IO.Directory]::CreateDirectory($dir)
        return [System.IO.Path]::GetFullPath($dir)
    }

    $script:Phase2Temp = New-CafTempDir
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
        'New-AzSubscriptionDeployment'              = 'param($Name, $Location, $TemplateFile, $TemplateParameterFile, $TemplateParameterObject, [switch]$SkipTemplateParameterPrompt, [switch]$WhatIf, $DefaultProfile, $virtualMachineAdminUserName, $virtualMachineAdminPassword, $domainJoinUserPrincipalName, $domainJoinUserPassword)'
        'Get-AzSubscriptionDeployment'              = 'param($Name, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentOperation'     = 'param($DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroupDeploymentOperation'    = 'param($ResourceGroupName, $DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroup'                       = 'param($Name, $Tag, $DefaultProfile)'
        'Remove-AzResourceGroup'                    = 'param($Name, [switch]$Force, $DefaultProfile)'
        'Get-AzResource'                            = 'param($ResourceId, $ResourceGroupName, $ResourceType, $DefaultProfile)'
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
        'Remove-AzKeyVaultManagedHsm'               = 'param($Name, $ResourceGroupName, $Location, [switch]$InRemovedState, [switch]$Force, $DefaultProfile)'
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

    foreach ($kv in $azStubDefs.GetEnumerator()) {
        if (Test-Path -Path "Alias:\$($kv.Key)") {
            Remove-Item -Path "Alias:\$($kv.Key)" -Force -ErrorAction SilentlyContinue
        }
        if (-not (Test-Path -Path "Function:\global:$($kv.Key)")) {
            $script:CreatedGlobalStubs.Add($kv.Key)
        }
        $sb = [scriptblock]::Create("[CmdletBinding()]`n$($kv.Value)`nreturn `$null")
        Set-Item -Path "Function:\global:$($kv.Key)" -Value $sb
    }

    Import-Module -Name $script:ModulePath -Force

    function script:New-MockAzContext {
        param(
            [string]$SubId = $script:SubId,
            [string]$TenantId = $script:TenantId,
            [string]$EnvName = 'AzureCloud'
        )
        return [pscustomobject]@{
            Name         = "avdops-mock-$SubId"
            Subscription = [pscustomobject]@{ Id = $SubId; Name = 'mock-sub' }
            Tenant       = [pscustomobject]@{ Id = $TenantId }
            Environment  = [pscustomobject]@{ Name = $EnvName }
        }
    }

    function script:Register-HealthyPreflightMocks {
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription {
            param($SubscriptionId)
            [pscustomobject]@{ Id = $SubscriptionId; Tags = @{ 'avdops-lab-subscription' = 'true' } }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider {
            @(
                'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
                'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
                'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
                'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
            ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 100 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            param($ResourceId)
            [pscustomobject]@{ ResourceId = $ResourceId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage {
            @([pscustomobject]@{ Name = 'StorageAccounts'; CurrentValue = 0; Limit = 250 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'NatGateways' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'VirtualNetworks' }; CurrentValue = 0; Limit = 20 }
            )
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
    }
}

AfterAll {
    foreach ($fnName in @($script:CreatedGlobalStubs)) {
        Remove-Item -Path "Function:\global:$fnName" -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $script:Phase2Temp) {
        Remove-Item -LiteralPath $script:Phase2Temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'ADR 0067 Phase 2: Backward Compatibility (#66)' {
    It 'preserves #66 valid config & checkpoint schema validation, New-InertParametersFile, Test-DeployPreflight, and teardown dry-run' {
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot -ForceReload
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture

        (Test-DeployJsonSchema -Data $cfg -Schema $bundle.ConfigSchema).Valid | Should -BeTrue
        (Test-DeployJsonSchema -Data $cp -Schema $bundle.CheckpointSchema).Valid | Should -BeTrue

        $stageDir = Join-Path $script:Phase2Temp 'compat-params'
        [void](New-HardenedDirectory -Path $stageDir)
        $chained = @{ subnetResourceIds = @("/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp") }
        $pFile = New-InertParametersFile -Stage 'standard' -Config $cfg -StagingDirectory $stageDir -ChainedOutputs $chained -RepoRoot $script:RepoRoot
        $pDoc = Read-DeployJsonSafe -Path $pFile
        $pDoc['parameters']['tags']['value']['Microsoft.Resources/resourceGroups']['avdops-lab-run'] | Should -Be $cfg['labRunId']

        Register-HealthyPreflightMocks
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }
        $pf = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pf.Passed | Should -BeTrue

        $cpPath = Join-Path $script:Phase2Temp 'compat-cp.json'
        Copy-Item -LiteralPath $script:ValidCheckpointFixture -Destination $cpPath -Force
        $tdDry = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -RepoRoot $script:RepoRoot
        $tdDry.DryRun | Should -BeTrue
        $tdDry.ExitCode | Should -Be 0
    }
}

Describe 'ADR 0067 Phase 2: Write vs Read-Only Subscription Separation & WhatIf Gate' {
    It 'enforces Assert-WriteVsReadOnlyDisjoint and Assert-PinnedAzContext read-only rules' {
        { Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($script:SubId) -ReadOnlyPlatformSubscriptions @($script:SubId.ToUpperInvariant()) } | Should -Throw '*both approvedSubscriptions and readOnlyPlatformSubscriptions*'
        (Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($script:SubId) -ReadOnlyPlatformSubscriptions @($script:SubRo)) | Should -BeTrue

        $roCtx = New-MockAzContext -SubId $script:SubRo
        { Assert-PinnedAzContext -PinnedContext $roCtx -ExpectedSubscriptionId $script:SubRo -ExpectedTenantId $script:TenantId -ExpectedCloud 'commercial' -ApprovedSubscriptions @($script:SubId) } | Should -Throw '*not in approvedSubscriptions*'
        { Assert-PinnedAzContext -PinnedContext $roCtx -ExpectedSubscriptionId $script:SubRo -ExpectedTenantId $script:TenantId -ExpectedCloud 'commercial' -ReadOnlySubscriptions @($script:SubRo) } | Should -Not -Throw
        { Assert-PinnedAzContext -PinnedContext $roCtx -ExpectedSubscriptionId $script:SubRo -ExpectedTenantId $script:TenantId -ExpectedCloud 'commercial' -ApprovedSubscriptions @($script:SubId) -ReadOnlySubscriptions @($script:SubRo) } | Should -Not -Throw
    }

    It 'allows readOnlyPlatformSubscriptions for referenced lookups in Test-DeployPreflight and New-InertParametersFile while blocking write targets' {
        Register-HealthyPreflightMocks
        $script:LabMarkerCheckedSubs = [System.Collections.Generic.List[string]]::new()
        $script:RpCheckedSubs = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription {
            param($SubscriptionId)
            $script:LabMarkerCheckedSubs.Add($SubscriptionId)
            [pscustomobject]@{ Id = $SubscriptionId; Tags = @{ 'avdops-lab-subscription' = 'true' } }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider {
            param($DefaultProfile)
            $script:RpCheckedSubs.Add($DefaultProfile.Subscription.Id)
            @(
                'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
                'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
                'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
                'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
            ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
        }

        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['readOnlyPlatformSubscriptions'] = @($script:SubRo)
        $cfg['existingVnetResourceId'] = "/subscriptions/$($script:SubRo)/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub"
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubRo)/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub/subnets/snet-avd"
        $cfg['existingLogAnalyticsWorkspaceResourceId'] = "/subscriptions/$($script:SubRo)/resourceGroups/rg-mon/providers/Microsoft.OperationalInsights/workspaces/law-hub"

        $pinnedCtx = @{ $script:SubId = (New-MockAzContext -SubId $script:SubId) }
        $roCtxMap = @{ $script:SubRo.ToUpperInvariant() = (New-MockAzContext -SubId $script:SubRo) }

        $pf = Test-DeployPreflight -Config $cfg -PinnedContexts $pinnedCtx -ReadOnlyContexts $roCtxMap -Unattended -RepoRoot $script:RepoRoot
        $pf.Passed | Should -BeTrue -Because ($pf.Errors -join '; ')
        $script:LabMarkerCheckedSubs | Should -Contain $script:SubId
        $script:LabMarkerCheckedSubs | Should -Not -Contain $script:SubRo
        $script:RpCheckedSubs | Should -Contain $script:SubId
        $script:RpCheckedSubs | Should -Not -Contain $script:SubRo

        # New-InertParametersFile permits existingSubnetResourceId in readOnlyPlatformSubscriptions
        $stageDir = Join-Path $script:Phase2Temp 'ro-params'
        [void](New-HardenedDirectory -Path $stageDir)
        $pFile = New-InertParametersFile -Stage 'standard' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $pDoc = Read-DeployJsonSafe -Path $pFile
        $pDoc['parameters']['virtualMachineSubnetResourceId']['value'] | Should -Be $cfg['existingSubnetResourceId']

        # Rejects monitoringSubscriptionId in readOnlyPlatformSubscriptions when deploying new LA workspace
        $badMonCfg = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 10)
        $badMonCfg['enableMonitoring'] = $true
        $badMonCfg['reuseExistingLogAnalyticsWorkspace'] = $false
        $badMonCfg['monitoringSubscriptionId'] = $script:SubRo
        $pfBadMon = Test-DeployPreflight -Config $badMonCfg -PinnedContexts $pinnedCtx -ReadOnlyContexts $roCtxMap -Unattended -RepoRoot $script:RepoRoot
        $pfBadMon.Passed | Should -BeFalse
        ($pfBadMon.Errors -join "`n") | Should -Match 'monitoringSubscriptionId.*readOnlyPlatformSubscriptions'

        # Allows monitoringSubscriptionId in readOnlyPlatformSubscriptions when reusing existing LA workspace
        $okReusedMonCfg = Read-DeployJsonSafe -RawText ($badMonCfg | ConvertTo-Json -Depth 10)
        $okReusedMonCfg['reuseExistingLogAnalyticsWorkspace'] = $true
        $pfOkReusedMon = Test-DeployPreflight -Config $okReusedMonCfg -PinnedContexts $pinnedCtx -ReadOnlyContexts $roCtxMap -Unattended -RepoRoot $script:RepoRoot
        $pfOkReusedMon.Passed | Should -BeTrue -Because ($pfOkReusedMon.Errors -join '; ')

        # Allows privateDnsZonesSubscriptionId in readOnlyPlatformSubscriptions when deployNetworking is true (emits prominent diagnostic notice; New-InertParametersFile omits cross-sub DNS write params)
        $roDnsCfg = Read-DeployJsonSafe -RawText ($cfg | ConvertTo-Json -Depth 10)
        $roDnsCfg['deployNetworking'] = $true
        $roDnsCfg['privateDnsZonesSubscriptionId'] = $script:SubRo
        $pfRoDns = Test-DeployPreflight -Config $roDnsCfg -PinnedContexts $pinnedCtx -ReadOnlyContexts $roCtxMap -Unattended -RepoRoot $script:RepoRoot
        $pfRoDns.Passed | Should -BeTrue -Because ($pfRoDns.Errors -join '; ')
        ($pfRoDns.Warnings -join "`n") | Should -Match 'Hub DINE policy or platform DNS admin'
    }

    It 'fails closed unconditionally in Invoke-FederalAvdStage if WhatIf reports Create/Modify/Delete/Deploy on readOnlyPlatformSubscriptions' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['readOnlyPlatformSubscriptions'] = @($script:SubRo)
        $outDir = Join-Path $script:Phase2Temp 'ro-whatif-stage'
        [void](New-HardenedDirectory -Path $outDir)
        $cpPath = Join-Path $outDir 'deploy-checkpoint.json'
        $cpData = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cpData['stages'] = @()
        $ctx = New-MockAzContext -SubId $script:SubId
        $tplJson = @{
            parameters = @{
                defaultRouting = @{ type = 'string'; defaultValue = 'nat' }
                tags           = @{ type = 'object'; defaultValue = @{} }
            }
        }
        $checkoutInfo = [pscustomobject]@{
            VerifiedTemplates = @{
                networking = [pscustomobject]@{
                    FullPath     = (Join-Path $script:RepoRoot 'tests/fixtures/federalavd-snapshot/deployments/networking/networking.json')
                    TemplateJson = $tplJson
                }
            }
        }

        $roSubLocal = $script:SubRo
        foreach ($chgType in @('Create', 'Modify', 'Delete', 'Deploy')) {
            $ct = $chgType
            $roTargetId = "/subscriptions/$roSubLocal/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub"
            Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
                [pscustomobject]@{
                    Status  = 'Succeeded'
                    Changes = @([pscustomobject]@{
                        ChangeType               = $ct
                        FullyQualifiedResourceId = $roTargetId
                    })
                }
            }.GetNewClosure()

            {
                Invoke-FederalAvdStage -Stage 'networking' -Config $cfg -CheckoutInfo $checkoutInfo -PinnedContext $ctx `
                    -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpData -ReadOnlySubscriptions @($script:SubRo) -RepoRoot $script:RepoRoot
            } | Should -Throw "*targeting read-only platform subscription*$($script:SubRo)*"
        }
    }
}

Describe 'ADR 0067 Phase 2: Checkpoint-Scoped Step 7 Teardown & Residual Sweep' {
    It 'sweeps ONLY checkpoint write-target subscriptions and never touches unrelated approvedSubscriptions or readOnlyPlatformSubscriptions' {
        $tdDir = Join-Path $script:Phase2Temp 'scoped-teardown'
        [void](New-HardenedDirectory -Path $tdDir)
        $cpPath = Join-Path $tdDir 'deploy-checkpoint.json'

        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cp['approvedSubscriptions'] = @($script:SubId, $script:SubWrite2, $script:SubUnrelated)
        $cp['resolvedConfig']['approvedSubscriptions'] = @($script:SubId, $script:SubWrite2, $script:SubUnrelated)
        $cp['resolvedConfig']['targetSubscriptionId'] = $script:SubId
        $cp['resolvedConfig']['monitoringSubscriptionId'] = $script:SubWrite2
        $cp['resolvedConfig']['readOnlyPlatformSubscriptions'] = @($script:SubRo)
        $cp['keyVaults'] = @()
        $cp['managedHsms'] = @()
        $cp['roleAssignmentIds'] = @()
        $cp['stages'] = @($cp['stages'][0])
        $cp['createdResourceGroups'] = @("/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net")
        $cp['taggedOwnedResources'] = @()
        $cp['outputs'] = @{}
        [System.IO.File]::WriteAllText($cpPath, ($cp | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))

        $script:TouchedSubs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $pinFn = {
            param($s, $t, $c)
            [void]$script:TouchedSubs.Add($s)
            return (New-MockAzContext -SubId $s -TenantId $t)
        }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription {
            param($SubscriptionId)
            [void]$script:TouchedSubs.Add($SubscriptionId)
            [pscustomobject]@{ Id = $SubscriptionId; Tags = @{ 'avdops-lab-subscription' = 'true' } }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            param($ResourceId, $ResourceGroupName, $ResourceType, $DefaultProfile)
            if ($null -ne $DefaultProfile -and $null -ne $DefaultProfile.Subscription) {
                [void]$script:TouchedSubs.Add($DefaultProfile.Subscription.Id)
            }
            @()
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup {
            param($Tag, $DefaultProfile)
            [void]$script:TouchedSubs.Add($DefaultProfile.Subscription.Id)
            @()
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            param([switch]$InRemovedState, $DefaultProfile)
            [void]$script:TouchedSubs.Add($DefaultProfile.Subscription.Id)
            @()
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm {
            param([switch]$InRemovedState, $DefaultProfile)
            [void]$script:TouchedSubs.Add($DefaultProfile.Subscription.Id)
            @()
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }

        $res = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId `
            -ApprovedSubscriptions @($script:SubId, $script:SubWrite2, $script:SubUnrelated) `
            -Execute -DiscardLastCopy -Unattended -PinContextFn $pinFn -RepoRoot $script:RepoRoot

        $res.ExitCode | Should -Be 0
        $script:TouchedSubs.Contains($script:SubId) | Should -BeTrue
        $script:TouchedSubs.Contains($script:SubWrite2) | Should -BeTrue
        $script:TouchedSubs.Contains($script:SubUnrelated) | Should -BeFalse
        $script:TouchedSubs.Contains($script:SubRo) | Should -BeFalse
    }
}

Describe 'ADR 0067 Phase 2: Pre-Created RG Safety & Reserved Lab Tags / 50-Tag Headroom' {
    It 'blocks pre-created RGs on isLab=true in Test-DeployPreflight and suppresses lab tags on pre-existing RGs for isLab=false' {
        Register-HealthyPreflightMocks
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['isLab'] = $true
        $cfg['resourceGroupOverrides'] = @{ vnetResourceGroupName = 'rg-existing-net' }
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }

        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup {
            param($Name)
            if ($Name -eq 'rg-existing-net') {
                return [pscustomobject]@{ ResourceGroupName = 'rg-existing-net' }
            }
            return $null
        }
        $pfLab = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfLab.Passed | Should -BeFalse
        ($pfLab.Errors -join "`n") | Should -Match 'caf-precreated-rg-lab-ban'

        # resourceGroupStrategy = existing-precreated also fails on isLab=true
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { $null }
        $cfgStrat = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfgStrat['resourceGroupStrategy'] = 'existing-precreated'
        $pfStrat = Test-DeployPreflight -Config $cfgStrat -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfStrat.Passed | Should -BeFalse
        ($pfStrat.Errors -join "`n") | Should -Match 'caf-precreated-rg-lab-ban'

        # Merge-CapturedResourcesIntoCheckpoint on isLab=$false never stamps lab tags and does not enforce 500-item cap
        $script:MergeTagCalls = 0
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $script:MergeTagCalls++ }
        $cpProd = [ordered]@{
            isLab                 = $false
            createdResourceGroups = @()
            taggedOwnedResources  = @()
            roleAssignmentIds     = @()
            roleDefinitionIds     = @()
            policyAssignmentIds   = @()
            policyDefinitionIds   = @()
            locksCreated          = @()
            keyVaults             = @()
            managedHsms           = @()
        }
        $manyRes = @(1..505 | ForEach-Object { "/subscriptions/$($script:SubId)/resourceGroups/rg-preexisting/providers/Microsoft.Compute/virtualMachines/vm-$_" })
        $capturedProd = [pscustomobject]@{
            CreatedResourceGroups = @()
            TaggedOwnedResources  = $manyRes
            RoleAssignmentIds     = @()
            RoleDefinitionIds     = @()
            PolicyAssignmentIds   = @()
            PolicyDefinitionIds   = @()
            LocksCreated          = @()
            KeyVaults             = @()
            ManagedHsms           = @()
        }
        {
            Merge-CapturedResourcesIntoCheckpoint -CheckpointData $cpProd -Captured $capturedProd `
                -TagPayload @{ 'avdops-lab-run' = 'lab-1'; teardownDeadlineUtc = '2027-01-15T00:00:00Z' } `
                -PinnedContext (New-MockAzContext) -DefaultLocation 'eastus2' -IsLab:$false -TagResources
        } | Should -Not -Throw
        $script:MergeTagCalls | Should -Be 0
        $cpProd['taggedOwnedResources'].Count | Should -Be 505

        # isLab=$true enforces 500-item cap
        $cpLab = [ordered]@{
            isLab                 = $true
            createdResourceGroups = @()
            taggedOwnedResources  = @()
            roleAssignmentIds     = @()
            roleDefinitionIds     = @()
            policyAssignmentIds   = @()
            policyDefinitionIds   = @()
            locksCreated          = @()
            keyVaults             = @()
            managedHsms           = @()
        }
        {
            Merge-CapturedResourcesIntoCheckpoint -CheckpointData $cpLab -Captured $capturedProd `
                -TagPayload @{ 'avdops-lab-run' = 'lab-1' } -PinnedContext (New-MockAzContext) -DefaultLocation 'eastus2' -IsLab:$true
        } | Should -Throw '*500*'
    }

    It 'rejects reserved lab tags on both isLab=true and isLab=false, enforces 45/50 caps, and checks 50-tag headroom via Get-AzResourceGroup/Get-AzResource' {
        Register-HealthyPreflightMocks
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }
        $stageDir = Join-Path $script:Phase2Temp 'tag-guards'
        [void](New-HardenedDirectory -Path $stageDir)

        foreach ($isLabFlag in @($true, $false)) {
            foreach ($resTag in @('avdops-lab-run', 'TeardownDeadlineUtc', 'AVDOPS-LAB-SUBSCRIPTION')) {
                $badTagCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
                $badTagCfg['isLab'] = $isLabFlag
                $badTagCfg['keyVaultEnablePurgeProtection'] = $true
                $badTagCfg['externalAttachEligible'] = $false
                $badTagCfg['tags'] = @{ $resTag = 'user-override' }

                $pfTag = Test-DeployPreflight -Config $badTagCfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
                $pfTag.Passed | Should -BeFalse
                ($pfTag.Errors -join "`n") | Should -Match 'Reserved lab tag'
                { New-InertParametersFile -Stage 'networking' -Config $badTagCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*Reserved lab tag*'

                $badReqCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
                $badReqCfg['isLab'] = $isLabFlag
                $badReqCfg['keyVaultEnablePurgeProtection'] = $true
                $badReqCfg['externalAttachEligible'] = $false
                $badReqCfg['requiredTagKeys'] = @($resTag)
                $pfReq = Test-DeployPreflight -Config $badReqCfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
                $pfReq.Passed | Should -BeFalse
                { New-InertParametersFile -Stage 'networking' -Config $badReqCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*Reserved lab tag*'
            }
        }

        # 46 user tags rejected on isLab=true, allowed on isLab=false
        $tags46 = [ordered]@{}
        for ($i = 1; $i -le 46; $i++) { $tags46["tag_$i"] = "val_$i" }
        $lab46Cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $lab46Cfg['isLab'] = $true
        $lab46Cfg['tags'] = $tags46
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot
        (Test-DeployJsonSchema -Data $lab46Cfg -Schema $bundle.ConfigSchema).Valid | Should -BeFalse
        (Test-DeployPreflight -Config $lab46Cfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot).Passed | Should -BeFalse
        { New-InertParametersFile -Stage 'networking' -Config $lab46Cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*exceeds maximum 45*'

        $prod46Cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $prod46Cfg['isLab'] = $false
        $prod46Cfg['keyVaultEnablePurgeProtection'] = $true
        $prod46Cfg['externalAttachEligible'] = $false
        $prod46Cfg['tags'] = $tags46
        (Test-DeployJsonSchema -Data $prod46Cfg -Schema $bundle.ConfigSchema).Valid | Should -BeTrue
        $prodParamPath = New-InertParametersFile -Stage 'networking' -Config $prod46Cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot
        $prodParamDoc = Read-DeployJsonSafe -Path $prodParamPath
        $prodParamDoc['parameters']['tags']['value'].Contains('avdops-lab-run') | Should -BeFalse
        $prodParamDoc['parameters']['tags']['value'].Contains('teardownDeadlineUtc') | Should -BeFalse

        # Exact 50 user tags on isLab=false emits exactly 50 tags (no lab tag overflow); 51 user tags fails
        $tags50 = [ordered]@{}
        for ($i = 1; $i -le 50; $i++) { $tags50["k_$i"] = "v_$i" }
        $prod50Cfg = Read-DeployJsonSafe -RawText ($prod46Cfg | ConvertTo-Json -Depth 10)
        $prod50Cfg['tags'] = $tags50
        (Test-DeployJsonSchema -Data $prod50Cfg -Schema $bundle.ConfigSchema).Valid | Should -BeTrue
        $prod50Doc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'networking' -Config $prod50Cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot)
        $prod50Doc['parameters']['tags']['value'].Count | Should -Be 50
        $prod50Doc['parameters']['tags']['value'].Contains('avdops-lab-run') | Should -BeFalse

        $tags51 = [ordered]@{}
        for ($i = 1; $i -le 51; $i++) { $tags51["k_$i"] = "v_$i" }
        $prod51Cfg = Read-DeployJsonSafe -RawText ($prod46Cfg | ConvertTo-Json -Depth 10)
        $prod51Cfg['tags'] = $tags51
        (Test-DeployJsonSchema -Data $prod51Cfg -Schema $bundle.ConfigSchema).Valid | Should -BeFalse
        { New-InertParametersFile -Stage 'networking' -Config $prod51Cfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot } | Should -Throw '*exceeds maximum 50*'

        # 50-tag headroom check in Merge-CapturedResourcesIntoCheckpoint via Get-AzResourceGroup / Get-AzResource
        $existing49 = @{}
        for ($i = 1; $i -le 49; $i++) { $existing49["pre_$i"] = "v$i" }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup {
            [pscustomobject]@{ ResourceGroupName = 'rg-full'; Tags = $existing49 }
        }
        $script:CapturedTagPayload = $null
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $script:CapturedTagPayload = $Tag }

        $cpHeadroom = [ordered]@{
            isLab                 = $true
            createdResourceGroups = @()
            taggedOwnedResources  = @()
            roleAssignmentIds     = @()
            roleDefinitionIds     = @()
            policyAssignmentIds   = @()
            policyDefinitionIds   = @()
            locksCreated          = @()
            keyVaults             = @()
            managedHsms           = @()
        }
        $capRg = [pscustomobject]@{
            CreatedResourceGroups = @("/subscriptions/$($script:SubId)/resourceGroups/rg-full")
            TaggedOwnedResources  = @()
            RoleAssignmentIds     = @()
            RoleDefinitionIds     = @()
            PolicyAssignmentIds   = @()
            PolicyDefinitionIds   = @()
            LocksCreated          = @()
            KeyVaults             = @()
            ManagedHsms           = @()
        }
        {
            Merge-CapturedResourcesIntoCheckpoint -CheckpointData $cpHeadroom -Captured $capRg `
                -TagPayload @{ 'avdops-lab-run' = 'lab-1'; teardownDeadlineUtc = '2027-01-15T00:00:00Z' } `
                -PinnedContext (New-MockAzContext) -DefaultLocation 'eastus2' -IsLab:$true -TagResources
        } | Should -Throw '*50-tag limit*'

        # 47 existing + 3 new = 50 succeeds and stamps lab tags LAST
        $existing47 = @{}
        for ($i = 1; $i -le 47; $i++) { $existing47["pre_$i"] = "v$i" }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup {
            [pscustomobject]@{ ResourceGroupName = 'rg-ok50'; Tags = $existing47 }
        }
        $cpOk50 = [ordered]@{
            isLab                 = $true
            createdResourceGroups = @()
            taggedOwnedResources  = @()
            roleAssignmentIds     = @()
            roleDefinitionIds     = @()
            policyAssignmentIds   = @()
            policyDefinitionIds   = @()
            locksCreated          = @()
            keyVaults             = @()
            managedHsms           = @()
        }
        $capOk50 = [pscustomobject]@{
            CreatedResourceGroups = @("/subscriptions/$($script:SubId)/resourceGroups/rg-ok50")
            TaggedOwnedResources  = @()
            RoleAssignmentIds     = @()
            RoleDefinitionIds     = @()
            PolicyAssignmentIds   = @()
            PolicyDefinitionIds   = @()
            LocksCreated          = @()
            KeyVaults             = @()
            ManagedHsms           = @()
        }
        Merge-CapturedResourcesIntoCheckpoint -CheckpointData $cpOk50 -Captured $capOk50 `
            -TagPayload ([ordered]@{ owner = 'team'; 'avdops-lab-run' = 'lab-1'; teardownDeadlineUtc = '2027-01-15T00:00:00Z' }) `
            -PinnedContext (New-MockAzContext) -DefaultLocation 'eastus2' -IsLab:$true -TagResources
        $tagKeysOrder = @($script:CapturedTagPayload.Keys)
        $tagKeysOrder[-1] | Should -Be 'teardownDeadlineUtc'
        $tagKeysOrder[-2] | Should -Be 'avdops-lab-run'
    }
}

Describe 'ADR 0067 Phase 2: isLab-Gated Set-DeployLogAnalyticsWorkspaceCap' {
    It 'enforces 0.05/30 on isLab=true and omits workspaceCapping while clamping/warning on isLab=false' {
        $laId = "/subscriptions/$($script:SubId)/resourceGroups/rg-mon/providers/Microsoft.OperationalInsights/workspaces/law-01"
        $ctx = New-MockAzContext

        $script:CapturedLaPatch = $null
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            $script:CapturedLaPatch = $Payload
            [pscustomobject]@{ StatusCode = 200; Content = '{}' }
        }

        # Non-lab with $null DailyQuotaGb and RetentionInDays=180 omits workspaceCapping and warns on existing retention mismatch (60 -> 180)
        $warnsDiff = $null
        $script:ReadCount = 0
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            $script:ReadCount++
            if ($script:ReadCount -eq 1) {
                return [pscustomobject]@{ WorkspaceCapping = $null; RetentionInDays = 60 }
            }
            return [pscustomobject]@{ WorkspaceCapping = $null; RetentionInDays = 180 }
        }
        [void](Set-DeployLogAnalyticsWorkspaceCap -WorkspaceResourceId $laId -ApprovedSubscriptions @($script:SubId) `
            -PinnedContext $ctx -RepoRoot $script:RepoRoot -DailyQuotaGb $null -RetentionInDays 180 `
            -WarningVariable warnsDiff -WarningAction SilentlyContinue)
        $script:CapturedLaPatch | Should -Not -Match 'workspaceCapping'
        $script:CapturedLaPatch | Should -Match '"retentionInDays":180'
        ($warnsDiff -join "`n") | Should -Match 'retentionInDays from 60 to 180'

        # Clamping < 30 -> 30 and > 730 -> 730 with Write-Warning
        $warnsLow = $null
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = $null; RetentionInDays = 30 }
        }
        [void](Set-DeployLogAnalyticsWorkspaceCap -WorkspaceResourceId $laId -ApprovedSubscriptions @($script:SubId) `
            -PinnedContext $ctx -RepoRoot $script:RepoRoot -DailyQuotaGb $null -RetentionInDays 14 `
            -WarningVariable warnsLow -WarningAction SilentlyContinue)
        $script:CapturedLaPatch | Should -Match '"retentionInDays":30'
        ($warnsLow -join "`n") | Should -Match 'clamping to 30 days'

        $warnsHigh = $null
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = $null; RetentionInDays = 730 }
        }
        [void](Set-DeployLogAnalyticsWorkspaceCap -WorkspaceResourceId $laId -ApprovedSubscriptions @($script:SubId) `
            -PinnedContext $ctx -RepoRoot $script:RepoRoot -DailyQuotaGb $null -RetentionInDays 1095 `
            -WarningVariable warnsHigh -WarningAction SilentlyContinue)
        $script:CapturedLaPatch | Should -Match '"retentionInDays":730'
        ($warnsHigh -join "`n") | Should -Match 'clamping workspace retentionInDays to 730 days'

        # End-to-end Invoke-FederalAvdStage: isLab=$false with auditRetentionDays=180 omits dailyQuotaGb cap
        $stageDir = Join-Path $script:Phase2Temp 'la-nonlab-stage'
        [void](New-HardenedDirectory -Path $stageDir)
        $cpPath = Join-Path $stageDir 'deploy-checkpoint.json'
        $cfgProd = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfgProd['isLab'] = $false
        $cfgProd['keyVaultEnablePurgeProtection'] = $true
        $cfgProd['externalAttachEligible'] = $false
        $cfgProd['enableMonitoring'] = $true
        $cfgProd['auditRetentionDays'] = 180
        $cpProd = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cpProd['isLab'] = $false
        $cpProd['stages'] = @()
        $checkoutInfo = [pscustomobject]@{
            VerifiedTemplates = @{
                sharedServices = [pscustomobject]@{
                    FullPath     = (Join-Path $script:RepoRoot 'tests/fixtures/federalavd-snapshot/deployments/sharedServices/sharedServices.json')
                    TemplateJson = @{ parameters = @{ keyVaultEnablePurgeProtection = @{ type = 'bool'; defaultValue = $true }; tags = @{ type = 'object'; defaultValue = @{} } } }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{ logAnalyticsWorkspaceResourceId = @{ Value = $laId } }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { [pscustomobject]@{ WorkspaceCapping = $null; RetentionInDays = 180 } }

        $stProd = Invoke-FederalAvdStage -Stage 'sharedServices' -Config $cfgProd -CheckoutInfo $checkoutInfo -PinnedContext $ctx `
            -OutputPath $stageDir -CheckpointPath $cpPath -CheckpointData $cpProd -RepoRoot $script:RepoRoot
        $stProd['status'] | Should -Be 'succeeded'
        $script:CapturedLaPatch | Should -Not -Match 'workspaceCapping'
        $script:CapturedLaPatch | Should -Match '"retentionInDays":180'

        # isLab=$true with auditRetentionDays > 31 fails closed
        $cfgBadLab = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfgBadLab['isLab'] = $true
        $cfgBadLab['auditRetentionDays'] = 90
        $cpLab = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cpLab['stages'] = @()
        {
            Invoke-FederalAvdStage -Stage 'sharedServices' -Config $cfgBadLab -CheckoutInfo $checkoutInfo -PinnedContext $ctx `
                -OutputPath $stageDir -CheckpointPath $cpPath -CheckpointData $cpLab -RepoRoot $script:RepoRoot
        } | Should -Throw '*auditRetentionDays*cannot exceed 31*'
    }

    It 'pins multi-subscription contexts in Resume-FederalAvdDeploy for monitoringSubscriptionId and remaining stages' {
        $resDir = Join-Path $script:Phase2Temp 'resume-multisub'
        [void](New-HardenedDirectory -Path $resDir)
        $cpPath = Join-Path $resDir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $resDir 'hmac'
        [void](New-HardenedDirectory -Path $hmacDir)
        $monLaId = "/subscriptions/$($script:SubWrite2)/resourceGroups/rg-mon/providers/Microsoft.OperationalInsights/workspaces/law-mon-02"

        $fakeFedDir = Join-Path $resDir 'fed-repo'
        [void](New-HardenedDirectory -Path $fakeFedDir)
        $snapFixtures = Join-Path $script:RepoRoot 'tests/fixtures/federalavd-snapshot'
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot

        $cfgMon = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfgMon['federalAvdRef'] = [string]$bundle.Contract['pinnedSha40']
        $cfgMon['isLab'] = $false
        $cfgMon['keyVaultEnablePurgeProtection'] = $true
        $cfgMon['externalAttachEligible'] = $false
        $cfgMon['deployNetworking'] = $false
        $cfgMon['deploySharedServices'] = $true
        $cfgMon['enableMonitoring'] = $true
        $cfgMon['reuseExistingLogAnalyticsWorkspace'] = $false
        $cfgMon['auditRetentionDays'] = 180
        $cfgMon['approvedSubscriptions'] = @($script:SubId, $script:SubWrite2)
        $cfgMon['monitoringSubscriptionId'] = $script:SubWrite2
        $cfgMon['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $cfgMon['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(5).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cfgMon['usageAssumptions'] = [ordered]@{
            privateEndpointDataProcessedGb = 0
            privateDnsZoneCount            = 0
            privateDnsQueryCount           = 0
            natGatewayDataProcessedGb      = 0
            networkInterAzEgressGb         = 0
        }
        $cfgMon['unknownCeilings'] = [ordered]@{
            'logAnalytics:PerGB2018'      = 50.0
            'dcr:DropProcessing'          = 10.0
            'privateEndpoint:DataProcessed' = 10.0
            'recoveryServicesVault:Base'  = 10.0
            'backupVault:Base'            = 10.0
            'network:InterAzEgress'       = 10.0
        }
        $cfgMon['keyVaultSecretRefs'] = [ordered]@{
            virtualMachineAdminUserName = [ordered]@{ vaultName = 'kv-lab-01'; secretName = 'vm-user' }
            virtualMachineAdminPassword = [ordered]@{ vaultName = 'kv-lab-01'; secretName = 'vm-pass' }
        }

        $prices = Get-DeployPrices -Config $cfgMon -RepoRoot $script:RepoRoot
        $est = Get-DeployCostEstimate -Config $cfgMon -PriceData $prices -GoBatchRef 'go batch resume-mon $50000.00' -RepoRoot $script:RepoRoot
        $canonCfg = InModuleScope FederalAvdDeploy -Parameters @{ C = $cfgMon } { param($C) ConvertTo-CanonicalJson -InputObject $C }
        $cfgDigest = InModuleScope FederalAvdDeploy -Parameters @{ T = $canonCfg } { param($T) Get-Sha256Hex -Text $T }

        $cpMon = [ordered]@{
            schema                  = 'deploy-checkpoint/v1'
            labRunId                = [string]$cfgMon['labRunId']
            federalAvdRef           = [string]$cfgMon['federalAvdRef']
            path                    = 'standard'
            cloud                   = 'commercial'
            tenantId                = $script:TenantId
            approvedSubscriptions   = @($script:SubId, $script:SubWrite2)
            isLab                   = $false
            teardownDeadlineUtc     = [string]$cfgMon['teardownDeadlineUtc']
            resolvedConfig          = $cfgMon
            resolvedConfigDigest    = $cfgDigest
            estimateDigest          = $est.EstimateDigest
            startedAtUtc            = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
            stages                  = @(
                [ordered]@{
                    stage          = 'sharedServices'
                    deploymentName = 'dep-ss-resume'
                    subscriptionId = $script:SubId
                    location       = 'eastus2'
                    status         = 'started'
                    startedAtUtc   = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
                }
            )
            createdResourceGroups   = @()
            taggedOwnedResources    = @()
            roleAssignmentIds       = @()
            roleDefinitionIds       = @()
            policyAssignmentIds     = @()
            policyDefinitionIds     = @()
            locksCreated            = @()
            keyVaults               = @()
            managedHsms             = @()
            blockedResources        = @()
            blockedResourceGroups   = @()
            completedTeardownSteps  = @()
            writtenCostEstimate     = $est.WrittenCostEstimate
        }
        InModuleScope FederalAvdDeploy -Parameters @{ P = $cpPath; D = $cpMon; O = $resDir; H = $hmacDir } {
            param($P, $D, $O, $H)
            Save-DeployCheckpoint -CheckpointPath $P -CheckpointData $D -OutputPath $O -HmacKeyDirectory $H
        }

        $script:LaLookupSubIds = [System.Collections.Generic.List[string]]::new()
        $script:LaPatchSubIds = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Test-FederalAvdCheckout {
            [pscustomobject]@{
                VerifiedTemplates = @{
                    standard = [pscustomobject]@{
                        FullPath     = (Join-Path $snapFixtures 'deployments/hostpool/hostpool.json')
                        TemplateJson = @{
                            parameters = @{
                                keyVaultEnablePurgeProtection = @{ type = 'bool'; defaultValue = $true }
                                virtualMachineAdminUserName   = @{ type = 'securestring' }
                                virtualMachineAdminPassword   = @{ type = 'securestring' }
                                tags                          = @{ type = 'object'; defaultValue = @{} }
                            }
                        }
                    }
                }
            }
        }.GetNewClosure()
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment {
            [pscustomobject]@{
                Id                = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/dep-ss-resume"
                ProvisioningState = 'Succeeded'
                Outputs           = @{ logAnalyticsWorkspaceResourceId = @{ Value = $monLaId } }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            param($DefaultProfile)
            if ($null -ne $DefaultProfile -and $null -ne $DefaultProfile.Subscription) {
                $script:LaLookupSubIds.Add([string]$DefaultProfile.Subscription.Id)
            }
            [pscustomobject]@{ WorkspaceCapping = $null; RetentionInDays = 180 }
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            param($DefaultProfile)
            if ($null -ne $DefaultProfile -and $null -ne $DefaultProfile.Subscription) {
                $script:LaPatchSubIds.Add([string]$DefaultProfile.Subscription.Id)
            }
            [pscustomobject]@{ StatusCode = 200; Content = '{}' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId              = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1" }
                    workspaceResourceId             = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/workspaces/ws-1" }
                    hostResourceGroupId             = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp" }
                    logAnalyticsWorkspaceResourceId = @{ Value = $monLaId }
                }
            }
        }
        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            [pscustomobject]@{
                VaultName  = 'kv-lab-01'
                ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"
                TenantId   = $script:TenantId
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{
                SecretValue = $secVal
                Version     = 'v1'
                Attributes  = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { $null }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        $pinFn = { param($s, $t, $c) New-MockAzContext -SubId $s -TenantId $t }

        $res = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $fakeFedDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId, $script:SubWrite2) `
            -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -ApproveEstimate 50000 -ApproveEstimateDigest $est.EstimateDigest `
            -GoBatchRef 'go batch resume-mon $50000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:RepoRoot

        $res.ExitCode | Should -Be 0
        $script:LaLookupSubIds.Count | Should -BeGreaterOrEqual 2
        $script:LaPatchSubIds.Count | Should -BeGreaterOrEqual 2
        $script:LaLookupSubIds | Should -Contain $script:SubWrite2
        $script:LaPatchSubIds | Should -Contain $script:SubWrite2
        $script:LaPatchSubIds | Should -Not -Contain $script:SubId
    }
}

Describe 'ADR 0067 Phase 2: Per-Template New-InertParametersFile Projection & -StrictNaming' {
    It 'projects exact per-template parameters, strips unsupported naming fields, omits empty namingConvention, and enforces -StrictNaming' {
        $stageDir = Join-Path $script:Phase2Temp 'projection'
        [void](New-HardenedDirectory -Path $stageDir)
        $chained = @{ subnetResourceIds = @("/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp") }

        $fullCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $fullCfg['isLab'] = $false
        $fullCfg['keyVaultEnablePurgeProtection'] = $true
        $fullCfg['externalAttachEligible'] = $false
        $fullCfg['monitoringSubscriptionId'] = $script:SubWrite2
        $fullCfg['privateDnsZonesSubscriptionId'] = $script:SubWrite2
        $fullCfg['approvedSubscriptions'] = @($script:SubId, $script:SubWrite2)
        $fullCfg['tags'] = [ordered]@{ owner = 'avd-platform'; costCenter = 'cc-100' }
        $fullCfg['namingConvention'] = [ordered]@{
            components                   = @('resourceType', 'workload', 'purpose', 'location')
            delimiter                    = '-'
            workload                     = 'avd'
            resourceTypeCodes            = @{ hostPools = 'hp' }
            keyVaultNameOverride         = 'kv-avd-custom01'
            fslogixProfileStoragePrefix  = 'stprof01'
            fslogixOfficeStoragePrefix   = 'stofc01'
            imageManagementStoragePrefix = 'img01'
        }
        $fullCfg['resourceGroupOverrides'] = [ordered]@{
            consolidatedResourceGroupName          = 'rg-avd-cons'
            avdControlPlaneResourceGroupNameOverride = 'rg-avd-cp'
            globalFeedResourceGroupNameOverride    = 'rg-avd-gf'
            vnetResourceGroupName                  = 'rg-avd-net'
            privateDNSZonesResourceGroupName       = 'rg-avd-dns'
        }

        # 1. networking
        $netDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'networking' -Config $fullCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot -WarningAction SilentlyContinue)
        $netP = $netDoc['parameters']
        $netP['namingConvention']['value'].Contains('resourceTypeCodes') | Should -BeFalse
        $netP['namingConvention']['value'].Contains('keyVaultNameOverride') | Should -BeFalse
        $netP['namingConvention']['value'].Contains('fslogixProfileStoragePrefix') | Should -BeFalse
        $netP['namingConvention']['value'].Contains('fslogixOfficeStoragePrefix') | Should -BeFalse
        $netP['namingConvention']['value'].Contains('imageManagementStoragePrefix') | Should -BeFalse
        $netP['vnetResourceGroupName']['value'] | Should -Be 'rg-avd-net'
        $netP['privateDNSZonesResourceGroupName']['value'] | Should -Be 'rg-avd-dns'
        $netP['privateDNSZonesSubscriptionId']['value'] | Should -Be $script:SubWrite2
        $netP['tags']['value']['owner'] | Should -Be 'avd-platform'
        $netP['tags']['value'].Contains('avdops-lab-run') | Should -BeFalse
        $netP['tags']['value'].Contains('teardownDeadlineUtc') | Should -BeFalse
        { New-InertParametersFile -Stage 'networking' -Config $fullCfg -StagingDirectory $stageDir -StrictNaming -RepoRoot $script:RepoRoot } | Should -Throw '*StrictNaming*'

        # Lab run stamps avdops-lab-run & teardownDeadlineUtc LAST on top of user tags
        $labProjCfg = Read-DeployJsonSafe -RawText ($fullCfg | ConvertTo-Json -Depth 10)
        $labProjCfg['isLab'] = $true
        $labProjCfg['keyVaultEnablePurgeProtection'] = $false
        $labProjDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'networking' -Config $labProjCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot -WarningAction SilentlyContinue)
        $labTagKeys = @($labProjDoc['parameters']['tags']['value'].Keys)
        $labTagKeys[-1] | Should -Be 'teardownDeadlineUtc'
        $labTagKeys[-2] | Should -Be 'avdops-lab-run'

        # 2. sharedServices
        $ssDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'sharedServices' -Config $fullCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot -WarningAction SilentlyContinue)
        $ssP = $ssDoc['parameters']
        $ssP['keyVaultNameOverride']['value'] | Should -Be 'kv-avd-custom01'
        $ssP['consolidatedResourceGroupName']['value'] | Should -Be 'rg-avd-cons'
        $ssP['avdControlPlaneResourceGroupNameOverride']['value'] | Should -Be 'rg-avd-cp'
        $ssP['globalFeedResourceGroupNameOverride']['value'] | Should -Be 'rg-avd-gf'
        $ssP['logAnalyticsWorkspaceSubscriptionId']['value'] | Should -Be $script:SubWrite2
        $ssP['tags']['value']['Microsoft.Resources/resourceGroups']['owner'] | Should -Be 'avd-platform'
        { New-InertParametersFile -Stage 'sharedServices' -Config $fullCfg -StagingDirectory $stageDir -StrictNaming -RepoRoot $script:RepoRoot } | Should -Throw '*StrictNaming*'

        # 3. standard
        $stdDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'standard' -Config $fullCfg -StagingDirectory $stageDir -ChainedOutputs $chained -RepoRoot $script:RepoRoot -WarningAction SilentlyContinue)
        $stdP = $stdDoc['parameters']
        $stdP['namingResourceTypeCodes']['value']['hostPools'] | Should -Be 'hp'
        $stdP['keyVaultNameOverride']['value'] | Should -Be 'kv-avd-custom01'
        $stdP['monitoringSubscriptionId']['value'] | Should -Be $script:SubWrite2
        $stdP['fslogixProfileStorageAccountNamePrefix']['value'] | Should -Be 'stprof01'
        $stdP['fslogixOfficeStorageAccountNamePrefix']['value'] | Should -Be 'stofc01'
        $stdP['namingConvention']['value'].Contains('resourceTypeCodes') | Should -BeFalse
        { New-InertParametersFile -Stage 'standard' -Config $fullCfg -StagingDirectory $stageDir -ChainedOutputs $chained -StrictNaming -RepoRoot $script:RepoRoot } | Should -Throw '*StrictNaming*'

        # 4. automated
        $autoCfg = Read-DeployJsonSafe -RawText ($fullCfg | ConvertTo-Json -Depth 10)
        $autoCfg['path'] = 'automated'
        $autoCfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $autoDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'automated' -Config $autoCfg -StagingDirectory $stageDir -ChainedOutputs $chained -RepoRoot $script:RepoRoot -WarningAction SilentlyContinue)
        $autoP = $autoDoc['parameters']
        $autoP['keyVaultNameOverride']['value'] | Should -Be 'kv-avd-custom01'
        $autoP['fslogixProfileStorageAccountNamePrefix']['value'] | Should -Be 'stprof01'
        $autoP['fslogixOfficeStorageAccountNamePrefix']['value'] | Should -Be 'stofc01'
        $autoP.Contains('namingResourceTypeCodes') | Should -BeFalse
        { New-InertParametersFile -Stage 'automated' -Config $autoCfg -StagingDirectory $stageDir -ChainedOutputs $chained -StrictNaming -RepoRoot $script:RepoRoot } | Should -Throw '*StrictNaming*'

        # 5. poc
        $pocDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'poc' -Config $fullCfg -StagingDirectory $stageDir -RepoRoot $script:RepoRoot -WarningAction SilentlyContinue)
        $pocDoc['parameters'].Contains('namingConvention') | Should -BeFalse
        { New-InertParametersFile -Stage 'poc' -Config $fullCfg -StagingDirectory $stageDir -StrictNaming -RepoRoot $script:RepoRoot } | Should -Throw '*StrictNaming*'

        # Stripped-empty namingConvention is omitted completely
        $stripEmptyCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $stripEmptyCfg['namingConvention'] = @{ keyVaultNameOverride = 'kv-only-override' }
        $stripDoc = Read-DeployJsonSafe -Path (New-InertParametersFile -Stage 'sharedServices' -Config $stripEmptyCfg -StagingDirectory $stageDir -StrictNaming -RepoRoot $script:RepoRoot)
        $stripDoc['parameters'].Contains('namingConvention') | Should -BeFalse
        $stripDoc['parameters']['keyVaultNameOverride']['value'] | Should -Be 'kv-only-override'
    }
}

Describe 'ADR 0067 Phase 2: Soft-Deleted KV/HSM Override Collision & Scaled Quotas in Test-DeployPreflight' {
    It 'fails closed on soft-deleted KV/HSM colliding with keyVaultNameOverride and scales storage/network quotas' {
        Register-HealthyPreflightMocks
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }

        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['namingConvention'] = @{
            keyVaultNameOverride         = 'kv-override-01'
            fslogixProfileStoragePrefix  = 'stprof01'
            fslogixOfficeStoragePrefix   = 'stofc01'
            imageManagementStoragePrefix = 'img01'
        }
        $cfg['usageAssumptions'] = @{
            natGatewayCount = 2
            publicIpCount   = 3
        }

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            param([switch]$InRemovedState)
            if ($InRemovedState) { return @([pscustomobject]@{ VaultName = 'kv-override-01' }) }
            @()
        }
        $pfKv = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfKv.Passed | Should -BeFalse
        ($pfKv.Errors -join "`n") | Should -Match 'kv-override-01'

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm {
            param([switch]$InRemovedState)
            if ($InRemovedState) { return @([pscustomobject]@{ Name = 'kv-override-01' }) }
            @()
        }
        $pfHsm = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfHsm.Passed | Should -BeFalse
        ($pfHsm.Errors -join "`n") | Should -Match 'Managed HSM.*kv-override-01'

        # Scaled storage (needs 3: profile + office + image) and network (needs 3 PIPs, 2 NAT GWs) quotas
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage {
            @([pscustomobject]@{ Name = 'StorageAccounts'; CurrentValue = 248; Limit = 250 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; CurrentValue = 8; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'NatGateways' }; CurrentValue = 9; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'VirtualNetworks' }; CurrentValue = 19; Limit = 20 }
            )
        }
        $pfScaled = Test-DeployPreflight -Config $cfg -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfScaled.Passed | Should -BeFalse
        $errText = $pfScaled.Errors -join "`n"
        $errText | Should -Match 'Storage Account quota.*needed=3'
        $errText | Should -Match 'PublicIPAddresses.*needed=3'
        $errText | Should -Match 'NatGateways.*needed=2'
    }
}

Describe 'ADR 0067 Phase 2: Public Redaction, Value-Only Handoff, & Non-Echoing Secrets/Smuggling Checks' {
    It 'redacts Phase 2 naming/RG/tag terms and expanded ARM segments and preserves JSON keys in Export-FederalAvdHandoff' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['isLab'] = $false
        $cfg['keyVaultEnablePurgeProtection'] = $true
        $cfg['externalAttachEligible'] = $false
        $cfg['namingConvention'] = @{
            workload     = 'ContosoVdi'
            customToken1 = 'abc'
        }
        $cfg['resourceGroupOverrides'] = @{
            vnetResourceGroupName = 'rg-custom-vnet-01'
        }
        $cfg['tags'] = @{
            owner           = 'workspaces'
            PrivateTagKey   = 'PrivateTagValue'
            workspace       = 'secretWsName01'
        }

        $sample = @(
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Insights/dataCollectionEndpoints/dce-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Insights/dataCollectionRules/dcr-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Compute/galleries/gal_priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.DesktopVirtualization/scalingPlans/sp-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Automation/automationAccounts/aa-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Network/privateEndpoints/pe-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Network/privateDnsZones/privatelink.blob.core.windows.net",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Network/virtualNetworks/vnet-priv/subnets/snet-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.NetApp/netAppAccounts/naa-1/capacityPools/pool-priv/volumes/vol-priv",
            "/subscriptions/$($script:SubId)/resourceGroups/rg-custom-vnet-01/providers/Microsoft.Compute/virtualMachines/vm-priv",
            "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-priv",
            "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/policyAssignments/pa-priv",
            'wl=ContosoVdi tok=abc tagk=PrivateTagKey tagv=PrivateTagValue'
        ) -join "`n"

        $red = ConvertTo-PublicRedactedText -Text $sample -Config $cfg -RepoRoot $script:RepoRoot
        ($red.ShortPrefixWarnings -join "`n") | Should -Match 'abc'
        $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
        (Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes($red.Text)) -KnownValues $red.KnownValues -RepoRoot $script:RepoRoot) | Should -BeTrue

        foreach ($leak in @('dce-priv', 'dcr-priv', 'gal_priv', 'sp-priv', 'aa-priv', 'pe-priv', 'vnet-priv', 'snet-priv', 'pool-priv', 'vol-priv', 'vm-priv', 'ra-priv', 'pa-priv', 'ContosoVdi', 'rg-custom-vnet-01', 'PrivateTagKey', 'PrivateTagValue')) {
            $red.Text.Contains($leak) | Should -BeFalse -Because "leaked '$leak'"
        }

        # Value-only handoff redaction keeps JSON schema keys intact even when tags['owner'] = 'workspaces'
        $outDir = Join-Path $script:Phase2Temp 'handoff-value-only'
        [void](New-HardenedDirectory -Path $outDir)
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cp['outputs']['workspaceResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/workspaces/secretWsName01"
        $handoffs = Export-FederalAvdHandoff -Config $cfg -CheckpointData $cp -OutputPath $outDir -RepoRoot $script:RepoRoot
        $pubDoc = Read-DeployJsonSafe -Path $handoffs.publicRedacted
        $pubDoc['outputs'].Contains('workspaceResourceId') | Should -BeTrue
        $pubDoc['outputs']['workspaceResourceId'] | Should -Not -Match 'secretWsName01'
    }

    It 'aligns Protect-DeploySecrets / Assert-PublicRedactedBytes / schema errors with Track B without echoing raw secrets or private tag keys' {
        $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
        $astralTagChar = [char]::ConvertFromUtf32(0xE0001)
        $bidi = [char]0x202E
        $zwsp = [char]0x200B

        $synGhTok = ('ghp_' + 'ExampleSecretToken1234567890')
        $synAwsKey = ('AKIA' + '1234567890ABCDEF')
        $synSig = 'MySigVal99'
        $synAcctKey = 'RawKey999=='
        $synInstKey = 'Inst999'
        $synSasKey = 'Sas999'

        $rawSecret = "$synGhTok $synAwsKey ?sig%3D$synSig DefaultEndpointsProtocol=https AccountKey=$synAcctKey InstrumentationKey=$synInstKey SharedAccessKey=$synSasKey $bidi$zwsp$astralTagChar"
        $masked = Protect-DeploySecrets -InputText $rawSecret
        foreach ($tok in @($synGhTok, $synAwsKey, $synSig, 'RawKey999', $synInstKey, $synSasKey)) {
            $masked.Contains($tok) | Should -BeFalse -Because "secret '$tok' survived Protect-DeploySecrets"
        }
        $masked.Contains($bidi) | Should -BeFalse
        $masked.Contains($zwsp) | Should -BeFalse
        $masked.Contains($astralTagChar) | Should -BeFalse

        # Assert-PublicRedactedBytes fails closed on surviving tokens or astral smuggling chars
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes("leak $synGhTok")) -RepoRoot $script:RepoRoot } | Should -Throw '*secret/token*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes("leak $synAwsKey")) -RepoRoot $script:RepoRoot } | Should -Throw '*secret/token*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes("leak $astralTagChar")) -RepoRoot $script:RepoRoot } | Should -Throw '*control/smuggling*'
        { Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes("leak $bidi")) -RepoRoot $script:RepoRoot } | Should -Throw '*control/smuggling*'

        # Schema error for private tag key / secret value does not echo the raw private key or secret
        $bundle = Get-DeployContract -RepoRoot $script:RepoRoot
        $badSchemaCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $badSchemaCfg['tags'] = @{ 'PrivateTagKey/Bad' = $synGhTok }
        $schemaErr = $null
        try {
            [void](Test-DeployJsonSchema -Data $badSchemaCfg -Schema $bundle.ConfigSchema -ThrowOnError)
        }
        catch {
            $schemaErr = $_.Exception.Message
        }
        $schemaErr | Should -Not -BeNullOrEmpty
        $schemaErr.Contains('PrivateTagKey/Bad') | Should -BeFalse
        $schemaErr.Contains($synGhTok) | Should -BeFalse
    }
}
