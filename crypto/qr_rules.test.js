// Quantum-resistant coin rules, driven through the ledger a node keeps (QLedger.applyBlock),
// which is the entry a peer's block or transaction reaches. Honest transactions come from the
// shared builder kit; each attack starts from an honest one and breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { NoteTree, TREE_DEPTH, pathRoot, emptyRoot } from './qr/tree.js';
import { encodeCore, decodeCore, QTX_CORE_LEN } from './qr/tx.js';
import { nullifier, noteCommit } from './qr/note.js';
import {
  walletKeys, honestFunding, honestClaimedNote, settleLedger, honestQTx, attackQTx, attackWitness,
  referenceProof, referenceVerifySpend, referenceVerifyClaim, referenceProofBytes, publicInputs,
} from './qr/dev_kit.js';
import { txDigest } from './qr/tx.js';
import { DIGEST_LEN, QR_SUITE_ID, H } from './qr/suite.js';
import { QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { createHash } from 'node:crypto';

const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = () => new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });

// The wallet mines: one credited share per value, each claimed into a note (the builder kit).
const fund = (ledger, keys, values) => honestFunding({ ledger, keys, values });

// Mine empty blocks until every note in the tree is under an anchor the next block may use.
const settle = settleLedger;

function pay(ledger, inputs, toAddr, amount, changeKeys, fee = 100n) {
  const total = inputs.reduce((s, i) => s + i.note.value, 0n);
  return honestQTx({
    ledger,
    inputs,
    outputs: [{ addr: toAddr, value: amount }, { addr: changeKeys.address(1).addr, value: total - amount - fee }],
    fee,
  });
}

// A witness attack needs its proof rebuilt over the same transaction.
const reprove = (tx, witness) => attackQTx(tx, 'proof', () => referenceProof(witness, txDigest(tx, BOOK)));

test('a claimed note is spent to a receiver, who spends it on', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const bob = walletKeys();
  const carol = walletKeys();
  const [coin] = fund(ledger, alice, [1_000_000n]);

  const a = pay(ledger, [coin], bob.address(0).addr, 600_000n, alice);
  const r1 = ledger.applyBlock([a.tx]);
  assert.deepEqual({ ok: r1.ok, n: ledger.tree.size }, { ok: true, n: 3 });
  settle(ledger);

  // Bob's note: what the sender delivered, at the position the block gave it.
  const bobNote = { ...a.notes[0], d: bob.address(0).d };
  const b = pay(ledger, [{ keys: bob, note: bobNote, index: r1.positions[0][0] }], carol.address(0).addr, 1_000n, bob);
  assert.equal(ledger.applyBlock([b.tx]).ok, true);
  assert.equal(ledger.tree.size, 5);
});

test('two inputs are merged into one payment', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const bob = walletKeys();
  const coins = fund(ledger, alice, [300n, 500n]);
  const t = honestQTx({
    ledger, inputs: coins,
    outputs: [{ addr: bob.address(0).addr, value: 700n }, { addr: alice.address(2).addr, value: 0n }], fee: 100n,
  });
  assert.equal(ledger.applyBlock([t.tx]).ok, true);
});

test('a note cannot be spent twice: later block, same block, same transaction', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const bob = walletKeys();
  const [coin, other] = fund(ledger, alice, [1_000n, 1_000n]);
  const first = pay(ledger, [coin], bob.address(0).addr, 10n, alice);
  const again = pay(ledger, [coin], bob.address(0).addr, 20n, alice);
  assert.deepEqual(ledger.applyBlock([first.tx, again.tx]), { ok: false, reason: 'double_spend', index: 1 });
  assert.equal(ledger.tree.size, 2, 'a refused block changes nothing');
  assert.equal(ledger.applyBlock([first.tx]).ok, true);
  assert.deepEqual(ledger.applyBlock([again.tx]), { ok: false, reason: 'double_spend', index: 0 });

  const twice = pay(ledger, [other], bob.address(0).addr, 10n, alice);
  const same = attackQTx(twice.tx, 'nfs', (nfs) => [nfs[0], nfs[0]]);
  assert.deepEqual(ledger.applyBlock([same]), { ok: false, reason: 'nullifier_repeat', index: 0 });
});

test('attacks on the public transaction are refused for the exact reason', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const bob = walletKeys();
  const emptyAnchor = ledger.tree.rootAt();
  const [coin] = fund(ledger, alice, [1_000n]);
  const { tx } = pay(ledger, [coin], bob.address(0).addr, 400n, alice);
  const refused = (bad) => ledger.applyBlock([bad]).reason;

  assert.equal(refused(attackQTx(tx, 'fee', (f) => f - 1n)), 'spend_proof:binding');
  assert.equal(refused(attackQTx(tx, 'cms', (c) => [flip(c[0]), c[1]])), 'spend_proof:binding');
  assert.equal(refused(attackQTx(tx, 'nfs', (n) => [flip(n[0]), n[1]])), 'spend_proof:binding');
  assert.equal(refused(attackQTx(tx, 'cts', (c) => [flip(c[0]), c[1]])), 'spend_proof:binding');
  assert.equal(refused(attackQTx(tx, 'anchor', () => randomBytes(DIGEST_LEN))), 'anchor_unknown');
  assert.equal(refused(attackQTx(tx, 'anchor', () => emptyAnchor)), 'spend_proof:binding');
  assert.equal(refused(attackQTx(tx, 'proof', () => Buffer.alloc(0))), 'spend_proof:no_proof');
  assert.equal(ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('attacks on the statement are refused even when the proof is rebuilt for them', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const mallory = walletKeys();
  const emptyAnchor = ledger.tree.rootAt();
  const [coin] = fund(ledger, alice, [1_000n]);
  const { tx, witness } = pay(ledger, [coin], mallory.address(0).addr, 400n, alice);
  // Rebuild the proof for a changed public field, as a prover who controls the proof would.
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceProof(witness, txDigest(bad, BOOK)));
  const refused = (bad) => ledger.applyBlock([bad]).reason;

  // Public side: mint by lowering the fee, swap an output, steal a nullifier, anchor before the note existed.
  assert.equal(refused(rebind(attackQTx(tx, 'fee', (f) => f - 1n))), 'spend_proof:balance');
  assert.equal(refused(rebind(attackQTx(tx, 'cms', (c) => [flip(c[0]), c[1]]))), 'spend_proof:output_commit');
  assert.equal(refused(rebind(attackQTx(tx, 'nfs', (n) => [flip(n[0]), n[1]]))), 'spend_proof:nullifier');
  assert.equal(refused(rebind(attackQTx(tx, 'anchor', () => emptyAnchor))), 'spend_proof:membership');

  // Secret side: one witness field broken, proof rebuilt.
  const w = (side, i, field, f) => refused(reprove(tx, attackWitness(witness, side, i, field, f)));
  assert.equal(w('inputs', 0, 'value', (v) => v + 1n), 'spend_proof:membership', 'inflate the input');
  assert.equal(w('inputs', 0, 'sk', () => mallory.sk), 'spend_proof:membership', 'spend with another key');
  assert.equal(w('inputs', 0, 'index', (i) => i + 1), 'spend_proof:membership', 'wrong position');
  assert.equal(w('inputs', 0, 'r', flip), 'spend_proof:membership');
  assert.equal(w('inputs', 0, 'rho', flip), 'spend_proof:membership');
  assert.equal(w('inputs', 1, 'value', () => 5n), 'spend_proof:dummy_value', 'a dummy input carries no value');
  assert.equal(w('inputs', 1, 'rho', flip), 'spend_proof:nullifier');
  assert.equal(w('outputs', 0, 'value', (v) => v + 1n), 'spend_proof:output_commit');
  assert.equal(w('outputs', 1, 'value', () => 1n << 64n), 'spend_proof:range');
  assert.equal(w('outputs', 1, 'addr', () => mallory.address(3).addr), 'spend_proof:output_commit');
  assert.equal(ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('an output cannot take a rho the prover chose', () => {
  // Two notes with one rho would share a nullifier, so only one could ever be spent.
  const ledger = newLedger();
  const alice = walletKeys();
  const bob = walletKeys();
  const [coin] = fund(ledger, alice, [1_000n]);
  const { tx, witness } = pay(ledger, [coin], bob.address(0).addr, 400n, alice);
  const chosen = randomBytes(DIGEST_LEN);
  const out = witness.outputs[0];
  const swapped = attackQTx(tx, 'cms', (c) => [noteCommit({ value: out.value, asset: out.asset, addr: out.addr, rho: chosen, r: out.r }), c[1]]);
  const lying = attackWitness(witness, 'outputs', 0, 'rho', () => chosen);
  const bad = attackQTx(swapped, 'proof', () => referenceProof(lying, txDigest(swapped, BOOK)));
  assert.equal(ledger.applyBlock([bad]).reason, 'spend_proof:output_commit');
  assert.throws(() => attackWitness(witness, 'outputs', 0, 'rhoo', () => chosen), /qr_attack_field/);
});

test('a dummy input cannot carry value into the transaction', () => {
  const ledger = newLedger();
  const mallory = walletKeys();
  const [coin] = fund(ledger, mallory, [1_000n]);
  // One real input and the derived dummy. A transaction with no real input cannot pay the levy.
  const t = pay(ledger, [coin], mallory.address(0).addr, 400n, mallory);
  assert.equal(t.witness.inputs[1].dummy, true);
  // Mallory gives the dummy input 1,000 units that are in no tree, and rebuilds the proof.
  const bad = reprove(t.tx, attackWitness(t.witness, 'inputs', 1, 'value', () => 1_000n));
  assert.equal(ledger.applyBlock([bad]).reason, 'spend_proof:dummy_value');
  assert.equal(ledger.applyBlock([t.tx]).ok, true, 'the honest transaction still passes');
});

test('the sender cannot compute the nullifier that will spend the note it sent', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const bob = walletKeys();
  const [coin] = fund(ledger, alice, [1_000n]);
  const a = pay(ledger, [coin], bob.address(0).addr, 600n, alice);
  const r = ledger.applyBlock([a.tx]);
  settle(ledger);
  const bobNote = { ...a.notes[0], d: bob.address(0).d };
  const b = pay(ledger, [{ keys: bob, note: bobNote, index: r.positions[0][0] }], alice.address(0).addr, 1n, bob);
  const bobNf = publicInputs(b.tx, BOOK).nfs[0];
  assert.ok(bobNf.equals(nullifier(bob.nk, bobNote.rho)));
  assert.ok(!bobNf.equals(nullifier(alice.nk, bobNote.rho)), 'the sender knows rho but not nk');
  // Two addresses of one wallet are different owner tags.
  assert.ok(!bob.address(0).addr.equals(bob.address(1).addr));
});

test('note tree: any past root can be rebuilt, and every path opens to it', () => {
  const tree = new NoteTree();
  const leaves = Array.from({ length: 37 }, () => randomBytes(DIGEST_LEN));
  assert.ok(tree.rootAt().equals(emptyRoot()));
  leaves.forEach((cm) => tree.append(cm));
  for (const size of [1, 2, 3, 8, 21, 37]) {
    const fresh = new NoteTree();
    leaves.slice(0, size).forEach((cm) => fresh.append(cm));
    assert.ok(tree.rootAt(size).equals(fresh.rootAt()), `root at ${size}`);
    for (const index of [0, size - 1, Math.floor(size / 2)]) {
      const path = tree.pathAt(index, size);
      assert.equal(path.length, TREE_DEPTH);
      assert.ok(pathRoot(leaves[index], index, path).equals(tree.rootAt(size)));
      assert.ok(!pathRoot(flip(leaves[index]), index, path).equals(tree.rootAt(size)));
    }
  }
  assert.throws(() => tree.pathAt(37, 37), /qr_tree_index/);
  assert.throws(() => tree.rootAt(38), /qr_tree_size/);
});

test('every digest is SHA-384: 48 bytes, a 512-bit state, one compression per tree node', () => {
  // Owner ruling Q1b and Q2 (10 Dec 2026): 128-bit quantum collision cost needs a wide-state hash.
  assert.equal(DIGEST_LEN, 48);
  assert.equal(QR_SUITE_ID, 'shear-qil1-sha384');
  const left = randomBytes(48);
  const right = randomBytes(48);
  const node = H('node', left, right);
  assert.equal(node.length, 48);
  // One domain byte, then the input: 97 bytes for a node, inside one 128-byte SHA-512 block.
  const byHand = (tag) => createHash('sha384').update(Buffer.concat([Buffer.from([tag]), left, right])).digest();
  assert.equal(Array.from({ length: 256 }, (_, t) => byHand(t)).filter((d) => d.equals(node)).length, 1);
  assert.ok(!H('nf', left, right).equals(node), 'domains are separated');
  assert.equal(emptyRoot().length, 48);
  assert.throws(() => H('node', left), /qr_hash_len/);
});

test('the transaction core is 252 bytes and round-trips', () => {
  const ledger = newLedger();
  const alice = walletKeys();
  const [coin] = fund(ledger, alice, [1_000n]);
  const { tx } = pay(ledger, [coin], alice.address(5).addr, 1n, alice);
  const core = encodeCore(tx);
  assert.equal(core.length, QTX_CORE_LEN);
  assert.equal(QTX_CORE_LEN, 252);
  assert.ok(encodeCore(decodeCore(core)).equals(core));
  assert.throws(() => decodeCore(flip(core)), /qr_tx_magic/);
});
