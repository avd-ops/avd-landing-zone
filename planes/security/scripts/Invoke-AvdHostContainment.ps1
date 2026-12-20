# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
    Deterministic, non-LLM L1 single-host containment and safe auto-revert runbook (ADR 0047).

.DESCRIPTION
    Isolates at most one compromised AVD session host when dual correlated deterministic signals
    agree on the same canonical ARM VM resource ID within a bounded correlation window. Performs
    session-host drain (allowNewSession = false), sets avd-scaling-exclude=true to avoid Autoscale
    replacement billing, and swaps the primary NIC NSG to a quarantine NSG blocking Internet,
    VirtualNetwork, and IMDS (169.254.169.254/32).

    Separate pre-check chains prevent -Action Revert from deadlocking on kill-switch state,
    missing signals, or concurrency caps. Auto-revert restores the validated prior NSG while
    keeping allowNewSession = false until an operator passes -ReadmitHost after completing the
    L3 Cloud Shell checklist (Entra session revocation, registration-token rotation, VM re-image).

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

.PARAMETER ContainmentEnabled
    Local fallback kill-switch value used only when running outside Azure Automation without -ReadAutomationVariable.
    An Automation Account variable returning false always overrides this parameter.

.PARAMETER AutoRevertMinutes
    Minutes before automatic NSG revert eligibility (bounded 5..60, default 15).

.PARAMETER MinAvailableHosts
    Minimum healthy available session hosts required to remain after isolating one host (default 1).

.PARAMETER MaxConcurrentQuarantined
    Maximum number of hosts allowed in isolated state concurrently in the pool (default 1).

.PARAMETER CorrelationWindowMinutes
    Maximum age (minutes) and skew between correlated dual signals (default 15).

.PARAMETER UsedMonthlyJobMinutes
    Current month's Automation Basic job minutes consumed (circuit breaker vs. MonthlyJobMinutesBudget).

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

.PARAMETER InvokeArmScript
    Optional scriptblock injecting ARM REST responses for deterministic offline testing (refused in live Automation jobs).

.PARAMETER ReadAutomationVariable
    Optional scriptblock returning authoritative Automation Account variable values for testing (refused in live Automation jobs).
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

    [bool] $ContainmentEnabled = $false,

    [ValidateRange(5, 60)]
    [int] $AutoRevertMinutes = 15,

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

    [switch] $ReadmitHost,

    [datetime] $NowUtc = [datetime]::UtcNow,

    [string] $ArmEndpoint = 'https://management.azure.com',

    [scriptblock] $InvokeArmScript,

    [scriptblock] $ReadAutomationVariable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$apiAvd = '2024-04-03'
$apiCompute = '2024-07-01'
$apiNetwork = '2023-11-01'
$apiTags = '2021-04-01'

$script:VmIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.Compute/virtualMachines/([A-Za-z0-9._-]+)$'
$script:NsgIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.Network/networkSecurityGroups/([A-Za-z0-9._-]+)$'
$script:HostPoolIdRegex = '^/subscriptions/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/resourceGroups/([A-Za-z0-9._()-]+)/providers/Microsoft\.DesktopVirtualization/hostPools/([A-Za-z0-9._-]+)$'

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
$script:TagExclude = 'avd-containment-exclude'
$script:TagCanary = 'avd-security-canary'

$script:AllowedArmEndpoints = @(
    'https://management.azure.com',
    'https://management.usgovcloudapi.net',
    'https://management.chinacloudapi.cn'
)
$script:LocalContainmentEnabled = [bool]$ContainmentEnabled
$script:ResolvedArmEndpoint = $ArmEndpoint.TrimEnd('/')
$script:ArmScriptHook = $InvokeArmScript
$script:VariableReaderHook = $ReadAutomationVariable
$script:CachedToken = $null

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

function ConvertTo-PsSingleQuoted {
    param([string] $Value)
    return "'" + ($Value -replace "'", "''") + "'"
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
        $Body = $null
    )
    if ($null -ne $script:ArmScriptHook) {
        return (& $script:ArmScriptHook $Method $Path $Body)
    }
    if (-not $script:CachedToken) {
        $script:CachedToken = Get-ArmToken
    }
    $uri = $script:ResolvedArmEndpoint + $Path
    $params = @{
        Uri         = $uri
        Method      = $Method
        Headers     = @{ Authorization = "Bearer $($script:CachedToken)" }
        ContentType = 'application/json'
    }
    if ($null -ne $Body) {
        $params.Body = ($Body | ConvertTo-Json -Depth 15 -Compress)
    }
    return Invoke-RestMethod @params
}

function Get-EffectiveKillSwitch {
    if ($null -ne $script:VariableReaderHook) {
        $val = & $script:VariableReaderHook 'ContainmentEnabled'
        if ($null -eq $val) { return $false }
        if ($val -is [bool]) { return $val }
        return ([string]$val).Trim().ToLowerInvariant() -eq 'true'
    }
    if (Get-Command -Name 'Get-AutomationVariable' -ErrorAction SilentlyContinue) {
        $val = Get-AutomationVariable -Name 'ContainmentEnabled'
        if ($null -eq $val) { return $false }
        if ($val -is [bool]) { return $val }
        return ([string]$val).Trim().ToLowerInvariant() -eq 'true'
    }
    return $script:LocalContainmentEnabled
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
        [string] $SessionHostName
    )
    $hpMatch = [regex]::Match($HostPoolId, $script:HostPoolIdRegex)
    $hpRg = if ($hpMatch.Success) { $hpMatch.Groups[2].Value } else { '<hostpool-rg>' }
    $hpName = if ($hpMatch.Success) { $hpMatch.Groups[3].Value } else { '<hostpool-name>' }
    $qRg = ConvertTo-PsSingleQuoted $hpRg
    $qHp = ConvertTo-PsSingleQuoted $hpName
    $qVm = ConvertTo-PsSingleQuoted $VmId
    $qSh = ConvertTo-PsSingleQuoted $SessionHostName

    $cmd = @(
        "# L3 Person-Only Re-Admission Checklist (ADR 0047) for session host $qSh",
        "# 1. Revoke affected Entra ID sessions (replace <user-id> with verified objectId):",
        "Connect-MgGraph -Scopes 'User.RevokeSessions.All'",
        "Revoke-MgUserSignInSession -UserId '<user-id>'",
        "# 2. Rotate host-pool registration token:",
        "`$exp = (Get-Date).ToUniversalTime().AddHours(2).ToString('o')",
        "New-AzWvdRegistrationInfo -ResourceGroupName $qRg -HostPoolName $qHp -ExpirationTime `$exp | Out-Null",
        "# 3. Re-image or replace VM $qVm before clearing avd-quarantine-hold or re-admitting.",
        "# 4. Re-admit only after steps 1-3 finish: invoke Invoke-AvdHostContainment.ps1 -Action Revert -ReadmitHost"
    ) -join "`n"

    return [ordered]@{
        requiresHumanL3 = $true
        checklist       = @(
            'Revoke affected Entra ID sign-in sessions (Revoke-MgUserSignInSession)',
            'Rotate AVD host-pool registration token (New-AzWvdRegistrationInfo)',
            'Re-image or replace compromised session host before clearing avd-quarantine-hold'
        )
        cloudShellBlock = $cmd
    }
}

# Refuse SSRF endpoints and disallow test hooks inside live Azure Automation jobs.
if ($script:AllowedArmEndpoints -notcontains $script:ResolvedArmEndpoint.ToLowerInvariant()) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-arm-endpoint')
}
if ((Test-Path -LiteralPath 'variable:PSPrivateMetadata') -and ($null -ne $script:ArmScriptHook -or $null -ne $script:VariableReaderHook)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'test-hooks-forbidden-in-automation')
}

# Validate core ARM IDs up front (fail closed on whitespace or injection metacharacters).
$vmMatch = [regex]::Match($TargetVmResourceId, $script:VmIdRegex)
if (-not $vmMatch.Success) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-resource-id')
}
$targetSub = $vmMatch.Groups[1].Value.ToLowerInvariant()
$targetRg = $vmMatch.Groups[2].Value
$targetVmName = $vmMatch.Groups[3].Value

if ($HostPoolResourceId -notmatch $script:HostPoolIdRegex) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-host-pool-id')
}
if ($QuarantineNsgId -notmatch $script:NsgIdRegex) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'invalid-quarantine-nsg-id')
}

$allowedRgsLower = @($AllowedResourceGroupNames | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($allowedRgsLower -notcontains $targetRg.ToLowerInvariant()) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'out-of-scope-rg')
}

$now = $NowUtc.ToUniversalTime()

# Read target VM and host pool session hosts.
$vmPath = "$TargetVmResourceId`?api-version=$apiCompute"
$vmObj = Invoke-ArmCall -Method 'GET' -Path $vmPath
$vmTags = Get-TagMap -Resource $vmObj

$shListResp = Invoke-ArmCall -Method 'GET' -Path "$HostPoolResourceId/sessionHosts?api-version=$apiAvd"
$sessionHosts = @(Get-ObjValue -Obj $shListResp -Name 'value' -Default @() | Where-Object { $null -ne $_ })
$targetSessionHost = @($sessionHosts | Where-Object {
        $shProps = Get-ObjValue -Obj $_ -Name 'properties'
        $rid = [string](Get-ObjValue -Obj $shProps -Name 'resourceId' -Default '')
        $rid.ToLowerInvariant() -eq $TargetVmResourceId.ToLowerInvariant()
    })

if ($Action -eq 'Status') {
    $state = if ($vmTags.ContainsKey($script:TagState)) { $vmTags[$script:TagState] } else { 'normal' }
    return (Get-ContainmentResult -Status 'ok' -Reason 'status-read' -Details @{
            quarantineState = $state
            holdActive      = ($vmTags.ContainsKey($script:TagHold) -and $vmTags[$script:TagHold].ToLowerInvariant() -eq 'true')
            expiresUtc      = if ($vmTags.ContainsKey($script:TagExpires)) { $vmTags[$script:TagExpires] } else { '' }
            inHostPool      = ($targetSessionHost.Count -eq 1)
        })
}

# =====================================================================
# Separate pre-check chain for -Action Revert (never deadlocks on Isolate gates)
# =====================================================================
if ($Action -eq 'Revert') {
    $warnings = [System.Collections.Generic.List[string]]::new()
    if (-not $vmTags.ContainsKey($script:TagState) -or $vmTags[$script:TagState].ToLowerInvariant() -notin @('isolating', 'isolated')) {
        return (Get-ContainmentResult -Status 'refused' -Reason 'not-isolated')
    }

    $holdActive = ($vmTags.ContainsKey($script:TagHold) -and $vmTags[$script:TagHold].ToLowerInvariant() -eq 'true')
    if ($holdActive -and -not $ForceRevert) {
        if ($vmTags.ContainsKey($script:TagHoldExpires)) {
            $holdExp = Get-NormalizedUtc -Value $vmTags[$script:TagHoldExpires]
            if ($null -ne $holdExp -and $now -ge $holdExp) {
                $warnings.Add('avd-quarantine-hold-expires-utc has passed; review held VM compute meter.')
            }
        }
        else {
            $warnings.Add('avd-quarantine-hold=true has no avd-quarantine-hold-expires-utc set (meter risk).')
        }
        return (Get-ContainmentResult -Status 'held' -Reason 'quarantine-hold-active' -Warnings @($warnings))
    }

    if ($vmTags.ContainsKey($script:TagExpires) -and -not $ForceRevert) {
        $expUtc = Get-NormalizedUtc -Value $vmTags[$script:TagExpires]
        if ($null -ne $expUtc -and $now -lt $expUtc) {
            return (Get-ContainmentResult -Status 'refused' -Reason 'not-expired')
        }
    }

    $prevNsg = if ($vmTags.ContainsKey($script:TagPrevNsg)) { $vmTags[$script:TagPrevNsg].Trim() } else { '' }
    if ($prevNsg -ne 'none') {
        $prevNsgMatch = [regex]::Match($prevNsg, $script:NsgIdRegex)
        $prevInvalid = (-not $prevNsgMatch.Success) -or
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
        if ($vmTags.ContainsKey($script:TagPrevAllow)) {
            $prevAllow = ($vmTags[$script:TagPrevAllow].ToLowerInvariant() -eq 'true')
        }
        $shName = ([string](Get-ObjValue -Obj $targetSessionHost[0] -Name 'name') -split '/')[-1]
        $null = Invoke-ArmCall -Method 'PATCH' -Path "$HostPoolResourceId/sessionHosts/$shName`?api-version=$apiAvd" -Body @{
            properties = @{ allowNewSession = $prevAllow }
        }
        $readmitted = $true
    }

    $cleanTags = @{}
    foreach ($k in $vmTags.Keys) {
        if ($k -notin @($script:TagState, $script:TagSince, $script:TagExpires, $script:TagPrevNsg, $script:TagPrevAllow, $script:TagPrevScaling, $script:TagHold, $script:TagHoldExpires)) {
            $cleanTags[$k] = $vmTags[$k]
        }
    }
    $cleanTags[$script:TagReverted] = $now.ToString('o')
    if ($ReadmitHost) {
        if ($vmTags.ContainsKey($script:TagPrevScaling) -and $vmTags[$script:TagPrevScaling] -ne '__absent__') {
            $cleanTags[$script:TagScalingExclude] = $vmTags[$script:TagPrevScaling]
        }
        else {
            $cleanTags.Remove($script:TagScalingExclude)
        }
    }
    $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
        properties = @{ tags = $cleanTags }
    }

    return (Get-ContainmentResult -Status 'reverted' -Reason 'quarantine-reverted' -Warnings @($warnings) -Details @{
            allowNewSessionRestored = $readmitted
            restoredNsg             = $prevNsg
        })
}

# =====================================================================
# Fail-closed gate chain for -Action Isolate (strictly non-LLM)
# =====================================================================
# Gate 1: Authoritative kill switch.
if (-not (Get-EffectiveKillSwitch)) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'kill-switch-disabled')
}

# Gate 2: Automation Basic monthly job-minute circuit breaker.
if ($UsedMonthlyJobMinutes -ge $MonthlyJobMinutesBudget) {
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
if (($id1 -notmatch $script:VmIdRegex) -or ($id2 -notmatch $script:VmIdRegex)) {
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

# Gate 4: Pool membership, exclusion tags, cooldown latch, and idempotency.
if ($targetSessionHost.Count -ne 1) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'host-not-in-pool')
}
if (($vmTags.ContainsKey($script:TagExclude) -and $vmTags[$script:TagExclude].ToLowerInvariant() -eq 'true') -or
    ($vmTags.ContainsKey($script:TagCanary) -and $vmTags[$script:TagCanary].ToLowerInvariant() -eq 'true')) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'target-excluded')
}
if ($vmTags.ContainsKey($script:TagState) -and $vmTags[$script:TagState].ToLowerInvariant() -in @('isolating', 'isolated')) {
    return (Get-ContainmentResult -Status 'refused' -Reason 'already-isolated')
}
if ($vmTags.ContainsKey($script:TagReverted)) {
    $revTs = Get-NormalizedUtc -Value $vmTags[$script:TagReverted]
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
$handoff = Get-L3HandoffBlock -HostPoolId $HostPoolResourceId -VmId $TargetVmResourceId -SessionHostName $shName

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

$newTags = @{}
foreach ($k in $vmTags.Keys) { $newTags[$k] = $vmTags[$k] }
$newTags[$script:TagState] = 'isolating'
$newTags[$script:TagSince] = $now.ToString('o')
$newTags[$script:TagExpires] = $expiresUtc.ToString('o')
$newTags[$script:TagPrevNsg] = $prevNsgId
$newTags[$script:TagPrevAllow] = if ($prevAllowNewSession) { 'true' } else { 'false' }
$newTags[$script:TagPrevScaling] = $prevScalingExclude
$newTags[$script:TagScalingExclude] = 'true'

# Compensating rollback if drain or NIC NSG swap fails after tags are written.
# Promote avd-quarantine-state from 'isolating' to 'isolated' only after NIC swap succeeds.
$tagsWritten = $false
$drained = $false
try {
    $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
        properties = @{ tags = $newTags }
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

    $newTags[$script:TagState] = 'isolated'
    $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
        properties = @{ tags = $newTags }
    }
}
catch {
    if ($drained) {
        try {
            $null = Invoke-ArmCall -Method 'PATCH' -Path "$HostPoolResourceId/sessionHosts/$shName`?api-version=$apiAvd" -Body @{
                properties = @{ allowNewSession = $prevAllowNewSession }
            }
        }
        catch {
            Write-Verbose "Rollback session-host restore failed: $($_.Exception.Message)"
        }
    }
    if ($tagsWritten) {
        try {
            $null = Invoke-ArmCall -Method 'PUT' -Path "$TargetVmResourceId/providers/Microsoft.Resources/tags/default?api-version=$apiTags" -Body @{
                properties = @{ tags = $vmTags }
            }
        }
        catch {
            Write-Verbose "Rollback VM tag restore failed: $($_.Exception.Message)"
        }
    }
    return (Get-ContainmentResult -Status 'rolled-back-on-error' -Reason 'isolate-step-failed' -Warnings @("Isolation aborted and rolled back: $($_.Exception.Message)"))
}

return (Get-ContainmentResult -Status 'isolated' -Reason 'dual-signal-quarantine-applied' -L3Handoff $handoff -Details @{
        vmName            = $targetVmName
        quarantineNsgId   = $QuarantineNsgId
        expiresUtc        = $expiresUtc.ToString('o')
        autoRevertMinutes = $AutoRevertMinutes
    })
