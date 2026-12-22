import {BufferAttribute, BufferGeometry, Color, Mesh, OrthographicCamera, PlaneGeometry, Points,
  Scene, ShaderMaterial, WebGLRenderer} from 'three';

const discVertex = `
  varying vec2 vPosition;
  void main() {
    vPosition = position.xy;
    gl_Position = vec4(position.xy, 0., 1.);
  }`;

const discFragment = `
  uniform float angle;
  uniform vec3 tint;
  varying vec2 vPosition;
  void main() {
    vec2 p = vPosition * 1.08;
    float r = length(p);
    if (r > 1.) discard;
    float distanceToRing = abs(fract(r * 4. + .5) - .5) / 4.;
    float rings = 1. - smoothstep(.004, .016, distanceToRing);
    float axes = 1. - smoothstep(.001, .012, min(abs(p.x), abs(p.y)));
    float bearing = atan(p.y, p.x);
    float trail = mod(angle - bearing + 6.283185, 6.283185);
    float sweep = exp(-trail * 4.);
    float ticks = step(.88, cos(bearing * 60.)) * smoothstep(.90, .96, r);
    gl_FragColor = vec4(tint, .045 + rings * .36 + axes * .13 + sweep * .43 + ticks * .35);
    #include <colorspace_fragment>
  }`;

function locationFor(symbol) {
  let hash = 2166136261;
  for (const character of symbol) hash = Math.imul(hash ^ character.charCodeAt(0), 16777619);
  const angle = (hash >>> 16) / 65536 * 2 * Math.PI;
  const radius = .18 + .67 * Math.sqrt((hash & 65535) / 65535);
  return [Math.cos(angle) * radius, Math.sin(angle) * radius, 0];
}

export function mountWatchSignal(canvas, onFailure) {
  const renderer = new WebGLRenderer({canvas, antialias: true, alpha: true, powerPreference: 'low-power'});
  renderer.setClearColor(0, 0);
  const scene = new Scene();
  const camera = new OrthographicCamera(-1, 1, 1, -1, .1, 10);
  camera.position.z = 1;
  const disc = new Mesh(new PlaneGeometry(2, 2), new ShaderMaterial({
    uniforms: {angle: {value: 0}, tint: {value: new Color()}},
    vertexShader: discVertex, fragmentShader: discFragment, transparent: true, depthWrite: false,
  }));
  const points = new Points(new BufferGeometry(), new ShaderMaterial({
    uniforms: {scale: {value: 1}}, vertexColors: true, transparent: true, depthTest: false,
    vertexShader: `uniform float scale; varying vec3 tint;
      void main() { tint = color; gl_Position = vec4(position.xy, 0., 1.); gl_PointSize = 6. * scale; }`,
    fragmentShader: `varying vec3 tint;
      void main() {
        float d = length(gl_PointCoord - .5);
        gl_FragColor = vec4(tint, 1. - smoothstep(.32, .5, d));
        #include <colorspace_fragment>
      }`,
  }));
  // Fixed clip-space coordinates, independent of the camera frustum.
  points.frustumCulled = false;
  points.renderOrder = 1;
  scene.add(disc, points);
  const appearance = matchMedia('(prefers-color-scheme: dark)');
  let sample = [], signature, paused = false, monitoring = false, visible = false, lost = false;

  function draw() {
    if (!lost && visible && !document.hidden) renderer.render(scene, camera);
  }
  function motion() {
    renderer.setAnimationLoop(!lost && visible && !document.hidden && monitoring && !paused ? (time) => {
      disc.material.uniforms.angle.value = -(time % 6000) * Math.PI / 3000;
      draw();
    } : null);
    draw();
  }
  function updatePoints() {
    const style = getComputedStyle(canvas);
    const color = (key) => new Color(style.getPropertyValue('--' + key).trim());
    const colors = {up: color('up'), down: color('down'), flat: color('accent'), missing: color('quiet')};
    disc.material.uniforms.tint.value.copy(colors.flat);
    const geometry = new BufferGeometry();
    geometry.setAttribute('position', new BufferAttribute(new Float32Array(sample.flatMap(({symbol}) => locationFor(symbol))), 3));
    geometry.setAttribute('color', new BufferAttribute(new Float32Array(sample.flatMap(({sign}) => colors[sign].toArray())), 3));
    points.geometry.dispose();
    points.geometry = geometry;
    draw();
  }
  function resize() {
    const size = canvas.clientWidth;
    if (!size) return;
    const scale = Math.min(devicePixelRatio || 1, 2);
    renderer.setPixelRatio(scale);
    renderer.setSize(size, size, false);
    points.material.uniforms.scale.value = scale * Math.min(1, size / 96);
    draw();
  }
  function contextLost() { lost = true; onFailure(true); motion(); }
  function contextRestored() { lost = false; onFailure(false); resize(); motion(); }
  const dimensions = new ResizeObserver(resize);
  const visibility = new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; motion(); });
  dimensions.observe(canvas);
  visibility.observe(canvas);
  appearance.addEventListener('change', updatePoints);
  window.addEventListener('fw-theme-change', updatePoints);
  document.addEventListener('visibilitychange', motion);
  canvas.addEventListener('webglcontextlost', contextLost);
  canvas.addEventListener('webglcontextrestored', contextRestored);
  updatePoints();
  return {
    update(next, watching) {
      const key = JSON.stringify(next);
      if (signature !== key) { sample = next; signature = key; updatePoints(); }
      if (monitoring !== watching) { monitoring = watching; motion(); }
    },
    pause(value) { paused = value; motion(); },
    dispose() {
      renderer.setAnimationLoop(null);
      dimensions.disconnect();
      visibility.disconnect();
      document.removeEventListener('visibilitychange', motion);
      appearance.removeEventListener('change', updatePoints);
      window.removeEventListener('fw-theme-change', updatePoints);
      canvas.removeEventListener('webglcontextlost', contextLost);
      canvas.removeEventListener('webglcontextrestored', contextRestored);
      for (const object of [points, disc]) { object.geometry.dispose(); object.material.dispose(); }
      renderer.dispose();
    },
  };
}
