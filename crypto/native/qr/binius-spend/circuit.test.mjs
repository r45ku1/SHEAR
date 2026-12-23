// The real Binius64 prover and a fresh verifier process against the coin rules: the Reserve lock
// shape (crypto/qr/lock.js), a wallet's batch of spends under one proof (crypto/qr/batch.js) and,
// as a control, the 2-in 2-out spend. Honest transactions come
// from the shared builder kit; each attack starts from an honest one and breaks one named field.
//
// Needs the built binary and a work folder (never a system temp folder):
//   QUILL_BINIUS_BIN=<shear-qr-binius-spend> QUILL_WORK_DIR=<folder> node --test circuit.test.mjs
// Both are required: a run without them fails, it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { NoteTree } from '../../../qr/tree.js';
import {
  walletKeys, honestClaimedNote, honestShare, honestQClaim, attackClaimWitness, honestQTx, honestQLockTx, honestQBatch, attackQTx, attackQBatch, attackWitness,
  attackLockWitness, attackLockSlots, honestLockStates, honestQReserve, attackReserveWitness, attackReserveLeaf, REFERENCE_RESERVE_PROOF_BYTES,
} from '../../../qr/dev_kit.js';
import { firstLockLeaf, ballotTag, reservePublicInputs } from '../../../qr/reserve_tx.js';
import { RESERVE_REGTEST, lockTerms, periodReturnRho } from '../../../qr/reserve.js';
import { spendCircuitInputs, lockCircuitInputs, batchCircuitInputs, claimCircuitInputs, reserveCircuitInputs } from '../../../qr/spend_export.js';
import { claimLeaf, CLAIM_SLOTS } from '../../../qr/dins.js';
import { QBATCH_MIN, QBATCH_MAX } from '../../../qr/batch.js';
import {
  REFERENCE_BATCH_PROOF_BYTES, REFERENCE_SPEND_PROOF_BYTES, REFERENCE_LOCK_PROOF_BYTES, REFERENCE_CLAIM_PROOF_BYTES,
} from '../../../qr/dev_kit.js';
import { QLedger } from '../../../qr/ledger.js';
import { biniusVerifiers } from '../../../qr/binius.js';
import { referenceVerifySpend, referenceVerifyClaim, referenceProofBytes } from '../../../qr/dev_kit.js';
import { QR_REGTEST_BOOK as BOOK, RESERVE_LOCK_RHO, RESERVE_LOCK_UNITS, RHO_PER_SHE, SPEND_PROOF, assetTag } from '../../../qr/params.js';

const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const RATE = String(SPEND_PROOF.logInvRate);
const SUITE = 'sha384';
const SHE = RHO_PER_SHE;

function run(mode, inputs, proof, suite = SUITE) {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  const r = spawnSync(BIN, [mode, inputs, proof, RATE, suite], { encoding: 'utf8' });
  return { code: r.status, out: `${r.stdout}${r.stderr}` };
}

let n = 0;
function file(name, inputs) {
  mkdirSync(WORK, { recursive: true });
  const path = join(WORK, `${n++}-${name}.json`);
  writeFileSync(path, JSON.stringify(inputs));
  return path;
}

// Alice holds `count` notes in a tree other wallets also mined into.
function scene(count = 2) {
  const tree = new NoteTree();
  const alice = walletKeys();
  const bob = walletKeys();
  const held = [];
  for (let h = 0n; h < 21n; h++) {
    const mine = count === 2 ? h === 4n || h === 17n : h % 2n === 1n && held.length < count;
    const { note, cm } = honestClaimedNote({ keys: mine ? alice : bob, value: 30n * SHE + h });
    const index = tree.append(cm);
    if (mine) held.push({ keys: alice, note, index });
  }
  return { tree, alice, bob, held };
}

const lock = (s, locks, inputs = s.held, fee = 1000n) =>
  honestQLockTx({ tree: s.tree, inputs, locks, owner: s.alice.address(5).addr, changeAddr: s.alice.address(6).addr, fee });

function proveOk(name, inputs) {
  const path = file(name, inputs);
  const proof = join(WORK, `${name}.proof`);
  const p = run('prove', path, proof);
  assert.equal(p.code, 0, p.out);
  assert.match(p.out, /PROVE_OK zk=on/);
  return { path, proof, bytes: statSync(proof).size, and: Number(/and_constraints=(\d+)/.exec(p.out)[1]) };
}

function proverRefuses(name, inputs) {
  const p = run('prove', file(name, inputs), join(WORK, 'refused.proof'));
  assert.equal(p.code, 2, `${name}: ${p.out}`);
  assert.match(p.out, /WITNESS_REFUSED/, name);
}

function verify(inputs, proof) {
  const v = run('verify', inputs, proof);
  return v.code === 0 && /VERIFY_OK/.test(v.out) ? 'ok' : /VERIFY_REFUSED/.test(v.out) ? 'refused' : `error: ${v.out}`;
}

test('lock circuit: 16 locks prove with zero-knowledge on and a fresh verifier accepts the public half', () => {
  const s = scene();
  const { tx, witness } = lock(s, 16);
  const full = proveOk('lock16', lockCircuitInputs(tx, witness, BOOK));
  // The verifier's file is built from the transaction alone: no witness in it.
  const publicOnly = file('lock16-public', lockCircuitInputs(tx, null, BOOK));
  assert.equal(verify(publicOnly, full.proof), 'ok');

  // One lock from one note (the other input a dummy, 15 unused slots): same circuit, same size.
  const one = lock(s, 1, s.held.slice(0, 1));
  const small = proveOk('lock1', lockCircuitInputs(one.tx, one.witness, BOOK));
  assert.equal(verify(file('lock1-public', lockCircuitInputs(one.tx, null, BOOK)), small.proof), 'ok');
  assert.equal(small.bytes, full.bytes, 'a lock transaction does not show its lock count by its size');
  assert.equal(small.and, full.and);
  console.log(`LOCK_MEASURE proof_bytes=${full.bytes} and_constraints=${full.and}`);
  assert.equal(full.bytes, REFERENCE_LOCK_PROOF_BYTES, 'the size the coin rules count for a lock proof');

  // Attacks on the public half: another transaction, a higher lock count, a lower fee.
  assert.equal(verify(publicOnly, small.proof), 'refused', 'a proof of another lock transaction');
  const pub = lockCircuitInputs(tx, null, BOOK);
  const more = { ...pub, locked: (BigInt(pub.locked) + RESERVE_LOCK_RHO).toString() };
  const one3 = lockCircuitInputs(lock(s, 3).tx, null, BOOK);
  assert.equal(verify(file('lock-more', more), full.proof), 'refused', 'a lock count the proof was not made for');
  assert.equal(verify(file('lock-fee', { ...pub, fee: '999' }), full.proof), 'refused', 'a lower fee');
  assert.equal(verify(file('lock-digest', { ...pub, digest: one3.digest }), full.proof), 'refused', 'another transaction digest');
});

test('lock circuit: locks of 5.17 SHE prove under the same circuit, and the unit is a public input', () => {
  const s = scene();
  const make = (locks, unit) => honestQLockTx({ tree: s.tree, inputs: s.held, locks, unit, owner: s.alice.address(5).addr, changeAddr: s.alice.address(6).addr, fee: 1000n });
  const { tx, witness } = make(3, 1);
  const full = proveOk('lock517', lockCircuitInputs(tx, witness, BOOK));
  const pub = lockCircuitInputs(tx, null, BOOK);
  assert.equal(pub.unit, '517000000000');
  assert.equal(verify(file('lock517-public', pub), full.proof), 'ok');
  assert.equal(full.bytes, REFERENCE_LOCK_PROOF_BYTES, 'the unit does not change the proof size');
  // The verifier is told the other unit, with the locked sum to match: refused.
  const asPi = { ...pub, unit: RESERVE_LOCK_RHO.toString(), locked: (3n * RESERVE_LOCK_RHO).toString() };
  assert.equal(verify(file('lock517-as-pi', asPi), full.proof), 'refused', 'a proof for 5.17 SHE locks is not a proof for pi SHE locks');
  assert.equal(verify(file('lock517-unit-only', { ...pub, unit: RESERVE_LOCK_RHO.toString() }), full.proof), 'refused');
  // Locks of pi SHE under a transaction that names 5.17 SHE, and one slot of the other unit.
  const pi = make(3, 0);
  proverRefuses('unit-named-wrong', lockCircuitInputs(attackQTx(pi.tx, 'unit', () => 1), pi.witness, BOOK));
  const mixed = attackLockSlots(tx, witness, (v) => [RESERVE_LOCK_RHO, ...v.slice(1)], { prove: () => undefined });
  proverRefuses('units-mixed', lockCircuitInputs(mixed.tx, mixed.witness, BOOK));
});

test('lock circuit attacks: the prover cannot make a proof for a broken lock witness', () => {
  const s = scene();
  const { tx, witness } = lock(s, 3);
  const broken = (side, i, field, f) => lockCircuitInputs(tx, attackLockWitness(witness, side, i, field, f), BOOK);
  proverRefuses('size-above', broken('slots', 0, 'value', (v) => v + 1n));
  proverRefuses('size-below', broken('slots', 0, 'value', (v) => v / 2n));
  proverRefuses('paid-slot-emptied', broken('slots', 0, 'value', () => 0n));
  proverRefuses('dummy-slot-made-real', broken('slots', 15, 'value', () => RESERVE_LOCK_RHO));
  proverRefuses('slot-owner', broken('slots', 1, 'addr', () => s.bob.address(0).addr));
  proverRefuses('change-value', broken('change', 0, 'value', (v) => v + 1n));
  proverRefuses('change-owner', broken('change', 0, 'addr', () => s.bob.address(0).addr));
  proverRefuses('input-inflated', broken('inputs', 0, 'value', (v) => v + RESERVE_LOCK_RHO));
  proverRefuses('input-key', broken('inputs', 0, 'sk', () => s.bob.sk));

  // Every commitment rebuilt for 4 locks while the transaction says 3: only the count is wrong.
  const four = lock(s, 4);
  proverRefuses('count', lockCircuitInputs(attackQTx(four.tx, 'locks', () => 3), four.witness, BOOK));
  // Commitments rebuilt for the attack, so only the named rule stands in the way: an extra lock
  // that was not paid for (count), and locks of pi + 1 and pi - 1 rho (size).
  const rebuilt = (f) => { const a = attackLockSlots(tx, witness, f); return lockCircuitInputs(a.tx, a.witness, BOOK); };
  proverRefuses('unpaid-lock', rebuilt((v) => v.map((x, j) => (j === 3 ? RESERVE_LOCK_RHO : x))));
  proverRefuses('uneven-locks', rebuilt((v) => [v[0] + 1n, v[1] - 1n, ...v.slice(2)]));
  proverRefuses('merged-lock', rebuilt((v) => [3n * RESERVE_LOCK_RHO, 0n, 0n, ...v.slice(3)]));
  // The fee lowered in public with the witness unchanged: the balance is wrong.
  proverRefuses('balance', lockCircuitInputs(attackQTx(tx, 'fee', (f) => f - 1n), witness, BOOK));
  // The honest witness still proves.
  proveOk('lock3', lockCircuitInputs(tx, witness, BOOK));
});

test('control: the 2-in 2-out spend still proves and verifies, and is not a lock proof', () => {
  const s = scene();
  const total = s.held.reduce((sum, x) => sum + x.note.value, 0n);
  const { tx, witness } = honestQTx({
    tree: s.tree,
    inputs: s.held,
    outputs: [{ addr: s.bob.address(3).addr, value: 7n * SHE }, { addr: s.alice.address(1).addr, value: total - 7n * SHE - 1000n }],
    fee: 1000n,
  });
  const inputs = spendCircuitInputs(tx, witness, BOOK);
  const spend = proveOk('spend', inputs);
  assert.equal(verify(spend.path, spend.proof), 'ok');
  console.log(`SPEND_MEASURE proof_bytes=${spend.bytes} and_constraints=${spend.and}`);
  assert.equal(spend.bytes, REFERENCE_SPEND_PROOF_BYTES, 'the size the coin rules count for a spend proof');
  const l = lock(s, 2);
  assert.equal(verify(file('lock2-public', lockCircuitInputs(l.tx, null, BOOK)), spend.proof), 'refused', 'a spend proof offered as a lock proof');
});

// One spend per held note: 7 SHE to Bob, the rest less the fee back to Alice.
const batchOf = (s, n) =>
  honestQBatch({
    tree: s.tree,
    spends: s.held.slice(0, n).map((coin) => ({
      inputs: [coin],
      outputs: [{ addr: s.bob.address(3).addr, value: 7n * SHE }, { addr: s.alice.address(1).addr, value: coin.note.value - 7n * SHE - 1000n }],
      fee: 1000n,
    })),
  });

test('batch circuit: 2 to 8 spends of one wallet prove under one proof and a fresh verifier accepts each', () => {
  const s = scene(QBATCH_MAX);
  const proofs = {};
  for (let n = QBATCH_MIN; n <= QBATCH_MAX; n++) {
    const { batch, witnesses } = batchOf(s, n);
    const made = proveOk(`batch${n}`, batchCircuitInputs(batch, witnesses, BOOK));
    const publicOnly = file(`batch${n}-public`, batchCircuitInputs(batch, null, BOOK));
    assert.equal(verify(publicOnly, made.proof), 'ok', `batch of ${n}`);
    console.log(`BATCH_MEASURE spends=${n} proof_bytes=${made.bytes} and_constraints=${made.and}`);
    assert.equal(made.bytes, REFERENCE_BATCH_PROOF_BYTES[n], `the size the coin rules count for a batch of ${n}`);
    proofs[n] = { batch, proof: made.proof, publicOnly };
  }
  // A proof for 8 spends is not a proof for its first 4, nor for another batch of 8.
  const first4 = attackQTx(proofs[8].batch, 'txs', (t) => t.slice(0, 4));
  assert.equal(verify(file('batch-first4', batchCircuitInputs(first4, null, BOOK)), proofs[8].proof), 'refused');
  assert.equal(verify(file('batch-other8', batchCircuitInputs(batchOf(s, 8).batch, null, BOOK)), proofs[8].proof), 'refused');
  // One public field of one spend changed; spends reordered.
  const fee = attackQBatch(proofs[4].batch, 2, 'fee', (f) => f - 1n);
  assert.equal(verify(file('batch-fee', batchCircuitInputs(fee, null, BOOK)), proofs[4].proof), 'refused');
  const swapped = attackQTx(proofs[4].batch, 'txs', (t) => [t[1], t[0], t[2], t[3]]);
  assert.equal(verify(file('batch-swapped', batchCircuitInputs(swapped, null, BOOK)), proofs[4].proof), 'refused');
});

test('batch circuit attacks: one broken spend among the others stops the prover', () => {
  const s = scene(QBATCH_MAX);
  const { batch, witnesses } = batchOf(s, 3);
  const broken = (k, side, i, field, f) =>
    batchCircuitInputs(batch, witnesses.map((x, j) => (j === k ? attackWitness(x, side, i, field, f) : x)), BOOK);
  proverRefuses('batch-output', broken(0, 'outputs', 1, 'value', (v) => v + 1n));
  proverRefuses('batch-input', broken(2, 'inputs', 0, 'value', (v) => v + 1n));
  proverRefuses('batch-dummy', broken(1, 'inputs', 1, 'value', () => 5n));
  proverRefuses('batch-key', broken(1, 'inputs', 0, 'sk', () => s.bob.sk));
  // The fee of one spend lowered in public with the witnesses unchanged.
  proverRefuses('batch-balance', batchCircuitInputs(attackQBatch(batch, 2, 'fee', (f) => f - 1n), witnesses, BOOK));
});

test('asset tag: the prover cannot spend, pay out or lock a note of another asset as SHE', () => {
  const TOKEN = assetTag('TEST-TOKEN');
  // A token note that is really in the tree, next to Alice's SHE notes.
  const s = scene();
  const minted = honestClaimedNote({ keys: s.alice, value: 30n * SHE, asset: TOKEN });
  const token = { keys: s.alice, note: minted.note, index: s.tree.append(minted.cm) };
  const spend = (inputs, asset) => {
    const total = inputs.reduce((sum, x) => sum + x.note.value, 0n);
    const { tx, witness } = honestQTx({
      tree: s.tree,
      inputs,
      outputs: [{ addr: s.bob.address(3).addr, value: 7n * SHE, asset }, { addr: s.alice.address(1).addr, value: total - 7n * SHE - 1000n }],
      fee: 1000n,
    });
    return spendCircuitInputs(tx, witness, BOOK);
  };
  proverRefuses('asset-input', spend([token]));
  proverRefuses('asset-second-input', spend([s.held[0], token]));
  proverRefuses('asset-output', spend(s.held, TOKEN));
  const lockOf = (inputs, changeAsset) => {
    const { tx, witness } = honestQLockTx({ tree: s.tree, inputs, locks: 2, owner: s.alice.address(5).addr, changeAddr: s.alice.address(6).addr, changeAsset, fee: 1000n });
    return lockCircuitInputs(tx, witness, BOOK);
  };
  proverRefuses('asset-lock-input', lockOf([token]));
  proverRefuses('asset-lock-change', lockOf(s.held, TOKEN));
  // The same scene with SHE everywhere proves.
  proveOk('asset-she', spend(s.held));
});

// A claim tree that holds one credited share more than a claim's slots of one miner, among the
// shares of another.
function claimScene() {
  const claimTree = new NoteTree();
  const miner = walletKeys();
  const other = walletKeys();
  const shares = [];
  for (let k = 0; k < 3 * (CLAIM_SLOTS + 2); k++) {
    const mine = k % 3 === 1 && shares.length < CLAIM_SLOTS + 1;
    const { share, credit } = honestShare({ keys: mine ? miner : other, amount: 2n * SHE + BigInt(k) });
    const index = claimTree.append(claimLeaf(credit.commitment, credit.amount));
    if (mine) shares.push({ share, index });
  }
  const claim = (list, more = {}) => honestQClaim({ claimTree, shares: list, addr: miner.address(0).addr, fee: 1000n, ...more });
  return { claimTree, miner, other, shares, claim };
}

test('claim circuit: one share or a full claim of 26 prove under one proof of the same size, and a fresh verifier accepts', () => {
  const s = claimScene();
  assert.equal(CLAIM_SLOTS, 26);
  const whole = s.claim(s.shares.slice(0, CLAIM_SLOTS));
  assert.equal(whole.witness.slots.filter((x) => !x.dummy).length, 26);
  const full = proveOk('claim-full', claimCircuitInputs(whole.tx, whole.witness, BOOK));
  const publicOnly = file('claim-full-public', claimCircuitInputs(whole.tx, null, BOOK));
  assert.equal(verify(publicOnly, full.proof), 'ok');
  const one = s.claim(s.shares.slice(CLAIM_SLOTS));
  const small = proveOk('claim1', claimCircuitInputs(one.tx, one.witness, BOOK));
  assert.equal(verify(file('claim1-public', claimCircuitInputs(one.tx, null, BOOK)), small.proof), 'ok');
  assert.equal(small.bytes, full.bytes, 'a claim does not show how many shares it holds by its size');
  console.log(`CLAIM_MEASURE proof_bytes=${full.bytes} and_constraints=${full.and}`);
  assert.equal(full.bytes, REFERENCE_CLAIM_PROOF_BYTES, 'the size the coin rules count for a claim proof');
  assert.equal(full.bytes, 596_960);
  // The most the pinned proof system holds in one statement is 2^20 AND constraints.
  assert.ok(full.and <= 1 << 20, `${full.and} AND constraints`);

  // Attacks on the public half: another claim, a lower fee, another note, a nullifier swapped.
  const pub = claimCircuitInputs(whole.tx, null, BOOK);
  assert.equal(verify(publicOnly, small.proof), 'refused', 'a proof of another claim');
  assert.equal(verify(file('claim-fee', { ...pub, fee: '999' }), full.proof), 'refused');
  assert.equal(verify(file('claim-cm', { ...pub, cm: claimCircuitInputs(one.tx, null, BOOK).cm }), full.proof), 'refused');
  assert.equal(verify(file('claim-nf', { ...pub, nfs: [pub.nfs[1], pub.nfs[0], ...pub.nfs.slice(2)] }), full.proof), 'refused');
});

test('claim circuit attacks: the prover cannot make a proof for a broken claim', () => {
  const s = claimScene();
  const { tx, witness } = s.claim(s.shares.slice(0, 2));
  const broken = (side, i, field, f) => claimCircuitInputs(tx, attackClaimWitness(witness, side, i, field, f), BOOK);
  proverRefuses('claim-more-credit', broken('slots', 0, 'amount', (a) => a + 1n));
  proverRefuses('claim-other-key', broken('slots', 0, 'cks', () => s.other.sk));
  proverRefuses('claim-share-secret', broken('slots', 1, 's', (x) => { const c = Buffer.from(x); c[0] ^= 1; return c; }));
  proverRefuses('claim-share-twice', broken('slots', 1, 'index', () => witness.slots[0].index));
  proverRefuses('claim-dummy-credit', broken('slots', 2, 'amount', () => 5n));
  proverRefuses('claim-note-value', broken('output', 0, 'value', (v) => v + 1n));
  // The note honestly committed for the attack, so only the named rule stands in the way:
  // more than the credit (balance), another asset (asset), a lower fee in public (balance).
  const more = s.claim(s.shares.slice(0, 2), { noteValue: 5n * SHE });
  proverRefuses('claim-balance', claimCircuitInputs(more.tx, more.witness, BOOK));
  const token = s.claim(s.shares.slice(0, 2), { noteAsset: assetTag('TEST-TOKEN') });
  proverRefuses('claim-asset', claimCircuitInputs(token.tx, token.witness, BOOK));
  proverRefuses('claim-fee', claimCircuitInputs(attackQTx(tx, 'fee', (f) => f - 1n), witness, BOOK));
  // A share of another miner, with that miner's own path: its nullifier needs that miner's key.
  proveOk('claim2', claimCircuitInputs(tx, witness, BOOK));
});

// The block verifier: one process builds each circuit and its verifier once and checks every
// proof of a block (the full-block check a node makes).
function verifyBlock(items, suite = SUITE) {
  const v = run('verify-block', file('block', { items }), '-', suite);
  const bad = /BLOCK_VERIFY_REFUSED item=(\d+)/.exec(v.out);
  const ok = /BLOCK_VERIFY_OK items=(\d+)/.exec(v.out);
  if (v.code === 0 && ok) return { ok: true, items: Number(ok[1]) };
  return bad && v.code === 1 ? { ok: false, item: Number(bad[1]) } : { error: v.out };
}

// Owner ruling C-888: "move the Binius64 proof transcript from SHA-256 to SHA-384". The
// Binius64 pin draws a proof's challenges from a SHA-256 transcript and opens SHA-256 trees.
test('proof hash: a proof is made and checked over SHA-384, and one whose transcript or trees are SHA-256 is refused (C-899)', () => {
  const s = scene();
  const total = s.held.reduce((sum, x) => sum + x.note.value, 0n);
  const { tx, witness } = honestQTx({
    tree: s.tree, inputs: s.held, fee: 1000n,
    outputs: [{ addr: s.bob.address(3).addr, value: 7n * SHE }, { addr: s.alice.address(1).addr, value: total - 7n * SHE - 1000n }],
  });
  const full = file('hash-spend', spendCircuitInputs(tx, witness, BOOK));
  const pub = file('hash-spend-public', spendCircuitInputs(tx, null, BOOK));
  // The attack: the prover of the pin, with one hash or both left at SHA-256. Each makes a
  // proof its own process accepts, and a checker refuses it, alone or in a block.
  const made = (suite) => {
    const proof = join(WORK, `hash-${suite}.proof`);
    const p = run('prove', full, proof, suite);
    assert.equal(p.code, 0, p.out);
    assert.ok(p.out.includes(`PROVE_OK zk=on suite=${suite} log_inv_rate=${RATE}\n`), p.out);
    return proof;
  };
  const good = made('sha384');
  assert.equal(verify(pub, good), 'ok', 'prover and checker agree on SHA-384');
  assert.deepEqual(verifyBlock([{ inputs: pub, proof: good }, { inputs: pub, proof: good }]), { ok: true, items: 2 });
  for (const suite of ['sha256', 'sha384-tree-sha256-transcript', 'sha256-tree-sha384-transcript']) {
    const bad = made(suite);
    assert.equal(verify(pub, bad), 'refused', suite);
    assert.deepEqual(verifyBlock([{ inputs: pub, proof: good }, { inputs: pub, proof: bad }]), { ok: false, item: 1 }, suite);
  }
  // A checker takes no other hash by name either: asked for one, it gives no verdict.
  for (const suite of ['sha256', 'blake3', 'sha384-tree-sha256-transcript', 'sha256-tree-sha384-transcript']) {
    const proof = suite === 'blake3' ? good : join(WORK, `hash-${suite}.proof`);
    const v = run('verify', pub, proof, suite);
    assert.ok(v.code !== 0 && !/VERIFY_OK|VERIFY_REFUSED/.test(v.out), `${suite}: ${v.out}`);
    const b = verifyBlock([{ inputs: pub, proof }], suite);
    assert.ok(typeof b.error === 'string' && !/BLOCK_VERIFY_OK/.test(b.error), `${suite}: ${JSON.stringify(b)}`);
  }
});

// A spend, a lock, a batch and a claim, each with its real proof: made once, for the tests that
// check them. tx: the transaction. pub: the verifier's public half; inputs, proof: the files.
let proved = null;
function blockProofs() {
  if (proved !== null) return proved;
  const s = scene(4);
  const spend = honestQTx({
    tree: s.tree, inputs: [s.held[0]], fee: 1000n,
    outputs: [{ addr: s.bob.address(3).addr, value: 7n * SHE }, { addr: s.alice.address(1).addr, value: s.held[0].note.value - 7n * SHE - 1000n }],
  });
  const locked = lock(s, 1, [s.held[1]]);
  const { batch, witnesses } = honestQBatch({
    tree: s.tree,
    spends: s.held.slice(2, 4).map((coin) => ({
      inputs: [coin], fee: 1000n,
      outputs: [{ addr: s.bob.address(3).addr, value: 7n * SHE }, { addr: s.alice.address(1).addr, value: coin.note.value - 7n * SHE - 1000n }],
    })),
  });
  const c = claimScene();
  const claimed = c.claim(c.shares.slice(0, 3));
  proved = [
    ['vb-spend', spend.tx, spendCircuitInputs(spend.tx, spend.witness, BOOK), spendCircuitInputs(spend.tx, null, BOOK)],
    ['vb-lock', locked.tx, lockCircuitInputs(locked.tx, locked.witness, BOOK), lockCircuitInputs(locked.tx, null, BOOK)],
    ['vb-batch', batch, batchCircuitInputs(batch, witnesses, BOOK), batchCircuitInputs(batch, null, BOOK)],
    ['vb-claim', claimed.tx, claimCircuitInputs(claimed.tx, claimed.witness, BOOK), claimCircuitInputs(claimed.tx, null, BOOK)],
  ].map(([name, tx, full, pub]) => ({ tx, pub, inputs: file(`${name}-public`, pub), proof: proveOk(name, full).proof }));
  return proved;
}

test('block verifier: a spend, a lock, a batch and a claim are checked in one process, and the first bad proof is named', () => {
  const made = blockProofs();
  const items = made.map(({ inputs, proof }) => ({ inputs, proof }));
  // The same spend twice: a circuit and its verifier serve every proof of their shape.
  assert.deepEqual(verifyBlock([...items, items[0]]), { ok: true, items: 5 });
  assert.deepEqual(verifyBlock([]), { ok: true, items: 0 });

  // Attacks: one public value changed, two proofs swapped, a proof cut short.
  const lowFee = { inputs: file('vb-fee', { ...made[0].pub, fee: '999' }), proof: items[0].proof };
  assert.deepEqual(verifyBlock([items[1], items[2], lowFee, items[3]]), { ok: false, item: 2 });
  assert.deepEqual(verifyBlock([items[0], { inputs: items[1].inputs, proof: items[3].proof }, items[2], { inputs: items[3].inputs, proof: items[1].proof }]), { ok: false, item: 1 });
  assert.deepEqual(verifyBlock([items[0], items[1], items[2], { inputs: items[3].inputs, proof: items[0].proof }]), { ok: false, item: 3 });
});

// (Only stand-ins for the binary were run this way.)
test('proofs checked ahead by a node: the real verifier counts the proofs up to the first that does not verify', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  const v = biniusVerifiers({ bin: BIN, workDir: join(WORK, 'ahead'), threads: 2 });
  // The items as a node makes them of a block's transactions (QNode.workAhead).
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const items = blockProofs().map(({ tx, proof }) => ledger.proofCheck({ ...tx, proof: readFileSync(proof) }));
  assert.deepEqual(items.map((item) => item?.kind), ['spend', 'lock', 'batch', 'claim']);
  // One byte in the middle of the proof changed.
  const bent = (item) => {
    const proof = Buffer.from(item.proof);
    proof[proof.length >> 1] ^= 1;
    return { ...item, proof };
  };
  const withBent = (i) => items.map((item, j) => (j === i ? bent(item) : item));
  assert.equal(await v.ahead(items), 4, 'every proof verified');
  for (const i of [2, 3, 0]) assert.equal(await v.ahead(withBent(i)), i, `the ${items[i].kind} proof changed`);
  // A process for each list, and none for a proof by itself.
  assert.deepEqual([v.aheadRuns, v.runs], [4, 0]);
});

// A wallet's locks of one unit as the chain holds them: the lock transaction's 16 slots are
// leaves of a lock tree other wallets also locked into, made in block 50 of epoch 0 on the regtest clock
// (so so they unlock in epoch 1).
function lockScene(unit = 0, locks = 2) {
  const s = scene(3);
  const lockTree = new NoteTree();
  const owner = s.alice.address(5);
  const made = (keys, own, inputs, count) => {
    const built = honestQLockTx({ tree: s.tree, inputs, locks: count, unit, owner: own.addr, changeAddr: keys.address(6).addr, fee: 1000n, prove: () => undefined });
    const terms = lockTerms(0, 50, RESERVE_REGTEST);
    return { built, terms, positions: built.tx.lockCms.map((c) => lockTree.append(firstLockLeaf(c, terms))) };
  };
  const mine = made(s.alice, owner, s.held.slice(0, 2), locks);
  const held = honestLockStates({ ...mine, keys: s.alice, d: owner.d });
  const unused = honestLockStates({ ...mine, keys: s.alice, d: owner.d, slots: [15] })[0];
  return { ...s, lockTree, held, unused, spare: s.held[2] };
}

const withdrawal = (s, lock, opts = {}) => {
  const w = honestQReserve({ tree: s.tree, lockTree: s.lockTree, mode: 'withdraw', lock, addr: s.alice.address(7).addr, fee: 1000n, num: 1n, prove: () => undefined, ...opts });
  return { ...w, inputs: reserveCircuitInputs(w.tx, w.witness, BOOK, w.mint), pub: reserveCircuitInputs(w.tx, null, BOOK, w.mint) };
};

test('reserve circuit: a withdrawal of either unit proves with zero-knowledge on, and a fresh verifier accepts the public half', () => {
  const [PI, S517] = RESERVE_LOCK_UNITS;
  const s = lockScene(0);
  const w = withdrawal(s, s.held[0]);
  assert.equal(w.pub.mint, PI.toString());
  const full = proveOk('withdraw-pi', w.inputs);
  assert.equal(verify(file('withdraw-pi-public', w.pub), full.proof), 'ok');
  console.log(`RESERVE_MEASURE proof_bytes=${full.bytes} and_constraints=${full.and}`);
  assert.equal(full.bytes, REFERENCE_RESERVE_PROOF_BYTES, 'the size the coin rules count for a Reserve proof');

  // With a note of the wallet carried in: same circuit, same size.
  const carried = withdrawal(s, s.held[1], { input: s.spare });
  const both = proveOk('withdraw-carry', carried.inputs);
  assert.equal(verify(file('withdraw-carry-public', carried.pub), both.proof), 'ok');
  assert.deepEqual([both.bytes, both.and], [full.bytes, full.and], 'a note carried in does not show');

  // A lock of 5.17 SHE.
  const t = lockScene(1);
  const big = withdrawal(t, t.held[0]);
  assert.equal(big.pub.mint, S517.toString());
  const proofBig = proveOk('withdraw-517', big.inputs);
  assert.equal(verify(file('withdraw-517-public', big.pub), proofBig.proof), 'ok');
  assert.equal(proofBig.bytes, full.bytes);

  // Attacks on the public half: the verifier is told something the proof was not made for.
  const told = (name, change) => verify(file(name, { ...w.pub, ...change }), full.proof);
  assert.equal(told('wd-mint', { mint: (PI + 1n).toString() }), 'refused', 'a larger mint');
  assert.equal(told('wd-unit', { unit: S517.toString(), mint: S517.toString() }), 'refused', 'the other unit');
  assert.equal(told('wd-fee', { fee: '999' }), 'refused', 'a lower fee');
  assert.equal(told('wd-epoch', { num: '0' }), 'refused', 'an earlier epoch');
  assert.equal(told('wd-epoch-later', { num: '2' }), 'refused', 'another epoch');
  assert.equal(told('wd-lock-nf', { lock_nf: carried.pub.lock_nf }), 'refused', "another lock's nullifier");
  assert.equal(told('wd-digest', { digest: carried.pub.digest }), 'refused', 'another transaction digest');
  assert.equal(verify(file('wd-other', carried.pub), full.proof), 'refused', 'a proof of another withdrawal');
});

test('reserve circuit attacks: the prover cannot make a proof for a broken withdrawal', () => {
  const [PI, S517] = RESERVE_LOCK_UNITS;
  const s = lockScene(0);
  const honest = withdrawal(s, s.held[0], { input: s.spare });
  const broken = (side, field, f) => reserveCircuitInputs(honest.tx, attackReserveWitness(honest.witness, side, field, f), BOOK, honest.mint);
  proverRefuses('wd-key', broken('lock', 'sk', () => s.bob.sk));
  proverRefuses('wd-value', broken('lock', 'value', () => S517));
  proverRefuses('wd-unlock', broken('lock', 'unlock', () => 0n));
  proverRefuses('wd-id', broken('lock', 'id', (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; }));
  proverRefuses('wd-next', broken('lock', 'next', (n) => n + 1n));
  proverRefuses('wd-out-value', broken('out', 'value', (v) => v + 1n));
  proverRefuses('wd-out-owner', broken('out', 'addr', () => s.bob.address(0).addr));
  proverRefuses('wd-note-inflated', broken('note', 'value', (v) => v + PI));
  proverRefuses('wd-note-key', broken('note', 'sk', () => s.bob.sk));

  // Built whole for the attack, so only the named rule stands in the way.
  // The epoch the lock was made in: it has not unlocked.
  proverRefuses('wd-early', withdrawal(s, s.held[0], { num: 0n }).inputs);
  // A lock of pi SHE withdrawn as 5.17 SHE.
  proverRefuses('wd-as-517', withdrawal(s, s.held[0], { unit: 1 }).inputs);
  // An unused slot of the lock transaction: a leaf like any other, holding 0.
  proverRefuses('wd-unused-slot', withdrawal(s, s.unused, { unit: 0, noteValue: PI - 1000n }).inputs);
  // The note out holds one rho more than the unit less the fee.
  proverRefuses('wd-rich', withdrawal(s, s.held[0], { noteValue: PI - 999n }).inputs);
  // No note goes in, yet the dummy is given a value and the note out takes it.
  const plain = withdrawal(s, s.held[0]);
  proverRefuses('wd-dummy-value', reserveCircuitInputs(plain.tx, attackReserveWitness(plain.witness, 'note', 'value', () => 5n), BOOK, plain.mint));
});

// A stake claim of the period the lock's leaf names, at the genesis rate. It names the last
// period ended (opts.lastEnded), which is the lock's own period when that one has just ended.
const stakeClaim = (s, lock, opts = {}) => {
  const mint = opts.mint ?? periodReturnRho(lock.lock.value, 281);
  const w = honestQReserve({ tree: s.tree, lockTree: s.lockTree, mode: 'claim', lock, addr: s.alice.address(7).addr, fee: 1000n, mint, prove: () => undefined, ...opts });
  return { ...w, inputs: reserveCircuitInputs(w.tx, w.witness, BOOK, w.mint), pub: reserveCircuitInputs(w.tx, null, BOOK, w.mint) };
};

test('reserve circuit: a stake claim of either unit proves with zero-knowledge on, and a fresh verifier accepts the public half', () => {
  const [PI, S517] = RESERVE_LOCK_UNITS;
  const s = lockScene(0);
  const c = stakeClaim(s, s.held[0]);
  assert.equal(c.pub.mint, '551742209');
  const full = proveOk('claim-pi', c.inputs);
  assert.equal(verify(file('claim-pi-public', c.pub), full.proof), 'ok');
  console.log(`RESERVE_CLAIM_MEASURE proof_bytes=${full.bytes} and_constraints=${full.and}`);
  assert.equal(full.bytes, REFERENCE_RESERVE_PROOF_BYTES, 'the size the coin rules count for a Reserve proof');

  // The claim above was made as its own period ended, so it names that period. A catch-up
  // claim names the last period ended, five on in the same epoch, not the lock's own.
  // With a note of the wallet carried in, and a lock of 5.17 SHE: same circuit, same size.
  const carried = stakeClaim(s, s.held[1], { input: s.spare, lastEnded: s.held[1].lock.next + 5n });
  assert.equal(carried.pub.num, (s.held[1].lock.next + 5n).toString());
  assert.equal(c.pub.num, s.held[0].lock.next.toString());
  const both = proveOk('claim-carry', carried.inputs);
  assert.equal(verify(file('claim-carry-public', carried.pub), both.proof), 'ok');
  assert.deepEqual([both.bytes, both.and], [full.bytes, full.and]);
  const t = lockScene(1);
  const big = stakeClaim(t, t.held[0]);
  assert.equal(big.pub.mint, '907981250');
  assert.equal(verify(file('claim-517-public', big.pub), proveOk('claim-517', big.inputs).proof), 'ok');

  // Attacks on the public half: the verifier is told something the proof was not made for.
  const told = (name, change) => verify(file(name, { ...c.pub, ...change }), full.proof);
  assert.equal(told('cl-mint', { mint: '551742210' }), 'refused', 'a larger return');
  assert.equal(told('cl-unit', { unit: S517.toString(), mint: '907981250' }), 'refused', 'the other unit');
  assert.equal(told('cl-period', { num: (BigInt(c.pub.num) - 1n).toString() }), 'refused', 'another period');
  assert.equal(told('cl-leaf', { new_leaf: carried.pub.new_leaf }), 'refused', 'another leaf put back');
  assert.equal(told('cl-rho', { lock_rho: carried.pub.lock_rho }), 'refused');
  assert.equal(told('cl-fee', { fee: '999' }), 'refused');
  assert.equal(told('cl-digest', { digest: carried.pub.digest }), 'refused');
  // A claim proof is not a withdrawal proof, nor the other way round.
  const w = withdrawal(s, s.held[0]);
  assert.equal(verify(file('cl-as-withdrawal', w.pub), full.proof), 'refused');
  assert.equal(verify(file('cl-shape', { ...c.pub, shape: 'reserve-withdraw' }), full.proof), 'refused');
});

test('reserve circuit attacks: the prover cannot make a proof for a broken stake claim', () => {
  const [PI, S517] = RESERVE_LOCK_UNITS;
  const s = lockScene(0);
  const honest = stakeClaim(s, s.held[0]);
  const fair = BigInt(honest.pub.mint);
  const inputsOf = (tx, witness) => reserveCircuitInputs(tx, witness, BOOK, honest.mint);
  // The leaf put back must be the same lock and name the period after.
  const leaf = (field, f) => inputsOf(attackReserveLeaf(honest.tx, honest.witness, field, f), honest.witness);
  proverRefuses('cl-leaf-value', leaf('value', () => S517));
  proverRefuses('cl-leaf-owner', leaf('addr', () => s.bob.address(0).addr));
  proverRefuses('cl-leaf-id', leaf('id', (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; }));
  proverRefuses('cl-leaf-unlock', leaf('unlock', () => 0n));
  proverRefuses('cl-leaf-same-period', leaf('next', (n) => n - 1n));
  proverRefuses('cl-leaf-skip', leaf('next', (n) => n + 1n));
  const broken = (side, field, f) => inputsOf(honest.tx, attackReserveWitness(honest.witness, side, field, f));
  proverRefuses('cl-leaf-r', broken('leaf', 'r', (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; }));
  proverRefuses('cl-key', broken('lock', 'sk', () => s.bob.sk));
  proverRefuses('cl-next', broken('lock', 'next', (n) => n + 1n));
  proverRefuses('cl-out-value', broken('out', 'value', (v) => v + 1n));

  // Built whole for the attack, so only the named rule stands in the way.
  // The period named is before the lock's own (claimed already or never held), or in another epoch.
  proverRefuses('cl-period-before', stakeClaim(s, s.held[0], { num: s.held[0].lock.next - 1n }).inputs);
  proverRefuses('cl-period-epoch', stakeClaim(s, s.held[0], { num: s.held[0].lock.next + 16n }).inputs);
  proverRefuses('cl-period-far', stakeClaim(s, s.held[0], { num: 2n ** 64n - 1n }).inputs);
  // A lock of pi SHE claims the return of a lock of 5.17 SHE.
  proverRefuses('cl-as-517', stakeClaim(s, s.held[0], { unit: 1, mint: periodReturnRho(S517, 281) }).inputs);
  // An unused slot of the lock transaction claims as a lock of pi SHE.
  proverRefuses('cl-unused-slot', stakeClaim(s, s.unused, { unit: 0, mint: fair }).inputs);
  // The note out holds one rho more than the return less the fee.
  proverRefuses('cl-rich', stakeClaim(s, s.held[0], { noteValue: fair - 999n }).inputs);
  // The wallet names a larger return than the chain mints: the chain's figure is the public input.
  const own = stakeClaim(s, s.held[0], { mint: PI / 16n });
  proverRefuses('cl-own-rate', reserveCircuitInputs(own.tx, own.witness, BOOK, fair));
});

// A ballot that names 1: epoch 0's ballot, whose result takes effect in epoch 1 (the locks of
// lockScene were made in epoch 0, so they unlock at 1), the levy paid by a note.
const ballot = (s, lock, choice = 'up', opts = {}) => {
  const w = honestQReserve({ tree: s.tree, lockTree: s.lockTree, mode: 'vote', lock, choice, input: s.spare, addr: s.alice.address(7).addr, fee: 1000n, num: 1n, prove: () => undefined, ...opts });
  return { ...w, inputs: reserveCircuitInputs(w.tx, w.witness, BOOK, w.mint), pub: reserveCircuitInputs(w.tx, null, BOOK, w.mint) };
};

test('reserve circuit: a vote of either unit proves with zero-knowledge on, shows no unit, and a fresh verifier accepts the public half', () => {
  const s = lockScene(0);
  const v = ballot(s, s.held[0]);
  assert.equal(v.pub.mint, '0');
  assert.deepEqual(v.pub.tag, [...ballotTag(s.alice.sk, s.held[0].lock.id, 1n)]);
  const full = proveOk('vote-pi', v.inputs);
  assert.equal(verify(file('vote-pi-public', v.pub), full.proof), 'ok');
  console.log(`RESERVE_VOTE_MEASURE proof_bytes=${full.bytes} and_constraints=${full.and}`);
  assert.equal(full.bytes, REFERENCE_RESERVE_PROOF_BYTES, 'the size the coin rules count for a Reserve proof');

  // A lock of 5.17 SHE votes under the same circuit: the public half names no unit, and the
  // proof is the same size.
  const t = lockScene(1);
  const big = ballot(t, t.held[0], 'down');
  const proofBig = proveOk('vote-517', big.inputs);
  assert.equal(verify(file('vote-517-public', big.pub), proofBig.proof), 'ok');
  assert.deepEqual([proofBig.bytes, proofBig.and], [full.bytes, full.and]);
  assert.deepEqual(Object.keys(big.pub).sort(), Object.keys(v.pub).sort());
  assert.ok(!Object.values(big.pub).includes(RESERVE_LOCK_UNITS[1].toString()), 'the unit is nowhere in the public half');

  // Attacks on the public half: the verifier is told something the proof was not made for.
  const other = ballot(s, s.held[1]);
  const told = (name, change) => verify(file(name, { ...v.pub, ...change }), full.proof);
  assert.equal(told('vt-tag', { tag: other.pub.tag }), 'refused', "another lock's tag");
  assert.equal(told('vt-tag-epoch', { tag: [...ballotTag(s.alice.sk, s.held[0].lock.id, 2n)] }), 'refused', 'the tag of another epoch');
  assert.equal(told('vt-epoch', { num: '2' }), 'refused', 'another epoch');
  assert.equal(told('vt-mint', { mint: '1' }), 'refused', 'a vote that mints');
  assert.equal(told('vt-leaf', { new_leaf: other.pub.new_leaf }), 'refused');
  assert.equal(told('vt-fee', { fee: '999' }), 'refused');
  // The choice is in the digest: the same ballot with another choice has another digest.
  const flipped = ballot(s, s.held[0], 'down');
  assert.notDeepEqual(flipped.pub.digest, v.pub.digest);
  assert.equal(told('vt-choice', { digest: flipped.pub.digest }), 'refused', 'a ballot changed on its way');
  // A vote proof is not a claim proof or a withdrawal proof.
  assert.equal(verify(file('vt-as-withdrawal', withdrawal(s, s.held[0]).pub), full.proof), 'refused');
  assert.equal(verify(file('vt-as-claim', stakeClaim(s, s.held[0]).pub), full.proof), 'refused');
});

// (Here and not beside the other test of proofs checked ahead: it uses the three builders above.)
test('Reserve proofs checked ahead by a node: the real verifier counts a vote, a withdrawal and a claim, and stops at the one whose mint is not its own', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  const v = biniusVerifiers({ bin: BIN, workDir: join(WORK, 'ahead-reserve'), threads: 2 });
  const s = lockScene(0);
  // The vote first: a check that failed closed would count 0, which is no index asked for below.
  const items = [
    ['ahead-vote', ballot(s, s.held[0])],
    ['ahead-withdraw', withdrawal(s, s.held[0])],
    ['ahead-claim', stakeClaim(s, s.held[1])],
  ].map(([name, w]) => ({ kind: 'reserve', pub: reservePublicInputs(w.tx, BOOK, w.mint), proof: readFileSync(proveOk(name, w.inputs).proof) }));
  assert.deepEqual(items.map(({ pub }) => pub.mode), ['vote', 'withdraw', 'claim']);
  assert.equal(await v.ahead(items), 3, 'every proof verified');
  // One rho more than the proof was made for.
  for (const i of [1, 2]) {
    const more = items.map((item, j) => (j === i ? { ...item, pub: { ...item.pub, mint: item.pub.mint + 1n } } : item));
    assert.equal(await v.ahead(more), i, `the ${items[i].pub.mode} with a larger mint`);
  }
  // A process for each list, and none for a proof by itself.
  assert.deepEqual([v.aheadRuns, v.runs], [3, 0]);
});

// Owner ruling C-1125: a lock of 5.17 SHE has a second tag on a ballot, and the proof of a vote
// under it is a vote proof like any other.
test('reserve circuit: a lock of 5.17 SHE votes under its second tag, and that proof shows no more than any vote; a lock of pi SHE has none', () => {
  const t = lockScene(1);
  const id = t.held[0].lock.id;
  const first = ballot(t, t.held[0], 'up');
  const second = ballot(t, t.held[0], 'up', { second: true });
  assert.deepEqual(second.pub.tag, [...ballotTag(t.alice.sk, id, 1n, true)]);
  assert.notDeepEqual(second.pub.tag, first.pub.tag);
  const a = proveOk('vote-517-first', first.inputs);
  const b = proveOk('vote-517-second', second.inputs);
  assert.equal(verify(file('vote-517-second-public', second.pub), b.proof), 'ok');
  // Nothing tells the two apart: the same public fields, the same proof size, the same circuit.
  assert.deepEqual(Object.keys(second.pub).sort(), Object.keys(first.pub).sort());
  assert.deepEqual([b.bytes, b.and], [a.bytes, a.and]);
  assert.equal(b.bytes, REFERENCE_RESERVE_PROOF_BYTES, 'the size the coin rules count for a Reserve proof');
  assert.ok(!Object.values(second.pub).includes(RESERVE_LOCK_UNITS[1].toString()), 'the unit is nowhere in the public half');
  // A proof made for one tag does not pass as the other's.
  assert.equal(verify(file('vote-517-first-as-second', { ...second.pub, digest: first.pub.digest }), a.proof), 'refused');
  assert.equal(verify(file('vote-517-second-as-first', { ...first.pub, digest: second.pub.digest }), b.proof), 'refused');

  // A lock of pi SHE has one tag: no proof for a vote of it under a second.
  const s = lockScene(0);
  proverRefuses('vt-second-pi', ballot(s, s.held[0], 'up', { second: true }).inputs);
  // Nor when the prover says the lock is the larger one, or does not say the tag is a second.
  const small = ballot(s, s.held[0], 'up', { second: true });
  proverRefuses('vt-second-pi-big', { ...small.inputs, lock: { ...small.inputs.lock, big: true } });
  proverRefuses('vt-second-pi-unsaid', { ...small.inputs, lock: { ...small.inputs.lock, second: false } });
  // A lock of 5.17 SHE: the second tag of another epoch, of another lock, a third domain.
  const inputsOf = (tx) => reserveCircuitInputs(tx, second.witness, BOOK, second.mint);
  proverRefuses('vt-second-epoch', inputsOf(attackQTx(second.tx, 'tag', () => ballotTag(t.alice.sk, id, 2n, true))));
  proverRefuses('vt-second-lock', inputsOf(attackQTx(second.tx, 'tag', () => ballotTag(t.alice.sk, t.held[1].lock.id, 1n, true))));
  // The first tag with the prover told it is the second, and the other way about.
  proverRefuses('vt-first-said-second', { ...first.inputs, lock: { ...first.inputs.lock, second: true } });
  proverRefuses('vt-second-said-first', { ...second.inputs, lock: { ...second.inputs.lock, second: false } });
});

test('reserve circuit attacks: the prover cannot make a proof for a broken vote, and the ballot tag is forced', () => {
  const [PI, S517] = RESERVE_LOCK_UNITS;
  const s = lockScene(0);
  const honest = ballot(s, s.held[0]);
  const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
  const inputsOf = (tx, witness) => reserveCircuitInputs(tx, witness, BOOK, honest.mint);
  // The tag: any other, the lock's tag of another epoch, another lock's, another wallet's.
  const tagged = (f) => inputsOf(attackQTx(honest.tx, 'tag', f), honest.witness);
  proverRefuses('vt-tag-any', tagged(flip));
  proverRefuses('vt-tag-next-epoch', tagged(() => ballotTag(s.alice.sk, s.held[0].lock.id, 2n)));
  proverRefuses('vt-tag-other-lock', tagged(() => ballotTag(s.alice.sk, s.held[1].lock.id, 1n)));
  proverRefuses('vt-tag-other-wallet', tagged(() => ballotTag(s.bob.sk, s.held[0].lock.id, 1n)));
  // The leaf put back is the same lock: same id (so the same tag next time), value, owner and
  // next period, and the epoch the vote names as its unlock epoch (here the lock's own, 1).
  const leaf = (field, f) => inputsOf(attackReserveLeaf(honest.tx, honest.witness, field, f), honest.witness);
  proverRefuses('vt-leaf-id', leaf('id', flip));
  proverRefuses('vt-leaf-value', leaf('value', () => S517));
  proverRefuses('vt-leaf-owner', leaf('addr', () => s.bob.address(0).addr));
  proverRefuses('vt-leaf-unlock', leaf('unlock', () => 0n));
  // C-1223 P2: a lock that has voted cannot be withdrawn until that ballot has closed. A vote
  // naming epoch 2 by a lock that unlocked at 1 puts the lock back unlocking at 2: that leaf
  // proves, and the old form of it, keeping the lock's own unlock epoch, does not.
  const later = ballot(s, s.held[0], 'up', { num: 2n });
  const laterProof = proveOk('vote-later', later.inputs);
  assert.equal(verify(file('vote-later-public', later.pub), laterProof.proof), 'ok');
  assert.equal(laterProof.bytes, REFERENCE_RESERVE_PROOF_BYTES);
  proverRefuses('vt-leaf-unlock-old', inputsOf(attackReserveLeaf(later.tx, later.witness, 'unlock', () => 1n), later.witness));
  proverRefuses('vt-leaf-period-back', leaf('next', (n) => n - 1n));
  proverRefuses('vt-leaf-period-on', leaf('next', (n) => n + 1n));
  const broken = (side, field, f) => inputsOf(honest.tx, attackReserveWitness(honest.witness, side, field, f));
  proverRefuses('vt-leaf-r', broken('leaf', 'r', flip));
  proverRefuses('vt-id', broken('lock', 'id', flip));
  proverRefuses('vt-key', broken('lock', 'sk', () => s.bob.sk));
  proverRefuses('vt-unlock', broken('lock', 'unlock', () => 0n));
  proverRefuses('vt-value', broken('lock', 'value', () => S517));
  proverRefuses('vt-out-value', broken('out', 'value', (v) => v + 1n));

  // Built whole for the attack, so only the named rule stands in the way.
  // A number before the lock's unlock epoch (0 < 1): no ballot names it for this lock.
  proverRefuses('vt-before-unlock', ballot(s, s.held[0], 'up', { num: 0n }).inputs);
  // An unused slot of the lock transaction holds 0 and has no vote.
  proverRefuses('vt-unused-slot', ballot(s, s.unused).inputs);
  // A vote mints nothing: the note out cannot hold one rho more than came in less the fee.
  proverRefuses('vt-rich', ballot(s, s.held[0], 'up', { noteValue: s.spare.note.value - 999n }).inputs);
  // The wallet claims a mint of its own: the chain's figure, 0, is the public input.
  const own = ballot(s, s.held[0], 'up', { mint: PI });
  proverRefuses('vt-own-mint', reserveCircuitInputs(own.tx, own.witness, BOOK, 0n));
});
