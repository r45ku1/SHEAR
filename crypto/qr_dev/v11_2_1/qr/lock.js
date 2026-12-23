// Quantum-resistant coin rules: the Reserve lock transaction (owner ruling Q11, shape L1;
// whitepaper section 10). A second fixed shape beside the 2-in 2-out spend, used only to lock:
// 2 inputs, 16 lock slots and one change note. A real slot holds exactly one lock unit (pi SHE or
// 5.17 SHE, params.js); an unused slot is a dummy of value 0. Every lock transaction has the same
// shape and size, so only the public unit and lock count tell one from another (the number of
// live locks is public, whitepaper section 11).
import { H, need48, need32, u64le, DIGEST_LEN } from './suite.js';
import { noteCommit } from './note.js';
import { inputsHold, value64, byteLength } from './tx.js';
import { lockUnitRho, isShe, ctHash } from './params.js';

export const QLOCK_KIND = 'lock';
export const QLOCK_SLOTS = 16;
export const QLOCK_MAGIC = Buffer.from('QLK1', 'ascii');
// magic, anchor, two nullifiers, 16 lock commitments, the change commitment, fee, lock count, unit.
export const QLOCK_CORE_LEN = 4 + (3 + QLOCK_SLOTS + 1) * DIGEST_LEN + 8 + 1 + 1;
// The index that names the change note among a lock transaction's outputs.
export const QLOCK_CHANGE_INDEX = QLOCK_SLOTS;

// A lock commitment has its own domain, so a lock is never a money note and cannot be spent as one.
export function lockCommit({ value, addr, rho, r }) {
  return H('lockCm', u64le(value, 'value'), need48(addr, 'addr'), need48(rho, 'rho'), need32(r, 'r'));
}

// rho of lock slot j (0 to 15) or of the change note (16): public, and unique because nullifiers
// are unique on the chain. Its own domain keeps it apart from the rho of a spend's outputs.
export function lockOutputRho(nf0, nf1, j) {
  if (!Number.isInteger(j) || j < 0 || j > QLOCK_CHANGE_INDEX) throw new Error('qr_output_index');
  return H('lockRho', need48(nf0, 'nf0'), need48(nf1, 'nf1'), Buffer.from([j]));
}

// Wallet-only; no chain rule and no proof reads it. The blinding a wallet gives a lock
// commitment of its own: fixed by its nullifier key and the commitment's rho (which is public
// and unique). Any 32 bytes satisfy the lock statement; a wallet that uses these finds its locks
// again from its seed alone, on a chain it reads for the first time: it tries each lock
// commitment a block shows against the one its own key would have made there. To anyone without
// the nullifier key they are random bytes.
export function lockBlind(nk, rho) {
  return H('lockBlind', need48(nk, 'nk'), need48(rho, 'rho')).subarray(0, 32);
}

function shape(tx) {
  if (!tx || tx.kind !== QLOCK_KIND) throw new Error('qr_tx_kind');
  if (!Array.isArray(tx.nfs) || tx.nfs.length !== 2) throw new Error('qr_tx_shape:nfs');
  if (!Array.isArray(tx.lockCms) || tx.lockCms.length !== QLOCK_SLOTS) throw new Error('qr_tx_shape:lockCms');
  if (!Number.isInteger(tx.locks) || tx.locks < 1 || tx.locks > QLOCK_SLOTS) throw new Error('qr_lock_count');
  lockUnitRho(tx.unit);
  return tx;
}

// The bytes every node keeps forever.
export function encodeLockCore(tx) {
  shape(tx);
  const out = Buffer.concat([
    QLOCK_MAGIC,
    need48(tx.anchor, 'anchor'),
    need48(tx.nfs[0], 'nf0'),
    need48(tx.nfs[1], 'nf1'),
    ...tx.lockCms.map((c) => need48(c, 'lockCm')),
    need48(tx.changeCm, 'changeCm'),
    u64le(tx.fee, 'fee'),
    Buffer.from([tx.locks]),
    Buffer.from([tx.unit]),
  ]);
  if (out.length !== QLOCK_CORE_LEN) throw new Error('qr_tx_core_len');
  return out;
}

export function decodeLockCore(buf) {
  if (!Buffer.isBuffer(buf) || buf.length !== QLOCK_CORE_LEN) throw new Error('qr_tx_core_len');
  if (!buf.subarray(0, 4).equals(QLOCK_MAGIC)) throw new Error('qr_tx_magic');
  const at = (i) => Buffer.from(buf.subarray(4 + DIGEST_LEN * i, 4 + DIGEST_LEN * (i + 1)));
  const tx = {
    kind: QLOCK_KIND,
    anchor: at(0),
    nfs: [at(1), at(2)],
    lockCms: Array.from({ length: QLOCK_SLOTS }, (_, j) => at(3 + j)),
    changeCm: at(3 + QLOCK_SLOTS),
    fee: buf.readBigUInt64LE(QLOCK_CORE_LEN - 10),
    locks: buf[QLOCK_CORE_LEN - 2],
    unit: buf[QLOCK_CORE_LEN - 1],
  };
  return shape(tx);
}

// The bytes a lock transaction adds to a block; null when a part has no length or it is not a
// lock transaction, so the caller refuses it.
export function lockTxBytes(tx, proofBytes = byteLength) {
  if (tx?.kind !== QLOCK_KIND) return null;
  const parts = [...(Array.isArray(tx.cts) ? tx.cts.map(byteLength) : [null]), proofBytes(tx.proof)];
  if (parts.some((n) => !Number.isSafeInteger(n) || n < 0)) return null;
  return parts.reduce((n, p) => n + p, QLOCK_CORE_LEN);
}

// What the lock proof is bound to: the core, both delivery ciphertexts (the change note and the
// holder's own record of its locks) and the book.
export function lockTxDigest(tx, book) {
  if (!Array.isArray(tx.cts) || tx.cts.length !== 2) throw new Error('qr_tx_shape:cts');
  for (const c of tx.cts) if (!Buffer.isBuffer(c)) throw new Error('qr_tx_ct');
  return H('lockTx', encodeLockCore(tx), ctHash(tx.cts[0]), ctHash(tx.cts[1]), need48(book, 'book'));
}

// The public half of the lock statement, as the verifier derives it from a transaction.
export function lockPublicInputs(tx, book) {
  const { anchor, nfs, lockCms, changeCm, fee, locks, unit } = decodeLockCore(encodeLockCore(tx));
  const unitRho = lockUnitRho(unit);
  return {
    anchor,
    nfs,
    lockCms,
    changeCm,
    fee,
    locks,
    unit,
    unitRho,
    locked: BigInt(locks) * unitRho,
    digest: lockTxDigest(tx, book),
    lockRhos: lockCms.map((_, j) => lockOutputRho(nfs[0], nfs[1], j)),
    changeRho: lockOutputRho(nfs[0], nfs[1], QLOCK_CHANGE_INDEX),
  };
}

// The relation the zero-knowledge lock proof must prove, checked here in the clear. Like
// statementHolds it is the specification the circuit is tested against; it needs the secrets.
export function lockStatementHolds(pub, wit) {
  const fail = (reason) => ({ ok: false, reason });
  try {
    if (!wit || !Array.isArray(wit.slots) || wit.slots.length !== QLOCK_SLOTS || !wit.change) return fail('witness_shape');
    const ins = inputsHold(pub, wit.inputs);
    if (ins.reason) return fail(ins.reason);
    let locked = 0n;
    for (let j = 0; j < QLOCK_SLOTS; j++) {
      const w = wit.slots[j];
      if (w.value !== 0n && w.value !== pub.unitRho) return fail('lock_size');
      if (!lockCommit({ value: w.value, addr: w.addr, rho: pub.lockRhos[j], r: w.r }).equals(pub.lockCms[j])) return fail('lock_commit');
      locked += w.value;
    }
    if (locked !== pub.locked || pub.locked !== BigInt(pub.locks) * pub.unitRho) return fail('lock_count');
    const c = wit.change;
    if (!value64(c.value)) return fail('range');
    if (!isShe(c.asset)) return fail('asset');
    if (!noteCommit({ value: c.value, asset: c.asset, addr: c.addr, rho: pub.changeRho, r: c.r }).equals(pub.changeCm)) return fail('output_commit');
    if (!value64(pub.fee)) return fail('range');
    if (ins.sum !== locked + c.value + pub.fee) return fail('balance');
    return { ok: true };
  } catch {
    return fail('witness_malformed');
  }
}
