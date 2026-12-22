import {researchHeaders} from './identity.js';
import {displayTicker, markets} from './state.js';
import { $, el, icon } from './dom.js';
import {renderIcons} from './icons.js';
import {
  arbDiffText, arbPairText, arbStateMeta, arbitrationModel, basisSpanShort, calendarCardsModel, compactTime,
  coverageIncompleteFlag, coverageModel, coverageWindow, healthTableRows, capabilityIconMap, capabilityLabelMap,
  providerBadgeMeta, rateLimitText, providerLabel,
} from './data-sources-view-model.js';

export {
  arbitrationLine, arbitrationRows, calendarLine, channelCaption, coverageBySymbol, coverageIncomplete, coverageLine,
  coverageWindow, feedCaption, healthLine, holeLine, holeRange, providerDelays, providerLabel, providerRows,
  stateLabel, tradedDays,
} from './data-sources-view-model.js';

const requestTimeout = 12000;

async function request(path, signal) {
  let response;
  try {
    response = await fetch('/api/market' + path, {method: 'GET', cache: 'no-store',
      headers: researchHeaders(), signal: signal ?? AbortSignal.timeout(requestTimeout)});
  } catch {
    throw new Error('无法连接本地行情服务。');
  }
  const payload = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(typeof payload.detail === 'string' ? payload.detail : '本地行情服务暂不可用。');
  return payload;
}

export function createDataSources({}) {
  const feedback = $('data-sources-feedback'), refreshButton = $('data-sources-refresh');
  const refreshLabel = refreshButton?.querySelector('.ds-refresh-label');
  const directory = $('data-source-directory');
  const providersList = $('data-source-providers'), coverageList = $('data-source-coverage'),
    channelsList = $('data-source-channels'), gapsList = $('data-source-gaps');
  const coverageCaptionNode = $('data-source-coverage-caption'), channelCaptionNode = $('data-source-channel-caption');
  let loading = false;
  let activeTab = 'providers';

  function selectTab(tab) {
    activeTab = tab;
    for (const buttonNode of document.querySelectorAll('[data-ds-tab]')) {
      const selected = buttonNode.dataset.dsTab === tab;
      buttonNode.setAttribute('aria-selected', String(selected));
      buttonNode.tabIndex = selected ? 0 : -1;
      $(buttonNode.getAttribute('aria-controls')).hidden = !selected;
    }
  }

  for (const buttonNode of document.querySelectorAll('[data-ds-tab]')) {
    buttonNode.addEventListener('click', () => selectTab(buttonNode.dataset.dsTab));
  }

  function badge(text, tone) {
    const node = el('span', 'ds-badge', text);
    node.dataset.tone = tone;
    return node;
  }

  function cell(tag, className, text) {
    return el(tag, className, text);
  }

  function tableRow(cells) {
    const row = el('div', 'ds-row');
    row.setAttribute('role', 'row');
    for (const item of cells) row.append(item);
    return row;
  }

  function cellWrap(className, node) {
    const wrap = el('div', className);
    wrap.setAttribute('role', 'cell');
    wrap.append(node);
    return wrap;
  }

  function textCell(text, className = '') {
    const node = el('span', className, text);
    return cellWrap('ds-cell-text', node);
  }

  function fillRows(container, rows, emptyText) {
    if (!rows.length) {
      container.replaceChildren(el('div', 'ds-empty', emptyText));
      return;
    }
    container.replaceChildren(...rows);
  }

  function capabilityIconName(name) {
    return capabilityIconMap[name] ?? 'activity';
  }

  function renderProviders(providers) {
    const cards = (providers ?? []).map(provider => {
      const card = el('article', 'ds-provider-card');
      const head = el('header', 'ds-provider-head');
      const badgeInfo = providerBadgeMeta(provider);
      head.append(el('h3', '', provider.name ?? provider.id ?? '未命名'), badge(badgeInfo.label, badgeInfo.tone));

      const meta = el('p', 'ds-provider-meta', [provider.license || '许可未标注', rateLimitText(provider.rate_limit)].filter(Boolean).join(' · '));

      const capBlock = el('div', 'ds-provider-caps');
      capBlock.append(el('span', 'ds-caps-label', '支持能力'));
      const caps = Array.isArray(provider.capabilities) ? provider.capabilities : [];
      for (const cap of caps.slice(0, 5)) {
        const row = el('div', 'ds-cap-row');
        const iconWrap = el('span', 'ds-cap-icon');
        iconWrap.append(icon(capabilityIconName(cap.name)));
        row.append(iconWrap, el('span', 'ds-cap-name', capabilityLabelMap[cap.name] ?? cap.name),
          el('span', 'ds-cap-markets', cap.markets?.length ? cap.markets.join(' ') : '通用'));
        capBlock.append(row);
      }
      if (caps.length > 5) capBlock.append(el('small', 'ds-cap-more', `+${caps.length - 5} 项能力`));

      const foot = el('footer', 'ds-provider-foot');
      const keyIcon = el('span', 'ds-key-icon');
      keyIcon.setAttribute('aria-hidden', 'true');
      keyIcon.append(icon('key-round'));
      const needsKey = provider.requires_key ?? false;
      const keyText = el('span', needsKey ? 'ds-key-text ds-key-needed' : 'ds-key-text', needsKey ? '需配置 API 密钥后使用' : '免密钥直接接入');
      foot.append(keyIcon, keyText);

      card.append(head, meta, el('div', 'ds-divider'), capBlock, foot);
      return card;
    });
    directory.replaceChildren(...cards);
    if (!cards.length) directory.append(el('div', 'ds-empty', '暂无服务商目录记录。'));
  }

  function renderHealth(rows) {
    const nodes = rows.map(row => {
      const badgeNode = row.missing ? badge('待核验', 'muted') : row.ok ? badge('正常', 'down') : badge('异常', 'up');
      const errNode = el('span', row.errors > 0 ? 'ds-num-err' : 'ds-num-muted', String(row.errors));
      const detailWrap = el('div', 'ds-detail-stack');
      if (row.delays) detailWrap.append(el('small', 'ds-delay-text', row.delays));
      if (row.lastError && !row.ok) detailWrap.append(el('small', 'ds-error-text', `最近错误：${row.lastError}`));
      else if (row.missing) detailWrap.append(el('small', 'ds-quiet-text', '后端本轮没有该通道的健康记录'));
      return tableRow([
        textCell(providerLabel(row.provider), 'ds-cell-strong'),
        cellWrap('ds-cell-badge', badgeNode),
        cellWrap('ds-cell-badge', errNode),
        textCell(row.lastOkText, 'ds-cell-mono'),
        detailWrap,
      ]);
    });
    fillRows(providersList, nodes, '暂无健康记录 · 点上方「刷新」重新核验。');
  }

  function renderArbitration(model) {
    channelCaptionNode.textContent = model.caption;
    const nodes = model.rows.map(row => {
      const st = arbStateMeta(row);
      return tableRow([
        textCell(displayTicker(row.symbol).toUpperCase(), 'ds-cell-strong ds-cell-mono'),
        textCell(arbPairText(row)),
        cellWrap('ds-cell-badge', badge(st.label, st.tone)),
        textCell(arbDiffText(row), 'ds-cell-mono ds-cell-muted'),
      ]);
    });
    fillRows(channelsList, nodes, '还没有比对记录 · 行情服务开始轮询后会展示主备源差异。');
  }

  function renderCoverage(model) {
    coverageCaptionNode.textContent = model.caption;
    const nodes = model.entries.map(entry => {
      const incomplete = coverageIncompleteFlag(entry);
      const meta = el('div', 'ds-detail-stack');
      meta.append(el('small', 'ds-cell-muted', providerLabel(entry.provider)), el('small', 'ds-quiet-text', `同步 ${compactTime(entry.syncedAt)}`));
      return tableRow([
        textCell(displayTicker(entry.symbol).toUpperCase(), 'ds-cell-strong ds-cell-mono'),
        cellWrap('ds-cell-badge', badge(incomplete ? '不完整' : '完整', incomplete ? 'warning' : 'down')),
        textCell(basisSpanShort(entry.qfq), 'ds-cell-mono'),
        textCell(basisSpanShort(entry.raw), 'ds-cell-mono'),
        meta,
      ]);
    });
    fillRows(coverageList, nodes, '仓库里没有 K 线记录。');
  }

  function renderCalendars(calendars) {
    const cards = calendarCardsModel(calendars).map(item => {
      const card = el('div', 'ds-cal-card');
      const head = el('div', 'ds-cal-head');
      const badgeMeta = item.unavailable ? ['不可用', 'muted'] : item.hasGap ? [item.wholeRange ? '历史未回填' : '存在缺口', 'warning'] : ['无连续缺口', 'down'];
      head.append(el('h3', '', item.name), badge(badgeMeta[0], badgeMeta[1]));
      card.append(head, el('p', 'ds-cal-meta', item.head));
      if (item.detail) card.append(el('p', 'ds-cal-detail', item.detail));
      return card;
    });
    gapsList.replaceChildren(...cards);
  }

  function renderKpis(providers, healthRows, arb, covCount) {
    $('ds-kpi-providers').textContent = String(providers?.length ?? 0);
    const okCount = healthRows.filter(row => !row.missing && row.ok).length;
    $('ds-kpi-health').textContent = `${okCount}/${healthRows.length}`;
    $('ds-kpi-card-health').dataset.tone = okCount > 0 ? 'down' : 'warning';
    $('ds-kpi-arb').textContent = `${arb.agreeCount} 一致`;
    $('ds-kpi-arb-note').textContent = arb.divergedCount > 0 ? `不一致 ${arb.divergedCount} 个` : '暂无分歧标的';
    $('ds-kpi-card-arb').dataset.tone = arb.divergedCount > 0 ? 'up' : 'accent';
    $('ds-kpi-symbols').textContent = String(covCount ?? 0);
    renderIcons();
  }

  async function refresh({manual = false} = {}) {
    if (loading) return;
    loading = true;
    refreshButton.disabled = true;
    if (refreshLabel) refreshLabel.textContent = '刷新中…';
    const problems = new Map();
    const failed = (label) => (error) => {
      const text = error instanceof Error ? error.message : String(error);
      problems.set(text, [...(problems.get(text) ?? []), label]);
      return null;
    };
    const warehouse = await request('/warehouse').catch(failed('仓库状态'));
    const feeds = await request('/feeds').catch(failed('实时通道'));
    const providersPayload = await request('/providers').catch(failed('服务商目录'));
    const providers = Array.isArray(providersPayload?.providers) ? providersPayload.providers : [];

    const window = coverageWindow(warehouse?.coverage ?? []);
    const calendars = new Map();
    const params = new URLSearchParams({start: window.start, end: window.end});
    await Promise.all(['CN', 'HK', 'US'].map(async market => {
      calendars.set(market, await request(`/calendar/${market}?${params}`).catch(failed(`${markets[market]?.[0] ?? market} 日历`)));
    }));

    try {
      const healthRows = healthTableRows(warehouse, feeds);
      const arb = arbitrationModel(warehouse, feeds);
      const cov = coverageModel(warehouse);

      renderProviders(providers);
      renderHealth(healthRows);
      renderArbitration(arb);
      renderCoverage(cov);
      renderCalendars(calendars);
      renderKpis(providers, healthRows, arb, cov.count);
      renderIcons();

      announce(problems.size ? [...problems].map(([text, labels]) => `${labels.join('、')}不可用：${text} 请点「刷新」重试。`).join('；') : '',
        problems.size > 0);
    } catch (error) {
      console.error('data-sources render failed', error);
      announce(`数据源视图渲染失败：${error?.message || error} · 请点「刷新」重试。`, true);
    } finally {
      loading = false;
      refreshButton.disabled = false;
      if (refreshLabel) refreshLabel.textContent = '刷新';
    }
  }

  function announce(message, error = false) {
    feedback.textContent = message;
    feedback.dataset.error = String(error);
  }

  if (refreshButton) refreshButton.addEventListener('click', () => refresh({manual: true}));
  void activeTab;
  return {refresh};
}
