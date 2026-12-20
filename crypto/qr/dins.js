// Quantum-resistant coin rules: DINS credit and claims (whitepaper section 5).
// A block pays its total as credit to share commitments. No reward note sits on the chain and
// the coinbase carries no proof. Every credited share is a leaf of the claim tree, an append-only
// hash tree like the note tree. A miner collects with a claim transaction: a zero-knowledge proof
// that it opens some leaves under an anchor of the claim tree, hidden which, with one nullifier
// per share, always 26 slots (unused ones are dummies), minting one hidden note of the summed
// credit less the levy.
//
// What this file does not hold: the share DAG, the credit windows and the vardiff controller.
// They decide which commitment is credited how much; here that is the list of credits a block
// carries, which every node recomputes. A pool fee is a second credit, under the pool's own
// fee-key commitment, taken out of the share's credit.
import { H, need48, need32, u64le, u32le, DIGEST_LEN } from './suite.js';
import { noteCommit } from './note.js';
import { pathRoot } from './tree.js';
import { value64, byteLength } from './tx.js';
import { isShe, ctHash } from './params.js';

export const QCLAIM_KIND = 'claim';
export const CLAIM_SLOTS = 26;
export const QCLAIM_MAGIC = Buffer.from('QCL1', 'ascii');
// magic, anchor, 26 nullifiers, the note commitment, fee.
export const QCLAIM_CORE_LEN = 4 + (1 + CLAIM_SLOTS + 1) * DIGEST_LEN + 8;

// A wallet's claim key: a secret derived from the spend secret, and its tag. The miner opens a
// share to its pool with the tag and the share secret; neither lets the pool claim.
export function claimKeySecret(sk, index = 0) {
  return H('claimKey', need48(sk, 'sk'), u32le(index, 'claim_key_index'));
}

export function claimKeyTag(cks) {
  return H('claimTag', need48(cks, 'cks'));
}

// The hiding commitment a share carries, made afresh for every share with a new secret `s`.
export function shareCommit(ck, s) {
  return H('shareCm', need48(ck, 'ck'), need32(s, 's'));
}

// A leaf of the claim tree: a share commitment and the credit the chain gave it.
export function claimLeaf(commitment, amount) {
  return H('claimLeaf', need48(commitment, 'commitment'), u64le(amount, 'amount'));
}

// Fixed by the claim key and the share's own secret: one per share, not linkable to the share.
export function claimNullifier(cks, s) {
  return H('claimNf', need48(cks, 'cks'), need32(s, 's'));
}

// rho of the note a claim mints: public, and unique because claim nullifiers are unique.
export function claimOutputRho(nfs) {
  if (!Array.isArray(nfs) || nfs.length !== CLAIM_SLOTS) throw new Error('qr_tx_shape:nfs');
  return H('claimRho', ...nfs.map((n) => need48(n, 'nf')));
}

function shape(tx) {
  if (!tx || tx.kind !== QCLAIM_KIND) throw new Error('qr_tx_kind');
  if (!Array.isArray(tx.nfs) || tx.nfs.length !== CLAIM_SLOTS) throw new Error('qr_tx_shape:nfs');
  return tx;
}

export function encodeClaimCore(tx) {
  shape(tx);
  const out = Buffer.concat([QCLAIM_MAGIC, need48(tx.anchor, 'anchor'), ...tx.nfs.map((n) => need48(n, 'nf')), need48(tx.cm, 'cm'), u64le(tx.fee, 'fee')]);
  if (out.length !== QCLAIM_CORE_LEN) throw new Error('qr_tx_core_len');
  return out;
}

export function decodeClaimCore(buf) {
  if (!Buffer.isBuffer(buf) || buf.length !== QCLAIM_CORE_LEN) throw new Error('qr_tx_core_len');
  if (!buf.subarray(0, 4).equals(QCLAIM_MAGIC)) throw new Error('qr_tx_magic');
  const at = (i) => Buffer.from(buf.subarray(4 + DIGEST_LEN * i, 4 + DIGEST_LEN * (i + 1)));
  return {
    kind: QCLAIM_KIND,
    anchor: at(0),
    nfs: Array.from({ length: CLAIM_SLOTS }, (_, i) => at(1 + i)),
    cm: at(1 + CLAIM_SLOTS),
    fee: buf.readBigUInt64LE(QCLAIM_CORE_LEN - 8),
  };
}

// The bytes a claim adds to a block: its core, the note's delivery ciphertext and its proof.
export function claimTxBytes(tx, proofBytes = byteLength) {
  if (tx?.kind !== QCLAIM_KIND) return null;
  const parts = [byteLength(tx.ct), proofBytes(tx.proof)];
  if (parts.some((n) => !Number.isSafeInteger(n) || n < 0)) return null;
  return parts.reduce((n, p) => n + p, QCLAIM_CORE_LEN);
}

// What the claim proof is bound to: the core, the delivery ciphertext and the book.
export function claimTxDigest(tx, book) {
  if (!Buffer.isBuffer(tx.ct)) throw new Error('qr_tx_ct');
  return H('claimTx', encodeClaimCore(tx), ctHash(tx.ct), need48(book, 'book'));
}

// The public half of the claim statement, as the verifier derives it from a transaction.
export function claimPublicInputs(tx, book) {
  const { anchor, nfs, cm, fee } = decodeClaimCore(encodeClaimCore(tx));
  return { claim: true, anchor, nfs, cm, fee, digest: claimTxDigest(tx, book), rho: claimOutputRho(nfs) };
}

// The relation the zero-knowledge claim proof must prove, checked here in the clear.
export function claimStatementHolds(pub, wit) {
  const fail = (reason) => ({ ok: false, reason });
  try {
    if (!wit || !Array.isArray(wit.slots) || wit.slots.length !== CLAIM_SLOTS || !wit.output) return fail('witness_shape');
    let sum = 0n;
    for (let i = 0; i < CLAIM_SLOTS; i++) {
      const w = wit.slots[i];
      if (!value64(w.amount)) return fail('range');
      if (w.dummy === true) {
        if (w.amount !== 0n) return fail('dummy_value');
      } else {
        const leaf = claimLeaf(shareCommit(claimKeyTag(w.cks), w.s), w.amount);
        if (!pathRoot(leaf, w.index, w.siblings).equals(pub.anchor)) return fail('membership');
      }
      if (!claimNullifier(w.cks, w.s).equals(pub.nfs[i])) return fail('nullifier');
      sum += w.amount;
    }
    const o = wit.output;
    if (!value64(o.value) || !value64(sum)) return fail('range');
    if (!isShe(o.asset)) return fail('asset');
    if (!noteCommit({ value: o.value, asset: o.asset, addr: o.addr, rho: pub.rho, r: o.r }).equals(pub.cm)) return fail('output_commit');
    if (!value64(pub.fee)) return fail('range');
    if (sum !== o.value + pub.fee) return fail('balance');
    return { ok: true };
  } catch {
    return fail('witness_malformed');
  }
}
