// Quantum-resistant coin rules: the spend circuit's input file (docs/qr/QR-DESIGN.md, section 5).
// The wallet builds a transaction with the shared builder kit; this turns the transaction and its
// witness into the named inputs of the spend circuit in crypto/native/qr/noir. No field is made
// up here: every value comes from the built transaction or its witness.
import { TREE_DEPTH } from './tree.js';
import { publicInputs } from './tx.js';
import { lockPublicInputs } from './lock.js';
import { batchDigest } from './batch.js';
import { claimPublicInputs } from './dins.js';
import { reservePublicInputs, isSecondBallotTag } from './reserve_tx.js';
import { RESERVE_LOCK_UNITS } from './params.js';
import { DIGEST_LEN } from './suite.js';

const bytes = (b) => [...b];
const buf = (a) => Buffer.from(a);

function inputRows(inputs) {
  return inputs.map((w) => {
    const dummy = w.dummy === true;
    const index = dummy ? 0 : w.index;
    return {
      sk: bytes(w.sk),
      d: bytes(w.d),
      value: w.value.toString(),
      asset: bytes(w.asset),
      rho: bytes(w.rho),
      r: bytes(w.r),
      index_bits: Array.from({ length: TREE_DEPTH }, (_, l) => Math.floor(index / 2 ** l) % 2 === 1),
      // A dummy input has no place in the tree; its path is all zero and is not checked.
      siblings: dummy ? Array.from({ length: TREE_DEPTH }, () => new Array(DIGEST_LEN).fill(0)) : w.siblings.map(bytes),
      dummy,
    };
  });
}

const outputRow = (w) => ({ addr: bytes(w.addr), value: w.value.toString(), asset: bytes(w.asset), r: bytes(w.r) });
// A lock slot is a lock, not a note: it has no asset tag.
const slotRow = (w) => ({ addr: bytes(w.addr), value: w.value.toString(), r: bytes(w.r) });

// The public half of each circuit's input file, from the public inputs alone: what a verifier
// writes. A node's verifier is handed the public inputs the ledger worked out, never a witness.
export function spendCircuitPublic(pub) {
  return {
    anchor: bytes(pub.anchor),
    nfs: pub.nfs.map(bytes),
    cms: pub.cms.map(bytes),
    rhos: pub.rhos.map(bytes),
    fee: pub.fee.toString(),
    digest: bytes(pub.digest),
  };
}

export function spendCircuitInputs(tx, witness, book) {
  return {
    ...spendCircuitPublic(publicInputs(tx, book)),
    ...(witness ? { inputs: inputRows(witness.inputs), outputs: witness.outputs.map(outputRow) } : {}),
  };
}

export function batchCircuitPublic(pub) {
  return { shape: 'batch', digest: bytes(pub.digest), spends: pub.spends.map(spendCircuitPublic) };
}

// A wallet's batch of spends under one proof (crypto/qr/batch.js). `shape` selects the batch
// circuit: one spend statement per entry of `spends`, and `digest` is the batch digest the proof
// is bound to. With no witnesses it is the public half a verifier writes.
export function batchCircuitInputs(batch, witnesses, book) {
  return {
    shape: 'batch',
    digest: bytes(batchDigest(batch.txs, book)),
    spends: batch.txs.map((tx, i) => spendCircuitInputs(tx, witnesses ? witnesses[i] : null, book)),
  };
}

// The same for a Reserve lock transaction (crypto/qr/lock.js). `shape` selects the lock circuit.
// The public half is everything but inputs, slots and change; a verifier writes only that half.
export function lockCircuitInputs(tx, witness, book) {
  return {
    ...lockCircuitPublic(lockPublicInputs(tx, book)),
    ...(witness ? { inputs: inputRows(witness.inputs), slots: witness.slots.map(slotRow), change: outputRow(witness.change) } : {}),
  };
}

export function lockCircuitPublic(pub) {
  return {
    shape: 'lock',
    anchor: bytes(pub.anchor),
    nfs: pub.nfs.map(bytes),
    lock_cms: pub.lockCms.map(bytes),
    change_cm: bytes(pub.changeCm),
    lock_rhos: pub.lockRhos.map(bytes),
    change_rho: bytes(pub.changeRho),
    fee: pub.fee.toString(),
    locked: pub.locked.toString(),
    unit: pub.unitRho.toString(),
    digest: bytes(pub.digest),
  };
}

// The same for a DINS claim (crypto/qr/dins.js). `shape` selects the claim circuit.
export function claimCircuitInputs(tx, witness, book) {
  const pub = claimPublicInputs(tx, book);
  const slot = (w) => {
    const dummy = w.dummy === true;
    const index = dummy ? 0 : w.index;
    return {
      cks: bytes(w.cks),
      s: bytes(w.s),
      amount: w.amount.toString(),
      index_bits: Array.from({ length: TREE_DEPTH }, (_, l) => Math.floor(index / 2 ** l) % 2 === 1),
      siblings: dummy ? Array.from({ length: TREE_DEPTH }, () => new Array(DIGEST_LEN).fill(0)) : w.siblings.map(bytes),
      dummy,
    };
  };
  return {
    ...claimCircuitPublic(pub),
    ...(witness ? { slots: witness.slots.map(slot), output: outputRow(witness.output) } : {}),
  };
}

export function claimCircuitPublic(pub) {
  return {
    shape: 'claim',
    anchor: bytes(pub.anchor),
    nfs: pub.nfs.map(bytes),
    cm: bytes(pub.cm),
    rho: bytes(pub.rho),
    fee: pub.fee.toString(),
    digest: bytes(pub.digest),
  };
}

// The same for a private Reserve transaction (crypto/qr/reserve_tx.js). `shape` selects the
// Reserve circuit of its action. `mint` is what the chain mints for the action; the verifier works it out
// from its own state, it is not in the transaction.
export function reserveCircuitInputs(tx, witness, book, mint) {
  const pub = reservePublicInputs(tx, book, mint);
  const lockRow = (w) => ({
    sk: bytes(w.sk),
    d: bytes(w.d),
    value: w.value.toString(),
    rho: bytes(w.rho),
    r: bytes(w.r),
    id: bytes(w.id),
    unlock: w.unlock.toString(),
    next: w.next.toString(),
    index_bits: Array.from({ length: TREE_DEPTH }, (_, l) => Math.floor(w.index / 2 ** l) % 2 === 1),
    siblings: w.siblings.map(bytes),
    // Which unit the lock is of, for an action that does not show it.
    big: w.value === RESERVE_LOCK_UNITS[1],
    // Which of the lock's tags a vote shows: its second, where it is that one.
    second: pub.mode === 'vote' && isSecondBallotTag(w.sk, w.id, pub.num, pub.tag),
  });
  return {
    ...reserveCircuitPublic(pub),
    ...(witness ? { lock: lockRow(witness.lock), note: inputRows([witness.note])[0], out: outputRow(witness.out) } : {}),
    ...(witness?.leaf ? { leaf: { r: bytes(witness.leaf.r) } } : {}),
  };
}

export function reserveCircuitPublic(pub) {
  return {
    shape: `reserve-${pub.mode}`,
    lock_anchor: bytes(pub.lockAnchor),
    note_anchor: bytes(pub.noteAnchor),
    lock_nf: bytes(pub.lockNf),
    note_nf: bytes(pub.noteNf),
    cm: bytes(pub.cm),
    rho: bytes(pub.rho),
    fee: pub.fee.toString(),
    num: pub.num.toString(),
    // A vote does not show its unit.
    ...(pub.mode !== 'vote' ? { unit: pub.unitRho.toString() } : {}),
    mint: pub.mint.toString(),
    digest: bytes(pub.digest),
    // An action that puts the lock back: the new leaf and the rho of its commitment.
    ...(pub.mode !== 'withdraw' ? { new_leaf: bytes(pub.newLeaf), lock_rho: bytes(pub.lockRho) } : {}),
    // A vote: the ballot tag. The choice is bound by the digest alone.
    ...(pub.mode === 'vote' ? { tag: bytes(pub.tag) } : {}),
  };
}

// The inverse, for tests: the public half and the witness as statementHolds reads them.
export function readCircuitInputs(inputs) {
  const pub = {
    anchor: buf(inputs.anchor),
    nfs: inputs.nfs.map(buf),
    cms: inputs.cms.map(buf),
    fee: BigInt(inputs.fee),
    digest: buf(inputs.digest),
    rhos: inputs.rhos.map(buf),
  };
  const wit = {
    inputs: inputs.inputs.map((w) => ({
      sk: buf(w.sk),
      d: buf(w.d),
      value: BigInt(w.value),
      asset: buf(w.asset),
      rho: buf(w.rho),
      r: buf(w.r),
      index: w.index_bits.reduce((n, bit, l) => n + (bit ? 2 ** l : 0), 0),
      siblings: w.siblings.map(buf),
      ...(w.dummy ? { dummy: true } : {}),
    })),
    outputs: inputs.outputs.map((w) => ({ addr: buf(w.addr), value: BigInt(w.value), asset: buf(w.asset), r: buf(w.r) })),
  };
  return { pub, wit };
}

function tomlValue(v) {
  if (typeof v === 'string') return `"${v}"`;
  if (typeof v === 'boolean' || typeof v === 'number') return String(v);
  if (Array.isArray(v)) return `[${v.map(tomlValue).join(', ')}]`;
  throw new Error('qr_export_value');
}

// The Prover.toml of the spend circuit: scalars and arrays first, then one table per input and output.
export function toProverToml(inputs) {
  const lines = [];
  for (const key of ['anchor', 'nfs', 'cms', 'rhos', 'fee', 'digest']) lines.push(`${key} = ${tomlValue(inputs[key])}`);
  for (const table of ['inputs', 'outputs']) {
    for (const row of inputs[table]) {
      lines.push('', `[[${table}]]`);
      for (const [key, value] of Object.entries(row)) lines.push(`${key} = ${tomlValue(value)}`);
    }
  }
  return `${lines.join('\n')}\n`;
}
