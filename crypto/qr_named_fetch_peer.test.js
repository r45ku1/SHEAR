// The transactions a block names for the next one (R163), fetched by digest from the block's
// sender (owner ruling C-1003): a node that took a block from a peer and does not hold some of
// what the block names asks that peer for them (`getNamed`), by their places in the block's
// list. The peer answers (`named`) with each it holds in the open, in place order, and leaves
// out what it lacks. What comes is taken as a transaction told in the open is, and the node's
// child holds it. An answer no honest peer sends hangs the peer up; no one is kept out.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerFrame, peerSay, shortBlock, peerNamedMost } from './qr/peer.js';
import { blockBody, blockTxs, headerId, itemDigest } from './qr/block.js';
import { MAX_FRESH_BLOCK_BYTES } from './qr/params.js';
import { wireDecode } from './qr/wire.js';
import { shareTopTier } from './qr/share_dag.js';
import { honestNodeBlock, attackNodeBlock } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join, part, rogue, thrownOut, fromBare, peerTime, timeUntil } from './qr_dev/peer_kit.js';

test.after(closePeers);

const hex = (b) => b.toString('hex');
const digestOf = (x, tx) => hex(itemDigest(tx, x.node.ledger.book));
const item = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const holdsDigest = (x, d) => x.node.mempool.entries.some((e) => e.id === d);
// A block mined on `x`'s chain and not given to it.
function minedFor(x, more = {}) {
  const timeMs = x.node.tip.timeMs + 90_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  return honestNodeBlock({ node: x.node, keys: x.keys, timeMs, pool: true, tier: shareTopTier(x.node.dag.bitsRule(x.node.tip, timeMs)), ...more }).block;
}
// The digests of the spends a `named` answer carries, in its order.
const namedDigests = (x, msg) => msg.txs.map((w) => digestOf(x, blockTxs({ items: [w] }, x.node.proofFromWire)[0]));
// The `named` answer a rogue got: one frame, or its pieces put together. null: not all here.
function namedGot(r) {
  const [whole] = r.asked(T.named);
  if (whole) return whole;
  const pieces = r.asked(T.chunk);
  const got = pieces.reduce((n, c) => n + c.bytes.length, 0);
  if (pieces.length === 0 || got !== Number(pieces[0].total)) return null;
  const msg = wireDecode(Buffer.concat(pieces.map((c) => c.bytes)));
  assert.equal(msg.t, T.named);
  return msg;
}
// Everything the node sent the rogue before this has come: the node answers a ping in turn.
async function caughtUp(r) {
  const before = r.asked(T.pong).length;
  r.send({ t: T.ping });
  await settled(() => r.asked(T.pong).length === before + 1, 'the ping answered');
}
// A sync's helpers, as a rogue that has `x`'s chain gives it.
const tipOf = (x) => ({ t: T.tip, tip: x.node.tip.id, height: x.node.height, work: x.node.work });
const headersOf = (x, from) => ({ t: T.headers, from, headers: x.node.headers(from, x.node.height) });
const blockOf = (x, height) => peerFrame(peerSay.block(height, x.node.serve(height)));

test('a node that took a block naming a spend it never got fetches the spend from the block\'s sender, and its child holds it', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  await join(a, b);
  const coins = a.fund(1);
  await settled(() => same(a, b), 'one chain');
  const spend = a.spend(coins[0]);
  // Into a's mempool alone: the node-level call tells no peer.
  assert.deepEqual(a.node.submitTx(spend), { ok: true });
  const d = digestOf(a, spend);
  const naming = a.mine();
  assert.deepEqual(naming.next.map(hex), [d]);
  assert.equal(naming.txs.length, 0);
  await settled(() => same(a, b), 'the naming block at b');
  await settled(() => holdsDigest(b, d), 'the named spend fetched from a');
  const child = b.mine();
  assert.deepEqual(child.txs.map((tx) => digestOf(b, tx)), [d]);
  await settled(() => same(a, b), 'the child at a');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a named answer no honest peer sends: unasked, or a spend at no place asked, hangs the peer up with the exact reason', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock, { limits: { requestMs: 2000 } })];
  await join(n, h);
  const coins = h.fund(2);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const [one, two] = [h.spend(coins[0]), h.spend(coins[1])];
  assert.deepEqual(h.node.submitTx(one), { ok: true });
  const block = minedFor(h);
  const id = headerId(block.header);
  assert.deepEqual([block.txs.length, block.next.map(hex)], [0, [digestOf(h, one)]]);
  // The honest answer, sent when nothing was asked.
  const early = await rogue(n);
  early.send(peerSay.named(id, [item(h, one)]));
  await thrownOut(n, early, 'unasked_named');
  // The block from a peer: the node asks that peer for the spend it names. The answer carries
  // another spend in its place.
  const r = await rogue(n);
  r.send(shortBlock(block, h.node.proofWire, h.node.height + 1, h.node.work + 1n));
  await settled(() => r.asked(T.getNamed).length === 1, 'asked for the named spend');
  assert.ok(n.node.tip.id.equals(id));
  assert.deepEqual(r.asked(T.getNamed), [peerSay.getNamed(id, [0])]);
  r.send(peerSay.named(id, [item(h, two)]));
  await thrownOut(n, r, 'named');
  assert.equal(n.node.mempool.size, 0);
});

test('a sender that lacks one of two named spends leaves it out: the asker takes the one it got, no one is at fault, and its child holds it', async () => {
  const clock = newClock();
  const [m, s, b] = [await peerNode(clock), await peerNode(clock), await peerNode(clock)];
  await join(m, s);
  await join(s, b);
  const coins = m.fund(2);
  await settled(() => same(m, s) && same(s, b), 'one chain');
  await part(m, s);
  const [one, two] = [m.spend(coins[0]), m.spend(coins[1])];
  for (const tx of [one, two]) assert.deepEqual(m.node.submitTx(tx), { ok: true });
  const block = minedFor(m, { limit: m.node.ledger.blockBytesLimit() });
  assert.deepEqual(new Set(block.next.map(hex)), new Set([digestOf(m, one), digestOf(m, two)]));
  // s holds `one` only, and gives b the block.
  assert.deepEqual(s.node.submitTx(one), { ok: true });
  assert.equal(s.peers.acceptBlock(block).ok, true);
  await settled(() => same(s, b), 'the naming block at b');
  await settled(() => holdsDigest(b, digestOf(m, one)), 'the spend s holds fetched');
  assert.deepEqual(b.node.mempool.entries.map((e) => e.id), [digestOf(m, one)]);
  const child = b.mine();
  assert.deepEqual(child.txs.map((tx) => digestOf(b, tx)), [digestOf(m, one)]);
  await settled(() => same(s, b), 'the child at s');
  assert.deepEqual([s.faults(), b.faults()], [[], []]);
});

test('a node that syncs a chain from a peer, its new tip naming a spend it never got, fetches the spend from that peer, and its child holds it', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  // a's chain grows while b is not there: b takes it by a sync, block by block (extend).
  const coins = a.fund(1);
  const spend = a.spend(coins[0]);
  assert.deepEqual(a.node.submitTx(spend), { ok: true });
  const d = digestOf(a, spend);
  const naming = a.mine();
  assert.deepEqual(naming.next.map(hex), [d]);
  await join(b, a);
  await settled(() => same(a, b), 'the chain synced at b');
  assert.ok(b.events.some((e) => e.type === 'sync' && e.ok && e.mode === 'extend'), 'taken by a sync that extends');
  await settled(() => holdsDigest(b, d), 'the named spend fetched from a after the sync');
  const child = b.mine();
  assert.deepEqual(child.txs.map((tx) => digestOf(b, tx)), [d]);
  await settled(() => same(a, b), 'the child at a');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a block a node holds on a side branch is not its tip: the node asks the block\'s sender for none of what it names', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock)];
  await join(n, h);
  const coins = h.fund(1);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  // Two blocks on h's tip, neither given to h: one names nothing, and n takes it first; the
  // other, of the same work, names a spend n never got.
  const first = minedFor(h);
  assert.deepEqual(first.next, []);
  const spend = h.spend(coins[0]);
  assert.deepEqual(h.node.submitTx(spend), { ok: true });
  const d = digestOf(h, spend);
  const other = minedFor(h);
  assert.deepEqual(other.next.map(hex), [d]);
  assert.equal(n.peers.acceptBlock(first).ok, true);
  const r = await rogue(n);
  r.send(shortBlock(other, h.node.proofWire, n.node.height, n.node.work));
  await settled(() => n.events.some((e) => e.type === 'block' && e.key === r.key && e.ok), 'the other block held');
  // Held on a side branch: the chain n saw first stays.
  assert.ok(n.node.tip.id.equals(headerId(first.header)));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getNamed).length, holdsDigest(n, d), n.faults(), r.closed], [0, false, [], null]);
});

test('an ask for named spends at a place past the end of the block\'s list is no honest asking: the sender hangs the asker up for its shape', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  const coins = h.fund(1);
  const spend = h.spend(coins[0]);
  assert.deepEqual(h.node.submitTx(spend), { ok: true });
  const d = digestOf(h, spend);
  const naming = h.mine();
  const id = headerId(naming.block.header);
  assert.deepEqual(naming.next.map(hex), [d]);
  const r = await rogue(h);
  // The one place the list has: answered with the spend.
  r.send(peerSay.getNamed(id, [0]));
  await settled(() => r.asked(T.named).length === 1, 'answered');
  assert.deepEqual(namedDigests(h, r.asked(T.named)[0]), [d]);
  assert.deepEqual(h.faults(), []);
  // One past its end.
  r.send(peerSay.getNamed(id, [1]));
  await thrownOut(h, r, 'shape');
  assert.equal(r.asked(T.named).length, 1);
});

test('a peer of a sync that is asked for blocks still when the run\'s last block, its own, is taken is not asked for what that block names: one thing at a time, and no one is at fault', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock, { limits: { requestMs: 60_000 } })];
  await join(n, h);
  const coins = h.fund(1);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const base = n.node.height;
  // Two blocks n has not: the first names nothing, the second (the run's last) a spend n
  // never got.
  assert.deepEqual(h.mine().next, []);
  const spend = h.spend(coins[0]);
  assert.deepEqual(h.node.submitTx(spend), { ok: true });
  const d = digestOf(h, spend);
  const top = h.mine();
  assert.deepEqual(top.next.map(hex), [d]);
  // One block a stretch: two peers of the chain, each asked for one.
  n.peers.limits.maxBlocksAsk = 1;
  const pair = [];
  for (let i = 0; i < 2; i++) {
    const r = await rogue(n, { from: `127.0.${50 + i}.1` });
    r.send(tipOf(h));
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    pair.push(r);
  }
  for (const r of pair) r.send(headersOf(h, base + 1));
  await settled(() => pair.every((r) => r.asked(T.getBlocks).length === 1), 'each asked for a block');
  const askedFrom = (r) => r.asked(T.getBlocks).map((m) => [m.from, m.count]);
  const [low, high] = askedFrom(pair[0])[0][0] === base + 1 ? pair : [pair[1], pair[0]];
  assert.deepEqual([askedFrom(low), askedFrom(high)], [[[base + 1, 1]], [[base + 2, 1]]]);
  // The last block comes first. Its peer is free, and is asked for the block the other has
  // not brought yet.
  high.raw(blockOf(h, base + 2));
  await settled(() => high.asked(T.getBlocks).length === 2, 'the free peer asked for the other stretch');
  assert.deepEqual(askedFrom(high), [[base + 2, 1], [base + 1, 1]]);
  // The other brings it: the run is taken, its last block from `high`, which owes a block.
  low.raw(blockOf(h, base + 1));
  await settled(() => n.node.tip.id.equals(headerId(top.block.header)), 'the run taken');
  await caughtUp(high);
  await caughtUp(low);
  assert.deepEqual([high.asked(T.getNamed).length, low.asked(T.getNamed).length, holdsDigest(n, d)], [0, 0, false]);
  // The block `high` owes comes after the sync: not kept, and no fault.
  high.raw(blockOf(h, base + 1));
  await caughtUp(high);
  assert.deepEqual([n.faults(), high.closed, low.closed, n.node.height], [[], null, null, base + 2]);
});

test('a sender answers for named spends no more than a fresh block counts: past MAX_FRESH_BLOCK_BYTES the rest are left out, in place order, and no one is at fault', async () => {
  const clock = newClock();
  const s = await peerNode(clock);
  const coins = [];
  while (coins.length < 107) coins.push(...s.fund(Math.min(20, 107 - coins.length)));
  for (const c of coins) assert.deepEqual(s.node.submitTx(s.spend(c)), { ok: true });
  // Each spend counts the same: 106 fit in what a fresh block counts, 107 do not.
  const sizes = s.node.mempool.entries.map((e) => e.bytes);
  assert.deepEqual([sizes.length, new Set(sizes).size, Math.floor(MAX_FRESH_BLOCK_BYTES / sizes[0])], [107, 1, 106]);
  // A block that names all 107. An honest miner names no more than its block's room holds:
  // the list is the one field off the rule (a list may name that many: no fault of the block).
  const all = s.node.mempool.entries.map((e) => Buffer.from(e.id, 'hex'));
  let honestCount = null;
  const longer = (honest) => {
    honestCount = honest.length;
    return [...honest, ...all.filter((x) => !honest.some((y) => y.equals(x)))];
  };
  const timeMs = s.node.tip.timeMs + 90_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  const { block } = attackNodeBlock({ node: s.node, keys: s.keys, timeMs, pool: true, tier: shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs)) }, 'next', longer);
  assert.ok(honestCount < 106, `an honest list names ${honestCount}`);
  assert.equal(block.next.length, 107);
  assert.equal(s.peers.acceptBlock(block).ok, true);
  // Asked for every place: the first 106 come, in place order, and the last is left out.
  const r = await rogue(s);
  r.send(peerSay.getNamed(headerId(block.header), block.next.map((_, i) => i)));
  await settled(() => namedGot(r) !== null, 'answered');
  assert.deepEqual(namedDigests(s, namedGot(r)), block.next.slice(0, 106).map(hex));
  assert.deepEqual([s.faults(), r.closed], [[], null]);
});

test('a node that holds a named spend only on its stem answers a getNamed without it: what it holds on its stem shows in no answer, until the spend is in the open at its embargo', async () => {
  const clock = newClock();
  // h's peer layer reads a clock the test moves: its stem's embargo ends only when the test
  // moves the clock to it, so the ask below comes while the embargo runs, whatever the load.
  const time = peerTime();
  // Its draws are fixed (0.5): an epoch that passes stems on, not one that opens them (one in
  // five with a random draw), and an embargo of about 700 ms on that clock.
  const h = await peerNode(clock, { time, random: () => 0.5, limits: { embargoMeanMs: 1_000, embargoMaxMs: 2_000 } });
  const [coin] = h.fund(1);
  const m = await peerNode(clock);
  await join(m, h);
  await settled(() => same(m, h), 'one chain');
  await part(m, h);
  // The spend is in m's mempool alone; the block m mines on it names it.
  const spend = h.spend(coin);
  assert.deepEqual(m.node.submitTx(spend), { ok: true });
  const d = digestOf(m, spend);
  const naming = m.mine();
  const id = headerId(naming.block.header);
  assert.deepEqual(naming.next.map(hex), [d]);
  // h takes the block from a peer that holds the spend nowhere, so it still lacks it.
  await fromBare(h, naming.block, m.node.height, m.node.work);
  assert.ok(h.node.tip.id.equals(id));
  assert.equal(holdsDigest(h, d), false);
  // Then the spend reaches h on the stem: h holds it there, and passes it on to its one edge.
  const edge = await rogue(h, { listen: true });
  const asker = await rogue(h);
  const giver = await rogue(h);
  giver.send(peerSay.relay('tx', item(h, spend), true));
  await settled(() => edge.asked(T.tx).filter((msg) => msg.stem).length === 1, 'held and passed on');
  assert.deepEqual([h.peers.stem.size, holdsDigest(h, d)], [1, false]);
  const [held] = h.peers.stem.values();
  assert.ok(held.timer !== null && held.timer.at > time.ms, 'its embargo runs');
  // Asked for the place in the list, h answers as a node that never saw the spend.
  asker.send(peerSay.getNamed(id, [0]));
  await settled(() => asker.asked(T.named).length === 1, 'answered');
  assert.deepEqual(namedDigests(h, asker.asked(T.named)[0]), []);
  assert.deepEqual([h.peers.stem.size, holdsDigest(h, d), h.faults()], [1, false, []]);
  // At its embargo the spend is opened: in the mempool, and so in the answer.
  await timeUntil(time, () => holdsDigest(h, d), 2_000, async () => {}, 'the spend opened at its embargo');
  assert.equal(h.peers.stem.size, 0);
  asker.send(peerSay.getNamed(id, [0]));
  await settled(() => asker.asked(T.named).length === 2, 'answered again');
  assert.deepEqual(namedDigests(h, asker.asked(T.named)[1]), [d]);
  assert.deepEqual([asker.closed, h.faults(), m.faults()], [null, [], []]);
});

// n on h's chain and apart from it, and a block on h's tip, not given to h, that names one
// spend n never got (h holds it).
async function namingApart(nLimits = {}) {
  const clock = newClock();
  const [h, n] = [await peerNode(clock), await peerNode(clock, { limits: { requestMs: 2000, ...nLimits } })];
  await join(n, h);
  const coins = h.fund(1);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const spend = h.spend(coins[0]);
  assert.deepEqual(h.node.submitTx(spend), { ok: true });
  const block = minedFor(h);
  const d = digestOf(h, spend);
  assert.deepEqual(block.next.map(hex), [d]);
  return { h, n, spend, d, block, id: headerId(block.header) };
}
// A rogue that tells x.n the block in short form: n takes it, and asks the rogue for the spend.
async function toldNaming(x) {
  const r = await rogue(x.n);
  r.send(shortBlock(x.block, x.h.node.proofWire, x.h.node.height + 1, x.h.node.work + 1n));
  return r;
}

test('named spends that come in pieces are taken: a node fetches three spends past a piece\'s length from an honest peer, holds all three, and no one is at fault', async () => {
  const clock = newClock();
  const PIECE = 4096;
  const [h, n] = [await peerNode(clock, { limits: { chunkBytes: PIECE } }), await peerNode(clock, { limits: { chunkBytes: PIECE } })];
  await join(n, h);
  const coins = h.fund(3);
  await settled(() => same(n, h), 'one chain');
  // Into h's mempool alone: the node-level call tells no peer.
  const spends = coins.map((c) => h.spend(c));
  for (const tx of spends) assert.deepEqual(h.node.submitTx(tx), { ok: true });
  const byDigest = new Map(spends.map((tx) => [digestOf(h, tx), tx]));
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() });
  assert.deepEqual(new Set(naming.next.map(hex)), new Set(byDigest.keys()));
  // h's answer, in place order, is longer than a piece: it comes in pieces.
  const answer = peerFrame(peerSay.named(headerId(naming.block.header), naming.next.map((d) => item(h, byDigest.get(hex(d))))));
  assert.ok(answer.length > 2 * PIECE, `${answer.length}`);
  await settled(() => [...byDigest.keys()].every((d) => holdsDigest(n, d)), 'the three named spends fetched');
  assert.deepEqual([n.faults(), h.faults()], [[], []]);
  assert.deepEqual([n.peers.list().some((p) => p.key === h.key), h.peers.list().some((p) => p.key === n.key)], [true, true]);
});

test('a peer that no longer has the block answers a getNamed with gone: no fault, and the asker stays connected', async () => {
  const x = await namingApart();
  const r = await toldNaming(x);
  await settled(() => r.asked(T.getNamed).length === 1, 'asked for the named spend');
  assert.deepEqual(r.asked(T.getNamed), [peerSay.getNamed(x.id, [0])]);
  r.send({ t: T.gone, what: T.getNamed });
  r.send({ t: T.ping });
  await settled(() => r.closed !== null || r.asked(T.pong).length === 1, 'the gone read');
  assert.deepEqual([r.closed, x.n.faults(), holdsDigest(x.n, x.d)], [null, [], false]);
  assert.ok(x.n.node.tip.id.equals(x.id));
});

test('a node asked for named spends of a block it does not have answers gone: no fault on either side', async () => {
  const x = await namingApart();
  // h has not the block it did not take: asked for what that block names, it answers gone.
  const r = await rogue(x.h);
  r.send(peerSay.getNamed(x.id, [0]));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.gone), r.asked(T.named).length, r.closed, x.h.faults()], [[{ t: T.gone, what: T.getNamed }], 0, null, []]);
});

test('a named answer in pieces that names more than the asking allows is no honest answer: its sender goes at the first piece (chunk)', async () => {
  const PIECE = 4096;
  const x = await namingApart({ chunkBytes: PIECE });
  const r = await toldNaming(x);
  await settled(() => r.asked(T.getNamed).length === 1, 'asked for the named spend');
  // The asking allows one spend at the most a fresh block may count, with what is around it.
  const most = peerNamedMost(1);
  assert.ok(most + 1 > PIECE && most + 1 <= x.n.peers.limits.maxMessage, 'the bound is the asking\'s, not the message\'s');
  r.send({ t: T.chunk, total: most + 1, at: 0, bytes: Buffer.alloc(PIECE) });
  await thrownOut(x.n, r, 'chunk');
  assert.equal(x.n.peers.joining, 0);
});

test('a node with no room for even a piece of the answer does not ask for what a block names: no one is at fault', async () => {
  const PIECE = 4096;
  const x = await namingApart({ chunkBytes: PIECE });
  x.n.peers.limits.joinBytes = PIECE - 1;
  const r = await toldNaming(x);
  await settled(() => x.n.node.tip.id.equals(x.id), 'the block taken');
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getNamed).length, holdsDigest(x.n, x.d), r.closed, x.n.faults()], [0, false, null, []]);
});

test('a named answer from a link with no time left for checks is read all the same: the asker holds the spend it asked for, where a spend told unasked on that link is left unread', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  // n keeps 1 byte at most of what it has no time to read: a spend is more.
  const n = await peerNode(clock, { limits: { unreadKeepBytes: 1 } });
  // Each proof n checks takes 100 ms on its peer layer's clock.
  n.peers.now = () => Date.now() + 100 * n.calls.n;
  await join(n, h);
  const coins = h.fund(3);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const [one, two, three] = coins.map((c) => h.spend(c));
  assert.deepEqual(h.node.submitTx(one), { ok: true });
  const block = minedFor(h);
  const id = headerId(block.header);
  const d = digestOf(h, one);
  assert.deepEqual(block.next.map(hex), [d]);
  const unreadTx = () => n.events.filter((e) => e.type === 'unread' && e.what === 'tx');
  // A peer tells n the block, and n asks it for the spend the block names.
  const r = await rogue(n);
  r.send(shortBlock(block, h.node.proofWire, h.node.height + 1, h.node.work + 1n));
  await settled(() => r.asked(T.getNamed).length === 1, 'asked for the named spend');
  // A spend it tells in the open is read from its own part of the time: 100 ms.
  r.send(peerSay.relay('tx', item(h, two), false));
  await settled(() => holdsDigest(n, digestOf(h, two)), 'the open spend read');
  // From now on n has 1 ms a second for checks, none of it for the peers it dials (it has
  // none): r's part is spent, the side has nothing to spare, and nothing is lent. A spend r
  // tells unasked is not read, and is more than n keeps: it is left unread.
  Object.assign(n.peers.limits, { checkMsPerSec: 1, checkOutboundMsPerSec: 0 });
  r.send(peerSay.relay('tx', item(h, three), false));
  await settled(() => unreadTx().length === 1, 'the unasked spend left unread');
  assert.equal(holdsDigest(n, digestOf(h, three)), false);
  // The spend n asked for is read all the same.
  r.send(peerSay.named(id, [item(h, one)]));
  await settled(() => holdsDigest(n, d) || unreadTx().length > 1, 'the named spend read, or left unread');
  assert.deepEqual([holdsDigest(n, d), unreadTx().length, r.closed, n.faults()], [true, 1, null, []]);
});
