// The private Reserve transaction (docs/qr/QR-DESIGN.md section 25): a lock is a leaf of the lock
// tree, every action spends that leaf by its nullifier, and a withdrawal puts no leaf back. This
// file drives withdrawals of both lock units through QLedger.applyBlock. Honest transactions
// come from the shared builder kit; each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_LOCK_UNITS, RHO_PER_SHE, LEVY_CAP_RHO, QR_REGTEST_BOOK as BOOK, bookId, DELIVERY_CT_BYTES } from './qr/params.js';
import { H } from './qr/suite.js';
import { pathRoot } from './qr/tree.js';
import { RESERVE_REGTEST, RESERVE_PERIODS, lockTerms } from './qr/reserve.js';
import {
  QRESERVE_KIND, QRESERVE_CORE_LEN, encodeReserveCore, decodeReserveCore, firstLockLeaf, lockLeaf, reserveTxDigest, reserveTxBytes,
} from './qr/reserve_tx.js';
import { txBytes } from './qr/tx.js';
import { encodeState } from './qr/state_codec.js';
import {
  walletKeys, honestFunding, settleLedger, honestQTx, honestQLockTx, honestLockStates, honestQReserve, attackQTx, attackReserveWitness,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceReserveProof, referenceProofBytes,
  REFERENCE_RESERVE_PROOF_BYTES,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const [PI, S517] = RESERVE_LOCK_UNITS;
const NET = RESERVE_REGTEST;
const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = (extra = {}) => new QLedger({
  verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve,
  proofBytes: referenceProofBytes, book: BOOK, reserve: NET, ...extra,
});

// Alice holds `locks` locks of one unit, mined in epoch 0, and the ledger stands in `epoch`.
function scene({ locks = 2, unit = 0, epoch = 1, extra } = {}) {
  const ledger = newLedger(extra);
  const alice = walletKeys();
  const coins = honestFunding({ ledger, keys: alice, values: [30n * SHE, 30n * SHE, 5n * SHE] });
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: coins.slice(0, 2), locks, unit, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const mined = ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  const lockedAt = ledger.height;
  const held = honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d });
  settleLedger(ledger);
  while (ledger.height < epoch * NET.epochBlocks) assert.equal(ledger.applyBlock([]).ok, true);
  return { ledger, alice, coins, built, mined, held, lockedAt, spare: coins[2] };
}
const withdraw = (s, held, opts = {}) => honestQReserve({ ledger: s.ledger, mode: 'withdraw', lock: held, addr: s.alice.address(7).addr, fee: 100n, ...opts });

test('a Reserve transaction has one fixed core, and the regtest clock has 16 periods of 30 blocks', () => {
  assert.equal(QRESERVE_KIND, 'reserve');
  assert.equal(QRESERVE_CORE_LEN, 359);
  assert.deepEqual(NET, { epochBlocks: 480, graceBlocks: 10, cutoffBlocks: 60, voteBlocks: 420, initialRateBps: 281 });
  assert.equal(NET.epochBlocks / RESERVE_PERIODS, 30);
});

test('the chain makes a lock leaf for every slot: its id, the epoch it unlocks in and the first period it is held for', () => {
  const s = scene({ locks: 2, epoch: 0 });
  // Mined after the grace window of epoch 0 and before its cutoff: held from the next period.
  const terms = lockTerms(0, s.lockedAt, NET);
  assert.deepEqual(s.mined.lockTerms, terms, 'the block result names the terms it gave');
  const period = Math.floor((s.lockedAt - 1) / 30);
  assert.deepEqual(terms, { unlock: 1n, next: BigInt(period + 1) });
  assert.equal(s.ledger.lockTree.size, 16);
  const size = s.ledger.lockTree.size;
  s.built.tx.lockCms.forEach((slot, j) => {
    const leaf = firstLockLeaf(slot, terms);
    assert.ok(leaf.equals(lockLeaf(slot, slot, 1n, BigInt(period + 1))));
    const at = s.mined.lockPositions[0][j];
    assert.ok(pathRoot(leaf, at, s.ledger.lockTree.pathAt(at, size)).equals(s.ledger.lockTree.rootAt(size)), `slot ${j}`);
  });
  // The terms follow the clock: the grace window, a later period, the cutoff, the next epoch.
  assert.deepEqual(lockTerms(0, 1, NET), { unlock: 1n, next: 0n });
  assert.deepEqual(lockTerms(0, 10, NET), { unlock: 1n, next: 0n });
  assert.deepEqual(lockTerms(0, 11, NET), { unlock: 1n, next: 1n });
  assert.deepEqual(lockTerms(0, 420, NET), { unlock: 1n, next: 14n });
  assert.deepEqual(lockTerms(0, 421, NET), { unlock: 1n, next: 16n }, 'made in the cutoff: nothing this epoch');
  assert.deepEqual(lockTerms(0, 480, NET), { unlock: 1n, next: 16n });
  assert.deepEqual(lockTerms(1, 1, NET), { unlock: 2n, next: 16n });
  assert.deepEqual(lockTerms(1, 11, NET), { unlock: 2n, next: 17n });
});

for (const [unit, size, name] of [[0, PI, 'pi SHE'], [1, S517, '5.17 SHE']]) {
  test(`a lock of ${name} cannot be withdrawn in the epoch it was made in; from the next epoch it comes back as a note`, () => {
    const early = scene({ locks: 2, unit, epoch: 0 });
    assert.equal(early.ledger.applyBlock([withdraw(early, early.held[0]).tx]).reason, 'reserve_proof:lock_locked');

    const s = scene({ locks: 2, unit, epoch: 1 });
    assert.deepEqual(s.ledger.liveByUnit[unit], 2n);
    const notes = s.ledger.tree.size;
    const leaves = s.ledger.lockTree.size;
    const w = withdraw(s, s.held[0]);
    assert.equal(w.tx.mode, 'withdraw');
    assert.equal(w.tx.unit, unit);
    assert.equal(w.tx.num, 1n);
    assert.equal(w.mint, size);
    assert.equal(w.note.value, size - 100n, 'the unit, less the fee');
    assert.ok(decodeReserveCore(encodeReserveCore(w.tx)).lockNf.equals(w.tx.lockNf));
    const r = s.ledger.applyBlock([w.tx]);
    assert.equal(r.ok, true, r.reason);
    assert.equal(s.ledger.liveByUnit[unit], 1n);
    assert.equal(s.ledger.liveLocks, 1n);
    assert.equal(s.ledger.lockedRho(), size);
    assert.equal(s.ledger.tree.size, notes + 1, 'one note');
    assert.equal(s.ledger.lockTree.size, leaves, 'a withdrawal puts no leaf back');
    assert.equal(r.lockPositions[0], null);
    // The note is money like any other.
    settleLedger(s.ledger);
    const bob = walletKeys();
    const spend = honestQTx({
      ledger: s.ledger,
      inputs: [{ keys: s.alice, note: { ...w.note, d: s.alice.address(7).d }, index: r.positions[0][0] }],
      outputs: [{ addr: bob.address(0).addr, value: size - 300n }, { addr: s.alice.address(1).addr, value: 100n }],
      fee: 100n,
    });
    const done = s.ledger.applyBlock([spend.tx]);
    assert.equal(done.ok, true, done.reason);
  });
}

test('a withdrawn lock is gone: no second withdrawal, in the same block or later, and the live count falls once', () => {
  const s = scene({ locks: 3 });
  const first = withdraw(s, s.held[0]);
  const again = withdraw(s, s.held[0]);
  assert.ok(first.tx.lockNf.equals(again.tx.lockNf), 'one leaf has one nullifier');
  assert.deepEqual(s.ledger.applyBlock([first.tx, again.tx]), { ok: false, reason: 'lock_spent', index: 1 });
  assert.equal(s.ledger.applyBlock([first.tx]).ok, true);
  assert.equal(s.ledger.liveLocks, 2n);
  assert.equal(s.ledger.applyBlock([again.tx]).reason, 'lock_spent');
  // Much later, with a fresh anchor and a fresh proof: the leaf is still in the tree, and still spent.
  settleLedger(s.ledger);
  for (let i = 0; i < 100; i++) s.ledger.applyBlock([]);
  assert.equal(s.ledger.applyBlock([withdraw(s, s.held[0]).tx]).reason, 'lock_spent');
  assert.equal(s.ledger.liveLocks, 2n);
  // The other locks are untouched.
  assert.equal(s.ledger.applyBlock([withdraw(s, s.held[1]).tx, withdraw(s, s.held[2]).tx]).ok, true);
  assert.equal(s.ledger.liveLocks, 0n);
  assert.equal(s.ledger.lockedRho(), 0n);
});

test('a withdrawal may carry a note of the wallet in: one note comes out with both', () => {
  const s = scene({ locks: 1 });
  const w = withdraw(s, s.held[0], { input: s.spare });
  assert.equal(w.note.value, 5n * SHE + PI - 100n);
  assert.equal(s.ledger.applyBlock([w.tx]).ok, true);
  const again = honestQTx({ ledger: s.ledger, inputs: [s.spare], outputs: [{ addr: s.alice.address(1).addr, value: 1n }, { addr: s.alice.address(2).addr, value: 5n * SHE - 101n }], fee: 100n });
  assert.equal(s.ledger.applyBlock([again.tx]).reason, 'double_spend', 'the note that went in is spent');
});

test('a Reserve transaction is counted at its own size, and a ledger with no Reserve verifier refuses it', () => {
  const s = scene({ locks: 1 });
  const { tx } = withdraw(s, s.held[0]);
  assert.equal(txBytes(tx, referenceProofBytes), null);
  assert.equal(referenceProofBytes(tx.proof), REFERENCE_RESERVE_PROOF_BYTES);
  assert.equal(reserveTxBytes(tx, referenceProofBytes), QRESERVE_CORE_LEN + DELIVERY_CT_BYTES + REFERENCE_RESERVE_PROOF_BYTES);
  const plain = newLedger({ verifyReserve: undefined });
  assert.equal(plain.applyBlock([tx]).reason, 'reserve_proof:no_verifier');
});

test('attacks on the public withdrawal are refused for the exact reason', () => {
  const s = scene({ locks: 2 });
  const { tx } = withdraw(s, s.held[0]);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  assert.equal(refused(attackQTx(tx, 'lockNf', flip)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'noteNf', flip)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'cm', flip)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'unit', () => 1)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'fee', (f) => f - 1n)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'ct', flip)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'fee', () => 0n)), 'levy_floor');
  assert.equal(refused(attackQTx(tx, 'fee', () => LEVY_CAP_RHO + 1n)), 'levy_cap');
  assert.equal(refused(attackQTx(tx, 'lockAnchor', flip)), 'lock_anchor_unknown');
  assert.equal(refused(attackQTx(tx, 'noteAnchor', flip)), 'anchor_unknown');
  // The epoch a withdrawal names is the epoch of its block: not an earlier one, not a later one.
  assert.equal(refused(attackQTx(tx, 'num', (n) => n + 1n)), 'reserve_epoch');
  assert.equal(refused(attackQTx(tx, 'num', (n) => n - 1n)), 'reserve_epoch');
  // A withdrawal leaves no leaf and carries no ballot.
  assert.equal(refused(attackQTx(tx, 'newLeaf', flip)), 'malformed:qr_reserve_leaf');
  assert.equal(refused(attackQTx(tx, 'tag', flip)), 'malformed:qr_reserve_ballot');
  assert.equal(refused(attackQTx(tx, 'choice', () => 1)), 'malformed:qr_reserve_ballot');
  assert.equal(refused(attackQTx(tx, 'unit', () => 2)), 'malformed:qr_lock_unit');
  assert.equal(refused(attackQTx(tx, 'unit', () => 255)), 'malformed:qr_lock_unit');
  assert.equal(refused(attackQTx(tx, 'mode', () => 'burn')), 'malformed:qr_reserve_mode');
  assert.equal(refused(attackQTx(tx, 'proof', () => Buffer.alloc(0))), 'reserve_proof:no_proof');
  // Bound to its book.
  const other = bookId('shear-testnet-q1', H('emptyLeaf'));
  assert.ok(!reserveTxDigest(tx, BOOK).equals(reserveTxDigest(tx, other)));
  assert.equal(refused(withdraw(s, s.held[0], { book: other }).tx), 'reserve_proof:binding');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('attacks on the withdrawal statement are refused even when the proof is rebuilt for them', () => {
  const s = scene({ locks: 2 });
  const mallory = walletKeys();
  const { tx, witness } = withdraw(s, s.held[0], { input: s.spare });
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceReserveProof(witness, reserveTxDigest(bad, BOOK)));
  const reprove = (w) => attackQTx(tx, 'proof', () => referenceReserveProof(w, reserveTxDigest(tx, BOOK)));

  // Public side, proof rebuilt.
  assert.equal(refused(rebind(attackQTx(tx, 'lockNf', flip))), 'reserve_proof:lock_nullifier');
  assert.equal(refused(rebind(attackQTx(tx, 'noteNf', flip))), 'reserve_proof:nullifier');
  assert.equal(refused(rebind(attackQTx(tx, 'cm', flip))), 'reserve_proof:output_commit');
  assert.equal(refused(rebind(attackQTx(tx, 'fee', (f) => f - 1n))), 'reserve_proof:balance');
  // A lock of pi SHE withdrawn as 5.17 SHE: the chain would mint the larger unit.
  assert.equal(refused(rebind(attackQTx(tx, 'unit', () => 1))), 'reserve_proof:lock_unit');

  // Secret side: one witness field broken, proof rebuilt.
  const w = (side, field, f) => refused(reprove(attackReserveWitness(witness, side, field, f)));
  assert.equal(w('lock', 'sk', () => mallory.sk), 'reserve_proof:lock_membership', "another wallet's key");
  assert.equal(w('lock', 'value', () => S517), 'reserve_proof:lock_membership', 'a larger lock than was made');
  assert.equal(w('lock', 'unlock', () => 0n), 'reserve_proof:lock_membership');
  assert.equal(w('lock', 'id', flip), 'reserve_proof:lock_membership');
  assert.equal(w('lock', 'next', (n) => n + 1n), 'reserve_proof:lock_membership');
  assert.equal(w('lock', 'index', (i) => i + 1), 'reserve_proof:lock_membership', "another slot's place");
  assert.equal(w('out', 'value', (v) => v + 1n), 'reserve_proof:output_commit');
  assert.equal(w('out', 'addr', () => mallory.address(0).addr), 'reserve_proof:output_commit');
  assert.equal(w('note', 'value', (v) => v + PI), 'reserve_proof:membership', 'inflate the note that goes in');
  assert.equal(w('note', 'sk', () => mallory.sk), 'reserve_proof:membership');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('attack: an unused slot of a lock transaction, a note minted above the unit, and a dummy note with a value, are refused', () => {
  const s = scene({ locks: 2 });
  // Slot 15 of the lock transaction is a leaf of the lock tree like any other, and holds 0.
  const unused = honestLockStates({ built: s.built, positions: s.mined.lockPositions[0], terms: s.mined.lockTerms, keys: s.alice, d: s.alice.address(5).d, slots: [15] })[0];
  assert.equal(unused.lock.value, 0n);
  const empty = withdraw(s, unused, { unit: 0, noteValue: PI - 100n });
  assert.equal(s.ledger.applyBlock([empty.tx]).reason, 'reserve_proof:lock_size');
  // The note out holds one rho more than the unit less the fee.
  const rich = withdraw(s, s.held[0], { noteValue: PI - 99n });
  assert.equal(s.ledger.applyBlock([rich.tx]).reason, 'reserve_proof:balance');
  // No note goes in, yet the dummy is given a value.
  const { tx, witness } = withdraw(s, s.held[0]);
  const padded = attackQTx(tx, 'proof', () => referenceReserveProof(attackReserveWitness(witness, 'note', 'value', () => 5n), reserveTxDigest(tx, BOOK)));
  assert.equal(s.ledger.applyBlock([padded]).reason, 'reserve_proof:dummy_value');
  assert.equal(s.ledger.liveLocks, 2n, 'nothing was withdrawn');
});

// (A node that syncs checks proofs ahead of the blocks that hold them: QNode.workAhead.)
test('the proof check of a Reserve transaction, asked for ahead, is the one the ledger makes: the same public inputs, what the chain mints in them, and nothing changed', () => {
  // Each action where the chain takes it, and the number it shows moved on by one.
  for (const [mode, epoch, reason] of [['vote', 0, 'reserve_epoch'], ['claim', 1, 'claim_early'], ['withdraw', 1, 'reserve_epoch']]) {
    const asked = [];
    const verifyReserve = (pub, proof) => {
      asked.push({ kind: 'reserve', pub, proof });
      return referenceVerifyReserve(pub, proof);
    };
    const s = scene({ epoch, extra: { verifyReserve } });
    const { tx, mint } = withdraw(s, s.held[0], { mode, ...(mode === 'vote' ? { choice: 'up', input: s.spare } : {}) });
    assert.equal(tx.mode, mode);
    const before = encodeState(s.ledger.dump());
    const first = s.ledger.proofCheck(tx);
    assert.deepEqual([first.kind, first.pub.mint, first.proof === tx.proof], ['reserve', mint, true], mode);
    assert.equal(mint > 0n, mode !== 'vote', 'a vote mints nothing');
    assert.deepEqual(s.ledger.proofCheck(tx), first, `${mode}: the same again`);
    // What the ledger refuses before it reads a proof has none to check ahead.
    for (const [field, breakIt, why] of [['num', (n) => n + 1n, reason], ['mode', () => 'burn', 'malformed:qr_reserve_mode']]) {
      const bad = attackQTx(tx, field, breakIt);
      assert.equal(s.ledger.proofCheck(bad), null, `${mode}, ${field}`);
      assert.equal(s.ledger.applyBlock([bad]).reason, why, `${mode}, ${field}`);
    }
    assert.deepEqual(asked, [], `${mode}: no verifier was run`);
    assert.ok(encodeState(s.ledger.dump()).equals(before), `${mode}: the ledger is as it was`);
    const r = s.ledger.applyBlock([tx]);
    assert.equal(r.ok, true, r.reason);
    assert.deepEqual(asked, [first], `${mode}: what the ledger hands its verifier`);
  }
});

test('a vote while an epoch waits for its first deposit has no proof check ahead, as the ledger refuses it', () => {
  const s = scene();
  assert.equal(s.ledger.reserveEpoch().waiting, true);
  const { tx } = withdraw(s, s.held[0], { mode: 'vote', choice: 'up', input: s.spare });
  assert.equal(s.ledger.proofCheck(tx), null);
  assert.equal(s.ledger.applyBlock([tx]).reason, 'reserve_waiting');
});
