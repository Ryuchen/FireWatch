import assert from 'node:assert/strict';
import test from 'node:test';
import {
  upperCode, groupWatchByIndustry, groupWatchBySector, averageChange, sortRows, sortBoards,
  formatFuturesChange, formatCryptoPrice, formatCommodityPrice, sourcesComparisonRows,
  linkageSpreadText, breadthRatio, assetListColumns, degradedText, ETF_CATEGORY_KEYS,
} from '../src/multi-asset-view.js';

const watch = [
  {symbol: 'sh600519', sector: 'PCB', quote: {change_pct: 3.2}},
  {symbol: 'sz000001', sector: 'PCB', quote: {change_pct: null}},
  {symbol: 'sh601318', sector: '', quote: {change_pct: -1.5}},
];
const industries = {sh600519: {name: '白酒'}, sz000001: {name: '银行'}};

test('groupWatchByIndustry groups by industry name and ignores missing change_pct in averages', () => {
  const groups = groupWatchByIndustry(watch, industries);
  assert.deepEqual(groups.map(({name}) => name), ['白酒', '未归类行业', '银行']);
  assert.equal(groups[0].average, 3.2);
  assert.equal(groups[1].average, -1.5);
  assert.equal(groups[2].average, null);
});

test('groupWatchBySector falls back to 未分组 for stocks without a sector', () => {
  const groups = groupWatchBySector(watch);
  assert.deepEqual(groups.map(({name}) => name), ['PCB', '未分组']);
  assert.equal(groups[0].stocks.length, 2);
});

test('averageChange returns null when no quote has a finite change_pct', () => {
  assert.equal(averageChange([{quote: {}}, {quote: {change_pct: 'x'}}]), null);
});

test('sortRows keeps numeric nulls last and sorts text with localeCompare', () => {
  const rows = [{name: '乙', price: 2}, {name: '甲', price: null}, {name: '丙', price: 1}];
  assert.deepEqual(sortRows(rows, 'price', 'desc').map(({name}) => name), ['乙', '丙', '甲']);
  assert.deepEqual(sortRows(rows, 'name', 'asc').map(({name}) => name), ['丙', '乙', '甲']);
});

test('sortBoards delegates to numeric sorting with direction', () => {
  const rows = [{change_pct: 1}, {change_pct: 5}, {change_pct: null}];
  assert.deepEqual(sortBoards(rows, 'change_pct', 'desc').map(({change_pct}) => change_pct), [5, 1, null]);
});

test('formatFuturesChange states the prev-settle basis and sign', () => {
  assert.equal(formatFuturesChange({change_pct: 2.5, change_basis: 'prev_settle'}), '较昨结算 +2.50%');
  assert.equal(formatFuturesChange({change_pct: -0.4, change_basis: 'prev_close'}), '较前收 -0.40%');
  assert.equal(formatFuturesChange({}), '—');
});

test('formatCryptoPrice uses quote_currency and formatCommodityPrice appends unit_label', () => {
  assert.equal(formatCryptoPrice({price: 95000.12345, quote_currency: 'USDT'}), '95,000.1235 USDT');
  assert.equal(formatCryptoPrice({price: 100}), '100');
  assert.equal(formatCommodityPrice({price: 2650.5, unit_label: '美元/盎司'}), '2,650.5 美元/盎司');
});

test('upperCode uppercases ETF/crypto codes and keeps mainland display format', () => {
  assert.equal(upperCode('510300.SH'), '510300.SH');
  assert.equal(upperCode('btc-usdt'), 'BTC-USDT');
  assert.equal(upperCode('sh600519'), '600519.SH');
  assert.equal(upperCode(null), '—');
});

test('sourcesComparisonRows maps available and failed sources with deviation text', () => {
  const detail = {sources_comparison: [
    {name: 'Binance', available: true, price: 95000, deviation_pct: 0.12},
    {name: 'Coinbase', available: false, reason: '接口超时'},
  ]};
  const rows = sourcesComparisonRows(detail);
  assert.equal(rows[0].deviation, '+0.12%');
  assert.equal(rows[1].available, false);
  assert.equal(rows[1].reason, '接口超时');
});

test('linkageSpreadText formats the signed spread percentage', () => {
  assert.equal(linkageSpreadText({link_spread_pct: -1.25}), '内外盘联动差 -1.25 个百分点');
  assert.equal(linkageSpreadText({}), '联动差暂不可计算');
});

test('breadthRatio computes up/flat/down shares from traded counts', () => {
  const ratio = breadthRatio({traded: 100, up: 40, flat: 10, down: 50});
  assert.deepEqual(ratio, {up: 0.4, flat: 0.1, down: 0.5});
  assert.deepEqual(breadthRatio({}), {up: 0, flat: 0, down: 0});
});

test('assetListColumns provides class-specific columns', () => {
  assert.ok(assetListColumns('etf').some(({key}) => key === 'category_label'));
  assert.ok(assetListColumns('futures').some(({key}) => key === 'open_interest'));
  assert.ok(assetListColumns('crypto').some(({key}) => key === 'quote_currency'));
  assert.ok(assetListColumns('commodity').some(({key}) => key === 'unit_label'));
});
test('futures scope buttons map to backend category params and package stages subpackages', async () => {
  const {readFileSync} = await import('node:fs');
  const tpl = readFileSync(new URL('../src/template-overview.js', import.meta.url), 'utf8');
  const view = readFileSync(new URL('../src/observatory-view.js', import.meta.url), 'utf8');
  const pkg = readFileSync(new URL('../../../scripts/package_macos_embedded.sh', import.meta.url), 'utf8');
  assert.ok(tpl.includes('data-scope="contracts"'));
  assert.ok(tpl.includes('data-scope="international"'));
  assert.ok(view.includes("cls === 'futures' ? futuresScope : assetCategory"));
  assert.ok(pkg.includes('$pkg_dir/__init__.py'));
});

test('degradedText formats adapter objects and strings without [object Object]', () => {
  assert.equal(degradedText([]), '');
  assert.equal(degradedText(undefined), '');
  const text = degradedText([
    {adapter: 'eastmoney', reason: 'RemoteProtocolError', scope: 'asset_list'},
    {adapter: 'tencent'},
    'custom note',
  ]);
  assert.equal(text, '东方财富（连接中断）、腾讯财经、custom note');
  assert.ok(!text.includes('[object Object]'));
});

test('template keeps panel chrome outside dynamic body containers and aligns ETF categories', async () => {
  const {readFileSync} = await import('node:fs');
  const tpl = (await import('../src/template-overview.js')).overviewTemplate;
  const view = readFileSync(new URL('../src/observatory-view.js', import.meta.url), 'utf8');
  for (const id of ['observatory-breadth', 'observatory-watch-groups', 'observatory-boards', 'observatory-members',
    'asset-list-etf', 'asset-list-futures', 'asset-list-crypto', 'asset-list-commodity']) {
    assert.ok(tpl.includes(`id="${id}-body"`), `missing ${id}-body container`);
  }
  assert.ok(!view.includes("const target = $('observatory-boards');"));
  assert.ok(!view.includes("const target = $('asset-list-' + assetClass);"));
  for (const key of ETF_CATEGORY_KEYS) {
    assert.ok(tpl.includes(`value="${key}"`), `missing ETF category option ${key}`);
  }
  assert.ok(!tpl.includes('value="qdii"'));
  assert.ok(!tpl.includes('value="index"'));
});

test('bootstrap binds observatory module into workspaceModules', async () => {
  const {readFileSync} = await import('node:fs');
  const boot = readFileSync(new URL('../src/bootstrap.js', import.meta.url), 'utf8');
  const bindBlock = boot.slice(boot.indexOf('navigation.bindWorkspaceModules({'), boot.indexOf('navigation.bindWorkspaceModules({') + 900);
  assert.ok(bindBlock.includes('observatory: registry.observatory'));
});

test('navigation.js binds every state.js export it calls (marketFor drill-down regression)', async () => {
  const {readFileSync} = await import('node:fs');
  const nav = readFileSync(new URL('../src/navigation.js', import.meta.url), 'utf8');
  const stateExports = Object.keys(await import('../src/state.js'));
  const importMatches = [...nav.matchAll(/import\s*\{([^}]+)\}\s*from\s*'\.\/state\.js'/g)];
  const bound = new Set(importMatches.flatMap((m) => m[1].split(',').map((s) => s.trim().split(' as ').pop()).filter(Boolean)));
  const missing = stateExports.filter((name) => new RegExp(`(?<![.\\w$])${name}\\s*\\(`).test(nav) && !bound.has(name));
  assert.deepEqual(missing, []);
});
