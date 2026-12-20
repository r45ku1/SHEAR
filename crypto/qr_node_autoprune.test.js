// The node prunes proofs by itself (Owner order C-1194). The pruning job (QNode.pruneProofs,
// ruling C-831 card B) drops the proofs of every block 1,000 blocks or more below the tip and
// keeps their root. Nothing called it: on the public testnet block 1 was still whole when the
// tip passed 1,000. The node now runs it whenever its tip has moved (a block on the tip, a
// branch taken, a sync) and once when it opens, a bounded number of blocks each time, so a node
// with thousands of blocks behind does not stop to prune them all at once.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { PROOF_PRUNE_DEPTH, pruneProofs, bodyHolds } from './qr/block.js';
import { PRUNE_STEP } from './qr/node.js';
import { DiskStore, MemoryStore } from './qr/store.js';
import { encodeState } from './qr/state_codec.js';
import { walletKeys, devNode, honestNodeMiner, settleNode, honestQClaim } from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-autoprune-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

const stateOf = (node) => encodeState(node.dumpState());

// A node with its miner. claim() puts one transaction with a proof into a block and returns
// that block's height.
function scene(opts = {}) {
  const s = { ...devNode(opts), alice: walletKeys() };
  s.miner = honestNodeMiner({ node: s.node, keys: s.alice, clock: s.clock });
  s.mine = () => s.miner.mine();
  s.claim = () => {
    while (s.miner.credits.length < 1) s.mine();
    settleNode(s.node, () => s.mine());
    const [credit] = s.miner.credits.splice(0, 1);
    const claim = honestQClaim({ ledger: s.node.ledger, shares: [credit], addr: s.alice.address(0).addr, fee: 1n });
    assert.deepEqual(s.node.submitTx(claim.tx), { ok: true });
    for (let n = 0; n < 3; n++) {
      s.mine();
      const body = s.node.block(s.node.height).body;
      if (body.items.length === 1) return s.node.height;
    }
    return assert.fail('the claim is in no block');
  };
  return s;
}

const whole = (node, h) => node.block(h).body.proofRoot === undefined;
// Every block up to `to` has lost its proofs and kept their root; every block above is whole.
function prunedExactly(node, to) {
  assert.equal(node.store.prunedTo(), to, 'how far the job is marked done');
  for (let h = 1; h <= node.height; h++) assert.equal(whole(node, h), h > to, `block ${h} at tip ${node.height}`);
}

test('a node whose tip passes 1,000 prunes by itself: exactly the blocks 1,000 or more below the tip', async () => {
  assert.equal(PROOF_PRUNE_DEPTH, 1000);
  const s = scene();
  const { node } = s;
  const at = s.claim();
  const before = node.block(at).body;
  assert.equal(before.items[0].proof.length > 0, true);
  const header = node.block(at).header;
  const state = node.stateOf(at);

  // Up to 999 blocks above the claim nothing of it is touched; blocks below it go one by one.
  while (node.height < at + PROOF_PRUNE_DEPTH - 1) {
    s.mine();
    assert.equal(node.store.prunedTo(), Math.max(0, node.height - PROOF_PRUNE_DEPTH));
  }
  assert.deepEqual(node.block(at).body, before);
  prunedExactly(node, at - 1);

  // The next block puts the claim 1,000 below the tip: its proofs go, their root stays.
  s.mine();
  prunedExactly(node, at);
  const kept = node.block(at).body;
  assert.equal(kept.items[0].proof, undefined);
  assert.deepEqual(kept, pruneProofs(before));
  assert.deepEqual(bodyHolds(header, kept, state), { ok: true, proofs: false, delivery: true });
  assert.deepEqual(node.checkBody(at, kept), { ok: true, proofs: false, delivery: true });
  // The job has nothing left to do, and doing it again changes nothing.
  assert.equal(node.pruneProofs(), 0);
  assert.equal(node.halted, null);

  // The node is the node it was: the same state as one that never pruned by itself would
  // hold (the proofs are no part of the state), a wallet's scan of the block, the supply.
  const scan = node.serveScan(at);
  assert.equal(scan.ok, true);
  assert.deepEqual(scan.body, pruneProofs(before));
  const audit = await node.supplyAudit();
  assert.equal(audit.height, node.height);
  assert.ok(audit.circulating > 0n);
});

test('the pruned form is on disk, the mark survives a restart, and the node goes on from there', () => {
  const dir = join(WORK, 'disk');
  const open = (clock) => devNode({ store: new DiskStore({ dir }), ...(clock ? { clock } : {}) });
  let d = open();
  const alice = walletKeys();
  const miner = honestNodeMiner({ node: d.node, keys: alice, clock: d.clock });
  while (miner.credits.length < 1) miner.mine();
  settleNode(d.node, () => miner.mine());
  const [credit] = miner.credits.splice(0, 1);
  const claim = honestQClaim({ ledger: d.node.ledger, shares: [credit], addr: alice.address(0).addr, fee: 1n });
  assert.deepEqual(d.node.submitTx(claim.tx), { ok: true });
  let at = 0;
  for (let n = 0; n < 3 && at === 0; n++) {
    miner.mine();
    if (d.node.block(d.node.height).body.items.length === 1) at = d.node.height;
  }
  assert.ok(at > 0);
  const file = join(dir, 'blocks', `${String(at).padStart(9, '0')}.body`);
  const sizeWhole = statSync(file).size;
  const before = d.node.block(at).body;
  while (d.node.height < at + PROOF_PRUNE_DEPTH) miner.mine();
  assert.ok(statSync(file).size < sizeWhole, 'the body file lost its proofs');
  prunedExactly(d.node, at);
  const state = stateOf(d.node);
  const tip = d.node.height;
  d.node.close();

  d = open({ ms: d.clock.ms });
  assert.equal(d.node.height, tip);
  assert.ok(stateOf(d.node).equals(state));
  prunedExactly(d.node, at);
  assert.deepEqual(d.node.block(at).body, pruneProofs(before));
  assert.equal(d.node.pruneProofs(), 0);
  miner.node = d.node;
  miner.clock = d.clock;
  miner.mine();
  prunedExactly(d.node, at + 1);
  d.node.close();
});

test('a store that cannot write a pruned body does not stop the chain; the job goes on later, a bounded number of blocks a time, and when the node opens', () => {
  const store = new MemoryStore();
  const put = store.putBody.bind(store);
  let broken = true;
  let asked = 0;
  store.putBody = (height, body) => {
    asked += 1;
    if (broken) throw new Error('disk');
    return put(height, body);
  };
  const s = scene({ store });
  const { node } = s;
  const behind = 3 * PRUNE_STEP;
  while (node.height < PROOF_PRUNE_DEPTH + behind) s.mine();
  // Nothing was pruned, the node took every block all the same, and it says why.
  assert.equal(node.halted, null);
  assert.equal(node.height, PROOF_PRUNE_DEPTH + behind);
  assert.equal(store.prunedTo(), 0);
  assert.ok(asked >= behind);
  assert.match(node.pruneFault, /disk/);
  prunedExactly(node, 0);

  // The disk is well again. One more block: the job does a bounded part of what is behind.
  broken = false;
  s.mine();
  assert.equal(node.pruneFault, null);
  assert.equal(store.prunedTo(), PRUNE_STEP + 1, 'the block just taken, and one step of what was behind');
  prunedExactly(node, PRUNE_STEP + 1);

  // A node opened on the store does another step by itself, before any block comes.
  const again = devNode({ store, clock: { ms: s.clock.ms } });
  assert.equal(again.node.height, node.height);
  assert.equal(store.prunedTo(), 2 * PRUNE_STEP + 1);
  prunedExactly(again.node, 2 * PRUNE_STEP + 1);
  assert.ok(stateOf(again.node).equals(stateOf(node)));
  // And block by block it comes level: all that may go is gone, and never a block above.
  const m = honestNodeMiner({ node: again.node, keys: s.alice, clock: again.clock });
  for (let n = 0; n < 4; n++) m.mine();
  prunedExactly(again.node, again.node.height - PROOF_PRUNE_DEPTH);
  // The job called by hand does the rest in one go when asked, as before.
  assert.equal(again.node.pruneProofs(), 0);
});

test('a node that pruned by itself still goes over to a heavier branch, and prunes on from the new tip', () => {
  const a = scene();
  const b = devNode();
  const bMiner = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const give = (to, made) => to.node.acceptBlock(made.block);
  const common = () => {
    const made = a.mine();
    if (b.clock.ms < a.clock.ms) b.clock.ms = a.clock.ms;
    assert.equal(give(b, made).ok, true);
  };
  while (a.node.height < PROOF_PRUNE_DEPTH + 20) common();
  prunedExactly(a.node, 20);
  prunedExactly(b.node, 20);
  const fork = a.node.height;
  // a: three blocks of its own. b: five of its own, more work.
  for (let n = 0; n < 3; n++) a.mine();
  prunedExactly(a.node, 23);
  const branch = [];
  for (let n = 0; n < 5; n++) branch.push(bMiner.mine());
  assert.ok(b.node.work > a.node.work);
  // a goes over as soon as the branch it is given is the heavier one, and takes the rest on its tip.
  const got = [];
  for (const made of branch) {
    if (a.clock.ms < b.clock.ms) a.clock.ms = b.clock.ms;
    got.push(give(a, made));
  }
  assert.equal(got[got.length - 1].ok, true, got[got.length - 1].reason);
  const went = got.filter((r) => r.reorg !== undefined);
  assert.equal(went.length, 1);
  assert.equal(went[0].reorg.fork, fork);
  assert.equal(went[0].reorg.left, 3);
  assert.equal(a.node.height, fork + 5);
  assert.deepEqual(a.node.tip.id, b.node.tip.id);
  assert.ok(stateOf(a.node).equals(stateOf(b.node)));
  // Both pruned up to 1,000 below the tip they share, and hold the same blocks.
  prunedExactly(a.node, 25);
  prunedExactly(b.node, 25);
  for (let h = 1; h <= a.node.height; h++) assert.deepEqual(a.node.block(h), b.node.block(h), `block ${h}`);
  assert.equal(a.node.halted, null);
});
