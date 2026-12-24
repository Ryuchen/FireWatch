export const globalDialogsTemplate = `
    <dialog id="research-dock" hidden class="research-dock" aria-labelledby="research-dock-title">
      <header class="dock-header">
        <div class="research-heading">
          <h2 id="research-dock-title" class="sr-only">研究助手</h2>
          <button type="button" class="dock-tab" data-dock-pane="chat" aria-pressed="true" aria-controls="chat-pane">对话</button>
          <button type="button" class="dock-tab" data-dock-pane="evidence" aria-pressed="false" aria-controls="evidence-pane">证据</button>
          <span id="thread-title" hidden></span>
          <span id="run-mode" class="mode" hidden></span>
        </div>
        <div class="research-header-actions" role="group" aria-label="会话工具">
          <button type="button" class="chat-action" id="thread-history" popovertarget="thread-list" aria-label="历史会话" title="历史会话"><i data-lucide="history"></i></button>
          <button type="button" class="chat-action" id="new-thread" aria-label="新建研究会话" title="新建研究会话"><i data-lucide="square-pen"></i></button>
          <button type="button" class="chat-action" id="research-layout" aria-label="加宽抽屉" title="加宽抽屉" aria-pressed="false"><i data-lucide="maximize-2"></i><i data-lucide="panel-right" hidden></i></button>
          <button type="button" class="chat-action" id="research-close" aria-label="关闭研究助手" title="关闭研究助手"><i data-lucide="x"></i></button>
        </div>
        <div class="chat-menu thread-group" id="thread-list" popover="auto" aria-labelledby="thread-menu-title">
          <h3 id="thread-menu-title">历史会话</h3><ul id="threads" class="threads"></ul>
        </div>
      </header>
      <div id="chat-pane" class="chat-pane">
        <div id="conversation" class="conversation" tabindex="0" role="region" aria-label="研究对话记录"><div id="conversation-thread"></div></div>
        <button type="button" id="conversation-latest" class="chat-action" aria-label="跳到最新消息" title="跳到最新消息" hidden><i data-lucide="arrow-down"></i></button>
      </div>
      <div id="evidence-pane" class="evidence-pane" hidden>
        <section class="ledger" id="ledger-panel">
          <header class="panel-header">
            <div class="panel-title"><i data-lucide="database"></i><h3 id="ledger-title" tabindex="-1">数据来源</h3></div>
            <span id="ledger-count" class="ledger-count"></span>
          </header>
          <div id="evidence-filters" class="research-segments evidence-filters" role="group" aria-label="按取证状态筛选" hidden>
            <button type="button" class="button" data-evidence-filter="all" aria-pressed="true">全部</button>
            <button type="button" class="button" data-evidence-filter="available" aria-pressed="false">已取得</button>
            <button type="button" class="button" data-evidence-filter="cached" aria-pressed="false">缓存</button>
            <button type="button" class="button" data-evidence-filter="missing" aria-pressed="false">未取得</button>
          </div>
          <div id="ledger"></div>
        </section>
        <details class="dock-market">
          <summary><span class="dock-summary-label">行情看板</span><span id="market-tag" class="market-tag">等待行情</span></summary>
          <div class="dock-market-body">
            <div id="market-list" class="market-list"></div>
            <button type="button" class="market-link" id="market-open">管理自选 <i data-lucide="arrow-up-right"></i></button>
          </div>
        </details>
      </div>
      <div class="composer-area">
        <form id="composer" class="composer" method="post" aria-label="发起研究">
          <div class="composer-attachments" aria-label="本次研究材料">
            <div class="dataset-control context-attachment" id="chart-context-draft" hidden>
              <details id="chart-context-details">
                <summary title="查看带入的缠论识别结果"><i data-lucide="file-text"></i><strong>缠论识别结果</strong></summary>
                <div class="attachment-details"><p id="chart-context-summary"></p><ul id="chart-context-items"></ul></div>
              </details>
              <button type="button" class="chat-action attachment-clear" id="chart-context-clear" aria-label="移除缠论识别结果" title="移除缠论识别结果"><i data-lucide="x"></i></button>
            </div>
            <div class="dataset-control context-attachment" id="page-context-draft" hidden>
              <details id="page-context-details">
                <summary><i data-lucide="file-text"></i><strong id="page-context-title"></strong></summary>
                <div class="attachment-details"><p id="page-context-scope"></p><p id="page-context-text"></p></div>
              </details>
              <button type="button" class="chat-action attachment-clear" id="page-context-clear" aria-label="移除页面研究材料" title="移除页面研究材料"><i data-lucide="x"></i></button>
            </div>
            <div class="dataset-control" id="screening-dataset-control" hidden>
              <div class="dataset-label">
                <label for="screening-dataset">导入研究 JSON</label>
                <small id="dataset-help">可选 · 本地计算 · 最大 32 MiB</small>
              </div>
              <input type="file" id="screening-dataset" name="dataset" accept=".json,application/json" aria-describedby="dataset-help">
              <button type="button" class="button" id="dataset-clear" hidden>移除</button>
              <button type="button" class="button" id="screening-templates" aria-haspopup="dialog" hidden><i data-lucide="workflow"></i> 选股模板</button>
            </div>
          </div>
          <p id="active-skill-name" hidden></p>
          <label class="sr-only" for="prompt">输入研究问题</label>
          <textarea id="prompt" name="prompt" rows="1" maxlength="3000" required placeholder="输入研究问题…" aria-describedby="composer-note scope-summary"></textarea>
          <div class="composer-controls">
            <button type="button" id="composer-tools" class="chat-action add-material" popovertarget="composer-menu" aria-label="添加材料与研究工具" title="添加材料与研究工具"><i data-lucide="plus"></i></button>
            <button type="button" id="assistant-params-open" class="chat-action param-trigger" popovertarget="assistant-param-popover" aria-label="研究参数设置" title="范围、账户与推理强度"><i data-lucide="sliders-horizontal"></i></button>
            <span id="scope-summary" class="composer-scope-brief"></span>
            <div class="composer-selects">
              <label class="model-control">
                <span class="sr-only">研究模型</span>
                <i data-lucide="settings-2" aria-hidden="true"></i>
                <select id="dock-model" disabled><option>读取模型…</option></select>
              </label>
            </div>
            <div class="composer-submit-slot">
              <button type="button" class="chat-action stop-button" id="stop" title="停止研究" aria-label="停止研究" hidden><i data-lucide="square"></i></button>
              <button type="submit" class="chat-action submit-button" id="send" title="发送问题" aria-label="发送问题"><i data-lucide="arrow-up"></i></button>
            </div>
          </div>
        </form>
        <div class="chat-menu composer-menu" id="composer-menu" popover="auto" aria-label="材料与研究工具">
          <button type="button" id="reports-cite" aria-haspopup="dialog"><i data-lucide="book-open"></i>引用研报</button>
          <button type="button" id="skills-open" aria-haspopup="dialog" disabled><i data-lucide="workflow"></i><span id="skill-label">研究技能</span></button>
          <button type="button" id="plan-open" aria-haspopup="dialog" hidden><i data-lucide="sliders-horizontal"></i><span id="plan-label">研究方案</span></button>
        </div>
        <div class="assistant-param-popover" id="assistant-param-popover" popover="auto" aria-label="研究参数设置">
          <h3>研究参数</h3>
          <div class="assistant-param-list">
            <label class="assistant-field">
              <span class="assistant-field-label">证券账户</span>
              <select id="assistant-account" aria-label="研究证券账户"></select>
            </label>
            <label class="assistant-field">
              <span class="assistant-field-label">用户账户</span>
              <select id="assistant-user" aria-label="研究用户账户"></select>
            </label>
            <label class="assistant-field scope-control">
              <span class="assistant-field-label">研究范围</span>
              <select id="scope" name="scope"><option value="auto">当前会话 / 自选池</option></select>
            </label>
            <label class="assistant-field">
              <span class="assistant-field-label">推理强度</span>
              <select id="reasoning-effort" aria-label="推理强度">
                <option value="">默认</option>
                <option value="low">低</option>
                <option value="medium">中</option>
                <option value="high">高</option>
              </select>
            </label>
          </div>
        </div>
        <div class="composer-foot">
          <span id="composer-note">Enter 发送 · Shift + Enter 换行</span>
          <p class="composer-alert" id="composer-alert" role="alert"></p>
          <p class="composer-alert" id="dock-model-feedback" role="alert"></p>
          <button type="button" id="composer-model-settings" class="text-button" hidden>配置大模型 API</button>
        </div>
      </div>
      <div id="dock-resizer" class="dock-resizer" role="separator" aria-orientation="vertical" aria-label="调整研究助手宽度" aria-valuemin="332" aria-valuemax="720" aria-valuenow="380" tabindex="0" title="拖动或按左右方向键调整宽度，双击复位"></div>
    </dialog>
  </div>

  <dialog id="reports-dialog" aria-labelledby="reports-title">
    <header class="dialog-head"><h2 id="reports-title">机构研报索引</h2><button type="button" class="icon-button" id="reports-close" aria-label="关闭研报索引" title="关闭研报索引"><i data-lucide="x"></i></button></header>
    <form id="reports-search" role="search">
      <label>标题或机构<input type="search" id="reports-query" maxlength="200" placeholder="例如 AQR 或 inflation"></label>
      <label>机构<select id="reports-institution"><option value="">全部机构</option></select></label>
      <button class="button" type="submit">搜索</button>
    </form>
    <p id="reports-status" role="status"></p>
    <ul id="reports-results"></ul>
    <nav class="dialog-actions reports-pagination" aria-label="研报结果分页">
      <button class="icon-button" type="button" id="reports-prev" disabled aria-label="上一页"><i data-lucide="chevron-left"></i></button>
      <div id="reports-pages" class="reports-pages"></div>
      <button class="icon-button" type="button" id="reports-next" disabled aria-label="下一页"><i data-lucide="chevron-right"></i></button>
    </nav>
  </dialog>
  <dialog id="plan-dialog" class="plan-dialog research-tool" aria-labelledby="plan-title">
    <div class="dialog-head">
      <div><h1 id="plan-title">A 股研究方案</h1><p class="dialog-context" id="plan-scope"></p></div>
      <form method="dialog"><button type="submit" class="icon-button" aria-label="关闭研究方案" title="关闭研究方案"><i data-lucide="x"></i></button></form>
    </div>
    <form id="plan-form" aria-labelledby="plan-title">
      <fieldset class="plan-depths">
        <legend>研究深度</legend>
        <label>
          <input type="radio" name="depth" value="light">
          <span><strong>轻量</strong><small>日线量价和相对表现</small></span>
        </label>
        <label>
          <input type="radio" name="depth" value="standard" checked autofocus>
          <span><strong>标准</strong><small>加上 15、30、60 分钟趋势</small></span>
        </label>
        <label>
          <input type="radio" name="depth" value="deep">
          <span><strong>深度</strong><small>加上金叉持有与放量突破历史</small></span>
        </label>
      </fieldset>
      <fieldset class="plan-criteria" aria-describedby="plan-criteria-help">
        <legend>筛选条件</legend>
        <p id="plan-criteria-help">可组合使用。资料不足的条件会标为待验证。</p>
        <div class="plan-fields">
          <label class="field" for="plan-breakout">突破条件
            <select name="breakout" id="plan-breakout">
              <option value="">不限</option><option value="close">收盘突破</option><option value="confirmed">放量确认</option>
            </select>
          </label>
          <label class="field" for="plan-rvol">最低量比（倍）
            <input type="number" name="min_rvol" id="plan-rvol" min="0" step="any" inputmode="decimal" placeholder="不限">
          </label>
          <label class="field" for="plan-excess">最低 5 期超额（百分点）
            <input type="number" name="min_excess_5" id="plan-excess" step="any" inputmode="decimal" placeholder="不限">
          </label>
          <label class="field" for="plan-bullish">最少严格多头周期
            <select name="min_bullish" id="plan-bullish" aria-describedby="plan-bullish-help">
              <option value="">不限</option><option value="1">1 个</option><option value="2">2 个</option><option value="3">3 个</option>
            </select>
            <small id="plan-bullish-help" hidden>轻量方案跳过分钟分析。</small>
          </label>
        </div>
      </fieldset>
      <div class="dialog-actions">
        <button type="button" class="button" id="plan-reset">恢复默认</button>
        <button type="submit" class="button button-accent">应用到本次研究</button>
      </div>
    </form>
  </dialog>

  <dialog id="mind-dialog" aria-labelledby="mind-form-title">
    <form id="mind-form" method="post" aria-labelledby="mind-form-title">
      <div class="dialog-head">
        <h1 id="mind-form-title">添加研究笔记</h1>
        <button type="button" class="icon-button" data-close="mind-dialog" aria-label="关闭笔记编辑" title="关闭笔记编辑"><i data-lucide="x"></i></button>
      </div>
      <p class="dialog-context" id="mind-form-parent"></p>
      <label class="field" for="mind-branch-title">标题<input id="mind-branch-title" name="title" maxlength="120" required autofocus></label>
      <div class="workspace-fields">
        <label class="field" for="mind-branch-type">类型
          <select id="mind-branch-type" name="kind"><option value="thesis">选股假设</option><option value="evidence">证据线索</option><option value="risk">风险与失效</option><option value="check">待验证</option></select>
        </label>
        <label class="field" for="mind-branch-state">状态
          <select id="mind-branch-state" name="status"><option value="open">待复核</option><option value="verified">已验证</option><option value="invalid">已失效</option></select>
        </label>
      </div>
      <label class="field" for="mind-branch-note">记录与判据<textarea id="mind-branch-note" name="note" rows="4" maxlength="4000"></textarea></label>
      <label class="field" for="mind-note-link">另一个关联节点（可选）<select id="mind-note-link" name="related"></select></label>
      <p class="error" id="mind-form-error" role="alert"></p>
      <div class="dialog-actions">
        <button type="button" class="button" data-close="mind-dialog">取消</button>
        <button type="submit" class="button button-accent">保存笔记</button>
      </div>
    </form>
  </dialog>

  <dialog id="paper-fund-dialog" aria-labelledby="paper-fund-title">
    <form id="paper-fund-form" method="post" action="/api/paper/fund" aria-labelledby="paper-fund-title">
      <div class="dialog-head">
        <h1 id="paper-fund-title">模拟资金划转</h1>
        <button type="button" class="icon-button" data-close="paper-fund-dialog" aria-label="关闭资金设置" title="关闭资金设置"><i data-lucide="x"></i></button>
      </div>
      <p class="dialog-context" id="paper-fund-currency"></p>
      <label class="field">资金方向<select name="direction" id="cash-direction"><option value="deposit">转入</option><option value="withdraw">转出</option></select></label>
      <label class="field">资金来源<select name="route" id="cash-route"><option value="external">外部银行卡</option><option value="wallet">仿真钱包</option></select></label>
      <label class="field" for="paper-initial">划转金额<input id="paper-initial" name="initial" inputmode="decimal" required autofocus pattern="[0-9]{1,10}(\.[0-9]{1,2})?" maxlength="13" aria-describedby="paper-fund-hint"></label>
      <p class="dialog-context" id="paper-fund-hint">每个币种独立记账，金额最多两位小数。选择「仿真钱包」时，转入会从钱包扣款划入证券账户，转出会把证券现金划回钱包。</p>
      <p class="error" id="paper-fund-error" role="alert"></p>
      <div class="dialog-actions">
        <button type="button" class="button" data-close="paper-fund-dialog">取消</button>
        <button type="submit" class="button button-accent">确认划转</button>
      </div>
    </form>
  </dialog>

  <dialog id="paper-wallet-dialog" aria-labelledby="paper-wallet-title">
    <form id="paper-wallet-form" method="post" action="/api/paper/wallet" aria-labelledby="paper-wallet-title">
      <div class="dialog-head">
        <h1 id="paper-wallet-title">仿真钱包</h1>
        <button type="button" class="icon-button" data-close="paper-wallet-dialog" aria-label="关闭钱包设置" title="关闭钱包设置"><i data-lucide="x"></i></button>
      </div>
      <p class="dialog-context" id="paper-wallet-context"></p>
      <label class="field" for="paper-wallet-amount">钱包金额<input id="paper-wallet-amount" name="amount" inputmode="decimal" required autofocus pattern="[0-9]{1,10}(\.[0-9]{1,2})?" maxlength="13" aria-describedby="paper-wallet-hint"></label>
      <p class="dialog-context" id="paper-wallet-hint">注资从外部进入钱包，提现从钱包回到外部；钱包与证券账户之间的划转请在「模拟资金划转」里选择资金来源。</p>
      <p class="error" id="paper-wallet-error" role="alert"></p>
      <div class="dialog-actions">
        <button type="button" class="button" data-close="paper-wallet-dialog">取消</button>
        <button type="submit" class="button button-accent">确认</button>
      </div>
    </form>
  </dialog>

  <dialog id="cash-history-dialog" aria-labelledby="cash-history-title"><div class="dialog-head">
    <h1 id="cash-history-title">资金流水</h1><button class="button" type="button" data-close="cash-history-dialog">关闭</button></div>
    <p id="cash-history-context" class="dialog-context"></p><div id="cash-history-rows"></div>
    <p id="cash-history-status" class="error" role="status"></p><button type="button" class="button" id="cash-history-more" hidden>更早的流水</button>
  </dialog>

  <dialog id="paper-fill-dialog" aria-labelledby="paper-fill-title">
    <form id="paper-fill-form" method="post" action="/api/paper/fills" aria-labelledby="paper-fill-title">
      <div class="dialog-head">
        <h1 id="paper-fill-title">录入模拟成交</h1>
        <button type="button" class="icon-button" data-close="paper-fill-dialog" aria-label="关闭模拟成交" title="关闭模拟成交"><i data-lucide="x"></i></button>
      </div>
      <p class="dialog-context" id="paper-fill-anchor" hidden></p>
      <p class="dialog-context" id="paper-fill-context"></p>
      <p class="dialog-context" id="paper-fill-position"></p>
      <div class="workspace-fields">
        <label class="field" for="paper-symbol">股票代码<input id="paper-symbol" name="symbol" required autofocus maxlength="14" spellcheck="false" autocapitalize="characters" placeholder="如 002815"></label>
        <label class="field" for="paper-side">方向<select id="paper-side" name="side"><option value="buy">模拟买入</option><option value="sell">模拟卖出</option></select></label>
      </div>
      <div class="workspace-fields">
        <label class="field" for="paper-quantity">股数<input id="paper-quantity" name="quantity" type="number" min="1" max="10000000" step="1" required></label>
        <label class="field" for="paper-price">成交单价<input id="paper-price" name="price" inputmode="decimal" pattern="[0-9]{1,10}(\.[0-9]{1,4})?" maxlength="15" required></label>
        <label class="field" for="paper-fee"><span id="paper-fee-label">模拟费用</span><input id="paper-fee" name="fee" inputmode="decimal" pattern="[0-9]{1,10}(\.[0-9]{1,2})?" maxlength="13" value="0"></label>
      </div>
      <p class="dialog-context" id="paper-fill-estimate" role="status"></p>
      <p class="error" id="paper-fill-balance" role="status"></p>
      <div class="paper-quote-control">
        <button type="button" class="button" id="paper-use-quote"><i data-lucide="activity"></i> 带入行情快照</button>
        <button type="button" class="button" id="paper-fill-fund" hidden>设置该币种模拟资金</button>
        <p class="dialog-context" id="paper-quote-hint"></p>
      </div>
      <details class="paper-fill-notes"><summary>交易笔记（可选）</summary>
        <label class="field" for="paper-note"><span class="sr-only">交易笔记</span><textarea id="paper-note" name="note" rows="2" maxlength="500"></textarea></label>
      </details>
      <p class="dialog-context" id="paper-fill-hint">按输入的价格即时记入虚拟台账。使用手动费用、整股和可用余额。</p>
      <p class="error" id="paper-fill-error" role="alert"></p>
      <div class="dialog-actions">
        <button type="button" class="button" data-close="paper-fill-dialog">取消</button>
        <button type="submit" class="button button-accent" id="paper-fill-confirm">记录模拟买入</button>
      </div>
    </form>
  </dialog>

  <dialog id="tracking-dialog" aria-labelledby="tracking-title">
    <form id="tracking-form" method="post" action="/api/tracking/tasks" aria-labelledby="tracking-title">
      <div class="dialog-head">
        <h1 id="tracking-title">建立跟踪</h1>
        <button type="button" class="icon-button" id="tracking-dialog-close" aria-label="关闭跟踪设置" title="关闭跟踪设置"><i data-lucide="x"></i></button>
      </div>
      <p id="tracking-scope" class="dialog-context"></p>
      <fieldset class="tracking-frequency">
        <legend>运行频率</legend>
        <label for="tracking-days"><input id="tracking-days" type="radio" name="frequency" value="weekdays" checked autofocus> 工作日</label>
        <label for="tracking-week"><input id="tracking-week" type="radio" name="frequency" value="weekly"> 每周</label>
      </fieldset>
      <div class="tracking-time-fields">
        <label class="field" id="tracking-weekday-field" for="tracking-weekday" hidden>每周运行日
          <select name="weekday" id="tracking-weekday">
            <option value="0">周一</option><option value="1">周二</option><option value="2">周三</option>
            <option value="3">周四</option><option value="4" selected>周五</option>
          </select>
        </label>
        <label class="field" for="tracking-time">运行时间
          <input type="time" name="time" id="tracking-time" value="15:30" required aria-describedby="tracking-time-help">
        </label>
      </div>
      <p class="dialog-context" id="tracking-time-help">上海时间。节假日或盘前没有新日线时，运行记录会显示「无新日线」。</p>
      <p id="tracking-form-error" class="error" role="alert"></p>
      <div class="dialog-actions">
        <button type="button" class="button" id="tracking-cancel">取消</button>
        <button type="submit" class="button button-accent" id="tracking-save">建立跟踪</button>
      </div>
    </form>
  </dialog>

  <dialog id="library-remove-dialog" aria-labelledby="library-remove-title" aria-describedby="library-remove-copy">
    <form id="library-remove-form">
      <div class="dialog-head"><h1 id="library-remove-title">移除开源技能</h1></div>
      <p class="dialog-context" id="library-remove-copy"></p>
      <p class="settings-feedback" id="library-remove-feedback" role="status"></p>
      <div class="dialog-actions">
        <button class="button" type="button" data-close="library-remove-dialog" autofocus>取消</button>
        <button class="button danger" type="submit">移除技能</button>
      </div>
    </form>
  </dialog>

  <dialog id="skills-dialog" class="skills-dialog research-tool" aria-labelledby="skills-title">
    <div class="dialog-head">
      <div><h1 id="skills-title">研究技能</h1><p class="dialog-context">选择固定复核口径，再填写标的或板块。</p></div>
      <form method="dialog">
        <button type="submit" class="icon-button" aria-label="关闭研究技能" autofocus title="关闭研究技能"><i data-lucide="x"></i></button>
      </form>
    </div>
    <div class="skill-grid" id="skill-list"></div>
    <div class="dialog-actions">
      <button type="button" class="button" id="skill-library-open">打开技能库</button>
      <button type="button" class="button" id="skill-clear">恢复常规研究</button>
    </div>
  </dialog>

  <dialog id="screening-dialog" class="skills-dialog research-tool" aria-labelledby="screening-title" aria-describedby="screening-context">
    <div class="dialog-head">
      <div><h1 id="screening-title">吹哨人 A 股选股</h1><p id="screening-context" class="dialog-context"></p></div>
      <form method="dialog">
        <button type="submit" class="icon-button" aria-label="关闭选股模板" autofocus title="关闭选股模板"><i data-lucide="x"></i></button>
      </form>
    </div>
    <p id="screening-draft-note" class="dialog-context screening-draft-note"></p>
    <ul id="screening-workflows" class="skill-grid screening-workflows" aria-label="选股模板"></ul>
    <details class="screening-method">
      <summary>规则与数据口径</summary>
      <ul>
        <li>股票代码和名称优先于所选范围。在线每次最多 20 只，预置板块使用固定样本。</li>
        <li>使用上海时间已完成的 K 线。放量突破要求收盘高于此前 20 日最高价，且量比至少 1.50 倍。</li>
        <li>同日按放量突破、收盘突破、严格多头周期、相对深证 A 指的近 5 期超额和量比排序。</li>
        <li>官方涨停价、分单资金、财报和合同须随研究 JSON 提供。缺失字段会在报告中注明。</li>
      </ul>
    </details>
  </dialog>

  <dialog id="settings-dialog" aria-labelledby="settings-title">
    <form id="settings-form">
      <div class="dialog-head"><h1 id="settings-title">数据源设置</h1>
        <button type="button" class="icon-button" data-close="settings-dialog" aria-label="关闭设置" title="关闭设置"><i data-lucide="x"></i></button></div>
      <ul id="source-profiles" class="source-profiles" role="list" hidden></ul>
      <fieldset class="channel-fields">
        <legend>启用数据通道</legend>
        <label><span><strong>报价快照</strong><small>远端看板与研究快照</small></span><input class="preference-switch" role="switch" type="checkbox" name="quotes" autofocus></label>
        <label><span><strong>日 K 线</strong><small>量价突破、周线和技术指标</small></span><input class="preference-switch" role="switch" type="checkbox" name="daily"></label>
        <label><span><strong>A 股分钟 K 线</strong><small>15、30、60 分钟走势和均线信号</small></span><input class="preference-switch" role="switch" type="checkbox" name="intraday"></label>
      </fieldset>
      <label class="field">看板推送间隔
        <select name="interval"><option value="1">1 秒</option><option value="3">3 秒</option><option value="5">5 秒</option><option value="10">10 秒</option></select>
        <small>推送间隔与数据源的原始报价时间分别显示。</small>
      </label>
      <div class="dialog-actions"><button type="button" class="button" data-close="settings-dialog">取消</button><button class="button button-accent" type="submit">保存设置</button></div>
    </form>
  </dialog>

  <dialog id="archive-dialog" aria-labelledby="archive-dialog-title">
    <form id="archive-form" method="post" aria-labelledby="archive-dialog-title">
      <div class="dialog-head"><h1 id="archive-dialog-title">编辑报告归档</h1><button type="button" class="icon-button" data-close="archive-dialog" aria-label="关闭归档编辑" title="关闭归档编辑"><i data-lucide="x"></i></button></div>
      <p id="archive-report-name" class="dialog-context"></p>
      <label class="field" for="archive-sectors">板块<textarea id="archive-sectors" name="sectors" rows="2" maxlength="1800" autofocus aria-describedby="archive-sectors-help"></textarea></label>
      <p class="dialog-context" id="archive-sectors-help">多个板块用逗号或换行分隔，可输入自己的板块名称。</p>
      <label class="field" for="archive-symbols">个股代码<textarea id="archive-symbols" name="symbols" rows="3" maxlength="900" aria-describedby="archive-symbols-help"></textarea></label>
      <p class="dialog-context" id="archive-symbols-help">多个代码用逗号或换行分隔，例如 002815.SZ、0700.HK 或 AAPL。</p>
      <p id="archive-error" class="error" role="alert"></p>
      <div class="dialog-actions"><button type="button" class="button" data-close="archive-dialog">取消</button><button class="button button-accent" type="submit">保存归档</button></div>
    </form>
  </dialog>

  <dialog id="workspace-search-dialog" aria-label="搜索工作台">
    <div class="command-field">
      <i data-lucide="search"></i>
      <input id="workspace-query" role="combobox" aria-label="搜索页面、证券名称或代码" aria-controls="workspace-results" aria-expanded="true" aria-autocomplete="list" autocomplete="off" spellcheck="false" placeholder="搜索页面、证券名称或代码" maxlength="80">
      <button type="button" class="icon-button" id="workspace-search-close" aria-label="关闭搜索" title="关闭搜索"><i data-lucide="x"></i></button>
    </div>
    <div class="command-scroll"><ul id="workspace-results" role="listbox" aria-label="搜索结果"></ul>
      <p id="workspace-no-results" role="status" hidden>没有匹配的页面或证券。</p>
    </div>
    <footer class="command-help" aria-hidden="true"><span><kbd>↑</kbd><kbd>↓</kbd> 选择</span><span><kbd>↵</kbd> 打开</span><span><kbd>esc</kbd> 关闭</span></footer>
  </dialog>

  <dialog id="account-dialog" aria-labelledby="account-title">
    <form id="account-form">
      <div class="dialog-head"><h1 id="account-title">管理账户</h1><button type="button" class="icon-button" data-close="account-dialog" aria-label="关闭账户管理" title="关闭账户管理"><i data-lucide="x"></i></button></div>
      <p id="account-current" class="dialog-context"></p>
      <label id="broker-field" class="field" hidden>证券公司<input name="broker" maxlength="64"></label>
      <label class="field">账户名称<input name="name" maxlength="32" required autofocus placeholder="例如港股研究账户"></label>
      <div id="account-session-actions" class="dialog-actions">
        <button type="button" class="button" id="account-fees-open" hidden aria-expanded="false" aria-controls="fees-panel">手续费配置</button>
        <button type="button" class="button" id="password-open" hidden aria-expanded="false" aria-controls="password-panel">修改密码</button>
        <button type="button" class="button" id="identity-logout" hidden>退出登录</button>
      </div>
      <p id="account-error" class="error" role="alert"></p>
      <div class="dialog-actions account-actions">
        <button type="button" class="button danger" id="account-delete">删除</button>
        <button type="submit" class="button" name="action" value="rename">保存资料</button>
        <button type="submit" class="button button-accent" name="action" value="create">新建账户</button>
      </div>
    </form>
    <!-- 手续费与密码在账户对话框内就地展开：模态框不嵌套（DESIGN.md #22），收起后仍保留账户上下文。
         表单必须放在账户表单之外：HTML 不允许 form 套 form。 -->
    <section id="fees-panel" class="dialog-panel" hidden aria-labelledby="fees-title">
      <form id="fees-form">
        <h2 id="fees-title">手续费配置</h2>
        <p class="dialog-context" id="fees-context"></p>
        <div class="account-fee-grid">
          <label class="field">买入费率（万分之）<input name="buy_bps" required type="number" min="0" max="10000" step="0.01"></label>
          <label class="field">卖出费率（万分之）<input name="sell_bps" required type="number" min="0" max="10000" step="0.01"></label>
          <label class="field">每笔最低费用<input name="minimum" required type="number" min="0" max="1000000" step="0.01"></label>
        </div>
        <p class="dialog-context">最低费用按成交币种计价，保存后用于后续模拟成交。</p>
        <p id="fees-error" class="error" role="alert"></p>
        <div class="dialog-actions">
          <button type="button" class="button" id="fees-cancel">取消</button>
          <button class="button button-accent">保存费率</button>
        </div>
      </form>
    </section>
    <section id="password-panel" class="dialog-panel" hidden aria-labelledby="password-title">
      <form id="password-form" method="post" action="/api/identity/password">
        <h2 id="password-title">修改密码</h2>
        <label class="field">当前密码<input type="password" name="previous" required autocomplete="current-password" minlength="8" maxlength="128"></label>
        <label class="field">新密码<input type="password" name="password" required autocomplete="new-password" minlength="8" maxlength="128"></label>
        <p class="dialog-context">保存后，其他浏览器需要使用新密码登录。</p>
        <p id="password-status" class="error" role="alert"></p>
        <div class="dialog-actions">
          <button type="button" class="button" id="password-cancel">取消</button>
          <button class="button button-accent">保存密码</button>
        </div>
      </form>
    </section>
  </dialog>

  <dialog id="remove-dialog" aria-labelledby="remove-title" aria-describedby="remove-copy">
    <form method="dialog">
      <div class="dialog-head"><h1 id="remove-title">删除账户</h1></div>
      <p id="remove-copy"></p>
      <p class="error" id="remove-error" role="alert"></p>
      <div class="dialog-actions"><button class="button" value="cancel" autofocus>取消</button><button class="button danger" value="delete">删除账户</button></div>
    </form>
  </dialog>

  <dialog id="stock-dialog" aria-labelledby="stock-title">
    <form id="stock-form">
      <div class="dialog-head"><h1 id="stock-title">添加自选</h1><button type="button" class="icon-button" data-close="stock-dialog" aria-label="关闭自选编辑" title="关闭自选编辑"><i data-lucide="x"></i></button></div>
      <label class="field" id="ticker-field">股票代码或板块股票名<input name="symbol" maxlength="40" placeholder="002815.SZ / 0700.HK / AAPL" autofocus required></label>
      <label class="field">板块<select id="stock-sector" name="sector"></select></label>
      <p id="stock-error" class="error" role="alert"></p>
      <div class="dialog-actions"><button type="button" class="button" data-close="stock-dialog">取消</button><button class="button button-accent" type="submit">保存自选</button></div>
    </form>
  </dialog>
  <output class="notice" id="notice" role="status" hidden></output>
`;
