import * as THREE from 'three';

function randomGenerator(seed) {
  return () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed / 4294967296;
  };
}

const boxGeometry = new THREE.BoxGeometry();
const stoneColors = [0x615b48, 0x766b53, 0x514d3e, 0x858072, 0x696757, 0x5d644f];

function standard(color, extra = {}) {
  return new THREE.MeshStandardMaterial({color, roughness: .91, ...extra});
}

function box(parent, material, x, y, z, w, h, d) {
  const obj = new THREE.Mesh(boxGeometry, material);
  obj.position.set(x, y, z);
  obj.scale.set(w, h, d);
  obj.castShadow = obj.receiveShadow = true;
  parent.add(obj);
  return obj;
}

function shape(parent, geometry, material, x, y, z) {
  const obj = new THREE.Mesh(geometry, material);
  obj.position.set(x, y, z);
  obj.castShadow = obj.receiveShadow = true;
  parent.add(obj);
  return obj;
}

function stick(parent, pointA, pointB, a, b, material) {
  const start = new THREE.Vector3(...pointA);
  const end = new THREE.Vector3(...pointB);
  const vector = end.clone().sub(start);
  const length = vector.length();
  const center = start.addScaledVector(vector, .5);
  const obj = shape(parent, new THREE.CylinderGeometry(b, a, length, 7), material, center.x, center.y, center.z);
  obj.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), vector.normalize());
  return obj;
}

function makeSky(scene) {
  const material = new THREE.ShaderMaterial({
    side: THREE.BackSide,
    depthWrite: false,
    uniforms: {
      zenith: {value: new THREE.Color('#5c7773')},
      horizon: {value: new THREE.Color('#d2bb8a')},
      earth: {value: new THREE.Color('#61766b')},
    },
    vertexShader: /* glsl */`
      varying vec3 ray;
      void main() {
        ray = position;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.);
      }
    `,
    fragmentShader: /* glsl */`
      varying vec3 ray;
      uniform vec3 zenith;
      uniform vec3 horizon;
      uniform vec3 earth;
      void main() {
        vec3 d = normalize(ray);
        float h = smoothstep(-.12, .7, d.y);
        vec3 color = mix(horizon, zenith, h);
        color = mix(earth, color, smoothstep(-.27, .012, d.y));
        vec3 sunDir = normalize(vec3(-.58, .14, -.82));
        float sunlight = max(0., dot(d, sunDir));
        color += vec3(.28, .17, .055) * pow(sunlight, 12.);
        color += vec3(.77, .42, .16) * smoothstep(.9983, .99895, sunlight);
        float drift = sin(d.x * 20. + d.y * 56.) * sin(d.y * 87. - d.z * 11.);
        color += vec3(.034) * drift * (1. - abs(d.y));
        gl_FragColor = vec4(color, 1.);
        #include <tonemapping_fragment>
        #include <colorspace_fragment>
      }
    `,
  });
  const sky = new THREE.Mesh(new THREE.SphereGeometry(145, 30, 18), material);
  sky.renderOrder = -10;
  scene.add(sky);
}

function makeTerrain(scene, random) {
  const layers = [
    {z: -66, base: -11, height: 10, color: '#819387', scale: .096},
    {z: -49, base: -10, height: 9, color: '#627b73', scale: .13},
    {z: -34, base: -8, height: 7.5, color: '#4b6a63', scale: .14},
    {z: -24, base: -7, height: 6.5, color: '#3b5952', scale: .17},
    {z: -15, base: -6, height: 4.8, color: '#334941', scale: .22},
  ];
  for (const [level, layer] of layers.entries()) {
    const vertices = [], colors = [];
    const main = new THREE.Color(layer.color);
    const from = -90;
    const steps = 95;
    const ridge = Array.from({length: steps + 1}, (_, i) => {
      const x = from + i * 1.9;
      const wobble = Math.abs(Math.sin(x * layer.scale + level * 1.84));
      const slope = Math.sin(x * .038 + level * .73) * .32 + .3;
      return [x, layer.base + layer.height * (slope + wobble * .48) + random() * 1.07, layer.z + (random() - .5) * 2];
    });
    for (let i = 0; i < steps; i++) {
      const a = ridge[i], b = ridge[i + 1];
      const c = [a[0] + .9, layer.base - 7, a[2] + 9.5];
      const d = [b[0] + .9, layer.base - 7, b[2] + 9.5];
      vertices.push(...a, ...c, ...b, ...b, ...c, ...d);
      const shaded = main.clone().multiplyScalar(.87 + random() * .23);
      const low = main.clone().multiplyScalar(.73);
      for (const color of [shaded, low, shaded, shaded, low, low]) colors.push(color.r, color.g, color.b);
    }
    const ridges = new THREE.BufferGeometry();
    ridges.setAttribute('position', new THREE.Float32BufferAttribute(vertices, 3));
    ridges.setAttribute('color', new THREE.Float32BufferAttribute(colors, 3));
    scene.add(new THREE.Mesh(ridges, new THREE.MeshBasicMaterial({vertexColors: true, side: THREE.DoubleSide})));
  }
  const floor = new THREE.PlaneGeometry(190, 180, 39, 39);
  floor.rotateX(-Math.PI / 2);
  const pos = floor.attributes.position;
  const tints = [];
  const hill = new THREE.Color(0x414f3d);
  for (let i = 0; i < pos.count; i++) {
    const x = pos.getX(i), z = pos.getZ(i);
    const y = Math.cos(x * .085) * Math.sin(z * .16) * 2 + (random() - .5) * .9;
    pos.setY(i, y);
    const tint = hill.clone().multiplyScalar(.63 + random() * .66);
    tints.push(tint.r, tint.g, tint.b);
  }
  floor.setAttribute('color', new THREE.Float32BufferAttribute(tints, 3));
  floor.computeVertexNormals();
  const mesh = shape(scene, floor, standard(0xffffff, {vertexColors: true, flatShading: true}), 0, -6.8, 0);
  mesh.castShadow = false;

  const mistCanvas = document.createElement('canvas');
  mistCanvas.width = 128; mistCanvas.height = 128;
  const ctx = mistCanvas.getContext('2d');
  const grad = ctx.createRadialGradient(64, 64, 6, 64, 64, 62);
  grad.addColorStop(0, '#c9d5b6b0');
  grad.addColorStop(.42, '#b9cfaa64');
  grad.addColorStop(1, '#b9cfaa00');
  ctx.fillStyle = grad; ctx.fillRect(0, 0, 128, 128);
  const map = new THREE.CanvasTexture(mistCanvas);
  map.colorSpace = THREE.SRGBColorSpace;
  const mist = new THREE.SpriteMaterial({map, opacity: .63, transparent: true, depthWrite: false, fog: false});
  for (let i = 0; i < 9; i++) {
    const pocket = new THREE.Sprite(mist);
    pocket.position.set((i % 2 ? 9.7 : -11) + random() * 8, -3.7 + random() * 2.6, -24 + i * 2.1);
    pocket.scale.set(22 + random() * 12, 2 + random() * 1.8, 1);
    scene.add(pocket);
  }

  const dirt = stoneColors.map((color) => standard(color, {flatShading: true}));
  const rocks = new THREE.IcosahedronGeometry(1, 0);
  const shrubs = new THREE.ConeGeometry(1, 1, 5);
  const leaves = [0x4f5b43, 0x5f684a, 0x64735a, 0x394939].map((color) => standard(color, {flatShading: true}));
  for (let i = 0; i < 32; i++) {
    const x = -3.1 + (random() - .5) * 11.8, z = 2.0 + (random() - .5) * 9.4;
    const ob = shape(scene, rocks, dirt[i % dirt.length], x, -3.9 + random() * 1.4, z);
    ob.scale.set(1.2 + random() * 2, 1.03 + random() * 2.4, 1.4 + random() * 1.6);
    ob.rotation.set(random() * 4, random() * 4, random() * 4);
    if (i % 2) {
      const shrub = shape(scene, shrubs, leaves[i % leaves.length], x, -2.05 + random() * .7, z);
      shrub.scale.set(.25 + random() * .4, 1.12 + random() * .55, .25 + random() * .4);
    }
  }
  for (let i = 0; i < 28; i++) {
    const x = (random() - .45) * 37, z = -8 - random() * 16;
    const shrub = shape(scene, shrubs, leaves[i % leaves.length], x, -4.8 + random() * 1.3, z);
    shrub.scale.set(.4 + random(), 1.8 + random() * 3, .4 + random());
    shrub.castShadow = false;
  }
}

function makeTower(scene, random) {
  const tower = new THREE.Group();
  tower.position.set(-3.25, 0, 1.1);
  scene.add(tower);
  const masonry = stoneColors.map((color) => standard(color));
  const mortar = standard(0x474536);
  const slate = standard(0x605f50);
  const wood = standard(0x7c5e3e);
  const darkWood = standard(0x453228);
  box(tower, mortar, 0, .4, 0, 5.4, 6.9, 4.35);
  for (let course = 0; course < 12; course++) {
    const y = -2.82 + course * .54;
    const slope = 1 - course * .010;
    const brickWidth = 6.12 * slope / 8;
    for (let i = 0; i < 8; i++) {
      const jitter = course % 2 ? .19 * Math.sin((i / 7) * Math.PI) : 0;
      const x = (i - 3.5) * brickWidth + jitter;
      const shade = masonry[Math.floor(random() * masonry.length)];
      for (const side of [-1, 1]) {
        const brick = box(tower, shade, x, y + random() * .03, side * 2.43 * slope,
                          brickWidth * (.94 + random() * .04), .49, .49 + random() * .12);
        brick.rotation.z = (random() - .5) * .036;
      }
    }
    for (let i = 0; i < 6; i++) {
      const brickDepth = 4.42 * slope / 6;
      const z = (i - 2.5) * brickDepth + (course % 2 ? .13 : 0);
      for (const side of [-1, 1]) {
        const shade = masonry[Math.floor(random() * masonry.length)];
        box(tower, shade, side * 2.97 * slope, y, z, .42 + random() * .12, .49, brickDepth * .96);
      }
    }
  }

  box(tower, slate, 0, 3.46, 0, 6.3, .42, 5.12);
  for (let z = 0; z < 7; z++) {
    for (let x = 0; x < 9; x++) {
      box(tower, masonry[Math.floor(random() * masonry.length)], (x - 4) * .68, 3.71, (z - 3) * .72, .667, .12, .706);
    }
  }

  const parapet = (x, z, width, depth, wallHeight) => {
    box(tower, masonry[2], x, 3.73 + wallHeight / 2, z, width, wallHeight, depth);
    box(tower, masonry[3], x, 3.81 + wallHeight, z, width + .08, .15, depth + .08);
  };
  for (let i = 0; i < 6; i++) {
    parapet((i - 2.5) * 1.08, -2.23, .82, .41, i % 2 ? .95 : .62);
  }
  for (let i = 0; i < 5; i++) {
    parapet(-2.88, (i - 2) * 1.04, .45, .75, .92);
  }
  parapet(2.87, -1.92, .47, 1.08, .78);
  parapet(2.87, 1.99, .48, .91, .72);
  parapet(-2.55, 2.24, .88, .43, .64);
  parapet(1.96, 2.24, .9, .43, .64);

  const arch = new THREE.Shape();
  arch.moveTo(-.73, 0); arch.lineTo(.73, 0); arch.lineTo(.73, 1.3);
  arch.absarc(0, 1.3, .73, 0, Math.PI, false); arch.closePath();
  shape(tower, new THREE.ShapeGeometry(arch, 16), standard(0x30251e), -.95, -1.72, 2.60);
  for (let i = 0; i < 8; i++) {
    const theta = (i + .5) / 8 * Math.PI;
    const stone = box(tower, masonry[3], -.95 + Math.cos(theta) * .78, -.42 + Math.sin(theta) * .78, 2.69, .26, .28, .20);
    stone.rotation.z = theta - Math.PI * .5;
  }
  box(tower, wood, -.95, -.94, 2.628, .47, 1.48, .045);
  box(tower, darkWood, -.95, -.80, 2.659, .51, .09, .05);
  for (let i = 0; i < 10; i++) {
    box(tower, masonry[i % masonry.length], 1.29 + i * .15, -2.2 + i * .49, 3.26 + i * .12, .98, .25, .72);
  }

  for (const [x, z] of [[1.53, .54], [2.11, .54], [1.53, 1.38], [2.11, 1.38]]) {
    box(tower, darkWood, x, 4.11, z, .105, .72, .123);
  }
  box(tower, wood, 1.82, 4.49, .96, .91, .14, 1.02);
  const paper = box(tower, standard(0xbba77d), 1.77, 4.585, .89, .48, .035, .65);
  paper.rotation.y = -.18;
  for (let i = 0; i < 5; i++) box(tower, darkWood, 1.78, 4.61, .67 + i * .07, .29 - i * .018, .009, .014);

  stick(tower, [-2.15, 3.77, -.82], [-2.15, 7.0, -.82], .058, .044, darkWood);
  const flagGeometry = new THREE.PlaneGeometry(1.29, .64, 14, 8);
  flagGeometry.translate(.645, -.13, 0);
  const flag = shape(tower, flagGeometry, standard(0xa56243, {side: THREE.DoubleSide}), -2.14, 6.64, -.82);
  flag.rotation.y = .34;
  const cloth = flagGeometry.attributes.position;
  const flagRest = new Float32Array(cloth.array);

  const fire = new THREE.Group();
  fire.position.set(-1.67, 3.84, 1.42);
  tower.add(fire);
  const metal = standard(0x403b2f, {metalness: .28});
  for (const side of [-1, 1]) {
    stick(fire, [side * .31, 0, .22], [0, .67, 0], .037, .045, metal);
    stick(fire, [side * .31, 0, -.22], [0, .67, 0], .037, .045, metal);
  }
  shape(fire, new THREE.CylinderGeometry(.45, .27, .22, 10), metal, 0, .62, 0);
  shape(fire, new THREE.TorusGeometry(.417, .054, 5, 10), metal, 0, .73, 0).rotation.x = Math.PI / 2;
  const embers = new THREE.PointLight(0xff9b4b, 10, 9, 2);
  embers.position.set(0, 1.16, 0);
  fire.add(embers);
  const flames = [];
  for (let i = 0; i < 7; i++) {
    const flame = shape(fire, new THREE.IcosahedronGeometry(.16, 0),
      new THREE.MeshBasicMaterial({color: [0xffbc4d, 0xe86c26, 0xffdf94][i % 3]}),
      (random() - .5) * .44, .79 + random() * .28, (random() - .5) * .36);
    flame.scale.set(.85, 1.9 + random() * 1.9, .8);
    flame.castShadow = false;
    flames.push(flame);
  }
  return {tower, flag, flagRest, flames, embers};
}

function drapeGeometry() {
  const outer = new THREE.LatheGeometry([
    new THREE.Vector2(.49, .13),
    new THREE.Vector2(.44, .44),
    new THREE.Vector2(.365, .78),
    new THREE.Vector2(.30, 1.12),
    new THREE.Vector2(.14, 1.30),
  ], 11, .55, Math.PI * 2 - 1.1);
  const points = outer.attributes.position;
  for (let i = 0; i < points.count; i++) {
    const depth = points.getZ(i);
    points.setZ(i, depth * .65 - (.95 - points.getY(i)) * .12);
  }
  outer.computeVertexNormals();
  return outer;
}

function makeWatcher(tower) {
  const root = new THREE.Group();
  root.position.set(.14, 3.78, .04);
  root.scale.setScalar(1.13);
  tower.add(root);
  const bronze = standard(0xc1885d);
  const leather = standard(0x322b24);
  const linen = standard(0xc8ac88);
  const uniform = standard(0x384136);
  const cloak = standard(0x9d5338, {side: THREE.DoubleSide, roughness: .95});
  const glove = standard(0x5b4231);
  const brass = standard(0x5a644f, {metalness: .25});
  const cloakPiece = shape(root, drapeGeometry(), cloak, 0, .14, -.12);
  cloakPiece.rotation.y = Math.PI;
  shape(root, new THREE.CylinderGeometry(.24, .29, .74, 8), uniform, 0, .94, .02);
  const belt = shape(root, new THREE.CylinderGeometry(.284, .28, .11, 8), leather, 0, .77, .025);
  belt.scale.z = .97;
  box(root, bronze, .045, .77, .289, .11, .1, .045);
  for (const side of [-1, 1]) {
    stick(root, [side * .123, .71, .025], [side * .15, .29, .04], .1, .105, uniform);
    box(root, leather, side * .154, .21, .039, .167, .36, .20);
    box(root, leather, side * .155, .064, .126, .18, .13, .35);
  }
  const hood = new THREE.Group();
  hood.position.set(0, 1.49, 0);
  root.add(hood);
  const hoodMesh = shape(hood, new THREE.IcosahedronGeometry(.289, 2), cloak, 0, .062, -.061);
  hoodMesh.scale.set(1.02, 1.13, .97);
  const face = shape(hood, new THREE.SphereGeometry(.206, 12, 8), linen, 0, .018, .111);
  face.scale.set(.83, 1.13, .77);
  box(hood, leather, 0, .051, .235, .246, .08, .053);
  box(hood, cloak, 0, -.12, .109, .4, .111, .3);

  const arms = new THREE.Group();
  arms.position.set(0, 1.215, .04);
  root.add(arms);
  for (const side of [-1, 1]) {
    stick(arms, [side * .251, -.019, 0], [side * .33, -.15, .24], .122, .097, cloak);
    stick(arms, [side * .33, -.15, .24], [side * .154, .19, .44], .094, .069, uniform);
    shape(arms, new THREE.SphereGeometry(.074, 8, 6), glove, side * .148, .17, .441);
  }
  const binoculars = new THREE.Group();
  binoculars.position.set(0, .286, .445);
  arms.add(binoculars);
  const lens = new THREE.MeshBasicMaterial({color: 0x85b9a2});
  for (const side of [-1, 1]) {
    stick(binoculars, [side * .104, 0, -.075], [side * .115, 0, .17], .07, .084, leather);
    stick(binoculars, [side * .115, 0, .165], [side * .115, 0, .199], .085, .085, brass);
    stick(binoculars, [side * .115, 0, .200], [side * .115, 0, .205], .066, .066, lens);
  }
  box(binoculars, brass, 0, 0, .025, .102, .064, .132);
  const writingArms = new THREE.Group();
  root.add(writingArms);
  stick(writingArms, [-.25, 1.20, .02], [-.31, .88, .24], .12, .09, cloak);
  stick(writingArms, [-.31, .88, .24], [-.21, .73, .63], .09, .068, uniform);
  shape(writingArms, new THREE.SphereGeometry(.071, 8, 6), glove, -.21, .73, .63);
  const writingHand = new THREE.Group();
  writingHand.position.set(.18, .77, .59);
  writingArms.add(writingHand);
  stick(writingArms, [.25, 1.20, .02], [.34, .90, .25], .12, .091, cloak);
  stick(writingArms, [.34, .90, .25], [.18, .77, .59], .09, .063, uniform);
  shape(writingHand, new THREE.SphereGeometry(.073, 8, 6), glove, 0, 0, 0);
  stick(writingHand, [.06, .19, -.06], [-.02, -.06, .19], .027, .01, bronze);
  const quiver = box(root, leather, -.315, .785, -.22, .16, .43, .18);
  quiver.rotation.z = -.24;
  return {root, hood, arms, cloakPiece, writingArms, writingHand};
}

function makeBoard(scene) {
  const anchor = new THREE.Group();
  anchor.position.set(5.35, 2.6, -7.25);
  anchor.rotation.y = .45;
  scene.add(anchor);
  const frame = standard(0x4c5d4e, {metalness: .44});
  const edges = new THREE.MeshBasicMaterial({color: 0x89ac8c, fog: false});
  const timber = standard(0x485347);
  for (const x of [-2.84, 2.84]) {
    box(anchor, timber, x, -3.5, -.24, .29, 7.5, .33);
    stick(anchor, [x, -1.63, -.04], [x * .81, -6.05, -1.42], .075, .095, timber);
  }
  box(anchor, frame, 0, 0, -.14, 7.32, 4.5, .39);
  box(anchor, edges, 0, 0, .09, 7.07, 4.23, .08);
  const textureCanvas = document.createElement('canvas');
  textureCanvas.width = 1080;
  textureCanvas.height = 620;
  const ctx = textureCanvas.getContext('2d');
  const display = new THREE.CanvasTexture(textureCanvas);
  display.colorSpace = THREE.SRGBColorSpace;
  display.anisotropy = 4;
  const screen = new THREE.Mesh(new THREE.PlaneGeometry(6.91, 4.06),
    new THREE.MeshBasicMaterial({map: display, fog: false, toneMapped: false}));
  screen.position.z = .16;
  anchor.add(screen);
  const light = new THREE.PointLight(0x9fd9ac, 14, 13, 2);
  light.position.set(0, .9, .85);
  anchor.add(light);

  function draw(quotes, status) {
    const glow = ctx.createLinearGradient(0, 0, 1080, 620);
    glow.addColorStop(0, '#1d3933');
    glow.addColorStop(1, '#0e2424');
    ctx.fillStyle = glow;
    ctx.fillRect(0, 0, 1080, 620);
    ctx.strokeStyle = '#608c7560';
    ctx.lineWidth = 2;
    for (let x = 44; x < 1030; x += 33) {
      ctx.beginPath(); ctx.moveTo(x, 146); ctx.lineTo(x, 597); ctx.stroke();
    }
    for (let y = 147; y < 597; y += 31) {
      ctx.beginPath(); ctx.moveTo(44, y); ctx.lineTo(1036, y); ctx.stroke();
    }
    ctx.fillStyle = '#e0f5cc';
    ctx.font = 'bold 64px system-ui';
    ctx.fillText('行情看板', 45, 103);
    ctx.fillStyle = '#aed4b3';
    ctx.font = '30px system-ui';
    ctx.textAlign = 'right';
    ctx.fillText(status, 1036, 103);
    ctx.textAlign = 'left';
    const visible = quotes.slice(0, 4);
    if (visible.length === 0) {
      ctx.fillStyle = '#c6dbc0';
      ctx.font = '50px system-ui';
      ctx.fillText(status, 68, 290);
    }
    visible.forEach((quote, index) => {
      const y = 231 + index * 98;
      ctx.fillStyle = '#102c27ea';
      ctx.fillRect(46, y - 58, 987, 81);
      ctx.fillStyle = '#def3cb';
      ctx.font = 'bold 53px monospace';
      ctx.fillText(quote.symbol, 66, y);
      ctx.textAlign = 'right';
      ctx.fillStyle = '#cee7d3';
      ctx.fillText(quote.price, 720, y);
      ctx.fillStyle = quote.sign === 'up' ? '#ffc0a9' : '#c7e995';
      ctx.fillText(quote.change, 1014, y);
      ctx.textAlign = 'left';
    });
    display.needsUpdate = true;
  }
  return {anchor, draw};
}

export function mountTower(canvas, onFailure) {
  let renderer;
  try {
    renderer = new THREE.WebGLRenderer({canvas, antialias: true, powerPreference: 'high-performance'});
  } catch {
    onFailure(true);
    return {update() {}, pause() {}};
  }
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.65));
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.39;
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = THREE.PCFShadowMap;

  const scene = new THREE.Scene();
  scene.fog = new THREE.FogExp2(0x879381, .022);
  const camera = new THREE.OrthographicCamera(-12, 12, 6, -6, .1, 210);
  const random = randomGenerator(182);
  makeSky(scene);
  makeTerrain(scene, random);
  const {tower, flag, flagRest, flames, embers} = makeTower(scene, random);
  const watcher = makeWatcher(tower);
  const board = makeBoard(scene);
  scene.add(new THREE.HemisphereLight(0xe5f0d3, 0x626453, 2.15));
  const sun = new THREE.DirectionalLight(0xffd298, 2.2);
  sun.position.set(-15, 20, -5);
  sun.castShadow = true;
  sun.shadow.mapSize.set(1024, 1024);
  Object.assign(sun.shadow.camera, {left: -14, right: 14, top: 13, bottom: -12, near: 1, far: 80});
  sun.shadow.bias = -.0004;
  sun.shadow.normalBias = .055;
  scene.add(sun);
  const fill = new THREE.DirectionalLight(0xb4e0d1, .89);
  fill.position.set(12, 7, 8);
  scene.add(fill);

  const preference = matchMedia('(prefers-reduced-motion: reduce)');
  let phase = 'waiting', paused = false, inViewport = true, available = true;
  let lastBoard = '';
  let visibleWidth = 0;
  let lastDraw = 0;
  let mounted = true;
  let running = false;

  function pose(ms, animated) {
    const t = animated ? ms / 1000 : 0;
    const writing = phase === 'writing' || phase === 'done';
    const observing = phase === 'observing';
    const waiting = phase === 'waiting';
    const heading = writing ? 1.14 : waiting ? 1.26 : 2.35;
    const armAngle = waiting ? .75 : observing ? -.14 : -.022;
    const speed = animated ? .14 : 1;
    watcher.root.rotation.y = THREE.MathUtils.lerp(watcher.root.rotation.y, heading, speed);
    watcher.root.position.x = THREE.MathUtils.lerp(watcher.root.position.x, writing ? 1.10 : .13, speed);
    watcher.root.position.z = THREE.MathUtils.lerp(watcher.root.position.z, writing ? .63 : .04, speed);
    watcher.arms.rotation.x = THREE.MathUtils.lerp(watcher.arms.rotation.x, armAngle, speed);
    watcher.arms.visible = !writing;
    watcher.writingArms.visible = writing;
    watcher.writingHand.rotation.y = phase === 'writing' ? Math.sin(t * 4.8) * .17 : 0;
    watcher.hood.rotation.x = writing ? .24 : observing ? -.1 : .035;
    watcher.hood.rotation.z = Math.sin(t * 1.22) * .058;
    watcher.cloakPiece.rotation.z = Math.sin(t * 1.7) * .045;
    const cloth = flag.geometry.attributes.position;
    for (let i = 0; i < cloth.count; i++) {
      const x = flagRest[i * 3], y = flagRest[i * 3 + 1];
      cloth.setZ(i, Math.sin(x * 5 + y * 2.4 - t * 2.5) * x * .15);
    }
    cloth.needsUpdate = true;
    for (const [index, flame] of flames.entries()) {
      flame.scale.y = 1.7 + .9 * Math.sin(t * (4.1 + index * .31) + index * 1.49);
      flame.rotation.z = Math.sin(t * 3.6 + index) * .31;
    }
    embers.intensity = (observing ? 13 : writing ? 17 : 10) + Math.sin(t * 4.5) * 1.5;
  }

  function render(ms = 0, animated = false) {
    if (!available || visibleWidth === 0) return;
    pose(ms, animated);
    renderer.render(scene, camera);
  }

  function resetLoop() {
    const shouldRun = mounted && available && !paused && !preference.matches && !document.hidden && inViewport;
    if (running !== shouldRun) {
      running = shouldRun;
      renderer.setAnimationLoop(shouldRun ? (time) => {
        if (time - lastDraw < 30) return;
        lastDraw = time;
        render(time, true);
      } : null);
    }
    if (!running) render();
  }

  const resize = new ResizeObserver(([entry]) => {
    const {width, height} = entry.contentRect;
    if (!width || !height) return;
    visibleWidth = width;
    const aspect = width / height;
    const horizontal = 11.7;
    const vertical = horizontal / aspect;
    camera.position.set(13.8, 11.9, 23.8);
    camera.lookAt(.25, 2.04 + (aspect < 1.25 ? .15 : 0), -2.5);
    Object.assign(camera, {left: -horizontal, right: horizontal, top: vertical, bottom: -vertical});
    camera.updateProjectionMatrix();
    renderer.setSize(width, height, false);
    render();
  });
  resize.observe(canvas);
  const intersection = new IntersectionObserver(([entry]) => {
    inViewport = entry.isIntersecting;
    resetLoop();
  });
  intersection.observe(canvas);
  function lose(event) {
    event.preventDefault();
    available = false;
    onFailure(true);
    resetLoop();
  }
  function restore() {
    available = true;
    onFailure(false);
    resetLoop();
    render();
  }
  canvas.addEventListener('webglcontextlost', lose);
  canvas.addEventListener('webglcontextrestored', restore);
  document.addEventListener('visibilitychange', resetLoop);
  preference.addEventListener('change', resetLoop);
  board.draw([], '等待行情');
  resetLoop();

  return {
    update(next) {
      phase = next.phase;
      const fingerprint = JSON.stringify([next.quotes, next.status]);
      if (lastBoard !== fingerprint) {
        lastBoard = fingerprint;
        board.draw(next.quotes, next.status);
      }
      if (!running) render();
    },
    pause(value) {
      paused = value;
      resetLoop();
    },
    dispose() {
      mounted = false;
      renderer.setAnimationLoop(null);
      resize.disconnect();
      intersection.disconnect();
      canvas.removeEventListener('webglcontextlost', lose);
      canvas.removeEventListener('webglcontextrestored', restore);
      document.removeEventListener('visibilitychange', resetLoop);
      preference.removeEventListener('change', resetLoop);
      scene.traverse((obj) => {
        if (obj.geometry && obj.geometry !== boxGeometry) obj.geometry.dispose();
        if (obj.material?.map) obj.material.map.dispose();
        obj.material?.dispose();
      });
      renderer.dispose();
    },
  };
}
