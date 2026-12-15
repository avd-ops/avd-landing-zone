#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Post-breach operator circuit-breaker reset after budget-stop intervention.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
    [string]$SubscriptionId,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName,

    [Parameter(Mandatory)]
    [ValidatePattern('^[a-z0-9]{3,24}$')]
    [string]$OpsStorageAccount,

    [string[]]$HealthRuleIds = @(),

    [string[]]$AprIds = @(),

    [string]$IntakeAppName = '',

    [string]$AckAppName = '',

    [scriptblock]$ExecuteResetOp
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$runner = if ($null -ne $ExecuteResetOp) {
    $ExecuteResetOp
}
else {
    {
        param($StepName, $TargetId)
        if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
            throw "Azure CLI (az) is required for live reset ($StepName on '$TargetId')."
        }
        switch ($StepName) {
            'DisableApr' { az resource update --ids $TargetId --set properties.enabled=false --subscription $SubscriptionId | Out-Null }
            'EnableHealthRule' { az resource update --ids $TargetId --set properties.enabled=true --subscription $SubscriptionId | Out-Null }
            'StartApp' { az functionapp start --subscription $SubscriptionId --resource-group $ResourceGroupName --name $TargetId | Out-Null }
            'ClearBreaker' { az storage entity insert --account-name $TargetId --table-name CircuitBreakerState --auth-mode login --if-exists replace --entity PartitionKey=breaker RowKey=budget-stop status=open | Out-Null }
            default { throw "Unsupported circuit breaker reset step '$StepName'." }
        }
        if ($LASTEXITCODE -ne 0) {
            throw "az CLI failed during '$StepName' on '$TargetId'."
        }
    }
}

if ($PSCmdlet.ShouldProcess("$SubscriptionId/$ResourceGroupName/$OpsStorageAccount", 'Reset paging circuit breaker and re-enable routes')) {
    $stepsExecuted = [System.Collections.Generic.List[string]]::new()
    foreach ($apr in @($AprIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        & $runner 'DisableApr' $apr
        $stepsExecuted.Add("DisableApr:$apr")
    }
    foreach ($rule in @($HealthRuleIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        & $runner 'EnableHealthRule' $rule
        $stepsExecuted.Add("EnableHealthRule:$rule")
    }
    if (-not [string]::IsNullOrWhiteSpace($IntakeAppName)) {
        & $runner 'StartApp' $IntakeAppName
        $stepsExecuted.Add("StartApp:$IntakeAppName")
    }
    if (-not [string]::IsNullOrWhiteSpace($AckAppName)) {
        & $runner 'StartApp' $AckAppName
        $stepsExecuted.Add("StartApp:$AckAppName")
    }
    & $runner 'ClearBreaker' $OpsStorageAccount
    $stepsExecuted.Add("ClearBreaker:$OpsStorageAccount")

    [pscustomobject]@{
        status = 'reset'
        steps  = @($stepsExecuted)
    }
}
