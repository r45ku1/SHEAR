// Transactions and shares between peers (crypto/qr/peer.js): the stem phase first, then the
// open. What a wallet or a miner hands its own node is passed along a line of single peers
// before any node tells it to all, so the first node to tell it widely is not the node that
// made it, and nothing a node sends tells its own from what it passes on.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerFrame, peerSay, peerNetGroup, peerCopyGroup } from './qr/peer.js';
import { blockBody, headerId } from './qr/block.js';
import { shareFloorTier, shareTopTier } from './qr/share_dag.js';
import { walletKeys, honestDagShare, attackDagShare, attackDagWire, attackHeader, referenceProofWire } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, rogue, mark, thrownOut } from './qr_dev/peer_kit.js';

test.after(closePeers);

// A node that passes stems on, and one that opens the stems it is given: what the first draw
// of an epoch decides.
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
  // The stem: a to b to c to d, and d (which dialled no one) opened it.
  assert.deepEqual(log.filter((x) => x.type === 'stem').map((x) => [x.at, x.own, x.to]), [['a', true, b.key], ['b', false, c.key], ['c', false, d.key], ['d', false, null]]);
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

test('a stem copy of what a node holds on its stem is answered as by a node that does not hold it: checked once for each address group, whatever their number, and passed on', async () => {
  // A prober that knows a transaction hands it, as a stem, to the node it suspects of holding
  // it. A node that dropped the copy unread would answer faster than one that never saw the
  // transaction, and would pass nothing on: the prober could walk the stem back to the wallet.
  // Each copy costs the node a full check, so one stem buys one for each address group, and
  // no more. There is no bound on the groups (owner ruling, C-864: "every node answers each
  // group once"): the time a node spends on its peers' checks bounds the work, and a node
  // that holds a stem and one that does not answer the same groups.
  const { h, f, edges, coins } = await apart(relays, 3);
  assert.equal(PEER.heldGroupsMax, 64);
  assert.equal(Object.hasOwn(PEER, 'heldCopyMax'), false);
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
  // Once for each group: the same peer again costs nothing more, and nor does another peer
  // of its group, however many connections the group makes.
  assert.equal((await copyTo(h, wire, first.from)).cost, 0);
  for (const host of [2, 3]) assert.equal(await copyOnce(h, wire, group(1, host)), 0, `another peer of the group, ${host}`);
  // And for every group that comes, each once.
  for (let n = 2; n <= 12; n++) assert.equal(await copyOnce(h, wire, group(n)), fresh.cost, `group ${n}`);
  assert.equal(await copyOnce(h, wire, group(12, 2)), 0);
  // A stem a peer gave the node: the giver's group has had its one answer. Its own resend is
  // not answered, and nor is another peer of its group.
  const second = item(h, h.spend(coins[1]));
  const giver = await copyTo(h, second, null, group(20));
  assert.equal(giver.cost, fresh.cost);
  await settled(() => edges.h.asked(T.tx).length === 2, 'passed on');
  assert.equal((await copyTo(h, second, giver.from)).cost, 0);
  assert.equal(await copyOnce(h, second, group(20, 2)), 0);
  // How many of ten more groups a node answers.
  const answered = async (x, bytes, base) => {
    let n = 0;
    for (let g = 1; g <= 10; g++) n += (await copyOnce(x, bytes, group(base + g))) === fresh.cost ? 1 : 0;
    return n;
  };
  // All ten, as for a stem of the node's own above. And the same for the node that did
  // not hold the first transaction until a peer handed it over.
  assert.equal(await answered(h, second, 20), 10);
  assert.equal(await answered(f, wire, 40), 10);
  // The same probes to a node that holds a transaction (its own) and to one that does not:
  // six groups one after another, then the first and the last of them again. Each answers
  // the same ones. (A node remembers four groups for a stem here, 64 by its own limits, the
  // oldest forgotten first: the first group is answered again, by both alike, the last is
  // not. The group that gave a node the stem is remembered like any other.)
  for (const x of [h, f]) x.peers.limits.heldGroupsMax = 4;
  const own = h.spend(coins[2]);
  const third = item(h, own);
  assert.deepEqual(h.peers.submitTx(own), { ok: true });
  await settled(() => edges.h.asked(T.tx).length === 3, 'stemmed');
  const probe = async (x) => {
    const out = [];
    for (const g of [61, 62, 63, 64, 65, 66, 61, 66]) out.push((await copyOnce(x, third, group(g, out.length + 1))) === fresh.cost ? 1 : 0);
    return out;
  };
  const [holder, other] = [await probe(h), await probe(f)];
  assert.deepEqual([holder, other], [[1, 1, 1, 1, 1, 1, 1, 0], [1, 1, 1, 1, 1, 1, 1, 0]]);
  for (const x of [h, f]) assert.deepEqual([...x.peers.stem.values()].map((held) => held.groups.set.size).sort((a, b) => a - b).slice(-2), x === h ? [11, 12] : [4, 11]);
  // The edge was sent each stem once: a copy does not send it the same way again.
  assert.deepEqual(edges.h.asked(T.tx).map((m) => m.stem), [true, true, true]);
  assert.deepEqual([h.faults(), f.faults()], [[], []]);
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
  draw = 0.1;
  const prober = await copyTo(h, item(h, tx));
  await settled(() => far.asked(T.tx).length === 1, 'down the other edge');
  assert.deepEqual([far.asked(T.tx)[0].stem, own.asked(T.tx).length, prober.from.asked(T.tx).length, holds(h, tx)], [true, 1, 0, false]);
  assert.ok(prober.cost > 0);

  // A node in an epoch that opens what it is given still stems its own. A copy of its own
  // from a peer is opened, as that peer's stem would be by any node in such an epoch, at the
  // cost of one check: the same as for a node that does not hold it.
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

test('the address group a stem copy counts for is an IPv4 /24 or an IPv6 /48', () => {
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
  // A node keeps the verdicts of the proofs it has verified. While it holds a transaction
  // on its stem, the transaction in the open, from a peer, would be taken from those: at
  // no check, where a node that never saw it verifies its proof, and the time would tell
  // which nodes hold it. So the open copy of what is held is verified anew.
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
