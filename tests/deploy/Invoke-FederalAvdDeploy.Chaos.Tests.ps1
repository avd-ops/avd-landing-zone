# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/deploy/FederalAvdDeploy.psm1'
    $script:ValidConfigFixture = Join-Path $PSScriptRoot 'fixtures/deploy-config.valid.json'
    $script:ValidCheckpointFixture = Join-Path $PSScriptRoot 'fixtures/deploy-checkpoint.valid.json'

    $script:SubId = '11111111-1111-1111-1111-111111111111'
    $script:ForeignSubId = '99999999-9999-9999-9999-999999999999'
    $script:TenantId = '22222222-2222-2222-2222-222222222222'
    $script:ForeignTenantId = '88888888-8888-8888-8888-888888888888'

    $script:ChaosRootTemp = Join-Path ([System.IO.Path]::GetTempPath()) ('avdops-chaos-' + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant())
    [void][System.IO.Directory]::CreateDirectory($script:ChaosRootTemp)

    function script:New-ChaosTempDir {
        param([string]$Prefix = 'case-')
        $dir = Join-Path $script:ChaosRootTemp ($Prefix + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant())
        [void][System.IO.Directory]::CreateDirectory($dir)
        return [System.IO.Path]::GetFullPath($dir)
    }

    # Snapshot and replace global Az.* functions/aliases so unmocked calls fail closed
    # and zero stub leakage occurs into sibling test files in the same Pester process.
    $azStubDefs = [ordered]@{
        'Disable-AzContextAutosave'                  = 'param($Scope, $DefaultProfile)'
        'Connect-AzAccount'                          = 'param($Environment, $Tenant, [switch]$UseDeviceAuthentication, $DefaultProfile)'
        'Set-AzContext'                              = 'param($Name, $Scope, $SubscriptionId, $TenantId, $DefaultProfile)'
        'Get-AzContext'                              = 'param($Name, $DefaultProfile)'
        'Get-AzTenant'                               = 'param($TenantId, $DefaultProfile)'
        'Get-AzSubscription'                         = 'param($SubscriptionId, $DefaultProfile)'
        'Invoke-AzRestMethod'                        = 'param($Method, $Path, $Payload, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentWhatIfResult'   = 'param($Name, $Location, $TemplateFile, $TemplateParameterObject, $TemplateParameterFile, [switch]$SkipTemplateParameterPrompt, $DefaultProfile, $virtualMachineAdminUserName, $virtualMachineAdminPassword, $domainJoinUserPrincipalName, $domainJoinUserPassword)'
        'Get-AzSubscriptionDeployment'               = 'param($Name, $DefaultProfile)'
        'Get-AzSubscriptionDeploymentOperation'      = 'param($DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroupDeploymentOperation'     = 'param($ResourceGroupName, $DeploymentName, $DefaultProfile)'
        'Get-AzResourceGroup'                        = 'param($Name, $Tag, $DefaultProfile)'
        'Remove-AzResourceGroup'                     = 'param($Name, [switch]$Force, $DefaultProfile)'
        'Get-AzResource'                             = 'param($ResourceId, $ResourceGroupName, $ResourceType, $Tag, $DefaultProfile)'
        'Get-AzResourceProvider'                     = 'param($ProviderNamespace, $DefaultProfile)'
        'Update-AzTag'                               = 'param($ResourceId, $Tag, $Operation, $DefaultProfile)'
        'Get-AzResourceLock'                         = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzResourceLock'                      = 'param($LockId, [switch]$Force, $DefaultProfile)'
        'Remove-AzPolicyAssignment'                  = 'param($Id, $DefaultProfile)'
        'Remove-AzPolicyDefinition'                  = 'param($Id, [switch]$Force, $DefaultProfile)'
        'Remove-AzRoleAssignment'                    = 'param($Id, $DefaultProfile)'
        'Get-AzRoleAssignment'                       = 'param($Scope, $DefaultProfile)'
        'Remove-AzRoleDefinition'                    = 'param($Id, [switch]$Force, $DefaultProfile)'
        'Get-AzVMUsage'                              = 'param($Location, $DefaultProfile)'
        'Get-AzComputeResourceSku'                   = 'param($Location, $DefaultProfile)'
        'Get-AzVM'                                   = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzDisk'                                 = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzVM'                                = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzDisk'                              = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Get-AzMarketplaceTerms'                     = 'param($Publisher, $Product, $Name, $DefaultProfile)'
        'Get-AzVirtualNetwork'                       = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzNetworkUsage'                         = 'param($Location, $DefaultProfile)'
        'Get-AzStorageUsage'                         = 'param($Location, $DefaultProfile)'
        'Get-AzNetworkInterface'                     = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzPublicIpAddress'                      = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzNatGateway'                           = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzNetworkInterface'                  = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPublicIpAddress'                   = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzNatGateway'                        = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPrivateEndpoint'                   = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzPrivateDnsVirtualNetworkLink'      = 'param($ResourceGroupName, $ZoneName, $Name, $DefaultProfile)'
        'Get-AzKeyVault'                             = 'param($VaultName, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Get-AzKeyVaultSecret'                       = 'param($VaultName, $Name, $DefaultProfile)'
        'Remove-AzKeyVault'                          = 'param($VaultName, $ResourceGroupName, $Location, [switch]$InRemovedState, [switch]$Force, $DefaultProfile)'
        'Get-AzKeyVaultManagedHsm'                   = 'param($Name, $Location, [switch]$InRemovedState, $DefaultProfile)'
        'Remove-AzKeyVaultManagedHsm'                = 'param($Name, $ResourceGroupName, $Location, [switch]$InRemovedState, [switch]$Force, $DefaultProfile)'
        'Remove-AzWvdHostPool'                       = 'param($ResourceGroupName, $Name, [switch]$Force, $DefaultProfile)'
        'Remove-AzWvdApplicationGroup'               = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzWvdScalingPlan'                    = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Get-AzOperationalInsightsWorkspace'         = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'Remove-AzOperationalInsightsWorkspace'      = 'param($ResourceGroupName, $Name, [switch]$ForceDelete, [switch]$Force, $DefaultProfile)'
        'Get-AzRecoveryServicesVault'                = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzRecoveryServicesBackupContainer'      = 'param($ContainerType, $Status, $VaultId, $DefaultProfile)'
        'Get-AzRecoveryServicesBackupItem'           = 'param($WorkloadType, $Container, $VaultId, $DefaultProfile)'
        'Disable-AzRecoveryServicesBackupProtection' = 'param($Item, $VaultId, [switch]$RemoveRecoveryPoints, [switch]$Force, $DefaultProfile)'
        'Remove-AzRecoveryServicesVault'             = 'param($Vault, $DefaultProfile)'
        'Get-AzDataProtectionBackupVault'            = 'param($ResourceGroupName, $DefaultProfile)'
        'Remove-AzDataProtectionBackupInstance'      = 'param($ResourceGroupName, $VaultName, $Name, $DefaultProfile)'
        'Remove-AzDataProtectionBackupVault'         = 'param($ResourceGroupName, $VaultName, $DefaultProfile)'
        'Get-AzNetAppFilesAccount'                   = 'param($ResourceGroupName, $DefaultProfile)'
        'Get-AzNetAppFilesPool'                      = 'param($ResourceGroupName, $AccountName, $DefaultProfile)'
        'Get-AzNetAppFilesVolume'                    = 'param($ResourceGroupName, $AccountName, $PoolName, $DefaultProfile)'
        'Remove-AzNetAppFilesVolume'                 = 'param($ResourceGroupName, $AccountName, $PoolName, $Name, $DefaultProfile)'
        'Remove-AzNetAppFilesPool'                   = 'param($ResourceGroupName, $AccountName, $Name, $DefaultProfile)'
        'Remove-AzNetAppFilesAccount'                = 'param($ResourceGroupName, $Name, $DefaultProfile)'
        'New-AzSubscriptionDeployment'               = @'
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
'@
    }

    $script:AzCmdNames = @($azStubDefs.Keys)
    $script:AzStubSnapshot = @{}
    $script:AzAliasSnapshot = @{}

    Remove-Item Alias:\Get-AzSubscriptionDeploymentWhatIfResult -Force -ErrorAction SilentlyContinue
    foreach ($cmdName in $script:AzCmdNames) {
        if (Test-Path -Path "Function:\global:$cmdName") {
            $script:AzStubSnapshot[$cmdName] = (Get-Item -Path "Function:\global:$cmdName").ScriptBlock
        }
        if (Test-Path -Path "Alias:\$cmdName") {
            $script:AzAliasSnapshot[$cmdName] = (Get-Item -Path "Alias:\$cmdName").Definition
            Remove-Item -Path "Alias:\$cmdName" -Force -ErrorAction SilentlyContinue
        }
        $stubBody = "[CmdletBinding()]`n$($azStubDefs[$cmdName])`nthrow 'Unmocked Az call forbidden in offline chaos suite: $cmdName'"
        Set-Item -Path "Function:\global:$cmdName" -Value ([scriptblock]::Create($stubBody))
    }

    Import-Module -Name $script:ModulePath -Force

    if (-not ('AvdOps.ChaosMockHttpHandler' -as [type])) {
        Add-Type -ReferencedAssemblies @('System.Net.Http', 'System.Net.Primitives', 'System.Collections', 'System.Runtime') -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

namespace AvdOps {
    public sealed class ChaosMockHttpHandler : HttpMessageHandler {
        public List<Uri> RequestedUris { get; } = new List<Uri>();
        public Queue<HttpResponseMessage> Responses { get; } = new Queue<HttpResponseMessage>();

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) {
            RequestedUris.Add(request.RequestUri);
            if (Responses.Count == 0) {
                throw new InvalidOperationException("ChaosMockHttpHandler response queue exhausted for " + request.RequestUri);
            }
            var resp = Responses.Dequeue();
            resp.RequestMessage = request;
            return Task.FromResult(resp);
        }
    }

    public sealed class ChaosChunkedStream : Stream {
        private readonly long _totalBytes;
        private readonly int _chunkSize;
        private long _position;

        public ChaosChunkedStream(long totalBytes, int chunkSize = 16384) {
            _totalBytes = totalBytes;
            _chunkSize = chunkSize;
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => _totalBytes;
        public override long Position {
            get => _position;
            set => throw new NotSupportedException();
        }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) {
            if (_position >= _totalBytes) return 0;
            int toCopy = (int)Math.Min(Math.Min(count, _chunkSize), _totalBytes - _position);
            for (int i = 0; i < toCopy; i++) {
                buffer[offset + i] = (byte)'x';
            }
            _position += toCopy;
            return toCopy;
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
'@
    }

    function script:New-ChaosAzContext {
        param(
            [string]$SubId = $script:SubId,
            [string]$TenantId = $script:TenantId,
            [string]$EnvName = 'AzureCloud'
        )
        return [pscustomobject]@{
            Name         = 'avdops-chaos-mock'
            Subscription = [pscustomobject]@{ Id = $SubId; Name = 'chaos-lab-sub' }
            Tenant       = [pscustomobject]@{ Id = $TenantId }
            Environment  = [pscustomobject]@{ Name = $EnvName }
        }
    }

    function script:New-ChaosFederalAvdRepo {
        param(
            [string]$BaseDir,
            [hashtable]$TemplateOverrides = @{}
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
            if ($TemplateOverrides.ContainsKey($rel)) {
                [System.IO.File]::WriteAllText($dst, [string]$TemplateOverrides[$rel], [System.Text.UTF8Encoding]::new($false))
            }
            else {
                $src = Join-Path $script:RepoRoot (Join-Path 'tests/fixtures/federalavd-snapshot' $rel)
                Copy-Item -LiteralPath $src -Destination $dst -Force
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
            & git -C $repoDir remote add origin 'https://github.com/Azure/FederalAVD'
            & git -C $repoDir add -A
            & git -C $repoDir commit -q -m 'init chaos snapshot'
            $sha = ([string](& git -C $repoDir rev-parse HEAD)).Trim().ToLowerInvariant()
        }
        finally {
            $env:GIT_CONFIG_NOSYSTEM = $prevNoSys
            $env:GIT_CONFIG_GLOBAL = $prevGlobal
            $env:GIT_TERMINAL_PROMPT = $prevPrompt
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

    function script:New-ChaosSignedCheckpoint {
        param(
            [string]$CheckpointPath,
            [string]$HmacDir,
            [System.Collections.IDictionary]$Config,
            [string]$RepoRoot,
            [object[]]$Stages = @(),
            [string[]]$CreatedRgs = @(),
            [string[]]$TaggedOwned = @(),
            [object[]]$KeyVaults = @(),
            [object[]]$ManagedHsms = @(),
            [System.Collections.IDictionary]$Outputs = @{}
        )
        $prices = Get-DeployPrices -Config $Config -RepoRoot $RepoRoot
        $est = Get-DeployCostEstimate -Config $Config -PriceData $prices -GoBatchRef 'go batch chaos-01 $5000.00' -RepoRoot $RepoRoot
        $cp = [ordered]@{
            schema                 = 'deploy-checkpoint/v1'
            labRunId               = [string]$Config['labRunId']
            federalAvdRef          = [string]$Config['federalAvdRef']
            path                   = [string]$Config['path']
            cloud                  = [string]$Config['cloud']
            tenantId               = [string]$Config['tenantId']
            approvedSubscriptions  = @($Config['approvedSubscriptions'])
            isLab                  = [bool]$Config['isLab']
            teardownDeadlineUtc    = [string]$Config['teardownDeadlineUtc']
            resolvedConfig         = $Config
            resolvedConfigDigest   = (Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $Config))
            estimateDigest         = $est.EstimateDigest
            startedAtUtc           = '2026-12-24T04:00:00Z'
            stages                 = $Stages
            createdResourceGroups  = $CreatedRgs
            taggedOwnedResources   = $TaggedOwned
            roleAssignmentIds      = @()
            roleDefinitionIds      = @()
            policyAssignmentIds    = @()
            policyDefinitionIds    = @()
            locksCreated           = @()
            keyVaults              = $KeyVaults
            managedHsms            = $ManagedHsms
            blockedResources       = @()
            blockedResourceGroups  = @()
            completedTeardownSteps = @()
            outputs                = $Outputs
            writtenCostEstimate    = $est.WrittenCostEstimate
        }
        $cp['checkpointHmac'] = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $cp) -KeyDirectory $HmacDir -CreateKeyIfMissing
        $dir = Split-Path -Parent $CheckpointPath
        [void](New-HardenedDirectory -Path $dir)
        $json = [System.Text.Json.JsonSerializer]::Serialize($cp, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
        [void](Write-AtomicHardenedFile -Path $CheckpointPath -Content $json -BaseDirectory $dir)
        return [pscustomobject]@{
            Checkpoint = $cp
            Estimate   = $est
        }
    }

    function script:Assert-NoCanaryLeak {
        param(
            [Parameter(Mandatory)][string[]]$Canaries,
            [string]$OutputDirectory,
            [string[]]$StreamTexts = @()
        )
        $variants = [System.Collections.Generic.List[object]]::new()
        foreach ($c in $Canaries) {
            $b64Utf8 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($c))
            $b64Utf16 = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($c))
            $urlEnc = [Uri]::EscapeDataString($c)
            $jsonEsc = $c.Replace('_', '\u005f')
            $variants.Add(@{ Name = 'raw'; Value = $c })
            $variants.Add(@{ Name = 'base64-utf8'; Value = $b64Utf8 })
            $variants.Add(@{ Name = 'base64-utf16le'; Value = $b64Utf16 })
            if ($urlEnc -ne $c) { $variants.Add(@{ Name = 'url-encoded'; Value = $urlEnc }) }
            if ($jsonEsc -ne $c) { $variants.Add(@{ Name = 'json-escaped'; Value = $jsonEsc }) }
        }

        $findings = [System.Collections.Generic.List[string]]::new()
        if (-not [string]::IsNullOrWhiteSpace($OutputDirectory) -and (Test-Path -LiteralPath $OutputDirectory)) {
            $files = @(Get-ChildItem -LiteralPath $OutputDirectory -Recurse -File -Force)
            foreach ($f in $files) {
                $content = [System.IO.File]::ReadAllText($f.FullName)
                foreach ($v in $variants) {
                    if ($content.IndexOf([string]$v.Value, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                        $findings.Add("Canary leak ($($v.Name)) in file '$($f.Name)'")
                    }
                }
            }
        }
        $idx = 0
        foreach ($st in $StreamTexts) {
            $idx++
            if ([string]::IsNullOrEmpty($st)) { continue }
            foreach ($v in $variants) {
                if ($st.IndexOf([string]$v.Value, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $findings.Add("Canary leak ($($v.Name)) in stream #$idx")
                }
            }
        }
        if ($findings.Count -gt 0) {
            throw ($findings -join '; ')
        }
    }
}

AfterAll {
    foreach ($cmdName in @($script:AzCmdNames)) {
        if ($script:AzStubSnapshot.ContainsKey($cmdName)) {
            Set-Item -Path "Function:\global:$cmdName" -Value $script:AzStubSnapshot[$cmdName]
        }
        else {
            Remove-Item -Path "Function:\global:$cmdName" -ErrorAction SilentlyContinue
        }
        if ($script:AzAliasSnapshot.ContainsKey($cmdName)) {
            Set-Item -Path "Alias:\$cmdName" -Value $script:AzAliasSnapshot[$cmdName] -Force -ErrorAction SilentlyContinue
        }
    }

    if (Test-Path -LiteralPath $script:ChaosRootTemp) {
        Remove-Item -LiteralPath $script:ChaosRootTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Chaos 1: Mid-Flight Crash & Resume at Every Stage Boundary' {
    BeforeAll {
        $script:C1Temp = New-ChaosTempDir -Prefix 'c1-'
        $script:C1Repo = New-ChaosFederalAvdRepo -BaseDir (Join-Path $script:C1Temp 'repo')
    }

    It 'recovers from crash after Step 2 (empty stages[]) and completes networking -> sharedServices -> standard' {
        $dir = Join-Path $script:C1Temp 'after-step2'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C1Temp 'hmac-step2'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C1Repo.CommitSha
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cfg.Remove('existingSubnetResourceId') | Out-Null

        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C1Repo.RepoRoot -Stages @()
        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }
        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        $deployedStages = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            $deployedStages.Add($Name)
            if ($Name -match '-networking-') {
                return [pscustomobject]@{
                    Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                    Outputs = @{
                        vnetResourceId    = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1" }
                        subnetResourceIds = @{ Value = @("/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp") }
                    }
                }
            }
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp" }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp" }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        $res = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -UseKeyVaultLookup -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot

        $res.ExitCode | Should -Be 0
        $deployedStages.Count | Should -Be 3
        @($res.CheckpointData['stages'] | ForEach-Object { $_['stage'] }) | Should -Be @('networking', 'sharedServices', 'standard')
        @($res.CheckpointData['stages'] | ForEach-Object { $_['status'] }) | Should -Be @('succeeded', 'succeeded', 'succeeded')
    }

    It 'reconciles mid-Step 3 Running (ExitCode 4) with fake SleepFn and resumes idempotently once Succeeded' {
        $dir = Join-Path $script:C1Temp 'mid-step3-run'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C1Temp 'hmac-step3-run'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C1Repo.CommitSha
        $cfg['deploySharedServices'] = $false
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"

        $netStage = [ordered]@{
            stage          = 'networking'
            deploymentName = 'avdlab-networking-lab-20261224-01'
            subscriptionId = $script:SubId
            location       = 'eastus2'
            status         = 'started'
            startedAtUtc   = '2026-12-24T04:01:00Z'
        }
        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C1Repo.RepoRoot -Stages @($netStage)
        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        $script:Sleeps = [System.Collections.Generic.List[int]]::new()
        $fakeSleep = { param($s) $script:Sleeps.Add([int]$s) }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Running' } }
        $r4 = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -UseKeyVaultLookup -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -PollMaxAttempts 3 -PollIntervalSeconds 2 `
            -SleepFn $fakeSleep -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $r4.ExitCode | Should -Be 4
        $script:Sleeps.Count | Should -Be 2

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment {
            [pscustomobject]@{
                ProvisioningState = 'Succeeded'
                Outputs           = @{ subnetResourceIds = @{ Value = @("/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp") } }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-net" }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp" }
                }
            }
        }

        $r0 = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -UseKeyVaultLookup -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -SleepFn $fakeSleep -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $r0.ExitCode | Should -Be 0

        # Idempotent second -Resume performs zero duplicate deployments
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment { throw 'Should not redeploy succeeded stages' }
        $rIdem = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -UseKeyVaultLookup -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -SleepFn $fakeSleep -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $rIdem.ExitCode | Should -Be 0
        @($rIdem.CheckpointData['stages']).Count | Should -Be 2
    }

    It 'reconciles partial createdResourceGroups, keyVaults, and managedHsms on mid-Step 3 Failed (ExitCode 1)' {
        $dir = Join-Path $script:C1Temp 'mid-step3-fail'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C1Temp 'hmac-step3-fail'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C1Repo.CommitSha
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $netStage = [ordered]@{
            stage          = 'networking'
            deploymentName = 'avdlab-networking-lab-20261224-01'
            subscriptionId = $script:SubId
            location       = 'eastus2'
            status         = 'started'
            startedAtUtc   = '2026-12-24T04:01:00Z'
        }
        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C1Repo.RepoRoot -Stages @($netStage)
        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        $kvId = "/subscriptions/$($script:SubId)/resourceGroups/rg-partial/providers/Microsoft.KeyVault/vaults/kv-partial-01"
        $hsmId = "/subscriptions/$($script:SubId)/resourceGroups/rg-partial/providers/Microsoft.KeyVault/managedHSMs/mhsm-partial-01"
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Failed' } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @(
                [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-partial"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:02:00Z') },
                [pscustomobject]@{ TargetResource = $kvId },
                [pscustomobject]@{ TargetResource = $kvId },
                [pscustomobject]@{ TargetResource = $hsmId }
            )
        }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        $rFail = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $rFail.ExitCode | Should -Be 1

        $persisted = Read-DeployJsonSafe -Path $cpPath
        $persisted['stages'][0]['status'] | Should -Be 'failed'
        $persisted['createdResourceGroups'] | Should -Contain "/subscriptions/$($script:SubId)/resourceGroups/rg-partial"
        @($persisted['keyVaults']).Count | Should -Be 1
        @($persisted['managedHsms']).Count | Should -Be 1
    }

    It 'blocks Step 5 and keeps status=failed when Step 4 ARM succeeds but Log Analytics 0.05/30 cap fails (using taggedOwnedResources fallback), then succeeds once capped' {
        $dir = Join-Path $script:C1Temp 'step4-la-fail'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C1Temp 'hmac-la-fail'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C1Repo.CommitSha
        $cfg['deployNetworking'] = $false
        $cfg['enableMonitoring'] = $true
        $cfg['reuseExistingLogAnalyticsWorkspace'] = $false
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $cfg['unknownCeilings']['logAnalytics:PerGB2018'] = 15.0
        $cfg['unknownCeilings']['dcr:DropProcessing'] = 1.0
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $laId = "/subscriptions/$($script:SubId)/resourceGroups/rg-ss/providers/Microsoft.OperationalInsights/workspaces/law-lab-01"
        $ssStage = [ordered]@{
            stage          = 'sharedServices'
            deploymentName = 'avdlab-sharedServices-lab-20261224-01'
            subscriptionId = $script:SubId
            location       = 'eastus2'
            status         = 'started'
            startedAtUtc   = '2026-12-24T04:01:00Z'
        }
        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C1Repo.RepoRoot -Stages @($ssStage) -TaggedOwned @($laId)
        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        # ARM succeeded, Outputs omit logAnalyticsWorkspaceResourceId (forces taggedOwnedResources fallback!)
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded'; Outputs = @{} } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-ss" }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }
        $script:ChaosLaPatch = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'PATCH' -and $Path -match '/providers/Microsoft\.OperationalInsights/workspaces/') {
                $script:ChaosLaPatch.Add("$Path|$Payload")
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '{}' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 2.5 }; RetentionInDays = 30 }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment { throw 'Step 5 MUST NOT execute when LA cap fails!' }

        {
            Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
                -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
                -Unattended -UseKeyVaultLookup -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
                -GoBatchRef 'go batch chaos-01 $5000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        } | Should -Throw '*dailyQuotaGb=0.05*'
        $script:ChaosLaPatch.Count | Should -BeGreaterOrEqual 1
        $script:ChaosLaPatch[0] | Should -Match '"dailyQuotaGb":0\.05'

        $persistedFail = Read-DeployJsonSafe -Path $cpPath
        $persistedFail['stages'][0]['status'] | Should -Be 'failed'
        $persistedFail['stages'][0]['errorCodes'][0]['code'] | Should -Be 'la-cap-failed'

        # Once LA workspace passes 0.05/30 read-back, -Resume promotes sharedServices -> succeeded and runs Step 5
        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace {
            [pscustomobject]@{ WorkspaceCapping = [pscustomobject]@{ DailyQuotaGb = 0.05 }; RetentionInDays = 30 }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp" }
                }
            }
        }

        $rOk = Resume-FederalAvdDeploy -CheckpointPath $cpPath -FederalAvdPath $script:C1Repo.RepoDir `
            -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) -ApprovedKeyVaults @('kv-lab-01') `
            -Unattended -UseKeyVaultLookup -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $rOk.ExitCode | Should -Be 0
        $rOk.CheckpointData['stages'][0]['status'] | Should -Be 'succeeded'
        $rOk.CheckpointData['stages'][1]['status'] | Should -Be 'succeeded'
    }

    It 'recovers from mid-Step 5 partial failure and mid-Step 7 (7.2 ok, 7.3 blocked, 7.5 active KV/HSM NotFound -> purge) via -Teardown -Resume' {
        $dir = Join-Path $script:C1Temp 'mid-step5-7'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C1Temp 'hmac-step5-7'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C1Repo.CommitSha
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $stdStage = [ordered]@{
            stage          = 'standard'
            deploymentName = 'avdlab-standard-lab-20261224-01'
            subscriptionId = $script:SubId
            location       = 'eastus2'
            status         = 'failed'
            startedAtUtc   = '2026-12-24T04:01:00Z'
        }
        $kvRec = [ordered]@{
            resourceId     = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.KeyVault/vaults/kv-lab-01"
            name           = 'kv-lab-01'
            location       = 'eastus2'
            subscriptionId = $script:SubId
        }
        $hsmRec = [ordered]@{
            resourceId     = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.KeyVault/managedHSMs/mhsm-lab-01"
            name           = 'mhsm-lab-01'
            location       = 'eastus2'
            subscriptionId = $script:SubId
        }
        [void](New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C1Repo.RepoRoot `
            -Stages @($stdStage) -CreatedRgs @("/subscriptions/$($script:SubId)/resourceGroups/rg-hp") -KeyVaults @($kvRec) -ManagedHsms @($hsmRec))

        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp"; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:02:00Z') })
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @([pscustomobject]@{ ID = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.RecoveryServices/vaults/rsv-1" }) }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesBackupContainer {
            if ($ContainerType -eq 'AzureVM') { return @([pscustomobject]@{ Name = 'c1' }) }
            return @()
        }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesBackupItem { @([pscustomobject]@{ Name = 'i1' }) }
        Mock -ModuleName FederalAvdDeploy Disable-AzRecoveryServicesBackupProtection { throw 'AlwaysOn soft-delete hold' }
        Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
        Mock -ModuleName FederalAvdDeploy Remove-AzKeyVault {
            if ($InRemovedState) { throw 'Purge throttled transiently' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            if ($InRemovedState) { return @([pscustomobject]@{ VaultName = 'kv-lab-01' }) }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzKeyVaultManagedHsm {
            if ($InRemovedState) { throw 'Purge throttled transiently' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm {
            if ($InRemovedState) { return @([pscustomobject]@{ Name = 'mhsm-lab-01' }) }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }

        $td1 = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $td1.ExitCode | Should -Be 2

        # Second teardown run: 7.3 clears, active KV & HSM throw ResourceNotFound/NotFound (already soft-deleted!),
        # and Step 7.5 proceeds cleanly to -InRemovedState purge instead of marking them blocked.
        $script:PurgedKv = $false
        $script:PurgedHsm = $false
        Mock -ModuleName FederalAvdDeploy Disable-AzRecoveryServicesBackupProtection { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
        Mock -ModuleName FederalAvdDeploy Remove-AzKeyVault {
            if ($InRemovedState) { $script:PurgedKv = $true; return $null }
            throw 'ResourceNotFound: vault already soft-deleted'
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            if ($InRemovedState) {
                if ($script:PurgedKv) { return @() }
                return @([pscustomobject]@{ VaultName = 'kv-lab-01' })
            }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzKeyVaultManagedHsm {
            if ($InRemovedState) { $script:PurgedHsm = $true; return $null }
            throw 'NotFound: Managed HSM already soft-deleted'
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm {
            if ($InRemovedState) {
                if ($script:PurgedHsm) { return @() }
                return @([pscustomobject]@{ Name = 'mhsm-lab-01' })
            }
            return $null
        }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }

        $td2 = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $td2.ExitCode | Should -Be 0
        $script:PurgedKv | Should -BeTrue
        $script:PurgedHsm | Should -BeTrue
        $td2.BlockedResources.Count | Should -Be 0
        $td2.UnexpectedResiduals.Count | Should -Be 0
    }

    It 'fails closed on Step 7.4/7.6/7.7 deletion failures (ExitCode 2) and residual query 500/403 errors (ExitCode 1)' {
        $dir = Join-Path $script:C1Temp 'step7-chaos-fail'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C1Temp 'hmac-step7-chaos-fail'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C1Repo.CommitSha
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $rgHp = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp"
        $peId = "$rgHp/providers/Microsoft.Network/privateEndpoints/pe-chaos-1"
        $raId = "$rgHp/providers/Microsoft.Authorization/roleAssignments/ra-chaos-1"
        $stdStage = [ordered]@{
            stage          = 'standard'
            deploymentName = 'avdlab-standard-lab-20261224-01'
            subscriptionId = $script:SubId
            location       = 'eastus2'
            status         = 'failed'
            startedAtUtc   = '2026-12-24T04:01:00Z'
        }
        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C1Repo.RepoRoot `
            -Stages @($stdStage) -CreatedRgs @($rgHp) -TaggedOwned @($peId)
        $seeded.Checkpoint['roleAssignmentIds'] = @($raId)
        $seeded.Checkpoint['checkpointHmac'] = $null
        $forHmac = [ordered]@{}
        foreach ($k in $seeded.Checkpoint.Keys) { if ($k -ne 'checkpointHmac') { $forHmac[$k] = $seeded.Checkpoint[$k] } }
        $seeded.Checkpoint['checkpointHmac'] = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $forHmac) -KeyDirectory $hmacDir
        [System.IO.File]::WriteAllText($cpPath, ([System.Text.Json.JsonSerializer]::Serialize($seeded.Checkpoint, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })), [System.Text.UTF8Encoding]::new($false))

        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }

        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            @(
                [pscustomobject]@{ TargetResource = $rgHp; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:02:00Z') },
                [pscustomobject]@{ TargetResource = $peId }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { @([pscustomobject]@{ Name = 'vm-chaos-0' }) }
        Mock -ModuleName FederalAvdDeploy Remove-AzVM { throw 'HTTP 409 VM lease conflict' }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { @() }
        Mock -ModuleName FederalAvdDeploy Remove-AzPrivateEndpoint { throw 'HTTP 403 PE delete forbidden' }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod {
            if ($Method -eq 'DELETE' -and $Path -match 'roleAssignments/') {
                return [pscustomobject]@{ StatusCode = 500; Content = 'InternalServerError' }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = '' }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { @() }

        $tdBlocked = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $tdBlocked.ExitCode | Should -Be 2
        $blkIds = @($tdBlocked.BlockedResources | ForEach-Object { $_['resourceId'] })
        $blkIds | Should -Contain "$rgHp/providers/Microsoft.Compute/virtualMachines/vm-chaos-0"
        $blkIds | Should -Contain $peId
        $blkIds | Should -Contain $raId

        # Now clear deletions but fail residual Get-AzResource -> ExitCode 1 (fail-closed)
        Mock -ModuleName FederalAvdDeploy Get-AzVM { @() }
        Mock -ModuleName FederalAvdDeploy Remove-AzPrivateEndpoint { $null }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResource {
            if ($ResourceType) { throw 'HTTP 503 ResourceGraphUnavailable' }
            return @()
        }

        $tdResErr = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C1Repo.RepoRoot
        $tdResErr.ExitCode | Should -Be 1
        ($tdResErr.UnexpectedResiduals -join ',') | Should -Match 'residual-query-failed:Get-AzResource'
    }
}

Describe 'Chaos 2: Azure API Hostility, Real-Code LivePricing, Depth-33 Checkout, and Context Safety' {
    BeforeAll {
        $script:C2Temp = New-ChaosTempDir -Prefix 'c2-'
        $script:C2Repo = New-ChaosFederalAvdRepo -BaseDir (Join-Path $script:C2Temp 'repo')
    }

    It 'enforces unmocked Az.* call guard and fails closed on expired auth tokens (AADSTS70043 / 401)' {
        { Get-AzSubscriptionDeployment -Name 'unmocked' } | Should -Throw '*Unmocked Az call forbidden*'

        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C2Repo.CommitSha
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $ctx = New-ChaosAzContext

        # Step 2 preflight expired auth
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { throw 'AADSTS70043: The refresh token has expired or is invalid due to sign-in frequency checks.' }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { @() }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }

        $pf = Test-DeployPreflight -Config $cfg -PinnedContexts @{ $script:SubId = $ctx } -Unattended -RepoRoot $script:C2Repo.RepoRoot
        $pf.Passed | Should -BeFalse
        ($pf.Errors -join "`n") | Should -Match 'AADSTS70043'

        # Stage deployment 401 fails closed
        $outDir = Join-Path $script:C2Temp 'auth-stage'
        $cpPath = Join-Path $outDir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C2Temp 'hmac-auth'
        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C2Repo.RepoRoot
        $checkout = Test-FederalAvdCheckout -FederalAvdPath $script:C2Repo.RepoDir -RepoRoot $script:C2Repo.RepoRoot -OfflineOnly
        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            throw 'HTTP 401 Unauthorized: AADSTS70043 token expired'
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { throw 'HTTP 401 Unauthorized' }
        {
            Invoke-FederalAvdStage -Stage 'networking' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
                -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $seeded.Checkpoint `
                -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:C2Repo.RepoRoot
        } | Should -Throw '*401*'

        # Resume expired auth returns ExitCode 1
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { throw 'AADSTS70043: token expired' }
        $pinFn = { param($s, $t, $c) return $ctx }
        $rAuth = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C2Repo.RepoRoot
        $rAuth.ExitCode | Should -Be 1
    }

    It 'handles 429 Retry-After and 503 retries in Get-DeployPrices ($HttpRequester) using fake clock and SleepFn with zero real sleeps' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['usageAssumptions'] = @{ premiumDiskCount = 0; natGatewayDataProcessedGb = 0 }

        $script:FakeTime = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $clockFn = { $script:FakeTime }
        $sleepLog = [System.Collections.Generic.List[int]]::new()
        $sleepFn = {
            param($s)
            $sleepLog.Add([int]$s)
            $script:FakeTime = $script:FakeTime.AddSeconds([int]$s)
        }

        $script:ReqAttempt = 0
        $requester = {
            param($url, $handler)
            $script:ReqAttempt++
            if ($script:ReqAttempt -eq 1) { return [pscustomobject]@{ StatusCode = 429; RetryAfterSeconds = 3; Body = '' } }
            if ($script:ReqAttempt -eq 2) { return [pscustomobject]@{ StatusCode = 503; Body = '' } }
            return [pscustomobject]@{
                StatusCode = 200
                Body       = (@{
                    Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.25; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 })
                    NextPageLink = $null
                } | ConvertTo-Json -Depth 5)
            }
        }

        $res = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $script:FakeTime -HttpRequester $requester -ClockFn $clockFn -SleepFn $sleepFn -RepoRoot $script:C2Repo.RepoRoot
        $res.UsedLive | Should -BeTrue
        $res.Items['vm:Standard_D4ads_v5']['retailPrice'] | Should -Be 0.25D
        @($sleepLog) | Should -Be @(3, 1)

        # Fake clock budget exhaustion triggers atomic snapshot fallback
        $script:FakeTime = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $budgetSleepFn = {
            param($s)
            $script:FakeTime = $script:FakeTime.AddSeconds(35)
        }
        $reqAlways503 = { param($u, $h) return [pscustomobject]@{ StatusCode = 503; Body = '' } }
        $resTimeout = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $script:FakeTime -HttpRequester $reqAlways503 -ClockFn $clockFn -SleepFn $budgetSleepFn -RepoRoot $script:C2Repo.RepoRoot
        $resTimeout.UsedLive | Should -BeFalse
        $resTimeout.FallbackReason | Should -Match 'budget'
    }

    It 'verifies New-DeployPricesHttpHandler hardening and tests real HttpClient path (302, 429/503, >524288 byte stream cap, NextPageLink)' {
        $prodHandler = New-DeployPricesHttpHandler
        try {
            $prodHandler | Should -BeOfType [System.Net.Http.SocketsHttpHandler]
            $prodHandler.AllowAutoRedirect | Should -BeFalse
            $prodHandler.UseCookies | Should -BeFalse
            $prodHandler.Credentials | Should -BeNullOrEmpty
            $prodHandler.PreAuthenticate | Should -BeFalse
            $prodHandler.MaxResponseHeadersLength | Should -Be 64
            ($prodHandler.SslOptions.EnabledSslProtocols -band [System.Security.Authentication.SslProtocols]::Tls12) | Should -Not -Be 0
            ($prodHandler.SslOptions.EnabledSslProtocols -band [System.Security.Authentication.SslProtocols]::Tls13) | Should -Not -Be 0
            ($prodHandler.AutomaticDecompression -band [System.Net.DecompressionMethods]::GZip) | Should -Not -Be 0
            ($prodHandler.AutomaticDecompression -band [System.Net.DecompressionMethods]::Deflate) | Should -Not -Be 0
        }
        finally {
            $prodHandler.Dispose()
        }

        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['usageAssumptions'] = @{ premiumDiskCount = 0; natGatewayDataProcessedGb = 0 }

        $script:HttpClock = [DateTimeOffset]::Parse('2026-12-24T05:00:00Z')
        $clockFn = { $script:HttpClock }
        $sleepLog = [System.Collections.Generic.List[int]]::new()
        $sleepFn = {
            param($s)
            $sleepLog.Add([int]$s)
            $script:HttpClock = $script:HttpClock.AddSeconds([int]$s)
        }

        # 1. Real HttpClient 429 (Retry-After: 2s) + 503 -> 200 OK
        $h1 = [AvdOps.ChaosMockHttpHandler]::new()
        $r429 = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::TooManyRequests)
        $r429.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new([TimeSpan]::FromSeconds(2))
        $r503 = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::ServiceUnavailable)
        $r200 = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
        $r200.Content = [System.Net.Http.StringContent]::new((@{
            Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = 0.24; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 })
            NextPageLink = $null
        } | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false), 'application/json')
        $h1.Responses.Enqueue($r429)
        $h1.Responses.Enqueue($r503)
        $h1.Responses.Enqueue($r200)
        # poc path also queries natGateway:Standard and publicIp:Static
        foreach ($extraPrice in @(0.045, 0.005)) {
            $rExtra = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
            $rExtra.Content = [System.Net.Http.StringContent]::new((@{
                Items        = @(@{ currencyCode = 'USD'; isPrimaryMeterRegion = $true; retailPrice = $extraPrice; unitOfMeasure = '1 Hour'; tierMinimumUnits = 0 })
                NextPageLink = $null
            } | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false), 'application/json')
            $h1.Responses.Enqueue($rExtra)
        }

        $resOk = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $script:HttpClock -HttpHandler $h1 -ClockFn $clockFn -SleepFn $sleepFn -RepoRoot $script:C2Repo.RepoRoot
        $resOk.FallbackReason | Should -BeNullOrEmpty
        $resOk.UsedLive | Should -BeTrue
        $resOk.Items['vm:Standard_D4ads_v5']['retailPrice'] | Should -Be 0.24D
        @($sleepLog) | Should -Be @(2, 1)
        $h1.RequestedUris[0].Host | Should -Be 'prices.azure.com'
        $h1.RequestedUris[0].Scheme | Should -Be 'https'
        $h1.Dispose()

        # 2. 302 redirect rejected (AllowAutoRedirect=$false -> HTTP 302 fails closed)
        $hRedir = [AvdOps.ChaosMockHttpHandler]::new()
        $r302 = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::Redirect)
        $r302.Headers.Location = [Uri]'https://evil.example/redirect'
        $hRedir.Responses.Enqueue($r302)
        $resRedir = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $script:HttpClock -HttpHandler $hRedir -ClockFn $clockFn -SleepFn $sleepFn -RepoRoot $script:C2Repo.RepoRoot
        $resRedir.UsedLive | Should -BeFalse
        $resRedir.FallbackReason | Should -Match 'HTTP 302'
        $hRedir.Dispose()

        # 3. Streamed decompressed >524288 byte cap via chunked Stream
        $hChunk = [AvdOps.ChaosMockHttpHandler]::new()
        $rBig = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
        $rBig.Content = [System.Net.Http.StreamContent]::new([AvdOps.ChaosChunkedStream]::new(600000, 16384))
        $hChunk.Responses.Enqueue($rBig)
        $resBig = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $script:HttpClock -HttpHandler $hChunk -ClockFn $clockFn -SleepFn $sleepFn -RepoRoot $script:C2Repo.RepoRoot
        $resBig.UsedLive | Should -BeFalse
        $resBig.FallbackReason | Should -Match '524288'
        $hChunk.Dispose()

        # 4. NextPageLink non-HTTPS and non-allowlisted host rejection via real HttpClient
        foreach ($badNext in @(
            'http://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview',
            'https://evil.example/api/retail/prices?api-version=2023-01-01-preview'
        )) {
            $hBad = [AvdOps.ChaosMockHttpHandler]::new()
            $rNext = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
            $rNext.Content = [System.Net.Http.StringContent]::new((@{
                Items        = @()
                NextPageLink = $badNext
            } | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false), 'application/json')
            $hBad.Responses.Enqueue($rNext)
            $resNext = Get-DeployPrices -Config $cfg -LivePricing -NowUtc $script:HttpClock -HttpHandler $hBad -ClockFn $clockFn -SleepFn $sleepFn -RepoRoot $script:C2Repo.RepoRoot
            $resNext.UsedLive | Should -BeFalse
            $resNext.FallbackReason | Should -Match 'NextPageLink'
            $hBad.Dispose()
        }
    }

    It 'detects ambient context drift and verifies every operational Az.* call site passes -DefaultProfile $pinnedContext' {
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C2Repo.CommitSha
        $cfg['path'] = 'poc'
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['deployFSLogixStorage'] = $false
        $cfg['enableMonitoring'] = $false
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $pinnedCtx = New-ChaosAzContext -SubId $script:SubId -TenantId $script:TenantId -EnvName 'AzureCloud'
        $driftedCtx = New-ChaosAzContext -SubId $script:ForeignSubId -TenantId $script:TenantId -EnvName 'AzureCloud'

        # Ambient context drift detection
        { Assert-PinnedAzContext -PinnedContext $driftedCtx -ExpectedSubscriptionId $script:SubId -ExpectedTenantId $script:TenantId -ExpectedCloud 'commercial' -ApprovedSubscriptions @($script:SubId) } | Should -Throw '*subscription drift*'
        { Assert-PinnedAzContext -PinnedContext (New-ChaosAzContext -SubId $script:SubId -TenantId $script:ForeignTenantId) -ExpectedSubscriptionId $script:SubId -ExpectedTenantId $script:TenantId -ExpectedCloud 'commercial' } | Should -Throw '*tenant drift*'
        { Assert-PinnedAzContext -PinnedContext (New-ChaosAzContext -SubId $script:SubId -TenantId $script:TenantId -EnvName 'AzureUSGovernment') -ExpectedSubscriptionId $script:SubId -ExpectedTenantId $script:TenantId -ExpectedCloud 'commercial' } | Should -Throw '*cloud mismatch*'

        # Single mock-call audit across preflight -> stage -> resume -> teardown while ambient Get-AzContext returns driftedCtx
        $script:ProfileAudit = [System.Collections.Generic.List[string]]::new()
        $auditCall = {
            param([string]$Cmd, $Prof)
            if ($null -eq $Prof -or $Prof.Subscription.Id -ine $script:SubId) {
                $script:ProfileAudit.Add("${Cmd}:missing-or-drifted-DefaultProfile")
            }
        }

        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        Mock -ModuleName FederalAvdDeploy Disable-AzContextAutosave { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzContext { $driftedCtx }
        Mock -ModuleName FederalAvdDeploy Set-AzContext { $pinnedCtx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { & $auditCall 'Get-AzSubscription' $DefaultProfile; [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { & $auditCall 'Get-AzRoleAssignment' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { & $auditCall 'Get-AzResourceProvider' $DefaultProfile; $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { & $auditCall 'Get-AzVMUsage' $DefaultProfile; @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { & $auditCall 'Get-AzComputeResourceSku' $DefaultProfile; @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            & $auditCall 'Get-AzKeyVault' $DefaultProfile
            if ($InRemovedState) { return @() }
            [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultManagedHsm { & $auditCall 'Get-AzKeyVaultManagedHsm' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { & $auditCall 'Get-AzKeyVaultSecret' $DefaultProfile; [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { & $auditCall 'Invoke-AzRestMethod' $DefaultProfile; [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult {
            & $auditCall 'Get-AzSubscriptionDeploymentWhatIfResult' $DefaultProfile
            return [pscustomobject]@{ Status = 'Succeeded'; Changes = @() }
        }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            & $auditCall 'New-AzSubscriptionDeployment' $DefaultProfile
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc/providers/Microsoft.DesktopVirtualization/hostPools/hp-poc" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc" }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { & $auditCall 'Get-AzSubscriptionDeployment' $DefaultProfile; [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { & $auditCall 'Get-AzSubscriptionDeploymentOperation' $DefaultProfile; @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc"; Timestamp = [DateTimeOffset]::UtcNow }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { & $auditCall 'Update-AzTag' $DefaultProfile; $null }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { & $auditCall 'Get-AzResource' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceLock { & $auditCall 'Get-AzResourceLock' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzOperationalInsightsWorkspace { & $auditCall 'Get-AzOperationalInsightsWorkspace' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzRecoveryServicesVault { & $auditCall 'Get-AzRecoveryServicesVault' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDataProtectionBackupVault { & $auditCall 'Get-AzDataProtectionBackupVault' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzVM { & $auditCall 'Get-AzVM' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Remove-AzWvdHostPool { & $auditCall 'Remove-AzWvdHostPool' $DefaultProfile; $null }
        Mock -ModuleName FederalAvdDeploy Remove-AzWvdApplicationGroup { & $auditCall 'Remove-AzWvdApplicationGroup' $DefaultProfile; $null }
        Mock -ModuleName FederalAvdDeploy Get-AzNetworkInterface { & $auditCall 'Get-AzNetworkInterface' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzDisk { & $auditCall 'Get-AzDisk' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNetAppFilesAccount { & $auditCall 'Get-AzNetAppFilesAccount' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Remove-AzResourceGroup { & $auditCall 'Remove-AzResourceGroup' $DefaultProfile; $null }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroup { & $auditCall 'Get-AzResourceGroup' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzPublicIpAddress { & $auditCall 'Get-AzPublicIpAddress' $DefaultProfile; @() }
        Mock -ModuleName FederalAvdDeploy Get-AzNatGateway { & $auditCall 'Get-AzNatGateway' $DefaultProfile; @() }

        $cfgFile = Join-Path $script:C2Temp 'profile-cfg.json'
        [System.IO.File]::WriteAllText($cfgFile, ($cfg | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $outDir = Join-Path $script:C2Temp 'profile-out'
        $est = Get-DeployCostEstimate -Config $cfg -PriceData (Get-DeployPrices -Config $cfg -RepoRoot $script:C2Repo.RepoRoot) -GoBatchRef 'go batch p01 $500.00' -RepoRoot $script:C2Repo.RepoRoot

        $code = Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgFile -FederalAvdPath $script:C2Repo.RepoDir `
            -ApprovedKeyVaults @('kv-lab-01') -OutputPath $outDir -Unattended -UseKeyVaultLookup `
            -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch p01 $500.00' -RepoRoot $script:C2Repo.RepoRoot
        $code | Should -Be 0

        $cpPath = Join-Path $outDir 'deploy-checkpoint.json'
        $resOut = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 500 -ApproveEstimateDigest $est.EstimateDigest -GoBatchRef 'go batch p01 $500.00' -RepoRoot $script:C2Repo.RepoRoot
        $resOut.ExitCode | Should -Be 0

        $tdOut = Invoke-FederalAvdTeardown -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Execute -DiscardLastCopy -Unattended -RepoRoot $script:C2Repo.RepoRoot
        $tdOut.ExitCode | Should -Be 0
        @($script:ProfileAudit).Count | Should -Be 0

        # AST audit: every operational *-Az* call in FederalAvdDeploy.psm1 must pass -DefaultProfile
        $tokens = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ModulePath, [ref]$tokens, [ref]$errs)
        $setupCmds = @('Disable-AzContextAutosave', 'Connect-AzAccount', 'Set-AzContext', 'Get-AzContext')
        $unpinnedCalls = [System.Collections.Generic.List[string]]::new()
        foreach ($call in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $name = $call.GetCommandName()
            if ($name -and $name -match '^[A-Za-z]+-Az[A-Za-z0-9]+$' -and $name -notin $setupCmds) {
                $hasProf = $false
                foreach ($el in $call.CommandElements) {
                    if ($el -is [System.Management.Automation.Language.CommandParameterAst] -and $el.ParameterName -eq 'DefaultProfile') {
                        $hasProf = $true; break
                    }
                }
                if (-not $hasProf) { $unpinnedCalls.Add("$($name)@line$($call.Extent.StartLineNumber)") }
            }
        }
        @($unpinnedCalls).Count | Should -Be 0
    }

    It 'accepts depth-33 compiled ARM template in Test-FederalAvdCheckout (-MaxBytes 4194304 -MaxDepth 64) and rejects depth-65' {
        $baseAuto = Read-DeployJsonSafe -Path (Join-Path $script:RepoRoot 'tests/fixtures/federalavd-snapshot/deployments/automatedHostPools/automatedHostPool.json') -MaxBytes 4194304 -MaxDepth 64
        # Wrap nested metadata to depth 33 (total depth: root -> resources -> [0] -> properties -> ... = 33)
        $inner = @{ leaf = 'ok' }
        for ($d = 0; $d -lt 29; $d++) { $inner = @{ nest = $inner } }
        $baseAuto['resources'] = @(@{ type = 'Microsoft.Resources/deployments'; metadata = $inner })
        $depth33Json = $baseAuto | ConvertTo-Json -Depth 64

        $d33Repo = New-ChaosFederalAvdRepo -BaseDir (Join-Path $script:C2Temp 'depth33') -TemplateOverrides @{
            'deployments/automatedHostPools/automatedHostPool.json' = $depth33Json
        }
        $chk33 = Test-FederalAvdCheckout -FederalAvdPath $d33Repo.RepoDir -RepoRoot $d33Repo.RepoRoot -OfflineOnly
        $chk33.Verified | Should -BeTrue

        # Depth 65 fails closed
        $inner65 = @{ leaf = 'too-deep' }
        for ($d = 0; $d -lt 62; $d++) { $inner65 = @{ nest = $inner65 } }
        $baseAuto['resources'] = @(@{ type = 'Microsoft.Resources/deployments'; metadata = $inner65 })
        $depth65Json = $baseAuto | ConvertTo-Json -Depth 80
        $d65Repo = New-ChaosFederalAvdRepo -BaseDir (Join-Path $script:C2Temp 'depth65') -TemplateOverrides @{
            'deployments/automatedHostPools/automatedHostPool.json' = $depth65Json
        }
        { Test-FederalAvdCheckout -FederalAvdPath $d65Repo.RepoDir -RepoRoot $d65Repo.RepoRoot -OfflineOnly } | Should -Throw '*Invalid JSON*'
    }
}

Describe 'Chaos 3: Secret-Leak Canary Audit (Interactive, ConfigFile, KeyVault + Mutation Self-Check)' {
    BeforeAll {
        $script:C3Temp = New-ChaosTempDir -Prefix 'c3-'
        $script:C3Repo = New-ChaosFederalAvdRepo -BaseDir (Join-Path $script:C3Temp 'repo')
    }

    It 'leaks zero canary secrets across Interactive, -ConfigFile, and -UseKeyVaultLookup with -Log (success & failure) and verifies mutation self-check' {
        $canaryAdmin = 'CANARY_ADMIN_PASS_999'
        $canaryDj = 'CANARY_DJ_PASS_888'
        $canaryList = @($canaryAdmin, $canaryDj)

        $ctx = New-ChaosAzContext
        $allRps = @(
            'Microsoft.DesktopVirtualization', 'Microsoft.Compute', 'Microsoft.Network',
            'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights',
            'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.NetApp',
            'Microsoft.RecoveryServices', 'Microsoft.DataProtection', 'Microsoft.Authorization'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }

        Mock -ModuleName FederalAvdDeploy Disable-AzContextAutosave { $null }
        Mock -ModuleName FederalAvdDeploy Get-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Set-AzContext { $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscription { [pscustomobject]@{ Id = $script:SubId; Tags = @{ 'avdops-lab-subscription' = 'true' } } }
        Mock -ModuleName FederalAvdDeploy Get-AzRoleAssignment { @() }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceProvider { $allRps }
        Mock -ModuleName FederalAvdDeploy Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ Value = 'cores'; LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 0; Limit = 50 }) }
        Mock -ModuleName FederalAvdDeploy Get-AzComputeResourceSku { @([pscustomobject]@{ ResourceType = 'virtualMachines'; Name = 'Standard_D4ads_v5'; Restrictions = @() }) }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault {
            if ($InRemovedState) { return @() }
            [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.KeyVault/vaults/kv-lab-01"; TenantId = $script:TenantId }
        }
        Mock -ModuleName FederalAvdDeploy Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        Mock -ModuleName FederalAvdDeploy Get-AzResource { [pscustomobject]@{ ResourceId = $ResourceId } }
        Mock -ModuleName FederalAvdDeploy Get-AzVirtualNetwork {
            [pscustomobject]@{
                Subnets = @(
                    [pscustomobject]@{ Id = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"; Name = 'snet-hp'; AddressPrefix = '10.0.0.0/24'; IpConfigurations = @(); Delegations = @() }
                )
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation { @([pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc"; Timestamp = [DateTimeOffset]::UtcNow }) }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $null }

        $mkSecure = {
            param([string]$txt)
            $s = [System.Security.SecureString]::new()
            $txt.ToCharArray() | ForEach-Object { $s.AppendChar($_) }
            $s.MakeReadOnly()
            return $s
        }

        # Mode A: Interactive (success)
        $outInter = Join-Path $script:C3Temp 'out-interactive'
        Mock -ModuleName FederalAvdDeploy Read-Host {
            if ($AsSecureString) { return (& $mkSecure $canaryAdmin) }
            if ($Prompt -match 'Deployment path') { return 'poc' }
            if ($Prompt -match 'Cloud') { return 'commercial' }
            if ($Prompt -match 'Azure region') { return 'eastus2' }
            if ($Prompt -match 'Tenant GUID') { return $script:TenantId }
            if ($Prompt -match 'Target Subscription GUID') { return $script:SubId }
            if ($Prompt -match 'Short identifier') { return 'avdlab' }
            if ($Prompt -match 'VM name prefix') { return 'avdsh' }
            if ($Prompt -match 'Azure/FederalAVD') { return $script:C3Repo.RepoDir }
            if ($Prompt -match 'monthly USD ceiling') { return '5' }
            if ($Prompt -match 'go batch') { return 'go batch inter-01 $1000.00' }
            if ($Prompt -match 'Enter virtualMachineAdminUserName') { return 'labadmin' }
            return ''
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc/providers/Microsoft.DesktopVirtualization/hostPools/hp-poc" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-poc" }
                }
            }
        }
        $errBefore = $global:Error.Count
        $streamsInter = @(Invoke-FederalAvdCli -ParameterSetName 'Interactive' -OutputPath $outInter -Log -RepoRoot $script:C3Repo.RepoRoot *>&1)
        ($streamsInter[-1]) | Should -Be 0
        $newErrs = if ($global:Error.Count -gt $errBefore) { @($global:Error[0..($global:Error.Count - $errBefore - 1)] | ForEach-Object { $_.Exception.ToString() }) } else { @() }
        Assert-NoCanaryLeak -Canaries $canaryList -OutputDirectory $outInter -StreamTexts (@($streamsInter | ForEach-Object { "$_" }) + $newErrs)

        # Mode B: -ConfigFile (simulated failure with both CANARY_ADMIN_PASS_999 & CANARY_DJ_PASS_888 via Read-Host)
        $cfgHybrid = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfgHybrid['federalAvdRef'] = $script:C3Repo.CommitSha
        $cfgHybrid['identitySolution'] = 'EntraKerberos-Hybrid'
        $cfgHybrid['deployNetworking'] = $false
        $cfgHybrid['deploySharedServices'] = $false
        $cfgHybrid['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $cfgHybrid['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cfgHybridFile = Join-Path $script:C3Temp 'cfg-hybrid.json'
        [System.IO.File]::WriteAllText($cfgHybridFile, ($cfgHybrid | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $outCfgFail = Join-Path $script:C3Temp 'out-cfg-fail'

        Mock -ModuleName FederalAvdDeploy Read-Host {
            if ($AsSecureString) {
                if ($Prompt -match 'domainJoin') { return (& $mkSecure $canaryDj) }
                return (& $mkSecure $canaryAdmin)
            }
            if ($Prompt -match 'go batch') { return 'go batch cfg-01 $1000.00' }
            if ($Prompt -match 'UserName|UserPrincipalName') { return 'labuser' }
            return ''
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            throw 'Simulated mid-deployment ARM error (QuotaExceeded)'
        }
        $errBefore = $global:Error.Count
        $streamsCfg = @(Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgHybridFile -FederalAvdPath $script:C3Repo.RepoDir `
            -OutputPath $outCfgFail -Log -GoBatchRef 'go batch cfg-01 $1000.00' -RepoRoot $script:C3Repo.RepoRoot *>&1)
        ($streamsCfg[-1]) | Should -Be 1
        (Read-DeployJsonSafe -Path (Join-Path $outCfgFail 'deploy-checkpoint.json'))['stages'][0]['status'] | Should -Be 'failed'
        $newErrs = if ($global:Error.Count -gt $errBefore) { @($global:Error[0..($global:Error.Count - $errBefore - 1)] | ForEach-Object { $_.Exception.ToString() }) } else { @() }
        Assert-NoCanaryLeak -Canaries $canaryList -OutputDirectory $outCfgFail -StreamTexts (@($streamsCfg | ForEach-Object { "$_" }) + $newErrs)
        # Also verify Protect-DeploySecrets redacts canary assignments in error text
        $maskedErr = Protect-DeploySecrets -InputText "Simulated failure password=$canaryAdmin domainJoinUserPassword=$canaryDj"
        Assert-NoCanaryLeak -Canaries $canaryList -StreamTexts @($maskedErr)

        # Mode C: -UseKeyVaultLookup (unattended success)
        $cfgKv = Read-DeployJsonSafe -RawText ($cfgHybrid | ConvertTo-Json -Depth 10)
        $cfgKv['keyVaultSecretRefs']['domainJoinUserPrincipalName'] = @{ vaultName = 'kv-lab-01'; secretName = 'dj-user' }
        $cfgKv['keyVaultSecretRefs']['domainJoinUserPassword'] = @{ vaultName = 'kv-lab-01'; secretName = 'dj-pass' }
        $cfgKvFile = Join-Path $script:C3Temp 'cfg-kv.json'
        [System.IO.File]::WriteAllText($cfgKvFile, ($cfgKv | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
        $outKv = Join-Path $script:C3Temp 'out-kv'
        $estKv = Get-DeployCostEstimate -Config $cfgKv -PriceData (Get-DeployPrices -Config $cfgKv -RepoRoot $script:C3Repo.RepoRoot) -GoBatchRef 'go batch kv-01 $1000.00' -RepoRoot $script:C3Repo.RepoRoot

        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret {
            $sv = switch ($Name) {
                'vm-admin-pass' { & $mkSecure $canaryAdmin }
                'dj-pass' { & $mkSecure $canaryDj }
                default { & $mkSecure 'labuser' }
            }
            [pscustomobject]@{ SecretValue = $sv; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-kv" }
                    hostResourceGroupId = @{ Value = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp" }
                }
            }
        }
        $errBefore = $global:Error.Count
        $streamsKv = @(Invoke-FederalAvdCli -ParameterSetName 'Config' -ConfigFile $cfgKvFile -FederalAvdPath $script:C3Repo.RepoDir `
            -ApprovedKeyVaults @('kv-lab-01') -OutputPath $outKv -Log -Unattended -UseKeyVaultLookup `
            -ApproveEstimate 1000 -ApproveEstimateDigest $estKv.EstimateDigest -GoBatchRef 'go batch kv-01 $1000.00' -RepoRoot $script:C3Repo.RepoRoot *>&1)
        ($streamsKv[-1]) | Should -Be 0
        $newErrs = if ($global:Error.Count -gt $errBefore) { @($global:Error[0..($global:Error.Count - $errBefore - 1)] | ForEach-Object { $_.Exception.ToString() }) } else { @() }
        Assert-NoCanaryLeak -Canaries $canaryList -OutputDirectory $outKv -StreamTexts (@($streamsKv | ForEach-Object { "$_" }) + $newErrs)

        # Mutation self-check: injected raw & base64 canary in file or stream MUST fail Assert-NoCanaryLeak
        $mutDir = Join-Path $script:C3Temp 'mut-check'
        [void][System.IO.Directory]::CreateDirectory($mutDir)
        [System.IO.File]::WriteAllText((Join-Path $mutDir 'leak.txt'), [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($canaryAdmin)))
        { Assert-NoCanaryLeak -Canaries $canaryList -OutputDirectory $mutDir } | Should -Throw '*base64-utf8*'
        { Assert-NoCanaryLeak -Canaries $canaryList -StreamTexts @("escaped: CANARY\u005fDJ\u005fPASS\u005f888") } | Should -Throw '*json-escaped*'
    }
}

Describe 'Chaos 4: Fuzzing, ReDoS Bounds, and Cross-OS Filesystem Hostility' {
    BeforeAll {
        $script:C4Temp = New-ChaosTempDir -Prefix 'c4-'
    }

    It 'rejects deep JSON (>12), case-folded duplicate keys, unicode __proto__, invalid UTF-8, and 524289-byte files' {
        $deep = '1'
        for ($i = 0; $i -lt 13; $i++) { $deep = "{`"n`":$deep}" }
        { Read-DeployJsonSafe -RawText $deep } | Should -Throw '*Invalid JSON*'

        { Read-DeployJsonSafe -RawText '{"isLab":false,"ISLAB":true}' } | Should -Throw '*Duplicate JSON key*'
        { Read-DeployJsonSafe -RawText '{"\u005f\u005fproto\u005f\u005f":{"x":1}}' } | Should -Throw '*reserved JSON key*'

        $badUtf8 = Join-Path $script:C4Temp 'badutf8.json'
        [System.IO.File]::WriteAllBytes($badUtf8, [byte[]]@(0x7B, 0x22, 0x61, 0x22, 0x3A, 0xFF, 0x7D))
        { Read-DeployJsonSafe -Path $badUtf8 } | Should -Throw '*Invalid UTF-8*'

        $exact524289 = Join-Path $script:C4Temp '524289.json'
        $payload = '{"a":"' + ('x' * (524289 - 8)) + '"}'
        [System.Text.Encoding]::UTF8.GetByteCount($payload) | Should -Be 524289
        [System.IO.File]::WriteAllText($exact524289, $payload, [System.Text.UTF8Encoding]::new($false))
        { Read-DeployJsonSafe -Path $exact524289 } | Should -Throw '*maximum allowed size*'
    }

    It 'handles pathological ReDoS inputs safely and accepts benign near-limit contract inputs' {
        # Pathological DNS-label repetition and unclosed PEM headers complete without RegexMatchTimeoutException
        $pathoFqdn = ('a.' * 3000) + 'invalid'
        $red = ConvertTo-PublicRedactedText -Text $pathoFqdn -RepoRoot $script:RepoRoot
        $red.Text | Should -Be $pathoFqdn
        $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
        (Assert-PublicRedactedBytes -Bytes ($utf8.GetBytes($red.Text)) -RepoRoot $script:RepoRoot) | Should -BeTrue

        $pathoPem = ('-----BEGIN PRIVATE KEY----- ' * 300) + 'tail'
        (Protect-DeploySecrets -InputText $pathoPem) | Should -Be $pathoPem

        # Benign near-limit valid contract inputs
        (Get-DeployContractRegex -Name 'safeText' -RepoRoot $script:RepoRoot).IsMatch('x' * 240) | Should -BeTrue
        (Get-DeployContractRegex -Name 'rgName' -RepoRoot $script:RepoRoot).IsMatch('r' * 90) | Should -BeTrue
        (Get-DeployContractRegex -Name 'labRunId' -RepoRoot $script:RepoRoot).IsMatch('l' + ('a' * 47)) | Should -BeTrue
        (Get-DeployContractRegex -Name 'secretName' -RepoRoot $script:RepoRoot).IsMatch('s' * 127) | Should -BeTrue
        $nearMaxArmId = "/subscriptions/$($script:SubId)/resourceGroups/$('r' * 90)/providers/Microsoft.Network/virtualNetworks/$('v' * 64)"
        (Get-DeployContractRegex -Name 'armResourceId' -RepoRoot $script:RepoRoot).IsMatch($nearMaxArmId) | Should -BeTrue
    }

    It 'handles spaces/parentheses in OutputPath while rejecting symlinks/junctions, loose ACLs, Windows reserved names, and OneDrive env vars' {
        # Spaces and parentheses succeed
        $spacedDir = Join-Path $script:C4Temp 'My Lab (Run 1)'
        [void](New-HardenedDirectory -Path $spacedDir)
        $spacedFile = Write-AtomicHardenedFile -Path (Join-Path $spacedDir 'ok (1).json') -Content '{"ok":true}' -BaseDirectory $spacedDir
        Test-Path -LiteralPath $spacedFile | Should -BeTrue

        # Windows reserved names rejected on all OSes
        foreach ($resName in @('CON', 'NUL', 'LPT1')) {
            { Assert-SafeLocalPath -Path (Join-Path $script:C4Temp $resName) -Purpose 'TestPath' } | Should -Throw '*reserved Windows device name*'
        }

        # Loose ACL rejected (create via New-HardenedDirectory first so owner matches current SID on elevated Windows runners)
        $looseDir = Join-Path $script:C4Temp 'loose-acl'
        [void](New-HardenedDirectory -Path $looseDir)
        if ($IsWindows) {
            $di = [System.IO.DirectoryInfo]::new($looseDir)
            $ds = [System.IO.FileSystemAclExtensions]::GetAccessControl($di, [System.Security.AccessControl.AccessControlSections]::Access)
            $everyone = [System.Security.Principal.SecurityIdentifier]::new('S-1-1-0')
            $ds.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($everyone, [System.Security.AccessControl.FileSystemRights]::ReadAndExecute, [System.Security.AccessControl.AccessControlType]::Allow))
            [System.IO.FileSystemAclExtensions]::SetAccessControl($di, $ds)
            { New-HardenedDirectory -Path $looseDir } | Should -Throw '*overly broad permissions*'
        }
        else {
            & chmod 0755 $looseDir
            { New-HardenedDirectory -Path $looseDir } | Should -Throw '*non-0700 Unix permissions*'
        }

        # Symlink/junction inside OutputPath rejected
        $linkTarget = Join-Path $script:C4Temp 'link-target'
        [void][System.IO.Directory]::CreateDirectory($linkTarget)
        $linkPath = Join-Path $spacedDir 'escape-link'
        $linked = $false
        try {
            New-Item -ItemType SymbolicLink -Path $linkPath -Target $linkTarget -ErrorAction Stop | Out-Null
            $linked = $true
        }
        catch {
            if ($IsWindows) {
                try {
                    New-Item -ItemType Junction -Path $linkPath -Target $linkTarget -ErrorAction Stop | Out-Null
                    $linked = $true
                }
                catch { }
            }
        }
        if ($linked) {
            { Write-AtomicHardenedFile -Path (Join-Path $linkPath 'x.json') -Content '{}' -BaseDirectory $spacedDir } | Should -Throw '*reparse*'
        }

        # All 3 OneDrive env vars detected
        foreach ($envVar in @('OneDrive', 'OneDriveCommercial', 'OneDriveConsumer')) {
            $prev = [Environment]::GetEnvironmentVariable($envVar)
            try {
                $odPath = Join-Path $script:C4Temp "od-$envVar"
                [Environment]::SetEnvironmentVariable($envVar, $odPath)
                Test-IsOneDrivePath -Path (Join-Path $odPath 'runs/r1') | Should -BeTrue
            }
            finally {
                [Environment]::SetEnvironmentVariable($envVar, $prev)
            }
        }
    }
}

Describe 'Chaos 5: Large-Estate Scale, Checkpoint Round-Trip, and Uniqueness' {
    BeforeAll {
        $script:C5Temp = New-ChaosTempDir -Prefix 'c5-'
        $script:C5Repo = New-ChaosFederalAvdRepo -BaseDir (Join-Path $script:C5Temp 'repo')
    }

    It 'persists 200 session hosts, 500+ nested deployment ops, and 50 role/policy assignments under 512 KB and <=500 taggedOwnedResources, then passes -Resume read-back' {
        $dir = Join-Path $script:C5Temp 'scale-200'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C5Temp 'hmac-scale'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C5Repo.CommitSha
        $cfg['sessionHostCount'] = 200
        $cfg['deployNetworking'] = $false
        $cfg['deploySharedServices'] = $false
        $cfg['reuseExistingLogAnalyticsWorkspace'] = $true
        $cfg['existingLogAnalyticsWorkspaceResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-ops/providers/Microsoft.OperationalInsights/workspaces/law-existing-01"
        $cfg['existingSubnetResourceId'] = "/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp"
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C5Repo.RepoRoot
        $ctx = New-ChaosAzContext
        $checkout = Test-FederalAvdCheckout -FederalAvdPath $script:C5Repo.RepoDir -RepoRoot $script:C5Repo.RepoRoot -OfflineOnly

        $secVal = [System.Security.SecureString]::new()
        'Pass123!'.ToCharArray() | ForEach-Object { $secVal.AppendChar($_) }
        $secVal.MakeReadOnly()

        $rgHp = "/subscriptions/$($script:SubId)/resourceGroups/rg-scale-hp"
        $kvId = "$rgHp/providers/Microsoft.KeyVault/vaults/kv-scale-01"
        $hpId = "$rgHp/providers/Microsoft.DesktopVirtualization/hostPools/hp-scale"
        $wsId = "$rgHp/providers/Microsoft.DesktopVirtualization/workspaces/ws-scale"
        $step1Pe = "/subscriptions/$($script:SubId)/resourceGroups/rg-step1-existing/providers/Microsoft.Network/privateEndpoints/pe-scale-01"
        $vmNames = @(0..199 | ForEach-Object { "avdsh-$_" })

        # Build 600 per-host ops split across 2 nested RG deployments + 50 RBAC/policy ops in 1 nested deployment
        $batch0Ops = @(0..99 | ForEach-Object {
            [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Compute/virtualMachines/avdsh-$_" }
            [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Network/networkInterfaces/nic-$_" }
            [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Compute/disks/disk-$_" }
        })
        $batch1Ops = @(100..199 | ForEach-Object {
            [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Compute/virtualMachines/avdsh-$_" }
            [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Network/networkInterfaces/nic-$_" }
            [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Compute/disks/disk-$_" }
        })
        $rbacOps = @(
            @(1..30 | ForEach-Object { [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/roleAssignments/ra-$_" } }) +
            @(1..20 | ForEach-Object { [pscustomobject]@{ TargetResource = "/subscriptions/$($script:SubId)/providers/Microsoft.Authorization/policyAssignments/pa-$_" } })
        )

        $script:ApiCallCounts = @{ SubDep = 0; SubOps = 0; RgOps = 0; Tag = 0 }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVault { [pscustomobject]@{ VaultName = 'kv-lab-01'; ResourceId = $kvId; TenantId = $script:TenantId } }
        Mock -ModuleName FederalAvdDeploy Get-AzKeyVaultSecret { [pscustomobject]@{ SecretValue = $secVal; Version = 'v1'; Attributes = [pscustomobject]@{ Enabled = $true; NotBefore = $null; Expires = $null } } }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentWhatIfResult { [pscustomobject]@{ Status = 'Succeeded'; Changes = @() } }
        Mock -ModuleName FederalAvdDeploy New-AzSubscriptionDeployment {
            $script:ApiCallCounts['SubDep']++
            return [pscustomobject]@{
                Id      = "/subscriptions/$($script:SubId)/providers/Microsoft.Resources/deployments/$Name"
                Outputs = @{
                    hostPoolResourceId  = @{ Value = $hpId }
                    workspaceResourceId = @{ Value = $wsId }
                    hostResourceGroupId = @{ Value = $rgHp }
                    virtualMachineNames = @{ Value = $vmNames }
                }
            }
        }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeploymentOperation {
            $script:ApiCallCounts['SubOps']++
            @(
                [pscustomobject]@{ TargetResource = $rgHp; Timestamp = [DateTimeOffset]::Parse('2026-12-24T04:05:00Z') },
                [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Resources/deployments/nested-hosts-0" },
                [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Resources/deployments/nested-hosts-1" },
                [pscustomobject]@{ TargetResource = "$rgHp/providers/Microsoft.Resources/deployments/nested-rbac" },
                [pscustomobject]@{ TargetResource = $hpId },
                [pscustomobject]@{ TargetResource = $wsId },
                [pscustomobject]@{ TargetResource = $kvId },
                [pscustomobject]@{ TargetResource = $kvId },
                [pscustomobject]@{ TargetResource = $step1Pe }
            )
        }
        Mock -ModuleName FederalAvdDeploy Get-AzResourceGroupDeploymentOperation {
            $script:ApiCallCounts['RgOps']++
            switch ($DeploymentName) {
                'nested-hosts-0' { return $batch0Ops }
                'nested-hosts-1' { return $batch1Ops }
                'nested-rbac' { return $rbacOps }
                default { return @() }
            }
        }
        Mock -ModuleName FederalAvdDeploy Update-AzTag { $script:ApiCallCounts['Tag']++ }

        $stageOut = Invoke-FederalAvdStage -Stage 'standard' -Config $cfg -CheckoutInfo $checkout -PinnedContext $ctx `
            -OutputPath $dir -CheckpointPath $cpPath -CheckpointData $seeded.Checkpoint `
            -UseKeyVaultLookup -ApprovedKeyVaults @('kv-lab-01') -Unattended -HmacKeyDirectory $hmacDir -RepoRoot $script:C5Repo.RepoRoot

        $stageOut['status'] | Should -Be 'succeeded'
        $cpBytes = (Get-Item -LiteralPath $cpPath).Length
        $cpBytes | Should -BeLessThan 524288
        $seeded.Checkpoint['taggedOwnedResources'].Count | Should -BeLessOrEqual 500
        $seeded.Checkpoint['taggedOwnedResources'] | Should -Contain $hpId
        $seeded.Checkpoint['taggedOwnedResources'] | Should -Contain $step1Pe
        $seeded.Checkpoint['keyVaults'].Count | Should -Be 1
        $seeded.Checkpoint['roleAssignmentIds'].Count | Should -Be 30
        $seeded.Checkpoint['policyAssignmentIds'].Count | Should -Be 20
        $script:ApiCallCounts['Tag'] | Should -Be 2  # rg-scale-hp + step1 pe-scale-01 only
        $script:ApiCallCounts['RgOps'] | Should -Be 3

        # Read back persisted checkpoint via Resume-FederalAvdDeploy (schema check + reconciliation)
        $pinFn = { param($s, $t, $c) return $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        $rScale = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 50000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $50000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C5Repo.RepoRoot
        $rScale.ExitCode | Should -Be 0
        @($rScale.CheckpointData['taggedOwnedResources']).Count | Should -BeLessOrEqual 500
        @($rScale.CheckpointData['keyVaults']).Count | Should -Be 1
    }

    It 'round-trips deep checkpoint through Save -> Read-DeployJsonSafe -> Test-DeployJsonSchema -> Resume' {
        $dir = Join-Path $script:C5Temp 'roundtrip'
        $cpPath = Join-Path $dir 'deploy-checkpoint.json'
        $hmacDir = Join-Path $script:C5Temp 'hmac-rt'
        $cfg = Read-DeployJsonSafe -Path $script:ValidConfigFixture
        $cfg['federalAvdRef'] = $script:C5Repo.CommitSha
        $cfg['teardownDeadlineUtc'] = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-ddTHH:mm:ssZ')

        $stages = @(
            [ordered]@{ stage = 'networking'; deploymentName = 'avdlab-networking-lab-20261224-01'; subscriptionId = $script:SubId; location = 'eastus2'; status = 'succeeded'; startedAtUtc = '2026-12-24T04:01:00Z'; completedAtUtc = '2026-12-24T04:02:00Z' },
            [ordered]@{ stage = 'sharedServices'; deploymentName = 'avdlab-sharedServices-lab-20261224-01'; subscriptionId = $script:SubId; location = 'eastus2'; status = 'succeeded'; startedAtUtc = '2026-12-24T04:02:00Z'; completedAtUtc = '2026-12-24T04:03:00Z' },
            [ordered]@{ stage = 'standard'; deploymentName = 'avdlab-standard-lab-20261224-01'; subscriptionId = $script:SubId; location = 'eastus2'; status = 'succeeded'; startedAtUtc = '2026-12-24T04:03:00Z'; completedAtUtc = '2026-12-24T04:04:00Z' }
        )
        $seeded = New-ChaosSignedCheckpoint -CheckpointPath $cpPath -HmacDir $hmacDir -Config $cfg -RepoRoot $script:C5Repo.RepoRoot -Stages $stages `
            -Outputs @{
                hostPoolResourceId  = "/subscriptions/$($script:SubId)/resourceGroups/rg-hp/providers/Microsoft.DesktopVirtualization/hostPools/hp-1"
                subnetResourceIds   = @("/subscriptions/$($script:SubId)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-hp")
                virtualMachineNames = @('avdsh-0', 'avdsh-1')
            }

        $bundle = Get-DeployContract -RepoRoot $script:C5Repo.RepoRoot
        $readBack = Read-DeployJsonSafe -Path $cpPath
        (Test-DeployJsonSchema -Data $readBack -Schema $bundle.CheckpointSchema).Valid | Should -BeTrue

        $ctx = New-ChaosAzContext
        $pinFn = { param($s, $t, $c) return $ctx }
        Mock -ModuleName FederalAvdDeploy Get-AzSubscriptionDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        $res = Resume-FederalAvdDeploy -CheckpointPath $cpPath -TenantId $script:TenantId -ApprovedSubscriptions @($script:SubId) `
            -Unattended -ApproveEstimate 5000 -ApproveEstimateDigest $seeded.Estimate.EstimateDigest `
            -GoBatchRef 'go batch chaos-01 $5000.00' -HmacKeyDirectory $hmacDir -PinContextFn $pinFn -RepoRoot $script:C5Repo.RepoRoot
        $res.ExitCode | Should -Be 0
    }

    It 'generates 10,000 unique New-RandomLabRunId values and 10,000 unique temp-file suffixes' {
        $rx = Get-DeployContractRegex -Name 'labRunId' -RepoRoot $script:RepoRoot
        $counts = InModuleScope FederalAvdDeploy -Parameters @{ Rx = $rx } {
            $idSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            $suffixSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

            for ($i = 0; $i -lt 10000; $i++) {
                $id = New-RandomLabRunId -Prefix 'lab'
                if (-not $Rx.IsMatch($id)) { throw "Generated invalid labRunId '$id'" }
                [void]$idSet.Add($id)

                $suf = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(8)).ToLowerInvariant()
                [void]$suffixSet.Add(".tmp.$suf.staging")
            }

            [pscustomobject]@{ IdCount = $idSet.Count; SuffixCount = $suffixSet.Count }
        }

        $counts.IdCount | Should -Be 10000
        $counts.SuffixCount | Should -Be 10000
    }
}

Describe 'PR 407 Red-Team Regression Guards (H1, H2, M3, M5, L1)' {
    BeforeAll {
        $script:RtSub = '11111111-1111-1111-1111-111111111111'
        $script:RtOtherSub = '99999999-9999-9999-9999-999999999999'
        $script:RtTenant = '22222222-2222-2222-2222-222222222222'
        $script:RtRepo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    }

    It 'H1: persists created RGs, KVs, and HSMs into checkpoint even when Update-AzTag throws' {
        Mock -ModuleName FederalAvdDeploy Update-AzTag { throw 'Simulated 429 tag failure' }
        $ctx = [pscustomobject]@{
            Subscription = [pscustomobject]@{ Id = $script:RtSub }
            Tenant       = [pscustomobject]@{ Id = $script:RtTenant }
            Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
        }
        $cpData = [ordered]@{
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
        $rg1 = "/subscriptions/$($script:RtSub)/resourceGroups/rg-rt-1"
        $kv1 = "$rg1/providers/Microsoft.KeyVault/vaults/kv-rt-1"
        $hsm1 = "$rg1/providers/Microsoft.KeyVault/managedHSMs/hsm-rt-1"
        $captured = [pscustomobject]@{
            CreatedResourceGroups = @($rg1)
            TaggedOwnedResources  = @($kv1, $hsm1)
            RoleAssignmentIds     = @()
            RoleDefinitionIds     = @()
            PolicyAssignmentIds   = @()
            PolicyDefinitionIds   = @()
            LocksCreated          = @()
            KeyVaults             = @([ordered]@{ resourceId = $kv1; name = 'kv-rt-1'; location = ''; subscriptionId = $script:RtSub })
            ManagedHsms           = @([ordered]@{ resourceId = $hsm1; name = 'hsm-rt-1'; location = ''; subscriptionId = $script:RtSub })
        }
        {
            InModuleScope FederalAvdDeploy -Parameters @{ Cp = $cpData; Cap = $captured; Ctx = $ctx } {
                Merge-CapturedResourcesIntoCheckpoint -CheckpointData $Cp -Captured $Cap `
                    -TagPayload @{ 'avdops-lab-run' = 'lab-rt-1' } -PinnedContext $Ctx -DefaultLocation 'eastus2' -TagResources
            }
        } | Should -Throw '*429*'
        @($cpData['createdResourceGroups']) | Should -Contain $rg1
        @($cpData['keyVaults']).Count | Should -Be 1
        @($cpData['managedHsms']).Count | Should -Be 1
    }

    It 'H2: redacts and blocks case-variant user home paths and lowercase PEM headers' {
        $samples = @(
            'c:\users\alice\notes.txt',
            '/USERS/alice/secret.txt',
            ('-----begin ' + 'private key-----')
        )
        foreach ($s in $samples) {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($s)
            { Assert-PublicRedactedBytes -Bytes $bytes -RepoRoot $script:RtRepo -ContextLabel 'rt-h2' } | Should -Throw
        }
        $redPath = ConvertTo-PublicRedactedText -Text 'c:\users\alice\doc.txt and /USERS/bob/doc.txt' -RepoRoot $script:RtRepo
        $redPath.Text | Should -Not -Match 'alice|bob'
        $bytesRed = [System.Text.Encoding]::UTF8.GetBytes($redPath.Text)
        { Assert-PublicRedactedBytes -Bytes $bytesRed -RepoRoot $script:RtRepo -ContextLabel 'rt-h2-clean' } | Should -Not -Throw

        $maskedPem = Protect-DeploySecrets -InputText "-----begin rsa private key-----`nabc`n-----end rsa private key-----"
        $maskedPem | Should -Not -Match 'begin rsa private key'
        $maskedPem | Should -Be '<secret>'
    }

    It 'M3: fails closed when createdResourceGroups exceeds 100 while preserving first 100' {
        $ctx = [pscustomobject]@{
            Subscription = [pscustomobject]@{ Id = $script:RtSub }
            Tenant       = [pscustomobject]@{ Id = $script:RtTenant }
            Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
        }
        $cpData = [ordered]@{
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
        $rgs = @(0..100 | ForEach-Object { "/subscriptions/$($script:RtSub)/resourceGroups/rg-cap-$_" })
        $captured = [pscustomobject]@{
            CreatedResourceGroups = $rgs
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
            InModuleScope FederalAvdDeploy -Parameters @{ Cp = $cpData; Cap = $captured; Ctx = $ctx } {
                Merge-CapturedResourcesIntoCheckpoint -CheckpointData $Cp -Captured $Cap `
                    -TagPayload @{ 'avdops-lab-run' = 'lab-rt-cap' } -PinnedContext $Ctx -DefaultLocation 'eastus2'
            }
        } | Should -Throw '*createdResourceGroups exceeded schema cap (100)*'
        @($cpData['createdResourceGroups']).Count | Should -Be 100
    }

    It 'M5: rejects wrong resource type or unapproved subscription in existingSubnetResourceId' {
        $stageDir = Join-Path $TestDrive 'rt-m5'
        New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
        $baseCfg = @{
            subscriptionId           = $script:RtSub
            tenantId                 = $script:RtTenant
            approvedSubscriptions    = @($script:RtSub)
            location                 = 'eastus2'
            cloud                    = 'commercial'
            identifier               = 'avdlab'
            virtualMachineNamePrefix = 'avdsh'
            identitySolution         = 'EntraKerberos-CloudOnly'
            labRunId                 = 'lab-rt-m5'
            teardownDeadlineUtc      = [DateTimeOffset]::UtcNow.AddDays(2).ToString('yyyy-MM-ddTHH:mm:ssZ')
            isLab                    = $true
        }
        $badTypeCfg = $baseCfg.Clone()
        $badTypeCfg['existingSubnetResourceId'] = "/subscriptions/$($script:RtSub)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1"
        { New-InertParametersFile -Stage 'standard' -Config $badTypeCfg -StagingDirectory $stageDir -RepoRoot $script:RtRepo } | Should -Throw '*virtualNetworks/subnets*'

        $badSubCfg = $baseCfg.Clone()
        $badSubCfg['existingSubnetResourceId'] = "/subscriptions/$($script:RtOtherSub)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1/subnets/snet-1"
        { New-InertParametersFile -Stage 'standard' -Config $badSubCfg -StagingDirectory $stageDir -RepoRoot $script:RtRepo } | Should -Throw '*subscription*'
    }

    It 'L1: clamps far-future Retry-After HTTP date to 5s without OverflowException' {
        $slept = [System.Collections.Generic.List[int]]::new()
        $farDate = [DateTimeOffset]::new(9999, 12, 31, 23, 59, 59, [TimeSpan]::Zero)
        $handler = [AvdOps.ChaosMockHttpHandler]::new()
        $r1 = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::TooManyRequests)
        $r1.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new($farDate)
        $r1.Content = [System.Net.Http.StringContent]::new('{}', [System.Text.Encoding]::UTF8, 'application/json')
        $r2 = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
        $r2.Content = [System.Net.Http.StringContent]::new('{"Items":[{"currencyCode":"USD","isPrimaryMeterRegion":true,"retailPrice":0.25,"unitOfMeasure":"1 Hour","tierMinimumUnits":0}],"NextPageLink":null}', [System.Text.Encoding]::UTF8, 'application/json')
        $handler.Responses.Enqueue($r1)
        $handler.Responses.Enqueue($r2)

        $sleepFn = { param($sec) $slept.Add([int]$sec) }
        $clockFn = { return [DateTimeOffset]::new(2026, 12, 24, 12, 0, 0, [TimeSpan]::Zero) }
        $cfg = @{
            cloud               = 'commercial'
            location            = 'eastus2'
            path                = 'poc'
            sessionHostCount    = 1
            virtualMachineSize  = 'Standard_D4ads_v5'
            deployFSLogixStorage = $false
            enableMonitoring    = $false
        }
        $null = Get-DeployPrices -Config $cfg -LivePricing -HttpHandler $handler -SleepFn $sleepFn -ClockFn $clockFn -RepoRoot $script:RtRepo
        $slept.Count | Should -BeGreaterOrEqual 1
        $slept[0] | Should -Be 5
    }
}
