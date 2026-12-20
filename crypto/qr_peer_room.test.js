// The space a node's connections share (crypto/qr/peer.js PeerRoom; QR-DESIGN section 34,
// C-861 item 4): what a node holds of the answers it is serving, and of what it has asked for
// in pieces. Half of each space is in equal parts, one for each connection, and half is
// spare: a connection that holds much, or holds it long, takes the spare and its own part,
// and never the part of another.
import test from 'node:test';
import assert from 'node:assert/strict';
import { PeerRoom, ServeCache, peerBlockMost, peerPartsMost, peerFrame, peerSay } from './qr/peer.js';
import { devNode, walletKeys, honestNodeMiner } from './qr/dev_kit.js';

test('a space the connections share: each has its own part of one half, and the other half is spare', () => {
  let limit = 1000;
  const room = new PeerRoom(() => limit);
  const [a, b, c] = [room.holder(), room.holder(), room.holder()];
  assert.deepEqual([a, room.used, room.spare], [{ own: 0, spare: 0 }, 0, 0]);
  // Two connections: 250 bytes each of their own, and 500 spare.
  assert.deepEqual([room.place(a, 250, 2), room.place(a, 251, 2), room.place(a, 500, 2), room.place(a, 501, 2)], ['own', 'spare', 'spare', null]);
  room.take(a, 'spare', 500);
  assert.deepEqual([a, room.used, room.spare], [{ own: 0, spare: 500 }, 500, 500]);
  // One connection has used up the spare. The other still has its own part, and no more.
  assert.deepEqual([room.place(b, 250, 2), room.place(b, 251, 2)], ['own', null]);
  room.take(b, 'own', 200);
  assert.deepEqual([room.place(b, 50, 2), room.place(b, 51, 2), room.used], ['own', null, 700]);
  // The first has its own part besides, like any connection.
  assert.deepEqual([room.place(a, 250, 2), room.place(a, 251, 2)], ['own', null]);
  // More connections, smaller parts: four have 125 bytes each.
  assert.deepEqual([room.place(c, 125, 4), room.place(c, 126, 4), room.place(b, 1, 4)], ['own', null, null]);
  // What is given back is there again: of the spare, and of a part.
  room.give(a, 'spare', 300);
  assert.deepEqual([a, room.used, room.spare, room.place(c, 300, 4), room.place(c, 301, 4)], [{ own: 0, spare: 200 }, 400, 200, 'spare', null]);
  room.give(b, 'own', 200);
  assert.deepEqual([b, room.used, room.place(b, 125, 4)], [{ own: 0, spare: 0 }, 200, 'own']);
  // A connection that ends gives back all it held.
  room.take(a, 'own', 100);
  room.drop(a);
  assert.deepEqual([a, room.used, room.spare], [{ own: 0, spare: 0 }, 0, 0]);
  // The limit is read when it is asked: a node's limits are its own to change.
  limit = 100;
  assert.deepEqual([room.place(c, 25, 2), room.place(c, 26, 2), room.place(c, 50, 2), room.place(c, 51, 2)], ['own', 'spare', 'spare', null]);
  // Nothing is taken past the whole, whatever the parts would allow (they are worked out as
  // connections come and go, and need not add up): with 80 of 100 bytes held, a connection
  // has room for 20 more and not 21, in its own part or in the spare.
  room.take(a, 'own', 50);
  room.take(b, 'own', 30);
  assert.deepEqual([room.used, room.place(c, 20, 2), room.place(c, 21, 2), room.spareFor(20), room.spareFor(21), room.place(c, 21, 1)], [80, 'own', null, true, false, null]);
  room.drop(a);
  room.drop(b);
  // The spare by itself: half of the whole.
  assert.deepEqual([room.spareFor(50), room.spareFor(51)], [true, false]);
  // No connection counted is one connection; no room is no room.
  assert.deepEqual([room.place(c, 50, 0), room.place(c, 51, 0)], ['own', null]);
  limit = 0;
  assert.deepEqual([room.place(c, 0, 1), room.place(c, 1, 1)], ['own', null]);
});

test('how long a block may be as a peer sends it is known from its head: no block is longer', () => {
  // The bound is what the node goes by before it makes an answer: the shares, the count and
  // the bytes of the transactions that the header-bound template names, the list it names for
  // the next block, and the shares it seats (SY-15 A).
  const s = devNode();
  const miner = honestNodeMiner({ node: s.node, keys: walletKeys(), clock: s.clock });
  for (let i = 0; i < 12; i++) miner.mine();
  miner.settle();
  for (let h = 1; h <= s.node.height; h++) {
    const sizes = s.node.sizes(h);
    const served = s.node.serve(h);
    assert.deepEqual([Object.keys(sizes).length, sizes.shares, sizes.txs, sizes.bytes, sizes.next, sizes.seats], [5, served.shares.length, served.body.items.length, Number(served.template.bytes), served.next.length, served.seats.length]);
    const wire = peerFrame(peerSay.block(h, served));
    const most = peerBlockMost(sizes.shares, sizes.txs, sizes.bytes, sizes.next, sizes.seats);
    assert.ok(wire.length <= most && most <= wire.length + 1024 + sizes.bytes, `height ${h}: ${wire.length} of ${most}`);
  }
  // A block's bound is that of its parts and what is around a block besides.
  assert.ok(peerBlockMost(3, 5, 7000) > peerPartsMost(3, 5, 7000));
  assert.equal(peerBlockMost(3, 5, 7000) - peerBlockMost(0, 0, 0), peerPartsMost(3, 5, 7000) - peerPartsMost(0, 0, 0));
  // A seat is a share whole, as long as one the block commits.
  assert.equal(peerBlockMost(1, 5, 7000, 0, 2), peerBlockMost(3, 5, 7000));
});

test('the long answers a node keeps to serve from: in the spare half and no more, the one used longest ago going first', () => {
  let limit = 1000;
  const room = new PeerRoom(() => limit);
  const cache = new ServeCache(room);
  const bytes = (n, fill) => Buffer.alloc(n, fill);
  assert.deepEqual([cache.get('a'), cache.bytes], [null, 0]);
  assert.deepEqual([cache.put('a', bytes(200, 1)), cache.put('b', bytes(200, 2)), cache.bytes, room.used, room.spare], [true, true, 400, 400, 400]);
  // Reading one makes it the newest. A third that does not fit beside both puts out the
  // one used longest ago, and only that one.
  assert.equal(cache.get('a')[0], 1);
  assert.deepEqual([cache.put('c', bytes(200, 3)), cache.get('b'), cache.get('a')?.length, cache.get('c')?.length, cache.bytes, room.spare], [true, null, 200, 200, 400, 400]);
  // One as long as the spare half puts out all the others; one longer is not kept, and
  // puts nothing out.
  assert.deepEqual([cache.put('d', bytes(500, 4)), cache.get('a'), cache.get('c'), cache.bytes], [true, null, null, 500]);
  assert.deepEqual([cache.put('e', bytes(501, 5)), cache.get('e'), cache.get('d')?.length, cache.bytes, room.used], [false, null, 500, 500, 500]);
  // Put again under its name, an answer takes the place of what was there.
  assert.deepEqual([cache.put('d', bytes(100, 6)), cache.get('d')[0], cache.bytes, room.used], [true, 6, 100, 100]);
  // What connections hold in the spare leaves that much less to keep; and nothing is kept
  // past the whole.
  const conn = room.holder();
  room.take(conn, 'spare', 350);
  assert.deepEqual([cache.put('f', bytes(60, 7)), cache.get('d'), cache.bytes, room.spare], [true, null, 60, 410]);
  room.give(conn, 'spare', 350);
  room.take(conn, 'own', 900);
  assert.deepEqual([cache.put('g', bytes(101, 8)), cache.get('f')?.length, cache.bytes, room.used], [false, 60, 60, 960]);
  assert.deepEqual([cache.put('g', bytes(100, 8)), cache.bytes, room.used], [true, 100, 1000]);
  cache.remove('g');
  cache.remove('nothing');
  assert.deepEqual([cache.bytes, room.used, room.spare], [0, 900, 0]);
  limit = 0;
  assert.equal(cache.put('h', bytes(1, 9)), false);
});

test('a long answer is held for a connection that read from it last, within the time for that, and not put out for another; a connection holds one, and none when it is gone; what may go goes, the one used longest ago first (C-867 item 4, C-883 item 5)', () => {
  let limit = 2000;
  const room = new PeerRoom(() => limit);
  let t = 1000;
  const cache = new ServeCache(room, { now: () => t, holdMs: () => 30 });
  const wire = (n, fill) => Buffer.alloc(n, fill);
  // The spare half is 1000: two answers of 400 fit, a third does not. Each has a reader.
  assert.deepEqual([cache.put('a', wire(400, 1), 'p'), cache.put('b', wire(400, 2), 'q')], [true, true]);
  t += 10;
  assert.equal(cache.get('a', 'p').length, 400);
  // Both were read from within the last 30, each by its connection: neither goes for a
  // third, which is not kept.
  t += 10;
  assert.deepEqual([cache.put('c', wire(400, 3), 'r'), cache.get('c', 'r'), cache.bytes], [false, null, 800]);
  assert.deepEqual([cache.get('b', 'q')[0], cache.get('a', 'p')[0]], [2, 1]);
  // 30 after a connection last read from it an answer may go. `b` was used before `a`:
  // it goes first, and one going is enough.
  t += 30;
  assert.deepEqual([cache.put('c', wire(400, 3), 'r'), cache.get('b', 'q'), cache.get('a', 'p')?.[0], cache.get('c', 'r')?.[0], cache.bytes], [true, null, 1, 3, 800]);
  // One that is held and one that may go: only the one that may go goes, and an answer
  // that needs the room of both is not kept.
  t += 29;
  assert.equal(cache.get('c', 'r').length, 400);
  t += 1;
  assert.deepEqual([cache.put('d', wire(700, 4), 's'), cache.bytes, cache.get('a', 'p')?.[0]], [false, 800, 1]);
  t += 100;
  assert.deepEqual([cache.put('d', wire(700, 4), 's'), cache.bytes, cache.get('a', 'p'), cache.get('c', 'r')], [true, 700, null, null]);

  // One connection reads from one answer and then from another, at once: it holds the
  // second, and the first may go for a third.
  limit = 2000;
  const one = new ServeCache(new PeerRoom(() => limit), { now: () => t, holdMs: () => 30 });
  assert.deepEqual([one.put('a', wire(400, 1), 'p'), one.put('b', wire(400, 2), 'p'), one.get('a', 'p')?.[0], one.get('b', 'p')?.[0]], [true, true, 1, 2]);
  assert.deepEqual([one.put('c', wire(400, 3), 'q'), one.get('a', 'q'), one.bytes], [true, null, 800]);
  // Two connections hold one each now: nothing goes for a third.
  assert.deepEqual([one.put('e', wire(400, 5), 'r'), one.bytes], [false, 800]);
  // An answer two connections read from is held while either does: when one of them
  // reads from another, the other holds it still.
  assert.equal(one.get('b', 'q')[0], 2);
  assert.equal(one.get('c', 'q')[0], 3);
  assert.deepEqual([one.put('e', wire(400, 5), 'r'), one.bytes], [false, 800]);
  // A connection that is gone holds nothing: what it held goes.
  one.drop('p');
  assert.deepEqual([one.put('e', wire(400, 5), 'r'), one.get('b', 'r'), one.get('c', 'q')?.[0], one.bytes], [true, null, 3, 800]);
  // With no time of holding (the default), the answer used longest ago always goes.
  const plain = new ServeCache(new PeerRoom(() => limit));
  assert.deepEqual([plain.put('a', wire(600, 1), 'p'), plain.put('b', wire(600, 2), 'q'), plain.get('a', 'p'), plain.get('b', 'q')?.length], [true, true, null, 600]);
});

test('a kept answer longer than the shares of its readers is held for less time, as much less as it is longer; one that more connections read is held for longer (C-884 item 3)', () => {
  // The spare half is 400, and four connections share what is kept: a share is 100.
  const wire = (n, fill) => Buffer.alloc(n, fill);
  let t = 1000;
  const fresh = () => new ServeCache(new PeerRoom(() => 800), { now: () => t, holdMs: () => 30, parts: () => 4 });
  // An answer of 300, three shares, with one reader: held for a third of the 30.
  let cache = fresh();
  assert.equal(cache.put('a', wire(300, 1), 'p'), true);
  t += 9;
  assert.deepEqual([cache.put('b', wire(300, 2), 'q'), cache.get('a', 'x')?.[0]], [false, 1]);
  cache = fresh();
  assert.equal(cache.put('a', wire(300, 1), 'p'), true);
  t += 10;
  assert.deepEqual([cache.put('b', wire(300, 2), 'q'), cache.get('a', 'x'), cache.get('b', 'q')?.[0]], [true, null, 2]);
  // With two readers: for two thirds of it, from when it was last read from.
  cache = fresh();
  assert.equal(cache.put('a', wire(300, 1), 'p'), true);
  t += 5;
  assert.equal(cache.get('a', 'q')[0], 1);
  t += 19;
  assert.equal(cache.put('b', wire(300, 2), 'r'), false);
  t += 1;
  assert.deepEqual([cache.put('b', wire(300, 2), 'r'), cache.get('a', 'x')], [true, null]);
  // With three readers it is no longer than their shares: held for all of the 30, as an
  // answer of one share is with one reader.
  cache = fresh();
  assert.equal(cache.put('a', wire(300, 1), 'p'), true);
  assert.deepEqual([cache.get('a', 'q')[0], cache.get('a', 'r')[0]], [1, 1]);
  t += 29;
  assert.equal(cache.put('b', wire(300, 2), 's'), false);
  t += 1;
  assert.equal(cache.put('b', wire(300, 2), 's'), true);
  cache = fresh();
  assert.deepEqual([cache.put('a', wire(100, 1), 'p'), cache.put('c', wire(50, 3), 'q')], [true, true]);
  t += 29;
  assert.deepEqual([cache.put('b', wire(300, 2), 's'), cache.bytes], [false, 150]);
  t += 1;
  assert.deepEqual([cache.put('b', wire(300, 2), 's'), cache.bytes, cache.get('a', 'x')], [true, 350, null]);
});

test('a kept answer is held for a reader for no less than the floor, however long it is: a reader that goes on taking pieces keeps its answer (C-894 item 4)', () => {
  // The spare half is 1200, and twelve connections share what is kept: a share is 100. An
  // answer of 1200 is twelve shares long, held for one reader for a twelfth of the 30:
  // 2.5. With a floor of 10 it is held for 10.
  const wire = (n, fill) => Buffer.alloc(n, fill);
  let t = 1000;
  const fresh = (floorMs) => new ServeCache(new PeerRoom(() => 2400), { now: () => t, holdMs: () => 30, floorMs: () => floorMs, parts: () => 12 });
  let cache = fresh(10);
  assert.equal(cache.put('a', wire(1200, 1), 'p'), true);
  t += 9.5;
  assert.deepEqual([cache.put('b', wire(1200, 2), 'q'), cache.get('a', 'p')?.[0]], [false, 1]);
  // (Read from again: held from then.)
  t += 9.5;
  assert.equal(cache.put('b', wire(1200, 2), 'q'), false);
  t += 0.5;
  assert.deepEqual([cache.put('b', wire(1200, 2), 'q'), cache.get('a', 'p'), cache.get('b', 'q')?.[0]], [true, null, 2]);
  // With no floor: for its 2.5.
  cache = fresh(0);
  assert.equal(cache.put('a', wire(1200, 1), 'p'), true);
  t += 2;
  assert.equal(cache.put('b', wire(1200, 2), 'q'), false);
  t += 0.5;
  assert.equal(cache.put('b', wire(1200, 2), 'q'), true);
  // The floor is not a longer hold for an answer that is held for longer anyway (one of
  // two shares: 15), and nothing is held past the 30 (a floor of 40 holds for 30).
  cache = fresh(10);
  assert.equal(cache.put('a', wire(200, 1), 'p'), true);
  assert.equal(cache.put('c', wire(1000, 3), 'r'), true);
  t += 14.5;
  cache.get('c', 'r');
  assert.equal(cache.put('b', wire(200, 2), 'q'), false);
  t += 0.5;
  assert.equal(cache.put('b', wire(200, 2), 'q'), true);
  cache = fresh(40);
  assert.equal(cache.put('a', wire(1200, 1), 'p'), true);
  t += 29.5;
  assert.equal(cache.put('b', wire(1200, 2), 'q'), false);
  t += 0.5;
  assert.equal(cache.put('b', wire(1200, 2), 'q'), true);
});
