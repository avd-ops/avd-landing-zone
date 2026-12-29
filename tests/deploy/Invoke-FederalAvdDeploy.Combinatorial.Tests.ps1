# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:LegalityPath = Join-Path $PSScriptRoot 'fixtures/combinatorial-legality.json'
    $script:FullSnapshotPath = Join-Path $PSScriptRoot 'fixtures/federalavd-template-params.snapshot.json'

    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:VnetId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1"
    $script:SubnetId = "$($script:VnetId)/subnets/snet-hp"
    $script:LaId = "/subscriptions/$($script:SubId)/resourceGroups/rg-ops/providers/Microsoft.OperationalInsights/workspaces/law-1"

    $script:ComboTempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('avdops-combo-' + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant())
    [void][System.IO.Directory]::CreateDirectory($script:ComboTempRoot)

    # Snapshot and replace global Get-AzKeyVault / Get-AzKeyVaultSecret cleanly so sibling test files are unaffected
    $kvStubDefs = [ordered]@{
        'Get-AzKeyVault'       = 'param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzKeyVaultSecret' = 'param($VaultName, $Name, $DefaultProfile)'
    }
    $script:ComboAzCmds = @($kvStubDefs.Keys)
    $script:ComboAzFuncSnapshot = @{}
    $script:ComboAzAliasSnapshot = @{}
    foreach ($cmdName in $script:ComboAzCmds) {
        if (Test-Path -Path "Function:\global:$cmdName") {
            $script:ComboAzFuncSnapshot[$cmdName] = (Get-Item -Path "Function:\global:$cmdName").ScriptBlock
        }
        if (Test-Path -Path "Alias:\$cmdName") {
            $script:ComboAzAliasSnapshot[$cmdName] = (Get-Item -Path "Alias:\$cmdName").Definition
            Remove-Item -Path "Alias:\$cmdName" -Force -ErrorAction SilentlyContinue
        }
        $stubSb = [scriptblock]::Create("[CmdletBinding()]`n$($kvStubDefs[$cmdName])`nthrow 'Unmocked Az call forbidden in combinatorial suite: $cmdName'")
        Set-Item -Path "Function:\global:$cmdName" -Value $stubSb
    }

    Import-Module -Name $script:ModulePath -Force

    $script:StageToTemplateKey = @{
        networking     = 'networking'
        sharedServices = 'sharedServices'
        poc            = 'hostpoolPoc'
        standard       = 'hostpool'
        automated      = 'automatedHostPool'
    }

    function script:New-ComboAzContext {
        return [pscustomobject]@{
            Name         = 'avdops-combo-mock'
            Subscription = [pscustomobject]@{ Id = $script:SubId; Name = 'lab-sub' }
            Tenant       = [pscustomobject]@{ Id = $script:TenantId }
            Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
        }
    }

    function script:New-ComboConfigForCell {
        param([System.Collections.IDictionary]$Cell, [string]$Sha40)

        $pathVal = if ($Cell.Contains('path') -and $Cell['path']) { [string]$Cell['path'] } else { 'standard' }
        $cloudVal = if ($Cell.Contains('cloud') -and $Cell['cloud']) { [string]$Cell['cloud'] } else { 'commercial' }
        $reuse = if ($Cell.Contains('reuseExisting') -and $Cell['reuseExisting']) { [string]$Cell['reuseExisting'] } else { 'all-off' }
        $netMode = if ($Cell.Contains('networkingMode') -and $Cell['networkingMode']) { [string]$Cell['networkingMode'] } else { 'nat' }

        $reuseKv = ($reuse -in @('all-on', 'kv-only'))
        $reuseLa = ($reuse -in @('all-on', 'la-only'))
        $reuseVnet = ($reuse -in @('all-on', 'vnet-only'))

        $deployNet = if ($pathVal -eq 'poc') { $false } else { ($netMode -ne 'existing' -and -not $reuseVnet) }
        $deploySs = if ($pathVal -eq 'poc') { $false } else { [bool]$Cell['sharedServices'] }
        $routing = if ($netMode -eq 'existing') { 'default' } else { $netMode }

        $diskMgmt = 'PlatformManaged'
        $fsKeyMgmt = 'PlatformManaged'
        $km = [string]$Cell['keyManagement']
        if ($km -eq 'CustomerManagedHSM') {
            $diskMgmt = 'CustomerManagedHSM'
            $fsKeyMgmt = 'CustomerManagedHSM'
        }
        elseif ($km -eq 'CustomerManaged') {
            $fsKeyMgmt = 'CustomerManaged'
            $diskMgmt = if ($pathVal -eq 'poc') { 'PlatformManaged' } else { 'CustomerManaged' }
        }
        elseif ($pathVal -eq 'automated') {
            $diskMgmt = 'CustomerManaged'
        }

        $cfg = [ordered]@{
            schema                           = 'deploy-config/v1'
            federalAvdRef                    = $Sha40
            labRunId                         = 'lab-20261224-01'
            path                             = $pathVal
            cloud                            = $cloudVal
            location                         = if ($cloudVal -eq 'usgov') { 'usgovvirginia' } else { 'eastus2' }
            tenantId                         = $script:TenantId
            approvedSubscriptions            = @($script:SubId)
            targetSubscriptionId             = $script:SubId
            identifier                       = 'avdlab'
            virtualMachineNamePrefix         = 'avdsh'
            identitySolution                 = if ($Cell.Contains('identitySolution') -and $Cell['identitySolution']) { [string]$Cell['identitySolution'] } else { 'EntraKerberos-CloudOnly' }
            isLab                            = $true
            teardownDeadlineUtc              = '2027-01-15T00:00:00Z'
            horizonDays                      = 31
            sessionHostCount                 = 1
            virtualMachineSize               = 'Standard_D4ads_v5'
            deployNetworking                 = $deployNet
            defaultRouting                   = $routing
            deploySharedServices             = $deploySs
            deployFSLogixStorage             = $true
            storageBackend                   = if ($Cell.Contains('storageBackend') -and $Cell['storageBackend']) { [string]$Cell['storageBackend'] } else { 'azureFiles' }
            enableMonitoring                 = $true
            reuseExistingKeyVault            = $reuseKv
            reuseExistingLogAnalyticsWorkspace = $reuseLa
            keyVaultEnablePurgeProtection    = if ($reuseKv) { $true } else { $false }
            keyVaultRetentionInDays          = 90
            keyManagementDisks               = $diskMgmt
            fslogixKeyManagementStorage      = $fsKeyMgmt
            enableVmAutoShutdown             = $true
            externalAttachEligible           = $true
            keyVaultSecretRefs               = [ordered]@{
                virtualMachineAdminUserName = [ordered]@{ vaultName = 'kv-lab-01'; secretName = 'vm-user' }
                virtualMachineAdminPassword = [ordered]@{ vaultName = 'kv-lab-01'; secretName = 'vm-pass' }
                domainJoinUserPrincipalName = [ordered]@{ vaultName = 'kv-lab-01'; secretName = 'dj-user' }
                domainJoinUserPassword      = [ordered]@{ vaultName = 'kv-lab-01'; secretName = 'dj-pass' }
            }
        }

        if ($routing -eq 'nva') {
            $cfg['nvaIpAddress'] = '10.0.0.4'
        }
        if (-not $deployNet -and $pathVal -ne 'poc') {
            $cfg['existingVnetResourceId'] = $script:VnetId
            $cfg['existingSubnetResourceId'] = $script:SubnetId
        }
        if ($reuseLa) {
            $cfg['existingLogAnalyticsWorkspaceResourceId'] = $script:LaId
        }
        if ($Cell.Contains('overrides') -and $Cell['overrides'] -is [System.Collections.IDictionary]) {
            foreach ($ov in $Cell['overrides'].GetEnumerator()) {
                if ($null -eq $ov.Value) {
                    [void]$cfg.Remove($ov.Key)
                }
                else {
                    $cfg[$ov.Key] = $ov.Value
                }
            }
        }
        return $cfg
    }

    function script:Assert-ParamValueAgainstTemplateSpec {
        param(
            [string]$Stage,
            [string]$ParamName,
            $Value,
            [System.Collections.IDictionary]$Spec
        )
        $expectedType = ([string]$Spec['type']).ToLowerInvariant()
        switch ($expectedType) {
            'string' {
                if ($Value -isnot [string]) {
                    throw "stage ${Stage}.${ParamName}: expected string, got $($Value.GetType().Name)"
                }
                if ($Spec.Contains('minLength') -and $Value.Length -lt [int]$Spec['minLength']) {
                    throw "stage ${Stage}.${ParamName}: length $($Value.Length) < minLength $($Spec['minLength'])"
                }
                if ($Spec.Contains('maxLength') -and $Value.Length -gt [int]$Spec['maxLength']) {
                    throw "stage ${Stage}.${ParamName}: length $($Value.Length) > maxLength $($Spec['maxLength'])"
                }
            }
            'int' {
                if ($Value -is [bool] -or $Value -is [string] -or ($Value -isnot [int] -and $Value -isnot [long])) {
                    throw "stage ${Stage}.${ParamName}: expected int"
                }
                $numVal = [long]$Value
                if ($Spec.Contains('minValue') -and $numVal -lt [long]$Spec['minValue']) {
                    throw "stage ${Stage}.${ParamName}: $numVal < minValue $($Spec['minValue'])"
                }
                if ($Spec.Contains('maxValue') -and $numVal -gt [long]$Spec['maxValue']) {
                    throw "stage ${Stage}.${ParamName}: $numVal > maxValue $($Spec['maxValue'])"
                }
            }
            'bool' {
                if ($Value -isnot [bool]) {
                    throw "stage ${Stage}.${ParamName}: expected bool"
                }
            }
            'array' {
                if ($Value -is [string] -or $Value -is [System.Collections.IDictionary] -or $Value -isnot [System.Collections.IEnumerable]) {
                    throw "stage ${Stage}.${ParamName}: expected array"
                }
            }
            'object' {
                if ($Value -isnot [System.Collections.IDictionary]) {
                    throw "stage ${Stage}.${ParamName}: expected object"
                }
            }
        }
        if ($Spec.Contains('allowedValues')) {
            $allowed = @($Spec['allowedValues'])
            if (-not ($allowed -ccontains $Value)) {
                throw "stage ${Stage}.${ParamName}: value '$Value' not in allowedValues [$($allowed -join ', ')]"
            }
        }
    }

    function script:Assert-StageBindingsAgainstSnapshot {
        param(
            [string]$Stage,
            [System.Collections.IDictionary]$ParamsDoc,
            [System.Collections.IDictionary]$MergedParamObj,
            [System.Collections.IDictionary]$SecretParams,
            [System.Collections.IDictionary]$TemplateSnap,
            [bool]$IsLab = $true
        )

        $tplParams = $TemplateSnap['parameters']
        $lowerLookup = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($tk in $tplParams.Keys) {
            $lowerLookup[$tk] = [pscustomobject]@{ CanonicalName = $tk; Spec = $tplParams[$tk] }
        }

        $fileParams = $ParamsDoc['parameters']
        $fileLower = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($pk in $fileParams.Keys) {
            [void]$fileLower.Add($pk)
            if (-not $lowerLookup.ContainsKey($pk)) {
                throw "stage ${Stage}: unexpected parameter '$pk' in .parameters.json not present in $($TemplateSnap['path'])"
            }
            $entry = $lowerLookup[$pk]
            $spec = $entry.Spec
            if ([bool]$spec['secureString'] -or ([string]$spec['type']).ToLowerInvariant() -eq 'securestring') {
                throw "stage ${Stage}: secureString parameter '$pk' leaked into .parameters.json"
            }
            Assert-ParamValueAgainstTemplateSpec -Stage $Stage -ParamName $pk -Value $fileParams[$pk]['value'] -Spec $spec
        }

        foreach ($reqName in @($TemplateSnap['requiredParams'])) {
            $reqSpec = $tplParams[$reqName]
            if ($null -ne $reqSpec -and [bool]$reqSpec['secureString']) { continue }
            if (-not $fileLower.Contains($reqName)) {
                throw "stage ${Stage}: missing required non-secureString parameter '$reqName' in .parameters.json"
            }
        }

        $tagsKey = @($fileParams.Keys | Where-Object { $_ -ieq 'tags' }) | Select-Object -First 1
        if (-not $tagsKey) {
            throw "stage ${Stage}: missing tags parameter"
        }
        $tagsVal = $fileParams[$tagsKey]['value']
        $expectedTagShape = [string]$TemplateSnap['tagParamShape']
        if ($expectedTagShape -eq 'flat') {
            if ($tagsVal.Contains('Microsoft.Resources/resourceGroups')) {
                throw "stage ${Stage}: expected flat tags, got scoped-resourceGroups"
            }
            if ($IsLab) {
                if (-not $tagsVal.Contains('avdops-lab-run')) {
                    throw "stage ${Stage}: flat tags missing avdops-lab-run"
                }
            }
            else {
                if ($tagsVal.Contains('avdops-lab-run') -or $tagsVal.Contains('teardownDeadlineUtc')) {
                    throw "stage ${Stage}: non-lab flat tags unexpectedly contained lab runtime tags"
                }
            }
        }
        elseif ($expectedTagShape -eq 'scoped-resourceGroups') {
            if (-not $tagsVal.Contains('Microsoft.Resources/resourceGroups') -or $tagsVal['Microsoft.Resources/resourceGroups'] -isnot [System.Collections.IDictionary]) {
                throw "stage ${Stage}: expected scoped-resourceGroups tags"
            }
            $rgScoped = $tagsVal['Microsoft.Resources/resourceGroups']
            if (-not $IsLab -and ($rgScoped.Contains('avdops-lab-run') -or $rgScoped.Contains('teardownDeadlineUtc'))) {
                throw "stage ${Stage}: non-lab scoped tags unexpectedly contained lab runtime tags"
            }
        }
        else {
            throw "stage ${Stage}: unknown tagParamShape '$expectedTagShape'"
        }

        # Validate inert .parameters.json + dynamic SecureString parameters + active secureString targets
        $mergedLower = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($mk in $MergedParamObj.Keys) {
            [void]$mergedLower.Add($mk)
            if (-not $lowerLookup.ContainsKey($mk)) {
                throw "stage ${Stage}: unexpected parameter '$mk' in inert .parameters.json + dynamic SecureString parameters"
            }
            $entry = $lowerLookup[$mk]
            $spec = $entry.Spec
            if ([bool]$spec['secureString'] -or ([string]$spec['type']).ToLowerInvariant() -eq 'securestring') {
                if ($MergedParamObj[$mk] -isnot [System.Security.SecureString]) {
                    throw "stage ${Stage}: secureString '$mk' in dynamic SecureString parameters is not SecureString"
                }
            }
            else {
                Assert-ParamValueAgainstTemplateSpec -Stage $Stage -ParamName $mk -Value $MergedParamObj[$mk] -Spec $spec
            }
        }
        foreach ($reqName in @($TemplateSnap['requiredParams'])) {
            if (-not $mergedLower.Contains($reqName)) {
                throw "stage ${Stage}: missing required parameter '$reqName' in inert .parameters.json + dynamic SecureString parameters"
            }
        }
        foreach ($sk in $SecretParams.Keys) {
            if (-not $lowerLookup.ContainsKey($sk)) {
                throw "stage ${Stage}: active secureString '$sk' missing from $($TemplateSnap['path'])"
            }
            $spec = $lowerLookup[$sk].Spec
            if (-not [bool]$spec['secureString'] -or ([string]$spec['type']).ToLowerInvariant() -ne 'securestring') {
                throw "stage ${Stage}: active secureString '$sk' is not type securestring in $($TemplateSnap['path'])"
            }
            [void](Assert-TemplateSecureStringParam -TemplateJson @{ parameters = $tplParams } -ParameterName $sk)
        }
    }

    function script:Invoke-CombinatorialMatrix {
        param(
            [object[]]$LegalCells,
            [object[]]$NegativeCells,
            [scriptblock]$LegalEvaluator,
            [scriptblock]$NegativeEvaluator
        )
        $failures = [System.Collections.Generic.List[string]]::new()
        foreach ($cell in @($LegalCells)) {
            try {
                & $LegalEvaluator $cell
            }
            catch {
                $failures.Add("$($cell['cellId']): $($_.Exception.Message)")
            }
        }
        foreach ($neg in @($NegativeCells)) {
            try {
                & $NegativeEvaluator $neg
            }
            catch {
                $failures.Add("$($neg['cellId']): $($_.Exception.Message)")
            }
        }
        return @($failures.ToArray())
    }
}

AfterAll {
    foreach ($cmdName in @($script:ComboAzCmds)) {
        if ($script:ComboAzFuncSnapshot.ContainsKey($cmdName)) {
            Set-Item -Path "Function:\global:$cmdName" -Value $script:ComboAzFuncSnapshot[$cmdName]
        }
        else {
            Remove-Item -Path "Function:\global:$cmdName" -ErrorAction SilentlyContinue
        }
        if ($script:ComboAzAliasSnapshot.ContainsKey($cmdName)) {
            Set-Item -Path "Alias:\$cmdName" -Value $script:ComboAzAliasSnapshot[$cmdName] -Force -ErrorAction SilentlyContinue
        }
    }
    if (Test-Path -LiteralPath $script:ComboTempRoot) {
        Remove-Item -LiteralPath $script:ComboTempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Tier 1 Combinatorial Parameter-Binding Suite' {
    BeforeAll {
        $script:Legality = Read-DeployJsonSafe -Path $script:LegalityPath -MaxBytes 1048576 -MaxDepth 16
        $script:FullSnapshot = Read-DeployJsonSafe -Path $script:FullSnapshotPath -MaxBytes 4194304 -MaxDepth 32
        $script:Bundle = Get-DeployContract -RepoRoot $script:RepoRoot
        $script:MockCtx = New-ComboAzContext

        $secPass = [System.Security.SecureString]::new()
        foreach ($ch in 'ComboTestVal!2026'.ToCharArray()) { $secPass.AppendChar($ch) }
        $secPass.MakeReadOnly()
        $script:ComboSecretValue = $secPass

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)
            [pscustomobject]@{
                VaultName  = $VaultName
                ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-kv/providers/Microsoft.KeyVault/vaults/$VaultName"
                TenantId   = $script:TenantId
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            param($VaultName, $Name, $DefaultProfile)
            [pscustomobject]@{
                Name        = $Name
                Version     = 'v1'
                SecretValue = $script:ComboSecretValue
                Attributes  = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null }
            }
        }
    }

    It 'single-loop aggregator reports all failing cell IDs deterministically' {
        $mockCells = @(
            @{ cellId = 'ok-cell' },
            @{ cellId = 'bad-cell-a' },
            @{ cellId = 'bad-cell-b' }
        )
        $failures = Invoke-CombinatorialMatrix -LegalCells $mockCells -NegativeCells @() `
            -LegalEvaluator { param($c) if ($c['cellId'] -like 'bad-*') { throw "forced $($c['cellId'])" } } `
            -NegativeEvaluator { param($n) }
        $failures.Count | Should -Be 2
        ($failures -join "`n") | Should -Match 'bad-cell-a: forced bad-cell-a'
        ($failures -join "`n") | Should -Match 'bad-cell-b: forced bad-cell-b'
    }

    It 'validates pairwise, boundary, named multi-way, and negative cells in a single loop against federalavd-template-params.snapshot.json' {
        $pinnedSha = [string]$script:Bundle.Contract['pinnedSha40']
        $allLegal = @($script:Legality['pairwiseCells']) + @($script:Legality['boundaryChecks']) + @($script:Legality['namedHighRiskCells'])
        $allNegative = @($script:Legality['negativeCells'])

        # Run full matrix on ubuntu-latest and locally (CI unset); smoke subset on Windows/macOS CI only when CI=true
        $useSmoke = ($env:CI -eq 'true' -and -not $IsLinux)
        if ($useSmoke) {
            $smokeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            foreach ($sid in @($script:Legality['smokeSubsetIds'])) { [void]$smokeSet.Add([string]$sid) }
            $allLegal = @($allLegal | Where-Object { $smokeSet.Contains([string]$_['cellId']) })
            $allNegative = @($allNegative | Where-Object { $smokeSet.Contains([string]$_['cellId']) })
        }

        $stagingDir = Join-Path $script:ComboTempRoot 'staging'
        [void](New-HardenedDirectory -Path $stagingDir)
        $chainedOutputs = @{ subnetResourceIds = @($script:SubnetId) }

        $legalEval = {
            param($cell)
            $cfg = New-ComboConfigForCell -Cell $cell -Sha40 $pinnedSha
            $schemaRes = Test-DeployJsonSchema -Data $cfg -Schema $script:Bundle.ConfigSchema
            if (-not $schemaRes.Valid) {
                throw "Config schema rejected: $($schemaRes.Errors -join '; ')"
            }

            $stages = [System.Collections.Generic.List[string]]::new()
            $pathVal = [string]$cfg['path']
            if ($pathVal -ne 'poc') {
                if ($cfg['deployNetworking'] -eq $true) { $stages.Add('networking') }
                if ($cfg['deploySharedServices'] -eq $true) { $stages.Add('sharedServices') }
            }
            $stages.Add($pathVal)

            foreach ($st in $stages) {
                $tplKey = $script:StageToTemplateKey[$st]
                $tplSnap = $script:FullSnapshot['templates'][$tplKey]
                $tplObj = @{ parameters = $tplSnap['parameters'] }

                $paramFile = New-InertParametersFile -Stage $st -Config $cfg -StagingDirectory $stagingDir -ChainedOutputs $chainedOutputs -RepoRoot $script:RepoRoot
                $paramsDoc = Read-DeployJsonSafe -Path $paramFile
                Remove-Item -LiteralPath $paramFile -Force -ErrorAction SilentlyContinue

                $secretParams = InModuleScope FederalAvdDeploy -Parameters @{
                    Stage       = $st
                    Config      = $cfg
                    TemplateObj = $tplObj
                    MockCtx     = $script:MockCtx
                } {
                    param($Stage, $Config, $TemplateObj, $MockCtx)
                    Get-SecretParametersForStage -Stage $Stage -Config $Config -TemplateJson $TemplateObj -PinnedContext $MockCtx `
                        -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended
                }
                $mergedParamObj = @{}
                foreach ($pk in $paramsDoc['parameters'].Keys) {
                    $mergedParamObj[$pk] = $paramsDoc['parameters'][$pk]['value']
                }
                foreach ($sk in $secretParams.Keys) {
                    $mergedParamObj[$sk] = $secretParams[$sk]
                }

                Assert-StageBindingsAgainstSnapshot -Stage $st -ParamsDoc $paramsDoc -MergedParamObj $mergedParamObj `
                    -SecretParams $secretParams -TemplateSnap $tplSnap -IsLab ([bool]$cfg['isLab'])

                if ($cell.Contains('expectedMappedCleanupPolicy') -and $st -eq 'automated') {
                    $actualCleanup = [string]$paramsDoc['parameters']['failedSessionHostCleanupPolicy']['value']
                    if ($actualCleanup -ne [string]$cell['expectedMappedCleanupPolicy']) {
                        throw "Expected mapped cleanup policy '$($cell['expectedMappedCleanupPolicy'])', got '$actualCleanup'"
                    }
                }
            }
        }

        $negEval = {
            param($neg)
            $baseCell = @{
                path             = 'standard'
                cloud            = 'commercial'
                identitySolution = 'EntraKerberos-CloudOnly'
                networkingMode   = 'nat'
                sharedServices   = $true
                storageBackend   = 'azureFiles'
                keyManagement    = 'PlatformManaged'
                reuseExisting    = 'all-off'
            }
            $negCfg = New-ComboConfigForCell -Cell $baseCell -Sha40 $pinnedSha
            if ($neg.Contains('overrides') -and $neg['overrides'] -is [System.Collections.IDictionary]) {
                foreach ($ov in $neg['overrides'].GetEnumerator()) {
                    if ($null -eq $ov.Value) { [void]$negCfg.Remove($ov.Key) }
                    else { $negCfg[$ov.Key] = $ov.Value }
                }
            }

            $target = [string]$neg['target']
            switch ($target) {
                'config' {
                    $res = Test-DeployJsonSchema -Data $negCfg -Schema $script:Bundle.ConfigSchema
                    if ($res.Valid) { throw "Expected schema rejection ($($neg['rule']))" }
                }
                'schema' {
                    $res = Test-DeployJsonSchema -Data $negCfg -Schema $script:Bundle.ConfigSchema
                    if ($res.Valid) { throw "Expected schema rejection ($($neg['rule']))" }
                }
                'params' {
                    $threw = $false
                    try {
                        [void](New-InertParametersFile -Stage ([string]$neg['stage']) -Config $negCfg -StagingDirectory $stagingDir -RepoRoot $script:RepoRoot)
                    }
                    catch {
                        if ([string]::IsNullOrWhiteSpace($_.Exception.Message)) { throw 'Empty error message' }
                        $threw = $true
                    }
                    if (-not $threw) { throw "Expected New-InertParametersFile rejection ($($neg['rule']))" }
                }
                'config-and-params' {
                    $res = Test-DeployJsonSchema -Data $negCfg -Schema $script:Bundle.ConfigSchema
                    if ($res.Valid) { throw "Expected schema rejection ($($neg['rule']))" }
                    $negChained = if ($negCfg['deployNetworking'] -eq $false) { @{} } else { $chainedOutputs }
                    $threw = $false
                    try {
                        [void](New-InertParametersFile -Stage ([string]$neg['stage']) -Config $negCfg -StagingDirectory $stagingDir -ChainedOutputs $negChained -RepoRoot $script:RepoRoot)
                    }
                    catch {
                        if ([string]::IsNullOrWhiteSpace($_.Exception.Message)) { throw 'Empty error message' }
                        $threw = $true
                    }
                    if (-not $threw) { throw "Expected New-InertParametersFile rejection ($($neg['rule']))" }
                }
                'params-doc' {
                    $st = [string]$neg['stage']
                    $paramFile = New-InertParametersFile -Stage $st -Config $negCfg -StagingDirectory $stagingDir -ChainedOutputs $chainedOutputs -RepoRoot $script:RepoRoot
                    $doc = Read-DeployJsonSafe -Path $paramFile
                    Remove-Item -LiteralPath $paramFile -Force -ErrorAction SilentlyContinue
                    $secKey = [string]$neg['injectedSecretParam']
                    if ($doc['parameters'].Contains($secKey)) {
                        throw "New-InertParametersFile emitted secureString '$secKey' into .parameters.json"
                    }
                    $badTpl = @{ parameters = @{ $secKey = @{ type = 'string' } } }
                    $threw = $false
                    try {
                        [void](Assert-TemplateSecureStringParam -TemplateJson $badTpl -ParameterName $secKey)
                    }
                    catch {
                        $threw = $true
                    }
                    if (-not $threw) { throw "Expected Assert-TemplateSecureStringParam rejection for non-secureString '$secKey'" }
                }
                default {
                    throw "Unknown negative target '$target'"
                }
            }
        }

        $failures = Invoke-CombinatorialMatrix -LegalCells $allLegal -NegativeCells $allNegative -LegalEvaluator $legalEval -NegativeEvaluator $negEval
        $failures.Count | Should -Be 0 -Because ("Combinatorial failures:`n" + ($failures -join "`n"))
    }

    It 'reconciles automated helperVm meters, dailyQuotaGb >= 0.5, CustomerManaged $0 HSM overrun, and sessionHostVmApplications binding' {
        $pinnedSha = [string]$script:Bundle.Contract['pinnedSha40']
        $autoCfg = New-ComboConfigForCell -Cell @{
            path             = 'automated'
            cloud            = 'commercial'
            identitySolution = 'EntraKerberos-CloudOnly'
            networkingMode   = 'nat'
            sharedServices   = $true
            storageBackend   = 'azureFiles'
            keyManagement    = 'CustomerManaged'
            reuseExisting    = 'all-off'
        } -Sha40 $pinnedSha
        $autoCfg['schema'] = 'deploy-config/v2'
        $autoCfg['sessionHostVmApplications'] = @(
            [ordered]@{
                packageReferenceId             = "/subscriptions/$($script:SubId)/resourceGroups/rg-gal/providers/Microsoft.Compute/galleries/gal1/applications/app1/versions/1.0.0"
                order                          = 1
                treatFailureAsDeploymentFailure = $true
            }
        )
        (Test-DeployJsonSchema -Data $autoCfg -Schema $script:Bundle.ConfigSchema).Valid | Should -BeTrue

        $prices = Get-DeployPrices -Config $autoCfg -NowUtc ([DateTimeOffset]::Parse('2026-12-24T05:00:00Z')) -RepoRoot $script:RepoRoot
        $est = Get-DeployCostEstimate -Config $autoCfg -PriceData $prices -RepoRoot $script:RepoRoot
        ($est.Lines | Where-Object { $_['meterKey'] -eq 'helperVm:Standard_D2ads_v5' })['qty'] | Should -Be 1
        ($est.Lines | Where-Object { $_['meterKey'] -eq 'disk:P10_LRS' })['qty'] | Should -Be 2
        ($est.Lines | Where-Object { $_['meterKey'] -eq 'logAnalytics:PerGB2018' })['qty'] | Should -Be 15.5D
        $est.WrittenCostEstimate['hsmOverrunUsd'] | Should -Be 0.0D

        # Brownfield subnet capacity on automated includes +1 helper IP alongside session hosts (($hosts * 3) + $helpers + 1 = 5)
        $capNoHelper = Test-BrownfieldSubnetCapacity -SubnetPrefix '10.10.0.0/29' -SessionHostCount 1 -HelperCount 0 -UsedIps 0
        $cap = Test-BrownfieldSubnetCapacity -SubnetPrefix '10.10.0.0/29' -SessionHostCount 1 -HelperCount 1 -UsedIps 0
        $cap.requiredIps | Should -Be ($capNoHelper.requiredIps + 1)
        $cap.requiredIps | Should -Be 5

        $stagingDir = Join-Path $script:ComboTempRoot 'auto-vmapp-stage'
        [void](New-HardenedDirectory -Path $stagingDir)
        $tplSnap = $script:FullSnapshot['templates']['automatedHostPool']
        $tplObj = @{ parameters = $tplSnap['parameters'] }
        $paramFile = New-InertParametersFile -Stage 'automated' -Config $autoCfg -StagingDirectory $stagingDir -TemplateJson $tplObj -ChainedOutputs @{ subnetResourceIds = @($script:SubnetId) } -RepoRoot $script:RepoRoot
        $paramsDoc = Read-DeployJsonSafe -Path $paramFile
        Remove-Item -LiteralPath $paramFile -Force -ErrorAction SilentlyContinue
        $paramsDoc['parameters']['keyManagementDisks']['value'] | Should -Be 'CustomerManaged'
        $paramsDoc['parameters']['enableMonitoring']['value'] | Should -BeTrue
        $paramsDoc['parameters']['deployFSLogixStorage']['value'] | Should -BeTrue
        $paramsDoc['parameters']['sessionHostVmApplications']['value'].Count | Should -Be 1
        Assert-ParamValueAgainstTemplateSpec -Stage 'automated' -ParamName 'sessionHostVmApplications' -Value $paramsDoc['parameters']['sessionHostVmApplications']['value'] -Spec $tplSnap['parameters']['sessionHostVmApplications']
    }

    It 'maps deploymentVirtualMachineSize and virtualMachineSize cleanly on automated and standard, prices helperVm:Standard_D2ds_v5, and rejects poc/invalid SKUs' {
        $pinnedSha = [string]$script:Bundle.Contract['pinnedSha40']
        $autoCfg = New-ComboConfigForCell -Cell @{
            path             = 'automated'
            cloud            = 'commercial'
            identitySolution = 'EntraKerberos-CloudOnly'
            networkingMode   = 'nat'
            sharedServices   = $true
            storageBackend   = 'azureFiles'
            keyManagement    = 'CustomerManaged'
            reuseExisting    = 'all-off'
        } -Sha40 $pinnedSha
        $autoCfg['schema'] = 'deploy-config/v2'
        $autoCfg['location'] = 'centralus'
        $autoCfg['virtualMachineSize'] = 'Standard_D2as_v6'
        $autoCfg['deploymentVirtualMachineSize'] = 'Standard_D2ds_v5'
        (Test-DeployJsonSchema -Data $autoCfg -Schema $script:Bundle.ConfigSchema).Valid | Should -BeTrue

        $prices = Get-DeployPrices -Config $autoCfg -NowUtc ([DateTimeOffset]::Parse('2026-12-28T17:00:00Z')) -RepoRoot $script:RepoRoot
        $est = Get-DeployCostEstimate -Config $autoCfg -PriceData $prices -RepoRoot $script:RepoRoot
        $d2dsLine = $est.Lines | Where-Object { $_['meterKey'] -eq 'helperVm:Standard_D2ds_v5' }
        $d2dsLine['qty'] | Should -Be 1
        $d2dsLine['unitPrice'] | Should -Be 0.22D

        $stagingDir = Join-Path $script:ComboTempRoot 'dep-vm-size-stage'
        [void](New-HardenedDirectory -Path $stagingDir)
        $autoTpl = @{ parameters = $script:FullSnapshot['templates']['automatedHostPool']['parameters'] }
        $autoParamFile = New-InertParametersFile -Stage 'automated' -Config $autoCfg -StagingDirectory $stagingDir -TemplateJson $autoTpl -ChainedOutputs @{ subnetResourceIds = @($script:SubnetId) } -RepoRoot $script:RepoRoot
        $autoParams = Read-DeployJsonSafe -Path $autoParamFile
        Remove-Item -LiteralPath $autoParamFile -Force -ErrorAction SilentlyContinue
        $autoParams['parameters']['deploymentVirtualMachineSize']['value'] | Should -Be 'Standard_D2ds_v5'
        $autoParams['parameters']['virtualMachineSize']['value'] | Should -Be 'Standard_D2as_v6'

        $stdCfg = New-ComboConfigForCell -Cell @{
            path             = 'standard'
            cloud            = 'commercial'
            identitySolution = 'EntraKerberos-CloudOnly'
            networkingMode   = 'nat'
            sharedServices   = $true
            storageBackend   = 'azureFiles'
            keyManagement    = 'PlatformManaged'
            reuseExisting    = 'all-off'
        } -Sha40 $pinnedSha
        $stdCfg['schema'] = 'deploy-config/v2'
        $stdCfg['enableHelperVm'] = $true
        $stdCfg['virtualMachineSize'] = 'Standard_D2as_v6'
        $stdCfg['deploymentVirtualMachineSize'] = 'Standard_B2s'
        $stdTpl = @{ parameters = $script:FullSnapshot['templates']['hostpool']['parameters'] }
        $stdParamFile = New-InertParametersFile -Stage 'standard' -Config $stdCfg -StagingDirectory $stagingDir -TemplateJson $stdTpl -ChainedOutputs @{ subnetResourceIds = @($script:SubnetId) } -RepoRoot $script:RepoRoot
        $stdParams = Read-DeployJsonSafe -Path $stdParamFile
        Remove-Item -LiteralPath $stdParamFile -Force -ErrorAction SilentlyContinue
        $stdParams['parameters']['deploymentVmSize']['value'] | Should -Be 'Standard_B2s'
        $stdParams['parameters']['virtualMachineSize']['value'] | Should -Be 'Standard_D2as_v6'
        $stdParams['parameters'].Contains('deploymentVirtualMachineSize') | Should -BeFalse

        $pocCfg = New-ComboConfigForCell -Cell @{
            path             = 'poc'
            cloud            = 'commercial'
            identitySolution = 'EntraKerberos-CloudOnly'
            networkingMode   = 'none'
            sharedServices   = $false
            storageBackend   = 'azureFiles'
            keyManagement    = 'PlatformManaged'
            reuseExisting    = 'all-off'
        } -Sha40 $pinnedSha
        $pocCfg['schema'] = 'deploy-config/v2'
        $pocCfg['deploymentVirtualMachineSize'] = 'Standard_D2ds_v5'
        (Test-DeployJsonSchema -Data $pocCfg -Schema $script:Bundle.ConfigSchema).Valid | Should -BeFalse
        { New-InertParametersFile -Stage 'poc' -Config $pocCfg -StagingDirectory $stagingDir -RepoRoot $script:RepoRoot } | Should -Throw '*not supported for path ''poc''*'

        $badSkuCfg = [ordered]@{}
        foreach ($k in $autoCfg.Keys) { $badSkuCfg[$k] = $autoCfg[$k] }
        $badSkuCfg['deploymentVirtualMachineSize'] = 'bad sku!'
        { New-InertParametersFile -Stage 'automated' -Config $badSkuCfg -StagingDirectory $stagingDir -TemplateJson $autoTpl -ChainedOutputs @{ subnetResourceIds = @($script:SubnetId) } -RepoRoot $script:RepoRoot } | Should -Throw '*Invalid deploymentVirtualMachineSize*'
    }
}
