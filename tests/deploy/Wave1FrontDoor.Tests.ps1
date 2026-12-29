# Offline Pester tests for ADR 0072 Wave 1 deliverables in FederalAvdDeploy.psm1.
# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1') -Force
    $script:SourceDeployDir = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) {
        Join-Path $script:RepoRoot 'site/deploy'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy'
    }
    $script:RetailSnap = Get-Content -Raw (Join-Path $script:SourceDeployDir 'retail-prices.snapshot.json') | ConvertFrom-Json -AsHashtable
}

Describe 'Wave 1 (ADR 0072) FederalAvdDeploy.psm1' {
    It 'validates strict RFC1918 CIDRs and rejects CGNAT, loopback, link-local, public, and non-zero host bits' {
        Test-Rfc1918Cidr -Cidr '10.20.0.0/22' | Should -BeTrue
        Test-Rfc1918Cidr -Cidr '172.16.0.0/20' | Should -BeTrue
        Test-Rfc1918Cidr -Cidr '192.168.1.0/24' | Should -BeTrue
        Test-Rfc1918Cidr -Cidr '100.64.0.0/10' | Should -BeFalse
        Test-Rfc1918Cidr -Cidr '127.0.0.0/8' | Should -BeFalse
        Test-Rfc1918Cidr -Cidr '169.254.0.0/16' | Should -BeFalse
        Test-Rfc1918Cidr -Cidr '10.0.0.1/24' | Should -BeFalse
    }

    It 'derives aligned greenfield subnets with /26 min, AzureFirewallManagementSubnet, and FederalAVD purpose filter' {
        $cfg = @{
            vnetAddressPrefix = '10.50.0.0/22'
            sessionHostCount  = 4
            path              = 'automated'
            defaultRouting    = 'nva'
            storageBackend    = 'anf'
            firewallSku       = 'Basic'
            usageAssumptions  = @{ privateEndpointCount = 5; bastionCount = 1 }
        }
        $plan = Get-GreenfieldSubnetPlan -Config $cfg
        @($plan.managedSubnets | ForEach-Object { $_.purpose }) | Should -Contain 'hosts'
        @($plan.managedSubnets | ForEach-Object { $_.purpose }) | Should -Contain 'privateEndpoints'
        @($plan.managedSubnets | ForEach-Object { $_.purpose }) | Should -Contain 'functionApp'
        @($plan.managedSubnets | ForEach-Object { $_.purpose }) | Should -Not -Contain 'AzureFirewallSubnet'
        @($plan.reservedOutOfBandSubnets | ForEach-Object { $_.purpose }) | Should -Contain 'AzureFirewallManagementSubnet'
        ($plan.managedSubnets | Where-Object { $_.purpose -eq 'hosts' }).prefix | Should -BeLessOrEqual 26

        $cap = Test-BrownfieldSubnetCapacity -SubnetPrefix '10.50.1.0/26' -SessionHostCount 4 -HelperCount 1 -UsedIps 0
        $cap.availableIps | Should -Be 59
        $cap.requiredIps | Should -Be 14
        $cap.sufficient | Should -BeTrue
    }

    It 'computes 5-model non-Windows/AHUB pricing with 730 annualized vs 744 ceiling and US Gov SP unavailable' {
        $govCfg = @{
            cloud                             = 'usgov'
            location                          = 'usgovvirginia'
            virtualMachineSize                = 'Standard_D4ads_v5'
            sessionHostCount                  = 2
            expectedMonthlyActiveHoursPerHost = 220
        }
        $cmp = Get-CostComparison5Model -Config $govCfg -RetailSnapshot $script:RetailSnap
        $cmp.computeBasis | Should -Be 'non-windows-ahub'
        $cmp.ceilingHoursPerMonth | Should -Be 744
        $cmp.annualizedHoursPerMonth | Should -Be 730
        ($cmp.models | Where-Object { $_.id -eq 'sp1y' }).monthly730Usd | Should -Be 'unavailable'
        ($cmp.models | Where-Object { $_.id -eq 'ri1y' }).monthly730Usd | Should -BeGreaterThan 0
        ($cmp.models | Where-Object { $_.id -eq 'payg' }).ceiling744Usd | Should -BeGreaterThan ($cmp.models | Where-Object { $_.id -eq 'payg' }).monthly730Usd
    }

    It 'neutralizes CSV formula injection across leading whitespace, pipe, and newlines' {
        $q = [char]39
        ConvertTo-SafeCsvCell -Value '=SUM(A1:A2)' | Should -Be ('"' + $q + '=SUM(A1:A2)"')
        ConvertTo-SafeCsvCell -Value '  +1+2' | Should -Be ('"' + $q + '  +1+2"')
        ConvertTo-SafeCsvCell -Value '|cmd' | Should -Be ('"' + $q + '|cmd"')
        ConvertTo-SafeCsvCell -Value "line1`n=cmd" | Should -Be 'line1 =cmd'
    }

    It 'emits hardened workflow_dispatch-only deploy-federalavd.yml and DEPLOYMENT-GUIDE.md with private-repo warning' {
        $cfg = @{
            path                 = 'standard'
            federalAvdRef        = '83fd7b29e25311a0761f48c06b45209946de55cf'
            vnetAddressPrefix    = '10.50.0.0/22'
            sessionHostCount     = 2
            subscriptionTopology = 'alz-three-sub'
            defaultRouting       = 'nva'
            storageBackend       = 'anf'
            keyManagementDisks   = 'CustomerManagedHSM'
            usageAssumptions     = @{ bastionCount = 1 }
        }
        $wf = New-DeployWorkflowYaml -Config $cfg
        $wf | Should -Match 'workflow_dispatch:'
        $wf | Should -Match 'permissions: \{\}'
        $wf | Should -Match 'environment: avd-plan'
        $wf | Should -Match 'environment: avd-deploy-approval'
        $wf | Should -Match 'persist-credentials: false'
        $wf | Should -Not -Match 'reference\.keyVault'
        $wf | Should -Not -Match 'pull_request:'

        $guide = New-DeploymentGuideMarkdown -Config $cfg -RetailSnapshot $script:RetailSnap
        $guide | Should -Match 'PRIVATE REPOSITORY MANDATE'
        $guide | Should -Match 'PoC -> Pilot -> Production'
        $guide | Should -Match 'zone-scoped custom role'
        $guide | Should -Match 'virtualNetworkLinks'
    }
}
