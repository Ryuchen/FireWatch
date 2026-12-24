export const detailTemplate = `
      <section id="detail-view" class="stock-detail" aria-labelledby="detail-title" hidden>
        <header class="panel stock-detail-head">
          <div class="stock-detail-top">
            <button type="button" class="button" id="detail-back" aria-label="返回"><i data-lucide="arrow-left"></i><span>返回</span></button>
            <div class="stock-detail-quote">
              <div><h1 id="detail-title" tabindex="-1"></h1><p id="detail-meta"></p></div>
              <div><p id="detail-price"></p><p id="detail-change"></p></div>
            </div>
            <p id="detail-as-of" class="market-caption"></p>
            <div id="detail-actions" class="workspace-actions">
              <button type="button" class="button" id="detail-watch"><i data-lucide="bookmark-plus"></i><span>加入自选</span></button>
              <button type="button" class="button" id="detail-mind"><i data-lucide="git-fork"></i> 选股脑图</button>
              <button type="button" class="button button-accent" id="detail-research"><i data-lucide="messages-square"></i> 发起研究</button>
            </div>
          </div>
          <dl id="detail-snapshot" class="detail-metrics"></dl>
          <details id="detail-trade" class="detail-trade">
            <summary><strong>模拟交易</strong><span id="detail-paper-position" aria-live="polite"></span></summary>
            <div class="workspace-actions">
              <button type="button" class="button paper-buy" id="detail-paper-buy" aria-haspopup="dialog"><i data-lucide="plus"></i> 模拟买入</button>
              <button type="button" class="button paper-sell" id="detail-paper-sell" aria-haspopup="dialog"><i data-lucide="minus"></i> 模拟卖出</button>
            </div>
          </details>
        </header>
        <p id="detail-alert" class="error" role="alert"></p>
        <div id="detail-tabs" class="panel detail-tabs" role="tablist" aria-label="个股详情">
          <button id="detail-tab-market" type="button" role="tab" aria-selected="true" data-detail-tab="market">行情</button>
          <button id="detail-tab-profile" type="button" role="tab" aria-selected="false" tabindex="-1" data-detail-tab="profile">公司概况</button>
          <button id="detail-tab-news" type="button" role="tab" aria-selected="false" tabindex="-1" data-detail-tab="news">新闻公告</button>
          <button id="detail-tab-financials" type="button" role="tab" aria-selected="false" tabindex="-1" data-detail-tab="financials">财务指标</button>
          <button id="detail-tab-holders" type="button" role="tab" aria-selected="false" tabindex="-1" data-detail-tab="holders">股东变化</button>
        </div>
        <div id="detail-panel-market" class="detail-tab-panel" role="tabpanel" aria-labelledby="detail-tab-market">
        <div class="detail-quote-grid">
          <section class="panel market-block stock-chart-block" aria-labelledby="detail-chart-title">
            <div class="detail-chart-toolbar">
              <div class="market-section-head">
                <h2 id="detail-chart-title">行情走势</h2>
                <div class="chart-controls">
                  <label class="chart-provider" for="detail-provider"><span class="sr-only">数据源</span><select id="detail-provider"><option value="">自动回退</option></select></label>
                  <label class="chart-adjust" for="detail-adjust"><span class="sr-only">复权</span><select id="detail-adjust"><option value="qfq">前复权</option><option value="raw">不复权</option></select></label>
                </div>
              </div>
              <details id="detail-chart-tools" class="detail-disclosure" hidden>
                <summary aria-label="指标与绘图"><i data-lucide="sliders-horizontal" aria-hidden="true"></i><span>指标与绘图</span></summary>
                <div class="detail-chart-tools">
                  <div class="detail-drawing-tools" role="group" aria-label="K 线绘图工具">
                    <button type="button" class="button" data-chart-tool="pan" aria-pressed="true" aria-controls="detail-canvas">平移</button>
                    <button type="button" class="button" data-chart-tool="line" aria-pressed="false" aria-controls="detail-canvas">画线</button>
                    <button type="button" class="button" data-chart-tool="rectangle" aria-pressed="false" aria-controls="detail-canvas">画方块</button>
                    <button type="button" class="button" data-chart-tool="edit" aria-pressed="false" aria-controls="detail-canvas">编辑标注</button>
                    <button type="button" class="button" id="detail-chart-delete" disabled>删除所选标注</button>
                    <button type="button" class="button" id="detail-chart-undo" disabled>撤销标注</button>
                  </div>
                  <div class="detail-study-tools" role="group" aria-label="K 线指标">
                    <label for="detail-main-study">主图<select id="detail-main-study"><option value="ma">MA</option><option value="ema">EMA</option><option value="boll">BOLL</option><option value="none">关闭叠加</option></select></label>
                    <label for="detail-lower-study">副图<select id="detail-lower-study"><option value="none">不显示</option><option value="macd">MACD</option><option value="rsi">RSI</option><option value="kdj">KDJ</option><option value="atr">ATR</option><option value="obv">OBV</option><option value="wr">W%R</option><option value="cci">CCI</option><option value="dmi">DMI / ADX</option></select></label>
                  </div>
                  <fieldset class="detail-chan-tools">
                    <legend>缠论识别</legend>
                    <label><input type="checkbox" data-chan-layer="fractals" aria-controls="detail-canvas"> 分型</label>
                    <label><input type="checkbox" data-chan-layer="strokes" aria-controls="detail-canvas"> 笔</label>
                    <label><input type="checkbox" data-chan-layer="segments" aria-controls="detail-canvas"> 线段</label>
                    <label><input type="checkbox" data-chan-layer="zones" aria-controls="detail-canvas"> 中枢</label>
                    <button type="button" class="button" id="detail-chan-research" disabled>带入研究</button>
                  </fieldset>
                </div>
              </details>
            </div>
            <div id="detail-periods" class="detail-periods" role="group" aria-label="行情周期"></div>
            <p id="detail-drawing-status" class="market-caption detail-drawing-status" role="status"></p>
            <div class="detail-chart-status">
              <p id="detail-chart-status" class="market-caption" role="status" tabindex="-1"></p>
              <button type="button" id="detail-chart-retry" class="button" hidden>重试</button>
            </div>
            <p id="detail-chart-readout" class="detail-chart-readout" role="status" aria-live="off"></p>
            <ul id="detail-study-legend" class="detail-study-legend" aria-label="当前 K 线指标值"></ul>
            <div class="detail-price-figure">
              <canvas id="detail-canvas" class="detail-canvas" tabindex="-1" hidden aria-label="交互式行情图" aria-describedby="detail-chart-help"></canvas>
              <div id="detail-price-tip" class="detail-price-tip" aria-hidden="true" hidden>
                <time></time><strong class="market-number"></strong>
              </div>
            </div>
          </section>
          <aside class="detail-market-rail" aria-label="量能和盘口">
            <section class="panel market-block detail-volume-block" aria-labelledby="detail-volume-title">
              <div class="market-section-head"><h2 id="detail-volume-title">量能</h2><span>报价快照</span></div>
              <p id="detail-volume-as-of" class="market-caption"></p>
              <dl id="detail-volume-metrics" class="detail-metrics detail-side-metrics"></dl>
              <figure id="detail-volume-history" class="detail-volume-history">
                <figcaption>
                  <div><strong>成交量趋势</strong><span id="detail-volume-period"></span></div>
                  <span id="detail-volume-coverage"></span>
                </figcaption>
                <p id="detail-volume-selection" class="detail-volume-selection" hidden>
                  <time id="detail-volume-time" class="market-caption"></time>
                  <strong id="detail-volume-value" class="market-number"></strong>
                </p>
                <canvas id="detail-volume-canvas" class="detail-volume-canvas" aria-hidden="true" hidden></canvas>
                <p id="detail-volume-axis" class="detail-volume-axis" hidden><span id="detail-volume-start"></span><span id="detail-volume-end"></span></p>
                <p id="detail-volume-status" class="market-caption" role="status">暂无所选周期的成交量。</p>
              </figure>
              <div id="detail-chart-inspect" class="detail-chart-inspect" hidden>
                <label class="detail-point" for="detail-point">查看时点<input id="detail-point" type="range" min="0" max="0" value="0" aria-controls="detail-canvas detail-volume-selection"></label>
              </div>
            </section>
            <section class="panel market-block" aria-labelledby="detail-book-title">
              <div class="market-section-head"><h2 id="detail-book-title">盘口</h2><span>最新报价快照</span><button type="button" class="button" id="detail-book-reorder" title="按最新盘口重排" aria-label="按最新盘口重排" hidden>重排</button></div>
              <div id="detail-book"></div>
              <dl id="detail-quote-stats" class="detail-metrics detail-side-metrics"></dl>
            </section>
          </aside>
          <div id="detail-chart-support" class="panel market-block detail-chart-support" hidden>
            <details id="detail-window-controls" class="detail-window-controls detail-disclosure" hidden>
              <summary>调整时间窗口<span id="detail-window-summary"></span></summary>
              <div class="detail-window-toolbar">
                <div class="detail-zoom" role="group" aria-label="调整行情时间窗口">
                  <button class="icon-button" type="button" id="detail-zoom-out" aria-label="缩小行情图" title="缩小"><i data-lucide="minus"></i></button>
                  <button class="icon-button" type="button" id="detail-zoom-in" aria-label="放大行情图" title="放大"><i data-lucide="plus"></i></button>
                  <button class="button" type="button" id="detail-latest" aria-label="回到最新行情">最新</button>
                </div>
                <label id="detail-window-wrap" for="detail-window">区间<select id="detail-window"><option value="45">45 根</option><option value="75" selected>75 根</option><option value="150">150 根</option><option value="0">全部</option><option value="custom" disabled>自定义</option></select></label>
              </div>
              <div id="detail-navigator" class="detail-navigator" role="group" aria-label="拖动选择行情时段">
                <canvas id="detail-overview-canvas" aria-hidden="true"></canvas>
                <div id="detail-brush" class="detail-brush">
                  <button type="button" class="brush-handle" data-edge="start" role="slider" aria-label="窗口起点" aria-controls="detail-canvas detail-content-flow" title="窗口起点"></button>
                  <button type="button" class="brush-handle" data-edge="end" role="slider" aria-label="窗口终点" aria-controls="detail-canvas detail-content-flow" title="窗口终点"></button>
                </div>
              </div>
            </details>
            <p id="detail-chart-help" class="sr-only">方向键和拖动平移窗口，加减键缩放。量能栏里的查看时点控件同时更新两张图。</p>
            <details id="detail-chan-notes" class="detail-history" hidden>
              <summary>缠论识别口径<span id="detail-chan-summary"></span></summary>
              <p class="market-caption">先按走势方向处理 K 线包含关系，确认顶底分型，再连接间隔合格的相反分型。线段为结构候选，阴影框标记笔级重叠区供复核。末笔与重叠区可能随后续 K 线更新。</p>
            </details>
            <details id="detail-drawing-log" class="detail-history" hidden>
              <summary>当前周期标注<span id="detail-drawing-count"></span></summary>
              <ol id="detail-drawing-records" class="detail-drawing-records"></ol>
              <form id="detail-drawing-edit" class="detail-drawing-edit" aria-label="编辑所选标注" hidden>
                <datalist id="detail-drawing-times"></datalist>
                <label>端点一时间<input name="startTime" list="detail-drawing-times" required autocomplete="off"></label>
                <label>端点一价格<input name="startPrice" type="number" step="any" min="0" required></label>
                <label>端点二时间<input name="endTime" list="detail-drawing-times" required autocomplete="off"></label>
                <label>端点二价格<input name="endPrice" type="number" step="any" min="0" required></label>
                <button type="submit" class="button">保存端点</button>
              </form>
            </details>
            <a id="detail-chart-source" class="market-source" hidden target="_blank" rel="noopener noreferrer">行情原始数据</a>
            <details id="detail-history" class="detail-history" hidden><summary>查看行情数据<span id="detail-history-caption"></span></summary><div id="detail-history-table"></div></details>
          </div>
        </div>
          <section id="detail-capital" class="panel market-block" aria-labelledby="detail-capital-title" hidden>
            <div class="market-section-head"><h2 id="detail-capital-title">资金流向</h2><a id="detail-source-flow" class="market-source" target="_blank" rel="noopener noreferrer" hidden>东方财富 · 日度数据</a></div>
            <div id="detail-content-flow" class="detail-tab-content"></div>
          </section>
          <section id="detail-reports-section" class="panel market-block" aria-labelledby="detail-reports-title">
            <div class="market-section-head"><h2 id="detail-reports-title">我的研究</h2></div>
            <div id="detail-reports"></div>
          </section>
        </div>
        <div id="detail-panel-profile" class="detail-tab-panel" role="tabpanel" aria-labelledby="detail-tab-profile" hidden>
          <section id="security-catalog-detail" class="panel market-block security-catalog-detail" aria-labelledby="security-tags-title">
            <div class="market-section-head"><h2 id="security-tags-title">股票画像</h2><span>证券名录</span></div>
            <p id="security-profile-status" class="market-caption" role="status"></p>
            <ul id="security-tags" class="catalog-tags" aria-label="基础信息"></ul>
            <dl id="security-profile" class="security-profile"></dl>
            <h3 id="security-concepts-title" hidden>概念分类</h3>
            <ul id="security-concepts" class="catalog-tags" aria-labelledby="security-concepts-title"></ul>
          </section>
          <section class="panel market-block" aria-labelledby="detail-profile-title">
            <div class="market-section-head"><h2 id="detail-profile-title">公司概况</h2><a id="detail-source-profile" class="market-source" target="_blank" rel="noopener noreferrer" hidden>东方财富资料</a></div>
            <div id="detail-content-profile" class="detail-tab-content"></div>
          </section>
        </div>
        <div id="detail-panel-news" class="detail-tab-panel" role="tabpanel" aria-labelledby="detail-tab-news" hidden>
          <div class="detail-columns detail-bottom">
            <section class="panel market-block" aria-labelledby="detail-news-title">
              <div class="market-section-head"><h2 id="detail-news-title">媒体新闻</h2><a id="detail-source-news" class="market-source" target="_blank" rel="noopener noreferrer" hidden>东方财富资讯</a></div>
              <div id="detail-content-news" class="detail-tab-content"></div>
            </section>
            <section class="panel market-block" aria-labelledby="detail-disclosures-title">
              <div class="market-section-head"><h2 id="detail-disclosures-title">公司公告</h2><a id="detail-issuer" class="market-source" target="_blank" rel="noopener noreferrer"></a></div>
              <div id="detail-disclosures"></div>
            </section>
          </div>
        </div>
        <div id="detail-panel-financials" class="detail-tab-panel" role="tabpanel" aria-labelledby="detail-tab-financials" hidden>
          <section class="panel market-block" aria-labelledby="detail-financials-title">
            <div class="market-section-head"><h2 id="detail-financials-title">主要财务指标</h2><a id="detail-source-financials" class="market-source" target="_blank" rel="noopener noreferrer" hidden>东方财富资料</a></div>
            <div id="detail-content-financials" class="detail-tab-content"></div>
          </section>
          <section class="panel market-block" aria-labelledby="detail-fundamentals-title">
            <div class="market-section-head"><h2 id="detail-fundamentals-title">行情估值</h2><span>腾讯财经快照</span></div>
            <dl id="detail-valuation" class="detail-metrics"></dl>
          </section>
          <section class="panel market-block" aria-labelledby="detail-filings-title">
            <div class="market-section-head"><h2 id="detail-filings-title">近期财报原件</h2><a id="detail-financial-issuer" class="market-source" target="_blank" rel="noopener noreferrer"></a></div>
            <div id="detail-financials"></div>
          </section>
        </div>
        <div id="detail-panel-holders" class="detail-tab-panel" role="tabpanel" aria-labelledby="detail-tab-holders" hidden>
          <section class="panel market-block" aria-labelledby="detail-holders-title">
            <div class="market-section-head"><h2 id="detail-holders-title">股东变化</h2><a id="detail-source-holders" class="market-source" target="_blank" rel="noopener noreferrer" hidden>东方财富资料</a></div>
            <div id="detail-content-holders" class="detail-tab-content"></div>
          </section>
        </div>
      </section>
`;
