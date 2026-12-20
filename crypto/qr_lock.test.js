// The Reserve lock transaction (owner ruling Q11, shape L1; whitepaper section 10): 2 inputs,
// 16 lock slots and one change note. A real slot locks exactly pi SHE, an unused slot is a dummy
// of value 0, and the transaction says in public how many locks it adds. Driven through
// QLedger.applyBlock. Honest transactions come from the shared builder kit; each attack starts
// from an honest one and breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { RESERVE_LOCK_RHO, RHO_PER_SHE, SHE_ASSET, QR_REGTEST_BOOK as BOOK, bookId, DELIVERY_CT_BYTES } from './qr/params.js';
import { H } from './qr/suite.js';
import { noteCommit } from './qr/note.js';
import { QLOCK_SLOTS, QLOCK_CORE_LEN, encodeLockCore, decodeLockCore, lockCommit, lockTxDigest, lockTxBytes } from './qr/lock.js';
import { txBytes } from './qr/tx.js';
import {
  walletKeys, honestFunding, settleLedger, honestQTx, honestQLockTx, attackQTx, attackLockWitness, attackLockSlots,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceLockProof, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = (book = BOOK) =>
  new QLedger({ verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book, reserve: RESERVE_REGTEST });

function funded(values, book) {
  const ledger = newLedger(book);
  const alice = walletKeys();
  return { ledger, alice, coins: honestFunding({ ledger, keys: alice, values, book }) };
}

const lockTx = (s, locks, fee = 100n, book) =>
  honestQLockTx({ ledger: s.ledger, book, inputs: s.coins, locks, owner: s.alice.address(5).addr, changeAddr: s.alice.address(6).addr, fee });

test('a lock is exactly pi SHE and a transaction has 16 lock slots', () => {
  assert.equal(RESERVE_LOCK_RHO, 314_159_265_358n);
  assert.equal(QLOCK_SLOTS, 16);
  assert.equal(QLOCK_CORE_LEN, 974);
});

test('one transaction locks 16 times pi SHE and returns the change', () => {
  const s = funded([30n * SHE, 30n * SHE]);
  const before = s.ledger.tree.size;
  const { tx, change, locks } = lockTx(s, 16);
  assert.equal(tx.locks, 16);
  assert.equal(tx.lockCms.length, 16);
  assert.equal(new Set(tx.lockCms.map((c) => c.toString('hex'))).size, 16);
  assert.equal(change.value, 60n * SHE - 16n * RESERVE_LOCK_RHO - 100n);
  assert.equal(locks.length, 16);
  assert.ok(decodeLockCore(encodeLockCore(tx)).changeCm.equals(tx.changeCm));
  const r = s.ledger.applyBlock([tx]);
  assert.equal(r.ok, true, r.reason);
  // The change is a money note in the note tree; the 16 slots are leaves of the Reserve's lock tree.
  assert.equal(s.ledger.tree.size, before + 1);
  assert.equal(s.ledger.lockTree.size, 16);
  assert.equal(s.ledger.liveLocks, 16n);
  assert.equal(s.ledger.applyBlock([tx]).reason, 'double_spend');
});

test('one lock from one note: 15 slots are dummies and the transaction is the same size', () => {
  const s = funded([4n * SHE]);
  const one = lockTx({ ...s, coins: s.coins.slice(0, 1) }, 1);
  const big = funded([30n * SHE, 30n * SHE]);
  const full = lockTx(big, 16);
  assert.equal(one.tx.locks, 1);
  assert.equal(one.locks.length, 1);
  assert.equal(one.change.value, 4n * SHE - RESERVE_LOCK_RHO - 100n);
  assert.equal(lockTxBytes(one.tx, referenceProofBytes), lockTxBytes(full.tx, referenceProofBytes));
  assert.equal(encodeLockCore(one.tx).length, QLOCK_CORE_LEN);
  const r = s.ledger.applyBlock([one.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(s.ledger.lockTree.size, 16, 'every slot is a leaf, so the tree does not show which slots are real');
  assert.equal(s.ledger.liveLocks, 1n);
});

test('the change of a lock transaction is spendable like any note', () => {
  const s = funded([4n * SHE]);
  const { tx, change } = lockTx(s, 1);
  const r = s.ledger.applyBlock([tx]);
  assert.equal(r.ok, true, r.reason);
  settleLedger(s.ledger);
  const bob = walletKeys();
  const spend = honestQTx({
    ledger: s.ledger,
    // The wallet knows which of its addresses it sent the change to.
    inputs: [{ keys: s.alice, note: { ...change, d: s.alice.address(6).d }, index: r.positions[0][0] }],
    outputs: [{ addr: bob.address(0).addr, value: 5n }, { addr: s.alice.address(1).addr, value: change.value - 5n - 100n }],
    fee: 100n,
  });
  const done = s.ledger.applyBlock([spend.tx]);
  assert.equal(done.ok, true, done.reason);
});

test('the builder refuses no locks, 17 locks, and locks the inputs cannot fund', () => {
  const s = funded([4n * SHE]);
  assert.throws(() => lockTx(s, 0), /qr_build_locks/);
  assert.throws(() => lockTx(s, 17), /qr_build_locks/);
  assert.throws(() => lockTx(s, 2), /qr_build_lock_funds/);
});

test('attacks on the public lock transaction are refused for the exact reason', () => {
  const s = funded([30n * SHE]);
  const { tx } = lockTx(s, 3);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  assert.equal(refused(attackQTx(tx, 'locks', (n) => n + 1)), 'lock_proof:binding');
  assert.equal(refused(attackQTx(tx, 'locks', () => 0)), 'malformed:qr_lock_count');
  assert.equal(refused(attackQTx(tx, 'locks', () => 17)), 'malformed:qr_lock_count');
  assert.equal(refused(attackQTx(tx, 'fee', (f) => f - 1n)), 'lock_proof:binding');
  assert.equal(refused(attackQTx(tx, 'fee', () => 0n)), 'levy_floor');
  assert.equal(refused(attackQTx(tx, 'lockCms', (c) => [flip(c[0]), ...c.slice(1)])), 'lock_proof:binding');
  assert.equal(refused(attackQTx(tx, 'lockCms', (c) => c.slice(1))), 'malformed:qr_tx_shape:lockCms');
  assert.equal(refused(attackQTx(tx, 'changeCm', flip)), 'lock_proof:binding');
  assert.equal(refused(attackQTx(tx, 'proof', () => Buffer.alloc(0))), 'lock_proof:no_proof');
  // A lock transaction is not a spend and a spend is not a lock transaction.
  assert.equal(refused(attackQTx(tx, 'kind', () => undefined)).split(':')[0], 'malformed');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('attacks on the lock statement are refused even when the proof is rebuilt for them', () => {
  const s = funded([30n * SHE]);
  const mallory = walletKeys();
  const { tx, witness } = lockTx(s, 3);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceLockProof(witness, lockTxDigest(bad, BOOK)));
  const reprove = (w) => attackQTx(tx, 'proof', () => referenceLockProof(w, lockTxDigest(tx, BOOK)));

  // Public side: claim more locks than were paid for, or fewer; lower the fee; swap a slot.
  assert.equal(refused(rebind(attackQTx(tx, 'locks', (n) => n + 1))), 'lock_proof:lock_count');
  assert.equal(refused(rebind(attackQTx(tx, 'locks', (n) => n - 1))), 'lock_proof:lock_count');
  assert.equal(refused(rebind(attackQTx(tx, 'fee', (f) => f - 1n))), 'lock_proof:balance');
  assert.equal(refused(rebind(attackQTx(tx, 'lockCms', (c) => [flip(c[0]), ...c.slice(1)]))), 'lock_proof:lock_commit');
  assert.equal(refused(rebind(attackQTx(tx, 'changeCm', flip))), 'lock_proof:output_commit');

  // Secret side: one witness field broken, proof rebuilt.
  const w = (side, i, field, f) => refused(reprove(attackLockWitness(witness, side, i, field, f)));
  assert.equal(w('slots', 0, 'value', (v) => v + 1n), 'lock_proof:lock_size', 'a lock above pi');
  assert.equal(w('slots', 0, 'value', (v) => v / 2n), 'lock_proof:lock_size', 'a lock below pi');
  assert.equal(w('slots', 0, 'value', () => 0n), 'lock_proof:lock_commit', 'a paid lock made empty');
  assert.equal(w('slots', 15, 'value', () => RESERVE_LOCK_RHO), 'lock_proof:lock_commit', 'a dummy slot made real');
  assert.equal(w('slots', 1, 'addr', () => mallory.address(0).addr), 'lock_proof:lock_commit');
  assert.equal(w('slots', 1, 'r', flip), 'lock_proof:lock_commit');
  assert.equal(w('change', 0, 'value', (v) => v + 1n), 'lock_proof:output_commit');
  assert.equal(w('change', 0, 'value', () => 1n << 64n), 'lock_proof:range');
  assert.equal(w('inputs', 0, 'value', (v) => v + RESERVE_LOCK_RHO), 'lock_proof:membership', 'inflate the input');
  assert.equal(w('inputs', 0, 'sk', () => mallory.sk), 'lock_proof:membership');
  assert.equal(w('inputs', 1, 'value', () => 5n), 'lock_proof:dummy_value');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('attack: a lock slot whose commitment was made for a real lock cannot be counted as empty', () => {
  // The prover rebuilds every commitment for a witness that locks 4 while the transaction says 3.
  const s = funded([30n * SHE]);
  const four = lockTx(s, 4);
  const three = attackQTx(four.tx, 'locks', () => 3);
  const bad = attackQTx(three, 'proof', () => referenceLockProof(four.witness, lockTxDigest(three, BOOK)));
  assert.equal(s.ledger.applyBlock([bad]).reason, 'lock_proof:lock_count');
});

test('attack: an extra lock that was not paid for, and locks of another size that still add up, are refused', () => {
  const s = funded([30n * SHE]);
  const { tx, witness } = lockTx(s, 3);
  // Slot 3 made a real lock, commitments and proof rebuilt; the transaction still says and pays 3.
  const unpaid = attackLockSlots(tx, witness, (v) => v.map((x, j) => (j === 3 ? RESERVE_LOCK_RHO : x)));
  assert.equal(s.ledger.applyBlock([unpaid.tx]).reason, 'lock_proof:lock_count');
  // Two locks of pi + 1 and pi - 1 rho: the count and the balance still hold.
  const uneven = attackLockSlots(tx, witness, (v) => [v[0] + 1n, v[1] - 1n, ...v.slice(2)]);
  assert.equal(s.ledger.applyBlock([uneven.tx]).reason, 'lock_proof:lock_size');
  // One lock of 3 pi in a single slot.
  const merged = attackLockSlots(tx, witness, (v) => [3n * RESERVE_LOCK_RHO, 0n, 0n, ...v.slice(3)]);
  assert.equal(s.ledger.applyBlock([merged.tx]).reason, 'lock_proof:lock_size');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('a lock commitment is not a note commitment, and a lock transaction is bound to its book', () => {
  const s = funded([4n * SHE]);
  const { tx, locks } = lockTx(s, 1);
  const { value, addr, rho, r } = locks[0];
  assert.equal(value, RESERVE_LOCK_RHO);
  assert.ok(lockCommit({ value, addr, rho, r }).equals(tx.lockCms[0]));
  assert.ok(!noteCommit({ value, asset: SHE_ASSET, addr, rho, r }).equals(tx.lockCms[0]));
  const other = bookId('shear-testnet-q1', H('emptyLeaf'));
  assert.ok(!lockTxDigest(tx, BOOK).equals(lockTxDigest(tx, other)));
  const foreign = lockTx(s, 1, 100n, other).tx;
  assert.equal(s.ledger.applyBlock([foreign]).reason, 'lock_proof:binding');
});

test('a lock transaction and a spend are counted at their own sizes, and a ledger with no lock verifier refuses locks', () => {
  const s = funded([4n * SHE]);
  const { tx } = lockTx(s, 1);
  assert.equal(txBytes(tx, referenceProofBytes), null, 'the spend byte count does not accept a lock transaction');
  assert.equal(lockTxBytes(tx, referenceProofBytes), QLOCK_CORE_LEN + 2 * DELIVERY_CT_BYTES + referenceProofBytes(tx.proof));
  const plain = new QLedger({ verifySpend: referenceVerifySpend, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  assert.equal(plain.applyBlock([tx]).reason, 'lock_proof:no_verifier');
});
