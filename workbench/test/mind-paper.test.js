import assert from 'node:assert/strict';
import test from 'node:test';
import {buildMindMap, mindScope} from '../src/mind-state.js';
import {markedPortfolio, paperQuoteInput} from '../src/paper-state.js';

test('uses account-scoped original runs, preserves branches, and keeps the real follow-up parent', () => {
  const stock = 'sz002815';
  const branch = {id: 'branch:hypothesis', kind: 'thesis', parent: 'stock:' + stock, title: '需求验证'};
  const account = {id: 'study', name: '研究', stocks: [], mapBranches: [branch]};
  const followup = {id: 'read', role: 'assistant', status: 'done', content: '证据一', mindParent: branch.id,
    resolvedSymbols: [stock], completedAt: '2026-11-27T15:30:00+08:00'};
  const threads = [{account: account.id, turns: [{role: 'user', content: '核对订单'}, followup]},
    {account: 'another', turns: [{...followup, id: 'private'}]}];
  const map = buildMindMap(account, threads, {PCB: [{symbol: stock, name: '崇达技术'}]});
  assert.equal(map.nodes.get('stock:' + stock).parent, 'sector:PCB');
  assert.equal(map.nodes.get(branch.id).parent, 'stock:' + stock);
  assert.equal(map.nodes.get('run:read').parent, branch.id);
  assert.equal(map.nodes.get('run:read').run.turn, followup);
  assert.deepEqual(mindScope(map.nodes.get(branch.id), map.nodes), {symbols: [stock]});
  assert.deepEqual(map.related.get(stock), ['run:read']);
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
  assert.equal(tree.nodes.get('run:a2').parent, 'run:a1');
  assert.equal(tree.nodes.get('run:a2').run.thread, thread);
  assert.equal(tree.nodes.get('run:a2').run.question, '继续核验');
  assert.deepEqual([...tree.sources.get('stock:AAPL')].map(run => run.turn.id).sort(), ['a1', 'a2']);
});
