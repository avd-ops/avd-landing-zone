// The repo is split by who it is for (README, "Repo layout"): what a person needs to deploy and run
// at the top level, the static site in site/, and how the project is built in build/.
// Release and tag archives carry only the first (.gitattributes export-ignore, releases/README.md).
// Run: node --test "build/tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' });

test('a release archive holds what a user needs, and not the website or the build', () => {
  const tar = execFileSync('git', ['archive', '--format=tar', 'HEAD'], { cwd: root, maxBuffer: 256 * 1024 * 1024 });
  const files = execFileSync('tar', ['-t'], { input: tar, maxBuffer: 64 * 1024 * 1024 }).toString().split(/\r?\n/).filter(Boolean);
  for (const f of ['README.md', 'LICENSE', 'bicepconfig.json', 'scripts/deploy/deploy.sh',
    'scripts/deploy/Invoke-AvdControlPlanes.ps1', 'scripts/ops/Test-AvdLandingZoneReadiness.ps1',
    'scripts/ops/redact.mjs', 'scripts/ops/redact-core.cjs',
    'contracts/PINS.json', 'contracts/control-planes.json', 'docs/deploy.md', 'releases/README.md']) {
    assert.ok(files.includes(f), `${f} is missing from the release archive`);
  }
  for (const f of files) assert.doesNotMatch(f, /^(build|site|\.github|\.claude|\.githooks)\//, `${f} is in the release archive`);
});

test('the static site lives in site/ and the Pages workflow publishes it', () => {
  assert.ok(existsSync(root + 'site/portal/index.html'));
  assert.ok(existsSync(root + 'site/region-latency/index.html'));
  assert.match(readFileSync(root + '.github/workflows/pages.yml', 'utf8'), /upload-pages-artifact@[0-9a-f]{40} # v\d+\.\d+\.\d+\s+with:\s+path: site\b/);
});

test('nothing a user runs reads from a folder the release archive leaves out', () => {
  const tar = execFileSync('git', ['archive', '--format=tar', 'HEAD'], { cwd: root, maxBuffer: 256 * 1024 * 1024 });
  const archived = execFileSync('tar', ['-t'], { input: tar, maxBuffer: 64 * 1024 * 1024 }).toString().split(/\r?\n/).filter(Boolean);
  const files = git('ls-files', 'bicep', 'parameters', 'scripts').split('\n').filter(Boolean);
  for (const f of files) {
    const src = readFileSync(root + f, 'utf8');
    assert.doesNotMatch(src, /load(?:Text|Json|Yaml)Content\(\s*'[^']*(?:\.\.\/)+(?:build|site)\//, f);
    for (const m of src.matchAll(/\$PSScriptRoot\s+['"]\.\.\/\.\.\/([^'"$]+)['"]/g)) {
      const target = m[1].replace(/\/+$/, '');
      assert.ok(archived.some((a) => a === target || a.startsWith(target + '/')), `${f} reads ${target}, which the release archive leaves out`);
    }
  }
});
