export const researchTemplate = `
      <section class="research-space panel" id="research-view" aria-labelledby="research-space-title" hidden>
        <header class="research-space-heading">
          <div><h1 id="research-space-title" tabindex="-1">研究空间</h1><p id="research-account-summary"></p></div>
          <div class="workspace-actions">
            <button type="button" class="button" id="reports-open" aria-haspopup="dialog"><i data-lucide="book-open"></i> 机构研报</button>
            <button type="button" class="button" id="research-import"><i data-lucide="file-up"></i> 导入 Markdown</button>
            <input type="file" id="research-file" accept=".md,.markdown,.mdown,text/markdown" aria-label="选择 Markdown 报告" hidden>
          </div>
        </header>
        <p id="research-import-status" class="report-import-status" role="status"></p>
        <details id="archive-filters" class="archive-filter-disclosure" hidden>
          <summary><i data-lucide="list-filter"></i><span>筛选归档</span><small id="archive-filter-summary"></small><i data-lucide="chevron-down"></i></summary>
          <search class="archive-filters" aria-label="筛选归档报告">
            <label for="archive-sector-filter">板块<select id="archive-sector-filter"></select></label>
            <label for="archive-stock-filter">个股<select id="archive-stock-filter"></select></label>
          </search>
        </details>
        <div id="research-empty" class="research-space-empty" hidden>
          <h2 id="research-empty-title">还没有完成的研究</h2>
          <p id="research-empty-copy">发起研究或导入 Markdown 报告，建立当前账户的报告库。</p>
          <button type="button" class="button button-accent" id="research-start">开始研究</button>
        </div>
        <div id="research-body" hidden>
          <div class="research-record-bar">
            <label for="research-run">报告记录<select id="research-run" name="run"></select></label>
            <div class="research-record-actions">
              <button type="button" class="button" id="research-strategy" hidden>从研究创建策略</button>
              <button type="button" class="button" id="tracking-add" aria-haspopup="dialog" hidden><i data-lucide="calendar-clock"></i> 建立跟踪</button>
              <button type="button" class="button button-accent" id="research-agent-review">复核这份报告</button>
            </div>
          </div>
          <article class="research-article" aria-labelledby="research-question">
            <header class="research-run-header">
              <p id="research-run-meta"></p>
              <h2 id="research-question" tabindex="-1"></h2>
              <p id="research-run-scope"></p>
              <ul class="plan-summary" id="research-applied-plan" hidden></ul>
              <div class="report-related workspace-actions">
                <button type="button" class="button" id="research-mind" hidden><i data-lucide="git-fork"></i> 在脑图定位</button>
                <button type="button" class="button" id="research-return" hidden><i data-lucide="messages-square"></i> 回看对话</button>
                <button type="button" class="button" id="report-evidence" hidden><i data-lucide="database"></i> 查看证据</button>
                <button type="button" class="button" id="research-export"><i data-lucide="download"></i> 导出 .md</button>
              </div>
            </header>
            <section class="report-archive" id="report-archive" aria-labelledby="report-archive-title" hidden>
              <div class="report-archive-heading"><h3 id="report-archive-title">归档与自选</h3><button type="button" id="archive-edit" class="button" aria-haspopup="dialog"><i data-lucide="pencil"></i> 编辑归档</button></div>
              <ul id="archive-sector-tags" class="archive-sector-tags" aria-label="归档板块"></ul>
              <ul id="archive-stock-actions" class="archive-stock-actions" aria-label="报告股票"></ul>
              <p id="archive-status" class="report-import-status" role="status"></p>
            </section>
            <div class="report-tabs research-segments" id="report-tabs" role="tablist" aria-label="报告视图">
              <button type="button" id="report-tab-body" role="tab" aria-controls="report-panel" aria-selected="true">报告正文</button>
              <button type="button" id="report-tab-candidates" role="tab" aria-controls="research-candidates" aria-selected="false" tabindex="-1">候选分析</button>
              <button type="button" id="report-tab-notes" role="tab" aria-controls="research-journal" aria-selected="false" tabindex="-1">研究笔记</button>
            </div>
            <section id="report-panel" class="report-panel" role="tabpanel" aria-labelledby="report-tab-body" tabindex="0">
              <div class="report-reading-layout">
                <details id="report-outline" class="report-outline" hidden>
                  <summary>报告目录</summary>
                  <nav aria-label="报告目录"><ol id="report-outline-links"></ol></nav>
                </details>
                <div id="research-report-text" class="markdown-content report-prose"></div>
              </div>
              <details id="report-source" class="report-source">
                <summary>Markdown 源码</summary>
                <pre tabindex="0"><code id="report-source-text"></code></pre>
              </details>
            </section>
            <section class="research-candidates" id="research-candidates" role="tabpanel" aria-labelledby="report-tab-candidates" hidden>
              <div class="research-table-heading">
                <div><h3 id="research-candidates-title">筛选结果</h3><p id="research-coverage"></p></div>
                <search class="research-filters" aria-label="筛选和对照设置">
                  <label for="research-filter">状态
                    <select name="filter" id="research-filter">
                      <option value="all">全部</option>
                      <option value="confirmed">放量确认</option>
                      <option value="breakout">收盘突破</option>
                      <option value="watch">观察候选</option>
                      <option value="excluded">未纳入</option>
                    </select>
                  </label>
                  <label id="research-match-field" for="research-match" hidden>条件结果
                    <select id="research-match" name="match">
                      <option value="all">全部</option>
                      <option value="pass">满足条件</option>
                      <option value="fail">不符条件</option>
                      <option value="unknown">待验证</option>
                    </select>
                  </label>
                  <label for="research-baseline">对照运行
                    <select name="baseline" id="research-baseline" aria-describedby="research-baseline-caption"></select>
                  </label>
                </search>
              </div>
              <p id="research-baseline-caption" class="research-comparison"></p>
              <details id="candidate-chart" class="candidate-chart">
                <summary>量比与超额对照图</summary>
                <div class="candidate-chart-content">
                  <div class="chart-toolbar">
                    <label for="chart-metric">指标
                      <select id="chart-metric"><option value="rvol">量比</option><option value="excess_5">近 5 期超额</option></select>
                    </label>
                    <label for="chart-order">显示
                      <select id="chart-order"><option value="high">数值最高</option><option value="low">数值最低</option></select>
                    </label>
                  </div>
                  <figure aria-labelledby="chart-caption">
                    <figcaption id="chart-caption"></figcaption>
                    <div id="chart-axis" class="chart-axis" aria-hidden="true"><div><span id="chart-min"></span><span id="chart-max"></span></div></div>
                    <ol id="chart-list" class="chart-list" role="list"></ol>
                    <p id="chart-inspect" class="chart-inspect" role="status"></p>
                  </figure>
                  <button type="button" id="chart-table-link" class="button" hidden>在候选表定位</button>
                </div>
              </details>
              <div class="research-table-scroll" tabindex="0" role="region" aria-labelledby="research-candidates-title">
                <table id="candidate-table" class="candidate-table">
                  <caption class="sr-only">A 股候选与排除</caption>
                  <thead>
                    <tr>
                      <th scope="col">标的</th>
                      <th class="candidate-number" scope="col">名次</th>
                      <th class="candidate-number" scope="col">收盘</th>
                      <th class="candidate-number" scope="col">量比</th>
                      <th class="candidate-number" scope="col">超额</th>
                      <th scope="col">状态</th>
                      <th scope="col" id="research-diff-heading" hidden>收盘变化</th>
                    </tr>
                  </thead>
                  <tbody id="research-rows"></tbody>
                </table>
                <p id="research-no-rows" class="empty" hidden>该状态下暂无标的。</p>
              </div>
              <p class="research-table-foot">超额为近 5 个共有交易时点相对深证 A 指的表现，单位为百分点。</p>
              <span id="research-table-status" class="sr-only" role="status"></span>
            </section>
          <section class="research-journal" id="research-journal" role="tabpanel" aria-labelledby="report-tab-notes" hidden>
            <div class="research-journal-heading">
              <h3 id="research-journal-title">研究笔记</h3>
              <span id="research-open-checks"></span>
            </div>
            <div class="research-journal-columns">
              <form method="post" id="research-note-form" aria-label="保存研究笔记">
                <label for="research-note">观察记录</label>
                <textarea id="research-note" name="note" rows="4" maxlength="4000" placeholder="记录判断依据或下次复核的条件"></textarea>
                <button type="submit" class="button">保存笔记</button>
              </form>
              <div>
                <form method="post" id="research-check-form" aria-label="添加待验证事项">
                  <label for="research-check">待验证事项</label>
                  <div class="research-check-input">
                    <input type="text" id="research-check" name="check" placeholder="输入待验证的问题" maxlength="180" required>
                    <button type="submit" class="button">添加</button>
                  </div>
                </form>
                <ul id="research-checks" class="research-checks"></ul>
              </div>
            </div>
            <p id="research-journal-status" class="research-journal-status" role="status"></p>
          </section>
          </article>
        </div>
      </section>
`;
