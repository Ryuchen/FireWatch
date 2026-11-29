const MIN_SCALE = .12;
const MAX_SCALE = 4;
const clamp = (value) => Math.min(MAX_SCALE, Math.max(MIN_SCALE, value));

export function createMindCamera(viewport, surface, onScale) {
  let view;
  let pointer;

  function draw() {
    if (!view) return;
    const {x, y, scale} = view;
    surface.style.transform = `translate(${x}px, ${y}px) scale(${scale})`;
    viewport.style.backgroundPosition = `${x}px ${y}px`;
    viewport.style.backgroundSize = `${Math.max(8, scale * 24)}px ${Math.max(8, scale * 24)}px`;
    onScale(scale, scale <= MIN_SCALE, scale >= MAX_SCALE);
  }

  function atCenter() {
    return {x: viewport.clientWidth / 2, y: viewport.clientHeight / 2};
  }

  function zoom(value, point = atCenter()) {
    if (!view) return;
    const next = clamp(value), ratio = next / view.scale;
    view.x = point.x - (point.x - view.x) * ratio;
    view.y = point.y - (point.y - view.y) * ratio;
    view.scale = next;
    draw();
  }

  function move(x, y) {
    view.x += x;
    view.y += y;
    draw();
  }

  function center(node, always = true) {
    if (!view || !node || viewport.clientWidth === 0) return;
    const container = viewport.getBoundingClientRect(), target = node.getBoundingClientRect();
    const fits = target.left >= container.left + 12 && target.top >= container.top + 12
      && target.right <= container.right - 12 && target.bottom <= container.bottom - 12;
    if (!always && fits) return;
    move(container.left + (container.width - target.width) / 2 - target.left,
      container.top + (container.height - target.height) / 2 - target.top);
  }

  function fit() {
    if (!view || !viewport.clientWidth) return;
    const rects = [...surface.querySelectorAll('.mind-pin')].map(pin => pin.getBoundingClientRect());
    if (!rects.length) return;
    const box = surface.getBoundingClientRect();
    const left = (Math.min(...rects.map(r => r.left)) - box.left) / view.scale;
    const top = (Math.min(...rects.map(r => r.top)) - box.top) / view.scale;
    const w = (Math.max(...rects.map(r => r.right)) - box.left) / view.scale - left;
    const h = (Math.max(...rects.map(r => r.bottom)) - box.top) / view.scale - top;
    view.scale = clamp(Math.min(1, (viewport.clientWidth - 40) / w, (viewport.clientHeight - 40) / h));
    view.x = (viewport.clientWidth - w * view.scale) / 2 - left * view.scale;
    view.y = (viewport.clientHeight - h * view.scale) / 2 - top * view.scale;
    draw();
  }

  viewport.addEventListener('pointerdown', (event) => {
    if (!view || pointer || event.pointerType === 'touch' || (event.button !== 0 && event.button !== 1)
      || (event.button === 0 && event.target.closest('button, a, .mind-citations'))) return;
    viewport.focus({preventScroll: true});
    viewport.setPointerCapture(event.pointerId);
    pointer = {id: event.pointerId, x: event.clientX, y: event.clientY};
    viewport.dataset.dragging = 'true';
    event.preventDefault();
  });

  viewport.addEventListener('pointermove', (event) => {
    if (pointer?.id !== event.pointerId || !view) return;
    move(event.clientX - pointer.x, event.clientY - pointer.y);
    pointer.x = event.clientX;
    pointer.y = event.clientY;
  });

  function endPointer(event) {
    if (pointer?.id !== event.pointerId) return;
    pointer = null;
    delete viewport.dataset.dragging;
  }

  for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) viewport.addEventListener(type, endPointer);

  viewport.addEventListener('wheel', (event) => {
    if (!view) return;
    const citations = event.target.closest('.mind-citations');
    if (!event.ctrlKey && !event.metaKey && citations && citations.scrollHeight > citations.clientHeight) return;
    event.preventDefault();
    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? viewport.clientHeight : 1;
    if (event.ctrlKey || event.metaKey) {
      const rect = viewport.getBoundingClientRect();
      zoom(view.scale * Math.exp(-event.deltaY * unit / 350), {x: event.clientX - rect.left, y: event.clientY - rect.top});
    } else move(-event.deltaX * unit, -event.deltaY * unit);
  }, {passive: false});

  viewport.addEventListener('keydown', (event) => {
    if (event.target !== viewport || !view || event.ctrlKey || event.metaKey || event.altKey) return;
    const directions = {ArrowLeft: [60, 0], ArrowRight: [-60, 0], ArrowUp: [0, 60], ArrowDown: [0, -60]};
    if (directions[event.key]) move(...directions[event.key]);
    else if (event.key === '+' || event.key === '=') zoom(view.scale * 1.2);
    else if (event.key === '-') zoom(view.scale / 1.2);
    else if (event.key === '0' || event.key.toLowerCase() === 'f') fit();
    else return;
    event.preventDefault();
  });

  viewport.addEventListener('focusin', (event) => {
    const target = event.target.closest('button, a');
    if (target && surface.contains(target)) center(target, false);
  });

  return {
    attach(next) {
      if (pointer && viewport.hasPointerCapture(pointer.id)) viewport.releasePointerCapture(pointer.id);
      view = next;
      pointer = null;
      delete viewport.dataset.dragging;
      draw();
    },
    center, fit, zoom,
  };
}
