import {test} from 'node:test';
import assert from 'node:assert/strict';
import {Window} from 'happy-dom';

function installDom() {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event', 'MouseEvent', 'Option']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  if (typeof globalThis.Option !== 'function') {
    globalThis.Option = function Option(text, value) {
      const option = document.createElement('option');
      option.textContent = String(text);
      option.value = value === undefined ? String(text) : String(value);
      return option;
    };
  }
  document.body.innerHTML = `
    <select id="strategy-version"></select>
    <button id="strategy-new"></button><button id="strategy-revise"></button><button id="strategy-source"></button>
    <p id="strategy-library-status"></p><div id="strategy-rule-summary"></div><details id="strategy-version-rules"></details>
    <dialog id="strategy-editor"><form id="strategy-editor-form">
      <h2 id="strategy-editor-title"></h2><input name="name"><p id="strategy-editor-source"></p>
      <div id="strategy-entry-fields"></div><div id="strategy-risk-fields"></div>
      <details id="strategy-exposure"><div id="strategy-exposure-fields"></div></details>
      <div id="strategy-cost-fields"></div><p id="strategy-template-note"></p>
      <button id="strategy-edit-cancel" type="button"></button><p id="strategy-editor-status"></p>
      <button type="submit">保存</button>
    </form></dialog>`;
}

const rules = {positions: 4, position_pct: 10, reserve_pct: 60, lot: 100, hold_sessions: 3,
  open_protection_pct: 10, buy_bps: 2.5, sell_bps: 2.5, minimum_commission: 500,
  transfer_bps: .1, sell_tax_bps: 5, slippage_bps: 5};
const templates = {
  breakout: {label: '放量突破', description: '突破规则', parameters: {}},
  ma_cross: {label: 'EMA 趋势交叉', description: '趋势规则', parameters: {
    fast: {label: '快速 EMA', default: 12, min: 2, max: 100, integer: true},
    slow: {label: '慢速 EMA', default: 26, min: 3, max: 200, integer: true},
  }},
  rsi_reversion: {label: 'RSI 均值回归', description: 'RSI 规则', parameters: {
    period: {label: 'RSI 周期', default: 14, min: 2, max: 50, integer: true},
    oversold: {label: '超卖阈值', default: 30, min: 1, max: 49},
    exit_rsi: {label: '回归阈值', default: 50, min: 50, max: 99},
  }},
  boll_reversion: {label: 'BOLL 均值回归', description: 'BOLL 规则', parameters: {
    period: {label: 'BOLL 周期', default: 20, min: 5, max: 100, integer: true},
    multiple: {label: '标准差倍数', default: 2, min: .5, max: 4},
  }},
};
const defaults = {variant: 'top', require_complete_ranking: false, entry_day: 'daily',
  plan: {depth: 'standard', criteria: {}}, rules, strategy: {template: 'breakout', parameters: {}}};

test('strategy editor switches template parameters and publishes the selected declarative spec', async () => {
  installDom();
  const {createStrategyLibrary} = await import('../src/strategy-library.js');
  const calls = [];
  const request = async (owner, path, options = {}) => {
    calls.push({path, options});
    if (!options.body) return {defaults, versions: [], templates, factor_catalog: []};
    return {id: 'saved-id', revision: 1, name: '测试策略', spec: options.body.spec, source: null};
  };
  const library = createStrategyLibrary({account: () => ({id: 'owner'}), request,
    el: (tag, className, text) => {
      const node = document.createElement(tag);
      if (className) node.className = className;
      if (text !== undefined) node.textContent = text;
      return node;
    }, onSelect() {}, onVersions() {}, openResearch() {}});
  await library.fromResearch({title: '趋势研究', symbols: []});
  const form = document.getElementById('strategy-editor-form');
  const template = form.elements['strategy.template'];
  assert.equal(template.value, 'breakout');
  template.value = 'ma_cross';
  template.dispatchEvent(new Event('change', {bubbles: true}));
  assert.equal(form.elements['strategy.parameters.fast'].value, '12');
  assert.equal(form.elements['strategy.parameters.slow'].value, '26');
  assert.equal(form.elements['strategy.parameters.fast'].disabled, false);
  assert.equal(form.elements['strategy.parameters.oversold'].disabled, true);
  assert.equal(document.getElementById('strategy-template-note').textContent, '趋势规则');

  form.elements['strategy.parameters.fast'].value = '10';
  form.elements['strategy.parameters.slow'].value = '30';
  form.dispatchEvent(new Event('submit', {bubbles: true, cancelable: true}));
  await new Promise(resolve => setImmediate(resolve));
  const publication = calls.find(call => call.options.body);
  assert.ok(publication);
  assert.deepEqual(publication.options.body.spec.strategy,
    {template: 'ma_cross', parameters: {fast: 10, slow: 30}});

  template.value = 'rsi_reversion';
  template.dispatchEvent(new Event('change', {bubbles: true}));
  assert.equal(form.elements['strategy.parameters.period'].value, '14');
  assert.equal(form.elements['strategy.parameters.oversold'].value, '30');
  assert.equal(form.elements['strategy.parameters.exit_rsi'].value, '50');
  assert.equal(form.elements['strategy.parameters.fast'].disabled, true);
});
