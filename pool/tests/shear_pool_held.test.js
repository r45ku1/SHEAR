// A pool that starts, or starts again, after its Sentinel node was told transactions holds
// them before any block (Owner rule C-1264: every transaction is seen by the network well
// before its first confirmation). The testnet sighting: a pool started again sat at
// `pending: 0` while its Sentinel node held waiting transactions, and the blocks it made named
// none of them. The pool's node dials its Sentinel node and, level with it, asks it for what
// it holds in the open (getHeld, crypto/qr/peer.js).
// The developer book is used so that blocks cost nothing to mine. The upstream node is a
// real node with its own peer layer on loopback.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { itemDigest, blockBody } from '../../crypto/qr/block.js';
import { peerFrame, peerSay } from '../../crypto/qr/peer.js';
import { shareTopTier } from '../../crypto/qr/share_dag.js';
import { honestQClaim, honestNodeBlock, walletKeys } from '../../crypto/qr/dev_kit.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.after(closePeers);

const hex = (b) => b.toString('hex');
const digestOf = (x, tx) => hex(itemDigest(tx, x.node.ledger.book));

async function poolOn(up, clock) {
  const { startShearPool } = await import('../src/shear_boot.js');
  return startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
}
async function mempoolOf(live) {
  const res = await fetch(`http://127.0.0.1:${live.statsPort}/api/mempool`);
  return res.json();
}
// As `settled`, for a check that reads the service.
async function reached(check, what, ms = 20_000) {
  const from = Date.now();
  while (!(await check())) {
    if (Date.now() - from > ms) throw new Error(`not ${what} in time`);
    await new Promise((r) => { setTimeout(r, 20); });
  }
}
// A claim of one freshly credited share of up's miner, to up's own wallet: built, not sent.
function claimOf(up) {
  while (up.miner.credits.length < 1) up.miner.mine({ pool: true });
  up.miner.settle();
  const [share] = up.miner.credits.splice(0, 1);
  return honestQClaim({ ledger: up.node.ledger, shares: [share], addr: up.keys.address(0).addr, fee: 1n }).tx;
}
// The block the pool's node makes next, on its own tip: not given to any node.
function poolBlock(live, clock) {
  const timeMs = live.node.tip.timeMs + 90_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  return honestNodeBlock({ node: live.node, keys: walletKeys(), timeMs, pool: true, tier: shareTopTier(live.node.dag.bitsRule(live.node.tip, timeMs)) });
}
const heldIds = (live) => live.node.mempool.entries.map((e) => e.id).sort();

test('a pool started, and started again, after its Sentinel node was told a spend and a claim holds both before any block, and the block it makes names both', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  const [coin] = up.fund(1);
  const claim = claimOf(up);
  const spend = up.spend(coin);
  // Into the Sentinel node's mempool alone (the node-level call tells no peer), after its
  // tip was made: named by no block.
  for (const tx of [spend, claim]) assert.deepEqual(up.node.submitTx(tx), { ok: true });
  const want = [spend, claim].map((tx) => digestOf(up, tx)).sort();
  const height = up.node.height;
  let live = null;
  try {
    // (a) The pool starts after the telling.
    live = await poolOn(up, clock);
    await reached(async () => (await mempoolOf(live)).pending === 2, 'pending: 2 at the pool');
    assert.deepEqual(await mempoolOf(live), { ok: true, pending: 2, tip: height, nodesOnline: 1 });
    assert.deepEqual(heldIds(live), want);
    // (b) It starts again: a new node, in memory, that holds nothing until it asks.
    await live.close();
    live = null;
    await settled(() => up.peers.list().length === 0, 'the pool gone from its node');
    live = await poolOn(up, clock);
    await reached(async () => (await mempoolOf(live)).pending === 2, 'pending: 2 at the pool started again');
    assert.deepEqual(await mempoolOf(live), { ok: true, pending: 2, tip: height, nodesOnline: 1 });
    assert.deepEqual(heldIds(live), want);
    assert.equal(up.node.height, height, 'no block was made');
    // (c) The block the pool makes names both, and its node takes it.
    const made = poolBlock(live, clock);
    assert.deepEqual(made.next.map(hex).sort(), want);
    assert.equal(live.peers.acceptBlock(made.block).ok, true);
    await settled(() => up.node.height === height + 1 && up.node.tip.id.equals(live.node.tip.id), 'the block at the Sentinel node');
    assert.deepEqual(up.faults(), []);
  } finally {
    if (live !== null) await live.close();
  }
});

test('a pool started after its Sentinel node was told more than one frame of transactions holds them all before any block, and keeps its link to the node', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  const coins = [];
  while (coins.length < 70) coins.push(...up.fund(Math.min(20, 70 - coins.length)));
  const spends = coins.map((c) => up.spend(c));
  for (const tx of spends) assert.deepEqual(up.node.submitTx(tx), { ok: true });
  const height = up.node.height;
  let live = null;
  try {
    live = await poolOn(up, clock);
    // What the Sentinel node holds is more than one frame (chunkBytes) on the wire: its
    // answer comes in pieces.
    const answer = peerFrame(peerSay.held(spends.map((tx) => blockBody([tx], up.node.proofWire).items[0])));
    assert.ok(answer.length > live.peers.limits.chunkBytes, `${answer.length}`);
    await settled(() => live.node.height === height, 'pool at its node\'s height');
    await reached(async () => (await mempoolOf(live)).pending === 70, 'pending: 70 at the pool', 10_000);
    assert.deepEqual(heldIds(live), spends.map((tx) => digestOf(up, tx)).sort());
    assert.deepEqual([live.peers.list().length, up.events.filter((e) => e.type === 'closed').length, up.faults()], [1, 0, []]);
    assert.equal(up.node.height, height, 'no block was made');
  } finally {
    if (live !== null) await live.close();
  }
});

test('a pool started after its Sentinel node made a tip naming one spend, and was told a claim after it, holds both before any block', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  const [coin] = up.fund(1);
  const claim = claimOf(up);
  const spend = up.spend(coin);
  assert.deepEqual(up.node.submitTx(spend), { ok: true });
  // The Sentinel node's tip names the spend (R163), and the claim comes after it.
  assert.deepEqual(up.mine().next.map(hex), [digestOf(up, spend)]);
  assert.deepEqual(up.node.submitTx(claim), { ok: true });
  const want = [spend, claim].map((tx) => digestOf(up, tx)).sort();
  const height = up.node.height;
  let live = null;
  try {
    live = await poolOn(up, clock);
    await settled(() => live.node.height === height, 'pool at its node\'s height');
    await reached(async () => (await mempoolOf(live)).pending === 2, 'pending: 2 at the pool', 5_000);
    assert.deepEqual(heldIds(live), want);
    assert.equal(up.node.height, height, 'no block was made');
    assert.deepEqual(up.faults(), []);
  } finally {
    if (live !== null) await live.close();
  }
});
