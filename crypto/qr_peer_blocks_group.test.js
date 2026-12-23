// The count of blocks a peer is served (crypto/qr/peer.js blocksTimes), at its edges: the most
// follows the chain as it grows; a peer from afar that comes again is counted with what it had
// (the count is kept for its address group, in memory, and forgotten with time: no peer is
// refused for good), and one of a group that has had the most is told that there are none for
// it now, with no fault laid on it: the one that asks need not be the one that had them; the
// pool on this machine is not counted; and a peer the node dialled has a rate of blocks of its
// own.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { networkInterfaces } from 'node:os';
import { PEER, PEER_MSG as T, peerBlocksGroup } from './qr/peer.js';
import { QPeers as ReleasedPeers } from './qr_dev/v11_2_1/peer.js';
import { newClock, closePeers, peerNode as node, peerTime, timeTo, pause, settled, same, rogue, thrownOut } from './qr_dev/peer_kit.js';

after(closePeers);
const ask = { t: T.getBlocks, from: 1, count: 16, bytes: PEER.askBytes };
const still = () => pause(150);
const blocks = (r) => r.asked(T.block).length;

async function chain(opts) {
  const a = await node(newClock(), opts);
  a.fund(4);
  for (let i = 0; i < 2; i++) a.mine();
  assert.ok(a.node.height >= 16, `a chain of 16 blocks and more (${a.node.height})`);
  return a;
}

test('the most a peer may have follows the chain as it grows: a peer that began when it was short is served the longer chain', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: { blocksTimes: 2, blocksSpare: 4 } });
  const r = await rogue(a);
  r.send(ask);
  await settled(() => blocks(r) === 16, 'the first blocks');
  const before = a.node.height;
  for (let i = 0; i < 60; i++) a.mine();
  assert.ok(a.node.height >= before + 60);
  // Well inside twice the chain as it is now; more than twice the chain as it was.
  const asks = Math.floor((2 * a.node.height - 16) / 16) - 1;
  assert.ok(16 * (asks + 1) > 2 * before + 4 && 16 * (asks + 1) <= 2 * a.node.height + 4);
  for (let i = 1; i <= asks; i++) {
    r.send(ask);
    await settled(() => blocks(r) === 16 * (i + 1), 'answered');
  }
  assert.equal(r.closed, null);
  assert.deepEqual(a.faults(), []);
});

test('the pool on this machine is not counted', async () => {
  const a = await chain({ time: peerTime(), ownPeers: ['127.0.0.1'], limits: { blocksTimes: 1, blocksSpare: 1 } });
  const r = await rogue(a);
  for (let i = 1; i <= 8; i++) {
    r.send(ask);
    await settled(() => blocks(r) === 16 * i, 'answered');
  }
  assert.ok(16 * 8 > a.node.height + 1);
  assert.equal(r.closed, null);
  assert.deepEqual(a.faults(), []);
});

test('a peer the node dialled has a rate of blocks of its own', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: { serveInBlocksPerSec: 1, serveOutBlocksPerSec: 8, serveBurstBlocks: 8, serveStartBlocks: 0 } });
  const far = await rogue(a, { listen: true });
  far.send(ask);
  await still();
  assert.equal(blocks(far), 1);
  await timeTo(time, time.ms + 1000, still);
  assert.ok(blocks(far) >= 8 && blocks(far) <= 10, `a second of its own rate (${blocks(far)})`);
});

// An address of this machine that is not loopback: a peer that comes by it is, to the node, a
// peer from afar (known by that address and the port its link came from).
const outer = () => {
  const address = Object.values(networkInterfaces()).flat().find((i) => i.family === 'IPv4' && !i.internal)?.address;
  assert.equal(typeof address, 'string', 'this test needs an address of this machine that is not loopback');
  return address;
};

const gones = (r) => r.got.filter((m) => m.t === T.gone).length;

test('a peer from afar whose address group has had the most is told there are no blocks for it now, and no fault is laid on it; on a new link it comes with what the group had, not with nothing: until that is forgotten', async () => {
  const time = peerTime();
  const a = await chain({ time, host: '0.0.0.0', limits: { blocksTimes: 2, blocksSpare: 4, blocksWindowMs: 60_000 } });
  const most = 2 * a.node.height + 4;
  // As a peer from afar greets: it names no port, and is known by the port its link came from.
  const afar = { via: outer(), hello: { port: 0 } };
  const r = await rogue(a, afar);
  let had = 0;
  while (had <= most) {
    r.send(ask);
    had += 16;
    await settled(() => blocks(r) === had, 'answered');
  }
  // One too many: answered with the word that there are none, on a link that stays. The peer
  // that asks may be another node of the group than the one that had them (a node that is
  // behind, of this release or an earlier one): it is not hung up on, and not held off.
  r.send(ask);
  await settled(() => gones(r) === 1, 'told there are none');
  assert.deepEqual([blocks(r), r.closed, a.faults()], [had, null, []]);
  // Another link from the group, at once: taken as a peer, and its first ask for blocks is
  // one too many still.
  const again = await rogue(a, afar);
  assert.equal(again.closed, null, 'taken: no peer is refused');
  again.send(ask);
  await settled(() => gones(again) === 1, 'told there are none');
  assert.deepEqual([blocks(again), again.closed, a.faults()], [0, null, []]);
  // A peer of this machine that names its port is another peer, and is served.
  const other = await rogue(a);
  other.send(ask);
  await settled(() => blocks(other) === 16, 'another peer served');
  // With time what it had is forgotten: it is served again.
  await timeTo(time, time.ms + 60_000, still);
  const later = await rogue(a, afar);
  later.send(ask);
  await settled(() => blocks(later) === 16, 'served after the window');
  assert.equal(later.closed, null);
});

// The same word to a node with the peer layer of the release before (crypto/qr_dev/v11_2_1, on
// this tree's node code), which is behind
// and of a group that has had the most: it lays no fault and keeps its link, and when what the
// group had is forgotten and the next block comes, it takes the chain.
test('a node of the release before, behind and of an address group that has had the most, is told there are none for it now: neither lays a fault, the link stays, and it takes the chain when the count is forgotten', async () => {
  const time = peerTime();
  const clock = newClock();
  const a = await node(clock, { time, host: '0.0.0.0', limits: { blocksTimes: 2, blocksSpare: 4, blocksWindowMs: 60_000 } });
  a.fund(4);
  for (let i = 0; i < 2; i++) a.mine();
  const most = 2 * a.node.height + 4;
  // Another program of the group has the most.
  const r = await rogue(a, { via: outer(), hello: { port: 0 } });
  for (let had = 0; had <= most;) {
    r.send(ask);
    had += 16;
    await settled(() => blocks(r) === had, 'answered');
  }
  // The released node dials from the same address, and asks for the chain.
  const o = await node(clock, { Peers: ReleasedPeers });
  assert.notEqual(await o.peers.connect(outer(), a.port), null);
  await settled(() => o.peers.list().length === 1 && a.peers.list().length === 2, 'greeted');
  await still();
  await still();
  assert.deepEqual([o.node.height, o.faults(), a.faults(), o.peers.list().length, a.peers.list().length], [0, [], [], 1, 2]);
  // What the group had is forgotten, and the next block is told: the chain is taken.
  await timeTo(time, time.ms + 60_000, still);
  a.mine();
  await settled(() => same(o, a), 'one chain');
  assert.deepEqual([o.faults(), a.faults(), o.peers.list().length], [[], [], 1]);
});

test('peers that come from this machine and name no port (as every peer of an onion service does) each have a count of their own: one that took too much does not spend the others\'', async () => {
  const time = peerTime();
  const a = await chain({ time, ownPeers: ['127.0.0.9'], limits: { blocksTimes: 1, blocksSpare: 1, blocksWindowMs: 3600_000 } });
  // The pool takes the chain many times over: not counted.
  const pool = await rogue(a, { from: '127.0.0.9', hello: { port: 0 } });
  for (let i = 1; i <= 6; i++) {
    pool.send(ask);
    await settled(() => blocks(pool) === 16 * i, 'the pool is answered');
  }
  assert.deepEqual(a.faults(), []);
  // One peer through the onion service has more than the most, and is hung up on.
  const one = await rogue(a, { hello: { port: 0 } });
  let had = 0;
  while (had <= a.node.height + 1) {
    one.send(ask);
    had += 16;
    await settled(() => blocks(one) === had, 'answered');
  }
  one.send(ask);
  await thrownOut(a, one, 'blocks_much');
  // Another that comes the same way, from the same address, has had nothing: it is served,
  // and so is one from another loopback address.
  const two = await rogue(a, { hello: { port: 0 } });
  two.send(ask);
  await settled(() => blocks(two) === 16, 'another peer of the onion service is served');
  const three = await rogue(a, { from: '127.0.0.3', hello: { port: 0 } });
  three.send(ask);
  await settled(() => blocks(three) === 16, 'and another');
  assert.deepEqual([two.closed, three.closed], [null, null]);
});

test('the counts kept are bounded: a new group takes the place of the oldest', async () => {
  const a = await chain({ time: peerTime(), limits: { blocksGroups: 3 } });
  for (let i = 0; i < 6; i++) {
    const r = await rogue(a);
    r.send({ ...ask, count: 1 });
    await settled(() => blocks(r) === 1, 'answered');
  }
  assert.equal(a.peers.hadBy.size, 3);
  assert.equal(PEER.blocksGroups, 4096);
});

test('a block is counted when the node begins to send it, not when it has gone', async () => {
  // A connection with no bytes to its name and a clock that stands still: the first block
  // goes (it owed nothing yet), the second is begun and waits.
  const a = await chain({ time: peerTime(), limits: { serveInBytesPerSec: 1, serveOutBytesPerSec: 1, serveBurstBytes: 1, serveStartBytes: 0 } });
  const r = await rogue(a, { hello: { port: 0 } });
  r.send(ask);
  await settled(() => blocks(r) === 1, 'the first block');
  await still();
  assert.equal(blocks(r), 1);
  assert.deepEqual([...a.peers.hadBy.values()].map((h) => h.used), [2]);
});

test('whose count it is: a peer from afar by its address group whatever port it names, a peer of this machine by itself', () => {
  const v6 = ['2a01', '4f8'].join(':');
  // (Addresses are put together here, so that no public address is written out in this file.)
  const ip = (...parts) => parts.join('.');
  assert.equal(peerBlocksGroup(ip(11, 2, 3, 4), 30303, 'a/5000'), peerBlocksGroup(ip(11, 2, 3, 9), 0, 'b/5001'));
  assert.notEqual(peerBlocksGroup(ip(11, 2, 3, 4), 0, 'x'), peerBlocksGroup(ip(11, 2, 4, 4), 0, 'x'));
  assert.equal(peerBlocksGroup(`${v6}:aa:1::1`, 0, 'x'), peerBlocksGroup(`${v6}:aa:2::9`, 40000, 'y'));
  assert.notEqual(peerBlocksGroup(`${v6}:aa:1::1`, 0, 'x'), peerBlocksGroup(`${v6}:ab:1::1`, 0, 'x'));
  assert.equal(peerBlocksGroup('127.0.0.1', 30001, '127.0.0.1:30001'), '127.0.0.1:30001');
  // A peer of this machine that names none (one that came through an onion service): its own link.
  assert.equal(peerBlocksGroup('127.0.0.1', 0, '127.0.0.1/5000'), '127.0.0.1/5000');
  assert.notEqual(peerBlocksGroup('127.0.0.1', 0, '127.0.0.1/5000'), peerBlocksGroup('127.0.0.1', 0, '127.0.0.1/5001'));
  assert.equal(peerBlocksGroup('::1', 0, '::1/5000'), '::1/5000');
});
