// Lanes round 1, D6. A share already won is still returned when another thread fails.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeHeader, QHEADER_VERSION } from './qr/block.js';

const addonPath = path.join(path.dirname(fileURLToPath(import.meta.url)), 'native', 'shearhash.node');
const addon = createRequire(import.meta.url)(addonPath);

function headerFor() {
  const salt = randomBytes(48);
  return encodeHeader({
    version: QHEADER_VERSION,
    prev: salt,
    bodyRoot: salt,
    timeMs: 1n,
    bits: 1,
    nonce: 0n,
  });
}

test('D6 a share already won is returned and the fault comes next', { timeout: 120_000 }, async () => {
  process.env.SHEAR_HASH_BATCH_FAIL_AT = '1';
  try {
    assert.equal(addon.setHashWorkers(2), true);
    const header = headerFor();
    const mark = new Uint8Array(new SharedArrayBuffer(4));
    const found = await addon.hashSearch(header, '1', 64, mark);
    assert.notEqual(found.nonce, null);
    const again = new Uint8Array(new SharedArrayBuffer(4));
    await assert.rejects(() => addon.hashSearch(header, '1', 64, again));
  } finally {
    delete process.env.SHEAR_HASH_BATCH_FAIL_AT;
  }
});
