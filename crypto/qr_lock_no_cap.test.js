// R138 (no chain-wide Reserve lock cap), on the QUILL rules (C-927), through QLedger.applyBlock,
// the check every node applies to every block. v12 capped the live locks at 4,096; QUILL has no
// such cap: a lock is a leaf of a lock tree 40 levels deep, every action spends a leaf by its
// nullifier and puts a new one back, and the chain counts live locks only to bound a ballot and
// a withdrawal by what is live. What bounds the Reserve actions of a block is the block's size,
// as for every transaction. (Many locks set up in a few blocks need far more SHE than a test
// chain mines, so this file funds its notes with the builder kit's honestFunding.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger, blockBytes } from './qr/ledger.js';
import { RESERVE_LOCK_UNITS, RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QLOCK_SLOTS } from './qr/lock.js';
import {
  walletKeys, honestFunding, settleLedger, honestQLockTx, honestLockStates, honestQReserve,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes,
} from './qr/dev_kit.js';

const V12_CAP = 4_096;
const PI = RESERVE_LOCK_UNITS[0];

test('more live locks than v12\'s cap of 4,096 are taken, voted with and withdrawn: no chain-wide cap', () => {
  const ledger = new QLedger({
    verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve,
    proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST,
  });
  const alice = walletKeys();
  const txs = Math.ceil(V12_CAP / QLOCK_SLOTS) + 1;
  const each = BigInt(QLOCK_SLOTS) * PI + RHO_PER_SHE;
  const coins = honestFunding({ ledger, keys: alice, values: [...new Array(txs).fill(each), 4n * RHO_PER_SHE, 4n * RHO_PER_SHE] });
  const opener = coins.pop();
  const levy = coins.pop();
  const owner = alice.address(5);
  // As many full lock transactions a block as the block's size lets in.
  const built = coins.map((coin) => honestQLockTx({ ledger, inputs: [coin], locks: QLOCK_SLOTS, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n }));
  let first = null;
  for (let at = 0; at < built.length;) {
    const limit = ledger.blockBytesLimit();
    let n = 1;
    while (at + n < built.length && blockBytes(built.slice(at, at + n + 1).map((b) => b.tx), ledger.proofBytes) <= limit) n += 1;
    const r = ledger.applyBlock(built.slice(at, at + n).map((b) => b.tx));
    assert.equal(r.ok, true, r.reason);
    first ??= { built: built[0], positions: r.lockPositions[0], terms: r.lockTerms };
    at += n;
  }
  const live = BigInt(txs * QLOCK_SLOTS);
  assert.ok(live > BigInt(V12_CAP));
  assert.deepEqual(ledger.liveByUnit, [live, 0n]);
  assert.equal(ledger.lockedRho(), live * PI);
  settleLedger(ledger);
  // Epoch 0 ends; the first deposit after it starts epoch 1, whose ballot counts every lock.
  while (!ledger.reserveEpoch().waiting) assert.equal(ledger.applyBlock([]).ok, true);
  const open = honestQLockTx({ ledger, inputs: [opener], locks: 1, unit: 0, owner: alice.address(9).addr, changeAddr: alice.address(6).addr, fee: 100n });
  assert.equal(ledger.applyBlock([open.tx]).ok, true);
  // Every lock live when epoch 0's cutoff began, and the deposit that opened epoch 1 (live + 1).
  assert.equal(ledger.ballotCount().live, live + 1n, 'every lock live in the epoch counts');
  settleLedger(ledger);
  // A lock of the first transaction votes, and another of it is withdrawn.
  const held = honestLockStates({ built: first.built, positions: first.positions, terms: first.terms, keys: alice, d: owner.d });
  const vote = honestQReserve({ ledger, mode: 'vote', lock: held[0], choice: 'up', input: levy, addr: alice.address(8).addr, fee: 100n });
  const out = honestQReserve({ ledger, mode: 'withdraw', lock: held[1], addr: alice.address(7).addr, fee: 100n });
  const r = ledger.applyBlock([vote.tx, out.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(ledger.ballotCount().up, 1);
  assert.deepEqual(ledger.liveByUnit, [live, 0n], 'one withdrawn, the opener added');
});
