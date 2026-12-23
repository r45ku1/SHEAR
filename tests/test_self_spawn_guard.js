// A test file that spawns its own file as a child must not register its tests in that child.
// A child that registers them runs them, and a test that spawns the file again spawns children
// without end (5 Dec: a P3 red forked itself until the test host ran out of memory). So in such a
// file no describe/it/test call sits at column 0: each is inside an if block or behind an
// "if (<not a child>)" on its own line. A child that has its own fixture file is not a self-spawn.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const TREES = ['node/tests', 'pool/tests', 'tests', 'crypto', 'sheark-miner/tests', 'sentinel/tests'];

function testFiles(dir) {
  const out = [];
  const abs = path.join(root, dir);
  if (!fs.existsSync(abs)) return out;
  for (const ent of fs.readdirSync(abs, { withFileTypes: true })) {
    const rel = path.join(dir, ent.name);
    if (ent.isDirectory()) {
      if (ent.name === 'node_modules' || ent.name.startsWith('.')) continue;
      out.push(...testFiles(rel));
    } else if (/\.(m?js)$/.test(ent.name) && /(^test_|\.test\.m?js$)/.test(ent.name)) {
      out.push(rel);
    }
  }
  return out;
}

/** Names bound to this file's own path, and whether the file spawns one of them (or the URL path). */
export function spawnsItself(src) {
  const names = [...src.matchAll(/(?:const|let|var)\s+(\w+)\s*=\s*fileURLToPath\(\s*import\.meta\.url\s*\)/g)].map((m) => m[1]);
  const target = ['fileURLToPath\\(\\s*import\\.meta\\.url\\s*\\)', 'process\\.argv\\[1\\]', ...names].join('|');
  const call = new RegExp(`(?:spawn|spawnSync|execFile|execFileSync|fork)\\(\\s*(?:process\\.execPath\\s*,\\s*\\[\\s*(?:[^\\]]*?,\\s*)?)?(?:${target})(?![\\w$])`);
  return call.test(src);
}

/** Line numbers of describe/it/test/suite calls at column 0 (registered by every run of the file). */
export function unguardedRegistrations(src) {
  return src.split(/\r?\n/).flatMap((line, i) => (/^(describe|it|test|suite)\s*\(/.test(line) ? [i + 1] : []));
}

describe('self-spawning test files register no tests in their children', () => {
  it('the detector finds a self-spawn and a column-0 describe, and passes a guarded one', () => {
    const bad = "const self = fileURLToPath(import.meta.url);\nif (process.argv.includes('--x')) { go(); }\nfunction run() { return spawnSync(process.execPath, [self, '--x'], { timeout: 60_000 }); }\ndescribe('d', () => {});\n";
    const good = bad.replace("\ndescribe('d'", "\nif (!process.argv.includes('--x')) describe('d'");
    const fixture = "const child = path.join(dir, 'fixtures', 'c.mjs');\nspawnSync(process.execPath, [child]);\ndescribe('d', () => {});\n";
    assert.equal(spawnsItself(bad), true);
    assert.deepEqual(unguardedRegistrations(bad), [4]);
    assert.deepEqual(unguardedRegistrations(good), []);
    assert.equal(spawnsItself(fixture), false, 'a child fixture of its own is not a self-spawn');
    assert.equal(spawnsItself('spawnSync(process.execPath, [fileURLToPath(import.meta.url)], { timeout: 60_000 });'), true,
      'the URL path spawned directly is a self-spawn');
  });

  it('every test file that spawns itself guards each top-level registration', () => {
    // This file holds a self-spawn only as sample text for the detector.
    const files = TREES.flatMap(testFiles).filter((f) => path.basename(f) !== 'test_self_spawn_guard.js');
    assert.ok(files.length > 100, `the walk found the test trees (${files.length} files)`);
    const spawners = files.filter((f) => spawnsItself(fs.readFileSync(path.join(root, f), 'utf8')));
    // (There may be none: the test above shows that the detector finds one.)
    const open = spawners.flatMap((f) => unguardedRegistrations(fs.readFileSync(path.join(root, f), 'utf8')).map((n) => `${f.split(path.sep).join('/')}:${n}`));
    assert.deepEqual(open, [], 'a self-spawning file registers these at the top level, unguarded');
  });
});
