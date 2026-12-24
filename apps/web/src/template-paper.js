export const paperTemplate = `
      <section class="paper-view panel" id="paper-view" aria-labelledby="paper-title" hidden>
        <header class="workspace-heading">
          <div><h1 id="paper-title" tabindex="-1">模拟盘</h1><p id="paper-account"></p></div>
          <div class="workspace-actions"><button type="button" class="button" id="paper-agent-research" disabled>研究持仓标的</button><button type="button" class="button button-accent" id="paper-trade" aria-haspopup="dialog"><i data-lucide="plus"></i> 模拟成交</button></div>
        </header>
        <p id="paper-status" class="paper-status" role="status"></p>
        <section id="paper-linked-fill" class="paper-linked-fill" aria-labelledby="paper-linked-title" hidden>
          <div class="market-section-head"><h2 id="paper-linked-title" tabindex="-1">关联模拟成交</h2><button class="button" id="paper-linked-close" type="button">收起</button></div>
          <p id="paper-linked-status" class="market-caption" role="status"></p>
          <div id="paper-linked-content"></div>
        </section>
        <section class="panel market-block" id="account-reference" aria-labelledby="account-reference-title" hidden>
          <div class="market-section-head"><h2 id="account-reference-title">交易策略</h2><span>仅用于研究和模拟</span></div>
          <p id="account-reference-status" class="market-caption" role="status"></p>
          <div id="account-reference-content"></div>
        </section>
        <div id="paper-content"></div>
        <details class="portfolio-details paper-strategy-panel" id="paper-strategy-panel">
          <summary>模拟策略</summary>
          <div class="portfolio-detail-content">
            <p id="paper-strategy-empty" class="market-caption">可从「策略回测」接入一版固定规则。</p>
            <details class="portfolio-details" id="paper-account-controls" hidden>
              <summary>账户风控 <span class="market-caption" id="paper-control-mode"></span></summary>
              <div class="portfolio-detail-content">
                <div class="paper-control-toolbar">
                  <span class="market-caption" id="paper-control-scope"></span>
                  <button class="button" type="button" id="paper-control-toggle" aria-haspopup="dialog" disabled>暂停开仓</button>
                  <button class="button danger" type="button" id="paper-control-cancel" aria-haspopup="dialog" disabled>批量撤单</button>
                  <button class="button" type="button" id="paper-control-reload">刷新风控</button>
                </div>
                <p class="paper-status" id="paper-control-notice" role="status" hidden></p>
                <details class="portfolio-details">
                  <summary>风控操作记录</summary>
                  <div class="portfolio-detail-content">
                    <ol id="paper-control-events" class="paper-order-events"></ol>
                    <p class="market-caption" id="paper-control-empty">暂无操作记录</p>
                    <button class="button" type="button" id="paper-control-older" hidden>更早的操作</button>
                  </div>
                </details>
              </div>
            </details>
            <div class="paper-strategy-controls" id="paper-strategy-controls" hidden>
              <label class="field">当前策略<select id="paper-strategy-select"></select></label>
              <button class="button button-accent" id="paper-strategy-prepare" type="button">生成下一交易日计划</button>
              <button class="button" id="paper-strategy-source" type="button">查看关联回测</button>
              <button class="button" id="paper-strategy-refresh" type="button">刷新状态</button>
            </div>
            <div class="paper-strategy-controls" id="paper-strategy-plan-controls" hidden>
              <label class="field">执行计划<select id="paper-strategy-plans"></select></label>
              <label class="field">模拟撮合方式<select id="paper-strategy-matching">
                <option value="open">按开盘价撮合</option>
                <option value="book_ioc">开盘限价 · 对手一档</option>
              </select></label>
              <button class="button" id="paper-strategy-preview" type="button" disabled>开盘预检</button>
              <button class="button button-accent" id="paper-strategy-execute" type="button" disabled>确认开盘模拟成交</button>
            </div>
            <p id="paper-strategy-status" class="paper-status" role="status" hidden></p>
            <section id="paper-strategy-preparation" class="portfolio-details portfolio-detail-content" aria-live="polite" hidden></section>
            <div id="paper-strategy-result" class="portfolio-detail-content"></div>
            <details class="portfolio-details" id="paper-order-register" hidden>
              <summary>策略委托记录</summary>
              <div class="portfolio-detail-content">
                <form id="paper-order-filters" class="paper-history-filter">
                  <label class="field">委托状态<select name="state">
                    <option value="">全部状态</option><option value="pending">待确认</option>
                    <option value="filled">已成交</option><option value="cancelled">已撤单</option>
                    <option value="partial">部分成交，余量已撤</option><option value="unfilled">未成交，全部已撤</option>
                    <option value="blocked">已拦截</option><option value="expired">到期未确认</option>
                    <option value="withdrawn">计划已移出</option>
                  </select></label>
                  <label class="field">股票代码<input name="symbol" autocomplete="off" placeholder="如 600018.SH"></label>
                  <button type="submit" class="button">筛选</button>
                </form>
                <p id="paper-order-list-status" class="market-caption" role="status"></p>
                <div id="paper-order-list"></div>
                <div class="workspace-actions" id="paper-order-paging" hidden>
                  <button class="button" type="button" id="paper-order-prev">上一页</button>
                  <button class="button" type="button" id="paper-order-next">下一页</button>
                </div>
              </div>
            </details>
            <details class="portfolio-details" id="paper-strategy-performance" hidden>
              <summary>策略绩效</summary>
              <div id="paper-strategy-performance-output" class="portfolio-detail-content"></div>
            </details>
          </div>
        </details>
        <section class="paper-history" aria-label="交易台账">
          <div class="pool-tabs" role="group" aria-label="交易记录类型">
            <button type="button" data-journal="fills" aria-pressed="true">历史成交</button>
            <button type="button" data-journal="closures" aria-pressed="false">清仓盈亏</button>
          </div>
          <form id="paper-history-filter" class="paper-history-filter">
            <label class="field">股票代码<input name="symbol" maxlength="24" placeholder="全部股票"></label>
            <label class="field">方向<select name="side"><option value="">全部</option><option value="buy">买入</option><option value="sell">卖出</option></select></label>
            <button class="button" type="submit">筛选</button><button class="button" type="reset">重置</button>
            <button class="button" id="paper-history-cycle" type="button" hidden></button>
          </form>
          <p id="paper-history-status" class="market-caption" role="status"></p>
          <div id="paper-history-grid"></div>
          <button class="button" id="paper-history-more" type="button" hidden>加载更多</button>
        </section>
      </section>
      <dialog class="paper-order-dialog" id="paper-order-cancel" aria-labelledby="paper-order-cancel-title">
        <form class="dialog-panel" id="paper-order-cancel-form">
          <header><h2 id="paper-order-cancel-title">撤回模拟委托</h2></header>
          <p id="paper-order-cancel-label" class="dialog-context"></p>
          <label class="field">撤单备注（选填）<input name="reason" maxlength="160" autocomplete="off"></label>
          <p id="paper-order-cancel-error" class="error" role="alert"></p>
          <footer class="workspace-actions"><button class="button" type="button" data-close="paper-order-cancel">返回</button>
            <button type="submit" class="button danger">确认撤单</button></footer>
        </form>
      </dialog>
      <dialog class="paper-order-dialog" id="paper-control-dialog" aria-labelledby="paper-control-title">
        <form class="dialog-panel" id="paper-control-form">
          <header><h2 id="paper-control-title"></h2></header>
          <p class="dialog-context" id="paper-control-description"></p>
          <label class="field">操作备注（选填）<input name="reason" maxlength="160" autocomplete="off"></label>
          <p class="error" id="paper-control-error" role="alert"></p>
          <footer class="workspace-actions"><button class="button" type="button" data-close="paper-control-dialog">返回</button>
            <button type="submit" class="button" id="paper-control-submit">确认</button></footer>
        </form>
      </dialog>
      <dialog class="paper-order-dialog" id="paper-order-trail" aria-labelledby="paper-order-trail-title">
        <div class="dialog-panel">
          <header><h2 id="paper-order-trail-title">委托历程</h2></header>
          <p id="paper-order-trail-context" class="dialog-context"></p>
          <div id="paper-order-trail-content"></div>
          <footer class="workspace-actions" id="paper-order-trail-actions">
            <button class="button" type="button" data-close="paper-order-trail">关闭</button>
          </footer>
        </div>
      </dialog>
      <dialog id="paper-strategy-deploy" aria-labelledby="paper-strategy-deploy-title">
        <form class="dialog-panel" id="paper-strategy-deploy-form">
          <header><h2 id="paper-strategy-deploy-title">接入模拟盘</h2></header>
          <p id="paper-strategy-deploy-label" class="dialog-context"></p>
          <label class="field">固定回测规则<select name="variant" required>
            <option value="">选择策略规则</option><option value="all">原规则 · 所有确认信号</option><option value="top">集中度限制 · 同日只取第一</option>
          </select></label>
          <p class="dialog-context">收盘生成计划，下一交易日 09:30 至 09:45（上海时间）手动确认开盘模拟成交。登录证券账户按账户费率记账，访客模拟盘沿用回测费用。</p>
          <p id="paper-strategy-deploy-status" class="error" role="alert"></p>
          <footer class="workspace-actions"><button class="button" type="button" data-close="paper-strategy-deploy">取消</button>
            <button class="button button-accent" type="submit">接入策略</button></footer>
        </form>
      </dialog>
`;
