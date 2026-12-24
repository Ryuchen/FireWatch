export const portfolio_backtestTemplate = `
      <section id="portfolio-backtest-view" class="market-overview" aria-labelledby="portfolio-title" hidden>
        <header class="market-workspace-heading">
          <div><h1 id="portfolio-title" tabindex="-1">策略回测</h1><p id="portfolio-account"></p></div>
        </header>
        <section class="panel market-block portfolio-panel" aria-label="回测设置">
          <div class="portfolio-heading">
            <h2>策略模板 · 同日信号对比</h2>
            <label class="field" id="portfolio-history-field" hidden>回测历史<select id="portfolio-history"></select></label>
          </div>
          <div class="strategy-library">
            <div class="strategy-version-bar">
              <label class="field">策略版本<select id="strategy-version"><option value="">内置放量突破</option></select></label>
              <button type="button" class="button" id="strategy-new">新建策略</button>
              <button type="button" class="button" id="strategy-revise" hidden>创建新版本</button>
              <button type="button" class="button" id="strategy-source" hidden>查看原始研究</button>
            </div>
            <p class="market-caption" id="strategy-library-status" role="status" hidden></p>
            <details class="portfolio-details" id="strategy-version-rules" hidden>
              <summary>版本规则与变更</summary><div id="strategy-rule-summary" class="portfolio-detail-content"></div>
            </details>
          </div>
          <form id="portfolio-form">
            <div class="portfolio-fields">
              <label class="field">开始日期<input name="start" type="date" required></label>
              <label class="field">结束日期<input name="end" type="date" required></label>
              <label class="field">起始资金（元）<input name="capital" type="number" step="0.01" min="1" max="100000000" value="200000" required></label>
              <label class="field">样本名称<input name="label" maxlength="80" placeholder="例如：港口概念"></label>
              <div class="field portfolio-symbols" id="portfolio-symbol-field"><label for="portfolio-symbols-input">样本股票名称（可多选）</label><div class="stock-capsule-box" id="portfolio-symbols-box"><input id="portfolio-symbols-input" type="text" data-placeholder="输入股票名称后回车或点选候选" placeholder="输入股票名称后回车或点选候选" autocomplete="off"></div><input type="hidden" name="symbols" value=""><div class="stock-suggest-list" id="portfolio-symbols-suggest" hidden></div><p class="stock-capsule-status">点选候选加入胶囊；全部移除则使用本账户 A 股自选</p></div>
            </div>
            <div class="portfolio-actions">
              <button type="submit" class="button button-accent">运行两版回测</button>
              <p class="market-caption" id="portfolio-data-note">默认使用本地日线，缺失时尝试从腾讯财经补齐。</p>
            </div>
            <details class="portfolio-details portfolio-advanced" id="portfolio-advanced">
              <summary>高级选项<span id="portfolio-advanced-selection" class="market-caption"></span></summary>
              <div class="portfolio-detail-content">
                <label class="field">导入历史行情（可选）<input name="dataset" type="file" data-file-drop accept=".json,application/json" aria-describedby="portfolio-upload-note"></label>
                <p class="market-caption" id="portfolio-upload-note">导入文件可附 15 分钟线参与排名。</p>
                <details class="portfolio-details" id="portfolio-concepts">
                  <summary>按概念板块分组</summary>
                  <div class="portfolio-detail-content">
                    <div class="portfolio-archive-search">
                      <label class="field">历史概念板块<input id="portfolio-board-query" type="search" maxlength="80" placeholder="名称或腾讯概念代码"></label>
                      <button type="button" class="button" id="portfolio-board-search">查找板块</button>
                    </div>
                    <p class="market-caption">按首个交易日查找板块，回测逐日使用上海时间 15:00 及以前最近归档的成分。</p>
                    <p class="market-caption" id="portfolio-board-feedback" role="status" hidden></p>
                    <ul class="portfolio-board-matches" id="portfolio-board-matches" aria-label="历史概念搜索结果" hidden></ul>
                    <div id="portfolio-concept-rows"></div>
                    <div><button type="button" class="button" id="portfolio-concept-add">手工添加固定成分</button></div>
                  </div>
                </details>
                <label class="portfolio-walk-toggle"><input name="require_complete_ranking" type="checkbox" class="preference-switch" role="switch"> 仅在全部成分行情齐备时确认第一名</label>
                <div class="portfolio-details portfolio-walk-settings">
                  <label class="portfolio-walk-toggle"><input name="walk_enabled" type="checkbox" class="preference-switch" role="switch" aria-controls="portfolio-walk-fields"> 加做滚动样本外验证</label>
                  <div id="portfolio-walk-fields" class="portfolio-detail-content" hidden>
                    <div class="portfolio-fields">
                      <label class="field">训练窗（交易日）<input name="training_sessions" type="number" step="1" min="5" max="366" value="15" required disabled></label>
                      <label class="field">验证窗（交易日）<input name="test_sessions" type="number" step="1" min="2" max="365" value="5" required disabled></label>
                    </div>
                    <p class="market-caption">每轮先比扣费后盈亏，再比回撤，两项都相同时选原规则。验证窗共享资金与持仓，只切换新信号的入选规则。</p>
                  </div>
                </div>
              </div>
            </details>
            <details class="portfolio-details portfolio-rules">
              <summary>内置规则与行情文件格式</summary>
              <p>集中度规则在每个概念内每天只取第一名。多个概念同时选中一只股票时合并为一次委托，该股未成交时当天不递补。</p>
              <p>两版使用同一份历史快照。收盘价高于前 20 个交易日最高价且量比至少 1.5 倍时触发，下一交易日按开盘价撮合。单只上限 10%，最多 4 只，预留起始资金的 60%。跌回突破位或持满 3 个有行情的交易日后，下一交易日尝试卖出。</p>
              <p>佣金双边 2.5 基点（每笔最低 ¥5），过户费双边 0.1 基点，模拟卖出税费 5 基点，滑点成本双边 5 基点。开盘保护统一按 ±10% 模拟，未卖出的仓位按期末收盘价估值。</p>
              <p><code>names</code> 按股票代码组织名称，<code>data</code> 按代码提供 <code>raw</code>、<code>qfq</code> 和可选的 <code>m15</code>，深证 A 指代码为 <code>sz399107</code>。每根行情包含 <code>open</code>、<code>high</code>、<code>low</code>、<code>close</code> 和 <code>volume</code>。日线用 <code>date</code>，15 分钟线用带时区的 <code>time</code>。</p>
              <p>行情文件的 <code>groups</code> 可填写腾讯概念代码 <code>catalog_board</code> 以逐日读取本地归档，也可用 <code>name</code>、<code>symbols</code> 和可选的 <code>as_of</code> 指定固定成分。页面已选板块优先。</p>
            </details>
          </form>
          <p id="portfolio-status" class="portfolio-status" role="status" hidden></p>
        </section>
        <section id="portfolio-results" class="panel market-block portfolio-panel" aria-label="回测结果" hidden></section>
      </section>
      <dialog id="strategy-editor" aria-labelledby="strategy-editor-title">
        <form class="dialog-panel" id="strategy-editor-form">
          <header><h2 id="strategy-editor-title">新建策略</h2></header>
          <p id="strategy-editor-source" class="market-caption" hidden></p>
          <label class="field">策略名称<input name="name" required maxlength="80" autocomplete="off"></label>
          <fieldset><legend>入场与排名</legend><div class="strategy-edit-fields" id="strategy-entry-fields"></div></fieldset>
          <fieldset><legend>仓位与退出</legend><div class="strategy-edit-fields" id="strategy-risk-fields"></div></fieldset>
          <details class="portfolio-details" id="strategy-exposure">
            <summary>开仓敞口上限</summary>
            <div class="portfolio-detail-content">
              <div class="strategy-edit-fields" id="strategy-exposure-fields"></div>
              <p class="market-caption">按成交后人民币持仓市值占扣费后账户净值的比例计算。板块取信号日的所选概念，同一持仓在每个所属板块全额计入。</p>
            </div>
          </details>
          <details class="portfolio-details"><summary>模拟费用与滑点</summary>
            <div class="strategy-edit-fields" id="strategy-cost-fields"></div>
          </details>
          <p class="market-caption" id="strategy-template-note">收盘评估，下个交易日开盘先卖后买。持仓跌回突破位或达到持有期限时退出。</p>
          <p id="strategy-editor-status" class="error" role="alert"></p>
          <footer class="workspace-actions"><button type="button" class="button" id="strategy-edit-cancel">取消</button>
            <button type="submit" class="button button-accent">保存版本</button></footer>
        </form>
      </dialog>
`;
