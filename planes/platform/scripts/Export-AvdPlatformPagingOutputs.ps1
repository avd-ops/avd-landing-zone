#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Emits a redacted avd-platform-paging-outputs/v1 manifest from deployment outputs.
#>
[CmdletBinding()]
param(
    [ValidateSet('commercial', 'usgov')]
    [string]$CloudProfile = 'commercial',

    [ValidatePattern('^[a-z0-9-]{2,12}$')]
    [string]$NamePrefix = 'avd',

    [ValidateSet('LRS', 'RAGRS')]
    [string]$StorageReplicationType = 'LRS',

    [object]$AlwaysReadyEnabled = $false,

    [object]$StagingTelemetryEnabled = $false,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$IntakeAppName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$AckAppName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$GuardAppName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$HubStorageName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$AckStorageName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OpsStorageName,

    [string]$KeyVaultName = '',

    [string[]]$ActionGroupNames = @(),

    [string]$PythonBundlePin = 'avd-ops/avd-hcl@746bfd3',

    [string]$OutputPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function ConvertTo-StrictBool {
    param([object]$Value, [string]$FieldName)
    switch ($Value) {
        { $_ -is [bool] } { return $_ }
        'true' { return $true }
        'false' { return $false }
        default { throw "$FieldName must be boolean or 'true'/'false', got '$Value'." }
    }
}

$guidPattern = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
$cleanActionGroups = @(
    foreach ($ag in $ActionGroupNames) {
        if (-not [string]::IsNullOrWhiteSpace($ag)) {
            (($ag -split '/')[-1]) -replace $guidPattern, '<redacted-guid>'
        }
    }
)

$manifest = [ordered]@{
    schema                  = 'avd-platform-paging-outputs/v1'
    generatedAt             = (Get-Date).ToUniversalTime().ToString('o')
    cloudProfile            = $CloudProfile
    namePrefix              = $NamePrefix
    storageReplicationType  = $StorageReplicationType
    alwaysReadyEnabled      = ConvertTo-StrictBool -Value $AlwaysReadyEnabled -FieldName 'AlwaysReadyEnabled'
    stagingTelemetryEnabled = ConvertTo-StrictBool -Value $StagingTelemetryEnabled -FieldName 'StagingTelemetryEnabled'
    appNames                = [ordered]@{
        intake = $IntakeAppName -replace $guidPattern, '<redacted-guid>'
        ack    = $AckAppName -replace $guidPattern, '<redacted-guid>'
        guard  = $GuardAppName -replace $guidPattern, '<redacted-guid>'
    }
    storageAccountNames     = [ordered]@{
        hub = $HubStorageName -replace $guidPattern, '<redacted-guid>'
        ack = $AckStorageName -replace $guidPattern, '<redacted-guid>'
        ops = $OpsStorageName -replace $guidPattern, '<redacted-guid>'
    }
    actionGroupNames        = $cleanActionGroups
    pythonBundlePin         = $PythonBundlePin -replace $guidPattern, '<redacted-guid>'
}

if (-not [string]::IsNullOrWhiteSpace($KeyVaultName)) {
    $manifest.keyVaultName = $KeyVaultName -replace $guidPattern, '<redacted-guid>'
}

if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
    $dir = Split-Path -Parent $OutputPath
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -Path $OutputPath -Encoding utf8NoBOM
}

$manifest
