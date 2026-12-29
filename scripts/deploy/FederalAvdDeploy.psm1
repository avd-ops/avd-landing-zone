# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.

Set-StrictMode -Version Latest

#region Module State & Contract Loading

$script:RunScopedSensitiveValues = [System.Collections.Generic.List[string]]::new()
$script:DeployLogWriter = $null
$script:DeployLogPath = $null
$script:CachedContractBundle = $null
$script:CachedProbeContract = $null
$script:CachedThreatRegister = $null
$script:ValidVerificationStates = [string[]]@(
    'configuration_validated',
    'deployment_in_progress',
    'deployed_pending_verification',
    'verified',
    'verification_failed',
    'verification_unavailable'
)
$script:EmbeddedC38ControlMap = @{
    'AVD-T01|t01-ca-avd-report-only'               = $true
    'AVD-T01|t01-ca-break-glass-exclusion'         = $false
    'AVD-T02|t02-ca-block-device-code-and-legacy-auth' = $true
    'AVD-T03|t03-delegated-least-privilege-sp'     = $true
    'AVD-T04|t04-short-lived-reg-token-rotate'     = $true
    'AVD-T05|t05-avd-private-link-hub-peered'      = $true
    'AVD-T05|t05-rdp-patch-ring-cadence'           = $true
    'AVD-T06|t06-pooled-restrict-rdp-redirection'  = $true
    'AVD-T07|t07-remoteapp-shell-applocker'        = $true
    'AVD-T08|t08-screen-capture-protection-on'     = $true
    'AVD-T09|t09-pooled-no-local-admin'            = $true
    'AVD-T09|t09-trusted-launch-secure-boot-vtpm'  = $true
    'AVD-T10|t10-wdac-asr-policy-ring'             = $true
    'AVD-T11|t11-zero-rbac-session-host-mi-imds'   = $false
    'AVD-T12|t12-deny-session-host-east-west-egress' = $true
    'AVD-T13|t13-intune-avd-baseline-exclusion'    = $true
    'AVD-T14|t14-fslogix-creator-owner-ntfs-acl'   = $true
    'AVD-T15|t15-storage-disable-public-network'   = $true
    'AVD-T15|t15-storage-disable-shared-key'       = $true
    'AVD-T16|t16-narrow-vhd-exclusions-telemetry'  = $true
    'AVD-T17|t17-tier0-rg-isolation'               = $false
    'AVD-T17|t17-immutable-rsv-backups'            = $false
    'AVD-T18|t18-upstream-digest-pin-lock'         = $false
    'AVD-T18|t18-planes-overlay-invariant-gate'    = $false
    'AVD-T18|t18-local-stdlib-hygiene-check'       = $false
}
$script:SignalState = [hashtable]::Synchronized(@{
    CancelRequested = $false
    Flushed = $false
    CheckpointPath = $null
    CheckpointData = $null
    AllowInRepo = $false
    EngineEventSubscriber = $null
    CancelTokenSource = $null
})

$script:RequiredAzModuleMap = [ordered]@{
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

$script:RequiredAzModuleMapByMode = [ordered]@{
    'Base'           = $script:RequiredAzModuleMap
    'Tier1Preflight' = [ordered]@{
        'Az.Accounts'            = @('Disable-AzContextAutosave', 'Connect-AzAccount', 'Set-AzContext', 'Get-AzContext', 'Get-AzTenant', 'Get-AzSubscription', 'Invoke-AzRestMethod')
        'Az.Resources'           = @('Get-AzResourceGroup', 'Get-AzResource', 'Get-AzResourceProvider', 'Get-AzRoleAssignment')
        'Az.Compute'             = @('Get-AzVMUsage', 'Get-AzComputeResourceSku')
        'Az.MarketplaceOrdering' = @('Get-AzMarketplaceTerms')
        'Az.Network'             = @('Get-AzVirtualNetwork', 'Get-AzNetworkSecurityGroup', 'Get-AzRouteTable')
        'Az.PrivateDns'          = @('Get-AzPrivateDnsVirtualNetworkLink')
        'Az.KeyVault'            = @('Get-AzKeyVault')
    }
    'Tier2Probe'     = [ordered]@{
        'Az.Accounts'            = @('Disable-AzContextAutosave', 'Connect-AzAccount', 'Set-AzContext', 'Get-AzContext', 'Get-AzTenant', 'Get-AzSubscription', 'Invoke-AzRestMethod')
        'Az.Resources'           = @('Get-AzResourceGroup', 'Get-AzResource', 'Get-AzResourceProvider', 'Get-AzRoleAssignment', 'Update-AzTag')
        'Az.Compute'             = @('Get-AzVMUsage', 'Get-AzComputeResourceSku', 'Get-AzVMImage', 'Get-AzVM', 'New-AzVM', 'Remove-AzVM', 'Invoke-AzVMRunCommand', 'Get-AzDisk', 'Remove-AzDisk')
        'Az.MarketplaceOrdering' = @('Get-AzMarketplaceTerms')
        'Az.Network'             = @('Get-AzVirtualNetwork', 'Get-AzNetworkSecurityGroup', 'Get-AzRouteTable', 'Get-AzNetworkInterface', 'New-AzNetworkInterface', 'Remove-AzNetworkInterface')
        'Az.PrivateDns'          = @('Get-AzPrivateDnsVirtualNetworkLink')
        'Az.KeyVault'            = @('Get-AzKeyVault')
    }
    'Lifecycle'      = [ordered]@{
        'Az.Accounts'              = @('Disable-AzContextAutosave', 'Connect-AzAccount', 'Set-AzContext', 'Get-AzContext', 'Get-AzTenant', 'Get-AzSubscription', 'Invoke-AzRestMethod')
        'Az.Resources'             = @('Get-AzSubscriptionDeploymentOperation', 'Get-AzResourceGroupDeploymentOperation', 'Get-AzResourceGroup', 'Get-AzResource')
        'Az.Compute'               = @('Get-AzVM', 'Stop-AzVM', 'Start-AzVM')
        'Az.Network'               = @('Get-AzFirewall', 'Set-AzFirewall', 'Get-AzVirtualNetwork', 'Get-AzVirtualNetworkPeering', 'Get-AzPublicIpAddress', 'Get-AzFirewallPolicy')
        'Az.DesktopVirtualization' = @('Get-AzWvdSessionHost', 'Update-AzWvdSessionHost', 'Get-AzWvdUserSession', 'Get-AzWvdScalingPlan', 'Update-AzWvdScalingPlan')
    }
    'Teardown'       = $script:RequiredAzModuleMap
}

$script:CoreResourceProviders = @(
    'Microsoft.DesktopVirtualization',
    'Microsoft.Compute',
    'Microsoft.Network',
    'Microsoft.Storage',
    'Microsoft.KeyVault',
    'Microsoft.ManagedIdentity',
    'Microsoft.Authorization'
)

$script:RequiredResourceProviders = @(
    'Microsoft.DesktopVirtualization',
    'Microsoft.Compute',
    'Microsoft.Network',
    'Microsoft.Storage',
    'Microsoft.KeyVault',
    'Microsoft.OperationalInsights',
    'Microsoft.Insights',
    'Microsoft.ManagedIdentity',
    'Microsoft.NetApp',
    'Microsoft.RecoveryServices',
    'Microsoft.DataProtection',
    'Microsoft.Authorization'
)

function Get-RequiredResourceProvidersForConfig {
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [System.Collections.IDictionary]$Contract
    )

    $rps = [System.Collections.Generic.List[string]]::new()
    foreach ($core in $script:CoreResourceProviders) {
        $rps.Add($core)
    }

    $pathKey = if ($Config.Contains('path')) { [string]$Config['path'] } else { 'standard' }
    $mat = if ($null -ne $Contract -and $Contract.Contains('pathMatrix') -and $Contract['pathMatrix'].Contains($pathKey)) {
        $Contract['pathMatrix'][$pathKey]
    } else {
        $null
    }

    $enableMonitoring = if ($Config.Contains('enableMonitoring') -and $null -ne $Config['enableMonitoring']) {
        [bool]$Config['enableMonitoring']
    } elseif ($null -ne $mat -and $mat.Contains('defaultEnableMonitoring')) {
        [bool]$mat['defaultEnableMonitoring']
    } else {
        $false
    }
    if ($enableMonitoring) {
        $rps.Add('Microsoft.OperationalInsights')
        $rps.Add('Microsoft.Insights')
    }

    $deployFSLogixStorage = if ($Config.Contains('deployFSLogixStorage') -and $null -ne $Config['deployFSLogixStorage']) {
        [bool]$Config['deployFSLogixStorage']
    } elseif ($null -ne $mat -and $mat.Contains('defaultDeployFSLogixStorage')) {
        [bool]$mat['defaultDeployFSLogixStorage']
    } else {
        $false
    }
    $storageBackend = if ($Config.Contains('storageBackend') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storageBackend'])) {
        [string]$Config['storageBackend']
    } else {
        'azureFiles'
    }
    if ($deployFSLogixStorage -and ($storageBackend -ieq 'anf')) {
        $rps.Add('Microsoft.NetApp')
    }

    $ua = if ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) {
        $Config['usageAssumptions']
    } else {
        @{}
    }
    $backupEnabled = ($Config.Contains('recoveryServices') -and [bool]$Config['recoveryServices']) -or
        ($Config.Contains('enableFSLogixBackup') -and [bool]$Config['enableFSLogixBackup']) -or
        ($Config.Contains('deployFSLogixBackupVault') -and [bool]$Config['deployFSLogixBackupVault']) -or
        ($ua.Contains('recoveryServicesVaultCount') -and [decimal]$ua['recoveryServicesVaultCount'] -gt 0) -or
        ($ua.Contains('backupVaultCount') -and [decimal]$ua['backupVaultCount'] -gt 0)
    if ($backupEnabled -or ($pathKey -ine 'poc')) {
        $rps.Add('Microsoft.RecoveryServices')
        $rps.Add('Microsoft.DataProtection')
    }

    return @($rps.ToArray())
}

$script:ReservedJsonKeys = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('__proto__', 'constructor', 'prototype', 'psobject', 'psbase', 'psadapted', 'psextended', 'pstypenames'),
    [System.StringComparer]::OrdinalIgnoreCase
)

$script:ReservedLabTagKeys = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('avdops-lab-run', 'teardownDeadlineUtc', 'avdops-lab-subscription'),
    [System.StringComparer]::OrdinalIgnoreCase
)

$script:NamingRedactionScalars = @(
    'workload', 'environment', 'customToken1', 'customToken2',
    'fslogixProfileStoragePrefix', 'fslogixOfficeStoragePrefix', 'imageManagementStoragePrefix',
    'keyVaultNameOverride', 'locationAbbreviation', 'cpLocationAbbreviation', 'vmsLocationAbbreviation'
)

$script:NamingStrippedFields = @(
    'resourceTypeCodes',
    'keyVaultNameOverride',
    'fslogixProfileStoragePrefix',
    'fslogixOfficeStoragePrefix',
    'imageManagementStoragePrefix'
)

function Get-ContextForSubscription {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [hashtable]$PinnedContexts,
        [hashtable]$ReadOnlyContexts
    )
    if ($null -ne $PinnedContexts) {
        foreach ($k in $PinnedContexts.Keys) {
            if ([string]$k -ieq $SubscriptionId) { return $PinnedContexts[$k] }
        }
    }
    if ($null -ne $ReadOnlyContexts) {
        foreach ($k in $ReadOnlyContexts.Keys) {
            if ([string]$k -ieq $SubscriptionId) { return $ReadOnlyContexts[$k] }
        }
    }
    return $null
}

function Assert-WriteVsReadOnlyDisjoint {
    [CmdletBinding()]
    param(
        [string[]]$ApprovedSubscriptions = @(),
        [string[]]$ReadOnlyPlatformSubscriptions = @()
    )
    $approvedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($ApprovedSubscriptions)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) {
            [void]$approvedSet.Add($s.Trim())
        }
    }
    foreach ($ro in @($ReadOnlyPlatformSubscriptions)) {
        if (-not [string]::IsNullOrWhiteSpace($ro) -and $approvedSet.Contains($ro.Trim())) {
            throw "Subscription '$($ro.Trim())' cannot appear in both approvedSubscriptions and readOnlyPlatformSubscriptions."
        }
    }
    return $true
}

$script:ReservedWindowsNames = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        'CON', 'PRN', 'AUX', 'NUL', 'CONIN$', 'CONOUT$',
        'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
        'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
        "COM`u{00B9}", "COM`u{00B2}", "COM`u{00B3}",
        "LPT`u{00B9}", "LPT`u{00B2}", "LPT`u{00B3}"
    ),
    [System.StringComparer]::OrdinalIgnoreCase
)

$script:SupportedSchemaKeywords = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        'type', 'const', 'enum', 'required', 'properties', 'propertyNames',
        'items', 'uniqueItems', 'minItems', 'maxItems', 'maxProperties',
        'minLength', 'maxLength', 'minimum', 'exclusiveMinimum', 'maximum',
        'pattern', 'format', 'additionalProperties', 'not', 'oneOf', '$defs', '$ref',
        'allOf', 'if', 'then', 'else',
        '$schema', '$id', 'title', 'description', 'default', '$comment'
    ),
    [System.StringComparer]::Ordinal
)

function Get-RepoRootPath {
    param([string]$RepoRoot)
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        return [System.IO.Path]::GetFullPath($RepoRoot)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
}

function ConvertFrom-JsonElementInternal {
    param(
        [Parameter(Mandatory)]
        [System.Text.Json.JsonElement]$Element,
        [int]$Depth = 1,
        [int]$MaxDepth = 12
    )

    if ($Depth -gt $MaxDepth) {
        throw "JSON nesting depth exceeds maximum ($MaxDepth)."
    }

    switch ($Element.ValueKind) {
        ([System.Text.Json.JsonValueKind]::Object) {
            $dict = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
            $seenCaseInsensitive = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($prop in $Element.EnumerateObject()) {
                $key = $prop.Name
                if (-not $seenCaseInsensitive.Add($key)) {
                    throw "Duplicate JSON key detected (case-insensitive): '$key'."
                }
                if ($script:ReservedJsonKeys.Contains($key)) {
                    throw "Disallowed reserved JSON key detected: '$key'."
                }
                foreach ($ch in $key.ToCharArray()) {
                    $code = [int]$ch
                    if ($code -gt 127 -or $code -lt 0x20 -or ($code -ge 0x7F -and $code -le 0x9F)) {
                        throw 'JSON key contains disallowed non-ASCII or control character.'
                    }
                }
                $val = ConvertFrom-JsonElementInternal -Element $prop.Value -Depth ($Depth + 1) -MaxDepth $MaxDepth
                $dict[$key] = $val
            }
            return $dict
        }
        ([System.Text.Json.JsonValueKind]::Array) {
            $list = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $Element.EnumerateArray()) {
                $converted = ConvertFrom-JsonElementInternal -Element $item -Depth ($Depth + 1) -MaxDepth $MaxDepth
                $list.Add($converted)
            }
            return ,$list.ToArray()
        }
        ([System.Text.Json.JsonValueKind]::String) {
            return $Element.GetString()
        }
        ([System.Text.Json.JsonValueKind]::Number) {
            $longVal = [long]0
            if ($Element.TryGetInt64([ref]$longVal)) {
                return $longVal
            }
            $decVal = [decimal]0
            if ($Element.TryGetDecimal([ref]$decVal)) {
                return $decVal
            }
            $dblVal = $Element.GetDouble()
            if ([double]::IsNaN($dblVal) -or [double]::IsInfinity($dblVal)) {
                throw 'Non-finite JSON number rejected.'
            }
            return $dblVal
        }
        ([System.Text.Json.JsonValueKind]::True) {
            return $true
        }
        ([System.Text.Json.JsonValueKind]::False) {
            return $false
        }
        ([System.Text.Json.JsonValueKind]::Null) {
            return $null
        }
        default {
            throw "Unsupported JSON value kind: $($Element.ValueKind)"
        }
    }
}

function Read-DeployJsonSafe {
    <#
    .SYNOPSIS
    Reads and strictly parses untrusted JSON from a single FileStream or raw string.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')]
        [string]$Path,

        [Parameter(Mandatory, ParameterSetName = 'Raw')]
        [AllowEmptyString()]
        [string]$RawText,

        [int]$MaxBytes = 524288,
        [int]$MaxDepth = 12,
        [switch]$AllowBom
    )

    [byte[]]$bytes = $null
    $sourceLabel = 'raw-input'

    if ($PSCmdlet.ParameterSetName -eq 'Path') {
        $fullPath = Assert-SafeLocalPath -Path $Path -Purpose 'JsonFile'
        $sourceLabel = $fullPath
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            throw "JSON file does not exist or is not a regular file: $fullPath"
        }
        $item = Get-Item -LiteralPath $fullPath -Force
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink/reparse point JSON file: $fullPath"
        }

        $limit = $MaxBytes + 1
        $buffer = [byte[]]::new([Math]::Min(65536, $limit))
        $ms = [System.IO.MemoryStream]::new()
        $fs = $null
        try {
            $fs = [System.IO.FileStream]::new(
                $fullPath,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                [System.IO.FileShare]::Read
            )
            $totalRead = 0
            while ($true) {
                $remaining = $limit - $totalRead
                if ($remaining -le 0) { break }
                $toRead = [Math]::Min($buffer.Length, $remaining)
                $read = $fs.Read($buffer, 0, $toRead)
                if ($read -le 0) { break }
                $totalRead += $read
                if ($totalRead -gt $MaxBytes) {
                    throw "JSON input '$sourceLabel' exceeds maximum allowed size ($MaxBytes bytes)."
                }
                $ms.Write($buffer, 0, $read)
            }
            $bytes = $ms.ToArray()
        }
        finally {
            if ($null -ne $fs) { $fs.Dispose() }
            $ms.Dispose()
        }
    }
    else {
        $utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)
        $bytes = $utf8Strict.GetBytes($RawText)
        if ($bytes.Length -gt $MaxBytes) {
            throw "JSON input exceeds maximum allowed size ($MaxBytes bytes)."
        }
    }

    if (-not $AllowBom -and $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        throw "Disallowed UTF-8 BOM in JSON input '$sourceLabel'."
    }

    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    try {
        $decoded = $utf8.GetString($bytes)
    }
    catch {
        throw (Protect-DeploySecrets -InputText "Invalid UTF-8 byte sequence in JSON input '$sourceLabel'.")
    }

    if ([string]::IsNullOrWhiteSpace($decoded)) {
        throw "JSON input '$sourceLabel' is empty."
    }

    $docOpts = [System.Text.Json.JsonDocumentOptions]::new()
    $docOpts.MaxDepth = $MaxDepth
    $docOpts.CommentHandling = [System.Text.Json.JsonCommentHandling]::Disallow
    $docOpts.AllowTrailingCommas = $false

    $doc = $null
    try {
        $doc = [System.Text.Json.JsonDocument]::Parse($decoded, $docOpts)
        return ConvertFrom-JsonElementInternal -Element $doc.RootElement -Depth 1 -MaxDepth $MaxDepth
    }
    catch {
        $safeMsg = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $_.Exception.Message)
        throw "Invalid JSON in '$sourceLabel': $safeMsg"
    }
    finally {
        if ($null -ne $doc) { $doc.Dispose() }
    }
}

function Resolve-DeployContractLayout {
    param(
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    if (-not [string]::IsNullOrWhiteSpace($ContractRoot)) {
        $safeRoot = Assert-SafeLocalPath -Path $ContractRoot -Purpose 'ContractRoot'
        if (-not (Test-Path -LiteralPath $safeRoot -PathType Container)) {
            throw "ContractRoot directory does not exist: '$safeRoot'."
        }
        $rootItem = Get-Item -LiteralPath $safeRoot -Force
        if ($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink/reparse point ContractRoot directory: '$safeRoot'."
        }

        $siteDir = Join-Path $safeRoot 'site'
        $siteDeployDir = Join-Path $siteDir 'deploy'
        if (Test-Path -LiteralPath $siteDir) {
            Assert-NoReparsePointInSubtree -BasePath $safeRoot -TargetPath $siteDir
        }
        if (Test-Path -LiteralPath $siteDeployDir -PathType Container) {
            Assert-NoReparsePointInSubtree -BasePath $safeRoot -TargetPath $siteDeployDir
            $pricingDir = Join-Path $safeRoot 'data/pricing'
            if (Test-Path -LiteralPath $pricingDir) {
                Assert-NoReparsePointInSubtree -BasePath $safeRoot -TargetPath $pricingDir
            }
            $probeDir = Join-Path $safeRoot 'scripts/deploy'
            if (Test-Path -LiteralPath $probeDir) {
                Assert-NoReparsePointInSubtree -BasePath $safeRoot -TargetPath $probeDir
            }
            return [pscustomobject]@{
                Layout                 = 'repo'
                RootPath               = $safeRoot
                DeployDir              = [System.IO.Path]::GetFullPath($siteDeployDir)
                PricingDir             = [System.IO.Path]::GetFullPath($pricingDir)
                ProbeContractPath      = [System.IO.Path]::GetFullPath((Join-Path $safeRoot 'scripts/deploy/probe-contract.json'))
                IsExplicitContractRoot = $true
            }
        }

        return [pscustomobject]@{
            Layout                 = 'flat'
            RootPath               = $safeRoot
            DeployDir              = $safeRoot
            PricingDir             = $safeRoot
            ProbeContractPath      = [System.IO.Path]::GetFullPath((Join-Path $safeRoot 'probe-contract.json'))
            IsExplicitContractRoot = $true
        }
    }

    $root = Get-RepoRootPath -RepoRoot $RepoRoot
    $safeRoot = Assert-SafeLocalPath -Path $root -Purpose 'RepoRoot'
    $siteDeployDir = Join-Path $safeRoot 'site/deploy'
    if (Test-Path -LiteralPath $siteDeployDir -PathType Container) {
        return [pscustomobject]@{
            Layout                 = 'repo'
            RootPath               = $safeRoot
            DeployDir              = [System.IO.Path]::GetFullPath($siteDeployDir)
            PricingDir             = [System.IO.Path]::GetFullPath((Join-Path $safeRoot 'data/pricing'))
            ProbeContractPath      = [System.IO.Path]::GetFullPath((Join-Path $safeRoot 'scripts/deploy/probe-contract.json'))
            IsExplicitContractRoot = $false
        }
    }
    $contractsDir = Join-Path $safeRoot 'contracts'
    $contractsDeployDir = Join-Path $contractsDir 'deploy'
    if (Test-Path -LiteralPath $contractsDeployDir -PathType Container) {
        Assert-NoReparsePointInSubtree -BasePath $safeRoot -TargetPath $contractsDir
        Assert-NoReparsePointInSubtree -BasePath $safeRoot -TargetPath $contractsDeployDir
        return [pscustomobject]@{
            Layout                 = 'flat'
            RootPath               = $safeRoot
            DeployDir              = [System.IO.Path]::GetFullPath($contractsDeployDir)
            PricingDir             = [System.IO.Path]::GetFullPath($contractsDeployDir)
            ProbeContractPath      = [System.IO.Path]::GetFullPath((Join-Path $contractsDeployDir 'probe-contract.json'))
            IsExplicitContractRoot = $false
        }
    }
    return [pscustomobject]@{
        Layout                 = 'repo'
        RootPath               = $safeRoot
        DeployDir              = [System.IO.Path]::GetFullPath($siteDeployDir)
        PricingDir             = [System.IO.Path]::GetFullPath((Join-Path $safeRoot 'data/pricing'))
        ProbeContractPath      = [System.IO.Path]::GetFullPath((Join-Path $safeRoot 'scripts/deploy/probe-contract.json'))
        IsExplicitContractRoot = $false
    }
}

function Assert-DeployJsonLockValid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$LockPath,
        [string]$BaseDirectory,
        [string]$Purpose = 'E_CONTRACT_INTEGRITY'
    )

    $safeTarget = Assert-SafeLocalPath -Path $TargetPath -Purpose "$Purpose Target"
    $safeLock = Assert-SafeLocalPath -Path $LockPath -Purpose "$Purpose Lockfile"
    if (-not [string]::IsNullOrWhiteSpace($BaseDirectory) -and (Test-Path -LiteralPath $BaseDirectory -PathType Container)) {
        Assert-NoReparsePointInSubtree -BasePath $BaseDirectory -TargetPath $safeTarget
        Assert-NoReparsePointInSubtree -BasePath $BaseDirectory -TargetPath $safeLock
    }

    $hasTarget = Test-Path -LiteralPath $safeTarget -PathType Leaf
    $hasLock = Test-Path -LiteralPath $safeLock -PathType Leaf
    if (-not $hasTarget -or -not $hasLock) {
        throw "${Purpose}: '$safeTarget' and '$safeLock' must both be present."
    }

    $targetItem = Get-Item -LiteralPath $safeTarget -Force
    if ($targetItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "${Purpose}: refusing symlink/reparse point target '$safeTarget'."
    }
    $lockItem = Get-Item -LiteralPath $safeLock -Force
    if ($lockItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "${Purpose}: refusing symlink/reparse point lockfile '$safeLock'."
    }

    $lock = Read-DeployJsonSafe -Path $safeLock
    if ($lock -isnot [System.Collections.IDictionary] -or ([string]$lock['schema'] -cne 'avd-pricing-catalog-lock/v1')) {
        throw "${Purpose}: invalid lockfile schema in '$safeLock' (expected avd-pricing-catalog-lock/v1)."
    }

    $expectedSha = if ($lock.Contains('rawLfSha256')) { [string]$lock['rawLfSha256'] } else { '' }
    if ($expectedSha -cnotmatch '\Asha256:[0-9a-f]{64}\z') {
        throw "${Purpose}: lockfile '$safeLock' missing valid rawLfSha256."
    }

    $rawExpectedBytes = if ($lock.Contains('bytes')) { $lock['bytes'] } else { $null }
    if ($null -eq $rawExpectedBytes -or $rawExpectedBytes -is [bool] -or $rawExpectedBytes -is [string] -or ([decimal]$rawExpectedBytes -ne [math]::Truncate([decimal]$rawExpectedBytes)) -or [int64]$rawExpectedBytes -le 0) {
        throw "${Purpose}: lockfile '$safeLock' missing valid positive integer bytes."
    }
    $expectedBytes = [int64]$rawExpectedBytes

    $rawBytes = [System.IO.File]::ReadAllBytes($safeTarget)
    if ([System.Array]::IndexOf($rawBytes, [byte]0x0D) -ge 0) {
        throw "${Purpose}: '$safeTarget' contains CR bytes; LF-only UTF-8 required."
    }
    if ($rawBytes.LongLength -ne $expectedBytes) {
        throw "${Purpose}: '$safeTarget' byte length mismatch (actual=$($rawBytes.LongLength) lock=$expectedBytes)."
    }

    $actualHashBytes = [System.Security.Cryptography.SHA256]::HashData($rawBytes)
    $actualSha = 'sha256:' + ([System.Convert]::ToHexString($actualHashBytes)).ToLowerInvariant()
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $actualShaBytes = $utf8.GetBytes($actualSha)
    $expectedShaBytes = $utf8.GetBytes($expectedSha)
    if (-not [System.Security.Cryptography.CryptographicOperations]::FixedTimeEquals($actualShaBytes, $expectedShaBytes)) {
        throw "${Purpose}: '$safeTarget' rawLfSha256 mismatch (actual=$actualSha lock=$expectedSha)."
    }
}

function Get-DeployContract {
    [CmdletBinding()]
    param(
        [string]$RepoRoot,
        [switch]$ForceReload,
        [string]$ContractRoot
    )

    $layout = Resolve-DeployContractLayout -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $deployDir = $layout.DeployDir

    $contractPath = Join-Path $deployDir 'deploy-contract.json'
    $contractLockPath = Join-Path $deployDir 'deploy-contract.lock.json'
    $configSchemaPath = Join-Path $deployDir 'deploy-config.schema.json'
    $checkpointSchemaPath = Join-Path $deployDir 'deploy-checkpoint.schema.json'
    $handoffSchemaPath = Join-Path $deployDir 'federalavd-handoff.schema.json'
    $byoHandoffSchemaPath = Join-Path $deployDir 'byo-deployer-handoff.schema.json'
    $snapshotPath = Join-Path $deployDir 'federalavd-schema-snapshot.json'
    $pricesPath = Join-Path $deployDir 'retail-prices.snapshot.json'
    $pricesLockPath = Join-Path $deployDir 'retail-prices.lock.json'

    Assert-DeployJsonLockValid -TargetPath $contractPath -LockPath $contractLockPath -BaseDirectory $layout.RootPath -Purpose 'E_CONTRACT_INTEGRITY'
    Assert-DeployJsonLockValid -TargetPath $pricesPath -LockPath $pricesLockPath -BaseDirectory $layout.RootPath -Purpose 'E_PRICING_INTEGRITY'

    foreach ($reqFile in @($configSchemaPath, $checkpointSchemaPath, $handoffSchemaPath, $snapshotPath)) {
        if (-not (Test-Path -LiteralPath $reqFile -PathType Leaf)) {
            throw "E_CONTRACT_INTEGRITY: required contract/schema file missing: '$reqFile'."
        }
        Assert-NoReparsePointInSubtree -BasePath $layout.RootPath -TargetPath $reqFile
    }
    if (Test-Path -LiteralPath $byoHandoffSchemaPath) {
        Assert-NoReparsePointInSubtree -BasePath $layout.RootPath -TargetPath $byoHandoffSchemaPath
    }

    $cmpMode = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    if (-not $ForceReload -and $null -ne $script:CachedContractBundle -and $script:CachedContractBundle.PSObject.Properties['DeployDir'] -and [string]::Equals([string]$script:CachedContractBundle.DeployDir, $deployDir, $cmpMode)) {
        return $script:CachedContractBundle
    }

    $contract = Read-DeployJsonSafe -Path $contractPath
    $configSchema = Read-DeployJsonSafe -Path $configSchemaPath
    $checkpointSchema = Read-DeployJsonSafe -Path $checkpointSchemaPath
    $handoffSchema = Read-DeployJsonSafe -Path $handoffSchemaPath
    $byoHandoffSchema = if (Test-Path -LiteralPath $byoHandoffSchemaPath -PathType Leaf) {
        Read-DeployJsonSafe -Path $byoHandoffSchemaPath
    }
    else {
        $null
    }
    $snapshot = Read-DeployJsonSafe -Path $snapshotPath
    $retailPrices = Read-DeployJsonSafe -Path $pricesPath

    $timeoutMs = [int]$contract['safeLimits']['regexTimeoutMs']
    $compiledPatterns = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
    foreach ($entry in $contract['patterns'].GetEnumerator()) {
        $name = [string]$entry.Key
        $spec = $entry.Value
        $opts = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        if (-not [bool]$spec['caseSensitive']) {
            $opts = $opts -bor [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
        }
        $compiledPatterns[$name] = [regex]::new('\A' + [string]$spec['core'] + '\z', $opts, [timespan]::FromMilliseconds($timeoutMs))
    }

    $bundle = [pscustomobject]@{
        RepoRoot         = $layout.RootPath
        ContractRoot     = if ($layout.IsExplicitContractRoot) { $layout.RootPath } else { $null }
        ContractLayout   = $layout.Layout
        DeployDir        = $deployDir
        PricingDir       = $layout.PricingDir
        Contract         = $contract
        CompiledPatterns = $compiledPatterns
        ConfigSchema     = $configSchema
        CheckpointSchema = $checkpointSchema
        HandoffSchema    = $handoffSchema
        ByoHandoffSchema = $byoHandoffSchema
        Snapshot         = $snapshot
        RetailPrices     = $retailPrices
    }

    $script:CachedContractBundle = $bundle
    return $bundle
}

function Get-DeployContractRegex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,
        [string]$RepoRoot,
        [string]$ContractRoot
    )
    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if (-not $bundle.CompiledPatterns.Contains($Name)) {
        throw "Unknown contract pattern '$Name'."
    }
    return $bundle.CompiledPatterns[$Name]
}

function Get-ProbeContract {
    [CmdletBinding()]
    param(
        [string]$RepoRoot,
        [switch]$ForceReload,
        [string]$ContractRoot
    )

    $layout = Resolve-DeployContractLayout -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $candidate = $layout.ProbeContractPath
    if ($layout.IsExplicitContractRoot) {
        Assert-NoReparsePointInSubtree -BasePath $layout.RootPath -TargetPath $candidate
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            throw "Missing required probe-contract.json at '$candidate' for -ContractRoot '$($layout.RootPath)'."
        }
        $probeItem = Get-Item -LiteralPath $candidate -Force
        if ($probeItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink/reparse point probe-contract.json: '$candidate'."
        }
    }
    elseif ($layout.Layout -eq 'flat') {
        Assert-NoReparsePointInSubtree -BasePath $layout.RootPath -TargetPath $candidate
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            throw "Missing required probe-contract.json at '$candidate'."
        }
        $probeItem = Get-Item -LiteralPath $candidate -Force
        if ($probeItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink/reparse point probe-contract.json: '$candidate'."
        }
    }
    elseif (Test-Path -LiteralPath $candidate -PathType Leaf) {
        Assert-NoReparsePointInSubtree -BasePath $layout.RootPath -TargetPath $candidate
    }
    else {
        $candidate = Join-Path $PSScriptRoot 'probe-contract.json'
    }
    $resolvedPath = [System.IO.Path]::GetFullPath($candidate)
    $cmpMode = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    if (-not $ForceReload -and $null -ne $script:CachedProbeContract -and [string]::Equals([string]$script:CachedProbeContract.SourcePath, $resolvedPath, $cmpMode)) {
        return $script:CachedProbeContract.Contract
    }

    $probeContract = Read-DeployJsonSafe -Path $resolvedPath
    $imageSchema = [ordered]@{
        type                 = 'object'
        additionalProperties = $false
        maxProperties        = 4
        required             = @('publisher', 'offer', 'sku', 'version')
        properties           = [ordered]@{
            publisher = [ordered]@{ type = 'string'; minLength = 1; maxLength = 64; pattern = '^[A-Za-z0-9._-]+$' }
            offer     = [ordered]@{ type = 'string'; minLength = 1; maxLength = 64; pattern = '^[A-Za-z0-9._-]+$' }
            sku       = [ordered]@{ type = 'string'; minLength = 1; maxLength = 64; pattern = '^[A-Za-z0-9._-]+$' }
            version   = [ordered]@{ type = 'string'; minLength = 10; maxLength = 32; pattern = '^\d+\.\d+\.\d{8,9}$' }
        }
    }
    $cloudSchema = [ordered]@{
        type                 = 'object'
        additionalProperties = $false
        maxProperties        = 4
        required             = @('probeImage', 'privateDnsZones', 'probeTargets', 'unprobedWildcards')
        properties           = [ordered]@{
            probeImage        = $imageSchema
            privateDnsZones   = [ordered]@{
                type     = 'array'
                minItems = 1
                maxItems = 20
                items    = [ordered]@{ type = 'string'; minLength = 3; maxLength = 253; pattern = '^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$' }
            }
            probeTargets      = [ordered]@{
                type     = 'array'
                minItems = 1
                maxItems = 50
                items    = [ordered]@{
                    type                 = 'object'
                    additionalProperties = $false
                    maxProperties        = 4
                    required             = @('host', 'port', 'mode', 'severity')
                    properties           = [ordered]@{
                        host     = [ordered]@{ type = 'string'; minLength = 3; maxLength = 253; pattern = '^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$' }
                        port     = [ordered]@{ type = 'integer'; enum = @(80, 443, 1688) }
                        mode     = [ordered]@{ type = 'string'; enum = @('tls', 'tcp') }
                        severity = [ordered]@{ type = 'string'; enum = @('required', 'warn') }
                    }
                }
            }
            unprobedWildcards = [ordered]@{
                type     = 'array'
                minItems = 1
                maxItems = 20
                items    = [ordered]@{ type = 'string'; minLength = 4; maxLength = 255; pattern = '^\*\.(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$' }
            }
        }
    }
    $probeSchema = [ordered]@{
        type                 = 'object'
        additionalProperties = $false
        maxProperties        = 12
        required             = @(
            'schema', 'avdAssessRef', 'probeTtlMinutes', 'runCommandTimeoutSeconds',
            'fallbackSkus', 'osDisk', 'probeMeterDefinitions', 'skuHourlyRatesUsd',
            'capacityRestrictedFirewallRegions', 'clouds'
        )
        properties           = [ordered]@{
            schema                                = [ordered]@{ type = 'string'; const = 'federalavd-probe-contract/v1' }
            avdAssessRef                          = [ordered]@{ type = 'string'; minLength = 40; maxLength = 40; pattern = '^[0-9a-f]{40}$' }
            probeTtlMinutes                       = [ordered]@{ type = 'integer'; minimum = 1; maximum = 120 }
            runCommandTimeoutSeconds              = [ordered]@{ type = 'integer'; minimum = 30; maximum = 600 }
            fallbackSkus                          = [ordered]@{
                type     = 'array'
                minItems = 1
                maxItems = 10
                items    = [ordered]@{ type = 'string'; minLength = 4; maxLength = 49; pattern = '^Standard_[A-Za-z0-9_]{2,40}$' }
            }
            osDisk                                = [ordered]@{
                type                 = 'object'
                additionalProperties = $false
                maxProperties        = 5
                required             = @('storageAccountType', 'diskSizeGB', 'deleteOption', 'meterKey', 'hourlyDivisor')
                properties           = [ordered]@{
                    storageAccountType = [ordered]@{ type = 'string'; enum = @('StandardSSD_LRS', 'Premium_LRS') }
                    diskSizeGB         = [ordered]@{ type = 'integer'; minimum = 30; maximum = 128 }
                    deleteOption       = [ordered]@{ type = 'string'; const = 'Delete' }
                    meterKey           = [ordered]@{ type = 'string'; const = 'disk:E10_LRS' }
                    hourlyDivisor      = [ordered]@{ type = 'integer'; minimum = 1; maximum = 744 }
                }
            }
            probeMeterDefinitions                 = [ordered]@{
                type     = 'array'
                minItems = 1
                maxItems = 10
                items    = [ordered]@{ type = 'object'; maxProperties = 12 }
            }
            skuHourlyRatesUsd                     = [ordered]@{
                type                 = 'object'
                additionalProperties = $false
                maxProperties        = 2
                required             = @('commercial', 'usgov')
                properties           = [ordered]@{
                    commercial = [ordered]@{ type = 'object'; required = @('maxRegionFallbackUsd'); maxProperties = 20 }
                    usgov      = [ordered]@{ type = 'object'; required = @('maxRegionFallbackUsd'); maxProperties = 20 }
                }
            }
            capacityRestrictedFirewallRegions     = [ordered]@{
                type     = 'array'
                maxItems = 30
                items    = [ordered]@{ type = 'string'; minLength = 2; maxLength = 32; pattern = '^[a-z0-9]{2,32}$' }
            }
            capacityRestrictedFirewallRegionsNote = [ordered]@{ type = 'string'; maxLength = 512 }
            clouds                                = [ordered]@{
                type                 = 'object'
                additionalProperties = $false
                maxProperties        = 2
                required             = @('commercial', 'usgov')
                properties           = [ordered]@{
                    commercial = $cloudSchema
                    usgov      = $cloudSchema
                }
            }
        }
    }
    [void](Test-DeployJsonSchema -Data $probeContract -Schema $probeSchema -ThrowOnError)

    $script:CachedProbeContract = [pscustomobject]@{
        SourcePath = $resolvedPath
        Contract   = $probeContract
    }
    return $probeContract
}

function Test-RequiredAzCommands {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [switch]$ThrowOnMissing,
        [ValidateSet('Base', 'Tier1Preflight', 'Tier2Probe', 'Lifecycle', 'Teardown')]
        [string]$Mode = 'Base'
    )

    $moduleMap = $script:RequiredAzModuleMapByMode[$Mode]
    $missingModules = [System.Collections.Generic.List[string]]::new()
    $missingCommands = [System.Collections.Generic.List[string]]::new()
    $moduleVersions = [ordered]@{}

    $availCache = @{}
    foreach ($modName in $moduleMap.Keys) {
        $avail = @(Get-Module -ListAvailable -Name $modName -ErrorAction SilentlyContinue)
        if ($avail.Count -gt 0) {
            $top = $avail | Sort-Object Version -Descending | Select-Object -First 1
            $availCache[$modName] = $top
            $moduleVersions[$modName] = $top.Version.ToString()
        }
        else {
            $loaded = Get-Module -Name $modName -ErrorAction SilentlyContinue
            if ($loaded) {
                $availCache[$modName] = $loaded
                $moduleVersions[$modName] = $loaded.Version.ToString()
            }
            else {
                $availCache[$modName] = $null
            }
        }
    }

    foreach ($modName in $moduleMap.Keys) {
        $cmds = $moduleMap[$modName]
        $modObj = $availCache[$modName]
        $anyCmdInSession = $false

        foreach ($cmdName in $cmds) {
            $foundInSession = Get-Command -Name $cmdName -ErrorAction SilentlyContinue
            if ($null -ne $foundInSession) {
                $anyCmdInSession = $true
                continue
            }
            if ($null -ne $modObj -and $modObj.ExportedCommands -and $modObj.ExportedCommands.ContainsKey($cmdName)) {
                continue
            }
            $missingCommands.Add("$modName/$cmdName")
        }

        if ($null -eq $modObj -and -not $anyCmdInSession) {
            $missingModules.Add($modName)
        }
    }

    $ok = ($missingModules.Count -eq 0 -and $missingCommands.Count -eq 0)
    $result = [pscustomobject]@{
        Ok              = $ok
        Mode            = $Mode
        MissingModules  = @($missingModules.ToArray())
        MissingCommands = @($missingCommands.ToArray())
        ModuleVersions  = $moduleVersions
        AzCliRequired   = $false
    }

    if (-not $ok -and $ThrowOnMissing) {
        $details = @()
        if ($missingModules.Count -gt 0) { $details += "Missing modules: $($missingModules -join ', ')" }
        if ($missingCommands.Count -gt 0) { $details += "Missing commands: $($missingCommands -join ', ')" }
        throw "Required Az PowerShell modules/cmdlets for mode '$Mode' are unavailable ($($details -join '; ')). Zero az CLI dependency is used."
    }

    return $result
}

function Resolve-DeployExitCodePrecedence {
    [CmdletBinding()]
    param(
        [int]$CurrentCode = 0,
        [int]$CandidateCode = 0
    )
    # Precedence: 1 > 4 > 3 > 2 > 0
    $rank = @{ 1 = 5; 4 = 4; 3 = 3; 2 = 2; 0 = 1 }
    $curRank = if ($rank.ContainsKey($CurrentCode)) { $rank[$CurrentCode] } else { 5 }
    $candRank = if ($rank.ContainsKey($CandidateCode)) { $rank[$CandidateCode] } else { 5 }
    if ($candRank -gt $curRank) {
        return $CandidateCode
    }
    return $CurrentCode
}

#endregion

#region Path Safety, Hardened Filesystem, Logging, and Secret/Public Redaction

function Strip-ControlAndAnsi {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $noAnsi = [regex]::Replace($Text, '\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b.', '')
    $noControls = [regex]::Replace($noAnsi, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]', '')
    return [regex]::Replace($noControls, '\uDB40[\uDC00-\uDC7F]', '')
}

function Assert-SafeLocalPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Path,
        [string]$Purpose = 'Path'
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw "$Purpose path cannot be empty."
    }

    foreach ($ch in $Path.ToCharArray()) {
        $code = [int]$ch
        if ($code -lt 0x20 -or ($code -ge 0x7F -and $code -le 0x9F)) {
            throw "$Purpose path contains disallowed control characters."
        }
    }

    if ($Path.StartsWith('\\') -or $Path.StartsWith('//')) {
        throw "$Purpose rejects UNC and Windows device paths: '$Path'."
    }
    if ($Path -match '\A\\\?\?\\' -or $Path -match '\A/dev(?:/|\z)' -or $Path -match '\A/proc(?:/|\z)') {
        throw "$Purpose rejects device or pseudo-filesystem paths: '$Path'."
    }

    # Check NTFS alternate data streams (colon outside leading drive letter on Windows)
    $checkColonTarget = $Path
    if ($checkColonTarget -match '\A[A-Za-z]:(.*)$') {
        $checkColonTarget = $Matches[1]
    }
    if ($checkColonTarget.Contains(':')) {
        throw "$Purpose rejects NTFS alternate data streams or embedded colons: '$Path'."
    }

    $segments = $Path -split '[\\/]+'
    for ($i = 0; $i -lt $segments.Length; $i++) {
        $seg = $segments[$i]
        if ([string]::IsNullOrEmpty($seg)) { continue }
        if ($i -eq 0 -and $seg -match '\A[A-Za-z]:\z') { continue }
        if ($seg -match '[ .]\z') {
            throw "$Purpose rejects path segment with trailing dot or space: '$seg'."
        }
        $baseName = ($seg -split '\.')[0]
        if ($script:ReservedWindowsNames.Contains($baseName)) {
            throw "$Purpose rejects reserved Windows device name '$baseName' in path '$Path'."
        }
    }

    try {
        return [System.IO.Path]::GetFullPath($Path)
    }
    catch {
        throw "$Purpose is not a valid local filesystem path: '$Path'."
    }
}

function Test-IsOneDrivePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    foreach ($envName in @('OneDrive', 'OneDriveCommercial', 'OneDriveConsumer')) {
        $val = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($val)) {
            $norm = [System.IO.Path]::GetFullPath($val).TrimEnd('\', '/')
            if ($full.Equals($norm, [System.StringComparison]::OrdinalIgnoreCase) -or
                $full.StartsWith($norm + [IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -or
                $full.StartsWith($norm + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
    }
    if ($full -match '(?:^|[\\/])OneDrive(?:\s*-\s*[^\\/]+)?(?:[\\/]|$)') {
        return $true
    }
    return $false
}

function Resolve-ExistingAncestorWithLinks {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    param([string]$FullPath)
    $cur = [System.IO.Path]::GetFullPath($FullPath)
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    while (-not [string]::IsNullOrEmpty($cur)) {
        if (Test-Path -LiteralPath $cur) {
            $item = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
            if ($null -ne $item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                if (-not $visited.Add($cur)) { break }
                $target = $item.ResolveLinkTarget($true)
                if ($null -ne $target) {
                    $cur = [System.IO.Path]::GetFullPath($target.FullName)
                    continue
                }
            }
            return $cur
        }
        $parent = [System.IO.Path]::GetDirectoryName($cur)
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $cur) { break }
        $cur = $parent
    }
    return $null
}

function Test-IsInsideGitRepo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $full = Assert-SafeLocalPath -Path $Path -Purpose 'GitRepoCheck'
    $cur = Resolve-ExistingAncestorWithLinks -FullPath $full
    $checked = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    while (-not [string]::IsNullOrEmpty($cur) -and $checked.Add($cur)) {
        $item = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
        if ($null -ne $item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            $resolvedTarget = $item.ResolveLinkTarget($true)
            if ($null -ne $resolvedTarget) {
                $targetDir = [System.IO.Path]::GetFullPath($resolvedTarget.FullName)
                if (Test-Path -LiteralPath (Join-Path $targetDir '.git')) {
                    return $true
                }
            }
        }
        if (Test-Path -LiteralPath (Join-Path $cur '.git')) {
            return $true
        }
        $parent = [System.IO.Path]::GetDirectoryName($cur)
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $cur) { break }
        $cur = $parent
    }
    return $false
}

function Assert-NoReparsePointInSubtree {
    param(
        [string]$BasePath,
        [Parameter(Mandatory)][string]$TargetPath,
        [System.Collections.Generic.HashSet[string]]$CheckedPaths
    )
    $targetFull = [System.IO.Path]::GetFullPath($TargetPath)

    if (-not [string]::IsNullOrWhiteSpace($BasePath)) {
        $baseFull = [System.IO.Path]::GetFullPath($BasePath).TrimEnd('\', '/')
        $cur = $baseFull
        if ($null -eq $CheckedPaths -or -not $CheckedPaths.Contains($cur)) {
            if (Test-Path -LiteralPath $cur) {
                $item = Get-Item -LiteralPath $cur -Force
                if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                    throw "Refusing symlink/reparse point directory: $cur"
                }
            }
            if ($null -ne $CheckedPaths) { [void]$CheckedPaths.Add($cur) }
        }
        if ($targetFull.Length -gt $baseFull.Length -and $targetFull.StartsWith($baseFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            $rel = $targetFull.Substring($baseFull.Length).TrimStart('\', '/')
            $parts = $rel -split '[\\/]+'
            foreach ($part in $parts) {
                if ([string]::IsNullOrEmpty($part)) { continue }
                $cur = Join-Path $cur $part
                if ($null -ne $CheckedPaths -and $CheckedPaths.Contains($cur)) { continue }
                if (Test-Path -LiteralPath $cur) {
                    $it = Get-Item -LiteralPath $cur -Force
                    if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                        throw "Refusing symlink/reparse point in path: $cur"
                    }
                }
                if ($null -ne $CheckedPaths) { [void]$CheckedPaths.Add($cur) }
            }
            return
        }
    }

    # Walk every existing ancestor from root down to TargetPath WITHOUT dereferencing
    $root = [System.IO.Path]::GetPathRoot($targetFull)
    $relFromRoot = if (-not [string]::IsNullOrEmpty($root) -and $targetFull.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        $targetFull.Substring($root.Length)
    } else {
        $targetFull
    }
    $curPath = $root
    foreach ($seg in ($relFromRoot -split '[\\/]+')) {
        if ([string]::IsNullOrEmpty($seg)) { continue }
        $curPath = if ([string]::IsNullOrEmpty($curPath)) { $seg } else { Join-Path $curPath $seg }
        if (Test-Path -LiteralPath $curPath) {
            $it = Get-Item -LiteralPath $curPath -Force
            if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                if ($IsMacOS -and $curPath -in @('/var', '/tmp')) { continue }
                throw "Refusing symlink/reparse point in path: $curPath"
            }
        }
    }
}

function Test-HardenedDirectoryOwnership {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingCmdletAliases', 'ls', Justification = 'Invokes POSIX /usr/bin/ls -ldn via & ls on non-Windows hosts.')]
    param([Parameter(Mandatory)][string]$DirPath)
    $item = Get-Item -LiteralPath $DirPath -Force
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Refusing symlink/reparse point directory: $DirPath"
    }

    if ($IsWindows) {
        $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = Get-Acl -LiteralPath $DirPath
        $ownerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier])
        if ($null -eq $ownerSid -or $ownerSid.Value -ne $currentSid.Value) {
            throw "Directory '$DirPath' is not owned by the current user SID ($($currentSid.Value))."
        }
        $badSids = [System.Collections.Generic.HashSet[string]]::new([string[]]@('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545'), [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rule in $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow -and $badSids.Contains($rule.IdentityReference.Value)) {
                throw "Directory '$DirPath' has overly broad permissions for $($rule.IdentityReference.Value)."
            }
        }
    }
    else {
        $mode = [System.IO.File]::GetUnixFileMode($DirPath)
        $forbidden = [System.IO.UnixFileMode]::GroupRead -bor [System.IO.UnixFileMode]::GroupWrite -bor [System.IO.UnixFileMode]::GroupExecute -bor
                     [System.IO.UnixFileMode]::OtherRead -bor [System.IO.UnixFileMode]::OtherWrite -bor [System.IO.UnixFileMode]::OtherExecute
        if (($mode -band $forbidden) -ne 0) {
            throw "Directory '$DirPath' has non-0700 Unix permissions ($mode)."
        }
        # Verify UID matches current user using ls -ldn (portable across Linux and macOS)
        $lsOut = & ls -ldn -- $DirPath 2>$null
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($lsOut)) {
            $cols = ($lsOut.Trim() -split '\s+')
            $myUid = (& id -u).Trim()
            if ($cols.Count -ge 3 -and $myUid -match '\A\d+\z' -and $cols[2] -ne $myUid) {
                throw "Directory '$DirPath' owner UID ($($cols[2])) does not match current UID ($myUid)."
            }
        }
    }
}

function New-HardenedDirectory {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Hardened directory creation is always guarded by caller confirmation gates.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $full = Assert-SafeLocalPath -Path $Path -Purpose 'HardenedDirectory'
    Assert-NoReparsePointInSubtree -TargetPath $full

    if (Test-Path -LiteralPath $full) {
        $it = Get-Item -LiteralPath $full -Force
        if (-not $it.PSIsContainer) {
            throw "Expected directory at '$full', found regular file."
        }
        Test-HardenedDirectoryOwnership -DirPath $full
        return $full
    }

    # Build chain of missing directories from nearest existing parent down
    $toCreate = [System.Collections.Generic.Stack[string]]::new()
    $cur = $full
    while (-not (Test-Path -LiteralPath $cur)) {
        $toCreate.Push($cur)
        $parent = [System.IO.Path]::GetDirectoryName($cur)
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $cur) { break }
        $cur = $parent
    }

    while ($toCreate.Count -gt 0) {
        $dir = $toCreate.Pop()
        if ($IsWindows) {
            $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
            $adminsSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
            $ds = [System.Security.AccessControl.DirectorySecurity]::new()
            $ds.SetAccessRuleProtection($true, $false)
            $ds.SetOwner($userSid)
            $inherit = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
            $prop = [System.Security.AccessControl.PropagationFlags]::None
            $ds.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($userSid, [System.Security.AccessControl.FileSystemRights]::FullControl, $inherit, $prop, [System.Security.AccessControl.AccessControlType]::Allow))
            $ds.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($systemSid, [System.Security.AccessControl.FileSystemRights]::FullControl, $inherit, $prop, [System.Security.AccessControl.AccessControlType]::Allow))
            $ds.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($adminsSid, [System.Security.AccessControl.FileSystemRights]::FullControl, $inherit, $prop, [System.Security.AccessControl.AccessControlType]::Allow))
            $di = [System.IO.DirectoryInfo]::new($dir)
            [void][System.IO.FileSystemAclExtensions]::Create($di, $ds)
        }
        else {
            $mode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite -bor [System.IO.UnixFileMode]::UserExecute
            [void][System.IO.Directory]::CreateDirectory($dir, $mode)
        }
        Test-HardenedDirectoryOwnership -DirPath $dir
    }

    return $full
}

function Write-AtomicHardenedFile {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort stream disposal cleanup preserved verbatim from avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [string]$BaseDirectory
    )

    $full = Assert-SafeLocalPath -Path $Path -Purpose 'HardenedFile'
    $parent = [System.IO.Path]::GetDirectoryName($full)
    if ([string]::IsNullOrWhiteSpace($parent)) {
        throw "Target file '$full' has no parent directory."
    }
    [void](New-HardenedDirectory -Path $parent)

    $checkBase = if (-not [string]::IsNullOrWhiteSpace($BaseDirectory)) { $BaseDirectory } else { $parent }
    Assert-NoReparsePointInSubtree -BasePath $checkBase -TargetPath $full

    if (Test-Path -LiteralPath $full) {
        $existing = Get-Item -LiteralPath $full -Force
        if ($existing.PSIsContainer) {
            throw "Target '$full' is a directory."
        }
        if ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing to overwrite symlink/reparse point '$full'."
        }
    }

    $randSuffix = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(8)).ToLowerInvariant()
    $tmpName = ".tmp.$randSuffix.staging"
    $tmpPath = Join-Path $parent $tmpName
    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $bytes = $utf8.GetBytes($Content)

    $fs = $null
    try {
        if ($IsWindows) {
            $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
            $adminsSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
            $fsec = [System.Security.AccessControl.FileSecurity]::new()
            $fsec.SetAccessRuleProtection($true, $false)
            $fsec.SetOwner($userSid)
            $fsec.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($userSid, [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
            $fsec.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($systemSid, [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
            $fsec.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($adminsSid, [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
            $fi = [System.IO.FileInfo]::new($tmpPath)
            $fs = [System.IO.FileSystemAclExtensions]::Create(
                $fi,
                [System.IO.FileMode]::CreateNew,
                [System.Security.AccessControl.FileSystemRights]::WriteData,
                [System.IO.FileShare]::None,
                4096,
                [System.IO.FileOptions]::None,
                $fsec
            )
        }
        else {
            $opts = [System.IO.FileStreamOptions]::new()
            $opts.Mode = [System.IO.FileMode]::CreateNew
            $opts.Access = [System.IO.FileAccess]::Write
            $opts.Share = [System.IO.FileShare]::None
            $opts.UnixCreateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite
            $fs = [System.IO.FileStream]::new($tmpPath, $opts)
        }
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.Flush($true)
        $fs.Dispose()
        $fs = $null

        Assert-NoReparsePointInSubtree -BasePath $checkBase -TargetPath $full
        [System.IO.File]::Move($tmpPath, $full, $true)
    }
    catch {
        if ($null -ne $fs) {
            try { $fs.Dispose() } catch { }
        }
        if (Test-Path -LiteralPath $tmpPath) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }

    return $full
}

function Clear-StaleStagingDirs {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$OutputPath
    )

    if (-not (Test-Path -LiteralPath $OutputPath)) { return 0 }
    $removed = 0
    $entries = @(Get-ChildItem -LiteralPath $OutputPath -Force -ErrorAction SilentlyContinue)
    foreach ($entry in $entries) {
        if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
        if ($entry.Name -match '\A(?:\.staging-|staging-|\.tmp\.[0-9a-f]+\.staging\z)') {
            Remove-Item -LiteralPath $entry.FullName -Recurse -Force -ErrorAction SilentlyContinue
            $removed++
        }
    }
    return $removed
}

function Add-RunScopedMaskValue {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Value)
    if (-not [string]::IsNullOrWhiteSpace($Value) -and $Value.Length -ge 3) {
        if (-not $script:RunScopedSensitiveValues.Contains($Value)) {
            $script:RunScopedSensitiveValues.Add($Value)
        }
    }
}

function Clear-RunScopedMaskValues {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param()
    $script:RunScopedSensitiveValues.Clear()
}

function Protect-DeploySecrets {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$InputText,
        [string[]]$ExtraMaskValues = @(),
        [string[]]$PreserveHexTokens = @()
    )

    if ([string]::IsNullOrEmpty($InputText)) { return '' }
    $text = $InputText

    # Preserve non-secret digests (e.g., estimateDigest / resolvedConfigDigest) during hex scrubbing
    $preservedMap = @{}
    $pIdx = 0
    foreach ($hex in @($PreserveHexTokens)) {
        if (-not [string]::IsNullOrWhiteSpace($hex) -and $text.Contains($hex)) {
            $marker = "__AVDOPS_PRESERVE_HEX_${pIdx}__"
            $preservedMap[$marker] = $hex
            $text = $text.Replace($hex, $marker)
            $pIdx++
        }
    }

    $rxTimeout = [timespan]::FromMilliseconds(100)
    $rxCulture = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $rxIgnoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor $rxCulture

    # Strip C1, zero-width, bidi, and astral Unicode tag smuggling characters (preserve \r, \n, \t)
    $text = [regex]::Replace($text, '[\x80-\x9F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]', '', $rxCulture, $rxTimeout)
    $text = [regex]::Replace($text, '\uDB40[\uDC00-\uDC7F]', '', $rxCulture, $rxTimeout)

    # Exact run-scoped sensitive values (longest first)
    $exactList = [System.Collections.Generic.List[string]]::new()
    foreach ($v in $script:RunScopedSensitiveValues) { $exactList.Add($v) }
    foreach ($v in @($ExtraMaskValues)) {
        if (-not [string]::IsNullOrWhiteSpace($v) -and -not $exactList.Contains($v)) {
            $exactList.Add($v)
        }
    }
    $sortedExact = $exactList | Sort-Object Length -Descending
    foreach ($val in $sortedExact) {
        if ($val.Length -ge 3) {
            $text = [regex]::Replace($text, [regex]::Escape($val), '<secret>', $rxIgnoreCase, $rxTimeout)
        }
    }

    # PEM private keys (bounded to prevent O(N^2) scanning on unclosed markers)
    $text = [regex]::Replace($text, '-----BEGIN [A-Z0-9 ]{0,32}PRIVATE KEY-----[\s\S]{0,16384}?-----END [A-Z0-9 ]{0,32}PRIVATE KEY-----', '<secret>', $rxIgnoreCase, $rxTimeout)
    # JWTs
    $text = [regex]::Replace($text, '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*', '<token>', $rxCulture, $rxTimeout)
    # Cloud / VCS / SaaS provider tokens
    $text = [regex]::Replace($text, '\b(?:AKIA[0-9A-Z]{16}|(?:ghp|gho|ghu|ghs|ghr|github_pat|glpat|sk|xoxb)[_-][A-Za-z0-9_-]{10,})\b', '<token>', $rxCulture, $rxTimeout)
    # Bearer & Authorization headers
    $text = [regex]::Replace($text, '\b(Bearer\s+)(?!<)[A-Za-z0-9._~+/=-]{16,}', '$1<token>', $rxIgnoreCase, $rxTimeout)
    $text = [regex]::Replace($text, '(Authorization["'']?\s*[:=]\s*["'']?(?:Basic|Token|SAS|Digest)\s+)[^\s"'',;\}]+', '$1<token>', $rxIgnoreCase, $rxTimeout)
    # SAS query parameters (sig=, sig%3D, se=, sv=, etc.) and Azure Storage connection string prefixes
    $text = [regex]::Replace($text, '([?&](?:sig|se|sv)(?:=|%3D))(?!<)[^&\s"'']+', '$1<secret>', $rxIgnoreCase, $rxTimeout)
    $text = [regex]::Replace($text, '(DefaultEndpointsProtocol=)(?!<)[^;\s"'']+', '$1<secret>', $rxIgnoreCase, $rxTimeout)
    $text = [regex]::Replace($text, '(SharedAccessSignature\s*=\s*)(?!<)[^\s"'';\}]+', '$1<secret>', $rxIgnoreCase, $rxTimeout)
    # Escaped JSON quotes (e.g., \"password\":\"...\")
    $text = [regex]::Replace($text, '((?:SharedAccessKey|AccountKey|InstrumentationKey|clientSecret|client_secret|sasToken|sas_token|password|passwd|pwd|secret|apiKey|api_key|virtualMachineAdminUserName|virtualMachineAdminPassword|domainJoinUserPrincipalName|domainJoinUserPassword)\\?["'']?\s*[=:]\s*\\?["''])([^"''\r\n\\]+)(\\?["''])', '$1<secret>$3', $rxIgnoreCase, $rxTimeout)
    # Quoted & unquoted secret/connection string assignments
    $text = [regex]::Replace($text, '((?:SharedAccessKey|AccountKey|InstrumentationKey|clientSecret|client_secret|sasToken|sas_token|password|passwd|pwd|secret|apiKey|api_key|virtualMachineAdminUserName|virtualMachineAdminPassword|domainJoinUserPrincipalName|domainJoinUserPassword)["'']?\s*[=:]\s*)"([^"\r\n]+)"', '$1"<secret>"', $rxIgnoreCase, $rxTimeout)
    $text = [regex]::Replace($text, '((?:SharedAccessKey|AccountKey|InstrumentationKey|clientSecret|client_secret|sasToken|sas_token|password|passwd|pwd|secret|apiKey|api_key|virtualMachineAdminUserName|virtualMachineAdminPassword|domainJoinUserPrincipalName|domainJoinUserPassword)["'']?\s*[=:]\s*)''([^''\r\n]+)''', '$1''<secret>''', $rxIgnoreCase, $rxTimeout)
    $text = [regex]::Replace($text, '((?:connectionString|connection_string)["'']?\s*[=:]\s*)["'']?[^"''\r\n]+["'']?', '$1<secret>', $rxIgnoreCase, $rxTimeout)
    $text = [regex]::Replace($text, '((?:SharedAccessKey|AccountKey|InstrumentationKey|clientSecret|client_secret|sasToken|sas_token|password|passwd|pwd|secret|apiKey|api_key|virtualMachineAdminUserName|virtualMachineAdminPassword|domainJoinUserPrincipalName|domainJoinUserPassword)["'']?\s*[=:]\s*)(?!<)[^\s"'',;\}]+', '$1<secret>', $rxIgnoreCase, $rxTimeout)
    # Device codes
    $text = [regex]::Replace($text, '(enter the code\s+)[A-Z0-9]{6,12}\b', '$1<device-code>', $rxIgnoreCase, $rxTimeout)
    # Long mixed-case base64 / URL-safe base64 keys
    $text = [regex]::Replace($text, '[A-Za-z0-9+/_-]{40,}={0,2}', {
        param($m)
        $s = $m.Value
        $hasDigit = $s -match '[0-9]'
        $hasLower = $s -match '[a-z]'
        $hasUpper = $s -match '[A-Z]'
        if ($hasDigit -and $hasLower -and $hasUpper -and ($s.EndsWith('=') -or -not $s.Contains('/'))) {
            return '<secret>'
        }
        return $s
    }, $rxCulture, $rxTimeout)
    # 64+ hex secrets
    $text = [regex]::Replace($text, '\b[0-9a-f]{64,}\b', '<secret>', $rxIgnoreCase, $rxTimeout)

    foreach ($kv in $preservedMap.GetEnumerator()) {
        $text = $text.Replace($kv.Key, $kv.Value)
    }
    return $text
}

function Initialize-DeployLogger {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$OutputPath,
        [switch]$DebugRequested
    )

    if ($DebugRequested -or $DebugPreference -ne 'SilentlyContinue') {
        throw 'Cannot enable -Log while -Debug is active or $DebugPreference is not SilentlyContinue.'
    }

    $script:DebugPreference = 'SilentlyContinue'
    $script:VerbosePreference = 'SilentlyContinue'
    $script:InformationPreference = 'SilentlyContinue'

    [void](New-HardenedDirectory -Path $OutputPath)
    $logFile = Assert-SafeLocalPath -Path (Join-Path $OutputPath 'deploy.log.jsonl') -Purpose 'DeployLog'
    Assert-NoReparsePointInSubtree -BasePath $OutputPath -TargetPath $logFile

    if (Test-Path -LiteralPath $logFile) {
        $it = Get-Item -LiteralPath $logFile -Force
        if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing symlink log file '$logFile'."
        }
        Remove-Item -LiteralPath $logFile -Force
    }

    $fs = $null
    if ($IsWindows) {
        $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
        $adminsSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
        $fsec = [System.Security.AccessControl.FileSecurity]::new()
        $fsec.SetAccessRuleProtection($true, $false)
        $fsec.SetOwner($userSid)
        $fsec.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($userSid, [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
        $fsec.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($systemSid, [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
        $fsec.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($adminsSid, [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
        $fi = [System.IO.FileInfo]::new($logFile)
        $fs = [System.IO.FileSystemAclExtensions]::Create(
            $fi,
            [System.IO.FileMode]::CreateNew,
            [System.Security.AccessControl.FileSystemRights]::WriteData,
            [System.IO.FileShare]::Read,
            4096,
            [System.IO.FileOptions]::None,
            $fsec
        )
    }
    else {
        $opts = [System.IO.FileStreamOptions]::new()
        $opts.Mode = [System.IO.FileMode]::CreateNew
        $opts.Access = [System.IO.FileAccess]::Write
        $opts.Share = [System.IO.FileShare]::Read
        $opts.UnixCreateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite
        $fs = [System.IO.FileStream]::new($logFile, $opts)
    }

    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $writer = [System.IO.StreamWriter]::new($fs, $utf8)
    $writer.AutoFlush = $true
    $script:DeployLogWriter = $writer
    $script:DeployLogPath = $logFile
    return $logFile
}

function Write-DeployLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO',
        [string]$Stage = 'harness'
    )

    if ($null -eq $script:DeployLogWriter) { return }
    $cleanMsg = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $Message)
    $cleanStage = Strip-ControlAndAnsi -Text $Stage
    $entry = [ordered]@{
        tsUtc   = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        level   = $Level
        stage   = $cleanStage
        message = $cleanMsg
    }
    $line = ($entry | ConvertTo-Json -Compress -Depth 4)
    $script:DeployLogWriter.WriteLine($line)
    $script:DeployLogWriter.Flush()
}

function Close-DeployLogger {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort logger teardown preserved verbatim from avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param()
    if ($null -ne $script:DeployLogWriter) {
        try {
            $script:DeployLogWriter.Flush()
            $script:DeployLogWriter.Dispose()
        }
        catch { }
        $script:DeployLogWriter = $null
    }
}

#endregion

#region Timestamp, Semantic Resource ID, and Draft 2020-12 Schema Validator

function Test-IsoUtcTimestamp {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Value,

        [DateTimeOffset]$ReferenceUtc = [DateTimeOffset]::UtcNow,
        [switch]$RequireFuture,
        [int]$MaxDaysAhead = 0
    )

    $rx = [regex]::new('\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?Z\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
    if (-not $rx.IsMatch($Value)) {
        return [pscustomobject]@{
            Valid     = $false
            ParsedUtc = $null
            IsOverdue = $false
            Reason    = "Timestamp '$Value' does not match strict ISO-8601 UTC Z format."
        }
    }

    [string[]]$formats = @(
        'yyyy-MM-ddTHH:mm:ssZ',
        'yyyy-MM-ddTHH:mm:ss.fZ',
        'yyyy-MM-ddTHH:mm:ss.ffZ',
        'yyyy-MM-ddTHH:mm:ss.fffZ',
        'yyyy-MM-ddTHH:mm:ss.ffffZ',
        'yyyy-MM-ddTHH:mm:ss.fffffZ',
        'yyyy-MM-ddTHH:mm:ss.ffffffZ',
        'yyyy-MM-ddTHH:mm:ss.fffffffZ'
    )
    $dto = [DateTimeOffset]::MinValue
    $ok = [DateTimeOffset]::TryParseExact(
        $Value,
        $formats,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal,
        [ref]$dto
    )
    if (-not $ok) {
        return [pscustomobject]@{
            Valid     = $false
            ParsedUtc = $null
            IsOverdue = $false
            Reason    = "Timestamp '$Value' is not a valid calendar UTC date/time."
        }
    }

    $isOverdue = ($dto -le $ReferenceUtc)
    if ($RequireFuture -and $isOverdue) {
        return [pscustomobject]@{
            Valid     = $false
            ParsedUtc = $dto
            IsOverdue = $true
            Reason    = "Timestamp '$Value' must be in the future relative to $($ReferenceUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'))."
        }
    }

    if ($MaxDaysAhead -gt 0 -and $dto -gt $ReferenceUtc.AddDays($MaxDaysAhead)) {
        return [pscustomobject]@{
            Valid     = $false
            ParsedUtc = $dto
            IsOverdue = $isOverdue
            Reason    = "Timestamp '$Value' exceeds maximum $MaxDaysAhead-day horizon."
        }
    }

    return [pscustomobject]@{
        Valid     = $true
        ParsedUtc = $dto
        IsOverdue = $isOverdue
        Reason    = ''
    }
}

function Test-ArmResourceIdSemantic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ResourceId,
        [string]$ExpectedProviderAndType,
        [string[]]$ApprovedSubscriptions = @(),
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $rx = Get-DeployContractRegex -Name 'armResourceId' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if (-not $rx.IsMatch($ResourceId)) {
        throw "Invalid ARM resource ID syntax: '$ResourceId'."
    }

    $segments = $ResourceId.Trim('/') -split '/'
    foreach ($seg in $segments) {
        if ($seg -eq '..' -or $seg -eq '.') {
            throw "ARM resource ID contains disallowed path traversal segment: '$ResourceId'."
        }
    }

    if ($segments.Count -lt 4 -or $segments[0] -ine 'subscriptions' -or $segments[2] -ine 'resourceGroups') {
        throw "ARM resource ID missing subscription/resourceGroup structure: '$ResourceId'."
    }

    $subId = $segments[1]
    if ($ApprovedSubscriptions.Count -gt 0) {
        $matchSub = $ApprovedSubscriptions | Where-Object { $_ -ieq $subId }
        if (-not $matchSub) {
            throw "ARM resource ID subscription '$subId' is outside approvedSubscriptions."
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedProviderAndType)) {
        $providerIdx = -1
        for ($si = 0; $si -lt $segments.Length; $si++) {
            if ($segments[$si] -ieq 'providers') {
                $providerIdx = $si
                break
            }
        }
        if ($providerIdx -lt 4 -or ($providerIdx + 2) -ge $segments.Length) {
            throw "ARM resource ID '$ResourceId' lacks expected resource type '$ExpectedProviderAndType'."
        }
        $actualTypeParts = @($segments[$providerIdx + 1])
        for ($i = $providerIdx + 2; $i -lt $segments.Length; $i += 2) {
            $actualTypeParts += $segments[$i]
        }
        $actualType = $actualTypeParts -join '/'
        if ($actualType -ine $ExpectedProviderAndType) {
            throw "ARM resource ID '$ResourceId' has type '$actualType', expected '$ExpectedProviderAndType'."
        }
    }

    return [pscustomobject]@{
        SubscriptionId    = $subId.ToLowerInvariant()
        ResourceGroupName = $segments[3]
        ResourceName      = $segments[-1]
    }
}

function Assert-SupportedJsonSchemaInternal {
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Schema,
        [string]$Path = '#'
    )

    foreach ($key in $Schema.Keys) {
        if (-not $script:SupportedSchemaKeywords.Contains($key)) {
            throw "Unsupported JSON Schema keyword '$key' at '$Path' (fail-closed)."
        }
    }

    if ($Schema.Contains('$ref')) {
        $refVal = [string]$Schema['$ref']
        if ($refVal -notmatch '\A#/\$defs/[A-Za-z0-9._-]+\z') {
            throw "Unsupported `$ref target '$refVal' at '$Path' (only local #/`$defs/... supported)."
        }
    }

    if ($Schema.Contains('format')) {
        $fmt = [string]$Schema['format']
        if ($fmt -ne 'date-time') {
            throw "Unsupported JSON Schema format '$fmt' at '$Path'."
        }
    }

    if ($Schema.Contains('$defs') -and $Schema['$defs'] -is [System.Collections.IDictionary]) {
        foreach ($dKey in $Schema['$defs'].Keys) {
            Assert-SupportedJsonSchemaInternal -Schema $Schema['$defs'][$dKey] -Path "$Path/`$defs/$dKey"
        }
    }
    if ($Schema.Contains('properties') -and $Schema['properties'] -is [System.Collections.IDictionary]) {
        foreach ($pKey in $Schema['properties'].Keys) {
            Assert-SupportedJsonSchemaInternal -Schema $Schema['properties'][$pKey] -Path "$Path/properties/$pKey"
        }
    }
    foreach ($subKey in @('items', 'propertyNames', 'not', 'if', 'then', 'else')) {
        if ($Schema.Contains($subKey) -and $Schema[$subKey] -is [System.Collections.IDictionary]) {
            Assert-SupportedJsonSchemaInternal -Schema $Schema[$subKey] -Path "$Path/$subKey"
        }
    }
    if ($Schema.Contains('additionalProperties') -and $Schema['additionalProperties'] -is [System.Collections.IDictionary]) {
        Assert-SupportedJsonSchemaInternal -Schema $Schema['additionalProperties'] -Path "$Path/additionalProperties"
    }
    if ($Schema.Contains('allOf') -and $Schema['allOf'] -is [System.Collections.IList]) {
        $idx = 0
        foreach ($sub in $Schema['allOf']) {
            Assert-SupportedJsonSchemaInternal -Schema $sub -Path "$Path/allOf[$idx]"
            $idx++
        }
    }
    if ($Schema.Contains('oneOf') -and $Schema['oneOf'] -is [System.Collections.IList]) {
        $idx = 0
        foreach ($sub in $Schema['oneOf']) {
            Assert-SupportedJsonSchemaInternal -Schema $sub -Path "$Path/oneOf[$idx]"
            $idx++
        }
    }
}

function Test-JsonValueEqual {
    param($A, $B)
    if ($null -eq $A -and $null -eq $B) { return $true }
    if ($null -eq $A -or $null -eq $B) { return $false }
    if ($A -is [bool] -or $B -is [bool]) {
        return ($A -is [bool]) -and ($B -is [bool]) -and ($A -eq $B)
    }
    if (($A -is [int] -or $A -is [long] -or $A -is [decimal] -or $A -is [double] -or $A -is [float]) -and
        ($B -is [int] -or $B -is [long] -or $B -is [decimal] -or $B -is [double] -or $B -is [float])) {
        return ([decimal]$A -eq [decimal]$B)
    }
    if ($A -is [string] -or $B -is [string]) {
        return ($A -is [string]) -and ($B -is [string]) -and ($A -ceq $B)
    }
    if ($A -is [System.Collections.IList] -and $B -is [System.Collections.IList]) {
        if ($A.Count -ne $B.Count) { return $false }
        for ($i = 0; $i -lt $A.Count; $i++) {
            if (-not (Test-JsonValueEqual -A $A[$i] -B $B[$i])) { return $false }
        }
        return $true
    }
    if ($A -is [System.Collections.IDictionary] -and $B -is [System.Collections.IDictionary]) {
        if ($A.Count -ne $B.Count) { return $false }
        foreach ($k in $A.Keys) {
            if (-not $B.Contains($k)) { return $false }
            if (-not (Test-JsonValueEqual -A $A[$k] -B $B[$k])) { return $false }
        }
        return $true
    }
    return $false
}

function Test-JsonSchemaTypeMatch {
    param($Value, [string]$ExpectedType)
    switch ($ExpectedType) {
        'null'    { return ($null -eq $Value) }
        'boolean' { return ($Value -is [bool]) }
        'string'  { return ($Value -is [string]) }
        'array'   { return ($Value -is [System.Collections.IList]) }
        'object'  { return ($Value -is [System.Collections.IDictionary]) }
        'integer' {
            if ($Value -is [bool]) { return $false }
            if ($Value -is [int] -or $Value -is [long]) { return $true }
            if ($Value -is [decimal] -or $Value -is [double] -or $Value -is [float]) {
                $d = [decimal]$Value
                return ($d -eq [math]::Truncate($d))
            }
            return $false
        }
        'number'  {
            if ($Value -is [bool]) { return $false }
            return ($Value -is [int] -or $Value -is [long] -or $Value -is [decimal] -or $Value -is [double] -or $Value -is [float])
        }
        default { return $false }
    }
}

function Convert-EcmaPatternToDotNet {
    param([Parameter(Mandatory)][string]$Pattern)
    # In ECMA-262 without /m, ^ and $ do not match around trailing \n; convert unescaped leading ^ -> \A and unescaped trailing $ -> \z.
    $out = $Pattern
    if ($out.StartsWith('^')) {
        $out = '\A' + $out.Substring(1)
    }
    if ($out.EndsWith('$')) {
        $slashCount = 0
        for ($i = $out.Length - 2; $i -ge 0 -and $out[$i] -eq '\'; $i--) {
            $slashCount++
        }
        if (($slashCount % 2) -eq 0) {
            $out = $out.Substring(0, $out.Length - 1) + '\z'
        }
    }
    return $out
}

function Test-SchemaNodeInternal {
    param(
        $Value,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Schema,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$RootSchema,
        [string]$InstancePath = '$',
        [int]$Depth = 0,
        [System.Collections.Generic.List[string]]$Errors
    )

    if ($Depth -gt 64) {
        $Errors.Add("${InstancePath}: schema recursion limit exceeded.")
        return $false
    }

    $startErrCount = $Errors.Count

    if ($Schema.Contains('$ref')) {
        $refName = ([string]$Schema['$ref']).Substring('#/$defs/'.Length)
        if (-not $RootSchema.Contains('$defs') -or -not $RootSchema['$defs'].Contains($refName)) {
            $Errors.Add("${InstancePath}: unresolved `$ref '#/`$defs/$refName'.")
            return $false
        }
        [void](Test-SchemaNodeInternal -Value $Value -Schema $RootSchema['$defs'][$refName] -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $Errors)
    }

    if ($Schema.Contains('type')) {
        $types = if ($Schema['type'] -is [System.Collections.IList]) { @($Schema['type']) } else { @([string]$Schema['type']) }
        $matchedType = $false
        foreach ($t in $types) {
            if (Test-JsonSchemaTypeMatch -Value $Value -ExpectedType ([string]$t)) {
                $matchedType = $true
                break
            }
        }
        if (-not $matchedType) {
            $Errors.Add("${InstancePath}: expected type $($types -join '|').")
        }
    }

    if ($Schema.Contains('const')) {
        if (-not (Test-JsonValueEqual -A $Value -B $Schema['const'])) {
            $Errors.Add("${InstancePath}: value does not equal const '$($Schema['const'])'.")
        }
    }

    if ($Schema.Contains('enum')) {
        $inEnum = $false
        foreach ($opt in $Schema['enum']) {
            if (Test-JsonValueEqual -A $Value -B $opt) {
                $inEnum = $true
                break
            }
        }
        if (-not $inEnum) {
            $Errors.Add("${InstancePath}: value is not in enum.")
        }
    }

    if ($Value -is [string]) {
        $runeLen = @($Value.EnumerateRunes()).Count
        if ($Schema.Contains('minLength') -and $runeLen -lt [int]$Schema['minLength']) {
            $Errors.Add("${InstancePath}: string length $runeLen < minLength $($Schema['minLength']).")
        }
        if ($Schema.Contains('maxLength') -and $runeLen -gt [int]$Schema['maxLength']) {
            $Errors.Add("${InstancePath}: string length $runeLen > maxLength $($Schema['maxLength']).")
        }
        if ($Schema.Contains('pattern')) {
            $dnPat = Convert-EcmaPatternToDotNet -Pattern ([string]$Schema['pattern'])
            $rx = [regex]::new($dnPat, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
            if (-not $rx.IsMatch($Value)) {
                $Errors.Add("${InstancePath}: string does not match pattern.")
            }
        }
        if ($InstancePath -match '(?:\A|\.)(?:tags|requiredTagKeys)(?:\[|\.<)' -and [regex]::IsMatch($Value, '\uDB40[\uDC00-\uDC7F]', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))) {
            $Errors.Add("${InstancePath}: string contains disallowed Unicode tag character.")
        }
        if ($Schema.Contains('format') -and [string]$Schema['format'] -eq 'date-time') {
            $tsCheck = Test-IsoUtcTimestamp -Value $Value
            if (-not $tsCheck.Valid) {
                $Errors.Add("${InstancePath}: $($tsCheck.Reason)")
            }
        }
    }

    if (-not ($Value -is [bool]) -and ($Value -is [int] -or $Value -is [long] -or $Value -is [decimal] -or $Value -is [double] -or $Value -is [float])) {
        $num = [double]$Value
        if ([double]::IsNaN($num) -or [double]::IsInfinity($num)) {
            $Errors.Add("${InstancePath}: non-finite number rejected.")
        }
        else {
            if ($Schema.Contains('minimum') -and $num -lt [double]$Schema['minimum']) {
                $Errors.Add("${InstancePath}: $num < minimum $($Schema['minimum']).")
            }
            if ($Schema.Contains('exclusiveMinimum') -and $num -le [double]$Schema['exclusiveMinimum']) {
                $Errors.Add("${InstancePath}: $num <= exclusiveMinimum $($Schema['exclusiveMinimum']).")
            }
            if ($Schema.Contains('maximum') -and $num -gt [double]$Schema['maximum']) {
                $Errors.Add("${InstancePath}: $num > maximum $($Schema['maximum']).")
            }
        }
    }

    if ($Value -is [System.Collections.IList]) {
        if ($Schema.Contains('minItems') -and $Value.Count -lt [int]$Schema['minItems']) {
            $Errors.Add("${InstancePath}: array count $($Value.Count) < minItems $($Schema['minItems']).")
        }
        if ($Schema.Contains('maxItems') -and $Value.Count -gt [int]$Schema['maxItems']) {
            $Errors.Add("${InstancePath}: array count $($Value.Count) > maxItems $($Schema['maxItems']).")
        }
        if ($Schema.Contains('uniqueItems') -and [bool]$Schema['uniqueItems']) {
            $seenJson = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            for ($i = 0; $i -lt $Value.Count; $i++) {
                $canon = ConvertTo-CanonicalJson -InputObject $Value[$i]
                if (-not $seenJson.Add($canon)) {
                    $Errors.Add("${InstancePath}[$i]: duplicate item violates uniqueItems.")
                }
            }
        }
        if ($Schema.Contains('items') -and $Schema['items'] -is [System.Collections.IDictionary]) {
            for ($i = 0; $i -lt $Value.Count; $i++) {
                [void](Test-SchemaNodeInternal -Value $Value[$i] -Schema $Schema['items'] -RootSchema $RootSchema -InstancePath "${InstancePath}[$i]" -Depth ($Depth + 1) -Errors $Errors)
            }
        }
    }

    if ($Value -is [System.Collections.IDictionary]) {
        $isSensitiveMap = ($InstancePath -match '(?:\A|\.)(?:tags|namingConvention|resourceGroupOverrides)\z')
        if ($Schema.Contains('maxProperties') -and $Value.Count -gt [int]$Schema['maxProperties']) {
            $Errors.Add("${InstancePath}: object property count $($Value.Count) > maxProperties $($Schema['maxProperties']).")
        }
        if ($Schema.Contains('required')) {
            foreach ($req in $Schema['required']) {
                if (-not $Value.Contains([string]$req)) {
                    $Errors.Add("${InstancePath}: missing required property '$req'.")
                }
            }
        }
        if ($Schema.Contains('propertyNames') -and $Schema['propertyNames'] -is [System.Collections.IDictionary]) {
            $kIdx = 0
            foreach ($k in $Value.Keys) {
                $keyPathLabel = if ($isSensitiveMap) { "${InstancePath}.<key[$kIdx]>" } else { "${InstancePath}.<key:$k>" }
                [void](Test-SchemaNodeInternal -Value ([string]$k) -Schema $Schema['propertyNames'] -RootSchema $RootSchema -InstancePath $keyPathLabel -Depth ($Depth + 1) -Errors $Errors)
                $kIdx++
            }
        }
        $propsSchema = if ($Schema.Contains('properties') -and $Schema['properties'] -is [System.Collections.IDictionary]) { $Schema['properties'] } else { $null }
        $pIdx = 0
        foreach ($k in $Value.Keys) {
            $propPathLabel = if ($InstancePath -match '(?:\A|\.)tags\z') { "${InstancePath}[$pIdx]" } else { "${InstancePath}.$k" }
            if ($null -ne $propsSchema -and $propsSchema.Contains($k)) {
                [void](Test-SchemaNodeInternal -Value $Value[$k] -Schema $propsSchema[$k] -RootSchema $RootSchema -InstancePath $propPathLabel -Depth ($Depth + 1) -Errors $Errors)
            }
            elseif ($Schema.Contains('additionalProperties')) {
                $ap = $Schema['additionalProperties']
                if ($ap -is [bool] -and -not $ap) {
                    if ($isSensitiveMap) {
                        $Errors.Add("${InstancePath}: additionalProperties is false (unexpected property at index $pIdx).")
                    }
                    else {
                        $Errors.Add("${InstancePath}.${k}: additionalProperties is false (unexpected property '$k').")
                    }
                }
                elseif ($ap -is [System.Collections.IDictionary]) {
                    [void](Test-SchemaNodeInternal -Value $Value[$k] -Schema $ap -RootSchema $RootSchema -InstancePath $propPathLabel -Depth ($Depth + 1) -Errors $Errors)
                }
            }
            $pIdx++
        }
    }

    if ($Schema.Contains('not') -and $Schema['not'] -is [System.Collections.IDictionary]) {
        $notErrs = [System.Collections.Generic.List[string]]::new()
        $notPassed = Test-SchemaNodeInternal -Value $Value -Schema $Schema['not'] -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $notErrs
        if ($notPassed) {
            $Errors.Add("${InstancePath}: value matched disallowed 'not' subschema.")
        }
    }

    if ($Schema.Contains('if') -and $Schema['if'] -is [System.Collections.IDictionary]) {
        $ifErrs = [System.Collections.Generic.List[string]]::new()
        $ifPassed = Test-SchemaNodeInternal -Value $Value -Schema $Schema['if'] -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $ifErrs
        if ($ifPassed -and $Schema.Contains('then') -and $Schema['then'] -is [System.Collections.IDictionary]) {
            [void](Test-SchemaNodeInternal -Value $Value -Schema $Schema['then'] -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $Errors)
        }
        elseif (-not $ifPassed -and $Schema.Contains('else') -and $Schema['else'] -is [System.Collections.IDictionary]) {
            [void](Test-SchemaNodeInternal -Value $Value -Schema $Schema['else'] -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $Errors)
        }
    }

    if ($Schema.Contains('allOf') -and $Schema['allOf'] -is [System.Collections.IList]) {
        foreach ($subSchema in $Schema['allOf']) {
            [void](Test-SchemaNodeInternal -Value $Value -Schema $subSchema -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $Errors)
        }
    }

    if ($Schema.Contains('oneOf') -and $Schema['oneOf'] -is [System.Collections.IList]) {
        $oneOfMatches = 0
        foreach ($subSchema in $Schema['oneOf']) {
            $subErrs = [System.Collections.Generic.List[string]]::new()
            $subOk = Test-SchemaNodeInternal -Value $Value -Schema $subSchema -RootSchema $RootSchema -InstancePath $InstancePath -Depth ($Depth + 1) -Errors $subErrs
            if ($subOk) { $oneOfMatches++ }
        }
        if ($oneOfMatches -ne 1) {
            $Errors.Add("${InstancePath}: value matched $oneOfMatches 'oneOf' subschemas (expected exactly 1).")
        }
    }

    return ($Errors.Count -eq $startErrCount)
}

function Test-DeployJsonSchema {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Data,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Schema,

        [System.Collections.IDictionary]$RootSchema,

        [switch]$ThrowOnError
    )

    $root = if ($null -ne $RootSchema) { $RootSchema } else { $Schema }
    $effectiveSchema = $Schema
    if ($Data -is [System.Collections.IDictionary] -and $Schema.Contains('$id') -and ([string]$Schema['$id'] -match 'deploy-config/v2\.json$') -and $Data.Contains('schema') -and ([string]$Data['schema'] -eq 'deploy-config/v1')) {
        $effectiveSchema = [ordered]@{}
        foreach ($k in $Schema.Keys) { $effectiveSchema[$k] = $Schema[$k] }
        $propsCopy = [ordered]@{}
        foreach ($pk in $Schema['properties'].Keys) { $propsCopy[$pk] = $Schema['properties'][$pk] }
        $propsCopy['schema'] = [ordered]@{ type = 'string'; enum = @('deploy-config/v1', 'deploy-config/v2') }
        $effectiveSchema['properties'] = $propsCopy
        if ($root -eq $Schema) { $root = $effectiveSchema }
    }
    elseif ($Data -is [System.Collections.IDictionary] -and $Schema.Contains('$id') -and ([string]$Schema['$id'] -match 'deploy-checkpoint/v1\.json$') -and $Data.Contains('resolvedConfig') -and $Data['resolvedConfig'] -is [System.Collections.IDictionary] -and ([string]$Data['resolvedConfig']['schema'] -eq 'deploy-config/v1')) {
        $effectiveSchema = [ordered]@{}
        foreach ($k in $Schema.Keys) { $effectiveSchema[$k] = $Schema[$k] }
        $defsCopy = [ordered]@{}
        foreach ($dk in $Schema['$defs'].Keys) { $defsCopy[$dk] = $Schema['$defs'][$dk] }
        $dcCopy = [ordered]@{}
        foreach ($ck in $defsCopy['deployConfig'].Keys) { $dcCopy[$ck] = $defsCopy['deployConfig'][$ck] }
        $dcProps = [ordered]@{}
        foreach ($pk in $dcCopy['properties'].Keys) { $dcProps[$pk] = $dcCopy['properties'][$pk] }
        $dcProps['schema'] = [ordered]@{ type = 'string'; enum = @('deploy-config/v1', 'deploy-config/v2') }
        $dcCopy['properties'] = $dcProps
        $defsCopy['deployConfig'] = $dcCopy
        $effectiveSchema['$defs'] = $defsCopy
        if ($root -eq $Schema) { $root = $effectiveSchema }
    }
    Assert-SupportedJsonSchemaInternal -Schema $effectiveSchema -Path '#'
    if ($null -ne $RootSchema) {
        Assert-SupportedJsonSchemaInternal -Schema $RootSchema -Path '#'
    }
    $errors = [System.Collections.Generic.List[string]]::new()
    $valid = Test-SchemaNodeInternal -Value $Data -Schema $effectiveSchema -RootSchema $root -InstancePath '$' -Depth 0 -Errors $errors
    $result = [pscustomobject]@{
        Valid  = ($valid -and $errors.Count -eq 0)
        Errors = @($errors.ToArray())
    }
    if (-not $result.Valid -and $ThrowOnError) {
        $masked = Protect-DeploySecrets -InputText ($result.Errors -join '; ')
        throw "Schema validation failed: $masked"
    }
    return $result
}

function ConvertTo-CanonicalValueInternal {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [psobject] -and $null -ne $Value.PSObject -and $null -ne $Value.PSObject.BaseObject) {
        $Value = $Value.PSObject.BaseObject
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $sorted = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
        $keys = @($Value.Keys | Sort-Object -Culture ([System.Globalization.CultureInfo]::InvariantCulture) -CaseSensitive)
        foreach ($k in $keys) {
            $sorted[$k] = ConvertTo-CanonicalValueInternal -Value $Value[$k]
        }
        return $sorted
    }
    if ($Value -is [System.Collections.IList]) {
        $arr = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) {
            $arr.Add((ConvertTo-CanonicalValueInternal -Value $item))
        }
        return ,$arr.ToArray()
    }
    return $Value
}

function ConvertTo-CanonicalJson {
    [CmdletBinding()]
    param([AllowNull()]$InputObject)
    if ($null -eq $InputObject) { return 'null' }
    $canon = ConvertTo-CanonicalValueInternal -Value $InputObject
    return [System.Text.Json.JsonSerializer]::Serialize($canon, [object])
}

function Test-JcsNumberInternal {
    param($Value)
    if ($null -eq $Value -or $Value -is [bool] -or $Value -is [char]) { return $false }
    return (
        $Value -is [byte] -or $Value -is [sbyte] -or
        $Value -is [int16] -or $Value -is [uint16] -or
        $Value -is [int] -or $Value -is [uint32] -or
        $Value -is [long] -or $Value -is [uint64] -or
        $Value -is [single] -or $Value -is [double] -or $Value -is [decimal]
    )
}

function ConvertTo-AvdJcsString {
    param([AllowEmptyString()][string]$Value)
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append('"')
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        $code = [int][char]$ch
        switch ($code) {
            0x08 { [void]$sb.Append('\b'); break }
            0x09 { [void]$sb.Append('\t'); break }
            0x0A { [void]$sb.Append('\n'); break }
            0x0C { [void]$sb.Append('\f'); break }
            0x0D { [void]$sb.Append('\r'); break }
            0x22 { [void]$sb.Append('\"'); break }
            0x5C { [void]$sb.Append('\\'); break }
            default {
                if ([char]::IsHighSurrogate($ch)) {
                    if (($i + 1) -lt $Value.Length -and [char]::IsLowSurrogate($Value[$i + 1])) {
                        [void]$sb.Append($ch)
                        [void]$sb.Append($Value[$i + 1])
                        $i++
                    }
                    else {
                        throw ("Lone UTF-16 high surrogate U+{0:X4} is invalid in RFC 8785 JCS." -f $code)
                    }
                }
                elseif ([char]::IsLowSurrogate($ch)) {
                    throw ("Lone UTF-16 low surrogate U+{0:X4} is invalid in RFC 8785 JCS." -f $code)
                }
                elseif ($code -lt 0x20) {
                    [void]$sb.Append('\u' + $code.ToString('x4', [System.Globalization.CultureInfo]::InvariantCulture))
                }
                else {
                    [void]$sb.Append($ch)
                }
            }
        }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Format-AvdJcsNumber {
    param([Parameter(Mandatory)]$Value)
    if ($Value -is [bool]) { throw 'Boolean is not a JSON number.' }
    $maxSafeLong = [long]9007199254740991
    $ci = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [sbyte] -or $Value -is [uint16] -or $Value -is [uint32]) {
        $lv = [long]$Value
        if ([Math]::Abs($lv) -gt $maxSafeLong) {
            throw "Integer $lv exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        return $(if ($lv -eq 0) { '0' } else { $lv.ToString($ci) })
    }
    if ($Value -is [uint64]) {
        if ($Value -gt [uint64]9007199254740991) {
            throw "Integer $Value exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        return $(if ($Value -eq 0) { '0' } else { $Value.ToString($ci) })
    }
    if ($Value -is [decimal]) {
        if ([Math]::Truncate($Value) -eq $Value -and [Math]::Abs($Value) -gt [decimal]9007199254740991) {
            throw "Integer $Value exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        $Value = [double]$Value
    }
    $dv = [double]$Value
    if ([double]::IsNaN($dv) -or [double]::IsInfinity($dv)) {
        throw "Non-finite float '$Value' is invalid in RFC 8785 JCS."
    }
    if ($dv -eq 0.0) { return '0' }
    if ([Math]::Truncate($dv) -eq $dv) {
        if ([Math]::Abs($dv) -gt [double]$maxSafeLong) {
            throw "Integer $dv exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        return ([long]$dv).ToString($ci)
    }
    $s = $dv.ToString('R', $ci)
    if ($s -match '^(-?)([0-9]+(?:\.[0-9]+)?)[Ee]([+-]?[0-9]+)\z') {
        $sign = $Matches[1]
        $mant = $Matches[2]
        $exp = [int]$Matches[3]
        if ($mant.Contains('.')) { $mant = $mant.TrimEnd('0').TrimEnd('.') }
        if ($exp -ge -6 -and $exp -lt 21) {
            $dotIdx = $mant.IndexOf('.')
            $digits = $mant.Replace('.', '')
            $dotPos = $(if ($dotIdx -ge 0) { $dotIdx } else { $digits.Length }) + $exp
            if ($dotPos -le 0) {
                return ($sign + '0.' + ('0' * (-$dotPos)) + $digits)
            }
            if ($dotPos -ge $digits.Length) {
                return ($sign + $digits + ('0' * ($dotPos - $digits.Length)))
            }
            return ($sign + $digits.Substring(0, $dotPos) + '.' + $digits.Substring($dotPos))
        }
        $expSign = if ($exp -ge 0) { '+' } else { '' }
        return ($sign + $mant + 'e' + $expSign + $exp.ToString($ci))
    }
    if ($s.Contains('.')) { $s = $s.TrimEnd('0').TrimEnd('.') }
    return $s
}

function ConvertTo-AvdJcsJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [AllowNull()]
        [object]$InputObject
    )
    if ($null -eq $InputObject) { return 'null' }
    if ($InputObject -is [psobject] -and $null -ne $InputObject.PSObject -and $null -ne $InputObject.PSObject.BaseObject -and $InputObject.PSObject.BaseObject -isnot [pscustomobject]) {
        $InputObject = $InputObject.PSObject.BaseObject
    }
    if ($InputObject -is [bool]) { return $(if ($InputObject) { 'true' } else { 'false' }) }
    if ($InputObject -is [string]) { return (ConvertTo-AvdJcsString $InputObject) }
    if (Test-JcsNumberInternal $InputObject) { return (Format-AvdJcsNumber $InputObject) }
    if ($InputObject -is [DateTimeOffset]) {
        return (ConvertTo-AvdJcsString ($InputObject.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)))
    }
    if ($InputObject -is [datetime]) {
        return (ConvertTo-AvdJcsString ($InputObject.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)))
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $keys = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $InputObject.Keys) { $keys.Add("$k") }
        $keys.Sort([System.StringComparer]::Ordinal)
        $parts = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $keys) {
            $parts.Add((ConvertTo-AvdJcsString $k) + ':' + (ConvertTo-AvdJcsJson $InputObject[$k]))
        }
        return ('{' + ($parts -join ',') + '}')
    }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        $items = [System.Collections.Generic.List[string]]::new()
        foreach ($item in $InputObject) {
            $items.Add((ConvertTo-AvdJcsJson $item))
        }
        return ('[' + ($items -join ',') + ']')
    }
    if ($InputObject -is [psobject]) {
        $props = @($InputObject.PSObject.Properties)
        $keys = [System.Collections.Generic.List[string]]::new()
        $byName = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
        foreach ($p in $props) {
            $keys.Add($p.Name)
            $byName[$p.Name] = $p.Value
        }
        $keys.Sort([System.StringComparer]::Ordinal)
        $parts = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $keys) {
            $parts.Add((ConvertTo-AvdJcsString $k) + ':' + (ConvertTo-AvdJcsJson $byName[$k]))
        }
        return ('{' + ($parts -join ',') + '}')
    }
    throw "Unsupported type for RFC 8785 JCS serialization: $($InputObject.GetType().FullName)"
}

function Resolve-AvdJcsSortedItems {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [object[]]$Items = @()
    )
    $arr = @($Items)
    if ($arr.Count -le 1) { return $arr }
    $pairs = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $arr.Count; $i++) {
        $pairs.Add([pscustomobject]@{ Key = (ConvertTo-AvdJcsJson $arr[$i]); Val = $arr[$i] })
    }
    $cmp = [System.StringComparer]::Ordinal
    for ($i = 1; $i -lt $pairs.Count; $i++) {
        $cur = $pairs[$i]
        $j = $i - 1
        while ($j -ge 0 -and $cmp.Compare($pairs[$j].Key, $cur.Key) -gt 0) {
            $pairs[$j + 1] = $pairs[$j]
            $j--
        }
        $pairs[$j + 1] = $cur
    }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $pairs) { $out.Add($p.Val) }
    return $out.ToArray()
}

function Get-AvdJcsSha256 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [AllowNull()]
        [object]$InputObject
    )
    $jcs = ConvertTo-AvdJcsJson -InputObject $InputObject
    return ('sha256:' + (Get-Sha256Hex -Text $jcs))
}

function Get-Sha256Hex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $bytes = $utf8.GetBytes($Text)
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    return [System.Convert]::ToHexString($hash).ToLowerInvariant()
}

function Get-DeployCheckpointHmac {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$CanonicalPayload,
        [string]$KeyDirectory,
        [switch]$CreateKeyIfMissing
    )

    $dir = if ([string]::IsNullOrWhiteSpace($KeyDirectory)) {
        Join-Path ([Environment]::GetFolderPath('UserProfile')) '.avd-ops/keys'
    }
    else {
        $KeyDirectory
    }
    $keyFile = Assert-SafeLocalPath -Path (Join-Path $dir 'checkpoint-hmac.key') -Purpose 'HmacKeyFile'

    if (-not (Test-Path -LiteralPath $keyFile)) {
        if (-not $CreateKeyIfMissing) { return $null }
        [void](New-HardenedDirectory -Path $dir)
        $rawKey = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
        $hexKey = [System.Convert]::ToHexString($rawKey).ToLowerInvariant()
        [void](Write-AtomicHardenedFile -Path $keyFile -Content $hexKey -BaseDirectory $dir)
    }

    Assert-NoReparsePointInSubtree -BasePath (Split-Path -Parent $keyFile) -TargetPath $keyFile
    $hex = (Get-Content -LiteralPath $keyFile -Raw -Encoding utf8).Trim()
    $keyBytes = [System.Convert]::FromHexString($hex)
    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $msgBytes = $utf8.GetBytes($CanonicalPayload)
    $hmac = [System.Security.Cryptography.HMACSHA256]::new($keyBytes)
    try {
        return [System.Convert]::ToHexString($hmac.ComputeHash($msgBytes)).ToLowerInvariant()
    }
    finally {
        $hmac.Dispose()
    }
}

function Test-DeployCheckpointHmac {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,
        [string]$HmacKeyDirectory,
        [switch]$ThrowOnFailure
    )

    if (-not [string]::IsNullOrWhiteSpace($HmacKeyDirectory)) {
        [void](Assert-SafeLocalPath -Path $HmacKeyDirectory -Purpose 'HmacKeyDirectory')
    }

    $hexRx = [regex]::new('\A[0-9a-f]{64}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
    if (-not $CheckpointData.Contains('checkpointHmac') -or $null -eq $CheckpointData['checkpointHmac']) {
        if ($ThrowOnFailure) {
            throw 'Checkpoint HMAC verification failed: checkpointHmac is missing.'
        }
        return $false
    }

    $actualHex = [string]$CheckpointData['checkpointHmac']
    if (-not $hexRx.IsMatch($actualHex)) {
        if ($ThrowOnFailure) {
            throw 'Checkpoint HMAC verification failed: malformed checkpointHmac digest.'
        }
        return $false
    }

    $forHmac = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
    foreach ($k in $CheckpointData.Keys) {
        if ($k -ne 'checkpointHmac') {
            $forHmac[$k] = $CheckpointData[$k]
        }
    }

    $expectedHex = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $forHmac) -KeyDirectory $HmacKeyDirectory -CreateKeyIfMissing:$false
    if ([string]::IsNullOrWhiteSpace($expectedHex) -or -not $hexRx.IsMatch($expectedHex)) {
        if ($ThrowOnFailure) {
            throw 'Checkpoint HMAC verification failed: HMAC key is missing or invalid.'
        }
        return $false
    }

    $expectedBytes = [System.Convert]::FromHexString($expectedHex)
    $actualBytes = [System.Convert]::FromHexString($actualHex)
    $isValid = [System.Security.Cryptography.CryptographicOperations]::FixedTimeEquals($expectedBytes, $actualBytes)
    if (-not $isValid -and $ThrowOnFailure) {
        throw 'Checkpoint HMAC verification failed.'
    }
    return $isValid
}

#endregion

#region Public Redaction & Byte-Level Leak Gate

function Build-KnownRedactionList {
    param(
        [System.Collections.IDictionary]$Config,
        [string[]]$VirtualMachineNames = @(),
        [string[]]$TenantDomains = @(),
        [string[]]$SubscriptionDisplayNames = @(),
        [string[]]$BareResourceGroupNames = @(),
        [string[]]$ExtraKnown = @()
    )

    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $add = {
        param([string]$v)
        if (-not [string]::IsNullOrWhiteSpace($v) -and $v.Trim().Length -ge 3) {
            [void]$set.Add($v.Trim())
        }
    }

    if ($null -ne $Config) {
        & $add ([string]$Config['identifier'])
        & $add ([string]$Config['virtualMachineNamePrefix'])
        & $add ([string]$Config['labRunId'])
        if ($Config.Contains('namingConvention') -and $Config['namingConvention'] -is [System.Collections.IDictionary]) {
            $nc = $Config['namingConvention']
            foreach ($nk in $script:NamingRedactionScalars) {
                if ($nc.Contains($nk) -and $null -ne $nc[$nk]) {
                    & $add ([string]$nc[$nk])
                }
            }
        }
        if ($Config.Contains('resourceGroupOverrides') -and $Config['resourceGroupOverrides'] -is [System.Collections.IDictionary]) {
            foreach ($rv in $Config['resourceGroupOverrides'].Values) {
                if ($null -ne $rv) {
                    & $add ([string]$rv)
                }
            }
        }
        if ($Config.Contains('tags') -and $Config['tags'] -is [System.Collections.IDictionary]) {
            foreach ($tk in $Config['tags'].Keys) {
                & $add ([string]$tk)
                if ($null -ne $Config['tags'][$tk]) {
                    & $add ([string]$Config['tags'][$tk])
                }
            }
        }
        if ($Config.Contains('securityWaivers') -and $Config['securityWaivers'] -is [System.Collections.IList]) {
            foreach ($waiver in $Config['securityWaivers']) {
                if ($waiver -is [System.Collections.IDictionary]) {
                    if ($waiver.Contains('approvedBy') -and $null -ne $waiver['approvedBy']) {
                        & $add ([string]$waiver['approvedBy'])
                    }
                    if ($waiver.Contains('reason') -and $null -ne $waiver['reason']) {
                        & $add ([string]$waiver['reason'])
                    }
                }
            }
        }
    }
    & $add $env:USERNAME
    & $add ([Environment]::UserName)
    foreach ($v in @($VirtualMachineNames)) { & $add $v }
    foreach ($v in @($TenantDomains)) { & $add $v }
    foreach ($v in @($SubscriptionDisplayNames)) { & $add $v }
    foreach ($v in @($BareResourceGroupNames)) { & $add $v }
    foreach ($v in @($ExtraKnown)) { & $add $v }

    return @($set | Sort-Object Length -Descending)
}

function ConvertTo-PublicRedactedText {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Text,
        [System.Collections.IDictionary]$Config,
        [string[]]$VirtualMachineNames = @(),
        [string[]]$TenantDomains = @(),
        [string[]]$SubscriptionDisplayNames = @(),
        [string[]]$BareResourceGroupNames = @(),
        [string[]]$ExtraKnown = @(),
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    if ([string]::IsNullOrEmpty($Text)) {
        return [pscustomobject]@{
            Text                = ''
            ShortPrefixWarnings = @()
            KnownValues         = @()
        }
    }

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $dnsSuffixes = @($bundle.Contract['azureDnsSuffixes'])
    $suffixAlt = ($dnsSuffixes | ForEach-Object { [regex]::Escape([string]$_) }) -join '|'

    $known = Build-KnownRedactionList -Config $Config `
        -VirtualMachineNames $VirtualMachineNames `
        -TenantDomains $TenantDomains `
        -SubscriptionDisplayNames $SubscriptionDisplayNames `
        -BareResourceGroupNames $BareResourceGroupNames `
        -ExtraKnown $ExtraKnown

    $shortWarnings = [System.Collections.Generic.List[string]]::new()
    $warnedShort = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($kv in $known) {
        if ($kv.Length -lt 5 -and $warnedShort.Add($kv)) {
            $shortWarnings.Add("Short known identifier '$kv' (< 5 chars) uses token-boundary matching and may survive if concatenated.")
        }
    }
    if ($null -ne $Config) {
        $checkShortTerm = {
            param([string]$v)
            if (-not [string]::IsNullOrWhiteSpace($v)) {
                $tr = $v.Trim()
                if ($tr.Length -gt 0 -and $tr.Length -lt 5 -and $warnedShort.Add($tr)) {
                    $shortWarnings.Add("Short known identifier '$tr' (< 5 chars) may survive if concatenated.")
                }
            }
        }
        if ($Config.Contains('namingConvention') -and $Config['namingConvention'] -is [System.Collections.IDictionary]) {
            foreach ($nk in $script:NamingRedactionScalars) {
                if ($Config['namingConvention'].Contains($nk) -and $null -ne $Config['namingConvention'][$nk]) {
                    & $checkShortTerm ([string]$Config['namingConvention'][$nk])
                }
            }
        }
        if ($Config.Contains('resourceGroupOverrides') -and $Config['resourceGroupOverrides'] -is [System.Collections.IDictionary]) {
            foreach ($rv in $Config['resourceGroupOverrides'].Values) {
                if ($null -ne $rv) { & $checkShortTerm ([string]$rv) }
            }
        }
        if ($Config.Contains('tags') -and $Config['tags'] -is [System.Collections.IDictionary]) {
            foreach ($tk in $Config['tags'].Keys) {
                & $checkShortTerm ([string]$tk)
                if ($null -ne $Config['tags'][$tk]) { & $checkShortTerm ([string]$Config['tags'][$tk]) }
            }
        }
    }

    $maps = @{}
    $getToken = {
        param([string]$kind, [string]$rawVal)
        if (-not $maps.ContainsKey($kind)) {
            $maps[$kind] = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        }
        $m = $maps[$kind]
        if (-not $m.ContainsKey($rawVal)) {
            $m[$rawVal] = "<${kind}-$($m.Count + 1)>"
        }
        return $m[$rawVal]
    }

    $cleanInput = Strip-ControlAndAnsi -Text $Text
    $out = Protect-DeploySecrets -InputText $cleanInput
    $rxTimeout = [timespan]::FromMilliseconds(100)
    $rxCulture = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $rxIgnoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor $rxCulture

    # 1. Multi-label *.onmicrosoft.{com,us} (linear-time bounded repetition)
    $out = [regex]::Replace($out, '\b((?:[A-Za-z0-9-]{1,63}\.){1,16})(onmicrosoft\.(?:com|us))\b', {
        param($m)
        $tok = & $getToken 'tenant' $m.Groups[1].Value
        return "$tok.$($m.Groups[2].Value)"
    }, $rxIgnoreCase, $rxTimeout)

    # 2. Emails / UPNs and their non-public domains
    $emailDomains = [System.Collections.Generic.List[string]]::new()
    $publicDomains = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@('microsoft.com', 'windows.net', 'azure.com', 'azure.net', 'azure.us', 'usgovcloudapi.net', 'microsoftonline.com', 'microsoftonline.us', 'microsoft.us', 'contoso.com', 'example.com', 'github.com', 'avd-ops.dev', 'avd-ops.app'),
        [System.StringComparer]::OrdinalIgnoreCase
    )
    $out = [regex]::Replace($out, '[A-Za-z0-9._%+#-]{1,128}@((?:[A-Za-z0-9-]{1,63}\.){1,16}[A-Za-z]{2,24})\b', {
        param($m)
        $dom = $m.Groups[1].Value
        if ($dom -notmatch '(?i)onmicrosoft\.(?:com|us)$' -and -not $publicDomains.Contains($dom) -and -not $emailDomains.Contains($dom)) {
            $emailDomains.Add($dom)
        }
        return (& $getToken 'email' $m.Value)
    }, $rxCulture, $rxTimeout)
    foreach ($dom in $emailDomains) {
        $out = [regex]::Replace($out, [regex]::Escape($dom), { param($m) & $getToken 'domain' $m.Value }, $rxIgnoreCase, $rxTimeout)
    }

    # 3. Azure DNS suffixes across commercial & sovereign clouds (linear-time bounded repetition)
    if (-not [string]::IsNullOrWhiteSpace($suffixAlt)) {
        $out = [regex]::Replace($out, "\b(?:[A-Za-z0-9-]{1,63}\.){1,16}(?:$suffixAlt)\b", {
            param($m)
            return (& $getToken 'host' $m.Value)
        }, $rxIgnoreCase, $rxTimeout)
    }

    # 4. ANF mount UNC paths (\\<ip>\<volume>)
    $out = [regex]::Replace($out, '\\\\[A-Za-z0-9._-]+\\[A-Za-z0-9._$-]+', {
        param($m)
        return (& $getToken 'mount' $m.Value)
    }, $rxCulture, $rxTimeout)

    # 5. User home / workstation paths
    $out = [regex]::Replace($out, '(/Users/|/home/)([^/\s''"]+)', {
        param($m)
        if ($m.Groups[2].Value -match '\A<[a-z]+-\d+>\z') { return $m.Value }
        return $m.Groups[1].Value + (& $getToken 'user' $m.Groups[2].Value)
    }, $rxIgnoreCase, $rxTimeout)
    $out = [regex]::Replace($out, '([A-Za-z]:\\Users\\)([^\\\s"'']+)', {
        param($m)
        if ($m.Groups[2].Value -match '\A<[a-z]+-\d+>\z') { return $m.Value }
        return $m.Groups[1].Value + (& $getToken 'user' $m.Groups[2].Value)
    }, $rxIgnoreCase, $rxTimeout)

    # 6. ARM resource group and named resource segments
    $out = [regex]::Replace($out, '(/resourceGroups/)([^/\s''"]+)', {
        param($m)
        if ($m.Groups[2].Value -match '\A<[a-z]+-\d+>\z') { return $m.Value }
        return $m.Groups[1].Value + (& $getToken 'name' $m.Groups[2].Value)
    }, $rxIgnoreCase, $rxTimeout)
    $out = [regex]::Replace($out, '(/(?:hostPools|workspaces|virtualNetworks|subnets|storageAccounts|vaults|managedHSMs|dataCollectionEndpoints|dataCollectionRules|galleries|scalingPlans|automationAccounts|privateEndpoints|privateDnsZones|capacityPools|volumes|virtualMachines|roleAssignments|policyAssignments)/)([^/\s''"]+)', {
        param($m)
        if ($m.Groups[2].Value -match '\A<[a-z]+-\d+>\z') { return $m.Value }
        return $m.Groups[1].Value + (& $getToken 'name' $m.Groups[2].Value)
    }, $rxIgnoreCase, $rxTimeout)

    # 7. Known terms (excluding placeholders; token boundary for < 5 chars)
    foreach ($kv in $known) {
        if ($kv -match '@') { continue }
        $esc = [regex]::Escape($kv)
        if ($kv.Length -lt 5) {
            $out = [regex]::Replace($out, "(^|[^A-Za-z0-9])($esc)(?![A-Za-z0-9])", {
                param($m)
                return $m.Groups[1].Value + (& $getToken 'name' $m.Groups[2].Value)
            }, $rxIgnoreCase, $rxTimeout)
        }
        else {
            $out = [regex]::Replace($out, $esc, {
                param($m)
                return (& $getToken 'name' $m.Value)
            }, $rxIgnoreCase, $rxTimeout)
        }
    }

    # 8. Every GUID (NO PUBLIC_IDS exemption!)
    $out = [regex]::Replace($out, '\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', {
        param($m)
        return (& $getToken 'guid' $m.Value)
    }, $rxIgnoreCase, $rxTimeout)

    # 9. All IPv4 / CIDR (both RFC1918 private and public!)
    $out = [regex]::Replace($out, '\b(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}(?:/\d{1,2})?\b', {
        param($m)
        return (& $getToken 'ip' $m.Value)
    }, $rxCulture, $rxTimeout)

    # 10. IPv6 (including leading ::)
    $out = [regex]::Replace($out, '(?<![A-Za-z0-9:])(?:(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}|(?:[0-9a-fA-F]{1,4}:){1,7}:(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,7})?|::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,7})?)(?:/\d{1,3})?(?![A-Za-z0-9:])', {
        param($m)
        if ($m.Value -eq '::') { return $m.Value }
        return (& $getToken 'ip' $m.Value)
    }, $rxCulture, $rxTimeout)

    return [pscustomobject]@{
        Text                = $out
        ShortPrefixWarnings = @($shortWarnings.ToArray())
        KnownValues         = $known
    }
}

function Assert-PublicRedactedBytes {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte[]]$Bytes,
        [string[]]$KnownValues = @(),
        [string]$RepoRoot,
        [string]$ContextLabel = 'public-redacted',
        [string]$ContractRoot
    )

    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $text = $utf8.GetString($Bytes)
    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $dnsSuffixes = @($bundle.Contract['azureDnsSuffixes'])
    $suffixAlt = ($dnsSuffixes | ForEach-Object { [regex]::Escape([string]$_) }) -join '|'

    $violations = [System.Collections.Generic.List[string]]::new()
    $rxTimeout = [timespan]::FromMilliseconds(100)
    $rxCulture = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $rxIgnoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor $rxCulture

    if ([regex]::IsMatch($text, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', $rxCulture, $rxTimeout)) {
        $violations.Add('raw GUID survived')
    }
    if ([regex]::IsMatch($text, '[A-Za-z0-9._%+#-]{1,128}@(?:[A-Za-z0-9-]{1,63}\.){1,16}[A-Za-z]{2,24}', $rxCulture, $rxTimeout)) {
        $violations.Add('email/UPN survived')
    }
    if (-not [string]::IsNullOrWhiteSpace($suffixAlt) -and [regex]::IsMatch($text, "\b(?:[A-Za-z0-9-]{1,63}\.){1,16}(?:$suffixAlt)\b", $rxIgnoreCase, $rxTimeout)) {
        $violations.Add('Azure DNS FQDN survived')
    }
    if ([regex]::IsMatch($text, '\b(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}\b', $rxCulture, $rxTimeout)) {
        $violations.Add('IPv4 address survived')
    }
    if ([regex]::IsMatch($text, '(?<![A-Za-z0-9:])(?:(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}|(?:[0-9a-fA-F]{1,4}:){1,7}:(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,7})?|::[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,7})(?![A-Za-z0-9:])', $rxCulture, $rxTimeout)) {
        $violations.Add('IPv6 address survived')
    }
    if ([regex]::IsMatch($text, '(/Users/|/home/)(?!<[a-z]+-\d+>)[^/\s''"]+', $rxIgnoreCase, $rxTimeout) -or [regex]::IsMatch($text, '[A-Za-z]:\\Users\\(?!<[a-z]+-\d+>)[^\\\s"'']+', $rxIgnoreCase, $rxTimeout)) {
        $violations.Add('user home path survived')
    }
    if ([regex]::IsMatch($text, '\\\\[0-9a-zA-Z._-]+\\[0-9a-zA-Z._$-]+', $rxCulture, $rxTimeout)) {
        $violations.Add('ANF UNC mount survived')
    }
    if ([regex]::IsMatch($text, '-----BEGIN [A-Z0-9 ]{0,32}PRIVATE KEY-----', $rxIgnoreCase, $rxTimeout) -or
        [regex]::IsMatch($text, '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}', $rxCulture, $rxTimeout) -or
        [regex]::IsMatch($text, '\b(?:AKIA[0-9A-Z]{16}|(?:ghp|gho|ghu|ghs|ghr|github_pat|glpat|sk|xoxb)[_-][A-Za-z0-9_-]{10,})\b', $rxCulture, $rxTimeout) -or
        [regex]::IsMatch($text, '(?:[?&](?:sig|se|sv)(?:=|%3D)|AccountKey=|SharedAccessKey=|InstrumentationKey=|DefaultEndpointsProtocol=)(?!<secret>)[A-Za-z0-9%+/=_;:-]{4,}', $rxIgnoreCase, $rxTimeout) -or
        [regex]::IsMatch($text, 'SharedAccessSignature\s*=\s*(?!<secret>)\S+', $rxIgnoreCase, $rxTimeout)) {
        $violations.Add('secret/token/PEM pattern survived')
    }
    if ($text.IndexOf([char]0x1B) -ge 0 -or
        [regex]::IsMatch($text, '[\u0080-\u009F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]', $rxCulture, $rxTimeout) -or
        [regex]::IsMatch($text, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout)) {
        $violations.Add('ANSI or control/smuggling escape sequence survived')
    }
    foreach ($kv in @($KnownValues)) {
        if ([string]::IsNullOrWhiteSpace($kv) -or $kv.Length -lt 3) { continue }
        if ($kv.Length -lt 5) {
            if ([regex]::IsMatch($text, "(?<![A-Za-z0-9])$([regex]::Escape($kv))(?![A-Za-z0-9])", $rxIgnoreCase, $rxTimeout)) {
                $violations.Add("known identifier (len=$($kv.Length)) survived")
            }
        }
        elseif ($text.IndexOf($kv, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $violations.Add("known identifier (len=$($kv.Length)) survived")
        }
    }

    if ($violations.Count -gt 0) {
        throw "Final-byte public redaction gate failed for '$ContextLabel': $($violations -join '; ')."
    }
    return $true
}

#endregion

#region Hardened Azure/FederalAVD Checkout & Template Verification

function Test-FederalAvdCheckout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$FederalAvdPath,
        [string]$RepoRoot,
        [switch]$OfflineOnly,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $pinnedSha = [string]$bundle.Contract['pinnedSha40']
    $snapshot = $bundle.Snapshot

    $repoDir = Assert-SafeLocalPath -Path $FederalAvdPath -Purpose 'FederalAvdPath'
    if (-not (Test-Path -LiteralPath $repoDir -PathType Container)) {
        throw "Azure/FederalAVD checkout directory not found: $repoDir"
    }
    $dirItem = Get-Item -LiteralPath $repoDir -Force
    if ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Refusing symlink/reparse point FederalAVD checkout directory: $repoDir"
    }

    $gitEntry = Join-Path $repoDir '.git'
    if (-not (Test-Path -LiteralPath $gitEntry)) {
        throw "Missing .git directory in FederalAVD checkout: $repoDir"
    }
    $gitItem = Get-Item -LiteralPath $gitEntry -Force
    if (-not $gitItem.PSIsContainer -or ($gitItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "FederalAVD .git must be a real directory (not a gitdir file or reparse point): $gitEntry"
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
    try {
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_CONFIG_GLOBAL = $nullDev
        $env:GIT_TERMINAL_PROMPT = '0'

        $localCfg = @(& git -C $repoDir @gitBase config --local --list)
        if ($LASTEXITCODE -ne 0) { throw 'git config --local --list failed.' }
        foreach ($line in $localCfg) {
            if ($line -match '(?i)^(?:url\..*\.(?:insteadOf|pushInsteadOf)|filter\.|http\.extraHeader|http\..*proxy|include(?:if)?\.|credential\.|core\.sshCommand|core\.gitProxy|core\.askPass|alias\.)') {
                throw "Forbidden local git config detected in FederalAVD checkout: $line"
            }
        }

        $origin = (& git -C $repoDir @gitBase remote get-url origin)
        if ($LASTEXITCODE -ne 0) { throw 'git remote get-url origin failed.' }
        $originTrim = ([string]$origin).Trim()
        if ($originTrim -notmatch '\Ahttps://github\.com/Azure/FederalAVD(?:\.git)?\z') {
            throw "Unexpected FederalAVD origin remote: '$originTrim'."
        }

        $head = ([string](& git -C $repoDir @gitBase rev-parse HEAD)).Trim().ToLowerInvariant()
        if ($LASTEXITCODE -ne 0) { throw 'git rev-parse HEAD failed.' }

        if ($head -cne $pinnedSha) {
            if ($OfflineOnly) {
                throw "FederalAVD HEAD '$head' does not match pinned SHA '$pinnedSha'."
            }
            & git -C $repoDir @gitBase fetch --depth 1 origin $pinnedSha
            if ($LASTEXITCODE -ne 0) { throw "git fetch failed for $pinnedSha." }
            & git -C $repoDir @gitBase checkout --detach $pinnedSha --
            if ($LASTEXITCODE -ne 0) { throw "git checkout --detach failed for $pinnedSha." }
            $head = ([string](& git -C $repoDir @gitBase rev-parse HEAD)).Trim().ToLowerInvariant()
            if ($LASTEXITCODE -ne 0 -or $head -cne $pinnedSha) {
                throw "FederalAVD HEAD '$head' still mismatches pinned SHA '$pinnedSha' after fetch."
            }
        }

        # Check index flags (assume-unchanged 'h' / skip-worktree 'S')
        $lsFlags = @(& git -C $repoDir @gitBase ls-files -v)
        if ($LASTEXITCODE -ne 0) { throw 'git ls-files -v failed.' }
        foreach ($entry in $lsFlags) {
            if ($entry -cmatch '^[hS] ') {
                throw "Disallowed git index flag (assume-unchanged/skip-worktree) detected: $entry"
            }
        }

        # Clean working tree & ignored files under executable/template paths
        $statusGitArgs = if ($IsWindows) { @($gitBase + @('-c', 'core.autocrlf=input')) } else { $gitBase }
        $statusLines = @(& git -C $repoDir @statusGitArgs status --porcelain --ignored)
        if ($LASTEXITCODE -ne 0) { throw 'git status --porcelain --ignored failed.' }
        foreach ($st in $statusLines) {
            if ([string]::IsNullOrWhiteSpace($st)) { continue }
            if ($st -match '^!! (?:\.vscode/|\.DS_Store)$') { continue }
            throw "FederalAVD checkout is dirty or contains disallowed ignored path: $st"
        }

        # Verify blob hashes (ls-tree vs hash-object) for all .ps1, .psm1, .json, .bicep, and deployments/ files
        $treeLines = @(& git -C $repoDir @gitBase ls-tree -r $pinnedSha)
        if ($LASTEXITCODE -ne 0) { throw 'git ls-tree -r failed.' }
        $blobEntries = [System.Collections.Generic.List[pscustomobject]]::new()
        $checkedReparsePaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($tl in $treeLines) {
            if ($tl -match '^(\d+)\s+blob\s+([0-9a-f]{40})\t(.+)$') {
                $expectedBlob = $Matches[2]
                $relPath = $Matches[3]
                if ($relPath -match '\.(?:ps1|psm1|json|bicep)\z' -or $relPath.StartsWith('deployments/')) {
                    if ($relPath.StartsWith('"') -or $relPath -match '[\r\n]') {
                        throw "Disallowed quoted or multiline path in FederalAVD tree: '$relPath'."
                    }
                    $diskPath = Join-Path $repoDir $relPath
                    Assert-NoReparsePointInSubtree -BasePath $repoDir -TargetPath $diskPath -CheckedPaths $checkedReparsePaths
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
                throw "git hash-object --stdin-paths failed (exit=$LASTEXITCODE, expected=$($blobEntries.Count), got=$($rawHashes.Count))."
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
                    # Git for Windows defaults to core.autocrlf=true; because GIT_CONFIG_NOSYSTEM/GLOBAL
                    # disables that setting, hash-object hashes raw CRLF bytes unless normalized with input.
                    $normPaths = @($mismatchedIndices | ForEach-Object { $blobEntries[$_].RelPath })
                    $normHashes = @($normPaths | & git -C $repoDir @gitBase -c core.autocrlf=input hash-object --stdin-paths)
                    if ($LASTEXITCODE -ne 0 -or $normHashes.Count -ne $mismatchedIndices.Count) {
                        throw "git hash-object -c core.autocrlf=input --stdin-paths failed (exit=$LASTEXITCODE, expected=$($mismatchedIndices.Count), got=$($normHashes.Count))."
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

    # Verify template parameter snapshots against federalavd-schema-snapshot.json
    $templates = $snapshot['templates']
    $verifiedTemplates = [ordered]@{}
    foreach ($tKey in $templates.Keys) {
        $tSpec = $templates[$tKey]
        $relTemplate = [string]$tSpec['path']
        $fullTemplate = Join-Path $repoDir $relTemplate
        if (-not (Test-Path -LiteralPath $fullTemplate -PathType Leaf)) {
            throw "Missing pinned FederalAVD template '$relTemplate' in '$repoDir'."
        }
        $tplJson = Read-DeployJsonSafe -Path $fullTemplate -MaxBytes 4194304 -MaxDepth 64
        $paramsObj = if ($tplJson.Contains('parameters')) { $tplJson['parameters'] } else { @{} }
        foreach ($secName in @($tSpec['secureStringParams'])) {
            if (-not $paramsObj.Contains([string]$secName)) {
                throw "Template '$relTemplate' missing expected secureString parameter '$secName'."
            }
            if ([string]$paramsObj[$secName]['type'] -ine 'securestring') {
                throw "Template '$relTemplate' parameter '$secName' type is '$($paramsObj[$secName]['type'])', expected 'secureString'."
            }
        }
        $tplInfo = [pscustomobject]@{
            RelativePath = $relTemplate
            FullPath     = $fullTemplate
            TemplateJson = $tplJson
        }
        $verifiedTemplates[$tKey] = $tplInfo
    }

    foreach ($stKey in $bundle.Contract['stageTemplates'].Keys) {
        $stPath = [string]$bundle.Contract['stageTemplates'][$stKey]['path']
        foreach ($vEntry in @($verifiedTemplates.Values)) {
            if ($vEntry.RelativePath -eq $stPath -and -not $verifiedTemplates.Contains($stKey)) {
                $verifiedTemplates[$stKey] = $vEntry
                break
            }
        }
    }

    return [pscustomobject]@{
        Verified          = $true
        RepoDir           = $repoDir
        HeadSha           = $head
        VerifiedTemplates = $verifiedTemplates
    }
}

function Assert-TemplateSecureStringParam {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$TemplateJson,
        [Parameter(Mandatory)]
        [string]$ParameterName
    )

    if (-not $TemplateJson.Contains('parameters') -or -not ($TemplateJson['parameters'] -is [System.Collections.IDictionary])) {
        throw "Template JSON lacks 'parameters' dictionary."
    }
    $params = $TemplateJson['parameters']
    if (-not $params.Contains($ParameterName)) {
        throw "Template JSON does not declare parameter '$ParameterName'."
    }
    $paramType = [string]$params[$ParameterName]['type']
    if ($paramType -ine 'securestring') {
        throw "Refusing to pass secret for parameter '$ParameterName': pinned template type is '$paramType', expected 'secureString'."
    }
    return $true
}

#endregion

#region Az Context Pinning & Step 2 Preflight

function Initialize-DeployAzContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$LabRunId,
        [Parameter(Mandatory)]
        [string]$SubscriptionId,
        [Parameter(Mandatory)]
        [string]$TenantId,
        [Parameter(Mandatory)]
        [ValidateSet('commercial', 'usgov')]
        [string]$Cloud,
        [switch]$HeadlessDeviceCode
    )

    [void](Disable-AzContextAutosave -Scope Process -ErrorAction Stop)
    $azEnv = if ($Cloud -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
    $ctxName = "avdops-$LabRunId"

    $existing = Get-AzContext -ErrorAction SilentlyContinue
    $needsSignIn = ($null -eq $existing -or $null -eq $existing.Tenant -or $existing.Tenant.Id -ine $TenantId -or $existing.Environment.Name -cne $azEnv)
    if ($needsSignIn) {
        $connParams = @{
            Environment = $azEnv
            Tenant      = $TenantId
            ErrorAction = 'Stop'
        }
        if ($HeadlessDeviceCode) {
            $connParams['UseDeviceAuthentication'] = $true
        }
        [void](Connect-AzAccount @connParams)
    }

    $pinned = Set-AzContext -Name $ctxName -Scope Process -SubscriptionId $SubscriptionId -TenantId $TenantId -ErrorAction Stop
    Assert-PinnedAzContext -PinnedContext $pinned -ExpectedSubscriptionId $SubscriptionId -ExpectedTenantId $TenantId -ExpectedCloud $Cloud -ApprovedSubscriptions @($SubscriptionId)
    return $pinned
}

function Assert-PinnedAzContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $PinnedContext,
        [Parameter(Mandatory)]
        [string]$ExpectedSubscriptionId,
        [Parameter(Mandatory)]
        [string]$ExpectedTenantId,
        [Parameter(Mandatory)]
        [ValidateSet('commercial', 'usgov')]
        [string]$ExpectedCloud,
        [string[]]$ApprovedSubscriptions = @(),
        [string[]]$ReadOnlySubscriptions = @()
    )

    if ($null -eq $PinnedContext -or $null -eq $PinnedContext.Subscription -or $null -eq $PinnedContext.Tenant -or $null -eq $PinnedContext.Environment) {
        throw 'Pinned Azure context is missing Subscription, Tenant, or Environment.'
    }
    $azEnv = if ($ExpectedCloud -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
    if ($PinnedContext.Subscription.Id -ine $ExpectedSubscriptionId) {
        throw "Azure context subscription drift: expected '$ExpectedSubscriptionId', got '$($PinnedContext.Subscription.Id)'."
    }
    $hasApproved = ($ApprovedSubscriptions.Count -gt 0)
    $hasReadOnly = ($ReadOnlySubscriptions.Count -gt 0)
    if ($hasApproved -or $hasReadOnly) {
        $inApproved = @($ApprovedSubscriptions | Where-Object { $_ -ieq $PinnedContext.Subscription.Id }).Count -gt 0
        $inReadOnly = @($ReadOnlySubscriptions | Where-Object { $_ -ieq $PinnedContext.Subscription.Id }).Count -gt 0
        if ($inApproved -and $inReadOnly) {
            throw "Subscription '$($PinnedContext.Subscription.Id)' cannot appear in both approvedSubscriptions and readOnlyPlatformSubscriptions."
        }
        if ($hasApproved -and -not $hasReadOnly -and -not $inApproved) {
            throw "Subscription '$($PinnedContext.Subscription.Id)' is not in approvedSubscriptions."
        }
        if ($hasReadOnly -and -not $inApproved -and -not $inReadOnly) {
            throw "Subscription '$($PinnedContext.Subscription.Id)' is not in approvedSubscriptions or readOnlyPlatformSubscriptions."
        }
    }
    if ($PinnedContext.Tenant.Id -ine $ExpectedTenantId) {
        throw "Azure context tenant drift: expected '$ExpectedTenantId', got '$($PinnedContext.Tenant.Id)'."
    }
    if ($PinnedContext.Environment.Name -cne $azEnv) {
        throw "Azure context cloud mismatch: expected '$azEnv', got '$($PinnedContext.Environment.Name)'."
    }
}

function Test-IsLabSubscription {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$SubscriptionId,
        [Parameter(Mandatory)]
        $PinnedContext,
        [string]$LabSubscriptionsPath,
        [switch]$Unattended
    )

    $subLower = $SubscriptionId.ToLowerInvariant()
    $tagConfirmed = $false
    try {
        $subObj = Get-AzSubscription -SubscriptionId $SubscriptionId -DefaultProfile $PinnedContext -ErrorAction SilentlyContinue
        if ($null -ne $subObj -and $subObj.PSObject.Properties['Tags'] -and $null -ne $subObj.Tags) {
            $tagVal = $subObj.Tags['avdops-lab-subscription']
            if ($tagVal -ieq 'true') {
                $tagConfirmed = $true
            }
        }
        if (-not $tagConfirmed) {
            $tagRes = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" -DefaultProfile $PinnedContext -ErrorAction SilentlyContinue
            if ($null -ne $tagRes -and $tagRes.StatusCode -eq 200 -and -not [string]::IsNullOrWhiteSpace($tagRes.Content)) {
                $parsedTag = Read-DeployJsonSafe -RawText $tagRes.Content
                if ($parsedTag.Contains('properties') -and $parsedTag['properties'].Contains('tags') -and $parsedTag['properties']['tags']['avdops-lab-subscription'] -ieq 'true') {
                    $tagConfirmed = $true
                }
            }
        }
    }
    catch {
        $tagConfirmed = $false
    }

    if ($tagConfirmed) {
        return [pscustomobject]@{ Verified = $true; Source = 'subscription-tag' }
    }

    $localPath = if (-not [string]::IsNullOrWhiteSpace($LabSubscriptionsPath)) {
        $LabSubscriptionsPath
    }
    else {
        Join-Path ([Environment]::GetFolderPath('UserProfile')) '.avd-ops/lab-subscriptions.json'
    }
    $safeLocalPath = Assert-SafeLocalPath -Path $localPath -Purpose 'LabSubscriptionsFile'

    if (Test-Path -LiteralPath $safeLocalPath -PathType Leaf) {
        $parentDir = Split-Path -Parent $safeLocalPath
        Test-HardenedDirectoryOwnership -DirPath $parentDir
        Assert-NoReparsePointInSubtree -BasePath $parentDir -TargetPath $safeLocalPath
        $doc = Read-DeployJsonSafe -Path $safeLocalPath
        $subs = @($doc['subscriptions'])
        if ($subs | Where-Object { ([string]$_).ToLowerInvariant() -eq $subLower }) {
            return [pscustomobject]@{ Verified = $true; Source = 'local-allowlist' }
        }
    }

    if ($Unattended) {
        throw "Out-of-band isLab marker not found for subscription '$SubscriptionId' (tag avdops-lab-subscription=true or $safeLocalPath). Refusing lab-only privileges in -Unattended mode."
    }

    return [pscustomobject]@{ Verified = $false; Source = 'none' }
}

function Get-VcpuCountForVmSku {
    param([string]$VmSize)
    if ($VmSize -match '_[A-Za-z]*(\d+)') {
        return [int]$Matches[1]
    }
    return 4
}

function Get-DeployThreatRegister {
    [CmdletBinding()]
    param(
        [string]$ThreatRegisterPath,
        [System.Collections.IDictionary]$ThreatRegister,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    if ($null -ne $ThreatRegister) {
        return $ThreatRegister
    }

    if (-not [string]::IsNullOrWhiteSpace($ThreatRegisterPath)) {
        $safePath = Assert-SafeLocalPath -Path $ThreatRegisterPath -Purpose 'ThreatRegister'
        if (-not (Test-Path -LiteralPath $safePath -PathType Leaf)) {
            throw "ThreatRegisterPath does not exist: '$safePath'."
        }
        return (Read-DeployJsonSafe -Path $safePath)
    }

    $layout = Resolve-DeployContractLayout -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $candidates = @(
        (Join-Path $layout.DeployDir 'threat-register.json'),
        (Join-Path $layout.RootPath 'contracts/threat-register.json'),
        (Join-Path $layout.RootPath 'tests/deploy/fixtures/threat-register.json'),
        (Join-Path $PSScriptRoot '../../contracts/threat-register.json'),
        (Join-Path $PSScriptRoot '../../tests/deploy/fixtures/threat-register.json')
    )

    $cmpMode = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    foreach ($cand in $candidates) {
        if ([string]::IsNullOrWhiteSpace($cand)) { continue }
        $fullCand = [System.IO.Path]::GetFullPath($cand)
        if (Test-Path -LiteralPath $fullCand -PathType Leaf) {
            if ($null -ne $script:CachedThreatRegister -and $script:CachedThreatRegister.PSObject.Properties['SourcePath'] -and [string]::Equals([string]$script:CachedThreatRegister.SourcePath, $fullCand, $cmpMode)) {
                return $script:CachedThreatRegister.Register
            }
            $regDoc = Read-DeployJsonSafe -Path $fullCand
            $script:CachedThreatRegister = [pscustomobject]@{
                SourcePath = $fullCand
                Register   = $regDoc
            }
            return $regDoc
        }
    }

    return $null
}

function Test-IsMeteredSecurityControl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ControlId
    )

    if ($ControlId -in @(
        't05-avd-private-link-hub-peered',
        't12-deny-session-host-east-west-egress',
        't15-storage-disable-public-network',
        't16-narrow-vhd-exclusions-telemetry',
        't17-immutable-rsv-backups',
        'caf-audit-retention-gate'
    )) {
        return $true
    }
    return ($ControlId -match '(?i)(monitor|private-link|hsm|backup|audit-retention|public-network)')
}

function Resolve-DeployCloudParity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Cloud,

        [string]$AzureCloud = '',

        [string]$GraphCloud = ''
    )

    $normCloud = ([string]$Cloud).Trim().ToLowerInvariant()
    $normAz = ([string]$AzureCloud).Trim().ToLowerInvariant()
    $normGr = ([string]$GraphCloud).Trim().ToLowerInvariant()

    $secretAliases = @('secret', 'topsecret', 'top-secret', 'not_supported', 'ussec', 'usnat')
    if (($secretAliases -contains $normCloud) -or ($secretAliases -contains $normAz) -or ($secretAliases -contains $normGr)) {
        return [pscustomobject]@{
            Cloud            = $Cloud
            AzureCloud       = 'not_supported'
            GraphCloud       = 'not_supported'
            AzureCheckStatus = 'blocked'
            GraphCheckStatus = 'blocked'
            FailClosed       = $true
            Note             = 'not publicly documented -- verify with Microsoft account team'
        }
    }

    if ($normAz -eq 'azure-dod' -or $normGr -eq 'm365-dod') {
        $effAzDod = if (-not [string]::IsNullOrWhiteSpace($normAz)) { $normAz } else { 'azure-dod' }
        $effGrDod = if ([string]::IsNullOrWhiteSpace($normGr)) { 'unknown' } else { $normGr }
        $grStatusDod = if ($effGrDod -eq 'm365-dod') { 'evaluate' } elseif ($effGrDod -eq 'none') { 'skipped' } else { 'unknown' }
        $failClosedDod = ($grStatusDod -eq 'unknown')
        $noteDod = if ($failClosedDod) { 'graphCloud omitted or unsupported for azure-dod deployment; failing closed to "unknown" for all Graph/Entra/Intune checks.' } else { 'Evaluate Azure checks against azure-dod and Graph checks against m365-dod.' }
        return [pscustomobject]@{
            Cloud            = $Cloud
            AzureCloud       = $effAzDod
            GraphCloud       = $effGrDod
            AzureCheckStatus = 'evaluate'
            GraphCheckStatus = $grStatusDod
            FailClosed       = $failClosedDod
            Note             = $noteDod
        }
    }

    if ($normCloud -eq 'commercial') {
        $effAzCom = if ([string]::IsNullOrWhiteSpace($normAz)) { 'commercial' } else { $normAz }
        $effGrCom = if ([string]::IsNullOrWhiteSpace($normGr)) { 'commercial' } else { $normGr }
        if ($effAzCom -ne 'commercial' -or ($effGrCom -notin @('commercial', 'none'))) {
            return [pscustomobject]@{
                Cloud            = $Cloud
                AzureCloud       = $effAzCom
                GraphCloud       = 'unknown'
                AzureCheckStatus = if ($effAzCom -eq 'commercial') { 'evaluate' } else { 'unknown' }
                GraphCheckStatus = 'unknown'
                FailClosed       = $true
                Note             = 'Mismatched azureCloud/graphCloud override for commercial cloud; failing closed to "unknown".'
            }
        }
        $grStatusCom = if ($effGrCom -eq 'none') { 'skipped' } else { 'evaluate' }
        return [pscustomobject]@{
            Cloud            = $Cloud
            AzureCloud       = 'commercial'
            GraphCloud       = $effGrCom
            AzureCheckStatus = 'evaluate'
            GraphCheckStatus = $grStatusCom
            FailClosed       = $false
            Note             = 'Evaluate Azure + Graph checks against commercial profiles.'
        }
    }

    if ($normCloud -eq 'usgov') {
        $effAzGov = if ([string]::IsNullOrWhiteSpace($normAz)) { 'azure-usgov' } else { $normAz }
        if ($effAzGov -ne 'azure-usgov') {
            return [pscustomobject]@{
                Cloud            = $Cloud
                AzureCloud       = 'unknown'
                GraphCloud       = 'unknown'
                AzureCheckStatus = 'unknown'
                GraphCheckStatus = 'unknown'
                FailClosed       = $true
                Note             = "Unsupported azureCloud '$effAzGov' for usgov deployment; failing closed."
            }
        }
        if ([string]::IsNullOrWhiteSpace($normGr)) {
            return [pscustomobject]@{
                Cloud            = $Cloud
                AzureCloud       = 'azure-usgov'
                GraphCloud       = 'unknown'
                AzureCheckStatus = 'evaluate'
                GraphCheckStatus = 'unknown'
                FailClosed       = $true
                Note             = 'graphCloud omitted for usgov deployment; failing closed to "unknown" for all Graph/Entra/Intune checks.'
            }
        }
        if ($normGr -eq 'm365-gcch') {
            return [pscustomobject]@{
                Cloud            = $Cloud
                AzureCloud       = 'azure-usgov'
                GraphCloud       = 'm365-gcch'
                AzureCheckStatus = 'evaluate'
                GraphCheckStatus = 'evaluate'
                FailClosed       = $false
                Note             = 'Evaluate Azure checks against azure-usgov and Graph checks against m365-gcch.'
            }
        }
        if ($normGr -eq 'none') {
            return [pscustomobject]@{
                Cloud            = $Cloud
                AzureCloud       = 'azure-usgov'
                GraphCloud       = 'none'
                AzureCheckStatus = 'evaluate'
                GraphCheckStatus = 'skipped'
                FailClosed       = $false
                Note             = 'Evaluate Azure checks against azure-usgov; Graph checks skipped (graphCloud=none).'
            }
        }
        return [pscustomobject]@{
            Cloud            = $Cloud
            AzureCloud       = 'azure-usgov'
            GraphCloud       = 'unknown'
            AzureCheckStatus = 'evaluate'
            GraphCheckStatus = 'unknown'
            FailClosed       = $true
            Note             = "Unsupported graphCloud '$normGr' for usgov deployment; failing closed to 'unknown'."
        }
    }

    return [pscustomobject]@{
        Cloud            = $Cloud
        AzureCloud       = 'unknown'
        GraphCloud       = 'unknown'
        AzureCheckStatus = 'unknown'
        GraphCheckStatus = 'unknown'
        FailClosed       = $true
        Note             = "Unrecognized cloud '$Cloud'; failing closed."
    }
}

function Test-DeploySecurityWaivers {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Validates the securityWaivers[] array in deploy-config/v2')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,

        [string]$ExpectedSubscriptionId,

        [string]$ExpectedCloud,

        [string]$ThreatRegisterPath,

        [System.Collections.IDictionary]$ThreatRegister,

        [string]$RepoRoot,

        [string]$ContractRoot,

        [switch]$ThrowOnError
    )

    $nowUtcNorm = $NowUtc.ToUniversalTime()
    $boundSub = if ($Config.Contains('targetSubscriptionId') -and $null -ne $Config['targetSubscriptionId']) {
        ([string]$Config['targetSubscriptionId']).Trim().ToLowerInvariant()
    } else { '' }
    $boundCloud = if ($Config.Contains('cloud') -and $null -ne $Config['cloud']) {
        ([string]$Config['cloud']).Trim()
    } else { '' }

    $errors = [System.Collections.Generic.List[string]]::new()
    $errorTags = [System.Collections.Generic.List[string]]::new()
    $addErr = {
        param([string]$Tag, [string]$Message)
        $errors.Add($Message)
        if (-not $errorTags.Contains($Tag)) {
            $errorTags.Add($Tag)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedSubscriptionId) -and $boundSub -ine $ExpectedSubscriptionId.Trim()) {
        & $addErr 'scope_mismatch' "Waiver scope binding mismatch: config targetSubscriptionId '$boundSub' does not match expected '$ExpectedSubscriptionId'."
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCloud) -and $boundCloud -cne $ExpectedCloud.Trim()) {
        & $addErr 'scope_mismatch' "Waiver scope binding mismatch: config cloud '$boundCloud' does not match expected '$ExpectedCloud'."
    }

    $activeWaivers = [System.Collections.Generic.List[object]]::new()
    $waivedControlIds = [System.Collections.Generic.List[string]]::new()
    $meteredControlIds = [System.Collections.Generic.List[string]]::new()

    $hasWaivers = $Config.Contains('securityWaivers') -and $null -ne $Config['securityWaivers']
    if (-not $hasWaivers) {
        $emptyRes = [pscustomobject]@{
            Valid                   = ($errors.Count -eq 0)
            Errors                  = @($errors.ToArray())
            ErrorTags               = @($errorTags.ToArray())
            ActiveWaivers           = @()
            WaivedControlIds        = @()
            MeteredWaiverControlIds = @()
            BoundSubscriptionId     = $boundSub
            BoundCloud              = $boundCloud
            EvaluatedAtUtc          = $nowUtcNorm.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        if (-not $emptyRes.Valid -and $ThrowOnError) {
            $maskedEmpty = Protect-DeploySecrets -InputText ($emptyRes.Errors -join '; ')
            throw "Security waiver validation failed [$($emptyRes.ErrorTags -join ',')]: $maskedEmpty"
        }
        return $emptyRes
    }

    $rawWaivers = $Config['securityWaivers']
    if ($rawWaivers -isnot [System.Collections.IList]) {
        & $addErr 'schema' 'securityWaivers must be an array.'
        $badTypeRes = [pscustomobject]@{
            Valid                   = $false
            Errors                  = @($errors.ToArray())
            ErrorTags               = @($errorTags.ToArray())
            ActiveWaivers           = @()
            WaivedControlIds        = @()
            MeteredWaiverControlIds = @()
            BoundSubscriptionId     = $boundSub
            BoundCloud              = $boundCloud
            EvaluatedAtUtc          = $nowUtcNorm.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        if ($ThrowOnError) {
            throw "Security waiver validation failed [$($badTypeRes.ErrorTags -join ',')]: $($badTypeRes.Errors -join '; ')"
        }
        return $badTypeRes
    }

    if ($rawWaivers.Count -gt 25) {
        & $addErr 'schema' "securityWaivers count ($($rawWaivers.Count)) exceeds maximum 25."
    }

    if ($rawWaivers.Count -eq 0) {
        $zeroRes = [pscustomobject]@{
            Valid                   = ($errors.Count -eq 0)
            Errors                  = @($errors.ToArray())
            ErrorTags               = @($errorTags.ToArray())
            ActiveWaivers           = @()
            WaivedControlIds        = @()
            MeteredWaiverControlIds = @()
            BoundSubscriptionId     = $boundSub
            BoundCloud              = $boundCloud
            EvaluatedAtUtc          = $nowUtcNorm.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        if (-not $zeroRes.Valid -and $ThrowOnError) {
            $maskedZero = Protect-DeploySecrets -InputText ($zeroRes.Errors -join '; ')
            throw "Security waiver validation failed [$($zeroRes.ErrorTags -join ',')]: $maskedZero"
        }
        return $zeroRes
    }

    if ([string]::IsNullOrWhiteSpace($boundSub) -or [string]::IsNullOrWhiteSpace($boundCloud)) {
        & $addErr 'scope_mismatch' 'Active securityWaivers require enclosing deploy-config targetSubscriptionId and cloud.'
    }

    $c38Map = [System.Collections.Generic.Dictionary[string, bool]]::new([System.StringComparer]::Ordinal)
    $regDoc = Get-DeployThreatRegister -ThreatRegisterPath $ThreatRegisterPath -ThreatRegister $ThreatRegister -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if ($null -ne $regDoc -and $regDoc.Contains('threats') -and $regDoc['threats'] -is [System.Collections.IList]) {
        foreach ($threat in $regDoc['threats']) {
            if ($threat -isnot [System.Collections.IDictionary] -or -not $threat.Contains('id') -or -not $threat.Contains('controls')) { continue }
            $tIdKey = ([string]$threat['id']).Trim()
            foreach ($ctrl in @($threat['controls'])) {
                if ($ctrl -isnot [System.Collections.IDictionary] -or -not $ctrl.Contains('controlId')) { continue }
                $cIdKey = ([string]$ctrl['controlId']).Trim()
                $isWaivable = ($ctrl.Contains('waivable') -and $ctrl['waivable'] -eq $true)
                $c38Map["${tIdKey}|${cIdKey}"] = $isWaivable
            }
        }
    }
    else {
        foreach ($kv in $script:EmbeddedC38ControlMap.GetEnumerator()) {
            $c38Map[[string]$kv.Key] = [bool]$kv.Value
        }
    }

    $rxTimeout = [timespan]::FromMilliseconds(100)
    $rxOpts = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $controlIdRx = [regex]::new('\A[A-Za-z0-9._-]{1,64}\z', $rxOpts, $rxTimeout)
    $threatIdRx = [regex]::new('\AAVD-T\d{2}\z', $rxOpts, $rxTimeout)
    $approvedByRx = [regex]::new('\A[a-z0-9][a-z0-9._-]{1,63}\z', $rxOpts, $rxTimeout)
    $allowedKeys = [string[]]@('controlId', 'threatId', 'reason', 'issuedUtc', 'expiresUtc', 'approvedBy')
    $seenPairs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

    for ($idx = 0; $idx -lt $rawWaivers.Count; $idx++) {
        $item = $rawWaivers[$idx]
        if ($item -isnot [System.Collections.IDictionary]) {
            & $addErr 'schema' "securityWaivers[$idx] must be an object."
            continue
        }

        $missingReq = $false
        foreach ($rk in $allowedKeys) {
            if (-not $item.Contains($rk) -or $null -eq $item[$rk]) {
                & $addErr 'schema' "securityWaivers[$idx] missing required property '$rk'."
                $missingReq = $true
            }
        }
        foreach ($ik in $item.Keys) {
            if ($allowedKeys -notcontains [string]$ik) {
                & $addErr 'schema' "securityWaivers[$idx] contains disallowed property '$ik'."
            }
        }
        if ($missingReq) { continue }

        $cId = [string]$item['controlId']
        $tId = [string]$item['threatId']
        $reasonVal = $item['reason']
        $issuedStr = [string]$item['issuedUtc']
        $expiresStr = [string]$item['expiresUtc']
        $approvedVal = $item['approvedBy']

        $itemValid = $true

        if (-not ($item['controlId'] -is [string]) -or -not $controlIdRx.IsMatch($cId)) {
            & $addErr 'schema' "securityWaivers[$idx].controlId '$cId' violates schema pattern."
            $itemValid = $false
        }
        if (-not ($item['threatId'] -is [string]) -or -not $threatIdRx.IsMatch($tId)) {
            & $addErr 'schema' "securityWaivers[$idx].threatId '$tId' violates schema pattern."
            $itemValid = $false
        }

        if (-not ($approvedVal -is [string])) {
            & $addErr 'approved_by' "securityWaivers[$idx].approvedBy must be a string handle."
            $itemValid = $false
        }
        else {
            $appStr = [string]$approvedVal
            if ($appStr.Contains('@') -or -not $approvedByRx.IsMatch($appStr)) {
                & $addErr 'approved_by' "securityWaivers[$idx].approvedBy must be a role handle without '@' matching ^[a-z0-9][a-z0-9._-]{1,63}$."
                $itemValid = $false
            }
        }

        if (-not ($reasonVal -is [string])) {
            & $addErr 'schema' "securityWaivers[$idx].reason must be a string."
            $itemValid = $false
        }
        else {
            $reasonStr = [string]$reasonVal
            $hasSmuggling = $false
            $hasNonWs = $false
            $runeCount = 0
            foreach ($rune in $reasonStr.EnumerateRunes()) {
                $runeCount++
                $cp = $rune.Value
                if (
                    ($cp -ge 0x0000 -and $cp -le 0x001F) -or
                    ($cp -ge 0x007F -and $cp -le 0x009F) -or
                    ($cp -eq 0x00AD) -or
                    ($cp -eq 0x034F) -or
                    ($cp -eq 0x061C) -or
                    ($cp -ge 0x200B -and $cp -le 0x200F) -or
                    ($cp -ge 0x2028 -and $cp -le 0x202E) -or
                    ($cp -ge 0x2060 -and $cp -le 0x2064) -or
                    ($cp -ge 0x2066 -and $cp -le 0x2069) -or
                    ($cp -ge 0xFE00 -and $cp -le 0xFE0F) -or
                    ($cp -eq 0xFEFF) -or
                    ($cp -ge 0xFFF9 -and $cp -le 0xFFFB) -or
                    ($cp -eq 0xFFFD) -or
                    ($cp -ge 0xE0000 -and $cp -le 0xE007F) -or
                    ($cp -ge 0xE0100 -and $cp -le 0xE01EF)
                ) {
                    $hasSmuggling = $true
                    break
                }
                if (-not [System.Text.Rune]::IsWhiteSpace($rune)) {
                    $hasNonWs = $true
                }
            }
            if ($hasSmuggling) {
                & $addErr 'reason_smuggling' "securityWaivers[$idx].reason contains disallowed control, bidi, invisible, or Unicode tag characters."
                $itemValid = $false
            }
            elseif (-not $hasNonWs) {
                & $addErr 'reason_whitespace' "securityWaivers[$idx].reason must contain non-whitespace characters."
                $itemValid = $false
            }
            elseif ($runeCount -lt 12 -or $runeCount -gt 240) {
                & $addErr 'schema' "securityWaivers[$idx].reason length ($runeCount runes) must be between 12 and 240."
                $itemValid = $false
            }
        }

        $issuedCheck = Test-IsoUtcTimestamp -Value $issuedStr -ReferenceUtc $nowUtcNorm
        $expiresCheck = Test-IsoUtcTimestamp -Value $expiresStr -ReferenceUtc $nowUtcNorm
        if (-not $issuedCheck.Valid) {
            & $addErr 'calendar_date' "securityWaivers[$idx].issuedUtc invalid: $($issuedCheck.Reason)"
            $itemValid = $false
        }
        if (-not $expiresCheck.Valid) {
            & $addErr 'calendar_date' "securityWaivers[$idx].expiresUtc invalid: $($expiresCheck.Reason)"
            $itemValid = $false
        }
        if ($issuedCheck.Valid -and $expiresCheck.Valid) {
            $issuedDto = $issuedCheck.ParsedUtc
            $expiresDto = $expiresCheck.ParsedUtc
            if ($expiresDto -lt $issuedDto) {
                & $addErr 'inverted_window' "securityWaivers[$idx] expiresUtc '$expiresStr' precedes issuedUtc '$issuedStr'."
                $itemValid = $false
            }
            elseif (($expiresDto - $issuedDto).TotalDays -gt 180) {
                & $addErr 'window_exceeds_180_days' "securityWaivers[$idx] validity window exceeds 180 days."
                $itemValid = $false
            }
            if ($issuedDto -gt $nowUtcNorm) {
                & $addErr 'future_issued' "securityWaivers[$idx].issuedUtc '$issuedStr' is in the future relative to evaluation time."
                $itemValid = $false
            }
            if ($expiresDto -lt $nowUtcNorm) {
                & $addErr 'expired' "securityWaivers[$idx].expiresUtc '$expiresStr' is expired relative to evaluation time."
                $itemValid = $false
            }
        }

        $pairKey = "${tId}|${cId}"
        if (-not $seenPairs.Add($pairKey)) {
            & $addErr 'duplicate_waiver' "securityWaivers[$idx] duplicates (controlId='$cId', threatId='$tId')."
            $itemValid = $false
        }

        if (-not $c38Map.ContainsKey($pairKey)) {
            & $addErr 'unknown_control' "securityWaivers[$idx] targets unknown C38 control ($tId / $cId)."
            $itemValid = $false
        }
        elseif (-not $c38Map[$pairKey]) {
            & $addErr 'non_waivable' "securityWaivers[$idx] targets non-waivable C38 hard-floor control ($tId / $cId)."
            $itemValid = $false
        }

        if ($itemValid) {
            $activeWaivers.Add([pscustomobject]@{
                controlId           = $cId
                threatId            = $tId
                issuedUtc           = $issuedStr
                expiresUtc          = $expiresStr
                approvedBy          = [string]$approvedVal
                boundSubscriptionId = $boundSub
                boundCloud          = $boundCloud
            })
            if (-not $waivedControlIds.Contains($cId)) {
                $waivedControlIds.Add($cId)
            }
            if ((Test-IsMeteredSecurityControl -ControlId $cId) -and -not $meteredControlIds.Contains($cId)) {
                $meteredControlIds.Add($cId)
            }
        }
    }

    $result = [pscustomobject]@{
        Valid                   = ($errors.Count -eq 0)
        Errors                  = @($errors.ToArray())
        ErrorTags               = @($errorTags.ToArray())
        ActiveWaivers           = @($activeWaivers.ToArray())
        WaivedControlIds        = @($waivedControlIds.ToArray())
        MeteredWaiverControlIds = @($meteredControlIds.ToArray())
        BoundSubscriptionId     = $boundSub
        BoundCloud              = $boundCloud
        EvaluatedAtUtc          = $nowUtcNorm.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    if (-not $result.Valid -and $ThrowOnError) {
        $maskedErrs = Protect-DeploySecrets -InputText ($result.Errors -join '; ')
        throw "Security waiver validation failed [$($result.ErrorTags -join ',')]: $maskedErrs"
    }

    return $result
}

function Test-DeployPreflight {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort preflight baseline discovery fallback preserved verbatim from avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)]
        [hashtable]$PinnedContexts,
        [hashtable]$ReadOnlyContexts = @{},
        [string]$LabSubscriptionsPath,
        [switch]$Unattended,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [string]$ThreatRegisterPath,
        [System.Collections.IDictionary]$ThreatRegister,
        [System.Collections.IDictionary]$WrittenCostEstimate,
        [switch]$RequireCostEstimateForMeteredWaivers,
        [string]$AzureCloud = '',
        [string]$GraphCloud = '',
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $pathKey = [string]$Config['path']
    $cloud = [string]$Config['cloud']
    $location = [string]$Config['location']
    $tenantId = [string]$Config['tenantId']
    $approved = [string[]]@($Config['approvedSubscriptions'])
    $readOnlySubs = [string[]]@(if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
        $Config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    $targetSub = [string]$Config['targetSubscriptionId']
    $warnings = [System.Collections.Generic.List[string]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()

    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions $approved -ReadOnlyPlatformSubscriptions $readOnlySubs)

    $cloudParity = Resolve-DeployCloudParity -Cloud $cloud -AzureCloud $AzureCloud -GraphCloud $GraphCloud
    if ($cloudParity.FailClosed) {
        $warnings.Add("Cloud parity fail-closed: $($cloudParity.Note)")
    }

    $waiverRes = Test-DeploySecurityWaivers -Config $Config -NowUtc $NowUtc `
        -ExpectedSubscriptionId $targetSub -ExpectedCloud $cloud `
        -ThreatRegisterPath $ThreatRegisterPath -ThreatRegister $ThreatRegister `
        -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if (-not $waiverRes.Valid) {
        foreach ($wErr in $waiverRes.Errors) {
            $errors.Add($wErr)
        }
    }

    if ($Config.Contains('storagePublicNetworkAccess') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storagePublicNetworkAccess'])) {
        $pnaVal = [string]$Config['storagePublicNetworkAccess']
        if ($pnaVal -cne 'Disabled' -and -not ($waiverRes.WaivedControlIds -contains 't15-storage-disable-public-network')) {
            $errors.Add("Unwaived relaxed control: storagePublicNetworkAccess='$pnaVal' requires an active securityWaivers[] entry for controlId 't15-storage-disable-public-network' (AVD-T15).")
        }
    }

    $requiresCostReeval = ($waiverRes.MeteredWaiverControlIds.Count -gt 0)
    if ($requiresCostReeval) {
        if ($null -ne $WrittenCostEstimate) {
            $estSchema = if ($WrittenCostEstimate.Contains('schema')) { [string]$WrittenCostEstimate['schema'] } else { '' }
            $estDigestVal = if ($WrittenCostEstimate.Contains('estimateDigest')) { [string]$WrittenCostEstimate['estimateDigest'] } else { '' }
            if ($estSchema -cne 'written-cost-estimate/v2' -or [string]::IsNullOrWhiteSpace($estDigestVal)) {
                $errors.Add("Active metered security waiver(s) ($($waiverRes.MeteredWaiverControlIds -join ', ')) require valid written-cost-estimate/v2 re-evaluation with estimateDigest.")
            }
        }
        else {
            $warnings.Add("Active metered security waiver(s) ($($waiverRes.MeteredWaiverControlIds -join ', ')) require written-cost-estimate/v2 re-evaluation.")
            if ($RequireCostEstimateForMeteredWaivers) {
                $errors.Add("Active metered security waiver(s) ($($waiverRes.MeteredWaiverControlIds -join ', ')) require written-cost-estimate/v2 re-evaluation.")
            }
        }
    }

    if ($pathKey -eq 'poc' -and $Config.Contains('keyManagementDisks') -and [string]$Config['keyManagementDisks'] -eq 'CustomerManaged') {
        throw "Unsupported keyManagementDisks 'CustomerManaged' for path 'poc' (hostpoolPoc.json has no keyManagementDisks parameter)."
    }
    if ($Config.Contains('sessionHostVmApplications')) {
        [void](Test-SessionHostVmApplications -SessionHostVmApplications $Config['sessionHostVmApplications'] -Path $pathKey -ApprovedSubscriptions $approved -ReadOnlyPlatformSubscriptions $readOnlySubs)
    }

    if (-not ($approved | Where-Object { $_ -ieq $targetSub })) {
        throw "targetSubscriptionId '$targetSub' is not in approvedSubscriptions."
    }
    if ($readOnlySubs | Where-Object { $_ -ieq $targetSub }) {
        throw "targetSubscriptionId '$targetSub' cannot be in readOnlyPlatformSubscriptions."
    }

    $mat = if ($bundle.Contract.Contains('pathMatrix') -and $bundle.Contract['pathMatrix'].Contains($pathKey)) {
        $bundle.Contract['pathMatrix'][$pathKey]
    } else {
        $null
    }
    $enableMonitoringEff = if ($Config.Contains('enableMonitoring') -and $null -ne $Config['enableMonitoring']) {
        [bool]$Config['enableMonitoring']
    } elseif ($null -ne $mat -and $mat.Contains('defaultEnableMonitoring')) {
        [bool]$mat['defaultEnableMonitoring']
    } else {
        $false
    }
    $deployNewLa = $enableMonitoringEff -and ($Config['reuseExistingLogAnalyticsWorkspace'] -ne $true)
    if ($Config.Contains('monitoringSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['monitoringSubscriptionId'])) {
        $monSub = [string]$Config['monitoringSubscriptionId']
        if ($readOnlySubs | Where-Object { $_ -ieq $monSub }) {
            if ($deployNewLa) {
                $errors.Add("monitoringSubscriptionId '$monSub' cannot be in readOnlyPlatformSubscriptions when deploying a new Log Analytics workspace.")
            }
        }
        elseif (-not ($approved | Where-Object { $_ -ieq $monSub })) {
            $errors.Add("monitoringSubscriptionId '$monSub' must be in approvedSubscriptions.")
        }
    }

    $deployNetEff = if ($Config.Contains('deployNetworking') -and $null -ne $Config['deployNetworking']) {
        [bool]$Config['deployNetworking']
    } elseif ($null -ne $mat -and $mat.Contains('supportsNetworkingStep')) {
        [bool]$mat['supportsNetworkingStep']
    } else {
        $false
    }
    if ($Config.Contains('privateDnsZonesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['privateDnsZonesSubscriptionId'])) {
        $dnsSub = [string]$Config['privateDnsZonesSubscriptionId']
        if ($readOnlySubs | Where-Object { $_ -ieq $dnsSub }) {
            if ($deployNetEff) {
                $warnings.Add("privateDnsZonesSubscriptionId '$dnsSub' is in readOnlyPlatformSubscriptions; cross-subscription Private DNS write parameters (privateDNSZonesSubscriptionId, zone IDs, linkPrivateDnsZonesToNewVnet) will be omitted from networking.parameters.json. Central Private DNS A-record registration must be handled via Hub DINE policy or platform DNS admin.")
            }
        }
        elseif (-not ($approved | Where-Object { $_ -ieq $dnsSub })) {
            $errors.Add("privateDnsZonesSubscriptionId '$dnsSub' must be in approvedSubscriptions.")
        }
    }

    $routingEff = if ($Config.Contains('defaultRouting') -and -not [string]::IsNullOrWhiteSpace([string]$Config['defaultRouting'])) { [string]$Config['defaultRouting'] } else { 'nat' }
    if ($Config.Contains('includeAvdBypassRoutes') -and $Config['includeAvdBypassRoutes'] -eq $true -and $routingEff -ne 'nva') {
        $errors.Add("includeAvdBypassRoutes=true requires defaultRouting='nva' (got '$routingEff').")
    }
    if ($deployNetEff -and $Config.Contains('hubVnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['hubVnetResourceId'])) {
        $hubVnetIdPf = ([string]$Config['hubVnetResourceId']).Trim()
        if ($hubVnetIdPf -match '\A/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/[^/]+/providers/Microsoft\.Network/virtualNetworks/[^/]+\z') {
            $hubSubPf = $Matches[1]
            $hubWritable = ($approved | Where-Object { $_ -ieq $hubSubPf }) -and -not ($readOnlySubs | Where-Object { $_ -ieq $hubSubPf })
            if (-not $hubWritable) {
                $warnings.Add("hubVnetResourceId subscription '$hubSubPf' is read-only or outside approvedSubscriptions; hubVnetResourceId will be omitted from networking.parameters.json (Hub-to-spoke peering must be configured by platform admin).")
            }
        }
    }

    $isLabCfg = [bool]$Config['isLab']
    if ($Config['keyVaultEnablePurgeProtection'] -eq $false -and -not ($isLabCfg -and $Config['reuseExistingKeyVault'] -ne $true)) {
        $errors.Add('keyVaultEnablePurgeProtection=false is strictly restricted to disposable isLab=true deployments without Key Vault reuse.')
    }
    if ($isLabCfg -and $Config.Contains('auditRetentionDays') -and $null -ne $Config['auditRetentionDays'] -and [int]$Config['auditRetentionDays'] -gt 31) {
        $errors.Add("caf-audit-retention-gate: auditRetentionDays ($($Config['auditRetentionDays'])) cannot exceed 31 days when isLab is true.")
    }

    # Tag & requiredTagKeys governance checks (non-echoing for private keys/values)
    $rxTimeout = [timespan]::FromMilliseconds(100)
    $rxCulture = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    if ($Config.Contains('requiredTagKeys') -and $null -ne $Config['requiredTagKeys']) {
        $seenReqTags = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $reqIdx = 0
        foreach ($rk in @($Config['requiredTagKeys'])) {
            $rkStr = [string]$rk
            if ($script:ReservedLabTagKeys.Contains($rkStr)) {
                $errors.Add("Reserved lab tag key rejected at requiredTagKeys[$reqIdx].")
            }
            elseif ([regex]::IsMatch($rkStr, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout)) {
                $errors.Add("Disallowed Unicode tag character at requiredTagKeys[$reqIdx].")
            }
            elseif (-not $seenReqTags.Add($rkStr)) {
                $errors.Add("Duplicate case-insensitive tag key at requiredTagKeys[$reqIdx].")
            }
            $reqIdx++
        }
    }
    if ($Config.Contains('tags') -and $null -ne $Config['tags']) {
        if ($Config['tags'] -isnot [System.Collections.IDictionary]) {
            $errors.Add('Config.tags must be a dictionary.')
        }
        else {
            $maxUserTags = if ($isLabCfg) { 45 } else { 50 }
            if ($Config['tags'].Count -gt $maxUserTags) {
                $errors.Add("User tags count ($($Config['tags'].Count)) exceeds maximum $maxUserTags.")
            }
            $seenUserTags = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $tIdx = 0
            foreach ($tk in $Config['tags'].Keys) {
                $tkStr = [string]$tk
                $tvStr = if ($null -eq $Config['tags'][$tk]) { '' } else { [string]$Config['tags'][$tk] }
                if ($script:ReservedLabTagKeys.Contains($tkStr)) {
                    $errors.Add("Reserved lab tag key rejected at tags[$tIdx].")
                }
                elseif ([regex]::IsMatch($tkStr, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout) -or [regex]::IsMatch($tvStr, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout)) {
                    $errors.Add("Disallowed Unicode tag character at tags[$tIdx].")
                }
                elseif (-not $seenUserTags.Add($tkStr)) {
                    $errors.Add("Duplicate case-insensitive tag key at tags[$tIdx].")
                }
                $tIdx++
            }
        }
    }

    foreach ($subId in $approved) {
        $ctx = Get-ContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        if ($null -eq $ctx) {
            throw "Missing pinned context for approved subscription '$subId'."
        }
        Assert-PinnedAzContext -PinnedContext $ctx -ExpectedSubscriptionId $subId -ExpectedTenantId $tenantId -ExpectedCloud $cloud -ApprovedSubscriptions $approved

        # 1. Out-of-band isLab marker check when isLab=true
        if ($isLabCfg) {
            $labCheck = Test-IsLabSubscription -SubscriptionId $subId -PinnedContext $ctx -LabSubscriptionsPath $LabSubscriptionsPath -Unattended:$Unattended
            if (-not $labCheck.Verified) {
                $errors.Add("Subscription '$subId' lacks out-of-band lab marker (tag avdops-lab-subscription=true or hardened lab-subscriptions.json).")
            }
        }

        # 2. Excess-privilege warning (Owner or subscription-wide User Access Administrator)
        try {
            $roles = @(Get-AzRoleAssignment -Scope "/subscriptions/$subId" -DefaultProfile $ctx -ErrorAction SilentlyContinue)
            $highPriv = @($roles | Where-Object { $_.RoleDefinitionName -in @('Owner', 'User Access Administrator') -and $_.Scope -ieq "/subscriptions/$subId" })
            if ($highPriv.Count -gt 0) {
                $warnings.Add("Subscription '$subId' principal holds subscription-wide Owner/User Access Administrator; prefer PIM just-in-time activation for Steps 3-5 and Step 7.")
            }
        }
        catch {
            $warnings.Add("Unable to inspect RBAC role assignments on '$subId': $($_.Exception.Message)")
        }

        # 8. Resource provider registration (core RPs + config-gated optional RPs, case-insensitive)
        try {
            $rps = @(Get-AzResourceProvider -DefaultProfile $ctx -ErrorAction Stop)
            $rpMap = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($rp in $rps) {
                if ($null -eq $rp -or [string]::IsNullOrWhiteSpace([string]$rp.ProviderNamespace)) { continue }
                $ns = [string]$rp.ProviderNamespace
                $st = [string]$rp.RegistrationState
                $existingState = $null
                if (-not ($rpMap.TryGetValue($ns, [ref]$existingState) -and $existingState -ieq 'Registered')) {
                    $rpMap[$ns] = $st
                }
            }
            $requiredRps = Get-RequiredResourceProvidersForConfig -Config $Config -Contract $bundle.Contract
            foreach ($reqNs in $requiredRps) {
                $state = $null
                if (-not $rpMap.TryGetValue($reqNs, [ref]$state) -or $state -ine 'Registered') {
                    $stateLabel = if ([string]::IsNullOrWhiteSpace($state)) { 'NotFound' } else { $state }
                    $errors.Add("Subscription '$subId' resource provider '$reqNs' is not Registered (state: $stateLabel).")
                }
            }
        }
        catch {
            $errors.Add("Failed to query resource providers on '$subId': $($_.Exception.Message)")
        }
    }

    # Validate read-only platform subscription contexts (skip lab-marker and write/RP checks)
    foreach ($roSub in $readOnlySubs) {
        $roCtx = Get-ContextForSubscription -SubscriptionId $roSub -ReadOnlyContexts $ReadOnlyContexts
        if ($null -ne $roCtx) {
            Assert-PinnedAzContext -PinnedContext $roCtx -ExpectedSubscriptionId $roSub -ExpectedTenantId $tenantId -ExpectedCloud $cloud -ReadOnlySubscriptions $readOnlySubs
        }
    }

    # Target subscription deep checks (3, 4, 5, 6, 7, 9)
    $tCtx = Get-ContextForSubscription -SubscriptionId $targetSub -PinnedContexts $PinnedContexts
    if ($isLabCfg) {
        if ($Config.Contains('resourceGroupStrategy') -and [string]$Config['resourceGroupStrategy'] -ieq 'existing-precreated') {
            $errors.Add("caf-precreated-rg-lab-ban: resourceGroupStrategy 'existing-precreated' is forbidden when isLab is true.")
        }
        if ($Config.Contains('resourceGroupOverrides') -and $Config['resourceGroupOverrides'] -is [System.Collections.IDictionary]) {
            foreach ($rgEntry in $Config['resourceGroupOverrides'].GetEnumerator()) {
                $rgName = [string]$rgEntry.Value
                if ([string]::IsNullOrWhiteSpace($rgName)) { continue }
                $rgCheckCtx = $tCtx
                if ([string]$rgEntry.Key -eq 'privateDNSZonesResourceGroupName' -and $Config.Contains('privateDnsZonesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['privateDnsZonesSubscriptionId'])) {
                    $dnsCtx = Get-ContextForSubscription -SubscriptionId ([string]$Config['privateDnsZonesSubscriptionId']) -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
                    if ($null -ne $dnsCtx) { $rgCheckCtx = $dnsCtx }
                }
                $existingRg = Get-AzResourceGroup -Name $rgName -DefaultProfile $rgCheckCtx -ErrorAction SilentlyContinue
                if ($null -ne $existingRg) {
                    $errors.Add("caf-precreated-rg-lab-ban: resourceGroupOverrides.$($rgEntry.Key) '$rgName' already exists in Azure (forbidden when isLab is true).")
                }
            }
        }
    }
    $vmSize = if ($Config.Contains('virtualMachineSize')) { [string]$Config['virtualMachineSize'] } else { 'Standard_D4ads_v5' }
    if ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) {
        $rawShcPre = $Config['sessionHostCount']
        if ($rawShcPre -is [bool] -or ($rawShcPre -is [string] -and [string]::IsNullOrWhiteSpace($rawShcPre))) {
            throw "Invalid sessionHostCount '$rawShcPre'; expected integer >= 0."
        }
        $shcPreDbl = [double]$rawShcPre
        if ([double]::IsNaN($shcPreDbl) -or [double]::IsInfinity($shcPreDbl) -or $shcPreDbl -lt 0 -or ([decimal]$shcPreDbl -ne [math]::Truncate([decimal]$shcPreDbl))) {
            throw "Invalid sessionHostCount '$rawShcPre'; expected integer >= 0."
        }
    }
    $hostCount = if ($pathKey -eq 'poc' -and $Config['deployFSLogixStorage'] -ne $false) { 2 } elseif ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 1 }
    $helperCount = if ($pathKey -eq 'automated' -or $Config['enableHelperVm'] -eq $true) { 1 } else { 0 }
    $helperSkuPre = if ($Config.Contains('deploymentVirtualMachineSize') -and -not [string]::IsNullOrWhiteSpace([string]$Config['deploymentVirtualMachineSize'])) { [string]$Config['deploymentVirtualMachineSize'] } else { 'Standard_D2ads_v5' }
    $vcpusPerHelper = if ($helperCount -gt 0) { Get-VcpuCountForVmSku -VmSize $helperSkuPre } else { 0 }
    $keepOneHeadroom = if ($pathKey -eq 'automated' -and ($Config['failedSessionHostCleanupPolicy'] -ne 'DeleteAll')) { 1 } else { 0 }
    $vcpusPerHost = Get-VcpuCountForVmSku -VmSize $vmSize
    $neededTotalVcpus = ($hostCount + $keepOneHeadroom) * $vcpusPerHost + ($helperCount * $vcpusPerHelper)

    # 3. Compute VM quotas (Total Regional vCPUs AND per-family vCPU quota)
    try {
        $usages = @(Get-AzVMUsage -Location $location -DefaultProfile $tCtx -ErrorAction Stop)
        $regional = $usages | Where-Object { $_.Name.Value -ieq 'cores' -or $_.Name.LocalizedValue -match 'Total Regional vCPUs' } | Select-Object -First 1
        if ($null -ne $regional -and ($regional.CurrentValue + $neededTotalVcpus) -gt $regional.Limit) {
            $errors.Add("Insufficient Total Regional vCPUs in '$location': current=$($regional.CurrentValue), needed=$neededTotalVcpus, limit=$($regional.Limit).")
        }
        $explicitFamilyMap = @{
            'Standard_B2ats_v2' = 'basv2'
            'Standard_B2s_v2'   = 'bsv2'
            'Standard_D2als_v6' = 'dalsv6'
            'Standard_D2as_v6'  = 'dasv6'
        }
        $famToken = if ($explicitFamilyMap.ContainsKey($vmSize)) {
            $explicitFamilyMap[$vmSize]
        }
        else {
            ($vmSize -replace '^Standard_', '' -replace '(?<=[A-Za-z])\d+(?=[A-Za-z]|_v\d+\z)', '' -replace '_', '').ToLowerInvariant()
        }
        if (-not [string]::IsNullOrWhiteSpace($famToken)) {
            $famPattern = '(?:standard|\A)' + [regex]::Escape($famToken) + '(?:family|\z)'
            $famUsage = $usages | Where-Object {
                $_.Name.Value -ine 'cores' -and (
                    (($_.Name.Value -replace '[^A-Za-z0-9]', '').ToLowerInvariant() -match $famPattern) -or
                    (($_.Name.LocalizedValue -replace '[^A-Za-z0-9]', '').ToLowerInvariant() -match $famPattern)
                )
            } | Select-Object -First 1
            if ($null -ne $famUsage -and ($famUsage.CurrentValue + (($hostCount + $keepOneHeadroom) * $vcpusPerHost)) -gt $famUsage.Limit) {
                $errors.Add("Insufficient VM family vCPU quota ($($famUsage.Name.Value)) in '$location': current=$($famUsage.CurrentValue), needed=$(($hostCount + $keepOneHeadroom) * $vcpusPerHost), limit=$($famUsage.Limit).")
            }
        }
    }
    catch {
        $errors.Add("Failed to query VM vCPU quotas in '$location': $($_.Exception.Message)")
    }

    # 4. SKU availability, restrictions & Marketplace terms
    try {
        $skus = @(Get-AzComputeResourceSku -Location $location -DefaultProfile $tCtx -ErrorAction Stop)
        $skuHit = $skus | Where-Object { $_.ResourceType -ieq 'virtualMachines' -and $_.Name -ieq $vmSize } | Select-Object -First 1
        if ($null -eq $skuHit) {
            $errors.Add("VM SKU '$vmSize' is not available in '$location'.")
        }
        elseif ($skuHit.Restrictions) {
            $blocked = @($skuHit.Restrictions | Where-Object { $_.ReasonCode -eq 'NotAvailableForSubscription' })
            if ($blocked.Count -gt 0) {
                $errors.Add("VM SKU '$vmSize' has subscription restriction in '$location'.")
            }
        }
    }
    catch {
        $errors.Add("Failed to query Compute resource SKUs in '$location': $($_.Exception.Message)")
    }

    if ($Config.Contains('marketplaceImage') -and $null -ne $Config['marketplaceImage']) {
        $img = $Config['marketplaceImage']
        try {
            $terms = Get-AzMarketplaceTerms -Publisher $img['publisher'] -Product $img['product'] -Name $img['plan'] -DefaultProfile $tCtx -ErrorAction Stop
            if ($null -eq $terms -or -not $terms.Accepted) {
                $errors.Add("Marketplace image terms not accepted for $($img['publisher'])/$($img['product'])/$($img['plan']).")
            }
        }
        catch {
            $errors.Add("Failed checking Marketplace image terms: $($_.Exception.Message)")
        }
    }

    # 5 & 9. Referenced resource live verification + subnet CIDR minimums & IP headroom
    $preExistingResSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $allowedRefSubs = [string[]]@(@($approved) + @($readOnlySubs))
    foreach ($refField in @(
        @{ Key = 'existingVnetResourceId'; Type = 'Microsoft.Network/virtualNetworks' },
        @{ Key = 'existingSubnetResourceId'; Type = 'Microsoft.Network/virtualNetworks/subnets' },
        @{ Key = 'existingLogAnalyticsWorkspaceResourceId'; Type = 'Microsoft.OperationalInsights/workspaces' }
    )) {
        if ($Config.Contains($refField.Key) -and -not [string]::IsNullOrWhiteSpace([string]$Config[$refField.Key])) {
            $resId = [string]$Config[$refField.Key]
            $parsedId = Test-ArmResourceIdSemantic -ResourceId $resId -ExpectedProviderAndType $refField.Type -ApprovedSubscriptions $allowedRefSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            [void]$preExistingResSet.Add($resId)
            $refCtx = Get-ContextForSubscription -SubscriptionId $parsedId.SubscriptionId -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
            if ($null -eq $refCtx) {
                $errors.Add("Missing pinned or read-only context for referenced subscription '$($parsedId.SubscriptionId)' ($($refField.Key)).")
                continue
            }
            try {
                $liveRes = Get-AzResource -ResourceId $resId -DefaultProfile $refCtx -ErrorAction Stop
                if ($null -eq $liveRes) {
                    $errors.Add("Referenced resource '$resId' not found.")
                }
            }
            catch {
                $errors.Add("Failed verifying referenced resource '$resId': $($_.Exception.Message)")
            }
        }
    }

    $vnetRefForCheck = if ($Config.Contains('existingVnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['existingVnetResourceId'])) {
        [string]$Config['existingVnetResourceId']
    } elseif ($Config.Contains('existingSubnetResourceId') -and [string]$Config['existingSubnetResourceId'] -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.Network/virtualNetworks/[^/]+)/subnets/') {
        $Matches[1]
    } else { $null }

    if (-not [string]::IsNullOrWhiteSpace($vnetRefForCheck)) {
        [void]$preExistingResSet.Add($vnetRefForCheck)
    }

    # Capture pre-deploy baseline of expanded resource types across approvedSubscriptions for Step 7 ownership alignment
    $baselineRunId = [string]$Config['labRunId']
    foreach ($bSubId in $approved) {
        $bCtx = $PinnedContexts[$bSubId]
        foreach ($bType in @(
            'Microsoft.Network/privateEndpoints',
            'Microsoft.Network/bastionHosts',
            'Microsoft.Network/virtualNetworkGateways',
            'Microsoft.Network/ddosProtectionPlans',
            'Microsoft.Storage/storageAccounts',
            'Microsoft.KeyVault/vaults',
            'Microsoft.KeyVault/managedHSMs'
        )) {
            try {
                $existingItems = @(Get-AzResource -ResourceType $bType -DefaultProfile $bCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($ei in $existingItems) {
                    $eiId = if ($ei.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$ei.ResourceId)) { [string]$ei.ResourceId } elseif ($ei.PSObject.Properties['Id']) { [string]$ei.Id } else { '' }
                    if ([string]::IsNullOrWhiteSpace($eiId) -or $eiId -notmatch "\A/subscriptions/$([regex]::Escape($bSubId))/") { continue }
                    $eiTag = $null
                    if ($ei.PSObject.Properties['Tags'] -and $null -ne $ei.Tags) {
                        if ($ei.Tags -is [System.Collections.Generic.IDictionary[string, string]]) {
                            [void]$ei.Tags.TryGetValue('avdops-lab-run', [ref]$eiTag)
                        }
                        elseif ($ei.Tags -is [System.Collections.IDictionary] -and $ei.Tags.Contains('avdops-lab-run')) {
                            $eiTag = [string]$ei.Tags['avdops-lab-run']
                        }
                    }
                    if ($null -eq $eiTag -or $eiTag -cne $baselineRunId) {
                        [void]$preExistingResSet.Add($eiId)
                    }
                }
            }
            catch {
                # Pre-existing baseline discovery is best-effort; Step 7 remains deployment-op-proven
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($vnetRefForCheck)) {
        try {
            $parsedVnet = Test-ArmResourceIdSemantic -ResourceId $vnetRefForCheck -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $allowedRefSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            $vnetCtx = Get-ContextForSubscription -SubscriptionId $parsedVnet.SubscriptionId -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
            if ($null -eq $vnetCtx) {
                $errors.Add("Missing pinned or read-only context for referenced VNet subscription '$($parsedVnet.SubscriptionId)'.")
            }
            else {
            $vnetObj = Get-AzVirtualNetwork -ResourceGroupName $parsedVnet.ResourceGroupName -Name $parsedVnet.ResourceName -DefaultProfile $vnetCtx -ErrorAction SilentlyContinue
            if ($null -ne $vnetObj -and $vnetObj.Subnets) {
                $targetSnetId = [string]$Config['existingSubnetResourceId']
                foreach ($sn in @($vnetObj.Subnets)) {
                    $prefixes = @($sn.AddressPrefix)
                    if ($prefixes.Count -eq 0 -or [string]::IsNullOrWhiteSpace([string]$prefixes[0])) { continue }
                    if ([string]$prefixes[0] -match '/(\d{1,2})\z') {
                        $cidrBits = [int]$Matches[1]
                        if ($sn.Name -ieq 'AzureBastionSubnet' -and $cidrBits -gt 26) {
                            $errors.Add("Subnet '$($sn.Name)' CIDR /$cidrBits is smaller than required /26 minimum for Azure Bastion.")
                        }
                        elseif (($sn.Name -ieq 'GatewaySubnet' -or ($Config['virtualNetworkGatewayOnHub'] -eq $true -and $sn.Id -ieq $targetSnetId)) -and $cidrBits -gt 27) {
                            $errors.Add("Subnet '$($sn.Name)' CIDR /$cidrBits is smaller than required /27 minimum for VPN/ER Gateway.")
                        }
                        elseif (($Config['storageBackend'] -eq 'anf' -and ($sn.Name -match 'anf|netapp' -or ($sn.Delegations | Where-Object { $_.ServiceName -match 'Microsoft\.NetApp' }))) -and $cidrBits -gt 28) {
                            $errors.Add("Subnet '$($sn.Name)' CIDR /$cidrBits is smaller than required /28 minimum for ANF.")
                        }
                        if ([string]::IsNullOrWhiteSpace($targetSnetId)) {
                            $totalIps = [math]::Pow(2, (32 - $cidrBits)) - 5
                            $usedIps = $(if ($sn.PSObject.Properties['IpConfigurations'] -and $sn.IpConfigurations) { @($sn.IpConfigurations).Count } else { 0 }) +
                                       $(if ($sn.PSObject.Properties['IpAllocations'] -and $sn.IpAllocations) { @($sn.IpAllocations).Count } else { 0 })
                            # 3x per-host multiplier reserves IP headroom for dual-NIC, in-place upgrade, and blue-green replacement session hosts in brownfield subnets
                            $neededIps = ($hostCount * 3) + $helperCount + 1
                            if (($totalIps - $usedIps) -lt $neededIps) {
                                $errors.Add("Insufficient IP headroom in subnet '$($sn.Name)' (/$cidrBits): available=$($totalIps - $usedIps), needed=$neededIps.")
                            }
                        }
                    }
                }
            }
            }
        }
        catch {
            $warnings.Add("Unable to inspect VNet subnet CIDR/IP headroom on '$vnetRefForCheck': $($_.Exception.Message)")
        }
    }

    if ($Config.Contains('existingSubnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['existingSubnetResourceId'])) {
        $bfRes = Test-BrownfieldSubnetPreflight -Config $Config -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        foreach ($bfErr in @($bfRes.Errors)) { $errors.Add([string]$bfErr) }
        foreach ($bfWarn in @($bfRes.Warnings)) { $warnings.Add([string]$bfWarn) }
    }

    # 6. Disk, network (Bastion/VPN-ER/DDoS), storage, ANF (only when enabled), RSV/Backup Vault, Log Analytics, and HSM quotas
    $readUsageFields = {
        param($Entry)
        if ($null -eq $Entry) { return $null }
        $uName = ''; $uLoc = ''; $uUnit = ''; $uCur = $null; $uLim = $null
        if ($Entry -is [System.Collections.IDictionary]) {
            $nObj = if ($Entry.Contains('name')) { $Entry['name'] } elseif ($Entry.Contains('Name')) { $Entry['Name'] } else { $null }
            if ($nObj -is [string]) { $uName = $nObj }
            elseif ($nObj -is [System.Collections.IDictionary]) {
                if ($nObj.Contains('value')) { $uName = [string]$nObj['value'] }
                elseif ($nObj.Contains('Value')) { $uName = [string]$nObj['Value'] }
                if ($nObj.Contains('localizedValue')) { $uLoc = [string]$nObj['localizedValue'] }
                elseif ($nObj.Contains('LocalizedValue')) { $uLoc = [string]$nObj['LocalizedValue'] }
            }
            $uUnit = if ($Entry.Contains('unit')) { [string]$Entry['unit'] } elseif ($Entry.Contains('Unit')) { [string]$Entry['Unit'] } else { '' }
            $uCur = if ($Entry.Contains('currentValue')) { $Entry['currentValue'] } elseif ($Entry.Contains('CurrentValue')) { $Entry['CurrentValue'] } else { $null }
            $uLim = if ($Entry.Contains('limit')) { $Entry['limit'] } elseif ($Entry.Contains('Limit')) { $Entry['Limit'] } else { $null }
        }
        else {
            $nObj = if ($Entry.PSObject.Properties['Name']) { $Entry.Name } else { $null }
            if ($nObj -is [string]) { $uName = $nObj }
            elseif ($null -ne $nObj) {
                if ($nObj.PSObject.Properties['Value']) { $uName = [string]$nObj.Value } else { $uName = [string]$nObj }
                if ($nObj.PSObject.Properties['LocalizedValue']) { $uLoc = [string]$nObj.LocalizedValue }
            }
            $uUnit = if ($Entry.PSObject.Properties['Unit']) { [string]$Entry.Unit } else { '' }
            $uCur = if ($Entry.PSObject.Properties['CurrentValue']) { $Entry.CurrentValue } else { $null }
            $uLim = if ($Entry.PSObject.Properties['Limit']) { $Entry.Limit } else { $null }
        }
        if ($null -eq $uCur -or $null -eq $uLim) { return $null }
        return [pscustomobject]@{
            Name           = $uName
            LocalizedValue = $uLoc
            Unit           = $uUnit
            CurrentValue   = [decimal]$uCur
            Limit          = [decimal]$uLim
        }
    }

    $matPf = $bundle.Contract['pathMatrix'][$pathKey]
    $uaPf = if ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) { $Config['usageAssumptions'] } else { @{} }
    $deployFsPf = if ($Config.Contains('deployFSLogixStorage') -and $null -ne $Config['deployFSLogixStorage']) { [bool]$Config['deployFSLogixStorage'] } else { [bool]$matPf['defaultDeployFSLogixStorage'] }
    $deploySsPf = if ($Config.Contains('deploySharedServices') -and $null -ne $Config['deploySharedServices']) { [bool]$Config['deploySharedServices'] } else { [bool]$matPf['supportsSharedServicesStep'] }
    $enableMonPf = if ($Config.Contains('enableMonitoring') -and $null -ne $Config['enableMonitoring']) { [bool]$Config['enableMonitoring'] } else { [bool]$matPf['defaultEnableMonitoring'] }
    $storageBackendPf = if ($Config.Contains('storageBackend') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storageBackend'])) { [string]$Config['storageBackend'] } else { 'azureFiles' }

    if ($deployFsPf -and $storageBackendPf -eq 'anf') {
        $anfMinTiB = [decimal]$bundle.Contract['safeLimits']['anfPoolSizeTiBMin']
        $anfTemplateFloorTiB = [decimal]$bundle.Contract['safeLimits']['anfPoolSizeTiBDefault']
        $actualAnfTiB = if ($uaPf.Contains('anfCapacityPoolTiB') -and [decimal]$uaPf['anfCapacityPoolTiB'] -gt 0) { [decimal]$uaPf['anfCapacityPoolTiB'] } else { $anfTemplateFloorTiB }
        if ($actualAnfTiB -lt $anfMinTiB) {
            $errors.Add("ANF capacity pool minimum must be >= $anfMinTiB TiB (Microsoft Learn official minimum; got $actualAnfTiB TiB).")
        }
        elseif ($actualAnfTiB -lt $anfTemplateFloorTiB) {
            $warnings.Add("ANF capacity pool sized at $actualAnfTiB TiB (Microsoft Learn min $anfMinTiB TiB; FederalAVD pinned template defaults to $anfTemplateFloorTiB TiB floor).")
        }

        try {
            $anfResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.NetApp/locations/$location/usages?api-version=2024-03-01" -DefaultProfile $tCtx -ErrorAction Stop
            if ($null -ne $anfResp -and $anfResp.StatusCode -eq 200 -and -not [string]::IsNullOrWhiteSpace($anfResp.Content)) {
                $parsedAnf = Read-DeployJsonSafe -RawText $anfResp.Content
                $anfVals = if ($parsedAnf -is [System.Collections.IDictionary] -and $parsedAnf.Contains('value')) { @($parsedAnf['value']) } else { @() }
                $foundAnfQuota = $false
                foreach ($av in $anfVals) {
                    $m = & $readUsageFields $av
                    if ($null -eq $m) { continue }
                    if ($m.Name -imatch 'netAppAccounts|accounts' -or $m.LocalizedValue -imatch 'NetApp Accounts') {
                        $foundAnfQuota = $true
                        if (($m.CurrentValue + 1) -gt $m.Limit) {
                            $errors.Add("Insufficient ANF account quota in '$location': current=$($m.CurrentValue), needed=1, limit=$($m.Limit).")
                        }
                    }
                    elseif ($m.Name -imatch 'TiB|GiB|capacity|pool' -or $m.LocalizedValue -imatch 'TiB|GiB|Capacity|Pool') {
                        $foundAnfQuota = $true
                        $neededCap = if ($m.Name -imatch 'GiB' -or $m.Unit -imatch 'GiB') { $actualAnfTiB * 1024 } else { $actualAnfTiB }
                        if (($m.CurrentValue + $neededCap) -gt $m.Limit) {
                            $errors.Add("Insufficient ANF capacity quota in '$location': current=$($m.CurrentValue), needed=$neededCap, limit=$($m.Limit).")
                        }
                    }
                }
                if (-not $foundAnfQuota) {
                    $warnings.Add("ANF quota check unverified in '$location': usage entry absent.")
                }
            }
            else {
                $sc = if ($null -eq $anfResp) { 'null' } else { [string]$anfResp.StatusCode }
                $warnings.Add("ANF quota check unverified in '$location' (HTTP $sc).")
            }
        }
        catch {
            $warnings.Add("ANF quota check unverified in '$location': $($_.Exception.Message)")
        }
    }

    $diskKeyMgmtPf = if ($Config.Contains('keyManagementDisks') -and $null -ne $Config['keyManagementDisks']) { [string]$Config['keyManagementDisks'] } else { [string]$bundle.Contract['pathMatrix'][$pathKey]['defaultKeyManagementDisks'] }
    if ($diskKeyMgmtPf -eq 'CustomerManagedHSM' -or $Config['fslogixKeyManagementStorage'] -eq 'CustomerManagedHSM') {
        $runHsmFallback = $false
        $hsmUsagesStatus = ''
        try {
            $kvUsageResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.KeyVault/locations/$location/usages?api-version=2023-07-01" -DefaultProfile $tCtx -ErrorAction Stop
            if ($null -ne $kvUsageResp -and $kvUsageResp.StatusCode -eq 200) {
                $kvVals = @()
                if (-not [string]::IsNullOrWhiteSpace($kvUsageResp.Content)) {
                    $parsedKvUsage = Read-DeployJsonSafe -RawText $kvUsageResp.Content
                    if ($parsedKvUsage -is [System.Collections.IDictionary] -and $parsedKvUsage.Contains('value')) {
                        $kvVals = @($parsedKvUsage['value'])
                    }
                }
                $hsmEntry = $null
                foreach ($kvItem in $kvVals) {
                    $m = & $readUsageFields $kvItem
                    if ($null -ne $m -and ($m.Name -imatch 'managedHsm|hsm' -or $m.LocalizedValue -imatch 'Managed HSM|HSM')) {
                        $hsmEntry = $m
                        break
                    }
                }
                if ($null -ne $hsmEntry) {
                    if (($hsmEntry.CurrentValue + 1) -gt $hsmEntry.Limit) {
                        $errors.Add("Insufficient Managed HSM regional instance quota in '$location': current=$($hsmEntry.CurrentValue), needed=1, limit=$($hsmEntry.Limit).")
                    }
                }
                else {
                    $warnings.Add("Managed HSM quota check unverified in '$location': Microsoft.KeyVault usages returned no Managed HSM entry.")
                }
            }
            elseif ($null -ne $kvUsageResp -and ($kvUsageResp.StatusCode -in @(404, 400, 501))) {
                $runHsmFallback = $true
                $hsmUsagesStatus = [string]$kvUsageResp.StatusCode
            }
            else {
                $sc = if ($null -eq $kvUsageResp) { 'null' } else { [string]$kvUsageResp.StatusCode }
                $warnings.Add("Managed HSM quota check unverified in '$location' (HTTP $sc).")
            }
        }
        catch {
            if ($_.Exception.Message -match '404|NotFound|Unsupported|BadRequest|501') {
                $runHsmFallback = $true
                $hsmUsagesStatus = 'unsupported'
            }
            else {
                $warnings.Add("Managed HSM quota check unverified in '$location': $($_.Exception.Message)")
            }
        }

        if ($runHsmFallback) {
            try {
                $activeResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.KeyVault/managedHSMs?api-version=2023-07-01" -DefaultProfile $tCtx -ErrorAction Stop
                $deletedResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.KeyVault/locations/$location/deletedManagedHSMs?api-version=2023-07-01" -DefaultProfile $tCtx -ErrorAction Stop
                if ($null -ne $activeResp -and $activeResp.StatusCode -eq 200 -and $null -ne $deletedResp -and $deletedResp.StatusCode -eq 200) {
                    $activeParsed = if (-not [string]::IsNullOrWhiteSpace($activeResp.Content)) { Read-DeployJsonSafe -RawText $activeResp.Content } else { @{} }
                    $deletedParsed = if (-not [string]::IsNullOrWhiteSpace($deletedResp.Content)) { Read-DeployJsonSafe -RawText $deletedResp.Content } else { @{} }
                    $activeCount = 0
                    foreach ($ah in @($activeParsed['value'])) {
                        if ($null -eq $ah) { continue }
                        $ahLoc = if ($ah -is [System.Collections.IDictionary] -and $ah.Contains('location')) { [string]$ah['location'] } else { '' }
                        if ([string]::IsNullOrWhiteSpace($ahLoc) -or $ahLoc -ieq $location) {
                            $activeCount++
                        }
                    }
                    $deletedCount = @($deletedParsed['value'] | Where-Object { $null -ne $_ }).Count
                    $hsmLimit = 5
                    if (($activeCount + $deletedCount + 1) -gt $hsmLimit) {
                        $errors.Add("Insufficient Managed HSM regional quota in '$location': active=$activeCount, soft-deleted=$deletedCount, needed=1, limit=$hsmLimit.")
                    }
                    else {
                        $warnings.Add("Managed HSM usages endpoint returned $hsmUsagesStatus; verified fallback active=$activeCount + soft-deleted=$deletedCount against regional limit $hsmLimit.")
                    }
                }
                else {
                    $warnings.Add("Managed HSM quota check unverified in '$location' (usages $hsmUsagesStatus and fallback query unavailable).")
                }
            }
            catch {
                $warnings.Add("Managed HSM quota check unverified in '$location': $($_.Exception.Message)")
            }
        }
    }
    $defaultRoutingPf = if ($Config.Contains('defaultRouting') -and -not [string]::IsNullOrWhiteSpace([string]$Config['defaultRouting'])) {
        [string]$Config['defaultRouting']
    } elseif ($deployNetEff) { 'nat' } else { 'default' }
    $hasExistingVnet = ($Config.Contains('existingVnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['existingVnetResourceId']))
    $neededVnets = if (($deployNetEff -or $pathKey -eq 'poc') -and -not $hasExistingVnet) { 1 } else { 0 }
    $neededNat = if ($uaPf.Contains('natGatewayCount') -and [decimal]$uaPf['natGatewayCount'] -gt 0) {
        [int][math]::Ceiling([decimal]$uaPf['natGatewayCount'])
    } elseif ($pathKey -eq 'poc' -or ($deployNetEff -and $defaultRoutingPf -eq 'nat')) { 1 } else { 0 }
    $neededPip = if ($uaPf.Contains('publicIpCount') -and [decimal]$uaPf['publicIpCount'] -gt 0) {
        [int][math]::Ceiling([decimal]$uaPf['publicIpCount'])
    } elseif ($neededNat -gt 0) { $neededNat } else { 0 }
    if ($Config['virtualNetworkGatewayOnHub'] -eq $true) {
        $neededPip += if ($uaPf.Contains('vpnGatewayCount') -and [decimal]$uaPf['vpnGatewayCount'] -gt 0) { [int][math]::Ceiling([decimal]$uaPf['vpnGatewayCount']) } else { 1 }
    }
    elseif ($uaPf.Contains('vpnGatewayCount') -and [decimal]$uaPf['vpnGatewayCount'] -gt 0) {
        $neededPip += [int][math]::Ceiling([decimal]$uaPf['vpnGatewayCount'])
    }
    if ($uaPf.Contains('bastionCount') -and [decimal]$uaPf['bastionCount'] -gt 0) {
        $neededPip += [int][math]::Ceiling([decimal]$uaPf['bastionCount'])
    }

    $bastionNeeded = if ($uaPf.Contains('bastionCount') -and [decimal]$uaPf['bastionCount'] -gt 0) {
        [int][math]::Ceiling([decimal]$uaPf['bastionCount'])
    } elseif ($Config.Contains('deployBastion') -and $Config['deployBastion'] -eq $true) { 1 } else { 0 }
    $vpnNeeded = if ($uaPf.Contains('vpnGatewayCount') -and [decimal]$uaPf['vpnGatewayCount'] -gt 0) {
        [int][math]::Ceiling([decimal]$uaPf['vpnGatewayCount'])
    } elseif ($Config['virtualNetworkGatewayOnHub'] -eq $true) { 1 } else { 0 }
    $erNeeded = if ($uaPf.Contains('erGatewayCount') -and [decimal]$uaPf['erGatewayCount'] -gt 0) {
        [int][math]::Ceiling([decimal]$uaPf['erGatewayCount'])
    } else { 0 }
    $gwNeeded = $vpnNeeded + $erNeeded
    $ddosNeeded = if ($Config['deployDDoSNetworkProtection'] -eq $true -or ($uaPf.Contains('ddosCount') -and [decimal]$uaPf['ddosCount'] -gt 0)) { 1 } else { 0 }

    $foundBastion = $false
    $foundGw = $false
    $foundDdos = $false
    if (Get-Command -Name 'Get-AzNetworkUsage' -ErrorAction SilentlyContinue) {
        try {
            $netUsages = @(Get-AzNetworkUsage -Location $location -DefaultProfile $tCtx -ErrorAction SilentlyContinue)
            foreach ($nu in $netUsages) {
                $m = & $readUsageFields $nu
                if ($null -eq $m) { continue }
                $neededNet = switch ($m.Name) {
                    'PublicIPAddresses' { $neededPip }
                    'NatGateways'       { $neededNat }
                    'VirtualNetworks'   { $neededVnets }
                    default             { 0 }
                }
                if ($neededNet -gt 0 -and ($m.CurrentValue + $neededNet) -gt $m.Limit) {
                    $errors.Add("Insufficient network quota for $($m.Name) in '$location': current=$($m.CurrentValue), needed=$neededNet, limit=$($m.Limit).")
                }
                if ($bastionNeeded -gt 0 -and ($m.Name -imatch 'Bastion' -or $m.LocalizedValue -imatch 'Bastion')) {
                    $foundBastion = $true
                    if (($m.CurrentValue + $bastionNeeded) -gt $m.Limit) {
                        $errors.Add("Insufficient Azure Bastion quota in '$location': current=$($m.CurrentValue), needed=$bastionNeeded, limit=$($m.Limit).")
                    }
                }
                if ($gwNeeded -gt 0 -and ($m.Name -imatch 'VirtualNetworkGateways|NetworkGateways' -or $m.LocalizedValue -imatch 'Virtual Network Gateways')) {
                    $foundGw = $true
                    if (($m.CurrentValue + $gwNeeded) -gt $m.Limit) {
                        $errors.Add("Insufficient VPN/ExpressRoute Gateway quota in '$location': current=$($m.CurrentValue), needed=$gwNeeded, limit=$($m.Limit).")
                    }
                }
                if ($ddosNeeded -gt 0 -and ($m.Name -imatch 'DdosProtectionPlans|Ddos' -or $m.LocalizedValue -imatch 'DDoS Protection Plans')) {
                    $foundDdos = $true
                    if (($m.CurrentValue + $ddosNeeded) -gt $m.Limit) {
                        $errors.Add("Insufficient DDoS Protection Plan quota in '$location': current=$($m.CurrentValue), needed=$ddosNeeded, limit=$($m.Limit).")
                    }
                }
            }
        }
        catch {
            $warnings.Add("Network quota check skipped: $($_.Exception.Message)")
        }
    }
    if ($bastionNeeded -gt 0 -and -not $foundBastion) {
        $warnings.Add("Azure Bastion quota check unverified in '$location': usage entry absent.")
    }
    if ($gwNeeded -gt 0 -and -not $foundGw) {
        $warnings.Add("VPN/ExpressRoute Gateway quota check unverified in '$location': usage entry absent.")
    }
    if ($ddosNeeded -gt 0 -and -not $foundDdos) {
        $warnings.Add("DDoS Protection Plan quota check unverified in '$location': usage entry absent.")
    }

    $rsvNeeded = if ($uaPf.Contains('recoveryServicesVaultCount')) {
        [int][math]::Ceiling([decimal]$uaPf['recoveryServicesVaultCount'])
    } elseif ((($pathKey -in @('standard', 'automated')) -and $deployFsPf) -or ($Config['recoveryServices'] -eq $true) -or ($Config['enableFSLogixBackup'] -eq $true) -or ($Config['deployFSLogixBackupVault'] -eq $true)) {
        1
    } else { 0 }
    if ($rsvNeeded -gt 0) {
        try {
            $rsvResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.RecoveryServices/locations/$location/usages?api-version=2024-04-01" -DefaultProfile $tCtx -ErrorAction Stop
            if ($null -ne $rsvResp -and $rsvResp.StatusCode -eq 200 -and -not [string]::IsNullOrWhiteSpace($rsvResp.Content)) {
                $parsedRsv = Read-DeployJsonSafe -RawText $rsvResp.Content
                $rsvVals = if ($parsedRsv -is [System.Collections.IDictionary] -and $parsedRsv.Contains('value')) { @($parsedRsv['value']) } else { @() }
                $rsvHit = $null
                foreach ($rv in $rsvVals) {
                    $m = & $readUsageFields $rv
                    if ($null -ne $m -and ($m.Name -imatch 'vaults|recoveryServices' -or $m.LocalizedValue -imatch 'Vaults|Recovery Services')) {
                        $rsvHit = $m
                        break
                    }
                }
                if ($null -ne $rsvHit) {
                    if (($rsvHit.CurrentValue + $rsvNeeded) -gt $rsvHit.Limit) {
                        $errors.Add("Insufficient Recovery Services Vault quota in '$location': current=$($rsvHit.CurrentValue), needed=$rsvNeeded, limit=$($rsvHit.Limit).")
                    }
                }
                else {
                    $warnings.Add("Recovery Services Vault quota check unverified in '$location': usage entry absent.")
                }
            }
            else {
                $sc = if ($null -eq $rsvResp) { 'null' } else { [string]$rsvResp.StatusCode }
                $warnings.Add("Recovery Services Vault quota check unverified in '$location' (HTTP $sc).")
            }
        }
        catch {
            $warnings.Add("Recovery Services Vault quota check unverified in '$location': $($_.Exception.Message)")
        }
    }

    $bvNeeded = if ($uaPf.Contains('backupVaultCount')) {
        [int][math]::Ceiling([decimal]$uaPf['backupVaultCount'])
    } elseif ($deploySsPf -and $deployFsPf) {
        1
    } else { 0 }
    if ($bvNeeded -gt 0) {
        try {
            $bvResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.DataProtection/locations/$location/usages?api-version=2024-04-01" -DefaultProfile $tCtx -ErrorAction Stop
            if ($null -ne $bvResp -and $bvResp.StatusCode -eq 200 -and -not [string]::IsNullOrWhiteSpace($bvResp.Content)) {
                $parsedBv = Read-DeployJsonSafe -RawText $bvResp.Content
                $bvVals = if ($parsedBv -is [System.Collections.IDictionary] -and $parsedBv.Contains('value')) { @($parsedBv['value']) } else { @() }
                $bvHit = $null
                foreach ($bvi in $bvVals) {
                    $m = & $readUsageFields $bvi
                    if ($null -ne $m -and ($m.Name -imatch 'backupVaults|vaults' -or $m.LocalizedValue -imatch 'Backup Vaults|Vaults')) {
                        $bvHit = $m
                        break
                    }
                }
                if ($null -ne $bvHit) {
                    if (($bvHit.CurrentValue + $bvNeeded) -gt $bvHit.Limit) {
                        $errors.Add("Insufficient Backup Vault quota in '$location': current=$($bvHit.CurrentValue), needed=$bvNeeded, limit=$($bvHit.Limit).")
                    }
                }
                else {
                    $warnings.Add("Backup Vault quota check unverified in '$location': usage entry absent.")
                }
            }
            else {
                $sc = if ($null -eq $bvResp) { 'null' } else { [string]$bvResp.StatusCode }
                $warnings.Add("Backup Vault quota check unverified in '$location' (HTTP $sc).")
            }
        }
        catch {
            $warnings.Add("Backup Vault quota check unverified in '$location': $($_.Exception.Message)")
        }
    }

    if ($enableMonPf -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true) {
        try {
            $laResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.OperationalInsights/locations/$location/usages?api-version=2023-09-01" -DefaultProfile $tCtx -ErrorAction Stop
            if ($null -ne $laResp -and $laResp.StatusCode -eq 200 -and -not [string]::IsNullOrWhiteSpace($laResp.Content)) {
                $parsedLaU = Read-DeployJsonSafe -RawText $laResp.Content
                $laVals = if ($parsedLaU -is [System.Collections.IDictionary] -and $parsedLaU.Contains('value')) { @($parsedLaU['value']) } else { @() }
                $laHit = $null
                foreach ($lv in $laVals) {
                    $m = & $readUsageFields $lv
                    if ($null -ne $m -and ($m.Name -imatch 'workspaces|operationalInsights|logAnalytics' -or $m.LocalizedValue -imatch 'Workspaces|Log Analytics')) {
                        $laHit = $m
                        break
                    }
                }
                if ($null -ne $laHit) {
                    if (($laHit.CurrentValue + 1) -gt $laHit.Limit) {
                        $errors.Add("Insufficient Log Analytics workspace quota in '$location': current=$($laHit.CurrentValue), needed=1, limit=$($laHit.Limit).")
                    }
                }
                else {
                    $warnings.Add("Log Analytics workspace quota check unverified in '$location': usage entry absent.")
                }
            }
            else {
                $sc = if ($null -eq $laResp) { 'null' } else { [string]$laResp.StatusCode }
                $warnings.Add("Log Analytics workspace quota check unverified in '$location' (HTTP $sc).")
            }
        }
        catch {
            $warnings.Add("Log Analytics workspace quota check unverified in '$location': $($_.Exception.Message)")
        }
    }

    $ncPf = if ($Config.Contains('namingConvention') -and $Config['namingConvention'] -is [System.Collections.IDictionary]) { $Config['namingConvention'] } else { @{} }
    $neededStorageAccounts = 0
    if ($deployFsPf -and $storageBackendPf -ine 'anf') {
        $neededStorageAccounts += 1
        if ($ncPf.Contains('fslogixOfficeStoragePrefix') -and -not [string]::IsNullOrWhiteSpace([string]$ncPf['fslogixOfficeStoragePrefix'])) {
            $neededStorageAccounts += 1
        }
    }
    if ($ncPf.Contains('imageManagementStoragePrefix') -and -not [string]::IsNullOrWhiteSpace([string]$ncPf['imageManagementStoragePrefix'])) {
        $neededStorageAccounts += 1
    }
    if (($deployFsPf -and $storageBackendPf -ine 'anf') -or $enableMonitoringEff) {
        $neededStorageAccounts = [Math]::Max(1, $neededStorageAccounts)
    }
    if (Get-Command -Name 'Get-AzStorageUsage' -ErrorAction SilentlyContinue) {
        try {
            $stUsages = @(Get-AzStorageUsage -Location $location -DefaultProfile $tCtx -ErrorAction SilentlyContinue)
            foreach ($su in $stUsages) {
                if ($null -eq $su) { continue }
                $suName = if ($su.Name -is [string]) {
                    $su.Name
                }
                elseif ($null -ne $su.Name -and $su.Name.PSObject.Properties['Value']) {
                    [string]$su.Name.Value
                }
                else {
                    [string]$su.Name
                }
                if ($suName -ieq 'StorageAccounts' -and $neededStorageAccounts -gt 0 -and ($su.CurrentValue + $neededStorageAccounts) -gt $su.Limit) {
                    $errors.Add("Insufficient Storage Account quota in '$location': current=$($su.CurrentValue), needed=$neededStorageAccounts, limit=$($su.Limit).")
                }
            }
        }
        catch {
            $warnings.Add("Storage quota check skipped: $($_.Exception.Message)")
        }
    }

    # 7. Soft-deleted Key Vault & Managed HSM name collision checks
    try {
        $kvOverride = if ($ncPf.Contains('keyVaultNameOverride') -and -not [string]::IsNullOrWhiteSpace([string]$ncPf['keyVaultNameOverride'])) {
            [string]$ncPf['keyVaultNameOverride']
        } else { '' }
        $deletedKvs = @(Get-AzKeyVault -InRemovedState -DefaultProfile $tCtx -ErrorAction SilentlyContinue)
        $prefix = ([string]$Config['identifier']).ToLowerInvariant()
        foreach ($dkv in $deletedKvs) {
            if (-not [string]::IsNullOrWhiteSpace($kvOverride) -and $dkv.VaultName -and $dkv.VaultName -ieq $kvOverride) {
                $errors.Add("Soft-deleted Key Vault '$($dkv.VaultName)' collides with namingConvention.keyVaultNameOverride '$kvOverride'; purge or choose a different vault name.")
            }
            elseif ($dkv.VaultName -and $dkv.VaultName.ToLowerInvariant().Contains($prefix)) {
                $warnings.Add("Soft-deleted Key Vault '$($dkv.VaultName)' matches identifier '$prefix'; purge or choose a new suffix if colliding.")
            }
        }

        $hsmCmd = Get-Command -Name 'Get-AzKeyVaultManagedHsm' -ErrorAction SilentlyContinue
        if ($null -ne $hsmCmd -and $hsmCmd.Parameters.ContainsKey('InRemovedState')) {
            $deletedHsms = @(Get-AzKeyVaultManagedHsm -InRemovedState -DefaultProfile $tCtx -ErrorAction SilentlyContinue)
            foreach ($dh in $deletedHsms) {
                if (-not [string]::IsNullOrWhiteSpace($kvOverride) -and $dh.Name -and $dh.Name -ieq $kvOverride) {
                    $errors.Add("Soft-deleted Managed HSM '$($dh.Name)' collides with namingConvention.keyVaultNameOverride '$kvOverride'; purge or choose a different vault name.")
                }
                elseif ($dh.Name -and $dh.Name.ToLowerInvariant().Contains($prefix)) {
                    $warnings.Add("Soft-deleted Managed HSM '$($dh.Name)' matches identifier '$prefix'.")
                }
            }
        }
        else {
            $restResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$targetSub/providers/Microsoft.KeyVault/locations/$location/deletedManagedHSMs?api-version=2023-07-01" -DefaultProfile $tCtx -ErrorAction SilentlyContinue
            if ($null -ne $restResp -and $restResp.StatusCode -eq 200 -and -not [string]::IsNullOrWhiteSpace($restResp.Content)) {
                $parsedHsm = Read-DeployJsonSafe -RawText $restResp.Content
                foreach ($item in @($parsedHsm['value'])) {
                    $itemName = if ($item['name']) { [string]$item['name'] } else { '' }
                    if (-not [string]::IsNullOrWhiteSpace($kvOverride) -and -not [string]::IsNullOrWhiteSpace($itemName) -and $itemName -ieq $kvOverride) {
                        $errors.Add("Soft-deleted Managed HSM '$itemName' collides with namingConvention.keyVaultNameOverride '$kvOverride'; purge or choose a different vault name.")
                    }
                    elseif (-not [string]::IsNullOrWhiteSpace($itemName) -and $itemName.ToLowerInvariant().Contains($prefix)) {
                        $warnings.Add("Soft-deleted Managed HSM '$itemName' matches identifier '$prefix'.")
                    }
                }
            }
        }
    }
    catch {
        $warnings.Add("Soft-deleted vault collision check encountered an error: $($_.Exception.Message)")
    }

    return [pscustomobject]@{
        Passed                           = ($errors.Count -eq 0)
        Errors                           = @($errors.ToArray())
        Warnings                         = @($warnings.ToArray())
        CloudParity                      = $cloudParity
        SecurityWaivers                  = $waiverRes
        RequiresCostEstimateReevaluation = $requiresCostReeval
        MeteredWaiverControlIds          = @($waiverRes.MeteredWaiverControlIds)
        OwnershipBaseline                = [ordered]@{
            labRunId               = [string]$Config['labRunId']
            approvedSubscriptions  = [string[]]@($approved | ForEach-Object { ([string]$_).ToLowerInvariant() })
            preExistingResourceIds = [string[]]@($preExistingResSet | ForEach-Object { [string]$_ })
        }
    }
}

#endregion

#region Pricing & Written Cost Estimate v2 & Spend Gate

function Escape-ODataLiteral {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    param([string]$Value)
    return $Value.Replace("'", "''")
}

function Parse-QueryStringMap {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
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

function Test-ValidNextPageLink {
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

    $qs = Parse-QueryStringMap -Query $uri.Query
    if (-not $qs.ContainsKey('api-version') -or $qs['api-version'] -cne $ExpectedApiVersion) { return $false }
    if (-not $qs.ContainsKey('currencyCode') -or $qs['currencyCode'] -cne $ExpectedCurrencyCode) { return $false }
    if (-not $qs.ContainsKey('meterRegion') -or $qs['meterRegion'] -cne $ExpectedMeterRegion) { return $false }
    if (-not $qs.ContainsKey('$filter') -or $qs['$filter'] -cne $ExpectedFilter) { return $false }
    return $true
}

function Resolve-MeterNeedsForConfig {
    param(
        [System.Collections.IDictionary]$Config,
        [System.Collections.IDictionary]$Contract
    )

    $pathKey = [string]$Config['path']
    $mat = $Contract['pathMatrix'][$pathKey]
    $needed = [ordered]@{}

    if ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) {
        $rawHosts = $Config['sessionHostCount']
        if ($rawHosts -is [bool] -or ($rawHosts -is [string] -and [string]::IsNullOrWhiteSpace($rawHosts))) {
            throw "Invalid sessionHostCount '$rawHosts'; expected integer >= 0."
        }
        $hostsDouble = [double]$rawHosts
        if ([double]::IsNaN($hostsDouble) -or [double]::IsInfinity($hostsDouble) -or $hostsDouble -lt 0 -or ([decimal]$hostsDouble -ne [math]::Truncate([decimal]$hostsDouble))) {
            throw "Invalid sessionHostCount '$rawHosts'; expected integer >= 0."
        }
    }
    $hosts = if ($pathKey -eq 'poc' -and $Config['deployFSLogixStorage'] -ne $false) { 2 } elseif ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 1 }
    $vmSku = if ($Config.Contains('virtualMachineSize')) { [string]$Config['virtualMachineSize'] } else { 'Standard_D4ads_v5' }
    $needed["vm:$vmSku"] = [decimal]$hosts

    $deployNet = if ($Config.Contains('deployNetworking')) { [bool]$Config['deployNetworking'] } else { [bool]$mat['supportsNetworkingStep'] }
    $deploySs = if ($Config.Contains('deploySharedServices')) { [bool]$Config['deploySharedServices'] } else { [bool]$mat['supportsSharedServicesStep'] }
    $defaultRouting = if ($Config.Contains('defaultRouting')) { [string]$Config['defaultRouting'] } elseif ($deployNet) { 'nat' } else { 'default' }
    $ua = if ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) { $Config['usageAssumptions'] } else { @{} }

    $natActive = ($pathKey -eq 'poc' -or ($deployNet -and $defaultRouting -eq 'nat') -or ($ua.Contains('natGatewayCount') -and [decimal]$ua['natGatewayCount'] -gt 0))
    if ($natActive) {
        $ngQty = if ($ua.Contains('natGatewayCount') -and [decimal]$ua['natGatewayCount'] -gt 0) { [decimal]$ua['natGatewayCount'] } else { [decimal]1 }
        $pipQty = if ($ua.Contains('publicIpCount') -and [decimal]$ua['publicIpCount'] -gt 0) { [decimal]$ua['publicIpCount'] } else { [decimal]1 }
        $needed['natGateway:Standard'] = $ngQty
        $needed['publicIp:Static'] = $pipQty
    }
    if ($deployNet -and $defaultRouting -eq 'nva') {
        $nvaGb = if ($ua.Contains('nvaDataProcessedGb')) { [decimal]$ua['nvaDataProcessedGb'] } else { [decimal]0 }
        if ($nvaGb -gt 0) { $needed['nva:DataProcessed'] = $nvaGb }
    }

    $monitoring = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } else { [bool]$mat['defaultEnableMonitoring'] }
    $isLabMeter = ($Config['isLab'] -eq $true)
    $autoLabNewMonitoring = ($pathKey -eq 'automated' -and $isLabMeter -and $monitoring -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true)
    if ($monitoring) {
        if ($Config['reuseExistingLogAnalyticsWorkspace'] -eq $true) {
            $ing = if ($Config.Contains('estimatedMonthlyIngestionGb') -and [decimal]$Config['estimatedMonthlyIngestionGb'] -gt 0) { [decimal]$Config['estimatedMonthlyIngestionGb'] } else { [decimal]1 }
            $needed['logAnalytics:PerGB2018'] = $ing
        }
        else {
            $minQuota = [decimal]$Contract['safeLimits']['minDailyQuotaGb']
            $maxQuota = [decimal]$Contract['safeLimits']['maxDailyQuotaGb']
            $defaultQuota = if ($autoLabNewMonitoring) {
                [math]::Max([decimal]0.5, [decimal]$Contract['safeLimits']['defaultDailyQuotaGb'])
            }
            else {
                [decimal]$Contract['safeLimits']['defaultDailyQuotaGb']
            }
            $dailyQuotaGb = if ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb']) {
                $rawQuota = $Config['logAnalyticsDailyQuotaGb']
                if ($rawQuota -is [bool] -or ($rawQuota -is [string] -and [string]::IsNullOrWhiteSpace($rawQuota))) {
                    throw "Invalid logAnalyticsDailyQuotaGb '$rawQuota'; expected finite number."
                }
                $quotaDouble = [double]$rawQuota
                if ([double]::IsNaN($quotaDouble) -or [double]::IsInfinity($quotaDouble)) {
                    throw "Invalid logAnalyticsDailyQuotaGb '$rawQuota'; expected finite number."
                }
                [math]::Round([decimal]$rawQuota, 6)
            }
            else {
                $defaultQuota
            }
            if ($dailyQuotaGb -lt $minQuota -or $dailyQuotaGb -gt $maxQuota) {
                throw "logAnalyticsDailyQuotaGb ($dailyQuotaGb) must be between $minQuota and $maxQuota."
            }
            if ($autoLabNewMonitoring -and $dailyQuotaGb -lt [decimal]0.5) {
                throw "Invalid logAnalyticsDailyQuotaGb ($dailyQuotaGb) for automated lab monitoring; minimum is 0.5 GB/day (brief uncapped pre-PATCH ingestion window applies before Set-DeployLogAnalyticsWorkspaceCap runs)."
            }
            $needed['logAnalytics:PerGB2018'] = [math]::Round($dailyQuotaGb * [decimal]$Contract['safeLimits']['ceilingMonthDays'], 4)
        }
    }

    $deployFs = if ($Config.Contains('deployFSLogixStorage')) { [bool]$Config['deployFSLogixStorage'] } else { [bool]$mat['defaultDeployFSLogixStorage'] }
    $storageBackend = if ($Config.Contains('storageBackend') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storageBackend'])) { [string]$Config['storageBackend'] } else { 'azureFiles' }
    if ($deployFs) {
        if ($storageBackend -eq 'anf') {
            $anfMinTiB = [decimal]$Contract['safeLimits']['anfPoolSizeTiBMin']
            $anfDefaultTiB = [decimal]$Contract['safeLimits']['anfPoolSizeTiBDefault']
            $hasExplicitAnf = ($ua.Contains('anfCapacityPoolTiB') -and [decimal]$ua['anfCapacityPoolTiB'] -gt 0)
            $actualAnfTiB = if ($hasExplicitAnf) { [decimal]$ua['anfCapacityPoolTiB'] } else { $anfDefaultTiB }
            $effectiveMinTiB = if ($hasExplicitAnf) { $anfMinTiB } else { $anfDefaultTiB }
            $needed['anf:capacityPoolTiB'] = [math]::Max($actualAnfTiB, $effectiveMinTiB)

            $anfFlexQty = if ($ua.Contains('anfFlexibleThroughputMiBps')) { [decimal]$ua['anfFlexibleThroughputMiBps'] } else { [decimal]1 }
            if ($anfFlexQty -gt 0) {
                $needed['anf:flexibleThroughput'] = $anfFlexQty
            }
        }
        else {
            $filesGiB = if ($ua.Contains('filesProvisionedGiB')) { [decimal]$ua['filesProvisionedGiB'] } else { [decimal]100 }
            if ($filesGiB -gt 0) {
                $needed['files:Premium_LRS'] = $filesGiB
            }
        }
    }

    if ($Config['deployDDoSNetworkProtection'] -eq $true) {
        $needed['ddos:NetworkProtection'] = [decimal]1
    }
    if ($Config['virtualNetworkGatewayOnHub'] -eq $true -or ($ua.Contains('vpnGatewayCount') -and [decimal]$ua['vpnGatewayCount'] -gt 0)) {
        $needed['vpnGateway:VpnGw1'] = if ($ua.Contains('vpnGatewayCount') -and [decimal]$ua['vpnGatewayCount'] -gt 0) { [decimal]$ua['vpnGatewayCount'] } else { [decimal]1 }
    }
    $explicitHelperCount = if ($ua.Contains('helperVmCount') -and [decimal]$ua['helperVmCount'] -gt 0) { [decimal]$ua['helperVmCount'] } else { [decimal]0 }
    $helperHosts = if ($pathKey -eq 'automated') {
        [math]::Max([decimal]1, $explicitHelperCount)
    }
    elseif ($Config['enableHelperVm'] -eq $true -or $explicitHelperCount -gt 0) {
        if ($explicitHelperCount -gt 0) { $explicitHelperCount } else { [decimal]1 }
    }
    else {
        [decimal]0
    }
    if ($helperHosts -gt 0) {
        $helperSku = if ($Config.Contains('deploymentVirtualMachineSize') -and -not [string]::IsNullOrWhiteSpace([string]$Config['deploymentVirtualMachineSize'])) {
            [string]$Config['deploymentVirtualMachineSize']
        }
        else {
            'Standard_D2ads_v5'
        }
        if ($helperSku -cnotmatch '\AStandard_[A-Za-z0-9_]{2,40}\z') {
            throw "Invalid deploymentVirtualMachineSize '$helperSku'."
        }
        $needed["helperVm:$helperSku"] = $helperHosts
    }

    # OS disks for session hosts + helper VMs
    $osDiskCount = [decimal]$hosts + $helperHosts
    $useStdSsd = ($Config.Contains('diskSku') -and [string]$Config['diskSku'] -eq 'StandardSSD_LRS')
    if ($useStdSsd) {
        $e10Qty = if ($ua.Contains('standardSsdDiskCount')) { [decimal]$ua['standardSsdDiskCount'] } else { $osDiskCount }
        if ($e10Qty -gt 0) { $needed['disk:E10_LRS'] = $e10Qty }
        if ($ua.Contains('premiumDiskCount') -and [decimal]$ua['premiumDiskCount'] -gt 0) {
            $needed['disk:P10_LRS'] = [decimal]$ua['premiumDiskCount']
        }
    }
    else {
        $p10Qty = if ($ua.Contains('premiumDiskCount')) { [decimal]$ua['premiumDiskCount'] } else { $osDiskCount }
        if ($p10Qty -gt 0) { $needed['disk:P10_LRS'] = $p10Qty }
        if ($ua.Contains('standardSsdDiskCount') -and [decimal]$ua['standardSsdDiskCount'] -gt 0) {
            $needed['disk:E10_LRS'] = [decimal]$ua['standardSsdDiskCount']
        }
    }

    $diskKeyMgmt = if ($Config.Contains('keyManagementDisks')) { [string]$Config['keyManagementDisks'] } else { [string]$mat['defaultKeyManagementDisks'] }
    $fsKeyMgmt = if ($Config.Contains('fslogixKeyManagementStorage')) { [string]$Config['fslogixKeyManagementStorage'] } else { 'PlatformManaged' }
    if ($diskKeyMgmt -eq 'CustomerManagedHSM' -or $fsKeyMgmt -eq 'CustomerManagedHSM') {
        $needed['managedHsm:StandardB1'] = [decimal]1
    }

    # Stage-implied meters (auto-included when stage is enabled unless explicitly zeroed in usageAssumptions)
    $addStageImplied = {
        param([string]$MeterKey, [string]$QuantitySource, [bool]$StageActive, [decimal]$DefaultQty, [switch]$StrictGate)
        if ($StageActive) {
            $qtyVal = if ($ua.Contains($QuantitySource)) { [decimal]$ua[$QuantitySource] } else { $DefaultQty }
            if ($qtyVal -gt 0) { $needed[$MeterKey] = $qtyVal }
        }
        elseif (-not $StrictGate -and $ua.Contains($QuantitySource) -and [decimal]$ua[$QuantitySource] -gt 0) {
            $needed[$MeterKey] = [decimal]$ua[$QuantitySource]
        }
    }

    $peActive = ($deploySs -or $deployFs -or $diskKeyMgmt -eq 'CustomerManagedHSM' -or $fsKeyMgmt -eq 'CustomerManagedHSM')
    & $addStageImplied 'privateEndpoint:Standard' 'privateEndpointCount' $peActive ([decimal]1)
    & $addStageImplied 'privateEndpoint:DataProcessed' 'privateEndpointDataProcessedGb' $peActive ([decimal]1)
    & $addStageImplied 'privateDnsZone:Zone' 'privateDnsZoneCount' $deployNet ([decimal]1)
    & $addStageImplied 'privateDns:Queries' 'privateDnsQueryCount' $deployNet ([decimal]1000000)
    & $addStageImplied 'natGateway:DataProcessed' 'natGatewayDataProcessedGb' $natActive ([decimal]1)

    $backupVmEnabled = ($Config['recoveryServices'] -eq $true -or $Config['enableFSLogixBackup'] -eq $true -or $Config['deployFSLogixBackupVault'] -eq $true)
    $rsvActive = (($pathKey -in @('standard', 'automated') -and $deployFs) -or $backupVmEnabled)
    & $addStageImplied 'recoveryServicesVault:Base' 'recoveryServicesVaultCount' $rsvActive ([decimal]1)

    $bvActive = ($deploySs -and $deployFs)
    & $addStageImplied 'backupVault:Base' 'backupVaultCount' $bvActive ([decimal]1)

    $egressActive = ($deployNet -or $hosts -gt 1 -or $deployFs)
    & $addStageImplied 'network:InterAzEgress' 'networkInterAzEgressGb' $egressActive ([decimal]1)

    & $addStageImplied 'dcr:DropProcessing' 'dcrDropProcessingGb' $monitoring ([decimal]1) -StrictGate

    # Include any remaining explicit usageAssumptions keys mapped in meterDefinitions (excluding feature/stage-gated keys handled above)
    $featureGatedSources = @(
        'sessionHostCount', 'filesProvisionedGiB', 'anfCapacityPoolTiB', 'anfFlexibleThroughputMiBps',
        'natGatewayCount', 'publicIpCount', 'helperVmCount', 'vpnGatewayCount',
        'recoveryServicesVaultCount', 'backupVaultCount', 'managedHsmCount', 'ddosCount',
        'logAnalyticsMonthlyGb', 'premiumDiskCount', 'standardSsdDiskCount',
        'privateEndpointCount', 'privateEndpointDataProcessedGb', 'privateDnsZoneCount',
        'privateDnsQueryCount', 'natGatewayDataProcessedGb', 'networkInterAzEgressGb', 'dcrDropProcessingGb'
    )
    if ($ua.Count -gt 0) {
        foreach ($mDef in $Contract['meterDefinitions']) {
            $qSrc = [string]$mDef['quantitySource']
            $mKey = [string]$mDef['meterKey']
            if ($featureGatedSources -contains $qSrc) { continue }
            if ($qSrc -eq 'nvaDataProcessedGb' -and $defaultRouting -ne 'nva') { continue }
            if ($ua.Contains($qSrc) -and [decimal]$ua[$qSrc] -gt 0 -and -not $needed.Contains($mKey)) {
                $needed[$mKey] = [decimal]$ua[$qSrc]
            }
        }
    }

    return $needed
}

function New-DeployPricesHttpHandler {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Constructs an in-memory HttpMessageHandler; no system state mutation.')]
    [CmdletBinding()]
    param()
    $h = [System.Net.Http.SocketsHttpHandler]::new()
    $h.SslOptions.EnabledSslProtocols = [System.Security.Authentication.SslProtocols]::Tls12 -bor [System.Security.Authentication.SslProtocols]::Tls13
    $h.UseCookies = $false
    $h.Credentials = $null
    $h.PreAuthenticate = $false
    $h.AllowAutoRedirect = $false
    $h.MaxResponseHeadersLength = 64
    $h.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    return $h
}

function Get-DeployPrices {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [switch]$LivePricing,
        [System.Collections.IDictionary]$CachedLivePrices,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$HttpRequester,
        [System.Net.Http.HttpMessageHandler]$HttpHandler,
        [scriptblock]$ClockFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $contract = $bundle.Contract
    $snapshot = $bundle.RetailPrices
    $limits = $contract['safeLimits']
    $cloud = [string]$Config['cloud']
    $region = [string]$Config['location']

    $snapTs = Test-IsoUtcTimestamp -Value ([string]$snapshot['pricedAtUtc'])
    $snapAgeDays = if ($snapTs.Valid) { [int][math]::Floor(($NowUtc - $snapTs.ParsedUtc).TotalDays) } else { [int]::MaxValue }
    $staleWarning = ($snapAgeDays -gt [int]$limits['snapshotWarnDays'])

    # Map snapshot items
    $snapLookup = @{}
    foreach ($item in $snapshot['items']) {
        $k = "$($item['cloud'])|$($item['region'])|$($item['meterKey'])"
        $snapLookup[$k] = $item
    }

    $resolveFromItems = {
        param([object[]]$ItemsList, [string]$SourceName, [string]$PricedAt)
        $resolved = [ordered]@{}
        $lookupMap = @{}
        foreach ($it in $ItemsList) {
            $lookupMap["$($it['cloud'])|$($it['region'])|$($it['meterKey'])"] = $it
        }
        foreach ($mDef in $contract['meterDefinitions']) {
            $mk = [string]$mDef['meterKey']
            $allowedUnits = if ($mDef.Contains('allowedUnits')) { @($mDef['allowedUnits']) } else { @([string]$mDef['unit']) }
            $hit = $null
            $exactKey = "$cloud|$region|$mk"
            $globalKey = "$cloud|Global|$mk"
            if ($lookupMap.ContainsKey($exactKey)) {
                $hit = $lookupMap[$exactKey]
            }
            elseif ($cloud -eq 'commercial' -and $lookupMap.ContainsKey($globalKey)) {
                $hit = $lookupMap[$globalKey]
            }
            if ($null -ne $hit) {
                $u = [string]$hit['unit']
                if (-not ($allowedUnits -contains $u)) {
                    throw "Unrecognized billing unit '$u' for meter '$mk' (allowed: $($allowedUnits -join ', '))."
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
                if ($rp -lt 0 -or $rp -gt [decimal]$limits['maxEstimateUsdSanity']) {
                    throw "Meter '$mk' price '$rp' out of sanity bounds."
                }
                $resolved[$mk] = [ordered]@{
                    meterKey    = $mk
                    unit        = $u
                    retailPrice = $rp
                    region      = [string]$hit['region']
                }
            }
        }
        $neededDyn = Resolve-MeterNeedsForConfig -Config $Config -Contract $contract
        foreach ($dmk in $neededDyn.Keys) {
            if ($resolved.Contains($dmk)) { continue }
            if ($dmk -notmatch '\A(?:vm|helperVm):Standard_[A-Za-z0-9_]{2,40}\z') { continue }
            $exactKey = "$cloud|$region|$dmk"
            if (-not $lookupMap.ContainsKey($exactKey)) { continue }
            $hit = $lookupMap[$exactKey]
            $u = [string]$hit['unit']
            if ($u -cne '1 Hour') {
                throw "Unrecognized billing unit '$u' for meter '$dmk' (allowed: 1 Hour)."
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
            if ($rp -lt 0 -or $rp -gt [decimal]$limits['maxEstimateUsdSanity']) {
                throw "Meter '$dmk' price '$rp' out of sanity bounds."
            }
            $resolved[$dmk] = [ordered]@{
                meterKey    = $dmk
                unit        = $u
                retailPrice = $rp
                region      = [string]$hit['region']
            }
            if ($hit -is [System.Collections.IDictionary] -and $hit.Contains('commitmentRates') -and $hit['commitmentRates'] -is [System.Collections.IDictionary]) {
                $resolved[$dmk]['commitmentRates'] = $hit['commitmentRates']
            }
        }
        return [pscustomobject]@{
            PriceSource    = $SourceName
            PricedAtUtc    = $PricedAt
            AgeDays        = $snapAgeDays
            StaleWarning   = $staleWarning
            UsedLive       = ($SourceName -ne [string]$snapshot['priceSource'])
            FallbackReason = $null
            Items          = $resolved
            RawItems       = $ItemsList
        }
    }

    # Check cached live prices TTL on resume
    if ($null -ne $CachedLivePrices -and $CachedLivePrices.Contains('pricedAtUtc')) {
        $cacheTs = Test-IsoUtcTimestamp -Value ([string]$CachedLivePrices['pricedAtUtc'])
        $ttlMin = [int]$limits['livePriceTtlMinutes']
        if ($cacheTs.Valid -and ($NowUtc - $cacheTs.ParsedUtc).TotalMinutes -le $ttlMin -and -not $LivePricing) {
            return (& $resolveFromItems @($CachedLivePrices['items']) 'cached-live-prices' ([string]$CachedLivePrices['pricedAtUtc']))
        }
    }

    if (-not $LivePricing -or $cloud -ne 'commercial') {
        $res = & $resolveFromItems @($snapshot['items']) ([string]$snapshot['priceSource']) ([string]$snapshot['pricedAtUtc'])
        if ($LivePricing -and $cloud -ne 'commercial') {
            $res.FallbackReason = 'Live pricing is only supported for commercial cloud; fell back to snapshot.'
        }
        return $res
    }

    # Opt-in live Commercial Retail Prices query with SocketsHttpHandler and strict atomic fallback
    $neededMeters = Resolve-MeterNeedsForConfig -Config $Config -Contract $contract
    $liveItems = [System.Collections.Generic.List[object]]::new()
    $maxPages = [int]$limits['maxLivePricePages']
    $maxRequests = [int]$limits['maxLivePriceRequests']
    $budgetSec = [int]$limits['livePriceBudgetSeconds']
    $maxJsonBytes = [int]$limits['maxJsonBytes']
    $apiVer = [string]$contract['retailPricesApiVersion']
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

        $regRx = Get-DeployContractRegex -Name 'region' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        $vmRx = Get-DeployContractRegex -Name 'vmSize' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if (-not $regRx.IsMatch($region)) { throw "Invalid region '$region' for live pricing query." }

        foreach ($mk in $neededMeters.Keys) {
            $mDef = $contract['meterDefinitions'] | Where-Object { [string]$_['meterKey'] -eq $mk } | Select-Object -First 1
            if ($null -eq $mDef) {
                if ($mk -match '\Avm:(Standard_[A-Za-z0-9_]{2,40})\z') {
                    $mDef = [ordered]@{
                        meterKey            = $mk
                        category            = 'active'
                        billingAggregation  = 'activeHourly'
                        fixedHorizonMode    = $null
                        unit                = '1 Hour'
                        allowedUnits        = @('1 Hour')
                        billingUnitQuantity = 1
                        quantitySource      = 'sessionHostCount'
                        quantityPeriod      = 'hour'
                        tierMode            = 'flat'
                        armFilterSpec       = [ordered]@{
                            serviceName        = 'Virtual Machines'
                            armSkuNameTemplate = $Matches[1]
                            armRegionSource    = 'configRegion'
                            priceType          = 'Consumption'
                        }
                        minFloorUsd         = 0.01
                    }
                }
                else { continue }
            }
            $spec = $mDef['armFilterSpec']
            $clauses = [System.Collections.Generic.List[string]]::new()
            $clauses.Add("priceType eq '$(Escape-ODataLiteral ([string]$spec['priceType']))'")
            $clauses.Add("serviceName eq '$(Escape-ODataLiteral ([string]$spec['serviceName']))'")
            if ($spec.Contains('productName')) { $clauses.Add("productName eq '$(Escape-ODataLiteral ([string]$spec['productName']))'") }
            if ($spec.Contains('skuName')) { $clauses.Add("skuName eq '$(Escape-ODataLiteral ([string]$spec['skuName']))'") }
            if ($spec.Contains('meterName')) { $clauses.Add("meterName eq '$(Escape-ODataLiteral ([string]$spec['meterName']))'") }
            if ($spec.Contains('armSkuNameTemplate')) {
                $skuVal = [string]$spec['armSkuNameTemplate']
                if (-not $vmRx.IsMatch($skuVal)) { throw "Invalid armSkuName '$skuVal'." }
                $clauses.Add("armSkuName eq '$(Escape-ODataLiteral $skuVal)'")
            }
            $srcReg = [string]$spec['armRegionSource']
            switch ($srcReg) {
                'Global'       { $armReg = 'Global'; $storedReg = 'Global' }
                'empty'        { $armReg = ''; $storedReg = 'Global' }
                'configRegion' { $armReg = $region; $storedReg = $region }
                default        { throw "Unsupported armRegionSource '$srcReg' for meter '$mk'." }
            }
            $clauses.Add("armRegionName eq '$(Escape-ODataLiteral $armReg)'")
            $filterExpr = $clauses -join ' and '
            $baseUrl = "https://prices.azure.com/api/retail/prices?api-version=$apiVer&currencyCode='USD'&meterRegion='primary'&`$filter=$([Uri]::EscapeDataString($filterExpr))"

            $matchedForMeter = [System.Collections.Generic.List[object]]::new()
            $nextUrl = $baseUrl
            $page = 0

            while (-not [string]::IsNullOrWhiteSpace($nextUrl)) {
                $page++
                if ($page -gt $maxPages) { throw "Exceeded maxLivePricePages ($maxPages) for '$mk'." }
                if ((& $getClock) -gt $deadline) { throw "Live pricing wall-clock budget ($budgetSec s) exceeded." }

                $retries = 0
                $rawBody = $null
                while ($true) {
                    if ((& $getClock) -gt $deadline) { throw "Live pricing wall-clock budget ($budgetSec s) exceeded." }
                    $reqCount++
                    if ($reqCount -gt $maxRequests) { throw "Exceeded maxLivePriceRequests ($maxRequests)." }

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
                foreach ($it in @($payload['Items'])) {
                    if ([string]$it['currencyCode'] -cne 'USD') { continue }
                    if (-not [bool]$it['isPrimaryMeterRegion']) { continue }
                    $rp = [decimal]::Parse([string]$it['retailPrice'], [System.Globalization.CultureInfo]::InvariantCulture)
                    if ($rp -le 0 -or $rp -gt [decimal]$limits['maxEstimateUsdSanity']) { continue }
                    $u = [string]$it['unitOfMeasure']
                    $allowedUnits = if ($mDef.Contains('allowedUnits')) { @($mDef['allowedUnits']) } else { @([string]$mDef['unit']) }
                    if (-not ($allowedUnits -contains $u)) {
                        throw "Unrecognized live billing unit '$u' for '$mk'."
                    }
                    # Preserve tierMinimumUnits for flat vs graduated evaluation
                    $tierMin = if ($it.Contains('tierMinimumUnits') -and $null -ne $it['tierMinimumUnits']) {
                        [decimal]::Parse([string]$it['tierMinimumUnits'], [System.Globalization.CultureInfo]::InvariantCulture)
                    } else { [decimal]0 }
                    $matchedForMeter.Add([ordered]@{
                        cloud            = 'commercial'
                        region           = $storedReg
                        meterKey         = $mk
                        unit             = $u
                        retailPrice      = $rp
                        tierMinimumUnits = $tierMin
                        skuName          = if ($it.Contains('skuName')) { [string]$it['skuName'] } else { '' }
                        meterName        = if ($it.Contains('meterName')) { [string]$it['meterName'] } else { '' }
                        productName      = if ($it.Contains('productName')) { [string]$it['productName'] } else { '' }
                    })
                }

                $nl = $payload['NextPageLink']
                if ($null -eq $nl -or [string]::IsNullOrWhiteSpace([string]$nl)) {
                    $nextUrl = $null
                }
                else {
                    if (-not (Test-ValidNextPageLink -NextUrl ([string]$nl) -ExpectedApiVersion $apiVer -ExpectedCurrencyCode "'USD'" -ExpectedMeterRegion "'primary'" -ExpectedFilter $filterExpr)) {
                        throw "Rejected untrusted NextPageLink in Retail Prices API response."
                    }
                    $nextUrl = [string]$nl
                }
            }

            if ($matchedForMeter.Count -eq 1) {
                $liveItems.Add($matchedForMeter[0])
            }
            elseif ($matchedForMeter.Count -gt 1) {
                if ([string]$mDef['tierMode'] -eq 'graduated') {
                    $sortedTiers = @($matchedForMeter | Sort-Object { [decimal]$_['tierMinimumUnits'] })
                    $modeledQty = [decimal]$neededMeters[$mk]
                    $billQty = [decimal]$mDef['billingUnitQuantity']
                    $mQty = if ([string]$mDef['quantityPeriod'] -eq 'hour') { $modeledQty * [decimal]$limits['ceilingMonthHours'] } elseif ([string]$mDef['quantityPeriod'] -eq 'day') { $modeledQty * [decimal]$limits['ceilingMonthDays'] } else { $modeledQty }
                    $unitsCount = $mQty / $billQty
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
                    $chosen = [ordered]@{
                        cloud       = 'commercial'
                        region      = $storedReg
                        meterKey    = $mk
                        unit        = [string]$sortedTiers[0]['unit']
                        retailPrice = $effRate
                    }
                    $liveItems.Add($chosen)
                }
                elseif ($mk -match '\A(?:vm|helperVm):') {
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
        $res = & $resolveFromItems $liveItems.ToArray() 'azure-retail-prices-live' $nowIso
        $res | Add-Member -NotePropertyName 'ApiVersion' -NotePropertyValue $apiVer -Force
        return $res
    }
    catch {
        # All-or-nothing atomic fallback to snapshot
        $fb = & $resolveFromItems @($snapshot['items']) ([string]$snapshot['priceSource']) ([string]$snapshot['pricedAtUtc'])
        $fb.FallbackReason = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $_.Exception.Message)
        return $fb
    }
    finally {
        if ($null -ne $client) { $client.Dispose() }
        if ($ownsHandler -and $null -ne $handler) { $handler.Dispose() }
    }
}

function Assert-DeployLivePricingPolicy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $PriceData,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [switch]$LivePricing,
        [switch]$Unattended
    )

    if (-not $LivePricing -or $PriceData.UsedLive) {
        return
    }
    $reason = if (-not [string]::IsNullOrWhiteSpace([string]$PriceData.FallbackReason)) {
        [string]$PriceData.FallbackReason
    } else {
        'unknown live-pricing fallback'
    }
    if ($Unattended -and ([string]$Config['cloud']) -eq 'commercial') {
        throw "Unattended -LivePricing fell back to bundled snapshot ($($PriceData.PriceSource)): $reason. Omit -LivePricing to use deterministic snapshot pricing or retry when Azure Retail Prices API is reachable."
    }
    Write-Warning "Live pricing fell back to bundled snapshot ($($PriceData.PriceSource)): $reason"
}

function Get-DeployCostEstimate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)]
        $PriceData,
        [string]$GoBatchRef,
        [switch]$AllowSmallUnknownCeiling,
        [string]$SmallCeilingJustification,
        [decimal]$RetryBufferUsd = 5.0,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $contract = $bundle.Contract
    $limits = $contract['safeLimits']
    $cleanup = $contract['cleanupDefaults']
    $pathKey = [string]$Config['path']
    $mat = $contract['pathMatrix'][$pathKey]

    $hasHorizonDays = $Config.Contains('horizonDays') -and $null -ne $Config['horizonDays']
    $hasHorizonHours = $Config.Contains('horizonHours') -and $null -ne $Config['horizonHours']
    if ($hasHorizonDays -and $hasHorizonHours) {
        throw 'Cannot specify both horizonDays and horizonHours.'
    }
    $horizonHours = $null
    if ($hasHorizonHours) {
        if ($Config['isLab'] -ne $true) {
            throw 'horizonHours is only permitted when isLab is true.'
        }
        $rawHh = $Config['horizonHours']
        if ($rawHh -is [bool] -or $rawHh -is [string] -or ([decimal]$rawHh -ne [math]::Truncate([decimal]$rawHh))) {
            throw 'horizonHours must be an integer between 1 and 24.'
        }
        $horizonHours = [int]$rawHh
        if ($horizonHours -lt 1 -or $horizonHours -gt 24) {
            throw 'horizonHours must be an integer between 1 and 24.'
        }
        $horizonDays = 1
        $effectiveHours = [decimal]$horizonHours
        $effectiveDays = $effectiveHours / [decimal]24
    }
    else {
        $horizonDays = if ($hasHorizonDays) { [int]$Config['horizonDays'] } else { 31 }
        if ($horizonDays -lt 1 -or $horizonDays -gt 365) { throw 'horizonDays must be between 1 and 365.' }
        $effectiveHours = [decimal]24 * $horizonDays
        $effectiveDays = [decimal]$horizonDays
    }

    $monthHours = [decimal]$limits['ceilingMonthHours']   # 744
    $monthDays = [decimal]$limits['ceilingMonthDays']     # 31
    $shortHours = [decimal]$cleanup['shortMonthDivisorHours'] # 672

    $ceilings = if ($Config.Contains('unknownCeilings') -and $Config['unknownCeilings'] -is [System.Collections.IDictionary]) { $Config['unknownCeilings'] } else { @{} }
    $needed = Resolve-MeterNeedsForConfig -Config $Config -Contract $contract

    $activeHourlyUsd = [decimal]0
    $activeMonthlyUsd = [decimal]0
    $standingDailyUsd = [decimal]0
    $standingMonthlyUsd = [decimal]0
    $usageMonthlyUsd = [decimal]0
    $fixedHorizonUsd = [decimal]0

    $lines = [System.Collections.Generic.List[object]]::new()
    $unknownKeys = [System.Collections.Generic.List[string]]::new()
    $unresolvedUnknowns = [System.Collections.Generic.List[string]]::new()
    $smallCeilingWarnings = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $resolvedRates = @{}

    foreach ($mk in $needed.Keys) {
        $qty = [decimal]$needed[$mk]
        $mDef = $contract['meterDefinitions'] | Where-Object { [string]$_['meterKey'] -eq $mk } | Select-Object -First 1
        if ($null -eq $mDef) {
            if ($mk.StartsWith('vm:')) {
                $mDef = [ordered]@{
                    meterKey            = $mk
                    category            = 'active'
                    billingAggregation  = 'activeHourly'
                    fixedHorizonMode    = $null
                    unit                = '1 Hour'
                    billingUnitQuantity = 1
                    quantityPeriod      = 'hour'
                    minFloorUsd         = 0.01
                }
            }
            else { continue }
        }

        $category = [string]$mDef['category']
        $agg = [string]$mDef['billingAggregation']
        $fixedMode = if ($null -ne $mDef['fixedHorizonMode']) { [string]$mDef['fixedHorizonMode'] } else { 'prorateAfterFirstMonth' }
        $billQty = [decimal]$mDef['billingUnitQuantity']
        $minFloor = [decimal]$mDef['minFloorUsd']

        $priceHit = if ($PriceData.Items.Contains($mk)) { $PriceData.Items[$mk] } else { $null }
        $unitPrice = if ($null -ne $priceHit) { [decimal]$priceHit['retailPrice'] } else { $null }
        $unitStr = if ($null -ne $priceHit) { [string]$priceHit['unit'] } else { [string]$mDef['unit'] }

        $monthlyUsd = [decimal]0
        if ($null -eq $unitPrice) {
            $unknownKeys.Add($mk)
            if ($ceilings.Contains($mk) -and [decimal]$ceilings[$mk] -gt 0) {
                $cVal = [decimal]$ceilings[$mk]
                $effectiveMinFloor = if ($mk -eq 'managedHsm:StandardB1') { $minFloor * $shortHours } else { $minFloor }
                if ($cVal -lt $effectiveMinFloor) {
                    $smallCeilingWarnings.Add("Ceiling $cVal for '$mk' is below minFloorUsd ($effectiveMinFloor).")
                }
                $monthlyUsd = $cVal
                switch ($agg) {
                    'activeHourly' {
                        $hr = $monthlyUsd / $monthHours
                        $activeHourlyUsd += $hr
                        $activeMonthlyUsd += $monthlyUsd
                        $resolvedRates[$mk] = [ordered]@{ hourly = $hr / $qty; monthly = $monthlyUsd; fromCeiling = $true }
                    }
                    'standingDaily' {
                        $standingDailyUsd += ($monthlyUsd / $monthDays)
                        $standingMonthlyUsd += $monthlyUsd
                        $resolvedRates[$mk] = [ordered]@{ hourly = $monthlyUsd / $shortHours; monthly = $monthlyUsd; fromCeiling = $true }
                    }
                    'fixedMonthly' {
                        if ($category -eq 'usage') { $usageMonthlyUsd += $monthlyUsd } else { $standingMonthlyUsd += $monthlyUsd }
                        $mult = if ($fixedMode -eq 'ceilMonth') { [decimal][math]::Ceiling([double]($effectiveDays / [decimal]31)) } else { [decimal][math]::Max(1.0, [double]($effectiveDays / [decimal]31)) }
                        $fixedHorizonUsd += ($monthlyUsd * $mult)
                        $resolvedRates[$mk] = [ordered]@{ hourly = $monthlyUsd / $shortHours; monthly = $monthlyUsd; fromCeiling = $true }
                    }
                    'usageQuantity' {
                        $usageMonthlyUsd += $monthlyUsd
                        $resolvedRates[$mk] = [ordered]@{ monthly = $monthlyUsd; fromCeiling = $true }
                    }
                }
            }
            else {
                $unresolvedUnknowns.Add($mk)
            }
        }
        else {
            switch ($agg) {
                'activeHourly' {
                    $hr = ($qty / $billQty) * $unitPrice
                    $monthlyUsd = $hr * $monthHours
                    $activeHourlyUsd += $hr
                    $activeMonthlyUsd += $monthlyUsd
                    $resolvedRates[$mk] = [ordered]@{ hourly = $unitPrice; monthly = $monthlyUsd; fromCeiling = $false }
                }
                'standingDaily' {
                    $hr = if ($unitStr -match 'Hour') { ($qty / $billQty) * $unitPrice } else { (($qty / $billQty) * $unitPrice) / [decimal]24 }
                    $dy = $hr * [decimal]24
                    $monthlyUsd = if ($unitStr -match 'Hour') { $hr * $monthHours } else { $dy * $monthDays }
                    $standingDailyUsd += $dy
                    $standingMonthlyUsd += $monthlyUsd
                    $resolvedRates[$mk] = [ordered]@{ hourly = $unitPrice; monthly = $monthlyUsd; fromCeiling = $false }
                }
                'fixedMonthly' {
                    $monthlyUsd = if ($mk -eq 'anf:capacityPoolTiB' -and $unitStr -eq '1 GiB/Hour') {
                        $qty * [decimal]1024 * $unitPrice * $monthHours
                    } elseif ($unitStr -in @('1 Hour', '1/Hour')) {
                        ($qty / $billQty) * $unitPrice * $monthHours
                    } else {
                        ($qty / $billQty) * $unitPrice
                    }
                    if ($category -eq 'usage') { $usageMonthlyUsd += $monthlyUsd } else { $standingMonthlyUsd += $monthlyUsd }
                    $mult = if ($fixedMode -eq 'ceilMonth') { [decimal][math]::Ceiling([double]($effectiveDays / [decimal]31)) } else { [decimal][math]::Max(1.0, [double]($effectiveDays / [decimal]31)) }
                    $fixedHorizonUsd += ($monthlyUsd * $mult)
                    $resolvedRates[$mk] = [ordered]@{ monthly = $monthlyUsd; fromCeiling = $false }
                }
                'usageQuantity' {
                    $mQty = if ([string]$mDef['quantityPeriod'] -eq 'hour') { $qty * $monthHours } elseif ([string]$mDef['quantityPeriod'] -eq 'day') { $qty * $monthDays } else { $qty }
                    $monthlyUsd = ($mQty / $billQty) * $unitPrice
                    $usageMonthlyUsd += $monthlyUsd
                    $resolvedRates[$mk] = [ordered]@{ monthly = $monthlyUsd; fromCeiling = $false }
                }
            }
        }

        $lines.Add([ordered]@{
            meterKey           = $mk
            category           = [string]$mDef['category']
            billingAggregation = $agg
            qty                = $qty
            unit               = $unitStr
            unitPrice          = $unitPrice
            monthlyUsd         = [math]::Round($monthlyUsd, 2)
            status             = if ($null -ne $unitPrice) { 'priced' } else { 'unknown' }
        })
    }

    $usageAssumedDailyUsd = $usageMonthlyUsd / $monthDays
    $horizonUsd = [math]::Round(
        $fixedHorizonUsd +
        ($activeHourlyUsd * $effectiveHours) +
        ($standingDailyUsd * $effectiveDays) +
        ($usageAssumedDailyUsd * $effectiveDays),
        2
    )

    # 7 cleanup overrun terms
    $diskKeyMgmt = if ($Config.Contains('keyManagementDisks')) { [string]$Config['keyManagementDisks'] } else { [string]$mat['defaultKeyManagementDisks'] }
    $fsKeyMgmt = if ($Config.Contains('fslogixKeyManagementStorage')) { [string]$Config['fslogixKeyManagementStorage'] } else { 'PlatformManaged' }
    $hsmActive = ($diskKeyMgmt -eq 'CustomerManagedHSM' -or $fsKeyMgmt -eq 'CustomerManagedHSM')
    # Automated path without HSM activates 0d HSM retention; note keyVaults.bicep:134 still forces KV purge protection when deployDiskEncryptionSet: true or fslogixKeyManagementStorage contains CustomerManaged.
    $purgeLocks90 = ($Config['isLab'] -ne $true -or $Config['reuseExistingKeyVault'] -eq $true -or $Config['keyVaultEnablePurgeProtection'] -eq $true -or ($pathKey -eq 'automated' -and $hsmActive))
    $hsmDefaultRetention = [int]$limits['hsmPurgeProtectedDefaultRetentionDays']
    $hsmMinRetention = [int]$limits['hsmMinRetentionDays']
    $hsmRetentionDays = if (-not $hsmActive -or $purgeLocks90) {
        $hsmDefaultRetention
    }
    elseif ($Config.Contains('hsmRetentionDays') -and $null -ne $Config['hsmRetentionDays']) {
        $rawHsmRet = $Config['hsmRetentionDays']
        if ($rawHsmRet -is [bool] -or ($rawHsmRet -is [string] -and [string]::IsNullOrWhiteSpace($rawHsmRet))) {
            throw "Invalid hsmRetentionDays '$rawHsmRet'; expected integer."
        }
        [math]::Max($hsmMinRetention, [math]::Min($hsmDefaultRetention, [int]$rawHsmRet))
    }
    else {
        $hsmDefaultRetention
    }
    $hsmDef = $Contract['meterDefinitions'] | Where-Object { [string]$_['meterKey'] -eq 'managedHsm:StandardB1' } | Select-Object -First 1
    $hsmFloorHourlyUsd = if ($null -ne $hsmDef -and $hsmDef.Contains('minFloorUsd')) { [decimal]$hsmDef['minFloorUsd'] } else { [decimal]3.0 }
    $hsmOverrunHourlyUsd = [decimal]0
    if ($hsmActive) {
        if ($resolvedRates.ContainsKey('managedHsm:StandardB1')) {
            $hsmOverrunHourlyUsd = [math]::Max($hsmFloorHourlyUsd, [decimal]$resolvedRates['managedHsm:StandardB1']['hourly'])
        }
        else {
            $hsmOverrunHourlyUsd = $hsmFloorHourlyUsd
        }
        $warnings.Add("CustomerManagedHSM soft-delete keeps billing hourly (`$$($hsmFloorHourlyUsd.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture))/hr floor) for up to $hsmRetentionDays days until purged.")
    }
    $hsmOverrunUsd = if ($hsmActive) { [math]::Round([decimal]1 * $hsmRetentionDays * [decimal]24 * $hsmOverrunHourlyUsd, 2) } else { [decimal]0 }

    $backupMonthlyUsd = [decimal]0
    if ($resolvedRates.ContainsKey('recoveryServicesVault:Base')) { $backupMonthlyUsd += [decimal]$resolvedRates['recoveryServicesVault:Base']['monthly'] }
    if ($resolvedRates.ContainsKey('backupVault:Base')) { $backupMonthlyUsd += [decimal]$resolvedRates['backupVault:Base']['monthly'] }
    $backupSoftDeleteOverrunUsd = [math]::Round([decimal]0.5 * $backupMonthlyUsd, 2)

    $deployFs = if ($Config.Contains('deployFSLogixStorage')) { [bool]$Config['deployFSLogixStorage'] } else { [bool]$mat['defaultDeployFSLogixStorage'] }
    $storageBackend = if ($Config.Contains('storageBackend') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storageBackend'])) { [string]$Config['storageBackend'] } else { 'azureFiles' }
    $azureFilesMonthly = if ($resolvedRates.ContainsKey('files:Premium_LRS')) { [decimal]$resolvedRates['files:Premium_LRS']['monthly'] } else { [decimal]0 }
    $azureFilesSoftDeleteOverrunUsd = if ($deployFs -and $storageBackend -eq 'azureFiles') { [math]::Round([decimal]0.5 * $azureFilesMonthly, 2) } else { [decimal]0 }

    if ($deployFs -and $storageBackend -eq 'anf' -and $needed.Contains('anf:capacityPoolTiB')) {
        $anfMinTiB = [decimal]$limits['anfPoolSizeTiBMin']
        $anfDefaultTiB = [decimal]$limits['anfPoolSizeTiBDefault']
        $anfSizedTiB = [decimal]$needed['anf:capacityPoolTiB']
        $warnings.Add("ANF capacity pool sized at $anfSizedTiB TiB (Microsoft Learn official min: $anfMinTiB TiB; FederalAVD pinned template floor: $anfDefaultTiB TiB).")
    }

    $explicitLaOverrun = $null
    if ($Config.Contains('logAnalyticsOverrunUsd') -and $null -ne $Config['logAnalyticsOverrunUsd']) {
        $rawLaOverrun = $Config['logAnalyticsOverrunUsd']
        if ($rawLaOverrun -is [bool] -or ($rawLaOverrun -is [string] -and [string]::IsNullOrWhiteSpace($rawLaOverrun))) {
            throw "Invalid logAnalyticsOverrunUsd '$rawLaOverrun'; expected finite number >= 0."
        }
        $laDouble = [double]$rawLaOverrun
        if ([double]::IsNaN($laDouble) -or [double]::IsInfinity($laDouble) -or $laDouble -lt 0) {
            throw "Invalid logAnalyticsOverrunUsd '$rawLaOverrun'; expected finite number >= 0."
        }
        $explicitLaOverrun = [math]::Round([decimal]$rawLaOverrun, 2)
    }
    $monitoring = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } else { [bool]$mat['defaultEnableMonitoring'] }
    if ($pathKey -eq 'automated' -and $Config['isLab'] -eq $true -and $monitoring -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true) {
        $warnings.Add('Automated lab monitoring deploys Log Analytics uncapped until Set-DeployLogAnalyticsWorkspaceCap PATCHes dailyQuotaGb >= 0.5; a brief uncapped pre-PATCH ingestion window applies.')
    }
    $defaultLaOverrun = [decimal]$limits['defaultLogAnalyticsOverrunUsd']
    $logAnalyticsOverrunUsd = if ($monitoring -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true) {
        if ($null -ne $explicitLaOverrun) {
            $explicitLaOverrun
        }
        else {
            [math]::Round($defaultLaOverrun, 2)
        }
    } else {
        [decimal]0
    }

    $vmSku = if ($Config.Contains('virtualMachineSize')) { [string]$Config['virtualMachineSize'] } else { 'Standard_D4ads_v5' }
    $cleanupPolicy = if ($Config.Contains('failedSessionHostCleanupPolicy')) { [string]$Config['failedSessionHostCleanupPolicy'] } else { [string]$mat['defaultFailedCleanupPolicy'] }
    $survivorCount = if ($pathKey -eq 'automated' -and $cleanupPolicy -eq 'KeepOne') { 1 } else { 0 }
    $survivorHourly = [decimal]0
    if ($survivorCount -gt 0 -and $resolvedRates.ContainsKey("vm:$vmSku")) {
        $vmRateObj = $resolvedRates["vm:$vmSku"]
        $survivorHourly = if ($vmRateObj['fromCeiling']) { [decimal]$vmRateObj['monthly'] / $shortHours } else { [decimal]$vmRateObj['hourly'] }
    }
    $survivorHoldUsd = [math]::Round([decimal]$survivorCount * [decimal]$cleanup['survivorHoldHours'] * $survivorHourly, 2)

    $anfOverrunUsd = [decimal]0 # ceilMonth already bills full minimum month inside fixedHorizonUsd
    if ($PSBoundParameters.ContainsKey('RetryBufferUsd')) {
        if ($RetryBufferUsd -lt [decimal]0) {
            throw "RetryBufferUsd ($RetryBufferUsd) must be >= 0."
        }
        $retryBuf = [math]::Round($RetryBufferUsd, 2)
    }
    elseif ($hasHorizonHours) {
        $defaultRetryBuf = [decimal]$cleanup['retryBufferUsd']
        $minSubDayRetryBuf = [decimal]$cleanup['minSubDayRetryBufferUsd']
        $scaledRetry = [math]::Round($defaultRetryBuf * ($effectiveHours / [decimal]24), 2)
        $retryBuf = [math]::Min($defaultRetryBuf, [math]::Max($minSubDayRetryBuf, $scaledRetry))
    }
    else {
        $retryBuf = [math]::Round([decimal]$cleanup['retryBufferUsd'], 2)
    }

    $maxCleanupOverrunUsd = [math]::Round(
        $hsmOverrunUsd +
        $backupSoftDeleteOverrunUsd +
        $azureFilesSoftDeleteOverrunUsd +
        $logAnalyticsOverrunUsd +
        $survivorHoldUsd +
        $anfOverrunUsd +
        $retryBuf,
        2
    )
    $totalCeilingUsd = [math]::Round($horizonUsd + $maxCleanupOverrunUsd, 2)

    $written = [ordered]@{
        schema                        = 'written-cost-estimate/v2'
        currency                      = 'USD'
        horizonDays                   = $horizonDays
        pricedAtUtc                   = [string]$PriceData.PricedAtUtc
        priceSource                   = [string]$PriceData.PriceSource
        activeMonthlyUsd              = [math]::Round($activeMonthlyUsd, 2)
        standingMonthlyUsd            = [math]::Round($standingMonthlyUsd, 2)
        usageMonthlyUsd               = [math]::Round($usageMonthlyUsd, 2)
        activeHourlyUsd               = [math]::Round($activeHourlyUsd, 4)
        standingDailyUsd              = [math]::Round($standingDailyUsd, 4)
        usageAssumedDailyUsd          = [math]::Round($usageAssumedDailyUsd, 4)
        fixedHorizonUsd               = [math]::Round($fixedHorizonUsd, 2)
        horizonUsd                    = $horizonUsd
        hsmOverrunUsd                 = $hsmOverrunUsd
        backupSoftDeleteOverrunUsd    = $backupSoftDeleteOverrunUsd
        azureFilesSoftDeleteOverrunUsd = $azureFilesSoftDeleteOverrunUsd
        logAnalyticsOverrunUsd        = $logAnalyticsOverrunUsd
        survivorHoldUsd               = $survivorHoldUsd
        anfOverrunUsd                 = $anfOverrunUsd
        retryBufferUsd                = $retryBuf
        maxCleanupOverrunUsd          = $maxCleanupOverrunUsd
        totalCeilingUsd               = $totalCeilingUsd
    }

    if ($hasHorizonHours) {
        # Rebuild ordered dictionary with horizonHours immediately after horizonDays
        $reordered = [ordered]@{}
        foreach ($wk in $written.Keys) {
            $reordered[$wk] = $written[$wk]
            if ($wk -eq 'horizonDays') {
                $reordered['horizonHours'] = $horizonHours
            }
        }
        $written = $reordered
    }

    if ($ceilings.Count -gt 0) {
        $written['unknownCeilings'] = $ceilings
    }
    if ($AllowSmallUnknownCeiling) {
        $written['smallCeilingOverride'] = [ordered]@{
            allowed       = $true
            justification = if (-not [string]::IsNullOrWhiteSpace($SmallCeilingJustification)) { Strip-ControlAndAnsi -Text $SmallCeilingJustification } else { 'Operator confirmed small unknown ceiling.' }
        }
    }

    # Compute deterministic estimateDigest excluding volatile pricedAtUtc and goBatchRef so dry-run & unattended digests match
    $digestWritten = [ordered]@{}
    foreach ($wk in $written.Keys) {
        if ($wk -ne 'pricedAtUtc') {
            $digestWritten[$wk] = $written[$wk]
        }
    }
    $digestInput = [ordered]@{
        resolvedConfig      = $Config
        writtenCostEstimate = $digestWritten
    }
    $estimateDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $digestInput)
    $written['estimateDigest'] = $estimateDigest
    if (-not [string]::IsNullOrWhiteSpace($GoBatchRef)) {
        $written['goBatchRef'] = $GoBatchRef
    }

    return [pscustomobject]@{
        WrittenCostEstimate         = $written
        EstimateDigest              = $estimateDigest
        Lines                       = @($lines.ToArray())
        UnknownKeys                 = @($unknownKeys.ToArray())
        UnresolvedUnknowns          = @($unresolvedUnknowns.ToArray())
        SmallCeilingWarnings        = @($smallCeilingWarnings.ToArray())
        Warnings                    = @($warnings.ToArray())
        HsmActive                   = $hsmActive
        HsmRetentionDays            = $hsmRetentionDays
        HsmSoftDeleteFloorHourlyUsd = $hsmFloorHourlyUsd
    }
}

function Confirm-SpendGate {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Config', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $EstimateResult,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [decimal]$ApproveEstimate,
        [string]$ApproveEstimateDigest,
        [string]$ApprovalExpiresUtc,
        [switch]$ConfirmManagedHsmSoftDeleteBilling,
        [string]$GoBatchRef,
        [switch]$AllowSmallUnknownCeiling,
        [string]$SmallCeilingJustification,
        [switch]$Unattended,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $limits = $bundle.Contract['safeLimits']
    $written = $EstimateResult.WrittenCostEstimate
    $totalCeiling = [decimal]$written['totalCeilingUsd']

    if ($EstimateResult.UnresolvedUnknowns.Count -gt 0) {
        throw "Unresolved unknown cost meters lack positive ceiling: $($EstimateResult.UnresolvedUnknowns -join ', ')."
    }

    if ($EstimateResult.SmallCeilingWarnings.Count -gt 0) {
        if ($Unattended) {
            if (-not $AllowSmallUnknownCeiling -or [string]::IsNullOrWhiteSpace($SmallCeilingJustification)) {
                throw "Unknown meter ceiling is below pinned minFloorUsd ($($EstimateResult.SmallCeilingWarnings -join '; ')); unattended runs require -AllowSmallUnknownCeiling and -SmallCeilingJustification."
            }
            $safeRx = Get-DeployContractRegex -Name 'safeText' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if (-not $safeRx.IsMatch($SmallCeilingJustification)) {
                throw 'SmallCeilingJustification contains disallowed characters or exceeds 240 chars.'
            }
        }
        else {
            if (-not $AllowSmallUnknownCeiling) {
                $ans = Read-Host "Small unknown ceiling detected ($($EstimateResult.SmallCeilingWarnings -join '; ')). Provide justification to continue (or empty to abort)"
                if ([string]::IsNullOrWhiteSpace($ans)) { throw 'Aborted due to small unknown ceiling.' }
            }
        }
    }

    if ($Unattended) {
        if ($ApproveEstimate -le 0 -or $ApproveEstimate -gt [decimal]$limits['maxEstimateUsdSanity']) {
            throw "Unattended -ApproveEstimate ($ApproveEstimate) must be > 0 and <= $($limits['maxEstimateUsdSanity'])."
        }
        if ($ApproveEstimate -lt $totalCeiling) {
            throw "Computed totalCeilingUsd ($totalCeiling USD) exceeds -ApproveEstimate ($ApproveEstimate USD) [priceSource=$($written['priceSource'])]."
        }
        if ([string]::IsNullOrWhiteSpace($ApproveEstimateDigest) -or $ApproveEstimateDigest -cne $EstimateResult.EstimateDigest) {
            throw "Unattended -ApproveEstimateDigest mismatch [priceSource=$($written['priceSource'])]: expected '$($EstimateResult.EstimateDigest)', got '$ApproveEstimateDigest'."
        }
        if (-not [string]::IsNullOrWhiteSpace($ApprovalExpiresUtc)) {
            $expCheck = Test-IsoUtcTimestamp -Value $ApprovalExpiresUtc -ReferenceUtc $NowUtc -RequireFuture
            if (-not $expCheck.Valid) {
                throw "Approval expiry invalid or expired: $($expCheck.Reason)"
            }
        }
        if ($EstimateResult.HsmActive -and -not $ConfirmManagedHsmSoftDeleteBilling) {
            throw 'Resolved configuration activates CustomerManagedHSM soft-delete billing; -ConfirmManagedHsmSoftDeleteBilling is required.'
        }
        $goRx = Get-DeployContractRegex -Name 'goBatchRef' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if ([string]::IsNullOrWhiteSpace($GoBatchRef) -or -not $goRx.IsMatch($GoBatchRef)) {
            throw "Unattended runs require valid -GoBatchRef matching 'go batch <id> `$<amount>' (bare 'go' is rejected)."
        }
        if ($GoBatchRef -match '\$([0-9]+(?:\.[0-9]{1,2})?)\z') {
            $goAmt = [decimal]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
            if ($goAmt -lt $totalCeiling) {
                throw "-GoBatchRef amount ($goAmt USD) is below totalCeilingUsd ($totalCeiling USD)."
            }
        }
    }
    else {
        $horizonLabel = if ($written.Contains('horizonHours')) { "horizonHours=$($written['horizonHours'])" } else { "horizonDays=$($written['horizonDays'])" }
        Write-Host "Estimated totalCeilingUsd: `$$totalCeiling USD ($horizonLabel, estimateDigest=$($EstimateResult.EstimateDigest))"
        Write-Host 'Note: RG tags do not stop Azure billing; VM auto-shutdown ignores standing meters; Azure Budgets lag 8-24h (alert-only).'
        if ($EstimateResult.HsmActive -and -not $ConfirmManagedHsmSoftDeleteBilling) {
            $floorStr = $EstimateResult.HsmSoftDeleteFloorHourlyUsd.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
            $hsmAck = Read-Host "CustomerManagedHSM soft-delete retains billing hourly (`$$floorStr/hr floor) for up to $($EstimateResult.HsmRetentionDays) days. Type YES to acknowledge"
            if ($hsmAck -cne 'YES') { throw 'Managed HSM soft-delete billing acknowledgment declined.' }
        }
        if ([string]::IsNullOrWhiteSpace($GoBatchRef)) {
            $promptedGo = Read-Host "Enter 'go batch <id> `$<total>' to approve spend up to `$$totalCeiling USD"
            $goRx = Get-DeployContractRegex -Name 'goBatchRef' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if (-not $goRx.IsMatch($promptedGo)) {
                throw 'Valid go batch attestation is required before deployment.'
            }
            if ($promptedGo -match '\$([0-9]+(?:\.[0-9]{1,2})?)\z') {
                $goAmt = [decimal]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
                if ($goAmt -lt $totalCeiling) {
                    throw "Entered go batch amount ($goAmt) is less than totalCeilingUsd ($totalCeiling)."
                }
            }
        }
    }

    return $true
}

#endregion

#region Inert Parameters File, Deployment Execution, Recursive Op Capture, and Resume

function Test-SessionHostVmApplications {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [AllowNull()]
        $SessionHostVmApplications,
        [Parameter(Mandatory)]
        [string]$Path,
        [string[]]$ApprovedSubscriptions = @(),
        [string[]]$ReadOnlyPlatformSubscriptions = @()
    )

    if ($null -eq $SessionHostVmApplications) { return @() }
    if ($SessionHostVmApplications -is [string] -or $SessionHostVmApplications -is [System.Collections.IDictionary] -or $SessionHostVmApplications -isnot [System.Collections.IEnumerable]) {
        throw 'sessionHostVmApplications must be an array.'
    }
    $items = @($SessionHostVmApplications)
    if ($items.Count -eq 0) { return @() }
    if ($Path -cne 'automated') {
        throw "sessionHostVmApplications is only supported on path 'automated' (got '$Path')."
    }
    if ($items.Count -gt 25) {
        throw "sessionHostVmApplications count ($($items.Count)) exceeds maximum 25."
    }

    $allowedSubs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($ApprovedSubscriptions)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$allowedSubs.Add($s.Trim()) }
    }
    foreach ($s in @($ReadOnlyPlatformSubscriptions)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$allowedSubs.Add($s.Trim()) }
    }

    $vmAppRx = [regex]::new(
        '\A/[sS][uU][bB][sS][cC][rR][iI][pP][tT][iI][oO][nN][sS]/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/[rR][eE][sS][oO][uU][rR][cC][eE][gG][rR][oO][uU][pP][sS]/[A-Za-z0-9._()-]{1,90}/[pP][rR][oO][vV][iI][dD][eE][rR][sS]/[mM][iI][cC][rR][oO][sS][oO][fF][tT]\.[cC][oO][mM][pP][uU][tT][eE]/[gG][aA][lL][lL][eE][rR][iI][eE][sS]/[A-Za-z0-9._-]{1,80}/[aA][pP][pP][lL][iI][cC][aA][tT][iI][oO][nN][sS]/[A-Za-z0-9._-]{1,80}/[vV][eE][rR][sS][iI][oO][nN][sS]/(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z',
        [System.Text.RegularExpressions.RegexOptions]::CultureInvariant,
        [timespan]::FromMilliseconds(100)
    )
    $seenOrders = [System.Collections.Generic.HashSet[int]]::new()
    $seenAppDefs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $normalized = [System.Collections.Generic.List[object]]::new()

    for ($i = 0; $i -lt $items.Count; $i++) {
        $entry = $items[$i]
        if ($entry -isnot [System.Collections.IDictionary]) {
            throw "sessionHostVmApplications[$i] must be an object."
        }
        foreach ($ek in $entry.Keys) {
            if ([string]$ek -notin @('packageReferenceId', 'order', 'treatFailureAsDeploymentFailure')) {
                throw "sessionHostVmApplications[$i] contains unexpected property '$ek'."
            }
        }
        foreach ($reqKey in @('packageReferenceId', 'order', 'treatFailureAsDeploymentFailure')) {
            if (-not $entry.Contains($reqKey)) {
                throw "sessionHostVmApplications[$i] is missing required property '$reqKey'."
            }
        }
        $pkgRef = $entry['packageReferenceId']
        if ($pkgRef -isnot [string] -or $pkgRef.Length -gt 512 -or [regex]::IsMatch($pkgRef, '[\x00-\x1f\x7f]') -or @($pkgRef.Split('/') | Where-Object { $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) {
            throw "sessionHostVmApplications[$i].packageReferenceId is invalid."
        }
        $m = $vmAppRx.Match($pkgRef)
        if (-not $m.Success) {
            throw "sessionHostVmApplications[$i].packageReferenceId must be a Compute Gallery application version ARM ID with strict SemVer (rejecting /versions/latest)."
        }
        $subId = $m.Groups[1].Value
        if ($allowedSubs.Count -gt 0 -and -not $allowedSubs.Contains($subId)) {
            throw "sessionHostVmApplications[$i].packageReferenceId subscription '$subId' is outside approvedSubscriptions and readOnlyPlatformSubscriptions."
        }
        $rawOrder = $entry['order']
        if ($rawOrder -is [bool] -or $rawOrder -is [string] -or ($rawOrder -isnot [int] -and $rawOrder -isnot [long] -and ($rawOrder -is [double] -or $rawOrder -is [decimal]) -and [decimal]$rawOrder -ne [math]::Truncate([decimal]$rawOrder))) {
            throw "sessionHostVmApplications[$i].order must be an integer 1..25."
        }
        $orderInt = [int]$rawOrder
        if ($orderInt -lt 1 -or $orderInt -gt 25) {
            throw "sessionHostVmApplications[$i].order ($orderInt) must be between 1 and 25."
        }
        if (-not $seenOrders.Add($orderInt)) {
            throw "Duplicate order ($orderInt) in sessionHostVmApplications."
        }
        $appDefId = $pkgRef -replace '(?i)/versions/[^/]+\z', ''
        if (-not $seenAppDefs.Add($appDefId)) {
            throw "Duplicate Gallery application definition ID in sessionHostVmApplications[$i]."
        }
        $treatFail = $entry['treatFailureAsDeploymentFailure']
        if ($treatFail -isnot [bool]) {
            throw "sessionHostVmApplications[$i].treatFailureAsDeploymentFailure must be a boolean."
        }
        $normalized.Add([ordered]@{
            packageReferenceId             = $pkgRef
            order                          = $orderInt
            treatFailureAsDeploymentFailure = [bool]$treatFail
        })
    }
    return $normalized.ToArray()
}

function Assert-NoArmExpressionRecursive {
    param($Value, [string]$KeyPath)
    if ($Value -is [string]) {
        $trimmed = $Value.TrimStart() # .NET TrimStart trims all Unicode whitespace
        if ($trimmed.StartsWith('[')) {
            throw "Disallowed ARM expression detected in parameter '$KeyPath'."
        }
        return
    }
    if ($Value -is [System.Collections.IList]) {
        for ($i = 0; $i -lt $Value.Count; $i++) {
            Assert-NoArmExpressionRecursive -Value $Value[$i] -KeyPath "${KeyPath}[$i]"
        }
        return
    }
    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.Contains('reference')) {
            throw "Disallowed Key Vault reference object in .parameters.json at '$KeyPath'."
        }
        foreach ($k in $Value.Keys) {
            Assert-NoArmExpressionRecursive -Value $Value[$k] -KeyPath "$KeyPath.$k"
        }
    }
}

function New-InertParametersFile {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory inert parameters object; ShouldProcess is not applicable.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'StrictNaming', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('networking', 'sharedServices', 'poc', 'standard', 'automated')]
        [string]$Stage,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,

        [Parameter(Mandatory)]
        [string]$StagingDirectory,

        [System.Collections.IDictionary]$ChainedOutputs,

        [System.Collections.IDictionary]$TemplateJson,

        [switch]$StrictNaming,

        [string]$RepoRoot,

        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $contract = $bundle.Contract
    $stageSpec = $contract['stageTemplates'][$Stage]
    $tagShape = [string]$stageSpec['tagParamShape']
    $isLabCfg = ($Config['isLab'] -eq $true)

    $approvedSubs = [string[]]@(if ($Config.Contains('approvedSubscriptions') -and $null -ne $Config['approvedSubscriptions']) {
        $Config['approvedSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    $roSubs = [string[]]@(if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
        $Config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions $approvedSubs -ReadOnlyPlatformSubscriptions $roSubs)

    if ($Config['keyVaultEnablePurgeProtection'] -eq $false -and -not ($isLabCfg -and $Config['reuseExistingKeyVault'] -ne $true)) {
        throw 'keyVaultEnablePurgeProtection=false is strictly restricted to disposable labs without Key Vault reuse.'
    }

    $rxTimeout = [timespan]::FromMilliseconds(100)
    $rxCulture = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $tagKeyRx = $bundle.CompiledPatterns['tagKeyAscii']
    $tagValRx = $bundle.CompiledPatterns['tagValueSafe']

    if ($Config.Contains('requiredTagKeys') -and $null -ne $Config['requiredTagKeys']) {
        $seenReqTags = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $reqIdx = 0
        foreach ($rk in @($Config['requiredTagKeys'])) {
            $rkStr = [string]$rk
            if ($script:ReservedLabTagKeys.Contains($rkStr)) {
                throw "Reserved lab tag key rejected at requiredTagKeys[$reqIdx]."
            }
            if (-not $tagKeyRx.IsMatch($rkStr) -or [regex]::IsMatch($rkStr, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout)) {
                throw "Invalid tag key at requiredTagKeys[$reqIdx]."
            }
            if (-not $seenReqTags.Add($rkStr)) {
                throw "Duplicate case-insensitive tag key at requiredTagKeys[$reqIdx]."
            }
            $reqIdx++
        }
    }

    $baseTags = [ordered]@{}
    if ($Config.Contains('tags') -and $null -ne $Config['tags']) {
        if ($Config['tags'] -isnot [System.Collections.IDictionary]) {
            throw 'Config.tags must be a dictionary.'
        }
        $maxUserTags = if ($isLabCfg) { 45 } else { 50 }
        if ($Config['tags'].Count -gt $maxUserTags) {
            throw "User tags count ($($Config['tags'].Count)) exceeds maximum $maxUserTags."
        }
        $seenTags = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $tIdx = 0
        foreach ($tk in $Config['tags'].Keys) {
            $tkStr = [string]$tk
            $tvStr = if ($null -eq $Config['tags'][$tk]) { '' } else { [string]$Config['tags'][$tk] }
            if ($script:ReservedLabTagKeys.Contains($tkStr)) {
                throw "Reserved lab tag key rejected at tags[$tIdx]."
            }
            if (-not $tagKeyRx.IsMatch($tkStr) -or [regex]::IsMatch($tkStr, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout)) {
                throw "Invalid tag key at tags[$tIdx]."
            }
            if (-not $tagValRx.IsMatch($tvStr) -or [regex]::IsMatch($tvStr, '\uDB40[\uDC00-\uDC7F]', $rxCulture, $rxTimeout)) {
                throw "Invalid tag value at tags[$tIdx]."
            }
            if (-not $seenTags.Add($tkStr)) {
                throw "Duplicate case-insensitive tag key at tags[$tIdx]."
            }
            $baseTags[$tkStr] = $tvStr
            $tIdx++
        }
    }

    # Stamp runtime lab tags LAST, and ONLY when isLab is true
    if ($isLabCfg) {
        $baseTags['avdops-lab-run'] = [string]$Config['labRunId']
        $baseTags['teardownDeadlineUtc'] = [string]$Config['teardownDeadlineUtc']
    }

    $tagsVal = if ($tagShape -eq 'scoped-resourceGroups') {
        [ordered]@{ 'Microsoft.Resources/resourceGroups' = $baseTags }
    }
    else {
        $baseTags
    }

    $emitNamingDiag = {
        param([string]$Msg)
        if ($StrictNaming) {
            throw "StrictNaming violation on stage '$Stage': $Msg"
        }
        Write-Warning "Stage '$Stage': $Msg"
    }

    $nc = if ($Config.Contains('namingConvention') -and $Config['namingConvention'] -is [System.Collections.IDictionary]) { $Config['namingConvention'] } else { $null }
    $strippedNc = [ordered]@{}
    if ($null -ne $nc) {
        foreach ($nk in $nc.Keys) {
            if ($script:NamingStrippedFields -contains [string]$nk) { continue }
            $strippedNc[[string]$nk] = $nc[$nk]
        }
    }
    $rgOv = if ($Config.Contains('resourceGroupOverrides') -and $Config['resourceGroupOverrides'] -is [System.Collections.IDictionary]) { $Config['resourceGroupOverrides'] } else { $null }
    $hasRtc = ($null -ne $nc -and $nc.Contains('resourceTypeCodes') -and $nc['resourceTypeCodes'] -is [System.Collections.IDictionary] -and $nc['resourceTypeCodes'].Count -gt 0)
    $hasKvOverride = ($null -ne $nc -and $nc.Contains('keyVaultNameOverride') -and -not [string]::IsNullOrWhiteSpace([string]$nc['keyVaultNameOverride']))

    $params = [ordered]@{}
    $setParam = {
        param([string]$k, $v)
        $params[$k] = [ordered]@{ value = $v }
    }

    $secretNames = @('virtualMachineAdminUserName', 'virtualMachineAdminPassword', 'domainJoinUserPrincipalName', 'domainJoinUserPassword')

    $prefixRx = $bundle.CompiledPatterns['prefix']
    $ipv4Rx = $bundle.CompiledPatterns['ipv4']
    $regionRx = $bundle.CompiledPatterns['region']
    $vmSizeRx = $bundle.CompiledPatterns['vmSize']
    $guidRx = $bundle.CompiledPatterns['guid']

    switch ($Stage) {
        'networking' {
            $netApprovedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            if ($Config.Contains('approvedSubscriptions') -and $null -ne $Config['approvedSubscriptions']) {
                foreach ($aSub in @($Config['approvedSubscriptions'])) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$aSub)) { [void]$netApprovedSet.Add(([string]$aSub).Trim()) }
                }
            }
            $netRoSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
                foreach ($rSub in @($Config['readOnlyPlatformSubscriptions'])) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$rSub)) { [void]$netRoSet.Add(([string]$rSub).Trim()) }
                }
            }

            $routing = if ($Config.Contains('defaultRouting') -and -not [string]::IsNullOrWhiteSpace([string]$Config['defaultRouting'])) { [string]$Config['defaultRouting'] } else { 'nat' }
            if ($routing -notin @('default', 'nva', 'nat')) {
                throw "Unsupported defaultRouting '$routing'."
            }
            & $setParam 'defaultRouting' $routing
            if ($routing -eq 'nva') {
                if (-not $Config.Contains('nvaIpAddress') -or [string]::IsNullOrWhiteSpace([string]$Config['nvaIpAddress'])) {
                    throw "defaultRouting='nva' requires nvaIpAddress."
                }
                $nvaIp = [string]$Config['nvaIpAddress']
                if (-not $ipv4Rx.IsMatch($nvaIp)) {
                    throw "Invalid nvaIpAddress '$nvaIp'."
                }
                & $setParam 'nvaIpAddress' $nvaIp
            }
            if ($Config.Contains('includeAvdBypassRoutes') -and $null -ne $Config['includeAvdBypassRoutes']) {
                $bypassVal = [bool]$Config['includeAvdBypassRoutes']
                if ($bypassVal -and $routing -ne 'nva') {
                    throw "includeAvdBypassRoutes=true requires defaultRouting='nva'."
                }
                & $setParam 'includeAvdBypassRoutes' $bypassVal
            }
            $rawCustomDns = $null
            if ($Config.Contains('customDnsServers') -and $null -ne $Config['customDnsServers']) {
                $rawCustomDns = @($Config['customDnsServers'])
            }
            elseif ($Config.Contains('customDNSServers') -and $null -ne $Config['customDNSServers']) {
                $rawCustomDns = @($Config['customDNSServers'])
            }
            if ($null -ne $rawCustomDns -and $rawCustomDns.Count -gt 0) {
                $validatedDns = [System.Collections.Generic.List[string]]::new()
                $seenDns = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($dnsIp in $rawCustomDns) {
                    $dnsStr = ([string]$dnsIp).Trim()
                    if (-not $ipv4Rx.IsMatch($dnsStr)) {
                        throw "Invalid IPv4 entry '$dnsStr' in customDnsServers."
                    }
                    if ($seenDns.Add($dnsStr)) {
                        $validatedDns.Add($dnsStr)
                    }
                }
                if ($validatedDns.Count -gt 0) {
                    & $setParam 'customDNSServers' @($validatedDns.ToArray())
                }
            }
            if ($Config.Contains('virtualNetworkGatewayOnHub') -and $null -ne $Config['virtualNetworkGatewayOnHub']) {
                & $setParam 'virtualNetworkGatewayOnHub' ([bool]$Config['virtualNetworkGatewayOnHub'])
            }
            if ($Config.Contains('hubVnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['hubVnetResourceId'])) {
                $hubVnetId = ([string]$Config['hubVnetResourceId']).Trim()
                $parsedHub = Test-ArmResourceIdSemantic -ResourceId $hubVnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                $hubSubWritable = (-not $netRoSet.Contains($parsedHub.SubscriptionId)) -and (($netApprovedSet.Count -eq 0) -or $netApprovedSet.Contains($parsedHub.SubscriptionId))
                if ($hubSubWritable) {
                    & $setParam 'hubVnetResourceId' $hubVnetId
                }
                else {
                    Write-Warning "hubVnetResourceId subscription '$($parsedHub.SubscriptionId)' is read-only or outside approvedSubscriptions; omitting hubVnetResourceId from networking.parameters.json (Hub-to-spoke peering must be configured out-of-band by platform admin)."
                }
            }
            if ($Config.Contains('vnetAddressPrefix') -and -not [string]::IsNullOrWhiteSpace([string]$Config['vnetAddressPrefix'])) {
                $subnetPlan = Get-GreenfieldSubnetPlan -Config $Config
                & $setParam 'vnetAddressPrefixes' @([string]$subnetPlan.vnetAddressPrefix)
                $managedParamSubnets = @(foreach ($s in $subnetPlan.managedSubnets) {
                    [ordered]@{
                        name          = [string]$s.name
                        addressPrefix = [string]$s.addressPrefix
                        purpose       = [string]$s.purpose
                    }
                })
                & $setParam 'subnets' $managedParamSubnets
            }
            if ($strippedNc.Count -gt 0) {
                & $setParam 'namingConvention' $strippedNc
            }
            $dnsSubId = if ($Config.Contains('privateDnsZonesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['privateDnsZonesSubscriptionId'])) {
                ([string]$Config['privateDnsZonesSubscriptionId']).Trim()
            } else { '' }
            if (-not [string]::IsNullOrWhiteSpace($dnsSubId) -and -not $guidRx.IsMatch($dnsSubId)) {
                throw "Invalid privateDnsZonesSubscriptionId '$dnsSubId'."
            }

            $dnsSubIsReadOnly = (-not [string]::IsNullOrWhiteSpace($dnsSubId)) -and $netRoSet.Contains($dnsSubId)
            $existingZoneMap = if ($Config.Contains('existingPrivateDnsZoneResourceIds') -and $Config['existingPrivateDnsZoneResourceIds'] -is [System.Collections.IDictionary]) {
                $Config['existingPrivateDnsZoneResourceIds']
            } else { $null }
            $fedAvdZoneParamMap = [ordered]@{
                backup        = 'backupPrivateDnsZoneResourceId'
                blob          = 'blobPrivateDnsZoneResourceId'
                file          = 'filePrivateDnsZoneResourceId'
                queue         = 'queuePrivateDnsZoneResourceId'
                table         = 'tablePrivateDnsZoneResourceId'
                vault         = 'vaultPrivateDnsZoneResourceId'
                avdFeed       = 'avdFeedZoneId'
                avdGlobalFeed = 'avdGlobalFeedZoneId'
                websites      = 'websitesPrivateDnsZoneResourceId'
            }
            $parsedZoneParams = [ordered]@{}
            if ($null -ne $existingZoneMap) {
                foreach ($zKey in $fedAvdZoneParamMap.Keys) {
                    if ($existingZoneMap.Contains($zKey) -and -not [string]::IsNullOrWhiteSpace([string]$existingZoneMap[$zKey])) {
                        $zId = ([string]$existingZoneMap[$zKey]).Trim()
                        $parsedZ = Test-ArmResourceIdSemantic -ResourceId $zId -ExpectedProviderAndType 'Microsoft.Network/privateDnsZones' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                        if ($netRoSet.Contains($parsedZ.SubscriptionId)) {
                            $dnsSubIsReadOnly = $true
                            if ([string]::IsNullOrWhiteSpace($dnsSubId)) { $dnsSubId = $parsedZ.SubscriptionId }
                        }
                        elseif ($netApprovedSet.Count -gt 0 -and -not $netApprovedSet.Contains($parsedZ.SubscriptionId)) {
                            throw "existingPrivateDnsZoneResourceIds.$zKey subscription '$($parsedZ.SubscriptionId)' is not in approvedSubscriptions."
                        }
                        $parsedZoneParams[$fedAvdZoneParamMap[$zKey]] = $zId
                    }
                }
            }

            if ($null -ne $rgOv) {
                if ($rgOv.Contains('vnetResourceGroupName') -and -not [string]::IsNullOrWhiteSpace([string]$rgOv['vnetResourceGroupName'])) {
                    & $setParam 'vnetResourceGroupName' ([string]$rgOv['vnetResourceGroupName'])
                }
                if (-not $dnsSubIsReadOnly -and $rgOv.Contains('privateDNSZonesResourceGroupName') -and -not [string]::IsNullOrWhiteSpace([string]$rgOv['privateDNSZonesResourceGroupName'])) {
                    & $setParam 'privateDNSZonesResourceGroupName' ([string]$rgOv['privateDNSZonesResourceGroupName'])
                }
                $otherNetRgs = @($rgOv.Keys | Where-Object { $_ -notin @('vnetResourceGroupName', 'privateDNSZonesResourceGroupName') -and -not [string]::IsNullOrWhiteSpace([string]$rgOv[$_]) })
                if ($otherNetRgs.Count -gt 0) {
                    & $emitNamingDiag "resourceGroupOverrides ($($otherNetRgs -join ', ')) are not supported by networking template."
                }
            }
            if ($dnsSubIsReadOnly) {
                Write-Warning "privateDnsZonesSubscriptionId '$dnsSubId' is in readOnlyPlatformSubscriptions; omitting cross-subscription Private DNS write parameters (privateDNSZonesSubscriptionId, zone IDs, linkPrivateDnsZonesToNewVnet). Central Private DNS A-record registration must be handled via Hub DINE policy or platform DNS admin."
            }
            else {
                if (-not [string]::IsNullOrWhiteSpace($dnsSubId)) {
                    & $setParam 'privateDNSZonesSubscriptionId' $dnsSubId
                }
                if ($parsedZoneParams.Count -gt 0) {
                    foreach ($zParamName in $parsedZoneParams.Keys) {
                        & $setParam $zParamName $parsedZoneParams[$zParamName]
                    }
                    $linkZones = if ($Config.Contains('linkPrivateDnsZonesToNewVnet') -and $null -ne $Config['linkPrivateDnsZonesToNewVnet']) {
                        [bool]$Config['linkPrivateDnsZonesToNewVnet']
                    } else { $true }
                    & $setParam 'linkPrivateDnsZonesToNewVnet' $linkZones
                }
            }
            if ($hasRtc) { & $emitNamingDiag 'namingConvention.resourceTypeCodes is not supported by networking template.' }
            if ($hasKvOverride) { & $emitNamingDiag 'namingConvention.keyVaultNameOverride is not supported by networking template.' }
            & $setParam 'tags' $tagsVal
        }
        'sharedServices' {
            $purgeProt = ($Config['isLab'] -ne $true) -or ($Config['reuseExistingKeyVault'] -eq $true) -or ($Config['keyVaultEnablePurgeProtection'] -eq $true)
            & $setParam 'keyVaultEnablePurgeProtection' $purgeProt
            $kvMinRet = [int]$contract['safeLimits']['hsmMinRetentionDays']
            $kvMaxRet = [int]$contract['safeLimits']['hsmPurgeProtectedDefaultRetentionDays']
            $kvRet = if ($purgeProt -or $Config['reuseExistingKeyVault'] -eq $true -or $Config['isLab'] -ne $true) {
                $kvMaxRet
            }
            elseif ($Config.Contains('keyVaultRetentionInDays') -and $null -ne $Config['keyVaultRetentionInDays']) {
                [int]$Config['keyVaultRetentionInDays']
            }
            else {
                $kvMaxRet
            }
            if ($kvRet -lt $kvMinRet -or $kvRet -gt $kvMaxRet) {
                throw "keyVaultRetentionInDays ($kvRet) must be between $kvMinRet and $kvMaxRet."
            }
            & $setParam 'keyVaultRetentionInDays' $kvRet
            if ($null -ne $TemplateJson -and $TemplateJson.Contains('parameters') -and $TemplateJson['parameters'] -is [System.Collections.IDictionary]) {
                if ($TemplateJson['parameters'].Contains('hsmRetentionDays')) {
                    $hsmRet = if ($purgeProt -or $Config['reuseExistingKeyVault'] -eq $true -or $Config['isLab'] -ne $true) {
                        $kvMaxRet
                    }
                    elseif ($Config.Contains('hsmRetentionDays') -and $null -ne $Config['hsmRetentionDays']) {
                        [int]$Config['hsmRetentionDays']
                    }
                    else {
                        $kvMaxRet
                    }
                    if ($hsmRet -lt $kvMinRet -or $hsmRet -gt $kvMaxRet) {
                        throw "hsmRetentionDays ($hsmRet) must be between $kvMinRet and $kvMaxRet."
                    }
                    & $setParam 'hsmRetentionDays' $hsmRet
                }
                if ($TemplateJson['parameters'].Contains('dailyQuotaGb')) {
                    $monStage = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } else { $false }
                    $hasExplicitQuota = ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb'])
                    if ($monStage -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true -and ($isLabCfg -or $hasExplicitQuota)) {
                        $laQuotaDec = if ($hasExplicitQuota) {
                            $rawLaQ = $Config['logAnalyticsDailyQuotaGb']
                            if ($rawLaQ -is [bool] -or ($rawLaQ -is [string] -and [string]::IsNullOrWhiteSpace($rawLaQ))) {
                                throw "Invalid logAnalyticsDailyQuotaGb '$rawLaQ'; expected finite number."
                            }
                            $qDbl = [double]$rawLaQ
                            if ([double]::IsNaN($qDbl) -or [double]::IsInfinity($qDbl)) {
                                throw "Invalid logAnalyticsDailyQuotaGb '$rawLaQ'; expected finite number."
                            }
                            [math]::Round([decimal]$rawLaQ, 6)
                        }
                        else {
                            [decimal]$contract['safeLimits']['defaultDailyQuotaGb']
                        }
                        if ($laQuotaDec -lt [decimal]$contract['safeLimits']['minDailyQuotaGb'] -or $laQuotaDec -gt [decimal]$contract['safeLimits']['maxDailyQuotaGb']) {
                            throw "logAnalyticsDailyQuotaGb ($laQuotaDec) must be between $($contract['safeLimits']['minDailyQuotaGb']) and $($contract['safeLimits']['maxDailyQuotaGb'])."
                        }
                        & $setParam 'dailyQuotaGb' ([double]$laQuotaDec)
                    }
                }
            }
            if ($strippedNc.Count -gt 0) {
                & $setParam 'namingConvention' $strippedNc
            }
            if ($hasKvOverride) {
                & $setParam 'keyVaultNameOverride' ([string]$nc['keyVaultNameOverride'])
            }
            if ($null -ne $rgOv) {
                foreach ($ssRgKey in @('consolidatedResourceGroupName', 'avdControlPlaneResourceGroupNameOverride', 'globalFeedResourceGroupNameOverride')) {
                    if ($rgOv.Contains($ssRgKey) -and -not [string]::IsNullOrWhiteSpace([string]$rgOv[$ssRgKey])) {
                        & $setParam $ssRgKey ([string]$rgOv[$ssRgKey])
                    }
                }
                $otherSsRgs = @($rgOv.Keys | Where-Object { $_ -notin @('consolidatedResourceGroupName', 'avdControlPlaneResourceGroupNameOverride', 'globalFeedResourceGroupNameOverride') -and -not [string]::IsNullOrWhiteSpace([string]$rgOv[$_]) })
                if ($otherSsRgs.Count -gt 0) {
                    & $emitNamingDiag "resourceGroupOverrides ($($otherSsRgs -join ', ')) are not supported by sharedServices template."
                }
            }
            if ($Config.Contains('monitoringSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['monitoringSubscriptionId'])) {
                $monSubId = [string]$Config['monitoringSubscriptionId']
                if (-not $guidRx.IsMatch($monSubId)) { throw "Invalid monitoringSubscriptionId '$monSubId'." }
                & $setParam 'logAnalyticsWorkspaceSubscriptionId' $monSubId
            }
            if ($hasRtc) { & $emitNamingDiag 'namingConvention.resourceTypeCodes is not supported by sharedServices template.' }
            & $setParam 'tags' $tagsVal
        }
        'poc' {
            if ($Config.Contains('keyManagementDisks') -and [string]$Config['keyManagementDisks'] -eq 'CustomerManaged') {
                throw "Unsupported keyManagementDisks 'CustomerManaged' for path 'poc' (hostpoolPoc.json has no keyManagementDisks parameter)."
            }
            if ($Config.Contains('sessionHostVmApplications')) {
                [void](Test-SessionHostVmApplications -SessionHostVmApplications $Config['sessionHostVmApplications'] -Path 'poc' -ApprovedSubscriptions $approvedSubs -ReadOnlyPlatformSubscriptions $roSubs)
            }
            $mat = $contract['pathMatrix']['poc']
            $cloudVal = if ($Config.Contains('cloud') -and -not [string]::IsNullOrWhiteSpace([string]$Config['cloud'])) { [string]$Config['cloud'] } else { 'commercial' }
            if (-not (@($mat['clouds']) -contains $cloudVal)) {
                throw "Cloud '$cloudVal' is not supported for path 'poc'."
            }
            if ($Config.Contains('identitySolution') -and -not [string]::IsNullOrWhiteSpace([string]$Config['identitySolution'])) {
                $idSolVal = [string]$Config['identitySolution']
                if (-not (@($mat['identitySolutions']) -contains $idSolVal)) {
                    throw "identitySolution '$idSolVal' is not supported for path 'poc'."
                }
            }
            $identVal = [string]$Config['identifier']
            if (-not $prefixRx.IsMatch($identVal)) {
                throw "Invalid identifier '$identVal'."
            }
            $vmPrefixVal = [string]$Config['virtualMachineNamePrefix']
            if (-not $prefixRx.IsMatch($vmPrefixVal)) {
                throw "Invalid virtualMachineNamePrefix '$vmPrefixVal'."
            }
            if ($vmPrefixVal.Length -gt 14) {
                throw "virtualMachineNamePrefix '$vmPrefixVal' length ($($vmPrefixVal.Length)) exceeds maximum 14 for path 'poc'."
            }
            & $setParam 'identifier' $identVal
            & $setParam 'virtualMachineNamePrefix' $vmPrefixVal
            $sgsList = [System.Collections.Generic.List[object]]::new()
            if ($Config.Contains('appGroupSecurityGroups') -and $null -ne $Config['appGroupSecurityGroups']) {
                foreach ($sg in @($Config['appGroupSecurityGroups'])) {
                    if ($sg -is [string] -and $sg.Trim() -match '\A(?<id>[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}):(?<name>.+)\z') {
                        $sgsList.Add([ordered]@{
                            id   = $Matches['id']
                            name = $Matches['name'].Trim()
                        })
                    }
                    else {
                        $sgsList.Add($sg)
                    }
                }
            }
            $params['appGroupSecurityGroups'] = [ordered]@{ value = $sgsList.ToArray() }
            $vmSku = if ($Config.Contains('virtualMachineSize') -and -not [string]::IsNullOrWhiteSpace([string]$Config['virtualMachineSize'])) { [string]$Config['virtualMachineSize'] } else { 'Standard_D4ads_v5' }
            if (-not $vmSizeRx.IsMatch($vmSku)) {
                throw "Invalid virtualMachineSize '$vmSku'."
            }
            if ($Config.Contains('deploymentVirtualMachineSize') -and -not [string]::IsNullOrWhiteSpace([string]$Config['deploymentVirtualMachineSize'])) {
                throw "deploymentVirtualMachineSize is not supported for path 'poc'."
            }
            & $setParam 'virtualMachineSize' $vmSku
            $deployFs = if ($Config.Contains('deployFSLogixStorage')) { [bool]$Config['deployFSLogixStorage'] } else { $true }
            & $setParam 'deployFSLogixStorage' $deployFs
            if ($Config.Contains('fslogixProfileStorageTier') -and -not [string]::IsNullOrWhiteSpace([string]$Config['fslogixProfileStorageTier'])) {
                $fsTier = [string]$Config['fslogixProfileStorageTier']
                if ($fsTier -notin @('Standard', 'Premium')) {
                    throw "Unsupported fslogixProfileStorageTier '$fsTier' (allowed: Standard, Premium)."
                }
                & $setParam 'fslogixProfileStorageTier' $fsTier
            }
            if ($Config.Contains('fslogixProfileStorageBillingModel') -and -not [string]::IsNullOrWhiteSpace([string]$Config['fslogixProfileStorageBillingModel'])) {
                $fsBilling = [string]$Config['fslogixProfileStorageBillingModel']
                if ($fsBilling -notin @('Legacy', 'ProvisionedV2')) {
                    throw "Unsupported fslogixProfileStorageBillingModel '$fsBilling' (allowed: Legacy, ProvisionedV2)."
                }
                & $setParam 'fslogixProfileStorageBillingModel' $fsBilling
            }
            if ($Config.Contains('storagePublicNetworkAccess') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storagePublicNetworkAccess'])) {
                $storagePna = [string]$Config['storagePublicNetworkAccess']
                if ($storagePna -notin @('Disabled', 'Enabled', 'EnabledWithRestrictions')) {
                    throw "Unsupported storagePublicNetworkAccess '$storagePna' (allowed: Disabled, Enabled, EnabledWithRestrictions)."
                }
                & $setParam 'storagePublicNetworkAccess' $storagePna
            }
            $enMon = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } else { $false }
            & $setParam 'enableMonitoring' $enMon
            if ($null -ne $nc -and $nc.Count -gt 0) {
                $pocUnsupported = [System.Collections.Generic.List[string]]::new()
                $pocUnsupported.Add('namingConvention')
                if ($hasRtc) { $pocUnsupported.Add('resourceTypeCodes') }
                if ($hasKvOverride) { $pocUnsupported.Add('keyVaultNameOverride') }
                & $emitNamingDiag "$($pocUnsupported -join ', ') not supported by hostpoolPoc template."
            }
            if ($null -ne $rgOv -and $rgOv.Count -gt 0) {
                & $emitNamingDiag 'resourceGroupOverrides is not supported by hostpoolPoc template.'
            }
            & $setParam 'tags' $tagsVal
        }
        { $_ -in @('standard', 'automated') } {
            $mat = $contract['pathMatrix'][$Stage]
            $cloudVal = if ($Config.Contains('cloud') -and -not [string]::IsNullOrWhiteSpace([string]$Config['cloud'])) { [string]$Config['cloud'] } else { 'commercial' }
            if (-not (@($mat['clouds']) -contains $cloudVal)) {
                throw "Cloud '$cloudVal' is not supported for path '$Stage'."
            }
            $idSolVal = [string]$Config['identitySolution']
            if (-not (@($mat['identitySolutions']) -contains $idSolVal)) {
                throw "identitySolution '$idSolVal' is not supported for path '$Stage'."
            }
            $identVal = [string]$Config['identifier']
            if (-not $prefixRx.IsMatch($identVal)) {
                throw "Invalid identifier '$identVal'."
            }
            $vmPrefixVal = [string]$Config['virtualMachineNamePrefix']
            if (-not $prefixRx.IsMatch($vmPrefixVal)) {
                throw "Invalid virtualMachineNamePrefix '$vmPrefixVal'."
            }
            $maxVmPrefixLen = if ($Stage -eq 'automated') { 10 } else { 14 }
            if ($vmPrefixVal.Length -gt $maxVmPrefixLen) {
                throw "virtualMachineNamePrefix '$vmPrefixVal' length ($($vmPrefixVal.Length)) exceeds maximum $maxVmPrefixLen for path '$Stage'."
            }
            & $setParam 'identifier' $identVal
            & $setParam 'identitySolution' $idSolVal
            & $setParam 'virtualMachineNamePrefix' $vmPrefixVal
            $subnetId = if ($Config.Contains('existingSubnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['existingSubnetResourceId'])) {
                [string]$Config['existingSubnetResourceId']
            }
            elseif ($Config.Contains('virtualMachineSubnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['virtualMachineSubnetResourceId'])) {
                [string]$Config['virtualMachineSubnetResourceId']
            }
            elseif ($null -ne $ChainedOutputs -and $ChainedOutputs.Contains('subnetResourceIds') -and @($ChainedOutputs['subnetResourceIds']).Count -gt 0) {
                [string](@($ChainedOutputs['subnetResourceIds'])[0])
            }
            else { '' }
            if ([string]::IsNullOrWhiteSpace($subnetId)) {
                throw "Stage '$Stage' requires virtualMachineSubnetResourceId from Config.existingSubnetResourceId or Step 3 networking outputs (fail-closed)."
            }
            $allowedSubnetSubs = [string[]]@(@($approvedSubs) + @($roSubs))
            [void](Test-ArmResourceIdSemantic -ResourceId $subnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks/subnets' -ApprovedSubscriptions $allowedSubnetSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            & $setParam 'virtualMachineSubnetResourceId' $subnetId
            $diskMgmt = if ($Config.Contains('keyManagementDisks') -and -not [string]::IsNullOrWhiteSpace([string]$Config['keyManagementDisks'])) { [string]$Config['keyManagementDisks'] } else { [string]$mat['defaultKeyManagementDisks'] }
            if ($diskMgmt -notin @('PlatformManaged', 'CustomerManaged', 'CustomerManagedHSM')) {
                throw "Unsupported keyManagementDisks '$diskMgmt'."
            }
            if ($Stage -eq 'automated' -and $diskMgmt -eq 'PlatformManaged') {
                throw "Unsupported keyManagementDisks 'PlatformManaged' for path 'automated': pinned Azure/FederalAVD automatedHostPool.bicep omits pure PlatformManaged (use CustomerManaged or CustomerManagedHSM)."
            }
            $normVmApps = @()
            if ($Config.Contains('sessionHostVmApplications')) {
                $normVmApps = @(Test-SessionHostVmApplications -SessionHostVmApplications $Config['sessionHostVmApplications'] -Path $Stage -ApprovedSubscriptions $approvedSubs -ReadOnlyPlatformSubscriptions $roSubs)
            }
            & $setParam 'keyManagementDisks' $diskMgmt
            if ($Stage -eq 'automated') {
                $locVal = [string]$Config['location']
                if (-not $regionRx.IsMatch($locVal)) {
                    throw "Invalid location '$locVal'."
                }
                & $setParam 'location' $locVal
                $cleanupPol = if ($Config.Contains('failedSessionHostCleanupPolicy') -and -not [string]::IsNullOrWhiteSpace([string]$Config['failedSessionHostCleanupPolicy'])) { [string]$Config['failedSessionHostCleanupPolicy'] } else { [string]$mat['defaultFailedCleanupPolicy'] }
                if ($cleanupPol -notin @('KeepOne', 'DeleteAll', 'KeepAll', 'KeepNone')) {
                    throw "Unsupported failedSessionHostCleanupPolicy '$cleanupPol'."
                }
                if ($cleanupPol -eq 'DeleteAll') { $cleanupPol = 'KeepNone' }
                & $setParam 'failedSessionHostCleanupPolicy' $cleanupPol
            }
            if ($strippedNc.Count -gt 0) {
                & $setParam 'namingConvention' $strippedNc
            }
            if ($hasKvOverride) {
                & $setParam 'keyVaultNameOverride' ([string]$nc['keyVaultNameOverride'])
            }
            if ($null -ne $nc) {
                if ($nc.Contains('fslogixProfileStoragePrefix') -and -not [string]::IsNullOrWhiteSpace([string]$nc['fslogixProfileStoragePrefix'])) {
                    & $setParam 'fslogixProfileStorageAccountNamePrefix' ([string]$nc['fslogixProfileStoragePrefix'])
                }
                if ($nc.Contains('fslogixOfficeStoragePrefix') -and -not [string]::IsNullOrWhiteSpace([string]$nc['fslogixOfficeStoragePrefix'])) {
                    & $setParam 'fslogixOfficeStorageAccountNamePrefix' ([string]$nc['fslogixOfficeStoragePrefix'])
                }
            }
            if ($Stage -eq 'standard') {
                if ($hasRtc) {
                    & $setParam 'namingResourceTypeCodes' $nc['resourceTypeCodes']
                }
                if ($Config.Contains('monitoringSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['monitoringSubscriptionId'])) {
                    $monSubId = [string]$Config['monitoringSubscriptionId']
                    if (-not $guidRx.IsMatch($monSubId)) { throw "Invalid monitoringSubscriptionId '$monSubId'." }
                    & $setParam 'monitoringSubscriptionId' $monSubId
                }
                if ($null -ne $rgOv -and $rgOv.Count -gt 0) {
                    & $emitNamingDiag 'resourceGroupOverrides is not supported by hostpool template.'
                }
            }
            else {
                if ($hasRtc) {
                    & $emitNamingDiag 'namingConvention.resourceTypeCodes is not supported by automatedHostPool template.'
                }
                if ($null -ne $rgOv -and $rgOv.Count -gt 0) {
                    & $emitNamingDiag 'resourceGroupOverrides is not supported by automatedHostPool template.'
                }
            }
            $purgeProt = ($Config['isLab'] -ne $true) -or ($Config['reuseExistingKeyVault'] -eq $true) -or ($Config['keyVaultEnablePurgeProtection'] -eq $true)
            & $setParam 'keyVaultEnablePurgeProtection' $purgeProt
            $kvMinRet = [int]$contract['safeLimits']['hsmMinRetentionDays']
            $kvMaxRet = [int]$contract['safeLimits']['hsmPurgeProtectedDefaultRetentionDays']
            $kvRet = if ($purgeProt -or $Config['reuseExistingKeyVault'] -eq $true -or $Config['isLab'] -ne $true) {
                $kvMaxRet
            }
            elseif ($Config.Contains('keyVaultRetentionInDays') -and $null -ne $Config['keyVaultRetentionInDays']) {
                [int]$Config['keyVaultRetentionInDays']
            }
            else {
                $kvMaxRet
            }
            if ($kvRet -lt $kvMinRet -or $kvRet -gt $kvMaxRet) {
                throw "keyVaultRetentionInDays ($kvRet) must be between $kvMinRet and $kvMaxRet."
            }
            & $setParam 'keyVaultRetentionInDays' $kvRet
            if ($null -ne $TemplateJson -and $TemplateJson.Contains('parameters') -and $TemplateJson['parameters'] -is [System.Collections.IDictionary]) {
                $hsmActiveStage = ($diskMgmt -eq 'CustomerManagedHSM' -or $Config['fslogixKeyManagementStorage'] -eq 'CustomerManagedHSM')
                if ($TemplateJson['parameters'].Contains('hsmRetentionDays')) {
                    $hsmRet = if ($purgeProt -or ($Stage -eq 'automated' -and $hsmActiveStage) -or $Config['reuseExistingKeyVault'] -eq $true -or $Config['isLab'] -ne $true) {
                        $kvMaxRet
                    }
                    elseif ($Config.Contains('hsmRetentionDays') -and $null -ne $Config['hsmRetentionDays']) {
                        [int]$Config['hsmRetentionDays']
                    }
                    else {
                        $kvMaxRet
                    }
                    if ($hsmRet -lt $kvMinRet -or $hsmRet -gt $kvMaxRet) {
                        throw "hsmRetentionDays ($hsmRet) must be between $kvMinRet and $kvMaxRet."
                    }
                    & $setParam 'hsmRetentionDays' $hsmRet
                }
                if ($TemplateJson['parameters'].Contains('dailyQuotaGb')) {
                    $monStage = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } else { [bool]$mat['defaultEnableMonitoring'] }
                    $hasExplicitQuota = ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb'])
                    $isAutoLabMon = ($Stage -eq 'automated' -and $isLabCfg -and $monStage -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true)
                    if ($monStage -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true -and ($isLabCfg -or $hasExplicitQuota)) {
                        $laQuotaDec = if ($hasExplicitQuota) {
                            $rawLaQ = $Config['logAnalyticsDailyQuotaGb']
                            if ($rawLaQ -is [bool] -or ($rawLaQ -is [string] -and [string]::IsNullOrWhiteSpace($rawLaQ))) {
                                throw "Invalid logAnalyticsDailyQuotaGb '$rawLaQ'; expected finite number."
                            }
                            $qDbl = [double]$rawLaQ
                            if ([double]::IsNaN($qDbl) -or [double]::IsInfinity($qDbl)) {
                                throw "Invalid logAnalyticsDailyQuotaGb '$rawLaQ'; expected finite number."
                            }
                            [math]::Round([decimal]$rawLaQ, 6)
                        }
                        elseif ($isAutoLabMon) {
                            [math]::Max([decimal]0.5, [decimal]$contract['safeLimits']['defaultDailyQuotaGb'])
                        }
                        else {
                            [decimal]$contract['safeLimits']['defaultDailyQuotaGb']
                        }
                        if ($laQuotaDec -lt [decimal]$contract['safeLimits']['minDailyQuotaGb'] -or $laQuotaDec -gt [decimal]$contract['safeLimits']['maxDailyQuotaGb']) {
                            throw "logAnalyticsDailyQuotaGb ($laQuotaDec) must be between $($contract['safeLimits']['minDailyQuotaGb']) and $($contract['safeLimits']['maxDailyQuotaGb'])."
                        }
                        if ($isAutoLabMon -and $laQuotaDec -lt [decimal]0.5) {
                            throw "Invalid logAnalyticsDailyQuotaGb ($laQuotaDec) for automated lab monitoring; minimum is 0.5 GB/day."
                        }
                        & $setParam 'dailyQuotaGb' ([double]$laQuotaDec)
                    }
                }
                if ($TemplateJson['parameters'].Contains('enableMonitoring')) {
                    $enMonStage = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } else { [bool]$mat['defaultEnableMonitoring'] }
                    & $setParam 'enableMonitoring' $enMonStage
                }
                if ($TemplateJson['parameters'].Contains('deployFSLogixStorage')) {
                    $deployFsStage = if ($Config.Contains('deployFSLogixStorage')) { [bool]$Config['deployFSLogixStorage'] } else { [bool]$mat['defaultDeployFSLogixStorage'] }
                    & $setParam 'deployFSLogixStorage' $deployFsStage
                }
                if ($Stage -eq 'automated' -and $TemplateJson['parameters'].Contains('sessionHostVmApplications') -and $normVmApps.Count -gt 0) {
                    & $setParam 'sessionHostVmApplications' $normVmApps
                }
                if ($Config.Contains('virtualMachineSize') -and -not [string]::IsNullOrWhiteSpace([string]$Config['virtualMachineSize'])) {
                    $stageVmSku = [string]$Config['virtualMachineSize']
                    if (-not $vmSizeRx.IsMatch($stageVmSku)) {
                        throw "Invalid virtualMachineSize '$stageVmSku'."
                    }
                    if ($TemplateJson['parameters'].Contains('virtualMachineSize')) {
                        & $setParam 'virtualMachineSize' $stageVmSku
                    }
                }
                if ($Config.Contains('deploymentVirtualMachineSize') -and -not [string]::IsNullOrWhiteSpace([string]$Config['deploymentVirtualMachineSize'])) {
                    $depVmSku = [string]$Config['deploymentVirtualMachineSize']
                    if (-not $vmSizeRx.IsMatch($depVmSku)) {
                        throw "Invalid deploymentVirtualMachineSize '$depVmSku'."
                    }
                    if ($Stage -eq 'automated' -and $TemplateJson['parameters'].Contains('deploymentVirtualMachineSize')) {
                        & $setParam 'deploymentVirtualMachineSize' $depVmSku
                    }
                    elseif ($Stage -eq 'standard' -and $TemplateJson['parameters'].Contains('deploymentVmSize')) {
                        & $setParam 'deploymentVmSize' $depVmSku
                    }
                }
            }
            & $setParam 'tags' $tagsVal
        }
    }

    foreach ($k in $params.Keys) {
        if ($secretNames -contains $k) {
            throw "Refusing to write secureString parameter '$k' into .parameters.json."
        }
        Assert-NoArmExpressionRecursive -Value $params[$k]['value'] -KeyPath $k
    }

    $doc = [ordered]@{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters     = $params
    }

    $jsonText = [System.Text.Json.JsonSerializer]::Serialize($doc, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
    foreach ($sens in $script:RunScopedSensitiveValues) {
        if ($sens.Length -ge 3 -and $jsonText.IndexOf($sens, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            throw 'Refusing to write parameters file: run-scoped sensitive value appeared in serialized JSON.'
        }
    }

    $rand = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(6)).ToLowerInvariant()
    $outPath = Join-Path $StagingDirectory "$Stage-$rand.parameters.json"
    return (Write-AtomicHardenedFile -Path $outPath -Content $jsonText -BaseDirectory $StagingDirectory)
}

function Get-RecursiveDeploymentResources {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DeploymentResourceId,
        [Parameter(Mandatory)]
        $PinnedContext,
        [Nullable[DateTimeOffset]]$MinimumOperationTimestampUtc,
        [System.Collections.Generic.HashSet[string]]$VisitedDeployments
    )

    if ($null -eq $VisitedDeployments) {
        $VisitedDeployments = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    }
    if (-not $VisitedDeployments.Add($DeploymentResourceId)) {
        return [pscustomobject]@{
            CreatedResourceGroups = @()
            TaggedOwnedResources  = @()
            RoleAssignmentIds     = @()
            RoleDefinitionIds     = @()
            PolicyAssignmentIds   = @()
            PolicyDefinitionIds   = @()
            LocksCreated          = @()
            KeyVaults             = @()
            ManagedHsms           = @()
            PrunedOrMissing       = $false
        }
    }

    $createdRgs = [System.Collections.Generic.List[string]]::new()
    $createdRgsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ownedRes = [System.Collections.Generic.List[string]]::new()
    $ownedResSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $roleAssigns = [System.Collections.Generic.List[string]]::new()
    $roleAssignsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $roleDefs = [System.Collections.Generic.List[string]]::new()
    $roleDefsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $policyAssigns = [System.Collections.Generic.List[string]]::new()
    $policyAssignsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $policyDefs = [System.Collections.Generic.List[string]]::new()
    $policyDefsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $locks = [System.Collections.Generic.List[string]]::new()
    $locksSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $kvs = [System.Collections.Generic.List[object]]::new()
    $kvsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $hsms = [System.Collections.Generic.List[object]]::new()
    $hsmsSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    $ops = @()
    if ($DeploymentResourceId -match '\A/subscriptions/([^/]+)/providers/Microsoft\.Resources/deployments/([^/]+)\z') {
        $depName = $Matches[2]
        $ops = @(Get-AzSubscriptionDeploymentOperation -DeploymentName $depName -DefaultProfile $PinnedContext -ErrorAction Stop)
    }
    elseif ($DeploymentResourceId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Resources/deployments/([^/]+)\z') {
        $rgName = $Matches[2]
        $depName = $Matches[3]
        $ops = @(Get-AzResourceGroupDeploymentOperation -ResourceGroupName $rgName -DeploymentName $depName -DefaultProfile $PinnedContext -ErrorAction Stop)
    }
    else {
        throw "Unsupported deployment resource scope '$DeploymentResourceId': fail-closed to manual review."
    }

    if ($ops.Count -ge 800) {
        throw "Deployment '$DeploymentResourceId' has >= 800 operations (ARM history may be pruned); fail-closed to manual review."
    }

    foreach ($op in $ops) {
        $tr = $op.TargetResource
        if ([string]::IsNullOrWhiteSpace($tr)) { continue }

        if ($tr -match '\A/subscriptions/[^/]+/resourceGroups/[^/]+\z') {
            if ($null -ne $MinimumOperationTimestampUtc -and $op.PSObject.Properties['Timestamp'] -and $null -ne $op.Timestamp) {
                $opTime = [DateTimeOffset]$op.Timestamp
                if ($opTime -lt $MinimumOperationTimestampUtc) {
                    throw "ResourceGroup operation '$tr' timestamp ($opTime) precedes checkpoint startedAtUtc ($MinimumOperationTimestampUtc)."
                }
            }
            if ($createdRgsSet.Add($tr)) { $createdRgs.Add($tr) }
        }
        elseif ($tr -match '/providers/Microsoft\.Resources/deployments/') {
            $child = Get-RecursiveDeploymentResources -DeploymentResourceId $tr -PinnedContext $PinnedContext -MinimumOperationTimestampUtc $MinimumOperationTimestampUtc -VisitedDeployments $VisitedDeployments
            foreach ($x in $child.CreatedResourceGroups) { if ($createdRgsSet.Add($x)) { $createdRgs.Add($x) } }
            foreach ($x in $child.TaggedOwnedResources) { if ($ownedResSet.Add($x)) { $ownedRes.Add($x) } }
            foreach ($x in $child.RoleAssignmentIds) { if ($roleAssignsSet.Add($x)) { $roleAssigns.Add($x) } }
            foreach ($x in $child.RoleDefinitionIds) { if ($roleDefsSet.Add($x)) { $roleDefs.Add($x) } }
            foreach ($x in $child.PolicyAssignmentIds) { if ($policyAssignsSet.Add($x)) { $policyAssigns.Add($x) } }
            foreach ($x in $child.PolicyDefinitionIds) { if ($policyDefsSet.Add($x)) { $policyDefs.Add($x) } }
            foreach ($x in $child.LocksCreated) { if ($locksSet.Add($x)) { $locks.Add($x) } }
            foreach ($x in $child.KeyVaults) { if ($kvsSet.Add([string]$x['resourceId'])) { $kvs.Add($x) } }
            foreach ($x in $child.ManagedHsms) { if ($hsmsSet.Add([string]$x['resourceId'])) { $hsms.Add($x) } }
        }
        elseif ($tr -match '/providers/Microsoft\.Authorization/roleAssignments/') {
            if ($roleAssignsSet.Add($tr)) { $roleAssigns.Add($tr) }
        }
        elseif ($tr -match '/providers/Microsoft\.Authorization/roleDefinitions/') {
            if ($roleDefsSet.Add($tr)) { $roleDefs.Add($tr) }
        }
        elseif ($tr -match '/providers/Microsoft\.Authorization/policyAssignments/') {
            if ($policyAssignsSet.Add($tr)) { $policyAssigns.Add($tr) }
        }
        elseif ($tr -match '/providers/Microsoft\.Authorization/policyDefinitions/') {
            if ($policyDefsSet.Add($tr)) { $policyDefs.Add($tr) }
        }
        elseif ($tr -match '/providers/Microsoft\.Authorization/locks/') {
            if ($locksSet.Add($tr)) { $locks.Add($tr) }
        }
        else {
            if ($ownedResSet.Add($tr)) { $ownedRes.Add($tr) }
            if ($tr -match '\A/subscriptions/([^/]+)/resourceGroups/[^/]+/providers/Microsoft\.KeyVault/vaults/([^/]+)\z') {
                if ($kvsSet.Add($tr)) {
                    $kvs.Add([ordered]@{ resourceId = $tr; name = $Matches[2]; location = ''; subscriptionId = $Matches[1].ToLowerInvariant() })
                }
            }
            elseif ($tr -match '\A/subscriptions/([^/]+)/resourceGroups/[^/]+/providers/Microsoft\.KeyVault/managedHSMs/([^/]+)\z') {
                if ($hsmsSet.Add($tr)) {
                    $hsms.Add([ordered]@{ resourceId = $tr; name = $Matches[2]; location = ''; subscriptionId = $Matches[1].ToLowerInvariant() })
                }
            }
        }
    }

    return [pscustomobject]@{
        CreatedResourceGroups = @($createdRgs.ToArray())
        TaggedOwnedResources  = @($ownedRes.ToArray())
        RoleAssignmentIds     = @($roleAssigns.ToArray())
        RoleDefinitionIds     = @($roleDefs.ToArray())
        PolicyAssignmentIds   = @($policyAssigns.ToArray())
        PolicyDefinitionIds   = @($policyDefs.ToArray())
        LocksCreated          = @($locks.ToArray())
        KeyVaults             = @($kvs.ToArray())
        ManagedHsms           = @($hsms.ToArray())
        PrunedOrMissing       = $false
    }
}

function Merge-CapturedResourcesIntoCheckpoint {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)]$Captured,
        [Parameter(Mandatory)][hashtable]$TagPayload,
        [Parameter(Mandatory)]$PinnedContext,
        [Parameter(Mandatory)][string]$DefaultLocation,
        [Nullable[bool]]$IsLab = $null,
        [switch]$TagResources
    )

    $effectiveIsLab = if ($PSBoundParameters.ContainsKey('IsLab') -and $null -ne $IsLab) {
        [bool]$IsLab
    }
    elseif ($CheckpointData.Contains('isLab') -and $null -ne $CheckpointData['isLab']) {
        [bool]$CheckpointData['isLab']
    }
    else {
        $true
    }

    $capErrors = [System.Collections.Generic.List[string]]::new()
    $rgsToTag = [System.Collections.Generic.List[string]]::new()
    $resourcesToTag = [System.Collections.Generic.List[string]]::new()

    $createdRgList = [System.Collections.Generic.List[string]]::new()
    $createdRgSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($existingRg in @($CheckpointData['createdResourceGroups'])) {
        $rgStr = [string]$existingRg
        if (-not [string]::IsNullOrWhiteSpace($rgStr) -and $createdRgSet.Add($rgStr)) {
            $createdRgList.Add($rgStr)
        }
    }
    foreach ($rgId in $Captured.CreatedResourceGroups) {
        $rgStr = [string]$rgId
        if ([string]::IsNullOrWhiteSpace($rgStr)) { continue }
        if (-not $createdRgSet.Contains($rgStr)) {
            if ($createdRgList.Count -ge 100) {
                $capErrors.Add("createdResourceGroups exceeded schema cap (100)")
                continue
            }
            [void]$createdRgSet.Add($rgStr)
            $createdRgList.Add($rgStr)
        }
        if ($TagResources -and $effectiveIsLab) {
            $rgsToTag.Add($rgStr)
        }
    }
    $CheckpointData['createdResourceGroups'] = @($createdRgList.ToArray())

    $taggedList = [System.Collections.Generic.List[string]]::new()
    $taggedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($existingRes in @($CheckpointData['taggedOwnedResources'])) {
        $rStr = [string]$existingRes
        if (-not [string]::IsNullOrWhiteSpace($rStr) -and $taggedSet.Add($rStr)) {
            $taggedList.Add($rStr)
        }
    }
    foreach ($resId in $Captured.TaggedOwnedResources) {
        $rStr = [string]$resId
        if ([string]::IsNullOrWhiteSpace($rStr)) { continue }
        $resRgId = if ($rStr -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+)') { $Matches[1] } else { '' }
        $isInsideCreatedRg = (-not [string]::IsNullOrWhiteSpace($resRgId) -and $createdRgSet.Contains($resRgId))
        if ($TagResources -and $effectiveIsLab -and -not [string]::IsNullOrWhiteSpace($resRgId) -and -not $isInsideCreatedRg) {
            $resourcesToTag.Add($rStr)
        }
        $isPerHostComputeRes = ($rStr -match '(?i)/providers/(?:Microsoft\.Compute/(?:virtualMachines(?:/[^/]+(?:/extensions/[^/]+)?)?|disks/[^/]+)|Microsoft\.Network/networkInterfaces/[^/]+)\z')
        if (-not $isInsideCreatedRg -or -not $isPerHostComputeRes) {
            if (-not $taggedSet.Contains($rStr)) {
                if ($effectiveIsLab -and $taggedList.Count -ge 500) {
                    $capErrors.Add("taggedOwnedResources exceeded schema cap (500)")
                    continue
                }
                [void]$taggedSet.Add($rStr)
                $taggedList.Add($rStr)
            }
        }
    }
    $CheckpointData['taggedOwnedResources'] = @($taggedList.ToArray())

    foreach ($k in @(
        @{ Ck = 'roleAssignmentIds'; Val = $Captured.RoleAssignmentIds; Max = 200 },
        @{ Ck = 'roleDefinitionIds'; Val = $Captured.RoleDefinitionIds; Max = 100 },
        @{ Ck = 'policyAssignmentIds'; Val = $Captured.PolicyAssignmentIds; Max = 100 },
        @{ Ck = 'policyDefinitionIds'; Val = $Captured.PolicyDefinitionIds; Max = 100 },
        @{ Ck = 'locksCreated'; Val = $Captured.LocksCreated; Max = 100 }
    )) {
        $lst = [System.Collections.Generic.List[string]]::new()
        $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($ex in @($CheckpointData[$k.Ck])) {
            $s = [string]$ex
            if (-not [string]::IsNullOrWhiteSpace($s) -and $set.Add($s)) { $lst.Add($s) }
        }
        foreach ($item in $k.Val) {
            $s = [string]$item
            if ([string]::IsNullOrWhiteSpace($s) -or $set.Contains($s)) { continue }
            if ($lst.Count -ge $k.Max) {
                $capErrors.Add("$($k.Ck) exceeded schema cap ($($k.Max))")
                continue
            }
            [void]$set.Add($s)
            $lst.Add($s)
        }
        $CheckpointData[$k.Ck] = @($lst.ToArray())
    }

    $kvList = [System.Collections.Generic.List[object]]::new()
    $kvSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($exKv in @($CheckpointData['keyVaults'])) {
        if ($null -eq $exKv) { continue }
        $id = [string]$exKv['resourceId']
        if (-not [string]::IsNullOrWhiteSpace($id) -and $kvSet.Add($id)) { $kvList.Add($exKv) }
    }
    foreach ($kv in $Captured.KeyVaults) {
        if ($null -eq $kv) { continue }
        $id = [string]$kv['resourceId']
        if ([string]::IsNullOrWhiteSpace($id) -or $kvSet.Contains($id)) { continue }
        if ($kvList.Count -ge 50) {
            $capErrors.Add("keyVaults exceeded schema cap (50)")
            continue
        }
        if ([string]::IsNullOrWhiteSpace([string]$kv['location'])) { $kv['location'] = $DefaultLocation }
        [void]$kvSet.Add($id)
        $kvList.Add($kv)
    }
    $CheckpointData['keyVaults'] = @($kvList.ToArray())

    $hsmList = [System.Collections.Generic.List[object]]::new()
    $hsmSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($exHsm in @($CheckpointData['managedHsms'])) {
        if ($null -eq $exHsm) { continue }
        $id = [string]$exHsm['resourceId']
        if (-not [string]::IsNullOrWhiteSpace($id) -and $hsmSet.Add($id)) { $hsmList.Add($exHsm) }
    }
    foreach ($hsm in $Captured.ManagedHsms) {
        if ($null -eq $hsm) { continue }
        $id = [string]$hsm['resourceId']
        if ([string]::IsNullOrWhiteSpace($id) -or $hsmSet.Contains($id)) { continue }
        if ($hsmList.Count -ge 50) {
            $capErrors.Add("managedHsms exceeded schema cap (50)")
            continue
        }
        if ([string]::IsNullOrWhiteSpace([string]$hsm['location'])) { $hsm['location'] = $DefaultLocation }
        [void]$hsmSet.Add($id)
        $hsmList.Add($hsm)
    }
    $CheckpointData['managedHsms'] = @($hsmList.ToArray())

    # Pass 2: Tag after persisting all checkpoint lists so a tagging failure never drops ownership tracking.
    # Never stamp lab tags when isLab is false; verify <= 50 combined tags via Get-AzResourceGroup / Get-AzResource before Update-AzTag.
    if ($TagResources -and $effectiveIsLab) {
        $effectiveTagPayload = [ordered]@{}
        foreach ($tk in $TagPayload.Keys) {
            $tkStr = [string]$tk
            if (-not $script:ReservedLabTagKeys.Contains($tkStr)) {
                $effectiveTagPayload[$tkStr] = $TagPayload[$tk]
            }
        }
        foreach ($labKey in @('avdops-lab-run', 'teardownDeadlineUtc', 'avdops-lab-subscription')) {
            foreach ($tk in $TagPayload.Keys) {
                if ([string]$tk -ieq $labKey) {
                    $effectiveTagPayload[$labKey] = $TagPayload[$tk]
                    break
                }
            }
        }
        if ($effectiveTagPayload.Count -gt 0) {
            $assertTagHeadroom = {
                param([string]$TargetId, $LiveObj)
                if ($null -ne $LiveObj -and $LiveObj.PSObject.Properties['Tags'] -and $null -ne $LiveObj.Tags) {
                    $unionKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    if ($LiveObj.Tags -is [System.Collections.IDictionary]) {
                        foreach ($ek in $LiveObj.Tags.Keys) { [void]$unionKeys.Add([string]$ek) }
                    }
                    else {
                        foreach ($prop in $LiveObj.Tags.PSObject.Properties) { [void]$unionKeys.Add([string]$prop.Name) }
                    }
                    foreach ($nk in $effectiveTagPayload.Keys) { [void]$unionKeys.Add([string]$nk) }
                    if ($unionKeys.Count -gt 50) {
                        throw "Tagging '$TargetId' would exceed Azure's 50-tag limit (combined tag count: $($unionKeys.Count))."
                    }
                }
            }
            foreach ($rgStr in $rgsToTag) {
                if ($rgStr -match '\A/subscriptions/[^/]+/resourceGroups/([^/]+)\z') {
                    $rgLive = $null
                    try {
                        $rgLive = Get-AzResourceGroup -Name $Matches[1] -DefaultProfile $PinnedContext -ErrorAction SilentlyContinue | Select-Object -First 1
                    }
                    catch {
                        $rgLive = $null
                    }
                    & $assertTagHeadroom $rgStr $rgLive
                }
                [void](Update-AzTag -ResourceId $rgStr -Tag $effectiveTagPayload -Operation Merge -DefaultProfile $PinnedContext -ErrorAction Stop)
            }
            foreach ($rStr in $resourcesToTag) {
                $resLive = $null
                try {
                    $resLive = Get-AzResource -ResourceId $rStr -DefaultProfile $PinnedContext -ErrorAction SilentlyContinue | Select-Object -First 1
                }
                catch {
                    $resLive = $null
                }
                & $assertTagHeadroom $rStr $resLive
                [void](Update-AzTag -ResourceId $rStr -Tag $effectiveTagPayload -Operation Merge -DefaultProfile $PinnedContext -ErrorAction Stop)
            }
        }
    }

    if ($capErrors.Count -gt 0) {
        $distinctCaps = @($capErrors | Select-Object -Unique) -join '; '
        throw "Checkpoint ownership tracking cap exceeded (partial state persisted): $distinctCaps"
    }
}

function Unwrap-PsObjectForJsonInternal {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for parity with avd-ops@be7e2d6c.')]
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [psobject] -and $null -ne $Value.PSObject -and $null -ne $Value.PSObject.BaseObject -and $Value.PSObject.BaseObject -isnot [pscustomobject]) {
        $Value = $Value.PSObject.BaseObject
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $out = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
        foreach ($k in $Value.Keys) {
            $out[[string]$k] = Unwrap-PsObjectForJsonInternal -Value $Value[$k]
        }
        return $out
    }
    if ($Value -is [System.Collections.IList]) {
        $arr = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) {
            $arr.Add((Unwrap-PsObjectForJsonInternal -Value $item))
        }
        return ,$arr.ToArray()
    }
    if ($Value -is [psobject] -and $Value -is [pscustomobject]) {
        $objDict = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
        foreach ($p in $Value.PSObject.Properties) {
            $objDict[[string]$p.Name] = Unwrap-PsObjectForJsonInternal -Value $p.Value
        }
        return $objDict
    }
    return $Value
}

function Set-DeployVerificationState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Mutates in-memory checkpoint hashtable and persists atomic checkpoint when path provided')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,

        [Parameter(Mandatory)]
        [ValidateSet('configuration_validated', 'deployment_in_progress', 'deployed_pending_verification', 'verified', 'verification_failed', 'verification_unavailable')]
        [string]$VerificationState,

        [string]$CheckpointPath,

        [string]$OutputPath,

        [string]$HmacKeyDirectory
    )

    $CheckpointData['verificationState'] = $VerificationState
    if (-not [string]::IsNullOrWhiteSpace($CheckpointPath)) {
        $effOut = if (-not [string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath } else { Split-Path -Parent $CheckpointPath }
        Save-DeployCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $effOut -HmacKeyDirectory $HmacKeyDirectory
    }
    return $VerificationState
}

function Save-DeployCheckpoint {
    param(
        [Parameter(Mandatory)]
        [string]$CheckpointPath,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)]
        [string]$OutputPath,
        [string]$HmacKeyDirectory
    )

    if (Test-IsInsideGitRepo -Path $CheckpointPath) {
        throw "Refusing to write deploy-checkpoint.json inside a git working tree: '$CheckpointPath'."
    }

    if ($CheckpointData.Contains('verificationState') -and $null -ne $CheckpointData['verificationState']) {
        $verState = [string]$CheckpointData['verificationState']
        if ($script:ValidVerificationStates -notcontains $verState) {
            throw "Invalid verificationState '$verState'."
        }
    }

    $canonCfg = ConvertTo-CanonicalJson -InputObject $CheckpointData['resolvedConfig']
    $CheckpointData['resolvedConfigDigest'] = Get-Sha256Hex -Text $canonCfg
    if ($CheckpointData.Contains('writtenCostEstimate') -and $CheckpointData['writtenCostEstimate'] -is [System.Collections.IDictionary] -and $CheckpointData['writtenCostEstimate'].Contains('estimateDigest')) {
        $CheckpointData['estimateDigest'] = [string]$CheckpointData['writtenCostEstimate']['estimateDigest']
    }
    elseif (-not $CheckpointData.Contains('estimateDigest') -or [string]::IsNullOrWhiteSpace([string]$CheckpointData['estimateDigest'])) {
        throw 'CheckpointData is missing estimateDigest and writtenCostEstimate.estimateDigest.'
    }

    $forHmac = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
    foreach ($k in $CheckpointData.Keys) {
        if ($k -ne 'checkpointHmac') { $forHmac[$k] = $CheckpointData[$k] }
    }
    $hmac = Get-DeployCheckpointHmac -CanonicalPayload (ConvertTo-CanonicalJson -InputObject $forHmac) -KeyDirectory $HmacKeyDirectory -CreateKeyIfMissing
    if (-not [string]::IsNullOrWhiteSpace($hmac)) {
        $CheckpointData['checkpointHmac'] = $hmac
    }

    $plainCp = Unwrap-PsObjectForJsonInternal -Value $CheckpointData
    $json = [System.Text.Json.JsonSerializer]::Serialize($plainCp, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
    [void](Write-AtomicHardenedFile -Path $CheckpointPath -Content $json -BaseDirectory $OutputPath)
    $script:SignalState.CheckpointPath = $CheckpointPath
    $script:SignalState.CheckpointData = $CheckpointData
}

function New-ProbeOnlyDeployCheckpoint {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory checkpoint object; caller handles persistence.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)]
        [string]$ProbeRunId,
        [Parameter(Mandatory)]
        [string[]]$ProbeOrphans,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$WrittenCostEstimate,
        [Parameter(Mandatory)]
        [string]$CheckpointPath,
        [Parameter(Mandatory)]
        [string]$OutputPath,
        [DateTimeOffset]$StartedAtUtc = [DateTimeOffset]::UtcNow,
        [string]$HmacKeyDirectory,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $estDigest = [string]$WrittenCostEstimate['estimateDigest']
    $cpData = [ordered]@{
        schema                 = 'deploy-checkpoint/v1'
        labRunId               = [string]$Config['labRunId']
        federalAvdRef          = ([string]$Config['federalAvdRef']).ToLowerInvariant()
        path                   = [string]$Config['path']
        cloud                  = [string]$Config['cloud']
        tenantId               = ([string]$Config['tenantId']).ToLowerInvariant()
        approvedSubscriptions  = @($Config['approvedSubscriptions'] | ForEach-Object { ([string]$_).ToLowerInvariant() })
        isLab                  = [bool]$Config['isLab']
        teardownDeadlineUtc    = [string]$Config['teardownDeadlineUtc']
        resolvedConfig         = $Config
        resolvedConfigDigest   = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $Config)
        estimateDigest         = $estDigest
        startedAtUtc           = $StartedAtUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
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
        writtenCostEstimate    = $WrittenCostEstimate
        probeRunId             = $ProbeRunId
        probeOrphans           = [string[]]@($ProbeOrphans | ForEach-Object { [string]$_ })
    }
    [void](Test-DeployJsonSchema -Data $cpData -Schema $bundle.CheckpointSchema -ThrowOnError)
    Save-DeployCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $cpData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory
    return $cpData
}

function Get-SecretParametersForStage {
    param(
        [Parameter(Mandatory)][string]$Stage,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$TemplateJson,
        [Parameter(Mandatory)]$PinnedContext,
        [switch]$UseKeyVaultLookup,
        [string[]]$ApprovedKeyVaults = @(),
        [switch]$Unattended,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    $needed = [System.Collections.Generic.List[string]]::new()
    if ($Stage -eq 'poc') {
        $needed.Add('virtualMachineAdminUserName')
        $needed.Add('virtualMachineAdminPassword')
    }
    elseif ($Stage -eq 'sharedServices') {
        if ($Config['enableHelperVm'] -eq $true) {
            $needed.Add('virtualMachineAdminUserName')
            $needed.Add('virtualMachineAdminPassword')
        }
        if ($Config['domainJoinOperations'] -eq $true) {
            $needed.Add('domainJoinUserPrincipalName')
            $needed.Add('domainJoinUserPassword')
        }
    }
    elseif ($Stage -in @('standard', 'automated')) {
        if ($Config['createSessionHosts'] -ne $false -or $Config['enableHelperVm'] -eq $true) {
            $needed.Add('virtualMachineAdminUserName')
            $needed.Add('virtualMachineAdminPassword')
        }
        if ($Config['identitySolution'] -in @('ActiveDirectoryDomainServices', 'EntraDomainServices', 'EntraKerberos-Hybrid')) {
            $needed.Add('domainJoinUserPrincipalName')
            $needed.Add('domainJoinUserPassword')
        }
    }

    $secretObj = @{}
    if ($needed.Count -eq 0) { return $secretObj }

    $kvRefs = if ($Config.Contains('keyVaultSecretRefs') -and $Config['keyVaultSecretRefs'] -is [System.Collections.IDictionary]) { $Config['keyVaultSecretRefs'] } else { @{} }
    $approvedSubs = @($Config['approvedSubscriptions'])
    $tenantId = [string]$Config['tenantId']

    foreach ($sName in $needed) {
        [void](Assert-TemplateSecureStringParam -TemplateJson $TemplateJson -ParameterName $sName)

        if ($UseKeyVaultLookup) {
            if (-not $kvRefs.Contains($sName)) {
                throw "Missing keyVaultSecretRefs['$sName'] while -UseKeyVaultLookup is enabled."
            }
            $ref = $kvRefs[$sName]
            $vName = [string]$ref['vaultName']
            $secName = [string]$ref['secretName']

            if ($Unattended) {
                if ($ApprovedKeyVaults.Count -eq 0 -or -not ($ApprovedKeyVaults | Where-Object { $_ -ieq $vName })) {
                    throw "Key Vault '$vName' is not in -ApprovedKeyVaults allowlist (required in -Unattended)."
                }
            }
            else {
                $ok = Read-Host "Fetch secret '$secName' from Key Vault '$vName' for '$sName'? Type YES"
                if ($ok -cne 'YES') { throw "Key Vault secret lookup declined for '$sName'." }
            }

            $vault = Get-AzKeyVault -VaultName $vName -DefaultProfile $PinnedContext -ErrorAction Stop
            if ($null -eq $vault) { throw "Key Vault '$vName' not found in pinned context." }
            $vSub = $null
            if ($vault.ResourceId -match '\A/subscriptions/([^/]+)/') { $vSub = $Matches[1] }
            if ([string]::IsNullOrWhiteSpace($vSub) -or -not ($approvedSubs | Where-Object { $_ -ieq $vSub })) {
                throw "Key Vault '$vName' subscription '$vSub' is outside approvedSubscriptions."
            }
            if ($vault.TenantId -and $vault.TenantId -ine $tenantId) {
                throw "Key Vault '$vName' tenant '$($vault.TenantId)' mismatches '$tenantId'."
            }

            $secObj = Get-AzKeyVaultSecret -VaultName $vName -Name $secName -DefaultProfile $PinnedContext -ErrorAction Stop
            if ($null -eq $secObj -or $null -eq $secObj.SecretValue) {
                throw "Key Vault secret '$vName/$secName' returned null SecretValue."
            }
            if ($secObj.Attributes) {
                if ($secObj.Attributes.Enabled -ne $true) {
                    throw "Key Vault secret '$vName/$secName' is disabled."
                }
                if ($null -ne $secObj.Attributes.NotBefore -and $NowUtc -lt $secObj.Attributes.NotBefore) {
                    throw "Key Vault secret '$vName/$secName' is not yet active (NotBefore)."
                }
                if ($null -ne $secObj.Attributes.Expires -and $NowUtc -gt $secObj.Attributes.Expires) {
                    throw "Key Vault secret '$vName/$secName' is expired."
                }
            }
            Write-DeployLog -Stage 'secrets' -Message "Fetched secret reference vault=$vName secret=$secName version=$($secObj.Version)"
            $secretObj[$sName] = $secObj.SecretValue
        }
        else {
            if ($Unattended) {
                throw "Unattended deployment requires -UseKeyVaultLookup for active secureString parameter '$sName'."
            }
            if ($sName -like '*UserName*' -or $sName -like '*UserPrincipalName*') {
                $plainUser = Read-Host "Enter $sName"
                if ([string]::IsNullOrWhiteSpace($plainUser)) { throw "Empty username for '$sName'." }
                Add-RunScopedMaskValue -Value $plainUser
                $ss = [System.Security.SecureString]::new()
                foreach ($c in $plainUser.ToCharArray()) { $ss.AppendChar($c) }
                $ss.MakeReadOnly()
                $secretObj[$sName] = $ss
            }
            else {
                $secretObj[$sName] = Read-Host -AsSecureString -Prompt "Enter $sName"
            }
        }
    }

    return $secretObj
}

function Set-DeployLogAnalyticsWorkspaceCap {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Preserved verbatim from avd-ops@be7e2d6c; caller gates Azure mutations.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$WorkspaceResourceId,
        [Parameter(Mandatory)]
        [string[]]$ApprovedSubscriptions,
        [Parameter(Mandatory)]
        $PinnedContext,
        [string]$RepoRoot,
        [Nullable[decimal]]$DailyQuotaGb = [decimal]0.05,
        [int]$RetentionInDays = 30,
        [string]$ContractRoot
    )

    $parsedLa = Test-ArmResourceIdSemantic -ResourceId $WorkspaceResourceId -ExpectedProviderAndType 'Microsoft.OperationalInsights/workspaces' -ApprovedSubscriptions $ApprovedSubscriptions -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $effectiveRetention = $RetentionInDays
    if ($effectiveRetention -lt 30) {
        Write-Warning "Requested Log Analytics workspace retention ($RetentionInDays days) is below Azure workspace minimum 30; clamping to 30 days."
        $effectiveRetention = 30
    }
    elseif ($effectiveRetention -gt 730) {
        Write-Warning "Requested Log Analytics workspace retention ($RetentionInDays days) exceeds 730-day workspace limit; clamping workspace retentionInDays to 730 days (configure archive retention per-table)."
        $effectiveRetention = 730
    }

    $existingWs = Get-AzOperationalInsightsWorkspace -ResourceGroupName $parsedLa.ResourceGroupName -Name $parsedLa.ResourceName -DefaultProfile $PinnedContext -ErrorAction SilentlyContinue
    if ($null -ne $existingWs -and $existingWs.PSObject.Properties['RetentionInDays'] -and $null -ne $existingWs.RetentionInDays) {
        $prevRet = [int]$existingWs.RetentionInDays
        if ($prevRet -ne $effectiveRetention) {
            Write-Warning "Changing existing Log Analytics workspace '$($parsedLa.ResourceName)' retentionInDays from $prevRet to $effectiveRetention."
        }
    }

    # Use ARM REST PATCH instead of Set-AzOperationalInsightsWorkspace because Az.OperationalInsights types -DailyQuotaGb as Nullable<Int32> (coercing 0.05 to 0).
    $propsObj = [ordered]@{
        retentionInDays = $effectiveRetention
    }
    if ($null -ne $DailyQuotaGb) {
        $propsObj['workspaceCapping'] = [ordered]@{
            dailyQuotaGb = [double]$DailyQuotaGb
        }
    }
    $patchPayload = [ordered]@{
        properties = $propsObj
    } | ConvertTo-Json -Depth 4 -Compress
    $patchResp = Invoke-AzRestMethod -Method PATCH -Path "${WorkspaceResourceId}?api-version=2023-09-01" -Payload $patchPayload -DefaultProfile $PinnedContext -ErrorAction Stop
    if ($null -eq $patchResp -or $patchResp.StatusCode -lt 200 -or $patchResp.StatusCode -ge 300) {
        $statusCode = if ($null -eq $patchResp) { 'null' } else { [string]$patchResp.StatusCode }
        throw "Hard blocker: Log Analytics workspace '$($parsedLa.ResourceName)' cap PATCH failed with HTTP $statusCode."
    }
    $laReadBack = Get-AzOperationalInsightsWorkspace -ResourceGroupName $parsedLa.ResourceGroupName -Name $parsedLa.ResourceName -DefaultProfile $PinnedContext -ErrorAction Stop
    if ($null -eq $laReadBack -or [int]$laReadBack.RetentionInDays -ne $effectiveRetention) {
        throw "Hard blocker: newly created Log Analytics workspace '$($parsedLa.ResourceName)' failed retentionInDays=$effectiveRetention read-back verification."
    }
    if ($null -ne $DailyQuotaGb) {
        $readBackQuota = if ($null -ne $laReadBack.WorkspaceCapping) { $laReadBack.WorkspaceCapping.DailyQuotaGb } else { $null }
        if ($null -eq $readBackQuota -or ([math]::Abs([double]$readBackQuota - [double]$DailyQuotaGb) -gt 1e-6)) {
            throw "Hard blocker: newly created Log Analytics workspace '$($parsedLa.ResourceName)' failed dailyQuotaGb=$DailyQuotaGb / retentionInDays=$effectiveRetention read-back verification."
        }
    }
    return $parsedLa
}

function Invoke-FederalAvdStage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('networking', 'sharedServices', 'poc', 'standard', 'automated')]
        [string]$Stage,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,

        [Parameter(Mandatory)]
        $CheckoutInfo,

        [Parameter(Mandatory)]
        $PinnedContext,

        [Parameter(Mandatory)]
        [string]$OutputPath,

        [Parameter(Mandatory)]
        [string]$CheckpointPath,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,

        [string[]]$ReadOnlySubscriptions = @(),
        [hashtable]$PinnedContexts = @{},
        [switch]$UseKeyVaultLookup,
        [string[]]$ApprovedKeyVaults = @(),
        [switch]$Unattended,
        [string]$HmacKeyDirectory,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $subId = [string]$Config['targetSubscriptionId']
    $tenantId = [string]$Config['tenantId']
    $cloud = [string]$Config['cloud']
    $location = [string]$Config['location']
    $labRunId = [string]$Config['labRunId']
    $identifier = [string]$Config['identifier']
    $deployName = "$identifier-$Stage-$labRunId"

    $roSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ro in @($ReadOnlySubscriptions)) {
        if (-not [string]::IsNullOrWhiteSpace($ro)) { [void]$roSet.Add($ro.Trim()) }
    }
    if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
        foreach ($ro in @($Config['readOnlyPlatformSubscriptions'])) {
            if (-not [string]::IsNullOrWhiteSpace([string]$ro)) { [void]$roSet.Add(([string]$ro).Trim()) }
        }
    }
    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($Config['approvedSubscriptions']) -ReadOnlyPlatformSubscriptions @($roSet))
    if ($roSet.Contains($subId)) {
        throw "Refusing stage '$Stage' deployment: targetSubscriptionId '$subId' is in readOnlyPlatformSubscriptions."
    }
    if ($Stage -eq 'networking' -and $Config.Contains('privateDnsZonesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['privateDnsZonesSubscriptionId']) -and $roSet.Contains(([string]$Config['privateDnsZonesSubscriptionId']).Trim())) {
        Write-Warning "Stage 'networking': privateDnsZonesSubscriptionId '$($Config['privateDnsZonesSubscriptionId'])' is in readOnlyPlatformSubscriptions; omitting cross-subscription Private DNS write parameters. Central Private DNS A-record registration must be handled via Hub DINE policy or platform DNS admin."
    }
    $isLabStage = [bool]$Config['isLab']
    if ($Config.Contains('monitoringSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['monitoringSubscriptionId']) -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true -and $Config['enableMonitoring'] -eq $true -and $roSet.Contains(([string]$Config['monitoringSubscriptionId']).Trim())) {
        throw "Refusing stage '$Stage' deployment: monitoringSubscriptionId '$($Config['monitoringSubscriptionId'])' is in readOnlyPlatformSubscriptions."
    }

    $depRx = Get-DeployContractRegex -Name 'deploymentName' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if (-not $depRx.IsMatch($deployName)) {
        throw "Generated deploymentName '$deployName' violates deploymentName contract."
    }

    Assert-PinnedAzContext -PinnedContext $PinnedContext -ExpectedSubscriptionId $subId -ExpectedTenantId $tenantId -ExpectedCloud $cloud -ApprovedSubscriptions @($Config['approvedSubscriptions'])

    $tplInfo = $CheckoutInfo.VerifiedTemplates[$Stage]
    if ($null -eq $tplInfo) {
        throw "Verified template info missing for stage '$Stage'."
    }

    $stagingDir = Join-Path $OutputPath ('.staging-' + [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(4)).ToLowerInvariant())
    [void](New-HardenedDirectory -Path $stagingDir)

    $secretParams = @{}
    $deployParamArgs = @{}
    $whatIfParamArgs = @{}
    $paramFile = $null
    $chainedOut = if ($CheckpointData.Contains('outputs') -and $CheckpointData['outputs'] -is [System.Collections.IDictionary]) { $CheckpointData['outputs'] } else { $null }
    try {
        $paramFile = New-InertParametersFile -Stage $Stage -Config $Config -StagingDirectory $stagingDir -ChainedOutputs $chainedOut -TemplateJson $tplInfo.TemplateJson -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        $secretParams = Get-SecretParametersForStage -Stage $Stage -Config $Config -TemplateJson $tplInfo.TemplateJson -PinnedContext $PinnedContext `
            -UseKeyVaultLookup:$UseKeyVaultLookup -ApprovedKeyVaults $ApprovedKeyVaults -Unattended:$Unattended

        $parsedParamsDoc = Read-DeployJsonSafe -Path $paramFile
        $suppliedParams = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        if ($parsedParamsDoc -is [System.Collections.IDictionary] -and $parsedParamsDoc.Contains('parameters') -and $parsedParamsDoc['parameters'] -is [System.Collections.IDictionary]) {
            foreach ($pk in $parsedParamsDoc['parameters'].Keys) {
                [void]$suppliedParams.Add([string]$pk)
            }
        }
        foreach ($sk in $secretParams.Keys) {
            [void]$suppliedParams.Add([string]$sk)
        }

        # Fail closed if any required template parameter (no defaultValue) is absent so omitting
        # -SkipTemplateParameterPrompt for dynamic SecureString binding never triggers interactive prompts.
        if ($tplInfo.TemplateJson -is [System.Collections.IDictionary] -and $tplInfo.TemplateJson.Contains('parameters') -and $tplInfo.TemplateJson['parameters'] -is [System.Collections.IDictionary]) {
            foreach ($tpName in $tplInfo.TemplateJson['parameters'].Keys) {
                $tpDef = $tplInfo.TemplateJson['parameters'][$tpName]
                if ($tpDef -is [System.Collections.IDictionary] -and -not $tpDef.Contains('defaultValue') -and -not $suppliedParams.Contains([string]$tpName)) {
                    throw "Stage '$Stage' is missing required template parameter '$tpName' before WhatIf/deploy invocation."
                }
            }
        }

        $reservedCmdParams = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@(
                'Name', 'Location', 'TemplateFile', 'TemplateParameterFile', 'TemplateParameterObject',
                'TemplateUri', 'TemplateObject', 'TemplateSpecId', 'TemplateParameterUri',
                'SkipTemplateParameterPrompt', 'DefaultProfile', 'ResultFormat', 'ExcludeChangeType',
                'ValidationLevel', 'Pre', 'WhatIf', 'Confirm', 'Mode', 'DeploymentDebugLogLevel',
                'AsJob', 'Tag', 'QueryString', 'Verbose', 'Debug', 'ErrorAction', 'WarningAction',
                'InformationAction', 'ProgressAction', 'ErrorVariable', 'WarningVariable',
                'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable'
            ),
            [System.StringComparer]::OrdinalIgnoreCase
        )
        foreach ($sk in $secretParams.Keys) {
            if ($reservedCmdParams.Contains([string]$sk)) {
                throw "Secret parameter name '$sk' collides with a reserved deployment cmdlet parameter on stage '$Stage'."
            }
        }

        # Az.Resources 10.2.3 throws "Unable to serialize secure string value" when [SecureString]
        # is passed inside -TemplateParameterObject, and disables dynamic template parameter binding
        # when -SkipTemplateParameterPrompt is set. Always pass the zero-secret inert parameter file
        # plus splatted dynamic [SecureString] parameters when secrets exist.
        $deployParamArgs['TemplateParameterFile'] = $paramFile
        $whatIfParamArgs['TemplateParameterFile'] = $paramFile
        if ($secretParams.Count -gt 0) {
            foreach ($sk in $secretParams.Keys) {
                $deployParamArgs[$sk] = $secretParams[$sk]
                $whatIfParamArgs[$sk] = $secretParams[$sk]
            }
        }
        else {
            $depCmdInfo = Get-Command -Name 'New-AzSubscriptionDeployment' -ErrorAction SilentlyContinue
            if ($null -ne $depCmdInfo -and $null -ne $depCmdInfo.Parameters -and $depCmdInfo.Parameters.ContainsKey('SkipTemplateParameterPrompt')) {
                $deployParamArgs['SkipTemplateParameterPrompt'] = $true
            }
            $whatIfCmdInfo = Get-Command -Name 'Get-AzSubscriptionDeploymentWhatIfResult' -ErrorAction SilentlyContinue
            if ($null -ne $whatIfCmdInfo -and $null -ne $whatIfCmdInfo.Parameters -and $whatIfCmdInfo.Parameters.ContainsKey('SkipTemplateParameterPrompt')) {
                $whatIfParamArgs['SkipTemplateParameterPrompt'] = $true
            }
        }

        # Pre-deployment WhatIf gate (fail closed on null/error/non-Succeeded, unexpected Delete, or Modify on referenced-not-owned)
        $whatIfResult = Get-AzSubscriptionDeploymentWhatIfResult -Name $deployName -Location $location -TemplateFile $tplInfo.FullPath @whatIfParamArgs -DefaultProfile $PinnedContext -ErrorAction Stop
        if ($null -eq $whatIfResult) {
            throw "Pre-deployment WhatIf check returned null for stage '$Stage' ($deployName)."
        }
        if ($whatIfResult.PSObject.Properties['Error'] -and $null -ne $whatIfResult.Error) {
            $errCode = if ($whatIfResult.Error.PSObject.Properties['Code'] -and $null -ne $whatIfResult.Error.Code) { [string]$whatIfResult.Error.Code } else { 'WhatIfError' }
            $errMsg = if ($whatIfResult.Error.PSObject.Properties['Message'] -and $null -ne $whatIfResult.Error.Message) { [string]$whatIfResult.Error.Message } else { [string]$whatIfResult.Error }
            $safeCode = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $errCode)
            $safeMsg = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $errMsg)
            throw "Pre-deployment WhatIf check failed for stage '$Stage' ($deployName) [$safeCode]: $safeMsg"
        }
        $whatIfStatus = if ($whatIfResult.PSObject.Properties['Status'] -and $null -ne $whatIfResult.Status) { [string]$whatIfResult.Status } else { '' }
        if ([string]::IsNullOrWhiteSpace($whatIfStatus) -or ($whatIfStatus -ine 'Succeeded')) {
            $safeStatus = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $whatIfStatus)
            throw "Pre-deployment WhatIf check status '$safeStatus' is not Succeeded for stage '$Stage' ($deployName)."
        }
        if ($whatIfResult.PSObject.Properties['Changes'] -and $null -ne $whatIfResult.Changes) {
            $refIds = [System.Collections.Generic.List[string]]::new()
            foreach ($refKey in @('existingVnetResourceId', 'existingSubnetResourceId', 'existingLogAnalyticsWorkspaceResourceId')) {
                if ($Config.Contains($refKey) -and $null -ne $Config[$refKey]) {
                    $refVal = ([string]$Config[$refKey]).Trim().TrimEnd('/')
                    if (-not [string]::IsNullOrWhiteSpace($refVal)) {
                        $refIds.Add($refVal)
                        if ($refKey -eq 'existingSubnetResourceId' -and $refVal -match '(?i)\A(.+/providers/Microsoft\.Network/virtualNetworks/[^/]+)/subnets/[^/]+\z') {
                            $refIds.Add($Matches[1])
                        }
                    }
                }
            }
            $allowedChangeTypes = @('Create', 'Modify', 'Delete', 'Deploy', 'NoChange', 'Ignore')
            foreach ($chg in @($whatIfResult.Changes)) {
                if ($null -eq $chg) { continue }
                $chgType = if ($chg.PSObject.Properties['ChangeType']) { [string]$chg.ChangeType } else { '' }
                $resId = if ($chg.PSObject.Properties['FullyQualifiedResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$chg.FullyQualifiedResourceId)) {
                    [string]$chg.FullyQualifiedResourceId
                }
                elseif ($chg.PSObject.Properties['RelativeResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$chg.RelativeResourceId)) {
                    [string]$chg.RelativeResourceId
                }
                else {
                    ''
                }
                if ($roSet.Count -gt 0 -and $chgType -in @('Create', 'Modify', 'Delete', 'Deploy') -and $resId -match '(?i)/subscriptions/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:/|\z)') {
                    $chgSubId = $Matches[1]
                    if ($roSet.Contains($chgSubId)) {
                        throw "WhatIf reported write change '$chgType' targeting read-only platform subscription '$chgSubId' on '$resId'."
                    }
                }
                if ([string]::IsNullOrWhiteSpace($chgType) -or ($chgType -ieq 'Unsupported') -or ($chgType -notin $allowedChangeTypes)) {
                    $safeChgType = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $chgType)
                    $safeResId = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $resId)
                    if ($Unattended) {
                        throw "WhatIf reported unsupported or unknown change type '$safeChgType' on '$safeResId' in -Unattended mode."
                    }
                    $ack = Read-Host "WhatIf reported unsupported or unknown change type '$safeChgType' on '$safeResId'. Type YES to proceed"
                    if ($ack -cne 'YES') { throw "Aborted due to WhatIf change type '$safeChgType' on '$safeResId'." }
                }
                elseif ($chgType -eq 'Delete') {
                    if ($Unattended) {
                        throw "WhatIf reported unexpected Delete on '$resId' in -Unattended mode."
                    }
                    $ack = Read-Host "WhatIf reported Delete on '$resId'. Type YES to proceed"
                    if ($ack -cne 'YES') { throw "Aborted due to WhatIf Delete on '$resId'." }
                }
                elseif ($chgType -eq 'Modify') {
                    $normResId = $resId.Trim().TrimEnd('/')
                    if ([string]::IsNullOrWhiteSpace($normResId)) {
                        if ($refIds.Count -gt 0) {
                            if ($Unattended) {
                                throw 'WhatIf reported Modify with empty resource ID while referenced-not-owned resources are configured in -Unattended mode.'
                            }
                            $ack = Read-Host 'WhatIf reported Modify with empty resource ID while referenced resources are configured. Type YES to proceed'
                            if ($ack -cne 'YES') { throw 'Aborted due to WhatIf Modify with empty resource ID.' }
                        }
                    }
                    else {
                        $isRef = $false
                        foreach ($ref in $refIds) {
                            if ($normResId -ieq $ref -or $normResId.StartsWith("$ref/", [System.StringComparison]::OrdinalIgnoreCase)) {
                                $isRef = $true
                                break
                            }
                        }
                        if ($isRef) {
                            if ($Unattended) {
                                throw "WhatIf reported Modify on referenced-not-owned resource '$resId' in -Unattended mode."
                            }
                            $ack = Read-Host "WhatIf reported Modify on referenced resource '$resId'. Type YES to proceed"
                            if ($ack -cne 'YES') { throw "Aborted due to WhatIf Modify on '$resId'." }
                        }
                    }
                }
            }
        }

        # Write atomic "started" checkpoint immediately before mutating deployment
        $nowIso = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $stageEntry = [ordered]@{
            stage          = $Stage
            deploymentName = $deployName
            subscriptionId = $subId.ToLowerInvariant()
            location       = $location
            status         = 'started'
            startedAtUtc   = $nowIso
        }
        $stagesList = [System.Collections.Generic.List[object]]::new()
        foreach ($existing in @($CheckpointData['stages'])) { $stagesList.Add($existing) }
        $stagesList.Add($stageEntry)
        $CheckpointData['stages'] = @($stagesList.ToArray())
        $CheckpointData['verificationState'] = 'deployment_in_progress'
        Save-DeployCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory

        Write-DeployLog -Stage $Stage -Message "Starting New-AzSubscriptionDeployment name=$deployName location=$location"

        $dep = $null
        $depId = "/subscriptions/$subId/providers/Microsoft.Resources/deployments/$deployName"
        $stageError = $null
        $laId = ''
        try {
            $dep = New-AzSubscriptionDeployment -Name $deployName -Location $location -TemplateFile $tplInfo.FullPath @deployParamArgs -DefaultProfile $PinnedContext -ErrorAction Stop
            if ($null -ne $dep -and $dep.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$dep.Id)) {
                $depId = [string]$dep.Id
            }
        }
        catch {
            $stageError = $_
        }
        finally {
            # Capture deployment operations, tag created RGs + owned Step 1 resources (lab runs only), enforce LA cap/retention, and flush checkpoint even on partial failure
            $captureErr = $null
            try {
                $captured = Get-RecursiveDeploymentResources -DeploymentResourceId $depId -PinnedContext $PinnedContext
                $tagPayload = @{}
                if ($Config.Contains('tags') -and $Config['tags'] -is [System.Collections.IDictionary]) {
                    foreach ($tk in $Config['tags'].Keys) {
                        $tkStr = [string]$tk
                        if (-not $script:ReservedLabTagKeys.Contains($tkStr)) {
                            $tagPayload[$tkStr] = $Config['tags'][$tk]
                        }
                    }
                }
                if ($isLabStage) {
                    $tagPayload['avdops-lab-run'] = $labRunId
                    $tagPayload['teardownDeadlineUtc'] = [string]$Config['teardownDeadlineUtc']
                }
                Merge-CapturedResourcesIntoCheckpoint -CheckpointData $CheckpointData -Captured $captured -TagPayload $tagPayload -PinnedContext $PinnedContext -DefaultLocation $location -IsLab:$isLabStage -TagResources:$isLabStage
            }
            catch {
                $captureErr = $_
            }

            if ($null -ne $dep) {
                $rawOut = @{}
                if ($null -ne $dep.Outputs) {
                    foreach ($ok in $dep.Outputs.Keys) {
                        $rawOut[$ok] = $dep.Outputs[$ok].Value
                    }
                }
                $normOut = [ordered]@{}
                $hpId = [string]($rawOut['hostPoolResourceId'] ?? '')
                $wsId = [string]($rawOut['workspaceResourceId'] ?? $rawOut['avdWorkspaceResourceId'] ?? '')
                $hrgId = [string]($rawOut['hostResourceGroupId'] ?? $rawOut['hostResouceGroupId'] ?? $rawOut['sessionHostResourceGroupId'] ?? '')
                $vnetId = [string]($rawOut['vnetResourceId'] ?? $rawOut['virtualNetworkResourceId'] ?? '')
                $laId = [string]($rawOut['logAnalyticsWorkspaceResourceId'] ?? '')
                $bvId = [string]($rawOut['fslogixBackupVaultResourceId'] ?? '')
                $spId = [string]($rawOut['scalingPlanResourceId'] ?? '')
                $shCfgId = [string]($rawOut['sessionHostConfigurationResourceId'] ?? '')
                $shMgmtId = [string]($rawOut['sessionHostManagementResourceId'] ?? '')
                if ($hpId) { $normOut['hostPoolResourceId'] = $hpId }
                if ($wsId) { $normOut['workspaceResourceId'] = $wsId }
                if ($hrgId) { $normOut['hostResourceGroupId'] = $hrgId }
                if ($vnetId) { $normOut['vnetResourceId'] = $vnetId }
                if ($laId) { $normOut['logAnalyticsWorkspaceResourceId'] = $laId }
                if ($bvId) { $normOut['fslogixBackupVaultResourceId'] = $bvId }
                if ($spId) { $normOut['scalingPlanResourceId'] = $spId }
                if ($shCfgId) { $normOut['sessionHostConfigurationResourceId'] = $shCfgId }
                if ($shMgmtId) { $normOut['sessionHostManagementResourceId'] = $shMgmtId }
                # Coerce ARM array outputs to [string[]] so Newtonsoft.Json.Linq.JArray/JValue items do not serialize as [] and elements are unwrapped from PSObject
                if ($rawOut['subnetResourceIds']) { $normOut['subnetResourceIds'] = [string[]]@($rawOut['subnetResourceIds'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) }
                elseif ($rawOut['sessionHostSubnetResourceId']) { $normOut['subnetResourceIds'] = [string[]]@([string]$rawOut['sessionHostSubnetResourceId']) }
                if ($rawOut['fslogixLocalProfileStorageAccountResourceIds']) { $normOut['fslogixLocalProfileStorageAccountResourceIds'] = [string[]]@($rawOut['fslogixLocalProfileStorageAccountResourceIds'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) }
                if ($rawOut['virtualMachineNames']) { $normOut['virtualMachineNames'] = [string[]]@($rawOut['virtualMachineNames'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) }
                $stageEntry['outputs'] = $normOut
                if (-not $CheckpointData.Contains('outputs') -or $null -eq $CheckpointData['outputs']) {
                    $CheckpointData['outputs'] = [ordered]@{}
                }
                foreach ($ok in $normOut.Keys) {
                    $CheckpointData['outputs'][$ok] = $normOut[$ok]
                }
            }

            if ([string]::IsNullOrWhiteSpace($laId)) {
                $discLa = @($CheckpointData['taggedOwnedResources'] | Where-Object { $_ -match '/providers/Microsoft\.OperationalInsights/workspaces/[^/]+\z' }) | Select-Object -First 1
                if ($discLa) { $laId = [string]$discLa }
            }

            $laErr = $null
            if (-not [string]::IsNullOrWhiteSpace($laId) -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true) {
                try {
                    $stageLimits = (Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot).Contract['safeLimits']
                    $minLaQuota = [decimal]$stageLimits['minDailyQuotaGb']
                    $maxLaQuota = [decimal]$stageLimits['maxDailyQuotaGb']
                    $hasAuditRet = ($Config.Contains('auditRetentionDays') -and $null -ne $Config['auditRetentionDays'])
                    if ($isLabStage -and $hasAuditRet -and [int]$Config['auditRetentionDays'] -gt 31) {
                        throw "auditRetentionDays ($($Config['auditRetentionDays'])) cannot exceed 31 days when isLab is true."
                    }
                    [Nullable[decimal]]$laDailyQuotaGb = $null
                    if ($Config.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $Config['logAnalyticsDailyQuotaGb']) {
                        $rawStageQuota = $Config['logAnalyticsDailyQuotaGb']
                        if ($rawStageQuota -is [bool] -or ($rawStageQuota -is [string] -and [string]::IsNullOrWhiteSpace($rawStageQuota))) {
                            throw "Invalid logAnalyticsDailyQuotaGb '$rawStageQuota'; expected finite number."
                        }
                        $stageQuotaDbl = [double]$rawStageQuota
                        if ([double]::IsNaN($stageQuotaDbl) -or [double]::IsInfinity($stageQuotaDbl)) {
                            throw "Invalid logAnalyticsDailyQuotaGb '$rawStageQuota'; expected finite number."
                        }
                        $laDailyQuotaGb = [math]::Round([decimal]$rawStageQuota, 6)
                        if ($laDailyQuotaGb -lt $minLaQuota -or $laDailyQuotaGb -gt $maxLaQuota) {
                            throw "logAnalyticsDailyQuotaGb ($laDailyQuotaGb) must be between $minLaQuota and $maxLaQuota."
                        }
                        if ($Stage -eq 'automated' -and $isLabStage -and $laDailyQuotaGb -lt [decimal]0.5) {
                            throw "Invalid logAnalyticsDailyQuotaGb ($laDailyQuotaGb) for automated lab monitoring; minimum is 0.5 GB/day."
                        }
                    }
                    elseif ($Stage -eq 'automated' -and $isLabStage) {
                        $laDailyQuotaGb = [math]::Max([decimal]0.5, [decimal]$stageLimits['defaultDailyQuotaGb'])
                    }
                    elseif ($isLabStage) {
                        $laDailyQuotaGb = [decimal]$stageLimits['defaultDailyQuotaGb']
                    }
                    $laRetentionDays = if (-not $isLabStage -and $hasAuditRet) {
                        [int]$Config['auditRetentionDays']
                    }
                    else {
                        [int]$stageLimits['defaultLogRetentionDays']
                    }
                    $laCtx = $PinnedContext
                    if ($laId -match '\A/subscriptions/([^/]+)/') {
                        $laSub = $Matches[1]
                        if ($roSet.Contains($laSub)) {
                            throw "Refusing Log Analytics workspace PATCH targeting read-only subscription '$laSub'."
                        }
                        $mappedLaCtx = Get-ContextForSubscription -SubscriptionId $laSub -PinnedContexts $PinnedContexts
                        if ($null -ne $mappedLaCtx) { $laCtx = $mappedLaCtx }
                    }
                    $parsedLa = Set-DeployLogAnalyticsWorkspaceCap -WorkspaceResourceId $laId -ApprovedSubscriptions @($Config['approvedSubscriptions']) -PinnedContext $laCtx -RepoRoot $RepoRoot -DailyQuotaGb $laDailyQuotaGb -RetentionInDays $laRetentionDays -ContractRoot $ContractRoot
                    $capWindowNote = if ($Stage -eq 'automated' -and $isLabStage) { 'UTC reset, soft-cap overrun, and brief uncapped pre-PATCH ingestion window caveats apply' } else { 'UTC reset and soft-cap overrun caveats apply' }
                    Write-DeployLog -Stage $Stage -Message "Verified Log Analytics dailyQuotaGb=$laDailyQuotaGb and retentionInDays=$laRetentionDays on $($parsedLa.ResourceName) ($capWindowNote)."
                }
                catch {
                    $laErr = $_
                }
            }

            if ($null -ne $laErr) {
                $tdCmd = "pwsh -NoProfile -File scripts/deploy/Invoke-FederalAvdDeploy.ps1 -Teardown -Resume `"$CheckpointPath`""
                $laAlert = "ALERT: Stage '$Stage' failed Log Analytics dailyQuotaGb cap patch/verification before completion; an uncapped Log Analytics workspace may still incur ingestion charges. Recommend teardown: $tdCmd"
                Write-DeployLog -Level 'ERROR' -Stage $Stage -Message $laAlert
                Write-Warning $laAlert
            }
            elseif ($null -ne $stageError) {
                $stageBundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                $stageMat = if ($stageBundle.Contract['pathMatrix'].Contains($Stage)) { $stageBundle.Contract['pathMatrix'][$Stage] } else { $null }
                $monActiveStage = if ($Config.Contains('enableMonitoring')) { [bool]$Config['enableMonitoring'] } elseif ($null -ne $stageMat -and $stageMat.Contains('defaultEnableMonitoring')) { [bool]$stageMat['defaultEnableMonitoring'] } else { $false }
                if ($monActiveStage -and $Config['reuseExistingLogAnalyticsWorkspace'] -ne $true -and [string]::IsNullOrWhiteSpace($laId)) {
                    $tdCmd = "pwsh -NoProfile -File scripts/deploy/Invoke-FederalAvdDeploy.ps1 -Teardown -Resume `"$CheckpointPath`""
                    $stageAlert = "ALERT: Stage '$Stage' failed post-creation before Log Analytics dailyQuotaGb quota patching could run; if a workspace was partially created, recommend teardown: $tdCmd"
                    Write-DeployLog -Level 'ERROR' -Stage $Stage -Message $stageAlert
                    Write-Warning $stageAlert
                }
            }

            if ($null -ne $stageError -or $null -ne $captureErr -or $null -ne $laErr) {
                $stageEntry['status'] = 'failed'
                $errMsg = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text (($stageError ?? $laErr ?? $captureErr).Exception.Message))
                if ($errMsg.Length -gt 240) { $errMsg = $errMsg.Substring(0, 240) }
                $stageEntry['errorCodes'] = @([ordered]@{ code = 'stage-error'; message = $errMsg })
            }
            else {
                $stageEntry['status'] = 'succeeded'
                $CheckpointData['verificationState'] = 'deployed_pending_verification'
            }
            $stageEntry['completedAtUtc'] = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
            Save-DeployCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory
        }

        if ($null -ne $stageError) { throw (Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $stageError.Exception.Message)) }
        if ($null -ne $laErr) { throw (Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $laErr.Exception.Message)) }
        if ($null -ne $captureErr) { throw (Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $captureErr.Exception.Message)) }

        return $stageEntry
    }
    finally {
        foreach ($k in @($secretParams.Keys)) {
            $val = $secretParams[$k]
            if ($null -ne $val -and $val -is [System.IDisposable]) {
                $val.Dispose()
            }
            $secretParams.Remove($k)
        }
        $deployParamArgs.Clear()
        $whatIfParamArgs.Clear()
        Remove-Variable -Name deployParamArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name whatIfParamArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name secretParams -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Resume-FederalAvdDeploy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$CheckpointPath,
        [string]$FederalAvdPath,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [string[]]$ApprovedKeyVaults = @(),
        [switch]$Unattended,
        [switch]$LivePricing,
        [switch]$UseKeyVaultLookup,
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [decimal]$ApproveEstimate = 0,
        [string]$ApproveEstimateDigest,
        [string]$ApprovalExpiresUtc,
        [switch]$ConfirmManagedHsmSoftDeleteBilling,
        [string]$GoBatchRef,
        [switch]$AllowSmallUnknownCeiling,
        [string]$SmallCeilingJustification,
        [int]$PollMaxAttempts = 6,
        [int]$PollIntervalSeconds = 5,
        [string]$HmacKeyDirectory,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [string]$ThreatRegisterPath,
        [System.Collections.IDictionary]$ThreatRegister,
        [scriptblock]$PinContextFn,
        [scriptblock]$HttpRequester,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $cpSafePath = Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'ResumeCheckpoint'
    $cpDir = if (-not [string]::IsNullOrWhiteSpace($OutputPath)) { Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath' } else { Split-Path -Parent $cpSafePath }
    $cpData = Read-DeployJsonSafe -Path $cpSafePath
    [void](Test-DeployJsonSchema -Data $cpData -Schema $bundle.CheckpointSchema -ThrowOnError)

    if ([string]$cpData['federalAvdRef'] -ine [string]$bundle.Contract['pinnedSha40']) {
        throw "Checkpoint federalAvdRef '$($cpData['federalAvdRef'])' differs from pinned contract SHA '$($bundle.Contract['pinnedSha40'])'; upgrades across -Resume are refused."
    }

    # Verify digests & fail-closed HMAC (using constant-time FixedTimeEquals)
    $resolvedCfg = $cpData['resolvedConfig']
    $expectedCfgDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $resolvedCfg)
    if ($cpData['resolvedConfigDigest'] -cne $expectedCfgDigest) {
        throw "Checkpoint resolvedConfigDigest mismatch (expected $expectedCfgDigest, got $($cpData['resolvedConfigDigest']))."
    }

    # Fail-closed HMAC verification (constant-time FixedTimeEquals); stripping checkpointHmac must throw.
    [void](Test-DeployCheckpointHmac -CheckpointData $cpData -HmacKeyDirectory $HmacKeyDirectory -ThrowOnFailure)

    # Re-validate securityWaivers[], relaxed controls, and (targetSubscriptionId, cloud) scope binding on every resume
    $cpCloudNorm = [string]$cpData['cloud']
    $cfgTargetSubNorm = ([string]$resolvedCfg['targetSubscriptionId']).Trim().ToLowerInvariant()
    $cpApprovedNorm = @($cpData['approvedSubscriptions'] | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() })
    if (-not ($cpApprovedNorm -contains $cfgTargetSubNorm)) {
        throw "Checkpoint resolvedConfig.targetSubscriptionId '$cfgTargetSubNorm' is outside checkpoint approvedSubscriptions."
    }
    $resumeWaivers = Test-DeploySecurityWaivers -Config $resolvedCfg -NowUtc $NowUtc `
        -ExpectedSubscriptionId $cfgTargetSubNorm -ExpectedCloud $cpCloudNorm `
        -ThreatRegisterPath $ThreatRegisterPath -ThreatRegister $ThreatRegister `
        -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ThrowOnError
    if ($resolvedCfg.Contains('storagePublicNetworkAccess') -and -not [string]::IsNullOrWhiteSpace([string]$resolvedCfg['storagePublicNetworkAccess'])) {
        $resumePna = [string]$resolvedCfg['storagePublicNetworkAccess']
        if ($resumePna -cne 'Disabled' -and -not ($resumeWaivers.WaivedControlIds -contains 't15-storage-disable-public-network')) {
            throw "Checkpoint resume blocked: storagePublicNetworkAccess='$resumePna' lacks an active securityWaivers[] entry for 't15-storage-disable-public-network' (AVD-T15)."
        }
    }

    if ($cpData.Contains('pausedState') -and $cpData['pausedState'] -is [System.Collections.IDictionary]) {
        $ps = $cpData['pausedState']
        $psIsPaused = ($ps.Contains('isPaused') -and [bool]$ps['isPaused'])
        $psPhase = if ($ps.Contains('pausePhase')) { [string]$ps['pausePhase'] } else { '' }
        if ($psIsPaused -or (-not [string]::IsNullOrWhiteSpace($psPhase) -and $psPhase -cne 'active')) {
            throw "Checkpoint is paused or mid-lifecycle (isPaused=$psIsPaused, pausePhase='$psPhase'). Run -ResumePaused -CheckpointFile '$cpSafePath' first before using -Resume."
        }
    }

    if ($Unattended) {
        if ([string]::IsNullOrWhiteSpace($TenantId) -or $ApprovedSubscriptions.Count -eq 0) {
            throw 'Unattended -Resume requires explicit -TenantId and -ApprovedSubscriptions.'
        }
        if ($TenantId -ine [string]$cpData['tenantId']) {
            throw "Checkpoint tenantId mismatch: expected '$($cpData['tenantId'])', got '$TenantId'."
        }
        foreach ($sub in @($cpData['approvedSubscriptions'])) {
            if (-not ($ApprovedSubscriptions | Where-Object { $_ -ieq $sub })) {
                throw "Checkpoint subscription '$sub' is not in -ApprovedSubscriptions."
            }
        }
    }

    # Deadline check (Resume accepts past timestamps and flags overdue!)
    $deadlineCheck = Test-IsoUtcTimestamp -Value ([string]$cpData['teardownDeadlineUtc']) -ReferenceUtc $NowUtc
    if (-not $deadlineCheck.Valid) {
        throw "Invalid checkpoint teardownDeadlineUtc: $($deadlineCheck.Reason)"
    }
    if ($deadlineCheck.IsOverdue) {
        Write-DeployLog -Level 'WARN' -Stage 'resume' -Message "teardownDeadlineUtc ($($cpData['teardownDeadlineUtc'])) is OVERDUE. Run Step 7 teardown."
        if ($Unattended) {
            return [pscustomobject]@{
                ExitCode       = 3
                Overdue        = $true
                CheckpointData = $cpData
                Message        = "Overdue teardownDeadlineUtc ($($cpData['teardownDeadlineUtc'])); execute -Teardown."
            }
        }
    }

    # Re-run Step 2 live-price TTL check / fallback and full spend gate
    $cachedLive = if ($cpData.Contains('cachedLivePrices')) { $cpData['cachedLivePrices'] } else { $null }
    $prices = Get-DeployPrices -Config $resolvedCfg -LivePricing:$LivePricing -CachedLivePrices $cachedLive -NowUtc $NowUtc -HttpRequester $HttpRequester -SleepFn $SleepFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    Assert-DeployLivePricingPolicy -PriceData $prices -Config $resolvedCfg -LivePricing:$LivePricing -Unattended:$Unattended
    $est = Get-DeployCostEstimate -Config $resolvedCfg -PriceData $prices -GoBatchRef $GoBatchRef `
        -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    [void](Confirm-SpendGate -EstimateResult $est -Config $resolvedCfg -ApproveEstimate $ApproveEstimate `
        -ApproveEstimateDigest $ApproveEstimateDigest -ApprovalExpiresUtc $ApprovalExpiresUtc `
        -ConfirmManagedHsmSoftDeleteBilling:$ConfirmManagedHsmSoftDeleteBilling -GoBatchRef $GoBatchRef `
        -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification `
        -Unattended:$Unattended -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot)

    $changedCp = $false
    if ($resumeWaivers.MeteredWaiverControlIds.Count -gt 0 -and ([string]$cpData['estimateDigest'] -cne $est.EstimateDigest -or [string]$cpData['writtenCostEstimate']['schema'] -cne 'written-cost-estimate/v2')) {
        $cpData['writtenCostEstimate'] = $est.WrittenCostEstimate
        $cpData['estimateDigest'] = $est.EstimateDigest
        $changedCp = $true
    }

    $subId = [string]$resolvedCfg['targetSubscriptionId']
    $tenId = [string]$cpData['tenantId']
    $cloud = [string]$cpData['cloud']
    $labRunId = [string]$cpData['labRunId']
    $location = [string]$resolvedCfg['location']
    $roSubs = if ($resolvedCfg.Contains('readOnlyPlatformSubscriptions') -and $null -ne $resolvedCfg['readOnlyPlatformSubscriptions']) {
        @($resolvedCfg['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    } else {
        @()
    }
    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($resolvedCfg['approvedSubscriptions']) -ReadOnlyPlatformSubscriptions $roSubs)
    $roSetResume = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ro in $roSubs) { [void]$roSetResume.Add($ro) }
    if ($roSetResume.Contains($subId)) {
        throw "Refusing -Resume: targetSubscriptionId '$subId' is in readOnlyPlatformSubscriptions."
    }
    $isLabResume = [bool]$resolvedCfg['isLab']
    $resumeTagPayload = @{}
    if ($resolvedCfg.Contains('tags') -and $resolvedCfg['tags'] -is [System.Collections.IDictionary]) {
        foreach ($tk in $resolvedCfg['tags'].Keys) {
            $tkStr = [string]$tk
            if (-not $script:ReservedLabTagKeys.Contains($tkStr)) {
                $resumeTagPayload[$tkStr] = $resolvedCfg['tags'][$tk]
            }
        }
    }
    if ($isLabResume) {
        $resumeTagPayload['avdops-lab-run'] = $labRunId
        $resumeTagPayload['teardownDeadlineUtc'] = [string]$resolvedCfg['teardownDeadlineUtc']
    }

    $pinnedContexts = @{}
    foreach ($apSub in @($resolvedCfg['approvedSubscriptions'])) {
        $apStr = [string]$apSub
        if ([string]::IsNullOrWhiteSpace($apStr)) { continue }
        $pinnedContexts[$apStr] = if ($null -ne $PinContextFn) {
            & $PinContextFn $apStr $tenId $cloud
        }
        else {
            Initialize-DeployAzContext -LabRunId $labRunId -SubscriptionId $apStr -TenantId $tenId -Cloud $cloud
        }
    }
    $pinnedCtx = Get-ContextForSubscription -SubscriptionId $subId -PinnedContexts $pinnedContexts
    if ($null -eq $pinnedCtx) {
        $pinnedCtx = if ($null -ne $PinContextFn) {
            & $PinContextFn $subId $tenId $cloud
        }
        else {
            Initialize-DeployAzContext -LabRunId $labRunId -SubscriptionId $subId -TenantId $tenId -Cloud $cloud
        }
        $pinnedContexts[$subId] = $pinnedCtx
    }

    $exitCode = 0
    foreach ($st in @($cpData['stages'])) {
        $prevStatus = [string]$st['status']
        $depName = [string]$st['deploymentName']
        $attempt = 0
        while ($true) {
            $attempt++
            $lookupOutcome = 'Found'
            $depObj = $null
            try {
                $depObj = Get-AzSubscriptionDeployment -Name $depName -DefaultProfile $pinnedCtx -ErrorAction Stop
                if ($null -eq $depObj) { $lookupOutcome = 'NotFound' }
            }
            catch {
                if ($_.Exception.Message -match 'DeploymentNotFound|could not be found|NotFound') {
                    $lookupOutcome = 'NotFound'
                }
                else {
                    $lookupOutcome = 'QueryError'
                }
            }

            if ($lookupOutcome -eq 'QueryError') {
                $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
                break
            }
            if ($lookupOutcome -eq 'NotFound') {
                $st['status'] = 'failed'
                $changedCp = $true
                $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
                break
            }

            $psState = [string]$depObj.ProvisioningState
            if ($psState -eq 'Succeeded') {
                if ($prevStatus -ne 'succeeded') {
                    $changedCp = $true
                    $depId = if ($depObj.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$depObj.Id)) { [string]$depObj.Id } else { "/subscriptions/$subId/providers/Microsoft.Resources/deployments/$depName" }
                    $captureFailed = $false
                    try {
                        $captured = Get-RecursiveDeploymentResources -DeploymentResourceId $depId -PinnedContext $pinnedCtx
                        Merge-CapturedResourcesIntoCheckpoint -CheckpointData $cpData -Captured $captured -TagPayload $resumeTagPayload -PinnedContext $pinnedCtx -DefaultLocation $location -IsLab:$isLabResume -TagResources:$isLabResume
                    }
                    catch {
                        $captureFailed = $true
                        $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
                    }
                    $laWs = ''
                    if ($depObj.PSObject.Properties['Outputs'] -and $null -ne $depObj.Outputs) {
                        $rawOut = @{}
                        foreach ($ok in $depObj.Outputs.Keys) { $rawOut[$ok] = $depObj.Outputs[$ok].Value }
                        if ($rawOut['logAnalyticsWorkspaceResourceId']) { $laWs = [string]$rawOut['logAnalyticsWorkspaceResourceId'] }
                        if (-not $cpData.Contains('outputs') -or $null -eq $cpData['outputs']) { $cpData['outputs'] = [ordered]@{} }
                        foreach ($ok in @('hostPoolResourceId', 'workspaceResourceId', 'hostResourceGroupId', 'vnetResourceId', 'logAnalyticsWorkspaceResourceId', 'fslogixBackupVaultResourceId', 'scalingPlanResourceId', 'sessionHostConfigurationResourceId', 'sessionHostManagementResourceId')) {
                            if ($rawOut.ContainsKey($ok) -and $rawOut[$ok]) { $cpData['outputs'][$ok] = [string]$rawOut[$ok] }
                        }
                        if ($rawOut['subnetResourceIds']) { $cpData['outputs']['subnetResourceIds'] = @($rawOut['subnetResourceIds']) }
                    }
                    if ([string]::IsNullOrWhiteSpace($laWs)) {
                        $discLa = @($cpData['taggedOwnedResources'] | Where-Object { $_ -match '/providers/Microsoft\.OperationalInsights/workspaces/[^/]+\z' }) | Select-Object -First 1
                        if ($discLa) { $laWs = [string]$discLa }
                    }
                    if (-not [string]::IsNullOrWhiteSpace($laWs) -and $resolvedCfg['reuseExistingLogAnalyticsWorkspace'] -ne $true) {
                        try {
                            $resumeLimits = $bundle.Contract['safeLimits']
                            $minLaQuota = [decimal]$resumeLimits['minDailyQuotaGb']
                            $maxLaQuota = [decimal]$resumeLimits['maxDailyQuotaGb']
                            $hasAuditRetResume = ($resolvedCfg.Contains('auditRetentionDays') -and $null -ne $resolvedCfg['auditRetentionDays'])
                            if ($isLabResume -and $hasAuditRetResume -and [int]$resolvedCfg['auditRetentionDays'] -gt 31) {
                                throw "auditRetentionDays ($($resolvedCfg['auditRetentionDays'])) cannot exceed 31 days when isLab is true."
                            }
                            [Nullable[decimal]]$laDailyQuotaGb = $null
                            if ($resolvedCfg.Contains('logAnalyticsDailyQuotaGb') -and $null -ne $resolvedCfg['logAnalyticsDailyQuotaGb']) {
                                $rawResumeQuota = $resolvedCfg['logAnalyticsDailyQuotaGb']
                                if ($rawResumeQuota -is [bool] -or ($rawResumeQuota -is [string] -and [string]::IsNullOrWhiteSpace($rawResumeQuota))) {
                                    throw "Invalid logAnalyticsDailyQuotaGb '$rawResumeQuota'; expected finite number."
                                }
                                $resumeQuotaDbl = [double]$rawResumeQuota
                                if ([double]::IsNaN($resumeQuotaDbl) -or [double]::IsInfinity($resumeQuotaDbl)) {
                                    throw "Invalid logAnalyticsDailyQuotaGb '$rawResumeQuota'; expected finite number."
                                }
                                $laDailyQuotaGb = [math]::Round([decimal]$rawResumeQuota, 6)
                                if ($laDailyQuotaGb -lt $minLaQuota -or $laDailyQuotaGb -gt $maxLaQuota) {
                                    throw "logAnalyticsDailyQuotaGb ($laDailyQuotaGb) must be between $minLaQuota and $maxLaQuota."
                                }
                                if ([string]$resolvedCfg['path'] -eq 'automated' -and $isLabResume -and $laDailyQuotaGb -lt [decimal]0.5) {
                                    throw "Invalid logAnalyticsDailyQuotaGb ($laDailyQuotaGb) for automated lab monitoring; minimum is 0.5 GB/day."
                                }
                            }
                            elseif ([string]$resolvedCfg['path'] -eq 'automated' -and $isLabResume) {
                                $laDailyQuotaGb = [math]::Max([decimal]0.5, [decimal]$resumeLimits['defaultDailyQuotaGb'])
                            }
                            elseif ($isLabResume) {
                                $laDailyQuotaGb = [decimal]$resumeLimits['defaultDailyQuotaGb']
                            }
                            $laRetentionDays = if (-not $isLabResume -and $hasAuditRetResume) {
                                [int]$resolvedCfg['auditRetentionDays']
                            }
                            else {
                                [int]$resumeLimits['defaultLogRetentionDays']
                            }
                            $laCtx = $pinnedCtx
                            if ($laWs -match '\A/subscriptions/([^/]+)/') {
                                $laSub = $Matches[1]
                                if ($roSetResume.Contains($laSub)) {
                                    throw "Refusing Log Analytics workspace PATCH targeting read-only subscription '$laSub'."
                                }
                                $mappedLaCtx = Get-ContextForSubscription -SubscriptionId $laSub -PinnedContexts $pinnedContexts
                                if ($null -ne $mappedLaCtx) { $laCtx = $mappedLaCtx }
                            }
                            [void](Set-DeployLogAnalyticsWorkspaceCap -WorkspaceResourceId $laWs -ApprovedSubscriptions @($resolvedCfg['approvedSubscriptions']) -PinnedContext $laCtx -RepoRoot $RepoRoot -DailyQuotaGb $laDailyQuotaGb -RetentionInDays $laRetentionDays -ContractRoot $ContractRoot)
                        }
                        catch {
                            $st['status'] = 'failed'
                            $errMsg = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $_.Exception.Message)
                            if ($errMsg.Length -gt 240) { $errMsg = $errMsg.Substring(0, 240) }
                            $st['errorCodes'] = @([ordered]@{ code = 'la-cap-failed'; message = $errMsg })
                            Save-DeployCheckpoint -CheckpointPath $cpSafePath -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory
                            throw
                        }
                    }
                    if (-not $captureFailed) {
                        $st['status'] = 'succeeded'
                        $st['completedAtUtc'] = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
                    }
                    else {
                        $st['status'] = 'failed'
                    }
                }
                break
            }
            elseif ($psState -eq 'Failed') {
                $st['status'] = 'failed'
                $changedCp = $true
                $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
                $depId = if ($depObj.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$depObj.Id)) { [string]$depObj.Id } else { "/subscriptions/$subId/providers/Microsoft.Resources/deployments/$depName" }
                try {
                    $capturedFail = Get-RecursiveDeploymentResources -DeploymentResourceId $depId -PinnedContext $pinnedCtx
                    Merge-CapturedResourcesIntoCheckpoint -CheckpointData $cpData -Captured $capturedFail -TagPayload $resumeTagPayload -PinnedContext $pinnedCtx -DefaultLocation $location -IsLab:$isLabResume -TagResources:$isLabResume
                }
                catch {
                    $safeFailMsg = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $_.Exception.Message)
                    if ($safeFailMsg.Length -gt 240) { $safeFailMsg = $safeFailMsg.Substring(0, 240) }
                    Write-Warning "Failed to capture/tag resources from failed deployment '$depName': $safeFailMsg"
                }
                break
            }
            elseif ($psState -eq 'Canceled') {
                $st['status'] = 'canceled'
                $changedCp = $true
                $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
                break
            }
            elseif ($psState -in @('Accepted', 'Creating', 'Running')) {
                $st['status'] = $psState.ToLowerInvariant()
                $changedCp = $true
                if ($attempt -ge $PollMaxAttempts) {
                    $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 4
                    break
                }
                if ($PollIntervalSeconds -gt 0) {
                    if ($null -ne $SleepFn) { & $SleepFn $PollIntervalSeconds } else { Start-Sleep -Seconds $PollIntervalSeconds }
                }
                continue
            }
            else {
                $st['status'] = 'other'
                $changedCp = $true
                $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
                break
            }
        }
    }

    if ($exitCode -eq 4) {
        $curVerInProg = if ($cpData.Contains('verificationState')) { [string]$cpData['verificationState'] } else { '' }
        if ($curVerInProg -cne 'deployment_in_progress') {
            $cpData['verificationState'] = 'deployment_in_progress'
            $changedCp = $true
        }
    }
    elseif ($exitCode -eq 0 -and [string]::IsNullOrWhiteSpace($FederalAvdPath)) {
        $curVer = if ($cpData.Contains('verificationState')) { [string]$cpData['verificationState'] } else { '' }
        if ([string]::IsNullOrWhiteSpace($curVer) -or $curVer -in @('configuration_validated', 'deployment_in_progress')) {
            $cpData['verificationState'] = 'deployed_pending_verification'
            $changedCp = $true
        }
    }

    if ($changedCp) {
        Save-DeployCheckpoint -CheckpointPath $cpSafePath -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory
    }

    # Continue executing any remaining incomplete stages + Step 6 when checkout path is supplied
    if ($exitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($FederalAvdPath)) {
        $pathKey = [string]$resolvedCfg['path']
        $mat = $bundle.Contract['pathMatrix'][$pathKey]
        $expectedStages = [System.Collections.Generic.List[string]]::new()
        if ([bool]$mat['supportsNetworkingStep'] -and $resolvedCfg['deployNetworking'] -eq $true) { $expectedStages.Add('networking') }
        if ([bool]$mat['supportsSharedServicesStep'] -and $resolvedCfg['deploySharedServices'] -eq $true) { $expectedStages.Add('sharedServices') }
        $expectedStages.Add($pathKey)

        $succeededStages = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($st in @($cpData['stages'])) {
            if ([string]$st['status'] -eq 'succeeded') { [void]$succeededStages.Add([string]$st['stage']) }
        }
        $remaining = @($expectedStages | Where-Object { -not $succeededStages.Contains($_) })
        if ($remaining.Count -gt 0) {
            $checkoutInfo = Test-FederalAvdCheckout -FederalAvdPath $FederalAvdPath -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            foreach ($remStage in $remaining) {
                [void](Invoke-FederalAvdStage -Stage $remStage -Config $resolvedCfg -CheckoutInfo $checkoutInfo -PinnedContext $pinnedCtx `
                    -OutputPath $cpDir -CheckpointPath $cpSafePath -CheckpointData $cpData -ReadOnlySubscriptions $roSubs -PinnedContexts $pinnedContexts `
                    -UseKeyVaultLookup:$UseKeyVaultLookup -ApprovedKeyVaults $ApprovedKeyVaults -Unattended:$Unattended -HmacKeyDirectory $HmacKeyDirectory -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            }
        }
        if (-not $AllowInRepo) {
            [void](Export-FederalAvdHandoff -Config $resolvedCfg -CheckpointData $cpData -OutputPath $cpDir -AllowInRepo:$AllowInRepo -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
        }
        [void](Write-DeploySummaryReport -Config $resolvedCfg -CheckpointData $cpData -OutputPath $cpDir `
            -StartUtc $NowUtc -GoBatchRef ($GoBatchRef ?? 'resume') -AllowInRepo:$AllowInRepo -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
    }

    return [pscustomobject]@{
        ExitCode       = $exitCode
        Overdue        = $deadlineCheck.IsOverdue
        CheckpointData = $cpData
        Message        = "Reconciled $($cpData['stages'].Count) stage(s) with exitCode=$exitCode."
    }
}

#endregion

#region Step 7 Ordered Teardown

function Get-ProbeResourceTagValue {
    param($Obj, [string]$Key)
    if ($null -eq $Obj) { return $null }
    $tagsObj = $null
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains('Tags')) {
            $tagsObj = $Obj['Tags']
        }
        elseif ($Obj.Contains('Tag')) {
            $tagsObj = $Obj['Tag']
        }
    }
    elseif ($Obj.PSObject.Properties['Tags']) {
        $tagsObj = $Obj.Tags
    }
    elseif ($Obj.PSObject.Properties['Tag']) {
        $tagsObj = $Obj.Tag
    }
    if ($null -eq $tagsObj) { return $null }
    if ($tagsObj -is [System.Collections.Generic.IDictionary[string, string]]) {
        [string]$tv = $null
        if ($tagsObj.TryGetValue($Key, [ref]$tv)) { return $tv }
        return $null
    }
    if ($tagsObj -is [System.Collections.IDictionary]) {
        foreach ($tk in $tagsObj.Keys) {
            if ([string]$tk -ceq $Key) { return [string]$tagsObj[$tk] }
        }
        return $null
    }
    if ($tagsObj.PSObject.Properties[$Key]) {
        return [string]$tagsObj.$Key
    }
    return $null
}

function Remove-ProbeOrphansFromCheckpoint {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Preserved verbatim from avd-ops@be7e2d6c; caller gates Azure mutations.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort probe cleanup preserved verbatim from avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'CheckpointPath', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'OutputPath', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'HmacKeyDirectory', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'SleepFn', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][string]$OutputPath,
        [Parameter(Mandatory)][hashtable]$ContextBySub,
        [Parameter(Mandatory)][string[]]$ApprovedSubscriptions,
        [string]$HmacKeyDirectory,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $orphans = @($CheckpointData['probeOrphans'] | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($orphans.Count -eq 0) {
        return [pscustomobject]@{ Blocked = @(); Remaining = @() }
    }

    $probeRunId = if ($CheckpointData.Contains('probeRunId') -and -not [string]::IsNullOrWhiteSpace([string]$CheckpointData['probeRunId'])) {
        [string]$CheckpointData['probeRunId']
    }
    else {
        [string]$CheckpointData['labRunId']
    }
    $slug = (Get-Sha256Hex -Text $probeRunId).Substring(0, 10)
    $expectedSchedName = "shutdown-computevm-avdops-prb-$slug"
    $expectedVmName = "avdops-prb-$slug"
    $expectedNicName = "avdops-prb-$slug-nic"
    $expectedDiskName = "avdops-prb-$slug-osdisk"

    $startedAt = $null
    if ($CheckpointData.Contains('startedAtUtc') -and -not [string]::IsNullOrWhiteSpace([string]$CheckpointData['startedAtUtc'])) {
        $ts = Test-IsoUtcTimestamp -Value ([string]$CheckpointData['startedAtUtc'])
        if ($ts.Valid) { $startedAt = $ts.ParsedUtc }
    }

    $doSleep = {
        param([int]$Sec)
        if ($Sec -le 0) { return }
        if ($null -ne $SleepFn) { & $SleepFn $Sec } else { Start-Sleep -Seconds $Sec }
    }

    $allowedProbeTypes = @(
        'Microsoft.DevTestLab/schedules',
        'Microsoft.Compute/virtualMachines',
        'Microsoft.Network/networkInterfaces',
        'Microsoft.Compute/disks'
    )

    $orderedOrphans = [System.Collections.Generic.List[object]]::new()
    foreach ($id in $orphans) {
        $idStr = [string]$id
        $matchedType = $null
        foreach ($pt in $allowedProbeTypes) {
            try {
                $parsed = Test-ArmResourceIdSemantic -ResourceId $idStr -ExpectedProviderAndType $pt -ApprovedSubscriptions $ApprovedSubscriptions -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                $matchedType = $pt
                $orderIdx = switch ($pt) {
                    'Microsoft.DevTestLab/schedules'      { 0 }
                    'Microsoft.Compute/virtualMachines'   { 1 }
                    'Microsoft.Network/networkInterfaces' { 2 }
                    'Microsoft.Compute/disks'             { 3 }
                }
                $orderedOrphans.Add([pscustomobject]@{
                    Id                = $idStr
                    Type              = $pt
                    Order             = $orderIdx
                    SubscriptionId    = $parsed.SubscriptionId
                    ResourceGroupName = $parsed.ResourceGroupName
                    ResourceName      = $parsed.ResourceName
                })
                break
            }
            catch { }
        }
        if ($null -eq $matchedType) {
            throw "Refusing probeOrphans cleanup for invalid or unauthorized resource ID '$idStr'."
        }
    }

    $remainingSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $orphans) { [void]$remainingSet.Add([string]$id) }
    $blockedList = [System.Collections.Generic.List[object]]::new()

    $persistRemaining = {
        $CheckpointData['probeOrphans'] = @($remainingSet | ForEach-Object { [string]$_ })
        Save-DeployCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $CheckpointData -OutputPath $OutputPath -HmacKeyDirectory $HmacKeyDirectory
    }

    $vmDeletedOrAbsent = $false
    foreach ($item in @($orderedOrphans | Sort-Object Order)) {
        $ctx = $null
        foreach ($k in $ContextBySub.Keys) {
            if ($k -ieq $item.SubscriptionId) { $ctx = $ContextBySub[$k]; break }
        }
        if ($null -eq $ctx) {
            throw "Missing pinned context for probe orphan subscription '$($item.SubscriptionId)'."
        }

        try {
            switch ($item.Type) {
                'Microsoft.DevTestLab/schedules' {
                    if ($item.ResourceName -cne $expectedSchedName) {
                        throw "Probe schedule name '$($item.ResourceName)' does not match expected prefix '$expectedSchedName'."
                    }
                    $liveSched = $null
                    try {
                        $liveSched = Get-AzResource -ResourceId $item.Id -DefaultProfile $ctx -ErrorAction SilentlyContinue
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound') { throw }
                    }
                    if ($null -ne $liveSched) {
                        $tagVal = Get-ProbeResourceTagValue -Obj $liveSched -Key 'avdops-probe-run'
                        if ($tagVal -cne $probeRunId) {
                            throw "Probe schedule '$($item.ResourceName)' tag avdops-probe-run mismatch ('$tagVal' != '$probeRunId')."
                        }
                        $delSched = Invoke-AzRestMethod -Method DELETE -Path "$($item.Id)?api-version=2018-09-15" -DefaultProfile $ctx -ErrorAction Stop
                        if ($null -ne $delSched -and $delSched.StatusCode -ge 400 -and $delSched.StatusCode -ne 404) {
                            throw "Schedule DELETE returned HTTP $($delSched.StatusCode)."
                        }
                    }
                    [void]$remainingSet.Remove($item.Id)
                    & $persistRemaining
                }
                'Microsoft.Compute/virtualMachines' {
                    if ($item.ResourceName -cne $expectedVmName) {
                        throw "Probe VM name '$($item.ResourceName)' does not match expected prefix '$expectedVmName'."
                    }
                    $liveVm = $null
                    try {
                        $liveVm = Get-AzVM -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound') { throw }
                    }
                    if ($null -ne $liveVm) {
                        $tagVal = Get-ProbeResourceTagValue -Obj $liveVm -Key 'avdops-probe-run'
                        if ($tagVal -cne $probeRunId) {
                            throw "Probe VM '$($item.ResourceName)' tag avdops-probe-run mismatch ('$tagVal' != '$probeRunId')."
                        }
                        Remove-AzVM -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                        for ($p = 0; $p -lt 5; $p++) {
                            $chk = Get-AzVM -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                            if ($null -eq $chk) { break }
                            & $doSleep 2
                        }
                        $chkFinal = Get-AzVM -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                        if ($null -ne $chkFinal) {
                            throw "Probe VM '$($item.ResourceName)' still present after Remove-AzVM polling."
                        }
                    }
                    $vmDeletedOrAbsent = $true
                    [void]$remainingSet.Remove($item.Id)
                    & $persistRemaining
                }
                'Microsoft.Network/networkInterfaces' {
                    if ($item.ResourceName -cne $expectedNicName) {
                        throw "Probe NIC name '$($item.ResourceName)' does not match expected prefix '$expectedNicName'."
                    }
                    $liveNic = $null
                    try {
                        $liveNic = Get-AzNetworkInterface -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound') { throw }
                    }
                    if ($null -ne $liveNic) {
                        $tagVal = Get-ProbeResourceTagValue -Obj $liveNic -Key 'avdops-probe-run'
                        if ($tagVal -cne $probeRunId) {
                            throw "Probe NIC '$($item.ResourceName)' tag avdops-probe-run mismatch ('$tagVal' != '$probeRunId')."
                        }
                        $nicDeleted = $false
                        for ($try = 1; $try -le 6; $try++) {
                            try {
                                Remove-AzNetworkInterface -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                                $nicDeleted = $true
                                break
                            }
                            catch {
                                $msg = $_.Exception.Message
                                if ($msg -match 'NotFound|ResourceNotFound|ResourceGroupNotFound') {
                                    $nicDeleted = $true
                                    break
                                }
                                if ($try -lt 6 -and $msg -match '409|Conflict|NicInUse|InUse|in use|another operation') {
                                    & $doSleep 2
                                    continue
                                }
                                throw
                            }
                        }
                        if (-not $nicDeleted) {
                            throw "Probe NIC '$($item.ResourceName)' could not be deleted."
                        }
                    }
                    [void]$remainingSet.Remove($item.Id)
                    & $persistRemaining
                }
                'Microsoft.Compute/disks' {
                    if ($item.ResourceName -cne $expectedDiskName) {
                        throw "Probe OS disk name '$($item.ResourceName)' does not match expected exact name '$expectedDiskName'."
                    }
                    $liveDisk = $null
                    try {
                        $liveDisk = Get-AzDisk -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound') { throw }
                    }
                    if ($null -ne $liveDisk) {
                        $tagVal = Get-ProbeResourceTagValue -Obj $liveDisk -Key 'avdops-probe-run'
                        if ($null -ne $tagVal) {
                            if ($tagVal -cne $probeRunId) {
                                throw "Probe OS disk '$($item.ResourceName)' tag avdops-probe-run mismatch ('$tagVal' != '$probeRunId')."
                            }
                        }
                        else {
                            # Narrow untagged OS disk crash window: tag absent, exact name matches, TimeCreated within [startedAtUtc - 5m, startedAtUtc + 30m], and VM deleted
                            if ($null -eq $startedAt) {
                                throw "Untagged probe OS disk '$($item.ResourceName)' refused: checkpoint lacks valid startedAtUtc."
                            }
                            $diskCreated = $null
                            if ($liveDisk.PSObject.Properties['TimeCreated'] -and $null -ne $liveDisk.TimeCreated) {
                                $diskCreated = [DateTimeOffset]$liveDisk.TimeCreated
                            }
                            if ($null -eq $diskCreated -or $diskCreated -lt $startedAt.AddMinutes(-5) -or $diskCreated -gt $startedAt.AddMinutes(30)) {
                                throw "Untagged probe OS disk '$($item.ResourceName)' TimeCreated outside crash-window bounds [$($startedAt.AddMinutes(-5).ToString('o')), $($startedAt.AddMinutes(30).ToString('o'))]."
                            }
                            $vmStillExists = $false
                            if (-not $vmDeletedOrAbsent) {
                                $vmCheck = Get-AzVM -ResourceGroupName $item.ResourceGroupName -Name $expectedVmName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                                if ($null -ne $vmCheck) { $vmStillExists = $true }
                            }
                            if ($vmStillExists) {
                                throw "Untagged probe OS disk '$($item.ResourceName)' refused while VM '$expectedVmName' still exists."
                            }
                        }

                        for ($try = 1; $try -le 4; $try++) {
                            try {
                                Remove-AzDisk -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                                break
                            }
                            catch {
                                $msg = $_.Exception.Message
                                if ($msg -match 'NotFound|ResourceNotFound|ResourceGroupNotFound') { break }
                                if ($try -lt 4 -and $msg -match '409|Conflict|DiskAttached|in use') {
                                    & $doSleep 2
                                    continue
                                }
                                throw
                            }
                        }
                        for ($p = 0; $p -lt 4; $p++) {
                            $chkDisk = Get-AzDisk -ResourceGroupName $item.ResourceGroupName -Name $item.ResourceName -DefaultProfile $ctx -ErrorAction SilentlyContinue
                            if ($null -eq $chkDisk) { break }
                            & $doSleep 2
                        }
                    }
                    [void]$remainingSet.Remove($item.Id)
                    & $persistRemaining
                }
            }
        }
        catch {
            $safeErr = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $_.Exception.Message)
            if ($safeErr.Length -gt 240) { $safeErr = $safeErr.Substring(0, 240) }
            $blockedList.Add([ordered]@{ resourceId = $item.Id; reason = $safeErr })
        }
    }

    return [pscustomobject]@{
        Blocked   = @($blockedList.ToArray())
        Remaining = @($remainingSet | ForEach-Object { [string]$_ })
    }
}

function Invoke-FederalAvdTeardown {
    [CmdletBinding()]
    param(
        [string]$CheckpointPath,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [switch]$Execute,
        [switch]$DiscardLastCopy,
        [switch]$RequireHmac,
        [switch]$Unattended,
        [string]$LabSubscriptionsPath,
        [string]$HmacKeyDirectory,
        [scriptblock]$PinContextFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot

    if ([string]::IsNullOrWhiteSpace($CheckpointPath)) {
        if ($Unattended) {
            throw '-Teardown -Unattended requires -Resume <checkpointPath>.'
        }
        $runsDir = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.avd-ops/runs'
        $candidates = @(Get-ChildItem -Path (Join-Path $runsDir '*/deploy-checkpoint.json') -File -ErrorAction SilentlyContinue)
        if ($candidates.Count -eq 0) {
            throw "No deploy-checkpoint.json found under '$runsDir'."
        }
        for ($i = 0; $i -lt $candidates.Count; $i++) {
            Write-Host "[$i] $($candidates[$i].FullName)"
        }
        $sel = Read-Host 'Select checkpoint index for teardown'
        $idx = 0
        if (-not [int]::TryParse($sel, [ref]$idx) -or $idx -lt 0 -or $idx -ge $candidates.Count) {
            throw 'Invalid checkpoint selection.'
        }
        $CheckpointPath = $candidates[$idx].FullName
    }

    $cpData = Read-DeployJsonSafe -Path $CheckpointPath
    [void](Test-DeployJsonSchema -Data $cpData -Schema $bundle.CheckpointSchema -ThrowOnError)
    $cpDir = Split-Path -Parent (Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'TeardownCheckpoint')

    $probeOrphans = @(if ($cpData.Contains('probeOrphans') -and $null -ne $cpData['probeOrphans']) {
        $cpData['probeOrphans'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    $stages = @($cpData['stages'])
    $isProbeOnlyCp = ($stages.Count -eq 0 -and $probeOrphans.Count -gt 0)

    if ($RequireHmac -or $probeOrphans.Count -gt 0 -or $cpData.Contains('checkpointHmac')) {
        [void](Test-DeployCheckpointHmac -CheckpointData $cpData -HmacKeyDirectory $HmacKeyDirectory -ThrowOnFailure)
    }

    $resolvedCfg = $cpData['resolvedConfig']
    $cpTenant = [string]$cpData['tenantId']
    $cpSubs = @($cpData['approvedSubscriptions'])
    $cloud = [string]$cpData['cloud']
    $labRunId = [string]$cpData['labRunId']

    $roSubs = if ($resolvedCfg.Contains('readOnlyPlatformSubscriptions') -and $null -ne $resolvedCfg['readOnlyPlatformSubscriptions']) {
        @($resolvedCfg['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    } else {
        @()
    }
    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions $cpSubs -ReadOnlyPlatformSubscriptions $roSubs)
    $roSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ro in $roSubs) { [void]$roSet.Add($ro) }
    $cpSubSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($cs in $cpSubs) { [void]$cpSubSet.Add([string]$cs) }

    $writeTargetList = [System.Collections.Generic.List[string]]::new()
    $writeTargetSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $addWriteSub = {
        param([string]$Candidate, [switch]$RequireInCpApproved)
        if ([string]::IsNullOrWhiteSpace($Candidate)) { return }
        $trimmed = $Candidate.Trim()
        if ($roSet.Contains($trimmed)) { return }
        if ($RequireInCpApproved -and -not $cpSubSet.Contains($trimmed)) { return }
        if ($writeTargetSet.Add($trimmed)) {
            $writeTargetList.Add($trimmed)
        }
    }
    if ($resolvedCfg.Contains('targetSubscriptionId')) {
        $tSub = [string]$resolvedCfg['targetSubscriptionId']
        if ($roSet.Contains($tSub)) {
            throw "Checkpoint targetSubscriptionId '$tSub' is in readOnlyPlatformSubscriptions; refusing teardown."
        }
        & $addWriteSub $tSub
    }
    foreach ($st in $stages) {
        if ($null -ne $st -and $st.Contains('subscriptionId')) {
            $stSub = [string]$st['subscriptionId']
            if ($roSet.Contains($stSub)) {
                throw "Checkpoint stage '$($st['stage'])' targets read-only subscription '$stSub'; refusing teardown."
            }
            & $addWriteSub $stSub
        }
    }
    if ($resolvedCfg.Contains('monitoringSubscriptionId')) {
        & $addWriteSub ([string]$resolvedCfg['monitoringSubscriptionId']) -RequireInCpApproved
    }
    if ($resolvedCfg.Contains('privateDnsZonesSubscriptionId')) {
        & $addWriteSub ([string]$resolvedCfg['privateDnsZonesSubscriptionId']) -RequireInCpApproved
    }
    if ($resolvedCfg.Contains('existingSubnetResourceId') -and [string]$resolvedCfg['existingSubnetResourceId'] -match '\A/subscriptions/([^/]+)/') {
        $probeSubCandidate = $Matches[1]
        if ($probeOrphans.Count -gt 0 -and $roSet.Contains($probeSubCandidate)) {
            throw "Probe orphan subscription '$probeSubCandidate' is in readOnlyPlatformSubscriptions; refusing probe teardown."
        }
        & $addWriteSub $probeSubCandidate -RequireInCpApproved
    }
    foreach ($poId in $probeOrphans) {
        if ($poId -match '\A/subscriptions/([^/]+)/') {
            $poSub = $Matches[1]
            if ($roSet.Contains($poSub)) {
                throw "Probe orphan subscription '$poSub' is in readOnlyPlatformSubscriptions; refusing teardown."
            }
            & $addWriteSub $poSub -RequireInCpApproved
        }
    }
    if ($writeTargetList.Count -eq 0) {
        foreach ($cs in $cpSubs) { & $addWriteSub ([string]$cs) }
    }
    $writeTargetSubs = @($writeTargetList.ToArray())

    if ($Unattended) {
        if ([string]::IsNullOrWhiteSpace($TenantId) -or $ApprovedSubscriptions.Count -eq 0) {
            throw '-Teardown -Unattended requires explicit -TenantId and -ApprovedSubscriptions.'
        }
        if ($TenantId -ine $cpTenant) {
            throw "TenantId '$TenantId' does not match checkpoint '$cpTenant'."
        }
        foreach ($s in $writeTargetSubs) {
            if (-not ($ApprovedSubscriptions | Where-Object { $_ -ieq $s })) {
                throw "Checkpoint write-target subscription '$s' missing from -ApprovedSubscriptions."
            }
        }
    }

    $effSubs = $writeTargetSubs

    if (-not $Execute) {
        $plan = [System.Collections.Generic.List[string]]::new()
        $plan.Add('Step 7 DRY-RUN (pass -Execute -DiscardLastCopy to mutate):')
        if ($probeOrphans.Count -gt 0) {
            $plan.Add("  7.0 Remove $($probeOrphans.Count) verified probeOrphans[] resource(s) (Schedule -> VM -> NIC -> OS disk; brownfield RG untouched)")
        }
        if ($stages.Count -gt 0) {
            $plan.Add('  7.1 Remove harness-created locks and verified policy assignments/definitions')
            $plan.Add('  7.2 Pause Automated host-pool controllers (sessionHostManagement, sessionHostConfiguration, scalingPlan)')
            $plan.Add('  7.3 Unregister/stop Recovery Services & Backup Vault protection BEFORE VM/storage deletion')
            $plan.Add('  7.4 Remove app groups, host pool (-Force), session host VMs/disks/NICs (incl. KeepOne), and helper VMs')
            $plan.Add('  7.5 Active delete + polling + -Location purge for Key Vaults & Managed HSMs (Invoke-AzRestMethod fallback), plus permanent -ForceDelete for lab-owned Log Analytics workspaces')
            $plan.Add('  7.6 Delete ANF volumes -> pools -> account, Private DNS VNet links, cross-RG PEs/peerings/SALs')
            $plan.Add('  7.7 Remove verified role assignments, check custom role definitions, delete deployment-op-verified lab RGs')
        }
        return [pscustomobject]@{
            ExitCode   = 0
            DryRun     = $true
            Plan       = @($plan.ToArray())
            Checkpoint = $cpData
        }
    }

    # Hard safety gates for -Execute
    if (-not $DiscardLastCopy) {
        throw 'Teardown -Execute requires explicit -DiscardLastCopy acknowledgment.'
    }
    if (-not $isProbeOnlyCp -and $cpData['isLab'] -ne $true) {
        throw 'Teardown -Execute refuses non-lab deployments (isLab != true).'
    }

    $ctxBySub = @{}
    foreach ($subId in $effSubs) {
        $ctx = if ($null -ne $PinContextFn) {
            & $PinContextFn $subId $cpTenant $cloud
        }
        else {
            Initialize-DeployAzContext -LabRunId $labRunId -SubscriptionId $subId -TenantId $cpTenant -Cloud $cloud
        }
        if (-not $isProbeOnlyCp) {
            $labCheck = Test-IsLabSubscription -SubscriptionId $subId -PinnedContext $ctx -LabSubscriptionsPath $LabSubscriptionsPath -Unattended:$Unattended
            if (-not $labCheck.Verified) {
                throw "Teardown -Execute aborted: out-of-band lab marker unverified for subscription '$subId'."
            }
        }
        $ctxBySub[$subId] = $ctx
    }

    if ($isProbeOnlyCp) {
        $probeTd = Remove-ProbeOrphansFromCheckpoint -CheckpointData $cpData -CheckpointPath $CheckpointPath -OutputPath $cpDir `
            -ContextBySub $ctxBySub -ApprovedSubscriptions $effSubs -HmacKeyDirectory $HmacKeyDirectory -SleepFn $SleepFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        $probeExit = if ($probeTd.Blocked.Count -gt 0 -or $probeTd.Remaining.Count -gt 0) { 2 } else { 0 }
        return [pscustomobject]@{
            ExitCode            = $probeExit
            DryRun              = $false
            BlockedResources    = @($probeTd.Blocked)
            UnexpectedResiduals = @($probeTd.Remaining)
            Checkpoint          = $cpData
        }
    }

    if ($probeOrphans.Count -gt 0) {
        $preProbeTd = Remove-ProbeOrphansFromCheckpoint -CheckpointData $cpData -CheckpointPath $CheckpointPath -OutputPath $cpDir `
            -ContextBySub $ctxBySub -ApprovedSubscriptions $effSubs -HmacKeyDirectory $HmacKeyDirectory -SleepFn $SleepFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if ($preProbeTd.Blocked.Count -gt 0) {
            foreach ($pb in $preProbeTd.Blocked) {
                $cpData['blockedResources'] = @(@($cpData['blockedResources']) + $pb)
            }
        }
    }

    # Deployment-op-proven ownership (never tag-only fallback!)
    $verifiedRgs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $verifiedRes = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $verifiedRaIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($stages.Count -eq 0) {
        throw 'Teardown -Execute aborted: checkpoint records zero deployment stages for ownership proof.'
    }

    $minStartUtc = $null
    if ($cpData.Contains('startedAtUtc') -and -not [string]::IsNullOrWhiteSpace([string]$cpData['startedAtUtc'])) {
        $stTs = Test-IsoUtcTimestamp -Value ([string]$cpData['startedAtUtc'])
        if ($stTs.Valid) { $minStartUtc = $stTs.ParsedUtc }
    }

    foreach ($st in $stages) {
        $subId = [string]$st['subscriptionId']
        $depName = [string]$st['deploymentName']
        $ctx = $ctxBySub[$subId]
        $depId = "/subscriptions/$subId/providers/Microsoft.Resources/deployments/$depName"
        try {
            $disc = Get-RecursiveDeploymentResources -DeploymentResourceId $depId -PinnedContext $ctx -MinimumOperationTimestampUtc $minStartUtc
        }
        catch {
            throw "Teardown -Execute failed closed: unable to verify live deployment operation history for '$depName' ($($_.Exception.Message))."
        }
        foreach ($rg in $disc.CreatedResourceGroups) { [void]$verifiedRgs.Add($rg) }
        foreach ($r in $disc.TaggedOwnedResources) { [void]$verifiedRes.Add($r) }
        foreach ($ra in $disc.RoleAssignmentIds) { [void]$verifiedRaIds.Add($ra) }
    }

    # Exclude referenced-not-owned Step 1 RGs/VNets
    foreach ($refId in @([string]$resolvedCfg['existingVnetResourceId'], [string]$resolvedCfg['existingSubnetResourceId'], [string]$resolvedCfg['existingLogAnalyticsWorkspaceResourceId'])) {
        if ($refId -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+)') {
            [void]$verifiedRgs.Remove($Matches[1])
        }
    }

    # Enumerate live resources in each verified lab RG and guard against non-owned resources
    $knownOwnedIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $verifiedRes) { [void]$knownOwnedIds.Add([string]$r) }
    foreach ($r in @($cpData['taggedOwnedResources'])) { [void]$knownOwnedIds.Add([string]$r) }
    foreach ($kv in @($cpData['keyVaults'])) { if ($kv['resourceId']) { [void]$knownOwnedIds.Add([string]$kv['resourceId']) } }
    foreach ($hm in @($cpData['managedHsms'])) { if ($hm['resourceId']) { [void]$knownOwnedIds.Add([string]$hm['resourceId']) } }

    $ownedProviderPrefixes = [System.Collections.Generic.List[string]]::new()
    foreach ($ownedId in $knownOwnedIds) {
        if ($ownedId -match '(?i)/providers/') {
            $ownedProviderPrefixes.Add($ownedId)
        }
    }

    foreach ($rgId in $verifiedRgs) {
        if ($rgId -match '\A/subscriptions/[^/]+/resourceGroups/([^/]+)\z') {
            $rgName = $Matches[1]
            $ctx = & {
                param($id)
                if ($id -match '\A/subscriptions/([^/]+)') { foreach ($k in $ctxBySub.Keys) { if ($k -ieq $Matches[1]) { return $ctxBySub[$k] } } }
            } $rgId
            $liveResources = @(Get-AzResource -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction SilentlyContinue)
            if (-not $Unattended) {
                Write-Host "Verified lab RG '$rgName': $($liveResources.Count) live resource(s)."
            }
            $nonOwned = [System.Collections.Generic.List[string]]::new()
            foreach ($lr in $liveResources) {
                $lrId = if ($lr.PSObject.Properties['ResourceId']) { [string]$lr.ResourceId } elseif ($lr.PSObject.Properties['Id']) { [string]$lr.Id } else { '' }
                if ([string]::IsNullOrWhiteSpace($lrId)) { continue }
                $hasLabTag = $false
                if ($lr.PSObject.Properties['Tags'] -and $null -ne $lr.Tags) {
                    if ($lr.Tags -is [System.Collections.Generic.IDictionary[string, string]]) {
                        [string]$tagVal = $null
                        if ($lr.Tags.TryGetValue('avdops-lab-run', [ref]$tagVal)) {
                            $hasLabTag = ($tagVal -ceq $labRunId)
                        }
                    }
                    elseif ($lr.Tags -is [System.Collections.IDictionary] -and $lr.Tags.Contains('avdops-lab-run')) {
                        $hasLabTag = ([string]$lr.Tags['avdops-lab-run'] -ceq $labRunId)
                    }
                }
                $managedBy = if ($lr.PSObject.Properties['ManagedBy'] -and $null -ne $lr.ManagedBy) { [string]$lr.ManagedBy } else { '' }
                $isManagedByOwned = (-not [string]::IsNullOrWhiteSpace($managedBy) -and $knownOwnedIds.Contains($managedBy))
                $isChildOfOwned = $false
                foreach ($parentId in $ownedProviderPrefixes) {
                    if ($lrId.StartsWith($parentId + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
                        $isChildOfOwned = $true
                        break
                    }
                }
                if (-not $knownOwnedIds.Contains($lrId) -and -not $hasLabTag -and -not $isManagedByOwned -and -not $isChildOfOwned) {
                    $nonOwned.Add($lrId)
                }
            }
            if ($nonOwned.Count -gt 0) {
                if ($Unattended) {
                    throw "Teardown -Execute refused in -Unattended: RG '$rgName' contains $($nonOwned.Count) live resource(s) not attributable to labRunId '$labRunId' ($($nonOwned[0]))."
                }
                $ackNonOwned = Read-Host "RG '$rgName' contains $($nonOwned.Count) resource(s) not in deployment ops. Type YES to continue"
                if ($ackNonOwned -cne 'YES') {
                    throw "Teardown aborted by operator due to non-owned resources in '$rgName'."
                }
            }
        }
    }

    $blockedRes = [System.Collections.Generic.List[object]]::new()
    $blockedRgs = [System.Collections.Generic.List[object]]::new()
    $completedSteps = [System.Collections.Generic.List[string]]::new()
    foreach ($s in @($cpData['completedTeardownSteps'])) { $completedSteps.Add([string]$s) }

    $saveStep = {
        param([string]$StepCode)
        if (-not $completedSteps.Contains($StepCode)) { $completedSteps.Add($StepCode) }
        $cpData['completedTeardownSteps'] = @($completedSteps.ToArray())
        $cpData['blockedResources'] = @($blockedRes.ToArray())
        $cpData['blockedResourceGroups'] = @($blockedRgs.ToArray())
        Save-DeployCheckpoint -CheckpointPath $CheckpointPath -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory
    }

    $addBlocked = {
        param([string]$Id, [string]$Reason, [string]$PurgeUtc)
        $rec = [ordered]@{ resourceId = $Id; reason = (Strip-ControlAndAnsi -Text $Reason).Substring(0, [Math]::Min(240, $Reason.Length)) }
        if (-not [string]::IsNullOrWhiteSpace($PurgeUtc)) { $rec['scheduledPurgeDateUtc'] = $PurgeUtc }
        $blockedRes.Add($rec)
        if ($Id -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+)') {
            $rgId = $Matches[1]
            if (-not ($blockedRgs | Where-Object { $_['resourceId'] -ieq $rgId })) {
                $blockedRgs.Add([ordered]@{ resourceId = $rgId; reason = $rec['reason'] })
            }
        }
    }

    $getCtxForId = {
        param([string]$ResId)
        if ($ResId -match '\A/subscriptions/([^/]+)') {
            $s = $Matches[1]
            foreach ($k in $ctxBySub.Keys) { if ($k -ieq $s) { return $ctxBySub[$k] } }
        }
        throw "Resource '$ResId' subscription is outside approvedSubscriptions."
    }

    # Step 7.1: Harness-created locks only + verified policy assignments/definitions
    $createdLockSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($lockId in @($cpData['locksCreated'])) {
        [void]$createdLockSet.Add([string]$lockId)
        $ctx = & $getCtxForId $lockId
        Remove-AzResourceLock -LockId $lockId -Force -DefaultProfile $ctx -ErrorAction SilentlyContinue | Out-Null
    }
    foreach ($rgId in $verifiedRgs) {
        if ($rgId -match '\A/subscriptions/[^/]+/resourceGroups/([^/]+)\z') {
            $lockRgName = $Matches[1]
            $ctx = & $getCtxForId $rgId
            $liveLocks = @(Get-AzResourceLock -ResourceGroupName $lockRgName -DefaultProfile $ctx -ErrorAction SilentlyContinue)
            foreach ($lk in $liveLocks) {
                if ($lk.LockId -and -not $createdLockSet.Contains([string]$lk.LockId)) {
                    & $addBlocked $lk.LockId 'Non-harness resource lock requires manual operator review.' ''
                }
            }
        }
    }
    foreach ($paId in @($cpData['policyAssignmentIds'])) {
        $ctx = & $getCtxForId $paId
        try {
            Remove-AzPolicyAssignment -Id $paId -DefaultProfile $ctx -ErrorAction Stop | Out-Null
        }
        catch {
            if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|PolicyAssignmentNotFound|could not be found|404') {
                & $addBlocked $paId "Policy assignment delete failed: $($_.Exception.Message)" ''
            }
        }
    }
    foreach ($pdId in @($cpData['policyDefinitionIds'])) {
        $ctx = & $getCtxForId $pdId
        Remove-AzPolicyDefinition -Id $pdId -Force -DefaultProfile $ctx -ErrorAction SilentlyContinue | Out-Null
    }
    & $saveStep '7.1'

    # Step 7.2: Pause Automated host-pool controllers
    $outputs = if ($cpData.Contains('outputs') -and $cpData['outputs'] -is [System.Collections.IDictionary]) { $cpData['outputs'] } else { @{} }
    foreach ($ctrlKey in @('sessionHostManagementResourceId', 'sessionHostConfigurationResourceId')) {
        $ctrlId = [string]$outputs[$ctrlKey]
        if (-not [string]::IsNullOrWhiteSpace($ctrlId)) {
            $ctx = & $getCtxForId $ctrlId
            try {
                $ctrlResp = Invoke-AzRestMethod -Method DELETE -Path ($ctrlId + '?api-version=2024-04-03') -DefaultProfile $ctx -ErrorAction Stop
                if ($null -eq $ctrlResp -or ($ctrlResp.StatusCode -ge 400 -and $ctrlResp.StatusCode -ne 404)) {
                    $sc = if ($null -eq $ctrlResp) { 'null' } else { [string]$ctrlResp.StatusCode }
                    throw "ARM DELETE returned HTTP $sc"
                }
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $ctrlId "Host pool controller delete failed: $($_.Exception.Message)" ''
                }
            }
        }
    }
    $spId = [string]$outputs['scalingPlanResourceId']
    if (-not [string]::IsNullOrWhiteSpace($spId) -and $spId -match '/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/scalingPlans/([^/]+)\z') {
        $spRgName = $Matches[1]
        $spName = $Matches[2]
        $ctx = & $getCtxForId $spId
        try {
            Remove-AzWvdScalingPlan -ResourceGroupName $spRgName -Name $spName -DefaultProfile $ctx -ErrorAction Stop | Out-Null
        }
        catch {
            if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                & $addBlocked $spId "Scaling plan delete failed: $($_.Exception.Message)" ''
            }
        }
    }
    & $saveStep '7.2'

    # Step 7.3: Unregister/stop Recovery Services & Backup Vault items BEFORE deleting VMs/storage
    $backupProtectedRgIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($rgId in $verifiedRgs) {
        if ($rgId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)\z') {
            $rgName = $Matches[2]
            $ctx = & $getCtxForId $rgId
            $rsvs = @(Get-AzRecoveryServicesVault -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction SilentlyContinue)
            foreach ($rsv in $rsvs) {
                try {
                    $vmContainers = @(Get-AzRecoveryServicesBackupContainer -ContainerType 'AzureVM' -Status 'Registered' -VaultId $rsv.ID -DefaultProfile $ctx -ErrorAction SilentlyContinue)
                    foreach ($vc in $vmContainers) {
                        $vmItems = @(Get-AzRecoveryServicesBackupItem -WorkloadType 'AzureVM' -Container $vc -VaultId $rsv.ID -DefaultProfile $ctx -ErrorAction SilentlyContinue)
                        foreach ($item in $vmItems) {
                            Disable-AzRecoveryServicesBackupProtection -Item $item -VaultId $rsv.ID -RemoveRecoveryPoints -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                        }
                    }
                    $fsContainers = @(Get-AzRecoveryServicesBackupContainer -ContainerType 'AzureStorage' -Status 'Registered' -VaultId $rsv.ID -DefaultProfile $ctx -ErrorAction SilentlyContinue)
                    foreach ($fc in $fsContainers) {
                        $fsItems = @(Get-AzRecoveryServicesBackupItem -WorkloadType 'AzureFiles' -Container $fc -VaultId $rsv.ID -DefaultProfile $ctx -ErrorAction SilentlyContinue)
                        foreach ($item in $fsItems) {
                            Disable-AzRecoveryServicesBackupProtection -Item $item -VaultId $rsv.ID -RemoveRecoveryPoints -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                        }
                    }
                }
                catch {
                    & $addBlocked $rsv.ID "Backup unregister blocked (AlwaysOn/MUA): $($_.Exception.Message)" ''
                    [void]$backupProtectedRgIds.Add($rgId)
                }
            }
            $bvs = @(Get-AzDataProtectionBackupVault -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction SilentlyContinue)
            foreach ($bv in $bvs) {
                try {
                    Remove-AzDataProtectionBackupVault -ResourceGroupName $rgName -VaultName $bv.Name -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                catch {
                    & $addBlocked $bv.Id "Backup Vault deletion blocked: $($_.Exception.Message)" ''
                    [void]$backupProtectedRgIds.Add($rgId)
                }
            }
        }
    }
    & $saveStep '7.3'

    # Step 7.4: App groups -> host pool -> session host VMs/disks/NICs (incl. KeepOne) -> helper VMs
    $hpId = [string]$outputs['hostPoolResourceId']
    if (-not [string]::IsNullOrWhiteSpace($hpId) -and $hpId -match '\A(/subscriptions/[^/]+/resourceGroups/([^/]+))/providers/Microsoft\.DesktopVirtualization/hostPools/([^/]+)\z') {
        $hpRgId = $Matches[1]
        $hpRgName = $Matches[2]
        $hpName = $Matches[3]
        if (-not $backupProtectedRgIds.Contains($hpRgId)) {
            $ctx = & $getCtxForId $hpId
            foreach ($agId in @($verifiedRes | Where-Object { $_ -match '/providers/Microsoft\.DesktopVirtualization/applicationGroups/' })) {
                if ($agId -match '/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/applicationGroups/([^/]+)\z') {
                    try {
                        Remove-AzWvdApplicationGroup -ResourceGroupName $Matches[1] -Name $Matches[2] -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                            & $addBlocked $agId "Application group delete failed: $($_.Exception.Message)" ''
                        }
                    }
                }
            }
            try {
                Remove-AzWvdHostPool -ResourceGroupName $hpRgName -Name $hpName -Force:$true -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $hpId "Host pool delete failed: $($_.Exception.Message)" ''
                }
            }
        }
    }
    foreach ($rgId in $verifiedRgs) {
        if ($backupProtectedRgIds.Contains($rgId)) { continue }
        if ($rgId -match '\A/subscriptions/[^/]+/resourceGroups/([^/]+)\z') {
            $rgName = $Matches[1]
            $ctx = & $getCtxForId $rgId
            $vms = @()
            try {
                $vms = @(Get-AzVM -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $rgId "VM enumeration failed: $($_.Exception.Message)" ''
                }
            }
            foreach ($vm in $vms) {
                $vmId = if ($vm.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$vm.Id)) { [string]$vm.Id } else { "$rgId/providers/Microsoft.Compute/virtualMachines/$($vm.Name)" }
                try {
                    Remove-AzVM -ResourceGroupName $rgName -Name $vm.Name -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addBlocked $vmId "VM delete failed: $($_.Exception.Message)" ''
                    }
                }
            }
            $nics = @()
            try {
                $nics = @(Get-AzNetworkInterface -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $rgId "NIC enumeration failed: $($_.Exception.Message)" ''
                }
            }
            foreach ($nic in $nics) {
                $nicId = if ($nic.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$nic.Id)) { [string]$nic.Id } else { "$rgId/providers/Microsoft.Network/networkInterfaces/$($nic.Name)" }
                try {
                    Remove-AzNetworkInterface -ResourceGroupName $rgName -Name $nic.Name -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addBlocked $nicId "NIC delete failed: $($_.Exception.Message)" ''
                    }
                }
            }
            $disks = @()
            try {
                $disks = @(Get-AzDisk -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $rgId "Disk enumeration failed: $($_.Exception.Message)" ''
                }
            }
            foreach ($d in $disks) {
                $diskId = if ($d.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$d.Id)) { [string]$d.Id } else { "$rgId/providers/Microsoft.Compute/disks/$($d.Name)" }
                try {
                    Remove-AzDisk -ResourceGroupName $rgName -Name $d.Name -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addBlocked $diskId "Disk delete failed: $($_.Exception.Message)" ''
                    }
                }
            }
        }
    }
    & $saveStep '7.4'

    # Step 7.5: Active delete + polling + -Location scoped purge for Key Vaults & Managed HSMs
    foreach ($kv in @($cpData['keyVaults'])) {
        $kvId = [string]$kv['resourceId']
        $kvName = [string]$kv['name']
        $kvLoc = [string]$kv['location']
        $rgName = if ($kvId -match '/resourceGroups/([^/]+)/') { $Matches[1] } else { '' }
        $ctx = & $getCtxForId $kvId
        try {
            try {
                Remove-AzKeyVault -VaultName $kvName -ResourceGroupName $rgName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|VaultNotFound|could not be found') {
                    throw
                }
            }
            $soft = Get-AzKeyVault -VaultName $kvName -Location $kvLoc -InRemovedState -DefaultProfile $ctx -ErrorAction SilentlyContinue
            if ($null -ne $soft) {
                Remove-AzKeyVault -VaultName $kvName -Location $kvLoc -InRemovedState -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
        }
        catch {
            & $addBlocked $kvId "Key Vault delete/purge blocked: $($_.Exception.Message)" ''
        }
    }
    foreach ($hsm in @($cpData['managedHsms'])) {
        $hsmId = [string]$hsm['resourceId']
        $hsmName = [string]$hsm['name']
        $hsmLoc = [string]$hsm['location']
        $hsmSub = [string]$hsm['subscriptionId']
        $rgName = if ($hsmId -match '/resourceGroups/([^/]+)/') { $Matches[1] } else { '' }
        $ctx = & $getCtxForId $hsmId
        try {
            try {
                Remove-AzKeyVaultManagedHsm -Name $hsmName -ResourceGroupName $rgName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|could not be found') {
                    throw
                }
            }
            $hsmCmd = Get-Command -Name 'Remove-AzKeyVaultManagedHsm' -ErrorAction SilentlyContinue
            if ($null -ne $hsmCmd -and $hsmCmd.Parameters.ContainsKey('InRemovedState')) {
                $softHsm = Get-AzKeyVaultManagedHsm -Name $hsmName -Location $hsmLoc -InRemovedState -DefaultProfile $ctx -ErrorAction SilentlyContinue
                if ($null -ne $softHsm) {
                    Remove-AzKeyVaultManagedHsm -Name $hsmName -Location $hsmLoc -InRemovedState -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
            }
            else {
                $purgeResp = Invoke-AzRestMethod -Method POST -Path "/subscriptions/$hsmSub/providers/Microsoft.KeyVault/locations/$hsmLoc/deletedManagedHSMs/$hsmName/purge?api-version=2023-07-01" -DefaultProfile $ctx -ErrorAction Stop
                if ($null -eq $purgeResp -or ($purgeResp.StatusCode -ge 400 -and $purgeResp.StatusCode -ne 404)) {
                    $sc = if ($null -eq $purgeResp) { 'null' } else { [string]$purgeResp.StatusCode }
                    throw "ARM purge returned HTTP $sc"
                }
            }
        }
        catch {
            $schedPurge = [DateTimeOffset]::UtcNow.AddDays(90).ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
            & $addBlocked $hsmId "Managed HSM purge blocked (purge protection): $($_.Exception.Message)" $schedPurge
        }
    }
    if ($resolvedCfg['isLab'] -eq $true) {
        $ownedLaIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $reusedLaId = [string]$resolvedCfg['existingLogAnalyticsWorkspaceResourceId']
        foreach ($cand in @($verifiedRes)) {
            $cStr = [string]$cand
            if ($cStr -match '/providers/Microsoft\.OperationalInsights/workspaces/[^/]+\z') {
                [void]$ownedLaIds.Add($cStr)
            }
        }
        if ($cpData.Contains('outputs') -and $null -ne $cpData['outputs'] -and $cpData['outputs'].Contains('logAnalyticsWorkspaceResourceId')) {
            $outLaId = [string]$cpData['outputs']['logAnalyticsWorkspaceResourceId']
            if ($outLaId -match '/providers/Microsoft\.OperationalInsights/workspaces/[^/]+\z') {
                [void]$ownedLaIds.Add($outLaId)
            }
        }
        foreach ($laId in $ownedLaIds) {
            if (-not [string]::IsNullOrWhiteSpace($reusedLaId) -and $laId -ieq $reusedLaId) { continue }
            $laRgId = if ($laId -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+)/providers/') { $Matches[1] } else { '' }
            if ($laRgId -and $backupProtectedRgIds.Contains($laRgId)) { continue }
            try {
                $parsedLa = Test-ArmResourceIdSemantic -ResourceId $laId -ExpectedProviderAndType 'Microsoft.OperationalInsights/workspaces' -ApprovedSubscriptions @($effSubs) -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                $ctx = & $getCtxForId $laId
                $laDelCmd = Get-Command -Name 'Remove-AzOperationalInsightsWorkspace' -ErrorAction SilentlyContinue
                if ($null -ne $laDelCmd -and $laDelCmd.Parameters.ContainsKey('ForceDelete')) {
                    Remove-AzOperationalInsightsWorkspace -ResourceGroupName $parsedLa.ResourceGroupName -Name $parsedLa.ResourceName -ForceDelete -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                else {
                    $laDelResp = Invoke-AzRestMethod -Method DELETE -Path "${laId}?api-version=2023-09-01&force=true" -DefaultProfile $ctx -ErrorAction Stop
                    if ($null -eq $laDelResp -or ($laDelResp.StatusCode -ge 400 -and $laDelResp.StatusCode -ne 404)) {
                        $sc = if ($null -eq $laDelResp) { 'null' } else { [string]$laDelResp.StatusCode }
                        throw "ARM permanent delete returned HTTP $sc"
                    }
                }
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|could not be found') {
                    & $addBlocked $laId "Log Analytics permanent delete blocked: $($_.Exception.Message)" ''
                }
            }
        }
    }
    & $saveStep '7.5'

    # Step 7.6: ANF volumes -> pools -> account, Private DNS VNet links, cross-RG PEs
    $handledNetResIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($rgId in $verifiedRgs) {
        if ($backupProtectedRgIds.Contains($rgId)) { continue }
        if ($rgId -match '\A/subscriptions/[^/]+/resourceGroups/([^/]+)\z') {
            $rgName = $Matches[1]
            $rgEsc = [regex]::Escape($rgName)
            $ctx = & $getCtxForId $rgId
            $anfAccounts = @()
            try {
                $anfAccounts = @(Get-AzNetAppFilesAccount -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $rgId "ANF account enumeration failed: $($_.Exception.Message)" ''
                }
            }
            foreach ($acc in $anfAccounts) {
                $accId = if ($acc.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$acc.Id)) { [string]$acc.Id } else { "$rgId/providers/Microsoft.NetApp/netAppAccounts/$($acc.Name)" }
                $pools = @()
                try {
                    $pools = @(Get-AzNetAppFilesPool -ResourceGroupName $rgName -AccountName $acc.Name -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addBlocked $accId "ANF pool enumeration failed: $($_.Exception.Message)" ''
                    }
                }
                foreach ($pool in $pools) {
                    $poolId = if ($pool.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$pool.Id)) { [string]$pool.Id } else { "$accId/capacityPools/$($pool.Name)" }
                    $vols = @()
                    try {
                        $vols = @(Get-AzNetAppFilesVolume -ResourceGroupName $rgName -AccountName $acc.Name -PoolName $pool.Name -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                            & $addBlocked $poolId "ANF volume enumeration failed: $($_.Exception.Message)" ''
                        }
                    }
                    foreach ($vol in $vols) {
                        $volId = if ($vol.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$vol.Id)) { [string]$vol.Id } else { "$poolId/volumes/$($vol.Name)" }
                        try {
                            Remove-AzNetAppFilesVolume -ResourceGroupName $rgName -AccountName $acc.Name -PoolName $pool.Name -Name $vol.Name -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                        }
                        catch {
                            if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                                & $addBlocked $volId "ANF volume delete failed: $($_.Exception.Message)" ''
                            }
                        }
                    }
                    try {
                        Remove-AzNetAppFilesPool -ResourceGroupName $rgName -AccountName $acc.Name -Name $pool.Name -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                            & $addBlocked $poolId "ANF pool delete failed: $($_.Exception.Message)" ''
                        }
                    }
                }
                try {
                    Remove-AzNetAppFilesAccount -ResourceGroupName $rgName -Name $acc.Name -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addBlocked $accId "ANF account delete failed: $($_.Exception.Message)" ''
                    }
                }
            }
            foreach ($peId in @($verifiedRes | Where-Object { $_ -match "/resourceGroups/$rgEsc/providers/Microsoft\.Network/privateEndpoints/" })) {
                [void]$handledNetResIds.Add($peId)
                $peName = ($peId -split '/')[-1]
                try {
                    Remove-AzPrivateEndpoint -ResourceGroupName $rgName -Name $peName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addBlocked $peId "Private endpoint delete failed: $($_.Exception.Message)" ''
                    }
                }
            }
            foreach ($lnkId in @($verifiedRes | Where-Object { $_ -match "/resourceGroups/$rgEsc/providers/Microsoft\.Network/privateDnsZones/([^/]+)/virtualNetworkLinks/([^/]+)\z" })) {
                [void]$handledNetResIds.Add($lnkId)
                if ($lnkId -match '/privateDnsZones/([^/]+)/virtualNetworkLinks/([^/]+)\z') {
                    try {
                        Remove-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $rgName -ZoneName $Matches[1] -Name $Matches[2] -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                            & $addBlocked $lnkId "Private DNS VNet link delete failed: $($_.Exception.Message)" ''
                        }
                    }
                }
            }
        }
    }
    foreach ($peId in @($verifiedRes | Where-Object { $_ -match '\A(/subscriptions/[^/]+/resourceGroups/([^/]+))/providers/Microsoft\.Network/privateEndpoints/([^/]+)\z' })) {
        if ($handledNetResIds.Contains($peId)) { continue }
        if ($peId -match '\A(/subscriptions/[^/]+/resourceGroups/([^/]+))/providers/Microsoft\.Network/privateEndpoints/([^/]+)\z') {
            if ($backupProtectedRgIds.Contains($Matches[1])) { continue }
            $ctx = & $getCtxForId $peId
            try {
                Remove-AzPrivateEndpoint -ResourceGroupName $Matches[2] -Name $Matches[3] -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $peId "Cross-RG private endpoint delete failed: $($_.Exception.Message)" ''
                }
            }
        }
    }
    foreach ($lnkId in @($verifiedRes | Where-Object { $_ -match '\A(/subscriptions/[^/]+/resourceGroups/([^/]+))/providers/Microsoft\.Network/privateDnsZones/([^/]+)/virtualNetworkLinks/([^/]+)\z' })) {
        if ($handledNetResIds.Contains($lnkId)) { continue }
        if ($lnkId -match '\A(/subscriptions/[^/]+/resourceGroups/([^/]+))/providers/Microsoft\.Network/privateDnsZones/([^/]+)/virtualNetworkLinks/([^/]+)\z') {
            if ($backupProtectedRgIds.Contains($Matches[1])) { continue }
            $ctx = & $getCtxForId $lnkId
            try {
                Remove-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $Matches[2] -ZoneName $Matches[3] -Name $Matches[4] -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
            catch {
                if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                    & $addBlocked $lnkId "Cross-RG Private DNS VNet link delete failed: $($_.Exception.Message)" ''
                }
            }
        }
    }
    & $saveStep '7.6'

    # Step 7.7: Remove verified role assignments by exact ARM ID, check custom role definitions, delete unblocked lab RGs (3 retries)
    foreach ($raId in @($cpData['roleAssignmentIds'])) {
        $ctx = & $getCtxForId $raId
        try {
            $raResp = Invoke-AzRestMethod -Method DELETE -Path "${raId}?api-version=2022-04-01" -DefaultProfile $ctx -ErrorAction Stop
            if ($null -eq $raResp -or ($raResp.StatusCode -ge 400 -and $raResp.StatusCode -ne 404)) {
                $sc = if ($null -eq $raResp) { 'null' } else { [string]$raResp.StatusCode }
                throw "ARM roleAssignment DELETE returned HTTP $sc"
            }
        }
        catch {
            if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                & $addBlocked $raId "Role assignment delete failed: $($_.Exception.Message)" ''
            }
        }
    }
    foreach ($rdId in @($cpData['roleDefinitionIds'])) {
        $ctx = & $getCtxForId $rdId
        try {
            $allAssigns = @(Get-AzRoleAssignment -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ -and $_.RoleDefinitionId -and $rdId.EndsWith($_.RoleDefinitionId, [System.StringComparison]::OrdinalIgnoreCase) })
            $foreign = @($allAssigns | Where-Object { -not (@($cpData['roleAssignmentIds']) -contains $_.RoleAssignmentId) })
            if ($foreign.Count -gt 0) {
                & $addBlocked $rdId 'Custom role definition still referenced by non-owned role assignments.' ''
            }
            else {
                Remove-AzRoleDefinition -Id ($rdId -split '/')[-1] -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
            }
        }
        catch {
            if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                & $addBlocked $rdId "Custom role definition check/delete failed: $($_.Exception.Message)" ''
            }
        }
    }

    $blockedRgSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($br in $blockedRgs) { [void]$blockedRgSet.Add([string]$br['resourceId']) }

    foreach ($rgId in $verifiedRgs) {
        if ($blockedRgSet.Contains($rgId)) { continue }
        if ($rgId -match '\A/subscriptions/[^/]+/resourceGroups/([^/]+)\z') {
            $rgName = $Matches[1]
            $ctx = & $getCtxForId $rgId
            for ($try = 1; $try -le 3; $try++) {
                try {
                    Remove-AzResourceGroup -Name $rgName -Force -DefaultProfile $ctx -ErrorAction Stop | Out-Null
                    break
                }
                catch {
                    if ($try -eq 3 -or $_.Exception.Message -notmatch 'RoleDefinitionHasAssignments') {
                        & $addBlocked $rgId "RG delete failed: $($_.Exception.Message)" ''
                        break
                    }
                    $backoffSec = [int]([math]::Pow(2, $try) * 5)
                    if ($null -ne $SleepFn) { & $SleepFn $backoffSec } else { Start-Sleep -Seconds $backoffSec }
                }
            }
        }
    }
    & $saveStep '7.7'

    # Expanded cross-subscription residual check (strictly scoped to approvedSubscriptions and run-owned resources)
    $unexpectedResiduals = [System.Collections.Generic.List[string]]::new()
    $unexpectedResidualSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $addUnexpected = {
        param([string]$ResVal)
        if (-not [string]::IsNullOrWhiteSpace($ResVal) -and $unexpectedResidualSet.Add($ResVal)) {
            $unexpectedResiduals.Add($ResVal)
        }
    }

    $blockedResIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($br in $blockedRes) {
        if ($br['resourceId']) { [void]$blockedResIds.Add([string]$br['resourceId']) }
    }
    $isBlockedOrChild = {
        param([string]$Id)
        if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
        if ($blockedResIds.Contains($Id)) { return $true }
        foreach ($bId in $blockedResIds) {
            if ($Id.StartsWith($bId + '/', [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        return $false
    }

    $reusedResIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($refKey in @('existingVnetResourceId', 'existingSubnetResourceId', 'existingLogAnalyticsWorkspaceResourceId')) {
        $refVal = [string]$resolvedCfg[$refKey]
        if (-not [string]::IsNullOrWhiteSpace($refVal)) { [void]$reusedResIds.Add($refVal) }
    }
    if ($cpData.Contains('ownershipManifest') -and $cpData['ownershipManifest'] -is [System.Collections.IDictionary]) {
        $om = $cpData['ownershipManifest']
        if ($om.Contains('labRunId') -and [string]$om['labRunId'] -ceq $labRunId -and $om.Contains('preExistingResourceIds')) {
            foreach ($preId in @($om['preExistingResourceIds'])) {
                $preStr = [string]$preId
                if (-not [string]::IsNullOrWhiteSpace($preStr)) { [void]$reusedResIds.Add($preStr) }
            }
        }
    }

    $runOwnedIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $verifiedRes) { if ($r -and -not $reusedResIds.Contains([string]$r)) { [void]$runOwnedIds.Add([string]$r) } }
    foreach ($r in @($cpData['taggedOwnedResources'])) { if ($r -and -not $reusedResIds.Contains([string]$r)) { [void]$runOwnedIds.Add([string]$r) } }
    foreach ($kv in @($cpData['keyVaults'])) { if ($kv['resourceId'] -and -not $reusedResIds.Contains([string]$kv['resourceId'])) { [void]$runOwnedIds.Add([string]$kv['resourceId']) } }
    foreach ($hm in @($cpData['managedHsms'])) { if ($hm['resourceId'] -and -not $reusedResIds.Contains([string]$hm['resourceId'])) { [void]$runOwnedIds.Add([string]$hm['resourceId']) } }
    foreach ($outK in @('hostPoolResourceId', 'workspaceResourceId', 'vnetResourceId', 'logAnalyticsWorkspaceResourceId', 'fslogixBackupVaultResourceId', 'scalingPlanResourceId', 'sessionHostConfigurationResourceId', 'sessionHostManagementResourceId')) {
        if ($outputs.Contains($outK) -and -not [string]::IsNullOrWhiteSpace([string]$outputs[$outK])) {
            $ov = [string]$outputs[$outK]
            if (-not $reusedResIds.Contains($ov)) { [void]$runOwnedIds.Add($ov) }
        }
    }
    if ($outputs.Contains('fslogixLocalProfileStorageAccountResourceIds') -and $null -ne $outputs['fslogixLocalProfileStorageAccountResourceIds']) {
        foreach ($saOut in @($outputs['fslogixLocalProfileStorageAccountResourceIds'])) {
            $saStr = [string]$saOut
            if (-not [string]::IsNullOrWhiteSpace($saStr) -and -not $reusedResIds.Contains($saStr)) { [void]$runOwnedIds.Add($saStr) }
        }
    }

    $runOwnedRaIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ra in @($cpData['roleAssignmentIds'])) { if (-not [string]::IsNullOrWhiteSpace([string]$ra)) { [void]$runOwnedRaIds.Add([string]$ra) } }
    foreach ($ra in $verifiedRaIds) { if (-not [string]::IsNullOrWhiteSpace([string]$ra)) { [void]$runOwnedRaIds.Add([string]$ra) } }

    $getTagValue = {
        param($Obj, [string]$Key)
        if ($null -eq $Obj -or -not $Obj.PSObject.Properties['Tags'] -or $null -eq $Obj.Tags) { return $null }
        if ($Obj.Tags -is [System.Collections.Generic.IDictionary[string, string]]) {
            [string]$tv = $null
            if ($Obj.Tags.TryGetValue($Key, [ref]$tv)) { return $tv }
        }
        elseif ($Obj.Tags -is [System.Collections.IDictionary] -and $Obj.Tags.Contains($Key)) {
            return [string]$Obj.Tags[$Key]
        }
        return $null
    }

    $isRunOwnedResource = {
        param([string]$ResId, $ResObj)
        if ([string]::IsNullOrWhiteSpace($ResId) -or $reusedResIds.Contains($ResId)) { return $false }
        $tagVal = & $getTagValue $ResObj 'avdops-lab-run'
        if ($null -ne $tagVal) {
            return ($tagVal -ceq $labRunId)
        }
        if ($runOwnedIds.Contains($ResId)) { return $true }
        if ($ResId -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+)/' -and $verifiedRgs.Contains($Matches[1])) {
            return $true
        }
        return $false
    }

    $expandedResidualTypes = @(
        'Microsoft.Network/privateEndpoints',
        'Microsoft.Network/bastionHosts',
        'Microsoft.Network/virtualNetworkGateways',
        'Microsoft.Network/ddosProtectionPlans',
        'Microsoft.Storage/storageAccounts',
        'Microsoft.KeyVault/vaults',
        'Microsoft.KeyVault/managedHSMs'
    )

    foreach ($subId in $effSubs) {
        $ctx = $ctxBySub[$subId]
        try {
            $remRgs = @(Get-AzResourceGroup -Tag @{ 'avdops-lab-run' = $labRunId } -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
            foreach ($rrg in $remRgs) {
                $rrgTag = & $getTagValue $rrg 'avdops-lab-run'
                if ($null -ne $rrgTag -and $rrgTag -cne $labRunId) { continue }
                if (-not $blockedRgSet.Contains($rrg.ResourceId)) {
                    & $addUnexpected $rrg.ResourceId
                }
            }
        }
        catch {
            & $addUnexpected "residual-query-failed:Get-AzResourceGroup:${subId}"
        }

        foreach ($rgId in $verifiedRgs) {
            if ($blockedRgSet.Contains($rgId) -or $rgId -notmatch "\A/subscriptions/$([regex]::Escape($subId))/resourceGroups/([^/]+)\z") { continue }
            $rgName = $Matches[1]
            foreach ($rgCheck in @(
                @{ Name = 'Get-AzDisk'; Fn = { Get-AzDisk -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzNetworkInterface'; Fn = { Get-AzNetworkInterface -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzPublicIpAddress'; Fn = { Get-AzPublicIpAddress -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzNatGateway'; Fn = { Get-AzNatGateway -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzNetAppFilesAccount'; Fn = { Get-AzNetAppFilesAccount -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzRecoveryServicesVault'; Fn = { Get-AzRecoveryServicesVault -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'ID' },
                @{ Name = 'Get-AzDataProtectionBackupVault'; Fn = { Get-AzDataProtectionBackupVault -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'Id' },
                @{ Name = 'Get-AzOperationalInsightsWorkspace'; Fn = { Get-AzOperationalInsightsWorkspace -ResourceGroupName $rgName -DefaultProfile $ctx -ErrorAction Stop }; Prop = 'ResourceId' }
            )) {
                try {
                    $items = @(& $rgCheck.Fn | Where-Object { $null -ne $_ })
                    foreach ($it in $items) {
                        $itId = if ($it.PSObject.Properties[$rgCheck.Prop]) { [string]$it.($rgCheck.Prop) } elseif ($it.PSObject.Properties['Id']) { [string]$it.Id } elseif ($it.PSObject.Properties['ResourceId']) { [string]$it.ResourceId } else { '' }
                        if (-not [string]::IsNullOrWhiteSpace($itId) -and -not (& $isBlockedOrChild $itId) -and -not $reusedResIds.Contains($itId)) {
                            & $addUnexpected $itId
                        }
                    }
                }
                catch {
                    if ($_.Exception.Message -notmatch 'NotFound|ResourceNotFound|ResourceGroupNotFound|could not be found') {
                        & $addUnexpected "residual-query-failed:$($rgCheck.Name):${rgName}"
                    }
                }
            }
        }

        foreach ($resType in $expandedResidualTypes) {
            $rtEsc = [regex]::Escape($resType)
            try {
                $foundRes = @(Get-AzResource -ResourceType $resType -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($fr in $foundRes) {
                    $frId = if ($fr.PSObject.Properties['ResourceId'] -and -not [string]::IsNullOrWhiteSpace([string]$fr.ResourceId)) { [string]$fr.ResourceId } elseif ($fr.PSObject.Properties['Id']) { [string]$fr.Id } else { '' }
                    if ([string]::IsNullOrWhiteSpace($frId)) { continue }
                    if ($frId -notmatch "\A/subscriptions/$([regex]::Escape($subId))/" -or $frId -notmatch "/providers/$rtEsc/[^/]+\z") { continue }
                    if (& $isBlockedOrChild $frId) { continue }
                    if (& $isRunOwnedResource $frId $fr) {
                        & $addUnexpected $frId
                    }
                }
            }
            catch {
                & $addUnexpected "residual-query-failed:Get-AzResource:${resType}:${subId}"
            }
        }

        # Subscription-scoped run-owned role assignments
        $subRaLeafSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $subRaFullSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($raId in $runOwnedRaIds) {
            if ($raId -match "\A/subscriptions/$([regex]::Escape($subId))(?:/.+)?/providers/Microsoft\.Authorization/roleAssignments/([^/]+)\z") {
                [void]$subRaFullSet.Add($raId)
                [void]$subRaLeafSet.Add($Matches[1])
            }
        }
        if ($subRaFullSet.Count -gt 0) {
            try {
                $liveRas = @(Get-AzRoleAssignment -Scope "/subscriptions/$subId" -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($lra in $liveRas) {
                    $lraId = if ($lra.PSObject.Properties['RoleAssignmentId'] -and -not [string]::IsNullOrWhiteSpace([string]$lra.RoleAssignmentId)) { [string]$lra.RoleAssignmentId } elseif ($lra.PSObject.Properties['Id']) { [string]$lra.Id } else { '' }
                    if ([string]::IsNullOrWhiteSpace($lraId)) { continue }
                    $matchedRa = $null
                    if ($lraId -match '\A/subscriptions/') {
                        if ($subRaFullSet.Contains($lraId)) { $matchedRa = $lraId }
                    }
                    elseif ($subRaLeafSet.Contains($lraId)) {
                        $matchedRa = @($subRaFullSet | Where-Object { $_ -match "/roleAssignments/$([regex]::Escape($lraId))\z" }) | Select-Object -First 1
                    }
                    if (-not [string]::IsNullOrWhiteSpace($matchedRa) -and -not (& $isBlockedOrChild $matchedRa)) {
                        & $addUnexpected $matchedRa
                    }
                }
            }
            catch {
                & $addUnexpected "residual-query-failed:Get-AzRoleAssignment:${subId}"
            }
        }

        try {
            $remKvs = @(Get-AzKeyVault -InRemovedState -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
            foreach ($rkv in $remKvs) {
                $kvName = [string]$rkv.VaultName
                if (-not [string]::IsNullOrWhiteSpace($kvName) -and
                    @($cpData['keyVaults'] | Where-Object { $_['name'] -ieq $kvName }).Count -gt 0 -and
                    -not ($blockedRes | Where-Object { $_['resourceId'] -match "/vaults/$([regex]::Escape($kvName))$" })) {
                    & $addUnexpected "soft-deleted-kv:$kvName"
                }
            }
        }
        catch {
            & $addUnexpected "residual-query-failed:Get-AzKeyVault:${subId}"
        }

        $hsmCmd = Get-Command -Name 'Get-AzKeyVaultManagedHsm' -ErrorAction SilentlyContinue
        if ($null -ne $hsmCmd -and $hsmCmd.Parameters.ContainsKey('InRemovedState')) {
            try {
                $remHsms = @(Get-AzKeyVaultManagedHsm -InRemovedState -DefaultProfile $ctx -ErrorAction Stop | Where-Object { $null -ne $_ })
                foreach ($rh in $remHsms) {
                    $rhName = [string]$rh.Name
                    if (-not [string]::IsNullOrWhiteSpace($rhName) -and
                        @($cpData['managedHsms'] | Where-Object { $_['name'] -ieq $rhName }).Count -gt 0 -and
                        -not ($blockedRes | Where-Object { $_['resourceId'] -match "/managedHSMs/$([regex]::Escape($rhName))$" })) {
                        & $addUnexpected "soft-deleted-hsm:$rhName"
                    }
                }
            }
            catch {
                & $addUnexpected "residual-query-failed:Get-AzKeyVaultManagedHsm:${subId}"
            }
        }
        else {
            $locsToCheck = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            if (-not [string]::IsNullOrWhiteSpace([string]$resolvedCfg['location'])) { [void]$locsToCheck.Add([string]$resolvedCfg['location']) }
            foreach ($hm in @($cpData['managedHsms'])) {
                if (-not [string]::IsNullOrWhiteSpace([string]$hm['location'])) { [void]$locsToCheck.Add([string]$hm['location']) }
            }
            foreach ($hLoc in $locsToCheck) {
                try {
                    $restRes = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$subId/providers/Microsoft.KeyVault/locations/$hLoc/deletedManagedHSMs?api-version=2023-07-01" -DefaultProfile $ctx -ErrorAction Stop
                    if ($null -eq $restRes -or $restRes.StatusCode -ne 200) {
                        $sc = if ($null -eq $restRes) { 'null' } else { [string]$restRes.StatusCode }
                        throw "ARM deletedManagedHSMs query returned HTTP $sc"
                    }
                    if (-not [string]::IsNullOrWhiteSpace($restRes.Content)) {
                        $parsedHsm = Read-DeployJsonSafe -RawText $restRes.Content
                        if ($parsedHsm -isnot [System.Collections.IDictionary]) {
                            throw 'Unexpected non-object JSON payload from deletedManagedHSMs.'
                        }
                        foreach ($item in @($parsedHsm['value'])) {
                            if ($null -eq $item) { continue }
                            $hName = [string]$item['name']
                            if (-not [string]::IsNullOrWhiteSpace($hName) -and
                                @($cpData['managedHsms'] | Where-Object { $_['name'] -ieq $hName }).Count -gt 0 -and
                                -not ($blockedRes | Where-Object { $_['resourceId'] -match "/managedHSMs/$([regex]::Escape($hName))$" })) {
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
    }

    $exitCode = 0
    if ($unexpectedResiduals.Count -gt 0) {
        $exitCode = 1
    }
    elseif ($blockedRes.Count -gt 0 -or $blockedRgs.Count -gt 0) {
        $exitCode = 2
    }

    return [pscustomobject]@{
        ExitCode            = $exitCode
        DryRun              = $false
        BlockedResources    = @($blockedRes.ToArray())
        UnexpectedResiduals = @($unexpectedResiduals.ToArray())
        Checkpoint          = $cpData
    }
}

#endregion

#region Step 6 Handoffs, Reports, Signal Handlers, and CLI Orchestrator

function ConvertTo-PublicRedactedObject {
    param(
        $Value,
        [System.Collections.IDictionary]$Config,
        [string[]]$VirtualMachineNames = @(),
        [string[]]$TenantDomains = @(),
        [string[]]$SubscriptionDisplayNames = @(),
        [string[]]$BareResourceGroupNames = @(),
        [string[]]$ExtraKnown = @(),
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    if ($Value -is [string]) {
        return (ConvertTo-PublicRedactedText -Text $Value -Config $Config -VirtualMachineNames $VirtualMachineNames `
            -TenantDomains $TenantDomains -SubscriptionDisplayNames $SubscriptionDisplayNames `
            -BareResourceGroupNames $BareResourceGroupNames -ExtraKnown $ExtraKnown -RepoRoot $RepoRoot -ContractRoot $ContractRoot).Text
    }
    if ($Value -is [System.Collections.IList]) {
        $arr = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) {
            $arr.Add((ConvertTo-PublicRedactedObject -Value $item -Config $Config -VirtualMachineNames $VirtualMachineNames `
                -TenantDomains $TenantDomains -SubscriptionDisplayNames $SubscriptionDisplayNames `
                -BareResourceGroupNames $BareResourceGroupNames -ExtraKnown $ExtraKnown -RepoRoot $RepoRoot -ContractRoot $ContractRoot))
        }
        return ,$arr.ToArray()
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $out = [ordered]@{}
        foreach ($k in $Value.Keys) {
            $out[$k] = ConvertTo-PublicRedactedObject -Value $Value[$k] -Config $Config -VirtualMachineNames $VirtualMachineNames `
                -TenantDomains $TenantDomains -SubscriptionDisplayNames $SubscriptionDisplayNames `
                -BareResourceGroupNames $BareResourceGroupNames -ExtraKnown $ExtraKnown -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        }
        return $out
    }
    return $Value
}

function Export-FederalAvdHandoff {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)]
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [string[]]$TenantDomains = @(),
        [string[]]$SubscriptionDisplayNames = @(),
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $handoffSchema = $bundle.HandoffSchema
    $deployedAt = $NowUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $isLab = [bool]$Config['isLab']
    $extEligible = if ($isLab) { [bool]$Config['externalAttachEligible'] } else { $false }
    $outputsSrc = if ($CheckpointData.Contains('outputs') -and $CheckpointData['outputs'] -is [System.Collections.IDictionary]) { $CheckpointData['outputs'] } else { @{} }

    $rawOutputs = [ordered]@{}
    foreach ($k in @('hostPoolResourceId', 'workspaceResourceId', 'hostResourceGroupId', 'vnetResourceId', 'logAnalyticsWorkspaceResourceId')) {
        if ($outputsSrc.Contains($k) -and -not [string]::IsNullOrWhiteSpace([string]$outputsSrc[$k])) {
            $rawOutputs[$k] = [string]$outputsSrc[$k]
        }
    }
    $rawOutputs['subnetResourceIds'] = [string[]]@(if ($outputsSrc.Contains('subnetResourceIds')) { @($outputsSrc['subnetResourceIds'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) })
    $rawOutputs['fslogixLocalProfileStorageAccountResourceIds'] = [string[]]@(if ($outputsSrc.Contains('fslogixLocalProfileStorageAccountResourceIds')) { @($outputsSrc['fslogixLocalProfileStorageAccountResourceIds'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) })
    $rawOutputs['createdResourceGroups'] = @($CheckpointData['createdResourceGroups'])
    $rawOutputs['subscriptionIds'] = @($Config['approvedSubscriptions'] | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $rawOutputs['roleAssignmentIds'] = @($CheckpointData['roleAssignmentIds'])
    $rawOutputs['policyAssignmentIds'] = @($CheckpointData['policyAssignmentIds'])
    $rawOutputs['policyDefinitionIds'] = @($CheckpointData['policyDefinitionIds'])
    $rawOutputs['labRunId'] = [string]$Config['labRunId']

    $writtenFiles = [ordered]@{}

    if (-not $AllowInRepo) {
        $localDoc = [ordered]@{
            schema                 = 'federalavd-handoff/v1'
            exportMode             = 'local-attach'
            federalAvdRef          = ([string]$Config['federalAvdRef']).ToLowerInvariant()
            path                   = [string]$Config['path']
            cloud                  = [string]$Config['cloud']
            identitySolution       = [string]$Config['identitySolution']
            isLab                  = $isLab
            deployedAtUtc          = $deployedAt
            teardownDeadlineUtc    = [string]$Config['teardownDeadlineUtc']
            externalAttachEligible = $extEligible
            automatedHostPool      = ([string]$Config['path'] -eq 'automated')
            outputs                = $rawOutputs
        }
        [void](Test-DeployJsonSchema -Data $localDoc -Schema $handoffSchema -ThrowOnError)
        $localJson = ($localDoc | ConvertTo-Json -Depth 12)
        $writtenFiles['localAttach'] = Write-AtomicHardenedFile -Path (Join-Path $OutputPath 'federalavd-handoff-local-attach.json') -Content $localJson -BaseDirectory $OutputPath
    }

    # Public-redacted export: value-only recursive redaction (never corrupting JSON keys) + final-byte gate
    $vmNames = if ($outputsSrc.Contains('virtualMachineNames')) { [string[]]@($outputsSrc['virtualMachineNames'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) } else { [string[]]@() }
    $bareRgs = @($CheckpointData['createdResourceGroups'] | ForEach-Object { ($_ -split '/')[-1] })
    $redOutputs = ConvertTo-PublicRedactedObject -Value $rawOutputs `
        -Config $Config -VirtualMachineNames $vmNames -TenantDomains $TenantDomains `
        -SubscriptionDisplayNames $SubscriptionDisplayNames -BareResourceGroupNames $bareRgs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $knownForGate = Build-KnownRedactionList -Config $Config -VirtualMachineNames $vmNames `
        -TenantDomains $TenantDomains -SubscriptionDisplayNames $SubscriptionDisplayNames -BareResourceGroupNames $bareRgs

    $pubDoc = [ordered]@{
        schema                 = 'federalavd-handoff/v1'
        exportMode             = 'public-redacted'
        federalAvdRef          = ([string]$Config['federalAvdRef']).ToLowerInvariant()
        path                   = [string]$Config['path']
        cloud                  = [string]$Config['cloud']
        identitySolution       = [string]$Config['identitySolution']
        isLab                  = $isLab
        deployedAtUtc          = $deployedAt
        teardownDeadlineUtc    = [string]$Config['teardownDeadlineUtc']
        externalAttachEligible = $extEligible
        automatedHostPool      = ([string]$Config['path'] -eq 'automated')
        outputs                = $redOutputs
    }
    [void](Test-DeployJsonSchema -Data $pubDoc -Schema $handoffSchema -ThrowOnError)
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false, $true)
    $leafValues = [System.Collections.Generic.List[string]]::new()
    $collectLeaves = $null
    $collectLeaves = {
        param($node)
        if ($node -is [string]) {
            $leafValues.Add($node)
        }
        elseif ($node -is [System.Collections.IList]) {
            foreach ($item in $node) { & $collectLeaves $item }
        }
        elseif ($node -is [System.Collections.IDictionary]) {
            foreach ($k in $node.Keys) { & $collectLeaves $node[$k] }
        }
    }
    & $collectLeaves $redOutputs
    $leafText = ($leafValues.ToArray() -join "`n")
    $leafBytes = $utf8NoBom.GetBytes($leafText)
    [void](Assert-PublicRedactedBytes -Bytes $leafBytes -KnownValues $knownForGate -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContextLabel 'federalavd-handoff-public-redacted.json#outputs')

    $handoffSchemaKeys = @(
        'schema', 'exportMode', 'federalAvdRef', 'path', 'cloud', 'identitySolution', 'isLab',
        'deployedAtUtc', 'teardownDeadlineUtc', 'externalAttachEligible', 'automatedHostPool',
        'outputs', 'hostPoolResourceId', 'workspaceResourceId', 'hostResourceGroupId',
        'vnetResourceId', 'logAnalyticsWorkspaceResourceId', 'subnetResourceIds',
        'fslogixLocalProfileStorageAccountResourceIds', 'createdResourceGroups', 'subscriptionIds',
        'roleAssignmentIds', 'policyAssignmentIds', 'policyDefinitionIds', 'labRunId'
    )
    $knownForRawBytes = @(
        $knownForGate | Where-Object {
            $cand = $_
            -not ($handoffSchemaKeys | Where-Object { $_.IndexOf($cand, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
        }
    )

    $pubJson = ($pubDoc | ConvertTo-Json -Depth 12)
    $pubBytes = $utf8NoBom.GetBytes($pubJson)
    [void](Assert-PublicRedactedBytes -Bytes $pubBytes -KnownValues $knownForRawBytes -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContextLabel 'federalavd-handoff-public-redacted.json')
    $writtenFiles['publicRedacted'] = Write-AtomicHardenedFile -Path (Join-Path $OutputPath 'federalavd-handoff-public-redacted.json') -Content $pubJson -BaseDirectory $OutputPath

    return $writtenFiles
}

function Write-DeploySummaryReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)]
        [string]$OutputPath,
        [Parameter(Mandatory)]
        [DateTimeOffset]$StartUtc,
        [DateTimeOffset]$EndUtc = [DateTimeOffset]::UtcNow,
        [int]$WarningCount = 0,
        [string]$GoBatchRef = 'none',
        [switch]$AllowInRepo,
        [string[]]$TenantDomains = @(),
        [string[]]$SubscriptionDisplayNames = @(),
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $elapsed = $EndUtc - $StartUtc
    $durationStr = $elapsed.ToString('c')
    $psVer = "$($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"
    $execHost = if (-not [string]::IsNullOrWhiteSpace($env:ACC_CLOUD) -or -not [string]::IsNullOrWhiteSpace($env:AZURE_HTTP_USER_AGENT)) { 'CloudShell' } else { 'Local' }
    $azCheck = Test-RequiredAzCommands
    $azSummary = if ($azCheck.ModuleVersions.Count -gt 0) {
        ($azCheck.ModuleVersions.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', '
    } else { 'mocked/unavailable' }
    $estDigest = [string]$CheckpointData['estimateDigest']
    $sha = ([string]$Config['federalAvdRef']).ToLowerInvariant()
    $startStr = $StartUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $endStr = $EndUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)

    $stagesList = @($CheckpointData['stages'])
    $stagesMd = if ($stagesList.Count -eq 0) {
        'No items found in scope.'
    } else {
        ($stagesList | ForEach-Object { "- **$($_['stage'])**: $($($_['status'])) ($($_['deploymentName']))" }) -join "`n"
    }

    $rgsList = @($CheckpointData['createdResourceGroups'])
    $rgsMd = if ($rgsList.Count -eq 0) { 'No items found in scope.' } else { ($rgsList | ForEach-Object { "- $_" }) -join "`n" }

    $footer = @(
        '## Provenance',
        '',
        "- **ScriptVersion / Commit SHA**: ``$sha``",
        "- **EstimateDigest**: ``$estDigest``",
        "- **GoBatchRef**: ``$GoBatchRef``",
        "- **StartUtc**: ``$startStr``",
        "- **EndUtc**: ``$endStr``",
        "- **Duration**: ``$durationStr``",
        "- **PowerShell**: ``$psVer``",
        "- **ExecutionHost**: ``$execHost``",
        "- **AzModules**: ``$azSummary``",
        "- **WarningCount**: $WarningCount",
        '',
        'Report Complete'
    ) -join "`n"

    $written = [ordered]@{}
    if (-not $AllowInRepo) {
        $internalBody = @(
            'INTERNAL -- contains tenant identifiers; share summary-public-redacted.md instead',
            '',
            '# FederalAVD Deployment Summary',
            '',
            "- **Path**: $($Config['path'])",
            "- **Cloud**: $($Config['cloud'])",
            "- **Location**: $($Config['location'])",
            "- **LabRunId**: $($Config['labRunId'])",
            "- **TotalCeilingUsd**: $($CheckpointData['writtenCostEstimate']['totalCeilingUsd']) USD",
            '',
            '## Stages',
            $stagesMd,
            '',
            '## Created Resource Groups',
            $rgsMd,
            '',
            $footer
        ) -join "`n"
        $internalMasked = Protect-DeploySecrets -InputText $internalBody -PreserveHexTokens @($estDigest, [string]$CheckpointData['resolvedConfigDigest'])
        $written['summary'] = Write-AtomicHardenedFile -Path (Join-Path $OutputPath 'summary.md') -Content $internalMasked -BaseDirectory $OutputPath
    }

    $outputsSrc = if ($CheckpointData.Contains('outputs') -and $CheckpointData['outputs'] -is [System.Collections.IDictionary]) { $CheckpointData['outputs'] } else { @{} }
    $vmNames = if ($outputsSrc.Contains('virtualMachineNames')) { [string[]]@($outputsSrc['virtualMachineNames'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) } else { [string[]]@() }
    $bareRgs = @($rgsList | ForEach-Object { ($_ -split '/')[-1] })

    $rawPublicDraft = @(
        '# FederalAVD Deployment Summary (Public Redacted)',
        '',
        "- **Path**: $($Config['path'])",
        "- **Cloud**: $($Config['cloud'])",
        "- **Location**: $($Config['location'])",
        "- **TotalCeilingUsd**: $($CheckpointData['writtenCostEstimate']['totalCeilingUsd']) USD",
        '',
        '## Stages',
        $stagesMd,
        '',
        '## Created Resource Groups',
        $rgsMd
    ) -join "`n"

    $redacted = ConvertTo-PublicRedactedText -Text $rawPublicDraft -Config $Config -VirtualMachineNames $vmNames `
        -TenantDomains $TenantDomains -SubscriptionDisplayNames $SubscriptionDisplayNames -BareResourceGroupNames $bareRgs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $redGoBatch = (ConvertTo-PublicRedactedText -Text $GoBatchRef -Config $Config -VirtualMachineNames $vmNames `
        -TenantDomains $TenantDomains -SubscriptionDisplayNames $SubscriptionDisplayNames -BareResourceGroupNames $bareRgs -RepoRoot $RepoRoot -ContractRoot $ContractRoot).Text
    $publicFooter = @(
        '## Provenance',
        '',
        "- **ScriptVersion / Commit SHA**: ``$sha``",
        "- **EstimateDigest**: ``$estDigest``",
        "- **GoBatchRef**: ``$redGoBatch``",
        "- **StartUtc**: ``$startStr``",
        "- **EndUtc**: ``$endStr``",
        "- **Duration**: ``$durationStr``",
        "- **PowerShell**: ``$psVer``",
        "- **ExecutionHost**: ``$execHost``",
        "- **AzModules**: ``$azSummary``",
        "- **WarningCount**: $WarningCount",
        '',
        'Report Complete'
    ) -join "`n"

    $publicFull = $redacted.Text + "`n`n" + $publicFooter
    $pubBytes = ([System.Text.UTF8Encoding]::new($false, $true)).GetBytes($publicFull)
    [void](Assert-PublicRedactedBytes -Bytes $pubBytes -KnownValues $redacted.KnownValues -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContextLabel 'summary-public-redacted.md')
    $written['summaryPublicRedacted'] = Write-AtomicHardenedFile -Path (Join-Path $OutputPath 'summary-public-redacted.md') -Content $publicFull -BaseDirectory $OutputPath

    return $written
}

function Register-DeployCancellationHandlers {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort console cancellation registration preserved verbatim from avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param()

    $script:SignalState.CancelRequested = $false
    $script:SignalState.Flushed = $false

    try {
        if (-not ('AvdOps.DeployCancelBridge' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Threading;

namespace AvdOps {
    public static class DeployCancelBridge {
        public static volatile bool CancelRequested = false;
        private static ConsoleCancelEventHandler _handler;
        public static void Register(CancellationTokenSource cts) {
            CancelRequested = false;
            _handler = (sender, e) => {
                CancelRequested = true;
                try { if (cts != null) cts.Cancel(); } catch { }
            };
            Console.CancelKeyPress += _handler;
        }
        public static void Unregister() {
            if (_handler != null) {
                try { Console.CancelKeyPress -= _handler; } catch { }
                _handler = null;
            }
        }
    }
}
'@
        }
        $cts = [System.Threading.CancellationTokenSource]::new()
        $script:SignalState.CancelTokenSource = $cts
        [AvdOps.DeployCancelBridge]::Register($cts)
    }
    catch {
        # Non-console or restricted host fallback; Exiting + finally still flush safely
    }

    try {
        $sub = Register-EngineEvent -SourceIdentifier ([System.Management.Automation.PsEngineEvent]::Exiting) -Action {
            try { Close-DeployLogger } catch { }
        }
        $script:SignalState.EngineEventSubscriber = $sub
    }
    catch { }
}

function Unregister-DeployCancellationHandlers {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort console cancellation teardown preserved verbatim from avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param()

    try {
        if ('AvdOps.DeployCancelBridge' -as [type]) {
            [AvdOps.DeployCancelBridge]::Unregister()
        }
    }
    catch { }

    if ($null -ne $script:SignalState.CancelTokenSource) {
        try { $script:SignalState.CancelTokenSource.Dispose() } catch { }
        $script:SignalState.CancelTokenSource = $null
    }
    if ($null -ne $script:SignalState.EngineEventSubscriber) {
        try { Unregister-Event -SubscriptionId $script:SignalState.EngineEventSubscriber.Id -Force -ErrorAction SilentlyContinue } catch { }
        $script:SignalState.EngineEventSubscriber = $null
    }
}

function New-RandomLabRunId {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Generates an in-memory random identifier string; no system state mutation.')]
    param([string]$Prefix = 'lab')
    $randHex = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(8)).ToLowerInvariant()
    $datePart = [DateTimeOffset]::UtcNow.ToString('yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture)
    return "$Prefix-$datePart-$randHex"
}

function Invoke-FederalAvdCli {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ParameterSetName,
        [string]$ConfigFile,
        [string]$IntakeFile,
        [string]$FederalAvdPath,
        [string]$Resume,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [string[]]$ApprovedKeyVaults = @(),
        [switch]$Teardown,
        [switch]$Execute,
        [switch]$DiscardLastCopy,
        [switch]$RequireHmac,
        [switch]$Unattended,
        [switch]$LivePricing,
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [switch]$Log,
        [switch]$HeadlessDeviceCode,
        [switch]$UseKeyVaultLookup,
        [decimal]$ApproveEstimate = 0,
        [string]$ApproveEstimateDigest,
        [string]$ApprovalExpiresUtc,
        [switch]$ConfirmManagedHsmSoftDeleteBilling,
        [string]$GoBatchRef,
        [switch]$AllowSmallUnknownCeiling,
        [string]$SmallCeilingJustification,
        [switch]$AllowExtendedDeadline,
        [string]$ExtendedDeadlineJustification,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [switch]$EstimateOnly,
        [switch]$PreflightOnly,
        [switch]$LiveEgressProbe,
        [string]$ProbeResourceGroupName,
        [string]$ProbeImageVersion,
        [switch]$Pause,
        [switch]$Force,
        [string]$ForceRationale,
        [switch]$KeepFirewall,
        [switch]$IncludeFirewall,
        [switch]$ResumePaused,
        [string]$HmacKeyDirectory,
        [switch]$DebugRequested,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $startUtc = $NowUtc.ToUniversalTime()
    $exitCode = 0
    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot

    try {
        # Mutual-exclusion & input guards
        if ($LiveEgressProbe -and -not $PreflightOnly) {
            throw '-LiveEgressProbe requires -PreflightOnly.'
        }
        if (-not [string]::IsNullOrWhiteSpace($ProbeResourceGroupName) -and -not $LiveEgressProbe) {
            throw '-ProbeResourceGroupName requires -LiveEgressProbe.'
        }
        if (-not [string]::IsNullOrWhiteSpace($ProbeImageVersion) -and -not $LiveEgressProbe) {
            throw '-ProbeImageVersion requires -LiveEgressProbe.'
        }
        if ($PreflightOnly -and $EstimateOnly -and -not $LiveEgressProbe) {
            throw '-PreflightOnly combined with -EstimateOnly requires -LiveEgressProbe.'
        }
        if ($KeepFirewall -and $IncludeFirewall) {
            throw '-KeepFirewall and -IncludeFirewall are mutually exclusive.'
        }
        if ($Force) {
            if ([string]::IsNullOrWhiteSpace($ForceRationale)) {
                throw '-Force requires a non-empty -ForceRationale (10-500 Unicode runes).'
            }
            if ($ForceRationale -match '[\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]' -or $ForceRationale -match '\uDB40[\uDC00-\uDC7F]' -or $ForceRationale.IndexOf([char]0x1B) -ge 0) {
                throw '-ForceRationale contains disallowed control, ANSI, or bidi override characters.'
            }
            $scrubbedRat = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $ForceRationale)
            $ratRunes = @($scrubbedRat.EnumerateRunes()).Count
            if ($ratRunes -lt 10 -or $ratRunes -gt 500) {
                throw "-ForceRationale post-scrub length ($ratRunes runes) must be between 10 and 500."
            }
        }

        if (-not $EstimateOnly) {
            $azMode = if ($ParameterSetName -eq 'Teardown' -or $Teardown) {
                'Teardown'
            }
            elseif ($ParameterSetName -in @('Pause', 'ResumePaused') -or $Pause -or $ResumePaused) {
                'Lifecycle'
            }
            elseif ($PreflightOnly -and $LiveEgressProbe) {
                'Tier2Probe'
            }
            elseif ($PreflightOnly) {
                'Tier1Preflight'
            }
            else {
                'Base'
            }
            Test-RequiredAzCommands -Mode $azMode -ThrowOnMissing | Out-Null
        }

        if ($ParameterSetName -eq 'Pause' -or $Pause) {
            $pauseOut = Invoke-FederalAvdPause -CheckpointPath $Resume -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions `
                -Force:$Force -ForceRationale $ForceRationale -KeepFirewall:$KeepFirewall -IncludeFirewall:$IncludeFirewall `
                -LivePricing:$LivePricing -Unattended:$Unattended -OutputPath $OutputPath -AllowInRepo:$AllowInRepo `
                -HeadlessDeviceCode:$HeadlessDeviceCode -HmacKeyDirectory $HmacKeyDirectory -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            return [int]$pauseOut.ExitCode
        }

        if ($ParameterSetName -eq 'ResumePaused' -or $ResumePaused) {
            $rpOut = Invoke-FederalAvdResumePaused -CheckpointPath $Resume -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions `
                -Unattended:$Unattended -OutputPath $OutputPath -AllowInRepo:$AllowInRepo `
                -HeadlessDeviceCode:$HeadlessDeviceCode -HmacKeyDirectory $HmacKeyDirectory -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            return [int]$rpOut.ExitCode
        }

        if ($ParameterSetName -eq 'Teardown' -or $Teardown) {
            if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
                $safeOut = Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath'
                if ((Test-IsInsideGitRepo -Path $safeOut) -and -not $AllowInRepo) {
                    throw "Refusing -OutputPath inside a git working tree ('$safeOut') without -AllowInRepo."
                }
            }
            $tdRes = Invoke-FederalAvdTeardown -CheckpointPath $Resume -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions `
                -Execute:$Execute -DiscardLastCopy:$DiscardLastCopy -RequireHmac:$RequireHmac -Unattended:$Unattended `
                -HmacKeyDirectory $HmacKeyDirectory -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            $tdExit = [int]$tdRes.ExitCode
            if ($tdExit -ne 0) {
                $redactDiag = {
                    param([string]$Text)
                    $safe = Strip-ControlAndAnsi -Text (Protect-DeploySecrets -InputText $Text)
                    $safe = [regex]::Replace($safe, '(?i)/subscriptions/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '/subscriptions/<subscription-id>')
                    $safe = [regex]::Replace($safe, '(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', '<guid>')
                    return $safe
                }
                $residualItems = @(if ($tdRes.PSObject.Properties['UnexpectedResiduals'] -and $null -ne $tdRes.UnexpectedResiduals) { $tdRes.UnexpectedResiduals })
                if ($residualItems.Count -gt 0) {
                    $shownResiduals = @($residualItems | Select-Object -First 10 | ForEach-Object { & $redactDiag ([string]$_) })
                    $extraResiduals = if ($residualItems.Count -gt 10) { " (+$($residualItems.Count - 10) more)" } else { '' }
                    Write-Warning "Teardown exited ${tdExit}: $($residualItems.Count) unexpected residual(s) found: $($shownResiduals -join ', ')${extraResiduals}"
                }
                $blockedItems = @(if ($tdRes.PSObject.Properties['BlockedResources'] -and $null -ne $tdRes.BlockedResources) { $tdRes.BlockedResources })
                if ($blockedItems.Count -gt 0) {
                    $shownBlocked = @($blockedItems | Select-Object -First 10 | ForEach-Object {
                        $bId = if ($_ -is [System.Collections.IDictionary]) { [string]$_['resourceId'] } elseif ($_.PSObject.Properties['resourceId']) { [string]$_.resourceId } else { [string]$_ }
                        $bReason = if ($_ -is [System.Collections.IDictionary]) { [string]$_['reason'] } elseif ($_.PSObject.Properties['reason']) { [string]$_.reason } else { '' }
                        $bIdSafe = & $redactDiag $bId
                        if ([string]::IsNullOrWhiteSpace($bReason)) {
                            $bIdSafe
                        }
                        else {
                            "$bIdSafe ($(& $redactDiag $bReason))"
                        }
                    })
                    $extraBlocked = if ($blockedItems.Count -gt 10) { " (+$($blockedItems.Count - 10) more)" } else { '' }
                    Write-Warning "Teardown exited ${tdExit}: $($blockedItems.Count) blocked resource(s): $($shownBlocked -join ', ')${extraBlocked}"
                }
            }
            return $tdExit
        }

        if ($ParameterSetName -eq 'Resume') {
            $resOut = Resume-FederalAvdDeploy -CheckpointPath $Resume -FederalAvdPath $FederalAvdPath -TenantId $TenantId `
                -ApprovedSubscriptions $ApprovedSubscriptions -ApprovedKeyVaults $ApprovedKeyVaults `
                -Unattended:$Unattended -LivePricing:$LivePricing -UseKeyVaultLookup:$UseKeyVaultLookup `
                -OutputPath $OutputPath -AllowInRepo:$AllowInRepo -ApproveEstimate $ApproveEstimate `
                -ApproveEstimateDigest $ApproveEstimateDigest -ApprovalExpiresUtc $ApprovalExpiresUtc `
                -ConfirmManagedHsmSoftDeleteBilling:$ConfirmManagedHsmSoftDeleteBilling -GoBatchRef $GoBatchRef `
                -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification `
                -HmacKeyDirectory $HmacKeyDirectory -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            return [int]$resOut.ExitCode
        }

        # Config or Interactive deploy
        $config = $null
        if ($ParameterSetName -eq 'Config') {
            $config = Read-DeployJsonSafe -Path $ConfigFile
            [void](Test-DeployJsonSchema -Data $config -Schema $bundle.ConfigSchema -ThrowOnError)
            $cliPath = [string]$config['path']
            if ($cliPath -eq 'poc' -and $config.Contains('keyManagementDisks') -and [string]$config['keyManagementDisks'] -eq 'CustomerManaged') {
                throw "Unsupported keyManagementDisks 'CustomerManaged' for path 'poc' (hostpoolPoc.json has no keyManagementDisks parameter)."
            }
            if ($config.Contains('sessionHostVmApplications')) {
                $cliRo = if ($config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $config['readOnlyPlatformSubscriptions']) { @($config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ }) } else { @() }
                [void](Test-SessionHostVmApplications -SessionHostVmApplications $config['sessionHostVmApplications'] -Path $cliPath -ApprovedSubscriptions @($config['approvedSubscriptions'] | ForEach-Object { [string]$_ }) -ReadOnlyPlatformSubscriptions $cliRo)
            }
        }
        else {
            # Interactive Steps 0-6 guided prompts
            $labRunId = New-RandomLabRunId -Prefix 'lab'
            $pathIn = Read-Host 'Deployment path (poc/standard/automated) [poc]'
            if ([string]::IsNullOrWhiteSpace($pathIn)) { $pathIn = 'poc' }
            $cloudIn = Read-Host 'Cloud (commercial/usgov) [commercial]'
            if ([string]::IsNullOrWhiteSpace($cloudIn)) { $cloudIn = 'commercial' }
            $locIn = Read-Host 'Azure region [eastus2]'
            if ([string]::IsNullOrWhiteSpace($locIn)) { $locIn = 'eastus2' }
            $tenIn = Read-Host 'Tenant GUID'
            $subIn = Read-Host 'Target Subscription GUID'
            $identIn = Read-Host 'Short identifier (2-16 chars) [avdlab]'
            if ([string]::IsNullOrWhiteSpace($identIn)) { $identIn = 'avdlab' }
            $prefixIn = Read-Host 'VM name prefix (2-16 chars) [avdsh]'
            if ([string]::IsNullOrWhiteSpace($prefixIn)) { $prefixIn = 'avdsh' }
            $defaultDeadline = $startUtc.AddHours([int]$bundle.Contract['safeLimits']['defaultLabTtlHours']).ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
            $deadlineIn = Read-Host "Teardown deadline UTC (ISO-8601 Z) [$defaultDeadline]"
            $deadline = if ([string]::IsNullOrWhiteSpace($deadlineIn)) { $defaultDeadline } else { $deadlineIn.Trim() }

            $config = [ordered]@{
                schema                  = 'deploy-config/v2'
                federalAvdRef           = [string]$bundle.Contract['pinnedSha40']
                labRunId                = $labRunId
                path                    = $pathIn
                cloud                   = $cloudIn
                location                = $locIn
                tenantId                = $tenIn
                approvedSubscriptions   = @($subIn)
                targetSubscriptionId    = $subIn
                identifier              = $identIn
                virtualMachineNamePrefix = $prefixIn
                identitySolution        = 'EntraKerberos-CloudOnly'
                isLab                   = $true
                teardownDeadlineUtc     = $deadline
            }
            [void](Test-DeployJsonSchema -Data $config -Schema $bundle.ConfigSchema -ThrowOnError)
        }

        if (-not [string]::IsNullOrWhiteSpace($IntakeFile)) {
            [void](Read-DeployJsonSafe -Path $IntakeFile)
        }

        # Validate teardownDeadlineUtc and horizon invariants on BOTH Interactive and Config (unattended & interactive)
        $maxLabDays = [int]$bundle.Contract['safeLimits']['maxLabDeadlineDays']
        $cleanExtJust = $null
        if ($AllowExtendedDeadline) {
            if ([string]::IsNullOrWhiteSpace($ExtendedDeadlineJustification)) {
                throw '-ExtendedDeadlineJustification is required (non-empty) when -AllowExtendedDeadline is supplied.'
            }
            $cleanExtJust = (Strip-ControlAndAnsi -Text $ExtendedDeadlineJustification).Trim()
            $safeTextRx = Get-DeployContractRegex -Name 'safeText' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if (-not $safeTextRx.IsMatch($cleanExtJust)) {
                throw '-ExtendedDeadlineJustification contains disallowed characters or exceeds 240 characters.'
            }
        }
        $maxDays = if ($AllowExtendedDeadline -or ($EstimateOnly -and ($config['isLab'] -eq $false))) { 0 } else { $maxLabDays }
        $dlCheck = Test-IsoUtcTimestamp -Value ([string]$config['teardownDeadlineUtc']) -ReferenceUtc $startUtc -RequireFuture -MaxDaysAhead $maxDays
        if (-not $dlCheck.Valid) {
            throw "Invalid teardownDeadlineUtc: $($dlCheck.Reason)"
        }
        $deadlineUtc = $dlCheck.ParsedUtc
        if ($config.Contains('horizonHours') -and $null -ne $config['horizonHours']) {
            $hHours = [int]$config['horizonHours']
            if ($deadlineUtc -gt $startUtc.AddHours($hHours)) {
                throw "Invalid teardownDeadlineUtc '$($config['teardownDeadlineUtc'])': exceeds sub-day horizonHours (${hHours}h from NowUtc)."
            }
        }
        else {
            $requiredHorizonDays = [int][math]::Max(1, [math]::Ceiling(($deadlineUtc - $startUtc).TotalDays))
            if ($ParameterSetName -eq 'Interactive' -and $AllowExtendedDeadline -and -not $config.Contains('horizonDays') -and $requiredHorizonDays -gt [int]$bundle.Contract['safeLimits']['ceilingMonthDays']) {
                $config['horizonDays'] = $requiredHorizonDays
            }
            $effHorizonDays = if ($config.Contains('horizonDays') -and $null -ne $config['horizonDays']) {
                [int]$config['horizonDays']
            }
            else {
                [int]$bundle.Contract['safeLimits']['ceilingMonthDays']
            }
            if ($effHorizonDays -lt $requiredHorizonDays) {
                throw "Configured horizonDays ($effHorizonDays) must be >= $requiredHorizonDays for teardownDeadlineUtc '$($config['teardownDeadlineUtc'])'."
            }
        }

        if ($EstimateOnly) {
            if ($ParameterSetName -ne 'Config') {
                throw '-EstimateOnly is only supported with -ConfigFile.'
            }
            [void](Test-DeploySecurityWaivers -Config $config -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ThrowOnError)
            if ($config.Contains('storagePublicNetworkAccess') -and -not [string]::IsNullOrWhiteSpace([string]$config['storagePublicNetworkAccess'])) {
                $estPna = [string]$config['storagePublicNetworkAccess']
                if ($estPna -cne 'Disabled') {
                    $estWaivers = Test-DeploySecurityWaivers -Config $config -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                    if (-not ($estWaivers.WaivedControlIds -contains 't15-storage-disable-public-network')) {
                        throw "Unwaived relaxed control: storagePublicNetworkAccess='$estPna' requires an active securityWaivers[] entry for 't15-storage-disable-public-network' (AVD-T15)."
                    }
                }
            }
            if ($PreflightOnly -and $LiveEgressProbe) {
                $probeEstOut = Invoke-BrownfieldLiveEgressProbe -Config $config -EstimateOnly -OutputPath $OutputPath -AllowInRepo:$AllowInRepo `
                    -ProbeResourceGroupName $ProbeResourceGroupName -ProbeImageVersion $ProbeImageVersion `
                    -Unattended:$Unattended -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                return [int]$probeEstOut.ExitCode
            }
            $pricesEst = Get-DeployPrices -Config $config -LivePricing:$LivePricing -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            Assert-DeployLivePricingPolicy -PriceData $pricesEst -Config $config -LivePricing:$LivePricing -Unattended:$Unattended
            $estOnly = Get-DeployCostEstimate -Config $config -PriceData $pricesEst -GoBatchRef $GoBatchRef `
                -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if ($estOnly.UnresolvedUnknowns.Count -gt 0) {
                throw "Unresolved unknown cost meters lack positive ceiling: $($estOnly.UnresolvedUnknowns -join ', ')."
            }
            if ($estOnly.SmallCeilingWarnings.Count -gt 0 -and -not $AllowSmallUnknownCeiling) {
                throw "Unknown meter ceiling is below pinned minFloorUsd ($($estOnly.SmallCeilingWarnings -join '; ')); pass -AllowSmallUnknownCeiling and -SmallCeilingJustification."
            }
            if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
                $safeEstOut = Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath'
                if ((Test-IsInsideGitRepo -Path $safeEstOut) -and -not $AllowInRepo) {
                    throw "Refusing -OutputPath inside a git working tree ('$safeEstOut') without -AllowInRepo."
                }
                if ((Test-IsOneDrivePath -Path $safeEstOut) -and $Unattended) {
                    throw "Refusing OneDrive-synced -OutputPath '$safeEstOut' in -Unattended mode."
                }
                if (-not $AllowInRepo) {
                    [void](New-HardenedDirectory -Path $safeEstOut)
                    $estFile = Join-Path $safeEstOut 'written-cost-estimate.json'
                    $estJson = [System.Text.Json.JsonSerializer]::Serialize($estOnly.WrittenCostEstimate, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
                    [void](Write-AtomicHardenedFile -Path $estFile -Content $estJson -BaseDirectory $safeEstOut)
                }
            }
            Write-Host ([System.Text.Json.JsonSerializer]::Serialize($estOnly.WrittenCostEstimate, [object]))
            return 0
        }

        if ($PreflightOnly) {
            $runIdPf = [string]$config['labRunId']
            $effOutPf = if ([string]::IsNullOrWhiteSpace($OutputPath)) {
                Join-Path ([Environment]::GetFolderPath('UserProfile')) ".avd-ops/runs/$runIdPf"
            } else { $OutputPath }
            $effOutPf = Assert-SafeLocalPath -Path $effOutPf -Purpose 'OutputPath'
            if ((Test-IsInsideGitRepo -Path $effOutPf) -and -not $AllowInRepo) {
                throw "Refusing -OutputPath inside a git working tree ('$effOutPf') without -AllowInRepo."
            }
            if (Test-IsOneDrivePath -Path $effOutPf) {
                if ($Unattended) { throw "Refusing OneDrive-synced -OutputPath '$effOutPf' in -Unattended mode." }
                $odAckPf = Read-Host "OutputPath '$effOutPf' appears OneDrive-synced. Type YES to continue"
                if ($odAckPf -cne 'YES') { throw 'Aborted due to OneDrive-synced OutputPath.' }
            }
            if (-not $AllowInRepo) {
                [void](New-HardenedDirectory -Path $effOutPf)
                [void](Clear-StaleStagingDirs -OutputPath $effOutPf)
                if ($Log) { [void](Initialize-DeployLogger -OutputPath $effOutPf -DebugRequested:$DebugRequested) }
            }

            $roSubsPf = if ($config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $config['readOnlyPlatformSubscriptions']) {
                @($config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            } else { @() }
            [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($config['approvedSubscriptions']) -ReadOnlyPlatformSubscriptions $roSubsPf)

            $pinnedPf = @{}
            foreach ($s in @($config['approvedSubscriptions'])) {
                $pinnedPf[$s] = Initialize-DeployAzContext -LabRunId $runIdPf -SubscriptionId $s -TenantId ([string]$config['tenantId']) -Cloud ([string]$config['cloud']) -HeadlessDeviceCode:$HeadlessDeviceCode
            }
            $roCtxPf = @{}
            foreach ($ro in $roSubsPf) {
                $roCtxPf[$ro] = Initialize-DeployAzContext -LabRunId $runIdPf -SubscriptionId $ro -TenantId ([string]$config['tenantId']) -Cloud ([string]$config['cloud']) -HeadlessDeviceCode:$HeadlessDeviceCode
            }

            $pfOnly = Test-DeployPreflight -Config $config -PinnedContexts $pinnedPf -ReadOnlyContexts $roCtxPf -Unattended:$Unattended -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            if (-not $pfOnly.Passed) {
                throw "Step 2 preflight failed: $($pfOnly.Errors -join '; ')"
            }
            if ($config.Contains('existingSubnetResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$config['existingSubnetResourceId'])) {
                $bfStrict = Test-BrownfieldSubnetPreflight -Config $config -PinnedContexts $pinnedPf -ReadOnlyContexts $roCtxPf -FailOnMissingVnet -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                if (-not $bfStrict.Passed) {
                    throw "Tier 1 brownfield subnet preflight failed: $($bfStrict.Errors -join '; ')"
                }
            }
            if ($LiveEgressProbe) {
                $probeRes = Invoke-BrownfieldLiveEgressProbe -Config $config -PinnedContexts $pinnedPf -LivePricing:$LivePricing `
                    -ProbeResourceGroupName $ProbeResourceGroupName -ProbeImageVersion $ProbeImageVersion `
                    -OutputPath $effOutPf -AllowInRepo:$AllowInRepo -HmacKeyDirectory $HmacKeyDirectory `
                    -ApproveEstimate $ApproveEstimate -ApproveEstimateDigest $ApproveEstimateDigest `
                    -ApprovalExpiresUtc $ApprovalExpiresUtc -GoBatchRef $GoBatchRef `
                    -Unattended:$Unattended -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                return [int]$probeRes.ExitCode
            }
            return 0
        }

        # OutputPath validation & hardening
        $runId = [string]$config['labRunId']
        $effOutputPath = if ([string]::IsNullOrWhiteSpace($OutputPath)) {
            Join-Path ([Environment]::GetFolderPath('UserProfile')) ".avd-ops/runs/$runId"
        } else {
            $OutputPath
        }
        $effOutputPath = Assert-SafeLocalPath -Path $effOutputPath -Purpose 'OutputPath'

        if ((Test-IsInsideGitRepo -Path $effOutputPath) -and -not $AllowInRepo) {
            throw "Refusing -OutputPath inside a git working tree ('$effOutputPath') without -AllowInRepo."
        }
        if (Test-IsOneDrivePath -Path $effOutputPath) {
            if ($Unattended) {
                throw "Refusing OneDrive-synced -OutputPath '$effOutputPath' in -Unattended mode."
            }
            $odAck = Read-Host "OutputPath '$effOutputPath' appears OneDrive-synced. Type YES to continue"
            if ($odAck -cne 'YES') { throw 'Aborted due to OneDrive-synced OutputPath.' }
        }

        if (-not $AllowInRepo) {
            [void](New-HardenedDirectory -Path $effOutputPath)
            [void](Clear-StaleStagingDirs -OutputPath $effOutputPath)
            if ($Log) {
                [void](Initialize-DeployLogger -OutputPath $effOutputPath -DebugRequested:$DebugRequested)
            }
        }

        $cpPath = Join-Path $effOutputPath 'deploy-checkpoint.json'
        if ((Test-Path -LiteralPath $cpPath) -and -not $AllowInRepo) {
            throw "Refusing fresh run: checkpoint already exists for labRunId '$runId' at '$cpPath'. Use -Resume instead."
        }

        # Verify FederalAVD checkout
        if ([string]::IsNullOrWhiteSpace($FederalAvdPath)) {
            if ($Unattended) { throw '-FederalAvdPath is required in -Unattended mode.' }
            $FederalAvdPath = Read-Host 'Path to local Azure/FederalAVD checkout'
        }
        $checkoutInfo = Test-FederalAvdCheckout -FederalAvdPath $FederalAvdPath -RepoRoot $RepoRoot -ContractRoot $ContractRoot

        # Pin contexts for all approvedSubscriptions and readOnlyPlatformSubscriptions (disjoint)
        $readOnlySubs = if ($config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $config['readOnlyPlatformSubscriptions']) {
            @($config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        } else {
            @()
        }
        [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions @($config['approvedSubscriptions']) -ReadOnlyPlatformSubscriptions $readOnlySubs)

        $pinnedContexts = @{}
        foreach ($s in @($config['approvedSubscriptions'])) {
            $pinnedContexts[$s] = Initialize-DeployAzContext -LabRunId $runId -SubscriptionId $s -TenantId ([string]$config['tenantId']) -Cloud ([string]$config['cloud']) -HeadlessDeviceCode:$HeadlessDeviceCode
        }
        $readOnlyContexts = @{}
        foreach ($ro in $readOnlySubs) {
            $readOnlyContexts[$ro] = Initialize-DeployAzContext -LabRunId $runId -SubscriptionId $ro -TenantId ([string]$config['tenantId']) -Cloud ([string]$config['cloud']) -HeadlessDeviceCode:$HeadlessDeviceCode
        }

        # Step 2 Preflight, Pricing & Spend Gate
        $pf = Test-DeployPreflight -Config $config -PinnedContexts $pinnedContexts -ReadOnlyContexts $readOnlyContexts -Unattended:$Unattended -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if (-not $pf.Passed) {
            throw "Step 2 preflight failed: $($pf.Errors -join '; ')"
        }

        $prices = Get-DeployPrices -Config $config -LivePricing:$LivePricing -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        Assert-DeployLivePricingPolicy -PriceData $prices -Config $config -LivePricing:$LivePricing -Unattended:$Unattended
        $est = Get-DeployCostEstimate -Config $config -PriceData $prices -GoBatchRef $GoBatchRef `
            -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if ($ParameterSetName -eq 'Interactive' -and -not $Unattended -and $est.UnresolvedUnknowns.Count -gt 0) {
            if (-not $config.Contains('unknownCeilings') -or $null -eq $config['unknownCeilings']) {
                $config['unknownCeilings'] = [ordered]@{}
            }
            foreach ($unkMeter in @($est.UnresolvedUnknowns)) {
                $ceilAns = Read-Host "Enter positive monthly USD ceiling for unknown meter '$unkMeter'"
                $ceilVal = [decimal]0
                if (-not [decimal]::TryParse($ceilAns, [System.Globalization.NumberStyles]::Number, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$ceilVal) -or $ceilVal -le 0) {
                    throw "Unresolved unknown cost meter '$unkMeter' requires a positive monthly USD ceiling."
                }
                $config['unknownCeilings'][$unkMeter] = $ceilVal
            }
            [void](Test-DeployJsonSchema -Data $config -Schema $bundle.ConfigSchema -ThrowOnError)
            $est = Get-DeployCostEstimate -Config $config -PriceData $prices -GoBatchRef $GoBatchRef `
                -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        }
        [void](Confirm-SpendGate -EstimateResult $est -Config $config -ApproveEstimate $ApproveEstimate `
            -ApproveEstimateDigest $ApproveEstimateDigest -ApprovalExpiresUtc $ApprovalExpiresUtc `
            -ConfirmManagedHsmSoftDeleteBilling:$ConfirmManagedHsmSoftDeleteBilling -GoBatchRef $GoBatchRef `
            -AllowSmallUnknownCeiling:$AllowSmallUnknownCeiling -SmallCeilingJustification $SmallCeilingJustification `
            -Unattended:$Unattended -NowUtc $startUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot)

        $cpData = [ordered]@{
            schema                  = 'deploy-checkpoint/v1'
            labRunId                = $runId
            federalAvdRef           = ([string]$config['federalAvdRef']).ToLowerInvariant()
            path                    = [string]$config['path']
            cloud                   = [string]$config['cloud']
            tenantId                = ([string]$config['tenantId']).ToLowerInvariant()
            approvedSubscriptions   = @($config['approvedSubscriptions'] | ForEach-Object { ([string]$_).ToLowerInvariant() })
            isLab                   = [bool]$config['isLab']
            teardownDeadlineUtc     = [string]$config['teardownDeadlineUtc']
            resolvedConfig          = $config
            resolvedConfigDigest    = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $config)
            estimateDigest          = $est.EstimateDigest
            verificationState       = 'configuration_validated'
            startedAtUtc            = $startUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
            stages                  = @()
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
        if (-not [string]::IsNullOrWhiteSpace($cleanExtJust)) {
            $cpData['extendedDeadlineJustification'] = $cleanExtJust
        }
        if ($pf.PSObject.Properties['OwnershipBaseline'] -and $null -ne $pf.OwnershipBaseline) {
            $cpData['ownershipManifest'] = [ordered]@{
                labRunId               = $runId
                approvedSubscriptions  = [string[]]@($pf.OwnershipBaseline['approvedSubscriptions'] | ForEach-Object { [string]$_ })
                preExistingResourceIds = [string[]]@($pf.OwnershipBaseline['preExistingResourceIds'] | Select-Object -First 500 | ForEach-Object { [string]$_ })
                capturedAtUtc          = $startUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
            }
        }

        $targetCtx = $pinnedContexts[[string]$config['targetSubscriptionId']]
        $pathKey = [string]$config['path']
        $mat = $bundle.Contract['pathMatrix'][$pathKey]

        if (-not $AllowInRepo) {
            if ([bool]$mat['supportsNetworkingStep'] -and $config['deployNetworking'] -eq $true) {
                [void](Invoke-FederalAvdStage -Stage 'networking' -Config $config -CheckoutInfo $checkoutInfo -PinnedContext $targetCtx `
                    -OutputPath $effOutputPath -CheckpointPath $cpPath -CheckpointData $cpData -ReadOnlySubscriptions $readOnlySubs -PinnedContexts $pinnedContexts `
                    -UseKeyVaultLookup:$UseKeyVaultLookup -ApprovedKeyVaults $ApprovedKeyVaults -Unattended:$Unattended -HmacKeyDirectory $HmacKeyDirectory -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            }
            if ([bool]$mat['supportsSharedServicesStep'] -and $config['deploySharedServices'] -eq $true) {
                [void](Invoke-FederalAvdStage -Stage 'sharedServices' -Config $config -CheckoutInfo $checkoutInfo -PinnedContext $targetCtx `
                    -OutputPath $effOutputPath -CheckpointPath $cpPath -CheckpointData $cpData -ReadOnlySubscriptions $readOnlySubs -PinnedContexts $pinnedContexts `
                    -UseKeyVaultLookup:$UseKeyVaultLookup -ApprovedKeyVaults $ApprovedKeyVaults -Unattended:$Unattended -HmacKeyDirectory $HmacKeyDirectory -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            }
            [void](Invoke-FederalAvdStage -Stage $pathKey -Config $config -CheckoutInfo $checkoutInfo -PinnedContext $targetCtx `
                -OutputPath $effOutputPath -CheckpointPath $cpPath -CheckpointData $cpData -ReadOnlySubscriptions $readOnlySubs -PinnedContexts $pinnedContexts `
                -UseKeyVaultLookup:$UseKeyVaultLookup -ApprovedKeyVaults $ApprovedKeyVaults -Unattended:$Unattended -HmacKeyDirectory $HmacKeyDirectory -RepoRoot $RepoRoot -ContractRoot $ContractRoot)

            [void](Export-FederalAvdHandoff -Config $config -CheckpointData $cpData -OutputPath $effOutputPath -AllowInRepo:$AllowInRepo -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
        }
        else {
            [void](New-HardenedDirectory -Path $effOutputPath)
        }

        [void](Write-DeploySummaryReport -Config $config -CheckpointData $cpData -OutputPath $effOutputPath `
            -StartUtc $startUtc -WarningCount $pf.Warnings.Count -GoBatchRef ($GoBatchRef ?? 'interactive') -AllowInRepo:$AllowInRepo -RepoRoot $RepoRoot -ContractRoot $ContractRoot)

        if (-not $AllowInRepo) {
            Write-Host "Step 7 dry-run teardown command: pwsh -NoProfile -File scripts/deploy/Invoke-FederalAvdDeploy.ps1 -Teardown -Resume `"$cpPath`""
        }
        return 0
    }
    catch {
        $safeErr = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $_.Exception.Message)
        Write-DeployLog -Level 'ERROR' -Stage 'cli' -Message $safeErr
        Write-Error $safeErr -ErrorAction Continue
        $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
        return $exitCode
    }
    finally {
        Close-DeployLogger
        Clear-RunScopedMaskValues
    }
}

#endregion

#region Wave 1 (ADR 0072): A4 CIDR/Capacity, A5/B1 5-Model Pricing & Exports, C1 OIDC Fork, D1 Deployment Guide

function ConvertFrom-Ipv4CidrStrict {
    [CmdletBinding()]
    param([string]$Cidr)
    if ([string]::IsNullOrWhiteSpace($Cidr)) { return $null }
    $raw = $Cidr.Trim()
    if ($raw -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})/(\d{1,2})$') { return $null }
    $octs = @([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4])
    $prefix = [int]$Matches[5]
    if ($prefix -lt 0 -or $prefix -gt 32) { return $null }
    foreach ($o in $octs) { if ($o -lt 0 -or $o -gt 255) { return $null } }
    [uint64]$addr = ([uint64]$octs[0] -shl 24) -bor ([uint64]$octs[1] -shl 16) -bor ([uint64]$octs[2] -shl 8) -bor [uint64]$octs[3]
    [uint64]$size = [uint64][math]::Pow(2, 32 - $prefix)
    [uint64]$mask = if ($prefix -eq 0) { 0 } else { ([uint64]0xFFFFFFFFL -shl (32 - $prefix)) -band [uint64]0xFFFFFFFFL }
    if (($addr -band $mask) -ne $addr) { return $null }
    return [ordered]@{
        addr   = $addr
        prefix = $prefix
        size   = $size
    }
}

function ConvertTo-Ipv4String {
    param([uint64]$Addr)
    $u = $Addr -band [uint64]0xFFFFFFFFL
    return "{0}.{1}.{2}.{3}" -f (($u -shr 24) -band 255), (($u -shr 16) -band 255), (($u -shr 8) -band 255), ($u -band 255)
}

function Test-Rfc1918Cidr {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Cidr)
    $p = ConvertFrom-Ipv4CidrStrict -Cidr $Cidr
    if ($null -eq $p) { return $false }
    $in10 = ($p.prefix -ge 8) -and ((($p.addr -shr 24) -band 255) -eq 10)
    $in172 = ($p.prefix -ge 12) -and (($p.addr -shr 20) -eq 0xAC1)
    $in192 = ($p.prefix -ge 16) -and (($p.addr -shr 16) -eq 0xC0A8)
    return ($in10 -or $in172 -or $in192)
}

function Get-CeilPow2 {
    param([double]$Value)
    $target = [math]::Max(1, [math]::Ceiling($Value))
    [uint64]$v = 1
    while ($v -lt $target) { $v = $v * 2 }
    return $v
}

function Get-GreenfieldSubnetPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Config)

    $vnetPrefix = if ($Config.Contains('vnetAddressPrefix')) { ([string]$Config['vnetAddressPrefix']).Trim() } else { '' }
    if (-not (Test-Rfc1918Cidr -Cidr $vnetPrefix)) {
        throw "Invalid RFC1918 vnetAddressPrefix '$vnetPrefix' (must be strict 10/8, 172.16/12, or 192.168/16 with zero host bits)."
    }
    $vnet = ConvertFrom-Ipv4CidrStrict -Cidr $vnetPrefix
    [uint64]$vnetStart = $vnet.addr
    [uint64]$vnetEnd = $vnetStart + $vnet.size - 1

    $hostsCount = [math]::Max(1, $(if ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 2 }))
    $ua = if ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) { $Config['usageAssumptions'] } else { @{} }
    $peCount = if ($ua.Contains('privateEndpointCount')) { [int]$ua['privateEndpointCount'] } else { 0 }
    $bastionCount = if ($ua.Contains('bastionCount')) { [int]$ua['bastionCount'] } else { 0 }
    $pathVal = if ($Config.Contains('path') -and -not [string]::IsNullOrWhiteSpace([string]$Config['path'])) { [string]$Config['path'] } else { 'standard' }
    $routing = if ($Config.Contains('defaultRouting') -and -not [string]::IsNullOrWhiteSpace([string]$Config['defaultRouting'])) { [string]$Config['defaultRouting'] } else { 'nat' }
    $rawSb = if ($Config.Contains('storageBackend') -and -not [string]::IsNullOrWhiteSpace([string]$Config['storageBackend'])) { [string]$Config['storageBackend'] } else { 'azureFiles' }
    $storageBackend = if ($rawSb -eq 'azurefiles') { 'azureFiles' } else { $rawSb }
    $fwSku = if ($Config.Contains('firewallSku') -and -not [string]::IsNullOrWhiteSpace([string]$Config['firewallSku'])) { [string]$Config['firewallSku'] } elseif ($routing -eq 'nva') { 'Standard' } else { $null }
    $forcedTunneling = ($Config.Contains('forcedTunneling') -and $Config['forcedTunneling'] -eq $true)

    [uint64]$hostsBlock = [math]::Max([uint64]64, (Get-CeilPow2 -Value ($hostsCount * 3 + 5)))
    $hostsPrefix = 32 - [int][math]::Round([math]::Log($hostsBlock, 2))
    $pePrefix = if ($peCount -gt 20) { 26 } else { 27 }

    $specs = [System.Collections.Generic.List[object]]::new()
    $specs.Add([ordered]@{ order = 0; name = 'snet-avd-hosts'; purpose = 'hosts'; prefix = $hostsPrefix; managedBy = 'federalavd'; note = "peak + 2x surge + 5 reserved (min /26, $($hostsBlock - 5) usable IPs)" })
    $specs.Add([ordered]@{ order = 1; name = 'snet-private-endpoints'; purpose = 'privateEndpoints'; prefix = $pePrefix; managedBy = 'federalavd'; note = $(if ($peCount -gt 20) { 'Private Endpoints (>20 PEs)' } else { 'Private Endpoints (<=20 PEs)' }) })
    if ($pathVal -eq 'automated') {
        $specs.Add([ordered]@{ order = 2; name = 'snet-function-app'; purpose = 'functionApp'; prefix = 28; managedBy = 'federalavd'; note = 'Automated host pool lifecycle Function App delegation' })
    }
    if ($routing -eq 'nva' -or -not [string]::IsNullOrWhiteSpace($fwSku)) {
        $specs.Add([ordered]@{ order = 3; name = 'AzureFirewallSubnet'; purpose = 'AzureFirewallSubnet'; prefix = 26; managedBy = 'out-of-band'; note = 'Out-of-band hub reservation; NOT emitted into networking.parameters.json' })
    }
    if ($fwSku -eq 'Basic' -or ($forcedTunneling -and $fwSku -in @('Standard', 'Premium'))) {
        $specs.Add([ordered]@{ order = 4; name = 'AzureFirewallManagementSubnet'; purpose = 'AzureFirewallManagementSubnet'; prefix = 26; managedBy = 'out-of-band'; note = 'Required for Azure Firewall Basic SKU or forced-tunneled Standard/Premium (out-of-band)' })
    }
    if ($bastionCount -gt 0) {
        $specs.Add([ordered]@{ order = 5; name = 'AzureBastionSubnet'; purpose = 'AzureBastionSubnet'; prefix = 26; managedBy = 'out-of-band'; note = 'Out-of-band Azure Bastion reservation; NOT emitted into networking.parameters.json' })
    }
    if ($storageBackend -eq 'anf') {
        $specs.Add([ordered]@{ order = 6; name = 'snet-anf-delegated'; purpose = 'anf-delegated'; prefix = 28; managedBy = 'out-of-band'; note = 'ANF minimum /28; plan /26-/27 for multi-volume estates (Learn: delegate-subnet)' })
    }

    $sortedSpecs = $specs | Sort-Object @{ Expression = { $_.prefix } }, @{ Expression = { $_.order } }
    [uint64]$cursor = $vnetStart
    [uint64]$totalBlocks = 0
    $allSubnets = [System.Collections.Generic.List[object]]::new()
    foreach ($spec in $sortedSpecs) {
        [uint64]$blockSize = [uint64][math]::Pow(2, 32 - [int]$spec.prefix)
        $totalBlocks += $blockSize
        [uint64]$aligned = [uint64]([math]::Ceiling([double]$cursor / [double]$blockSize) * [double]$blockSize)
        if (($aligned + $blockSize - 1) -gt $vnetEnd) {
            $minBlock = Get-CeilPow2 -Value $totalBlocks
            $minPrefix = [math]::Max(8, (32 - [int][math]::Round([math]::Log($minBlock, 2))))
            throw "vnetAddressPrefix $vnetPrefix cannot fit all required and reserved subnets without overlap; minimum recommended prefix is /$minPrefix."
        }
        $allSubnets.Add([ordered]@{
            name          = $spec.name
            addressPrefix = "$(ConvertTo-Ipv4String -Addr $aligned)/$($spec.prefix)"
            purpose       = $spec.purpose
            prefix        = [int]$spec.prefix
            usableIps     = [int]($blockSize - 5)
            managedBy     = $spec.managedBy
            note          = $spec.note
        })
        $cursor = $aligned + $blockSize
    }

    return [ordered]@{
        vnetAddressPrefix        = $vnetPrefix
        managedSubnets           = @($allSubnets | Where-Object { $_.managedBy -eq 'federalavd' })
        reservedOutOfBandSubnets = @($allSubnets | Where-Object { $_.managedBy -eq 'out-of-band' })
        allSubnets               = @($allSubnets)
    }
}

function Test-BrownfieldSubnetCapacity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SubnetPrefix,
        [Parameter(Mandatory)][int]$SessionHostCount,
        [int]$HelperCount = 0,
        [int]$UsedIps = 0
    )
    if (-not (Test-Rfc1918Cidr -Cidr $SubnetPrefix)) {
        throw "Invalid RFC1918 existingSubnetPrefix '$SubnetPrefix'."
    }
    $p = ConvertFrom-Ipv4CidrStrict -Cidr $SubnetPrefix
    $hosts = [math]::Max(1, $SessionHostCount)
    $helpers = [math]::Max(0, $HelperCount)
    $used = [math]::Max(0, $UsedIps)
    $available = [int]$p.size - 5 - $used
    $required = ($hosts * 3) + $helpers + 1
    return [ordered]@{
        subnetPrefix = $SubnetPrefix.Trim()
        prefix       = [int]$p.prefix
        totalIps     = [int]$p.size
        usedIps      = $used
        availableIps = $available
        requiredIps  = $required
        sufficient   = ($available -ge $required)
        note         = 'Offline check assumes usedIps=0; Wave 2 Tier 1 queries live usedIps from ARM.'
    }
}

function ConvertTo-SafeCsvCell {
    [CmdletBinding()]
    param([AllowNull()][string]$Value)
    $raw = if ($null -eq $Value) { '' } else { $Value }
    $flattened = $raw -replace "\r\n|\r|\n", ' '
    $trimmedLeading = $flattened -replace '^[ \t\f\v]+', ''
    $triggerChars = @('=', '+', '-', '@', "`t", "`r", '|')
    $isDangerous = ($trimmedLeading.Length -gt 0 -and $triggerChars -contains ([string]$trimmedLeading[0])) -or $flattened.StartsWith("`t") -or $flattened.StartsWith("`r")
    $safe = if ($isDangerous) { "'$flattened" } else { $flattened }
    if ($safe.Contains(',') -or $safe.Contains('"') -or $safe.Contains("'")) {
        return '"' + $safe.Replace('"', '""') + '"'
    }
    return $safe
}

function Get-CostComparison5Model {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$RetailSnapshot
    )
    $hosts = [math]::Max(1, $(if ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 2 }))
    $expHrs = if ($Config.Contains('expectedMonthlyActiveHoursPerHost') -and $null -ne $Config['expectedMonthlyActiveHoursPerHost']) { [double]$Config['expectedMonthlyActiveHoursPerHost'] } else { 730.0 }
    if ($expHrs -le 0 -or $expHrs -gt 744) {
        throw "expectedMonthlyActiveHoursPerHost ($expHrs) must be in (0, 744]."
    }
    $cloud = if ($Config.Contains('cloud') -and $Config['cloud']) { [string]$Config['cloud'] } else { 'commercial' }
    $region = if ($Config.Contains('location') -and $Config['location']) { ([string]$Config['location']).ToLowerInvariant() } elseif ($cloud -eq 'usgov') { 'usgovvirginia' } else { 'eastus2' }
    $vmSize = if ($Config.Contains('virtualMachineSize') -and $Config['virtualMachineSize']) { [string]$Config['virtualMachineSize'] } else { 'Standard_D4ads_v5' }
    $mk = "vm:$vmSize"
    $items = @($RetailSnapshot['items'])
    $vmItem = $items | Where-Object { $_['cloud'] -eq $cloud -and ([string]$_['region']).ToLowerInvariant() -eq $region -and $_['meterKey'] -eq $mk } | Select-Object -First 1
    if ($null -eq $vmItem) {
        $vmItem = $items | Where-Object { $_['cloud'] -eq $cloud -and $_['meterKey'] -eq $mk } | Select-Object -First 1
    }
    $paygHourly = if ($null -ne $vmItem -and $null -ne $vmItem['retailPrice']) { [double]$vmItem['retailPrice'] } else { $null }
    $cr = if ($null -ne $vmItem -and $vmItem -is [System.Collections.IDictionary] -and $vmItem.Contains('commitmentRates') -and $vmItem['commitmentRates'] -is [System.Collections.IDictionary]) { $vmItem['commitmentRates'] } else { @{} }

    $mkModel = {
        param([string]$Id, [string]$Label, $Hourly)
        if ($null -eq $Hourly -or [double]$Hourly -le 0) {
            return [ordered]@{
                id                      = $Id
                label                   = $Label
                hourlyPerHostUsd        = 'unavailable'
                monthly730Usd           = 'unavailable'
                monthlyExpectedHoursUsd = 'unavailable'
                annualUsd               = 'unavailable'
                ceiling744Usd           = 'unavailable'
                breakEvenUtilizationPct = 'unavailable'
            }
        }
        $h = [double]$Hourly
        $isCommit = ($Id -ne 'payg')
        $m730 = [math]::Round($h * 730.0 * $hosts, 2)
        $mExp = if ($isCommit) { $m730 } else { [math]::Round($h * $expHrs * $hosts, 2) }
        $bePct = if ($isCommit -and $null -ne $paygHourly -and $paygHourly -gt 0) { [math]::Round(($h / $paygHourly) * 100.0, 1) } elseif (-not $isCommit) { 100.0 } else { 'unavailable' }
        return [ordered]@{
            id                      = $Id
            label                   = $Label
            hourlyPerHostUsd        = [math]::Round($h, 6)
            monthly730Usd           = $m730
            monthlyExpectedHoursUsd = $mExp
            annualUsd               = [math]::Round($m730 * 12.0, 2)
            ceiling744Usd           = [math]::Round($h * 744.0 * $hosts, 2)
            breakEvenUtilizationPct = $bePct
        }
    }

    $models = @(
        (& $mkModel 'payg' 'PAYG (on-demand)' $paygHourly),
        (& $mkModel 'sp1y' '1-Year Savings Plan' $(if ($cr.Contains('sp1yHourly')) { $cr['sp1yHourly'] } else { $null })),
        (& $mkModel 'sp3y' '3-Year Savings Plan' $(if ($cr.Contains('sp3yHourly')) { $cr['sp3yHourly'] } else { $null })),
        (& $mkModel 'ri1y' '1-Year Reserved Instance' $(if ($cr.Contains('ri1yHourly')) { $cr['ri1yHourly'] } else { $null })),
        (& $mkModel 'ri3y' '3-Year Reserved Instance' $(if ($cr.Contains('ri3yHourly')) { $cr['ri3yHourly'] } else { $null }))
    )

    return [ordered]@{
        schema                            = 'cost-comparison/v1'
        currency                          = 'USD'
        computeBasis                      = 'non-windows-ahub'
        windowsLicenseNote                = 'Windows / M365 license eligibility is separate; Azure Retail Prices API attaches Savings Plans and Reservations only to non-Windows compute meters.'
        sessionHostCount                  = $hosts
        virtualMachineSize                = $vmSize
        cloud                             = $cloud
        region                            = $region
        ceilingHoursPerMonth              = 744
        annualizedHoursPerMonth           = 730
        expectedMonthlyActiveHoursPerHost = $expHrs
        models                            = $models
    }
}

function Get-ExpensiveComponentCallouts {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$RetailSnapshot
    )
    $cloud = if ($Config.Contains('cloud') -and $Config['cloud']) { [string]$Config['cloud'] } else { 'commercial' }
    $items = @($RetailSnapshot['items'])
    $ua = if ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) { $Config['usageAssumptions'] } else { @{} }
    $findPrice = {
        param([string]$MeterKey)
        $m = $items | Where-Object { $_['cloud'] -eq $cloud -and $_['meterKey'] -eq $MeterKey } | Select-Object -First 1
        if ($null -ne $m -and $null -ne $m['retailPrice']) { return [double]$m['retailPrice'] }
        return $null
    }
    $callouts = [System.Collections.Generic.List[object]]::new()
    if ($Config['defaultRouting'] -eq 'nva') {
        $natHr = & $findPrice 'natGateway:Standard'; if ($null -eq $natHr) { $natHr = if ($cloud -eq 'usgov') { 0.054 } else { 0.045 } }
        $pipHr = & $findPrice 'publicIp:Static'; if ($null -eq $pipHr) { $pipHr = 0.006 }
        $dataGb = if ($ua.Contains('natGatewayDataProcessedGb')) { [double]$ua['natGatewayDataProcessedGb'] } else { 0.0 }
        $addedNat = [math]::Round(($natHr + $pipHr) * 730.0 + ($dataGb * 0.045), 2)
        $fwHr = & $findPrice 'firewall:Standard'
        $netDelta = if ($null -ne $fwHr) { [math]::Round(($fwHr * 730.0) - $addedNat, 2) } else { 'unavailable' }
        $callouts.Add([ordered]@{
            component                     = 'Hub Azure Firewall / NVA routing'
            currentSetting                = 'defaultRouting: "nva"'
            recommendedAlternative        = 'defaultRouting: "nat"'
            addedReplacementMonthlyUsd    = $addedNat
            estimatedNetMonthlySavingsUsd = $netDelta
            note                          = "Net delta accounts for added natGateway:Standard (`$$natHr/hr) + publicIp:Static (`$$pipHr/hr) + natGateway:DataProcessed ($dataGb GB), not `$0 egress."
        })
    }
    if ($Config['storageBackend'] -eq 'anf') {
        $callouts.Add([ordered]@{
            component                     = 'Azure NetApp Files 4 TiB pool'
            currentSetting                = 'storageBackend: "anf"'
            recommendedAlternative        = 'storageBackend: "azureFiles"'
            addedReplacementMonthlyUsd    = 'varies-by-provisioned-gb'
            estimatedNetMonthlySavingsUsd = 'unavailable'
            note                          = 'ANF minimum 4 TiB pool is omitted from snapshot so Step 2 surfaces its unknown mandatory ceiling fail-closed.'
        })
    }
    if ($Config['deployDDoSNetworkProtection'] -eq $true) {
        $callouts.Add([ordered]@{
            component                     = 'DDoS Network Protection'
            currentSetting                = 'deployDDoSNetworkProtection: true'
            recommendedAlternative        = 'deployDDoSNetworkProtection: false'
            addedReplacementMonthlyUsd    = 0
            estimatedNetMonthlySavingsUsd = 'unavailable'
            note                          = 'DDoS Network Protection carries a high fixed monthly floor (~$2,000+/mo; omitted from snapshot fail-closed).'
        })
    }
    if ($Config['keyManagementDisks'] -eq 'CustomerManagedHSM') {
        $isAutoCallout = ([string]$Config['path'] -eq 'automated')
        $noteText = if ($isAutoCallout) {
            'Switch to CustomerManaged (Key Vault key, $0 Managed HSM overrun; note keyVaults.bicep:134 forces Key Vault purge protection when deployDiskEncryptionSet is true or fslogixKeyManagementStorage contains CustomerManaged). Path "automated" forbids pure PlatformManaged in pinned Azure/FederalAVD automatedHostPool.bicep.'
        } else {
            'Switch to PlatformManaged on standard/poc paths to avoid Managed HSM hourly and soft-delete retention billing.'
        }
        $callouts.Add([ordered]@{
            component                     = 'Azure Key Vault Managed HSM'
            currentSetting                = 'keyManagementDisks: "CustomerManagedHSM"'
            recommendedAlternative        = if ($isAutoCallout) { 'keyManagementDisks: "CustomerManaged"' } else { 'keyManagementDisks: "PlatformManaged"' }
            addedReplacementMonthlyUsd    = 0
            estimatedNetMonthlySavingsUsd = 'unavailable'
            note                          = $noteText
        })
    }
    $bCnt = if ($ua.Contains('bastionCount')) { [double]$ua['bastionCount'] } else { 0.0 }
    if ($bCnt -gt 0) {
        $callouts.Add([ordered]@{
            component                     = 'Azure Bastion Standard/Premium'
            currentSetting                = "usageAssumptions.bastionCount: $bCnt"
            recommendedAlternative        = 'usageAssumptions.bastionCount: 0'
            addedReplacementMonthlyUsd    = 0
            estimatedNetMonthlySavingsUsd = 'unavailable'
            note                          = 'Disable hub Bastion via usageAssumptions.bastionCount: 0 or external hub policy (never enableHelperVm, which controls helperVm:Standard_D2ads_v5).'
        })
    }
    return @($callouts)
}

function New-PricingCalculatorCsv {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns an in-memory CSV string; no system state mutation.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$RetailSnapshot
    )
    $cmp = Get-CostComparison5Model -Config $Config -RetailSnapshot $RetailSnapshot
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('Category,Item,Cloud,Region,Basis,HoursPerMonth,Units,MonthlyUsd,Notes')
    foreach ($m in $cmp.models) {
        $cells = @(
            'Compute-5Model',
            [string]$m.label,
            [string]$cmp.cloud,
            [string]$cmp.region,
            [string]$cmp.computeBasis,
            [string]$cmp.annualizedHoursPerMonth,
            [string]$cmp.sessionHostCount,
            [string]$m.monthly730Usd,
            "ExpectedHrs=$($cmp.expectedMonthlyActiveHoursPerHost); Ceiling744=$($m.ceiling744Usd); BreakEvenPct=$($m.breakEvenUtilizationPct)"
        )
        $lines.Add((($cells | ForEach-Object { ConvertTo-SafeCsvCell -Value $_ }) -join ','))
    }
    if ($Config.Contains('diskSku') -and -not [string]::IsNullOrWhiteSpace([string]$Config['diskSku'])) {
        $ds = [string]$Config['diskSku']
        $note = if ($ds -eq 'Standard_LRS') { 'Retires 2028-09-08; auto-converts to Standard SSD (higher recurring spend)' } else { 'Current supported OS disk tier' }
        $cells = @('OSDisk', $ds, [string]$cmp.cloud, [string]$cmp.region, 'managed-disk', '730', [string]$cmp.sessionHostCount, 'lookup', $note)
        $lines.Add((($cells | ForEach-Object { ConvertTo-SafeCsvCell -Value $_ }) -join ','))
    }
    return ($lines -join "`n") + "`n"
}

function New-CostComparisonJson {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns an in-memory JSON string; no system state mutation.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$RetailSnapshot
    )
    $cmp = Get-CostComparison5Model -Config $Config -RetailSnapshot $RetailSnapshot
    $cmp['expensiveComponentCallouts'] = @(Get-ExpensiveComponentCallouts -Config $Config -RetailSnapshot $RetailSnapshot)
    return (ConvertTo-AvdJcsJson -Value $cmp) + "`n"
}

function New-ExecutiveSummaryMarkdown {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns an in-memory Markdown string; no system state mutation.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$RetailSnapshot
    )
    $cmp = Get-CostComparison5Model -Config $Config -RetailSnapshot $RetailSnapshot
    $callouts = @(Get-ExpensiveComponentCallouts -Config $Config -RetailSnapshot $RetailSnapshot)
    $clean = { param([string]$s) (($s -replace '[\x00-\x1f\x7f]', ' ').Trim()) }
    $pathVal = & $clean ([string]($(if ($Config.Contains('path')) { $Config['path'] } else { 'standard' })))
    $topoVal = & $clean ([string]($(if ($Config.Contains('subscriptionTopology')) { $Config['subscriptionTopology'] } else { 'single-sub' })))
    $diskVal = & $clean ([string]($(if ($Config.Contains('diskSku')) { $Config['diskSku'] } else { 'Premium_LRS' })))
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Executive Summary - AVD Deployment Estimate')
    $lines.Add('')
    $lines.Add('> Generated locally by avd-ops `/deploy/`. Zero credentials; personal/community research output, verify rates before purchase.')
    $lines.Add('')
    $lines.Add('## Architecture Summary')
    $lines.Add('')
    $lines.Add("- **Path:** ``$pathVal``")
    $lines.Add("- **Cloud / Region:** ``$($cmp.cloud)`` / ``$($cmp.region)``")
    $lines.Add("- **Topology:** ``$topoVal``")
    $lines.Add("- **Session Hosts:** $($cmp.sessionHostCount) x ``$($cmp.virtualMachineSize)``")
    $lines.Add('- **Compute Basis:** `non-windows-ahub` (Windows / M365 license eligibility is separate)')
    $lines.Add("- **OS Disk SKU:** ``$diskVal``")
    $lines.Add('')
    $lines.Add('## 5-Model Compute Comparison (Non-Windows / AHUB)')
    $lines.Add('')
    $lines.Add('- **Spend-ceiling gate (24x7 worst case):** `744` hrs/mo')
    $lines.Add('- **Annualized comparison basis:** `730` hrs/mo (`8760 / 12`)')
    $lines.Add("- **Expected active hours/host/month:** ``$($cmp.expectedMonthlyActiveHoursPerHost)`` hrs/mo")
    $lines.Add('')
    $lines.Add('| Model | Hourly / Host (USD) | Monthly @ 730 hrs | Monthly @ Expected Hrs | Annual (USD) | Ceiling @ 744 hrs | Break-even Util % |')
    $lines.Add('|---|---:|---:|---:|---:|---:|---:|')
    foreach ($m in $cmp.models) {
        $lines.Add("| $($m.label) | $($m.hourlyPerHostUsd) | $($m.monthly730Usd) | $($m.monthlyExpectedHoursUsd) | $($m.annualUsd) | $($m.ceiling744Usd) | $($m.breakEvenUtilizationPct) |")
    }
    if ($callouts.Count -gt 0) {
        $lines.Add('')
        $lines.Add('## Expensive-Component Callouts')
        $lines.Add('')
        foreach ($c in $callouts) {
            $lines.Add("- **$($c.component):** ``$($c.currentSetting)`` -> ``$($c.recommendedAlternative)`` (net delta: ``$($c.estimatedNetMonthlySavingsUsd)``). $($c.note)")
        }
    }
    $lines.Add('')
    $lines.Add('## Key Risks')
    $lines.Add('')
    $lines.Add('- Stand-alone Azure Retail Prices exclude Windows/M365 license entitlement and EA/MCA discounts.')
    $lines.Add('- Committed SP/RI terms assume steady utilization above break-even %; verify pooled schedules before committing.')
    if ($diskVal -eq 'Standard_LRS') {
        $lines.Add('- Standard HDD OS disks (`Standard_LRS`) retire September 8, 2028 and auto-convert to Standard SSD, increasing recurring monthly OS disk spend.')
    }
    return ($lines -join "`n") + "`n"
}

function New-DeployWorkflowYaml {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns an in-memory YAML string; no system state mutation.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Config)
    $refSha = if ($Config.Contains('federalAvdRef') -and $Config['federalAvdRef']) { [string]$Config['federalAvdRef'] } else { '83fd7b29e25311a0761f48c06b45209946de55cf' }
    if ($refSha -notmatch '^[0-9a-fA-F]{40}$') { throw "federalAvdRef must be a 40-character SHA; got '$refSha'." }
    $refSha = $refSha.ToLowerInvariant()
    $yaml = @'
# Generated by avd-ops Wave 1 (ADR 0072). PRIVATE REPOSITORY ONLY.
# Never commit deploy-config.json, C37 bindings, networking.parameters.json, or DEPLOYMENT-GUIDE.md to a public repo.
name: Deploy FederalAVD (Two-Job OIDC)

on:
  workflow_dispatch:
    inputs:
      go_batch_ref:
        description: "Exact owner spend approval (e.g. go batch lab-01 $120.00)"
        required: true
        type: string
      teardown_deadline_utc:
        description: "UTC teardown deadline ISO-8601 timestamp"
        required: true
        type: string
      confirm_hsm_soft_delete_billing:
        description: "Acknowledge Managed HSM soft-delete retention billing when active"
        required: false
        default: false
        type: boolean

permissions: {}

concurrency:
  group: federalavd-deploy-${{ github.ref }}
  cancel-in-progress: false

jobs:
  plan:
    name: Plan (Read-Only SP + What-If)
    runs-on: ubuntu-latest
    environment: avd-plan
    permissions:
      id-token: write
      contents: read
    steps:
      - name: Checkout deployment repo
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false

      - name: Checkout pinned Azure/FederalAVD
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          repository: Azure/FederalAVD
          ref: __REF_SHA__
          path: vendor/FederalAVD
          persist-credentials: false

      - name: Verify Azure/FederalAVD origin and cleanliness (ADR 0064 S3)
        shell: bash
        env:
          EXPECTED_SHA: __REF_SHA__
        run: |
          set -euo pipefail
          cd vendor/FederalAVD
          ACTUAL_SHA="$(git rev-parse HEAD)"
          test "$ACTUAL_SHA" = "$EXPECTED_SHA"
          test -z "$(git status --porcelain)"

      - name: Azure OIDC login (avd-plan read-only SP)
        uses: azure/login@7184910d9eb2b1c5e48f7073824a90609bb9b6d6 # v2.3.1
        with:
          client-id: ${{ secrets.AVD_PLAN_CLIENT_ID }}
          tenant-id: ${{ secrets.AVD_TENANT_ID }}
          subscription-id: ${{ secrets.AVD_TARGET_SUBSCRIPTION_ID }}
          enable-AzPSSession: true

      - name: Run offline estimate + what-if and hash inert parameters
        shell: pwsh
        env:
          TEARDOWN_DEADLINE_UTC: ${{ inputs.teardown_deadline_utc }}
        run: |
          $ErrorActionPreference = 'Stop'
          ./scripts/deploy/Invoke-FederalAvdDeploy.ps1 -ConfigPath ./deploy-config.json -EstimateOnly -OutputPath ./plan-out
          Get-FileHash -Algorithm SHA256 ./plan-out/*.json | Format-Table -AutoSize | Out-String | Add-Content -Path $env:GITHUB_STEP_SUMMARY

      - name: Upload SHA-256-verified plan artifact
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: federalavd-plan-artifact
          path: plan-out/
          retention-days: 7

  deploy:
    name: Deploy (Environment Approval Gate)
    needs: plan
    runs-on: ubuntu-latest
    environment: avd-deploy-approval
    permissions:
      id-token: write
      contents: read
    steps:
      - name: Checkout deployment repo
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false

      - name: Download plan artifact
        uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: federalavd-plan-artifact
          path: plan-out/

      - name: Azure OIDC login (avd-deploy-approval SP)
        uses: azure/login@7184910d9eb2b1c5e48f7073824a90609bb9b6d6 # v2.3.1
        with:
          client-id: ${{ secrets.AVD_DEPLOY_CLIENT_ID }}
          tenant-id: ${{ secrets.AVD_TENANT_ID }}
          subscription-id: ${{ secrets.AVD_TARGET_SUBSCRIPTION_ID }}
          enable-AzPSSession: true

      - name: Execute unattended deploy harness with spend gate parity
        shell: pwsh
        env:
          GO_BATCH_REF: ${{ inputs.go_batch_ref }}
          TEARDOWN_DEADLINE_UTC: ${{ inputs.teardown_deadline_utc }}
          CONFIRM_HSM: ${{ inputs.confirm_hsm_soft_delete_billing }}
        run: |
          $ErrorActionPreference = 'Stop'
          $est = Get-Content -Raw ./plan-out/written-cost-estimate.json | ConvertFrom-Json
          $splat = @{
            ConfigPath            = './deploy-config.json'
            Unattended            = $true
            ApproveEstimate       = [double]$est.totalCeilingUsd
            ApproveEstimateDigest = [string]$est.estimateDigest
            GoBatchRef            = $env:GO_BATCH_REF
            OutputPath            = './deploy-out'
          }
          if ($env:CONFIRM_HSM -eq 'true') { $splat.ConfirmManagedHsmSoftDeleteBilling = $true }
          ./scripts/deploy/Invoke-FederalAvdDeploy.ps1 @splat
'@
    return $yaml.Replace('__REF_SHA__', $refSha) + "`n"
}

function New-OidcBootstrapChecklist {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns an in-memory Markdown string; no system state mutation.')]
    [CmdletBinding()]
    param()
    return @'
# OIDC Bootstrap Checklist (GitHub Actions Two-Job Deploy)

> **PRIVATE REPOSITORY MANDATE:** Store this workflow and any `deploy-config.json`, C37 binding, `networking.parameters.json`, or `DEPLOYMENT-GUIDE.md` strictly in a **private repository** with `.gitignore` and secret/push protection enabled. **NEVER** commit those files to a public repository.

## 1. Create two separate Entra ID app registrations (no shared SP)

- **Plan identity (`avd-plan`):**
  - Federated credential subject: `repo:<org>/<repo>:environment:avd-plan`
  - RBAC: `Reader` + `Microsoft.Resources/deployments/whatIf/action` only.
- **Deploy identity (`avd-deploy-approval`):**
  - Federated credential subject: `repo:<org>/<repo>:environment:avd-deploy-approval`
  - RBAC: Least-privilege deployment scope with **Azure RBAC ABAC conditions** constraining `Microsoft.Authorization/roleAssignments/write` to approved role definition IDs and scopes.

## 2. Key Vault RBAC & secret hygiene (ADR 0064 S4)

- Keep committed `.parameters.json` files strictly inert (**zero `reference.keyVault` entries**).
- Grant `Key Vault Secrets User` to the deploy identity for runtime retrieval (never print or write secrets to disk).

## 3. GitHub Environment protections

- Configure `avd-plan` and `avd-deploy-approval` restricted strictly to the **default branch**.
- Note: Required reviewers on private repositories depend on GitHub plan tier; verify your org plan supports Environment required reviewers before relying on UI approvals.
- Configure repository secrets without committing IDs: `AVD_TENANT_ID`, `AVD_TARGET_SUBSCRIPTION_ID`, `AVD_PLAN_CLIENT_ID`, `AVD_DEPLOY_CLIENT_ID`.
'@ + "`n"
}

function New-DeploymentGuideMarkdown {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns an in-memory Markdown string; no system state mutation.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [System.Collections.IDictionary]$RetailSnapshot
    )
    $topo = if ($Config.Contains('subscriptionTopology') -and $Config['subscriptionTopology']) { [string]$Config['subscriptionTopology'] } else { 'single-sub' }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# AVD Deployment Guide')
    $lines.Add('')
    $lines.Add('> **PRIVATE REPOSITORY MANDATE:** Never commit `deploy-config.json`, C37 bindings, `networking.parameters.json`, or this `DEPLOYMENT-GUIDE.md` to a public repository. Keep local copies inside a private repo with `.gitignore` and push protection enabled.')
    $lines.Add('')
    $lines.Add('## 1. Subscription Topology & Least-Privilege RBAC (C2)')
    $lines.Add('')
    $lines.Add("- **Selected topology:** ``$topo``")
    $lines.Add('- **Landing-Zone subscription:** Deployment write scope with Azure RBAC **ABAC conditions** constraining `Microsoft.Authorization/roleAssignments/write`.')
    $lines.Add('- **Connectivity / Management subscriptions (ALZ 3-sub):** `Reader` plus a **zone-scoped custom role** granting only `Microsoft.Network/privateDnsZones/virtualNetworkLinks/read` and `/write` (and `Microsoft.Network/virtualNetworks/subnets/join/action` only where required) -- **never** broad `Private DNS Zone Contributor`.')
    $lines.Add('')
    $lines.Add('## 2. Inspectable CIDR Allocation Table (A4)')
    $lines.Add('')
    if ($Config.Contains('vnetAddressPrefix') -and (Test-Rfc1918Cidr -Cidr ([string]$Config['vnetAddressPrefix']))) {
        $plan = Get-GreenfieldSubnetPlan -Config $Config
        $lines.Add("VNet: ``$($plan.vnetAddressPrefix)`` (``FederalAVD`` ``networking.bicep`` accepts **only** ``hosts``, ``privateEndpoints``, and ``functionApp`` purposes).")
        $lines.Add('')
        $lines.Add('| Subnet | CIDR | Purpose | Managed By | Notes |')
        $lines.Add('|---|---|---|---|---|')
        foreach ($s in $plan.allSubnets) {
            $lines.Add("| ``$($s.name)`` | ``$($s.addressPrefix)`` | ``$($s.purpose)`` | ``$($s.managedBy)`` | $($s.note) |")
        }
    }
    elseif ($Config.Contains('existingSubnetPrefix') -and (Test-Rfc1918Cidr -Cidr ([string]$Config['existingSubnetPrefix']))) {
        $shc = if ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 2 }
        $hc = if ($Config['path'] -eq 'automated' -or $Config['enableHelperVm'] -eq $true) { 1 } else { 0 }
        $cap = Test-BrownfieldSubnetCapacity -SubnetPrefix ([string]$Config['existingSubnetPrefix']) -SessionHostCount $shc -HelperCount $hc -UsedIps 0
        $lines.Add("- **Brownfield subnet:** ``$($cap.subnetPrefix)`` -- available IPs (offline ``usedIps=0``): ``$($cap.availableIps)``, required: ``$($cap.requiredIps)``, sufficient: ``$($cap.sufficient)``.")
        $lines.Add("- $($cap.note)")
    }
    else {
        $lines.Add('No `vnetAddressPrefix` or `existingSubnetPrefix` specified in `deploy-config`.')
    }
    if ($null -ne $RetailSnapshot) {
        $callouts = @(Get-ExpensiveComponentCallouts -Config $Config -RetailSnapshot $RetailSnapshot)
        if ($callouts.Count -gt 0) {
            $lines.Add('')
            $lines.Add('## 3. Expensive-Component Callouts (A5)')
            $lines.Add('')
            foreach ($c in $callouts) {
                $lines.Add("- **$($c.component):** ``$($c.currentSetting)`` -> ``$($c.recommendedAlternative)`` ($($c.note))")
            }
        }
    }
    $lines.Add('')
    $lines.Add('## 4. PoC -> Pilot -> Production Delta Table')
    $lines.Add('')
    $lines.Add('| Control / Setting | PoC | Pilot | Production | Config Key / Value |')
    $lines.Add('|---|---|---|---|---|')
    $lines.Add('| Subscription blast-radius isolation | Single sub | Single or ALZ 3-sub | ALZ 3-sub split | `subscriptionTopology: "alz-three-sub"` |')
    $lines.Add('| Egress inspection | NAT Gateway | NAT or hub Firewall | Hub Firewall / NVA | `defaultRouting: "nva"` |')
    $lines.Add('| Disk encryption key mgmt | PlatformManaged | PlatformManaged / CustomerManaged / HSM | CustomerManaged / CustomerManagedHSM | `keyManagementDisks: "CustomerManaged"` (Automated lab) / `"CustomerManagedHSM"` (prod) |')
    $lines.Add('| OS disk tier | StandardSSD_LRS | StandardSSD_LRS | Premium_LRS (avoid Standard_LRS) | `diskSku: "Premium_LRS"` |')
    $lines.Add('| Key Vault purge protection | False (lab only) | True | True | `keyVaultEnablePurgeProtection: true` |')
    $lines.Add('| DDoS Network Protection | Off | Optional | Evaluate by risk | `deployDDoSNetworkProtection: true` |')
    $lines.Add('| Bastion host access | Off | Hub policy | Hub policy | `usageAssumptions.bastionCount: 0` |')
    $lines.Add('| Monitoring / Log Analytics | Optional | Enabled | Enabled + retention | `enableMonitoring: true` |')
    $lines.Add('')
    $lines.Add('## 5. Teardown & Lifecycle Reminder')
    $lines.Add('')
    $lines.Add('- Always run **Step 7 teardown** (`Invoke-FederalAvdDeploy.ps1 -Teardown`) before `teardownDeadlineUtc` so no meter stays running.')
    $lines.Add('- Wave 2 adds checkpoint-scoped `-Pause` / `-Resume` lifecycle controls for temporary lab hibernation.')
    return ($lines -join "`n") + "`n"
}

function ConvertTo-ByoDeployerHandoff {
    <#
    .SYNOPSIS
    Builds and schema-validates a canonical Option 1 byo-deployer-handoff/v1 payload from a validated C19 avd-intake/v2 dictionary.

    .PARAMETER C19
    Validated C19 avd-intake/v2 dictionary.

    .PARAMETER HostPlacement
    Normalized non-Azure host placement (azure-local, avd-hybrid, or mixed).

    .PARAMETER ProfileStorageType
    Normalized profile storage type (azure-files, anf, or local-smb).

    .PARAMETER Cloud
    Resolved target cloud (commercial or usgov).

    .PARAMETER Connectivity
    Resolved connectivity posture (connected or intermittent; L3 disconnected rejected).

    .PARAMETER RepoRoot
    Optional repository root path override for contract/schema resolution.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$C19,
        [Parameter(Mandatory)][ValidateSet('azure-local', 'avd-hybrid', 'mixed')][string]$HostPlacement,
        [Parameter(Mandatory)][ValidateSet('azure-files', 'anf', 'local-smb')][string]$ProfileStorageType,
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$Cloud,
        [Parameter(Mandatory)][ValidateSet('connected', 'intermittent')][string]$Connectivity,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    if ($null -eq $bundle.ByoHandoffSchema) {
        throw "Missing required schema 'byo-deployer-handoff.schema.json' under '$($bundle.DeployDir)'."
    }
    $contract = $bundle.Contract
    $byoCat = $contract['byoDeployerHandoff']

    $reasonMap = @{
        'azure-local' = @{
            Code = 'azure-local-byo-required'
            Text = 'Option 1 BYO-Deployer handoff: Azure/FederalAVD v1 templates target Azure IaaS only; deploy Azure Local (L1/L2) via external BYO tooling (L3 disconnected excluded).'
        }
        'avd-hybrid'  = @{
            Code = 'avd-hybrid-byo-required'
            Text = 'Option 1 BYO-Deployer handoff: Azure/FederalAVD v1 templates target Azure IaaS only; onboard AVD Hybrid hosts via external BYO tooling and Azure Arc.'
        }
        'mixed'       = @{
            Code = 'mixed-placement-byo-required'
            Text = 'Option 1 BYO-Deployer handoff: mixed hostPlacement pools require splitting into homogeneous pools and external BYO deployment.'
        }
    }
    $rInfo = $reasonMap[$HostPlacement]
    $interrogation = $C19['interrogation']

    $idConstraints = [string]$C19['identityConstraints']
    if ($idConstraints -cnotin @('entra-only', 'hybrid-ad', 'entra-ds', 'undecided')) {
        throw "Unsupported identityConstraints '$idConstraints' for BYO handoff."
    }

    $learnLinks = @($contract['learnLinks'] | ForEach-Object { [string]$_ })
    $billingList = [System.Collections.Generic.List[object]]::new()
    foreach ($b in @($byoCat['billingDisclosures'])) {
        $entry = [ordered]@{
            id            = [string]$b['id']
            area          = [string]$b['area']
            pricingStatus = [string]$b['pricingStatus']
            note          = [string]$b['note']
        }
        if ($b.Contains('manualCeilingUsd') -and $null -ne $b['manualCeilingUsd']) {
            $entry['manualCeilingUsd'] = [double]$b['manualCeilingUsd']
        }
        $billingList.Add($entry)
    }

    $teardownList = [System.Collections.Generic.List[object]]::new()
    foreach ($t in @($byoCat['teardownDisclosures'])) {
        $teardownList.Add([ordered]@{
            id     = [string]$t['id']
            item   = [string]$t['item']
            detail = [string]$t['detail']
        })
    }

    $checklist = [System.Collections.Generic.List[object]]::new()
    foreach ($c in @($byoCat['arcOnboardingChecklist'])) {
        $checklist.Add([ordered]@{
            id       = [string]$c['id']
            plane    = [string]$c['plane']
            step     = [string]$c['step']
            required = [bool]$c['required']
        })
    }

    $handoff = [ordered]@{
        schema                 = 'byo-deployer-handoff/v1'
        deployerContract       = 'none'
        estate                 = [string]$C19['estate']
        answeredOn             = [string]$C19['answeredOn']
        hostPlacement          = $HostPlacement
        cloud                  = $Cloud
        connectivity           = $Connectivity
        identityConstraints    = $idConstraints
        profileStorageType     = $ProfileStorageType
        reasonCode             = [string]$rInfo.Code
        reason                 = [string]$rInfo.Text
        interrogation          = [ordered]@{
            ruleSetSha256     = [string]$interrogation['ruleSetSha256']
            designFingerprint = [string]$interrogation['designFingerprint']
            status            = 'aligned'
            costGuardOutcome  = [string]$interrogation['costGuardOutcome']
        }
        learnLinks             = $learnLinks
        billingDisclosures     = @($billingList.ToArray())
        teardownDisclosures    = @($teardownList.ToArray())
        arcOnboardingChecklist = @($checklist.ToArray())
        redactionStatus        = 'public-redacted'
    }

    [void](Test-DeployJsonSchema -Data $handoff -Schema $bundle.ByoHandoffSchema -ThrowOnError)
    return $handoff
}

#endregion

#region Wave 2 (ADR 0072): A6 Two-Tier Brownfield Pre-Flight & A7 Checkpoint-Scoped Lifecycle

function Test-NsgPortMatch {
    param(
        [int]$TargetPort,
        $Rule
    )
    $portSpecs = [System.Collections.Generic.List[string]]::new()
    if ($Rule.PSObject.Properties['DestinationPortRanges'] -and $null -ne $Rule.DestinationPortRanges) {
        foreach ($pr in @($Rule.DestinationPortRanges)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$pr)) { $portSpecs.Add(([string]$pr).Trim()) }
        }
    }
    if ($Rule.PSObject.Properties['DestinationPortRange'] -and $null -ne $Rule.DestinationPortRange) {
        foreach ($pr in @($Rule.DestinationPortRange)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$pr)) { $portSpecs.Add(([string]$pr).Trim()) }
        }
    }
    if ($portSpecs.Count -eq 0) { return @{ Matched = $false; IsExplicitPort = $false } }
    $isWildcardOnly = $true
    $matched = $false
    foreach ($spec in $portSpecs) {
        if ($spec -eq '*') {
            $matched = $true
            continue
        }
        $isWildcardOnly = $false
        if ($spec -match '\A(\d{1,5})\z') {
            if ([int]$Matches[1] -eq $TargetPort) { $matched = $true }
        }
        elseif ($spec -match '\A(\d{1,5})-(\d{1,5})\z') {
            $lo = [int]$Matches[1]
            $hi = [int]$Matches[2]
            if ($TargetPort -ge $lo -and $TargetPort -le $hi) { $matched = $true }
        }
    }
    return @{ Matched = $matched; IsExplicitPort = ($matched -and -not $isWildcardOnly) }
}

function Test-NsgPrefixMatch {
    param(
        [string[]]$CandidateValues,
        [string]$SubnetPrefix,
        [string[]]$AllowedServiceTags
    )
    $vals = [System.Collections.Generic.List[string]]::new()
    foreach ($cv in @($CandidateValues)) {
        if (-not [string]::IsNullOrWhiteSpace($cv)) { $vals.Add($cv.Trim()) }
    }
    if ($vals.Count -eq 0) { return $false }

    $subnetParsed = if (-not [string]::IsNullOrWhiteSpace($SubnetPrefix)) { ConvertFrom-Ipv4CidrStrict -Cidr $SubnetPrefix } else { $null }
    foreach ($v in $vals) {
        if ($v -in @('*', '0.0.0.0/0')) { return $true }
        foreach ($tag in $AllowedServiceTags) {
            if ($v -ieq $tag) { return $true }
        }
        if ($null -ne $subnetParsed) {
            $ruleCidr = ConvertFrom-Ipv4CidrStrict -Cidr $v
            if ($null -ne $ruleCidr) {
                $rStart = $ruleCidr.addr
                $rEnd = $rStart + $ruleCidr.size - 1
                $sStart = $subnetParsed.addr
                $sEnd = $sStart + $subnetParsed.size - 1
                if ($sStart -le $rEnd -and $rStart -le $sEnd) { return $true }
            }
        }
    }
    return $false
}

function Test-BrownfieldSubnetPreflight {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)][hashtable]$PinnedContexts,
        [hashtable]$ReadOnlyContexts = @{},
        [switch]$FailOnMissingVnet,
        [switch]$RequireShortpath,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $notices = [System.Collections.Generic.List[string]]::new()

    $subnetId = if ($Config.Contains('existingSubnetResourceId')) { [string]$Config['existingSubnetResourceId'] } else { '' }
    if ([string]::IsNullOrWhiteSpace($subnetId)) {
        $errors.Add('existingSubnetResourceId is required for brownfield subnet preflight.')
        return [pscustomobject]@{ Passed = $false; Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Notices = @($notices.ToArray()) }
    }

    $approvedSubs = [string[]]@($Config['approvedSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $roSubs = [string[]]@(if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
        $Config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    $allowedSubs = [string[]]@($approvedSubs + $roSubs)

    $parsedSub = $null
    try {
        $parsedSub = Test-ArmResourceIdSemantic -ResourceId $subnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks/subnets' -ApprovedSubscriptions $allowedSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    }
    catch {
        $errors.Add($_.Exception.Message)
        return [pscustomobject]@{ Passed = $false; Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Notices = @($notices.ToArray()) }
    }

    if ($roSubs | Where-Object { $_ -ieq $parsedSub.SubscriptionId }) {
        $joinNotice = "Brownfield subnet subscription '$($parsedSub.SubscriptionId)' is in readOnlyPlatformSubscriptions; deploying session hosts requires Microsoft.Network/virtualNetworks/subnets/join/action."
        $notices.Add($joinNotice)
        $warnings.Add($joinNotice)
    }

    $vnetId = if ($subnetId -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.Network/virtualNetworks/([^/]+))/subnets/([^/]+)\z') {
        $Matches[1]
    } else { '' }
    $vnetName = if ($subnetId -match '/virtualNetworks/([^/]+)/subnets/([^/]+)\z') { $Matches[1] } else { '' }
    $subnetName = $parsedSub.ResourceName

    $vnetCtx = Get-ContextForSubscription -SubscriptionId $parsedSub.SubscriptionId -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
    if ($null -eq $vnetCtx) {
        $errors.Add("Missing pinned or read-only context for brownfield subnet subscription '$($parsedSub.SubscriptionId)'.")
        return [pscustomobject]@{ Passed = $false; Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Notices = @($notices.ToArray()) }
    }

    $vnetObj = $null
    try {
        $vnetObj = Get-AzVirtualNetwork -ResourceGroupName $parsedSub.ResourceGroupName -Name $vnetName -DefaultProfile $vnetCtx -ErrorAction SilentlyContinue
    }
    catch {
        $vnetObj = $null
    }

    if ($null -eq $vnetObj) {
        $missMsg = "Brownfield VNet '$vnetName' in RG '$($parsedSub.ResourceGroupName)' could not be retrieved."
        if ($FailOnMissingVnet) { $errors.Add($missMsg) } else { $warnings.Add($missMsg) }
        return [pscustomobject]@{ Passed = ($errors.Count -eq 0); Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Notices = @($notices.ToArray()) }
    }

    $sn = @($vnetObj.Subnets) | Where-Object {
        $null -ne $_ -and (
            ($_.PSObject.Properties['Id'] -and [string]$_.Id -ieq $subnetId) -or
            ($_.PSObject.Properties['Name'] -and [string]$_.Name -ieq $subnetName)
        )
    } | Select-Object -First 1

    if ($null -eq $sn) {
        $snMissMsg = "Brownfield subnet '$subnetName' not found in VNet '$vnetName'."
        if ($FailOnMissingVnet) { $errors.Add($snMissMsg) } else { $warnings.Add($snMissMsg) }
        return [pscustomobject]@{ Passed = ($errors.Count -eq 0); Errors = @($errors.ToArray()); Warnings = @($warnings.ToArray()); Notices = @($notices.ToArray()) }
    }

    # 1. Delegations check
    $delegations = @(if ($sn.PSObject.Properties['Delegations'] -and $null -ne $sn.Delegations) {
        $sn.Delegations | Where-Object { $null -ne $_ -and (($_.PSObject.Properties['ServiceName'] -and -not [string]::IsNullOrWhiteSpace([string]$_.ServiceName)) -or ($_ -is [string] -and -not [string]::IsNullOrWhiteSpace($_))) }
    })
    foreach ($del in $delegations) {
        $svcName = if ($del.PSObject.Properties['ServiceName']) { [string]$del.ServiceName } else { [string]$del }
        if (-not [string]::IsNullOrWhiteSpace($svcName)) {
            $errors.Add("Brownfield subnet '$subnetName' carries incompatible delegation '$svcName'; AVD session host subnets must not be delegated.")
        }
    }

    # 2. Unified Live IP Capacity Check
    $snPrefix = if ($sn.PSObject.Properties['AddressPrefix'] -and -not [string]::IsNullOrWhiteSpace([string]$sn.AddressPrefix)) {
        @($sn.AddressPrefix)[0]
    }
    elseif ($sn.PSObject.Properties['AddressPrefixes'] -and $null -ne $sn.AddressPrefixes) {
        @($sn.AddressPrefixes)[0]
    }
    else { '' }

    $pathKey = [string]$Config['path']
    $hosts = if ($pathKey -eq 'poc' -and $Config['deployFSLogixStorage'] -ne $false) { 2 } elseif ($Config.Contains('sessionHostCount') -and $null -ne $Config['sessionHostCount']) { [int]$Config['sessionHostCount'] } else { 1 }
    $helpers = if ($pathKey -eq 'automated' -or $Config['enableHelperVm'] -eq $true) { 1 } else { 0 }
    $usedIps = $(if ($sn.PSObject.Properties['IpConfigurations'] -and $null -ne $sn.IpConfigurations) { @($sn.IpConfigurations).Count } else { 0 }) +
               $(if ($sn.PSObject.Properties['IpAllocations'] -and $null -ne $sn.IpAllocations) { @($sn.IpAllocations).Count } else { 0 })

    if (-not [string]::IsNullOrWhiteSpace([string]$snPrefix)) {
        try {
            $cap = Test-BrownfieldSubnetCapacity -SubnetPrefix ([string]$snPrefix) -SessionHostCount $hosts -HelperCount $helpers -UsedIps $usedIps
            if (-not $cap.sufficient) {
                $errors.Add("Insufficient IP headroom in brownfield subnet '$subnetName' ($($cap.subnetPrefix)): available=$($cap.availableIps) (used=$($cap.usedIps)), required=$($cap.requiredIps).")
            }
        }
        catch {
            $warnings.Add("Unable to evaluate brownfield subnet IP capacity for '$subnetName': $($_.Exception.Message)")
        }
    }

    # Helper to extract subscription/RG/name from cross-sub resource IDs without throwing
    $isSubAllowed = {
        param([string]$SubCandidate)
        return (@($allowedSubs | Where-Object { $_ -ieq $SubCandidate }).Count -gt 0)
    }

    # 3. Attached NSG Outbound Rule Inspection
    $nsgId = if ($sn.PSObject.Properties['NetworkSecurityGroup'] -and $null -ne $sn.NetworkSecurityGroup -and $sn.NetworkSecurityGroup.PSObject.Properties['Id']) {
        [string]$sn.NetworkSecurityGroup.Id
    } else { '' }

    if (-not [string]::IsNullOrWhiteSpace($nsgId)) {
        $nicNsgCaveat = 'Tier 1 inspects subnet-attached NSG only; NIC-level NSGs are not evaluated in Tier 1.'
        $notices.Add($nicNsgCaveat)
        $warnings.Add($nicNsgCaveat)
        if ($nsgId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/networkSecurityGroups/([^/]+)\z') {
            $nsgSub = $Matches[1]; $nsgRg = $Matches[2]; $nsgName = $Matches[3]
            if (-not (& $isSubAllowed $nsgSub)) {
                $warnings.Add("Attached NSG '$nsgName' resides in subscription '$nsgSub' outside approvedSubscriptions/readOnlyPlatformSubscriptions; NSG inspection skipped.")
            }
            else {
                $nsgCtx = Get-ContextForSubscription -SubscriptionId $nsgSub -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
                if ($null -eq $nsgCtx) {
                    $warnings.Add("Missing context for attached NSG subscription '$nsgSub'; NSG inspection skipped.")
                }
                else {
                    try {
                        $nsgObj = Get-AzNetworkSecurityGroup -ResourceGroupName $nsgRg -Name $nsgName -DefaultProfile $nsgCtx -ErrorAction Stop
                        if ($null -ne $nsgObj) {
                            $allRules = @()
                            if ($nsgObj.PSObject.Properties['SecurityRules'] -and $null -ne $nsgObj.SecurityRules) { $allRules += @($nsgObj.SecurityRules) }
                            if ($nsgObj.PSObject.Properties['DefaultSecurityRules'] -and $null -ne $nsgObj.DefaultSecurityRules) { $allRules += @($nsgObj.DefaultSecurityRules) }
                            $outboundRules = @($allRules | Where-Object { $null -ne $_ -and [string]$_.Direction -ieq 'Outbound' } | Sort-Object { [int]$_.Priority })

                            foreach ($targetPortInfo in @(
                                @{ Proto = 'Tcp'; Port = 443; AlwaysError = $true; DestTags = @('WindowsVirtualDesktop', 'AzureCloud', 'Internet') },
                                @{ Proto = 'Udp'; Port = 3390; AlwaysError = ($RequireShortpath -or ($Config['enableShortpath'] -eq $true)); DestTags = @('Internet', 'AzureCloud', 'WindowsVirtualDesktop') }
                            )) {
                                foreach ($rule in $outboundRules) {
                                    $rProto = [string]$rule.Protocol
                                    if ($rProto -ine '*' -and $rProto -ine $targetPortInfo.Proto) { continue }

                                    $portMatch = Test-NsgPortMatch -TargetPort $targetPortInfo.Port -Rule $rule
                                    if (-not $portMatch.Matched) { continue }

                                    $srcList = @()
                                    if ($rule.PSObject.Properties['SourceAddressPrefixes'] -and $null -ne $rule.SourceAddressPrefixes) { $srcList += @($rule.SourceAddressPrefixes | ForEach-Object { [string]$_ }) }
                                    if ($rule.PSObject.Properties['SourceAddressPrefix'] -and $null -ne $rule.SourceAddressPrefix) { $srcList += @($rule.SourceAddressPrefix | ForEach-Object { [string]$_ }) }
                                    if (-not (Test-NsgPrefixMatch -CandidateValues $srcList -SubnetPrefix ([string]$snPrefix) -AllowedServiceTags @('VirtualNetwork'))) { continue }

                                    $dstList = @()
                                    if ($rule.PSObject.Properties['DestinationAddressPrefixes'] -and $null -ne $rule.DestinationAddressPrefixes) { $dstList += @($rule.DestinationAddressPrefixes | ForEach-Object { [string]$_ }) }
                                    if ($rule.PSObject.Properties['DestinationAddressPrefix'] -and $null -ne $rule.DestinationAddressPrefix) { $dstList += @($rule.DestinationAddressPrefix | ForEach-Object { [string]$_ }) }
                                    if (-not (Test-NsgPrefixMatch -CandidateValues $dstList -SubnetPrefix '' -AllowedServiceTags $targetPortInfo.DestTags)) { continue }

                                    # First matching rule wins
                                    if ([string]$rule.Access -ieq 'Deny') {
                                        $msg = "NSG '$nsgName' outbound rule '$($rule.Name)' (priority $($rule.Priority)) denies $($targetPortInfo.Proto) port $($targetPortInfo.Port)."
                                        if ($targetPortInfo.AlwaysError -or $portMatch.IsExplicitPort) {
                                            $errors.Add($msg)
                                        }
                                        else {
                                            $warnings.Add("$msg RDP Shortpath over UDP 3390 will be unavailable.")
                                        }
                                    }
                                    break
                                }
                            }
                        }
                    }
                    catch {
                        $warnings.Add("Unable to inspect attached NSG '$nsgName': $($_.Exception.Message)")
                    }
                }
            }
        }
        else {
            $warnings.Add("Unable to parse attached NSG resource ID '$nsgId'; NSG inspection skipped.")
        }
    }

    # 4. Attached UDR / Route Table Inspection
    $rtId = if ($sn.PSObject.Properties['RouteTable'] -and $null -ne $sn.RouteTable -and $sn.RouteTable.PSObject.Properties['Id']) {
        [string]$sn.RouteTable.Id
    } else { '' }

    if (-not [string]::IsNullOrWhiteSpace($rtId)) {
        if ($rtId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/routeTables/([^/]+)\z') {
            $rtSub = $Matches[1]; $rtRg = $Matches[2]; $rtName = $Matches[3]
            if (-not (& $isSubAllowed $rtSub)) {
                $warnings.Add("Attached Route Table '$rtName' resides in subscription '$rtSub' outside approvedSubscriptions/readOnlyPlatformSubscriptions; UDR inspection skipped.")
            }
            else {
                $rtCtx = Get-ContextForSubscription -SubscriptionId $rtSub -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
                if ($null -eq $rtCtx) {
                    $warnings.Add("Missing context for attached Route Table subscription '$rtSub'; UDR inspection skipped.")
                }
                else {
                    try {
                        $rtObj = Get-AzRouteTable -ResourceGroupName $rtRg -Name $rtName -DefaultProfile $rtCtx -ErrorAction Stop
                        if ($null -ne $rtObj -and $rtObj.PSObject.Properties['Routes'] -and $null -ne $rtObj.Routes) {
                            foreach ($route in @($rtObj.Routes)) {
                                if ($null -eq $route) { continue }
                                $nhType = [string]$route.NextHopType
                                $ap = [string]$route.AddressPrefix
                                if ($nhType -in @('VirtualAppliance', 'VirtualNetworkGateway') -and ($ap -eq '0.0.0.0/0' -or $ap -match '\A(?:20\.|40\.|52\.|13\.|104\.)')) {
                                    $warnings.Add("Route Table '$rtName' route '$($route.Name)' ($ap -> $nhType) forces egress through an upstream NVA/gateway; static Tier 1 cannot inspect NVA rules -- run -PreflightOnly -LiveEgressProbe to verify AVD egress.")
                                }
                            }
                        }
                    }
                    catch {
                        $warnings.Add("Unable to inspect attached Route Table '$rtName': $($_.Exception.Message)")
                    }
                }
            }
        }
        else {
            $warnings.Add("Unable to parse attached Route Table resource ID '$rtId'; UDR inspection skipped.")
        }
    }

    # 5. VNet Custom DNS Server Check
    if ($vnetObj.PSObject.Properties['DhcpOptions'] -and $null -ne $vnetObj.DhcpOptions -and
        $vnetObj.DhcpOptions.PSObject.Properties['DnsServers'] -and @($vnetObj.DhcpOptions.DnsServers).Count -gt 0) {
        $idSol = [string]$Config['identitySolution']
        if ($idSol -eq 'EntraId') {
            $warnings.Add("VNet '$vnetName' configures custom DNS servers while identitySolution is 'EntraId'; verify custom DNS forwarders resolve Private DNS zones and AVD endpoints.")
        }
        else {
            $notices.Add("VNet '$vnetName' configures custom DNS servers (aligned with identitySolution '$idSol').")
        }
    }

    # 6. Private DNS Zone VNet Link Check
    $peEnabled = ($Config.Contains('enablePrivateEndpoints') -and $Config['enablePrivateEndpoints'] -eq $true) -or
                 ($Config.Contains('privateEndpoints') -and $Config['privateEndpoints'] -eq $true) -or
                 ($Config.Contains('privateDnsZonesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['privateDnsZonesSubscriptionId'])) -or
                 ($Config.Contains('deploySharedServices') -and $Config['deploySharedServices'] -eq $true) -or
                 ($Config.Contains('deployFSLogixStorage') -and $Config['deployFSLogixStorage'] -eq $true -and [string]$Config['storagePublicNetworkAccess'] -eq 'Disabled')
    if ($peEnabled) {
        $dnsSub = if ($Config.Contains('privateDnsZonesSubscriptionId') -and -not [string]::IsNullOrWhiteSpace([string]$Config['privateDnsZonesSubscriptionId'])) {
            [string]$Config['privateDnsZonesSubscriptionId']
        } else {
            [string]$Config['targetSubscriptionId']
        }
        if (-not (& $isSubAllowed $dnsSub)) {
            $warnings.Add("Private DNS subscription '$dnsSub' is outside approvedSubscriptions/readOnlyPlatformSubscriptions; Private DNS VNet link inspection skipped.")
        }
        else {
            $dnsCtx = Get-ContextForSubscription -SubscriptionId $dnsSub -PinnedContexts $PinnedContexts -ReadOnlyContexts $ReadOnlyContexts
            if ($null -eq $dnsCtx) {
                $warnings.Add("Missing context for Private DNS subscription '$dnsSub'; Private DNS VNet link inspection skipped.")
            }
            else {
                try {
                    $probeContract = Get-ProbeContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                    $cloud = [string]$Config['cloud']
                    $expectedZones = @($probeContract['clouds'][$cloud]['privateDnsZones'])
                    $explicitDnsRg = if ($Config.Contains('resourceGroupOverrides') -and $Config['resourceGroupOverrides'] -is [System.Collections.IDictionary] -and $Config['resourceGroupOverrides'].Contains('privateDNSZonesResourceGroupName')) {
                        [string]$Config['resourceGroupOverrides']['privateDNSZonesResourceGroupName']
                    } else { '' }
                    $zoneRgMap = @{}
                    if ([string]::IsNullOrWhiteSpace($explicitDnsRg)) {
                        $dnsZonesRes = @(Get-AzResource -ResourceType 'Microsoft.Network/privateDnsZones' -DefaultProfile $dnsCtx -ErrorAction SilentlyContinue)
                        foreach ($dzr in $dnsZonesRes) {
                            if ($null -ne $dzr -and $dzr.PSObject.Properties['Name'] -and $dzr.PSObject.Properties['ResourceGroupName']) {
                                $zoneRgMap[[string]$dzr.Name] = [string]$dzr.ResourceGroupName
                            }
                        }
                    }
                    foreach ($zName in $expectedZones) {
                        $zRg = if (-not [string]::IsNullOrWhiteSpace($explicitDnsRg)) { $explicitDnsRg } elseif ($zoneRgMap.ContainsKey($zName)) { $zoneRgMap[$zName] } else { $parsedSub.ResourceGroupName }
                        $links = @()
                        try {
                            $links = @(Get-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $zRg -ZoneName $zName -DefaultProfile $dnsCtx -ErrorAction SilentlyContinue)
                        }
                        catch {
                            $links = @()
                        }
                        $linkedToVnet = @($links | Where-Object {
                            $null -ne $_ -and (
                                ($_.PSObject.Properties['VirtualNetworkId'] -and [string]$_.VirtualNetworkId -ieq $vnetId) -or
                                ($_.PSObject.Properties['VirtualNetwork'] -and $null -ne $_.VirtualNetwork -and [string]$_.VirtualNetwork.Id -ieq $vnetId)
                            )
                        })
                        if ($linkedToVnet.Count -eq 0) {
                            $errors.Add("Private DNS zone '$zName' lacks a Virtual Network link to '$vnetId'.")
                        }
                    }
                }
                catch {
                    $warnings.Add("Unable to inspect Private DNS zone VNet links: $($_.Exception.Message)")
                }
            }
        }
    }

    return [pscustomobject]@{
        Passed   = ($errors.Count -eq 0)
        Errors   = @($errors.ToArray())
        Warnings = @($warnings.ToArray())
        Notices  = @($notices.ToArray())
    }
}

function ConvertTo-OpenSshRsaPublicKey {
    param([Parameter(Mandatory)][System.Security.Cryptography.RSA]$Rsa)
    $params = $Rsa.ExportParameters($false)
    $ms = [System.IO.MemoryStream]::new()
    try {
        $writeBlob = {
            param([byte[]]$Data)
            $len = [System.BitConverter]::GetBytes([int]$Data.Length)
            if ([System.BitConverter]::IsLittleEndian) { [Array]::Reverse($len) }
            $ms.Write($len, 0, 4)
            $ms.Write($Data, 0, $Data.Length)
        }
        $typeBytes = [System.Text.Encoding]::ASCII.GetBytes('ssh-rsa')
        & $writeBlob $typeBytes
        & $writeBlob $params.Exponent
        # Ensure positive big-endian modulus (prepend 0x00 if MSB is set)
        $mod = $params.Modulus
        if ($mod.Length -gt 0 -and ($mod[0] -band 0x80) -ne 0) {
            $padded = [byte[]]::new($mod.Length + 1)
            $padded[0] = 0
            [Array]::Copy($mod, 0, $padded, 1, $mod.Length)
            $mod = $padded
        }
        & $writeBlob $mod
        return 'ssh-rsa ' + [Convert]::ToBase64String($ms.ToArray()) + ' avdops-probe'
    }
    finally {
        $ms.Dispose()
    }
}

function Invoke-BrownfieldLiveEgressProbe {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '', Justification = 'Best-effort fallback to pinned probe-contract rate preserved verbatim from avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [hashtable]$PinnedContexts = @{},
        [switch]$EstimateOnly,
        [switch]$LivePricing,
        [string]$ProbeResourceGroupName,
        [string]$ProbeImageVersion,
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [string]$HmacKeyDirectory,
        [decimal]$ApproveEstimate = 0,
        [string]$ApproveEstimateDigest,
        [string]$ApprovalExpiresUtc,
        [string]$GoBatchRef,
        [switch]$Unattended,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$PinContextFn,
        [scriptblock]$HttpRequester,
        [scriptblock]$ClockFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $probeContract = Get-ProbeContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $cloud = [string]$Config['cloud']
    $location = [string]$Config['location']

    if (-not [string]::IsNullOrWhiteSpace($ProbeResourceGroupName)) {
        $rgRx = Get-DeployContractRegex -Name 'rgName' -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if (-not $rgRx.IsMatch($ProbeResourceGroupName)) {
            throw "Invalid -ProbeResourceGroupName '$ProbeResourceGroupName'."
        }
    }
    $imgVerRx = [regex]::new('\A\d+\.\d+\.\d{8,9}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
    $effectiveImageVer = if (-not [string]::IsNullOrWhiteSpace($ProbeImageVersion)) {
        $ProbeImageVersion.Trim()
    } else {
        [string]$probeContract['clouds'][$cloud]['probeImage']['version']
    }
    if (-not $imgVerRx.IsMatch($effectiveImageVer)) {
        throw "Invalid probe image version '$effectiveImageVer'; must match numeric concrete version ^\d+\.\d+\.\d{8,9}$ (never 'latest')."
    }

    $subnetId = if ($Config.Contains('existingSubnetResourceId')) { [string]$Config['existingSubnetResourceId'] } else { '' }
    if ([string]::IsNullOrWhiteSpace($subnetId)) {
        throw 'Tier 2 -LiveEgressProbe requires Config.existingSubnetResourceId.'
    }
    $approvedSubs = [string[]]@($Config['approvedSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $roSubs = [string[]]@(if ($Config.Contains('readOnlyPlatformSubscriptions') -and $null -ne $Config['readOnlyPlatformSubscriptions']) {
        $Config['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions $approvedSubs -ReadOnlyPlatformSubscriptions $roSubs)

    $parsedSub = Test-ArmResourceIdSemantic -ResourceId $subnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks/subnets' -ApprovedSubscriptions $approvedSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $probeSub = $parsedSub.SubscriptionId
    if ($roSubs | Where-Object { $_ -ieq $probeSub }) {
        throw "Refusing Tier 2 -LiveEgressProbe: subnet subscription '$probeSub' is in readOnlyPlatformSubscriptions."
    }
    $probeRg = if (-not [string]::IsNullOrWhiteSpace($ProbeResourceGroupName)) { $ProbeResourceGroupName } else { $parsedSub.ResourceGroupName }

    # Compute worst-case fallback SKU 1-hour WrittenCostEstimate (live pricing override in Commercial when not -EstimateOnly)
    $cloudRates = $probeContract['skuHourlyRatesUsd'][$cloud]
    $regRates = if ($cloudRates.Contains($location)) { $cloudRates[$location] } else { $cloudRates['maxRegionFallbackUsd'] }
    $fallbackRates = $cloudRates['maxRegionFallbackUsd']
    $worstCaseSku = $null
    $worstCaseHourly = [decimal]-1
    foreach ($candRateSku in @($probeContract['fallbackSkus'])) {
        $candSkuStr = [string]$candRateSku
        $candHourly = if ($regRates.Contains($candSkuStr)) {
            [decimal]$regRates[$candSkuStr]
        }
        elseif ($fallbackRates.Contains($candSkuStr)) {
            [decimal]$fallbackRates[$candSkuStr]
        }
        else {
            continue
        }
        if ($candHourly -gt $worstCaseHourly) {
            $worstCaseSku = $candSkuStr
            $worstCaseHourly = $candHourly
        }
    }
    if ([string]::IsNullOrWhiteSpace($worstCaseSku) -or $worstCaseHourly -lt 0) {
        throw "No pinned hourly rate found in probe-contract.json for cloud '$cloud' / region '$location'."
    }
    $priceSourceLabel = 'probe-contract-pinned'

    $diskSnapHit = $bundle.RetailPrices['items'] | Where-Object {
        [string]$_['cloud'] -eq $cloud -and [string]$_['region'] -eq $location -and [string]$_['meterKey'] -eq 'disk:E10_LRS'
    } | Select-Object -First 1
    $diskMonthlyUsd = if ($null -ne $diskSnapHit) { [decimal]$diskSnapHit['retailPrice'] } else { [decimal]15.0 }
    $diskDivisor = [decimal]$probeContract['osDisk']['hourlyDivisor']
    $diskHourlyUsd = $diskMonthlyUsd / $diskDivisor

    if ($LivePricing -and -not $EstimateOnly -and $cloud -eq 'commercial') {
        $probePriceCfg = [ordered]@{}
        foreach ($ck in $Config.Keys) { $probePriceCfg[$ck] = $Config[$ck] }
        $probePriceCfg['path'] = 'poc'
        $probePriceCfg['virtualMachineSize'] = $worstCaseSku
        $probePriceCfg['sessionHostCount'] = 1
        $probePriceCfg['diskSku'] = 'StandardSSD_LRS'
        $probePriceCfg['deployFSLogixStorage'] = $false
        $probePriceCfg['enableMonitoring'] = $false
        $liveProbePrices = Get-DeployPrices -Config $probePriceCfg -LivePricing -NowUtc $NowUtc -HttpRequester $HttpRequester -SleepFn $SleepFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if ($liveProbePrices.UsedLive -and $liveProbePrices.Items.Contains('disk:E10_LRS')) {
            $diskMonthlyUsd = [decimal]$liveProbePrices.Items['disk:E10_LRS']['retailPrice']
            $diskHourlyUsd = $diskMonthlyUsd / $diskDivisor
        }

        # Query non-Windows Linux 1-Hour Consumption rate for $worstCaseSku from probeMeterDefinitions
        $probeMeterDefs = $probeContract['probeMeterDefinitions']
        $worstCaseDef = if ($probeMeterDefs -is [System.Collections.IDictionary]) {
            if ($probeMeterDefs.Contains($worstCaseSku)) { $probeMeterDefs[$worstCaseSku] } else { $null }
        }
        else {
            @($probeMeterDefs) | Where-Object { [string]$_['sku'] -eq $worstCaseSku } | Select-Object -First 1
        }
        if ($null -ne $worstCaseDef) {
            $limits = $bundle.Contract['safeLimits']
            $apiVer = [string]$bundle.Contract['retailPricesApiVersion']
            $maxJsonBytes = [int]$limits['maxJsonBytes']
            $spec = $worstCaseDef['armFilterSpec']
            $exclTerms = @($worstCaseDef['excludeProductTerms'] | ForEach-Object { [string]$_ })
            $minFloorWorst = [decimal]$worstCaseDef['minFloorUsd']
            $clauses = @(
                "priceType eq '$(Escape-ODataLiteral ([string]$spec['priceType']))'",
                "serviceName eq '$(Escape-ODataLiteral ([string]$spec['serviceName']))'",
                "armSkuName eq '$(Escape-ODataLiteral ([string]$spec['armSkuName']))'",
                "armRegionName eq '$(Escape-ODataLiteral $location)'"
            )
            $filterExpr = $clauses -join ' and '
            $nextUrl = "https://prices.azure.com/api/retail/prices?api-version=$apiVer&currencyCode='USD'&meterRegion='primary'&`$filter=$([Uri]::EscapeDataString($filterExpr))"
            $ownsHandler = ($null -eq $HttpRequester)
            $handler = $null
            $client = $null
            try {
                if ($ownsHandler) {
                    $handler = New-DeployPricesHttpHandler
                    $client = [System.Net.Http.HttpClient]::new($handler, $true)
                    $client.Timeout = [timespan]::FromSeconds(10)
                }
                $matchedRates = [System.Collections.Generic.List[decimal]]::new()
                $page = 0
                $maxPages = [int]$limits['maxLivePricePages']
                while (-not [string]::IsNullOrWhiteSpace($nextUrl) -and $page -lt $maxPages) {
                    $page++
                    $rawBody = $null
                    if ($null -ne $HttpRequester) {
                        $respObj = & $HttpRequester $nextUrl $null
                        if ([int]$respObj.StatusCode -ne 200) { throw "HTTP $($respObj.StatusCode) querying probe live pricing." }
                        $rawBody = [string]$respObj.Body
                    }
                    else {
                        $resp = $client.GetAsync($nextUrl).GetAwaiter().GetResult()
                        try {
                            if ([int]$resp.StatusCode -ne 200) { throw "HTTP $([int]$resp.StatusCode) querying probe live pricing." }
                            $rawBody = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                        }
                        finally { $resp.Dispose() }
                    }
                    $payload = Read-DeployJsonSafe -RawText $rawBody -MaxBytes $maxJsonBytes -MaxDepth 12
                    foreach ($it in @($payload['Items'])) {
                        if ([string]$it['currencyCode'] -cne 'USD') { continue }
                        if (-not [bool]$it['isPrimaryMeterRegion']) { continue }
                        if ([string]$it['unitOfMeasure'] -cne '1 Hour') { continue }
                        $prodText = "$([string]$it['productName']) $([string]$it['skuName']) $([string]$it['meterName'])"
                        $excluded = $false
                        foreach ($term in $exclTerms) {
                            if (-not [string]::IsNullOrWhiteSpace($term) -and $prodText.IndexOf($term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                                $excluded = $true
                                break
                            }
                        }
                        if ($excluded) { continue }
                        $rp = [decimal]::Parse([string]$it['retailPrice'], [System.Globalization.CultureInfo]::InvariantCulture)
                        if ($rp -ge $minFloorWorst -and $rp -le [decimal]$limits['maxEstimateUsdSanity']) {
                            $matchedRates.Add($rp)
                        }
                    }
                    $nl = $payload['NextPageLink']
                    if ($null -eq $nl -or [string]::IsNullOrWhiteSpace([string]$nl)) {
                        $nextUrl = $null
                    }
                    elseif (Test-ValidNextPageLink -NextUrl ([string]$nl) -ExpectedApiVersion $apiVer -ExpectedCurrencyCode "'USD'" -ExpectedMeterRegion "'primary'" -ExpectedFilter $filterExpr) {
                        $nextUrl = [string]$nl
                    }
                    else {
                        throw 'Rejected untrusted NextPageLink in probe live pricing response.'
                    }
                }
                if ($matchedRates.Count -gt 0) {
                    $worstCaseHourly = @($matchedRates | Sort-Object -Descending)[0]
                    $priceSourceLabel = 'azure-retail-prices-live'
                }
            }
            catch {
                # Fall back cleanly to pinned probe-contract rate when live pricing is unreachable/empty
            }
            finally {
                if ($null -ne $client) { $client.Dispose() }
                if ($ownsHandler -and $null -ne $handler) { $handler.Dispose() }
            }
        }
    }

    $rawHorizon = $worstCaseHourly + $diskHourlyUsd
    $horizonUsd = [math]::Ceiling($rawHorizon * 100d) / 100d
    $retryBuf = 0.05d
    $totalCeilingUsd = [math]::Round($horizonUsd + $retryBuf, 2)
    $pricedAtStr = if ($priceSourceLabel -eq 'probe-contract-pinned') { [string]$bundle.RetailPrices['pricedAtUtc'] } else { $NowUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture) }

    $writtenEst = [ordered]@{
        schema                         = 'written-cost-estimate/v2'
        currency                       = 'USD'
        horizonDays                    = 1
        horizonHours                   = 1
        pricedAtUtc                    = $pricedAtStr
        priceSource                    = $priceSourceLabel
        activeMonthlyUsd               = [math]::Round($worstCaseHourly * [decimal]744, 2)
        standingMonthlyUsd             = [math]::Round($diskMonthlyUsd, 2)
        usageMonthlyUsd                = [decimal]0
        activeHourlyUsd                = [math]::Round($worstCaseHourly, 4)
        standingDailyUsd               = [math]::Round($diskHourlyUsd * [decimal]24, 4)
        usageAssumedDailyUsd           = [decimal]0
        fixedHorizonUsd                = [decimal]0
        horizonUsd                     = $horizonUsd
        hsmOverrunUsd                  = [decimal]0
        backupSoftDeleteOverrunUsd     = [decimal]0
        azureFilesSoftDeleteOverrunUsd = [decimal]0
        logAnalyticsOverrunUsd         = [decimal]0
        survivorHoldUsd                = [decimal]0
        anfOverrunUsd                  = [decimal]0
        retryBufferUsd                 = $retryBuf
        maxCleanupOverrunUsd           = $retryBuf
        totalCeilingUsd                = $totalCeilingUsd
    }
    $digestWritten = [ordered]@{}
    foreach ($wk in $writtenEst.Keys) {
        if ($wk -ne 'pricedAtUtc') { $digestWritten[$wk] = $writtenEst[$wk] }
    }
    $estDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject ([ordered]@{ resolvedConfig = $Config; writtenCostEstimate = $digestWritten }))
    $writtenEst['estimateDigest'] = $estDigest

    $dailyRolloverCeiling = [math]::Round(($worstCaseHourly * [decimal]24) + ($diskHourlyUsd * [decimal]24), 2)
    $ceilingDisclosure = "Conditional 1-hour VM probe ceiling (`$$($totalCeilingUsd.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)) USD worst-case $worstCaseSku, typical `$0.15-`$0.20) assumes client finally cleanup or mandatory Microsoft.DevTestLab/schedules auto-shutdown fires on time; if both fail and dailyRecurrence rolls over 24h, compute + OS disk can accrue up to ~`$$($dailyRolloverCeiling.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture))/day until -Teardown removes probeOrphans[]."

    if ($EstimateOnly) {
        Write-Host $ceilingDisclosure
        if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
            $safeEstOut = Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath'
            if ((Test-IsInsideGitRepo -Path $safeEstOut) -and -not $AllowInRepo) {
                throw "Refusing -OutputPath inside a git working tree ('$safeEstOut') without -AllowInRepo."
            }
            if (-not $AllowInRepo) {
                [void](New-HardenedDirectory -Path $safeEstOut)
                $estFile = Join-Path $safeEstOut 'written-cost-estimate.json'
                $estJson = [System.Text.Json.JsonSerializer]::Serialize($writtenEst, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
                [void](Write-AtomicHardenedFile -Path $estFile -Content $estJson -BaseDirectory $safeEstOut)
            }
        }
        Write-Host ([System.Text.Json.JsonSerializer]::Serialize($writtenEst, [object]))
        return [pscustomobject]@{
            ExitCode            = 0
            EstimateOnly        = $true
            WrittenCostEstimate = $writtenEst
            EstimateDigest      = $estDigest
            CeilingDisclosure   = $ceilingDisclosure
        }
    }

    # Resolve pinned context for probe subscription
    $tenId = [string]$Config['tenantId']
    $probeRunId = "probe-$($NowUtc.ToUniversalTime().ToString('yyyyMMddHHmmss', [System.Globalization.CultureInfo]::InvariantCulture))-" + ([System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(4)).ToLowerInvariant())
    $ctx = Get-ContextForSubscription -SubscriptionId $probeSub -PinnedContexts $PinnedContexts
    if ($null -eq $ctx) {
        $ctx = if ($null -ne $PinContextFn) { & $PinContextFn $probeSub $tenId $cloud } else { Initialize-DeployAzContext -LabRunId $probeRunId -SubscriptionId $probeSub -TenantId $tenId -Cloud $cloud }
    }
    Assert-PinnedAzContext -PinnedContext $ctx -ExpectedSubscriptionId $probeSub -ExpectedTenantId $tenId -ExpectedCloud $cloud -ApprovedSubscriptions $approvedSubs

    # Verify pre-existing probe RG (never create or delete brownfield RG)
    $existingProbeRg = Get-AzResourceGroup -Name $probeRg -DefaultProfile $ctx -ErrorAction SilentlyContinue
    if ($null -eq $existingProbeRg) {
        throw "Probe Resource Group '$probeRg' does not exist in subscription '$probeSub'. Create or specify an existing -ProbeResourceGroupName."
    }

    # Check SKU Restrictions + vCPU quota across fallbackSkus
    $skuList = @(Get-AzComputeResourceSku -Location $location -DefaultProfile $ctx -ErrorAction Stop)
    $usages = @(Get-AzVMUsage -Location $location -DefaultProfile $ctx -ErrorAction Stop)
    $regCore = $usages | Where-Object { $_.Name.Value -ieq 'cores' -or $_.Name.LocalizedValue -match 'Total Regional vCPUs' } | Select-Object -First 1
    if ($null -ne $regCore -and ($regCore.CurrentValue + 2) -gt $regCore.Limit) {
        throw "Insufficient Total Regional vCPUs in '$location' for Tier 2 probe (need 2, available=$($regCore.Limit - $regCore.CurrentValue))."
    }

    $probeFamilyMap = @{
        'Standard_B2ats_v2' = 'basv2'
        'Standard_B2s_v2'   = 'bsv2'
        'Standard_D2als_v6' = 'dalsv6'
        'Standard_D2as_v6'  = 'dasv6'
    }
    $selectedSku = $null
    foreach ($candSku in @($probeContract['fallbackSkus'])) {
        $skuHit = $skuList | Where-Object { $_.ResourceType -ieq 'virtualMachines' -and $_.Name -ieq $candSku } | Select-Object -First 1
        if ($null -eq $skuHit) { continue }
        $hasRestriction = $false
        if ($skuHit.PSObject.Properties['Restrictions'] -and $null -ne $skuHit.Restrictions) {
            foreach ($r in @($skuHit.Restrictions)) {
                if ($null -eq $r) { continue }
                [object[]]$rLocs = if ($r.PSObject.Properties['Locations'] -and $null -ne $r.Locations) { @($r.Locations) } else { @() }
                if ($rLocs.Count -eq 0 -or @($rLocs | Where-Object { [string]$_ -ieq $location }).Count -gt 0) {
                    $hasRestriction = $true
                    break
                }
            }
        }
        if ($hasRestriction) { continue }

        $famTok = if ($probeFamilyMap.ContainsKey($candSku)) { $probeFamilyMap[$candSku] } else { '' }
        $famOk = $true
        if (-not [string]::IsNullOrWhiteSpace($famTok)) {
            $famPat = '(?:standard|\A)' + [regex]::Escape($famTok) + '(?:family|\z)'
            $famUsage = $usages | Where-Object {
                $_.Name.Value -ine 'cores' -and (
                    (($_.Name.Value -replace '[^A-Za-z0-9]', '').ToLowerInvariant() -match $famPat) -or
                    (($_.Name.LocalizedValue -replace '[^A-Za-z0-9]', '').ToLowerInvariant() -match $famPat)
                )
            } | Select-Object -First 1
            if ($null -ne $famUsage -and ($famUsage.CurrentValue + 2) -gt $famUsage.Limit) { $famOk = $false }
        }
        if ($famOk) {
            $selectedSku = $candSku
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($selectedSku)) {
        throw "No fallback probe SKU ($($probeContract['fallbackSkus'] -join ', ')) is unrestricted with >= 2 vCPUs quota in '$location'."
    }

    # Verify concrete numeric image version via Get-AzVMImage
    $imgSpec = $probeContract['clouds'][$cloud]['probeImage']
    $imgRes = Get-AzVMImage -Location $location -PublisherName ([string]$imgSpec['publisher']) -Offer ([string]$imgSpec['offer']) -Skus ([string]$imgSpec['sku']) -Version $effectiveImageVer -DefaultProfile $ctx -ErrorAction SilentlyContinue
    if ($null -eq $imgRes) {
        throw "Probe image '$($imgSpec['publisher'])/$($imgSpec['offer'])/$($imgSpec['sku'])/$effectiveImageVer' is unavailable in '$location'."
    }

    # Spend gate
    Write-Host $ceilingDisclosure
    $probeEstObj = [pscustomobject]@{
        WrittenCostEstimate         = $writtenEst
        EstimateDigest              = $estDigest
        UnresolvedUnknowns          = @()
        SmallCeilingWarnings        = @()
        HsmActive                   = $false
        HsmRetentionDays            = 0
        HsmSoftDeleteFloorHourlyUsd = [decimal]0
    }
    [void](Confirm-SpendGate -EstimateResult $probeEstObj -Config $Config -ApproveEstimate $ApproveEstimate `
        -ApproveEstimateDigest $ApproveEstimateDigest -ApprovalExpiresUtc $ApprovalExpiresUtc `
        -GoBatchRef $GoBatchRef -Unattended:$Unattended -NowUtc $NowUtc -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
    if (-not [string]::IsNullOrWhiteSpace($GoBatchRef)) {
        $writtenEst['goBatchRef'] = $GoBatchRef
    }

    # Naming + pre-existence collision check + pre-register all 4 IDs in signed checkpoint BEFORE Azure create
    $slug = (Get-Sha256Hex -Text $probeRunId).Substring(0, 10)
    $schedName = "shutdown-computevm-avdops-prb-$slug"
    $vmName = "avdops-prb-$slug"
    $nicName = "avdops-prb-$slug-nic"
    $diskName = "avdops-prb-$slug-osdisk"

    $schedId = "/subscriptions/$probeSub/resourceGroups/$probeRg/providers/Microsoft.DevTestLab/schedules/$schedName"
    $vmId = "/subscriptions/$probeSub/resourceGroups/$probeRg/providers/Microsoft.Compute/virtualMachines/$vmName"
    $nicId = "/subscriptions/$probeSub/resourceGroups/$probeRg/providers/Microsoft.Network/networkInterfaces/$nicName"
    $diskId = "/subscriptions/$probeSub/resourceGroups/$probeRg/providers/Microsoft.Compute/disks/$diskName"

    foreach ($candId in @($schedId, $vmId, $nicId, $diskId)) {
        $preExist = $null
        try {
            $preExist = Get-AzResource -ResourceId $candId -DefaultProfile $ctx -ErrorAction SilentlyContinue
        }
        catch { $preExist = $null }
        if ($null -ne $preExist) {
            throw "Probe resource collision: '$candId' already exists."
        }
    }

    $effOutPath = if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
        Assert-SafeLocalPath -Path $OutputPath -Purpose 'OutputPath'
    } else {
        Assert-SafeLocalPath -Path (Join-Path ([Environment]::GetFolderPath('UserProfile')) ".avd-ops/runs/$probeRunId") -Purpose 'OutputPath'
    }
    if (Test-IsInsideGitRepo -Path $effOutPath) {
        if (-not $AllowInRepo) {
            throw "Refusing probe checkpoint inside git working tree '$effOutPath'."
        }
        $cpDir = Assert-SafeLocalPath -Path (Join-Path ([Environment]::GetFolderPath('UserProfile')) ".avd-ops/runs/$probeRunId") -Purpose 'ProbeCheckpointDir'
    }
    else {
        $cpDir = $effOutPath
    }
    [void](New-HardenedDirectory -Path $cpDir)
    $cpPath = Join-Path $cpDir 'deploy-checkpoint.json'
    $cpData = New-ProbeOnlyDeployCheckpoint -Config $Config -ProbeRunId $probeRunId -ProbeOrphans @($schedId, $vmId, $nicId, $diskId) `
        -WrittenCostEstimate $writtenEst -CheckpointPath $cpPath -OutputPath $cpDir -StartedAtUtc $NowUtc -HmacKeyDirectory $HmacKeyDirectory -RepoRoot $RepoRoot -ContractRoot $ContractRoot

    $ttlMin = [int]$probeContract['probeTtlMinutes']
    $probeExpiresIso = $NowUtc.ToUniversalTime().AddMinutes($ttlMin).ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $probeTags = @{
        'avdops-probe-run'         = $probeRunId
        'avdops-probe-expires-utc' = $probeExpiresIso
    }
    if ($Config['isLab'] -eq $true) {
        $probeTags['avdops-lab-run'] = $probeRunId
    }

    $stagingDir = Join-Path $cpDir ('.staging-probe-' + $slug)
    [void](New-HardenedDirectory -Path $stagingDir)
    $probeVerdict = 'FAIL'
    $probeResults = @()
    $probeNotes = [System.Collections.Generic.List[string]]::new()
    $unprobedWildcards = @($probeContract['clouds'][$cloud]['unprobedWildcards'])

    try {
        # 1. NIC (no Public IP)
        [void](New-AzNetworkInterface -Name $nicName -ResourceGroupName $probeRg -Location $location -SubnetId $subnetId -Tag $probeTags -DefaultProfile $ctx -ErrorAction Stop)

        # 2. Ephemeral 2048-bit RSA SSH key in memory -> immediately disposed
        $sshPubKey = ''
        $rsa = [System.Security.Cryptography.RSA]::Create(2048)
        try {
            $sshPubKey = ConvertTo-OpenSshRsaPublicKey -Rsa $rsa
        }
        finally {
            $rsa.Dispose()
        }

        # 3. VM (IdentityType None, explicit OS disk name, StandardSSD_LRS, DeleteOption = 'Delete')
        $vmCfg = $null
        $psVmType = 'Microsoft.Azure.Commands.Compute.Models.PSVirtualMachine' -as [type]
        if ($null -ne $psVmType) {
            $vmCfg = [Activator]::CreateInstance($psVmType)
            $vmCfg.Name = $vmName
            $vmCfg.Identity = $null
            $hwProf = [Microsoft.Azure.Management.Compute.Models.HardwareProfile]::new()
            $hwProf.VmSize = $selectedSku
            $vmCfg.HardwareProfile = $hwProf
            $sshKeyObj = [Microsoft.Azure.Management.Compute.Models.SshPublicKey]::new()
            $sshKeyObj.Path = '/home/avdprobe/.ssh/authorized_keys'
            $sshKeyObj.KeyData = $sshPubKey
            $sshKeyList = [System.Collections.Generic.List[Microsoft.Azure.Management.Compute.Models.SshPublicKey]]::new()
            $sshKeyList.Add($sshKeyObj)
            $sshCfg = [Microsoft.Azure.Management.Compute.Models.SshConfiguration]::new()
            $sshCfg.PublicKeys = $sshKeyList
            $linuxCfg = [Microsoft.Azure.Management.Compute.Models.LinuxConfiguration]::new()
            $linuxCfg.DisablePasswordAuthentication = $true
            $linuxCfg.Ssh = $sshCfg
            $osProf = [Microsoft.Azure.Management.Compute.Models.OSProfile]::new()
            $osProf.ComputerName = $vmName
            $osProf.AdminUsername = 'avdprobe'
            $osProf.LinuxConfiguration = $linuxCfg
            $vmCfg.OSProfile = $osProf
            $osDiskObj = [Microsoft.Azure.Management.Compute.Models.OSDisk]::new()
            $osDiskObj.CreateOption = 'FromImage'
            $osDiskObj.Name = $diskName
            $osDiskObj.DiskSizeGB = [int]$probeContract['osDisk']['diskSizeGB']
            $osDiskObj.DeleteOption = 'Delete'
            $osDiskObj.ManagedDisk = [Microsoft.Azure.Management.Compute.Models.ManagedDiskParameters]::new()
            $osDiskObj.ManagedDisk.StorageAccountType = [string]$probeContract['osDisk']['storageAccountType']
            $imgRefObj = [Microsoft.Azure.Management.Compute.Models.ImageReference]::new()
            $imgRefObj.Publisher = [string]$imgSpec['publisher']
            $imgRefObj.Offer = [string]$imgSpec['offer']
            $imgRefObj.Sku = [string]$imgSpec['sku']
            $imgRefObj.Version = $effectiveImageVer
            $storageProf = [Microsoft.Azure.Management.Compute.Models.StorageProfile]::new()
            $storageProf.ImageReference = $imgRefObj
            $storageProf.OsDisk = $osDiskObj
            $vmCfg.StorageProfile = $storageProf
            $nicRef = [Microsoft.Azure.Management.Compute.Models.NetworkInterfaceReference]::new()
            $nicRef.Id = $nicId
            $nicRef.Primary = $true
            $nicList = [System.Collections.Generic.List[Microsoft.Azure.Management.Compute.Models.NetworkInterfaceReference]]::new()
            $nicList.Add($nicRef)
            $netProf = [Microsoft.Azure.Management.Compute.Models.NetworkProfile]::new()
            $netProf.NetworkInterfaces = $nicList
            $vmCfg.NetworkProfile = $netProf
            $bootDiag = [Microsoft.Azure.Management.Compute.Models.BootDiagnostics]::new()
            $bootDiag.Enabled = $false
            $diagProf = [Microsoft.Azure.Management.Compute.Models.DiagnosticsProfile]::new()
            $diagProf.BootDiagnostics = $bootDiag
            $vmCfg.DiagnosticsProfile = $diagProf
        }
        else {
            $vmCfg = [pscustomobject]@{
                Name            = $vmName
                Identity        = $null
                HardwareProfile = [pscustomobject]@{ VmSize = $selectedSku }
                OSProfile       = [pscustomobject]@{
                    ComputerName       = $vmName
                    AdminUsername      = 'avdprobe'
                    LinuxConfiguration = [pscustomobject]@{
                        DisablePasswordAuthentication = $true
                        Ssh                           = [pscustomobject]@{
                            PublicKeys = @([pscustomobject]@{ Path = '/home/avdprobe/.ssh/authorized_keys'; KeyData = $sshPubKey })
                        }
                    }
                }
                StorageProfile  = [pscustomobject]@{
                    ImageReference = [pscustomobject]@{
                        Publisher = [string]$imgSpec['publisher']
                        Offer     = [string]$imgSpec['offer']
                        Sku       = [string]$imgSpec['sku']
                        Version   = $effectiveImageVer
                    }
                    OsDisk         = [pscustomobject]@{
                        Name         = $diskName
                        CreateOption = 'FromImage'
                        DeleteOption = 'Delete'
                        DiskSizeGB   = [int]$probeContract['osDisk']['diskSizeGB']
                        ManagedDisk  = [pscustomobject]@{ StorageAccountType = [string]$probeContract['osDisk']['storageAccountType'] }
                    }
                }
                NetworkProfile  = [pscustomobject]@{
                    NetworkInterfaces = @([pscustomobject]@{ Id = $nicId; Primary = $true })
                }
                DiagnosticsProfile = [pscustomobject]@{
                    BootDiagnostics = [pscustomobject]@{ Enabled = $false }
                }
            }
        }
        [void](New-AzVM -ResourceGroupName $probeRg -Location $location -VM $vmCfg -Tag $probeTags -DefaultProfile $ctx -ErrorAction Stop)

        # 4. Tag OS disk explicitly
        [void](Update-AzTag -ResourceId $diskId -Tag $probeTags -Operation Merge -DefaultProfile $ctx -ErrorAction Stop)

        # 5. Mandatory post-New-AzVM Microsoft.DevTestLab/schedules auto-shutdown (fresh UTC HHmm)
        $postVmUtc = if ($null -ne $ClockFn) { & $ClockFn } else { [DateTimeOffset]::UtcNow }
        $schedTimeUtc = $postVmUtc.ToUniversalTime().AddMinutes($ttlMin)
        $hhmm = $schedTimeUtc.ToString('HHmm', [System.Globalization.CultureInfo]::InvariantCulture)
        $schedPayload = [ordered]@{
            location   = $location
            tags       = $probeTags
            properties = [ordered]@{
                status               = 'Enabled'
                taskType             = 'ComputeVmShutdownTask'
                dailyRecurrence      = [ordered]@{ time = $hhmm }
                timeZoneId           = 'UTC'
                notificationSettings = [ordered]@{ status = 'Disabled' }
                targetResourceId     = $vmId
            }
        } | ConvertTo-Json -Depth 6 -Compress
        $schedResp = Invoke-AzRestMethod -Method PUT -Path "${schedId}?api-version=2018-09-15" -Payload $schedPayload -DefaultProfile $ctx -ErrorAction Stop
        if ($null -eq $schedResp -or $schedResp.StatusCode -lt 200 -or $schedResp.StatusCode -ge 300) {
            $sc = if ($null -eq $schedResp) { 'null' } else { [string]$schedResp.StatusCode }
            throw "Mandatory Microsoft.DevTestLab/schedules creation failed (HTTP $sc); failing closed to cleanup."
        }

        # 6. Validate targets & stage Python probe script via Write-AtomicHardenedFile
        $fqdnRx = [regex]::new('\A(?=.{1,253}\z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
        $targets = @($probeContract['clouds'][$cloud]['probeTargets'])
        $sanitizedTargets = [System.Collections.Generic.List[object]]::new()
        foreach ($t in $targets) {
            $th = ([string]$t['host']).Trim().ToLowerInvariant()
            $tp = [int]$t['port']
            $tm = [string]$t['mode']
            if (-not $fqdnRx.IsMatch($th)) { throw "Invalid probe target host '$th' (must be strict FQDN, never IP literal)." }
            if ($tp -notin @(80, 443, 1688)) { throw "Disallowed probe target port '$tp'." }
            if ($tm -notin @('tls', 'tcp')) { throw "Disallowed probe mode '$tm'." }
            $sanitizedTargets.Add([ordered]@{ host = $th; port = $tp; mode = $tm })
        }
        $targetsJson = [System.Text.Json.JsonSerializer]::Serialize($sanitizedTargets.ToArray(), [object])
        $targetsB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($targetsJson))

        $pyProbeScript = @'
python3 - <<'PYEOF'
import base64, json, os, re, socket, ssl

FQDN_RE = re.compile(r"^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$")
raw_b64 = os.environ.get("targetsB64", "")
targets = json.loads(base64.b64decode(raw_b64).decode("utf-8"))
results = []
for item in targets:
    host = str(item["host"]).strip().lower()
    port = int(item["port"])
    mode = str(item["mode"])
    if not FQDN_RE.match(host) or port not in (80, 443, 1688):
        raise ValueError("Invalid target specification")
    dns_ok = False
    tcp_ok = False
    tls_ok = False
    err_cls = "none"
    try:
        socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        dns_ok = True
        with socket.create_connection((host, port), timeout=5) as sock:
            tcp_ok = True
            if mode == "tls":
                ctx = ssl.create_default_context()
                with ctx.wrap_socket(sock, server_hostname=host) as ssock:
                    tls_ok = True
            else:
                tls_ok = True
    except socket.gaierror:
        err_cls = "dns_failed"
    except TimeoutError:
        err_cls = "tcp_timeout"
    except ConnectionRefusedError:
        err_cls = "tcp_refused"
    except ssl.SSLCertVerificationError as ex:
        msg = str(ex).lower()
        err_cls = "tls_hostname_mismatch" if "hostname" in msg else "tls_cert_untrusted"
    except ssl.SSLError:
        err_cls = "tls_handshake_failed"
    except Exception:
        err_cls = "other"
    results.append({
        "host": host,
        "port": port,
        "dnsOk": dns_ok,
        "tcpOk": tcp_ok,
        "tlsOk": tls_ok,
        "errorClass": err_cls
    })
print(json.dumps(results))
PYEOF
'@
        $scriptFile = Join-Path $stagingDir "egress-probe-$slug.sh"
        [void](Write-AtomicHardenedFile -Path $scriptFile -Content $pyProbeScript -BaseDirectory $stagingDir)

        $runOut = Invoke-AzVMRunCommand -ResourceGroupName $probeRg -VMName $vmName -CommandId 'RunShellScript' -ScriptPath $scriptFile -Parameter @{ targetsB64 = $targetsB64 } -DefaultProfile $ctx -ErrorAction Stop
        $rawStdout = ''
        if ($null -ne $runOut) {
            if ($runOut.PSObject.Properties['Value'] -and $null -ne $runOut.Value) {
                $msgParts = @($runOut.Value | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Message'] } | ForEach-Object { [string]$_.Message })
                $rawStdout = ($msgParts -join "`n").Trim()
            }
            elseif ($runOut.PSObject.Properties['Output']) {
                $rawStdout = [string]$runOut.Output
            }
            elseif ($runOut -is [string]) {
                $rawStdout = $runOut
            }
        }
        if ($rawStdout -match '(?s)\[stdout\]\r?\n(.*?)(?:\r?\n\[stderr\]|\z)') {
            $rawStdout = $Matches[1].Trim()
        }
        $cleanStdout = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $rawStdout)
        $parsedProbe = Read-DeployJsonSafe -RawText $cleanStdout

        $probeOutSchema = [ordered]@{
            type     = 'array'
            minItems = 1
            maxItems = 50
            items    = [ordered]@{
                type                 = 'object'
                additionalProperties = $false
                maxProperties        = 6
                required             = @('host', 'port', 'dnsOk', 'tcpOk', 'tlsOk', 'errorClass')
                properties           = [ordered]@{
                    host       = [ordered]@{ type = 'string'; minLength = 3; maxLength = 253; pattern = '^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$' }
                    port       = [ordered]@{ type = 'integer'; enum = @(80, 443, 1688) }
                    dnsOk      = [ordered]@{ type = 'boolean' }
                    tcpOk      = [ordered]@{ type = 'boolean' }
                    tlsOk      = [ordered]@{ type = 'boolean' }
                    errorClass = [ordered]@{ type = 'string'; enum = @('none', 'dns_failed', 'tcp_timeout', 'tcp_refused', 'tls_cert_untrusted', 'tls_hostname_mismatch', 'tls_handshake_failed', 'other') }
                }
            }
        }
        [void](Test-DeployJsonSchema -Data $parsedProbe -Schema $probeOutSchema -ThrowOnError)
        $probeResults = @($parsedProbe)

        $reqFailures = 0
        $warnFailures = 0
        $severityByTarget = @{}
        foreach ($t in $targets) { $severityByTarget["$($t['host']):$($t['port'])"] = [string]$t['severity'] }
        foreach ($row in $probeResults) {
            $ok = [bool]$row['dnsOk'] -and [bool]$row['tcpOk'] -and [bool]$row['tlsOk'] -and ([string]$row['errorClass'] -eq 'none')
            if (-not $ok) {
                $sev = $severityByTarget["$($row['host']):$($row['port'])"]
                if ($sev -eq 'warn') { $warnFailures++ } else { $reqFailures++ }
            }
        }
        $probeVerdict = if ($reqFailures -gt 0) {
            'FAIL'
        }
        elseif ($unprobedWildcards.Count -gt 0) {
            'PARTIAL'
        }
        elseif ($warnFailures -gt 0) {
            'WARN'
        }
        else {
            'PASS'
        }
        $probeNotes.Add('Linux OpenSSL trust-store parity caveat: Ubuntu OpenSSL CA bundle differs from Windows SChannel/Enterprise Root stores; TLS failures on SSL-inspecting proxies require Windows session-host validation.')
        if ($warnFailures -gt 0) {
            $probeNotes.Add("$warnFailures stamp-specific warn target(s) failed; inspect local probe-report.json.")
        }
        if ($unprobedWildcards.Count -gt 0) {
            $probeNotes.Add("$($unprobedWildcards.Count) wildcard AVD endpoint family/families remain unprobed by concrete FQDN list (verdict: PARTIAL).")
        }

        # Write local probe-report.json + public-redacted summary-public-redacted.md (counts & categories only, zero raw azureDnsSuffixes hostnames!)
        $reportObj = [ordered]@{
            schema            = 'avdops-probe-report/v1'
            probeRunId        = $probeRunId
            cloud             = $cloud
            location          = $location
            selectedSku       = $selectedSku
            verdict           = $probeVerdict
            requiredFailures  = $reqFailures
            warnFailures      = $warnFailures
            unprobedWildcards = $unprobedWildcards
            notes             = @($probeNotes.ToArray())
            results           = $probeResults
        }
        if (-not $AllowInRepo -and -not [string]::IsNullOrWhiteSpace($OutputPath) -and -not (Test-IsInsideGitRepo -Path $effOutPath)) {
            $repJson = [System.Text.Json.JsonSerializer]::Serialize($reportObj, [object], [System.Text.Json.JsonSerializerOptions]@{ WriteIndented = $true })
            [void](Write-AtomicHardenedFile -Path (Join-Path $effOutPath 'probe-report.json') -Content $repJson -BaseDirectory $effOutPath)
        }

        if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
            [void](New-HardenedDirectory -Path $effOutPath)
            $passedCount = @($probeResults | Where-Object { [bool]$_['dnsOk'] -and [bool]$_['tcpOk'] -and [bool]$_['tlsOk'] -and [string]$_['errorClass'] -eq 'none' }).Count
            $errCats = @($probeResults | Where-Object { [string]$_['errorClass'] -ne 'none' } | ForEach-Object { [string]$_['errorClass'] } | Group-Object | ForEach-Object { "$($_.Name)=$($_.Count)" })
            $catSummary = if ($errCats.Count -gt 0) { $errCats -join ', ' } else { 'none' }
            $pubSummary = @(
                '# AVD Brownfield Egress Probe Summary (Public Redacted)',
                '',
                "- **Cloud / Region**: ``$cloud`` / ``$location``",
                "- **Selected Probe SKU**: ``$selectedSku``",
                "- **Verdict**: ``$probeVerdict``",
                "- **Targets Passed**: $passedCount / $($probeResults.Count)",
                "- **Required Failures**: $reqFailures",
                "- **Warn Failures**: $warnFailures",
                "- **Error Categories**: ``$catSummary``",
                "- **Unprobed Wildcard Count**: $($unprobedWildcards.Count)",
                "- **Conditional Ceiling**: ``$($writtenEst['totalCeilingUsd']) USD`` (1h worst-case ``$worstCaseSku``)",
                '',
                '> Note: Per-host FQDNs are omitted from this public-redacted summary; inspect local probe-report.json for host-level detail.'
            ) -join "`n"
            $pubBytes = ([System.Text.UTF8Encoding]::new($false, $true)).GetBytes($pubSummary)
            [void](Assert-PublicRedactedBytes -Bytes $pubBytes -KnownValues @($probeRunId, $probeRg) -RepoRoot $RepoRoot -ContractRoot $ContractRoot -ContextLabel 'probe summary-public-redacted.md')
            [void](Write-AtomicHardenedFile -Path (Join-Path $effOutPath 'summary-public-redacted.md') -Content $pubSummary -BaseDirectory $effOutPath)
        }
    }
    finally {
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        $ctxMapCleanup = @{ $probeSub = $ctx }
        $cleanupRes = Remove-ProbeOrphansFromCheckpoint -CheckpointData $cpData -CheckpointPath $cpPath -OutputPath $cpDir `
            -ContextBySub $ctxMapCleanup -ApprovedSubscriptions $approvedSubs -HmacKeyDirectory $HmacKeyDirectory -SleepFn $SleepFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if ($cleanupRes.Remaining.Count -gt 0 -or $cleanupRes.Blocked.Count -gt 0) {
            $blockedDetail = if ($cleanupRes.Blocked.Count -gt 0) {
                ' Blocked: ' + (($cleanupRes.Blocked | ForEach-Object { [string]$_['reason'] }) -join '; ')
            } else { '' }
            Write-Warning "Probe cleanup left $($cleanupRes.Remaining.Count) orphan(s) in '$cpPath'.$blockedDetail Re-run: pwsh -NoProfile -File scripts/deploy/Invoke-FederalAvdDeploy.ps1 -Teardown -Execute -DiscardLastCopy -Resume `"$cpPath`""
        }
    }

    $exitCode = if ($probeVerdict -eq 'FAIL') { 1 } else { 0 }
    return [pscustomobject]@{
        ExitCode            = $exitCode
        EstimateOnly        = $false
        ProbeRunId          = $probeRunId
        SelectedSku         = $selectedSku
        Verdict             = $probeVerdict
        Results             = $probeResults
        Notes               = @($probeNotes.ToArray())
        CheckpointPath      = $cpPath
        CheckpointData      = $cpData
        WrittenCostEstimate = $writtenEst
        EstimateDigest      = $estDigest
    }
}

function Get-VerifiedCheckpointForLifecycle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [switch]$Unattended,
        [switch]$HeadlessDeviceCode,
        [string]$HmacKeyDirectory,
        [scriptblock]$PinContextFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $cpSafePath = Assert-SafeLocalPath -Path $CheckpointPath -Purpose 'LifecycleCheckpoint'
    $cpDir = Split-Path -Parent $cpSafePath
    $cpData = Read-DeployJsonSafe -Path $cpSafePath
    [void](Test-DeployJsonSchema -Data $cpData -Schema $bundle.CheckpointSchema -ThrowOnError)

    # Fail-closed HMAC verification (constant-time FixedTimeEquals)
    [void](Test-DeployCheckpointHmac -CheckpointData $cpData -HmacKeyDirectory $HmacKeyDirectory -ThrowOnFailure)

    $resolvedCfg = $cpData['resolvedConfig']
    $expectedCfgDigest = Get-Sha256Hex -Text (ConvertTo-CanonicalJson -InputObject $resolvedCfg)
    if ($cpData['resolvedConfigDigest'] -cne $expectedCfgDigest) {
        throw "Checkpoint resolvedConfigDigest mismatch (expected $expectedCfgDigest, got $($cpData['resolvedConfigDigest']))."
    }

    $cpTenant = [string]$cpData['tenantId']
    $cpApproved = [string[]]@($cpData['approvedSubscriptions'] | ForEach-Object { [string]$_ })
    $roSubs = [string[]]@(if ($resolvedCfg.Contains('readOnlyPlatformSubscriptions') -and $null -ne $resolvedCfg['readOnlyPlatformSubscriptions']) {
        $resolvedCfg['readOnlyPlatformSubscriptions'] | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    })
    [void](Assert-WriteVsReadOnlyDisjoint -ApprovedSubscriptions $cpApproved -ReadOnlyPlatformSubscriptions $roSubs)

    if ($Unattended) {
        if ([string]::IsNullOrWhiteSpace($TenantId) -or $ApprovedSubscriptions.Count -eq 0) {
            throw 'Unattended lifecycle command requires explicit -TenantId and -ApprovedSubscriptions.'
        }
        if ($TenantId -ine $cpTenant) {
            throw "Checkpoint tenantId mismatch: expected '$cpTenant', got '$TenantId'."
        }
        foreach ($s in $cpApproved) {
            if (-not ($ApprovedSubscriptions | Where-Object { $_ -ieq $s })) {
                throw "Checkpoint subscription '$s' is missing from -ApprovedSubscriptions."
            }
        }
    }

    $cloud = [string]$cpData['cloud']
    $labRunId = [string]$cpData['labRunId']
    $pinnedContexts = @{}
    foreach ($s in $cpApproved) {
        $ctx = if ($null -ne $PinContextFn) {
            & $PinContextFn $s $cpTenant $cloud
        } else {
            Initialize-DeployAzContext -LabRunId $labRunId -SubscriptionId $s -TenantId $cpTenant -Cloud $cloud -HeadlessDeviceCode:$HeadlessDeviceCode
        }
        Assert-PinnedAzContext -PinnedContext $ctx -ExpectedSubscriptionId $s -ExpectedTenantId $cpTenant -ExpectedCloud $cloud -ApprovedSubscriptions $cpApproved -ReadOnlySubscriptions $roSubs
        $pinnedContexts[$s] = $ctx
    }
    $readOnlyContexts = @{}
    foreach ($ro in $roSubs) {
        $roCtx = if ($null -ne $PinContextFn) {
            & $PinContextFn $ro $cpTenant $cloud
        } else {
            Initialize-DeployAzContext -LabRunId $labRunId -SubscriptionId $ro -TenantId $cpTenant -Cloud $cloud -HeadlessDeviceCode:$HeadlessDeviceCode
        }
        Assert-PinnedAzContext -PinnedContext $roCtx -ExpectedSubscriptionId $ro -ExpectedTenantId $cpTenant -ExpectedCloud $cloud -ApprovedSubscriptions $cpApproved -ReadOnlySubscriptions $roSubs
        $readOnlyContexts[$ro] = $roCtx
    }

    return [pscustomobject]@{
        CheckpointPath   = $cpSafePath
        CheckpointDir    = $cpDir
        CheckpointData   = $cpData
        ResolvedConfig   = $resolvedCfg
        ApprovedSubs     = $cpApproved
        ReadOnlySubs     = $roSubs
        PinnedContexts   = $pinnedContexts
        ReadOnlyContexts = $readOnlyContexts
    }
}

function Resolve-CheckpointLifecycleResources {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Public API name preserved for parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$CheckpointData,
        [Parameter(Mandatory)][hashtable]$PinnedContexts,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $cpSubs = [string[]]@($CheckpointData['approvedSubscriptions'] | ForEach-Object { [string]$_ })
    $labRunId = [string]$CheckpointData['labRunId']
    $isLab = ($CheckpointData['isLab'] -eq $true)
    $stages = @($CheckpointData['stages'])

    $ownedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ownedRgSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($rg in @($CheckpointData['createdResourceGroups'])) {
        if (-not [string]::IsNullOrWhiteSpace([string]$rg)) { [void]$ownedRgSet.Add([string]$rg) }
    }
    foreach ($r in @($CheckpointData['taggedOwnedResources'])) {
        if (-not [string]::IsNullOrWhiteSpace([string]$r)) { [void]$ownedSet.Add([string]$r) }
    }

    $minStartUtc = $null
    if ($CheckpointData.Contains('startedAtUtc') -and -not [string]::IsNullOrWhiteSpace([string]$CheckpointData['startedAtUtc'])) {
        $stTs = Test-IsoUtcTimestamp -Value ([string]$CheckpointData['startedAtUtc'])
        if ($stTs.Valid) { $minStartUtc = $stTs.ParsedUtc }
    }

    foreach ($st in $stages) {
        $subId = [string]$st['subscriptionId']
        $depName = [string]$st['deploymentName']
        $ctx = Get-ContextForSubscription -SubscriptionId $subId -PinnedContexts $PinnedContexts
        if ($null -eq $ctx) {
            throw "Missing pinned context for stage '$($st['stage'])' subscription '$subId'."
        }
        $depId = "/subscriptions/$subId/providers/Microsoft.Resources/deployments/$depName"
        $disc = Get-RecursiveDeploymentResources -DeploymentResourceId $depId -PinnedContext $ctx -MinimumOperationTimestampUtc $minStartUtc
        foreach ($rg in $disc.CreatedResourceGroups) { [void]$ownedRgSet.Add($rg) }
        foreach ($r in $disc.TaggedOwnedResources) { [void]$ownedSet.Add($r) }
    }

    if ($CheckpointData.Contains('outputs') -and $CheckpointData['outputs'] -is [System.Collections.IDictionary]) {
        $outputs = $CheckpointData['outputs']
        foreach ($ok in @('hostPoolResourceId', 'scalingPlanResourceId', 'hostResourceGroupId', 'vnetResourceId', 'azureFirewallResourceId')) {
            if ($outputs.Contains($ok) -and -not [string]::IsNullOrWhiteSpace([string]$outputs[$ok])) {
                $ov = [string]$outputs[$ok]
                if ($ok -eq 'hostResourceGroupId') { [void]$ownedRgSet.Add($ov) } else { [void]$ownedSet.Add($ov) }
            }
        }
    }

    # Verify live avdops-lab-run tag when isLab=true on owned resources / RGs
    $rgTagVerified = @{}
    $assertLabOwnership = {
        param([string]$ResId, $Ctx)
        if (-not $isLab) { return }
        $resObj = Get-AzResource -ResourceId $ResId -DefaultProfile $Ctx -ErrorAction SilentlyContinue
        if ($null -ne $resObj) {
            $tv = Get-ProbeResourceTagValue -Obj $resObj -Key 'avdops-lab-run'
            if ($null -ne $tv) {
                if ($tv -cne $labRunId) {
                    throw "Live resource '$ResId' tag avdops-lab-run '$tv' mismatches checkpoint labRunId '$labRunId'."
                }
                return
            }
        }
        if ($ResId -match '\A(/subscriptions/[^/]+/resourceGroups/([^/]+))') {
            $rgId = $Matches[1]; $rgName = $Matches[2]
            if ($ownedRgSet.Contains($rgId)) {
                if (-not $rgTagVerified.ContainsKey($rgId)) {
                    $rgObj = Get-AzResourceGroup -Name $rgName -DefaultProfile $Ctx -ErrorAction SilentlyContinue
                    $rgTv = Get-ProbeResourceTagValue -Obj $rgObj -Key 'avdops-lab-run'
                    if ($null -ne $rgTv -and $rgTv -cne $labRunId) {
                        throw "Live RG '$rgId' tag avdops-lab-run '$rgTv' mismatches checkpoint labRunId '$labRunId'."
                    }
                    $rgTagVerified[$rgId] = ($rgTv -ceq $labRunId)
                }
                if ($rgTagVerified[$rgId]) { return }
            }
        }
        throw "Live resource '$ResId' lacks verified avdops-lab-run='$labRunId' tag."
    }

    $vms = [System.Collections.Generic.List[string]]::new()
    $hostPools = [System.Collections.Generic.List[string]]::new()
    $scalingPlans = [System.Collections.Generic.List[string]]::new()
    $firewalls = [System.Collections.Generic.List[string]]::new()
    $vnets = [System.Collections.Generic.List[string]]::new()

    foreach ($id in $ownedSet) {
        if ($id -match '/providers/Microsoft\.Compute/virtualMachines/[^/]+\z') {
            [void](Test-ArmResourceIdSemantic -ResourceId $id -ExpectedProviderAndType 'Microsoft.Compute/virtualMachines' -ApprovedSubscriptions $cpSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            $sub = ($id -split '/')[2]
            & $assertLabOwnership $id (Get-ContextForSubscription -SubscriptionId $sub -PinnedContexts $PinnedContexts)
            $vms.Add($id)
        }
        elseif ($id -match '/providers/Microsoft\.DesktopVirtualization/hostPools/[^/]+\z') {
            [void](Test-ArmResourceIdSemantic -ResourceId $id -ExpectedProviderAndType 'Microsoft.DesktopVirtualization/hostPools' -ApprovedSubscriptions $cpSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            $sub = ($id -split '/')[2]
            & $assertLabOwnership $id (Get-ContextForSubscription -SubscriptionId $sub -PinnedContexts $PinnedContexts)
            $hostPools.Add($id)
        }
        elseif ($id -match '/providers/Microsoft\.DesktopVirtualization/scalingPlans/[^/]+\z') {
            [void](Test-ArmResourceIdSemantic -ResourceId $id -ExpectedProviderAndType 'Microsoft.DesktopVirtualization/scalingPlans' -ApprovedSubscriptions $cpSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            $sub = ($id -split '/')[2]
            & $assertLabOwnership $id (Get-ContextForSubscription -SubscriptionId $sub -PinnedContexts $PinnedContexts)
            $scalingPlans.Add($id)
        }
        elseif ($id -match '/providers/Microsoft\.Network/azureFirewalls/[^/]+\z') {
            [void](Test-ArmResourceIdSemantic -ResourceId $id -ExpectedProviderAndType 'Microsoft.Network/azureFirewalls' -ApprovedSubscriptions $cpSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
            $sub = ($id -split '/')[2]
            & $assertLabOwnership $id (Get-ContextForSubscription -SubscriptionId $sub -PinnedContexts $PinnedContexts)
            $firewalls.Add($id)
        }
        elseif ($id -match '/providers/Microsoft\.Network/virtualNetworks/[^/]+\z') {
            $vnets.Add($id)
        }
    }

    return [pscustomobject]@{
        VirtualMachines = @($vms.ToArray())
        HostPools       = @($hostPools.ToArray())
        ScalingPlans    = @($scalingPlans.ToArray())
        Firewalls       = @($firewalls.ToArray())
        OwnedVnets      = @($vnets.ToArray())
        OwnedRgs        = @($ownedRgSet | ForEach-Object { [string]$_ })
    }
}

function Get-DeployResidualBurnReport {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'PriceData', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
        [Parameter(Mandatory)]$PriceData,
        [System.Collections.IDictionary]$CheckpointData,
        [object[]]$FirewallSnapshots = @(),
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $bundle = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $contract = $bundle.Contract
    $hoursPerMonth = [decimal]$contract['safeLimits']['ceilingMonthHours'] # 744
    $daysPerMonth = [decimal]$contract['safeLimits']['ceilingMonthDays']   # 31
    $needed = Resolve-MeterNeedsForConfig -Config $Config -Contract $contract
    $ceilings = if ($Config.Contains('unknownCeilings') -and $Config['unknownCeilings'] -is [System.Collections.IDictionary]) { $Config['unknownCeilings'] } else { @{} }

    $fwSnaps = if ($FirewallSnapshots.Count -gt 0) {
        @($FirewallSnapshots)
    }
    elseif ($null -ne $CheckpointData -and $CheckpointData.Contains('pausedState') -and $CheckpointData['pausedState'] -is [System.Collections.IDictionary] -and $CheckpointData['pausedState'].Contains('firewallSnapshots')) {
        @($CheckpointData['pausedState']['firewallSnapshots'])
    }
    else { @() }

    $standingKeys = @(
        'disk:P10_LRS', 'disk:E10_LRS',
        'files:Premium_LRS', 'files:ProvisionedV2Iops', 'files:ProvisionedV2Throughput',
        'anf:capacityPoolTiB', 'anf:flexibleThroughput',
        'natGateway:Standard', 'privateEndpoint:Standard', 'publicIp:Static',
        'ddos:NetworkProtection', 'recoveryServicesVault:Base', 'backupVault:Base',
        'vpnGateway:VpnGw1', 'erGateway:Standard', 'privateDnsZone:Zone',
        'managedHsm:StandardB1', 'bastion:Standard',
        'logAnalytics:PerGB2018', 'logAnalytics:ExtendedRetention'
    )

    $standingItems = [ordered]@{}
    foreach ($mk in $standingKeys) {
        if ($needed.Contains($mk)) {
            $qty = [decimal]$needed[$mk]
            if ($mk -eq 'anf:flexibleThroughput') {
                # Microsoft Learn: Flexible pools include a complimentary 128 MiB/s baseline
                $ua = if ($Config.Contains('usageAssumptions') -and $Config['usageAssumptions'] -is [System.Collections.IDictionary]) { $Config['usageAssumptions'] } else { @{} }
                $prov = if ($ua.Contains('anfFlexibleThroughputMiBps')) { [decimal]$ua['anfFlexibleThroughputMiBps'] } else { [decimal]0 }
                $qty = [math]::Max([decimal]0, $prov - [decimal]128)
            }
            if ($qty -gt 0) { $standingItems[$mk] = $qty }
        }
    }

    # Count BOTH Firewall Management NIC static PIP + dataplane static PIPs in publicIp:Static,
    # and include firewall:Basic/Standard/Premium whenever not deallocated (bypassing quantitySource: null).
    $fwPipCount = [decimal]0
    foreach ($fs in $fwSnaps) {
        if ($null -eq $fs) { continue }
        $dpCount = if ($fs.Contains('publicIpResourceIds') -and $null -ne $fs['publicIpResourceIds']) { @($fs['publicIpResourceIds']).Count } else { 0 }
        $mgmtCount = if ($fs.Contains('managementIpResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$fs['managementIpResourceId'])) { 1 } else { 0 }
        $fwPipCount += [decimal]($dpCount + $mgmtCount)

        $skipReason = if ($fs.Contains('firewallSkipReason')) { [string]$fs['firewallSkipReason'] } else { '' }
        $wasDealloc = ($fs.Contains('wasDeallocated') -and [bool]$fs['wasDeallocated'])
        if (-not $wasDealloc -and $skipReason -ne 'already_deallocated') {
            $fwMk = "firewall:$($fs['skuTier'])"
            $standingItems[$fwMk] = $(if ($standingItems.Contains($fwMk)) { [decimal]$standingItems[$fwMk] + 1 } else { [decimal]1 })
        }
    }
    if ($fwPipCount -gt 0) {
        $standingItems['publicIp:Static'] = $(if ($standingItems.Contains('publicIp:Static')) { [decimal]$standingItems['publicIp:Static'] + $fwPipCount } else { $fwPipCount })
    }

    $anfCapacityPoolWarning = $standingItems.Contains('anf:capacityPoolTiB')
    $unknownMeters = [System.Collections.Generic.List[string]]::new()
    $isLowerBound = $false
    $totalMonthly = [decimal]0
    $meterLines = [System.Collections.Generic.List[object]]::new()

    $lookupPrice = {
        param([string]$MeterKey)
        if ($null -ne $PriceData -and $PriceData.PSObject.Properties['Items'] -and $PriceData.Items.Contains($MeterKey)) {
            return $PriceData.Items[$MeterKey]
        }
        $cloud = [string]$Config['cloud']
        $region = [string]$Config['location']
        if ($null -ne $PriceData -and $PriceData.PSObject.Properties['RawItems'] -and $null -ne $PriceData.RawItems) {
            $rawHit = @($PriceData.RawItems) | Where-Object { [string]$_['cloud'] -eq $cloud -and ([string]$_['region'] -eq $region -or ($cloud -eq 'commercial' -and [string]$_['region'] -eq 'Global')) -and [string]$_['meterKey'] -eq $MeterKey } | Select-Object -First 1
            if ($null -ne $rawHit) { return $rawHit }
        }
        $snapHit = @($bundle.RetailPrices['items']) | Where-Object { [string]$_['cloud'] -eq $cloud -and ([string]$_['region'] -eq $region -or ($cloud -eq 'commercial' -and [string]$_['region'] -eq 'Global')) -and [string]$_['meterKey'] -eq $MeterKey } | Select-Object -First 1
        return $snapHit
    }

    foreach ($mk in $standingItems.Keys) {
        $qty = [decimal]$standingItems[$mk]
        $mDef = $contract['meterDefinitions'] | Where-Object { [string]$_['meterKey'] -eq $mk } | Select-Object -First 1
        $billQty = if ($null -ne $mDef) { [decimal]$mDef['billingUnitQuantity'] } else { [decimal]1 }
        $pHit = & $lookupPrice $mk
        $monthly = [decimal]0
        $status = 'priced'

        if ($null -ne $pHit -and [string]$pHit['retailPrice'] -ne 'unavailable') {
            $rp = [decimal]$pHit['retailPrice']
            $unitStr = [string]$pHit['unit']
            if ($mk -eq 'anf:capacityPoolTiB' -and $unitStr -eq '1 GiB/Hour') {
                $monthly = $qty * [decimal]1024 * $rp * $hoursPerMonth
            }
            elseif ($unitStr -match 'Hour') {
                $monthly = ($qty / $billQty) * $rp * $hoursPerMonth
            }
            elseif ($unitStr -match 'Day') {
                $monthly = ($qty / $billQty) * $rp * $daysPerMonth
            }
            else {
                $monthly = ($qty / $billQty) * $rp
            }
        }
        elseif ($ceilings.Contains($mk) -and [decimal]$ceilings[$mk] -gt 0) {
            $monthly = [decimal]$ceilings[$mk]
            $status = 'ceiling'
        }
        else {
            $isLowerBound = $true
            $unknownMeters.Add($mk)
            $status = 'unavailable'
        }

        $totalMonthly += $monthly
        $meterLines.Add([ordered]@{
            meterKey   = $mk
            qty        = $qty
            monthlyUsd = [math]::Round($monthly, 2)
            hourlyUsd  = [math]::Round($monthly / $hoursPerMonth, 4)
            dailyUsd   = [math]::Round($monthly / $daysPerMonth, 4)
            status     = $status
        })
    }

    $monthlyOut = [math]::Round($totalMonthly, 2)
    $hourlyOut = [math]::Round($totalMonthly / $hoursPerMonth, 4)
    $dailyOut = [math]::Round($hourlyOut * [decimal]24, 4)
    $calendar730Monthly = [math]::Round($hourlyOut * [decimal]730, 2)

    $excludedVariableMeters = @(
        'firewall:CapacityUnits', 'firewall:DataProcessed',
        'files:OverflowSnapshot', 'files:SoftDeletedUsage',
        'logAnalytics:BasicAuxQuery', 'monitor:AlertRule', 'dcr:DropProcessing',
        'privateDns:Queries', 'natGateway:DataProcessed', 'privateEndpoint:DataProcessed',
        'natGatewayFlowlogs:V1', 'network:InterAzEgress'
    )

    $summary = [ordered]@{
        currency               = 'USD'
        hourlyUsd              = $hourlyOut
        dailyUsd               = $dailyOut
        monthlyUsd             = $monthlyOut
        isLowerBound           = $isLowerBound
        unknownMeters          = [string[]]@($unknownMeters.ToArray() | ForEach-Object { [string]$_ })
        excludedVariableMeters = [string[]]@($excludedVariableMeters)
        anfCapacityPoolWarning = $anfCapacityPoolWarning
        meterCount             = $standingItems.Count
    }

    return [pscustomobject]@{
        Summary             = $summary
        Lines               = @($meterLines.ToArray())
        Calendar730Monthly  = $calendar730Monthly
        ComparisonNote      = "Standardized 31-day/744h ceiling: `$$hourlyOut/hr = `$$dailyOut/day = `$$monthlyOut/mo (730h calendar avg: `$$calendar730Monthly/mo)."
    }
}

function Invoke-FederalAvdPause {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'LivePricing', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'OutputPath', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'AllowInRepo', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'HttpRequester', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'SleepFn', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [switch]$Force,
        [string]$ForceRationale,
        [switch]$KeepFirewall,
        [switch]$IncludeFirewall,
        [switch]$LivePricing,
        [switch]$Unattended,
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [switch]$HeadlessDeviceCode,
        [string]$HmacKeyDirectory,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$PinContextFn,
        [scriptblock]$HttpRequester,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    if ($KeepFirewall -and $IncludeFirewall) {
        throw '-KeepFirewall and -IncludeFirewall are mutually exclusive.'
    }
    $cleanForceRationale = $null
    if ($Force) {
        if ([string]::IsNullOrWhiteSpace($ForceRationale)) {
            throw '-Force requires a non-empty -ForceRationale (10-500 Unicode runes).'
        }
        if ($ForceRationale -match '[\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]' -or $ForceRationale -match '\uDB40[\uDC00-\uDC7F]' -or $ForceRationale.IndexOf([char]0x1B) -ge 0) {
            throw '-ForceRationale contains disallowed control, ANSI, or bidi override characters.'
        }
        $cleanForceRationale = Protect-DeploySecrets -InputText (Strip-ControlAndAnsi -Text $ForceRationale)
        $rCount = @($cleanForceRationale.EnumerateRunes()).Count
        if ($rCount -lt 10 -or $rCount -gt 500) {
            throw "-ForceRationale post-scrub length ($rCount runes) must be between 10 and 500."
        }
    }

    $ctxBundle = Get-VerifiedCheckpointForLifecycle -CheckpointPath $CheckpointPath -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions `
        -Unattended:$Unattended -HeadlessDeviceCode:$HeadlessDeviceCode -HmacKeyDirectory $HmacKeyDirectory -PinContextFn $PinContextFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $cpData = $ctxBundle.CheckpointData
    $cpPath = $ctxBundle.CheckpointPath
    $cpDir = $ctxBundle.CheckpointDir
    $resolvedCfg = $ctxBundle.ResolvedConfig
    $pinnedContexts = $ctxBundle.PinnedContexts
    $roContexts = $ctxBundle.ReadOnlyContexts
    $isLab = ($cpData['isLab'] -eq $true)
    $nowIso = $NowUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)

    # Helper to compute residual burn gracefully (never strands pausePhase)
    $computeBurnSafe = {
        param([object[]]$FwSnaps)
        try {
            $cachedLive = if ($cpData.Contains('cachedLivePrices')) { $cpData['cachedLivePrices'] } else { $null }
            $prices = Get-DeployPrices -Config $resolvedCfg -LivePricing:$LivePricing -CachedLivePrices $cachedLive -NowUtc $NowUtc -HttpRequester $HttpRequester -SleepFn $SleepFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            return (Get-DeployResidualBurnReport -Config $resolvedCfg -PriceData $prices -CheckpointData $cpData -FirewallSnapshots $FwSnaps -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
        }
        catch {
            return [pscustomobject]@{
                Summary = [ordered]@{
                    currency               = 'USD'
                    hourlyUsd              = [decimal]0
                    dailyUsd               = [decimal]0
                    monthlyUsd             = [decimal]0
                    isLowerBound           = $true
                    unknownMeters          = @('pricing:UNRESOLVED')
                    excludedVariableMeters = @('firewall:CapacityUnits')
                    anfCapacityPoolWarning = $false
                    meterCount             = 0
                }
                Lines              = @()
                Calendar730Monthly = [decimal]0
                ComparisonNote     = 'Residual burn pricing unresolved (LOWER BOUND).'
            }
        }
    }

    # 1. Policy & overdue deadline gate BEFORE idempotency check!
    $dlCheck = Test-IsoUtcTimestamp -Value ([string]$cpData['teardownDeadlineUtc']) -ReferenceUtc $NowUtc
    if (-not $dlCheck.Valid) {
        throw "Invalid checkpoint teardownDeadlineUtc: $($dlCheck.Reason)"
    }
    if (-not $isLab) {
        if ($Unattended) {
            return [pscustomobject]@{ ExitCode = 1; CheckpointData = $cpData; Message = 'Refusing -Pause on non-lab deployment (isLab=false) in -Unattended mode.' }
        }
        $ackProd = Read-Host "Non-lab deployment (isLab=false). Type 'PAUSE PRODUCTION' to pause"
        if ($ackProd -cne 'PAUSE PRODUCTION') {
            throw 'Non-lab -Pause declined by operator.'
        }
    }
    $overdueAck = $false
    if ($dlCheck.IsOverdue) {
        if ($Unattended) {
            return [pscustomobject]@{ ExitCode = 3; Overdue = $true; CheckpointData = $cpData; Message = "teardownDeadlineUtc ($($cpData['teardownDeadlineUtc'])) is overdue; run -Teardown." }
        }
        $preBurn = & $computeBurnSafe @()
        Write-Warning "OVERDUE LAB (deadline $($cpData['teardownDeadlineUtc'])). Standing burn: `$$($preBurn.Summary['hourlyUsd'])/hr (`$$($preBurn.Summary['dailyUsd'])/day). Standing meters keep burning until deadline extension or Step 7 teardown."
        $ackOverdue = Read-Host "Type 'PAUSE OVERDUE LAB' to acknowledge ongoing residual burn and proceed"
        if ($ackOverdue -cne 'PAUSE OVERDUE LAB') {
            throw 'Overdue lab pause declined by operator.'
        }
        $overdueAck = $true
    }

    # 2. Idempotency check
    if ($cpData.Contains('pausedState') -and $cpData['pausedState'] -is [System.Collections.IDictionary]) {
        $existingPs = $cpData['pausedState']
        if ([bool]$existingPs['isPaused'] -and [string]$existingPs['pausePhase'] -eq 'paused') {
            $idBurn = if ($existingPs.Contains('residualBurnSummary')) { $existingPs['residualBurnSummary'] } else { (& $computeBurnSafe @($existingPs['firewallSnapshots'])).Summary }
            Write-Host "Deployment is already paused (hourly burn: `$$($idBurn['hourlyUsd'])/hr, monthly: `$$($idBurn['monthlyUsd'])/mo)."
            return [pscustomobject]@{ ExitCode = 0; AlreadyPaused = $true; CheckpointData = $cpData; ResidualBurnSummary = $idBurn }
        }
    }

    # 3. Resolve strictly checkpoint-owned resources
    $owned = Resolve-CheckpointLifecycleResources -CheckpointData $cpData -PinnedContexts $pinnedContexts -RepoRoot $RepoRoot -ContractRoot $ContractRoot

    # 4. Active session guard
    $ownedHps = @($owned.HostPools | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    $hpId = if ($ownedHps.Count -gt 0) { [string]$ownedHps[0] } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($hpId) -and $hpId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/hostPools/([^/]+)\z') {
        $hpSub = $Matches[1]; $hpRg = $Matches[2]; $hpName = $Matches[3]
        $hpCtx = Get-ContextForSubscription -SubscriptionId $hpSub -PinnedContexts $pinnedContexts
        $activeSessions = @(Get-AzWvdUserSession -ResourceGroupName $hpRg -HostPoolName $hpName -DefaultProfile $hpCtx -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ })
        if ($activeSessions.Count -gt 0) {
            if ($Unattended) {
                return [pscustomobject]@{ ExitCode = 1; CheckpointData = $cpData; Message = "Refusing -Pause in -Unattended mode: $($activeSessions.Count) active user session(s) exist on host pool '$hpName'." }
            }
            if (-not $Force) {
                throw "Active user sessions ($($activeSessions.Count)) exist on host pool '$hpName'. Pass -Force -ForceRationale '<reason>' interactively to drain and pause."
            }
        }
    }

    # Initialize or preserve pausedState for write-ahead
    $ps = if ($cpData.Contains('pausedState') -and $cpData['pausedState'] -is [System.Collections.IDictionary]) {
        $cpData['pausedState']
    } else {
        [ordered]@{
            isPaused    = $false
            pausePhase  = 'draining'
            pausedAtUtc = $nowIso
        }
    }
    if ($Force) {
        $ps['forceUsed'] = $true
        $ps['forceRationale'] = $cleanForceRationale
    }
    if ($overdueAck) {
        $ps['overduePauseAcknowledged'] = $true
        $ps['overduePauseAcknowledgedAtUtc'] = $nowIso
    }
    if (-not [string]::IsNullOrWhiteSpace($hpId)) { $ps['hostPoolResourceId'] = [string]$hpId }
    $cpData['pausedState'] = $ps

    # Pre-compute burn before mutations
    $preBurnRes = & $computeBurnSafe @()
    $ps['residualBurnSummary'] = $preBurnRes.Summary

    $savePs = {
        Save-DeployCheckpoint -CheckpointPath $cpPath -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory
    }

    # 5. Stage: draining
    $ps['pausePhase'] = 'draining'
    if (-not [string]::IsNullOrWhiteSpace($hpId) -and $hpId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/hostPools/([^/]+)\z') {
        $hpSub = $Matches[1]; $hpRg = $Matches[2]; $hpName = $Matches[3]
        $hpCtx = Get-ContextForSubscription -SubscriptionId $hpSub -PinnedContexts $pinnedContexts
        $sessionHosts = @(Get-AzWvdSessionHost -ResourceGroupName $hpRg -HostPoolName $hpName -DefaultProfile $hpCtx -ErrorAction Stop | Where-Object { $null -ne $_ })
        if (-not $ps.Contains('sessionHostAllowNewSessionSnapshot') -or @($ps['sessionHostAllowNewSessionSnapshot']).Count -eq 0) {
            $shSnaps = [System.Collections.Generic.List[object]]::new()
            foreach ($sh in $sessionHosts) {
                $rawName = [string]$sh.Name
                $shortName = if ($rawName -match '\A[^/]+/(.+)\z') { $Matches[1] } else { $rawName }
                $priorAllow = if ($sh.PSObject.Properties['AllowNewSession'] -and $null -ne $sh.AllowNewSession) { [bool]$sh.AllowNewSession } else { $true }
                $snapEntry = [ordered]@{
                    hostName             = $shortName
                    priorAllowNewSession = $priorAllow
                }
                if ($sh.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$sh.Id)) {
                    $snapEntry['resourceId'] = [string]$sh.Id
                }
                $shSnaps.Add($snapEntry)
            }
            $ps['sessionHostAllowNewSessionSnapshot'] = @($shSnaps.ToArray())
        }
        & $savePs
        foreach ($entry in @($ps['sessionHostAllowNewSessionSnapshot'])) {
            if ([bool]$entry['priorAllowNewSession']) {
                [void](Update-AzWvdSessionHost -ResourceGroupName $hpRg -HostPoolName $hpName -Name ([string]$entry['hostName']) -AllowNewSession:$false -DefaultProfile $hpCtx -ErrorAction Stop)
            }
        }
    }
    else {
        & $savePs
    }

    # 6. Stage: scaling_suspended
    $ps['pausePhase'] = 'scaling_suspended'
    if (@($owned.ScalingPlans).Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($hpId)) {
        if (-not $ps.Contains('scalingPlanSnapshots') -or @($ps['scalingPlanSnapshots']).Count -eq 0) {
            $spSnaps = [System.Collections.Generic.List[object]]::new()
            foreach ($spId in @($owned.ScalingPlans)) {
                if ($spId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/scalingPlans/([^/]+)\z') {
                    $spSub = $Matches[1]; $spRg = $Matches[2]; $spName = $Matches[3]
                    $spCtx = Get-ContextForSubscription -SubscriptionId $spSub -PinnedContexts $pinnedContexts
                    $spObj = Get-AzWvdScalingPlan -ResourceGroupName $spRg -Name $spName -DefaultProfile $spCtx -ErrorAction Stop
                    if ($null -ne $spObj -and $spObj.PSObject.Properties['HostPoolReference']) {
                        foreach ($hpr in @($spObj.HostPoolReference)) {
                            if ($null -ne $hpr -and [string]$hpr.HostPoolArmPath -ieq $hpId) {
                                $spSnaps.Add([ordered]@{
                                    scalingPlanResourceId   = $spId
                                    hostPoolArmPath         = [string]$hpr.HostPoolArmPath
                                    priorScalingPlanEnabled = [bool]$hpr.ScalingPlanEnabled
                                })
                            }
                        }
                    }
                }
            }
            $ps['scalingPlanSnapshots'] = @($spSnaps.ToArray())
        }
        & $savePs
        foreach ($spSnap in @($ps['scalingPlanSnapshots'])) {
            if ([bool]$spSnap['priorScalingPlanEnabled']) {
                $spId = [string]$spSnap['scalingPlanResourceId']
                if ($spId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/scalingPlans/([^/]+)\z') {
                    $spSub = $Matches[1]; $spRg = $Matches[2]; $spName = $Matches[3]
                    $spCtx = Get-ContextForSubscription -SubscriptionId $spSub -PinnedContexts $pinnedContexts
                    $spObj = Get-AzWvdScalingPlan -ResourceGroupName $spRg -Name $spName -DefaultProfile $spCtx -ErrorAction Stop
                    $hprType = 'Microsoft.Azure.PowerShell.Cmdlets.DesktopVirtualization.Models.ScalingHostPoolReference' -as [type]
                    $updatedRefs = @()
                    foreach ($hpr in @($spObj.HostPoolReference)) {
                        if ($null -eq $hpr) { continue }
                        $isTarget = ([string]$hpr.HostPoolArmPath -ieq [string]$spSnap['hostPoolArmPath'])
                        $nextEnabled = if ($isTarget) { $false } else { [bool]$hpr.ScalingPlanEnabled }
                        if ($null -ne $hprType) {
                            $refObj = [Activator]::CreateInstance($hprType)
                            $refObj.HostPoolArmPath = [string]$hpr.HostPoolArmPath
                            $refObj.ScalingPlanEnabled = $nextEnabled
                            $updatedRefs += $refObj
                        }
                        else {
                            $updatedRefs += [pscustomobject]@{
                                HostPoolArmPath    = [string]$hpr.HostPoolArmPath
                                ScalingPlanEnabled = $nextEnabled
                            }
                        }
                    }
                    [void](Update-AzWvdScalingPlan -ResourceGroupName $spRg -Name $spName -HostPoolReference $updatedRefs -DefaultProfile $spCtx -ErrorAction Stop)
                }
            }
        }
    }
    else {
        & $savePs
    }

    # 7 & 8. Compute & Firewall deallocation inside try/finally for Partial-Pause Still-Running Report
    $doSleep = {
        param([int]$Sec)
        if ($Sec -le 0) { return }
        if ($null -ne $SleepFn) { & $SleepFn $Sec } else { Start-Sleep -Seconds $Sec }
    }

    $midFlightFailed = $false
    $pendingVms = [System.Collections.Generic.List[string]]::new()
    foreach ($v in @($owned.VirtualMachines)) { $pendingVms.Add([string]$v) }
    $deallocVms = [System.Collections.Generic.List[string]]::new()
    if ($ps.Contains('deallocatedVmResourceIds') -and $null -ne $ps['deallocatedVmResourceIds']) {
        foreach ($dv in @($ps['deallocatedVmResourceIds'])) {
            if (-not [string]::IsNullOrWhiteSpace([string]$dv) -and -not $deallocVms.Contains([string]$dv)) {
                $deallocVms.Add([string]$dv)
                [void]$pendingVms.Remove([string]$dv)
            }
        }
    }

    $fwSnapsList = [System.Collections.Generic.List[object]]::new()
    $priorFwSnapById = @{}
    if ($ps.Contains('firewallSnapshots') -and $null -ne $ps['firewallSnapshots']) {
        foreach ($oldFwSnap in @($ps['firewallSnapshots'])) {
            if ($null -eq $oldFwSnap) { continue }
            $oldFwId = [string]$oldFwSnap['firewallResourceId']
            if (-not [string]::IsNullOrWhiteSpace($oldFwId) -and (([bool]$oldFwSnap['wasDeallocated']) -or ($oldFwSnap.Contains('pendingDeallocate') -and [bool]$oldFwSnap['pendingDeallocate']))) {
                $priorFwSnapById[$oldFwId] = $oldFwSnap
            }
        }
    }
    $probeContract = Get-ProbeContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $restrictedFwRegions = @($probeContract['capacityRestrictedFirewallRegions'])

    try {
        # Stage: compute_deallocating
        $ps['pausePhase'] = 'compute_deallocating'
        $ps['pendingVmResourceIds'] = @($pendingVms.ToArray())
        $ps['deallocatedVmResourceIds'] = @($deallocVms.ToArray())
        & $savePs

        foreach ($vmId in @($pendingVms.ToArray())) {
            if ($vmId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Compute/virtualMachines/([^/]+)\z') {
                $vmSub = $Matches[1]; $vmRg = $Matches[2]; $vmName = $Matches[3]
                $vmCtx = Get-ContextForSubscription -SubscriptionId $vmSub -PinnedContexts $pinnedContexts
                $vmStatusObj = Get-AzVM -ResourceGroupName $vmRg -Name $vmName -Status -DefaultProfile $vmCtx -ErrorAction Stop
                $statuses = if ($vmStatusObj.PSObject.Properties['Statuses'] -and $null -ne $vmStatusObj.Statuses) { @($vmStatusObj.Statuses) } else { @() }
                $isAlreadyDeallocated = (@($statuses | Where-Object { [string]$_.Code -ieq 'PowerState/deallocated' }).Count -gt 0)
                if ($isAlreadyDeallocated) {
                    [void]$pendingVms.Remove($vmId)
                    $ps['pendingVmResourceIds'] = @($pendingVms.ToArray())
                    & $savePs
                    continue
                }
                [void](Stop-AzVM -ResourceGroupName $vmRg -Name $vmName -Force -DefaultProfile $vmCtx -ErrorAction Stop)
                $confirmedDealloc = $false
                for ($p = 0; $p -lt 5; $p++) {
                    $chk = Get-AzVM -ResourceGroupName $vmRg -Name $vmName -Status -DefaultProfile $vmCtx -ErrorAction Stop
                    $chkSt = if ($chk.PSObject.Properties['Statuses'] -and $null -ne $chk.Statuses) { @($chk.Statuses) } else { @() }
                    if (@($chkSt | Where-Object { [string]$_.Code -ieq 'PowerState/deallocated' }).Count -gt 0) {
                        $confirmedDealloc = $true
                        break
                    }
                    & $doSleep 2
                }
                if (-not $confirmedDealloc) {
                    throw "VM '$vmName' did not reach PowerState/deallocated after Stop-AzVM (guest-stopped OS still incurs compute billing)."
                }
                [void]$pendingVms.Remove($vmId)
                if (-not $deallocVms.Contains($vmId)) { $deallocVms.Add($vmId) }
                $ps['pendingVmResourceIds'] = @($pendingVms.ToArray())
                $ps['deallocatedVmResourceIds'] = @($deallocVms.ToArray())
                & $savePs
            }
        }

        # Stage: firewall_deallocating
        $ps['pausePhase'] = 'firewall_deallocating'
        & $savePs

        if (@($owned.Firewalls).Count -eq 0) {
            Write-Host 'No run-owned Azure Firewall found; external hub NVA untouched.'
        }
        else {
            $ownedVnetSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($ov in @($owned.OwnedVnets)) { [void]$ownedVnetSet.Add([string]$ov) }
            $allowedPolicySubs = [string[]]@($ctxBundle.ApprovedSubs + $ctxBundle.ReadOnlySubs)

            foreach ($fwId in @($owned.Firewalls)) {
                if ($fwId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/azureFirewalls/([^/]+)\z') {
                    $fwSub = $Matches[1]; $fwRg = $Matches[2]; $fwName = $Matches[3]
                    $fwCtx = Get-ContextForSubscription -SubscriptionId $fwSub -PinnedContexts $pinnedContexts
                    $azfw = Get-AzFirewall -ResourceGroupName $fwRg -Name $fwName -DefaultProfile $fwCtx -ErrorAction Stop

                    $skuTier = if ($azfw.PSObject.Properties['Sku'] -and $null -ne $azfw.Sku -and $azfw.Sku.PSObject.Properties['Tier'] -and -not [string]::IsNullOrWhiteSpace([string]$azfw.Sku.Tier)) {
                        [string]$azfw.Sku.Tier
                    } else { 'Standard' }
                    $vHubId = if ($azfw.PSObject.Properties['VirtualHub'] -and $null -ne $azfw.VirtualHub -and $azfw.VirtualHub.PSObject.Properties['Id']) {
                        [string]$azfw.VirtualHub.Id
                    } else { '' }
                    $isSecuredHub = (-not [string]::IsNullOrWhiteSpace($vHubId))

                    $hasIpConfigs = ($azfw.PSObject.Properties['IpConfigurations'] -and $null -ne $azfw.IpConfigurations -and @($azfw.IpConfigurations).Count -gt 0)
                    $hasHubIps = ($azfw.PSObject.Properties['HubIPAddresses'] -and $null -ne $azfw.HubIPAddresses -and (
                        ($azfw.HubIPAddresses.PSObject.Properties['PublicIPs'] -and $null -ne $azfw.HubIPAddresses.PublicIPs -and (
                            ($azfw.HubIPAddresses.PublicIPs.PSObject.Properties['Count'] -and [int]$azfw.HubIPAddresses.PublicIPs.Count -gt 0) -or
                            ($azfw.HubIPAddresses.PublicIPs.PSObject.Properties['Addresses'] -and @($azfw.HubIPAddresses.PublicIPs.Addresses).Count -gt 0)
                        )) -or
                        ($azfw.HubIPAddresses.PSObject.Properties['PrivateIPAddress'] -and -not [string]::IsNullOrWhiteSpace([string]$azfw.HubIPAddresses.PrivateIPAddress))
                    ))

                    $pipIds = [System.Collections.Generic.List[string]]::new()
                    $vnetIdForFw = ''
                    $priorPrivIp = ''
                    if ($hasIpConfigs) {
                        foreach ($ipc in @($azfw.IpConfigurations)) {
                            if ($null -eq $ipc) { continue }
                            if ([string]::IsNullOrWhiteSpace($vnetIdForFw) -and $ipc.PSObject.Properties['Subnet'] -and $null -ne $ipc.Subnet -and [string]$ipc.Subnet.Id -match '\A(/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.Network/virtualNetworks/[^/]+)/subnets/') {
                                $vnetIdForFw = $Matches[1]
                            }
                            if ($ipc.PSObject.Properties['PublicIPAddress'] -and $null -ne $ipc.PublicIPAddress -and -not [string]::IsNullOrWhiteSpace([string]$ipc.PublicIPAddress.Id)) {
                                $pipIds.Add([string]$ipc.PublicIPAddress.Id)
                            }
                            if ([string]::IsNullOrWhiteSpace($priorPrivIp) -and $ipc.PSObject.Properties['PrivateIPAddress'] -and -not [string]::IsNullOrWhiteSpace([string]$ipc.PrivateIPAddress)) {
                                $priorPrivIp = [string]$ipc.PrivateIPAddress
                            }
                        }
                    }
                    $mgmtPipId = if ($azfw.PSObject.Properties['ManagementIpConfiguration'] -and $null -ne $azfw.ManagementIpConfiguration -and $azfw.ManagementIpConfiguration.PSObject.Properties['PublicIPAddress'] -and $null -ne $azfw.ManagementIpConfiguration.PublicIPAddress) {
                        [string]$azfw.ManagementIpConfiguration.PublicIPAddress.Id
                    } else { '' }
                    if ([string]::IsNullOrWhiteSpace($priorPrivIp) -and $hasHubIps -and $azfw.HubIPAddresses.PSObject.Properties['PrivateIPAddress']) {
                        $priorPrivIp = [string]$azfw.HubIPAddresses.PrivateIPAddress
                    }

                    $snap = [ordered]@{
                        firewallResourceId = $fwId
                        skuTier            = $skuTier
                        isSecuredHub       = $isSecuredHub
                        wasDeallocated     = $false
                    }
                    if (-not [string]::IsNullOrWhiteSpace($vHubId)) { $snap['virtualHubId'] = $vHubId }
                    if (-not [string]::IsNullOrWhiteSpace($vnetIdForFw)) { $snap['vnetResourceId'] = $vnetIdForFw }
                    if ($pipIds.Count -gt 0) { $snap['publicIpResourceIds'] = @($pipIds.ToArray()) }
                    if (-not [string]::IsNullOrWhiteSpace($mgmtPipId)) { $snap['managementIpResourceId'] = $mgmtPipId }
                    if (-not [string]::IsNullOrWhiteSpace($priorPrivIp)) { $snap['priorPrivateIp'] = $priorPrivIp }

                    if (-not $hasIpConfigs -and -not $hasHubIps) {
                        if ($priorFwSnapById.ContainsKey($fwId)) {
                            $prevSnap = $priorFwSnapById[$fwId]
                            $preserved = [ordered]@{
                                firewallResourceId = $fwId
                                skuTier            = [string]$prevSnap['skuTier']
                                isSecuredHub       = [bool]$prevSnap['isSecuredHub']
                                pendingDeallocate  = $false
                                wasDeallocated     = $true
                            }
                            foreach ($optK in @('virtualHubId', 'vnetResourceId', 'managementIpResourceId', 'priorPrivateIp')) {
                                if ($prevSnap.Contains($optK) -and -not [string]::IsNullOrWhiteSpace([string]$prevSnap[$optK])) {
                                    $preserved[$optK] = [string]$prevSnap[$optK]
                                }
                            }
                            if ($prevSnap.Contains('publicIpResourceIds') -and $null -ne $prevSnap['publicIpResourceIds']) {
                                $preserved['publicIpResourceIds'] = [string[]]@($prevSnap['publicIpResourceIds'] | ForEach-Object { [string]$_ })
                            }
                            $fwSnapsList.Add($preserved)
                            $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                            & $savePs
                            continue
                        }
                        $snap['pendingDeallocate'] = $false
                        $snap['wasDeallocated'] = $false
                        $snap['firewallSkipReason'] = 'already_deallocated'
                        $fwSnapsList.Add($snap)
                        $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                        & $savePs
                        continue
                    }

                    # KeepFirewall / non-lab IncludeFirewall gate BEFORE interactive shared-hub prompts
                    if ($KeepFirewall) {
                        $snap['firewallSkipReason'] = 'keep_firewall_flag'
                        $fwSnapsList.Add($snap)
                        $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                        & $savePs
                        continue
                    }
                    if (-not $isLab -and -not $IncludeFirewall) {
                        $snap['firewallSkipReason'] = 'non_lab_requires_include'
                        $fwSnapsList.Add($snap)
                        $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                        & $savePs
                        continue
                    }

                    # Capacity-restricted region check
                    $fwLoc = if ($azfw.PSObject.Properties['Location'] -and -not [string]::IsNullOrWhiteSpace([string]$azfw.Location)) {
                        ([string]$azfw.Location).ToLowerInvariant()
                    } else { ([string]$resolvedCfg['location']).ToLowerInvariant() }
                    if ($fwLoc -eq 'southcentralus') {
                        Write-Warning 'Azure Firewall in southcentralus carries zone-3 capacity restrictions per Microsoft Learn; re-allocation may fail if zone 3 is constrained.'
                    }
                    if ($restrictedFwRegions -contains $fwLoc) {
                        if ($Unattended -or -not $Force) {
                            $snap['firewallSkipReason'] = 'capacity_restricted_region'
                            $fwSnapsList.Add($snap)
                            $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                            & $savePs
                            continue
                        }
                    }

                    # External peering & Secured Hub check
                    $hasExternalPeering = $false
                    if (-not [string]::IsNullOrWhiteSpace($vnetIdForFw) -and $vnetIdForFw -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/virtualNetworks/([^/]+)\z') {
                        $fvSub = $Matches[1]; $fvRg = $Matches[2]; $fvName = $Matches[3]
                        $fvCtx = Get-ContextForSubscription -SubscriptionId $fvSub -PinnedContexts $pinnedContexts -ReadOnlyContexts $roContexts
                        if ($null -ne $fvCtx) {
                            $peerings = @(Get-AzVirtualNetworkPeering -ResourceGroupName $fvRg -VirtualNetworkName $fvName -DefaultProfile $fvCtx -ErrorAction SilentlyContinue)
                            foreach ($peer in $peerings) {
                                if ($null -ne $peer -and $peer.PSObject.Properties['RemoteVirtualNetwork'] -and $null -ne $peer.RemoteVirtualNetwork) {
                                    $remId = [string]$peer.RemoteVirtualNetwork.Id
                                    if (-not [string]::IsNullOrWhiteSpace($remId) -and -not $ownedVnetSet.Contains($remId)) {
                                        $hasExternalPeering = $true
                                        break
                                    }
                                }
                            }
                        }
                    }
                    if ($hasExternalPeering -or $isSecuredHub) {
                        $skipReasonShared = if ($isSecuredHub) { 'secured_hub_external_routing' } else { 'external_peering' }
                        $allowShared = $false
                        if (-not $Unattended) {
                            $sharedAck = Read-Host "Firewall '$fwName' has $skipReasonShared. Type 'PAUSE SHARED HUB FIREWALL' to deallocate"
                            if ($sharedAck -ceq 'PAUSE SHARED HUB FIREWALL') { $allowShared = $true }
                        }
                        if (-not $allowShared) {
                            $snap['firewallSkipReason'] = $skipReasonShared
                            $fwSnapsList.Add($snap)
                            $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                            & $savePs
                            continue
                        }
                    }

                    # DNAT private-IP check (Firewall NatRuleCollections + FirewallPolicy -> BasePolicy.Id max depth 5, cycle-checked, allowlist-checked)
                    $rfc1918Rx = [regex]::new('\A(?:10\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)|172\.(?:1[6-9]|2\d|3[0-1])\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)|192\.168\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d))\z', [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [timespan]::FromMilliseconds(100))
                    $hasPrivateDnat = $false
                    if ($azfw.PSObject.Properties['NatRuleCollections'] -and $null -ne $azfw.NatRuleCollections) {
                        foreach ($nc in @($azfw.NatRuleCollections)) {
                            if ($null -eq $nc -or -not $nc.PSObject.Properties['Rules']) { continue }
                            foreach ($nr in @($nc.Rules)) {
                                if ($null -eq $nr) { continue }
                                if ($nr.PSObject.Properties['TranslatedAddress'] -and $rfc1918Rx.IsMatch([string]$nr.TranslatedAddress)) {
                                    $hasPrivateDnat = $true
                                }
                                if ($nr.PSObject.Properties['TranslatedFqdn'] -and -not [string]::IsNullOrWhiteSpace([string]$nr.TranslatedFqdn)) {
                                    Write-Warning "Firewall '$fwName' contains FQDN-translated NAT rule '$($nr.Name)' which cannot be statically proven public vs RFC1918."
                                }
                            }
                        }
                    }

                    if (-not $hasPrivateDnat -and $azfw.PSObject.Properties['FirewallPolicy'] -and $null -ne $azfw.FirewallPolicy -and $azfw.FirewallPolicy.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$azfw.FirewallPolicy.Id)) {
                        $visitedPolicies = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        $curPolId = [string]$azfw.FirewallPolicy.Id
                        for ($depth = 0; $depth -lt 5 -and -not [string]::IsNullOrWhiteSpace($curPolId); $depth++) {
                            if (-not $visitedPolicies.Add($curPolId)) { break }
                            if ($curPolId -notmatch '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Network/firewallPolicies/([^/]+)\z') { break }
                            $polSub = $Matches[1]; $polRg = $Matches[2]; $polName = $Matches[3]
                            if (-not ($allowedPolicySubs | Where-Object { $_ -ieq $polSub })) {
                                Write-Warning "FirewallPolicy '$polName' in subscription '$polSub' is outside approvedSubscriptions/readOnlyPlatformSubscriptions; policy DNAT check skipped."
                                break
                            }
                            $polCtx = Get-ContextForSubscription -SubscriptionId $polSub -PinnedContexts $pinnedContexts -ReadOnlyContexts $roContexts
                            if ($null -eq $polCtx) { break }
                            $polObj = Get-AzFirewallPolicy -ResourceGroupName $polRg -Name $polName -DefaultProfile $polCtx -ErrorAction SilentlyContinue
                            if ($null -eq $polObj) { break }

                            $rcgs = if ($polObj.PSObject.Properties['RuleCollectionGroups'] -and $null -ne $polObj.RuleCollectionGroups) { @($polObj.RuleCollectionGroups) } else { @() }
                            foreach ($rcg in $rcgs) {
                                if ($null -eq $rcg) { continue }
                                $rcList = if ($rcg.PSObject.Properties['RuleCollections'] -and $null -ne $rcg.RuleCollections) {
                                    @($rcg.RuleCollections)
                                } elseif ($rcg.PSObject.Properties['Properties'] -and $null -ne $rcg.Properties -and $rcg.Properties.PSObject.Properties['RuleCollections']) {
                                    @($rcg.Properties.RuleCollections)
                                } else { @() }
                                foreach ($rc in $rcList) {
                                    if ($null -eq $rc) { continue }
                                    $rcType = if ($rc.PSObject.Properties['RuleCollectionType']) { [string]$rc.RuleCollectionType } else { '' }
                                    if ($rcType -and $rcType -ine 'FirewallPolicyNatRuleCollection') { continue }
                                    if (-not $rc.PSObject.Properties['Rules'] -or $null -eq $rc.Rules) { continue }
                                    foreach ($pr in @($rc.Rules)) {
                                        if ($null -eq $pr) { continue }
                                        if ($pr.PSObject.Properties['TranslatedAddress'] -and $rfc1918Rx.IsMatch([string]$pr.TranslatedAddress)) {
                                            $hasPrivateDnat = $true
                                        }
                                        if ($pr.PSObject.Properties['TranslatedFqdn'] -and -not [string]::IsNullOrWhiteSpace([string]$pr.TranslatedFqdn)) {
                                            Write-Warning "FirewallPolicy '$polName' contains FQDN-translated DNAT rule '$($pr.Name)' which cannot be statically proven public vs RFC1918."
                                        }
                                    }
                                }
                            }
                            $curPolId = if ($polObj.PSObject.Properties['BasePolicy'] -and $null -ne $polObj.BasePolicy -and $polObj.BasePolicy.PSObject.Properties['Id']) {
                                [string]$polObj.BasePolicy.Id
                            } else { '' }
                        }
                    }

                    if ($hasPrivateDnat -and ($Unattended -or -not $Force)) {
                        $snap['firewallSkipReason'] = 'dnat_private_ip'
                        $fwSnapsList.Add($snap)
                        $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                        & $savePs
                        continue
                    }

                    # Write-ahead topology persist & Deallocate()
                    $snap['pendingDeallocate'] = $true
                    $fwSnapsList.Add($snap)
                    $ps['firewallSnapshots'] = @($fwSnapsList.ToArray())
                    & $savePs

                    $azfw.Deallocate()
                    [void](Set-AzFirewall -AzureFirewall $azfw -DefaultProfile $fwCtx -ErrorAction Stop)
                    $snap['pendingDeallocate'] = $false
                    $snap['wasDeallocated'] = $true
                    & $savePs
                }
            }
        }
    }
    catch {
        $midFlightFailed = $true
        throw
    }
    finally {
        if ($midFlightFailed) {
            $bundleForRate = Get-DeployContract -RepoRoot $RepoRoot -ContractRoot $ContractRoot
            $rateCloud = [string]$resolvedCfg['cloud']
            $rateLoc = [string]$resolvedCfg['location']
            $vmSkuCfg = if ($resolvedCfg.Contains('virtualMachineSize')) { [string]$resolvedCfg['virtualMachineSize'] } else { 'Standard_D4ads_v5' }
            $vmSnapItem = @($bundleForRate.RetailPrices['items']) | Where-Object { [string]$_['cloud'] -eq $rateCloud -and [string]$_['region'] -eq $rateLoc -and [string]$_['meterKey'] -eq "vm:$vmSkuCfg" } | Select-Object -First 1
            $vmHrTxt = if ($null -ne $vmSnapItem) { "`$$($vmSnapItem['retailPrice'])/hr" } else { 'rate unavailable' }

            Write-Warning 'PARTIAL-PAUSE STILL-RUNNING REPORT: Mid-flight error interrupted -Pause; resources below may still be accruing hourly compute:'
            foreach ($remVm in @($pendingVms)) {
                Write-Warning "  - Running/unverified VM: $remVm (approx $vmHrTxt)"
            }
            $fwHandledIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($fwSnap in $fwSnapsList) {
                $fId = [string]$fwSnap['firewallResourceId']
                [void]$fwHandledIds.Add($fId)
                if (-not [bool]$fwSnap['wasDeallocated'] -and [string]$fwSnap['firewallSkipReason'] -ne 'already_deallocated') {
                    $fwMk = "firewall:$($fwSnap['skuTier'])"
                    $fwRateItem = @($bundleForRate.RetailPrices['items']) | Where-Object { [string]$_['cloud'] -eq $rateCloud -and [string]$_['region'] -eq $rateLoc -and [string]$_['meterKey'] -eq $fwMk } | Select-Object -First 1
                    $fwHrTxt = if ($null -ne $fwRateItem) { "`$$($fwRateItem['retailPrice'])/hr" } else { 'rate unavailable' }
                    Write-Warning "  - Running/unverified Firewall ($($fwSnap['skuTier'])): $fId (approx $fwHrTxt)"
                }
            }
            foreach ($uninspectedFw in @($owned.Firewalls)) {
                if (-not $fwHandledIds.Contains([string]$uninspectedFw)) {
                    $fwStdItem = @($bundleForRate.RetailPrices['items']) | Where-Object { [string]$_['cloud'] -eq $rateCloud -and [string]$_['region'] -eq $rateLoc -and [string]$_['meterKey'] -eq 'firewall:Standard' } | Select-Object -First 1
                    $fwStdTxt = if ($null -ne $fwStdItem) { "approx `$$($fwStdItem['retailPrice'])/hr if Standard" } else { 'hourly meter active if allocated' }
                    Write-Warning "  - Running/unverified Firewall: $uninspectedFw ($fwStdTxt)"
                }
            }
        }
    }

    # 9. Finalize paused state + residual burn report
    $finalBurn = & $computeBurnSafe @($fwSnapsList.ToArray())
    $ps['residualBurnSummary'] = $finalBurn.Summary
    $ps['pausePhase'] = 'paused'
    $ps['isPaused'] = $true
    & $savePs

    if ($finalBurn.Summary['isLowerBound']) {
        Write-Warning "LOWER BOUND RESIDUAL BURN: Some meters are unavailable ($($finalBurn.Summary['unknownMeters'] -join ', ')); standing burn >= `$$($finalBurn.Summary['hourlyUsd'])/hr."
    }
    if ($finalBurn.Summary['anfCapacityPoolWarning']) {
        Write-Warning 'ANF CAPACITY POOL WARNING: Azure NetApp Files 1 TiB min / 4 TiB FederalAVD floor remains burning continuously while paused.'
    }
    Write-Host "Paused cleanly. $($finalBurn.ComparisonNote)"

    return [pscustomobject]@{
        ExitCode            = 0
        AlreadyPaused       = $false
        CheckpointData      = $cpData
        ResidualBurnSummary = $finalBurn.Summary
        ResidualBurnReport  = $finalBurn
    }
}

function Invoke-FederalAvdResumePaused {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'OutputPath', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'AllowInRepo', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'SleepFn', Justification = 'Parameter retained for API parity with avd-ops@be7e2d6c.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [string]$TenantId,
        [string[]]$ApprovedSubscriptions = @(),
        [switch]$Unattended,
        [string]$OutputPath,
        [switch]$AllowInRepo,
        [switch]$HeadlessDeviceCode,
        [string]$HmacKeyDirectory,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        [scriptblock]$PinContextFn,
        [scriptblock]$SleepFn,
        [string]$RepoRoot,
        [string]$ContractRoot
    )

    $ctxBundle = Get-VerifiedCheckpointForLifecycle -CheckpointPath $CheckpointPath -TenantId $TenantId -ApprovedSubscriptions $ApprovedSubscriptions `
        -Unattended:$Unattended -HeadlessDeviceCode:$HeadlessDeviceCode -HmacKeyDirectory $HmacKeyDirectory -PinContextFn $PinContextFn -RepoRoot $RepoRoot -ContractRoot $ContractRoot
    $cpData = $ctxBundle.CheckpointData
    $cpPath = $ctxBundle.CheckpointPath
    $cpDir = $ctxBundle.CheckpointDir
    $pinnedContexts = $ctxBundle.PinnedContexts
    $writeSubs = $ctxBundle.ApprovedSubs
    $roSubs = $ctxBundle.ReadOnlySubs

    if (-not $cpData.Contains('pausedState') -or $cpData['pausedState'] -isnot [System.Collections.IDictionary]) {
        throw 'Checkpoint does not contain pausedState; nothing to resume from pause.'
    }
    $ps = $cpData['pausedState']
    $psIsPaused = [bool]$ps['isPaused']
    $psPhase = [string]$ps['pausePhase']
    if (-not $psIsPaused -and $psPhase -eq 'active') {
        Write-Host 'Deployment is already active (isPaused=false, pausePhase=active).'
        return [pscustomobject]@{ ExitCode = 0; AlreadyActive = $true; CheckpointData = $cpData }
    }

    $savePs = {
        Save-DeployCheckpoint -CheckpointPath $cpPath -CheckpointData $cpData -OutputPath $cpDir -HmacKeyDirectory $HmacKeyDirectory
    }

    # Step 1: Re-allocate run-owned Azure Firewall first (resuming_firewall)
    $ps['pausePhase'] = 'resuming_firewall'
    & $savePs

    $fwSnaps = if ($ps.Contains('firewallSnapshots') -and $null -ne $ps['firewallSnapshots']) { @($ps['firewallSnapshots']) } else { @() }
    foreach ($snap in $fwSnaps) {
        if ($null -eq $snap) { continue }
        $needsAlloc = ([bool]$snap['wasDeallocated']) -or ($snap.Contains('pendingDeallocate') -and [bool]$snap['pendingDeallocate'])
        if (-not $needsAlloc) { continue }

        $fwId = [string]$snap['firewallResourceId']
        $parsedFw = Test-ArmResourceIdSemantic -ResourceId $fwId -ExpectedProviderAndType 'Microsoft.Network/azureFirewalls' -ApprovedSubscriptions $writeSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
        if ($roSubs | Where-Object { $_ -ieq $parsedFw.SubscriptionId }) {
            throw "Refusing Firewall allocation in read-only subscription '$($parsedFw.SubscriptionId)'."
        }
        $fwCtx = Get-ContextForSubscription -SubscriptionId $parsedFw.SubscriptionId -PinnedContexts $pinnedContexts
        $azfw = Get-AzFirewall -ResourceGroupName $parsedFw.ResourceGroupName -Name $parsedFw.ResourceName -DefaultProfile $fwCtx -ErrorAction Stop

        $hasIpConfigs = ($azfw.PSObject.Properties['IpConfigurations'] -and $null -ne $azfw.IpConfigurations -and @($azfw.IpConfigurations).Count -gt 0)
        $hasHubIps = ($azfw.PSObject.Properties['HubIPAddresses'] -and $null -ne $azfw.HubIPAddresses -and (
            ($azfw.HubIPAddresses.PSObject.Properties['PublicIPs'] -and $null -ne $azfw.HubIPAddresses.PublicIPs -and (
                ($azfw.HubIPAddresses.PublicIPs.PSObject.Properties['Count'] -and [int]$azfw.HubIPAddresses.PublicIPs.Count -gt 0) -or
                ($azfw.HubIPAddresses.PublicIPs.PSObject.Properties['Addresses'] -and @($azfw.HubIPAddresses.PublicIPs.Addresses).Count -gt 0)
            )) -or
            ($azfw.HubIPAddresses.PSObject.Properties['PrivateIPAddress'] -and -not [string]::IsNullOrWhiteSpace([string]$azfw.HubIPAddresses.PrivateIPAddress))
        ))

        if (-not $hasIpConfigs -and -not $hasHubIps) {
            if ([bool]$snap['isSecuredHub']) {
                $vhubId = [string]$snap['virtualHubId']
                [void](Test-ArmResourceIdSemantic -ResourceId $vhubId -ExpectedProviderAndType 'Microsoft.Network/virtualHubs' -ApprovedSubscriptions $writeSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot)
                $azfw.Allocate($vhubId)
            }
            else {
                $vnetId = [string]$snap['vnetResourceId']
                $parsedVnet = Test-ArmResourceIdSemantic -ResourceId $vnetId -ExpectedProviderAndType 'Microsoft.Network/virtualNetworks' -ApprovedSubscriptions $writeSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                $vnetCtx = Get-ContextForSubscription -SubscriptionId $parsedVnet.SubscriptionId -PinnedContexts $pinnedContexts
                $vnetObj = Get-AzVirtualNetwork -ResourceGroupName $parsedVnet.ResourceGroupName -Name $parsedVnet.ResourceName -DefaultProfile $vnetCtx -ErrorAction Stop

                $dpPips = [System.Collections.Generic.List[object]]::new()
                if ($snap.Contains('publicIpResourceIds') -and $null -ne $snap['publicIpResourceIds']) {
                    foreach ($pipId in @($snap['publicIpResourceIds'])) {
                        $parsedPip = Test-ArmResourceIdSemantic -ResourceId ([string]$pipId) -ExpectedProviderAndType 'Microsoft.Network/publicIPAddresses' -ApprovedSubscriptions $writeSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                        $pipCtx = Get-ContextForSubscription -SubscriptionId $parsedPip.SubscriptionId -PinnedContexts $pinnedContexts
                        $dpPips.Add((Get-AzPublicIpAddress -ResourceGroupName $parsedPip.ResourceGroupName -Name $parsedPip.ResourceName -DefaultProfile $pipCtx -ErrorAction Stop))
                    }
                }
                $mgmtPipObj = $null
                if ($snap.Contains('managementIpResourceId') -and -not [string]::IsNullOrWhiteSpace([string]$snap['managementIpResourceId'])) {
                    $parsedMgmt = Test-ArmResourceIdSemantic -ResourceId ([string]$snap['managementIpResourceId']) -ExpectedProviderAndType 'Microsoft.Network/publicIPAddresses' -ApprovedSubscriptions $writeSubs -RepoRoot $RepoRoot -ContractRoot $ContractRoot
                    $mgmtCtx = Get-ContextForSubscription -SubscriptionId $parsedMgmt.SubscriptionId -PinnedContexts $pinnedContexts
                    $mgmtPipObj = Get-AzPublicIpAddress -ResourceGroupName $parsedMgmt.ResourceGroupName -Name $parsedMgmt.ResourceName -DefaultProfile $mgmtCtx -ErrorAction Stop
                }

                if ($null -ne $mgmtPipObj -and $dpPips.Count -gt 0) {
                    $azfw.Allocate($vnetObj, @($dpPips.ToArray()), $mgmtPipObj)
                }
                elseif ($null -ne $mgmtPipObj) {
                    $azfw.Allocate($vnetObj, $null, $mgmtPipObj)
                }
                else {
                    $azfw.Allocate($vnetObj, @($dpPips.ToArray()))
                }
            }
            $updatedFw = Set-AzFirewall -AzureFirewall $azfw -DefaultProfile $fwCtx -ErrorAction Stop
            if ($null -eq $updatedFw) {
                $updatedFw = Get-AzFirewall -ResourceGroupName $parsedFw.ResourceGroupName -Name $parsedFw.ResourceName -DefaultProfile $fwCtx -ErrorAction SilentlyContinue
            }
            $newPrivIp = ''
            if ($null -ne $updatedFw) {
                if ($updatedFw.PSObject.Properties['IpConfigurations'] -and @($updatedFw.IpConfigurations).Count -gt 0) {
                    $newPrivIp = [string]@($updatedFw.IpConfigurations)[0].PrivateIPAddress
                }
                elseif ($updatedFw.PSObject.Properties['HubIPAddresses'] -and $null -ne $updatedFw.HubIPAddresses) {
                    $newPrivIp = [string]$updatedFw.HubIPAddresses.PrivateIPAddress
                }
            }
            $priorPrivIp = if ($snap.Contains('priorPrivateIp')) { [string]$snap['priorPrivateIp'] } else { '' }
            if (-not [string]::IsNullOrWhiteSpace($priorPrivIp) -and -not [string]::IsNullOrWhiteSpace($newPrivIp) -and $priorPrivIp -ne $newPrivIp) {
                Write-Warning "HIGH-SEVERITY DRIFT WARNING: Re-allocated Azure Firewall '$($parsedFw.ResourceName)' private IP changed from $priorPrivIp to $newPrivIp! Update UDR 0.0.0.0/0 VirtualAppliance next-hop IPs immediately."
            }
        }
        $snap['wasDeallocated'] = $false
        $snap['pendingDeallocate'] = $false
        & $savePs
    }

    # Step 2: Start VMs (resuming_compute)
    $ps['pausePhase'] = 'resuming_compute'
    & $savePs

    $vmIdsToStart = [System.Collections.Generic.List[string]]::new()
    $vmIdSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($listKey in @('deallocatedVmResourceIds', 'pendingVmResourceIds')) {
        if ($ps.Contains($listKey) -and $null -ne $ps[$listKey]) {
            foreach ($vid in @($ps[$listKey])) {
                $vs = [string]$vid
                if (-not [string]::IsNullOrWhiteSpace($vs) -and $vmIdSet.Add($vs)) { $vmIdsToStart.Add($vs) }
            }
        }
    }

    $vmSuccessByName = @{}
    $anyMutationFailed = $false
    foreach ($vmId in $vmIdsToStart) {
        if ($vmId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Compute/virtualMachines/([^/]+)\z') {
            $vmSub = $Matches[1]; $vmRg = $Matches[2]; $vmName = $Matches[3]
            $vmCtx = Get-ContextForSubscription -SubscriptionId $vmSub -PinnedContexts $pinnedContexts
            try {
                $vmSt = Get-AzVM -ResourceGroupName $vmRg -Name $vmName -Status -DefaultProfile $vmCtx -ErrorAction Stop
                $statuses = if ($vmSt.PSObject.Properties['Statuses'] -and $null -ne $vmSt.Statuses) { @($vmSt.Statuses) } else { @() }
                $isRunning = (@($statuses | Where-Object { [string]$_.Code -ieq 'PowerState/running' }).Count -gt 0)
                if (-not $isRunning) {
                    [void](Start-AzVM -ResourceGroupName $vmRg -Name $vmName -DefaultProfile $vmCtx -ErrorAction Stop)
                }
                $vmSuccessByName[$vmName] = $true
            }
            catch {
                $vmSuccessByName[$vmName] = $false
                $anyMutationFailed = $true
                Write-Warning "Failed starting VM '$vmName': $($_.Exception.Message)"
            }
        }
    }

    # Step 3: Restore AllowNewSession gated on Start-AzVM success (restoring_drain)
    $ps['pausePhase'] = 'restoring_drain'
    & $savePs

    $hpId = if ($ps.Contains('hostPoolResourceId')) { [string]$ps['hostPoolResourceId'] } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($hpId) -and $hpId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/hostPools/([^/]+)\z') {
        $hpSub = $Matches[1]; $hpRg = $Matches[2]; $hpName = $Matches[3]
        $hpCtx = Get-ContextForSubscription -SubscriptionId $hpSub -PinnedContexts $pinnedContexts
        foreach ($shSnap in @($ps['sessionHostAllowNewSessionSnapshot'])) {
            if ($null -eq $shSnap) { continue }
            $shHost = [string]$shSnap['hostName']
            $priorAllow = [bool]$shSnap['priorAllowNewSession']
            $leafHost = ($shHost -split '\.')[0]

            $vmOk = $true
            foreach ($vk in $vmSuccessByName.Keys) {
                if ($vk -ieq $shHost -or $vk -ieq $leafHost) {
                    $vmOk = [bool]$vmSuccessByName[$vk]
                    break
                }
            }
            if ($priorAllow -and -not $vmOk) {
                Write-Warning "Skipping AllowNewSession=$true restore for '$shHost' because Start-AzVM failed."
                continue
            }
            try {
                [void](Update-AzWvdSessionHost -ResourceGroupName $hpRg -HostPoolName $hpName -Name $shHost -AllowNewSession:$priorAllow -DefaultProfile $hpCtx -ErrorAction Stop)
            }
            catch {
                $anyMutationFailed = $true
                Write-Warning "Failed restoring AllowNewSession=$priorAllow on '$shHost': $($_.Exception.Message)"
            }
        }
    }

    # Step 4: Restore exact priorScalingPlanEnabled (restoring_scaling)
    $ps['pausePhase'] = 'restoring_scaling'
    & $savePs

    foreach ($spSnap in @($ps['scalingPlanSnapshots'])) {
        if ($null -eq $spSnap) { continue }
        $spId = [string]$spSnap['scalingPlanResourceId']
        $targetHpPath = [string]$spSnap['hostPoolArmPath']
        $priorEnabled = [bool]$spSnap['priorScalingPlanEnabled']
        if ($spId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/scalingPlans/([^/]+)\z') {
            $spSub = $Matches[1]; $spRg = $Matches[2]; $spName = $Matches[3]
            $spCtx = Get-ContextForSubscription -SubscriptionId $spSub -PinnedContexts $pinnedContexts
            try {
                $spObj = Get-AzWvdScalingPlan -ResourceGroupName $spRg -Name $spName -DefaultProfile $spCtx -ErrorAction Stop
                $hprType = 'Microsoft.Azure.PowerShell.Cmdlets.DesktopVirtualization.Models.ScalingHostPoolReference' -as [type]
                $updatedRefs = @()
                foreach ($hpr in @($spObj.HostPoolReference)) {
                    if ($null -eq $hpr) { continue }
                    $isMatch = ([string]$hpr.HostPoolArmPath -ieq $targetHpPath)
                    $nextEnabled = if ($isMatch) { $priorEnabled } else { [bool]$hpr.ScalingPlanEnabled }
                    if ($null -ne $hprType) {
                        $refObj = [Activator]::CreateInstance($hprType)
                        $refObj.HostPoolArmPath = [string]$hpr.HostPoolArmPath
                        $refObj.ScalingPlanEnabled = $nextEnabled
                        $updatedRefs += $refObj
                    }
                    else {
                        $updatedRefs += [pscustomobject]@{
                            HostPoolArmPath    = [string]$hpr.HostPoolArmPath
                            ScalingPlanEnabled = $nextEnabled
                        }
                    }
                }
                [void](Update-AzWvdScalingPlan -ResourceGroupName $spRg -Name $spName -HostPoolReference $updatedRefs -DefaultProfile $spCtx -ErrorAction Stop)
            }
            catch {
                $anyMutationFailed = $true
                Write-Warning "Failed restoring ScalingPlan '$spName' to priorScalingPlanEnabled=${priorEnabled}: $($_.Exception.Message)"
            }
        }
    }

    # Step 5: Verify host availability & finalize
    if ($anyMutationFailed) {
        $ps['isPaused'] = $true
        & $savePs
        return [pscustomobject]@{
            ExitCode       = 1
            CheckpointData = $cpData
            Message        = 'One or more -ResumePaused operations failed; checkpoint remains paused for retry.'
        }
    }

    $hostStatuses = @()
    $anyUnavailable = $false
    if (-not [string]::IsNullOrWhiteSpace($hpId) -and $hpId -match '\A/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.DesktopVirtualization/hostPools/([^/]+)\z') {
        $hpSub = $Matches[1]; $hpRg = $Matches[2]; $hpName = $Matches[3]
        $hpCtx = Get-ContextForSubscription -SubscriptionId $hpSub -PinnedContexts $pinnedContexts
        $liveHosts = @(Get-AzWvdSessionHost -ResourceGroupName $hpRg -HostPoolName $hpName -DefaultProfile $hpCtx -ErrorAction SilentlyContinue)
        foreach ($lh in $liveHosts) {
            if ($null -eq $lh) { continue }
            $stVal = if ($lh.PSObject.Properties['Status']) { [string]$lh.Status } else { 'Unknown' }
            $alVal = if ($lh.PSObject.Properties['AllowNewSession']) { [bool]$lh.AllowNewSession } else { $false }
            if ($stVal -ieq 'Unavailable') { $anyUnavailable = $true }
            $hostStatuses += [pscustomobject]@{ Name = [string]$lh.Name; Status = $stVal; AllowNewSession = $alVal }
        }
        if ($anyUnavailable) {
            Write-Warning 'One or more session hosts still report Unavailable immediately after Start-AzVM (RDAgent boot registration delay expected).'
        }
    }

    $ps['isPaused'] = $false
    $ps['pausePhase'] = 'active'
    $ps['resumedAtUtc'] = $NowUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $ps['pendingVmResourceIds'] = @()
    & $savePs

    return [pscustomobject]@{
        ExitCode       = 0
        CheckpointData = $cpData
        HostStatuses   = $hostStatuses
        AnyUnavailable = $anyUnavailable
    }
}

#endregion

Export-ModuleMember -Function @(
    'ConvertTo-ByoDeployerHandoff',
    'Get-DeployContract',
    'Get-DeployContractRegex',
    'Test-RequiredAzCommands',
    'Resolve-DeployExitCodePrecedence',
    'Assert-SafeLocalPath',
    'Test-IsOneDrivePath',
    'Test-IsInsideGitRepo',
    'New-HardenedDirectory',
    'Write-AtomicHardenedFile',
    'Clear-StaleStagingDirs',
    'Protect-DeploySecrets',
    'Add-RunScopedMaskValue',
    'Clear-RunScopedMaskValues',
    'Initialize-DeployLogger',
    'Write-DeployLog',
    'Close-DeployLogger',
    'Read-DeployJsonSafe',
    'Test-IsoUtcTimestamp',
    'Test-DeployJsonSchema',
    'Test-ArmResourceIdSemantic',
    'ConvertTo-CanonicalJson',
    'ConvertTo-AvdJcsJson',
    'Resolve-AvdJcsSortedItems',
    'Get-AvdJcsSha256',
    'Get-Sha256Hex',
    'Get-DeployCheckpointHmac',
    'Test-DeployCheckpointHmac',
    'Get-ProbeContract',
    'New-ProbeOnlyDeployCheckpoint',
    'ConvertTo-PublicRedactedText',
    'Assert-PublicRedactedBytes',
    'Test-FederalAvdCheckout',
    'Assert-TemplateSecureStringParam',
    'Initialize-DeployAzContext',
    'Assert-PinnedAzContext',
    'Assert-WriteVsReadOnlyDisjoint',
    'Test-IsLabSubscription',
    'Test-DeploySecurityWaivers',
    'Resolve-DeployCloudParity',
    'Set-DeployVerificationState',
    'Test-DeployPreflight',
    'New-DeployPricesHttpHandler',
    'Get-DeployPrices',
    'Assert-DeployLivePricingPolicy',
    'Get-DeployCostEstimate',
    'Confirm-SpendGate',
    'Test-SessionHostVmApplications',
    'New-InertParametersFile',
    'Get-RecursiveDeploymentResources',
    'Merge-CapturedResourcesIntoCheckpoint',
    'Set-DeployLogAnalyticsWorkspaceCap',
    'Invoke-FederalAvdStage',
    'Resume-FederalAvdDeploy',
    'Invoke-FederalAvdTeardown',
    'Export-FederalAvdHandoff',
    'Write-DeploySummaryReport',
    'Register-DeployCancellationHandlers',
    'Unregister-DeployCancellationHandlers',
    'Invoke-FederalAvdCli',
    'Test-Rfc1918Cidr',
    'Get-GreenfieldSubnetPlan',
    'Test-BrownfieldSubnetCapacity',
    'ConvertTo-SafeCsvCell',
    'Get-CostComparison5Model',
    'Get-ExpensiveComponentCallouts',
    'New-PricingCalculatorCsv',
    'New-CostComparisonJson',
    'New-ExecutiveSummaryMarkdown',
    'New-DeployWorkflowYaml',
    'New-OidcBootstrapChecklist',
    'New-DeploymentGuideMarkdown',
    'Test-BrownfieldSubnetPreflight',
    'Invoke-BrownfieldLiveEgressProbe',
    'Get-VerifiedCheckpointForLifecycle',
    'Resolve-CheckpointLifecycleResources',
    'Get-DeployResidualBurnReport',
    'Invoke-FederalAvdPause',
    'Invoke-FederalAvdResumePaused'
)
