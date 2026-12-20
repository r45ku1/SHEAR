// R158 on QUILL: a wallet restores from scan-only bodies, without proofs. A node serves a block's
// cores and delivery ciphertexts with the proofs dropped and their root kept (QNode.serveScan),
// and only for a block whose proofs it checked when it took it. The wallet (scan.js) reads a body
// only once it is the one its header names, through the template's tier roots, and its notes
// only once they make the note root the block names; a note it opens counts only when it is the
// note whose commitment the chain holds there. (v12's v3 transaction digest is superseded: the
// header's body root binds the three tiers apart, so a body without proofs is bound as it is.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { DiskStore } from './qr/store.js';
import { NoteTree } from './qr/tree.js';
import { PROOF_PRUNE_DEPTH, pruneDelivery } from './qr/block.js';
import { encodeState } from './qr/state_codec.js';
import { scanBlock, noteCounts } from './qr/scan.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQLockTx, attackServed } from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-scan-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

const flip = (b) => {
  const out = Buffer.from(b);
  out[0] ^= 1;
  return out;
};

let made = null;
function chain() {
  if (made) return made;
  const a = devNode();
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node: a.node, keys: alice, clock: a.clock });
  const { node } = a;
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    const height = node.height;
    miner.settle();
    return { mined, height };
  };
  while (miner.credits.length < 9) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claims = [miner.credits.splice(0, 1), miner.credits.splice(0, 8)].map((shares) => honestQClaim({ ledger: node.ledger, shares, addr, fee: 1n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(claimed.mined, c.tx).positions[0] }));
  const pay = honestQTx({ ledger: node.ledger, inputs: [coins[0]], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coins[0].note.value - 1_100n }] });
  const paid = send(pay.tx);
  const lock = honestQLockTx({ ledger: node.ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 100n });
  const locked = send(lock.tx);
  made = { ...a, alice, bob, miner, claims, claimed, pay, paid, lock, locked };
  return made;
}

// A wallet's restore: every block's scan-only body from `node`, read against the headers.
function restore(node, to = node.height, tree = new NoteTree(), claimTree = new NoteTree()) {
  const found = [];
  for (let h = 1; h <= to; h++) {
    const served = node.serveScan(h);
    assert.equal(served.ok, true, `block ${h}: ${served.reason}`);
    const r = scanBlock(node.headers(h, h)[0], served, tree, claimTree);
    assert.equal(r.ok, true, `block ${h}: ${r.reason}`);
    found.push(...r.notes.map((n) => ({ ...n, height: h })));
  }
  return { tree, claimTree, found };
}
const at = (found, position) => found.find((n) => n.position === position);

test('a wallet restores from scan-only bodies: no proof is sent, and each note it opens counts only where the chain holds it', () => {
  const { node, miner, claims, claimed, pay, paid, lock, locked, alice } = chain();
  const { tree, found } = restore(node);
  // The wallet's note tree is the chain's.
  assert.equal(tree.size, node.ledger.tree.size);
  assert.ok(tree.rootAt().equals(node.ledger.tree.rootAt()));
  // No proof went to the wallet; the ciphertexts did, and the body is a small part of the bytes
  // the block counts (the template's count, proofs at their full size).
  for (const h of [claimed.height, paid.height, locked.height]) {
    const served = node.serveScan(h);
    assert.ok(served.body.items.length > 0);
    for (const item of served.body.items) {
      assert.equal(item.proof, undefined);
      assert.ok(item.cts.length > 0);
    }
    assert.ok(Buffer.isBuffer(served.body.proofRoot));
    assert.ok(encodeState(served.body).length * 10 < Number(served.template.bytes), `block ${h}`);
  }
  // Every note made where it was put: the payment, its change, both claims, the lock's change.
  const pos = miner.placed(paid.mined, pay.tx).positions;
  for (const [i, note] of pay.notes.entries()) {
    const f = at(found, pos[i]);
    assert.equal(f.height, paid.height);
    assert.ok(f.ct.equals(pay.tx.cts[i]));
    assert.equal(noteCounts(f, note), true);
  }
  for (const c of claims) assert.equal(noteCounts(at(found, miner.placed(claimed.mined, c.tx).positions[0]), c.note), true);
  const change = at(found, miner.placed(locked.mined, lock.tx).positions[0]);
  assert.ok(change.ct.equals(lock.tx.cts[0]), 'the change note is delivered by the first ciphertext');
  assert.equal(noteCounts(change, lock.change), true);

  // attack: a ciphertext that opens to anything else gives a note that does not count.
  const bob = at(found, pos[0]);
  const note = pay.notes[0];
  for (const [name, lie] of [
    ['one rho more', { ...note, value: note.value + 1n }],
    ['another owner', { ...note, addr: alice.address(9).addr }],
    ['another blinding', { ...note, r: flip(note.r) }],
    ['another rho', { ...note, rho: flip(note.rho) }],
    ['another asset', { ...note, asset: flip(note.asset) }],
  ]) assert.equal(noteCounts(bob, lie), false, name);
  assert.equal(noteCounts(at(found, pos[1]), note), false, 'a note at another place');
  assert.equal(noteCounts(bob, { ...note, value: -1n }), false, 'a note that cannot be');
});

test('attack: a scan-only body that is not the block\'s own is refused, and the wallet\'s tree is as it was', () => {
  const { node, paid } = chain();
  const h = paid.height;
  const { tree, claimTree } = restore(node, h - 1);
  const size = tree.size;
  const root = tree.rootAt();
  const header = node.headers(h, h)[0];
  const served = node.serveScan(h);
  const refused = (got, reason, name) => {
    const r = scanBlock(header, got, tree, claimTree);
    if (reason instanceof RegExp) assert.match(r.reason, reason, name);
    else assert.deepEqual(r, { ok: false, reason }, name);
    assert.equal(tree.size, size, name);
    assert.ok(tree.rootAt().equals(root), name);
  };
  refused(attackServed(served, 'cts', (cts) => [flip(cts[0]), cts[1]]), 'scan_body', 'a ciphertext changed');
  refused(attackServed(served, 'cts', (cts) => [cts[1], cts[0]]), 'scan_body', 'the ciphertexts swapped');
  refused(attackServed(served, 'core', flip), 'scan_body', 'a core changed');
  refused(attackServed(served, 'body.proofRoot', flip), 'scan_body', 'another proof root');
  refused(attackServed(served, 'body.items', (items) => items.slice(1)), 'scan_body', 'an item left out');
  refused(attackServed(served, 'template.noteRoot', flip), 'scan_header', 'another note root');
  refused(attackServed(served, 'template.coreRoot', () => served.template.deliveryRoot), 'scan_header', 'another core root');
  refused(attackServed(served, 'coinbase.commitment', flip), 'scan_header', 'another coinbase');
  refused(node.serveScan(h + 1), 'scan_header', 'the body of the next block');
  refused(attackServed(served, 'proof', () => Buffer.alloc(8)), /^scan_shape/, 'a proof put back beside its root');
  refused(node.serve(h), 'scan_shape', 'a whole body');
  refused(attackServed(served, 'body', pruneDelivery), 'scan_shape', 'no ciphertexts');
  refused(attackServed(served, 'template', () => null), 'scan_shape', 'no template');
  // A block left out: the next block's notes do not make its note root on this tree.
  assert.deepEqual(scanBlock(node.headers(h + 1, h + 1)[0], node.serveScan(h + 1), tree, claimTree), { ok: false, reason: 'scan_note_root' });
  assert.equal(tree.size, size);
  // The block's own body is read.
  assert.equal(scanBlock(header, served, tree, claimTree).ok, true);
});

test('a node serves a scan-only body only for a block whose proofs it checked when it took it', () => {
  const a = chain();
  const { node, miner } = a;
  while (node.height < a.locked.height + PROOF_PRUNE_DEPTH + 3) miner.mine();
  const top = node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  // The node pruned them by itself as its tip moved (C-1194).
  assert.equal(node.store.prunedTo(), deep);

  const n = devNode({ clock: { ms: a.clock.ms } });
  const r = n.node.syncChain(node.headers(1, top), (h) => node.serve(h));
  assert.deepEqual(r, { ok: true, height: top, pruned: deep, whole: PROOF_PRUNE_DEPTH });
  // The archive checked every proof before it dropped them: it serves every block, and a
  // wallet restores the whole chain from it.
  const { tree } = restore(node);
  assert.ok(tree.rootAt().equals(node.ledger.tree.rootAt()));
  // The node that took the deep blocks without proofs checked none of theirs: it serves none of
  // them. The blocks whose proofs it checked, it serves.
  for (const h of [1, a.paid.height, a.locked.height, deep]) assert.deepEqual(n.node.serveScan(h), { ok: false, reason: 'scan_unchecked' }, `block ${h}`);
  for (const h of [deep + 1, top]) assert.deepEqual(n.node.serveScan(h), node.serveScan(h), `block ${h}`);
  // The mark is the node's own record: the block it holds is the archive's, byte for byte.
  for (const h of [1, deep, deep + 1]) assert.deepEqual(n.node.block(h), node.block(h), `block ${h}`);
  // A block it checked stays served once it drops that block's proofs.
  for (let k = 0; k < 2; k++) {
    const next = miner.mine();
    n.clock.ms = a.clock.ms;
    assert.equal(n.node.acceptBlock(next.block).ok, true);
  }
  assert.equal(n.node.store.prunedTo(), deep + 2);
  assert.equal(n.node.serveScan(deep + 1).body.items.every((item) => item.proof === undefined), true);
  assert.deepEqual(n.node.serveScan(deep + 1), node.serveScan(deep + 1));
  assert.deepEqual(n.node.serveScan(deep), { ok: false, reason: 'scan_unchecked' });
  // The mark is kept on disk: a node opened again from its folder still serves none of them.
  const dir = join(WORK, 'synced');
  const open = () => devNode({ store: new DiskStore({ dir, snapshotEvery: 100, keepRecent: 2 }), clock: { ms: a.clock.ms } });
  // (The archive is two blocks on, and has dropped the proofs of two more blocks by itself.)
  const now = node.height;
  const gone = now - PROOF_PRUNE_DEPTH;
  assert.deepEqual([now, node.store.prunedTo()], [top + 2, deep + 2]);
  assert.equal(open().node.syncChain(node.headers(1, now), (h) => node.serve(h)).ok, true);
  const again = open();
  assert.equal(again.node.height, now);
  assert.deepEqual(again.node.serveScan(gone), { ok: false, reason: 'scan_unchecked' });
  assert.deepEqual(again.node.serveScan(gone + 1), node.serveScan(gone + 1));
  assert.throws(() => n.node.serveScan(n.node.height + 1), /qr_node_height/);
  assert.throws(() => n.node.serveScan(0), /qr_node_height/);
});
