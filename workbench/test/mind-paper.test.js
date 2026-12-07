import assert from 'node:assert/strict';
import test from 'node:test';
import {buildMindMap} from '../src/mind-state.js';
import {mindPositions} from '../src/mind-layout.js';
import {accountPnl, markedPortfolio, paperFillEstimate, paperQuoteInput} from '../src/paper-state.js';

test('previews virtual fills in cents, rounding gross before fees', () => {
  assert.deepEqual(paperFillEstimate('18.81', '100', '5', 'buy', {}), {gross: 188100, fees: 500, net: 188600});
  assert.deepEqual(paperFillEstimate('18.81', '100', '5', 'sell', {}), {gross: 188100, fees: 500, net: 187600});
  assert.deepEqual(paperFillEstimate('1.0050', '1', '', 'buy', {}), {gross: 101, fees: 0, net: 101});
  const broker = {buy_bps: 2.5, sell_bps: 10, minimum: 100};
  assert.deepEqual(paperFillEstimate('18.81', '100', '', 'buy', broker), {gross: 188100, fees: 100, net: 188200});
  assert.deepEqual(paperFillEstimate('18.81', '100', '', 'sell', broker), {gross: 188100, fees: 188, net: 187912});
  assert.equal(paperFillEstimate('', '100', '0', 'buy', {}), null);
});

test('uses account-scoped original runs, preserves branches, and keeps the real follow-up parent', () => {
  const stock = 'sz002815';
  const branch = {id: 'branch:hypothesis', kind: 'thesis', parent: 'stock:' + stock, title: '需求验证'};
  const account = {id: 'study', name: '研究', stocks: [], mapBranches: [branch]};
  const followup = {id: 'read', role: 'assistant', status: 'done', content: '证据一', mindParent: branch.id,
    resolvedSymbols: [stock], completedAt: '2026-11-27T15:30:00+08:00'};
  const threads = [{account: account.id, turns: [{role: 'user', content: '核对订单'}, followup]},
    {account: 'another', turns: [{...followup, id: 'private'}]}];
  const map = buildMindMap(account, threads, {PCB: [{symbol: stock, name: '崇达技术'}]});
  assert.equal(map.nodes.has('root'), false);
  assert.equal(map.nodes.has('sector:PCB'), false);
  assert.deepEqual(map.neighbors.get(branch.id).map(n => n.id).sort(), ['run:read', 'stock:' + stock]);
  assert.equal(map.nodes.get('run:read').run.turn, followup);
  assert.deepEqual(map.nodes.get(branch.id).symbols, [stock]);
  assert.equal(map.nodes.has('run:private'), false);
});

test('keeps currencies and same-exchange trading dates separate in paper valuations', () => {
  const positions = [
    {symbol: 'AAPL', currency: 'USD', quantity: 10, basis: 9000},
    {symbol: 'NVDA', currency: 'USD', quantity: 1, basis: 5000},
    {symbol: 'GOOGL', currency: 'USD', quantity: 1, basis: 5000},
    {symbol: 'sz002815', currency: 'CNY', quantity: 100, basis: 50000},
  ];
  const quotes = new Map([
    ['AAPL', {as_of: '2026-11-28T00:30:00Z', price: 10, previous_close: 9, currency: 'USD'}],
    ['NVDA', {as_of: '2026-11-26T19:00:00Z', price: 80, previous_close: 79, currency: 'USD'}],
    ['sz002815', {as_of: '2026-11-27T07:00:00Z', price: 6, previous_close: 5.5, currency: 'CNY'}],
  ]);
  const {totals, bySymbol} = markedPortfolio(positions, quotes);
  assert.deepEqual(totals.get('USD'), {count: 3, coverage: 2, dailyCoverage: 1, date: '2026-11-27',
    value: 18000, unrealized: 4000, daily: 1000});
  assert.equal(totals.get('CNY').daily, 5000);
  assert.equal(bySymbol.get('GOOGL').value, null);
});

test('autofills only a usable quote for the active security and preserves its provenance', () => {
  const symbol = 'sz002815';
  const quote = {symbol, source: 'tencent', currency: 'CNY', price: 16.79, as_of: '2026-11-27T07:00:00Z', stale: true};
  assert.deepEqual(paperQuoteInput(symbol, quote), {price: '16.79', at: quote.as_of, stale: true});
  assert.equal(paperQuoteInput('sz002463', quote), null);
  assert.equal(paperQuoteInput(symbol, {...quote, currency: 'USD'}), null);
  assert.equal(paperQuoteInput(symbol, {...quote, price: 16.78901}), null);
  assert.equal(paperQuoteInput(symbol, {...quote, as_of: ''}), null);
});

test('threads link successive answers, including interrupted turns, and keep original sources', () => {
  const account = {id: 'desk', name: 'Desk', stocks: []};
  const turns = [
    {id: 'q1', role: 'user', content: '初次核验'},
    {id: 'a1', role: 'assistant', content: '原始证据', status: 'done', resolvedSymbols: ['AAPL']},
    {id: 'q2', role: 'user', content: '继续核验'},
    {id: 'a2', role: 'assistant', content: '', status: 'interrupted'},
  ];
  const thread = {id: 'thread', account: account.id, turns};
  const tree = buildMindMap(account, [thread], {});
  assert.ok(tree.links.some(({from, to}) => from === 'run:a1' && to === 'run:a2'));
  assert.equal(tree.nodes.get('run:a2').run.thread, thread);
  assert.equal(tree.nodes.get('run:a2').run.question, '继续核验');
  assert.deepEqual([...tree.sources.get('stock:AAPL')].map(run => run.turn.id).sort(), ['a1']);
});

test('restores indexed citations to individual account turns, preserving repeated uses across rounds', async () => {
  const {restoreReportCitations, linkedCitations} = await import('../src/report-citations.js');
  const row = {id: '0123456789abcdef01234567', title: 'First report', institution: 'Institution', url: 'https://example.org/report'};
  const turns = [
    {role: 'user', content: '复核 [[report:' + row.id + ']]'},
    {role: 'assistant', id: 'a', resolvedSymbols: ['AAPL'], status: 'done', content: '### 机构研报索引引用\n\n- [First report](<' + row.url + '>) · Institution'},
    {role: 'user', content: '/reports'},
    {role: 'assistant', id: 'b', resolvedSymbols: ['AAPL'], status: 'done', content: '### Institutional report references\n\n- [First report](<' + row.url + '>) · Institution'},
    {role: 'user', content: '继续'},
    {role: 'assistant', id: 'c', status: 'done', content: '普通链接 [First report](<' + row.url + '>)'},
  ];
  const foreignTurns = structuredClone(turns);
  const threads = [{id: 'thread', account: 'desk', turns}, {id: 'other', account: 'other', turns: foreignTurns}];
  assert.ok(await restoreReportCitations(threads, 'desk', async keys => {
    assert.deepEqual(keys, [row.id, row.url]);
    return [row];
  }));
  const tree = buildMindMap({id: 'desk', name: 'Desk', stocks: []}, threads, {});
  const links = linkedCitations(tree.sources.get('stock:AAPL'));
  assert.deepEqual(links.map(ref => [ref.run.round, ref.run.turn.id, ref.row.id]).sort(), [[1, 'a', row.id], [2, 'b', row.id]]);
  assert.equal(foreignTurns[1].reportCitations, undefined);
  assert.equal(turns[5].reportCitations, undefined);
  assert.equal(await restoreReportCitations(threads, 'desk', () => assert.fail('Already restored')), false);
});

test('shares citations across threads, traces findings to their round and omits unstudied stocks', () => {
  const account = {id: 'desk', stocks: [{symbol: 'NVDA'}, {symbol: 'AAPL'}]};
  const row = {id: 'paper', title: 'Orders', url: 'https://example.org/orders', institution: 'R'};
  const thread = (id, symbol) => ({id, account: 'desk', turns: [{role: 'user', content: '订单是否改善？'},
    {id, role: 'assistant', status: 'done', resolvedSymbols: [symbol], reportCitations: [row],
      content: '## 背景\n样本数据\n## 核心结论\n订单回升，回款仍待验证。\n**风险：** 库存增加。'}]});
  const threads = [thread('a', 'AAPL'), thread('b', 'AAPL'), thread('c', 'sz002815')];
  const graph = buildMindMap(account, threads, {}, [], s => s === 'AAPL', 'US');
  assert.equal(graph.nodes.has('stock:NVDA'), false);
  assert.equal(graph.nodes.has('run:c'), false);
  assert.equal(graph.nodes.get('run:a').summary, '订单回升，回款仍待验证。');
  assert.deepEqual([...graph.sources.get('report:paper')].map(r => r.turn.id).sort(), ['a','b']);
  assert.equal(graph.neighbors.get('stock:AAPL').length, 2);
  const risk = [...graph.nodes.values()].find(n => n.kind === 'risk');
  assert.equal(risk.title, '库存增加。');
  assert.equal([...graph.sources.get(risk.id)][0].round, 1);
  const p = mindPositions(graph, {'run:a': {x: 15, y: -60}});
  assert.deepEqual(p.get('run:a'), {x: 15, y: -60});
  assert.equal(p.size, graph.nodes.size);
  assert.equal(buildMindMap(account, [], {}).nodes.size, 0);
});

test('displays the screening shortlist and preserves the entire review scope on its original round', () => {
  const rows = ['AAPL','NVDA','GOOG','TSLA','MSFT'].map((symbol, i) => ({
    symbol, state: 'watch', match: i === 0 ? 'fail' : 'pass',
  }));
  const turn = {id: 'screen', role: 'assistant', content: '候选前 3 · NVDA、GOOG、TSLA', status: 'done',
    artifact: {kind: 'screening', version: 1, selection: {pass: 4}, rows}};
  const account = {id: 'desk', stocks: []};
  const graph = buildMindMap(account, [{account: 'desk', turns: [turn]}], {});
  assert.deepEqual(graph.neighbors.get('run:screen').map(n => n.id), ['stock:NVDA','stock:GOOG','stock:TSLA']);
  assert.equal(graph.nodes.get('run:screen').symbols.length, 5);
});

test('reads historical text-only stock references and keeps nested manual notes connected', () => {
  const account = {id: 'desk', stocks: [], mapBranches: [
    {id: 'branch:a', kind: 'thesis', parent: 'stock:sz002815', title: '订单'},
    {id: 'branch:b', kind: 'check', parent: 'branch:a', title: '下月再核验'},
  ]};
  const turn = {id: 'old', role: 'assistant', status: 'done', content: '## 一、核心结论\n仍待量能确认。'};
  const threads = [{account: 'desk', turns: [{role: 'user', content: '核对 002815.SZ 的成交量'}, turn]}];
  const graph = buildMindMap(account, threads, {}, [], s => s === 'sz002815', 'CN');
  assert.ok(graph.nodes.has('stock:sz002815'));
  assert.deepEqual(graph.nodes.get('branch:b').symbols, ['sz002815']);
  assert.equal(graph.nodes.get('run:old').summary, '仍待量能确认。');
});

test('market-day P&L values pre-existing shares at the previous close and accounts for fees, exits and income', () => {
  const wallet = {currency: 'CNY', cash: 900000, initial: 950000, net_contributions: 1000000, realized: -25250};
  const holdings = [
    {symbol: 'sh600018', currency: 'CNY', quantity: 70, basis: 70000},
    {symbol: 'sz002815', currency: 'CNY', quantity: 5, basis: 5250},
    {symbol: 'AAPL', currency: 'USD', quantity: 10, basis: 100000},
  ];
  const ledger = {day: '2026-12-03', income: 500, trades: [
    {symbol: 'sh600018', shares: -30, cash: 44300},
    {symbol: 'sz000001', shares: -10, cash: 21000},
    {symbol: 'sz002815', shares: 5, cash: -5250},
    {symbol: 'sz000158', shares: 0, cash: -300},
  ]};
  const quotes = new Map([
    ['sh600018', {currency: 'CNY', price: 14.5, previous_close: 10, as_of: '2026-12-03T03:00:00Z'}],
    ['sz000001', {currency: 'CNY', price: 19, previous_close: 20, as_of: '2026-12-03T02:45:00Z', stale: true}],
    ['sz002815', {currency: 'CNY', price: 12, as_of: '2026-12-03T03:00:00Z'}],
    ['AAPL', {currency: 'USD', price: 400, as_of: '2026-12-03T03:00:00Z'}],
  ]);
  const result = accountPnl(wallet, holdings, ledger, quotes, new Date('2026-12-03T03:01:00Z'));
  assert.equal(result.positions, 2);
  assert.equal(result.equity, 1007500);
  assert.equal(result.unrealized, 32250);
  assert.equal(result.total, 7500);
  assert.equal(result.today, 47750);
  assert.equal(result.todayQuote.as_of, '2026-12-03T02:45:00Z');
});

test('missing previous closes and aged marks leave current-day P&L unavailable', () => {
  const wallet = {currency: 'USD', cash: 250000, initial: 250000, net_contributions: 250000};
  const holdings = [{symbol: 'AAPL', currency: 'USD', quantity: 2, basis: 50000}];
  const clock = new Date('2026-12-03T02:00:00Z');
  const ledger = {day: '2026-12-02', income: 0, trades: []};
  const old = {currency: 'USD', price: 260, previous_close: 250, as_of: '2026-12-01T21:00:00Z'};
  const snapshot = accountPnl(wallet, holdings, ledger, new Map([['AAPL', old]]), clock);
  assert.equal(snapshot.day, '2026-12-02');
  assert.equal(snapshot.unrealized, 2000);
  assert.equal(snapshot.total, 52000);
  assert.equal(snapshot.today, null);
  assert.equal(snapshot.quoteAt, old);
  assert.equal(accountPnl(wallet, holdings, ledger, new Map(), clock).total, null);
  const closeMissing = {...old, previous_close: null, as_of: '2026-12-02T21:00:00Z'};
  const current = accountPnl(wallet, holdings, ledger, new Map([['AAPL', closeMissing]]), clock);
  assert.equal(current.valued, 1);
  assert.equal(current.missing, 1);
  assert.equal(current.today, null);
  assert.equal(accountPnl(wallet, holdings, {...ledger, day: '2026-12-01'}, new Map(), clock).dailyReady, false);
});

test('closed intraday round trip relies on actual fill cash and needs no quote', () => {
  const wallet = {currency: 'CNY', cash: 99900, initial: 100000, net_contributions: 100000};
  const day = {day: '2026-12-03', income: 0, trades: [{symbol: 'sz002815', shares: 0, cash: -100}]};
  const result = accountPnl(wallet, [], day, new Map(), new Date('2026-12-03T03:00:00Z'));
  assert.equal(result.unrealized, 0);
  assert.equal(result.total, -100);
  assert.equal(result.today, -100);
  const oldSnapshot = accountPnl({...wallet, cash: 149900, net_contributions: undefined}, [], day, new Map(), new Date('2026-12-03T03:00:00Z'));
  assert.equal(oldSnapshot.total, null);
  assert.equal(oldSnapshot.today, -100);
});

test('position marks and previous closes use the same whole-value half-up cents as fills', () => {
  const now = new Date('2026-12-03T03:00:00Z');
  const quote = {currency: 'CNY', price: 1.005, previous_close: 1.005, as_of: now.toISOString()};
  const holdings = [{symbol: 'sz002815', currency: 'CNY', quantity: 1, basis: 101}];
  const day = {day: '2026-12-03', income: 0, trades: [{symbol: 'sz002815', shares: 1, cash: -101}]};
  const wallet = {currency: 'CNY', cash: 99899, initial: 100000, net_contributions: 100000};
  const result = accountPnl(wallet, holdings, day, new Map([['sz002815', quote]]), now);
  assert.deepEqual([result.unrealized, result.total, result.today], [0, 0, 0]);
  const higherPrecision = accountPnl(wallet, holdings, day,
    new Map([['sz002815', {...quote, price: 1.004999}]]), now);
  assert.deepEqual([higherPrecision.unrealized, higherPrecision.total, higherPrecision.today], [-1, -1, -1]);

  // Two shares at 1.005 are worth 201 cents together. Selling one at this price
  // leaves one worth 101, and the ledger rounds the sale proceeds to 101.
  const sold = {...day, trades: [{symbol: 'sz002815', shares: -1, cash: 101}]};
  const partial = accountPnl({...wallet, cash: 99900}, [{...holdings[0], basis: 100}], sold,
    new Map([['sz002815', quote]]), now);
  assert.deepEqual([partial.unrealized, partial.total, partial.today], [1, 1, 1]);
});
