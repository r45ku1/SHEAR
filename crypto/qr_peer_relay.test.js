// Transactions and shares between peers (crypto/qr/peer.js): the stem phase first, then the
// open. What a wallet or a miner hands its own node is passed along a line of single peers
// before any node tells it to all, so the first node to tell it widely is not the node that
// made it, and nothing a node sends tells its own from what it passes on.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';

import { PEER, QPeers, PEER_MSG as T, peerFrame, peerSay, peerNetGroup, peerCopyGroup, peerAskerGroup } from './qr/peer.js';
import { shownWait } from './qr/shown.js';
import { blockBody, headerId, itemDigest } from './qr/block.js';
import { shareFloorTier, shareTopTier } from './qr/share_dag.js';
import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { walletKeys, honestDagShare, attackDagShare, attackDagWire, attackHeader, referenceProofWire, honestQTx, honestQReplace, honestQBatch, honestQClaim, honestQLockTx, attackQTx } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, part, rogue, mark, thrownOut, peerTime, timeTo, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

// A node that passes on the stems of every peer, and one that opens those of every peer: what the
// draw for each peer that gives stems decides, once an epoch (crypto/qr_peer_stem_source.test.js).
const relays = () => 0.5;
const opens = () => 0.1;
const holds = (x, tx) => x.node.mempool.entries.some((e) => e.tx === tx || referenceProofWire(e.tx.proof).equals(referenceProofWire(tx.proof)));
const item = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const kinds = (list, type) => list.filter((e) => e.type === type).map((e) => e.at);

// A line of nodes, each dialling the next, on one chain, the first with coins to spend.
async function line(count, { coins = 1, random = relays, limits = {} } = {}) {
  const clock = newClock();
  const log = [];
  const nodes = [];
  for (let i = 0; i < count; i++) nodes.push(await peerNode(clock, { name: 'abcdefgh'[i], log, random: Array.isArray(random) ? random[i] : random, limits }));
  for (let i = 0; i + 1 < count; i++) await join(nodes[i], nodes[i + 1]);
  const held = nodes[0].fund(coins);
  await settled(() => nodes.every((x) => same(x, nodes[0])), 'one chain');
  log.length = 0;
  for (const x of nodes) x.events.length = 0;
  return { clock, log, nodes, coins: held };
}

test('a wallet transaction goes down a stem of single dialled peers, is in no mempool on the way, and its own node is not the first to tell it', async () => {
  const { log, nodes, coins } = await line(4);
  const [a, b, c, d] = nodes;
  // One more peer, which dialled the wallet's node: a stem never goes to it.
  const e = await peerNode(a.clock, { name: 'e', log, random: relays });
  await join(e, a);
  await settled(() => same(e, a), 'e on the chain');
  log.length = 0;

  const tx = a.spend(coins[0]);
  assert.deepEqual(a.peers.submitTx(tx), { ok: true });
  // Taken, and held aside: not in the node's mempool, so not in what it would mine or serve.
  assert.equal(a.node.mempool.entries.length, 0);
  assert.deepEqual(a.peers.submitTx(tx), { ok: false, reason: 'known' });
  await settled(() => [a, b, c, d, e].every((x) => holds(x, tx)), 'in every mempool');
  // The stem: a to b to c to d, and d (which dialled no one) opened it. (Each of the two hand-ins
  // goes to the edge of a's own slot, which is sent the bytes once: b passes them on once.)
  assert.deepEqual(log.filter((x) => x.type === 'stem').map((x) => [x.at, x.own, x.to]), [['a', true, b.key], ['a', true, b.key], ['b', false, c.key], ['c', false, d.key], ['d', false, null]]);
  // The first node to tell it in the open is the last of the stem; the wallet's own node took
  // it into its mempool only when it came back in the open, after every node of the stem.
  assert.deepEqual(kinds(log, 'open').slice(0, 4), ['d', 'c', 'b', 'a']);
  assert.deepEqual(kinds(log, 'stem').includes('e'), false);
  assert.ok(log.filter((x) => x.type === 'open').every((x) => x.ok));
  assert.deepEqual(nodes.concat(e).map((x) => x.faults()), [[], [], [], [], []]);
  // Any node may mine it, and all end as one node. (R163: a block names it, the next holds it.)
  c.mineHeld();
  await settled(() => [a, b, d, e].every((x) => same(x, c)), 'one chain again');
  assert.equal(c.node.block(c.node.height).body.items.length, 1);
  assert.ok([a, b, c, d, e].every((x) => x.node.mempool.entries.length === 0));
});

test('what a node sends for its own transaction is, byte for byte, what it sends for one it passes on', async () => {
  const { nodes, coins } = await line(2, { coins: 2 });
  const [a, b] = nodes;
  // Two listeners that only watch: one dialled by the wallet's node, one by a node that passes
  // the same transaction on. (b dials no one else, so its stems go to its watcher.)
  a.peers.disconnect(b.key);
  await settled(() => a.peers.list().length === 0 && b.peers.list().length === 0, 'parted');
  const watchA = await rogue(a, { listen: true });
  const watchB = await rogue(b, { listen: true });
  const tx = a.spend(coins[0]);
  assert.deepEqual(a.peers.submitTx(tx), { ok: true });
  await settled(() => watchA.asked(T.tx).length === 1, 'the own stem seen');
  // The same stem, handed to b by a peer that dialled it.
  const giver = await rogue(b);
  giver.send(watchA.asked(T.tx)[0]);
  await settled(() => watchB.asked(T.tx).length === 1, 'the passed-on stem seen');
  const txFrames = (w) => w.frames.filter((f, i) => w.got[i].t === T.tx);
  const [own, passed] = [txFrames(watchA), txFrames(watchB)];
  assert.deepEqual([own.length, passed.length], [1, 1]);
  assert.ok(own[0].equals(passed[0]));
  // And it is the transaction and one flag: nothing that counts hops or names a node.
  assert.deepEqual(Object.keys(watchA.asked(T.tx)[0]).sort(), ['item', 'stem', 't']);
  assert.ok(own[0].equals(peerFrame(peerSay.relay('tx', item(a, tx), true))));
  assert.equal(a.node.mempool.entries.length + b.node.mempool.entries.length, 0);
  // A stem never goes back as a stem to the peer it came from: handed one by the only peer it
  // dialled, b has no edge left for it and opens it. That peer hears of it in the open, as
  // every peer does.
  const other = a.spend(coins[1]);
  watchB.send(peerSay.relay('tx', item(a, other), true));
  await settled(() => holds(b, other) && watchB.asked(T.tx).length === 2, 'opened at b');
  await pause(50);
  assert.deepEqual(watchB.asked(T.tx).map((m) => m.stem), [true, false]);
  assert.deepEqual(b.events.filter((e) => e.type === 'stem').map((e) => [e.own, e.to]), [[false, watchB.key], [false, null]]);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a stem that dies on the way is opened after a wait by the node that holds it', async () => {
  const { nodes, coins } = await line(2, { limits: { embargoMeanMs: 40, embargoMaxMs: 200 } });
  const [a, b] = nodes;
  // The wallet's node stems to a peer that swallows it. (b dialled no one: it gets no stem.)
  a.peers.disconnect(b.key);
  await settled(() => a.peers.list().length === 0 && b.peers.list().length === 0, 'parted');
  const sink = await rogue(a, { listen: true });
  await join(b, a);
  const tx = a.spend(coins[0]);
  assert.deepEqual(a.peers.submitTx(tx), { ok: true });
  assert.equal(holds(a, tx) || holds(b, tx), false);
  // Nothing comes back in the open: after its wait the node opens the stem itself, and tells
  // every peer.
  await settled(() => holds(a, tx) && holds(b, tx), 'opened after the wait');
  await settled(() => sink.asked(T.tx).length === 2, 'told in the open');
  assert.deepEqual(sink.asked(T.tx).map((m) => m.stem), [true, false]);
  assert.deepEqual(a.events.filter((e) => e.type === 'stem' || e.type === 'open').map((e) => [e.type, e.to ?? e.ok]).slice(-2), [['stem', sink.key], ['open', true]]);
});

test('a node with no peer it dialled keeps its own transaction back until it has one; a node that opens stems still stems its own', async () => {
  const clock = newClock();
  const log = [];
  const a = await peerNode(clock, { name: 'a', log, random: opens });
  const b = await peerNode(clock, { name: 'b', log, random: opens });
  const c = await peerNode(clock, { name: 'c', log, random: relays });
  await join(b, a);
  await join(c, b);
  const [coin, second] = a.fund(2);
  await settled(() => same(a, b) && same(a, c), 'one chain');
  log.length = 0;
  // Only a peer that dialled it: the node holds its own transaction, and tells no one.
  const tx = a.spend(coin);
  assert.deepEqual(a.peers.submitTx(tx), { ok: true });
  await pause(150);
  assert.deepEqual(log.map((x) => [x.at, x.type, x.to]), [['a', 'stem', null]]);
  assert.equal(holds(a, tx) || holds(b, tx), false);
  // It dials a peer: the stem goes out. This node opens what it is given, yet stemmed its own.
  // c passes it on to the peer it dialled, b, which opens what it is given.
  await join(a, c);
  await settled(() => [a, b, c].every((x) => holds(x, tx)), 'everywhere');
  assert.deepEqual(log.filter((x) => x.type === 'stem').map((x) => [x.at, x.own, x.to]), [['a', true, null], ['a', true, c.key], ['c', false, b.key], ['b', false, null]]);
  assert.deepEqual(kinds(log, 'open')[0], 'b');
  // A stem handed to a node that opens: it opens it, though it has a peer it dialled.
  log.length = 0;
  const giver = await rogue(a);
  giver.send(peerSay.relay('tx', item(a, a.spend(second)), true));
  await settled(() => [a, b, c].every((x) => x.node.mempool.entries.length === 2), 'the second everywhere');
  assert.deepEqual(log.filter((x) => x.type === 'stem').map((x) => [x.at, x.own, x.to]), [['a', false, null]]);
  assert.equal(kinds(log, 'open')[0], 'a');
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
});

test('a solo miner share goes down the stem like a transaction, and then into every share pool; the next block seats it and the one after commits it', async () => {
  const { log, nodes } = await line(3, { coins: 0 });
  const [a, b, c] = nodes;
  const share = (x, keys = walletKeys(), more = {}) => {
    const timeMs = x.node.tip.timeMs + 60_000n;
    const made = x.node.candidate({ timeMs, seats: [] });
    assert.equal(made.ok, true, made.reason);
    return honestDagShare({ dag: x.node.dag, keys, tier: shareFloorTier(made.bits), template: made.template, timeMs, ...more });
  };
  const own = share(a);
  a.clock.ms = a.node.tip.timeMs + 60_000n;
  assert.deepEqual(a.peers.submitShare(own.wire), { ok: true });
  assert.equal(a.node.shares.size, 0);
  await settled(() => [a, b, c].every((x) => x.node.shares.has(own.id)), 'in every share pool');
  assert.deepEqual(log.filter((x) => x.type === 'stem').map((x) => [x.at, x.kind, x.own, x.to]), [['a', 'share', true, b.key], ['b', 'share', false, c.key], ['c', 'share', false, null]]);
  assert.deepEqual(kinds(log, 'open'), ['c', 'b', 'a']);
  // The next block, mined by another node, seats it (SY-15 A): every share pool keeps it.
  // The block after commits it. Every node takes both blocks without asking for the share.
  const seating = b.mine();
  assert.deepEqual([seating.block.shares.length, seating.block.seats.map((s) => headerId(s.header).equals(own.id))], [0, [true]]);
  await settled(() => same(a, b) && same(c, b), 'one chain');
  assert.ok([a, b, c].every((x) => x.node.shares.size === 1 && x.node.shares.has(own.id)));
  const mined = b.mine();
  assert.deepEqual([mined.block.seats.length, mined.block.shares.map((s) => headerId(s.header).equals(own.id))], [0, [true]]);
  await settled(() => same(a, b) && same(c, b), 'one chain');
  assert.deepEqual([a, c].map((x) => x.events.filter((e) => e.type === 'block').map((e) => [e.ok, e.asked])), [[[true, 0], [true, 0]], [[true, 0], [true, 0]]]);
  assert.ok([a, b, c].every((x) => x.node.shares.size === 0));

  // A share no honest node sends: its sender is hung up on. One that is only late: it is not.
  const before = mark(c);
  const top = shareTopTier(c.node.tip.bits);
  c.clock.ms = c.node.tip.timeMs + 60_000n;
  const opts = () => {
    const timeMs = c.node.tip.timeMs + 60_000n;
    return { dag: c.node.dag, keys: walletKeys(), tier: top, template: c.node.candidate({ timeMs, seats: [] }).template, timeMs };
  };
  const bad = {
    'share:share_work': () => attackDagShare(opts(), 'work', 'unmet').wire,
    'share:share_tier_high': () => attackDagShare(opts(), 'tier', top + 1).wire,
    shape: () => attackDagWire(share(c).wire, 'header', (h) => h.subarray(1)),
    // A difficulty other than the rule gives after the share's parent, and a time that is
    // not after its parent's: every node says the same of them.
    'share:share_bits': () => attackDagWire(share(c).wire, 'header', (h) => attackHeader(h, 'bits', (bits) => bits + 1)),
    'share:share_time': () => attackDagWire(share(c).wire, 'header', (h) => attackHeader(h, 'timeMs', () => c.node.tip.timeMs)),
  };
  for (const [reason, wire] of Object.entries(bad)) {
    for (const stem of [true, false]) {
      const r = await rogue(c);
      r.send(peerSay.relay('share', wire(), stem));
      await thrownOut(c, r, reason, before);
    }
  }
  const late = await rogue(c);
  late.send(peerSay.relay('share', attackDagShare(opts(), 'prev', Buffer.alloc(48, 5)).wire, false));
  late.send(peerSay.relay('share', own.wire, false));
  await pause(100);
  assert.equal(late.closed, null);
  assert.equal(c.node.shares.size, 0);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a transaction no honest node sends: its sender is hung up on, in the stem and in the open', async () => {
  const { nodes, coins } = await line(2, { coins: 2 });
  const [a, b] = nodes;
  const before = mark(b);
  const good = a.spend(coins[0]);
  const bad = {
    tx: () => attackDagWire(item(a, good), 'kind', () => 7),
    'tx ': () => attackDagWire(item(a, good), 'core', (core) => core.subarray(1)),
    'tx  ': () => attackDagWire(item(a, good), 'proof', () => Buffer.from('no proof')),
    'tx:spend_proof:binding': () => attackDagWire(item(a, good), 'proof', () => item(a, a.spend(coins[1])).proof),
  };
  for (const [reason, wire] of Object.entries(bad)) {
    for (const stem of [true, false]) {
      const r = await rogue(b);
      r.send(peerSay.relay('tx', wire(), stem));
      await thrownOut(b, r, reason.trim(), before);
      assert.equal(b.node.mempool.entries.length, 0);
      assert.equal(b.peers.stem.size, 0);
    }
  }
  assert.equal(b.faults().length, 8);
  assert.deepEqual(a.faults(), []);
});

// Two nodes on one chain with no link between them, the first with coins, each with a peer it
// dialled that only listens (its stem edge).
async function apart(random, coins = 1, limits = {}) {
  const clock = newClock();
  const h = await peerNode(clock, { name: 'h', random, limits });
  const f = await peerNode(clock, { name: 'f', random, limits });
  const held = h.fund(coins);
  await join(f, h);
  await settled(() => same(f, h), 'one chain');
  f.peers.disconnect(h.key);
  await settled(() => f.peers.list().length === 0 && h.peers.list().length === 0, 'parted');
  const edges = { h: await rogue(h, { listen: true }), f: await rogue(f, { listen: true }) };
  return { h, f, edges, coins: held };
}
// A new peer hands `x` these bytes as a stem; what checking them cost the node. from: the
// address of this machine the new peer comes from (each 127.0.n.0/24 is an address group).
async function copyTo(x, wire, r = null, from = undefined) {
  const peer = r ?? await rogue(x, from ? { from } : {});
  const before = x.calls.n;
  peer.send(peerSay.relay('tx', wire, true));
  await pause(60);
  return { from: peer, cost: x.calls.n - before };
}
// The same from a peer that then goes (a node has room for so many peers at once).
async function copyOnce(x, wire, from) {
  const peers = x.peers.list().length;
  const r = await copyTo(x, wire, null, from);
  r.from.socket.destroy();
  await settled(() => x.peers.list().length === peers, 'gone again');
  return r.cost;
}

test('a stem copy of what a node holds on its stem is answered as by a node that does not hold it: every copy is checked once, whoever gives it and however often, and passed on', async () => {
  // What a node holds on its stem, and who gave it, shows in
  // no answer. The time a node spends on its peers' checks bounds the work, and nothing else does.
  const { h, f, edges, coins } = await apart(relays, 2);
  const tx = h.spend(coins[0]);
  const wire = item(h, tx);
  assert.deepEqual(h.peers.submitTx(tx), { ok: true });
  await settled(() => edges.h.asked(T.tx).length === 1, 'stemmed');
  const group = (n, host = 1) => `127.0.${n}.${host}`;
  // What a node that does not hold it does: checks it and passes it down its stem.
  const fresh = await copyTo(f, wire, null, group(1));
  assert.ok(fresh.cost > 0);
  assert.deepEqual(edges.f.asked(T.tx).map((m) => m.stem), [true]);
  // The node that holds it (it is its own) does the same work, and is not seen to hold it.
  const first = await copyTo(h, wire, null, group(1));
  assert.equal(first.cost, fresh.cost);
  assert.equal(holds(h, tx), false);
  assert.deepEqual([first.from.asked(T.tx), first.from.closed], [[], null]);
  // The same peer again, other peers of its group and peers of other groups: each copy is checked
  // once, where the send is the node's own and where a peer gave it.
  for (const [x, giver] of [[h, first.from], [f, fresh.from]]) {
    for (let n = 1; n <= 3; n++) assert.equal((await copyTo(x, wire, giver)).cost, fresh.cost, `${x.name}, the same peer again, ${n}`);
    for (const from of [group(1, 2), group(1, 3), group(2), group(3), group(3, 2)]) assert.equal(await copyOnce(x, wire, from), fresh.cost, `${x.name}, from ${from}`);
  }
  // A stem a peer gave the node, given by it again, and by another of its group.
  const second = item(h, h.spend(coins[1]));
  const giver = await copyTo(h, second, null, group(20));
  assert.equal(giver.cost, fresh.cost);
  await settled(() => edges.h.asked(T.tx).length === 2, 'passed on');
  assert.equal((await copyTo(h, second, giver.from)).cost, fresh.cost);
  for (const from of [group(20, 2), group(21), group(22), group(22, 2)]) assert.equal(await copyOnce(h, second, from), fresh.cost, `the second, from ${from}`);
  // The stem goes to none of the peers that gave it: each is kept, however many. (Each peer is a
  // group of its own here, for the way a stem goes: peer_kit.js.)
  assert.equal([...h.peers.stem.values()].at(-1).avoid.size, 5);
  // Each edge was sent each stem once: a copy does not send it the same way again.
  assert.deepEqual([edges.h.asked(T.tx).map((m) => m.stem), edges.f.asked(T.tx).map((m) => m.stem)], [[true, true], [true]]);
  assert.deepEqual([h.faults(), f.faults()], [[], []]);
});

test('a test peer that dials tells a port this machine gives no listening socket: its name is never that of a peer the node dialled', async () => {
  // A node names a peer of its own machine by the port the peer says it listens on. A test
  // peer that dials says a port out of a count; one that listens has the port the system gave
  // it. Were the count within the system's own range, the two could be one name, and the node
  // would hang up on the second as a peer it has already. (That fits the one time the case
  // below failed; that it was this is not proven.)
  const h = await peerNode(newClock(), { name: 'h' });
  const dials = await rogue(h);
  const range = '/proc/sys/net/ipv4/ip_local_port_range';
  const [low, high] = existsSync(range) ? readFileSync(range, 'utf8').trim().split(/\s+/).map(Number) : [49_152, 65_535];
  assert.ok(dials.port < low - 1_000 || dials.port > high, `${dials.port} is within reach of ${low} to ${high}`);
});

test('a stem copy of a held transaction goes the way of the peer that gave the copy, and a node that opens stems opens it', async () => {
  // Two stem edges. The node's own stems take one; what a peer gives takes the one drawn for
  // that peer. A copy from a peer whose way is the other edge goes down that edge, as it would
  // from a node that had never seen the transaction.
  let draw = 0.5;
  const clock = newClock();
  const h = await peerNode(clock, { name: 'h', random: () => draw });
  const [coin, other] = h.fund(2);
  const one = await rogue(h, { listen: true });
  const two = await rogue(h, { listen: true });
  const tx = h.spend(coin);
  assert.deepEqual(h.peers.submitTx(tx), { ok: true });
  await settled(() => one.asked(T.tx).length + two.asked(T.tx).length === 1, 'stemmed');
  const [own, far] = one.asked(T.tx).length === 1 ? [one, two] : [two, one];
  // (The other slot, and a peer whose stems are passed on: 0.2 and above.)
  draw = 0.3;
  const prober = await copyTo(h, item(h, tx));
  await settled(() => far.asked(T.tx).length === 1, 'down the other edge');
  assert.deepEqual([far.asked(T.tx)[0].stem, own.asked(T.tx).length, prober.from.asked(T.tx).length, holds(h, tx)], [true, 1, 0, false]);
  assert.ok(prober.cost > 0);

  // A node that opens what its peers give it still stems its own. A copy of its own from a peer
  // whose stems it opens is opened, as at any node that opens that peer's stems, at the cost of
  // one check: the same as for a node that does not hold it.
  const { h: holder, f, edges, coins } = await apart(opens);
  const mine = holder.spend(coins[0]);
  assert.deepEqual(holder.peers.submitTx(mine), { ok: true });
  await settled(() => edges.h.asked(T.tx).length === 1, 'stemmed');
  assert.equal(holds(holder, mine), false);
  const fresh = await copyTo(f, item(holder, mine));
  const probed = await copyTo(holder, item(holder, mine));
  assert.deepEqual([holds(f, mine), holds(holder, mine)], [true, true]);
  // Its stem is over: it is not held aside to be opened a second time.
  assert.deepEqual([holder.peers.stem.size, holder.events.filter((e) => e.type === 'open').length], [0, 1]);
  assert.ok(fresh.cost > 0);
  assert.equal(probed.cost, fresh.cost);
  // Each tells it in the open to every peer, the one that gave it included.
  await settled(() => edges.h.asked(T.tx).length === 2 && edges.f.asked(T.tx).length === 1 && fresh.from.asked(T.tx).length === 1 && probed.from.asked(T.tx).length === 1, 'told');
  assert.deepEqual([edges.h.asked(T.tx).map((m) => m.stem), edges.f.asked(T.tx).map((m) => m.stem)], [[true, false], [false]]);
  assert.deepEqual([fresh.from.asked(T.tx).map((m) => m.stem), probed.from.asked(T.tx).map((m) => m.stem)], [[false], [false]]);
  assert.deepEqual([h.faults(), holder.faults(), f.faults()], [[], [], []]);
  assert.ok(other);
});

test('an address group is an IPv4 /24 or an IPv6 /64', () => {
  const same = [['10.1.2.3', '10.1.2.200'], ['10.1.2.3', '::ffff:10.1.2.77'], ['2001:db8:1:2:3:4:5:6', '2001:db8:1:2::1'], ['2001:DB8:1:2::9', '2001:db8:1:2:ffff::'], ['fe80::1%eth0', 'fe80::2'], ['::1', '::2']];
  const apart = [['10.1.2.3', '10.1.3.3'], ['10.1.2.3', '192.0.2.3'], ['2001:db8:1:2::1', '2001:db8:1:3::1'], ['fd00:db8:1:2::1', 'fd00:db9:1:2::1'], ['::1', '127.0.0.1']];
  for (const [a, b] of same) assert.equal(peerNetGroup(a), peerNetGroup(b), `${a} ${b}`);
  for (const [a, b] of apart) assert.notEqual(peerNetGroup(a), peerNetGroup(b), `${a} ${b}`);
  assert.deepEqual([peerNetGroup('127.0.0.1'), peerNetGroup('2001:db8:1:2:3:4:5:6'), peerNetGroup('::1'), peerNetGroup('name')], ['127.0.0.0/24', '2001:db8:1:2::/64', '0:0:0:0::/64', 'name']);
});

test('the address group a stem does not go back to is an IPv4 /24 or an IPv6 /48', () => {
  const same = [['10.1.2.3', '10.1.2.200'], ['10.1.2.3', '::ffff:10.1.2.77'], ['2001:db8:1:2:3:4:5:6', '2001:db8:1:ffff::1'], ['2001:DB8:1::9', '2001:db8:1:2:ffff::'], ['fe80::1%eth0', 'fe80:0:0:7::2'], ['::1', '::2']];
  const apart = [['10.1.2.3', '10.1.3.3'], ['10.1.2.3', '192.0.2.3'], ['2001:db8:1:2::1', '2001:db8:2:2::1'], ['fd00:db8:1:2::1', 'fd00:db9:1:2::1'], ['fd00:db8:1:2::1', 'fd01:db8:1:2::1'], ['::1', '127.0.0.1']];
  for (const [a, b] of same) assert.equal(peerCopyGroup(a), peerCopyGroup(b), `${a} ${b}`);
  for (const [a, b] of apart) assert.notEqual(peerCopyGroup(a), peerCopyGroup(b), `${a} ${b}`);
  assert.deepEqual([peerCopyGroup('127.0.0.1'), peerCopyGroup('2001:db8:1:2:3:4:5:6'), peerCopyGroup('::1'), peerCopyGroup('2001:db8::'), peerCopyGroup('name')], ['127.0.0.0/24', '2001:db8:1::/48', '0:0:0::/48', '2001:db8:0::/48', 'name']);
});

test('what a node could not take is not remembered as seen: it is taken when it can be, from any peer', async () => {
  // A peer that sends a transaction to a node too early (the node has not the block its coin
  // is in) must not thereby keep it out of that node for good.
  const clock = newClock();
  const a = await peerNode(clock, { name: 'a' });
  const [coin] = a.fund(1);
  const tx = a.spend(coin);
  const wire = item(a, tx);
  const n = await peerNode(clock, { name: 'n' });
  const early = await rogue(n);
  const tried = () => n.events.filter((e) => e.type === 'open');
  early.send(peerSay.relay('tx', wire, false));
  await settled(() => tried().length === 1, 'tried in the open');
  // As a stem too (the node has no stem edge: it opens what it is given).
  early.send(peerSay.relay('tx', wire, true));
  await settled(() => tried().length === 2, 'tried as a stem');
  assert.deepEqual(tried().map((e) => e.ok), [false, false]);
  assert.deepEqual([early.closed, n.faults(), holds(n, tx), n.peers.stem.size], [null, [], false, 0]);
  // The node gets the chain. The same bytes again, in the open: taken, and told on.
  await join(n, a);
  await settled(() => same(n, a), 'synced');
  early.send(peerSay.relay('tx', wire, false));
  await settled(() => holds(n, tx) && holds(a, tx), 'taken and told on');
  assert.deepEqual(tried().map((e) => e.ok), [false, false, true]);

  // A share the node holds already, by another way than its peers: it is in the open here,
  // and is looked at once.
  const timeMs = n.node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const made = n.node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: n.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  assert.equal(n.node.submitShare(share.wire).ok, true);
  const shares = () => n.events.filter((e) => e.type === 'open' && e.kind === 'share').map((e) => [e.ok, e.reason]);
  early.send(peerSay.relay('share', share.wire, false));
  await settled(() => shares().length === 1, 'looked at');
  const other = await rogue(n);
  other.send(peerSay.relay('share', share.wire, false));
  other.send(peerSay.relay('share', share.wire, true));
  await pause(100);
  assert.deepEqual(shares(), [[false, 'share_known']]);
  assert.deepEqual([early.closed, other.closed, n.faults(), a.faults()], [null, null, [], []]);

  // A wallet's transaction that its node held on the stem and could not open when its wait
  // was over (the mempool was full of a richer one): the wallet hands it over again later,
  // and it is taken as new.
  const m = await peerNode(clock, { name: 'm' });
  const [poor, rich] = m.fund(2).map((c, i) => m.spend(c, i === 0 ? 100n : 1000n));
  assert.deepEqual(m.node.submitTx(rich), { ok: true });
  const room = m.node.mempool.entries[0].bytes + 10;
  const w = await peerNode(clock, { name: 'w', node: { mempoolBytes: room }, limits: { embargoMeanMs: 50, embargoMaxMs: 100 } });
  await join(m, w);
  await settled(() => same(w, m), 'synced');
  assert.deepEqual(w.peers.submitTx(poor), { ok: true });
  assert.deepEqual(w.node.submitTx(rich), { ok: true });
  const opened = () => w.events.filter((e) => e.type === 'open').map((e) => [e.ok, e.reason]);
  await settled(() => opened().length === 1, 'its wait is over');
  assert.deepEqual([opened(), w.peers.stem.size, holds(w, poor)], [[[false, 'mempool_full']], 0, false]);
  w.miner.mineHeld({ pool: true, limit: w.node.ledger.blockBytesLimit() });
  assert.equal(w.node.mempool.entries.length, 0);
  assert.deepEqual(w.peers.submitTx(poor), { ok: true });
  await settled(() => holds(w, poor), 'taken');
  assert.deepEqual([w.faults(), m.faults()], [[], []]);
});

test('the open copy of a transaction a node holds on its stem costs it the check it costs a node that never saw it (C-893, C-894 item 1)', async () => {
  // A node keeps no verdict of what it checked for its stem: the transaction in the
  // open, from a peer, is verified by a node that holds it on its stem as by one that never
  // saw it, so that the time it takes says nothing of what the node holds.
  const { h, f, edges, coins } = await apart(relays, 1);
  const tx = h.spend(coins[0]);
  const wire = item(h, tx);
  assert.deepEqual(h.peers.submitTx(tx), { ok: true });
  await settled(() => edges.h.asked(T.tx).length === 1, 'stemmed');
  assert.deepEqual([h.peers.stem.size, holds(h, tx)], [1, false]);
  const open = async (x, from) => {
    const before = x.calls.n;
    (await rogue(x, { from })).send(peerSay.relay('tx', wire, false));
    await settled(() => holds(x, tx), 'in the mempool');
    return x.calls.n - before;
  };
  const fresh = await open(f, '127.0.1.1');
  assert.ok(fresh > 0);
  assert.deepEqual([await open(h, '127.0.1.1'), h.peers.stem.size, h.faults(), f.faults()], [fresh, 0, [], []]);
  // In the open at both now: a copy costs neither a check.
  assert.deepEqual([await open(h, '127.0.2.1'), await open(f, '127.0.2.1')], [0, 0]);
});

// ---- a transaction the node holds no more (Owner directive: "bytes handed in again that the
// node no longer holds are checked and taken again if they still pass, or refused with the true
// reason") --------------------------------------------------------------------------------------

// A node whose own stems are opened at once, and `coins` of its wallet.
async function openingNode(coins, more = {}) {
  const { limits = {}, ...rest } = more;
  const x = await peerNode(newClock(), { name: 'x', limits: { embargoMeanMs: 0, ...limits }, ...rest });
  return { x, coins: x.fund(coins) };
}
// Hand a transaction in as a wallet does, and wait until it is in the open.
async function intoOpen(x, tx) {
  assert.deepEqual(x.peers.submitTx(tx), { ok: true });
  await settled(() => holds(x, tx), 'in the open');
}
const opensOf = (x) => x.events.filter((e) => e.type === 'open').map((e) => [e.ok, e.reason]);
const KNOWN = { ok: false, reason: 'known' };
// Leave the mempool the room of the one transaction it holds, and no more.
function roomForOne(x) {
  assert.equal(x.node.mempool.entries.length, 1);
  x.node.mempool.maxBytes = x.node.mempool.entries[0].bytes + 10;
}
// A send with what a replacement of it is built from, and that replacement.
function sendOf(x, coin, fee = 100n) {
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
  return { inputs: [coin], outputs, fee, replaced: 0, ...honestQTx({ ledger: x.node.ledger, inputs: [coin], outputs, fee }) };
}
const bump = (x, sent, replaced = sent.replaced) => ({ inputs: sent.inputs, ...honestQReplace({ ledger: x.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced, raise: REPLACE_MIN_RAISE_RHO }) });

test('a transaction put out of the mempool to make room is not known any more: handed in again it is read again, and taken when there is room; what the node holds is known', async () => {
  const { x, coins } = await openingNode(2);
  const [poor, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  await intoOpen(x, poor);
  assert.deepEqual(x.peers.submitTx(poor), KNOWN, 'held in the mempool');
  roomForOne(x);
  await intoOpen(x, rich);
  assert.deepEqual([holds(x, poor), x.node.mempool.entries.length], [false, 1]);
  // Handed in again while there is no room: it goes on the stem as any send does (the mempool's
  // room is looked at when a stem is opened), and the opening finds the true reason. Each time
  // it is read again, and no proof is checked again: the node keeps the verdict it made when it
  // took the transaction in the open.
  const checks = x.calls.n;
  for (let n = 1; n <= 5; n++) {
    x.events.length = 0;
    assert.deepEqual(x.peers.submitTx(poor), { ok: true }, `time ${n}`);
    await settled(() => opensOf(x).length === 1, 'opened');
    assert.deepEqual([opensOf(x), holds(x, poor), x.peers.stem.size], [[[false, 'mempool_full']], false, 0]);
  }
  assert.equal(x.calls.n - checks, 0, 'no proof checked again');
  // Held on the stem it is known, as what is in the mempool is.
  x.peers.limits.embargoMeanMs = 600_000;
  assert.deepEqual(x.peers.submitTx(rich), KNOWN);
  assert.deepEqual(x.peers.submitTx(poor), { ok: true });
  assert.deepEqual([x.peers.stem.size, x.peers.submitTx(poor)], [1, KNOWN]);

  // With room again, the same bytes are taken again.
  const { x: y, coins: [first, second] } = await openingNode(2);
  const [low, high] = [y.spend(first, 100n), y.spend(second, 1000n)];
  await intoOpen(y, low);
  roomForOne(y);
  await intoOpen(y, high);
  assert.equal(holds(y, low), false);
  y.mineHeld();
  assert.equal(y.node.mempool.entries.length, 0);
  await intoOpen(y, low);
  assert.deepEqual(y.peers.submitTx(low), KNOWN);
  assert.deepEqual([x.faults(), y.faults()], [[], []]);
});

// (It would show where #out returns where the transaction names its kind.)
test('a batch, a claim and a lock put out of the mempool to make room are not known any more, as a plain send is not: each handed in again is read again, and taken when there is room', async () => {
  const spendOf = (x, coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_100n }] });
  // Credits of this node's miner that a claim can name now.
  const credits = (x, count) => {
    while (x.miner.credits.length < count) x.miner.mine({ pool: true });
    x.miner.settle();
    return x.miner.credits.splice(0, count);
  };
  const make = {
    batch: (x, coins) => honestQBatch({ ledger: x.node.ledger, spends: coins.map((c) => spendOf(x, c)) }).batch,
    claim: (x) => honestQClaim({ ledger: x.node.ledger, shares: credits(x, 1), addr: x.keys.address(0).addr, fee: 1n }).tx,
    lock: (x) => {
      // (One coin of eight shares is large enough for a Reserve lock.)
      const { d, addr } = x.keys.address(0);
      const claim = honestQClaim({ ledger: x.node.ledger, shares: credits(x, 8), addr, fee: 1n });
      assert.deepEqual(x.node.submitTx(claim.tx), { ok: true });
      const mined = x.miner.mineIn([claim.tx], { pool: true, limit: x.node.ledger.blockBytesLimit() });
      x.miner.settle();
      const coin = { keys: x.keys, note: { ...claim.note, d }, index: x.miner.placed(mined, claim.tx).positions[0] };
      return honestQLockTx({ ledger: x.node.ledger, inputs: [coin], locks: 1, unit: 0, owner: x.keys.address(5).addr, changeAddr: x.keys.address(6).addr, fee: 100n }).tx;
    },
  };
  for (const [kind, build] of Object.entries(make)) {
    const { x, coins } = await openingNode(3);
    const tx = build(x, coins.slice(0, 2));
    assert.equal(tx.kind, kind);
    const rich = x.spend(coins[2], 1000n);
    await intoOpen(x, tx);
    assert.deepEqual(x.peers.submitTx(tx), KNOWN, `${kind}: held in the mempool`);
    roomForOne(x);
    await intoOpen(x, rich);
    assert.deepEqual([holds(x, tx), x.node.mempool.entries.length], [false, 1], kind);
    // No room: it goes on the stem again, and its opening finds the true reason.
    const checks = x.calls.n;
    x.events.length = 0;
    assert.deepEqual(x.peers.submitTx(tx), { ok: true }, `${kind}: handed in again`);
    assert.equal(x.peers.stem.size, 1, kind);
    await settled(() => opensOf(x).length === 1, `${kind} opened`);
    assert.deepEqual([opensOf(x), holds(x, tx), x.peers.stem.size, x.calls.n - checks], [[[false, 'mempool_full']], false, 0, 0], kind);
    // Room again: it is taken again, and known again.
    x.node.mempool.maxBytes *= 2;
    await intoOpen(x, tx);
    assert.deepEqual([x.peers.submitTx(tx), x.node.mempool.entries.length, x.faults()], [KNOWN, 2, []], kind);
  }
});

test('a transaction replaced in the mempool, handed in again, is refused by the rule of replacements', async () => {
  const { x, coins } = await openingNode(1);
  const sent = sendOf(x, coins[0]);
  await intoOpen(x, sent.tx);
  const next = bump(x, sent);
  await intoOpen(x, next.tx);
  assert.equal(holds(x, sent.tx), false);
  assert.deepEqual(x.peers.submitTx(sent.tx), { ok: false, reason: 'replace_levy' });
  assert.deepEqual(x.peers.submitTx(next.tx), KNOWN);
  assert.deepEqual([x.node.mempool.entries.length, holds(x, next.tx), x.peers.stem.size], [1, true, 0]);
});

test('a mined transaction handed in again is refused for the spend the chain holds; a peer that tells it late is at no fault, and it is not taken', async () => {
  const { x, coins } = await openingNode(1);
  const tx = x.spend(coins[0]);
  await intoOpen(x, tx);
  x.mineHeld();
  assert.equal(x.node.mempool.entries.length, 0);
  assert.deepEqual(x.peers.submitTx(tx), { ok: false, reason: 'double_spend' });
  const late = await rogue(x);
  const checks = x.calls.n;
  x.events.length = 0;
  late.send(peerSay.relay('tx', item(x, tx), false));
  await settled(() => opensOf(x).length === 1, 'read');
  assert.deepEqual([opensOf(x), x.calls.n - checks], [[[false, 'double_spend']], 0]);
  await pause(50);
  assert.deepEqual([late.closed, x.faults(), x.node.mempool.entries.length, x.peers.stem.size], [null, [], 0, 0]);
});

// A node that mined `rich` in blocks another branch then leaves behind, while it holds `poor`
// (when `keep`) in a mempool with room for one of them.
async function reorged(keep) {
  const clock = newClock();
  const x = await peerNode(clock, { name: 'x', limits: { embargoMeanMs: 0 } });
  const y = await peerNode(clock, { name: 'y' });
  await join(y, x);
  const coins = x.fund(2);
  await settled(() => same(x, y), 'one chain');
  await part(x, y);
  // (Both are built here, below the fork: their anchors are on both branches.)
  const [poor, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  const fork = x.node.height;
  await intoOpen(x, rich);
  roomForOne(x);
  x.mineHeld();
  assert.equal(x.node.mempool.entries.length, 0);
  if (keep) await intoOpen(x, poor);
  const blocks = x.node.height - fork;
  for (let n = 0; n <= blocks; n++) assert.equal(x.peers.acceptBlock(y.mine().block).ok, true);
  assert.ok(x.node.tip.id.equals(y.node.tip.id), 'over on the other branch');
  assert.deepEqual([x.node.mempool.entries.length, holds(x, rich)], [1, true], 'the mined one came back');
  return { x, poor, rich, coins };
}

test('a transaction that a reorg left out of the mempool, for the room of one that came back, is not known any more', async () => {
  const { x, poor } = await reorged(true);
  assert.equal(holds(x, poor), false);
  x.events.length = 0;
  assert.deepEqual(x.peers.submitTx(poor), { ok: true });
  await settled(() => opensOf(x).length === 1, 'opened');
  assert.deepEqual([opensOf(x), holds(x, poor)], [[[false, 'mempool_full']], false]);
  x.node.mempool.maxBytes *= 2;
  await intoOpen(x, poor);
  assert.equal(x.node.mempool.entries.length, 2);
});

test('a mined transaction that a reorg gives back to the mempool is held, and so is known when it is handed in again', async () => {
  const { x, rich, coins } = await reorged(false);
  const checks = x.calls.n;
  for (let n = 1; n <= 5; n++) assert.deepEqual(x.peers.submitTx(rich), KNOWN, `time ${n}`);
  assert.deepEqual([holds(x, rich), x.calls.n - checks, x.peers.stem.size], [true, 0, 0]);
  // It is seen again as what is in the open is: a peer's open copy of it is not read.
  const peer = await rogue(x);
  x.events.length = 0;
  peer.send(peerSay.relay('tx', item(x, rich), false));
  await pause(80);
  assert.deepEqual([opensOf(x), x.calls.n - checks, peer.closed], [[], 0, null]);
  const [id] = x.peers.opened.values();
  assert.deepEqual([x.peers.opened.size, x.peers.seen.get(id)], [1, 'open']);
  // And seen no more when the mempool lets it go: a richer one puts it out.
  await intoOpen(x, x.spend(coins[0], 2_000n));
  assert.deepEqual([holds(x, rich), x.peers.seen.has(id)], [false, false]);
  x.events.length = 0;
  assert.deepEqual(x.peers.submitTx(rich), { ok: true });
  await settled(() => opensOf(x).length === 1, 'opened');
  assert.deepEqual([opensOf(x), holds(x, rich), x.faults()], [[[false, 'mempool_full']], false, []]);
});

test('the same bytes handed in again and again while the node holds them are known: in its mempool at no proof check, on its stem at one each time', async () => {
  const { x, coins } = await openingNode(2);
  const [open, stem] = coins.map((c) => x.spend(c));
  await intoOpen(x, open);
  let checks = x.calls.n;
  for (let n = 1; n <= 5; n++) assert.deepEqual(x.peers.submitTx(open), KNOWN, `in the mempool, time ${n}`);
  assert.deepEqual([x.calls.n - checks, x.node.mempool.entries.length, x.peers.stem.size], [0, 1, 0]);
  x.peers.limits.embargoMeanMs = 600_000;
  assert.deepEqual(x.peers.submitTx(stem), { ok: true });
  checks = x.calls.n;
  for (let n = 1; n <= 5; n++) assert.deepEqual(x.peers.submitTx(stem), KNOWN, `on the stem, time ${n}`);
  // (As at a node that does not hold them.)
  assert.deepEqual([x.calls.n - checks, x.node.mempool.entries.length, x.peers.stem.size], [5, 1, 1]);
});

// (The list of what was seen is bounded; what the stem holds is known without it.)
test('a send of the node\'s own that its stem holds is known when it is handed in again, though the list of what was seen has let it go: one proof check each time, and it opens at the end of its embargo', async () => {
  const time = peerTime();
  // (The wait is as good as sure to be the longest there is: a second.)
  const x = await peerNode(newClock(), { name: 'x', time, limits: { seenMax: 2, embargoMeanMs: 1e15, embargoMaxMs: 1000 } });
  const [tx, ...others] = x.fund(3).map((c) => x.spend(c));
  assert.deepEqual(x.peers.submitTx(tx), { ok: true });
  const [[id, held]] = x.peers.stem;
  const { timer } = held;
  assert.equal(x.peers.seen.has(id), true);
  // Two other transactions, taken in the open from a peer.
  const peer = await rogue(x, { from: '127.0.70.1' });
  for (const other of others) assert.deepEqual(await openCopy(peer, other, x), [1, [[true, undefined]], []]);
  assert.deepEqual([x.peers.seen.has(id), x.peers.stem.has(id)], [false, true], 'pushed out, and held still');
  time.to(time.ms + 500);
  x.events.length = 0;
  const checks = x.calls.n;
  for (let n = 1; n <= 3; n++) assert.deepEqual(x.peers.submitTx(tx), KNOWN, `time ${n}`);
  assert.equal(x.calls.n, checks + 3);
  assert.equal(x.peers.stem.get(id), held);
  assert.equal(held.timer, timer, 'its embargo as it was');
  time.to(time.ms + 499);
  assert.deepEqual([x.peers.stem.size, opensOf(x)], [1, []]);
  time.to(time.ms + 1);
  assert.deepEqual([x.peers.stem.size, opensOf(x), holds(x, tx)], [0, [[true, undefined]], true]);
});

test('a send a peer gave the node, held on its stem, is known when the wallet hands it in, though the list of what was seen has let it go: one proof check each time', async () => {
  const x = await peerNode(newClock(), { name: 'x', random: relays, limits: { seenMax: 2 } });
  const [tx, ...others] = x.fund(3).map((c) => x.spend(c));
  await rogue(x, { listen: true });
  assert.equal((await copyTo(x, item(x, tx), null, '127.0.71.1')).cost, 1);
  const [[id, held]] = x.peers.stem;
  assert.deepEqual([held.own, x.peers.seen.has(id), x.peers.submitTx(tx)], [false, true, KNOWN]);
  const peer = await rogue(x, { from: '127.0.70.1' });
  for (const other of others) assert.deepEqual(await openCopy(peer, other, x), [1, [[true, undefined]], []]);
  assert.deepEqual([x.peers.seen.has(id), x.peers.stem.has(id)], [false, true]);
  const checks = x.calls.n;
  for (let n = 1; n <= 3; n++) assert.deepEqual(x.peers.submitTx(tx), KNOWN, `time ${n}`);
  assert.deepEqual([x.calls.n - checks, x.peers.stem.size, x.peers.stem.get(id) === held, x.faults()], [3, 1, true, []]);
});

// (Privacy: the answer to a peer's copy says nothing of what this node holds.)
test('every stem copy a peer gives of a send the node holds on its stem is checked once, whether the list of what was seen has let the send go or not', async () => {
  const x = await peerNode(newClock(), { name: 'x', random: relays, limits: { seenMax: 2 } });
  const [tx, ...others] = x.fund(3).map((c) => x.spend(c));
  const edge = await rogue(x, { listen: true });
  assert.deepEqual(x.peers.submitTx(tx), { ok: true });
  const [id] = x.peers.stem.keys();
  const wire = item(x, tx);
  const stems = () => edge.asked(T.tx).filter((m) => m.stem).length;
  await settled(() => stems() === 1, 'stemmed');
  const before = await copyTo(x, wire, null, '127.0.71.1');
  assert.equal(before.cost, 1);
  const peer = await rogue(x, { from: '127.0.70.1' });
  for (const other of others) assert.deepEqual(await openCopy(peer, other, x), [1, [[true, undefined]], []]);
  assert.deepEqual([x.peers.seen.has(id), x.peers.stem.has(id)], [false, true]);
  const after = await copyTo(x, wire, null, '127.0.72.1');
  assert.equal(after.cost, before.cost, 'the check it cost before');
  assert.equal((await copyTo(x, wire, after.from)).cost, before.cost, 'and again, from the same peer');
  assert.deepEqual([x.peers.stem.has(id), holds(x, tx), stems()], [true, false, 1]);
  assert.deepEqual([before.from.closed, after.from.closed, x.faults()], [null, null, []]);
});

test('attack: a held transaction with another proof is not the one the node holds: it is refused as a conflict, and the held one is known no more once it is put out', async () => {
  // The digest that names a transaction leaves its proof out: two of one digest are not the
  // same bytes, and the proof of the second was never checked here.
  const { x, coins } = await openingNode(2);
  const [poor, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  await intoOpen(x, poor);
  const seen = x.peers.seen.size;
  const other = attackQTx(poor, 'proof', () => rich.proof);
  assert.deepEqual(x.peers.submitTx(other), { ok: false, reason: 'mempool_conflict' });
  assert.deepEqual([x.peers.seen.size, x.peers.submitTx(poor)], [seen, KNOWN]);
  roomForOne(x);
  await intoOpen(x, rich);
  assert.equal(holds(x, poor), false);
  x.events.length = 0;
  assert.deepEqual(x.peers.submitTx(poor), { ok: true });
  await settled(() => opensOf(x).length === 1, 'opened');
  assert.deepEqual(opensOf(x), [[false, 'mempool_full']]);
});

test('a transaction put out of the mempool and taken again is told again to the peers that were told it before', async () => {
  const { x, coins } = await openingNode(2);
  const [poor, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  // (It dialled the node: no stem goes to it, only what is told in the open.)
  const peer = await rogue(x);
  const told = (tx) => peer.frames.filter((f) => f.equals(peerFrame(peerSay.relay('tx', item(x, tx), false)))).length;
  await intoOpen(x, poor);
  await settled(() => told(poor) === 1, 'told once');
  roomForOne(x);
  await intoOpen(x, rich);
  await settled(() => told(rich) === 1, 'the richer one told');
  assert.equal(holds(x, poor), false);
  x.node.mempool.maxBytes *= 2;
  await intoOpen(x, poor);
  await settled(() => told(poor) === 2, 'told again', 5_000);
  // What was held all along is not told again.
  await pause(50);
  assert.deepEqual([told(poor), told(rich), peer.asked(T.tx).length, peer.closed, x.faults()], [2, 1, 3, null, []]);
});

test('a peer\'s open copy of a transaction the mempool put out for room is read again, and taken when there is room', async () => {
  const time = peerTime();
  const { x, coins } = await openingNode(2, { time });
  const [poor, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  const peer = await rogue(x);
  const wire = item(x, poor);
  await intoOpen(x, poor);
  // While it is held, a copy is not read.
  x.events.length = 0;
  peer.send(peerSay.relay('tx', wire, false));
  await pause(80);
  assert.deepEqual(opensOf(x), []);
  roomForOne(x);
  await intoOpen(x, rich);
  x.events.length = 0;
  peer.send(peerSay.relay('tx', wire, false));
  await settled(() => opensOf(x).length === 1, 'read again');
  assert.deepEqual([opensOf(x), holds(x, poor)], [[[false, 'mempool_full']], false]);
  x.node.mempool.maxBytes *= 2;
  // (Refused for room, it is not read again for a while: below.)
  time.to(time.ms + PEER.stemRejectMs);
  peer.send(peerSay.relay('tx', wire, false));
  await settled(() => opensOf(x).length === 2, 'read once more');
  assert.deepEqual([opensOf(x)[1], holds(x, poor), holds(x, rich)], [[true, undefined], true, true]);
  assert.deepEqual([peer.closed, x.faults()], [null, []]);
});

// (Copies of one transaction there is no room for are answered by one proof check.) A node whose mempool is full of a richer send, on a clock the test moves;
// `copy` has a peer send an open copy and waits until it is read or passed over: [runs of the
// verifier, what was opened, faults].
// (`to`: the node the peer is a peer of.)
async function openCopy(peer, tx, to) {
  const checks = to.calls.n;
  to.events.length = 0;
  peer.send(peerSay.relay('tx', item(to, tx), false));
  await readAll([peer]);
  return [to.calls.n - checks, opensOf(to), to.faults()];
}
async function fullNode(poors, limits = {}) {
  const time = peerTime();
  const { x, coins } = await openingNode(poors + 1, { time, limits });
  const rich = x.spend(coins[0], 1000n);
  const poor = coins.slice(1).map((c) => x.spend(c, 100n));
  await intoOpen(x, poor[0]);
  roomForOne(x);
  await intoOpen(x, rich);
  assert.deepEqual([holds(x, poor[0]), holds(x, rich)], [false, true]);
  const copy = (peer, tx, to = x) => openCopy(peer, tx, to);
  return { x, time, poor, rich, copy };
}
const READ_FULL = [1, [[false, 'mempool_full']], []];
const PASSED_OVER = [0, [], []];
// The node's own record of a rogue, and how often the node told that rogue of a transaction.
const peerOf = (x, r) => [...x.peers.peers].find((p) => p.key?.endsWith(`:${r.port}`));
const toldOf = (x, r, tx) => r.frames.filter((f) => f.equals(peerFrame(peerSay.relay('tx', item(x, tx), false)))).length;

test('a transaction a peer sent in the open that the mempool had no room for is not read again for a while from the same place, held on the stem here or not; the wallet\'s own hand-in is', async () => {
  assert.equal(PEER.stemRejectMs, 30_000);
  const { x, time, poor: [tx], rich, copy } = await fullNode(1);
  const peers = [];
  for (const n of [61, 62, 63]) peers.push(await rogue(x, { from: `127.0.${n}.1` }));
  assert.deepEqual(await copy(peers[0], tx), READ_FULL, 'the first copy is read');
  const noted = time.ms;
  for (const peer of [peers[1], peers[2], peers[0]]) assert.deepEqual(await copy(peer, tx), PASSED_OVER);

  // The wallet hands it in: answered as ever, on the stem, and its opening finds the reason.
  const checks = x.calls.n;
  x.events.length = 0;
  assert.deepEqual(x.peers.submitTx(tx), { ok: true });
  assert.equal(x.peers.stem.size, 1);
  await settled(() => opensOf(x).length === 1, 'opened');
  assert.deepEqual([opensOf(x), x.peers.stem.size, x.calls.n - checks], [[[false, 'mempool_full']], 0, 0]);
  assert.deepEqual(await copy(peers[1], tx), PASSED_OVER);

  // Another node on the same chain, as full, that was told the same and never holds it on its
  // stem.
  const y = await peerNode(x.clock, { name: 'y', time, limits: { askHeld: 0 } });
  await join(y, x);
  await settled(() => same(y, x), 'one chain');
  await part(y, x);
  assert.deepEqual(y.node.submitTx(rich), { ok: true });
  roomForOne(y);
  const far = await rogue(y, { from: '127.0.61.2' });
  assert.deepEqual(await copy(far, tx, y), READ_FULL);

  // Held on the stem here, a peer's open copy is passed over as at the node that does not hold
  // it (so the time it takes says nothing of which node that is), and the
  // stem is not over for it: it is opened when its embargo ends. (The wait is as good as sure
  // to be the longest there is: a second.)
  Object.assign(x.peers.limits, { embargoMeanMs: 1e15, embargoMaxMs: 1000 });
  assert.deepEqual(x.peers.submitTx(tx), { ok: true });
  assert.deepEqual([x.peers.stem.size, y.peers.stem.size], [1, 0]);
  assert.deepEqual([await copy(peers[2], tx), await copy(far, tx, y)], [PASSED_OVER, PASSED_OVER], 'holder and non-holder');
  time.to(time.ms + 999);
  assert.deepEqual([x.peers.stem.size, [...x.peers.stem.values()][0]?.value === tx, opensOf(x)], [1, true, []], 'held still');
  time.to(time.ms + 1);
  assert.deepEqual([x.peers.stem.size, opensOf(x)], [0, [[false, 'mempool_full']]], 'opened when its embargo ends');
  assert.deepEqual(await copy(peers[0], tx), PASSED_OVER);

  // Until the while is over, and no longer.
  time.to(noted + PEER.stemRejectMs - 1);
  assert.deepEqual(await copy(peers[1], tx), PASSED_OVER, 'a moment before');
  time.to(time.ms + 1);
  assert.deepEqual(await copy(peers[1], tx), READ_FULL, 'when it is over');
  assert.deepEqual(await copy(peers[2], tx), PASSED_OVER);
  assert.deepEqual(peers.map((peer) => peer.closed), [null, null, null]);
});

test('that the mempool had no room for a transaction is told to its giver\'s address group alone: one from another place finds it as at a node that never had it', async () => {
  const { x, poor: [tx], copy } = await fullNode(1);
  const from = async (address) => {
    const r = await rogue(x);
    [...x.peers.peers].find((p) => p.key === r.key).host = address;
    return r;
  };
  assert.deepEqual(await copy(await from('203.0.113.5'), tx), READ_FULL);
  assert.deepEqual(await copy(await from('203.0.113.77'), tx), PASSED_OVER, 'the same place');
  for (const place of ['198.51.100.9', `${'a'.repeat(56)}.onion`, '127.0.0.1']) {
    assert.deepEqual(await copy(await from(place), tx), READ_FULL, place);
    assert.deepEqual(await copy(await from(place), tx), PASSED_OVER, `${place}, again`);
  }
});

test('a transaction a peer sent in the open that the mempool had no room for is read again when the tip has moved, and taken when the block made room', async () => {
  // (The peer layer's clock stands still: only the tip moves.)
  const { x, poor: [tx], copy } = await fullNode(1);
  const [one, two] = [await rogue(x, { from: '127.0.64.1' }), await rogue(x, { from: '127.0.65.1' })];
  assert.deepEqual(await copy(one, tx), READ_FULL);
  assert.deepEqual(await copy(two, tx), PASSED_OVER);
  // A block that names the richer one, which waits still: read again, and full still.
  x.mine();
  assert.equal(x.node.mempool.entries.length, 1);
  assert.deepEqual(await copy(two, tx), READ_FULL, 'after a block');
  assert.deepEqual(await copy(one, tx), PASSED_OVER);
  // The block that holds it: there is room.
  x.mineHeld();
  assert.equal(x.node.mempool.entries.length, 0);
  assert.deepEqual(await copy(one, tx), [1, [[true, undefined]], []]);
  assert.deepEqual([holds(x, tx), one.closed, two.closed], [true, null, null]);
});

test('no more transactions the mempool had no room for are remembered than refused stems are: the oldest is read again', async () => {
  const { x, poor, copy } = await fullNode(3, { stemRejectMax: 2 });
  const peer = await rogue(x);
  for (const tx of poor) assert.deepEqual(await copy(peer, tx), READ_FULL);
  assert.deepEqual(await copy(peer, poor[2]), PASSED_OVER);
  assert.deepEqual(await copy(peer, poor[1]), PASSED_OVER);
  assert.equal(x.peers.full.size, 2);
  assert.deepEqual(await copy(peer, poor[0]), READ_FULL, 'the oldest went');
  assert.equal(x.peers.full.size, 2);
  assert.equal(peer.closed, null);
  // (It would show where close() leaves them.)
  await x.peers.close();
  assert.equal(x.peers.full.size, 0, 'none once the peer layer is closed');
});

// (Room comes without a block too, when something leaves the mempool.)
test('a transaction a peer sent in the open that the mempool had no room for is read again, and taken and told, once a richer one put out more than it needed: no block, and no time passed', async () => {
  const time = peerTime();
  const { x, coins } = await openingNode(4, { time });
  const tx = x.spend(coins[0], 100n);
  const rich = x.spend(coins[1], 1000n);
  const spends = coins.slice(2).map((coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_100n }] }));
  const { batch } = honestQBatch({ ledger: x.node.ledger, spends });
  await intoOpen(x, batch);
  // A batch is larger than a send. Beside the batch there is room for all but a byte of either
  // send; beside the richer send alone, for the whole of the other.
  const sizes = [tx, rich].map((t) => x.node.mempool.checkOffered(t).bytes);
  const [held] = x.node.mempool.entries;
  assert.ok(held.bytes > Math.max(...sizes));
  x.node.mempool.maxBytes = held.bytes + Math.min(...sizes) - 1;
  const [one, two, three] = [await rogue(x, { from: '127.0.66.1' }), await rogue(x, { from: '127.0.67.1' }), await rogue(x, { from: '127.0.68.1' })];
  assert.deepEqual(await openCopy(one, tx, x), READ_FULL);
  // Nothing has left the mempool: passed over.
  assert.deepEqual(await openCopy(two, tx, x), PASSED_OVER);
  assert.equal(holds(x, batch), true);
  const [tip, at] = [x.node.tip.id, time.ms];
  await intoOpen(x, rich);
  assert.deepEqual([holds(x, batch), holds(x, tx), x.node.mempool.entries.length], [false, false, 1]);
  assert.deepEqual(await openCopy(two, tx, x), [1, [[true, undefined]], []], 'read again, and taken');
  assert.deepEqual([holds(x, tx), holds(x, rich)], [true, true]);
  await settled(() => toldOf(x, three, tx) === 1, 'told');
  await readAll([one, two, three]);
  assert.deepEqual([one, two, three].map((r) => toldOf(x, r, tx)), [0, 0, 1], 'not to the peers that sent it');
  assert.deepEqual([x.node.tip.id.equals(tip), time.ms, one.closed, two.closed, three.closed], [true, at, null, null, null]);
});

test('a transaction a peer sent in the open that the mempool had no room for is read again once a held one was replaced: no block, and no time passed; while nothing leaves, it is passed over', async () => {
  const time = peerTime();
  const { x, coins } = await openingNode(2, { time });
  const sent = sendOf(x, coins[0], 1000n);
  const tx = x.spend(coins[1], 100n);
  await intoOpen(x, sent.tx);
  // (Room for the replacement, whose levy is another number, and for no second send.)
  x.node.mempool.maxBytes = x.node.mempool.entries[0].bytes + 1000;
  const [one, two] = [await rogue(x, { from: '127.0.69.1' }), await rogue(x, { from: '127.0.70.1' })];
  assert.deepEqual(await openCopy(one, tx, x), READ_FULL);
  assert.deepEqual(await openCopy(two, tx, x), PASSED_OVER);
  const [tip, at] = [x.node.tip.id, time.ms];
  const next = bump(x, sent);
  await intoOpen(x, next.tx);
  assert.deepEqual([holds(x, sent.tx), x.node.mempool.entries.length], [false, 1]);
  // Full still: read once, and noted anew.
  assert.deepEqual(await openCopy(two, tx, x), READ_FULL, 'after the replacement');
  assert.deepEqual(await openCopy(one, tx, x), PASSED_OVER);
  // Replaced once more, with room beside it by now: taken.
  x.node.mempool.maxBytes *= 2;
  assert.deepEqual(await openCopy(one, tx, x), PASSED_OVER, 'nothing has left');
  await intoOpen(x, bump(x, next).tx);
  assert.deepEqual(await openCopy(one, tx, x), [1, [[true, undefined]], []]);
  assert.deepEqual([holds(x, tx), x.node.mempool.entries.length], [true, 2]);
  assert.deepEqual([x.node.tip.id.equals(tip), time.ms, one.closed, two.closed], [true, at, null, null]);
});

// (It would show where #out counts only what came through the peer layer.)
test('a transaction a peer sent in the open that the mempool had no room for is read again once one that never came through the peer layer has left the mempool', async () => {
  const { x, coins } = await openingNode(3, { time: peerTime() });
  const [tx, held, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 500n), x.spend(coins[2], 1000n)];
  // Straight into the node's mempool: the peer layer has no record of it.
  assert.deepEqual(x.node.submitTx(held), { ok: true });
  roomForOne(x);
  const digest = itemDigest(held, x.node.ledger.book).toString('hex');
  const [one, two] = [await rogue(x, { from: '127.0.79.1' }), await rogue(x, { from: '127.0.80.1' })];
  assert.deepEqual(await openCopy(one, tx, x), READ_FULL);
  assert.deepEqual(await openCopy(two, tx, x), PASSED_OVER, 'nothing has left');
  const tip = x.node.tip.id;
  assert.deepEqual([holds(x, held), x.peers.opened.has(digest), x.peers.opened.size], [true, false, 0]);
  await intoOpen(x, rich);
  assert.deepEqual([holds(x, held), x.node.mempool.entries.length], [false, 1]);
  // Room for both by now: read again, and taken.
  x.node.mempool.maxBytes *= 2;
  assert.deepEqual(await openCopy(two, tx, x), [1, [[true, undefined]], []], 'read again, and taken');
  assert.deepEqual([holds(x, tx), holds(x, rich), x.node.tip.id.equals(tip), one.closed, two.closed], [true, true, true, null, null]);
});

test('a transaction a peer sent in the open that the mempool had no room for is passed over still when a send and then a replacement of it are held on the stem: nothing has left the mempool', async () => {
  const { x, coins } = await openingNode(3, { time: peerTime() });
  const [tx, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  await intoOpen(x, rich);
  roomForOne(x);
  const [one, two] = [await rogue(x, { from: '127.0.81.1' }), await rogue(x, { from: '127.0.82.1' })];
  assert.deepEqual(await openCopy(one, tx, x), READ_FULL);
  // (The clock stands still: what is held on the stem stays there.)
  Object.assign(x.peers.limits, { embargoMeanMs: 1e15, embargoMaxMs: 1000 });
  const onStem = () => [...x.peers.stem.values()].map((s) => s.value);
  const sent = sendOf(x, coins[2]);
  assert.deepEqual(x.peers.submitTx(sent.tx), { ok: true });
  assert.deepEqual(onStem(), [sent.tx]);
  assert.deepEqual(await openCopy(two, tx, x), PASSED_OVER, 'a send on the stem');
  const next = bump(x, sent);
  assert.deepEqual(x.peers.submitTx(next.tx), { ok: true });
  assert.deepEqual(onStem(), [sent.tx, next.tx]);
  assert.deepEqual(await openCopy(two, tx, x), PASSED_OVER, 'both on the stem');
  assert.deepEqual([onStem(), holds(x, rich), x.node.mempool.entries.length, one.closed, two.closed], [[sent.tx, next.tx], true, 1, null, null]);
});

// (It would show where #openRead passes over only what was not asked for.)
test('a copy the node asked for, of a transaction the mempool had no room for a moment ago, is passed over as any other: no check, no fault, and the asking ends', async () => {
  const { x, poor: [tx], copy } = await fullNode(1);
  const one = await rogue(x, { from: '127.0.71.1' });
  assert.deepEqual(await copy(one, tx), READ_FULL);
  // A peer the node dials, level with it: asked for what it holds in the open.
  const r = await rogue(x, { listen: true, answerHeld: false, hello: { tip: x.node.tip.id, height: x.node.height, work: x.node.work } });
  const asks = () => r.asked(T.getHeld);
  await settled(() => asks().length === 1, 'asked');
  const digest = itemDigest(tx, x.node.ledger.book);
  assert.equal(asks()[0].have.some((d) => d.equals(digest)), false);
  const checks = x.calls.n;
  x.events.length = 0;
  r.send(peerSay.held([item(x, tx)]));
  // The asking is over: the peer is asked the next thing, what it holds besides.
  await settled(() => asks().length === 2, 'asked for the rest');
  await readAll([r]);
  assert.deepEqual([x.calls.n - checks, opensOf(x), x.faults()], PASSED_OVER);
  assert.equal(asks()[1].have.some((d) => d.equals(digest)), true, 'not asked for again');
  r.send(peerSay.held([]));
  await readAll([r]);
  assert.deepEqual([asks().length, peerOf(x, r).asked, r.closed, one.closed, x.faults(), holds(x, tx)], [2, null, null, null, [], false]);
});

// (It would show where #openRead passes over only what has just come.)
test('a copy kept for want of time for its check is passed over when its turn comes, if the mempool had no room for the transaction in between', async () => {
  const { x, time, poor: [tx, other], copy } = await fullNode(2);
  const one = await rogue(x, { from: '127.0.72.1' });
  // From now on a check takes 100 ms on the peer layer's clock: a new peer starts owing one.
  const base = x.calls.n;
  x.peers.now = () => time.ms + 100 * (x.calls.n - base);
  assert.deepEqual(await copy(one, other), READ_FULL);
  const two = await rogue(x, { from: '127.0.73.1' });
  const late = peerOf(x, two);
  assert.deepEqual(await copy(two, tx), [0, [], []]);
  assert.deepEqual([late.later.length, x.events.filter((e) => e.type === 'kept').map((e) => [e.key, e.what]), x.peers.full.size], [1, [[late.key, 'tx']], 1], 'kept, with no note of it');
  assert.deepEqual(await copy(one, tx), READ_FULL, 'another peer\'s copy, in between');
  assert.deepEqual([late.later.length, x.peers.full.size], [1, 2]);
  // The peer makes up what it owes, and its copy has its turn.
  const checks = x.calls.n;
  x.events.length = 0;
  time.to(time.ms + 2_000);
  await readAll([two]);
  assert.deepEqual([late.later.length, late.laterBytes, x.peers.paidUp(late.key)], [0, 0, true]);
  assert.deepEqual([x.calls.n - checks, opensOf(x), x.faults()], PASSED_OVER);
  assert.deepEqual([x.peers.full.size, one.closed, two.closed], [2, null, null]);
});

test('a peer whose copy is passed over is taken to know the transaction: it is not told it when the node takes it', async () => {
  const { x, poor: [tx], copy } = await fullNode(1);
  const [one, two, three] = [await rogue(x, { from: '127.0.74.1' }), await rogue(x, { from: '127.0.75.1' }), await rogue(x, { from: '127.0.76.1' })];
  assert.deepEqual(await copy(one, tx), READ_FULL);
  // (The address group that gave it, and the id of its bytes.)
  const id = [...x.peers.full.keys()][0].split(' ').at(-1);
  const known = () => [one, two, three].map((r) => peerOf(x, r).known.has(id));
  assert.deepEqual(known(), [true, false, false]);
  assert.deepEqual(await copy(two, tx), PASSED_OVER);
  assert.deepEqual(known(), [true, true, false]);
  // Room, and the wallet hands it in.
  x.node.mempool.maxBytes *= 2;
  await intoOpen(x, tx);
  await settled(() => toldOf(x, three, tx) === 1, 'told');
  await readAll([one, two, three]);
  assert.deepEqual([one, two, three].map((r) => toldOf(x, r, tx)), [0, 0, 1]);
  assert.deepEqual([one.closed, two.closed, three.closed, x.faults()], [null, null, null, []]);
});

// (It would show where any refusal is noted.)
test('a transaction a peer sent in the open that is refused for another reason than room is not remembered: the next copy is read, whoever sends it', async () => {
  const { x, coins } = await openingNode(1, { time: peerTime() });
  const sent = sendOf(x, coins[0]);
  await intoOpen(x, sent.tx);
  const next = bump(x, sent);
  await intoOpen(x, next.tx);
  const [one, two] = [await rogue(x, { from: '127.0.77.1' }), await rogue(x, { from: '127.0.78.1' })];
  // (Both reasons are found from the public half: each reading shows in what was opened, and
  // costs no proof check.)
  const refused = async (tx, reason) => {
    for (const peer of [one, two, one]) {
      assert.deepEqual(await openCopy(peer, tx, x), [0, [[false, reason]], []], reason);
      assert.equal(x.peers.full.size, 0, reason);
    }
  };
  await refused(sent.tx, 'replace_levy');
  x.mineHeld();
  assert.equal(x.node.mempool.entries.length, 0);
  await refused(next.tx, 'double_spend');
  assert.deepEqual([one.closed, two.closed], [null, null]);
});

test('a copy held on the stem stays held when a replacement of it comes in the open, and is told known no more: handed in again it is refused by the rule of replacements', async () => {
  const x = await peerNode(newClock(), { name: 'x' });
  const [coin] = x.fund(1);
  const sent = sendOf(x, coin);
  assert.deepEqual(x.peers.submitTx(sent.tx), { ok: true });
  const next = bump(x, sent);
  const peer = await rogue(x);
  peer.send(peerSay.relay('tx', item(x, next.tx), false));
  await settled(() => holds(x, next.tx), 'the replacement in the open');
  assert.equal(x.peers.stem.size, 1, 'held on, on its own embargo');
  assert.deepEqual(x.peers.submitTx(sent.tx), { ok: false, reason: 'replace_levy' });
  assert.deepEqual(x.peers.submitTx(next.tx), KNOWN);
  assert.deepEqual([x.node.mempool.entries.length, x.peers.stem.size, x.faults()], [1, 1, []]);
});

test('a copy put out for room and taken again keeps its number: a send is still replaced three times and no more', async () => {
  const { x, coins } = await openingNode(2);
  let sent = sendOf(x, coins[0]);
  await intoOpen(x, sent.tx);
  sent = bump(x, sent);
  await intoOpen(x, sent.tx);
  const number = () => x.node.mempool.copyNumber(sent.tx, x.node.ledger.shows(sent.tx));
  assert.equal(number(), 1);
  const rich = x.spend(coins[1], 1000n);
  roomForOne(x);
  await intoOpen(x, rich);
  assert.deepEqual([holds(x, sent.tx), number()], [false, 1]);
  x.mineHeld();
  await intoOpen(x, sent.tx);
  assert.equal(number(), 1);
  for (const n of [2, 3]) {
    sent = bump(x, sent);
    await intoOpen(x, sent.tx);
    assert.deepEqual([number(), x.node.mempool.entries.length], [n, 1]);
  }
  // A fourth, from a wallet that has lost count.
  assert.deepEqual(x.peers.submitTx(bump(x, sent, 0).tx), { ok: false, reason: 'replace_limit' });
  assert.equal(holds(x, sent.tx), true);
});

test('what the node remembers of the transactions in the open goes with them, and is never more than what it remembers as seen', async () => {
  const { x, coins } = await openingNode(2);
  const [poor, rich] = [x.spend(coins[0], 100n), x.spend(coins[1], 1000n)];
  const kept = () => [x.peers.opened.size, x.peers.seen.size];
  await intoOpen(x, poor);
  assert.deepEqual(kept(), [1, 1]);
  const [id] = x.peers.opened.values();
  assert.equal(x.peers.seen.get(id), 'open');
  roomForOne(x);
  await intoOpen(x, rich);
  assert.deepEqual([kept(), x.peers.seen.has(id)], [[1, 1], false], 'one out, one in');
  // With room for one only in the list, two transactions in the open leave one there.
  x.node.mempool.maxBytes *= 2;
  x.peers.limits.seenMax = 1;
  await intoOpen(x, poor);
  assert.equal(x.node.mempool.entries.length, 2);
  assert.deepEqual([kept(), x.peers.seen.get(id)], [[1, 1], 'open']);
  // Mined, both are gone from it.
  x.miner.mineHeld({ pool: true, limit: x.node.ledger.blockBytesLimit() });
  assert.equal(x.node.mempool.entries.length, 0);
  assert.deepEqual(kept(), [0, 0]);
});

// ---- When, and to whom, a node tells what is in the open ---------------------------------------

// (On a clock the test moves, with the waits of a node in use.)
const IN_USE = { fluffMeanMs: PEER.fluffMeanMs, embargoMeanMs: PEER.embargoMeanMs, askHeld: 0 };
// The wait a draw gives, of this mean.
const waitOf = (draw, meanMs) => -Math.log(1 - draw) * meanMs;
// A payment and a share of this node's own, and handing both in as its wallet and its miner do.
function ownThings(x, coin) {
  const timeMs = x.node.tip.timeMs + 60_000n;
  if (x.clock.ms < timeMs) x.clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const tx = x.spend(coin);
  return { tx, wire: item(x, tx), share: honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }) };
}
function handBoth(x, it) {
  assert.deepEqual(x.peers.submitTx(it.tx), { ok: true });
  assert.deepEqual(x.peers.submitShare(it.share.wire), { ok: true });
}
const holdsBoth = (x, it) => holds(x, it.tx) && x.node.shares.has(it.share.id);
// Was this peer sent the payment, and the share, as a stem or in the open?
const sentTx = (r, it, stem) => r.asked(T.tx).some((m) => Boolean(m.stem) === stem && referenceProofWire(m.item.proof).equals(referenceProofWire(it.wire.proof)));
const sentShare = (r, it, stem) => r.asked(T.share).some((m) => Boolean(m.stem) === stem && m.share.header.equals(it.share.wire.header));
// Move the node's clock on by `ms`: for each peer, how long after the start it was sent the payment and
// the share, as { stem: [payment, share], open: [payment, share] } (null: not in that time).
async function sentWithin(x, time, peers, it, ms) {
  const from = time.ms;
  const at = peers.map(() => ({ stem: [null, null], open: [null, null] }));
  const look = async () => {
    await readAll(peers);
    peers.forEach((r, i) => {
      for (const [way, stem] of [['stem', true], ['open', false]]) {
        [sentTx, sentShare].forEach((sent, k) => {
          if (at[i][way][k] === null && sent(r, it, stem)) at[i][way][k] = Math.round(time.ms - from);
        });
      }
    });
  };
  await look();
  await timeTo(time, from + ms, look);
  return at;
}
// A peer the node dials to hear and to count only, as a pool dials its seed nodes.
async function seedOf(x) {
  const { peers } = x;
  peers.connect = (host, port) => QPeers.prototype.connect.call(peers, host, port, { stem: false });
  try {
    return await rogue(x, { listen: true });
  } finally {
    delete peers.connect;
  }
}
// With every draw 0.5: when a node opens what waited on its stem.
const OPENED = waitOf(0.5, PEER.embargoMeanMs);
// How long after it came into the open an entry (its id in the pool that holds it, hex) is told to
// the peers of an address group: the wait of the group's own secret, in whole ms.
const toldAfter = (x, group, id) => Math.ceil(shownWait(x.peers.askers.of(group), id, PEER));
// When a node has told a peer on its own machine of the payment and the share it opened then.
const toldAt = (x, it) => [itemDigest(it.tx, x.node.ledger.book), it.share.id].map((id) => Math.round(OPENED + toldAfter(x, peerAskerGroup('127.0.0.1'), id.toString('hex'))));
const NOT = [null, null];

test('what a node takes into the open is told to all the peers of one address group at one moment, those it dialled and those that came, by the wait of the group\'s own secret', async () => {
  const time = peerTime();
  const x = await peerNode(newClock(), { name: 'x', time, random: relays, limits: { ...IN_USE, embargoMeanMs: 0 } });
  const [warm, ...txs] = x.fund(4).map((c) => x.spend(c));
  // (Every peer here is on this machine, which is one group: each is given an address of its
  // group in place of its own before anything is told.)
  const at = async (address, how) => {
    const r = await rogue(x, how);
    [...x.peers.peers].find((p) => p.key === r.key).host = address;
    return r;
  };
  const dialled = { listen: true };
  const groups = [[], [], [], []];
  const names = ['198.51.100.7', '203.0.113.7', '192.0.2.7', '2001:db8:1::7'].map(peerAskerGroup);
  for (let i = 0; i < 8; i++) groups[0].push(await at(`198.51.100.${1 + (i % 2)}`));
  for (let i = 0; i < 2; i++) groups[1].push(await at('203.0.113.1'));
  for (let i = 0; i < 2; i++) groups[2].push(await at(`192.0.2.${1 + i}`, dialled));
  groups[3].push(await at('2001:db8:1::1', dialled), await at('2001:db8:1:2::1'));
  const all = groups.flat();
  // (The first payment begins the epoch.)
  await intoOpen(x, warm);
  time.to(time.ms + PEER.fluffMaxMs);
  await readAll(all);
  // Each payment has other waits. All of a group hear of it after the one wait of the group,
  // however many connections it has.
  for (const [n, tx] of txs.entries()) {
    const it = { wire: item(x, tx) };
    await intoOpen(x, tx);
    const from = time.ms;
    const told = new Map();
    await timeTo(time, from + PEER.fluffMaxMs, async () => {
      await readAll(all);
      for (const r of all) if (!told.has(r) && sentTx(r, it, false)) told.set(r, Math.round(time.ms - from));
    });
    const moments = groups.map((group) => [...new Set(group.map((r) => told.get(r)))]);
    assert.deepEqual(moments.map((m) => m.length), [1, 1, 1, 1], `payment ${n}: one moment for a group`);
    const id = itemDigest(tx, x.node.ledger.book).toString('hex');
    assert.deepEqual(moments, names.map((group) => [toldAfter(x, group, id)]), `payment ${n}`);
  }
  assert.deepEqual([all.every((r) => r.closed === null), x.faults()], [true, []]);
});

test('a node whose only peers are seeds dialled to be heard and counted tells them its own payment and share itself, when their wait on the stem is over', async () => {
  const time = peerTime();
  const x = await peerNode(newClock(), { name: 'x', time, random: relays, limits: IN_USE });
  const [coin] = x.fund(1);
  const seeds = [await seedOf(x), await seedOf(x)];
  const it = ownThings(x, coin);
  handBoth(x, it);
  const at = await sentWithin(x, time, seeds, it, 45_000);
  assert.deepEqual(at, seeds.map(() => ({ stem: NOT, open: toldAt(x, it) })));
  assert.deepEqual([holdsBoth(x, it), x.faults()], [true, []]);
});

test('a fresh node that has only its seeds so far, dialled as any peer, stems its own payment and share to one of them at once', async () => {
  const time = peerTime();
  const x = await peerNode(newClock(), { name: 'x', time, random: relays, limits: IN_USE });
  const [coin] = x.fund(1);
  const seeds = [await rogue(x, { listen: true }), await rogue(x, { listen: true })];
  const it = ownThings(x, coin);
  handBoth(x, it);
  const at = await sentWithin(x, time, seeds, it, 45_000);
  // (Neither passes it on here: the node opens it when its wait is over, and tells both.)
  assert.deepEqual(at.map((s) => s.open), seeds.map(() => toldAt(x, it)));
  assert.deepEqual(at.map((s) => s.stem).sort((a, b) => (a[0] === null) - (b[0] === null)), [[0, 0], NOT]);
  assert.deepEqual([holdsBoth(x, it), x.faults()], [true, []]);
});
