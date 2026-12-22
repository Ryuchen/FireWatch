import test from 'node:test';
import assert from 'node:assert/strict';
import {assistantExamples, readReasoningEffort, writeReasoningEffort} from '../src/assistant-context.js';

test('reasoning effort preference accepts default/low/medium/high and rejects unknown values', () => {
  const store = new Map();
  const storage = {getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, v)};
  assert.equal(readReasoningEffort(storage), '');
  assert.equal(writeReasoningEffort(storage, 'high'), 'high');
  assert.equal(readReasoningEffort(storage), 'high');
  store.set('fw-reasoning-effort', 'xhigh');
  assert.equal(readReasoningEffort(storage), '');
  assert.equal(writeReasoningEffort(storage, 'ultra'), '');
  assert.ok(assistantExamples.length >= 3);
});
