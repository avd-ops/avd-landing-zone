# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0

<#
.SYNOPSIS
Deterministically compiles a validated C19 avd-intake/v2 JSON artifact (+ optional C37 CAF bindings) into a deploy-config/v1 JSON configuration.

.DESCRIPTION
Fail-closed PowerShell 7+ compiler bridging T6 deterministic interrogation (C19 avd-intake/v2) into
FederalAVD deploy-config/v2 (for hostPlacement='azure' or omitted) or Option 1 byo-deployer-handoff/v1
(for hostPlacement='azure-local', 'avd-hybrid', or 'mixed'), validated against site/deploy schemas and
deploy-contract.json.

Exit Codes & Stale-File Caller Contract (BYO Handoff):
- Exit 0: Azure deploy-config/v2 emitted, or BYO handoff emitted with -AllowByoHandoff.
- Exit 1: Validation, confinement, L3 disconnected, azure+local-smb, or OutputPath/HandoffOutputPath collision error.
- Exit 3: Default when byo-deployer-handoff/v1 is emitted without -AllowByoHandoff.
  On exit 3, -OutputPath is NEVER written and any pre-existing file at -OutputPath is left untouched;
  callers MUST ignore or remove stale -OutputPath files when exit code 3 is returned.

Dual-Compiler Ownership Boundary (M3 / Slice 2):
- ConvertFrom-AvdIntakeToDeployConfig.ps1 (PowerShell 7+, T2/T1 Cloud Shell & Deployer Bridge) owns the
  Cloud Shell adopter bridge (Check-PsHelpParity.ps1 compliant), FederalAvdDeploy.psm1 Read-DeployJsonSafe /
  Test-DeployJsonSchema / Write-AtomicHardenedFile / New-HardenedDirectory confinement, offline retail-price
  unknownCeilings resolution (Get-DeployPrices + Get-DeployCostEstimate), and -EstimateOnly compatibility
  with Invoke-FederalAvdDeploy.ps1.
- scripts/interrogation/compile_deploy_config.py (Python stdlib, T6/T2 Authoritative Design Compiler) owns
  constraints.yaml K_3/GAC feasibility gating (exists_completion + QuickXPlain MUS), T4
  avd-design-philosophy/v1 coherence gating, integrated offline CAF name-limit preview (preview_caf_names.py),
  and avd-intake/v1 + avd-intake/v2 ingestion.
- Both compilers enforce shared parity over C19 v2 readiness/cost-guard alignment, fail-closed waiver
  evaluation, C37 (avd-caf-binding/v1) org+stamp layered merge, caf-audit-retention-gate, and RFC 8785 JCS
  deploy-config/v1 output.

.PARAMETER Path
Path to the input C19 avd-intake/v2 JSON file.

.PARAMETER TenantId
Explicit Microsoft Entra tenant GUID (optional when supplied by C37 bindings).

.PARAMETER TargetSubscriptionId
Target Azure subscription GUID (must appear in ApprovedSubscriptions; optional when supplied by C37 bindings).

.PARAMETER ApprovedSubscriptions
Non-empty array of unique, valid Azure subscription GUIDs authorized for deployment (optional when supplied by C37 bindings).

.PARAMETER Location
Target Azure region name matching deploy-contract.json patterns.region and any C19 residency constraint.

.PARAMETER Identifier
Short resource naming prefix (2-16 chars, matching deploy-contract.json patterns.prefix; optional when supplied by C37 bindings).

.PARAMETER VirtualMachineNamePrefix
Session host VM naming prefix (2-16 chars, <=14 for poc/standard, <=10 for automated; optional when supplied by C37 bindings).

.PARAMETER TeardownDeadlineUtc
Mandatory future ISO-8601 UTC Z teardown/review timestamp relative to NowUtc.

.PARAMETER FederalAvdRef
Pinned 40-character hexadecimal Azure/FederalAVD commit SHA (defaults to deploy-contract.json pinnedSha40).

.PARAMETER LabRunId
Unique lab or deployment run identifier matching deploy-contract.json patterns.labRunId.

.PARAMETER OutputPath
Optional hardened file path (or existing directory) outside git working trees and OneDrive sync roots to write deploy-config.json atomically (never written when BYO handoff is emitted).

.PARAMETER HandoffOutputPath
Optional hardened file path (or existing directory) outside git working trees and OneDrive sync roots to write byo-deployer-handoff/v1 JSON atomically when hostPlacement is non-Azure.

.PARAMETER AllowByoHandoff
Explicit switch returning exit code 0 instead of 3 when a byo-deployer-handoff/v1 artifact is emitted.

.PARAMETER AllowInRepo
Explicit override permitting OutputPath (and C37 binding paths) inside a git working tree (not recommended for real runs).

.PARAMETER NowUtc
Optional deterministic UTC reference timestamp (ISO-8601 Z or DateTimeOffset) used for waiver evaluationDate and horizonDays calculation.

.PARAMETER IdentitySolution
Explicit deploy-config/v1 identitySolution override required when identityConstraints is undecided, entra-only, or hybrid-ad.

.PARAMETER PathOverride
Optional explicit FederalAVD deployment path override (poc, standard, or automated).

.PARAMETER AcknowledgeCostGuardTension
Explicit switch acknowledging non-positive or unknown interrogation.costGuardOutcome.

.PARAMETER NonLabOptIn
Explicit opt-in required when IsLab is $false; forces externalAttachEligible=$false and keyVaultEnablePurgeProtection=$true.

.PARAMETER IsLab
Indicates whether the deployment targets a disposable lab subscription (defaults to $true).

.PARAMETER VirtualMachineSize
Optional Azure VM SKU override matching deploy-contract.json patterns.vmSize.

.PARAMETER DeploymentVirtualMachineSize
Optional Azure VM SKU override for the FederalAVD deployment helper VM (mapped to deploymentVirtualMachineSize on automated pools and deploymentVmSize on standard pools; rejected on poc).

.PARAMETER SessionHostCount
Optional explicit session host count (1..500); otherwise derived deterministically from C19 sampleBand.

.PARAMETER ReuseExistingKeyVault
Indicates whether an existing Key Vault is reused (forces keyVaultEnablePurgeProtection=$true and 90-day retention).

.PARAMETER DefaultRouting
Optional networking defaultRouting mode (default, nva, or nat) when networking is deployed.

.PARAMETER NvaIpAddress
Required IPv4 address when DefaultRouting is nva.

.PARAMETER ExistingVnetResourceId
Optional existing VNet ARM resource ID validated against ApprovedSubscriptions.

.PARAMETER ExistingSubnetResourceId
Optional existing subnet ARM resource ID required when deployNetworking is false on standard or automated paths.

.PARAMETER OrgCafBindingPath
Optional path to a local-only C37 avd-caf-binding/v1 JSON file with layer='org'.

.PARAMETER CafBindingPath
Optional path to a local-only C37 avd-caf-binding/v1 JSON file with layer='stamp'.

.PARAMETER AuditRetentionDays
Optional audit log retention in days (0..4383), overriding C19.auditRetentionDays and enforcing caf-audit-retention-gate.

.PARAMETER EstimatedMonthlyIngestionGb
Optional positive monthly Log Analytics ingestion estimate in GB (required when IsLab is $false and AuditRetentionDays > 31).

.PARAMETER StrictNaming
Explicit switch promoting CAF naming and template-projection warnings to fail-closed errors.

.PARAMETER KeyManagementDisks
Optional explicit OS disk key management override (PlatformManaged, CustomerManaged, or CustomerManagedHSM).

.PARAMETER SessionHostVmApplications
Optional array of Gallery VM application assignments for automated host pools.

.PARAMETER PricesPath
Optional explicit retail prices JSON path override (skips canonical data/pricing/retail-catalog.lock.json verification when pointing to an explicit federalavd-retail-prices/v1 file such as site/deploy/retail-prices.snapshot.json).

.PARAMETER RepoRoot
Optional repository root path override for contract/schema resolution in tests.

.PARAMETER ContractRoot
Optional override root directory containing pinned contract, schema, and pricing snapshot artifacts (supports either a repo-shaped root or a flat vendored directory).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Path,

    [Parameter()]
    [string]$TenantId,

    [Parameter()]
    [string]$TargetSubscriptionId,

    [Parameter()]
    [string[]]$ApprovedSubscriptions,

    [Parameter()]
    [string]$Location,

    [Parameter()]
    [string]$Identifier,

    [Parameter()]
    [string]$VirtualMachineNamePrefix,

    [Parameter()]
    [string]$TeardownDeadlineUtc,

    [Parameter()]
    [string]$FederalAvdRef,

    [Parameter()]
    [string]$LabRunId,

    [Parameter()]
    [string]$OutputPath,

    [Parameter()]
    [string]$HandoffOutputPath,

    [Parameter()]
    [switch]$AllowByoHandoff,

    [Parameter()]
    [switch]$AllowInRepo,

    [Parameter()]
    [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,

    [Parameter()]
    [ValidateSet('ActiveDirectoryDomainServices', 'EntraDomainServices', 'EntraKerberos-Hybrid', 'EntraKerberos-CloudOnly', 'EntraId')]
    [string]$IdentitySolution,

    [Parameter()]
    [ValidateSet('poc', 'standard', 'automated')]
    [string]$PathOverride,

    [Parameter()]
    [switch]$AcknowledgeCostGuardTension,

    [Parameter()]
    [switch]$NonLabOptIn,

    [Parameter()]
    [bool]$IsLab = $true,

    [Parameter()]
    [string]$VirtualMachineSize,

    [Parameter()]
    [int]$SessionHostCount,

    [Parameter()]
    [switch]$ReuseExistingKeyVault,

    [Parameter()]
    [ValidateSet('default', 'nva', 'nat')]
    [string]$DefaultRouting,

    [Parameter()]
    [string]$NvaIpAddress,

    [Parameter()]
    [string]$ExistingVnetResourceId,

    [Parameter()]
    [string]$ExistingSubnetResourceId,

    [Parameter()]
    [string]$OrgCafBindingPath,

    [Parameter()]
    [string]$CafBindingPath,

    [Parameter()]
    [int]$AuditRetentionDays,

    [Parameter()]
    [double]$EstimatedMonthlyIngestionGb,

    [Parameter()]
    [switch]$StrictNaming,

    [Parameter()]
    [ValidateSet('PlatformManaged', 'CustomerManaged', 'CustomerManagedHSM')]
    [string]$KeyManagementDisks,

    [Parameter()]
    [object[]]$SessionHostVmApplications,

    [Parameter()]
    [string]$DeploymentVirtualMachineSize,

    [Parameter()]
    [string]$PricesPath,

    [Parameter()]
    [string]$RepoRoot,

    [Parameter()]
    [string]$ContractRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'FederalAvdDeploy.psm1'
Import-Module -Name $modulePath -Force

function Assert-NoSecureStringKeysRecursive {
    param(
        $Node,
        [string]$NodePath = '$'
    )
    $forbidden = @('virtualMachineAdminUserName', 'virtualMachineAdminPassword', 'domainJoinUserPrincipalName', 'domainJoinUserPassword')
    if ($Node -is [System.Collections.IDictionary]) {
        foreach ($k in $Node.Keys) {
            if ($forbidden -contains [string]$k) {
                throw "Rejected secureString credential key '$k' at '$NodePath.$k'."
            }
            Assert-NoSecureStringKeysRecursive -Node $Node[$k] -NodePath "$NodePath.$k"
        }
    }
    elseif ($Node -is [System.Collections.IList]) {
        for ($i = 0; $i -lt $Node.Count; $i++) {
            Assert-NoSecureStringKeysRecursive -Node $Node[$i] -NodePath "${NodePath}[$i]"
        }
    }
}

function Parse-StrictIsoDate {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    param(
        [Parameter(Mandatory)][string]$DateText,
        [Parameter(Mandatory)][string]$FieldName
    )
    $rx = [regex]::new('\A\d{4}-\d{2}-\d{2}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
    if (-not $rx.IsMatch($DateText)) {
        throw "Invalid $FieldName '$DateText': expected YYYY-MM-DD."
    }
    $parsed = [datetime]::MinValue
    $ok = [datetime]::TryParseExact(
        $DateText,
        'yyyy-MM-dd',
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal,
        [ref]$parsed
    )
    if (-not $ok) {
        throw "Invalid $FieldName '$DateText': not a valid calendar date."
    }
    return $parsed.Date
}

$script:ReservedLabTagKeys = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('avdops-lab-run', 'teardowndeadlineutc', 'avdops-lab-subscription'),
    [System.StringComparer]::OrdinalIgnoreCase
)
$script:SecretKeySubstrings = @(
    'virtualmachineadminusername', 'virtualmachineadminpassword',
    'domainjoinuserprincipalname', 'domainjoinuserpassword',
    'password', 'passwd', 'pwd', 'clientsecret', 'client_secret',
    'sastoken', 'sas_token', 'apikey', 'api_key', 'sharedaccesskey',
    'accountkey', 'instrumentationkey', 'connectionstring', 'connection_string'
)
$script:OpaqueKeyMaps = @('tags', 'customTags', 'resourceTypeCodes')
$script:SmugglingCharRx = [regex]::new('[\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]|\uDB40[\uDC00-\uDC7F]', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
$script:TagKeyDisallowedRx = [regex]::new('[<>%&\\?/]', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
$script:TagKeyAsciiRx = [regex]::new('\A[\x20-\x24\x27-\x2e\x30-\x3b=\x40-\x5b\x5d-\x7e]{1,512}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
$script:PemRx = [regex]::new('-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromMilliseconds(100))
$script:AzureConnSecretRx = [regex]::new('(?:AccountKey|SharedAccessKey|SharedAccessSignature|DefaultEndpointsProtocol|InstrumentationKey)\s*=', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromMilliseconds(100))
$script:AuthHeaderRx = [regex]::new('\bAuthorization\s*:\s*\S+', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromMilliseconds(100))
$script:JwtRx = [regex]::new('\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]*)?', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
$script:SasSigRx = [regex]::new('(?:^|[?&;\s])sig(?:=|%3D)[A-Za-z0-9%+/=_-]{4,}', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromMilliseconds(100))
$script:ProviderTokenRx = [regex]::new('\b(?:AKIA[0-9A-Z]{16}|(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{10,}|github_pat_[A-Za-z0-9_]{10,}|glpat-[A-Za-z0-9_-]{10,}|sk-[A-Za-z0-9_-]{16,}|xoxb-[A-Za-z0-9-]{10,})\b', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
$script:HexSecretRx = [regex]::new('\b[0-9a-fA-F]{64,}\b', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
$script:Base64CandidateRx = [regex]::new('(?<![A-Za-z0-9/_.-])[A-Za-z0-9+/]{40,}={0,2}(?![A-Za-z0-9/_.-])', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))

function Test-LooksLikeSecretValue {
    param([string]$Val)
    if ($script:PemRx.IsMatch($Val)) { return $true }
    if ($script:AzureConnSecretRx.IsMatch($Val)) { return $true }
    if ($script:AuthHeaderRx.IsMatch($Val)) { return $true }
    if ($script:JwtRx.IsMatch($Val)) { return $true }
    if ($script:SasSigRx.IsMatch($Val)) { return $true }
    if ($script:ProviderTokenRx.IsMatch($Val)) { return $true }
    if ($script:HexSecretRx.IsMatch($Val)) { return $true }
    foreach ($m in $script:Base64CandidateRx.Matches($Val)) {
        $tok = $m.Value
        if ($tok -cmatch '[A-Z]' -and $tok -cmatch '[a-z]' -and $tok -match '[0-9]') {
            return $true
        }
    }
    return $false
}

function Assert-NoExplicitNullsRecursive {
    param(
        $Node,
        [string]$NodePath = '$'
    )
    if ($null -eq $Node) {
        throw "E_EXPLICIT_NULL at $NodePath"
    }
    if ($Node -is [System.Collections.IDictionary]) {
        $idx = 0
        foreach ($k in $Node.Keys) {
            $childPath = if ($script:OpaqueKeyMaps -contains [string]$k) { "$NodePath[$idx]" } else { "$NodePath.$k" }
            if ($null -eq $Node[$k]) {
                throw "E_EXPLICIT_NULL at $childPath"
            }
            Assert-NoExplicitNullsRecursive -Node $Node[$k] -NodePath $childPath
            $idx++
        }
    }
    elseif ($Node -is [System.Collections.IList]) {
        for ($i = 0; $i -lt $Node.Count; $i++) {
            Assert-NoExplicitNullsRecursive -Node $Node[$i] -NodePath "${NodePath}[$i]"
        }
    }
}

function Assert-NoSecretOrSmugglingRecursive {
    param(
        $Node,
        [string]$NodePath = '$',
        [bool]$OpaqueKeys = $false
    )
    if ($Node -is [System.Collections.IDictionary]) {
        $idx = 0
        foreach ($k in $Node.Keys) {
            $ks = [string]$k
            $childPath = if ($OpaqueKeys) { "$NodePath[$idx]" } else { "$NodePath.$ks" }
            if ($script:SmugglingCharRx.IsMatch($ks)) {
                throw "E_SMUGGLING_CHAR at $childPath"
            }
            $low = $ks.ToLowerInvariant()
            foreach ($sub in $script:SecretKeySubstrings) {
                if ($low.Contains($sub)) {
                    throw "E_SECRET_KEY at $childPath"
                }
            }
            Assert-NoSecretOrSmugglingRecursive -Node $Node[$k] -NodePath $childPath -OpaqueKeys ($script:OpaqueKeyMaps -contains $ks)
            $idx++
        }
    }
    elseif ($Node -is [System.Collections.IList]) {
        for ($i = 0; $i -lt $Node.Count; $i++) {
            Assert-NoSecretOrSmugglingRecursive -Node $Node[$i] -NodePath "${NodePath}[$i]" -OpaqueKeys $false
        }
    }
    elseif ($Node -is [string]) {
        if ($script:SmugglingCharRx.IsMatch($Node)) {
            throw "E_SMUGGLING_CHAR at $NodePath"
        }
        $isC19Digest = (
            ($NodePath -ceq '$.c19.interrogation.ruleSetSha256') -or
            ($NodePath -ceq '$.c19.interrogation.designFingerprint') -or
            ($NodePath -cmatch '\A\$\.c19\.waivers\[\d+\]\.evidenceHash\z')
        )
        if ($isC19Digest -and ($Node -cmatch '\Asha256:[0-9a-f]{64}\z')) {
            return
        }
        if (Test-LooksLikeSecretValue -Val $Node) {
            throw "E_SECRET_VALUE at $NodePath"
        }
    }
}

function Assert-TagKeyRules {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Key,
        [Parameter(Mandatory)][string]$TagPath
    )
    if ([string]::IsNullOrEmpty($Key) -or $script:SmugglingCharRx.IsMatch($Key) -or $script:TagKeyDisallowedRx.IsMatch($Key) -or -not $script:TagKeyAsciiRx.IsMatch($Key)) {
        throw "E_TAG_KEY_INVALID at $TagPath"
    }
    if ($script:ReservedLabTagKeys.Contains($Key)) {
        throw "E_RESERVED_LAB_TAG at $TagPath"
    }
}

function Read-ConfinedC37File {
    param(
        [Parameter(Mandatory)][string]$BindingPath,
        [Parameter(Mandatory)]$CafSchema,
        [Parameter(Mandatory)][string]$ExpectedLayer,
        [switch]$AllowRepo
    )
    $safePath = Assert-SafeLocalPath -Path $BindingPath -Purpose "C37 ($ExpectedLayer)"
    if (Test-IsOneDrivePath -Path $safePath) {
        throw "E_CONFINEMENT_ONEDRIVE at $ExpectedLayer"
    }
    if ((Test-IsInsideGitRepo -Path $safePath) -and -not $AllowRepo) {
        throw "E_CONFINEMENT_GIT_TREE at $ExpectedLayer"
    }
    $doc = Read-DeployJsonSafe -Path $safePath
    if ($doc -isnot [System.Collections.IDictionary]) {
        throw "E_SCHEMA_TYPE at `$.$ExpectedLayer"
    }
    Assert-NoExplicitNullsRecursive -Node $doc -NodePath "`$.$ExpectedLayer"
    Assert-NoSecretOrSmugglingRecursive -Node $doc -NodePath "`$.$ExpectedLayer"
    [void](Test-DeployJsonSchema -Data $doc -Schema $CafSchema -ThrowOnError)
    if (-not $doc.Contains('layer') -or ([string]$doc['layer'] -cne $ExpectedLayer)) {
        throw "E_CAF_LAYER at `$.$ExpectedLayer.layer"
    }
    if ($doc.Contains('tagging') -and $doc['tagging'] -is [System.Collections.IDictionary]) {
        $t = $doc['tagging']
        if ($t.Contains('requiredTagKeys') -and $t['requiredTagKeys'] -is [System.Collections.IList]) {
            for ($i = 0; $i -lt $t['requiredTagKeys'].Count; $i++) {
                Assert-TagKeyRules -Key ([string]$t['requiredTagKeys'][$i]) -TagPath "`$.$ExpectedLayer.tagging.requiredTagKeys[$i]"
            }
        }
        if ($t.Contains('customTags') -and $t['customTags'] -is [System.Collections.IDictionary]) {
            $ci = 0
            foreach ($ck in $t['customTags'].Keys) {
                Assert-TagKeyRules -Key ([string]$ck) -TagPath "`$.$ExpectedLayer.tagging.customTags[$ci]"
                $ci++
            }
        }
    }
    return $doc
}

function Get-TemplateProjectionAndNamingFindings {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'RepoRootPath', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][string]$RepoRootPath
    )
    $warnings = [System.Collections.Generic.List[string]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $pathKey = [string]$Config['path']
    $naming = if ($Config.Contains('namingConvention') -and $Config['namingConvention'] -is [System.Collections.IDictionary]) { $Config['namingConvention'] } else { @{} }
    $rgOverrides = if ($Config.Contains('resourceGroupOverrides') -and $Config['resourceGroupOverrides'] -is [System.Collections.IDictionary]) { $Config['resourceGroupOverrides'] } else { @{} }
    $deployNet = [bool]$Config['deployNetworking']
    $deployShared = [bool]$Config['deploySharedServices']
    $deployFs = [bool]$Config['deployFSLogixStorage']
    $vmPrefixVal = [string]$Config['virtualMachineNamePrefix']
    $shCount = if ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 1 }

    # Dynamic NetBIOS 15-char tightening
    $digitWidth = ([string]$shCount).Length
    $basePrefixCap = if ($pathKey -ceq 'automated') { 10 } else { 14 }
    $dynPrefixCap = [math]::Min($basePrefixCap, 15 - $digitWidth)
    if ($dynPrefixCap -lt $basePrefixCap) {
        $warnings.Add("sessionHostCount=$shCount ($digitWidth digits) tightens max virtualMachineNamePrefix from $basePrefixCap to $dynPrefixCap.")
    }
    if ($vmPrefixVal.Length -gt $dynPrefixCap) {
        $errors.Add("virtualMachineNamePrefix length $($vmPrefixVal.Length) exceeds effective NetBIOS limit $dynPrefixCap.")
    }

    if ($pathKey -ceq 'poc') {
        if ($naming.Count -gt 0) {
            $warnings.Add('hostpoolPoc ignores namingConvention; preview uses FederalAVD defaults.')
        }
        if ($rgOverrides.Count -gt 0) {
            $warnings.Add('hostpoolPoc ignores resourceGroupOverrides; preview uses FederalAVD defaults.')
        }
        if ($naming.Contains('resourceTypeCodes') -and $naming['resourceTypeCodes'].Count -gt 0) {
            $warnings.Add('hostpoolPoc does not consume namingConvention.resourceTypeCodes.')
        }
        if ($naming.Contains('keyVaultNameOverride') -and -not [string]::IsNullOrWhiteSpace([string]$naming['keyVaultNameOverride'])) {
            $warnings.Add('hostpoolPoc does not consume namingConvention.keyVaultNameOverride.')
        }
    }
    else {
        if ($deployNet) {
            if ($naming.Contains('resourceTypeCodes') -and $naming['resourceTypeCodes'].Count -gt 0) {
                $warnings.Add('networking template does not consume namingConvention.resourceTypeCodes.')
            }
            if ($naming.Contains('keyVaultNameOverride') -and -not [string]::IsNullOrWhiteSpace([string]$naming['keyVaultNameOverride'])) {
                $warnings.Add('networking template does not consume namingConvention.keyVaultNameOverride.')
            }
        }
        else {
            foreach ($netRg in @('vnetResourceGroupName', 'privateDNSZonesResourceGroupName')) {
                if ($rgOverrides.Contains($netRg) -and -not [string]::IsNullOrWhiteSpace([string]$rgOverrides[$netRg])) {
                    $warnings.Add("deployNetworking=false: resourceGroupOverrides.$netRg is unused.")
                }
            }
        }

        if ($deployShared) {
            if ($naming.Contains('resourceTypeCodes') -and $naming['resourceTypeCodes'].Count -gt 0) {
                $warnings.Add('sharedServices template does not consume namingConvention.resourceTypeCodes.')
            }
        }
        else {
            foreach ($ssRg in @('consolidatedResourceGroupName', 'avdControlPlaneResourceGroupNameOverride', 'globalFeedResourceGroupNameOverride')) {
                if ($rgOverrides.Contains($ssRg) -and -not [string]::IsNullOrWhiteSpace([string]$rgOverrides[$ssRg])) {
                    $warnings.Add("deploySharedServices=false: resourceGroupOverrides.$ssRg is unused.")
                }
            }
        }

        if ($pathKey -ceq 'automated' -and $naming.Contains('resourceTypeCodes') -and $naming['resourceTypeCodes'].Count -gt 0) {
            $warnings.Add('automatedHostPool template does not consume namingConvention.resourceTypeCodes.')
        }

        if ($deployFs -and $naming.Contains('fslogixProfileStoragePrefix') -and ([string]$naming['fslogixProfileStoragePrefix']).Contains('-')) {
            $warnings.Add('fslogixProfileStoragePrefix hyphens are stripped for Azure storage account naming.')
        }
        if ($deployFs -and $naming.Contains('fslogixOfficeStoragePrefix') -and ([string]$naming['fslogixOfficeStoragePrefix']).Contains('-')) {
            $warnings.Add('fslogixOfficeStoragePrefix hyphens are stripped for Azure storage account naming.')
        }
    }

    return [pscustomobject]@{
        Warnings = @($warnings.ToArray())
        Errors   = @($errors.ToArray())
    }
}

$isCliMode = [string]::IsNullOrEmpty($MyInvocation.Line)

try {
    $effectiveRepoRoot = if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    }
    else {
        [System.IO.Path]::GetFullPath($RepoRoot)
    }

    $bundle = Get-DeployContract -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $contract = $bundle.Contract
    $limits = $contract['safeLimits']
    $nowUtcRef = $NowUtc.ToUniversalTime()
    $evaluationDateStr = $nowUtcRef.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $evaluationDate = Parse-StrictIsoDate -DateText $evaluationDateStr -FieldName 'evaluationDate'

    # Path collision check (-OutputPath vs -HandoffOutputPath) before any work or write
    if (-not [string]::IsNullOrWhiteSpace($OutputPath) -and -not [string]::IsNullOrWhiteSpace($HandoffOutputPath)) {
        $safeCmpOut = Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath'
        $safeCmpHandoff = Assert-SafeLocalPath -Path $HandoffOutputPath -Purpose 'HandoffOutputPath'
        $cmpMode = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
        if ([string]::Equals($safeCmpOut, $safeCmpHandoff, $cmpMode)) {
            throw 'OutputPath and HandoffOutputPath must not resolve to the same path.'
        }
    }

    # 1. Parse and fail-closed validate C19 avd-intake/v2 input (BEFORE BYO handoff branch)
    $c19 = Read-DeployJsonSafe -Path $Path
    if ($c19 -isnot [System.Collections.IDictionary]) {
        throw 'C19 intake file must be a JSON object.'
    }
    Assert-NoSecureStringKeysRecursive -Node $c19 -NodePath 'c19'
    Assert-NoSecretOrSmugglingRecursive -Node $c19 -NodePath '$.c19'

    if (-not $c19.Contains('schema') -or ([string]$c19['schema'] -cne 'avd-intake/v2')) {
        $actualSchema = if ($c19.Contains('schema')) { [string]$c19['schema'] } else { '<missing>' }
        throw "Unsupported C19 intake schema '$actualSchema'; expected 'avd-intake/v2'."
    }

    foreach ($reqKey in @('estate', 'answeredOn', 'residency', 'preferredRegions', 'existingHub', 'identityConstraints', 'workingHours')) {
        if (-not $c19.Contains($reqKey) -or $null -eq $c19[$reqKey]) {
            throw "C19 avd-intake/v2 missing required field '$reqKey'."
        }
    }

    $estateRx = [regex]::new('\Aest-[0-9a-z]{4,12}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
    if (-not $estateRx.IsMatch([string]$c19['estate'])) {
        throw "Invalid C19 estate pseudonym '$($c19['estate'])'."
    }
    [void](Parse-StrictIsoDate -DateText ([string]$c19['answeredOn']) -FieldName 'c19.answeredOn')

    # 2. Fail-closed readiness and costGuardOutcome gate
    if (-not $c19.Contains('interrogation') -or $c19['interrogation'] -isnot [System.Collections.IDictionary]) {
        throw 'C19 avd-intake/v2 missing required interrogation metadata block.'
    }
    $interrogation = $c19['interrogation']
    $shaPrefixedRx = [regex]::new('\Asha256:[0-9a-f]{64}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
    foreach ($fpKey in @('ruleSetSha256', 'designFingerprint')) {
        if (-not $interrogation.Contains($fpKey) -or -not $shaPrefixedRx.IsMatch([string]$interrogation[$fpKey])) {
            throw "C19 interrogation.$fpKey is missing or malformed."
        }
    }

    $intStatus = if ($interrogation.Contains('status')) { [string]$interrogation['status'] } else { '' }
    if ($intStatus -cne 'aligned') {
        throw "Refusing to compile C19 intake with interrogation.status='$intStatus' (requires 'aligned')."
    }

    $costGuardOutcome = if ($interrogation.Contains('costGuardOutcome')) { [string]$interrogation['costGuardOutcome'] } else { '' }
    if ($costGuardOutcome -ceq 'positive') {
        # Clean cost guard pass
    }
    elseif ($costGuardOutcome -in @('unknown', 'non-positive', 'tension')) {
        if (-not $AcknowledgeCostGuardTension) {
            throw "Refusing to compile C19 intake with interrogation.costGuardOutcome='$costGuardOutcome' without -AcknowledgeCostGuardTension."
        }
    }
    else {
        throw "Refusing to compile C19 intake with invalid interrogation.costGuardOutcome='$costGuardOutcome'."
    }

    # 3. Fail-closed waiver validation against evaluationDate
    if ($c19.Contains('waivers') -and $null -ne $c19['waivers']) {
        if ($c19['waivers'] -is [string] -or $c19['waivers'] -is [System.Collections.IDictionary] -or $c19['waivers'] -isnot [System.Collections.IList]) {
            throw 'C19 waivers must be a JSON array.'
        }
        $checkIdRx = [regex]::new('\A[a-z0-9][a-z0-9-]{2,60}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
        $scopeIdRx = [regex]::new('\A(?:est|sub|hp)-[0-9a-z]{4,12}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
        $ctrlClassRx = [regex]::new('\A[a-z0-9][a-z0-9-]{2,50}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
        $validRoles = @('security-architect', 'cloud-platform-lead', 'compliance-officer', 'risk-owner')
        $validReasons = @('regulatory-boundary', 'third-party-equivalent', 'product-unsupported', 'accepted-risk', 'transitional')
        $validExpiryDays = @(30, 90, 180, 365)
        $allowedWaiverKeys = @('checkId', 'scopeId', 'reasonCode', 'compensatingControlClass', 'approverRole', 'expiryDays', 'approvedOn', 'evidenceHash')

        for ($wi = 0; $wi -lt $c19['waivers'].Count; $wi++) {
            $w = $c19['waivers'][$wi]
            if ($w -isnot [System.Collections.IDictionary]) {
                throw "C19 waivers[$wi] must be a JSON object."
            }
            foreach ($wk in $w.Keys) {
                if ($allowedWaiverKeys -notcontains [string]$wk) {
                    throw "C19 waivers[$wi] contains disallowed property '$wk'."
                }
            }
            if (-not $w.Contains('checkId') -or -not $checkIdRx.IsMatch([string]$w['checkId'])) {
                throw "C19 waivers[$wi] has missing or invalid checkId."
            }
            if (-not $w.Contains('scopeId') -or -not $scopeIdRx.IsMatch([string]$w['scopeId'])) {
                throw "C19 waivers[$wi] has missing or invalid scopeId."
            }
            if (-not $w.Contains('reasonCode') -or ($validReasons -cnotcontains [string]$w['reasonCode'])) {
                throw "C19 waivers[$wi] has missing or invalid reasonCode."
            }
            if ($w.Contains('compensatingControlClass') -and $null -ne $w['compensatingControlClass']) {
                if (-not $ctrlClassRx.IsMatch([string]$w['compensatingControlClass'])) {
                    throw "C19 waivers[$wi] has invalid compensatingControlClass."
                }
            }
            if (-not $w.Contains('approverRole') -or ($validRoles -cnotcontains [string]$w['approverRole'])) {
                throw "C19 waivers[$wi] failed closed: missing or invalid approverRole."
            }
            if (-not $w.Contains('evidenceHash') -or -not $shaPrefixedRx.IsMatch([string]$w['evidenceHash'])) {
                throw "C19 waivers[$wi] failed closed: missing or malformed evidenceHash."
            }
            if (-not $w.Contains('expiryDays') -or $null -eq $w['expiryDays']) {
                throw "C19 waivers[$wi] failed closed: missing expiryDays."
            }
            $rawExp = $w['expiryDays']
            if ($rawExp -is [bool] -or $rawExp -is [string] -or ([decimal]$rawExp -ne [math]::Truncate([decimal]$rawExp))) {
                throw "C19 waivers[$wi] failed closed: expiryDays must be an integer."
            }
            $expDaysInt = [int]$rawExp
            if ($validExpiryDays -notcontains $expDaysInt) {
                throw "C19 waivers[$wi] failed closed: expiryDays '$expDaysInt' must be one of 30, 90, 180, 365."
            }
            if (-not $w.Contains('approvedOn') -or $w['approvedOn'] -isnot [string]) {
                throw "C19 waivers[$wi] failed closed: missing or malformed approvedOn."
            }
            $approvedDate = Parse-StrictIsoDate -DateText ([string]$w['approvedOn']) -FieldName "waivers[$wi].approvedOn"
            if ($approvedDate -gt $evaluationDate) {
                throw "C19 waivers[$wi] failed closed: approvedOn '$($w['approvedOn'])' is in the future relative to evaluationDate '$evaluationDateStr'."
            }
            try {
                $expiryDate = $approvedDate.AddDays($expDaysInt)
            }
            catch {
                throw "C19 waivers[$wi] failed closed: waiver expiry date overflow."
            }
            if ($expiryDate -lt $evaluationDate) {
                throw "C19 waivers[$wi] failed closed: expired on '$($expiryDate.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture))' before evaluationDate '$evaluationDateStr'."
            }
        }
    }

    # 4. Pre-branch connectivity (L3 disconnected), hostPlacement, profileStorageType, and cloud checks
    $normConnectivity = 'connected'
    if ($c19.Contains('connectivity') -and $null -ne $c19['connectivity']) {
        $connRaw = [string]$c19['connectivity']
        if ($connRaw -ceq 'disconnected') {
            throw "Unsupported C19 connectivity 'disconnected' (L3 disconnected Azure Local is unsupported-environment)."
        }
        elseif ($connRaw -ne '') {
            if ($connRaw -cnotin @('connected', 'intermittent')) {
                throw "Unsupported C19 connectivity '$connRaw' (expected 'connected' or 'intermittent')."
            }
            $normConnectivity = $connRaw
        }
    }

    $normHostPlacement = 'azure'
    if ($c19.Contains('hostPlacement') -and $null -ne $c19['hostPlacement']) {
        $hpRaw = [string]$c19['hostPlacement']
        if ($hpRaw -ne '') {
            if ($hpRaw -cnotin @('azure', 'azure-local', 'avd-hybrid', 'mixed')) {
                throw "Invalid C19 hostPlacement '$hpRaw' (expected 'azure', 'azure-local', 'avd-hybrid', 'mixed', or omitted)."
            }
            $normHostPlacement = $hpRaw
        }
    }

    $normProfileStorageType = 'azure-files'
    if ($c19.Contains('profileStorageType') -and $null -ne $c19['profileStorageType']) {
        $pstRaw = [string]$c19['profileStorageType']
        if ($pstRaw -ceq 'azureFiles') {
            $normProfileStorageType = 'azure-files'
        }
        elseif ($pstRaw -ne '') {
            if ($pstRaw -cnotin @('azure-files', 'anf', 'local-smb')) {
                throw "Unsupported C19 profileStorageType '$pstRaw' (expected 'azure-files', 'azureFiles', 'anf', or 'local-smb' on BYO)."
            }
            $normProfileStorageType = $pstRaw
        }
    }

    if ($normHostPlacement -ceq 'azure' -and $normProfileStorageType -ceq 'local-smb') {
        throw "Unsupported C19 profileStorageType 'local-smb' with hostPlacement='azure' (expected 'azure-files', 'azureFiles', or 'anf')."
    }

    $isolationClass = if ($c19.Contains('isolationClass') -and $null -ne $c19['isolationClass']) { [string]$c19['isolationClass'] } else { 'standard' }
    if ($isolationClass -ceq 'sovereign-enclave') {
        throw "Unsupported C19 isolationClass 'sovereign-enclave'."
    }

    $cloud = if ($c19.Contains('cloud') -and -not [string]::IsNullOrWhiteSpace([string]$c19['cloud'])) {
        [string]$c19['cloud']
    }
    elseif ($isolationClass -ceq 'sovereign-usgov') {
        'usgov'
    }
    else {
        'commercial'
    }
    if ($cloud -cnotin @('commercial', 'usgov')) {
        throw "Unsupported C19 cloud '$cloud'."
    }
    if ($cloud -ceq 'commercial' -and $isolationClass -ceq 'sovereign-usgov') {
        throw "Contradiction: C19 cloud='commercial' cannot combine with isolationClass='sovereign-usgov'."
    }

    # 5. BYO-Deployer Handoff branch (Option 1: never writes -OutputPath; exits 3 by default or 0 with -AllowByoHandoff)
    if ($normHostPlacement -in @('azure-local', 'avd-hybrid', 'mixed')) {
        $handoff = ConvertTo-ByoDeployerHandoff -C19 $c19 -HostPlacement $normHostPlacement -ProfileStorageType $normProfileStorageType -Cloud $cloud -Connectivity $normConnectivity -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
        $jsonHandoff = [System.Text.Json.JsonSerializer]::Serialize(
            $handoff,
            [object],
            [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true }
        )
        if (-not [string]::IsNullOrWhiteSpace($HandoffOutputPath)) {
            $safeHandoffOut = Assert-SafeLocalPath -Path $HandoffOutputPath -Purpose 'HandoffOutputPath'
            if ((Test-IsInsideGitRepo -Path $safeHandoffOut) -and -not $AllowInRepo) {
                throw "Refusing -HandoffOutputPath inside a git working tree ('$safeHandoffOut') without -AllowInRepo."
            }
            if (Test-IsOneDrivePath -Path $safeHandoffOut) {
                throw "Refusing OneDrive-synced -HandoffOutputPath '$safeHandoffOut'."
            }
            $targetHandoffFile = if (Test-Path -LiteralPath $safeHandoffOut -PathType Container) {
                Join-Path $safeHandoffOut 'byo-deployer-handoff.json'
            }
            else {
                $safeHandoffOut
            }
            $parentHandoffDir = [System.IO.Path]::GetDirectoryName($targetHandoffFile)
            [void](Write-AtomicHardenedFile -Path $targetHandoffFile -Content ($jsonHandoff + "`n") -BaseDirectory $parentHandoffDir)
        }
        [Console]::Error.WriteLine('NOTICE: Emitted byo-deployer-handoff/v1 (Option 1 BYO-Deployer Only); -OutputPath was not written (callers must ignore or remove any pre-existing -OutputPath file).')
        if ($isCliMode) {
            if ([string]::IsNullOrWhiteSpace($HandoffOutputPath)) {
                [Console]::Out.WriteLine($jsonHandoff)
            }
        }
        else {
            $handoff
        }
        if ($AllowByoHandoff) {
            exit 0
        }
        exit 3
    }

    # 6. Azure IaaS deploy-config/v2 path: require Location, TeardownDeadlineUtc, LabRunId and resolve C37 bindings
    if ([string]::IsNullOrWhiteSpace($Location)) {
        throw 'Location is required for deploy-config/v2.'
    }
    if ([string]::IsNullOrWhiteSpace($TeardownDeadlineUtc)) {
        throw 'TeardownDeadlineUtc is required for deploy-config/v2.'
    }
    if ([string]::IsNullOrWhiteSpace($LabRunId)) {
        throw 'LabRunId is required for deploy-config/v2.'
    }

    # Optional C37 layered bindings ingestion & validation
    $cafSchemaPath = Join-Path $bundle.DeployDir 'caf-binding.schema.json'
    $hasContractsDeploy = (-not (Test-Path -LiteralPath (Join-Path $effectiveRepoRoot 'site/deploy') -PathType Container)) -and (Test-Path -LiteralPath (Join-Path $effectiveRepoRoot 'contracts/deploy') -PathType Container)
    if (-not [string]::IsNullOrWhiteSpace($ContractRoot) -or $hasContractsDeploy) {
        $safeCafSchema = Assert-SafeLocalPath -Path $cafSchemaPath -Purpose 'CafBindingSchema'
        if (-not (Test-Path -LiteralPath $safeCafSchema -PathType Leaf)) {
            $ctxLabel = if (-not [string]::IsNullOrWhiteSpace($ContractRoot)) { " for -ContractRoot '$ContractRoot'" } else { '' }
            throw "Missing required caf-binding.schema.json at '$safeCafSchema'$ctxLabel."
        }
        $cafItem = Get-Item -LiteralPath $safeCafSchema -Force
        if ($cafItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink/reparse point caf-binding.schema.json: '$safeCafSchema'."
        }
    }
    $orgDoc = $null
    $stampDoc = $null
    if (-not [string]::IsNullOrWhiteSpace($OrgCafBindingPath) -or -not [string]::IsNullOrWhiteSpace($CafBindingPath)) {
        $cafSchema = Read-DeployJsonSafe -Path $cafSchemaPath
        if (-not [string]::IsNullOrWhiteSpace($OrgCafBindingPath)) {
            $orgDoc = Read-ConfinedC37File -BindingPath $OrgCafBindingPath -CafSchema $cafSchema -ExpectedLayer 'org' -AllowRepo:$AllowInRepo
        }
        if (-not [string]::IsNullOrWhiteSpace($CafBindingPath)) {
            $stampDoc = Read-ConfinedC37File -BindingPath $CafBindingPath -CafSchema $cafSchema -ExpectedLayer 'stamp' -AllowRepo:$AllowInRepo
        }
    }

    # Validate caller-supplied deployment bindings + C37 cross-layer resolution
    $guidRx = Get-DeployContractRegex -Name 'guid' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $sha40Rx = Get-DeployContractRegex -Name 'sha40' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $labRunRx = Get-DeployContractRegex -Name 'labRunId' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $prefixRx = Get-DeployContractRegex -Name 'prefix' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $regionRx = Get-DeployContractRegex -Name 'region' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $vmSizeRx = Get-DeployContractRegex -Name 'vmSize' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
    $ipv4Rx = Get-DeployContractRegex -Name 'ipv4' -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot

    $orgTenant = if ($null -ne $orgDoc -and $orgDoc.Contains('tenantId')) { [string]$orgDoc['tenantId'] } else { $null }
    $stampTenant = if ($null -ne $stampDoc -and $stampDoc.Contains('tenantId')) { [string]$stampDoc['tenantId'] } else { $null }
    if (-not [string]::IsNullOrWhiteSpace($orgTenant) -and -not [string]::IsNullOrWhiteSpace($stampTenant) -and ($orgTenant -ine $stampTenant)) {
        throw 'E_CAF_TENANT_CONFLICT at $.stamp.tenantId'
    }
    $c37Tenant = if (-not [string]::IsNullOrWhiteSpace($stampTenant)) { $stampTenant } else { $orgTenant }
    $hasCliTenant = $PSBoundParameters.ContainsKey('TenantId') -and -not [string]::IsNullOrWhiteSpace($TenantId)
    if ($hasCliTenant -and -not [string]::IsNullOrWhiteSpace($c37Tenant) -and ($TenantId -ine $c37Tenant)) {
        throw 'E_CLI_C37_CONFLICT at $.tenantId'
    }
    $resolvedTenantRaw = if ($hasCliTenant) { $TenantId } else { $c37Tenant }
    if ([string]::IsNullOrWhiteSpace($resolvedTenantRaw) -or -not $guidRx.IsMatch($resolvedTenantRaw)) {
        throw "Invalid TenantId '$resolvedTenantRaw': expected GUID."
    }
    $normTenantId = $resolvedTenantRaw.ToLowerInvariant()

    $orgApproved = if ($null -ne $orgDoc -and $orgDoc.Contains('approvedSubscriptions')) { @($orgDoc['approvedSubscriptions'] | ForEach-Object { [string]$_ }) } else { $null }
    $stampApproved = if ($null -ne $stampDoc -and $stampDoc.Contains('approvedSubscriptions')) { @($stampDoc['approvedSubscriptions'] | ForEach-Object { [string]$_ }) } else { $null }
    $c37Approved = $null
    if ($null -ne $orgApproved -and $null -ne $stampApproved) {
        $orgSubSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($s in @($orgApproved)) { [void]$orgSubSet.Add($s) }
        foreach ($s in @($stampApproved)) {
            if (-not $orgSubSet.Contains($s)) {
                throw 'E_CAF_SUB_ALLOWLIST at $.stamp.approvedSubscriptions'
            }
        }
        $c37Approved = @($stampApproved)
    }
    elseif ($null -ne $stampApproved) {
        $c37Approved = @($stampApproved)
    }
    elseif ($null -ne $orgApproved) {
        $c37Approved = @($orgApproved)
    }

    $hasCliSubs = $PSBoundParameters.ContainsKey('ApprovedSubscriptions') -and $null -ne $ApprovedSubscriptions -and @($ApprovedSubscriptions).Count -gt 0
    if ($hasCliSubs -and $null -ne $c37Approved) {
        $cliSubSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($s in @($ApprovedSubscriptions)) { [void]$cliSubSet.Add([string]$s) }
        $c37SubSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($s in @($c37Approved)) { [void]$c37SubSet.Add([string]$s) }
        if (-not $cliSubSet.SetEquals($c37SubSet)) {
            throw 'E_CLI_C37_CONFLICT at $.approvedSubscriptions'
        }
    }
    $resolvedApprovedList = @(if ($hasCliSubs) { @($ApprovedSubscriptions) } elseif ($null -ne $c37Approved) { @($c37Approved) } else { @() })
    if ($resolvedApprovedList.Count -eq 0) {
        throw 'ApprovedSubscriptions must contain at least one valid subscription GUID.'
    }
    $seenSubs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $normApprovedSubs = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $resolvedApprovedList.Count; $i++) {
        $subItem = $resolvedApprovedList[$i]
        if ([string]::IsNullOrWhiteSpace($subItem)) {
            throw "ApprovedSubscriptions[$i] cannot be empty or whitespace."
        }
        if (-not $guidRx.IsMatch($subItem)) {
            throw "ApprovedSubscriptions[$i] ('$subItem') is not a valid GUID."
        }
        $subLower = $subItem.ToLowerInvariant()
        if (-not $seenSubs.Add($subLower)) {
            throw "Duplicate subscription GUID '$subLower' in ApprovedSubscriptions is not allowed."
        }
        $normApprovedSubs.Add($subLower)
    }

    $c37TargetSub = if ($null -ne $stampDoc -and $stampDoc.Contains('targetSubscriptionId')) {
        [string]$stampDoc['targetSubscriptionId']
    }
    elseif ($null -ne $orgDoc -and $orgDoc.Contains('targetSubscriptionId')) {
        [string]$orgDoc['targetSubscriptionId']
    }
    else {
        $null
    }
    $hasCliTargetSub = $PSBoundParameters.ContainsKey('TargetSubscriptionId') -and -not [string]::IsNullOrWhiteSpace($TargetSubscriptionId)
    if ($hasCliTargetSub -and -not [string]::IsNullOrWhiteSpace($c37TargetSub) -and ($TargetSubscriptionId -ine $c37TargetSub)) {
        throw 'E_CLI_C37_CONFLICT at $.targetSubscriptionId'
    }
    $resolvedTargetRaw = if ($hasCliTargetSub) { $TargetSubscriptionId } else { $c37TargetSub }
    if ([string]::IsNullOrWhiteSpace($resolvedTargetRaw) -or -not $guidRx.IsMatch($resolvedTargetRaw)) {
        throw "Invalid TargetSubscriptionId '$resolvedTargetRaw': expected GUID."
    }
    $normTargetSub = $resolvedTargetRaw.ToLowerInvariant()
    if (-not $seenSubs.Contains($normTargetSub)) {
        throw "TargetSubscriptionId '$normTargetSub' must be included in ApprovedSubscriptions."
    }

    $c37Identifier = if ($null -ne $stampDoc -and $stampDoc.Contains('identifier')) {
        [string]$stampDoc['identifier']
    }
    elseif ($null -ne $orgDoc -and $orgDoc.Contains('identifier')) {
        [string]$orgDoc['identifier']
    }
    else {
        $null
    }
    $hasCliIdentifier = $PSBoundParameters.ContainsKey('Identifier') -and -not [string]::IsNullOrWhiteSpace($Identifier)
    if ($hasCliIdentifier -and -not [string]::IsNullOrWhiteSpace($c37Identifier) -and ($Identifier -cne $c37Identifier)) {
        throw 'E_CLI_C37_CONFLICT at $.identifier'
    }
    $resolvedIdentifier = if ($hasCliIdentifier) { $Identifier } else { $c37Identifier }
    if ([string]::IsNullOrWhiteSpace($resolvedIdentifier) -or -not $prefixRx.IsMatch($resolvedIdentifier)) {
        throw "Invalid Identifier '$resolvedIdentifier'."
    }

    $c37VmPrefix = if ($null -ne $stampDoc -and $stampDoc.Contains('virtualMachineNamePrefix')) {
        [string]$stampDoc['virtualMachineNamePrefix']
    }
    elseif ($null -ne $orgDoc -and $orgDoc.Contains('virtualMachineNamePrefix')) {
        [string]$orgDoc['virtualMachineNamePrefix']
    }
    else {
        $null
    }
    $hasCliVmPrefix = $PSBoundParameters.ContainsKey('VirtualMachineNamePrefix') -and -not [string]::IsNullOrWhiteSpace($VirtualMachineNamePrefix)
    if ($hasCliVmPrefix -and -not [string]::IsNullOrWhiteSpace($c37VmPrefix) -and ($VirtualMachineNamePrefix -cne $c37VmPrefix)) {
        throw 'E_CLI_C37_CONFLICT at $.virtualMachineNamePrefix'
    }
    $resolvedVmPrefix = if ($hasCliVmPrefix) { $VirtualMachineNamePrefix } else { $c37VmPrefix }
    if ([string]::IsNullOrWhiteSpace($resolvedVmPrefix) -or -not $prefixRx.IsMatch($resolvedVmPrefix)) {
        throw "Invalid VirtualMachineNamePrefix '$resolvedVmPrefix'."
    }

    $resolvedFedRef = if ($PSBoundParameters.ContainsKey('FederalAvdRef') -and -not [string]::IsNullOrWhiteSpace($FederalAvdRef)) {
        $FederalAvdRef
    }
    else {
        [string]$contract['pinnedSha40']
    }
    if (-not $sha40Rx.IsMatch($resolvedFedRef)) {
        throw "Invalid FederalAvdRef '$resolvedFedRef': expected 40-character hex commit SHA."
    }
    $normFederalAvdRef = $resolvedFedRef.ToLowerInvariant()

    if (-not $labRunRx.IsMatch($LabRunId)) {
        throw "Invalid LabRunId '$LabRunId'."
    }
    if (-not $regionRx.IsMatch($Location)) {
        throw "Invalid Location '$Location'."
    }

    $dlCheck = Test-IsoUtcTimestamp -Value $TeardownDeadlineUtc -ReferenceUtc $nowUtcRef -RequireFuture
    if (-not $dlCheck.Valid) {
        throw "Invalid TeardownDeadlineUtc: $($dlCheck.Reason)"
    }
    $deadlineUtc = $dlCheck.ParsedUtc
    $horizonDays = [int][math]::Max(1, [math]::Ceiling(($deadlineUtc - $nowUtcRef).TotalDays))
    if ($horizonDays -gt 365) {
        throw "Computed horizonDays ($horizonDays) exceeds deploy-config/v1 maximum (365 days)."
    }

    if (-not $IsLab -and -not $NonLabOptIn) {
        throw 'Non-lab configuration (-IsLab:$false) requires explicit -NonLabOptIn.'
    }

    if ($cloud -ceq 'usgov' -and $Location -notmatch '\Ausgov') {
        throw "Cloud/location contradiction: cloud='usgov' requires usgov* region, got '$Location'."
    }
    if ($cloud -ceq 'commercial' -and $Location -match '\Ausgov') {
        throw "Cloud/location contradiction: cloud='commercial' cannot target usgov region '$Location'."
    }

    $residency = $c19['residency']
if ($residency -isnot [System.Collections.IDictionary] -or -not $residency.Contains('required') -or $residency['required'] -isnot [bool]) {
    throw 'C19 residency.required must be a boolean.'
}
$resRegions = @($residency['regions'] | ForEach-Object { [string]$_ })
if ([bool]$residency['required']) {
    if ($resRegions.Count -eq 0) {
        throw 'C19 residency.required=true requires non-empty residency.regions.'
    }
    if ($resRegions -cnotcontains $Location) {
        throw "Location '$Location' is outside required C19 residency.regions [$($resRegions -join ', ')]."
    }
}

# C37 subscriptionGovernance & caf-residency-allowed-locations
$mergedGov = [ordered]@{}
if ($null -ne $orgDoc -and $orgDoc.Contains('subscriptionGovernance') -and $orgDoc['subscriptionGovernance'] -is [System.Collections.IDictionary]) {
    foreach ($gk in $orgDoc['subscriptionGovernance'].Keys) { $mergedGov[$gk] = $orgDoc['subscriptionGovernance'][$gk] }
}
if ($null -ne $stampDoc -and $stampDoc.Contains('subscriptionGovernance') -and $stampDoc['subscriptionGovernance'] -is [System.Collections.IDictionary]) {
    foreach ($gk in $stampDoc['subscriptionGovernance'].Keys) { $mergedGov[$gk] = $stampDoc['subscriptionGovernance'][$gk] }
}
$hasAllowedLocations = $mergedGov.Contains('allowedLocations') -and $null -ne $mergedGov['allowedLocations']
$allowedLocations = @(if ($hasAllowedLocations) { @($mergedGov['allowedLocations'] | ForEach-Object { [string]$_ }) })
if ([bool]$residency['required']) {
    if ($c19.Contains('platformGovernance') -and ([string]$c19['platformGovernance'] -ceq 'avd-self-contained') -and (-not $hasAllowedLocations -or $allowedLocations.Count -eq 0)) {
        throw 'E_CAF_RESIDENCY_ALLOWED_LOCATIONS at $.subscriptionGovernance.allowedLocations'
    }
    if ($hasAllowedLocations -and $allowedLocations.Count -gt 0) {
        if ($allowedLocations -cnotcontains $Location) {
            throw 'E_CAF_RESIDENCY_LOCATION_EXCLUDED at $.subscriptionGovernance.allowedLocations'
        }
        foreach ($al in $allowedLocations) {
            if ($resRegions -cnotcontains $al) {
                throw 'E_CAF_RESIDENCY_OUTSIDE_REGION at $.subscriptionGovernance.allowedLocations'
            }
        }
    }
}
elseif ($hasAllowedLocations -and $allowedLocations.Count -gt 0 -and ($allowedLocations -cnotcontains $Location)) {
    throw 'E_CAF_ALLOWED_LOCATIONS_EXCLUDED at $.subscriptionGovernance.allowedLocations'
}

# 6. Strict identity mapping
$idConstraints = [string]$c19['identityConstraints']
$hasExplicitId = $PSBoundParameters.ContainsKey('IdentitySolution') -and -not [string]::IsNullOrWhiteSpace($IdentitySolution)
$resolvedIdentity = switch ($idConstraints) {
    'entra-ds' {
        if ($hasExplicitId -and $IdentitySolution -cne 'EntraDomainServices') {
            throw "Incompatible -IdentitySolution '$IdentitySolution' for identityConstraints='entra-ds' (requires EntraDomainServices)."
        }
        'EntraDomainServices'
    }
    'entra-only' {
        if (-not $hasExplicitId) {
            throw "Ambiguous identityConstraints='entra-only' requires explicit -IdentitySolution ('EntraId' or 'EntraKerberos-CloudOnly')."
        }
        if ($IdentitySolution -cnotin @('EntraId', 'EntraKerberos-CloudOnly')) {
            throw "Incompatible -IdentitySolution '$IdentitySolution' for identityConstraints='entra-only'."
        }
        $IdentitySolution
    }
    'hybrid-ad' {
        if (-not $hasExplicitId) {
            throw "Ambiguous identityConstraints='hybrid-ad' requires explicit -IdentitySolution ('ActiveDirectoryDomainServices' or 'EntraKerberos-Hybrid')."
        }
        if ($IdentitySolution -cnotin @('ActiveDirectoryDomainServices', 'EntraKerberos-Hybrid')) {
            throw "Incompatible -IdentitySolution '$IdentitySolution' for identityConstraints='hybrid-ad'."
        }
        $IdentitySolution
    }
    'undecided' {
        if (-not $hasExplicitId) {
            throw "identityConstraints='undecided' requires explicit -IdentitySolution."
        }
        $IdentitySolution
    }
    default {
        throw "Unsupported C19 identityConstraints '$idConstraints'."
    }
}

# 7. Resolve deployment path, safety defaults, networking, storage, monitoring, and meters
$existingHub = [string]$c19['existingHub']
$infraPosture = if ($c19.Contains('infraPosture') -and $null -ne $c19['infraPosture']) { [string]$c19['infraPosture'] } else { '' }
$complianceProfile = if ($c19.Contains('complianceProfile') -and $null -ne $c19['complianceProfile']) { [string]$c19['complianceProfile'] } else { 'standard' }
$useHsmByPosture = ($complianceProfile -ceq 'itar-cui') -or ($isolationClass -in @('regulated-itar-cui', 'cleanroom'))

$resolvedPath = if ($PSBoundParameters.ContainsKey('PathOverride') -and -not [string]::IsNullOrWhiteSpace($PathOverride)) {
    $PathOverride
}
elseif ($IsLab -and $existingHub -ceq 'none' -and ($infraPosture -in @('', 'near-zero')) -and $resolvedIdentity -ceq 'EntraKerberos-CloudOnly' -and -not $useHsmByPosture) {
    'poc'
}
else {
    'standard'
}

$mat = $contract['pathMatrix'][$resolvedPath]
if (@($mat['clouds']) -cnotcontains $cloud) {
    throw "Cloud '$cloud' is not supported for resolved path '$resolvedPath'."
}
if (@($mat['identitySolutions']) -cnotcontains $resolvedIdentity) {
    throw "IdentitySolution '$resolvedIdentity' is not compatible with path '$resolvedPath'."
}
if ($resolvedPath -ceq 'automated' -and $resolvedIdentity -ceq 'EntraId') {
    throw "Path 'automated' forbids identitySolution='EntraId'."
}

$maxPrefixLen = if ($resolvedPath -ceq 'automated') { 10 } else { 14 }
if ($resolvedVmPrefix.Length -gt $maxPrefixLen) {
    throw "VirtualMachineNamePrefix '$resolvedVmPrefix' length ($($resolvedVmPrefix.Length)) exceeds maximum $maxPrefixLen for path '$resolvedPath'."
}

$useHsmByPosture = ($complianceProfile -ceq 'itar-cui') -or ($isolationClass -in @('regulated-itar-cui', 'cleanroom'))

# C37 cross-subscription refs & read-only disjointness
$roSubs = [System.Collections.Generic.List[string]]::new()
$seenRo = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$monitoringSubId = $null
$privateDnsSubId = $null

foreach ($refKey in @('monitoringSubscription', 'privateDnsZonesSubscription', 'connectivitySubscription')) {
    $refObj = if ($null -ne $stampDoc -and $stampDoc.Contains($refKey)) {
        $stampDoc[$refKey]
    }
    elseif ($null -ne $orgDoc -and $orgDoc.Contains($refKey)) {
        $orgDoc[$refKey]
    }
    else {
        $null
    }
    if ($null -ne $refObj) {
        $subIdRaw = [string]$refObj['subscriptionId']
        if (-not $guidRx.IsMatch($subIdRaw)) {
            throw "Invalid $refKey.subscriptionId '$subIdRaw': expected GUID."
        }
        $subIdNorm = $subIdRaw.ToLowerInvariant()
        $isRo = if ($refObj.Contains('readOnlyPlatformSubscription')) { [bool]$refObj['readOnlyPlatformSubscription'] } else { $false }
        if ($isRo) {
            if ($seenSubs.Contains($subIdNorm)) {
                throw "E_SUB_DISJOINTNESS at $.c37.$refKey"
            }
            if ($seenRo.Add($subIdNorm)) {
                $roSubs.Add($subIdNorm)
            }
        }
        else {
            if (-not $seenSubs.Contains($subIdNorm)) {
                throw "E_UNAPPROVED_SUB at $.c37.$refKey"
            }
            if ($seenRo.Contains($subIdNorm)) {
                throw "E_SUB_DISJOINTNESS at $.c37.$refKey"
            }
        }
        if ($refKey -ceq 'monitoringSubscription') {
            $monitoringSubId = $subIdNorm
        }
        elseif ($refKey -ceq 'privateDnsZonesSubscription') {
            $privateDnsSubId = $subIdNorm
        }
    }
}
[void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($normApprovedSubs.ToArray()) -ReadOnlyPlatformSubscriptions @($roSubs.ToArray()))
$authorizedArmSubs = @($normApprovedSubs.ToArray()) + @($roSubs.ToArray())

# C37 platformReferences & CLI conflict checks
$mergedPlatRefs = [ordered]@{}
if ($null -ne $orgDoc -and $orgDoc.Contains('platformReferences') -and $orgDoc['platformReferences'] -is [System.Collections.IDictionary]) {
    foreach ($pk in $orgDoc['platformReferences'].Keys) { $mergedPlatRefs[$pk] = [string]$orgDoc['platformReferences'][$pk] }
}
if ($null -ne $stampDoc -and $stampDoc.Contains('platformReferences') -and $stampDoc['platformReferences'] -is [System.Collections.IDictionary]) {
    foreach ($pk in $stampDoc['platformReferences'].Keys) { $mergedPlatRefs[$pk] = [string]$stampDoc['platformReferences'][$pk] }
}

$c37VnetId = if ($mergedPlatRefs.Contains('existingVnetResourceId')) { [string]$mergedPlatRefs['existingVnetResourceId'] } else { $null }
$c37SubnetId = if ($mergedPlatRefs.Contains('existingSubnetResourceId')) { [string]$mergedPlatRefs['existingSubnetResourceId'] } else { $null }
$c37HubVnetId = if ($mergedPlatRefs.Contains('hubVnetResourceId')) { [string]$mergedPlatRefs['hubVnetResourceId'] } else { $null }
$c37LaId = if ($mergedPlatRefs.Contains('existingLogAnalyticsWorkspaceResourceId')) { [string]$mergedPlatRefs['existingLogAnalyticsWorkspaceResourceId'] } else { $null }
$c37KvId = if ($mergedPlatRefs.Contains('existingKeyVaultResourceId')) { [string]$mergedPlatRefs['existingKeyVaultResourceId'] } else { $null }
$budgetAgId = if ($mergedGov.Contains('budgetActionGroupId')) { [string]$mergedGov['budgetActionGroupId'] } else { $null }

if (-not [string]::IsNullOrWhiteSpace($c37VnetId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $c37VnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
}
if (-not [string]::IsNullOrWhiteSpace($c37SubnetId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $c37SubnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks/subnets' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
}
if (-not [string]::IsNullOrWhiteSpace($c37LaId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $c37LaId -ExpectedProviderAndType 'Microsoft.OperationalInsights/workspaces' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
}
if (-not [string]::IsNullOrWhiteSpace($c37KvId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $c37KvId -ExpectedProviderAndType 'Microsoft.KeyVault/vaults' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
}
if (-not [string]::IsNullOrWhiteSpace($budgetAgId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $budgetAgId -ExpectedProviderAndType 'Microsoft.Insights/actionGroups' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
}

if (-not [string]::IsNullOrWhiteSpace($ExistingVnetResourceId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $ExistingVnetResourceId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
    if (-not [string]::IsNullOrWhiteSpace($c37VnetId) -and ($ExistingVnetResourceId -ine $c37VnetId)) {
        throw 'E_CLI_C37_CONFLICT at $.existingVnetResourceId'
    }
}
if (-not [string]::IsNullOrWhiteSpace($ExistingSubnetResourceId)) {
    [void](Test-ArmResourceIdSemantic -ResourceId $ExistingSubnetResourceId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks/subnets' -ApprovedSubscriptions $authorizedArmSubs -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot)
    if (-not [string]::IsNullOrWhiteSpace($c37SubnetId) -and ($ExistingSubnetResourceId -ine $c37SubnetId)) {
        throw 'E_CLI_C37_CONFLICT at $.existingSubnetResourceId'
    }
}

$resolvedVnetId = if (-not [string]::IsNullOrWhiteSpace($ExistingVnetResourceId)) { $ExistingVnetResourceId } else { $c37VnetId }
$resolvedSubnetId = if (-not [string]::IsNullOrWhiteSpace($ExistingSubnetResourceId)) { $ExistingSubnetResourceId } else { $c37SubnetId }

$deployNetworking = if ($resolvedPath -ceq 'poc' -or $existingHub -in @('azure-hub', 'vwan', 'other') -or -not [string]::IsNullOrWhiteSpace($resolvedSubnetId)) {
    $false
}
else {
    $true
}

if ($resolvedPath -in @('standard', 'automated') -and -not $deployNetworking -and [string]::IsNullOrWhiteSpace($resolvedSubnetId)) {
    throw "Path '$resolvedPath' with deployNetworking=false (existingHub='$existingHub') requires -ExistingSubnetResourceId."
}

$resolvedRouting = $null
if ($deployNetworking) {
    $resolvedRouting = if ($PSBoundParameters.ContainsKey('DefaultRouting') -and -not [string]::IsNullOrWhiteSpace($DefaultRouting)) { $DefaultRouting } else { 'nat' }
    if ($resolvedRouting -ceq 'nva') {
        if ([string]::IsNullOrWhiteSpace($NvaIpAddress) -or -not $ipv4Rx.IsMatch($NvaIpAddress)) {
            throw "DefaultRouting='nva' requires a valid -NvaIpAddress."
        }
    }
}

# Safety defaults
$externalAttachEligible = [bool]$IsLab
$keyVaultEnablePurgeProtection = (-not $IsLab) -or [bool]$ReuseExistingKeyVault
$kvRetentionDays = if ($keyVaultEnablePurgeProtection) {
    [int]$limits['hsmPurgeProtectedDefaultRetentionDays']
}
else {
    [int]$limits['hsmMinRetentionDays']
}

# Sizing, Storage, Monitoring
$sampleBand = if ($c19.Contains('sampleBand') -and $null -ne $c19['sampleBand']) { [string]$c19['sampleBand'] } else { '' }
$derivedHosts = switch ($sampleBand) {
    '10-25'  { 2 }
    '26-100' { 4 }
    '100+'   { 8 }
    default  { 1 }
}
$resolvedHosts = if ($PSBoundParameters.ContainsKey('SessionHostCount')) {
    if ($SessionHostCount -lt 1 -or $SessionHostCount -gt 500) {
        throw "SessionHostCount ($SessionHostCount) must be between 1 and 500."
    }
    $SessionHostCount
}
else {
    $derivedHosts
}

$derivedFilesGiB = switch ($sampleBand) {
    '10-25'  { 250 }
    '26-100' { 500 }
    '100+'   { 1000 }
    default  { 100 }
}

$resolvedVmSize = if ($PSBoundParameters.ContainsKey('VirtualMachineSize') -and -not [string]::IsNullOrWhiteSpace($VirtualMachineSize)) {
    if (-not $vmSizeRx.IsMatch($VirtualMachineSize)) {
        throw "Invalid VirtualMachineSize '$VirtualMachineSize'."
    }
    $VirtualMachineSize
}
elseif ($resolvedPath -ceq 'poc' -and $Location -ceq 'centralus') {
    'Standard_D2as_v6'
}
else {
    'Standard_D4ads_v5'
}

$profileSolution = if ($c19.Contains('profileSolution') -and $null -ne $c19['profileSolution']) { [string]$c19['profileSolution'] } else { '' }
$deployFSLogix = switch ($profileSolution) {
    'fslogix'    { $true }
    'local-only' { $false }
    default      { [bool]$mat['defaultDeployFSLogixStorage'] }
}

$storageBackend = if ($c19.Contains('profileStorageType') -and [string]$c19['profileStorageType'] -ceq 'anf') { 'anf' } else { 'azureFiles' }
$deploySharedServices = ($resolvedPath -cne 'poc')
$enableMonitoring = if ($resolvedPath -ceq 'standard' -or $infraPosture -ceq 'enterprise') { $true } else { [bool]$mat['defaultEnableMonitoring'] }

$hasExplicitDiskKm = $PSBoundParameters.ContainsKey('KeyManagementDisks') -and -not [string]::IsNullOrWhiteSpace($KeyManagementDisks)
$keyManagementDisks = if ($hasExplicitDiskKm) {
    if ($resolvedPath -ceq 'automated' -and $KeyManagementDisks -ceq 'PlatformManaged') {
        throw "Unsupported keyManagementDisks 'PlatformManaged' for path 'automated': pinned Azure/FederalAVD automatedHostPool.bicep omits pure PlatformManaged (use CustomerManaged or CustomerManagedHSM)."
    }
    if ($resolvedPath -ceq 'poc' -and $KeyManagementDisks -ceq 'CustomerManaged') {
        throw "Unsupported keyManagementDisks 'CustomerManaged' for path 'poc' (hostpoolPoc.json has no keyManagementDisks parameter)."
    }
    $KeyManagementDisks
}
elseif ($resolvedPath -ceq 'automated') {
    if ($IsLab -and -not $useHsmByPosture) { 'CustomerManaged' } else { 'CustomerManagedHSM' }
}
else {
    if ($useHsmByPosture) { 'CustomerManagedHSM' } else { 'PlatformManaged' }
}

$fslogixKeyMgmt = if ($useHsmByPosture -or ($resolvedPath -ceq 'automated' -and -not $IsLab)) {
    'CustomerManagedHSM'
}
else {
    'PlatformManaged'
}

$hsmActive = ($keyManagementDisks -ceq 'CustomerManagedHSM') -or ($deployFSLogix -and $fslogixKeyMgmt -ceq 'CustomerManagedHSM')
$hsmRetentionDays = if ($IsLab -and -not $ReuseExistingKeyVault -and -not ($resolvedPath -ceq 'automated' -and $hsmActive)) {
    [int]$limits['hsmMinRetentionDays']
}
else {
    [int]$limits['hsmPurgeProtectedDefaultRetentionDays']
}

$normVmApps = @()
if ($PSBoundParameters.ContainsKey('SessionHostVmApplications')) {
    $normVmApps = @(Test-SessionHostVmApplications -SessionHostVmApplications $SessionHostVmApplications -Path $resolvedPath -ApprovedSubscriptions @($normApprovedSubs.ToArray()) -ReadOnlyPlatformSubscriptions @($roSubs.ToArray()))
}

$usageAssumptions = [ordered]@{}
if ($deployFSLogix) {
    if ($storageBackend -ceq 'anf') {
        $usageAssumptions['anfCapacityPoolTiB'] = [double]$limits['anfPoolSizeTiBDefault']
    }
    else {
        $usageAssumptions['filesProvisionedGiB'] = [double]$derivedFilesGiB
    }
}
if ($deployNetworking -and $resolvedRouting -ceq 'nat') {
    $usageAssumptions['natGatewayDataProcessedGb'] = 1.0
}
elseif ($deployNetworking -and $resolvedRouting -ceq 'nva') {
    $usageAssumptions['nvaDataProcessedGb'] = 1.0
}
if ($enableMonitoring) {
    $usageAssumptions['dcrDropProcessingGb'] = 1.0
}

# C37 naming merge & validation
$mergedNaming = $null
if (($null -ne $orgDoc -and $orgDoc.Contains('naming')) -or ($null -ne $stampDoc -and $stampDoc.Contains('naming'))) {
    $orgNaming = if ($null -ne $orgDoc -and $orgDoc.Contains('naming') -and $orgDoc['naming'] -is [System.Collections.IDictionary]) { $orgDoc['naming'] } else { @{} }
    $stampNaming = if ($null -ne $stampDoc -and $stampDoc.Contains('naming') -and $stampDoc['naming'] -is [System.Collections.IDictionary]) { $stampDoc['naming'] } else { @{} }
    $mergedNaming = [ordered]@{}
    foreach ($nk in $orgNaming.Keys) {
        if ($nk -ceq 'resourceTypeCodes') { continue }
        if ($orgNaming[$nk] -is [System.Collections.IList]) {
            $listTmp = [System.Collections.Generic.List[string]]::new()
            foreach ($item in $orgNaming[$nk]) { $listTmp.Add([string]$item) }
            $mergedNaming[$nk] = $listTmp.ToArray()
        }
        else {
            $mergedNaming[$nk] = $orgNaming[$nk]
        }
    }
    foreach ($nk in $stampNaming.Keys) {
        if ($nk -ceq 'resourceTypeCodes') { continue }
        if ($stampNaming[$nk] -is [System.Collections.IList]) {
            $listTmp = [System.Collections.Generic.List[string]]::new()
            foreach ($item in $stampNaming[$nk]) { $listTmp.Add([string]$item) }
            $mergedNaming[$nk] = $listTmp.ToArray()
        }
        else {
            $mergedNaming[$nk] = $stampNaming[$nk]
        }
    }
    $mergedCodes = [ordered]@{}
    if ($orgNaming.Contains('resourceTypeCodes') -and $orgNaming['resourceTypeCodes'] -is [System.Collections.IDictionary]) {
        foreach ($rk in $orgNaming['resourceTypeCodes'].Keys) { $mergedCodes[$rk] = [string]$orgNaming['resourceTypeCodes'][$rk] }
    }
    if ($stampNaming.Contains('resourceTypeCodes') -and $stampNaming['resourceTypeCodes'] -is [System.Collections.IDictionary]) {
        foreach ($rk in $stampNaming['resourceTypeCodes'].Keys) { $mergedCodes[$rk] = [string]$stampNaming['resourceTypeCodes'][$rk] }
    }
    if ($mergedCodes.Count -gt 0) {
        $mergedNaming['resourceTypeCodes'] = $mergedCodes
    }

    $effComps = @(if ($mergedNaming.Contains('components') -and $null -ne $mergedNaming['components']) {
        @($mergedNaming['components'] | ForEach-Object { [string]$_ })
    }
    else {
        @('resourceType', 'workload', 'purpose', 'location')
    })
    if ($effComps -cnotcontains 'purpose') {
        throw 'E_CAF_NAMING_PURPOSE at $.namingConvention.components'
    }
    foreach ($reqTok in @('environment', 'customToken1', 'customToken2')) {
        if (($effComps -ccontains $reqTok) -and (-not $mergedNaming.Contains($reqTok) -or [string]::IsNullOrWhiteSpace([string]$mergedNaming[$reqTok]))) {
            throw "E_CAF_UNSET_TOKEN at $.namingConvention.$reqTok"
        }
    }
    if ($mergedNaming.Contains('fslogixOfficeStoragePrefix') -and -not [string]::IsNullOrWhiteSpace([string]$mergedNaming['fslogixOfficeStoragePrefix']) -and (-not $deployFSLogix -or $storageBackend -ceq 'anf')) {
        throw 'E_CAF_INACTIVE_FEATURE at $.namingConvention.fslogixOfficeStoragePrefix'
    }
    if ($mergedNaming.Contains('imageManagementStoragePrefix') -and -not [string]::IsNullOrWhiteSpace([string]$mergedNaming['imageManagementStoragePrefix'])) {
        throw 'E_CAF_INACTIVE_FEATURE at $.namingConvention.imageManagementStoragePrefix'
    }
}

# C37 tagging merge & rules
$orgTagging = if ($null -ne $orgDoc -and $orgDoc.Contains('tagging') -and $orgDoc['tagging'] -is [System.Collections.IDictionary]) { $orgDoc['tagging'] } else { @{} }
$stampTagging = if ($null -ne $stampDoc -and $stampDoc.Contains('tagging') -and $stampDoc['tagging'] -is [System.Collections.IDictionary]) { $stampDoc['tagging'] } else { @{} }
$reqMap = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($layerPair in @(@{ Name = 'org'; Obj = $orgTagging }, @{ Name = 'stamp'; Obj = $stampTagging })) {
    $lName = $layerPair.Name
    $tObj = $layerPair.Obj
    $seenLayer = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($tObj.Contains('requiredTagKeys') -and $tObj['requiredTagKeys'] -is [System.Collections.IList]) {
        for ($ri = 0; $ri -lt $tObj['requiredTagKeys'].Count; $ri++) {
            $rawK = [string]$tObj['requiredTagKeys'][$ri]
            Assert-TagKeyRules -Key $rawK -TagPath "$.$lName.tagging.requiredTagKeys[$ri]"
            if (-not $seenLayer.Add($rawK)) {
                throw "E_DUPLICATE_TAG_KEY at `$.$lName.tagging.requiredTagKeys[$ri]"
            }
            if ($reqMap.ContainsKey($rawK) -and ($reqMap[$rawK] -cne $rawK)) {
                throw "E_TAG_CASING_CONFLICT at `$.$lName.tagging.requiredTagKeys[$ri]"
            }
            $reqMap[$rawK] = $rawK
        }
    }
}

$orgStdTags = if ($orgTagging.Contains('standardTags') -and $orgTagging['standardTags'] -is [System.Collections.IDictionary]) { $orgTagging['standardTags'] } else { @{} }
$stampStdTags = if ($stampTagging.Contains('standardTags') -and $stampTagging['standardTags'] -is [System.Collections.IDictionary]) { $stampTagging['standardTags'] } else { @{} }
$orgCustTags = if ($orgTagging.Contains('customTags') -and $orgTagging['customTags'] -is [System.Collections.IDictionary]) { $orgTagging['customTags'] } else { @{} }
$stampCustTags = if ($stampTagging.Contains('customTags') -and $stampTagging['customTags'] -is [System.Collections.IDictionary]) { $stampTagging['customTags'] } else { @{} }

$stdKeysCf = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($pair in @(@{ Name = 'org'; Map = $orgStdTags }, @{ Name = 'stamp'; Map = $stampStdTags })) {
    foreach ($k in $pair.Map.Keys) {
        $ks = [string]$k
        Assert-TagKeyRules -Key $ks -TagPath "$.$($pair.Name).tagging.standardTags"
        [void]$stdKeysCf.Add($ks)
    }
}
foreach ($pair in @(@{ Name = 'org'; Map = $orgCustTags }, @{ Name = 'stamp'; Map = $stampCustTags })) {
    $seenCust = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ci = 0
    foreach ($k in $pair.Map.Keys) {
        $ks = [string]$k
        Assert-TagKeyRules -Key $ks -TagPath "$.$($pair.Name).tagging.customTags[$ci]"
        if (-not $seenCust.Add($ks)) {
            throw "E_DUPLICATE_TAG_KEY at `$.$($pair.Name).tagging.customTags[$ci]"
        }
        if ($stdKeysCf.Contains($ks)) {
            throw "E_TAG_STD_CUSTOM_COLLISION at `$.$($pair.Name).tagging.customTags[$ci]"
        }
        $ci++
    }
}

$mergedTagsCf = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($map in @($orgStdTags, $stampStdTags, $orgCustTags, $stampCustTags)) {
    foreach ($k in $map.Keys) {
        $ks = [string]$k
        $mergedTagsCf[$ks] = @{ Key = $ks; Value = [string]$map[$k] }
    }
}
$mergedTags = [ordered]@{}
foreach ($entry in $mergedTagsCf.Values) {
    $mergedTags[$entry.Key] = $entry.Value
}
$maxTagsCap = if ($IsLab) { 45 } else { 50 }
if ($mergedTags.Count -gt $maxTagsCap) {
    throw 'E_TAG_LIMIT at $.tags'
}
$mergedReqTags = $null
if ($reqMap.Count -gt 0) {
    $reqArr = [string[]]::new($reqMap.Count)
    $reqMap.Values.CopyTo($reqArr, 0)
    [System.Array]::Sort($reqArr, [System.Comparison[string]]{
        param($a, $b)
        [string]::CompareOrdinal($a.ToLowerInvariant(), $b.ToLowerInvariant())
    })
    $mergedReqTags = $reqArr
}
$hasTagging = ($mergedTags.Count -gt 0 -or $orgStdTags.Count -gt 0 -or $stampStdTags.Count -gt 0 -or $orgCustTags.Count -gt 0 -or $stampCustTags.Count -gt 0)

# C37 resourceGroups strategy parity & lab bans
$c19RgStrategy = if ($c19.Contains('resourceGroupStrategy') -and $null -ne $c19['resourceGroupStrategy']) { [string]$c19['resourceGroupStrategy'] } else { $null }
$orgRg = if ($null -ne $orgDoc -and $orgDoc.Contains('resourceGroups') -and $orgDoc['resourceGroups'] -is [System.Collections.IDictionary]) { $orgDoc['resourceGroups'] } else { @{} }
$stampRg = if ($null -ne $stampDoc -and $stampDoc.Contains('resourceGroups') -and $stampDoc['resourceGroups'] -is [System.Collections.IDictionary]) { $stampDoc['resourceGroups'] } else { @{} }
$orgRgStrategy = if ($orgRg.Contains('strategy') -and $null -ne $orgRg['strategy']) { [string]$orgRg['strategy'] } else { $null }
$stampRgStrategy = if ($stampRg.Contains('strategy') -and $null -ne $stampRg['strategy']) { [string]$stampRg['strategy'] } else { $null }
$effC37Strategy = if (-not [string]::IsNullOrWhiteSpace($stampRgStrategy) -and $stampRgStrategy -cne 'undecided') { $stampRgStrategy } else { $orgRgStrategy }
if (-not [string]::IsNullOrWhiteSpace($c19RgStrategy) -and $c19RgStrategy -cne 'undecided' -and -not [string]::IsNullOrWhiteSpace($effC37Strategy) -and $effC37Strategy -cne 'undecided' -and ($c19RgStrategy -cne $effC37Strategy)) {
    throw 'E_RG_STRATEGY_CONFLICT at $.resourceGroupStrategy'
}
$finalRgStrategy = if (-not [string]::IsNullOrWhiteSpace($c19RgStrategy) -and $c19RgStrategy -cne 'undecided') { $c19RgStrategy } else { $effC37Strategy }

$mergedRgOverrides = [ordered]@{}
if ($orgRg.Contains('overrides') -and $orgRg['overrides'] -is [System.Collections.IDictionary]) {
    foreach ($rk in $orgRg['overrides'].Keys) { $mergedRgOverrides[$rk] = [string]$orgRg['overrides'][$rk] }
}
if ($stampRg.Contains('overrides') -and $stampRg['overrides'] -is [System.Collections.IDictionary]) {
    foreach ($rk in $stampRg['overrides'].Keys) { $mergedRgOverrides[$rk] = [string]$stampRg['overrides'][$rk] }
}

if ($IsLab -and (($finalRgStrategy -ceq 'existing-precreated') -or ($mergedRgOverrides.Contains('consolidatedResourceGroupName') -and -not [string]::IsNullOrWhiteSpace([string]$mergedRgOverrides['consolidatedResourceGroupName'])))) {
    throw 'E_CAF_PRECREATED_RG_LAB_BAN at $.resourceGroupOverrides'
}
if (-not $IsLab -and ($finalRgStrategy -ceq 'existing-precreated') -and $mergedRgOverrides.Count -eq 0) {
    throw 'E_CAF_PRECREATED_RG_REQUIRED at $.resourceGroupOverrides'
}

# caf-audit-retention-gate & metering
$resolvedRetention = $null
if ($PSBoundParameters.ContainsKey('AuditRetentionDays')) {
    $resolvedRetention = $AuditRetentionDays
}
elseif ($c19.Contains('auditRetentionDays') -and $null -ne $c19['auditRetentionDays']) {
    $rawRet = $c19['auditRetentionDays']
    if ($rawRet -is [bool] -or $rawRet -is [string] -or ([decimal]$rawRet -ne [math]::Truncate([decimal]$rawRet))) {
        throw 'E_AUDIT_RETENTION_RANGE at $.auditRetentionDays'
    }
    $resolvedRetention = [int]$rawRet
}
if ($null -ne $resolvedRetention) {
    if ($resolvedRetention -lt 0 -or $resolvedRetention -gt 4383) {
        throw 'E_AUDIT_RETENTION_RANGE at $.auditRetentionDays'
    }
    if ($IsLab -and $resolvedRetention -gt 31) {
        throw 'E_CAF_AUDIT_RETENTION_LAB_GATE at $.auditRetentionDays'
    }
}

$resolvedIngestionGb = $null
if ($PSBoundParameters.ContainsKey('EstimatedMonthlyIngestionGb')) {
    if ([double]::IsNaN($EstimatedMonthlyIngestionGb) -or [double]::IsInfinity($EstimatedMonthlyIngestionGb) -or $EstimatedMonthlyIngestionGb -le 0 -or $EstimatedMonthlyIngestionGb -gt 100000) {
        throw 'E_ESTIMATED_INGESTION_RANGE at $.estimatedMonthlyIngestionGb'
    }
    $resolvedIngestionGb = [double]$EstimatedMonthlyIngestionGb
}

if (-not $IsLab -and $null -ne $resolvedRetention -and $resolvedRetention -gt 31) {
    if ($null -eq $resolvedIngestionGb -or $resolvedIngestionGb -le 0) {
        throw 'E_CAF_AUDIT_RETENTION_INGESTION_REQUIRED at $.estimatedMonthlyIngestionGb'
    }
    $interactiveExtraDays = [math]::Max(0, [math]::Min($resolvedRetention, 730) - 31)
    $archiveDays = [math]::Max(0, $resolvedRetention - 730)
    $usageAssumptions['logAnalyticsExtendedRetentionGb'] = [math]::Round($resolvedIngestionGb * (($interactiveExtraDays + $archiveDays) / 30.4375), 4)
}

$config = [ordered]@{
    schema                       = 'deploy-config/v2'
    federalAvdRef                = $normFederalAvdRef
    labRunId                     = $LabRunId
    path                         = $resolvedPath
    cloud                        = $cloud
    location                     = $Location
    tenantId                     = $normTenantId
    approvedSubscriptions        = @($normApprovedSubs.ToArray())
    targetSubscriptionId         = $normTargetSub
    identifier                   = $resolvedIdentifier
    virtualMachineNamePrefix     = $resolvedVmPrefix
    identitySolution             = $resolvedIdentity
    isLab                        = [bool]$IsLab
    teardownDeadlineUtc          = $TeardownDeadlineUtc
    horizonDays                  = $horizonDays
    sessionHostCount             = $resolvedHosts
    virtualMachineSize           = $resolvedVmSize
    deployNetworking             = $deployNetworking
    deploySharedServices         = $deploySharedServices
    deployFSLogixStorage         = $deployFSLogix
    enableMonitoring             = $enableMonitoring
    reuseExistingKeyVault        = [bool]$ReuseExistingKeyVault
    keyVaultEnablePurgeProtection = $keyVaultEnablePurgeProtection
    keyVaultRetentionInDays      = $kvRetentionDays
    keyManagementDisks           = $keyManagementDisks
    enableVmAutoShutdown         = $true
    externalAttachEligible       = $externalAttachEligible
}

if ($deployNetworking -and -not [string]::IsNullOrWhiteSpace($resolvedRouting)) {
    $config['defaultRouting'] = $resolvedRouting
    if ($resolvedRouting -ceq 'nva') {
        $config['nvaIpAddress'] = $NvaIpAddress
    }
}
if (-not [string]::IsNullOrWhiteSpace($resolvedVnetId)) {
    $config['existingVnetResourceId'] = $resolvedVnetId
}
if (-not [string]::IsNullOrWhiteSpace($resolvedSubnetId)) {
    $config['existingSubnetResourceId'] = $resolvedSubnetId
}
if (-not [string]::IsNullOrWhiteSpace($c37HubVnetId)) {
    $config['hubVnetResourceId'] = $c37HubVnetId
}
if (-not [string]::IsNullOrWhiteSpace($c37LaId)) {
    $config['existingLogAnalyticsWorkspaceResourceId'] = $c37LaId
}
if ($deployFSLogix) {
    $config['storageBackend'] = $storageBackend
    $config['fslogixKeyManagementStorage'] = $fslogixKeyMgmt
}
if ($hsmActive) {
    $config['hsmRetentionDays'] = $hsmRetentionDays
}
if ($resolvedPath -ceq 'automated') {
    $config['failedSessionHostCleanupPolicy'] = 'KeepOne'
}
if ($enableMonitoring) {
    $config['logAnalyticsDailyQuotaGb'] = if ($resolvedPath -ceq 'automated' -and $IsLab) {
        [double][math]::Max([decimal]0.5, [decimal]$limits['defaultDailyQuotaGb'])
    }
    else {
        [double]$limits['defaultDailyQuotaGb']
    }
    $config['logAnalyticsOverrunUsd'] = [double]$limits['defaultLogAnalyticsOverrunUsd']
}
if ($normVmApps.Count -gt 0) {
    $config['sessionHostVmApplications'] = $normVmApps
}
if (-not [string]::IsNullOrWhiteSpace($DeploymentVirtualMachineSize)) {
    $depVmTrim = $DeploymentVirtualMachineSize.Trim()
    if ($depVmTrim -cnotmatch '\AStandard_[A-Za-z0-9_]{2,40}\z') {
        throw "Invalid DeploymentVirtualMachineSize '$depVmTrim'."
    }
    if ($resolvedPath -ceq 'poc') {
        throw "DeploymentVirtualMachineSize is not supported for path 'poc'."
    }
    $config['deploymentVirtualMachineSize'] = $depVmTrim
}
if ($null -ne $mergedNaming) {
    $config['namingConvention'] = $mergedNaming
}
if ($hasTagging) {
    $config['tags'] = $mergedTags
}
if ($null -ne $mergedReqTags) {
    $config['requiredTagKeys'] = [string[]]$mergedReqTags
}
if ($mergedRgOverrides.Count -gt 0) {
    $config['resourceGroupOverrides'] = $mergedRgOverrides
}
if (-not [string]::IsNullOrWhiteSpace($monitoringSubId)) {
    $config['monitoringSubscriptionId'] = $monitoringSubId
}
if (-not [string]::IsNullOrWhiteSpace($privateDnsSubId)) {
    $config['privateDnsZonesSubscriptionId'] = $privateDnsSubId
}
if ($roSubs.Count -gt 0) {
    $config['readOnlyPlatformSubscriptions'] = @($roSubs.ToArray())
}
if ($null -ne $resolvedRetention) {
    $config['auditRetentionDays'] = $resolvedRetention
}
if ($null -ne $resolvedIngestionGb) {
    $config['estimatedMonthlyIngestionGb'] = $resolvedIngestionGb
}
if ($usageAssumptions.Count -gt 0) {
    $config['usageAssumptions'] = $usageAssumptions
}

function Assert-PricingCatalogLockValid {
    param(
        [Parameter(Mandatory)][string]$PricingDir,
        [string]$ExplicitPricesPath,
        [switch]$RequireWhenMissing
    )
    $catalogPath = Join-Path $PricingDir 'retail-catalog.snapshot.json'
    $lockPath = Join-Path $PricingDir 'retail-catalog.lock.json'
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPricesPath)) {
        $resolvedExplicit = [System.IO.Path]::GetFullPath($ExplicitPricesPath)
        $resolvedCatalog = [System.IO.Path]::GetFullPath($catalogPath)
        $cmp = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
        if (-not [string]::Equals($resolvedExplicit, $resolvedCatalog, $cmp)) {
            return
        }
    }
    $hasCatalog = Test-Path -LiteralPath $catalogPath -PathType Leaf
    $hasLock = Test-Path -LiteralPath $lockPath -PathType Leaf
    if (-not $hasCatalog -and -not $hasLock) {
        if ($RequireWhenMissing) {
            throw "E_CATALOG_INTEGRITY: '$catalogPath' and '$lockPath' must both be present for repo-shaped -ContractRoot."
        }
        return
    }
    if (-not $hasCatalog -or -not $hasLock) {
        throw "E_CATALOG_INTEGRITY: '$catalogPath' and '$lockPath' must both be present."
    }
    $safeCatalog = Assert-SafeLocalPath -Path $catalogPath -Purpose 'PricingCatalog'
    $safeLock = Assert-SafeLocalPath -Path $lockPath -Purpose 'PricingCatalogLock'
    $catItem = Get-Item -LiteralPath $safeCatalog -Force
    if ($catItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "E_CATALOG_INTEGRITY: refusing symlink/reparse point catalog '$safeCatalog'."
    }
    $lockItem = Get-Item -LiteralPath $safeLock -Force
    if ($lockItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "E_CATALOG_INTEGRITY: refusing symlink/reparse point lockfile '$safeLock'."
    }
    $lock = Read-DeployJsonSafe -Path $safeLock
    if ($lock -isnot [System.Collections.IDictionary] -or ([string]$lock['schema'] -cne 'avd-pricing-catalog-lock/v1')) {
        throw 'E_CATALOG_INTEGRITY: invalid lockfile schema (expected avd-pricing-catalog-lock/v1).'
    }
    $expectedSha = [string]$lock['rawLfSha256']
    if ($expectedSha -cnotmatch '\Asha256:[0-9a-f]{64}\z') {
        throw 'E_CATALOG_INTEGRITY: lockfile missing valid rawLfSha256.'
    }
    $rawExpectedBytes = $lock['bytes']
    if ($null -eq $rawExpectedBytes -or $rawExpectedBytes -is [bool] -or $rawExpectedBytes -is [string] -or ([decimal]$rawExpectedBytes -ne [math]::Truncate([decimal]$rawExpectedBytes)) -or [int64]$rawExpectedBytes -le 0) {
        throw 'E_CATALOG_INTEGRITY: lockfile missing valid positive integer bytes.'
    }
    $expectedBytes = [int64]$rawExpectedBytes
    $rawBytes = [System.IO.File]::ReadAllBytes($safeCatalog)
    if ([System.Array]::IndexOf($rawBytes, [byte]0x0D) -ge 0) {
        throw 'E_CATALOG_INTEGRITY: catalog contains CR bytes; LF-only UTF-8 required.'
    }
    if ($rawBytes.LongLength -ne $expectedBytes) {
        throw "E_CATALOG_INTEGRITY: catalog byte length mismatch (actual=$($rawBytes.LongLength) lock=$expectedBytes)."
    }
    $actualHashBytes = [System.Security.Cryptography.SHA256]::HashData($rawBytes)
    $actualSha = 'sha256:' + ([System.Convert]::ToHexString($actualHashBytes)).ToLowerInvariant()
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $actualShaBytes = $utf8.GetBytes($actualSha)
    $expectedShaBytes = $utf8.GetBytes($expectedSha)
    if (-not [System.Security.Cryptography.CryptographicOperations]::FixedTimeEquals($actualShaBytes, $expectedShaBytes)) {
        throw "E_CATALOG_INTEGRITY: catalog rawLfSha256 mismatch (actual=$actualSha lock=$expectedSha)."
    }
}

# Populate deterministic unknownCeilings >= minFloorUsd for every unresolved offline meter
$hasContractsDeployCatalog = (-not (Test-Path -LiteralPath (Join-Path $effectiveRepoRoot 'site/deploy') -PathType Container)) -and (Test-Path -LiteralPath (Join-Path $effectiveRepoRoot 'contracts/deploy') -PathType Container)
$requireCatalogLock = (($bundle.ContractLayout -ceq 'repo') -and (-not [string]::IsNullOrWhiteSpace($ContractRoot))) -or ([string]::IsNullOrWhiteSpace($ContractRoot) -and $hasContractsDeployCatalog)
Assert-PricingCatalogLockValid -PricingDir $bundle.PricingDir -ExplicitPricesPath $PricesPath -RequireWhenMissing:$requireCatalogLock
$prices = Get-DeployPrices -Config $config -NowUtc $nowUtcRef -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
$estProbe = Get-DeployCostEstimate -Config $config -PriceData $prices -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
if ($estProbe.UnresolvedUnknowns.Count -gt 0) {
    $shortHours = [decimal]$contract['cleanupDefaults']['shortMonthDivisorHours']
    $ceilings = [ordered]@{}
    $preferredDefaults = @{
        'managedHsm:StandardB1'          = 3000.0
        'anf:capacityPoolTiB'            = 600.0
        'anf:flexibleThroughput'         = 50.0
        'recoveryServicesVault:Base'     = 25.0
        'backupVault:Base'               = 15.0
        'logAnalytics:PerGB2018'         = 15.0
        'dcr:DropProcessing'             = 5.0
        'privateEndpoint:DataProcessed'  = 5.0
        'privateDnsZone:Zone'            = 1.0
        'privateDns:Queries'             = 1.0
        'natGateway:DataProcessed'       = 5.0
        'nva:DataProcessed'              = 5.0
        'network:InterAzEgress'          = 5.0
        'logAnalytics:ExtendedRetention' = 1.0
    }
    foreach ($mk in $estProbe.UnresolvedUnknowns) {
        $mDef = $contract['meterDefinitions'] | Where-Object { [string]$_['meterKey'] -eq $mk } | Select-Object -First 1
        if ($preferredDefaults.ContainsKey($mk)) {
            $ceilings[$mk] = [double]$preferredDefaults[$mk]
        }
        elseif ($null -ne $mDef) {
            $floor = [decimal]$mDef['minFloorUsd']
            $effFloor = if ($mk -eq 'managedHsm:StandardB1') { $floor * $shortHours } else { $floor }
            $ceilings[$mk] = [double][math]::Round([math]::Max($effFloor * [decimal]1.5, [decimal]1.0), 2)
        }
        else {
            $ceilings[$mk] = 200.0
        }
    }
    $config['unknownCeilings'] = $ceilings
}

# Validate against deploy-config.schema.json and verify zero unresolved cost unknowns
[void](Test-DeployJsonSchema -Data $config -Schema $bundle.ConfigSchema -ThrowOnError)
$estVerified = Get-DeployCostEstimate -Config $config -PriceData $prices -RepoRoot $effectiveRepoRoot -ContractRoot $ContractRoot
if ($estVerified.UnresolvedUnknowns.Count -gt 0) {
    throw "Compiled deploy-config/v1 still has unresolved unknown cost meters: $($estVerified.UnresolvedUnknowns -join ', ')."
}
if ($estVerified.SmallCeilingWarnings.Count -gt 0) {
    throw "Compiled deploy-config/v1 triggered small unknown ceiling warnings: $($estVerified.SmallCeilingWarnings -join '; ')."
}

$namingFindings = Get-TemplateProjectionAndNamingFindings -Config $config -RepoRootPath $effectiveRepoRoot
if ($namingFindings.Errors.Count -gt 0) {
    throw "E_CAF_NAME_LIMIT: $($namingFindings.Errors -join '; ')"
}
    foreach ($nw in $namingFindings.Warnings) {
        if ($isCliMode) {
            [Console]::Error.WriteLine("WARNING: $nw")
        }
        else {
            Write-Warning $nw
        }
    }
    if ($StrictNaming -and $namingFindings.Warnings.Count -gt 0) {
        throw "E_STRICT_NAMING: $($namingFindings.Warnings -join '; ')"
    }

    # 8. Optional hardened atomic write
    $jsonOut = [System.Text.Json.JsonSerializer]::Serialize(
        $config,
        [object],
        [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true }
    )
    if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
        $safeOut = Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath'
        if ((Test-IsInsideGitRepo -Path $safeOut) -and -not $AllowInRepo) {
            throw "Refusing -OutputPath inside a git working tree ('$safeOut') without -AllowInRepo."
        }
        if (Test-IsOneDrivePath -Path $safeOut) {
            throw "Refusing OneDrive-synced -OutputPath '$safeOut'."
        }
        $targetFile = if (Test-Path -LiteralPath $safeOut -PathType Container) {
            Join-Path $safeOut 'deploy-config.json'
        }
        else {
            $safeOut
        }
        $parentDir = [System.IO.Path]::GetDirectoryName($targetFile)
        [void](Write-AtomicHardenedFile -Path $targetFile -Content ($jsonOut + "`n") -BaseDirectory $parentDir)
    }

    if ($isCliMode) {
        if ([string]::IsNullOrWhiteSpace($OutputPath)) {
            [Console]::Out.WriteLine($jsonOut)
        }
        exit 0
    }
    return $config
}
catch {
    if ($isCliMode) {
        [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
        exit 1
    }
    throw
}
