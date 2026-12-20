// Seats by id in a short-form block (C-1005, SY-28 A item 7): a block in short form names the
// shares it seats for the next block by their ids alone, as it names the shares it commits. A
// node finds each in what it holds (its share pool, the tip's seats) and asks the block's sender
// for the rest with the parts it asks for already (getParts, by place); the sender answers them
// from the block it sent. The whole form (a sync's `block`) still carries the seats whole.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerFrame, peerSay, shortBlock, peerPartsMost } from './qr/peer.js';
import { headerId } from './qr/block.js';
import { wireDecode } from './qr/wire.js';
import { shareTopTier, shareFloorTier } from './qr/share_dag.js';
import { walletKeys, honestDagShare, honestNodeBlock } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join, part, rogue, mark, thrownOut } from './qr_dev/peer_kit.js';

test.after(closePeers);

const blocks = (x) => x.events.filter((e) => e.type === 'block').map((e) => [e.ok, e.asked]);
const hexes = (list) => list.map((b) => b.toString('hex'));
const seatIds = (block) => hexes(block.seats.map((s) => headerId(s.header)));
// `count` shares for x's next block to seat, made on x's chain and given to x's node alone (no
// peer is told them). Returns them as made ({ wire, id }).
function sharesFor(x, count) {
  const timeMs = x.node.tip.timeMs + 60_000n;
  const made = x.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  const out = [];
  for (let i = 0; i < count; i++) {
    const s = honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
    assert.deepEqual(x.node.submitShare(s.wire), { ok: true, id: s.id });
    out.push(s);
  }
  return out;
}
// A block mined on x's chain and not given to it: what a peer of its own would tell.
function minedFor(x) {
  const timeMs = x.node.tip.timeMs + 90_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  return honestNodeBlock({ node: x.node, keys: x.keys, timeMs, pool: true, tier: shareTopTier(x.node.dag.bitsRule(x.node.tip, timeMs)) }).block;
}
const short = (x, block) => shortBlock(block, x.node.proofWire, x.node.height + 1, x.node.work + 1n);
// Two nodes on one chain, then apart: b is told a block of a's by a peer the test plays.
async function apart(clock) {
  const [a, b] = [await peerNode(clock), await peerNode(clock, { limits: { requestMs: 2000 } })];
  await join(a, b);
  a.fund(1);
  await settled(() => same(a, b), 'one chain');
  await part(a, b);
  return [a, b];
}

test('a node tells a block in short form with its seats by id: 48 bytes each, in the block\'s order, never whole', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  a.fund(1);
  const made = sharesFor(a, 3);
  const r = await rogue(a);
  const seating = a.mine();
  assert.deepEqual(seatIds(seating.block).sort(), hexes(made.map((s) => s.id)).sort());
  await settled(() => r.asked(T.compact).length === 1, 'told the block');
  const at = r.got.findIndex((m) => m.t === T.compact);
  const told = r.got[at];
  assert.equal(told.seats.length, 3);
  assert.ok(told.seats.every((s) => Buffer.isBuffer(s) && s.length === 48), 'each seat a 48-byte id');
  assert.deepEqual(hexes(told.seats), seatIds(seating.block));
  // On the wire: the frame the node sent is the short form, shorter than one with the seats
  // whole by each seat's whole form less its id's.
  const frame = r.frames[at];
  assert.ok(frame.equals(peerFrame(shortBlock(seating.block, a.node.proofWire, a.node.height, a.node.work))));
  const whole = peerFrame({ ...told, seats: seating.block.seats });
  const saved = seating.block.seats.reduce((n, s) => n + peerFrame(s).length - peerFrame(headerId(s.header)).length, 0);
  assert.equal(whole.length - frame.length, saved);
  assert.ok(saved > 3 * 500, `${saved}`);
  assert.deepEqual(a.faults(), []);
});

test('a node that holds a block\'s seats in its share pool puts the block together asking for nothing, and takes it', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  await join(a, b);
  a.fund(1);
  await settled(() => same(a, b), 'one chain');
  // The shares reach b's share pool (as shares told on their own do), and no peer is told them.
  for (const s of sharesFor(a, 2)) assert.deepEqual(b.node.submitShare(s.wire), { ok: true, id: s.id });
  b.events.length = 0;
  const seating = a.mine();
  assert.equal(seating.block.seats.length, 2);
  await settled(() => same(a, b), 'the seating block on b');
  assert.deepEqual(blocks(b), [[true, 0]]);
  assert.deepEqual(hexes(b.node.seatList().map((s) => headerId(s.header))), seatIds(seating.block));
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a node that lacks a seat asks the sender for exactly that seat\'s place, and takes the block: no fault on either side', async () => {
  const clock = newClock();
  // Between two honest nodes: b holds one of the two seats, and asks a for the other.
  {
    const [a, b] = [await peerNode(clock), await peerNode(clock)];
    await join(a, b);
    a.fund(1);
    await settled(() => same(a, b), 'one chain');
    const [held] = sharesFor(a, 2);
    assert.deepEqual(b.node.submitShare(held.wire), { ok: true, id: held.id });
    b.events.length = 0;
    const seating = a.mine();
    assert.equal(seating.block.seats.length, 2);
    await settled(() => same(a, b), 'the seating block on b');
    assert.deepEqual(blocks(b), [[true, 1]]);
    assert.deepEqual(hexes(b.node.seatList().map((s) => headerId(s.header))), seatIds(seating.block));
    assert.deepEqual([a.faults(), b.faults()], [[], []]);
  }
  // The same, told by a peer the test plays: what b asks, place by place.
  const [a, b] = await apart(clock);
  const shares = sharesFor(a, 3);
  for (const s of [shares[0], shares[2]]) assert.deepEqual(b.node.submitShare(s.wire), { ok: true, id: s.id });
  const block = minedFor(a);
  assert.equal(block.seats.length, 3);
  const id = headerId(block.header);
  const place = seatIds(block).indexOf(shares[1].id.toString('hex'));
  assert.ok(place >= 0);
  b.events.length = 0;
  const r = await rogue(b);
  r.send(short(a, block));
  await settled(() => r.asked(T.getParts).length === 1, 'asked for the seat');
  assert.deepEqual(r.asked(T.getParts), [peerSay.getParts(id, [], [], [place])]);
  // The answer is within what the asker allows for one seat (a share at its longest).
  const answer = peerSay.parts(id, [], [], [block.seats[place]]);
  assert.ok(peerFrame(answer).length <= peerPartsMost(0, 0, 0, 1));
  assert.equal(peerPartsMost(0, 0, 0, 1) - peerPartsMost(0, 0, 0), peerPartsMost(1, 0, 0) - peerPartsMost(0, 0, 0));
  r.send(answer);
  await settled(() => b.node.tip.id.equals(id), 'the block taken');
  assert.deepEqual(blocks(b), [[true, 1]]);
  assert.deepEqual(hexes(b.node.seatList().map((s) => headerId(s.header))), seatIds(block));
  assert.deepEqual([r.closed, b.faults()], [null, []]);
});

test('a seat answered with another share, out of order, or not as asked is no honest answer: its sender is hung up on and the node is untouched', async () => {
  const clock = newClock();
  const [a, b] = await apart(clock);
  sharesFor(a, 2);
  const block = minedFor(a);
  assert.equal(block.seats.length, 2);
  const id = headerId(block.header);
  // A share of the same chain that the block does not seat.
  const timeMs = a.node.tip.timeMs + 60_000n;
  const made = a.node.candidate({ timeMs, seats: [] });
  const other = honestDagShare({ dag: a.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }).wire;
  assert.equal(seatIds(block).includes(headerId(other.header).toString('hex')), false);
  const [s0, s1] = block.seats;
  const before = mark(b);
  const answers = [
    ['parts', [other, s1]],
    ['parts', [s0, other]],
    ['parts', [s1, s0]],
    ['unasked_parts', [s0]],
    ['unasked_parts', [s0, s1, other]],
    ['unasked_parts', []],
  ];
  for (const [reason, seats] of answers) {
    const r = await rogue(b);
    r.send(short(a, block));
    await settled(() => r.asked(T.getParts).length === 1, 'asked for the seats');
    assert.deepEqual(r.asked(T.getParts), [peerSay.getParts(id, [], [], [0, 1])]);
    r.send(peerSay.parts(id, [], [], seats));
    await thrownOut(b, r, reason, before);
  }
  // The seats in the place of the shares asked for: not what was asked.
  const swapped = await rogue(b);
  swapped.send(short(a, block));
  await settled(() => swapped.asked(T.getParts).length === 1, 'asked for the seats');
  swapped.send(peerSay.parts(id, [s0, s1], [], []));
  await thrownOut(b, swapped, 'unasked_parts', before);
  // Seats that were not asked for at all.
  const unasked = await rogue(b);
  unasked.send(peerSay.parts(id, [], [], [s0]));
  await thrownOut(b, unasked, 'unasked_parts', before);
  // Answered right, the block is taken.
  const good = await rogue(b);
  good.send(short(a, block));
  await settled(() => good.asked(T.getParts).length === 1, 'asked for the seats');
  good.send(peerSay.parts(id, [], [], [s0, s1]));
  await settled(() => b.node.tip.id.equals(id), 'the block taken');
  assert.deepEqual([good.closed, b.faults()], [null, ['parts', 'parts', 'parts', 'unasked_parts', 'unasked_parts', 'unasked_parts', 'unasked_parts', 'unasked_parts']]);
});

test('a node asked for seats gives each from the block it sent, by place, once and in order: any other asking is no honest one', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  a.fund(1);
  sharesFor(a, 2);
  const seating = a.mine();
  assert.equal(seating.block.seats.length, 2);
  const id = a.node.tip.id;
  const before = mark(a);
  for (const places of [[1, 0], [0, 0], [2], [0, 2]]) {
    const r = await rogue(a);
    r.send(peerSay.getParts(id, [], [], places));
    await thrownOut(a, r, 'shape', before);
    assert.equal(r.asked(T.parts).length + r.asked(T.chunk).length, 0);
  }
  const asker = await rogue(a);
  asker.send(peerSay.getParts(id, [], [], [1]));
  asker.send(peerSay.getParts(id, [], [], [0, 1]));
  asker.send(peerSay.getParts(Buffer.alloc(48, 9), [], [], [0]));
  await settled(() => asker.got.length === 4, 'answered');
  assert.deepEqual(asker.got.slice(1).map((m) => m.t), [T.parts, T.parts, T.gone]);
  assert.deepEqual(asker.got.slice(1, 3).map((m) => [m.shares.length, m.txs.length, hexes(m.seats.map((s) => headerId(s.header)))]), [[0, 0, seatIds(seating.block).slice(1)], [0, 0, seatIds(seating.block)]]);
  assert.equal(asker.closed, null);
});

test('a seat place the block has not is laid on the asker as a fault each time it is asked ("shape"), and nothing is made or sent for it', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  a.fund(1);
  sharesFor(a, 2);
  const seating = a.mine();
  assert.equal(seating.block.seats.length, 2);
  const id = a.node.tip.id;
  assert.deepEqual(a.faults(), []);
  const before = mark(a);
  // Each asking is in order and of no more places than a block has (it is shaped), and names
  // a seat the block has not: the asker, and no fault of the node's own, is what ends it.
  const askings = [[2], [0, 2], [1, 5]];
  for (const [n, places] of askings.entries()) {
    const r = await rogue(a);
    r.send(peerSay.getParts(id, [], [], places));
    await thrownOut(a, r, 'shape', before);
    assert.deepEqual(a.faults(), Array(n + 1).fill('shape'));
    assert.equal(r.asked(T.parts).length + r.asked(T.chunk).length, 0);
  }
  assert.deepEqual(a.events.filter((e) => e.type === 'error'), []);
  // The node still answers an honest asking.
  const asker = await rogue(a);
  asker.send(peerSay.getParts(id, [], [], [0, 1]));
  await settled(() => asker.asked(T.parts).length === 1, 'answered');
  assert.deepEqual(hexes(asker.asked(T.parts)[0].seats.map((s) => headerId(s.header))), seatIds(seating.block));
  assert.deepEqual([asker.closed, a.faults()], [null, Array(askings.length).fill('shape')]);
});

test('seat answers long enough to go in pieces are each the one asked for: two askings of one block that differ only in their seats are two answers, never one kept for both', async () => {
  const clock = newClock();
  const PIECE = 256;
  const a = await peerNode(clock, { limits: { chunkBytes: PIECE } });
  a.fund(1);
  sharesFor(a, 2);
  const seating = a.mine();
  const [s0, s1] = seating.block.seats;
  assert.equal(seating.block.seats.length, 2);
  const id = a.node.tip.id;
  const asker = await rogue(a);
  for (const [place, seat] of [[1, s1], [0, s0]]) {
    const want = peerFrame(peerSay.parts(id, [], [], [seat]));
    assert.ok(want.length > 2 * PIECE, `${want.length}`);
    const from = asker.got.length;
    asker.send(peerSay.getParts(id, [], [], [place]));
    const pieces = () => asker.got.slice(from).filter((m) => m.t === T.chunk);
    await settled(() => pieces().length > 0 && pieces().reduce((n, m) => n + m.bytes.length, 0) === pieces()[0].total, 'the answer in pieces');
    assert.deepEqual(asker.got.slice(from).map((m) => m.t), pieces().map(() => T.chunk));
    const got = Buffer.concat(pieces().map((m) => m.bytes));
    assert.deepEqual(hexes(wireDecode(got).seats.map((s) => headerId(s.header))), hexes([headerId(seat.header)]));
    assert.ok(got.equals(want), 'the bytes of the answer for that seat');
  }
  assert.deepEqual([asker.closed, a.faults()], [null, []]);
});
