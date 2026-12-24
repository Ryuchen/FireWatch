import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, readdirSync} from 'node:fs';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const templateDir = new URL('../src/', import.meta.url);
const templateSources = readdirSync(templateDir)
  .filter((name) => name.startsWith('template-') && name.endsWith('.js'))
  .map((name) => readFileSync(new URL(name, templateDir), 'utf8'));
const allMarkup = [html, ...templateSources].join('\n');

test('sidebar exposes tracking and data-sources views with registered icons', () => {
  const iconsSource = readFileSync(new URL('../src/icons.js', import.meta.url), 'utf8');
  assert.match(iconsSource, /\bClock\b/);
  assert.match(iconsSource, /\bDatabase\b/);
  assert.match(html, /data-view="tracking"[^>]*title="跟踪任务"/);
  assert.match(html, /data-view="data-sources"[^>]*title="数据源"/);
});

test('tracking page hosts the shared tracking panel and controls exactly once outside research view', () => {
  const trackingTemplate = templateSources.find((source) => source.includes('id="tracking-view"'));
  assert.ok(trackingTemplate, 'tracking-view template missing');
  const researchTemplate = templateSources.find((source) => source.includes('id="research-view"'));
  assert.ok(researchTemplate, 'research-view template missing');
  assert.ok(!researchTemplate.includes('id="tracking-panel"'));

  assert.match(trackingTemplate, /<details class="tracking-panel" id="tracking-panel" open>/);
  for (const id of ['tracking-count', 'tracking-feedback', 'tracking-tasks', 'tracking-history', 'tracking-runs', 'tracking-more', 'tracking-go-research', 'tracking-page-refresh']) {
    const count = (allMarkup.match(new RegExp(`id="${id}"`, 'g')) || []).length;
    assert.equal(count, 1, `${id} should appear once across index.html and templates`);
  }
});

test('data sources page hosts snapshot controls and settings no longer duplicates them', () => {
  assert.ok(allMarkup.includes('id="data-sources-view"'));
  assert.ok(!allMarkup.includes('id="pref-data-sources-title"'));
  assert.ok(!allMarkup.includes('data-settings-jump="data-sources-title"'));
  for (const id of ['data-sources-title', 'data-sources-refresh', 'data-source-providers', 'data-source-coverage', 'data-source-channels', 'data-source-gaps']) {
    const count = (allMarkup.match(new RegExp(`id="${id}"`, 'g')) || []).length;
    assert.equal(count, 1, `${id} should appear once`);
  }
});

test('navigation wires visibility, refresh and tracking polling for the new views', () => {
  const navigationJs = readFileSync(new URL('../src/navigation.js', import.meta.url), 'utf8');
  assert.ok(navigationJs.includes("$('tracking-view').hidden = view !== 'tracking'"));
  assert.ok(navigationJs.includes("$('data-sources-view').hidden = view !== 'data-sources'"));
  const registryJs = readFileSync(new URL('../src/workspace-registry.js', import.meta.url), 'utf8');
  assert.ok(registryJs.includes("isVisible: () => navigation.activeView === 'tracking'"));
  assert.ok(navigationJs.includes('dataSources.refresh()'));
  const shellEventsJs = readFileSync(new URL('../src/shell-events.js', import.meta.url), 'utf8');
  assert.ok(shellEventsJs.includes("chooseView('research', {focus: true})"));
});

test('index.html and workspace templates have no duplicate element IDs', () => {
  const ids = [...allMarkup.matchAll(/\bid="([^"]+)"/g)].map(m => m[1]);
  assert.equal(new Set(ids).size, ids.length, 'duplicate element IDs found across index.html and templates');
});

test('evolution lab view is exposed once in sidebar and wired in navigation', () => {
  const navMatch = html.match(/data-view="evolution"[^>]*title="进化实验室"/);
  assert.ok(navMatch, 'evolution nav entry missing');
  assert.equal((allMarkup.match(/id="evolution-view"/g) || []).length, 1);
  for (const id of ['evolution-title', 'evolution-new', 'evolution-refresh', 'evolution-form', 'evolution-detail', 'evolution-roles']) {
    assert.equal((allMarkup.match(new RegExp(`id="${id}"`, 'g')) || []).length, 1, `${id} must appear once`);
  }
  const navigationJs = readFileSync(new URL('../src/navigation.js', import.meta.url), 'utf8');
  assert.ok(navigationJs.includes("$('evolution-view').hidden = view !== 'evolution'"));
  assert.ok(navigationJs.includes('evolution.refresh()'));
});