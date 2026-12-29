// The avd-ops site moved to its own repo (avd-ops/avd-ops, https://avd-ops.dev/). The old pages in
// site/family/ stay as redirects so old links keep working, and each points at the same page on
// avd-ops.dev. site/index.html is a static no-referrer notice pointing to avd-ops.app/workbench/deploy/ (ADR 0078).
// Run: node --test "build/tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const pages = readdirSync(join(root, 'site/family')).filter((f) => f.endsWith('.html')).map((f) => `site/family/${f}`);
const read = (f) => readFileSync(join(root, f), 'utf8');

test('every old page of the site still exists', () => {
  for (const r of ['avd-landing-zone', 'avd-current-state', 'avd-swarm', 'avd-second-brain', 'avd-liquidware', 'avd-linecheck']) {
    assert.ok(pages.includes(`site/family/${r}.html`), r);
  }
});

test('every old page redirects to the same page on avd-ops.dev', () => {
  for (const f of pages) {
    const target = `https://avd-ops.dev/${f.replace(/^site\//, '')}`;
    const h = read(f);
    assert.ok(h.includes(`<meta http-equiv="refresh" content="0; url=${target}">`), `${f}: no refresh to ${target}`);
    assert.ok(h.includes(`<link rel="canonical" href="${target}">`), `${f}: no canonical ${target}`);
  }
});

test('the site root is a static no-referrer notice pointing to avd-ops.app/workbench/deploy/', () => {
  const h = read('site/index.html');
  assert.ok(h.includes('<meta name="referrer" content="no-referrer">'), 'missing no-referrer meta');
  assert.ok(h.includes('<link rel="canonical" href="https://avd-ops.app/workbench/deploy/">'), 'missing canonical URL');
  assert.doesNotMatch(h, /http-equiv="refresh"/i, 'must not auto-redirect');
  assert.ok(h.includes('href="https://avd-ops.app/workbench/deploy/"'), 'missing literal workbench deploy link');
  assert.ok(h.includes('href="portal/"'), 'missing portal retirement link');
});

test('relative links resolve (the portal link on each redirect page)', () => {
  for (const f of ['site/index.html', 'site/portal/index.html', 'site/region-latency/index.html', ...pages]) {
    for (const [, href] of read(f).matchAll(/href="([^"]+)"/g)) {
      if (/^(https?:|mailto:|#)/.test(href)) continue;
      const target = join(root, dirname(f), href.split('#')[0]);
      assert.ok(existsSync(target) || existsSync(join(target, 'index.html')), `${f}: ${href}`);
    }
  }
});
