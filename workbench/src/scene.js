export function mountWatchSignal(canvas, onFailure) {
  const context = canvas.getContext('2d');
  if (!context) {
    onFailure(true);
    return {update() {}, pause() {}};
  }
  const appearance = matchMedia('(prefers-color-scheme: dark)');
  let width, height, palette, phase, signs = [], visible = false, paused = false, frame;

  function readPalette() {
    const style = getComputedStyle(canvas);
    palette = Object.fromEntries(['accent', 'chart-2', 'up', 'down', 'quiet'].map((name) =>
      [name, style.getPropertyValue('--' + name).trim()]));
  }

  function draw(at = 0) {
    if (!width || !height) return;
    const x = width * .78, y = height * .43;
    const radius = Math.min(width * .17, height * .34);
    const color = phase === 'writing' ? palette['chart-2'] : palette.accent;
    const pulse = !paused && visible ? (1 + Math.sin(at / 820)) / 2 : .45;
    context.clearRect(0, 0, width, height);
    const gradient = context.createRadialGradient(x, y, 4, x, y, radius * 1.65);
    gradient.addColorStop(0, color);
    gradient.addColorStop(1, 'transparent');
    context.fillStyle = gradient;
    context.globalAlpha = .11;
    context.fillRect(0, 0, width, height);
    for (const [index, offset] of [.45, .75, 1].entries()) {
      context.strokeStyle = color;
      context.globalAlpha = (phase === 'waiting' ? .12 : .22) + pulse * (index === 2 ? .23 : .09);
      context.beginPath();
      context.arc(x, y, radius * offset, 0, Math.PI * 2);
      context.stroke();
    }
    context.fillStyle = color;
    context.globalAlpha = .75;
    context.beginPath();
    context.arc(x, y, 3, 0, Math.PI * 2);
    context.fill();
    signs.forEach((sign, index) => {
      const angle = Math.PI * (index * .24 + .12);
      context.fillStyle = palette[sign] ?? palette.quiet;
      context.beginPath();
      context.arc(x + Math.cos(angle) * radius * .75, y + Math.sin(angle) * radius * .75, 2.5, 0, Math.PI * 2);
      context.fill();
    });
    context.globalAlpha = 1;
  }

  function animate(at) {
    draw(at);
    frame = requestAnimationFrame(animate);
  }

  function refreshMotion() {
    cancelAnimationFrame(frame);
    if (visible && !paused && phase !== 'waiting') frame = requestAnimationFrame(animate);
    else draw();
  }

  function resize() {
    width = canvas.clientWidth;
    height = canvas.clientHeight;
    if (!width || !height) return;
    const scale = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * scale);
    canvas.height = Math.round(height * scale);
    context.setTransform(scale, 0, 0, scale, 0, 0);
    draw();
  }

  readPalette();
  new ResizeObserver(resize).observe(canvas);
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    refreshMotion();
  }).observe(canvas);
  appearance.addEventListener('change', () => { readPalette(); draw(); });
  return {
    update(next) {
      const nextSigns = next.quotes.slice(0, 7).map(({sign}) => sign);
      if (phase === next.phase && signs.join(',') === nextSigns.join(',')) return;
      phase = next.phase;
      signs = nextSigns;
      refreshMotion();
    },
    pause(value) {
      if (paused === value) return;
      paused = value;
      refreshMotion();
    },
  };
}
