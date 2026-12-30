# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
    Deterministic, non-LLM L1 single-host containment and safe auto-revert runbook (ADR 0047).

.DESCRIPTION
    Isolates at most one compromised AVD session host when dual correlated deterministic signals
    agree on the same canonical ARM VM resource ID within a bounded correlation window. Performs
    session-host drain (allowNewSession = false), sets avd-scaling-exclude=true (note: excludes
    only the tagged VM from scaling actions; Autoscale-managed pools may still start standby
    replacement hosts until -ReadmitHost or Scaling Plan adjustment), and swaps the primary NIC
    NSG to a quarantine NSG blocking Internet, VirtualNetwork, and IMDS (169.254.169.254/32).

    Separate pre-check chains prevent -Action Revert from deadlocking on kill-switch state,
    missing signals, or concurrency caps. Under Wave 3 (ADR 0079 / ADR 0047 amendment),
    -RetainQuarantineNsgOnAutoRevert defaults to $true so timed expiry retains the quarantine
    NSG and allowNewSession = false until explicit human release (-ForceRevert) or verified
    false-positive clearing (-VerifiedFalsePositiveClear), followed by -ReadmitHost after
    completing the pure read-only P4 L3 DART 4582026 checklist. IMDS NSG blocking (AVD-T11:
    AzurePlatformIMDS vs literal 169.254.169.254/32) is flagged -ImdsBlockLabVerified $false
    until Class B lab verification, paired with a WireServer-safe (168.63.129.16) guest Windows
    Firewall Run Command fallback generator.

    Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ARM REST with Managed Identity
    endpoint or Get-AzAccessToken (no external Az modules required inside Azure Automation).

.PARAMETER Action
    Operation to execute: Isolate, Revert, or Status.

.PARAMETER HostPoolResourceId
    Canonical ARM resource ID of the target AVD host pool.

.PARAMETER TargetVmResourceId
    Canonical ARM resource ID of the target session-host virtual machine.

.PARAMETER QuarantineNsgId
    Canonical ARM resource ID of the quarantine NSG attached during isolation.

.PARAMETER AllowedResourceGroupNames
    Resource group names explicitly allowed in scope for isolation and revert.

.PARAMETER PrimarySignal
    Hashtable describing the first correlated signal (SourceCategory, ResourceId, TimestampUtc, TriggeredBy).

.PARAMETER SecondarySignal
    Hashtable describing the second correlated signal (SourceCategory, ResourceId, TimestampUtc, TriggeredBy).

.PARAMETER PrimaryAlertId
    Optional canonical ARM alert resource ID corresponding to PrimarySignal for server-side provenance verification.

.PARAMETER SecondaryAlertId
    Optional canonical ARM alert resource ID corresponding to SecondarySignal for server-side provenance verification.

.PARAMETER VerifyAlertProvenance
    When set (or automatically inside live Automation jobs with DeterministicAlert triggers), verifies both alerts server-side via Microsoft.AlertsManagement.

.PARAMETER AutomationAccountResourceId
    Optional canonical ARM resource ID of the containment Automation Account used to query server-side job-minute usage.

.PARAMETER StateAutomationAccountId
    Optional canonical ARM resource ID of the dedicated, zero-runbook state Automation Account holding mutable quarantine state outside VM tags.

.PARAMETER RevertRunbookName
    Optional Automation runbook name used to register a one-shot auto-revert schedule during -Action Isolate when -AutomationAccountResourceId is also supplied.

.PARAMETER ContainmentEnabled
    Local fallback kill-switch value used only when running outside Azure Automation.
    An Automation Account variable returning false always overrides this parameter.

.PARAMETER AutoRevertMinutes
    Minutes for the drain/clearing evaluation window (bounded 5..60, default 15).

.PARAMETER RetainQuarantineNsgOnAutoRevert
    When $true (Wave 3 default), timed expiry retains the quarantine NSG until -ForceRevert or -VerifiedFalsePositiveClear.

.PARAMETER ImdsBlockLabVerified
    Explicit flag indicating IMDS NSG blocking (AzurePlatformIMDS vs literal 169.254.169.254/32) completed Class B lab verification (default $false).

.PARAMETER VerifiedFalsePositiveClear
    Operator or verified false-positive clearing gate permitting -Action Revert to release the quarantine NSG without -ForceRevert.

.PARAMETER MinAvailableHosts
    Minimum healthy available session hosts required to remain after isolating one host (default 1).

.PARAMETER MaxConcurrentQuarantined
    Maximum number of hosts allowed in isolated state concurrently in the pool (default 1).

.PARAMETER CorrelationWindowMinutes
    Maximum age (minutes) and skew between correlated dual signals (default 15).

.PARAMETER UsedMonthlyJobMinutes
    Fallback monthly Automation Basic job minutes consumed when -AutomationAccountResourceId is omitted.

.PARAMETER MonthlyJobMinutesBudget
    Circuit breaker threshold for Automation Basic job minutes before refusing new isolates (default 400 of 500 free).

.PARAMETER ForceRevert
    Operator override permitting -Action Revert before expiry, while avd-quarantine-hold=true, or when prev-nsg is missing.

.PARAMETER ReadmitHost
    Operator flag restoring allowNewSession and avd-scaling-exclude during -Action Revert after L3 checklist completion.

.PARAMETER NowUtc
    Current UTC timestamp (injectable for deterministic offline testing).

.PARAMETER ArmEndpoint
    Azure Resource Manager base endpoint (allowlisted commercial or sovereign ARM URLs only).
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Isolate', 'Revert', 'Status')]
    [string] $Action,

    [Parameter(Mandatory)]
    [string] $HostPoolResourceId,

    [Parameter(Mandatory)]
    [string] $TargetVmResourceId,

    [Parameter(Mandatory)]
    [string] $QuarantineNsgId,

    [Parameter(Mandatory)]
    [string[]] $AllowedResourceGroupNames,

    [hashtable] $PrimarySignal,

    [hashtable] $SecondarySignal,

    [string] $PrimaryAlertId = '',

    [string] $SecondaryAlertId = '',

    [switch] $VerifyAlertProvenance,

    [string] $AutomationAccountResourceId = '',

    [string] $StateAutomationAccountId = '',

    [string] $RevertRunbookName = '',

    [bool] $ContainmentEnabled = $false,

    [ValidateRange(5, 60)]
    [int] $AutoRevertMinutes = 15,

    [bool] $RetainQuarantineNsgOnAutoRevert = $true,

    [bool] $ImdsBlockLabVerified = $false,

    [ValidateRange(1, 100)]
    [int] $MinAvailableHosts = 1,

    [ValidateRange(1, 10)]
    [int] $MaxConcurrentQuarantined = 1,

    [ValidateRange(1, 60)]
    [int] $CorrelationWindowMinutes = 15,

    [int] $UsedMonthlyJobMinutes = 0,

    [ValidateRange(50, 450)]
    [int] $MonthlyJobMinutesBudget = 400,

    [switch] $ForceRevert,

    [switch] $VerifiedFalsePositiveClear,

    [switch] $ReadmitHost,

    [datetime] $NowUtc = [datetime]::UtcNow,

    [string] $ArmEndpoint = 'https://management.azure.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$apiAvd = '2024-04-03'
$apiCompute = '2024-07-01'
$apiNetwork = '2023-11-01'
$apiTags = '2021-04-01'
$apiAutomation = '2023-11-01'
$apiAlerts = '2019-05-05-preview'

# Anchor strictly with \z (not $) so trailing newlines never pass .NET/PowerShell regexes.
$script:VmIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.Compute/virtualMachines/([A-Za-z0-9._-]+)\z'
$script:NsgIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.Network/networkSecurityGroups/([A-Za-z0-9._-]+)\z'
$script:HostPoolIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.DesktopVirtualization/hostPools/([A-Za-z0-9._-]+)\z'
$script:AutomationAccountIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.Automation/automationAccounts/([A-Za-z0-9._-]+)\z'
$script:AlertIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.AlertsManagement/alerts/([0-9a-fA-F-]{36}|[A-Za-z0-9._-]+)\z'

$script:AllowedMonitorServices = @(
    'ActivityLog Administrative',
    'Log Alerts V2',
    'Platform',
    'SmartDetector'
)

$script:TagState = 'avd-quarantine-state'
$script:TagSince = 'avd-quarantine-utc'
$script:TagExpires = 'avd-quarantine-expires-utc'
$script:TagPrevNsg = 'avd-quarantine-prev-nsg'
$script:TagPrevAllow = 'avd-quarantine-prev-allow-new-session'
$script:TagPrevScaling = 'avd-quarantine-prev-scaling-exclude'
$script:TagScalingExclude = 'avd-scaling-exclude'
$script:TagReverted = 'avd-quarantine-reverted-utc'
$script:TagHold = 'avd-quarantine-hold'
$script:TagHoldExpires = 'avd-quarantine-hold-expires-utc'
$script:TagRevertSchedule = 'avd-quarantine-revert-schedule'
$script:TagExclude = 'avd-containment-exclude'
$script:TagCanary = 'avd-security-canary'

$script:AllowedArmEndpoints = @(
    'https://management.azure.com',
    'https://management.usgovcloudapi.net',
    'https://management.chinacloudapi.cn'
)
$script:LocalContainmentEnabled = [bool]$ContainmentEnabled
$script:LocalRetainQuarantineNsg = [bool]$RetainQuarantineNsgOnAutoRevert
$script:LocalImdsBlockLabVerified = [bool]$ImdsBlockLabVerified
$script:ResolvedArmEndpoint = $ArmEndpoint.TrimEnd('/')
$script:CachedToken = $null
$script:MaxHoldDays = 7

function Get-ObjValue {
    param([object] $Obj, [string] $Name, [object] $Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Test-SafeArmSegment {
    param(
        [string] $Segment,
        [switch] $IsResourceGroup
    )
    if ([string]::IsNullOrWhiteSpace($Segment)) { return $false }
    if ($Segment -eq '.' -or $Segment -eq '..') { return $false }
    if ($IsResourceGroup -and $Segment.EndsWith('.')) { return $false }
    return $true
}

function Test-ValidArmResourceId {
    param(
        [string] $ResourceId,
        [string] $Pattern
    )
    if ([string]::IsNullOrEmpty($ResourceId)) { return $null }
    if ($ResourceId.IndexOfAny([char[]]@("`r", "`n")) -ge 0) { return $null }
    $m = [regex]::Match($ResourceId, $Pattern)
    if (-not $m.Success) { return $null }
    if (-not (Test-SafeArmSegment -Segment $m.Groups[2].Value -IsResourceGroup)) { return $null }
    if (-not (Test-SafeArmSegment -Segment $m.Groups[3].Value)) { return $null }
    return $m
}

function Get-SanitizedControlText {
    param([string] $Value)
    if ($null -eq $Value) { return '' }
    return ($Value -replace '[\u0000-\u001F\u007F-\u009F\u00AD\u034F\u061C\u200B-\u200F\u2028-\u202E\u2060-\u2069\uFE00-\uFE0F\uFEFF\uFFF9-\uFFFB\uFFFD]', '')
}

function ConvertTo-PsSingleQuoted {
    param([string] $Value)
    $clean = Get-SanitizedControlText -Value $Value
    return "'" + ($clean -replace "'", "''") + "'"
}

function Get-NormalizedUtc {
    param([object] $Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    $parsed = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if ([datetime]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    return $null
}

function Get-ContainmentResult {
    param(
        [string] $Status,
        [string] $Reason,
        [string[]] $Warnings = @(),
        [hashtable] $L3Handoff = $null,
        [hashtable] $Details = $null
    )
    $out = [ordered]@{
        status    = $Status
        reason    = $Reason
        timestamp = $NowUtc.ToUniversalTime().ToString('o')
        warnings  = @($Warnings)
    }
    if ($null -ne $L3Handoff) { $out.l3Handoff = $L3Handoff }
    if ($null -ne $Details) { $out.details = $Details }
    return $out
}

function Get-HttpStatusCode {
    param([object] $ErrorRecord)
    if ($null -eq $ErrorRecord -or $null -eq $ErrorRecord.Exception) { return $null }
    $ex = $ErrorRecord.Exception
    if ($ex.PSObject.Properties['Response'] -and $null -ne $ex.Response) {
        if ($ex.Response.PSObject.Properties['StatusCode'] -and $null -ne $ex.Response.StatusCode) {
            return [int]$ex.Response.StatusCode
        }
    }
    if ($ex.Data -and $ex.Data.Contains('StatusCode')) {
        return [int]$ex.Data['StatusCode']
    }
    if ($ex.Message -match '\b412\b|PreconditionFailed') {
        return 412
    }
    return $null
}

function Get-ArmToken {
    $base = $script:ResolvedArmEndpoint + '/'
    if ($env:IDENTITY_ENDPOINT -and $env:IDENTITY_HEADER) {
        $headers = @{ 'X-IDENTITY-HEADER' = $env:IDENTITY_HEADER; Metadata = 'True' }
        $uri = $env:IDENTITY_ENDPOINT + '?resource=' + [uri]::EscapeDataString($base)
        return (Invoke-RestMethod -Uri $uri -Method Get -Headers $headers).access_token
    }
    $tok = Get-AzAccessToken -ResourceUrl $base -ErrorAction Stop
    if ($tok.Token -is [System.Security.SecureString]) {
        return [System.Net.NetworkCredential]::new('', $tok.Token).Password
    }
    return $tok.Token
}

function Invoke-ArmCall {
    param(
        [string] $Method = 'GET',
        [Parameter(Mandatory)][string] $Path,
        $Body = $null,
        [hashtable] $ExtraHeaders = $null
    )
    if (-not $script:CachedToken) {
        $script:CachedToken = Get-ArmToken
    }
    $uri = $script:ResolvedArmEndpoint + $Path
    $headers = @{ Authorization = "Bearer $($script:CachedToken)" }
    if ($null -ne $ExtraHeaders) {
        foreach ($hk in $ExtraHeaders.Keys) { $headers[$hk] = $ExtraHeaders[$hk] }
    }
    $params = @{
        Uri         = $uri
        Method      = $Method
        Headers     = $headers
        ContentType = 'application/json'
    }
    if ($null -ne $Body) {
        $params.Body = ($Body | ConvertTo-Json -Depth 15 -Compress)
    }
    return Invoke-RestMethod @params
}

function Get-EffectiveKillSwitch {
    if (Get-Command -Name 'Get-AutomationVariable' -ErrorAction SilentlyContinue) {
        $val = Get-AutomationVariable -Name 'ContainmentEnabled'
        if ($null -eq $val) { return $false }
        if ($val -is [bool]) { return $val }
        return ([string]$val).Trim().ToLowerInvariant() -eq 'true'
    }
    return $script:LocalContainmentEnabled
}

function Get-EffectiveRetainQuarantineNsg {
    if (Get-Command -Name 'Get-AutomationVariable' -ErrorAction SilentlyContinue) {
        try {
            $val = Get-AutomationVariable -Name 'RetainQuarantineNsgOnAutoRevert'
            if ($null -ne $val) {
                if ($val -is [bool]) { return $val }
                return ([string]$val).Trim().ToLowerInvariant() -eq 'true'
            }
        }
        catch {
            return $script:LocalRetainQuarantineNsg
        }
    }
    return $script:LocalRetainQuarantineNsg
}

function Get-EffectiveImdsBlockLabVerified {
    if (Get-Command -Name 'Get-AutomationVariable' -ErrorAction SilentlyContinue) {
        try {
            $val = Get-AutomationVariable -Name 'ImdsBlockLabVerified'
            if ($null -ne $val) {
                if ($val -is [bool]) { return $val }
                return ([string]$val).Trim().ToLowerInvariant() -eq 'true'
            }
        }
        catch {
            return $script:LocalImdsBlockLabVerified
        }
    }
    return $script:LocalImdsBlockLabVerified
}

function Get-ImdsGuestFirewallFallbackCommand {
    param(
        [string] $VmId
    )
    $vmMatch = Test-ValidArmResourceId -ResourceId $VmId -Pattern $script:VmIdRegex
    $vmRg = if ($null -ne $vmMatch) { $vmMatch.Groups[2].Value } else { '<session-host-rg>' }
    $vmName = if ($null -ne $vmMatch) { $vmMatch.Groups[3].Value } else { '<session-host-vm>' }
    $qRg = ConvertTo-PsSingleQuoted $vmRg
    $qVm = ConvertTo-PsSingleQuoted $vmName
    $wireServerIp = '168.63.129.16'
    $imdsIp = '169.254.169.254'

    $guestScript = @(
        "New-NetFirewallRule -DisplayName 'AVD-Allow-WireServer-TCP-80-32526' -Direction Outbound -Action Allow -Protocol TCP -RemoteAddress '$wireServerIp' -RemotePort 80,32526 -Profile Any -ErrorAction Stop | Out-Null",
        "New-NetFirewallRule -DisplayName 'AVD-Block-IMDS-Outbound' -Direction Outbound -Action Block -Protocol Any -RemoteAddress '$imdsIp' -Profile Any -ErrorAction Stop | Out-Null"
    ) -join '; '

    $qGuest = ConvertTo-PsSingleQuoted $guestScript
    return "az vm run-command invoke --resource-group $qRg --name $qVm --command-id RunPowerShellScript --scripts $qGuest"
}

function Get-StateVariableName {
    param([string] $VmName)
    $slug = ($VmName.ToLowerInvariant() -replace '[^a-z0-9-]', '-')
    if ($slug.Length -gt 50) { $slug = $slug.Substring(0, 50) }
    return "avd-q-$slug"
}

function Read-ExternalState {
    param([string] $StateAccountId, [string] $VmName)
    if ([string]::IsNullOrWhiteSpace($StateAccountId)) { return $null }
    $varName = Get-StateVariableName -VmName $VmName
    try {
        $resp = Invoke-ArmCall -Method 'GET' -Path "$StateAccountId/variables/$varName`?api-version=$apiAutomation"
        $props = Get-ObjValue -Obj $resp -Name 'properties'
        $rawVal = Get-ObjValue -Obj $props -Name 'value'
        if ([string]::IsNullOrWhiteSpace([string]$rawVal)) { return $null }
        $parsed = [string]$rawVal | ConvertFrom-Json
        if ($parsed -is [string]) { $parsed = $parsed | ConvertFrom-Json }
        $map = @{}
        foreach ($p in $parsed.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
        return $map
    }
    catch {
        $code = Get-HttpStatusCode -ErrorRecord $_
        if ($code -eq 404) { return $null }
        throw
    }
}

function Write-ExternalState {
    param([string] $StateAccountId, [string] $VmName, [hashtable] $StateMap)
    if ([string]::IsNullOrWhiteSpace($StateAccountId)) { return }
    $varName = Get-StateVariableName -VmName $VmName
    $jsonInner = ($StateMap | ConvertTo-Json -Compress)
    $jsonQuoted = ($jsonInner | ConvertTo-Json -Compress)
    $body = @{
        name       = $varName
        properties = @{
            value       = $jsonQuoted
            isEncrypted = $false
            description = 'Authoritative L1 quarantine state record.'
        }
    }
    $null = Invoke-ArmCall -Method 'PUT' -Path "$StateAccountId/variables/$varName`?api-version=$apiAutomation" -Body $body
}

function Get-EffectiveStateMap {
    param([hashtable] $VmTags, [hashtable] $ExternalState)
    $merged = @{}
    foreach ($k in $VmTags.Keys) { $merged[$k] = $VmTags[$k] }
    if ($null -ne $ExternalState) {
        foreach ($k in $ExternalState.Keys) { $merged[$k] = $ExternalState[$k] }
    }
    return $merged
}

function Test-AlertProvenance {
    param(
        [string] $AlertId,
        [string] $ExpectedVmId,
        [datetime] $Now,
        [int] $WindowMinutes
    )
    if ($null -eq (Test-ValidArmResourceId -ResourceId $AlertId -Pattern $script:AlertIdRegex)) {
        return $false
    }
    try {
        $alertObj = Invoke-ArmCall -Method 'GET' -Path "$AlertId`?api-version=$apiAlerts"
        $props = Get-ObjValue -Obj $alertObj -Name 'properties'
        $essentials = Get-ObjValue -Obj $props -Name 'essentials'
        $targetRes = [string](Get-ObjValue -Obj $essentials -Name 'targetResource' -Default '')
        $monitorSvc = [string](Get-ObjValue -Obj $essentials -Name 'monitorService' -Default '')
        $startRaw = Get-ObjValue -Obj $essentials -Name 'startDateTime'
        $startUtc = Get-NormalizedUtc -Value $startRaw

        if ($targetRes.ToLowerInvariant() -ne $ExpectedVmId.ToLowerInvariant()) { return $false }
        if ($script:AllowedMonitorServices -notcontains $monitorSvc) { return $false }
        if ($null -eq $startUtc) { return $false }
        if ([math]::Abs(($Now - $startUtc).TotalMinutes) -gt $WindowMinutes) { return $false }
        return $true
    }
    catch {
        return $false
    }
}

function Get-TagMap {
    param([object] $Resource)
    $map = @{}
    $tags = Get-ObjValue -Obj $Resource -Name 'tags'
    if ($null -eq $tags) { return $map }
    if ($tags -is [System.Collections.IDictionary]) {
        foreach ($k in $tags.Keys) { $map[[string]$k] = [string]$tags[$k] }
    }
    else {
        foreach ($p in $tags.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    }
    return $map
}

function Get-PrimaryNicId {
    param([object] $VmObj)
    $props = Get-ObjValue -Obj $VmObj -Name 'properties'
    $netProfile = Get-ObjValue -Obj $props -Name 'networkProfile'
    $nics = @(Get-ObjValue -Obj $netProfile -Name 'networkInterfaces' -Default @() | Where-Object { $null -ne $_ })
    if ($nics.Count -eq 0) { return $null }
    if ($nics.Count -eq 1) { return [string](Get-ObjValue -Obj $nics[0] -Name 'id') }
    $primary = @($nics | Where-Object {
            $np = Get-ObjValue -Obj $_ -Name 'properties'
            [bool](Get-ObjValue -Obj $np -Name 'primary' -Default $false)
        })
    if ($primary.Count -ne 1) { return $null }
    return [string](Get-ObjValue -Obj $primary[0] -Name 'id')
}

function Get-L3HandoffBlock {
    param(
        [string] $HostPoolId,
        [string] $VmId,
        [string] $SessionHostName,
        [bool] $ImdsVerified = $false
    )
    $hpMatch = Test-ValidArmResourceId -ResourceId $HostPoolId -Pattern $script:HostPoolIdRegex
    $hpRg = if ($null -ne $hpMatch) { $hpMatch.Groups[2].Value } else { '<hostpool-rg>' }
    $hpName = if ($null -ne $hpMatch) { $hpMatch.Groups[3].Value } else { '<hostpool-name>' }
    $qRg = ConvertTo-PsSingleQuoted $hpRg
    $qHp = ConvertTo-PsSingleQuoted $hpName
    $qVm = ConvertTo-PsSingleQuoted $VmId
    $qSh = ConvertTo-PsSingleQuoted $SessionHostName
    $imdsFallbackCmd = Get-ImdsGuestFirewallFallbackCommand -VmId $VmId
    $imdsStatusNote = if ($ImdsVerified) {
        '# NOTE: IMDS NSG blocking (AVD-T11) marked Class B lab-verified.'
    }
    else {
        "# NOTE: IMDS NSG blocking (AVD-T11: AzurePlatformIMDS vs literal 169.254.169.254/32) is NOT yet Class B lab-verified (imdsBlockLabVerified=false). WireServer-safe (168.63.129.16) guest firewall fallback:`n#   $imdsFallbackCmd"
    }

    $cmd = @(
        "# P4 L3 Person-Only Re-Admission Checklist (ADR 0047, DART 4582026, pure read-only) for session host $qSh",
        '# NOTE: Blocking IMDS stops NEW Managed Identity tokens; pre-minted SP bearer tokens stay valid ~60 min (CAE bypassable via omitted cp1).',
        $imdsStatusNote,
        '# 1. Revoke affected Entra ID sessions (Revoke-MgUserSignInSession / Graph revokeSignInSessions; replace <user-id> with verified objectId):',
        "Connect-MgGraph -Scopes 'User.RevokeSessions.All'",
        "Revoke-MgUserSignInSession -UserId '<user-id>'",
        '# 2. Rotate host-pool registration token:',
        "`$exp = (Get-Date).ToUniversalTime().AddHours(2).ToString('o')",
        "New-AzWvdRegistrationInfo -ResourceGroupName $qRg -HostPoolName $qHp -ExpirationTime `$exp | Out-Null",
        '# 3. DART App/SP containment (if any SP/app credential may be exposed):',
        '#    Disable Enterprise App sign-in, deactivate App Registration + remove all owners, delete/rotate secrets (prefer certs/federated creds),',
        '#    hold disabled 90 min for bearer-token expiry, and remove SPs from Key Vault Administrator / Key Vault Secrets User at Tenant Root.',
        '# 4. Preserve separate human FSLogix snapshot BEFORE disk/share cleanup or deletion:',
        '#    Take an explicit out-of-band File Share / Azure Files snapshot (or immutable copy) for forensics before modifying or deleting user profiles.',
        '# 5. Rotate Storage account access keys and SAS tokens (distinct from host-pool registration token rotation):',
        '#    Rotate Storage Account key1/key2 and invalidate exposed SAS tokens on FSLogix/cold-lake accounts if host or control-plane access occurred.',
        '# 6. DART Control-phase persistence audit:',
        '#    Audit Billing Scope, Tenant Root RBAC, Azure Automation accounts/runbooks/webhooks (incl. Gap A & Ghost Trap), Azure Bastion (C2),',
        '#    Azure Arc remote access/extensions, Intune platform/compliance scripts, and unsigned MDE scripts.',
        '# 7. Entra CAP escalation check (DART 4582026):',
        '#    Verify CAP 6 (high-risk user Block), CAP 7 (Device Code Flow Block), CAP 8 (MS Graph utilities Block by App ID), and Workload ID CAPs.',
        "# 8. Tier 0 clean-room rebuild: re-image or replace compromised VM $qVm (never reuse a compromised VM) before clearing avd-quarantine-hold.",
        '# 9. Re-admit only after steps 1-8 finish: release quarantine NSG (-ForceRevert or -VerifiedFalsePositiveClear) and pass -ReadmitHost.'
    ) -join "`n"

    return [ordered]@{
        requiresHumanL3 = $true
        readOnlyP4      = $true
        checklist       = @(
            'Revoke affected Entra ID sign-in sessions (Revoke-MgUserSignInSession / revokeSignInSessions)',
            'Rotate AVD host-pool registration token (New-AzWvdRegistrationInfo)',
            'If any SP/app credential may be exposed, run DART 4582026 App/SP containment: disable Enterprise App sign-in, deactivate App Registration and remove owners, rotate secrets (prefer certs/federated credentials), hold 90 minutes for ~60-minute bearer token expiry (CAE bypassable via omitted cp1), and remove SPs from Key Vault Administrator / Key Vault Secrets User at Tenant Root',
            'Preserve a separate human FSLogix snapshot before any disk or profile share cleanup',
            'Rotate Storage account access keys and SAS tokens (distinct from host-pool registration token rotation)',
            'Run DART 4582026 Control-phase persistence audit: Billing Scope, Tenant Root RBAC, Azure Automation (incl. Gap A & Ghost Trap accounts), Azure Bastion (C2), Azure Arc remote access/extensions, Intune platform/compliance scripts, and unsigned MDE scripts',
            'Verify DART 4582026 Entra CAP escalation: CAP 6 (block high-risk users outright), CAP 7 (block Device Code Flows), CAP 8 (block MS Graph utilities by authoritative App ID), and Workload ID CAPs',
            'Execute Tier 0 clean-room rebuild (re-image or replace compromised session host; never reuse a compromised VM) before clearing avd-quarantine-hold'
        )
        cloudShellBlock = $cmd
    }
}

# Refuse SSRF endpoints up front.
if ($script:AllowedArmEndpoints -notcontains $script:ResolvedArmEndpoint.ToLowerInvariant()) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-arm-endpoint')
}

# Validate core ARM IDs strictly (\z anchor, no newlines, no . / .. / trailing dot RG segments).
$vmMatch = Test-ValidArmResourceId -ResourceId $TargetVmResourceId -Pattern $script:VmIdRegex
if ($null -eq $vmMatch) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-resource-id')
}
$targetSub = $vmMatch.Groups[1].Value.ToLowerInvariant()
$targetRg = $vmMatch.Groups[2].Value
$targetVmName = $vmMatch.Groups[3].Value

if ($null -eq (Test-ValidArmResourceId -ResourceId $HostPoolResourceId -Pattern $script:HostPoolIdRegex)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-host-pool-id')
}
if ($null -eq (Test-ValidArmResourceId -ResourceId $QuarantineNsgId -Pattern $script:NsgIdRegex)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-quarantine-nsg-id')
}
if (-not [string]::IsNullOrWhiteSpace($AutomationAccountResourceId)) {
    if ($null -eq (Test-ValidArmResourceId -ResourceId $AutomationAccountResourceId -Pattern $script:AutomationAccountIdRegex)) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-automation-account-id')
    }
}
if (-not [string]::IsNullOrWhiteSpace($StateAutomationAccountId)) {
    if ($null -eq (Test-ValidArmResourceId -ResourceId $StateAutomationAccountId -Pattern $script:AutomationAccountIdRegex)) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-state-automation-account-id')
    }
}

$allowedRgsLower = @($AllowedResourceGroupNames | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($allowedRgsLower -notcontains $targetRg.ToLowerInvariant()) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'out-of-scope-rg')
}

$now = $NowUtc.ToUniversalTime()

# Read target VM, optional dedicated state store, and host pool session hosts.
$vmPath = "$TargetVmResourceId`?api-version=$apiCompute"
$vmObj = Invoke-ArmCall -Method 'GET' -Path $vmPath
$vmEtag = [string](Get-ObjValue -Obj $vmObj -Name 'etag' -Default '')
$vmTags = Get-TagMap -Resource $vmObj
$externalState = Read-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName
$stateMap = Get-EffectiveStateMap -VmTags $vmTags -ExternalState $externalState

$sessionHostList = [System.Collections.Generic.List[object]]::new()
$nextPath = "$HostPoolResourceId/sessionHosts?api-version=$apiAvd"
$armBaseTrimmed = $ArmEndpoint.TrimEnd('/')
for ($shPage = 0; $shPage -lt 50 -and -not [string]::IsNullOrWhiteSpace($nextPath); $shPage++) {
    $shListResp = Invoke-ArmCall -Method 'GET' -Path $nextPath
    foreach ($shItem in @(Get-ObjValue -Obj $shListResp -Name 'value' -Default @() | Where-Object { $null -ne $_ })) {
        $sessionHostList.Add($shItem)
    }
    $rawNext = [string](Get-ObjValue -Obj $shListResp -Name 'nextLink' -Default '')
    if ([string]::IsNullOrWhiteSpace($rawNext)) {
        $nextPath = ''
    }
    elseif ($rawNext.StartsWith($armBaseTrimmed, [System.StringComparison]::OrdinalIgnoreCase)) {
        $nextPath = $rawNext.Substring($armBaseTrimmed.Length)
    }
    elseif ($rawNext.StartsWith('/')) {
        $nextPath = $rawNext
    }
    else {
        throw "Refusing sessionHosts nextLink outside allowlisted ARM endpoint: '$rawNext'."
    }
}
$sessionHosts = @($sessionHostList)
$targetSessionHost = @($sessionHosts | Where-Object {
        $shProps = Get-ObjValue -Obj $_ -Name 'properties'
        $rid = [string](Get-ObjValue -Obj $shProps -Name 'resourceId' -Default '')
        $rid.ToLowerInvariant() -eq $TargetVmResourceId.ToLowerInvariant()
    })

$effectiveImdsVerified = Get-EffectiveImdsBlockLabVerified
$effectiveRetainNsg = Get-EffectiveRetainQuarantineNsg
$imdsFallbackCmd = Get-ImdsGuestFirewallFallbackCommand -VmId $TargetVmResourceId

if ($Action -eq 'Status') {
    $state = if ($stateMap.ContainsKey($script:TagState)) { $stateMap[$script:TagState] } else { 'normal' }
    return (Get-ContainmentResult -Status 'ok' -Reason 'status-read' -Details @{
            quarantineState               = $state
            holdActive                    = ($stateMap.ContainsKey($script:TagHold) -and $stateMap[$script:TagHold].ToLowerInvariant() -eq 'true')
            expiresUtc                    = if ($stateMap.ContainsKey($script:TagExpires)) { $stateMap[$script:TagExpires] } else { '' }
            inHostPool                    = ($targetSessionHost.Count -eq 1)
            stateSource                   = if ($null -ne $externalState) { 'state-automation-account' } else { 'vm-tags' }
            retainQuarantineNsgOnAutoRevert = $effectiveRetainNsg
            imdsBlockLabVerified          = $effectiveImdsVerified
            imdsFallbackRequired          = (-not $effectiveImdsVerified)
            imdsGuestFirewallFallback     = $imdsFallbackCmd
        })
}

# =====================================================================
# Separate pre-check chain for -Action Revert (never deadlocks on Isolate gates)
# =====================================================================
if ($Action -eq 'Revert') {
    $warnings = [System.Collections.Generic.List[string]]::new()
    $currentState = if ($stateMap.ContainsKey($script:TagState)) { $stateMap[$script:TagState].ToLowerInvariant() } else { '' }
    if ($currentState -notin @('isolating', 'isolated', 'reverted-drained')) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'not-isolated')
    }

    # Post-auto-revert host stays in reverted-drained until explicit -ReadmitHost completes.
    if ($currentState -eq 'reverted-drained') {
        if (-not $ReadmitHost) {
            return (Get-ContainmentResult -Status 'refused' -Reason 'already-reverted-awaiting-readmit')
        }
        if (-not $PSCmdlet.ShouldProcess($TargetVmResourceId, 'Readmit previously reverted session host')) {
            return (Get-ContainmentResult -Status 'whatif' -Reason 'whatif-readmit')
        }
        if ($targetSessionHost.Count -eq 1) {
            $prevAllow = $true
            if ($stateMap.ContainsKey($script:TagPrevAllow)) {
                $prevAllow = ($stateMap[$script:TagPrevAllow].ToLowerInvariant() -eq 'true')
            }
            $shName = ([string](Get-ObjValue -Obj $targetSessionHost[0] -Name 'name') -split '/')[-1]
            $null = Invoke-ArmCall -Method 'PATCH' -Path "$HostPoolResourceId/sessionHosts/$shName`?api-version=$apiAvd" -Body @{
                properties = @{ allowNewSession = $prevAllow }
            }
        }
        $readmitTags = @{}
        foreach ($k in $vmTags.Keys) {
            if ($k -notin @($script:TagState, $script:TagSince, $script:TagExpires, $script:TagPrevNsg, $script:TagPrevAllow, $script:TagPrevScaling, $script:TagHold, $script:TagHoldExpires)) {
                $readmitTags[$k] = $vmTags[$k]
            }
        }
        if ($stateMap.ContainsKey($script:TagPrevScaling) -and $stateMap[$script:TagPrevScaling] -ne '__absent__') {
            $readmitTags[$script:TagScalingExclude] = $stateMap[$script:TagPrevScaling]
        }
        else {
            $readmitTags.Remove($script:TagScalingExclude)
        }
        $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
            properties = @{ tags = $readmitTags }
        }
        if (-not [string]::IsNullOrWhiteSpace($StateAutomationAccountId)) {
            $revertedTs = if ($stateMap.ContainsKey($script:TagReverted)) { $stateMap[$script:TagReverted] } else { $now.ToString('o') }
            Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap @{
                $script:TagState    = 'normal'
                $script:TagReverted = $revertedTs
            }
        }
        return (Get-ContainmentResult -Status 'reverted' -Reason 'host-readmitted' -Warnings @($warnings) -Details @{
                allowNewSessionRestored = ($targetSessionHost.Count -eq 1)
                restoredNsg             = 'already-reverted'
            })
    }

    $holdActive = ($stateMap.ContainsKey($script:TagHold) -and $stateMap[$script:TagHold].ToLowerInvariant() -eq 'true')
    if ($holdActive -and -not $ForceRevert) {
        if (-not $stateMap.ContainsKey($script:TagHoldExpires)) {
            $warnings.Add('avd-quarantine-hold=true is missing avd-quarantine-hold-expires-utc (max 7d required; meter risk).')
            return (Get-ContainmentResult -Status 'hold-expiry-invalid' -Reason 'hold-expiry-missing-or-exceeds-7d' -Warnings @($warnings))
        }
        $holdExp = Get-NormalizedUtc -Value $stateMap[$script:TagHoldExpires]
        if ($null -eq $holdExp) {
            $warnings.Add('avd-quarantine-hold-expires-utc is not a valid ISO-8601 UTC timestamp (max 7d required; meter risk).')
            return (Get-ContainmentResult -Status 'hold-expiry-invalid' -Reason 'hold-expiry-missing-or-exceeds-7d' -Warnings @($warnings))
        }
        $holdBase = if ($stateMap.ContainsKey($script:TagSince)) { Get-NormalizedUtc -Value $stateMap[$script:TagSince] } else { $now }
        if ($null -eq $holdBase) { $holdBase = $now }
        if (($holdExp - $now).TotalDays -gt $script:MaxHoldDays -or ($holdExp - $holdBase).TotalDays -gt $script:MaxHoldDays) {
            $warnings.Add('avd-quarantine-hold-expires-utc exceeds the mandatory 7-day maximum hold limit (meter risk).')
            return (Get-ContainmentResult -Status 'hold-expiry-invalid' -Reason 'hold-expiry-missing-or-exceeds-7d' -Warnings @($warnings))
        }
        if ($now -ge $holdExp) {
            $warnings.Add('avd-quarantine-hold-expires-utc has passed; deallocate VM or resolve L3 checklist immediately to stop billing.')
            return (Get-ContainmentResult -Status 'hold-expired' -Reason 'hold-expired-deallocate-required' -Warnings @($warnings))
        }
        return (Get-ContainmentResult -Status 'held' -Reason 'quarantine-hold-active' -Warnings @($warnings))
    }

    if ($stateMap.ContainsKey($script:TagExpires) -and -not $ForceRevert -and -not $VerifiedFalsePositiveClear) {
        $expUtc = Get-NormalizedUtc -Value $stateMap[$script:TagExpires]
        if ($null -ne $expUtc -and $now -lt $expUtc) {
            return (Get-ContainmentResult -Status 'refused' -Reason 'not-expired')
        }
    }

    if ($effectiveRetainNsg -and -not $ForceRevert -and -not $VerifiedFalsePositiveClear) {
        $warnings.Add('Quarantine NSG retained after drain/auto-revert expiry (Wave 3 ADR 0047 default). Pass -ForceRevert (human release) or -VerifiedFalsePositiveClear to release the quarantine NSG; host remains drained (allowNewSession=false) until -ReadmitHost. Monitor VM billing during hold.')
        return (Get-ContainmentResult -Status 'held' -Reason 'quarantine-nsg-retained-awaiting-release' -Warnings @($warnings) -Details @{
                quarantineNsgRetained         = $true
                allowNewSessionRestored       = $false
                retainQuarantineNsgOnAutoRevert = $effectiveRetainNsg
                imdsBlockLabVerified          = $effectiveImdsVerified
                imdsFallbackRequired          = (-not $effectiveImdsVerified)
            })
    }

    $prevNsg = if ($stateMap.ContainsKey($script:TagPrevNsg)) { $stateMap[$script:TagPrevNsg].Trim() } else { '' }
    if ($prevNsg -ne 'none') {
        $prevNsgMatch = Test-ValidArmResourceId -ResourceId $prevNsg -Pattern $script:NsgIdRegex
        $prevInvalid = ($null -eq $prevNsgMatch) -or
            ($prevNsg.ToLowerInvariant() -eq $QuarantineNsgId.ToLowerInvariant()) -or
            ($prevNsgMatch.Groups[1].Value.ToLowerInvariant() -ne $targetSub) -or
            ($allowedRgsLower -notcontains $prevNsgMatch.Groups[2].Value.ToLowerInvariant())
        if ($prevInvalid) {
            if ($ForceRevert) {
                $warnings.Add('ForceRevert fell back to clearing NIC NSG because avd-quarantine-prev-nsg was missing or invalid.')
                $prevNsg = 'none'
            }
            else {
                return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-prev-nsg')
            }
        }
    }

    $nicId = Get-PrimaryNicId -VmObj $vmObj
    if ([string]::IsNullOrWhiteSpace($nicId)) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'ambiguous-primary-nic')
    }

    if (-not $PSCmdlet.ShouldProcess($TargetVmResourceId, 'Revert L1 quarantine NSG')) {
        return (Get-ContainmentResult -Status 'whatif' -Reason 'whatif-revert')
    }

    $nicObj = Invoke-ArmCall -Method 'GET' -Path "$nicId`?api-version=$apiNetwork"
    $nicProps = Get-ObjValue -Obj $nicObj -Name 'properties'
    if ($prevNsg -eq 'none') {
        if ($nicProps -is [System.Collections.IDictionary]) {
            if ($nicProps.Contains('networkSecurityGroup')) { $nicProps.Remove('networkSecurityGroup') }
        }
        elseif ($null -ne $nicProps.PSObject.Properties['networkSecurityGroup']) {
            $nicProps.PSObject.Properties.Remove('networkSecurityGroup')
        }
    }
    else {
        $nsgRef = @{ id = $prevNsg }
        if ($nicProps -is [System.Collections.IDictionary]) {
            $nicProps['networkSecurityGroup'] = $nsgRef
        }
        else {
            $nicProps | Add-Member -MemberType NoteProperty -Name 'networkSecurityGroup' -Value $nsgRef -Force
        }
    }
    $null = Invoke-ArmCall -Method 'PUT' -Path "$nicId`?api-version=$apiNetwork" -Body $nicObj

    # Safe auto-revert keeps allowNewSession = false unless operator explicitly passes -ReadmitHost.
    $readmitted = $false
    if ($ReadmitHost -and $targetSessionHost.Count -eq 1) {
        $prevAllow = $true
        if ($stateMap.ContainsKey($script:TagPrevAllow)) {
            $prevAllow = ($stateMap[$script:TagPrevAllow].ToLowerInvariant() -eq 'true')
        }
        $shName = ([string](Get-ObjValue -Obj $targetSessionHost[0] -Name 'name') -split '/')[-1]
        $null = Invoke-ArmCall -Method 'PATCH' -Path "$HostPoolResourceId/sessionHosts/$shName`?api-version=$apiAvd" -Body @{
            properties = @{ allowNewSession = $prevAllow }
        }
        $readmitted = $true
    }
    elseif (-not $ReadmitHost) {
        $warnings.Add('Session host remains drained (allowNewSession=false). AVD Autoscale may start standby replacement hosts until -ReadmitHost or Scaling Plan capacity adjustment.')
    }

    $cleanTags = @{}
    foreach ($k in $vmTags.Keys) {
        if ($k -notin @($script:TagState, $script:TagSince, $script:TagExpires, $script:TagPrevNsg, $script:TagPrevAllow, $script:TagPrevScaling, $script:TagHold, $script:TagHoldExpires, $script:TagRevertSchedule)) {
            $cleanTags[$k] = $vmTags[$k]
        }
    }
    $pendingSched = if ($stateMap.ContainsKey($script:TagRevertSchedule)) { [string]$stateMap[$script:TagRevertSchedule] } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($pendingSched) -and -not [string]::IsNullOrWhiteSpace($AutomationAccountResourceId)) {
        try {
            $null = Invoke-ArmCall -Method 'DELETE' -Path "$AutomationAccountResourceId/schedules/$pendingSched`?api-version=$apiAutomation"
        }
        catch {
            if ((Get-HttpStatusCode -ErrorRecord $_) -ne 404) {
                $warnings.Add("Failed to delete pending auto-revert schedule '$pendingSched': $($_.Exception.Message)")
            }
        }
    }
    $cleanTags[$script:TagReverted] = $now.ToString('o')
    if ($ReadmitHost) {
        if ($stateMap.ContainsKey($script:TagPrevScaling) -and $stateMap[$script:TagPrevScaling] -ne '__absent__') {
            $cleanTags[$script:TagScalingExclude] = $stateMap[$script:TagPrevScaling]
        }
        else {
            $cleanTags.Remove($script:TagScalingExclude)
        }
    }
    else {
        # Preserve reverted-drained state and prior admission/scaling values until -ReadmitHost.
        $cleanTags[$script:TagState] = 'reverted-drained'
        if ($stateMap.ContainsKey($script:TagPrevAllow)) {
            $cleanTags[$script:TagPrevAllow] = $stateMap[$script:TagPrevAllow]
        }
        if ($stateMap.ContainsKey($script:TagPrevScaling)) {
            $cleanTags[$script:TagPrevScaling] = $stateMap[$script:TagPrevScaling]
        }
    }
    $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
        properties = @{ tags = $cleanTags }
    }
    if (-not [string]::IsNullOrWhiteSpace($StateAutomationAccountId)) {
        if ($ReadmitHost) {
            Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap @{
                $script:TagState    = 'normal'
                $script:TagReverted = $now.ToString('o')
            }
        }
        else {
            $drainedState = @{
                $script:TagState    = 'reverted-drained'
                $script:TagReverted = $now.ToString('o')
            }
            if ($stateMap.ContainsKey($script:TagPrevAllow)) {
                $drainedState[$script:TagPrevAllow] = $stateMap[$script:TagPrevAllow]
            }
            if ($stateMap.ContainsKey($script:TagPrevScaling)) {
                $drainedState[$script:TagPrevScaling] = $stateMap[$script:TagPrevScaling]
            }
            Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap $drainedState
        }
    }

    $releaseMechanism = if ($ForceRevert) { 'force-revert' } elseif ($VerifiedFalsePositiveClear) { 'verified-false-positive-clear' } else { 'timed-auto-revert' }
    return (Get-ContainmentResult -Status 'reverted' -Reason 'quarantine-reverted' -Warnings @($warnings) -Details @{
            allowNewSessionRestored = $readmitted
            restoredNsg             = $prevNsg
            releaseMechanism        = $releaseMechanism
        })
}

# =====================================================================
# Fail-closed gate chain for -Action Isolate (strictly non-LLM)
# =====================================================================
# Gate 1: Authoritative kill switch.
if (-not (Get-EffectiveKillSwitch)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'kill-switch-disabled')
}

# Gate 2: Automation Basic monthly job-minute circuit breaker (server-side when Account ID supplied).
$effectiveUsedMinutes = $UsedMonthlyJobMinutes
if (-not [string]::IsNullOrWhiteSpace($AutomationAccountResourceId)) {
    try {
        $usageResp = Invoke-ArmCall -Method 'GET' -Path "$AutomationAccountResourceId/usages?api-version=$apiAutomation"
        $usageItems = @(Get-ObjValue -Obj $usageResp -Name 'value' -Default @() | Where-Object { $null -ne $_ })
        $jobUsage = @($usageItems | Where-Object {
                $uName = Get-ObjValue -Obj (Get-ObjValue -Obj $_ -Name 'name') -Name 'value' -Default ''
                $uName -eq 'SubscriptionBasicJobRuntime' -or $uName -eq 'ProcessAutomation' -or [string]$uName -like '*JobRuntime*'
            })
        if ($jobUsage.Count -gt 0) {
            $effectiveUsedMinutes = [int](Get-ObjValue -Obj $jobUsage[0] -Name 'currentValue' -Default 0)
        }
        elseif ($usageItems.Count -gt 0) {
            $effectiveUsedMinutes = [int](Get-ObjValue -Obj $usageItems[0] -Name 'currentValue' -Default 0)
        }
        else {
            return (Get-ContainmentResult -Status 'refused' -Reason 'usage-check-failed')
        }
    }
    catch {
        return (Get-ContainmentResult -Status 'refused' -Reason 'usage-check-failed' -Warnings @("Server-side Automation usage query failed: $($_.Exception.Message)"))
    }
}
if ($effectiveUsedMinutes -ge $MonthlyJobMinutesBudget) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'job-minute-budget-exhausted')
}

# Gate 3: Dual correlated signals, trigger provenance, and strict VM ID matching.
if ($null -eq $PrimarySignal -or $null -eq $SecondarySignal) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'single-signal')
}

$allowedTriggers = @('DeterministicAlert', 'OperatorManual')
$t1 = [string](Get-ObjValue -Obj $PrimarySignal -Name 'TriggeredBy' -Default '')
$t2 = [string](Get-ObjValue -Obj $SecondarySignal -Name 'TriggeredBy' -Default '')
if (($allowedTriggers -notcontains $t1) -or ($allowedTriggers -notcontains $t2)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'llm-trigger-forbidden')
}

$allowedCategories = @('Host', 'Network', 'Canary')
$c1 = [string](Get-ObjValue -Obj $PrimarySignal -Name 'SourceCategory' -Default '')
$c2 = [string](Get-ObjValue -Obj $SecondarySignal -Name 'SourceCategory' -Default '')
if (($allowedCategories -notcontains $c1) -or ($allowedCategories -notcontains $c2) -or ($c1 -eq $c2)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'duplicate-source-category')
}

$id1 = [string](Get-ObjValue -Obj $PrimarySignal -Name 'ResourceId' -Default '')
$id2 = [string](Get-ObjValue -Obj $SecondarySignal -Name 'ResourceId' -Default '')
if (($null -eq (Test-ValidArmResourceId -ResourceId $id1 -Pattern $script:VmIdRegex)) -or
    ($null -eq (Test-ValidArmResourceId -ResourceId $id2 -Pattern $script:VmIdRegex))) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-resource-id')
}
if (($id1.ToLowerInvariant() -ne $TargetVmResourceId.ToLowerInvariant()) -or ($id2.ToLowerInvariant() -ne $TargetVmResourceId.ToLowerInvariant())) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'signal-target-mismatch')
}

$ts1 = Get-NormalizedUtc -Value (Get-ObjValue -Obj $PrimarySignal -Name 'TimestampUtc')
$ts2 = Get-NormalizedUtc -Value (Get-ObjValue -Obj $SecondarySignal -Name 'TimestampUtc')
if ($null -eq $ts1 -or $null -eq $ts2) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'stale-signal')
}
$age1 = [math]::Abs(($now - $ts1).TotalMinutes)
$age2 = [math]::Abs(($now - $ts2).TotalMinutes)
$skew = [math]::Abs(($ts1 - $ts2).TotalMinutes)
if ($age1 -gt $CorrelationWindowMinutes -or $age2 -gt $CorrelationWindowMinutes -or $skew -gt $CorrelationWindowMinutes) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'stale-signal')
}

# Gate 3b: Server-side alert provenance verification when requested or in live Automation jobs.
$liveAutomation = (-not [string]::IsNullOrWhiteSpace($env:IDENTITY_ENDPOINT))
$mustVerifyAlerts = $VerifyAlertProvenance -or ($liveAutomation -and ($t1 -eq 'DeterministicAlert' -or $t2 -eq 'DeterministicAlert'))
if ($mustVerifyAlerts) {
    $ok1 = Test-AlertProvenance -AlertId $PrimaryAlertId -ExpectedVmId $TargetVmResourceId -Now $now -WindowMinutes $CorrelationWindowMinutes
    $ok2 = Test-AlertProvenance -AlertId $SecondaryAlertId -ExpectedVmId $TargetVmResourceId -Now $now -WindowMinutes $CorrelationWindowMinutes
    if (-not ($ok1 -and $ok2)) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'unverified-alert-provenance')
    }
}

# Gate 4: Pool membership, exclusion tags, cooldown latch, and idempotency.
if ($targetSessionHost.Count -ne 1) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'host-not-in-pool')
}
if (($stateMap.ContainsKey($script:TagExclude) -and $stateMap[$script:TagExclude].ToLowerInvariant() -eq 'true') -or
    ($stateMap.ContainsKey($script:TagCanary) -and $stateMap[$script:TagCanary].ToLowerInvariant() -eq 'true')) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'target-excluded')
}
if ($stateMap.ContainsKey($script:TagState) -and $stateMap[$script:TagState].ToLowerInvariant() -in @('isolating', 'isolated')) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'already-isolated')
}
if ($stateMap.ContainsKey($script:TagReverted)) {
    $revTs = Get-NormalizedUtc -Value $stateMap[$script:TagReverted]
    if ($null -ne $revTs -and [math]::Abs(($now - $revTs).TotalMinutes) -lt $AutoRevertMinutes) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'post-revert-cooldown')
    }
}

# Gate 5: Primary NIC ambiguity check.
$nicId = Get-PrimaryNicId -VmObj $vmObj
if ([string]::IsNullOrWhiteSpace($nicId)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'ambiguous-primary-nic')
}

# Gate 6: Concurrency cap and availability floor across live session hosts.
$quarantinedCount = 0
$healthyAvailableCount = 0
foreach ($sh in $sessionHosts) {
    $sp = Get-ObjValue -Obj $sh -Name 'properties'
    $shStatus = [string](Get-ObjValue -Obj $sp -Name 'status' -Default '')
    $shAllow = [bool](Get-ObjValue -Obj $sp -Name 'allowNewSession' -Default $false)
    $shVmId = [string](Get-ObjValue -Obj $sp -Name 'resourceId' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($shVmId)) {
        $peerObj = if ($shVmId.ToLowerInvariant() -eq $TargetVmResourceId.ToLowerInvariant()) {
            $vmObj
        }
        else {
            Invoke-ArmCall -Method 'GET' -Path "$shVmId`?api-version=$apiCompute"
        }
        $peerTags = Get-TagMap -Resource $peerObj
        if ($peerTags.ContainsKey($script:TagState) -and $peerTags[$script:TagState].ToLowerInvariant() -in @('isolating', 'isolated')) {
            $quarantinedCount++
            continue
        }
    }
    if ($shStatus -eq 'Available' -and $shAllow) {
        $healthyAvailableCount++
    }
}

if ($quarantinedCount -ge $MaxConcurrentQuarantined) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'concurrency-limit-reached')
}
$targetProps = Get-ObjValue -Obj $targetSessionHost[0] -Name 'properties'
$targetIsCountedAvailable = (([string](Get-ObjValue -Obj $targetProps -Name 'status' -Default '')) -eq 'Available' -and [bool](Get-ObjValue -Obj $targetProps -Name 'allowNewSession' -Default $false))
$remainingAvailable = if ($targetIsCountedAvailable) { $healthyAvailableCount - 1 } else { $healthyAvailableCount }
if ($remainingAvailable -lt $MinAvailableHosts) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'availability-floor-breach')
}

$shName = ([string](Get-ObjValue -Obj $targetSessionHost[0] -Name 'name') -split '/')[-1]
$safeShName = Get-SanitizedControlText -Value $shName
$handoff = Get-L3HandoffBlock -HostPoolId $HostPoolResourceId -VmId $TargetVmResourceId -SessionHostName $safeShName -ImdsVerified $effectiveImdsVerified

if (-not $PSCmdlet.ShouldProcess($TargetVmResourceId, 'Drain session host and attach quarantine NSG')) {
    return (Get-ContainmentResult -Status 'whatif' -Reason 'whatif-isolate' -L3Handoff $handoff)
}

# Read primary NIC before mutating so prior NSG is captured accurately.
$nicObj = Invoke-ArmCall -Method 'GET' -Path "$nicId`?api-version=$apiNetwork"
$nicProps = Get-ObjValue -Obj $nicObj -Name 'properties'
$prevNsgObj = Get-ObjValue -Obj $nicProps -Name 'networkSecurityGroup'
$prevNsgId = if ($null -ne $prevNsgObj) { [string](Get-ObjValue -Obj $prevNsgObj -Name 'id' -Default '') } else { '' }
if ([string]::IsNullOrWhiteSpace($prevNsgId)) { $prevNsgId = 'none' }
$prevAllowNewSession = [bool](Get-ObjValue -Obj $targetProps -Name 'allowNewSession' -Default $true)
$prevScalingExclude = if ($vmTags.ContainsKey($script:TagScalingExclude)) { $vmTags[$script:TagScalingExclude] } else { '__absent__' }
$expiresUtc = $now.AddMinutes($AutoRevertMinutes)

$newStateFields = @{
    $script:TagState       = 'isolating'
    $script:TagSince       = $now.ToString('o')
    $script:TagExpires     = $expiresUtc.ToString('o')
    $script:TagPrevNsg     = $prevNsgId
    $script:TagPrevAllow   = if ($prevAllowNewSession) { 'true' } else { 'false' }
    $script:TagPrevScaling = $prevScalingExclude
}

$newTags = @{}
foreach ($k in $vmTags.Keys) { $newTags[$k] = $vmTags[$k] }
foreach ($k in $newStateFields.Keys) { $newTags[$k] = $newStateFields[$k] }
$newTags[$script:TagScalingExclude] = 'true'

# Validate optional RevertRunbookName strictly when supplied.
if (-not [string]::IsNullOrWhiteSpace($RevertRunbookName) -and ($RevertRunbookName -notmatch '^[a-zA-Z][a-zA-Z0-9_-]{0,62}\z')) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-revert-runbook-name')
}

# Persist pre-swap state, apply ETag concurrency guard on initial tag write,
# and promote 'isolating' -> 'isolated' only after NIC NSG swap (and optional revert schedule) succeed.
$tagsWritten = $false
$drained = $false
$stateWritten = $false
$nicSwapped = $false
$scheduleCreated = $false
$revertScheduleName = ''
try {
    if (-not [string]::IsNullOrWhiteSpace($StateAutomationAccountId)) {
        Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap $newStateFields
        $stateWritten = $true
    }

    $tagHeaders = if (-not [string]::IsNullOrWhiteSpace($vmEtag)) { @{ 'If-Match' = $vmEtag } } else { $null }
    try {
        $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
            properties = @{ tags = $newTags }
        } -ExtraHeaders $tagHeaders
    }
    catch {
        if ((Get-HttpStatusCode -ErrorRecord $_) -eq 412) {
            if ($stateWritten) {
                try {
                    Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap @{ $script:TagState = 'normal' }
                }
                catch {
                    return (Get-ContainmentResult -Status 'rollback-failed' -Reason 'manual-recovery-required' -Warnings @("HTTP 412 ETag race aborted isolation, and state rollback failed: $($_.Exception.Message)"))
                }
            }
            return (Get-ContainmentResult -Status 'refused' -Reason 'concurrency-race-detected')
        }
        throw
    }
    $tagsWritten = $true

    $null = Invoke-ArmCall -Method 'PATCH' -Path "$HostPoolResourceId/sessionHosts/$shName`?api-version=$apiAvd" -Body @{
        properties = @{ allowNewSession = $false }
    }
    $drained = $true

    $nsgRef = @{ id = $QuarantineNsgId }
    if ($nicProps -is [System.Collections.IDictionary]) {
        $nicProps['networkSecurityGroup'] = $nsgRef
    }
    else {
        $nicProps | Add-Member -MemberType NoteProperty -Name 'networkSecurityGroup' -Value $nsgRef -Force
    }
    $null = Invoke-ArmCall -Method 'PUT' -Path "$nicId`?api-version=$apiNetwork" -Body $nicObj
    $nicSwapped = $true

    if (-not [string]::IsNullOrWhiteSpace($AutomationAccountResourceId) -and -not [string]::IsNullOrWhiteSpace($RevertRunbookName)) {
        $rawSched = "revert-$($targetVmName.ToLowerInvariant())-$($now.ToString('yyyyMMddHHmmss'))"
        $schedName = if ($rawSched.Length -gt 128) { $rawSched.Substring(0, 128) } else { $rawSched }
        $jobSchedId = [guid]::NewGuid().ToString()
        $null = Invoke-ArmCall -Method 'PUT' -Path "$AutomationAccountResourceId/schedules/$schedName`?api-version=$apiAutomation" -Body @{
            properties = @{
                description = 'One-shot L1 quarantine auto-revert'
                startTime   = $expiresUtc.ToString('o')
                frequency   = 'OneTime'
                timeZone    = 'Etc/UTC'
            }
        }
        $scheduleCreated = $true
        $revertScheduleName = $schedName

        $null = Invoke-ArmCall -Method 'PUT' -Path "$AutomationAccountResourceId/jobSchedules/$jobSchedId`?api-version=$apiAutomation" -Body @{
            properties = @{
                runbook    = @{ name = $RevertRunbookName }
                schedule   = @{ name = $schedName }
                parameters = @{
                    Action                      = 'Revert'
                    HostPoolResourceId          = $HostPoolResourceId
                    TargetVmResourceId          = $TargetVmResourceId
                    QuarantineNsgId             = $QuarantineNsgId
                    AllowedResourceGroupNames   = ($AllowedResourceGroupNames | ConvertTo-Json -Compress)
                    AutomationAccountResourceId = $AutomationAccountResourceId
                    StateAutomationAccountId    = $StateAutomationAccountId
                    RevertRunbookName           = $RevertRunbookName
                }
            }
        }
        $newStateFields[$script:TagRevertSchedule] = $schedName
        $newTags[$script:TagRevertSchedule] = $schedName
    }

    $newStateFields[$script:TagState] = 'isolated'
    $newTags[$script:TagState] = 'isolated'
    if (-not [string]::IsNullOrWhiteSpace($StateAutomationAccountId)) {
        Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap $newStateFields
    }
    $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
        properties = @{ tags = $newTags }
    }
}
catch {
    $isolateErr = $_.Exception.Message
    $rollbackErrors = [System.Collections.Generic.List[string]]::new()
    if ($scheduleCreated -and -not [string]::IsNullOrWhiteSpace($revertScheduleName)) {
        try {
            $null = Invoke-ArmCall -Method 'DELETE' -Path "$AutomationAccountResourceId/schedules/$revertScheduleName`?api-version=$apiAutomation"
        }
        catch {
            $rollbackErrors.Add("Orphaned auto-revert schedule delete failed: $($_.Exception.Message)")
        }
    }
    if ($nicSwapped) {
        try {
            if ($prevNsgId -eq 'none') {
                if ($nicProps -is [System.Collections.IDictionary]) {
                    if ($nicProps.Contains('networkSecurityGroup')) { $nicProps.Remove('networkSecurityGroup') }
                }
                elseif ($null -ne $nicProps.PSObject.Properties['networkSecurityGroup']) {
                    $nicProps.PSObject.Properties.Remove('networkSecurityGroup')
                }
            }
            else {
                $restoreRef = @{ id = $prevNsgId }
                if ($nicProps -is [System.Collections.IDictionary]) {
                    $nicProps['networkSecurityGroup'] = $restoreRef
                }
                else {
                    $nicProps | Add-Member -MemberType NoteProperty -Name 'networkSecurityGroup' -Value $restoreRef -Force
                }
            }
            $null = Invoke-ArmCall -Method 'PUT' -Path "$nicId`?api-version=$apiNetwork" -Body $nicObj
        }
        catch {
            $rollbackErrors.Add("NIC NSG restore failed: $($_.Exception.Message)")
        }
    }
    if ($drained) {
        try {
            $null = Invoke-ArmCall -Method 'PATCH' -Path "$HostPoolResourceId/sessionHosts/$shName`?api-version=$apiAvd" -Body @{
                properties = @{ allowNewSession = $prevAllowNewSession }
            }
        }
        catch {
            $rollbackErrors.Add("Session-host allowNewSession restore failed: $($_.Exception.Message)")
        }
    }
    if ($tagsWritten) {
        try {
            $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
                properties = @{ tags = $vmTags }
            }
        }
        catch {
            $rollbackErrors.Add("VM tag restore failed: $($_.Exception.Message)")
        }
    }
    if ($stateWritten) {
        try {
            Write-ExternalState -StateAccountId $StateAutomationAccountId -VmName $targetVmName -StateMap @{ $script:TagState = 'normal' }
        }
        catch {
            $rollbackErrors.Add("External state store restore failed: $($_.Exception.Message)")
        }
    }
    if ($rollbackErrors.Count -gt 0) {
        $allWarnings = @("Isolation aborted: $isolateErr") + @($rollbackErrors)
        return (Get-ContainmentResult -Status 'rollback-failed' -Reason 'manual-recovery-required' -Warnings $allWarnings)
    }
    return (Get-ContainmentResult -Status 'rolled-back-on-error' -Reason 'isolate-step-failed' -Warnings @("Isolation aborted and rolled back: $isolateErr"))
}

$isolateWarnings = [System.Collections.Generic.List[string]]::new()
if (-not $effectiveImdsVerified) {
    $isolateWarnings.Add('IMDS NSG blocking (AVD-T11: AzurePlatformIMDS vs literal 169.254.169.254/32) is not yet Class B lab-verified (imdsBlockLabVerified=false). Apply the WireServer-safe (168.63.129.16) guest Windows Firewall Run Command fallback in details.imdsGuestFirewallFallback if guest IMDS blocking is required immediately.')
}

return (Get-ContainmentResult -Status 'isolated' -Reason 'dual-signal-quarantine-applied' -Warnings @($isolateWarnings) -L3Handoff $handoff -Details @{
        vmName                          = $targetVmName
        quarantineNsgId                 = $QuarantineNsgId
        expiresUtc                      = $expiresUtc.ToString('o')
        autoRevertMinutes               = $AutoRevertMinutes
        retainQuarantineNsgOnAutoRevert = $effectiveRetainNsg
        imdsBlockLabVerified            = $effectiveImdsVerified
        imdsFallbackRequired            = (-not $effectiveImdsVerified)
        imdsGuestFirewallFallback       = $imdsFallbackCmd
        revertScheduleName              = $revertScheduleName
        stateSource                     = if (-not [string]::IsNullOrWhiteSpace($StateAutomationAccountId)) { 'state-automation-account' } else { 'vm-tags' }
    })
