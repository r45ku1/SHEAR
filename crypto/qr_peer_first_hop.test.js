// The first hop of a node's own payment. Where the operator, or the release, chose a node (a
// shipped seed, a seed or a peer the operator named: `chosen`), a node hands its own payments on
// to such a node alone, one it dialled. A node it only found by peer exchange is never that first
// hop: it carries what others gave along the stem, as any dialled peer does. While no chosen node
// is up, the node does not show its own payment in the open itself either: it waits for one, and
// after `ownHopWaitMs` the payment goes as at a node for which no node was chosen (a seed that
// names no other, a node started with no seed and no peer): along the stem to a peer it found,
// and with none dialled into the open.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, QPeers, PEER_MSG as T, peerSay } from './qr/peer.js';
import { itemDigest, blockBody } from './qr/block.js';
import { shareFloorTier } from './qr/share_dag.js';
import { walletKeys, honestDagShare, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, rogue, readAll, peerTime, timeTo } from './qr_dev/peer_kit.js';

test.after(closePeers);

const relays = () => 0.5;
const hex = (b) => b.toString('hex');
const idOf = (x, tx) => hex(itemDigest(tx, x.node.ledger.book));
// What a peer was sent of payments: [stem?] for each.
const txs = (r) => r.got.filter((m) => m.t === T.tx).map((m) => m.stem);
const inOpen = (x) => x.node.mempool.entries.map((e) => e.id);
// How many payments the node holds on its stem.
const onStem = (x) => x.peers.stem.size;
// A peer the node dials because it found it by peer exchange (sentinel/src/discovery.js).
async function found(x) {
  const { peers } = x;
  peers.connect = (host, port) => QPeers.prototype.connect.call(peers, host, port, { found: true });
  try {
    return await rogue(x, { listen: true });
  } finally {
    delete peers.connect;
  }
}
// A peer the node dials as a seed or a named peer.
const chosen = (x) => rogue(x, { listen: true });
// A seed the node dials by its name (sentinel/src/discovery.js): a found node unless the socket
// is joined to the address the release ships for it, `shipped`.
async function byName(x, shipped) {
  const { peers } = x;
  peers.connect = (host, port) => QPeers.prototype.connect.call(peers, host, port, { found: true, unless: shipped });
  try {
    return await rogue(x, { listen: true });
  } finally {
    delete peers.connect;
  }
}
async function nodeOf({ limits = {}, chosen: has = true, ...more } = {}) {
  const time = peerTime();
  const x = await peerNode(newClock(), { time, random: relays, chosen: has, limits: { askHeld: 0, idleMs: 1e12, fluffMeanMs: 0, embargoMeanMs: PEER.embargoMeanMs, ...limits }, ...more });
  const coins = x.fund(3);
  return Object.assign(x, { time, pay: coins.map((c) => x.spend(c)) });
}
// The node's own wallet hands a payment in; what it is told when the payment is not taken.
function handIn(x, tx) {
  const told = [];
  assert.deepEqual(x.peers.submitTx(tx, (digest, reason) => told.push(reason)), { ok: true });
  return told;
}
const on = async (x, ms, peers) => {
  await timeTo(x.time, x.time.ms + ms);
  await readAll(peers);
};
const LONG = { embargoMeanMs: 1e9, embargoMaxMs: 1e9 };

test('a seed dialled by its name is a first hop only at the shipped address: at any other address the name gives, it is a found node, and the node\'s own payment waits', async () => {
  const x = await nodeOf({ limits: LONG });
  const other = await byName(x, '192.0.2.1');
  handIn(x, x.pay[0]);
  await on(x, 5_000, [other]);
  assert.deepEqual([txs(other), inOpen(x), onStem(x), x.peers.firstHopless()], [[], [], 1, true]);
  // (The same name at the shipped address: the seed.)
  const seed = await byName(x, '127.0.0.1');
  await settled(() => txs(seed).length === 1, 'to the seed');
  await readAll([other, seed]);
  assert.deepEqual([txs(other), txs(seed), x.peers.firstHopless()], [[], [true], false]);
});

test('with a chosen peer and found ones dialled, a node\'s own payment goes on the stem to the chosen one alone', async () => {
  const x = await nodeOf({ limits: LONG });
  const [a, b, seed] = [await found(x), await found(x), await chosen(x)];
  for (const tx of x.pay) handIn(x, tx);
  await settled(() => txs(seed).length === 3, 'sent on');
  await readAll([a, b, seed]);
  assert.deepEqual([txs(a), txs(b), txs(seed)], [[], [], [true, true, true]]);
  assert.equal(x.peers.firstHopless(), false);
  // (The wait for a first hop, which the words for operators give as about a minute.)
  assert.equal(PEER.ownHopWaitMs, 60_000);
});

test('several chosen peers: a payment goes to one of them, and when that one goes, to the next; with one of them never there it goes to the one that is', async () => {
  const x = await nodeOf({ limits: LONG });
  const a = await found(x);
  const [one, two] = [await chosen(x), await chosen(x)];
  const [first, second] = x.pay;
  handIn(x, first);
  await settled(() => txs(one).length + txs(two).length === 1, 'sent on');
  await readAll([a, one, two]);
  const [took, other] = txs(one).length === 1 ? [one, two] : [two, one];
  // (The same one for the next: one path for the node's own while it lasts.)
  handIn(x, second);
  await settled(() => txs(took).length === 2, 'the same way');
  // That one goes: what it was given goes to the other, and what comes next as well.
  took.socket.destroy();
  await settled(() => [...x.peers.peers].every((p) => p.key !== took.key), 'gone');
  await timeTo(x.time, x.time.ms + PEER.fluffMaxMs);
  await settled(() => txs(other).length === 2, 'to the next');
  handIn(x, x.pay[2]);
  await settled(() => txs(other).length === 3, 'and the next payment');
  await readAll([a, other]);
  assert.deepEqual([txs(a), txs(other), inOpen(x)], [[], [true, true, true], []]);
});

test('with every chosen peer down and only found ones dialled, a node\'s own payment is neither sent to them nor shown in the open by this node: it waits', async () => {
  const x = await nodeOf();
  const [a, b] = [await found(x), await found(x)];
  const came = await rogue(x, { from: '127.0.90.1' });
  const [pay] = x.pay;
  const told = handIn(x, pay);
  // Past the wait before a payment is opened (27,033 ms with every draw 0.5), and short of the
  // wait for a first hop.
  await on(x, PEER.ownHopWaitMs - 1_000, [a, b, came]);
  assert.deepEqual([txs(a), txs(b), txs(came), inOpen(x), onStem(x), told], [[], [], [], [], 1, []]);
  assert.ok(x.events.some((e) => e.type === 'stem' && e.own && e.waits === true), 'and says so');
  assert.equal(x.peers.firstHopless(), true, 'as its status line does');
  // A chosen peer comes up at the end of the wait: the payment goes to it, on the stem, and to
  // no other; and it is held for it as long as a payment newly sent on is.
  const seed = await chosen(x);
  await settled(() => txs(seed).length === 1, 'sent on');
  // (Past the moment its wait for a first hop would have ended, short of its new wait: those
  // are 60,000 and 86,033 ms after the hand-in.)
  await on(x, 26_000, [a, b, came, seed]);
  assert.deepEqual([txs(a), txs(b), txs(came), txs(seed), inOpen(x), told], [[], [], [], [true], [], []]);
  assert.equal(x.peers.firstHopless(), false);
});

test('with no peer dialled at all and peers that came, a node for which a node was chosen does not show its own payment either: it waits, and when none came it opens the payment, as a node for which no node was chosen does', async () => {
  const x = await nodeOf();
  const came = await rogue(x, { from: '127.0.90.1' });
  const [pay] = x.pay;
  const told = handIn(x, pay);
  await on(x, PEER.ownHopWaitMs - 1_000, [came]);
  assert.deepEqual([txs(came), inOpen(x), onStem(x), told, x.peers.firstHopless()], [[], [], 1, [], true]);
  await on(x, 1_000 + PEER.fluffMaxMs, [came]);
  assert.deepEqual([txs(came), inOpen(x), onStem(x), told], [[false], [idOf(x, pay)], 0, []]);
});

test('when no first hop came in the time a node waits for one, its own payment goes along the stem to a found peer, and is held for it as long as one newly sent on', async () => {
  const x = await nodeOf();
  const [a, b] = [await found(x), await found(x)];
  const [pay] = x.pay;
  const told = handIn(x, pay);
  await on(x, PEER.ownHopWaitMs - 1_000, [a, b]);
  assert.deepEqual([txs(a), txs(b), inOpen(x), onStem(x)], [[], [], [], 1]);
  // The wait is counted from the hand-in: a second after it ends the payment is on its way.
  await on(x, 2_000, [a, b]);
  assert.deepEqual([[...txs(a), ...txs(b)], inOpen(x), onStem(x), told], [[true], [], 1, []]);
  assert.equal(x.peers.firstHopless(), true);
  // (Its new wait ends 87,033 ms after the hand-in: short of it the node has not opened it.)
  await on(x, 25_000, [a, b]);
  assert.deepEqual([inOpen(x), onStem(x)], [[], 1]);
  // Neither found peer passes it on: the node opens it at the end of that wait.
  await on(x, 2_000 + PEER.fluffMaxMs, [a, b]);
  assert.deepEqual([inOpen(x), onStem(x), told], [[idOf(x, pay)], 0, []]);
});

test('a payment that went to a found peer after the wait is held as one of a node for which no node was chosen: the same found peer, and the next one when that link closes', async () => {
  const sees = async (has) => {
    const x = await nodeOf({ chosen: has, limits: LONG });
    const f = [await found(x), await found(x), await found(x)];
    const [pay] = x.pay;
    handIn(x, pay);
    if (has) await on(x, PEER.ownHopWaitMs, f);
    await settled(() => f.some((r) => txs(r).length === 1), `sent on, chosen ${has}`);
    const first = f.find((r) => txs(r).length === 1);
    first.socket.destroy();
    await settled(() => [...x.peers.peers].every((p) => p.key !== first.key), 'gone');
    await on(x, PEER.fluffMaxMs, f.filter((r) => r !== first));
    return [f.map(txs), inOpen(x), onStem(x)];
  };
  const [was, not] = [await sees(true), await sees(false)];
  assert.deepEqual(was, not);
  assert.equal(was[0].flat().length, 2);
});

test('a chosen peer that comes up after the payment went to a found peer is not sent it, nor when the wallet hands it in again; the next payment goes to the chosen peer alone', async () => {
  const x = await nodeOf({ limits: LONG });
  // (Two found peers hold both of the epoch's slots before the chosen peer comes.)
  const f = [await found(x), await found(x)];
  const [pay] = x.pay;
  handIn(x, pay);
  await on(x, PEER.ownHopWaitMs, f);
  await settled(() => f.map(txs).flat().length === 1, 'to a found peer');
  const seed = await chosen(x);
  await on(x, PEER.fluffMaxMs, [...f, seed]);
  assert.deepEqual([f.map(txs).flat(), txs(seed)], [[true], []]);
  // (Handed in again it goes where it went, as at a node for which no node was chosen: a
  // second peer given it now could tell, with the first, that it is this node's own.)
  assert.equal(x.peers.submitTx(pay).reason, 'known');
  await on(x, PEER.fluffMaxMs, [...f, seed]);
  assert.deepEqual([f.map(txs).flat(), txs(seed)], [[true], []]);
  handIn(x, x.pay[1]);
  await settled(() => txs(seed).length === 1, 'the next');
  await readAll([...f, seed]);
  assert.deepEqual([f.map(txs).flat(), txs(seed), inOpen(x)], [[true], [true], []]);
});

test('a payment a found peer was sent, own or passed on: when a peer then gives a copy of it and that found peer closes its link, the order in which the held payments go on is the same', async () => {
  const sees = async (has, own) => {
    const x = await nodeOf({ chosen: has, limits: LONG });
    const f = [await found(x), await found(x), await found(x)];
    const [mine, other] = x.pay;
    if (own) {
      handIn(x, mine);
      if (has) await on(x, PEER.ownHopWaitMs, f);
    } else {
      const before = await rogue(x, { from: '127.0.92.1' });
      before.send(stemOf(x, mine));
    }
    await settled(() => f.some((r) => txs(r).length === 1), `the first went on, chosen ${has}, own ${own}`);
    const giver = await rogue(x, { from: '127.0.91.1' });
    giver.send(stemOf(x, other));
    await settled(() => f.some((r) => txs(r).length === 2), 'and the second');
    giver.send(stemOf(x, mine));
    await readAll([giver, ...f]);
    const first = f.find((r) => txs(r).length === 2);
    const sentTo = (r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
    // (In the order that found peer was sent them: the one held first, then the other.)
    const ids = [...new Set(sentTo(first))];
    first.socket.destroy();
    await settled(() => [...x.peers.peers].every((p) => p.key !== first.key), 'gone');
    const rest = f.filter((r) => r !== first);
    await on(x, PEER.fluffMaxMs, [...rest, giver]);
    return rest.map((r) => sentTo(r).map((id) => ids.indexOf(id)));
  };
  for (const has of [false, true]) {
    const [was, not] = [await sees(has, true), await sees(has, false)];
    assert.deepEqual(was, not, `chosen ${has}`);
    // The one held first goes first.
    assert.deepEqual(was.flat(), [0, 1], `chosen ${has}`);
  }
});

test('a payment the chosen peer was given, whose link then went: when it is in the open by then nothing more is done with it, and the wallet is told nothing', async () => {
  const x = await nodeOf();
  const a = await found(x);
  const seed = await chosen(x);
  const [pay] = x.pay;
  const told = handIn(x, pay);
  await settled(() => txs(seed).length === 1, 'sent on');
  // The seed opened it, and another peer tells it in the open; then the seed's link goes.
  const teller = await rogue(x, { from: '127.0.93.1' });
  teller.send({ t: T.tx, item: blockBody([pay], x.node.proofWire).items[0], stem: false });
  await settled(() => inOpen(x).length === 1, 'in the open');
  seed.socket.destroy();
  await on(x, PEER.ownHopWaitMs + PEER.embargoMaxMs, [a, teller]);
  assert.deepEqual([inOpen(x), onStem(x), told], [[idOf(x, pay)], 0, []]);
});

test('what others gave along the stem goes on along it to a found peer, at a node with a chosen node and at one without', async () => {
  for (const has of [true, false]) {
    const x = await nodeOf({ chosen: has, limits: LONG });
    const a = await found(x);
    const giver = await rogue(x, { from: '127.0.91.1' });
    const [pay] = x.pay;
    giver.send({ t: T.tx, item: blockBody([pay], x.node.proofWire).items[0], stem: true });
    await settled(() => txs(a).length === 1, `passed on, chosen ${has}`);
    await readAll([a, giver]);
    assert.deepEqual([txs(a), inOpen(x), txs(giver)], [[true], [], []], `chosen ${has}`);
  }
});

test('a node for which no node was chosen sends as before: its own payment goes on the stem to a found peer, and with none dialled it is opened', async () => {
  const x = await nodeOf({ chosen: false, limits: LONG });
  const a = await found(x);
  handIn(x, x.pay[0]);
  await settled(() => txs(a).length === 1, 'sent on');
  assert.deepEqual([txs(a), x.peers.firstHopless()], [[true], false]);
  const y = await nodeOf({ chosen: false });
  const came = await rogue(y, { from: '127.0.92.1' });
  const told = handIn(y, y.pay[0]);
  await on(y, PEER.embargoMaxMs + PEER.fluffMaxMs, [came]);
  assert.deepEqual([inOpen(y), txs(came), told], [[idOf(y, y.pay[0])], [false], []]);
});

test('a share of the node\'s own is not under the rule: with only found peers dialled it goes on the stem to one of them, as it did; and a peer dialled to be heard only is no first hop of anything', async () => {
  const x = await nodeOf({ limits: LONG });
  const a = await found(x);
  const timeMs = x.node.tip.timeMs + 60_000n;
  if (x.clock.ms < timeMs) x.clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const share = honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  assert.deepEqual(x.peers.submitShare(share.wire), { ok: true });
  await settled(() => a.got.some((m) => m.t === T.share && m.stem === true), 'the share, on the stem');
  // A peer dialled with stem: false (as a pool dials its seed nodes): chosen, and yet no edge.
  const y = await nodeOf();
  y.peers.connect = (host, port) => QPeers.prototype.connect.call(y.peers, host, port, { stem: false });
  const heard = await rogue(y, { listen: true });
  delete y.peers.connect;
  const told = handIn(y, y.pay[0]);
  await on(y, PEER.ownHopWaitMs - 1_000, [heard]);
  assert.deepEqual([txs(heard), inOpen(y), told, y.peers.firstHopless()], [[], [], [], true]);
});

test('a copy of the node\'s own payment that a peer gives along the stem goes on as any copy a peer gives does, to a found peer too: its giver cannot tell that the payment is this node\'s own', async () => {
  const sees = async (own) => {
    const x = await nodeOf({ limits: LONG });
    const a = await found(x);
    const giver = await rogue(x, { from: '127.0.91.1' });
    const [pay] = x.pay;
    if (own) handIn(x, pay);
    giver.send({ t: T.tx, item: blockBody([pay], x.node.proofWire).items[0], stem: true });
    await settled(() => txs(a).length === 1, `passed on, own ${own}`);
    await readAll([a, giver]);
    return [txs(a), txs(giver), inOpen(x)];
  };
  assert.deepEqual(await sees(true), await sees(false));
});

test('a payment a peer gave along the stem and the node\'s own wallet then hands in goes to the chosen peer; and one the chosen peer was sent, whose link then went for good, goes to a found peer after the wait', async () => {
  const x = await nodeOf({ limits: LONG });
  // (Two found peers hold both of the epoch's slots before the chosen peer comes.)
  const [a, a2] = [await found(x), await found(x)];
  const giver = await rogue(x, { from: '127.0.91.1' });
  const [pay] = x.pay;
  giver.send({ t: T.tx, item: blockBody([pay], x.node.proofWire).items[0], stem: true });
  await settled(() => txs(a).length + txs(a2).length === 1, 'passed on');
  const seed = await chosen(x);
  assert.equal(x.peers.submitTx(pay).reason, 'known');
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  // Sent to the chosen peer, which then goes and does not come back.
  const y = await nodeOf();
  const b = await found(y);
  const seedY = await chosen(y);
  const told = handIn(y, y.pay[0]);
  await settled(() => txs(seedY).length === 1, 'sent on');
  seedY.socket.destroy();
  await settled(() => [...y.peers.peers].every((p) => p.key !== seedY.key), 'gone');
  // (The wait for a first hop starts when the payment would have been opened: 27,033 ms.)
  await on(y, 27_033 + PEER.ownHopWaitMs - 1_000, [b]);
  assert.deepEqual([txs(b), inOpen(y), onStem(y), told], [[], [], 1, []]);
  await on(y, 2_000, [b]);
  assert.deepEqual([txs(b), inOpen(y), onStem(y), told], [[true], [], 1, []]);
});

const gone = (x, r) => settled(() => [...x.peers.peers].every((p) => p.key !== r.key), 'gone');

// So is it for a payment no chosen peer was sent yet, its link having no room: a chosen peer
// that keeps its link full, closes it and comes again does not start the wait anew.
test('a chosen peer whose link has no room for the payment, and that closes it and comes again each time: the payment still goes to a found peer, in bounded time', async () => {
  const y = await nodeOf();
  const b = await found(y);
  // (Every link to a chosen peer has no room from its greeting on.)
  const told = y.peers.onEvent;
  y.peers.onEvent = (e) => {
    if (e.type === 'peer') for (const p of y.peers.peers) if (p.key === e.key && p.outbound && !p.found) Object.defineProperty(p, 'relayQueued', { get: () => 1e12, set() {}, configurable: true });
    told(e);
  };
  let seed = await chosen(y);
  const t0 = y.time.ms;
  handIn(y, y.pay[0]);
  let sent = 0;
  for (let round = 0; round < 15 && txs(b).length === 0; round++) {
    await on(y, 20_000, [b, seed]);
    sent += txs(seed).length;
    if (txs(b).length > 0) break;
    seed.socket.destroy();
    await gone(y, seed);
    seed = await chosen(y);
  }
  assert.deepEqual([sent, txs(b), inOpen(y), onStem(y)], [0, [true], [], 1]);
  assert.ok(y.time.ms - t0 <= 27_033 + 2 * PEER.ownHopWaitMs, `in bounded time (${y.time.ms - t0} ms)`);
});

// The start of the first wait is kept only by a payment no peer was sent. One that waited with
// none up and was then sent to a chosen peer, whose link then goes, waits the whole minute
// from the end of that embargo: a chosen peer had it, and may yet be its way.
test('a payment that waited with no chosen peer up, was sent to one and lost it, waits the whole minute from then', async () => {
  const y = await nodeOf();
  const b = await found(y);
  const t0 = y.time.ms;
  handIn(y, y.pay[0]);
  await on(y, 40_000, [b]);
  const s = await chosen(y);
  await on(y, 10_000, [b, s]);
  assert.deepEqual([txs(s), txs(b)], [[true], []]);
  s.socket.destroy();
  await gone(y, s);
  let at = null;
  for (let i = 0; i < 40 && at === null; i++) {
    await on(y, 5_000, [b]);
    if (txs(b).length > 0) at = y.time.ms - t0;
  }
  assert.ok(at !== null && at >= 40_000 + 27_033 + PEER.ownHopWaitMs, `a found peer had it at ${at} ms`);
});

// The wait for a first hop is counted once for a payment a chosen peer was sent. A chosen peer
// that takes the payment and closes its link, and is there again when the node next dials it,
// would else be sent it anew each time, with a new wait each time, and the payment would be held
// at the node for as long as that peer goes on so.
test('a chosen peer that closes its link each time it is sent the payment, and comes again: the payment still goes to a found peer, a wait for a first hop after it would first have been opened', async () => {
  const y = await nodeOf();
  const b = await found(y);
  const t0 = y.time.ms;
  handIn(y, y.pay[0]);
  let sent = 0;
  // (It comes again every 15 s, inside every wait: for five minutes.)
  for (let round = 0; round < 20 && txs(b).length === 0; round++) {
    const seed = await chosen(y);
    await on(y, 1_000, [seed, b]);
    sent += txs(seed).length;
    seed.socket.destroy();
    await gone(y, seed);
    await on(y, 14_000, [b]);
  }
  assert.ok(sent >= 2, `the chosen peer was sent it each time it came (${sent})`);
  assert.deepEqual([txs(b), inOpen(y), onStem(y)], [[true], [], 1]);
  // (By the embargo's end, 27,033 ms, and the wait for a first hop after it, and one embargo more.)
  assert.ok(y.time.ms - t0 <= 2 * 27_033 + PEER.ownHopWaitMs + 15_000, `in bounded time (${y.time.ms - t0} ms)`);
  // That peer passes nothing on: the node opens the payment when its embargo ends, as any stem.
  await on(y, PEER.embargoMaxMs, [b]);
  assert.deepEqual([inOpen(y).length, onStem(y)], [1, 0]);
});
const stemOf = (x, tx) => ({ t: T.tx, item: blockBody([tx], x.node.proofWire).items[0], stem: true });

test('after a peer\'s copy the node\'s own payment is held as one passed on: when the found peer the copy went to closes its link, the payment goes to the next found peer, own or not', async () => {
  const sees = async (own) => {
    const x = await nodeOf({ limits: LONG });
    const seed = await chosen(x);
    const f = [await found(x), await found(x), await found(x)];
    const [pay] = x.pay;
    if (own) {
      handIn(x, pay);
      await settled(() => txs(seed).length === 1, 'to the chosen peer');
    }
    const giver = await rogue(x, { from: '127.0.91.1' });
    giver.send(stemOf(x, pay));
    await settled(() => f.some((r) => txs(r).length === 1), 'the copy went on');
    const first = f.find((r) => txs(r).length === 1);
    first.socket.destroy();
    await gone(x, first);
    const rest = f.filter((r) => r !== first);
    await on(x, PEER.fluffMaxMs, [seed, ...rest, giver]);
    return [f.indexOf(first), rest.map(txs), txs(giver), inOpen(x)];
  };
  const [was, not] = [await sees(true), await sees(false)];
  assert.deepEqual(was, not);
  assert.equal(was[1].flat().length, 1);
});

test('the same with no chosen peer up and no other found peer: the payment is opened at the end of its embargo, own or not, and the wallet is told nothing', async () => {
  const sees = async (own) => {
    const x = await nodeOf();
    const seed = await chosen(x);
    const a = await found(x);
    const [pay] = x.pay;
    const told = own ? handIn(x, pay) : [];
    if (own) await settled(() => txs(seed).length === 1, 'to the chosen peer');
    seed.socket.destroy();
    await gone(x, seed);
    const giver = await rogue(x, { from: '127.0.91.1' });
    giver.send(stemOf(x, pay));
    await settled(() => txs(a).length === 1, 'the copy went on');
    a.socket.destroy();
    await gone(x, a);
    await on(x, PEER.embargoMaxMs + PEER.fluffMaxMs, [giver]);
    return [inOpen(x).length, onStem(x), told];
  };
  const [was, not] = [await sees(true), await sees(false)];
  assert.deepEqual(was, not);
  assert.deepEqual(was, [1, 0, []]);
});

test('a chosen peer that was sent the payment and stays up but passes nothing on: the node opens the payment itself at the end of its embargo', async () => {
  const x = await nodeOf();
  const [a, seed] = [await found(x), await chosen(x)];
  const told = handIn(x, x.pay[0]);
  await settled(() => txs(seed).length === 1, 'sent on');
  await on(x, PEER.embargoMaxMs + PEER.fluffMaxMs, [a, seed]);
  assert.deepEqual([inOpen(x).length, onStem(x), told, txs(a)], [1, 0, [], [false]]);
});

const peerOf = (x, r) => [...x.peers.peers].find((p) => p.key === r.key);

test('the same with the node\'s own slot and the giver\'s drawn apart: after the copy the payment is on its giver\'s slot, own or not', async () => {
  const sees = async (own, self) => {
    const x = await nodeOf({ limits: LONG });
    const f = [await found(x), await found(x), await found(x)];
    const seed = await chosen(x);
    // The epoch as it may be drawn: two found peers on the two slots, the node's own slot
    // `self`. (A giver's slot is 1, every draw being 0.5.)
    x.peers.epoch = { slots: [peerOf(x, f[0]), peerOf(x, f[1])], self, routes: new Map(), timer: null };
    const [pay] = x.pay;
    if (own) {
      handIn(x, pay);
      await settled(() => txs(seed).length === 1, 'to the chosen peer');
    }
    const giver = await rogue(x, { from: '127.0.91.1' });
    giver.send(stemOf(x, pay));
    await settled(() => f.some((r) => txs(r).length === 1), 'the copy went on');
    const first = f.findIndex((r) => txs(r).length === 1);
    f[first].socket.destroy();
    await gone(x, f[first]);
    await on(x, PEER.fluffMaxMs, [seed, ...f.filter((r, i) => i !== first), giver]);
    return [first, f.map(txs), txs(giver), inOpen(x)];
  };
  for (const self of [0, 1]) assert.deepEqual(await sees(true, self), await sees(false, self), `own slot ${self}`);
});

test('with the stem full, a payment of the node\'s own that a peer gave a copy of makes room as one passed on does', async () => {
  const sees = async (own) => {
    const x = await nodeOf({ limits: { ...LONG, stemPoolMax: 2 } });
    const [a, seed] = [await found(x), await chosen(x)];
    if (own) {
      handIn(x, x.pay[0]);
      await settled(() => txs(seed).length === 1, 'to the chosen peer');
    }
    const giver = await rogue(x, { from: '127.0.91.1' });
    for (const tx of x.pay) {
      giver.send(stemOf(x, tx));
      await readAll([giver, a, seed]);
    }
    await on(x, PEER.fluffMaxMs, [giver, a, seed]);
    // Which of the three are still held.
    const ids = x.pay.map((tx) => idOf(x, tx));
    const held = [...x.peers.stem.values()].map((h) => ids.indexOf(idOf(x, h.value))).sort();
    return [held, inOpen(x).length, txs(a), txs(giver)];
  };
  const [was, not] = [await sees(true), await sees(false)];
  assert.deepEqual(was, not);
  // (The oldest, the one the copy was given of, was opened to make room.)
  assert.deepEqual(was.slice(0, 2), [[1, 2], 1]);
});

test('a payment on a peer\'s way that the node\'s own pool then gives is sent to the chosen peer beside its edge: when that edge closes, it goes to the next found peer as before', async () => {
  const x = await nodeOf({ limits: LONG, ownPeers: ['127.0.9.9'] });
  // (Dialled in this order, the slot the closed edge leaves is filled with a found peer.)
  const seed = await chosen(x);
  const f = [await found(x), await found(x), await found(x)];
  const [pay] = x.pay;
  const giver = await rogue(x, { from: '127.0.91.1' });
  giver.send(stemOf(x, pay));
  await settled(() => f.some((r) => txs(r).length === 1), 'the copy went on');
  const pool = await rogue(x, { from: '127.0.9.9' });
  pool.send(stemOf(x, pay));
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  const first = f.find((r) => txs(r).length === 1);
  first.socket.destroy();
  await gone(x, first);
  const rest = f.filter((r) => r !== first);
  await on(x, PEER.fluffMaxMs, [seed, ...rest, giver, pool]);
  assert.deepEqual([rest.map(txs).flat(), txs(seed), inOpen(x)], [[true], [true], []]);
});

test('the order in which held payments go on when their edge closes does not tell which of them the node held before its giver\'s copy', async () => {
  const sees = async (own) => {
    const x = await nodeOf({ limits: LONG });
    const seed = await chosen(x);
    const f = [await found(x), await found(x), await found(x)];
    const [mine, other] = x.pay;
    if (own) {
      handIn(x, mine);
      await settled(() => txs(seed).length === 1, 'to the chosen peer');
    }
    const giver = await rogue(x, { from: '127.0.91.1' });
    for (const [n, tx] of [other, mine].entries()) {
      giver.send(stemOf(x, tx));
      await settled(() => f.some((r) => txs(r).length === n + 1), 'the copy went on');
    }
    const first = f.find((r) => txs(r).length === 2);
    const sentTo = (r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
    const given = sentTo(first);
    first.socket.destroy();
    await gone(x, first);
    const rest = f.filter((r) => r !== first);
    await on(x, PEER.fluffMaxMs, [seed, ...rest, giver]);
    // In the order the giver gave them: 0, then 1.
    return rest.map((r) => sentTo(r).map((id) => given.indexOf(id)));
  };
  const [was, not] = [await sees(true), await sees(false)];
  assert.deepEqual(was, not);
  assert.deepEqual(was.flat(), [0, 1]);
});

test('the node\'s own pool gives a payment on a peer\'s way just after its edge closed: it still goes on to the next found peer', async () => {
  // (The stems of a closed edge are looked at again after a wait: the pool gives within it.)
  const x = await nodeOf({ limits: { ...LONG, fluffMeanMs: PEER.fluffMeanMs }, ownPeers: ['127.0.9.9'] });
  const seed = await chosen(x);
  const f = [await found(x), await found(x), await found(x)];
  const [pay] = x.pay;
  const giver = await rogue(x, { from: '127.0.91.1' });
  const pool = await rogue(x, { from: '127.0.9.9' });
  giver.send(stemOf(x, pay));
  await settled(() => f.some((r) => txs(r).length === 1), 'the copy went on');
  const first = f.find((r) => txs(r).length === 1);
  first.socket.destroy();
  await gone(x, first);
  pool.send(stemOf(x, pay));
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  const rest = f.filter((r) => r !== first);
  await on(x, PEER.fluffMaxMs, [seed, ...rest, giver, pool]);
  assert.deepEqual([rest.map(txs).flat(), txs(seed), inOpen(x)], [[true], [true], []]);
});

test('with two chosen peers up and no room on the link of the one the payment was to go to, it goes to the other, not to a found peer', async () => {
  const x = await nodeOf();
  const [one, two] = [await chosen(x), await chosen(x)];
  const a = await found(x);
  // The epoch's first hop is `one`, and its link takes nothing more.
  x.peers.firstHopless();
  x.peers.epoch.own = peerOf(x, one);
  Object.defineProperty(peerOf(x, one), 'relayQueued', { get: () => 1e12, set() {}, configurable: true });
  handIn(x, x.pay[0]);
  await on(x, 1_000, [one, two, a]);
  assert.deepEqual([txs(one), txs(two), txs(a)], [[], [], []]);
  // When it would be opened (27,033 ms) it is given to the other chosen peer. No found peer is
  // given it along the stem, also past the end of the wait for a first hop: the node opens it
  // at the end of its new wait, as any payment that a chosen peer was sent.
  await on(x, 27_000, [one, two, a]);
  assert.deepEqual([txs(one), txs(two), txs(a), inOpen(x)], [[], [true], [], []]);
  await on(x, PEER.ownHopWaitMs, [one, two, a]);
  assert.deepEqual([txs(one), txs(two), txs(a), inOpen(x)], [[], [true, false], [false], [idOf(x, x.pay[0])]]);
});

test('a node that finds while a payment waits that no node is chosen for it any more sends the payment on to a found peer, and does not open it', async () => {
  let has = true;
  const x = await nodeOf({ chosen: () => has });
  const f = [await found(x), await found(x)];
  handIn(x, x.pay[0]);
  await on(x, 1_000, f);
  has = false;
  // (When it would have been opened, 27,033 ms after the hand-in.)
  await on(x, 27_000, f);
  assert.deepEqual([f.map(txs).flat(), inOpen(x), onStem(x)], [[true], [], 1]);
});

// A node that checks proofs beside its thread, as a running node does. gate: one function for each
// check begun, which lets it end.
async function besideOf() {
  const gate = [];
  const proofLater = Object.assign(({ pub, proof }) => new Promise((done) => {
    gate.push(() => done(referenceVerifySpend(pub, proof)));
  }), { room: () => true });
  return Object.assign(await nodeOf({ node: { proofLater } }), { gate });
}
const ended = () => new Promise((r) => { setTimeout(r, 50); });

test('where proofs are checked beside the thread: with no peer dialled the payment is opened once its wait for a first hop and its check have ended', async () => {
  const x = await besideOf();
  const came = await rogue(x, { from: '127.0.90.1' });
  const told = handIn(x, x.pay[0]);
  await on(x, PEER.ownHopWaitMs + 100, [came]);
  await settled(() => x.gate.length === 1, 'the check begun');
  assert.deepEqual([inOpen(x), onStem(x)], [[], 1]);
  x.gate[0]();
  await ended();
  await on(x, PEER.fluffMaxMs, [came]);
  assert.deepEqual([inOpen(x), onStem(x), told, txs(came)], [[idOf(x, x.pay[0])], 0, [], [false]]);
});

test('where proofs are checked beside the thread: a chosen peer whose link goes while the proof is checked leaves the payment waiting, and it then goes to a found peer', async () => {
  const x = await besideOf();
  const [seed, a] = [await chosen(x), await found(x)];
  handIn(x, x.pay[0]);
  await settled(() => txs(seed).length === 1, 'sent on');
  await on(x, 27_100, [seed, a]);
  await settled(() => x.gate.length === 1, 'the check begun');
  seed.socket.destroy();
  await gone(x, seed);
  x.gate[0]();
  await ended();
  assert.deepEqual([inOpen(x), onStem(x), txs(a)], [[], 1, []]);
  await on(x, PEER.ownHopWaitMs + 1_000, [a]);
  assert.deepEqual([inOpen(x), onStem(x), txs(a)], [[], 1, [true]]);
});

test('a payment that went to a found peer after the wait, which the node\'s own pool then gives: a chosen peer that came up meanwhile is not sent it', async () => {
  const x = await nodeOf({ limits: LONG, ownPeers: ['127.0.9.9'] });
  const f = [await found(x), await found(x)];
  const pool = await rogue(x, { from: '127.0.9.9' });
  const [pay] = x.pay;
  pool.send(stemOf(x, pay));
  await settled(() => onStem(x) === 1, 'held');
  await on(x, PEER.ownHopWaitMs, [...f, pool]);
  await settled(() => f.map(txs).flat().length === 1, 'to a found peer');
  const seed = await chosen(x);
  pool.send(stemOf(x, pay));
  await on(x, PEER.fluffMaxMs, [...f, seed, pool]);
  assert.deepEqual([f.map(txs).flat(), txs(seed), inOpen(x)], [[true], [], []]);
});

test('a payment of the node\'s own that waited and then goes to a found peer takes its place among the held as one given then: the order in which they go on when that peer closes its link is that of one passed on', async () => {
  const sees = async (kind) => {
    let has = true;
    // (went: with the waits as they are, so that its own wait begins at 27,033 ms.)
    const x = await nodeOf({ chosen: () => has, limits: kind === 'went' ? {} : LONG });
    const f = [await found(x), await found(x), await found(x)];
    const [mine, other] = x.pay;
    // The node's own waits for a first hop; meanwhile a peer gives another payment, which goes on.
    // (went: the chosen peer was sent it and its link then went; the wait starts when it would
    // have been opened.)
    // (lost: the same, and before it would have been opened the node has no chosen node any more.)
    const seed = kind === 'went' || kind === 'lost' ? await chosen(x) : null;
    if (kind !== 'passed') handIn(x, mine);
    if (seed) {
      await settled(() => txs(seed).length === 1, 'to the chosen peer');
      seed.socket.destroy();
      await gone(x, seed);
      if (kind === 'went') await on(x, 27_100 + 40_000, f);
      assert.deepEqual([f.map(txs).flat(), onStem(x)], [[], 1]);
    }
    const giver = await rogue(x, { from: '127.0.91.1' });
    giver.send(stemOf(x, other));
    await settled(() => f.some((r) => txs(r).length === 1), `the other went on, ${kind}`);
    const first = f.find((r) => txs(r).length === 1);
    if (kind === 'turned' || kind === 'lost') has = false;
    const extra = await found(x);
    if (kind === 'waited') await on(x, PEER.ownHopWaitMs, [...f, extra]);
    if (kind === 'went') await on(x, PEER.ownHopWaitMs - 40_000 + 500, [...f, extra]);
    if (kind === 'turned' || kind === 'lost') await on(x, PEER.fluffMaxMs, [...f, extra]);
    if (kind === 'passed') {
      const before = await rogue(x, { from: '127.0.92.1' });
      before.send(stemOf(x, mine));
    }
    await settled(() => txs(first).length === 2, `both with one found peer, ${kind}`);
    const sentTo = (r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
    const ids = [...new Set(sentTo(first))];
    first.socket.destroy();
    await settled(() => [...x.peers.peers].every((p) => p.key !== first.key), 'gone');
    const rest = [...f.filter((r) => r !== first), extra];
    await on(x, PEER.fluffMaxMs, [...rest, giver]);
    return rest.map((r) => sentTo(r).map((id) => ids.indexOf(id)));
  };
  const passed = await sees('passed');
  assert.deepEqual(passed.flat(), [0, 1]);
  assert.deepEqual(await sees('waited'), passed, 'after the wait');
  assert.deepEqual(await sees('went'), passed, 'after the wait, where the chosen peer was sent it and went');
  assert.deepEqual(await sees('turned'), passed, 'no node chosen any more, and a peer dialled');
  assert.deepEqual(await sees('lost'), passed, 'the chosen peer was sent it and went, no node chosen any more, and a peer dialled');
});

test('with two chosen peers up and no room on the link of either, the wait for a first hop still ends: the payment goes to a found peer', async () => {
  const x = await nodeOf();
  const [one, two] = [await chosen(x), await chosen(x)];
  const a = await found(x);
  for (const r of [one, two]) Object.defineProperty(peerOf(x, r), 'relayQueued', { get: () => 1e12, set() {}, configurable: true });
  handIn(x, x.pay[0]);
  await on(x, 27_100, [one, two, a]);
  assert.deepEqual([txs(one), txs(two), txs(a), inOpen(x)], [[], [], [], []]);
  // (Looked at every 27,033 ms: the wait of 60 s, counted from the first look, is over at the fourth.)
  await on(x, 3 * 27_100, [one, two, a]);
  assert.deepEqual([txs(one), txs(two), txs(a), inOpen(x), onStem(x)], [[], [], [true], [], 1]);
});

test('payments held with no peer to send them to, one of which waited for a first hop, go to a peer dialled then in the order in which they are held from then: the next peer is sent them in that order', async () => {
  const order = async (turns) => {
    let has = turns;
    const x = await nodeOf({ chosen: () => has, limits: LONG });
    const [one, two] = x.pay;
    handIn(x, one);
    has = false;
    handIn(x, two);
    const a = await found(x);
    await settled(() => txs(a).length === 2, `both sent, ${turns}`);
    const sentTo = (r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
    const ids = [...new Set(sentTo(a))];
    const b = await found(x);
    a.socket.destroy();
    await gone(x, a);
    await on(x, PEER.fluffMaxMs, [b]);
    return sentTo(b).map((id) => ids.indexOf(id));
  };
  assert.deepEqual(await order(false), [0, 1]);
  assert.deepEqual(await order(true), [0, 1], 'one waited for a chosen node');
});

test('with two chosen peers up and no room on the link of either for more than the wait, a link that then has room is sent the payment, and no found peer is', async () => {
  const x = await nodeOf();
  const [one, two] = [await chosen(x), await chosen(x)];
  const a = await found(x);
  const links = [one, two].map((r) => peerOf(x, r));
  for (const p of links) Object.defineProperty(p, 'relayQueued', { get: () => 1e12, set() {}, configurable: true });
  handIn(x, x.pay[0]);
  await on(x, 3 * 27_100, [one, two, a]);
  assert.deepEqual([txs(one), txs(two), txs(a), inOpen(x)], [[], [], [], []]);
  for (const p of links) Object.defineProperty(p, 'relayQueued', { value: 0, writable: true, configurable: true });
  await on(x, 27_100, [one, two, a]);
  assert.deepEqual([[...txs(one), ...txs(two)], txs(a), inOpen(x), onStem(x)], [[true], [], [], 1]);
});

test('a payment a found peer was sent before a node was chosen keeps its place among the held, as one passed on does: when a peer gives a copy of it, and when it waited for a first hop after that peer went', async () => {
  const sentTo = (x, r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
  // A copy of it comes once a node is chosen.
  const copy = async (turns) => {
    let has = false;
    const x = await nodeOf({ chosen: () => has, limits: LONG });
    const f = [await found(x), await found(x), await found(x)];
    const [mine, other] = x.pay;
    handIn(x, mine);
    await settled(() => f.some((r) => txs(r).length === 1), 'the first went on');
    const giver = await rogue(x, { from: '127.0.91.1' });
    giver.send(stemOf(x, other));
    await settled(() => f.some((r) => txs(r).length === 2), 'and the second');
    const first = f.find((r) => txs(r).length === 2);
    const ids = [...new Set(sentTo(x, first))];
    has = turns;
    giver.send(stemOf(x, mine));
    await readAll([giver, ...f]);
    first.socket.destroy();
    await gone(x, first);
    const rest = f.filter((r) => r !== first);
    await on(x, PEER.fluffMaxMs, [...rest, giver]);
    return rest.map((r) => sentTo(x, r).map((id) => ids.indexOf(id)));
  };
  const free = await copy(false);
  assert.deepEqual(free.flat(), [0, 1]);
  assert.deepEqual(await copy(true), free, 'a node is chosen by then');
  // Its found peer goes, with no other peer up, and a node is chosen by then: it does not
  // come under the rule of the node's own, and is opened when its embargo ends, as one passed on.
  for (const turns of [false, true]) {
    let has = false;
    const x = await nodeOf({ chosen: () => has });
    const a = await found(x);
    handIn(x, x.pay[0]);
    await settled(() => txs(a).length === 1, 'went on');
    has = turns;
    a.socket.destroy();
    await gone(x, a);
    await on(x, 27_100, []);
    assert.deepEqual([inOpen(x).length, onStem(x)], [1, 0], `chosen by then: ${turns}`);
  }
});

test('a payment the chosen peer was sent, whose link went, at a node that has no chosen node any more when it would be opened: it goes to a found peer, and the node does not open it itself', async () => {
  let has = true;
  const x = await nodeOf({ chosen: () => has });
  const f = [await found(x), await found(x)];
  const seed = await chosen(x);
  handIn(x, x.pay[0]);
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  seed.socket.destroy();
  await gone(x, seed);
  has = false;
  await on(x, 27_100, f);
  assert.deepEqual([f.map(txs).flat(), inOpen(x), onStem(x)], [[true], [], 1]);
  // That peer passes nothing on: the node opens the payment when its embargo ends, as any stem.
  await on(x, PEER.embargoMaxMs, f);
  assert.deepEqual([inOpen(x).length, onStem(x)], [1, 0]);
});

test('a payment held with no peer up, sent to a chosen peer that came and then went, at a node with no chosen node any more: it goes to a found peer, and the node does not open it itself', async () => {
  let has = false;
  const x = await nodeOf({ chosen: () => has });
  handIn(x, x.pay[0]);
  has = true;
  const seed = await chosen(x);
  await on(x, 1_000, [seed]);
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  const f = [await found(x), await found(x)];
  seed.socket.destroy();
  await gone(x, seed);
  has = false;
  await on(x, 27_100, f);
  assert.deepEqual([f.map(txs).flat(), inOpen(x), onStem(x)], [[true], [], 1]);
});

test('a payment that went to a found peer after the wait, handed in again: no other peer is sent it by the hand-in, with the chosen peer up or not, when its found peer has gone or the node\'s own slot leads to another by now', async () => {
  for (const up of [false, true]) for (const how of ['gone', 'turned']) {
    const x = await nodeOf({ limits: LONG });
    const f = [await found(x), await found(x), await found(x)];
    const [pay] = x.pay;
    handIn(x, pay);
    await on(x, PEER.ownHopWaitMs, f);
    await settled(() => f.map(txs).flat().length === 1, 'sent on after the wait');
    const first = f.find((r) => txs(r).length === 1);
    const seed = up ? await chosen(x) : null;
    const others = f.filter((r) => r !== first);
    if (how === 'gone') {
      first.socket.destroy();
      await gone(x, first);
    } else {
      x.peers.epoch = { ...x.peers.epoch, slots: others.map((r) => peerOf(x, r)), self: 0, routes: new Map() };
    }
    // (What its found peer's going sends on, to the next edge of its slot, is not the hand-in's:
    // a chosen peer may hold that slot as any dialled peer may.)
    const all = [...others, ...(seed ? [seed] : [])];
    await on(x, PEER.fluffMaxMs, all);
    const before = x.events.filter((e) => e.type === 'stem').length;
    const had = all.map(txs).flat().length;
    assert.equal(x.peers.submitTx(pay).reason, 'known');
    await readAll(all);
    assert.deepEqual([x.events.filter((e) => e.type === 'stem').length - before, all.map(txs).flat().length - had, inOpen(x)], [0, 0, []], `chosen up ${up}, ${how}`);
  }
});

test('a payment the chosen peer was sent, whose link went, at a node with no chosen node any more: when a peer gives another payment and then a copy of it, it is held as one given then', async () => {
  for (const late of [false, true]) {
  let has = true;
  const x = await nodeOf({ chosen: () => has, limits: LONG });
  const f = [await found(x), await found(x), await found(x)];
  const seed = await chosen(x);
  const [mine, other] = x.pay;
  handIn(x, mine);
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  seed.socket.destroy();
  await gone(x, seed);
  if (!late) has = false;
  const giver = await rogue(x, { from: '127.0.91.1' });
  giver.send(stemOf(x, other));
  await settled(() => f.some((r) => txs(r).length === 1), 'the other went on');
  has = false;
  giver.send(stemOf(x, mine));
  await settled(() => f.some((r) => txs(r).length === 2), 'and the copy');
  const first = f.find((r) => txs(r).length === 2);
  const sentTo = (r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
  const ids = [...new Set(sentTo(first))];
  first.socket.destroy();
  await gone(x, first);
  const rest = f.filter((r) => r !== first);
  await on(x, PEER.fluffMaxMs, [...rest, giver]);
  assert.deepEqual(rest.map((r) => sentTo(r).map((id) => ids.indexOf(id))).flat(), [0, 1], `no node chosen any more only after the other came: ${late}`);
  }
});

// The epoch's two slots, set by hand: the node's own is `self`.
const slotsOf = (x, a, b, self) => {
  x.peers.epoch = { slots: [peerOf(x, a), peerOf(x, b)], self, routes: new Map(), timer: null };
};

test('a share of the node\'s own keeps its place among the held when a peer gives a copy of it, as one passed on does: the order in which the peer it went to is sent them again does not tell whose it is', async () => {
  const sees = async (kind) => {
    const clock = newClock();
    const time = peerTime();
    const x = await peerNode(clock, { time, random: relays, chosen: true, limits: { askHeld: 0, idleMs: 1e12, fluffMeanMs: 0, ...LONG } });
    const [pay] = x.fund(1).map((c) => x.spend(c));
    const timeMs = x.node.tip.timeMs + 60_000n;
    clock.ms = timeMs;
    const made = x.node.candidate({ timeMs, seats: [] });
    const share = honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
    Object.assign(x, { time });
    const seed = await chosen(x);
    const giver = await rogue(x, { from: '127.0.91.1' });
    const before = await rogue(x, { from: '127.0.92.1' });
    const step = async (fn) => {
      const n = x.events.length;
      fn();
      await settled(() => x.events.slice(n).some((e) => e.type === 'stem'), `step, ${kind}`);
    };
    if (kind === 'own') await step(() => x.peers.submitShare(share.wire));
    else await step(() => before.send(peerSay.relay('share', share.wire, true)));
    await step(() => giver.send(stemOf(x, pay)));
    await step(() => giver.send(peerSay.relay('share', share.wire, true)));
    seed.socket.destroy();
    await gone(x, seed);
    const again = await chosen(x);
    await on(x, 5_000, [again]);
    return again.got.filter((m) => m.stem).map((m) => (m.t === T.tx ? 'tx' : 'share'));
  };
  const passed = await sees('passed');
  assert.deepEqual(passed, ['share', 'tx']);
  assert.deepEqual(await sees('own'), passed);
});

test('a payment that went to a found peer after the wait, given again by the node\'s own pool: no other peer is sent it by that, as none is when it was passed on', async () => {
  for (const up of [false, true]) for (const how of ['turned', 'gone']) {
    const sent = async (own) => {
      const x = await nodeOf({ limits: { ...LONG, fluffMeanMs: 2_500 }, ownPeers: ['127.0.9.9'] });
      const [a, b] = [await found(x), await found(x)];
      const before = await rogue(x, { from: '127.0.92.1' });
      const pool = await rogue(x, { from: '127.0.9.9' });
      slotsOf(x, b, a, 1);
      const [pay] = x.pay;
      if (own) {
        pool.send(stemOf(x, pay));
        await settled(() => onStem(x) === 1, 'held');
        await on(x, PEER.ownHopWaitMs, [a, b]);
      } else {
        x.peers.epoch.routes.set(peerOf(x, before), { slot: 1, opens: false });
        before.send(stemOf(x, pay));
      }
      await settled(() => txs(a).length === 1, `with its found peer, own ${own}`);
      const seed = up ? await chosen(x) : null;
      await on(x, 60_000, [a, b]);
      if (how === 'turned') slotsOf(x, b, a, 0);
      else {
        a.socket.destroy();
        await gone(x, a);
        if (seed) x.peers.epoch.slots[1] = peerOf(x, seed);
      }
      const had = txs(b).length;
      pool.send(stemOf(x, pay));
      await readAll([pool, b, ...(seed ? [seed] : [])]);
      await readAll([pool, b]);
      return txs(b).length - had;
    };
    assert.deepEqual([await sent(true), await sent(false)], [0, 0], `chosen up ${up}, ${how}`);
  }
});

test('a payment a found peer was sent before a node was chosen, given again by the node\'s own pool: it stays on that peer\'s way, and goes on when that peer closes its link, as one passed on', async () => {
  const sent = async (own) => {
    let has = false;
    const x = await nodeOf({ chosen: () => has, limits: LONG, ownPeers: ['127.0.9.9'] });
    const [a, b] = [await found(x), await found(x)];
    const before = await rogue(x, { from: '127.0.92.1' });
    const pool = await rogue(x, { from: '127.0.9.9' });
    slotsOf(x, b, a, 1);
    x.peers.epoch.routes.set(peerOf(x, before), { slot: 1, opens: false });
    const [pay] = x.pay;
    (own ? pool : before).send(stemOf(x, pay));
    await settled(() => txs(a).length === 1, `with its found peer, own ${own}`);
    const seed = await chosen(x);
    has = true;
    pool.send(stemOf(x, pay));
    await settled(() => txs(seed).length === 1, 'the chosen peer beside');
    const c = await found(x);
    x.peers.epoch.slots = [peerOf(x, b), peerOf(x, a)];
    a.socket.destroy();
    await gone(x, a);
    x.peers.epoch.slots = [peerOf(x, b), peerOf(x, c)];
    await on(x, 60_000, [b, c, seed]);
    return txs(b).length + txs(c).length;
  };
  assert.deepEqual([await sent(true), await sent(false)], [1, 1]);
});

test('a payment that waits for a first hop at a node that has no chosen node any more, handed in again and so sent to a found peer: that peer is its edge from then, no second found peer is sent it when the epoch turns and the held are looked at, and it is opened when its embargo ends', async () => {
  let has = true;
  const x = await nodeOf({ chosen: () => has });
  const [a, b] = [await found(x), await found(x)];
  slotsOf(x, b, a, 1);
  const [pay] = x.pay;
  handIn(x, pay);
  await on(x, 20_000, [a, b]);
  has = false;
  assert.equal(x.peers.submitTx(pay).reason, 'known');
  await readAll([a, b]);
  assert.deepEqual([txs(a).length, txs(b).length], [1, 0]);
  slotsOf(x, b, a, 0);
  // (A peer dialled: the held stems with no edge are looked at.)
  const c = await found(x);
  await on(x, 10_000, [a, b, c]);
  // (On the stem, that is: in the open every peer is told it.)
  const stems = (r) => txs(r).filter(Boolean).length;
  assert.deepEqual([stems(a), stems(b), stems(c), onStem(x)], [1, 0, 0, 1]);
  await on(x, PEER.embargoMaxMs, [a, b, c]);
  assert.deepEqual([stems(a), stems(b), stems(c), inOpen(x).length, onStem(x)], [1, 0, 0, 1, 0]);
});

test('a payment that waits for a first hop at a node that has no chosen node any more, given again by the node\'s own pool and so sent to a found peer: it takes its place among the held as one given then, so the order in which they go on when that peer closes its link is the order that peer was sent them in', async () => {
  let has = true;
  const x = await nodeOf({ chosen: () => has, limits: LONG, ownPeers: ['127.0.9.9'] });
  const a = await found(x);
  const giver = await rogue(x, { from: '127.0.91.1' });
  const pool = await rogue(x, { from: '127.0.9.9' });
  const [mine, other] = x.pay;
  pool.send(stemOf(x, mine));
  await settled(() => onStem(x) === 1, 'the pool\'s payment waits');
  assert.deepEqual(txs(a), []);
  has = false;
  giver.send(stemOf(x, other));
  await settled(() => txs(a).length === 1, 'the other went on');
  pool.send(stemOf(x, mine));
  await settled(() => txs(a).length === 2, 'both with the found peer');
  const sentTo = (r) => x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id);
  const ids = [...new Set(sentTo(a))];
  const b = await found(x);
  a.socket.destroy();
  await gone(x, a);
  await on(x, PEER.fluffMaxMs, [b, giver, pool]);
  assert.deepEqual(sentTo(b).map((id) => ids.indexOf(id)), [0, 1]);
});

test('a payment that waits for a first hop, handed in again while a node is chosen: no found peer is sent it', async () => {
  const x = await nodeOf();
  const a = await found(x);
  const [pay] = x.pay;
  handIn(x, pay);
  await on(x, 40_000, [a]);
  assert.equal(x.peers.submitTx(pay).reason, 'known');
  await readAll([a]);
  assert.deepEqual([txs(a), inOpen(x).length, onStem(x)], [[], 0, 1]);
});

test('a payment that waits for a first hop, handed in again with no peer dialled while the node has no chosen node: its wait goes on, and a chosen peer dialled in that time is its first hop', async () => {
  let has = true;
  const x = await nodeOf({ chosen: () => has });
  const [pay] = x.pay;
  handIn(x, pay);
  await on(x, 10_000, []);
  has = false;
  assert.equal(x.peers.submitTx(pay).reason, 'known');
  has = true;
  await on(x, 40_000, []);
  assert.deepEqual([inOpen(x).length, onStem(x)], [0, 1]);
  const a = await found(x);
  const seed = await chosen(x);
  await settled(() => txs(seed).length === 1, 'to the chosen peer');
  await readAll([a]);
  assert.deepEqual(txs(a), []);
});

test('a payment handed in before a node was chosen and with no peer dialled, which then waits for a first hop, handed in again an epoch later where no node is chosen any more: one found peer is sent it, that of the own slot of now', async () => {
  let has = false;
  const x = await nodeOf({ chosen: () => has });
  const [pay] = x.pay;
  handIn(x, pay);
  const [s] = x.peers.stem.values();
  has = true;
  // (Its embargo ends with a node chosen and none up: it waits for a first hop.)
  await on(x, 30_000, []);
  assert.deepEqual([typeof s.slot, inOpen(x).length, onStem(x)], ['number', 0, 1]);
  const [a, b] = [await found(x), await found(x)];
  await readAll([a, b]);
  assert.deepEqual([txs(a), txs(b)], [[], []]);
  const k = s.slot;
  has = false;
  slotsOf(x, k === 0 ? a : b, k === 0 ? b : a, 1 - k);
  assert.equal(x.peers.submitTx(pay).reason, 'known');
  await readAll([a, b]);
  assert.deepEqual([txs(a).length, txs(b).length], [0, 1]);
});

test('a payment that waits for a first hop with no peer dialled, given again where no node is chosen any more, and another given after it: a peer dialled then is sent them in the order they were given in, after one given before, and so is the next when that peer closes its link', async () => {
  for (const way of ['wallet', 'pool']) {
    let has = true;
    const x = await nodeOf({ chosen: () => has, limits: LONG, ownPeers: ['127.0.9.9'] });
    const pool = await rogue(x, { from: '127.0.9.9' });
    const give = async (i) => {
      if (way === 'wallet') return void x.peers.submitTx(x.pay[i]);
      pool.send(stemOf(x, x.pay[i]));
      await readAll([pool]);
    };
    await give(0);
    await settled(() => onStem(x) === 1, `held, ${way}`);
    const [first] = x.peers.stem.keys();
    await on(x, 10_000, [pool]);
    has = false;
    // (Another of its own given meanwhile is held before it, as before one not held till now.)
    await give(2);
    await settled(() => onStem(x) === 2, `another, ${way}`);
    const [passed] = [...x.peers.stem.keys()].filter((id) => id !== first);
    await give(0);
    await on(x, 1_000, [pool]);
    await give(1);
    await settled(() => onStem(x) === 3, `the second, ${way}`);
    const second = [...x.peers.stem.keys()].find((id) => id !== first && id !== passed);
    const sentTo = (r) => [...new Set(x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id))];
    const a = await found(x);
    await on(x, 2_000, [a, pool]);
    await settled(() => txs(a).length === 3, `all with the found peer, ${way}`);
    const b = await found(x);
    a.socket.destroy();
    await gone(x, a);
    await on(x, 5_000, [b, pool]);
    assert.deepEqual([sentTo(a), sentTo(b)], [[passed, first, second], [passed, first, second]], way);
  }
});

test('a payment of the node\'s own pool given before a node was chosen and with no peer dialled, which then waits for a first hop, given again by the pool an epoch later where no node is chosen any more: it goes by the own slot of now, and on to the peer that takes that slot when the one it went to closes its link', async () => {
  let has = false;
  const x = await nodeOf({ chosen: () => has, ownPeers: ['127.0.9.9'] });
  const pool = await rogue(x, { from: '127.0.9.9' });
  const [pay] = x.pay;
  pool.send(stemOf(x, pay));
  await settled(() => onStem(x) === 1, 'held');
  const [s] = x.peers.stem.values();
  has = true;
  // (Its embargo ends with a node chosen and none up: it waits for a first hop.)
  await on(x, 30_000, [pool]);
  assert.deepEqual([typeof s.slot, inOpen(x).length, onStem(x)], ['number', 0, 1]);
  const [a, b] = [await found(x), await found(x)];
  await readAll([a, b]);
  const k = s.slot;
  has = false;
  slotsOf(x, k === 0 ? a : b, k === 0 ? b : a, 1 - k);
  pool.send(stemOf(x, pay));
  await settled(() => txs(b).length === 1, 'to the peer of the own slot of now');
  assert.deepEqual(txs(a), []);
  const c = await found(x);
  b.socket.destroy();
  await gone(x, b);
  x.peers.epoch.slots = k === 0 ? [peerOf(x, a), peerOf(x, c)] : [peerOf(x, c), peerOf(x, a)];
  await on(x, 5_000, [a, c, pool]);
  assert.deepEqual([txs(a).length, txs(c).length], [0, 1]);
});

test('a payment that waits for a first hop with no peer dialled, given again where no node is chosen any more: its place is that of the first time it is given so, and of the first time after a node was chosen again', async () => {
  for (const way of ['wallet', 'pool']) for (const back of [false, true]) {
    let has = true;
    const x = await nodeOf({ chosen: () => has, limits: back ? {} : LONG, ownPeers: ['127.0.9.9'] });
    const pool = await rogue(x, { from: '127.0.9.9' });
    const give = async (i) => {
      if (way === 'wallet') return void x.peers.submitTx(x.pay[i]);
      pool.send(stemOf(x, x.pay[i]));
      await readAll([pool]);
    };
    await give(0);
    await settled(() => onStem(x) === 1, `held, ${way}`);
    const [first] = x.peers.stem.keys();
    await on(x, 10_000, [pool]);
    has = false;
    await give(0);
    if (back) {
      // (A node is chosen again, none up, and the payment is given again; then none is chosen.)
      has = true;
      await on(x, 30_000, [pool]);
      await give(0);
      has = false;
    }
    await give(1);
    await settled(() => onStem(x) === 2, `the second, ${way}`);
    const second = [...x.peers.stem.keys()].find((id) => id !== first);
    // (back: given again now, it is behind the second, as one not held till now. Else given a
    // third time it keeps the place of the first.)
    await give(0);
    const a = await found(x);
    await on(x, 3_000, [a, pool]);
    const sentTo = (r) => [...new Set(x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id))];
    assert.deepEqual(sentTo(a), back ? [second, first] : [first, second], `${way}, chosen again ${back}`);
  }
});

test('a payment given again with no peer dialled where no node is chosen any more, then sent to a chosen peer whose link goes: with no node chosen again it is behind one given meanwhile, as one that waited', async () => {
  for (const way of ['wallet', 'pool']) {
    let has = true;
    const x = await nodeOf({ chosen: () => has, limits: LONG, ownPeers: ['127.0.9.9'] });
    const pool = await rogue(x, { from: '127.0.9.9' });
    const give = async (i) => {
      if (way === 'wallet') return void x.peers.submitTx(x.pay[i]);
      pool.send(stemOf(x, x.pay[i]));
      await readAll([pool]);
    };
    await give(0);
    await settled(() => onStem(x) === 1, `held, ${way}`);
    const [first] = x.peers.stem.keys();
    await on(x, 10_000, [pool]);
    has = false;
    await give(0);
    has = true;
    const seed = await chosen(x);
    await settled(() => txs(seed).length === 1, `to the chosen peer, ${way}`);
    seed.socket.destroy();
    await gone(x, seed);
    has = false;
    await give(1);
    await settled(() => onStem(x) === 2, `the second, ${way}`);
    const second = [...x.peers.stem.keys()].find((id) => id !== first);
    const a = await found(x);
    await on(x, 3_000, [a, pool]);
    const sentTo = (r) => [...new Set(x.events.filter((e) => e.type === 'stem' && e.to === r.key).map((e) => e.id))];
    assert.deepEqual(sentTo(a), [second, first], way);
  }
});

test('a payment handed in with no peer dialled where no node is chosen, and handed in again once peers are dialled and before the held are looked at: the peer it goes to is its edge, and no second found peer is sent it though the own slot was another when it was first handed in', async () => {
  for (const kind of ['waited', 'never']) {
    let has = kind === 'waited';
    const x = await nodeOf({ chosen: () => has, limits: { ...LONG, fluffMeanMs: 2500 } });
    const [pay] = x.pay;
    // (waited: handed in while a node was chosen and none up; then none is chosen any more.)
    if (kind === 'waited') x.peers.submitTx(pay);
    await on(x, 5_000, []);
    has = false;
    x.peers.submitTx(pay);
    const [s] = x.peers.stem.values();
    const k = s.slot;
    assert.equal(typeof k, 'number', kind);
    const [a, b] = [await found(x), await found(x)];
    // (The own slot is a's now; the slot the held one has is b's.)
    slotsOf(x, k === 0 ? b : a, k === 0 ? a : b, 1 - k);
    x.peers.submitTx(pay);
    await readAll([a, b]);
    const stems = (r) => txs(r).filter(Boolean).length;
    assert.deepEqual([stems(a), stems(b), s.edge === peerOf(x, a)], [1, 0, true], kind);
    await on(x, 3_000, [a, b]);
    assert.deepEqual([stems(a), stems(b)], [1, 0], `${kind}, after the look at the held`);
    // (Its slot is the own slot of that hand-in: when a closes, it goes on to the peer that takes a's place.)
    const c = await found(x);
    a.socket.destroy();
    await gone(x, a);
    x.peers.epoch.slots = k === 0 ? [peerOf(x, b), peerOf(x, c)] : [peerOf(x, c), peerOf(x, b)];
    await on(x, 5_000, [b, c]);
    assert.deepEqual([stems(b), stems(c)], [0, 1], `${kind}, after its edge closed`);
  }
});

test('a share of the node\'s own handed in with no peer dialled, and handed in again once peers are dialled and before the held are looked at: the peer it goes to is its edge, also where a node is chosen, and no second found peer is sent it', async () => {
  const clock = newClock();
  const time = peerTime();
  const x = await peerNode(clock, { time, random: relays, chosen: true, limits: { askHeld: 0, idleMs: 1e12, ...LONG, fluffMeanMs: 2500 } });
  const timeMs = x.node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  Object.assign(x, { time });
  x.peers.submitShare(share.wire);
  await settled(() => onStem(x) === 1, 'held');
  const [s] = x.peers.stem.values();
  const k = s.slot;
  assert.equal(typeof k, 'number');
  const [a, b] = [await found(x), await found(x)];
  // (The own slot is a's now; the slot the held one has is b's.)
  slotsOf(x, k === 0 ? b : a, k === 0 ? a : b, 1 - k);
  x.peers.submitShare(share.wire);
  await readAll([a, b]);
  const stems = (r) => r.got.filter((m) => m.stem && m.t !== T.tx).length;
  assert.deepEqual([stems(a), stems(b)], [1, 0]);
  await on(x, 3_000, [a, b]);
  assert.deepEqual([stems(a), stems(b)], [1, 0], 'after the look at the held');
});
