# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeDiscovery {
    $conformanceFile = Join-Path $PSScriptRoot 'fixtures/security-waivers-conformance.json'
    $conformanceRaw = Get-Content -LiteralPath $conformanceFile -Raw | ConvertFrom-Json -AsHashtable
    $rawCases = @($conformanceRaw['cases'])
    $script:DiscoveryConformanceCases = @(
        for ($i = 0; $i -lt $rawCases.Count; $i++) {
            $c = $rawCases[$i]
            @{
                CaseIndex      = $i
                CaseId         = [string]$c['id']
                ExpectValid    = [bool]$c['expectValid']
                ExpectErrorTag = if ($c.ContainsKey('expectErrorTag')) { [string]$c['expectErrorTag'] } else { '' }
            }
        }
    )
}

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:SourceDeployDir = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'site/deploy') -PathType Container) {
        Join-Path $script:RepoRoot 'site/deploy'
    }
    else {
        Join-Path $script:RepoRoot 'contracts/deploy'
    }
    $script:ConfigSchemaPath = Join-Path $script:SourceDeployDir 'deploy-config.schema.json'
    $script:CheckpointSchemaPath = Join-Path $script:SourceDeployDir 'deploy-checkpoint.schema.json'
    $script:ThreatRegisterPath = if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'contracts/threat-register.json') -PathType Leaf) {
        Join-Path $script:RepoRoot 'contracts/threat-register.json'
    }
    else {
        Join-Path $PSScriptRoot 'fixtures/threat-register.json'
    }
    $script:ConformancePath = Join-Path $PSScriptRoot 'fixtures/security-waivers-conformance.json'
    $script:ValidConfigFixture = Join-Path $PSScriptRoot 'fixtures/deploy-config.valid.json'
    $script:ValidCheckpointFixture = Join-Path $PSScriptRoot 'fixtures/deploy-checkpoint.valid.json'

    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:ForeignSubId = '99999999-9999-9999-9999-999999999999'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'

    function script:New-IsolatedTempDir {
        param([string]$Prefix = 'avdops-waivers-')
        $name = $Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) $name
        [void][System.IO.Directory]::CreateDirectory($dir)
        return [System.IO.Path]::GetFullPath($dir)
    }

    function script:Copy-OrderedDeep {
        param($Value)
        if ($null -eq $Value) { return $null }
        if ($Value -is [System.Collections.IDictionary]) {
            $out = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
            foreach ($k in $Value.Keys) {
                $out[[string]$k] = Copy-OrderedDeep -Value $Value[$k]
            }
            return $out
        }
        if ($Value -is [System.Collections.IList] -and -not ($Value -is [string])) {
            $arr = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $Value) {
                $arr.Add((Copy-OrderedDeep -Value $item))
            }
            return ,$arr.ToArray()
        }
        return $Value
    }

    function script:Expand-ConformanceWaiverList {
        param(
            [Parameter(Mandatory)]
            [System.Collections.IDictionary]$Case
        )

        if ($Case.Contains('generateCount') -and $null -ne $Case['generateCount']) {
            $count = [int]$Case['generateCount']
            $tmpl = $Case['templateWaiver']
            $generated = [System.Collections.Generic.List[object]]::new()
            for ($i = 0; $i -lt $count; $i++) {
                $entry = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
                $entry['controlId'] = ([string]$tmpl['controlIdPrefix']) + ('{0:D2}' -f ($i + 1))
                $entry['threatId'] = [string]$tmpl['threatId']
                $entry['reason'] = [string]$tmpl['reason']
                $entry['issuedUtc'] = [string]$tmpl['issuedUtc']
                $entry['expiresUtc'] = [string]$tmpl['expiresUtc']
                $entry['approvedBy'] = [string]$tmpl['approvedBy']
                $generated.Add($entry)
            }
            return ,$generated.ToArray()
        }

        $expanded = [System.Collections.Generic.List[object]]::new()
        foreach ($rawItem in @($Case['securityWaivers'])) {
            $item = Copy-OrderedDeep -Value $rawItem
            if ($item.Contains('approvedByParts') -and $null -ne $item['approvedByParts']) {
                $partsSpec = $item['approvedByParts']
                $joinWith = [string]$partsSpec['joinWith']
                $parts = @($partsSpec['parts'] | ForEach-Object { [string]$_ })
                $item['approvedBy'] = ($parts -join $joinWith)
                $item.Remove('approvedByParts')
            }
            if ($item.Contains('reasonSpec') -and $null -ne $item['reasonSpec']) {
                $rSpec = $item['reasonSpec']
                $text = [string]$rSpec['template']
                $inj = $rSpec['injectCodepoints']
                foreach ($ph in $inj.Keys) {
                    $chars = foreach ($cp in @($inj[$ph])) {
                        [char]::ConvertFromUtf32([int]$cp)
                    }
                    $replacement = -join $chars
                    $text = $text.Replace("{$ph}", $replacement)
                }
                $item['reason'] = $text
                $item.Remove('reasonSpec')
            }
            $expanded.Add($item)
        }
        return ,$expanded.ToArray()
    }

    function script:New-MockAzContext {
        param(
            [string]$SubId = $script:SubId,
            [string]$TenantId = $script:TenantId,
            [string]$EnvName = 'AzureCloud'
        )
        return [pscustomobject]@{
            Name         = 'avdops-waivers-mock'
            Subscription = [pscustomobject]@{ Id = $SubId; Name = 'lab-sub' }
            Tenant       = [pscustomobject]@{ Id = $TenantId }
            Environment  = [pscustomobject]@{ Name = $EnvName }
        }
    }

    $script:CreatedGlobalStubs = [System.Collections.Generic.List[string]]::new()
    $azStubDefs = [ordered]@{
        'Get-AzSubscription'             = 'param($SubscriptionId, $DefaultProfile)'
        'Invoke-AzRestMethod'            = 'param($Method, $Path, $Payload, $DefaultProfile)'
        'Get-AzRoleAssignment'           = 'param($Scope, $DefaultProfile)'
        'Get-AzResourceProvider'         = 'param($ProviderNamespace, $DefaultProfile)'
        'Get-AzResourceGroup'            = 'param($Name, $Tag, $DefaultProfile)'
        'Get-AzVMUsage'                  = 'param($Location, $DefaultProfile)'
        'Get-AzComputeResourceSku'       = 'param($Location, $DefaultProfile)'
        'Get-AzMarketplaceTerms'         = 'param($Publisher, $Product, $Name, $DefaultProfile)'
        'Get-AzResource'                 = 'param($ResourceId, $ResourceGroupName, $ResourceType, $Tag, $DefaultProfile)'
        'Get-AzVirtualNetwork'           = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzNetworkUsage'             = 'param($Location, $DefaultProfile)'
        'Get-AzStorageUsage'             = 'param($Location, $DefaultProfile)'
        'Get-AzKeyVault'                 = 'param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzKeyVaultManagedHsm'       = 'param($Name, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzSubscriptionDeployment'   = 'param($Name, $DefaultProfile)'
    }

    foreach ($kv in $azStubDefs.GetEnumerator()) {
        if (-not (Test-Path -Path "Function:\global:$($kv.Key)")) {
            if (Test-Path -Path "Alias:\$($kv.Key)") {
                Remove-Item -Path "Alias:\$($kv.Key)" -Force -ErrorAction SilentlyContinue
            }
            $sb = [scriptblock]::Create("[CmdletBinding()]`n$($kv.Value)`nreturn `$null")
            Set-Item -Path "Function:\global:$($kv.Key)" -Value $sb
            $script:CreatedGlobalStubs.Add($kv.Key)
        }
    }

    Import-Module -Name $script:ModulePath -Force

    $script:ContractBundle = Get-DeployContract -RepoRoot $script:RepoRoot -ForceReload
    $script:ConfigSchema = Read-DeployJsonSafe -Path $script:ConfigSchemaPath
    $script:CheckpointSchema = Read-DeployJsonSafe -Path $script:CheckpointSchemaPath
    $script:ConformanceDoc = Read-DeployJsonSafe -Path $script:ConformancePath
    $script:ConformanceNowUtc = [DateTimeOffset]::Parse(
        [string]$script:ConformanceDoc['nowUtc'],
        [System.Globalization.CultureInfo]::InvariantCulture
    )
}

AfterAll {
    foreach ($fnName in @($script:CreatedGlobalStubs)) {
        Remove-Item -Path "Function:\global:$fnName" -ErrorAction SilentlyContinue
    }
}

Describe '1. Shared 21-Case Security Waivers Conformance Suite (deploy-config/v2 + C38)' {
    It 'loads exactly 21 conformance cases from security-waivers-conformance.json' {
        @($script:ConformanceDoc['cases']).Count | Should -Be 21
    }

    It 'validates conformance case "<CaseId>" against deploy-config.schema.json and C38 threat-register.json' -ForEach $script:DiscoveryConformanceCases {
        $rawCase = $script:ConformanceDoc['cases'][$CaseIndex]
        $cfg = Copy-OrderedDeep -Value $script:ConformanceDoc['baseConfig']
        $cfg['securityWaivers'] = Expand-ConformanceWaiverList -Case $rawCase

        $schemaRes = Test-DeployJsonSchema -Data $cfg -Schema $script:ConfigSchema
        $waiverRes = Test-DeploySecurityWaivers -Config $cfg -NowUtc $script:ConformanceNowUtc `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot

        if ($ExpectValid) {
            $schemaRes.Valid | Should -BeTrue -Because "case '$CaseId' must satisfy deploy-config.schema.json (errors: $($schemaRes.Errors -join '; '))"
            $waiverRes.Valid | Should -BeTrue -Because "case '$CaseId' must pass Test-DeploySecurityWaivers (errors: $($waiverRes.Errors -join '; '))"
            $waiverRes.ErrorTags.Count | Should -Be 0
        }
        else {
            ($schemaRes.Valid -and $waiverRes.Valid) | Should -BeFalse -Because "case '$CaseId' must fail validation with tag '$ExpectErrorTag'"
            $waiverRes.Valid | Should -BeFalse -Because "case '$CaseId' must fail Test-DeploySecurityWaivers with tag '$ExpectErrorTag'"
            $waiverRes.ErrorTags | Should -Contain $ExpectErrorTag
            if ($ExpectErrorTag -eq 'schema') {
                $schemaRes.Valid | Should -BeFalse -Because "schema case '$CaseId' must also fail Test-DeployJsonSchema"
            }
        }
    }
}

Describe '2. Test-DeployPreflight Secure Defaults, isLab 3-Exemption Rule, Metered Waivers, and Scope Binding' {
    BeforeAll {
        $script:PfTemp = New-IsolatedTempDir -Prefix 'avdops-pf-waiver-'
        $script:AllowMissingPath = Join-Path $script:PfTemp 'missing/lab-subscriptions.json'
        $script:AllRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        function script:Enable-HappyPreflightMock {
            Mock -ModuleName FederalAvdDeploy Get-AzSubscription {
                [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } }
            }
            Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $script:AllRps }
            Mock -ModuleName FederalAvdDeploy Get-AzVMUsage {
                @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 20 })
            }
            Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku {
                @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() })
            }
            Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
            Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
            Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzNetworkUsage { @() }
            Mock -ModuleName FederalAvdDeploy Get-AzStorageUsage { @() }
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:PfTemp) {
            Remove-Item -LiteralPath $script:PfTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'rejects unwaived storagePublicNetworkAccess Enabled/EnabledWithRestrictions and passes when waived with AVD-T15' {
        Enable-HappyPreflightMock
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }
        $now = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)

        foreach ($pna in @('Enabled', 'EnabledWithRestrictions')) {
            $unwaivedCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $unwaivedCfg['storagePublicNetworkAccess'] = $pna

            $resFail = Test-DeployPreflight -Config $unwaivedCfg -PinnedContexts $ctxMap `
                -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
                -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
            $resFail.Passed | Should -BeFalse
            ($resFail.Errors -join "`n") | Should -Match 't15-storage-disable-public-network'
        }

        $waivedCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $waivedCfg['storagePublicNetworkAccess'] = 'Enabled'
        $waivedCfg['securityWaivers'] = @(
            [ordered]@{
                controlId  = 't15-storage-disable-public-network'
                threatId   = 'AVD-T15'
                reason     = 'Temporary lab validation with storage network ACL exception.'
                issuedUtc  = '2026-12-20T00:00:00Z'
                expiresUtc = '2027-01-15T00:00:00Z'
                approvedBy = 'security-lead'
            }
        )
        $validCostEstimate = [ordered]@{
            schema         = 'written-cost-estimate/v2'
            estimateDigest = ('a' * 64)
        }

        $resPass = Test-DeployPreflight -Config $waivedCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -WrittenCostEstimate $validCostEstimate `
            -RequireCostEstimateForMeteredWaivers -RepoRoot $script:RepoRoot
        $resPass.Passed | Should -BeTrue
        $resPass.SecurityWaivers.WaivedControlIds | Should -Contain 't15-storage-disable-public-network'
    }

    It 'enforces isLab=true approved subscription requirement and strictly limits exemptions to the 3 documented controls' {
        Enable-HappyPreflightMock
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }
        $now = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)

        # Unapproved subscription fails closed in -Unattended and non-Unattended
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 404; Content = '' } }
        $labCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        {
            Test-DeployPreflight -Config $labCfg -PinnedContexts $ctxMap `
                -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
                -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        } | Should -Throw '*Out-of-band isLab marker*'

        $nonUnattendedFail = Test-DeployPreflight -Config $labCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $nonUnattendedFail.Passed | Should -BeFalse
        ($nonUnattendedFail.Errors -join "`n") | Should -Match 'out-of-band lab marker'

        # Approved lab subscription passes with Exemption 1 (keyVaultEnablePurgeProtection=false) and Exemption 2 (auditRetentionDays<=31)
        Enable-HappyPreflightMock
        $labCfg['auditRetentionDays'] = 31
        $labOk = Test-DeployPreflight -Config $labCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $labOk.Passed | Should -BeTrue

        # auditRetentionDays > 31 fails even when isLab=true
        $labOverRet = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $labOverRet['auditRetentionDays'] = 32
        $labOverRetRes = Test-DeployPreflight -Config $labOverRet -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $labOverRetRes.Passed | Should -BeFalse
        ($labOverRetRes.Errors -join "`n") | Should -Match 'caf-audit-retention-gate'

        # isLab=false cannot relax keyVaultEnablePurgeProtection
        $prodCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $prodCfg['isLab'] = $false
        $prodCfg['externalAttachEligible'] = $false
        $prodCfg['keyVaultEnablePurgeProtection'] = $false
        $prodPurgeFail = Test-DeployPreflight -Config $prodCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $prodPurgeFail.Passed | Should -BeFalse
        ($prodPurgeFail.Errors -join "`n") | Should -Match 'keyVaultEnablePurgeProtection=false'

        # Exemption 3: threat-register.json marks t17-immutable-rsv-backups as prod-only & non-waivable
        $reg = Read-DeployJsonSafe -Path $script:ThreatRegisterPath
        $t17 = @($reg['threats'] | Where-Object { $_['id'] -eq 'AVD-T17' })[0]
        $t17Rsv = @($t17['controls'] | Where-Object { $_['controlId'] -eq 't17-immutable-rsv-backups' })[0]
        $t17Rsv['applicability'] | Should -Be 'prod-only'
        $t17Rsv['waivable'] | Should -BeFalse

        # isLab=true STILL rejects non-exempt controls:
        # 1) Relaxed storagePublicNetworkAccess without waiver
        $labRelaxedPna = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $labRelaxedPna['storagePublicNetworkAccess'] = 'Enabled'
        $labRelaxedPnaRes = Test-DeployPreflight -Config $labRelaxedPna -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $labRelaxedPnaRes.Passed | Should -BeFalse

        # 2) Schema rejects unknown relaxed property such as denySessionHostEastWest=false
        $labEastWest = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $labEastWest['denySessionHostEastWest'] = $false
        (Test-DeployJsonSchema -Data $labEastWest -Schema $script:ConfigSchema).Valid | Should -BeFalse

        # 3) Hard-floor non-waivable controls (zero-RBAC MI, Tier 0 RG separation) remain rejected even with isLab=true
        foreach ($nonExemptFloor in @(
            @{ threatId = 'AVD-T11'; controlId = 't11-zero-rbac-session-host-mi-imds' },
            @{ threatId = 'AVD-T17'; controlId = 't17-tier0-rg-isolation' }
        )) {
            $floorCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $floorCfg['securityWaivers'] = @(
                [ordered]@{
                    controlId  = $nonExemptFloor.controlId
                    threatId   = $nonExemptFloor.threatId
                    reason     = 'Lab attempt to bypass hard-floor non-waivable security control.'
                    issuedUtc  = '2026-12-20T00:00:00Z'
                    expiresUtc = '2027-01-15T00:00:00Z'
                    approvedBy = 'security-lead'
                }
            )
            $floorRes = Test-DeployPreflight -Config $floorCfg -PinnedContexts $ctxMap `
                -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
                -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
            $floorRes.Passed | Should -BeFalse
            $floorRes.SecurityWaivers.ErrorTags | Should -Contain 'non_waivable'
        }

        # 4) Invalid/expired waivers on pooled RDP redirection, Trusted Launch, and east-west egress fail even when isLab=true
        foreach ($ctrl in @(
            @{ threatId = 'AVD-T06'; controlId = 't06-pooled-restrict-rdp-redirection' },
            @{ threatId = 'AVD-T09'; controlId = 't09-trusted-launch-secure-boot-vtpm' },
            @{ threatId = 'AVD-T12'; controlId = 't12-deny-session-host-east-west-egress' }
        )) {
            $expiredCtrlCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
            $expiredCtrlCfg['securityWaivers'] = @(
                [ordered]@{
                    controlId  = $ctrl.controlId
                    threatId   = $ctrl.threatId
                    reason     = 'Expired waiver for non-exempt lab control must still be rejected.'
                    issuedUtc  = '2026-11-01T00:00:00Z'
                    expiresUtc = '2026-12-01T00:00:00Z'
                    approvedBy = 'security-lead'
                }
            )
            $expiredCtrlRes = Test-DeployPreflight -Config $expiredCtrlCfg -PinnedContexts $ctxMap `
                -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
                -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
            $expiredCtrlRes.Passed | Should -BeFalse
            $expiredCtrlRes.SecurityWaivers.ErrorTags | Should -Contain 'expired'
        }
    }

    It 'requires written-cost-estimate/v2 re-evaluation when a waiver toggles a metered control' {
        Enable-HappyPreflightMock
        $ctxMap = @{ $script:SubId = (New-MockAzContext) }
        $now = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)

        $meteredCfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $meteredCfg['securityWaivers'] = @(
            [ordered]@{
                controlId  = 't05-avd-private-link-hub-peered'
                threatId   = 'AVD-T05'
                reason     = 'Waiver toggling metered Private Link control for lab validation.'
                issuedUtc  = '2026-12-20T00:00:00Z'
                expiresUtc = '2027-01-15T00:00:00Z'
                approvedBy = 'security-lead'
            }
        )

        # Without -RequireCostEstimateForMeteredWaivers: emits warning and flags RequiresCostEstimateReevaluation
        $warnOnly = Test-DeployPreflight -Config $meteredCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $warnOnly.RequiresCostEstimateReevaluation | Should -BeTrue
        $warnOnly.MeteredWaiverControlIds | Should -Contain 't05-avd-private-link-hub-peered'
        ($warnOnly.Warnings -join "`n") | Should -Match 'written-cost-estimate/v2'

        # With -RequireCostEstimateForMeteredWaivers and no estimate -> fails closed
        $missingEstFail = Test-DeployPreflight -Config $meteredCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -RequireCostEstimateForMeteredWaivers -RepoRoot $script:RepoRoot
        $missingEstFail.Passed | Should -BeFalse
        ($missingEstFail.Errors -join "`n") | Should -Match 'written-cost-estimate/v2'

        # With legacy/invalid writtenCostEstimate -> fails closed
        $badEstFail = Test-DeployPreflight -Config $meteredCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -WrittenCostEstimate @{ schema = 'written-cost-estimate/v1'; estimateDigest = '' } `
            -RequireCostEstimateForMeteredWaivers -RepoRoot $script:RepoRoot
        $badEstFail.Passed | Should -BeFalse

        # With valid written-cost-estimate/v2 -> passes
        $goodEstPass = Test-DeployPreflight -Config $meteredCfg -PinnedContexts $ctxMap `
            -LabSubscriptionsPath $script:AllowMissingPath -Unattended -NowUtc $now `
            -ThreatRegisterPath $script:ThreatRegisterPath -WrittenCostEstimate @{ schema = 'written-cost-estimate/v2'; estimateDigest = ('b' * 64) } `
            -RequireCostEstimateForMeteredWaivers -RepoRoot $script:RepoRoot
        $goodEstPass.Passed | Should -BeTrue
    }

    It 'enforces (targetSubscriptionId, cloud) scope binding on securityWaivers[]' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $now = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)
        $cfg['securityWaivers'] = @(
            [ordered]@{
                controlId  = 't05-avd-private-link-hub-peered'
                threatId   = 'AVD-T05'
                reason     = 'Scoped waiver bound to subscription and commercial cloud.'
                issuedUtc  = '2026-12-20T00:00:00Z'
                expiresUtc = '2027-01-15T00:00:00Z'
                approvedBy = 'security-lead'
            }
        )

        $subMismatch = Test-DeploySecurityWaivers -Config $cfg -NowUtc $now `
            -ExpectedSubscriptionId $script:ForeignSubId -ExpectedCloud 'commercial' `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $subMismatch.Valid | Should -BeFalse
        $subMismatch.ErrorTags | Should -Contain 'scope_mismatch'

        $cloudMismatch = Test-DeploySecurityWaivers -Config $cfg -NowUtc $now `
            -ExpectedSubscriptionId $script:SubId -ExpectedCloud 'usgov' `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $cloudMismatch.Valid | Should -BeFalse
        $cloudMismatch.ErrorTags | Should -Contain 'scope_mismatch'

        $exactMatch = Test-DeploySecurityWaivers -Config $cfg -NowUtc $now `
            -ExpectedSubscriptionId $script:SubId -ExpectedCloud 'commercial' `
            -ThreatRegisterPath $script:ThreatRegisterPath -RepoRoot $script:RepoRoot
        $exactMatch.Valid | Should -BeTrue
        $exactMatch.BoundSubscriptionId | Should -Be $script:SubId
        $exactMatch.BoundCloud | Should -Be 'commercial'
    }
}

Describe '3. Resume-FederalAvdDeploy Waiver Re-Validation and Scope Binding ($0 Offline)' {
    BeforeAll {
        $script:ResumeTemp = New-IsolatedTempDir -Prefix 'avdops-resume-waiver-'
        $script:HmacDir = Join-Path $script:ResumeTemp 'hmac'

        function script:New-SignedResumeCheckpoint {
            param(
                [Parameter(Mandatory)][string]$DirName,
                [Parameter(Mandatory)][System.Collections.IDictionary]$ConfigOverrides,
                [string]$CheckpointCloudOverride = '',
                [DateTimeOffset]$PriceNowUtc = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)
            )
            $runDir = Join-Path $script:ResumeTemp $DirName
            [void](New-HardenedDirectory -Path $runDir)
            $cpPath = Join-Path $runDir 'deploy-checkpoint.json'

            $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
            $cp['federalAvdRef'] = [string]$script:ContractBundle.Contract['pinnedSha40']
            $cp['resolvedConfig']['federalAvdRef'] = $cp['federalAvdRef']
            $cp['teardownDeadlineUtc'] = '2027-02-01T00:00:00Z'
            $cp['resolvedConfig']['teardownDeadlineUtc'] = '2027-02-01T00:00:00Z'

            foreach ($k in $ConfigOverrides.Keys) {
                $cp['resolvedConfig'][$k] = $ConfigOverrides[$k]
            }
            if (-not [string]::IsNullOrWhiteSpace($CheckpointCloudOverride)) {
                $cp['cloud'] = $CheckpointCloudOverride
            }

            $cp['resolvedConfigDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cp['resolvedConfig'])

            $prices = Get-DeployPrices -Config $cp['resolvedConfig'] -NowUtc $PriceNowUtc -RepoRoot $script:RepoRoot
            $est = Get-DeployCostEstimate -Config $cp['resolvedConfig'] -PriceData $prices -GoBatchRef 'go batch lab-20261224-01 $500.00' -RepoRoot $script:RepoRoot
            $cp['writtenCostEstimate'] = $est.WrittenCostEstimate
            $cp['estimateDigest'] = $est.EstimateDigest

            $cp.Remove('checkpointHmac')
            $cp['checkpointHmac'] = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $cp) -KeyDirectory $script:HmacDir -CreateKeyIfMissing

            $json = [System.Text.Json.JsonSerializer]::Serialize(
                $cp,
                [object],
                [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true }
            )
            [void](Write-AtomicHardenedFile -Path $cpPath -Content $json -BaseDirectory $runDir)

            return [pscustomobject]@{
                CheckpointPath = $cpPath
                OutputDir      = $runDir
                EstimateDigest = $est.EstimateDigest
            }
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:ResumeTemp) {
            Remove-Item -LiteralPath $script:ResumeTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'resumes cleanly with a valid active waiver at NowUtc and rejects expired, tampered, smuggled, mismatched, or lapsed waivers' {
        $pinFn = {
            param($Sub, $Ten, $CloudName)
            $envName = if ($CloudName -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
            return (New-MockAzContext -SubId $Sub -TenantId $Ten -EnvName $envName)
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded' } }

        $validWaiver = @(
            [ordered]@{
                controlId  = 't15-storage-disable-public-network'
                threatId   = 'AVD-T15'
                reason     = 'Approved temporary storage public network waiver during lab run.'
                issuedUtc  = '2026-12-20T00:00:00Z'
                expiresUtc = '2027-01-10T00:00:00Z'
                approvedBy = 'security-lead'
            }
        )

        # 1. Valid active waiver at NowUtc = 2026-12-29T18:00:00Z -> ExitCode 0
        $okCp = New-SignedResumeCheckpoint -DirName 'cp-valid' -ConfigOverrides @{
            storagePublicNetworkAccess = 'Enabled'
            securityWaivers            = $validWaiver
        }
        $nowActive = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)
        $resOk = Resume-FederalAvdDeploy -CheckpointPath $okCp.CheckpointPath `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
            -ApproveEstimate 500 -ApproveEstimateDigest $okCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
            -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowActive `
            -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
            -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        $resOk.ExitCode | Should -Be 0
        $resOk.CheckpointData['verificationState'] | Should -Be 'deployed_pending_verification'

        # 2. Same checkpoint resumed AFTER waiver expiry (2027-01-15, still before teardownDeadlineUtc 2027-02-01) -> fails closed
        $nowExpired = [DateTimeOffset]::Parse('2027-01-15T00:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)
        {
            Resume-FederalAvdDeploy -CheckpointPath $okCp.CheckpointPath `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
                -ApproveEstimate 500 -ApproveEstimateDigest $okCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowExpired `
                -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
                -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*expired*'

        # 3. Tampered waiver in checkpoint without updating digest/HMAC -> fails closed
        $tamperedRaw = Read-DeployJsonSafe -Path $okCp.CheckpointPath
        $tamperedRaw['resolvedConfig']['securityWaivers'][0]['expiresUtc'] = '2027-01-25T00:00:00Z'
        $tamperDir = Join-Path $script:ResumeTemp 'cp-tampered-raw'
        [void](New-HardenedDirectory -Path $tamperDir)
        $tamperPath = Join-Path $tamperDir 'deploy-checkpoint.json'
        $tamperJson = [System.Text.Json.JsonSerializer]::Serialize($tamperedRaw, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
        [void](Write-AtomicHardenedFile -Path $tamperPath -Content $tamperJson -BaseDirectory $tamperDir)
        {
            Resume-FederalAvdDeploy -CheckpointPath $tamperPath `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
                -ApproveEstimate 500 -ApproveEstimateDigest $okCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowActive `
                -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
                -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*resolvedConfigDigest mismatch*'

        # 4. Re-signed checkpoint with smuggling character in waiver reason -> fails closed
        $smuggledReason = 'Tampered waiver ' + [char]::ConvertFromUtf32(0x200B) + ' with zero-width space.'
        $smuggledCp = New-SignedResumeCheckpoint -DirName 'cp-smuggled' -ConfigOverrides @{
            securityWaivers = @(
                [ordered]@{
                    controlId  = 't05-avd-private-link-hub-peered'
                    threatId   = 'AVD-T05'
                    reason     = $smuggledReason
                    issuedUtc  = '2026-12-20T00:00:00Z'
                    expiresUtc = '2027-01-10T00:00:00Z'
                    approvedBy = 'security-lead'
                }
            )
        }
        {
            Resume-FederalAvdDeploy -CheckpointPath $smuggledCp.CheckpointPath `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
                -ApproveEstimate 500 -ApproveEstimateDigest $smuggledCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowActive `
                -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
                -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw

        # 5. Re-signed checkpoint with cloud scope mismatch between checkpoint and resolvedConfig -> fails closed
        $cloudMismatchCp = New-SignedResumeCheckpoint -DirName 'cp-cloud-mismatch' -ConfigOverrides @{
            securityWaivers = $validWaiver
        } -CheckpointCloudOverride 'usgov'
        {
            Resume-FederalAvdDeploy -CheckpointPath $cloudMismatchCp.CheckpointPath `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
                -ApproveEstimate 500 -ApproveEstimateDigest $cloudMismatchCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowActive `
                -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
                -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*scope_mismatch*'

        # 6. Re-signed checkpoint with relaxed storagePublicNetworkAccess and NO waiver -> fails closed
        $lapsedPnaCp = New-SignedResumeCheckpoint -DirName 'cp-lapsed-pna' -ConfigOverrides @{
            storagePublicNetworkAccess = 'EnabledWithRestrictions'
            securityWaivers            = @()
        }
        {
            Resume-FederalAvdDeploy -CheckpointPath $lapsedPnaCp.CheckpointPath `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
                -ApproveEstimate 500 -ApproveEstimateDigest $lapsedPnaCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowActive `
                -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
                -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*t15-storage-disable-public-network*'
    }

    It 'fails closed in Resume-FederalAvdDeploy when checkpointHmac is stripped and verificationState is tampered' {
        $pinFn = {
            param($Sub, $Ten, $CloudName)
            $envName = if ($CloudName -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
            return (New-MockAzContext -SubId $Sub -TenantId $Ten -EnvName $envName)
        }
        $nowActive = [DateTimeOffset]::Parse('2026-12-29T18:00:00Z', [System.Globalization.CultureInfo]::InvariantCulture)
        $baseCp = New-SignedResumeCheckpoint -DirName 'cp-hmac-strip-base' -ConfigOverrides @{}

        $strippedRaw = Read-DeployJsonSafe -Path $baseCp.CheckpointPath
        $strippedRaw['verificationState'] = 'verified'
        $strippedRaw.Remove('checkpointHmac') | Out-Null

        $stripDir = Join-Path $script:ResumeTemp 'cp-hmac-stripped'
        [void](New-HardenedDirectory -Path $stripDir)
        $stripPath = Join-Path $stripDir 'deploy-checkpoint.json'
        $stripJson = [System.Text.Json.JsonSerializer]::Serialize($strippedRaw, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
        [void](Write-AtomicHardenedFile -Path $stripPath -Content $stripJson -BaseDirectory $stripDir)

        {
            Resume-FederalAvdDeploy -CheckpointPath $stripPath `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -Unattended `
                -ApproveEstimate 500 -ApproveEstimateDigest $baseCp.EstimateDigest -GoBatchRef 'go batch lab-20261224-01 $500.00' `
                -PollMaxAttempts 1 -PollIntervalSeconds 0 -NowUtc $nowActive `
                -ThreatRegisterPath $script:ThreatRegisterPath -HmacKeyDirectory $script:HmacDir `
                -PinContextFn $pinFn -RepoRoot $script:RepoRoot
        } | Should -Throw '*checkpointHmac is missing*'
    }
}

Describe '4. Resolve-DeployCloudParity Split Azure/Graph Fail-Closed Rules' {
    It 'maps commercial cloud to commercial Azure and Graph profiles' {
        $com = Resolve-DeployCloudParity -Cloud 'commercial'
        $com.AzureCloud | Should -Be 'commercial'
        $com.GraphCloud | Should -Be 'commercial'
        $com.AzureCheckStatus | Should -Be 'evaluate'
        $com.GraphCheckStatus | Should -Be 'evaluate'
        $com.FailClosed | Should -BeFalse

        $comNoGraph = Resolve-DeployCloudParity -Cloud 'commercial' -GraphCloud 'none'
        $comNoGraph.AzureCloud | Should -Be 'commercial'
        $comNoGraph.GraphCloud | Should -Be 'none'
        $comNoGraph.GraphCheckStatus | Should -Be 'skipped'
        $comNoGraph.FailClosed | Should -BeFalse
    }

    It 'fails closed to unknown for Graph when usgov omits graphCloud and never infers m365-gcch' {
        $govNoGraph = Resolve-DeployCloudParity -Cloud 'usgov'
        $govNoGraph.AzureCloud | Should -Be 'azure-usgov'
        $govNoGraph.GraphCloud | Should -Be 'unknown'
        $govNoGraph.AzureCheckStatus | Should -Be 'evaluate'
        $govNoGraph.GraphCheckStatus | Should -Be 'unknown'
        $govNoGraph.FailClosed | Should -BeTrue
    }

    It 'evaluates azure-usgov and m365-gcch when graphCloud is explicitly m365-gcch' {
        $govGcch = Resolve-DeployCloudParity -Cloud 'usgov' -GraphCloud 'm365-gcch'
        $govGcch.AzureCloud | Should -Be 'azure-usgov'
        $govGcch.GraphCloud | Should -Be 'm365-gcch'
        $govGcch.AzureCheckStatus | Should -Be 'evaluate'
        $govGcch.GraphCheckStatus | Should -Be 'evaluate'
        $govGcch.FailClosed | Should -BeFalse
    }

    It 'supports azure-dod / m365-dod profiles and fails closed on secret clouds' {
        $dodBoth = Resolve-DeployCloudParity -Cloud 'usgov' -AzureCloud 'azure-dod' -GraphCloud 'm365-dod'
        $dodBoth.AzureCloud | Should -Be 'azure-dod'
        $dodBoth.GraphCloud | Should -Be 'm365-dod'
        $dodBoth.AzureCheckStatus | Should -Be 'evaluate'
        $dodBoth.GraphCheckStatus | Should -Be 'evaluate'
        $dodBoth.FailClosed | Should -BeFalse

        $dodNoGraph = Resolve-DeployCloudParity -Cloud 'usgov' -AzureCloud 'azure-dod'
        $dodNoGraph.AzureCloud | Should -Be 'azure-dod'
        $dodNoGraph.GraphCloud | Should -Be 'unknown'
        $dodNoGraph.GraphCheckStatus | Should -Be 'unknown'
        $dodNoGraph.FailClosed | Should -BeTrue

        foreach ($secCloud in @('secret', 'topsecret', 'ussec')) {
            $secRes = Resolve-DeployCloudParity -Cloud $secCloud
            $secRes.AzureCloud | Should -Be 'not_supported'
            $secRes.GraphCloud | Should -Be 'not_supported'
            $secRes.AzureCheckStatus | Should -Be 'blocked'
            $secRes.GraphCheckStatus | Should -Be 'blocked'
            $secRes.FailClosed | Should -BeTrue
            $secRes.Note | Should -Match 'not publicly documented'
        }
    }
}

Describe '5. Set-DeployVerificationState Lifecycle Progression and Schema Validation' {
    BeforeAll {
        $script:VerTemp = New-IsolatedTempDir -Prefix 'avdops-ver-'
        $script:VerHmacDir = Join-Path $script:VerTemp 'hmac'
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:VerTemp) {
            Remove-Item -LiteralPath $script:VerTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'persists all 6 valid verificationState values cleanly with valid HMAC and checkpoint schema compliance' {
        $runDir = Join-Path $script:VerTemp 'states-run'
        [void](New-HardenedDirectory -Path $runDir)
        $cpPath = Join-Path $runDir 'deploy-checkpoint.json'
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture

        $validStates = @(
            'configuration_validated',
            'deployment_in_progress',
            'deployed_pending_verification',
            'verified',
            'verification_failed',
            'verification_unavailable'
        )

        foreach ($state in $validStates) {
            $ret = Set-DeployVerificationState -CheckpointData $cp -VerificationState $state `
                -CheckpointPath $cpPath -OutputPath $runDir -HmacKeyDirectory $script:VerHmacDir
            $ret | Should -Be $state

            $persisted = Read-DeployJsonSafe -Path $cpPath
            $persisted['verificationState'] | Should -Be $state
            (Test-DeployJsonSchema -Data $persisted -Schema $script:CheckpointSchema).Valid | Should -BeTrue
            (Test-DeployCheckpointHmac -CheckpointData $persisted -HmacKeyDirectory $script:VerHmacDir) | Should -BeTrue
        }
    }

    It 'fails closed on invalid verificationState values in Set-DeployVerificationState and deploy-checkpoint.schema.json' {
        $cp = Read-DeployJsonSafe -Path $script:ValidCheckpointFixture
        {
            Set-DeployVerificationState -CheckpointData $cp -VerificationState 'invalid_state'
        } | Should -Throw

        $cp['verificationState'] = 'invalid_state'
        (Test-DeployJsonSchema -Data $cp -Schema $script:CheckpointSchema).Valid | Should -BeFalse
    }
}
