import {providerLabel} from './data-sources-view-model.js';
import {makeSortable, setSortValues} from './table-sort.js';
import {number, percent, quantity, sign} from './market-state.js';
import { $ } from './dom.js';

const showAmount = (value) => Number.isFinite(value) ? `${value > 0 ? '+' : ''}${quantity(value)}` : '—';
const showRatio = (value) => Number.isFinite(value) ? `${number(value)}%` : '—';
const financialFields = [
  ['营业收入', 'revenue', quantity], ['营收同比', 'revenue_yoy', percent], ['归母净利润', 'profit', quantity],
  ['净利润同比', 'profit_yoy', percent], ['扣非归母净利润', 'adjusted_profit', quantity],
  ['基本每股收益', 'eps', number], ['净资产收益率', 'roe', showRatio], ['毛利率', 'gross_margin', showRatio],
  ['资产负债率', 'debt_ratio', showRatio], ['每股经营现金流', 'cash_per_share', number],
];
const flowFields = [['主力', 'main'], ['超大单', 'extra_large'], ['大单', 'large'], ['中单', 'medium'], ['小单', 'small']];

export function createCompanyTabs({el, button, table, load, onDisclosures}) {
  const tabList = $('detail-tabs');
  const tabs = [...tabList.querySelectorAll('[data-detail-tab]')];
  const panels = new Map(tabs.map((tab) => [tab.dataset.detailTab, $('detail-panel-' + tab.dataset.detailTab)]));
  const capital = $('detail-capital'), flowContent = $('detail-content-flow'), flowSource = $('detail-source-flow');
  let symbol, request, selected = tabs[0];
  let flowRequest, flowData, marketWindow, flowFrame;
  const loaded = new Set();

  function external(label, url) {
    const link = el('a', 'market-source', label);
    link.href = url;
    link.target = '_blank';
    link.rel = 'noopener noreferrer';
    return link;
  }

  function metrics(fields, className) {
    const list = el('dl', className);
    for (const [label, value, color] of fields) {
      if (value == null) continue;
      const item = el('div');
      const amount = el('dd');
      amount.dataset.sign = sign(color);
      amount.append(value);
      item.append(el('dt', '', label), amount);
      list.append(item);
    }
    return list;
  }

  const tableOrders = new Map();
  function grid(title, headers, types, rows) {
    const result = table(el, title, headers);
    for (const cells of rows) {
      const row = el('tr'), raw = [];
      cells.forEach((cell, index) => {
        const [text, value, signed] = Array.isArray(cell) ? cell : [cell, cell];
        const node = el(index === 0 ? 'th' : 'td', types[index] === 'number' ? 'market-number' : '', text ?? '—');
        if (index === 0) node.scope = 'row';
        node.dataset.sign = sign(signed);
        node.classList.toggle('market-placeholder', text == null || text === '—');
        row.append(node);
        raw.push(value);
      });
      setSortValues(row, raw);
      result.body.append(row);
    }
    if (!tableOrders.has(title)) tableOrders.set(title, {});
    const columns = headers.map((key, index) => ({key, type: types[index]}));
    makeSortable(result.table, columns, tableOrders.get(title));
    return result.scroll;
  }

  const render = {
    profile({profile}, out) {
      if (!profile) return;
      const fields = [
        ['交易所', profile.exchange], ['行业', profile.industry], ['成立日期', profile.founded],
        ['上市日期', profile.listed], ['董事长', profile.chair], ['员工人数', profile.employees == null ? null : quantity(profile.employees)],
        ['总部地址', profile.address], ['官方网站', profile.site ? external(new URL(profile.site).hostname, profile.site) : null],
      ];
      if (profile.name) out.append(el('h3', 'detail-company-name', profile.name));
      if (profile.english_name) out.append(el('p', 'market-caption', profile.english_name));
      if (fields.some(([, value]) => value != null)) out.append(metrics(fields, 'detail-metrics detail-profile-metrics'));
      for (const [title, content] of [['公司简介', profile.description], ['经营范围', profile.business]]) {
        if (content) out.append(el('h3', 'detail-doc-heading', title), el('p', 'detail-company-text', content));
      }
    },
    news({items}, out) {
      if (!items.length) return;
      const list = el('ul', 'company-news-list');
      for (const item of items) {
        const row = el('li');
        row.append(external(item.title, item.url), el('small', '', [item.date.slice(0, 16), item.media].filter(Boolean).join(' · ')));
        list.append(row);
      }
      out.append(list);
    },
    financials({items, provider, fallback, stale, cached_at: saved}, out) {
      if (!items.length) return;
      const latest = items[0];
      if (provider) out.append(el('p', 'market-caption', [
        providerLabel(provider), fallback && '备用数据源', stale && ('本机缓存 · 保存于 ' + saved?.slice(0, 16).replace('T', ' ')),
        provider === 'sina' && '仅展示口径一致的比率，缺失项目请核对财报原件',
      ].filter(Boolean).join(' · ')));
      const available = financialFields.filter(([, field]) => items.some((row) => row[field] != null));
      out.append(el('p', 'market-caption', `${latest.kind} · 截至 ${latest.date}${latest.currency ? ' · ' + latest.currency : ''}`),
        metrics(available.slice(0, 6).map(([label, field, format]) => [label, format(latest[field]),
          field.endsWith('_yoy') ? latest[field] : undefined]), 'detail-metrics detail-filing-metrics'),
        el('h3', 'detail-doc-heading', '各报告期指标'),
        grid('各报告期指标', ['报告期末', '报告', '披露日期', '币种', ...available.map(([label]) => label)],
          ['date', 'text', 'date', 'text', ...available.map(() => 'number')],
          items.map((row) => [row.date, row.kind, row.published, row.currency,
            ...available.map(([, field, format]) => [format(row[field]), row[field], field.endsWith('_yoy') ? row[field] : undefined])])));
    },
    flow({items, currency}, out) {
      const latest = items[0];
      out.append(el('p', 'market-caption', `${latest.date} · ${currency} · 主力净额为超大单与大单净额之和。`),
        metrics(flowFields.map(([label, field]) => [label + '净额', showAmount(latest[field]), latest[field]]),
          'detail-metrics detail-flow-metrics'));
      const days = items.slice().reverse();
      const peak = Math.max(1, ...days.map((row) => Math.abs(row.main)));
      const figure = el('figure', 'detail-flow-figure');
      const bars = el('div', 'detail-flow-bars');
      bars.setAttribute('aria-hidden', 'true');
      for (const {date, main} of days) {
        const column = el('span');
        column.title = `${date} ${showAmount(main)} ${currency}`;
        const bar = el('span');
        bar.dataset.sign = sign(main);
        bar.style.height = Math.abs(main) / peak * 48 + '%';
        column.append(bar);
        bars.append(column);
      }
      const axis = el('div', 'detail-flow-axis');
      axis.append(el('span', '', days[0].date), el('span', '', latest.date));
      figure.append(el('figcaption', '', '主力净额 · ' + days.length + ' 个交易日'), bars, axis);
      const details = el('details', 'detail-history');
      details.open = flowContent.querySelector('details')?.open ?? false;
      const summary = el('summary', '', '查看日度资金明细');
      summary.append(el('span', '', `${days.length} 个交易日`));
      details.append(summary, grid('日度资金流向', ['交易日', '主力净额', '主力净占比', '超大单净额', '大单净额', '中单净额', '小单净额'],
        ['date', 'number', 'number', 'number', 'number', 'number', 'number'],
        items.map((row) => [row.date, [showAmount(row.main), row.main, row.main], [percent(row.ratios.main), row.ratios.main, row.ratios.main],
          ...flowFields.slice(1).map(([, field]) => [showAmount(row[field]), row[field], row[field]])])));
      out.append(figure, details);
    },
    holders(result, out) {
      if (result.counts?.length) {
        out.append(el('h3', 'detail-doc-heading', '股东户数'),
          grid('股东户数', ['统计日期', '股东户数', '较上期', '户均流通股'],
            ['date', 'number', 'number', 'number'],
            result.counts.map((row) => [row.date, [quantity(row.count), row.count], [percent(row.change_pct), row.change_pct, row.change_pct],
              [quantity(row.average_shares), row.average_shares]])));
      }
      if (result.institutional_history?.length) {
        out.append(el('h3', 'detail-doc-heading', '机构持股趋势'),
          grid('机构持股趋势', ['报告期末', '机构家数', '合计股数', '占比', '增持机构', '减持机构'],
            ['date', 'number', 'number', 'number', 'number', 'number'],
            result.institutional_history.map((row) => [row.date, [quantity(row.count), row.count], [quantity(row.shares), row.shares],
              [showRatio(row.ratio), row.ratio], [quantity(row.added), row.added], [quantity(row.reduced), row.reduced]])));
      }
      const label = result.counts ? '十大股东' : result.events ? '主要股东及董事披露权益' : '主要机构持股';
      for (const [heading, rows, event] of [[label, result.positions], ['十大流通股东', result.float_positions],
        ['近期权益变动', result.events, true]]) {
        if (!rows?.length) continue;
        out.append(el('h3', 'detail-doc-heading', heading));
        if (!event) out.append(el('p', 'market-caption', '报告期末 ' + rows[0].date));
        const columns = event ? ['变动日期', '披露人', '变动股数', '变动后股数', '变动后占比', '方向']
          : ['股东', '持股数', '持股占比', '较上期变动'];
        const types = event ? ['date', 'text', 'number', 'number', 'number', 'text'] : ['text', 'number', 'number', 'number'];
        out.append(grid(heading, columns, types, rows.map(row => {
          const shares = [quantity(row.shares), row.shares], ratio = [showRatio(row.ratio), row.ratio];
          return event ? [row.date, row.name, [showAmount(row.change), row.change, row.change], shares, ratio, row.note]
            : [row.name, shares, ratio, [row.note ?? showAmount(row.change), row.change, row.change]];
        })));
      }
    },
  };

  function renderMarketFlow() {
    if (flowFrame !== undefined) return;
    flowFrame = requestAnimationFrame(() => {
      flowFrame = undefined;
      if (!flowData || marketWindow === null) return;
      const all = flowData.items;
      const rows = marketWindow ? all.filter(({date}) => date >= marketWindow.start && date <= marketWindow.end) : all;
      const fragment = document.createDocumentFragment();
      if (!all.length) fragment.append(el('p', 'market-empty', '东方财富暂无该标的的日度资金流向。'));
      else {
        const first = all.at(-1).date, last = all[0].date;
        const coverage = `数据源覆盖 ${first} 至 ${last}`;
        if (!rows.length) fragment.append(el('p', 'market-empty', `当前窗口没有日度资金流向。${coverage}。`));
        else {
          const label = marketWindow ? `当前窗口 · ${rows.length} 个交易日` : '行情窗口不可用 · 显示最近可用数据';
          const partial = marketWindow && (marketWindow.start < first || marketWindow.end > last);
          fragment.append(el('p', 'detail-flow-coverage market-caption', label + (partial ? ` · ${coverage}` : '')));
          render.flow({...flowData, items: rows}, fragment);
        }
      }
      const previousScroll = flowContent.querySelector('.market-table-scroll');
      const scrollTop = previousScroll?.scrollTop ?? 0;
      const scrollLeft = previousScroll?.scrollLeft ?? 0;
      const nextScroll = fragment.querySelector('.market-table-scroll');
      const active = document.activeElement;
      const restoreFocus = flowContent.contains(active);
      const sortKey = restoreFocus ? active.dataset.sortKey : undefined;
      const sortButton = sortKey && nextScroll?.querySelector(`[data-sort-key="${CSS.escape(sortKey)}"]`);
      const nextFocus = sortButton || (active === previousScroll ? nextScroll : null)
        || fragment.querySelector('summary') || fragment.firstElementChild;
      flowContent.replaceChildren(fragment);
      if (nextScroll) {
        nextScroll.scrollTop = scrollTop;
        nextScroll.scrollLeft = scrollLeft;
      }
      if (restoreFocus && nextFocus) {
        if (nextFocus.tabIndex < 0 && !nextFocus.hasAttribute('tabindex')) nextFocus.tabIndex = -1;
        nextFocus.focus({preventScroll: true});
      }
    });
  }

  function loadMarketFlow() {
    flowRequest?.abort();
    const controller = new AbortController();
    flowRequest = controller;
    const status = el('p', 'market-empty', '正在读取资金流向…');
    status.setAttribute('role', 'status');
    flowContent.replaceChildren(status);
    load('company/flow', {symbol}, controller.signal).then((result) => {
      if (flowRequest !== controller || controller.signal.aborted) return;
      flowData = result;
      if (result.source) flowSource.href = result.source;
      flowSource.hidden = !result.source;
      renderMarketFlow();
    }).catch(() => {
      if (flowRequest !== controller || controller.signal.aborted) return;
      status.textContent = '暂时无法读取资金流向。';
      flowContent.append(button('重新读取', 'button', null, loadMarketFlow));
    });
  }

  function fetchSection(key) {
    request?.abort();
    const out = $('detail-content-' + key);
    const source = $('detail-source-' + key);
    const controller = new AbortController();
    request = controller;
    const status = el('p', 'market-empty', '正在读取资料…');
    status.setAttribute('role', 'status');
    out.replaceChildren(status);
    load('company/' + key, {symbol}, controller.signal).then((result) => {
      if (request !== controller || controller.signal.aborted) return;
      if (result.source) source.href = result.source;
      source.hidden = !result.source;
      const fragment = document.createDocumentFragment();
      render[key](result, fragment);
      if (!fragment.hasChildNodes()) status.textContent = '资料源暂无这个标的的记录。';
      else out.replaceChildren(fragment);
      loaded.add(key);
    }).catch(() => {
      if (request !== controller || controller.signal.aborted) return;
      status.textContent = '暂时无法读取资料。';
      out.append(button('重新读取', 'button', null, () => fetchSection(key)));
    });
  }

  function focusTab(tab, moveFocus = false) {
    for (const item of tabs) item.tabIndex = item === tab ? 0 : -1;
    if (moveFocus) tab.focus({preventScroll: true});
    const item = tab.getBoundingClientRect();
    const track = tabList.getBoundingClientRect();
    if (item.left < track.left + 5) tabList.scrollLeft += item.left - track.left - 5;
    if (item.right > track.right - 5) tabList.scrollLeft += item.right - track.right + 5;
  }

  function select(tab) {
    const key = tab.dataset.detailTab;
    if (selected !== tab) request?.abort();
    selected = tab;
    focusTab(tab);
    for (const item of tabs) item.setAttribute('aria-selected', String(item === tab));
    for (const [name, panel] of panels) {
      panel.hidden = key !== name;
      panel.tabIndex = key === name && name !== 'market' ? 0 : -1;
    }
    if (key === 'news' || key === 'financials') onDisclosures();
    if (key !== 'market' && !loaded.has(key)) fetchSection(key);
  }

  for (const tab of tabs) tab.addEventListener('click', () => select(tab));
  tabList.addEventListener('keydown', (event) => {
    const index = tabs.indexOf(event.target);
    const steps = {ArrowLeft: -1, ArrowRight: 1};
    if (index < 0 || !['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
    event.preventDefault();
    const next = event.key === 'Home' ? 0 : event.key === 'End' ? tabs.length - 1
      : (index + steps[event.key] + tabs.length) % tabs.length;
    focusTab(tabs[next], true);
  });
  tabList.addEventListener('focusout', (event) => {
    if (!tabList.contains(event.relatedTarget)) focusTab(selected);
  });

  return {
    show(next, isIndex) {
      request?.abort();
      flowRequest?.abort();
      flowData = undefined;
      marketWindow = null;
      symbol = next;
      loaded.clear();
      tabList.hidden = isIndex;
      capital.hidden = isIndex;
      flowSource.hidden = true;
      flowContent.replaceChildren();
      if (!isIndex) loadMarketFlow();
      const marketPanel = panels.get('market');
      if (isIndex) marketPanel.removeAttribute('role');
      else marketPanel.setAttribute('role', 'tabpanel');
      for (const tab of tabs.slice(1)) {
        const key = tab.dataset.detailTab;
        $('detail-content-' + key).replaceChildren();
        $('detail-source-' + key).hidden = true;
      }
      select(tabs[0]);
    },
    setMarketWindow(start, end) {
      const sameWindow = start ? marketWindow?.start === start && marketWindow.end === end : marketWindow === undefined;
      if (sameWindow) return;
      marketWindow = start ? {start, end} : undefined;
      renderMarketFlow();
    },
    leave() { request?.abort(); flowRequest?.abort(); },
  };
}
