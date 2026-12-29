# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:EntryScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-FederalAvdDeploy.ps1'
    $script:ValidConfigFixture = Join-Path $PSScriptRoot 'fixtures/deploy-config.valid.json'
    $script:ValidCheckpointFixture = Join-Path $PSScriptRoot 'fixtures/deploy-checkpoint.valid.json'

    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:ReadOnlySubId = '33333333-3333-3333-3333-333333333333'
    $script:ForeignSubId = '44444444-4444-4444-4444-444444444444'

    function script:New-Wave2TempDir {
        param([string]$Prefix = 'avdops-w2-')
        $name = $Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) $name
        [void][System.IO.Directory]::CreateDirectory($dir)
        return [System.IO.Path]::GetFullPath($dir)
    }

    $script:SavedGlobals = @{}
    $script:SavedAliases = @{}
    $azStubDefs = [ordered]@{
        'Disable-AzContextAutosave'              = 'param($Scope, $DefaultProfile)'
        'Connect-AzAccount'                      = 'param($Environment, $Tenant, [switch]$UseDeviceAuthentication, $DefaultProfile)'
        'Set-AzContext'                          = 'param($Name, $Scope, $SubscriptionId, $TenantId, $DefaultProfile)'
        'Get-AzContext'                          = 'param($Name, $DefaultProfile)'
        'Get-AzTenant'                           = 'param($TenantId, $DefaultProfile)'
        'Get-AzSubscription'                     = 'param($SubscriptionId, $DefaultProfile)'
        'Invoke-AzRestMethod'                    = 'param($Method, $Path, $Payload, $DefaultProfile)'
        'New-AzSubscriptionDeployment'           = 'param($Name, $Location, $TemplateFile, $TemplateParameterFile, $TemplateParameterObject, [switch]$SkipTemplateParameterPrompt, [switch]$WhatIf, $DefaultProfile, $virtualMachineAdminUserName, $virtualMachineAdminPassword, $domainJoinUserPrincipalName, $domainJoinUserPassword)'
        'Get-AzSubscriptionDeploymentWhatIfResult' = 'param($Name, $Location, $TemplateFile, $TemplateParameterObject, $TemplateParameterFile, [switch]$SkipTemplateParameterPrompt, $DefaultProfile, $virtualMachineAdminUserName, $virtualMachineAdminPassword, $domainJoinUserPrincipalName, $domainJoinUserPassword)'
        'Get-AzSubscriptionDeployment'           = 'param($Name, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentOperation'  = 'param($DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroupDeploymentOperation' = 'param($ResourceGroupName, $DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroup'                    = 'param($Name, $Tag, $DefaultProfile)'
        'Remove-AzResourceGroup'                 = 'param($Name, [switch]$Force, $DefaultProfile)'
        'Get-AzResource'                         = 'param($ResourceId, $ResourceGroupName, $ResourceType, $Tag, $DefaultProfile)'
        'Get-AzResourceProvider'                 = 'param($ProviderNamespace, $DefaultProfile)'
        'Get-AzRoleAssignment'                   = 'param($Scope, $DefaultProfile)'
        'Update-AzTag'                           = 'param($ResourceId, $Tag, $Operation, $DefaultProfile)'
        'Get-AzVMUsage'                          = 'param($Location, $DefaultProfile)'
        'Get-AzComputeResourceSku'               = 'param($Location, $DefaultProfile)'
        'Get-AzMarketplaceTerms'                 = 'param($Publisher, $Product, $Name, $DefaultProfile)'
        'Get-AzKeyVault'                         = 'param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzKeyVaultSecret'                   = 'param($VaultName, $Name, $DefaultProfile)'
        'Get-AzNetworkUsage'                     = 'param($Location, $DefaultProfile)'
        'Get-AzStorageUsage'                     = 'param($Location, $DefaultProfile)'
        'Get-AzOperationalInsightsWorkspace'     = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzRecoveryServicesVault'            = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzDataProtectionBackupVault'        = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzNetAppFilesAccount'               = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzVirtualNetwork'                   = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzNetworkSecurityGroup'             = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzRouteTable'                       = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzPrivateDnsVirtualNetworkLink'     = 'param($ResourceGroupName, $ZoneName, $DefaultProfile)'
        'Get-AzVMImage'                          = 'param($Location, $PublisherName, $Offer, $Skus, $Version, $DefaultProfile)'
        'Get-AzVM'                               = 'param($ResourceGroupName, $Name, [switch]$Status, $DefaultProfile)'
        'New-AzVM'                               = 'param($ResourceGroupName, $Location, $VM, $Tag, $DefaultProfile)'
        'Remove-AzVM'                            = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Stop-AzVM'                              = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Start-AzVM'                             = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Invoke-AzVMRunCommand'                  = 'param($ResourceGroupName, $VMName, $CommandId, $ScriptPath, $Parameter, $DefaultProfile)'
        'Get-AzDisk'                             = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzDisk'                          = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzNetworkInterface'                 = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'New-AzNetworkInterface'                 = 'param($Name, $ResourceGroupName, $Location, $SubnetId, $Tag, $DefaultProfile)'
        'Remove-AzNetworkInterface'              = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzPublicIpAddress'                  = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzFirewall'                         = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Set-AzFirewall'                         = 'param($AzureFirewall, $DefaultProfile)'
        'Get-AzVirtualNetworkPeering'            = 'param($ResourceGroupName, $VirtualNetworkName, $DefaultProfile)'
        'Get-AzFirewallPolicy'                   = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzWvdSessionHost'                   = 'param($ResourceGroupName, $HostPoolName, $Name, $DefaultProfile)'
        'Update-AzWvdSessionHost'                = 'param($ResourceGroupName, $HostPoolName, $Name, [bool]$AllowNewSession, $DefaultProfile)'
        'Get-AzWvdUserSession'                   = 'param($ResourceGroupName, $HostPoolName, $DefaultProfile)'
        'Get-AzWvdScalingPlan'                   = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Update-AzWvdScalingPlan'                = 'param($ResourceGroupName, $Name, $HostPoolReference, $DefaultProfile)'
    }

    $script:StubbedCmdletNames = @($azStubDefs.Keys)
    foreach ($kv in $azStubDefs.GetEnumerator()) {
        $fnPath = "Function:\global:$($kv.Key)"
        $alPath = "Alias:\$($kv.Key)"
        if (Test-Path -Path $fnPath) {
            $script:SavedGlobals[$kv.Key] = (Get-Item -Path $fnPath).ScriptBlock
        }
        if (Test-Path -Path $alPath) {
            $script:SavedAliases[$kv.Key] = (Get-Item -Path $alPath).Definition
            Remove-Item -Path $alPath -Force -ErrorAction SilentlyContinue
        }
        $sb = [scriptblock]::Create("[CmdletBinding()]`n$($kv.Value)`nreturn `$null")
        Set-Item -Path $fnPath -Value $sb
    }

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
            $prof | Add-Member -NotePropertyName Name -NotePropertyValue 'avdops-w2-mock' -Force
            $prof | Add-Member -NotePropertyName Subscription -NotePropertyValue $subObj -Force
            $prof | Add-Member -NotePropertyName Tenant -NotePropertyValue $tenObj -Force
            $prof | Add-Member -NotePropertyName Environment -NotePropertyValue $envObj -Force
            return $prof
        }
        return [pscustomobject]@{
            Name         = 'avdops-w2-mock'
            Subscription = [pscustomobject]@{ Id = $SubId; Name = 'lab-sub' }
            Tenant       = [pscustomobject]@{ Id = $TenantId }
            Environment  = [pscustomobject]@{ Name = $EnvName }
        }
    }

    function script:New-SignedCheckpointFile {
        param(
            [Parameter(Mandatory)][string]$OutDir,
            [Parameter(Mandatory)][string]$HmacDir,
            [System.Collections.IDictionary]$CheckpointOverride,
            [switch]$IsLab = $true,
            [string]$TeardownDeadlineUtc = '2027-01-15T00:00:00Z'
        )
        [void](New-HardenedDirectory -Path $OutDir)
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        $cp['isLab'] = [bool]$IsLab
        $cp['resolvedConfig']['isLab'] = [bool]$IsLab
        if (-not $IsLab) {
            $cp['resolvedConfig']['keyVaultEnablePurgeProtection'] = $true
            $cp['resolvedConfig']['externalAttachEligible'] = $false
        }
        $cp['teardownDeadlineUtc'] = $TeardownDeadlineUtc
        $cp['resolvedConfig']['teardownDeadlineUtc'] = $TeardownDeadlineUtc
        if ($null -ne $CheckpointOverride) {
            foreach ($k in $CheckpointOverride.Keys) {
                $cp[$k] = $CheckpointOverride[$k]
            }
        }
        $cp['resolvedConfigDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cp['resolvedConfig'])
        $cp.Remove('checkpointHmac') | Out-Null
        $forHmac = [ordered]@{}
        foreach ($k in $cp.Keys) { $forHmac[$k] = $cp[$k] }
        $cp['checkpointHmac'] = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $forHmac) -KeyDirectory $HmacDir -CreateKeyIfMissing
        $cpPath = Join-Path $OutDir 'deploy-checkpoint.json'
        $json = [System.Text.Json.JsonSerializer]::Serialize($cp, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
        [void](Write-AtomicHardenedFile -Path $cpPath -Content $json -BaseDirectory $OutDir)
        return $cpPath
    }
}

AfterAll {
    foreach ($fnName in @($script:StubbedCmdletNames)) {
        if ($script:SavedGlobals.ContainsKey($fnName)) {
            Set-Item -Path "Function:\global:$fnName" -Value $script:SavedGlobals[$fnName]
        }
        else {
            Remove-Item -Path "Function:\global:$fnName" -ErrorAction SilentlyContinue
        }
    }
    foreach ($kv in $script:SavedAliases.GetEnumerator()) {
        Set-Alias -Name $kv.Key -Value $kv.Value -Scope Global -ErrorAction SilentlyContinue
    }
}

Describe '1. A6 Tier 1 Brownfield Subnet Pre-Flight & Quota Family Regression' {
    BeforeAll {
        $script:A6T1Temp = New-Wave2TempDir -Prefix 'avdops-a6t1-'
        $script:SubnetId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-bf/subnets/snet-bf"
        $script:VnetId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-bf"
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:A6T1Temp) {
            Remove-Item -LiteralPath $script:A6T1Temp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'maps Standard_B2ats_v2 to standardBasv2Family and Standard_B2s_v2 to standardBsv2Family in Test-DeployPreflight' {
        $ctx = New-MockAzContext
        $ctxMap = @{ $script:SubId = $ctx }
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
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2ats_v2'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2s_v2'; Restrictions = @() }
            )
        }

        # Exhausted standardBasv2Family -> Standard_B2ats_v2 MUST fail; Standard_B2s_v2 MUST pass
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBasv2Family'; LocalizedValue = 'Standard BASv2 Family vCPUs' }; CurrentValue = 10; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBsv2Family'; LocalizedValue = 'Standard BSv2 Family vCPUs' }; CurrentValue = 0; Limit = 10 }
            )
        }
        $cfgBas = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfgBas['path'] = 'poc'
        $cfgBas['deployNetworking'] = $false
        $cfgBas['deploySharedServices'] = $false
        $cfgBas['deployFSLogixStorage'] = $false
        $cfgBas['enableMonitoring'] = $false
        $cfgBas['virtualMachineSize'] = 'Standard_B2ats_v2'
        $pfBasFail = Test-DeployPreflight -Config $cfgBas -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfBasFail.Passed | Should -BeFalse
        ($pfBasFail.Errors -join "`n") | Should -Match 'standardBasv2Family'

        $cfgBs = Read-DeployJsonSafe -RawText ($cfgBas | ConvertTo-Json -Depth 10)
        $cfgBs['virtualMachineSize'] = 'Standard_B2s_v2'
        $pfBsPass = Test-DeployPreflight -Config $cfgBs -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfBsPass.Passed | Should -BeTrue

        # Exhausted standardBsv2Family -> Standard_B2s_v2 MUST fail
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBasv2Family'; LocalizedValue = 'Standard BASv2 Family vCPUs' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBsv2Family'; LocalizedValue = 'Standard BSv2 Family vCPUs' }; CurrentValue = 10; Limit = 10 }
            )
        }
        $pfBsFail = Test-DeployPreflight -Config $cfgBs -PinnedContexts $ctxMap -Unattended -RepoRoot $script:RepoRoot
        $pfBsFail.Passed | Should -BeFalse
        ($pfBsFail.Errors -join "`n") | Should -Match 'standardBsv2Family'
    }

    It 'validates healthy brownfield subnet pass, capacity formula with IpAllocations, delegations, NSG, UDR, custom DNS, and Private DNS links' {
        $ctx = New-MockAzContext
        $roCtx = New-MockAzContext -SubId $script:ReadOnlySubId
        $pinned = @{ $script:SubId = $ctx }
        $roMap = @{ $script:ReadOnlySubId = $roCtx }

        $baseCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $baseCfg['path'] = 'standard'
        $baseCfg['deployNetworking'] = $false
        $baseCfg['deploySharedServices'] = $false
        $baseCfg['deployFSLogixStorage'] = $false
        $baseCfg['enableMonitoring'] = $false
        $baseCfg['sessionHostCount'] = 4
        $baseCfg['enableHelperVm'] = $true
        $baseCfg['existingSubnetResourceId'] = $script:SubnetId
        $baseCfg['readOnlyPlatformSubscriptions'] = @($script:ReadOnlySubId)

        $nsgIdLocal = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/networkSecurityGroups/nsg-bf"
        $rtIdLocal = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/routeTables/rt-bf"

        # Healthy pass (/25 -> 123 usable; 4*3+1+1=14 required; Allow TCP 443 & UDP 3390)
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @() }
                Subnets     = @(
                    [pscustomobject]@{
                        Id                   = $script:SubnetId
                        Name                 = 'snet-bf'
                        AddressPrefix        = '10.20.1.0/25'
                        Delegations          = @()
                        IpConfigurations     = @(1..5)
                        IpAllocations        = @(1..2)
                        NetworkSecurityGroup = [pscustomobject]@{ Id = $nsgIdLocal }
                        RouteTable           = $null
                    }
                )
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkSecurityGroup {
            [pscustomobject]@{
                SecurityRules = @(
                    [pscustomobject]@{ Name = 'AllowAvd443'; Direction = 'Outbound'; Priority = 100; Protocol = 'Tcp'; Access = 'Allow'; DestinationPortRange = '443'; SourceAddressPrefix = 'VirtualNetwork'; DestinationAddressPrefix = 'WindowsVirtualDesktop' },
                    [pscustomobject]@{ Name = 'AllowShortpath'; Direction = 'Outbound'; Priority = 110; Protocol = 'Udp'; Access = 'Allow'; DestinationPortRange = '3390'; SourceAddressPrefix = 'VirtualNetwork'; DestinationAddressPrefix = 'Internet' }
                )
                DefaultSecurityRules = @()
            }
        }
        $healthy = Test-BrownfieldSubnetPreflight -Config $baseCfg -PinnedContexts $pinned -ReadOnlyContexts $roMap -FailOnMissingVnet -RequireShortpath -RepoRoot $script:RepoRoot
        $healthy.Passed | Should -BeTrue
        $healthy.Errors.Count | Should -Be 0
        ($healthy.Notices -join "`n") | Should -Match 'NIC-level NSGs are not evaluated in Tier 1'

        # Capacity fail: /27 -> 27 usable; IpConfigurations (10) + IpAllocations (4) = 14 used -> 13 available < 14 required
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @() }
                Subnets     = @(
                    [pscustomobject]@{
                        Id                   = $script:SubnetId
                        Name                 = 'snet-bf'
                        AddressPrefix        = '10.20.1.0/27'
                        Delegations          = @()
                        IpConfigurations     = @(1..10)
                        IpAllocations        = @(1..4)
                        NetworkSecurityGroup = $null
                        RouteTable           = $null
                    }
                )
            }
        }
        $capFail = Test-BrownfieldSubnetPreflight -Config $baseCfg -PinnedContexts $pinned -ReadOnlyContexts $roMap -FailOnMissingVnet -RepoRoot $script:RepoRoot
        $capFail.Passed | Should -BeFalse
        ($capFail.Errors -join "`n") | Should -Match 'available=13 \(used=14\), required=14'

        # Incompatible delegation fail
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @() }
                Subnets     = @(
                    [pscustomobject]@{
                        Id               = $script:SubnetId
                        Name             = 'snet-bf'
                        AddressPrefix    = '10.20.1.0/25'
                        Delegations      = @([pscustomobject]@{ ServiceName = 'Microsoft.NetApp/volumes' })
                        IpConfigurations = @()
                        IpAllocations    = @()
                    }
                )
            }
        }
        $delFail = Test-BrownfieldSubnetPreflight -Config $baseCfg -PinnedContexts $pinned -ReadOnlyContexts $roMap -FailOnMissingVnet -RepoRoot $script:RepoRoot
        $delFail.Passed | Should -BeFalse
        ($delFail.Errors -join "`n") | Should -Match 'incompatible delegation.*Microsoft\.NetApp/volumes'

        # NSG outbound Deny TCP 443 and UDP 3390 fail + UDR VirtualAppliance 0.0.0.0/0 warning + EntraId custom DNS warning
        $entraCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $entraCfg['identitySolution'] = 'EntraId'
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @('10.20.0.10') }
                Subnets     = @(
                    [pscustomobject]@{
                        Id                   = $script:SubnetId
                        Name                 = 'snet-bf'
                        AddressPrefix        = '10.20.1.0/25'
                        Delegations          = @()
                        IpConfigurations     = @()
                        IpAllocations        = @()
                        NetworkSecurityGroup = [pscustomobject]@{ Id = $nsgIdLocal }
                        RouteTable           = [pscustomobject]@{ Id = $rtIdLocal }
                    }
                )
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkSecurityGroup {
            [pscustomobject]@{
                SecurityRules = @(
                    [pscustomobject]@{ Name = 'DenyTcp443'; Direction = 'Outbound'; Priority = 100; Protocol = 'Tcp'; Access = 'Deny'; DestinationPortRanges = @('440-445'); SourceAddressPrefixes = @('10.20.1.0/25'); DestinationAddressPrefixes = @('WindowsVirtualDesktop') },
                    [pscustomobject]@{ Name = 'DenyUdp3390'; Direction = 'Outbound'; Priority = 110; Protocol = 'Udp'; Access = 'Deny'; DestinationPortRange = '3390'; SourceAddressPrefix = 'VirtualNetwork'; DestinationAddressPrefix = 'Internet' }
                )
                DefaultSecurityRules = @()
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzRouteTable {
            [pscustomobject]@{
                Routes = @([pscustomobject]@{ Name = 'DefaultToNva'; AddressPrefix = '0.0.0.0/0'; NextHopType = 'VirtualAppliance' })
            }
        }
        $nsgUdrRes = Test-BrownfieldSubnetPreflight -Config $entraCfg -PinnedContexts $pinned -ReadOnlyContexts $roMap -FailOnMissingVnet -RequireShortpath -RepoRoot $script:RepoRoot
        $nsgUdrRes.Passed | Should -BeFalse
        ($nsgUdrRes.Errors -join "`n") | Should -Match 'denies Tcp port 443'
        ($nsgUdrRes.Errors -join "`n") | Should -Match 'denies Udp port 3390'
        ($nsgUdrRes.Warnings -join "`n") | Should -Match '0\.0\.0\.0/0 -> VirtualAppliance.*-PreflightOnly -LiveEgressProbe'
        ($nsgUdrRes.Warnings -join "`n") | Should -Match "identitySolution is 'EntraId'"

        # Cross-sub NSG/UDR/Private DNS read skipped with WARN when outside approvedSubscriptions U readOnlyPlatformSubscriptions
        $foreignNsgId = "/subscriptions/$($script:ForeignSubId)/resourceGroups/rg-hub/providers/Microsoft.Network/networkSecurityGroups/nsg-hub"
        $foreignRtId = "/subscriptions/$($script:ForeignSubId)/resourceGroups/rg-hub/providers/Microsoft.Network/routeTables/rt-hub"
        $dnsForeignCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $dnsForeignCfg['privateDnsZonesSubscriptionId'] = $script:ForeignSubId
        $dnsForeignCfg['enablePrivateEndpoints'] = $true

        $script:CrossSubCalls = 0
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @() }
                Subnets     = @(
                    [pscustomobject]@{
                        Id                   = $script:SubnetId
                        Name                 = 'snet-bf'
                        AddressPrefix        = '10.20.1.0/25'
                        Delegations          = @()
                        IpConfigurations     = @()
                        IpAllocations        = @()
                        NetworkSecurityGroup = [pscustomobject]@{ Id = $foreignNsgId }
                        RouteTable           = [pscustomobject]@{ Id = $foreignRtId }
                    }
                )
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkSecurityGroup { $script:CrossSubCalls++; $null }
        Mock -ModuleName FederalAvdDeploy Get-AzRouteTable { $script:CrossSubCalls++; $null }
        Mock -ModuleName FederalAvdDeploy Get-AzPrivateDnsVirtualNetworkLink { $script:CrossSubCalls++; @() }

        $crossSkip = Test-BrownfieldSubnetPreflight -Config $dnsForeignCfg -PinnedContexts $pinned -ReadOnlyContexts $roMap -FailOnMissingVnet -RepoRoot $script:RepoRoot
        $crossSkip.Passed | Should -BeTrue
        $script:CrossSubCalls | Should -Be 0
        ($crossSkip.Warnings -join "`n") | Should -Match "outside approvedSubscriptions/readOnlyPlatformSubscriptions; NSG inspection skipped"
        ($crossSkip.Warnings -join "`n") | Should -Match "outside approvedSubscriptions/readOnlyPlatformSubscriptions; UDR inspection skipped"
        ($crossSkip.Warnings -join "`n") | Should -Match "outside approvedSubscriptions/readOnlyPlatformSubscriptions; Private DNS VNet link inspection skipped"

        # Private DNS missing VNet link fails when inside readOnlyPlatformSubscriptions allowlist
        $dnsRoCfg = Read-DeployJsonSafe -RawText ($baseCfg | ConvertTo-Json -Depth 10)
        $dnsRoCfg['privateDnsZonesSubscriptionId'] = $script:ReadOnlySubId
        $dnsRoCfg['enablePrivateEndpoints'] = $true
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @() }
                Subnets     = @(
                    [pscustomobject]@{
                        Id               = $script:SubnetId
                        Name             = 'snet-bf'
                        AddressPrefix    = '10.20.1.0/25'
                        Delegations      = @()
                        IpConfigurations = @()
                        IpAllocations    = @()
                    }
                )
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            @([pscustomobject]@{ Name = 'privatelink.wvd.microsoft.com'; ResourceGroupName = 'rg-dns' })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        $dnsFail = Test-BrownfieldSubnetPreflight -Config $dnsRoCfg -PinnedContexts $pinned -ReadOnlyContexts $roMap -FailOnMissingVnet -RepoRoot $script:RepoRoot
        $dnsFail.Passed | Should -BeFalse
        ($dnsFail.Errors -join "`n") | Should -Match "Private DNS zone 'privatelink\.wvd\.microsoft\.com' lacks a Virtual Network link"
    }

    It 'enforces Tier 1 NSG DestTags evaluation: VirtualNetwork->VirtualNetwork Allow does not mask WVD Deny, while AllowInternetOutBound allows after VNet Deny' {
        $ctx = New-MockAzContext
        $pinned = @{ $script:SubId = $ctx }
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $nsgIdLocal = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/networkSecurityGroups/nsg-desttags"

        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Id          = $script:VnetId
                DhcpOptions = [pscustomobject]@{ DnsServers = @() }
                Subnets     = @(
                    [pscustomobject]@{
                        Id                   = $script:SubnetId
                        Name                 = 'snet-bf'
                        AddressPrefix        = '10.20.1.0/25'
                        Delegations          = @()
                        IpConfigurations     = @()
                        IpAllocations        = @()
                        NetworkSecurityGroup = [pscustomobject]@{ Id = $nsgIdLocal }
                        RouteTable           = $null
                    }
                )
            }
        }

        # Case 1: Priority 100 Allow VirtualNetwork->VirtualNetwork:443 + Priority 200 Deny *->WindowsVirtualDesktop:443 MUST fail
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkSecurityGroup {
            [pscustomobject]@{
                SecurityRules = @(
                    [pscustomobject]@{ Name = 'AllowVnet443'; Direction = 'Outbound'; Priority = 100; Protocol = 'Tcp'; Access = 'Allow'; DestinationPortRange = '443'; SourceAddressPrefix = 'VirtualNetwork'; DestinationAddressPrefix = 'VirtualNetwork' },
                    [pscustomobject]@{ Name = 'DenyWvd443'; Direction = 'Outbound'; Priority = 200; Protocol = 'Tcp'; Access = 'Deny'; DestinationPortRange = '443'; SourceAddressPrefix = '*'; DestinationAddressPrefix = 'WindowsVirtualDesktop' }
                )
                DefaultSecurityRules = @()
            }
        }
        $resDenyWvd = Test-BrownfieldSubnetPreflight -Config $cfg -PinnedContexts $pinned -FailOnMissingVnet -RepoRoot $script:RepoRoot
        $resDenyWvd.Passed | Should -BeFalse
        ($resDenyWvd.Errors -join "`n") | Should -Match 'DenyWvd443.*denies Tcp port 443'

        # Case 2: Priority 100 Deny VirtualNetwork->VirtualNetwork:443 + AllowInternetOutBound (65001) MUST pass
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkSecurityGroup {
            [pscustomobject]@{
                SecurityRules = @(
                    [pscustomobject]@{ Name = 'DenyVnet443'; Direction = 'Outbound'; Priority = 100; Protocol = 'Tcp'; Access = 'Deny'; DestinationPortRange = '443'; SourceAddressPrefix = 'VirtualNetwork'; DestinationAddressPrefix = 'VirtualNetwork' }
                )
                DefaultSecurityRules = @(
                    [pscustomobject]@{ Name = 'AllowInternetOutBound'; Direction = 'Outbound'; Priority = 65001; Protocol = 'Tcp'; Access = 'Allow'; DestinationPortRange = '*'; SourceAddressPrefix = '*'; DestinationAddressPrefix = 'Internet' }
                )
            }
        }
        $resAllowInet = Test-BrownfieldSubnetPreflight -Config $cfg -PinnedContexts $pinned -FailOnMissingVnet -RepoRoot $script:RepoRoot
        $resAllowInet.Passed | Should -BeTrue
    }
}

Describe '2. A6 Tier 2 Egress Probe EstimateOnly, Guards, Probe Execution & Cleanup' {
    BeforeAll {
        $script:ProbeTemp = New-Wave2TempDir -Prefix 'avdops-probe-'
        $script:SubnetId = "/subscriptions/$($script:SubId)/resourceGroups/rg-bf-net/providers/Microsoft.Network/virtualNetworks/vnet-bf/subnets/snet-bf"
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:ProbeTemp) {
            Remove-Item -LiteralPath $script:ProbeTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'runs -PreflightOnly -LiveEgressProbe -EstimateOnly offline with dynamic worst-case Dv6 ceiling and rejects -PreflightOnly -EstimateOnly without -LiveEgressProbe' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['teardownDeadlineUtc'] = '2027-01-05T00:00:00Z'
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfgFile = Join-Path $script:ProbeTemp 'probe-est-cfg.json'
        [System.IO.File]::WriteAllText($cfgFile, ($cfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))

        $script:AzCallsInEst = 0
        Mock -ModuleName FederalAvdDeploy Connect-AzAccount { $script:AzCallsInEst++; throw 'No Az calls in EstimateOnly' }
        Mock -ModuleName FederalAvdDeploy New-AzVM { $script:AzCallsInEst++; throw 'No Az calls in EstimateOnly' }

        $outDir = Join-Path $script:ProbeTemp 'probe-est-out'
        $fixedNow = [DateTimeOffset]::Parse('2026-12-28T01:00:00Z')
        $code = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -PreflightOnly -LiveEgressProbe -EstimateOnly `
            -OutputPath $outDir -NowUtc $fixedNow -RepoRoot $script:RepoRoot
        $code | Should -Be 0
        $script:AzCallsInEst | Should -Be 0
        $estFile = Join-Path $outDir 'written-cost-estimate.json'
        Test-Path -LiteralPath $estFile | Should -BeTrue
        $estDoc = Read-DeployJsonSafe -Path $estFile
        $estDoc['schema'] | Should -Be 'written-cost-estimate/v2'
        $estDoc['horizonHours'] | Should -Be 1
        [decimal]$estDoc['totalCeilingUsd'] | Should -Be 0.16D
        $estDoc['estimateDigest'] | Should -Match '^[0-9a-f]{64}$'

        # -PreflightOnly -EstimateOnly without -LiveEgressProbe fails closed
        $errNoProbe = $null
        $badCode = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -PreflightOnly -EstimateOnly `
            -NowUtc $fixedNow -RepoRoot $script:RepoRoot -ErrorVariable errNoProbe -ErrorAction SilentlyContinue
        $badCode | Should -Be 1
        ($errNoProbe -join "`n") | Should -Match 'requires -LiveEgressProbe'
    }

    It 'enforces strict FQDN / IPv4 rejection, concrete numeric probeImage.version, and pre-existence collision refusal' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['teardownDeadlineUtc'] = '2027-01-05T00:00:00Z'
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $ctx = New-MockAzContext
        $pinned = @{ $script:SubId = $ctx }
        $now = [DateTimeOffset]::Parse('2026-12-28T02:00:00Z')
        $hmacDir = Join-Path $script:ProbeTemp 'hmac-guards'

        $estOnly = Invoke-BrownfieldLiveEgressProbe -Config $cfg -EstimateOnly -NowUtc $now -RepoRoot $script:RepoRoot

        # Reject 'latest' and malformed image versions
        foreach ($badVer in @('latest', '24.04.latest', '24.04')) {
            {
                Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned -ProbeImageVersion $badVer `
                    -OutputPath (Join-Path $script:ProbeTemp 'badver') -HmacKeyDirectory $hmacDir `
                    -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch p01 $1.00' `
                    -Unattended -NowUtc $now -RepoRoot $script:RepoRoot
            } | Should -Throw '*Invalid probe image version*'
        }

        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { [pscustomobject]@{ ResourceGroupName = 'rg-bf-net' } }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2ats_v2'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2s_v2'; Restrictions = @() }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMImage { [pscustomobject]@{ Version = '24.04.202612220' } }

        # Pre-existence collision refusal
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId } }
        {
            Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned `
                -OutputPath (Join-Path $script:ProbeTemp 'collision') -HmacKeyDirectory $hmacDir `
                -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch p01 $1.00' `
                -Unattended -NowUtc $now -RepoRoot $script:RepoRoot
        } | Should -Throw '*Probe resource collision*'

        # Strict FQDN / IPv4 literal rejection in probeTargets
        $badContract = Get-ProbeContract -RepoRoot $script:RepoRoot
        $badContract = Read-DeployJsonSafe -RawText ($badContract | ConvertTo-Json -Depth 12)
        $badContract['clouds']['commercial']['probeTargets'][0]['host'] = '169.254.169.254'
        Mock -ModuleName FederalAvdDeploy Get-ProbeContract { return $badContract }.GetNewClosure()
        Mock -ModuleName FederalAvdDeploy Get-AzResource { $null }
        Mock -ModuleName FederalAvdDeploy New-AzNetworkInterface { $null }
        Mock -ModuleName FederalAvdDeploy New-AzVM { $null }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { $null }

        $ipOut = Join-Path $script:ProbeTemp 'reject-ip'
        {
            Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned `
                -OutputPath $ipOut -HmacKeyDirectory $hmacDir `
                -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch p01 $1.00' `
                -Unattended -NowUtc $now -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        } | Should -Throw '*strict FQDN, never IP literal*'
    }

    It 'selects B2s_v2 on B2ats_v2 restriction, pre-registers 26/23-field checkpoint, sets post-VM DevTestLab schedule, returns PARTIAL with redaction, and cleans up in strict order' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['teardownDeadlineUtc'] = '2027-01-05T00:00:00Z'
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $ctx = New-MockAzContext
        $pinned = @{ $script:SubId = $ctx }
        $now = [DateTimeOffset]::Parse('2026-12-28T03:00:00Z')
        $postVmTime = [DateTimeOffset]::Parse('2026-12-28T03:06:00Z')
        $hmacDir = Join-Path $script:ProbeTemp 'hmac-full'
        $outDir = Join-Path $script:ProbeTemp 'probe-full'

        $estOnly = Invoke-BrownfieldLiveEgressProbe -Config $cfg -EstimateOnly -NowUtc $now -RepoRoot $script:RepoRoot

        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { [pscustomobject]@{ ResourceGroupName = 'rg-bf-net' } }
        # B2ats_v2 restricted in eastus2 -> must fall back to Standard_B2s_v2
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{
                    ResourceType = 'virtualMachines'
                    Name         = 'Standard_B2ats_v2'
                    Restrictions = @([pscustomobject]@{ Locations = @('eastus2'); ReasonCode = 'NotAvailableForSubscription' })
                },
                [pscustomobject]@{
                    ResourceType = 'virtualMachines'
                    Name         = 'Standard_B2s_v2'
                    Restrictions = @()
                }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMImage { [pscustomobject]@{ Version = '24.04.202612220' } }

        $script:CreatedProbeTag = $null
        $script:PreRegisteredCp = $null
        $script:CapturedSchedulePut = $null
        $script:CapturedRunCmdB64 = $null
        $script:DeleteOrder = [System.Collections.Generic.List[string]]::new()
        $script:NicDeleteAttempts = 0
        $script:VmDeleted = $false
        $script:NicDeleted = $false
        $script:DiskDeleted = $false

        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            if ($ResourceId -match 'Microsoft\.DevTestLab/schedules' -and $null -ne $script:CreatedProbeTag) {
                return [pscustomobject]@{ ResourceId = $ResourceId; Tags = $script:CreatedProbeTag }
            }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy New-AzNetworkInterface {
            # Verify signed checkpoint + all 4 probeOrphans[] + 26 root / 23 estimate fields exist BEFORE first Azure create!
            $cpOnDisk = Read-DeployJsonSafe -Path (Join-Path $outDir 'deploy-checkpoint.json')
            $script:PreRegisteredCp = $cpOnDisk
            $script:CreatedProbeTag = $Tag
            [pscustomobject]@{ Name = $Name }
        }
        $script:CapturedProbeVm = $null
        Mock -ModuleName FederalAvdDeploy New-AzVM { $script:CapturedProbeVm = $VM; [pscustomobject]@{ Name = $VM.Name } }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'PUT' -and $Path -match 'Microsoft\.DevTestLab/schedules') {
                $script:CapturedSchedulePut = @{ Path = $Path; Body = ($Payload | ConvertFrom-Json -AsHashtable) }
                return [pscustomobject]@{ StatusCode = 201; Content = '{}' }
            }
            if ($Method -eq 'DELETE' -and $Path -match 'Microsoft\.DevTestLab/schedules') {
                $script:DeleteOrder.Add('Schedule')
                return [pscustomobject]@{ StatusCode = 200; Content = '' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{}' }
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzVMRunCommand {
            $script:CapturedRunCmdB64 = [string]$Parameter['targetsB64']
            $targetsJson = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:CapturedRunCmdB64))
            $targets = $targetsJson | ConvertFrom-Json
            $rows = foreach ($t in $targets) {
                $isWarnHost = ($t.host -eq 'mrsglobalsteus2prod.blob.core.windows.net')
                [ordered]@{
                    host       = [string]$t.host
                    port       = [int]$t.port
                    dnsOk      = $true
                    tcpOk      = (-not $isWarnHost)
                    tlsOk      = (-not $isWarnHost)
                    errorClass = if ($isWarnHost) { 'tcp_timeout' } else { 'none' }
                }
            }
            return [pscustomobject]@{
                Value = @([pscustomobject]@{ Message = ($rows | ConvertTo-Json -Compress) })
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVM {
            if ($script:VmDeleted) { return $null }
            [pscustomobject]@{ Name = $Name; Tags = $script:CreatedProbeTag }
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM {
            $script:DeleteOrder.Add('VM')
            $script:VmDeleted = $true
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface {
            if ($script:NicDeleted) { return $null }
            [pscustomobject]@{ Name = $Name; Tag = $script:CreatedProbeTag }
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface {
            $script:NicDeleteAttempts++
            if ($script:NicDeleteAttempts -eq 1) {
                throw '409 Conflict NicInUse'
            }
            $script:DeleteOrder.Add('NIC')
            $script:NicDeleted = $true
        }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk {
            if ($script:DiskDeleted) { return $null }
            [pscustomobject]@{ Name = $Name; Tags = $script:CreatedProbeTag; TimeCreated = $now.AddMinutes(1) }
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzDisk {
            $script:DeleteOrder.Add('OSDisk')
            $script:DiskDeleted = $true
        }

        $res = Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned `
            -OutputPath $outDir -HmacKeyDirectory $hmacDir `
            -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch p01 $1.00' `
            -Unattended -NowUtc $now -ClockFn { return $postVmTime } -SleepFn { param($s) } -RepoRoot $script:RepoRoot

        $res.ExitCode | Should -Be 0
        $res.SelectedSku | Should -Be 'Standard_B2s_v2'
        $res.Verdict | Should -Be 'PARTIAL'
        $script:CapturedProbeVm | Should -Not -BeNullOrEmpty
        $script:CapturedProbeVm.DiagnosticsProfile.BootDiagnostics.Enabled | Should -BeFalse
        ($res.Notes -join "`n") | Should -Match '1 stamp-specific warn target\(s\) failed'

        # Verify pre-registered checkpoint had all 4 orphans & schema validity BEFORE Azure create
        $cpSchema = (Get-DeployContract -RepoRoot $script:RepoRoot).CheckpointSchema
        (Test-DeployJsonSchema -Data $script:PreRegisteredCp -Schema $cpSchema).Valid | Should -BeTrue
        $reqRoot = @($cpSchema['required'])
        $reqRoot.Count | Should -Be 26
        foreach ($rk in $reqRoot) {
            $script:PreRegisteredCp.Contains($rk) | Should -BeTrue -Because "pre-registered checkpoint must contain required root key '$rk'"
        }
        $reqEst = @($cpSchema['$defs']['writtenCostEstimate']['required'])
        $reqEst.Count | Should -Be 23
        foreach ($ek in $reqEst) {
            $script:PreRegisteredCp['writtenCostEstimate'].Contains($ek) | Should -BeTrue -Because "pre-registered writtenCostEstimate must contain required key '$ek'"
        }
        $script:PreRegisteredCp.Keys.Count | Should -BeGreaterOrEqual 26
        $script:PreRegisteredCp['writtenCostEstimate'].Keys.Count | Should -BeGreaterOrEqual 23
        @($script:PreRegisteredCp['probeOrphans']).Count | Should -Be 4
        (Test-DeployCheckpointHmac -CheckpointData $script:PreRegisteredCp -HmacKeyDirectory $hmacDir) | Should -BeTrue

        # Verify mandatory DevTestLab schedule used post-New-AzVM fresh UTC HHmm (03:06 + 30m = 0336)
        $script:CapturedSchedulePut | Should -Not -BeNullOrEmpty
        $script:CapturedSchedulePut.Body['location'] | Should -Be 'eastus2'
        $script:CapturedSchedulePut.Body['properties']['dailyRecurrence']['time'] | Should -Be '0336'
        $script:CapturedSchedulePut.Body['properties']['targetResourceId'] | Should -Match '/providers/Microsoft\.Compute/virtualMachines/avdops-prb-'

        # Verify strict cleanup order and NIC 409 retry; final checkpoint has empty probeOrphans[]
        @($script:DeleteOrder) | Should -Be @('Schedule', 'VM', 'NIC', 'OSDisk')
        $script:NicDeleteAttempts | Should -Be 2
        $finalCp = Read-DeployJsonSafe -Path (Join-Path $outDir 'deploy-checkpoint.json')
        @($finalCp['probeOrphans']).Count | Should -Be 0

        # Verify summary-public-redacted.md contains zero raw azureDnsSuffixes hostnames and passes Assert-PublicRedactedBytes
        $pubMd = [System.IO.File]::ReadAllText((Join-Path $outDir 'summary-public-redacted.md'))
        $pubMd | Should -Match 'PARTIAL'
        $pubMd | Should -Match 'Warn Failures\*\*: 1'
        $pubMd | Should -Not -Match 'wvd\.microsoft\.com|microsoftonline\.com|blob\.core\.windows\.net|azureedge\.net'
        $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
        (Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes($pubMd)) -KnownValues @($res.ProbeRunId, 'rg-bf-net') -RepoRoot $script:RepoRoot) | Should -BeTrue
    }

    It 'triggers fail-closed rollback when DevTestLab schedule PUT fails and supports WARN verdict when unprobedWildcards is empty' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['teardownDeadlineUtc'] = '2027-01-05T00:00:00Z'
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $ctx = New-MockAzContext
        $pinned = @{ $script:SubId = $ctx }
        $now = [DateTimeOffset]::Parse('2026-12-28T03:30:00Z')
        $hmacDir = Join-Path $script:ProbeTemp 'hmac-dtlfail'
        $outDir = Join-Path $script:ProbeTemp 'probe-dtlfail'

        $estOnly = Invoke-BrownfieldLiveEgressProbe -Config $cfg -EstimateOnly -NowUtc $now -RepoRoot $script:RepoRoot

        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { [pscustomobject]@{ ResourceGroupName = 'rg-bf-net' } }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2ats_v2'; Restrictions = @() })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMImage { [pscustomobject]@{ Version = '24.04.202612220' } }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { $null }

        $script:RollbackDeletes = [System.Collections.Generic.List[string]]::new()
        $script:SavedProbeTag = $null
        Mock -ModuleName FederalAvdDeploy New-AzNetworkInterface { $script:SavedProbeTag = $Tag; [pscustomobject]@{ Name = $Name } }
        Mock -ModuleName FederalAvdDeploy New-AzVM { [pscustomobject]@{ Name = $VM.Name } }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'PUT' -and $Path -match 'Microsoft\.DevTestLab/schedules') {
                return [pscustomobject]@{ StatusCode = 403; Content = 'PolicyDeniedDevTestLab' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '' }
        }
        $script:VmGone = $false
        $script:NicGone = $false
        $script:DiskGone = $false
        Mock -ModuleName FederalAvdDeploy Get-AzVM { if ($script:VmGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:SavedProbeTag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM { $script:RollbackDeletes.Add('VM'); $script:VmGone = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { if ($script:NicGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:SavedProbeTag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface { $script:RollbackDeletes.Add('NIC'); $script:NicGone = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { if ($script:DiskGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:SavedProbeTag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzDisk { $script:RollbackDeletes.Add('OSDisk'); $script:DiskGone = $true }

        {
            Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned -OutputPath $outDir -HmacKeyDirectory $hmacDir `
                -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch p01 $1.00' `
                -Unattended -NowUtc $now -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        } | Should -Throw '*DevTestLab/schedules creation failed*'
        @($script:RollbackDeletes) | Should -Be @('VM', 'NIC', 'OSDisk')

        # WARN verdict when unprobedWildcards is empty and severity='warn' target fails
        $noWildContract = Read-DeployJsonSafe -RawText ((Get-ProbeContract -RepoRoot $script:RepoRoot) | ConvertTo-Json -Depth 12)
        $noWildContract['clouds']['commercial']['unprobedWildcards'] = @()
        Mock -ModuleName FederalAvdDeploy Get-ProbeContract { return $noWildContract }.GetNewClosure()
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName FederalAvdDeploy Invoke-AzVMRunCommand {
            $targets = ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$Parameter['targetsB64']))) | ConvertFrom-Json
            $rows = foreach ($t in $targets) {
                $isWarnHost = ($t.host -eq 'mrsglobalsteus2prod.blob.core.windows.net')
                [ordered]@{ host = [string]$t.host; port = [int]$t.port; dnsOk = $true; tcpOk = (-not $isWarnHost); tlsOk = (-not $isWarnHost); errorClass = if ($isWarnHost) { 'tcp_timeout' } else { 'none' } }
            }
            [pscustomobject]@{ Value = @([pscustomobject]@{ Message = ($rows | ConvertTo-Json -Compress) }) }
        }
        $script:VmGone = $false; $script:NicGone = $false; $script:DiskGone = $false
        $warnOutDir = Join-Path $script:ProbeTemp 'probe-warn'
        $warnRes = Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned -OutputPath $warnOutDir -HmacKeyDirectory $hmacDir `
            -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch p01 $1.00' `
            -Unattended -NowUtc $now -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $warnRes.ExitCode | Should -Be 0
        $warnRes.Verdict | Should -Be 'WARN'
    }

    It 'queries live probeMeterDefinitions with exact 0.05d rounding under -LivePricing and unwraps RunShellScript [stdout]...[stderr] envelope' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $ctx = New-MockAzContext
        $pinned = @{ $script:SubId = $ctx }
        $now = [DateTimeOffset]::Parse('2026-12-28T03:45:00Z')
        $hmacDir = Join-Path $script:ProbeTemp 'hmac-liveprice'
        $outDir = Join-Path $script:ProbeTemp 'probe-liveprice'

        $script:SeenProbeUrls = [System.Collections.Generic.List[string]]::new()
        $liveRequester = {
            param($url, $handler)
            $script:SeenProbeUrls.Add($url)
            $decoded = [Uri]::UnescapeDataString($url)
            if ($decoded -match "armSkuName eq 'Standard_D2as_v6'") {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items        = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.9999; unitOfMeasure = '1 Hour'; productName = 'Virtual Machines Dasv6 Series Windows'; skuName = 'D2as v6'; meterName = 'D2as v6' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.8888; unitOfMeasure = '1 Hour'; productName = 'Virtual Machines Dasv6 Series'; skuName = 'D2as v6 Spot'; meterName = 'D2as v6 Spot' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.2500; unitOfMeasure = '1 Hour'; productName = 'Virtual Machines Dasv6 Series'; skuName = 'D2as v6'; meterName = 'D2as v6' }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            if ($decoded -match 'E10 LRS') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 12.00; unitOfMeasure = '1/Month'; tierMinimumUnits = 0 })
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            $unit = if ($decoded -match 'P10 LRS|Private Zone|Protected Instance') { '1/Month' } elseif ($decoded -match 'Private Queries') { '1M' } elseif ($decoded -match 'Data Processed|Transfer Out|Data Emitted') { '1 GB' } else { '1 Hour' }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.1234; unitOfMeasure = $unit; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }

        # Precompute live estimate to get matching digest for Confirm-SpendGate
        $estLive = Invoke-BrownfieldLiveEgressProbe -Config $cfg -EstimateOnly -NowUtc $now -RepoRoot $script:RepoRoot
        # Live run computes its own live digest when -LivePricing succeeds; pass non-unattended Read-Host bypass OR match live digest:
        # First query live digest by failing fast? Even cleaner: verify live pricing via -PinnedContexts with Read-Host returning 'go batch lp01 $1.00'
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { [pscustomobject]@{ ResourceGroupName = 'rg-bf-net' } }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2as_v6'; Restrictions = @() })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMImage { [pscustomobject]@{ Version = '24.04.202612220' } }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { $null }

        $script:LpTag = $null
        $script:LpVmGone = $false
        $script:LpNicGone = $false
        $script:LpDiskGone = $false
        Mock -ModuleName FederalAvdDeploy Read-Host {
            if ($Prompt -match 'Approve spend') { return 'YES' }
            return 'go batch lp01 $1.00'
        }
        Mock -ModuleName FederalAvdDeploy New-AzNetworkInterface { $script:LpTag = $Tag; [pscustomobject]@{ Name = $Name } }
        Mock -ModuleName FederalAvdDeploy New-AzVM { [pscustomobject]@{ Name = $VM.Name } }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName FederalAvdDeploy Invoke-AzVMRunCommand {
            $targets = ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$Parameter['targetsB64']))) | ConvertFrom-Json
            $rows = foreach ($t in $targets) {
                [ordered]@{ host = [string]$t.host; port = [int]$t.port; dnsOk = $true; tcpOk = $true; tlsOk = $true; errorClass = 'none' }
            }
            $wrapped = "Enable succeeded: `n[stdout]`n$($rows | ConvertTo-Json -Compress)`n[stderr]`n`n"
            [pscustomobject]@{ Value = @([pscustomobject]@{ Message = $wrapped }) }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { if ($script:LpVmGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:LpTag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM { $script:LpVmGone = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { if ($script:LpNicGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:LpTag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface { $script:LpNicGone = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { if ($script:LpDiskGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:LpTag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzDisk { $script:LpDiskGone = $true }

        $lpRes = Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned -LivePricing `
            -OutputPath $outDir -HmacKeyDirectory $hmacDir -GoBatchRef 'go batch lp01 $1.00' `
            -NowUtc $now -HttpRequester $liveRequester -SleepFn { param($s) } -RepoRoot $script:RepoRoot

        $lpRes.ExitCode | Should -Be 0
        $lpRes.Verdict | Should -Be 'PARTIAL'
        $lpRes.WrittenCostEstimate['priceSource'] | Should -Be 'azure-retail-prices-live'
        $lpRes.WrittenCostEstimate['activeHourlyUsd'] | Should -Be 0.25D
        $lpRes.WrittenCostEstimate['standingMonthlyUsd'] | Should -Be 12.00D
        $lpRes.WrittenCostEstimate['retryBufferUsd'] | Should -Be 0.05D
        $lpRes.WrittenCostEstimate['totalCeilingUsd'] | Should -Be 0.32D
        @($script:SeenProbeUrls | Where-Object { [Uri]::UnescapeDataString($_) -match "armSkuName eq 'Standard_D2as_v6'" }).Count | Should -BeGreaterOrEqual 1

        $rawCpText = [System.IO.File]::ReadAllText((Join-Path $outDir 'deploy-checkpoint.json'))
        $rawCpText | Should -Not -Match '0\.050000000000000'
        $rawCpText | Should -Match '"retryBufferUsd": 0\.05'
    }

    It 'falls back to Standard_D2als_v6 and then Standard_D2as_v6 in centralus when Bv2 families have limit=0' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['location'] = 'centralus'
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $ctx = New-MockAzContext
        $pinned = @{ $script:SubId = $ctx }
        $now = [DateTimeOffset]::Parse('2026-12-28T04:00:00Z')
        $hmacDir = Join-Path $script:ProbeTemp 'hmac-dv6-fb'
        $outDir1 = Join-Path $script:ProbeTemp 'probe-dv6-fb1'
        $outDir2 = Join-Path $script:ProbeTemp 'probe-dv6-fb2'

        $estOnly = Invoke-BrownfieldLiveEgressProbe -Config $cfg -EstimateOnly -NowUtc $now -RepoRoot $script:RepoRoot
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { [pscustomobject]@{ ResourceGroupName = 'rg-bf-net' } }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2ats_v2'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_B2s_v2'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2als_v6'; Restrictions = @() },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2as_v6'; Restrictions = @() }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVMImage { [pscustomobject]@{ Version = '24.04.202612220' } }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { $null }

        $script:Dv6Tag = $null
        $script:Dv6VmGone = $false
        $script:Dv6NicGone = $false
        $script:Dv6DiskGone = $false
        Mock -ModuleName FederalAvdDeploy New-AzNetworkInterface { $script:Dv6Tag = $Tag; [pscustomobject]@{ Name = $Name } }
        Mock -ModuleName FederalAvdDeploy New-AzVM { [pscustomobject]@{ Name = $VM.Name } }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName FederalAvdDeploy Invoke-AzVMRunCommand {
            $targets = ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$Parameter['targetsB64']))) | ConvertFrom-Json
            $rows = foreach ($t in $targets) {
                [ordered]@{ host = [string]$t.host; port = [int]$t.port; dnsOk = $true; tcpOk = $true; tlsOk = $true; errorClass = 'none' }
            }
            [pscustomobject]@{ Value = @([pscustomobject]@{ Message = ($rows | ConvertTo-Json -Compress) }) }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { if ($script:Dv6VmGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:Dv6Tag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM { $script:Dv6VmGone = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { if ($script:Dv6NicGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:Dv6Tag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface { $script:Dv6NicGone = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { if ($script:Dv6DiskGone) { $null } else { [pscustomobject]@{ Name = $Name; Tags = $script:Dv6Tag } } }
        Mock -ModuleName FederalAvdDeploy Remove-AzDisk { $script:Dv6DiskGone = $true }

        # Case 1: Bv2 families limit=0, Dalsv6 & Dasv6 limit=10 -> selects Standard_D2als_v6
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBasv2Family'; LocalizedValue = 'Standard BASv2 Family vCPUs' }; CurrentValue = 0; Limit = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBsv2Family'; LocalizedValue = 'Standard BSv2 Family vCPUs' }; CurrentValue = 0; Limit = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDalsv6Family'; LocalizedValue = 'Standard Dalsv6 Family vCPUs' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDasv6Family'; LocalizedValue = 'Standard Dasv6 Family vCPUs' }; CurrentValue = 0; Limit = 10 }
            )
        }
        $res1 = Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned `
            -OutputPath $outDir1 -HmacKeyDirectory $hmacDir `
            -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch d01 $1.00' `
            -Unattended -NowUtc $now -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $res1.ExitCode | Should -Be 0
        $res1.SelectedSku | Should -Be 'Standard_D2als_v6'

        # Case 2: Bv2 and Dalsv6 families limit=0, Dasv6 limit=10 -> selects Standard_D2as_v6
        $script:Dv6VmGone = $false
        $script:Dv6NicGone = $false
        $script:Dv6DiskGone = $false
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBasv2Family'; LocalizedValue = 'Standard BASv2 Family vCPUs' }; CurrentValue = 0; Limit = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardBsv2Family'; LocalizedValue = 'Standard BSv2 Family vCPUs' }; CurrentValue = 0; Limit = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDalsv6Family'; LocalizedValue = 'Standard Dalsv6 Family vCPUs' }; CurrentValue = 0; Limit = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDasv6Family'; LocalizedValue = 'Standard Dasv6 Family vCPUs' }; CurrentValue = 0; Limit = 10 }
            )
        }
        $res2 = Invoke-BrownfieldLiveEgressProbe -Config $cfg -PinnedContexts $pinned `
            -OutputPath $outDir2 -HmacKeyDirectory $hmacDir `
            -ApproveEstimate 1 -ApproveEstimateDigest $estOnly.EstimateDigest -GoBatchRef 'go batch d02 $1.00' `
            -Unattended -NowUtc $now -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $res2.ExitCode | Should -Be 0
        $res2.SelectedSku | Should -Be 'Standard_D2as_v6'
    }

    It 'cleans up untagged OS disk within crash window and gates Invoke-FederalAvdTeardown probeOrphans with HMAC, 4 proofs, and isLab=false exemption' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['isLab'] = $false
        $cfg['keyVaultEnablePurgeProtection'] = $true
        $cfg['externalAttachEligible'] = $false
        $cfg['existingSubnetResourceId'] = $script:SubnetId
        $now = [DateTimeOffset]::Parse('2026-12-28T04:00:00Z')
        $probeRunId = 'probe-20261228040000-aabbccdd'
        $slug = (Get-Sha256Hex -Text $probeRunId).Substring(0, 10)

        $schedId = "/subscriptions/$($script:SubId)/resourceGroups/rg-bf-net/providers/Microsoft.DevTestLab/schedules/shutdown-computevm-avdops-prb-$slug"
        $vmId = "/subscriptions/$($script:SubId)/resourceGroups/rg-bf-net/providers/Microsoft.Compute/virtualMachines/avdops-prb-$slug"
        $nicId = "/subscriptions/$($script:SubId)/resourceGroups/rg-bf-net/providers/Microsoft.Network/networkInterfaces/avdops-prb-$slug-nic"
        $diskId = "/subscriptions/$($script:SubId)/resourceGroups/rg-bf-net/providers/Microsoft.Compute/disks/avdops-prb-$slug-osdisk"

        $hmacDir = Join-Path $script:ProbeTemp 'hmac-td'
        $tdDir = Join-Path $script:ProbeTemp 'probe-td'
        [void](New-HardenedDirectory -Path $tdDir)
        $cpPath = Join-Path $tdDir 'deploy-checkpoint.json'
        $est = Invoke-BrownfieldLiveEgressProbe -Config $cfg -EstimateOnly -NowUtc $now -RepoRoot $script:RepoRoot
        [void](New-ProbeOnlyDeployCheckpoint -Config $cfg -ProbeRunId $probeRunId -ProbeOrphans @($schedId, $vmId, $nicId, $diskId) `
            -WrittenCostEstimate $est.WrittenCostEstimate -CheckpointPath $cpPath -OutputPath $tdDir `
            -StartedAtUtc $now -HmacKeyDirectory $hmacDir -RepoRoot $script:RepoRoot)

        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        # 1. Tampered HMAC fails closed even on dry-run teardown when probeOrphans.Count > 0
        $badCpPath = Join-Path $tdDir 'bad-hmac-cp.json'
        $badCp = Read-DeployJsonSafe -Path $cpPath
        $badCp['checkpointHmac'] = ('0' * 64)
        [void](Write-AtomicHardenedFile -Path $badCpPath -Content ([System.Text.Json.JsonSerializer]::Serialize($badCp, [object])) -BaseDirectory $tdDir)
        {
            Invoke-FederalAvdTeardown -CheckpointPath $badCpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:RepoRoot
        } | Should -Throw '*HMAC*'

        # 2. Dry-run succeeds with 7.0 plan line
        $dry = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:RepoRoot
        $dry.DryRun | Should -BeTrue
        ($dry.Plan -join "`n") | Should -Match '7\.0 Remove 4 verified probeOrphans'

        # 3. Untagged OS disk OUTSIDE crash window (TimeCreated = +45m) is BLOCKED (ExitCode 2)
        $probeTags = @{ 'avdops-probe-run' = $probeRunId }
        $script:TdSchedDeleted = $false
        $script:TdVmDeleted = $false
        $script:TdNicDeleted = $false
        $script:TdDiskDeleted = $false
        $script:TdRgDeleted = $false
        $script:DiskTime = $now.AddMinutes(45)

        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            if ($ResourceId -eq $schedId -and -not $script:TdSchedDeleted) { return [pscustomobject]@{ ResourceId = $schedId; Tags = $probeTags } }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'DELETE' -and $Path -match [regex]::Escape($schedId)) { $script:TdSchedDeleted = $true }
            return [pscustomobject]@{ StatusCode = 200; Content = '' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { if (-not $script:TdVmDeleted) { [pscustomobject]@{ Name = "avdops-prb-$slug"; Tags = $probeTags } } else { $null } }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM { $script:TdVmDeleted = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { if (-not $script:TdNicDeleted) { [pscustomobject]@{ Name = "avdops-prb-$slug-nic"; Tags = $probeTags } } else { $null } }
        Mock -ModuleName FederalAvdDeploy Remove-AzNetworkInterface { $script:TdNicDeleted = $true }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk {
            if (-not $script:TdDiskDeleted) { [pscustomobject]@{ Name = "avdops-prb-$slug-osdisk"; Tags = $null; TimeCreated = $script:DiskTime } } else { $null }
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzDisk { $script:TdDiskDeleted = $true }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $script:TdRgDeleted = $true }

        $tdBlocked = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $tdBlocked.ExitCode | Should -Be 2
        $tdBlocked.UnexpectedResiduals | Should -Contain $diskId
        $script:TdDiskDeleted | Should -BeFalse
        $script:TdRgDeleted | Should -BeFalse

        # 4. Untagged OS disk INSIDE crash window (TimeCreated = +2m, VM deleted, exact name) succeeds even with isLab=$false!
        $script:DiskTime = $now.AddMinutes(2)
        $tdOk = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $tdOk.ExitCode | Should -Be 0
        $script:TdDiskDeleted | Should -BeTrue
        $script:TdRgDeleted | Should -BeFalse
        @((Read-DeployJsonSafe -Path $cpPath)['probeOrphans']).Count | Should -Be 0
    }
}

Describe '3. A7 Checkpoint-Scoped -Pause, -ResumePaused, Residual Burn & HMAC' {
    BeforeAll {
        $script:A7Temp = New-Wave2TempDir -Prefix 'avdops-a7-'
        $script:RgNet = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net"
        $script:RgHp = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-hp"
        $script:HpId = "$($script:RgHp)/providers/Microsoft.DesktopVirtualization/hostPools/hp-avdlab"
        $script:SpId = "$($script:RgHp)/providers/Microsoft.DesktopVirtualization/scalingPlans/sp-avdlab"
        $script:Vm0Id = "$($script:RgHp)/providers/Microsoft.Compute/virtualMachines/avdsh-0"
        $script:Vm1Id = "$($script:RgHp)/providers/Microsoft.Compute/virtualMachines/avdsh-1"
        $script:FwId = "$($script:RgNet)/providers/Microsoft.Network/azureFirewalls/azfw-lab"
        $script:VnetId = "$($script:RgNet)/providers/Microsoft.Network/virtualNetworks/vnet-avdlab"
        $script:DpPipId = "$($script:RgNet)/providers/Microsoft.Network/publicIPAddresses/pip-fw-dp"
        $script:MgmtPipId = "$($script:RgNet)/providers/Microsoft.Network/publicIPAddresses/pip-fw-mgmt"
    }
    AfterAll {
        if (Test-Path -LiteralPath $script:A7Temp) {
            Remove-Item -LiteralPath $script:A7Temp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'enforces bare -Resume fail-closed guard when isPaused=true or pausePhase is non-active' {
        $hmacDir = Join-Path $script:A7Temp 'hmac-resume-guard'
        foreach ($psCase in @(
            @{ isPaused = $true; pausePhase = 'paused'; pausedAtUtc = '2026-12-28T01:00:00Z' },
            @{ isPaused = $false; pausePhase = 'compute_deallocating'; pausedAtUtc = '2026-12-28T01:00:00Z' }
        )) {
            $dir = Join-Path $script:A7Temp ("rg-" + $psCase['pausePhase'])
            $cpPath = New-SignedCheckpointFile -OutDir $dir -HmacDir $hmacDir -CheckpointOverride @{ pausedState = $psCase }
            {
                Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                    -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:RepoRoot
            } | Should -Throw '*Run -ResumePaused -CheckpointFile*'
        }
    }

    It 'validates Test-DeployCheckpointHmac FixedTimeEquals across floats, missing key, and malformed/mismatched digests, plus Teardown -RequireHmac' {
        $hmacDir = Join-Path $script:A7Temp 'hmac-verify'
        $cpDir = Join-Path $script:A7Temp 'hmac-cp'
        $cpPath = New-SignedCheckpointFile -OutDir $cpDir -HmacDir $hmacDir -CheckpointOverride @{
            writtenCostEstimate = (Read-DeployJsonSafe -Path $script:ValidCheckpointFixture)['writtenCostEstimate']
        }
        $cpLoaded = Read-DeployJsonSafe -Path $cpPath

        # Round-trip including floating-point decimals (153.26, 0.206, 1.464, 0.5161, 25.0)
        (Test-DeployCheckpointHmac -CheckpointData $cpLoaded -HmacKeyDirectory $hmacDir) | Should -BeTrue

        # Missing key fails closed (-CreateKeyIfMissing:$false)
        $emptyKeyDir = Join-Path $script:A7Temp 'hmac-nokey'
        [void](New-HardenedDirectory -Path $emptyKeyDir)
        (Test-DeployCheckpointHmac -CheckpointData $cpLoaded -HmacKeyDirectory $emptyKeyDir) | Should -BeFalse
        { Test-DeployCheckpointHmac -CheckpointData $cpLoaded -HmacKeyDirectory $emptyKeyDir -ThrowOnFailure } | Should -Throw '*HMAC key is missing*'

        # Malformed hex & mismatched byte rejected
        $badHex = Read-DeployJsonSafe -Path $cpPath
        $badHex['checkpointHmac'] = 'ZZZZ'
        { Test-DeployCheckpointHmac -CheckpointData $badHex -HmacKeyDirectory $hmacDir -ThrowOnFailure } | Should -Throw '*malformed*'

        $tampered = Read-DeployJsonSafe -Path $cpPath
        $origH = [string]$tampered['checkpointHmac']
        $flipChar = if ($origH.EndsWith('0')) { '1' } else { '0' }
        $tampered['checkpointHmac'] = $origH.Substring(0, 63) + $flipChar
        (Test-DeployCheckpointHmac -CheckpointData $tampered -HmacKeyDirectory $hmacDir) | Should -BeFalse

        # Invoke-FederalAvdTeardown -RequireHmac fails closed on legacy unsigned fixture
        $unsignedDir = Join-Path $script:A7Temp 'unsigned-td'
        [void](New-HardenedDirectory -Path $unsignedDir)
        $unsignedCp = Join-Path $unsignedDir 'deploy-checkpoint.json'
        Copy-Item -LiteralPath $script:ValidCheckpointFixture -Destination $unsignedCp -Force
        {
            Invoke-FederalAvdTeardown -CheckpointPath $unsignedCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -RequireHmac -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:RepoRoot
        } | Should -Throw '*checkpointHmac is missing*'
    }

    It 'executes write-ahead -Pause and -ResumePaused: skips already-deallocated VM, restores scaling plans accurately, gates AllowNewSession on Start-AzVM, and recovers from partial pausePhase' {
        $hmacDir = Join-Path $script:A7Temp 'hmac-a7'
        $outDir = Join-Path $script:A7Temp 'a7-run'
        $now = [DateTimeOffset]::Parse('2026-12-28T05:00:00Z')
        $cpPath = New-SignedCheckpointFile -OutDir $outDir -HmacDir $hmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:HpId, $script:SpId, $script:Vm0Id, $script:Vm1Id)
            outputs              = @{
                hostPoolResourceId    = $script:HpId
                scalingPlanResourceId = $script:SpId
                hostResourceGroupId   = $script:RgHp
                vnetResourceId        = $script:VnetId
                virtualMachineNames   = @('avdsh-0', 'avdsh-1')
            }
        }

        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $script:RgHp; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') }) }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroupDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId; Tags = @{ 'avdops-lab-run' = 'lab-20261224-01' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdUserSession { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdSessionHost {
            @(
                [pscustomobject]@{ Name = 'hp-avdlab/avdsh-0'; Id = "$($script:HpId)/sessionHosts/avdsh-0"; AllowNewSession = $true; Status = 'Available' },
                [pscustomobject]@{ Name = 'hp-avdlab/avdsh-1'; Id = "$($script:HpId)/sessionHosts/avdsh-1"; AllowNewSession = $false; Status = 'Unavailable' }
            )
        }
        $script:SessionHostUpdates = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Update-AzWvdSessionHost { $script:SessionHostUpdates.Add("$Name`:$AllowNewSession") }

        # Two scaling plans: sp-enabled (true -> suspended -> restored true) and sp-disabled (false -> untouched -> restored false)
        $spDisabledId = "$($script:RgHp)/providers/Microsoft.DesktopVirtualization/scalingPlans/sp-disabled"
        $cpBefore = Read-DeployJsonSafe -Path $cpPath
        $cpBefore['taggedOwnedResources'] += $spDisabledId
        $cpBefore.Remove('checkpointHmac') | Out-Null
        $cpPath = New-SignedCheckpointFile -OutDir $outDir -HmacDir $hmacDir -CheckpointOverride @{
            taggedOwnedResources = $cpBefore['taggedOwnedResources']
            outputs              = $cpBefore['outputs']
        }

        $script:ScalingUpdates = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Get-AzWvdScalingPlan {
            $initEnabled = ($Name -eq 'sp-avdlab')
            [pscustomobject]@{
                Name              = $Name
                HostPoolReference = @([pscustomobject]@{ HostPoolArmPath = $script:HpId; ScalingPlanEnabled = $initEnabled })
            }
        }
        Mock -ModuleName FederalAvdDeploy Update-AzWvdScalingPlan {
            $script:ScalingUpdates.Add("$Name`:$([bool]$HostPoolReference[0].ScalingPlanEnabled)")
        }

        # avdsh-0 is running (stopped by -Pause), avdsh-1 is already deallocated (must be skipped & excluded from deallocatedVmResourceIds[])
        $script:VmState = @{ 'avdsh-0' = 'PowerState/running'; 'avdsh-1' = 'PowerState/deallocated' }
        $script:StoppedVms = [System.Collections.Generic.List[string]]::new()
        $script:StartedVms = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Get-AzVM {
            [pscustomobject]@{ Name = $Name; Statuses = @([pscustomobject]@{ Code = $script:VmState[$Name] }) }
        }
        Mock -ModuleName FederalAvdDeploy Stop-AzVM {
            $script:StoppedVms.Add($Name)
            $script:VmState[$Name] = 'PowerState/deallocated'
        }
        Mock -ModuleName FederalAvdDeploy Start-AzVM {
            $script:StartedVms.Add($Name)
            $script:VmState[$Name] = 'PowerState/running'
        }

        $pauseRes = Invoke-FederalAvdPause -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $pauseRes.ExitCode | Should -Be 0
        @($script:StoppedVms) | Should -Be @('avdsh-0')
        @($script:ScalingUpdates) | Should -Be @('sp-avdlab:False')
        @($script:SessionHostUpdates) | Should -Be @('avdsh-0:False')

        $pausedCp = Read-DeployJsonSafe -Path $cpPath
        (Test-DeployJsonSchema -Data $pausedCp -Schema (Get-DeployContract -RepoRoot $script:RepoRoot).CheckpointSchema).Valid | Should -BeTrue
        $pausedCp['pausedState']['isPaused'] | Should -BeTrue
        $pausedCp['pausedState']['pausePhase'] | Should -Be 'paused'
        @($pausedCp['pausedState']['deallocatedVmResourceIds']) | Should -Be @($script:Vm0Id)
        ($pausedCp['pausedState']['scalingPlanSnapshots'] | Where-Object { $_['scalingPlanResourceId'] -eq $script:SpId })['priorScalingPlanEnabled'] | Should -BeTrue
        ($pausedCp['pausedState']['scalingPlanSnapshots'] | Where-Object { $_['scalingPlanResourceId'] -eq $spDisabledId })['priorScalingPlanEnabled'] | Should -BeFalse

        # Idempotent second -Pause exits 0 without re-mutating
        $idempRes = Invoke-FederalAvdPause -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $idempRes.ExitCode | Should -Be 0
        $idempRes.AlreadyPaused | Should -BeTrue

        # Start-AzVM failure gates AllowNewSession=$true and keeps isPaused=$true + exit 1
        $script:SessionHostUpdates.Clear()
        $script:ScalingUpdates.Clear()
        $script:StartedVms.Clear()
        Mock -ModuleName FederalAvdDeploy Start-AzVM { throw 'CapacityAllocationFailure' }
        $failStartWarns = $null
        $failResume = Invoke-FederalAvdResumePaused -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot `
            -WarningVariable failStartWarns -WarningAction SilentlyContinue
        $failResume.ExitCode | Should -Be 1
        (Read-DeployJsonSafe -Path $cpPath)['pausedState']['isPaused'] | Should -BeTrue
        @($script:SessionHostUpdates) | Should -Not -Contain 'avdsh-0:True'
        (@($failStartWarns) -join "`n") | Should -Match 'Skipping AllowNewSession=True restore for ''avdsh-0'' because Start-AzVM failed'

        # Successful -ResumePaused starts ONLY avdsh-0 (never avdsh-1) and restores both Scaling Plans (True and False)
        $script:SessionHostUpdates.Clear()
        $script:ScalingUpdates.Clear()
        $script:StartedVms.Clear()
        Mock -ModuleName FederalAvdDeploy Start-AzVM {
            $script:StartedVms.Add($Name)
            $script:VmState[$Name] = 'PowerState/running'
        }
        $okResume = Invoke-FederalAvdResumePaused -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $okResume.ExitCode | Should -Be 0
        @($script:StartedVms) | Should -Be @('avdsh-0')
        @($script:SessionHostUpdates) | Should -Contain 'avdsh-0:True'
        @($script:SessionHostUpdates) | Should -Contain 'avdsh-1:False'
        @($script:ScalingUpdates) | Should -Contain 'sp-avdlab:True'
        @($script:ScalingUpdates) | Should -Contain 'sp-disabled:False'
        $activeCp = Read-DeployJsonSafe -Path $cpPath
        $activeCp['pausedState']['isPaused'] | Should -BeFalse
        $activeCp['pausedState']['pausePhase'] | Should -Be 'active'

        # Crash recovery from partial pausePhase + Partial-Pause Still-Running Report on mid-flight error
        $partialDir = Join-Path $script:A7Temp 'a7-partial'
        $partialCpPath = New-SignedCheckpointFile -OutDir $partialDir -HmacDir $hmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:HpId, $script:Vm0Id, $script:Vm1Id)
            outputs              = @{ hostPoolResourceId = $script:HpId; hostResourceGroupId = $script:RgHp; vnetResourceId = $script:VnetId }
        }
        $script:VmState = @{ 'avdsh-0' = 'PowerState/running'; 'avdsh-1' = 'PowerState/running' }
        Mock -ModuleName FederalAvdDeploy Stop-AzVM {
            if ($Name -eq 'avdsh-1') { throw 'Simulated mid-flight VM stop failure' }
            $script:VmState[$Name] = 'PowerState/deallocated'
        }
        $partialWarns = $null
        $threwPartial = $false
        try {
            [void](Invoke-FederalAvdPause -CheckpointPath $partialCpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot `
                -WarningVariable partialWarns -WarningAction SilentlyContinue)
        }
        catch {
            $threwPartial = $true
        }
        $threwPartial | Should -BeTrue
        (@($partialWarns) -join "`n") | Should -Match 'PARTIAL-PAUSE STILL-RUNNING REPORT'
        $midCp = Read-DeployJsonSafe -Path $partialCpPath
        $midCp['pausedState']['isPaused'] | Should -BeFalse
        $midCp['pausedState']['pausePhase'] | Should -Be 'compute_deallocating'
        @($midCp['pausedState']['deallocatedVmResourceIds']) | Should -Be @($script:Vm0Id)
        @($midCp['pausedState']['pendingVmResourceIds']) | Should -Be @($script:Vm1Id)

        # ResumePaused recovers directly from partial pausePhase='compute_deallocating'
        # Simulate avdsh-1 finishing deallocation server-side before client crash updated the checkpoint
        $script:VmState['avdsh-1'] = 'PowerState/deallocated'
        $script:StartedVms.Clear()
        $recRes = Invoke-FederalAvdResumePaused -CheckpointPath $partialCpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $recRes.ExitCode | Should -Be 0
        @($script:StartedVms) | Should -Contain 'avdsh-0'
        @($script:StartedVms) | Should -Contain 'avdsh-1'
    }

    It 'handles Firewall Basic/Standard/Premium Allocate overloads, already_deallocated, Policy->BasePolicy DNAT, external peering, Secured Hub, capacity-restricted regions, and IP drift' {
        $hmacDir = Join-Path $script:A7Temp 'hmac-fw'
        $now = [DateTimeOffset]::Parse('2026-12-28T06:00:00Z')
        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        $newMockFw = {
            param([string]$Tier, [string]$Loc, [string]$VhubId, [bool]$HasIpConfigs, [bool]$HasMgmt, [bool]$HasDp, [string]$PolId, [string]$PrivIp = '10.10.0.4')
            $fw = [pscustomobject]@{
                Name                      = 'azfw-lab'
                Location                  = $Loc
                Sku                       = [pscustomobject]@{ Tier = $Tier }
                VirtualHub                = if ($VhubId) { [pscustomobject]@{ Id = $VhubId } } else { $null }
                IpConfigurations          = if ($HasIpConfigs -and $HasDp) { @([pscustomobject]@{ Subnet = [pscustomobject]@{ Id = "$($script:VnetId)/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $script:DpPipId }; PrivateIPAddress = $PrivIp }) } elseif ($HasIpConfigs) { @([pscustomobject]@{ Subnet = [pscustomobject]@{ Id = "$($script:VnetId)/subnets/AzureFirewallSubnet" }; PublicIPAddress = $null; PrivateIPAddress = $PrivIp }) } else { @() }
                HubIPAddresses            = if ($VhubId -and $HasIpConfigs) { [pscustomobject]@{ PublicIPs = [pscustomobject]@{ Count = 1 }; PrivateIPAddress = $PrivIp } } else { $null }
                ManagementIpConfiguration = if ($HasIpConfigs -and $HasMgmt) { [pscustomobject]@{ PublicIPAddress = [pscustomobject]@{ Id = $script:MgmtPipId } } } else { $null }
                FirewallPolicy            = if ($PolId) { [pscustomobject]@{ Id = $PolId } } else { $null }
                NatRuleCollections        = @()
                DeallocatedCalled         = $false
                AllocateCalls             = [System.Collections.Generic.List[object]]::new()
            }
            $fw | Add-Member -MemberType ScriptMethod -Name 'Deallocate' -Value {
                $this.DeallocatedCalled = $true
                $this.IpConfigurations = @()
                $this.HubIPAddresses = $null
            }
            $fw | Add-Member -MemberType ScriptMethod -Name 'Allocate' -Value {
                param($a, $b, $c)
                $this.AllocateCalls.Add([pscustomobject]@{ ArgCount = $PSBoundParameters.Count + $args.Count; A = $a; B = $b; C = $c })
                if ($a -is [string]) {
                    $this.HubIPAddresses = [pscustomobject]@{ PublicIPs = [pscustomobject]@{ Count = 1 }; PrivateIPAddress = '10.10.0.9' }
                }
                else {
                    $this.IpConfigurations = @([pscustomobject]@{ PrivateIPAddress = '10.10.0.9' })
                }
            }
            return $fw
        }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $script:RgNet; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') }) }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroupDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId; Tags = @{ 'avdops-lab-run' = 'lab-20261224-01' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork { [pscustomobject]@{ Name = $Name; Id = $script:VnetId } }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { [pscustomobject]@{ Name = $Name; Id = "/subscriptions/$($script:SubId)/resourceGroups/$ResourceGroupName/providers/Microsoft.Network/publicIPAddresses/$Name" } }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetworkPeering { @() }

        # 1. Basic (VNet+Mgmt, no Dataplane PIP -> 3-arg with $null) & Standard/Premium (VNet+Dp+Mgmt -> 3-arg; VNet+Dp -> 2-arg) + private IP drift warning
        foreach ($ovCase in @(
            @{ Name = 'BasicMgmt'; Tier = 'Basic'; HasMgmt = $true; HasDp = $false; ExpectBNull = $true; ExpectCNotNull = $true },
            @{ Name = 'StdDpMgmt'; Tier = 'Standard'; HasMgmt = $true; HasDp = $true; ExpectBNull = $false; ExpectCNotNull = $true },
            @{ Name = 'PremDpOnly'; Tier = 'Premium'; HasMgmt = $false; HasDp = $true; ExpectBNull = $false; ExpectCNotNull = $false }
        )) {
            $dir = Join-Path $script:A7Temp ("fw-" + $ovCase.Name)
            $cpPath = New-SignedCheckpointFile -OutDir $dir -HmacDir $hmacDir -CheckpointOverride @{
                taggedOwnedResources = @($script:FwId, $script:VnetId)
                outputs              = @{ vnetResourceId = $script:VnetId }
            }
            $script:CurFw = & $newMockFw $ovCase.Tier 'eastus2' '' $true $ovCase.HasMgmt $ovCase.HasDp '' '10.10.0.4'
            Mock -ModuleName FederalAvdDeploy Get-AzFirewall { return $script:CurFw }
            Mock -ModuleName FederalAvdDeploy Set-AzFirewall { return $AzureFirewall }

            $pRes = Invoke-FederalAvdPause -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
            $pRes.ExitCode | Should -Be 0
            $script:CurFw.DeallocatedCalled | Should -BeTrue

            $driftWarns = $null
            $rRes = Invoke-FederalAvdResumePaused -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot `
                -WarningVariable driftWarns -WarningAction SilentlyContinue
            $rRes.ExitCode | Should -Be 0
            $script:CurFw.AllocateCalls.Count | Should -Be 1
            $call = $script:CurFw.AllocateCalls[0]
            if ($ovCase.ExpectBNull) { ($null -eq $call.B) | Should -BeTrue } else { @($call.B).Count | Should -Be 1 }
            if ($ovCase.ExpectCNotNull) { ($null -ne $call.C) | Should -BeTrue } else { ($null -eq $call.C) | Should -BeTrue }
            (@($driftWarns) -join "`n") | Should -Match 'HIGH-SEVERITY DRIFT WARNING.*10\.10\.0\.4 to 10\.10\.0\.9'
        }

        # 2. Secured Hub 1-arg Allocate($vhubId) via crash/interactive path
        $vhubId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Network/virtualHubs/vhub-1"
        $vhDir = Join-Path $script:A7Temp 'fw-vhub'
        $vhCpPath = New-SignedCheckpointFile -OutDir $vhDir -HmacDir $hmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:FwId)
            outputs              = @{ vnetResourceId = $script:VnetId }
            pausedState          = @{
                isPaused          = $true
                pausePhase        = 'paused'
                pausedAtUtc       = '2026-12-28T05:30:00Z'
                firewallSnapshots = @(@{
                    firewallResourceId = $script:FwId
                    skuTier            = 'Standard'
                    isSecuredHub       = $true
                    virtualHubId       = $vhubId
                    priorPrivateIp     = '10.10.0.4'
                    wasDeallocated     = $true
                })
            }
        }
        $script:CurFw = & $newMockFw 'Standard' 'eastus2' $vhubId $false $false $false '' '10.10.0.4'
        Mock -ModuleName FederalAvdDeploy Get-AzFirewall { return $script:CurFw }
        Mock -ModuleName FederalAvdDeploy Set-AzFirewall { return $AzureFirewall }
        $vhRes = Invoke-FederalAvdResumePaused -CheckpointPath $vhCpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -SleepFn { param($s) } -RepoRoot $script:RepoRoot
        $vhRes.ExitCode | Should -Be 0
        $script:CurFw.AllocateCalls[0].A | Should -Be $vhubId

        # 3. Skip guards: already_deallocated, FirewallPolicy -> BasePolicy.Id DNAT, external_peering, secured_hub_external_routing, capacity_restricted_region
        $polChildId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Network/firewallPolicies/pol-child"
        $polParentId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Network/firewallPolicies/pol-parent"

        # 3a. already_deallocated
        $adDir = Join-Path $script:A7Temp 'fw-already-dealloc'
        $adCp = New-SignedCheckpointFile -OutDir $adDir -HmacDir $hmacDir -CheckpointOverride @{ taggedOwnedResources = @($script:FwId); outputs = @{ vnetResourceId = $script:VnetId } }
        $script:CurFw = & $newMockFw 'Standard' 'eastus2' '' $false $false $false ''
        Mock -ModuleName FederalAvdDeploy Get-AzFirewall { return $script:CurFw }
        [void](Invoke-FederalAvdPause -CheckpointPath $adCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot)
        (Read-DeployJsonSafe -Path $adCp)['pausedState']['firewallSnapshots'][0]['firewallSkipReason'] | Should -Be 'already_deallocated'
        [void](Invoke-FederalAvdResumePaused -CheckpointPath $adCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot)
        $script:CurFw.AllocateCalls.Count | Should -Be 0

        # 3b. FirewallPolicy -> BasePolicy.Id DNAT private IP
        $dnatDir = Join-Path $script:A7Temp 'fw-dnat-pol'
        $dnatCp = New-SignedCheckpointFile -OutDir $dnatDir -HmacDir $hmacDir -CheckpointOverride @{ taggedOwnedResources = @($script:FwId, $script:VnetId); outputs = @{ vnetResourceId = $script:VnetId } }
        $script:CurFw = & $newMockFw 'Standard' 'eastus2' '' $true $true $true $polChildId
        Mock -ModuleName FederalAvdDeploy Get-AzFirewall { return $script:CurFw }
        Mock -ModuleName FederalAvdDeploy Get-AzFirewallPolicy {
            if ($Name -eq 'pol-child') {
                return [pscustomobject]@{ Name = 'pol-child'; BasePolicy = [pscustomobject]@{ Id = $polParentId }; RuleCollectionGroups = @() }
            }
            return [pscustomobject]@{
                Name                 = 'pol-parent'
                BasePolicy           = [pscustomobject]@{ Id = $polChildId } # intentional cycle test!
                RuleCollectionGroups = @([pscustomobject]@{
                    RuleCollections = @([pscustomobject]@{
                        RuleCollectionType = 'FirewallPolicyNatRuleCollection'
                        Rules              = @([pscustomobject]@{ Name = 'dnat1'; TranslatedAddress = '10.20.1.5' })
                    })
                })
            }
        }
        [void](Invoke-FederalAvdPause -CheckpointPath $dnatCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot)
        (Read-DeployJsonSafe -Path $dnatCp)['pausedState']['firewallSnapshots'][0]['firewallSkipReason'] | Should -Be 'dnat_private_ip'

        # 3c. external_peering, secured_hub_external_routing, capacity_restricted_region
        $extPeerDir = Join-Path $script:A7Temp 'fw-extpeer'
        $extPeerCp = New-SignedCheckpointFile -OutDir $extPeerDir -HmacDir $hmacDir -CheckpointOverride @{ taggedOwnedResources = @($script:FwId, $script:VnetId); outputs = @{ vnetResourceId = $script:VnetId } }
        $script:CurFw = & $newMockFw 'Standard' 'eastus2' '' $true $true $true ''
        Mock -ModuleName FederalAvdDeploy Get-AzFirewall { return $script:CurFw }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetworkPeering {
            @([pscustomobject]@{ RemoteVirtualNetwork = [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/resourceGroups/rg-external/providers/Microsoft.Network/virtualNetworks/vnet-external" } })
        }
        [void](Invoke-FederalAvdPause -CheckpointPath $extPeerCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot)
        (Read-DeployJsonSafe -Path $extPeerCp)['pausedState']['firewallSnapshots'][0]['firewallSkipReason'] | Should -Be 'external_peering'

        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetworkPeering { @() }
        $secHubDir = Join-Path $script:A7Temp 'fw-sechub-skip'
        $secHubCp = New-SignedCheckpointFile -OutDir $secHubDir -HmacDir $hmacDir -CheckpointOverride @{ taggedOwnedResources = @($script:FwId); outputs = @{ vnetResourceId = $script:VnetId } }
        $script:CurFw = & $newMockFw 'Standard' 'eastus2' $vhubId $true $false $false ''
        [void](Invoke-FederalAvdPause -CheckpointPath $secHubCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot)
        (Read-DeployJsonSafe -Path $secHubCp)['pausedState']['firewallSnapshots'][0]['firewallSkipReason'] | Should -Be 'secured_hub_external_routing'

        $capFwDir = Join-Path $script:A7Temp 'fw-capregion'
        $capFwCp = New-SignedCheckpointFile -OutDir $capFwDir -HmacDir $hmacDir -CheckpointOverride @{ taggedOwnedResources = @($script:FwId, $script:VnetId); outputs = @{ vnetResourceId = $script:VnetId } }
        $script:CurFw = & $newMockFw 'Standard' 'westindia' '' $true $true $true ''
        [void](Invoke-FederalAvdPause -CheckpointPath $capFwCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot)
        (Read-DeployJsonSafe -Path $capFwCp)['pausedState']['firewallSnapshots'][0]['firewallSkipReason'] | Should -Be 'capacity_restricted_region'
    }

    It 'computes Get-DeployResidualBurnReport with 744/31 divisors, 14 meter classes, ANF 128 MiB/s baseline, Firewall + PIPs, and lower-bound unknownMeters' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'automated'
        $cfg['keyManagementDisks'] = 'CustomerManagedHSM'
        $cfg['storageBackend'] = 'anf'
        $cfg['enableMonitoring'] = $true
        $cfg['deployDDoSNetworkProtection'] = $true
        $cfg['virtualNetworkGatewayOnHub'] = $true
        $cfg['usageAssumptions'] = @{
            anfCapacityPoolTiB         = 4
            anfFlexibleThroughputMiBps = 200
            bastionCount               = 1
            privateDnsZoneCount        = 2
            recoveryServicesVaultCount = 1
            backupVaultCount           = 1
            erGatewayCount             = 1
        }
        $prices = Get-DeployPrices -Config $cfg -NowUtc ([DateTimeOffset]::Parse('2026-12-28T06:00:00Z')) -RepoRoot $script:RepoRoot
        $fwSnaps = @(
            @{
                firewallResourceId     = $script:FwId
                skuTier                = 'Standard'
                isSecuredHub           = $false
                publicIpResourceIds    = @($script:DpPipId)
                managementIpResourceId = $script:MgmtPipId
                wasDeallocated         = $false
            }
        )
        $rep = Get-DeployResidualBurnReport -Config $cfg -PriceData $prices -FirewallSnapshots $fwSnaps -RepoRoot $script:RepoRoot
        $sum = $rep.Summary

        $keys = @($rep.Lines | ForEach-Object { $_['meterKey'] })
        foreach ($expectedMk in @(
            'disk:P10_LRS', 'anf:capacityPoolTiB', 'anf:flexibleThroughput',
            'natGateway:Standard', 'privateEndpoint:Standard', 'publicIp:Static',
            'firewall:Standard', 'ddos:NetworkProtection', 'recoveryServicesVault:Base',
            'backupVault:Base', 'vpnGateway:VpnGw1', 'erGateway:Standard',
            'privateDnsZone:Zone', 'managedHsm:StandardB1', 'bastion:Standard',
            'logAnalytics:PerGB2018'
        )) {
            $keys | Should -Contain $expectedMk
        }

        # ANF 128 MiB/s complimentary baseline: 200 - 128 = 72
        ($rep.Lines | Where-Object { $_['meterKey'] -eq 'anf:flexibleThroughput' })['qty'] | Should -Be 72
        $sum['anfCapacityPoolWarning'] | Should -BeTrue

        # Firewall (1) + Management PIP (1) + Dataplane PIP (1) + NAT GW PIP (1) = 3 publicIp:Static
        ($rep.Lines | Where-Object { $_['meterKey'] -eq 'publicIp:Static' })['qty'] | Should -Be 3

        # 744 / 31 divisors & lower-bound disclosure (managedHsm:StandardB1 is unavailable in snapshot unless ceiling set)
        $sum['isLowerBound'] | Should -BeTrue
        $sum['unknownMeters'] | Should -Contain 'managedHsm:StandardB1'
        $sum['excludedVariableMeters'] | Should -Contain 'firewall:CapacityUnits'
        $sum['excludedVariableMeters'] | Should -Contain 'natGateway:DataProcessed'
        [math]::Abs([double]$sum['dailyUsd'] - ([double]$sum['hourlyUsd'] * 24.0)) | Should -BeLessThan 0.01

        # Verify ANF <= 128 MiB/s yields 0 billable throughput (omitted from Lines)
        $cfg['usageAssumptions']['anfFlexibleThroughputMiBps'] = 100
        $repZeroAnf = Get-DeployResidualBurnReport -Config $cfg -PriceData $prices -RepoRoot $script:RepoRoot
        @($repZeroAnf.Lines | ForEach-Object { $_['meterKey'] }) | Should -Not -Contain 'anf:flexibleThroughput'
    }

    It 'enforces -Unattended TenantId/ApprovedSubscriptions, exit codes 1/3, -ForceRationale rune validation, and git-tree checkpoint refusal' {
        $hmacDir = Join-Path $script:A7Temp 'hmac-cli-guards'
        $outDir = Join-Path $script:A7Temp 'a7-cli-guards'
        $now = [DateTimeOffset]::Parse('2026-12-28T07:00:00Z')
        $ctx = New-MockAzContext

        Mock -ModuleName FederalAvdDeploy Test-RequiredAzCommands { [pscustomobject]@{ Ok = $true; MissingModules = @(); MissingCommands = @(); ModuleVersions = @{ 'Az.Accounts' = '3.0.0' } } }
        Mock -ModuleName FederalAvdDeploy Initialize-DeployAzContext { $ctx }

        # 1. Unattended missing/mismatched -TenantId or -ApprovedSubscriptions fails (exit 1)
        $cpLab = New-SignedCheckpointFile -OutDir $outDir -HmacDir $hmacDir -IsLab:$true -TeardownDeadlineUtc '2027-01-15T00:00:00Z'
        $eMiss = $null
        (Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $cpLab -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -RepoRoot $script:RepoRoot -ErrorVariable eMiss -ErrorAction SilentlyContinue) | Should -Be 1
        ($eMiss -join "`n") | Should -Match 'requires explicit -TenantId and -ApprovedSubscriptions'

        # 2. Non-lab unattended -Pause -> ExitCode 1; overdue lab unattended -Pause -> ExitCode 3
        $nonLabDir = Join-Path $script:A7Temp 'a7-nonlab'
        $cpNonLab = New-SignedCheckpointFile -OutDir $nonLabDir -HmacDir $hmacDir -IsLab:$false -TeardownDeadlineUtc '2027-01-15T00:00:00Z'
        (Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $cpNonLab -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -RepoRoot $script:RepoRoot) | Should -Be 1

        $overdueDir = Join-Path $script:A7Temp 'a7-overdue'
        $cpOverdue = New-SignedCheckpointFile -OutDir $overdueDir -HmacDir $hmacDir -IsLab:$true -TeardownDeadlineUtc '2026-12-27T00:00:00Z'
        (Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $cpOverdue -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -RepoRoot $script:RepoRoot) | Should -Be 3

        # 3. -Force / -ForceRationale rune validation & unattended active session refusal
        foreach ($badRat in @('', 'short', ('x' * 501), "bad`u{202E}bidi", "bad`e[31mansi")) {
            $eRat = $null
            (Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $cpLab -Force -ForceRationale $badRat -HmacKeyDirectory $hmacDir -NowUtc $now -RepoRoot $script:RepoRoot -ErrorVariable eRat -ErrorAction SilentlyContinue) | Should -Be 1
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $script:RgHp; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') }) }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroupDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId; Tags = @{ 'avdops-lab-run' = 'lab-20261224-01' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdUserSession { @([pscustomobject]@{ Name = 's1' }) }
        $eActive = $null
        (Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $cpLab -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Force -ForceRationale 'Urgent maintenance drain required' -Unattended -HmacKeyDirectory $hmacDir -NowUtc $now -RepoRoot $script:RepoRoot -ErrorVariable eActive -ErrorAction SilentlyContinue) | Should -Be 1

        # 4. Git-tree checkpoint refusal even with -AllowInRepo (both Save-DeployCheckpoint and Invoke-BrownfieldLiveEgressProbe)
        $inRepoCp = Join-Path $script:RepoRoot 'tests/deploy/.tmp-never-written-cp.json'
        InModuleScope FederalAvdDeploy -Parameters @{ InRepoCp = $inRepoCp; OutInRepo = (Join-Path $script:RepoRoot 'tests/deploy') } {
            {
                Save-DeployCheckpoint -CheckpointPath $InRepoCp -CheckpointData @{ resolvedConfig = @{ a = 1 }; estimateDigest = ('a' * 64) } -OutputPath $OutInRepo
            } | Should -Throw '*inside a git working tree*'
        }
    }

    It 'propagates -HmacKeyDirectory from -ConfigFile through Invoke-FederalAvdStage into -Pause, and handles Gate 2 Burn/Firewall/KeepFirewall/ForceRationale/PSObject regressions' {
        $customHmacDir = Join-Path $script:A7Temp 'custom-hmac-crossmode'
        $now = [DateTimeOffset]::Parse('2026-12-28T07:30:00Z')
        $ctx = New-MockAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        # 1. Cross-mode -ConfigFile ... -HmacKeyDirectory -> Invoke-FederalAvdStage -> -Pause -HmacKeyDirectory
        $fedBase = Join-Path $script:A7Temp 'fed-crossmode'
        $fedDir = Join-Path $fedBase 'FederalAVD'
        $mockRoot = Join-Path $fedBase 'avdops-mirror'
        [void][System.IO.Directory]::CreateDirectory((Join-Path $mockRoot 'site/deploy'))
        [void][System.IO.Directory]::CreateDirectory((Join-Path $mockRoot 'scripts/deploy'))
        foreach ($rel in @(
            'deployments/networking/networking.json',
            'deployments/sharedServices/sharedServices.json',
            'deployments/hostpoolPoc/hostpoolPoc.json',
            'deployments/hostpools/hostpool.json',
            'deployments/automatedHostPools/automatedHostPool.json'
        )) {
            $dst = Join-Path $fedDir $rel
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $dst))
            Copy-Item -LiteralPath (Join-Path $script:RepoRoot (Join-Path 'tests/fixtures/federalavd-snapshot' $rel)) -Destination $dst -Force
        }
        $probeSource = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'scripts/deploy/probe-contract.json') -PathType Leaf) {
            Join-Path $script:RepoRoot 'scripts/deploy/probe-contract.json'
        }
        else {
            Join-Path $script:RepoRoot 'contracts/deploy/probe-contract.json'
        }
        Copy-Item -LiteralPath $probeSource -Destination (Join-Path $mockRoot 'scripts/deploy/probe-contract.json') -Force

        $nullDev = if ($IsWindows) { 'NUL' } else { '/dev/null' }
        $prevNoSys = $env:GIT_CONFIG_NOSYSTEM; $prevGlob = $env:GIT_CONFIG_GLOBAL; $prevPrompt = $env:GIT_TERMINAL_PROMPT
        try {
            $env:GIT_CONFIG_NOSYSTEM = '1'; $env:GIT_CONFIG_GLOBAL = $nullDev; $env:GIT_TERMINAL_PROMPT = '0'
            & git -C $fedDir init -q | Out-Null
            & git -C $fedDir config user.name 'avdops-test'
            & git -C $fedDir config user.email 'test@example.com'
            & git -C $fedDir remote add origin 'https://github.com/Azure/FederalAVD'
            & git -C $fedDir add -A
            & git -C $fedDir commit -q -m 'init'
            $sha = ([string](& git -C $fedDir rev-parse HEAD)).Trim().ToLowerInvariant()
        }
        finally {
            $env:GIT_CONFIG_NOSYSTEM = $prevNoSys; $env:GIT_CONFIG_GLOBAL = $prevGlob; $env:GIT_TERMINAL_PROMPT = $prevPrompt
        }

        $sourceDeployDir = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) {
            Join-Path $script:RepoRoot 'site/deploy'
        }
        else {
            Join-Path $script:RepoRoot 'contracts/deploy'
        }
        foreach ($fn in @('deploy-contract.json', 'deploy-config.schema.json', 'deploy-checkpoint.schema.json', 'federalavd-handoff.schema.json', 'federalavd-schema-snapshot.json', 'retail-prices.snapshot.json')) {
            $raw = [System.IO.File]::ReadAllText((Join-Path $sourceDeployDir $fn), [System.Text.UTF8Encoding]::new($false))
            if ($fn -eq 'deploy-contract.json') {
                $o = $raw | ConvertFrom-Json -AsHashtable; $o['pinnedSha40'] = $sha; $raw = $o | ConvertTo-Json -Depth 12
            }
            elseif ($fn -eq 'federalavd-schema-snapshot.json') {
                $o = $raw | ConvertFrom-Json -AsHashtable; $o['ref'] = $sha; $raw = $o | ConvertTo-Json -Depth 12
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

        $cmCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cmCfg['federalAvdRef'] = $sha
        $cmCfg['path'] = 'poc'
        $cmCfg['deployNetworking'] = $false
        $cmCfg['deploySharedServices'] = $false
        $cmCfg['deployFSLogixStorage'] = $false
        $cmCfg['enableMonitoring'] = $false
        $cmCfg['teardownDeadlineUtc'] = $now.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cmCfgFile = Join-Path $fedBase 'cm-cfg.json'
        [System.IO.File]::WriteAllText($cmCfgFile, ($cmCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $cmOutDir = Join-Path $fedBase 'cm-out'
        $cmEst = Get-DeployCostEstimate -Config $cmCfg -PriceData (Get-DeployPrices -Config $cmCfg -RepoRoot $mockRoot) -GoBatchRef 'go batch cm01 $300.00' -RepoRoot $mockRoot

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        Mock -ModuleName FederalAvdDeploy Test-RequiredAzCommands { [pscustomobject]@{ Ok = $true; MissingModules = @(); MissingCommands = @(); ModuleVersions = @{ 'Az.Accounts' = '3.0.0' } } }
        Mock -ModuleName FederalAvdDeploy Disable-AzContextAutosave { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Set-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Initialize-DeployAzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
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
                    hostPoolResourceId  = @{ Value = $script:HpId }
                    hostResourceGroupId = @{ Value = $script:RgHp }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $script:RgHp; Timestamp = $now }) }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroupDeploymentOperation { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId; Tags = @{ 'avdops-lab-run' = [string]$cmCfg['labRunId'] } } }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdUserSession { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdSessionHost { @() }

        $cfgExit = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cmCfgFile -FederalAvdPath $fedDir `
            -ApprovedKeyVaults @('kv-lab-01') -OutputPath $cmOutDir -Unattended -UseKeyVaultLookup `
            -ApproveEstimate 300 -ApproveEstimateDigest $cmEst.EstimateDigest -GoBatchRef 'go batch cm01 $300.00' `
            -HmacKeyDirectory $customHmacDir -NowUtc $now -RepoRoot $mockRoot
        $cfgExit | Should -Be 0
        Test-Path -LiteralPath (Join-Path $customHmacDir 'checkpoint-hmac.key') | Should -BeTrue
        $cmCpPath = Join-Path $cmOutDir 'deploy-checkpoint.json'
        $cmCpLoaded = Read-DeployJsonSafe -Path $cmCpPath
        (Test-DeployCheckpointHmac -CheckpointData $cmCpLoaded -HmacKeyDirectory $customHmacDir) | Should -BeTrue

        $pauseCrossExit = Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $cmCpPath `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
            -HmacKeyDirectory $customHmacDir -NowUtc $now -RepoRoot $mockRoot
        $pauseCrossExit | Should -Be 0

        # 2. Get-DeployResidualBurnReport with -LivePricing-shaped Items (omitting firewall:Standard) falls back to retail-prices.snapshot.json
        $liveItemsOnly = [pscustomobject]@{
            UsedLive = $true
            Items    = @{
                'disk:P10_LRS'             = @{ meterKey = 'disk:P10_LRS'; unit = '1/Month'; retailPrice = 17.92D }
                'natGateway:Standard'      = @{ meterKey = 'natGateway:Standard'; unit = '1 Hour'; retailPrice = 0.045D }
                'privateEndpoint:Standard' = @{ meterKey = 'privateEndpoint:Standard'; unit = '1 Hour'; retailPrice = 0.01D }
                'publicIp:Static'          = @{ meterKey = 'publicIp:Static'; unit = '1 Hour'; retailPrice = 0.006D }
            }
        }
        $burnCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $burnCfg['deployFSLogixStorage'] = $false
        $burnCfg['enableMonitoring'] = $false
        $burnRes = Get-DeployResidualBurnReport -Config $burnCfg -PriceData $liveItemsOnly -FirewallSnapshots @(
            @{ firewallResourceId = $script:FwId; skuTier = 'Standard'; isSecuredHub = $false; publicIpResourceIds = @($script:DpPipId); managementIpResourceId = $script:MgmtPipId; wasDeallocated = $false }
        ) -RepoRoot $script:RepoRoot
        $burnRes.Summary['isLowerBound'] | Should -BeFalse
        @($burnRes.Summary['unknownMeters']).Count | Should -Be 0
        ($burnRes.Lines | Where-Object { $_['meterKey'] -eq 'firewall:Standard' })['status'] | Should -Be 'priced'
        ($burnRes.Lines | Where-Object { $_['meterKey'] -eq 'firewall:Standard' })['monthlyUsd'] | Should -Be 930.00D

        # 3. Crash-retry Firewall state preservation (wasDeallocated=$true NOT overwritten by already_deallocated), KeepFirewall on Secured Hub without Read-Host, and finally Partial-Pause report with Firewall
        $vhubId = "/subscriptions/$($script:SubId)/resourceGroups/rg-avdlab-net/providers/Microsoft.Network/virtualHubs/vhub-1"
        $retryFwDir = Join-Path $script:A7Temp 'fw-crash-retry'
        $retryFwCp = New-SignedCheckpointFile -OutDir $retryFwDir -HmacDir $customHmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:FwId, $script:VnetId)
            outputs              = @{ vnetResourceId = $script:VnetId }
            pausedState          = @{
                isPaused          = $false
                pausePhase        = 'firewall_deallocating'
                pausedAtUtc       = '2026-12-28T07:00:00Z'
                firewallSnapshots = @(@{
                    firewallResourceId     = $script:FwId
                    skuTier                = 'Standard'
                    isSecuredHub           = $false
                    vnetResourceId         = $script:VnetId
                    publicIpResourceIds    = @($script:DpPipId)
                    managementIpResourceId = $script:MgmtPipId
                    priorPrivateIp         = '10.10.0.4'
                    pendingDeallocate      = $false
                    wasDeallocated         = $true
                })
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = $script:RgNet; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:01:00Z') }) }
        Mock -ModuleName FederalAvdDeploy Get-AzFirewall {
            $fw = [pscustomobject]@{
                Name                      = 'azfw-lab'
                Location                  = 'eastus2'
                Sku                       = [pscustomobject]@{ Tier = 'Standard' }
                VirtualHub                = $null
                IpConfigurations          = @()
                HubIPAddresses            = $null
                ManagementIpConfiguration = $null
                FirewallPolicy            = $null
                NatRuleCollections        = @()
                AllocateCalled            = $false
            }
            $fw | Add-Member -MemberType ScriptMethod -Name 'Allocate' -Value { param($a, $b, $c) $this.AllocateCalled = $true }
            return $fw
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork { [pscustomobject]@{ Name = $Name; Id = $script:VnetId } }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { [pscustomobject]@{ Name = $Name; Id = "/subscriptions/$($script:SubId)/resourceGroups/$ResourceGroupName/providers/Microsoft.Network/publicIPAddresses/$Name" } }
        Mock -ModuleName FederalAvdDeploy Set-AzFirewall { return $AzureFirewall }

        $retryRes = Invoke-FederalAvdPause -CheckpointPath $retryFwCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -HmacKeyDirectory $customHmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        $retryRes.ExitCode | Should -Be 0
        $retryLoaded = Read-DeployJsonSafe -Path $retryFwCp
        $retryLoaded['pausedState']['firewallSnapshots'][0]['wasDeallocated'] | Should -BeTrue
        $retryLoaded['pausedState']['firewallSnapshots'][0].Contains('firewallSkipReason') | Should -BeFalse

        # KeepFirewall on Secured Hub skips without invoking Read-Host
        $keepShDir = Join-Path $script:A7Temp 'fw-keep-sechub'
        $keepShCp = New-SignedCheckpointFile -OutDir $keepShDir -HmacDir $customHmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:FwId)
            outputs              = @{ vnetResourceId = $script:VnetId }
        }
        Mock -ModuleName FederalAvdDeploy Read-Host { throw 'Read-Host must NOT be called when -KeepFirewall is set!' }
        Mock -ModuleName FederalAvdDeploy Get-AzFirewall {
            [pscustomobject]@{
                Name                      = 'azfw-lab'
                Location                  = 'eastus2'
                Sku                       = [pscustomobject]@{ Tier = 'Standard' }
                VirtualHub                = [pscustomobject]@{ Id = $vhubId }
                IpConfigurations          = @()
                HubIPAddresses            = [pscustomobject]@{ PublicIPs = [pscustomobject]@{ Count = 1 }; PrivateIPAddress = '10.10.0.4' }
                ManagementIpConfiguration = $null
                FirewallPolicy            = $null
                NatRuleCollections        = @()
            }
        }
        $keepRes = Invoke-FederalAvdPause -CheckpointPath $keepShCp -KeepFirewall -HmacKeyDirectory $customHmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        $keepRes.ExitCode | Should -Be 0
        (Read-DeployJsonSafe -Path $keepShCp)['pausedState']['firewallSnapshots'][0]['firewallSkipReason'] | Should -Be 'keep_firewall_flag'

        # finally Partial-Pause report includes still-running Firewall when Stop-AzVM throws in compute_deallocating
        $partFwDir = Join-Path $script:A7Temp 'fw-finally-report'
        $partFwCp = New-SignedCheckpointFile -OutDir $partFwDir -HmacDir $customHmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:Vm0Id, $script:FwId)
            outputs              = @{ vnetResourceId = $script:VnetId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { [pscustomobject]@{ Name = $Name; Statuses = @([pscustomobject]@{ Code = 'PowerState/running' }) } }
        Mock -ModuleName FederalAvdDeploy Stop-AzVM { throw 'Simulated VM stop failure before firewall phase' }
        $partFwWarns = $null
        $threwPartFw = $false
        try {
            [void](Invoke-FederalAvdPause -CheckpointPath $partFwCp -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
                -Unattended -HmacKeyDirectory $customHmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot `
                -WarningVariable partFwWarns -WarningAction SilentlyContinue)
        }
        catch {
            $threwPartFw = $true
            $_.Exception.Message | Should -Match 'Simulated VM stop failure'
        }
        $threwPartFw | Should -BeTrue
        $partWarnText = (@($partFwWarns) | ForEach-Object { "$_" }) -join "`n"
        $partWarnText | Should -Match 'PARTIAL-PAUSE STILL-RUNNING REPORT'
        $partWarnText | Should -Match 'Running/unverified VM:.*avdsh-0'
        $partWarnText | Should -Match 'Running/unverified Firewall:.*azfw-lab'

        # 4. forceRationale boundary (500-rune w/ U+1F680 passes, U+0085 rejected) + Save-DeployCheckpoint [psobject]-wrapped string unwrap
        $emoji = [char]::ConvertFromUtf32(0x1F680)
        $rat500 = ('word ' * 99) + 'abcd' + $emoji
        @($rat500.EnumerateRunes()).Count | Should -Be 500
        $rat500.Length | Should -Be 501

        $frDir = Join-Path $script:A7Temp 'fw-forcerat-500'
        $frCp = New-SignedCheckpointFile -OutDir $frDir -HmacDir $customHmacDir -CheckpointOverride @{
            taggedOwnedResources = @($script:HpId)
            outputs              = @{ hostPoolResourceId = $script:HpId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdUserSession { @([pscustomobject]@{ Name = 's1' }) }
        Mock -ModuleName FederalAvdDeploy Get-AzWvdSessionHost { @() }
        $frOk = Invoke-FederalAvdPause -CheckpointPath $frCp -Force -ForceRationale $rat500 -HmacKeyDirectory $customHmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        $frOk.ExitCode | Should -Be 0
        $frCpDoc = Read-DeployJsonSafe -Path $frCp
        (Test-DeployJsonSchema -Data $frCpDoc -Schema (Get-DeployContract -RepoRoot $script:RepoRoot).CheckpointSchema).Valid | Should -BeTrue
        $frCpDoc['pausedState']['forceRationale'] | Should -Be $rat500

        $u0085Rat = "Valid prefix `u{0085} NEL control"
        {
            Invoke-FederalAvdPause -CheckpointPath $frCp -Force -ForceRationale $u0085Rat -HmacKeyDirectory $customHmacDir -NowUtc $now -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*disallowed control*'
        (Invoke-FederalAvdCli -ParameterSetName 'Pause' -Pause -Resume $frCp -Force -ForceRationale $u0085Rat -HmacKeyDirectory $customHmacDir -NowUtc $now -RepoRoot $script:RepoRoot -ErrorAction SilentlyContinue) | Should -Be 1

        $psObjDir = Join-Path $script:A7Temp 'save-psobject-unwrap'
        [void](New-HardenedDirectory -Path $psObjDir)
        $psObjCpPath = Join-Path $psObjDir 'deploy-checkpoint.json'
        $psObjData = Read-DeployJsonSafe -Path $frCp
        $psObjData['pausedState']['hostPoolResourceId'] = (@($script:HpId) | Select-Object -First 1)
        InModuleScope FederalAvdDeploy -Parameters @{ CpP = $psObjCpPath; CpD = $psObjData; OutD = $psObjDir; HmacD = $customHmacDir } {
            { Save-DeployCheckpoint -CheckpointPath $CpP -CheckpointData $CpD -OutputPath $OutD -HmacKeyDirectory $HmacD } | Should -Not -Throw
        }
        (Read-DeployJsonSafe -Path $psObjCpPath)['pausedState']['hostPoolResourceId'] | Should -Be $script:HpId
    }
}

Describe '4. Wave 2 AST Security Guards & Help Parity' {
    It 'enforces zero az CLI calls, zero Set-AzWvdSessionHost, zero Invoke-Expression, and -DefaultProfile on every operational Az.* call in Wave 2' {
        $wave2Functions = @(
            'Remove-ProbeOrphansFromCheckpoint',
            'Test-BrownfieldSubnetPreflight',
            'Invoke-BrownfieldLiveEgressProbe',
            'Get-VerifiedCheckpointForLifecycle',
            'Resolve-CheckpointLifecycleResources',
            'Get-DeployResidualBurnReport',
            'Invoke-FederalAvdPause',
            'Invoke-FederalAvdResumePaused'
        )

        foreach ($file in @($script:EntryScriptPath, $script:ModulePath)) {
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
            @($errors).Count | Should -Be 0

            $allCalls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($c in $allCalls) {
                $cmdName = $c.GetCommandName()
                $cmdName | Should -Not -BeIn @('az', 'Set-AzWvdSessionHost', 'Invoke-Expression', 'iex', 'Start-Transcript', 'Set-AzOperationalInsightsWorkspace')
                if ($cmdName -eq 'ConvertFrom-SecureString') {
                    $c.Extent.Text | Should -Not -Match '(?i)-AsPlainText\b'
                }
            }

            if ($file -eq $script:ModulePath) {
                $fnDefs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
                foreach ($w2Name in $wave2Functions) {
                    $fn = $fnDefs | Where-Object { $_.Name -eq $w2Name } | Select-Object -First 1
                    $fn | Should -Not -BeNullOrEmpty -Because "Wave 2 function '$w2Name' must exist"
                    $fnCalls = $fn.Body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
                    foreach ($fc in $fnCalls) {
                        $fcName = $fc.GetCommandName()
                        if ($fcName -match '^[A-Za-z]+-Az[A-Za-z]+') {
                            $hasDefaultProfile = $false
                            foreach ($el in $fc.CommandElements) {
                                if ($el -is [System.Management.Automation.Language.CommandParameterAst] -and $el.ParameterName -ieq 'DefaultProfile') {
                                    $hasDefaultProfile = $true
                                    break
                                }
                            }
                            $hasDefaultProfile | Should -BeTrue -Because "Wave 2 Az call '$fcName' in '$w2Name' (line $($fc.Extent.StartLineNumber)) must pass -DefaultProfile"
                        }
                    }
                }
            }
        }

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

    It 'uses parameterless ::new() on all Microsoft.Azure.Management.Compute.Models.* types in Invoke-BrownfieldLiveEgressProbe and includes Get-AzNetworkInterface in Tier2Probe map' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ModulePath, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0

        $fn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-BrownfieldLiveEgressProbe' }, $true) | Select-Object -First 1
        $fn | Should -Not -BeNullOrEmpty

        $ctorCalls = $fn.Body.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Static -and $n.Member.Value -eq 'new' }, $true)
        foreach ($cc in $ctorCalls) {
            if ($cc.Expression.Extent.Text -match '^\[Microsoft\.Azure\.Management\.Compute\.Models\.') {
                @($cc.Arguments | Where-Object { $null -ne $_ }).Count | Should -Be 0 -Because "Compute SDK constructor '$($cc.Extent.Text)' must use parameterless ::new() for Az.Compute compatibility"
            }
        }

        $modMapText = [System.IO.File]::ReadAllText($script:ModulePath)
        $modMapText | Should -Match "'Tier2Probe'\s*=\s*\[ordered\]@\{[\s\S]*?'Az\.Network'\s*=\s*@\(.*?'Get-AzNetworkInterface'.*?\)"
    }

    It 'builds PSVirtualMachine and ScalingHostPoolReference cleanly against real Az.Compute and Az.DesktopVirtualization SDK assemblies when installed' {
        $hasCompute = $null -ne (Get-Module -ListAvailable -Name 'Az.Compute' | Select-Object -First 1)
        $hasDesktopVirt = $null -ne (Get-Module -ListAvailable -Name 'Az.DesktopVirtualization' | Select-Object -First 1)
        if (-not $hasCompute -or -not $hasDesktopVirt) {
            Set-ItResult -Skipped -Because 'Az.Compute and/or Az.DesktopVirtualization modules are not installed in this environment.'
            return
        }

        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ModulePath, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0
        $fn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-BrownfieldLiveEgressProbe' }, $true) | Select-Object -First 1
        $ifNode = $fn.Body.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.IfStatementAst] -and
            $n.Clauses[0].Item1.Extent.Text -match '\$null\s+-ne\s+\$psVmType'
        }, $true) | Select-Object -First 1
        $ifNode | Should -Not -BeNullOrEmpty

        $vmBlockText = $ifNode.Extent.Text
        $tmpScript = [System.IO.Path]::GetTempFileName() + '.ps1'
        $childCode = @"
`$ErrorActionPreference = 'Stop'
Import-Module Az.Compute, Az.DesktopVirtualization -ErrorAction Stop
`$vmCfg = `$null
`$psVmType = 'Microsoft.Azure.Commands.Compute.Models.PSVirtualMachine' -as [type]
if (`$null -eq `$psVmType) { throw 'PSVirtualMachine type missing after Import-Module Az.Compute.' }
`$vmName = 'avdops-prb-0123456789'
`$selectedSku = 'Standard_D2als_v6'
`$sshPubKey = 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ=='
`$diskName = 'avdops-prb-0123456789-osdisk'
`$probeContract = @{ osDisk = @{ diskSizeGB = 30; storageAccountType = 'StandardSSD_LRS' } }
`$imgSpec = @{ publisher = 'Canonical'; offer = 'ubuntu-24_04-lts'; sku = 'server' }
`$effectiveImageVer = '24.04.202612220'
`$nicId = '/subscriptions/$($script:SubId)/resourceGroups/rg/providers/Microsoft.Network/networkInterfaces/avdops-prb-0123456789-nic'
$vmBlockText
if (`$vmCfg.HardwareProfile.VmSize -ne `$selectedSku) { throw 'VmSize mismatch' }
if (`$vmCfg.OSProfile.ComputerName -ne `$vmName) { throw 'ComputerName mismatch' }
if (`$vmCfg.OSProfile.AdminUsername -ne 'avdprobe') { throw 'AdminUsername mismatch' }
if (`$vmCfg.OSProfile.LinuxConfiguration.Ssh.PublicKeys[0].KeyData -ne `$sshPubKey) { throw 'SSH KeyData mismatch' }
if (`$vmCfg.StorageProfile.ImageReference.Version -ne `$effectiveImageVer) { throw 'ImageReference.Version mismatch' }
if (`$vmCfg.StorageProfile.OsDisk.DeleteOption -ne 'Delete') { throw 'OsDisk.DeleteOption mismatch' }
if (`$vmCfg.NetworkProfile.NetworkInterfaces[0].Id -ne `$nicId) { throw 'NetworkInterfaces[0].Id mismatch' }
if (`$vmCfg.DiagnosticsProfile.BootDiagnostics.Enabled -ne `$false) { throw 'BootDiagnostics.Enabled must be false' }

`$hprType = 'Microsoft.Azure.PowerShell.Cmdlets.DesktopVirtualization.Models.ScalingHostPoolReference' -as [type]
if (`$null -eq `$hprType) { throw 'ScalingHostPoolReference type missing after Import-Module Az.DesktopVirtualization.' }
`$refObj = [Activator]::CreateInstance(`$hprType)
`$refObj.HostPoolArmPath = '/subscriptions/$($script:SubId)/resourceGroups/rg/providers/Microsoft.DesktopVirtualization/hostPools/hp'
`$refObj.ScalingPlanEnabled = `$false
if (-not (`$refObj -is [Microsoft.Azure.PowerShell.Cmdlets.DesktopVirtualization.Models.IScalingHostPoolReference])) {
    throw 'ScalingHostPoolReference does not implement IScalingHostPoolReference.'
}

if (`$null -ne (Get-Module -ListAvailable -Name 'Az.Network' | Select-Object -First 1)) {
    Import-Module Az.Network -ErrorAction Stop
    Import-Module '$($script:ModulePath)' -Force -ErrorAction Stop
    `$realNic = [Microsoft.Azure.Commands.Network.Models.PSNetworkInterface]::new()
    `$realNic.Tag = @{ 'avdops-probe-run' = 'probe-run-sdk-test' }
    `$mod = Get-Module -Name 'FederalAvdDeploy'
    `$nicTagVal = & `$mod { param(`$n) Get-ProbeResourceTagValue -Obj `$n -Key 'avdops-probe-run' } `$realNic
    if (`$nicTagVal -cne 'probe-run-sdk-test') {
        throw "Get-ProbeResourceTagValue failed on real PSNetworkInterface.Tag: got '`$nicTagVal'"
    }
}
Write-Output 'REAL_SDK_OK'
"@
        try {
            [System.IO.File]::WriteAllText($tmpScript, $childCode, [System.Text.UTF8Encoding]::new($false))
            $out = & pwsh -NoProfile -File $tmpScript 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
            ($out -join "`n") | Should -Match 'REAL_SDK_OK'
        }
        finally {
            Remove-Item -LiteralPath $tmpScript -Force -ErrorAction SilentlyContinue
        }
    }
}
