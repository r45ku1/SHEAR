// Quantum-resistant coin rules: wallet batching (docs/qr/STOP-POINT-1.md section 10.2).
// One proof over 2 to 8 spends of one wallet. Each spend keeps its own 2-in 2-out core, its own
// delivery ciphertexts and its own rules (levy, anchor, nullifiers); only the proof is shared,
// and it is bound to every spend of the batch, in order. The prover needs every witness, so only
// a wallet can batch, and only its own spends: a block builder cannot.
// A batch shows that its spends were made together by one wallet. The wallet decides when that
// is acceptable (QR-DESIGN section 16); a single spend stays the default.
import { H, need48 } from './suite.js';
import { QTX_CORE_LEN, publicInputs, statementHolds, txDigest, byteLength } from './tx.js';

export const QBATCH_KIND = 'batch';
export const QBATCH_MIN = 2;
export const QBATCH_MAX = 8;

function spendsOf(txs) {
  if (!Array.isArray(txs) || txs.length < QBATCH_MIN || txs.length > QBATCH_MAX) throw new Error('qr_batch_size');
  // A spend in a batch is a plain 2-in 2-out spend with no proof of its own.
  for (const tx of txs) if (!tx || tx.kind !== undefined || Object.hasOwn(tx, 'proof')) throw new Error('qr_batch_shape');
  return txs;
}

// What the batch proof is bound to: how many spends, and each spend's transaction digest in order.
export function batchDigest(txs, book) {
  need48(book, 'book');
  return H('batch', Buffer.from([spendsOf(txs).length]), ...txs.map((tx) => txDigest(tx, book)));
}

// The public half of the batch statement, as the verifier derives it from the batch.
export function batchPublicInputs(batch, book) {
  if (!batch || batch.kind !== QBATCH_KIND) throw new Error('qr_tx_kind');
  const txs = spendsOf(batch.txs);
  return { spends: txs.map((tx) => publicInputs(tx, book)), digest: batchDigest(txs, book) };
}

// The bytes a batch adds to a block: every spend's core and ciphertexts, and one proof.
export function batchBytes(batch, proofBytes = byteLength) {
  if (batch?.kind !== QBATCH_KIND || !Array.isArray(batch.txs)) return null;
  let total = proofBytes(batch.proof, batch.txs.length);
  if (!Number.isSafeInteger(total) || total < 0) return null;
  for (const tx of batch.txs) {
    const parts = Array.isArray(tx?.cts) ? tx.cts.map(byteLength) : [null];
    if (parts.some((n) => !Number.isSafeInteger(n) || n < 0)) return null;
    total += parts.reduce((n, p) => n + p, QTX_CORE_LEN);
  }
  return total;
}

// The relation the batch proof must prove: every spend's own statement holds. Value cannot move
// between the spends of a batch; each balances by itself.
export function batchStatementHolds(pub, wit) {
  if (!wit || !Array.isArray(wit.spends) || wit.spends.length !== pub.spends.length) return { ok: false, reason: 'witness_shape' };
  for (let i = 0; i < pub.spends.length; i++) {
    const r = statementHolds(pub.spends[i], wit.spends[i]);
    if (!r.ok) return { ok: false, reason: r.reason, index: i };
  }
  return { ok: true };
}
