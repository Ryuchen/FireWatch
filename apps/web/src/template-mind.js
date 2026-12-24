export const mindTemplate = `
      <section class="mind-view panel" id="mind-view" aria-labelledby="mind-title" hidden>
        <div class="mind-floating-tools">
          <header class="mind-heading"><h1 id="mind-title" tabindex="-1">选股脑图</h1><span id="mind-account"></span></header>
          <label for="mind-locate" class="sr-only">定位研究节点</label>
          <select id="mind-locate" name="node"></select>
          <button type="button" class="button" id="mind-add" aria-haspopup="dialog"><i data-lucide="plus"></i> 笔记</button>
          <button type="button" class="button mind-options" id="mind-options-toggle" popovertarget="mind-options-panel"><i data-lucide="sliders-horizontal"></i>视图</button>
          <div id="mind-options-panel" class="mind-options-menu" popover="auto" aria-label="脑图视图">
            <button type="button" class="button" id="mind-focus" aria-pressed="false"><i data-lucide="git-fork"></i>只看直接关联</button>
            <button class="button" type="button" id="mind-reader-toggle" aria-pressed="true"><i data-lucide="panel-right"></i>节点详情</button>
            <p id="mind-canvas-help">拖动物件调整位置，拖动画布平移。Ctrl / ⌘ 加滚轮缩放。画布支持方向键、加减号和 0。</p>
          </div>
        </div>
        <div class="mind-camera-tools" role="group" aria-label="画布缩放">
          <button type="button" class="icon-button" id="mind-zoom-out" aria-label="缩小" title="缩小"><i data-lucide="minus"></i></button>
          <button type="button" class="button mind-zoom" id="mind-zoom-reset" aria-label="实际大小">100%</button>
          <button type="button" class="icon-button" id="mind-zoom-in" aria-label="放大" title="放大"><i data-lucide="plus"></i></button>
          <button type="button" class="icon-button" id="mind-fit" aria-label="适应全图" title="适应全图"><i data-lucide="scan-line"></i></button>
        </div>
        <div class="mind-empty" id="mind-empty" hidden></div>
        <div class="mind-workspace">
          <div class="mind-viewport" id="mind-viewport" role="region" aria-label="选股脑图画布" aria-describedby="mind-canvas-help" tabindex="0">
            <div class="mind-surface" id="mind-surface"></div>
          </div>
          <aside class="mind-reader" id="mind-reader" aria-label="选中节点详情"></aside>
        </div>
        <p id="mind-status" role="status" class="sr-only"></p>
      </section>
`;
