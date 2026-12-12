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

    [switch]$ForceDowngradeAll
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$plans = @('VirtualMachines', 'KeyVaults', 'StorageAccounts')
foreach ($plan in $plans) {
    $priorTier = if ($PreExistingTiers.ContainsKey($plan)) { [string]$PreExistingTiers[$plan] } else { '' }
    if (-not $ForceDowngradeAll -and $priorTier -eq 'Standard') {
        Write-Verbose "Skipping Defender plan '$plan' because it was already Standard prior to this run."
        continue
    }
    if ($PSCmdlet.ShouldProcess("subscription/<redacted>/pricings/$plan", 'Set pricingTier to Free')) {
        az security pricing create --subscription $SubscriptionId --name $plan --tier Free | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to reset Defender plan '$plan' to Free."
        }
    }
}
