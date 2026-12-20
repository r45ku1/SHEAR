// What a peer holds in the open, asked for when a link is new (Owner rule C-1264: every
// transaction is seen by the network well before its first confirmation). A transaction is
// told to the peers there are when it comes into the open, and a block's sender gives what
// the block names (getNamed). Neither reaches a node that connects, or comes back, after the
// telling and before any block names it: a pool that makes the blocks and has just started
// again would name nothing, and what waits would wait on. So a node asks each peer, when it
// is level with it, for what that peer holds in the open (`getHeld`), naming what it holds
// itself; the answer (`held`) is the rest, best rate first, one frame at a time (or one
// transaction alone, when that is longer), asked for again while an answer brings something,
// and no more than a fresh block counts on one link in all. Nothing on a stem is ever in an
// answer. An asking after an empty answer, or an answer no honest peer sends, hangs the peer
// up; no one is kept out.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerSay, peerMessageShaped, peerFrame, peerHeldMost, shortBlock } from './qr/peer.js';
import { blockBody, blockTxs, headerId, itemDigest, MAX_NEXT_ITEMS } from './qr/block.js';
import { MAX_FRESH_BLOCK_BYTES } from './qr/params.js';
import { wireDecode } from './qr/wire.js';
import { shareTopTier } from './qr/share_dag.js';
import { QCLAIM_KIND } from './qr/dins.js';
import { honestQClaim, honestNodeBlock } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join, part, rogue, thrownOut, peerTime, timeUntil, mark } from './qr_dev/peer_kit.js';

test.after(closePeers);

const hex = (b) => b.toString('hex');
const digestOf = (x, tx) => hex(itemDigest(tx, x.node.ledger.book));
const item = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const holdsDigest = (x, d) => x.node.mempool.entries.some((e) => e.id === d);
const heldDigests = (x, msg) => msg.txs.map((w) => digestOf(x, blockTxs({ items: [w] }, x.node.proofFromWire)[0]));

test('the two messages are 19 and 20, shaped, and the version of the protocol is 3', () => {
  assert.deepEqual([T.getHeld, T.held, PEER.version], [19, 20, 3]);
  assert.equal(peerMessageShaped(peerSay.getHeld([])), true);
  assert.equal(peerMessageShaped(peerSay.getHeld([Buffer.alloc(48)])), true);
  assert.equal(peerMessageShaped(peerSay.getHeld([Buffer.alloc(47)])), false);
  assert.equal(peerMessageShaped(peerSay.getHeld(Array.from({ length: MAX_NEXT_ITEMS + 1 }, () => Buffer.alloc(48)))), false);
  assert.equal(peerMessageShaped(peerSay.held([])), true);
});

test('a node that connects after a spend was told holds it before any block: it asks its new peer for what that peer holds in the open', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  const coins = a.fund(1);
  const spend = a.spend(coins[0]);
  assert.deepEqual(a.node.submitTx(spend), { ok: true });
  const d = digestOf(a, spend);
  const height = a.node.height;
  // b is new: it takes a's chain, and then what a holds, with no block in between.
  const b = await peerNode(clock);
  await join(b, a);
  await settled(() => same(a, b), 'one chain');
  await settled(() => holdsDigest(b, d), 'the spend a held, at b');
  assert.equal(a.node.height, height, 'no block was made');
  // b makes the next block and names the spend; the one after holds it.
  assert.deepEqual(b.mine().next.map(hex), [d]);
  assert.deepEqual(b.mine().txs.map((tx) => digestOf(b, tx)), [d]);
  await settled(() => same(a, b), 'the blocks at a');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a peer that comes back holds what was told while it was away, and what it was given while away goes the other way', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  await join(b, a);
  const coins = a.fund(2);
  await settled(() => same(a, b), 'one chain');
  await part(b, a);
  const [one, two] = [a.spend(coins[0]), a.spend(coins[1])];
  assert.deepEqual(a.node.submitTx(one), { ok: true });
  assert.deepEqual(b.node.submitTx(two), { ok: true });
  await join(b, a);
  await settled(() => holdsDigest(b, digestOf(a, one)) && holdsDigest(a, digestOf(a, two)), 'each holds the other\'s');
  assert.deepEqual([a.node.mempool.size, b.node.mempool.size], [2, 2]);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('an answer leaves out what the asker names; an asking after the empty answer hangs the asker up (held_twice)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  const coins = h.fund(2);
  const [one, two] = [h.spend(coins[0]), h.spend(coins[1])];
  assert.deepEqual(h.node.submitTx(one), { ok: true });
  assert.deepEqual(h.node.submitTx(two), { ok: true });
  const r = await rogue(h);
  r.send(peerSay.getHeld([itemDigest(one, h.node.ledger.book)]));
  await settled(() => r.asked(T.held).length === 1, 'answered');
  assert.deepEqual(heldDigests(h, r.asked(T.held)[0]), [digestOf(h, two)]);
  assert.deepEqual(h.faults(), []);
  // Asked again (an answer with something in it is asked after again): nothing more.
  r.send(peerSay.getHeld([itemDigest(one, h.node.ledger.book), itemDigest(two, h.node.ledger.book)]));
  await settled(() => r.asked(T.held).length === 2, 'answered again');
  assert.deepEqual(heldDigests(h, r.asked(T.held)[1]), []);
  assert.deepEqual(h.faults(), []);
  // After the empty answer, an asking is a fault.
  r.send(peerSay.getHeld([]));
  await thrownOut(h, r, 'held_twice');
  assert.equal(r.asked(T.held).length, 2);
  // Another link of the same peer is answered: no one is kept out.
  const again = await rogue(h);
  again.send(peerSay.getHeld([]));
  await settled(() => again.asked(T.held).length === 1, 'answered on a new link');
  assert.deepEqual(heldDigests(h, again.asked(T.held)[0]).sort(), [digestOf(h, one), digestOf(h, two)].sort());
});

test('a held answer no honest peer sends: unasked, or carrying what the asker said it holds, hangs the peer up with the exact reason', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock, { limits: { requestMs: 2000 } })];
  await join(n, h);
  const coins = h.fund(2);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const [one, two] = [h.spend(coins[0]), h.spend(coins[1])];
  assert.deepEqual(n.node.submitTx(one), { ok: true });
  // The node asks a peer it dialled that is level with it, once, at its greeting.
  const level = { listen: true, answerHeld: false, hello: { tip: n.node.tip.id, height: n.node.height, work: n.node.work } };
  const r = await rogue(n, level);
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  assert.deepEqual(r.asked(T.getHeld), [peerSay.getHeld([itemDigest(one, n.node.ledger.book)])]);
  r.send(peerSay.held([item(h, one)]));
  await thrownOut(n, r, 'held');
  // Unasked: an answer on a link whose asking has ended.
  const s = await rogue(n, level);
  await settled(() => s.asked(T.getHeld).length === 1, 'asked');
  s.send(peerSay.held([item(h, two)]));
  await settled(() => holdsDigest(n, digestOf(h, two)), 'the spend it lacked is taken');
  // An answer with something in it is asked after again, naming what it brought.
  await settled(() => s.asked(T.getHeld).length === 2, 'asked again');
  assert.deepEqual(s.asked(T.getHeld)[1].have.map(hex).sort(), [digestOf(n, one), digestOf(h, two)].sort());
  s.send(peerSay.held([]));
  await caughtUp(s);
  assert.equal(s.asked(T.getHeld).length, 2, 'the empty answer ends it');
  s.send(peerSay.held([]));
  await thrownOut(n, s, 'unasked_held');
});

// ---- more of the same rule: claims, the stem, the bounds, and when a node asks -------------

// A claim of one freshly credited share of x's miner, to x's own wallet: built, not sent.
function claimOf(x, fee = 1n) {
  while (x.miner.credits.length < 1) x.miner.mine({ pool: true });
  x.miner.settle();
  const [share] = x.miner.credits.splice(0, 1);
  return honestQClaim({ ledger: x.node.ledger, shares: [share], addr: x.keys.address(0).addr, fee }).tx;
}
// A rogue that x dials, its tip x's own: x is level with it at the greeting. It leaves a
// getHeld to the test (answers it, or not).
const level = (x) => ({ listen: true, answerHeld: false, hello: { tip: x.node.tip.id, height: x.node.height, work: x.node.work } });
const tipOf = (x) => ({ t: T.tip, tip: x.node.tip.id, height: x.node.height, work: x.node.work });
const headersOf = (x, from) => ({ t: T.headers, from, headers: x.node.headers(from, x.node.height) });
const blockOf = (x, height) => peerFrame(peerSay.block(height, x.node.serve(height)));
// A block mined on x's chain and not given to it.
function minedFor(x) {
  const timeMs = x.node.tip.timeMs + 90_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  return honestNodeBlock({ node: x.node, keys: x.keys, timeMs, pool: true, tier: shareTopTier(x.node.dag.bitsRule(x.node.tip, timeMs)) }).block;
}
// Everything the node sent the rogue before this has come: the node answers a ping in turn.
async function caughtUp(r) {
  const before = r.asked(T.pong).length;
  r.send({ t: T.ping });
  await settled(() => r.asked(T.pong).length === before + 1, 'the ping answered');
}
// The `held` answer a rogue got: one frame, or its pieces put together. null: not all here.
function heldGot(r) {
  const [whole] = r.asked(T.held);
  if (whole) return whole;
  const pieces = r.asked(T.chunk);
  const got = pieces.reduce((n, c) => n + c.bytes.length, 0);
  if (pieces.length === 0 || got !== Number(pieces[0].total)) return null;
  const msg = wireDecode(Buffer.concat(pieces.map((c) => c.bytes)));
  assert.equal(msg.t, T.held);
  return msg;
}

test('a claim is carried too: a node that connects after a claim was held holds it before any block, names it in its next block, and the one after holds it', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  const claim = claimOf(a);
  assert.equal(claim.kind, QCLAIM_KIND);
  // Into a's mempool alone: the node-level call tells no peer, and no block names it.
  assert.deepEqual(a.node.submitTx(claim), { ok: true });
  const d = digestOf(a, claim);
  const height = a.node.height;
  const b = await peerNode(clock);
  await join(b, a);
  await settled(() => same(a, b), 'one chain');
  await settled(() => holdsDigest(b, d), 'the claim a held, at b');
  assert.equal(a.node.height, height, 'no block was made');
  assert.deepEqual(b.mine().next.map(hex), [d]);
  assert.deepEqual(b.mine().txs.map((tx) => digestOf(b, tx)), [d]);
  await settled(() => same(a, b), 'the blocks at a');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a node that holds a spend only on its stem answers a getHeld without it: what it holds on its stem shows in no answer, until the spend is in the open at its embargo', async () => {
  const clock = newClock();
  // h's peer layer reads a clock the test moves: the embargo ends only when the test moves
  // the clock to it. Its draws are fixed (0.5): an epoch that passes stems on, and an
  // embargo of about 700 ms on that clock.
  const time = peerTime();
  const h = await peerNode(clock, { time, random: () => 0.5, limits: { embargoMeanMs: 1_000, embargoMaxMs: 2_000 } });
  const [coin] = h.fund(1);
  const spend = h.spend(coin);
  const d = digestOf(h, spend);
  // (The edge h dials is at genesis, not level with h: h asks it nothing.)
  const edge = await rogue(h, { listen: true });
  const giver = await rogue(h);
  giver.send(peerSay.relay('tx', item(h, spend), true));
  await settled(() => edge.asked(T.tx).filter((msg) => msg.stem).length === 1, 'held and passed on');
  assert.deepEqual([h.peers.stem.size, holdsDigest(h, d)], [1, false]);
  const [held] = h.peers.stem.values();
  assert.ok(held.timer !== null && held.timer.at > time.ms, 'its embargo runs');
  const asker = await rogue(h);
  asker.send(peerSay.getHeld([]));
  await settled(() => asker.asked(T.held).length === 1, 'answered');
  assert.deepEqual(heldDigests(h, asker.asked(T.held)[0]), []);
  assert.deepEqual([h.peers.stem.size, holdsDigest(h, d), h.faults()], [1, false, []]);
  // At its embargo the spend is opened: in the mempool, and so in the answer (on a new link:
  // one asking a link).
  await timeUntil(time, () => holdsDigest(h, d), 2_000, async () => {}, 'the spend opened at its embargo');
  assert.equal(h.peers.stem.size, 0);
  const later = await rogue(h);
  later.send(peerSay.getHeld([]));
  await settled(() => later.asked(T.held).length === 1, 'answered on a new link');
  assert.deepEqual(heldDigests(h, later.asked(T.held)[0]), [d]);
  assert.deepEqual([asker.closed, later.closed, edge.closed, giver.closed, h.faults()], [null, null, null, null, []]);
});

test('a node that holds a spend only on its stem does not name it in the getHeld it sends: the digests it names are of its mempool alone', async () => {
  const clock = newClock();
  const time = peerTime();
  const n = await peerNode(clock, { time, random: () => 0.5, limits: { embargoMeanMs: 1_000, embargoMaxMs: 2_000 } });
  const coins = n.fund(2);
  const [open, own] = [n.spend(coins[0]), n.spend(coins[1])];
  assert.deepEqual(n.node.submitTx(open), { ok: true });
  // Its own spend, through its peer layer: on its stem.
  assert.equal(n.peers.submitTx(own).ok, true);
  const [dOpen, dOwn] = [digestOf(n, open), digestOf(n, own)];
  assert.deepEqual([n.peers.stem.size, holdsDigest(n, dOwn), holdsDigest(n, dOpen)], [1, false, true]);
  const r = await rogue(n, level(n));
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  assert.deepEqual(r.asked(T.getHeld)[0].have.map(hex), [dOpen]);
  r.send(peerSay.held([]));
  await caughtUp(r);
  const [held] = n.peers.stem.values();
  assert.ok(held.timer === null || held.timer.at > time.ms, 'its embargo has not ended');
  assert.deepEqual([n.peers.stem.size, holdsDigest(n, dOwn), r.closed, n.faults()], [1, false, null, []]);
});

test('answers to getHeld on one link count no more than a fresh block: one frame each, best rate first, past MAX_FRESH_BLOCK_BYTES the rest left out, and no one is at fault', async () => {
  const clock = newClock();
  const s = await peerNode(clock);
  const coins = [];
  while (coins.length < 107) coins.push(...s.fund(Math.min(20, 107 - coins.length)));
  // Each fee another (100 to 206, in no order): the rate order is the fee order.
  const spends = coins.map((c, i) => s.spend(c, 100n + BigInt((i * 37) % 107)));
  for (const tx of spends) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  // Each spend counts the same: 106 fit in what a fresh block counts, 107 do not.
  const sizes = s.node.mempool.entries.map((e) => e.bytes);
  assert.deepEqual([sizes.length, new Set(sizes).size, Math.floor(MAX_FRESH_BLOCK_BYTES / sizes[0])], [107, 1, 106]);
  const order = s.node.mempool.byRate();
  // Asked round after round, naming what each round brought (as an honest asker does):
  // each answer is one frame, and they end with an empty one.
  const r = await rogue(s);
  const got = [];
  for (let round = 1; ; round += 1) {
    r.send(peerSay.getHeld(got.map((d) => Buffer.from(d, 'hex'))));
    await settled(() => r.asked(T.held).length === round, `answer ${round}`);
    const these = heldDigests(s, r.asked(T.held)[round - 1]);
    if (these.length === 0) break;
    got.push(...these);
    assert.ok(round < 200, 'the rounds end');
  }
  assert.equal(r.asked(T.chunk).length, 0, 'no answer came in pieces');
  assert.ok(r.frames.every((f) => f.length <= s.peers.limits.chunkBytes + 1024));
  assert.deepEqual(got, order.slice(0, 106).map((e) => e.id));
  const bytes = order.slice(0, 106).reduce((n, e) => n + e.bytes, 0);
  assert.ok(bytes <= MAX_FRESH_BLOCK_BYTES && got.length <= MAX_NEXT_ITEMS, `${bytes} bytes, ${got.length} items`);
  // Left out: the spend of least rate, the first, of fee 100.
  assert.equal(order[106].id, digestOf(s, spends[0]));
  // The link has had all a fresh block counts: the next asking is a fault.
  assert.deepEqual([r.closed, s.faults()], [null, []]);
  r.send(peerSay.getHeld(got.map((d) => Buffer.from(d, 'hex'))));
  await thrownOut(s, r, 'held_twice');
});

test('a transaction longer than one frame comes alone in pieces, a round each: a node that connects holds the three spends its peer held, and no one is at fault', async () => {
  const clock = newClock();
  const PIECE = 4096;
  const h = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  const coins = h.fund(3);
  const spends = coins.map((c) => h.spend(c));
  for (const tx of spends) assert.deepEqual(h.node.submitTx(tx), { ok: true });
  const height = h.node.height;
  // Each spend is longer than a piece: an answer holds one, in pieces (a rogue that asks sees
  // them), and the next round the next.
  assert.ok(peerFrame(peerSay.held([item(h, spends[0])])).length > 2 * PIECE);
  const r = await rogue(h);
  r.send(peerSay.getHeld([]));
  await settled(() => heldGot(r) !== null, 'answered in pieces');
  assert.ok(r.asked(T.chunk).length > 2 && r.asked(T.held).length === 0);
  const first = heldDigests(h, heldGot(r));
  assert.deepEqual(first, [h.node.mempool.byRate()[0].id]);
  // An honest node puts the pieces together and takes all three.
  const n = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  await join(n, h);
  await settled(() => same(n, h), 'one chain');
  await settled(() => spends.every((tx) => holdsDigest(n, digestOf(h, tx))), 'the three spends at n', 5_000);
  assert.equal(h.node.height, height, 'no block was made');
  assert.deepEqual([n.faults(), h.faults(), r.closed], [[], [], null]);
  assert.deepEqual([n.peers.list().some((p) => p.key === h.key), h.peers.list().some((p) => p.key === n.key)], [true, true]);
});

test('a node does not ask a dialled peer whose tip is another: it asks once the peer tells it a tip that is its own, and never twice on one link', async () => {
  const clock = newClock();
  const n = await peerNode(clock);
  n.mine();
  n.mine();
  // The peer says it is at genesis.
  const r = await rogue(n, { listen: true, answerHeld: false });
  await caughtUp(r);
  assert.equal(r.asked(T.getHeld).length, 0);
  r.send(tipOf(n));
  await settled(() => r.asked(T.getHeld).length === 1, 'asked once level');
  r.send(peerSay.held([]));
  // A new block, told to the peer, and the peer level again: no second asking on the link.
  n.mine();
  await settled(() => r.asked(T.compact).length === 1, 'the block told');
  r.send(tipOf(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [1, null, []]);
});

test('a node that syncs from a dialled peer asks it nothing before the sync, asks once the sync has made it level, and not again after the next block', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock)];
  await join(n, h);
  h.mine();
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const base = n.node.height;
  h.mine();
  // The peer n dials has h's chain, one block on: more work than n's.
  const r = await rogue(n, { listen: true, answerHeld: false, hello: { tip: h.node.tip.id, height: h.node.height, work: h.node.work } });
  await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
  r.send(headersOf(h, base + 1));
  await settled(() => r.asked(T.getBlocks).length === 1, 'asked for the block');
  assert.equal(r.asked(T.getHeld).length, 0);
  r.raw(blockOf(h, base + 1));
  await settled(() => n.node.tip.id.equals(h.node.tip.id), 'synced');
  await settled(() => r.asked(T.getHeld).length === 1, 'asked once synced');
  r.send(peerSay.held([]));
  n.mine();
  await settled(() => r.asked(T.compact).length === 1, 'the block told');
  r.send(tipOf(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [1, null, []]);
});

test('a node that syncs a chain whose tip names a spend it lacks still asks its peer for the rest of what the peer holds in the open', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  const coins = a.fund(2);
  const [one, two] = coins.map((c) => a.spend(c));
  assert.deepEqual(a.node.submitTx(one), { ok: true });
  const naming = a.mine();
  assert.deepEqual(naming.next.map(hex), [digestOf(a, one)]);
  // Held after a's tip was made: named by no block.
  assert.deepEqual(a.node.submitTx(two), { ok: true });
  const height = a.node.height;
  const b = await peerNode(clock);
  await join(b, a);
  await settled(() => same(a, b), 'one chain');
  await settled(() => holdsDigest(b, digestOf(a, one)), 'the named spend at b');
  await settled(() => holdsDigest(b, digestOf(a, two)), 'the spend no block names, at b', 5_000);
  assert.equal(a.node.height, height, 'no block was made');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a peer that came in is not asked unless it asks first; when it asks, it is asked back exactly once on that link', async () => {
  const clock = newClock();
  const n = await peerNode(clock);
  const [coin] = n.fund(1);
  const spend = n.spend(coin);
  assert.deepEqual(n.node.submitTx(spend), { ok: true });
  const d = digestOf(n, spend);
  const r = await rogue(n, { answerHeld: false, hello: { tip: n.node.tip.id, height: n.node.height, work: n.node.work } });
  await caughtUp(r);
  r.send(tipOf(n));
  await caughtUp(r);
  assert.equal(r.asked(T.getHeld).length, 0);
  r.send(peerSay.getHeld([]));
  await settled(() => r.asked(T.held).length === 1 && r.asked(T.getHeld).length === 1, 'answered, and asked back');
  assert.deepEqual(heldDigests(n, r.asked(T.held)[0]), [d]);
  assert.deepEqual(r.asked(T.getHeld)[0].have.map(hex), [d]);
  r.send(peerSay.held([]));
  n.mine();
  await settled(() => r.asked(T.compact).length === 1, 'the block told');
  r.send(tipOf(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [1, null, []]);
});

test('a peer that came in and asked while its tip was another is asked back once it tells a tip that is the node\'s own', async () => {
  const clock = newClock();
  const n = await peerNode(clock);
  n.mine();
  // The peer says it is at genesis.
  const r = await rogue(n, { answerHeld: false });
  r.send(peerSay.getHeld([]));
  await settled(() => r.asked(T.held).length === 1, 'answered');
  await caughtUp(r);
  assert.equal(r.asked(T.getHeld).length, 0);
  r.send(tipOf(n));
  await settled(() => r.asked(T.getHeld).length === 1, 'asked back once level');
  r.send(peerSay.held([]));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [1, null, []]);
});

test('a dialled peer that never answers getHeld is closed at the request time limit (no_held), and nothing else is harmed', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock, { limits: { requestMs: 2000 } })];
  await join(n, h);
  h.mine();
  await settled(() => same(n, h), 'one chain');
  const before = mark(n);
  const r = await rogue(n, level(n));
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  await thrownOut(n, r, 'no_held', before);
  // The honest peer stays, and the chain goes on with it.
  assert.deepEqual([n.peers.list().some((p) => p.key === h.key), h.faults()], [true, []]);
  h.mine();
  await settled(() => same(n, h), 'the next block at n');
  // The same peer on a new link is asked again: no one is kept out.
  const again = await rogue(n, level(n));
  await settled(() => again.asked(T.getHeld).length === 1, 'asked on a new link');
  again.send(peerSay.held([]));
  await caughtUp(again);
  assert.deepEqual([again.closed, n.faults(), h.faults()], [null, ['no_held'], []]);
});

test('gone in answer to a getHeld is no fault: that round is over, the node asks again, and no time limit is laid on it', async () => {
  const clock = newClock();
  const n = await peerNode(clock, { limits: { requestMs: 2000 } });
  n.mine();
  const r = await rogue(n, level(n));
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  r.send({ t: T.gone, what: T.getHeld });
  // The round is over with no fault; the node asks again (the peer said nothing of what it
  // holds), and an empty answer ends it.
  await settled(() => r.asked(T.getHeld).length === 2, 'asked again');
  r.send(peerSay.held([]));
  await caughtUp(r);
  assert.deepEqual([r.closed, n.faults()], [null, []]);
  // A peer asked after it, that does not answer, is closed at the limit: by then r's asking
  // would have been judged, and it is not.
  const s = await rogue(n, level(n));
  await settled(() => s.asked(T.getHeld).length === 1, 'the other asked');
  await thrownOut(n, s, 'no_held');
  await caughtUp(r);
  assert.deepEqual([r.closed, r.asked(T.getHeld).length, n.faults()], [null, 2, ['no_held']]);
});

test('a held answer that carries one transaction twice is no honest answer: the peer is hung up on (held), and the node takes neither', async () => {
  const clock = newClock();
  const n = await peerNode(clock);
  const [coin] = n.fund(1);
  const spend = n.spend(coin);
  const before = mark(n);
  const r = await rogue(n, level(n));
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  r.send(peerSay.held([item(n, spend), item(n, spend)]));
  await thrownOut(n, r, 'held', before);
  assert.equal(holdsDigest(n, digestOf(n, spend)), false);
});

test('a node with no room for even a piece of the answer does not ask, also when it looks again; with room again it asks at its next look, once', async () => {
  const clock = newClock();
  const PIECE = 4096;
  const n = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  n.mine();
  const room = n.peers.limits.joinBytes;
  n.peers.limits.joinBytes = PIECE - 1;
  const r = await rogue(n, level(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [0, null, []]);
  // The peer tells its tip (the node's own): the node looks again, and still has no room.
  r.send(tipOf(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [0, null, []]);
  // Room again. The peer tells a new block in short form, as an honest peer does: n takes
  // it, looks again, and asks.
  n.peers.limits.joinBytes = room;
  const block = minedFor(n);
  r.send(shortBlock(block, n.node.proofWire, n.node.height + 1, n.node.work + 1n));
  await settled(() => n.node.tip.id.equals(headerId(block.header)), 'the block taken');
  await settled(() => r.asked(T.getHeld).length === 1, 'asked at the next look');
  r.send(peerSay.held([]));
  // Its next looks ask no more on the link.
  r.send(tipOf(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getHeld).length, r.closed, n.faults()], [1, null, []]);
});

test('an answer is chosen once for its asking: made again for each piece (none kept), it is made of the same transactions, and the asker holds all with no one at fault (PROT P1-1)', async () => {
  const clock = newClock();
  const PIECE = 4096;
  const h = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  const coins = h.fund(3);
  const spends = coins.map((c, i) => h.spend(c, 100n + BigInt(i)));
  for (const tx of spends) assert.deepEqual(h.node.submitTx(tx), { ok: true });
  // No answer is kept while its pieces go (no room), so each piece is made again; and the
  // mempool reads in another order each time it is read for an answer after the first.
  h.peers.serveCache.put = () => false;
  const byRate = h.node.mempool.byRate.bind(h.node.mempool);
  let reads = 0;
  h.node.mempool.byRate = () => {
    reads += 1;
    const all = byRate();
    return reads % 2 === 0 ? all.reverse() : all;
  };
  const n = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  await join(n, h);
  await settled(() => same(n, h), 'one chain');
  await settled(() => spends.every((tx) => holdsDigest(n, digestOf(h, tx))), 'the three spends at n', 10_000);
  assert.ok(reads > 1);
  assert.deepEqual([n.faults(), h.faults()], [[], []]);
  assert.deepEqual([n.peers.list().some((p) => p.key === h.key), h.peers.list().some((p) => p.key === n.key)], [true, true]);
});

test('a peer that holds more than one frame gives it in rounds of one frame each, and an honest node that connects asks round after round and holds it all (PROT P2-1, P2-2)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  const coins = [];
  while (coins.length < 70) coins.push(...h.fund(Math.min(20, 70 - coins.length)));
  const spends = coins.map((c) => h.spend(c));
  for (const tx of spends) assert.deepEqual(h.node.submitTx(tx), { ok: true });
  const all = h.node.mempool.entries.reduce((n, e) => n + e.bytes, 0);
  assert.ok(all > h.peers.limits.chunkBytes, `${all} bytes wait at h: more than a frame`);
  // A rogue that asks once gets one frame, not all: the next round is its to ask for.
  const r = await rogue(h);
  r.send(peerSay.getHeld([]));
  await settled(() => r.asked(T.held).length === 1, 'answered');
  const first = heldDigests(h, r.asked(T.held)[0]);
  assert.ok(first.length > 0 && first.length < spends.length, `${first.length} in the first round`);
  assert.equal(r.asked(T.chunk).length, 0);
  // An honest node asks round after round and ends with all of them.
  const n = await peerNode(clock);
  await join(n, h);
  await settled(() => same(n, h), 'one chain');
  await settled(() => spends.every((tx) => holdsDigest(n, digestOf(h, tx))), 'the 70 spends at n', 20_000);
  assert.deepEqual([n.faults(), h.faults()], [[], []]);
});

test('an answer longer than one frame with more than one transaction in it hangs the peer up (held), and nothing of it is taken', async () => {
  const clock = newClock();
  const PIECE = 4096;
  const h = await peerNode(clock);
  const coins = h.fund(2);
  const spends = coins.map((c) => h.spend(c));
  const n = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  await join(n, h);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const r = await rogue(n, { listen: true, answerHeld: false, hello: { tip: n.node.tip.id, height: n.node.height, work: n.node.work } });
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  const wire = peerFrame(peerSay.held(spends.map((tx) => item(h, tx))));
  assert.ok(wire.length > 2 * PIECE);
  const before = mark(n);
  for (let at = 0; at < wire.length; at += PIECE) r.send({ t: T.chunk, total: wire.length, at, bytes: wire.subarray(at, at + PIECE) });
  await thrownOut(n, r, 'held', before);
  assert.equal(n.node.mempool.size, 0);
});
