// Tests for the shared redaction core (scripts/ops/redact-core.cjs): redaction and GitHub issue links.
// Run: node --test "build/tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const R = require('../../../scripts/ops/redact-core.cjs');
const root = fileURLToPath(new URL('../../../', import.meta.url));
const fixture = (name) => readFileSync(new URL(`./fixtures/${name}`, import.meta.url), 'utf8');
const fixtures = readdirSync(new URL('./fixtures/', import.meta.url)).filter((f) => f.endsWith('.txt'));

// Every private value in fixtures/pii-sample.txt. None may survive redaction.
const PRIVATE = [
  'jdoe', 'JDoe', 'jane.doe', 'fabrikam.com', 'fabrikamcorp', 'jane_gmail', 'Fabrikam Production', 'Fabrikam AVD Users', 'Fabrikam AVD Admins',
  '3f2a1b4c-1111-2222-3333-444455556666', '7d8e9f00-aaaa-bbbb-cccc-ddddeeeeffff', 'fabstdevq2w3e4r5', 'stfabdevq2w3e4r5', 'kvfabdevq2w3e4r5t6',
  '20.51.3.4', 'QWERTY123', 'Hunter2', 'swadeploy0a1b2c3d4e5f60718293a4b5c6d7e8f9', '9f8e7d6c5b4a39281706f5e4d3c2b1a0swa', 'Zm9vYmFy', 'AbCdEf123', 'eyJhbGci', 'abcDEF123', "'fab-dev'", '"namePrefix":"fab"'
];

test('redact: removes every private value in the sample', () => {
  const r = R.redact(fixture('pii-sample.txt'));
  for (const v of PRIVATE) assert.ok(!r.text.includes(v), `still contains ${v}`);
  assert.ok(r.total > 20);
});

test('redact: keeps what diagnosis needs', () => {
  const t = R.redact(fixture('pii-sample.txt')).text;
  for (const v of ['9cdead84-a844-4324-93f2-b2e6bb768d07', '10.100.2.9', 'privatelink.file.core.windows.net', 'parameters/dev.bicepparam', 'eastus2', 'https://microsoft.com/devicelogin', 'Test-AvdLandingZoneReadiness.ps1', 'https://deploy.avd-ops.dev/portal/'])
    assert.ok(t.includes(v), `lost ${v}`);
});

test('redact: the same value always gets the same placeholder', () => {
  const t = R.redact(fixture('pii-sample.txt')).text;
  const caller = /Caller (\S+) can deploy/.exec(t)[1];
  assert.match(caller, /^<email-\d+>$/);
  assert.match(t, new RegExp(`Azure: ${caller};`));
  const sub = /in '(<subscription-\d+>)' \(FIX mode\)/.exec(t)[1];
  assert.ok(t.includes(`"subscription":"${sub}"`));
});

test('redact: extra terms and settings', () => {
  const r = R.redact('Contact Acme Widgets at the Springfield office; prefix acm, group Acme AVD Users; acmex stays', {
    extraTerms: ['Springfield', 'acme widgets'], known: [{ kind: 'name', value: 'acm' }, { kind: 'name', value: 'Acme AVD Users' }, { kind: 'name', value: 'avdlz' }]
  });
  assert.equal(r.text, 'Contact <custom-1> at the <custom-2> office; prefix <name-2>, group <name-1>; acmex stays');
});

test('redact: the host rotation header hides the subscription name', () => {
  const t = R.redact("AVD host rotation - avdlz-dev in 'Fabrikam Production'\n  [Deploy] No generation a host registered yet.").text;
  assert.doesNotMatch(t, /Fabrikam Production/);
  assert.match(t, /^AVD host rotation - avdlz-dev in '<subscription-1>'/);
});

test('redact: running it again finds nothing new and keeps numbering', () => {
  const once = R.redact(fixture('pii-sample.txt')).text;
  const twice = R.redact(once);
  assert.equal(twice.text, once);
  assert.equal(twice.total, 0);
  assert.match(R.redact(once + '\nalso bob@fabrikam.org').text, /also <email-4>$/);
});

test('redact: the committed fixtures have nothing left to find except the placeholder tenant', () => {
  for (const f of fixtures.filter((x) => x !== 'pii-sample.txt')) {
    const r = R.redact(fixture(f));
    for (const k of Object.keys(r.counts)) assert.ok(['email', 'id', 'user', 'storage', 'vault', 'subscription'].includes(k), `${f}: found ${k}`);
  }
});

function walk(dir) {
  return readdirSync(dir).flatMap((n) => { const p = join(dir, n); return statSync(p).isDirectory() ? walk(p) : [p]; });
}
test('PUBLIC_IDS lists every GUID in bicep/, parameters/ and scripts/', () => {
  const found = new Set();
  for (const f of ['bicep', 'parameters', 'scripts'].flatMap((d) => walk(join(root, d))))
    for (const m of readFileSync(f, 'utf8').matchAll(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi)) found.add(m[0].toLowerCase());
  const missing = [...found].filter((g) => !R.PUBLIC_IDS.includes(g));
  assert.deepEqual(missing, [], 'add these to PUBLIC_IDS in scripts/ops/redact-core.cjs (only if they are the same in every tenant)');
});

test('buildReport: redacts the description and settings too, and fences the output safely', () => {
  const analysis = { stage: 'predeploy', status: 'notready', failures: [{ id: 'lz-missing' }], problems: [] };
  const rep = R.buildReport({
    output: fixture('pii-sample.txt') + '\n```\n## not a heading',
    description: 'Jane (jane.doe@fabrikam.com) ran it at Fabrikam HQ',
    analysis, step: 'predeploy', config: { namePrefix: 'fab', usersGroup: 'Fabrikam AVD Users', location: 'eastus2', parameterFile: 'parameters/dev.bicepparam' },
    extraTerms: ['Fabrikam HQ']
  });
  for (const v of PRIVATE) assert.ok(!rep.body.includes(v) && !rep.title.includes(v), `still contains ${v}`);
  assert.ok(!rep.body.includes('Fabrikam HQ'));
  assert.match(rep.body, /^### What happened/);
  assert.match(rep.body, /- Findings: lz-missing/);
  assert.match(rep.body, /\n````text\n/);
  assert.match(rep.body, /<!-- avdlz-portal-report v1 -->/);
});

test('buildReport: works without pasted output', () => {
  const rep = R.buildReport({ description: 'The latency test never finishes', step: 'region' });
  assert.match(rep.body, /The latency test never finishes/);
  assert.ok(!rep.body.includes('### Cloud Shell output'));
  assert.equal(rep.title, 'Portal: problem at step region');
});

test('issueUrl: short reports go whole; long ones keep the start and the state line', () => {
  const repo = 'https://github.com/avd-ops/avd-landing-zone';
  const small = R.issueUrl(repo, 'T', 'body');
  assert.equal(small.trimmed, 0);
  assert.ok(small.url.startsWith(repo + '/issues/new?labels=portal-report&title=T&body='));

  const filler = Array.from({ length: 400 }, (_, i) => `  [PASS ] check number ${i} passed with some detail text`).join('\n');
  const body = '### What happened\n\nIt broke\n\n' + filler + '\n<<<AVDLZ-STATE {"v":1,"stage":"postdeploy","status":"ready"} AVDLZ-STATE>>>';
  const long = R.issueUrl(repo, 'T', body);
  assert.ok(long.trimmed > 0);
  assert.ok(long.url.length <= 7500, `url is ${long.url.length}`);
  const sent = decodeURIComponent(long.url.split('&body=')[1]);
  assert.match(sent, /^### What happened\n\nIt broke/);
  assert.match(sent, /lines cut to fit a GitHub link/);
  assert.match(sent, /AVDLZ-STATE>>>$/);
});

test('redact: the launch link IDs and names in a post-deployment state line (decision 0014)', () => {
  const t = R.redact(fixture('state-postdeploy-ready-launch.txt').replace(/avdlz/g, 'fabx')).text;
  for (const v of ['a0a0a0a0-0000-4000-8000-000000000001', 'b0b0b0b0-0000-4000-8000-000000000001', '55555555-5555-5555-5555-555555555555', 'fabx'])
    assert.ok(!t.includes(v), `still contains ${v}`);
  assert.match(t, /"launch":\{"workspaceObjectId":"<id-\d+>"/);
});

const SECRETS = ['QWERTY123', 'Hunter2', 'Zm9vYmFy', 'AbCdEf123', 'eyJhbGci', 'abcDEF123'];

test('redact: the private level removes secrets and keeps tenant details for the operator', () => {
  const r = R.redact(fixture('pii-sample.txt'), { level: 'private' });
  for (const v of SECRETS) assert.ok(!r.text.includes(v), `still contains ${v}`);
  assert.ok(r.text.includes('3f2a1b4c-1111-2222-3333-444455556666'));
  assert.ok(r.text.includes('jane.doe'));
  assert.deepEqual(Object.keys(r.counts), ['secret']);
});

test('redact: public after private still removes every private value', () => {
  const once = R.redact(fixture('pii-sample.txt'), { level: 'private' }).text;
  const r = R.redact(once);
  for (const v of PRIVATE) assert.ok(!r.text.includes(v), `still contains ${v}`);
});

test('redact.mjs: same result as redact-core.cjs, and fails closed on bad arguments', async () => {
  const { execFileSync, spawnSync } = await import('node:child_process');
  const cli = join(root, 'scripts/ops/redact.mjs'), sample = join(root, 'build/tests/portal/fixtures/pii-sample.txt');
  for (const level of ['private', 'public']) {
    const out = execFileSync('node', [cli, '--level', level, '--in', sample], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    assert.equal(out, R.redact(fixture('pii-sample.txt'), { level }).text, level);
  }
  assert.equal(spawnSync('node', [cli, '--in', sample]).status, 2);
  assert.equal(spawnSync('node', [cli, '--level', 'public', '--in', join(root, 'no-such-file')]).status, 1);
});

test('maskSecrets: hides only the secrets, keeps what diagnosis reads, and is idempotent', () => {
  const sample = fixture('pii-sample.txt');
  const m = R.maskSecrets(sample);
  for (const v of ['QWERTY123', 'Hunter2', 'eyJhbGci', 'swadeploy0a1b2c3d4e5f60718293a4b5c6d7e8f9', '9f8e7d6c5b4a39281706f5e4d3c2b1a0swa']) assert.ok(!m.text.includes(v), `still shows ${v}`);
  for (const v of ['3f2a1b4c-1111-2222-3333-444455556666', 'Fabrikam AVD Users', '"namePrefix":"fab"', '<<<AVDLZ-STATE']) assert.ok(m.text.includes(v), `lost ${v}`);
  assert.ok(m.count >= 5);
  const again = R.maskSecrets(m.text);
  assert.equal(again.text, m.text);
  assert.equal(again.count, 0);
  assert.equal(R.redact(sample).counts.secret, m.count);
});

test('redact: US Gov .onmicrosoft.us tenants, .core.usgovcloudapi.net storage, and .vault.usgovcloudapi.net key vaults', () => {
  const govSample = [
    'Signed in as operator@agencygov.onmicrosoft.us on tenant agencygov.onmicrosoft.us',
    'Storage endpoint: https://stgovavdlzprod01.file.core.usgovcloudapi.net/profiles',
    'Key Vault URI: https://kvgovavdlzprod01.vault.usgovcloudapi.net/',
    'Public docs: https://portal.azure.us and https://rdweb.wvd.azure.us/arm/webclient and https://graph.microsoft.us'
  ].join('\n');
  const r = R.redact(govSample);
  assert.ok(!r.text.includes('agencygov'), 'redacts .onmicrosoft.us tenant slug');
  assert.ok(!r.text.includes('stgovavdlzprod01'), 'redacts .core.usgovcloudapi.net storage account name');
  assert.ok(!r.text.includes('kvgovavdlzprod01'), 'redacts .vault.usgovcloudapi.net key vault name');
  assert.match(r.text, /<tenant-\d+>\.onmicrosoft\.us/);
  assert.match(r.text, /<storage-\d+>\.file\.core\.usgovcloudapi\.net/);
  assert.match(r.text, /<vault-\d+>\.vault\.usgovcloudapi\.net/);
  assert.ok(r.text.includes('portal.azure.us'), 'preserves portal.azure.us');
  assert.ok(r.text.includes('rdweb.wvd.azure.us'), 'preserves rdweb.wvd.azure.us');
  assert.ok(r.text.includes('graph.microsoft.us'), 'preserves graph.microsoft.us');
});

test('redact: preserves Microsoft first-party UTCM App IDs while redacting tenant IDs', () => {
  const sample = [
    'TCM SPN: 03b07b79-c5bc-4b5e-9bfa-13acf4a99998',
    'M365 Admin Services: 6b91db1b-f05b-405a-a0b2-e3f60b28d645',
    'Tenant: 11111111-1111-1111-1111-111111111111'
  ].join('\n');
  const r = R.redact(sample);
  assert.ok(r.text.includes('03b07b79-c5bc-4b5e-9bfa-13acf4a99998'), 'preserves TCM App ID');
  assert.ok(r.text.includes('6b91db1b-f05b-405a-a0b2-e3f60b28d645'), 'preserves M365 Admin Services App ID');
  assert.ok(!r.text.includes('11111111-1111-1111-1111-111111111111'), 'redacts tenant GUID');
  assert.ok(r.text.includes('<id-1>'), 'replaces tenant GUID with <id-1>');
});
