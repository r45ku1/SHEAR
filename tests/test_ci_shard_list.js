// tests/ci_shard.js says it takes "the same globs as package.json": every test file that
// `npm test` names is in its list, so a run that is split into shards leaves none out.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { allTestFiles } from './ci_shard.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');

test('every file npm test names is in the shard list', () => {
  const script = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8')).scripts.test;
  const globs = script.split(/\s+/).filter((w) => /^[\w./*-]+\.js$/.test(w) && w.includes('/'));
  assert.ok(globs.length >= 9, globs.join(' '));
  const named = [];
  for (const g of globs) {
    const dir = dirname(g);
    const re = new RegExp(`^${g.slice(dir.length + 1).replace(/[.]/g, '\\.').replace(/\*/g, '.*')}$`);
    if (!existsSync(join(ROOT, dir))) continue;
    for (const name of readdirSync(join(ROOT, dir))) if (re.test(name)) named.push(`${dir}/${name}`);
  }
  assert.ok(named.length > 300);
  const listed = new Set(allTestFiles());
  assert.deepEqual(named.filter((f) => !listed.has(f)).sort(), []);
});
