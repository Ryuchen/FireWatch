import assert from 'node:assert/strict';
import test from 'node:test';
import {
  loadWorkspace, marketFor, normalizeTicker, resolveScope, storageKey, trendRows, evidenceUrl,
} from '../src/state.js';

test('keeps prior research accounts and restores a selected thread and its feed settings', () => {
  const accounts = [{id: 'legacy', name: null, stocks: [{symbol: 'AAPL'}]}];
  const data = new Map([['flutter.research_accounts_v1', JSON.stringify(JSON.stringify({accounts, active: 'legacy'}))]]);
  const storage = {getItem: (key) => data.get(key) ?? null};
  const migrated = loadWorkspace(storage);
  assert.equal(migrated.active, 'legacy');
  assert.equal(migrated.accounts[0].stocks[0].sector, '');
  data.set(storageKey, JSON.stringify({
    ...migrated, sources: {interval: 5, daily: false},
    threads: [{id: 'one', account: 'legacy', symbols: ['AAPL'], turns: [{status: 'running'}]}],
    activeThreads: {legacy: 'one'},
  }));
  const restored = loadWorkspace(storage);
  assert.equal(restored.sources.provider, 'tencent');
  assert.equal(restored.sources.interval, 5);
  assert.equal(restored.sources.daily, false);
  assert.equal(restored.threads[0].turns[0].status, 'interrupted');
  assert.deepEqual(resolveScope('auto', restored.accounts[0], restored.threads[0], {}), {symbols: ['AAPL'], follow_up: true});
});

test('keeps sector rankings within the latest trading date', () => {
  const sample = ['A', 'B', 'C'].map((symbol) => ({symbol}));
  const quotes = new Map([
    ['A', {as_of: '2026-11-26T09:00:00Z', change_pct: 18}],
    ['B', {as_of: '2026-11-27T09:00:00Z', change_pct: -7}],
    ['C', {as_of: '2026-11-27T09:00:00Z', change_pct: 2}],
  ]);
  const ranked = trendRows(sample, quotes);
  assert.equal(ranked.date, '2026-11-27');
  assert.deepEqual(ranked.rows.map((item) => item.symbol), ['B', 'C']);
});

test('preserves the six market identities and prioritizes each market in portfolio research', () => {
  const symbols = ['600519.SH', 'T', '0700.HK', '285a.t', '005930.ks', 'd05.si'].map(normalizeTicker);
  assert.deepEqual(symbols, ['sh600519', 'T', '0700.HK', '285A.T', '005930.KS', 'D05.SI']);
  assert.deepEqual(symbols.map(marketFor), ['CN', 'US', 'HK', 'JP', 'KR', 'SG']);
  const account = {portfolios: [{id: 'mixed', stocks: ['AAPL', ...symbols].map((symbol) => ({symbol}))}]};
  assert.deepEqual(resolveScope('portfolio:mixed', account, null, {}).symbols,
    ['AAPL', 'sh600519', '0700.HK', '285A.T', '005930.KS', 'D05.SI', 'T']);
});

test('distinguishes a filtered watchlist from the full built-in sector sample', () => {
  const account = {stocks: [{symbol: 'sz002815', sector: 'PCB'}, {symbol: 'AAPL', sector: ''}]};
  const catalog = {PCB: [{symbol: 'sz002815'}, {symbol: 'sz002463'}]};
  assert.deepEqual(resolveScope('watch-sector:PCB', account, null, catalog), {watch_sector: 'PCB', symbols: ['sz002815']});
  assert.deepEqual(resolveScope('watch-sector:', account, null, catalog), {watch_sector: '', symbols: ['AAPL']});
  assert.deepEqual(resolveScope('watch-sector:封测', account, null, catalog), {watch_sector: '封测', symbols: []});
  assert.deepEqual(resolveScope('sector:PCB', account, null, catalog), {sector: 'PCB', symbols: ['sz002815', 'sz002463']});
});

test('normalizes cross-market symbols and limits links to known online and imported document sources', () => {
  assert.equal(normalizeTicker(' 700.hk '), '0700.HK');
  assert.equal(normalizeTicker('920001'), 'bj920001');
  assert.equal(normalizeTicker('sz600839'), null);
  assert.equal(evidenceUrl('https://qt.gtimg.cn/q=usAAPL'), 'https://qt.gtimg.cn/q=usAAPL');
  assert.equal(evidenceUrl('https://qt.gtimg.cn.example.com/'), null);
  const disclosure = {provider: 'dataset', channel: 'contract'};
  assert.equal(evidenceUrl('https://issuer.example/filing', disclosure), 'https://issuer.example/filing');
  assert.equal(evidenceUrl('https://foo:bar@issuer.example/filing', disclosure), null);
  assert.equal(evidenceUrl('javascript:alert(1)', disclosure), null);
  assert.equal(evidenceUrl('https://issuer.example/filing', {provider: 'dataset', channel: 'daily'}), null);
});

test('restores account-owned mixed portfolios and prioritizes a representative of each market', () => {
  const accounts = [
    {id: 'first', name: '一', stocks: [], portfolios: [{id: 'mixed', name: '组合', stocks: [
      {symbol: '600519.SH', name: '贵州茅台'}, {symbol: '000858.SZ', name: '五粮液'},
      {symbol: '700.HK', name: '腾讯控股'}, {symbol: 'AAPL', name: '苹果'}, {symbol: '0700.HK'}, {symbol: 'invalid ticker'},
    ]}]},
    {id: 'second', name: '二', stocks: []},
  ];
  const restored = loadWorkspace({getItem: () => JSON.stringify({accounts, active: 'first'})});
  assert.equal(restored.accounts[0].portfolios[0].stocks.length, 4);
  assert.deepEqual(resolveScope('portfolio:mixed', restored.accounts[0], null, {}),
    {symbols: ['sh600519', '0700.HK', 'AAPL', 'sz000858']});
  assert.deepEqual(resolveScope('portfolio:mixed', restored.accounts[1], null, {}), {symbols: []});
});
