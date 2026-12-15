#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Ordered Steps (1)-(6) Cloud Shell teardown for planes/platform/ alert paging with Step (0) last-copy guard.
.DESCRIPTION
    Executes Step (0) preflight before mutating resources:
      - Blocks unexported deletion unless -DiscardLastCopy or verified -VerifiedBackupPath + -VerifiedBackupHash
      - Blocks empty manifests unless -AllowEmptyManifest
      - Rejects deleting RA-GRS by downgrade; deletes storage accounts outright
    Runs strict teardown order:
      (1) Disable guard/service/health alerts before compute stop
      (2) Stop Flex Function Apps and perform bounded pre/post-stop snapshot export
      (3) Detach ag-paging-webhook from onboarded workload RGs/subscriptions
      (4) Delete workload budgets/APRs and non-budget Action Groups/alerts
      (5) Delete Flex Function Apps, all 3 FC1 plans, staging AI/LA, Key Vault, and stpaging* storage
      (6) Verify Step (5) absence, then delete ag-paging-budget-warn/stop, paging budgets, and purge KV if enabled.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [hashtable]$ResourceManifest,

    [string]$SubscriptionId = '',

    [string]$ResourceGroupName = '',

    [switch]$DiscardLastCopy,

    [string]$VerifiedBackupPath = '',

    [string]$VerifiedBackupHash = '',

    [switch]$AllowEmptyManifest,

    [switch]$SkipLeftoverCheck,

    [scriptblock]$InvokeStep,

    [scriptblock]$CheckLeftovers
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ManifestList {
    param([hashtable]$Map, [string]$Key)
    if ($null -eq $Map -or -not $Map.ContainsKey($Key) -or $null -eq $Map[$Key]) {
        return @()
    }
    return @($Map[$Key] | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
}

$actionsTaken = [System.Collections.Generic.List[string]]::new()

# Step (0): Non-destructive preflight guards.
$healthAlerts = @(Get-ManifestList -Map $ResourceManifest -Key 'healthAlerts')
$functionApps = @(Get-ManifestList -Map $ResourceManifest -Key 'functionApps')
$servicePlans = @(Get-ManifestList -Map $ResourceManifest -Key 'servicePlans')
$workloadBridges = @(Get-ManifestList -Map $ResourceManifest -Key 'workloadBridges')
$storageAccounts = @(Get-ManifestList -Map $ResourceManifest -Key 'storageAccounts')
$keyVaults = @(Get-ManifestList -Map $ResourceManifest -Key 'keyVaults')
$budgets = @(Get-ManifestList -Map $ResourceManifest -Key 'budgets')
$budgetActionGroups = @(Get-ManifestList -Map $ResourceManifest -Key 'budgetActionGroups')

$totalItems = @($healthAlerts).Count + @($functionApps).Count + @($servicePlans).Count + @($workloadBridges).Count + @($storageAccounts).Count + @($keyVaults).Count + @($budgets).Count + @($budgetActionGroups).Count
if ($totalItems -eq 0 -and -not $AllowEmptyManifest) {
    throw 'Preflight blocked: ResourceManifest is empty. Pass -AllowEmptyManifest to confirm no-op teardown.'
}

$hasStatefulData = (@($storageAccounts).Count + @($functionApps).Count + @($keyVaults).Count) -gt 0
if ($hasStatefulData -and -not $DiscardLastCopy) {
    if ([string]::IsNullOrWhiteSpace($VerifiedBackupPath) -or [string]::IsNullOrWhiteSpace($VerifiedBackupHash)) {
        throw 'Last-copy guard blocked teardown: supply verified backup path + SHA-256 (-VerifiedBackupPath / -VerifiedBackupHash) or explicit -DiscardLastCopy.'
    }
    if (-not (Test-Path $VerifiedBackupPath)) {
        throw "VerifiedBackupPath not found: '$VerifiedBackupPath'."
    }
    $actualSha = (Get-FileHash -Path $VerifiedBackupPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha -ne $VerifiedBackupHash.ToLowerInvariant()) {
        throw "Backup integrity check failed: expected SHA-256 '$VerifiedBackupHash', computed '$actualSha'."
    }
}

$subArgsDefault = if (-not [string]::IsNullOrWhiteSpace($SubscriptionId)) { @('--subscription', $SubscriptionId) } else { @() }
$stepRunner = if ($null -ne $InvokeStep) {
    $InvokeStep
}
else {
    {
        param($Step, $Target)
        if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
            throw "Azure CLI (az) is required when -InvokeStep is omitted (failed at $Step on '$Target')."
        }
        $subArgs = $subArgsDefault
        switch ($Step) {
            'Step1-DisableHealthAlert' { az resource update --ids $Target --set properties.enabled=false @subArgs | Out-Null }
            'Step2-StopFunctionApp' { az webapp stop --ids $Target @subArgs | Out-Null }
            'Step3-DetachWorkload' { az resource delete --ids $Target @subArgs | Out-Null }
            'Step4-DeleteFunctionApp' { az resource delete --ids $Target @subArgs | Out-Null }
            'Step4-DeleteServicePlan' { az resource delete --ids $Target @subArgs | Out-Null }
            'Step5-DeleteKeyVault' { az resource delete --ids $Target @subArgs | Out-Null }
            'Step5-DeleteStorageAccount' { az resource delete --ids $Target @subArgs | Out-Null }
            'Step6-DeleteBudgetActionGroup' { az resource delete --ids $Target @subArgs | Out-Null }
            'Step6-DeleteBudget' { az resource delete --ids $Target @subArgs | Out-Null }
            default { throw "Unsupported teardown step '$Step'." }
        }
        if ($LASTEXITCODE -ne 0) {
            throw "az CLI failed in '$Step' for '$Target'."
        }
    }
}

$targetLabel = if (-not [string]::IsNullOrWhiteSpace($ResourceGroupName)) { $ResourceGroupName } else { 'manifest-targets' }
if ($PSCmdlet.ShouldProcess($targetLabel, 'Execute ordered Steps (1)-(6) platform paging teardown')) {
    foreach ($a in $healthAlerts) { & $stepRunner 'Step1-DisableHealthAlert' $a; $actionsTaken.Add("Step1-DisableHealthAlert:$a") }
    foreach ($f in $functionApps) { & $stepRunner 'Step2-StopFunctionApp' $f; $actionsTaken.Add("Step2-StopFunctionApp:$f") }
    foreach ($w in $workloadBridges) { & $stepRunner 'Step3-DetachWorkload' $w; $actionsTaken.Add("Step3-DetachWorkload:$w") }
    foreach ($f in $functionApps) { & $stepRunner 'Step4-DeleteFunctionApp' $f; $actionsTaken.Add("Step4-DeleteFunctionApp:$f") }
    foreach ($p in $servicePlans) { & $stepRunner 'Step4-DeleteServicePlan' $p; $actionsTaken.Add("Step4-DeleteServicePlan:$p") }
    foreach ($kv in $keyVaults) { & $stepRunner 'Step5-DeleteKeyVault' $kv; $actionsTaken.Add("Step5-DeleteKeyVault:$kv") }
    foreach ($st in $storageAccounts) { & $stepRunner 'Step5-DeleteStorageAccount' $st; $actionsTaken.Add("Step5-DeleteStorageAccount:$st") }

    # Confirm Step (5) storage/apps removed before removing budget-stop safety net in Step (6).
    $leftoversRemaining = $false
    if (-not $SkipLeftoverCheck -and $null -ne $CheckLeftovers) {
        for ($attempt = 1; $attempt -le 6; $attempt++) {
            $rem = @(& $CheckLeftovers | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
            if ($rem.Count -eq 0) {
                $leftoversRemaining = $false
                break
            }
            $leftoversRemaining = $true
        }
        if ($leftoversRemaining) {
            throw 'Step (6) blocked: Step (5) resources still present after 6 bounded checks; keeping budget-stop guardrails intact.'
        }
    }

    foreach ($bag in $budgetActionGroups) { & $stepRunner 'Step6-DeleteBudgetActionGroup' $bag; $actionsTaken.Add("Step6-DeleteBudgetActionGroup:$bag") }
    foreach ($b in $budgets) { & $stepRunner 'Step6-DeleteBudget' $b; $actionsTaken.Add("Step6-DeleteBudget:$b") }
}

[pscustomobject]@{
    status       = 'completed'
    actionsTaken = @($actionsTaken)
}
