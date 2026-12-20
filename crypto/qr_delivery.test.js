// The fixed delivery ciphertext length (whitepaper section 3, point 4: every output always
// carries a fixed-size encrypted memo, empty when unused, so no one can tell whether it holds
// anything). Every note a transaction makes is delivered in one ciphertext of exactly
// DELIVERY_CT_BYTES; a ciphertext of any other length is refused before any proof is checked.
// Driven through QLedger.applyBlock.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { txBytes, QTX_CORE_LEN } from './qr/tx.js';
import { lockTxBytes, QLOCK_CORE_LEN } from './qr/lock.js';
import { claimTxBytes, QCLAIM_CORE_LEN } from './qr/dins.js';
import {
  QR_REGTEST_BOOK as BOOK, RHO_PER_SHE, DELIVERY_CT_BYTES, DELIVERY_PARTS, MEMO_SLOT_BYTES,
} from './qr/params.js';
import {
  walletKeys, honestFunding, honestShare, settleLedger, honestQTx, honestQLockTx, honestQBatch, honestQClaim, attackQTx, attackQBatch,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceProofBytes,
  REFERENCE_SPEND_PROOF_BYTES, REFERENCE_LOCK_PROOF_BYTES, REFERENCE_CLAIM_PROOF_BYTES,
} from './qr/dev_kit.js';

function scene(values) {
  const ledger = new QLedger({
    verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim,
    proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST,
  });
  const alice = walletKeys();
  return { ledger, alice, coins: honestFunding({ ledger, keys: alice, values }) };
}
const pay = (s, coin, more = {}) => honestQTx({
  ledger: s.ledger, inputs: [coin], fee: 10n,
  outputs: [{ addr: s.alice.address(1).addr, value: 40n }, { addr: s.alice.address(2).addr, value: coin.note.value - 50n }],
  ...more,
});
const shorter = (c) => c.subarray(0, c.length - 1);
const longer = (c) => Buffer.concat([c, Buffer.alloc(1)]);

test('a delivery ciphertext is 4,873 bytes: the two KEM parts, the sealed note fields and a 256-byte memo slot', () => {
  assert.equal(MEMO_SLOT_BYTES, 256);
  assert.deepEqual(DELIVERY_PARTS, { x25519: 32, hqc1: 4433, value: 8, asset: 48, d: 48, r: 32, memo: 256, tag: 16 });
  assert.equal(Object.values(DELIVERY_PARTS).reduce((a, b) => a + b, 0), DELIVERY_CT_BYTES);
  assert.equal(DELIVERY_CT_BYTES, 4873);
});

test('every honest transaction delivers each note in a ciphertext of exactly that length', () => {
  const s = scene([1_000n, 1_000n, 4n * RHO_PER_SHE, 1_000n, 1_000n]);
  const spend = pay(s, s.coins[0]).tx;
  assert.deepEqual(spend.cts.map((c) => c.length), [DELIVERY_CT_BYTES, DELIVERY_CT_BYTES]);
  // Every plain spend is the same size on the wire, whatever it carries.
  assert.equal(txBytes(spend, referenceProofBytes), QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES + REFERENCE_SPEND_PROOF_BYTES);
  assert.equal(txBytes(pay(s, s.coins[1]).tx, referenceProofBytes), txBytes(spend, referenceProofBytes));
  const lock = honestQLockTx({ ledger: s.ledger, inputs: [s.coins[2]], locks: 1, owner: s.alice.address(5).addr, changeAddr: s.alice.address(3).addr, fee: 10n }).tx;
  assert.deepEqual(lock.cts.map((c) => c.length), [DELIVERY_CT_BYTES, DELIVERY_CT_BYTES]);
  assert.equal(lockTxBytes(lock, referenceProofBytes), QLOCK_CORE_LEN + 2 * DELIVERY_CT_BYTES + REFERENCE_LOCK_PROOF_BYTES);
  const { batch } = honestQBatch({ ledger: s.ledger, spends: [3, 4].map((i) => ({ inputs: [s.coins[i]], fee: 10n, outputs: [{ addr: s.alice.address(1).addr, value: 40n }, { addr: s.alice.address(2).addr, value: 950n }] })) });
  for (const tx of batch.txs) assert.deepEqual(tx.cts.map((c) => c.length), [DELIVERY_CT_BYTES, DELIVERY_CT_BYTES]);
  assert.equal(s.ledger.applyBlock([spend, lock, batch]).ok, true);
});

test('a claim delivers its one note in one ciphertext of the same length', () => {
  const s = scene([]);
  const { share, credit } = honestShare({ keys: s.alice, amount: 500n });
  const r = s.ledger.applyBlock([], [credit]);
  settleLedger(s.ledger);
  const { tx } = honestQClaim({ ledger: s.ledger, shares: [{ share, index: r.credits[0] }], addr: s.alice.address(0).addr, fee: 1n });
  assert.equal(tx.ct.length, DELIVERY_CT_BYTES);
  assert.equal(claimTxBytes(tx, referenceProofBytes), QCLAIM_CORE_LEN + DELIVERY_CT_BYTES + REFERENCE_CLAIM_PROOF_BYTES);
  for (const f of [shorter, longer]) {
    assert.deepEqual(s.ledger.applyBlock([attackQTx(tx, 'ct', f)]), { ok: false, reason: 'malformed:qr_tx_ct_len', index: 0 });
  }
  assert.equal(s.ledger.applyBlock([tx]).ok, true);
});

test('attack: a spend, a lock or a batch member with a ciphertext one byte short or long is refused', () => {
  const s = scene([1_000n, 4n * RHO_PER_SHE, 1_000n, 1_000n]);
  const refused = (tx) => s.ledger.applyBlock([tx]);
  const spend = pay(s, s.coins[0]).tx;
  const lock = honestQLockTx({ ledger: s.ledger, inputs: [s.coins[1]], locks: 1, owner: s.alice.address(5).addr, changeAddr: s.alice.address(3).addr, fee: 10n }).tx;
  const { batch } = honestQBatch({ ledger: s.ledger, spends: [2, 3].map((i) => ({ inputs: [s.coins[i]], fee: 10n, outputs: [{ addr: s.alice.address(1).addr, value: 40n }, { addr: s.alice.address(2).addr, value: 950n }] })) });
  for (const f of [shorter, longer]) {
    for (const side of [0, 1]) {
      const broken = (c) => c.map((x, i) => (i === side ? f(x) : x));
      assert.deepEqual(refused(attackQTx(spend, 'cts', broken)), { ok: false, reason: 'malformed:qr_tx_ct_len', index: 0 });
      assert.deepEqual(refused(attackQTx(lock, 'cts', broken)), { ok: false, reason: 'malformed:qr_tx_ct_len', index: 0 });
      assert.deepEqual(refused(attackQBatch(batch, 1, 'cts', broken)), { ok: false, reason: 'malformed:qr_tx_ct_len', index: 0 });
    }
  }
  assert.deepEqual(refused(attackQTx(spend, 'cts', () => [Buffer.alloc(0), Buffer.alloc(0)])), { ok: false, reason: 'malformed:qr_tx_ct_len', index: 0 });
  assert.equal(s.ledger.applyBlock([spend, lock, batch]).ok, true);
});
