// The two Reserve lock units (owner rulings C-830 and C-831 card A): a lock is exactly pi SHE or
// exactly 5.17 SHE. A lock transaction names its unit in the clear, every real slot holds that
// unit, and the chain counts live locks per unit. Driven through QLedger.applyBlock; honest
// transactions come from the shared builder kit, each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { RESERVE_LOCK_RHO, RESERVE_LOCK_UNITS, lockUnitRho, RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { QLOCK_CORE_LEN, encodeLockCore, decodeLockCore, lockTxDigest } from './qr/lock.js';
import {
  walletKeys, honestFunding, honestQLockTx, attackQTx, attackLockSlots,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceLockProof, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const PI = 314_159_265_358n;
const S517 = 517_000_000_000n;

function funded(values) {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const alice = walletKeys();
  return { ledger, alice, coins: honestFunding({ ledger, keys: alice, values }) };
}
const lockTx = (s, coins, locks, unit) =>
  honestQLockTx({ ledger: s.ledger, inputs: coins, locks, unit, owner: s.alice.address(5).addr, changeAddr: s.alice.address(6).addr, fee: 100n });

test('a lock is one of two units: pi SHE or 5.17 SHE', () => {
  assert.deepEqual([...RESERVE_LOCK_UNITS], [PI, S517]);
  assert.ok(Object.isFrozen(RESERVE_LOCK_UNITS));
  assert.equal(RESERVE_LOCK_RHO, PI);
  assert.equal(lockUnitRho(0), PI);
  assert.equal(lockUnitRho(1), S517);
  for (const bad of [2, -1, 1.5, '0', undefined, 255]) assert.throws(() => lockUnitRho(bad), /qr_lock_unit/);
  // The core carries the unit in one more byte.
  assert.equal(QLOCK_CORE_LEN, 974);
});

test('a transaction locks multiples of 5.17 SHE, and the chain counts live locks of each unit', () => {
  const s = funded([30n * SHE, 30n * SHE, 30n * SHE]);
  const big = lockTx(s, s.coins.slice(0, 2), 3, 1);
  assert.equal(big.tx.unit, 1);
  assert.equal(big.change.value, 60n * SHE - 3n * S517 - 100n);
  assert.deepEqual(big.locks.map((l) => l.value), [S517, S517, S517]);
  assert.equal(decodeLockCore(encodeLockCore(big.tx)).unit, 1);
  let r = s.ledger.applyBlock([big.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual(s.ledger.liveByUnit, [0n, 3n]);
  const small = lockTx(s, s.coins.slice(2), 2, 0);
  assert.equal(small.tx.unit, 0);
  assert.equal(small.change.value, 30n * SHE - 2n * PI - 100n);
  r = s.ledger.applyBlock([small.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual(s.ledger.liveByUnit, [2n, 3n]);
  assert.equal(s.ledger.liveLocks, 5n, 'one lock is one lock, whatever its unit');
  assert.equal(s.ledger.lockedRho(), 2n * PI + 3n * S517);
  // The default unit of the builder is pi SHE.
  const t = funded([4n * SHE]);
  assert.equal(honestQLockTx({ ledger: t.ledger, inputs: t.coins, locks: 1, owner: t.alice.address(5).addr, changeAddr: t.alice.address(6).addr, fee: 100n }).tx.unit, 0);
});

test('attack: a unit that is not one of the two, and a transaction that names the other unit, are refused', () => {
  const s = funded([30n * SHE, 30n * SHE]);
  const { tx, witness } = lockTx(s, s.coins, 3, 0);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceLockProof(witness, lockTxDigest(bad, BOOK)));
  assert.equal(refused(attackQTx(tx, 'unit', () => 2)), 'malformed:qr_lock_unit');
  assert.equal(refused(attackQTx(tx, 'unit', () => 255)), 'malformed:qr_lock_unit');
  assert.equal(refused(attackQTx(tx, 'unit', () => undefined)), 'malformed:qr_lock_unit');
  // The unit is part of what the proof is bound to.
  assert.equal(refused(attackQTx(tx, 'unit', () => 1)), 'lock_proof:binding');
  // Locks of pi SHE passed off as locks of 5.17 SHE, the proof made again for that claim.
  assert.equal(refused(rebind(attackQTx(tx, 'unit', () => 1))), 'lock_proof:lock_size');
  assert.throws(() => lockTx(s, s.coins, 1, 2), /qr_lock_unit/);
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('attack: one transaction cannot mix the two units, and no other size is a lock', () => {
  const s = funded([30n * SHE, 30n * SHE]);
  const { tx, witness } = lockTx(s, s.coins, 3, 1);
  // One slot of pi SHE among slots of 5.17 SHE.
  const mixed = attackLockSlots(tx, witness, (v) => [PI, ...v.slice(1)]);
  assert.equal(s.ledger.applyBlock([mixed.tx]).reason, 'lock_proof:lock_size');
  // 5.17 SHE plus one rho and minus one rho: the count and the balance still hold.
  const uneven = attackLockSlots(tx, witness, (v) => [v[0] + 1n, v[1] - 1n, ...v.slice(2)]);
  assert.equal(s.ledger.applyBlock([uneven.tx]).reason, 'lock_proof:lock_size');
  // 5 SHE, a size that is neither unit.
  const other = attackLockSlots(tx, witness, (v) => [5n * SHE, ...v.slice(1)]);
  assert.equal(s.ledger.applyBlock([other.tx]).reason, 'lock_proof:lock_size');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});
