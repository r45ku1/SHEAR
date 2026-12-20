/**
 * R70 post-quantum genesis hooks.
 *
 * Hash commitments only. They are not the live Pedersen note, the packed
 * range proof, the spend signature, or the ed25519 lock-owner signature.
 * Outputs sit on tx.pq / block.pq. compactTx and encodeHeader do not read
 * that sidecar, and consensusFingerprint does not name it. R14 is the pin.
 */
import { createHash, timingSafeEqual } from 'node:crypto';

export const PQ_NOTESET_DOMAIN = 'shear-pq-noteset-v1';
export const PQ_BLIND_DOMAIN = 'shear-pq-blind-v1';
export const PQ_BLIND_OPEN_DOMAIN = 'shear-pq-blind-open-v1';
export const PQ_LOCK_OWNER_DOMAIN = 'shear-pq-lock-owner-v1';

function sha256(...parts) {
  const h = createHash('sha256');
  for (const p of parts) h.update(p);
  return h.digest();
}

function u32le(n) {
  const b = Buffer.alloc(4);
  b.writeUInt32LE(n >>> 0, 0);
  return b;
}

function u64le(n) {
  let v;
  try {
    v = BigInt(n);
  } catch {
    throw new Error('pq_value');
  }
  if (v < 0n || v > 0xffffffffffffffffn) throw new Error('pq_value');
  const b = Buffer.alloc(8);
  b.writeBigUInt64LE(v, 0);
  return b;
}

function asBytes(x) {
  if (Buffer.isBuffer(x)) return Buffer.from(x);
  if (x instanceof Uint8Array) return Buffer.from(x);
  if (typeof x === 'string') return Buffer.from(x, 'utf8');
  if (x && typeof x === 'object' && x.commit != null) return asBytes(x.commit);
  throw new Error('pq_bytes');
}

function sameBytes(a, b) {
  if (!Buffer.isBuffer(a) || !Buffer.isBuffer(b) || a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

/** Multiset accumulator of note-commitment bytes. Order does not matter. */
export function noteSetHash(notes) {
  if (!Array.isArray(notes)) throw new Error('pq_notes');
  const digests = notes.map((n) => sha256(Buffer.from(PQ_NOTESET_DOMAIN), asBytes(n)));
  digests.sort(Buffer.compare);
  const h = createHash('sha256');
  h.update(PQ_NOTESET_DOMAIN);
  h.update(u32le(digests.length));
  for (const d of digests) {
    h.update(u32le(d.length));
    h.update(d);
  }
  return h.digest();
}

/** Blind and commitment derived only from the hash input and the value. */
export function hashDerivedBlind(input, value) {
  const blind = sha256(Buffer.from(PQ_BLIND_DOMAIN), asBytes(input));
  const commitment = sha256(Buffer.from(PQ_BLIND_OPEN_DOMAIN), blind, u64le(value));
  return { blind, commitment };
}

export function blindOpens(commitment, input, value) {
  let got;
  try {
    got = hashDerivedBlind(input, value).commitment;
  } catch {
    return false;
  }
  return sameBytes(Buffer.isBuffer(commitment) ? commitment : Buffer.from(commitment), got);
}

/** 32-byte commitment to the lock owner. The raw owner is not in the digest. */
export function lockOwnerCommit(owner) {
  const raw = asBytes(owner);
  if (raw.length < 32) throw new Error('pq_owner');
  return sha256(Buffer.from(PQ_LOCK_OWNER_DOMAIN), raw);
}

export function lockOwnerOpens(commitment, owner) {
  let got;
  try {
    got = lockOwnerCommit(owner);
  } catch {
    return false;
  }
  return sameBytes(Buffer.isBuffer(commitment) ? commitment : Buffer.from(commitment), got);
}

export function pqTxSidecar(tx) {
  const notes = [];
  for (const v of tx?.vin || []) if (v?.commit != null) notes.push(v.commit);
  for (const o of tx?.vout || []) if (o?.commit != null) notes.push(o.commit);
  const blinds = [];
  for (const o of tx?.vout || []) {
    if (o?.commit == null) continue;
    blinds.push(hashDerivedBlind(o.commit, o.value ?? 0).commitment);
  }
  return {
    noteSet: noteSetHash(notes),
    blinds,
    lockOwner: String(tx?.kind || '') === 'lock' && tx?.owner != null ? lockOwnerCommit(tx.owner) : null,
  };
}

/** Copy of tx with tx.pq set. Does not write the original. */
export function withPqSidecar(tx) {
  return { ...tx, pq: pqTxSidecar(tx) };
}
