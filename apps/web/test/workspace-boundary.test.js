// Boundary contracts for the workspace-module layer (governance G006 stage 3+).
//
// main.js is the orchestrator: it instantiates the top-level workspace modules
// (paper, market-workspace, mind-map, …) and passes them their dependencies.
// Stage 3 removed the vestigial el/button/option DI from these signatures — the
// modules now import those primitives from dom.js directly. This file pins the
// STRUCTURE of that layer:
//   1. each top-level module still exports its create* factory (export surface);
//   2. the dependency-injection contract of each factory (dep-name snapshot);
//   3. the stage-3 rule — no top-level factory re-accepts el/button/option as a
//      dep, because those come from dom.js now.
// A rename, a dropped dep, or a re-accumulated DOM primitive must fail here
// first, not in the browser. Sub-modules (company-tabs, paper-history, …) are
// built by the top-level modules and keep their own el/button/option deps; they
// are deliberately out of scope here.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const src = (name) => {
  const file = name.endsWith('.js') ? name : `${name}.js`;
  return readFileSync(new URL(`../src/${file}`, import.meta.url), 'utf8');
};

// The top-level workspace modules main.js instantiates, and the factory each
// exports. market-workspace.js hosts two (createMarketOverview, createStockDetail).
const TOP_LEVEL = {
  'account-reference.js': ['createAccountReference'],
  'agent-workbench.js': ['createAgentWorkbench'],
  'candidate-screen.js': ['createCandidateScreen'],
  'data-sources.js': ['createDataSources'],
  'evolution.js': ['createEvolution'],
  'market-catalog.js': ['createMarketCatalog'],
  'market-workspace.js': ['createMarketOverview', 'createStockDetail'],
  'mind-map.js': ['createMindMap'],
  'model-settings.js': ['createModelSettings'],
  'paper.js': ['createPaper'],
  'paper-strategy.js': ['createPaperStrategy'],
  'portfolio-backtest.js': ['createPortfolioBacktest'],
  'research-plan.js': ['createPlanEditor'],
  'research-space.js': ['createResearchSpace'],
  'station-brief.js': ['createStationBrief'],
  'tracking.js': ['createTracking'],
};

// The dep-name snapshot of each top-level factory, as of the stage-3 DI canon.
// `null` = positional arguments (model-settings), `[]` = empty deps object.
const DEP_CONTRACT = {
  'account-reference.js::createAccountReference': ['account', 'request'],
  'agent-workbench.js::createAgentWorkbench': ['openSkills', 'openImport', 'useSkill', 'onCatalog', 'onAgent'],
  'candidate-screen.js::createCandidateScreen': ['quotes', 'subscribe', 'research', 'openStock', 'enabled', 'account', 'localData', 'preferredName', 'addStock', 'editStock', 'removeStock', 'renderIcons', 'canScreen', 'retryLocal'],
  'data-sources.js::createDataSources': [],
  'evolution.js::createEvolution': ['getAccount', 'accountStocks', 'isVisible', 'openBacktest', 'openPaper'],
  'market-catalog.js::createMarketCatalog': ['account', 'persist', 'openStock', 'openPool', 'research', 'researchCatalog', 'addBacktestGroup', 'changed', 'quotes'],
  'market-workspace.js::createMarketOverview': ['workspace', 'account', 'quotes', 'watchQuotes', 'catalog', 'preferredName', 'openStock', 'openReport', 'openPool'],
  'market-workspace.js::createStockDetail': ['workspace', 'account', 'quotes', 'catalog', 'preferredName', 'renderIcons', 'openReport', 'addWatch', 'openMind', 'openResearch', 'openChanResearch', 'openTrade', 'paperPosition'],
  'mind-map.js::createMindMap': ['account', 'threads', 'reportFiles', 'catalog', 'persist', 'renderIcons', 'showEvidence', 'openRun', 'openConversation', 'openFollowup', 'openPaper', 'startResearch'],
  'model-settings.js::createModelSettings': null,
  'paper.js::createPaper': ['account', 'quotes', 'quotesEnabled', 'preferredName', 'renderIcons', 'resubscribe', 'openStock', 'openMind', 'openStrategy', 'onSnapshot', 'onSnapshotStatus', 'onMutation'],
  'paper-strategy.js::createPaperStrategy': ['account', 'openPaper', 'openSource', 'openStock', 'openFill', 'onFill'],
  'portfolio-backtest.js::createPortfolioBacktest': ['account', 'openStock', 'connectPaper', 'openResearch'],
  'research-plan.js::createPlanEditor': ['applicable', 'summary'],
  'research-space.js::createResearchSpace': ['workspace', 'catalog', 'persist', 'openConversation', 'showEvidence', 'revealEvidence', 'setTrackingSource', 'openMind', 'openStock', 'openSector', 'addWatch', 'stockName', 'reviewReport', 'createStrategy'],
  'station-brief.js::createStationBrief': ['workspace', 'account', 'preferredName', 'openStock', 'openMind', 'openFill', 'openResearch', 'runtime', 'refreshRuntime', 'quotes', 'signalsChanged', 'liveConnected', 'notify'],
  'tracking.js::createTracking': ['getAccount', 'isVisible', 'renderIcons', 'openResult'],
};

// Extract the dep names of a factory's first object-literal argument by walking
// balanced braces from the `(` after the factory name. Returns null for
// positional (non-object) argument lists.
const depNames = (text, factory) => {
  const m = new RegExp(`export function ${factory}\\s*\\(`).exec(text);
  assert.ok(m, `${factory} must be an exported function`);
  let i = m.index + m[0].length;
  while (i < text.length && /\s/.test(text[i])) i += 1;
  if (text[i] !== '{') return null; // positional arguments
  let depth = 0;
  let j = i;
  for (; j < text.length; j += 1) {
    if (text[j] === '{') depth += 1;
    else if (text[j] === '}') { depth -= 1; if (depth === 0) break; }
  }
  const inner = text.slice(i + 1, j);
  const deps = [];
  for (const part of inner.split(',')) {
    const mm = /^\s*([A-Za-z_$][\w$]*)/.exec(part);
    if (mm) deps.push(mm[1]);
  }
  return deps;
};

test('every top-level workspace module exports its create* factory', () => {
  for (const [file, factories] of Object.entries(TOP_LEVEL)) {
    const text = src(file);
    for (const factory of factories) {
      assert.match(text, new RegExp(`export function ${factory}\\s*\\(`),
        `${file} must export ${factory}`);
    }
  }
});

test('each top-level factory keeps its dep-injection contract', () => {
  for (const [key, expected] of Object.entries(DEP_CONTRACT)) {
    const [file, factory] = key.split('::');
    const actual = depNames(src(file), factory);
    assert.deepEqual(actual, expected,
      `${key} dep contract changed — update DEP_CONTRACT deliberately if this is intended`);
  }
});

test('no top-level factory re-accepts el/button/option as a dep (stage-3 DI canon)', () => {
  const DOM_PRIMITIVES = new Set(['el', 'button', 'option']);
  for (const [key, deps] of Object.entries(DEP_CONTRACT)) {
    if (!Array.isArray(deps)) continue; // positional-arg factory
    const leaked = deps.filter((d) => DOM_PRIMITIVES.has(d));
    assert.deepEqual(leaked, [],
      `${key} re-accepts DOM primitive(s) ${leaked.join(', ')} — import them from dom.js instead`);
  }
});
