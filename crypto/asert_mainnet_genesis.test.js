// One mainnet start (Owner rulings D1 and D5): the old 14:00 countdown date and its emit keys
// are gone, and the start this module names is the pinned mainnet genesis of crypto/qr.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import * as asert from './asert.js';
import { pinnedGenesis } from './qr/params.js';

test('the mainnet start is the pinned genesis time, to the millisecond', () => {
  assert.equal(asert.GENESIS_MAINNET, '2026-12-21T00:00:00Z');
  assert.equal(asert.GENESIS_MAINNET_MS, 1797811200000);
  assert.equal(BigInt(asert.GENESIS_MAINNET_MS), pinnedGenesis('mainnet').timeMs);
  assert.equal(asert.GENESIS_BITS, 17);
  assert.equal(asert.GENESIS_BITS_PACKED, pinnedGenesis('mainnet').bits);
});

test('the old countdown date and its emit keys are gone', () => {
  for (const name of ['mainnetMayEmit', 'mainnetEmitConfirmed', 'MAINNET_EMIT_CONFIRM']) assert.equal(Object.hasOwn(asert, name), false, name);
  const src = readFileSync(fileURLToPath(new URL('./asert.js', import.meta.url)), 'utf8');
  assert.doesNotMatch(src, /14:00/);
  assert.doesNotMatch(src, /countdown/i);
  assert.doesNotMatch(src, /SHEAR_MAINNET_EMIT/);
  assert.doesNotMatch(asert.mainnetFingerprint(), /14:00/);
  assert.match(asert.mainnetFingerprint(), /:GENESIS=2026-12-21T00:00:00Z$/);
});
