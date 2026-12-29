// Static site pages in site/ use the vendored avd-ops design system in site/assets/,
// and the retired portal pages remain strictly link-only no-referrer notices pointing to
// https://avd-ops.app/workbench/deploy/ with zero scripts or redirects (ADR 0078).
// Run: node --test "build/tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');

test('site/assets holds a versioned copy of the avd-ops design system', () => {
  const css = read('site/assets/avd-ops.css');
  assert.match(css, /^\/\* avd-ops design system v\d+\.\d+\.\d+ \(https:\/\/avd-ops\.dev\/, (?:avd-ops|nickprignano)\/avd-ops site\/assets\/avd-ops\.css\)/);
  for (const [, src] of css.matchAll(/url\("([^"]+)"\)/g)) assert.ok(existsSync(join(root, 'site/assets', src)), src);
  assert.ok(existsSync(join(root, 'site/assets/fonts/LICENSE')), 'font licenses');
  for (const f of ['mark.svg', 'favicon.svg']) assert.ok(existsSync(join(root, 'site/assets/brand', f)), `brand/${f}`);
  const portal = read('site/assets/avd-ops-portal.css');
  const v = (t, re) => (t.match(re) || [])[1];
  assert.equal(v(portal, /^\/\* avd-ops portal components (v\d+\.\d+\.\d+) /), v(css, /^\/\* avd-ops design system (v\d+\.\d+\.\d+) /), 'one version for both files');
  assert.equal(v(read('site/assets/avd-ops-shell.css'), /^\/\* avd-ops app shell (v\d+\.\d+\.\d+) /), v(css, /^\/\* avd-ops design system (v\d+\.\d+\.\d+) /), 'one version for the shell');
  assert.equal(v(read('site/assets/theme.js'), /^\/\* avd-ops theme and drawer (v\d+\.\d+\.\d+) /), v(css, /^\/\* avd-ops design system (v\d+\.\d+\.\d+) /), 'one version for theme.js');
});

test('the vendored files match the hashes in design-system.lock.json', () => {
  const lock = JSON.parse(read('site/assets/design-system.lock.json'));
  assert.match(lock.tag, /^ds-v\d+\.\d+\.\d+$/);
  assert.match(lock.commit, /^[0-9a-f]{40}$/);
  assert.ok(read('site/assets/avd-ops.css').startsWith(`/* avd-ops design system ${lock.tag.slice(3)} `), 'the lock names the copy\'s version');
  for (const [f, sha] of Object.entries(lock.files)) {
    assert.equal(createHash('sha256').update(readFileSync(join(root, 'site/assets', f))).digest('hex'), sha, f);
  }
});

test('site/portal/index.html and site/region-latency/index.html are static no-referrer link-only notices', () => {
  for (const f of ['site/index.html', 'site/portal/index.html', 'site/region-latency/index.html']) {
    const h = read(f);
    assert.match(h, /<meta name="referrer" content="no-referrer">/i, `${f}: missing no-referrer meta tag`);
    assert.match(h, /https:\/\/avd-ops\.app\/workbench\/deploy\//, `${f}: missing workbench deploy URL`);
    assert.doesNotMatch(h, /<script\b/i, `${f}: must contain zero scripts`);
    assert.doesNotMatch(h, /http-equiv\s*=\s*["']?refresh/i, `${f}: must contain zero meta refresh redirects`);
    assert.doesNotMatch(h, /window\.location|location\.search|location\.hash/i, `${f}: must not forward query or hash`);
    assert.doesNotMatch(h, /<style\b|\sstyle\s*=|\son[a-z]+\s*=/i, `${f}: no inline style or event handlers`);
    assert.doesNotMatch(h, /fonts\.(googleapis|gstatic)\.com|<link[^>]+rel="stylesheet"[^>]+href="https?:/i, `${f}: no external stylesheet or font`);
  }
  const portal = read('site/portal/index.html');
  assert.match(portal, /<link rel="stylesheet" href="\.\.\/assets\/avd-ops\.css">/);
  assert.match(portal, /<link rel="icon" href="\.\.\/assets\/brand\/favicon\.svg"/);
  assert.match(portal, /<a href="https:\/\/avd-ops\.app\/workbench\/deploy\/"[^>]*>https:\/\/avd-ops\.app\/workbench\/deploy\/<\/a>/);
  const latency = read('site/region-latency/index.html');
  assert.match(latency, /<link rel="stylesheet" href="\.\.\/assets\/avd-ops\.css">/);
  assert.match(latency, /<link rel="icon" href="\.\.\/assets\/brand\/favicon\.svg"/);
});
