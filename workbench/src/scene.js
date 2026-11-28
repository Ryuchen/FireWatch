const colors = {
  night: '#12182c', dusk: '#212342', horizon: '#353052', stars: '#8996be',
  ridge: '#373856', hill: '#282e4b', cliffs: '#182034', ground: '#131a2b',
  lightStone: '#8296af', stone: '#506588', darkStone: '#304060', shadow: '#252e4c',
  mint: '#cffa6a', amber: '#ffbf6b', violet: '#b5a6ff', teal: '#79d8c1',
};

function noise(seed) {
  const value = Math.sin(seed * 79.13) * 43758.5453;
  return value - Math.floor(value);
}

export function mountTower(canvas, onFailure) {
  const ctx = canvas.getContext('2d', {alpha: false});
  if (!ctx) {
    onFailure(true);
    return {update() {}, pause() {}, dispose() {}};
  }
  const height = 96;
  let width = 176, frame = 0, phase, lights = [], paused = false, visible = true, timer;

  function rect(color, x, y, w, h) {
    ctx.fillStyle = color;
    ctx.fillRect(Math.round(x), Math.round(y), w, h);
  }

  function ridge(color, base, seed, depth) {
    for (let x = 0; x < width; x += 2) {
      const slope = Math.abs(Math.sin(x / (12 + seed) + seed)) * depth;
      const shoulder = Math.sin(x / 25 - seed) * 5;
      const y = base - Math.round(slope + shoulder + noise(x + seed) * 2);
      rect(color, x, y, 2, height - y);
    }
  }

  function draw() {
    const center = Math.round(width * .70), floor = 77;
    const glow = phase === 'observing' ? colors.amber : phase === 'writing' ? colors.violet : colors.mint;
    rect(colors.night, 0, 0, width, height);
    rect(colors.dusk, 0, 37, width, 59);
    rect(colors.horizon, 0, 53, width, 43);
    for (let i = 0; i < 48; i++) {
      const x = Math.floor(noise(i + 5) * width);
      const y = 5 + Math.floor(noise(i + 80) * 42);
      rect(i % 9 || frame % 3 ? colors.stars : colors.mint, x, y, 1, 1);
    }
    const moon = width - 29;
    for (const [line, size] of [6, 10, 12, 14, 14, 16, 16, 16, 16, 14, 14, 12, 10, 6].entries()) {
      rect(line < 7 ? '#e7aa70' : '#c38878', moon - size / 2, 18 + line, size, 1);
    }
    rect(colors.horizon, moon - 6, 28, 12, 1);
    rect(colors.dusk, moon - 4, 30, 8, 1);

    ridge(colors.ridge, 69, 3, 19);
    ridge(colors.hill, 77, 9, 16);
    ridge(colors.cliffs, 87, 21, 11);
    for (let i = 0; i < 55; i++) {
      const x = Math.floor(noise(i + 500) * width);
      const y = 77 + Math.floor(noise(i + 300) * 15);
      rect(i % 3 ? colors.shadow : colors.stone, x, y, i % 4 + 1, 1);
    }

    for (let row = 0; row < 5; row++) {
      const left = center - 22 - row * 3;
      rect(row % 2 ? colors.darkStone : colors.shadow, left, floor + row * 3, 49 + row * 5, 3);
    }
    rect(colors.shadow, center - 16, 42, 33, 35);
    rect(colors.stone, center - 13, 44, 19, 33);
    rect(colors.darkStone, center + 6, 44, 9, 33);
    rect(colors.lightStone, center - 13, 44, 2, 30);
    for (let row = 0; row < 7; row++) {
      const y = 46 + 4 * row;
      const stagger = row % 2 ? 4 : 0;
      rect(colors.darkStone, center - 11, y, 17, 1);
      rect(colors.darkStone, center - 8 + stagger, y, 1, 3);
      rect(colors.darkStone, center + 1 + stagger, y, 1, 3);
    }
    rect(colors.ground, center - 5, 62, 9, 15);
    rect(colors.lightStone, center - 4, 61, 7, 2);
    rect(colors.teal, center + 2, 69, 1, 1);
    rect(colors.lightStone, center - 19, 40, 38, 3);
    rect(colors.darkStone, center - 15, 37, 30, 3);
    rect(colors.shadow, center - 12, 25, 24, 12);
    rect(colors.stone, center - 10, 26, 20, 9);
    rect(colors.night, center - 8, 27, 16, 7);
    rect(glow, center - 5, 28, 10, 5);
    rect('#fff1bd', center - 2, 29, 4, 3);
    rect(colors.stone, center - 15, 23, 30, 3);
    rect(colors.lightStone, center - 11, 21, 22, 2);
    rect(colors.stone, center - 7, 19, 14, 2);
    rect(colors.shadow, center - 3, 16, 6, 3);
    rect(glow, center, 13, 1, 3);

    if (phase && phase !== 'waiting') {
      for (let x = 0; x < 26; x++) {
        const y = 30 - Math.floor(x / 6);
        if (x % 6 < 3 || (x + frame) % 9 === 0) rect(glow, center - 13 - x, y, 1, 1);
        if (x % 6 < 3 || (x + frame) % 9 === 0) rect(glow, center + 13 + x, y, 1, 1);
      }
    }

    const watch = center + 24, step = phase === 'observing' && frame % 2 ? 1 : 0;
    rect(colors.ground, watch - 1, 72, 10, 2);
    rect(colors.violet, watch + 1, 62 + step, 5, 4);
    rect(colors.lightStone, watch + 2, 63 + step, 3, 2);
    rect(colors.shadow, watch, 66, 7, 5);
    rect(colors.violet, watch + 1, 66, 5, 1);
    rect(colors.ground, watch + 1, 71, 2, 2);
    rect(colors.ground, watch + 5, 71, 2, 2);
    rect(glow, watch - 2, 65 + step, 2, 2);

    const bank = center - 29;
    for (const [i, sign] of lights.entries()) {
      const lamp = sign === 'up' ? colors.amber : sign === 'down' ? colors.teal : colors.lightStone;
      rect(lamp, bank + i * 3, 75, 2, 2);
    }
  }

  function resize() {
    if (!canvas.clientWidth || !canvas.clientHeight) return;
    width = Math.max(96, Math.round(height * canvas.clientWidth / canvas.clientHeight));
    canvas.width = width;
    canvas.height = height;
    ctx.imageSmoothingEnabled = false;
    draw();
  }

  function clock() {
    clearInterval(timer);
    if (!paused && visible) timer = setInterval(() => { frame = (frame + 1) % 18; draw(); }, 270);
  }

  const resizeObserver = new ResizeObserver(resize);
  resizeObserver.observe(canvas);
  const intersection = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    clock();
  });
  intersection.observe(canvas);
  resize();
  return {
    update(next) {
      const nextLights = next.quotes.slice(0, 7).map((quote) => quote.sign);
      if (phase === next.phase && nextLights.join(',') === lights.join(',')) return;
      phase = next.phase;
      lights = nextLights;
      draw();
    },
    pause(value) {
      if (paused === value) return;
      paused = value;
      clock();
    },
    dispose() {
      resizeObserver.disconnect();
      intersection.disconnect();
      clearInterval(timer);
    },
  };
}
