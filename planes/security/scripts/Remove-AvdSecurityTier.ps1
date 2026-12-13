#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Resets AVD-relevant Microsoft Defender for Cloud plans back to Free without downgrading pre-existing paid plans.
.DESCRIPTION
    Teardown helper to stop per-hour/per-transaction Defender charges after an
    enterprise lab run. Checks PreExistingTiers so plans that were already
    Standard prior to the lab are preserved unless -ForceDowngradeAll is passed.
    Requires az CLI and honors -WhatIf.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [hashtable]$PreExistingTiers = @{},

    [switch]$ForceDowngradeAll,

    [scriptblock]$ReadLiveTier
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $ForceDowngradeAll -and $PreExistingTiers.Count -eq 0) {
    throw 'Refusing to downgrade Defender plans without a deploy-time -PreExistingTiers snapshot or explicit -ForceDowngradeAll.'
}

$plans = @('VirtualMachines', 'KeyVaults', 'StorageAccounts')
foreach ($plan in $plans) {
    $hasSnapshot = $PreExistingTiers.ContainsKey($plan)
    $priorTier = if ($hasSnapshot) { [string]$PreExistingTiers[$plan] } else { '' }
    if (-not $ForceDowngradeAll) {
        if (-not $hasSnapshot) {
            throw "Refusing to modify Defender plan '$plan': plan is missing from deploy-time -PreExistingTiers snapshot."
        }
        if ($priorTier -eq 'Standard') {
            Write-Verbose "Skipping Defender plan '$plan' because it was already Standard prior to this run."
            continue
        }
        $liveTier = ''
        if ($null -ne $ReadLiveTier) {
            $liveTier = [string](& $ReadLiveTier $SubscriptionId $plan)
        }
        elseif (-not $WhatIfPreference) {
            $liveTier = (az security pricing show --subscription $SubscriptionId --name $plan --query pricingTier -o tsv 2>$null)
            if ($LASTEXITCODE -ne 0) {
                throw "Unable to read live pricingTier for Defender plan '$plan'; pass -ForceDowngradeAll to override."
            }
        }
        if ($liveTier -eq 'Standard' -and $priorTier -ne 'Free') {
            Write-Verbose "Skipping Defender plan '$plan' because live tier is Standard and snapshot was not Free."
            continue
        }
    }
    if ($PSCmdlet.ShouldProcess("subscription/<redacted>/pricings/$plan", 'Set pricingTier to Free')) {
        az security pricing create --subscription $SubscriptionId --name $plan --tier Free | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to reset Defender plan '$plan' to Free."
        }
    }
}
