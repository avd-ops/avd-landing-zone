// These notices must stay where people meet the project: the license, the README,
// the static portal retirement notice, and the entry-point code.
// Run: node --test "build/tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const read = (f) => readFileSync(root + f, 'utf8');

test('LICENSE is MIT with the as-is, no-warranty clause', () => {
  const l = read('LICENSE');
  assert.match(l, /^MIT License/);
  assert.match(l, /PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND/);
});

test('README says community research project, use at your own risk, as is, not affiliated with the employer', () => {
  const r = read('README.md');
  const top = r.split('\n## ')[0];
  for (const re of [/Community research project/i, /Use at your own risk/i, /No warranty/i, /"as is", without warranty/i, /not affiliated with, endorsed by or supported by my employer/i, /research and learning/i, /forks are welcome/i]) {
    assert.match(top, re, `README intro is missing ${re}`);
  }
  assert.match(r, /## Contributing/);
  assert.match(r, /## License and disclaimer/);
});

test('the static portal retirement notice carries the lab-only disclaimer', () => {
  const h = read('site/portal/index.html');
  assert.match(h, /<footer class="disclaimer">[^<]*Community research project\. Use at your own risk\. No warranty\.[^<]*MIT License[^<]*employer or Microsoft\.<\/footer>/);
});

test('entry-point code carries the notice', () => {
  const files = ['scripts/deploy/deploy.sh', 'scripts/deploy/Invoke-AvdControlPlanes.ps1', 'scripts/ops/Test-AvdLandingZoneReadiness.ps1', 'scripts/ops/Deploy-AvdDemo.ps1',
    'scripts/ops/Remove-AvdDemo.ps1', 'scripts/ops/Get-AvdRunStatus.ps1', 'scripts/ops/redact.mjs', 'scripts/ops/redact-core.cjs', 'scripts/ops/Initialize-AvdRunStore.ps1', 'scripts/ops/Start-AvdRunRecorder.ps1', 'scripts/ops/Stop-AvdRunRecorder.ps1', 'scripts/ops/AvdRunRecorder.psm1', 'bicep/recorder/main.bicep', 'bicep/recorder/store.bicep', 'scripts/ops/AvdLandingZone.psm1', 'scripts/automation/Invoke-AvdPowerAction.ps1',
    'bicep/images/main.bicep', 'bicep/images/build.bicep', 'scripts/ops/Start-AvdImageBuild.ps1', 'scripts/ops/Connect-AvdLandingZone.ps1', 'scripts/ops/Initialize-AvdGraphApp.ps1', 'scripts/ops/ConvertFrom-AvdTargetState.ps1', 'scripts/ops/AvdTargetState.psm1', 'scripts/ops/ConvertFrom-AvdWavePlan.ps1', 'scripts/ops/AvdWavePlan.psm1', 'scripts/image/Invoke-Wdot.ps1', 'scripts/image/Test-GoldenImage.ps1', 'scripts/ops/Publish-AvdPortal.ps1', 'bicep/portal/main.bicep',
    'scripts/ops/AvdSpend.psm1', 'scripts/ops/AvdSandboxBatch.psm1', 'scripts/ops/Start-AvdSpendRun.ps1', 'scripts/ops/Stop-AvdSpendRun.ps1', 'scripts/ops/Set-AvdSpendBudget.ps1',
    'scripts/ops/New-AvdSandboxBatch.ps1', 'scripts/ops/Approve-AvdSandboxBatch.ps1', 'scripts/ops/Invoke-AvdSandboxBatch.ps1', 'scripts/ops/Get-AvdSandboxBatchStatus.ps1',
    'scripts/ops/Sync-AvdSandboxQueue.ps1', 'scripts/ops/Publish-AvdSandboxResult.ps1',
    'scripts/ops/Test-AvdSandboxHealth.ps1', 'scripts/ops/Move-AvdStandingRegion.ps1', 'scripts/ops/image-build-issue.cjs',
    'bicep/recorder/guard.bicep', 'bicep/recorder/guard-resources.bicep', 'bicep/recorder/runner-target.bicep',
    'scripts/automation/Invoke-AvdDetachedGuardStop.ps1', 'scripts/detached/entrypoint.sh',
    'scripts/ops/Test-AvdDetachedGate.ps1', 'scripts/ops/Start-AvdDetachedRun.ps1',
    'scripts/ops/Complete-AvdDetachedRun.ps1', 'scripts/ops/Clear-AvdDetachedHold.ps1',
    'scripts/security/Invoke-AvdTenantHardening.ps1', 'scripts/security/AvdTenantHardening.psm1',
    'scripts/ops/Test-AvdGraphSmoke.ps1'];
  for (const f of files) {
    const head = read(f).split('\n').slice(0, 5).join('\n');
    assert.match(head, /Personal project, not for production use\. Provided as is, without warranty of any kind \(MIT License, see LICENSE\)\. Not affiliated with the author's employer or with Microsoft\./, f);
  }
});
