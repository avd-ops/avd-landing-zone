#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Break-glass IncidentLocks archival from active to history (dead_letter) without Shared Keys.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-z0-9]{3,24}$')]
    [string]$HubStorageAccount,

    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-f]{64}$')]
    [string]$DedupKey,

    [string]$Reason = 'operator_dead_letter',

    [switch]$WriteResolvedTombstone,

    [scriptblock]$ExecuteTableOp
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$runner = if ($null -ne $ExecuteTableOp) {
    $ExecuteTableOp
}
else {
    {
        param($OpName, $Account, $RowKey, $ReasonText, $TombstoneFlag)
        Write-Verbose "Executing $OpName on $Account/$RowKey"
        if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
            throw 'Azure CLI (az) is required for live Table Storage recovery.'
        }
        $nowEpoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $row = az storage entity show --account-name $Account --table-name IncidentLocks --partition-key active --row-key $RowKey --auth-mode login --output json | ConvertFrom-Json
        if (-not $row) {
            throw "No active IncidentLocks row found for dedupKey '$RowKey'."
        }
        $histKey = "${RowKey}_$($row.instanceId)"
        az storage entity insert --account-name $Account --table-name IncidentLocks --auth-mode login --entity PartitionKey=history RowKey=$histKey instanceId=$($row.instanceId) reason=$ReasonText resolvedAtUtc=$nowEpoch | Out-Null
        if ($TombstoneFlag) {
            $exp = $nowEpoch + 86400
            az storage entity insert --account-name $Account --table-name ResolvedTombstones --auth-mode login --if-exists replace --entity PartitionKey=tombstone RowKey=$RowKey resolvedAtEpoch=$nowEpoch expiresAtUtc=$exp | Out-Null
        }
        az storage entity delete --account-name $Account --table-name IncidentLocks --partition-key active --row-key $RowKey --auth-mode login | Out-Null
        return $histKey
    }
}

if ($PSCmdlet.ShouldProcess("IncidentLocks/$DedupKey", "Archive stuck active lock ($Reason)")) {
    $archivedKey = & $runner 'ArchiveLock' $HubStorageAccount $DedupKey $Reason ([bool]$WriteResolvedTombstone)
    [pscustomobject]@{
        dedupKey   = $DedupKey
        historyKey = $archivedKey
        reason     = $Reason
        status     = 'archived'
    }
}
