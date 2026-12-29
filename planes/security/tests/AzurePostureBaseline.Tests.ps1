# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'avd-security Azure posture baseline (AZURE-01..06)' {
    BeforeAll {
        $script:PlaneRoot = Split-Path -Parent $PSScriptRoot
        $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $script:PlaneRoot)
        $script:SchemaPath = Join-Path $script:PlaneRoot 'contracts/azure-posture-baseline.schema.json'
        $script:BaselinePath = Join-Path $script:PlaneRoot 'baselines/azure-posture-baseline.json'
    }

    It 'ships schema and baseline JSON files and validates baseline against Draft 2020-12 schema' {
        Test-Path -LiteralPath $script:SchemaPath | Should -BeTrue
        Test-Path -LiteralPath $script:BaselinePath | Should -BeTrue

        $schemaRaw = Get-Content -LiteralPath $script:SchemaPath -Raw -Encoding UTF8
        $baselineRaw = Get-Content -LiteralPath $script:BaselinePath -Raw -Encoding UTF8
        $schemaDoc = $schemaRaw | ConvertFrom-Json -Depth 20
        $schemaDoc.'$schema' | Should -Be 'https://json-schema.org/draft/2020-12/schema'

        Test-Json -Json $baselineRaw -SchemaFile $script:SchemaPath | Should -BeTrue
    }

    It 'covers AZURE-01..06, enforces 100% DriftAuditOnly, and pins required Microsoft GUIDs' {
        $baseline = Get-Content -LiteralPath $script:BaselinePath -Raw -Encoding UTF8 | ConvertFrom-Json -Depth 20
        $baseline.schema | Should -Be 'avd-ops-azure-posture-baseline/v1'
        $baseline.mode | Should -Be 'DriftAuditOnly'

        $ids = @($baseline.controls | ForEach-Object { $_.controlId })
        $ids | Should -Be @('AZURE-01', 'AZURE-02', 'AZURE-03', 'AZURE-04', 'AZURE-05', 'AZURE-06')

        foreach ($c in $baseline.controls) {
            $c.tier | Should -Be 'DriftAuditOnly'
            $c.domain | Should -Be 'azure'
            foreach ($ep in $c.endpoints) {
                if ($ep.method -eq 'POST') {
                    $ep.readOnlyAllowListedPost | Should -BeTrue
                    $ep.path | Should -Match 'policyStates/latest/summarize$'
                }
            }
        }

        $baseline.pinnedIds.mcsbInitiativeId | Should -Be '1f3afdf9-d0c9-4c3d-847f-89da613e70a8'
        $baseline.pinnedIds.fedRampHighInitiativeId | Should -Be 'd5264498-16f4-418a-b659-fa7ef418175f'
        $baseline.pinnedIds.nist80053Rev5InitiativeId | Should -Be '179d1daa-458f-4e47-8086-2a68d0d6c38f'
        $baseline.pinnedIds.ownerRoleDefinitionId | Should -Be '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
        $baseline.pinnedIds.userAccessAdminRoleDefinitionId | Should -Be '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9'
    }

    It 'does not conflict with Invoke-AvdSecurityAudit.ps1 (C34) or check_skill_safety.py' {
        $auditScript = Join-Path $script:PlaneRoot 'scripts/Invoke-AvdSecurityAudit.ps1'
        Test-Path -LiteralPath $auditScript | Should -BeTrue
        $c34Schema = Join-Path $script:PlaneRoot 'contracts/avd-security-posture.schema.json'
        Test-Path -LiteralPath $c34Schema | Should -BeTrue
        ($c34Schema | Split-Path -Leaf) | Should -Not -Be ($script:SchemaPath | Split-Path -Leaf)

        $skillGuard = Join-Path $script:RepoRoot 'scripts/ci/check_skill_safety.py'
        Test-Path -LiteralPath $skillGuard | Should -BeTrue
        $pyCmd = Get-Command 'py' -ErrorAction SilentlyContinue
        if ($pyCmd) {
            $out = & $pyCmd.Source -3 $skillGuard 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
        }
        else {
            $py3 = Get-Command 'python3' -ErrorAction SilentlyContinue
            $py3 | Should -Not -BeNullOrEmpty
            $out = & $py3.Source $skillGuard 2>&1
            $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
        }
    }
}
