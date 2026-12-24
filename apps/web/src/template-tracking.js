export const trackingTemplate = `
      <section class="market-overview" id="tracking-view" aria-labelledby="tracking-page-title" hidden>
        <header class="market-workspace-heading tracking-page-heading">
          <div><h1 id="tracking-page-title" tabindex="-1">跟踪任务</h1><p>按上海时间定时执行的研究跟踪；关闭网页后，本地后端仍会运行已开启的任务。</p></div>
          <div class="workspace-actions">
            <button type="button" class="button" id="tracking-go-research"><i data-lucide="calendar-clock"></i> 前往研究空间</button>
            <button type="button" class="button button-accent" id="tracking-page-refresh"><i data-lucide="rotate-ccw"></i> 刷新任务</button>
          </div>
        </header>
        <details class="tracking-panel" id="tracking-panel" open>
          <summary><span><i data-lucide="calendar-clock"></i> 持续跟踪</span><span id="tracking-count">按账户</span></summary>
          <div class="tracking-content">
            <p class="tracking-help">按上海时间运行。关闭网页后，本地后端仍可执行已开启的任务。</p>
            <p class="tracking-feedback" id="tracking-feedback" role="status"></p>
            <div id="tracking-tasks"></div>
            <section class="tracking-history" id="tracking-history" aria-labelledby="tracking-history-title" hidden>
              <div class="tracking-history-head">
                <h2 id="tracking-history-title" tabindex="-1">运行记录</h2>
                <button type="button" class="button" id="tracking-history-close">收起记录</button>
              </div>
              <ol id="tracking-runs"></ol>
              <button type="button" class="button" id="tracking-more" hidden>加载更早的运行</button>
            </section>
          </div>
        </details>
      </section>
`;
