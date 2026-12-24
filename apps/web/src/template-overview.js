export const overviewTemplate = `
      <section id="overview-view" class="market-overview" aria-labelledby="overview-title">
        <header class="market-workspace-heading">
          <div><h1 id="overview-title" tabindex="-1">市场观测台</h1><p id="overview-account"></p></div>
          <div class="workspace-actions overview-actions">
            <form id="overview-search" class="market-search" role="search" aria-label="查找证券">
              <label class="sr-only" for="overview-symbol">股票代码或名称</label>
              <input id="overview-symbol" name="symbol" type="search" placeholder="搜索股票代码或名称" maxlength="32" required>
              <button type="submit" class="button" aria-label="查看证券" title="查看证券"><i data-lucide="search"></i></button>
            </form>
          </div>
        </header>
        <p id="overview-feedback" class="market-feedback" role="status"></p>
        <div class="asset-class-bar" aria-label="资产类别切换">
          <div id="asset-class-segments" class="asset-class-segments" role="group">
            <button type="button" data-asset="stocks" aria-pressed="true">股指</button>
            <button type="button" data-asset="etf" aria-pressed="false">ETF</button>
            <button type="button" data-asset="futures" aria-pressed="false">期货</button>
            <button type="button" data-asset="crypto" aria-pressed="false">加密货币</button>
            <button type="button" data-asset="commodity" aria-pressed="false">大宗商品</button>
          </div>
        </div>
        <section id="observatory-breadth" class="panel market-block observatory-breadth-block" aria-labelledby="observatory-breadth-title">
          <div class="market-section-head"><h2 id="observatory-breadth-title">全市场宽度</h2></div>
          <div id="observatory-breadth-body"><p class="market-empty">正在读取全市场宽度…</p></div>
        </section>
        <section id="observatory-watch-groups" class="panel market-block observatory-watch-block" aria-labelledby="observatory-watch-groups-title">
          <div class="market-section-head">
            <h2 id="observatory-watch-groups-title">自选分组观测</h2>
            <label class="observatory-mode-label">分组方式
              <select id="observatory-watch-mode">
                <option value="industry" selected>按行业板块</option>
                <option value="sector">按自选分组</option>
              </select>
            </label>
          </div>
          <div id="observatory-watch-groups-body"><p class="market-empty">正在补全自选行情…</p></div>
        </section>
        <section id="observatory-boards" class="panel market-block observatory-board-block" aria-labelledby="observatory-boards-title">
          <div class="market-section-head">
            <h2 id="observatory-boards-title">板块强弱排行</h2>
            <label class="observatory-mode-label">板块类型
              <select id="observatory-board-kind">
                <option value="industry" selected>一级行业</option>
                <option value="concept">概念热点</option>
              </select>
            </label>
          </div>
          <div id="observatory-boards-body"><p class="market-empty">正在读取板块排行…</p></div>
        </section>
        <section id="observatory-members" class="panel market-block observatory-member-block" aria-labelledby="observatory-members-title">
          <div class="market-section-head"><h2 id="observatory-members-title">板块成分下钻</h2></div>
          <div id="observatory-members-body"><p class="market-empty">点击板块行查看成分股行情。</p></div>
        </section>
        <section id="asset-list-etf" class="panel market-block asset-list-block" aria-labelledby="asset-list-etf-title" hidden>
          <div class="market-section-head">
            <h2 id="asset-list-etf-title">ETF 行情</h2>
            <label class="observatory-mode-label">分类
              <select id="asset-etf-category">
                <option value="all" selected>全部</option>
                <option value="broad">宽基指数</option>
                <option value="industry">行业主题</option>
                <option value="cross_border">跨境海外</option>
                <option value="commodity">商品与黄金</option>
                <option value="bond">债券固收</option>
                <option value="money">货币理财</option>
              </select>
            </label>
          </div>
          <div id="asset-list-etf-body"><p class="market-empty">正在读取 ETF 列表…</p></div>
        </section>
        <section id="asset-list-futures" class="panel market-block asset-list-block" aria-labelledby="asset-list-futures-title" hidden>
          <div class="market-section-head">
            <h2 id="asset-list-futures-title">期货行情</h2>
            <div id="asset-futures-scope" class="asset-futures-scope" role="group" aria-label="期货范围">
              <button type="button" data-scope="main" aria-pressed="true">主力连续</button>
              <button type="button" data-scope="contracts" aria-pressed="false">全部合约</button>
              <button type="button" data-scope="international" aria-pressed="false">国际期货</button>
            </div>
          </div>
          <p class="market-caption">涨跌幅口径：较昨结算。</p>
          <div id="asset-list-futures-body"><p class="market-empty">正在读取期货列表…</p></div>
        </section>
        <section id="asset-list-crypto" class="panel market-block asset-list-block" aria-labelledby="asset-list-crypto-title" hidden>
          <div class="market-section-head"><h2 id="asset-list-crypto-title">加密货币行情</h2></div>
          <div id="asset-list-crypto-body"><p class="market-empty">正在读取加密货币列表…</p></div>
        </section>
        <section id="asset-list-commodity" class="panel market-block asset-list-block" aria-labelledby="asset-list-commodity-title" hidden>
          <div class="market-section-head"><h2 id="asset-list-commodity-title">大宗商品行情</h2></div>
          <div id="asset-list-commodity-body"><p class="market-empty">正在读取大宗商品列表…</p></div>
        </section>
        <dialog id="asset-detail-dialog" class="asset-detail-dialog" aria-labelledby="asset-detail-title">
          <header class="asset-detail-header">
            <h2 id="asset-detail-title">资产详情</h2>
            <button type="button" class="icon-button" id="asset-detail-close" aria-label="关闭资产详情"><i data-lucide="x"></i></button>
          </header>
          <div id="asset-detail-body"></div>
        </dialog>
        <div id="overview-observation">
        <section class="panel market-block overview-indices-block" aria-labelledby="overview-indices-title">
          <div class="market-section-head">
            <div class="index-section-title"><h2 id="overview-indices-title">主要指数</h2><span id="index-quote-source"></span></div>
            <div class="market-indices-tools">
              <span>日内低 / 高</span>
              <div class="market-indices-arrows" role="group" aria-label="滚动主要指数">
                <button id="indices-prev" type="button" class="icon-button" aria-label="向左滚动指数" aria-controls="overview-indices" aria-disabled="true" title="向左滚动指数"><i data-lucide="chevron-left"></i></button>
                <button id="indices-next" type="button" class="icon-button" aria-label="向右滚动指数" aria-controls="overview-indices" title="向右滚动指数"><i data-lucide="chevron-right"></i></button>
              </div>
            </div>
          </div>
          <ul id="overview-indices" class="market-indices" tabindex="0" aria-label="指数行情，使用左右方向键滚动"></ul>
        </section>
        <div class="observation-grid">
          <div class="observation-main">
            <section class="panel market-block" aria-labelledby="overview-watch-title">
              <div class="market-section-head"><h2 id="overview-watch-title">我的自选</h2><div class="workspace-actions"><button type="button" class="button button-accent" id="overview-agent-research">研究自选</button><button type="button" class="button" id="overview-open-pool">管理自选</button></div></div>
              <div id="overview-watch">
                <div class="watch-summary">
                  <div class="watch-monitor" id="scene" role="group" aria-label="自选盯盘">
                    <canvas id="watch-signal" width="38" height="38" aria-hidden="true"></canvas>
                    <div class="watch-monitor-caption">
                      <strong id="phase" role="status">等待行情</strong>
                      <small><span id="scene-provider">报价覆盖 0/0</span><span id="scene-fallback" hidden> · 静态雷达</span></small>
                    </div>
                    <button class="icon-button" type="button" id="motion-toggle" title="暂停自选盯盘" aria-label="暂停自选盯盘"><i data-lucide="pause"></i></button>
                  </div>
                  <div class="watch-breadth-summary">
                    <div class="watch-breadth-rings" id="watch-breadth-rings" aria-hidden="true" hidden>
                      <i data-breadth="up"></i><i data-breadth="down"></i><i data-breadth="flat"></i>
                    </div>
                    <div id="overview-breadth">
                      <div class="breadth-counts" id="watch-counts" hidden>
                        <span>上涨 <b data-breadth-count="up">—</b></span>
                        <span>持平 <b data-breadth-count="flat">—</b></span>
                        <span>下跌 <b data-breadth-count="down">—</b></span>
                      </div>
                      <small id="watch-breadth-date"></small>
                    </div>
                  </div>
                  <div class="watch-sort-actions">
                    <div class="watch-mobile-sort" id="watch-sort-tools">
                      <label class="sr-only" for="watch-sort-key">自选排序列</label>
                      <select id="watch-sort-key"></select>
                      <button class="button" type="button" id="watch-sort-direction" hidden><span aria-hidden="true"></span><span class="watch-direction-label"></span></button>
                    </div>
                    <button class="button overview-sort-reapply" type="button" id="watch-sort-reapply"
                            aria-label="按最新行情重排自选" title="按最新行情重排自选" hidden>重排</button>
                  </div>
                </div>
                <div id="overview-watch-data"></div>
              </div>
            </section>
          </div>
          <aside class="observation-context" aria-label="行情、持仓与研究">
            <section class="panel market-block" aria-labelledby="overview-paper-title">
              <div class="market-section-head"><h2 id="overview-paper-title">我的持仓</h2><button type="button" class="button" id="overview-open-paper">模拟盘</button></div>
              <p id="overview-paper-status" class="market-caption" role="status"></p>
              <div id="overview-paper"></div>
            </section>
            <section class="panel market-block" aria-labelledby="overview-research-title">
              <div class="market-section-head"><h2 id="overview-research-title">最近研究</h2><button type="button" class="button" id="overview-open-research">研究空间</button></div>
              <div id="overview-reports"></div>
            </section>
            <section class="panel market-block" aria-labelledby="overview-sectors-title">
              <div class="market-section-head"><h2 id="overview-sectors-title">板块观察</h2><button type="button" class="button" id="overview-catalog">市场目录</button></div>
              <p class="market-caption">预置研究样本 · 样本平均涨跌幅</p>
              <div id="overview-sectors" class="overview-sectors"></div>
            </section>
          </aside>
        </div>
        </div>
      </section>
`;
