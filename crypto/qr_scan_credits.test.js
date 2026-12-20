// A wallet finds its mined credit (PL-13 A, PL-14 B). A block pays its total as DINS credit to
// share commitments (dins.js); each credit is a leaf of the claim tree, and the template's claim
// root is that tree after the block. A node serves a block's credits with its scan-only body, the
// same list to every wallet, so the node learns nothing of which are whose. The wallet takes them
// only when they make the claim root the block names, and finds its own from the share secrets
// its miner kept: a credit is the wallet's when its commitment is H(the wallet's claim tag, s).
// The claim nullifiers a block's claims show tell the wallet which of its credits are collected.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { DiskStore } from './qr/store.js';
import { NoteTree } from './qr/tree.js';
import { scanBlock } from './qr/scan.js';
import { claimKeyTag, claimNullifier, shareCommit } from './qr/dins.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, attackServed } from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-scan-credits-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

const flip = (b) => {
  const out = Buffer.from(b);
  out[0] ^= 1;
  return out;
};

let made = null;
function chain() {
  if (made) return made;
  const store = new DiskStore({ dir: join(WORK, 'archive'), snapshotEvery: 4, keepRecent: 2 });
  const a = devNode({ store });
  const keys = walletKeys();
  const miner = honestNodeMiner({ node: a.node, keys, clock: a.clock });
  while (miner.credits.length < 3) miner.mine();
  miner.settle();
  const claim = honestQClaim({ ledger: a.node.ledger, shares: miner.credits.slice(0, 1), addr: keys.address(0).addr, fee: 1n });
  assert.deepEqual(a.node.submitTx(claim.tx), { ok: true });
  miner.mineHeld({ limit: a.node.ledger.blockBytesLimit() });
  const claimedAt = a.node.height;
  miner.settle();
  made = { ...a, store, keys, miner, claim, claimedAt };
  return made;
}

// A wallet's restore: every block's scan-only body and credits, read against the headers.
function restore(node, to = node.height) {
  const tree = new NoteTree();
  const claimTree = new NoteTree();
  const credits = [];
  const claimed = [];
  for (let h = 1; h <= to; h++) {
    const served = node.serveScan(h);
    assert.equal(served.ok, true, `block ${h}: ${served.reason}`);
    const r = scanBlock(node.headers(h, h)[0], served, tree, claimTree);
    assert.equal(r.ok, true, `block ${h}: ${r.reason}`);
    credits.push(...r.credits.map((c) => ({ ...c, height: h })));
    claimed.push(...r.claimNullifiers.map((nf) => ({ nf, height: h })));
  }
  return { tree, claimTree, credits, claimed };
}

test('a node serves each block\'s credits with its scan-only body: the claim tree a wallet builds from them is the chain\'s, and it finds its own', () => {
  const { node, keys, miner, claim, claimedAt } = chain();
  const { claimTree, credits, claimed } = restore(node);
  assert.equal(claimTree.size, node.ledger.claimTree.size);
  assert.ok(claimTree.rootAt().equals(node.ledger.claimTree.rootAt()));
  assert.ok(credits.length >= miner.credits.length);
  // Every credit the miner was paid is where the chain put it, and the wallet knows it for its
  // own from the share secret alone: H(its claim tag, s).
  for (const { share, index } of miner.credits) {
    const got = credits.find((c) => c.position === index);
    assert.ok(got, `credit at ${index}`);
    assert.equal(got.amount, share.amount);
    assert.ok(got.commitment.equals(shareCommit(claimKeyTag(share.cks), share.s)));
  }
  // A credit under another secret is not the wallet's.
  const other = miner.credits[1].share;
  assert.equal(credits.some((c) => c.commitment.equals(shareCommit(claimKeyTag(other.cks), flip(other.s)))), false);
  // The claim's nullifiers are in the block that took it, so the wallet sees the share collected.
  const first = miner.credits[0].share;
  const nf = claimNullifier(first.cks, first.s);
  assert.deepEqual(claimed.filter((c) => c.nf.equals(nf)).map((c) => c.height), [claimedAt]);
  assert.equal(claimed.filter((c) => c.height === claimedAt).length, claim.tx.nfs.length);
  // Blocks with no claim show none.
  assert.equal(claimed.every((c) => c.height === claimedAt), true);
});

test('a node that synced the chain, a node that took a heavier branch, and a node opened again from its folder serve the same credits', () => {
  const a = chain();
  const { node } = a;
  const top = node.height;
  const b = devNode({ clock: { ms: a.clock.ms } });
  assert.equal(b.node.syncChain(node.headers(1, top), (h) => node.serve(h)).ok, true);
  for (let h = 1; h <= top; h++) assert.deepEqual(b.node.serveScan(h), node.serveScan(h), `synced, block ${h}`);

  // A branch: the archive mines one block on, the synced node two on another key. The archive
  // takes the heavier branch and serves that branch's credits.
  const onA = honestNodeMiner({ node, keys: a.keys, clock: a.clock });
  onA.mine();
  const onB = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const branch = [onB.mine(), onB.mine()];
  a.clock.ms = b.clock.ms;
  for (const m of branch) node.acceptBlock(m.block);
  assert.equal(node.halted, null);
  assert.ok(node.tip.id.equals(b.node.tip.id), 'the archive is on the heavier branch');
  for (let h = top + 1; h <= node.height; h++) assert.deepEqual(node.serveScan(h), b.node.serveScan(h), `branch, block ${h}`);
  // The archive's folder, opened again (the archive is done with it), serves them all as well.
  const again = devNode({ store: new DiskStore({ dir: join(WORK, 'archive'), snapshotEvery: 4, keepRecent: 2 }), clock: { ms: a.clock.ms } });
  assert.equal(again.node.height, node.height);
  for (let h = 1; h <= node.height; h++) assert.deepEqual(again.node.serveScan(h), node.serveScan(h), `reopened, block ${h}`);
  const { claimTree } = restore(node);
  assert.ok(claimTree.rootAt().equals(node.ledger.claimTree.rootAt()));
});

test('attack: credits that are not the block\'s own are refused, and the wallet\'s trees are as they were', () => {
  const { node } = chain();
  let h = 1;
  while (node.serveScan(h).credits.length === 0) h += 1;
  const { tree, claimTree } = restore(node, h - 1);
  const sizes = [tree.size, claimTree.size];
  const roots = [tree.rootAt(), claimTree.rootAt()];
  const header = node.headers(h, h)[0];
  const served = node.serveScan(h);
  const refused = (got, reason, name) => {
    const r = scanBlock(header, got, tree, claimTree);
    if (reason instanceof RegExp) assert.match(r.reason, reason, name);
    else assert.deepEqual(r, { ok: false, reason }, name);
    assert.deepEqual([tree.size, claimTree.size], sizes, name);
    assert.ok(tree.rootAt().equals(roots[0]) && claimTree.rootAt().equals(roots[1]), name);
  };
  // The first credit with one named field changed.
  const one = (field, f) => (credits) => credits.map((c, i) => (i === 0 ? { ...c, [field]: f(c[field]) } : c));
  refused(attackServed(served, 'credits', one('amount', (a) => a + 1n)), 'scan_claim_root', 'one more unit');
  refused(attackServed(served, 'credits', one('commitment', flip)), 'scan_claim_root', 'another commitment');
  refused(attackServed(served, 'credits', (cs) => cs.slice(1)), 'scan_claim_root', 'a credit left out');
  refused(attackServed(served, 'credits', (cs) => [...cs, cs[0]]), 'scan_claim_root', 'a credit put in twice');
  refused(attackServed(served, 'credits', () => undefined), 'scan_shape', 'no credits');
  refused(attackServed(served, 'credits', one('owner', () => Buffer.alloc(48))), 'scan_shape', 'a credit with more than its commitment and amount');
  refused(attackServed(served, 'credits', one('amount', () => -1n)), /^scan_shape/, 'a credit that cannot be');
  refused(attackServed(served, 'template.claimRoot', flip), 'scan_header', 'another claim root');
  // The block's own credits are read, after the block before.
  const r = scanBlock(header, served, tree, claimTree);
  assert.equal(r.ok, true);
  assert.deepEqual(r.credits.map((c) => c.position), served.credits.map((_, i) => sizes[1] + i));
  assert.ok(claimTree.rootAt().equals(served.template.claimRoot));
});
