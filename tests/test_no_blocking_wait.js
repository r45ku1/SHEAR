/**
 * No test or test helper waits with a synchronous Atomics.wait loop, and no
 * spawnSync runs without its own explicit bound.
 *
 * A synchronous wait blocks the event loop, so the test runner's own timeout
 * for that file cannot fire. test_admit_consensus ran four hours past its cap
 * that way while it mined. Wait with Atomics.waitAsync (node/tests/mine_worker.mjs)
 * or a timer instead.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

// No file is allowed a synchronous wait (the one that was, a v12 node test, is gone).
const ALLOWED = new Map();

function walk(dir, out) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (ent.name === 'node_modules' || ent.name.startsWith('.')) continue;
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) walk(full, out);
    else if (/\.(m?js)$/.test(ent.name)) out.push(full);
  }
  return out;
}

function testFiles() {
  const files = [];
  for (const dir of ['node/tests', 'pool/tests', 'sheark-miner/tests', 'tests']) {
    const abs = path.join(root, dir);
    if (fs.existsSync(abs)) walk(abs, files);
  }
  for (const name of fs.readdirSync(path.join(root, 'crypto'))) {
    if (name.endsWith('.test.js')) files.push(path.join(root, 'crypto', name));
  }
  return files;
}

describe('tests keep their event loop free', () => {
  it('no test or helper blocks on Atomics.wait', () => {
    const self = path.relative(root, fileURLToPath(import.meta.url)).split(path.sep).join('/');
    const hits = [];
    for (const file of testFiles()) {
      const rel = path.relative(root, file).split(path.sep).join('/');
      if (rel === self || ALLOWED.has(rel)) continue;
      const lines = fs.readFileSync(file, 'utf8').split('\n');
      lines.forEach((line, i) => {
        if (/\bAtomics\.wait\s*\(/.test(line)) hits.push(`${rel}:${i + 1}`);
      });
    }
    assert.deepEqual(hits, [], `synchronous Atomics.wait in tests: ${hits.join(', ')}`);
  });

  it('the allowed file still has the wait it is allowed for', () => {
    for (const rel of ALLOWED.keys()) {
      const src = fs.readFileSync(path.join(root, rel), 'utf8');
      assert.match(src, /\bAtomics\.wait\s*\(/, `${rel} no longer needs its entry`);
    }
  });

  // spawnSync blocks the event loop for as long as its child runs, so the
  // file's own test timeout cannot fire meanwhile. test_burial_offers_v12's
  // jit-full child had no bound and ran for hours inside a full-suite shard.
  // Every spawnSync in a test carries its own explicit bound.
  it('every spawnSync in a test or helper has an explicit timeout of at most 15 minutes', () => {
    const MAX_MS = 900_000;
    const self = path.relative(root, fileURLToPath(import.meta.url)).split(path.sep).join('/');
    const bad = [];
    for (const file of testFiles()) {
      const rel = path.relative(root, file).split(path.sep).join('/');
      if (rel === self) continue;
      const src = fs.readFileSync(file, 'utf8');
      for (const m of src.matchAll(/\bspawnSync\s*\(/g)) {
        const args = callArgs(src, m.index + m[0].length - 1);
        const line = src.slice(0, m.index).split('\n').length;
        const t = /\btimeout\s*:\s*([0-9_]+)\b/.exec(args || '');
        const ms = t ? Number(t[1].replace(/_/g, '')) : NaN;
        if (!(ms > 0 && ms <= MAX_MS)) bad.push(`${rel}:${line} timeout=${t ? t[1] : 'none'}`);
      }
    }
    assert.deepEqual(bad, [], `spawnSync without a bounded timeout: ${bad.join(', ')}`);
  });

  // A helper that gives spawnSync a default bound (`runSync` in the pool's tests) keeps the rule only
  // if no caller takes the bound away: a call of it that names a timeout names a number, at most 15
  // minutes.
  it('a call of a bounded helper that names a timeout names a number of at most 15 minutes', () => {
    const MAX_MS = 900_000;
    const bad = [];
    let helpers = 0;
    for (const file of testFiles()) {
      const rel = path.relative(root, file).split(path.sep).join('/');
      const src = fs.readFileSync(file, 'utf8');
      if (!/\bconst runSync = /.test(src)) continue;
      helpers += 1;
      for (const m of src.matchAll(/\brunSync\s*\(/g)) {
        const args = callArgs(src, m.index + m[0].length - 1) || '';
        const line = src.slice(0, m.index).split('\n').length;
        for (const t of args.matchAll(/\btimeout\s*:\s*([^,}\s]+)/g)) {
          const ms = /^[0-9_]+$/.test(t[1]) ? Number(t[1].replace(/_/g, '')) : NaN;
          if (!(ms > 0 && ms <= MAX_MS)) bad.push(`${rel}:${line} timeout=${t[1]}`);
        }
      }
    }
    assert.ok(helpers >= 5, 'the pool tests have the helper');
    assert.deepEqual(bad, [], `a helper's bound taken away: ${bad.join(', ')}`);
  });

  // mineTemplate hashes on the caller's thread, so the file's own timeout cannot
  // fire while it searches. At a live book's genesis seed (17 bits, about 2^17
  // tries a block) one block takes tens of minutes on the light backend:
  // test_levy_verify mined eleven that way and sat 55 min at one core until the
  // 60 min backstop killed its sweep. In-process mining is for the regtest book,
  // whose sealed bits (at most 8) cost a few hundred tries.
  it('a test that mines blocks in process mines on the regtest book, not a live genesis seed', () => {
    const self = path.relative(root, fileURLToPath(import.meta.url)).split(path.sep).join('/');
    const bad = [];
    for (const file of testFiles()) {
      const rel = path.relative(root, file).split(path.sep).join('/');
      if (rel === self) continue;
      const src = fs.readFileSync(file, 'utf8');
      const calls = [...src.matchAll(/\bmineTemplate\s*\(/g)]
        .filter((m) => !/function\s+$/.test(src.slice(Math.max(0, m.index - 16), m.index)));
      if (!calls.length) continue;
      const regtest = /\bcreateRegtestStore\s*\(|\bregtestBitsOverride\s*\(/.test(src);
      const genesis = /\bGENESIS_BITS_PACKED\b/.test(src);
      if (!regtest || genesis) bad.push(`${rel} regtest=${regtest} genesisBits=${genesis}`);
    }
    assert.deepEqual(bad, [], `in-process mining off the regtest book: ${bad.join(', ')}`);
  });
});

/** The text between a call's parentheses, from the index of its "(". */
function callArgs(src, open) {
  let depth = 0;
  let quote = null;
  for (let i = open; i < src.length; i += 1) {
    const c = src[i];
    if (quote) {
      if (c === quote && src[i - 1] !== '\\') quote = null;
      continue;
    }
    if (c === '\'' || c === '"' || c === '`') { quote = c; continue; }
    if (c === '(') depth += 1;
    else if (c === ')') {
      depth -= 1;
      if (depth === 0) return src.slice(open + 1, i);
    }
  }
  return null;
}
