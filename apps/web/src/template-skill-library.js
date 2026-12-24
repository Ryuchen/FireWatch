export const skill_libraryTemplate = `
      <section class="panel skill-library" id="skill-library-view" aria-labelledby="skill-library-title" hidden>
        <header class="workspace-heading">
          <div><h1 id="skill-library-title" tabindex="-1">研究技能库</h1></div>
          <button type="button" id="library-import-open" class="button button-accent"><i data-lucide="plus"></i> 添加开源技能</button>
        </header>
        <div class="library-content">
          <div class="library-toolbar">
            <div class="library-filters research-segments" role="group" aria-label="技能类型">
              <button type="button" class="button" data-skill-filter="all" aria-pressed="true">全部</button>
              <button type="button" class="button" data-skill-filter="builtin" aria-pressed="false">内置</button>
              <button type="button" class="button" data-skill-filter="community" aria-pressed="false">开源</button>
            </div>
            <search>
              <form id="library-search" action="/" method="get">
                <label class="sr-only" for="library-query">搜索技能</label>
                <input id="library-query" type="search" name="skill" placeholder="搜索技能名称或用途" maxlength="80">
              </form>
            </search>
          </div>
          <p id="library-feedback" class="settings-feedback" role="status"></p>
          <p id="library-count" class="library-count"></p>
          <ul id="library-skills" class="library-skills"></ul>
        </div>
      </section>
`;
