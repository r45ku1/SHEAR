// The developer network's test kit for the quantum-resistant coin rules: the builder kit
// (tx_build.js) with clear-witness reference proofs. A reference "proof" is the witness itself:
// it hides nothing and is no proof on a network. Test files load this module; no rule, wallet
// or node module does, and a ledger refuses these verifiers on any book but regtest's
// (ledger.js CLEAR_WITNESS).
import { createHash } from 'node:crypto';
import * as build from './tx_build.js';
import { CLEAR_WITNESS } from './ledger.js';
import { statementHolds } from './tx.js';
import { lockStatementHolds } from './lock.js';
import { QBATCH_MAX, batchStatementHolds } from './batch.js';
import { claimStatementHolds } from './dins.js';
import { reserveStatementHolds } from './reserve_tx.js';
import { QNode } from './node.js';
import { QR_REGTEST, QR_REGTEST_BOOK } from './params.js';
import { RESERVE_REGTEST } from './reserve.js';
import { encodeState, decodeState } from './state_codec.js';

// Everything of the builder kit, with the builders below in place of its own.
export * from './tx_build.js';

// Reference verifier for developer tests of the coin rules: the "proof" is the witness itself.
// It is not zero-knowledge and must never be the verifier of a network book.
export const REFERENCE_VERIFIER_ID = 'reference-clear-witness';
export function referenceProof(witness, digest) {
  return { [REFERENCE_VERIFIER_ID]: { witness, digest } };
}
// The reference proof is an object, not bytes. It is counted as the measured size of the real
// spend proof at the locked setting (docs/qr/STOP-POINT-1.md), so block-size tests see real sizes.
// A lock proof is counted as the measured size of the real lock proof at the same setting.
export const REFERENCE_LOCK_VERIFIER_ID = 'reference-clear-lock-witness';
// (Measured with the proof's trees and transcript over SHA-384, C-899; owner ruling C-900:
// "proofs moving to 462736 is ok". Over the pin's SHA-256 a spend proof was 351,152 bytes.)
export const REFERENCE_SPEND_PROOF_BYTES = 462_736;
export const REFERENCE_LOCK_PROOF_BYTES = 470_240;
// A batch proof is counted as the measured size of the real proof over that many spends.
export const REFERENCE_BATCH_VERIFIER_ID = 'reference-clear-batch-witness';
export const REFERENCE_BATCH_PROOF_BYTES = Object.freeze({ 2: 470_288, 3: 508_336, 4: 508_416, 5: 550_672, 6: 550_672, 7: 550_720, 8: 550_720 });
// A claim proof is counted as the measured size of the real claim proof at the same setting.
export const REFERENCE_CLAIM_VERIFIER_ID = 'reference-clear-claim-witness';
export const REFERENCE_CLAIM_PROOF_BYTES = 596_960;
// A Reserve proof is counted as the measured size of the real proof at the same setting.
export const REFERENCE_RESERVE_VERIFIER_ID = 'reference-clear-reserve-witness';
export const REFERENCE_RESERVE_PROOF_BYTES = 462_736;
export function referenceReserveProof(witness, digest) {
  return { [REFERENCE_RESERVE_VERIFIER_ID]: { witness, digest } };
}
export function referenceVerifyReserve(pub, proof) {
  const p = proof && proof[REFERENCE_RESERVE_VERIFIER_ID];
  if (!p) return { ok: false, reason: 'no_proof' };
  if (!Buffer.isBuffer(p.digest) || !p.digest.equals(pub.digest)) return { ok: false, reason: 'binding' };
  return reserveStatementHolds(pub, p.witness);
}
export function referenceClaimProof(witness, digest) {
  return { [REFERENCE_CLAIM_VERIFIER_ID]: { witness, digest } };
}
export function referenceVerifyClaim(pub, proof) {
  const p = proof && proof[REFERENCE_CLAIM_VERIFIER_ID];
  if (!p) return { ok: false, reason: 'no_proof' };
  if (!Buffer.isBuffer(p.digest) || !p.digest.equals(pub.digest)) return { ok: false, reason: 'binding' };
  return claimStatementHolds(pub, p.witness);
}
// A reference proof's stand-in wire bytes, for the block body's proof root and the node's
// store: the proof object written out (state_codec.js), so the same proof always gives the same
// bytes and the bytes give the proof back.
export function referenceProofWire(proof) {
  return encodeState(proof);
}
export function referenceProofFromWire(bytes) {
  return decodeState(bytes);
}
export function referenceProofBytes(proof, spends) {
  if (proof && proof[REFERENCE_CLAIM_VERIFIER_ID]) return REFERENCE_CLAIM_PROOF_BYTES;
  if (proof && proof[REFERENCE_RESERVE_VERIFIER_ID]) return REFERENCE_RESERVE_PROOF_BYTES;
  // A batch of a size the rules do not allow is refused for its size, not for its bytes.
  if (proof && proof[REFERENCE_BATCH_VERIFIER_ID]) return REFERENCE_BATCH_PROOF_BYTES[spends] ?? REFERENCE_BATCH_PROOF_BYTES[QBATCH_MAX];
  return proof && proof[REFERENCE_LOCK_VERIFIER_ID] ? REFERENCE_LOCK_PROOF_BYTES : REFERENCE_SPEND_PROOF_BYTES;
}
export function referenceBatchProof(witnesses, digest) {
  return { [REFERENCE_BATCH_VERIFIER_ID]: { witness: { spends: witnesses }, digest } };
}
export function referenceVerifyBatch(pub, proof) {
  const p = proof && proof[REFERENCE_BATCH_VERIFIER_ID];
  if (!p) return { ok: false, reason: 'no_proof' };
  if (!Buffer.isBuffer(p.digest) || !p.digest.equals(pub.digest)) return { ok: false, reason: 'binding' };
  return batchStatementHolds(pub, p.witness);
}
export function referenceLockProof(witness, digest) {
  return { [REFERENCE_LOCK_VERIFIER_ID]: { witness, digest } };
}
export function referenceVerifyLock(pub, proof) {
  const p = proof && proof[REFERENCE_LOCK_VERIFIER_ID];
  if (!p) return { ok: false, reason: 'no_proof' };
  if (!Buffer.isBuffer(p.digest) || !p.digest.equals(pub.digest)) return { ok: false, reason: 'binding' };
  return lockStatementHolds(pub, p.witness);
}
export function referenceVerifySpend(pub, proof) {
  const p = proof && proof[REFERENCE_VERIFIER_ID];
  if (!p) return { ok: false, reason: 'no_proof' };
  // A real proof is bound to the transaction digest through its transcript.
  if (!Buffer.isBuffer(p.digest) || !p.digest.equals(pub.digest)) return { ok: false, reason: 'binding' };
  return statementHolds(pub, p.witness);
}

// A stand-in for the proof of work in developer tests of the share DAG: SHA-256 of the header.
// It is not ShearHash and costs nothing to grind; a share DAG refuses it on any book but
// regtest's (share_dag.js).
export function devShareHash(header) {
  return createHash('sha256').update(header).digest();
}

// The ledger's mark of a clear-witness verifier.
for (const f of [referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes, devShareHash]) {
  Object.defineProperty(f, CLEAR_WITNESS, { value: true });
}

// The builders with the reference prover of their shape, unless the caller names another.
export const honestQClaim = (o) => build.honestQClaim({ prove: referenceClaimProof, ...o });
export const honestFunding = (o) => build.honestFunding({ prove: referenceClaimProof, ...o });
export const honestQTx = (o) => build.honestQTx({ prove: referenceProof, ...o });
export const honestQReplace = (o) => build.honestQReplace({ prove: referenceProof, ...o });
export const honestQLockTx = (o) => build.honestQLockTx({ prove: referenceLockProof, ...o });
export const honestQReserve = (o) => build.honestQReserve({ prove: referenceReserveProof, ...o });
export const honestQBatch = (o) => build.honestQBatch({ prove: referenceBatchProof, ...o });
export const honestQBatchReplace = (o) => build.honestQBatchReplace({ prove: referenceBatchProof, ...o });
export const attackLockSlots = (tx, witness, breakValues, o = {}) => build.attackLockSlots(tx, witness, breakValues, { prove: referenceLockProof, ...o });

// A developer node on regtest: the reference verifiers, the stand-in proof of work, and a clock
// the test moves ({ ms }). A test may put its own verifier in place of a reference one
// (`verifiers`), its own proofWire, and a smaller verifier memo.
export function devNode({ genesisTimeMs = 1_800_000_000_000n, mempoolBytes, verifiers = {}, proofWire = referenceProofWire, verifyMemo, store, minPrunedWork, checkpoint, shareHash = devShareHash, clock = { ms: genesisTimeMs }, proofsAhead, proofLater, aheadThreads, keepProofs } = {}) {
  const node = new QNode({
    book: QR_REGTEST_BOOK,
    genesis: { id: QR_REGTEST.genesisId, bits: QR_REGTEST.genesisBits, timeMs: genesisTimeMs },
    reserve: RESERVE_REGTEST,
    verifiers: { verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve, ...verifiers },
    proofBytes: referenceProofBytes,
    proofWire,
    shareHash,
    now: () => clock.ms,
    mempoolBytes,
    proofFromWire: referenceProofFromWire,
    ...(verifyMemo === undefined ? {} : { verifyMemo }),
    ...(store === undefined ? {} : { store }),
    ...(minPrunedWork === undefined ? {} : { minPrunedWork }),
    ...(checkpoint === undefined ? {} : { checkpoint }),
    ...(proofsAhead === undefined ? {} : { proofsAhead }),
    ...(proofLater === undefined ? {} : { proofLater }),
    ...(aheadThreads === undefined ? {} : { aheadThreads }),
    ...(keepProofs === undefined ? {} : { keepProofs }),
    name: QR_REGTEST.name,
  });
  return { node, clock };
}
