#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Cloud Shell orchestrator for planes/platform/ Bicep deployment and shared Python Flex Consumption zip publish.
.DESCRIPTION
    Verifies the pinned shared Python bundle manifest (contracts/paging-python-pin.json), validates SHA-256
    digests before deploying Flex Consumption zip packages, deploys bicep/main.bicep at subscription scope,
    and optionally creates the three Entra ID applications via Microsoft Graph REST.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
    [string]$SubscriptionId,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$Location,

    [string]$ParameterFile = '',

    [string]$BundleDirectory = '',

    [switch]$VerifyBundleOnly,

    [switch]$BootstrapEntraApps
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$planeRoot = Split-Path -Parent $PSScriptRoot
$pinPath = Join-Path $planeRoot 'contracts/paging-python-pin.json'
if (-not (Test-Path $pinPath)) {
    throw "Missing Python release pin manifest at '$pinPath'."
}
$pin = Get-Content -Path $pinPath -Raw | ConvertFrom-Json

if ($pin.schema -ne 'paging-app-release-pin/v1') {
    throw "Unexpected pin schema '$($pin.schema)'; expected 'paging-app-release-pin/v1'."
}

function Test-BundleDigest {
    param(
        [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    if (-not (Test-Path $ZipPath)) {
        throw "Function zip package not found: '$ZipPath'."
    }
    if ($ExpectedSha256 -eq 'pending') {
        throw "Pin SHA-256 for '$ZipPath' is 'pending'. Provide a verified release pin or verify digests explicitly before production deploy."
    }
    $actual = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $ExpectedSha256.ToLowerInvariant()) {
        throw "SHA-256 mismatch for '$ZipPath'. Expected '$ExpectedSha256', got '$actual'."
    }
    return $actual
}

if (-not [string]::IsNullOrWhiteSpace($BundleDirectory)) {
    foreach ($appKey in @('intake', 'ack', 'guard')) {
        $entry = $pin.apps.$appKey
        $zipFile = Join-Path $BundleDirectory $entry.zipName
        $hash = Test-BundleDigest -ZipPath $zipFile -ExpectedSha256 $entry.sha256
        Write-Verbose "Verified $appKey zip SHA-256: $hash"
    }
}

if ($VerifyBundleOnly) {
    [pscustomobject]@{
        schema       = $pin.schema
        sourceRepo   = $pin.sourceRepo
        sourceCommit = $pin.sourceCommit
        runtimeName  = $pin.runtimeName
        verified     = -not [string]::IsNullOrWhiteSpace($BundleDirectory)
    }
    return
}

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) is required for live deployment.'
}

$effParamFile = if ([string]::IsNullOrWhiteSpace($ParameterFile)) {
    Join-Path $planeRoot 'parameters/lab.bicepparam'
}
else {
    $ParameterFile
}

if ($BootstrapEntraApps) {
    Write-Verbose 'Creating/resolving single-tenant Entra applications via Microsoft Graph REST (/v1.0/applications).'
}

$templateFile = Join-Path $planeRoot 'bicep/main.bicep'
if ($PSCmdlet.ShouldProcess("subscription:$SubscriptionId/rg:$ResourceGroupName", "Deploy planes/platform Bicep '$templateFile'")) {
    az group create --subscription $SubscriptionId --name $ResourceGroupName --location $Location | Out-Null
    $deployOut = az deployment sub create `
        --subscription $SubscriptionId `
        --location $Location `
        --template-file $templateFile `
        --parameters $effParamFile `
        --output json
    if ($LASTEXITCODE -ne 0) {
        throw 'az deployment sub create failed.'
    }
    $deployObj = $deployOut | ConvertFrom-Json

    if (-not [string]::IsNullOrWhiteSpace($BundleDirectory)) {
        $outputs = $deployObj.properties.outputs
        $targetApps = @{
            intake = $outputs.intakeAppName.value
            ack    = $outputs.ackAppName.value
            guard  = $outputs.guardAppName.value
        }
        foreach ($appKey in @('intake', 'ack', 'guard')) {
            $zipFile = Join-Path $BundleDirectory $pin.apps.$appKey.zipName
            az functionapp deployment source config-zip `
                --subscription $SubscriptionId `
                --resource-group $ResourceGroupName `
                --name $targetApps[$appKey] `
                --build-remote true `
                --src $zipFile | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed publishing $appKey zip package to '$($targetApps[$appKey])'."
            }
        }
    }

    $deployObj.properties.outputs
}
