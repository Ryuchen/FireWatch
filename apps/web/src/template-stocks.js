export const stocksTemplate = `
      <section id="stocks-view" class="stock-pool panel" hidden aria-labelledby="pool-title">
        <header class="pool-heading">
          <div><h1 id="pool-title" tabindex="-1"></h1><p id="pool-count"></p></div>
          <button type="button" class="button button-accent" id="stock-open"><i data-lucide="plus"></i> 添加自选</button>
        </header>
        <p id="pool-alert" class="error" role="alert"></p>
        <div class="pool-controls">
          <div class="pool-tabs" aria-label="股票列表">
            <button type="button" data-pool="signals" aria-pressed="true">指标选股</button>
            <button type="button" data-pool="watch" aria-pressed="false">自选</button>
            <button type="button" data-pool="recommended" aria-pressed="false">推荐</button>
            <button type="button" data-pool="trending" aria-pressed="false">热门</button>
            <button type="button" data-pool="catalog" aria-pressed="false">市场目录</button>
            <button type="button" data-pool="portfolio" aria-pressed="false">股票组合</button>
          </div>
        </div>
        <section class="candidate-screen" id="candidate-screen" aria-label="选股列表" hidden>
          <form id="candidate-filters" role="search" aria-label="股票池筛选">
            <div class="pool-filter-main">
              <label>名称或代码<input type="search" name="q" maxlength="80" placeholder="搜索股票"></label>
              <label class="pool-sector" id="pool-sector-control">板块 <select id="pool-sector"></select></label>
              <label>排序<select name="metric"><option value="">原列表顺序</option><option value="name">证券名称</option><option value="code">代码</option><option value="quote_time">报价时间</option><option value="change_pct">涨跌幅</option><option value="price">最新价</option><option value="amplitude">振幅</option><option value="volume">成交量</option><option value="turnover_amount">成交额</option><option value="turnover_pct">换手率</option><option value="relative_volume">量比</option><option value="pe">市盈率</option><option value="pb">市净率</option><option value="market_cap">总市值</option><option value="float_cap">流通市值</option><option value="from_open">较开盘涨跌</option></select></label>
            </div>
            <div class="pool-filter-actions"><button type="reset" class="button">重置</button><button class="button button-accent" type="submit">应用筛选</button></div>
            <div class="pool-extra">
              <button type="button" class="button pool-filter-open" id="stock-filter-open" aria-haspopup="dialog" aria-controls="stock-filter-drawer">
                <i data-lucide="sliders-horizontal"></i>更多筛选<span id="stock-filter-count" hidden></span>
              </button>
              <dialog id="stock-filter-drawer" class="pool-filter-drawer" aria-labelledby="stock-filter-title">
                <header class="pool-filter-drawer-header">
                  <h2 id="stock-filter-title">股票池筛选</h2>
                  <button type="button" class="icon-button" id="stock-filter-close" aria-label="关闭筛选" autofocus><i data-lucide="x"></i></button>
                </header>
                <div class="pool-filter-extra">
                <fieldset class="pool-filter-basic"><legend>范围与顺序</legend>
                  <label id="candidate-concept">概念名称<input type="search" name="concept" maxlength="80" placeholder="例如 半导体"></label>
                  <div class="pool-range-field"><span>涨跌幅范围（%）</span><span class="pool-range"><input type="number" aria-label="涨跌幅下限" name="minimum" step="any" placeholder="最低"><span>–</span><input type="number" aria-label="涨跌幅上限" name="maximum" step="any" placeholder="最高"></span></div>
                  <label>顺序<select name="direction"><option value="desc">从高到低</option><option value="asc">从低到高</option></select></label>
                </fieldset>
                <div class="pool-shortcuts" role="group" aria-label="快捷筛选">
                  <button type="button" class="button" data-pool-preset="activity">放量上涨</button>
                  <button type="button" class="button" data-pool-preset="valuation">低估值</button>
                  <button type="button" class="button" data-pool-preset="range">低振幅</button>
                </div>
                <fieldset id="pool-valuation"><legend>价格与估值</legend></fieldset>
                <fieldset id="pool-activity"><legend>交易活跃度</legend></fieldset>
                <fieldset><legend>数据范围</legend>
                  <label id="candidate-exchange">交易所<select name="exchange"><option value="">全部</option></select></label>
                  <label>自选状态<select name="watched"><option value="">全部</option><option value="yes">已加自选</option><option value="no">未加自选</option></select></label>
                  <label>报价状态<select name="freshness"><option value="">全部</option><option value="fresh">非过期报价</option><option value="stale">过期快照</option><option value="missing">暂无报价</option></select></label>
                </fieldset>
                </div>
                <footer class="pool-filter-drawer-footer">
                  <p id="stock-filter-preview" role="status"></p>
                  <div class="workspace-actions"><button type="reset" class="button">重置</button><button type="submit" class="button button-accent">应用筛选</button></div>
                </footer>
              </dialog>
            </div>
            <output id="candidate-active" aria-label="已应用筛选条件"></output>
          </form>
          <div class="candidate-caption"><span id="candidate-summary" role="status"></span>
            <div class="pool-result-actions">
              <button type="button" class="button" id="pool-agent-research">研究当前结果</button>
              <button type="button" class="button" id="pool-screening" aria-haspopup="dialog" hidden><i data-lucide="scan-line"></i> 用吹哨人筛选</button>
              <span id="candidate-pages"><button class="button" type="button" id="candidate-prev">上一批</button> <button class="button" type="button" id="candidate-next">下一批</button></span>
            </div>
          </div>
          <p id="pool-details" hidden></p>
          <div class="pool-table-scroll" role="region" aria-label="股票筛选结果" tabindex="0">
            <table class="pool-table"><caption class="sr-only">股票筛选结果及最新报价</caption>
              <thead><tr><th scope="col">证券</th><th scope="col">代码</th><th scope="col">最新价</th><th scope="col">涨跌幅</th><th scope="col">振幅</th><th scope="col">成交量</th><th scope="col">成交额</th><th scope="col" id="candidate-extra-col">换手率</th><th scope="col">报价时间</th><th scope="col">操作</th></tr></thead>
              <tbody id="candidate-results"></tbody>
            </table>
          </div>
        </section>
        <section id="catalog-view" class="catalog-pane" aria-label="证券市场目录" hidden>
          <header class="catalog-head">
            <div><h2>证券市场目录</h2><p id="catalog-status" class="market-caption">正在读取本地目录…</p></div>
            <div class="workspace-actions"><button type="button" id="catalog-research" class="button" disabled>研究当前结果</button><button type="button" id="catalog-backtest" class="button" hidden>加入策略回测</button><button type="button" id="catalog-sync" class="button">同步目录</button></div>
          </header>
          <details class="catalog-coverage">
            <summary>数据覆盖与同步状态<span class="market-accordion-icon" aria-hidden="true"></span></summary>
            <ul id="catalog-coverage"></ul>
            <p><a href="https://stockapp.finance.qq.com/mstats/" target="_blank" rel="noopener noreferrer">腾讯财经行情中心</a></p>
          </details>
          <div class="catalog-actions">
            <div class="pool-tabs" aria-label="目录类型">
              <button type="button" data-catalog-mode="securities" aria-pressed="true">证券</button>
              <button type="button" data-catalog-mode="boards" aria-pressed="false">概念板块</button>
            </div>
            <label id="catalog-target-field">加入到 <select id="catalog-target"></select></label>
          </div>
          <form id="catalog-filters" class="catalog-controls" role="search" aria-label="筛选市场目录">
            <label><span id="catalog-search-label">证券名称或代码</span><input type="search" name="q" maxlength="80" placeholder="例如 600519.SH"></label>
            <label id="catalog-market-field" hidden>市场<select name="market"><option value="">全部市场</option><option value="CN">A 股</option><option value="US">美股</option><option value="HK">港股</option><option value="JP">日经</option><option value="KR">韩国</option><option value="SG">新加坡</option></select></label>
            <button type="submit" class="button">筛选</button>
          </form>
          <button id="catalog-board-clear" class="button" type="button" hidden></button>
          <p id="catalog-feedback" class="catalog-feedback" role="status"></p>
          <div class="catalog-table-scroll" role="region" aria-label="市场目录结果" tabindex="0">
            <table class="catalog-table">
              <caption class="sr-only" id="catalog-caption">证券目录</caption>
              <thead><tr id="catalog-columns"></tr></thead>
              <tbody id="catalog-rows"></tbody>
            </table>
          </div>
          <div class="catalog-actions catalog-page">
            <button type="button" class="button" id="catalog-prev" disabled>上一页</button>
            <span id="catalog-page"></span>
            <button type="button" class="button" id="catalog-next" disabled>下一页</button>
            <button type="button" class="button" id="catalog-lookup" hidden>按代码查找证券</button>
          </div>
        </section>
        <section id="portfolio-view" class="catalog-pane" aria-label="跨市场股票组合" hidden>
          <header class="catalog-head"><div><h2>跨市场股票组合</h2><p class="market-caption">同一组合可包含 A 股、美股、港股、日经、韩国和新加坡证券。报价按原币种展示。</p></div></header>
          <form id="portfolio-create" class="catalog-controls" aria-label="新建股票组合">
            <label>组合名称<input type="text" name="name" maxlength="48" required></label>
            <button type="submit" class="button button-accent">新建组合</button>
          </form>
          <div id="portfolio-controls" hidden>
            <div class="catalog-actions">
              <label>当前组合 <select id="portfolio-select"></select></label>
              <button type="button" class="button" id="portfolio-research">研究组合</button>
              <button type="button" class="button" id="portfolio-reorder" hidden>按最新行情重排</button>
              <button type="button" class="button" id="portfolio-delete" hidden>删除空组合</button>
            </div>
            <form id="portfolio-add" class="catalog-controls" aria-label="按代码加入组合">
              <label>证券代码<input type="text" name="symbol" maxlength="32" placeholder="例如 7203.T、005930.KS 或 D05.SI" required></label>
              <button type="submit" class="button">加入组合</button>
              <button type="button" class="button" id="portfolio-browse">从市场目录挑选</button>
            </form>
            <p id="portfolio-markets" class="market-caption"></p>
            <div class="catalog-table-scroll" role="region" aria-label="组合证券表格" tabindex="0">
              <table class="catalog-table">
                <caption class="sr-only">组合证券与报价</caption>
                <thead><tr><th scope="col">证券</th><th scope="col">代码</th><th scope="col">市场 / 币种</th><th scope="col">最新价</th><th scope="col">涨跌幅</th><th scope="col">报价时间</th><th scope="col">操作</th></tr></thead>
                <tbody id="portfolio-rows"></tbody>
              </table>
            </div>
          </div>
          <p id="portfolio-feedback" class="catalog-feedback" role="status"></p>
        </section>
      </section>
`;
