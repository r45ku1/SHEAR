// A node asked to keep its proofs (QNode keepProofs) never drops one by itself. A node prunes the
// proofs of every block 1,000 or more below its tip (qr_node_autoprune.test.js): that cannot be
// undone from its own folder, and a supply check from that folder then reads "unproven" where it
// read "verified". A pool's own node shows the public such a check, from every proof of its chain,
// so it asks to keep them. (The pool's copy of crypto/qr/node.js alone: pool/NODE-FILES.md.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync, statSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { PROOF_PRUNE_DEPTH } from './qr/block.js';
import { DiskStore } from './qr/store.js';
import { walletKeys, devNode, honestNodeMiner, settleNode, honestQClaim } from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-keep-proofs-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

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
      if (s.node.block(s.node.height).body.items.length === 1) return s.node.height;
    }
    return assert.fail('the claim is in no block');
  };
  return s;
}

test('a node asked to keep its proofs has every one of them, however far its tip goes', async () => {
  const s = scene({ keepProofs: true });
  const { node } = s;
  assert.equal(node.keepProofs, true);
  const at = s.claim();
  const before = node.block(at).body;
  assert.equal(before.items[0].proof.length > 0, true);
  while (node.height < at + PROOF_PRUNE_DEPTH + 40) s.mine();
  assert.equal(node.store.prunedTo(), 0, 'nothing marked as pruned');
  assert.deepEqual(node.block(at).body, before);
  for (let h = 1; h <= node.height; h++) assert.equal(node.block(h).body.proofRoot, undefined, `block ${h} is whole`);
  const audit = await node.supplyAudit();
  assert.equal(audit.height, node.height);
  assert.equal(node.halted, null);
});

test('a node that does not ask prunes as the release does, and the setting is yes or no', () => {
  const s = scene();
  assert.equal(s.node.keepProofs, false);
  const at = s.claim();
  while (s.node.height < at + PROOF_PRUNE_DEPTH) s.mine();
  assert.equal(s.node.store.prunedTo(), s.node.height - PROOF_PRUNE_DEPTH);
  assert.notEqual(s.node.block(at).body.proofRoot, undefined);
  assert.throws(() => devNode({ keepProofs: 1 }), /qr_node/);
});

// The chain folder of a pool that runs today: more than 1,000 blocks, every one whole, nothing
// marked as pruned (its node never pruned). Opened by a node that keeps its proofs, it loses none:
// not at the start, not while it catches up with a node that pruned, not when it goes over to a
// heavier branch, and not when the pruning job itself is called.
test('a chain folder that was never pruned loses no proof under a node that keeps them: at its start, catching up, on a branch change', () => {
  const dir = join(WORK, 'chain');
  const open = (clock) => devNode({ store: new DiskStore({ dir }), keepProofs: true, ...(clock ? { clock } : {}) });
  let a = open();
  const alice = walletKeys();
  const miner = honestNodeMiner({ node: a.node, keys: alice, clock: a.clock });
  // A second node follows the same chain from its first block, and prunes as a node of the release does.
  const b = devNode();
  const bMiner = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const mine = () => {
    const made = miner.mine();
    if (b.clock.ms < a.clock.ms) b.clock.ms = a.clock.ms;
    assert.equal(b.node.acceptBlock(made.block).ok, true);
    return made;
  };
  while (miner.credits.length < 1) mine();
  settleNode(a.node, () => mine());
  const [credit] = miner.credits.splice(0, 1);
  const claim = honestQClaim({ ledger: a.node.ledger, shares: [credit], addr: alice.address(0).addr, fee: 1n });
  assert.deepEqual(a.node.submitTx(claim.tx), { ok: true });
  let at = 0;
  for (let n = 0; n < 3 && at === 0; n++) {
    mine();
    if (a.node.block(a.node.height).body.items.length === 1) at = a.node.height;
  }
  assert.ok(at > 0, 'the claim is in a block');
  while (a.node.height < at + PROOF_PRUNE_DEPTH + 30) mine();
  const before = a.node.block(at).body;
  assert.equal(before.items[0].proof.length > 0, true);
  assert.notEqual(b.node.block(at).body.proofRoot, undefined, 'the second node pruned that block');
  const bodies = () => readdirSync(join(dir, 'blocks')).filter((n) => n.endsWith('.body')).sort().map((n) => `${n}:${statSync(join(dir, 'blocks', n)).size}`);
  const files = bodies();
  const whole = (what) => {
    assert.equal(a.node.store.prunedTo(), 0, `${what}: nothing marked as pruned`);
    assert.deepEqual(a.node.block(at).body, before, `${what}: the block with the proof`);
    assert.deepEqual(bodies().slice(0, files.length), files, `${what}: every body file as it was`);
    assert.equal(a.node.pruneFault, null);
    assert.equal(a.node.halted, null);
  };
  whole('written');
  const tip = a.node.height;
  a.node.close();

  // The start.
  a = open({ ms: b.clock.ms });
  assert.equal(a.node.height, tip);
  whole('at the start');
  assert.equal(a.node.pruneProofs(), 0, 'the pruning job, asked by hand, drops nothing');
  whole('after the pruning job was called');

  // Catching up: the second node went on by twelve blocks.
  for (let n = 0; n < 12; n++) bMiner.mine();
  if (a.clock.ms < b.clock.ms) a.clock.ms = b.clock.ms;
  const r = a.node.syncChain(b.node.headers(tip + 1, b.node.height), (h) => b.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  assert.equal(a.node.height, tip + 12);
  whole('after catching up');

  // A branch change: three blocks of its own, then five of the second node's, the heavier branch.
  const fork = a.node.height;
  miner.node = a.node;
  miner.clock = a.clock;
  for (let n = 0; n < 3; n++) miner.mine();
  const branch = [];
  for (let n = 0; n < 5; n++) branch.push(bMiner.mine());
  let went = 0;
  for (const made of branch) {
    if (a.clock.ms < b.clock.ms) a.clock.ms = b.clock.ms;
    const got = a.node.acceptBlock(made.block);
    if (got.reorg !== undefined) went += 1;
  }
  assert.equal(went, 1, 'it went over to the heavier branch');
  assert.equal(a.node.height, fork + 5);
  assert.deepEqual(a.node.tip.id, b.node.tip.id);
  whole('after the branch change');
  for (let h = 1; h <= a.node.height; h++) assert.equal(a.node.block(h).body.proofRoot, undefined, `block ${h} is whole`);
  a.node.close();
});
