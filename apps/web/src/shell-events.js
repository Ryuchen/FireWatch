// Global shell event wiring: sidebar navigation, research dock, composer,
// account/stock forms, settings, market switcher and the research-catalog
// bootstrap fetch. Extracted from main.js unchanged in behavior.
import {identity} from './identity.js';
import {markets, sectorNames, displayTicker} from './state.js';
import {marketRows} from './market-scope.js';
import {runNode} from './mind-state.js';
import {readReasoningEffort, writeReasoningEffort} from './assistant-context.js';
import {setupReportLibrary} from './institutional-reports.js';
import {$, el, button, option} from './dom.js';
import * as navigation from './navigation.js';
import * as conversation from './research-conversation.js';
import * as run from './research-run.js';
import {bindFeesPanel} from './account-management.js';
import {scopeAccount, setComposerAccountId} from './workspace-state.js';

export function bindShellEvents() {
  for (const [code, [label]] of Object.entries(markets)) {
    const control = button(label, 'index-market', null, () => navigation.switchMarket(code));
    control.dataset.market = code;
    $('index-markets').append(control);
    $('compact-market').append(option(code, label));
  }
  $('compact-market').addEventListener('change', event => navigation.switchMarket(event.target.value));
  $('composer-model-settings').addEventListener('click', navigation.openModelSettings);
  navigation.syncMarketControls();

  for (const item of document.querySelectorAll('[data-view]')) {
    item.addEventListener('click', () => navigation.chooseView(item.dataset.view, {focus: true}));
  }
  $('tracking-go-research').addEventListener('click', () => navigation.chooseView('research', {focus: true}));
  $('tracking-page-refresh').addEventListener('click', () => navigation.workspaceModules.tracking.refresh());
  for (const item of document.querySelectorAll('[data-dock-pane]')) {
    item.addEventListener('click', () => navigation.showResearchPane(item.dataset.dockPane));
  }
  $('conversation-thread').addEventListener('click', event => {
    const buttonNode = event.target.closest('.conversation-example');
    if (!buttonNode || navigation.activeResearch) return;
    run.startResearch(buttonNode.dataset.example);
  });
  new MutationObserver(() => {
    if (!$('research-dock').hidden) void conversation.pullAssistantPortfolios(scopeAccount());
  }).observe($('research-dock'), {attributes: true, attributeFilter: ['hidden', 'open']});
  $('assistant-account').addEventListener('change', event => {
    setComposerAccountId(event.target.value);
    $('scope').value = 'account';
    conversation.renderScope();
  });
  $('assistant-user').addEventListener('change', event => {
    if (event.target.value !== 'switch-user') return;
    event.target.value = 'current';
    if (identity) $('identity-logout').click();
    else {
      sessionStorage.removeItem('firewatch.guest');
      location.reload();
    }
  });
  const paramPop = $('assistant-param-popover');
  const positionParamPop = () => {
    if (!paramPop.matches(':popover-open')) return;
    const box = $('composer').getBoundingClientRect();
    const width = Math.min(300, window.innerWidth - 24);
    paramPop.style.width = width + 'px';
    paramPop.style.left = Math.max(12, Math.min(box.left, window.innerWidth - width - 12)) + 'px';
    paramPop.style.bottom = (window.innerHeight - box.top + 8) + 'px';
    paramPop.style.top = 'auto';
    paramPop.style.maxHeight = Math.max(200, box.top - 24) + 'px';
  };
  paramPop.addEventListener('toggle', event => {
    const listen = event.newState === 'open' ? 'addEventListener' : 'removeEventListener';
    window[listen]('resize', positionParamPop);
    positionParamPop();
  });
  $('reasoning-effort').value = readReasoningEffort(localStorage);
  $('reasoning-effort').addEventListener('change', event => {
    writeReasoningEffort(localStorage, event.target.value);
  });
  for (const item of document.querySelectorAll('[data-pool]')) item.addEventListener('click', () => navigation.setPool(item.dataset.pool));
  for (const item of document.querySelectorAll('[data-close]')) {
    item.addEventListener('click', () => $(item.dataset.close).close());
  }
  $('market-open').addEventListener('click', () => { navigation.chooseView('stocks'); navigation.setPool('watch'); });
  $('overview-open-pool').addEventListener('click', () => { navigation.setPool('watch'); navigation.chooseView('stocks'); });
  $('overview-catalog').addEventListener('click', () => { navigation.setPool('catalog'); navigation.chooseView('stocks', {focus: true}); });
  $('overview-open-paper').addEventListener('click', () => navigation.chooseView('paper', {focus: true}));
  $('overview-open-research').addEventListener('click', () => navigation.chooseView('research', {focus: true}));
  $('overview-agent-research').addEventListener('click', () => conversation.preparePageDraft({kind: 'station', title: '观测台 · 当前自选',
    symbols: marketRows(navigation.account().stocks).map(row => row.symbol), question: '比较当前自选股的近期量价并列出观察条件。'}));
  $('pool-agent-research').addEventListener('click', () => conversation.preparePageDraft({kind: 'ranked',
    title: (navigation.poolView === 'watch' ? '自选' : navigation.poolView === 'recommended' ? '推荐样本' : navigation.poolView === 'trending' ? '热门样本' : '指标选股') + (navigation.poolView !== 'signals' && navigation.poolSector !== 'all' && navigation.poolSector ? ' · ' + (sectorNames[navigation.poolSector] ?? navigation.poolSector) : ''),
    rows: navigation.workspaceModules.candidates.reviewRows(), text: navigation.workspaceModules.candidates.reviewScope(), question: '按当前筛选排名逐只复核行情与财务摘要，列出数据缺口。'}));
  $('paper-agent-research').addEventListener('click', () => conversation.preparePageDraft({kind: 'paper', title: '模拟持仓标的',
    symbols: navigation.workspaceModules.paper.symbols().filter(navigation.inMarket), text: '本次只包括持仓标的代码。', question: '复核这些模拟持仓的公开行情和待验证风险。'}));
  $('detail-back').addEventListener('click', () => navigation.chooseView(navigation.detailReturn, {focus: true}));
  $('overview-search').addEventListener('submit', (event) => {
    event.preventDefault();
    const input = $('overview-symbol');
    const symbol = navigation.resolveStock(input.value);
    $('overview-feedback').textContent = symbol ? '' : '请输入有效代码，或使用已知的自选股与板块股票名称。';
    if (symbol && navigation.inMarket(symbol)) navigation.openStockDetail(symbol);
    else if (symbol) $('overview-feedback').textContent = '请先选择该证券所属市场。';
  });
  $('settings-open').addEventListener('click', () => navigation.chooseView('settings', {focus: true}));
  for (const input of document.querySelectorAll('input[data-file-drop]')) {
    input.addEventListener('dragenter', event => {
      if (!input.disabled && event.dataTransfer?.types.includes('Files')) input.setAttribute('data-drag', '');
    });
    for (const name of ['dragleave', 'drop', 'change']) input.addEventListener(name, () => input.removeAttribute('data-drag'));
  }
  for (const jump of document.querySelectorAll('[data-settings-jump]')) {
    jump.addEventListener('click', () => navigation.showSettingsSection(jump.dataset.settingsJump));
  }
  $('market-settings-open').addEventListener('click', navigation.openSettings);
  $('settings-form').addEventListener('submit', navigation.overrideSettings);
  $('account').addEventListener('change', (event) => navigation.selectAccount(event.target.value));
  $('accounts-open').addEventListener('click', navigation.openAccounts);
  $('account-form').addEventListener('submit', navigation.saveAccount);
  $('account-delete').addEventListener('click', navigation.confirmAccountDelete);
  $('remove-dialog').addEventListener('close', navigation.removeAccount);
  $('scope').addEventListener('change', conversation.updateScope);
  $('screening-dataset').addEventListener('change', (event) => {
    event.target.setCustomValidity('');
    conversation.updateScope();
  });
  $('dataset-clear').addEventListener('click', () => {
    const input = $('screening-dataset');
    input.value = '';
    input.setCustomValidity('');
    input.focus();
    conversation.updateScope();
  });
  $('skills-open').addEventListener('click', conversation.openSkills);
  $('skill-library-open').addEventListener('click', () => {
    $('skills-dialog').close();
    navigation.chooseView('skills', {focus: true});
  });
  $('screening-templates').addEventListener('click', () => conversation.openScreeningTemplates());
  $('pool-screening').addEventListener('click', () => {
    navigation.setPoolResearchScope({owner: navigation.account().id, title: navigation.marketName() + ' · 当前列表',
      symbols: navigation.workspaceModules.candidates.matchedSymbols()});
    conversation.renderScope();
    conversation.openScreeningTemplates('pool-sample');
  });
  $('skill-clear').addEventListener('click', () => {
    conversation.selectSkill(null);
    $('skills-dialog').close();
  });
  $('new-thread').addEventListener('click', () => {
    conversation.setChartDraft(null);
    conversation.setPageDraft(null);
    if (!navigation.thread() || navigation.thread().turns.length) conversation.switchQuestionContext(conversation.newThread);
    else if (navigation.mindDraft) {
      navigation.setMindDraft(undefined);
      $('scope').value = 'auto';
    }
    conversation.selectSkill(null);
    navigation.renderWorkspace();
    navigation.focusResearch();
  });
  setupReportLibrary(() => navigation.focusResearch());
  $('composer').addEventListener('submit', (event) => { event.preventDefault(); run.startResearch($('prompt').value); });
  $('chart-context-clear').addEventListener('click', () => { conversation.setChartDraft(null); $('prompt').focus(); });
  $('page-context-clear').addEventListener('click', () => { conversation.setPageDraft(null); conversation.updateScope(); $('prompt').focus(); });
  $('prompt').addEventListener('keydown', (event) => {
    if (event.key !== 'Enter' || event.shiftKey || event.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    if (!navigation.activeResearch) $('composer').requestSubmit();
  });
  $('stop').addEventListener('click', () => {
    if (navigation.activeResearch) run.finishResearch(navigation.activeResearch, 'stopped');
    navigation.focusResearch();
  });
  $('pool-sector').addEventListener('change', (event) => {
    navigation.setPoolSector(event.target.value);
    navigation.renderPool();
    navigation.subscribe();
    navigation.requestRecommendations();
  });
  $('stock-open').addEventListener('click', () => navigation.openStockForm());
  $('stock-form').addEventListener('submit', navigation.saveStock);
  $('motion-toggle').addEventListener('click', () => { navigation.setPaused(!navigation.workspace.paused); navigation.subscribe(); navigation.persist(); });
  navigation.motionPreference.addEventListener('change', () => navigation.setPaused(navigation.workspace.paused));

  bindFeesPanel();

  // Research catalog bootstrap: fills the source profiles list and the sector
  // catalog; failures are silent because the quote stream also delivers sectors.
  fetch('/api/research-catalog', {headers: navigation.researchHeaders()}).then((response) => response.ok ? response.json() : null).then((data) => {
    const profiles = $('source-profiles');
    for (const profile of data?.source_profiles ?? []) {
      const item = el('li');
      const heading = el('div');
      heading.append(el('strong', '', profile.name), el('span', '', profile.mode));
      item.append(heading, el('p', '', profile.coverage));
      profiles.append(item);
    }
    profiles.hidden = !profiles.childElementCount;
    if (data?.sectors) {
      Object.assign(navigation.catalog, data.sectors);
      conversation.renderScope();
      navigation.subscribe();
    }
    navigation.renderPool();
  }).catch(() => { /* The quote stream will also deliver the board catalog. */ });

  addEventListener('hashchange', () => {
    if (location.hash === '#model-settings') navigation.openModelSettings();
    else if (location.hash === '#station-briefs') navigation.chooseView('briefs', {focus: true});
    else if (navigation.activeView === 'briefs' && (history.state?.briefReturn || !location.hash)) {
      navigation.chooseView(history.state?.briefReturn || 'overview', {focus: true});
    }
  });
  addEventListener('pagehide', (event) => {
    if (event.persisted) return;
    clearTimeout(navigation.tickRetry);
    if (navigation.activeResearch) run.finishResearch(navigation.activeResearch, 'interrupted');
    const socket = navigation.tickSocket;
    navigation.setTickSocket(null);
    socket?.close();
    navigation.scene?.dispose?.();
  });
}