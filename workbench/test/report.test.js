import assert from 'node:assert/strict';
import test from 'node:test';
import {reportSource, safeReportLink} from '../src/report-format.js';
import {inferMarkdownColumn, markdown, reportTitle} from '../src/markdown-view.js';
import {researchMarkdown, researchRuns} from '../src/research-state.js';
import {archiveDraft, archiveForReport} from '../src/report-archive.js';
import {buildMindMap} from '../src/mind-state.js';

test('presents archived skill research as sections without losing technical values or sources', () => {
  const turn = {mode: 'skill', content: '【吹哨人 A 股选股】\n范围 · PCB\n\n1. 股票 A · 观察候选\n量比 1.52 倍\n'
    + '排除 股票 B · 日期未对齐\n\n复核口径\n• 收盘 > MA5 · https://example.com/a'};
  const source = reportSource(turn);
  assert.match(source, /## 研究摘要/);
  assert.match(source, /### 1\. 股票 A · 观察候选/);
  assert.match(source, /## 未纳入标的/);
  assert.match(source, /## 复核口径/);
  const html = markdown.render(source);
  assert.match(html, /量比 1.52 倍/);
  assert.match(html, /收盘 &gt; MA5/);
  assert.match(html, /href="https:\/\/example\.com\/a"/);
});

test('imports Markdown reports into their own account without altering original export', () => {
  const content = '# **财报复核**\n\n| 口径 | 值 |\n| --- | ---: |\n| 量比 | 1.75 |\n';
  const title = reportTitle(content, 'sample.md');
  assert.equal(title, '财报复核');
  assert.equal(reportTitle('仅有正文', '样本.md'), '样本');
  const report = {id: 'md', account: 'first', title, reportFile: 'sample.md', content};
  assert.equal(researchRuns([], 'second', [report]).length, 0);
  const [run] = researchRuns([], 'first', [report]);
  assert.equal(run.turn, report);
  assert.equal(researchMarkdown(run), content);
  assert.match(markdown.render(content), /<th[^>]*class="md-align-right"/);
});

test('renders text and approved links without embedding raw markup or remote images', () => {
  const content = '# 报告\n\n<iframe src="https://example.com">内容</iframe>\n\n'
    + '![项目图](https://example.com/project.png) [拒绝](javascript:blocked) [跳转](#摘要)';
  const html = markdown.render(content);
  assert.doesNotMatch(html, /<(?:iframe|img)\b/i);
  assert.doesNotMatch(html, /href="javascript:/i);
  assert.match(html, /<a href="https:\/\/example\.com\/project.png">项目图<\/a>/);
  assert.match(html, /href="#/);
  assert.equal(safeReportLink('file:///report.md'), null);
  assert.equal(safeReportLink('//example.com'), null);
  assert.equal(safeReportLink('https://name@example.com'), null);
});

test('archives a Markdown report across sectors and stocks without duplicating its graph node', () => {
  const report = {id: 'one', account: 'desk', reportFile: 'board.md', title: '行业调研',
    content: '板块：PCB、算力服务器\n\n崇达技术 002815.SZ、0700.HK\n\n| 股票代码 | 名称 |\n| --- | --- |\n| AAPL | 苹果 |\nhttps://example.com/600391'};
  const account = {id: 'desk', name: '研究', stocks: []};
  const catalog = {PCB: [{symbol: 'sz002815', name: '崇达技术'}]};
  const archive = archiveForReport(report, account.stocks, catalog);
  assert.deepEqual(archive, {sectors: ['PCB', '算力服务器'], symbols: ['sz002815', '0700.HK', 'AAPL']});
  const graph = buildMindMap(account, [], catalog, [{...report, archive}]);
  assert.deepEqual(graph.neighbors.get('run:one').map(n => n.id).sort(),
    ['sector:PCB', 'sector:算力服务器', 'stock:0700.HK', 'stock:AAPL', 'stock:sz002815']);
  assert.equal(graph.nodes.get('run:one').run.turn.content, report.content);
  assert.deepEqual(archiveDraft('半导体封测, 封测', '0700.HK，错误'), {
    sectors: ['封测'], symbols: ['0700.HK'], invalid: ['错误'], invalidSectors: [],
  });
});

test('infers report sort types without interpreting mixed units or local time zones', () => {
  assert.deepEqual(inferMarkdownColumn(['+2.01%', '—', '−1.35%']), {type: 'number', values: [2.01, null, -1.35]});
  assert.deepEqual(inferMarkdownColumn(['¥1,100.30', '￥-2.20', '暂无']), {type: 'number', values: [1100.30, -2.20, null]});
  assert.deepEqual(inferMarkdownColumn(['000001', '600001']), {type: 'text', values: ['000001', '600001']});
  assert.equal(inferMarkdownColumn(['700万', '2亿']), null);
  assert.equal(inferMarkdownColumn(['20 CNY', '3 HKD']), null);
  assert.equal(inferMarkdownColumn(['2026-12-03 08:00', '2026-12-03T01:00Z']), null);
  const a = '2026-12-03T08:00:00+08:00', b = '2026-12-03T01:00:00Z';
  assert.deepEqual(inferMarkdownColumn([a, b]), {type: 'date', values: [Date.parse(a), Date.parse(b)]});
  assert.deepEqual(inferMarkdownColumn(['2026/02/28', '2026-02-31']),
    {type: 'text', values: ['2026/02/28', '2026-02-31']});
});
