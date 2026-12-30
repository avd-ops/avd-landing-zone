# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
    Deterministic, non-LLM Stage 3 Ghost Trap Snap-Shut runbook (ADR 0047 Gap D Tier 3 Shape 1).

.DESCRIPTION
    Executes the burn-after-read Stage 3 Snap-Shut sequence for an isolated Ghost Trap canary
    session host inside a dedicated resource group:
      1. Disable startVMOnConnect on the Ghost Trap host pool.
      2. (ModeA only) Delete matching Canary user RBAC assignments on the Ghost Trap Application Group.
      3. Swap the primary NIC NSG to the Seal NSG (denying all inbound/outbound including WVD and IMDS),
         preserving ETag concurrency protection (HTTP 412 surfaces as etag-conflict).
      4. Tag the VM with avd-ghost-trap-state=sealed and avd-ghost-trap-sealed-utc.
      5. Deallocate the VM to halt compute billing.

    Refuses any LLM/agentic trigger source, fails closed unless the authoritative Automation Variable
    SnapShutEnabled returns $true (and -SnapShutEnabled is $true), validates all ARM IDs strictly with
    \z-anchored patterns, verifies the target VM carries both avd-security-canary=true and
    avd-containment-exclude=true, and returns an L3 human-only checklist reminding operators never to
    pass raw trap telemetry to LLMs, avd-swarm, or Foundry agents.

    Compatible with both Windows PowerShell 5.1 and PowerShell 7+.

.PARAMETER HostPoolResourceId
    Canonical ARM resource ID of the Ghost Trap AVD host pool.

.PARAMETER ApplicationGroupResourceId
    Canonical ARM resource ID of the Ghost Trap AVD application group.

.PARAMETER TargetVmResourceId
    Canonical ARM resource ID of the Ghost Trap session-host virtual machine.

.PARAMETER SealNsgId
    Canonical ARM resource ID of the Seal NSG denying all inbound and outbound traffic including WVD and IMDS.

.PARAMETER AllowedResourceGroupName
    Dedicated Ghost Trap resource group name enforced across all target resources.

.PARAMETER TrapMode
    Configured Ghost Trap mode: ModeA (removes Application Group user assignments) or ModeB.

.PARAMETER CanaryUserObjectId
    Optional Entra object ID (GUID) of the Mode A canary user to unassign from the Application Group.

.PARAMETER TriggerSource
    Deterministic trigger identifier (defaults to 'automation-timer'). Rejects LLM/agentic trigger strings.

.PARAMETER SnapShutEnabled
    Explicit execution gate; must be $true alongside authoritative Automation Variable SnapShutEnabled.

.PARAMETER SnapShutMinutes
    Configured Snap-Shut window in minutes (bounded 15..30, default 15).

.PARAMETER NowUtc
    Optional UTC timestamp (injectable for deterministic offline testing).

.PARAMETER MaxDeallocatePollSeconds
    Maximum seconds to poll VM instanceView for PowerState/deallocated after HTTP 202 (0..600, default 120).

.PARAMETER DeallocatePollIntervalSeconds
    Delay in seconds between VM instanceView deallocation polls (0..30, default 5).

.EXAMPLE
    .\Invoke-AvdGhostTrapSnapShut.ps1 -HostPoolResourceId $hpId -ApplicationGroupResourceId $agId -TargetVmResourceId $vmId -SealNsgId $sealNsgId -AllowedResourceGroupName 'rg-avd-gt' -TrapMode ModeB -SnapShutEnabled $true
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCommands', '', Justification = 'Azure Automation and Az.Accounts runbook cmdlets are mocked offline in Pester.')]
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [string]$HostPoolResourceId,

    [Parameter(Mandatory)]
    [string]$ApplicationGroupResourceId,

    [Parameter(Mandatory)]
    [string]$TargetVmResourceId,

    [Parameter(Mandatory)]
    [string]$SealNsgId,

    [Parameter(Mandatory)]
    [string]$AllowedResourceGroupName,

    [Parameter(Mandatory)]
    [ValidateSet('ModeA', 'ModeB')]
    [string]$TrapMode,

    [string]$CanaryUserObjectId = '',

    [string]$TriggerSource = 'automation-timer',

    [bool]$SnapShutEnabled = $false,

    [ValidateRange(15, 30)]
    [int]$SnapShutMinutes = 15,

    [datetime]$NowUtc,

    [ValidateRange(0, 600)]
    [int]$MaxDeallocatePollSeconds = 120,

    [ValidateRange(0, 30)]
    [int]$DeallocatePollIntervalSeconds = 5
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$l3BoundaryReminder = 'Untrusted raw Ghost Trap telemetry is human-only out-of-band forensics: never pass raw command lines, script blocks, or files captured inside the trap to LLMs, avd-swarm, or Foundry agents.'
$actionsCompleted = New-Object 'System.Collections.Generic.List[string]'
$warnings = New-Object 'System.Collections.Generic.List[string]'

if (-not $PSBoundParameters.ContainsKey('NowUtc')) {
    $NowUtc = [datetime]::UtcNow
}
$sealedUtc = $NowUtc.ToUniversalTime().ToString('o')

function Format-SnapShutResult {
    param(
        [string]$Status,
        [string]$Reason,
        [string[]]$Checklist = @()
    )
    return [ordered]@{
        status              = $Status
        reason              = $Reason
        trapMode            = $TrapMode
        snapShutMinutes     = $SnapShutMinutes
        sealedUtc           = if ($Status -eq 'sealed') { $sealedUtc } else { '' }
        actionsCompleted    = @($actionsCompleted)
        l3BoundaryReminder  = $l3BoundaryReminder
        l3OperatorChecklist = @($Checklist)
        warnings            = @($warnings)
    }
}

function Get-SanitizedControlText {
    param([string]$Value)
    if ($null -eq $Value) { return '' }
    return ($Value -replace '[\u0000-\u001F\u007F-\u009F\u00AD\u034F\u061C\u200B-\u200F\u2028-\u202E\u2060-\u2069\uFE00-\uFE0F\uFEFF\uFFF9-\uFFFB\uFFFD]', '')
}

function ConvertTo-PsSingleQuoted {
    param([string]$Value)
    $clean = Get-SanitizedControlText -Value $Value
    return "'" + ($clean -replace "'", "''") + "'"
}

function Test-StrictIdentifier {
    param([string]$Value, [string]$Pattern)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    if ($Value -match '[\u0000-\u001F\u007F-\u009F\u00AD\u034F\u061C\u200B-\u200F\u2028-\u202E\u2060-\u2069\uFE00-\uFE0F\uFEFF\uFFF9-\uFFFB\uFFFD]') { return $false }
    if ($Value -notmatch $Pattern) { return $false }
    $segments = $Value -split '/'
    foreach ($seg in $segments) {
        if ($seg -eq '.' -or $seg -eq '..') { return $false }
        if ($seg.Length -gt 0 -and $seg.EndsWith('.')) { return $false }
    }
    return $true
}

function Get-ResourceGroupFromArmId {
    param([string]$ArmId)
    if ($ArmId -match '^/subscriptions/[^/]+/resourceGroups/(?<rg>[^/]+)/providers/') {
        return $Matches['rg']
    }
    return ''
}

function Get-JsonProp {
    param([object]$Obj, [string]$Name, [object]$Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Invoke-ArmJson {
    param(
        [string]$Method,
        [string]$Path,
        [string]$Payload = '',
        [hashtable]$Headers = $null
    )
    $invokeParams = @{
        Method = $Method
        Path   = $Path
    }
    if (-not [string]::IsNullOrEmpty($Payload)) {
        $invokeParams.Payload = $Payload
    }
    if ($null -ne $Headers -and $Headers.Count -gt 0) {
        $restCmd = Get-Command -Name 'Invoke-AzRestMethod' -ErrorAction SilentlyContinue
        if ($null -ne $restCmd -and $null -ne $restCmd.Parameters -and $restCmd.Parameters.ContainsKey('Headers')) {
            $invokeParams.Headers = $Headers
        }
        else {
            $warnings.Add('Invoke-AzRestMethod does not expose -Headers in this Az.Accounts version; falling back to body ETag concurrency field.')
        }
    }
    return Invoke-AzRestMethod @invokeParams
}

function ConvertFrom-ArmContent {
    param([object]$Response)
    if ($null -eq $Response) { return $null }
    $content = Get-JsonProp -Obj $Response -Name 'Content' -Default ''
    if ([string]::IsNullOrWhiteSpace([string]$content)) { return $null }
    return ([string]$content | ConvertFrom-Json)
}

function Test-AuthoritativeBoolTrue {
    param([object]$Raw)
    if ($Raw -is [bool]) { return $Raw }
    if ($Raw -is [string] -and $Raw.Trim().ToLowerInvariant() -eq 'true') { return $true }
    return $false
}

# 1. Reject any LLM or agentic trigger source.
if ([string]::IsNullOrWhiteSpace($TriggerSource) -or ($TriggerSource -match '(?i)(llm|foundry|swarm|agent|cua|copilot|gpt|claude|gemini)')) {
    return Format-SnapShutResult -Status 'refused' -Reason 'disallowed-trigger-source'
}

# 2. Fail closed unless authoritative Automation Variable and parameter are both true.
if (-not $SnapShutEnabled) {
    return Format-SnapShutResult -Status 'refused' -Reason 'kill-switch-disabled'
}
$authVar = $null
if (Get-Command -Name 'Get-AutomationVariable' -ErrorAction SilentlyContinue) {
    try {
        $authVar = Get-AutomationVariable -Name 'SnapShutEnabled'
    }
    catch {
        return Format-SnapShutResult -Status 'refused' -Reason 'kill-switch-unavailable'
    }
    if (-not (Test-AuthoritativeBoolTrue -Raw $authVar)) {
        return Format-SnapShutResult -Status 'refused' -Reason 'kill-switch-disabled'
    }
}
else {
    $warnings.Add('Get-AutomationVariable cmdlet is unavailable; running with local -SnapShutEnabled parameter.')
}

# 3. Validate all identifiers strictly (\z-anchored, rejecting newlines, '.', '..', trailing dots).
if (-not (Test-StrictIdentifier -Value $AllowedResourceGroupName -Pattern '^[a-zA-Z0-9._()\-]{1,90}\z')) {
    return Format-SnapShutResult -Status 'refused' -Reason 'invalid-resource-group'
}
$hpPattern = '^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.DesktopVirtualization/hostPools/[^/]+\z'
$agPattern = '^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.DesktopVirtualization/applicationGroups/[^/]+\z'
$vmPattern = '^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.Compute/virtualMachines/[^/]+\z'
$nsgPattern = '^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.Network/networkSecurityGroups/[^/]+\z'

if (-not (Test-StrictIdentifier -Value $HostPoolResourceId -Pattern $hpPattern)) {
    return Format-SnapShutResult -Status 'refused' -Reason 'invalid-host-pool-id'
}
if (-not (Test-StrictIdentifier -Value $ApplicationGroupResourceId -Pattern $agPattern)) {
    return Format-SnapShutResult -Status 'refused' -Reason 'invalid-application-group-id'
}
if (-not (Test-StrictIdentifier -Value $TargetVmResourceId -Pattern $vmPattern)) {
    return Format-SnapShutResult -Status 'refused' -Reason 'invalid-vm-id'
}
if (-not (Test-StrictIdentifier -Value $SealNsgId -Pattern $nsgPattern)) {
    return Format-SnapShutResult -Status 'refused' -Reason 'invalid-seal-nsg-id'
}
if (-not [string]::IsNullOrEmpty($CanaryUserObjectId) -and ($CanaryUserObjectId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z')) {
    return Format-SnapShutResult -Status 'refused' -Reason 'invalid-canary-user-id'
}

foreach ($id in @($HostPoolResourceId, $ApplicationGroupResourceId, $TargetVmResourceId, $SealNsgId)) {
    $rg = Get-ResourceGroupFromArmId -ArmId $id
    if ($rg -ine $AllowedResourceGroupName) {
        return Format-SnapShutResult -Status 'refused' -Reason 'out-of-scope-resource-group'
    }
}

# 4. Read target VM and verify mandatory Ghost Trap canary tags before mutating anything.
$vmResp = Invoke-ArmJson -Method 'GET' -Path "$($TargetVmResourceId)?api-version=2024-07-01"
if ([int](Get-JsonProp -Obj $vmResp -Name 'StatusCode' -Default 0) -lt 200 -or [int](Get-JsonProp -Obj $vmResp -Name 'StatusCode' -Default 0) -ge 300) {
    return Format-SnapShutResult -Status 'failed' -Reason 'vm-read-failed'
}
$vmDoc = ConvertFrom-ArmContent -Response $vmResp
$vmTags = Get-JsonProp -Obj $vmDoc -Name 'tags'
$isCanary = ([string](Get-JsonProp -Obj $vmTags -Name 'avd-security-canary' -Default '')).ToLowerInvariant() -eq 'true'
$isExcluded = ([string](Get-JsonProp -Obj $vmTags -Name 'avd-containment-exclude' -Default '')).ToLowerInvariant() -eq 'true'
if (-not ($isCanary -and $isExcluded)) {
    return Format-SnapShutResult -Status 'refused' -Reason 'not-a-ghost-trap-vm'
}

$vmProps = Get-JsonProp -Obj $vmDoc -Name 'properties'
$netProfile = Get-JsonProp -Obj $vmProps -Name 'networkProfile'
$nicRefs = @(Get-JsonProp -Obj $netProfile -Name 'networkInterfaces' -Default @())
$primaryNicId = ''
foreach ($ref in $nicRefs) {
    $refProps = Get-JsonProp -Obj $ref -Name 'properties'
    if ([bool](Get-JsonProp -Obj $refProps -Name 'primary' -Default $false)) {
        $primaryNicId = [string](Get-JsonProp -Obj $ref -Name 'id' -Default '')
        break
    }
}
if ([string]::IsNullOrWhiteSpace($primaryNicId) -and $nicRefs.Count -gt 0) {
    $primaryNicId = [string](Get-JsonProp -Obj $nicRefs[0] -Name 'id' -Default '')
}
if ([string]::IsNullOrWhiteSpace($primaryNicId)) {
    return Format-SnapShutResult -Status 'failed' -Reason 'primary-nic-missing'
}

# Build pure read-only, injection-escaped P4 L3 DART 4582026 operator checklist (zero Azure/Graph writes).
$rawUserRef = if (-not [string]::IsNullOrEmpty($CanaryUserObjectId)) { $CanaryUserObjectId } else { '<canary-user-object-id>' }
$qUserRef = ConvertTo-PsSingleQuoted $rawUserRef
$qVmRef = ConvertTo-PsSingleQuoted $TargetVmResourceId
$qRgRef = ConvertTo-PsSingleQuoted $AllowedResourceGroupName
$qHpRef = ConvertTo-PsSingleQuoted $HostPoolResourceId
$checklist = New-Object 'System.Collections.Generic.List[string]'
if ($TrapMode -eq 'ModeA') {
    $checklist.Add("Revoke-MgUserSignInSession -UserId $qUserRef (Graph revokeSignInSessions)")
    $checklist.Add("Update-MgUser -UserId $qUserRef -AccountEnabled:`$false")
}
else {
    $checklist.Add("If any interactive or decoy user session entered the trap, run Revoke-MgUserSignInSession -UserId $qUserRef (Graph revokeSignInSessions) and disable the account.")
}
$checklist.Add("Rotate any non-trap AVD host-pool registration tokens in scope if shared identity paths exist (New-AzWvdRegistrationInfo; target trap hostPool=$qHpRef).")
$checklist.Add('If any app/SP credential was touched or observed, execute DART 4582026 App/SP containment: disable Enterprise App sign-in, deactivate App Registration and remove owners, rotate secrets (prefer certificates or federated credentials), hold 90 minutes for ~60-minute bearer token expiry (CAE bypassable via omitted cp1), and remove SPs from Key Vault Administrator / Key Vault Secrets User at Tenant Root.')
$checklist.Add("Preserve a separate human FSLogix snapshot out-of-band before any disk, share, or resource-group ($qRgRef) cleanup or deletion.")
$checklist.Add('Rotate Storage account access keys and SAS tokens (distinct from host-pool registration token rotation) on any touched or adjacent storage accounts.')
$checklist.Add('Audit control-plane persistence per DART 4582026: Billing Scope, Tenant Root RBAC, Azure Automation (incl. Gap A & Ghost Trap accounts), Azure Bastion (C2), Azure Arc remote access/extensions, Intune scripts, and unsigned MDE scripts.')
$checklist.Add('Verify active-attack Entra CAP posture per DART 4582026: CAP 6 (block high-risk users), CAP 7 (block Device Code Flows), CAP 8 (block MS Graph utilities by authoritative App ID), and Workload ID CAPs.')
$checklist.Add('Inspect captured logs and optional OS-disk snapshot out-of-band as a human analyst only; never pass raw trap telemetry to LLMs, avd-swarm, or Foundry.')
$checklist.Add("Execute Tier 0 clean-room rebuild after forensic preservation (or explicit -DiscardLastCopy): destroy and rebuild $qVmRef clean; never reuse a dirty or compromised VM.")

if (-not $PSCmdlet.ShouldProcess($TargetVmResourceId, 'Execute Ghost Trap Stage 3 Snap-Shut')) {
    return Format-SnapShutResult -Status 'whatif' -Reason 'whatif' -Checklist @($checklist)
}

# Step 1: Disable startVMOnConnect on the Ghost Trap host pool.
$hpPayload = (@{ properties = @{ startVMOnConnect = $false } } | ConvertTo-Json -Depth 4 -Compress)
$hpResp = Invoke-ArmJson -Method 'PATCH' -Path "$($HostPoolResourceId)?api-version=2024-04-03" -Payload $hpPayload
$hpCode = [int](Get-JsonProp -Obj $hpResp -Name 'StatusCode' -Default 0)
if ($hpCode -lt 200 -or $hpCode -ge 300) {
    return Format-SnapShutResult -Status 'failed' -Reason 'host-pool-patch-failed' -Checklist @($checklist)
}
$actionsCompleted.Add('host-pool-start-vm-on-connect-disabled')

# Step 2 (ModeA only): Delete matching Canary user RBAC assignment(s) on the Application Group.
if ($TrapMode -eq 'ModeA') {
    $raListResp = Invoke-ArmJson -Method 'GET' -Path "$($ApplicationGroupResourceId)/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01"
    $raListCode = [int](Get-JsonProp -Obj $raListResp -Name 'StatusCode' -Default 0)
    if ($raListCode -lt 200 -or $raListCode -ge 300) {
        return Format-SnapShutResult -Status 'failed' -Reason 'appgroup-role-assignment-list-failed' -Checklist @($checklist)
    }
    $raDoc = ConvertFrom-ArmContent -Response $raListResp
    $raItems = @(Get-JsonProp -Obj $raDoc -Name 'value' -Default @())
    $deletedCount = 0
    foreach ($ra in $raItems) {
        $raId = [string](Get-JsonProp -Obj $ra -Name 'id' -Default '')
        $raProps = Get-JsonProp -Obj $ra -Name 'properties'
        $raScope = [string](Get-JsonProp -Obj $raProps -Name 'scope' -Default '')
        $principalId = [string](Get-JsonProp -Obj $raProps -Name 'principalId' -Default '')
        $principalType = [string](Get-JsonProp -Obj $raProps -Name 'principalType' -Default '')
        if ($raScope -ine $ApplicationGroupResourceId) { continue }
        $isMatch = if (-not [string]::IsNullOrEmpty($CanaryUserObjectId)) {
            $principalId -ieq $CanaryUserObjectId
        }
        else {
            $principalType -ieq 'User'
        }
        if ($isMatch -and -not [string]::IsNullOrEmpty($raId)) {
            $delResp = Invoke-ArmJson -Method 'DELETE' -Path "$($raId)?api-version=2022-04-01"
            $delCode = [int](Get-JsonProp -Obj $delResp -Name 'StatusCode' -Default 0)
            if ($delCode -lt 200 -or $delCode -ge 300) {
                return Format-SnapShutResult -Status 'failed' -Reason 'appgroup-role-assignment-delete-failed' -Checklist @($checklist)
            }
            $deletedCount++
        }
    }
    $actionsCompleted.Add("appgroup-user-assignments-removed:$deletedCount")
}

# Step 3: Swap primary NIC NSG to Seal NSG with ETag concurrency guard.
$nicResp = Invoke-ArmJson -Method 'GET' -Path "$($primaryNicId)?api-version=2023-11-01"
$nicCode = [int](Get-JsonProp -Obj $nicResp -Name 'StatusCode' -Default 0)
if ($nicCode -lt 200 -or $nicCode -ge 300) {
    return Format-SnapShutResult -Status 'failed' -Reason 'nic-read-failed' -Checklist @($checklist)
}
$nicDoc = ConvertFrom-ArmContent -Response $nicResp
$nicEtag = [string](Get-JsonProp -Obj $nicDoc -Name 'etag' -Default '')
$nicProps = Get-JsonProp -Obj $nicDoc -Name 'properties'
$nicPutBody = [ordered]@{
    location   = [string](Get-JsonProp -Obj $nicDoc -Name 'location' -Default '')
    properties = [ordered]@{
        networkSecurityGroup = @{ id = $SealNsgId }
        ipConfigurations     = @(Get-JsonProp -Obj $nicProps -Name 'ipConfigurations' -Default @())
    }
}
if (-not [string]::IsNullOrWhiteSpace($nicEtag)) {
    $nicPutBody['etag'] = $nicEtag
}
$putHeaders = @{}
if (-not [string]::IsNullOrWhiteSpace($nicEtag)) {
    $putHeaders['If-Match'] = $nicEtag
}
$nicPutResp = Invoke-ArmJson -Method 'PUT' -Path "$($primaryNicId)?api-version=2023-11-01" -Payload ($nicPutBody | ConvertTo-Json -Depth 10 -Compress) -Headers $putHeaders
$nicPutCode = [int](Get-JsonProp -Obj $nicPutResp -Name 'StatusCode' -Default 0)
if ($nicPutCode -eq 412) {
    return Format-SnapShutResult -Status 'failed' -Reason 'etag-conflict' -Checklist @($checklist)
}
if ($nicPutCode -lt 200 -or $nicPutCode -ge 300) {
    return Format-SnapShutResult -Status 'failed' -Reason 'seal-nsg-attach-failed' -Checklist @($checklist)
}
$actionsCompleted.Add('seal-nsg-attached')

# Step 4: Tag VM as sealed.
$mergedTags = [ordered]@{}
if ($null -ne $vmTags) {
    if ($vmTags -is [System.Collections.IDictionary]) {
        foreach ($k in $vmTags.Keys) { $mergedTags[$k] = $vmTags[$k] }
    }
    else {
        foreach ($p in $vmTags.PSObject.Properties) { $mergedTags[$p.Name] = $p.Value }
    }
}
$mergedTags['avd-ghost-trap-state'] = 'sealed'
$mergedTags['avd-ghost-trap-sealed-utc'] = $sealedUtc
$tagPayload = (@{ properties = @{ tags = $mergedTags } } | ConvertTo-Json -Depth 6 -Compress)
$tagResp = Invoke-ArmJson -Method 'PUT' -Path "$($TargetVmResourceId)/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" -Payload $tagPayload
$tagCode = [int](Get-JsonProp -Obj $tagResp -Name 'StatusCode' -Default 0)
if ($tagCode -lt 200 -or $tagCode -ge 300) {
    return Format-SnapShutResult -Status 'failed' -Reason 'vm-tag-update-failed' -Checklist @($checklist)
}
$actionsCompleted.Add('vm-tagged-sealed')

# Step 5: Deallocate VM and confirm PowerState/deallocated via instanceView before reporting sealed.
$deallocResp = Invoke-ArmJson -Method 'POST' -Path "$($TargetVmResourceId)/deallocate?api-version=2024-07-01"
$deallocCode = [int](Get-JsonProp -Obj $deallocResp -Name 'StatusCode' -Default 0)
if ($deallocCode -lt 200 -or $deallocCode -ge 300) {
    return Format-SnapShutResult -Status 'failed' -Reason 'vm-deallocate-failed' -Checklist @($checklist)
}
$deallocConfirmed = $false
$pollStart = [datetime]::UtcNow
while ($true) {
    $ivResp = Invoke-ArmJson -Method 'GET' -Path "$($TargetVmResourceId)/instanceView?api-version=2024-07-01"
    $ivCode = [int](Get-JsonProp -Obj $ivResp -Name 'StatusCode' -Default 0)
    if ($ivCode -ge 200 -and $ivCode -lt 300) {
        $ivDoc = ConvertFrom-ArmContent -Response $ivResp
        $statuses = @(Get-JsonProp -Obj $ivDoc -Name 'statuses' -Default @())
        foreach ($st in $statuses) {
            if ([string](Get-JsonProp -Obj $st -Name 'code' -Default '') -eq 'PowerState/deallocated') {
                $deallocConfirmed = $true
                break
            }
        }
    }
    if ($deallocConfirmed) { break }
    $elapsed = ([datetime]::UtcNow - $pollStart).TotalSeconds
    if ($elapsed -ge $MaxDeallocatePollSeconds) { break }
    if ($DeallocatePollIntervalSeconds -gt 0) {
        Start-Sleep -Seconds $DeallocatePollIntervalSeconds
    }
    else {
        break
    }
}
if (-not $deallocConfirmed) {
    $warnings.Add("VM deallocate returned HTTP $deallocCode, but PowerState/deallocated was not confirmed within $MaxDeallocatePollSeconds second(s).")
    return Format-SnapShutResult -Status 'failed' -Reason 'vm-deallocate-not-confirmed' -Checklist @($checklist)
}
$actionsCompleted.Add('vm-deallocated')

return Format-SnapShutResult -Status 'sealed' -Reason 'completed' -Checklist @($checklist)
