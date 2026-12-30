// Lanes round 1, C2. Uncommitted. A hit on a later thread must stay in the published nonce span.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeHeader, QHEADER_VERSION } from './qr/block.js';
import { setHashBackend, shearHashBatch } from './shear_hash.js';

const addonPath = path.join(path.dirname(fileURLToPath(import.meta.url)), 'native', 'shearhash.node');
const addon = createRequire(import.meta.url)(addonPath);
const SPACE = 1n << 256n;
const THREADS = 4;
const INDEX = 1n << 50n;
const COUNT = Number(INDEX * BigInt(THREADS));
const BOUND = (1n << 48n) + (1n << 41n);
const TIGHT = 10_000n;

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

function asInt(buf) {
  return BigInt(`0x${Buffer.from(buf).toString('hex')}`);
}

test('C2 a found nonce does not tell the thread that found it', { timeout: 300_000 }, async () => {
  assert.equal(addon.setHashWorkers(THREADS), true);
  const backend = setHashBackend('jit-full');
  assert.equal(backend, 'jit-full', backend);
  const salt = randomBytes(48);
  const base = (3n << 56n) | BigInt(randomBytes(6).readUIntBE(0, 6));
  let picked = null;
  // A qualifying hash is 1 in 10_000. 64 rounds often find none; 800 rounds do.
  for (let n = 0; n < 800 && picked == null; n += 1) {
    const headers = [];
    const starts = [];
    for (let i = 0; i < 256; i += 1) {
      const start = base + BigInt(n * 256 + i);
      starts.push(start);
      headers.push(headerFor(nonceAt(start, INDEX), salt));
    }
    const digests = await shearHashBatch(headers);
    for (let i = 0; i < digests.length; i += 1) {
      const hash = asInt(digests[i]);
      if (hash * TIGHT < SPACE) {
        picked = { start: starts[i], hash };
        break;
      }
    }
  }
  assert.ok(picked, 'no nonce small enough to be the only hit');
  const work = (SPACE - 1n) / picked.hash;
  const header = headerFor(nonceAt(picked.start, 0n), salt);
  const mark = new Uint8Array(new SharedArrayBuffer(4));
  const found = await addon.hashSearch(header, work.toString(16), COUNT, mark);
  assert.notEqual(found.nonce, null);
  const nonce = BigInt(found.nonce);
  const low = nonce & ((1n << 56n) - 1n);
  console.log(`C2 low ${low} bound ${BOUND} nonce ${nonce}`);
  assert.ok(low < BOUND, `low ${low}`);
});
