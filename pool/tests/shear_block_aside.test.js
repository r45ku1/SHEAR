// A block a worker finds is given to the pool's node at once, but for one case: the pool is
// behind its linked Sentinel node and its node is checking the blocks that node named, which
// go on the pool's own tip. The worker's share is then taken as a share only (shear_share.js,
// shear_boot.js): the chain has a block at that height.
// This file holds the rule to its bounds through the pool's own start, on the developer
// book: not while the pool is level with its Sentinel node, not when the link is gone, and
// counted only once the share is taken. The node's word that it is checking, and the
// Sentinel node's word of its height, are set by the test; the check itself, with a real
// verifier beside the thread, is in sentinel/tests/test_pool_checks_off_thread.js.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { headerId } from '../../crypto/qr/block.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';
import { rig } from './support/stratum_rig.js';

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  await closePeers();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

async function poolBehind() {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const lines = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, log: (line) => lines.push(line) });
  pools.push(live);
  await settled(() => live.ready() && live.node.height === up.node.height, 'pool level with its node');
  const list = live.peers.list.bind(live.peers);
  return {
    up, live, lines,
    aside: () => lines.filter((l) => l.event === 'block_set_aside'),
    // The Sentinel node's word of where it is: `higher` blocks above the pool and `more` work
    // than it, or as it is.
    told: (higher, more = BigInt(higher ?? 0)) => { live.peers.list = higher === null ? list : () => list().map((p) => ({ ...p, height: live.node.height + higher, work: live.node.work + more })); },
    // Another peer beside the Sentinel node (a seed), a block above the pool.
    // (Its row stands first: the Sentinel node's row is found by its key, not by its place.)
    seedAhead: () => { live.peers.list = () => [{ ...list()[0], key: '127.0.0.9:30303', height: live.node.height + 1, work: live.node.work + 1n }, ...list()]; },
    // The link to the Sentinel node gone: a seed's row is still there, as on a pool with seeds.
    gone: () => { const row = { ...list()[0], key: '127.0.0.9:30303' }; live.peers.list = () => [row]; },
    // The pool's node says that blocks for its tip wait to be taken, or says as it is. (The
    // node has the question itself: a stand-in must not hide that it is gone.)
    checking: (on) => {
      assert.equal(typeof Object.getPrototypeOf(live.peers).checkingAhead, 'function');
      if (on) live.peers.checkingAhead = () => true;
      else delete live.peers.checkingAhead;
    },
  };
}

test('behind its Sentinel node, with its node checking the named block: a worker\'s block is taken as a share, the tip stays, and the log counts it', async () => {
  const p = await poolBehind();
  const r = await rig(p.live, { name: 'Rig_Aside-01', socks, dirs });
  const found = r.block();
  const tip = p.live.node.tip.id;
  // (A block above with no more work named: the height alone is "more".)
  p.told(1, 0n);
  p.checking(true);
  assert.equal(p.live.ready(), false);
  assert.deepEqual(await r.send(found), { ok: true });
  assert.ok(p.live.node.tip.id.equals(tip), 'the pool\'s tip is not the worker\'s block');
  assert.deepEqual(p.aside(), [{ event: 'block_set_aside', count: 1 }]);
  assert.equal(p.lines.filter((l) => l.event === 'block_refused').length, 0);
  assert.ok(!JSON.stringify(p.lines).includes('Rig_Aside-01') && !JSON.stringify(p.lines).includes(headerId(found.header).toString('hex')), 'the line names no worker and no id');
  // Passed on to the Sentinel node as a share, on the stem; the same bytes again are refused.
  await settled(() => p.up.events.some((e) => e.type === 'stem' && e.kind === 'share' && e.own === false), 'the share on the node\'s stem');
  assert.deepEqual(await r.send(found), { ok: false, reason: 'share_seen' });
  assert.equal(p.aside().length, 1);
});

test('a worker\'s block set aside whose share is not taken is not counted and not in the log; taken, it is', async () => {
  const p = await poolBehind();
  const r = await rig(p.live, { name: 'Rig_Aside-05', socks, dirs });
  const found = r.block();
  p.told(1);
  p.checking(true);
  // The pool's node refuses the share (the node's word is set by the test, once).
  assert.equal(typeof Object.getPrototypeOf(p.live.peers).submitShare, 'function');
  p.live.peers.submitShare = () => ({ ok: false, reason: 'share_refused' });
  assert.equal((await r.send(found)).ok, false);
  delete p.live.peers.submitShare;
  assert.deepEqual(p.aside(), []);
  assert.deepEqual(await r.send(found), { ok: true });
  assert.deepEqual(p.aside(), [{ event: 'block_set_aside', count: 1 }]);
});

test('level with its Sentinel node a worker\'s block goes to the node though the pool\'s node says it is checking; with more work named at the pool\'s own height it is set aside', async () => {
  const p = await poolBehind();
  const r = await rig(p.live, { name: 'Rig_Aside-02', socks, dirs });
  const found = r.block();
  const height = p.live.node.height;
  // A seed has told of a block above and the pool's node says it is checking; the Sentinel
  // node has named nothing more.
  p.seedAhead();
  p.checking(true);
  assert.deepEqual([p.live.peers.list().length, p.live.ready()], [2, true]);
  assert.equal((await r.send(found)).ok, true);
  assert.ok(p.live.node.tip.id.equals(headerId(found.header)), 'the worker\'s block is the pool\'s tip');
  p.told(null);
  await settled(() => p.up.node.height === height + 1 && p.up.node.tip.id.equals(headerId(found.header)), 'the Sentinel node has it');
  assert.deepEqual(p.aside(), []);
  // The Sentinel node on a branch of more work at the pool's own height: named more, as well.
  // (This holds the work half of the rule alone: that the node is checking is the test's word.)
  p.checking(false);
  await settled(() => p.live.ready(), 'level');
  const s = await rig(p.live, { name: 'Rig_Aside-02b', socks, dirs });
  const next = s.block();
  const tip = p.live.node.tip.id;
  p.told(0, 1n);
  p.checking(true);
  assert.equal(p.live.ready(), false);
  assert.equal((await s.send(next)).ok, true);
  assert.ok(p.live.node.tip.id.equals(tip));
  assert.deepEqual(p.aside(), [{ event: 'block_set_aside', count: 1 }]);
});

test('with the link to its Sentinel node gone, or its node not checking, a worker\'s block goes to the node as before', async () => {
  const p = await poolBehind();
  const r = await rig(p.live, { name: 'Rig_Aside-03', socks, dirs });
  const found = r.block();
  p.gone();
  p.checking(true);
  assert.equal(p.live.ready(), false);
  assert.equal((await r.send(found)).ok, true);
  assert.ok(p.live.node.tip.id.equals(headerId(found.header)), 'the worker\'s block is the pool\'s tip');
  assert.deepEqual(p.aside(), []);
  // Behind, but nothing waits to be taken (the block's parts are still on their way).
  p.told(null);
  p.checking(false);
  await settled(() => p.live.ready() && p.up.node.height === p.live.node.height, 'level again');
  const s = await rig(p.live, { name: 'Rig_Aside-04', socks, dirs });
  const next = s.block();
  p.told(1);
  assert.deepEqual([p.live.ready(), p.live.peers.checkingAhead()], [false, false]);
  assert.equal((await s.send(next)).ok, true);
  assert.ok(p.live.node.tip.id.equals(headerId(next.header)));
  assert.deepEqual(p.aside(), []);
});
