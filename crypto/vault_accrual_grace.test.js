// C-811: a lock in the first blocks of an epoch's period 1 earns that
// period's full locked return. Later periods stay pro rata. A lock on the
// period boundary is already in the snapshot, so the arrival stub stays 0.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { GENESIS_BPS, MAGIC_TESTNET, PI_SHE_NANOS } from './asert.js';
import { MAGIC_MAINNET } from './pot_sched.js';
import { arrivalStubNanos, vaultPeriodBlocks, vaultPeriodReward } from './vault_accrual.js';

const PI = PI_SHE_NANOS;
const RATE = GENESIS_BPS;

describe('period 1 rollover grace', () => {
  it('a lock inside the grace window earns the full period return', () => {
    const books = [
      [MAGIC_TESTNET, 80, 1],
      [MAGIC_MAINNET, 1920, 100],
    ];
    for (const [magic, grace, sample] of books) {
      const full = vaultPeriodReward(PI, RATE, magic).nanos;
      const early = arrivalStubNanos({ amount: PI, lockHeight: sample, magic, rate: RATE });
      assert.equal(early.nanos, full, String(magic));
      const boundary = arrivalStubNanos({ amount: PI, lockHeight: 0, magic, rate: RATE });
      assert.equal(boundary.nanos, 0n, String(magic));
      const outside = arrivalStubNanos({ amount: PI, lockHeight: grace, magic, rate: RATE });
      assert.notEqual(outside.nanos, full, String(magic));
      const period = vaultPeriodBlocks(magic);
      const nextPeriod = arrivalStubNanos({ amount: PI, lockHeight: period + 1, magic, rate: RATE });
      assert.notEqual(nextPeriod.nanos, full, String(magic));
    }
  });
});
