export const station_briefsTemplate = `
      <section id="station-briefs" class="market-overview station-briefs" aria-labelledby="station-brief-title" hidden>
        <header class="market-workspace-heading">
          <div><h1 id="station-brief-title" tabindex="-1">计划与复盘</h1><p id="station-brief-account"></p></div>
        </header>
        <div class="panel market-block">
          <div class="brief-command"><section aria-labelledby="brief-generate-title"><h2 id="brief-generate-title">生成报告</h2>
          <form id="station-brief-form" class="brief-controls">
            <label><span>板块样本</span><select name="board" id="station-board"><option value="all">全部预置板块</option></select></label>
            <label id="station-day-field" hidden>计划交易日<input name="plan_day" type="date"></label>
            <label id="station-model-control" class="brief-model-control" hidden><input name="model" type="checkbox" aria-describedby="station-model-note"> 用已配置模型补充行情解读</label>
            <p id="station-model-note" class="market-caption" hidden>发送所选自选及板块标的和公开行情。模拟持仓、盈亏与成交留在本机。</p>
            <div class="workspace-actions">
              <button class="button button-accent" type="submit" name="brief" value="pre">生成盘前计划</button>
              <button class="button" type="submit" name="brief" value="post">生成盘后复盘</button>
            </div>
          </form>
          <div class="brief-feedback"><p id="station-brief-status" role="status"></p><progress id="station-brief-progress" aria-label="报告生成进度" hidden></progress></div>
          </section><section aria-labelledby="brief-later-title"><h2 id="brief-later-title">历史与定时</h2>
          <div id="station-brief-switch" class="brief-history-controls" hidden>
            <label class="brief-report-switch"><span>报告历史</span><select id="station-brief-select" name="report"></select></label>
            <button type="button" class="button" id="station-history-more" hidden>加载更早报告</button>
          </div>
          <details class="station-schedule" id="station-schedule">
            <summary><i data-lucide="calendar-clock"></i><span>交易日定时</span><i data-lucide="chevron-down"></i></summary>
            <form id="station-schedule-form" class="station-schedule-form">
              <label class="station-schedule-enable"><input type="checkbox" name="enabled"> 启用自动报告</label>
              <label>盘前 <input type="time" name="pre" value="08:45" max="09:14" required></label>
              <label>盘后 <input type="time" name="post" value="16:30" min="15:01" required></label>
              <label>板块样本 <select name="board"><option value="all">全部预置板块</option></select></label>
              <button type="submit" class="button button-accent">保存定时</button>
            </form>
            <p class="market-caption">按 A 股交易日和上海时间运行。网页关闭后，本地后端仍需运行。 <a class="market-source" href="https://www.sse.com.cn/disclosure/dealinstruc/closed/" target="_blank" rel="noopener noreferrer">上交所交易日历</a></p>
            <p id="station-schedule-next" class="market-caption"></p>
            <p id="station-schedule-status" class="market-caption" role="status"></p>
          </details>
          </section></div>
          <div id="station-signal"></div>
          <div id="station-brief-output" class="brief-output"></div>
        </div>
      </section>
`;
