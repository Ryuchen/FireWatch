// Boundary contracts for the numeric-display module (governance D-format).
//
// format.js is the single authority for the CNY money formatter and the numeric
// clamp; both were previously re-defined verbatim per module. It is a leaf
// (imports nothing from src/), so every module may depend on it without cycles.
// This file pins the STRUCTURE — the exported surface, leaf purity, and the rule
// that the canonical money/clamp primitives are not re-declared per module —
// while dom-boundary.test.js pins the DOM layer and the runtime tests pin
// behavior. A rename, a new src/ import inside format.js, or a fresh byte-identical
// money/clamp must fail here first, not in the browser.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const src = (name) => readFileSync(new URL(`../src/${name}.js`, import.meta.url), 'utf8');
const exportedNames = (name) =>
  [...src(name).matchAll(/^export (?:const|function|class) ([\w$]+)/gm)].map((m) => m[1]).sort();
const localImports = (name) =>
  [...src(name).matchAll(/^import .* from '\.\/([\w-]+)\.js'/gm)].map((m) => m[1]).sort();

test('format.js exports exactly the numeric-display surface', () => {
  assert.deepEqual(exportedNames('format'), ['clamp', 'money']);
});

test('format.js is a leaf — it imports nothing from src/', () => {
  assert.deepEqual(localImports('format'), []);
});

test('format.js evaluates without a DOM (pure leaf, no eval-time side effects)', async () => {
  assert.equal(typeof document, 'undefined', 'this test must run without DOM globals');
  const surface = await import('../src/format.js');
  assert.deepEqual(Object.keys(surface).sort(), ['clamp', 'money']);
});

test('the money and clamp primitives have exactly one authority (D-format)', () => {
  // money (CNY currency formatter) and clamp (numeric clamp) were re-defined
  // verbatim per module and now live in format.js. Semantically-distinct
  // per-module variants are documented here with the marker their definition
  // must carry; a new byte-identical copy must fail here, not ship silently.
  const DOCUMENTED_VARIANTS = {
    'paper.js': { name: 'money', marker: 'minimumFractionDigits' },
    'station-brief.js': { name: 'money', marker: 'number(' },
    'mind-camera.js': { name: 'clamp', marker: 'MAX_SCALE' },
  };
  const files = readdirSync(new URL('../src/', import.meta.url)).filter((f) => f.endsWith('.js'));
  const localDefs = [];
  for (const file of files) {
    const text = readFileSync(new URL(`../src/${file}`, import.meta.url), 'utf8');
    for (const line of text.split('\n')) {
      const m = /^const (money|clamp) = /.exec(line);
      if (m) localDefs.push({ file, name: m[1], line: line.trim() });
    }
  }
  for (const entry of localDefs) {
    const variant = DOCUMENTED_VARIANTS[entry.file];
    assert.ok(variant,
      `undocumented local ${entry.name} in ${entry.file} — import it from format.js or document the variant`);
    assert.equal(entry.name, variant.name,
      `${entry.file} documents a ${variant.name} variant but re-defines ${entry.name}`);
    assert.ok(entry.line.includes(variant.marker),
      `${entry.file} ${entry.name} must carry its documented marker ${variant.marker}`);
  }
  // format.js owns the canonical exports; neither primitive is re-defined locally.
  assert.ok(exportedNames('format').includes('money'), 'format.js must export money');
  assert.ok(exportedNames('format').includes('clamp'), 'format.js must export clamp');
});