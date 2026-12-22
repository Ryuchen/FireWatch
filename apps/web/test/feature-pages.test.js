import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');

test('sidebar exposes tracking and data-sources views with registered icons', () => {
  const iconsSource = readFileSync(new URL('../src/icons.js', import.meta.url), 'utf8');
  assert.match(iconsSource, /\bClock\b/);
  assert.match(iconsSource, /\bDatabase\b/);
  assert.match(html, /data-view="tracking"[^>]*title="跟踪任务"/);
  assert.match(html, /data-view="data-sources"[^>]*title="数据源"/);
});

test('tracking page hosts the shared tracking panel and controls exactly once outside research view', () => {
  const mainTag = html.split('<main id="main"')[1].split('</main>')[0];
  const trackStart = mainTag.indexOf('id="tracking-view"');
  const trackEnd = mainTag.indexOf('id="data-sources-view"');
  assert.ok(trackStart > 0 && trackEnd > trackStart);
  const researchSection = mainTag.split('id="research-view"')[1].split('id="mind-view"')[0];
  assert.ok(!researchSection.includes('id="tracking-panel"'));

  const trackSlice = mainTag.slice(trackStart, trackEnd);
  assert.match(trackSlice, /<details class="tracking-panel" id="tracking-panel" open>/);
  for (const id of ['tracking-count', 'tracking-feedback', 'tracking-tasks', 'tracking-history', 'tracking-runs', 'tracking-more', 'tracking-go-research', 'tracking-page-refresh']) {
    const count = (mainTag.match(new RegExp(`id="${id}"`, 'g')) || []).length;
    assert.equal(count, 1, `${id} should appear once in main`);
  }
});

test('data sources page hosts snapshot controls and settings no longer duplicates them', () => {
  assert.ok(html.includes('id="data-sources-view"'));
  assert.ok(!html.includes('id="pref-data-sources-title"'));
  assert.ok(!html.includes('data-settings-jump="data-sources-title"'));
  for (const id of ['data-sources-title', 'data-sources-refresh', 'data-source-providers', 'data-source-coverage', 'data-source-channels', 'data-source-gaps']) {
    const count = (html.match(new RegExp(`id="${id}"`, 'g')) || []).length;
    assert.equal(count, 1, `${id} should appear once`);
  }
});

test('main.js wires visibility, refresh and tracking polling for the new views', () => {
  const mainJs = readFileSync(new URL('../src/main.js', import.meta.url), 'utf8');
  assert.ok(mainJs.includes("$('tracking-view').hidden = view !== 'tracking'"));
  assert.ok(mainJs.includes("$('data-sources-view').hidden = view !== 'data-sources'"));
  assert.ok(mainJs.includes("isVisible: () => activeView === 'tracking'"));
  assert.ok(mainJs.includes("if (activeView === 'data-sources') dataSources.refresh()"));
  assert.ok(mainJs.includes("chooseView('research', {focus: true})"));
});

test('index.html has no duplicate element IDs', () => {
  const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(m => m[1]);
  assert.equal(new Set(ids).size, ids.length, 'duplicate element IDs found in index.html');
});

test('evolution lab view is exposed once in sidebar and wired in main.js', () => {
  const navMatch = html.match(/data-view="evolution"[^>]*title="进化实验室"/);
  assert.ok(navMatch, 'evolution nav entry missing');
  assert.equal((html.match(/id="evolution-view"/g) || []).length, 1);
  for (const id of ['evolution-title', 'evolution-new', 'evolution-refresh', 'evolution-form', 'evolution-detail', 'evolution-roles']) {
    assert.equal((html.match(new RegExp(`id="${id}"`, 'g')) || []).length, 1, `${id} must appear once`);
  }
  const mainJs = readFileSync(new URL('../src/main.js', import.meta.url), 'utf8');
  assert.ok(mainJs.includes("$('evolution-view').hidden = view !== 'evolution'"));
  assert.ok(mainJs.includes('evolution.refresh()'));
});
