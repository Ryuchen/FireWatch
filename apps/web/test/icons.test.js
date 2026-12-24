import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import * as Lucide from 'lucide';

const source = readFileSync(new URL('../src/icons.js', import.meta.url), 'utf8');
const templateDir = new URL('../src/', import.meta.url);
const templateSources = readdirSync(templateDir)
  .filter((name) => name.startsWith('template-') && name.endsWith('.js'))
  .map((name) => readFileSync(new URL(name, templateDir), 'utf8'));
const allMarkup = [readFileSync(new URL('../index.html', import.meta.url), 'utf8'), ...templateSources].join('\n');
const importBlock = source.match(/import\s*\{([\s\S]*?)\}\s*from\s*'lucide'/)[1];
const imported = importBlock.split(',').map(s => s.trim()).filter(name => name && name !== 'createIcons').sort();
const mapBlock = source.match(/const icons\s*=\s*\{([\s\S]*?)\};/)[1];
const mapped = mapBlock.split(',').map(s => s.trim()).filter(Boolean).sort();

const toPascal = (kebab) => kebab.split('-').map(part => part[0].toUpperCase() + part.slice(1)).join('');

test('icons.js registry keys match its lucide imports exactly', () => {
  assert.deepEqual(mapped, imported);
});

test('every registered icon is a real lucide export and is used at runtime', () => {
  const htmlNames = new Set([...allMarkup.matchAll(/data-lucide="([\w-]+)"/g)].map(m => toPascal(m[1])));
  for (const name of mapped) {
    assert.ok(Lucide[name], `lucide does not export ${name}`);
  }
  // Cover all HTML icons and allow dynamically referenced icons declared in source strings.
  for (const m of htmlNames) {
    assert.ok(mapped.includes(m), `index.html or workspace template icon not registered: ${m}`);
  }
});

test('every static data-lucide in index.html and templates resolves to a registered icon', () => {
  const names = [...allMarkup.matchAll(/data-lucide="([\w-]+)"/g)].map(m => m[1]);
  assert.ok(names.length > 0);
  for (const name of names) {
    assert.ok(mapped.includes(toPascal(name)), `unregistered data-lucide="${name}"`);
  }
});
