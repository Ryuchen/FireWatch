// Boundary contracts for the five web state modules (governance G010).
//
// The state modules are the shared domain layer: state.js is the zero-dependency
// foundation, and market-/research-/paper-/mind-state are per-workspace read
// models over it. main.js and ~30 sibling modules import their export names
// directly, so this file pins the STRUCTURE — exported surfaces, import
// directions, frozen constant tables, bare-node purity — while state.test.js
// pins the behavior. A rename or a new cross-workspace import must fail here
// first, not in the browser.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const STATE_MODULES = ['state', 'market-state', 'research-state', 'paper-state', 'mind-state'];

const src = (name) => readFileSync(new URL(`../src/${name}.js`, import.meta.url), 'utf8');
const exportedNames = (name) =>
  [...src(name).matchAll(/^export (?:const|function|class) (\w+)/gm)].map((m) => m[1]).sort();
const localImports = (name) =>
  [...src(name).matchAll(/^import .* from '\.\/([\w-]+)\.js'/gm)].map((m) => m[1]).sort();

test('state modules keep their exported surfaces — renames are breaking changes', () => {
  assert.deepEqual(exportedNames('state'), [
    'channelNames', 'displayTicker', 'evidenceChannels', 'evidenceUrl', 'loadWorkspace',
    'marketFor', 'markets', 'normalizeTicker', 'parseSources', 'resolveScope',
    'sectorNames', 'storageKey', 'trendRows', 'watchSectorLabels', 'watchlistLimit',
  ]);
  assert.deepEqual(exportedNames('market-state'), [
    'averages', 'indexNames', 'indices', 'marketBreadth', 'marketStamp',
    'number', 'percent', 'price', 'quantity', 'relatedStockReports', 'sign',
  ]);
  assert.deepEqual(exportedNames('research-state'), [
    'comparableRuns', 'compareRows', 'researchMarkdown', 'researchRuns',
    'runTime', 'screeningResult', 'screeningStates',
  ]);
  assert.deepEqual(exportedNames('paper-state'), [
    'accountPnl', 'currencies', 'fundMove', 'markedPortfolio', 'paperFillEstimate',
    'paperQuoteInput', 'tickerCurrency', 'walletLabel', 'walletStatus',
  ]);
  assert.deepEqual(exportedNames('mind-state'), [
    'branchTypes', 'buildMindMap', 'researchSymbols', 'runNode', 'stockNode',
  ]);
});

test('import directions follow the documented layering', () => {
  // state.js is the zero-dependency foundation.
  assert.deepEqual(localImports('state'), []);
  // paper-state reads the foundation only.
  assert.deepEqual(localImports('paper-state'), ['state']);
  // research-state: foundation + its own planning/report helpers.
  assert.deepEqual(localImports('research-state'), ['report-format', 'research-plan', 'state']);
  // market-state: documented cross-workspace read (relatedStockReports).
  assert.deepEqual(localImports('market-state'), ['report-archive', 'research-state', 'state']);
  // mind-state: foundation + research reads + report helpers.
  assert.deepEqual(localImports('mind-state'),
    ['market-scope', 'report-archive', 'report-citations', 'research-state', 'state']);
});

test('no state module imports another workspace state module it should not', () => {
  // Within the five: only market-state and mind-state may read research-state
  // (both pinned above); nobody imports paper-state or market-state back.
  for (const mod of STATE_MODULES) {
    const imports = localImports(mod);
    assert.ok(!imports.includes('paper-state'), `${mod}.js must not import paper-state`);
    assert.ok(!imports.includes('market-state'), `${mod}.js must not import market-state`);
    assert.ok(!imports.includes('main'), `${mod}.js must not import main.js`);
    if (mod !== 'market-state' && mod !== 'mind-state') {
      assert.ok(!imports.includes('research-state'), `${mod}.js must not import research-state`);
    }
  }
});

test('the five state modules form no import cycle', () => {
  const edges = Object.fromEntries(STATE_MODULES.map((mod) =>
    [mod, localImports(mod).filter((dep) => STATE_MODULES.includes(dep))]));
  const seen = new Set();
  const stack = new Set();
  const visit = (mod) => {
    assert.ok(!stack.has(mod), `import cycle: ${mod}`);
    if (seen.has(mod)) return;
    seen.add(mod);
    stack.add(mod);
    for (const dep of edges[mod]) visit(dep);
    stack.delete(mod);
  };
  for (const mod of STATE_MODULES) visit(mod);
});

test('workspace modules import only names the state modules actually export', () => {
  const surfaces = Object.fromEntries(STATE_MODULES.map((mod) => [mod, exportedNames(mod)]));
  const workspaceModules = readdirSync(new URL('../src/', import.meta.url))
    .filter((name) => name.endsWith('.js') && name !== 'main.js');
  let checked = 0;
  for (const file of workspaceModules) {
    for (const match of src(file.replace(/\.js$/, '')).matchAll(/import \{([\s\S]*?)\} from '\.\/([\w-]+)\.js'/g)) {
      const mod = match[2];
      if (!Object.hasOwn(surfaces, mod)) continue;
      for (const raw of match[1].split(',')) {
        const name = raw.trim();
        if (!name) continue;
        assert.ok(surfaces[mod].includes(name),
          `${file} imports missing { ${name} } from ${mod}.js`);
        checked += 1;
      }
    }
  }
  assert.ok(checked >= 15, `expected the workspace contract to cover the state surfaces, saw ${checked}`);
});

test('shared constant tables are frozen', async () => {
  const { markets, sectorNames, channelNames, evidenceChannels } = await import('../src/state.js');
  const { indices } = await import('../src/market-state.js');
  const { screeningStates } = await import('../src/research-state.js');
  const { currencies } = await import('../src/paper-state.js');
  const { branchTypes } = await import('../src/mind-state.js');
  const tables = { markets, sectorNames, channelNames, evidenceChannels, indices, screeningStates, currencies, branchTypes };
  for (const [name, table] of Object.entries(tables)) {
    assert.ok(Object.isFrozen(table), `${name} should be frozen`);
  }
});

test('state modules evaluate without a DOM (bare-node purity)', async () => {
  assert.equal(typeof document, 'undefined', 'this test must run without DOM globals');
  for (const mod of STATE_MODULES) {
    const surface = await import(`../src/${mod}.js`);
    assert.ok(Object.keys(surface).length > 0, `${mod}.js should export a surface`);
  }
});
