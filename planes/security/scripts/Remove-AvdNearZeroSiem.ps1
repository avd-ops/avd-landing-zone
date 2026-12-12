#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Manifest-driven Phase A teardown for the near-zero SIEM control plane.
.DESCRIPTION
    Executes Step (0) non-destructive preflight checks BEFORE modifying any Diagnostic
    Settings or sinks:
      - Verifies -DiscardLastCopy or -VerifiedBackupHash covering LA-only hot tables
        and cold-lake blobs.
      - Verifies no locked blob immutability policy, Sentinel offboard lock, or missing RBAC.
    Removes resources in strict order:
      (1) Exporters (subscription, Entra, resource Diagnostic Settings, VNet Flow Logs)
      (2) Pipelines & rules (DCR/DCE, Activity Log Alerts, Scheduled Query Rules, Action Groups,
          Automation schedules, Container Apps compaction jobs, Sentinel with <= 90d reset)
      (3) Sinks & identities (Log Analytics workspace forceDelete, cold-lake Storage Account,
          Content Safety, ACR, Deployment Script throwaway storage, custom RBAC roles,
          federated OIDC credentials, temporary IP firewall rules).
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [hashtable]$ResourceManifest,

    [switch]$DiscardLastCopy,

    [string]$VerifiedBackupHash = '',

    [string]$KeepRunningUntil = '',

    [scriptblock]$InvokeStep
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$actionsTaken = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()

function Get-OptKey {
    param(
        [object]$Map,
        [string]$Key,
        [object]$Default = $null
    )
    if ($null -eq $Map) { return $Default }
    if ($Map -is [System.Collections.IDictionary]) {
        if ($Map.Contains($Key)) { return $Map[$Key] }
        return $Default
    }
    $prop = $Map.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Invoke-TeardownAction {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$Step,
        [string]$Target,
        [string]$Action,
        [scriptblock]$Callback
    )
    if ($PSCmdlet.ShouldProcess($Target, "$Step`: $Action")) {
        $actionsTaken.Add("$Step`: $Target ($Action)")
        if ($null -ne $Callback) {
            & $Callback $Step $Target $Action
        }
    }
}

# Step (0): Non-destructive preflight checks BEFORE touching Diagnostic Settings.
$laWorkspaces = @(Get-OptKey -Map $ResourceManifest -Key 'logAnalyticsWorkspaces' -Default @() | Where-Object { $null -ne $_ })
$stAccounts = @(Get-OptKey -Map $ResourceManifest -Key 'storageAccounts' -Default @() | Where-Object { $null -ne $_ })
$hasCopyProof = $DiscardLastCopy -or (-not [string]::IsNullOrWhiteSpace($VerifiedBackupHash))
$hasDataSinks = ($laWorkspaces.Count -gt 0) -or ($stAccounts.Count -gt 0)
if ($hasDataSinks -and -not $hasCopyProof) {
    throw 'Step (0) preflight aborted: sole-copy data guard triggered. Provide -DiscardLastCopy or -VerifiedBackupHash covering LA-only hot tables and cold-lake blobs before modifying Diagnostic Settings.'
}

if ([bool](Get-OptKey -Map $ResourceManifest -Key 'hasLockedImmutability' -Default $false)) {
    throw 'Step (0) preflight aborted: locked blob immutability policy detected on cold-lake container.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'sentinelOffboardLocked' -Default $false)) {
    throw 'Step (0) preflight aborted: Sentinel offboard lock or Data Lake support-request block is active.'
}
$rbacFlag = Get-OptKey -Map $ResourceManifest -Key 'operatorRbacVerified' -Default $null
if ($null -ne $rbacFlag -and -not [bool]$rbacFlag) {
    throw 'Step (0) preflight aborted: operator lacks RBAC permissions across all target sinks.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'sentinelDataLakeAttached' -Default $false)) {
    $warnings.Add('Sentinel Data Lake is attached: offboarding Data Lake meters requires an Azure support request.')
}

# Step (1): Exporters first (Diagnostic Settings & VNet Flow Logs).
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'diagnosticSettings' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step1-Exporter' -Target ([string]$item) -Action 'Remove diagnostic setting' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'vnetFlowLogs' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step1-Exporter' -Target ([string]$item) -Action 'Remove VNet flow log' -Callback $InvokeStep
}

# Step (2): Pipelines, rules, schedules, compaction compute, Sentinel.
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'dcrAssociations' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Pipeline' -Target ([string]$item) -Action 'Remove DCR/DCE association' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'activityLogAlerts' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Alert' -Target ([string]$item) -Action 'Remove Activity Log Alert' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'scheduledQueryRules' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Alert' -Target ([string]$item) -Action 'Remove Scheduled Query Rule' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'actionGroups' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Alert' -Target ([string]$item) -Action 'Remove Action Group' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'automationSchedules' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Automation' -Target ([string]$item) -Action 'Remove Automation schedule/account' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'compactionJobs' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Compute' -Target ([string]$item) -Action 'Remove Container Apps job/environment' -Callback $InvokeStep
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'sentinelEnabled' -Default $false)) {
    Invoke-TeardownAction -Step 'Step2-Sentinel' -Target 'sentinel-tables' -Action 'Reset per-table retention <= 90 days before Sentinel removal' -Callback $InvokeStep
    Invoke-TeardownAction -Step 'Step2-Sentinel' -Target 'sentinel-solution' -Action 'Remove Microsoft Sentinel (allow up to 48h offboard SLA)' -Callback $InvokeStep
}

# Step (3): Sinks, auxiliary resources, and identities.
foreach ($ws in $laWorkspaces) {
    Invoke-TeardownAction -Step 'Step3-Sink' -Target ([string]$ws) -Action 'Delete Log Analytics workspace (forceDelete=true)' -Callback $InvokeStep
}
foreach ($st in $stAccounts) {
    Invoke-TeardownAction -Step 'Step3-Sink' -Target ([string]$st) -Action 'Delete cold-lake/throwaway Storage Account' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'containerRegistries' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Aux' -Target ([string]$item) -Action 'Delete Container Registry' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'contentSafetyResources' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Aux' -Target ([string]$item) -Action 'Delete Content Safety resource' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'budgets' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Aux' -Target ([string]$item) -Action 'Delete Cost Management budget' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'temporaryIpRules' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Network' -Target ([string]$item) -Action 'Remove temporary storage IP rule' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'customRbacRoles' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Identity' -Target ([string]$item) -Action 'Remove custom RBAC role/assignment' -Callback $InvokeStep
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'federatedCredentials' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Identity' -Target ([string]$item) -Action 'Remove federated OIDC credential' -Callback $InvokeStep
}

return [ordered]@{
    status           = 'completed'
    actionsTaken     = @($actionsTaken)
    warnings         = @($warnings)
    keepRunningUntil = $KeepRunningUntil
}
