// Quantum-resistant coin rules: the private Reserve transaction (docs/qr/QR-DESIGN.md section
// 25; whitepaper section 10). One shape for the three things a lock can do: be withdrawn, claim
// the locked return of one period, cast a ballot.
//
// A lock's state is a leaf of the lock tree. Every action spends that leaf by showing its
// nullifier. A claim or a vote puts a fresh leaf for the same lock back (a vote's names the
// epoch its ballot takes effect in as the lock's unlock epoch); a withdrawal does not,
// so a withdrawn lock has no unspent leaf and nothing can be proven for it again.
//
// Shape: one lock leaf in, one note in (real, or a dummy of value 0), at most one lock leaf out,
// one note out. The chain mints `mint` into the note: the lock's unit for a withdrawal, the
// period's locked return for a claim, nothing for a vote (the note in pays the vote's levy).
import { H, need48, need32, u64le, DIGEST_LEN } from './suite.js';
import { nullifierKey, ownerTag, noteCommit } from './note.js';
import { pathRoot } from './tree.js';
import { inputHolds, value64, byteLength } from './tx.js';
import { lockCommit } from './lock.js';
import { RESERVE_LOCK_UNITS, lockUnitRho, isShe, ctHash } from './params.js';

export const QRESERVE_KIND = 'reserve';
export const QRESERVE_MAGIC = Buffer.from('QRV1', 'ascii');
// The actions, by the byte the core carries. Index 0 is no action.
export const QRESERVE_MODES = Object.freeze([null, 'withdraw', 'claim', 'vote']);
// A ballot's choice, by the byte the core carries. Index 0 is no ballot.
export const QRESERVE_CHOICES = Object.freeze([null, 'up', 'hold', 'down']);
// magic, lock anchor, note anchor, lock nullifier, note nullifier, new leaf, note commitment,
// ballot tag, fee, number (an epoch or a period), mode, unit, choice.
export const QRESERVE_CORE_LEN = 4 + 7 * DIGEST_LEN + 8 + 8 + 3;
// The unit byte of an action that does not show its unit.
export const UNIT_HIDDEN = 255;

const ZERO = Buffer.alloc(DIGEST_LEN);
const isZero = (b) => b.equals(ZERO);

// A leaf of the lock tree: the lock's commitment, its id (the commitment it was first made
// with), the first epoch it may be withdrawn in (the one after the lock was made, or, once the
// lock has voted, the epoch its ballot's result takes effect in, where that is later), and the
// next period it may claim.
export function lockLeaf(cm, id, unlock, next) {
  return H('lockLeaf', need48(cm, 'lockCm'), need48(id, 'lock_id'), u64le(unlock, 'unlock'), u64le(next, 'next'));
}

// The leaf the chain makes for a slot of a lock transaction mined at a height whose terms are
// { unlock, next } (reserve.js lockTerms). Its id is its own first commitment.
export function firstLockLeaf(cm, { unlock, next }) {
  return lockLeaf(cm, cm, unlock, next);
}

// Fixed by the nullifier key and the rho of the leaf's commitment. Its own domain and its own
// spent set: a lock nullifier is never a note nullifier.
export function lockNullifier(nk, rho) {
  return H('lockNf', need48(nk, 'nk'), need48(rho, 'rho'));
}

// rho of what an action makes: 0 the lock's new commitment, 1 the note. Public, and unique
// because lock nullifiers are unique on the chain.
export function reserveRho(lockNf, noteNf, i) {
  if (i !== 0 && i !== 1) throw new Error('qr_output_index');
  return H('rsvRho', need48(lockNf, 'lockNf'), need48(noteNf, 'noteNf'), Buffer.from([i]));
}

// A tag a lock has on one ballot: fixed by the owner's spend secret, the lock's id and the
// number the ballot's votes name (the epoch its result takes effect in; C-1014). It links a
// lock's ballots under that tag to each other and to nothing else: not to the lock, not to its
// tag on another ballot.
// A lock of pi SHE has one tag on a ballot. A lock of 5.17 SHE has two, and each counts one
// vote (Owner ruling C-1125: pi SHE is one vote and 5.17 SHE is two, and a vote shows nothing
// of its lock's size). `second`: the second tag, the same three under a domain of its own, so
// the two are as far apart as any two tags: no one can tell that two ballots are one lock's,
// nor which of a ballot's tags are second ones.
export function ballotTag(sk, id, epoch, second = false) {
  return H(second ? 'ballotTag2' : 'ballotTag', need48(sk, 'sk'), need48(id, 'lock_id'), u64le(epoch, 'epoch'));
}
// Is `tag` the second tag of this lock on the ballot of `epoch`? (For a prover: the circuit is
// told which of the two it is to show.)
export function isSecondBallotTag(sk, id, epoch, tag) {
  return ballotTag(sk, id, epoch, true).equals(tag);
}

function shape(tx) {
  if (!tx || tx.kind !== QRESERVE_KIND) throw new Error('qr_tx_kind');
  const mode = QRESERVE_MODES.indexOf(tx.mode);
  if (mode < 1) throw new Error('qr_reserve_mode');
  for (const k of ['lockAnchor', 'noteAnchor', 'lockNf', 'noteNf', 'newLeaf', 'cm', 'tag']) need48(tx[k], k);
  if (typeof tx.num !== 'bigint') throw new Error('qr_reserve_num');
  if (tx.mode === 'withdraw') {
    // A withdrawal shows its unit, leaves no leaf and carries no ballot.
    lockUnitRho(tx.unit);
    if (!isZero(tx.newLeaf)) throw new Error('qr_reserve_leaf');
    if (!isZero(tx.tag) || tx.choice !== 0) throw new Error('qr_reserve_ballot');
  } else if (tx.mode === 'claim') {
    // A claim shows its unit, puts the lock back as a new leaf and carries no ballot.
    lockUnitRho(tx.unit);
    if (isZero(tx.newLeaf)) throw new Error('qr_reserve_leaf');
    if (!isZero(tx.tag) || tx.choice !== 0) throw new Error('qr_reserve_ballot');
  } else {
    // A vote does not show its unit, puts the lock back as a new leaf and carries one ballot.
    if (tx.unit !== UNIT_HIDDEN) throw new Error('qr_lock_unit');
    if (isZero(tx.newLeaf)) throw new Error('qr_reserve_leaf');
    if (isZero(tx.tag) || ![1, 2, 3].includes(tx.choice)) throw new Error('qr_reserve_ballot');
  }
  return mode;
}

// The bytes every node keeps forever.
export function encodeReserveCore(tx) {
  const mode = shape(tx);
  const out = Buffer.concat([
    QRESERVE_MAGIC,
    tx.lockAnchor, tx.noteAnchor, tx.lockNf, tx.noteNf, tx.newLeaf, tx.cm, tx.tag,
    u64le(tx.fee, 'fee'),
    u64le(tx.num, 'num'),
    Buffer.from([mode, tx.unit, tx.choice]),
  ]);
  if (out.length !== QRESERVE_CORE_LEN) throw new Error('qr_tx_core_len');
  return out;
}

export function decodeReserveCore(buf) {
  if (!Buffer.isBuffer(buf) || buf.length !== QRESERVE_CORE_LEN) throw new Error('qr_tx_core_len');
  if (!buf.subarray(0, 4).equals(QRESERVE_MAGIC)) throw new Error('qr_tx_magic');
  const at = (i) => Buffer.from(buf.subarray(4 + DIGEST_LEN * i, 4 + DIGEST_LEN * (i + 1)));
  const tail = 4 + 7 * DIGEST_LEN;
  const tx = {
    kind: QRESERVE_KIND,
    mode: QRESERVE_MODES[buf[tail + 16]] ?? undefined,
    lockAnchor: at(0),
    noteAnchor: at(1),
    lockNf: at(2),
    noteNf: at(3),
    newLeaf: at(4),
    cm: at(5),
    tag: at(6),
    fee: buf.readBigUInt64LE(tail),
    num: buf.readBigUInt64LE(tail + 8),
    unit: buf[tail + 17],
    choice: buf[tail + 18],
  };
  shape(tx);
  return tx;
}

// The bytes a Reserve transaction adds to a block: its core, the note's delivery ciphertext and
// its proof. Null when a part has no length or it is not a Reserve transaction.
export function reserveTxBytes(tx, proofBytes = byteLength) {
  if (tx?.kind !== QRESERVE_KIND) return null;
  const parts = [byteLength(tx.ct), proofBytes(tx.proof)];
  if (parts.some((n) => !Number.isSafeInteger(n) || n < 0)) return null;
  return parts.reduce((n, p) => n + p, QRESERVE_CORE_LEN);
}

// What the proof is bound to: the core, the delivery ciphertext and the book.
export function reserveTxDigest(tx, book) {
  if (!Buffer.isBuffer(tx.ct)) throw new Error('qr_tx_ct');
  return H('rsvTx', encodeReserveCore(tx), ctHash(tx.ct), need48(book, 'book'));
}

// The public half of the statement, as the verifier derives it from a transaction. `mint` is
// not in the transaction: the chain works it out from the action, the unit and its own state.
export function reservePublicInputs(tx, book, mint) {
  const core = decodeReserveCore(encodeReserveCore(tx));
  if (!value64(mint)) throw new Error('qr_reserve_mint');
  const { kind: _, ...fields } = core;
  return {
    reserve: true,
    ...fields,
    unitRho: core.unit === UNIT_HIDDEN ? 0n : lockUnitRho(core.unit),
    mint,
    digest: reserveTxDigest(tx, book),
    lockRho: reserveRho(core.lockNf, core.noteNf, 0),
    rho: reserveRho(core.lockNf, core.noteNf, 1),
    // Both nullifiers, for the block's own repeat check (ledger.js).
    nfs: [core.noteNf, core.lockNf],
  };
}

// The relation the zero-knowledge proof must prove, checked here in the clear. Like
// statementHolds it is the specification the circuit is tested against; it needs the secrets.
// wit: { lock: { sk, d, value, rho, r, id, unlock, next, index, siblings }, note: an input as a
// spend has it (tx.js), out: { addr, value, asset, r }, and for an action that puts the lock
// back, leaf: { r }, the blinding of its new commitment }.
export function reserveStatementHolds(pub, wit) {
  const fail = (reason) => ({ ok: false, reason });
  try {
    if (!wit || !wit.lock || !wit.note || !wit.out) return fail('witness_shape');
    const k = wit.lock;
    // The lock: a leaf the prover owns under the lock anchor, and its nullifier.
    const nk = nullifierKey(k.sk);
    const addr = ownerTag(nk, k.d);
    const leaf = lockLeaf(lockCommit({ value: k.value, addr, rho: k.rho, r: k.r }), k.id, k.unlock, k.next);
    if (!pathRoot(leaf, k.index, k.siblings).equals(pub.lockAnchor)) return fail('lock_membership');
    if (!lockNullifier(nk, k.rho).equals(pub.lockNf)) return fail('lock_nullifier');
    // An unused slot of a lock transaction holds 0 and can do nothing.
    if (!RESERVE_LOCK_UNITS.includes(k.value)) return fail('lock_size');
    if (pub.unit !== UNIT_HIDDEN && k.value !== pub.unitRho) return fail('lock_unit');
    // The note in: one the prover owns under the note anchor, or a dummy of value 0.
    const note = inputHolds(pub.noteAnchor, pub.noteNf, wit.note);
    if (note.reason) return fail(note.reason);
    // The leaf an action puts back is the same lock (value, owner, id) under a fresh
    // commitment; `next` is the period it names and `unlock` the first epoch it may leave in.
    const putBack = (next, unlock = k.unlock) => {
      if (!wit.leaf) return 'witness_shape';
      const cm = lockCommit({ value: k.value, addr, rho: pub.lockRho, r: wit.leaf.r });
      return lockLeaf(cm, k.id, unlock, next).equals(pub.newLeaf) ? null : 'lock_leaf';
    };
    let bad = null;
    if (pub.mode === 'withdraw') {
      // A lock unlocks at the end of the epoch it was made in.
      if (k.unlock > pub.num) return fail('lock_locked');
    } else if (pub.mode === 'claim') {
      // The period claimed is the one the leaf names: each period once, in order. The claim
      // does not show it. It shows an ended period (the chain checks that), and the proof shows
      // the lock's own period is in the same epoch and not after it. The leaf put back names
      // the period after.
      if (k.next / 16n !== pub.num / 16n || k.next > pub.num) return fail('claim_period');
      bad = putBack(k.next + 1n);
    } else if (pub.mode === 'vote') {
      // A vote names the epoch its ballot's result takes effect in (the one after the ballot's
      // own; ledger.js), so a lock votes from the epoch it was made in, and not before.
      if (k.unlock > pub.num) return fail('lock_locked');
      // The tag is one the lock has for this ballot: its first, or, where the lock is of the
      // larger unit, its second. Which of the two, and so the lock's size, stays hidden. The
      // lock goes back with the named epoch as its unlock epoch (never before the one it had:
      // the check above): a lock that has voted cannot be withdrawn until that ballot has
      // closed, so its unit cannot be locked again and vote twice on one ballot (Owner ruling
      // C-1223 P2; Technical Paper section 10). The period it may claim next is unchanged.
      const first = ballotTag(k.sk, k.id, pub.num).equals(pub.tag);
      const second = !first && k.value === RESERVE_LOCK_UNITS[1] && ballotTag(k.sk, k.id, pub.num, true).equals(pub.tag);
      if (!first && !second) return fail('ballot_tag');
      bad = putBack(k.next, pub.num);
    } else {
      return fail('reserve_mode');
    }
    if (bad) return fail(bad);
    // The note out, and note in + minted = note out + fee over the integers.
    const o = wit.out;
    if (!value64(o.value) || !value64(pub.fee) || !value64(pub.mint)) return fail('range');
    if (!isShe(o.asset)) return fail('asset');
    if (!noteCommit({ value: o.value, asset: o.asset, addr: o.addr, rho: pub.rho, r: need32(o.r, 'r') }).equals(pub.cm)) return fail('output_commit');
    if (note.value + pub.mint !== o.value + pub.fee) return fail('balance');
    return { ok: true };
  } catch {
    return fail('witness_malformed');
  }
}
