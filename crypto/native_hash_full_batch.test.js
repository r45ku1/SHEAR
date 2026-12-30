// A jit-full batch must hash through the shared dataset. A batch that keeps a private
// light cache is several times slower than shearHash of the same headers: about nine
// times on one thread, and still slower when four light threads race one full thread
// (measured 218 Rho/s against 569). One batch thread has to finish the same headers in
// at most 1.5 times the shearHash time. Warm-up is not counted. The light backend stays
// on its private cache, and with no count set the library stays at four threads.
import { spawnSync } from 'node:child_process';
import test from 'node:test';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';

const shearUrl = new URL('./shear_hash.js', import.meta.url).href;

function child(body) {
  const script = [
    `const mod = await import(${JSON.stringify(shearUrl)});`,
    body,
  ].join('\n');
  return spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    encoding: 'utf8', timeout: 180_000,
  });
}

test('a jit-full batch keeps up with shearHash on one thread', () => {
  const r = child(`
const name = mod.setHashBackend('jit-full');
if (mod.hashBackendName() !== 'jit-full') throw new Error('backend ' + mod.hashBackendName() + ' asked ' + name);
if (typeof mod.setHashWorkers === 'function' && mod.setHashWorkers(1) !== true) throw new Error('one thread was not taken');
const v3 = Buffer.alloc(mod.HEADER_LEN);
v3[0] = 1;
const v3one = Buffer.from(mod.shearHash(v3)).toString('hex');
const v3batch = mod.shearHashBatchNow([v3]).map((d) => d.toString('hex'));
if (v3one !== mod.V3_SELFTEST) throw new Error('vector ' + v3one);
if (v3batch[0] !== v3one) throw new Error('batch vector ' + v3batch[0]);
const headers = [];
for (let i = 1; i <= 128; i += 1) {
  const h = Buffer.alloc(mod.HEADER_LEN);
  h[0] = 1;
  h.writeBigUInt64LE(BigInt(i), 112);
  headers.push(h);
}
const t0 = performance.now();
const one = headers.map((h) => Buffer.from(mod.shearHash(h)).toString('hex'));
const singleMs = performance.now() - t0;
const t1 = performance.now();
const batch = mod.shearHashBatchNow(headers).map((d) => d.toString('hex'));
const batchMs = performance.now() - t1;
if (batch.join(',') !== one.join(',')) throw new Error('digest mismatch');
if (!(batchMs <= singleMs * 1.5)) {
  throw new Error('batchMs ' + batchMs.toFixed(1) + ' singleMs ' + singleMs.toFixed(1) + ' workers ' + mod.hashBatchWorkers());
}
const changed = Buffer.from(headers[0]);
changed[4] = 9;
const changedOne = Buffer.from(mod.shearHash(changed)).toString('hex');
const changedBatch = mod.shearHashBatchNow([changed]).map((d) => d.toString('hex'));
if (changedBatch[0] !== changedOne) throw new Error('rekey digest ' + changedBatch[0]);
console.log(JSON.stringify({ backend: mod.hashBackendName(), workers: mod.hashBatchWorkers(), singleMs, batchMs }));
`);
  assert.equal(r.status, 0, `${r.stdout}\n${r.stderr}`);
  const lines = r.stdout.trim().split('\n');
  console.log(lines[lines.length - 1]);
});

test('a jit batch still matches shearHash, and an unset count stays four', () => {
  const r = child(`
const name = mod.setHashBackend('jit');
if (mod.hashBackendName() !== 'jit') throw new Error('backend ' + mod.hashBackendName() + ' asked ' + name);
if (mod.hashBatchWorkers() !== 4) throw new Error('workers ' + mod.hashBatchWorkers());
const headers = [];
for (let i = 0; i < 4; i += 1) {
  const h = Buffer.alloc(mod.HEADER_LEN);
  h[0] = 1;
  h.writeBigUInt64LE(BigInt(i + 1), 112);
  headers.push(h);
}
const one = headers.map((h) => Buffer.from(mod.shearHash(h)).toString('hex'));
const batch = mod.shearHashBatchNow(headers).map((d) => d.toString('hex'));
if (batch.join(',') !== one.join(',')) throw new Error('digest mismatch');
if (mod.hashBatchNowBytes() !== 4 * mod.hashWorkerBytes()) throw new Error('memory ' + mod.hashBatchNowBytes());
console.log(JSON.stringify({ backend: mod.hashBackendName(), workers: mod.hashBatchWorkers() }));
`);
  assert.equal(r.status, 0, `${r.stdout}\n${r.stderr}`);
  const lines = r.stdout.trim().split('\n');
  console.log(lines[lines.length - 1]);
});
