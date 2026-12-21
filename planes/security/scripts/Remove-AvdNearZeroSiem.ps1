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
    [hashtable]$ResourceManifest,

    [string]$DeploymentName = '',

    [string]$SubscriptionId = '',

    [string]$ResourceGroupName = '',

    [string]$BatchId = '',

    [string]$NamePrefix = '',

    [switch]$DiscardLastCopy,

    [string]$VerifiedBackupPath = '',

    [string]$VerifiedBackupHash = '',

    [switch]$AllowEmptyManifest,

    [switch]$SkipLeftoverCheck,

    [string]$KeepRunningUntil = '',

    [scriptblock]$InvokeStep,

    [scriptblock]$CheckLeftovers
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

function Invoke-AzCliDelete {
    param(
        [string]$Step,
        [string]$Target,
        [string]$SubId,
        [string]$RgName
    )
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        throw "status=incomplete: Azure CLI (az) is required when -InvokeStep is omitted (failed at $Step for '$Target')."
    }
    $subArgs = if (-not [string]::IsNullOrWhiteSpace($SubId)) { @('--subscription', $SubId) } else { @() }
    $azOut = @()
    switch ($Step) {
        'Step1-Exporter' {
            if ($Target -like 'vnet-flow:*') {
                $id = $Target.Substring(10)
                $azOut = @(az resource delete --ids $id @subArgs 2>&1)
            }
            elseif ($Target -match '\|') {
                $parts = $Target -split '\|', 2
                $azOut = @(az monitor diagnostic-settings delete --resource $parts[0] --name $parts[1] @subArgs 2>&1)
            }
            else {
                $azOut = @(az monitor diagnostic-settings subscription delete --name $Target --yes @subArgs 2>&1)
            }
        }
        'Step2-Alert' {
            if ($Target -like '/subscriptions/*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            elseif (-not [string]::IsNullOrWhiteSpace($RgName)) {
                $azOut = @(az monitor activity-log alert delete --name $Target --resource-group $RgName @subArgs 2>&1)
            }
            else {
                throw "status=incomplete: Activity Log Alert '$Target' requires full resource ID or -ResourceGroupName."
            }
        }
        'Step2-Sentinel' {
            throw "status=incomplete: Live Sentinel teardown step '$Target' requires workspace-scoped retention reset (<= 90d) and Sentinel offboarding via Azure CLI/portal (up to 48h SLA)."
        }
        'Step3-Sink' {
            if ($Target -like '*Microsoft.OperationalInsights/workspaces*') {
                $azOut = @(az monitor log-analytics workspace delete --ids $Target --force true --yes @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.Storage/storageAccounts*') {
                $azOut = @(az storage account delete --ids $Target --yes @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.KeyVault/vaults*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.DesktopVirtualization/hostPools*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            elseif (-not [string]::IsNullOrWhiteSpace($RgName)) {
                # Handle short names by trying workspace force delete first, then storage account delete.
                if ($Target -like '*-law-*') {
                    $azOut = @(az monitor log-analytics workspace delete --workspace-name $Target --resource-group $RgName --force true --yes @subArgs 2>&1)
                }
                else {
                    $azOut = @(az storage account delete --name $Target --resource-group $RgName --yes @subArgs 2>&1)
                }
            }
            else {
                throw "status=incomplete: Sink '$Target' requires full ARM resource ID or -ResourceGroupName."
            }
        }
        'Step3-GhostTrap' {
            if ($Target -like '*Microsoft.Compute/virtualMachines*') {
                $azOut = @(az vm delete --ids $Target --yes @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.Network/networkInterfaces*') {
                $azOut = @(az network nic delete --ids $Target @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.Compute/disks*') {
                $azOut = @(az disk delete --ids $Target --yes @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.Compute/snapshots*') {
                $azOut = @(az snapshot delete --ids $Target @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.Network/virtualNetworks*') {
                $azOut = @(az network vnet delete --ids $Target @subArgs 2>&1)
            }
            elseif ($Target -like '*Microsoft.Network/networkSecurityGroups*') {
                $azOut = @(az network nsg delete --ids $Target @subArgs 2>&1)
            }
            elseif ($Target -like '/subscriptions/*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            else {
                throw "status=incomplete: Step '$Step' target '$Target' requires a full ARM resource ID for automated az deletion."
            }
        }
        'Step3-Identity' {
            if ($Target -match '^/?(?<scope>.+?)/providers/Microsoft\.Authorization/policyAssignments/(?<name>[^/]+)$') {
                $azOut = @(az policy assignment delete --name $Matches['name'] --scope $Matches['scope'] 2>&1)
            }
            elseif ($Target -like '*policyAssignments*') {
                $azOut = @(az policy assignment delete --name (($Target -split '/')[-1]) @subArgs 2>&1)
            }
            elseif ($Target -like 'policy:*') {
                $azOut = @(az policy assignment delete --name $Target.Substring(7) @subArgs 2>&1)
            }
            elseif ($Target -like '*roleAssignments*') {
                $azOut = @(az role assignment delete --ids $Target 2>&1)
            }
            elseif ($Target -like '*roleDefinitions*') {
                $roleId = ($Target -split '/')[-1]
                $azOut = @(az role definition delete --name $roleId @subArgs 2>&1)
            }
            elseif ($Target -like '/subscriptions/*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            else {
                $azOut = @(az role definition delete --name $Target @subArgs 2>&1)
            }
        }
        'Step2-Pipeline' {
            if ($Target -like '/subscriptions/*' -and $Target -like '*Microsoft.Insights/dataCollectionRules*') {
                $assocJson = az rest --method GET --uri "https://management.azure.com$Target/associations?api-version=2022-06-01" -o json 2>$null
                if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($assocJson)) {
                    $assocDoc = $assocJson | ConvertFrom-Json
                    foreach ($assoc in @($assocDoc.value | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace($_.id) })) {
                        az rest --method DELETE --uri "https://management.azure.com$($assoc.id)?api-version=2022-06-01" | Out-Null
                    }
                }
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            elseif ($Target -like '/subscriptions/*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            else {
                throw "status=incomplete: Step '$Step' target '$Target' requires a full ARM resource ID for automated az deletion."
            }
        }
        default {
            if ($Target -like '/subscriptions/*') {
                $azOut = @(az resource delete --ids $Target @subArgs 2>&1)
            }
            else {
                throw "status=incomplete: Step '$Step' target '$Target' requires a full ARM resource ID for automated az deletion."
            }
        }
    }
    $deleteExitCode = $LASTEXITCODE
    if ($deleteExitCode -ne 0) {
        $errText = ($azOut | ForEach-Object { [string]$_ }) -join ' '
        $alreadyGone = ($errText -match 'ResourceNotFound|ResourceGroupNotFound|NotFound|could not be found|was not found|\b404\b')
        if (-not $alreadyGone -and $Target -like '/subscriptions/*') {
            if ($Target -match '^/subscriptions/[^/]+/resourceGroups/(?<rg>[^/]+)/') {
                $rgExists = (az group exists --name $Matches['rg'] @subArgs -o tsv 2>$null)
                if ($LASTEXITCODE -eq 0 -and ([string]$rgExists).Trim().ToLowerInvariant() -eq 'false') {
                    $alreadyGone = $true
                }
            }
            if (-not $alreadyGone -and $Target -notlike '*Microsoft.Compute/virtualMachines*') {
                $probeOut = @(az resource show --ids $Target @subArgs 2>&1)
                if ($LASTEXITCODE -ne 0 -and (($probeOut | ForEach-Object { [string]$_ }) -join ' ') -match 'ResourceNotFound|ResourceGroupNotFound|NotFound|could not be found|was not found') {
                    $alreadyGone = $true
                }
            }
        }
        if ($alreadyGone) {
            $warnings.Add("$Step`: '$Target' already absent (treated as deleted).")
            return
        }
        throw "status=incomplete: Azure CLI delete failed at $Step for '$Target' (exit $deleteExitCode)."
    }
}

function Invoke-TeardownAction {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        [string]$Step,
        [string]$Target,
        [string]$Action,
        [scriptblock]$Callback,
        [string]$SubId,
        [string]$RgName
    )
    if ($PSCmdlet.ShouldProcess($Target, "$Step`: $Action")) {
        $actionsTaken.Add("$Step`: $Target ($Action)")
        if ($null -ne $Callback) {
            & $Callback $Step $Target $Action
        }
        else {
            Invoke-AzCliDelete -Step $Step -Target $Target -SubId $SubId -RgName $RgName
        }
    }
}

if ($null -eq $ResourceManifest) {
    if ([string]::IsNullOrWhiteSpace($DeploymentName)) {
        throw 'Provide -ResourceManifest hashtable or -DeploymentName for deployment-derived teardown discovery.'
    }
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        throw 'Azure CLI (az) is required for -DeploymentName manifest discovery.'
    }
    $subArgs = if (-not [string]::IsNullOrWhiteSpace($SubscriptionId)) { @('--subscription', $SubscriptionId) } else { @() }
    $depJson = az deployment sub show --name $DeploymentName @subArgs -o json
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to read subscription deployment '$DeploymentName'."
    }
    $dep = $depJson | ConvertFrom-Json -AsHashtable
    $outputs = if ($dep.properties -and $dep.properties.outputs) { $dep.properties.outputs } else { @{} }
    $diagList = @()
    if (-not [string]::IsNullOrWhiteSpace($NamePrefix)) {
        $diagList = @("$NamePrefix-sub-activity")
    }
    if ($outputs.ContainsKey('teardownManifest') -and $null -ne $outputs.teardownManifest.value) {
        $ResourceManifest = @{}
        $rawManifest = $outputs.teardownManifest.value
        foreach ($mk in $rawManifest.Keys) {
            $val = $rawManifest[$mk]
            $ResourceManifest[$mk] = if ($null -eq $val) { @() } elseif ($val -is [System.Array]) { @($val) } else { @($val) }
        }
        $ResourceManifest['diagnosticSettings'] = $diagList
    }
    else {
        $wsId = if ($outputs.ContainsKey('nearZeroSiemWorkspaceId')) { [string]$outputs.nearZeroSiemWorkspaceId.value } else { '' }
        $stId = if ($outputs.ContainsKey('nearZeroSiemStorageAccountId')) { [string]$outputs.nearZeroSiemStorageAccountId.value } else { '' }
        $kvId = if ($outputs.ContainsKey('canaryVaultId')) { [string]$outputs.canaryVaultId.value } else { '' }
        $hpId = if ($outputs.ContainsKey('honeyHostPoolId')) { [string]$outputs.honeyHostPoolId.value } else { '' }
        $dcrId = if ($outputs.ContainsKey('inSessionCanaryDcrId')) { [string]$outputs.inSessionCanaryDcrId.value } else { '' }
        $qNsgId = if ($outputs.ContainsKey('quarantineNsgId')) { [string]$outputs.quarantineNsgId.value } else { '' }
        $gtHpId = if ($outputs.ContainsKey('ghostTrapHostPoolId')) { [string]$outputs.ghostTrapHostPoolId.value } else { '' }
        $polIds = if ($outputs.ContainsKey('policyAssignmentIds') -and $null -ne $outputs.policyAssignmentIds.value) { @($outputs.policyAssignmentIds.value) } else { @() }
        $ResourceManifest = @{
            diagnosticSettings     = $diagList
            logAnalyticsWorkspaces = if (-not [string]::IsNullOrWhiteSpace($wsId)) { @($wsId) } else { @() }
            storageAccounts        = if (-not [string]::IsNullOrWhiteSpace($stId)) { @($stId) } else { @() }
            canaryKeyVaults        = if (-not [string]::IsNullOrWhiteSpace($kvId)) { @($kvId) } else { @() }
            canaryHostPools        = if (-not [string]::IsNullOrWhiteSpace($hpId)) { @($hpId) } else { @() }
            canaryDcrs             = if (-not [string]::IsNullOrWhiteSpace($dcrId)) { @($dcrId) } else { @() }
            quarantineNsgs         = if (-not [string]::IsNullOrWhiteSpace($qNsgId)) { @($qNsgId) } else { @() }
            ghostTrapHostPools     = if (-not [string]::IsNullOrWhiteSpace($gtHpId)) { @($gtHpId) } else { @() }
            policyAssignments      = $polIds
        }
    }
}

# Step (0): Non-destructive preflight checks BEFORE touching Diagnostic Settings.
$laWorkspaces = @(Get-OptKey -Map $ResourceManifest -Key 'logAnalyticsWorkspaces' -Default @() | Where-Object { $null -ne $_ })
$stAccounts = @(Get-OptKey -Map $ResourceManifest -Key 'storageAccounts' -Default @() | Where-Object { $null -ne $_ })
$manifestResourceCount = $laWorkspaces.Count + $stAccounts.Count
foreach ($k in @('diagnosticSettings', 'vnetFlowLogs', 'dcrAssociations', 'canaryDcrs', 'activityLogAlerts', 'scheduledQueryRules', 'actionGroups', 'automationSchedules', 'compactionJobs', 'containerRegistries', 'contentSafetyResources', 'budgets', 'temporaryIpRules', 'customRbacRoles', 'policyAssignments', 'federatedCredentials', 'canaryKeyVaults', 'canaryHostPools', 'quarantineNsgs', 'ghostTrapVms', 'ghostTrapNics', 'ghostTrapDisks', 'ghostTrapSnapshots', 'ghostTrapNsgs', 'ghostTrapHostPools', 'ghostTrapAppGroups', 'ghostTrapWorkspaces', 'ghostTrapVnets')) {
    $manifestResourceCount += @(Get-OptKey -Map $ResourceManifest -Key $k -Default @() | Where-Object { $null -ne $_ }).Count
}
if ($manifestResourceCount -eq 0 -and -not $AllowEmptyManifest) {
    throw 'Step (0) preflight aborted: ResourceManifest contains zero resources (pass -AllowEmptyManifest to override).'
}

$backupVerified = $false
if (-not [string]::IsNullOrWhiteSpace($VerifiedBackupPath)) {
    if (-not (Test-Path -Path $VerifiedBackupPath -PathType Leaf)) {
        throw "Step (0) preflight aborted: -VerifiedBackupPath not found: '$VerifiedBackupPath'."
    }
    $computedHash = (Get-FileHash -Path $VerifiedBackupPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if (-not [string]::IsNullOrWhiteSpace($VerifiedBackupHash) -and ($computedHash -ne $VerifiedBackupHash.Trim().ToLowerInvariant())) {
        throw "Step (0) preflight aborted: recomputed backup SHA-256 ($computedHash) does not match -VerifiedBackupHash."
    }
    $backupVerified = ($computedHash -match '^[0-9a-f]{64}$')
}
elseif (-not [string]::IsNullOrWhiteSpace($VerifiedBackupHash) -and -not $DiscardLastCopy) {
    throw 'Step (0) preflight aborted: -VerifiedBackupHash alone is insufficient; provide -VerifiedBackupPath so SHA-256 can be recomputed.'
}

$gtSnapshots = @(Get-OptKey -Map $ResourceManifest -Key 'ghostTrapSnapshots' -Default @() | Where-Object { $null -ne $_ })
$canaryKeyVaults = @(Get-OptKey -Map $ResourceManifest -Key 'canaryKeyVaults' -Default @() | Where-Object { $null -ne $_ })
$canaryHostPools = @(Get-OptKey -Map $ResourceManifest -Key 'canaryHostPools' -Default @() | Where-Object { $null -ne $_ })
$hasCopyProof = $DiscardLastCopy -or $backupVerified
$hasDataSinks = ($laWorkspaces.Count -gt 0) -or ($stAccounts.Count -gt 0) -or ($gtSnapshots.Count -gt 0) -or ($canaryKeyVaults.Count -gt 0) -or ($canaryHostPools.Count -gt 0)
if ($hasDataSinks -and -not $hasCopyProof) {
    throw 'Step (0) preflight aborted: sole-copy data guard triggered. Provide -DiscardLastCopy or -VerifiedBackupPath covering LA-only hot tables, cold-lake blobs, canary Key Vaults/Host Pools, and Ghost Trap forensic snapshots before modifying Diagnostic Settings.'
}

if ([bool](Get-OptKey -Map $ResourceManifest -Key 'hasLockedImmutability' -Default $false)) {
    throw 'Step (0) preflight aborted: locked blob immutability policy detected on cold-lake container.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'hasLegalHolds' -Default $false)) {
    throw 'Step (0) preflight aborted: blob legal hold detected on cold-lake container.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'sentinelOffboardLocked' -Default $false)) {
    throw 'Step (0) preflight aborted: Sentinel offboard lock or Data Lake support-request block is active.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'hasQuarantineHold' -Default $false)) {
    throw 'Step (0) preflight aborted: one or more session hosts carry avd-quarantine-hold=true. Resolve active investigation before teardown.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'quarantineNsgAttached' -Default $false)) {
    throw 'Step (0) preflight aborted: one or more NICs remain attached to the Quarantine NSG. Run Invoke-AvdHostContainment.ps1 -Action Revert first.'
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'hasActiveGhostTrap' -Default $false)) {
    throw 'Step (0) preflight aborted: one or more Ghost Trap VMs remain active/unsealed. Run Invoke-AvdGhostTrapSnapShut.ps1 before teardown.'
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
    Invoke-TeardownAction -Step 'Step1-Exporter' -Target ([string]$item) -Action 'Remove diagnostic setting' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'vnetFlowLogs' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step1-Exporter' -Target ("vnet-flow:$([string]$item)") -Action 'Remove VNet flow log' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}

# Step (2): Pipelines, rules, schedules, compaction compute, Sentinel.
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'dcrAssociations' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Pipeline' -Target ([string]$item) -Action 'Remove DCR/DCE association' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'canaryDcrs' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Pipeline' -Target ([string]$item) -Action 'Remove in-session canary DCR' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'activityLogAlerts' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Alert' -Target ([string]$item) -Action 'Remove Activity Log Alert' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'scheduledQueryRules' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Alert' -Target ([string]$item) -Action 'Remove Scheduled Query Rule' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'actionGroups' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Alert' -Target ([string]$item) -Action 'Remove Action Group' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'automationSchedules' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Automation' -Target ([string]$item) -Action 'Remove Automation schedule/account' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'compactionJobs' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step2-Compute' -Target ([string]$item) -Action 'Remove Container Apps job/environment' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
if ([bool](Get-OptKey -Map $ResourceManifest -Key 'sentinelEnabled' -Default $false)) {
    Invoke-TeardownAction -Step 'Step2-Sentinel' -Target 'sentinel-tables' -Action 'Reset per-table retention <= 90 days before Sentinel removal' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
    Invoke-TeardownAction -Step 'Step2-Sentinel' -Target 'sentinel-solution' -Action 'Remove Microsoft Sentinel (allow up to 48h offboard SLA)' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}

# Step (3): Sinks, auxiliary resources, and identities.
foreach ($ws in $laWorkspaces) {
    Invoke-TeardownAction -Step 'Step3-Sink' -Target ([string]$ws) -Action 'Delete Log Analytics workspace (forceDelete=true)' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($st in $stAccounts) {
    Invoke-TeardownAction -Step 'Step3-Sink' -Target ([string]$st) -Action 'Delete cold-lake/throwaway Storage Account' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'containerRegistries' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Aux' -Target ([string]$item) -Action 'Delete Container Registry' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'contentSafetyResources' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Aux' -Target ([string]$item) -Action 'Delete Content Safety resource' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'budgets' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Aux' -Target ([string]$item) -Action 'Delete Cost Management budget' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'temporaryIpRules' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Network' -Target ([string]$item) -Action 'Remove temporary storage IP rule' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'canaryKeyVaults' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Sink' -Target ([string]$item) -Action 'Delete Honey Key Vault canary (purge soft-deleted lab vault if deterministic redeploy needed)' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'canaryHostPools' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Sink' -Target ([string]$item) -Action 'Delete Honey Host Pool canary' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'quarantineNsgs' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Network' -Target ([string]$item) -Action 'Delete Quarantine NSG (verified zero attached NICs)' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
# Strict dependency order for optional Tier 3 Shape 1 Ghost Trap teardown (ADR 0047).
# Delete VNet before NSGs so subnet association on the Open NSG never blocks NSG deletion.
foreach ($gtStage in @(
        @{ Key = 'ghostTrapVms'; Action = 'Delete sealed Ghost Trap VM' },
        @{ Key = 'ghostTrapNics'; Action = 'Delete Ghost Trap NIC' },
        @{ Key = 'ghostTrapDisks'; Action = 'Delete Ghost Trap OS disk' },
        @{ Key = 'ghostTrapSnapshots'; Action = 'Delete Ghost Trap forensic OS-disk snapshot (after Step 0 backup or -DiscardLastCopy)' },
        @{ Key = 'ghostTrapHostPools'; Action = 'Delete Ghost Trap Host Pool' },
        @{ Key = 'ghostTrapAppGroups'; Action = 'Delete Ghost Trap Application Group' },
        @{ Key = 'ghostTrapWorkspaces'; Action = 'Delete Ghost Trap AVD Workspace' },
        @{ Key = 'ghostTrapVnets'; Action = 'Delete dedicated zero-peered Ghost Trap VNet' },
        @{ Key = 'ghostTrapNsgs'; Action = 'Delete Ghost Trap Open/Seal NSG (after VNet removal)' }
    )) {
    foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key $gtStage.Key -Default @() | Where-Object { $null -ne $_ })) {
        Invoke-TeardownAction -Step 'Step3-GhostTrap' -Target ([string]$item) -Action $gtStage.Action -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
    }
}
# Delete role assignments before role definitions to prevent RoleDefinitionHasAssignments.
$rawRbacItems = @(Get-OptKey -Map $ResourceManifest -Key 'customRbacRoles' -Default @() | Where-Object { $null -ne $_ })
$rbacAssignments = @($rawRbacItems | Where-Object { [string]$_ -like '*roleAssignments*' })
$rbacDefinitions = @($rawRbacItems | Where-Object { [string]$_ -notlike '*roleAssignments*' })
foreach ($item in $rbacAssignments) {
    Invoke-TeardownAction -Step 'Step3-Identity' -Target ([string]$item) -Action 'Remove custom RBAC role assignment' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in $rbacDefinitions) {
    Invoke-TeardownAction -Step 'Step3-Identity' -Target ([string]$item) -Action 'Remove custom RBAC role definition' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'policyAssignments' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Identity' -Target ([string]$item) -Action 'Remove subscription Policy Assignment' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}
foreach ($item in @(Get-OptKey -Map $ResourceManifest -Key 'federatedCredentials' -Default @() | Where-Object { $null -ne $_ })) {
    Invoke-TeardownAction -Step 'Step3-Identity' -Target ([string]$item) -Action 'Remove federated OIDC credential' -Callback $InvokeStep -SubId $SubscriptionId -RgName $ResourceGroupName
}

# Step (4): Verify zero leftovers when running live or when custom -CheckLeftovers probe is supplied.
$leftovers = @()
$leftoverQueriesRun = 0
if (-not $SkipLeftoverCheck -and -not $WhatIfPreference) {
    if ($null -ne $CheckLeftovers) {
        $leftovers = @(& $CheckLeftovers | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) })
        $leftoverQueriesRun = 1
    }
    elseif ($null -eq $InvokeStep) {
        $subArgs = if (-not [string]::IsNullOrWhiteSpace($SubscriptionId)) { @('--subscription', $SubscriptionId) } else { @() }
        for ($poll = 1; $poll -le 6; $poll++) {
            $leftovers = @()
            if (-not [string]::IsNullOrWhiteSpace($NamePrefix)) {
                $remDiag = (az monitor diagnostic-settings subscription list @subArgs --query "value[?name=='$NamePrefix-sub-activity'].name" -o tsv)
                if ($LASTEXITCODE -ne 0) { throw "Teardown verification query failed for diagnostic settings (exit $LASTEXITCODE)." }
                $leftoverQueriesRun++
                if (-not [string]::IsNullOrWhiteSpace($remDiag)) { $leftovers += @($remDiag -split "`n") }

                $remPol = (az policy assignment list @subArgs --query "[?starts_with(name, '$NamePrefix-')].name" -o tsv)
                if ($LASTEXITCODE -ne 0) { throw "Teardown verification query failed for policy assignments (exit $LASTEXITCODE)." }
                $leftoverQueriesRun++
                if (-not [string]::IsNullOrWhiteSpace($remPol)) { $leftovers += @($remPol -split "`n") }
            }
            if (-not [string]::IsNullOrWhiteSpace($BatchId)) {
                $remTag = (az resource list @subArgs --tag "batch-id=$BatchId" --query '[].id' -o tsv)
                if ($LASTEXITCODE -ne 0) { throw "Teardown verification query failed for tagged resources (exit $LASTEXITCODE)." }
                $leftoverQueriesRun++
                if (-not [string]::IsNullOrWhiteSpace($remTag)) { $leftovers += @($remTag -split "`n") }
            }
            if ($leftoverQueriesRun -eq 0 -or $leftovers.Count -eq 0 -or $poll -eq 6) { break }
            Start-Sleep -Seconds 5
        }
        if ($leftoverQueriesRun -eq 0) {
            $warnings.Add('Leftover verification executed zero live queries because neither -NamePrefix nor -BatchId was supplied.')
        }
    }
}
if ($leftovers.Count -gt 0) {
    throw "Teardown verification failed: $($leftovers.Count) leftover resource(s) remain ($($leftovers -join ', '))."
}

$status = if ($WhatIfPreference) { 'whatif' } else { 'completed' }
return [ordered]@{
    status           = $status
    actionsTaken     = @($actionsTaken)
    warnings         = @($warnings)
    keepRunningUntil = $KeepRunningUntil
    leftovers        = @($leftovers)
    leftoverVerified = ($leftoverQueriesRun -gt 0 -or $null -ne $CheckLeftovers)
}
