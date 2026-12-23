// The stem pool under load (crypto/qr/peer.js, C-853 item 8): what a peer can make a node hold,
// read and check with stems, what makes room when the pool is full, and where a held stem goes
// when its edge is gone. Nothing here may tell a node's own stems from those it passes on.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, QPeers, PEER_MSG as T, peerSay, peerFrame } from './qr/peer.js';
import { QR_REGTEST_BOOK, REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { blockBody, itemDigest } from './qr/block.js';
import { shareFloorTier } from './qr/share_dag.js';
import { HASH_ANEW } from './qr/ledger.js';
import { walletKeys, devNode, devShareHash, honestDagShare, attackDagWire, referenceProofWire, honestQClaim, honestQLockTx, honestLockStates, honestQReserve } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, rogue, thrownOut, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const relays = () => 0.5;
const holds = (x, tx) => x.node.mempool.entries.some((e) => e.tx === tx || referenceProofWire(e.tx.proof).equals(referenceProofWire(tx.proof)));
const item = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const stems = (r) => r.asked(T.tx).filter((m) => m.stem);
const asStem = (x, tx) => peerSay.relay('tx', item(x, tx), true);
const opened = (x) => x.events.filter((e) => e.type === 'open');

// A node that passes stems on, with coins, and peers it dialled that only listen (its edges).
async function holder(coins, { edges = 1, limits = {} } = {}) {
  const clock = newClock();
  const h = await peerNode(clock, { name: 'h', random: relays, limits });
  const held = h.fund(coins);
  const out = [];
  for (let i = 0; i < edges; i++) out.push(await rogue(h, { listen: true }));
  h.events.length = 0;
  return { h, coins: held, edges: out };
}

test('a copy of a stem a node holds, after a spend of its coin came to the mempool, is refused from its public half as a new stem of it is: no proof is checked for it (C-867 item 10)', async () => {
  // A node that passes stems on holds one it was given.
  const { h, coins, edges: [edge] } = await holder(2);
  const tx = h.spend(coins[0]);
  const g = await rogue(h);
  g.send(asStem(h, tx));
  await settled(() => stems(edge).length === 1, 'passed on');
  assert.equal(h.peers.stem.size, 1);
  // Another spend of the coin comes in the open: it is in the mempool, which every node
  // shows. It pays more, so the held one is no replacement of it (replace_levy); a held
  // replacement of the mempool's copy is the next test's (C-933 item 1).
  assert.deepEqual(h.node.submitTx(h.spend(coins[0], 200n)), { ok: true });
  // A copy of the held stem comes, from another address group. A node that does not hold
  // it refuses it from what it shows, before any proof is checked; so does this one.
  // (Before, the held one was checked in full first: a proof for every copy.)
  const g2 = await rogue(h, { from: '127.0.5.1' });
  let before = h.calls.n;
  g2.send(asStem(h, tx));
  await pause(80);
  assert.deepEqual([h.calls.n - before, stems(edge).length, g2.closed, h.faults()], [0, 1, null, []]);
  // A node that never saw it, with that spend in its mempool: the same.
  const fresh = await holder(2);
  assert.deepEqual(fresh.h.node.submitTx(fresh.h.spend(fresh.coins[0], 200n)), { ok: true });
  const g3 = await rogue(fresh.h, { from: '127.0.5.1' });
  before = fresh.h.calls.n;
  g3.send(asStem(fresh.h, fresh.h.spend(fresh.coins[0])));
  await pause(80);
  assert.deepEqual([fresh.h.calls.n - before, stems(fresh.edges[0]).length, g3.closed, fresh.h.faults()], [0, 0, null, []]);
  // A copy that does not clash is checked as ever: one proof.
  const other = h.spend(coins[1]);
  g.send(asStem(h, other));
  await settled(() => stems(edge).length === 2, 'passed on');
  before = h.calls.n;
  g2.send(asStem(h, other));
  await pause(80);
  assert.deepEqual([h.calls.n - before, g2.closed], [1, null]);

  // The same where the node would open what it is given (it has no edge): its own stem,
  // held, and a copy of it after a spend of the coin came to the mempool.
  const lone = await holder(1, { edges: 0 });
  const mine = lone.h.spend(lone.coins[0]);
  assert.deepEqual(lone.h.peers.submitTx(mine), { ok: true });
  assert.equal(lone.h.peers.stem.size, 1);
  assert.deepEqual(lone.h.node.submitTx(lone.h.spend(lone.coins[0], 200n)), { ok: true });
  const g4 = await rogue(lone.h);
  before = lone.h.calls.n;
  g4.send(asStem(lone.h, mine));
  await pause(80);
  assert.deepEqual([lone.h.calls.n - before, g4.closed, lone.h.faults(), holds(lone.h, mine)], [0, null, [], false]);
});

test('a copy of a held replacement of a send the mempool holds is checked as a node that does not hold it checks it: one proof at each (C-933 item 1)', async () => {
  // The holder: the original send is in its mempool, and a replacement of it came as a stem
  // and is held here, passed on down the edge.
  const { h, coins, edges: [edge] } = await holder(1);
  assert.deepEqual(h.node.submitTx(h.spend(coins[0])), { ok: true });
  const v2 = h.spend(coins[0], 100n + REPLACE_MIN_RAISE_RHO);
  const g = await rogue(h);
  g.send(asStem(h, v2));
  await settled(() => stems(edge).length === 1, 'the replacement held and passed on');
  assert.equal(h.peers.stem.size, 1);
  // A copy of it comes from another address group.
  const g2 = await rogue(h, { from: '127.0.5.1' });
  let before = h.calls.n;
  g2.send(asStem(h, v2));
  await pause(80);
  const holder1 = h.calls.n - before;
  // A node that does not hold it, with the same original in its mempool.
  const fresh = await holder(1);
  assert.deepEqual(fresh.h.node.submitTx(fresh.h.spend(fresh.coins[0])), { ok: true });
  const w2 = fresh.h.spend(fresh.coins[0], 100n + REPLACE_MIN_RAISE_RHO);
  const g3 = await rogue(fresh.h, { from: '127.0.5.1' });
  before = fresh.h.calls.n;
  g3.send(asStem(fresh.h, w2));
  await settled(() => stems(fresh.edges[0]).length === 1, 'taken and passed on');
  await pause(80);
  const other1 = fresh.h.calls.n - before;
  // The same work at both: one proof. (Before, the holder refused it unread, and the time it
  // did not take told a prober that it held the replacement.)
  assert.deepEqual([holder1, other1], [1, 1]);
  assert.deepEqual([g2.closed, g3.closed, h.faults(), fresh.h.faults()], [null, null, [], []]);

  // When the mempool's copy is one the held copy does not replace (a spend that pays more came
  // since), both refuse a copy of it from its public half: no proof at either.
  assert.deepEqual(h.node.submitTx(h.spend(coins[0], 300n)), { ok: true });
  before = h.calls.n;
  g2.send(asStem(h, v2));
  await pause(80);
  const holder2 = h.calls.n - before;
  assert.deepEqual(fresh.h.node.submitTx(fresh.h.spend(fresh.coins[0], 300n)), { ok: true });
  const g4 = await rogue(fresh.h, { from: '127.0.6.1' });
  before = fresh.h.calls.n;
  g4.send(asStem(fresh.h, w2));
  await pause(80);
  assert.deepEqual([holder2, fresh.h.calls.n - before], [0, 0]);
});

test('a peer may hand a node only so many stems in a stretch of time: the rest are not read, and their sender stays', async () => {
  const { h, coins, edges: [edge] } = await holder(6, { limits: { stemsPerSec: 5, stemBurst: 2 } });
  const txs = coins.map((c) => h.spend(c));
  const g = await rogue(h);
  const before = h.calls.n;
  for (const tx of txs.slice(0, 3)) g.send(asStem(h, tx));
  await settled(() => h.peers.stem.size === 2, 'two taken');
  await pause(80);
  assert.deepEqual([h.calls.n - before, h.peers.stem.size, stems(edge).length, g.closed, h.faults()], [2, 2, 2, null, []]);
  // Each peer has its own count.
  const g2 = await rogue(h);
  g2.send(asStem(h, txs[3]));
  await settled(() => h.peers.stem.size === 3, 'another peer');
  // After a while the peer may again, and never more at once than the first time. What was
  // not read is not remembered: given again, it is taken.
  await pause(900);
  for (const tx of [txs[2], txs[4], txs[5]]) g.send(asStem(h, tx));
  await settled(() => h.peers.stem.size === 5, 'two more');
  await pause(80);
  assert.deepEqual([h.peers.stem.size, stems(edge).length, g.closed, h.faults()], [5, 5, null, []]);
  assert.deepEqual([holds(h, txs[5]), opened(h).length], [false, 0]);
});

test('a stem a node refused for its sender\'s fault is not read again for a short while, from any peer; one refused for anything else is read each time it is given, and taken when the chain has moved', async () => {
  const clock = newClock();
  const a = await peerNode(clock, { name: 'a', limits: { stemRejectMax: 2 } });
  const txs = a.fund(4).map((c) => a.spend(c));
  // A node that has not the chain these spend on: it refuses them, with no fault of the
  // sender. It dialled no one, so a stem is opened at once: each reading is an event.
  const n = await peerNode(clock, { name: 'n' });
  const g = await rogue(n);
  const g2 = await rogue(n, { from: '127.0.2.1' });
  const g3 = await rogue(n, { from: '127.0.3.1' });
  g.send(asStem(a, txs[0]));
  await settled(() => opened(n).length === 1, 'read');
  g2.send(asStem(a, txs[0]));
  g3.send(asStem(a, txs[0]));
  g.send(asStem(a, txs[0]));
  // The refusal is the node's own state: every copy is read, from the same peer again too.
  await settled(() => opened(n).length === 4, 'each copy read');
  assert.deepEqual([n.peers.rejects.size, g.closed, g2.closed, g3.closed, n.faults()], [0, null, null, null, []]);
  assert.ok(opened(n).every((e) => !e.ok));

  // The verdict was for the chain as it stood. A node that refused a stem, and then has the
  // block its coin is in, takes it.
  const m = await peerNode(clock, { name: 'm', random: relays });
  const early = await rogue(m);
  early.send(asStem(a, txs[3]));
  await settled(() => opened(m).length === 1, 'refused');
  (await rogue(m, { from: '127.0.2.1' })).send(asStem(a, txs[3]));
  await settled(() => opened(m).length === 2, 'read again, from another address group');
  assert.equal(m.peers.rejects.size, 0);
  await join(m, a);
  await settled(() => same(m, a), 'synced');
  early.send(asStem(a, txs[3]));
  await settled(() => holds(a, txs[3]) && holds(m, txs[3]), 'taken, passed on and opened');
  assert.equal(m.peers.rejects.size, 0);

  // What no honest node sends is answered the same from the memory: its sender is hung up on.
  const bads = [0, 1, 2].map((i) => peerSay.relay('tx', attackDagWire(item(a, txs[i]), 'proof', () => item(a, txs[(i + 1) % 3]).proof), true));
  // (Its sender is hung up on: the proof checks that took, and how many are remembered.)
  const refusedOf = async (bad) => {
    const calls = a.calls.n;
    const r = await rogue(a);
    r.send(bad);
    await thrownOut(a, r, 'tx:spend_proof:binding');
    return [a.calls.n - calls, a.peers.rejects.size];
  };
  assert.deepEqual([await refusedOf(bads[0]), await refusedOf(bads[0])], [[1, 1], [0, 1]]);
  // After the while it is checked again.
  for (const r of a.peers.rejects.values()) r.until = a.peers.now();
  assert.deepEqual(await refusedOf(bads[0]), [1, 1]);
  // No more than so many are remembered: the oldest goes.
  assert.deepEqual([await refusedOf(bads[1]), await refusedOf(bads[2]), await refusedOf(bads[2]), await refusedOf(bads[0])], [[1, 2], [1, 2], [0, 2], [1, 2]]);
  assert.deepEqual([n.faults(), m.faults(), early.closed], [[], [], null]);

  // That is told to the address group that gave it alone: from another place it is checked as at a node that was
  // never given it.
  const from = async (address) => {
    const calls = a.calls.n, r = await rogue(a);
    [...a.peers.peers].find((p) => p.key === r.key).host = address;
    r.send(bads[0]);
    await settled(() => r.closed !== null, 'hung up on');
    a.peers.falseUntil.clear();
    return a.calls.n - calls;
  };
  assert.deepEqual([await from('198.51.100.7'), await from('198.51.100.9'), await from('203.0.113.5'), await from('a'.repeat(56) + '.onion')], [1, 0, 1, 1]);

  // What the node could give no verdict on is not remembered as refused: a share from a
  // time its clock has not reached is taken when the clock has.
  const timeMs = m.node.tip.timeMs + 60_000n;
  const made = m.node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: m.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  early.send(peerSay.relay('share', share.wire, true));
  await pause(80);
  assert.deepEqual([m.peers.rejects.size, m.peers.stem.size, m.node.shares.has(share.id), early.closed], [0, 0, false, null]);
  clock.ms = timeMs + 15_000n;
  early.send(peerSay.relay('share', share.wire, true));
  await settled(() => a.node.shares.has(share.id) && m.node.shares.has(share.id), 'taken when its time has come');

  // What the node holds on its stem now is not in the memory any more: a copy of it is
  // answered as a copy (checked anew), not as a refusal.
  const full = await peerNode(clock, { name: 'w', random: relays, node: { mempoolBytes: 10 } });
  await join(a, full);
  await settled(() => same(full, a), 'synced');
  a.peers.disconnect(full.key);
  await settled(() => full.peers.list().length === 0, 'parted');
  const poor = txs[3];
  const giver = await rogue(full);
  giver.send(asStem(a, poor));
  await settled(() => opened(full).length === 1, 'no room for it');
  assert.deepEqual([opened(full)[0].reason, full.peers.rejects.size], ['mempool_full', 0]);
  assert.deepEqual(full.peers.submitTx(poor), { ok: true });
  assert.deepEqual([full.peers.rejects.size, full.peers.stem.size], [0, 1]);
  const calls = full.calls.n;
  (await rogue(full, { from: '127.0.5.1' })).send(asStem(a, poor));
  await settled(() => opened(full).length === 2, 'the copy is answered');
  assert.equal(full.calls.n - calls, 1);
});

test('a full stem pool makes room with the stems it was given, not with its own', async () => {
  const { h, coins } = await holder(6, { limits: { stemPoolMax: 2 } });
  const [o1, o2, o3, r1, r2, r3] = coins.map((c) => h.spend(c));
  const own = () => [...h.peers.stem.values()].map((s) => s.own);
  const g = await rogue(h);
  assert.deepEqual(h.peers.submitTx(o1), { ok: true });
  g.send(asStem(h, r1));
  await settled(() => h.peers.stem.size === 2, 'full');
  // One more passed on: the older one passed on is opened.
  g.send(asStem(h, r2));
  await settled(() => holds(h, r1), 'the passed-on one opened');
  assert.deepEqual([own(), holds(h, o1), holds(h, r2)], [[true, false], false, false]);
  // One more of its own: again the one passed on goes.
  assert.deepEqual(h.peers.submitTx(o2), { ok: true });
  assert.deepEqual([own(), holds(h, r2), holds(h, o1)], [[true, true], true, false]);
  // Full of its own: a stem passed on is not held, it is opened at once.
  g.send(asStem(h, r3));
  await settled(() => holds(h, r3), 'opened at once');
  assert.deepEqual([own(), holds(h, o1), holds(h, o2)], [[true, true], false, false]);
  // Only its own make room for its own: the oldest.
  assert.deepEqual(h.peers.submitTx(o3), { ok: true });
  assert.deepEqual([own(), holds(h, o1), holds(h, o2), holds(h, o3)], [[true, true], true, false, false]);
  assert.deepEqual([h.peers.stemKeys.size, g.closed, h.faults()], [4, null, []]);
});

test('held stems whose edge is gone go to another edge, a node\'s own and those passed on alike; with no edge they wait', async () => {
  const { h, coins, edges } = await holder(2, { edges: 2 });
  const [mine, given] = coins.map((c) => h.spend(c));
  // (The peer that gives a stem is of another address group than the edges: a held stem
  // goes to no edge of the group it came from.)
  const g = await rogue(h, { from: '127.0.7.1' });
  assert.deepEqual(h.peers.submitTx(mine), { ok: true });
  g.send(asStem(h, given));
  await settled(() => stems(edges[0]).length + stems(edges[1]).length === 2, 'both sent');
  // (One draw decides the edge of the node's own and of each peer's: here they are the same.)
  const [first, other] = stems(edges[0]).length === 2 ? edges : [edges[1], edges[0]];
  assert.deepEqual([stems(first).length, stems(other).length], [2, 0]);
  const sent = (r) => stems(r).map((m) => referenceProofWire(m.item.proof).toString('hex')).sort();
  const both = [mine, given].map((tx) => referenceProofWire(item(h, tx).proof).toString('hex')).sort();
  assert.deepEqual(sent(first), both);
  // The edge goes: both are sent to the other one.
  first.socket.destroy();
  await settled(() => stems(other).length === 2, 'both to the other edge');
  assert.deepEqual(sent(other), both);
  assert.deepEqual(h.events.filter((e) => e.type === 'stem').map((e) => [e.own, e.to]), [[true, first.key], [false, first.key], [true, other.key], [false, other.key]]);
  // The last edge goes: nothing is opened and nothing is sent. Both wait, as they did, for
  // their time or for an edge. (Were only the one passed on opened here, a peer that is the
  // edge could close its link and see which stems are the node's own.)
  other.socket.destroy();
  await settled(() => h.peers.list().length === 1, 'no edge');
  await pause(150);
  assert.deepEqual([h.peers.stem.size, opened(h).length, g.asked(T.tx).length], [2, 0, 0]);
  // A peer is dialled: both go to it.
  const third = await rogue(h, { listen: true });
  await settled(() => stems(third).length === 2, 'both to the new edge');
  assert.deepEqual(sent(third), both);
  assert.deepEqual([h.peers.stem.size, opened(h).length, g.closed, h.faults()], [2, 0, null, []]);
});

test('a held stem whose edge is gone goes on in the slot it was first sent by: to the edge that takes the place there, and not by a slot drawn anew (C-883 item 7)', async () => {
  const { h, coins, edges } = await holder(2, { edges: 3 });
  const [mine, given] = coins.map((c) => h.spend(c));
  let draw = 0.9;
  h.peers.random = () => draw;
  // Three peers the node dialled, two of them its edges. The node's own stem goes by its
  // own slot; a stem given by a peer of another address group goes by its giver's slot,
  // which is the other one here.
  const g = await rogue(h, { from: '127.0.7.1' });
  assert.deepEqual(h.peers.submitTx(mine), { ok: true });
  draw = 0.3;
  g.send(asStem(h, given));
  const sentTo = (own) => h.events.filter((e) => e.type === 'stem' && e.own === own).map((e) => e.to);
  await settled(() => sentTo(false).length === 1, 'passed on');
  const { slots } = h.peers.epoch;
  const at = slots.findIndex((p) => p?.key === sentTo(false)[0]);
  const first = edges.find((e) => e.key === slots[at].key);
  const other = edges.find((e) => e.key === slots[1 - at].key);
  const spare = edges.find((e) => e !== first && e !== other);
  assert.deepEqual([slots.length, at, sentTo(true)], [2, 0, [other.key]]);
  // The giver's edge goes, and the third peer takes its place in the slot: the stem
  // goes to that one. (A slot drawn now would be the other one, and so is the node's own.)
  draw = 0.9;
  first.socket.destroy();
  await settled(() => sentTo(false).length === 2, 'sent again');
  await pause(80);
  assert.deepEqual([h.peers.epoch.slots[at]?.key, sentTo(false), sentTo(true), stems(spare).length, stems(other).length], [spare.key, [first.key, spare.key], [other.key], 1, 1]);
  assert.deepEqual([h.peers.stem.size, opened(h).length, stems(g).length, h.faults()], [2, 0, 0, []]);
});

test('a held stem whose edge is gone never goes back to the peer that gave it', async () => {
  const { h, coins, edges: [giver, edge] } = await holder(1, { edges: 2 });
  giver.send(asStem(h, h.spend(coins[0])));
  await settled(() => stems(edge).length === 1, 'passed on');
  edge.socket.destroy();
  await settled(() => h.peers.list().length === 1, 'the edge is gone');
  await pause(150);
  assert.deepEqual([stems(giver).length, h.peers.stem.size, opened(h).length, giver.closed, h.faults()], [0, 1, 0, null, []]);
});

// A share made elsewhere, on the chain the nodes of a test are on. Each has its own wallet,
// and so its own header.
function strangerShare(clock) {
  const s = devNode();
  const timeMs = s.node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const made = s.node.candidate({ timeMs, seats: [] });
  return honestDagShare({ dag: s.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
}

test('a stem share is hashed anew, whether a node holds it or never saw it: a copy of a held one costs the hash a new one costs', async () => {
  // A node keeps the proof-of-work hashes it has made (C-853 item 11), and so does the hash
  // itself, which also keeps the key it used last (C-854 item 3). Answered from any of those,
  // a copy of a share held on the stem would be answered sooner than by a node that never saw
  // the share, and the time would tell which nodes hold it. So every stem share goes the one
  // way: the hash made anew, which the hash marks (HASH_ANEW).
  const made = { h: { kept: 0, anew: 0 }, f: { kept: 0, anew: 0 } };
  const counted = (k) => {
    const hash = (header) => {
      made[k].kept += 1;
      return devShareHash(header);
    };
    Object.defineProperty(hash, HASH_ANEW, { value: (header) => {
      made[k].anew += 1;
      return devShareHash(header);
    } });
    return hash;
  };
  const clock = newClock();
  const h = await peerNode(clock, { name: 'h', random: relays, node: { shareHash: counted('h') } });
  const f = await peerNode(clock, { name: 'f', random: relays, node: { shareHash: counted('f') } });
  await rogue(h, { listen: true });
  await rogue(f, { listen: true });
  const share = strangerShare(clock);
  const say = peerSay.relay('share', share.wire, true);
  (await rogue(h, { from: '127.0.1.1' })).send(say);
  await settled(() => h.peers.stem.size === 1, 'held');
  assert.deepEqual(made, { h: { kept: 0, anew: 1 }, f: { kept: 0, anew: 0 } });
  // A copy from another address group, to the node that holds it and to one that does not.
  (await rogue(h, { from: '127.0.2.1' })).send(say);
  (await rogue(f, { from: '127.0.2.1' })).send(say);
  await settled(() => f.peers.stem.size === 1, 'held by the other');
  await pause(80);
  assert.deepEqual([made, h.peers.stem.size, h.faults(), f.faults()], [{ h: { kept: 0, anew: 2 }, f: { kept: 0, anew: 1 } }, 1, [], []]);
  // A copy from the group of the peer that gave it costs the same.
  (await rogue(h, { from: '127.0.1.2' })).send(say);
  await settled(() => made.h.anew > 2, 'read');
  await pause(80);
  assert.deepEqual(made.h, { kept: 0, anew: 3 });
  // The share comes in the open, from a peer that has it there, to the node that holds it
  // on its stem and to one that never saw it. The one that holds it keeps no hash of
  // it, and its key may be in place, so its open copy is checked anew, at the cost
  // of a hash, and the time says nothing of what it holds
  // (owner ruling, C-893: "while a share is held, its open copy is checked anew (no memo
  // shortcut) so holders time the same as non-holders"; C-894 item 1). And the one that never saw it checks it
  // the same way, anew (owner ruling, C-898: "every node checks every share's open copy
  // the same private way (anew with the wait), so holders and non-holders time the
  // same"): the plain way takes no set-up where the share's key is in place, and the
  // way made anew waits one out, so the two ways were told apart by that.
  made.g = { kept: 0, anew: 0 };
  const g = await peerNode(clock, { name: 'g', random: relays, node: { shareHash: counted('g') } });
  const open = peerSay.relay('share', share.wire, false);
  (await rogue(h, { from: '127.0.3.1' })).send(open);
  (await rogue(g, { from: '127.0.3.1' })).send(open);
  await settled(() => h.node.shares.size === 1 && g.node.shares.size === 1, 'in the open');
  assert.deepEqual([made.h, made.g, h.peers.stem.size, h.faults(), g.faults()], [{ kept: 0, anew: 4 }, { kept: 0, anew: 1 }, 0, [], []]);
  // Once it is in the open at a node, a copy costs nothing, there as anywhere.
  (await rogue(h, { from: '127.0.4.1' })).send(open);
  (await rogue(g, { from: '127.0.4.1' })).send(open);
  await pause(80);
  assert.deepEqual([made.h, made.g], [{ kept: 0, anew: 4 }, { kept: 0, anew: 1 }]);
});

test('the time for checking stems is shared out: each connection has its own part, the peers a node dialled have theirs apart, and a stem past it is not read, held or not', async () => {
  // The node's clock is moved by the test alone: by 100 ms for each hash (what a check costs
  // here), and by hand. 400 ms of each second and 800 ms at once in all; half of it is kept
  // for the peers the node dialled. The peers that came share the other half: two of them,
  // 100 ms a second and 200 ms at once each.
  assert.deepEqual([PEER.checkMsPerSec, PEER.checkOutboundMsPerSec, PEER.checkBurstMs], [1040, 520, 2000]);
  let t = Date.now();
  let hashes = 0;
  let step = 100;
  const hash = (header) => {
    t += step;
    hashes += 1;
    return devShareHash(header);
  };
  const limits = { checkMsPerSec: 400, checkOutboundMsPerSec: 200, checkBurstMs: 800 };
  const clock = newClock();
  const h = await peerNode(clock, { name: 'h', random: relays, node: { shareHash: hash }, limits });
  h.peers.now = () => t;
  const edge = await rogue(h, { listen: true });
  const edge2 = await rogue(h, { listen: true });
  const a = await rogue(h, { from: '127.0.1.1' });
  const b = await rogue(h, { from: '127.0.2.1' });
  const shares = [];
  for (let i = 0; i < 72; i++) shares.push(strangerShare(clock));
  let next = 0;
  const fresh = () => shares[next++];
  // How many hashes a stem from this peer cost the node: 1 when it is read, 0 when not.
  const read = async (r, share) => {
    const before = hashes;
    r.send(peerSay.relay('share', share.wire, true));
    await pause(60);
    return hashes - before;
  };
  const unread = () => h.events.filter((e) => e.type === 'stem_unread').map((e) => [e.key, e.kind]);
  // (A peer that came from another address of this machine is known by that address.)
  h.events.length = 0;
  t += 10_000;
  // A peer the node dialled hands over stem after stem: three are read (200 ms, and a check
  // may begin while nothing is owed). Its own part is used up then, and less than half of
  // what the dialled peers may spend at once is there: three more are read from what the
  // peers that came leave unused, down to half of what that side may spend at once
  // (C-874), and the next is not. The node says so, and counts it.
  const handed = [];
  for (let i = 0; i < 7; i++) handed.push(await read(edge, i < 6 ? fresh() : shares[next]));
  assert.deepEqual(handed, [1, 1, 1, 1, 1, 1, 0]);
  assert.deepEqual([unread(), h.peers.stats.stemsUnread, edge.closed, h.faults()], [[[edge.key, 'share']], 1, null, []]);
  // A peer hands over stem after stem until one is not read: how many were. (After that
  // it has nothing to be read from: not its own part, not what is spare on its side, not
  // what the other side leaves unused.)
  const spend = async (r) => {
    let n = 0;
    while (await read(r, shares[next]) === 1) {
      next += 1;
      n += 1;
    }
    return n;
  };
  // The same for a peer that came: its own three, what the dialled peers have left unused
  // by then, and then no more.
  const first = fresh();
  assert.equal(await read(a, first), 1);
  assert.ok(await spend(a) >= 2);
  const past = shares[next++];
  assert.deepEqual([unread().slice(1), h.peers.stats.stemsUnread, a.closed, h.faults()], [[[`127.0.1.1:${a.port}`, 'share']], 2, null, []]);
  // The other peer has its own part still: its three are read, whatever the first one did.
  assert.deepEqual([await read(b, past), await read(b, fresh()), await read(b, fresh())], [1, 1, 1]);
  // Past its part, with nothing to spare on either side, its stems are not read: a new
  // one, and a copy of one the node holds, alike.
  await spend(b);
  const notRead = h.peers.stats.stemsUnread;
  assert.deepEqual([await read(b, shares[next]), await read(b, first)], [0, 0]);
  assert.deepEqual([h.peers.stats.stemsUnread, unread().slice(-2)], [notRead + 2, [[`127.0.2.1:${b.port}`, 'share'], [`127.0.2.1:${b.port}`, 'share']]]);
  // The other peer the node dialled has its own part of what is kept for such peers,
  // whatever those that came have used.
  assert.deepEqual([await read(edge2, fresh()), await read(edge2, fresh())], [1, 1]);
  // A second later each peer that came has 100 ms more: one check each, a copy of what the
  // node holds as well as a new one.
  t += 1000;
  assert.deepEqual([await read(a, fresh()), await read(b, first)], [1, 1]);
  await spend(a);
  await spend(b);
  // Time does not pile up past what a peer may spend at once. And what the others leave
  // unused is not lost: a peer past its own part (three checks) is read from what is
  // spare on its side, and from what the other side leaves unused.
  t += 3000;
  assert.ok(await spend(a) >= 4);
  // What was read from the spare was not taken from the peer's own part: a second later
  // it has made up the 100 ms it owed, and is read from its own part, though the other
  // peer has just used up all that was to spare on both sides.
  t += 1000;
  assert.ok(await spend(b) >= 3);
  assert.equal(await read(a, fresh()), 1);
  // A connection that is new starts owing one check (the dearest the node has made), so
  // coming again and again buys nothing; it is read once it has that much. (Nothing is to
  // spare at this point: less than half of what the side may spend at once is there.)
  // What it hands over meanwhile is kept, and read then (C-873): the same stem from two
  // new connections of two address groups is kept for each, and checked for each.
  const c = await rogue(h, { from: '127.0.3.1' });
  assert.equal(await read(c, shares[next]), 0);
  const d = await rogue(h, { from: '127.0.4.1' });
  assert.equal(await read(d, shares[next]), 0);
  const kept = () => h.events.filter((e) => e.type === 'kept').map((e) => [e.key, e.what]);
  assert.deepEqual(kept(), [[`127.0.3.1:${c.port}`, 'share'], [`127.0.4.1:${d.port}`, 'share']]);
  const unreadThen = h.peers.stats.stemsUnread;
  const hashedThen = hashes;
  t += 2100;
  // (Four peers that came now: 50 ms a second each.)
  await settled(() => hashes === hashedThen + 2, 'what was kept is read');
  next += 1;
  // Each owes nothing from its start now. Past its own part, and what is to spare on
  // either side by then, the next is not read, and not kept.
  await spend(c);
  assert.deepEqual([kept().length, h.peers.stats.stemsUnread], [2, unreadThen + 1]);
  assert.equal(unread().length, h.peers.stats.stemsUnread);
  assert.deepEqual([h.faults(), [a, b, c, d, edge, edge2].map((r) => r.closed)], [[], [null, null, null, null, null, null]]);

  // A node that dialled no one gives the peers that came all of it: their own half, 400
  // ms at once, and all of the half kept for peers it would dial (C-883 item 3): five
  // checks and five, where their own half alone would be five. (It has no edge: it
  // opens what it is handed.)
  const o = await peerNode(clock, { name: 'o', random: relays, node: { shareHash: hash }, limits });
  o.peers.now = () => t;
  const p = await rogue(o, { from: '127.0.1.1' });
  t += 10_000;
  const got = [];
  for (let i = 0; i < 11; i++) got.push(await read(p, shares[i]));
  assert.deepEqual([got, o.node.shares.size, o.peers.stats.stemsUnread], [[1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0], 10, 1]);
  // What a new connection owes is the dearest check so far, and no more than half of what
  // may be spent at once (400 ms here), however long one check took: after a check of 3
  // seconds a new connection is read once it has 400 ms. (Two peers that came: 100 ms
  // a second each of their side's 200.)
  t += 10_000;
  step = 3000;
  assert.equal(await read(p, shares[10]), 1);
  step = 100;
  const q = await rogue(o, { from: '127.0.2.1' });
  t += 4100;
  assert.equal(await read(q, shares[11]), 1);
  // A cheaper check after it changes nothing: the next new connection owes 400 ms too.
  const r = await rogue(o, { from: '127.0.3.1' });
  t += 1000;
  assert.equal(await read(r, shares[12]), 0);
  // (Kept meanwhile, and read when the connection has that much: C-873.)
  const then = hashes;
  t += 5600;
  await settled(() => hashes === then + 1, 'read once it has 400 ms');
});

test('a stem from a connection that still owes what it started with is kept, so many for a connection, and read when that is made up: its giver gives it once (C-873)', async () => {
  // A check takes 100 ms here, on a clock the test holds.
  let t = Date.now();
  let hashes = 0;
  const hash = (header) => {
    t += 100;
    hashes += 1;
    return devShareHash(header);
  };
  const clock = newClock();
  const h = await peerNode(clock, { name: 'h', random: relays, node: { shareHash: hash }, limits: { checkMsPerSec: 400, checkOutboundMsPerSec: 200, checkBurstMs: 800, unreadKeep: 2 } });
  h.peers.now = () => t;
  const edge = await rogue(h, { listen: true });
  const a = await rogue(h, { from: '127.0.1.1' });
  const shares = [];
  for (let i = 0; i < 14; i++) shares.push(strangerShare(clock));
  const hand = (r, share) => r.send(peerSay.relay('share', share.wire, true));
  const seen = (type) => h.events.filter((e) => e.type === type).map((e) => [e.key, e.kind ?? e.what]);
  const passed = () => edge.asked(T.share).filter((m) => m.stem).length;
  t += 10_000;
  // A check has been made: a connection that comes now owes one, 100 ms.
  hand(a, shares[0]);
  await settled(() => hashes === 1 && passed() === 1, 'the first is read and passed on');
  // A peer comes and hands over the stems it holds, at once: as a node does with those
  // that waited for a peer to dial. Nothing of them is read yet. Two are kept; the third
  // is past what is kept for one connection, and is not read.
  const c = await rogue(h, { from: '127.0.3.1' });
  const key = `127.0.3.1:${c.port}`;
  h.events.length = 0;
  for (const i of [1, 2, 3]) hand(c, shares[i]);
  // (Long enough for the node to look at what it keeps, more than once: with no time
  // for them yet they stay kept.)
  await pause(600);
  assert.deepEqual([hashes, passed(), seen('kept'), seen('stem_unread'), h.peers.stats.stemsUnread, c.closed], [1, 1, [[key, 'share'], [key, 'share']], [[key, 'share']], 1, null]);
  // (Before, none of them was read then or later: each waited at its giver for its
  // embargo, and was opened there.)
  // One of the two comes in the open meanwhile, from another peer: it is checked there,
  // and the kept stem of it is not read when its turn comes.
  a.send(peerSay.relay('share', shares[2].wire, false));
  await settled(() => hashes === 2 && h.node.shares.size === 1, 'in the open');
  // Two seconds on the connection has made up what it owed (two peers that came: about
  // 100 ms a second each): the other is read, and passed on as a stem.
  t += 2000;
  await settled(() => hashes === 3 && passed() === 2, 'the one that was kept is read and passed on');
  await pause(300);
  const sent = edge.asked(T.share).filter((m) => m.stem).slice(1).map((m) => m.share.header.toString('hex'));
  assert.deepEqual([hashes, sent], [3, [shares[1].wire.header.toString('hex')]]);
  // The connection owes nothing now. Past its own part its stems are read while there is
  // something to spare, on its side or on the other; and then not read, and not kept
  // either: that is its own doing.
  h.events.length = 0;
  let more = 0;
  for (let i = 4; i < shares.length - 1; i++) {
    const before = hashes;
    hand(c, shares[i]);
    await pause(120);
    if (hashes === before) break;
    more += 1;
  }
  assert.deepEqual([more >= 1 && more < shares.length - 5, seen('kept'), seen('stem_unread'), c.closed, h.faults()], [true, [], [[key, 'share']], null, []]);
  // The peer is not taken to know a stem it gave, kept first or read at once: when it is
  // in the open, the peer is told, as every peer is.
  const told = (r) => r.asked(T.share).filter((m) => !m.stem).map((m) => m.share.header.toString('hex'));
  t += 10_000;
  a.send(peerSay.relay('share', shares[1].wire, false));
  await settled(() => told(c).length === 2 && told(edge).length === 2, 'told in the open');
  assert.deepEqual(told(c), [shares[2], shares[1]].map((x) => x.wire.header.toString('hex')));
});


test('a stem for an edge that has no room for it waits for that edge, and is sent when the edge takes what waits for it: the edge is not closed, and the stem is sent once (C-884 item 5)', async () => {
  const { h, coins, edges: [edge] } = await holder(2);
  const [first, second] = coins.map((c) => h.spend(c));
  const closes = () => h.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  const sentTo = () => h.events.filter((e) => e.type === 'stem').map((e) => e.to);
  const room = h.peers.limits.serveBytes;
  // No room for what the node would send its edge (as when the edge reads slowly, and
  // its own part of what the node serves is full). The node has a stem for it.
  h.peers.limits.serveBytes = 0;
  assert.deepEqual(h.peers.submitTx(first), { ok: true });
  await pause(100);
  assert.deepEqual([sentTo(), stems(edge).length, edge.closed, closes(), h.peers.stem.size, opened(h).length], [[edge.key], 0, null, [], 1, 0]);
  // The edge takes something (it asks whether the node is there, and the answer goes to
  // it): still no room, and the stem waits on.
  edge.send({ t: T.ping });
  await settled(() => edge.asked(T.pong).length === 1, 'answered');
  await pause(60);
  assert.deepEqual([stems(edge).length, edge.closed], [0, null]);
  // There is room again, and the edge takes something: the stem is sent to it. (Before,
  // a stem with no room was left out for good, and went nowhere until its embargo.)
  h.peers.limits.serveBytes = room;
  edge.send({ t: T.ping });
  await settled(() => stems(edge).length === 1, 'the stem came');
  // Once: what the edge takes after that brings no second copy, and a stem that had
  // room at once is not sent again either.
  assert.deepEqual(h.peers.submitTx(second), { ok: true });
  await settled(() => stems(edge).length === 2, 'the second came');
  for (let i = 0; i < 3; i++) edge.send({ t: T.ping });
  await settled(() => edge.asked(T.pong).length === 5, 'answered');
  await pause(80);
  assert.deepEqual([stems(edge).length, sentTo(), edge.closed, closes(), opened(h).length, h.faults()], [2, [edge.key, edge.key], null, [], 0, []]);
  assert.equal([...h.peers.peers].find((p) => p.key === edge.key).stemsWait.size, 0);

  // A stem that waits for an edge, and then has another edge (a copy of it came, and it
  // goes that giver's way), is not sent to the first when that one takes something.
  const two = await holder(1, { edges: 2 });
  const giver = await rogue(two.h, { from: '127.0.7.1' });
  const moved = two.h.spend(two.coins[0]);
  const went = () => two.h.events.filter((e) => e.type === 'stem').map((e) => e.to);
  two.h.peers.limits.serveBytes = 0;
  assert.deepEqual(two.h.peers.submitTx(moved), { ok: true });
  two.h.peers.random = () => (two.h.peers.epoch.self === 0 ? 0.9 : 0.3);
  giver.send(asStem(two.h, moved));
  await settled(() => went().length === 2, 'it has another edge');
  const [was, now] = went().map((key) => two.edges.find((e) => e.key === key));
  assert.ok(was !== now && was && now);
  two.h.peers.limits.serveBytes = room;
  for (const e of two.edges) e.send({ t: T.ping });
  await settled(() => stems(now).length === 1 && was.asked(T.pong).length === 1, 'sent to its edge');
  await pause(80);
  assert.deepEqual([stems(was).length, stems(now).length, stems(giver).length, two.h.faults()], [0, 1, 0, []]);

  // The same when it is the link's own bound on what may wait that has no room for the
  // stem (here the bound is less than one stem; in use it is 32 MiB, and what waits for
  // a peer that does not read comes near it on a node with few peers): the stem waits,
  // and the edge is not closed. (Before, the link was ended: `send_queue_full`.)
  const small = await holder(1, { limits: { sendQueueBytes: 4000 } });
  const tx = small.h.spend(small.coins[0]);
  assert.ok(peerFrame(asStem(small.h, tx)).length > 4000, `a stem of ${peerFrame(asStem(small.h, tx)).length}`);
  assert.deepEqual(small.h.peers.submitTx(tx), { ok: true });
  await pause(150);
  const shut = small.h.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  assert.deepEqual([shut, small.edges[0].closed, stems(small.edges[0]).length, small.h.peers.stem.size, small.h.faults()], [[], null, 0, 1, []]);
});

test('a stem goes to no edge of the address group it came from, when it first goes on as when it goes on again; and the slot it first went by stays its slot when a copy of it goes another peer\'s way (C-884 item 6)', async () => {
  const sentTo = (x) => x.events.filter((e) => e.type === 'stem' && !e.own).map((e) => e.to);
  // Two edges, one of them of the address group of the peer that gives a stem. That
  // peer's stems go by the slot that edge is in: the stem goes to the other edge. (Before,
  // only the giver itself was left out when a stem first went on, and its whole group
  // when it went on again.)
  // (Peers on the node's own machine are each a group of their own in these tests, told
  // apart by their ports. Here that is off, as on any network but the developer
  // network's: these are peers of address groups.)
  {
    const { h, coins } = await holder(2, { edges: 0 });
    h.peers.ownMachineGroups = false;
    const near = await rogue(h, { listen: true, via: '127.0.7.2' });
    const far = await rogue(h, { listen: true });
    const g = await rogue(h, { from: '127.0.7.1' });
    const [mine, given] = coins.map((c) => h.spend(c));
    // (The node's own stem first: the epoch has its slots from then.)
    assert.deepEqual(h.peers.submitTx(mine), { ok: true });
    const at = h.peers.epoch.slots.findIndex((p) => p?.key === near.key);
    assert.deepEqual([h.peers.epoch.slots.length, at >= 0], [2, true]);
    h.peers.random = () => (at === 0 ? 0.3 : 0.9);
    g.send(asStem(h, given));
    await settled(() => sentTo(h).length === 1, 'passed on');
    await pause(80);
    assert.deepEqual([sentTo(h), [...h.peers.epoch.routes.values()], h.faults()], [[far.key], [{ slot: at, opens: false }], []]);
    assert.equal(stems(near).filter((m) => referenceProofWire(m.item.proof).equals(referenceProofWire(item(h, given).proof))).length, 0);
  }
  // Three edges, two of them in the slots. A peer gives a stem: it goes by that peer's
  // slot. Another peer gives a copy of it: the copy goes that peer's way, by the other
  // slot, as a new stem would at a node that did not hold it.
  const { h, coins, edges } = await holder(1, { edges: 3 });
  const given = h.spend(coins[0]);
  const [g1, g2] = [await rogue(h, { from: '127.0.7.1' }), await rogue(h, { from: '127.0.8.1' })];
  // (Each draw is of the slot and of whether that peer's stems are opened: 0.2 and above, they
  // are passed on.)
  let draw = 0.9;
  h.peers.random = () => draw;
  g1.send(asStem(h, given));
  await settled(() => sentTo(h).length === 1, 'passed on');
  draw = 0.3;
  g2.send(asStem(h, given));
  await settled(() => sentTo(h).length === 2, 'the copy is passed on');
  const { slots } = h.peers.epoch;
  const [first, second] = sentTo(h).map((key) => edges.find((e) => e.key === key));
  const spare = edges.find((e) => e !== first && e !== second);
  const [id] = [...h.peers.stem.keys()];
  assert.deepEqual([slots.map((p) => p.key), h.peers.stem.get(id).slot], [[second.key, first.key], 1]);
  // The edge the copy went to goes, and the third edge takes its place in that slot. The
  // stem goes on again by the slot it first went by, the first giver's, where its edge
  // has it already: nothing is sent to the new edge. (Before, the copy's slot had
  // become the stem's, so it went on by a slot that was not its giver's.)
  second.socket.destroy();
  await settled(() => sentTo(h).length === 3, 'it goes on again');
  await pause(80);
  assert.deepEqual([h.peers.epoch.slots[0]?.key, sentTo(h)[2], stems(spare).length, stems(first).length, h.peers.stem.get(id).slot], [spare.key, first.key, 0, 1, 1]);
  assert.deepEqual([stems(g1).length, stems(g2).length, opened(h).length, h.faults()], [0, 0, 0, []]);
});

test('peers on the node\'s own machine are each a group of their own only where that is set, which only the developer network may: by default every peer has its address group, for the way a stem goes too (C-892, C-894 item 6)', async () => {
  // Owner ruling, C-892: "own-machine-as-own-group becomes a regtest-only setting, off by
  // default; testnet and mainnet apply the full group rule to every peer including
  // proxied/Tor peers". (Peers that reach a node through a proxy or an onion service on
  // its own machine all come from that machine's address: told apart by their ports,
  // as C-884 item 6 had it for every node, one of them could have its stem passed to
  // another connection of its own.)
  const clock = newClock();
  const to = (x) => x.events.filter((e) => e.type === 'stem' && !e.own).map((e) => e.to);
  const say = () => peerSay.relay('share', strangerShare(clock).wire, true);
  // With the setting off: the peer that gives a stem and the node's one edge are both of
  // this machine, one address group. The stem does not go to that edge as a stem: with
  // no edge for it, the node opens it (and tells the edge of it in the open, as any peer).
  const off = await peerNode(clock, { name: 'off', random: relays, ownMachineGroups: false });
  const near = await rogue(off, { listen: true });
  (await rogue(off, { from: '127.0.0.2' })).send(say());
  await settled(() => to(off).length === 1 && near.asked(T.share).length === 1, 'opened');
  assert.deepEqual([to(off), near.asked(T.share).map((m) => m.stem), off.peers.stem.size, off.node.shares.size, off.faults()], [[null], [false], 0, 1, []]);
  // An edge of another address group: there the next one goes.
  const far = await rogue(off, { listen: true, via: '127.0.9.1' });
  (await rogue(off, { from: '127.0.0.3' })).send(say());
  await settled(() => to(off).length === 2 && far.asked(T.share).length === 1, 'passed on');
  assert.deepEqual([to(off), far.asked(T.share).map((m) => m.stem), off.peers.stem.size], [[null, far.key], [true], 1]);
  // With it on, as the nodes of these tests have it: the same two peers are two groups,
  // and the stem goes to the edge.
  const on = await peerNode(clock, { name: 'on', random: relays });
  assert.equal(on.peers.ownMachineGroups, true);
  const edge = await rogue(on, { listen: true });
  (await rogue(on, { from: '127.0.0.2' })).send(say());
  await settled(() => to(on).length === 1 && edge.asked(T.share).length === 1, 'passed on');
  assert.deepEqual([to(on), edge.asked(T.share).map((m) => m.stem), on.faults()], [[edge.key], [true], []]);
  // It is off unless set, and a node of any book but the developer network's does not
  // start with it set.
  const fake = (book) => ({ acceptBlock() {}, ledger: { book } });
  const other = Buffer.alloc(QR_REGTEST_BOOK.length, 7);
  assert.throws(() => new QPeers({ node: fake(other), ownMachineGroups: true }), /^Error: qr_peers$/);
  assert.throws(() => new QPeers({ node: { acceptBlock() {} }, ownMachineGroups: true }), /^Error: qr_peers$/);
  assert.throws(() => new QPeers({ node: fake(QR_REGTEST_BOOK), ownMachineGroups: 1 }), /^Error: qr_peers$/);
  assert.deepEqual([new QPeers({ node: fake(other) }).ownMachineGroups, new QPeers({ node: fake(QR_REGTEST_BOOK) }).ownMachineGroups, new QPeers({ node: fake(QR_REGTEST_BOOK), ownMachineGroups: true }).ownMachineGroups], [false, false, true]);
});

// A node that passes stems on, with two locks of the smallest unit made in epoch 0, epoch 0 run
// out and epoch 1 begun by a deposit (as reserveScene in qr_next_body_node has it), and two coins
// more. Its blocks are mined before any peer comes.
async function reservePeer(clock) {
  const h = await peerNode(clock, { name: 'h', random: relays });
  const { node, miner, keys } = h;
  const { ledger } = node;
  let at = 10;
  const fresh = () => keys.address((at += 1));
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    miner.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 32) miner.mine();
  miner.settle();
  const to = keys.address(0);
  const claims = Array.from({ length: 4 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => ({ keys, note: { ...c.note, d: to.d }, index: claimed.at[i].positions[0] }));
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: [coins[0]], locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys, d: owner.d });
  while (!ledger.reserveEpoch().waiting) miner.mine();
  send(honestQLockTx({ ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: fresh().addr, changeAddr: fresh().addr, fee: 100n }).tx);
  const { start, waiting } = ledger.reserveEpoch();
  assert.equal(waiting, false);
  const spare = coins.slice(2);
  const vote = (lock, coin) => honestQReserve({ ledger, mode: 'vote', lock, choice: 'up', input: coin, addr: fresh().addr, fee: 100n }).tx;
  return { h, node, ledger, miner, held, spare, vote, start };
}

test('a vote a peer offers where the block after next would refuse it is refused as reserve_clock, as a stem and in the open: not held, not passed on, no fault of its sender; one built after the next block is taken (round 13)', async () => {
  const { h, node, ledger, miner, held, spare, vote, start } = await reservePeer(newClock());
  // The next block is the last of the vote window. A transaction offered now is held two blocks
  // on at the soonest (R163), and the block after next, the first of the cutoff, refuses a vote
  // built now: it names epoch 1's ballot.
  while (ledger.height + 1 - start < ledger.reserve.voteBlocks) miner.mine();
  const edge = await rogue(h, { listen: true });
  const g = await rogue(h);
  h.events.length = 0;
  // As a stem: refused (and not remembered: it is no fault), not held, not passed on, not in the mempool.
  // It is no fault: the sender stays.
  g.send(asStem(h, vote(held[0], spare[0])));
  await readAll([g, edge]);
  assert.deepEqual([h.peers.rejects.size, h.peers.stem.size, stems(edge).length, node.mempool.size, g.closed, h.faults().slice(g.faultsFrom.count)], [0, 0, 0, 0, null, []]);
  // In the open: the same. Nothing is told to any peer.
  g.send(peerSay.relay('tx', item(h, vote(held[1], spare[1])), false));
  await settled(() => opened(h).length === 1, 'read in the open');
  await readAll([g, edge]);
  assert.deepEqual([opened(h).map((e) => [e.ok, e.reason]), node.mempool.size, h.peers.stem.size, edge.asked(T.tx).length, g.closed, h.faults().slice(g.faultsFrom.count)], [[[false, 'reserve_clock']], 0, 0, 0, null, []]);
  // The next block is in: the cutoff has begun, and a vote built now counts for the next ballot
  // at the next block and the block after alike. As a stem it is held and passed on; in the
  // open it is taken into the mempool.
  miner.mine();
  assert.equal(ledger.height - start, ledger.reserve.voteBlocks);
  const inStem = vote(held[0], spare[0]);
  g.send(asStem(h, inStem));
  await settled(() => stems(edge).length === 1, 'held and passed on');
  const inOpen = vote(held[1], spare[1]);
  g.send(peerSay.relay('tx', item(h, inOpen), false));
  await settled(() => holds(h, inOpen), 'taken in the open');
  assert.deepEqual([h.peers.stem.size, node.mempool.size, holds(h, inStem), opened(h).map((e) => e.ok), g.closed, h.faults().slice(g.faultsFrom.count)], [1, 1, false, [false, true], null, []]);
});

test('a vote the tip named is taken though the block after next would refuse it, since the next block holds it: fetched by a node that lacked it, and offered to one as a stem; the child holds it, no one at fault (round 14 P2-1)', async () => {
  const clock = newClock();
  const { h, node, ledger, miner, held, spare, vote, start } = await reservePeer(clock);
  const digest = (x, tx) => itemDigest(tx, x.node.ledger.book).toString('hex');
  // Two blocks before the last of the vote window: a vote built now is held in that last block.
  while (ledger.height + 2 - start < ledger.reserve.voteBlocks) miner.mine();
  // b follows h. s holds h's chain and has no peer but a rogue.
  const b = await peerNode(clock, { name: 'b', random: relays });
  const s = await peerNode(clock, { name: 's', random: relays });
  assert.equal(s.node.syncChain(node.headers(1, node.height), (n) => node.serve(n)).ok, true);
  await join(h, b);
  await settled(() => same(h, b), 'one chain');
  // Into h's mempool alone (the node-level call tells no peer): h's next block names it, and
  // the block after it, the last of the window, holds it.
  const v = vote(held[0], spare[0]);
  assert.deepEqual(node.submitTx(v), { ok: true });
  const naming = miner.mine();
  assert.deepEqual(naming.next.map((d) => d.toString('hex')), [digest(h, v)]);
  assert.equal(ledger.reserveMoves('vote'), true);
  // b takes the naming block and fetches the vote from h.
  await settled(() => same(h, b) && holds(b, v), 'the named vote fetched from h');
  // s takes the naming block at the node, and has an edge to pass stems on to: a stem of the
  // vote is checked (as one the tip named), held and passed on.
  assert.equal(s.node.acceptBlock(naming.block).ok, true);
  const edge = await rogue(s, { listen: true });
  const g = await rogue(s);
  g.send(asStem(s, v));
  await settled(() => s.peers.rejects.size + s.peers.stem.size === 1, 'read');
  await readAll([g, edge]);
  assert.deepEqual([[...s.peers.rejects.values()].map((r) => r.reason), s.peers.stem.size, stems(edge).length, g.closed, s.faults().slice(g.faultsFrom.count)], [[], 1, 1, null, []]);
  // b's child holds it.
  const child = b.miner.mine();
  assert.ok(child.txs.map((tx) => digest(b, tx)).includes(digest(h, v)));
  await settled(() => same(h, b), 'the child at h');
  assert.deepEqual([h.faults(), b.faults()], [[], []]);
});
