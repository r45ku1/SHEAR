// How many blocks a node serves one peer (crypto/qr/peer.js). What a peer asks for is already
// paid in bytes (crypto/qr_peer_egress.test.js). Blocks are short when a chain is young, and
// each one served is a read of the store: so a connection is also sent no more than a rate of
// blocks, shared among the peers that came as the bytes are; and one address group is served no
// more than a few times the chain in a window of hours. A peer that asks past that is hung up
// on and held off for the time any fault is (ten minutes, in memory): there is no list of
// peers that are never taken again, and no score. One honest sync is far inside both; many nodes of one address
// group that sync in the same hours share the one count (crypto/qr_peer_blocks_group.test.js).
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { PEER, PEER_MSG as T } from './qr/peer.js';
import { newClock, closePeers, peerNode as node, peerTime, timeTo, pause, settled, same, join, rogue, thrownOut } from './qr_dev/peer_kit.js';

after(closePeers);
const ask = { t: T.getBlocks, from: 1, count: 16, bytes: PEER.askBytes };
const still = () => pause(150);
const blocks = (r) => r.asked(T.block).length;
const PACED = { serveInBlocksPerSec: 2, serveOutBlocksPerSec: 2, serveBurstBlocks: 2, serveStartBlocks: 0 };

async function chain(opts) {
  const a = await node(newClock(), opts);
  a.fund(4);
  for (let i = 0; i < 2; i++) a.mine();
  assert.ok(a.node.height >= 16, `a chain of 16 blocks and more (${a.node.height})`);
  return a;
}

test('a peer that came is sent no more than its rate of blocks: one at once, then the rest only as time passes', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: PACED });
  const r = await rogue(a);
  r.send(ask);
  await still();
  assert.equal(blocks(r), 1, 'one block at once, and owed for');
  for (let i = 0; i < 5; i++) r.send({ t: T.ping });
  await still();
  assert.equal(blocks(r), 1, 'nothing more without time');
  await timeTo(time, time.ms + 1000, still);
  assert.ok(blocks(r) >= 2 && blocks(r) <= 4, `a second's rate (${blocks(r)})`);
  await timeTo(time, time.ms + 10_000, still);
  assert.equal(blocks(r), 16, 'the whole answer in time');
  assert.equal(r.closed, null);
  assert.deepEqual(a.faults(), []);
});

test('the peers that came share one rate of blocks, and an own peer is not paced', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: PACED });
  const r1 = await rogue(a);
  const r2 = await rogue(a);
  r1.send(ask);
  r2.send(ask);
  await still();
  const start = blocks(r1) + blocks(r2);
  assert.equal(start, 2);
  await timeTo(time, time.ms + 4000, still);
  const sent = blocks(r1) + blocks(r2) - start;
  assert.ok(sent >= 6 && sent <= 10, `four seconds of one rate between them (${sent})`);
  assert.ok(blocks(r1) > 1 && blocks(r2) > 1, 'each is sent its share');
  await closePeers();
  const own = await chain({ time: peerTime(), ownPeers: ['127.0.0.1'], limits: PACED });
  const r = await rogue(own);
  r.send(ask);
  await settled(() => blocks(r) === 16, 'the whole answer with the clock still');
  assert.equal(r.closed, null);
});

test('one peer is served the chain a few times over in a window and no more: then it is hung up on and held off, and no other peer is', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: { blocksTimes: 2, blocksSpare: 4, blocksWindowMs: 60_000 } });
  const most = 2 * a.node.height + 4;
  const r = await rogue(a);
  const other = await rogue(a);
  let had = 0;
  // Ask after ask is answered whole while the connection has been served no more than that.
  while (had <= most) {
    r.send(ask);
    had += 16;
    await settled(() => blocks(r) === had, 'answered');
    assert.equal(r.closed, null);
  }
  assert.deepEqual(a.faults(), []);
  // The next ask is one too many.
  r.send(ask);
  await thrownOut(a, r, 'blocks_much');
  assert.equal(blocks(r), had, 'and it is not answered');
  // The same peer, coming again at once, is not taken: the hold of any fault.
  const again = await rogue(a, { greet: false });
  again.hello({ port: r.port });
  await settled(() => again.closed !== null, 'held off');
  assert.ok(a.events.some((e) => e.type === 'closed' && e.reason === 'false_data'));
  // Another peer is served as before.
  other.send(ask);
  await settled(() => blocks(other) === 16, 'another peer served');
  assert.equal(other.closed, null);
  // The hold ends by itself: after it the peer is taken again and served.
  await timeTo(time, time.ms + PEER.falseHoldMs + 1000, still);
  const later = await rogue(a, { hello: { port: r.port } });
  later.send(ask);
  await settled(() => blocks(later) === 16, 'taken and served after the hold');
  assert.equal(later.closed, null);
});

test('what a connection has been served is forgotten with time: a peer that asks the chain again a window later is served', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: { blocksTimes: 1, blocksSpare: 16, blocksWindowMs: 60_000 } });
  const r = await rogue(a);
  for (let round = 0; round < 4; round++) {
    r.send(ask);
    await settled(() => blocks(r) === 16 * (2 * round + 1), 'answered');
    r.send(ask);
    await settled(() => blocks(r) === 16 * (2 * round + 2), 'answered');
    await timeTo(time, time.ms + 60_000, still);
  }
  assert.equal(r.closed, null);
  assert.deepEqual(a.faults(), []);
});

test('an honest node syncs a chain from a node with the shipped limits and no tokens to start with: no fault on either', async () => {
  const shipped = { serveStartBlocks: PEER.serveStartBlocks };
  const a = await chain({ limits: shipped });
  for (let i = 0; i < 24; i++) a.mine();
  const b = await node(a.clock, { name: 'b', limits: shipped });
  await join(b, a);
  await settled(() => same(a, b), 'synced');
  assert.ok(b.node.height >= 40);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('the shipped limits: a connection starts with no blocks, an honest ask fits the burst many times, and a sync has the chain eight times over', () => {
  assert.equal(PEER.serveStartBlocks, 0);
  assert.equal(PEER.serveInBlocksPerSec, 1024);
  assert.equal(PEER.serveOutBlocksPerSec, 256);
  assert.ok(PEER.serveBurstBlocks >= 16 * PEER.maxBlocksAsk);
  assert.equal(PEER.blocksTimes, 8);
  assert.equal(PEER.blocksSpare, 4096);
  assert.equal(PEER.blocksWindowMs, 6 * 60 * 60 * 1000);
});
