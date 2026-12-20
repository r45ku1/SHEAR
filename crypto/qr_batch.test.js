// Wallet batching (docs/qr/STOP-POINT-1.md section 10.2): one proof over 2 to 8 spends of one
// wallet. Each spend keeps its own 2-in 2-out core and its own delivery ciphertexts; the batch
// carries one proof bound to all of them. Driven through QLedger.applyBlock. Honest batches come
// from the shared builder kit; each attack starts from an honest one and breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK, bookId, DELIVERY_CT_BYTES, LEVY_FLOOR_RHO, LEVY_CAP_RHO } from './qr/params.js';
import { H } from './qr/suite.js';
import { QTX_CORE_LEN, txDigest } from './qr/tx.js';
import { QBATCH_MIN, QBATCH_MAX, batchDigest, batchBytes } from './qr/batch.js';
import {
  walletKeys, honestFunding, settleLedger, honestQTx, honestQBatch, attackQTx, attackQBatch, attackWitness,
  referenceVerifySpend, referenceVerifyBatch, referenceVerifyClaim, referenceBatchProof, referenceProofBytes,
  REFERENCE_SPEND_PROOF_BYTES, REFERENCE_BATCH_PROOF_BYTES,
} from './qr/dev_kit.js';

const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = () =>
  new QLedger({ verifySpend: referenceVerifySpend, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });

// Alice mines `count` notes of 1,000 rho + i and waits until all are under an anchor.
function funded(count) {
  const ledger = newLedger();
  const alice = walletKeys();
  const values = Array.from({ length: count }, (_, i) => 1_000n + BigInt(i));
  return { ledger, alice, coins: honestFunding({ ledger, keys: alice, values }) };
}

// One spend per coin: 400 rho to a new receiver, the rest less the fee back to Alice.
const spendOf = (s, coin, fee = 100n) => ({
  inputs: [coin],
  outputs: [{ addr: walletKeys().address(0).addr, value: 400n }, { addr: s.alice.address(1).addr, value: coin.note.value - 400n - fee }],
  fee,
});
const batchOf = (s, n, book) => honestQBatch({ ledger: s.ledger, book, spends: s.coins.slice(0, n).map((c) => spendOf(s, c)) });

test('a batch holds 2 to 8 spends', () => {
  assert.equal(QBATCH_MIN, 2);
  assert.equal(QBATCH_MAX, 8);
  const s = funded(9);
  assert.throws(() => batchOf(s, 1), /qr_build_batch/);
  assert.throws(() => batchOf(s, 9), /qr_build_batch/);
  assert.throws(() => honestQBatch({ ledger: s.ledger, spends: [spendOf(s, s.coins[0]), spendOf(s, s.coins[0])] }), /qr_build_batch_repeat/);
});

test('eight spends of one wallet enter a block under one proof', () => {
  const s = funded(8);
  const { batch, notes } = batchOf(s, 8);
  assert.equal(batch.txs.length, 8);
  assert.equal(notes.length, 8);
  assert.ok(batch.txs.every((t) => !Object.hasOwn(t, 'proof')), 'a spend in a batch carries no proof of its own');
  const before = s.ledger.tree.size;
  const r = s.ledger.applyBlock([batch]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(s.ledger.tree.size, before + 16);
  assert.equal(r.positions[0].length, 8);
  assert.deepEqual(r.positions[0][0], [before, before + 1]);
  assert.equal(s.ledger.spent.size, 16);
  assert.equal(s.ledger.applyBlock([batch]).reason, 'double_spend');
});

test('a batch is counted at one proof: 8 spends take less than a fifth of 8 single spends', () => {
  const s = funded(8);
  const { batch } = batchOf(s, 8);
  const bytes = batchBytes(batch, referenceProofBytes);
  assert.equal(bytes, 8 * (QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES) + REFERENCE_BATCH_PROOF_BYTES[8]);
  assert.equal(REFERENCE_BATCH_PROOF_BYTES[8], 550_720);
  for (let n = QBATCH_MIN; n <= QBATCH_MAX; n++) assert.ok(REFERENCE_BATCH_PROOF_BYTES[n] > REFERENCE_SPEND_PROOF_BYTES, `measured size for ${n}`);
  assert.ok(bytes * 5 < 8 * (QTX_CORE_LEN + 128 + REFERENCE_SPEND_PROOF_BYTES));
});

test('a batched spend pays a receiver, who spends the note on', () => {
  const s = funded(2);
  const bob = walletKeys();
  const { batch, notes } = honestQBatch({
    ledger: s.ledger,
    spends: s.coins.map((coin) => ({
      inputs: [coin],
      outputs: [{ addr: bob.address(0).addr, value: 500n }, { addr: s.alice.address(1).addr, value: coin.note.value - 600n }],
      fee: 100n,
    })),
  });
  const r = s.ledger.applyBlock([batch]);
  assert.equal(r.ok, true, r.reason);
  settleLedger(s.ledger);
  const mine = (k) => ({ keys: bob, note: { ...notes[k][0], d: bob.address(0).d }, index: r.positions[0][k][0] });
  const onward = honestQTx({
    ledger: s.ledger,
    inputs: [mine(0), mine(1)],
    outputs: [{ addr: s.alice.address(2).addr, value: 900n }, { addr: bob.address(1).addr, value: 0n }],
    fee: 100n,
  });
  const done = s.ledger.applyBlock([onward.tx]);
  assert.equal(done.ok, true, done.reason);
});

test('attacks on a public batch are refused for the exact reason', () => {
  const s = funded(4);
  const { batch } = batchOf(s, 3);
  const single = honestQTx({ ledger: s.ledger, ...spendOf(s, s.coins[3]) }).tx;
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  assert.equal(refused(attackQBatch(batch, 1, 'fee', (f) => f - 1n)), 'batch_proof:binding');
  assert.equal(refused(attackQBatch(batch, 2, 'cms', (c) => [flip(c[0]), c[1]])), 'batch_proof:binding');
  assert.equal(refused(attackQBatch(batch, 0, 'cts', (c) => [c[0], flip(c[1])])), 'batch_proof:binding');
  assert.equal(refused(attackQTx(batch, 'txs', (t) => t.slice(0, 2))), 'batch_proof:binding', 'a spend dropped');
  assert.equal(refused(attackQTx(batch, 'txs', (t) => [t[1], t[0], t[2]])), 'batch_proof:binding', 'spends reordered');
  assert.equal(refused(attackQTx(batch, 'txs', (t) => t.slice(0, 1))), 'malformed:qr_batch_size');
  assert.equal(refused(attackQTx(batch, 'txs', (t) => [...t, t[0]])), 'double_spend', 'one spend twice in a batch');
  assert.equal(refused(attackQTx(batch, 'txs', (t) => [t[0], t[1], single])), 'malformed:qr_batch_shape', 'a spend with its own proof');
  assert.equal(refused(attackQTx(batch, 'proof', () => single.proof)), 'batch_proof:no_proof', 'a single-spend proof');
  assert.equal(refused(attackQTx(batch, 'proof', () => Buffer.alloc(0))), 'batch_proof:no_proof');
  // A spend taken out of a batch has no proof of its own.
  assert.equal(refused(batch.txs[0]), 'spend_proof:no_proof');
  assert.equal(s.ledger.applyBlock([batch]).ok, true, 'the honest batch still passes');
});

test('attacks on one statement of a batch are refused even when the proof is rebuilt', () => {
  const s = funded(3);
  const { batch, witnesses } = batchOf(s, 3);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceBatchProof(witnesses, batchDigest(bad.txs, BOOK)));
  const reprove = (ws) => attackQTx(batch, 'proof', () => referenceBatchProof(ws, batchDigest(batch.txs, BOOK)));
  const w = (k, side, i, field, f) => refused(reprove(witnesses.map((x, j) => (j === k ? attackWitness(x, side, i, field, f) : x))));

  assert.equal(refused(rebind(attackQBatch(batch, 2, 'fee', (f) => f - 1n))), 'batch_proof:balance');
  assert.equal(refused(rebind(attackQBatch(batch, 1, 'cms', (c) => [flip(c[0]), c[1]]))), 'batch_proof:output_commit');
  assert.equal(refused(rebind(attackQBatch(batch, 0, 'nfs', (n) => [flip(n[0]), n[1]]))), 'batch_proof:nullifier');
  // Value moved between two spends of the batch: the batch total still balances, each spend does not.
  assert.equal(w(0, 'outputs', 1, 'value', (v) => v + 1n), 'batch_proof:output_commit');
  assert.equal(w(2, 'inputs', 0, 'value', (v) => v + 1n), 'batch_proof:membership');
  assert.equal(w(1, 'inputs', 1, 'value', () => 5n), 'batch_proof:dummy_value');
  // Fewer witnesses than spends.
  assert.equal(refused(reprove(witnesses.slice(0, 2))), 'batch_proof:witness_shape');
  assert.equal(s.ledger.applyBlock([batch]).ok, true, 'the honest batch still passes');
});

test('a batch is bound to its book, and a ledger with no batch verifier refuses batches', () => {
  const s = funded(2);
  const other = bookId('shear-testnet-q1', H('emptyLeaf'));
  const { batch } = batchOf(s, 2);
  assert.ok(!batchDigest(batch.txs, BOOK).equals(batchDigest(batch.txs, other)));
  assert.ok(!batchDigest(batch.txs, BOOK).equals(txDigest(batch.txs[0], BOOK)));
  assert.equal(s.ledger.applyBlock([batchOf(s, 2, other).batch]).reason, 'batch_proof:binding');
  const plain = new QLedger({ verifySpend: referenceVerifySpend, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  assert.equal(plain.applyBlock([batch]).reason, 'batch_proof:no_verifier');
});

test('a batch pays the levy floor once for each spend, in any split; each spend stays under the cap (Owner ruling C-957)', () => {
  assert.equal(LEVY_FLOOR_RHO, 1n);
  const s = funded(9);
  const fees = [0n, 2n, 1n, 1n, 1n, 1n, 1n, 1n];
  const { batch } = honestQBatch({ ledger: s.ledger, spends: s.coins.slice(0, 8).map((c, i) => spendOf(s, c, fees[i])) });
  // 7 rho over 8 spends is under the floor, though no spend's own levy changed but one.
  assert.equal(s.ledger.check(attackQBatch(batch, 1, 'fee', (f) => f - 1n)).reason, 'levy_floor');
  // Each spend still keeps the cap.
  assert.equal(s.ledger.check(attackQBatch(batch, 0, 'fee', () => LEVY_CAP_RHO + 1n)).reason, 'levy_cap');
  // 8 rho over 8 spends, one of them at 0, is the floor: taken.
  const r = s.ledger.applyBlock([batch]);
  assert.equal(r.ok, true, r.reason);
  // A plain send is one spend: its floor is 1 rho, as before.
  settleLedger(s.ledger);
  const single = honestQTx({ ledger: s.ledger, ...spendOf(s, s.coins[8], 1n) }).tx;
  assert.equal(s.ledger.check(attackQTx(single, 'fee', () => 0n)).reason, 'levy_floor');
  assert.equal(s.ledger.check(single).ok, true);
});
