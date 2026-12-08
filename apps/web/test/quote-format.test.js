// Behavior baseline for the pure quote→display transforms (governance G006 stage 2).
//
// quote-format.js is a leaf (imports nothing from src/) and the single authority
// for price/change/sign/time rendering; these were previously defined only in
// main.js and handed to workspace modules as DI parameters. These tests pin the
// observable behavior of each transform so the orchestrator and market-catalog
// can depend on the leaf without re-verifying it by hand.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const src = (name) => readFileSync(new URL(`../src/${name}.js`, import.meta.url), 'utf8');

const { priceText, changeText, changeSign, quoteTime } = await import('../src/quote-format.js');

test('quote-format.js is a leaf — it imports no sibling modules', () => {
  assert.doesNotMatch(src('quote-format'), /from '\.\//,
    'quote-format.js must stay dependency-free so any module can import it');
});

test('priceText renders two-decimal prices and falls back for missing or non-finite values', () => {
  assert.equal(priceText({ price: 12.3 }), '12.30');
  assert.equal(priceText({ price: 0 }), '0.00');
  assert.equal(priceText({ price: 1234.5 }), '1234.50');
  assert.equal(priceText({}), '—');
  assert.equal(priceText({ price: NaN }), '—');
  assert.equal(priceText(null), '—');
});

test('changeText renders a signed percent and falls back for missing or non-finite values', () => {
  assert.equal(changeText({ change_pct: 1.5 }), '+1.50%');
  assert.equal(changeText({ change_pct: -2.25 }), '-2.25%');
  assert.equal(changeText({ change_pct: 0 }), '0.00%');
  assert.equal(changeText({}), '—');
  assert.equal(changeText(null), '—');
});

test('changeSign classifies direction from the change percent', () => {
  assert.equal(changeSign({ change_pct: 1 }), 'up');
  assert.equal(changeSign({ change_pct: -1 }), 'down');
  assert.equal(changeSign({ change_pct: 0 }), '');
  assert.equal(changeSign({}), '');
  assert.equal(changeSign(null), '');
});

test('quoteTime formats as_of in Shanghai time and guards missing or invalid input', () => {
  // 2026-12-08T01:00:00Z is 09:00 in Asia/Shanghai (UTC+8); sv-SE short date+time.
  assert.equal(quoteTime({ as_of: '2026-12-08T01:00:00Z' }), '2026-12-08 09:00');
  assert.equal(quoteTime({}), '');
  assert.equal(quoteTime({ as_of: 'not-a-date' }), '');
  assert.equal(quoteTime(null), '');
});