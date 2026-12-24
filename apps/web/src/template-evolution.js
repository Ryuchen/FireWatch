export const evolutionTemplate = `
      <section class="market-overview evo-page" id="evolution-view" aria-labelledby="evolution-title" hidden>
        <header class="market-workspace-heading">
          <div><h1 id="evolution-title" tabindex="-1">进化实验室</h1><p>假设生成 → 红队审查 → 样本外与稳健性硬门控 → 模拟盘晋级 → 归因记忆回流</p></div>
          <div class="workspace-actions">
            <button class="button" type="button" id="evolution-refresh"><i data-lucide="rotate-ccw"></i> 刷新</button>
            <button class="button button-accent" type="button" id="evolution-new"><i data-lucide="plus"></i> 新建进化</button>
          </div>
        </header>
        <p class="settings-feedback" id="evolution-feedback" role="status"></p>
        <div class="evo-kpi-grid">
          <div class="evo-kpi"><div class="evo-kpi-top"><span>假设总数</span><i data-lucide="git-branch"></i></div><strong id="evo-kpi-total">—</strong><small>跨代累计候选</small></div>
          <div class="evo-kpi"><div class="evo-kpi-top"><span>通过硬门控</span><i data-lucide="activity"></i></div><strong id="evo-kpi-passed">—</strong><small>代码门控判定，LLM 不投票</small></div>
          <div class="evo-kpi"><div class="evo-kpi-top"><span>冠军门控分</span><i data-lucide="network"></i></div><strong id="evo-kpi-champion">—</strong><small>当前最优候选综合评分</small></div>
          <div class="evo-kpi"><div class="evo-kpi-top"><span>模拟策略晋级</span><i data-lucide="wallet"></i></div><strong id="evo-kpi-deployed">—</strong><small>仅模拟账本，不接真实委托</small></div>
        </div>
        <div class="evo-layout">
          <aside class="evo-side">
            <section class="evo-panel">
              <div class="evo-panel-head"><h3>智能体角色</h3><span>P0 五角色</span></div>
              <p class="evo-model-status" id="evolution-model-status">正在读取模型配置…</p>
              <div class="evo-roles" id="evolution-roles"></div>
            </section>
            <section class="evo-panel">
              <div class="evo-panel-head"><h3>进化计划</h3><span>最近 30 个</span></div>
              <div class="evo-campaigns" id="evolution-campaigns"></div>
            </section>
          </aside>
          <div class="evo-main">
            <section class="evo-panel" id="evolution-create-panel" hidden>
              <div class="evo-panel-head"><h3>新建自进化计划</h3><button type="button" class="evo-link-btn" id="evolution-cancel-create">收起</button></div>
              <form id="evolution-form" class="evo-form">
                <label class="field">研究目标<input name="goal" type="text" maxlength="200" required value="在样本外与稳健性约束下改进模拟盘收益回撤表现"></label>
                <div class="field"><label for="evolution-symbols-input">股票名称（可多选，胶囊展示）</label><div class="stock-capsule-box" id="evolution-symbols-box"><input id="evolution-symbols-input" type="text" data-placeholder="输入股票名称后回车或点选候选" placeholder="输入股票名称后回车或点选候选" autocomplete="off"></div><input type="hidden" name="symbols" id="evolution-symbols-value" value=""><div class="stock-suggest-list" id="evolution-suggest-list" hidden></div><p class="evo-symbol-preview stock-capsule-status" id="evolution-symbols-preview">点选下方候选胶囊或按回车加入股票</p></div>
                <div class="evo-form-row">
                  <button type="button" class="button" id="evolution-use-watch">使用当前自选 A 股</button>
                </div>
                <div class="evo-form-grid">
                  <label class="field">开始日期（留空自动）<input name="start" type="date"></label>
                  <label class="field">结束日期（留空自动）<input name="end" type="date"></label>
                  <label class="field">进化代数（1~10）<input id="evolution-max-gen" name="max_generations" type="number" min="1" max="10" step="1" value="3" required></label>
                  <label class="field">每代候选数（1~4）<input id="evolution-per-gen" name="per_generation" type="number" min="1" max="4" step="1" value="2" required></label>
                </div>
                <label class="evo-check-row"><input name="auto_deploy" type="checkbox"> 自动将冠军晋级到模拟盘（默认关闭，需人工确认）</label>
                <details class="evo-gate-details"><summary>硬门控阈值（代码判定，未达标不晋级）</summary><div class="evo-form-grid" id="evolution-gate-fields"></div></details>
                <div class="evo-panel-actions"><button class="button button-accent" type="submit" id="evolution-submit">创建并开始进化</button></div>
              </form>
            </section>
            <div id="evolution-detail"></div>
          </div>
        </div>
      </section>
`;
