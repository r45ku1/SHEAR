// The time a node spends on checks its peers ask of it (crypto/qr/peer.js; QR-DESIGN section
// 34; C-864 item 1). The proof of work of a short-form block, of a share in the open and of
// the headers of a sync is checked from the same time as a stem: each connection has its own
// part of it, and what comes unasked from a connection with no time left is not read. No
// fault, and nothing held against the peer.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerSay, peerId, shortBlock } from './qr/peer.js';
import { shareTopTier, shareFloorTier, FLOOR_SHARES } from './qr/share_dag.js';
import { walletKeys, devNode, devShareHash, honestDagShare, attackDagShare, honestNodeBlock, attackNodeBlock } from './qr/dev_kit.js';
import { HASH_ANEW } from './qr/ledger.js';
import { pause, settled, newClock, closePeers, peerNode, rogue } from './qr_dev/peer_kit.js';

test.after(closePeers);

const relays = () => 0.5;
// A share made elsewhere, on the chain the nodes of a test are on.
function strangerShare(clock) {
  const s = devNode();
  const timeMs = s.node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const made = s.node.candidate({ timeMs, seats: [] });
  return honestDagShare({ dag: s.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
}
// A node whose clock the test alone moves: by `x.step` ms for each hash, and by hand
// (`x.t`). 400 ms of each second for checks and 800 ms at once in all; half is kept for the
// peers the node dialled.
async function timed(clock, name, more = {}, extra = {}) {
  const x = { t: Date.now(), hashes: 0, step: 100 };
  const hash = (header) => {
    x.t += x.step;
    x.hashes += 1;
    return devShareHash(header);
  };
  const made = await peerNode(clock, { name, random: relays, node: { shareHash: hash }, limits: { checkMsPerSec: 400, checkOutboundMsPerSec: 200, checkBurstMs: 800, ...more }, ...extra });
  made.peers.now = () => x.t;
  return Object.assign(made, { time: x });
}
const unread = (x) => x.events.filter((e) => e.type === 'unread').map((e) => e.what);
const open = (share) => peerSay.relay('share', share.wire, false);
// How many hashes this message cost the node.
async function cost(x, r, msg) {
  const before = x.time.hashes;
  r.send(msg);
  await pause(60);
  return x.time.hashes - before;
}
// A block on the tip of `x` (a node of its own, on the chain of the node under test, which
// is at genesis too) that does not show its work, in short form: junk that costs a node one
// hash to tell.
function junk(x) {
  const timeMs = x.node.tip.timeMs + 90_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  // (Its hash meets its share tier, the lowest there is, and misses the block's target.)
  const bad = attackNodeBlock({ node: x.node, keys: walletKeys(), timeMs, tier: shareFloorTier(x.node.dag.bitsRule(x.node.tip, timeMs)) }, 'work', 'unmet').block;
  return shortBlock(bad, x.node.proofWire, x.node.height + 1, x.node.work + 1n);
}
// (A peer that came from another address of this machine is known by that address.)
const JUNK = '127.0.9.1';
const there = (x, r) => x.peers.list().some((p) => p.key === `${JUNK}:${r.port}`);

test('a peer that sends junk, is hung up on and comes again, over and over, buys no more checks than the time of the peers that came; a peer the node dialled, and one that has been there, are read all the while', async () => {
  assert.deepEqual([PEER.checkMsPerSec, PEER.checkOutboundMsPerSec, PEER.checkBurstMs, PEER.checkCostWindowMs], [1040, 520, 2000, 60_000]);
  const clock = newClock();
  // (These nodes keep nothing they did not read: the time alone is looked at here.)
  const h = await timed(clock, 'h', { unreadKeep: 0 });
  const { time } = h;
  const src = { ...devNode({ clock }), clock };
  const edge = await rogue(h, { listen: true });
  const old = await rogue(h, { from: '127.0.1.1' });
  const shares = [];
  for (let i = 0; i < 48; i++) shares.push(strangerShare(clock));
  let next = 0;
  const fresh = () => open(shares[next++]);
  time.t += 10_000;
  // One connection after another from one place: each sends one junk block and goes (hung
  // up on when the junk was read; of its own accord when not).
  const loop = async (times) => {
    const before = [time.hashes, h.faults().length];
    for (let i = 0; i < times; i++) {
      const r = await rogue(h, { from: JUNK });
      await settled(() => there(h, r), 'a peer');
      const seen = h.peers.stats.unread;
      r.send(junk(src));
      await settled(() => r.closed !== null || h.peers.stats.unread > seen, 'read or not');
      if (r.closed === null) r.socket.destroy();
      await settled(() => !there(h, r), 'gone');
    }
    return [time.hashes - before[0], h.faults().length - before[1]];
  };
  // The peers that came may spend 200 ms a second and 400 ms at once; a check is 100 ms.
  // (Of each connection's part, 2 ms a second are for block headers alone: C-867 item 3.)
  // The first junk is read (nothing is owed yet: no check was made). Every connection
  // after it starts owing that check, and what a connection owes from its start it makes
  // up from its own part alone: until then it has nothing of what is spare (C-867 item 6;
  // before, two more were read from the spare, and two a second after that, for as long
  // as the peer kept coming). So none is read, however often it comes. The one read is a
  // fault of its sender, which is hung up on; the rest are not read and no fault.
  assert.deepEqual(await loop(12), [1, 1]);
  assert.deepEqual([h.faults().every((f) => f.startsWith('block:')), h.peers.stats.unread, unread(h).every((w) => w === 'compact')], [true, 11, true]);
  // Second after second of it: nothing. What is spare is left for the peers that are
  // there.
  for (let s = 0; s < 5; s++) {
    time.t += 1000;
    assert.deepEqual(await loop(6), [0, 0]);
  }
  // What is spare is all there, whatever the loop did: a peer that has been there all the
  // while has its own part and, past it, of the spare. With four peers that came, its own
  // part is 100 ms at once, two checks (the second takes it to nothing); a third is read
  // from what is spare, down to half of the 400 ms the side may spend at once. (Before,
  // the loop had taken the spare, and the third was not read.) Then it is read from what
  // the peers the node dialled leave unused (C-874), down to half of the 400 ms that side
  // may spend at once: three more; then no more.
  const more = [];
  for (let i = 0; i < 3; i++) more.push(await rogue(h, { from: `127.0.${30 + i}.1` }));
  await settled(() => h.peers.list().length === 5, 'five peers');
  const run = [];
  for (let i = 0; i < 7; i++) run.push(await cost(h, old, fresh()));
  assert.deepEqual(run, [1, 1, 1, 1, 1, 1, 0]);
  for (const r of more) r.socket.destroy();
  await settled(() => h.peers.list().length === 2, 'two peers');
  time.t += 10_000;
  // A peer that has been there all the while has its own part, whatever the loop took: its
  // shares are read.
  assert.deepEqual([await cost(h, old, fresh()), await cost(h, old, fresh())], [1, 1]);
  // A peer the node dialled is read at once, from the time kept for such peers.
  assert.deepEqual([await cost(h, edge, fresh()), await cost(h, edge, fresh())], [1, 1]);
  // A peer that comes fresh in the middle of it starts owing one check, as the junk does. Its
  // block is not read at once: no fault, and it stays. A little over a second later its own part
  // has made that up (two peers that came: 98 ms a second each), and the node, of itself, asks
  // it for its chain: what was not read is not lost.
  const timeMs = src.node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const good = honestNodeBlock({ node: src.node, keys: walletKeys(), timeMs, pool: true, tier: shareTopTier(src.node.dag.bitsRule(src.node.tip, timeMs)) }).block;
  const told = shortBlock(good, src.node.proofWire, 1, h.node.work + 1n);
  const late = await rogue(h, { from: '127.0.2.1' });
  const was = h.peers.stats.unread;
  assert.deepEqual([await cost(h, late, told), h.peers.stats.unread - was, late.closed, late.asked(T.getHeaders).length], [0, 1, null, 0]);
  time.t += 1100;
  await settled(() => late.asked(T.getHeaders).length === 1, 'asked for its chain');
  assert.deepEqual([late.closed, h.node.height], [null, 0]);
  // The headers it then gives were asked for: they are read whatever time it has left, and
  // the check is taken from its part.
  // (This one check is made to take five seconds.)
  const before = time.hashes;
  time.step = 5000;
  late.send({ t: T.headers, from: 1, headers: [good.header] });
  await settled(() => late.asked(T.getBlocks).length === 1, 'asked for the block');
  time.step = 100;
  assert.equal(time.hashes - before, 1);
  // Its own part is gone with that, and its side's time: what it sends now is read from
  // what the dialled peers leave unused alone, three checks, and then not.
  assert.deepEqual([await cost(h, late, fresh()), await cost(h, late, fresh()), await cost(h, late, fresh()), await cost(h, late, open(shares[next]))], [1, 1, 1, 0]);
  // However long an answer took to check, a peer never owes more than what may be spent at
  // once (800 ms here): nine seconds on, at 100 ms a second, this one is read again from
  // its own part, with nothing to spare (the peer that has been there uses that up first,
  // and what the dialled peers leave unused after it).
  time.t += 9000;
  const used = [];
  for (let i = 0; i < 7; i++) used.push(await cost(h, old, i < 6 ? fresh() : open(shares[next])));
  assert.deepEqual(used, [1, 1, 1, 1, 1, 1, 0]);
  assert.equal(await cost(h, late, fresh()), 1);
  assert.deepEqual([late.closed, old.closed, edge.closed], [null, null, null]);
});

test('a share in the open is read from its sender\'s own part of the time, and the debt a new connection starts with is the dearest check of late, not of all time', async () => {
  const clock = newClock();
  // (These nodes keep nothing they did not read: the time alone is looked at here.)
  // (One address is this node's own peer by its settings: 127.0.9.9.)
  const h = await timed(clock, 'h', { unreadKeep: 0 }, { ownPeers: ['127.0.9.9'] });
  const { time } = h;
  await rogue(h, { listen: true });
  const a = await rogue(h, { from: '127.0.1.1' });
  const b = await rogue(h, { from: '127.0.2.1' });
  const shares = [];
  for (let i = 0; i < 80; i++) shares.push(strangerShare(clock));
  let next = 0;
  const fresh = () => open(shares[next++]);
  time.t += 10_000;
  // Two peers that came: 100 ms a second and 200 ms at once each. Three shares of one are
  // read from its own part (a check may begin while nothing is owed). Then three more
  // from what the peers the node dialled leave unused (C-874), down to half of the 400 ms
  // that side may spend at once; the next is not read. No fault.
  const first = [];
  for (let i = 0; i < 7; i++) first.push(await cost(h, a, i < 6 ? fresh() : open(shares[next])));
  assert.deepEqual(first, [1, 1, 1, 1, 1, 1, 0]);
  assert.deepEqual([unread(h), h.peers.stats.unread, a.closed, h.faults()], [['share'], 1, null, []]);
  // The other has its own part still, whatever the first one did.
  assert.deepEqual([await cost(h, b, fresh()), await cost(h, b, fresh()), await cost(h, b, fresh()), await cost(h, b, open(shares[next]))], [1, 1, 1, 0]);
  // What is in the open here already costs nothing and is no matter of time.
  assert.deepEqual([await cost(h, b, open(shares[0])), h.peers.stats.unread], [0, 2]);

  // A connection that is new starts owing the dearest check of late. One check of 400 ms is
  // made; a connection that comes ten seconds after owes that much. Three seconds on (three
  // peers that came: 67 ms a second each) it still owes half of it, so with nothing to
  // spare its share is not read. (The first peer uses up what is spare just before: its own
  // part, then the side's, down to less than the half that is kept back, and then what
  // the dialled peers leave unused, down to the half kept back there.)
  const drain = async () => {
    let reads = 0;
    while (reads < 12 && await cost(h, a, open(shares[next])) === 1) {
      next += 1;
      reads += 1;
    }
    assert.ok(reads >= 3 && reads <= 7, `${reads} read`);
  };
  time.t += 10_000;
  time.step = 400;
  assert.equal(await cost(h, a, fresh()), 1);
  time.step = 100;
  time.t += 10_000;
  const c = await rogue(h, { from: '127.0.3.1' });
  const owing = () => !h.peers.paidUp(`127.0.3.1:${c.port}`);
  // (The node says whether a connection has made that up: to those who watch it.)
  assert.deepEqual([owing(), h.peers.paidUp('no such peer')], [true, false]);
  // A peer the node's settings name as its own, coming at the same moment, owes nothing: it
  // holds a place kept for it, and is read from its own part at once (the pool at its
  // Sentinel: a stranger's debt would hold its shares back each time it came again).
  const mine = await rogue(h, { from: '127.0.9.9' });
  assert.equal(h.peers.paidUp(`127.0.9.9:${mine.port}`), true);
  mine.socket.destroy();
  await settled(() => h.peers.list().length === 4, 'the own peer has gone');
  time.t += 3000;
  await drain();
  assert.equal(owing(), true);
  assert.equal(await cost(h, c, open(shares[next])), 0);
  // Two minutes and more with no check at all: what a check cost then is owed no more. A
  // connection that comes now owes nothing, and its share is read from its own part, with
  // nothing to spare.
  time.t += 121_000;
  const d = await rogue(h, { from: '127.0.4.1' });
  assert.deepEqual([owing(), h.peers.paidUp(`127.0.4.1:${d.port}`)], [false, true]);
  await drain();
  assert.equal(await cost(h, d, fresh()), 1);
  // A minute after those checks (100 ms each) they are still of late: a connection that
  // comes then owes one, and with nothing to spare is not read.
  time.t += 61_000;
  const e = await rogue(h, { from: '127.0.5.1' });
  await drain();
  assert.equal(await cost(h, e, open(shares[next])), 0);
  assert.deepEqual([h.faults(), [a, b, c, d, e].map((r) => r.closed)], [[], [null, null, null, null, null]]);
});

// A block on the tip of `src`, taken by it, in short form as a peer of `x` tells it.
function nextBlock(src, clock, x) {
  const timeMs = src.node.tip.timeMs + 90_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  const { block } = honestNodeBlock({ node: src.node, keys: walletKeys(), timeMs, pool: true, tier: shareTopTier(src.node.dag.bitsRule(src.node.tip, timeMs)) });
  assert.equal(src.node.acceptBlock(block).ok, true);
  return shortBlock(block, src.node.proofWire, src.node.height, x.node.work + 1n);
}

test('a block in short form has its header checked from a small part of time each connection has for that alone, whatever its shares took (C-867 item 3)', async () => {
  assert.deepEqual([PEER.headCheckMsPerSec, PEER.headCheckBurstMs], [2, 200]);
  const clock = newClock();
  const h = await timed(clock, 'h', { unreadKeep: 0 });
  const { time } = h;
  const src = { ...devNode({ clock }), clock };
  await rogue(h, { listen: true });
  const old = await rogue(h, { from: '127.0.1.1' });
  const shares = [];
  for (let i = 0; i < 80; i++) shares.push(strangerShare(clock));
  let next = 0;
  // Shares from this peer until one is not read: how many were. (Each as soon as the one
  // before is read or not: the node looks again, in its own time, at a peer it has no
  // time for, and a drain is over before it does.)
  const drain = async (x, r) => {
    for (let read = 0; ; read++) {
      const before = [x.time.hashes, x.peers.stats.unread];
      r.send(open(shares[next]));
      await settled(() => x.time.hashes > before[0] || x.peers.stats.unread > before[1], 'read or not');
      if (x.time.hashes === before[0]) return read;
      next += 1;
    }
  };
  time.t += 10_000;
  // One peer that came: 200 ms a second, 2 of them for block headers. Its shares take all
  // the time it has for checks, what is spare, and what the dialled peers leave unused
  // (three checks: C-874): the next share is not read.
  assert.equal(await drain(h, old), 8);
  const was = h.peers.stats.unread;
  // A new block, in short form, from that peer: its header is read at once all the same,
  // and the block is taken.
  assert.equal(await cost(h, old, nextBlock(src, clock, h)) >= 1, true);
  assert.deepEqual([h.node.height, h.peers.stats.unread - was, unread(h).includes('compact'), h.faults()], [1, 0, false, []]);
  // The part for headers is small: the check took 100 ms of it, and the next block's header,
  // a moment later, finds none. It is not read (no fault: a sync brings the block).
  const second = nextBlock(src, clock, h);
  assert.deepEqual([await cost(h, old, second), h.peers.stats.unread - was, unread(h).at(-1), h.node.height], [0, 1, 'compact', 1]);
  // 2 ms a second, and it had 20 ms when the check began: thirty seconds on it still
  // owes; sixty seconds on it does not. (The peer's time for other checks is used up each
  // time, so that only this part can read the header.)
  time.t += 30_000;
  assert.equal(await drain(h, old) > 0, true);
  assert.deepEqual([await cost(h, old, second), h.node.height], [0, 1]);
  time.t += 30_000;
  assert.equal(await drain(h, old) > 0, true);
  assert.equal(await cost(h, old, second) >= 1, true);
  assert.deepEqual([h.node.height, h.faults(), old.closed], [2, [], null]);
  // However long nothing came, the part holds 200 ms and no more: after an hour three
  // headers are read from it (a check may begin while nothing is owed), and not a fourth.
  time.t += 3_600_000;
  const read = [];
  for (let i = 0; i < 4; i++) {
    assert.equal(await drain(h, old) > 0 || i > 0, true);
    read.push(await cost(h, old, nextBlock(src, clock, h)) >= 1);
  }
  assert.deepEqual([read, h.node.height, h.faults(), old.closed], [[true, true, true, false], 5, [], null]);

  // The part for headers is taken out of the connection's own part, not added to it: with
  // 150 ms a second asked for headers, half of this connection's 200 ms a second is left for
  // its other checks (no more than half goes to headers), and a second buys one share's
  // check, not two. (Each time three more, or two after one second, are read from what
  // the dialled peers leave unused, which fills at 200 ms a second: C-874.)
  const k = await timed(clock, 'k', { unreadKeep: 0, headCheckMsPerSec: 150 });
  await rogue(k, { listen: true });
  const only = await rogue(k, { from: '127.0.1.2' });
  k.time.t += 10_000;
  assert.equal(await drain(k, only), 5 + 3);
  k.time.t += 1000;
  assert.equal(await drain(k, only), 1 + 2);
  k.time.t += 3000;
  assert.equal(await drain(k, only), 3 + 3);
});

test('what a share shows without its hash is looked at before any time is asked for, and a share that finds no time is kept and read when there is some (C-867 item 3)', async () => {
  assert.deepEqual([PEER.unreadKeep, PEER.unreadKeepBytes], [64, 4 * 1024 * 1024]);
  const clock = newClock();
  const h = await timed(clock, 'h');
  const { time } = h;
  await rogue(h, { listen: true });
  const a = await rogue(h, { from: '127.0.1.1' });
  const b = await rogue(h, { from: '127.0.2.1' });
  const shares = [];
  for (let i = 0; i < 48; i++) shares.push(strangerShare(clock));
  let next = 0;
  const fresh = () => open(shares[next++]);
  const opened = (share) => h.events.filter((e) => e.type === 'open' && e.id === peerId(share.wire).toString('hex')).map((e) => [e.ok, e.reason]);
  time.t += 10_000;
  // Two peers that came: 100 ms a second each (1 for headers) and 200 ms at once. Three
  // shares of one are read from that, and three from what the dialled peers leave unused
  // (C-874); it has no time for the next. That one is kept, not dropped.
  for (let i = 0; i < 6; i++) assert.equal(await cost(h, a, fresh()), 1);
  const waits = shares[next++];
  assert.deepEqual([await cost(h, a, open(waits)), h.peers.stats.unread, h.peers.stats.kept, unread(h), opened(waits)], [0, 0, 1, [], []]);
  // A share that is stale (it builds on a block that is not one of this chain's last) and
  // a share the node holds already: each is seen for what it is without a hash and without
  // any time, and is not kept.
  const elsewhere = devNode({ clock });
  const timeMs = elsewhere.node.tip.timeMs + 90_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  assert.equal(elsewhere.node.acceptBlock(honestNodeBlock({ node: elsewhere.node, keys: walletKeys(), timeMs, pool: true, tier: shareTopTier(elsewhere.node.dag.bitsRule(elsewhere.node.tip, timeMs)) }).block).ok, true);
  const made = elsewhere.node.candidate({ timeMs: timeMs + 60_000n, seats: [] });
  const stale = honestDagShare({ dag: elsewhere.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs: timeMs + 60_000n });
  assert.deepEqual([await cost(h, a, open(stale)), opened(stale), await cost(h, a, open(shares[0])), h.peers.stats.unread, h.peers.stats.kept], [0, [[false, 'share_stale']], 0, 0, 1]);
  // The other peer has its own time: the share that waits with the first is read from it
  // when that peer sends it too.
  assert.deepEqual([await cost(h, b, open(waits)), opened(waits)], [1, [[true, undefined]]]);
  // A second share waits with the first peer. A second later the peer has time for one
  // check: the share that is in the open by now is passed over without a hash, and the
  // other is read. Nothing was dropped, and no one is at fault.
  const second = shares[next++];
  assert.deepEqual([await cost(h, a, open(second)), h.peers.stats.kept, opened(second)], [0, 2, []]);
  const before = time.hashes;
  time.t += 1000;
  await settled(() => opened(second).length === 1, 'read when there was time', 3000);
  assert.deepEqual([time.hashes - before, opened(second), opened(waits).length, h.peers.stats.unread, h.faults(), a.closed], [1, [[true, undefined]], 1, 0, [], null]);

  // No more is kept for a connection than so many: past that a share is not read, and the
  // node does not take its sender to know it.
  const k = await timed(clock, 'k', { unreadKeep: 2 });
  await rogue(k, { listen: true });
  const c = await rogue(k, { from: '127.0.1.3' });
  k.time.t += 10_000;
  const reads = [];
  for (let i = 0; i < 11; i++) reads.push(await cost(k, c, fresh()));
  // (One peer that came: 400 ms at once. Five read from that and three from what the
  // dialled peers leave unused, two kept, one not read.)
  assert.deepEqual([reads, k.peers.stats.kept, k.peers.stats.unread, unread(k)], [[1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0], 2, 1, ['share']]);
  k.time.t += 3000;
  await settled(() => k.time.hashes === 10, 'the two that were kept', 3000);
  assert.deepEqual([k.faults(), c.closed], [[], null]);
  // The one that was not read comes from another peer, and is told to the first like any
  // share it is not known to have; the ones that were kept are not told back to it.
  const dropped = shares[next - 1];
  const d = await rogue(k, { from: '127.0.2.3' });
  k.time.t += 10_000;
  assert.equal(await cost(k, d, open(dropped)), 1);
  await settled(() => c.asked(T.share).length === 1, 'told to the first');
  assert.deepEqual(c.asked(T.share).map((m) => peerId(m.share).toString('hex')), [peerId(dropped.wire).toString('hex')]);
  // Nor is more kept than so many bytes.
  const j = await timed(clock, 'j', { unreadKeepBytes: 100 });
  await rogue(j, { listen: true });
  const e = await rogue(j, { from: '127.0.1.4' });
  j.time.t += 10_000;
  const got = [];
  for (let i = 0; i < 9; i++) got.push(await cost(j, e, fresh()));
  assert.deepEqual([got, j.peers.stats.kept, j.peers.stats.unread], [[1, 1, 1, 1, 1, 1, 1, 1, 0], 0, 1]);
});

test('the time for checks is what twice the honest rate of shares costs: at twice 128 shares a block from many peers that came every share is read, and a peer that sends junk has its own part of the time and no more (C-874)', async () => {
  // One share's check costs 230 ms (measured at 226 to 228: QR-DESIGN section 34). 128
  // floor shares a block of 90 seconds, twice over, is 2.84 shares a second: 654 ms of
  // checking in each second. A side's time does not grow while a check is made from it,
  // so a side with r ms a second gives r / (1 + r / 1000) when it is asked all the while:
  // the two sides, 520 each, give 684. That is twice the honest rate with a margin: the
  // time of a check of 240 ms, and not of 241 (C-894 item 2).
  assert.deepEqual([PEER.shareCheckMs, PEER.checkMsPerSec, PEER.checkOutboundMsPerSec, FLOOR_SHARES], [230, 1040, 520, 128n]);
  const needed = (ms) => 2 * Number(FLOOR_SHARES) * ms / 90;
  const gives = (r) => r / (1 + r / 1000);
  const [out, inn] = [PEER.checkOutboundMsPerSec, PEER.checkMsPerSec - PEER.checkOutboundMsPerSec];
  const all = gives(out) + gives(inn);
  assert.ok(out === inn && all >= needed(240) && all < needed(241) && all >= 1.04 * needed(PEER.shareCheckMs), `${all} of ${needed(PEER.shareCheckMs)}`);
  // Two peers the node dialled, which send nothing, and twelve that came.
  await twice({ dialled: 2, came: 12, sends: 'came', junk: true });
});

// Shares at twice the honest rate, 128 in 45 seconds, to a node with the limits nodes
// run with, from its peers of one kind (`sends`: 'came' or 'dialled'), with or without a
// peer that sends junk on top: every honest share is read, and the junk has its own part.
async function twice({ dialled, came, sends, junk, stem = false, ms = PEER.shareCheckMs, rate = 2, back = false }) {
  // A node with the limits nodes run with, on a clock the test holds: a hash takes what
  // a share's check is taken to cost (limits.shareCheckMs), or `ms`.
  const clock = newClock();
  const x = {
    t: Date.now(),
    hashes: 0,
    anew: 0,
    // (A junk share is told by its hash, and its sender is hung up on for it.)
    get junk() { return h.faults().length; },
    get honest() { return x.hashes - x.junk; },
    // (Shares read in full: with the open copy of each coming back, two hashes each.)
    get read() { return Math.floor(x.honest / (back ? 2 : 1)); },
  };
  const hash = (header) => {
    x.t += ms;
    x.hashes += 1;
    return devShareHash(header);
  };
  // (The hash made anew, which a stem share is checked with: it costs one key set-up and
  // one hash, what a share in the open costs (C-885; pow.js, and qr_pow.test.js for the
  // time it takes with the addon). At the two set-ups and two hashes it took before,
  // 436 ms, a node handed shares as stems at this rate left half of them unread.)
  Object.defineProperty(hash, HASH_ANEW, { value: (header) => {
    x.t += ms;
    x.hashes += 1;
    x.anew += 1;
    return devShareHash(header);
  } });
  const h = await peerNode(clock, { name: 'h', random: relays, node: { shareHash: hash } });
  h.peers.now = () => x.t;
  // The peers it dialled and the peers that came, each from its own address group: the
  // shares come from the one kind, one peer after the other, and the others send nothing.
  const senders = [];
  let edge = null;
  for (let i = 0; i < dialled; i++) {
    const r = await rogue(h, { listen: true, via: `127.0.${60 + i}.1` });
    edge ??= r;
    if (sends === 'dialled') senders.push(r);
  }
  for (let i = 0; i < came; i++) {
    const r = await rogue(h, { from: `127.0.${20 + i}.1` });
    if (sends === 'came') senders.push(r);
  }
  const count = 128;
  const shares = [];
  for (let i = 0; i < count; i++) shares.push(strangerShare(clock));
  // A peer that sends junk: a share that does not show its work costs the node a hash to
  // tell. It is hung up on, comes again, and sends the next.
  // (Made on a node of its own, on the same chain, as the honest ones are.)
  const junkShare = () => {
    const s = devNode();
    const timeMs = s.node.tip.timeMs + 60_000n;
    return attackDagShare({ dag: s.node.dag, keys: walletKeys(), tier: shareTopTier(s.node.tip.bits), template: s.node.candidate({ timeMs, seats: [] }).template, timeMs }, 'work', 'unmet').wire;
  };
  let bad = junk ? await rogue(h, { from: '127.0.99.1' }) : null;
  let came2 = 1;
  let sent = 0;
  // (Read, kept for later, or not read at all: a stem with no time for it is not read.)
  const seen = () => x.hashes + h.peers.stats.kept + h.peers.stats.unread + h.peers.stats.stemsUnread;
  const send = async (r, wire) => {
    const before = seen();
    r.send(peerSay.relay('share', wire, stem && r !== bad));
    await settled(() => seen() > before, 'looked at');
  };
  x.t += 10_000;
  const start = x.t;
  for (let i = 0; i < count; i++) {
    // (A share comes every 352 ms; while the node checks, its clock runs on.)
    x.t = Math.max(x.t, start + Math.round(i * 90_000 / (rate * count)));
    await send(senders[i % senders.length], shares[i].wire);
    // (A stem that was passed on comes back in the open, from the peer it went to, while
    // the node holds it: that copy is checked anew, a second hash. C-893.)
    if (back) {
      const before = x.hashes;
      edge.send(peerSay.relay('share', shares[i].wire, false));
      await settled(() => x.hashes > before || h.peers.stats.kept + h.peers.stats.unread > 0, 'the open copy looked at');
    }
    // (While a share waits, kept, the node looks at it again in its own time, which the
    // test's clock does not move: it is given that time here.)
    if (x.read < i + 1) await pause(260);
    // (One junk share at a time: the next when the last has been told for junk. Its
    // sender is hung up on for it, and comes again: the test waits until the close has
    // reached it, so that the next is not sent on the connection that is gone.)
    if (junk && i % 4 === 0 && sent === x.junk) {
      if (sent > 0) {
        await settled(() => bad.closed !== null, 'hung up on');
        bad = await rogue(h, { from: '127.0.99.1' });
        came2 += 1;
      }
      await send(bad, junkShare());
      sent += 1;
    }
  }
  const took = x.t - start;
  // Shares came as fast as all the time for checks can read them, and the junk on top:
  // a few wait, kept. None waits long: ten seconds with nothing new, and all are read.
  const behind = count - x.read;
  for (let i = 0; i < 20 && x.read < count; i++) {
    x.t += 500;
    await pause(260);
  }
  assert.ok(behind <= 4, `${behind} waited when the last came, ${h.peers.stats.stemsUnread} stems were not read`);
  // Every honest share was read: none was left unread, from any peer.
  const unread = h.events.filter((e) => e.type === 'unread' && !e.key.startsWith('127.0.99.1:')).length;
  // (Those that came as stems and went on to an edge are held for their time; the rest
  // are in the share pool.)
  // (Every share is hashed anew, on the stem and in the open alike: C-898 item 1.)
  assert.deepEqual([x.honest, x.hashes - x.anew, unread, h.peers.stats.stemsUnread, h.node.shares.size + h.peers.stem.size, back ? h.peers.stem.size : 0, senders.map((r) => r.closed).filter((c) => c !== null)], [count * (back ? 2 : 1), 0, 0, 0, count, 0, []]);
  if (!junk) return;
  // The junk had the part of one connection among those that came, and nothing of what
  // was to spare: each new connection owes a check first. (With twelve others, about 22
  // ms of each second: one check in ten seconds.)
  const fair = Math.ceil((took / 1000) * (PEER.checkMsPerSec - PEER.checkOutboundMsPerSec) / (came + 1) / PEER.shareCheckMs) + 1;
  assert.ok(x.junk >= 1 && x.junk <= fair && came2 >= 2 && h.faults().every((f) => f === 'share:share_work'), `${x.junk} junk checks in ${took} ms (${fair} at most), ${came2} connections`);
}


// (C-883 item 3.) A node need not have peers of both kinds: one that only dials, as a
// miner's does, and one all of whose peers came. The time of the side that has no peer
// is not lost: the peers there are have all of it.
test('twice the honest rate of shares is read by a node all of whose peers came: from twelve of them, with junk on top (C-883 item 3)', async () => {
  await twice({ dialled: 0, came: 12, sends: 'came', junk: true });
});
test('twice the honest rate of shares is read from one peer that came, a node\'s only peer (C-883 item 3)', async () => {
  await twice({ dialled: 0, came: 1, sends: 'came', junk: false });
});
test('twice the honest rate of shares is read by a node with no peer that came: from the one peer it dialled (C-883 item 3)', async () => {
  await twice({ dialled: 1, came: 0, sends: 'dialled', junk: false });
});
test('twice the honest rate of shares is read by a node with no peer that came: from eight peers it dialled (C-883 item 3)', async () => {
  await twice({ dialled: 8, came: 0, sends: 'dialled', junk: false });
});
// (C-884 item 8.) And with junk on top where a node's one peer came: the junk comes on a
// connection of its own, beside it, and has half of that side's own time and nothing of
// what is lent.
test('twice the honest rate of shares is read from one peer that came, a node\'s only peer, with junk on top (C-884 item 8)', async () => {
  await twice({ dialled: 0, came: 1, sends: 'came', junk: true });
});

// (C-885, item 9 of C-884.) A node on the way a share's stem takes is handed shares as
// stems, by the peer whose edge it is: a peer that came. It reads twice the honest rate
// of those too, whether it has an edge to pass them on to or opens them itself: each is
// hashed anew, which costs what a share in the open costs.
test('twice the honest rate of shares is read by a node they are handed to as stems, which opens them (C-885)', async () => {
  await twice({ dialled: 0, came: 1, sends: 'came', junk: false, stem: true });
});
test('twice the honest rate of shares is read by a node they are handed to as stems, which passes them on to its edge (C-885)', async () => {
  await twice({ dialled: 1, came: 1, sends: 'came', junk: false, stem: true });
});

// (C-894 item 2.) The time for checks is sized from the measured cost of a share's check
// with a margin, so a check that takes longer than was measured still leaves twice the
// honest rate: on the stem route as in the open.
// (The two sides together give 684 ms a second, which is 240 ms a check at twice the
// rate. A node with peers on both sides keeps a little of each side back for its own
// peers, so the tests take 235.)
for (const ms of [235]) {
  test(`twice the honest rate of shares is read at ${ms} ms a check: by a node they are handed to as stems, which opens them (C-894 item 2)`, async () => {
    await twice({ dialled: 0, came: 1, sends: 'came', junk: false, stem: true, ms });
  });
  test(`twice the honest rate of shares is read at ${ms} ms a check: by a node they are handed to as stems, which passes them on (C-894 item 2)`, async () => {
    await twice({ dialled: 1, came: 1, sends: 'came', junk: false, stem: true, ms });
  });
  test(`twice the honest rate of shares is read at ${ms} ms a check: in the open, from twelve peers that came with junk on top (C-894 item 2)`, async () => {
    await twice({ dialled: 2, came: 12, sends: 'came', junk: true, ms });
  });
}
// And what the open copy of a held share costs (C-893, C-894 item 1) is counted: a node
// that every share of the network passes through as a stem, each coming back in the open
// while it is held, hashes each twice. At the honest rate it reads them all, both times.
// (At twice the rate that would be 1.34 seconds of hashing in each second: one thread
// does not have it. Such a node reads what its time gives, about the honest rate.)
test('the honest rate of shares is read twice over at 235 ms a check by a node that passes every one on as a stem and is sent each in the open while it holds it (C-894 item 2)', async () => {
  await twice({ dialled: 1, came: 1, sends: 'came', junk: false, stem: true, ms: 235, rate: 1, back: true });
});
