#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
  Turns an approved C29 wave plan (avd-wave-plan/v1) and its matching C14 target-state manifest
  into owner-gated preflight and deploy.sh commands for one wave. Changes nothing in Azure.

.DESCRIPTION
  Validates the wave plan (contracts/schemas/wave-plan.schema.json), its owner approval
  (contracts/schemas/wave-approval.schema.json), the target-state manifest
  (contracts/schemas/target-state.schema.json), and the target-state approval
  (contracts/schemas/target-approval.schema.json). Refuses missing or mismatched SHA-256
  approvals, bare 'go' approval strings, maxRetries outside 0..2, unapproved wave IDs,
  non-ready wave statuses, non-canary waves before canary verification (unless -AllowNonCanary),
  and any C14 landing-zone capability refusal.

  Exit code 0 with a command block, 1 when refused or schema-invalid, 2 when input files are missing.

.EXAMPLE
  ./scripts/ops/ConvertFrom-AvdWavePlan.ps1 -Path ~/engagement/wave-plan.json -ManifestPath ~/engagement/manifest.json -ParameterFile parameters/prod.bicepparam
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)] [string] $Path,
  [string] $WaveApprovalPath,
  [Parameter(Mandatory)] [string] $ManifestPath,
  [string] $ManifestApprovalPath,
  [ValidatePattern('^wave-[0-9]{2,3}$')] [string] $WaveId,
  [switch] $AllowNonCanary,
  [string] $ParameterFile = 'parameters/prod.bicepparam',
  [string] $UsersGroup = 'AVD Users',
  [string] $AdminsGroup = 'AVD Admins',
  [string] $AlertEmail
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Import-Module (Join-Path $PSScriptRoot 'AvdWavePlan.psm1') -Force
$contracts = Join-Path $repoRoot 'contracts'

function Read-ValidJson {
  param([string] $File, [string] $Schema, [string] $What)
  if (-not (Test-Path -LiteralPath $File)) { return $null }
  $text = Get-Content -LiteralPath $File -Raw
  $errs = $null
  if (-not (Test-Json -Json $text -SchemaFile (Join-Path $contracts "schemas/$Schema") -ErrorAction SilentlyContinue -ErrorVariable errs)) {
    Write-Host "RESULT FAIL the $What does not match $Schema`: $((@($errs) | ForEach-Object { $_.Exception.Message } | Select-Object -First 2) -join ' | ')"
    exit 1
  }
  $text | ConvertFrom-Json
}

if (-not (Test-Path -LiteralPath $Path)) { Write-Host "RESULT ERROR no wave plan at $Path"; exit 2 }
if (-not (Test-Path -LiteralPath $ManifestPath)) { Write-Host "RESULT ERROR no manifest at $ManifestPath"; exit 2 }
$paramPath = if ([IO.Path]::IsPathRooted($ParameterFile)) { $ParameterFile } else { Join-Path $repoRoot $ParameterFile }
if (-not (Test-Path -LiteralPath $paramPath)) { Write-Host "RESULT ERROR no parameter file at $ParameterFile"; exit 2 }

if (-not $WaveApprovalPath) { $WaveApprovalPath = [regex]::Replace($Path, '\.json$', '') + '.approval.json' }
if (-not $ManifestApprovalPath) { $ManifestApprovalPath = [regex]::Replace($ManifestPath, '\.json$', '') + '.approval.json' }

$wavePlan = Read-ValidJson -File $Path -Schema 'wave-plan.schema.json' -What 'wave plan'
$waveApproval = Read-ValidJson -File $WaveApprovalPath -Schema 'wave-approval.schema.json' -What 'wave approval'
$manifest = Read-ValidJson -File $ManifestPath -Schema 'target-state.schema.json' -What 'manifest'
$manifestApproval = Read-ValidJson -File $ManifestApprovalPath -Schema 'target-approval.schema.json' -What 'manifest approval'

$wavePlanSha = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
$manifestSha = (Get-FileHash -LiteralPath $ManifestPath -Algorithm SHA256).Hash
$capabilities = Get-Content -LiteralPath (Join-Path $contracts 'target-state-capabilities.json') -Raw | ConvertFrom-Json

$planParams = @{
  WavePlan          = $wavePlan
  WavePlanSha256    = $wavePlanSha
  WaveApproval      = $waveApproval
  Manifest          = $manifest
  ManifestSha256    = $manifestSha
  ManifestApproval  = $manifestApproval
  Capabilities      = $capabilities
  ParameterFileText = (Get-Content -LiteralPath $paramPath -Raw)
  ParameterFile     = $ParameterFile
  AllowNonCanary    = $AllowNonCanary
  UsersGroup        = $UsersGroup
  AdminsGroup       = $AdminsGroup
  AlertEmail        = $AlertEmail
}
if ($WaveId) { $planParams['WaveId'] = $WaveId }
$plan = Get-AvdWaveDeploymentPlan @planParams

if ($plan.Refusals.Count) {
  foreach ($r in $plan.Refusals) { Write-Host "  REFUSED  $r" }
  Write-Host "RESULT FAIL $($plan.Refusals.Count) reason(s) this landing zone will not deploy the wave plan"
  exit 1
}
foreach ($s in $plan.SetByHand) { Write-Host "  BY HAND  $s" }
Write-Host ''
Write-Host $plan.Block
Write-Host ''
Write-Host "RESULT PASS $($plan.Wave) ($($plan.Ring)) -> $($plan.Pool): $($plan.Values.SessionHostCount) x $($plan.Values.SessionHostVmSize), $($plan.Values.MaxSessionLimit) sessions per host, $($plan.Values.ProfileQuotaGiB) GiB profile share, $($plan.Values.Location)"
