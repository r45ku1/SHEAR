// The miner search hands over one header, a work target and a nonce range. The threads hash
// that range on the shared set and look at one shared mark between hashes. The call gives
// back one found nonce, or a count, and not every digest. The first nonce that meets the
// target ends the range for every thread. A nonce found after that is not returned.
// The pool and the node still use hashBatch, which returns every digest.
import { randomBytes } from 'node:crypto';
import { createRequire } from 'node:module';
import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeHeader, QHEADER_VERSION } from './qr/block.js';
import { meetsWork, tierWork } from './qr/share_dag.js';
import { setHashBackend, shearHash } from './shear_hash.js';

const addonPath = path.join(path.dirname(fileURLToPath(import.meta.url)), 'native', 'shearhash.node');
const addon = createRequire(import.meta.url)(addonPath);
const NONCE_AT = 112;

function headerWith(nonce) {
  return encodeHeader({
    version: QHEADER_VERSION,
    prev: randomBytes(48),
    bodyRoot: randomBytes(48),
    timeMs: 1n,
    bits: 1,
    nonce,
  });
}

function withNonce(header, nonce) {
  const h = Buffer.from(header);
  h.writeBigUInt64LE(nonce, NONCE_AT);
  return h;
}

test('a search returns one nonce or a count, and the batch still returns every digest', { timeout: 180_000 }, async () => {
  assert.equal(typeof addon.hashSearch, 'function');
  assert.equal(addon.setHashWorkers(4), true);
  const backend = setHashBackend('jit');
  assert.ok(backend === 'jit' || backend === 'interpreter');

  const start = (5n << 56n) | 20n;
  const easy = headerWith(start);
  const easyStop = new Uint8Array(new SharedArrayBuffer(4));
  const found = addon.hashSearch(easy, tierWork(0).toString(16), 100000, easyStop);
  assert.equal(found instanceof Promise, true);
  const hit = await found;
  assert.equal(hit.nonce != null, true);
  const nonce = BigInt(hit.nonce);
  assert.equal(nonce >> 56n, 5n);
  const hashed = withNonce(easy, nonce);
  const digest = Buffer.from(hit.digest);
  assert.deepEqual(digest, Buffer.from(shearHash(hashed)));
  assert.equal(meetsWork(digest, tierWork(0)), true);
  assert.ok(hit.hashes >= 1 && hit.hashes < 100000, `hashes ${hit.hashes}`);

  const held = headerWith((5n << 56n) | 7n);
  const warm = [];
  for (let i = 0; i < 4; i += 1) warm.push(withNonce(held, (5n << 56n) | BigInt(i)));
  const warmed = await addon.hashBatch(warm);
  assert.equal(warmed.digests.length, 4);
  const mark = new Uint8Array(new SharedArrayBuffer(4));
  const pending = addon.hashSearch(held, tierWork(62).toString(16), 100000, mark);
  assert.equal(pending instanceof Promise, true);
  let ticks = 0;
  const timer = setInterval(() => {
    ticks += 1;
    mark[0] = 1;
  }, 5);
  const stopped = await pending;
  clearInterval(timer);
  assert.ok(ticks > 0, 'the event loop did not tick during the search');
  assert.equal(stopped.nonce, null);
  assert.ok(stopped.hashes < 100000, `hashes ${stopped.hashes}`);

  const batch = await addon.hashBatch([easy]);
  assert.equal(batch.digests.length, 1);
  assert.deepEqual(Buffer.from(batch.digests[0]), Buffer.from(shearHash(easy)));
});
