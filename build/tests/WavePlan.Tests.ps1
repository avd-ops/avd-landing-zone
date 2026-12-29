#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for the C29 wave-plan reader (scripts/ops/AvdWavePlan.psm1 and
# ConvertFrom-AvdWavePlan.ps1), against the vendored avd-assess wave-plan schema and
# landing-zone-owned wave-approval schema.
# Run: Invoke-Pester ./build/tests/WavePlan.Tests.ps1

BeforeAll {
  $script:root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
  Import-Module (Join-Path $script:root 'scripts/ops/AvdWavePlan.psm1') -Force
  $script:contracts = Join-Path $script:root 'contracts'
  $script:wavePlanFile = Join-Path $script:contracts 'examples/wave-plan.example.json'
  $script:waveApprovalFile = Join-Path $script:contracts 'examples/wave-approval.example.json'
  $script:manifestFile = Join-Path $script:contracts 'examples/target-state.example.json'
  $script:manifestApprovalFile = Join-Path $script:contracts 'examples/target-approval.example.json'
  $script:cap = Get-Content (Join-Path $script:contracts 'target-state-capabilities.json') -Raw | ConvertFrom-Json
  $script:prodText = Get-Content (Join-Path $script:root 'build/tests/fixtures/prod-legacy.bicepparam.txt') -Raw

  function Get-TestWavePlan {
    param(
      [scriptblock] $WavePlan = {},
      [scriptblock] $WaveApproval = {},
      [scriptblock] $Manifest = {},
      [scriptblock] $ManifestApproval = {},
      [hashtable] $Extra = @{}
    )
    $wp = Get-Content $script:wavePlanFile -Raw | ConvertFrom-Json
    $wa = Get-Content $script:waveApprovalFile -Raw | ConvertFrom-Json
    $m = Get-Content $script:manifestFile -Raw | ConvertFrom-Json
    $ma = Get-Content $script:manifestApprovalFile -Raw | ConvertFrom-Json
    & $WavePlan $wp
    & $WaveApproval $wa
    & $Manifest $m
    & $ManifestApproval $ma
    $wpSha = if ($Extra.ContainsKey('WavePlanSha')) { $Extra.WavePlanSha } else { (Get-FileHash -LiteralPath $script:wavePlanFile -Algorithm SHA256).Hash.ToLowerInvariant() }
    $mSha = if ($Extra.ContainsKey('ManifestSha')) { $Extra.ManifestSha } else { (Get-FileHash -LiteralPath $script:manifestFile -Algorithm SHA256).Hash.ToLowerInvariant() }
    $params = @{
      WavePlan          = $wp
      WavePlanSha256    = $wpSha
      WaveApproval      = if ($Extra.ContainsKey('NullWaveApproval') -and $Extra.NullWaveApproval) { $null } else { $wa }
      Manifest          = $m
      ManifestSha256    = $mSha
      ManifestApproval  = $ma
      Capabilities      = $script:cap
      ParameterFileText = $script:prodText
      ParameterFile     = 'parameters/prod.bicepparam'
    }
    foreach ($k in $Extra.Keys) {
      if ($k -notin @('WavePlanSha', 'ManifestSha', 'NullWaveApproval')) {
        $params[$k] = $Extra[$k]
      }
    }
    Get-AvdWaveDeploymentPlan @params
  }
}

Describe 'Wave-plan example fixtures' {
  It 'validate against their schemas and bind exact SHA-256 digests' {
    Test-Json -Path $script:wavePlanFile -SchemaFile (Join-Path $script:contracts 'schemas/wave-plan.schema.json') | Should -BeTrue
    Test-Json -Path $script:waveApprovalFile -SchemaFile (Join-Path $script:contracts 'schemas/wave-approval.schema.json') | Should -BeTrue
    $wp = Get-Content $script:wavePlanFile -Raw | ConvertFrom-Json
    $wa = Get-Content $script:waveApprovalFile -Raw | ConvertFrom-Json
    $wp.manifestSha256 | Should -Be (Get-FileHash -LiteralPath $script:manifestFile -Algorithm SHA256).Hash.ToLowerInvariant()
    $wa.wavePlanSha256 | Should -Be (Get-FileHash -LiteralPath $script:wavePlanFile -Algorithm SHA256).Hash.ToLowerInvariant()
  }
}

Describe 'Get-AvdWaveDeploymentPlan' {
  It 'renders the approved canary wave-00 with C29 metadata, C14 flags, and C30 feedback comment' {
    $p = Get-TestWavePlan -Extra @{ AlertEmail = 'ops@example.com' }
    $p.Refusals | Should -BeNullOrEmpty
    $p.Wave | Should -Be 'wave-00'
    $p.Ring | Should -Be 'canary'
    $p.Pool | Should -Be 'tp-01'
    $p.Block | Should -Match 'C29 Wave wave-00 \(canary\)'
    $p.Block | Should -Match 'go batch wave00-example \$2\.06'
    $p.Block | Should -Match '--hosts 8 --vm-size Standard_E8as_v5 --max-sessions 12 --profile-quota 1024 --auto-shutdown 20:00 --start-vm-on-connect true --what-if'
    $p.Block | Should -Match 'compile_wave_plan\.py --wave-outcome'
  }

  It 'refuses a wave plan with no wave approval file' {
    $p = Get-TestWavePlan -Extra @{ NullWaveApproval = $true }
    ($p.Refusals -join "`n") | Should -Match 'No wave approval file'
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses a wave plan changed after approval (SHA-256 mismatch)' {
    $p = Get-TestWavePlan -Extra @{ WavePlanSha = ('0' * 64) }
    ($p.Refusals -join "`n") | Should -Match 'SHA-256 differs'
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses bare go batch approval strings' {
    $p = Get-TestWavePlan -WaveApproval { param($a) $a.batchApproval = 'go' }
    ($p.Refusals -join "`n") | Should -Match "Bare 'go' is refused"
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses maxRetries outside 0..2' {
    $p = Get-TestWavePlan -WaveApproval { param($a) $a.maxRetries = 3 }
    ($p.Refusals -join "`n") | Should -Match 'maxRetries must be between 0 and 2'
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses when wave plan manifestSha256 differs from target-state manifest bytes' {
    $p = Get-TestWavePlan -Extra @{ ManifestSha = ('a' * 64) }
    ($p.Refusals -join "`n") | Should -Match 'manifestSha256 differs'
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses a wave not listed in approval waveIds' {
    $p = Get-TestWavePlan -WaveApproval { param($a) $a.waveIds = @('wave-01') }
    ($p.Refusals -join "`n") | Should -Match 'not approved in wave approval waveIds'
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses non-ready wave status <Status>' -ForEach @(
    @{ Status = 'waiting-stamp-readiness' }
    @{ Status = 'cut-over-pending-verify' }
    @{ Status = 'verified-closed' }
    @{ Status = 'rolled-back' }
  ) {
    $p = Get-TestWavePlan -WavePlan { param($w) $w.waves[0].status = $Status }
    ($p.Refusals -join "`n") | Should -Match "status '$Status'"
    $p.Block | Should -BeNullOrEmpty
  }

  It 'refuses a bulk wave before canary wave-00 is verified-closed, and allows it with -AllowNonCanary or after closure' {
    $addBulk = {
      param($w)
      $bulk = $w.waves[0] | ConvertTo-Json -Depth 10 | ConvertFrom-Json
      $bulk.id = 'wave-01'
      $bulk.ring = 'bulk'
      $bulk.status = 'ready-to-cut-over'
      $w.waves = @($w.waves[0], $bulk)
    }
    $approveBoth = { param($a) $a.waveIds = @('wave-00', 'wave-01') }

    $refused = Get-TestWavePlan -WavePlan $addBulk -WaveApproval $approveBoth -Extra @{ WaveId = 'wave-01' }
    ($refused.Refusals -join "`n") | Should -Match 'verified-closed before bulk wave'

    $override = Get-TestWavePlan -WavePlan $addBulk -WaveApproval $approveBoth -Extra @{ WaveId = 'wave-01'; AllowNonCanary = $true }
    $override.Refusals | Should -BeNullOrEmpty
    $override.Wave | Should -Be 'wave-01'

    $closeCanary = {
      param($w)
      & $addBulk $w
      $w.waves[0].status = 'verified-closed'
    }
    $afterClose = Get-TestWavePlan -WavePlan $closeCanary -WaveApproval $approveBoth -Extra @{ WaveId = 'wave-01' }
    $afterClose.Refusals | Should -BeNullOrEmpty
    $afterClose.Wave | Should -Be 'wave-01'
  }

  It 'propagates C14 target-state refusals (such as GPU VM sizes)' {
    $p = Get-TestWavePlan -Manifest { param($m) $m.hostPools[0].vmSize.value = 'Standard_NV36ads_A10_v5' }
    ($p.Refusals -join "`n") | Should -Match 'GPU sizes'
    $p.Block | Should -BeNullOrEmpty
  }
}

Describe 'ConvertFrom-AvdWavePlan.ps1' {
  It 'prints the command block and RESULT PASS for the approved example' {
    $out = & pwsh -NoProfile -File (Join-Path $script:root 'scripts/ops/ConvertFrom-AvdWavePlan.ps1') `
      -Path $script:wavePlanFile `
      -WaveApprovalPath $script:waveApprovalFile `
      -ManifestPath $script:manifestFile `
      -ManifestApprovalPath $script:manifestApprovalFile `
      -ParameterFile (Join-Path $script:root 'build/tests/fixtures/prod-legacy.bicepparam.txt') 2>&1
    $LASTEXITCODE | Should -Be 0
    ($out -join "`n") | Should -Match 'RESULT PASS wave-00 \(canary\) -> tp-01: 8 x Standard_E8as_v5'
  }

  It 'refuses with exit code 1 when the wave approval file is missing' {
    $out = & pwsh -NoProfile -File (Join-Path $script:root 'scripts/ops/ConvertFrom-AvdWavePlan.ps1') `
      -Path $script:wavePlanFile `
      -WaveApprovalPath (Join-Path $TestDrive 'missing-approval.json') `
      -ManifestPath $script:manifestFile `
      -ManifestApprovalPath $script:manifestApprovalFile `
      -ParameterFile (Join-Path $script:root 'build/tests/fixtures/prod-legacy.bicepparam.txt') 2>&1
    $LASTEXITCODE | Should -Be 1
    ($out -join "`n") | Should -Match 'REFUSED  No wave approval file'
  }

  It 'returns exit code 2 when the wave plan file does not exist' {
    & pwsh -NoProfile -File (Join-Path $script:root 'scripts/ops/ConvertFrom-AvdWavePlan.ps1') `
      -Path (Join-Path $TestDrive 'missing-wave.json') `
      -ManifestPath $script:manifestFile 2>&1 | Out-Null
    $LASTEXITCODE | Should -Be 2
  }
}
