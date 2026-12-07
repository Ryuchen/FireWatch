import {replaceSelectOptions} from './select-control.js';
import {runTime} from './research-state.js';

const $ = id => document.getElementById(id);
const entryFields = [
  {key: 'variant', label: '同日信号', options: {top: '各板块只买第一名', all: '买入全部入选标的'}},
  {key: 'require_complete_ranking', label: '排名行情', options: {false: '按可评标的', true: '等待全部成分齐备'}},
  {key: 'plan.criteria.breakout', label: '突破条件', options: {confirmed: '收盘突破且量比 ≥ 1.5', close: '收盘突破'}},
  {key: 'entry_day', label: '入场检查日', options: {daily: '每个交易日', mon: '周一', tue: '周二', wed: '周三', thu: '周四', fri: '周五'}},
  {key: 'plan.depth', label: '研究深度', options: {light: '轻量（日线）', standard: '标准', deep: '深度'}},
  {key: 'plan.criteria.min_rvol', label: '最低量比（倍）', min: 0, optional: true},
  {key: 'plan.criteria.min_excess_5', label: '近 5 日最低超额（百分点）', optional: true},
  {key: 'plan.criteria.min_bullish', label: '最少多头周期', min: 1, max: 3, step: 1, optional: true},
];
const riskFields = [
  {key: 'rules.position_pct', label: '单股预算上限（%）', min: 1, max: 100},
  {key: 'rules.positions', label: '最多持仓（只）', min: 1, max: 100},
  {key: 'rules.reserve_pct', label: '现金预留（%）', min: 0, max: 100},
  {key: 'rules.hold_sessions', label: '最长持有（有行情的交易日）', min: 1, max: 60},
  {key: 'rules.open_protection_pct', label: '开盘保护幅度（±%）', min: 1, max: 99},
];
const exposureFields = [
  {key: 'rules.stock_exposure_pct', label: '单股敞口（%）'},
  {key: 'rules.group_exposure_pct', label: '单板块敞口（%）'},
  {key: 'rules.gross_exposure_pct', label: '总持仓敞口（%）'},
].map(field => ({...field, min: 0, max: 100, step: 0.01, optional: true}));
const costFields = [
  {key: 'rules.buy_bps', label: '买入佣金（基点）'},
  {key: 'rules.sell_bps', label: '卖出佣金（基点）'},
  {key: 'rules.minimum_commission', label: '每笔最低佣金（元）', max: 10000, step: 0.01, cents: true},
  {key: 'rules.transfer_bps', label: '过户费（基点）'},
  {key: 'rules.sell_tax_bps', label: '卖出税费（基点）'},
  {key: 'rules.slippage_bps', label: '双边滑点（基点）'},
];
const allFields = [...entryFields, ...riskFields, ...exposureFields, ...costFields];

export const versionLabel = item => item.name + ' · V' + item.revision;
export const versionRef = item => ({id: item.id, revision: item.revision});
const versionKey = item => item.id + '/' + item.revision;

function valueFor(spec, field) {
  const value = field.key.split('.').reduce((object, key) => object?.[key], spec);
  if (value == null) return field.key === 'plan.criteria.breakout' ? 'confirmed' : '';
  return field.cents ? value / 100 : value;
}

function readable(field, value) {
  return field.options?.[value] ?? (value === '' ? '不限' : String(value));
}

export function ruleChanges(before, after) {
  return allFields.flatMap(field => {
    const a = valueFor(before, field), b = valueFor(after, field);
    return a === b ? [] : [[field.label, readable(field, a), readable(field, b)]];
  });
}

export function createStrategyLibrary({account, request, el, onSelect, onVersions, openResearch}) {
  const select = $('strategy-version'), form = $('strategy-editor-form'), dialog = $('strategy-editor');
  const status = $('strategy-library-status');
  let versions = [], defaults, owner, token = 0, loading, draft;

  for (const [section, fields] of [['entry', entryFields], ['risk', riskFields], ['exposure', exposureFields], ['cost', costFields]]) {
    const container = $('strategy-' + section + '-fields');
    for (const field of fields) {
      const label = el('label', 'field', field.label);
      const control = el(field.options ? 'select' : 'input');
      control.name = field.key;
      if (field.options) {
        control.append(...Object.entries(field.options).map(([v, name]) => new Option(name, v)));
      } else {
        control.type = 'number';
        control.step = field.step ?? (section === 'risk' ? 1 : 'any');
        if (field.min != null || section === 'cost') control.min = field.min ?? 0;
        if (field.max != null || section === 'cost') control.max = field.max ?? 10000;
        control.required = !field.optional;
        if (field.optional) control.placeholder = '不限';
      }
      label.append(control);
      container.append(label);
    }
  }

  function populate(target, selected = '', placeholder = '内置放量突破') {
    replaceSelectOptions(target, new Option(placeholder, ''),
      ...versions.map(item => new Option(versionLabel(item), versionKey(item))));
    target.value = versions.some(item => versionKey(item) === selected) ? selected : '';
  }

  function selected(key = select.value) { return versions.find(item => versionKey(item) === key); }

  function showSelection(applySample) {
    const item = selected();
    $('strategy-revise').hidden = !item;
    $('strategy-source').hidden = !item?.source;
    $('strategy-version-rules').hidden = !item;
    if (item) {
      const prior = versions.find(other => other.id === item.id && other.revision === item.revision - 1);
      const dl = el('dl', 'strategy-rule-grid');
      for (const field of allFields) {
        const value = valueFor(item.spec, field);
        if (value === '') continue;
        const cell = el('div');
        cell.append(el('dt', '', field.label), el('dd', '', readable(field, value)));
        dl.append(cell);
      }
      const summary = $('strategy-rule-summary');
      summary.replaceChildren(dl);
      if (prior) {
        const changes = ruleChanges(prior.spec, item.spec);
        summary.prepend(el('p', 'market-caption', changes.length
          ? '相对 V' + prior.revision + ' · ' + changes.map(([k,a,b]) => k + ' ' + a + ' → ' + b).join('，')
          : '与 V' + prior.revision + ' 的交易规则相同。'));
      }
      if (item.source) summary.append(el('p', 'market-caption', '研究来源 · ' + item.source.title
        + ' · ' + item.source.symbols.length + ' 只 A 股' + (item.source.completed_at ? ' · ' + runTime(item.source.completed_at) : '')));
    }
    onSelect(item, applySample);
  }

  function message(text) { status.textContent = text; status.hidden = !text; }

  function refresh(id, force = false) {
    if (id === owner && !force && (loading || defaults)) return loading ?? Promise.resolve(true);
    const changed = id !== owner;
    const serial = ++token;
    owner = id;
    if (changed) {
      versions = []; defaults = undefined; draft = undefined;
      if (dialog.open) dialog.close();
      populate(select); showSelection(false); onVersions();
    }
    message('正在读取策略版本…');
    loading = (async () => {
      try {
        const data = await request(id, '/definitions', {create: true});
        if (serial !== token || account()?.id !== id) return false;
        const active = select.value;
        defaults = data.defaults;
        versions = data.versions;
        populate(select, active);
        message(''); showSelection(false); onVersions();
        return true;
      } catch (error) {
        if (serial === token) message(error.message || '策略版本读取失败，点击新建策略重试。');
        return false;
      } finally {
        if (serial === token) loading = undefined;
      }
    })();
    return loading;
  }

  function syncFields() {
    const f = form.elements;
    f['plan.criteria.min_bullish'].disabled = f['plan.depth'].value === 'light';
    const strict = f.require_complete_ranking;
    strict.disabled = f.variant.value === 'all';
    if (strict.disabled) strict.value = 'false';
  }

  async function edit(item, source, plan) {
    const id = account()?.id;
    if (!id || !await refresh(id) || account()?.id !== id) return;
    const spec = structuredClone(item?.spec ?? defaults);
    if (plan) spec.plan = structuredClone(plan);
    draft = {owner: id, id: item?.id ?? crypto.randomUUID(), base_revision: item?.revision ?? 0,
      source: item?.source ?? source, spec};
    form.reset();
    for (const details of form.querySelectorAll('details')) details.open = false;
    $('strategy-exposure').open = exposureFields.some(field => valueFor(spec, field) !== '');
    form.elements.name.value = item?.name ?? source?.title.slice(0, 80) ?? '';
    for (const field of allFields) form.elements[field.key].value = valueFor(spec, field);
    $('strategy-editor-title').textContent = item ? '创建新版本 · 基于 V' + item.revision : '新建策略';
    const hint = $('strategy-editor-source');
    hint.hidden = !draft.source;
    if (draft.source) hint.textContent = '研究来源 · ' + draft.source.title + ' · ' + draft.source.symbols.length + ' 只 A 股';
    $('strategy-editor-status').textContent = '';
    form.querySelector('[type=submit]').disabled = false;
    syncFields(); dialog.showModal(); form.elements.name.focus();
  }

  function readSpec() {
    const spec = structuredClone(draft.spec);
    spec.plan.criteria = {};
    for (const field of allFields) {
      const control = form.elements[field.key];
      const parts = field.key.split('.');
      const key = parts.pop();
      const target = parts.reduce((obj, part) => obj[part], spec);
      if (control.disabled || control.value === '') {
        if (field.key === 'require_complete_ranking') spec.require_complete_ranking = false;
        if (field.optional) delete target[key];
        continue;
      }
      if (field.key === 'plan.criteria.breakout' && control.value === 'confirmed' && !draft.spec.plan.criteria.breakout) continue;
      target[key] = field.options ? (field.key === 'require_complete_ranking' ? control.value === 'true' : control.value)
        : field.cents ? Math.round(control.valueAsNumber * 100) : control.valueAsNumber;
    }
    return spec;
  }

  select.addEventListener('change', () => showSelection(true));
  $('strategy-new').addEventListener('click', () => edit());
  $('strategy-revise').addEventListener('click', () => edit(selected()));
  $('strategy-source').addEventListener('click', () => openResearch(selected()?.source));
  $('strategy-edit-cancel').addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => { draft = undefined; });
  form.addEventListener('change', syncFields);
  form.addEventListener('invalid', event => { const details = event.target.closest('details'); if (details) details.open = true; }, true);
  form.addEventListener('submit', async event => {
    event.preventDefault();
    const current = draft;
    if (!current || account()?.id !== current.owner) return;
    const save = form.querySelector('[type=submit]');
    save.disabled = true;
    const body = {id: current.id, base_revision: current.base_revision, name: form.elements.name.value.trim(), spec: readSpec()};
    if (!current.base_revision && current.source) body.source = current.source;
    try {
      const saved = await request(current.owner, '/definitions', {body, create: true});
      if (owner !== current.owner || account()?.id !== owner || current !== draft) return;
      versions = [saved, ...versions.filter(item => versionKey(item) !== versionKey(saved))];
      populate(select, versionKey(saved)); showSelection(!current.base_revision && current.source ? 'research' : false); onVersions();
      message('已保存 ' + versionLabel(saved)); dialog.close();
    } catch (error) {
      if (current === draft && owner === current.owner) {
        $('strategy-editor-status').textContent = error.message;
        // Make a conflicting publication available in the selector while preserving this unsaved draft.
        if (error.status === 409) await refresh(current.owner, true);
      }
    } finally { if (current === draft) save.disabled = false; }
  });
  return {refresh, selected, populate, get versions() { return versions; },
    fromResearch: (source, plan) => edit(null, source, plan)};
}
