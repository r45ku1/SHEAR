// Fork choice and reorgs (owner ruling C-845, item 5b): a node follows the chain with the most
// cumulative block work, goes over to a heavier branch by rolling back to the fork and applying
// the branch, gives the transactions of the blocks it left back to its mempool, and stays where
// it is when the branch does not hold. The 15 s cap on a header's time is a rule of the chain's
// own checks, for blocks and for shares.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { H } from './qr/suite.js';
import { MAX_FRESH_BLOCK_BYTES } from './qr/params.js';
import { ASERT_HALFLIFE_MS } from './qr/difficulty.js';
import { PROOF_PRUNE_DEPTH, blockBody, decodeHeader, headerId, tierRoots } from './qr/block.js';
import { blockWork, shareFloorTier, shareTopTier, HEADER_AHEAD_MS } from './qr/share_dag.js';
import { blockBytes } from './qr/ledger.js';
import * as nodeRules from './qr/node.js';
import { DiskStore, MemoryStore } from './qr/store.js';
import { encodeState } from './qr/state_codec.js';
import {
  referenceVerifySpend, referenceProofBytes, referenceProofWire,
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, attackNodeBlock, attackDagWire, attackQTx, honestDagShare, settleNode, honestQClaim, honestQTx, honestQBatch,
} from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-reorg-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

const { REORG_MAX_DEPTH } = nodeRules;
// How long a node waits, on one tip, before it tries again a branch it could not take for a reason
// that is no verdict on it.
const AGAIN_MS = 30_000n;
// The answer to a block of such a branch until then: nothing was judged, and no fault is named.
const TRIED = { ok: false, reason: 'reorg_tried', index: -1 };
const stateOf = (node) => encodeState(node.dumpState());
const timeOf = (block) => decodeHeader(block.header).timeMs;

// Two nodes of one chain, a and b, each with its own miner and clock. common() mines on a and
// gives the block to b; give(to, block) offers a block with the clock at the block's time or
// later.
function world({ a = {}, b = {} } = {}) {
  const w = { a: devNode(a), b: devNode(b), alice: walletKeys(), bob: walletKeys(), carol: walletKeys() };
  w.a.miner = honestNodeMiner({ node: w.a.node, keys: w.alice, clock: w.a.clock });
  w.b.miner = honestNodeMiner({ node: w.b.node, keys: w.carol, clock: w.b.clock });
  w.give = (to, block) => {
    if (to.clock.ms < timeOf(block)) to.clock.ms = timeOf(block);
    return to.node.acceptBlock(block);
  };
  w.common = (o) => {
    const made = w.a.miner.mine(o);
    const r = w.give(w.b, made.block);
    assert.equal(r.ok, true, r.reason);
    return made;
  };
  // R163: a block names the transactions its child holds, so what a's mempool holds now is in
  // the block after the next. commonHeld(o) mines common blocks (each given to b) until one
  // holds all of it, as the miner's mineHeld does, and returns that block.
  w.commonHeld = (o) => {
    const txs = w.a.node.mempool.entries.map((e) => e.tx);
    for (let n = 0; n < 3; n++) {
      const made = w.common(o);
      if (txs.every((tx) => made.txs.includes(tx))) return made;
      assert.ok(!txs.some((tx) => made.txs.includes(tx)), 'the transactions held land in one block');
    }
    return assert.fail('the transactions held are in no block');
  };
  // n coins of alice's, anchored, on both nodes.
  w.fund = (n) => {
    const { node, miner } = w.a;
    while (miner.credits.length < n) w.common();
    settleNode(node, () => w.common());
    const { d, addr } = w.alice.address(0);
    const claims = miner.credits.splice(0, n).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr, fee: 1n }));
    for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
    const mined = w.commonHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, n);
    settleNode(node, () => w.common());
    assert.ok(stateOf(w.a.node).equals(stateOf(w.b.node)));
    return claims.map((c) => ({ keys: w.alice, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] }));
  };
  w.spend = (on, coin, to, fee = 100n) => honestQTx({
    ledger: on.node.ledger, inputs: [coin], fee,
    outputs: [{ addr: to.address(1).addr, value: 1_000n }, { addr: w.alice.address(2).addr, value: coin.note.value - 1_000n - fee }],
  }).tx;
  // a and b are the same node: state, tip, work and every block.
  w.same = () => {
    assert.equal(w.a.node.height, w.b.node.height);
    assert.ok(stateOf(w.a.node).equals(stateOf(w.b.node)), 'the whole state is the same');
    assert.equal(w.a.node.work, w.b.node.work);
    for (let h = 1; h <= w.a.node.height; h++) assert.deepEqual(w.a.node.block(h), w.b.node.block(h), `block ${h}`);
  };
  return w;
}

test('a header more than 15 s ahead of the clock is refused by the chain itself, for a block and for a share', () => {
  const w = world();
  const { node, clock } = w.a;
  w.common();
  const t = node.tip.timeMs + 90_000n;
  const made = honestNodeBlock({ node, keys: w.alice, timeMs: t, tier: shareTopTier(node.dag.bitsRule(node.tip, t)) });
  // Not the node's door alone: the payout, asked directly, refuses the block (it takes the
  // block with the list it names, C-1003).
  const { txs, ...shareBlock } = made.block;
  clock.ms = t - HEADER_AHEAD_MS - 1n;
  assert.equal(node.payout.applyBlock(txs, shareBlock).reason, 'block_time_ahead');
  assert.equal(node.acceptBlock(made.block).reason, 'block_time_ahead');
  clock.ms = t - HEADER_AHEAD_MS;
  assert.equal(node.acceptBlock(made.block).ok, true);

  // A share is a header too. One whose time is ahead is not seated (R163, SY-15 A), by a
  // template or a block: the fault shows where it is seated, as seat:<reason>, at its place.
  const t2 = node.tip.timeMs + 90_000n;
  clock.ms = t2;
  const template = { ...node.block(node.height).template };
  const ahead = honestDagShare({ dag: node.dag, keys: w.bob, tier: 1, template, timeMs: t2 + HEADER_AHEAD_MS + 1n });
  assert.deepEqual(node.candidate({ timeMs: t2, seats: [ahead.wire] }), { ok: false, reason: 'seat:share_time_ahead', index: 0 });
  const height = node.height;
  // One millisecond later the same share is in time.
  clock.ms = t2 + 1n;
  const block = honestNodeBlock({ node, keys: w.alice, seats: [ahead], timeMs: t2, tier: shareTopTier(node.dag.bitsRule(node.tip, t2)) });
  assert.equal(block.block.seats.length, 1);
  clock.ms = t2;
  assert.deepEqual(node.acceptBlock(block.block), { ok: false, reason: 'seat:share_time_ahead', index: 0 });
  assert.equal(node.height, height);
  clock.ms = t2 + 1n;
  assert.equal(node.acceptBlock(block.block).ok, true);
});

test('a node goes over to the branch with more work, and the transactions it left come back to its mempool', () => {
  const w = world();
  const [c1, c2, c3] = w.fund(3);
  const fork = w.a.node.height;
  const workAtFork = w.a.node.work;
  assert.ok(workAtFork > 0n);

  // a mines two spends. b mines another spend of the second coin, then one more block. (R163:
  // a block names what its child holds, so each side's first block names its spends and its
  // second holds them.)
  const t1 = w.spend(w.a, c1, w.bob);
  const t2 = w.spend(w.a, c2, w.bob);
  const t3 = w.spend(w.a, c3, w.bob);
  const t2b = w.spend(w.b, c2, w.carol, 200n);
  for (const tx of [t1, t2]) assert.deepEqual(w.a.node.submitTx(tx), { ok: true });
  const a0 = w.a.miner.mine({ limit: w.a.node.ledger.blockBytesLimit() });
  assert.deepEqual([a0.txs.length, a0.next.length], [0, 2]);
  const a1 = w.a.miner.mine();
  assert.equal(a1.txs.length, 2);
  // The third spend waits in a's mempool, mined nowhere.
  assert.deepEqual(w.a.node.submitTx(t3), { ok: true });
  assert.deepEqual(w.b.node.submitTx(t2b), { ok: true });
  const b0 = w.b.miner.mine({ limit: w.b.node.ledger.blockBytesLimit() });
  assert.deepEqual([b0.txs.length, b0.next.length], [0, 1]);
  const b1 = w.b.miner.mine();
  assert.equal(b1.txs.length, 1);
  const b2 = w.b.miner.mine();
  const before = stateOf(w.a.node);

  // The first two blocks of the branch have no more work than a's own two: they are held,
  // nothing moves.
  for (const held of [b0, b1]) {
    assert.deepEqual(w.give(w.a, held.block), { ok: true, side: true, id: held.id });
    assert.ok(stateOf(w.a.node).equals(before));
    assert.equal(w.a.node.height, fork + 2);
    assert.deepEqual(w.a.node.tip.id, a1.id);
  }
  assert.equal(w.give(w.a, b1.block).reason, 'block_known');
  assert.equal(w.give(w.a, a1.block).reason, 'block_known');

  // The third gives the branch more work: a rolls back two blocks and takes all three.
  const r = w.give(w.a, b2.block);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual(r.reorg, { fork, left: 2, taken: 3, returned: 1 });
  assert.deepEqual(r.id, b2.id);
  w.same();
  assert.equal(w.a.node.work, workAtFork + [b0, b1, b2].reduce((sum, m) => sum + blockWork(decodeHeader(m.block.header).bits), 0n));
  // The spend of the first coin is back in the mempool; the spend of the second is not, its
  // coin is spent on this chain; the third still waits.
  assert.deepEqual(w.a.node.mempool.entries.map((e) => e.tx).sort((x, y) => Buffer.compare(x.nfs[0], y.nfs[0])), [t1, t3].sort((x, y) => Buffer.compare(x.nfs[0], y.nfs[0])));
  assert.equal(w.a.node.submitTx(t2).ok, false);
  // And they are mined on the new chain, by either node's rules.
  const next = w.commonHeld({ limit: w.a.node.ledger.blockBytesLimit() });
  assert.equal(next.txs.length, 2);
  w.same();

  // b held nothing of a's branch and never moved: a's old blocks have less work than b's chain.
  for (const old of [a0, a1]) assert.deepEqual(w.give(w.b, old.block), { ok: true, side: true, id: old.id });
  w.same();
});

test('work decides, not length: two blocks on time outweigh four that came late, and a tie stays put', () => {
  const w = world();
  for (let i = 0; i < 3; i++) w.common();
  const fork = w.a.node.height;
  const base = w.a.node.tip.timeMs;
  // a: four blocks, the first four hours late, so the three after it carry a quarter of the
  // work each. b: two blocks on time.
  const late = [w.a.miner.mine({ timeMs: base + 2n * ASERT_HALFLIFE_MS + 90_000n })];
  for (let i = 0; i < 3; i++) late.push(w.a.miner.mine());
  const onTime = [w.b.miner.mine(), w.b.miner.mine()];
  const work = (blocks) => blocks.reduce((sum, m) => sum + blockWork(decodeHeader(m.block.header).bits), 0n);
  assert.ok(work(onTime) > work(late));

  // b, on the heavier chain, holds all four late blocks and stays.
  const bTip = w.b.node.tip.id;
  for (const m of late) assert.deepEqual(w.give(w.b, m.block), { ok: true, side: true, id: m.id });
  assert.deepEqual(w.b.node.tip.id, bTip);
  assert.equal(w.b.node.height, fork + 2);
  // a, on the longer chain, goes over to the two.
  assert.deepEqual(w.give(w.a, onTime[0].block), { ok: true, side: true, id: onTime[0].id });
  const r = w.give(w.a, onTime[1].block);
  assert.deepEqual(r.reorg, { fork, left: 4, taken: 2, returned: 0 });
  w.same();

  // A tie: one more block on each of two branches of equal work. The first seen stays.
  const x = w.a.miner.mine();
  w.b.clock.ms = w.a.clock.ms;
  const y = w.b.miner.mine({ timeMs: timeOf(x.block) });
  assert.equal(decodeHeader(x.block.header).bits, decodeHeader(y.block.header).bits);
  assert.deepEqual(w.give(w.a, y.block), { ok: true, side: true, id: y.id });
  assert.deepEqual(w.a.node.tip.id, x.id);
  assert.deepEqual(w.give(w.b, x.block), { ok: true, side: true, id: x.id });
  assert.deepEqual(w.b.node.tip.id, y.id);
});

test('a branch that does not hold changes nothing: the node stays, drops the branch and remembers the block', () => {
  const w = world();
  const [c1] = w.fund(1);
  const tx = w.spend(w.a, c1, w.bob);
  assert.deepEqual(w.a.node.submitTx(tx), { ok: true });
  // R163: the common block names the spend and a's block on it holds it (b never saw the
  // spend, so its blocks on that parent hold nothing).
  w.common({ limit: w.a.node.ledger.blockBytesLimit() });
  const fork = w.a.node.height;
  const parent = w.a.node.tip;
  const a1 = w.a.miner.mine();
  assert.equal(a1.txs.length, 1);
  const before = stateOf(w.a.node);
  const stored = w.a.node.block(fork + 1);

  // On b: an honest block on the same parent, and on it a block whose header commits to a note
  // root the chain does not have, with its work done. Every part of it is the one its header
  // names.
  const t = parent.timeMs + 90_000n;
  const b1 = w.b.miner.mine({ timeMs: t });
  w.b.clock.ms = t + 90_000n;
  const bad = attackNodeBlock({ node: w.b.node, keys: w.carol, timeMs: t + 90_000n, tier: shareTopTier(w.b.node.dag.bitsRule(w.b.node.tip, t + 90_000n)) }, 'template', (tpl) => ({ ...tpl, noteRoot: H('emptyLeaf') }));
  assert.equal(w.b.node.acceptBlock(bad.block).ok, false);

  assert.deepEqual(w.give(w.a, b1.block), { ok: true, side: true, id: b1.id });
  const r = w.give(w.a, bad.block);
  assert.deepEqual(r, { ok: false, reason: 'reorg_refused:block_template', index: -1 });
  // Nothing moved: the state byte for byte, the tip, the stored block, the mempool.
  assert.ok(stateOf(w.a.node).equals(before));
  assert.deepEqual(w.a.node.tip.id, a1.id);
  assert.deepEqual(w.a.node.block(fork + 1), stored);
  assert.equal(w.a.node.mempool.size, 0);
  assert.equal(w.a.node.halted, null);
  // The block that failed is remembered and gone; the honest block under it is still held.
  assert.equal(w.give(w.a, bad.block).reason, 'block_known_bad');
  assert.deepEqual([...w.a.node.side.keys()], [b1.id.toString('hex')]);
  // A header whose work is not done, or whose bits are not its parent's, is not held at all.
  const unmet = attackNodeBlock({ node: w.b.node, keys: w.carol, timeMs: t + 90_000n, tier: 3 }, 'work', 'unmet');
  assert.equal(w.give(w.a, unmet.block).reason, 'block_work');
  const easy = attackNodeBlock({ node: w.b.node, keys: w.carol, timeMs: t + 90_000n, tier: 4 }, 'bits', decodeHeader(bad.block.header).bits - 65_536);
  assert.equal(w.give(w.a, easy.block).reason, 'share_bits');
  assert.equal(w.a.node.side.size, 1);

  // The honest block on the same parent as the bad one then wins as it should.
  const b2 = w.b.miner.mine();
  assert.deepEqual(w.give(w.a, b2.block).reorg, { fork, left: 1, taken: 2, returned: 1 });
  w.same();
});

test('a block off the tip is held only whole and as its header names it: another body cannot stand in for it', () => {
  const w = world();
  const [c1] = w.fund(1);
  // R163: a block holds what its parent named and commits what its parent seated (SY-15 A). b
  // sends a spend and mines the block that names it and seats one share of bob's, which a takes
  // too: that block is the fork. a, which never saw the spend, holds nothing on it.
  assert.deepEqual(w.b.node.submitTx(w.spend(w.b, c1, w.bob)), { ok: true });
  const riding = honestDagShare({ dag: w.b.node.dag, keys: w.bob, tier: 1, template: { ...w.b.node.block(w.b.node.height).template } });
  assert.equal(w.give(w.a, w.b.miner.mine({ seats: [riding], limit: w.b.node.ledger.blockBytesLimit() }).block).ok, true);
  const fork = w.a.node.height;
  const parent = w.a.node.tip;
  const a1 = w.a.miner.mine();
  // b's block on the same parent: the spend and bob's share ride in it.
  const t = parent.timeMs + 90_000n;
  w.b.clock.ms = t;
  const big = (more) => attackNodeBlock({ node: w.b.node, keys: w.carol, timeMs: t, tier: shareTopTier(w.b.node.dag.bitsRule(parent, t)) }, 'template', (tpl) => ({ ...tpl, bytes: BigInt(MAX_FRESH_BLOCK_BYTES) + more }));
  const bigBlocks = [big(1n), big(0n)];
  const b1 = w.b.miner.mine({ limit: w.b.node.ledger.blockBytesLimit(), timeMs: t });
  assert.deepEqual([b1.txs.length, b1.block.shares.map((s) => headerId(s.header))], [1, [riding.id]]);
  const b2 = w.b.miner.mine();
  const before = stateOf(w.a.node);

  // b1's header, its work done, with something else in place of what it names. None is held,
  // none is remembered against the header, and the node is as it was.
  const refused = (block, reason, index = -1) => {
    assert.deepEqual(w.give(w.a, block), { ok: false, reason, index });
    assert.equal(w.a.node.side.size, 0);
    assert.equal(w.a.node.sideBytes, 0);
    assert.equal(w.a.node.bad.size, 0);
    assert.ok(stateOf(w.a.node).equals(before));
  };
  refused(attackDagWire(b1.block, 'txs', () => []), 'block_template');
  refused(attackDagWire(b1.block, 'txs', (txs) => [...txs, ...txs]), 'block_template');
  // The same transaction with other bytes for its proof, 60 MiB of them.
  refused(attackDagWire(b1.block, 'txs', ([tx]) => [attackQTx(tx, 'proof', () => ({ junk: Buffer.alloc(60 * 1024 * 1024) }))]), 'block_template');
  // The same ciphertext bytes cut at another place: the same bytes in a row, the same count of
  // bytes, but not the two ciphertexts the header names (C-848 item 1).
  const recut = ([first, second]) => [Buffer.concat([first, second.subarray(0, 10)]), second.subarray(10)];
  refused(attackDagWire(b1.block, 'txs', ([tx]) => [attackQTx(tx, 'cts', recut)]), 'malformed:qr_body_cts');
  refused(attackDagWire(b1.block, 'txs', ([tx]) => [attackQTx(tx, 'cts', ([first, second]) => [Buffer.concat([first, second])])]), 'malformed:qr_body_cts');
  refused(attackDagWire(b1.block, 'txs', ([tx]) => [attackQTx(tx, 'cts', ([first, second]) => [first, second, Buffer.alloc(0)])]), 'malformed:qr_body_cts');
  // A template with one thing more than a template holds.
  refused(attackDagWire(b1.block, 'template', (tpl) => ({ ...tpl, more: Buffer.alloc(1 << 20) })), 'malformed:qr_body_parts');
  refused(attackDagWire(b1.block, 'shares', () => []), 'dag_root');
  refused(attackDagWire(b1.block, 'shares', (shares) => [attackDagWire(shares[0], 'template', (tpl) => ({ ...tpl, noteRoot: H('emptyLeaf') }))]), 'share_coinbase', 0);
  refused(attackDagWire(b1.block, 'template', (tpl) => ({ ...tpl, noteRoot: H('emptyLeaf') })), 'share_coinbase');
  refused(attackDagWire(b1.block, 'coinbase', () => a1.block.coinbase), 'share_coinbase');

  // A block mined over a template that names more than a fresh block may count is not held;
  // one that names the most allowed is held to its transactions like any other.
  refused(bigBlocks[0].block, 'block_bytes');
  refused(bigBlocks[1].block, 'block_template');

  // The block itself is then held, and its branch is taken when it has more work.
  assert.deepEqual(w.give(w.a, b1.block), { ok: true, side: true, id: b1.id });
  assert.equal(w.give(w.a, b1.block).reason, 'block_known');
  assert.deepEqual(w.give(w.a, b2.block).reorg, { fork, left: 1, taken: 2, returned: 0 });
  w.same();
});

// (The lists of a block name its shares and seats by their headers alone, so each is held to its own
// header before the block is held.)
test('a copy of a branch block with a seat, a share or its own coinbase changed is refused before it is held, and the honest block of that id is taken: the node goes over to the heavier branch as one that never saw the copy', () => {
  const w = world();
  const first = w.common();
  const share = () => honestDagShare({ dag: w.b.node.dag, keys: w.bob, tier: 1, template: { ...w.b.node.block(w.b.node.height).template } });
  const seating = w.b.miner.mine({ seats: [share()] });
  assert.equal(w.give(w.a, seating.block).ok, true);
  const fork = w.a.node.height;
  const a1 = w.a.miner.mine();
  const branch = [];
  for (let i = 0; i < 2; i++) branch.push(w.b.miner.mine({ seats: [share()] }));
  for (const m of branch) assert.deepEqual([m.block.shares.length, m.block.seats.length], [1, 1]);

  const flipped = (b) => Buffer.concat([b.subarray(0, -1), Buffer.from([b[b.length - 1] ^ 1])]);
  const other = (s) => attackDagWire(s, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped));
  const more = (x) => attackDagWire(x, 'more', () => 1n);
  const lies = [
    ['a seat with another coinbase', 'seats', ([s]) => [other(s)], 'block_parts', -1],
    ['a seat with a part more', 'seats', ([s]) => [more(s)], 'block_parts', -1],
    ['a seat with a part more in its coinbase', 'seats', ([s]) => [attackDagWire(s, 'coinbase', more)], 'block_parts', -1],
    ['a share with another coinbase', 'shares', ([s]) => [other(s)], 'share_coinbase', 0],
    ['a share with a part more', 'shares', ([s]) => [more(s)], 'malformed:share', 0],
    ['a part more in its own coinbase', 'coinbase', more, 'block_parts', -1],
  ];
  const before = stateOf(w.a.node);
  for (const [i, m] of branch.entries()) {
    for (const [what, field, breakIt, reason, index] of lies) {
      assert.deepEqual(w.give(w.a, attackDagWire(m.block, field, breakIt)), { ok: false, reason, index }, `block ${i + 1}: ${what}`);
      assert.deepEqual([w.a.node.side.size, w.a.node.bad.size], [i, 0], `block ${i + 1}: ${what}`);
    }
    assert.ok(stateOf(w.a.node).equals(before));
    const r = w.give(w.a, m.block);
    if (i === 0) assert.deepEqual(r, { ok: true, side: true, id: m.id });
    else assert.deepEqual(r.reorg, { fork, left: 1, taken: 2, returned: 0 }, r.reason);
  }
  w.same();
  // A node that never saw a copy.
  const c = devNode();
  for (const { block } of [first, seating, a1, ...branch]) assert.equal(w.give(c, block).ok, true);
  assert.deepEqual(c.node.tip.id, w.a.node.tip.id);
  assert.ok(stateOf(c.node).equals(stateOf(w.a.node)));
});

// (What is thrown while a block is judged is called `malformed:`, whoever's fault it is; and a node
// may lack a verifier, or fail to write a proof's public inputs. None of it is the block's.)
test('a branch block that could not be judged for a fault of the node itself is not known as bad: given again when the fault is over, the branch is taken', () => {
  const crash = () => { throw new Error('x'); };
  const faults = [
    ['malformed:x', (v) => { v.answer = crash; }],
    ['malformed:x', (v, dag, header) => {
      const rule = dag.checkBlock;
      dag.checkBlock = (block) => (block.header.equals(header) ? crash() : rule.call(dag, block));
    }],
    ['spend_proof:no_verifier', (v) => { v.answer = () => ({ ok: false, reason: 'no_verifier' }); }],
    ['spend_proof:public_inputs', (v) => { v.answer = () => ({ ok: false, reason: 'public_inputs' }); }],
  ];
  for (const [i, [reason, fail]] of faults.entries()) {
    const v = { answer: null };
    const w = world({ a: { verifiers: { verifySpend: (pub, proof) => (v.answer ? v.answer() : referenceVerifySpend(pub, proof)) } } });
    const [c1] = w.fund(1);
    // b sends a spend and mines the block that names it, which a takes too: the fork.
    assert.deepEqual(w.b.node.submitTx(w.spend(w.b, c1, w.bob)), { ok: true });
    assert.equal(w.give(w.a, w.b.miner.mine({ limit: w.b.node.ledger.blockBytesLimit() }).block).ok, true);
    const fork = w.a.node.height;
    const a1 = w.a.miner.mine();
    const [b1, b2] = [w.b.miner.mine(), w.b.miner.mine()];
    assert.equal(b1.txs.length, 1);
    const before = stateOf(w.a.node);
    fail(v, w.a.node.dag, b1.block.header);
    for (const time of [1, 2]) {
      const what = `fault ${i}, time ${time}`;
      if (time === 2) w.a.clock.ms += AGAIN_MS;
      assert.deepEqual(w.give(w.a, b1.block), { ok: true, side: true, id: b1.id }, what);
      assert.equal(w.give(w.a, b2.block).reason, `reorg_refused:${reason}`, what);
      assert.deepEqual([w.a.node.halted, w.a.node.bad.size, w.a.node.side.size], [null, 0, 0], what);
      assert.deepEqual(w.a.node.tip.id, a1.id, what);
      assert.ok(stateOf(w.a.node).equals(before), what);
      // Given again at once, the block that could not be judged or the one after it: tried, no more.
      for (const again of [b1, b2, b1]) assert.deepEqual(w.give(w.a, again.block), TRIED, what);
      assert.deepEqual([w.a.node.halted, w.a.node.bad.size, w.a.node.side.size], [null, 0, 0], what);
    }
    v.answer = null;
    delete w.a.node.dag.checkBlock;
    w.a.clock.ms += AGAIN_MS;
    assert.deepEqual(w.give(w.a, b1.block), { ok: true, side: true, id: b1.id }, `fault ${i} over`);
    assert.deepEqual(w.give(w.a, b2.block).reorg, { fork, left: 1, taken: 2, returned: 0 }, `fault ${i} over`);
    w.same();
  }
});

test('a reorg on disk: from an older snapshot, the folder follows, and the node comes back on the new chain', () => {
  const dir = join(WORK, 'reorg');
  const store = () => new DiskStore({ dir, keepRecent: 2, sparseEvery: 4 });
  const w = world({ a: { store: store() } });
  for (let i = 0; i < 9; i++) w.common();
  const fork = w.a.node.height;
  // Seven blocks on a, eight on b: the fork is below every recent snapshot of a's.
  for (let i = 0; i < 7; i++) w.a.miner.mine();
  const branch = [];
  for (let i = 0; i < 8; i++) branch.push(w.b.miner.mine());
  for (const m of branch.slice(0, 7)) assert.deepEqual(w.give(w.a, m.block), { ok: true, side: true, id: m.id });
  assert.deepEqual(w.give(w.a, branch[7].block).reorg, { fork, left: 7, taken: 8, returned: 0 });
  w.same();

  // Opened anew on its folder, the node is on the new chain, and goes on with it.
  const again = devNode({ store: store(), clock: w.a.clock });
  assert.equal(again.node.height, fork + 8);
  assert.ok(stateOf(again.node).equals(stateOf(w.b.node)));
  assert.equal(again.node.work, w.b.node.work);
  for (let h = 1; h <= again.node.height; h++) assert.deepEqual(again.node.block(h), w.b.node.block(h));
  const next = w.b.miner.mine();
  again.clock.ms = w.b.clock.ms;
  assert.equal(again.node.acceptBlock(next.block).ok, true);
  assert.ok(stateOf(again.node).equals(stateOf(w.b.node)));
  // A block on a parent the node has never seen is not held.
  const far = devNode();
  const elsewhere = honestNodeMiner({ node: far.node, keys: w.bob, clock: far.clock });
  elsewhere.mine();
  assert.equal(w.give(again, elsewhere.mine().block).reason, 'block_orphan');
});

test('how deep a reorg may go: not below the blocks whose proofs are gone, and not to a parent 1,000 blocks down', () => {
  assert.equal(REORG_MAX_DEPTH, PROOF_PRUNE_DEPTH);
  // Snapshots far apart, so that going back means applying stored blocks again.
  const far = () => new MemoryStore({ snapshotEvery: 50, keepRecent: 2, sparseEvery: 1_000_000 });
  const w = world({ a: { store: far() }, b: { store: far() } });
  // A third node takes the first ten blocks and mines its own eleventh.
  const low = devNode();
  for (let i = 0; i < 40; i++) {
    const made = w.common();
    if (i < 10) assert.equal(w.give(low, made.block).ok, true);
  }
  const eleventh = honestNodeMiner({ node: low.node, keys: w.bob, clock: low.clock }).mine();
  const fork = w.a.node.height;
  // a: 1,000 blocks more, a few of them late, so that b's 1,000 on time carry more work.
  w.a.miner.mine({ timeMs: w.a.node.tip.timeMs + ASERT_HALFLIFE_MS });
  while (w.a.node.height < fork + PROOF_PRUNE_DEPTH) w.a.miner.mine();
  // a has pruned by itself every block 1,000 or more below its tip (C-1194).
  assert.equal(w.a.node.store.prunedTo(), fork);
  const before = stateOf(w.a.node);
  const tip = w.a.node.tip.id;
  const branch = [];
  while (branch.length < PROOF_PRUNE_DEPTH) branch.push(w.b.miner.mine());
  assert.ok(w.b.node.work > w.a.node.work);
  let last;
  for (const m of branch) last = w.give(w.a, m.block);
  // The branch is heavier, but the blocks between a's nearest snapshot and the fork have lost
  // their proofs: a cannot check them again, and stays.
  assert.deepEqual(last, { ok: false, reason: 'reorg_too_deep', index: -1 });
  // That is an answer, not a fault of the moment: the branch is not tried again when asked.
  assert.equal(w.give(w.a, branch[branch.length - 1].block).reason, 'block_known');
  assert.ok(stateOf(w.a.node).equals(before));
  assert.deepEqual(w.a.node.tip.id, tip);
  assert.equal(w.a.node.halted, null);
  // A block on block 10, more than 1,000 below the tip: its parent is not one a node goes
  // back to.
  assert.equal(w.give(w.a, eleventh.block).reason, 'block_orphan');
  // b, which took no late block, takes a's whole chain as a branch and stays too.
  assert.equal(w.b.node.height, fork + PROOF_PRUNE_DEPTH);
});

// A spend verifier that can be made to give no verdict, as a real one does when its process
// cannot run or runs out of time.
function flaky() {
  const f = { down: false, calls: 0 };
  f.verifySpend = (pub, proof) => {
    f.calls += 1;
    return f.down ? { ok: false, reason: 'verifier_error' } : referenceVerifySpend(pub, proof);
  };
  return f;
}

test('a fault of the node itself is no verdict on a branch: the branch stays held and is taken when asked again', () => {
  // A verifier that gives no verdict while a branch block is checked.
  const v = flaky();
  const w = world({ a: { verifiers: { verifySpend: v.verifySpend } } });
  const [c1] = w.fund(1);
  // R163: b sends a spend and mines the block that names it, which a takes too: the fork.
  assert.deepEqual(w.b.node.submitTx(w.spend(w.b, c1, w.bob)), { ok: true });
  assert.equal(w.give(w.a, w.b.miner.mine({ limit: w.b.node.ledger.blockBytesLimit() }).block).ok, true);
  const fork = w.a.node.height;
  const a1 = w.a.miner.mine();
  const b1 = w.b.miner.mine();
  assert.equal(b1.txs.length, 1);
  const b2 = w.b.miner.mine();
  const before = stateOf(w.a.node);
  const unmoved = () => {
    assert.ok(stateOf(w.a.node).equals(before));
    assert.deepEqual(w.a.node.tip.id, a1.id);
    assert.equal(w.a.node.halted, null);
    assert.equal(w.a.node.bad.size, 0);
    assert.deepEqual([...w.a.node.side.keys()].sort(), [b1.id, b2.id].map((id) => id.toString('hex')).sort());
  };
  assert.deepEqual(w.give(w.a, b1.block), { ok: true, side: true, id: b1.id });
  v.down = true;
  assert.deepEqual(w.give(w.a, b2.block), { ok: false, reason: 'reorg_refused:spend_proof:verifier_error', index: 0 });
  unmoved();
  // Asked again while the verifier is still down: tried a moment ago, and nothing is given up.
  assert.deepEqual(w.give(w.a, b2.block), TRIED);
  unmoved();
  v.down = false;
  w.a.clock.ms += AGAIN_MS;
  assert.deepEqual(w.give(w.a, b2.block).reorg, { fork, left: 1, taken: 2, returned: 0 });
  w.same();
  // A held block that is not owed another try is known, as before.
  assert.equal(w.give(w.a, a1.block).reason, 'block_known');

  // A share a little ahead of the clock seated in a branch block (R163, SY-15 A): the branch
  // waits for the clock. Where its time comes sooner than the wait between two tries on one tip is
  // over, it waits that out.
  const t = w.b.node.tip.timeMs + 90_000n;
  w.b.clock.ms = t + 1n;
  const template = { ...w.b.node.block(w.b.node.height).template };
  const ahead = honestDagShare({ dag: w.b.node.dag, keys: w.bob, tier: 1, template, timeMs: t + HEADER_AHEAD_MS + 1n });
  const x1 = w.a.miner.mine({ timeMs: t });
  const y1 = honestNodeBlock({ node: w.b.node, keys: w.carol, seats: [ahead], timeMs: t, tier: shareTopTier(w.b.node.dag.bitsRule(w.b.node.tip, t)) });
  assert.equal(y1.block.seats.length, 1);
  assert.equal(w.b.node.acceptBlock(y1.block).ok, true);
  const y2 = w.b.miner.mine({ timeMs: t + 2n });
  w.a.clock.ms = t;
  assert.deepEqual(w.a.node.acceptBlock(y1.block), { ok: true, side: true, id: y1.id });
  assert.deepEqual(w.a.node.acceptBlock(y2.block), { ok: false, reason: 'reorg_refused:seat:share_time_ahead', index: 0 });
  assert.deepEqual(w.a.node.tip.id, x1.id);
  assert.equal(w.a.node.bad.size, 0);
  for (const wait of [1n, AGAIN_MS - 1n]) {
    w.a.clock.ms = t + wait;
    assert.deepEqual(w.a.node.acceptBlock(y2.block), TRIED);
    assert.deepEqual(w.a.node.tip.id, x1.id);
  }
  w.a.clock.ms = t + AGAIN_MS;
  assert.deepEqual(w.a.node.acceptBlock(y2.block).reorg, { fork: fork + 2, left: 1, taken: 2, returned: 0 });
  w.same();
});

test('a verifier that gives no verdict on the node\'s own stored block does not stop the node: the reorg waits', () => {
  // Snapshots far apart and a memo of one verdict, so going back means checking stored
  // spends again.
  const far = () => new MemoryStore({ snapshotEvery: 500, keepRecent: 2, sparseEvery: 1_000_000 });
  const v = flaky();
  const w = world({ a: { store: far(), verifyMemo: 1, verifiers: { verifySpend: v.verifySpend } } });
  const [c1, c2] = w.fund(2);
  for (const c of [c1, c2]) {
    assert.deepEqual(w.a.node.submitTx(w.spend(w.a, c, w.bob)), { ok: true });
    assert.equal(w.commonHeld({ limit: w.a.node.ledger.blockBytesLimit() }).txs.length, 1);
  }
  const fork = w.a.node.height;
  const a1 = w.a.miner.mine();
  const b1 = w.b.miner.mine();
  const b2 = w.b.miner.mine();
  const before = stateOf(w.a.node);
  assert.deepEqual(w.give(w.a, b1.block), { ok: true, side: true, id: b1.id });
  v.down = true;
  const calls = v.calls;
  assert.deepEqual(w.give(w.a, b2.block), { ok: false, reason: 'reorg_refused:spend_proof:verifier_error', index: 0 });
  assert.ok(v.calls > calls, 'a stored spend was checked again');
  assert.equal(w.a.node.halted, null);
  assert.ok(stateOf(w.a.node).equals(before));
  assert.deepEqual(w.a.node.tip.id, a1.id);
  assert.equal(w.a.node.store.height(), fork + 1);
  assert.equal(w.a.node.side.size, 2);
  v.down = false;
  w.a.clock.ms += AGAIN_MS;
  assert.deepEqual(w.give(w.a, b2.block).reorg, { fork, left: 1, taken: 2, returned: 0 });
  w.same();
});

test('the shares of the blocks a node leaves go back to its share pool, as far as the new chain still takes them', () => {
  // A miner whose share rode in a block that lost, committed or seated (R163, SY-15 A), keeps
  // its share: the next block of the chain that won can seat it, and the block after commit it.
  const w = world();
  for (let i = 0; i < 3; i++) w.common();
  const fork = w.a.node.height;
  const share = (node, keys) => honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(node.height).template } });
  const byId = (list) => list.sort((x, y) => Buffer.compare(x.id, y.id));
  // a's two blocks: the first seats two shares built on the common parent, the second commits
  // them and seats one built on a's first block and a third built on the common parent.
  const [s1, s2] = byId([share(w.a.node, w.bob), share(w.a.node, w.bob)]);
  const s5 = share(w.a.node, w.bob);
  const a1 = w.a.miner.mine({ seats: [s1, s2] });
  const s3 = share(w.a.node, w.bob);
  const a2 = w.a.miner.mine({ seats: [s3, s5] });
  assert.deepEqual([a1.block.seats.length, a1.block.shares.length, a2.block.shares.length, a2.block.seats.length, w.a.node.shares.size], [2, 0, 2, 2, 0]);
  // And one share waits in a's pool, built on a's second block.
  const s4 = share(w.a.node, w.bob);
  w.a.clock.ms = w.a.node.tip.timeMs + 90_000n;
  assert.deepEqual(w.a.node.submitShare(s4.wire), { ok: true, id: s4.id });
  // b's three blocks on the same parent; the first seats one of the two shares itself, and the
  // second commits it.
  const b1 = w.b.miner.mine({ seats: [s1] });
  const b2 = w.b.miner.mine();
  const b3 = w.b.miner.mine();
  assert.deepEqual([b1.block.seats.length, b2.block.shares.map((s) => headerId(s.header))], [1, [s1.id]]);
  for (const held of [b1, b2]) assert.equal(w.give(w.a, held.block).ok, true);
  assert.deepEqual(w.give(w.a, b3.block).reorg, { fork, left: 2, taken: 3, returned: 0 });
  w.same();
  // Back in the pool: the shares the new chain has not committed and whose parent it has, the
  // one a left block committed (s2) and the one a left block only seated (s5). Not the one it
  // has committed, nor the one whose parent is a block that was left.
  // The share that waited on a block now left is gone from the pool too.
  assert.deepEqual(
    [w.a.node.shares.size, w.a.node.shares.has(s2.id), w.a.node.shares.has(s5.id), w.a.node.shares.has(s1.id), w.a.node.shares.has(s3.id), w.a.node.shares.has(s4.id)],
    [2, true, true, false, false, false],
  );
  // b never saw those shares; a's next block seats them, and b takes the block. a keeps them in
  // its pool until a block commits them.
  assert.equal(w.b.node.shares.size, 0);
  const next = w.a.miner.mine({ pool: true });
  assert.deepEqual(next.block.seats.map((s) => headerId(s.header)), byId([s2, s5]).map((s) => s.id));
  assert.equal(w.give(w.b, next.block).ok, true);
  w.same();
  assert.equal(w.a.node.shares.size, 2);
  // The block after it commits them, and b takes it.
  const after = w.a.miner.mine();
  assert.deepEqual(after.block.shares.map((s) => headerId(s.header)), byId([s2, s5]).map((s) => s.id));
  assert.equal(w.give(w.b, after.block).ok, true);
  w.same();
  assert.equal(w.a.node.shares.size, 0);
});

// ---- One try at a time ---------------------------------------------------------------------------
//
// A branch that could not be taken, for a reason that is no verdict on it, is tried again only when
// the tip has moved or AGAIN_MS have passed: each try is the way back to the fork, the branch judged
// and the way back to the tip. Until then every giver is told that it was tried (TRIED), at no work.

// How often the node went back to a stored state, and how many blocks it judged, since last asked.
function triesOf(node, store) {
  const did = { back: 0, judged: 0 };
  const state = store.state.bind(store);
  store.state = (height) => {
    did.back += 1;
    return state(height);
  };
  const applyBlock = node.payout.applyBlock.bind(node.payout);
  node.payout.applyBlock = (...args) => {
    did.judged += 1;
    return applyBlock(...args);
  };
  return () => {
    const { back, judged } = did;
    Object.assign(did, { back: 0, judged: 0 });
    return [back, judged];
  };
}
// a on a block of its own, and b's two blocks beside it, a heavier branch a cannot take. how:
// 'late': the first seats a share dated ahead of the clock, whose time comes at `come`; 'size': the
// second holds a batch of a size no rule allows (over(timeMs): another such block, of this time).
function untaken(how) {
  const store = new MemoryStore({ snapshotEvery: 1, keepRecent: 1000 });
  const w = world({ a: { store } });
  const coins = how === 'size' ? w.fund(2) : [];
  w.common();
  const { node, clock } = w.b;
  const t = node.tip.timeMs + 90_000n;
  const come = t + 400_000n;
  w.a.miner.mine({ timeMs: t });
  let over = null;
  const blocks = [];
  const add = (block) => {
    blocks.push({ block, id: headerId(block.header) });
    return block;
  };
  if (how === 'late') {
    const seat = honestDagShare({ dag: node.dag, keys: w.bob, tier: shareFloorTier(node.dag.bitsRule(node.tip, come)), template: { ...node.block(node.height).template }, timeMs: come });
    clock.ms = come;
    const first = add(honestNodeBlock({ node, keys: w.carol, seats: [seat], timeMs: t, tier: shareTopTier(node.dag.bitsRule(node.tip, t)) }).block);
    assert.equal(node.acceptBlock(first).ok, true);
    const second = add(honestNodeBlock({ node, keys: w.carol, timeMs: t + 90_000n, tier: shareTopTier(node.dag.bitsRule(node.tip, t + 90_000n)) }).block);
    assert.deepEqual([first.seats.length, second.shares.length], [1, 1]);
    assert.equal(node.acceptBlock(second).ok, true);
  } else {
    add(w.b.miner.mine({ timeMs: t }).block);
    const pay = (coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: w.bob.address(1).addr, value: 1_000n }, { addr: w.alice.address(2).addr, value: coin.note.value - 1_100n }] });
    const { batch } = honestQBatch({ ledger: node.ledger, spends: coins.map(pay) });
    const nine = attackQTx(batch, 'txs', ([one]) => Array(9).fill(one));
    const roots = tierRoots(blockBody([nine], referenceProofWire));
    const bytes = BigInt(blockBytes([nine], referenceProofBytes));
    over = (timeMs) => {
      const { block } = attackNodeBlock({ node, keys: w.carol, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }, 'template', (own) => ({
        ...own, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof, items: 1n, bytes: own.bytes + bytes,
      }));
      return attackDagWire(block, 'txs', () => [nine]);
    };
    add(over(t + 90_000n));
  }
  w.a.clock.ms = timeOf(blocks[1].block);
  const reason = how === 'late' ? 'reorg_refused:seat:share_time_ahead' : 'reorg_refused:malformed:qr_batch_size';
  return { w, store, blocks, over, refusal: { ok: false, reason, index: 0 } };
}
const HOW = ['late', 'size'];

test('a branch that could not be taken, for a reason that is no verdict on it, is tried once on a tip, however often its last block is given: after that the answer is that it was tried, at no work, and the node stays where it is', () => {
  assert.equal(nodeRules.REORG_AGAIN_MS, AGAIN_MS);
  for (const how of HOW) {
    const { w, store, blocks: [b1, b2], refusal } = untaken(how);
    const { node, clock } = w.a;
    const before = stateOf(node);
    const tries = triesOf(node, store);
    assert.deepEqual(node.acceptBlock(b1.block), { ok: true, side: true, id: b1.id }, how);
    assert.deepEqual(tries(), [0, 0], how);
    const stays = (what) => {
      assert.ok(stateOf(node).equals(before), what);
      assert.deepEqual([node.halted, node.bad.size], [null, 0], what);
    };
    assert.deepEqual(node.acceptBlock(b2.block), refusal, how);
    const [back, judged] = tries();
    assert.deepEqual([back, judged > 0], [1, true], how);
    stays(how);
    const from = clock.ms;
    for (const wait of [0n, 0n, 1n, AGAIN_MS - 1n]) {
      clock.ms = from + wait;
      // (The block before it is held still: known.)
      assert.equal(node.acceptBlock(b1.block).reason, 'block_known', `${how}, after ${wait} ms`);
      assert.deepEqual(node.acceptBlock(b2.block), TRIED, `${how}, after ${wait} ms`);
      assert.deepEqual(tries(), [0, 0], `${how}, after ${wait} ms`);
      stays(`${how}, after ${wait} ms`);
    }
    // The time has passed: tried once more, and the wait begins again.
    clock.ms = from + AGAIN_MS;
    for (const [answer, back2] of [[refusal, 1], [TRIED, 0]]) {
      assert.deepEqual(node.acceptBlock(b2.block), answer, how);
      assert.equal(tries()[0], back2, how);
      stays(how);
    }
  }
});

test('a branch that could not be taken is tried again at once when the node\'s clock has gone back since: the wait is counted from a time that has been', () => {
  for (const how of HOW) {
    const { w, store, blocks: [b1, b2], refusal } = untaken(how);
    const { node, clock } = w.a;
    const tries = triesOf(node, store);
    node.acceptBlock(b1.block);
    assert.deepEqual(node.acceptBlock(b2.block), refusal, how);
    assert.equal(tries()[0], 1, how);
    clock.ms -= 1n;
    assert.deepEqual(node.acceptBlock(b2.block), refusal, how);
    assert.equal(tries()[0], 1, `${how}: tried again`);
    // And the wait begins there.
    node.acceptBlock(b2.block);
    assert.equal(tries()[0], 0, how);
  }
});

test('a branch that could not be taken is tried again when the tip has moved, and by a node opened anew, however little time has passed', () => {
  const { w, store, blocks: [b1, b2], refusal } = untaken('late');
  const { node, clock } = w.a;
  // The branch's third block: still heavier than a's chain when that has two.
  const third = w.b.node.tip.timeMs + 1n;
  const b3 = honestNodeBlock({ node: w.b.node, keys: w.carol, timeMs: third, tier: shareTopTier(w.b.node.dag.bitsRule(w.b.node.tip, third)) }).block;
  const tries = triesOf(node, store);
  const now = clock.ms;
  node.acceptBlock(b1.block);
  // (Each block that makes the branch longer is one try of its own.)
  for (const block of [b2.block, b3]) {
    assert.deepEqual(node.acceptBlock(block), refusal);
    assert.equal(tries()[0], 1);
    assert.deepEqual(node.acceptBlock(block), TRIED);
    assert.equal(tries()[0], 0);
  }
  const x2 = w.a.miner.mine({ timeMs: node.tip.timeMs + 90_000n });
  clock.ms = now;
  tries();
  assert.deepEqual(node.acceptBlock(b3), refusal);
  assert.equal(tries()[0], 1, 'the tip has moved: tried again');
  assert.deepEqual(node.acceptBlock(b3), TRIED);
  assert.equal(tries()[0], 0);
  assert.deepEqual([node.tip.id, node.halted], [x2.id, null]);
  // Nothing of it is kept past a restart.
  const again = devNode({ store, clock });
  const after = triesOf(again.node, store);
  for (const block of [b1.block, b2.block]) assert.equal(again.node.acceptBlock(block).side, true);
  after();
  assert.deepEqual(again.node.acceptBlock(b3), refusal);
  assert.equal(after()[0], 1);
});

test('a node remembers no more than 1,024 branches it could not take: past that the one it has held longest is tried again', () => {
  const { w, store, blocks: [b1, b2], over, refusal } = untaken('size');
  const { node } = w.a;
  const tries = triesOf(node, store);
  node.acceptBlock(b1.block);
  const time = timeOf(b2.block);
  assert.deepEqual(node.acceptBlock(b2.block), refusal);
  let last;
  for (let i = 1n; i <= 1023n; i += 1n) {
    last = over(time + i);
    assert.deepEqual(node.acceptBlock(last), refusal);
  }
  assert.equal(tries()[0], 1024);
  for (const block of [b2.block, last]) assert.deepEqual(node.acceptBlock(block), TRIED);
  assert.equal(tries()[0], 0);
  assert.deepEqual(node.acceptBlock(over(time + 1024n)), refusal);
  assert.equal(tries()[0], 1);
  assert.deepEqual(node.acceptBlock(last), TRIED);
  assert.equal(tries()[0], 0);
  assert.deepEqual(node.acceptBlock(b2.block), refusal);
  assert.equal(tries()[0], 1);
});
