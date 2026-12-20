// How a node takes a chain from more than one peer at once, how long a message may be, and
// what becomes of a short-form block a node passes over (crypto/qr/peer.js; QR-DESIGN section
// 34; C-861 item 5, C-864 item 4).
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerFrame, peerSay, peerChunks, peerBlockMost, shortBlock } from './qr/peer.js';
import { MAX_FRESH_BLOCK_BYTES, DELIVERY_CT_BYTES } from './qr/params.js';
import { blockBody, headerId, MAX_NEXT_ITEMS } from './qr/block.js';
import { wireDecode } from './qr/wire.js';
import { MAX_BLOCK_SHARES, shareTopTier } from './qr/share_dag.js';
import { honestNodeBlock, attackServed } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, part, rogue, fromBare, peerTime, timeTo, timeUntil, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const relays = () => 0.5;
const tipOf = (x) => ({ t: T.tip, tip: x.node.tip.id, height: x.node.height, work: x.node.work });
const asks = (r) => r.asked(T.getHeaders).length;

const blockOf = (x, height) => peerFrame(peerSay.block(height, x.node.serve(height)));
const headersOf = (x, from) => ({ t: T.headers, from, headers: x.node.headers(from, x.node.height) });
const blockAsks = (r) => r.asked(T.getBlocks);
// Answer what the rogue was last asked for, as the honest node would.
const give = (r, x) => {
  const { from, count } = blockAsks(r).at(-1);
  for (let h = from; h < from + count; h++) r.raw(blockOf(x, h));
};
// For a node whose peer layer reads a clock the test moves (kit peerTime): what these rogues
// were asked for headers is answered with `x`'s, until nothing more is asked, and all of it is
// read by the node. Rogues whose sockets the test holds back (`held`) are not waited on.
function answering(x, rs, held = new Set()) {
  const answered = new Map();
  return async () => {
    for (;;) {
      await readAll(rs.filter((r) => !held.has(r)));
      let sent = 0;
      for (const r of rs) {
        for (let k = answered.get(r) ?? 0; k < asks(r); k++, sent++) r.send(headersOf(x, 1));
        answered.set(r, asks(r));
      }
      if (sent === 0) return;
    }
  };
}
// The peer object and the place in its sync of the node's peer that is this rogue.
const syncPlace = (x, r) => [...(x.peers.sync?.asks ?? [])].find(([p]) => p.key.endsWith(`:${r.port}`)) ?? [null, null];

test('a peer that gives a sync nothing does not hold it up: headers and blocks are asked of more than one peer at once, and what one does not bring another does', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  // An answer has 60 seconds here: a sync that waited for one would not end in this test.
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  const quick = (what) => settled(() => same(n, h), what, 10_000);

  // Three peers, of three address groups, name the chain's tip: each is asked for its
  // headers, at once. None answers.
  const silent = [];
  for (let i = 0; i < 3; i++) {
    const r = await rogue(n, { from: `127.0.${20 + i}.1` });
    r.send(tipOf(h));
    silent.push(r);
  }
  await settled(() => silent.every((r) => asks(r) === 1), 'all three asked for headers');
  // (And one names a block of its own at a height the chain has, and no work to speak of:
  // it is not on the chain, and is asked for nothing.)
  const stranger = await rogue(n, { from: '127.0.29.1' });
  stranger.send({ t: T.tip, tip: Buffer.alloc(48, 7), height: 5, work: 0n });
  // A node that has the chain is dialled: it is asked too, and the chain is taken from it.
  await join(n, h);
  await quick('the chain, with three peers silent');
  assert.deepEqual([n.faults(), silent.map((r) => r.closed), silent.map((r) => blockAsks(r).length)], [[], [null, null, null], [0, 0, 0]]);
  assert.deepEqual([asks(stranger), blockAsks(stranger).length, stranger.closed], [0, 0, null]);
  // Headers that come when the node waits for them no more are not read: no fault, though
  // these are no headers at all.
  silent[0].send({ t: T.headers, from: 7, headers: [Buffer.alloc(128)] });
  await pause(100);
  assert.deepEqual([n.faults(), silent[0].closed], [[], null]);

  // Blocks. The honest node is away and mines on. Three peers of new groups name the new
  // tip and give its headers: the first to give them is asked for the first blocks, and
  // the others (whose headers are not read; they named a tip that is on that chain) for
  // the next. None sends a block.
  await part(n, h);
  for (let i = 0; i < 12; i++) h.mine();
  const base = n.node.height;
  const still = [];
  for (let i = 0; i < 3; i++) {
    const r = await rogue(n, { from: `127.0.${30 + i}.1` });
    r.send(tipOf(h));
    await settled(() => asks(r) === 1, 'asked for headers');
    still.push(r);
  }
  for (const r of still) r.send(headersOf(h, base + 1));
  await settled(() => still.every((r) => blockAsks(r).length === 1), 'each asked for blocks');
  assert.deepEqual(still.map((r) => [blockAsks(r)[0].from, blockAsks(r)[0].count]), [[base + 1, 3], [base + 4, 3], [base + 7, 3]]);
  // The honest node comes back. It named a tip on the chain the sync is taking, so it is
  // asked for blocks with no more ado: the last stretch, and then each stretch another
  // peer has not brought.
  await join(n, h);
  await quick('the chain, with three peers that send no block');
  assert.deepEqual([n.faults(), still.map((r) => r.closed), still.map((r) => blockAsks(r).length)], [[], [null, null, null], [1, 1, 1]]);
  // The blocks those peers were asked for come now, when the sync is over: not kept, and
  // no fault.
  for (const r of still) give(r, h);
  await pause(150);
  assert.deepEqual([n.faults(), still.map((r) => r.closed), same(n, h)], [[], [null, null, null], true]);
});

test('blocks a peer gives that do not hold are that peer\'s alone: it is hung up on and charged for their check, and the sync goes on; a peer that has the blocks no more is asked no more', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 9; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  // (The node's clock is the test's, so that a check takes a time the test knows.)
  let skew = 0;
  n.peers.now = () => Date.now() + skew;
  const syncChain = n.node.syncChain.bind(n.node);
  const checks = [];
  n.node.syncChain = (...x) => {
    const r = syncChain(...x);
    checks.push([r.ok, x[2].take]);
    if (!r.ok) skew += 3000;
    return r;
  };
  // A peer gives the headers and is asked for the first three blocks. A second peer names
  // the same tip: it is on that chain, and is asked for the next three.
  const bad = await rogue(n, { from: '127.0.40.1' });
  bad.send(tipOf(h));
  await settled(() => asks(bad) === 1, 'asked for headers');
  bad.send(headersOf(h, 1));
  await settled(() => blockAsks(bad).length === 1, 'asked for blocks');
  const good = await rogue(n, { listen: true });
  good.send(tipOf(h));
  await settled(() => blockAsks(good).length === 1, 'the second peer asked');
  assert.deepEqual([blockAsks(good)[0].from, blockAsks(good)[0].count, asks(good), checks], [4, 3, 0, []]);
  // The first peer sends a block that is not the one the header names (the second, as the
  // first), and then the true second and third. What it gave is checked by itself and does
  // not hold: it is hung up on, and the check is charged (a connection that comes now
  // begins with that much time to make up).
  bad.raw(peerFrame(peerSay.block(1, h.node.serve(2))));
  for (const height of [2, 3]) bad.raw(blockOf(h, height));
  await settled(() => bad.closed !== null, 'hung up on');
  assert.equal(n.faults().length, 1);
  assert.match(n.faults()[0], /^sync:/);
  assert.deepEqual([n.node.height, checks, good.closed], [0, [[false, 3]], null]);
  const { cur } = n.peers.checkTime.cost;
  assert.ok(cur >= 3000 && cur < 3100, `${cur} ms`);
  // (More than may be spent on checks at once: the peers that came have no time left now.)
  assert.ok(cur > n.peers.limits.checkBurstMs);
  // It comes again at once, from the same address, and names the tip: it is a peer, and is
  // on the chain. But it has given this sync nothing, and there is no time for a check of
  // what it may send (its own, or spare time of the peers that came), so it is not asked.
  // When the time has been made up, it is asked: for the three blocks that did not hold,
  // before any that were never asked for.
  const next = await rogue(n, { from: '127.0.40.1' });
  next.send(tipOf(h));
  await pause(100);
  assert.deepEqual([blockAsks(next).length, asks(next), next.closed], [0, 0, null]);
  await settled(() => blockAsks(next).length === 1, 'asked when it has time');
  assert.deepEqual([blockAsks(next)[0].from, blockAsks(next)[0].count, blockAsks(good).length], [1, 3, 1]);
  // It brings them, and they are taken; it is asked for the last three. The second peer
  // brings its three, and is asked for those too; and brings them.
  give(next, h);
  await settled(() => n.node.height === 3 && blockAsks(next).length === 2, 'taken, and asked on');
  give(good, h);
  await settled(() => n.node.height === 6 && blockAsks(good).length === 2, 'taken, and asked on');
  assert.deepEqual([blockAsks(next)[1].from, blockAsks(good)[1].from], [7, 7]);
  give(good, h);
  await settled(() => same(n, h), 'the chain', 10_000);
  // Every block of the chain was checked once in the checks that held, and no fault more.
  assert.deepEqual([checks.slice(1).every(([ok]) => ok), checks.slice(1).reduce((sum, [, take]) => sum + take, 0), n.faults().length], [true, 9, 1]);

  // A peer that has the blocks no more. The honest node is away and mines on; a peer names
  // its tip, gives the headers, and says `gone` when asked for blocks. That is no fault. It
  // is asked no more in this sync, nor after it while its tip is the same.
  for (let i = 0; i < 4; i++) h.mine();
  const base = n.node.height;
  const lost = await rogue(n, { from: '127.0.41.1' });
  lost.send(tipOf(h));
  await settled(() => asks(lost) === 1, 'asked for headers');
  lost.send(headersOf(h, base + 1));
  await settled(() => blockAsks(lost).length === 1, 'asked for blocks');
  lost.send({ t: T.gone, what: T.getBlocks });
  await settled(() => n.peers.sync === null, 'the sync ends: no one else has the chain');
  await pause(100);
  assert.deepEqual([asks(lost), blockAsks(lost).length, lost.closed, n.faults().length], [1, 1, null, 1]);
  await join(n, h);
  await settled(() => same(n, h), 'the chain', 10_000);
  assert.deepEqual([asks(lost), blockAsks(lost).length, lost.closed, n.faults().length], [1, 1, null, 1]);
});

test('what one peer of a sync does not bring is asked of another: after it went, after it had the blocks no more, and while much waits its turn', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 9; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  const onChain = async (from) => {
    const r = await rogue(n, { from });
    r.send(tipOf(h));
    await settled(() => blockAsks(r).length === 1, 'asked for blocks');
    return r;
  };
  const left = async (r) => {
    r.socket.destroy();
    await settled(() => !n.peers.list().some((p) => p.key.startsWith(r.at)), 'left');
  };
  // A dialled peer gives the headers and is asked for the first stretch.
  const lead = await rogue(n, { listen: true });
  lead.send(tipOf(h));
  await settled(() => asks(lead) === 1, 'asked for headers');
  lead.send(headersOf(h, 1));
  await settled(() => blockAsks(lead).length === 1, 'asked for blocks');
  // While more waits than may, no stretch but the one the node needs next is asked for (and
  // what a peer is being asked for counts as waiting, by the bytes it was asked for): a
  // second peer on the chain is asked for that same stretch.
  n.peers.limits.syncAheadBytes = PEER.askBytes - 1;
  const twin = Object.assign(await onChain('127.0.60.1'), { at: '127.0.60.1' });
  assert.deepEqual([blockAsks(twin)[0].from, blockAsks(twin)[0].count], [1, 3]);
  n.peers.limits.syncAheadBytes = PEER.syncAheadBytes;
  // Two more are asked for the second and the third stretch. The one asked for the third
  // goes; then the other says it has the blocks no more.
  const lost = await onChain('127.0.61.1');
  const went = Object.assign(await onChain('127.0.62.1'), { at: '127.0.62.1' });
  assert.deepEqual([blockAsks(lost)[0].from, blockAsks(went)[0].from], [4, 7]);
  await left(went);
  lost.send({ t: T.gone, what: T.getBlocks });
  // The first brings its stretch, and is asked for each of those in turn, the lower first.
  for (const [turn, from] of [1, 4, 7].entries()) {
    await settled(() => blockAsks(lead).length === turn + 1, 'asked on');
    assert.deepEqual([blockAsks(lead)[turn].from, blockAsks(lead)[turn].count], [from, 3]);
    if (from !== 7) give(lead, h);
  }
  await settled(() => n.node.height === 6, 'six blocks taken');
  // One more peer on the chain. There is nothing new to ask it for: it is asked for the
  // stretch the first is on, not for the blocks the second peer was asked for at the start
  // and has still not sent (they have been taken since).
  const late = Object.assign(await onChain('127.0.63.1'), { at: '127.0.63.1' });
  assert.deepEqual([blockAsks(late)[0].from, blockAsks(late)[0].count], [7, 3]);
  await left(late);
  // Now every peer that could bring the rest goes. The sync ends where it is: the blocks
  // taken stay taken. The peer that had the blocks no more is still there, and names more
  // work than the node has; it is left alone while its tip is the same.
  await left(twin);
  lead.socket.destroy();
  await settled(() => n.peers.sync === null, 'the sync has ended');
  await pause(150);
  assert.deepEqual([n.node.height, asks(lost), blockAsks(lost).length, lost.closed, n.faults()], [6, 0, 1, null, []]);
  // A node that has the chain is dialled, and the rest is taken from it; that peer is asked
  // nothing in this sync either.
  await join(n, h);
  await settled(() => same(n, h), 'the chain', 10_000);
  assert.deepEqual([asks(lost), blockAsks(lost).length, lost.closed, n.faults()], [0, 1, null, []]);
});

test('the block a sync needs next has room before the blocks further on: one that has none is let go, with no fault, and asked for again', async () => {
  const clock = newClock();
  // (Eight pieces a block, as before R163 and SY-15 A made a block longer: 874 bytes now,
  // 801 and its seats list and its template's seatRoot, where 104-byte pieces would make nine.)
  const PIECE = 112;
  const h = await peerNode(clock);
  for (let i = 0; i < 6; i++) h.mine();
  const pieces = (height) => [...peerChunks(blockOf(h, height), PIECE)];
  const long = Math.max(blockOf(h, 1).length, blockOf(h, 4).length);
  const most = (height) => blockOf(h, height).length - wireDecode(pieces(height).at(-1)).bytes.length;
  assert.ok(pieces(1).length > 3 && pieces(4).length > 3);
  // Two peers are asked for a stretch each: the first three blocks, and the next three.
  // The node may hold one and a half such blocks in pieces.
  const scene = async () => {
    const n = await peerNode(clock, { limits: { requestMs: 60_000, chunkBytes: PIECE } });
    n.peers.limits.maxBlocksAsk = 3;
    const first = await rogue(n, { listen: true });
    first.send(tipOf(h));
    await settled(() => asks(first) === 1, 'asked for headers');
    first.send(headersOf(h, 1));
    await settled(() => blockAsks(first).length === 1, 'asked for blocks');
    const second = await rogue(n, { from: '127.0.70.1' });
    second.send(tipOf(h));
    await settled(() => blockAsks(second).length === 1, 'the second asked');
    assert.deepEqual([blockAsks(first)[0].from, blockAsks(second)[0].from], [1, 4]);
    n.peers.limits.joinBytes = Math.floor(1.5 * long);
    const dropped = () => n.events.filter((e) => e.type === 'join_dropped').map((e) => [e.key.startsWith('127.0.70.1'), e.kind]);
    // Whatever either is asked for from here on, it brings (in pieces), to the end.
    const done = new Map([[first, 1], [second, 1]]);
    const finish = async () => {
      for (let turn = 0; turn < 400 && !same(n, h); turn++) {
        for (const r of [first, second]) {
          for (; done.get(r) < blockAsks(r).length; done.set(r, done.get(r) + 1)) {
            const { from, count } = blockAsks(r)[done.get(r)];
            for (let height = from; height < from + count; height++) for (const f of pieces(height)) r.raw(f);
          }
        }
        await pause(25);
      }
      assert.ok(same(n, h), 'the chain');
      await pause(80);
      assert.deepEqual([n.faults(), first.closed, second.closed, n.peers.joining], [[], null, null, 0]);
    };
    return { n, first, second, dropped, finish };
  };

  // The second peer sends the fourth block, all but its last piece. Then the first block
  // comes, and has no room beside it: the fourth is let go (it is further on), and the first
  // is taken whole.
  const a = await scene();
  for (const f of pieces(4).slice(0, -1)) a.second.raw(f);
  await settled(() => a.n.peers.joining === most(4), 'held');
  for (const f of pieces(1)) a.first.raw(f);
  await settled(() => a.dropped().length === 1 && a.n.peers.joining === 0, 'let go');
  assert.deepEqual([a.dropped(), a.n.faults(), a.second.closed], [[[true, 'block']], [], null]);
  // The rest of the fourth block comes and is not kept; the fifth and the sixth, of the
  // same answer, come and are. No fault. The fourth is asked for again.
  a.second.raw(pieces(4).at(-1));
  for (const height of [5, 6]) for (const f of pieces(height)) a.second.raw(f);
  await settled(() => blockAsks(a.second).length === 2, 'asked again');
  assert.deepEqual([blockAsks(a.second)[1].from, blockAsks(a.second)[1].count, a.n.faults(), a.second.closed], [4, 1, [], null]);
  for (const height of [2, 3]) for (const f of pieces(height)) a.first.raw(f);
  await a.finish();
  assert.equal(a.dropped().length, 1);

  // The other way about: the block needed next is there in part when one further on comes
  // and has no room. It is the one further on that is let go, and the first stays held.
  const b = await scene();
  for (const f of pieces(1).slice(0, -1)) b.first.raw(f);
  await settled(() => b.n.peers.joining === most(1), 'held');
  for (const f of pieces(4)) b.second.raw(f);
  await settled(() => b.dropped().length === 1, 'let go');
  await pause(80);
  assert.deepEqual([b.dropped(), b.n.peers.joining, b.n.faults()], [[[true, 'block']], most(1), []]);
  b.first.raw(pieces(1).at(-1));
  for (const height of [2, 3]) for (const f of pieces(height)) b.first.raw(f);
  for (const height of [5, 6]) for (const f of pieces(height)) b.second.raw(f);
  await b.finish();
  assert.equal(b.dropped().length, 1);
});

test('the peers a node dialled come first in a sync: each is asked for headers, and of the peers that came only so many at a time', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 9; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  assert.equal(PEER.syncPeers, 4);
  // Six peers come and name the tip: four are asked for headers, two are not.
  const came = [];
  for (let i = 0; i < 6; i++) {
    const r = await rogue(n, { from: `127.0.${50 + i}.1` });
    r.send(tipOf(h));
    came.push(r);
  }
  await settled(() => came.filter((r) => asks(r) === 1).length === 4, 'four asked');
  await pause(100);
  assert.deepEqual(came.map(asks), [1, 1, 1, 1, 0, 0]);
  // Two peers the node dials name it too: both are asked, though no more of those that
  // came would be.
  const own = [];
  for (let i = 0; i < 2; i++) {
    const r = await rogue(n, { listen: true });
    r.send(tipOf(h));
    own.push(r);
  }
  await settled(() => own.every((r) => asks(r) === 1), 'both dialled peers asked');
  assert.deepEqual(came.map(asks), [1, 1, 1, 1, 0, 0]);
  // A dialled peer gives the headers. Three peers are on that chain and are asked nothing:
  // that one, and the two that came and were not asked for headers (they came before it).
  // Each is asked for a stretch of the blocks, the dialled one for the first.
  const [lead, fifth, sixth] = [own[0], came[4], came[5]];
  lead.send(headersOf(h, 1));
  await settled(() => [lead, fifth, sixth].every((r) => blockAsks(r).length === 1), 'three asked for blocks');
  assert.deepEqual([lead, fifth, sixth].map((r) => [blockAsks(r)[0].from, blockAsks(r)[0].count]), [[1, 3], [4, 3], [7, 3]]);
  // It brings its blocks, and is asked for each stretch the others have not brought, the
  // one asked for longest ago first, to the end.
  for (let turn = 0; turn < 3; turn++) {
    assert.equal(blockAsks(lead).length, turn + 1);
    give(lead, h);
    await settled(() => n.node.height === 3 * (turn + 1) && (turn === 2 || blockAsks(lead).length === turn + 2), 'taken, and asked on');
  }
  await settled(() => same(n, h), 'the chain');
  assert.deepEqual(blockAsks(lead).map((a) => [a.from, a.count]), [[1, 3], [4, 3], [7, 3]]);
  assert.deepEqual([n.faults(), [...came, ...own].map((r) => r.closed)], [[], [null, null, null, null, null, null, null, null]]);
});

test('no message is longer than the largest block is as a peer sends it: 48 MiB and what the wire form adds', () => {
  // A transaction counts one whole ciphertext at the least, so a block of 48 MiB has no more
  // transactions than this; no block has more shares, no block names a longer list for the
  // next (R163, MAX_NEXT_ITEMS: 53 bytes a digest on the wire), and no block names more seats
  // than a block may commit (SY-15 A: MAX_BLOCK_SHARES, each a share whole). What is around a
  // block is 1,035 bytes (962 before SY-15 A, and 62 for its template's 48-byte seatRoot and
  // 11 for its seats list), and a share (whole, or a seat) is 968 (906, and the 62 of the
  // seatRoot its own template has).
  const txs = Math.floor(MAX_FRESH_BLOCK_BYTES / DELIVERY_CT_BYTES);
  assert.deepEqual([MAX_FRESH_BLOCK_BYTES, txs, MAX_BLOCK_SHARES], [48 * 1024 * 1024, 10_328, 1024]);
  assert.equal(MAX_NEXT_ITEMS, txs);
  assert.equal(PEER.maxMessage, peerBlockMost(MAX_BLOCK_SHARES, txs, MAX_FRESH_BLOCK_BYTES, MAX_NEXT_ITEMS, MAX_BLOCK_SHARES));
  assert.equal(PEER.maxMessage, 48 * 1024 * 1024 + (962 + 62 + 11) + (1024 + 1024) * (906 + 62) + 10_328 * 366 + 10_328 * 53);
  assert.ok(PEER.maxMessage < 55 * 1024 * 1024);
});

test('a short-form block passed over while the parts of the one before are awaited is not lost: the node asks for the chain when those have come', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock, { random: relays }), await peerNode(clock, { random: relays })];
  await join(n, h);
  const coins = h.fund(1);
  await settled(() => same(n, h), 'one chain');
  // (R163: a block names what the next holds. The block that names the spend reaches the node
  // before the two part, and holds nothing. It comes from a peer that does not hold the spend,
  // while the node is away from h: from h the node would have fetched the spend (C-1003). So
  // the node lacks it, and asks for it as a part below.)
  const spend = h.spend(coins[0]);
  assert.deepEqual(h.node.submitTx(spend), { ok: true });
  await part(n, h);
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() }).block;
  assert.deepEqual([naming.txs.length, naming.next.length], [0, 1]);
  await fromBare(n, naming, h.node.height, h.node.work);
  assert.ok(same(n, h) && n.node.mempool.size === 0);
  const minedFor = (more = {}) => {
    const timeMs = h.node.tip.timeMs + 90_000n;
    if (timeMs > clock.ms) clock.ms = timeMs;
    return honestNodeBlock({ node: h.node, keys: h.keys, timeMs, pool: true, tier: shareTopTier(h.node.dag.bitsRule(h.node.tip, timeMs)), ...more }).block;
  };
  const short = (block) => shortBlock(block, h.node.proofWire, h.node.height + 1, h.node.work + 1n);
  // A block with a transaction the node has not: it asks for it.
  const one = minedFor({ limit: h.node.ledger.blockBytesLimit() });
  assert.equal(one.txs.length, 1);
  const r = await rogue(n);
  const was = n.node.height;
  r.send(short(one));
  await settled(() => r.asked(T.getParts).length === 1, 'asked for the transaction');
  // The next block is told before the answer: it is passed over (one thing at a time with a
  // peer), and nothing is asked for it yet.
  assert.equal(h.peers.acceptBlock(one).ok, true);
  const two = minedFor();
  r.send(short(two));
  await pause(150);
  assert.deepEqual([asks(r), r.asked(T.getParts).length, n.node.height], [0, 1, was]);
  // The answer comes and the first block is taken. The node now asks for the chain above
  // it, and the block passed over comes by that sync.
  const [wire] = blockBody([spend], h.node.proofWire).items;
  r.send(peerSay.parts(headerId(one.header), [], [wire]));
  await settled(() => n.node.height === was + 1, 'the first block is taken');
  await settled(() => asks(r) === 1, 'asked for the chain');
  assert.equal(h.peers.acceptBlock(two).ok, true);
  r.send({ t: T.headers, from: h.node.height, headers: [two.header] });
  await settled(() => r.asked(T.getBlocks).length === 1, 'asked for the block');
  r.send(peerSay.block(h.node.height, h.node.serve(h.node.height)));
  await settled(() => same(n, h), 'the block passed over is taken');
  assert.deepEqual([n.faults(), r.closed], [[], null]);
  // A short form whose header, or whose template, the node cannot judge just now (its hash
  // failed to run): no fault, and the node asks for the chain all the same.
  let count = 1;
  for (const part of ['checkHeader', 'templateFault']) {
    const block = minedFor();
    const real = n.node[part].bind(n.node);
    n.node[part] = () => (part === 'checkHeader' ? { ok: false, reason: 'pow_error' } : 'pow_error');
    r.send(short(block));
    count += 1;
    await settled(() => asks(r) === count, `asked for the chain again (${part})`);
    n.node[part] = real;
    assert.equal(h.peers.acceptBlock(block).ok, true);
    r.send({ t: T.headers, from: h.node.height, headers: [block.header] });
    await settled(() => r.asked(T.getBlocks).length === count, 'asked for the block');
    r.send(peerSay.block(h.node.height, h.node.serve(h.node.height)));
    await settled(() => same(n, h), 'taken');
  }
  assert.deepEqual([n.faults(), r.closed, count], [[], null, 3]);
});

test('of the peers that came, the one whose headers a sync takes is asked for the first blocks', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 9; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  // Six peers come. The last four name the tip first and are asked for headers; then the
  // first two name it, and are not (four are asked at a time).
  const came = [];
  for (let i = 0; i < 6; i++) came.push(await rogue(n, { from: `127.0.${80 + i}.1` }));
  for (const i of [5, 4, 3, 2]) {
    came[i].send(tipOf(h));
    await settled(() => asks(came[i]) === 1, 'asked for headers');
  }
  for (const i of [0, 1]) came[i].send(tipOf(h));
  await pause(100);
  assert.deepEqual(came.map(asks), [0, 0, 1, 1, 1, 1]);
  // The last gives the headers. Three peers are free to be asked for blocks: that one, and
  // the first two, which came before it. It is asked for the first stretch.
  came[5].send(headersOf(h, 1));
  await settled(() => [came[5], came[0], came[1]].every((r) => blockAsks(r).length === 1), 'three asked for blocks');
  assert.deepEqual([came[5], came[0], came[1]].map((r) => blockAsks(r)[0].from), [1, 4, 7]);
});

// ---- whose headers a sync follows (C-867 item 1) -------------------------------------------

const tipAt = (x, height) => ({ t: T.tip, tip: x.node.store.head(height).id, height, work: x.node.store.head(height).work });
const headersTo = (x, from, to) => ({ t: T.headers, from, headers: x.node.headers(from, to) });
// Give `r` every stretch it is asked for, as `x` would, until the node is where `x` is.
const bring = async (n, r, x) => {
  for (let turn = 0; turn < 40 && !same(n, x); turn++) {
    const before = blockAsks(r).length;
    give(r, x);
    await settled(() => same(n, x) || blockAsks(r).length > before, 'taken, and asked on');
  }
  assert.equal(same(n, x), true);
};
const syncs = (n) => n.events.filter((e) => e.type === 'sync');

test('a short run of headers that comes first does not hold a sync to its peer: the heavier run that comes after is the one followed, and its peer brings the blocks (C-867 item 1)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000, syncGraceMs: 60 } });
  n.peers.limits.maxBlocksAsk = 3;
  // A peer that came has the first three blocks of the chain, and says so truly. Two peers
  // the node dialled have all twelve. All three are asked for their headers.
  const short = await rogue(n, { from: '127.0.90.1' });
  const own = [await rogue(n, { listen: true }), await rogue(n, { listen: true })];
  short.send(tipAt(h, 3));
  for (const r of own) r.send(tipOf(h));
  await settled(() => [short, ...own].every((r) => asks(r) === 1), 'all asked for headers');
  // The short run comes at once, whole. The others' headers are still awaited: after a
  // short wait for them the node begins with what it has, and asks for the three blocks.
  short.send(headersTo(h, 1, 3));
  await settled(() => blockAsks(short).length === 1, 'the short run is begun with');
  assert.deepEqual([blockAsks(short)[0].from, blockAsks(short)[0].count, own.map((r) => blockAsks(r).length)], [1, 3, [0, 0]]);
  // Its peer brings two of them. A dialled peer's headers come: the same chain and
  // further. The sync follows them from here, and that peer is asked for blocks at once,
  // for those beyond the short run. Nothing that came or is asked for is lost by it: the
  // short peer's third block comes, and the three are taken.
  short.raw(blockOf(h, 1));
  short.raw(blockOf(h, 2));
  own[0].send(headersOf(h, 1));
  await settled(() => blockAsks(own[0]).length === 1, 'the dialled peer is asked for blocks');
  assert.deepEqual([blockAsks(own[0])[0].from, blockAsks(own[0])[0].count, n.node.height], [4, 3, 0]);
  short.raw(blockOf(h, 3));
  await settled(() => n.node.height === 3, 'the short run\'s blocks');
  await bring(n, own[0], h);
  assert.deepEqual(blockAsks(own[0]).map((x) => x.from), [4, 7, 10]);
  assert.deepEqual([n.faults(), short.closed, own.map((r) => r.closed)], [[], null, [null, null]]);
  assert.deepEqual(syncs(n).map((e) => [e.key, e.ok]), [[own[0].key, true]]);
  assert.equal(blockAsks(short).length, 1);

  // A short peer that brings nothing: the dialled peer is asked for its three as well.
  const m = await peerNode(clock, { limits: { requestMs: 60_000, syncGraceMs: 60 } });
  m.peers.limits.maxBlocksAsk = 3;
  const mute = await rogue(m, { from: '127.0.90.2' });
  const full = [await rogue(m, { listen: true }), await rogue(m, { listen: true })];
  mute.send(tipAt(h, 3));
  for (const r of full) r.send(tipOf(h));
  await settled(() => [mute, ...full].every((r) => asks(r) === 1), 'all asked for headers');
  mute.send(headersTo(h, 1, 3));
  await settled(() => blockAsks(mute).length === 1, 'the short run is begun with');
  full[0].send(headersOf(h, 1));
  await settled(() => blockAsks(full[0]).length === 1, 'the dialled peer is asked for blocks');
  await bring(m, full[0], h);
  assert.deepEqual(blockAsks(full[0]).map((x) => x.from), [4, 7, 10, 1]);
  assert.deepEqual([m.faults(), mute.closed, blockAsks(mute).length], [[], null, 1]);
});

test('a whole run of headers with less work than its peer named is no honest answer: the peer is hung up on before a block is asked for', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 6; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  const liar = await rogue(n, { from: '127.0.91.1' });
  liar.send({ ...tipAt(h, 3), work: h.node.work });
  await settled(() => asks(liar) === 1, 'asked for headers');
  liar.send(headersTo(h, 1, 3));
  await settled(() => liar.closed !== null, 'hung up on');
  assert.deepEqual([n.faults(), blockAsks(liar).length, n.node.height], [['work_not_delivered'], 0, 0]);
  // A run with exactly the work named is an honest one.
  const fair = await rogue(n, { from: '127.0.92.1' });
  fair.send(tipAt(h, 3));
  await settled(() => asks(fair) === 1, 'asked for headers');
  fair.send(headersTo(h, 1, 3));
  await settled(() => blockAsks(fair).length === 1, 'asked for blocks');
  give(fair, h);
  await settled(() => n.node.height === 3, 'the three blocks');
  assert.deepEqual([n.faults(), fair.closed], [['work_not_delivered'], null]);
});

test('of the runs of headers that come in the first moments a sync follows the one with the most work, and of two with the same a dialled peer\'s', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  assert.equal(PEER.syncGraceMs, 500);
  // The same chain from a peer that came and, a moment later, from a peer the node
  // dialled. No block is asked for while a run is awaited and the moment is not over.
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  const came = await rogue(n, { from: '127.0.93.1' });
  const own = await rogue(n, { listen: true });
  // (The peer that came is asked first, and answers first.)
  came.send(tipOf(h));
  await settled(() => asks(came) === 1, 'asked for headers');
  own.send(tipOf(h));
  await settled(() => asks(own) === 1, 'both asked for headers');
  came.send(headersOf(h, 1));
  await pause(150);
  assert.deepEqual([blockAsks(came).length, blockAsks(own).length], [0, 0]);
  own.send(headersOf(h, 1));
  // Both are there: no more waiting. The dialled peer's run is the one followed; both
  // peers are asked for blocks.
  await settled(() => blockAsks(came).length === 1 && blockAsks(own).length === 1, 'both asked for blocks');
  give(came, h);
  await bring(n, own, h);
  assert.deepEqual([syncs(n).map((e) => [e.key, e.ok]), n.faults()], [[[own.key, true]], []]);

  // A dialled peer with the first eight blocks, and a peer that came with all twelve: the
  // twelve are followed, and the dialled peer is asked only for what it has.
  const m = await peerNode(clock, { limits: { requestMs: 60_000 } });
  m.peers.limits.maxBlocksAsk = 3;
  const far = await rogue(m, { from: '127.0.94.1' });
  const near = await rogue(m, { listen: true });
  far.send(tipOf(h));
  near.send(tipAt(h, 8));
  await settled(() => asks(far) === 1 && asks(near) === 1, 'both asked for headers');
  near.send(headersTo(h, 1, 8));
  far.send(headersOf(h, 1));
  await settled(() => blockAsks(far).length === 1 && blockAsks(near).length === 1, 'both asked for blocks');
  const given = new Map([[far, 0], [near, 0]]);
  for (let turn = 0; turn < 40 && !same(m, h); turn++) {
    for (const r of [near, far]) {
      if (blockAsks(r).length === given.get(r)) continue;
      given.set(r, blockAsks(r).length);
      give(r, h);
    }
    await settled(() => same(m, h) || blockAsks(far).length > given.get(far) || blockAsks(near).length > given.get(near), 'asked on');
  }
  assert.equal(same(m, h), true);
  assert.deepEqual([syncs(m).map((e) => [e.key, e.ok]), m.faults()], [[[`127.0.94.1:${far.port}`, true]], []]);
  assert.equal(blockAsks(near).every((a) => a.from + a.count - 1 <= 8), true);
  assert.equal(blockAsks(near).length >= 1, true);
});

test('a heavier run of another chain takes a sync over from a lighter one, and when the peer of the run followed has its blocks no more the sync falls back on the next run it has', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  for (let i = 0; i < 3; i++) a.mine();
  const b = await peerNode(clock);
  for (let i = 0; i < 6; i++) b.mine();
  assert.equal(b.node.work > a.node.work, true);
  // The lighter chain's run comes first and is begun with; two of its blocks come. Then the
  // heavier chain's run: it is another chain, and the sync begins again with it, from its
  // peer. The third block of the lighter chain, when it comes, is not kept, and is no fault.
  const n = await peerNode(clock, { limits: { requestMs: 60_000, syncGraceMs: 60 } });
  n.peers.limits.maxBlocksAsk = 3;
  const light = await rogue(n, { from: '127.0.95.1' });
  const heavy = await rogue(n, { listen: true });
  light.send(tipOf(a));
  heavy.send(tipOf(b));
  await settled(() => asks(light) === 1 && asks(heavy) === 1, 'both asked for headers');
  light.send(headersOf(a, 1));
  await settled(() => blockAsks(light).length === 1, 'the lighter run is begun with');
  light.raw(blockOf(a, 1));
  light.raw(blockOf(a, 2));
  heavy.send(headersOf(b, 1));
  await settled(() => blockAsks(heavy).length === 1, 'the heavier run takes over');
  assert.deepEqual([blockAsks(heavy)[0].from, blockAsks(heavy)[0].count], [1, 3]);
  light.raw(blockOf(a, 3));
  await bring(n, heavy, b);
  await pause(80);
  assert.deepEqual([n.faults(), light.closed, heavy.closed, asks(heavy)], [[], null, null, 1]);

  // Both runs come in the first moments: the heavier is followed. Its peer has the blocks
  // no more. The lighter run is still a chain with more work than the node's: the sync
  // goes on with it, without asking for its headers again.
  const m = await peerNode(clock, { limits: { requestMs: 60_000 } });
  m.peers.limits.maxBlocksAsk = 3;
  const lost = await rogue(m, { from: '127.0.96.1' });
  const kept = await rogue(m, { listen: true });
  lost.send(tipOf(b));
  kept.send(tipOf(a));
  await settled(() => asks(lost) === 1 && asks(kept) === 1, 'both asked for headers');
  kept.send(headersOf(a, 1));
  lost.send(headersOf(b, 1));
  await settled(() => blockAsks(lost).length === 1, 'the heavier run is followed');
  assert.equal(blockAsks(kept).length, 0);
  lost.send({ t: T.gone, what: T.getBlocks });
  await settled(() => blockAsks(kept).length === 1, 'the lighter run is fallen back on');
  assert.equal(asks(kept), 1);
  await bring(m, kept, a);
  assert.deepEqual([m.faults(), lost.closed, kept.closed, asks(kept)], [[], null, null, 1]);

  // When that peer has its blocks no more either, the sync ends: each run is followed
  // once. Neither peer is asked again while its tip is the same, and neither is hung up on.
  const o = await peerNode(clock, { limits: { requestMs: 60_000 } });
  const [one, two] = [await rogue(o, { from: '127.0.96.2' }), await rogue(o, { listen: true })];
  one.send(tipOf(b));
  two.send(tipOf(a));
  await settled(() => asks(one) === 1 && asks(two) === 1, 'both asked for headers');
  two.send(headersOf(a, 1));
  one.send(headersOf(b, 1));
  await settled(() => blockAsks(one).length === 1, 'the heavier run is followed');
  one.send({ t: T.gone, what: T.getBlocks });
  await settled(() => blockAsks(two).length === 1, 'the lighter run is fallen back on');
  two.send({ t: T.gone, what: T.getBlocks });
  await pause(200);
  assert.deepEqual([o.faults(), o.events.filter((e) => e.type === 'error'), one.closed, two.closed, o.node.height], [[], [], null, null, 0]);
  assert.deepEqual([asks(one), asks(two), blockAsks(one).length, blockAsks(two).length], [1, 1, 1, 1]);

  // A run with no more work than the node has by then is not fallen back on: the heavier
  // run's peer brings three blocks, as much work as the lighter chain has, and then has
  // the rest no more.
  const q = await peerNode(clock, { limits: { requestMs: 60_000 } });
  q.peers.limits.maxBlocksAsk = 3;
  const [far, near] = [await rogue(q, { from: '127.0.96.3' }), await rogue(q, { listen: true })];
  far.send(tipOf(b));
  near.send(tipOf(a));
  await settled(() => asks(far) === 1 && asks(near) === 1, 'both asked for headers');
  near.send(headersOf(a, 1));
  far.send(headersOf(b, 1));
  await settled(() => blockAsks(far).length === 1, 'the heavier run is followed');
  give(far, b);
  await settled(() => q.node.height === 3 && blockAsks(far).length === 2, 'three blocks, and asked on');
  assert.equal(q.node.work >= a.node.work, true);
  far.send({ t: T.gone, what: T.getBlocks });
  await pause(200);
  assert.deepEqual([q.faults(), q.node.height, blockAsks(near).length, asks(near), far.closed, near.closed], [[], 3, 0, 1, null, null]);
});

test('a peer that helps with a sync and sends the block of another chain is asked no more in it, and is not hung up on; the peer whose headers they are is', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  for (let i = 0; i < 6; i++) a.mine();
  const b = await peerNode(clock);
  for (let i = 0; i < 7; i++) b.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  // One peer gives the headers; another names a block of that chain as its tip, and so is
  // asked for blocks too: the second stretch.
  const lead = await rogue(n, { listen: true });
  const moved = await rogue(n, { from: '127.0.97.1' });
  lead.send(tipOf(b));
  await settled(() => asks(lead) === 1, 'asked for headers');
  // (The headers are in, and their blocks asked for, before the other names its tip: the
  // two come over two connections, and which the node reads first is not the test's to
  // say. A tip named while the headers are still awaited is asked for its headers.)
  lead.send(headersOf(b, 1));
  await settled(() => blockAsks(lead).length === 1, 'the peer of the headers is asked for blocks');
  moved.send(tipAt(b, 6));
  await settled(() => blockAsks(lead).length === 1 && blockAsks(moved).length === 1, 'both asked for blocks');
  assert.deepEqual([blockAsks(lead)[0].from, blockAsks(moved)[0].from, asks(moved)], [1, 4, 0]);
  // Its chain has moved since (a node is asked for blocks by their heights, and gives
  // what it has there now): blocks of another chain. They are not the blocks of these
  // headers. It is asked no more in this sync, as if it had said it has them no more; it
  // is not hung up on, and the time their check took is its own.
  give(moved, a);
  await pause(80);
  give(lead, b);
  await settled(() => syncs(n).length === 1 && blockAsks(lead).length === 2, 'they did not hold, and the other peer is asked for them');
  assert.deepEqual([blockAsks(lead)[1].from, blockAsks(lead)[1].count], [4, 3]);
  const asked = blockAsks(moved).length;
  await bring(n, lead, b);
  await pause(80);
  assert.deepEqual([n.faults(), moved.closed, lead.closed, blockAsks(moved).length], [[], null, null, asked]);
  assert.deepEqual(syncs(n).map((e) => [e.key, e.ok, e.reason]), [[`127.0.97.1:${moved.port}`, false, 'share_coinbase'], [lead.key, true, undefined]]);

  // A helper that sends what is no block at all is hung up on, as any peer is.
  const o = await peerNode(clock, { limits: { requestMs: 60_000 } });
  o.peers.limits.maxBlocksAsk = 3;
  const first = await rogue(o, { listen: true });
  const junk = await rogue(o, { from: '127.0.97.2' });
  first.send(tipOf(b));
  await settled(() => asks(first) === 1, 'asked for headers');
  first.send(headersOf(b, 1));
  await settled(() => blockAsks(first).length === 1, 'the peer of the headers is asked for blocks');
  junk.send(tipAt(b, 6));
  await settled(() => blockAsks(first).length === 1 && blockAsks(junk).length === 1, 'both asked for blocks');
  junk.raw(peerFrame(peerSay.block(4, attackServed(b.node.serve(4), 'template', (t) => ({ ...t, more: Buffer.alloc(8) })))));
  for (const height of [5, 6]) junk.raw(blockOf(b, height));
  give(first, b);
  await settled(() => junk.closed !== null, 'hung up on');
  assert.deepEqual([o.faults(), first.closed], [['sync:malformed:qr_body_parts'], null]);

  // The peer whose own headers they are answers for them: it is hung up on.
  const m = await peerNode(clock, { limits: { requestMs: 60_000 } });
  m.peers.limits.maxBlocksAsk = 3;
  const own = await rogue(m, { listen: true });
  own.send(tipOf(b));
  await settled(() => asks(own) === 1, 'asked for headers');
  own.send(headersOf(b, 1));
  await settled(() => blockAsks(own).length === 1, 'asked for blocks');
  give(own, a);
  await settled(() => own.closed !== null, 'hung up on');
  assert.deepEqual([m.faults(), m.node.height], [['sync:share_coinbase'], 0]);
});

test('a peer whose own run of headers is the chain a sync follows brings its blocks, whatever tip it names by then', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 6; i++) h.mine();
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  n.peers.limits.maxBlocksAsk = 3;
  const came = await rogue(n, { from: '127.0.98.1' });
  const own = await rogue(n, { listen: true });
  came.send(tipOf(h));
  await settled(() => asks(came) === 1, 'asked for headers');
  own.send(tipOf(h));
  await settled(() => asks(own) === 1, 'both asked for headers');
  // The peer that came gives its six headers, and then names a tip the node has no header
  // of (its chain went on). The dialled peer gives the same six: its run is followed, and
  // the other peer is on that chain by its own run, though not by the tip it names now.
  const six = headersTo(h, 1, 6);
  came.send(six);
  await pause(50);
  const beyond = { node: { tip: { id: Buffer.alloc(48, 9) }, height: 7, work: h.node.work + 1n } };
  came.send(tipOf(beyond));
  await pause(50);
  own.send(six);
  await settled(() => blockAsks(own).length === 1 && blockAsks(came).length === 1, 'both asked for blocks');
  assert.deepEqual([blockAsks(own)[0].from, blockAsks(came)[0].from, asks(came), asks(own)], [1, 4, 1, 1]);
  give(came, h);
  give(own, h);
  await settled(() => n.node.height === 6, 'the chain');
  assert.deepEqual([n.faults(), syncs(n).map((e) => [e.key, e.ok])], [[], [[own.key, true]]]);
});

test('a run of headers the node has moved from under is not followed, and headers that answer for a chain the node has left are no fault: the node asks afresh', async () => {
  const clock = newClock();
  // Chain X: three blocks the node has, and three more. Chain Y: seven blocks of its own.
  const x = await peerNode(clock);
  for (let i = 0; i < 3; i++) x.mine();
  const start = async () => {
    const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
    n.peers.limits.maxBlocksAsk = 2;
    await join(n, x);
    await settled(() => same(n, x), 'three blocks of X');
    await part(n, x);
    return n;
  };
  const [n, m] = [await start(), await start()];
  for (let i = 0; i < 3; i++) x.mine();
  const y = await peerNode(clock);
  for (let i = 0; i < 7; i++) y.mine();
  assert.equal(y.node.work > x.node.work && x.node.work > y.node.store.head(4).work && y.node.store.head(4).work > n.node.work, true);
  const onto = async (node, r) => {
    for (let turn = 1; turn <= 2; turn++) {
      give(r, y);
      await settled(() => blockAsks(r).length === turn + 1, 'asked on');
    }
    assert.equal(node.node.height === 4 && node.node.tip.id.equals(y.node.store.head(4).id), true);
  };

  // Both runs come in the first moments. Y's has more work and is followed: a branch from
  // genesis, each block to the node's own choice of chain. With its fourth block the node
  // goes over to Y. Then Y's peer has its blocks no more. X's run is one the sync has, and
  // has more work than the node: but it builds on the node's old third block, and the node
  // is on that block no more. It is not followed. The sync ends and the node asks afresh,
  // from where it is now; X's whole chain is then a branch it goes over to.
  const onY = await rogue(n, { from: '127.0.99.1' });
  const onX = await rogue(n, { listen: true });
  onY.send(tipOf(y));
  onX.send(tipOf(x));
  await settled(() => asks(onY) === 1 && asks(onX) === 1, 'both asked for headers');
  onX.send(headersOf(x, 4));
  onY.send(headersOf(y, 1));
  await settled(() => blockAsks(onY).length === 1, 'Y is followed');
  await onto(n, onY);
  assert.deepEqual([blockAsks(onX).length, asks(onX)], [0, 1]);
  onY.send({ t: T.gone, what: T.getBlocks });
  await settled(() => asks(onX) === 2, 'asked for headers afresh');
  assert.equal(blockAsks(onX).length, 0);
  onX.send(headersOf(x, 1));
  await settled(() => blockAsks(onX).length === 1, 'asked for blocks');
  assert.equal(blockAsks(onX)[0].from, 1);
  await bring(n, onX, x);
  assert.deepEqual([n.faults(), onY.closed, onX.closed, asks(onX)], [[], null, null, 2]);

  // X's headers come only when the node is on Y already: they answer for the chain the
  // node named when it asked, and build on a block it has left. No fault: the peer is
  // asked again, from where the node is now.
  const late = await rogue(m, { listen: true });
  const first = await rogue(m, { from: '127.0.99.2' });
  m.peers.limits.syncGraceMs = 60;
  first.send(tipOf(y));
  late.send(tipOf(x));
  await settled(() => asks(first) === 1 && asks(late) === 1, 'both asked for headers');
  first.send(headersOf(y, 1));
  await settled(() => blockAsks(first).length === 1, 'Y is begun with');
  await onto(m, first);
  late.send(headersOf(x, 4));
  await settled(() => asks(late) === 2, 'asked again');
  assert.deepEqual([m.faults(), late.closed, late.asked(T.getHeaders)[1].locator[0].height], [[], null, 4]);
});

test('what a sync holds of headers is one total over all its peers: a run that would take it past the bound is let go, with no fault, and the sync goes on with the runs it has (C-867 item 5)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  const run = 12 * 128;
  // Room for two runs of the twelve headers and half of another.
  const n = await peerNode(clock, { limits: { requestMs: 60_000, syncGraceMs: 60_000, syncBufferBytes: 2 * run + run / 2 } });
  n.peers.limits.maxBlocksAsk = 3;
  assert.equal(n.peers.syncHeld, 0);
  const rs = [];
  for (let i = 0; i < 4; i++) rs.push(await rogue(n, { listen: true }));
  for (const r of rs) r.send(tipOf(h));
  await settled(() => rs.every((r) => asks(r) === 1), 'all asked for headers');
  rs[0].send(headersTo(h, 1, 12));
  await settled(() => n.peers.syncHeld === run, 'the first run is held');
  rs[1].send(headersOf(h, 1));
  await settled(() => n.peers.syncHeld === 2 * run, 'the second run is held');
  // The third peer's run is the same chain, and as good: with it the node would hold more
  // than it may. It is let go. No fault of the peer's, and it is asked no more.
  rs[2].send(headersOf(h, 1));
  await settled(() => syncs(n).length === 1, 'the third run is let go');
  assert.deepEqual(syncs(n).map((e) => [e.key, e.ok, e.reason]), [[rs[2].key, false, 'sync_too_large']]);
  assert.deepEqual([n.peers.syncHeld, n.faults(), rs.map((r) => r.closed), asks(rs[2])], [2 * run, [], [null, null, null, null], 1]);
  // The first peer goes: its run is held no more, and there is room for the fourth's.
  rs[0].socket.destroy();
  await settled(() => n.peers.syncHeld === run, 'the run of the peer that went is held no more');
  rs[3].send(headersOf(h, 1));
  // All the runs asked for have come: the sync follows one, and what it holds is the same
  // while the blocks come (they are taken as they come, and are not held against this).
  const left = [rs[1], rs[3]];
  await settled(() => left.some((r) => blockAsks(r).length === 1), 'blocks are asked for');
  assert.equal(n.peers.syncHeld, 2 * run);
  const given = new Map(left.map((r) => [r, 0]));
  let between = 0;
  for (let turn = 0; turn < 40 && !same(n, h); turn++) {
    for (const r of left) {
      if (blockAsks(r).length === given.get(r)) continue;
      given.set(r, blockAsks(r).length);
      give(r, h);
    }
    await settled(() => same(n, h) || left.some((r) => blockAsks(r).length > given.get(r)), 'taken, and asked on');
    if (n.peers.sync) between = Math.max(between, n.peers.syncHeld);
  }
  assert.deepEqual([same(n, h), between], [true, 2 * run]);
  assert.deepEqual([syncs(n).at(-1).ok, left.some((r) => r.key === syncs(n).at(-1).key), syncs(n).length, n.peers.syncHeld, n.faults()], [true, true, 2, 0, []]);
});

test('the same blocks of a sync are asked of three peers at once, however many are free; when none of them brings a block for a while another is asked as well, six at most, and when one brings a block three are waited for again (C-867 item 7, C-884 item 1)', async () => {
  assert.deepEqual([PEER.syncSameAsk, PEER.syncSwapMs], [3, 5000]);
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  // (A place is given up after 400 ms without a block here; 5 seconds by the rule. The node's
  // peer layer reads the test's clock: what it waits is what the test moves it by.)
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400 } });
  // The whole chain is one stretch: all its blocks are asked for at once.
  n.peers.limits.maxBlocksAsk = 12;
  // Peers that name the chain's tip, each giving its headers when it is asked for them.
  const crowd = async (x, count, group) => {
    const rs = [];
    for (let i = 0; i < count; i++) rs.push(await rogue(x, { from: `127.0.${group + i}.1` }));
    for (const r of rs) r.send(tipOf(h));
    const answer = answering(h, rs);
    const c = { rs, most: 0 };
    c.asked = () => rs.filter((r) => blockAsks(r).length > 0);
    c.waited = () => x.peers.sync?.asks.size ?? 0;
    c.between = async () => {
      await answer();
      c.most = Math.max(c.most, c.waited());
    };
    return c;
  };
  const all = await crowd(n, 12, 60);
  const { rs, asked, waited, between } = all;
  const place = (r) => syncPlace(n, r)[1];
  const cancels = () => rs.map((r) => r.asked(T.cancel).length).reduce((x, y) => x + y);
  // All twelve are on the chain, and no block has come: three are asked for the blocks, the
  // same twelve, and the others for nothing. (Before, every one of them was asked for all
  // twelve at once.)
  const t0 = await timeUntil(time, () => asked().length === 3, 1000, between, 'three asked');
  await timeTo(time, t0 + 150, between);
  assert.deepEqual([asked().length, waited(), asked().map((r) => blockAsks(r).map((a) => [a.from, a.count]))], [3, 3, [[[1, 12]], [[1, 12]], [[1, 12]]]]);
  // None of the three brings a block. 400 ms on, a fourth is asked as well, and none of
  // the three has given its place up: no one has brought anything (C-884 item 1; before,
  // each gave its place to another by the clock). So on to six, one each 400 ms.
  // (The three in the order the node asked them, as it holds them: of peers that brought
  // as little, and are as still, the one asked first gives its place up first.)
  const first = asked().sort((x, y) => place(x).seq - place(y).seq);
  assert.equal(await timeUntil(time, () => asked().length === 4, 1000, between, 'a fourth asked'), t0 + 400);
  assert.deepEqual([waited(), cancels()], [4, 0]);
  assert.equal(await timeUntil(time, () => asked().length === 6, 1000, between, 'six asked'), t0 + 1200);
  assert.deepEqual([waited(), cancels()], [6, 0]);
  // Six is the most: with six silent, the one of them asked first gives its place to a
  // seventh (it is told to end its answer), and so on, one each 400 ms.
  assert.equal(await timeUntil(time, () => asked().length === 8, 1000, between, 'eight asked'), t0 + 2000);
  assert.deepEqual([waited(), first.map((r) => r.asked(T.cancel).length), cancels()], [6, [1, 1, 0], 2]);
  // The last one asked brings a block: now one has brought something, and of the other
  // five the three that brought least give their places up. It brings a block every 150
  // ms, six of them, 900 ms in all: no other peer is asked meanwhile, for the stretch
  // moves. Then it brings the rest: the chain is taken, from that one peer.
  const good = asked().filter((r) => place(r) !== null).sort((x, y) => place(x).seq - place(y).seq).at(-1);
  good.raw(blockOf(h, 1));
  await timeUntil(time, () => waited() === 3, 0, between, 'three waited for again');
  const then = asked().length;
  assert.deepEqual([place(good) !== null, cancels()], [true, 5]);
  for (let i = 2; i <= 6; i++) {
    await timeTo(time, time.ms + 150, between);
    good.raw(blockOf(h, i));
  }
  await timeTo(time, time.ms + 60, between);
  assert.deepEqual([asked().length, waited(), Math.max(...[...n.peers.sync.asks.values()].map((x) => x.at))], [then, 3, 6]);
  for (let i = 7; i <= 12; i++) good.raw(blockOf(h, i));
  await timeUntil(time, () => same(n, h), 0, between, 'the chain taken');
  assert.ok(all.most === 6, `${all.most} waited for at once`);
  assert.deepEqual([n.faults(), rs.map((r) => r.closed).every((c) => c === null), blockAsks(good).length], [[], true, 1]);
  // (A peer that gave its place up was asked once, and its blocks, should they come now,
  // are not waited for: no fault.)
  first[0].raw(blockOf(h, 1));
  await timeTo(time, time.ms + 60, between);
  assert.deepEqual([n.faults(), first[0].closed], [[], null]);

  // The bound is for the same blocks: a chain asked for in two stretches of six is waited
  // for from six peers, three for each stretch, and from no more.
  const mtime = peerTime();
  const m = await peerNode(clock, { time: mtime, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 60_000 } });
  m.peers.limits.maxBlocksAsk = 6;
  const two = await crowd(m, 8, 80);
  const m0 = await timeUntil(mtime, () => two.asked().length === 6, 1000, two.between, 'six asked');
  await timeTo(mtime, m0 + 150, two.between);
  const stretches = two.asked().map((r) => blockAsks(r).map((a) => `${a.from}+${a.count}`).join()).sort();
  assert.deepEqual([two.asked().length, two.waited(), stretches], [6, 6, ['1+6', '1+6', '1+6', '7+6', '7+6', '7+6']]);
});


// A rogue whose socket is held back: what its link gives it waits (`waits`), and the test lets
// it go `bytes` at a time (drip). `read()`: the node has read every byte let go (its end of
// the socket has taken them, and its link has had them).
function holdBack(x, r) {
  const direct = r.socket.write.bind(r.socket);
  const line = { waits: Buffer.alloc(0), peer: [...x.peers.peers].find((p) => p.key.endsWith(`:${r.port}`)) };
  assert.ok(line.peer);
  r.socket.write = (bytes, done) => {
    line.waits = Buffer.concat([line.waits, bytes]);
    if (typeof done === 'function') done();
    return true;
  };
  line.drip = (bytes) => {
    direct(line.waits.subarray(0, bytes));
    line.waits = line.waits.subarray(bytes);
  };
  line.read = () => line.peer.socket.bytesRead === r.socket.bytesWritten;
  line.end = () => { r.socket.write = direct; };
  return line;
}
// Held-back lines that let a few bytes go every `every` ms of the test's clock, `bytes` each
// (and none while `keep` bytes or fewer wait): `dripFor(ms)` moves the clock on that long, a
// drip at a time, each read by the node at the time it was let go.
function dripping(time, between, lines, { every, bytes, keep = 0 }) {
  return async (ms) => {
    const end = time.ms + ms;
    while (time.ms < end) {
      await timeTo(time, Math.min(end, time.ms + every), between);
      const sent = lines.filter((l) => l.waits.length > keep);
      for (const l of sent) l.drip(Math.min(bytes, l.waits.length - keep));
      await settled(() => sent.every((l) => l.read()), 'its bytes read');
    }
  };
}

test('a peer of a sync whose block is coming, a few bytes at a time, keeps its place before peers that send nothing; one that gives its place up is told to end its answer, and is asked again when it has (C-883 item 8, C-884 item 1)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  // (400 ms without a whole piece here; 5 seconds by the rule.)
  // (And a block longer than 48 bytes comes in pieces here. The node's peer layer reads the
  // test's clock.)
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400, chunkBytes: 48 } });
  n.peers.limits.maxBlocksAsk = 12;
  const rs = [];
  // (Fourteen peers: enough that one is free to take a place all the while.)
  for (let i = 0; i < 14; i++) rs.push(await rogue(n, { from: `127.0.${60 + i}.1` }));
  for (const r of rs) r.send(tipOf(h));
  const held = new Set();
  const between = answering(h, rs, held);
  const asked = () => rs.filter((r) => blockAsks(r).length > 0);
  const place = (r) => syncPlace(n, r)[1];
  await timeUntil(time, () => asked().length === 3, 1000, between, 'three asked');
  // (The one asked first of the three: of peers that brought as little, and are as
  // still, that one gives its place up first.)
  const [slow, ...silent] = asked().sort((x, y) => place(x).seq - place(y).seq);
  // It sends the first piece of its first block 16 bytes at a time, every 40 ms: more
  // than two seconds for the piece. No whole piece comes from any of the three, so every
  // 400 ms one more peer is asked as well, to six; then, every 400 ms, the one of the six
  // that brought least gives its place to another. That is never the slow one: all six
  // have brought no piece, and it is the one bytes come from.
  const line = holdBack(n, slow);
  held.add(slow);
  slow.raw(peerFrame({ t: T.chunk, total: blockOf(h, 1).length, at: 0, bytes: blockOf(h, 1).subarray(0, 48) }));
  assert.ok(line.waits.length > 1000);
  const drip = dripping(time, between, [line], { every: 40, bytes: 16 });
  let most = 0;
  try {
    const from = time.ms;
    while (line.waits.length > 0) {
      await drip(40);
      most = Math.max(most, n.peers.sync.asks.size);
      assert.ok(place(slow) !== null, `its place is gone after ${time.ms - from} ms`);
    }
    assert.ok(time.ms - from > 2400);
  } finally {
    line.end();
    held.delete(slow);
  }
  // Its piece is whole now: it has brought something, and its place has new time. No
  // other peer gives its place up for a piece (C-894 item 7: what is in a piece cannot
  // be checked before its block is whole): the six are waited for still. The two asked
  // with it at first gave their places up before, at the six.
  await timeUntil(time, () => place(slow)?.got === 1, 0, between, 'its piece whole');
  await timeTo(time, time.ms + 100, between);
  assert.deepEqual([most, n.peers.sync.asks.size, asked().length >= 8], [6, 6, true]);
  const then = asked().length;
  // The rest of the block comes in whole pieces, one every 100 ms, for longer than the
  // 400 ms again: each piece is new time too.
  const pieces = [...peerChunks(blockOf(h, 1), 48)].slice(1);
  assert.ok(pieces.length >= 6);
  for (const piece of pieces) {
    await timeTo(time, time.ms + 100, between);
    assert.ok(place(slow) !== null, 'its place is gone between two pieces');
    slow.raw(piece);
  }
  // Its block is whole: of the other five the three that brought least give their places
  // up. Three are waited for again, the slow one among them.
  await timeUntil(time, () => place(slow)?.at === 1 && n.peers.sync.asks.size === 3, 0, between, 'its block taken');
  // (What it brought: each piece but the last, and the block.)
  assert.equal(place(slow).got, pieces.length + 1);
  // (And while its pieces came no other peer was asked: the stretch moved.)
  assert.deepEqual([asked().length, n.peers.sync.asks.size], [then, 3]);
  // The two that gave their places up were told to end their answers (`cancel`), once
  // each; the slow one was not.
  await timeUntil(time, () => silent.every((r) => r.asked(T.cancel).length === 1), 0, between, 'told');
  assert.deepEqual([place(silent[0]), place(silent[1]), slow.asked(T.cancel).length, n.faults()], [null, null, 0, []]);
  // One of them ends its answer as it was told, with `gone`: no fault, and it is not left
  // out of the sync for it. When a place is given up again, it is asked again.
  const before = blockAsks(silent[0]).length;
  silent[0].send({ t: T.gone, what: T.getBlocks });
  await timeUntil(time, () => blockAsks(silent[0]).length === before + 1, 5000, between, 'asked again');
  assert.deepEqual([n.faults(), silent[0].closed], [[], null]);
  for (let i = 2; i <= 12; i++) slow.raw(blockOf(h, i));
  await timeUntil(time, () => same(n, h), 0, between, 'the chain taken');
});

test('three peers that send their blocks a byte at a time do not hold a sync up: when no whole piece has come for a while another peer is asked as well, and none of them is hung up on (C-884 item 1)', async () => {
  assert.deepEqual([PEER.syncSameAsk, PEER.syncSameMost, PEER.syncSwapMs], [3, 6, 5000]);
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  // (400 ms without a whole piece here; 5 seconds by the rule. The node's peer layer reads
  // the test's clock.)
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400 } });
  n.peers.limits.maxBlocksAsk = 12;
  const rs = [];
  for (let i = 0; i < 4; i++) rs.push(await rogue(n, { from: `127.0.${60 + i}.1` }));
  for (const r of rs) r.send(tipOf(h));
  const held = new Set();
  const between = answering(h, rs, held);
  const asked = () => rs.filter((r) => blockAsks(r).length > 0);
  const t0 = await timeUntil(time, () => asked().length === 3, 1000, between, 'three asked');
  const drippers = asked();
  const honest = rs.find((r) => !drippers.includes(r));
  // The three send the first block, each a byte every 20 ms: bytes come all the while,
  // and no whole frame for many seconds.
  const lines = drippers.map((r) => {
    const line = holdBack(n, r);
    held.add(r);
    r.raw(blockOf(h, 1));
    return line;
  });
  const dripFor = dripping(time, between, lines, { every: 20, bytes: 1, keep: 40 });
  try {
    // 400 ms on, the fourth peer is asked as well, for the same blocks, and none of the
    // three has lost its place: no one has brought a whole piece, so no one is told to end.
    while (blockAsks(honest).length === 0) {
      assert.ok(time.ms < t0 + 3000, 'the fourth is asked as well');
      await dripFor(20);
    }
    assert.equal(time.ms, t0 + 400);
    assert.deepEqual([blockAsks(honest).map((a) => [a.from, a.count]), n.peers.sync.asks.size, drippers.map((r) => r.asked(T.cancel).length)], [[[1, 12]], 4, [0, 0, 0]]);
    // It brings the blocks: the chain is taken. One of the three was told to end its
    // answer when the fourth had brought a block (three are waited for, and no more);
    // none of them is hung up on, and nothing is held against any.
    for (let i = 1; i <= 12; i++) honest.raw(blockOf(h, i));
    await timeUntil(time, () => same(n, h), 0, between, 'the chain taken');
    await timeUntil(time, () => drippers.some((r) => r.asked(T.cancel).length > 0), 0, between, 'one told to end');
    await dripFor(60);
    assert.deepEqual([drippers.map((r) => r.asked(T.cancel).length).reduce((x, y) => x + y), n.faults(), rs.map((r) => r.closed)], [1, [], [null, null, null, null]]);
  } finally {
    for (const line of lines) line.end();
  }
});

test('of the peers asked for the same blocks the one that brought least gives its place up: a peer that brought a block and then stood still keeps its place before peers that send bytes and never a whole block (C-884 item 1)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  // (400 ms without a whole piece here; 5 seconds by the rule. The node's peer layer reads
  // the test's clock.)
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400 } });
  n.peers.limits.maxBlocksAsk = 12;
  const rs = [];
  for (let i = 0; i < 4; i++) rs.push(await rogue(n, { from: `127.0.${60 + i}.1` }));
  for (const r of rs) r.send(tipOf(h));
  const held = new Set();
  const between = answering(h, rs, held);
  const asked = () => rs.filter((r) => blockAsks(r).length > 0);
  const place = (r) => syncPlace(n, r)[1];
  await timeUntil(time, () => asked().length === 3, 1000, between, 'three asked');
  const [paused, ...drippers] = asked();
  const last = rs.find((r) => !asked().includes(r));
  // One of the three brings the first block, whole, and then its line stands still. The
  // other two send theirs a byte every 20 ms: bytes come from them all the while.
  paused.raw(blockOf(h, 1));
  const t1 = await timeUntil(time, () => place(paused)?.at === 1, 0, between, 'its block came');
  const lines = drippers.map((r) => {
    const line = holdBack(n, r);
    held.add(r);
    r.raw(blockOf(h, 1));
    return line;
  });
  const dripFor = dripping(time, between, lines, { every: 20, bytes: 1, keep: 40 });
  try {
    // 400 ms after that block the fourth peer is asked as well. It brings the next block:
    // of the other three, one gives its place up, and it is one of the two that brought
    // nothing whole, not the one whose line stands still (it brought a block).
    while (blockAsks(last).length === 0) {
      assert.ok(time.ms < t1 + 3000, 'the fourth is asked as well');
      await dripFor(20);
    }
    assert.equal(time.ms, t1 + 400);
    assert.deepEqual([blockAsks(last).map((a) => [a.from, a.count]), n.peers.sync.asks.size], [[[2, 11]], 4]);
    last.raw(blockOf(h, 2));
    await timeUntil(time, () => drippers.some((r) => r.asked(T.cancel).length > 0), 0, between, 'one told to end');
    await dripFor(60);
    assert.deepEqual([paused.asked(T.cancel).length, place(paused) !== null, drippers.map((r) => r.asked(T.cancel).length).sort(), n.peers.sync.asks.size], [0, true, [0, 1], 3]);
    // Its line moves again: it brings the rest, as if it had never stood still.
    for (let i = 2; i <= 12; i++) paused.raw(blockOf(h, i));
    await timeUntil(time, () => same(n, h), 0, between, 'the chain taken');
    assert.deepEqual([n.faults(), rs.map((r) => r.closed)], [[], [null, null, null, null]]);
  } finally {
    for (const line of lines) line.end();
  }
});

test('a peer that sends junk in whole pieces does not hold a stretch of a sync: no peer gives its place up for a piece, only for a whole block, and a piece that fails its checks is nothing brought (C-894 item 7)', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  // (400 ms without a whole piece here; 5 seconds by the rule. A block longer than 48
  // bytes comes in pieces here. The node's peer layer reads the test's clock.)
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400, chunkBytes: 48 } });
  n.peers.limits.maxBlocksAsk = 12;
  // Six peers, and none of them sends a block: after three waits all six are asked for
  // the same stretch, and none gives its place up (there is no other to take it).
  const rs = [];
  for (let i = 0; i < 6; i++) rs.push(await rogue(n, { from: `127.0.${80 + i}.1` }));
  for (const r of rs) r.send(tipOf(h));
  const between = answering(h, rs);
  const wait = (ms) => timeTo(time, time.ms + ms, between);
  const until = (check, what) => timeUntil(time, check, 0, between, what);
  const place = (r) => syncPlace(n, r)[1];
  const places = () => rs.map((r) => (place(r) === null ? 0 : 1)).join('');
  const told = () => rs.map((r) => r.asked(T.cancel).length).join('');
  await timeUntil(time, () => n.peers.sync?.asks.size === 6, 5000, between, 'all six asked');
  const [junk, wrong, last, ...honest] = rs;
  // One of them sends junk, in whole pieces of the right length, of a message that is as
  // long as a block may be. What is in a piece cannot be checked before the message is
  // whole. (Before, the first piece was something brought: three of the other five gave
  // their places up for it.)
  const total = 48 * 4;
  const piece = (at, bytes = Buffer.alloc(Math.min(48, total - at), 0xff)) => peerFrame({ t: T.chunk, total, at, bytes });
  junk.raw(piece(0));
  await until(() => place(junk)?.got === 1, 'the piece came');
  await wait(100);
  assert.deepEqual([places(), told(), n.faults()], ['111111', '000000', []]);
  // Its last piece makes a message that is no block: the peer is hung up on, and that
  // piece was nothing brought. No other peer gave its place up for any of it.
  junk.raw(piece(48));
  junk.raw(piece(96));
  await until(() => place(junk)?.got === 3, 'two more');
  const seen = [];
  n.peers.onEvent = ((to) => (e) => {
    if (e.type === 'fault') seen.push(place(junk)?.got);
    to(e);
  })(n.peers.onEvent);
  junk.raw(piece(144));
  await settled(() => junk.closed !== null, 'hung up on');
  await wait(100);
  assert.deepEqual([places(), told(), n.faults(), seen], ['011111', '000000', ['chunk'], [3]]);
  // A piece that fails the checks a piece has (here: not the place in the message the
  // next piece has): hung up on, and nothing brought.
  wrong.raw(peerFrame({ t: T.chunk, total: blockOf(h, 1).length, at: 0, bytes: blockOf(h, 1).subarray(0, 48) }));
  await until(() => place(wrong)?.got === 1, 'a piece');
  wrong.raw(peerFrame({ t: T.chunk, total: blockOf(h, 1).length, at: 96, bytes: blockOf(h, 1).subarray(96, 144) }));
  await settled(() => wrong.closed !== null, 'hung up on');
  await wait(100);
  assert.deepEqual([places(), told(), n.faults()], ['001111', '000000', ['chunk', 'chunk']]);
  // A block that has no room here and is not kept, from one of the four: it counts as
  // a piece does. No peer gives its place up for it.
  const room = n.peers.limits.joinBytes;
  n.peers.limits.joinBytes = 0;
  for (const one of peerChunks(blockOf(h, 1), 48)) honest[0].raw(one);
  await until(() => place(honest[0])?.at === 1, 'come and not kept');
  await wait(100);
  assert.deepEqual([places(), told(), place(honest[0]).got, n.events.filter((e) => e.type === 'join_dropped').length, n.faults().length], ['001111', '000000', [...peerChunks(blockOf(h, 1), 48)].length, 1, 2]);
  n.peers.limits.joinBytes = room;
  // The pieces of a block, whole: while they come no peer gives its place up. (When
  // the block is whole, three are waited for it: this peer and the two that have brought
  // nothing. The one whose block was not kept is past it.)
  const pieces = [...peerChunks(blockOf(h, 1), 48)];
  assert.ok(pieces.length >= 6);
  for (const one of pieces.slice(0, -1)) last.raw(one);
  await until(() => place(last)?.got === pieces.length - 1, 'all but the last');
  await wait(100);
  assert.deepEqual([places(), told()], ['001111', '000000']);
  last.raw(pieces.at(-1));
  await until(() => place(last)?.at === 1, 'its block whole');
  assert.deepEqual([place(last).got, places(), told()], [pieces.length, '001111', '000000']);
  // And the chain is taken from the peers that are left.
  for (let i = 2; i <= 12; i++) last.raw(blockOf(h, i));
  await until(() => same(n, h), 'the chain taken');
  assert.deepEqual(n.faults(), ['chunk', 'chunk']);
});

// Frames that rogues send one every so many ms of a test-moved clock (kit peerTime). add(every,
// one): `one()` sends the next and says whether it did; a line that sends none is over. run(to,
// check): the clock moves on, from a due time or a frame's time to the next (at one time, what
// is due on the node first, then the frames), and after each `between` is awaited (what the
// test's peers say then, and the wait until the node has read it), until `check` holds or `to`
// is reached: whether it held. stall(to): the host stands still until `to`: the frames due by
// then are sent (they wait on the node's sockets), every timer due by then fires late, at
// `to`, and only then does the node read them (a loaded host: timers before reads); what
// those timers set to run at once runs after that, at the next turn.
function pacer(time, between) {
  const lines = [];
  return {
    add: (every, one) => lines.push({ every, one, at: time.ms + every }),
    run: async (to, check = () => false) => {
      await between();
      while (!check()) {
        const at = Math.min(time.next() ?? Infinity, ...lines.map((l) => l.at));
        if (at > to) {
          time.to(to);
          await between();
          return check();
        }
        time.to(at);
        for (const l of [...lines]) {
          if (l.at > time.ms) continue;
          l.at += l.every;
          if (!l.one()) lines.splice(lines.indexOf(l), 1);
        }
        await between();
      }
      return true;
    },
    stall: async (to) => {
      for (const l of [...lines]) {
        for (; l.at <= to; l.at += l.every) {
          if (l.one()) continue;
          lines.splice(lines.indexOf(l), 1);
          break;
        }
      }
      time.late(to);
      await between();
      time.to(time.ms);
      await between();
    },
  };
}

// Three peers that hold the stretch a sync needs next and bring it a piece at a time, one
// piece every `gap` ms each, and a fourth, the fair one, whose four blocks the node took
// into its chain, in `took` ms, and which is free. (400 ms without a whole piece here, 5
// seconds by the rule: the pieces come within it. And a peer is slow or not over 100 ms
// here, a second by the rule. The node's peer layer reads the test's clock: each piece
// comes at its time, whatever the load on the machine.)
// (`stall`: once the fair one's fourth block is sent, the host stands still that many ms
// (pacer stall) before the node reads it; `most` is then the most peers asked for the stretch at
// once on one height of it. `end`: how long the sync is given after that, 1.5 seconds unless told.
// `all`: the two asked for the fourth block bring it too, with the fair one: then every peer
// asked for something has sent it.)
async function pacedSync({ gap, took, burst = false, crowd = 0, lead = gap, stall = 0, end = 1500, all = false }) {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400, syncPaceMs: 100, chunkBytes: 48 } });
  n.peers.limits.maxBlocksAsk = 4;
  const rs = [];
  const answer = answering(h, rs);
  // (What the test's peers do whenever the node has said something: `react`.)
  let react = () => false;
  let most = 0;
  const between = async () => {
    await answer();
    if (react()) await answer();
    // (The most places that cover one height of the three's stretch, `first` to 8. A place's
    // `lo` and `hi` count from the fork: the heights are one on from them.)
    const s = n.peers.sync;
    for (let k = first; s && k <= 8; k++) most = Math.max(most, [...s.asks.values()].filter((a) => s.fork + a.lo + 1 <= k && k <= s.fork + a.hi + 1).length);
  };
  const paced = pacer(time, between);
  // A peer comes, and is asked for blocks: from where?
  const come = async (i) => {
    const r = await rogue(n, { from: `127.0.${90 + i}.1` });
    rs.push(r);
    r.send(tipOf(h));
    assert.ok(await paced.run(time.ms + 1000, () => blockAsks(r).length === 1), 'asked');
    return r;
  };
  const again = async (r, k) => {
    assert.ok(await paced.run(time.ms + 1000, () => blockAsks(r).length === k), 'asked again');
    return blockAsks(r)[k - 1].from;
  };
  const whole = (r, from, count = 4) => {
    for (let height = from; height < from + count; height++) r.raw(blockOf(h, height));
  };
  // (`burst`: the first of the three brings blocks 5 and 6 at once, in pieces, and only
  // then a piece at a time; the other two are then asked for the two after them.)
  const first = burst ? 7 : 5;
  const pace = (r, every = gap) => {
    const pieces = [5, 6, 7, 8].filter((height) => height >= first).flatMap((height) => [...peerChunks(blockOf(h, height), 48)]);
    r.raw(pieces.shift());
    paced.add(every, () => pieces.length > 0 && r.closed === null && r.raw(pieces.shift()));
  };
  // The fair one is asked for the first four blocks, and brings three of them. The
  // first of the three is asked for the next four; another peer for the last four,
  // which it brings at once (they wait for the blocks before them), and then for the
  // fourth block, which it does not bring. The second and the third of the three are
  // asked for blocks 5 to 8 as well, and one more peer for the fourth block. All three
  // bring theirs a piece at a time. (`lead`: the first of them a piece every so many
  // ms, the other two every `gap`.)
  const fair = await come(0);
  const since = time.ms;
  whole(fair, 1, 3);
  const p1 = await come(1);
  if (burst) for (const height of [5, 6]) for (const one of peerChunks(blockOf(h, height), 48)) p1.raw(one);
  pace(p1, lead);
  const x = await come(2);
  assert.deepEqual([blockAsks(fair)[0].from, blockAsks(p1)[0].from, blockAsks(x)[0].from], [1, 5, 9]);
  whole(x, 9);
  assert.equal(await again(x, 2), 4);
  const p2 = await come(3);
  assert.equal(blockAsks(p2)[0].from, first);
  pace(p2);
  const y = await come(4);
  assert.equal(blockAsks(y)[0].from, 4);
  const p3 = await come(5);
  assert.equal(blockAsks(p3)[0].from, first);
  pace(p3);
  const three = [p1, p2, p3];
  // The fair one brings its fourth block `took` ms after it was asked: the node takes
  // the four into its chain, and that is the pace of the fair one.
  await paced.run(since + took);
  // (Its first three are taken already.)
  assert.deepEqual([blockAsks(fair).length, n.peers.sync.asks.size, n.node.height], [1, 6, 3]);
  fair.raw(blockOf(h, 4));
  const from = time.ms;
  if (crowd > 0) {
    // It is asked for the three's stretch, has no more (`gone`), and is asked no more
    // in this sync; its pace stands. Peers that have brought nothing come, one by one.
    assert.equal(await again(fair, 2), first);
    fair.send({ t: T.gone, what: T.getBlocks });
    assert.ok(await paced.run(time.ms + 1000, () => n.peers.sync.asks.size === 5), 'the three and the two are left');
    const more = [];
    for (let i = 0; i < crowd; i++) {
      const r = await rogue(n, { from: `127.0.${100 + i}.1` });
      rs.push(r);
      more.push(r);
      r.send(tipOf(h));
      await paced.run(time.ms + 400);
    }
    return {
      places: n.peers.sync.asks.size, asked: more.map((r) => blockAsks(r).map((a) => a.from)),
      told: [...three, ...more].reduce((k, r) => k + r.asked(T.cancel).length, 0), closed: [...three, ...more].map((r) => r.closed), faults: n.faults(),
    };
  }
  // What it is asked for then, it brings at once.
  let done = 1;
  react = () => {
    let sent = false;
    for (; done < blockAsks(fair).length; done++, sent = true) whole(fair, blockAsks(fair)[done].from, blockAsks(fair)[done].count);
    return sent;
  };
  if (all) for (const r of [x, y]) give(r, h);
  if (stall > 0) await paced.stall(from + stall);
  await paced.run(time.ms + end, () => same(n, h));
  return {
    ms: time.ms - from, most, same: same(n, h), height: n.node.height, asked: blockAsks(fair).slice(1).map((a) => a.from),
    told: three.reduce((k, r) => k + r.asked(T.cancel).length, 0), fairTold: fair.asked(T.cancel).length,
    closed: three.map((r) => r.closed), everyone: rs.map((r) => r.closed), faults: n.faults(), length: blockOf(h, 5).length,
  };
}

test('three peers that bring the stretch a sync needs next a piece at a time, each piece just in time, do not keep it at their pace: a free peer that has brought its blocks markedly faster is asked for the stretch as well, and no one is hung up on (C-894 item 8)', async () => {
  assert.deepEqual([PEER.syncSlowTimes, PEER.syncPaceMs, PEER.syncSameMost], [4, 1000, 6]);
  // A piece every 300 ms from each of the three: more than four seconds for a block, and
  // four are wanted. The fair one brought four blocks in 300 ms.
  const r = await pacedSync({ gap: 300, took: 300 });
  // It is asked for the three's four as well, and the sync is over at its speed. One of
  // the three gave its place up for the whole block the fair one brought (told to end
  // its answer: `cancel`); none is hung up on.
  assert.deepEqual([r.same, r.asked, r.told, r.fairTold, r.closed, r.faults], [true, [5], 1, 0, [null, null, null], []]);
  assert.ok(r.ms < 1000, `${r.ms} ms`);
});

test('peers that bring a stretch at a pace near that of the others keep it to themselves: no fourth peer is asked for it while their pieces come (C-894 item 8)', async () => {
  // A piece every 100 ms from each of the three, 48 bytes: 0.48 of a byte each ms. The
  // fair one brought its four blocks at a little over twice that pace (so slow it was):
  // the three are not four times slower than it, and it is not asked for their stretch
  // in the second and a half it is free after. (A block of this chain is 874 bytes: 729
  // before R163, 72 for its next list and its template's nextRoot, and 73 for its seats list
  // and its template's seatRoot, SY-15 A.)
  const length = 874;
  const r = await pacedSync({ gap: 100, took: Math.ceil(1.75 * length / 0.48) });
  assert.ok(Math.abs(r.length - length) < 100, `a block of ${r.length} bytes`);
  assert.deepEqual([r.asked, r.told, r.fairTold, r.closed, r.faults], [[], 0, 0, [null, null, null], []]);
});

test('what a peer of a stretch brings is measured from its last whole block: a peer that brings two blocks at once and then a piece at a time is slow, and no more than six are asked for a slow stretch (C-894 item 8)', async () => {
  // The first of the three brings two blocks at once, and from then, as the other
  // two, a piece every 300 ms: 0.16 of a byte each ms. The fair one brought its four blocks at about 1.1 bytes
  // each ms, more than four times that. The blocks that came at once are not counted in
  // what their peer brings now: the fair one is asked for the two blocks left. (A block of
  // this chain is 874 bytes, as above.)
  const length = 874;
  const a = await pacedSync({ gap: 300, took: Math.ceil(1.75 * length / 0.48), burst: true });
  assert.ok(Math.abs(a.length - length) < 100, `a block of ${a.length} bytes`);
  assert.deepEqual([a.same, a.asked, a.fairTold, a.closed, a.faults], [true, [7], 0, [null, null, null], []]);
  assert.ok(a.ms < 1000, `${a.ms} ms`);
  // Four peers that have brought nothing come while the three hold the stretch at their
  // pace, and the one whose pace is the measure is asked no more: three of them are
  // asked for the stretch as well, which is six, and the fourth is not. No one gives
  // its place up, no one is hung up on. (Eight places: those six, and the two asked
  // for a block that has come since.)
  const b = await pacedSync({ gap: 300, took: 300, crowd: 4 });
  assert.deepEqual([b.places, b.asked, b.told, b.closed, b.faults], [8, [[5], [5], [5], []], 0, Array(7).fill(null), []]);
});

test('a stretch is slow only when every peer asked for it is: one of the three that brings its pieces at a pace near the others\' keeps the stretch to the three (C-894 item 8)', async () => {
  // Two of the three bring a piece every 300 ms, 0.16 of a byte each ms; the third one
  // every 40 ms, 1.2 bytes each ms. The fair one brought its four blocks (874 bytes each,
  // as above) at about 3.5 bytes each ms: the two are more than four times slower, the
  // third is not, and the fair one is not asked for their stretch.
  const r = await pacedSync({ gap: 300, lead: 40, took: 1000 });
  assert.ok(Math.abs(r.length - 874) < 100, `a block of ${r.length} bytes`);
  assert.deepEqual([r.asked, r.told, r.fairTold, r.closed, r.faults], [[], 0, 0, [null, null, null], []]);
});

test('a host too loaded to run the pace checks at their times does not stall a sync or fault an honest peer: with every check due over two seconds fired late, at once, the stretch still comes, six at most are asked for it, and none of its peers is hung up on (PROT round 7 P3-3)', async () => {
  // The two pace scenes above, slow and near the others' pace, with the host standing still
  // for two seconds just as the fair one's fourth block is sent (pieces of the three wait on
  // the node's sockets meanwhile): every timer due then (the 100 ms pace, the 400 ms swap, the
  // 1200 ms with no whole block) fires late, at its end, before the node reads anything.
  // What a late check may do is ask the fair one for the stretch as well, or tell a peer of the
  // stretch to end its answer when another brought a whole block: each is the rule's own step,
  // and either may or may not come. What it may never do is the design's: hang up on a peer
  // that is slow, hold it against it, ask more than six for a stretch, or leave the stretch
  // unbrought (QR-DESIGN section 34, the pace rule).
  // (The sync is given, after the stall, the 1.5 seconds of the scenes and the time the three
  // take for the whole stretch at their own pace: four blocks of 874 bytes, 48 bytes a piece.)
  for (const [gap, took] of [[300, 300], [100, Math.ceil(1.75 * 874 / 0.48)]]) {
    const r = await pacedSync({ gap, took, stall: 2000, end: 1500 + 4 * Math.ceil(874 / 48) * gap });
    const at = `gap ${gap}: ${JSON.stringify({ ms: r.ms, most: r.most, asked: r.asked, told: r.told, fairTold: r.fairTold })}`;
    assert.deepEqual([r.same, r.height, r.closed, r.faults], [true, 12, [null, null, null], []], at);
    assert.ok(r.most >= 3 && r.most <= PEER.syncSameMost, `${at}: asked for the stretch at once`);
    // The fair one is asked only for what is left of the three's stretch (blocks 5 to 8: from 6
    // when the three brought block 5 while the host stood still). Who is told to end an
    // answer (`told`, `fairTold`) is the rule's choice: any of them may be, and is not hung up on.
    assert.ok(r.asked.every((from) => from >= 5 && from <= 8), `${at}: the fair one asked`);
  }
});

test('a host that stands still past the answer wait does not fault the peers whose answers came meanwhile: the timers that fire late judge only after the node has read what waits, and the sync is over with no one hung up on (PROT round 7, the stall finding)', async () => {
  // The slow pace scene, with the host standing still 61 seconds (the answer wait is 60 here,
  // 30 by the rule) just as the fair one's fourth block is sent. The two asked for that block
  // bring it with the fair one, and all the pieces of the three come in the stall: every peer
  // asked for something has sent it, and it waits on the node's sockets. When the timers fire,
  // late, every answer's time is out; what came in time must be read before anyone is judged.
  assert.equal(PEER.requestMs, 30_000);
  const r = await pacedSync({ gap: 300, took: 300, stall: 61_000, all: true, end: 1500 + 4 * Math.ceil(874 / 48) * 300 });
  assert.deepEqual([r.same, r.height, r.everyone, r.faults], [true, 12, r.everyone.map(() => null), []]);
});

// A new node, with no block of any peer taken into its chain yet. Three peers are asked
// for its first four blocks, and `senders` of them send junk, a whole piece every 300 ms,
// of a message 40 pieces long: twelve seconds for the message, and until it is whole no
// check can tell it is junk. Another peer brought the four blocks after those at once,
// blocks that are well formed and are not the blocks of their headers, and is asked no
// more. Then a fair peer comes. (400 ms without a whole piece here, 5 seconds by the rule.
// The node's peer layer reads the test's clock.)
async function junkSync({ senders }) {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 8; i++) h.mine();
  const time = peerTime();
  const n = await peerNode(clock, { time, limits: { requestMs: 60_000, syncGraceMs: 60, syncSwapMs: 400, syncPaceMs: 100, chunkBytes: 48 } });
  n.peers.limits.maxBlocksAsk = 4;
  const rs = [];
  const answer = answering(h, rs);
  let react = () => false;
  const between = async () => {
    await answer();
    if (react()) await answer();
  };
  const paced = pacer(time, between);
  const come = async (i) => {
    const r = await rogue(n, { from: `127.0.${110 + i}.1` });
    rs.push(r);
    r.send(tipOf(h));
    return r;
  };
  const asked = async (r, k) => {
    assert.ok(await paced.run(time.ms + 1000, () => blockAsks(r).length === k), 'asked');
    return blockAsks(r)[k - 1].from;
  };
  const total = 48 * 40;
  const junk = (r) => {
    let at = 0;
    const one = () => {
      if (at >= total - 48 || r.closed !== null) return false;
      r.raw(peerFrame({ t: T.chunk, total, at, bytes: Buffer.alloc(48, 0xff) }));
      at += 48;
      return true;
    };
    one();
    paced.add(300, one);
  };
  const j1 = await come(1);
  assert.equal(await asked(j1, 1), 1);
  if (senders >= 1) junk(j1);
  // The one that brings the next four at once: each the block of the height four
  // below. Whole, well formed, and not taken: they wait for the first four.
  const liar = await come(0);
  assert.equal(await asked(liar, 1), 5);
  for (let height = 5; height <= 8; height++) liar.raw(peerFrame(peerSay.block(height, h.node.serve(height - 4))));
  assert.equal(await asked(liar, 2), 1);
  liar.send({ t: T.gone, what: T.getBlocks });
  const j2 = await come(2);
  assert.equal(await asked(j2, 1), 1);
  if (senders >= 2) junk(j2);
  const j3 = await come(3);
  assert.equal(await asked(j3, 1), 1);
  if (senders >= 3) junk(j3);
  assert.deepEqual([n.peers.sync.asks.size, n.node.height], [3, 0]);
  // The fair peer comes. When is it asked? What it is asked for it brings at once.
  const from = time.ms;
  const fair = await come(4);
  let ms = null;
  let done = 0;
  react = () => {
    if (ms === null && blockAsks(fair).length > 0) ms = time.ms - from;
    let sent = false;
    for (; done < blockAsks(fair).length; done++, sent = true) {
      const { from: at, count } = blockAsks(fair)[done];
      for (let height = at; height < at + count; height++) fair.raw(blockOf(h, height));
    }
    return sent;
  };
  await paced.run(from + 5000, () => same(n, h));
  return { ms, same: same(n, h), asked: blockAsks(fair).map((a) => a.from), closed: [j1, j2, j3, fair].map((r) => r.closed), liar: liar.closed, faults: n.faults() };
}

for (const senders of [1, 3]) {
  test(`${senders === 1 ? 'one peer that sends junk a piece at a time, beside two that send nothing,' : 'three peers that send junk a piece at a time'} on a new node's first stretch, with no pace to measure by, ${senders === 1 ? 'does' : 'do'} not hold it for a whole message: after three waits without a whole block a free peer is asked as well; and blocks that only came whole are no pace (C-897 item 2)`, async () => {
    assert.deepEqual([PEER.syncWholeTimes, PEER.syncSwapMs], [3, 5000]);
    const r = await junkSync({ senders });
    // The fair peer is asked for the first four blocks three waits (1200 ms here) after
    // the last of the three was asked: not at once (the blocks that came at once from
    // the other peer were not taken, and are no pace to call the three slow by), and
    // not when the junk message would be whole (twelve seconds). No one of the three
    // is hung up on: nothing they sent could be checked yet.
    assert.ok(r.ms !== null && r.ms >= 1000 && r.ms < 2200, `asked after ${r.ms} ms`);
    assert.deepEqual([r.same, r.asked[0], r.closed], [true, 1, [null, null, null, null]]);
  });
}
