#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
  Reads an avd-wave-plan/v1 manifest (avd-assess contract C29), verifies its owner-signed
  avd-wave-approval/v1 file, enforces canary-first and wave status gates, and delegates
  host-pool rendering to Get-AvdTargetStatePlan (contract C14). Pure offline functions:
  no Azure calls are made.
#>

Import-Module (Join-Path $PSScriptRoot 'AvdTargetState.psm1') -ErrorAction Stop

function Get-AvdWaveDeploymentPlan {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)] $WavePlan,
    [Parameter(Mandatory)] [string] $WavePlanSha256,
    [AllowNull()] $WaveApproval,
    [Parameter(Mandatory)] $Manifest,
    [Parameter(Mandatory)] [string] $ManifestSha256,
    [AllowNull()] $ManifestApproval,
    [Parameter(Mandatory)] $Capabilities,
    [Parameter(Mandatory)] [AllowEmptyString()] [string] $ParameterFileText,
    [Parameter(Mandatory)] [string] $ParameterFile,
    [ValidatePattern('^wave-[0-9]{2,3}$')] [string] $WaveId,
    [switch] $AllowNonCanary,
    [string] $UsersGroup = 'AVD Users',
    [string] $AdminsGroup = 'AVD Admins',
    [string] $AlertEmail
  )

  $refusals = [System.Collections.Generic.List[string]]::new()
  $batchPattern = '^go batch [a-z0-9][a-z0-9-]{2,63} \$[0-9]+(\.[0-9]{2})?$'

  if (-not $WaveApproval) {
    $refusals.Add('No wave approval file. Provide an avd-wave-approval/v1 file next to the wave plan.')
  }
  else {
    if ($WaveApproval.wavePlanSha256 -ne $WavePlanSha256.ToLowerInvariant()) {
      $refusals.Add('The wave approval is for another version of this wave plan (SHA-256 differs). Changed after approval? It needs a new approval.')
    }
    if ([string]$WaveApproval.batchApproval -notmatch $batchPattern) {
      $refusals.Add("Invalid batchApproval '$($WaveApproval.batchApproval)'. Bare 'go' is refused; exact format is 'go batch <id> $<total>'.")
    }
    if ($null -eq $WaveApproval.maxRetries -or [int]$WaveApproval.maxRetries -lt 0 -or [int]$WaveApproval.maxRetries -gt 2) {
      $refusals.Add("maxRetries must be between 0 and 2 (got '$($WaveApproval.maxRetries)').")
    }
  }

  if ($WavePlan.manifestSha256 -ne $ManifestSha256.ToLowerInvariant()) {
    $refusals.Add('The wave plan manifestSha256 differs from the supplied target-state manifest bytes (SHA-256 mismatch).')
  }

  $waves = @($WavePlan.waves)
  $wave = $null
  if ($WaveId) {
    $wave = $waves | Where-Object { $_.id -eq $WaveId } | Select-Object -First 1
    if (-not $wave) {
      $refusals.Add("No wave '$WaveId' in the wave plan (available: $(@($waves.id) -join ', ')).")
    }
  }
  else {
    $canaryWave00 = $waves | Where-Object { $_.id -eq 'wave-00' } | Select-Object -First 1
    if ($canaryWave00) {
      $wave = $canaryWave00
    }
    elseif ($waves.Count -eq 1) {
      $wave = $waves[0]
    }
    else {
      $refusals.Add("The wave plan has $($waves.Count) waves and no wave-00. Pick one with -WaveId ($(@($waves.id) -join ', ')).")
    }
  }

  if (-not $wave) {
    return [pscustomobject]@{
      Refusals  = @($refusals)
      Wave      = $null
      Ring      = $null
      Pool      = $null
      Values    = $null
      SetByHand = @()
      Block     = ''
    }
  }

  if ($wave.ring -ne 'canary' -and -not $AllowNonCanary) {
    $openCanaries = @($waves | Where-Object { $_.ring -eq 'canary' -and $_.status -ne 'verified-closed' })
    if ($openCanaries.Count) {
      $refusals.Add("Canary wave ($(@($openCanaries.id) -join ', ')) must be verified-closed before bulk wave '$($wave.id)' (or pass -AllowNonCanary).")
    }
  }

  if ($WaveApproval -and ($wave.id -notin @($WaveApproval.waveIds))) {
    $refusals.Add("Wave '$($wave.id)' is not approved in wave approval waveIds ($(@($WaveApproval.waveIds) -join ', ')).")
  }

  if ($wave.status -notin @('planned', 'ready-to-cut-over')) {
    $refusals.Add("Wave '$($wave.id)' has status '$($wave.status)'; only 'planned' or 'ready-to-cut-over' waves can be rendered.")
  }

  $targetPlan = Get-AvdTargetStatePlan `
    -Manifest $Manifest `
    -ManifestSha256 $ManifestSha256 `
    -Approval $ManifestApproval `
    -Capabilities $Capabilities `
    -ParameterFileText $ParameterFileText `
    -ParameterFile $ParameterFile `
    -HostPool $wave.targetPoolId `
    -UsersGroup $UsersGroup `
    -AdminsGroup $AdminsGroup `
    -AlertEmail $AlertEmail

  foreach ($r in @($targetPlan.Refusals)) {
    $refusals.Add($r)
  }

  if ($refusals.Count) {
    return [pscustomobject]@{
      Refusals  = @($refusals)
      Wave      = $wave.id
      Ring      = $wave.ring
      Pool      = $targetPlan.Pool
      Values    = $targetPlan.Values
      SetByHand = @($targetPlan.SetByHand)
      Block     = ''
    }
  }

  $header = @(
    "# C29 Wave $($wave.id) ($($wave.ring)) -> stamp $($wave.stampId), targetPool $($wave.targetPoolId), profilePath $($wave.profilePath)"
    "# Users: $($wave.userCount), estimatedDeltaSyncHours: $($wave.estimatedDeltaSyncHours), maxRetries: $($WaveApproval.maxRetries), batchApproval: $($WaveApproval.batchApproval)"
  )
  $footer = @(
    "# Post-wave C30 feedback (run after wave verification):"
    "# python3 tools/compile_wave_plan.py --wave-outcome <c30-outcome.json>"
  )
  $block = ($header + @($targetPlan.Block) + $footer) -join "`n"

  [pscustomobject]@{
    Refusals  = @()
    Wave      = $wave.id
    Ring      = $wave.ring
    Pool      = $targetPlan.Pool
    Values    = $targetPlan.Values
    SetByHand = @($targetPlan.SetByHand)
    Block     = $block
  }
}

Export-ModuleMember -Function Get-AvdWaveDeploymentPlan
