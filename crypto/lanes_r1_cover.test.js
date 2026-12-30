// Lanes round 1, D2. Uncommitted. Nonce coverage of the range search, light and fast.
// One process, one thread count: LANES_THREADS is 1, 3 or 8.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeHeader, QHEADER_VERSION } from './qr/block.js';
import { setHashBackend, shearHashBatch } from './shear_hash.js';

const threads = Number(process.env.LANES_THREADS);
const addonPath = path.join(path.dirname(fileURLToPath(import.meta.url)), 'native', 'shearhash.node');
const addon = createRequire(import.meta.url)(addonPath);
const SPACE = 1n << 256n;
const MAX_U64 = (1n << 64n) - 1n;
const SPAN = 512;

function nonceAt(start, index) {
  const lowMask = (1n << 56n) - 1n;
  const high = start & ~lowMask;
  return high | (((start & lowMask) + index) & lowMask);
}

function headerFor(nonce, salt) {
  return encodeHeader({
    version: QHEADER_VERSION,
    prev: salt,
    bodyRoot: salt,
    timeMs: 1n,
    bits: 1,
    nonce,
  });
}

function withNonce(header, nonce) {
  const copy = Buffer.from(header);
  copy.writeBigUInt64LE(nonce, 112);
  return copy;
}

function asInt(buf) {
  return BigInt(`0x${Buffer.from(buf).toString('hex')}`);
}

async function hashSpan(base, start) {
  const headers = [];
  for (let i = 0; i < SPAN; i += 1) headers.push(withNonce(base, nonceAt(start, BigInt(i))));
  const digests = [];
  for (let i = 0; i < headers.length; i += 256) {
    const part = await shearHashBatch(headers.slice(i, i + 256));
    for (const d of part) digests.push(asInt(d));
  }
  return digests;
}

function windowAt(digests, place) {
  for (let from = 0; from + 64 <= digests.length; from += 1) {
    const slice = digests.slice(from, from + 64);
    let best = 0;
    for (let i = 1; i < slice.length; i += 1) if (slice[i] < slice[best]) best = i;
    if (best !== place) continue;
    let work = (SPACE - 1n) / slice[best];
    if (work < 1n || work > MAX_U64) continue;
    let hits = 0;
    for (const h of slice) if (h * work < SPACE) hits += 1;
    if (hits === 1) return { from, work };
  }
  return null;
}

async function searchAt(base, start, from, count, work) {
  const header = withNonce(base, nonceAt(start, BigInt(from)));
  const mark = new Uint8Array(new SharedArrayBuffer(4));
  const found = await addon.hashSearch(header, work.toString(16), count, mark);
  return found;
}

test(`D2 the search covers every nonce at ${threads} threads`, { timeout: 180_000 }, async () => {
  assert.ok(threads === 1 || threads === 3 || threads === 8, `LANES_THREADS ${threads}`);
  assert.equal(addon.setHashWorkers(threads), true);
  const failures = [];
  for (const mode of ['jit', 'jit-full']) {
    const backend = setHashBackend(mode);
    if (backend !== mode) {
      failures.push(`${mode} backend ${backend}`);
      continue;
    }
    const start = (5n << 56n) | 20n;
    let placed = null;
    let salt = null;
    let base = null;
    for (let n = 0; n < 6 && placed == null; n += 1) {
      salt = randomBytes(48);
      base = headerFor(nonceAt(start, 0n), salt);
      const digests = await hashSpan(base, start);
      const found = {};
      for (const place of [0, 31, 63]) found[place] = windowAt(digests, place);
      if (found[0] && found[31] && found[63]) placed = { digests, found };
    }
    if (placed == null) {
      failures.push(`${mode} no window`);
      continue;
    }
    for (const place of [0, 31, 63]) {
      const pick = placed.found[place];
      const found = await searchAt(base, start, pick.from, 64, pick.work);
      const want = nonceAt(start, BigInt(pick.from + place));
      const got = found.nonce == null ? null : BigInt(found.nonce);
      if (got !== want) failures.push(`${mode} place ${place} got ${got} want ${want}`);
    }
    const none = await searchAt(base, start, 0, 64, MAX_U64);
    if (none.nonce != null || none.hashes !== 64) failures.push(`${mode} none nonce ${none.nonce} hashes ${none.hashes}`);
    const salt2 = randomBytes(48);
    const base2 = headerFor(nonceAt(start, 0n), salt2);
    const digests2 = await hashSpan(base2, start);
    const again = windowAt(digests2, 31);
    if (again == null) failures.push(`${mode} key change no window`);
    else {
      const found = await searchAt(base2, start, again.from, 64, again.work);
      const want = nonceAt(start, BigInt(again.from + 31));
      const got = found.nonce == null ? null : BigInt(found.nonce);
      if (got !== want) failures.push(`${mode} key change got ${got} want ${want}`);
    }
  }
  assert.deepEqual(failures, []);
});
