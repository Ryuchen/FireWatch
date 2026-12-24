export const settingsTemplate = `
      <section class="settings-page panel" id="settings-view" aria-labelledby="settings-page-title" hidden>
        <header class="workspace-heading">
          <div><h1 id="settings-page-title" tabindex="-1">设置</h1></div>
        </header>
        <div class="preferences-body">
          <nav class="settings-jumps" aria-label="设置区块">
            <button type="button" class="button" data-settings-jump="model-settings-title" aria-controls="pref-model-settings-title" aria-pressed="true"><i data-lucide="sliders-horizontal"></i><span>大模型 API</span></button>
            <button type="button" class="button" data-settings-jump="agent-settings-title" aria-controls="pref-agent-settings-title" aria-pressed="false"><i data-lucide="square-pen"></i><span>Agent Prompt</span></button>
            <button type="button" class="button" data-settings-jump="skill-import-title" aria-controls="pref-skill-import-title" aria-pressed="false"><i data-lucide="workflow"></i><span>开源技能</span></button>
            <button type="button" class="button" data-settings-jump="market-settings-title" aria-controls="pref-market-settings-title" aria-pressed="false"><i data-lucide="activity"></i><span>行情数据</span></button>
            <button type="button" class="button" data-settings-jump="appearance-settings-title" aria-controls="pref-appearance-title" aria-pressed="false"><i data-lucide="palette"></i><span>外观</span></button>
          </nav>
          <div class="preferences-detail">
        <section class="settings-section model-settings" id="pref-model-settings-title" aria-labelledby="model-settings-title">
          <header><div><h2 id="model-settings-title" tabindex="-1">大模型 API</h2><p id="model-active"></p></div></header>
          <form id="model-form" method="post" action="/api/model-settings" aria-labelledby="model-settings-title">
            <label class="field" for="model-provider">服务商<select id="model-provider" name="provider" disabled required></select></label>
            <fieldset id="model-fields" hidden disabled>
              <legend class="sr-only">连接与模型</legend>
              <label class="field" id="model-label-field" for="model-label" hidden>连接名称<input id="model-label" name="label" type="text" maxlength="80" disabled></label>
              <label class="field" for="model-base-url">接口地址<input id="model-base-url" name="base_url" type="url" required maxlength="500" spellcheck="false" autocomplete="off" aria-describedby="model-url-help"></label>
              <p id="model-url-help" class="dialog-context">填写 API 根地址，可编辑预设地址。</p>
              <label class="field" for="model-api-key">API 密钥<input id="model-api-key" name="api_key" type="password" maxlength="500" autocomplete="new-password" aria-describedby="model-key-help"></label>
              <p id="model-key-help" class="dialog-context"></p>
              <label class="field" for="model-id">模型 ID<input id="model-id" name="model" required maxlength="200" spellcheck="false" aria-describedby="model-id-help"></label>
              <p class="dialog-context" id="model-id-help">填写服务商提供的模型 ID，或从可用模型列表选择。</p>
              <details id="model-advanced" class="settings-disclosure">
                <summary>可用模型与密钥管理</summary>
                <div class="model-list-field">
                  <label class="field" for="model-catalog">可用模型<select id="model-catalog" disabled><option value="">请先拉取模型</option></select></label>
                  <button class="button" type="button" id="model-discover"><i data-lucide="rotate-ccw"></i> 拉取模型</button>
                </div>
                <label class="model-clear-key" id="model-clear-field" hidden><input type="checkbox" id="model-clear-key" name="clear_key"> 清除已保存的密钥</label>
              </details>
            </fieldset>
            <p class="settings-feedback" id="model-feedback" role="status"></p>
            <div class="workspace-actions"><button class="button button-accent" type="submit" id="model-save" disabled>保存模型设置</button></div>
          </form>
        </section>
        <section class="settings-section agent-settings" id="pref-agent-settings-title" hidden aria-labelledby="agent-settings-title">
          <header class="agent-settings-header">
            <div><h2 id="agent-settings-title" tabindex="-1">Agent Prompt</h2><p>已保存的研究指令用于新的模型研究与观测台模型摘要。</p></div>
            <div class="workspace-actions">
              <button class="button button-accent" id="agent-edit" type="button" aria-controls="agent-editor" disabled>编辑</button>
              <details class="settings-disclosure agent-export">
                <summary>导出指令</summary>
                <div>
                  <a class="button" id="agent-export" href="/api/agent/Agent.md" download="Agent.md">Agent.md</a>
                  <a class="button" href="/api/agent/Agent.json" download="Agent.json">Agent.json</a>
                </div>
              </details>
            </div>
          </header>
          <div id="agent-reader"></div>
          <form id="agent-editor" hidden method="post" action="/api/agent/prompt" aria-labelledby="agent-settings-title" aria-describedby="agent-field-help">
            <div class="agent-file-controls">
              <label class="field" for="agent-name">Agent 名称<input id="agent-name" name="name" maxlength="60" required></label>
              <label class="field" for="agent-import-file">导入 Agent 文件<input type="file" id="agent-import-file" data-file-drop name="agent_file" accept=".md,.json" disabled></label>
            </div>
            <p id="agent-file-help">支持 FireWatch 格式的 Agent.md 和 Agent.json。导入后可逐字段核对，保存后应用。</p>
            <p id="agent-field-help" class="agent-field-help">每个字段必填，请填写纯文本段落。</p>
            <div id="agent-blocks" class="agent-blocks"></div>
            <div class="agent-form-footer">
              <div class="workspace-actions">
                <button type="button" class="button" id="agent-reset" disabled>填入默认指令</button>
                <button type="button" class="button" id="agent-cancel">取消编辑</button>
                <button type="submit" class="button button-accent" id="agent-save" disabled>保存 Agent Prompt</button>
              </div>
            </div>
          </form>
          <p id="agent-feedback" class="settings-feedback" role="status"></p>
          <button type="button" class="button" id="agent-reload" hidden>重新加载</button>
        </section>
        <section class="settings-section" id="pref-skill-import-title" hidden aria-labelledby="skill-import-title">
          <header class="agent-settings-header">
            <div><h2 id="skill-import-title" tabindex="-1">添加开源技能</h2><p>导入标准 SKILL.md，可在技能库查看说明并启用。开源技能需要已配置的大模型，使用范围为文本研究指令。</p></div>
            <button type="button" id="settings-library-open" class="button"><i data-lucide="workflow"></i> 打开技能库</button>
          </header>
          <div class="skill-import-forms">
            <form id="skill-import-url" method="post" action="/api/agent/skills" aria-labelledby="skill-url-title">
              <h3 id="skill-url-title">从 GitHub 导入</h3>
              <label class="field" for="skill-github-url">公开的 SKILL.md 文件链接</label>
              <input id="skill-github-url" name="url" type="url" required maxlength="500" autocapitalize="none" spellcheck="false" autocomplete="off" aria-describedby="skill-url-help">
              <p id="skill-url-help">支持 GitHub 文件页和 Raw 链接。</p>
              <button class="button" type="submit">导入 GitHub 技能</button>
            </form>
            <form id="skill-import-file" method="post" action="/api/agent/skills" aria-labelledby="skill-file-title">
              <h3 id="skill-file-title">从本地导入</h3>
              <label class="field" for="skill-file-input">SKILL.md 文件</label>
              <input id="skill-file-input" name="file" type="file" data-file-drop accept=".md,text/markdown" required aria-describedby="skill-file-help">
              <p id="skill-file-help">UTF-8，最大 64 KiB。</p>
              <button class="button" type="submit">导入本地文件</button>
            </form>
          </div>
          <div class="skill-import-result">
            <p id="skill-import-feedback" class="settings-feedback" role="status"></p>
            <button class="button" type="button" id="skill-import-review" hidden>查看导入的技能</button>
          </div>
        </section>
        <section class="settings-section settings-market" id="pref-market-settings-title" hidden aria-labelledby="market-settings-title">
          <div><h2 id="market-settings-title" tabindex="-1">行情数据</h2><p>配置报价、K 线通道和看板推送间隔。</p></div>
          <button id="market-settings-open" class="button" type="button" aria-haspopup="dialog">行情数据设置</button>
        </section>
        <section class="settings-section" id="pref-appearance-title" hidden aria-labelledby="appearance-settings-title">
          <header><div><h2 id="appearance-settings-title" tabindex="-1">外观</h2><p>参考 shadcn/ui neutral 色阶的两套完整配色：瓷白浅色与近黑深色，主色沿用品牌蓝，涨跌保持红涨绿跌。</p></div></header>
          <div class="theme-options" role="group" aria-label="界面主题">
            <button type="button" class="theme-option" data-theme-option="light" aria-pressed="false">
              <span class="theme-preview theme-preview-light" aria-hidden="true"><i></i><b></b><u></u></span>
              <span class="theme-option-copy"><strong>浅色</strong><small>纯白画布、#FAFAFA 侧栏、#E5E5E5 发丝边</small></span>
            </button>
            <button type="button" class="theme-option" data-theme-option="dark" aria-pressed="false">
              <span class="theme-preview theme-preview-dark" aria-hidden="true"><i></i><b></b><u></u></span>
              <span class="theme-option-copy"><strong>深色</strong><small>#0A0A0A 画布、#171717 面板、#262626 嵌入层</small></span>
            </button>
            <button type="button" class="theme-option" data-theme-option="system" aria-pressed="true">
              <span class="theme-preview theme-preview-system" aria-hidden="true"><i></i><b></b><u></u></span>
              <span class="theme-option-copy"><strong>跟随系统</strong><small>随系统外观在浅色与深色之间自动切换</small></span>
            </button>
          </div>
          <p class="settings-feedback" id="theme-status" role="status"></p>
        </section>
          </div>
        </div>
        <p class="font-credit">界面字体 <a href="https://hyperos.mi.com/font/zh/" target="_blank" rel="noopener noreferrer">小米 MiSans</a> · <a href="/assets/fonts/misans/MiSans-LICENSE.pdf" target="_blank" rel="noopener noreferrer">字体许可</a></p>
      </section>
`;
