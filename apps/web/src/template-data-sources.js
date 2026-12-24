export const data_sourcesTemplate = `
      <section class="market-overview data-sources-page" id="data-sources-view" aria-labelledby="data-sources-title" hidden>
        <header class="market-workspace-heading">
          <div><h1 id="data-sources-title" tabindex="-1">数据源</h1><p>行情通道能力、健康状态、实时仲裁与本地仓库覆盖</p></div>
          <div class="workspace-actions">
            <button class="button" type="button" id="data-sources-refresh"><i data-lucide="rotate-ccw"></i> <span class="ds-refresh-label">刷新</span></button>
          </div>
        </header>
        <p class="settings-feedback" id="data-sources-feedback" role="status"></p>
        <div class="ds-tabs" role="tablist" aria-label="数据源视图">
          <button type="button" role="tab" class="ds-tab" data-ds-tab="providers" aria-selected="true" aria-controls="ds-panel-providers">服务商目录</button>
          <button type="button" role="tab" class="ds-tab" data-ds-tab="health" aria-selected="false" aria-controls="ds-panel-health">通道健康</button>
          <button type="button" role="tab" class="ds-tab" data-ds-tab="arbitration" aria-selected="false" aria-controls="ds-panel-arbitration">实时仲裁</button>
          <button type="button" role="tab" class="ds-tab" data-ds-tab="coverage" aria-selected="false" aria-controls="ds-panel-coverage">仓库覆盖</button>
          <button type="button" role="tab" class="ds-tab" data-ds-tab="calendar" aria-selected="false" aria-controls="ds-panel-calendar">交易日历</button>
        </div>
        <div class="ds-kpi-grid">
          <div class="ds-kpi" id="ds-kpi-card-providers">
            <div class="ds-kpi-top"><span>已接入服务商</span><i data-lucide="layers"></i></div>
            <strong id="ds-kpi-providers">—</strong><small>公开能力与免费源一览</small>
          </div>
          <div class="ds-kpi" id="ds-kpi-card-health">
            <div class="ds-kpi-top"><span>通道健康</span><i data-lucide="heart-pulse"></i></div>
            <strong id="ds-kpi-health">—</strong><small>正常通道 / 统计通道</small>
          </div>
          <div class="ds-kpi" id="ds-kpi-card-arb">
            <div class="ds-kpi-top"><span>实时仲裁</span><i data-lucide="network"></i></div>
            <strong id="ds-kpi-arb">—</strong><small id="ds-kpi-arb-note">暂无分歧标的</small>
          </div>
          <div class="ds-kpi" id="ds-kpi-card-symbols">
            <div class="ds-kpi-top"><span>本地仓库证券</span><i data-lucide="database"></i></div>
            <strong id="ds-kpi-symbols">—</strong><small>已收录 K 线覆盖</small>
          </div>
        </div>
        <section class="ds-tab-panel" id="ds-panel-providers" role="tabpanel" aria-label="服务商目录">
          <div class="ds-provider-grid" id="data-source-directory"></div>
        </section>
        <section class="ds-tab-panel" id="ds-panel-health" role="tabpanel" aria-label="通道健康" hidden>
          <div class="ds-panel data-source-block">
            <header class="ds-panel-head"><h2>通道健康</h2><span>本机仓库记录与实时仲裁延迟</span></header>
            <div class="ds-table-scroll"><div class="ds-table ds-health-table" role="table" aria-label="通道健康表">
              <div class="ds-thead" role="row"><span role="columnheader">通道</span><span role="columnheader">状态</span><span role="columnheader">失败次数</span><span role="columnheader">最近成功</span><span role="columnheader">详情 / 声明延迟</span></div>
              <div id="data-source-providers" class="ds-tbody"></div>
            </div></div>
          </div>
        </section>
        <section class="ds-tab-panel" id="ds-panel-arbitration" role="tabpanel" aria-label="实时仲裁" hidden>
          <div class="ds-panel data-source-block">
            <header class="ds-panel-head"><h2>实时通道仲裁</h2><span id="data-source-channel-caption">尚未读取本轮仲裁。</span></header>
            <div class="ds-table-scroll"><div class="ds-table ds-arb-table" role="table" aria-label="实时通道仲裁表">
              <div class="ds-thead" role="row"><span role="columnheader">证券代码</span><span role="columnheader">通道对</span><span role="columnheader">状态</span><span role="columnheader">差异</span></div>
              <div id="data-source-channels" class="ds-tbody"></div>
            </div></div>
          </div>
        </section>
        <section class="ds-tab-panel" id="ds-panel-coverage" role="tabpanel" aria-label="仓库覆盖" hidden>
          <div class="ds-panel data-source-block">
            <header class="ds-panel-head"><h2>本机仓库覆盖</h2><span id="data-source-coverage-caption">尚未读取覆盖记录。</span></header>
            <div class="ds-table-scroll"><div class="ds-table ds-cov-table" role="table" aria-label="本机仓库覆盖表">
              <div class="ds-thead" role="row"><span role="columnheader">证券代码</span><span role="columnheader">状态</span><span role="columnheader">前复权区间</span><span role="columnheader">不复权区间</span><span role="columnheader">来源 / 最近同步</span></div>
              <div id="data-source-coverage" class="ds-tbody"></div>
            </div></div>
          </div>
        </section>
        <section class="ds-tab-panel" id="ds-panel-calendar" role="tabpanel" aria-label="交易日历" hidden>
          <div class="ds-panel data-source-block">
            <header class="ds-panel-head"><h2>交易日历</h2><span>本地 bar 存在即视为交易日</span></header>
            <div class="ds-cal-list" id="data-source-gaps"></div>
          </div>
        </section>
      </section>
`;
