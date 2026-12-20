import { createRequire } from 'node:module';
import { spawnSync } from 'node:child_process';
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { V3_SELFTEST, setHashBackend } from './shear_hash.js';

// Loads the shipped addon. Digests are compared to a live single-thread
// addon.hash of the same header. The published v3 selftest is the one
// fixed vector; random and bench headers have no stored oracle.
//
// hashBatch returns a Promise. One bad item rejects the whole batch and
// yields no digests. Callers chunk at 256 and read digests from the
// resolved value. Parent of this line is 0f9b30d9.
const require = createRequire(import.meta.url);
const addonPath = path.join(path.dirname(fileURLToPath(import.meta.url)), 'native', 'shearhash.node');
const addon = require(addonPath);

// R40: the selftest digest is the FIPS 180-4 one, read from the single pin in
// shear_hash.js (e9e9dee1...), not a second literal that can go stale.
const HEADER_LEN = 128;
const BATCH_MAX = 256;
const BENCH_N = 4096;

function selftestHeader() {
  const h = Buffer.alloc(HEADER_LEN);
  h[0] = 1;
  return h;
}

function withNonce(header, nonce) {
  const h = Buffer.from(header);
  h.writeBigUInt64LE(BigInt(nonce), 112);
  return h;
}

function xorshift32(seed) {
  let s = seed >>> 0;
  return () => {
    s ^= s << 13;
    s >>>= 0;
    s ^= s >>> 17;
    s ^= s << 5;
    s >>>= 0;
    return s;
  };
}

function randomHeader(next) {
  const h = Buffer.alloc(HEADER_LEN);
  for (let i = 0; i < HEADER_LEN; i += 1) h[i] = next() & 0xff;
  return h;
}

function mixedKeyHeader(i) {
  const h = Buffer.alloc(HEADER_LEN);
  h[0] = 1;
  h.writeUInt32LE((i + 1) >>> 0, 4);
  return h;
}

function spansOverlap(spans) {
  for (let i = 0; i < spans.length; i += 1) {
    const a0 = BigInt(spans[i].startNs);
    const a1 = BigInt(spans[i].endNs);
    assert.ok(a1 > a0, `span ${i} did not cover a hash`);
    for (let j = i + 1; j < spans.length; j += 1) {
      const b0 = BigInt(spans[j].startNs);
      const b1 = BigInt(spans[j].endNs);
      if (a0 < b1 && b0 < a1) return true;
    }
  }
  return false;
}

function assertPromise(value, label) {
  assert.equal(value instanceof Promise, true, `${label}: hashBatch must return a Promise`);
  return value;
}

async function compareBatch(label, headers) {
  const live = headers.map((h) => Buffer.from(addon.hash(h)));
  const batched = await assertPromise(addon.hashBatch(headers), label);
  assert.ok(batched && Array.isArray(batched.digests), `${label}: hashBatch returned no digests`);
  assert.equal(batched.digests.length, headers.length, `${label}: digest count`);
  assert.ok(Array.isArray(batched.spans), `${label}: spans`);
  assert.equal(batched.spans.length, headers.length, `${label}: span count`);
  let mismatches = 0;
  for (let i = 0; i < headers.length; i += 1) {
    const got = Buffer.from(batched.digests[i]);
    assert.equal(got.length, 32, `${label} ${i}: digest length`);
    if (!got.equals(live[i])) mismatches += 1;
    console.log(`digest ${label} ${i} ${got.toString('hex')}`);
  }
  console.log(`identity ${label} mismatches=${mismatches}`);
  assert.equal(mismatches, 0, `${label}: threaded digest differs from single-thread hash`);
  return batched;
}

function fixedHeaders() {
  const base = selftestHeader();
  const otherKey = selftestHeader();
  otherKey[68] = 0x5a;
  const otherPrev = selftestHeader();
  otherPrev[4] = 0x11;
  return [
    base,
    withNonce(base, 1n),
    withNonce(base, 2n),
    withNonce(base, 7n),
    otherKey,
    otherPrev,
  ];
}

function sameKeyHeaders() {
  const base = selftestHeader();
  const same = [];
  for (let n = 0; n < 8; n += 1) same.push(withNonce(base, 1000n + BigInt(n)));
  return same;
}

function randomHeaders() {
  const next = xorshift32(0x7ccf14eb);
  return [0, 1, 2].map(() => randomHeader(next));
}

function runChild(extraEnv, script) {
  return spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    env: { ...process.env, ...extraEnv },
    encoding: 'utf8',
    timeout: 120_000,
  });
}

describe('native hash threading', { concurrency: 1 }, () => {
  it('qpcToNs divides without a wrapping multiply', () => {
    assert.equal(typeof addon.qpcToNs, 'function', 'qpcToNs is missing on the addon');
    const qpc = (counter, freq) => BigInt(addon.qpcToNs(counter.toString(), freq.toString()));
    assert.equal(qpc(0n, 1000n), 0n);
    assert.equal(qpc(10n, 0n), 0n);
    const freq = 10000000n;
    assert.equal(qpc(freq, freq), 1000000000n);
    // counter * 1e9 does not fit in uint64; the quotient does.
    const counter = 18446744074n;
    const wideFreq = 1000n;
    assert.equal(qpc(counter, wideFreq), (counter * 1000000000n) / wideFreq);
  });

  it('rejects an empty batch, a non-buffer, a short buffer, and 257 items', async () => {
    const empty = assertPromise(addon.hashBatch([]), 'empty');
    await assert.rejects(empty, /empty/);

    const badType = assertPromise(addon.hashBatch(['not-a-buffer']), 'non-buffer');
    await assert.rejects(badType, /128/);

    const short = assertPromise(addon.hashBatch([Buffer.alloc(HEADER_LEN - 1)]), 'short');
    await assert.rejects(short, /128/);

    const long = assertPromise(addon.hashBatch([Buffer.alloc(HEADER_LEN + 1)]), 'long');
    await assert.rejects(long, /128/);

    const tooMany = Array.from({ length: BATCH_MAX + 1 }, () => Buffer.alloc(HEADER_LEN));
    const over = assertPromise(addon.hashBatch(tooMany), 'over-cap');
    await assert.rejects(over, /256/);
  });

  it('one bad item rejects the whole batch and a failed pool start joins its workers', () => {
    const failScript = [
      "import { createRequire } from 'node:module';",
      `const addon = createRequire(import.meta.url)(${JSON.stringify(addonPath)});`,
      'const h = Buffer.alloc(128); h[0] = 1;',
      'const p = addon.hashBatch([h, Buffer.from(h)]);',
      "if (!(p instanceof Promise)) { console.log('not-promise'); process.exit(2); }",
      'p.then((v) => {',
      "  const n = v && Array.isArray(v.digests) ? v.digests.length : -1;",
      "  console.log('resolved ' + n);",
      '  process.exit(3);',
      '}, (e) => {',
      "  console.log('rejected ' + (e && e.message ? e.message : e));",
      '  process.exit(0);',
      '});',
    ].join('\n');
    const failed = runChild({ SHEAR_HASH_BATCH_FAIL_AT: '1' }, failScript);
    assert.equal(failed.status, 0, failed.stdout + failed.stderr);
    assert.match(failed.stdout, /rejected/);
    assert.doesNotMatch(failed.stdout, /resolved/);
    assert.match(failed.stdout, /no digest/);

    const poolScript = [
      "import { createRequire } from 'node:module';",
      `const addon = createRequire(import.meta.url)(${JSON.stringify(addonPath)});`,
      'const h = Buffer.alloc(128); h[0] = 1;',
      'const p = addon.hashBatch([h]);',
      "if (!(p instanceof Promise)) { console.log('not-promise'); process.exit(2); }",
      'p.then(() => { console.log(\'resolved\'); process.exit(3); }, async (e) => {',
      "  console.log('rejected ' + (e && e.message ? e.message : e));",
      "  console.log('live ' + addon.poolLive());",
      '  process.exit(0);',
      '});',
    ].join('\n');
    const pooled = runChild({ SHEAR_HASH_POOL_FAIL_CREATE: '2' }, poolScript);
    assert.equal(pooled.status, 0, pooled.stdout + pooled.stderr);
    assert.match(pooled.stdout, /rejected/);
    assert.match(pooled.stdout, /worker pool failed to start/);
    assert.match(pooled.stdout, /live 0/);
  });

  it('the event loop ticks while hashBatch is in flight', { timeout: 180_000 }, async () => {
    const headers = [];
    for (let i = 0; i < 8; i += 1) headers.push(mixedKeyHeader(i + 50));
    let ticks = 0;
    let during = 0;
    let settled = false;
    const pending = assertPromise(addon.hashBatch(headers), 'tick');
    const timer = setInterval(() => { ticks += 1; }, 10);
    pending.then(() => { settled = true; }, () => { settled = true; });
    const started = Date.now();
    while (!settled && Date.now() - started < 120_000) {
      if (ticks > 0) during = ticks;
      await new Promise((resolve) => { setTimeout(resolve, 5); });
    }
    clearInterval(timer);
    const batched = await pending;
    assert.equal(settled, true);
    assert.ok(during > 0, 'event loop did not tick while hashBatch was in flight');
    assert.equal(batched.digests.length, headers.length);
    console.log(`event_loop_ticks=${during}`);
  });

  it('interpreter digests match addon.hash, including the v3 selftest and a same-key batch', { timeout: 600_000 }, async () => {
    assert.equal(typeof addon.hash, 'function', 'shipped addon has no hash');
    assert.equal(addon.backend(), 'interpreter');
    const fixed = fixedHeaders();
    const same = sameKeyHeaders();
    const sameKey = Buffer.from(addon.key(same[0]));
    for (const h of same) {
      assert.deepEqual(Buffer.from(addon.key(h)), sameKey, 'same-key batch changed the key');
    }
    assert.notDeepEqual(Buffer.from(addon.key(fixed[4])), sameKey);
    assert.notDeepEqual(Buffer.from(addon.key(fixed[5])), sameKey);

    const fixedBatch = await compareBatch('fixed', fixed);
    assert.equal(Buffer.from(fixedBatch.digests[0]).toString('hex'), V3_SELFTEST);
    assert.equal(Buffer.from(addon.hash(selftestHeader())).toString('hex'), V3_SELFTEST);
    console.log(`digest selftest ${V3_SELFTEST}`);

    const sameBatch = await compareBatch('same', same);
    assert.ok(Array.isArray(sameBatch.workerIds), 'same-key batch reported no worker ids');
    const ids = new Set(sameBatch.workerIds.map(String));
    assert.equal(ids.size, sameBatch.workerIds.length, 'worker ids were not distinct');
    assert.equal(sameBatch.workers, ids.size, 'workers did not match distinct thread ids');
    assert.ok(sameBatch.workers > 1, 'same-key batch stayed on one worker thread');
    assert.ok(spansOverlap(sameBatch.spans), 'same-key hashes did not overlap across worker threads');
    assert.ok(Number(sameBatch.memoryPerWorker) >= 128 * 1024 * 1024, 'memory per worker is below one cache');
    for (const id of ids) console.log(`worker ${id}`);
    console.log(`workers ${sameBatch.workers}`);
    console.log(`memory_per_worker_bytes=${sameBatch.memoryPerWorker}`);

    await compareBatch('random', randomHeaders());
  });

  it('light JIT digests match addon.hash and are not jit-full', { timeout: 600_000 }, async () => {
    const before = addon.backend();
    try {
      const selected = setHashBackend('jit');
      assert.notEqual(selected, 'jit-full');
      assert.ok(selected === 'jit' || selected === 'interpreter', selected);
      const headers = [selftestHeader(), withNonce(selftestHeader(), 3n), mixedKeyHeader(9)];
      const batched = await compareBatch('jit', headers);
      assert.equal(Buffer.from(batched.digests[0]).toString('hex'), V3_SELFTEST);
      assert.equal(Buffer.from(addon.hash(selftestHeader())).toString('hex'), V3_SELFTEST);
    } finally {
      setHashBackend('interpreter');
      assert.equal(addon.backend(), 'interpreter');
      assert.notEqual(before, 'jit-full');
    }
  });

  it('bench N=4096 same-key and mixed-key consecutive headers', { timeout: 7_200_000 }, async () => {
    const probe = addon.hashBatch([selftestHeader()]);
    assert.equal(probe instanceof Promise, true, 'bench probe: hashBatch must return a Promise');
    await probe;
    assert.equal(addon.backend(), 'interpreter');
    const cold = selftestHeader();
    cold[68] = 0x42;
    const same = Array.from({ length: BENCH_N }, (_, i) => withNonce(cold, BigInt(i)));
    const sameKey = Buffer.from(addon.key(same[0]));
    assert.deepEqual(Buffer.from(addon.key(same[BENCH_N - 1])), sameKey);
    const mixed = Array.from({ length: BENCH_N }, (_, i) => mixedKeyHeader(i));
    assert.notDeepEqual(Buffer.from(addon.key(mixed[0])), Buffer.from(addon.key(mixed[1])));

    // hashBatch rejects more than 256 headers. The timed batch path is what a
    // caller does: chunks of 256, digests read from each resolved value.
    async function bench(label, headers) {
      const live = [];
      const t0 = process.hrtime.bigint();
      for (const h of headers) live.push(Buffer.from(addon.hash(h)));
      const t1 = process.hrtime.bigint();
      const digests = new Array(headers.length);
      let memoryPerWorker;
      for (let off = 0; off < headers.length; off += BATCH_MAX) {
        const part = headers.slice(off, off + BATCH_MAX);
        const batched = await assertPromise(addon.hashBatch(part), `${label} chunk ${off}`);
        assert.equal(batched.digests.length, part.length, `${label}: chunk digest count`);
        for (let i = 0; i < part.length; i += 1) digests[off + i] = batched.digests[i];
        memoryPerWorker = batched.memoryPerWorker;
      }
      const t2 = process.hrtime.bigint();
      let mismatches = 0;
      for (let i = 0; i < headers.length; i += 1) {
        if (!Buffer.from(digests[i]).equals(live[i])) mismatches += 1;
      }
      const singleS = Number(t1 - t0) / 1e9;
      const batchS = Number(t2 - t1) / 1e9;
      const singleHs = headers.length / singleS;
      const batchHs = headers.length / batchS;
      const speedup = batchHs / singleHs;
      console.log(`identity ${label} mismatches=${mismatches}`);
      console.log(`bench ${label} N=${headers.length} single_hs=${singleHs.toFixed(3)} batch_hs=${batchHs.toFixed(3)} speedup=${speedup.toFixed(3)}`);
      console.log(`memory_per_worker_bytes=${memoryPerWorker}`);
      assert.equal(mismatches, 0, `${label}: bench identity`);
      assert.ok(speedup > 1, `${label}: batch was not faster than single-thread`);
      return { singleHs, batchHs, speedup, mismatches, memoryPerWorker: Number(memoryPerWorker) };
    }

    await bench('same-key', same);
    await bench('mixed-key', mixed);
  });
});
