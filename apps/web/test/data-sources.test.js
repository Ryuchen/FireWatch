import assert from 'node:assert/strict';
import test from 'node:test';

import {
  arbitrationLine, arbitrationRows, calendarLine, channelCaption, coverageBySymbol, coverageIncomplete, coverageLine, coverageWindow,
  feedCaption, healthLine, holeLine, holeRange, providerDelays, providerLabel, providerRows, stateLabel, tradedDays,
} from '../src/data-sources.js';

const coverageRows = [
  {symbol: 'sz002815', basis: 'raw', first: '2023-12-04', last: '2026-12-01', rows: 725, provider: 'tencent', synced_at: '2026-12-02T05:23:09+00:00'},
  {symbol: 'sz002815', basis: 'qfq', first: '2023-12-04', last: '2026-12-01', rows: 725, provider: 'tencent', synced_at: '2026-12-02T05:23:09+00:00'},
  {symbol: 'sh000001', basis: 'raw', first: '2023-12-04', last: '2026-12-01', rows: 725, provider: 'sina', synced_at: '2026-12-02T05:23:10+00:00'},
  {symbol: 'HSI.HK', basis: 'qfq', first: '2023-12-04', last: '2026-12-01', rows: 736, provider: 'yahoo', synced_at: '2026-12-02T05:23:11+00:00'},
];

test('names every provider channel in Chinese', () => {
  assert.equal(providerLabel('tencent'), '腾讯财经');
  assert.equal(providerLabel('sina'), '新浪');
  assert.equal(providerLabel('eastmoney'), '东方财富');
  assert.equal(providerLabel('yahoo'), 'Yahoo Finance');
  assert.equal(providerLabel('edgar'), 'SEC EDGAR');
  assert.equal(providerLabel('cninfo'), '巨潮资讯');
  assert.equal(providerLabel('warehouse'), '本机仓库');
  assert.equal(providerLabel('hkex'), '披露易 HKEXnews');
  assert.equal(providerLabel('csindex'), '中证指数');
  assert.equal(providerLabel('nasdaq'), 'Nasdaq');
  assert.equal(providerLabel(undefined), '未知通道');
  assert.equal(providerLabel('future'), 'future', 'unknown providers stay visible');
});

test('health line reports failures, the last error and the last success', () => {
  assert.equal(healthLine({ok: 1, errors: 0}), '正常');
  assert.equal(healthLine({ok: 1, errors: 3}), '正常 · 累计 3 次失败');
  assert.equal(healthLine({ok: 0, errors: 383, last_error: 'RemoteProtocolError', last_ok: null}),
    '383 次失败 · 最近错误：RemoteProtocolError · 无成功记录');
  assert.equal(healthLine({ok: 0, errors: 1, last_error: null, last_ok: '2026-12-02T06:11:00+00:00'}),
    '1 次失败 · 最近成功 2026-12-02 14:11');
});

test('declared delay belongs to the channel the backend measured', () => {
  const detail = {sz000001: {primary: 'tencent', secondary: 'sina', delay_seconds: 0},
    sz002815: {primary: 'tencent', secondary: 'sina', delay_seconds: 0}};
  assert.equal(providerDelays(detail, 'sina'), '声明延迟 0 秒');
  assert.equal(providerDelays(detail, 'tencent'), '', 'the primary is not credited when a secondary carries the delay');
  assert.equal(providerDelays({sh000001: {primary: 'eastmoney', secondary: null, delay_seconds: 30}}, 'eastmoney'),
    '声明延迟 30 秒');
  assert.equal(providerDelays({sh000001: {primary: 'eastmoney', secondary: null, delay_seconds: null}}, 'eastmoney'), '');
  assert.equal(providerDelays({}, 'sina'), '');
});

test('lists every declared provider, including ones without a health record', () => {
  const rows = providerRows(
    [{provider: 'tencent', ok: 1, errors: 0}, {provider: 'eastmoney', ok: 0, errors: 434, last_error: 'RemoteProtocolError'}],
    {sh000001: {primary: 'tencent', secondary: 'sina', delay_seconds: 0}});
  assert.deepEqual(rows.map((row) => row.provider),
    ['tencent', 'sina', 'eastmoney', 'yahoo', 'edgar', 'cninfo', 'warehouse', 'hkex', 'csindex', 'nasdaq']);
  assert.equal(rows.find((row) => row.provider === 'sina').text, '后端本轮没有该通道的健康记录');
  assert.equal(rows.find((row) => row.provider === 'sina').warning, false, 'a missing record is not a failure');
  assert.equal(rows.find((row) => row.provider === 'tencent').text, '正常');
  assert.equal(rows.find((row) => row.provider === 'eastmoney').text,
    '434 次失败 · 最近错误：RemoteProtocolError · 无成功记录');
  assert.equal(rows.find((row) => row.provider === 'eastmoney').warning, true);
  const extra = providerRows([{provider: 'wind', ok: 1, errors: 0}], {});
  assert.equal(extra.at(-1).provider, 'wind', 'providers the backend added stay visible');
  assert.equal(providerRows(undefined, undefined).length, 10);
});

test('the declared delay rides on the provider row that carries it', () => {
  const rows = providerRows([{provider: 'sina', ok: 1, errors: 0}],
    {sh000001: {primary: 'tencent', secondary: 'sina', delay_seconds: 0}});
  assert.equal(rows.find((row) => row.provider === 'sina').text, '正常 · 声明延迟 0 秒');
});

test('channel caption states the backend tolerance and how many symbols disagree', () => {
  assert.equal(channelCaption([{state: 'agree'}, {state: 'diverge'}], {diverged: ['sz000001']}),
    '本轮比对 2 个标的 · 分歧阈值 0.50% · 不一致 1 个');
  assert.equal(channelCaption([], {diverged: []}), '本轮比对 0 个标的 · 分歧阈值 0.50% · 不一致 0 个');
  assert.equal(channelCaption([], undefined), '实时通道端点不可用 · 未读取本轮仲裁');
});

test('coverage groups raw and qfq per symbol and flags missing bases', () => {
  const entries = coverageBySymbol(coverageRows);
  assert.deepEqual(entries.map((entry) => entry.symbol), ['HSI.HK', 'sh000001', 'sz002815']);
  assert.equal(entries.find((entry) => entry.symbol === 'sz002815').raw.rows, 725);
  assert.equal(coverageIncomplete(entries.find((entry) => entry.symbol === 'sz002815')), false);
  assert.equal(coverageIncomplete(entries.find((entry) => entry.symbol === 'sh000001')), true, 'qfq missing');
  assert.equal(coverageIncomplete(entries.find((entry) => entry.symbol === 'HSI.HK')), true, 'raw missing');
  assert.equal(coverageLine(entries.find((entry) => entry.symbol === 'sz002815')),
    '前复权 2023-12-04 → 2026-12-01 · 725 根 · 不复权 2023-12-04 → 2026-12-01 · 725 根 · 腾讯财经 · 最近同步 2026-12-02 13:23');
  assert.equal(coverageLine(entries.find((entry) => entry.symbol === 'sh000001')),
    '前复权缺失 · 不复权 2023-12-04 → 2026-12-01 · 725 根 · 新浪 · 最近同步 2026-12-02 13:23');
  assert.deepEqual(coverageBySymbol([]), []);
  assert.deepEqual(coverageBySymbol([{basis: 'raw'}]), [], 'rows without a symbol are ignored');
});

test('coverage window uses the stored claim, not today', () => {
  assert.deepEqual(coverageWindow(coverageRows), {start: '2023-12-04', end: '2026-12-01'});
  const today = new Date('2026-12-02T06:00:00+00:00');
  assert.deepEqual(coverageWindow([], today), {start: '2026-09-03', end: '2026-12-02'});
  assert.deepEqual(coverageWindow(undefined, today), {start: '2026-09-03', end: '2026-12-02'});
});

test('hole ranges accept the tuple shape the backend serialises', () => {
  assert.deepEqual(holeRange(['2026-10-01', '2026-10-07']), {from: '2026-10-01', to: '2026-10-07'});
  assert.deepEqual(holeRange({from: '2026-10-01T00:00:00', to: '2026-10-07T00:00:00'}), {from: '2026-10-01', to: '2026-10-07'});
  assert.equal(holeRange(null), null);
  assert.equal(holeRange(['2026-10-01']), null);
  assert.equal(holeLine(['2026-10-01', '2026-10-07']), '2026-10-01 → 2026-10-07 · 5 个工作日无 bar');
  assert.equal(holeLine(null), '');
  assert.equal(tradedDays('2026-10-05', '2026-10-06'), 2, 'weekends are not trading days');
});

test('calendar line names the market and detects a whole-range hole', () => {
  const cn = calendarLine({market: 'CN', reference: 'sh000001', start: '2026-09-01', end: '2026-12-02',
    open_days: ['2026-09-01', '2026-09-02', '2026-09-03'], holes: [['2026-10-01', '2026-10-07']]});
  assert.equal(cn.name, 'A 股');
  assert.equal(cn.head, 'A 股 · 基准 sh000001 · 区间 2026-09-01 → 2026-12-02 · 交易日 3');
  assert.deepEqual(cn.holes, ['2026-10-01 → 2026-10-07 · 5 个工作日无 bar']);
  assert.equal(cn.wholeRange, false);
  const us = calendarLine({market: 'US', reference: 'IXIC', start: '2026-09-01', end: '2026-12-02', open_days: [],
    holes: [['2026-09-01', '2026-12-02']]});
  assert.equal(us.name, '美股');
  assert.equal(us.wholeRange, true, 'no backfilled history reads as a whole-range hole');
  assert.equal(calendarLine({market: 'HK', reference: 'HSI.HK', start: '2026-09-01', end: '2026-12-02',
    open_days: ['2026-09-01'], holes: []}).holes.length, 0);
});

test('arbitration merges stored agreements with this round of feed detail', () => {
  const rows = arbitrationRows(
    [{symbol: 'sz002815', primary: 'tencent', secondary: 'sina', diff_pct: 0.0, state: 'agree', checked_at: '2026-12-02T05:23:10+00:00'},
      {symbol: 'sh000001', primary: 'eastmoney', secondary: null, diff_pct: 0.0, state: 'single_channel', checked_at: null}],
    {sz002815: {primary: 'sina', secondary: 'eastmoney', diff_pct: 0.409, state: 'diverge'},
      '0700.HK': {primary: 'tencent', secondary: null, diff_pct: null, state: 'unavailable'}});
  assert.deepEqual(rows.map((row) => row.symbol), ['0700.HK', 'sh000001', 'sz002815']);
  assert.equal(rows.find((row) => row.symbol === 'sz002815').fresh, true, 'the fresher feed round wins');
  assert.equal(rows.find((row) => row.symbol === 'sh000001').fresh, false);
  assert.equal(arbitrationLine(rows.find((row) => row.symbol === 'sz002815')),
    '新浪 ↔ 东方财富 · 差异 0.41% · 不一致 · 本轮实时');
  assert.equal(arbitrationLine(rows.find((row) => row.symbol === 'sh000001')), '东方财富 · 只有单通道');
  assert.equal(arbitrationLine(rows.find((row) => row.symbol === '0700.HK')),
    '腾讯财经 · 备源不可用 · 本轮实时');
  assert.equal(stateLabel('agree'), '一致');
  assert.equal(stateLabel('diverge'), '不一致');
  assert.equal(stateLabel('single_channel'), '只有单通道');
  assert.equal(stateLabel('unavailable'), '备源不可用');
  assert.equal(stateLabel(undefined), '待核验');
});

test('feed caption counts watched symbols and real live channels', () => {
  assert.equal(feedCaption({rounds: 9, watched: ['sh000001', 'sz002815'], checked: 10, live: {sh000001: null, sz002815: '2026-12-02T06:00:00+00:00'}}),
    '仲裁轮次 9 · 观察 2 个标的 · 已比对 10 个 · 有实时通道 1 个（大陆 A 股没有 r_ 流式码，null 不是故障）');
  assert.equal(feedCaption({rounds: 0, watched: 11, checked: 0, live: {}}),
    '仲裁轮次 0 · 观察 11 个标的 · 已比对 0 个 · 有实时通道 0 个（大陆 A 股没有 r_ 流式码，null 不是故障）');
  assert.equal(feedCaption(undefined), '仲裁轮次 0 · 观察 0 个标的 · 已比对 0 个 · 有实时通道 0 个（大陆 A 股没有 r_ 流式码，null 不是故障）');
});
