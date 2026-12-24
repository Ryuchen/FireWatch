// Live quote feed wiring and market/pool rendering: websocket subscription,
// tick handling, market list updates, scene updates and the stock pool tables.
// Extracted from navigation.js unchanged in behavior.
import {inMarket, selectedMarket, setMarket, marketName, marketRows} from './market-scope.js';
import {displayTicker, watchSectorLabels, sectorNames} from './state.js';
import {$, el, button, option, empty} from './dom.js';
import {priceText, changeText, changeSign, quoteTime} from './quote-format.js';
import {workspace, quotes, watchQuotes, catalog, account, preferredName, wsUrl, motionPreference, marketNodes} from './workspace-state.js';
import {activeView, poolView, catalogPool, poolSector, scene, tickSocket, tickRetry, retries, connected, channelError, setTickSocket, setTickRetry, setRetries, setConnected, setChannelError, marketKey, setMarketKey, paperScopeKey, workspaceModules, renderPool, renderScope, openStockDetail, sceneLoad, setScene, setSceneLoad, subscribe, chooseView, setPool, poolCandidates, rankKey, localPoolData, requestRecommendations, refreshOverviewLedger, showSceneFailure, setPaused, updateScene, activeChannelLabel, syncMarketControls, switchMarket, detailReturn} from './navigation.js';

export function subscribedSymbols() {
  const readPool = activeView === 'stocks' && poolView === 'watch';
  const symbols = [];
  if (activeView === 'overview') {
    // The quote subscription is capped. Mark held and sold-today shares before the watch/catalog samples.
    symbols.push(...workspaceModules.paper.symbols().filter(inMarket), ...workspaceModules.marketOverview.paperQuoteSymbols());
  }
  if (!workspace.paused || readPool) symbols.push(...account().stocks.map(stock => stock.symbol));
  if (activeView === 'overview') symbols.push(...workspaceModules.marketOverview.symbols());
  if (activeView === 'stocks' && poolView === 'signals') symbols.push(...workspaceModules.candidates.symbols());
  if (activeView === 'paper') symbols.push(...workspaceModules.paper.symbols().filter(inMarket));
  if (activeView === 'stocks' && poolView === 'portfolio') symbols.push(...workspaceModules.marketCatalog.symbols());
  if (activeView === 'stocks' && ['recommended', 'trending'].includes(poolView)) {
    symbols.push(...poolCandidates().rows.map(stock => stock.symbol));
  }
  if (activeView === 'detail') symbols.unshift(workspaceModules.stockDetail.current());
  if (workspaceModules.paper.tradeSymbol()) symbols.unshift(workspaceModules.paper.tradeSymbol());
  return new Set([...new Set([...symbols, ...workspaceModules.stationBrief.symbols()])].slice(0, 120));
}

let watchOwner;
export function doSubscribe() {
  const symbols = subscribedSymbols();
  if (watchOwner !== account().id || !workspace.sources.quotes) watchQuotes.clear();
  watchOwner = account().id;
  const watched = new Set(account().stocks.map((stock) => stock.symbol));
  for (const symbol of watchQuotes.keys()) if (!watched.has(symbol)) watchQuotes.delete(symbol);
  for (const symbol of quotes.keys()) {
    if (!workspace.sources.quotes || !symbols.has(symbol)) quotes.delete(symbol);
  }
  if (tickSocket?.readyState === WebSocket.OPEN) {
    tickSocket.send(JSON.stringify({type: 'subscribe', symbols: [...symbols], sources: workspace.sources}));
  }
  updateMarket();
  if (activeView === 'paper' || workspaceModules.paper.tradeSymbol()) workspaceModules.paper.updateQuotes();
  if (activeView === 'overview') { workspaceModules.marketOverview.update(); workspaceModules.observatory?.updateQuotes(); }
  if (activeView === 'detail') workspaceModules.stockDetail.update();
  if (activeView === 'stocks' && poolView === 'portfolio') workspaceModules.marketCatalog.updateQuotes();
}

export function connectFeeds() {
  const socket = new WebSocket(wsUrl('/ws/ticks'));
  setTickSocket(socket);
  socket.addEventListener('open', () => {
    setConnected(true);
    setRetries(0);
    doSubscribe();
  });
  socket.addEventListener('message', ({data}) => {
    let frame;
    try { frame = JSON.parse(data); } catch { return; }
    if (frame.type !== 'ticks') return;
    if (frame.sectors) {
      Object.assign(catalog, frame.sectors);
      doSubscribe();
      renderScope();
    }
    setChannelError(Object.keys(frame.status?.provider_errors ?? {}).length > 0);
    const symbols = subscribedSymbols();
    if (workspace.sources.quotes) {
      const watched = new Set(account().stocks.map((stock) => stock.symbol));
      for (const quote of frame.quotes ?? []) {
        if (!symbols.has(quote.symbol) || !['tencent', 'yahoo'].includes(quote.source)) continue;
        quotes.set(quote.symbol, quote);
        if (!workspace.paused && watched.has(quote.symbol)) watchQuotes.set(quote.symbol, quote);
      }
    }
    updateMarket();
    if (activeView === 'paper' || workspaceModules.paper.tradeSymbol()) workspaceModules.paper.updateQuotes();
    if (activeView === 'overview') { workspaceModules.marketOverview.update(); workspaceModules.observatory?.updateQuotes(); }
    if (activeView === 'detail') { workspaceModules.stockDetail.update(); workspaceModules.stockDetail.refreshChart(); }
    if (activeView === 'stocks') renderPool();
    workspaceModules.stationBrief.updateSignals();
  });
  socket.addEventListener('close', () => {
    if (tickSocket !== socket) return;
    setConnected(false);
    setChannelError(false);
    setRetries(retries + 1);
    updateMarket();
    workspaceModules.stationBrief.updateSignals();
    const retryTimer = setTimeout(connectFeeds, Math.min(2 ** retries, 25) * 1000);
    retryTimer?.unref?.();
    setTickRetry(retryTimer);
  });
}

export function updateMarket() {
  const list = $('market-list');
  const stocks = account().stocks;
  const key = JSON.stringify(stocks.map((stock) => [stock.symbol, stock.name]));
  if (key !== marketKey) {
    setMarketKey(key);
    marketNodes.clear();
    list.replaceChildren();
    if (!stocks.length) list.append(empty('这个账户暂无自选股。'));
    for (const stock of stocks) {
      const row = button('', 'quote-row', null, () => openStockDetail(stock.symbol), displayTicker(stock.symbol));
      const names = el('span');
      const name = el('strong');
      const meta = el('small');
      names.append(name, meta);
      const rates = el('span', 'quote-numbers');
      const price = el('span');
      const change = el('span', 'change');
      rates.append(price, change);
      row.append(names, rates);
      list.append(row);
      marketNodes.set(stock.symbol, {row, name, meta, price, change});
    }
  }
  for (const [symbol, refs] of marketNodes) {
    const quote = watchQuotes.get(symbol);
    refs.name.textContent = preferredName(symbol);
    const time = quoteTime(quote);
    const code = displayTicker(symbol);
    refs.meta.textContent = time ? code + ' · ' + time + (quote.stale || !connected ? ' 缓存' : '') : code;
    refs.price.textContent = priceText(quote);
    refs.change.textContent = changeText(quote);
    refs.change.dataset.sign = changeSign(quote);
    refs.row.setAttribute('aria-label', `查看 ${refs.name.textContent} ${code}，价格 ${refs.price.textContent}，涨跌 ${refs.change.textContent}`);
  }
  const market = activeChannelLabel();
  $('market-tag').textContent = market;
  $('market-tag').dataset.active = String(market === '报价已更新' || market === '历史快照');
  $('connection').textContent = connected ? '后端已连接' : retries ? '连接中断' : '正在连接';
  $('connection-dot').dataset.active = String(connected);
  updateScene();
}

export function loadScene() {
  if (!sceneLoad) setSceneLoad(import('./scene.js').then(({mountWatchSignal}) => {
    setScene(mountWatchSignal($('watch-signal'), showSceneFailure));
    setPaused(workspace.paused);
    updateScene();
  }).catch(() => showSceneFailure(true)));
}