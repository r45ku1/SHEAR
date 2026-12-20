// The arrival stub uses the epoch of the sealed lock height. A later epoch
// does not borrow epoch 0. A caller rate binds to that sealed epoch.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { MAGIC_TESTNET, PI_SHE_NANOS } from './asert.js';
import {
  arrivalStubNanos,
  vaultEpochBlocks,
  vaultPeriodBlocks,
} from './vault_accrual.js';

const PI = PI_SHE_NANOS;

describe('sealed height picks the epoch rate', () => {
  it('a grace lock in a later epoch fails closed when that epoch has no rate', () => {
    const width = vaultEpochBlocks(MAGIC_TESTNET);
    const height = width + 1;
    const got = arrivalStubNanos({
      amount: PI,
      lockHeight: height,
      magic: MAGIC_TESTNET,
      rates: { 0: 100 },
    });
    assert.equal(got, null);
  });

  it('a caller rate binds to the epoch of the lock height', () => {
    const width = vaultEpochBlocks(MAGIC_TESTNET);
    const period = vaultPeriodBlocks(MAGIC_TESTNET);
    const height = width + period + 10;
    const planted = arrivalStubNanos({
      amount: PI,
      lockHeight: height,
      magic: MAGIC_TESTNET,
      rates: { 0: 100 },
      rate: 500,
    });
    const named = arrivalStubNanos({
      amount: PI,
      lockHeight: height,
      magic: MAGIC_TESTNET,
      rates: { 0: 100, 1: 500 },
    });
    assert.ok(named != null && named.nanos > 0n);
    assert.equal(planted && planted.nanos, named.nanos);
  });

  it('does not overwrite a rate already named for that epoch', () => {
    const width = vaultEpochBlocks(MAGIC_TESTNET);
    const period = vaultPeriodBlocks(MAGIC_TESTNET);
    const height = width + period + 10;
    const kept = arrivalStubNanos({
      amount: PI,
      lockHeight: height,
      magic: MAGIC_TESTNET,
      rates: { 0: 100, 1: 400 },
      rate: 500,
    });
    const named = arrivalStubNanos({
      amount: PI,
      lockHeight: height,
      magic: MAGIC_TESTNET,
      rates: { 0: 100, 1: 400 },
    });
    assert.ok(named != null && named.nanos > 0n);
    assert.equal(kept && kept.nanos, named.nanos);
  });

  it('an epoch 0 caller rate still applies inside epoch 0', () => {
    const low = arrivalStubNanos({
      amount: PI,
      lockHeight: 100,
      magic: MAGIC_TESTNET,
      rate: 281,
    });
    const named = arrivalStubNanos({
      amount: PI,
      lockHeight: 100,
      magic: MAGIC_TESTNET,
      rates: { 0: 281 },
    });
    assert.ok(low != null && low.nanos > 0n);
    assert.equal(low.nanos, named.nanos);
  });
});
