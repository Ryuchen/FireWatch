import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, readdirSync} from 'node:fs';

function stripComments(text) {
  return text.replace(/\/\*[\s\S]*?\*\//g, '');
}

function declarations(css) {
  const out = [];
  let buf = '', depth = 0, quote = null;
  const flush = () => {
    const idx = buf.indexOf(':');
    if (idx > 0) out.push([buf.slice(0, idx).trim(), buf.slice(idx + 1).trim()]);
    buf = '';
  };
  for (const ch of stripComments(css)) {
    if (quote) {
      if (ch === quote) quote = null;
      buf += ch;
      continue;
    }
    if (ch === '"' || ch === "'") { quote = ch; buf += ch; continue; }
    if (ch === '(') depth += 1;
    else if (ch === ')') depth = Math.max(0, depth - 1);
    if ((ch === ';' || ch === '{' || ch === '}') && depth === 0) { flush(); continue; }
    buf += ch;
  }
  flush();
  return out;
}

function outsideFunctions(value) {
  let out = '', depth = 0;
  for (let i = 0; i < value.length; i++) {
    const ch = value[i];
    if (ch === '(') {
      depth += 1;
      out = out.replace(/[a-zA-Z-]+$/, '');
    } else if (ch === ')') {
      depth = Math.max(0, depth - 1);
    } else if (depth === 0) out += ch;
  }
  return out;
}

const propPattern = /^(?:scroll-)?(margin|padding)(?:-(?:top|right|bottom|left|inline|block|inline-start|inline-end|block-start|block-end|start|end))?$/;

test('every CSS margin is a multiple of 4px and padding is a multiple of 2px', () => {
  const srcDir = new URL('../src/', import.meta.url);
  const files = readdirSync(srcDir).filter(name => name.endsWith('.css'));
  assert.ok(files.length >= 20);
  let marginCount = 0, paddingCount = 0;

  for (const name of files) {
    const css = readFileSync(new URL(name, srcDir), 'utf8');
    for (const [prop, rawValue] of declarations(css)) {
      const kind = prop.match(propPattern)?.[1];
      if (!kind) continue;
      const value = rawValue.replace(/!important/g, '').trim();
      assert.ok(!value.includes('clamp('), `${name}: fluid clamp not allowed in ${prop} (${value})`);
      const outside = outsideFunctions(value);
      const leftovers = outside.replace(/-?\d+(?:\.\d+)?px|0|auto|[\s,]/g, '');
      assert.equal(leftovers, '', `${name}: unparsed ${prop} tokens in "${value}"`);
      for (const m of outside.matchAll(/-?\d+(?:\.\d+)?px/g)) {
        const n = Number(m[0].slice(0, -2));
        if (kind === 'margin') {
          assert.equal(Math.abs(n % 4), 0, `${name}: margin ${m[0]} not multiple of 4 (${prop}: ${value})`);
          marginCount += 1;
        } else {
          assert.equal(Math.abs(n % 2), 0, `${name}: padding ${m[0]} not multiple of 2 (${prop}: ${value})`);
          paddingCount += 1;
        }
      }
      for (const fn of value.matchAll(/(?:calc|max|min|clamp)\([^)]*\)/g)) {
        for (const m of fn[0].matchAll(/-?\d+(?:\.\d+)?px/g)) {
          const n = Number(m[0].slice(0, -2));
          assert.equal(Math.abs(n % (kind === 'margin' ? 4 : 2)), 0, `${name}: ${fn[0]} in ${prop} violates spacing unit`);
        }
      }
    }
  }
  assert.ok(marginCount > 100, `expected margin coverage, got ${marginCount}`);
  assert.ok(paddingCount > 200, `expected padding coverage, got ${paddingCount}`);
});

test('radius tokens unify control arc and reserve full pill for switches and progress', () => {
  const themeCss = readFileSync(new URL('../src/theme.css', import.meta.url), 'utf8');
  assert.match(themeCss, /--control-radius:\s*8px;/);
  assert.match(themeCss, /--pill-radius:\s*var\(--control-radius\);/);
  assert.match(themeCss, /--code-radius:\s*4px;/);
  assert.match(themeCss, /--card-radius:\s*16px;/);

  const srcDir = new URL('../src/', import.meta.url);
  for (const name of readdirSync(srcDir).filter(file => file.endsWith('.css'))) {
    const clean = stripComments(readFileSync(new URL(name, srcDir), 'utf8'));
    for (const m of clean.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
      const selector = m[1].trim();
      if (!/border-radius:\s*999px/.test(m[2])) continue;
      assert.ok(/progress|bar-track|bar-fill|preference-switch|capsule/.test(selector), `${name}: unexpected 999px radius on ${selector}`);
    }
  }
});
