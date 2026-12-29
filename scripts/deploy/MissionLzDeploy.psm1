# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0

Set-StrictMode -Version Latest

Import-Module -Name (Join-Path $PSScriptRoot 'FederalAvdDeploy.psm1') -ErrorAction Stop

#region Constants & Contract Loading

$script:MissionLzPinnedRepoUrl = 'https://github.com/Azure/missionlz'
$script:MissionLzPinnedSha40 = '31545b31b8ba08c6acc35e2114f68864917c5e38'

$script:MissionLzSecretParamNames = @(
    'addsAdministratorPassword',
    'addsSafeModeAdminPassword',
    'windowsVmAdminPassword',
    'linuxVmAdminPasswordOrKey',
    'sharedKey'
)

$script:MissionLz15PrivateDnsZoneKeys = @(
    'agentSvc',
    'azureAutomation',
    'websites',
    'websitesScm',
    'avdFeed',
    'avdGlobalFeed',
    'file',
    'queue',
    'table',
    'blob',
    'vault',
    'monitor',
    'ods',
    'oms',
    'sql'
)

$script:MissionLzDefaultRequiredProviders = @(
    'Microsoft.Network',
    'Microsoft.Compute',
    'Microsoft.Storage',
    'Microsoft.KeyVault',
    'Microsoft.OperationalInsights',
    'Microsoft.Insights',
    'Microsoft.ManagedIdentity',
    'Microsoft.Authorization',
    'Microsoft.PolicyInsights',
    'Microsoft.Security',
    'Microsoft.Resources'
)

$script:MissionLzTeardownSteps = @('M.1', 'M.2', 'M.3', 'M.4', 'M.5', 'M.6', 'M.7', 'M.8')

$script:MissionLzRxOpts = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
$script:MissionLzRxTimeout = [timespan]::FromMilliseconds(100)
$script:MissionLzGuidRx = [regex]::new('\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzSha40Rx = [regex]::new('\A[0-9a-f]{40}\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzIdentifierRx = [regex]::new('\A[a-z0-9]{1,5}\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzIpv4Rx = [regex]::new('\A(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzFqdnRx = [regex]::new('\A(?=.{3,253}\z)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzKvNameRx = [regex]::new('\A[a-zA-Z](?!.*--)[a-zA-Z0-9-]{1,22}[a-zA-Z0-9]\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzSecretNameRx = [regex]::new('\A[a-zA-Z0-9-]{1,127}\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
$script:MissionLzGoBatchRx = [regex]::new('\Ago batch [A-Za-z0-9._-]+ \$([0-9]+(?:\.[0-9]{1,2})?)(?: ([0-9a-f]{64}))?\z', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)

function Get-MissionLzRepoRoot {
    param([string]$RepoRoot)
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        return [System.IO.Path]::GetFullPath($RepoRoot)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
}

function Resolve-MlzContractLayout {
    param(
        [string]$RepoRoot,
        [string]$ContractRoot
    )
    if (-not [string]::IsNullOrWhiteSpace($ContractRoot)) {
        $cRoot = Assert-SafeLocalPath -Path $ContractRoot -Purpose 'ContractRoot'
        if (-not (Test-Path -LiteralPath $cRoot -PathType Container)) {
            throw "ContractRoot directory not found: $cRoot"
        }
        $cItem = Get-Item -LiteralPath $cRoot -Force
        if ($cItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink/reparse point ContractRoot: $cRoot"
        }
        $siteDeploy = Join-Path $cRoot 'site/deploy'
        if (Test-Path -LiteralPath $siteDeploy -PathType Container) {
            $sdItem = Get-Item -LiteralPath $siteDeploy -Force
            if ($sdItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "Refusing symlink/reparse point ContractRoot site/deploy: $siteDeploy"
            }
            return [pscustomobject]@{
                IsContractRoot = $true
                RepoRoot       = $cRoot
                DeployDir      = [System.IO.Path]::GetFullPath($siteDeploy)
                PricingDir     = [System.IO.Path]::GetFullPath((Join-Path $cRoot 'data/pricing'))
            }
        }
        return [pscustomobject]@{
            IsContractRoot = $true
            RepoRoot       = $cRoot
            DeployDir      = $cRoot
            PricingDir     = $cRoot
        }
    }
    $root = Assert-SafeLocalPath -Path (Get-MissionLzRepoRoot -RepoRoot $RepoRoot) -Purpose 'RepoRoot'
    $siteDeploy = Join-Path $root 'site/deploy'
    if (Test-Path -LiteralPath $siteDeploy -PathType Container) {
        return [pscustomobject]@{
            IsContractRoot = $false
            RepoRoot       = $root
            DeployDir      = [System.IO.Path]::GetFullPath($siteDeploy)
            PricingDir     = [System.IO.Path]::GetFullPath((Join-Path $root 'data/pricing'))
        }
    }
    $contractsDir = Join-Path $root 'contracts'
    $contractsDeploy = Join-Path $contractsDir 'deploy'
    if (Test-Path -LiteralPath $contractsDeploy -PathType Container) {
        foreach ($checkDir in @($contractsDir, $contractsDeploy)) {
            $dirItem = Get-Item -LiteralPath $checkDir -Force
            if ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "Refusing symlink/reparse point vendored contracts directory: $checkDir"
            }
        }
        return [pscustomobject]@{
            IsContractRoot = $false
            RepoRoot       = $root
            DeployDir      = [System.IO.Path]::GetFullPath($contractsDeploy)
            PricingDir     = [System.IO.Path]::GetFullPath($contractsDeploy)
        }
    }
    return [pscustomobject]@{
        IsContractRoot = $false
        RepoRoot       = $root
        DeployDir      = [System.IO.Path]::GetFullPath($siteDeploy)
        PricingDir     = [System.IO.Path]::GetFullPath((Join-Path $root 'data/pricing'))
    }
}

function Assert-MlzJsonLockValid {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$LockPath
    )
    $tFull = Assert-SafeLocalPath -Path $TargetPath -Purpose 'ContractFile'
    $lFull = Assert-SafeLocalPath -Path $LockPath -Purpose 'ContractLockFile'
    if (-not (Test-Path -LiteralPath $tFull -PathType Leaf) -or -not (Test-Path -LiteralPath $lFull -PathType Leaf)) {
        throw "E_CONTRACT_INTEGRITY: target '$tFull' and lockfile '$lFull' must both be present."
    }
    $tItem = Get-Item -LiteralPath $tFull -Force
    if ($tItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "E_CONTRACT_INTEGRITY: refusing symlink/reparse point contract file '$tFull'."
    }
    $lItem = Get-Item -LiteralPath $lFull -Force
    if ($lItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "E_CONTRACT_INTEGRITY: refusing symlink/reparse point lockfile '$lFull'."
    }
    $lock = Read-DeployJsonSafe -Path $lFull
    if ($lock -isnot [System.Collections.IDictionary] -or ([string]$lock['schema'] -cne 'avd-pricing-catalog-lock/v1')) {
        throw "E_CONTRACT_INTEGRITY: invalid lockfile schema in '$lFull' (expected avd-pricing-catalog-lock/v1)."
    }
    $expectedSha = [string]$lock['rawLfSha256']
    if ($expectedSha -cnotmatch '\Asha256:[0-9a-f]{64}\z') {
        throw "E_CONTRACT_INTEGRITY: lockfile '$lFull' missing valid rawLfSha256."
    }
    $rawExpectedBytes = $lock['bytes']
    if ($null -eq $rawExpectedBytes -or $rawExpectedBytes -is [bool] -or $rawExpectedBytes -is [string] -or ([decimal]$rawExpectedBytes -ne [math]::Truncate([decimal]$rawExpectedBytes)) -or [int64]$rawExpectedBytes -le 0) {
        throw "E_CONTRACT_INTEGRITY: lockfile '$lFull' missing valid positive integer bytes."
    }
    $expectedBytes = [int64]$rawExpectedBytes
    $rawBytes = [System.IO.File]::ReadAllBytes($tFull)
    if ([System.Array]::IndexOf($rawBytes, [byte]0x0D) -ge 0) {
        throw "E_CONTRACT_INTEGRITY: '$tFull' contains CR bytes; LF-only UTF-8 required."
    }
    if ($rawBytes.LongLength -ne $expectedBytes) {
        throw "E_CONTRACT_INTEGRITY: '$tFull' byte length mismatch (actual=$($rawBytes.LongLength) lock=$expectedBytes)."
    }
    $actualHashBytes = [System.Security.Cryptography.SHA256]::HashData($rawBytes)
    $actualSha = 'sha256:' + ([System.Convert]::ToHexString($actualHashBytes)).ToLowerInvariant()
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    if (-not [System.Security.Cryptography.CryptographicOperations]::FixedTimeEquals($utf8.GetBytes($actualSha), $utf8.GetBytes($expectedSha))) {
        throw "E_CONTRACT_INTEGRITY: '$tFull' rawLfSha256 mismatch (actual=$actualSha lock=$expectedSha)."
    }
}

function Get-MlzFedRootSplat {
    param(
        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$CommandName = 'Test-ArmResourceIdSemantic'
    )
    $splat = @{}
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) { $splat['RepoRoot'] = $RepoRoot }
    if (-not [string]::IsNullOrWhiteSpace($ContractRoot)) {
        $cmd = Get-Command -Name $CommandName -ErrorAction SilentlyContinue
        if ($null -ne $cmd -and $cmd.Parameters.ContainsKey('ContractRoot')) {
            $splat['ContractRoot'] = $ContractRoot
        }
    }
    return $splat
}

$script:CachedMlzContractBundle = $null

function Get-MissionLzContract {
    [CmdletBinding()]
    param(
        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$ContractPath,
        [string]$RetailPricesPath,
        [string]$SnapshotPath,
        [switch]$ForceReload
    )

    $layout = Resolve-MlzContractLayout -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $root = $layout.RepoRoot
    $deployDir = $layout.DeployDir

    $defaultCPath = Join-Path $deployDir 'missionlz-contract.json'
    $cLockPath = Join-Path $deployDir 'missionlz-contract.lock.json'
    $defaultPPath = Join-Path $deployDir 'missionlz-retail-prices.snapshot.json'
    $pLockPath = Join-Path $deployDir 'missionlz-retail-prices.lock.json'

    $cPath = if (-not [string]::IsNullOrWhiteSpace($ContractPath)) { [System.IO.Path]::GetFullPath($ContractPath) } else { $defaultCPath }
    $pPath = if (-not [string]::IsNullOrWhiteSpace($RetailPricesPath)) { [System.IO.Path]::GetFullPath($RetailPricesPath) } else { $defaultPPath }
    $sPath = if (-not [string]::IsNullOrWhiteSpace($SnapshotPath)) { [System.IO.Path]::GetFullPath($SnapshotPath) } else { Join-Path $deployDir 'missionlz-schema-snapshot.json' }
    $cfgSchemaPath = Join-Path $deployDir 'missionlz-config.schema.json'
    $cpSchemaPath = Join-Path $deployDir 'missionlz-checkpoint.schema.json'
    $cafSchemaPath = Join-Path $deployDir 'caf-binding.schema.json'

    $pathCmp = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    if ([string]::Equals($cPath, $defaultCPath, $pathCmp)) {
        if ($layout.IsContractRoot -or (Test-Path -LiteralPath $cPath -PathType Leaf) -or (Test-Path -LiteralPath $cLockPath -PathType Leaf)) {
            Assert-MlzJsonLockValid -TargetPath $cPath -LockPath $cLockPath
        }
    }
    if ([string]::Equals($pPath, $defaultPPath, $pathCmp)) {
        if ($layout.IsContractRoot -or (Test-Path -LiteralPath $pPath -PathType Leaf) -or (Test-Path -LiteralPath $pLockPath -PathType Leaf)) {
            Assert-MlzJsonLockValid -TargetPath $pPath -LockPath $pLockPath
        }
    }
    if ($layout.IsContractRoot) {
        foreach ($reqSchema in @($cfgSchemaPath, $cpSchemaPath, $cafSchemaPath)) {
            if (-not (Test-Path -LiteralPath $reqSchema -PathType Leaf)) {
                throw "E_CONTRACT_INTEGRITY: required schema missing under ContractRoot: $reqSchema"
            }
        }
    }

    # Reparse-point check on all referenced files BEFORE checking cache
    $stampParts = [System.Collections.Generic.List[string]]::new()
    foreach ($fp in @($cPath, $pPath, $sPath, $cfgSchemaPath, $cpSchemaPath, $cafSchemaPath)) {
        if (Test-Path -LiteralPath $fp -PathType Leaf) {
            $fi = Get-Item -LiteralPath $fp -Force
            if ($fi.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "E_CONTRACT_INTEGRITY: refusing symlink/reparse point contract/schema file '$fp'."
            }
            $stampParts.Add("${fp}:$($fi.LastWriteTimeUtc.Ticks):$($fi.Length)")
        }
        else {
            $stampParts.Add("${fp}:missing")
        }
    }
    $cacheKey = "$deployDir|$($stampParts -join '|')"
    if (-not $ForceReload -and $null -ne $script:CachedMlzContractBundle -and $script:CachedMlzContractBundle.PSObject.Properties['CacheKey'] -and [string]::Equals([string]$script:CachedMlzContractBundle.CacheKey, $cacheKey, $pathCmp)) {
        return $script:CachedMlzContractBundle
    }

    $contract = if (Test-Path -LiteralPath $cPath -PathType Leaf) { Read-DeployJsonSafe -Path $cPath -MaxDepth 24 } else { $null }
    $retailPrices = if (Test-Path -LiteralPath $pPath -PathType Leaf) { Read-DeployJsonSafe -Path $pPath -MaxDepth 24 } else { $null }
    $snapshot = if (Test-Path -LiteralPath $sPath -PathType Leaf) { Read-DeployJsonSafe -Path $sPath -MaxDepth 24 } else { $null }
    $cfgSchema = if (Test-Path -LiteralPath $cfgSchemaPath -PathType Leaf) { Read-DeployJsonSafe -Path $cfgSchemaPath -MaxDepth 24 } else { $null }
    $cpSchema = if (Test-Path -LiteralPath $cpSchemaPath -PathType Leaf) { Read-DeployJsonSafe -Path $cpSchemaPath -MaxDepth 24 } else { $null }
    $cafSchema = if (Test-Path -LiteralPath $cafSchemaPath -PathType Leaf) { Read-DeployJsonSafe -Path $cafSchemaPath -MaxDepth 24 } else { $null }

    $bundle = [pscustomobject]@{
        RepoRoot         = $root
        ContractRoot     = $ContractRoot
        DeployDir        = $deployDir
        CacheKey         = $cacheKey
        Contract         = $contract
        RetailPrices     = $retailPrices
        Snapshot         = $snapshot
        ConfigSchema     = $cfgSchema
        CheckpointSchema = $cpSchema
        CafBindingSchema = $cafSchema
    }
    $script:CachedMlzContractBundle = $bundle
    return $bundle
}

#endregion

#region Pure Networking, Sanitization & Validation Helpers

function ConvertFrom-MlzIpv4CidrStrict {
    param([string]$Cidr)
    if ([string]::IsNullOrWhiteSpace($Cidr)) { return $null }
    $trimmed = $Cidr.Trim()
    if ($trimmed -notmatch '\A(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})/(\d{1,2})\z') { return $null }
    $o1 = [int]$Matches[1]; $o2 = [int]$Matches[2]; $o3 = [int]$Matches[3]; $o4 = [int]$Matches[4]; $p = [int]$Matches[5]
    if ($o1 -gt 255 -or $o2 -gt 255 -or $o3 -gt 255 -or $o4 -gt 255 -or $p -lt 0 -or $p -gt 32) { return $null }
    [uint64]$addr = ([uint64]$o1 -shl 24) -bor ([uint64]$o2 -shl 16) -bor ([uint64]$o3 -shl 8) -bor [uint64]$o4
    [uint64]$size = if ($p -eq 0) { [uint64]0x100000000 } else { [uint64]1 -shl (32 - $p) }
    [uint64]$hostMask = $size - 1
    if (($addr -band $hostMask) -ne 0) { return $null }
    return [pscustomobject]@{
        Cidr   = $trimmed
        Addr   = $addr
        End    = ($addr + $size - 1)
        Prefix = $p
        Size   = $size
    }
}

function ConvertTo-MlzIpv4String {
    param([uint64]$Addr)
    $o1 = ($Addr -shr 24) -band 255
    $o2 = ($Addr -shr 16) -band 255
    $o3 = ($Addr -shr 8) -band 255
    $o4 = $Addr -band 255
    return "$o1.$o2.$o3.$o4"
}

function Get-MlzCidrHost {
    param(
        [Parameter(Mandatory)][string]$Cidr,
        [Parameter(Mandatory)][int]$HostIndex
    )
    $parsed = ConvertFrom-MlzIpv4CidrStrict -Cidr $Cidr
    if ($null -eq $parsed) { throw "Invalid CIDR '$Cidr'." }
    if ($HostIndex -lt 0 -or [uint64]$HostIndex -ge $parsed.Size) {
        throw "HostIndex $HostIndex out of range for CIDR '$Cidr'."
    }
    return ConvertTo-MlzIpv4String -Addr ($parsed.Addr + [uint64]$HostIndex)
}

function Test-MlzCidrOverlap {
    param(
        [Parameter(Mandatory)][string]$CidrA,
        [Parameter(Mandatory)][string]$CidrB
    )
    $a = ConvertFrom-MlzIpv4CidrStrict -Cidr $CidrA
    $b = ConvertFrom-MlzIpv4CidrStrict -Cidr $CidrB
    if ($null -eq $a -or $null -eq $b) { return $true }
    return ($a.Addr -le $b.End) -and ($b.Addr -le $a.End)
}

function Test-MlzCidrContains {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Helper name preserved for parity with avd-ops@544e096b.')]
    param(
        [Parameter(Mandatory)][string]$OuterCidr,
        [Parameter(Mandatory)][string]$InnerCidr
    )
    $outer = ConvertFrom-MlzIpv4CidrStrict -Cidr $OuterCidr
    $inner = ConvertFrom-MlzIpv4CidrStrict -Cidr $InnerCidr
    if ($null -eq $outer -or $null -eq $inner) { return $false }
    return ($inner.Addr -ge $outer.Addr) -and ($inner.End -le $outer.End)
}

function Test-MlzRfc1918Ipv4 {
    param([string]$IpAddress)
    if ([string]::IsNullOrWhiteSpace($IpAddress)) { return $false }
    if (-not $script:MissionLzIpv4Rx.IsMatch($IpAddress.Trim())) { return $false }
    return (Test-Rfc1918Cidr -Cidr ($IpAddress.Trim() + '/32'))
}

function Test-MlzPublicIpv4 {
    param([string]$IpAddress)
    if ([string]::IsNullOrWhiteSpace($IpAddress)) { return $false }
    $t = $IpAddress.Trim()
    if (-not $script:MissionLzIpv4Rx.IsMatch($t)) { return $false }
    $parts = $t -split '\.'
    $a = [int]$parts[0]; $b = [int]$parts[1]
    if ($a -eq 0 -or $a -eq 10 -or $a -eq 127 -or $a -ge 224) { return $false }
    if ($a -eq 100 -and $b -ge 64 -and $b -le 127) { return $false }
    if ($a -eq 169 -and $b -eq 254) { return $false }
    if ($a -eq 172 -and $b -ge 16 -and $b -le 31) { return $false }
    if ($a -eq 192 -and $b -eq 168) { return $false }
    if ($t -eq '168.63.129.16') { return $false }
    return $true
}

function Test-MlzSshPublicKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $trimmed = $Value.Trim()
    if ($trimmed -match '-----BEGIN .*PRIVATE KEY-----') { return $false }
    if ($trimmed -match '[\r\n]') { return $false }
    return ($trimmed -match '\A(?:ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(?:256|384|521))\s+[A-Za-z0-9+/=]{32,}(?:\s+\S+)?\z')
}

function ConvertTo-MlzSanitizedRationale {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [int]$MinRunes = 10,
        [int]$MaxRunes = 500,
        [string]$ParameterName = 'ForceRationale'
    )
    if ($null -eq $Text) { $Text = '' }
    # Strip ANSI CSI/OSC sequences, C0/C1 control chars, zero-width & bidi overrides
    $clean = [regex]::Replace($Text, '\x1B\[[0-9;?]*[ -/]*[@-~]', '', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
    $clean = [regex]::Replace($clean, '\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)', '', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
    $clean = [regex]::Replace($clean, '[\x00-\x1F\x7F-\x9F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]', '', $script:MissionLzRxOpts, $script:MissionLzRxTimeout)
    $clean = $clean.Trim()
    $runeCount = 0
    foreach ($rune in $clean.EnumerateRunes()) { $runeCount++ }
    if ($runeCount -lt $MinRunes -or $runeCount -gt $MaxRunes) {
        throw "$ParameterName must be between $MinRunes and $MaxRunes Unicode runes after control/ANSI/bidi stripping (got $runeCount)."
    }
    return $clean
}

function Get-MlzTargetSubscriptions {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Helper name preserved for parity with avd-ops@544e096b.')]
    param([System.Collections.IDictionary]$Config)
    $hubSub = [string]$Config['hubSubscriptionId']
    $opsSub = if ($Config.Contains('operationsSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['operationsSubscriptionId'])) { [string]$Config['operationsSubscriptionId'] } else { $hubSub }
    $svcsSub = if ($Config.Contains('sharedServicesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['sharedServicesSubscriptionId'])) { [string]$Config['sharedServicesSubscriptionId'] } else { $hubSub }
    $idSub = if ($Config.Contains('identitySubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['identitySubscriptionId'])) { [string]$Config['identitySubscriptionId'] } else { $hubSub }

    $unique = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $candidates = [System.Collections.Generic.List[string]]::new()
    $candidates.Add($hubSub)
    $candidates.Add($opsSub)
    $candidates.Add($svcsSub)
    if ($Config.Contains('deployIdentity') -and $Config['deployIdentity'] -eq $true) {
        $candidates.Add($idSub)
    }
    foreach ($s in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($s) -and $seen.Add($s.Trim())) {
            $unique.Add($s.Trim())
        }
    }
    return [pscustomobject]@{
        Hub            = $hubSub
        Operations     = $opsSub
        SharedServices = $svcsSub
        Identity       = $idSub
        Unique         = @($unique.ToArray())
        IsSingleSub    = ($unique.Count -le 1)
    }
}

function Get-MlzContextForSubscription {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][hashtable]$PinnedContexts
    )
    foreach ($k in $PinnedContexts.Keys) {
        if ([string]$k -ieq $SubscriptionId) { return $PinnedContexts[$k] }
    }
    return $null
}

function Assert-MlzNoReparsePointInSubtree {
    param(
        [Parameter(Mandatory)][string]$BasePath,
        [Parameter(Mandatory)][string]$TargetPath,
        [System.Collections.Generic.HashSet[string]]$CheckedPaths
    )
    $baseFull = [System.IO.Path]::GetFullPath($BasePath).TrimEnd('\', '/')
    $cur = [System.IO.Path]::GetFullPath($TargetPath)
    while ($true) {
        if ($null -ne $CheckedPaths -and $CheckedPaths.Contains($cur)) { break }
        if (Test-Path -LiteralPath $cur) {
            $item = Get-Item -LiteralPath $cur -Force
            if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "Refusing symlink/reparse point inside MissionLZ checkout: $cur"
            }
        }
        if ($null -ne $CheckedPaths) { [void]$CheckedPaths.Add($cur) }
        if ($cur.TrimEnd('\', '/') -ieq $baseFull) { break }
        $parent = Split-Path -Parent $cur
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -ieq $cur) { break }
        $cur = $parent
    }
}

function Unwrap-MlzObjectForJsonInternal {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@544e096b.')]
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [psobject] -and $null -ne $Value.PSObject -and $null -ne $Value.PSObject.BaseObject -and $Value.PSObject.BaseObject -isnot [pscustomobject]) {
        $Value = $Value.PSObject.BaseObject
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $out = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
        foreach ($k in $Value.Keys) {
            $out[[string]$k] = Unwrap-MlzObjectForJsonInternal -Value $Value[$k]
        }
        return $out
    }
    if ($Value -is [System.Collections.IList]) {
        $arr = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) {
            $arr.Add((Unwrap-MlzObjectForJsonInternal -Value $item))
        }
        return ,$arr.ToArray()
    }
    if ($Value -is [psobject] -and $Value -is [pscustomobject]) {
        $objDict = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
        foreach ($p in $Value.PSObject.Properties) {
            $objDict[[string]$p.Name] = Unwrap-MlzObjectForJsonInternal -Value $p.Value
        }
        return $objDict
    }
    return $Value
}

function Save-MissionLzCheckpoint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$CheckpointData,
        [string]$OutputPath,
        [string]$HmacKeyDirectory
    )

    $cpFull = Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'MissionLzCheckpointPath'
    $baseDir = if (-not [string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath } else { Split-Path -Parent $cpFull }
    [void](New-HardenedDirectory -Path $baseDir)

    $forHmac = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
    foreach ($k in $CheckpointData.Keys) {
        if ($k -ne 'checkpointHmac') {
            $forHmac[$k] = $CheckpointData[$k]
        }
    }
    $hmac = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $forHmac) -KeyDirectory $HmacKeyDirectory -CreateKeyIfMissing
    $CheckpointData['checkpointHmac'] = $hmac
    $plainCp = Unwrap-MlzObjectForJsonInternal -Value $CheckpointData
    $json = [System.Text.Json.JsonSerializer]::Serialize($plainCp, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
    [void](Write-AtomicHardenedFile -Path $cpFull -Content $json -BaseDirectory $baseDir)
    return $cpFull
}

function Assert-MissionLzCheckpointIntegrity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$CheckpointData,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [string]$HmacKeyDirectory
    )

    [void](Test-DeployCheckpointHmac -CheckpointData $CheckpointData -HmacKeyDirectory $HmacKeyDirectory -ThrowOnFailure)

    if (-not $CheckpointData.Contains('resolvedConfig') -or $CheckpointData['resolvedConfig'] -isnot [System.Collections.IDictionary]) {
        throw 'MissionLZ checkpoint missing resolvedConfig.'
    }
    $cfg = $CheckpointData['resolvedConfig']
    if (-not $CheckpointData.Contains('resolvedConfigDigest') -or [string]::IsNullOrWhiteSpace([string]$CheckpointData['resolvedConfigDigest'])) {
        throw 'MissionLZ checkpoint missing resolvedConfigDigest.'
    }
    $expectedDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg)
    if (([string]$CheckpointData['resolvedConfigDigest']) -cne $expectedDigest) {
        throw 'MissionLZ checkpoint integrity check failed: resolvedConfigDigest mismatch.'
    }

    if (-not [string]::IsNullOrWhiteSpace($TenantId) -and ([string]$cfg['tenantId'] -ine $TenantId.Trim())) {
        throw "TenantId re-affirmation mismatch: supplied '$TenantId', checkpoint has '$($cfg['tenantId'])'."
    }
    if ($null -ne $ApprovedSubscriptions -and @($ApprovedSubscriptions).Count -gt 0) {
        $reaffirmed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($s in @($ApprovedSubscriptions)) {
            if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$reaffirmed.Add($s.Trim()) }
        }
        $subs = Get-MlzTargetSubscriptions -Config $cfg
        foreach ($ts in $subs.Unique) {
            if (-not $reaffirmed.Contains($ts)) {
                throw "Target subscription '$ts' from checkpoint is not in re-affirmed -ApprovedSubscriptions."
            }
        }
    }
    return $true
}

#endregion

#region 1. Checkout Pinning Verification

function Test-MissionLzCheckout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$MissionLzPath,
        [string]$RepoRoot,
        [string]$ContractRoot,
        [switch]$OfflineOnly
    )

    $bundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $pinnedSha = if ($null -ne $bundle.Contract -and $bundle.Contract.Contains('pinnedSha40')) {
        ([string]$bundle.Contract['pinnedSha40']).Trim().ToLowerInvariant()
    } else {
        $script:MissionLzPinnedSha40
    }
    if (-not $script:MissionLzSha40Rx.IsMatch($pinnedSha)) {
        throw "Invalid MissionLZ pinnedSha40 '$pinnedSha'."
    }

    $repoDir = Assert-SafeLocalPath -Path $MissionLzPath -Purpose 'MissionLzPath'
    if (-not (Test-Path -LiteralPath $repoDir -PathType Container)) {
        throw "Azure/missionlz checkout directory not found: $repoDir"
    }
    $dirItem = Get-Item -LiteralPath $repoDir -Force
    if ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Refusing symlink/reparse point MissionLZ checkout directory: $repoDir"
    }

    $gitEntry = Join-Path $repoDir '.git'
    if (-not (Test-Path -LiteralPath $gitEntry)) {
        throw "Missing .git directory in MissionLZ checkout: $repoDir"
    }
    $gitItem = Get-Item -LiteralPath $gitEntry -Force
    if (-not $gitItem.PSIsContainer -or ($gitItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "MissionLZ .git must be a real directory (not a gitdir file or reparse point): $gitEntry"
    }

    $nullDev = if ($IsWindows) { 'NUL' } else { '/dev/null' }
    $gitBase = @(
        '-c', "core.hooksPath=$nullDev",
        '-c', 'core.fsmonitor=false',
        '-c', 'core.useBuiltinFSMonitor=false',
        '-c', 'core.pager=cat',
        '-c', 'filter.lfs.process=',
        '-c', 'filter.lfs.smudge=',
        '-c', 'filter.lfs.required=false',
        '-c', 'credential.helper=',
        '-c', 'core.symlinks=false',
        '-c', 'submodule.recurse=false',
        '-c', 'fetch.recurseSubmodules=false',
        '-c', 'protocol.allow=never',
        '-c', 'protocol.https.allow=always',
        '-c', 'http.sslVerify=true'
    )

    $prevNoSys = $env:GIT_CONFIG_NOSYSTEM
    $prevGlobal = $env:GIT_CONFIG_GLOBAL
    $prevPrompt = $env:GIT_TERMINAL_PROMPT
    $head = ''
    try {
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_CONFIG_GLOBAL = $nullDev
        $env:GIT_TERMINAL_PROMPT = '0'

        $localCfg = @(& git -C $repoDir @gitBase config --local --list)
        if ($LASTEXITCODE -ne 0) { throw 'git config --local --list failed.' }
        foreach ($line in $localCfg) {
            if ($line -match '(?i)^(?:url\..*\.(?:insteadOf|pushInsteadOf)|filter\.|http\.extraHeader|http\..*proxy|include(?:if)?\.|credential\.|core\.sshCommand|core\.gitProxy|core\.askPass|alias\.)') {
                throw "Forbidden local git config detected in MissionLZ checkout: $line"
            }
        }

        $origin = (& git -C $repoDir @gitBase remote get-url origin)
        if ($LASTEXITCODE -ne 0) { throw 'git remote get-url origin failed.' }
        $originTrim = ([string]$origin).Trim()
        if ($originTrim -notmatch '\Ahttps://github\.com/Azure/missionlz(?:\.git)?\z') {
            throw "Unexpected MissionLZ origin remote: '$originTrim'."
        }

        $head = ([string](& git -C $repoDir @gitBase rev-parse HEAD)).Trim().ToLowerInvariant()
        if ($LASTEXITCODE -ne 0) { throw 'git rev-parse HEAD failed.' }

        if ($head -cne $pinnedSha) {
            if ($OfflineOnly) {
                throw "MissionLZ HEAD '$head' does not match pinned SHA '$pinnedSha'."
            }
            & git -C $repoDir @gitBase fetch --depth 1 origin $pinnedSha
            if ($LASTEXITCODE -ne 0) { throw "git fetch failed for $pinnedSha." }
            & git -C $repoDir @gitBase checkout --detach $pinnedSha --
            if ($LASTEXITCODE -ne 0) { throw "git checkout --detach failed for $pinnedSha." }
            $head = ([string](& git -C $repoDir @gitBase rev-parse HEAD)).Trim().ToLowerInvariant()
            if ($LASTEXITCODE -ne 0 -or $head -cne $pinnedSha) {
                throw "MissionLZ HEAD '$head' still mismatches pinned SHA '$pinnedSha' after fetch."
            }
        }

        $lsFlags = @(& git -C $repoDir @gitBase ls-files -v)
        if ($LASTEXITCODE -ne 0) { throw 'git ls-files -v failed.' }
        foreach ($entry in $lsFlags) {
            if ($entry -cmatch '^[hS] ') {
                throw "Disallowed git index flag (assume-unchanged/skip-worktree) detected: $entry"
            }
        }

        $statusGitArgs = if ($IsWindows) { @($gitBase + @('-c', 'core.autocrlf=input')) } else { $gitBase }
        $statusLines = @(& git -C $repoDir @statusGitArgs status --porcelain --ignored)
        if ($LASTEXITCODE -ne 0) { throw 'git status --porcelain --ignored failed.' }
        foreach ($st in $statusLines) {
            if ([string]::IsNullOrWhiteSpace($st)) { continue }
            if ($st -match '^!! (?:\.vscode/|\.DS_Store)$') { continue }
            throw "MissionLZ checkout is dirty or contains disallowed ignored path: $st"
        }

        $treeLines = @(& git -C $repoDir @gitBase ls-tree -r $pinnedSha)
        if ($LASTEXITCODE -ne 0) { throw 'git ls-tree -r failed.' }
        $blobEntries = [System.Collections.Generic.List[pscustomobject]]::new()
        $checkedReparsePaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($tl in $treeLines) {
            if ($tl -match '^(\d+)\s+blob\s+([0-9a-f]{40})\t(.+)$') {
                $expectedBlob = $Matches[2]
                $relPath = $Matches[3]
                if ($relPath -match '\.(?:ps1|psm1|json|bicep)\z' -or $relPath.StartsWith('src/')) {
                    if ($relPath.StartsWith('"') -or $relPath -match '[\r\n]') {
                        throw "Disallowed quoted or multiline path in MissionLZ tree: '$relPath'."
                    }
                    $diskPath = Join-Path $repoDir $relPath
                    Assert-MlzNoReparsePointInSubtree -BasePath $repoDir -TargetPath $diskPath -CheckedPaths $checkedReparsePaths
                    $blobEntries.Add([pscustomobject]@{
                        RelPath      = $relPath
                        ExpectedBlob = $expectedBlob
                    })
                }
            }
        }
        if ($blobEntries.Count -gt 0) {
            $rawHashes = @($blobEntries.RelPath | & git -C $repoDir @gitBase hash-object --stdin-paths)
            if ($LASTEXITCODE -ne 0 -or $rawHashes.Count -ne $blobEntries.Count) {
                throw "git hash-object --stdin-paths failed (exit=$LASTEXITCODE)."
            }
            $mismatchedIndices = [System.Collections.Generic.List[int]]::new()
            for ($i = 0; $i -lt $blobEntries.Count; $i++) {
                $actualBlob = ([string]$rawHashes[$i]).Trim().ToLowerInvariant()
                if ($actualBlob -cne $blobEntries[$i].ExpectedBlob) {
                    $mismatchedIndices.Add($i)
                }
            }
            if ($mismatchedIndices.Count -gt 0) {
                if ($IsWindows) {
                    $normPaths = @($mismatchedIndices | ForEach-Object { $blobEntries[$_].RelPath })
                    $normHashes = @($normPaths | & git -C $repoDir @gitBase -c core.autocrlf=input hash-object --stdin-paths)
                    if ($LASTEXITCODE -ne 0 -or $normHashes.Count -ne $mismatchedIndices.Count) {
                        throw "git hash-object -c core.autocrlf=input --stdin-paths failed."
                    }
                    for ($j = 0; $j -lt $mismatchedIndices.Count; $j++) {
                        $idx = $mismatchedIndices[$j]
                        $normBlob = ([string]$normHashes[$j]).Trim().ToLowerInvariant()
                        if ($normBlob -cne $blobEntries[$idx].ExpectedBlob) {
                            $rawBlob = ([string]$rawHashes[$idx]).Trim().ToLowerInvariant()
                            throw "Blob hash mismatch on '$($blobEntries[$idx].RelPath)' (expected $($blobEntries[$idx].ExpectedBlob), got $rawBlob)."
                        }
                    }
                }
                else {
                    $idx = $mismatchedIndices[0]
                    $rawBlob = ([string]$rawHashes[$idx]).Trim().ToLowerInvariant()
                    throw "Blob hash mismatch on '$($blobEntries[$idx].RelPath)' (expected $($blobEntries[$idx].ExpectedBlob), got $rawBlob)."
                }
            }
        }
    }
    finally {
        $env:GIT_CONFIG_NOSYSTEM = $prevNoSys
        $env:GIT_CONFIG_GLOBAL = $prevGlobal
        $env:GIT_TERMINAL_PROMPT = $prevPrompt
    }

    $stagePaths = [ordered]@{
        mlzCore    = 'src/mlz.json'
        natGateway = 'src/add-ons/nat-gateway/solution.json'
        vpnGateway = 'src/add-ons/virtual-network-gateway/solution.json'
    }
    if ($null -ne $bundle.Contract -and $bundle.Contract.Contains('stageTemplates') -and $bundle.Contract['stageTemplates'] -is [System.Collections.IDictionary]) {
        foreach ($stKey in @('mlzCore', 'natGateway', 'vpnGateway')) {
            if ($bundle.Contract['stageTemplates'].Contains($stKey)) {
                $entry = $bundle.Contract['stageTemplates'][$stKey]
                if ($entry -is [string] -and -not [string]::IsNullOrWhiteSpace($entry)) {
                    $stagePaths[$stKey] = $entry
                }
                elseif ($entry -is [System.Collections.IDictionary] -and $entry.Contains('path')) {
                    $stagePaths[$stKey] = [string]$entry['path']
                }
            }
        }
    }

    $verifiedTemplates = [ordered]@{}
    foreach ($stKey in $stagePaths.Keys) {
        $rel = [string]$stagePaths[$stKey]
        $full = Join-Path $repoDir $rel
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            throw "Missing pinned MissionLZ template '$rel' in '$repoDir'."
        }
        $tplJson = Read-DeployJsonSafe -Path $full -MaxBytes 4194304 -MaxDepth 64
        if ($tplJson -isnot [System.Collections.IDictionary] -or -not $tplJson.Contains('parameters') -or $tplJson['parameters'] -isnot [System.Collections.IDictionary]) {
            throw "MissionLZ template '$rel' missing top-level parameters dictionary."
        }
        if ($stKey -eq 'natGateway' -and -not $tplJson['parameters'].Contains('hubVirtualNetworkResourceId')) {
            throw "MissionLZ natGateway template '$rel' missing expected hubVirtualNetworkResourceId parameter."
        }
        if ($stKey -eq 'vpnGateway') {
            if (-not $tplJson['parameters'].Contains('sharedKey') -or ([string]$tplJson['parameters']['sharedKey']['type'] -ine 'securestring')) {
                throw "MissionLZ vpnGateway template '$rel' missing securestring sharedKey parameter."
            }
        }
        $verifiedTemplates[$stKey] = [pscustomobject]@{
            Stage        = $stKey
            RelativePath = $rel
            FullPath     = $full
            TemplateJson = $tplJson
        }
    }

    return [pscustomobject]@{
        Verified          = $true
        RepoPath          = $repoDir
        CommitSha         = $head
        VerifiedTemplates = $verifiedTemplates
    }
}

#endregion

#region 2. Config Validation

function Test-MissionLzConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [string]$RepoRoot,
        [string]$ContractRoot,
        [switch]$AllowExtendedDeadline,
        [string]$ExtendedDeadlineJustification,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [switch]$ThrowOnError
    )

    $bundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()

    # Schema validation if schema file is present
    if ($null -ne $bundle.ConfigSchema) {
        $schemaRes = Test-DeployJsonSchema -Data $Config -Schema $bundle.ConfigSchema
        if (-not $schemaRes.Valid) {
            foreach ($se in @($schemaRes.Errors)) {
                $errors.Add("Schema violation: $se")
            }
        }
    }

    # 1. Schema ID & pinned ref
    if (-not $Config.Contains('schema') -or [string]$Config['schema'] -cne 'missionlz-config/v1') {
        $errors.Add("Config.schema must equal 'missionlz-config/v1'.")
    }
    $expectedSha = if ($null -ne $bundle.Contract -and $bundle.Contract.Contains('pinnedSha40')) {
        ([string]$bundle.Contract['pinnedSha40']).Trim().ToLowerInvariant()
    } else { $script:MissionLzPinnedSha40 }
    if (-not $Config.Contains('missionLzRef') -or ([string]$Config['missionLzRef']).Trim().ToLowerInvariant() -cne $expectedSha) {
        $errors.Add("missionLzRef must match pinned 40-char SHA '$expectedSha'.")
    }

    # 2. Strict plaintext secret ban anywhere in Config (top-level or nested)
    $checkSecretsRecursive = $null
    $checkSecretsRecursive = {
        param($Node, [string]$PathPrefix)
        if ($Node -is [System.Collections.IDictionary]) {
            foreach ($k in $Node.Keys) {
                $ks = [string]$k
                if ($ks -ceq 'keyVaultSecretRefs') { continue }
                if ($script:MissionLzSecretParamNames -contains $ks) {
                    $errors.Add("Plaintext secret field '$PathPrefix$ks' is forbidden in missionlz-config.json; use keyVaultSecretRefs or runtime SecureString splatting.")
                }
                & $checkSecretsRecursive $Node[$k] "$PathPrefix$ks."
            }
        }
        elseif ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
            $idx = 0
            foreach ($item in $Node) {
                & $checkSecretsRecursive $item "${PathPrefix}[$idx]."
                $idx++
            }
        }
    }
    & $checkSecretsRecursive $Config ''

    # 3. Strict 5-key keyVaultSecretRefs check
    if ($Config.Contains('keyVaultSecretRefs') -and $null -ne $Config['keyVaultSecretRefs']) {
        $kvRefs = $Config['keyVaultSecretRefs']
        if ($kvRefs -isnot [System.Collections.IDictionary]) {
            $errors.Add('keyVaultSecretRefs must be an object.')
        }
        else {
            if ($kvRefs.Count -gt 5) {
                $errors.Add("keyVaultSecretRefs exceeds max 5 allowed secret keys (got $($kvRefs.Count)).")
            }
            foreach ($rk in $kvRefs.Keys) {
                $rks = [string]$rk
                if ($script:MissionLzSecretParamNames -notcontains $rks) {
                    $errors.Add("Unsupported keyVaultSecretRefs key '$rks'; allowed: $($script:MissionLzSecretParamNames -join ', ').")
                    continue
                }
                $refObj = $kvRefs[$rk]
                if ($refObj -isnot [System.Collections.IDictionary]) {
                    $errors.Add("keyVaultSecretRefs.$rks must be an object with vaultName and secretName.")
                    continue
                }
                foreach ($pk in $refObj.Keys) {
                    if ([string]$pk -notin @('vaultName', 'secretName')) {
                        $errors.Add("keyVaultSecretRefs.$rks contains disallowed property '$pk'.")
                    }
                }
                $vn = if ($refObj.Contains('vaultName')) { [string]$refObj['vaultName'] } else { '' }
                $sn = if ($refObj.Contains('secretName')) { [string]$refObj['secretName'] } else { '' }
                if (-not $script:MissionLzKvNameRx.IsMatch($vn)) {
                    $errors.Add("keyVaultSecretRefs.$rks.vaultName '$vn' is invalid.")
                }
                if (-not $script:MissionLzSecretNameRx.IsMatch($sn)) {
                    $errors.Add("keyVaultSecretRefs.$rks.secretName '$sn' is invalid.")
                }
            }
        }
    }

    # 4. Identifier (strictly lowercase 1-5 alphanumeric)
    $ident = if ($Config.Contains('identifier')) { [string]$Config['identifier'] } else { '' }
    if (-not $script:MissionLzIdentifierRx.IsMatch($ident)) {
        $errors.Add("identifier '$ident' must be 1-5 lowercase alphanumeric characters (^[a-z0-9]{1,5}$).")
    }

    # 5. Cloud & Policy (IL5 gov-only)
    $cloud = if ($Config.Contains('cloud')) { [string]$Config['cloud'] } else { '' }
    if ($cloud -notin @('commercial', 'usgov')) {
        $errors.Add("cloud '$cloud' must be 'commercial' or 'usgov'.")
    }
    $policy = if ($Config.Contains('policy') -and -not [string]::IsNullOrWhiteSpace([string]$Config['policy'])) { [string]$Config['policy'] } else { 'NISTRev4' }
    if ($policy -notin @('NISTRev4', 'NISTRev5', 'IL5', 'CMMC')) {
        $errors.Add("policy '$policy' must be one of NISTRev4, NISTRev5, IL5, CMMC.")
    }
    if ($policy -ceq 'IL5' -and $cloud -cne 'usgov') {
        $errors.Add("policy 'IL5' is restricted strictly to cloud 'usgov' (got cloud '$cloud').")
    }

    # 6. Firewall SKU explicit required & IDPS coupling & DNS Proxy coupling
    $fwSku = if ($Config.Contains('firewallSkuTier')) { [string]$Config['firewallSkuTier'] } else { '' }
    if ($fwSku -notin @('Standard', 'Premium')) {
        $errors.Add("firewallSkuTier is required and must be 'Standard' or 'Premium' (got '$fwSku').")
    }
    $idpsMode = if ($Config.Contains('firewallIntrusionDetectionMode') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallIntrusionDetectionMode'])) {
        [string]$Config['firewallIntrusionDetectionMode']
    } else {
        if ($fwSku -eq 'Premium') { 'Alert' } else { 'Off' }
    }
    if ($idpsMode -notin @('Alert', 'Deny', 'Off')) {
        $errors.Add("firewallIntrusionDetectionMode '$idpsMode' must be Alert, Deny, or Off.")
    }
    if ($fwSku -ceq 'Standard' -and $idpsMode -cne 'Off') {
        $errors.Add("firewallIntrusionDetectionMode '$idpsMode' requires firewallSkuTier 'Premium' (must be 'Off' on 'Standard').")
    }

    $enableAvdRules = if ($Config.Contains('enableAvdFirewallRules') -and $null -ne $Config['enableAvdFirewallRules']) { [bool]$Config['enableAvdFirewallRules'] } else { $true }
    $enableProxy = if ($Config.Contains('enableProxy') -and $null -ne $Config['enableProxy']) { [bool]$Config['enableProxy'] } else { $true }
    if ($enableAvdRules -and -not $enableProxy) {
        $errors.Add('enableProxy must be true when enableAvdFirewallRules is true (AVD FQDN network rules require Azure Firewall DNS Proxy).')
    }

    # 7. dnsServers (RFC1918 or 168.63.129.16)
    if ($Config.Contains('dnsServers') -and $null -ne $Config['dnsServers']) {
        $dnsArr = @($Config['dnsServers'])
        if ($dnsArr.Count -eq 0) {
            $errors.Add('dnsServers must contain at least one IPv4 address when supplied.')
        }
        foreach ($d in $dnsArr) {
            $ds = ([string]$d).Trim()
            if ($ds -ne '168.63.129.16' -and -not (Test-MlzRfc1918Ipv4 -IpAddress $ds)) {
                $errors.Add("dnsServers entry '$ds' must be an RFC1918 IPv4 address or Azure WireServer 168.63.129.16.")
            }
        }
    }

    # 8. additionalFwPipCount (0..10) & logAnalyticsDailyQuotaGb (0.023..100)
    if ($Config.Contains('additionalFwPipCount') -and $null -ne $Config['additionalFwPipCount']) {
        $pipCnt = [int]$Config['additionalFwPipCount']
        if ($pipCnt -lt 0 -or $pipCnt -gt 10) {
            $errors.Add("additionalFwPipCount ($pipCnt) must be between 0 and 10.")
        }
    }
    if ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb']) {
        $laQuota = [decimal]$Config['logAnalyticsDailyQuotaGb']
        if ($laQuota -lt [decimal]0.023 -or $laQuota -gt [decimal]100) {
            $errors.Add("logAnalyticsDailyQuotaGb ($laQuota) must be between 0.023 and 100.")
        }
    }

    # 9. Lab safety bounds, horizonHours/horizonDays mutual exclusion, unified 24h AzFW cap
    $isLab = if ($Config.Contains('isLab') -and $null -ne $Config['isLab']) { [bool]$Config['isLab'] } else { $false }
    if ($isLab -and $Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb']) {
        if ([decimal]$Config['logAnalyticsDailyQuotaGb'] -gt [decimal]1.0) {
            $errors.Add("isLab requires logAnalyticsDailyQuotaGb <= 1.0 GB/day (got $($Config['logAnalyticsDailyQuotaGb'])).")
        }
    }
    $envAbbr = if ($Config.Contains('environmentAbbreviation')) { [string]$Config['environmentAbbreviation'] } else { '' }
    if ($envAbbr -notin @('dev', 'test', 'prod')) {
        $errors.Add("environmentAbbreviation '$envAbbr' must be dev, test, or prod.")
    }

    $hasHours = $Config.Contains('horizonHours') -and $null -ne $Config['horizonHours']
    $hasDays = $Config.Contains('horizonDays') -and $null -ne $Config['horizonDays']
    if ($hasHours -and $hasDays) {
        $errors.Add('horizonHours and horizonDays are mutually exclusive; specify at most one.')
    }

    $effectiveHours = $null
    if ($hasHours) {
        $effectiveHours = [decimal]$Config['horizonHours']
        if ($effectiveHours -lt 1 -or $effectiveHours -gt 336) {
            $errors.Add("horizonHours ($effectiveHours) must be between 1 and 336.")
        }
    }
    elseif ($hasDays) {
        $dVal = [decimal]$Config['horizonDays']
        if ($dVal -lt 1 -or $dVal -gt 14) {
            $errors.Add("horizonDays ($dVal) must be between 1 and 14.")
        }
        $effectiveHours = $dVal * 24
    }

    if ($isLab) {
        if ($envAbbr -notin @('dev', 'test')) {
            $errors.Add("isLab=true requires environmentAbbreviation in ('dev','test') to avoid 90-day Key Vault purge-protection name locks (got '$envAbbr').")
        }
        if (-not $Config.Contains('labRunId') -or [string]::IsNullOrWhiteSpace([string]$Config['labRunId'])) {
            $errors.Add('isLab=true requires labRunId.')
        }
        if (-not $Config.Contains('teardownDeadlineUtc') -or [string]::IsNullOrWhiteSpace([string]$Config['teardownDeadlineUtc'])) {
            $errors.Add('isLab=true requires teardownDeadlineUtc.')
        }
        else {
            $tdStr = [string]$Config['teardownDeadlineUtc']
            if (-not (Test-IsoUtcTimestamp -Value $tdStr)) {
                $errors.Add("teardownDeadlineUtc '$tdStr' must be a valid ISO-8601 UTC Z timestamp.")
            }
            else {
                $tdParsed = [DateTimeOffset]::Parse($tdStr, [System.Globalization.CultureInfo]::InvariantCulture)
                $deltaHours = ($tdParsed - $NowUtc).TotalHours
                if ($deltaHours -le 0) {
                    $errors.Add("teardownDeadlineUtc '$tdStr' must be in the future relative to NowUtc.")
                }
                if ($null -eq $effectiveHours) {
                    $effectiveHours = [decimal][math]::Ceiling($deltaHours)
                }
                elseif ([decimal]$deltaHours -gt $effectiveHours) {
                    $effectiveHours = [decimal][math]::Ceiling($deltaHours)
                }
            }
        }

        if ($null -eq $effectiveHours) { $effectiveHours = [decimal]4 }
        $justStr = if (-not [string]::IsNullOrWhiteSpace($ExtendedDeadlineJustification)) {
            $ExtendedDeadlineJustification
        } elseif ($Config.Contains('extendedDeadlineJustification') -and -not [string]::IsNullOrWhiteSpace([string]$Config['extendedDeadlineJustification'])) {
            [string]$Config['extendedDeadlineJustification']
        } else { '' }

        if ($effectiveHours -gt 24) {
            if (-not $AllowExtendedDeadline) {
                $errors.Add("Lab Azure Firewall horizon ($effectiveHours h) exceeds unified 24h cap; supply -AllowExtendedDeadline and -ExtendedDeadlineJustification (max 14 days / 336h) plus a fresh go batch ceiling.")
            }
            elseif ($effectiveHours -gt 336) {
                $errors.Add("Extended lab horizon ($effectiveHours h) exceeds maximum 14-day (336h) cap.")
            }
            else {
                try {
                    [void](ConvertTo-MlzSanitizedRationale -Text $justStr -MinRunes 5 -MaxRunes 240 -ParameterName 'ExtendedDeadlineJustification')
                }
                catch {
                    $errors.Add($_.Exception.Message)
                }
            }
        }

        # Defender forced Free in lab
        $deployDef = if ($Config.Contains('deployDefender') -and $null -ne $Config['deployDefender']) { [bool]$Config['deployDefender'] } else { $false }
        $defSku = if ($Config.Contains('defenderSkuTier') -and -not [string]::IsNullOrWhiteSpace([string]$Config['defenderSkuTier'])) { [string]$Config['defenderSkuTier'] } else { 'Free' }
        if ($deployDef -and $defSku -cne 'Free') {
            $errors.Add("isLab=true forbids defenderSkuTier '$defSku' when deployDefender=true (labs force Defender Free).")
        }
    }

    # 10. Subscriptions & tenantId
    $tenantId = if ($Config.Contains('tenantId')) { [string]$Config['tenantId'] } else { '' }
    if (-not $script:MissionLzGuidRx.IsMatch($tenantId)) {
        $errors.Add("tenantId '$tenantId' must be a valid GUID.")
    }
    $approvedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (-not $Config.Contains('approvedSubscriptions') -or @($Config['approvedSubscriptions']).Count -eq 0) {
        $errors.Add('approvedSubscriptions must contain at least one subscription GUID.')
    }
    else {
        foreach ($as in @($Config['approvedSubscriptions'])) {
            $asStr = ([string]$as).Trim()
            if (-not $script:MissionLzGuidRx.IsMatch($asStr)) {
                $errors.Add("Invalid GUID '$asStr' in approvedSubscriptions.")
            }
            else {
                [void]$approvedSet.Add($asStr)
            }
        }
    }
    $subs = Get-MlzTargetSubscriptions -Config $Config
    if (-not $script:MissionLzGuidRx.IsMatch($subs.Hub)) {
        $errors.Add("hubSubscriptionId '$($subs.Hub)' must be a valid GUID.")
    }
    foreach ($ts in $subs.Unique) {
        if (-not $script:MissionLzGuidRx.IsMatch($ts)) {
            $errors.Add("Target subscription '$ts' must be a valid GUID.")
        }
        elseif (-not $approvedSet.Contains($ts)) {
            $errors.Add("Target subscription '$ts' must appear in approvedSubscriptions.")
        }
    }

    # 11. ADDS coupling & Linux SSH key check
    $deployIdentity = ($Config.Contains('deployIdentity') -and $Config['deployIdentity'] -eq $true)
    $deployAdds = ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true)
    if ($deployAdds) {
        if (-not $deployIdentity) {
            $errors.Add('deployActiveDirectoryDomainServices=true requires deployIdentity=true.')
        }
        $addsDom = if ($Config.Contains('addsDomainName')) { ([string]$Config['addsDomainName']).Trim() } else { '' }
        if (-not $script:MissionLzFqdnRx.IsMatch($addsDom)) {
            $errors.Add("deployActiveDirectoryDomainServices=true requires a valid ASCII FQDN addsDomainName (got '$addsDom').")
        }
    }
    if ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true) {
        $authType = if ($Config.Contains('linuxVmAuthenticationType')) { [string]$Config['linuxVmAuthenticationType'] } else { 'sshPublicKey' }
        if ($authType -eq 'sshPublicKey' -and $Config.Contains('linuxVmSshPublicKey') -and -not [string]::IsNullOrWhiteSpace([string]$Config['linuxVmSshPublicKey'])) {
            if (-not (Test-MlzSshPublicKey -Value ([string]$Config['linuxVmSshPublicKey']))) {
                $errors.Add('linuxVmSshPublicKey is not a valid SSH public key (private keys and multiline values are forbidden).')
            }
        }
    }

    # 12. VPN Gateway & NAT Gateway add-on validation
    $deployVpn = ($Config.Contains('deployVpnGateway') -and $Config['deployVpnGateway'] -eq $true)
    if ($deployVpn) {
        $vpnSku = if ($Config.Contains('vpnGatewaySku')) { [string]$Config['vpnGatewaySku'] } else { '' }
        if ($vpnSku -notin @('VpnGw2', 'VpnGw3', 'VpnGw4', 'VpnGw5')) {
            $errors.Add("deployVpnGateway=true requires vpnGatewaySku in VpnGw2|VpnGw3|VpnGw4|VpnGw5 (got '$vpnSku').")
        }
        $lngIp = if ($Config.Contains('vpnLocalGatewayIpAddress')) { [string]$Config['vpnLocalGatewayIpAddress'] } else { '' }
        if (-not (Test-MlzPublicIpv4 -IpAddress $lngIp)) {
            $errors.Add("deployVpnGateway=true requires a valid public IPv4 vpnLocalGatewayIpAddress (got '$lngIp').")
        }
        $vpnLocals = @(if ($Config.Contains('vpnLocalAddressPrefixes') -and $null -ne $Config['vpnLocalAddressPrefixes']) { $Config['vpnLocalAddressPrefixes'] })
        if ($vpnLocals.Count -eq 0) {
            $errors.Add('deployVpnGateway=true requires at least one RFC1918 CIDR in vpnLocalAddressPrefixes.')
        }
    }

    if ($Config.Contains('deployHubNatGateway') -and $Config['deployHubNatGateway'] -eq $true) {
        $pLen = if ($Config.Contains('natGatewayPublicIpPrefixLength') -and $null -ne $Config['natGatewayPublicIpPrefixLength']) { [int]$Config['natGatewayPublicIpPrefixLength'] } else { 30 }
        if ($pLen -lt 28 -or $pLen -gt 31) {
            $errors.Add("natGatewayPublicIpPrefixLength ($pLen) must be between 28 and 31.")
        }
        $ngZone = if ($Config.Contains('natGatewayZone') -and $null -ne $Config['natGatewayZone']) { [string]$Config['natGatewayZone'] } else { '' }
        if ($ngZone -notin @('', '1', '2', '3')) {
            $errors.Add("natGatewayZone '$ngZone' must be '', '1', '2', or '3'.")
        }
    }

    # 13. CIDR non-overlap, Hub /23, and internal Hub subnet fit (incl. GatewaySubnet)
    $hubCidr = if ($Config.Contains('hubVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['hubVirtualNetworkAddressPrefix'])) { [string]$Config['hubVirtualNetworkAddressPrefix'] } else { '10.0.128.0/23' }
    $opsCidr = if ($Config.Contains('operationsVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['operationsVirtualNetworkAddressPrefix'])) { [string]$Config['operationsVirtualNetworkAddressPrefix'] } else { '10.0.131.0/24' }
    $svcsCidr = if ($Config.Contains('sharedServicesVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['sharedServicesVirtualNetworkAddressPrefix'])) { [string]$Config['sharedServicesVirtualNetworkAddressPrefix'] } else { '10.0.132.0/24' }
    $idCidr = if ($Config.Contains('identityVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['identityVirtualNetworkAddressPrefix'])) { [string]$Config['identityVirtualNetworkAddressPrefix'] } else { '10.0.130.0/24' }
    $supernetCidr = if ($Config.Contains('firewallSupernetIPAddress') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallSupernetIPAddress'])) { [string]$Config['firewallSupernetIPAddress'] } else { '10.0.128.0/18' }

    if (-not (Test-Rfc1918Cidr -Cidr $supernetCidr)) {
        $errors.Add("firewallSupernetIPAddress '$supernetCidr' must be a valid strict RFC1918 CIDR.")
    }

    $hubParsed = ConvertFrom-MlzIpv4CidrStrict -Cidr $hubCidr
    if ($null -eq $hubParsed -or -not (Test-Rfc1918Cidr -Cidr $hubCidr)) {
        $errors.Add("hubVirtualNetworkAddressPrefix '$hubCidr' must be a valid strict RFC1918 CIDR.")
    }
    elseif ($hubParsed.Prefix -gt 23) {
        $errors.Add("hubVirtualNetworkAddressPrefix '$hubCidr' must be /23 or larger (prefix length <= 23) to fit AzFW, Mgmt, Hub, Bastion, and GatewaySubnet.")
    }

    $networkSpaces = [System.Collections.Generic.List[pscustomobject]]::new()
    $networkSpaces.Add([pscustomobject]@{ Name = 'hubVirtualNetworkAddressPrefix'; Cidr = $hubCidr })
    $networkSpaces.Add([pscustomobject]@{ Name = 'operationsVirtualNetworkAddressPrefix'; Cidr = $opsCidr })
    $networkSpaces.Add([pscustomobject]@{ Name = 'sharedServicesVirtualNetworkAddressPrefix'; Cidr = $svcsCidr })
    if ($deployIdentity) {
        $networkSpaces.Add([pscustomobject]@{ Name = 'identityVirtualNetworkAddressPrefix'; Cidr = $idCidr })
    }
    $spokePrefixes = if ($Config.Contains('plannedAvdSpokePrefixes') -and $null -ne $Config['plannedAvdSpokePrefixes']) { @($Config['plannedAvdSpokePrefixes']) } else { @('10.0.140.0/23') }
    $spIdx = 0
    foreach ($sp in $spokePrefixes) {
        $networkSpaces.Add([pscustomobject]@{ Name = "plannedAvdSpokePrefixes[$spIdx]"; Cidr = ([string]$sp).Trim() })
        $spIdx++
    }
    if ($deployVpn -and $Config.Contains('vpnLocalAddressPrefixes') -and $null -ne $Config['vpnLocalAddressPrefixes']) {
        $vlIdx = 0
        foreach ($vl in @($Config['vpnLocalAddressPrefixes'])) {
            $networkSpaces.Add([pscustomobject]@{ Name = "vpnLocalAddressPrefixes[$vlIdx]"; Cidr = ([string]$vl).Trim() })
            $vlIdx++
        }
    }

    foreach ($ns in $networkSpaces) {
        if (-not (Test-Rfc1918Cidr -Cidr $ns.Cidr)) {
            $errors.Add("$($ns.Name) '$($ns.Cidr)' must be a valid strict RFC1918 CIDR.")
        }
    }
    for ($i = 0; $i -lt $networkSpaces.Count; $i++) {
        for ($j = $i + 1; $j -lt $networkSpaces.Count; $j++) {
            $a = $networkSpaces[$i]; $b = $networkSpaces[$j]
            if ((Test-Rfc1918Cidr -Cidr $a.Cidr) -and (Test-Rfc1918Cidr -Cidr $b.Cidr) -and (Test-MlzCidrOverlap -CidrA $a.Cidr -CidrB $b.Cidr)) {
                $errors.Add("CIDR overlap detected between $($a.Name) ($($a.Cidr)) and $($b.Name) ($($b.Cidr)).")
            }
        }
    }

    # Internal Hub subnets containment & non-overlap
    if ($null -ne $hubParsed -and (Test-Rfc1918Cidr -Cidr $hubCidr)) {
        $fwClientSnet = if ($Config.Contains('firewallClientSubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallClientSubnetAddressPrefix'])) { [string]$Config['firewallClientSubnetAddressPrefix'] } else { '10.0.128.0/26' }
        $fwMgmtSnet = if ($Config.Contains('firewallManagementSubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallManagementSubnetAddressPrefix'])) { [string]$Config['firewallManagementSubnetAddressPrefix'] } else { '10.0.128.64/26' }
        $hubDefaultSnet = if ($Config.Contains('hubSubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['hubSubnetAddressPrefix'])) { [string]$Config['hubSubnetAddressPrefix'] } else { '10.0.128.128/26' }
        $bastionSnet = if ($Config.Contains('bastionHostSubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['bastionHostSubnetAddressPrefix'])) { [string]$Config['bastionHostSubnetAddressPrefix'] } else { '10.0.128.192/26' }
        $gwSnet = if ($Config.Contains('azureGatewaySubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['azureGatewaySubnetAddressPrefix'])) { [string]$Config['azureGatewaySubnetAddressPrefix'] } else { '10.0.129.192/26' }

        $hubSubnets = [System.Collections.Generic.List[pscustomobject]]::new()
        $hubSubnets.Add([pscustomobject]@{ Name = 'firewallClientSubnetAddressPrefix'; Cidr = $fwClientSnet; MaxPrefix = 26 })
        $hubSubnets.Add([pscustomobject]@{ Name = 'firewallManagementSubnetAddressPrefix'; Cidr = $fwMgmtSnet; MaxPrefix = 26 })
        $hubSubnets.Add([pscustomobject]@{ Name = 'hubSubnetAddressPrefix'; Cidr = $hubDefaultSnet; MaxPrefix = 28 })
        if ($Config.Contains('deployBastion') -and $Config['deployBastion'] -eq $true) {
            $hubSubnets.Add([pscustomobject]@{ Name = 'bastionHostSubnetAddressPrefix'; Cidr = $bastionSnet; MaxPrefix = 26 })
        }
        if ($deployVpn -or ($Config.Contains('deployAzureGatewaySubnet') -and $Config['deployAzureGatewaySubnet'] -eq $true)) {
            $hubSubnets.Add([pscustomobject]@{ Name = 'azureGatewaySubnetAddressPrefix'; Cidr = $gwSnet; MaxPrefix = 27 })
        }

        foreach ($hs in $hubSubnets) {
            $hp = ConvertFrom-MlzIpv4CidrStrict -Cidr $hs.Cidr
            if ($null -eq $hp) {
                $errors.Add("$($hs.Name) '$($hs.Cidr)' is not a valid strict CIDR.")
                continue
            }
            if ($hp.Prefix -gt $hs.MaxPrefix) {
                $errors.Add("$($hs.Name) '$($hs.Cidr)' must be /$($hs.MaxPrefix) or larger.")
            }
            if (-not (Test-MlzCidrContains -OuterCidr $hubCidr -InnerCidr $hs.Cidr)) {
                $errors.Add("$($hs.Name) '$($hs.Cidr)' does not fit inside hubVirtualNetworkAddressPrefix '$hubCidr'.")
            }
        }
        for ($i = 0; $i -lt $hubSubnets.Count; $i++) {
            for ($j = $i + 1; $j -lt $hubSubnets.Count; $j++) {
                $a = $hubSubnets[$i]; $b = $hubSubnets[$j]
                if ((Test-MlzCidrOverlap -CidrA $a.Cidr -CidrB $b.Cidr)) {
                    $errors.Add("Hub subnet overlap between $($a.Name) ($($a.Cidr)) and $($b.Name) ($($b.Cidr)).")
                }
            }
        }
    }

    if ($ThrowOnError -and $errors.Count -gt 0) {
        throw "MissionLZ config validation failed:`n - $($errors -join "`n - ")"
    }

    return [pscustomobject]@{
        Valid    = ($errors.Count -eq 0)
        Errors   = @($errors.ToArray())
        Warnings = @($warnings.ToArray())
    }
}

#endregion

#region 3. Preflight

function Test-MissionLzPreflight {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][hashtable]$PinnedContexts,
        [string[]]$ApprovedKeyVaults = @(),
        [switch]$UseKeyVaultLookup,
        [switch]$Log,
        [switch]$DebugRequested,
        [switch]$Unattended,
        [switch]$AllowExtendedDeadline,
        [string]$ExtendedDeadlineJustification,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $checks = [System.Collections.Generic.List[pscustomobject]]::new()

    if ($Log -and $DebugRequested) {
        $errors.Add('Cannot combine -Log with -Debug (debug streams can bypass secret masking).')
    }

    $cfgRes = Test-MissionLzConfig -Config $Config -RepoRoot $RepoRoot -ContractRoot $ContractRoot -AllowExtendedDeadline:$AllowExtendedDeadline `
        -ExtendedDeadlineJustification $ExtendedDeadlineJustification -NowUtc $NowUtc
    foreach ($e in $cfgRes.Errors) { $errors.Add($e) }
    foreach ($w in $cfgRes.Warnings) { $warnings.Add($w) }
    if ($errors.Count -gt 0) {
        return [pscustomobject]@{ Passed = $false; Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Checks = @($checks.ToArray()) }
    }

    $bundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $tenantId = [string]$Config['tenantId']
    $cloud = [string]$Config['cloud']
    $location = [string]$Config['location']
    $identifier = [string]$Config['identifier']
    $approvedSubs = [string[]]@($Config['approvedSubscriptions'] | ForEach-Object { [string]$_ })
    $subs = Get-MlzTargetSubscriptions -Config $Config

    # 1. Assert-PinnedAzContext on all target subscriptions + tenant equality
    $observedTenant = $null
    foreach ($subId in $subs.Unique) {
        $ctx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        if ($null -eq $ctx) {
            $errors.Add("Missing pinned Az context for target subscription '$subId'.")
            continue
        }
        try {
            Assert-PinnedAzContext -PinnedContext $ctx -ExpectedSubscriptionId $subId -ExpectedTenantId $tenantId -ExpectedCloud $cloud -ApprovedSubscriptions $approvedSubs
            $ctxTenant = [string]$ctx.Tenant.Id
            if ($null -eq $observedTenant) { $observedTenant = $ctxTenant }
            elseif ($observedTenant -ine $ctxTenant) {
                $errors.Add("Cross-tenant mismatch detected: subscription '$subId' context tenant '$ctxTenant' != '$observedTenant'.")
            }
            $checks.Add([pscustomobject]@{ Name = "PinnedContext:$subId"; Passed = $true })
        }
        catch {
            $errors.Add($_.Exception.Message)
            $checks.Add([pscustomobject]@{ Name = "PinnedContext:$subId"; Passed = $false })
        }
    }
    if ($errors.Count -gt 0) {
        return [pscustomobject]@{ Passed = $false; Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Checks = @($checks.ToArray()) }
    }

    $hubCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Hub -PinnedContexts $PinnedContexts

    # 2. Microsoft.Compute/EncryptionAtHost == Registered (required unconditionally by customer-managed-keys.bicep)
    $cmkSubs = [System.Collections.Generic.List[string]]::new()
    $cmkSubs.Add($subs.Hub)
    if ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true -and ($subs.Identity -ine $subs.Hub)) {
        $cmkSubs.Add($subs.Identity)
    }
    foreach ($cSub in $cmkSubs) {
        $cCtx = Get-MlzContextForSubscription -SubscriptionId $cSub -PinnedContexts $PinnedContexts
        $feat = $null
        try {
            $feat = Get-AzProviderFeature -ProviderNamespace 'Microsoft.Compute' -FeatureName 'EncryptionAtHost' -DefaultProfile $cCtx -ErrorAction Stop
        }
        catch {
            $errors.Add("Subscription '$cSub': failed to query Microsoft.Compute/EncryptionAtHost feature state: $($_.Exception.Message)")
            $checks.Add([pscustomobject]@{ Name = "EncryptionAtHost:$cSub"; Passed = $false })
            continue
        }
        $regState = if ($null -ne $feat -and $feat.PSObject.Properties['RegistrationState']) { [string]$feat.RegistrationState } else { 'NotRegistered' }
        if ($regState -ine 'Registered') {
            $errors.Add("Subscription '$cSub': Microsoft.Compute/EncryptionAtHost is '$regState' (must be 'Registered' for MissionLZ customer-managed-keys.bicep). Run: Register-AzProviderFeature -FeatureName EncryptionAtHost -ProviderNamespace Microsoft.Compute; wait for Registered, then Register-AzResourceProvider -ProviderNamespace Microsoft.Compute.")
            $checks.Add([pscustomobject]@{ Name = "EncryptionAtHost:$cSub"; Passed = $false })
        }
        else {
            $checks.Add([pscustomobject]@{ Name = "EncryptionAtHost:$cSub"; Passed = $true })
        }
    }

    # 3. Explicit Resource Providers registration check
    $requiredRps = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $bundle.Contract -and $bundle.Contract.Contains('requiredResourceProviders') -and $null -ne $bundle.Contract['requiredResourceProviders']) {
        foreach ($rp in @($bundle.Contract['requiredResourceProviders'])) { $requiredRps.Add([string]$rp) }
    }
    else {
        foreach ($rp in $script:MissionLzDefaultRequiredProviders) { $requiredRps.Add($rp) }
    }
    if ($Config.Contains('deploySentinel') -and $Config['deploySentinel'] -eq $true -and ($requiredRps -notcontains 'Microsoft.SecurityInsights')) {
        $requiredRps.Add('Microsoft.SecurityInsights')
    }
    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        $registeredRps = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $rpList = @()
        try {
            $rpList = @(Get-AzResourceProvider -DefaultProfile $sCtx -ErrorAction Stop)
        }
        catch {
            $errors.Add("Subscription '$subId': failed to query Resource Providers: $($_.Exception.Message)")
            continue
        }
        foreach ($r in $rpList) {
            if ($null -ne $r -and $r.PSObject.Properties['RegistrationState'] -and ([string]$r.RegistrationState -ieq 'Registered')) {
                [void]$registeredRps.Add([string]$r.ProviderNamespace)
            }
        }
        foreach ($reqRp in $requiredRps) {
            if (-not $registeredRps.Contains($reqRp)) {
                $errors.Add("Subscription '$subId': required Resource Provider '$reqRp' is not Registered.")
            }
        }
    }

    # 4. RBAC role check (Owner OR Contributor + User Access Administrator)
    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        $roles = @()
        try {
            $roles = @(Get-AzRoleAssignment -Scope "/subscriptions/$subId" -DefaultProfile $sCtx -ErrorAction Stop)
        }
        catch {
            $errors.Add("Subscription '$subId': failed to query caller RBAC role assignments: $($_.Exception.Message)")
            continue
        }
        $roleNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($ra in $roles) {
            if ($null -ne $ra -and $ra.PSObject.Properties['RoleDefinitionName'] -and -not [string]::IsNullOrWhiteSpace([string]$ra.RoleDefinitionName)) {
                [void]$roleNames.Add([string]$ra.RoleDefinitionName)
            }
        }
        $hasOwner = $roleNames.Contains('Owner')
        $hasContribAndUaa = $roleNames.Contains('Contributor') -and $roleNames.Contains('User Access Administrator')
        if (-not $hasOwner -and -not $hasContribAndUaa) {
            $errors.Add("Subscription '$subId': caller requires 'Owner' or both 'Contributor' + 'User Access Administrator' (customer-managed-keys.bicep creates role assignments).")
        }
    }

    # 5. Total Regional vCPUs ('cores') + per-family vCPU quota check (fail closed)
    $hasJumpbox = ($Config.Contains('deployWindowsVirtualMachine') -and $Config['deployWindowsVirtualMachine'] -eq $true) -or ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true)
    $hasAdds = ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true)
    $cmkCountHub = 1 + $(if ($hasJumpbox) { 1 } else { 0 }) + $(if ($hasAdds -and ($subs.Identity -ieq $subs.Hub)) { 1 } else { 0 })

    $checkQuotaFamily = {
        param($UsageList, [string]$FamilyName, [int]$NeededVcpus, [string]$SubLabel)
        if ($NeededVcpus -le 0) { return }
        $u = @($UsageList | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Name'] -and ([string]$_.Name.Value -ieq $FamilyName) }) | Select-Object -First 1
        if ($null -eq $u) {
            $errors.Add("Subscription '$SubLabel': VM usage quota entry '$FamilyName' not returned in '$location' (need $NeededVcpus vCPUs).")
            return
        }
        $avail = [int]$u.Limit - [int]$u.CurrentValue
        if ($avail -lt $NeededVcpus) {
            $errors.Add("Subscription '$SubLabel': insufficient '$FamilyName' vCPU quota in '$location' (need $NeededVcpus, available $avail).")
        }
    }
    $checkTotalRegionalCores = {
        param($UsageList, [int]$NeededTotalVcpus, [string]$SubLabel)
        if ($NeededTotalVcpus -le 0) { return }
        $reg = @($UsageList | Where-Object {
            $null -ne $_ -and $_.PSObject.Properties['Name'] -and (
                ([string]$_.Name.Value -ieq 'cores') -or
                ($_.Name.PSObject.Properties['LocalizedValue'] -and [string]$_.Name.LocalizedValue -match 'Total Regional vCPUs')
            )
        }) | Select-Object -First 1
        if ($null -eq $reg) {
            $errors.Add("Subscription '$SubLabel': Total Regional vCPUs ('cores') quota entry not returned in '$location' (need $NeededTotalVcpus vCPUs).")
            return
        }
        $avail = [int]$reg.Limit - [int]$reg.CurrentValue
        if ($avail -lt $NeededTotalVcpus) {
            $errors.Add("Subscription '$SubLabel': insufficient Total Regional vCPUs ('cores') in '$location' (need $NeededTotalVcpus, available $avail).")
        }
    }

    $dsV3NeedHub = $(if ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true) { 2 } else { 0 }) + $(if ($hasAdds -and ($subs.Identity -ieq $subs.Hub)) { 4 } else { 0 })
    $dsV2NeedHub = $(if ($Config.Contains('deployWindowsVirtualMachine') -and $Config['deployWindowsVirtualMachine'] -eq $true) { 1 } else { 0 })
    $neededTotalHub = ($cmkCountHub * 2) + $dsV3NeedHub + $dsV2NeedHub
    try {
        $hubVmUsage = @(Get-AzVMUsage -Location $location -DefaultProfile $hubCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
        if ($hubVmUsage.Count -eq 0) {
            $errors.Add("Subscription '$($subs.Hub)': Get-AzVMUsage returned zero quota entries in '$location'.")
        }
        else {
            & $checkTotalRegionalCores $hubVmUsage $neededTotalHub $subs.Hub
            & $checkQuotaFamily $hubVmUsage 'standardDDSv5Family' ($cmkCountHub * 2) $subs.Hub
            & $checkQuotaFamily $hubVmUsage 'standardDSv3Family' $dsV3NeedHub $subs.Hub
            if ($dsV2NeedHub -gt 0) {
                & $checkQuotaFamily $hubVmUsage 'standardDSv2Family' $dsV2NeedHub $subs.Hub
            }
        }
    }
    catch {
        $errors.Add("Subscription '$($subs.Hub)': failed to query VM vCPU quotas in '$location': $($_.Exception.Message)")
    }

    if ($hasAdds -and ($subs.Identity -ine $subs.Hub)) {
        $idCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Identity -PinnedContexts $PinnedContexts
        try {
            $idVmUsage = @(Get-AzVMUsage -Location $location -DefaultProfile $idCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
            if ($idVmUsage.Count -eq 0) {
                $errors.Add("Subscription '$($subs.Identity)': Get-AzVMUsage returned zero quota entries in '$location'.")
            }
            else {
                & $checkTotalRegionalCores $idVmUsage 6 $subs.Identity
                & $checkQuotaFamily $idVmUsage 'standardDDSv5Family' 2 $subs.Identity
                & $checkQuotaFamily $idVmUsage 'standardDSv3Family' 4 $subs.Identity
            }
        }
        catch {
            $errors.Add("Subscription '$($subs.Identity)': failed to query VM vCPU quotas in '$location': $($_.Exception.Message)")
        }
    }

    # 6. Public IP (up to 15) + Public IP Prefix + SKU availability/restrictions + Availability Zone check for zonal NAT GW (fail closed)
    $addPip = if ($Config.Contains('additionalFwPipCount') -and $null -ne $Config['additionalFwPipCount']) { [int]$Config['additionalFwPipCount'] } else { 0 }
    $neededPips = 2 + $addPip + $(if ($Config.Contains('deployBastion') -and $Config['deployBastion'] -eq $true) { 1 } else { 0 }) + $(if ($Config.Contains('deployVpnGateway') -and $Config['deployVpnGateway'] -eq $true) { 2 } else { 0 })
    try {
        $netUsage = @(Get-AzNetworkUsage -Location $location -DefaultProfile $hubCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
        $pipUsage = @($netUsage | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Name'] -and ([string]$_.Name.Value -ieq 'PublicIPAddresses') }) | Select-Object -First 1
        if ($null -eq $pipUsage) {
            $errors.Add("Subscription '$($subs.Hub)': PublicIPAddresses quota entry not returned in '$location' (need $neededPips).")
        }
        else {
            $pipAvail = [int]$pipUsage.Limit - [int]$pipUsage.CurrentValue
            if ($pipAvail -lt $neededPips) {
                $errors.Add("Insufficient Public IP quota in '$location' (need $neededPips, available $pipAvail).")
            }
        }
        if ($Config.Contains('deployHubNatGateway') -and $Config['deployHubNatGateway'] -eq $true) {
            $prefixUsage = @($netUsage | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Name'] -and ([string]$_.Name.Value -ieq 'PublicIPPrefixes') }) | Select-Object -First 1
            if ($null -eq $prefixUsage) {
                $errors.Add("Subscription '$($subs.Hub)': PublicIPPrefixes quota entry not returned in '$location' for Hub NAT Gateway.")
            }
            elseif (([int]$prefixUsage.Limit - [int]$prefixUsage.CurrentValue) -lt 1) {
                $errors.Add("Insufficient PublicIPPrefixes quota in '$location' for Hub NAT Gateway.")
            }
        }
        $checkNetQuotaIfPresent = {
            param([string]$QuotaName, [int]$Needed, [string]$Label)
            $entry = @($netUsage | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Name'] -and ([string]$_.Name.Value -ieq $QuotaName) }) | Select-Object -First 1
            if ($null -ne $entry) {
                $availNet = [int]$entry.Limit - [int]$entry.CurrentValue
                if ($availNet -lt $Needed) {
                    $errors.Add("Insufficient $QuotaName quota in '$location' for $Label (need $Needed, available $availNet).")
                }
            }
        }
        & $checkNetQuotaIfPresent 'AzureFirewalls' 1 'Azure Firewall'
        if ($Config.Contains('deployHubNatGateway') -and $Config['deployHubNatGateway'] -eq $true) {
            & $checkNetQuotaIfPresent 'NatGateways' 1 'Hub NAT Gateway'
        }
        if ($Config.Contains('deployVpnGateway') -and $Config['deployVpnGateway'] -eq $true) {
            & $checkNetQuotaIfPresent 'VirtualNetworkGateways' 1 'VPN Gateway'
        }
        if ($Config.Contains('deployBastion') -and $Config['deployBastion'] -eq $true) {
            & $checkNetQuotaIfPresent 'BastionHosts' 1 'Azure Bastion'
        }
    }
    catch {
        $errors.Add("Subscription '$($subs.Hub)': failed to query Network quotas in '$location': $($_.Exception.Message)")
    }

    $checkVmSkusForSub = {
        param([string]$SubLabel, $SubCtx, [string[]]$RequiredSkus)
        try {
            $skus = @(Get-AzComputeResourceSku -Location $location -DefaultProfile $SubCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
            if ($skus.Count -eq 0) {
                $errors.Add("Subscription '$SubLabel': Get-AzComputeResourceSku returned zero SKUs in '$location'.")
                return @()
            }
            foreach ($skuName in $RequiredSkus) {
                $skuHit = @($skus | Where-Object { $_.PSObject.Properties['ResourceType'] -and ([string]$_.ResourceType -ieq 'virtualMachines') -and $_.PSObject.Properties['Name'] -and ([string]$_.Name -ieq $skuName) }) | Select-Object -First 1
                if ($null -eq $skuHit) {
                    $errors.Add("Subscription '$SubLabel': VM SKU '$skuName' is not available in '$location'.")
                    continue
                }
                $restrictions = if ($skuHit.PSObject.Properties['Restrictions'] -and $null -ne $skuHit.Restrictions) { @($skuHit.Restrictions) } else { @() }
                $restrictedZones = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $locBlocked = $false
                foreach ($rst in $restrictions) {
                    if ($null -eq $rst) { continue }
                    $rCode = if ($rst.PSObject.Properties['ReasonCode']) { [string]$rst.ReasonCode } else { '' }
                    $rType = if ($rst.PSObject.Properties['Type']) { [string]$rst.Type } else { '' }
                    if ($rCode -ieq 'NotAvailableForSubscription' -or $rType -ieq 'Location') {
                        $errors.Add("Subscription '$SubLabel': VM SKU '$skuName' has restriction '$rCode' ($rType) in '$location'.")
                        $locBlocked = $true
                        break
                    }
                    if ($rType -ieq 'Zone' -and $rst.PSObject.Properties['RestrictionInfo'] -and $null -ne $rst.RestrictionInfo -and $rst.RestrictionInfo.PSObject.Properties['Zones'] -and $null -ne $rst.RestrictionInfo.Zones) {
                        foreach ($rz in @($rst.RestrictionInfo.Zones)) {
                            if (-not [string]::IsNullOrWhiteSpace([string]$rz)) { [void]$restrictedZones.Add([string]$rz) }
                        }
                    }
                }
                if (-not $locBlocked -and $restrictedZones.Count -gt 0) {
                    $skuZones = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    if ($skuHit.PSObject.Properties['LocationInfo'] -and $null -ne $skuHit.LocationInfo) {
                        foreach ($li in @($skuHit.LocationInfo)) {
                            if ($null -ne $li -and $li.PSObject.Properties['Zones'] -and $null -ne $li.Zones) {
                                foreach ($sz in @($li.Zones)) {
                                    if (-not [string]::IsNullOrWhiteSpace([string]$sz)) { [void]$skuZones.Add([string]$sz) }
                                }
                            }
                        }
                    }
                    if ($skuZones.Count -gt 0) {
                        $unrestricted = @($skuZones | Where-Object { -not $restrictedZones.Contains($_) })
                        if ($unrestricted.Count -eq 0) {
                            $errors.Add("Subscription '$SubLabel': VM SKU '$skuName' has all availability zones restricted in '$location'.")
                        }
                    }
                }
            }
            return $skus
        }
        catch {
            $errors.Add("Subscription '$SubLabel': failed to query Compute resource SKUs in '$location': $($_.Exception.Message)")
            return @()
        }
    }

    $hubRequiredSkus = [System.Collections.Generic.List[string]]::new()
    $hubRequiredSkus.Add('Standard_D2ds_v5')
    if ($Config.Contains('deployWindowsVirtualMachine') -and $Config['deployWindowsVirtualMachine'] -eq $true) {
        $hubRequiredSkus.Add('Standard_DS1_v2')
    }
    if (($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true) -or ($hasAdds -and ($subs.Identity -ieq $subs.Hub))) {
        $hubRequiredSkus.Add('Standard_D2s_v3')
    }
    $hubSkus = & $checkVmSkusForSub $subs.Hub $hubCtx @($hubRequiredSkus.ToArray())

    if ($hasAdds -and ($subs.Identity -ine $subs.Hub)) {
        $idCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Identity -PinnedContexts $PinnedContexts
        [void](& $checkVmSkusForSub $subs.Identity $idCtx @('Standard_D2ds_v5', 'Standard_D2s_v3'))
    }
    if ($hasAdds -or $hasJumpbox) {
        $diskSkuHits = @($hubSkus | Where-Object { $null -ne $_ -and $_.PSObject.Properties['ResourceType'] -and ([string]$_.ResourceType -ieq 'disks') -and $_.PSObject.Properties['Name'] -and ([string]$_.Name -ieq 'Premium_LRS') })
        if ($diskSkuHits.Count -gt 0) {
            foreach ($dHit in $diskSkuHits) {
                $dRsts = if ($dHit.PSObject.Properties['Restrictions'] -and $null -ne $dHit.Restrictions) { @($dHit.Restrictions) } else { @() }
                foreach ($rst in $dRsts) {
                    if ($null -eq $rst) { continue }
                    $rCode = if ($rst.PSObject.Properties['ReasonCode']) { [string]$rst.ReasonCode } else { '' }
                    $rType = if ($rst.PSObject.Properties['Type']) { [string]$rst.Type } else { '' }
                    if ($rCode -ieq 'NotAvailableForSubscription' -or $rType -ieq 'Location') {
                        $errors.Add("Subscription '$($subs.Hub)': managed disk SKU 'Premium_LRS' (P10_LRS) has restriction '$rCode' ($rType) in '$location'.")
                        break
                    }
                }
            }
        }
    }

    if ($Config.Contains('deployHubNatGateway') -and $Config['deployHubNatGateway'] -eq $true) {
        $natZone = if ($Config.Contains('natGatewayZone')) { ([string]$Config['natGatewayZone']).Trim() } else { '' }
        if ($natZone -in @('1', '2', '3')) {
            $zoneSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($sku in @($hubSkus)) {
                if ($null -ne $sku -and $sku.PSObject.Properties['LocationInfo'] -and $null -ne $sku.LocationInfo) {
                    foreach ($li in @($sku.LocationInfo)) {
                        if ($null -ne $li -and $li.PSObject.Properties['Zones'] -and $null -ne $li.Zones) {
                            foreach ($z in @($li.Zones)) { [void]$zoneSet.Add([string]$z) }
                        }
                    }
                }
            }
            if ($zoneSet.Count -eq 0 -or -not $zoneSet.Contains($natZone)) {
                $errors.Add("Region '$location' does not support Availability Zone '$natZone' required by natGatewayZone='$natZone'.")
            }
        }
    }

    # 7. Soft-deleted Key Vault collision check (Get-AzKeyVault -InRemovedState; fail closed on query error)
    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        $removedKvs = @()
        try {
            $removedKvs = @(Get-AzKeyVault -InRemovedState -DefaultProfile $sCtx -ErrorAction Stop)
        }
        catch {
            $safeErr = [regex]::Replace([string]$_.Exception.Message, '(?i)/subscriptions/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '/subscriptions/<subscription-id>')
            $safeErr = [regex]::Replace($safeErr, '(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', '<subscription-id>')
            $errors.Add("Subscription '<subscription-id>': failed to query soft-deleted Key Vaults in '$location' (-InRemovedState): $safeErr")
            continue
        }
        foreach ($rkv in $removedKvs) {
            if ($null -eq $rkv) { continue }
            $rkvLoc = if ($rkv.PSObject.Properties['Location']) { [string]$rkv.Location } else { '' }
            if ($rkvLoc -ine $location) { continue }
            $rkvName = if ($rkv.PSObject.Properties['VaultName']) { [string]$rkv.VaultName } else { '' }
            $rkvRg = if ($rkv.PSObject.Properties['ResourceGroupName']) { [string]$rkv.ResourceGroupName } else { '' }
            if ([string]::IsNullOrWhiteSpace($rkvRg) -and $rkv.PSObject.Properties['ResourceId']) {
                $rkvResId = [string]$rkv.ResourceId
                if ($rkvResId -imatch '/resourceGroups/([^/]+)') {
                    $rkvRg = $Matches[1]
                }
            }
            $matchesIdentifier = (
                (-not [string]::IsNullOrWhiteSpace($rkvRg) -and $rkvRg.IndexOf($identifier, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                ($rkvName -imatch ("^kv.*" + [regex]::Escape($identifier)))
            )
            if ($matchesIdentifier) {
                $purgeProt = if ($rkv.PSObject.Properties['EnablePurgeProtection'] -and $null -ne $rkv.EnablePurgeProtection) { [bool]$rkv.EnablePurgeProtection } else { $true }
                if ($purgeProt) {
                    $errors.Add("Soft-deleted purge-protected Key Vault '$rkvName' in '$location' (subscription '<subscription-id>') may collide with MissionLZ CMK/tier Key Vault names for identifier '$identifier' (retention lock active).")
                }
                else {
                    $warnings.Add("Soft-deleted Key Vault '$rkvName' matching identifier '$identifier' found in '$location' (subscription '<subscription-id>').")
                }
            }
            elseif ($rkvName -imatch '^kv[a-z0-9]{13}$') {
                $warnings.Add("Unowned soft-deleted Key Vault '$rkvName' (15-char CMK-like name) found in '$location' (subscription '<subscription-id>'); verify it does not belong to this MissionLZ deployment.")
            }
        }
    }

    # 8. Key Vault secret refs validation (-ApprovedKeyVaults, TenantId/writable sub, Enabled/NotBefore/Expires, SSH key check)
    $kvRefs = if ($Config.Contains('keyVaultSecretRefs') -and $Config['keyVaultSecretRefs'] -is [System.Collections.IDictionary]) { $Config['keyVaultSecretRefs'] } else { $null }
    if ($null -ne $kvRefs -and $kvRefs.Count -gt 0) {
        if (-not $UseKeyVaultLookup -and $Unattended) {
            $errors.Add('keyVaultSecretRefs supplied in -Unattended mode requires -UseKeyVaultLookup and -ApprovedKeyVaults.')
        }
        $allowedKvSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($akv in @($ApprovedKeyVaults)) {
            if (-not [string]::IsNullOrWhiteSpace($akv)) { [void]$allowedKvSet.Add($akv.Trim()) }
        }
        if ($UseKeyVaultLookup -and $Unattended -and $allowedKvSet.Count -eq 0) {
            $errors.Add('-UseKeyVaultLookup in -Unattended mode requires a non-empty -ApprovedKeyVaults allowlist.')
        }

        if ($UseKeyVaultLookup) {
            foreach ($rk in $kvRefs.Keys) {
                $refObj = $kvRefs[$rk]
                $vName = [string]$refObj['vaultName']
                $sName = [string]$refObj['secretName']
                if ($allowedKvSet.Count -gt 0 -and -not $allowedKvSet.Contains($vName)) {
                    $errors.Add("Key Vault '$vName' referenced by keyVaultSecretRefs.$rk is not in -ApprovedKeyVaults.")
                    continue
                }

                # Locate vault across approved writable subscriptions
                $vaultObj = $null
                $vaultCtx = $null
                foreach ($subId in $subs.Unique) {
                    $tryCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
                    try {
                        $foundV = Get-AzKeyVault -VaultName $vName -DefaultProfile $tryCtx -ErrorAction Stop
                    }
                    catch {
                        if ($_.Exception.Message -imatch 'NotFound|ResourceNotFound|could not be found|404') {
                            $foundV = $null
                        }
                        else {
                            $errors.Add("Key Vault '$vName' lookup error in subscription '$subId': $($_.Exception.Message)")
                            $foundV = $null
                            break
                        }
                    }
                    if ($null -ne $foundV) {
                        $vaultObj = $foundV
                        $vaultCtx = $tryCtx
                        break
                    }
                }
                if ($null -eq $vaultObj) {
                    $errors.Add("Key Vault '$vName' referenced by keyVaultSecretRefs.$rk was not found in approved writable subscriptions.")
                    continue
                }
                $vTenant = if ($vaultObj.PSObject.Properties['TenantId']) { [string]$vaultObj.TenantId } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($vTenant) -and ($vTenant -ine $tenantId)) {
                    $errors.Add("Key Vault '$vName' TenantId '$vTenant' does not match Config.tenantId '$tenantId'.")
                    continue
                }
                $vResId = if ($vaultObj.PSObject.Properties['ResourceId']) { [string]$vaultObj.ResourceId } else { '' }
                if ($vResId -match '\A/subscriptions/([^/]+)/') {
                    $vSub = $Matches[1]
                    if (-not ($approvedSubs | Where-Object { $_ -ieq $vSub })) {
                        $errors.Add("Key Vault '$vName' resides in subscription '$vSub' outside approvedSubscriptions.")
                        continue
                    }
                }

                $secObj = $null
                try {
                    $secObj = Get-AzKeyVaultSecret -VaultName $vName -Name $sName -DefaultProfile $vaultCtx -ErrorAction Stop
                }
                catch {
                    $errors.Add("Key Vault secret '$vName/$sName' lookup failed for '$rk': $($_.Exception.Message)")
                    continue
                }
                if ($null -eq $secObj) {
                    $errors.Add("Key Vault secret '$vName/$sName' for '$rk' not found.")
                    continue
                }
                $attrs = if ($secObj.PSObject.Properties['Attributes']) { $secObj.Attributes } else { $null }
                if ($null -ne $attrs) {
                    if ($attrs.PSObject.Properties['Enabled'] -and $attrs.Enabled -eq $false) {
                        $errors.Add("Key Vault secret '$vName/$sName' for '$rk' is disabled.")
                    }
                    if ($attrs.PSObject.Properties['NotBefore'] -and $null -ne $attrs.NotBefore) {
                        $nb = [DateTimeOffset]$attrs.NotBefore
                        if ($NowUtc -lt $nb) {
                            $errors.Add("Key Vault secret '$vName/$sName' for '$rk' is not yet valid (NotBefore=$($nb.ToString('o'))).")
                        }
                    }
                    if ($attrs.PSObject.Properties['Expires'] -and $null -ne $attrs.Expires) {
                        $exp = [DateTimeOffset]$attrs.Expires
                        if ($NowUtc -ge $exp) {
                            $errors.Add("Key Vault secret '$vName/$sName' for '$rk' is expired (Expires=$($exp.ToString('o'))).")
                        }
                    }
                }

                $plainVal = $null
                if ($secObj.PSObject.Properties['SecretValue'] -and $secObj.SecretValue -is [System.Security.SecureString]) {
                    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secObj.SecretValue)
                    try {
                        $plainVal = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
                        if (-not [string]::IsNullOrEmpty($plainVal)) {
                            Add-RunScopedMaskValue -Value $plainVal
                        }
                    }
                    finally {
                        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
                    }
                }
                if ([string]$rk -ceq 'linuxVmAdminPasswordOrKey' -and $Config.Contains('linuxVmAuthenticationType') -and [string]$Config['linuxVmAuthenticationType'] -ceq 'sshPublicKey') {
                    if ([string]::IsNullOrWhiteSpace($plainVal) -or -not (Test-MlzSshPublicKey -Value $plainVal)) {
                        $errors.Add("Key Vault secret '$vName/$sName' for linuxVmAdminPasswordOrKey failed SSH public-key validation (private keys forbidden).")
                    }
                }
            }
        }
    }

    return [pscustomobject]@{
        Passed   = ($errors.Count -eq 0)
        Errors   = @($errors.ToArray())
        Warnings = @($warnings.ToArray())
        Checks   = @($checks.ToArray())
    }
}

#endregion

#region 4. Cost Estimator (Fail-Closed Snapshot & Live Pricing Engine)

function Escape-MlzODataLiteral {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@544e096b.')]
    param([string]$Value)
    return $Value.Replace("'", "''")
}

function Parse-MlzQueryStringMap {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@544e096b.')]
    param([string]$Query)
    $map = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    $trimmed = $Query.TrimStart('?')
    if ([string]::IsNullOrWhiteSpace($trimmed)) { return $map }
    foreach ($pair in ($trimmed -split '&')) {
        if ([string]::IsNullOrEmpty($pair)) { continue }
        $idx = $pair.IndexOf('=')
        if ($idx -lt 0) {
            $k = [Uri]::UnescapeDataString($pair.Replace('+', ' '))
            $map[$k] = ''
        }
        else {
            $k = [Uri]::UnescapeDataString($pair.Substring(0, $idx).Replace('+', ' '))
            $v = [Uri]::UnescapeDataString($pair.Substring($idx + 1).Replace('+', ' '))
            $map[$k] = $v
        }
    }
    return $map
}

function Test-MlzValidNextPageLink {
    param(
        [Parameter(Mandatory)][string]$NextUrl,
        [Parameter(Mandatory)][string]$ExpectedApiVersion,
        [Parameter(Mandatory)][string]$ExpectedCurrencyCode,
        [Parameter(Mandatory)][string]$ExpectedMeterRegion,
        [Parameter(Mandatory)][string]$ExpectedFilter
    )

    if (-not [Uri]::IsWellFormedUriString($NextUrl, [UriKind]::Absolute)) { return $false }
    $uri = [Uri]::new($NextUrl)
    if ($uri.Scheme -cne 'https') { return $false }
    if ($uri.IdnHost -ine 'prices.azure.com' -or $uri.Host.EndsWith('.')) { return $false }
    if ($uri.Port -ne 443) { return $false }
    if (-not [string]::IsNullOrEmpty($uri.UserInfo) -or -not [string]::IsNullOrEmpty($uri.Fragment)) { return $false }
    if ($uri.AbsolutePath -cne '/api/retail/prices') { return $false }

    $qs = Parse-MlzQueryStringMap -Query $uri.Query
    if (-not $qs.ContainsKey('api-version') -or $qs['api-version'] -cne $ExpectedApiVersion) { return $false }
    if (-not $qs.ContainsKey('currencyCode') -or $qs['currencyCode'] -cne $ExpectedCurrencyCode) { return $false }
    if (-not $qs.ContainsKey('meterRegion') -or $qs['meterRegion'] -cne $ExpectedMeterRegion) { return $false }
    if (-not $qs.ContainsKey('$filter') -or $qs['$filter'] -cne $ExpectedFilter) { return $false }
    return $true
}

function Get-MissionLzPrices {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@544e096b.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [switch]$LivePricing,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$HttpRequester,
        [System.Net.Http.HttpMessageHandler]$HttpHandler,
        [scriptblock]$ClockFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$RetailPricesPath,
        [System.Collections.IDictionary]$UsageAssumptions = @{}
    )

    $bundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot -RetailPricesPath $RetailPricesPath
    $contract = $bundle.Contract
    $snapshot = $bundle.RetailPrices
    if ($null -eq $snapshot -or $snapshot -isnot [System.Collections.IDictionary] -or -not $snapshot.Contains('items')) {
        throw 'MissionLZ retail prices snapshot (site/deploy/missionlz-retail-prices.snapshot.json) is missing or invalid.'
    }

    $limits = if ($null -ne $contract -and $contract.Contains('safeLimits') -and $contract['safeLimits'] -is [System.Collections.IDictionary]) {
        $contract['safeLimits']
    } else { @{} }
    $maxJsonBytes = if ($limits.Contains('maxJsonBytes')) { [int]$limits['maxJsonBytes'] } else { 524288 }
    $maxEstimateSanity = if ($limits.Contains('maxEstimateUsdSanity')) { [decimal]$limits['maxEstimateUsdSanity'] } else { [decimal]100000 }
    $maxLivePages = if ($limits.Contains('maxLivePricePages')) { [int]$limits['maxLivePricePages'] } else { 5 }
    $maxLiveRequests = if ($limits.Contains('maxLivePriceRequests')) { [int]$limits['maxLivePriceRequests'] } else { 60 }
    $budgetSec = if ($limits.Contains('livePriceBudgetSeconds')) { [int]$limits['livePriceBudgetSeconds'] } else { 60 }
    $warnDays = if ($snapshot.Contains('snapshotWarnDays') -and $null -ne $snapshot['snapshotWarnDays']) {
        [int]$snapshot['snapshotWarnDays']
    } elseif ($limits.Contains('snapshotWarnDays')) {
        [int]$limits['snapshotWarnDays']
    } else { 30 }

    $cloud = ([string]$Config['cloud']).Trim().ToLowerInvariant()
    $region = ([string]$Config['location']).Trim().ToLowerInvariant()
    $isLab = ($Config.Contains('isLab') -and $Config['isLab'] -eq $true)
    $pricedAtStr = if ($snapshot.Contains('pricedAtUtc')) { [string]$snapshot['pricedAtUtc'] } else { '' }
    $isStale = $false
    $ageDays = 0.0
    if (-not (Test-IsoUtcTimestamp -Value $pricedAtStr)) {
        $isStale = $true
    }
    else {
        $pricedAt = [DateTimeOffset]::Parse($pricedAtStr, [System.Globalization.CultureInfo]::InvariantCulture)
        $ageDays = ($NowUtc - $pricedAt).TotalDays
        if ($ageDays -gt $warnDays -or $ageDays -lt -1) {
            $isStale = $true
        }
    }

    $snapSource = if ($snapshot.Contains('priceSource') -and -not [string]::IsNullOrWhiteSpace([string]$snapshot['priceSource'])) {
        [string]$snapshot['priceSource']
    } else { 'missionlz-retail-prices-snapshot' }

    $meterDefs = if ($null -ne $contract -and $contract.Contains('meterDefinitions') -and $null -ne $contract['meterDefinitions']) {
        @($contract['meterDefinitions'])
    } else { @() }
    $meterDefMap = @{}
    foreach ($md in $meterDefs) {
        if ($null -ne $md -and $md.Contains('meterKey')) {
            $meterDefMap[[string]$md['meterKey']] = $md
        }
    }

    $resolveFromItems = {
        param([object[]]$ItemsList, [string]$SourceName, [string]$PricedAt, [bool]$UsedLiveFlag, [bool]$StaleFlag, [double]$AgeVal)
        $resolved = [ordered]@{}
        $regionMeters = @{}
        $globalMeters = @{}
        foreach ($it in @($ItemsList)) {
            if ($null -eq $it -or $it -isnot [System.Collections.IDictionary]) { continue }
            $ic = ([string]$it['cloud']).Trim().ToLowerInvariant()
            if ($ic -ne $cloud) { continue }
            $ir = ([string]$it['region']).Trim().ToLowerInvariant()
            $mk = [string]$it['meterKey']
            if ($ir -eq $region) {
                $regionMeters[$mk] = $it
            }
            elseif ($ir -eq 'global') {
                $globalMeters[$mk] = $it
            }
        }
        $allKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($k in $meterDefMap.Keys) { [void]$allKeys.Add($k) }
        foreach ($k in $regionMeters.Keys) { [void]$allKeys.Add($k) }
        foreach ($k in $globalMeters.Keys) { [void]$allKeys.Add($k) }

        foreach ($mk in $allKeys) {
            $hit = if ($regionMeters.ContainsKey($mk)) { $regionMeters[$mk] }
            elseif ($globalMeters.ContainsKey($mk)) { $globalMeters[$mk] }
            else { $null }
            if ($null -eq $hit) { continue }

            $u = [string]$hit['unit']
            if ($meterDefMap.ContainsKey($mk)) {
                $mDef = $meterDefMap[$mk]
                $allowedUnits = if ($mDef.Contains('allowedUnits')) { @($mDef['allowedUnits']) } else { @([string]$mDef['unit']) }
                if (-not ($allowedUnits -contains $u)) {
                    throw "Unrecognized billing unit '$u' for meter '$mk' (allowed: $($allowedUnits -join ', '))."
                }
            }
            $rawPrice = $hit['retailPrice']
            $rp = if ($rawPrice -is [decimal]) {
                $rawPrice
            }
            elseif ($rawPrice -is [double] -or $rawPrice -is [float]) {
                [decimal]::Parse(([double]$rawPrice).ToString('G15', [System.Globalization.CultureInfo]::InvariantCulture), [System.Globalization.CultureInfo]::InvariantCulture)
            }
            else {
                [decimal]::Parse([string]$rawPrice, [System.Globalization.CultureInfo]::InvariantCulture)
            }
            if ($rp -lt 0 -or $rp -gt $maxEstimateSanity) {
                throw "Meter '$mk' price '$rp' out of sanity bounds."
            }
            $resolved[$mk] = [ordered]@{
                meterKey    = $mk
                unit        = $u
                retailPrice = $rp
                region      = [string]$hit['region']
            }
        }
        return [pscustomobject]@{
            PriceSource    = $SourceName
            PricedAtUtc    = $PricedAt
            AgeDays        = $AgeVal
            IsStale        = $StaleFlag
            StaleWarning   = $StaleFlag
            UsedLive       = $UsedLiveFlag
            FallbackReason = $null
            Items          = $resolved
            RawItems       = $ItemsList
        }
    }

    if (-not $LivePricing -or $cloud -cne 'commercial') {
        $res = & $resolveFromItems @($snapshot['items']) $snapSource $pricedAtStr $false $isStale $ageDays
        if ($LivePricing -and $cloud -cne 'commercial') {
            $res.FallbackReason = 'Live pricing is only supported for commercial cloud; fell back to snapshot.'
            Write-Warning "Live Azure Retail Prices queries are commercial-only; using bundled US Gov snapshot rates for '$region'."
        }
        return $res
    }

    # Opt-in live Commercial Retail Prices query with atomic all-or-nothing snapshot fallback
    $ua = if ($UsageAssumptions.Count -gt 0) {
        $UsageAssumptions
    } elseif ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) {
        $Config['usageAssumptions']
    } else { @{} }
    $fwSku = [string]$Config['firewallSkuTier']
    $fwDataMeterKey = if ($fwSku -ieq 'Premium') { 'nva:DataProcessedPremium' } else { 'nva:DataProcessed' }
    $fwDataGbNeeded = if ($Config.Contains('firewallDataProcessedGb') -and $null -ne $Config['firewallDataProcessedGb']) {
        [decimal]$Config['firewallDataProcessedGb']
    } elseif ($ua.Contains('firewallDataGb')) {
        [decimal]$ua['firewallDataGb']
    } elseif ($ua.Contains('nvaDataProcessedGb')) {
        [decimal]$ua['nvaDataProcessedGb']
    } elseif ($isLab) { [decimal]10 } else { [decimal]500 }
    $deployBastion = ($Config.Contains('deployBastion') -and $Config['deployBastion'] -eq $true)
    $deployWinVm = ($Config.Contains('deployWindowsVirtualMachine') -and $Config['deployWindowsVirtualMachine'] -eq $true)
    $deployLinVm = ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true)
    $deployIdentity = ($Config.Contains('deployIdentity') -and $Config['deployIdentity'] -eq $true)
    $deployAdds = ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true)
    $deployNat = ($Config.Contains('deployHubNatGateway') -and $Config['deployHubNatGateway'] -eq $true)
    $deployVpn = ($Config.Contains('deployVpnGateway') -and $Config['deployVpnGateway'] -eq $true)
    $deploySentinel = ($Config.Contains('deploySentinel') -and $Config['deploySentinel'] -eq $true)
    $deployTrafficAnalytics = ($Config.Contains('deployNetworkWatcherTrafficAnalytics') -and $Config['deployNetworkWatcherTrafficAnalytics'] -eq $true)
    $deployDefenderStd = ($Config.Contains('deployDefender') -and $Config['deployDefender'] -eq $true -and $Config.Contains('defenderSkuTier') -and ([string]$Config['defenderSkuTier']) -ieq 'Standard')
    $logStorageSku = if ($Config.Contains('logStorageSkuName') -and -not [string]::IsNullOrWhiteSpace([string]$Config['logStorageSkuName'])) {
        [string]$Config['logStorageSkuName']
    } elseif ($isLab) { 'Standard_LRS' } else { 'Standard_GRS' }
    $storageMeter = switch ($logStorageSku.ToUpperInvariant()) {
        'STANDARD_LRS'   { 'storage:LRS' }
        'STANDARD_ZRS'   { 'storage:ZRS' }
        'STANDARD_RAGRS' { 'storage:RAGRS' }
        default          { 'storage:GRS' }
    }

    $peDataGb = if ($ua.Contains('privateEndpointDataProcessedGb')) { [decimal]$ua['privateEndpointDataProcessedGb'] } elseif ($isLab) { [decimal]1 } else { [decimal]100 }
    $dnsQueriesRaw = if ($ua.Contains('privateDnsQueryCount')) { [decimal]$ua['privateDnsQueryCount'] } elseif ($isLab) { [decimal]100000 } else { [decimal]1000000 }
    $dnsQueryMillionsNeeded = [math]::Round(($dnsQueriesRaw / [decimal]1000000), 6)
    $dcrDropGbNeeded = if ($ua.Contains('dcrDropProcessingGb')) { [decimal]$ua['dcrDropProcessingGb'] } elseif ($isLab) { [decimal]0.05 } else { [decimal]1 }
    $flowGbNeeded = if ($Config.Contains('flowLogsGb') -and $null -ne $Config['flowLogsGb']) { [decimal]$Config['flowLogsGb'] } elseif ($ua.Contains('flowLogsGb')) { [decimal]$ua['flowLogsGb'] } elseif ($isLab) { [decimal]1 } else { [decimal]20 }
    $interAzGbNeeded = if ($ua.Contains('networkInterAzEgressGb')) { [decimal]$ua['networkInterAzEgressGb'] } elseif ($isLab) { [decimal]1 } else { [decimal]100 }
    $natDataGbNeeded = if ($ua.Contains('natGatewayDataProcessedGb')) { [decimal]$ua['natGatewayDataProcessedGb'] } elseif ($isLab) { [decimal]10 } else { [decimal]500 }
    $diagStorageGb = if ($Config.Contains('diagStorageGb') -and $null -ne $Config['diagStorageGb']) {
        [decimal]$Config['diagStorageGb']
    } elseif ($ua.Contains('diagStorageGb')) {
        [decimal]$ua['diagStorageGb']
    } else { [decimal](3 + $(if ($deployIdentity) { 1 } else { 0 })) * 10 }
    $cmkVmCount = 1 + $(if ($deployWinVm -or $deployLinVm) { 1 } else { 0 }) + $(if ($deployAdds) { 1 } else { 0 })
    $subCountUnique = @((Get-MlzTargetSubscriptions -Config $Config).Unique).Count

    $neededMeters = [ordered]@{
        "firewall:$fwSku"                  = [decimal]1
        $fwDataMeterKey                    = $fwDataGbNeeded
        'privateEndpoint:Standard'         = [decimal]14
        'privateEndpoint:DataProcessed'    = $peDataGb
        'privateDnsZone:Zone'              = [decimal]15
        'privateDns:Queries'               = $dnsQueryMillionsNeeded
        'publicIp:Static'                  = [decimal]2
        'cmkTempVm:Standard_D2ds_v5'       = [decimal]$cmkVmCount
        'keyVault:HsmKey'                  = [decimal]$cmkVmCount
        'logAnalytics:PerGB2018'           = [decimal]1
        'logAnalytics:ExtendedRetention'   = [decimal]1
        'logAnalytics:BasicAuxQuery'       = [decimal]1
        'dcr:DropProcessing'               = $dcrDropGbNeeded
        'flowLogs:PerGB'                   = $flowGbNeeded
        'network:InterAzEgress'            = $interAzGbNeeded
        $storageMeter                      = $diagStorageGb
    }
    if ($deployDefenderStd) {
        $defSrvCount = [math]::Max(1, $(if ($deployWinVm -or $deployLinVm) { 1 } else { 0 }) + $(if ($deployAdds) { 2 } else { 0 }))
        $neededMeters['defender:ServersP2'] = [decimal]$defSrvCount
        $neededMeters['defender:Storage'] = [decimal]1
        $neededMeters['defender:KeyVault'] = [decimal]$cmkVmCount
        $neededMeters['defender:Arm'] = [decimal]$subCountUnique
    }
    if ($deploySentinel) { $neededMeters['sentinel:PerGB'] = [decimal]1 }
    if ($deployTrafficAnalytics) {
        $neededMeters['trafficAnalytics:PerGB'] = $flowGbNeeded
        $neededMeters['trafficAnalytics:PerGB10Min'] = $flowGbNeeded
    }
    if ($deployBastion) { $neededMeters['bastion:Standard'] = [decimal]1 }
    if ($deployWinVm) { $neededMeters['vm:Standard_DS1_v2'] = [decimal]1 }
    if ($deployLinVm -or $deployAdds) { $neededMeters['vm:Standard_D2s_v3'] = [decimal]1 }
    if ($deployAdds) { $neededMeters['disk:P10_LRS'] = [decimal]2 }
    if ($deployNat) {
        $neededMeters['natGateway:Standard'] = [decimal]1
        $neededMeters['natGateway:DataProcessed'] = $natDataGbNeeded
        $neededMeters['publicIpPrefix:Standard'] = [decimal]4
    }
    if ($deployVpn) {
        $vpnSku = [string]$Config['vpnGatewaySku']
        $neededMeters["vpnGateway:$vpnSku"] = [decimal]1
        $neededMeters['vpnGateway:S2SConnection'] = [decimal]1
    }

    $liveItems = [System.Collections.Generic.List[object]]::new()
    $apiVer = if ($null -ne $contract -and $contract.Contains('retailPricesApiVersion') -and -not [string]::IsNullOrWhiteSpace([string]$contract['retailPricesApiVersion'])) {
        [string]$contract['retailPricesApiVersion']
    } else { '2023-01-01-preview' }
    $getClock = if ($null -ne $ClockFn) { $ClockFn } else { { [DateTimeOffset]::UtcNow } }
    $doSleep = if ($null -ne $SleepFn) { $SleepFn } else { { param($sec) if ($sec -gt 0) { Start-Sleep -Seconds $sec } } }
    $deadline = (& $getClock).AddSeconds($budgetSec)
    $reqCount = 0

    $ownsHandler = ($null -eq $HttpRequester -and $null -eq $HttpHandler)
    $handler = $null
    $client = $null
    try {
        if ($null -eq $HttpRequester) {
            $handler = if ($null -ne $HttpHandler) { $HttpHandler } else { New-DeployPricesHttpHandler }
            $client = [System.Net.Http.HttpClient]::new($handler, $ownsHandler)
            $client.Timeout = [timespan]::FromSeconds(10)
        }

        if ($region -cnotmatch '\A[a-z0-9]{2,32}\z') {
            throw "Invalid region '$region' for live pricing query."
        }

        foreach ($mk in $neededMeters.Keys) {
            if (-not $meterDefMap.ContainsKey($mk)) { continue }
            $mDef = $meterDefMap[$mk]
            if (-not $mDef.Contains('armFilterSpec') -or $mDef['armFilterSpec'] -isnot [System.Collections.IDictionary]) { continue }
            $spec = $mDef['armFilterSpec']
            $clauses = [System.Collections.Generic.List[string]]::new()
            $clauses.Add("priceType eq '$(Escape-MlzODataLiteral ([string]$spec['priceType']))'")
            $clauses.Add("serviceName eq '$(Escape-MlzODataLiteral ([string]$spec['serviceName']))'")
            if ($spec.Contains('productName')) { $clauses.Add("productName eq '$(Escape-MlzODataLiteral ([string]$spec['productName']))'") }
            if ($spec.Contains('skuName')) { $clauses.Add("skuName eq '$(Escape-MlzODataLiteral ([string]$spec['skuName']))'") }
            if ($spec.Contains('meterName')) { $clauses.Add("meterName eq '$(Escape-MlzODataLiteral ([string]$spec['meterName']))'") }
            if ($spec.Contains('armSkuNameTemplate')) {
                $skuVal = [string]$spec['armSkuNameTemplate']
                if ($skuVal -cnotmatch '\AStandard_[A-Za-z0-9_]{2,40}\z') { throw "Invalid armSkuName '$skuVal'." }
                $clauses.Add("armSkuName eq '$(Escape-MlzODataLiteral $skuVal)'")
            }
            $srcReg = [string]$spec['armRegionSource']
            switch ($srcReg) {
                'Global'       { $armReg = 'Global'; $storedReg = 'Global' }
                'empty'        { $armReg = ''; $storedReg = 'Global' }
                'configRegion' { $armReg = $region; $storedReg = $region }
                default        { throw "Unsupported armRegionSource '$srcReg' for meter '$mk'." }
            }
            $clauses.Add("armRegionName eq '$(Escape-MlzODataLiteral $armReg)'")
            $filterExpr = $clauses -join ' and '
            $baseUrl = "https://prices.azure.com/api/retail/prices?api-version=$apiVer&currencyCode='USD'&meterRegion='primary'&`$filter=$([Uri]::EscapeDataString($filterExpr))"

            $primaryItems = [System.Collections.Generic.List[object]]::new()
            $regionalFallbackItems = [System.Collections.Generic.List[object]]::new()
            $nextUrl = $baseUrl
            $page = 0

            while (-not [string]::IsNullOrWhiteSpace($nextUrl)) {
                $page++
                if ($page -gt $maxLivePages) { throw "Exceeded maxLivePricePages ($maxLivePages) for '$mk'." }
                if ((& $getClock) -gt $deadline) { throw "Live pricing wall-clock budget ($budgetSec s) exceeded." }

                $retries = 0
                $rawBody = $null
                while ($true) {
                    if ((& $getClock) -gt $deadline) { throw "Live pricing wall-clock budget ($budgetSec s) exceeded." }
                    $reqCount++
                    if ($reqCount -gt $maxLiveRequests) { throw "Exceeded maxLivePriceRequests ($maxLiveRequests)." }

                    if ($null -ne $HttpRequester) {
                        $respObj = & $HttpRequester $nextUrl $handler
                        $statusCode = [int]$respObj.StatusCode
                        if (($statusCode -eq 429 -or $statusCode -eq 503) -and $retries -lt 2) {
                            $retries++
                            $hasRa = ($respObj.PSObject.Properties['RetryAfterSeconds'] -and $null -ne $respObj.RetryAfterSeconds)
                            $waitSec = if ($hasRa) { [Math]::Max(0, [Math]::Min(5, [int]$respObj.RetryAfterSeconds)) } else { 1 }
                            & $doSleep $waitSec
                            continue
                        }
                        if ($statusCode -ne 200) { throw "HTTP $statusCode returned by Retail Prices API." }
                        $rawBody = [string]$respObj.Body
                        if ([System.Text.Encoding]::UTF8.GetByteCount($rawBody) -gt $maxJsonBytes) {
                            throw "Live pricing response exceeds $maxJsonBytes decompressed bytes."
                        }
                        break
                    }
                    else {
                        $resp = $client.GetAsync($nextUrl).GetAwaiter().GetResult()
                        try {
                            $sc = [int]$resp.StatusCode
                            if (($sc -eq 429 -or $sc -eq 503) -and $retries -lt 2) {
                                $retries++
                                $waitSec = 1
                                if ($resp.Headers.RetryAfter) {
                                    if ($null -ne $resp.Headers.RetryAfter.Delta) {
                                        [double]$rawSec = [Math]::Ceiling($resp.Headers.RetryAfter.Delta.TotalSeconds)
                                        $waitSec = [int][Math]::Max(0.0, [Math]::Min(5.0, $rawSec))
                                    }
                                    elseif ($null -ne $resp.Headers.RetryAfter.Date) {
                                        $nowCk = & $getClock
                                        [double]$rawSec = [Math]::Ceiling(($resp.Headers.RetryAfter.Date - $nowCk).TotalSeconds)
                                        $waitSec = [int][Math]::Max(0.0, [Math]::Min(5.0, $rawSec))
                                    }
                                }
                                & $doSleep $waitSec
                                continue
                            }
                            if ($sc -ne 200) { throw "HTTP $sc returned by Retail Prices API." }
                            $stream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                            try {
                                $ms = [System.IO.MemoryStream]::new()
                                $buf = [byte[]]::new(8192)
                                $total = 0
                                while (($r = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                                    $total += $r
                                    if ($total -gt $maxJsonBytes) {
                                        throw "Live pricing decompressed stream exceeds $maxJsonBytes bytes."
                                    }
                                    $ms.Write($buf, 0, $r)
                                }
                                $rawBody = ([System.Text.UTF8Encoding]::new($false, $true)).GetString($ms.ToArray())
                                $ms.Dispose()
                            }
                            finally {
                                $stream.Dispose()
                            }
                            break
                        }
                        finally {
                            $resp.Dispose()
                        }
                    }
                }

                $payload = Read-DeployJsonSafe -RawText $rawBody -MaxBytes $maxJsonBytes -MaxDepth 12
                $allowZeroPrice = ($mDef.Contains('minFloorUsd') -and [decimal]$mDef['minFloorUsd'] -eq 0)
                foreach ($it in @($payload['Items'])) {
                    if ($null -eq $it -or $it -isnot [System.Collections.IDictionary]) { continue }
                    if ([string]$it['currencyCode'] -cne 'USD') { continue }
                    $rp = [decimal]::Parse([string]$it['retailPrice'], [System.Globalization.CultureInfo]::InvariantCulture)
                    if ($rp -lt 0 -or ($rp -eq 0 -and -not $allowZeroPrice) -or $rp -gt $maxEstimateSanity) { continue }
                    $u = [string]$it['unitOfMeasure']
                    $allowedUnits = if ($mDef.Contains('allowedUnits')) { @($mDef['allowedUnits']) } else { @([string]$mDef['unit']) }
                    if (-not ($allowedUnits -contains $u)) {
                        throw "Unrecognized live billing unit '$u' for '$mk'."
                    }
                    $tierMin = if ($it.Contains('tierMinimumUnits') -and $null -ne $it['tierMinimumUnits']) {
                        [decimal]::Parse([string]$it['tierMinimumUnits'], [System.Globalization.CultureInfo]::InvariantCulture)
                    } else { [decimal]0 }
                    $entry = [ordered]@{
                        cloud            = 'commercial'
                        region           = $storedReg
                        meterKey         = $mk
                        unit             = $u
                        retailPrice      = $rp
                        tierMinimumUnits = $tierMin
                        skuName          = if ($it.Contains('skuName')) { [string]$it['skuName'] } else { '' }
                        meterName        = if ($it.Contains('meterName')) { [string]$it['meterName'] } else { '' }
                        productName      = if ($it.Contains('productName')) { [string]$it['productName'] } else { '' }
                    }
                    $isPrim = ($it.Contains('isPrimaryMeterRegion') -and [bool]$it['isPrimaryMeterRegion'] -eq $true)
                    if ($isPrim) {
                        $primaryItems.Add($entry)
                    }
                    else {
                        $itemArmReg = if ($it.Contains('armRegionName') -and $null -ne $it['armRegionName']) { ([string]$it['armRegionName']).Trim().ToLowerInvariant() } else { '' }
                        if ($srcReg -eq 'configRegion' -and ([string]::IsNullOrEmpty($itemArmReg) -or $itemArmReg -eq $region)) {
                            $regionalFallbackItems.Add($entry)
                        }
                        elseif ($srcReg -ne 'configRegion') {
                            $regionalFallbackItems.Add($entry)
                        }
                    }
                }

                $nl = $payload['NextPageLink']
                if ($null -eq $nl -or [string]::IsNullOrWhiteSpace([string]$nl)) {
                    $nextUrl = $null
                }
                else {
                    if (-not (Test-MlzValidNextPageLink -NextUrl ([string]$nl) -ExpectedApiVersion $apiVer -ExpectedCurrencyCode "'USD'" -ExpectedMeterRegion "'primary'" -ExpectedFilter $filterExpr)) {
                        throw "Rejected untrusted NextPageLink in Retail Prices API response."
                    }
                    $nextUrl = [string]$nl
                }
            }

            $matchedForMeter = @(if ($primaryItems.Count -gt 0) { $primaryItems } else { $regionalFallbackItems })
            if ($matchedForMeter.Count -eq 1) {
                $liveItems.Add($matchedForMeter[0])
            }
            elseif ($matchedForMeter.Count -gt 1) {
                if ([string]$mDef['tierMode'] -eq 'graduated') {
                    $sortedTiers = @($matchedForMeter | Sort-Object { [decimal]$_['tierMinimumUnits'] })
                    $modeledQty = [decimal]$neededMeters[$mk]
                    $qPeriod = if ($mDef.Contains('quantityPeriod')) { ([string]$mDef['quantityPeriod']).ToLowerInvariant() } else { 'month' }
                    if ($qPeriod -eq 'hour') { $modeledQty = $modeledQty * [decimal]744 }
                    elseif ($qPeriod -eq 'day') { $modeledQty = $modeledQty * [decimal]31 }
                    $billQty = if ($mDef.Contains('billingUnitQuantity') -and [decimal]$mDef['billingUnitQuantity'] -gt 0) { [decimal]$mDef['billingUnitQuantity'] } else { [decimal]1 }
                    $unitsCount = $modeledQty / $billQty
                    $effRate = [decimal]$sortedTiers[0]['retailPrice']
                    if ($unitsCount -gt 0) {
                        $totalCost = [decimal]0
                        for ($ti = 0; $ti -lt $sortedTiers.Count; $ti++) {
                            $tStart = [decimal]$sortedTiers[$ti]['tierMinimumUnits']
                            $tEnd = if (($ti + 1) -lt $sortedTiers.Count) { [decimal]$sortedTiers[$ti + 1]['tierMinimumUnits'] } else { [decimal]::MaxValue }
                            if ($unitsCount -gt $tStart) {
                                $inTier = [math]::Min($unitsCount, $tEnd) - $tStart
                                $totalCost += ($inTier * [decimal]$sortedTiers[$ti]['retailPrice'])
                            }
                        }
                        $effRate = [math]::Round(($totalCost / $unitsCount), 6)
                    }
                    $liveItems.Add([ordered]@{
                        cloud       = 'commercial'
                        region      = $storedReg
                        meterKey    = $mk
                        unit        = [string]$sortedTiers[0]['unit']
                        retailPrice = $effRate
                    })
                }
                elseif ($mk -match '\A(?:vm|cmkTempVm):') {
                    $regular = @($matchedForMeter | Where-Object {
                        $_['skuName'] -notmatch '(?i)\b(?:Spot|Low Priority)\b' -and
                        $_['meterName'] -notmatch '(?i)\b(?:Spot|Low Priority)\b'
                    })
                    $winRegular = @($regular | Where-Object { $_['productName'] -match '(?i)\bWindows\b' })
                    $pool = @(if ($winRegular.Count -gt 0) { $winRegular } elseif ($regular.Count -gt 0) { $regular })
                    if ($pool.Count -eq 1) {
                        $liveItems.Add($pool[0])
                    }
                    elseif ($pool.Count -gt 1) {
                        $sameSku = @($pool | ForEach-Object { $_['skuName'] } | Sort-Object -Unique)
                        if ($winRegular.Count -eq $pool.Count -and $sameSku.Count -le 1) {
                            $chosen = $pool | Sort-Object { [decimal]$_['retailPrice'] } -Descending | Select-Object -First 1
                            $liveItems.Add($chosen)
                        }
                        else {
                            throw "Ambiguous live pricing match ($($pool.Count) items) for '$mk'."
                        }
                    }
                    else {
                        throw "Ambiguous live pricing match ($($matchedForMeter.Count) items) for '$mk'."
                    }
                }
                else {
                    throw "Ambiguous live pricing match ($($matchedForMeter.Count) items) for '$mk'."
                }
            }
        }

        if ($liveItems.Count -eq 0) {
            throw 'Live pricing returned zero resolved meters.'
        }
        $nowIso = $NowUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $res = & $resolveFromItems $liveItems.ToArray() 'azure-retail-prices-live' $nowIso $true $false 0.0
        $res | Add-Member -NotePropertyName 'ApiVersion' -NotePropertyValue $apiVer -Force
        return $res
    }
    catch {
        $fb = & $resolveFromItems @($snapshot['items']) $snapSource $pricedAtStr $false $isStale $ageDays
        $fb.FallbackReason = Protect-DeploySecrets -InputText ([regex]::Replace([string]$_.Exception.Message, '[\x00-\x1F\x7F-\x9F]', ''))
        return $fb
    }
    finally {
        if ($null -ne $client) { $client.Dispose() }
        if ($ownsHandler -and $null -ne $handler) { $handler.Dispose() }
    }
}

function Get-MissionLzCostEstimate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        $PriceData,
        [switch]$LivePricing,
        [switch]$Unattended,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$HttpRequester,
        [System.Net.Http.HttpMessageHandler]$HttpHandler,
        [scriptblock]$ClockFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$RetailPricesPath,
        [decimal]$RetryBufferUsd = 5.0,
        [System.Collections.IDictionary]$UsageAssumptions = @{}
    )

    if ($null -eq $PriceData) {
        $PriceData = Get-MissionLzPrices -Config $Config -LivePricing:$LivePricing -NowUtc $NowUtc `
            -HttpRequester $HttpRequester -HttpHandler $HttpHandler -ClockFn $ClockFn -SleepFn $SleepFn `
            -RepoRoot $RepoRoot -ContractRoot $ContractRoot -RetailPricesPath $RetailPricesPath -UsageAssumptions $UsageAssumptions
        Assert-DeployLivePricingPolicy -PriceData $PriceData -Config $Config -LivePricing:$LivePricing -Unattended:$Unattended
    }

    $cloud = ([string]$Config['cloud']).Trim().ToLowerInvariant()
    $region = ([string]$Config['location']).Trim().ToLowerInvariant()
    $isLab = ($Config.Contains('isLab') -and $Config['isLab'] -eq $true)

    $horizonHours = if ($isLab) {
        if ($Config.Contains('horizonHours') -and $null -ne $Config['horizonHours']) { [decimal]$Config['horizonHours'] }
        elseif ($Config.Contains('horizonDays') -and $null -ne $Config['horizonDays']) { [decimal]$Config['horizonDays'] * 24 }
        else { [decimal]4 }
    } else {
        [decimal]744
    }
    $monthlyHours = [decimal]744

    $pricedAtStr = [string]$PriceData.PricedAtUtc
    $ageDays = [double]$PriceData.AgeDays
    $isStale = [bool]$PriceData.IsStale
    $resolvedItems = $PriceData.Items

    $missingMeters = [System.Collections.Generic.List[string]]::new()
    $lineItems = [System.Collections.Generic.List[object]]::new()
    $disclosedMeters = [System.Collections.Generic.List[object]]::new()

    $addMeterLine = {
        param(
            [string]$Name,
            [string]$MeterKey,
            [decimal]$Quantity,
            [ValidateSet('Hourly', 'MonthlyFixed', 'PerGb', 'OneTimeHours')][string]$BillingMode,
            [decimal]$BurstHours = 1,
            [decimal]$MonthlyQuantityCap = -1
        )
        if ($Quantity -le 0) { return }
        $m = if ($resolvedItems.Contains($MeterKey)) { $resolvedItems[$MeterKey] } else { $null }

        if ($null -eq $m) {
            if (-not $missingMeters.Contains("${cloud}:${region}:${MeterKey}")) {
                $missingMeters.Add("${cloud}:${region}:${MeterKey}")
            }
            $lineItems.Add([ordered]@{
                name           = $Name
                meterKey       = $MeterKey
                quantity       = $Quantity
                unitPriceUsd   = $null
                horizonUsd     = $null
                monthly744hUsd = $null
                missing        = $true
            })
            return
        }

        $rate = [decimal]$m['retailPrice']
        $hUsd = [decimal]0
        $mUsd = [decimal]0
        switch ($BillingMode) {
            'Hourly' {
                $hUsd = [math]::Round($rate * $Quantity * $horizonHours, 4)
                $mUsd = [math]::Round($rate * $Quantity * $monthlyHours, 4)
            }
            'MonthlyFixed' {
                # Fixed monthly ceiling (not prorated down in worst-case ceiling)
                $hUsd = [math]::Round($rate * $Quantity, 4)
                $mUsd = [math]::Round($rate * $Quantity, 4)
            }
            'PerGb' {
                $hUsd = [math]::Round($rate * $Quantity, 4)
                $uncappedMonthlyQty = $Quantity * ([math]::Max([decimal]1, [math]::Ceiling($monthlyHours / [math]::Max([decimal]1, $horizonHours))))
                $effMonthlyQty = if ($MonthlyQuantityCap -ge 0) { [math]::Min($uncappedMonthlyQty, $MonthlyQuantityCap) } else { $uncappedMonthlyQty }
                $mUsd = [math]::Round($rate * $effMonthlyQty, 4)
            }
            'OneTimeHours' {
                $hUsd = [math]::Round($rate * $Quantity * $BurstHours, 4)
                $mUsd = [math]::Round($rate * $Quantity * $BurstHours, 4)
            }
        }
        $lineItems.Add([ordered]@{
            name           = $Name
            meterKey       = $MeterKey
            quantity       = $Quantity
            unitPriceUsd   = $rate
            unit           = [string]$m['unit']
            horizonUsd     = $hUsd
            monthly744hUsd = $mUsd
            missing        = $false
        })
    }

    $addDisclosedMeter = {
        param(
            [string]$Name,
            [string]$MeterKey,
            [string]$Note
        )
        $m = if ($resolvedItems.Contains($MeterKey)) { $resolvedItems[$MeterKey] } else { $null }
        if ($null -eq $m) {
            if (-not $missingMeters.Contains("${cloud}:${region}:${MeterKey}")) {
                $missingMeters.Add("${cloud}:${region}:${MeterKey}")
            }
            $disclosedMeters.Add([ordered]@{
                name         = $Name
                meterKey     = $MeterKey
                unit         = $null
                unitPriceUsd = $null
                missing      = $true
                note         = $Note
            })
            return
        }
        $disclosedMeters.Add([ordered]@{
            name         = $Name
            meterKey     = $MeterKey
            unit         = [string]$m['unit']
            unitPriceUsd = [decimal]$m['retailPrice']
            missing      = $false
            note         = $Note
        })
    }

    $ua = if ($UsageAssumptions.Count -gt 0) {
        $UsageAssumptions
    } elseif ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) {
        $Config['usageAssumptions']
    } else { @{} }
    $fwSku = [string]$Config['firewallSkuTier']
    $fwDataMeterKey = if ($fwSku -ieq 'Premium') { 'nva:DataProcessedPremium' } else { 'nva:DataProcessed' }
    $fwDataGb = if ($Config.Contains('firewallDataProcessedGb') -and $null -ne $Config['firewallDataProcessedGb']) {
        [decimal]$Config['firewallDataProcessedGb']
    } elseif ($ua.Contains('firewallDataGb')) {
        [decimal]$ua['firewallDataGb']
    } elseif ($ua.Contains('nvaDataProcessedGb')) {
        [decimal]$ua['nvaDataProcessedGb']
    } elseif ($isLab) { [decimal]10 } else { [decimal]500 }
    $addPipCount = if ($Config.Contains('additionalFwPipCount') -and $null -ne $Config['additionalFwPipCount']) { [int]$Config['additionalFwPipCount'] } else { 0 }
    $deployBastion = ($Config.Contains('deployBastion') -and $Config['deployBastion'] -eq $true)
    $deployWinVm = ($Config.Contains('deployWindowsVirtualMachine') -and $Config['deployWindowsVirtualMachine'] -eq $true)
    $deployLinVm = ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true)
    $deployIdentity = ($Config.Contains('deployIdentity') -and $Config['deployIdentity'] -eq $true)
    $deployAdds = ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true)
    $deployNat = ($Config.Contains('deployHubNatGateway') -and $Config['deployHubNatGateway'] -eq $true)
    $deployVpn = ($Config.Contains('deployVpnGateway') -and $Config['deployVpnGateway'] -eq $true)
    $deploySentinel = ($Config.Contains('deploySentinel') -and $Config['deploySentinel'] -eq $true)
    $deployTrafficAnalytics = ($Config.Contains('deployNetworkWatcherTrafficAnalytics') -and $Config['deployNetworkWatcherTrafficAnalytics'] -eq $true)
    $deployDefenderStd = ($Config.Contains('deployDefender') -and $Config['deployDefender'] -eq $true -and $Config.Contains('defenderSkuTier') -and ([string]$Config['defenderSkuTier']) -ieq 'Standard')
    $logStorageSku = if ($Config.Contains('logStorageSkuName') -and -not [string]::IsNullOrWhiteSpace([string]$Config['logStorageSkuName'])) {
        [string]$Config['logStorageSkuName']
    } elseif ($isLab) { 'Standard_LRS' } else { 'Standard_GRS' }

    # Dynamic logAnalyticsOverrunUsd (1 GB/day pre-PATCH exposure: LA + Sentinel when enabled; honor explicit override)
    $explicitOverrun = $null
    if ($Config.Contains('logAnalyticsOverrunUsd') -and $null -ne $Config['logAnalyticsOverrunUsd']) {
        $rawOv = $Config['logAnalyticsOverrunUsd']
        if ($rawOv -is [bool] -or ($rawOv -is [string] -and [string]::IsNullOrWhiteSpace($rawOv))) {
            throw "Invalid logAnalyticsOverrunUsd '$rawOv'; expected finite number >= 0."
        }
        $ovDbl = [double]$rawOv
        if ([double]::IsNaN($ovDbl) -or [double]::IsInfinity($ovDbl) -or $ovDbl -lt 0) {
            throw "Invalid logAnalyticsOverrunUsd '$rawOv'; expected finite number >= 0."
        }
        $explicitOverrun = [math]::Round([decimal]$rawOv, 2)
    }
    if ($null -ne $explicitOverrun) {
        $overrunUsd = $explicitOverrun
    }
    else {
        $laRate = if ($resolvedItems.Contains('logAnalytics:PerGB2018')) { [decimal]$resolvedItems['logAnalytics:PerGB2018']['retailPrice'] } else { [decimal]5.00 }
        $sentRate = if ($deploySentinel -and $resolvedItems.Contains('sentinel:PerGB')) { [decimal]$resolvedItems['sentinel:PerGB']['retailPrice'] } else { [decimal]0 }
        $overrunUsd = [math]::Round(($laRate + $sentRate) * [decimal]1, 2)
    }

    # 1. Azure Firewall + Data Processed
    & $addMeterLine "Azure Firewall ($fwSku)" "firewall:$fwSku" 1 'Hourly'
    & $addMeterLine 'Azure Firewall Data Processed (GB)' $fwDataMeterKey $fwDataGb 'PerGb'

    # 2. Private Endpoints (14 minimal Core PEs + optional tier PEs) + Data Processed
    $peCount = 14 + $(if ($deployIdentity) { 4 } else { 0 }) + $(if ($deployWinVm -or $deployLinVm) { 1 } else { 0 }) + $(if ($deployAdds) { 1 } else { 0 })
    & $addMeterLine "Private Endpoints ($peCount)" 'privateEndpoint:Standard' $peCount 'Hourly'
    $peDataGb = if ($ua.Contains('privateEndpointDataProcessedGb')) { [decimal]$ua['privateEndpointDataProcessedGb'] } elseif ($isLab) { [decimal]1 } else { [decimal]100 }
    & $addMeterLine 'Private Endpoints Data Processed (GB)' 'privateEndpoint:DataProcessed' $peDataGb 'PerGb'

    # 3. 15 Private DNS Zones + Queries
    & $addMeterLine 'Private DNS Zones (15 MLZ zones)' 'privateDnsZone:Zone' 15 'MonthlyFixed'
    $dnsQueryMillions = if ($ua.Contains('privateDnsQueryCount')) { [math]::Round(([decimal]$ua['privateDnsQueryCount'] / [decimal]1000000), 6) } elseif ($isLab) { [decimal]0.1 } else { [decimal]1 }
    & $addMeterLine 'Private DNS Queries (millions)' 'privateDns:Queries' $dnsQueryMillions 'PerGb'

    # 4. Static Public IPs (2 AzFW + additionalFwPipCount + 1 Bastion + 2 Active-Active VPN GW)
    $pipCount = 2 + $addPipCount + $(if ($deployBastion) { 1 } else { 0 }) + $(if ($deployVpn) { 2 } else { 0 })
    & $addMeterLine "Static Public IPs ($pipCount)" 'publicIp:Static' $pipCount 'Hourly'

    # 5. Temporary CMK VMs (up to 3x: Hub storage + optional jumpbox KV + optional ADDS KV)
    $cmkVmCount = 1 + $(if ($deployWinVm -or $deployLinVm) { 1 } else { 0 }) + $(if ($deployAdds) { 1 } else { 0 })
    & $addMeterLine "CMK Temp VM Burst ($cmkVmCount x 1h)" 'cmkTempVm:Standard_D2ds_v5' $cmkVmCount 'OneTimeHours' 1

    # 6. Key Vault RSA-HSM 4096 Keys (1 per Premium CMK Key Vault, up to 3x)
    & $addMeterLine "Key Vault RSA-HSM Keys ($cmkVmCount)" 'keyVault:HsmKey' $cmkVmCount 'MonthlyFixed'

    # 7. Log Analytics ingestion (capped at 31 * dailyQuotaGb) + Sentinel + DCR drop + Extended Retention + Basic/Aux Query
    $laDailyGb = if ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb']) {
        [decimal]$Config['logAnalyticsDailyQuotaGb']
    } elseif ($isLab) { [decimal]0.05 } else { [decimal]1.0 }
    $horizonDaysCeil = [math]::Max([decimal]1, [math]::Ceiling($horizonHours / [decimal]24))
    $laIngestGb = if ($Config.Contains('logAnalyticsIngestionGb') -and $null -ne $Config['logAnalyticsIngestionGb']) {
        [decimal]$Config['logAnalyticsIngestionGb']
    } else {
        [math]::Round($laDailyGb * $horizonDaysCeil, 4)
    }
    $laMonthlyCapGb = [decimal]31 * $laDailyGb
    & $addMeterLine 'Log Analytics Ingestion (capped)' 'logAnalytics:PerGB2018' $laIngestGb 'PerGb' -MonthlyQuantityCap $laMonthlyCapGb
    if ($deploySentinel) {
        if ($Config.Contains('sentinelIngestionGb') -and $null -ne $Config['sentinelIngestionGb']) {
            & $addMeterLine 'Microsoft Sentinel PAYG' 'sentinel:PerGB' ([decimal]$Config['sentinelIngestionGb']) 'PerGb' -MonthlyQuantityCap $laMonthlyCapGb
        }
        elseif ($ua.Contains('sentinelDataGb')) {
            & $addMeterLine 'Microsoft Sentinel PAYG' 'sentinel:PerGB' ([decimal]$ua['sentinelDataGb']) 'PerGb' -MonthlyQuantityCap $laMonthlyCapGb
        }
        else {
            & $addMeterLine 'Microsoft Sentinel PAYG' 'sentinel:PerGB' $laIngestGb 'PerGb' -MonthlyQuantityCap $laMonthlyCapGb
        }
    }
    $dcrDropGb = if ($ua.Contains('dcrDropProcessingGb')) { [decimal]$ua['dcrDropProcessingGb'] } elseif ($isLab) { [decimal]0.05 } else { [decimal]1 }
    & $addMeterLine 'DCR Drop Processing (GB)' 'dcr:DropProcessing' $dcrDropGb 'PerGb'

    $extRetGb = if ($ua.Contains('logAnalyticsExtendedRetentionGb')) { [decimal]$ua['logAnalyticsExtendedRetentionGb'] } else { [decimal]0 }
    $retDaysCfg = if ($Config.Contains('logAnalyticsWorkspaceRetentionInDays') -and $null -ne $Config['logAnalyticsWorkspaceRetentionInDays']) { [int]$Config['logAnalyticsWorkspaceRetentionInDays'] } else { 30 }
    if ($extRetGb -gt 0 -or $retDaysCfg -gt 31) {
        $billExtRetGb = if ($extRetGb -gt 0) { $extRetGb } else { [decimal]1 }
        & $addMeterLine 'Log Analytics Extended Retention (>31d)' 'logAnalytics:ExtendedRetention' $billExtRetGb 'MonthlyFixed'
    }
    else {
        & $addDisclosedMeter 'Log Analytics Extended Retention (>31d)' 'logAnalytics:ExtendedRetention' 'Applies beyond 31 included days (0 GB modeled for 30-day default)'
    }

    $auxQueryGb = if ($ua.Contains('logAnalyticsBasicAuxQueryGb')) { [decimal]$ua['logAnalyticsBasicAuxQueryGb'] } else { [decimal]0 }
    if ($auxQueryGb -gt 0) {
        & $addMeterLine 'Log Analytics Basic/Aux Query Scanned (GB)' 'logAnalytics:BasicAuxQuery' $auxQueryGb 'PerGb'
    }
    else {
        & $addDisclosedMeter 'Log Analytics Basic/Aux Query Scanned (GB)' 'logAnalytics:BasicAuxQuery' 'Per-GB scan charge for Basic/Auxiliary log queries (0 GB modeled)'
    }

    # 8. VNet Flow Logs + optional Traffic Analytics (1h + 10-min option) + Inter-AZ Egress
    $flowGb = if ($Config.Contains('flowLogsGb') -and $null -ne $Config['flowLogsGb']) {
        [decimal]$Config['flowLogsGb']
    } elseif ($ua.Contains('flowLogsGb')) {
        [decimal]$ua['flowLogsGb']
    } elseif ($isLab) { [decimal]1 } else { [decimal]20 }
    & $addMeterLine 'VNet Flow Logs' 'flowLogs:PerGB' $flowGb 'PerGb'
    if ($deployTrafficAnalytics) {
        $taGb = if ($Config.Contains('trafficAnalyticsGb') -and $null -ne $Config['trafficAnalyticsGb']) {
            [decimal]$Config['trafficAnalyticsGb']
        } else { $flowGb }
        if ($ua.Contains('trafficAnalytics10Min') -and $ua['trafficAnalytics10Min'] -eq $true) {
            & $addMeterLine 'Network Watcher Traffic Analytics (10-min)' 'trafficAnalytics:PerGB10Min' $taGb 'PerGb'
        }
        else {
            & $addMeterLine 'Network Watcher Traffic Analytics' 'trafficAnalytics:PerGB' $taGb 'PerGb'
            & $addDisclosedMeter 'Network Watcher Traffic Analytics (10-min)' 'trafficAnalytics:PerGB10Min' 'Optional 10-minute interval processing rate'
        }
    }
    $interAzGb = if ($ua.Contains('networkInterAzEgressGb')) { [decimal]$ua['networkInterAzEgressGb'] } elseif ($isLab) { [decimal]1 } else { [decimal]100 }
    & $addMeterLine 'Inter-AZ Egress (GB)' 'network:InterAzEgress' $interAzGb 'PerGb'

    # 9. Log Storage Accounts (Standard_LRS, Standard_GRS, Standard_ZRS, Standard_RAGRS)
    $storageMeter = switch ($logStorageSku.ToUpperInvariant()) {
        'STANDARD_LRS'   { 'storage:LRS' }
        'STANDARD_ZRS'   { 'storage:ZRS' }
        'STANDARD_RAGRS' { 'storage:RAGRS' }
        default          { 'storage:GRS' }
    }
    $diagStorageGb = if ($Config.Contains('diagStorageGb') -and $null -ne $Config['diagStorageGb']) {
        [decimal]$Config['diagStorageGb']
    } elseif ($ua.Contains('diagStorageGb')) {
        [decimal]$ua['diagStorageGb']
    } else { [decimal](3 + $(if ($deployIdentity) { 1 } else { 0 })) * 10 }
    & $addMeterLine "Diagnostic Storage ($logStorageSku)" $storageMeter $diagStorageGb 'MonthlyFixed'

    # 10. Optional Bastion, Jumpboxes, ADDS DCs (+ 2x 128 GB P10_LRS disks)
    if ($deployBastion) {
        & $addMeterLine 'Azure Bastion (Standard)' 'bastion:Standard' 1 'Hourly'
    }
    if ($deployWinVm) {
        & $addMeterLine 'Windows Jumpbox (Standard_DS1_v2)' 'vm:Standard_DS1_v2' 1 'Hourly'
    }
    if ($deployLinVm) {
        & $addMeterLine 'Linux Jumpbox (Standard_D2s_v3)' 'vm:Standard_D2s_v3' 1 'Hourly'
    }
    if ($deployAdds) {
        & $addMeterLine 'ADDS Domain Controllers (2x Standard_D2s_v3)' 'vm:Standard_D2s_v3' 2 'Hourly'
        & $addMeterLine 'ADDS Domain Controller Disks (2x 128 GB P10_LRS)' 'disk:P10_LRS' 2 'MonthlyFixed'
    }

    # 11. Optional Hub NAT Gateway + Data Processed + Public IP Prefix
    if ($deployNat) {
        $pLen = if ($Config.Contains('natGatewayPublicIpPrefixLength') -and $null -ne $Config['natGatewayPublicIpPrefixLength']) { [int]$Config['natGatewayPublicIpPrefixLength'] } else { 30 }
        $prefixIps = [int][math]::Pow(2, 32 - $pLen)
        & $addMeterLine 'Hub NAT Gateway (Standard)' 'natGateway:Standard' 1 'Hourly'
        $natDataGb = if ($ua.Contains('natGatewayDataProcessedGb')) { [decimal]$ua['natGatewayDataProcessedGb'] } elseif ($isLab) { [decimal]10 } else { [decimal]500 }
        & $addMeterLine 'NAT Gateway Data Processed (GB)' 'natGateway:DataProcessed' $natDataGb 'PerGb'
        & $addMeterLine "Hub NAT GW Public IP Prefix (/$pLen = $prefixIps IPs)" 'publicIpPrefix:Standard' $prefixIps 'Hourly'
    }

    # 12. Optional VPN Gateway + S2S Connection (2 PIPs already accounted in PIP total)
    if ($deployVpn) {
        $vpnSku = [string]$Config['vpnGatewaySku']
        & $addMeterLine "VPN Gateway ($vpnSku)" "vpnGateway:$vpnSku" 1 'Hourly'
        & $addMeterLine 'VPN S2S Connection' 'vpnGateway:S2SConnection' 1 'Hourly'
    }

    # 13. Optional Defender for Cloud Standard (non-lab; Servers P2 + Storage + Key Vault + ARM)
    if ($deployDefenderStd) {
        $defSrvCount = [math]::Max(1, $(if ($deployWinVm -or $deployLinVm) { 1 } else { 0 }) + $(if ($deployAdds) { 2 } else { 0 }))
        $defSubCount = @((Get-MlzTargetSubscriptions -Config $Config).Unique).Count
        & $addMeterLine "Defender for Servers P2 ($defSrvCount)" 'defender:ServersP2' $defSrvCount 'Hourly'
        & $addMeterLine 'Defender for Storage (Standard)' 'defender:Storage' 1 'Hourly'
        & $addMeterLine "Defender for Key Vault ($cmkVmCount)" 'defender:KeyVault' $cmkVmCount 'Hourly'
        & $addMeterLine "Defender for ARM ($defSubCount sub(s))" 'defender:Arm' $defSubCount 'Hourly'
    }

    [decimal]$knownHorizon = 0
    [decimal]$knownMonthly = 0
    foreach ($li in $lineItems) {
        if (-not [bool]$li['missing']) {
            $knownHorizon += [decimal]$li['horizonUsd']
            $knownMonthly += [decimal]$li['monthly744hUsd']
        }
    }

    $retryBuf = if ($PSBoundParameters.ContainsKey('RetryBufferUsd')) {
        [math]::Round([math]::Max([decimal]0, $RetryBufferUsd), 2)
    }
    elseif ($isLab -and $Config.Contains('horizonHours') -and $null -ne $Config['horizonHours']) {
        [math]::Min([decimal]5.0, [math]::Max([decimal]1.0, [math]::Round([decimal]5.0 * ($horizonHours / [decimal]24), 2)))
    }
    else {
        [math]::Round([decimal]5.0, 2)
    }

    $totalHorizon = [math]::Round($knownHorizon + $overrunUsd + $retryBuf, 2)
    $totalMonthly = [math]::Round($knownMonthly + $overrunUsd + $retryBuf, 2)
    $canApprove = ($missingMeters.Count -eq 0) -and (-not $isStale)

    $priceSrc = if (-not [string]::IsNullOrWhiteSpace([string]$PriceData.PriceSource)) {
        [string]$PriceData.PriceSource
    } else { 'missionlz-retail-prices-snapshot' }
    $estimateCore = [ordered]@{
        schema                 = 'written-cost-estimate/v2'
        currency               = 'USD'
        priceSource            = $priceSrc
        workload               = 'missionlz'
        cloud                  = $cloud
        region                 = $region
        horizonHours           = $horizonHours
        pricedAtUtc            = $pricedAtStr
        snapshotAgeDays        = [math]::Round($ageDays, 2)
        isStaleSnapshot        = $isStale
        lineItems              = @($lineItems.ToArray())
        disclosedMeters        = @($disclosedMeters.ToArray())
        knownTotalUsd          = [math]::Round($knownHorizon, 2)
        logAnalyticsOverrunUsd = $overrunUsd
        retryBufferUsd         = $retryBuf
        totalCeilingUsd        = $totalHorizon
        monthly744hCeilingUsd  = $totalMonthly
        missingMeters          = @($missingMeters.ToArray())
        canApproveGoBatch      = $canApprove
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$PriceData.FallbackReason)) {
        $estimateCore['liveFallbackReason'] = [string]$PriceData.FallbackReason
    }
    $estimateForDigest = [ordered]@{}
    foreach ($ek in $estimateCore.Keys) {
        if ($ek -ceq 'pricedAtUtc') { continue }
        $estimateForDigest[$ek] = $estimateCore[$ek]
    }
    $digestInput = [ordered]@{
        resolvedConfig = $Config
        estimate       = $estimateForDigest
    }
    $estimateCore['estimateDigest'] = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $digestInput)
    return $estimateCore
}

function ConvertTo-MissionLzWrittenCostEstimate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Estimate,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [string]$GoBatchRef
    )

    $wce = [ordered]@{
        schema                 = 'written-cost-estimate/v2'
        currency               = 'USD'
        pricedAtUtc            = [string]$Estimate['pricedAtUtc']
        priceSource            = if ($Estimate.Contains('priceSource') -and -not [string]::IsNullOrWhiteSpace([string]$Estimate['priceSource'])) { [string]$Estimate['priceSource'] } else { 'missionlz-retail-prices-snapshot' }
        estimateDigest         = [string]$Estimate['estimateDigest']
        standingMonthlyUsd     = [math]::Round([decimal]$Estimate['monthly744hCeilingUsd'], 2)
        horizonUsd             = [math]::Round([decimal]$Estimate['knownTotalUsd'], 2)
        logAnalyticsOverrunUsd = [math]::Round([decimal]$Estimate['logAnalyticsOverrunUsd'], 2)
        retryBufferUsd         = if ($Estimate.Contains('retryBufferUsd') -and $null -ne $Estimate['retryBufferUsd']) { [math]::Round([decimal]$Estimate['retryBufferUsd'], 2) } else { [decimal]0 }
        totalCeilingUsd        = [math]::Round([decimal]$Estimate['totalCeilingUsd'], 2)
    }
    if ($Config.Contains('horizonDays') -and $null -ne $Config['horizonDays']) {
        $wce['horizonDays'] = [int]$Config['horizonDays']
    }
    elseif ($Config.Contains('horizonHours') -and $null -ne $Config['horizonHours']) {
        $wce['horizonHours'] = [int]$Config['horizonHours']
    }
    elseif ($Estimate.Contains('horizonHours') -and $null -ne $Estimate['horizonHours']) {
        $wce['horizonHours'] = [int][math]::Max(1, [math]::Min(336, [int][math]::Ceiling([decimal]$Estimate['horizonHours'])))
    }
    if (-not [string]::IsNullOrWhiteSpace($GoBatchRef)) {
        $wce['goBatchRef'] = $GoBatchRef.Trim()
    }
    return $wce
}

#endregion

#region 5. Cloud-Aware AVD Firewall Rule Collection Groups

function Build-MissionLzFirewallRuleCollectionGroups {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Helper name preserved for parity with avd-ops@544e096b.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [string]$LawPrivateEndpointIp,
        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$ContractPath
    )

    $bundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContractPath $ContractPath
    if ($null -eq $bundle.Contract -or -not $bundle.Contract.Contains('avdFirewallRulePresets')) {
        throw 'missionlz-contract.json with avdFirewallRulePresets is required to build firewall rule collection groups.'
    }

    $cloud = ([string]$Config['cloud']).Trim().ToLowerInvariant()
    $presetsRoot = $bundle.Contract['avdFirewallRulePresets']
    $cloudsRoot = if ($presetsRoot.Contains('clouds') -and $presetsRoot['clouds'] -is [System.Collections.IDictionary]) {
        $presetsRoot['clouds']
    } else {
        $presetsRoot
    }
    if (-not $cloudsRoot.Contains($cloud)) {
        throw "avdFirewallRulePresets missing cloud preset for '$cloud'."
    }
    $preset = $cloudsRoot[$cloud]

    $supernet = if ($Config.Contains('firewallSupernetIPAddress') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallSupernetIPAddress'])) { [string]$Config['firewallSupernetIPAddress'] } else { '10.0.128.0/18' }
    $opsPrefix = if ($Config.Contains('operationsVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['operationsVirtualNetworkAddressPrefix'])) { [string]$Config['operationsVirtualNetworkAddressPrefix'] } else { '10.0.131.0/24' }
    $hubSnet = if ($Config.Contains('hubSubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['hubSubnetAddressPrefix'])) { [string]$Config['hubSubnetAddressPrefix'] } else { '10.0.128.128/26' }
    $idPrefix = if ($Config.Contains('identityVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['identityVirtualNetworkAddressPrefix'])) { [string]$Config['identityVirtualNetworkAddressPrefix'] } else { '10.0.130.0/24' }
    $idSnet = if ($Config.Contains('identitySubnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['identitySubnetAddressPrefix'])) { [string]$Config['identitySubnetAddressPrefix'] } else { $idPrefix }
    $spokePrefixes = if ($Config.Contains('plannedAvdSpokePrefixes') -and $null -ne $Config['plannedAvdSpokePrefixes'] -and @($Config['plannedAvdSpokePrefixes']).Count -gt 0) {
        [string[]]@($Config['plannedAvdSpokePrefixes'] | ForEach-Object { ([string]$_).Trim() })
    } else { @('10.0.140.0/23') }

    $effectiveLawIp = if (-not [string]::IsNullOrWhiteSpace($LawPrivateEndpointIp)) {
        $LawPrivateEndpointIp.Trim()
    } else {
        Get-MlzCidrHost -Cidr $opsPrefix -HostIndex 3
    }
    if (-not $script:MissionLzIpv4Rx.IsMatch($effectiveLawIp)) {
        throw "Invalid LAW Private Endpoint IP '$effectiveLawIp'."
    }

    $deployAdds = ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true)
    $deployWin = ($Config.Contains('deployWindowsVirtualMachine') -and $Config['deployWindowsVirtualMachine'] -eq $true)
    $deployLin = ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true)
    $storageSuffix = if ($cloud -eq 'usgov') { 'core.usgovcloudapi.net' } else { 'core.windows.net' }

    # 1. Preserve MLZ-DefaultCollectionGroup at priority 100 (deduplicating upstream duplicate Allow-KV-TCP)
    $defaultNetRules = [System.Collections.Generic.List[object]]::new()
    $defaultNetRules.Add([ordered]@{
        name                 = 'Allow-LAW-TCP'
        ruleType             = 'NetworkRule'
        ipProtocols          = @('Tcp')
        sourceAddresses      = @($supernet)
        destinationAddresses = @($effectiveLawIp)
        destinationPorts     = @('443')
    })
    $defaultNetRules.Add([ordered]@{
        name                 = 'Allow-AAD-TCP'
        ruleType             = 'NetworkRule'
        ipProtocols          = @('Tcp')
        sourceAddresses      = @($supernet)
        destinationAddresses = @('AzureActiveDirectory')
        destinationPorts     = @('443')
    })
    $defaultNetRules.Add([ordered]@{
        name                 = 'Allow-KV-TCP'
        ruleType             = 'NetworkRule'
        ipProtocols          = @('Tcp')
        sourceAddresses      = @($supernet)
        destinationAddresses = @('AzureKeyVault')
        destinationPorts     = @('443')
    })
    $defaultNetRules.Add([ordered]@{
        name                 = 'Allow-ARM-TCP'
        ruleType             = 'NetworkRule'
        ipProtocols          = @('Tcp')
        sourceAddresses      = @($supernet)
        destinationAddresses = @('AzureResourceManager')
        destinationPorts     = @('443')
    })

    if ($deployAdds) {
        $dcIps = @((Get-MlzCidrHost -Cidr $idSnet -HostIndex 5), (Get-MlzCidrHost -Cidr $idSnet -HostIndex 6))
        $defaultNetRules.Add([ordered]@{
            name                 = 'Allow-ADDS-TCP'
            ruleType             = 'NetworkRule'
            ipProtocols          = @('TCP')
            sourceAddresses      = @($supernet)
            destinationAddresses = $dcIps
            destinationPorts     = @('53', '88', '135', '389', '445', '464', '636', '3268', '3269')
        })
        $defaultNetRules.Add([ordered]@{
            name                 = 'Allow-ADDS-UDP'
            ruleType             = 'NetworkRule'
            ipProtocols          = @('UDP')
            sourceAddresses      = @($supernet)
            destinationAddresses = $dcIps
            destinationPorts     = @('53', '88', '123', '389', '464')
        })
    }

    $defaultAppRules = [System.Collections.Generic.List[object]]::new()
    if ($deployWin -or $deployLin) {
        $vmSources = [System.Collections.Generic.List[string]]::new()
        $vmSources.Add((Get-MlzCidrHost -Cidr $hubSnet -HostIndex 4))
        if ($deployWin -and $deployLin) {
            $vmSources.Add((Get-MlzCidrHost -Cidr $hubSnet -HostIndex 5))
        }
        if ($deployAdds) {
            $vmSources.Add((Get-MlzCidrHost -Cidr $idSnet -HostIndex 5))
            $vmSources.Add((Get-MlzCidrHost -Cidr $idSnet -HostIndex 6))
        }
        $defaultNetRules.Add([ordered]@{
            name                 = 'Allow-KMS-TCP'
            ruleType             = 'NetworkRule'
            ipProtocols          = @('Tcp')
            sourceAddresses      = @($vmSources.ToArray())
            destinationAddresses = @()
            destinationFqdns     = @("azkms.$storageSuffix", "kms.$storageSuffix")
            destinationPorts     = @('1688')
            sourceIpGroups       = @()
            destinationIpGroups  = @()
        })
        $defaultAppRules.Add([ordered]@{
            name                 = 'Allow-WindowsUpdate'
            ruleType             = 'ApplicationRule'
            protocols            = @([ordered]@{ protocolType = 'Https'; port = 443 })
            fqdnTags             = @('WindowsUpdate')
            webCategories        = @()
            targetFqdns          = @()
            targetUrls           = @()
            terminateTLS         = $false
            sourceAddresses      = @($vmSources.ToArray())
            destinationAddresses = @()
            sourceIpGroups       = @()
        })
    }

    $defaultCollections = [System.Collections.Generic.List[object]]::new()
    $defaultCollections.Add([ordered]@{
        name               = 'NetworkRules'
        priority           = 100
        ruleCollectionType = 'FirewallPolicyFilterRuleCollection'
        action             = [ordered]@{ type = 'Allow' }
        rules              = @($defaultNetRules.ToArray())
    })
    if ($defaultAppRules.Count -gt 0) {
        $defaultCollections.Add([ordered]@{
            name               = 'ApplicationRules'
            priority           = 200
            ruleCollectionType = 'FirewallPolicyFilterRuleCollection'
            action             = [ordered]@{ type = 'Allow' }
            rules              = @($defaultAppRules.ToArray())
        })
    }

    $groups = [System.Collections.Generic.List[object]]::new()
    $groups.Add([ordered]@{
        name       = 'MLZ-DefaultCollectionGroup'
        properties = [ordered]@{
            priority        = 100
            ruleCollections = @($defaultCollections.ToArray())
        }
    })

    # 2. Append AVD-WorkloadCollectionGroup at priority 200 when enabled
    $enableAvd = if ($Config.Contains('enableAvdFirewallRules') -and $null -ne $Config['enableAvdFirewallRules']) { [bool]$Config['enableAvdFirewallRules'] } else { $true }
    if ($enableAvd) {
        $enableTurn = if ($Config.Contains('enableShortpathTurnRule') -and $null -ne $Config['enableShortpathTurnRule']) { [bool]$Config['enableShortpathTurnRule'] } else { $true }
        $enableEntra = if ($Config.Contains('enableEntraJoinRules') -and $null -ne $Config['enableEntraJoinRules']) { [bool]$Config['enableEntraJoinRules'] } else { $true }
        $enableWu = if ($Config.Contains('enableWindowsUpdateRules') -and $null -ne $Config['enableWindowsUpdateRules']) { [bool]$Config['enableWindowsUpdateRules'] } else { $true }

        $evalCondition = {
            param([string]$Cond)
            switch ($Cond) {
                'always'                   { return $true }
                ''                         { return $true }
                'enableShortpathTurnRule'  { return $enableTurn }
                'enableEntraJoinRules'     { return $enableEntra }
                'enableWindowsUpdateRules' { return $enableWu }
                default                    { return $true }
            }
        }

        if (-not $preset.Contains('networkRules') -or -not $preset.Contains('applicationRules')) {
            throw "avdFirewallRulePresets.clouds.$cloud missing networkRules or applicationRules."
        }

        $netSection = $preset['networkRules']
        $appSection = $preset['applicationRules']
        $avdNetRules = [System.Collections.Generic.List[object]]::new()

        foreach ($nr in @($netSection['rules'])) {
            if ($null -eq $nr) { continue }
            $cond = if ($nr.Contains('condition')) { [string]$nr['condition'] } else { 'always' }
            if (-not (& $evalCondition $cond)) { continue }

            $ruleOut = [ordered]@{
                name             = [string]$nr['name']
                ruleType         = 'NetworkRule'
                ipProtocols      = [string[]]@($nr['protocols'] | ForEach-Object { [string]$_ })
                sourceAddresses  = $spokePrefixes
                destinationPorts = [string[]]@($nr['destinationPorts'] | ForEach-Object { [string]$_ })
            }
            if ($nr.Contains('destinationFqdns') -and $null -ne $nr['destinationFqdns'] -and @($nr['destinationFqdns']).Count -gt 0) {
                $ruleOut['destinationFqdns'] = [string[]]@($nr['destinationFqdns'] | ForEach-Object { [string]$_ })
            }
            if ($nr.Contains('destinationAddresses') -and $null -ne $nr['destinationAddresses'] -and @($nr['destinationAddresses']).Count -gt 0) {
                $resolvedDests = [System.Collections.Generic.List[string]]::new()
                foreach ($da in @($nr['destinationAddresses'])) {
                    $das = [string]$da
                    if ($das -ceq '__DISCOVERED_LAW_PE_IP__') { $resolvedDests.Add($effectiveLawIp) }
                    else { $resolvedDests.Add($das) }
                }
                $ruleOut['destinationAddresses'] = @($resolvedDests.ToArray())
            }
            $avdNetRules.Add($ruleOut)
        }

        # Ensure AVD-MonitorToLAW is always emitted to the discovered/expected LAW PE IP
        if (-not (@($avdNetRules | Where-Object { [string]$_['name'] -ceq 'AVD-MonitorToLAW' }).Count -gt 0)) {
            $avdNetRules.Add([ordered]@{
                name                 = 'AVD-MonitorToLAW'
                ruleType             = 'NetworkRule'
                ipProtocols          = @('TCP')
                sourceAddresses      = $spokePrefixes
                destinationAddresses = @($effectiveLawIp)
                destinationPorts     = @('443')
            })
        }

        # Optional Azure Files SMB 445 when PE traverses Hub AzFW
        if ($Config.Contains('azureFilesPrivateEndpointAddresses') -and $null -ne $Config['azureFilesPrivateEndpointAddresses'] -and @($Config['azureFilesPrivateEndpointAddresses']).Count -gt 0) {
            $smbDests = [string[]]@($Config['azureFilesPrivateEndpointAddresses'] | ForEach-Object { ([string]$_).Trim() })
            $avdNetRules.Add([ordered]@{
                name                 = 'AVD-AzureFiles-SMB'
                ruleType             = 'NetworkRule'
                ipProtocols          = @('TCP')
                sourceAddresses      = $spokePrefixes
                destinationAddresses = $smbDests
                destinationPorts     = @('445')
            })
        }

        $avdAppRules = [System.Collections.Generic.List[object]]::new()
        foreach ($ar in @($appSection['rules'])) {
            if ($null -eq $ar) { continue }
            $cond = if ($ar.Contains('condition')) { [string]$ar['condition'] } else { 'always' }
            if (-not (& $evalCondition $cond)) { continue }

            $ruleOut = [ordered]@{
                name            = [string]$ar['name']
                ruleType        = 'ApplicationRule'
                protocols       = @($ar['protocols'])
                targetFqdns     = if ($ar.Contains('targetFqdns') -and $null -ne $ar['targetFqdns']) { [string[]]@($ar['targetFqdns'] | ForEach-Object { [string]$_ }) } else { @() }
                fqdnTags        = if ($ar.Contains('fqdnTags') -and $null -ne $ar['fqdnTags']) { [string[]]@($ar['fqdnTags'] | ForEach-Object { [string]$_ }) } else { @() }
                webCategories   = @()
                targetUrls      = @()
                terminateTLS    = $false
                sourceAddresses = $spokePrefixes
            }
            $avdAppRules.Add($ruleOut)
        }

        $rcgName = if ($presetsRoot.Contains('ruleCollectionGroupName')) { [string]$presetsRoot['ruleCollectionGroupName'] } else { 'AVD-WorkloadCollectionGroup' }
        $rcgPrio = if ($presetsRoot.Contains('ruleCollectionGroupPriority')) { [int]$presetsRoot['ruleCollectionGroupPriority'] } else { 200 }
        $netColName = if ($netSection.Contains('collectionName')) { [string]$netSection['collectionName'] } else { 'AVD-NetworkRules' }
        $netColPrio = if ($netSection.Contains('priority')) { [int]$netSection['priority'] } else { 140 }
        $appColName = if ($appSection.Contains('collectionName')) { [string]$appSection['collectionName'] } else { 'AVD-ApplicationRules' }
        $appColPrio = if ($appSection.Contains('priority')) { [int]$appSection['priority'] } else { 150 }

        $groups.Add([ordered]@{
            name       = $rcgName
            properties = [ordered]@{
                priority        = $rcgPrio
                ruleCollections = @(
                    [ordered]@{
                        name               = $netColName
                        priority           = $netColPrio
                        ruleCollectionType = 'FirewallPolicyFilterRuleCollection'
                        action             = [ordered]@{ type = 'Allow' }
                        rules              = @($avdNetRules.ToArray())
                    },
                    [ordered]@{
                        name               = $appColName
                        priority           = $appColPrio
                        ruleCollectionType = 'FirewallPolicyFilterRuleCollection'
                        action             = [ordered]@{ type = 'Allow' }
                        rules              = @($avdAppRules.ToArray())
                    }
                )
            }
        })
    }

    # Optional extra custom groups (validated post-merge!)
    if ($Config.Contains('extraFirewallRuleCollectionGroups') -and $null -ne $Config['extraFirewallRuleCollectionGroups']) {
        foreach ($eg in @($Config['extraFirewallRuleCollectionGroups'])) {
            if ($null -ne $eg) { $groups.Add($eg) }
        }
    }

    # 3. Post-merge wildcard/any rejection gate (fail-closed on '*' or '0.0.0.0/0')
    foreach ($grp in $groups) {
        $gName = [string]$grp['name']
        $rCols = if ($grp.Contains('properties') -and $grp['properties'].Contains('ruleCollections')) { @($grp['properties']['ruleCollections']) } else { @() }
        foreach ($rc in $rCols) {
            $rcName = [string]$rc['name']
            foreach ($r in @($rc['rules'])) {
                $rName = [string]$r['name']
                foreach ($field in @('sourceAddresses', 'destinationAddresses', 'destinationFqdns', 'targetFqdns', 'targetUrls')) {
                    if ($r.Contains($field) -and $null -ne $r[$field]) {
                        foreach ($val in @($r[$field])) {
                            $vs = ([string]$val).Trim()
                            if ($vs -ceq '*' -or $vs -ceq '0.0.0.0/0' -or $vs -ceq '*.*') {
                                throw "Firewall rule wildcard/any violation: '$gName/$rcName/$rName.$field' contains disallowed '$vs'."
                            }
                        }
                    }
                }
                if ([string]$r['ruleType'] -ceq 'ApplicationRule' -and $r.Contains('terminateTLS') -and [bool]$r['terminateTLS'] -eq $true) {
                    throw "Firewall rule '$gName/$rcName/$rName' has terminateTLS=true; AVD application rules require terminateTLS=false."
                }
            }
        }
    }

    return @($groups.ToArray())
}

#endregion

#region 6. Inert Parameter File Generation

function New-MissionLzInertParametersFile {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory inert parameters object; ShouldProcess is not applicable.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('mlzCore', 'natGateway', 'vpnGateway')]
        [string]$Stage,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,

        [Parameter(Mandatory)]
        [string]$StagingDirectory,

        [System.Collections.IDictionary]$DiscoveredHubOutputs,

        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$ContractPath
    )

    [void](New-HardenedDirectory -Path $StagingDirectory)
    $subs = Get-MlzTargetSubscriptions -Config $Config
    $isLab = ($Config.Contains('isLab') -and $Config['isLab'] -eq $true)
    $params = [ordered]@{}
    $setParam = {
        param([string]$k, $v)
        if ($script:MissionLzSecretParamNames -contains $k) {
            throw "Refusing to write secret parameter '$k' into inert parameters file."
        }
        $params[$k] = [ordered]@{ value = $v }
    }

    switch ($Stage) {
        'mlzCore' {
            & $setParam 'identifier' ([string]$Config['identifier'])
            & $setParam 'environmentAbbreviation' ([string]$Config['environmentAbbreviation'])
            & $setParam 'location' ([string]$Config['location'])
            & $setParam 'hubSubscriptionId' $subs.Hub
            & $setParam 'operationsSubscriptionId' $subs.Operations
            & $setParam 'sharedServicesSubscriptionId' $subs.SharedServices
            & $setParam 'identitySubscriptionId' $subs.Identity

            # Explicit Defender default = false (overriding upstream mlz.bicep:100 default true); force Free in lab
            $deployDef = if ($Config.Contains('deployDefender') -and $null -ne $Config['deployDefender']) { [bool]$Config['deployDefender'] } else { $false }
            $defSku = if ($isLab) { 'Free' } elseif ($Config.Contains('defenderSkuTier') -and -not [string]::IsNullOrWhiteSpace([string]$Config['defenderSkuTier'])) { [string]$Config['defenderSkuTier'] } else { 'Free' }
            & $setParam 'deployDefender' $deployDef
            & $setParam 'defenderSkuTier' $defSku

            # CRITICAL: pass positive integer 1 during mlzCore deploy (never -1!), then ARM REST PATCH to fractional quota in Stage 1
            & $setParam 'logAnalyticsWorkspaceCappingDailyQuotaGb' 1
            $laRetParam = if ($Config.Contains('logAnalyticsWorkspaceRetentionInDays') -and $null -ne $Config['logAnalyticsWorkspaceRetentionInDays']) {
                [int]$Config['logAnalyticsWorkspaceRetentionInDays']
            } else { 30 }
            $flRetParam = if ($Config.Contains('networkWatcherFlowLogsRetentionDays') -and $null -ne $Config['networkWatcherFlowLogsRetentionDays']) {
                [int]$Config['networkWatcherFlowLogsRetentionDays']
            } else { 30 }
            & $setParam 'logAnalyticsWorkspaceRetentionInDays' $laRetParam
            & $setParam 'networkWatcherFlowLogsRetentionDays' $flRetParam

            # Storage SKU: lab defaults to Standard_LRS (vs Standard_GRS in prod)
            $logStorageSku = if ($Config.Contains('logStorageSkuName') -and -not [string]::IsNullOrWhiteSpace([string]$Config['logStorageSkuName'])) {
                [string]$Config['logStorageSkuName']
            } elseif ($isLab) { 'Standard_LRS' } else { 'Standard_GRS' }
            & $setParam 'logStorageSkuName' $logStorageSku

            # Policy default = false on single-sub unless explicitly enabled
            $deployPol = if ($Config.Contains('deployPolicy') -and $null -ne $Config['deployPolicy']) { [bool]$Config['deployPolicy'] } else { $false }
            & $setParam 'deployPolicy' $deployPol
            if ($Config.Contains('policy') -and -not [string]::IsNullOrWhiteSpace([string]$Config['policy'])) {
                & $setParam 'policy' ([string]$Config['policy'])
            }

            # Firewall & DNS Proxy
            $fwSku = [string]$Config['firewallSkuTier']
            & $setParam 'firewallSkuTier' $fwSku
            $idps = if ($Config.Contains('firewallIntrusionDetectionMode') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallIntrusionDetectionMode'])) {
                [string]$Config['firewallIntrusionDetectionMode']
            } elseif ($fwSku -eq 'Premium') { 'Alert' } else { 'Off' }
            & $setParam 'firewallIntrusionDetectionMode' $idps
            if ($Config.Contains('firewallThreatIntelMode') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallThreatIntelMode'])) {
                & $setParam 'firewallThreatIntelMode' ([string]$Config['firewallThreatIntelMode'])
            }
            $enableProxy = if ($Config.Contains('enableProxy') -and $null -ne $Config['enableProxy']) { [bool]$Config['enableProxy'] } else { $true }
            & $setParam 'enableProxy' $enableProxy
            $dnsServers = if ($Config.Contains('dnsServers') -and $null -ne $Config['dnsServers'] -and @($Config['dnsServers']).Count -gt 0) {
                [string[]]@($Config['dnsServers'] | ForEach-Object { ([string]$_).Trim() })
            } else { @('168.63.129.16') }
            & $setParam 'dnsServers' $dnsServers

            if ($Config.Contains('additionalFwPipCount') -and $null -ne $Config['additionalFwPipCount']) {
                & $setParam 'additionalFwPipCount' ([int]$Config['additionalFwPipCount'])
            }

            # Network prefixes
            foreach ($netKey in @(
                'firewallSupernetIPAddress',
                'hubVirtualNetworkAddressPrefix',
                'operationsVirtualNetworkAddressPrefix',
                'sharedServicesVirtualNetworkAddressPrefix',
                'identityVirtualNetworkAddressPrefix',
                'firewallClientSubnetAddressPrefix',
                'firewallManagementSubnetAddressPrefix',
                'hubSubnetAddressPrefix',
                'bastionHostSubnetAddressPrefix',
                'azureGatewaySubnetAddressPrefix'
            )) {
                if ($Config.Contains($netKey) -and -not [string]::IsNullOrWhiteSpace([string]$Config[$netKey])) {
                    & $setParam $netKey ([string]$Config[$netKey])
                }
            }

            # Optional modules
            foreach ($boolKey in @(
                'deployBastion',
                'deployWindowsVirtualMachine',
                'deployLinuxVirtualMachine',
                'deployIdentity',
                'deployActiveDirectoryDomainServices',
                'deploySentinel',
                'deployNetworkWatcherTrafficAnalytics',
                'deployAzureGatewaySubnet',
                'hybridUseBenefit'
            )) {
                if ($Config.Contains($boolKey) -and $null -ne $Config[$boolKey]) {
                    & $setParam $boolKey ([bool]$Config[$boolKey])
                }
            }
            if ($Config.Contains('deployActiveDirectoryDomainServices') -and $Config['deployActiveDirectoryDomainServices'] -eq $true) {
                & $setParam 'addsDomainName' ([string]$Config['addsDomainName'])
                if ($Config.Contains('addsAdministratorUsername') -and -not [string]::IsNullOrWhiteSpace([string]$Config['addsAdministratorUsername'])) {
                    & $setParam 'addsAdministratorUsername' ([string]$Config['addsAdministratorUsername'])
                }
            }
            if ($Config.Contains('deployLinuxVirtualMachine') -and $Config['deployLinuxVirtualMachine'] -eq $true) {
                if ($Config.Contains('linuxVmAuthenticationType')) {
                    & $setParam 'linuxVmAuthenticationType' ([string]$Config['linuxVmAuthenticationType'])
                }
                if ($Config.Contains('linuxVmAdminUsername')) {
                    & $setParam 'linuxVmAdminUsername' ([string]$Config['linuxVmAdminUsername'])
                }
            }

            # Lab Firewall diagnostic category dedup (keep structured AZFW* categories, drop legacy duplicate AzureFirewall* categories)
            if ($isLab) {
                $dedupFwDiag = @(
                    [ordered]@{ category = 'AZFWNetworkRule'; enabled = $true },
                    [ordered]@{ category = 'AZFWApplicationRule'; enabled = $true },
                    [ordered]@{ category = 'AZFWNatRule'; enabled = $true },
                    [ordered]@{ category = 'AZFWThreatIntel'; enabled = $true },
                    [ordered]@{ category = 'AZFWIdpsSignature'; enabled = ($fwSku -eq 'Premium') },
                    [ordered]@{ category = 'AZFWDnsQuery'; enabled = $enableProxy },
                    [ordered]@{ category = 'AZFWFqdnResolveFailure'; enabled = $enableProxy },
                    [ordered]@{ category = 'AZFWFatFlow'; enabled = $false },
                    [ordered]@{ category = 'AZFWFlowTrace'; enabled = $false },
                    [ordered]@{ category = 'AZFWApplicationRuleAggregation'; enabled = $true },
                    [ordered]@{ category = 'AZFWNetworkRuleAggregation'; enabled = $true },
                    [ordered]@{ category = 'AZFWNatRuleAggregation'; enabled = $true }
                )
                & $setParam 'firewallDiagnosticsLogs' $dedupFwDiag
            }

            # Cloud-aware AVD Firewall rule collection groups
            $enableAvdRules = if ($Config.Contains('enableAvdFirewallRules') -and $null -ne $Config['enableAvdFirewallRules']) { [bool]$Config['enableAvdFirewallRules'] } else { $true }
            if ($enableAvdRules) {
                $rcgs = Build-MissionLzFirewallRuleCollectionGroups -Config $Config -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContractPath $ContractPath
                & $setParam 'customFirewallRuleCollectionGroups' $rcgs
            }

            # Tags
            $tagsVal = [ordered]@{}
            if ($Config.Contains('tags') -and $Config['tags'] -is [System.Collections.IDictionary]) {
                foreach ($tk in $Config['tags'].Keys) {
                    $tagsVal[[string]$tk] = [string]$Config['tags'][$tk]
                }
            }
            if ($isLab) {
                $tagsVal['avdops-lab-run'] = [string]$Config['labRunId']
                $tagsVal['teardownDeadlineUtc'] = [string]$Config['teardownDeadlineUtc']
            }
            & $setParam 'tags' $tagsVal
        }

        'natGateway' {
            $hubVnetIdRaw = if ($null -ne $DiscoveredHubOutputs -and $DiscoveredHubOutputs.Contains('hubVirtualNetworkResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$DiscoveredHubOutputs['hubVirtualNetworkResourceId'])) {
                [string]$DiscoveredHubOutputs['hubVirtualNetworkResourceId']
            } elseif ($null -ne $DiscoveredHubOutputs -and $DiscoveredHubOutputs.Contains('hubVnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$DiscoveredHubOutputs['hubVnetResourceId'])) {
                [string]$DiscoveredHubOutputs['hubVnetResourceId']
            } else { '' }
            if ([string]::IsNullOrWhiteSpace($hubVnetIdRaw)) {
                throw 'natGateway stage requires discoveredHubOutputs.hubVirtualNetworkResourceId from mlzCore.'
            }
            $hubVnetId = $hubVnetIdRaw.Trim().TrimEnd('/')
            $fedArmSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Test-ArmResourceIdSemantic'
            [void](Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' @fedArmSplat)

            # CRITICAL UPSTREAM QUIRK (src/add-ons/nat-gateway/solution.bicep line 43):
            # split(hubVirtualNetworkResourceId, '/')[10] requires the 11-segment AzureFirewallSubnet resource ID!
            $subnetIdForNatGw = "$hubVnetId/subnets/AzureFirewallSubnet"
            & $setParam 'hubVirtualNetworkResourceId' $subnetIdForNatGw
            & $setParam 'identifier' ([string]$Config['identifier'])
            & $setParam 'environmentAbbreviation' ([string]$Config['environmentAbbreviation'])
            $pLen = if ($Config.Contains('natGatewayPublicIpPrefixLength') -and $null -ne $Config['natGatewayPublicIpPrefixLength']) { [int]$Config['natGatewayPublicIpPrefixLength'] } else { 30 }
            $idle = if ($Config.Contains('natGatewayTcpIdleTimeout') -and $null -ne $Config['natGatewayTcpIdleTimeout']) { [int]$Config['natGatewayTcpIdleTimeout'] } else { 4 }
            $zone = if ($Config.Contains('natGatewayZone') -and $null -ne $Config['natGatewayZone']) { [string]$Config['natGatewayZone'] } else { '' }
            & $setParam 'publicIpPrefixLength' $pLen
            & $setParam 'tcpIdleTimeout' $idle
            & $setParam 'zone' $zone
        }

        'vpnGateway' {
            $hubVnetIdRaw = if ($null -ne $DiscoveredHubOutputs -and $DiscoveredHubOutputs.Contains('hubVirtualNetworkResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$DiscoveredHubOutputs['hubVirtualNetworkResourceId'])) {
                [string]$DiscoveredHubOutputs['hubVirtualNetworkResourceId']
            } elseif ($null -ne $DiscoveredHubOutputs -and $DiscoveredHubOutputs.Contains('hubVnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$DiscoveredHubOutputs['hubVnetResourceId'])) {
                [string]$DiscoveredHubOutputs['hubVnetResourceId']
            } else { '' }
            if ([string]::IsNullOrWhiteSpace($hubVnetIdRaw)) {
                throw 'vpnGateway stage requires discoveredHubOutputs.hubVirtualNetworkResourceId from mlzCore.'
            }
            if (-not $DiscoveredHubOutputs.Contains('logAnalyticsWorkspaceResourceId') -or [string]::IsNullOrWhiteSpace([string]$DiscoveredHubOutputs['logAnalyticsWorkspaceResourceId'])) {
                throw 'vpnGateway stage requires discoveredHubOutputs.logAnalyticsWorkspaceResourceId from mlzCore.'
            }
            $hubVnetId = $hubVnetIdRaw.Trim().TrimEnd('/')
            $fedArmSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Test-ArmResourceIdSemantic'
            [void](Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' @fedArmSplat)
            & $setParam 'hubVirtualNetworkResourceId' $hubVnetId
            & $setParam 'identifier' ([string]$Config['identifier'])
            & $setParam 'environmentAbbreviation' ([string]$Config['environmentAbbreviation'])
            & $setParam 'virtualNetworkGatewaySku' ([string]$Config['vpnGatewaySku'])
            & $setParam 'localGatewayIpAddress' ([string]$Config['vpnLocalGatewayIpAddress'])
            & $setParam 'localAddressPrefixes' ([string[]]@($Config['vpnLocalAddressPrefixes'] | ForEach-Object { ([string]$_).Trim() }))
            & $setParam 'operationsLogAnalyticsWorkspaceResourceId' ([string]$DiscoveredHubOutputs['logAnalyticsWorkspaceResourceId'])
            $spokeVnets = if ($DiscoveredHubOutputs.Contains('spokeVirtualNetworkResourceIds') -and $null -ne $DiscoveredHubOutputs['spokeVirtualNetworkResourceIds']) {
                [string[]]@($DiscoveredHubOutputs['spokeVirtualNetworkResourceIds'] | ForEach-Object { [string]$_ })
            } else { @() }
            & $setParam 'virtualNetworkResourceIdList' $spokeVnets
            # NOTE: sharedKey is NEVER written to inert parameters JSON; splatted strictly as [SecureString] in Invoke-MissionLzStage.
        }
    }

    $doc = [ordered]@{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters     = $params
    }
    $outFile = Join-Path $StagingDirectory "$Stage.parameters.json"
    [void](Write-AtomicHardenedFile -Path $outFile -Content ($doc | ConvertTo-Json -Depth 30) -BaseDirectory $StagingDirectory)
    return $outFile
}

#endregion

#region 7. Stage Execution & Hub Discovery

function Resolve-MissionLzPrivateDnsZoneKey {
    param([Parameter(Mandatory)][string]$ZoneName)
    $z = $ZoneName.Trim().ToLowerInvariant()
    if ($z.StartsWith('privatelink.agentsvc.azure-automation.')) { return 'agentSvc' }
    if ($z.StartsWith('privatelink.azure-automation.')) { return 'azureAutomation' }
    if ($z.StartsWith('scm.privatelink.azurewebsites.') -or $z.StartsWith('scm.privatelink.appservice.')) { return 'websitesScm' }
    if ($z.StartsWith('privatelink.azurewebsites.') -or $z.StartsWith('privatelink.appservice.')) { return 'websites' }
    if ($z.StartsWith('privatelink-global.wvd.')) { return 'avdGlobalFeed' }
    if ($z.StartsWith('privatelink.wvd.')) { return 'avdFeed' }
    if ($z.StartsWith('privatelink.file.')) { return 'file' }
    if ($z.StartsWith('privatelink.queue.')) { return 'queue' }
    if ($z.StartsWith('privatelink.table.')) { return 'table' }
    if ($z.StartsWith('privatelink.blob.')) { return 'blob' }
    if ($z.StartsWith('privatelink.vaultcore.')) { return 'vault' }
    if ($z.StartsWith('privatelink.monitor.azure.')) { return 'monitor' }
    if ($z.StartsWith('privatelink.ods.opinsights.azure.')) { return 'ods' }
    if ($z.StartsWith('privatelink.oms.opinsights.azure.')) { return 'oms' }
    if ($z.StartsWith('privatelink.database.')) { return 'sql' }
    return $null
}

function Invoke-MissionLzStage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('mlzCore', 'natGateway', 'vpnGateway')]
        [string]$Stage,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,

        [Parameter(Mandatory)]
        $CheckoutInfo,

        [Parameter(Mandatory)]
        [hashtable]$PinnedContexts,

        [Parameter(Mandatory)]
        [string]$OutputPath,

        [Parameter(Mandatory)]
        [string]$CheckpointPath,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,

        [hashtable]$SecretParameters = @{},

        [string]$HmacKeyDirectory,

        [switch]$WhatIfOnly,

        [int]$CmkPollMaxAttempts = 20,

        [int]$CmkPollIntervalSeconds = 15,

        [scriptblock]$SleepFn,

        [string]$RepoRoot,

        [string]$ContractRoot,

        [string]$ContractPath
    )

    $doSleep = if ($null -ne $SleepFn) { $SleepFn } else { { param([int]$s) Start-Sleep -Seconds $s } }
    $subs = Get-MlzTargetSubscriptions -Config $Config
    $tenantId = [string]$Config['tenantId']
    $cloud = [string]$Config['cloud']
    $location = [string]$Config['location']
    $identifier = [string]$Config['identifier']
    $approvedSubs = [string[]]@($Config['approvedSubscriptions'] | ForEach-Object { [string]$_ })
    $approvedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($a in $approvedSubs) { [void]$approvedSet.Add($a) }

    $hubCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Hub -PinnedContexts $PinnedContexts
    if ($null -eq $hubCtx) { throw "Missing pinned Az context for Hub subscription '$($subs.Hub)'." }
    Assert-PinnedAzContext -PinnedContext $hubCtx -ExpectedSubscriptionId $subs.Hub -ExpectedTenantId $tenantId -ExpectedCloud $cloud -ApprovedSubscriptions $approvedSubs

    $tplInfo = $CheckoutInfo.VerifiedTemplates[$Stage]
    if ($null -eq $tplInfo) { throw "Verified MissionLZ template missing for stage '$Stage'." }

    $runTag = if ($Config.Contains('labRunId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['labRunId'])) { [string]$Config['labRunId'] } else { [DateTimeOffset]::UtcNow.ToString('yyyyMMddHHmmss') }
    $deployName = "mlz-$identifier-$Stage-$runTag"
    if ($deployName.Length -gt 64) { $deployName = $deployName.Substring(0, 64) }

    $stagingDir = Join-Path $OutputPath ('.mlz-staging-' + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(4)).ToLowerInvariant())
    [void](New-HardenedDirectory -Path $stagingDir)

    $discovered = if ($CheckpointData.Contains('discoveredHubOutputs') -and $CheckpointData['discoveredHubOutputs'] -is [System.Collections.IDictionary]) {
        $CheckpointData['discoveredHubOutputs']
    } else { [ordered]@{} }

    try {
        $paramFile = New-MissionLzInertParametersFile -Stage $Stage -Config $Config -StagingDirectory $stagingDir `
            -DiscoveredHubOutputs $discovered -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContractPath $ContractPath

        # SecureString splat validation (zero plaintext secrets on disk or CLI)
        $secretSplat = @{}
        if ($Stage -eq 'vpnGateway') {
            if (-not $SecretParameters.ContainsKey('sharedKey') -or $SecretParameters['sharedKey'] -isnot [System.Security.SecureString]) {
                throw 'vpnGateway stage requires SecretParameters.sharedKey as a [System.Security.SecureString].'
            }
            $secretSplat['sharedKey'] = $SecretParameters['sharedKey']
        }
        elseif ($Stage -eq 'mlzCore') {
            foreach ($sk in @('addsAdministratorPassword', 'addsSafeModeAdminPassword', 'windowsVmAdminPassword', 'linuxVmAdminPasswordOrKey')) {
                if ($SecretParameters.ContainsKey($sk) -and $null -ne $SecretParameters[$sk]) {
                    if ($SecretParameters[$sk] -isnot [System.Security.SecureString]) {
                        throw "Secret parameter '$sk' must be supplied as a [System.Security.SecureString]."
                    }
                    $secretSplat[$sk] = $SecretParameters[$sk]
                }
            }
        }

        # 1. WhatIf fail-closed gate
        $whatIfArgs = @{
            Name                  = $deployName
            Location              = $location
            TemplateFile          = $tplInfo.FullPath
            TemplateParameterFile = $paramFile
            DefaultProfile        = $hubCtx
            ErrorAction           = 'Stop'
        }
        foreach ($sk in $secretSplat.Keys) { $whatIfArgs[$sk] = $secretSplat[$sk] }
        $whatIfRes = Get-AzSubscriptionDeploymentWhatIfResult @whatIfArgs
        if ($null -eq $whatIfRes -or ([string]$whatIfRes.Status -ine 'Succeeded')) {
            $wStatus = if ($null -eq $whatIfRes) { 'null' } else { [string]$whatIfRes.Status }
            throw "WhatIf gate failed closed for MissionLZ stage '$Stage' (Status='$wStatus')."
        }
        $changes = if ($whatIfRes.PSObject.Properties['Changes'] -and $null -ne $whatIfRes.Changes) { @($whatIfRes.Changes) } else { @() }
        foreach ($chg in $changes) {
            if ($null -eq $chg) { continue }
            $ct = [string]$chg.ChangeType
            $rid = if ($chg.PSObject.Properties['FullyQualifiedResourceId']) { [string]$chg.FullyQualifiedResourceId } else { '' }
            if ($ct -ieq 'Delete') {
                throw "WhatIf gate refused destructive Delete change on '$rid' in MissionLZ stage '$Stage'."
            }
            if ($rid -match '\A/subscriptions/([^/]+)/' -and -not $approvedSet.Contains($Matches[1])) {
                throw "WhatIf gate refused out-of-scope subscription mutation on '$rid' (not in approvedSubscriptions)."
            }
        }

        if ($WhatIfOnly) {
            return [pscustomobject]@{ Stage = $Stage; DeploymentName = $deployName; Status = 'WhatIfSucceeded'; WhatIfResult = $whatIfRes }
        }

        # 2. Pre-wait deployment ID persistence (write-ahead with HMAC before calling New-AzSubscriptionDeployment)
        $stageEntry = [ordered]@{
            stage          = $Stage
            deploymentName = $deployName
            subscriptionId = $subs.Hub
            location       = $location
            status         = 'running'
            startedAtUtc   = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        $upsertStage = {
            param([System.Collections.IDictionary]$Entry)
            if (-not $CheckpointData.Contains('stages') -or $null -eq $CheckpointData['stages']) {
                $CheckpointData['stages'] = @($Entry)
            }
            elseif ($CheckpointData['stages'] -is [System.Collections.IDictionary]) {
                $CheckpointData['stages'][$Stage] = $Entry
            }
            else {
                $list = [System.Collections.Generic.List[object]]::new()
                $replaced = $false
                foreach ($existing in @($CheckpointData['stages'])) {
                    if ($existing -is [System.Collections.IDictionary] -and [string]$existing['stage'] -ceq $Stage) {
                        $list.Add($Entry)
                        $replaced = $true
                    }
                    else {
                        $list.Add($existing)
                    }
                }
                if (-not $replaced) { $list.Add($Entry) }
                $CheckpointData['stages'] = @($list.ToArray())
            }
        }
        & $upsertStage $stageEntry
        [void](Save-MissionLzCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory)

        # 3. Execute subscription-scope ARM deployment
        $deployArgs = @{
            Name                  = $deployName
            Location              = $location
            TemplateFile          = $tplInfo.FullPath
            TemplateParameterFile = $paramFile
            DefaultProfile        = $hubCtx
            ErrorAction           = 'Stop'
        }
        foreach ($sk in $secretSplat.Keys) { $deployArgs[$sk] = $secretSplat[$sk] }
        $depResult = New-AzSubscriptionDeployment @deployArgs
        if ($null -eq $depResult -or ([string]$depResult.ProvisioningState -ine 'Succeeded')) {
            $pState = if ($null -eq $depResult) { 'null' } else { [string]$depResult.ProvisioningState }
            $stageEntry['status'] = 'failed'
            & $upsertStage $stageEntry
            [void](Save-MissionLzCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory)
            throw "MissionLZ stage '$Stage' deployment '$deployName' did not succeed (ProvisioningState='$pState')."
        }

        # 4. Capture recursive deployment operations into schema-valid ownershipManifest
        $depResourceId = "/subscriptions/$($subs.Hub)/providers/Microsoft.Resources/deployments/$deployName"
        $captured = Get-RecursiveDeploymentResources -DeploymentResourceId $depResourceId -PinnedContext $hubCtx
        if (-not $CheckpointData.Contains('ownershipManifest') -or $null -eq $CheckpointData['ownershipManifest']) {
            $CheckpointData['ownershipManifest'] = [ordered]@{
                subscriptionIds         = [string[]]@($subs.Unique)
                deploymentNames         = @()
                resourceGroupIds        = @()
                resourceIds             = @()
                verifiedByDeploymentOps = $false
            }
        }
        $own = $CheckpointData['ownershipManifest']
        $subSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        if ($own.Contains('subscriptionIds')) {
            foreach ($sid in @($own['subscriptionIds'])) { if (-not [string]::IsNullOrWhiteSpace([string]$sid)) { [void]$subSet.Add([string]$sid) } }
        }
        foreach ($sid in @($subs.Unique)) { if (-not [string]::IsNullOrWhiteSpace([string]$sid)) { [void]$subSet.Add([string]$sid) } }
        $own['subscriptionIds'] = [string[]]@($subSet)

        $depNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($dn in @($own['deploymentNames'])) { if (-not [string]::IsNullOrWhiteSpace([string]$dn)) { [void]$depNames.Add([string]$dn) } }
        [void]$depNames.Add($deployName)
        $own['deploymentNames'] = [string[]]@($depNames)

        $rgIdSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        if ($own.Contains('resourceGroupIds')) {
            foreach ($r in @($own['resourceGroupIds'])) { if (-not [string]::IsNullOrWhiteSpace([string]$r)) { [void]$rgIdSet.Add([string]$r) } }
        }
        if ($own.Contains('resourceGroups')) {
            foreach ($r in @($own['resourceGroups'])) {
                $rs = [string]$r
                if ($rs -match '\A/subscriptions/[^/]+/resourceGroups/[^/]+\z') { [void]$rgIdSet.Add($rs) }
                elseif (-not [string]::IsNullOrWhiteSpace($rs)) { [void]$rgIdSet.Add("/subscriptions/$($subs.Hub)/resourceGroups/$rs") }
            }
            $own.Remove('resourceGroups')
        }
        $resSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($r in @($own['resourceIds'])) { if (-not [string]::IsNullOrWhiteSpace([string]$r)) { [void]$resSet.Add([string]$r) } }
        if ($null -ne $captured) {
            foreach ($rgProp in @('CreatedResourceGroups', 'ResourceGroups')) {
                if ($captured.PSObject.Properties[$rgProp]) {
                    foreach ($rg in @($captured.$rgProp)) {
                        $rgs = [string]$rg
                        if ($rgs -match '\A/subscriptions/[^/]+/resourceGroups/[^/]+\z') {
                            [void]$rgIdSet.Add($rgs)
                        }
                        elseif (-not [string]::IsNullOrWhiteSpace($rgs)) {
                            [void]$rgIdSet.Add("/subscriptions/$($subs.Hub)/resourceGroups/$rgs")
                        }
                    }
                }
            }
            foreach ($resProp in @('TaggedOwnedResources', 'ResourceIds', 'RoleAssignmentIds', 'PolicyAssignmentIds', 'LocksCreated')) {
                if ($captured.PSObject.Properties[$resProp]) {
                    foreach ($ri in @($captured.$resProp)) {
                        if (-not [string]::IsNullOrWhiteSpace([string]$ri)) { [void]$resSet.Add([string]$ri) }
                    }
                }
            }
            $own['verifiedByDeploymentOps'] = $true
        }
        elseif (-not $own.Contains('verifiedByDeploymentOps')) {
            $own['verifiedByDeploymentOps'] = $false
        }
        $own['resourceGroupIds'] = [string[]]@($rgIdSet)
        $own['resourceIds'] = [string[]]@($resSet)

        # 5. Stage-specific post-deploy verification & Hub discovery
        if ($Stage -eq 'mlzCore') {
            $rawOutputs = if ($depResult.PSObject.Properties['Outputs'] -and $null -ne $depResult.Outputs) { $depResult.Outputs } else { @{} }
            $getOut = {
                param([string]$Name)
                if ($rawOutputs -is [System.Collections.IDictionary] -and $rawOutputs.Contains($Name)) {
                    $v = $rawOutputs[$Name]
                    if ($v -is [System.Collections.IDictionary] -and $v.Contains('Value')) { return $v['Value'] }
                    if ($v -is [System.Collections.IDictionary] -and $v.Contains('value')) { return $v['value'] }
                    if ($null -ne $v -and $v.PSObject.Properties['Value']) { return $v.Value }
                    return $v
                }
                return $null
            }

            $hubVnetId = [string](& $getOut 'hubVirtualNetworkResourceId')
            $azfwId = [string](& $getOut 'azureFirewallResourceId')
            $lawId = [string](& $getOut 'logAnalyticsWorkspaceResourceId')
            $amplsId = [string](& $getOut 'privateLinkScopeResourceId')

            if ([string]::IsNullOrWhiteSpace($hubVnetId) -or [string]::IsNullOrWhiteSpace($azfwId) -or [string]::IsNullOrWhiteSpace($lawId)) {
                throw 'mlzCore deployment outputs missing required hubVirtualNetworkResourceId, azureFirewallResourceId, or logAnalyticsWorkspaceResourceId.'
            }

            # 5a. Fractional Log Analytics Workspace dailyQuotaGb PATCH (2023-09-01) + FAIL-CLOSED read-back!
            $targetLaQuota = if ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb']) {
                [decimal]$Config['logAnalyticsDailyQuotaGb']
            } elseif ($Config.Contains('isLab') -and $Config['isLab'] -eq $true) { [decimal]0.05 } else { [decimal]1.0 }
            $laRetDays = if ($Config.Contains('logAnalyticsWorkspaceRetentionInDays') -and $null -ne $Config['logAnalyticsWorkspaceRetentionInDays']) {
                [int]$Config['logAnalyticsWorkspaceRetentionInDays']
            } else { 30 }
            $opsCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Operations -PinnedContexts $PinnedContexts
            $fedLaSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Set-DeployLogAnalyticsWorkspaceCap'
            try {
                [void](Set-DeployLogAnalyticsWorkspaceCap -WorkspaceResourceId $lawId -ApprovedSubscriptions $approvedSubs `
                    -PinnedContext $opsCtx -DailyQuotaGb $targetLaQuota -RetentionInDays $laRetDays @fedLaSplat)
            }
            catch {
                $tdCmd = "pwsh -NoProfile -File scripts/deploy/Invoke-MissionLzDeploy.ps1 -Teardown -Execute -DiscardLastCopy -Resume $CheckpointPath"
                Write-Warning "ALERT: Stage 'mlzCore' failed Log Analytics dailyQuotaGb cap patch/verification before completion; the Log Analytics workspace may remain at the 1 GB/day pre-PATCH cap and incur ingestion charges. Recommend teardown: $tdCmd"
                throw
            }

            # 5b. Poll until async CMK temp VM(s) (customer-managed-keys.bicep Remove-VirtualMachine.ps1) are deleted across Hub, jumpBoxes, and domainControllers RGs
            $fedArmSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Test-ArmResourceIdSemantic'
            $parsedHubVnet = Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $approvedSubs @fedArmSplat
            $hubRgName = $parsedHubVnet.ResourceGroupName
            $cmkTargets = [System.Collections.Generic.List[object]]::new()
            $seenCmkKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            [void]$seenCmkKeys.Add("$($subs.Hub):$hubRgName")
            $cmkTargets.Add([pscustomobject]@{ SubscriptionId = $subs.Hub; ResourceGroupName = $hubRgName; Context = $hubCtx })
            if ($null -ne $CheckpointData -and $CheckpointData.Contains('ownershipManifest') -and $null -ne $CheckpointData['ownershipManifest'] -and $CheckpointData['ownershipManifest'].Contains('resourceGroupIds')) {
                foreach ($rgId in @($CheckpointData['ownershipManifest']['resourceGroupIds'])) {
                    if ([string]$rgId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)\z') {
                        $tSub = $Matches[1]; $tRg = $Matches[2]
                        if ($tRg -imatch 'jump|domain|adds|identity|id-') {
                            $tKey = "${tSub}:${tRg}"
                            if (-not $seenCmkKeys.Contains($tKey)) {
                                $tCtx = Get-MlzContextForSubscription -SubscriptionId $tSub -PinnedContexts $PinnedContexts
                                if ($null -ne $tCtx) {
                                    [void]$seenCmkKeys.Add($tKey)
                                    $cmkTargets.Add([pscustomobject]@{ SubscriptionId = $tSub; ResourceGroupName = $tRg; Context = $tCtx })
                                }
                            }
                        }
                    }
                }
            }
            $cmkCleaned = $false
            $remainingCmkRgs = @()
            for ($attempt = 1; $attempt -le $CmkPollMaxAttempts; $attempt++) {
                $stillFound = [System.Collections.Generic.List[string]]::new()
                foreach ($ct in $cmkTargets) {
                    $tierVms = @(Get-AzVM -ResourceGroupName $ct.ResourceGroupName -DefaultProfile $ct.Context -ErrorAction SilentlyContinue)
                    $cmkVms = @($tierVms | Where-Object { $null -ne $_ -and ([string]$_.Name -imatch 'cmk') })
                    if ($cmkVms.Count -gt 0) {
                        $stillFound.Add($ct.ResourceGroupName)
                    }
                }
                if ($stillFound.Count -eq 0) {
                    $cmkCleaned = $true
                    $remainingCmkRgs = @()
                    break
                }
                $remainingCmkRgs = @($stillFound.ToArray())
                if ($attempt -lt $CmkPollMaxAttempts) {
                    & $doSleep $CmkPollIntervalSeconds
                }
            }
            if (-not $cmkCleaned) {
                Write-Warning "Temporary CMK management VM(s) in '$($remainingCmkRgs -join ', ')' still present after $CmkPollMaxAttempts poll attempts; verify Remove-VirtualMachine.ps1 completion."
            }

            # 5c. Read-only Hub discovery: Azure Firewall ipconfig-client RFC1918 IP + Firewall Policy ID
            $parsedFw = Test-ArmResourceIdSemantic -ResourceId $azfwId -ExpectedProviderAndType 'Microsoft.Network/azureFirewalls' -ApprovedSubscriptions $approvedSubs @fedArmSplat
            $fwObj = Get-AzFirewall -ResourceGroupName $parsedFw.ResourceGroupName -Name $parsedFw.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop
            if ($null -eq $fwObj) { throw "Failed to discover deployed Azure Firewall '$($parsedFw.ResourceName)'." }

            $clientIp = ''
            $ipConfigs = if ($fwObj.PSObject.Properties['IpConfigurations'] -and $null -ne $fwObj.IpConfigurations) { @($fwObj.IpConfigurations) } else { @() }
            $primaryClientIpc = @($ipConfigs | Where-Object {
                $null -ne $_ -and (
                    ($_.PSObject.Properties['Name'] -and [string]$_.Name -ieq 'ipconfig-client') -or
                    ($_.PSObject.Properties['Subnet'] -and $null -ne $_.Subnet -and ([string]$_.Subnet.Id -imatch '/subnets/AzureFirewallSubnet$'))
                )
            }) | Select-Object -First 1
            if ($null -ne $primaryClientIpc -and $primaryClientIpc.PSObject.Properties['PrivateIPAddress']) {
                $clientIp = ([string]$primaryClientIpc.PrivateIPAddress).Trim()
            }
            if (-not (Test-MlzRfc1918Ipv4 -IpAddress $clientIp)) {
                throw "Discovered Azure Firewall ipconfig-client PrivateIPAddress '$clientIp' is missing or not a valid RFC1918 IPv4 address (never use management NIC)."
            }

            $fwPolicyId = if ($fwObj.PSObject.Properties['FirewallPolicy'] -and $null -ne $fwObj.FirewallPolicy -and $fwObj.FirewallPolicy.PSObject.Properties['Id']) {
                [string]$fwObj.FirewallPolicy.Id
            } else { '' }
            if ([string]::IsNullOrWhiteSpace($fwPolicyId)) {
                throw "Discovered Azure Firewall '$($parsedFw.ResourceName)' is missing FirewallPolicy.Id."
            }

            # 5d. Read-only Hub discovery: exact 15 MLZ Private DNS zones (FAIL Stage 1 if count != 15!)
            $dnsZones = @(Get-AzPrivateDnsZone -ResourceGroupName $hubRgName -DefaultProfile $hubCtx -ErrorAction Stop)
            $zoneMap = [ordered]@{}
            foreach ($dz in $dnsZones) {
                if ($null -eq $dz) { continue }
                $zKey = Resolve-MissionLzPrivateDnsZoneKey -ZoneName ([string]$dz.Name)
                if ($null -ne $zKey) {
                    $zId = if ($dz.PSObject.Properties['ResourceId']) { [string]$dz.ResourceId } elseif ($dz.PSObject.Properties['Id']) { [string]$dz.Id } else { '' }
                    if (-not [string]::IsNullOrWhiteSpace($zId)) {
                        $zoneMap[$zKey] = $zId
                    }
                }
            }
            if ($zoneMap.Count -ne 15) {
                $missingKeys = @($script:MissionLz15PrivateDnsZoneKeys | Where-Object { -not $zoneMap.Contains($_) })
                throw "MissionLZ Stage 1 discovery failed: expected exactly 15 Private DNS zones in '$hubRgName', found $($zoneMap.Count) (missing: $($missingKeys -join ', '))."
            }

            $opsPrefix = if ($Config.Contains('operationsVirtualNetworkAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['operationsVirtualNetworkAddressPrefix'])) { [string]$Config['operationsVirtualNetworkAddressPrefix'] } else { '10.0.131.0/24' }
            $lawPeIp = Get-MlzCidrHost -Cidr $opsPrefix -HostIndex 3

            $CheckpointData['discoveredHubOutputs'] = [ordered]@{
                hubVirtualNetworkResourceId      = $hubVnetId
                azureFirewallResourceId          = $azfwId
                nvaIpAddress                     = $clientIp
                hubDnsServers                    = @($clientIp)
                firewallPolicyResourceId         = $fwPolicyId
                logAnalyticsWorkspaceResourceId  = $lawId
                lawPrivateEndpointIpAddress      = $lawPeIp
                privateLinkScopeResourceId       = $amplsId
                privateDnsZonesResourceGroupName = $hubRgName
                privateDnsZoneResourceIds        = $zoneMap
                virtualNetworkGatewayOnHub       = $false
            }
        }
        elseif ($Stage -eq 'vpnGateway') {
            if (-not $CheckpointData.Contains('discoveredHubOutputs') -or $null -eq $CheckpointData['discoveredHubOutputs']) {
                $CheckpointData['discoveredHubOutputs'] = [ordered]@{}
            }
            $CheckpointData['discoveredHubOutputs']['virtualNetworkGatewayOnHub'] = $true
        }

        $stageEntry['status'] = 'succeeded'
        $stageEntry['completedAtUtc'] = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        & $upsertStage $stageEntry
        [void](Save-MissionLzCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory)

        return [pscustomobject]@{
            Stage                = $Stage
            DeploymentName       = $deployName
            Status               = 'Succeeded'
            DiscoveredHubOutputs = $CheckpointData['discoveredHubOutputs']
        }
    }
    finally {
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

#endregion

#region 8. C37 Export (avd-caf-binding/v1)

function Export-MissionLzCafBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)][string]$OutputPath,
        [string[]]$AvdApprovedSubscriptions = @(),
        [switch]$AllowInRepo,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    # Refuse export if pausedState.pausePhase == 'degraded' (AzFW IP drifted on resume!)
    if ($CheckpointData.Contains('pausedState') -and $CheckpointData['pausedState'] -is [System.Collections.IDictionary]) {
        if ([string]$CheckpointData['pausedState']['pausePhase'] -ceq 'degraded') {
            throw "Refusing C37 export: checkpoint pausedState.pausePhase is 'degraded' (Azure Firewall private IP changed during -ResumePaused). Reconcile UDRs and Hub IP drift before exporting avd-caf-binding/v1."
        }
    }

    $outDir = Assert-SafeLocalPath -Path $OutputPath -Purpose 'CafBindingOutputPath'
    if (-not $AllowInRepo -and (Test-IsInsideGitRepo -Path $outDir)) {
        throw "Refusing to write local-only C37 avd-caf-binding/v1 inside a git repository ('$outDir'). Supply an out-of-repo -OutputPath (or explicit -AllowInRepo)."
    }
    [void](New-HardenedDirectory -Path $outDir)

    if (-not $CheckpointData.Contains('discoveredHubOutputs') -or $CheckpointData['discoveredHubOutputs'] -isnot [System.Collections.IDictionary]) {
        throw 'Cannot export C37 binding: checkpoint missing discoveredHubOutputs (run mlzCore stage first).'
    }
    $hub = $CheckpointData['discoveredHubOutputs']
    $zoneMap = if ($hub.Contains('privateDnsZoneResourceIds') -and $hub['privateDnsZoneResourceIds'] -is [System.Collections.IDictionary]) {
        $hub['privateDnsZoneResourceIds']
    } else { @{} }
    if ($zoneMap.Count -ne 15) {
        throw "Cannot export C37 binding: expected 15 MissionLZ Private DNS zones, found $($zoneMap.Count)."
    }

    $subs = Get-MlzTargetSubscriptions -Config $Config
    $tenantId = [string]$Config['tenantId']
    $approvedSubs = [string[]]@($Config['approvedSubscriptions'] | ForEach-Object { [string]$_ })

    # Subscription writability rule (STRICT: keyed ONLY on subscription writability, NEVER on isLab!)
    $configRoSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
        foreach ($ro in @($Config['readOnlyPlatformSubscriptions'])) {
            if (-not [string]::IsNullOrWhiteSpace([string]$ro)) { [void]$configRoSet.Add(([string]$ro).Trim()) }
        }
    }
    $avdWritableSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($AvdApprovedSubscriptions)) {
        $st = [string]$s
        if (-not [string]::IsNullOrWhiteSpace($st) -and -not $configRoSet.Contains($st.Trim())) {
            [void]$avdWritableSet.Add($st.Trim())
        }
    }
    $resolveSubReadOnly = {
        param([string]$PlatformSubId)
        if ($configRoSet.Contains($PlatformSubId)) {
            return $true
        }
        if ($avdWritableSet.Count -gt 0) {
            return (-not $avdWritableSet.Contains($PlatformSubId))
        }
        if ($Config.Contains('emitCafBindingReadOnlyPlatform') -and $null -ne $Config['emitCafBindingReadOnlyPlatform']) {
            return [bool]$Config['emitCafBindingReadOnlyPlatform']
        }
        # Derive writability from config approvedSubscriptions minus readOnlyPlatformSubscriptions when explicit flag absent
        $inApproved = ($approvedSubs | Where-Object { $_ -ieq $PlatformSubId }).Count -gt 0
        return (-not $inApproved)
    }

    $hubReadOnly = & $resolveSubReadOnly $subs.Hub
    $opsReadOnly = & $resolveSubReadOnly $subs.Operations

    # Ensure approvedSubscriptions in C37 contains only writable subscriptions when AvdApprovedSubscriptions is provided
    $c37Approved = if ($avdWritableSet.Count -gt 0) {
        @($avdWritableSet)
    }
    else {
        $writableList = [System.Collections.Generic.List[string]]::new()
        foreach ($as in $approvedSubs) {
            if (($as -ieq $subs.Hub -and $hubReadOnly) -or ($as -ieq $subs.Operations -and $opsReadOnly)) { continue }
            $writableList.Add($as)
        }
        if ($writableList.Count -gt 0) { @($writableList.ToArray()) } else { $approvedSubs }
    }

    $hubVnetForC37 = if ($hub.Contains('hubVirtualNetworkResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$hub['hubVirtualNetworkResourceId'])) {
        [string]$hub['hubVirtualNetworkResourceId']
    } else {
        [string]$hub['hubVnetResourceId']
    }
    $platRefs = [ordered]@{
        hubVnetResourceId                       = $hubVnetForC37
        nvaIpAddress                            = [string]$hub['nvaIpAddress']
        hubDnsServers                           = [string[]]@($hub['hubDnsServers'] | ForEach-Object { [string]$_ })
        virtualNetworkGatewayOnHub              = [bool]($hub['virtualNetworkGatewayOnHub'] -eq $true)
        firewallPolicyResourceId                = [string]$hub['firewallPolicyResourceId']
        existingLogAnalyticsWorkspaceResourceId = [string]$hub['logAnalyticsWorkspaceResourceId']
        privateDnsZoneResourceIds               = $zoneMap
    }
    if ($hub.Contains('privateLinkScopeResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$hub['privateLinkScopeResourceId'])) {
        $platRefs['privateLinkScopeResourceId'] = [string]$hub['privateLinkScopeResourceId']
    }

    $binding = [ordered]@{
        schema                      = 'avd-caf-binding/v1'
        layer                       = 'org'
        bindingOrigin               = 'missionlz'
        isLab                       = [bool]($Config['isLab'] -eq $true)
        profileName                 = "mlz-$($Config['identifier'])-$($Config['environmentAbbreviation'])"
        tenantId                    = $tenantId
        approvedSubscriptions       = [string[]]@($c37Approved)
        connectivitySubscription    = [ordered]@{
            subscriptionId               = $subs.Hub
            readOnlyPlatformSubscription = $hubReadOnly
        }
        privateDnsZonesSubscription = [ordered]@{
            subscriptionId               = $subs.Hub
            readOnlyPlatformSubscription = $hubReadOnly
        }
        monitoringSubscription      = [ordered]@{
            subscriptionId               = $subs.Operations
            readOnlyPlatformSubscription = $opsReadOnly
        }
        platformReferences          = $platRefs
    }
    if ($hub.Contains('privateDnsZonesResourceGroupName') -and -not [string]::IsNullOrWhiteSpace([string]$hub['privateDnsZonesResourceGroupName'])) {
        $binding['resourceGroups'] = [ordered]@{
            strategy  = 'existing-precreated'
            overrides = [ordered]@{
                privateDNSZonesResourceGroupName = [string]$hub['privateDnsZonesResourceGroupName']
            }
        }
    }

    $bundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if ($null -ne $bundle.CafBindingSchema) {
        $schemaCheck = Test-DeployJsonSchema -Data $binding -Schema $bundle.CafBindingSchema
        if (-not $schemaCheck.Valid) {
            throw "Emitted C37 avd-caf-binding/v1 failed schema validation: $($schemaCheck.Errors -join '; ')"
        }
    }

    $bindingPath = Join-Path $outDir 'missionlz-caf-binding.json'
    [void](Write-AtomicHardenedFile -Path $bindingPath -Content ($binding | ConvertTo-Json -Depth 20) -BaseDirectory $outDir)

    return [pscustomobject]@{
        BindingPath = $bindingPath
        Binding     = $binding
    }
}

#endregion

#region 9. Pause & ResumePaused (Full Guard Stack + All ipConfigurations + Degraded IP-Drift State)

function Invoke-MissionLzPause {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'doSleep', Justification = 'Preserved verbatim from avd-ops@544e096b without behavioral changes.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][hashtable]$PinnedContexts,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [switch]$Force,
        [string]$ForceRationale,
        [switch]$LivePricing,
        [switch]$Unattended,
        [string]$HmacKeyDirectory,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$PromptFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot,
        [string]$RetailPricesPath
    )

    $doPrompt = if ($null -ne $PromptFn) { $PromptFn } else { { param([string]$m) Read-Host $m } }
    $doSleep = if ($null -ne $SleepFn) { $SleepFn } else { { param([int]$s) Start-Sleep -Seconds $s } }

    $cpFull = Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'MissionLzCheckpointPath'
    $cpDir = Split-Path -Parent $cpFull
    $cpData = Read-DeployJsonSafe -Path $cpFull
    [void](Assert-MissionLzCheckpointIntegrity -CheckpointData $cpData -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions -HmacKeyDirectory $HmacKeyDirectory)

    $cfg = $cpData['resolvedConfig']
    if ($cpData.Contains('pausedState') -and $null -ne $cpData['pausedState'] -and ([string]$cpData['pausedState']['pausePhase']) -ceq 'paused') {
        throw 'MissionLZ checkpoint is already in pausePhase=paused; run -ResumePaused before calling -Pause again (avoids overwriting captured Firewall ipConfigurations).'
    }
    $isLab = ($cfg['isLab'] -eq $true)
    $subs = Get-MlzTargetSubscriptions -Config $cfg
    $approvedSubs = [string[]]@($cfg['approvedSubscriptions'] | ForEach-Object { [string]$_ })

    # Interactive-only -Force + rationale sanitization (10-500 Unicode runes)
    $sanitizedRationale = $null
    if ($Force) {
        if ($Unattended) {
            throw '-Force is interactive-only and cannot be combined with -Unattended.'
        }
        $sanitizedRationale = ConvertTo-MlzSanitizedRationale -Text $ForceRationale -MinRunes 10 -MaxRunes 500 -ParameterName 'ForceRationale'
    }
    if (-not $isLab -and -not $Force) {
        throw 'Refusing -Pause on non-lab (isLab=false) MissionLZ Hub without interactive -Force and -ForceRationale.'
    }

    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        Assert-PinnedAzContext -PinnedContext $sCtx -ExpectedSubscriptionId $subId -ExpectedTenantId ([string]$cfg['tenantId']) -ExpectedCloud ([string]$cfg['cloud']) -ApprovedSubscriptions $approvedSubs
    }

    $hubCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Hub -PinnedContexts $PinnedContexts
    $hub = $cpData['discoveredHubOutputs']
    $fwId = [string]$hub['azureFirewallResourceId']
    $hubVnetId = if ($hub.Contains('hubVirtualNetworkResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$hub['hubVirtualNetworkResourceId'])) {
        [string]$hub['hubVirtualNetworkResourceId']
    } else {
        [string]$hub['hubVnetResourceId']
    }
    $fedArmSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Test-ArmResourceIdSemantic'
    $parsedFw = Test-ArmResourceIdSemantic -ResourceId $fwId -ExpectedProviderAndType 'Microsoft.Network/azureFirewalls' -ApprovedSubscriptions $approvedSubs @fedArmSplat
    $parsedVnet = Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $approvedSubs @fedArmSplat

    $azfw = Get-AzFirewall -ResourceGroupName $parsedFw.ResourceGroupName -Name $parsedFw.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop

    # Check shared-hub safety triggers: external peerings, active S2S VPN connections, private RFC1918 DNAT rules
    $ownedVnets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$ownedVnets.Add($hubVnetId)
    if ($cpData.Contains('ownershipManifest') -and $null -ne $cpData['ownershipManifest'] -and $cpData['ownershipManifest'].Contains('resourceIds')) {
        foreach ($rid in @($cpData['ownershipManifest']['resourceIds'])) {
            if ([string]$rid -imatch '/providers/Microsoft\.Network/virtualNetworks/[^/]+$') { [void]$ownedVnets.Add([string]$rid) }
        }
    }

    $sharedTriggers = [System.Collections.Generic.List[string]]::new()
    $peerings = @(Get-AzVirtualNetworkPeering -ResourceGroupName $parsedVnet.ResourceGroupName -VirtualNetworkName $parsedVnet.ResourceName -DefaultProfile $hubCtx -ErrorAction SilentlyContinue)
    foreach ($p in $peerings) {
        if ($null -ne $p -and $p.PSObject.Properties['RemoteVirtualNetwork'] -and $null -ne $p.RemoteVirtualNetwork) {
            $remId = [string]$p.RemoteVirtualNetwork.Id
            if (-not [string]::IsNullOrWhiteSpace($remId) -and -not $ownedVnets.Contains($remId)) {
                $sharedTriggers.Add("external_peering:$remId")
            }
        }
    }

    if ($hub['virtualNetworkGatewayOnHub'] -eq $true -or ($cfg.Contains('deployVpnGateway') -and $cfg['deployVpnGateway'] -eq $true)) {
        $vpnConns = @(Get-AzVirtualNetworkGatewayConnection -ResourceGroupName $parsedVnet.ResourceGroupName -DefaultProfile $hubCtx -ErrorAction SilentlyContinue)
        if ($vpnConns.Count -gt 0) {
            $sharedTriggers.Add("active_s2s_vpn_connections:$($vpnConns.Count)")
        }
    }

    # Check DNAT private RFC1918 rules on Firewall & FirewallPolicy
    $hasPrivateDnat = $false
    if ($azfw.PSObject.Properties['NatRuleCollections'] -and $null -ne $azfw.NatRuleCollections) {
        foreach ($nc in @($azfw.NatRuleCollections)) {
            if ($null -eq $nc -or -not $nc.PSObject.Properties['Rules']) { continue }
            foreach ($nr in @($nc.Rules)) {
                if ($null -ne $nr -and $nr.PSObject.Properties['TranslatedAddress'] -and (Test-MlzRfc1918Ipv4 -IpAddress ([string]$nr.TranslatedAddress))) {
                    $hasPrivateDnat = $true
                }
            }
        }
    }
    if (-not $hasPrivateDnat -and $azfw.PSObject.Properties['FirewallPolicy'] -and $null -ne $azfw.FirewallPolicy -and -not [string]::IsNullOrWhiteSpace([string]$azfw.FirewallPolicy.Id)) {
        $polId = [string]$azfw.FirewallPolicy.Id
        if ($polId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/firewallPolicies/([^/]+)\z') {
            $polObj = Get-AzFirewallPolicy -ResourceGroupName $Matches[2] -Name $Matches[3] -DefaultProfile $hubCtx -ErrorAction SilentlyContinue
            if ($null -ne $polObj -and $polObj.PSObject.Properties['RuleCollectionGroups'] -and $null -ne $polObj.RuleCollectionGroups) {
                foreach ($rcg in @($polObj.RuleCollectionGroups)) {
                    $rcs = if ($rcg.PSObject.Properties['RuleCollections']) { @($rcg.RuleCollections) } elseif ($rcg.PSObject.Properties['Properties'] -and $rcg.Properties.PSObject.Properties['RuleCollections']) { @($rcg.Properties.RuleCollections) } else { @() }
                    foreach ($rc in $rcs) {
                        if ($null -ne $rc -and [string]$rc.RuleCollectionType -ieq 'FirewallPolicyNatRuleCollection' -and $rc.PSObject.Properties['Rules']) {
                            foreach ($nr in @($rc.Rules)) {
                                if ($null -ne $nr -and $nr.PSObject.Properties['TranslatedAddress'] -and (Test-MlzRfc1918Ipv4 -IpAddress ([string]$nr.TranslatedAddress))) {
                                    $hasPrivateDnat = $true
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    if ($hasPrivateDnat) {
        $sharedTriggers.Add('dnat_private_ip')
    }

    if ($sharedTriggers.Count -gt 0) {
        if ($Unattended) {
            throw "Refusing Hub Firewall deallocation in -Unattended mode due to shared-hub guard(s): $($sharedTriggers -join ', ')."
        }
        $ack = & $doPrompt "Shared Hub guard triggered ($($sharedTriggers -join ', ')). Type 'PAUSE SHARED HUB FIREWALL' to proceed"
        if ($ack -cne 'PAUSE SHARED HUB FIREWALL') {
            throw "Shared Hub pause aborted: typed confirmation did not match 'PAUSE SHARED HUB FIREWALL'."
        }
    }

    # Compute paused standing burn BEFORE mutating Azure resources or checkpoint (fail closed on pricing/lockfile/missing-meter errors)
    $standingHourly = [decimal]0
    $standingMonthly = [decimal]0
    $continuingUsageMeters = [System.Collections.Generic.List[object]]::new()
    $mlzBundle = Get-MissionLzContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot -RetailPricesPath $RetailPricesPath
    $aggByMeter = @{}
    if ($null -ne $mlzBundle.Contract -and $mlzBundle.Contract.Contains('meterDefinitions') -and $null -ne $mlzBundle.Contract['meterDefinitions']) {
        foreach ($md in @($mlzBundle.Contract['meterDefinitions'])) {
            if ($null -ne $md -and $md.Contains('meterKey') -and $md.Contains('billingAggregation')) {
                $aggByMeter[[string]$md['meterKey']] = [string]$md['billingAggregation']
            }
        }
    }
    $fullEst = Get-MissionLzCostEstimate -Config $cfg -LivePricing:$LivePricing -Unattended:$Unattended -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot -RetailPricesPath $RetailPricesPath
    foreach ($li in @($fullEst['lineItems'])) {
        $mk = [string]$li['meterKey']
        if ($mk.StartsWith('firewall:') -or $mk.StartsWith('vm:') -or $mk.StartsWith('cmkTempVm:') -or $mk.StartsWith('nva:DataProcessed')) { continue }
        if ([bool]$li['missing']) {
            throw "Refusing to pause: standing-burn meter '$mk' is missing pricing (cannot compute pausedStandingMonthlyUsd)."
        }
        $unitStr = [string]$li['unit']
        $agg = if ($aggByMeter.ContainsKey($mk)) { $aggByMeter[$mk] } else { '' }
        if ($unitStr -in @('1 Hour', '1/Hour')) {
            $hr = [decimal]$li['unitPriceUsd'] * [decimal]$li['quantity']
            $standingHourly += $hr
            $standingMonthly += ($hr * [decimal]744)
        }
        elseif ($agg -eq 'fixedMonthly' -or $mk -in @('privateDnsZone:Zone', 'keyVault:HsmKey', 'disk:P10_LRS', 'storage:LRS', 'storage:GRS', 'storage:ZRS', 'storage:RAGRS') -or $unitStr -in @('1/Month', '1 GB/Month', '1')) {
            $standingMonthly += ([decimal]$li['unitPriceUsd'] * [decimal]$li['quantity'])
        }
        elseif ($unitStr -in @('1 GB', '1M')) {
            $continuingUsageMeters.Add([ordered]@{
                meterKey     = $mk
                name         = [string]$li['name']
                unit         = $unitStr
                unitPriceUsd = [math]::Round([decimal]$li['unitPriceUsd'], 6)
            })
        }
    }

    # Capture ALL ipConfigurations (primary + additionalFwPipCount 0..10) + managementIpConfiguration BEFORE Deallocate()
    $capturedIpConfigs = [System.Collections.Generic.List[object]]::new()
    $priorClientIp = [string]$hub['nvaIpAddress']
    if ($azfw.PSObject.Properties['IpConfigurations'] -and $null -ne $azfw.IpConfigurations) {
        foreach ($ipc in @($azfw.IpConfigurations)) {
            if ($null -eq $ipc) { continue }
            $ipcName = if ($ipc.PSObject.Properties['Name']) { [string]$ipc.Name } else { '' }
            $pipId = if ($ipc.PSObject.Properties['PublicIPAddress'] -and $null -ne $ipc.PublicIPAddress) { [string]$ipc.PublicIPAddress.Id } else { '' }
            $snetId = if ($ipc.PSObject.Properties['Subnet'] -and $null -ne $ipc.Subnet) { [string]$ipc.Subnet.Id } else { '' }
            $privIp = if ($ipc.PSObject.Properties['PrivateIPAddress']) { [string]$ipc.PrivateIPAddress } else { '' }
            if ($ipcName -ieq 'ipconfig-client' -and -not [string]::IsNullOrWhiteSpace($privIp)) {
                $priorClientIp = $privIp
            }
            $isPrimary = ($ipcName -ieq 'ipconfig-client') -or ($capturedIpConfigs.Count -eq 0)
            $capturedIpConfigs.Add([ordered]@{
                name               = $ipcName
                publicIpResourceId = $pipId
                subnetResourceId   = $snetId
                privateIpAddress   = $privIp
                isPrimary          = $isPrimary
            })
        }
    }
    $mgmtPipId = if ($azfw.PSObject.Properties['ManagementIpConfiguration'] -and $null -ne $azfw.ManagementIpConfiguration -and $azfw.ManagementIpConfiguration.PSObject.Properties['PublicIPAddress'] -and $null -ne $azfw.ManagementIpConfiguration.PublicIPAddress) {
        [string]$azfw.ManagementIpConfiguration.PublicIPAddress.Id
    } else { '' }

    # Write-ahead pausePhase = 'pausing'
    $ps = [ordered]@{
        isPaused                 = $true
        pausePhase               = 'pausing'
        pausedAtUtc              = $NowUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        firewallResourceId       = $fwId
        vnetResourceId           = $hubVnetId
        priorPrivateIp           = $priorClientIp
        ipConfigurations         = @($capturedIpConfigs.ToArray())
        wasDeallocated           = $false
        deallocatedVmResourceIds = @()
    }
    if (-not [string]::IsNullOrWhiteSpace($mgmtPipId)) { $ps['managementIpResourceId'] = $mgmtPipId }
    if (-not [string]::IsNullOrWhiteSpace($sanitizedRationale)) { $ps['forceRationale'] = $sanitizedRationale }
    $cpData['pausedState'] = $ps
    [void](Save-MissionLzCheckpoint -CheckpointPath $cpFull -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory)

    # Stop & deallocate any MLZ-owned VMs (jumpboxes / ADDS DCs)
    $deallocVms = [System.Collections.Generic.List[string]]::new()
    $pauseNotFoundRx = 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found|404'
    if ($cpData.Contains('ownershipManifest') -and $null -ne $cpData['ownershipManifest'] -and $cpData['ownershipManifest'].Contains('resourceIds')) {
        foreach ($rid in @($cpData['ownershipManifest']['resourceIds'])) {
            if ([string]$rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Compute/virtualMachines/([^/]+)\z') {
                $vSub = $Matches[1]; $vRg = $Matches[2]; $vName = $Matches[3]
                $vCtx = Get-MlzContextForSubscription -SubscriptionId $vSub -PinnedContexts $PinnedContexts
                if ($null -eq $vCtx) { continue }
                $vmObj = $null
                try {
                    $vmObj = Get-AzVM -ResourceGroupName $vRg -Name $vName -DefaultProfile $vCtx -ErrorAction Stop
                }
                catch {
                    if ($_.Exception.Message -notmatch $pauseNotFoundRx) { throw }
                }
                if ($null -eq $vmObj) {
                    Write-Verbose "Skipping VM '$vRg/$vName' during pause because it no longer exists (for example, deleted CMK temp VM)."
                    continue
                }
                [void](Stop-AzVM -ResourceGroupName $vRg -Name $vName -Force -DefaultProfile $vCtx -ErrorAction Stop)
                $deallocVms.Add([string]$rid)
            }
        }
    }
    $ps['deallocatedVmResourceIds'] = @($deallocVms.ToArray())

    # Deallocate Azure Firewall
    $azfw.Deallocate()
    [void](Set-AzFirewall -AzureFirewall $azfw -DefaultProfile $hubCtx -ErrorAction Stop)
    $ps['wasDeallocated'] = $true

    $ps['pausedStandingHourlyUsd'] = [math]::Round($standingHourly, 4)
    $ps['pausedStandingMonthlyUsd'] = [math]::Round($standingMonthly, 2)
    $ps['continuingUsageMeters'] = @($continuingUsageMeters.ToArray())
    $ps['pausePhase'] = 'paused'
    [void](Save-MissionLzCheckpoint -CheckpointPath $cpFull -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory)

    if ($continuingUsageMeters.Count -gt 0) {
        $usageNames = ($continuingUsageMeters | ForEach-Object { $_['meterKey'] }) -join ', '
        Write-Warning "Paused MissionLZ Hub still has usage-based meters that continue billing on activity (excluded from standing total): $usageNames"
    }

    return [pscustomobject]@{
        ExitCode                 = 0
        PausePhase               = 'paused'
        CapturedIpConfigCount    = $capturedIpConfigs.Count
        PausedStandingHourlyUsd  = $ps['pausedStandingHourlyUsd']
        PausedStandingMonthlyUsd = $ps['pausedStandingMonthlyUsd']
        ContinuingUsageMeters    = @($continuingUsageMeters.ToArray())
        CheckpointData           = $cpData
    }
}

function Invoke-MissionLzResumePaused {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][hashtable]$PinnedContexts,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [string]$HmacKeyDirectory,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $cpFull = Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'MissionLzCheckpointPath'
    $cpDir = Split-Path -Parent $cpFull
    $cpData = Read-DeployJsonSafe -Path $cpFull
    [void](Assert-MissionLzCheckpointIntegrity -CheckpointData $cpData -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions -HmacKeyDirectory $HmacKeyDirectory)

    if (-not $cpData.Contains('pausedState') -or $cpData['pausedState'] -isnot [System.Collections.IDictionary]) {
        throw 'MissionLZ checkpoint does not contain pausedState.'
    }
    $ps = $cpData['pausedState']
    $cfg = $cpData['resolvedConfig']
    $subs = Get-MlzTargetSubscriptions -Config $cfg
    $approvedSubs = [string[]]@($cfg['approvedSubscriptions'] | ForEach-Object { [string]$_ })

    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        Assert-PinnedAzContext -PinnedContext $sCtx -ExpectedSubscriptionId $subId -ExpectedTenantId ([string]$cfg['tenantId']) -ExpectedCloud ([string]$cfg['cloud']) -ApprovedSubscriptions $approvedSubs
    }

    $ps['pausePhase'] = 'resuming'
    [void](Save-MissionLzCheckpoint -CheckpointPath $cpFull -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory)

    $hubCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Hub -PinnedContexts $PinnedContexts
    $snap = if ($ps.Contains('firewallSnapshot') -and $ps['firewallSnapshot'] -is [System.Collections.IDictionary]) { $ps['firewallSnapshot'] } else { $ps }
    $fedArmSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Test-ArmResourceIdSemantic'
    $parsedFw = Test-ArmResourceIdSemantic -ResourceId ([string]$snap['firewallResourceId']) -ExpectedProviderAndType 'Microsoft.Network/azureFirewalls' -ApprovedSubscriptions $approvedSubs @fedArmSplat
    $parsedVnet = Test-ArmResourceIdSemantic -ResourceId ([string]$snap['vnetResourceId']) -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $approvedSubs @fedArmSplat

    $azfw = Get-AzFirewall -ResourceGroupName $parsedFw.ResourceGroupName -Name $parsedFw.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop
    $vnetObj = Get-AzVirtualNetwork -ResourceGroupName $parsedVnet.ResourceGroupName -Name $parsedVnet.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop

    $clientPips = [System.Collections.Generic.List[object]]::new()
    foreach ($ipc in @($snap['ipConfigurations'])) {
        if ($null -eq $ipc -or [string]::IsNullOrWhiteSpace([string]$ipc['publicIpResourceId'])) { continue }
        $pPip = Test-ArmResourceIdSemantic -ResourceId ([string]$ipc['publicIpResourceId']) -ExpectedProviderAndType 'Microsoft.Network/publicIPAddresses' -ApprovedSubscriptions $approvedSubs @fedArmSplat
        $clientPips.Add((Get-AzPublicIpAddress -ResourceGroupName $pPip.ResourceGroupName -Name $pPip.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop))
    }
    $mgmtPipObj = $null
    if ($snap.Contains('managementIpResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$snap['managementIpResourceId'])) {
        $pMgmt = Test-ArmResourceIdSemantic -ResourceId ([string]$snap['managementIpResourceId']) -ExpectedProviderAndType 'Microsoft.Network/publicIPAddresses' -ApprovedSubscriptions $approvedSubs @fedArmSplat
        $mgmtPipObj = Get-AzPublicIpAddress -ResourceGroupName $pMgmt.ResourceGroupName -Name $pMgmt.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop
    }

    $pipType = 'Microsoft.Azure.Commands.Network.Models.PSPublicIpAddress' -as [type]
    $rawClientPips = @($clientPips.ToArray())
    $clientPipArg = if ($null -ne $pipType -and $rawClientPips.Count -gt 0 -and (@($rawClientPips | Where-Object { $_ -isnot $pipType }).Count -eq 0)) {
        [Microsoft.Azure.Commands.Network.Models.PSPublicIpAddress[]]$rawClientPips
    }
    else {
        $rawClientPips
    }
    $azfw.Allocate($vnetObj, $clientPipArg, $mgmtPipObj)
    $updatedFw = Set-AzFirewall -AzureFirewall $azfw -DefaultProfile $hubCtx -ErrorAction Stop
    if ($null -eq $updatedFw) {
        $updatedFw = Get-AzFirewall -ResourceGroupName $parsedFw.ResourceGroupName -Name $parsedFw.ResourceName -DefaultProfile $hubCtx -ErrorAction SilentlyContinue
    }

    $newClientIp = ''
    if ($null -ne $updatedFw -and $updatedFw.PSObject.Properties['IpConfigurations'] -and $null -ne $updatedFw.IpConfigurations) {
        $primary = @($updatedFw.IpConfigurations | Where-Object { $null -ne $_ -and ([string]$_.Name -ieq 'ipconfig-client') }) | Select-Object -First 1
        if ($null -eq $primary) { $primary = @($updatedFw.IpConfigurations) | Select-Object -First 1 }
        if ($null -ne $primary -and $primary.PSObject.Properties['PrivateIPAddress']) {
            $newClientIp = ([string]$primary.PrivateIPAddress).Trim()
        }
    }

    $priorIp = [string]$snap['priorPrivateIp']
    if (-not [string]::IsNullOrWhiteSpace($priorIp) -and -not [string]::IsNullOrWhiteSpace($newClientIp) -and $priorIp -ne $newClientIp) {
        $ps['pausePhase'] = 'degraded'
        $ps['isPaused'] = $false
        $ps['driftedPrivateIp'] = $newClientIp
        $snap['wasDeallocated'] = $false
        [void](Save-MissionLzCheckpoint -CheckpointPath $cpFull -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory)
        Write-Warning "HIGH-SEVERITY DRIFT: Re-allocated Azure Firewall private IP changed from '$priorIp' to '$newClientIp'! Checkpoint marked pausePhase='degraded'; C37 export blocked until spoke UDRs and DNS forwarders are reconciled."
        return [pscustomobject]@{
            ExitCode         = 2
            PausePhase       = 'degraded'
            PriorPrivateIp   = $priorIp
            NewPrivateIp     = $newClientIp
            CheckpointData   = $cpData
        }
    }

    # Start previously paused MLZ VMs
    foreach ($vid in @($ps['deallocatedVmResourceIds'])) {
        if ([string]$vid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Compute/virtualMachines/([^/]+)\z') {
            $vCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
            if ($null -ne $vCtx) {
                [void](Start-AzVM -ResourceGroupName $Matches[2] -Name $Matches[3] -DefaultProfile $vCtx -ErrorAction Stop)
            }
        }
    }

    $snap['wasDeallocated'] = $false
    $ps['isPaused'] = $false
    $ps['pausePhase'] = 'active'
    $ps['resumedAtUtc'] = $NowUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    [void](Save-MissionLzCheckpoint -CheckpointPath $cpFull -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory)

    return [pscustomobject]@{
        ExitCode       = 0
        PausePhase     = 'active'
        NewPrivateIp   = $newClientIp
        CheckpointData = $cpData
    }
}

#endregion

#region 10. Teardown (M.1..M.8, Deployment-Op Ownership Only, External Dependency Refusal Gate)

function Invoke-MissionLzTeardown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][hashtable]$PinnedContexts,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [switch]$Execute,
        [switch]$DiscardLastCopy,
        [switch]$ForceRemoveExternalPeerings,
        [string[]]$ConfirmedExternalPeeringIds = @(),
        [switch]$Unattended,
        [string]$HmacKeyDirectory,
        [string]$LabSubscriptionsPath,
        [scriptblock]$PromptFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $doPrompt = if ($null -ne $PromptFn) { $PromptFn } else { { param([string]$m) Read-Host $m } }
    $cpFull = Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'MissionLzCheckpointPath'
    $cpDir = Split-Path -Parent $cpFull
    $cpData = Read-DeployJsonSafe -Path $cpFull
    $fedArmSplat = Get-MlzFedRootSplat -RepoRoot $RepoRoot -ContractRoot $ContractRoot -CommandName 'Test-ArmResourceIdSemantic'
    $notFoundRx = 'NotFound|ResourceNotFound|ResourceGroupNotFound|PolicyAssignmentNotFound|VaultNotFound|could not be found|404'

    $getMlzTagValue = {
        param($Obj, [string]$Key)
        if ($null -eq $Obj) { return $null }
        foreach ($propName in @('Tags', 'Tag')) {
            if (-not $Obj.PSObject.Properties[$propName] -or $null -eq $Obj.$propName) { continue }
            $tMap = $Obj.$propName
            if ($tMap -is [System.Collections.Generic.IDictionary[string, string]]) {
                [string]$tv = $null
                if ($tMap.TryGetValue($Key, [ref]$tv)) { return $tv }
            }
            elseif ($tMap -is [System.Collections.IDictionary] -and $tMap.Contains($Key)) {
                return [string]$tMap[$Key]
            }
        }
        return $null
    }

    # 1. Mandatory HMAC + resolvedConfigDigest + Tenant/ApprovedSubscriptions verification
    [void](Assert-MissionLzCheckpointIntegrity -CheckpointData $cpData -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions -HmacKeyDirectory $HmacKeyDirectory)

    $cfg = $cpData['resolvedConfig']
    $isLab = ($cfg.Contains('isLab') -and $cfg['isLab'] -eq $true)
    $labRunId = if ($cfg.Contains('labRunId') -and -not [string]::IsNullOrWhiteSpace([string]$cfg['labRunId'])) { [string]$cfg['labRunId'] } else { '' }
    $subs = Get-MlzTargetSubscriptions -Config $cfg
    $approvedSubs = [string[]]@($cfg['approvedSubscriptions'] | ForEach-Object { [string]$_ })

    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        Assert-PinnedAzContext -PinnedContext $sCtx -ExpectedSubscriptionId $subId -ExpectedTenantId ([string]$cfg['tenantId']) -ExpectedCloud ([string]$cfg['cloud']) -ApprovedSubscriptions $approvedSubs
    }

    # 2. Deployment-op ownership ONLY (NEVER tag-only!)
    $ownedResourceIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ownedRgs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ownedSubRgPairs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $bareOwnedRgs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $createdSubRgPairs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $bareCreatedRgs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ownedVnets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $deploymentNames = [System.Collections.Generic.List[string]]::new()

    if ($cpData.Contains('stages') -and $null -ne $cpData['stages']) {
        if ($cpData['stages'] -is [System.Collections.IDictionary]) {
            foreach ($stK in $cpData['stages'].Keys) {
                $stObj = $cpData['stages'][$stK]
                if ($stObj -is [System.Collections.IDictionary] -and $stObj.Contains('deploymentName') -and -not [string]::IsNullOrWhiteSpace([string]$stObj['deploymentName'])) {
                    $deploymentNames.Add([string]$stObj['deploymentName'])
                }
            }
        }
        else {
            foreach ($stObj in @($cpData['stages'])) {
                if ($stObj -is [System.Collections.IDictionary] -and $stObj.Contains('deploymentName') -and -not [string]::IsNullOrWhiteSpace([string]$stObj['deploymentName'])) {
                    $deploymentNames.Add([string]$stObj['deploymentName'])
                }
            }
        }
    }
    if ($deploymentNames.Count -eq 0) {
        throw 'Teardown refused: checkpoint records zero deployment operations (tag-only teardown is strictly forbidden).'
    }

    $hubCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Hub -PinnedContexts $PinnedContexts
    foreach ($dn in $deploymentNames) {
        $depResId = "/subscriptions/$($subs.Hub)/providers/Microsoft.Resources/deployments/$dn"
        $rec = Get-RecursiveDeploymentResources -DeploymentResourceId $depResId -PinnedContext $hubCtx
        if ($null -ne $rec) {
            foreach ($resProp in @('TaggedOwnedResources', 'ResourceIds', 'RoleAssignmentIds', 'PolicyAssignmentIds', 'LocksCreated')) {
                if ($rec.PSObject.Properties[$resProp]) {
                    foreach ($ri in @($rec.$resProp)) {
                        $ris = [string]$ri
                        if (-not [string]::IsNullOrWhiteSpace($ris)) {
                            [void]$ownedResourceIds.Add($ris)
                            if ($ris -imatch '/providers/Microsoft\.Network/virtualNetworks/[^/]+$') { [void]$ownedVnets.Add($ris) }
                            if ($ris -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)(?:/|\z)' -and $Matches[2] -ine 'NetworkWatcherRG') {
                                [void]$ownedRgs.Add($Matches[2])
                                [void]$ownedSubRgPairs.Add("$($Matches[1].ToLowerInvariant()):$($Matches[2].ToLowerInvariant())")
                            }
                        }
                    }
                }
            }
            foreach ($rgProp in @('CreatedResourceGroups', 'ResourceGroups')) {
                if ($rec.PSObject.Properties[$rgProp]) {
                    foreach ($rg in @($rec.$rgProp)) {
                        $rgs = [string]$rg
                        if ($rgs -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)\z') {
                            if ($Matches[2] -ine 'NetworkWatcherRG') {
                                [void]$ownedRgs.Add($Matches[2])
                                $pair = "$($Matches[1].ToLowerInvariant()):$($Matches[2].ToLowerInvariant())"
                                [void]$ownedSubRgPairs.Add($pair)
                                [void]$createdSubRgPairs.Add($pair)
                            }
                        }
                        elseif (-not [string]::IsNullOrWhiteSpace($rgs) -and $rgs -ine 'NetworkWatcherRG') {
                            [void]$ownedRgs.Add($rgs)
                            if ($subs.IsSingleSub) {
                                $pair = "$($subs.Hub.ToLowerInvariant()):$($rgs.ToLowerInvariant())"
                                [void]$ownedSubRgPairs.Add($pair)
                                [void]$createdSubRgPairs.Add($pair)
                            }
                            else {
                                [void]$bareOwnedRgs.Add($rgs)
                                [void]$bareCreatedRgs.Add($rgs)
                            }
                        }
                    }
                }
            }
        }
    }
    if ($ownedResourceIds.Count -eq 0 -and $ownedRgs.Count -eq 0) {
        throw 'Teardown refused: live deployment-operation lookup returned zero owned resources (tag-only teardown is strictly forbidden).'
    }

    $isRgOwnedInSub = {
        param([string]$SubId, [string]$RgName, $SubCtx)
        $pairKey = "$($SubId.ToLowerInvariant()):$($RgName.ToLowerInvariant())"
        if ($ownedSubRgPairs.Contains($pairKey)) { return $true }
        if ($bareOwnedRgs.Contains($RgName) -and $isLab -and -not [string]::IsNullOrWhiteSpace($labRunId)) {
            try {
                $rgCheck = Get-AzResourceGroup -Name $RgName -DefaultProfile $SubCtx -ErrorAction Stop
                if ($null -ne $rgCheck) {
                    $t = & $getMlzTagValue $rgCheck 'avdops-lab-run'
                    return ($t -ceq $labRunId)
                }
            }
            catch {
                if ($_.Exception.Message -imatch $notFoundRx) { return $false }
                throw
            }
        }
        return $false
    }

    $hub = if ($cpData.Contains('discoveredHubOutputs') -and $cpData['discoveredHubOutputs'] -is [System.Collections.IDictionary]) { $cpData['discoveredHubOutputs'] } else { @{} }
    $hubVnetId = if ($hub.Contains('hubVirtualNetworkResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$hub['hubVirtualNetworkResourceId'])) {
        [string]$hub['hubVirtualNetworkResourceId']
    } elseif ($hub.Contains('hubVnetResourceId')) {
        [string]$hub['hubVnetResourceId']
    } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($hubVnetId)) { [void]$ownedVnets.Add($hubVnetId) }

    # 3. External dependency refusal gate: Peerings (Connected vs Disconnected) + Private DNS VNet links + LAW external diagnostics
    $extPeerings = [System.Collections.Generic.List[pscustomobject]]::new()
    if (-not [string]::IsNullOrWhiteSpace($hubVnetId)) {
        $pHubVnet = Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $approvedSubs @fedArmSplat
        $peerings = @(Get-AzVirtualNetworkPeering -ResourceGroupName $pHubVnet.ResourceGroupName -VirtualNetworkName $pHubVnet.ResourceName -DefaultProfile $hubCtx -ErrorAction SilentlyContinue)
        foreach ($p in $peerings) {
            if ($null -eq $p -or -not $p.PSObject.Properties['RemoteVirtualNetwork'] -or $null -eq $p.RemoteVirtualNetwork) { continue }
            $remId = [string]$p.RemoteVirtualNetwork.Id
            if (-not [string]::IsNullOrWhiteSpace($remId) -and -not $ownedVnets.Contains($remId)) {
                $pState = if ($p.PSObject.Properties['PeeringState']) { [string]$p.PeeringState } else { 'Unknown' }
                $stateMeaning = if ($pState -ieq 'Connected') {
                    'Connected (active external spoke traffic — tear down attached AVD stamp first)'
                } elseif ($pState -ieq 'Disconnected') {
                    'Disconnected (stale orphaned Hub-side peering from a previously deleted spoke)'
                } else {
                    $pState
                }
                $extPeerings.Add([pscustomobject]@{
                    PeeringId      = [string]$p.Id
                    Name           = [string]$p.Name
                    RemoteVnetId   = $remId
                    PeeringState   = $pState
                    StateDiagnosis = $stateMeaning
                })
            }
        }
    }

    $extDnsLinks = [System.Collections.Generic.List[pscustomobject]]::new()
    if ($hub.Contains('privateDnsZoneResourceIds') -and $hub['privateDnsZoneResourceIds'] -is [System.Collections.IDictionary]) {
        foreach ($zk in $hub['privateDnsZoneResourceIds'].Keys) {
            $zId = [string]$hub['privateDnsZoneResourceIds'][$zk]
            if ($zId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/privateDnsZones/([^/]+)\z') {
                $zCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                $links = @(Get-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $Matches[2] -ZoneName $Matches[3] -DefaultProfile $zCtx -ErrorAction SilentlyContinue)
                foreach ($lnk in $links) {
                    if ($null -eq $lnk) { continue }
                    $lnkVnet = if ($lnk.PSObject.Properties['VirtualNetworkId']) { [string]$lnk.VirtualNetworkId } elseif ($lnk.PSObject.Properties['VirtualNetwork'] -and $null -ne $lnk.VirtualNetwork) { [string]$lnk.VirtualNetwork.Id } else { '' }
                    if (-not [string]::IsNullOrWhiteSpace($lnkVnet) -and -not $ownedVnets.Contains($lnkVnet)) {
                        $extDnsLinks.Add([pscustomobject]@{ Zone = $Matches[3]; LinkName = [string]$lnk.Name; VnetId = $lnkVnet })
                    }
                }
            }
        }
    }

    $extLawConsumers = [System.Collections.Generic.List[string]]::new()
    $lawId = if ($hub.Contains('logAnalyticsWorkspaceResourceId')) { [string]$hub['logAnalyticsWorkspaceResourceId'] } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($lawId)) {
        $opsCtx = Get-MlzContextForSubscription -SubscriptionId $subs.Operations -PinnedContexts $PinnedContexts
        $diagResp = Invoke-AzRestMethod -Method GET -Path "${lawId}/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview" -DefaultProfile $opsCtx -ErrorAction SilentlyContinue
        if ($null -ne $diagResp -and $diagResp.StatusCode -ge 200 -and $diagResp.StatusCode -lt 300 -and -not [string]::IsNullOrWhiteSpace([string]$diagResp.Content)) {
            $diagJson = Read-DeployJsonSafe -RawText ([string]$diagResp.Content)
            if ($diagJson -is [System.Collections.IDictionary] -and $diagJson.Contains('externalConsumerResourceIds')) {
                foreach ($ec in @($diagJson['externalConsumerResourceIds'])) {
                    if (-not $ownedResourceIds.Contains([string]$ec)) { $extLawConsumers.Add([string]$ec) }
                }
            }
        }
    }

    $plan = [ordered]@{
        mode                     = if ($Execute) { 'Execute' } else { 'DryRun' }
        steps                    = $script:MissionLzTeardownSteps
        ownedResourceCount       = $ownedResourceIds.Count
        ownedResourceGroups      = @($ownedRgs)
        externalPeerings         = [object[]]$extPeerings.ToArray()
        externalDnsLinks         = [object[]]$extDnsLinks.ToArray()
        externalLawConsumers     = [object[]]$extLawConsumers.ToArray()
        softDeletedKeyVaults     = @()
        executedSteps            = @()
    }

    # Dry-run exits cleanly without mutating
    if (-not $Execute) {
        return [pscustomobject]@{
            ExitCode = 0
            DryRun   = $true
            Plan     = $plan
        }
    }

    # 4. Execute-only safety gates: isLab, multi-sub Test-IsLabSubscription, DiscardLastCopy, external dependency gate
    if ($cfg['isLab'] -ne $true) {
        throw 'Teardown -Execute refused: resolvedConfig.isLab is false (production Hub teardown is blocked).'
    }
    if (-not $DiscardLastCopy) {
        throw 'Teardown -Execute refused: -DiscardLastCopy is required before deleting logs, Flow Logs, and diagnostic storage.'
    }
    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        $labCheck = Test-IsLabSubscription -SubscriptionId $subId -PinnedContext $sCtx -LabSubscriptionsPath $LabSubscriptionsPath -Unattended:$Unattended
        $labVerified = if ($labCheck -is [bool]) {
            $labCheck
        }
        elseif ($null -ne $labCheck -and $labCheck.PSObject.Properties['Verified']) {
            [bool]$labCheck.Verified
        }
        else {
            $false
        }
        if (-not $labVerified) {
            throw "Teardown -Execute refused: subscription '$subId' failed out-of-band Test-IsLabSubscription check."
        }
    }

    if ($extDnsLinks.Count -gt 0) {
        $desc = ($extDnsLinks | ForEach-Object { "$($_.Zone)/$($_.LinkName) -> $($_.VnetId)" }) -join '; '
        throw "Teardown refused: external Private DNS VNet links remain attached to MLZ zones ($desc). Tear down attached workload stamps first."
    }
    if ($extLawConsumers.Count -gt 0) {
        throw "Teardown refused: external diagnostic consumers remain attached to MLZ Operations Log Analytics Workspace ($($extLawConsumers -join '; '))."
    }
    if ($extPeerings.Count -gt 0) {
        $pSummary = ($extPeerings | ForEach-Object { "$($_.Name) [$($_.StateDiagnosis)] -> $($_.RemoteVnetId)" }) -join '; '
        if (-not $ForceRemoveExternalPeerings) {
            throw "Teardown refused: external Hub VNet peering(s) detected: $pSummary. Tear down attached AVD stamps first (or re-run interactively with -ForceRemoveExternalPeerings and explicit -ConfirmedExternalPeeringIds)."
        }
        if ($Unattended) {
            throw '-ForceRemoveExternalPeerings is interactive-only and cannot be used with -Unattended.'
        }
        $confirmedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($cid in @($ConfirmedExternalPeeringIds)) {
            if (-not [string]::IsNullOrWhiteSpace($cid)) { [void]$confirmedSet.Add($cid.Trim()) }
        }
        foreach ($ep in $extPeerings) {
            if (-not $confirmedSet.Contains($ep.PeeringId)) {
                throw "Teardown refused: external peering '$($ep.PeeringId)' ($($ep.PeeringState)) is missing from explicit -ConfirmedExternalPeeringIds list."
            }
        }
        $ack = & $doPrompt "External Hub peerings detected ($pSummary). Type 'REMOVE EXTERNAL HUB PEERINGS' to forcibly remove them"
        if ($ack -cne 'REMOVE EXTERNAL HUB PEERINGS') {
            throw "External peering removal aborted: confirmation did not match 'REMOVE EXTERNAL HUB PEERINGS'."
        }
        foreach ($ep in $extPeerings) {
            $pHubVnet = Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $approvedSubs @fedArmSplat
            [void](Remove-AzVirtualNetworkPeering -ResourceGroupName $pHubVnet.ResourceGroupName -VirtualNetworkName $pHubVnet.ResourceName -Name $ep.Name -Force -DefaultProfile $hubCtx -ErrorAction Stop)
        }
    }

    if (-not $cpData.Contains('completedTeardownSteps') -or $null -eq $cpData['completedTeardownSteps']) {
        $cpData['completedTeardownSteps'] = @()
    }
    $doneSteps = [System.Collections.Generic.List[string]]::new()
    foreach ($ds in @($cpData['completedTeardownSteps'])) { $doneSteps.Add([string]$ds) }
    $recordStep = {
        param([string]$StepId)
        if (-not $doneSteps.Contains($StepId)) { $doneSteps.Add($StepId) }
        $cpData['completedTeardownSteps'] = @($doneSteps.ToArray())
        [void](Save-MissionLzCheckpoint -CheckpointPath $cpFull -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory)
    }

    $ownedResList = @($ownedResourceIds)
    $softDeletedKvs = [System.Collections.Generic.List[object]]::new()
    $subUniqueSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($us in $subs.Unique) { [void]$subUniqueSet.Add($us) }

    # Step M.1: Locks, owned Policy Assignments, and owned/configured Defender pricing reset (fail closed)
    if (-not $doneSteps.Contains('M.1')) {
        $m1Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rg in $ownedRgs) {
            foreach ($subId in $subs.Unique) {
                $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
                try {
                    if (-not (& $isRgOwnedInSub $subId $rg $sCtx)) { continue }
                    $locks = @(Get-AzResourceLock -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -imatch $notFoundRx) { continue }
                    $m1Failures.Add("Get-AzResourceLock ($rg/$subId): $($_.Exception.Message)")
                    continue
                }
                foreach ($lk in $locks) {
                    if ($null -ne $lk -and -not [string]::IsNullOrWhiteSpace([string]$lk.LockId)) {
                        try {
                            [void](Remove-AzResourceLock -LockId ([string]$lk.LockId) -Force -DefaultProfile $sCtx -ErrorAction Stop)
                        }
                        catch {
                            if ($_.Exception.Message -notmatch $notFoundRx) {
                                $m1Failures.Add("Remove-AzResourceLock ($($lk.LockId)): $($_.Exception.Message)")
                            }
                        }
                    }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -imatch '/providers/Microsoft\.Authorization/policyAssignments/') {
                if ($rid -match '\A/subscriptions/([^/]+)/') {
                    $pCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                    try {
                        [void](Remove-AzPolicyAssignment -Id $rid -DefaultProfile $pCtx -ErrorAction Stop)
                    }
                    catch {
                        if ($_.Exception.Message -notmatch $notFoundRx) {
                            $m1Failures.Add("Remove-AzPolicyAssignment ($rid): $($_.Exception.Message)")
                        }
                    }
                }
            }
        }

        # Reset ONLY run-owned Microsoft.Security/pricings/<plan> + configured deployDefenderPlans (else VirtualMachines when deployDefender=true)
        $defenderPlansBySub = @{}
        $addDefenderPlan = {
            param([string]$TargetSub, [string]$PlanName)
            if ([string]::IsNullOrWhiteSpace($TargetSub) -or [string]::IsNullOrWhiteSpace($PlanName)) { return }
            $subKey = $TargetSub.Trim().ToLowerInvariant()
            if (-not $defenderPlansBySub.ContainsKey($subKey)) {
                $defenderPlansBySub[$subKey] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            }
            [void]$defenderPlansBySub[$subKey].Add($PlanName.Trim())
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/providers/Microsoft\.Security/pricings/([^/]+)\z') {
                if ($subUniqueSet.Contains($Matches[1])) {
                    & $addDefenderPlan $Matches[1] $Matches[2]
                }
            }
        }
        if ($cfg.Contains('deployDefender') -and $cfg['deployDefender'] -eq $true) {
            $cfgPlans = if ($cfg.Contains('deployDefenderPlans') -and $null -ne $cfg['deployDefenderPlans'] -and @($cfg['deployDefenderPlans']).Count -gt 0) {
                @($cfg['deployDefenderPlans'] | ForEach-Object { [string]$_ })
            } else { @('VirtualMachines') }
            foreach ($subId in $subs.Unique) {
                foreach ($planName in $cfgPlans) { & $addDefenderPlan $subId $planName }
            }
        }
        $freePayload = (@{ properties = @{ pricingTier = 'Free' } } | ConvertTo-Json -Compress)
        foreach ($subKey in $defenderPlansBySub.Keys) {
            $sCtx = Get-MlzContextForSubscription -SubscriptionId $subKey -PinnedContexts $PinnedContexts
            foreach ($planName in $defenderPlansBySub[$subKey]) {
                try {
                    $defResp = Invoke-AzRestMethod -Method PUT -Path "/subscriptions/$subKey/providers/Microsoft.Security/pricings/${planName}?api-version=2024-01-01" -Payload $freePayload -DefaultProfile $sCtx -ErrorAction Stop
                    if ($null -ne $defResp -and $defResp.PSObject.Properties['StatusCode'] -and [int]$defResp.StatusCode -ge 400 -and [int]$defResp.StatusCode -ne 404) {
                        $m1Failures.Add("Defender reset ($subKey/$planName): HTTP $([int]$defResp.StatusCode)")
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) {
                        $m1Failures.Add("Defender reset ($subKey/$planName): $($_.Exception.Message)")
                    }
                }
            }
        }
        if ($m1Failures.Count -gt 0) {
            throw "Teardown step M.1 failed ($($m1Failures.Count) error(s)); M.1 NOT marked complete so retry will re-run it: $($m1Failures -join '; ')"
        }
        & $recordStep 'M.1'
    }

    # Step M.2: VPN GW add-on + NAT GW detach BEFORE delete + PIP Prefix (fail closed)
    if (-not $doneSteps.Contains('M.2')) {
        $m2Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/connections/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzVirtualNetworkGatewayConnection -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Remove-AzVirtualNetworkGatewayConnection ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/localNetworkGateways/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzLocalNetworkGateway -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Remove-AzLocalNetworkGateway ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/virtualNetworkGateways/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    $dsResp = Invoke-AzRestMethod -Method DELETE -Path "${rid}/providers/Microsoft.Insights/diagnosticSettings/default?api-version=2021-05-01-preview" -DefaultProfile $cCtx -ErrorAction Stop
                    if ($null -ne $dsResp -and $dsResp.PSObject.Properties['StatusCode'] -and [int]$dsResp.StatusCode -ge 400 -and [int]$dsResp.StatusCode -ne 404) {
                        $m2Failures.Add("Delete VGW diagnosticSettings ($rid): HTTP $([int]$dsResp.StatusCode)")
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Delete VGW diagnosticSettings ($rid): $($_.Exception.Message)") }
                }
                try {
                    [void](Remove-AzVirtualNetworkGateway -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Remove-AzVirtualNetworkGateway ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/routeTables/([^/]+)\z' -and $Matches[3] -imatch 'vgw') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzRouteTable -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Remove-AzRouteTable ($rid): $($_.Exception.Message)") }
                }
            }
        }

        # NAT Gateway MUST be detached from AzureFirewallSubnet BEFORE deleting NAT Gateway or PIP Prefix
        $natGws = @($ownedResList | Where-Object { $_ -imatch '/providers/Microsoft\.Network/natGateways/' })
        if ($natGws.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($hubVnetId)) {
            $pHubVnet = Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $approvedSubs @fedArmSplat
            try {
                $vnetObj = Get-AzVirtualNetwork -ResourceGroupName $pHubVnet.ResourceGroupName -Name $pHubVnet.ResourceName -DefaultProfile $hubCtx -ErrorAction Stop
                if ($null -ne $vnetObj -and $vnetObj.PSObject.Properties['Subnets'] -and $null -ne $vnetObj.Subnets) {
                    $fwSub = @($vnetObj.Subnets | Where-Object { [string]$_.Name -ieq 'AzureFirewallSubnet' }) | Select-Object -First 1
                    if ($null -ne $fwSub -and $fwSub.PSObject.Properties['NatGateway']) {
                        $fwSub.NatGateway = $null
                        [void](Set-AzVirtualNetwork -VirtualNetwork $vnetObj -DefaultProfile $hubCtx -ErrorAction Stop)
                    }
                }
            }
            catch {
                if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Detach NAT Gateway ($hubVnetId): $($_.Exception.Message)") }
            }
        }
        foreach ($rid in $natGws) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/natGateways/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzNatGateway -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Remove-AzNatGateway ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/publicIPPrefixes/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzPublicIpPrefix -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m2Failures.Add("Remove-AzPublicIpPrefix ($rid): $($_.Exception.Message)") }
                }
            }
        }
        if ($m2Failures.Count -gt 0) {
            throw "Teardown step M.2 failed ($($m2Failures.Count) error(s)); M.2 NOT marked complete so retry will re-run it: $($m2Failures -join '; ')"
        }
        & $recordStep 'M.2'
    }

    # Step M.3: Bastion + jumpboxes + ADDS DCs + NICs + orphaned DC 128 GB disks + ALL CMK RGs (hub, jumpBoxes, domainControllers) + deploymentScripts (fail closed)
    if (-not $doneSteps.Contains('M.3')) {
        $m3Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/bastionHosts/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzBastion -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Remove-AzBastion ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rg in $ownedRgs) {
            foreach ($subId in $subs.Unique) {
                $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
                try {
                    if (-not (& $isRgOwnedInSub $subId $rg $sCtx)) { continue }
                }
                catch {
                    $m3Failures.Add("Get-AzResourceGroup ($rg/$subId): $($_.Exception.Message)")
                    continue
                }
                try {
                    $vms = @(Get-AzVM -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop)
                    foreach ($vm in $vms) {
                        if ($null -eq $vm) { continue }
                        try {
                            [void](Remove-AzVM -ResourceGroupName $rg -Name ([string]$vm.Name) -Force -DefaultProfile $sCtx -ErrorAction Stop)
                        }
                        catch {
                            if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Remove-AzVM ($rg/$($vm.Name)): $($_.Exception.Message)") }
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Get-AzVM ($rg/$subId): $($_.Exception.Message)") }
                }

                try {
                    $depScripts = @(Get-AzResource -ResourceGroupName $rg -ResourceType 'Microsoft.Resources/deploymentScripts' -DefaultProfile $sCtx -ErrorAction Stop)
                    foreach ($ds in $depScripts) {
                        if ($null -eq $ds) { continue }
                        try {
                            $dsDelResp = Invoke-AzRestMethod -Method DELETE -Path "$($ds.ResourceId)?api-version=2023-08-01" -DefaultProfile $sCtx -ErrorAction Stop
                            if ($null -ne $dsDelResp -and $dsDelResp.PSObject.Properties['StatusCode'] -and [int]$dsDelResp.StatusCode -ge 400 -and [int]$dsDelResp.StatusCode -ne 404) {
                                $m3Failures.Add("Delete deploymentScript ($($ds.ResourceId)): HTTP $([int]$dsDelResp.StatusCode)")
                            }
                        }
                        catch {
                            if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Delete deploymentScript ($($ds.ResourceId)): $($_.Exception.Message)") }
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Get-AzResource deploymentScripts ($rg/$subId): $($_.Exception.Message)") }
                }

                try {
                    $nics = @(Get-AzNetworkInterface -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop)
                    $pairKey = "$($subId.ToLowerInvariant()):$($rg.ToLowerInvariant())"
                    $isCreatedRgHere = $createdSubRgPairs.Contains($pairKey) -or ($bareCreatedRgs.Contains($rg) -and (& $isRgOwnedInSub $subId $rg $sCtx))
                    foreach ($nic in $nics) {
                        if ($null -eq $nic) { continue }
                        $nicName = [string]$nic.Name
                        $nicId = if ($nic.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$nic.Id)) {
                            [string]$nic.Id
                        } else {
                            "/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.Network/networkInterfaces/$nicName"
                        }
                        $nicRunTag = & $getMlzTagValue $nic 'avdops-lab-run'
                        $isOwnedById = $ownedResourceIds.Contains($nicId)
                        $isOwnedByTag = $isLab -and -not [string]::IsNullOrWhiteSpace($labRunId) -and ($nicRunTag -ceq $labRunId)
                        $isOwnedByCreatedRg = $isCreatedRgHere -and ([string]::IsNullOrWhiteSpace($nicRunTag) -or (-not [string]::IsNullOrWhiteSpace($labRunId) -and ($nicRunTag -ceq $labRunId)))
                        if (-not ($isOwnedById -or $isOwnedByTag -or $isOwnedByCreatedRg)) { continue }
                        try {
                            [void](Remove-AzNetworkInterface -ResourceGroupName $rg -Name $nicName -Force -DefaultProfile $sCtx -ErrorAction Stop)
                        }
                        catch {
                            if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Remove-AzNetworkInterface ($rg/$nicName): $($_.Exception.Message)") }
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Get-AzNetworkInterface ($rg/$subId): $($_.Exception.Message)") }
                }

                try {
                    $disks = @(Get-AzDisk -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop)
                    foreach ($dk in $disks) {
                        if ($null -eq $dk) { continue }
                        try {
                            [void](Remove-AzDisk -ResourceGroupName $rg -Name ([string]$dk.Name) -Force -DefaultProfile $sCtx -ErrorAction Stop)
                        }
                        catch {
                            if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Remove-AzDisk ($rg/$($dk.Name)): $($_.Exception.Message)") }
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m3Failures.Add("Get-AzDisk ($rg/$subId): $($_.Exception.Message)") }
                }
            }
        }
        if ($m3Failures.Count -gt 0) {
            throw "Teardown step M.3 failed ($($m3Failures.Count) error(s)); M.3 NOT marked complete so retry will re-run it: $($m3Failures -join '; ')"
        }
        & $recordStep 'M.3'
    }

    # Step M.4: Azure Firewall + Firewall Policy + all Firewall & VPN PIPs (fail closed)
    if (-not $doneSteps.Contains('M.4')) {
        $m4Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/azureFirewalls/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzFirewall -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m4Failures.Add("Remove-AzFirewall ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/firewallPolicies/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzFirewallPolicy -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m4Failures.Add("Remove-AzFirewallPolicy ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/publicIPAddresses/([^/]+)\z') {
                $cCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzPublicIpAddress -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $cCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m4Failures.Add("Remove-AzPublicIpAddress ($rid): $($_.Exception.Message)") }
                }
            }
        }
        if ($m4Failures.Count -gt 0) {
            throw "Teardown step M.4 failed ($($m4Failures.Count) error(s)); M.4 NOT marked complete so retry will re-run it: $($m4Failures -join '; ')"
        }
        & $recordStep 'M.4'
    }

    # Step M.5: NetworkWatcherRG Flow Logs per target subscription BEFORE diag storage + AMPLS + LAW (-ForceDelete / REST fallback) (fail closed)
    if (-not $doneSteps.Contains('M.5')) {
        $m5Failures = [System.Collections.Generic.List[string]]::new()
        $deletedFlowLogIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/networkWatchers/([^/]+)/flowLogs/([^/]+)\z') {
                $fCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzNetworkWatcherFlowLog -ResourceGroupName $Matches[2] -NetworkWatcherName $Matches[3] -Name $Matches[4] -DefaultProfile $fCtx -ErrorAction Stop)
                    [void]$deletedFlowLogIds.Add($rid)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m5Failures.Add("Remove-AzNetworkWatcherFlowLog ($rid): $($_.Exception.Message)") }
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($labRunId)) {
            foreach ($subId in $subs.Unique) {
                $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
                try {
                    $nwFlows = @(Get-AzResource -ResourceGroupName 'NetworkWatcherRG' -ResourceType 'Microsoft.Network/networkWatchers/flowLogs' -DefaultProfile $sCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
                    foreach ($fl in $nwFlows) {
                        $flId = if ($fl.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$fl.ResourceId)) { [string]$fl.ResourceId } elseif ($fl.PSObject.Properties['Id']) { [string]$fl.Id } else { '' }
                        if ([string]::IsNullOrWhiteSpace($flId) -or $deletedFlowLogIds.Contains($flId)) { continue }
                        $flTag = & $getMlzTagValue $fl 'avdops-lab-run'
                        if ($flTag -ceq $labRunId -and $flId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/networkWatchers/([^/]+)/flowLogs/([^/]+)\z') {
                            try {
                                [void](Remove-AzNetworkWatcherFlowLog -ResourceGroupName $Matches[2] -NetworkWatcherName $Matches[3] -Name $Matches[4] -DefaultProfile $sCtx -ErrorAction Stop)
                                [void]$deletedFlowLogIds.Add($flId)
                            }
                            catch {
                                if ($_.Exception.Message -notmatch $notFoundRx) { $m5Failures.Add("Remove-AzNetworkWatcherFlowLog ($flId): $($_.Exception.Message)") }
                            }
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m5Failures.Add("Get-AzResource NetworkWatcherRG flowLogs ($subId): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Insights/privateLinkScopes/([^/]+)\z') {
                $aCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    $apResp = Invoke-AzRestMethod -Method DELETE -Path "${rid}?api-version=2021-07-01-preview" -DefaultProfile $aCtx -ErrorAction Stop
                    if ($null -ne $apResp -and $apResp.PSObject.Properties['StatusCode'] -and [int]$apResp.StatusCode -ge 400 -and [int]$apResp.StatusCode -ne 404) {
                        $m5Failures.Add("Delete AMPLS ($rid): HTTP $([int]$apResp.StatusCode)")
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m5Failures.Add("Delete AMPLS ($rid): $($_.Exception.Message)") }
                }
            }
        }
        $laDelCmd = Get-Command -Name 'Remove-AzOperationalInsightsWorkspace' -ErrorAction SilentlyContinue
        $hasForceDelete = ($null -ne $laDelCmd -and $laDelCmd.Parameters.ContainsKey('ForceDelete'))
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.OperationalInsights/workspaces/([^/]+)\z') {
                $lCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    if ($hasForceDelete) {
                        [void](Remove-AzOperationalInsightsWorkspace -ResourceGroupName $Matches[2] -Name $Matches[3] -ForceDelete -Force -DefaultProfile $lCtx -ErrorAction Stop)
                    }
                    else {
                        $laDelResp = Invoke-AzRestMethod -Method DELETE -Path "${rid}?api-version=2023-09-01&force=true" -DefaultProfile $lCtx -ErrorAction Stop
                        if ($null -ne $laDelResp -and $laDelResp.PSObject.Properties['StatusCode'] -and [int]$laDelResp.StatusCode -ge 400 -and [int]$laDelResp.StatusCode -ne 404) {
                            $m5Failures.Add("Delete LAW ($rid): HTTP $([int]$laDelResp.StatusCode)")
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m5Failures.Add("Remove-AzOperationalInsightsWorkspace ($rid): $($_.Exception.Message)") }
                }
            }
        }
        if ($m5Failures.Count -gt 0) {
            throw "Teardown step M.5 failed ($($m5Failures.Count) error(s)); M.5 NOT marked complete so retry will re-run it: $($m5Failures -join '; ')"
        }
        & $recordStep 'M.5'
    }

    # Step M.6: Diag Storage Accounts + Private Endpoints + Private DNS VNet links & zones (fail closed)
    if (-not $doneSteps.Contains('M.6')) {
        $m6Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/privateEndpoints/([^/]+)\z') {
                $pCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzPrivateEndpoint -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $pCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m6Failures.Add("Remove-AzPrivateEndpoint ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Storage/storageAccounts/([^/]+)\z') {
                $sCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzStorageAccount -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $sCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m6Failures.Add("Remove-AzStorageAccount ($rid): $($_.Exception.Message)") }
                }
            }
        }
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/privateDnsZones/([^/]+)\z') {
                $zSub = $Matches[1]; $zRg = $Matches[2]; $zName = $Matches[3]
                $zCtx = Get-MlzContextForSubscription -SubscriptionId $zSub -PinnedContexts $PinnedContexts
                try {
                    $links = @(Get-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $zRg -ZoneName $zName -DefaultProfile $zCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -imatch $notFoundRx) { continue }
                    $m6Failures.Add("Get-AzPrivateDnsVirtualNetworkLink ($zRg/$zName): $($_.Exception.Message)")
                    continue
                }
                $linkErr = $false
                foreach ($lnk in $links) {
                    if ($null -eq $lnk) { continue }
                    try {
                        [void](Remove-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $zRg -ZoneName $zName -Name ([string]$lnk.Name) -DefaultProfile $zCtx -ErrorAction Stop)
                    }
                    catch {
                        if ($_.Exception.Message -notmatch $notFoundRx) {
                            $m6Failures.Add("Remove-AzPrivateDnsVirtualNetworkLink ($zName/$($lnk.Name)): $($_.Exception.Message)")
                            $linkErr = $true
                        }
                    }
                }
                if ($linkErr) { continue }
                try {
                    [void](Remove-AzPrivateDnsZone -ResourceGroupName $zRg -Name $zName -DefaultProfile $zCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m6Failures.Add("Remove-AzPrivateDnsZone ($zRg/$zName): $($_.Exception.Message)") }
                }
            }
        }
        if ($m6Failures.Count -gt 0) {
            throw "Teardown step M.6 failed ($($m6Failures.Count) error(s)); M.6 NOT marked complete so retry will re-run it: $($m6Failures -join '; ')"
        }
        & $recordStep 'M.6'
    }

    # Step M.7: Key Vault soft-delete + non-fatal PurgeProtectionEnabled handling (fail closed on non-NotFound errors)
    if (-not $doneSteps.Contains('M.7')) {
        $m7Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rid in $ownedResList) {
            if ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.KeyVault/vaults/([^/]+)\z') {
                $kvSub = $Matches[1]; $kvRg = $Matches[2]; $kvName = $Matches[3]
                $kvCtx = Get-MlzContextForSubscription -SubscriptionId $kvSub -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzKeyVault -VaultName $kvName -ResourceGroupName $kvRg -Force -DefaultProfile $kvCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) {
                        $m7Failures.Add("Remove-AzKeyVault ($rid): $($_.Exception.Message)")
                        continue
                    }
                }
                $purgeState = 'purged'
                try {
                    [void](Remove-AzKeyVault -VaultName $kvName -Location ([string]$cfg['location']) -InRemovedState -Force -DefaultProfile $kvCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -imatch 'PurgeProtectionEnabled|purge protection') {
                        $purgeState = 'softDeletedPurgeProtected'
                        Write-Warning "Key Vault '$kvName' has PurgeProtectionEnabled (hardcoded by MissionLZ). Soft-deleted cleanly (USD 0 standing charge; vault name reserved for 7 days in dev/test)."
                    }
                    elseif ($_.Exception.Message -match $notFoundRx) {
                        $purgeState = 'purged'
                    }
                    else {
                        $m7Failures.Add("Purge KeyVault ($rid): $($_.Exception.Message)")
                        continue
                    }
                }
                $softDeletedKvs.Add([ordered]@{
                    vaultName         = $kvName
                    resourceGroupName = $kvRg
                    subscriptionId    = $kvSub
                    resourceId        = $rid
                    state             = $purgeState
                    standingChargeUsd = 0
                })
            }
            elseif ($rid -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.KeyVault/managedHSMs/([^/]+)\z') {
                $hsmSub = $Matches[1]; $hsmRg = $Matches[2]; $hsmName = $Matches[3]
                $hsmCtx = Get-MlzContextForSubscription -SubscriptionId $hsmSub -PinnedContexts $PinnedContexts
                try {
                    [void](Remove-AzKeyVaultManagedHsm -Name $hsmName -ResourceGroupName $hsmRg -Force -DefaultProfile $hsmCtx -ErrorAction Stop)
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) {
                        $m7Failures.Add("Remove-AzKeyVaultManagedHsm ($rid): $($_.Exception.Message)")
                    }
                }
            }
        }
        if ($m7Failures.Count -gt 0) {
            throw "Teardown step M.7 failed ($($m7Failures.Count) error(s)); M.7 NOT marked complete so retry will re-run it: $($m7Failures -join '; ')"
        }
        $cpData['keyVaultsPurgeProtected'] = @($softDeletedKvs.ToArray())
        & $recordStep 'M.7'
    }
    elseif ($cpData.Contains('keyVaultsPurgeProtected') -and $null -ne $cpData['keyVaultsPurgeProtected']) {
        foreach ($prevKv in @($cpData['keyVaultsPurgeProtected'])) {
            if ($null -ne $prevKv) { $softDeletedKvs.Add($prevKv) }
        }
    }

    # Step M.8: Role assignments + deployment-op-verified MLZ Resource Groups (fail closed)
    if (-not $doneSteps.Contains('M.8')) {
        $m8Failures = [System.Collections.Generic.List[string]]::new()
        foreach ($rid in $ownedResList) {
            if ($rid -imatch '/providers/Microsoft\.Authorization/roleAssignments/') {
                if ($rid -match '\A/subscriptions/([^/]+)/') {
                    $rCtx = Get-MlzContextForSubscription -SubscriptionId $Matches[1] -PinnedContexts $PinnedContexts
                    try {
                        [void](Remove-AzRoleAssignment -Id $rid -DefaultProfile $rCtx -ErrorAction Stop)
                    }
                    catch {
                        if ($_.Exception.Message -notmatch $notFoundRx) { $m8Failures.Add("Remove-AzRoleAssignment ($rid): $($_.Exception.Message)") }
                    }
                }
            }
        }
        foreach ($rg in $ownedRgs) {
            foreach ($subId in $subs.Unique) {
                $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
                try {
                    if (-not (& $isRgOwnedInSub $subId $rg $sCtx)) { continue }
                    $rgObj = Get-AzResourceGroup -Name $rg -DefaultProfile $sCtx -ErrorAction Stop
                    if ($null -ne $rgObj) {
                        [void](Remove-AzResourceGroup -Name $rg -Force -DefaultProfile $sCtx -ErrorAction Stop)
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) { $m8Failures.Add("Remove-AzResourceGroup ($rg/$subId): $($_.Exception.Message)") }
                }
            }
        }
        if ($m8Failures.Count -gt 0) {
            throw "Teardown step M.8 failed ($($m8Failures.Count) error(s)); M.8 NOT marked complete so retry will re-run it: $($m8Failures -join '; ')"
        }
        & $recordStep 'M.8'
    }

    # Post-M.8 cross-subscription residual sweep (0 = clean, 1 = unexpected residuals / query errors, 2 = known billing-blocked residuals)
    $unexpectedResiduals = [System.Collections.Generic.List[string]]::new()
    $unexpectedResidualSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $addUnexpected = {
        param([string]$Val)
        if (-not [string]::IsNullOrWhiteSpace($Val) -and $unexpectedResidualSet.Add($Val)) {
            $unexpectedResiduals.Add($Val)
        }
    }

    $blockedResources = [System.Collections.Generic.List[object]]::new()
    $blockedResKeySet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $addBlockedKv = {
        param([string]$ResId, [string]$KvName, [string]$SubId, [string]$Reason)
        $dedupKey = if (-not [string]::IsNullOrWhiteSpace($ResId)) { $ResId } else { "${SubId}:${KvName}" }
        if ($blockedResKeySet.Add($dedupKey)) {
            $blockedResources.Add([ordered]@{
                resourceId        = $ResId
                vaultName         = $KvName
                subscriptionId    = $SubId
                state             = 'softDeletedPurgeProtected'
                standingChargeUsd = 0
                reason            = $Reason
            })
        }
    }

    $purgeProtectedByName = @{}
    foreach ($skv in $softDeletedKvs) {
        if ($null -eq $skv) { continue }
        $sState = if ($skv -is [System.Collections.IDictionary]) { [string]$skv['state'] } elseif ($skv.PSObject.Properties['state']) { [string]$skv.state } else { '' }
        $sName = if ($skv -is [System.Collections.IDictionary]) { [string]$skv['vaultName'] } elseif ($skv.PSObject.Properties['vaultName']) { [string]$skv.vaultName } else { '' }
        $sSub = if ($skv -is [System.Collections.IDictionary]) { [string]$skv['subscriptionId'] } elseif ($skv.PSObject.Properties['subscriptionId']) { [string]$skv.subscriptionId } else { '' }
        $sRg = if ($skv -is [System.Collections.IDictionary]) { [string]$skv['resourceGroupName'] } elseif ($skv.PSObject.Properties['resourceGroupName']) { [string]$skv.resourceGroupName } else { '' }
        $sId = if ($skv -is [System.Collections.IDictionary] -and $skv.Contains('resourceId')) { [string]$skv['resourceId'] } elseif ($skv.PSObject.Properties['resourceId']) { [string]$skv.resourceId } elseif (-not [string]::IsNullOrWhiteSpace($sSub) -and -not [string]::IsNullOrWhiteSpace($sRg) -and -not [string]::IsNullOrWhiteSpace($sName)) { "/subscriptions/$sSub/resourceGroups/$sRg/providers/Microsoft.KeyVault/vaults/$sName" } else { '' }
        if ($sState -ceq 'softDeletedPurgeProtected' -and -not [string]::IsNullOrWhiteSpace($sName)) {
            $purgeProtectedByName[$sName.ToLowerInvariant()] = [pscustomobject]@{ Name = $sName; SubId = $sSub; ResourceId = $sId }
            & $addBlockedKv $sId $sName $sSub 'Key Vault soft-deleted with PurgeProtectionEnabled (0 USD standing charge)'
        }
    }

    foreach ($subId in $subs.Unique) {
        $sCtx = Get-MlzContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts

        # 1. Owned Resource Groups + avdops-lab-run tagged RGs
        foreach ($rg in $ownedRgs) {
            try {
                if (-not (& $isRgOwnedInSub $subId $rg $sCtx)) { continue }
                $remRg = Get-AzResourceGroup -Name $rg -DefaultProfile $sCtx -ErrorAction Stop
                if ($null -ne $remRg) {
                    $rgId = if ($remRg.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$remRg.ResourceId)) { [string]$remRg.ResourceId } else { "/subscriptions/$subId/resourceGroups/$rg" }
                    & $addUnexpected $rgId
                }
            }
            catch {
                if ($_.Exception.Message -notmatch $notFoundRx) {
                    & $addUnexpected "residual-query-failed:Get-AzResourceGroup:${subId}:${rg}"
                }
            }
        }
        if ($isLab -and -not [string]::IsNullOrWhiteSpace($labRunId)) {
            try {
                $taggedRgs = @(Get-AzResourceGroup -Tag @{ 'avdops-lab-run' = $labRunId } -DefaultProfile $sCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($trg in $taggedRgs) {
                    $tVal = & $getMlzTagValue $trg 'avdops-lab-run'
                    if ($null -ne $tVal -and $tVal -cne $labRunId) { continue }
                    $trgName = if ($trg.PSObject.Properties['ResourceGroupName']) { [string]$trg.ResourceGroupName } else { '' }
                    if ($trgName -ieq 'NetworkWatcherRG') { continue }
                    $trgId = if ($trg.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$trg.ResourceId)) { [string]$trg.ResourceId } else { "/subscriptions/$subId/resourceGroups/$trgName" }
                    & $addUnexpected $trgId
                }
            }
            catch {
                if ($_.Exception.Message -notmatch $notFoundRx) {
                    & $addUnexpected "residual-query-failed:Get-AzResourceGroup:${subId}"
                }
            }
        }

        # 2. CMK tier RGs & owned RGs: VMs, NICs (.Tag and .Tags), and Disks
        foreach ($rg in $ownedRgs) {
            $rgOwnedHere = $false
            try {
                $rgOwnedHere = (& $isRgOwnedInSub $subId $rg $sCtx)
            }
            catch {
                & $addUnexpected "residual-query-failed:Get-AzResourceGroup:${subId}:${rg}"
                continue
            }
            if (-not $rgOwnedHere) { continue }
            $pairKey = "$($subId.ToLowerInvariant()):$($rg.ToLowerInvariant())"
            $isCreatedRgHere = $createdSubRgPairs.Contains($pairKey) -or ($bareCreatedRgs.Contains($rg) -and $rgOwnedHere)
            foreach ($rgCheck in @(
                @{ Name = 'Get-AzVM'; Fn = { Get-AzVM -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzNetworkInterface'; Fn = { Get-AzNetworkInterface -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzDisk'; Fn = { Get-AzDisk -ResourceGroupName $rg -DefaultProfile $sCtx -ErrorAction Stop }; Prop = 'Id' }
            )) {
                try {
                    $items = @(& $rgCheck.Fn | Where-Object { $null -ne $_ })
                    foreach ($it in $items) {
                        $tagVal = & $getMlzTagValue $it 'avdops-lab-run'
                        if ($null -ne $tagVal -and -not [string]::IsNullOrWhiteSpace($labRunId) -and $tagVal -cne $labRunId) { continue }
                        $itId = if ($it.PSObject.Properties[$rgCheck.Prop] -and -not [string]::IsNullOrWhiteSpace([string]$it.($rgCheck.Prop))) { [string]$it.($rgCheck.Prop) } elseif ($it.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$it.ResourceId)) { [string]$it.ResourceId } elseif ($it.PSObject.Properties['Name']) { "/subscriptions/$subId/resourceGroups/$rg/$($rgCheck.Name)/$($it.Name)" } else { '' }
                        if ($rgCheck.Name -eq 'Get-AzNetworkInterface') {
                            $nicSweepId = if (-not [string]::IsNullOrWhiteSpace($itId)) { $itId } elseif ($it.PSObject.Properties['Name']) { "/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.Network/networkInterfaces/$($it.Name)" } else { '' }
                            $isNicOwnedById = -not [string]::IsNullOrWhiteSpace($nicSweepId) -and $ownedResourceIds.Contains($nicSweepId)
                            $isNicOwnedByTag = $isLab -and -not [string]::IsNullOrWhiteSpace($labRunId) -and ($tagVal -ceq $labRunId)
                            $isNicOwnedByCreatedRg = $isCreatedRgHere -and ([string]::IsNullOrWhiteSpace($tagVal) -or (-not [string]::IsNullOrWhiteSpace($labRunId) -and ($tagVal -ceq $labRunId)))
                            if (-not ($isNicOwnedById -or $isNicOwnedByTag -or $isNicOwnedByCreatedRg)) { continue }
                        }
                        if (-not [string]::IsNullOrWhiteSpace($itId)) {
                            & $addUnexpected $itId
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch $notFoundRx) {
                        & $addUnexpected "residual-query-failed:$($rgCheck.Name):${rg}"
                    }
                }
            }
        }

        # 3. NetworkWatcherRG flow logs owned by this run
        try {
            $remFlows = @(Get-AzResource -ResourceGroupName 'NetworkWatcherRG' -ResourceType 'Microsoft.Network/networkWatchers/flowLogs' -DefaultProfile $sCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
            foreach ($fl in $remFlows) {
                $flId = if ($fl.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$fl.ResourceId)) { [string]$fl.ResourceId } elseif ($fl.PSObject.Properties['Id']) { [string]$fl.Id } else { '' }
                if ([string]::IsNullOrWhiteSpace($flId)) { continue }
                $flTag = & $getMlzTagValue $fl 'avdops-lab-run'
                if ($ownedResourceIds.Contains($flId) -or ($isLab -and -not [string]::IsNullOrWhiteSpace($labRunId) -and $flTag -ceq $labRunId)) {
                    & $addUnexpected $flId
                }
            }
        }
        catch {
            if ($_.Exception.Message -notmatch $notFoundRx) {
                & $addUnexpected "residual-query-failed:NetworkWatcherFlowLogs:${subId}"
            }
        }

        # 4. Owned Role Assignments
        $subRaFullSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $subRaLeafSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rid in $ownedResList) {
            if ($rid -match "\A/subscriptions/$([regex]::Escape($subId))(?:/.+)?/providers/Microsoft\.Authorization/roleAssignments/([^/]+)\z") {
                [void]$subRaFullSet.Add($rid)
                [void]$subRaLeafSet.Add($Matches[1])
            }
        }
        if ($subRaFullSet.Count -gt 0) {
            try {
                $liveRas = @(Get-AzRoleAssignment -Scope "/subscriptions/$subId" -DefaultProfile $sCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($lra in $liveRas) {
                    $lraId = if ($lra.PSObject.Properties['RoleAssignmentId'] -and -not [string]::IsNullOrWhiteSpace([string]$lra.RoleAssignmentId)) { [string]$lra.RoleAssignmentId } elseif ($lra.PSObject.Properties['Id']) { [string]$lra.Id } else { '' }
                    if ([string]::IsNullOrWhiteSpace($lraId)) { continue }
                    if ($lraId -match '\A/subscriptions/') {
                        if ($subRaFullSet.Contains($lraId)) { & $addUnexpected $lraId }
                    }
                    elseif ($subRaLeafSet.Contains($lraId)) {
                        $matchedRa = @($subRaFullSet | Where-Object { $_ -match "/roleAssignments/$([regex]::Escape($lraId))\z" }) | Select-Object -First 1
                        if (-not [string]::IsNullOrWhiteSpace($matchedRa)) { & $addUnexpected $matchedRa }
                    }
                }
            }
            catch {
                & $addUnexpected "residual-query-failed:Get-AzRoleAssignment:${subId}"
            }
        }

        # 5. Recoverable soft-deleted Key Vaults
        $ownedKvNamesInSub = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rid in $ownedResList) {
            if ($rid -match "\A/subscriptions/$([regex]::Escape($subId))/resourceGroups/[^/]+/providers/Microsoft\.KeyVault/vaults/([^/]+)\z") {
                [void]$ownedKvNamesInSub.Add($Matches[1])
            }
        }
        foreach ($skv in $softDeletedKvs) {
            if ($null -eq $skv) { continue }
            $sName = if ($skv -is [System.Collections.IDictionary]) { [string]$skv['vaultName'] } elseif ($skv.PSObject.Properties['vaultName']) { [string]$skv.vaultName } else { '' }
            $sSub = if ($skv -is [System.Collections.IDictionary]) { [string]$skv['subscriptionId'] } elseif ($skv.PSObject.Properties['subscriptionId']) { [string]$skv.subscriptionId } else { '' }
            if ($sSub -ieq $subId -and -not [string]::IsNullOrWhiteSpace($sName)) { [void]$ownedKvNamesInSub.Add($sName) }
        }
        try {
            $remKvs = @(Get-AzKeyVault -InRemovedState -DefaultProfile $sCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
            foreach ($rkv in $remKvs) {
                $kvName = [string]$rkv.VaultName
                if ([string]::IsNullOrWhiteSpace($kvName) -or -not $ownedKvNamesInSub.Contains($kvName)) { continue }
                if ($purgeProtectedByName.ContainsKey($kvName.ToLowerInvariant())) {
                    $pp = $purgeProtectedByName[$kvName.ToLowerInvariant()]
                    & $addBlockedKv $pp.ResourceId $kvName $subId 'Key Vault soft-deleted with PurgeProtectionEnabled (0 USD standing charge)'
                }
                else {
                    & $addUnexpected "soft-deleted-kv:$kvName"
                }
            }
        }
        catch {
            & $addUnexpected "residual-query-failed:Get-AzKeyVault:${subId}"
        }

        # 6. Recoverable soft-deleted Managed HSMs
        $ownedHsmNamesInSub = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rid in $ownedResList) {
            if ($rid -match "\A/subscriptions/$([regex]::Escape($subId))/resourceGroups/[^/]+/providers/Microsoft\.KeyVault/managedHSMs/([^/]+)\z") {
                [void]$ownedHsmNamesInSub.Add($Matches[1])
            }
        }
        $hsmCmd = Get-Command -Name 'Get-AzKeyVaultManagedHsm' -ErrorAction SilentlyContinue
        if ($null -ne $hsmCmd -and $hsmCmd.Parameters.ContainsKey('InRemovedState')) {
            try {
                $remHsms = @(Get-AzKeyVaultManagedHsm -InRemovedState -DefaultProfile $sCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($rh in $remHsms) {
                    $hName = [string]$rh.Name
                    if (-not [string]::IsNullOrWhiteSpace($hName) -and $ownedHsmNamesInSub.Contains($hName)) {
                        & $addUnexpected "soft-deleted-hsm:$hName"
                    }
                }
            }
            catch {
                & $addUnexpected "residual-query-failed:Get-AzKeyVaultManagedHsm:${subId}"
            }
        }
        else {
            $hLoc = [string]$cfg['location']
            try {
                $restRes = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$subId/providers/Microsoft.KeyVault/locations/$hLoc/deletedManagedHSMs?api-version=2023-07-01" -DefaultProfile $sCtx -ErrorAction Stop
                if ($null -eq $restRes -or [int]$restRes.StatusCode -ne 200) {
                    $sc = if ($null -eq $restRes) { 'null' } else { [string]$restRes.StatusCode }
                    throw "ARM deletedManagedHSMs query returned HTTP $sc"
                }
                if (-not [string]::IsNullOrWhiteSpace([string]$restRes.Content)) {
                    $parsedHsm = Read-DeployJsonSafe -RawText ([string]$restRes.Content)
                    if ($parsedHsm -isnot [System.Collections.IDictionary]) {
                        throw 'Unexpected non-object JSON payload from deletedManagedHSMs.'
                    }
                    foreach ($item in @($parsedHsm['value'])) {
                        if ($null -eq $item) { continue }
                        $hName = [string]$item['name']
                        if (-not [string]::IsNullOrWhiteSpace($hName) -and $ownedHsmNamesInSub.Contains($hName)) {
                            & $addUnexpected "soft-deleted-hsm:$hName"
                        }
                    }
                }
            }
            catch {
                & $addUnexpected "residual-query-failed:deletedManagedHSMs:${subId}:${hLoc}"
            }
        }
    }

    $exitCode = if ($unexpectedResiduals.Count -gt 0) { 1 } elseif ($blockedResources.Count -gt 0) { 2 } else { 0 }

    $plan['softDeletedKeyVaults'] = [object[]]$softDeletedKvs.ToArray()
    $plan['executedSteps'] = [object[]]$doneSteps.ToArray()

    return [pscustomobject]@{
        ExitCode             = $exitCode
        DryRun               = $false
        ExecutedSteps        = [object[]]$doneSteps.ToArray()
        SoftDeletedKeyVaults = [object[]]$softDeletedKvs.ToArray()
        BlockedResources     = [object[]]$blockedResources.ToArray()
        UnexpectedResiduals  = [object[]]$unexpectedResiduals.ToArray()
        Plan                 = $plan
        CheckpointData       = $cpData
    }
}

#endregion

#region 11. CLI Dispatcher for Invoke-MissionLzDeploy.ps1

function Invoke-MissionLzCli {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Teardown', Justification = 'Parameter retained for CLI signature parity with avd-ops@544e096b.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Pause', Justification = 'Parameter retained for CLI signature parity with avd-ops@544e096b.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ResumePaused', Justification = 'Parameter retained for CLI signature parity with avd-ops@544e096b.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'val', Justification = 'Preserved verbatim from avd-ops@544e096b without behavioral changes.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ParameterSetName,
        [string]$ConfigFile,
        [string]$MissionLzPath,
        [string]$Resume,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [string[]]$ApprovedKeyVaults = @(),
        [switch]$Teardown,
        [switch]$Execute,
        [switch]$DiscardLastCopy,
        [switch]$ForceRemoveExternalPeerings,
        [string[]]$ConfirmedExternalPeeringIds = @(),
        [switch]$Unattended,
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [switch]$Log,
        [switch]$HeadlessDeviceCode,
        [switch]$UseKeyVaultLookup,
        [decimal]$ApproveEstimate = 0,
        [string]$ApproveEstimateDigest,
        [string]$GoBatchRef,
        [switch]$AllowExtendedDeadline,
        [string]$ExtendedDeadlineJustification,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [switch]$EstimateOnly,
        [switch]$PreflightOnly,
        [switch]$WhatIfOnly,
        [switch]$Pause,
        [switch]$Force,
        [string]$ForceRationale,
        [switch]$ResumePaused,
        [string]$HmacKeyDirectory,
        [string]$LabSubscriptionsPath,
        [switch]$LivePricing,
        [string]$ContractRoot,
        [switch]$DebugRequested,
        [string]$RepoRoot
    )

    if ($Log -and $DebugRequested) {
        throw 'Cannot combine -Log with -Debug.'
    }

    if ($ParameterSetName -eq 'Config' -and $EstimateOnly) {
        $cfg = Read-DeployJsonSafe -Path $ConfigFile
        $val = Test-MissionLzConfig -Config $cfg -RepoRoot $RepoRoot -ContractRoot $ContractRoot -AllowExtendedDeadline:$AllowExtendedDeadline `
            -ExtendedDeadlineJustification $ExtendedDeadlineJustification -NowUtc $NowUtc -ThrowOnError
        $est = Get-MissionLzCostEstimate -Config $cfg -LivePricing:$LivePricing -Unattended:$Unattended -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        Write-Host ($est | ConvertTo-Json -Depth 20)
        return $(if ($est['canApproveGoBatch']) { 0 } else { 2 })
    }

    $cpData = $null
    if ($ParameterSetName -in @('Resume', 'Teardown', 'Pause', 'ResumePaused')) {
        if ([string]::IsNullOrWhiteSpace($Resume)) {
            throw "Parameter set '$ParameterSetName' requires -Resume <checkpoint-path>."
        }
        $cpData = Read-DeployJsonSafe -Path $Resume
        [void](Assert-MissionLzCheckpointIntegrity -CheckpointData $cpData -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions -HmacKeyDirectory $HmacKeyDirectory)
        $cfg = $cpData['resolvedConfig']
    }
    elseif ($ParameterSetName -eq 'Config') {
        $cfg = Read-DeployJsonSafe -Path $ConfigFile
        [void](Test-MissionLzConfig -Config $cfg -RepoRoot $RepoRoot -ContractRoot $ContractRoot -AllowExtendedDeadline:$AllowExtendedDeadline `
            -ExtendedDeadlineJustification $ExtendedDeadlineJustification -NowUtc $NowUtc -ThrowOnError)
    }
    else {
        throw 'Interactive mode requires a missionlz-config.json file generated via /deploy/ (Platform LZ mode) or -ConfigFile.'
    }

    # Build pinned contexts across all unique target subscriptions
    $subs = Get-MlzTargetSubscriptions -Config $cfg
    $pinnedContexts = @{}
    $uniqueSubs = @($subs.Unique)
    $labRunIdForCtx = if ($null -ne $cpData -and $cpData.Contains('labRunId') -and -not [string]::IsNullOrWhiteSpace([string]$cpData['labRunId'])) {
        ([string]$cpData['labRunId']).Trim()
    } elseif ($cfg.Contains('labRunId') -and -not [string]::IsNullOrWhiteSpace([string]$cfg['labRunId'])) {
        ([string]$cfg['labRunId']).Trim()
    } else {
        "mlz-$([string]$cfg['identifier'])"
    }
    foreach ($subId in $uniqueSubs) {
        $ctxLabRunId = if ($uniqueSubs.Count -gt 1) { "$labRunIdForCtx-$($subId.ToLowerInvariant())" } else { $labRunIdForCtx }
        $ctx = Initialize-DeployAzContext -LabRunId $ctxLabRunId -SubscriptionId $subId -TenantId ([string]$cfg['tenantId']) -Cloud ([string]$cfg['cloud']) -HeadlessDeviceCode:$HeadlessDeviceCode
        $pinnedContexts[$subId] = $ctx
    }

    switch ($ParameterSetName) {
        'Pause' {
            $res = Invoke-MissionLzPause -CheckpointPath $Resume -PinnedContexts $pinnedContexts -TenantId $TenantId `
                -ApprovedSubscriptions $ApprovedSubscriptions -Force:$Force -ForceRationale $ForceRationale `
                -LivePricing:$LivePricing -Unattended:$Unattended -HmacKeyDirectory $HmacKeyDirectory -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            return [int]$res.ExitCode
        }
        'ResumePaused' {
            $res = Invoke-MissionLzResumePaused -CheckpointPath $Resume -PinnedContexts $pinnedContexts -TenantId $TenantId `
                -ApprovedSubscriptions $ApprovedSubscriptions -HmacKeyDirectory $HmacKeyDirectory -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            return [int]$res.ExitCode
        }
        'Teardown' {
            $res = Invoke-MissionLzTeardown -CheckpointPath $Resume -PinnedContexts $pinnedContexts -TenantId $TenantId `
                -ApprovedSubscriptions $ApprovedSubscriptions -Execute:$Execute -DiscardLastCopy:$DiscardLastCopy `
                -ForceRemoveExternalPeerings:$ForceRemoveExternalPeerings -ConfirmedExternalPeeringIds $ConfirmedExternalPeeringIds `
                -Unattended:$Unattended -HmacKeyDirectory $HmacKeyDirectory -LabSubscriptionsPath $LabSubscriptionsPath -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            $tdExit = [int]$res.ExitCode
            if ($tdExit -ne 0) {
                $redactDiag = {
                    param([string]$Text)
                    $safe = Protect-DeploySecrets -InputText $Text
                    $safe = [regex]::Replace($safe, '[\x00-\x1F\x7F-\x9F]', '')
                    $safe = [regex]::Replace($safe, '(?i)/subscriptions/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '/subscriptions/<subscription-id>')
                    $safe = [regex]::Replace($safe, '(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', '<guid>')
                    return $safe
                }
                $residualItems = @(if ($res.PSObject.Properties['UnexpectedResiduals'] -and $null -ne $res.UnexpectedResiduals) { $res.UnexpectedResiduals })
                if ($residualItems.Count -gt 0) {
                    $shownResiduals = @($residualItems | Select-Object -First 10 | ForEach-Object { & $redactDiag ([string]$_) })
                    $extraResiduals = if ($residualItems.Count -gt 10) { " (+$($residualItems.Count - 10) more)" } else { '' }
                    Write-Warning "MissionLZ teardown exited ${tdExit}: $($residualItems.Count) unexpected residual(s) found: $($shownResiduals -join ', ')${extraResiduals}"
                }
                $blockedItems = @(if ($res.PSObject.Properties['BlockedResources'] -and $null -ne $res.BlockedResources) { $res.BlockedResources })
                if ($blockedItems.Count -gt 0) {
                    $shownBlocked = @($blockedItems | Select-Object -First 10 | ForEach-Object {
                        $bId = if ($_ -is [System.Collections.IDictionary]) { [string]$_['resourceId'] } elseif ($_.PSObject.Properties['resourceId']) { [string]$_.resourceId } else { [string]$_ }
                        $bReason = if ($_ -is [System.Collections.IDictionary]) { [string]$_['reason'] } elseif ($_.PSObject.Properties['reason']) { [string]$_.reason } else { '' }
                        $bIdSafe = & $redactDiag $bId
                        if ([string]::IsNullOrWhiteSpace($bReason)) { $bIdSafe } else { "$bIdSafe ($(& $redactDiag $bReason))" }
                    })
                    $extraBlocked = if ($blockedItems.Count -gt 10) { " (+$($blockedItems.Count - 10) more)" } else { '' }
                    Write-Warning "MissionLZ teardown exited ${tdExit}: $($blockedItems.Count) blocked resource(s): $($shownBlocked -join ', ')${extraBlocked}"
                }
            }
            return $tdExit
        }
        default {
            $pf = Test-MissionLzPreflight -Config $cfg -PinnedContexts $pinnedContexts -ApprovedKeyVaults $ApprovedKeyVaults `
                -UseKeyVaultLookup:$UseKeyVaultLookup -Log:$Log -DebugRequested:$DebugRequested -Unattended:$Unattended `
                -AllowExtendedDeadline:$AllowExtendedDeadline -ExtendedDeadlineJustification $ExtendedDeadlineJustification `
                -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if (-not $pf.Passed) {
                throw "MissionLZ preflight failed:`n - $($pf.Errors -join "`n - ")"
            }
            if ($PreflightOnly) { return 0 }

            $checkout = Test-MissionLzCheckout -MissionLzPath $MissionLzPath -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            $est = Get-MissionLzCostEstimate -Config $cfg -LivePricing:$LivePricing -Unattended:$Unattended -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if (-not $est['canApproveGoBatch']) {
                throw "Cost estimate cannot approve go batch (missingMeters=$($est['missingMeters'] -join ','); isStale=$($est['isStaleSnapshot']))."
            }
            if (-not $WhatIfOnly) {
                $ceilingUsd = [decimal]$est['totalCeilingUsd']
                $estDigest = [string]$est['estimateDigest']
                if ($Unattended) {
                    if ($ApproveEstimate -le 0 -or $ApproveEstimate -gt [decimal]1000000) {
                        throw "Unattended deployment requires -ApproveEstimate (> 0 and <= 1000000)."
                    }
                    if ($ApproveEstimate -lt $ceilingUsd) {
                        throw "ApproveEstimate `$$ApproveEstimate is below totalCeilingUsd `$$ceilingUsd."
                    }
                    if ([string]::IsNullOrWhiteSpace($ApproveEstimateDigest) -or ($ApproveEstimateDigest -cne $estDigest)) {
                        throw 'Unattended deployment requires -ApproveEstimateDigest matching canonical estimateDigest.'
                    }
                    if ([string]::IsNullOrWhiteSpace($GoBatchRef) -or -not $script:MissionLzGoBatchRx.IsMatch($GoBatchRef.Trim())) {
                        throw "Unattended deployment requires -GoBatchRef matching 'go batch <id> `$<amount>[ <estimate-sha256>]'."
                    }
                    [void]($GoBatchRef.Trim() -match $script:MissionLzGoBatchRx)
                    if ([decimal]$Matches[1] -lt $ceilingUsd) {
                        throw "GoBatchRef amount `$$($Matches[1]) is below totalCeilingUsd `$$ceilingUsd."
                    }
                    if ($Matches.Count -ge 3 -and -not [string]::IsNullOrWhiteSpace($Matches[2]) -and ($Matches[2] -cne $estDigest)) {
                        throw 'GoBatchRef trailing estimate-sha256 does not match canonical estimateDigest.'
                    }
                }
                else {
                    Write-Host ("MissionLZ spend ceiling: `${0:F2} USD (priceSource={1}, digest={2})" -f $ceilingUsd, [string]$est['priceSource'], $estDigest)
                    if ($ApproveEstimate -gt 0 -and $ApproveEstimate -lt $ceilingUsd) {
                        throw "ApproveEstimate `$$ApproveEstimate is below totalCeilingUsd `$$ceilingUsd."
                    }
                    if (-not [string]::IsNullOrWhiteSpace($ApproveEstimateDigest) -and ($ApproveEstimateDigest -cne $estDigest)) {
                        throw 'ApproveEstimateDigest mismatch.'
                    }
                    $effectiveGoRef = $GoBatchRef
                    if ([string]::IsNullOrWhiteSpace($effectiveGoRef)) {
                        $effectiveGoRef = Read-Host "Enter 'go batch <id> `$<total>' (optional trailing <estimate-sha256>) to approve spend up to `$$ceilingUsd USD [digest=$estDigest]"
                    }
                    if ([string]::IsNullOrWhiteSpace($effectiveGoRef) -or -not $script:MissionLzGoBatchRx.IsMatch($effectiveGoRef.Trim())) {
                        throw "Deployment requires go batch approval matching 'go batch <id> `$<amount>[ <estimate-sha256>]'."
                    }
                    [void]($effectiveGoRef.Trim() -match $script:MissionLzGoBatchRx)
                    if ([decimal]$Matches[1] -lt $ceilingUsd) {
                        throw "GoBatchRef amount `$$($Matches[1]) is below totalCeilingUsd `$$ceilingUsd."
                    }
                    if ($Matches.Count -ge 3 -and -not [string]::IsNullOrWhiteSpace($Matches[2]) -and ($Matches[2] -cne $estDigest)) {
                        throw 'GoBatchRef trailing estimate-sha256 does not match canonical estimateDigest.'
                    }
                    $GoBatchRef = $effectiveGoRef.Trim()
                }
            }

            $outDir = Assert-SafeLocalPath -Path $OutputPath -Purpose 'MissionLzOutputPath'
            [void](New-HardenedDirectory -Path $outDir)
            $cpPath = if ($ParameterSetName -eq 'Resume') { $Resume } else { Join-Path $outDir 'missionlz-checkpoint.json' }
            $cpObj = if ($ParameterSetName -eq 'Resume') { $cpData } else {
                $initCp = [ordered]@{
                    schema                 = 'missionlz-checkpoint/v1'
                    missionLzRef           = [string]$cfg['missionLzRef']
                    cloud                  = [string]$cfg['cloud']
                    tenantId               = [string]$cfg['tenantId']
                    approvedSubscriptions  = [string[]]@($cfg['approvedSubscriptions'] | ForEach-Object { [string]$_ })
                    isLab                  = [bool]($cfg['isLab'] -eq $true)
                    startedAtUtc           = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
                    resolvedConfig         = $cfg
                    resolvedConfigDigest   = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $cfg)
                    estimateDigest         = [string]$est['estimateDigest']
                    writtenCostEstimate    = (ConvertTo-MissionLzWrittenCostEstimate -Estimate $est -Config $cfg -GoBatchRef $GoBatchRef)
                    stages                 = @()
                    ownershipManifest      = [ordered]@{
                        subscriptionIds         = [string[]]@($subs.Unique)
                        deploymentNames         = @()
                        resourceGroupIds        = @()
                        resourceIds             = @()
                        verifiedByDeploymentOps = $false
                    }
                    discoveredHubOutputs   = [ordered]@{}
                    completedTeardownSteps = @()
                }
                if ($cfg.Contains('labRunId') -and -not [string]::IsNullOrWhiteSpace([string]$cfg['labRunId'])) {
                    $initCp['labRunId'] = [string]$cfg['labRunId']
                }
                if ($cfg.Contains('teardownDeadlineUtc') -and -not [string]::IsNullOrWhiteSpace([string]$cfg['teardownDeadlineUtc'])) {
                    $initCp['teardownDeadlineUtc'] = [string]$cfg['teardownDeadlineUtc']
                }
                $initCp
            }

            $stagesToRun = [System.Collections.Generic.List[string]]::new()
            $stagesToRun.Add('mlzCore')
            if ($cfg.Contains('deployHubNatGateway') -and $cfg['deployHubNatGateway'] -eq $true) { $stagesToRun.Add('natGateway') }
            if ($cfg.Contains('deployVpnGateway') -and $cfg['deployVpnGateway'] -eq $true) { $stagesToRun.Add('vpnGateway') }

            foreach ($st in $stagesToRun) {
                $alreadyDone = $false
                if ($cpObj['stages'] -is [System.Collections.IDictionary]) {
                    $alreadyDone = ($cpObj['stages'].Contains($st) -and [string]$cpObj['stages'][$st]['status'] -eq 'succeeded')
                }
                else {
                    $alreadyDone = (@($cpObj['stages'] | Where-Object { $_ -is [System.Collections.IDictionary] -and [string]$_['stage'] -ceq $st -and [string]$_['status'] -ceq 'succeeded' }).Count -gt 0)
                }
                if ($alreadyDone) { continue }
                [void](Invoke-MissionLzStage -Stage $st -Config $cfg -CheckoutInfo $checkout -PinnedContexts $pinnedContexts `
                    -OutputPath $outDir -CheckpointPath $cpPath -CheckpointData $cpObj -HmacKeyDirectory $HmacKeyDirectory `
                    -WhatIfOnly:$WhatIfOnly -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            }

            if (-not $WhatIfOnly) {
                $cliRoSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                if ($cfg.Contains('readOnlyPlatformSubscriptions') -and $null -ne $cfg['readOnlyPlatformSubscriptions']) {
                    foreach ($ro in @($cfg['readOnlyPlatformSubscriptions'])) {
                        if (-not [string]::IsNullOrWhiteSpace([string]$ro)) { [void]$cliRoSet.Add(([string]$ro).Trim()) }
                    }
                }
                $cliWritableSubs = [string[]]@($cfg['approvedSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and -not $cliRoSet.Contains($_.Trim()) })
                [void](Export-MissionLzCafBinding -Config $cfg -CheckpointData $cpObj -OutputPath $outDir -AvdApprovedSubscriptions $cliWritableSubs -AllowInRepo:$AllowInRepo -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            }
            return 0
        }
    }
}

#endregion

Export-ModuleMember -Function @(
    'Get-MissionLzContract',
    'Get-MissionLzPrices',
    'Test-MissionLzCheckout',
    'Test-MissionLzConfig',
    'Test-MissionLzPreflight',
    'Get-MissionLzCostEstimate',
    'ConvertTo-MissionLzWrittenCostEstimate',
    'Build-MissionLzFirewallRuleCollectionGroups',
    'New-MissionLzInertParametersFile',
    'Invoke-MissionLzStage',
    'Export-MissionLzCafBinding',
    'Invoke-MissionLzPause',
    'Invoke-MissionLzResumePaused',
    'Invoke-MissionLzTeardown',
    'Invoke-MissionLzCli',
    'Save-MissionLzCheckpoint',
    'Assert-MissionLzCheckpointIntegrity',
    'Test-MlzSshPublicKey',
    'ConvertTo-MlzSanitizedRationale'
)
