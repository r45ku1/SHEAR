// The addon's batch threads (crypto/native/shearhash.c): how many there are, set before the
// first batch, and that the digests are the same whatever the count. The count splits a batch
// among the threads and changes nothing of a hash. With no count set, the pool and the node
// keep 4 threads and the same memory figures. Each case is a child process: the threads start
// once in a process.
import { spawnSync } from 'node:child_process';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { HASH_WORKERS_MAX, setHashWorkers, V3_SELFTEST } from './shear_hash.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const addonPath = path.join(path.dirname(fileURLToPath(import.meta.url)), 'native', 'shearhash.node');
const shearUrl = new URL('./shear_hash.js', import.meta.url).href;

function child(body, env = {}) {
  const script = [
    "import { createRequire } from 'node:module';",
    "import { readdirSync } from 'node:fs';",
    "import { readFile } from 'node:fs/promises';",
    `const addon = createRequire(import.meta.url)(${JSON.stringify(addonPath)});`,
    body,
  ].join('\n');
  const r = spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    env: { ...process.env, ...env }, encoding: 'utf8', timeout: 600_000,
  });
  assert.equal(r.status, 0, `${r.stdout}\n${r.stderr}`);
  const lines = r.stdout.trim().split('\n');
  return JSON.parse(lines[lines.length - 1]);
}

const HEADERS_JS = `
const headers = [];
for (let i = 0; i < 4; i += 1) { const h = Buffer.alloc(128); h[0] = 1; h.writeBigUInt64LE(BigInt(i + 1), 112); headers.push(h); }
for (let i = 0; i < 3; i += 1) { const h = Buffer.alloc(128); h[0] = 1; h.writeUInt32LE(i + 1, 4); h.writeBigUInt64LE(BigInt(i), 112); headers.push(h); }
{ const h = Buffer.alloc(128); h[0] = 1; headers.push(h); }
`;

test('the addon takes at most 256 threads, and a count can be set before the first batch', async () => {
  const faults = [];
  if (HASH_WORKERS_MAX !== 256) faults.push(`HASH_WORKERS_MAX is ${HASH_WORKERS_MAX}`);
  if (typeof setHashWorkers !== 'function') faults.push('setHashWorkers is missing, so the count cannot be set before the first batch');
  const c = readFileSync(path.join(root, 'crypto', 'native', 'shearhash.c'), 'utf8');
  if (!c.includes('set_hash_workers_fn')) faults.push('shearhash.c has no set_hash_workers_fn');
  const def = readFileSync(path.join(root, 'crypto', 'native', 'win_node_import.def'), 'utf8');
  if (!def.includes('napi_throw_type_error')) faults.push('the Windows import list has no napi_throw_type_error');
  if (!def.includes('napi_throw_range_error')) faults.push('the Windows import list has no napi_throw_range_error');
  assert.deepEqual(faults, []);
});

test('with no count set the pool has four threads and the same memory figures', () => {
  const r = child(`
const h = Buffer.alloc(128); h[0] = 1;
const before = addon.hashWorkers;
const out = await addon.hashBatch(Array.from({ length: 8 }, () => h));
const now = addon.hashBatchNow(Array.from({ length: 4 }, () => h));
console.log(JSON.stringify({
  workers: before, after: addon.hashWorkers, live: addon.poolLive(), used: out.workers, usedNow: now.workers,
  memory: addon.hashWorkers * addon.hashWorkerBytes,
}));
`);
  assert.equal(r.workers, 4);
  assert.equal(r.after, 4);
  assert.equal(r.live, 4);
  assert.equal(r.used, 4);
  assert.equal(r.usedNow, 4);
  assert.ok(r.memory > 0);
});

test('the pool and the node never set a count, so they stay on the library default', () => {
  const skip = new Set(['node_modules', '.git', 'target', 'build', 'coverage']);
  const hits = [];
  const walk = (dir) => {
    let entries = [];
    try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      if (skip.has(e.name)) continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (/\.(?:js|mjs|cjs)$/.test(e.name) && !/\.test\.(?:js|mjs|cjs)$/.test(e.name)) {
        const rel = path.relative(root, p).split(path.sep).join('/');
        if (rel === 'crypto/shear_hash.js' || rel.startsWith('sheark-miner/')) continue;
        const text = readFileSync(p, 'utf8');
        if (text.includes('setHashWorkers')) hits.push(rel);
      }
    }
  };
  for (const dir of ['pool', 'node', 'sentinel', 'crypto']) walk(path.join(root, dir));
  assert.deepEqual(hits, []);
  const js = child(`
const mod = await import(${JSON.stringify(shearUrl)});
if (mod.hashBatchWorkers() !== 4) throw new Error('workers ' + mod.hashBatchWorkers());
const one = mod.hashWorkerBytes();
if (!(one > 0)) throw new Error('no worker bytes');
if (mod.hashBatchNowBytes() !== 4 * one) throw new Error('memory ' + mod.hashBatchNowBytes());
if (mod.hashBatchBytesFor(64) !== mod.hashBatchNowBytes()) throw new Error('bytes for 64');
if (mod.hashBatchBytesFor(1) * 4 !== mod.hashBatchBytesFor(4)) throw new Error('bytes for 1');
console.log(JSON.stringify({ workers: mod.hashBatchWorkers(), memory: mod.hashBatchNowBytes(), one }));
`);
  assert.equal(js.workers, 4);
  assert.equal(js.memory, 4 * js.one);
});

test('a count set before the first batch is the count the pool starts with; after it, none is taken', () => {
  for (const n of [1, 2, 4]) {
    const r = child(`
const pool = Number(process.env.UV_THREADPOOL_SIZE) || 4;
await Promise.all(Array.from({ length: pool }, () => readFile('/proc/self/stat')));
const beforeTasks = readdirSync('/proc/self/task');
const set = addon.setHashWorkers(${n});
const before = addon.hashWorkers;
const h = Buffer.alloc(128); h[0] = 1;
const out = await addon.hashBatch(Array.from({ length: 8 }, () => h));
const afterTasks = readdirSync('/proc/self/task');
const added = afterTasks.filter((t) => !beforeTasks.includes(t));
const again = addon.setHashWorkers(${n === 1 ? 2 : 1});
console.log(JSON.stringify({ set, before, live: addon.poolLive(), used: out.workers, again, after: addon.hashWorkers, added: added.length }));
`);
    assert.equal(r.set, true, `count ${n}`);
    assert.equal(r.before, n, `count ${n}`);
    assert.equal(r.live, n, `count ${n}`);
    assert.equal(r.used, Math.min(8, n), `count ${n}`);
    assert.equal(r.again, false, `count ${n}`);
    assert.equal(r.after, n, `count ${n}`);
    if (process.platform === 'linux') assert.equal(r.added, n, `the system shows ${n} new threads, saw ${r.added}`);
  }
});

test('above four threads the extra threads start, and a batch is not cut off at four', () => {
  for (const n of [8, 16]) {
    const r = child(`
const headers = [];
for (let i = 0; i < 7; i += 1) { const h = Buffer.alloc(128); h[0] = 1; h.writeBigUInt64LE(BigInt(i + 1), 112); headers.push(h); }
{ const h = Buffer.alloc(128); h[0] = 1; headers.push(h); }
const one = headers.map((h) => Buffer.from(addon.hash(h)).toString('hex'));
const set = addon.setHashWorkers(${n});
const out = await addon.hashBatch(headers);
console.log(JSON.stringify({ set, workers: addon.hashWorkers, live: addon.poolLive(), used: out.workers,
  batch: out.digests.map((d) => Buffer.from(d).toString('hex')), one }));
`);
    assert.equal(r.set, true, `count ${n}`);
    assert.equal(r.workers, n, `count ${n}`);
    assert.equal(r.live, n, `count ${n}`);
    assert.equal(r.used, 8, `count ${n}`);
    assert.deepEqual(r.batch, r.one, `hashBatch on ${n} threads`);
    assert.equal(r.batch[r.batch.length - 1], V3_SELFTEST, `count ${n}`);
  }
});

test('64 threads start, and the published ShearHash-v3 vector is unchanged', () => {
  const r = child(`${HEADERS_JS}
const one = headers.map((h) => Buffer.from(addon.hash(h)).toString('hex'));
const set = addon.setHashWorkers(64);
const pool = Number(process.env.UV_THREADPOOL_SIZE) || 4;
await Promise.all(Array.from({ length: pool }, () => readFile('/proc/self/stat')));
const before = readdirSync('/proc/self/task');
const out = await addon.hashBatch(headers);
const added = readdirSync('/proc/self/task').filter((t) => !before.includes(t));
console.log(JSON.stringify({ set, workers: addon.hashWorkers, live: addon.poolLive(), used: out.workers, added: added.length,
  batch: out.digests.map((d) => Buffer.from(d).toString('hex')), one }));
`);
  assert.equal(r.set, true);
  assert.equal(r.workers, 64);
  assert.equal(r.live, 64);
  assert.equal(r.used, 8);
  if (process.platform === 'linux') assert.equal(r.added, 64);
  assert.deepEqual(r.batch, r.one);
  assert.equal(r.batch[r.batch.length - 1], V3_SELFTEST);
});

test('attack: a count that is not a whole number from 1 to 256 is refused, and the count stays', () => {
  const r = child(`
const refused = [];
for (const v of [0, -1, 257, 1.5, NaN, Infinity, '2', null, undefined]) {
  try { addon.setHashWorkers(v); refused.push('taken:' + String(v)); }
  catch (e) { refused.push(e instanceof RangeError || e instanceof TypeError ? 'refused' : 'other:' + e.message); }
}
console.log(JSON.stringify({ refused, workers: addon.hashWorkers, ok: addon.setHashWorkers(2), last: addon.hashWorkers }));
`);
  assert.deepEqual(r.refused, Array(9).fill('refused'));
  assert.equal(r.workers, 4);
  assert.equal(r.ok, true);
  assert.equal(r.last, 2);
});

test('every count gives the same digests, including the published ShearHash-v3 vector', { timeout: 1_800_000 }, () => {
  const one = child(`${HEADERS_JS}
console.log(JSON.stringify(headers.map((h) => Buffer.from(addon.hash(h)).toString('hex'))));
`);
  assert.equal(one.length, 8);
  assert.equal(one[7], V3_SELFTEST);
  assert.equal(new Set(one).size, 8);
  for (const n of [1, 2, 4, 8, 16, 64]) {
    const batched = child(`${HEADERS_JS}
if (!addon.setHashWorkers(${n})) throw new Error('not set');
const out = await addon.hashBatch(headers);
const now = addon.hashBatchNow(headers);
console.log(JSON.stringify({ live: addon.poolLive(), batch: out.digests.map((d) => Buffer.from(d).toString('hex')), now: now.digests.map((d) => Buffer.from(d).toString('hex')) }));
`);
    assert.equal(batched.live, n, `count ${n}`);
    assert.deepEqual(batched.batch, one, `hashBatch on ${n} threads`);
    assert.deepEqual(batched.now, one, `hashBatchNow on ${n} threads`);
  }
});

test('a thread the pool cannot start refuses the batch and leaves no thread running', () => {
  const r = child(`
const set = addon.setHashWorkers(8);
const h = Buffer.alloc(128); h[0] = 1;
let why = 'hashed';
try { await addon.hashBatch(Array.from({ length: 8 }, () => h)); } catch (e) { why = e.message; }
console.log(JSON.stringify({ set, why, live: addon.poolLive() }));
`, { SHEAR_HASH_POOL_FAIL_CREATE: '6' });
  assert.deepEqual(r, { set: true, why: 'worker pool failed to start', live: 0 });
});

test('a count above 64, and the top count, are taken before any batch', () => {
  const r = child(`
let over = 'taken';
try { addon.setHashWorkers(257); } catch (e) { over = e instanceof RangeError ? 'refused' : 'other'; }
const mid = addon.setHashWorkers(96);
const top = addon.setHashWorkers(256);
console.log(JSON.stringify({ over, mid, top, workers: addon.hashWorkers }));
`);
  assert.deepEqual(r, { over: 'refused', mid: true, top: true, workers: 256 });
});

test('the Windows import library names the N-API calls setHashWorkers makes', () => {
  const c = readFileSync(path.join(root, 'crypto', 'native', 'shearhash.c'), 'utf8');
  const def = readFileSync(path.join(root, 'crypto', 'native', 'win_node_import.def'), 'utf8');
  const code = c.replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/\/\/[^\n]*/g, ' ');
  const start = code.indexOf('set_hash_workers_fn');
  assert.ok(start > 0);
  const fn = code.slice(start, code.indexOf('hash_workers_get'));
  const calls = [...fn.matchAll(/\b(napi_[a-z0-9_]+)\s*\(/g)].map((m) => m[1]);
  assert.ok(calls.includes('napi_throw_type_error'));
  assert.ok(calls.includes('napi_throw_range_error'));
  const listed = new Set(def.split(/\r?\n/).map((l) => l.trim()).filter(Boolean));
  const missing = [...new Set(calls)].filter((name) => !listed.has(name));
  assert.deepEqual(missing, []);
  assert.ok(statSync(path.join(root, 'crypto', 'native', 'win_node_import.def')).isFile());
});
