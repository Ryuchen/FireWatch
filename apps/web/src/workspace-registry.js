// Instantiates every synchronous workspace module and wires their callbacks to
// the navigation/research modules. Lazy modules (mind-map, portfolio-backtest,
// portfolio-optimization, evolution, data-sources) are created on first use by
// lazy-workspaces.js using the dependency bundles exported here.
import {createTracking, trackingStatus} from './tracking.js';
import {createPaper} from './paper.js';
import {createPlanEditor, screeningDraft, defaultPlan} from './research-plan.js';
import {createModelSettings} from './model-settings.js';
import {createAgentWorkbench} from './agent-workbench.js';
import {createMarketOverview, createStockDetail} from './market-workspace.js';
import {createStationBrief} from './station-brief.js';
import {createCandidateScreen} from './candidate-screen.js';
import {createMarketCatalog} from './market-catalog.js';
import {createResearchSpace} from './research-space.js';
import {createPaperStrategy} from './paper-strategy.js';
import {mountWorkspaceShell} from './workspace-shell.js';
import {researchRuns} from './research-state.js';
import {runNode, stockNode} from './mind-state.js';
import {displayTicker, sectorNames} from './state.js';
import {inMarket, selectedMarket, setMarket} from './market-scope.js';
import {$} from './dom.js';
import {workspace, account, quotes, watchQuotes, catalog, skills, persist, notify, preferredName, scopeAccount, setComposerAccountId} from './workspace-state.js';
import * as navigation from './navigation.js';
import * as conversation from './research-conversation.js';
import * as run from './research-run.js';
import {composerScope} from './research-scope.js';

export function createWorkspaceRegistry() {
  const workspaceShell = mountWorkspaceShell();
  const planEditor = createPlanEditor({
    applicable: () => screeningDraft($('prompt').value, navigation.selectedSkill, skills),
    summary: () => $('screening-dataset').files.length ? '资料来源 · 导入文件'
      : '当前范围 · ' + $('scope').selectedOptions[0].textContent + '。问题中点名的标的优先。',
  });

  const tracking = createTracking({getAccount: () => workspace.active, isVisible: () => navigation.activeView === 'tracking',
    renderIcons: () => import('./icons.js').then(({renderIcons}) => renderIcons()),
    openResult(owner, {task, run: taskRun, result}) {
      if (owner !== workspace.active) return;
      const threadId = 'tracking-' + task.id;
      const runId = threadId + '-' + taskRun.id;
      let archive = workspace.threads.find((item) => item.id === threadId);
      if (!archive) {
        archive = {id: threadId, account: owner, title: '跟踪 · ' + task.title, turns: [], symbols: task.symbols};
        workspace.threads.unshift(archive);
      }
      if (!archive.turns.some((item) => item.id === runId)) {
        archive.turns.push({id: runId + '-question', role: 'user', content: task.question},
          {id: runId, role: 'assistant', content: result.report, status: 'done', mode: 'skill',
            completedAt: new Date(taskRun.finished_at).toISOString(), scope: result.scope, records: result.records,
            skill: result.skill, artifact: result.artifact, resolvedSymbols: task.symbols, channelConfig: task.sources,
            trackingState: trackingStatus(taskRun.status)});
        persist();
        navigation.renderThreads();
      }
      navigation.chooseView('research', {runId, focus: true});
    },
  });

  const paper = createPaper({account, quotes, quotesEnabled: () => workspace.sources.quotes, preferredName, renderIcons: () => import('./icons.js').then(({renderIcons}) => renderIcons()),
    resubscribe: () => { if (['paper', 'detail', 'overview'].includes(navigation.activeView)) navigation.subscribe(); },
    openStock: navigation.openStockDetail,
    openStrategy: (strategy, plan) => paperStrategies.refresh(strategy, plan),
    onSnapshotStatus: (owner, state) => marketOverview.setPortfolioStatus(owner, state),
    onSnapshot(owner, snapshot) {
      $('paper-agent-research').disabled = !snapshot?.positions.some(row => inMarket(row.symbol));
      marketOverview.setPortfolio(owner, snapshot);
      if (navigation.activeView === 'detail') stockDetail.update();
      const key = JSON.stringify([owner, paper.symbols()]);
      if (key !== navigation.paperScopeKey) {
        navigation.setPaperScopeKey(key);
        conversation.renderScope();
      }
    },
    onMutation(message) { if (navigation.activeView !== 'paper') notify(message); },
    openMind(id, symbol) {
      if (id.startsWith('stock:')) conversation.openMindStock(id.slice(6));
      else navigation.chooseView('mind', {nodeId: id, fallbackNode: symbol && stockNode(symbol)});
    },
  });

  const modelSettings = createModelSettings((model) => {
    run.setRuntimeRoute(model ? {provider: model.id, model: model.model, base_url: model.saved_url} : null, model?.name);
  }, notify);

  const agentWorkbench = createAgentWorkbench({useSkill: conversation.useSkill,
    onAgent({name, revision}) { run.setActiveAgent({name, revision}); },
    openSkills: () => navigation.chooseView('skills', {focus: true}),
    openImport() {
      navigation.chooseView('settings');
      navigation.showSettingsSection('skill-import-title');
    },
    onCatalog(items) {
      skills.clear();
      for (const item of items) if (item.enabled) skills.set(item.id, item);
      $('skills-open').disabled = skills.size === 0;
      if (navigation.selectedSkill && !skills.has(navigation.selectedSkill)) conversation.selectSkill(null);
      else conversation.refreshScreeningTools();
      navigation.renderPool();
    },
  });

  const stationBrief = createStationBrief({workspace, account, quotes, notify, liveConnected: () => navigation.connected, signalsChanged: navigation.subscribe, preferredName,
    openStock: navigation.openStockDetail, openMind: conversation.openMindStock, openFill: (fillId) => navigation.chooseView('paper', {fillId}),
    runtime: run.currentResearchRuntime, refreshRuntime: run.refreshResearchRuntime,
    openResearch(report, symbols) {
      const title = report.kind === 'pre' ? '盘前观察计划' : '盘后复盘';
      const day = report.session_day || report.generated_at.slice(0, 10);
      const conditions = report.kind === 'pre' ? report.conditions : report.comparison?.checks;
      const relevant = (conditions ?? []).filter(({symbol}) => symbols.includes(symbol)).slice(0, 18);
      const lines = relevant.map(({symbol, code, threshold, basis_day, status}) => [displayTicker(symbol),
        {upper: '价格上沿', lower: '价格下沿', volume: '放量阈值'}[code] ?? code, threshold,
        status ? {triggered: '已触发', follow: '待跟踪', unverified: '未核实'}[status] : basis_day].filter((value) => value != null).join(' · '));
      conversation.preparePageDraft({kind: 'station', title: `${day} ${title}`, text: lines.join('\n'), symbols, briefId: report.id,
        question: `复核这份${title}的观察条件，列出需要继续跟踪的证据。`});
    },
  });

  const candidates = createCandidateScreen({quotes, subscribe: navigation.subscribe, research: conversation.researchStock, openStock: navigation.openStockDetail,
    account, localData: navigation.localPoolData, preferredName, addStock: navigation.addStock, editStock: navigation.openStockForm, removeStock: navigation.removeStock, renderIcons: () => import('./icons.js').then(({renderIcons}) => renderIcons()),
    retryLocal: () => navigation.requestRecommendations(true), enabled: () => workspace.sources.quotes,
    canScreen: () => selectedMarket === 'CN' && skills.get('firewatcher-stock-screening')?.workflows?.length});

  const marketOverview = createMarketOverview({workspace, account, quotes, watchQuotes, catalog, preferredName,
    openStock: navigation.openStockDetail,
    openReport: (runId) => navigation.chooseView('research', {runId, focus: true}),
    openPool(sector) {
      navigation.setPool('trending', sector);
      navigation.chooseView('stocks');
    },
  });

  const stockDetail = createStockDetail({workspace, account, quotes, catalog, preferredName, renderIcons: () => import('./icons.js').then(({renderIcons}) => renderIcons()),
    openReport: (runId) => navigation.chooseView('research', {runId, focus: true}), openMind: conversation.openMindStock, openResearch: conversation.researchStock,
    openChanResearch: (context) => conversation.researchStock(context.symbol, context),
    openTrade: (symbol, side) => paper.openFill(symbol, null, side, {fromStock: true}), paperPosition: paper.position,
    addWatch(symbol) {
      const sector = Object.keys(catalog).find((key) => catalog[key].some((stock) => stock.symbol === symbol)) ?? '';
      return navigation.addStock({symbol, sector, name: preferredName(symbol)});
    },
  });

  const marketCatalog = createMarketCatalog({account, persist: conversation.persistCatalog, openStock: navigation.openStockDetail,
    quotes,
    openPool: navigation.setPool,
    changed() { conversation.renderScope(); navigation.subscribe(); },
    addBacktestGroup(group) {
      navigation.chooseView('portfolio', {focus: true});
      navigation.ensureLazyView('portfolio').then((portfolioBacktest) => portfolioBacktest.addGroup(group));
    },
    research(group) {
      if (!group?.stocks.length) return;
      conversation.preparePageDraft({kind: 'portfolio', title: group.name, symbols: group.stocks.map(row => row.symbol),
        question: `研究「${group.name}」中的标的，各市场按自身交易日和币种呈现，列出需要复核的条件。`});
    },
    researchCatalog({title, symbols, total}) {
      conversation.preparePageDraft({kind: 'catalog', title, symbols, text: `目录筛选共 ${total} 条，本次使用当前页样本。`,
        question: '比较这组证券最近可核实的走势，列出值得继续研究的条件。'});
    },
  });

  const researchSpace = createResearchSpace({workspace, catalog, persist, showEvidence: conversation.renderLedger, revealEvidence: navigation.revealEvidence,
    createStrategy(source, plan) {
      setMarket('CN');
      navigation.chooseView('portfolio', {focus: true});
      navigation.ensureLazyView('portfolio').then((portfolioBacktest) => portfolioBacktest.fromResearch(source, plan));
    },
    reviewReport({id, title, text, symbols, rows}) {
      conversation.preparePageDraft({kind: rows ? 'ranked' : 'report', title, text, symbols, rows, sourceNode: runNode(id),
        question: rows ? '按筛选排名逐只复核行情与财务摘要，列出需要继续验证的条件。' : '复核附带报告中的论点、证据和待验证事项。'});
    },
    setTrackingSource: tracking.setSource,
    openMind: (run) => navigation.chooseView('mind', {nodeId: runNode(run.turn.id)}),
    openStock: conversation.openMindStock,
    openSector: (sector) => navigation.chooseView('mind', {nodeId: 'sector:' + sector}),
    stockName: preferredName,
    addWatch(symbol, boards) {
      const sector = boards.find((board) => catalog[board]?.some((item) => item.symbol === symbol))
        ?? Object.keys(catalog).find((board) => catalog[board].some((item) => item.symbol === symbol))
        ?? (boards.length === 1 && Object.hasOwn(sectorNames, boards[0]) ? boards[0] : '');
      return navigation.addStock({symbol, sector, name: preferredName(symbol)});
    },
    openConversation: conversation.openConversation,
  });

  const paperStrategies = createPaperStrategy({account, openStock: navigation.openStockDetail,
    openPaper() { setMarket('CN'); navigation.chooseView('paper', {focus: true}); },
    openSource(id) { navigation.chooseView('portfolio', {focus: true}); navigation.ensureLazyView('portfolio').then((portfolioBacktest) => portfolioBacktest.openSaved(id)); },
    openFill: fillId => navigation.chooseView('paper', {fillId, focus: true}),
    onFill: () => paper.refresh(),
  });

  return {
    workspaceShell, planEditor, tracking, paper, modelSettings, agentWorkbench, stationBrief, candidates,
    marketOverview, stockDetail, marketCatalog, researchSpace, paperStrategies,
    // Dependency bundles for the lazy modules, consumed by lazy-workspaces.js.
    mindDeps: {account, threads: () => workspace.threads, reportFiles: () => workspace.reportFiles,
      catalog, persist, renderIcons: () => import('./icons.js').then(({renderIcons}) => renderIcons()), showEvidence: conversation.renderLedger,
      openConversation: conversation.openConversation,
      openRun: ({turn}) => navigation.chooseView('research', {runId: turn.id, focus: true}),
      startResearch(symbol) {
        if (symbol) conversation.researchStock(symbol);
        else { conversation.newThread(); navigation.focusResearch(); }
      },
      openFollowup(node, scope) {
        const summary = node.kind === 'run' ? '继续复核：' + node.title : node.kind === 'stock'
          ? '分析 ' + displayTicker(node.symbol) + ' 的多周期趋势与放量突破' : '继续研究：' + node.title;
        const material = [node.note, node.row?.url, node.run?.turn?.content].filter(Boolean).join('\n\n') || node.title;
        conversation.preparePageDraft({kind: 'mind', title: node.title, text: material, symbols: scope.symbols, question: summary, scopeKey: 'mind',
          prepare() { navigation.setMindDraft({id: node.id, title: node.title, scope: {...scope, mind_pool: true}}); }});
      },
      openPaper(symbol, node) {
        navigation.chooseView('paper');
        paper.openFill(symbol, {id: node.id, title: node.title, symbol});
      }},
    portfolioDeps: {account, openStock: navigation.openStockDetail,
      connectPaper: run => paperStrategies.openDeploy(run),
      openResearch(source) {
        const found = source && researchRuns(workspace.threads, account().id, workspace.reportFiles)
          .find(({turn, thread}) => turn.id === source.turn_id && thread.id === source.thread_id);
        if (!found) { notify('当前工作区找不到这条原始研究。'); return; }
        setMarket('CN');
        navigation.chooseView('research', {runId: found.turn.id, focus: true});
        if (source.kind === 'conversation') conversation.openConversation(found);
      }},
    evolutionDeps: {
      getAccount: () => workspace.active,
      accountStocks: () => account()?.stocks ?? [],
      isVisible: () => navigation.activeView === 'evolution',
      openBacktest(runId) { navigation.chooseView('portfolio', {focus: true}); navigation.ensureLazyView('portfolio').then((portfolioBacktest) => portfolioBacktest.openSaved(runId)); },
      openPaper() { setMarket('CN'); navigation.chooseView('paper', {focus: true}); },
    },
    // Extra names the research-run module reaches through workspaceModules.
    skills, screeningDraft, defaultPlan, planEditor, thread: () => workspace.threads.find((item) => item.id === workspace.activeThreads[workspace.active]),
    selectedMarket, composerScope, setChartDraft: conversation.setChartDraft, setPageDraft: conversation.setPageDraft,
    renderThreads: navigation.renderThreads, researchViewer: () => 'guest', followingLatest: true,
  };
}