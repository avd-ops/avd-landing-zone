# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Layer 4 hard stop for detached ACI container groups.

.DESCRIPTION
  Runs inside the guard Automation account (aa-avdlz-guard) in the dedicated guard/plumbing
  subscription. Stops only the armed rg-avdlz-runner-<batch>-<group> container group when T_stop
  arrives; never deletes the container group so stdout backup remains available for collect.

  No modules: ARM REST with tokens from the managed identity endpoint (or Get-AzAccessToken).
  Written for Windows PowerShell 5.1, the Automation sandbox default.

.PARAMETER SubscriptionId
  Target Azure subscription ID hosting the ephemeral detached runner container group.

.PARAMETER ResourceGroupName
  Ephemeral runner resource group name (`rg-avdlz-runner-b...-G...`).

.PARAMETER ContainerGroupName
  ACI container group name (`aci-avdlz-runner-b...-G...`) to stop at `T_stop`.

.PARAMETER MaxRetries
  Maximum ARM REST retry attempts when stopping the container group.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)][string] $SubscriptionId,
  [Parameter(Mandatory)][ValidatePattern('^rg-avdlz-runner-b[0-9]{8}-(?:[0-9]{4}|[a-z0-9]{2,8})-G[0-9]+$')][string] $ResourceGroupName,
  [Parameter(Mandatory)][ValidatePattern('^aci-avdlz-runner-b[0-9]{8}-(?:[0-9]{4}|[a-z0-9]{2,8})-G[0-9]+$')][string] $ContainerGroupName,
  [int] $MaxRetries = 5
)

$ErrorActionPreference = 'Stop'
$apiAci = '2023-05-01'

function Get-Token {
  param([Parameter(Mandatory)][string] $Resource)
  if ($env:IDENTITY_ENDPOINT -and $env:IDENTITY_HEADER) {
    $h = @{ 'X-IDENTITY-HEADER' = $env:IDENTITY_HEADER; Metadata = 'True' }
    return (Invoke-RestMethod -Uri ($env:IDENTITY_ENDPOINT + '?resource=' + $Resource) -Method Get -Headers $h).access_token
  }
  $t = Get-AzAccessToken -ResourceUrl $Resource -ErrorAction Stop
  if ($t.Token -is [System.Security.SecureString]) { return [System.Net.NetworkCredential]::new('', $t.Token).Password }
  return $t.Token
}

function Get-ErrorText {
  param($ErrorRecord)
  $status = ''; $body = ''
  $resp = $ErrorRecord.Exception.Response
  if ($resp) {
    try { $status = [int]$resp.StatusCode } catch { $status = '' }
    try { $stream = $resp.GetResponseStream(); if ($stream) { $body = (New-Object System.IO.StreamReader($stream)).ReadToEnd() } } catch { $body = '' }
  }
  if (-not $body -and $ErrorRecord.ErrorDetails) { $body = $ErrorRecord.ErrorDetails.Message }
  ("HTTP {0} {1} {2}" -f $status, $body, $ErrorRecord.Exception.Message).Trim()
}

function Get-StatusCode {
  param($ErrorRecord)
  $resp = $ErrorRecord.Exception.Response
  if ($resp) { try { return [int]$resp.StatusCode } catch { $null = $_ } }
  if ("$($ErrorRecord.Exception.Message)" -match '\b(4\d\d|5\d\d)\b') { return [int]$Matches[1] }
  return 0
}

function Invoke-Arm {
  param([string] $Method = 'GET', [Parameter(Mandatory)][string] $Path)
  $p = @{ Uri = "https://management.azure.com$Path"; Method = $Method; Headers = @{ Authorization = "Bearer $script:ArmToken" }; ContentType = 'application/json' }
  Invoke-RestMethod @p
}

$script:ArmToken = Get-Token -Resource 'https://management.azure.com/'
$cgPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.ContainerInstance/containerGroups/$ContainerGroupName`?api-version=$apiAci"

$cg = $null
try {
  $cg = Invoke-Arm -Method GET -Path $cgPath
}
catch {
  if ((Get-StatusCode $_) -eq 404) {
    Write-Output "Container group $ResourceGroupName/$ContainerGroupName already gone; nothing to stop."
    return
  }
  throw "GET $cgPath failed: $(Get-ErrorText $_)"
}

$state = ''
if ($cg.properties -and $cg.properties.instanceView -and $cg.properties.instanceView.state) {
  $state = "$($cg.properties.instanceView.state)"
}
elseif ($cg.properties -and $cg.properties.provisioningState) {
  $state = "$($cg.properties.provisioningState)"
}
if ($state -in 'Stopped', 'Succeeded', 'Terminated') {
  Write-Output "Container group $ResourceGroupName/$ContainerGroupName already in terminal state '$state'; nothing to stop."
  return
}

if (-not $PSCmdlet.ShouldProcess("$ResourceGroupName/$ContainerGroupName", 'Stop container group')) {
  return
}

$stopPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.ContainerInstance/containerGroups/$ContainerGroupName/stop?api-version=$apiAci"
for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
  try {
    $null = Invoke-Arm -Method POST -Path $stopPath
    Write-Output "Stopped $ResourceGroupName/$ContainerGroupName (was '$state', attempt $attempt)."
    return
  }
  catch {
    $code = Get-StatusCode $_
    $errText = Get-ErrorText $_
    if ($code -eq 404) {
      Write-Output "Container group $ResourceGroupName/$ContainerGroupName disappeared before stop."
      return
    }
    if (($code -in 409, 429, 500, 502, 503, 504 -or $errText -match 'ContainerGroupTransitioning') -and $attempt -lt $MaxRetries) {
      Write-Output "Stop attempt $attempt returned $code ($errText); retrying in 20s ..."
      Start-Sleep -Seconds 20
      continue
    }
    throw "Stop $ResourceGroupName/$ContainerGroupName failed after $attempt attempt(s): $errText"
  }
}
