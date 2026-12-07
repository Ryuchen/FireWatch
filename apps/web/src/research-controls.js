// Lucian UX/UI Prompt #416/#047 · MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
export function slidingSelection(container, selector) {
  const marker = document.createElement('span');
  marker.className = 'research-segment-thumb';
  marker.setAttribute('aria-hidden', 'true');
  container.prepend(marker);
  let prior;
  function sync() {
    const active = container.querySelector(selector);
    if (!active?.offsetWidth) {
      marker.hidden = true;
      return;
    }
    const start = active.offsetLeft;
    const end = container.clientWidth - start - active.offsetWidth;
    const direction = prior == null ? 0 : start - prior;
    marker.style.setProperty('--thumb-start', start + 'px');
    marker.style.setProperty('--thumb-end', end + 'px');
    marker.style.setProperty('--thumb-start-speed', direction > 0 ? '.42s' : '.26s');
    marker.style.setProperty('--thumb-end-speed', direction < 0 ? '.42s' : '.26s');
    marker.hidden = false;
    prior = start;
  }
  new ResizeObserver(sync).observe(container);
  sync();
  return sync;
}
