// The way a stem goes, by who gave it (crypto/qr/peer.js).
// Whether stems are opened for an epoch is drawn for each peer that gives them; the node's own (its
// wallet's, its miner's, an own peer's) are never opened by that draw; every copy of a held stem is
// read and answered as a first one is; and every node, whatever peers it has, sends its own to one
// edge at once.
import test from 'node:test';
import assert from 'node:assert/strict';

import { QPeers, PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody, itemDigest } from './qr/block.js';
import { shareFloorTier } from './qr/share_dag.js';
import { walletKeys, honestDagShare } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, rogue, peerTime, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const OWN = '127.0.9.9';
const PASSES = 0.5;
const OPENS = 0.1;
const KNOWN = { ok: false, reason: 'known' };

// A node on a clock the test moves; `draw`: what its random draws give.
async function nodeOf({ draw = PASSES, limits = {}, clock = newClock(), time = peerTime(), ...more } = {}) {
  const x = await peerNode(clock, { time, limits: { askHeld: 0, idleMs: 1e9, embargoMeanMs: 1e9, embargoMaxMs: 1e9, ...limits }, ...more });
  Object.assign(x, { time, draw });
  x.peers.random = () => x.draw;
  return x;
}
const wireOf = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const give = async (x, r, tx) => {
  r.send(peerSay.relay('tx', wireOf(x, tx), true));
  await readAll([r]);
};
// How this peer was sent a payment, or a share: true as a stem, false in the open, in order.
const sent = (x, r, tx) => r.asked(T.tx).filter((m) => m.item.core.equals(wireOf(x, tx).core)).map((m) => m.stem);
const sentShare = (r, share) => r.asked(T.share).filter((m) => m.share.header.equals(share.wire.header)).map((m) => m.stem);
const inOpen = (x, tx) => x.node.mempool.entries.some((e) => e.id === itemDigest(tx, x.node.ledger.book).toString('hex'));
const opens = (x) => x.events.filter((e) => e.type === 'open').length;
// A share a miner makes on the node's tip.
function shareOn(x) {
  const timeMs = x.node.tip.timeMs + 60_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  return honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
}
const ONE_EDGE = [[], [true]];
const byLength = (a, b) => a.length - b.length;

test('whether stems are opened is drawn for each peer that gives them, once an epoch: with one peer\'s opened, another\'s and the node\'s own still go to an edge', async () => {
  const x = await nodeOf();
  const [own, a1, b1, a2, own2, a3] = x.fund(6).map((c) => x.spend(c));
  const edges = [await rogue(x, { listen: true }), await rogue(x, { listen: true })];
  const [a, b] = [await rogue(x, { from: '127.0.2.1' }), await rogue(x, { from: '127.0.3.1' })];
  const toEdges = async (tx) => {
    await readAll(edges);
    return edges.map((e) => sent(x, e, tx)).sort(byLength);
  };
  assert.deepEqual(x.peers.submitTx(own), { ok: true });
  x.draw = OPENS;
  await give(x, a, a1);
  assert.deepEqual([inOpen(x, a1), await toEdges(a1)], [true, [[false], [false]]], 'the first peer\'s: opened');
  x.draw = PASSES;
  await give(x, b, b1);
  assert.deepEqual([inOpen(x, b1), await toEdges(b1)], [false, ONE_EDGE], 'the second peer\'s: passed on');
  // Drawn once: the first peer's are opened for the whole epoch, whatever a draw would give now.
  await give(x, a, a2);
  assert.deepEqual([inOpen(x, a2), await toEdges(a2)], [true, [[false], [false]]]);
  x.draw = OPENS;
  assert.deepEqual(x.peers.submitTx(own2), { ok: true });
  assert.deepEqual([inOpen(x, own), inOpen(x, own2), await toEdges(own), await toEdges(own2)], [false, false, ONE_EDGE, ONE_EDGE]);
  // The next epoch draws anew.
  x.draw = PASSES;
  const { epoch } = x.peers;
  x.time.to(epoch.timer.at);
  assert.notEqual(x.peers.epoch, epoch);
  await give(x, a, a3);
  assert.deepEqual([inOpen(x, a3), await toEdges(a3)], [false, ONE_EDGE]);
  assert.deepEqual(x.faults(), []);
});

test('the node\'s own stems are never opened by the draw of an epoch: with every peer\'s stems opened, its wallet\'s payment, its miner\'s share and an own peer\'s share go to one edge and to no one else', async () => {
  // (Every peer has its address group here. The edges are of the own peer's: a stem of the node's
  // own goes to an edge of any group.)
  const x = await nodeOf({ draw: OPENS, ownPeers: [OWN], ownMachineGroups: false });
  const [mine, theirs] = x.fund(2).map((c) => x.spend(c));
  const edges = [await rogue(x, { listen: true, via: '127.0.9.1' }), await rogue(x, { listen: true, via: '127.0.9.2' })];
  const [pool, stranger] = [await rogue(x, { from: OWN }), await rogue(x, { from: '127.0.3.1' })];
  const all = [...edges, pool, stranger];
  const [mined, pooled] = [shareOn(x), shareOn(x)];
  assert.deepEqual(x.peers.submitTx(mine), { ok: true });
  assert.deepEqual(x.peers.submitShare(mined.wire), { ok: true });
  pool.send(peerSay.relay('share', pooled.wire, true));
  await readAll(all);
  await readAll(all);
  // One edge has all three: the edge of the node's own slot.
  const [other, edge] = [...edges].sort((a, b) => a.asked(T.share).length - b.asked(T.share).length);
  assert.deepEqual([sent(x, edge, mine), sentShare(edge, mined), sentShare(edge, pooled)], [[true], [true], [true]]);
  for (const r of [other, pool, stranger]) assert.deepEqual([r.asked(T.tx).length, r.asked(T.share).length, r.closed], [0, 0, null]);
  assert.deepEqual([x.peers.stem.size, opens(x), x.node.shares.size], [3, 0, 0]);
  // (Control: a stranger's is opened.)
  await give(x, stranger, theirs);
  assert.deepEqual([inOpen(x, theirs), opens(x), x.faults()], [true, 1, []]);
});

test('a stem of an own peer with no edge to go to waits for one, as the node\'s own does, and is not opened', async () => {
  const x = await nodeOf({ ownPeers: [OWN] });
  x.fund(1);
  const [pool, stranger] = [await rogue(x, { from: OWN }), await rogue(x, { from: '127.0.3.1' })];
  const share = shareOn(x);
  pool.send(peerSay.relay('share', share.wire, true));
  await readAll([pool, stranger]);
  assert.deepEqual([x.peers.stem.size, opens(x), stranger.asked(T.share).length], [1, 0, 0]);
  const edge = await rogue(x, { listen: true });
  await settled(() => sentShare(edge, share).length > 0, 'sent to the edge that came');
  await readAll([edge, stranger]);
  assert.deepEqual([sentShare(edge, share), opens(x), stranger.asked(T.share).length, x.faults()], [[true], 0, 0, []]);
});

test('a full stem pool makes room with what other peers gave before what an own peer gave', async () => {
  const x = await nodeOf({ ownPeers: [OWN], limits: { stemPoolMax: 2 } });
  const [pooled, one, two] = x.fund(3).map((c) => x.spend(c));
  await rogue(x, { listen: true });
  const [pool, stranger] = [await rogue(x, { from: OWN }), await rogue(x, { from: '127.0.3.1' })];
  await give(x, pool, pooled);
  await give(x, stranger, one);
  assert.deepEqual([x.peers.stem.size, opens(x)], [2, 0]);
  await give(x, stranger, two);
  assert.deepEqual([inOpen(x, pooled), inOpen(x, one), inOpen(x, two), x.peers.stem.size], [false, true, false, 2]);
  assert.deepEqual(x.faults(), []);
});

test('every copy of a held stem is checked once and answered as a first copy is, from the same peer, its address group and another, alike at a node that made the payment, one that was given it and one that never saw it', async () => {
  const m = await nodeOf();
  const [warm, tx] = m.fund(2).map((c) => m.spend(c));
  for (const [what, draw] of [['passed on', 0.3], ['opened', OPENS]]) {
    const seen = {};
    for (const knows of ['never saw it', 'made it', 'was given it']) {
      const x = await nodeOf({ clock: m.clock });
      const r = x.node.syncChain(m.node.headers(1, m.node.height), (height) => m.node.serve(height));
      assert.equal(r.ok, true, r.reason);
      const edges = [await rogue(x, { listen: true, via: '127.0.7.1' }), await rogue(x, { listen: true, via: '127.0.8.1' })];
      const giver = await rogue(x, { from: '127.0.5.1' });
      const [one, near, far] = [await rogue(x, { from: '127.0.2.1' }), await rogue(x, { from: '127.0.2.2' }), await rogue(x, { from: '127.0.3.1' })];
      // (The node's own and the giver's go by one slot, the copies by the other.)
      assert.deepEqual(x.peers.submitTx(warm), { ok: true });
      if (knows === 'made it') assert.deepEqual(x.peers.submitTx(tx), { ok: true });
      if (knows === 'was given it') await give(x, giver, tx);
      await readAll(edges);
      const at = () => x.peers.epoch.slots.map((p) => edges.find((e) => e.key === p.key));
      const [other, own] = at();
      assert.equal(x.peers.epoch.self, 1);
      const held = [...x.peers.stem.values()].find((s) => s.value !== warm);
      const wait = held?.timer;
      x.draw = draw;
      const answers = [];
      for (const r of [one, one, near, far, far, one]) {
        const before = [x.calls.n, sent(x, other, tx).length, opens(x)];
        await give(x, r, tx);
        await readAll([...edges, giver, one, near, far]);
        const after = [x.calls.n, sent(x, other, tx).length, opens(x)];
        answers.push([...after.map((n, i) => n - before[i]), r.closed, sent(x, r, tx)]);
      }
      seen[knows] = answers;
      if (what === 'passed on') {
        if (held) assert.ok([...x.peers.stem.values()].includes(held) && held.timer === wait, `${knows}: held as it was, its wait not begun again`);
        assert.deepEqual([sent(x, own, tx), inOpen(x, tx)], [knows === 'never saw it' ? [] : [true], false], knows);
      }
      assert.deepEqual([at().length, x.faults()], [2, []], knows);
    }
    const first = seen['never saw it'];
    // Checks, stems to the edge, openings: passed on, each copy costs its check and the edge is sent
    // the stem once; opened, it is in the open from the first on, where no copy is looked at.
    assert.deepEqual(first.map((a) => a.slice(0, 3)), what === 'passed on' ? [[1, 1, 0], [1, 0, 0], [1, 0, 0], [1, 0, 0], [1, 0, 0], [1, 0, 0]] : [[1, 1, 1], [0, 0, 0], [0, 0, 0], [0, 0, 0], [0, 0, 0], [0, 0, 0]], what);
    assert.deepEqual(seen['made it'], first, `${what}: a node that made it`);
    assert.deepEqual(seen['was given it'], first, `${what}: a node that was given it`);
  }
});

// The wait of a stem with every draw 0.5 and a mean of one second, and a little more.
const SHORT = { embargoMeanMs: 1_000, epochMs: 100_000, epochJitterMs: 0 };
const WAIT = Math.ceil(-Math.log(1 - PASSES) * 1_000) + 1;

// The epoch ends here, and the next one begins.
const nextEpoch = (x) => x.time.to(x.peers.epoch.timer.at);
// This peer hangs up, and the node has seen it.
async function goes(x, r) {
  const n = x.peers.list().length;
  r.socket.destroy();
  await settled(() => x.peers.list().length === n - 1, 'gone');
}

// By whom the node's own payment and share come to it, and who came to the node then.
for (const [by, came] of [['its wallet and its miner', 'no peer came'], ['an own peer', 'only that peer came']]) {
  test(`a node that only dialled sends a payment and a share of ${by} to one edge at once, right after its start and after an epoch's turn alike, and holds them until their embargo ends (${came})`, async () => {
    const x = await nodeOf({ ownPeers: [OWN], limits: SHORT });
    const pays = x.fund(2).map((c) => x.spend(c));
    const shares = [shareOn(x), shareOn(x)];
    const edges = [await rogue(x, { listen: true }), await rogue(x, { listen: true })];
    const pool = by === 'an own peer' ? await rogue(x, { from: OWN }) : null;
    for (const [i, when] of ['right after its start', 'after an epoch\'s turn'].entries()) {
      if (i > 0) nextEpoch(x);
      const [tx, share] = [pays[i], shares[i]];
      const start = x.time.ms;
      if (pool === null) {
        assert.deepEqual([x.peers.submitTx(tx), x.peers.submitShare(share.wire)], [{ ok: true }, { ok: true }], when);
      } else {
        await give(x, pool, tx);
        pool.send(peerSay.relay('share', share.wire, true));
        await readAll([pool]);
      }
      await readAll(edges);
      const [other, edge] = [...edges].sort((a, b) => sent(x, a, tx).length - sent(x, b, tx).length);
      const told = () => [other, edge].map((e) => [sent(x, e, tx), sentShare(e, share)]);
      assert.deepEqual(told(), [[[], []], [[true], [true]]], `${when}: both to one edge`);
      x.time.to(start + WAIT - 5);
      await readAll(edges);
      assert.deepEqual([told(), x.peers.stem.size, opens(x)], [[[[], []], [[true], [true]]], 2, 2 * i], `${when}: held`);
      x.time.to(start + WAIT);
      await readAll(edges);
      assert.deepEqual([told(), x.peers.stem.size, opens(x)], [[[[false], [false]], [[true, false], [true, false]]], 0, 2 * i + 2], `${when}: opened`);
    }
    assert.deepEqual(x.faults(), []);
  });
}

test('an edge that closes, an epoch\'s turn, a time with no edge and an edge that comes are the same to the node\'s own stem, an own peer\'s and one it passes on', async () => {
  const x = await nodeOf({ ownPeers: [OWN], limits: { epochMs: SHORT.epochMs, epochJitterMs: 0 } });
  const three = x.fund(3).map((c) => x.spend(c));
  const [own, pooled, passed] = three;
  const edges = [await rogue(x, { listen: true }), await rogue(x, { listen: true })];
  const [pool, giver] = [await rogue(x, { from: OWN }), await rogue(x, { from: '127.0.2.1' })];
  // How each of the three was sent to each edge there is.
  const ways = async () => {
    await readAll([...edges, pool, giver]);
    return three.map((tx) => edges.map((e) => sent(x, e, tx)));
  };
  const alike = (way) => three.map(() => way);
  assert.deepEqual(x.peers.submitTx(own), { ok: true });
  await give(x, pool, pooled);
  await give(x, giver, passed);
  // (One draw decides the slot of the node's own and of the giver's: here they are the same.)
  const [way, ...rest] = await ways();
  assert.deepEqual([[...way].sort(byLength), rest], [ONE_EDGE, [way, way]]);
  // An epoch's turn: each stays with the edge it has.
  nextEpoch(x);
  assert.deepEqual(await ways(), alike(way));
  // The edge closes: all go to the other one.
  const [on] = edges.splice(way.findIndex((w) => w.length > 0), 1);
  await goes(x, on);
  await settled(() => three.every((tx) => sent(x, edges[0], tx).length > 0), 'all sent on');
  assert.deepEqual(await ways(), alike([[true]]));
  // That one closes too: all wait, over an epoch's turn as well, and none is opened.
  await goes(x, edges.pop());
  nextEpoch(x);
  await readAll([pool, giver]);
  assert.deepEqual([x.peers.stem.size, opens(x)], [3, 0]);
  // An edge comes: all go to it.
  edges.push(await rogue(x, { listen: true }));
  await settled(() => three.every((tx) => sent(x, edges[0], tx).length > 0), 'all sent to the edge that came');
  assert.deepEqual(await ways(), alike([[true]]));
  for (const r of [pool, giver]) assert.deepEqual(three.map((tx) => sent(x, r, tx)), [[], [], []]);
  assert.deepEqual([x.peers.stem.size, opens(x), x.faults()], [3, 0, []]);
});

test('a stem that waits for room on an edge\'s link goes when there is room, but not to an edge whose group gave the node a copy of it meanwhile', async () => {
  for (const gives of [false, true]) {
    const x = await nodeOf({ limits: { epochMs: SHORT.epochMs, epochJitterMs: 0 } });
    const [tx] = x.fund(1).map((c) => x.spend(c));
    const dialled = [await rogue(x, { listen: true }), await rogue(x, { listen: true })];
    assert.deepEqual(x.peers.submitTx(tx), { ok: true });
    await readAll(dialled);
    // The one that is not its edge gives it too.
    await give(x, dialled.find((r) => sent(x, r, tx).length === 0), tx);
    // In the next epoch the own slot has a new edge. The payment is handed in again while that edge's
    // link has no room.
    const edge = await rogue(x, { listen: true });
    nextEpoch(x);
    const room = x.peers.limits.relayQueueBytes;
    x.peers.limits.relayQueueBytes = 0;
    assert.deepEqual(x.peers.submitTx(tx), KNOWN);
    assert.equal(x.peers.epoch.slots[x.peers.epoch.self].key, edge.key, 'control: the edge of the own slot');
    await readAll([edge]);
    if (gives) await give(x, edge, tx);
    assert.deepEqual(sent(x, edge, tx), []);
    x.peers.limits.relayQueueBytes = room;
    await readAll([edge]);
    await readAll([edge]);
    assert.deepEqual([sent(x, edge, tx), x.peers.stem.size, x.faults()], [gives ? [] : [true], 1, []], `gives: ${gives}`);
  }
});

test('a node with no peer port, as a pool\'s beside its own node, hands its own to the node it dialled at once', async () => {
  const up = await nodeOf();
  const [coin] = up.fund(1);
  const events = [];
  const m = await peerNode(up.clock);
  assert.equal(m.node.syncChain(up.node.headers(1, up.node.height), (height) => up.node.serve(height)).ok, true);
  const peers = new QPeers({ node: m.node, ownMachineGroups: true, random: () => PASSES, onEvent: (e) => events.push(e) });
  try {
    assert.equal(await peers.connect('127.0.0.1', up.port), up.key);
    assert.deepEqual(peers.submitTx(up.spend(coin)), { ok: true });
    assert.deepEqual(events.filter((e) => e.type === 'stem').map((e) => [e.own, e.to]), [[true, up.key]]);
  } finally {
    await peers.close();
  }
});
