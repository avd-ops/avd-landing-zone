# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/MissionLzDeploy.psm1'
    $script:FedModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:EntryScriptPath = Join-Path $script:RepoRoot 'scripts/deploy/Invoke-MissionLzDeploy.ps1'

    $script:SubHub = '11111111-1111-1111-1111-111111111111'
    $script:SubOps = '33333333-3333-3333-3333-333333333333'
    $script:SubOther = '44444444-4444-4444-4444-444444444444'
    $script:SubForeign = '99999999-9999-9999-9999-999999999999'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:ForeignTenantId = '88888888-8888-8888-8888-888888888888'
    $script:PinnedSha = '31545b31b8ba08c6acc35e2114f68864917c5e38'
    $script:FixedNow = [DateTimeOffset]::Parse('2026-12-28T22:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)

    function script:New-MlzTempDir {
        param([string]$Prefix = 'mlz-pester-')
        $name = $Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) $name
        [void][System.IO.Directory]::CreateDirectory($dir)
        return [System.IO.Path]::GetFullPath($dir)
    }

    function script:New-MlzTestLockFile {
        param(
            [Parameter(Mandatory)][string]$TargetPath,
            [Parameter(Mandatory)][string]$LockPath,
            [string]$CatalogPathLabel = ''
        )
        $raw = [System.IO.File]::ReadAllBytes($TargetPath)
        $sha = 'sha256:' + ([System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($raw))).ToLowerInvariant()
        $lockObj = [ordered]@{
            schema      = 'avd-pricing-catalog-lock/v1'
            catalogPath = if ([string]::IsNullOrWhiteSpace($CatalogPathLabel)) { Split-Path -Leaf $TargetPath } else { $CatalogPathLabel }
            pricedAtUtc = '2026-12-29T16:30:00Z'
            rawLfSha256 = $sha
            bytes       = $raw.LongLength
        }
        $json = (($lockObj | ConvertTo-Json -Depth 5) -replace "`r`n", "`n") + "`n"
        [System.IO.File]::WriteAllText($LockPath, $json, [System.Text.UTF8Encoding]::new($false))
    }

    $script:SuiteTemp = New-MlzTempDir -Prefix 'mlz-suite-'
    $script:HmacKeyDir = Join-Path $script:SuiteTemp 'keys'
    $script:SourceDeployDir = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) {
        Join-Path $script:RepoRoot 'site/deploy'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy'
    }

    # Use real repo site/deploy or vendored contracts/deploy missionlz-*.json when present; otherwise seed exact contract & snapshot in temp repo root
    if (Test-Path -LiteralPath (Join-Path $script:SourceDeployDir 'missionlz-contract.json') -PathType Leaf) {
        $script:TestRepoRoot = $script:RepoRoot
    }
    else {
        $script:TestRepoRoot = Join-Path $script:SuiteTemp 'repo'
        $sdDir = Join-Path $script:TestRepoRoot 'site/deploy'
        [void][System.IO.Directory]::CreateDirectory($sdDir)
        foreach ($jf in (Get-ChildItem -LiteralPath $script:SourceDeployDir -Filter '*.json' -File)) {
            if ($jf.Name -eq 'caf-binding.schema.json') { continue }
            Copy-Item -LiteralPath $jf.FullName -Destination (Join-Path $sdDir $jf.Name)
        }

        $contractObj = [ordered]@{
            schema                    = 'avdops-missionlz-contract/v1'
            pinnedRepoUrl             = 'https://github.com/Azure/missionlz'
            pinnedSha40               = $script:PinnedSha
            stageTemplates            = [ordered]@{
                mlzCore    = [ordered]@{ path = 'src/mlz.json'; scope = 'subscription' }
                natGateway = [ordered]@{ path = 'src/add-ons/nat-gateway/solution.json'; scope = 'subscription' }
                vpnGateway = [ordered]@{ path = 'src/add-ons/virtual-network-gateway/solution.json'; scope = 'subscription' }
            }
            requiredResourceProviders = @(
                'Microsoft.Authorization', 'Microsoft.Compute', 'Microsoft.KeyVault',
                'Microsoft.ManagedIdentity', 'Microsoft.Network', 'Microsoft.OperationalInsights',
                'Microsoft.Insights', 'Microsoft.Security', 'Microsoft.Storage', 'Microsoft.PolicyInsights'
            )
            avdFirewallRulePresets    = [ordered]@{
                ruleCollectionGroupName     = 'AVD-WorkloadCollectionGroup'
                ruleCollectionGroupPriority = 200
                clouds                      = [ordered]@{
                    commercial = [ordered]@{
                        networkRules     = [ordered]@{
                            collectionName = 'AVD-NetworkRules'
                            priority       = 140
                            rules          = @(
                                [ordered]@{ name = 'AVD-KMS'; condition = 'always'; protocols = @('TCP'); destinationFqdns = @('azkms.core.windows.net'); destinationPorts = @('1688') },
                                [ordered]@{ name = 'AVD-TimeSync'; condition = 'always'; protocols = @('UDP'); destinationFqdns = @('time.windows.com'); destinationPorts = @('123') },
                                [ordered]@{ name = 'AVD-RelayedShortpath-TURN'; condition = 'enableShortpathTurnRule'; protocols = @('UDP'); destinationAddresses = @('51.5.0.0/16'); destinationPorts = @('3478') },
                                [ordered]@{ name = 'AVD-MonitorToLAW'; condition = 'always'; protocols = @('TCP'); destinationAddresses = @('__DISCOVERED_LAW_PE_IP__'); destinationPorts = @('443') }
                            )
                        }
                        applicationRules = [ordered]@{
                            collectionName = 'AVD-ApplicationRules'
                            priority       = 150
                            terminateTLS   = $false
                            rules          = @(
                                [ordered]@{ name = 'AVD-CoreServiceEndpoints'; condition = 'always'; protocols = @([ordered]@{ protocolType = 'Https'; port = 443 }); targetFqdns = @('*.wvd.microsoft.com', 'login.microsoftonline.com', 'mrsglobalsteus2prod.blob.core.windows.net') },
                                [ordered]@{ name = 'AVD-CertificateValidation'; condition = 'always'; protocols = @([ordered]@{ protocolType = 'Http'; port = 80 }); targetFqdns = @('oneocsp.microsoft.com', 'ctldl.windowsupdate.com') },
                                [ordered]@{ name = 'AVD-EntraIdJoin'; condition = 'enableEntraJoinRules'; protocols = @([ordered]@{ protocolType = 'Https'; port = 443 }); targetFqdns = @('enterpriseregistration.windows.net', 'device.login.microsoftonline.com') },
                                [ordered]@{ name = 'AVD-WindowsUpdate'; condition = 'enableWindowsUpdateRules'; protocols = @([ordered]@{ protocolType = 'Https'; port = 443 }, [ordered]@{ protocolType = 'Http'; port = 80 }); fqdnTags = @('WindowsUpdate') }
                            )
                        }
                    }
                    usgov      = [ordered]@{
                        networkRules     = [ordered]@{
                            collectionName = 'AVD-NetworkRules'
                            priority       = 140
                            rules          = @(
                                [ordered]@{ name = 'AVD-KMS'; condition = 'always'; protocols = @('TCP'); destinationFqdns = @('azkms.core.usgovcloudapi.net'); destinationPorts = @('1688') },
                                [ordered]@{ name = 'AVD-TimeSync'; condition = 'always'; protocols = @('UDP'); destinationFqdns = @('time.windows.com'); destinationPorts = @('123') },
                                [ordered]@{ name = 'AVD-RelayedShortpath-TURN'; condition = 'enableShortpathTurnRule'; protocols = @('UDP'); destinationAddresses = @('20.140.236.0/22'); destinationPorts = @('3478') },
                                [ordered]@{ name = 'AVD-MonitorToLAW'; condition = 'always'; protocols = @('TCP'); destinationAddresses = @('__DISCOVERED_LAW_PE_IP__'); destinationPorts = @('443') }
                            )
                        }
                        applicationRules = [ordered]@{
                            collectionName = 'AVD-ApplicationRules'
                            priority       = 150
                            terminateTLS   = $false
                            rules          = @(
                                [ordered]@{ name = 'AVD-CoreServiceEndpoints'; condition = 'always'; protocols = @([ordered]@{ protocolType = 'Https'; port = 443 }); targetFqdns = @('*.wvd.azure.us', 'login.microsoftonline.us', 'mrsglobalstugviffx.blob.core.usgovcloudapi.net') },
                                [ordered]@{ name = 'AVD-CertificateValidation'; condition = 'always'; protocols = @([ordered]@{ protocolType = 'Http'; port = 80 }); targetFqdns = @('ctldl.windowsupdate.com', 'ocsp.msocsp.com') },
                                [ordered]@{ name = 'AVD-EntraIdJoin'; condition = 'enableEntraJoinRules'; protocols = @([ordered]@{ protocolType = 'Https'; port = 443 }); targetFqdns = @('enterpriseregistration.windows.net', 'device.login.microsoftonline.us') },
                                [ordered]@{ name = 'AVD-WindowsUpdate'; condition = 'enableWindowsUpdateRules'; protocols = @([ordered]@{ protocolType = 'Https'; port = 443 }, [ordered]@{ protocolType = 'Http'; port = 80 }); fqdnTags = @('WindowsUpdate') }
                            )
                        }
                    }
                }
            }
        }
        [System.IO.File]::WriteAllText((Join-Path $sdDir 'missionlz-contract.json'), (($contractObj | ConvertTo-Json -Depth 20) -replace "`r`n", "`n"), [System.Text.UTF8Encoding]::new($false))
        New-MlzTestLockFile -TargetPath (Join-Path $sdDir 'missionlz-contract.json') -LockPath (Join-Path $sdDir 'missionlz-contract.lock.json') -CatalogPathLabel 'site/deploy/missionlz-contract.json'

        $pricesObj = [ordered]@{
            schema           = 'missionlz-retail-prices/v1'
            pricedAtUtc      = '2026-12-28T21:20:00Z'
            snapshotWarnDays = 30
            currencyCode     = 'USD'
            defaults         = [ordered]@{ logAnalyticsOverrunUsd = 5.0 }
            items            = @(
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'firewall:Standard'; unit = '1 Hour'; retailPrice = 1.25 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'firewall:Premium'; unit = '1 Hour'; retailPrice = 1.75 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'nva:DataProcessed'; unit = '1 GB'; retailPrice = 0.016 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'bastion:Standard'; unit = '1 Hour'; retailPrice = 0.29 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vpnGateway:VpnGw2'; unit = '1 Hour'; retailPrice = 0.49 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vpnGateway:VpnGw3'; unit = '1 Hour'; retailPrice = 1.25 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vpnGateway:S2SConnection'; unit = '1 Hour'; retailPrice = 0.015 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'publicIp:Static'; unit = '1 Hour'; retailPrice = 0.005 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'publicIpPrefix:Standard'; unit = '1 Hour'; retailPrice = 0.006 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'natGateway:Standard'; unit = '1 Hour'; retailPrice = 0.045 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'natGateway:DataProcessed'; unit = '1 GB'; retailPrice = 0.045 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'privateEndpoint:Standard'; unit = '1 Hour'; retailPrice = 0.01 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'privateEndpoint:DataProcessed'; unit = '1 GB'; retailPrice = 0.01 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'privateDnsZone:Zone'; unit = '1/Month'; retailPrice = 0.50 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'privateDns:Queries'; unit = '1M'; retailPrice = 0.40 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'logAnalytics:PerGB2018'; unit = '1 GB'; retailPrice = 2.76 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'logAnalytics:ExtendedRetention'; unit = '1 GB/Month'; retailPrice = 0.12 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'logAnalytics:BasicAuxQuery'; unit = '1 GB'; retailPrice = 0.005 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'dcr:DropProcessing'; unit = '1 GB'; retailPrice = 0.10 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'sentinel:PerGB'; unit = '1 GB'; retailPrice = 4.76 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'flowLogs:PerGB'; unit = '1 GB'; retailPrice = 0.50 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'trafficAnalytics:PerGB'; unit = '1 GB'; retailPrice = 2.30 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'trafficAnalytics:PerGB10Min'; unit = '1 GB'; retailPrice = 3.50 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'network:InterAzEgress'; unit = '1 GB'; retailPrice = 0.01 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'storage:LRS'; unit = '1 GB/Month'; retailPrice = 0.0184 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'storage:GRS'; unit = '1 GB/Month'; retailPrice = 0.0368 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'keyVault:HsmKey'; unit = '1/Month'; retailPrice = 5.0 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vm:Standard_D2s_v3'; unit = '1 Hour'; retailPrice = 0.188 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'vm:Standard_DS1_v2'; unit = '1 Hour'; retailPrice = 0.117 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'cmkTempVm:Standard_D2ds_v5'; unit = '1 Hour'; retailPrice = 0.205 },
                @{ cloud = 'commercial'; region = 'eastus2'; meterKey = 'disk:P10_LRS'; unit = '1/Month'; retailPrice = 17.92 },

                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'firewall:Standard'; unit = '1 Hour'; retailPrice = 1.5625 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'firewall:Premium'; unit = '1 Hour'; retailPrice = 2.187 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'nva:DataProcessed'; unit = '1 GB'; retailPrice = 0.02 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'bastion:Standard'; unit = '1 Hour'; retailPrice = 0.362 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'vpnGateway:VpnGw2'; unit = '1 Hour'; retailPrice = 0.61 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'vpnGateway:S2SConnection'; unit = '1 Hour'; retailPrice = 0.01875 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'publicIp:Static'; unit = '1 Hour'; retailPrice = 0.006 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'publicIpPrefix:Standard'; unit = '1 Hour'; retailPrice = 0.0072 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'natGateway:Standard'; unit = '1 Hour'; retailPrice = 0.054 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'natGateway:DataProcessed'; unit = '1 GB'; retailPrice = 0.0562 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'privateEndpoint:Standard'; unit = '1 Hour'; retailPrice = 0.012 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'privateEndpoint:DataProcessed'; unit = '1 GB'; retailPrice = 0.0125 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'privateDnsZone:Zone'; unit = '1/Month'; retailPrice = 0.50 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'privateDns:Queries'; unit = '1M'; retailPrice = 0.50 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'logAnalytics:PerGB2018'; unit = '1 GB'; retailPrice = 2.88 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'logAnalytics:ExtendedRetention'; unit = '1 GB/Month'; retailPrice = 0.13 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'logAnalytics:BasicAuxQuery'; unit = '1 GB'; retailPrice = 0.00625 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'dcr:DropProcessing'; unit = '1 GB'; retailPrice = 0.125 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'sentinel:PerGB'; unit = '1 GB'; retailPrice = 5.38 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'flowLogs:PerGB'; unit = '1 GB'; retailPrice = 0.625 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'trafficAnalytics:PerGB'; unit = '1 GB'; retailPrice = 2.875 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'trafficAnalytics:PerGB10Min'; unit = '1 GB'; retailPrice = 4.38 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'network:InterAzEgress'; unit = '1 GB'; retailPrice = 0 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'storage:LRS'; unit = '1 GB/Month'; retailPrice = 0.0296 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'storage:GRS'; unit = '1 GB/Month'; retailPrice = 0.0592 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'keyVault:HsmKey'; unit = '1/Month'; retailPrice = 6.25 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'vm:Standard_D2s_v3'; unit = '1 Hour'; retailPrice = 0.218 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'vm:Standard_DS1_v2'; unit = '1 Hour'; retailPrice = 0.146 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'cmkTempVm:Standard_D2ds_v5'; unit = '1 Hour'; retailPrice = 0.235 },
                @{ cloud = 'usgov'; region = 'usgovvirginia'; meterKey = 'disk:P10_LRS'; unit = '1/Month'; retailPrice = 23.66 }
            )
        }
        [System.IO.File]::WriteAllText((Join-Path $sdDir 'missionlz-retail-prices.snapshot.json'), (($pricesObj | ConvertTo-Json -Depth 10) -replace "`r`n", "`n"), [System.Text.UTF8Encoding]::new($false))
        New-MlzTestLockFile -TargetPath (Join-Path $sdDir 'missionlz-retail-prices.snapshot.json') -LockPath (Join-Path $sdDir 'missionlz-retail-prices.lock.json') -CatalogPathLabel 'site/deploy/missionlz-retail-prices.snapshot.json'
    }

    # Global untyped Az.* stubs so Pester mocks never collide with preinstalled Az module parameter sets
    $script:CreatedGlobalStubs = [System.Collections.Generic.List[string]]::new()
    $azStubDefs = [ordered]@{
        'Get-AzProviderFeature'                   = 'param($ProviderNamespace, $FeatureName, $DefaultProfile)'
        'Get-AzResourceProvider'                  = 'param($ProviderNamespace, $DefaultProfile)'
        'Get-AzRoleAssignment'                    = 'param($Scope, $DefaultProfile)'
        'Remove-AzRoleAssignment'                 = 'param($Id, $DefaultProfile)'
        'Get-AzVMUsage'                           = 'param($Location, $DefaultProfile)'
        'Get-AzNetworkUsage'                      = 'param($Location, $DefaultProfile)'
        'Get-AzComputeResourceSku'                = 'param($Location, $DefaultProfile)'
        'Get-AzKeyVault'                          = 'param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzKeyVaultSecret'                    = 'param($VaultName, $Name, $DefaultProfile)'
        'Remove-AzKeyVault'                       = 'param($VaultName, $ResourceGroupName, $Location, [switch]$InRemovedState, [switch]$Force, $DefaultProfile)'
        'Get-AzKeyVaultManagedHsm'                = 'param($Name, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentWhatIfResult'= 'param($Name, $Location, $TemplateFile, $TemplateParameterFile, $DefaultProfile, $sharedKey, $addsAdministratorPassword, $addsSafeModeAdminPassword, $windowsVmAdminPassword, $linuxVmAdminPasswordOrKey)'
        'New-AzSubscriptionDeployment'            = 'param($Name, $Location, $TemplateFile, $TemplateParameterFile, $DefaultProfile, $sharedKey, $addsAdministratorPassword, $addsSafeModeAdminPassword, $windowsVmAdminPassword, $linuxVmAdminPasswordOrKey)'
        'Get-AzSubscriptionDeploymentOperation'   = 'param($DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroupDeploymentOperation'  = 'param($ResourceGroupName, $DeploymentName, $DefaultProfile)'
        'Invoke-AzRestMethod'                     = 'param($Method, $Path, $Payload, $DefaultProfile)'
        'Get-AzOperationalInsightsWorkspace'      = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzOperationalInsightsWorkspace'   = 'param($ResourceGroupName, $Name, [switch]$ForceDelete, [switch]$Force, $DefaultProfile)'
        'Get-AzVM'                                = 'param($ResourceGroupName, $Name, [switch]$Status, $DefaultProfile)'
        'Stop-AzVM'                               = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Start-AzVM'                              = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzVM'                             = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzDisk'                              = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzDisk'                           = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzNetworkInterface'                  = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzNetworkInterface'               = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzFirewall'                          = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Set-AzFirewall'                          = 'param($AzureFirewall, $DefaultProfile)'
        'Remove-AzFirewall'                       = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzFirewallPolicy'                    = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzFirewallPolicy'                 = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzVirtualNetwork'                    = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Set-AzVirtualNetwork'                    = 'param($VirtualNetwork, $DefaultProfile)'
        'Get-AzVirtualNetworkPeering'             = 'param($ResourceGroupName, $VirtualNetworkName, $DefaultProfile)'
        'Remove-AzVirtualNetworkPeering'          = 'param($ResourceGroupName, $VirtualNetworkName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzPublicIpAddress'                   = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzPublicIpAddress'                = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPublicIpPrefix'                 = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzNatGateway'                     = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzVirtualNetworkGatewayConnection'   = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzVirtualNetworkGatewayConnection'= 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzLocalNetworkGateway'            = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzVirtualNetworkGateway'          = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzRouteTable'                     = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzBastion'                        = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzPrivateDnsZone'                    = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzPrivateDnsZone'                 = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzPrivateDnsVirtualNetworkLink'      = 'param($ResourceGroupName, $ZoneName, $DefaultProfile)'
        'Remove-AzPrivateDnsVirtualNetworkLink'   = 'param($ResourceGroupName, $ZoneName, $Name, $DefaultProfile)'
        'Remove-AzPrivateEndpoint'                = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzStorageAccount'                 = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzNetworkWatcherFlowLog'          = 'param($ResourceGroupName, $NetworkWatcherName, $Name, $DefaultProfile)'
        'Get-AzResourceLock'                      = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzResourceLock'                   = 'param($LockId, [switch]$Force, $DefaultProfile)'
        'Remove-AzPolicyAssignment'               = 'param($Id, $DefaultProfile)'
        'Get-AzResource'                          = 'param($ResourceGroupName, $ResourceType, $DefaultProfile)'
        'Get-AzResourceGroup'                     = 'param($Name, $Tag, $DefaultProfile)'
        'Remove-AzResourceGroup'                  = 'param($Name, [switch]$Force, $DefaultProfile)'
        'Get-AzSubscription'                      = 'param($SubscriptionId, $DefaultProfile)'
    }
    foreach ($kv in $azStubDefs.GetEnumerator()) {
        if (Test-Path -Path "Alias:\$($kv.Key)") { Remove-Item -Path "Alias:\$($kv.Key)" -Force -ErrorAction SilentlyContinue }
        $sb = [scriptblock]::Create("[CmdletBinding()]`n$($kv.Value)`nreturn `$null")
        if (-not (Test-Path -Path "Function:\global:$($kv.Key)")) { $script:CreatedGlobalStubs.Add($kv.Key) }
        Set-Item -Path "Function:\global:$($kv.Key)" -Value $sb
    }

    Import-Module -Name $script:FedModulePath -Force
    Import-Module -Name $script:ModulePath -Force
    [void](New-HardenedDirectory -Path $script:HmacKeyDir)

    function script:New-MockMlzContext {
        param(
            [string]$SubId = $script:SubHub,
            [string]$TenantId = $script:TenantId,
            [string]$EnvName = 'AzureCloud'
        )
        return [pscustomobject]@{
            Subscription = [pscustomobject]@{ Id = $SubId; Name = "lab-sub-$($SubId.Substring(0,8))" }
            Tenant       = [pscustomobject]@{ Id = $TenantId }
            Environment  = [pscustomobject]@{ Name = $EnvName }
            Account      = [pscustomobject]@{ Id = 'operator@contoso.com' }
        }
    }

    function script:New-BaseMlzConfig {
        param([hashtable]$Overrides = @{})
        $cfg = [ordered]@{
            schema                                  = 'missionlz-config/v1'
            missionLzRef                            = $script:PinnedSha
            labRunId                                = 'mlz-lab-01'
            cloud                                   = 'commercial'
            location                                = 'eastus2'
            tenantId                                = $script:TenantId
            approvedSubscriptions                   = @($script:SubHub)
            hubSubscriptionId                       = $script:SubHub
            operationsSubscriptionId                = $script:SubHub
            sharedServicesSubscriptionId            = $script:SubHub
            identifier                              = 'mlz01'
            environmentAbbreviation                 = 'dev'
            isLab                                   = $true
            teardownDeadlineUtc                     = '2026-12-29T02:00:00Z'
            horizonHours                            = 4
            firewallSupernetIPAddress               = '10.0.128.0/18'
            hubVirtualNetworkAddressPrefix          = '10.0.128.0/23'
            operationsVirtualNetworkAddressPrefix   = '10.0.131.0/24'
            sharedServicesVirtualNetworkAddressPrefix = '10.0.132.0/24'
            plannedAvdSpokePrefixes                 = @('10.0.140.0/23')
            firewallSkuTier                         = 'Standard'
            firewallIntrusionDetectionMode          = 'Off'
            firewallThreatIntelMode                 = 'Alert'
            enableProxy                             = $true
            dnsServers                              = @('168.63.129.16')
            additionalFwPipCount                    = 0
            enableAvdFirewallRules                  = $true
            enableEntraJoinRules                    = $true
            enableShortpathTurnRule                 = $true
            enableWindowsUpdateRules                = $true
            deployBastion                           = $false
            deployWindowsVirtualMachine             = $false
            deployLinuxVirtualMachine               = $false
            deployIdentity                          = $false
            deployActiveDirectoryDomainServices     = $false
            deployPolicy                            = $false
            policy                                  = 'NISTRev4'
            deployDefender                          = $false
            defenderSkuTier                         = 'Free'
            deploySentinel                          = $false
            deployNetworkWatcherTrafficAnalytics    = $false
            logAnalyticsDailyQuotaGb                = 0.05
            logStorageSkuName                       = 'Standard_LRS'
            deployHubNatGateway                     = $false
            deployVpnGateway                        = $false
            emitCafBindingReadOnlyPlatform          = $false
        }
        foreach ($k in $Overrides.Keys) { $cfg[$k] = $Overrides[$k] }
        return $cfg
    }

    function script:New-Mock15DnsZones {
        param([string]$SubId = $script:SubHub, [string]$Rg = 'rg-mlz01-hub')
        $names = @(
            'privatelink.agentsvc.azure-automation.net',
            'privatelink.azure-automation.net',
            'privatelink.azurewebsites.net',
            'scm.privatelink.azurewebsites.net',
            'privatelink.wvd.microsoft.com',
            'privatelink-global.wvd.microsoft.com',
            'privatelink.file.core.windows.net',
            'privatelink.queue.core.windows.net',
            'privatelink.table.core.windows.net',
            'privatelink.blob.core.windows.net',
            'privatelink.vaultcore.azure.net',
            'privatelink.monitor.azure.com',
            'privatelink.ods.opinsights.azure.com',
            'privatelink.oms.opinsights.azure.com',
            'privatelink.database.windows.net'
        )
        return @(foreach ($n in $names) {
            [pscustomobject]@{
                Name       = $n
                ResourceId = "/subscriptions/$SubId/resourceGroups/$Rg/providers/Microsoft.Network/privateDnsZones/$n"
            }
        })
    }

    function script:New-SignedMlzCheckpoint {
        param(
            [System.Collections.IDictionary]$Config,
            [string]$Dir,
            [hashtable]$Extra = @{}
        )
        $zones15 = [ordered]@{}
        foreach ($z in (New-Mock15DnsZones -SubId ([string]$Config['hubSubscriptionId']))) {
            $k = if ($z.Name.StartsWith('privatelink.agentsvc.')) { 'agentSvc' }
            elseif ($z.Name.StartsWith('privatelink.azure-automation.')) { 'azureAutomation' }
            elseif ($z.Name.StartsWith('scm.privatelink.azurewebsites.')) { 'websitesScm' }
            elseif ($z.Name.StartsWith('privatelink.azurewebsites.')) { 'websites' }
            elseif ($z.Name.StartsWith('privatelink-global.wvd.')) { 'avdGlobalFeed' }
            elseif ($z.Name.StartsWith('privatelink.wvd.')) { 'avdFeed' }
            elseif ($z.Name.StartsWith('privatelink.file.')) { 'file' }
            elseif ($z.Name.StartsWith('privatelink.queue.')) { 'queue' }
            elseif ($z.Name.StartsWith('privatelink.table.')) { 'table' }
            elseif ($z.Name.StartsWith('privatelink.blob.')) { 'blob' }
            elseif ($z.Name.StartsWith('privatelink.vaultcore.')) { 'vault' }
            elseif ($z.Name.StartsWith('privatelink.monitor.')) { 'monitor' }
            elseif ($z.Name.StartsWith('privatelink.ods.')) { 'ods' }
            elseif ($z.Name.StartsWith('privatelink.oms.')) { 'oms' }
            else { 'sql' }
            $zones15[$k] = $z.ResourceId
        }
        $hSub = [string]$Config['hubSubscriptionId']
        $oSub = if ($Config.Contains('operationsSubscriptionId')) { [string]$Config['operationsSubscriptionId'] } else { $hSub }
        $cp = [ordered]@{
            schema               = 'missionlz-checkpoint/v1'
            resolvedConfig       = $Config
            resolvedConfigDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $Config)
            estimateDigest       = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
            stages               = @(
                [ordered]@{ stage = 'mlzCore'; deploymentName = 'mlz-mlz01-mlzCore-lab01'; subscriptionId = $hSub; status = 'succeeded' }
            )
            ownershipManifest    = [ordered]@{
                deploymentNames = @('mlz-mlz01-mlzCore-lab01')
                resourceGroups  = @('rg-mlz01-hub', 'rg-mlz01-ops')
                resourceIds     = @(
                    "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub",
                    "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub"
                )
            }
            discoveredHubOutputs = [ordered]@{
                hubVirtualNetworkResourceId      = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
                azureFirewallResourceId          = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub"
                nvaIpAddress                     = '10.0.128.4'
                hubDnsServers                    = @('10.0.128.4')
                firewallPolicyResourceId         = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/firewallPolicies/afwp-mlz01-hub"
                logAnalyticsWorkspaceResourceId  = "/subscriptions/$oSub/resourceGroups/rg-mlz01-ops/providers/Microsoft.OperationalInsights/workspaces/log-mlz01-ops"
                lawPrivateEndpointIpAddress      = '10.0.131.3'
                privateLinkScopeResourceId       = "/subscriptions/$oSub/resourceGroups/rg-mlz01-ops/providers/Microsoft.Insights/privateLinkScopes/ampls-mlz01-ops"
                privateDnsZonesResourceGroupName = 'rg-mlz01-hub'
                privateDnsZoneResourceIds        = $zones15
                virtualNetworkGatewayOnHub       = $false
            }
            completedTeardownSteps = @()
        }
        foreach ($ek in $Extra.Keys) { $cp[$ek] = $Extra[$ek] }
        $cpPath = Join-Path $Dir 'missionlz-checkpoint.json'
        [void](Save-MissionLzCheckpoint -CheckpointPath $cpPath -CheckpointData $cp -OutputPath $Dir -HmacKeyDirectory $script:HmacKeyDir)
        return [pscustomobject]@{ Path = $cpPath; Data = $cp }
    }
}

AfterAll {
    if (Test-Path -LiteralPath $script:SuiteTemp) {
        Remove-Item -LiteralPath $script:SuiteTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
    foreach ($fnName in $script:CreatedGlobalStubs) {
        Remove-Item -Path "Function:\global:$fnName" -Force -ErrorAction SilentlyContinue
    }
}

Describe 'MissionLzDeploy Static Hygiene & Checkout Pinning' {
    It 'contains zero az CLI invocations in MissionLzDeploy.psm1 and Invoke-MissionLzDeploy.ps1' {
        foreach ($f in @($script:ModulePath, $script:EntryScriptPath)) {
            $tokens = $null; $errs = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$errs)
            @($errs).Count | Should -Be 0
            $azCmds = $ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and ($node.GetCommandName() -ieq 'az')
            }, $true)
            @($azCmds).Count | Should -Be 0
        }
    }

    It 'rejects missing .git, wrong origin remote, forbidden local git config, and mismatched SHA in Test-MissionLzCheckout' {
        $noGitDir = Join-Path $script:SuiteTemp 'no-git'
        [void][System.IO.Directory]::CreateDirectory($noGitDir)
        { Test-MissionLzCheckout -MissionLzPath $noGitDir -RepoRoot $script:TestRepoRoot -OfflineOnly } | Should -Throw '*Missing .git*'

        $fakeRepo = Join-Path $script:SuiteTemp 'fake-mlz-repo'
        [void][System.IO.Directory]::CreateDirectory($fakeRepo)
        & git -C $fakeRepo init -q
        & git -C $fakeRepo config user.email 'test@contoso.com'
        & git -C $fakeRepo config user.name 'Test'
        & git -C $fakeRepo remote add origin 'https://github.com/evil/missionlz'
        Set-Content -LiteralPath (Join-Path $fakeRepo 'README.md') -Value 'test'
        & git -C $fakeRepo add README.md
        & git -C $fakeRepo commit -q -m 'init'
        { Test-MissionLzCheckout -MissionLzPath $fakeRepo -RepoRoot $script:TestRepoRoot -OfflineOnly } | Should -Throw '*Unexpected MissionLZ origin remote*'

        & git -C $fakeRepo remote set-url origin 'https://github.com/Azure/missionlz'
        & git -C $fakeRepo config core.sshCommand 'evil'
        { Test-MissionLzCheckout -MissionLzPath $fakeRepo -RepoRoot $script:TestRepoRoot -OfflineOnly } | Should -Throw '*Forbidden local git config*'

        & git -C $fakeRepo config --unset core.sshCommand
        { Test-MissionLzCheckout -MissionLzPath $fakeRepo -RepoRoot $script:TestRepoRoot -OfflineOnly } | Should -Throw '*does not match pinned SHA*'
    }

    It 'accepts >524288-byte MissionLZ ARM templates up to 4 MiB and rejects >4 MiB in Test-MissionLzCheckout' {
        $largeRepo = Join-Path $script:SuiteTemp 'large-mlz-repo'
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $largeRepo 'src/add-ons/nat-gateway'))
        [void][System.IO.Directory]::CreateDirectory((Join-Path $largeRepo 'src/add-ons/virtual-network-gateway'))
        & git -C $largeRepo init -q
        & git -C $largeRepo config user.email 'test@contoso.com'
        & git -C $largeRepo config user.name 'Test'
        & git -C $largeRepo remote add origin 'https://github.com/Azure/missionlz'

        $mlzPath = Join-Path $largeRepo 'src/mlz.json'
        $natPath = Join-Path $largeRepo 'src/add-ons/nat-gateway/solution.json'
        $vpnPath = Join-Path $largeRepo 'src/add-ons/virtual-network-gateway/solution.json'
        $mlzOkJson = '{"$schema":"https://schema.management.azure.com/schemas/2018-05-01/subscriptionDeploymentTemplate.json#","parameters":{"identifier":{"type":"string"}},"metadata":{"padding":"' + ('a' * 750000) + '"}}'
        [System.IO.File]::WriteAllText($mlzPath, $mlzOkJson, $utf8NoBom)
        [System.IO.File]::WriteAllText($natPath, '{"$schema":"x","parameters":{"hubVirtualNetworkResourceId":{"type":"string"}}}', $utf8NoBom)
        [System.IO.File]::WriteAllText($vpnPath, '{"$schema":"x","parameters":{"sharedKey":{"type":"securestring"}}}', $utf8NoBom)
        & git -C $largeRepo add src/mlz.json src/add-ons/nat-gateway/solution.json src/add-ons/virtual-network-gateway/solution.json
        & git -C $largeRepo commit -q -m 'init large mlz'
        $script:LargeTestSha = ([string](& git -C $largeRepo rev-parse HEAD)).Trim().ToLowerInvariant()

        Mock -ModuleName MissionLzDeploy Get-MissionLzContract {
            [pscustomobject]@{
                Contract = [ordered]@{
                    pinnedSha40    = $script:LargeTestSha
                    stageTemplates = [ordered]@{
                        mlzCore    = [ordered]@{ path = 'src/mlz.json' }
                        natGateway = [ordered]@{ path = 'src/add-ons/nat-gateway/solution.json' }
                        vpnGateway = [ordered]@{ path = 'src/add-ons/virtual-network-gateway/solution.json' }
                    }
                }
            }
        }

        $ok = Test-MissionLzCheckout -MissionLzPath $largeRepo -RepoRoot $script:TestRepoRoot -OfflineOnly
        $ok.Verified | Should -BeTrue
        $ok.VerifiedTemplates['mlzCore'].TemplateJson['parameters'].Contains('identifier') | Should -BeTrue

        $mlzTooBigJson = '{"$schema":"https://schema.management.azure.com/schemas/2018-05-01/subscriptionDeploymentTemplate.json#","parameters":{"identifier":{"type":"string"}},"metadata":{"padding":"' + ('a' * 4200000) + '"}}'
        [System.IO.File]::WriteAllText($mlzPath, $mlzTooBigJson, $utf8NoBom)
        & git -C $largeRepo add src/mlz.json
        & git -C $largeRepo commit -q -m 'oversize mlz'
        $script:LargeTestSha = ([string](& git -C $largeRepo rev-parse HEAD)).Trim().ToLowerInvariant()

        { Test-MissionLzCheckout -MissionLzPath $largeRepo -RepoRoot $script:TestRepoRoot -OfflineOnly } | Should -Throw '*exceeds maximum allowed size (4194304 bytes)*'
    }
}

Describe 'Test-MissionLzConfig Validation Invariants' {
    It 'accepts a valid commercial lab config' {
        $cfg = New-BaseMlzConfig
        $res = Test-MissionLzConfig -Config $cfg -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $res.Valid | Should -BeTrue -Because ($res.Errors -join '; ')
    }

    It 'rejects uppercase identifier, IL5 on commercial, IDPS on Standard, and enableProxy=false with AVD rules' {
        $r1 = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ identifier = 'MLZ01' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $r1.Valid | Should -BeFalse
        ($r1.Errors -join "`n") | Should -Match 'lowercase alphanumeric'

        $r2 = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ cloud = 'commercial'; policy = 'IL5' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $r2.Valid | Should -BeFalse
        ($r2.Errors -join "`n") | Should -Match 'IL5.*usgov'

        $r2Ok = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovvirginia'; policy = 'IL5' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $r2Ok.Valid | Should -BeTrue -Because ($r2Ok.Errors -join '; ')

        $r3 = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ firewallSkuTier = 'Standard'; firewallIntrusionDetectionMode = 'Alert' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $r3.Valid | Should -BeFalse
        ($r3.Errors -join "`n") | Should -Match "firewallSkuTier 'Premium'"

        $r4 = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ enableAvdFirewallRules = $true; enableProxy = $false }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $r4.Valid | Should -BeFalse
        ($r4.Errors -join "`n") | Should -Match 'enableProxy must be true'
    }

    It 'enforces horizonHours/horizonDays mutual exclusion, unified 24h AzFW cap, isLab prod lock, and lab Defender Free' {
        $rBoth = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ horizonHours = 4; horizonDays = 1 }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rBoth.Valid | Should -BeFalse
        ($rBoth.Errors -join "`n") | Should -Match 'mutually exclusive'

        $rCap = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ horizonHours = 36; teardownDeadlineUtc = '2026-12-30T10:00:00Z' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rCap.Valid | Should -BeFalse
        ($rCap.Errors -join "`n") | Should -Match 'unified 24h cap'

        $extCfg = New-BaseMlzConfig @{ horizonDays = 2; extendedDeadlineJustification = 'Multi-day AVD burn-in validation'; teardownDeadlineUtc = '2026-12-30T22:00:00Z' }
        $extCfg.Remove('horizonHours')
        $rExtOk = Test-MissionLzConfig -Config $extCfg `
            -AllowExtendedDeadline -ExtendedDeadlineJustification 'Multi-day AVD burn-in validation' -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rExtOk.Valid | Should -BeTrue -Because ($rExtOk.Errors -join '; ')

        $rProd = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ isLab = $true; environmentAbbreviation = 'prod' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rProd.Valid | Should -BeFalse
        ($rProd.Errors -join "`n") | Should -Match '90-day Key Vault'

        $rDef = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ isLab = $true; deployDefender = $true; defenderSkuTier = 'Standard' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rDef.Valid | Should -BeFalse
        ($rDef.Errors -join "`n") | Should -Match 'Defender Free'
    }

    It 'enforces plaintext secret ban, strict 5-key keyVaultSecretRefs, CIDR non-overlap, Hub /23, and SSH public key check' {
        $rSec = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ sharedKey = 'not-allowed-plaintext' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rSec.Valid | Should -BeFalse
        ($rSec.Errors -join "`n") | Should -Match 'Plaintext secret field.*sharedKey'

        $rBadKvKey = Test-MissionLzConfig -Config (New-BaseMlzConfig @{
            keyVaultSecretRefs = [ordered]@{ unknownKey = [ordered]@{ vaultName = 'kvmlz01'; secretName = 'sec1' } }
        }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rBadKvKey.Valid | Should -BeFalse
        ($rBadKvKey.Errors -join "`n") | Should -Match 'Unsupported keyVaultSecretRefs key'

        $rGoodKv = Test-MissionLzConfig -Config (New-BaseMlzConfig @{
            keyVaultSecretRefs = [ordered]@{ sharedKey = [ordered]@{ vaultName = 'kvmlz01'; secretName = 'vpn-psk' } }
        }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rGoodKv.Valid | Should -BeTrue -Because ($rGoodKv.Errors -join '; ')

        $rOverlap = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ plannedAvdSpokePrefixes = @('10.0.128.0/24') }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rOverlap.Valid | Should -BeFalse
        ($rOverlap.Errors -join "`n") | Should -Match 'CIDR overlap'

        $rSmallHub = Test-MissionLzConfig -Config (New-BaseMlzConfig @{ hubVirtualNetworkAddressPrefix = '10.0.128.0/24' }) -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rSmallHub.Valid | Should -BeFalse
        ($rSmallHub.Errors -join "`n") | Should -Match '/23 or larger'

        Test-MlzSshPublicKey -Value 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl user@contoso' | Should -BeTrue
        Test-MlzSshPublicKey -Value '-----BEGIN OPENSSH PRIVATE KEY-----' | Should -BeFalse
    }
}

Describe 'Test-MissionLzPreflight Checks' {
    BeforeEach {
        Mock -ModuleName MissionLzDeploy Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = 'Registered' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceProvider {
            @(
                'Microsoft.Authorization','Microsoft.Compute','Microsoft.KeyVault','Microsoft.ManagedIdentity',
                'Microsoft.Network','Microsoft.OperationalInsights','Microsoft.OperationsManagement','Microsoft.Insights','Microsoft.Security',
                'Microsoft.Storage','Microsoft.PolicyInsights','Microsoft.Resources','Microsoft.SecurityInsights'
            ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
        }
        Mock -ModuleName MissionLzDeploy Get-AzRoleAssignment { @([pscustomobject]@{ RoleDefinitionName = 'Owner' }) }
        Mock -ModuleName MissionLzDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDDSv5Family' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDSv3Family' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDSv2Family' }; CurrentValue = 0; Limit = 10 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPPrefixes' }; CurrentValue = 0; Limit = 5 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2ds_v5'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2s_v3'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_DS1_v2'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
    }

    It 'passes when EncryptionAtHost is Registered, RPs/RBAC/quotas pass, and no soft-deleted KV collides' {
        $cfg = New-BaseMlzConfig
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $pf = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pf.Passed | Should -BeTrue -Because ($pf.Errors -join '; ')
    }

    It 'fails closed when EncryptionAtHost is NotRegistered, soft-deleted KV collides, or -Log and -Debug combine' {
        $cfg = New-BaseMlzConfig
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }

        Mock -ModuleName MissionLzDeploy Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = 'NotRegistered' } }
        $pf1 = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pf1.Passed | Should -BeFalse
        ($pf1.Errors -join "`n") | Should -Match 'EncryptionAtHost.*NotRegistered'

        Mock -ModuleName MissionLzDeploy Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = 'Registered' } }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                @([pscustomobject]@{ VaultName = 'kvmlz01abc1234'; Location = 'eastus2'; EnablePurgeProtection = $true })
            }
        }
        $pf2 = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pf2.Passed | Should -BeFalse
        ($pf2.Errors -join "`n") | Should -Match 'Soft-deleted purge-protected Key Vault'

        $pf3 = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -Log -DebugRequested -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pf3.Passed | Should -BeFalse
        ($pf3.Errors -join "`n") | Should -Match 'Cannot combine -Log with -Debug'
    }

    It 'enforces -ApprovedKeyVaults, TenantId, and expired/disabled secret checks on keyVaultSecretRefs' {
        $cfg = New-BaseMlzConfig @{
            keyVaultSecretRefs = [ordered]@{ sharedKey = [ordered]@{ vaultName = 'kvmlz01'; secretName = 'vpn-psk' } }
        }
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }

        $pfDeny = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -UseKeyVaultLookup -ApprovedKeyVaults @('kvother') -Unattended -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfDeny.Passed | Should -BeFalse
        ($pfDeny.Errors -join "`n") | Should -Match 'not in -ApprovedKeyVaults'

        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($VaultName, $InRemovedState)
            if ($InRemovedState) { return @() }
            if ($VaultName -eq 'kvmlz01') {
                return [pscustomobject]@{
                    VaultName  = 'kvmlz01'
                    TenantId   = $script:TenantId
                    ResourceId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-sec/providers/Microsoft.KeyVault/vaults/kvmlz01"
                }
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultSecret {
            [pscustomobject]@{
                Attributes  = [pscustomobject]@{ Enabled = $true; NotBefore = $script:FixedNow.AddDays(-5); Expires = $script:FixedNow.AddHours(-1) }
                SecretValue = (ConvertTo-SecureString 'TestSecret-123456!' -AsPlainText -Force)
            }
        }
        $pfExp = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -UseKeyVaultLookup -ApprovedKeyVaults @('kvmlz01') -Unattended -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfExp.Passed | Should -BeFalse
        ($pfExp.Errors -join "`n") | Should -Match 'is expired'
    }
}

Describe 'Get-MissionLzCostEstimate Fail-Closed Snapshot Engine' {
    It 'computes eastus2 minimal Core lab ceiling with 14 PEs, 15 DNS zones, $5.00 LAW overrun reserve, and canApproveGoBatch=true' {
        $cfg = New-BaseMlzConfig
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $est['canApproveGoBatch'] | Should -BeTrue
        $est['logAnalyticsOverrunUsd'] | Should -Be 2.76D
        $peLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'privateEndpoint:Standard' })[0]
        $peLine['quantity'] | Should -Be 14
        $dnsLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'privateDnsZone:Zone' })[0]
        $dnsLine['quantity'] | Should -Be 15
        $est['totalCeilingUsd'] | Should -BeGreaterThan 15
    }

    It 'prices usgovvirginia with VPN GW (2 PIPs), NAT GW (/30 prefix), Sentinel, Traffic Analytics, and ADDS (3x CMK VMs + 2x P10 disks)' {
        $cfg = New-BaseMlzConfig @{
            cloud                                = 'usgov'
            location                             = 'usgovvirginia'
            deployBastion                        = $true
            deployWindowsVirtualMachine          = $true
            deployIdentity                       = $true
            deployActiveDirectoryDomainServices  = $true
            addsDomainName                       = 'corp.contoso.us'
            deployHubNatGateway                  = $true
            natGatewayPublicIpPrefixLength       = 30
            deployVpnGateway                     = $true
            vpnGatewaySku                        = 'VpnGw2'
            vpnLocalGatewayIpAddress             = '198.51.100.10'
            vpnLocalAddressPrefixes              = @('10.200.0.0/16')
            deploySentinel                       = $true
            deployNetworkWatcherTrafficAnalytics = $true
            additionalFwPipCount                 = 2
            logStorageSkuName                    = 'Standard_GRS'
        }
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $est['canApproveGoBatch'] | Should -BeTrue
        $fwLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'firewall:Standard' })[0]
        $fwLine['unitPriceUsd'] | Should -Be 1.5625D
        $pipLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'publicIp:Static' })[0]
        $pipLine['quantity'] | Should -Be 7  # 2 AzFW + 2 additional + 1 Bastion + 2 active-active VPN GW
        $cmkLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'cmkTempVm:Standard_D2ds_v5' })[0]
        $cmkLine['quantity'] | Should -Be 3  # Hub + Jumpbox + ADDS
        $diskLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'disk:P10_LRS' })[0]
        $diskLine['quantity'] | Should -Be 2
        $diskLine['unitPriceUsd'] | Should -Be 23.66D
    }

    It 'prices centralus Core lab with NAT GW (/31 prefix) cleanly with zero missing meters' {
        $cfg = New-BaseMlzConfig @{
            location                       = 'centralus'
            deployHubNatGateway            = $true
            natGatewayPublicIpPrefixLength = 31
        }
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $est['canApproveGoBatch'] | Should -BeTrue
        @($est['missingMeters']).Count | Should -Be 0
        $cmkLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'cmkTempVm:Standard_D2ds_v5' })[0]
        $cmkLine['unitPriceUsd'] | Should -Be 0.22D
        $natLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'natGateway:Standard' })[0]
        $natLine['unitPriceUsd'] | Should -Be 0.045D
        $est['totalCeilingUsd'] | Should -BeGreaterThan 15
    }

    It 'fails closed on missing region/meter and stale snapshot (>30 days)' {
        $cfgMiss = New-BaseMlzConfig @{ location = 'westus3' }
        $estMiss = Get-MissionLzCostEstimate -Config $cfgMiss -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estMiss['canApproveGoBatch'] | Should -BeFalse
        @($estMiss['missingMeters']).Count | Should -BeGreaterThan 0

        $estStale = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig) -NowUtc $script:FixedNow.AddDays(45) -RepoRoot $script:TestRepoRoot
        $estStale['isStaleSnapshot'] | Should -BeTrue
        $estStale['canApproveGoBatch'] | Should -BeFalse
    }
}

Describe 'Build-MissionLzFirewallRuleCollectionGroups & New-MissionLzInertParametersFile' {
    It 'preserves deduplicated MLZ-DefaultCollectionGroup, builds commercial & usgov AVD rules with terminateTLS=false and AVD-MonitorToLAW, and rejects wildcards' {
        $commGroups = Build-MissionLzFirewallRuleCollectionGroups -Config (New-BaseMlzConfig) -LawPrivateEndpointIp '10.0.131.10' -RepoRoot $script:TestRepoRoot
        $commGroups.Count | Should -Be 2
        $defRules = $commGroups[0]['properties']['ruleCollections'][0]['rules']
        @($defRules | Where-Object { $_['name'] -eq 'Allow-KV-TCP' }).Count | Should -Be 1

        $avdNet = $commGroups[1]['properties']['ruleCollections'][0]['rules']
        $avdApp = $commGroups[1]['properties']['ruleCollections'][1]['rules']
        (@($avdNet | Where-Object { $_['name'] -eq 'AVD-MonitorToLAW' })[0]['destinationAddresses']) | Should -Be @('10.0.131.10')
        (@($avdNet | Where-Object { $_['name'] -eq 'AVD-RelayedShortpath-TURN' })[0]['destinationAddresses']) | Should -Be @('51.5.0.0/16')
        foreach ($ar in $avdApp) { $ar['terminateTLS'] | Should -BeFalse }

        $govGroups = Build-MissionLzFirewallRuleCollectionGroups -Config (New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovvirginia' }) -RepoRoot $script:TestRepoRoot
        $govNet = $govGroups[1]['properties']['ruleCollections'][0]['rules']
        (@($govNet | Where-Object { $_['name'] -eq 'AVD-RelayedShortpath-TURN' })[0]['destinationAddresses']) | Should -Be @('20.140.236.0/22')
        (@($govNet | Where-Object { $_['name'] -eq 'AVD-KMS' })[0]['destinationFqdns']) | Should -Be @('azkms.core.usgovcloudapi.net')

        $badWildcardCfg = New-BaseMlzConfig @{
            extraFirewallRuleCollectionGroups = @(
                [ordered]@{
                    name       = 'BadGroup'
                    properties = [ordered]@{
                        priority        = 300
                        ruleCollections = @(
                            [ordered]@{
                                name  = 'BadNet'
                                rules = @([ordered]@{ name = 'AllowAll'; ruleType = 'NetworkRule'; destinationAddresses = @('0.0.0.0/0') })
                            }
                        )
                    }
                }
            )
        }
        { Build-MissionLzFirewallRuleCollectionGroups -Config $badWildcardCfg -RepoRoot $script:TestRepoRoot } | Should -Throw '*wildcard/any violation*'
    }

    It 'emits mlzCore inert params (dailyQuotaGb=1, deployDefender=false, lab diag dedup), natGateway 11-segment subnet ID quirk, and vpnGateway without sharedKey' {
        $stageDir = Join-Path $script:SuiteTemp 'inert-params'
        $cfg = New-BaseMlzConfig @{
            deployVpnGateway         = $true
            vpnGatewaySku            = 'VpnGw2'
            vpnLocalGatewayIpAddress = '198.51.100.10'
            vpnLocalAddressPrefixes  = @('10.200.0.0/16')
        }
        $coreFile = New-MissionLzInertParametersFile -Stage 'mlzCore' -Config $cfg -StagingDirectory $stageDir -RepoRoot $script:TestRepoRoot
        $coreDoc = Read-DeployJsonSafe -Path $coreFile -MaxDepth 24
        $cp = $coreDoc['parameters']
        $cp['logAnalyticsWorkspaceCappingDailyQuotaGb']['value'] | Should -Be 1
        $cp['deployDefender']['value'] | Should -BeFalse
        $cp['defenderSkuTier']['value'] | Should -Be 'Free'
        $cp['logStorageSkuName']['value'] | Should -Be 'Standard_LRS'
        $fwDiagCats = @($cp['firewallDiagnosticsLogs']['value'] | ForEach-Object { $_['category'] })
        $fwDiagCats | Should -Contain 'AZFWApplicationRule'
        $fwDiagCats | Should -Not -Contain 'AzureFirewallApplicationRule'

        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $lawId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-ops/providers/Microsoft.OperationalInsights/workspaces/log-mlz01-ops"
        $hubOut = [ordered]@{ hubVirtualNetworkResourceId = $hubVnetId; logAnalyticsWorkspaceResourceId = $lawId }

        $natFile = New-MissionLzInertParametersFile -Stage 'natGateway' -Config $cfg -StagingDirectory $stageDir -DiscoveredHubOutputs $hubOut -RepoRoot $script:TestRepoRoot
        $natDoc = Read-DeployJsonSafe -Path $natFile
        $natDoc['parameters']['hubVirtualNetworkResourceId']['value'] | Should -Be "$hubVnetId/subnets/AzureFirewallSubnet"

        $vpnFile = New-MissionLzInertParametersFile -Stage 'vpnGateway' -Config $cfg -StagingDirectory $stageDir -DiscoveredHubOutputs $hubOut -RepoRoot $script:TestRepoRoot
        $vpnDoc = Read-DeployJsonSafe -Path $vpnFile
        $vpnDoc['parameters']['hubVirtualNetworkResourceId']['value'] | Should -Be $hubVnetId
        $vpnDoc['parameters'].Contains('sharedKey') | Should -BeFalse
    }
}

Describe 'Invoke-MissionLzStage & Export-MissionLzCafBinding' {
    It 'fails Stage 1 hard on LAW dailyQuotaGb read-back mismatch and on Private DNS zone count != 15, and succeeds with all 15 zones + ipconfig-client' {
        $stageOut = Join-Path $script:SuiteTemp 'stage1-test'
        [void](New-HardenedDirectory -Path $stageOut)
        $cfg = New-BaseMlzConfig
        $cpPath = Join-Path $stageOut 'missionlz-checkpoint.json'
        $cpData = [ordered]@{
            schema                 = 'missionlz-checkpoint/v1'
            resolvedConfig         = $cfg
            resolvedConfigDigest   = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg)
            stages                 = [ordered]@{}
            ownershipManifest      = [ordered]@{ deploymentNames = @(); resourceGroups = @(); resourceIds = @() }
            discoveredHubOutputs   = [ordered]@{}
            completedTeardownSteps = @()
        }
        $fakeTpl = Join-Path $stageOut 'mlz.json'
        [System.IO.File]::WriteAllText($fakeTpl, '{"parameters":{}}')
        $checkout = [pscustomobject]@{ VerifiedTemplates = @{ mlzCore = [pscustomobject]@{ FullPath = $fakeTpl } } }
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $azfwId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub"
        $lawId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-ops/providers/Microsoft.OperationalInsights/workspaces/log-mlz01-ops"
        $amplsId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-ops/providers/Microsoft.Insights/privateLinkScopes/ampls-mlz01-ops"

        Mock -ModuleName MissionLzDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName MissionLzDeploy New-AzSubscriptionDeployment {
            [pscustomobject]@{
                ProvisioningState = 'Succeeded'
                Outputs           = @{
                    hubVirtualNetworkResourceId     = @{ Value = $hubVnetId }
                    azureFirewallResourceId         = @{ Value = $azfwId }
                    logAnalyticsWorkspaceResourceId = @{ Value = $lawId }
                    privateLinkScopeResourceId      = @{ Value = $amplsId }
                }
            }
        }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId, $azfwId) } }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzFirewall {
            [pscustomobject]@{
                Name           = 'afw-mlz01-hub'
                FirewallPolicy = [pscustomobject]@{ Id = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/firewallPolicies/afwp-mlz01-hub" }
                IpConfigurations = @(
                    [pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" } }
                )
            }
        }

        # 1. Fail on LAW read-back mismatch
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ RetentionInDays = 30; WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 1.0 } }
        }
        { Invoke-MissionLzStage -Stage 'mlzCore' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs -OutputPath $stageOut -CheckpointPath $cpPath -CheckpointData $cpData -HmacKeyDirectory $script:HmacKeyDir -SleepFn { param($s) } -RepoRoot $script:TestRepoRoot } | Should -Throw '*failed dailyQuotaGb=0.05*'

        # 2. Fail when discovered Private DNS zone count != 15
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ RetentionInDays = 30; WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 0.05 } }
        }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsZone { (New-Mock15DnsZones -SubId $script:SubHub) | Select-Object -First 14 }
        { Invoke-MissionLzStage -Stage 'mlzCore' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs -OutputPath $stageOut -CheckpointPath $cpPath -CheckpointData $cpData -HmacKeyDirectory $script:HmacKeyDir -SleepFn { param($s) } -RepoRoot $script:TestRepoRoot } | Should -Throw '*expected exactly 15 Private DNS zones*'

        # 3. Succeed with all 15 zones
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsZone { New-Mock15DnsZones -SubId $script:SubHub }
        $res = Invoke-MissionLzStage -Stage 'mlzCore' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs -OutputPath $stageOut -CheckpointPath $cpPath -CheckpointData $cpData -HmacKeyDirectory $script:HmacKeyDir -SleepFn { param($s) } -RepoRoot $script:TestRepoRoot
        $res.Status | Should -Be 'Succeeded'
        $res.DiscoveredHubOutputs['nvaIpAddress'] | Should -Be '10.0.128.4'
        $res.DiscoveredHubOutputs['privateDnsZoneResourceIds'].Count | Should -Be 15
    }

    It 'exports C37 keyed strictly on subscription writability (never isLab) and blocks degraded pausePhase or in-repo write' {
        $expDir = Join-Path $script:SuiteTemp 'c37-export'
        [void](New-HardenedDirectory -Path $expDir)

        # isLab=true BUT Hub sub is NOT in AvdApprovedSubscriptions -> MUST be readOnlyPlatformSubscription=true
        $cfgLab = New-BaseMlzConfig @{ isLab = $true; emitCafBindingReadOnlyPlatform = $false }
        $signed = New-SignedMlzCheckpoint -Config $cfgLab -Dir $expDir
        $out1 = Export-MissionLzCafBinding -Config $cfgLab -CheckpointData $signed.Data -OutputPath $expDir -AvdApprovedSubscriptions @($script:SubOther) -RepoRoot $script:TestRepoRoot
        $out1.Binding['bindingOrigin'] | Should -Be 'missionlz'
        $out1.Binding['isLab'] | Should -BeTrue
        $out1.Binding['privateDnsZonesSubscription']['readOnlyPlatformSubscription'] | Should -BeTrue
        $out1.Binding['platformReferences']['privateDnsZoneResourceIds'].Count | Should -Be 15

        # isLab=false BUT Hub sub IS in AvdApprovedSubscriptions -> readOnlyPlatformSubscription=false
        $cfgProd = New-BaseMlzConfig @{ isLab = $false; environmentAbbreviation = 'prod' }
        $out2 = Export-MissionLzCafBinding -Config $cfgProd -CheckpointData $signed.Data -OutputPath $expDir -AvdApprovedSubscriptions @($script:SubHub) -RepoRoot $script:TestRepoRoot
        $out2.Binding['isLab'] | Should -BeFalse
        $out2.Binding['privateDnsZonesSubscription']['readOnlyPlatformSubscription'] | Should -BeFalse

        # Refuses in-repo write without -AllowInRepo
        { Export-MissionLzCafBinding -Config $cfgLab -CheckpointData $signed.Data -OutputPath $script:RepoRoot -RepoRoot $script:TestRepoRoot } | Should -Throw '*inside a git repository*'

        # Refuses degraded pausePhase
        $degradedCp = Read-DeployJsonSafe -RawText ($signed.Data | ConvertTo-Json -Depth 20)
        $degradedCp['pausedState'] = [ordered]@{ pausePhase = 'degraded'; isPaused = $false }
        { Export-MissionLzCafBinding -Config $cfgLab -CheckpointData $degradedCp -OutputPath $expDir -RepoRoot $script:TestRepoRoot } | Should -Throw "*pausePhase is 'degraded'*"
    }
}

Describe 'Invoke-MissionLzPause & Invoke-MissionLzResumePaused Guards' {
    It 'captures all ipConfigurations, enforces typed shared-hub confirmation, and transitions to degraded on IP drift during ResumePaused' {
        $pDir = Join-Path $script:SuiteTemp 'pause-test'
        [void](New-HardenedDirectory -Path $pDir)
        $cfg = New-BaseMlzConfig @{ additionalFwPipCount = 1 }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $pDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $pip1 = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-1"
        $pip2 = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-2"
        $pipMgmt = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-mgmt"

        $script:AllocPipCount = 0
        $mockFw = [pscustomobject]@{
            Name                      = 'afw-mlz01-hub'
            IpConfigurations          = @(
                [pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip1 } },
                [pscustomobject]@{ Name = 'ipconfig-extra1'; PrivateIPAddress = ''; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip2 } }
            )
            ManagementIpConfiguration = [pscustomobject]@{ PublicIPAddress = [pscustomobject]@{ Id = $pipMgmt } }
        }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Allocate -Value { param($v, $pips, $mgmt) $script:AllocPipCount = @($pips).Count }

        Mock -ModuleName MissionLzDeploy Get-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall {
            [pscustomobject]@{
                IpConfigurations = @([pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.9' })
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetwork { [pscustomobject]@{ Name = 'vnet-mlz01-hub' } }
        Mock -ModuleName MissionLzDeploy Get-AzPublicIpAddress { param($Name) [pscustomobject]@{ Name = $Name } }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering {
            @([pscustomobject]@{ Name = 'peer-ext'; RemoteVirtualNetwork = [pscustomobject]@{ Id = "/subscriptions/$($script:SubOther)/resourceGroups/rg-spoke/providers/Microsoft.Network/virtualNetworks/vnet-avd" } })
        }

        # Unattended fails closed on external peering
        { Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubHub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot } | Should -Throw '*shared-hub guard*'

        # Interactive succeeds when typed confirmation matches 'PAUSE SHARED HUB FIREWALL'
        $pRes = Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubHub) -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -PromptFn { param($m) 'PAUSE SHARED HUB FIREWALL' } -RepoRoot $script:TestRepoRoot
        $pRes.ExitCode | Should -Be 0
        $pRes.CapturedIpConfigCount | Should -Be 2
        $pRes.PausePhase | Should -Be 'paused'

        # ResumePaused allocates BOTH client PIPs, detects private IP drift (10.0.128.4 -> 10.0.128.9), and marks degraded
        $rRes = Invoke-MissionLzResumePaused -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubHub) -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $script:AllocPipCount | Should -Be 2
        $rRes.ExitCode | Should -Be 2
        $rRes.PausePhase | Should -Be 'degraded'
        { Export-MissionLzCafBinding -Config $cfg -CheckpointData $rRes.CheckpointData -OutputPath $pDir -RepoRoot $script:TestRepoRoot } | Should -Throw "*pausePhase is 'degraded'*"
    }

    It 'rejects -Force in -Unattended and strips ANSI/bidi when enforcing 10-500 rune ForceRationale' {
        $pDir = Join-Path $script:SuiteTemp 'pause-force'
        [void](New-HardenedDirectory -Path $pDir)
        $cfg = New-BaseMlzConfig @{ isLab = $false; environmentAbbreviation = 'prod' }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $pDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }

        { Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -Force -ForceRationale 'Valid rationale for maintenance window' -Unattended -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*interactive-only*'
        { ConvertTo-MlzSanitizedRationale -Text ("`e[31m" + [char]0x202E + 'short') -MinRunes 10 -MaxRunes 500 } | Should -Throw '*between 10 and 500 Unicode runes*'
    }
}

Describe 'Invoke-MissionLzTeardown Safety Gates & Ordered M.1..M.8 Execution' {
    It 'refuses tag-only teardown, external Connected/Disconnected peerings, external DNS links, and executes M.1..M.8 with NAT detach, Flow Logs before storage, and non-fatal KV purge protection' {
        $tdDir = Join-Path $script:SuiteTemp 'teardown-test'
        [void](New-HardenedDirectory -Path $tdDir)
        $cfg = New-BaseMlzConfig @{ deployHubNatGateway = $true; deployDefender = $false }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $tdDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $natGwId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/natGateways/nat-mlz01-hub"
        $flowLogId = "/subscriptions/$hSub/resourceGroups/NetworkWatcherRG/providers/Microsoft.Network/networkWatchers/NetworkWatcher_eastus2/flowLogs/fl-mlz01-hub"
        $diagStId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Storage/storageAccounts/stmlz01diag"
        $kvId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.KeyVault/vaults/kvmlz01cmk"
        $lawId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-ops/providers/Microsoft.OperationalInsights/workspaces/log-mlz01-ops"

        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }

        # 1. Refuses tag-only / zero deployment-op ownership
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @(); ResourceIds = @() } }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*tag-only teardown is strictly forbidden*'

        # 2. Refuses external Hub peering distinguishing Connected vs Disconnected
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{
                ResourceGroups = @('rg-mlz01-hub', 'rg-mlz01-ops')
                ResourceIds    = @($hubVnetId, $natGwId, $flowLogId, $diagStId, $kvId, $lawId)
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering {
            @(
                [pscustomobject]@{ Id = "$hubVnetId/virtualNetworkPeerings/p-conn"; Name = 'p-conn'; PeeringState = 'Connected'; RemoteVirtualNetwork = [pscustomobject]@{ Id = "/subscriptions/$($script:SubOther)/resourceGroups/rg-avd/providers/Microsoft.Network/virtualNetworks/vnet-avd1" } },
                [pscustomobject]@{ Id = "$hubVnetId/virtualNetworkPeerings/p-disc"; Name = 'p-disc'; PeeringState = 'Disconnected'; RemoteVirtualNetwork = [pscustomobject]@{ Id = "/subscriptions/$($script:SubOther)/resourceGroups/rg-avd/providers/Microsoft.Network/virtualNetworks/vnet-avd2" } }
            )
        }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*Connected*Disconnected*'

        # 3. Refuses external Private DNS VNet link
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink {
            @([pscustomobject]@{ Name = 'ext-link'; VirtualNetworkId = "/subscriptions/$($script:SubOther)/resourceGroups/rg-avd/providers/Microsoft.Network/virtualNetworks/vnet-avd1" })
        }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*external Private DNS VNet links*'

        # 4. Full ordered M.1..M.8 execution: verify NAT detach before NAT delete, Flow Logs before Storage, non-fatal KV PurgeProtectionEnabled
        $script:CallOrder = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Name    = 'vnet-mlz01-hub'
                Subnets = @([pscustomobject]@{ Name = 'AzureFirewallSubnet'; NatGateway = [pscustomobject]@{ Id = $natGwId } })
            }
        }
        Mock -ModuleName MissionLzDeploy Set-AzVirtualNetwork { $script:CallOrder.Add('DetachNatGw') }
        Mock -ModuleName MissionLzDeploy Remove-AzNatGateway { $script:CallOrder.Add('RemoveNatGw') }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Remove-AzNetworkWatcherFlowLog { $script:CallOrder.Add('RemoveFlowLog') }
        Mock -ModuleName MissionLzDeploy Remove-AzOperationalInsightsWorkspace { $script:CallOrder.Add('RemoveLaw') }
        Mock -ModuleName MissionLzDeploy Remove-AzStorageAccount { $script:CallOrder.Add('RemoveStorage') }
        Mock -ModuleName MissionLzDeploy Remove-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                $script:CallOrder.Add('PurgeKvAttempt')
                throw 'Operation failed: PurgeProtectionEnabled is set on this vault.'
            }
            $script:CallOrder.Add('SoftDeleteKv')
        }
        $script:RemovedRgs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        Mock -ModuleName MissionLzDeploy Get-AzResourceGroup {
            param($Name, $Tag)
            if (-not [string]::IsNullOrWhiteSpace($Name)) {
                if ($script:RemovedRgs.Contains($Name)) { return $null }
                return [pscustomobject]@{ ResourceGroupName = $Name; ResourceId = "/subscriptions/$hSub/resourceGroups/$Name"; Tags = @{ 'avdops-lab-run' = 'mlz-lab-01' } }
            }
            $rem = @()
            foreach ($rn in @('rg-mlz01-hub', 'rg-mlz01-ops')) {
                if (-not $script:RemovedRgs.Contains($rn)) {
                    $rem += [pscustomobject]@{ ResourceGroupName = $rn; ResourceId = "/subscriptions/$hSub/resourceGroups/$rn"; Tags = @{ 'avdops-lab-run' = 'mlz-lab-01' } }
                }
            }
            return $rem
        }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceGroup {
            param($Name)
            [void]$script:RemovedRgs.Add($Name)
            $script:CallOrder.Add("RemoveRg:$Name")
        }

        $tdRes = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $tdRes.ExitCode | Should -Be 2
        @($tdRes.ExecutedSteps) | Should -Be @('M.1', 'M.2', 'M.3', 'M.4', 'M.5', 'M.6', 'M.7', 'M.8')
        $script:CallOrder.IndexOf('DetachNatGw') | Should -BeLessThan $script:CallOrder.IndexOf('RemoveNatGw')
        $script:CallOrder.IndexOf('RemoveFlowLog') | Should -BeLessThan $script:CallOrder.IndexOf('RemoveStorage')
        $tdRes.SoftDeletedKeyVaults.Count | Should -Be 1
        $tdRes.SoftDeletedKeyVaults[0]['resourceId'] | Should -Be $kvId
        $tdRes.SoftDeletedKeyVaults[0]['state'] | Should -Be 'softDeletedPurgeProtected'
        $tdRes.SoftDeletedKeyVaults[0]['standingChargeUsd'] | Should -Be 0
        @($tdRes.BlockedResources).Count | Should -Be 1
        @($tdRes.UnexpectedResiduals).Count | Should -Be 0
    }

    It 'enforces vpnGateway [SecureString] sharedKey splatting and external LAW diagnostic / -ForceRemoveExternalPeerings teardown gates' {
        $vDir = Join-Path $script:SuiteTemp 'vpn-and-gates'
        [void](New-HardenedDirectory -Path $vDir)
        $cfg = New-BaseMlzConfig @{
            deployVpnGateway         = $true
            vpnGatewaySku            = 'VpnGw2'
            vpnLocalGatewayIpAddress = '198.51.100.10'
            vpnLocalAddressPrefixes  = @('10.200.0.0/16')
        }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $vDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $fakeTpl = Join-Path $vDir 'vgw.json'
        [System.IO.File]::WriteAllText($fakeTpl, '{"parameters":{"sharedKey":{"type":"securestring"}}}')
        $checkout = [pscustomobject]@{ VerifiedTemplates = @{ vpnGateway = [pscustomobject]@{ FullPath = $fakeTpl } } }

        # Rejects missing or plaintext sharedKey
        { Invoke-MissionLzStage -Stage 'vpnGateway' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs -OutputPath $vDir -CheckpointPath $signed.Path -CheckpointData $signed.Data -SecretParameters @{ sharedKey = 'plaintext-forbidden' } -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*SecureString*'

        # Succeeds with [SecureString] sharedKey and sets virtualNetworkGatewayOnHub=true
        $script:SeenSecureKey = $false
        Mock -ModuleName MissionLzDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName MissionLzDeploy New-AzSubscriptionDeployment {
            param($sharedKey)
            if ($sharedKey -is [System.Security.SecureString]) { $script:SeenSecureKey = $true }
            [pscustomobject]@{ ProvisioningState = 'Succeeded'; Outputs = @{} }
        }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @() } }
        $secKey = ConvertTo-SecureString 'S2S-Psk-Test-999!' -AsPlainText -Force
        $vpnRes = Invoke-MissionLzStage -Stage 'vpnGateway' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs -OutputPath $vDir -CheckpointPath $signed.Path -CheckpointData $signed.Data -SecretParameters @{ sharedKey = $secKey } -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $script:SeenSecureKey | Should -BeTrue
        $vpnRes.DiscoveredHubOutputs['virtualNetworkGatewayOnHub'] | Should -BeTrue

        # Teardown refuses external LAW diagnostic consumer
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId) } }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod {
            [pscustomobject]@{ StatusCode = 200; Content = '{"externalConsumerResourceIds":["/subscriptions/44444444-4444-4444-4444-444444444444/resourceGroups/rg-ext/providers/Microsoft.DesktopVirtualization/hostPools/hp-ext"]}' }
        }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*external diagnostic consumers*'

        # -ForceRemoveExternalPeerings forbidden in -Unattended and requires explicit peering ID list
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        $extPeerId = "$hubVnetId/virtualNetworkPeerings/p-ext"
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering {
            @([pscustomobject]@{ Id = $extPeerId; Name = 'p-ext'; PeeringState = 'Connected'; RemoteVirtualNetwork = [pscustomobject]@{ Id = "/subscriptions/$($script:SubOther)/resourceGroups/rg-avd/providers/Microsoft.Network/virtualNetworks/vnet-avd" } })
        }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -ForceRemoveExternalPeerings -ConfirmedExternalPeeringIds @($extPeerId) -Unattended -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*interactive-only*'
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -ForceRemoveExternalPeerings -ConfirmedExternalPeeringIds @() -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*missing from explicit -ConfirmedExternalPeeringIds*'
    }
}

Describe 'PR #536 Copilot Review Regressions' {
    It 'reads top-level usage fields (firewallDataProcessedGb, sentinelIngestionGb, flowLogsGb, diagStorageGb) in Get-MissionLzCostEstimate' {
        $baseCfg = New-BaseMlzConfig @{ deploySentinel = $true }
        $ovrCfg = New-BaseMlzConfig @{
            deploySentinel          = $true
            firewallDataProcessedGb = 250
            sentinelIngestionGb     = 10
            flowLogsGb              = 50
            diagStorageGb           = 200
        }
        $estBase = Get-MissionLzCostEstimate -Config $baseCfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estOvr = Get-MissionLzCostEstimate -Config $ovrCfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        [decimal]$estOvr['totalCeilingUsd'] | Should -BeGreaterThan ([decimal]$estBase['totalCeilingUsd'])
        ($estOvr['lineItems'] | Where-Object { $_['meterKey'] -eq 'nva:DataProcessed' })['quantity'] | Should -Be 250
        ($estOvr['lineItems'] | Where-Object { $_['meterKey'] -eq 'sentinel:PerGB' })['quantity'] | Should -Be 10
        ($estOvr['lineItems'] | Where-Object { $_['meterKey'] -eq 'flowLogs:PerGB' })['quantity'] | Should -Be 50
        ($estOvr['lineItems'] | Where-Object { $_['meterKey'] -eq 'storage:LRS' })['quantity'] | Should -Be 200
    }

    It 'allows extended horizonHours up to 336 with justification and opt-in, and rejects without justification' {
        $noJustCfg = New-BaseMlzConfig @{ horizonHours = 48; teardownDeadlineUtc = '2026-12-30T22:00:00Z' }
        $rNoJust = Test-MissionLzConfig -Config $noJustCfg -AllowExtendedDeadline -ExtendedDeadlineJustification 'Testing' -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rNoJust.Valid | Should -BeFalse

        $okCfg = New-BaseMlzConfig @{ horizonHours = 48; extendedDeadlineJustification = 'Extended 48h AVD soak validation'; teardownDeadlineUtc = '2026-12-30T22:00:00Z' }
        $rOk = Test-MissionLzConfig -Config $okCfg -AllowExtendedDeadline -ExtendedDeadlineJustification 'Extended 48h AVD soak validation' -RepoRoot $script:TestRepoRoot -NowUtc $script:FixedNow
        $rOk.Valid | Should -BeTrue -Because ($rOk.Errors -join '; ')
    }

    It 'validates initialized, running-stage, paused, and degraded checkpoints against missionlz-checkpoint.schema.json' {
        $cpSchema = Read-DeployJsonSafe -Path (Join-Path $script:SourceDeployDir 'missionlz-checkpoint.schema.json')
        $cfg = New-BaseMlzConfig
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $wce = ConvertTo-MissionLzWrittenCostEstimate -Estimate $est -Config $cfg
        $cp = [ordered]@{
            schema                 = 'missionlz-checkpoint/v1'
            labRunId               = [string]$cfg['labRunId']
            missionLzRef           = [string]$cfg['missionLzRef']
            cloud                  = [string]$cfg['cloud']
            tenantId               = [string]$cfg['tenantId']
            approvedSubscriptions  = [string[]]@($cfg['approvedSubscriptions'])
            isLab                  = $true
            teardownDeadlineUtc    = [string]$cfg['teardownDeadlineUtc']
            startedAtUtc           = '2026-12-28T22:00:00Z'
            resolvedConfig         = $cfg
            resolvedConfigDigest   = ('a' * 64)
            estimateDigest         = [string]$est['estimateDigest']
            writtenCostEstimate    = $wce
            stages                 = @(
                [ordered]@{
                    stage          = 'mlzCore'
                    deploymentName = 'mlz01-core-test01'
                    subscriptionId = $script:SubHub
                    location       = 'eastus2'
                    status         = 'running'
                    startedAtUtc   = '2026-12-28T22:01:00Z'
                }
            )
            ownershipManifest      = [ordered]@{
                subscriptionIds         = [string[]]@($script:SubHub)
                deploymentNames         = [string[]]@('mlz01-core-test01')
                resourceGroupIds        = [string[]]@("/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub")
                resourceIds             = [string[]]@()
                verifiedByDeploymentOps = $true
            }
            pausedState            = [ordered]@{
                isPaused                = $true
                pausePhase              = 'paused'
                wasDeallocated          = $true
                pausedStandingHourlyUsd = 0.25
                driftedPrivateIp        = '10.0.128.9'
            }
            discoveredHubOutputs   = [ordered]@{}
            completedTeardownSteps = @()
        }
        $check = Test-DeployJsonSchema -Data $cp -Schema $cpSchema
        $check.Valid | Should -BeTrue -Because ($check.Errors -join '; ')
    }

    It 'does not mark M.1 complete when Remove-AzResourceLock throws' {
        $mDir = Join-Path $script:SuiteTemp 'm1-fail-test'
        [void](New-HardenedDirectory -Path $mDir)
        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $mDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId) } }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @([pscustomobject]@{ LockId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Authorization/locks/lk1" }) }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceLock { throw 'Simulated RBAC failure removing lock' }

        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*M.1 NOT marked complete*'
        $reloaded = Read-DeployJsonSafe -Path $signed.Path
        @($reloaded['completedTeardownSteps']) | Should -Not -Contain 'M.1'
    }

    It 'forces readOnlyPlatformSubscription=true for subs in readOnlyPlatformSubscriptions even without -AvdApprovedSubscriptions' {
        $roDir = Join-Path $script:SuiteTemp 'ro-c37-test'
        [void](New-HardenedDirectory -Path $roDir)
        $cfg = New-BaseMlzConfig @{
            emitCafBindingReadOnlyPlatform = $false
            readOnlyPlatformSubscriptions  = @($script:SubHub)
            approvedSubscriptions          = @($script:SubHub, $script:SubOther)
        }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $roDir
        $out = Export-MissionLzCafBinding -Config $cfg -CheckpointData $signed.Data -OutputPath $roDir -RepoRoot $script:TestRepoRoot
        $out.Binding['connectivitySubscription']['readOnlyPlatformSubscription'] | Should -BeTrue
        $out.Binding['privateDnsZonesSubscription']['readOnlyPlatformSubscription'] | Should -BeTrue
    }

    It 'runs Invoke-MissionLzDeploy.ps1 -EstimateOnly in a fresh child pwsh process without pre-importing FederalAvdDeploy.psm1' {
        $cliDir = New-MlzTempDir -Prefix 'mlz-cli-smoke-'
        try {
            $cfg = New-BaseMlzConfig @{
                location                       = 'centralus'
                deployHubNatGateway            = $true
                natGatewayPublicIpPrefixLength = 31
            }
            $cfgPath = Join-Path $cliDir 'missionlz-config.json'
            [System.IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
            $rawOut = & pwsh -NoProfile -NonInteractive -File $script:EntryScriptPath -ConfigFile $cfgPath -EstimateOnly -NowUtc $script:FixedNow.ToString('o') 2>&1
            $childExit = $LASTEXITCODE
            $outText = ($rawOut | ForEach-Object { [string]$_ }) -join "`n"
            $childExit | Should -Be 0 -Because "fresh child Invoke-MissionLzDeploy.ps1 failed: $outText"
            $est = $outText | ConvertFrom-Json
            $est.canApproveGoBatch | Should -BeTrue
            @($est.missingMeters).Count | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $cliDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'fails closed on Teardown -Execute when Test-IsLabSubscription returns PSCustomObject Verified=false' {
        $labDir = Join-Path $script:SuiteTemp 'lab-gate-deny-test'
        [void](New-HardenedDirectory -Path $labDir)
        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $labDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $script:SeenUnattendedFlag = $false
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId) } }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription {
            $script:SeenUnattendedFlag = [bool]$Unattended
            [pscustomobject]@{ Verified = $false; Source = 'none' }
        }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*failed out-of-band Test-IsLabSubscription check*'
        $script:SeenUnattendedFlag | Should -BeTrue
    }
}

Describe 'Wave 2A: Preflight Fail-Closed Quotas, Cores, and SKU Restrictions' {
    BeforeEach {
        Mock -ModuleName MissionLzDeploy Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = 'Registered' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceProvider {
            @(
                'Microsoft.Authorization','Microsoft.Compute','Microsoft.KeyVault','Microsoft.ManagedIdentity',
                'Microsoft.Network','Microsoft.OperationalInsights','Microsoft.OperationsManagement','Microsoft.Insights','Microsoft.Security',
                'Microsoft.Storage','Microsoft.PolicyInsights','Microsoft.Resources','Microsoft.SecurityInsights'
            ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
        }
        Mock -ModuleName MissionLzDeploy Get-AzRoleAssignment { @([pscustomobject]@{ RoleDefinitionName = 'Owner' }) }
        Mock -ModuleName MissionLzDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDDSv5Family' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDSv3Family' }; CurrentValue = 0; Limit = 10 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDSv2Family' }; CurrentValue = 0; Limit = 10 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPPrefixes' }; CurrentValue = 0; Limit = 5 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2ds_v5'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2s_v3'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_DS1_v2'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
    }

    It 'fails closed on Get-AzVMUsage / Get-AzNetworkUsage / Get-AzComputeResourceSku exceptions and missing quota entries' {
        $cfg = New-BaseMlzConfig @{ deployHubNatGateway = $true }
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }

        Mock -ModuleName MissionLzDeploy Get-AzVMUsage { throw 'Simulated VM quota API 429' }
        $pf1 = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pf1.Passed | Should -BeFalse
        ($pf1.Errors -join "`n") | Should -Match 'failed to query VM vCPU quotas.*429'

        Mock -ModuleName MissionLzDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDDSv5Family' }; CurrentValue = 0; Limit = 10 })
        }
        $pfCoresMissing = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfCoresMissing.Passed | Should -BeFalse
        ($pfCoresMissing.Errors -join "`n") | Should -Match "Total Regional vCPUs \('cores'\) quota entry not returned"

        Mock -ModuleName MissionLzDeploy Get-AzVMUsage {
            @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 19; Limit = 20 })
        }
        $pfCoresLow = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfCoresLow.Passed | Should -BeFalse
        ($pfCoresLow.Errors -join "`n") | Should -Match "insufficient Total Regional vCPUs \('cores'\)"
        ($pfCoresLow.Errors -join "`n") | Should -Match "VM usage quota entry 'standardDDSv5Family' not returned"

        Mock -ModuleName MissionLzDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDDSv5Family' }; CurrentValue = 0; Limit = 10 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage { @() }
        $pfNetMissing = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfNetMissing.Passed | Should -BeFalse
        ($pfNetMissing.Errors -join "`n") | Should -Match 'PublicIPAddresses quota entry not returned'
        ($pfNetMissing.Errors -join "`n") | Should -Match 'PublicIPPrefixes quota entry not returned'

        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage { throw 'Network usage timeout' }
        $pfNetErr = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfNetErr.Passed | Should -BeFalse
        ($pfNetErr.Errors -join "`n") | Should -Match 'failed to query Network quotas'
    }

    It 'validates SKU existence and Restrictions (NotAvailableForSubscription and all zones restricted) across Hub and Identity' {
        $cfg = New-BaseMlzConfig @{
            deployWindowsVirtualMachine         = $true
            deployLinuxVirtualMachine           = $true
            deployIdentity                      = $true
            deployActiveDirectoryDomainServices = $true
            addsDomainName                      = 'corp.contoso.com'
            identitySubscriptionId              = $script:SubOps
            approvedSubscriptions               = @($script:SubHub, $script:SubOps)
        }
        $ctxs = @{
            $script:SubHub = New-MockMlzContext -SubId $script:SubHub
            $script:SubOps = New-MockMlzContext -SubId $script:SubOps
        }

        # Missing Standard_DS1_v2 and NotAvailableForSubscription on Standard_D2s_v3
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2ds_v5'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2') }) },
                [pscustomobject]@{
                    ResourceType = 'virtualMachines'
                    Name         = 'Standard_D2s_v3'
                    Restrictions = @([pscustomobject]@{ ReasonCode = 'NotAvailableForSubscription'; Type = 'Location' })
                    LocationInfo = @([pscustomobject]@{ Zones = @('1', '2') })
                }
            )
        }
        $pfSku = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfSku.Passed | Should -BeFalse
        ($pfSku.Errors -join "`n") | Should -Match "Standard_DS1_v2.*not available"
        ($pfSku.Errors -join "`n") | Should -Match "Standard_D2s_v3.*NotAvailableForSubscription"

        # All zones restricted on Standard_D2ds_v5
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{
                    ResourceType = 'virtualMachines'
                    Name         = 'Standard_D2ds_v5'
                    LocationInfo = @([pscustomobject]@{ Zones = @('1', '2') })
                    Restrictions = @([pscustomobject]@{ ReasonCode = 'NotAvailableForSubscription'; Type = 'Zone'; RestrictionInfo = [pscustomobject]@{ Zones = @('1', '2') } })
                },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2s_v3'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_DS1_v2'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2') }) }
            )
        }
        $pfZone = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfZone.Passed | Should -BeFalse
        ($pfZone.Errors -join "`n") | Should -Match 'NotAvailableForSubscription|all availability zones restricted'
    }
}

Describe 'Wave 2A: Cost Engine (7 Shared Meters, Overrun Scaling, LA Cap, LivePricing, Pause Monthly Burn)' {
    It 'emits and discloses the 7 shared meters + trafficAnalytics:PerGB10Min, caps LA/Sentinel monthly744hUsd at 31*laDailyGb, and keeps writtenCostEstimate schema-strict' {
        $cfg = New-BaseMlzConfig @{
            horizonHours                          = 4
            logAnalyticsDailyQuotaGb              = 0.05
            deploySentinel                        = $true
            deployHubNatGateway                   = $true
            deployNetworkWatcherTrafficAnalytics  = $true
        }
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $est['canApproveGoBatch'] | Should -BeTrue
        $est['logAnalyticsOverrunUsd'] | Should -Be 7.52D

        $keys = @($est['lineItems'] | ForEach-Object { $_['meterKey'] })
        foreach ($expectedMk in @('privateEndpoint:DataProcessed', 'privateDns:Queries', 'network:InterAzEgress', 'dcr:DropProcessing', 'natGateway:DataProcessed', 'trafficAnalytics:PerGB')) {
            $keys | Should -Contain $expectedMk
        }
        $discKeys = @($est['disclosedMeters'] | ForEach-Object { $_['meterKey'] })
        $discKeys | Should -Contain 'trafficAnalytics:PerGB10Min'
        $discKeys | Should -Contain 'logAnalytics:ExtendedRetention'
        $discKeys | Should -Contain 'logAnalytics:BasicAuxQuery'

        # LA and default Sentinel monthly744hUsd MUST be capped at 31 * 0.05 = 1.55 GB (NOT 186 * 0.05 = 9.3 GB)
        $laLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'logAnalytics:PerGB2018' })[0]
        $laLine['monthly744hUsd'] | Should -Be ([math]::Round(2.76D * 1.55D, 4))
        $sentLine = @($est['lineItems'] | Where-Object { $_['meterKey'] -eq 'sentinel:PerGB' })[0]
        $sentLine['monthly744hUsd'] | Should -Be ([math]::Round(4.76D * 1.55D, 4))

        # UsageAssumptions switches to trafficAnalytics:PerGB10Min and bills ExtendedRetention / BasicAuxQuery when > 0
        $estUa = Get-MissionLzCostEstimate -Config $cfg -UsageAssumptions @{
            trafficAnalytics10Min           = $true
            logAnalyticsExtendedRetentionGb = 10
            logAnalyticsBasicAuxQueryGb     = 5
            privateDnsQueryCount            = 2000000
        } -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $uaKeys = @($estUa['lineItems'] | ForEach-Object { $_['meterKey'] })
        $uaKeys | Should -Contain 'trafficAnalytics:PerGB10Min'
        $uaKeys | Should -Contain 'logAnalytics:ExtendedRetention'
        $uaKeys | Should -Contain 'logAnalytics:BasicAuxQuery'
        (@($estUa['lineItems'] | Where-Object { $_['meterKey'] -eq 'privateDns:Queries' })[0]['quantity']) | Should -Be 2D

        # writtenCostEstimate omits disclosedMeters & liveFallbackReason and passes missionlz-checkpoint.schema.json
        $wce = ConvertTo-MissionLzWrittenCostEstimate -Estimate $est -Config $cfg
        $wce.Contains('disclosedMeters') | Should -BeFalse
        $wce.Contains('liveFallbackReason') | Should -BeFalse
        $cpSchema = Read-DeployJsonSafe -Path (Join-Path $script:SourceDeployDir 'missionlz-checkpoint.schema.json')
        $wceCheck = Test-DeployJsonSchema -Data $wce -Schema $cpSchema['$defs']['writtenCostEstimate'] -RootSchema $cpSchema
        $wceCheck.Valid | Should -BeTrue -Because ($wceCheck.Errors -join '; ')
    }

    It 'scales logAnalyticsOverrunUsd across regions/Sentinel, honors explicit overrides, and resolves $0 usgovarizona InterAzEgress' {
        $estCen = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig @{ location = 'centralus'; deploySentinel = $true }) -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estCen['logAnalyticsOverrunUsd'] | Should -Be 7.98D

        $estVa = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovvirginia'; deploySentinel = $false }) -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estVa['logAnalyticsOverrunUsd'] | Should -Be 2.88D
        $estVaSent = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovvirginia'; deploySentinel = $true }) -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estVaSent['logAnalyticsOverrunUsd'] | Should -Be 8.26D

        if ((Test-Path -LiteralPath (Join-Path $script:TestRepoRoot 'site/deploy/missionlz-retail-prices.snapshot.json')) -or (Test-Path -LiteralPath (Join-Path $script:TestRepoRoot 'contracts/deploy/missionlz-retail-prices.snapshot.json'))) {
            $estAz = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovarizona'; deploySentinel = $true }) -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
            $estAz['canApproveGoBatch'] | Should -BeTrue
            @($estAz['missingMeters']).Count | Should -Be 0
            $estAz['logAnalyticsOverrunUsd'] | Should -Be 8.26D
            (@($estAz['lineItems'] | Where-Object { $_['meterKey'] -eq 'network:InterAzEgress' })[0]['unitPriceUsd']) | Should -Be 0D
        }

        $estOvr = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig @{ logAnalyticsOverrunUsd = 9.25 }) -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estOvr['logAnalyticsOverrunUsd'] | Should -Be 9.25D
        { Get-MissionLzCostEstimate -Config (New-BaseMlzConfig @{ logAnalyticsOverrunUsd = -1 }) -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot } | Should -Throw '*Invalid logAnalyticsOverrunUsd*'
    }

    It 'fails closed canApproveGoBatch=false when a disclosed meter price is missing' {
        $cfg = New-BaseMlzConfig @{ deployNetworkWatcherTrafficAnalytics = $true }
        $badPrices = Get-MissionLzPrices -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $badPrices.Items.Remove('trafficAnalytics:PerGB10Min')
        $est = Get-MissionLzCostEstimate -Config $cfg -PriceData $badPrices -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $est['canApproveGoBatch'] | Should -BeFalse
        @($est['missingMeters']) | Should -Contain 'commercial:eastus2:trafficAnalytics:PerGB10Min'
    }

    It 'supports Get-MissionLzPrices -LivePricing with regional isPrimaryMeterRegion=false fallback, graduated 1M DNS tiers, atomic fallback, and unattended policy' {
        $cfg = New-BaseMlzConfig @{ deployWindowsVirtualMachine = $true }
        $capturedUrls = [System.Collections.Generic.List[string]]::new()
        $okReq = {
            param($url, $handler)
            $capturedUrls.Add($url)
            $decoded = [Uri]::UnescapeDataString($url)
            if ($decoded -match 'Standard_DS1_v2') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $false; armRegionName = 'eastus2'; retailPrice = 0.02; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'DS1_v2 Spot'; meterName = 'DS1_v2 Spot'; productName = 'Virtual Machines Dv2 Series Windows' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $false; armRegionName = 'eastus2'; retailPrice = 0.07; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'DS1_v2'; meterName = 'DS1_v2'; productName = 'Virtual Machines Dv2 Series' },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $false; armRegionName = 'eastus2'; retailPrice = 0.119; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0; skuName = 'DS1_v2'; meterName = 'DS1_v2'; productName = 'Virtual Machines Dv2 Series Windows' }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 6)
                }
            }
            if ($decoded -match 'Hot LRS') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $false; armRegionName = 'eastus2'; retailPrice = 0.0184; unitOfMeasure = '1 GB/Month'; tierMinimumUnits = 0 }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            if ($decoded -match 'Private Queries') {
                return [pscustomobject]@{
                    StatusCode = 200
                    Body       = (@{
                        Items = @(
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.40; unitOfMeasure = '1M'; tierMinimumUnits = 0 },
                            @{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.20; unitOfMeasure = '1M'; tierMinimumUnits = 1000 }
                        )
                        NextPageLink = $null
                    } | ConvertTo-Json -Depth 5)
                }
            }
            $unit = if ($decoded -match 'P10 LRS|Private Zone|HSM-protected') { '1/Month' } elseif ($decoded -match 'Data Retention') { '1 GB/Month' } elseif ($decoded -match 'Data Processed|Transfer Out|Data Emitted|Ingestion|Flow Logs|Traffic Analytics|Search Queries|Pay-as-you-go Analysis') { '1 GB' } else { '1 Hour' }
            $price = if ($decoded -match 'Analytics Logs Data Ingestion') { 2.76 } else { 0.50 }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; armRegionName = 'eastus2'; retailPrice = $price; unitOfMeasure = $unit; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }
        $livePrices = Get-MissionLzPrices -Config $cfg -LivePricing -NowUtc $script:FixedNow -HttpRequester $okReq -RepoRoot $script:TestRepoRoot
        $livePrices.UsedLive | Should -BeTrue
        $livePrices.PriceSource | Should -Be 'azure-retail-prices-live'
        $livePrices.Items['vm:Standard_DS1_v2']['retailPrice'] | Should -Be 0.119D
        $livePrices.Items['storage:LRS']['retailPrice'] | Should -Be 0.0184D
        $livePrices.Items['privateDns:Queries']['retailPrice'] | Should -Be 0.40D
        $capturedUrls[0] | Should -Match "api-version=2023-01-01-preview"
        $capturedUrls[0] | Should -Match "currencyCode='USD'"
        $capturedUrls[0] | Should -Match "meterRegion='primary'"

        # Untrusted NextPageLink triggers atomic snapshot fallback & throws in -Unattended
        $badNextReq = {
            param($url, $handler)
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 1.25; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 })
                    NextPageLink = 'https://evil.example/api/retail/prices'
                } | ConvertTo-Json -Depth 5)
            }
        }
        $fbPrices = Get-MissionLzPrices -Config $cfg -LivePricing -NowUtc $script:FixedNow -HttpRequester $badNextReq -RepoRoot $script:TestRepoRoot
        $fbPrices.UsedLive | Should -BeFalse
        $fbPrices.FallbackReason | Should -Match 'NextPageLink'
        { Get-MissionLzCostEstimate -Config $cfg -LivePricing -Unattended -NowUtc $script:FixedNow -HttpRequester $badNextReq -RepoRoot $script:TestRepoRoot } | Should -Throw '*Unattended -LivePricing fell back*'

        # US Gov stays on snapshot even with -LivePricing -Unattended
        $govCfg = New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovvirginia' }
        $govEst = Get-MissionLzCostEstimate -Config $govCfg -LivePricing -Unattended -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot -WarningAction SilentlyContinue
        $govEst['canApproveGoBatch'] | Should -BeTrue
        $govEst['liveFallbackReason'] | Should -Match 'commercial cloud'
    }

    It 'persists schema-valid pausedStandingMonthlyUsd (fixed monthly + 744h standing hourly, excluding deallocated FW/VMs) in Invoke-MissionLzPause' {
        $pDir = Join-Path $script:SuiteTemp 'pause-monthly-test'
        [void](New-HardenedDirectory -Path $pDir)
        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $pDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $pip1 = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-1"
        $mockFw = [pscustomobject]@{
            Name             = 'afw-mlz01-hub'
            IpConfigurations = @([pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip1 } })
        }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { }
        Mock -ModuleName MissionLzDeploy Get-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall { }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }

        $pRes = Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubHub) -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pRes.PausedStandingHourlyUsd | Should -Be 0.15D   # 14 * 0.01 + 2 * 0.005
        # Fixed monthly: 15*0.50 (7.50) + 1*5.00 (5.00) + 30*0.0184 (0.552) = 13.052 + 744*0.15 (111.60) = 124.65
        $pRes.PausedStandingMonthlyUsd | Should -Be 124.65D
        $pRes.CheckpointData['pausedState']['pausedStandingMonthlyUsd'] | Should -Be 124.65D
        $cpSchema = Read-DeployJsonSafe -Path (Join-Path $script:SourceDeployDir 'missionlz-checkpoint.schema.json')
        $psCheck = Test-DeployJsonSchema -Data $pRes.CheckpointData['pausedState'] -Schema $cpSchema['$defs']['pausedState'] -RootSchema $cpSchema
        $psCheck.Valid | Should -BeTrue -Because ($psCheck.Errors -join '; ')
    }
}

Describe 'Wave 2A: Fail-Closed Teardown M.1-M.8, Defender Multi-Plan, NIC/FlowLog/LAW Sweep & Exit Codes 0/1/2' {
    It 'resets only owned and configured Defender plans + policyAssignments in M.1 and fails closed on errors' {
        $mDir = Join-Path $script:SuiteTemp 'm1-defender-test'
        [void](New-HardenedDirectory -Path $mDir)
        $cfg = New-BaseMlzConfig @{ deployDefender = $true; defenderSkuTier = 'Free'; deployDefenderPlans = @('VirtualMachines', 'KeyVaults') }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $mDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $ownedPlan = "/subscriptions/$hSub/providers/Microsoft.Security/pricings/StorageAccounts"
        $ownedPolicy = "/subscriptions/$hSub/providers/Microsoft.Authorization/policyAssignments/mcsb-mlz"

        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId, $ownedPlan, $ownedPolicy) }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Remove-AzPolicyAssignment { }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod {
            param($Method, $Path)
            if ($Method -eq 'PUT' -and $Path -match 'Microsoft\.Security/pricings/KeyVaults') {
                return [pscustomobject]@{ StatusCode = 403; Content = '{}' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{}' }
        }

        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*M.1 NOT marked complete*'
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'GET' -and $Path -match 'Microsoft\.Security/pricings' } -Times 0
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'PUT' -and $Path -match 'Microsoft\.Security/pricings/StorageAccounts' } -Times 1
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'PUT' -and $Path -match 'Microsoft\.Security/pricings/VirtualMachines' } -Times 1
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'PUT' -and $Path -match 'Microsoft\.Security/pricings/KeyVaults' } -Times 1
        Should -Invoke -ModuleName MissionLzDeploy Remove-AzPolicyAssignment -ParameterFilter { $Id -eq $ownedPolicy } -Times 1
    }

    It 'fails closed on M.3 NIC RBAC failure and M.7 active Key Vault delete failure without marking steps complete' {
        $fDir = Join-Path $script:SuiteTemp 'm3-m7-fail-test'
        [void](New-HardenedDirectory -Path $fDir)
        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $fDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $kvId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.KeyVault/vaults/kvmlz01cmk"

        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId, $kvId) }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @([pscustomobject]@{ Name = 'nic-cmk-1' }) }
        Mock -ModuleName MissionLzDeploy Remove-AzNetworkInterface { throw 'AuthorizationFailed: ScopeLocked' }

        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*M.3 NOT marked complete*'
        $reloaded3 = Read-DeployJsonSafe -Path $signed.Path
        @($reloaded3['completedTeardownSteps']) | Should -Contain 'M.1'
        @($reloaded3['completedTeardownSteps']) | Should -Contain 'M.2'
        @($reloaded3['completedTeardownSteps']) | Should -Not -Contain 'M.3'

        # Now let M.3..M.6 pass and fail active Key Vault delete in M.7; verify -InRemovedState purge is NOT called
        Mock -ModuleName MissionLzDeploy Remove-AzNetworkInterface { }
        Mock -ModuleName MissionLzDeploy Remove-AzFirewall { }
        Mock -ModuleName MissionLzDeploy Remove-AzFirewallPolicy { }
        Mock -ModuleName MissionLzDeploy Remove-AzPublicIpAddress { }
        Mock -ModuleName MissionLzDeploy Remove-AzStorageAccount { }
        Mock -ModuleName MissionLzDeploy Remove-AzPrivateEndpoint { }
        Mock -ModuleName MissionLzDeploy Remove-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) { return }
            throw 'AuthorizationFailed removing active Key Vault'
        }
        { Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot } | Should -Throw '*M.7 NOT marked complete*'
        Should -Invoke -ModuleName MissionLzDeploy Remove-AzKeyVault -ParameterFilter { $InRemovedState -eq $true } -Times 0
        $reloaded7 = Read-DeployJsonSafe -Path $signed.Path
        @($reloaded7['completedTeardownSteps']) | Should -Not -Contain 'M.7'
    }

    It 'returns ExitCode 0 on clean purge, ExitCode 1 on NIC .Tag residual or HSM residual, and ExitCode 2 on resumed M.7 with redacted CLI warnings' {
        $swDir = Join-Path $script:SuiteTemp 'sweep-exit-codes'
        [void](New-HardenedDirectory -Path $swDir)
        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $swDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $kvId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.KeyVault/vaults/kvmlz01clean"
        $hsmId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.KeyVault/managedHSMs/hsmmlz01"

        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId, $kvId, $hsmId) }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName MissionLzDeploy Remove-AzKeyVault { }
        Mock -ModuleName MissionLzDeploy Remove-AzKeyVaultManagedHsm { }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceGroup { }

        # 1. Clean purge -> ExitCode 0
        $res0 = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $res0.ExitCode | Should -Be 0
        @($res0.UnexpectedResiduals).Count | Should -Be 0
        @($res0.BlockedResources).Count | Should -Be 0

        # 2. Residual NIC using singular .Tag (PSNetworkInterface) + soft-deleted Managed HSM -> ExitCode 1
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface {
            @([pscustomobject]@{ Name = 'nic-orphan'; Id = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/networkInterfaces/nic-orphan"; Tag = @{ 'avdops-lab-run' = 'mlz-lab-01' } })
        }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm {
            param($InRemovedState)
            if ($InRemovedState) { @([pscustomobject]@{ Name = 'hsmmlz01' }) }
        }
        $res1 = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $res1.ExitCode | Should -Be 1
        ($res1.UnexpectedResiduals -join "`n") | Should -Match 'nic-orphan'
        ($res1.UnexpectedResiduals -join "`n") | Should -Match 'soft-deleted-hsm:hsmmlz01'

        # 3. Resumed teardown where M.7 already completed seeds keyVaultsPurgeProtected -> ExitCode 2 & CLI forwards redacted warning
        $resumedDir = Join-Path $script:SuiteTemp 'sweep-resumed-m7'
        [void](New-HardenedDirectory -Path $resumedDir)
        $signed2 = New-SignedMlzCheckpoint -Config $cfg -Dir $resumedDir -Extra @{
            completedTeardownSteps = @('M.1', 'M.2', 'M.3', 'M.4', 'M.5', 'M.6', 'M.7', 'M.8')
            keyVaultsPurgeProtected = @(
                [ordered]@{
                    vaultName         = 'kvmlz01pp'
                    resourceGroupName = 'rg-mlz01-hub'
                    subscriptionId    = $hSub
                    resourceId        = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.KeyVault/vaults/kvmlz01pp"
                    state             = 'softDeletedPurgeProtected'
                    standingChargeUsd = 0
                }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) { @([pscustomobject]@{ VaultName = 'kvmlz01pp' }) }
        }
        $res2 = Invoke-MissionLzTeardown -CheckpointPath $signed2.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $res2.ExitCode | Should -Be 2
        ($res2.BlockedResources -is [object[]]) | Should -BeTrue
        $res2.BlockedResources.Count | Should -Be 1
        $res2.BlockedResources[0]['state'] | Should -Be 'softDeletedPurgeProtected'

        Mock -ModuleName MissionLzDeploy Initialize-DeployAzContext { New-MockMlzContext -SubId $hSub }
        $cliWarns = @()
        $cliExit = Invoke-MissionLzCli -ParameterSetName 'Teardown' -Resume $signed2.Path -TenantId $script:TenantId `
            -ApprovedSubscriptions @($hSub) -Teardown -Execute -DiscardLastCopy -Unattended `
            -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot -WarningVariable cliWarns -WarningAction SilentlyContinue
        $cliExit | Should -Be 2
        ($cliWarns -join "`n") | Should -Match 'MissionLZ teardown exited 2'
        ($cliWarns -join "`n") | Should -Not -Match $hSub
    }

    It 'succeeds end-to-end teardown with deployDefender = true and deployDefenderPlans without $plan variable collision' {
        $defDir = Join-Path $script:SuiteTemp 'defender-full-teardown'
        [void](New-HardenedDirectory -Path $defDir)
        $cfg = New-BaseMlzConfig @{ deployDefender = $true; defenderSkuTier = 'Free'; deployDefenderPlans = @('VirtualMachines', 'KeyVaults') }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $defDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $ownedPolicy = "/subscriptions/$hSub/providers/Microsoft.Authorization/policyAssignments/mcsb-mlz"

        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId, $ownedPolicy) }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Remove-AzPolicyAssignment { }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceGroup { }

        $resDef = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $resDef.ExitCode | Should -Be 0
        ($resDef.Plan -is [System.Collections.IDictionary]) | Should -BeTrue
        $resDef.ExecutedSteps | Should -Contain 'M.1'
        $resDef.ExecutedSteps | Should -Contain 'M.8'
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'GET' -and $Path -match 'Microsoft\.Security/pricings' } -Times 0
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'PUT' -and $Path -match 'Microsoft\.Security/pricings/VirtualMachines' } -Times 1
        Should -Invoke -ModuleName MissionLzDeploy Invoke-AzRestMethod -ParameterFilter { $Method -eq 'PUT' -and $Path -match 'Microsoft\.Security/pricings/KeyVaults' } -Times 1
    }

    It 'preserves HMAC integrity across Save-MissionLzCheckpoint -> Read-DeployJsonSafe -> Assert-MissionLzCheckpointIntegrity with decimal scales and Pause -> Teardown roundtrip' {
        $hmacDir = Join-Path $script:SuiteTemp 'hmac-roundtrip'
        [void](New-HardenedDirectory -Path $hmacDir)
        $cfg = New-BaseMlzConfig @{ deployBastion = $true }
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $writtenEst = ConvertTo-MissionLzWrittenCostEstimate -Estimate $est -Config $cfg

        # Direct Save-MissionLzCheckpoint roundtrip with explicit [decimal]0 / [decimal]12.50 / rounded scale
        $decPath = Join-Path $hmacDir 'decimal-hmac-test.json'
        $decCp = [ordered]@{
            schema         = 'missionlz-checkpoint/v1'
            resolvedConfig = $cfg
            resolvedConfigDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg)
            estimateDigest = [string]$est['estimateDigest']
            writtenCostEstimate = [ordered]@{
                zeroVal    = [decimal]0
                halfVal    = [decimal]12.50
                scaledVal  = [math]::Round([decimal]1.20, 2)
            }
        }
        [void](Save-MissionLzCheckpoint -CheckpointPath $decPath -CheckpointData $decCp -OutputPath $hmacDir -HmacKeyDirectory $script:HmacKeyDir)
        $decReloaded = Read-DeployJsonSafe -Path $decPath
        { Assert-MissionLzCheckpointIntegrity -CheckpointData $decReloaded -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubHub) -HmacKeyDirectory $script:HmacKeyDir } | Should -Not -Throw

        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $hmacDir -Extra @{
            writtenCostEstimate = $writtenEst
            estimateDigest      = [string]$est['estimateDigest']
        }
        $reloaded = Read-DeployJsonSafe -Path $signed.Path
        { Assert-MissionLzCheckpointIntegrity -CheckpointData $reloaded -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubHub) -HmacKeyDirectory $script:HmacKeyDir } | Should -Not -Throw

        # End-to-end Pause -> disk reload -> integrity check -> Teardown roundtrip
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $fwId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01"
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $pipId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-mlz01-afw"
        $snetId = "$hubVnetId/subnets/AzureFirewallSubnet"

        Mock -ModuleName MissionLzDeploy Get-AzFirewall {
            $obj = [pscustomobject]@{
                Id               = $fwId
                IpConfigurations = @([pscustomobject]@{
                    Name             = 'ipconfig-client'
                    PublicIPAddress  = [pscustomobject]@{ Id = $pipId }
                    Subnet           = [pscustomobject]@{ Id = $snetId }
                    PrivateIPAddress = '10.0.128.4'
                })
            }
            $obj | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { }
            return $obj
        }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall { }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hubVnetId, $fwId) }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName MissionLzDeploy Remove-AzFirewall { }
        Mock -ModuleName MissionLzDeploy Remove-AzVirtualNetwork { }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceGroup { }

        $pauseRes = Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId `
            -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pauseRes.ExitCode | Should -Be 0

        $reloadedAfterPause = Read-DeployJsonSafe -Path $signed.Path
        { Assert-MissionLzCheckpointIntegrity -CheckpointData $reloadedAfterPause -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -HmacKeyDirectory $script:HmacKeyDir } | Should -Not -Throw

        $tdAfterPause = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId `
            -ApprovedSubscriptions @($hSub) -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $tdAfterPause.ExitCode | Should -Be 0
    }

    It 'does not delete unowned NICs in shared RGs inferred only from child ResourceIds while deleting owned NICs in M.3' {
        $nicDir = Join-Path $script:SuiteTemp 'm3-shared-rg-nics'
        [void](New-HardenedDirectory -Path $nicDir)
        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $nicDir
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $hSub = $script:SubHub
        $sharedRg = 'rg-shared-net'
        $createdRg = 'rg-mlz01-hub'
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/$sharedRg/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $ownedNicId = "/subscriptions/$hSub/resourceGroups/$sharedRg/providers/Microsoft.Network/networkInterfaces/nic-owned-id"
        $taggedNicId = "/subscriptions/$hSub/resourceGroups/$sharedRg/providers/Microsoft.Network/networkInterfaces/nic-owned-tag"
        $unownedSharedNicId = "/subscriptions/$hSub/resourceGroups/$sharedRg/providers/Microsoft.Network/networkInterfaces/nic-other-team"
        $createdRgNicId = "/subscriptions/$hSub/resourceGroups/$createdRg/providers/Microsoft.Network/networkInterfaces/nic-in-created-rg"
        $foreignInCreatedRgId = "/subscriptions/$hSub/resourceGroups/$createdRg/providers/Microsoft.Network/networkInterfaces/nic-foreign-tag"

        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            # Note: $sharedRg is inferred ONLY via child ResourceIds ($hubVnetId, $ownedNicId), NOT CreatedResourceGroups
            [pscustomobject]@{
                ResourceGroups = @($createdRg)
                ResourceIds    = @($hubVnetId, $ownedNicId)
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceGroup { }
        Mock -ModuleName MissionLzDeploy Remove-AzVirtualNetwork { }
        $deletedNicLog = Join-Path $nicDir 'deleted-nics.txt'
        [System.IO.File]::WriteAllText($deletedNicLog, '', [System.Text.UTF8Encoding]::new($false))
        $env:MLZ_TEST_DELETED_NICS_LOG = $deletedNicLog
        try {
            Mock -ModuleName MissionLzDeploy Remove-AzNetworkInterface {
                param($Name)
                Add-Content -LiteralPath $env:MLZ_TEST_DELETED_NICS_LOG -Value $Name
            }
            Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface {
                param($ResourceGroupName)
                $gone = @(Get-Content -LiteralPath $env:MLZ_TEST_DELETED_NICS_LOG -ErrorAction SilentlyContinue)
                if ($ResourceGroupName -eq $sharedRg) {
                    return @(
                        [pscustomobject]@{ Name = 'nic-owned-id'; Id = $ownedNicId },
                        [pscustomobject]@{ Name = 'nic-owned-tag'; Id = $taggedNicId; Tag = @{ 'avdops-lab-run' = 'mlz-lab-01' } },
                        [pscustomobject]@{ Name = 'nic-other-team'; Id = $unownedSharedNicId }
                    ) | Where-Object { $gone -notcontains $_.Name }
                }
                if ($ResourceGroupName -eq $createdRg) {
                    return @(
                        [pscustomobject]@{ Name = 'nic-in-created-rg'; Id = $createdRgNicId },
                        [pscustomobject]@{ Name = 'nic-foreign-tag'; Id = $foreignInCreatedRgId; Tags = @{ 'avdops-lab-run' = 'other-run-99' } }
                    ) | Where-Object { $gone -notcontains $_.Name }
                }
                return @()
            }

            $res = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts $ctxs -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
            $res.ExitCode | Should -Be 0
            Should -Invoke -ModuleName MissionLzDeploy Remove-AzNetworkInterface -ParameterFilter { $Name -eq 'nic-owned-id' } -Times 1
            Should -Invoke -ModuleName MissionLzDeploy Remove-AzNetworkInterface -ParameterFilter { $Name -eq 'nic-owned-tag' } -Times 1
            Should -Invoke -ModuleName MissionLzDeploy Remove-AzNetworkInterface -ParameterFilter { $Name -eq 'nic-in-created-rg' } -Times 1
            Should -Invoke -ModuleName MissionLzDeploy Remove-AzNetworkInterface -ParameterFilter { $Name -eq 'nic-other-team' } -Times 0
            Should -Invoke -ModuleName MissionLzDeploy Remove-AzNetworkInterface -ParameterFilter { $Name -eq 'nic-foreign-tag' } -Times 0
        }
        finally {
            Remove-Item Env:MLZ_TEST_DELETED_NICS_LOG -ErrorAction SilentlyContinue
        }
    }

    It 'fails closed in Invoke-MissionLzPause before deallocating VMs or Azure Firewall when standing pricing is tampered or missing' {
        $failPauseDir = Join-Path $script:SuiteTemp 'pause-fail-before-dealloc'
        [void](New-HardenedDirectory -Path $failPauseDir)
        $hSub = $script:SubHub
        $vmId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-adds/providers/Microsoft.Compute/virtualMachines/vm-dc-01"
        $fwId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01"
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $pip1 = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-1"

        $cfg = New-BaseMlzConfig
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $failPauseDir -Extra @{
            ownershipManifest = [ordered]@{ resourceIds = @($vmId, $fwId) }
        }
        $ctxs = @{ $hSub = New-MockMlzContext -SubId $hSub }

        $script:DeallocCalled = $false
        $mockFw = [pscustomobject]@{
            Name             = 'afw-mlz01'
            IpConfigurations = @([pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip1 } })
        }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { $script:DeallocCalled = $true }
        Mock -ModuleName MissionLzDeploy Get-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall { }
        Mock -ModuleName MissionLzDeploy Stop-AzVM { }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }

        # 1. Tampered lockfile under -ContractRoot fails closed BEFORE Stop-AzVM / Deallocate() / Set-AzFirewall
        $tamperRoot = Join-Path $failPauseDir 'tamper-croot'
        [void][System.IO.Directory]::CreateDirectory($tamperRoot)
        $realDeployDir = $script:SourceDeployDir
        foreach ($fn in @('missionlz-contract.json', 'missionlz-contract.lock.json', 'missionlz-retail-prices.snapshot.json', 'missionlz-retail-prices.lock.json', 'missionlz-config.schema.json', 'missionlz-checkpoint.schema.json', 'caf-binding.schema.json')) {
            Copy-Item -LiteralPath (Join-Path $realDeployDir $fn) -Destination (Join-Path $tamperRoot $fn)
        }
        $snapPath = Join-Path $tamperRoot 'missionlz-retail-prices.snapshot.json'
        $origSnap = [System.IO.File]::ReadAllText($snapPath)
        [System.IO.File]::WriteAllText($snapPath, ($origSnap.TrimEnd() + " `n"), [System.Text.UTF8Encoding]::new($false))

        { Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -ContractRoot $tamperRoot } | Should -Throw '*E_CONTRACT_INTEGRITY*'
        $script:DeallocCalled | Should -BeFalse
        Should -Invoke -ModuleName MissionLzDeploy Stop-AzVM -Times 0
        Should -Invoke -ModuleName MissionLzDeploy Set-AzFirewall -Times 0
        (Read-DeployJsonSafe -Path $signed.Path).Contains('pausedState') | Should -BeFalse

        # 2. Missing non-deallocated standing meter price (privateEndpoint:Standard) fails closed BEFORE Stop-AzVM / Deallocate()
        $incompletePricesPath = Join-Path $failPauseDir 'incomplete-prices.json'
        $snapObj = Read-DeployJsonSafe -Path (Join-Path $realDeployDir 'missionlz-retail-prices.snapshot.json')
        $snapObj['items'] = @($snapObj['items'] | Where-Object { [string]$_['meterKey'] -ne 'privateEndpoint:Standard' })
        [System.IO.File]::WriteAllText($incompletePricesPath, ($snapObj | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))

        { Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot -RetailPricesPath $incompletePricesPath } | Should -Throw '*standing-burn meter*privateEndpoint:Standard*'
        $script:DeallocCalled | Should -BeFalse
        Should -Invoke -ModuleName MissionLzDeploy Stop-AzVM -Times 0
        Should -Invoke -ModuleName MissionLzDeploy Set-AzFirewall -Times 0
        (Read-DeployJsonSafe -Path $signed.Path).Contains('pausedState') | Should -BeFalse
    }
}

Describe 'Wave 2A: -ContractRoot Dual-Layout, Lockfile Verification, Help Parity & $0 Child-pwsh CLI' {
    It 'supports repo-shaped and flat vendored -ContractRoot layouts and fails closed on missing or tampered lockfiles' {
        $realDeployDir = $script:SourceDeployDir
        $mlzFiles = @(
            'missionlz-contract.json', 'missionlz-contract.lock.json',
            'missionlz-retail-prices.snapshot.json', 'missionlz-retail-prices.lock.json',
            'missionlz-config.schema.json', 'missionlz-checkpoint.schema.json', 'caf-binding.schema.json'
        )

        # 1. Repo-shaped ContractRoot
        $repoShaped = Join-Path $script:SuiteTemp 'croot-repo'
        $rsDeploy = Join-Path $repoShaped 'site/deploy'
        [void][System.IO.Directory]::CreateDirectory($rsDeploy)
        foreach ($fn in $mlzFiles) {
            Copy-Item -LiteralPath (Join-Path $realDeployDir $fn) -Destination (Join-Path $rsDeploy $fn)
        }
        $bRepo = Get-MissionLzContract -ContractRoot $repoShaped
        $bRepo.Contract['schema'] | Should -Be 'avdops-missionlz-contract/v1'
        $estRepo = Get-MissionLzCostEstimate -Config (New-BaseMlzConfig) -NowUtc $script:FixedNow -ContractRoot $repoShaped
        $estRepo['canApproveGoBatch'] | Should -BeTrue

        # 2. Flat vendored ContractRoot
        $flatRoot = Join-Path $script:SuiteTemp 'croot-flat'
        [void][System.IO.Directory]::CreateDirectory($flatRoot)
        foreach ($fn in $mlzFiles) {
            Copy-Item -LiteralPath (Join-Path $realDeployDir $fn) -Destination (Join-Path $flatRoot $fn)
        }
        $bFlat = Get-MissionLzContract -ContractRoot $flatRoot
        $bFlat.Contract['schema'] | Should -Be 'avdops-missionlz-contract/v1'
        $cfgRes = Test-MissionLzConfig -Config (New-BaseMlzConfig) -ContractRoot $flatRoot -NowUtc $script:FixedNow
        $cfgRes.Valid | Should -BeTrue
        $rcgs = Build-MissionLzFirewallRuleCollectionGroups -Config (New-BaseMlzConfig) -ContractRoot $flatRoot
        $rcgs.Count | Should -Be 2

        # 3. Fail closed on tampered JSON (SHA-256 mismatch), CR byte injection, and missing lockfile
        $tamperDir = Join-Path $script:SuiteTemp 'croot-tamper'
        Copy-Item -LiteralPath $flatRoot -Destination $tamperDir -Recurse
        $tContract = Join-Path $tamperDir 'missionlz-contract.json'
        $origBytes = [System.IO.File]::ReadAllBytes($tContract)
        $tamperedText = ([System.Text.Encoding]::UTF8.GetString($origBytes)).TrimEnd() + " `n"
        [System.IO.File]::WriteAllText($tContract, $tamperedText, [System.Text.UTF8Encoding]::new($false))
        { Get-MissionLzContract -ContractRoot $tamperDir } | Should -Throw '*E_CONTRACT_INTEGRITY*'

        # CR byte rejection
        $crDir = Join-Path $script:SuiteTemp 'croot-cr'
        Copy-Item -LiteralPath $flatRoot -Destination $crDir -Recurse
        $crText = ([System.IO.File]::ReadAllText((Join-Path $crDir 'missionlz-contract.json'))) -replace "`n", "`r`n"
        [System.IO.File]::WriteAllText((Join-Path $crDir 'missionlz-contract.json'), $crText, [System.Text.UTF8Encoding]::new($false))
        { Get-MissionLzContract -ContractRoot $crDir } | Should -Throw '*CR bytes*'

        # Missing lockfile
        $noLockDir = Join-Path $script:SuiteTemp 'croot-nolock'
        Copy-Item -LiteralPath $flatRoot -Destination $noLockDir -Recurse
        Remove-Item -LiteralPath (Join-Path $noLockDir 'missionlz-retail-prices.lock.json') -Force
        { Get-MissionLzContract -ContractRoot $noLockDir } | Should -Throw '*E_CONTRACT_INTEGRITY*'

        # Mid-process tampering after initial cached load still fails closed without -ForceReload
        $midTamperDir = Join-Path $script:SuiteTemp 'croot-mid-tamper'
        Copy-Item -LiteralPath $flatRoot -Destination $midTamperDir -Recurse
        $cachedLoad = Get-MissionLzContract -ContractRoot $midTamperDir
        $cachedLoad.Contract['schema'] | Should -Be 'avdops-missionlz-contract/v1'
        $midSnap = Join-Path $midTamperDir 'missionlz-retail-prices.snapshot.json'
        $midSnapOrig = [System.IO.File]::ReadAllText($midSnap)
        [System.IO.File]::WriteAllText($midSnap, ($midSnapOrig.TrimEnd() + " `n"), [System.Text.UTF8Encoding]::new($false))
        { Get-MissionLzContract -ContractRoot $midTamperDir } | Should -Throw '*E_CONTRACT_INTEGRITY*'
    }

    It 'runs $0 child pwsh Invoke-MissionLzDeploy.ps1 -EstimateOnly with -ContractRoot and -LivePricing on usgovarizona, and passes Check-PsHelpParity.ps1' {
        $helpParityScript = Join-Path $script:RepoRoot 'scripts/ops/Check-PsHelpParity.ps1'
        if (Test-Path -LiteralPath $helpParityScript -PathType Leaf) {
            $parityOut = & pwsh -NoProfile -File $helpParityScript -Root $script:RepoRoot -EntryPoints 'scripts/ops/Check-PsHelpParity.ps1,scripts/deploy/Invoke-MissionLzDeploy.ps1'
            $LASTEXITCODE | Should -Be 0 -Because ($parityOut -join "`n")
        }
        else {
            $t = $null; $e = $null
            $sAst = [System.Management.Automation.Language.Parser]::ParseFile($script:EntryScriptPath, [ref]$t, [ref]$e)
            @($e).Count | Should -Be 0
            $hdrEnd = if ($sAst.ParamBlock) { $sAst.ParamBlock.Extent.StartOffset } else { $sAst.Extent.Text.Length }
            $hdrText = $sAst.Extent.Text.Substring(0, $hdrEnd)
            $hdrText | Should -Not -Match '(?m)^[ \t]*#[^\r\n]*\r?\n[ \t]*<#'
            $helpObj = Get-Help -Name $script:EntryScriptPath -Full
            $syn = ("$($helpObj.Synopsis)").Trim()
            $syn | Should -Not -BeNullOrEmpty
            $syn | Should -Not -Match '\.ps1(\s|$)'
            $declared = @($sAst.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            $rawDocParams = @([regex]::Matches($hdrText, '(?im)^\s*\.PARAMETER\s+([A-Za-z0-9_]+)') | ForEach-Object { $_.Groups[1].Value })
            $helpMap = @{}
            foreach ($hp in @($helpObj.parameters.parameter)) { $helpMap["$($hp.name)"] = $hp }
            foreach ($pname in $declared) {
                ($rawDocParams -contains $pname) | Should -BeTrue -Because "Invoke-MissionLzDeploy.ps1 missing .PARAMETER $pname"
                $helpMap.ContainsKey($pname) | Should -BeTrue -Because "Invoke-MissionLzDeploy.ps1 Get-Help missing $pname"
            }
            foreach ($dp in $rawDocParams) {
                ($declared -contains $dp) | Should -BeTrue -Because "Invoke-MissionLzDeploy.ps1 orphaned .PARAMETER $dp"
            }
        }

        $flatCli = New-MlzTempDir -Prefix 'mlz-croot-cli-'
        try {
            $realDeployDir = $script:SourceDeployDir
            foreach ($fn in @(
                'missionlz-contract.json', 'missionlz-contract.lock.json',
                'missionlz-retail-prices.snapshot.json', 'missionlz-retail-prices.lock.json',
                'missionlz-config.schema.json', 'missionlz-checkpoint.schema.json', 'caf-binding.schema.json'
            )) {
                Copy-Item -LiteralPath (Join-Path $realDeployDir $fn) -Destination (Join-Path $flatCli $fn)
            }
            $cfg = New-BaseMlzConfig @{
                cloud          = 'usgov'
                location       = 'usgovarizona'
                deploySentinel = $true
            }
            $cfgPath = Join-Path $flatCli 'missionlz-config.json'
            [System.IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))

            $rawOut = & pwsh -NoProfile -NonInteractive -Command "& '$($script:EntryScriptPath)' -ConfigFile '$cfgPath' -ContractRoot '$flatCli' -EstimateOnly -LivePricing -NowUtc '$($script:FixedNow.ToString('o'))' 3>`$null"
            $LASTEXITCODE | Should -Be 0
            $est = (($rawOut | ForEach-Object { [string]$_ }) -join "`n") | ConvertFrom-Json
            $est.canApproveGoBatch | Should -BeTrue
            $est.logAnalyticsOverrunUsd | Should -Be 8.26
            @($est.missingMeters).Count | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $flatCli -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'MissionLZ CLI Context Binding, Pause/Resume Real-SDK & AST Guards' {
    It 'passes mandatory -LabRunId to Initialize-DeployAzContext for single-sub lab and multi-sub non-lab configs' {
        $cliDir = New-MlzTempDir -Prefix 'mlz-cli-ctx-'
        try {
            $script:CapturedCtxCalls = [System.Collections.Generic.List[hashtable]]::new()
            Mock -ModuleName MissionLzDeploy Initialize-DeployAzContext {
                param($LabRunId, $SubscriptionId, $TenantId, $Cloud, [switch]$HeadlessDeviceCode)
                $script:CapturedCtxCalls.Add(@{ LabRunId = $LabRunId; SubscriptionId = $SubscriptionId })
                return (New-MockMlzContext -SubId $SubscriptionId)
            }
            Mock -ModuleName MissionLzDeploy Test-MissionLzPreflight {
                return [pscustomobject]@{ Passed = $true; Errors = @() }
            }

            # Case 1: single-sub lab config with explicit labRunId
            $singleCfg = New-BaseMlzConfig @{ labRunId = 'mlz-single-lab' }
            $singlePath = Join-Path $cliDir 'single.json'
            [System.IO.File]::WriteAllText($singlePath, ($singleCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
            $rc1 = Invoke-MissionLzCli -ParameterSetName 'Config' -ConfigFile $singlePath -PreflightOnly -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
            $rc1 | Should -Be 0
            $script:CapturedCtxCalls.Count | Should -Be 1
            $script:CapturedCtxCalls[0].LabRunId | Should -Be 'mlz-single-lab'
            $script:CapturedCtxCalls[0].SubscriptionId | Should -Be $script:SubHub

            # Case 2: multi-sub non-lab config without labRunId -> distinct suffixed LabRunId per sub
            $script:CapturedCtxCalls.Clear()
            $multiCfg = New-BaseMlzConfig @{
                isLab                    = $false
                environmentAbbreviation  = 'prod'
                hubSubscriptionId        = $script:SubHub
                operationsSubscriptionId = $script:SubOps
                approvedSubscriptions    = @($script:SubHub, $script:SubOps)
            }
            $multiCfg.Remove('labRunId')
            $multiCfg.Remove('teardownDeadlineUtc')
            $multiPath = Join-Path $cliDir 'multi.json'
            [System.IO.File]::WriteAllText($multiPath, ($multiCfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
            $rc2 = Invoke-MissionLzCli -ParameterSetName 'Config' -ConfigFile $multiPath -PreflightOnly -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
            $rc2 | Should -Be 0
            $script:CapturedCtxCalls.Count | Should -Be 2
            $expectedHubId = "mlz-mlz01-$($script:SubHub.ToLowerInvariant())"
            $expectedOpsId = "mlz-mlz01-$($script:SubOps.ToLowerInvariant())"
            @($script:CapturedCtxCalls | ForEach-Object { $_.LabRunId }) | Should -Contain $expectedHubId
            @($script:CapturedCtxCalls | ForEach-Object { $_.LabRunId }) | Should -Contain $expectedOpsId
            ($script:CapturedCtxCalls[0].LabRunId -cne $script:CapturedCtxCalls[1].LabRunId) | Should -BeTrue
        }
        finally {
            Remove-Item -LiteralPath $cliDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'skips already-deleted VMs (such as deleted CMK temp VMs) in ownershipManifest.resourceIds during Invoke-MissionLzPause' {
        $pDir = Join-Path $script:SuiteTemp 'pause-missing-vm'
        [void](New-HardenedDirectory -Path $pDir)
        $cfg = New-BaseMlzConfig
        $hSub = $script:SubHub
        $deletedVmId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Compute/virtualMachines/vm-cmk-temp"
        $liveVmId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Compute/virtualMachines/vm-jumpbox-live"
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $pip1 = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-1"

        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $pDir -Extra @{
            ownershipManifest = [ordered]@{
                deploymentNames = @('mlz-mlz01-mlzCore-lab01')
                resourceGroups  = @('rg-mlz01-hub', 'rg-mlz01-ops')
                resourceIds     = @(
                    $hubVnetId,
                    "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub",
                    $deletedVmId,
                    $liveVmId
                )
            }
        }
        $ctxs = @{ $hSub = New-MockMlzContext -SubId $hSub }

        $mockFw = [pscustomobject]@{
            Name                      = 'afw-mlz01-hub'
            IpConfigurations          = @(
                [pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip1 } }
            )
            ManagementIpConfiguration = $null
        }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { }
        $script:StoppedVmNames = [System.Collections.Generic.List[string]]::new()

        Mock -ModuleName MissionLzDeploy Get-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVM {
            param($ResourceGroupName, $Name)
            if ($Name -eq 'vm-cmk-temp') { return $null }
            return [pscustomobject]@{ Name = $Name; ResourceGroupName = $ResourceGroupName }
        }
        Mock -ModuleName MissionLzDeploy Stop-AzVM {
            param($ResourceGroupName, $Name)
            $script:StoppedVmNames.Add($Name)
        }

        $pRes = Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pRes.ExitCode | Should -Be 0
        $pRes.PausePhase | Should -Be 'paused'
        @($script:StoppedVmNames) | Should -Be @('vm-jumpbox-live')
        @($pRes.CheckpointData['pausedState']['deallocatedVmResourceIds']) | Should -Be @($liveVmId)

        # Non-NotFound Get-AzVM failure (e.g. RBAC/transient error) must rethrow and NOT skip the VM
        # Use a fresh unpaused checkpoint so the double-pause guard does not fire before Get-AzVM.
        $pDir2 = Join-Path $script:SuiteTemp 'pause-authfail'
        [void](New-HardenedDirectory -Path $pDir2)
        $fwId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub"
        $signedAuth = New-SignedMlzCheckpoint -Config $cfg -Dir $pDir2 -Extra @{
            discoveredHubOutputs = [ordered]@{
                hubVirtualNetworkResourceId = $hubVnetId
                azureFirewallResourceId     = $fwId
                nvaIpAddress                = '10.0.128.4'
            }
            ownershipManifest    = [ordered]@{
                subscriptionIds         = @($hSub)
                deploymentNames         = @('mlz-core')
                resourceGroupIds        = @("/subscriptions/$hSub/resourceGroups/rg-mlz01-hub")
                resourceIds             = @($hubVnetId, $fwId, $liveVmId)
                verifiedByDeploymentOps = $true
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVM { throw 'AuthorizationFailed: caller lacks Microsoft.Compute/virtualMachines/read' }
        { Invoke-MissionLzPause -CheckpointPath $signedAuth.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot } | Should -Throw '*AuthorizationFailed*'
    }

    It 'invokes 3-arg Allocate with null ManagementPublicIpAddress in mocked ResumePaused' {
        $pDir = Join-Path $script:SuiteTemp 'resume-null-mgmt'
        [void](New-HardenedDirectory -Path $pDir)
        $cfg = New-BaseMlzConfig
        $hSub = $script:SubHub
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $pDir
        $ctxs = @{ $hSub = New-MockMlzContext -SubId $hSub }
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $pip1 = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-1"

        $script:CapturedAllocArgCount = -1
        $script:CapturedAllocMgmt = 'UNSET'
        $mockFw = [pscustomobject]@{
            Name                      = 'afw-mlz01-hub'
            IpConfigurations          = @(
                [pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip1 } }
            )
            ManagementIpConfiguration = $null
        }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Allocate -Value {
            $script:CapturedAllocArgCount = $args.Count
            $script:CapturedAllocMgmt = if ($args.Count -ge 3) { $args[2] } else { 'MISSING' }
        }

        Mock -ModuleName MissionLzDeploy Get-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall {
            [pscustomobject]@{
                IpConfigurations = @([pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4' })
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetwork { [pscustomobject]@{ Name = 'vnet-mlz01-hub' } }
        Mock -ModuleName MissionLzDeploy Get-AzPublicIpAddress { param($Name) [pscustomobject]@{ Name = $Name } }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }

        $pRes = Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pRes.ExitCode | Should -Be 0
        $rRes = Invoke-MissionLzResumePaused -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $rRes.ExitCode | Should -Be 0
        $rRes.PausePhase | Should -Be 'active'
        $script:CapturedAllocArgCount | Should -Be 3
        $script:CapturedAllocMgmt | Should -BeNullOrEmpty
    }

    It 'invokes real Az.Network PSAzureFirewall.Allocate with typed PSPublicIpAddress[] and both null and non-null management PIP' {
        $hasNetwork = $null -ne (Get-Module -ListAvailable -Name 'Az.Network' | Select-Object -First 1)
        if (-not $hasNetwork) {
            Set-ItResult -Skipped -Because 'Az.Network module is not installed in this environment.'
            return
        }

        $tmpScript = [System.IO.Path]::GetTempFileName() + '.ps1'
        $childCode = @'
$ErrorActionPreference = 'Stop'
Import-Module Az.Network -ErrorAction Stop
$subId = '11111111-1111-1111-1111-111111111111'
$vnet = [Microsoft.Azure.Commands.Network.Models.PSVirtualNetwork]::new()
$vnet.Id = "/subscriptions/$subId/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub"
$subFw = [Microsoft.Azure.Commands.Network.Models.PSSubnet]::new()
$subFw.Name = 'AzureFirewallSubnet'
$subFw.Id = "$($vnet.Id)/subnets/AzureFirewallSubnet"
$vnet.Subnets = [System.Collections.Generic.List[Microsoft.Azure.Commands.Network.Models.PSSubnet]]::new()
$vnet.Subnets.Add($subFw)

$pip1 = [Microsoft.Azure.Commands.Network.Models.PSPublicIpAddress]::new()
$pip1.Name = 'pip-client-1'
$pip1.Id = "/subscriptions/$subId/resourceGroups/rg-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-1"
$pip2 = [Microsoft.Azure.Commands.Network.Models.PSPublicIpAddress]::new()
$pip2.Name = 'pip-client-2'
$pip2.Id = "/subscriptions/$subId/resourceGroups/rg-hub/providers/Microsoft.Network/publicIPAddresses/pip-client-2"
$pipArr = [Microsoft.Azure.Commands.Network.Models.PSPublicIpAddress[]]@($pip1, $pip2)

$fw1 = [Microsoft.Azure.Commands.Network.Models.PSAzureFirewall]::new()
$fw1.Allocate($vnet, $pipArr, $null)
if ($fw1.IpConfigurations.Count -ne 2) { throw "Expected 2 IpConfigurations with null mgmt PIP, got $($fw1.IpConfigurations.Count)" }
if ($null -ne $fw1.ManagementIpConfiguration) { throw 'Expected null ManagementIpConfiguration when mgmt PIP is null' }

$subMgmt = [Microsoft.Azure.Commands.Network.Models.PSSubnet]::new()
$subMgmt.Name = 'AzureFirewallManagementSubnet'
$subMgmt.Id = "$($vnet.Id)/subnets/AzureFirewallManagementSubnet"
$vnet.Subnets.Add($subMgmt)
$mgmtPip = [Microsoft.Azure.Commands.Network.Models.PSPublicIpAddress]::new()
$mgmtPip.Name = 'pip-mgmt'
$mgmtPip.Id = "/subscriptions/$subId/resourceGroups/rg-hub/providers/Microsoft.Network/publicIPAddresses/pip-mgmt"

$fw2 = [Microsoft.Azure.Commands.Network.Models.PSAzureFirewall]::new()
$fw2.Allocate($vnet, $pipArr, $mgmtPip)
if ($fw2.IpConfigurations.Count -ne 2) { throw "Expected 2 IpConfigurations with mgmt PIP, got $($fw2.IpConfigurations.Count)" }
if ($null -eq $fw2.ManagementIpConfiguration -or $fw2.ManagementIpConfiguration.PublicIpAddress.Id -ne $mgmtPip.Id) {
    throw 'Expected ManagementIpConfiguration to reference pip-mgmt'
}
Write-Output 'AZFW_REAL_SDK_OK'
'@
        try {
            [System.IO.File]::WriteAllText($tmpScript, $childCode, [System.Text.UTF8Encoding]::new($false))
            $rawOut = & pwsh -NoProfile -NonInteractive -File $tmpScript 2>&1
            $childExit = $LASTEXITCODE
            $outText = ($rawOut | ForEach-Object { [string]$_ }) -join "`n"
            $childExit | Should -Be 0 -Because "real Az.Network PSAzureFirewall.Allocate check failed: $outText"
            $outText | Should -Match 'AZFW_REAL_SDK_OK'
        }
        finally {
            Remove-Item -LiteralPath $tmpScript -Force -ErrorAction SilentlyContinue
        }
    }

    It 'binds all non-splatted calls from MissionLzDeploy.psm1 and Invoke-MissionLzDeploy.ps1 to exported FederalAvdDeploy/MissionLzDeploy functions with valid and mandatory parameters' {
        $exportedMap = @{}
        foreach ($modName in @('FederalAvdDeploy', 'MissionLzDeploy')) {
            $mod = Get-Module -Name $modName -ErrorAction Stop
            foreach ($kv in $mod.ExportedFunctions.GetEnumerator()) {
                $exportedMap[$kv.Key] = $kv.Value
            }
        }
        $commonNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($cn in [System.Management.Automation.Cmdlet]::CommonParameters) { [void]$commonNames.Add($cn) }
        foreach ($cn in [System.Management.Automation.Cmdlet]::OptionalCommonParameters) { [void]$commonNames.Add($cn) }

        $violations = [System.Collections.Generic.List[string]]::new()
        foreach ($filePath in @($script:ModulePath, $script:EntryScriptPath)) {
            $tokens = $null; $errs = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($filePath, [ref]$tokens, [ref]$errs)
            @($errs).Count | Should -Be 0
            $leaf = Split-Path -Leaf $filePath
            $cmds = $ast.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst]
            }, $true)

            foreach ($cmd in $cmds) {
                $cmdName = $cmd.GetCommandName()
                if ([string]::IsNullOrWhiteSpace($cmdName) -or -not $exportedMap.ContainsKey($cmdName)) { continue }
                $hasSplat = (@($cmd.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted }).Count -gt 0)
                if ($hasSplat) { continue }

                $fnInfo = $exportedMap[$cmdName]
                $aliasToReal = @{}
                foreach ($pkv in $fnInfo.Parameters.GetEnumerator()) {
                    $aliasToReal[$pkv.Key] = $pkv.Key
                    foreach ($al in $pkv.Value.Aliases) {
                        $aliasToReal[$al] = $pkv.Key
                    }
                }

                $passedAll = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $passedNonCommon = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $hasPositional = $false
                $elems = @($cmd.CommandElements)
                for ($i = 1; $i -lt $elems.Count; $i++) {
                    $el = $elems[$i]
                    if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                        $pName = $el.ParameterName
                        if (-not $aliasToReal.ContainsKey($pName)) {
                            $violations.Add("${leaf}:$($cmd.Extent.StartLineNumber) $cmdName unknown parameter -$pName")
                            continue
                        }
                        $realName = $aliasToReal[$pName]
                        [void]$passedAll.Add($realName)
                        if (-not $commonNames.Contains($realName)) {
                            [void]$passedNonCommon.Add($realName)
                        }
                        $paramMeta = $fnInfo.Parameters[$realName]
                        $isSwitch = ($null -ne $paramMeta -and $paramMeta.ParameterType -eq [switch])
                        if (-not $isSwitch -and $null -eq $el.Argument -and ($i + 1) -lt $elems.Count -and -not ($elems[$i + 1] -is [System.Management.Automation.Language.CommandParameterAst])) {
                            $i++
                        }
                    }
                    else {
                        $hasPositional = $true
                    }
                }

                if (-not $hasPositional -and $fnInfo.ParameterSets.Count -gt 0) {
                    $matchedSet = $false
                    foreach ($ps in $fnInfo.ParameterSets) {
                        $setParamNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        $missingMandatory = $false
                        foreach ($p in $ps.Parameters) {
                            [void]$setParamNames.Add($p.Name)
                            if ($p.IsMandatory -and -not $passedNonCommon.Contains($p.Name)) {
                                $missingMandatory = $true
                            }
                        }
                        if ($missingMandatory) { continue }
                        $unknownInSet = $false
                        foreach ($pn in $passedNonCommon) {
                            if (-not $setParamNames.Contains($pn)) {
                                $unknownInSet = $true
                                break
                            }
                        }
                        if (-not $unknownInSet) {
                            $matchedSet = $true
                            break
                        }
                    }
                    if (-not $matchedSet) {
                        $violations.Add("${leaf}:$($cmd.Extent.StartLineNumber) $cmdName failed parameter-set/mandatory check (passed: $($passedNonCommon -join ', '))")
                    }
                }
            }
        }
        $violations | Should -BeNullOrEmpty -Because ($violations -join '; ')
    }
}

Describe 'Wave 2A Hardening Regressions (H6, H7, M7, M8, M9, L2, L3)' {
    BeforeEach {
        Mock -ModuleName MissionLzDeploy Initialize-DeployAzContext { param($SubscriptionId) New-MockMlzContext -SubId $SubscriptionId }
        Mock -ModuleName MissionLzDeploy Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = 'Registered' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceProvider {
            @(
                'Microsoft.Authorization', 'Microsoft.Compute', 'Microsoft.KeyVault', 'Microsoft.ManagedIdentity',
                'Microsoft.Network', 'Microsoft.OperationalInsights', 'Microsoft.OperationsManagement',
                'Microsoft.Insights', 'Microsoft.Security', 'Microsoft.SecurityInsights', 'Microsoft.Storage', 'Microsoft.PolicyInsights'
            ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
        }
        Mock -ModuleName MissionLzDeploy Get-AzRoleAssignment { @([pscustomobject]@{ RoleDefinitionName = 'Owner' }) }
        Mock -ModuleName MissionLzDeploy Get-AzVMUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; Limit = 50; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDDSv5Family' }; Limit = 20; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDSv3Family' }; Limit = 20; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'standardDSv2Family' }; Limit = 20; CurrentValue = 0 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; Limit = 20; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPPrefixes' }; Limit = 5; CurrentValue = 0 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2ds_v5'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_DS1_v2'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2s_v3'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
    }

    It 'H6: scales retryBufferUsd, requires ApproveEstimateDigest unattended, and enforces GoBatchRef interactively' {
        $cfgLab = New-BaseMlzConfig @{ horizonHours = 4 }
        $estLab = Get-MissionLzCostEstimate -Config $cfgLab -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        [decimal]$estLab['retryBufferUsd'] | Should -Be 1.00
        [decimal]$estLab['totalCeilingUsd'] | Should -Be ([math]::Round([decimal]$estLab['knownTotalUsd'] + [decimal]$estLab['logAnalyticsOverrunUsd'] + [decimal]1.00, 2))

        $cfgProd = New-BaseMlzConfig @{ isLab = $false; environmentAbbreviation = 'prod'; teardownDeadlineUtc = $null; horizonHours = $null }
        $estProd = Get-MissionLzCostEstimate -Config $cfgProd -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        [decimal]$estProd['retryBufferUsd'] | Should -Be 5.00

        $cfgPath = Join-Path $script:SuiteTemp 'h6-cli-cfg.json'
        $outDir = Join-Path $script:SuiteTemp 'h6-cli-out'
        [System.IO.File]::WriteAllText($cfgPath, ($cfgLab | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $fakeMlz = Join-Path $script:SuiteTemp 'h6-fake-mlz'
        [void](New-Item -ItemType Directory -Force -Path $fakeMlz)
        Mock -ModuleName MissionLzDeploy Test-MissionLzCheckout { [pscustomobject]@{ Path = $fakeMlz; CommitSha = $script:PinnedSha } }

        # Unattended missing ApproveEstimateDigest must fail closed
        {
            Invoke-MissionLzCli -ParameterSetName 'Config' -ConfigFile $cfgPath -MissionLzPath $fakeMlz -OutputPath $outDir `
                -Unattended -ApproveEstimate ([decimal]$estLab['totalCeilingUsd']) `
                -GoBatchRef ("go batch h6 `$$([string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:F2}', [decimal]$estLab['totalCeilingUsd']))") `
                -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        } | Should -Throw '*ApproveEstimateDigest*'

        # Interactive missing/invalid GoBatchRef must fail closed (Read-Host mocked)
        Mock -ModuleName MissionLzDeploy Read-Host { 'nope' }
        {
            Invoke-MissionLzCli -ParameterSetName 'Config' -ConfigFile $cfgPath -MissionLzPath $fakeMlz -OutputPath $outDir `
                -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        } | Should -Throw '*go batch*'

        # Inline trailing estimate-sha256 mismatch must fail closed
        $badDigest = ('0' * 64)
        $amtStr = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:F2}', [decimal]$estLab['totalCeilingUsd'])
        {
            Invoke-MissionLzCli -ParameterSetName 'Config' -ConfigFile $cfgPath -MissionLzPath $fakeMlz -OutputPath $outDir `
                -GoBatchRef "go batch h6 `$$amtStr $badDigest" `
                -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        } | Should -Throw '*trailing estimate-sha256*'
    }

    It 'H7: prices VpnGw4/5, ZRS/RAGRS, non-lab Defender Standard, accepts usageAssumptions/retention schema fields, and caps Sentinel monthly744hUsd' {
        $cfg = New-BaseMlzConfig @{
            isLab                                = $false
            environmentAbbreviation              = 'prod'
            logStorageSkuName                    = 'Standard_ZRS'
            deployDefender                       = $true
            defenderSkuTier                      = 'Standard'
            logAnalyticsWorkspaceRetentionInDays = 90
            networkWatcherFlowLogsRetentionDays  = 45
            usageAssumptions                     = [ordered]@{ firewallDataGb = 25; flowLogsGb = 10; trafficAnalytics10Min = $false }
        }
        $cfg.Remove('teardownDeadlineUtc')
        $cfg.Remove('horizonHours')
        $val = Test-MissionLzConfig -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $val.Valid | Should -BeTrue -Because ($val.Errors -join '; ')
        $cfg['deployVpnGateway'] = $true
        $cfg['vpnGatewaySku'] = 'VpnGw4'
        $est = Get-MissionLzCostEstimate -Config $cfg -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $est['canApproveGoBatch'] | Should -BeTrue
        @($est['missingMeters']).Count | Should -Be 0
        $mks = @($est['lineItems'] | ForEach-Object { $_['meterKey'] })
        $mks | Should -Contain 'vpnGateway:VpnGw4'
        $mks | Should -Contain 'storage:ZRS'
        $mks | Should -Contain 'defender:ServersP2'
        $mks | Should -Contain 'defender:Storage'
        $mks | Should -Contain 'defender:KeyVault'
        $mks | Should -Contain 'defender:Arm'

        $cfgV5 = New-BaseMlzConfig @{ deployVpnGateway = $true; vpnGatewaySku = 'VpnGw5'; logStorageSkuName = 'Standard_RAGRS' }
        $estV5 = Get-MissionLzCostEstimate -Config $cfgV5 -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $estV5['canApproveGoBatch'] | Should -BeTrue
        @($estV5['lineItems'] | ForEach-Object { $_['meterKey'] }) | Should -Contain 'vpnGateway:VpnGw5'
        @($estV5['lineItems'] | ForEach-Object { $_['meterKey'] }) | Should -Contain 'storage:RAGRS'

        # Explicit sentinelIngestionGb must respect MonthlyQuantityCap (31 * 0.05 = 1.55 GB)
        $cfgSent = New-BaseMlzConfig @{ horizonHours = 4; deploySentinel = $true; sentinelIngestionGb = 10; logAnalyticsDailyQuotaGb = 0.05 }
        $estSent = Get-MissionLzCostEstimate -Config $cfgSent -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $sentLine = @($estSent['lineItems'] | Where-Object { $_['meterKey'] -eq 'sentinel:PerGB' }) | Select-Object -First 1
        [decimal]$sentLine['monthly744hUsd'] | Should -BeLessOrEqual ([math]::Round([decimal]$sentLine['unitPriceUsd'] * [decimal]1.55, 4))
    }

    It 'M7: emits ALERT warning on LAW cap patch failure and polls CMK temp VMs across jumpbox/identity RGs' {
        $m7Dir = Join-Path $script:SuiteTemp 'm7-law-cmk'
        [void](New-HardenedDirectory -Path $m7Dir)
        $cfg = New-BaseMlzConfig @{
            deployIdentity                      = $true
            deployActiveDirectoryDomainServices = $true
            addsDomainName                      = 'corp.contoso.com'
            approvedSubscriptions               = @($script:SubHub, $script:SubOps)
            identitySubscriptionId              = $script:SubOps
        }
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $m7Dir -Extra @{
            ownershipManifest = [ordered]@{
                subscriptionIds         = @($script:SubHub, $script:SubOps)
                deploymentNames         = @()
                resourceGroupIds        = @(
                    "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub",
                    "/subscriptions/$($script:SubOps)/resourceGroups/rg-mlz01-domainControllers"
                )
                resourceIds             = @()
                verifiedByDeploymentOps = $false
            }
        }
        $fakeRepo = Join-Path $script:SuiteTemp 'm7-fake-mlz'
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $fakeRepo 'src'))
        [System.IO.File]::WriteAllText((Join-Path $fakeRepo 'src/mlz.json'), '{"$schema":"x","parameters":{"identifier":{"type":"string"}}}', [System.Text.UTF8Encoding]::new($false))
        $checkout = [pscustomobject]@{ VerifiedTemplates = @{ mlzCore = [pscustomobject]@{ FullPath = (Join-Path $fakeRepo 'src/mlz.json') } } }
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub; $script:SubOps = New-MockMlzContext -SubId $script:SubOps }
        $hubVnetId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $fwId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub"
        $lawId = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-ops/providers/Microsoft.OperationalInsights/workspaces/law-mlz01"
        Mock -ModuleName MissionLzDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName MissionLzDeploy New-AzSubscriptionDeployment {
            [pscustomobject]@{
                DeploymentName    = 'mlz-core'
                ProvisioningState = 'Succeeded'
                Outputs           = @{
                    hubVirtualNetworkResourceId  = @{ Value = $hubVnetId }
                    azureFirewallResourceId      = @{ Value = $fwId }
                    logAnalyticsWorkspaceResourceId = @{ Value = $lawId }
                }
            }
        }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources {
            [pscustomobject]@{
                ResourceGroups = @('rg-mlz01-hub', 'rg-mlz01-domainControllers')
                ResourceIds    = @($hubVnetId, $fwId, $lawId)
            }
        }
        Mock -ModuleName MissionLzDeploy Set-DeployLogAnalyticsWorkspaceCap { throw 'PATCH 500 boom' }
        $lawWarns = @()
        $lawCaught = $null
        try {
            Invoke-MissionLzStage -Stage 'mlzCore' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs `
                -OutputPath $m7Dir -CheckpointPath $signed.Path -CheckpointData $signed.Data `
                -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot -WarningVariable lawWarns -WarningAction SilentlyContinue
        }
        catch {
            $lawCaught = $_
        }
        $lawCaught | Should -Not -BeNullOrEmpty
        $lawCaught.Exception.Message | Should -Match 'PATCH 500 boom'
        ($lawWarns -join "`n") | Should -Match 'ALERT:.*1 GB/day'

        $script:PolledRgs = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName MissionLzDeploy Set-DeployLogAnalyticsWorkspaceCap { [pscustomobject]@{ DailyQuotaGb = 0.05 } }
        Mock -ModuleName MissionLzDeploy Get-AzVM {
            param($ResourceGroupName)
            $script:PolledRgs.Add($ResourceGroupName)
            @()
        }
        Mock -ModuleName MissionLzDeploy Get-AzFirewall {
            [pscustomobject]@{
                Name             = 'afw-mlz01-hub'
                FirewallPolicy   = [pscustomobject]@{ Id = "/subscriptions/$($script:SubHub)/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/firewallPolicies/afwp-mlz01-hub" }
                IpConfigurations = @([pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" } })
            }
        }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsZone { New-Mock15DnsZones -SubId $script:SubHub }
        [void](Invoke-MissionLzStage -Stage 'mlzCore' -Config $cfg -CheckoutInfo $checkout -PinnedContexts $ctxs `
            -OutputPath $m7Dir -CheckpointPath $signed.Path -CheckpointData $signed.Data `
            -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot)
        @($script:PolledRgs) | Should -Contain 'rg-mlz01-hub'
        @($script:PolledRgs) | Should -Contain 'rg-mlz01-domainControllers'
    }

    It 'M8: uses nva:DataProcessedPremium for Premium firewall and warns on US Gov -LivePricing fallback' {
        $cfgPrem = New-BaseMlzConfig @{ firewallSkuTier = 'Premium'; firewallIntrusionDetectionMode = 'Alert' }
        $estPrem = Get-MissionLzCostEstimate -Config $cfgPrem -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        @($estPrem['lineItems'] | ForEach-Object { $_['meterKey'] }) | Should -Contain 'nva:DataProcessedPremium'
        @($estPrem['lineItems'] | ForEach-Object { $_['meterKey'] }) | Should -Not -Contain 'nva:DataProcessed'

        $cfgGov = New-BaseMlzConfig @{ cloud = 'usgov'; location = 'usgovvirginia' }
        $govWarns = @()
        $govPrices = Get-MissionLzPrices -Config $cfgGov -LivePricing -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot -WarningVariable govWarns -WarningAction SilentlyContinue
        $govPrices.Items.Contains('firewall:Standard') | Should -BeTrue
        ($govWarns -join "`n") | Should -Match 'commercial-only'
    }

    It 'M9: fails closed on -InRemovedState error, enforces extra network/disk quotas, and caps lab LAW quota at 1.0 GB/day' {
        $cfgHighLa = New-BaseMlzConfig @{ logAnalyticsDailyQuotaGb = 5 }
        $valLa = Test-MissionLzConfig -Config $cfgHighLa -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $valLa.Valid | Should -BeFalse
        ($valLa.Errors -join "`n") | Should -Match 'logAnalyticsDailyQuotaGb'

        $cfg = New-BaseMlzConfig @{ deployHubNatGateway = $true; deployBastion = $true; deployIdentity = $true; deployActiveDirectoryDomainServices = $true; addsDomainName = 'corp.contoso.com' }
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { param($InRemovedState) if ($InRemovedState) { throw 'Forbidden: removed vaults denied' } }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; Limit = 20; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPPrefixes' }; Limit = 5; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'AzureFirewalls' }; Limit = 1; CurrentValue = 1 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'BastionHosts' }; Limit = 1; CurrentValue = 1 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2ds_v5'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2s_v3'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) },
                [pscustomobject]@{ ResourceType = 'disks'; Name = 'Premium_LRS'; Restrictions = @([pscustomobject]@{ ReasonCode = 'NotAvailableForSubscription'; Type = 'Location' }) }
            )
        }
        $pf = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pf.Passed | Should -BeFalse
        ($pf.Errors -join "`n") | Should -Match '-InRemovedState'
        ($pf.Errors -join "`n") | Should -Match 'AzureFirewalls'
        ($pf.Errors -join "`n") | Should -Match 'BastionHosts'
        ($pf.Errors -join "`n") | Should -Match 'Premium_LRS'
    }

    It 'KV-preflight: ignores unrelated 22-24 char soft-deleted vaults, warns on unowned 15-char CMK-like vaults, fails on identifier match or query error, and redacts subscription IDs' {
        $cfg = New-BaseMlzConfig
        $ctxs = @{ $script:SubHub = New-MockMlzContext -SubId $script:SubHub }
        $baseNetUsage = {
            @(
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPAddresses' }; Limit = 20; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'PublicIPPrefixes' }; Limit = 5; CurrentValue = 0 },
                [pscustomobject]@{ Name = [pscustomobject]@{ Value = 'AzureFirewalls' }; Limit = 2; CurrentValue = 0 }
            )
        }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkUsage $baseNetUsage
        Mock -ModuleName MissionLzDeploy Get-AzComputeResourceSku {
            @(
                [pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D2ds_v5'; Restrictions = @(); LocationInfo = @([pscustomobject]@{ Zones = @('1', '2', '3') }) }
            )
        }

        # 1. Unrelated soft-deleted purge-protected kvlz*/kvcs*/kvavdlz* vaults (22-24 chars) -> PASS, zero KV warnings
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                @(
                    [pscustomobject]@{ VaultName = 'kvlz1a2b3c4d5e6f7g8h9i'; ResourceGroupName = 'rg-avdlz-other'; Location = 'eastus2'; EnablePurgeProtection = $true },
                    [pscustomobject]@{ VaultName = 'kvcs1a2b3c4d5e6f7g8h9i0'; ResourceGroupName = 'rg-cs-other'; Location = 'eastus2'; EnablePurgeProtection = $true },
                    [pscustomobject]@{ VaultName = 'kvavdlz1a2b3c4d5e6f7g8h'; ResourceGroupName = 'rg-shared-other'; Location = 'eastus2'; EnablePurgeProtection = $true }
                )
            }
        }
        $pfUnrel = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfUnrel.Passed | Should -BeTrue -Because ($pfUnrel.Errors -join '; ')
        @($pfUnrel.Errors).Count | Should -Be 0
        ($pfUnrel.Warnings -join "`n") | Should -Not -Match 'Soft-deleted|soft-deleted'

        # 2. Unowned/unknown-RG 15-char CMK-like vault -> PASS with warning, no raw subscription GUID
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                @(
                    [pscustomobject]@{ VaultName = 'kv1234567890abc'; ResourceGroupName = ''; Location = 'eastus2'; EnablePurgeProtection = $true }
                )
            }
        }
        $pfWarn = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfWarn.Passed | Should -BeTrue -Because ($pfWarn.Errors -join '; ')
        ($pfWarn.Warnings -join "`n") | Should -Match 'kv1234567890abc'
        ($pfWarn.Errors -join "`n") | Should -Not -Match [regex]::Escape($script:SubHub)
        ($pfWarn.Warnings -join "`n") | Should -Not -Match [regex]::Escape($script:SubHub)

        # 3. Soft-deleted purge-protected vault whose ResourceGroupName matches $identifier -> FAIL, no raw subscription GUID
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                @(
                    [pscustomobject]@{ VaultName = 'kvabcdef1234567'; ResourceGroupName = 'rg-mlz01-hub'; Location = 'eastus2'; EnablePurgeProtection = $true }
                )
            }
        }
        $pfRg = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfRg.Passed | Should -BeFalse
        ($pfRg.Errors -join "`n") | Should -Match 'Soft-deleted purge-protected Key Vault'
        ($pfRg.Errors -join "`n") | Should -Not -Match [regex]::Escape($script:SubHub)

        # 4. Soft-deleted purge-protected vault whose VaultName matches ^kv.*<identifier> -> FAIL, no raw subscription GUID
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                @(
                    [pscustomobject]@{ VaultName = 'kvmlz01collide99'; ResourceGroupName = ''; Location = 'eastus2'; EnablePurgeProtection = $true }
                )
            }
        }
        $pfName = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfName.Passed | Should -BeFalse
        ($pfName.Errors -join "`n") | Should -Match 'Soft-deleted purge-protected Key Vault'
        ($pfName.Errors -join "`n") | Should -Not -Match [regex]::Escape($script:SubHub)

        # 5. Get-AzKeyVault -InRemovedState throws API/RBAC error including subscription GUID -> FAIL closed, GUID redacted
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault {
            param($InRemovedState)
            if ($InRemovedState) {
                throw "AuthorizationFailed on /subscriptions/$($script:SubHub)/providers/Microsoft.KeyVault/deletedVaults (sub $($script:SubHub))"
            }
        }
        $pfErr = Test-MissionLzPreflight -Config $cfg -PinnedContexts $ctxs -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pfErr.Passed | Should -BeFalse
        ($pfErr.Errors -join "`n") | Should -Match '-InRemovedState'
        ($pfErr.Errors -join "`n") | Should -Not -Match [regex]::Escape($script:SubHub)
        ($pfErr.Errors -join "`n") | Should -Match '<subscription-id>'
    }

    It 'L2: discloses continuing usage-based meters on Invoke-MissionLzPause and blocks double-pause' {
        $l2Dir = Join-Path $script:SuiteTemp 'l2-pause'
        [void](New-HardenedDirectory -Path $l2Dir)
        $cfg = New-BaseMlzConfig
        $hSub = $script:SubHub
        $hubVnetId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/virtualNetworks/vnet-mlz01-hub"
        $fwId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/azureFirewalls/afw-mlz01-hub"
        $pip1 = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.Network/publicIPAddresses/pip-afw-1"
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $l2Dir -Extra @{
            discoveredHubOutputs = [ordered]@{
                hubVirtualNetworkResourceId = $hubVnetId
                azureFirewallResourceId     = $fwId
                nvaIpAddress                = '10.0.128.4'
            }
        }
        $mockFw = [pscustomobject]@{
            Name                      = 'afw-mlz01-hub'
            IpConfigurations          = @([pscustomobject]@{ Name = 'ipconfig-client'; PrivateIPAddress = '10.0.128.4'; Subnet = [pscustomobject]@{ Id = "$hubVnetId/subnets/AzureFirewallSubnet" }; PublicIPAddress = [pscustomobject]@{ Id = $pip1 } })
            ManagementIpConfiguration = $null
        }
        $mockFw | Add-Member -MemberType ScriptMethod -Name Deallocate -Value { }
        Mock -ModuleName MissionLzDeploy Get-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Set-AzFirewall { $mockFw }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        $ctxs = @{ $hSub = New-MockMlzContext -SubId $hSub }

        $pRes = Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot
        $pRes.ExitCode | Should -Be 0
        @($pRes.ContinuingUsageMeters).Count | Should -BeGreaterThan 0
        @($pRes.ContinuingUsageMeters | ForEach-Object { $_['meterKey'] }) | Should -Contain 'logAnalytics:PerGB2018'

        { Invoke-MissionLzPause -CheckpointPath $signed.Path -PinnedContexts $ctxs -TenantId $script:TenantId -ApprovedSubscriptions @($hSub) -Unattended -HmacKeyDirectory $script:HmacKeyDir -NowUtc $script:FixedNow -RepoRoot $script:TestRepoRoot } | Should -Throw '*already in pausePhase=paused*'
    }

    It 'L3: emits retention parameters in New-MissionLzInertParametersFile and invokes Remove-AzKeyVaultManagedHsm in M.7' {
        $cfg = New-BaseMlzConfig @{ logAnalyticsWorkspaceRetentionInDays = 60; networkWatcherFlowLogsRetentionDays = 45 }
        $outDir = Join-Path $script:SuiteTemp 'l3-params'
        [void](New-HardenedDirectory -Path $outDir)
        $pFile = New-MissionLzInertParametersFile -Stage 'mlzCore' -Config $cfg -StagingDirectory $outDir -RepoRoot $script:TestRepoRoot
        $pJson = Get-Content -LiteralPath $pFile -Raw | ConvertFrom-Json
        [int]$pJson.parameters.logAnalyticsWorkspaceRetentionInDays.value | Should -Be 60
        [int]$pJson.parameters.networkWatcherFlowLogsRetentionDays.value | Should -Be 45

        $tdDir = Join-Path $script:SuiteTemp 'l3-hsm-m7'
        [void](New-HardenedDirectory -Path $tdDir)
        $hSub = $script:SubHub
        $hsmId = "/subscriptions/$hSub/resourceGroups/rg-mlz01-hub/providers/Microsoft.KeyVault/managedHSMs/hsmmlz02"
        $signed = New-SignedMlzCheckpoint -Config $cfg -Dir $tdDir
        $script:RemovedHsms = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName MissionLzDeploy Test-IsLabSubscription { [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' } }
        Mock -ModuleName MissionLzDeploy Get-RecursiveDeploymentResources { [pscustomobject]@{ ResourceGroups = @('rg-mlz01-hub'); ResourceIds = @($hsmId) } }
        Mock -ModuleName MissionLzDeploy Get-AzVirtualNetworkPeering { @() }
        Mock -ModuleName MissionLzDeploy Get-AzPrivateDnsVirtualNetworkLink { @() }
        Mock -ModuleName MissionLzDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        Mock -ModuleName MissionLzDeploy Get-AzResourceLock { @() }
        Mock -ModuleName MissionLzDeploy Get-AzVM { @() }
        Mock -ModuleName MissionLzDeploy Get-AzResource { @() }
        Mock -ModuleName MissionLzDeploy Get-AzDisk { @() }
        Mock -ModuleName MissionLzDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVault { @() }
        Mock -ModuleName MissionLzDeploy Get-AzKeyVaultManagedHsm { @() }
        Mock -ModuleName MissionLzDeploy Remove-AzKeyVaultManagedHsm { param($Name) $script:RemovedHsms.Add($Name) }
        Mock -ModuleName MissionLzDeploy Get-AzResourceGroup { $null }
        Mock -ModuleName MissionLzDeploy Remove-AzResourceGroup { }
        $tdRes = Invoke-MissionLzTeardown -CheckpointPath $signed.Path -PinnedContexts @{ $hSub = New-MockMlzContext -SubId $hSub } -Execute -DiscardLastCopy -HmacKeyDirectory $script:HmacKeyDir -RepoRoot $script:TestRepoRoot
        $tdRes.ExitCode | Should -Be 0
        @($script:RemovedHsms) | Should -Contain 'hsmmlz02'
    }
}
