// The leaf a vote puts its lock back under (Owner ruling C-1223 P2; Technical Paper section 10):
// it names the epoch the ballot's result takes effect in as the lock's unlock epoch, so a lock
// that has voted cannot be withdrawn, and locked again to vote a second time, before that ballot
// has closed. And the three files that say so (the circuit, its statement and the builder) are
// the released ones, byte for byte: a checker built from this tree is of the released circuit.
// Driven through QLedger.applyBlock; honest transactions come from the shared builder kit, and
// the attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { QLedger } from './qr/ledger.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE } from './qr/params.js';
import { RESERVE_REGTEST as NET } from './qr/reserve.js';
import { reserveTxDigest } from './qr/reserve_tx.js';
import {
  walletKeys, honestFunding, settleLedger, honestQLockTx, honestLockStates, honestQReserve, attackQTx, attackReserveLeaf,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceReserveProof, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;

// Alice holds two locks made in epoch 0 and coins to pay levies with; Olga's first lock after an
// epoch has ended opens the next. The ledger stands in epoch 1, whose ballot takes effect in 2.
function scene() {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve, proofBytes: referenceProofBytes, book: BOOK, reserve: NET });
  const alice = walletKeys();
  const olga = walletKeys();
  const funded = honestFunding({ ledger, keys: alice, values: [30n * SHE, 30n * SHE, SHE, SHE] });
  const s = { ledger, alice, olga, coins: funded.slice(2), openers: honestFunding({ ledger, keys: olga, values: [4n * SHE, 4n * SHE, 4n * SHE] }) };
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: funded.slice(0, 2), locks: 2, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const mined = ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  s.held = honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d });
  toEpoch(s, 1);
  settleLedger(ledger);
  return s;
}
function toEpoch(s, epoch) {
  for (let at = s.ledger.reserveEpoch(); at.epoch < epoch || at.waiting; at = s.ledger.reserveEpoch()) {
    if (at.waiting) {
      const opener = honestQLockTx({ ledger: s.ledger, inputs: [s.openers.shift()], locks: 1, owner: s.olga.address(5).addr, changeAddr: s.olga.address(6).addr, fee: 100n });
      const r = s.ledger.applyBlock([opener.tx]);
      assert.equal(r.ok, true, r.reason);
    } else while (s.ledger.height < at.start + NET.epochBlocks) assert.equal(s.ledger.applyBlock([]).ok, true);
  }
}
const act = (s, mode, lock, more = {}) => honestQReserve({ ledger: s.ledger, mode, lock, addr: s.alice.address(8).addr, fee: 100n, ...more });

test('a vote puts its lock back with the epoch it names as the unlock epoch, and the lock leaves only once that ballot has closed', () => {
  const s = scene();
  assert.equal(s.held[0].lock.unlock, 1n, 'made in epoch 0: it may leave in epoch 1');
  const b = act(s, 'vote', s.held[0], { choice: 'up', input: s.coins[0] });
  assert.equal(b.tx.num, 2n, 'the ballot of epoch 1 takes effect in epoch 2');
  assert.equal(b.next.lock.unlock, 2n, 'the lock put back unlocks then');
  assert.equal(b.next.lock.next, s.held[0].lock.next, 'the period it may claim next is unchanged');
  const r = s.ledger.applyBlock([b.tx]);
  assert.equal(r.ok, true, r.reason);
  settleLedger(s.ledger);
  const voted = { ...b.next, index: r.lockPositions[0][0] };
  assert.equal(s.ledger.applyBlock([act(s, 'withdraw', voted).tx]).reason, 'reserve_proof:lock_locked');
  // One that has not voted leaves as before.
  assert.equal(s.ledger.applyBlock([act(s, 'withdraw', s.held[1]).tx]).ok, true);
  toEpoch(s, 2);
  const out = s.ledger.applyBlock([act(s, 'withdraw', voted).tx]);
  assert.equal(out.ok, true, out.reason);
});

test('a vote that puts its lock back unchanged is refused, its proof made again over it', () => {
  const s = scene();
  const { tx, witness } = act(s, 'vote', s.held[0], { choice: 'up', input: s.coins[0] });
  assert.ok(attackReserveLeaf(tx, witness, 'unlock', (u) => u).newLeaf.equals(tx.newLeaf), 'control: unbroken, the kit makes the honest leaf');
  const same = attackReserveLeaf(tx, witness, 'unlock', () => s.held[0].lock.unlock);
  const proven = attackQTx(same, 'proof', () => referenceReserveProof(witness, reserveTxDigest(same, BOOK)));
  assert.equal(s.ledger.applyBlock([proven]).reason, 'reserve_proof:lock_leaf');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'control: the honest one is taken');
});

test('the circuit, its statement and the builder are the released files, byte for byte', () => {
  for (const [rel, sha] of [
    ['native/qr/binius-spend/src/main.rs', 'b6a3959f491b97347eb54662e70b9ab60a8aca8d0d9e96c38edc299c5048932b'],
    ['qr/reserve_tx.js', '191d3d269f35db5b49773a3bf21436da1618bdc2f81c9adcd5550ba6a1c1f7c4'],
    ['qr/tx_build.js', 'f3302e6ff759a7cc97afa729f9823883dc23ef2520220c67f197710be0dbb0b3'],
  ]) assert.equal(createHash('sha256').update(readFileSync(new URL(rel, import.meta.url))).digest('hex'), sha, rel);
});
