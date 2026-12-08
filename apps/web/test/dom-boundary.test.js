// Boundary contracts for the DOM-primitive module (governance G006 / D-dom).
//
// dom.js is the single authority for element creation and lookup. It is a leaf
// (imports nothing from src/), so every module may depend on it without cycles.
// This file pins the STRUCTURE — the exported surface, leaf purity, and the
// rule that the plain `$` primitive is not re-implemented per module — while
// state-boundary.test.js pins the state layer and the runtime tests pin behavior.
// A rename, a new src/ import inside dom.js, or a fresh local `$` must fail here
// first, not in the browser.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const src = (name) => readFileSync(new URL(`../src/${name}.js`, import.meta.url), 'utf8');
const exportedNames = (name) =>
  [...src(name).matchAll(/^export (?:const|function|class) ([\w$]+)/gm)].map((m) => m[1]).sort();
const localImports = (name) =>
  [...src(name).matchAll(/^import .* from '\.\/([\w-]+)\.js'/gm)].map((m) => m[1]).sort();

test('dom.js exports exactly the DOM primitive surface', () => {
  assert.deepEqual(exportedNames('dom'), ['$', 'button', 'el', 'empty', 'icon', 'option']);
});

test('dom.js is a leaf — it imports nothing from src/', () => {
  assert.deepEqual(localImports('dom'), []);
});

test('dom.js evaluates without a DOM (pure leaf, no eval-time side effects)', async () => {
  assert.equal(typeof document, 'undefined', 'this test must run without DOM globals');
  const surface = await import('../src/dom.js');
  assert.deepEqual(Object.keys(surface).sort(), ['$', 'button', 'el', 'empty', 'icon', 'option']);
});

test('the plain $ primitive has exactly one authority (D-dom)', () => {
  // Variants that are semantically distinct from the plain primitive are
  // documented here with the marker their definition must carry. Adding a new
  // parallel `$` means either canonicalizing it onto dom.js or documenting the
  // variant — it may not appear silently.
  const DOCUMENTED_VARIANTS = { 'paper-account-controls.js': "'paper-control-'" };
  const files = readdirSync(new URL('../src/', import.meta.url)).filter((f) => f.endsWith('.js'));
  const localDollar = [];
  for (const file of files) {
    const text = readFileSync(new URL(`../src/${file}`, import.meta.url), 'utf8');
    for (const line of text.split('\n')) {
      if (/^const \$ = /.test(line)) localDollar.push({ file, line: line.trim() });
    }
  }
  for (const entry of localDollar) {
    const marker = DOCUMENTED_VARIANTS[entry.file];
    assert.ok(marker,
      `undocumented local $ in ${entry.file} — import it from dom.js or document the variant`);
    assert.ok(entry.line.includes(marker),
      `${entry.file} $ must carry its documented marker ${marker}`);
  }
  // dom.js owns the canonical export; the plain primitive is never re-defined.
  assert.ok(exportedNames('dom').includes('$'), 'dom.js must export $');
});