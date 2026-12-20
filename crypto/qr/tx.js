// Quantum-resistant coin rules: the transaction core and the spend statement
// (docs/qr/QR-DESIGN.md, sections 5 and 8). Shape is uniform: 2 inputs, 2 outputs.
import { H, need48, u64le, U64_MAX, DIGEST_LEN } from './suite.js';
import { nullifierKey, ownerTag, noteCommit, nullifier, outputRho } from './note.js';
import { pathRoot } from './tree.js';
import { isShe, ctHash } from './params.js';

export const QTX_MAGIC = Buffer.from('QTX1', 'ascii');
export const QTX_CORE_LEN = 4 + 5 * DIGEST_LEN + 8;
export const QTX_INPUTS = 2;
export const QTX_OUTPUTS = 2;

function pair(list, what) {
  if (!Array.isArray(list) || list.length !== 2) throw new Error(`qr_tx_shape:${what}`);
  return list;
}

// The bytes every node keeps forever: magic, anchor, two nullifiers, two commitments, fee.
export function encodeCore(tx) {
  const nfs = pair(tx.nfs, 'nfs');
  const cms = pair(tx.cms, 'cms');
  const out = Buffer.concat([
    QTX_MAGIC,
    need48(tx.anchor, 'anchor'),
    need48(nfs[0], 'nf0'),
    need48(nfs[1], 'nf1'),
    need48(cms[0], 'cm0'),
    need48(cms[1], 'cm1'),
    u64le(tx.fee, 'fee'),
  ]);
  if (out.length !== QTX_CORE_LEN) throw new Error('qr_tx_core_len');
  return out;
}

export function decodeCore(buf) {
  if (!Buffer.isBuffer(buf) || buf.length !== QTX_CORE_LEN) throw new Error('qr_tx_core_len');
  if (!buf.subarray(0, 4).equals(QTX_MAGIC)) throw new Error('qr_tx_magic');
  const at = (i) => Buffer.from(buf.subarray(4 + DIGEST_LEN * i, 4 + DIGEST_LEN * (i + 1)));
  return { anchor: at(0), nfs: [at(1), at(2)], cms: [at(3), at(4)], fee: buf.readBigUInt64LE(QTX_CORE_LEN - 8) };
}

// The bytes a transaction adds to a block: its core, both delivery ciphertexts and its proof.
// proofBytes(proof) gives the proof's wire length; a proof is a byte string unless the verifier
// says otherwise. Returns null when a part has no length, so the caller refuses the transaction.
export const byteLength = (b) => (Buffer.isBuffer(b) ? b.length : null);
export function txBytes(tx, proofBytes = byteLength) {
  if (tx?.kind !== undefined) return null;
  const parts = [...(Array.isArray(tx?.cts) ? tx.cts.map(byteLength) : [null]), proofBytes(tx?.proof)];
  if (parts.some((n) => !Number.isSafeInteger(n) || n < 0)) return null;
  return parts.reduce((n, p) => n + p, QTX_CORE_LEN);
}

// What the spend proof is bound to: the core, both delivery ciphertexts and the book (network
// and genesis), not the proof itself.
export function txDigest(tx, book) {
  const cts = pair(tx.cts, 'cts');
  for (const c of cts) if (!Buffer.isBuffer(c)) throw new Error('qr_tx_ct');
  return H('tx', encodeCore(tx), ctHash(cts[0]), ctHash(cts[1]), need48(book, 'book'));
}

// The public half of the statement, as the verifier derives it from a transaction.
export function publicInputs(tx, book) {
  const { anchor, nfs, cms, fee } = decodeCore(encodeCore(tx));
  return { anchor, nfs, cms, fee, digest: txDigest(tx, book), rhos: [outputRho(nfs[0], nfs[1], 0), outputRho(nfs[0], nfs[1], 1)] };
}

export function value64(v) {
  return typeof v === 'bigint' && v >= 0n && v <= U64_MAX;
}

// One input of a statement: a note the prover owns under the anchor (or a dummy of value 0) that
// shows its nullifier. Returns { value } or { reason }.
export function inputHolds(anchor, nf, w) {
  if (!value64(w.value)) return { reason: 'range' };
  if (!isShe(w.asset)) return { reason: 'asset' };
  const nk = nullifierKey(w.sk);
  const cm = noteCommit({ value: w.value, asset: w.asset, addr: ownerTag(nk, w.d), rho: w.rho, r: w.r });
  if (w.dummy === true) {
    if (w.value !== 0n) return { reason: 'dummy_value' };
  } else if (!pathRoot(cm, w.index, w.siblings).equals(anchor)) {
    return { reason: 'membership' };
  }
  if (!nullifier(nk, w.rho).equals(nf)) return { reason: 'nullifier' };
  return { value: w.value };
}

// The input half of a statement, the same for a spend and a Reserve lock transaction: two
// inputs under one anchor. Returns { sum } or { reason }.
export function inputsHold(pub, inputs) {
  if (!Array.isArray(inputs) || inputs.length !== QTX_INPUTS) return { reason: 'witness_shape' };
  let sum = 0n;
  for (let i = 0; i < QTX_INPUTS; i++) {
    const one = inputHolds(pub.anchor, pub.nfs[i], inputs[i]);
    if (one.reason) return one;
    sum += one.value;
  }
  return { sum };
}

// The relation the zero-knowledge spend proof must prove, checked here in the clear.
// This is the specification the prover circuit is tested against. It is not a proof:
// it needs the secrets, so it never runs on a network book.
export function statementHolds(pub, wit) {
  const fail = (reason) => ({ ok: false, reason });
  try {
    if (!wit || !Array.isArray(wit.outputs) || wit.outputs.length !== QTX_OUTPUTS) return fail('witness_shape');
    const ins = inputsHold(pub, wit.inputs);
    if (ins.reason) return fail(ins.reason);
    const sumIn = ins.sum;
    let sumOut = 0n;
    for (let i = 0; i < QTX_OUTPUTS; i++) {
      const w = wit.outputs[i];
      if (!value64(w.value)) return fail('range');
      if (!isShe(w.asset)) return fail('asset');
      const cm = noteCommit({ value: w.value, asset: w.asset, addr: w.addr, rho: pub.rhos[i], r: w.r });
      if (!cm.equals(pub.cms[i])) return fail('output_commit');
      sumOut += w.value;
    }
    if (!value64(pub.fee)) return fail('range');
    if (sumIn !== sumOut + pub.fee) return fail('balance');
    return { ok: true };
  } catch {
    return fail('witness_malformed');
  }
}
