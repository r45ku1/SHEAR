// Long answers between nodes (C-853 item 2; QR-DESIGN section 34). A block may be 48 MiB and a
// frame of the link is 16 MiB at most, so a block or a parts answer longer than a piece is
// sent in pieces and put together by the peer that asked. Blocks are asked for by bytes as
// well as by count, each message of an answer is made only as the socket takes the one before
// (crypto/qr_link_socket.test.js holds that for the link), and an answer in pieces has time
// by its size. Pieces are small here so that the blocks of a test chain need them.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { PEER, PeerRoom, QPeers, PEER_MSG as T, peerFrame, peerSay, peerChunks, peerBlockMost } from './qr/peer.js';
import { linkBucket, linkSealedBytes } from './qr/link.js';
import { wireDecode } from './qr/wire.js';
import { newClock, closePeers, peerNode as node, join, pause, settled, same, rogue, thrownOut, stateOf, back } from './qr_dev/peer_kit.js';

after(closePeers);
const PIECE = 512;
const blockWire = (x, h) => peerFrame(peerSay.block(h, x.node.serve(h)));
const piecesOf = (wire) => [...peerChunks(wire, PIECE)];

// What a peer sent, with every answer in pieces put together again; each piece is checked.
function whole(frames) {
  const out = [];
  let parts = null;
  for (const f of frames) {
    const m = wireDecode(f);
    // (Another message may come between the pieces of an answer: a new tip, say.)
    if (m.t !== T.chunk) {
      assert.ok(f.length <= PIECE);
      out.push(f);
      continue;
    }
    parts ??= { total: m.total, at: 0, got: [] };
    assert.deepEqual([m.total, m.at, m.bytes.length], [parts.total, parts.at, Math.min(PIECE, parts.total - parts.at)]);
    assert.ok(m.total > PIECE);
    parts.got.push(m.bytes);
    parts.at += m.bytes.length;
    if (parts.at === parts.total) {
      out.push(Buffer.concat(parts.got));
      parts = null;
    }
  }
  return parts === null ? out : null;
}
// A chain of some forty blocks, each longer than a piece, and one (with four transactions)
// of many pieces: `big` is its height.
async function chain(clock, limits = {}) {
  const a = await node(clock, { limits: { chunkBytes: PIECE, ...limits } });
  a.fund(4);
  for (let i = 0; i < 2; i++) a.mine();
  const top = a.node.height;
  let big = 1;
  for (let h = 1; h <= top; h++) if (blockWire(a, h).length > blockWire(a, big).length) big = h;
  assert.ok(top > 20 && big > 3 && big < top && blockWire(a, big).length > 8 * PIECE && blockWire(a, 1).length > PIECE);
  return Object.assign(a, { top, big });
}
// The rogue asks, and gets these messages back (whole again), and no more.
async function answerTo(r, ask, count) {
  const base = r.frames.length;
  r.send(ask);
  await settled(() => whole(r.frames.slice(base))?.length === count, `${count} messages`);
  await pause(80);
  return whole(r.frames.slice(base));
}

test('a block longer than a piece crosses the link in pieces, and blocks come up to the bytes asked for', async () => {
  const clock = newClock();
  const a = await chain(clock);
  const { top, big } = a;
  const wires = [];
  for (let h = 1; h <= top; h++) wires.push(blockWire(a, h));
  // (A node's own pieces are sized so that one fills a padded frame of the link of 1 MiB.)
  const full = [...peerChunks(Buffer.alloc(3 * PEER.chunkBytes), PEER.chunkBytes)];
  assert.deepEqual(full.map((f) => [f.length <= 2 ** 20, linkBucket(f.length)]), [[true, 2 ** 20], [true, 2 ** 20], [true, 2 ** 20]]);
  const r = await rogue(a);
  // Bytes that the first two blocks do not reach: three blocks come, each as its node holds it.
  const budget = wires[0].length + wires[1].length + 1;
  assert.deepEqual(await answerTo(r, { t: T.getBlocks, from: 1, count: 16, bytes: budget }, 3), wires.slice(0, 3));
  // One block always comes; with bytes enough, as many as were asked for.
  assert.deepEqual(await answerTo(r, { t: T.getBlocks, from: 2, count: 16, bytes: 0 }, 1), [wires[1]]);
  assert.deepEqual(await answerTo(r, { t: T.getBlocks, from: big - 2, count: 8, bytes: PEER.askBytes }, 8), wires.slice(big - 3, big + 5));
  // Past the tip: what is there, then `gone`.
  assert.deepEqual(await answerTo(r, { t: T.getBlocks, from: top, count: 2, bytes: PEER.askBytes }, 2), [wires[top - 1], peerFrame({ t: T.gone, what: T.getBlocks })]);
  // The parts of a block, asked for by place, come in pieces too.
  const block = a.node.block(big);
  const places = block.body.items.map((_, i) => i);
  assert.ok(places.length >= 2);
  const parts = peerFrame(peerSay.parts(block.id, [], block.body.items));
  assert.ok(parts.length > 2 * PIECE);
  assert.deepEqual(await answerTo(r, peerSay.getParts(block.id, [], places), 1), [parts]);
  assert.equal(r.closed, null);
  // A node takes the whole chain that way, with a small allowance of bytes for each ask.
  const b = await node(clock, { limits: { chunkBytes: PIECE, askBytes: budget } });
  await join(b, a);
  await settled(() => same(a, b), 'synced');
  assert.ok(b.peers.stats.framesIn > wires.reduce((n, w) => n + Math.floor(w.length / PIECE), 0));
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('pieces that no honest node sends: the sender is hung up on, and nothing of them is held', async () => {
  const clock = newClock();
  const honest = await chain(clock);
  const { top, big } = honest;
  const good = piecesOf(blockWire(honest, big)).map((f) => wireDecode(f));
  const total = good[0].total;
  const limits = { chunkBytes: PIECE, maxMessage: total + 1000 };
  assert.ok(good.length >= 4 && total < limits.maxMessage);
  const headers = wireDecode(peerFrame({ t: T.headers, from: 1, headers: honest.node.headers(1, top) }));
  const bad = {
    'the first piece is not the first': [good[1]],
    'a size no answer in pieces has': [{ ...good[0], total: PIECE }],
    'a size above any answer': [{ ...good[0], total: limits.maxMessage + 1 }],
    'a short piece': [{ ...good[0], bytes: good[0].bytes.subarray(0, 100) }],
    'a long piece': [{ ...good[0], bytes: Buffer.concat([good[0].bytes, good[1].bytes]) }],
    'another size on the way': [good[0], { ...good[1], total: total + 1 }],
    'a piece left out': [good[0], good[2]],
    'a piece twice': [good[0], good[0]],
    'a last piece past the end': [...good.slice(0, -1), { ...good.at(-1), bytes: Buffer.concat([good.at(-1).bytes, Buffer.alloc(1)]) }],
    'pieces of no message': piecesOf(randomBytes(3 * PIECE)).map((f) => wireDecode(f)),
    'pieces of a message that is no answer': piecesOf(peerFrame(headers)).map((f) => wireDecode(f)),
    'pieces of pieces': piecesOf(peerFrame({ t: T.chunk, total: 5 * PIECE, at: 0, bytes: Buffer.alloc(3 * PIECE) })).map((f) => wireDecode(f)),
  };
  for (const [name, sent] of Object.entries(bad)) {
    const n = await node(clock, { limits });
    const r = await rogue(n, { hello: { work: honest.node.work, height: top, tip: honest.node.tip.id } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send(headers);
    await settled(() => r.asked(T.getBlocks).length === 1, 'asked for blocks');
    assert.deepEqual(r.asked(T.getBlocks)[0], { t: T.getBlocks, from: 1, count: Math.min(16, top), bytes: 16 * 1024 * 1024 }, name);
    for (const m of sent) r.send(m);
    await thrownOut(n, r, 'chunk', { state: stateOf(n.node), height: 0 });
  }
  // A whole block as one piece, to a node whose pieces are longer than it: no node sends
  // in pieces what fits in one.
  {
    const n = await node(clock, { limits: { chunkBytes: 1024 } });
    const r = await rogue(n, { hello: { work: honest.node.work, height: top, tip: honest.node.tip.id } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send(headers);
    await settled(() => r.asked(T.getBlocks).length === 1, 'asked for blocks');
    const first = blockWire(honest, 1);
    assert.ok(first.length < 1024);
    r.send({ t: T.chunk, total: first.length, at: 0, bytes: first });
    await thrownOut(n, r, 'chunk', { state: stateOf(n.node), height: 0 });
  }
  // A piece when no block or parts answer is owed: before any ask, and in place of headers.
  for (const asking of [false, true]) {
    const n = await node(clock, { limits });
    const r = await rogue(n, asking ? { hello: { work: honest.node.work, height: top, tip: honest.node.tip.id } } : {});
    if (asking) await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send(good[0]);
    await thrownOut(n, r, 'unasked_chunk', { state: stateOf(n.node), height: 0 });
  }
  // The same pieces as they are: the block is taken.
  const n = await node(clock, { limits });
  const r = await rogue(n, { hello: { work: honest.node.work, height: top, tip: honest.node.tip.id } });
  await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
  r.send(headers);
  await settled(() => r.asked(T.getBlocks).length === 1, 'asked for blocks');
  for (let h = 1; h <= top; h++) for (const f of piecesOf(blockWire(honest, h))) r.raw(f);
  await settled(() => same(n, honest), 'taken');
  assert.deepEqual(n.faults(), []);
  // A peer that asks and does not read: at most one more answer waits behind the one being
  // sent, and the ask after that is a fault. Nothing is made for it meanwhile.
  const tight = await chain(clock, { sendAhead: 2048 });
  const slow = await rogue(tight);
  slow.socket.pause();
  const asks = tight.peers.stats.framesIn;
  for (let i = 0; i < 1500; i++) slow.send({ t: T.getBlocks, from: tight.big - 1, count: 16, bytes: PEER.askBytes });
  await settled(() => tight.faults().length > 0, 'dropped');
  assert.deepEqual([tight.faults(), tight.peers.list()], [['ask_overlap'], []]);
  // It went as any peer at fault goes: the close was seen, and nothing broke on the way.
  assert.deepEqual(tight.events.filter((e) => e.type === 'closed' || e.type === 'error').map((e) => [e.type, e.reason]), [['closed', 'fault:ask_overlap']]);
  assert.ok(tight.peers.stats.framesIn - asks < 1500);
  // What was made for it: no more than the system's buffers and the bound took.
  assert.ok(tight.peers.stats.bytesOut < 32 * 1024 * 1024, `sent ${tight.peers.stats.bytesOut}`);
  slow.socket.resume();
});

// What a rogue's link gives its socket goes on `part` bytes every `everyMs`, and no faster.
function trickle(r, part, everyMs) {
  const direct = r.socket.write.bind(r.socket);
  let waiting = Buffer.alloc(0);
  r.socket.write = (bytes, done) => {
    waiting = Buffer.concat([waiting, bytes]);
    if (typeof done === 'function') done();
    return true;
  };
  const timer = setInterval(() => {
    if (waiting.length === 0) return;
    direct(waiting.subarray(0, part));
    waiting = waiting.subarray(part);
  }, everyMs);
  return {
    left: () => waiting.length,
    stop: () => { clearInterval(timer); waiting = Buffer.alloc(0); },
    end: () => { clearInterval(timer); r.socket.write = direct; },
  };
}

test('an answer is waited for while its bytes come: a block sent a few bytes at a time is taken, however long it takes; a sender that stops, or sends other things and no answer, is hung up on (C-867 item 2)', async () => {
  const clock = newClock();
  const honest = await chain(clock);
  const { top, big } = honest;
  const headers = { t: T.headers, from: 1, headers: honest.node.headers(1, top) };
  const greet = { hello: { work: honest.node.work, height: top, tip: honest.node.tip.id } };
  // 400 ms for an answer. A piece is as long as a block may be here, so the long block is
  // one frame; and it is sent 256 bytes every 50 ms: 5 KiB a second.
  const start = async () => {
    const n = await node(clock, { limits: { requestMs: 400 } });
    const r = await rogue(n, greet);
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send(headers);
    await settled(() => r.asked(T.getBlocks).length === 1, 'asked for blocks');
    for (let h = 1; h < big; h++) r.raw(blockWire(honest, h));
    await pause(50);
    assert.deepEqual([n.faults(), r.closed], [[], null]);
    return { n, r };
  };
  const wire = blockWire(honest, big);
  assert.ok(wire.length > 20 * 256, `${wire.length} bytes`);
  const one = await start();
  const slow = trickle(one.r, 256, 50);
  const began = Date.now();
  one.r.raw(wire);
  await settled(() => slow.left() === 0, 'sent');
  // (More than twice the time an answer has, and no part of it 400 ms after the one before.)
  assert.ok(Date.now() - began > 900, `${Date.now() - began} ms`);
  slow.end();
  for (let h = big + 1; h <= top; h++) one.r.raw(blockWire(honest, h));
  await settled(() => same(one.n, honest), 'taken');
  assert.deepEqual([one.n.faults(), one.r.closed], [[], null]);

  // The same, and the sender stops in the middle of the frame: 400 ms after the last
  // bytes came it is hung up on, not sooner.
  const two = await start();
  const stops = trickle(two.r, 256, 50);
  two.r.raw(wire);
  await pause(700);
  assert.deepEqual([two.n.faults(), two.r.closed], [[], null]);
  stops.stop();
  const from = Date.now();
  await thrownOut(two.n, two.r, 'no_block');
  const took = Date.now() - from;
  assert.ok(took >= 330 && took < 750, `${took} ms`);

  // A sender that sends whole messages which are no answer (its tip, again and again) and
  // not a byte of the block: they do not give the answer more time.
  const three = await start();
  const since = Date.now();
  const chatter = setInterval(() => three.r.send({ t: T.tip, tip: honest.node.tip.id, height: top, work: honest.node.work }), 100);
  try {
    await thrownOut(three.n, three.r, 'no_block');
  } finally {
    clearInterval(chatter);
  }
  // (From the last block that came, 50 ms before `since`.)
  assert.ok(Date.now() - since >= 300 && Date.now() - since < 750, `${Date.now() - since} ms`);
});

test('each piece of an answer has its own time, and each block: a peer that sends slowly is not hung up on, one that sends nothing is', async () => {
  const clock = newClock();
  const honest = await chain(clock);
  const { top, big } = honest;
  const headers = { t: T.headers, from: 1, headers: honest.node.headers(1, top) };
  const greet = { hello: { work: honest.node.work, height: top, tip: honest.node.tip.id } };
  // 400 ms for an answer, for each block of it, and for each piece of a block.
  const limits = { chunkBytes: PIECE, requestMs: 400 };
  const start = async (more = {}) => {
    const n = await node(clock, { limits: { ...limits, ...more } });
    const r = await rogue(n, greet);
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send(headers);
    await settled(() => r.asked(T.getBlocks).length === 1, 'asked for blocks');
    return { n, r };
  };
  // The first blocks 250 ms after one another, each whole (pieces are long for this node):
  // the answer takes far longer than 400 ms.
  const one = await start({ chunkBytes: 1024 * 1024 });
  for (let h = 1; h <= top; h++) {
    if (h <= 4) await pause(250);
    one.r.raw(blockWire(honest, h));
  }
  await settled(() => same(one.n, honest), 'taken');
  assert.deepEqual(one.n.faults(), []);
  const pieces = piecesOf(blockWire(honest, big));
  assert.ok(pieces.length > 40);
  const upTo = async (x) => {
    for (let h = 1; h < big; h++) for (const f of piecesOf(blockWire(honest, h))) x.r.raw(f);
    await pause(50);
    // (A block that has come whole is held as pieces no more, though more of the answer is
    // to come.)
    assert.deepEqual([x.n.faults(), x.r.closed, x.n.peers.joining], [[], null, 0]);
  };
  // A long block in pieces that come 300 ms after one another: 1.7 KiB a second, and three
  // seconds for the first ten, many times the 400 ms. No piece is late, however long the
  // whole takes (C-864 item 5: before, a block had its size at 64 KiB a second and no more).
  const two = await start();
  await upTo(two);
  for (let i = 0; i < 10; i++) {
    two.r.raw(pieces[i]);
    await pause(300);
  }
  assert.deepEqual([two.n.faults(), two.r.closed], [[], null]);
  for (const f of pieces.slice(10)) two.r.raw(f);
  for (let h = big + 1; h <= top; h++) for (const f of piecesOf(blockWire(honest, h))) two.r.raw(f);
  await settled(() => same(two.n, honest), 'taken');
  assert.deepEqual(two.n.faults(), []);
  // Pieces that stop: the next was due 400 ms after the last. The sender goes then, not
  // sooner.
  const three = await start();
  await upTo(three);
  three.r.raw(pieces[0]);
  await pause(250);
  three.r.raw(pieces[1]);
  const began = Date.now();
  await pause(300);
  assert.equal(three.r.closed, null);
  await thrownOut(three.n, three.r, 'no_block');
  const took = Date.now() - began;
  assert.ok(took >= 390 && took < 750, `${took} ms`);
  // A block that does not come at all has the same time.
  const four = await start();
  await pause(250);
  assert.equal(four.r.closed, null);
  await thrownOut(four.n, four.r, 'no_block');
});

test('a chain that moves under an answer ends it with `gone`, and an answer that waited behind it is then sent', async () => {
  const clock = newClock();
  const tight = await chain(clock, { sendAhead: 2048 });
  const { big } = tight;
  const ask = { t: T.getBlocks, from: big - 1, count: 16, bytes: PEER.askBytes };
  const old = [];
  for (let h = big - 1; h < big + 15; h++) old.push(blockWire(tight, h));
  const perAnswer = old.reduce((n, w) => n + piecesOf(w).length, 0);
  // A peer that asks and does not read, one ask after another, until an answer stops part
  // of the way: the system's buffers are full, and the node makes no more of it.
  const slow = await rogue(tight);
  slow.socket.pause();
  const peer = [...tight.peers.peers].find((p) => p.key === slow.key);
  const ours = madeOf(peer);
  const sentOf = () => ours.frames;
  // (An answer stands when the system takes no more of it: the node's link holds as much
  // as it may send ahead, a part of that waits on the node's socket, not taken, and the
  // reader's socket has read in all it reads before it is read from. An answer that waits
  // for its turn to be made (the node rests after making one as long as that took) does
  // not stand: it goes on. Before, an answer not whole 15 ms after it was asked for was
  // taken to stand; one that waited for its turn went on to its end, and nothing stood
  // part of the way: 'stopped at 128'.)
  const stands = () => peer.link.queued >= tight.peers.limits.sendAhead && peer.socket.writableLength > 0 && slow.socket.readableLength >= slow.socket.readableHighWaterMark;
  // (Part of the way: some of the answer made, and its last block not begun. A block that
  // is begun is sent on as it was, so an answer that stood in its last block came whole
  // when the chain moved, with no `gone`: 'gone at -1'.)
  const lastPieces = piecesOf(old.at(-1)).length;
  let asks = 0;
  let standing = false;
  while (!standing && asks < 3000) {
    slow.send(ask);
    asks += 1;
    for (;;) {
      await settled(() => (sentOf() === asks * perAnswer && !peer.link.streaming) || stands(), 'answered, or standing');
      if (!stands()) break;
      // (Seen standing at one moment: it stands if it holds still, see heldStill.)
      if (!(await heldStill(peer.socket, slow.socket, sentOf, stands))) continue;
      const made = sentOf() - (asks - 1) * perAnswer;
      if (made > 0 && made <= perAnswer - lastPieces) {
        standing = true;
        break;
      }
      // (It stands where a chain that moves would not end the answer: before any of it
      // is made, or in its last block. The reader takes a little of what came, so that
      // its socket reads in again, until the answer goes on, see goOn.)
      await goOn(peer.socket, slow.socket, sentOf, stands);
    }
  }
  // (What was sent is counted as it held still.)
  const stuck = sentOf();
  assert.ok(standing, `stopped at ${stuck}`);
  // One more ask waits behind it.
  slow.send(ask);
  await pause(50);
  assert.deepEqual([sentOf(), tight.faults()], [stuck, []]);
  // The node goes over to a heavier chain.
  const heavy = await node(clock, { limits: { chunkBytes: PIECE } });
  for (let i = 0; i < tight.top + 20; i++) heavy.mine();
  await join(tight, heavy);
  await settled(() => same(tight, heavy), 'reorganised');
  // The peer reads again. The answer it was in the middle of ends with `gone` after whole
  // blocks of the old chain only; the answer that waited is of the new chain.
  slow.socket.resume();
  const fresh = [];
  for (let h = big - 1; h < big + 15; h++) fresh.push(blockWire(tight, h));
  assert.notDeepEqual(fresh[0], old[0]);
  const gone = peerFrame({ t: T.gone, what: T.getBlocks });
  // (Of what the peer was sent, only the answers: not the greeting or a new tip.)
  const answers = () => (whole(slow.frames) ?? []).filter((f) => [T.block, T.gone].includes(wireDecode(f).t));
  await settled(() => answers().at(-1)?.equals(fresh[15]), 'all read');
  const got = answers().slice((asks - 1) * 16);
  const at = got.findIndex((f) => f.equals(gone));
  assert.ok(at >= 1 && at < 16, `gone at ${at}`);
  assert.deepEqual(got.slice(0, at), old.slice(0, at));
  assert.deepEqual(got.slice(at + 1), fresh);
  assert.deepEqual([tight.faults(), slow.closed], [[], null]);
});

test('a peer that lets what it is sent pile up is hung up on, and is a peer again at once', async () => {
  // (The room is smaller here than one answer of headers, so the first one is too much.)
  const h = await node(newClock(), { limits: { sendQueueBytes: 4000 } });
  for (let i = 0; i < 40; i++) h.mine();
  const r = await rogue(h);
  r.send({ t: T.getHeaders, locator: [] });
  await settled(() => r.closed !== null, 'dropped');
  assert.equal(r.asked(T.headers).length, 0);
  // No fault is held against it (it may only be slow): it comes again at once.
  assert.deepEqual(h.faults(), []);
  const again = await back(h, r);
  assert.equal(again.closed, null);
});

// The rogue reads nothing and asks for the long block again and again. The system's buffers
// take some answers whole; then one stands still, part of it made. Returns how many it asked.
// An answer stands when the node has read the asking and makes no more of it, and nothing
// will move it on: a part of what waits on the link waits on the node's socket, not taken
// (the system's buffers are full), the reader's socket has read in all it reads before it
// is read from (so the system takes no more), and the answer does not wait for its turn
// to be made (the node rests after making one as long as that took, and goes on after).
// (Before, an answer not whole in 250 ms was taken to stand: one that waited for its turn
// that long was taken for one that stood, with nothing of it made.) Where the node stops
// making it is its own matter: the link holds as much as it may send ahead, or the
// connection has no room left of what the node serves.
// The next ask is sent only when the answer before it has ended, all of it made and its
// stream closed, as in the case of a chain that moves under an answer. (Before, it was sent
// when all of the answer was made: with its stream not yet closed, the next ask waited
// behind it, and its stand was taken for one, with nothing of it made.) An answer that
// stands has held still (heldStill), and stands part of the way: one that stands at its
// very start, nothing of it made, or at its very end, all of it made and its stream not
// closed, goes on as the reader takes a little (goOn).
async function stood(a, r, height = a.big) {
  r.socket.pause();
  const peer = [...a.peers.peers].find((p) => p.key === r.key);
  const ask = { t: T.getBlocks, from: height, count: 1, bytes: 0 };
  const made = madeOf(peer);
  const sent = () => made.bytes;
  const one = piecesOf(blockWire(a, height)).reduce((n, f) => n + f.length, 0);
  const stands = () => peer.socket.writableLength > 0 && r.socket.readableLength >= r.socket.readableHighWaterMark && !a.peers.serveBuilds.queue.includes(peer);
  for (let i = 1; i <= 4000; i++) {
    // Where this ask's answer starts. An answer asked for before (of this same block) may
    // still be on its way, standing part made, when `stood` is called again: this one starts
    // where that one ends, not where that one stands. (Before, it was counted from where
    // that one stood. A system whose buffers then took the rest of that one and all of this
    // one left more made than one answer from there, with nothing streaming: neither
    // answered nor standing, for ever. Seen on Linux 7.0, which grows a socket's buffers to
    // 32 MiB to receive.)
    const from = sent() + (peer.link.streaming ? one - (sent() - made.start) : 0);
    r.send(ask);
    for (;;) {
      // (Its answer is being sent: the node read the ask, as the one before it had ended.)
      await settled(() => (sent() === from + one && !peer.link.streaming) || (peer.link.streaming && stands()), 'answered, or standing');
      if (sent() === from + one && !peer.link.streaming) break;
      if (!(await heldStill(peer.socket, r.socket, sent, stands))) continue;
      if (sent() > from && sent() < from + one) return i;
      await goOn(peer.socket, r.socket, sent, stands);
    }
  }
  throw new Error('no answer stood still');
}

// An answer seen standing at one moment stands if it holds still: the node's socket is
// given nothing more, the reader's socket reads nothing more, and nothing more of the
// answer is made, for STILL_MS, and it stands at the end of that. (The system may take
// more just after the moment: what a write that waits gives over moves on between the
// system's buffers with no event to the node, until the write is done. No event says
// that nothing more is taken, so it is time that says it: the 300 ms the case of a chain
// that moves under an answer counted its stand by. Before, a stand was taken at the
// moment it was seen.) `made`: how much of the answer is made.
const STILL_MS = 300;

// What the long answers to one connection have had made: the frames its link took of them,
// and their bytes. (Counted on that connection's link, so that another connection served
// meanwhile moves nothing here: the node's own counts are of all its connections.)
const MADE = new WeakMap();
function madeOf(peer) {
  let made = MADE.get(peer.link);
  if (!made) {
    // (`start`: how much had been made when the answer now on its way began.)
    made = { frames: 0, bytes: 0, start: 0 };
    const stream = peer.link.stream;
    const counted = made;
    peer.link.stream = (frames, onEnd) => {
      if (!peer.link.streaming) counted.start = counted.bytes;
      return stream({
        next() {
          const next = frames.next();
          if (!next.done && next.value !== null) {
            counted.frames += 1;
            counted.bytes += next.value.length;
          }
          return next;
        },
      }, onEnd);
    };
    MADE.set(peer.link, made);
  }
  return made;
}
async function heldStill(node, reader, made, stands) {
  const now = () => `${node.bytesWritten} ${reader.bytesRead} ${made()}`;
  const was = now();
  await pause(STILL_MS);
  return now() === was && stands();
}

// The reader takes a little of what came, so that its socket reads in again, until the
// answer has gone on: the node gave its socket more, or made more of the answer. (Before,
// it went on when the reader's socket held less than it reads in before it is read from:
// that is so as soon as the reader takes, whether the node goes on or not.)
async function goOn(node, reader, made, stands) {
  const wrote = node.bytesWritten;
  const was = made();
  const on = () => node.bytesWritten > wrote || made() > was;
  for (let i = 0; i < 4000 && !on(); i++) {
    sip(reader, reader.readableLength - reader.readableHighWaterMark + 1024);
    await settled(() => on() || stands(), 'going on, or standing again');
  }
  assert.ok(on(), 'not gone on');
}

// What the node holds for its connections of what it serves: all but the long answers it
// keeps to serve from.
const inHand = (a) => a.peers.serving - a.peers.serveCache.bytes;
// What waits in the node's connections to be sent, as the links have it.
const queuedOf = (a) => [...a.peers.peers].reduce((n, p) => n + p.link.queued, 0);
const blocksAsk = (from, count = 1, bytes = 0) => ({ t: T.getBlocks, from, count, bytes });

test('three peers that ask for the long block and do not read hold what waits on their links of it, a few pieces each: another peer is given the long block all the while, and the node never holds more than it may', async () => {
  const clock = newClock();
  // Little may wait in the socket. The node may hold four times its long block of what it
  // serves.
  const a = await chain(clock, { sendAhead: 16 * 1024 });
  const long = blockWire(a, a.big);
  a.peers.limits.serveBytes = 4 * long.length;
  const room = a.peers.serveRoom;
  let peak = 0;
  const take = room.take.bind(room);
  room.take = (...x) => {
    take(...x);
    peak = Math.max(peak, room.used);
  };
  const stalled = [];
  for (let i = 0; i < 3; i++) {
    const r = await rogue(a);
    stalled.push({ r, base: r.frames.length, asks: await stood(a, r) });
  }
  // Another peer asks for the long block, and for others: it is given each, whole. (Before,
  // each of the three held the whole block, and the fourth asker was told `gone`.)
  const other = await rogue(a);
  assert.deepEqual(await answerTo(other, blocksAsk(a.big), 1), [long]);
  // The long block is held once, to serve from; each of the three holds what waits on its
  // link, 16 KiB and one piece more at most (C-867 item 5: all that waits is counted).
  const pieces = piecesOf(long).map((f) => f.length);
  assert.ok(pieces.length > 8);
  assert.equal(a.peers.serveCache.bytes, long.length);
  assert.equal(inHand(a), queuedOf(a));
  assert.ok(inHand(a) >= 3 * 16 * 1024 && inHand(a) <= 3 * (16 * 1024 + linkSealedBytes(pieces[0])), `${inHand(a)} held, pieces of ${pieces[0]}`);
  assert.deepEqual(await answerTo(other, blocksAsk(1, 3, PEER.askBytes), 3), [1, 2, 3].map((h) => blockWire(a, h)));
  assert.ok(peak > long.length && peak <= a.peers.limits.serveBytes, `${peak} of ${a.peers.limits.serveBytes}`);
  // The three read again: each has every answer it asked for, whole, and no `gone`.
  for (const { r } of stalled) r.socket.resume();
  for (const { r, base, asks } of stalled) {
    await settled(() => whole(r.frames.slice(base))?.length === asks, 'all answers');
    assert.ok(whole(r.frames.slice(base)).every((w) => w.equals(long)));
  }
  await pause(80);
  assert.deepEqual([inHand(a), a.faults(), stalled.map(({ r }) => r.closed), other.closed], [0, [], [null, null, null], null]);
  assert.ok(peak <= a.peers.limits.serveBytes);
});

test('a long answer is made once for all who read it, and made again for a peer in the middle of it when it is kept no more; with no room at all nothing is made', async () => {
  const clock = newClock();
  const a = await chain(clock, { sendAhead: 16 * 1024 });
  const long = blockWire(a, a.big);
  // Room to keep the long block, and a piece beside it. (An answer is not held here for
  // a reader that stopped: what is kept longest unused goes when room is needed.)
  a.peers.limits.serveBytes = 2 * (long.length + PIECE);
  a.peers.limits.serveHoldMs = 0;
  const serve = a.node.serve.bind(a.node);
  const made = [];
  a.node.serve = (h) => {
    made.push(h);
    return serve(h);
  };
  // (How often the node read its long block. The test reads it once itself, in `stood`.)
  const longMade = () => made.filter((h) => h === a.big).length - 1;
  // A peer asks for the long block again and again and reads nothing: made once, however
  // often it is asked for.
  const slow = await rogue(a);
  const base = slow.frames.length;
  const asks = await stood(a, slow);
  assert.ok(asks >= 1);
  assert.deepEqual([longMade(), a.peers.serveCache.bytes], [1, long.length]);
  // Another peer reads other blocks. Each is kept in its turn, and the long one is not.
  const other = await rogue(a);
  assert.deepEqual(await answerTo(other, blocksAsk(1, 4, PEER.askBytes), 4), [1, 2, 3, 4].map((h) => blockWire(a, h)));
  assert.ok(a.peers.serveCache.bytes < long.length && a.peers.serveCache.bytes > 0);
  // The first reads again: the block is made once more for the piece it was at, and every
  // answer it asked for comes whole.
  slow.socket.resume();
  await settled(() => whole(slow.frames.slice(base))?.length === asks, 'all answers');
  assert.ok(whole(slow.frames.slice(base)).every((w) => w.equals(long)));
  assert.deepEqual([longMade(), a.faults(), slow.closed], [2, [], null]);
  // What the node would make has changed when the block is to be made again for a peer in
  // the middle of it: that peer's answer ends with `gone`, after the pieces it had. First
  // the block itself is another (the node's store names another id at that height, as after
  // a move to another chain; the test puts that in place of the store's answer, so that the
  // other block is as long as the first). Then the block is the same and is held in another
  // form, of another length.
  const head = a.node.store.head.bind(a.node.store);
  const changes = [
    () => { a.node.store.head = (h) => (h === a.big ? { ...head(h), id: Buffer.alloc(48, 9) } : head(h)); },
    () => { a.node.serve = (h) => { made.push(h); return serve(h === a.big ? 1 : h); }; },
  ];
  for (const change of changes) {
    const mid = await rogue(a);
    const from = mid.frames.length;
    const asked = await stood(a, mid);
    assert.deepEqual(await answerTo(other, blocksAsk(1, 4, PEER.askBytes), 4), [1, 2, 3, 4].map((h) => blockWire(a, h)));
    assert.ok(a.peers.serveCache.bytes < long.length);
    change();
    mid.socket.resume();
    const got = () => mid.frames.slice(from).map((f) => wireDecode(f));
    await settled(() => got().at(-1)?.t === T.gone, 'ended with gone');
    await pause(80);
    const pieces = got().filter((m) => m.t === T.chunk).length;
    const each = piecesOf(long).length;
    assert.ok(pieces >= (asked - 1) * each && pieces < asked * each, `${pieces} pieces of ${asked} answers of ${each}`);
    assert.deepEqual([got().at(-1), got().filter((m) => m.t === T.gone).length, a.faults(), mid.closed], [{ t: T.gone, what: T.getBlocks }, 1, [], null]);
    a.node.store.head = head;
    a.node.serve = (h) => { made.push(h); return serve(h); };
    mid.socket.destroy();
    await settled(() => !a.peers.list().some((p) => p.key === mid.key), 'left');
  }
  // No room at all in what the node serves. No block is read for the asker: it is told
  // `gone`, which is short and has the connection's place for such frames (C-883 item
  // 4: the connection was ended for it, `send_queue_full`). It stays a peer.
  a.peers.limits.serveBytes = 0;
  made.length = 0;
  assert.equal([...a.peers.serveCache.kept.keys()].some((k) => k.startsWith('block:6:')), false);
  const before = other.asked(T.gone).length;
  other.send(blocksAsk(6));
  await settled(() => other.asked(T.gone).length === before + 1, 'told gone');
  assert.deepEqual([made, a.faults(), other.closed, a.events.filter((e) => e.type === 'closed' && e.key === other.key)], [[], [], null, []]);
  // With room again the same asking is answered.
  a.peers.limits.serveBytes = PEER.serveBytes;
  const again = other;
  const parts = peerSay.getParts(a.node.tip.id, [], []);
  assert.deepEqual(await answerTo(again, parts, 1), [peerFrame(peerSay.parts(a.node.tip.id, [], []))]);
  assert.deepEqual(await answerTo(again, blocksAsk(2), 1), [blockWire(a, 2)]);
  assert.deepEqual([a.faults(), again.closed], [[], null]);
});

test('a peer that asks and does not read is hung up on, and may come again at once; nothing is made for what it asks meanwhile', async () => {
  const clock = newClock();
  // Little may wait in the socket, and a peer that reads nothing has a second and a half.
  const a = await chain(clock, { sendAhead: 16 * 1024, sendStallMs: 1500 });
  const { top } = a;
  assert.equal(a.peers.serving, 0);
  const r = await rogue(a);
  const other = await rogue(a);
  await stood(a, r);
  // (What it holds up: what waits on its link, 16 KiB and a piece more at most.)
  const held = inHand(a);
  assert.ok(held === queuedOf(a) && held >= 16 * 1024 && held <= 16 * 1024 + linkSealedBytes(piecesOf(blockWire(a, a.big))[0].length), `${held}`);
  // What it asks now waits behind that answer, and nothing of it is made or counted: not
  // even a place the block has not is looked at before its turn.
  r.send(peerSay.getParts(a.node.tip.id, [], [4000]));
  await pause(30);
  assert.deepEqual([inHand(a), a.faults()], [held, []]);
  // Its time runs out: hung up on, and what it held up is free again. Nothing is held
  // against it (a slow reader is not at fault): it is a peer again at once, and is served.
  await settled(() => !a.peers.list().some((p) => p.key === r.key), 'dropped', 20_000);
  assert.deepEqual([inHand(a), a.faults()], [0, []]);
  const again = await back(a, r);
  assert.deepEqual(await answerTo(again, blocksAsk(1, 1, PEER.askBytes), 1), [blockWire(a, 1)]);
  const wires = [1, 2].map((h) => blockWire(a, h));
  assert.deepEqual(await answerTo(other, blocksAsk(1, 2, PEER.askBytes), 2), wires);
  assert.deepEqual([other.closed, inHand(a), top > 2], [null, 0, true]);
});

test('making a long answer takes the node\'s one thread: after one, the next waits as long as that one took', async () => {
  const clock = newClock();
  const a = await chain(clock);
  // The node's clock is the test's: reading a block takes 400 ms of it.
  let t = Date.now();
  a.peers.now = () => t;
  const serve = a.node.serve.bind(a.node);
  const starts = [];
  a.node.serve = (h) => {
    starts.push([h, t]);
    t += 400;
    return serve(h);
  };
  const t0 = t;
  const [x, y] = [await rogue(a), await rogue(a)];
  const [bx, by] = [x.frames.length, y.frames.length];
  const got = (r, from) => whole(r.frames.slice(from)) ?? [];
  x.send(blocksAsk(1));
  // (The first is in hand before the second is asked for: the two come over two
  // connections, and which the node reads first is not the test's to say.)
  await settled(() => starts.length === 1, 'the first is being made');
  y.send(blocksAsk(2));
  // The first is made at once. The second is not made for as long again as the first took:
  // not while the node's clock stands at the end of the first, however long that lasts, and
  // at once when the 400 ms are over.
  await pause(1000);
  assert.deepEqual([got(x, bx).length, got(y, by).length, starts], [1, 0, [[1, t0]]]);
  t += 399;
  await pause(600);
  assert.equal(got(y, by).length, 0);
  t += 1;
  await settled(() => got(y, by).length === 1, 'the second answer');
  assert.deepEqual(starts, [[1, t0], [2, t0 + 800]]);
  // An answer that is kept needs no making and no waiting, whoever asks.
  x.send(blocksAsk(2));
  await settled(() => got(x, bx).length === 2, 'from what is kept');
  assert.deepEqual([starts.length, got(x, bx)[1].equals(got(y, by)[0]), a.faults()], [2, true, []]);
});

test('a node does not start with less room than the longest message needs: half of what it may serve, and half of what it may put together', async () => {
  const fake = { acceptBlock() {} };
  for (const limits of [{ serveBytes: 2 * PEER.maxMessage - 2 }, { joinBytes: 2 * PEER.maxMessage - 2 }, { maxMessage: 1001, serveBytes: 2000, joinBytes: 2002 }, { maxMessage: 1001, serveBytes: 2002, joinBytes: 2000 }]) {
    assert.throws(() => new QPeers({ node: fake, limits }), /^Error: qr_peers$/);
  }
  assert.ok(PEER.serveBytes >= 2 * PEER.maxMessage && PEER.joinBytes >= 2 * PEER.maxMessage);
  // With exactly that much, it starts.
  const x = await node(newClock(), { limits: { maxMessage: 1001, serveBytes: 2002, joinBytes: 2002 } });
  assert.deepEqual([x.peers.limits.serveBytes, x.peers.serving, x.peers.joining], [2002, 0, 0]);
});

test('a long answer a connection is in the middle of reading is not put out for another: readers of more long blocks than there is room to keep do not have each other\'s made again, and all are served (C-867 item 4)', async () => {
  const clock = newClock();
  const a = await node(clock, { limits: { chunkBytes: PIECE, sendAhead: 16 * 1024 } });
  // Three long blocks (four transactions each), and room to keep two of them.
  for (let i = 0; i < 3; i++) a.fund(4);
  a.mine();
  const heights = [];
  for (let h = 1; h <= a.node.height; h++) heights.push(h);
  const [x, y, z] = heights.sort((p, q) => blockWire(a, q).length - blockWire(a, p).length).slice(0, 3);
  const longest = blockWire(a, x).length;
  assert.ok(blockWire(a, z).length > 8 * PIECE);
  a.peers.limits.serveBytes = 2 * (2 * longest + 2 * PIECE);
  assert.equal(PEER.serveHoldMs, 30_000);
  const serve = a.node.serve.bind(a.node);
  const made = new Map();
  a.node.serve = (h) => {
    made.set(h, (made.get(h) ?? 0) + 1);
    return serve(h);
  };
  // (How often the node made a block: `stood` reads the block once itself each time.)
  const own = new Map();
  const madeOf = (h) => (made.get(h) ?? 0) - (own.get(h) ?? 0);
  const standing = (r, h) => {
    own.set(h, (own.get(h) ?? 0) + 1);
    return stood(a, r, h);
  };
  const wires = new Map([x, y, z].map((h) => [h, serve(h)]).map(([h, served]) => [h, peerFrame(peerSay.block(h, served))]));
  // Two peers ask for one long block each, again and again, and stop reading in the middle.
  const first = await rogue(a);
  const second = await rogue(a);
  const bases = [first.frames.length, second.frames.length];
  const asks = [await standing(first, x), await standing(second, y)];
  assert.deepEqual([madeOf(x), madeOf(y), a.peers.serveCache.bytes], [1, 1, wires.get(x).length + wires.get(y).length]);
  // A third peer asks for the third long block. There is no room to keep it beside the two
  // that are being read, and neither is put out for it: it is given whole all the same,
  // made again for each of its pieces (at the node's own pace for making answers).
  const other = await rogue(a);
  assert.deepEqual(await answerTo(other, blocksAsk(z), 1), [wires.get(z)]);
  assert.deepEqual([madeOf(z), a.peers.serveCache.bytes], [piecesOf(wires.get(z)).length, wires.get(x).length + wires.get(y).length]);
  // The first two read on: their blocks are there still, and are not made again.
  first.socket.resume();
  second.socket.resume();
  await settled(() => whole(first.frames.slice(bases[0]))?.length === asks[0] && whole(second.frames.slice(bases[1]))?.length === asks[1], 'all answers');
  assert.ok(whole(first.frames.slice(bases[0])).every((w) => w.equals(wires.get(x))) && whole(second.frames.slice(bases[1])).every((w) => w.equals(wires.get(y))));
  assert.deepEqual([madeOf(x), madeOf(y), a.faults(), first.closed, second.closed, other.closed], [1, 1, [], null, null, null]);

  // A block that no connection has read from for the time a block is held for its readers
  // (30 seconds; 150 ms here) may go: a reader that stops for longer than that does not
  // hold the room against the others. The third block is asked for again: the block used
  // longest ago goes for it, and it is kept this time and made once for the whole answer.
  // Then that block is asked for: the block of the reader that stopped goes for it, and is
  // made again for that reader, in the middle of it, when it reads on.
  a.peers.limits.serveHoldMs = 150;
  const stops = await rogue(a);
  const base = stops.frames.length;
  const asked = await standing(stops, x);
  const before = [madeOf(x), madeOf(y), madeOf(z)];
  await pause(200);
  assert.deepEqual(await answerTo(other, blocksAsk(z), 1), [wires.get(z)]);
  assert.deepEqual([madeOf(x) - before[0], madeOf(y) - before[1], madeOf(z) - before[2]], [0, 0, 1]);
  assert.deepEqual(await answerTo(other, blocksAsk(y), 1), [wires.get(y)]);
  assert.deepEqual([madeOf(x) - before[0], madeOf(y) - before[1], madeOf(z) - before[2]], [0, 1, 1]);
  stops.socket.resume();
  await settled(() => whole(stops.frames.slice(base))?.length === asked, 'all answers');
  assert.ok(whole(stops.frames.slice(base)).every((w) => w.equals(wires.get(x))));
  assert.deepEqual([madeOf(x) - before[0], a.faults(), stops.closed], [1, [], null]);
});

test('answers are made one connection after another, each in its turn: a connection that has many made does not keep another waiting for more than one of them, and one whose answer was made for another meanwhile takes it from there', async () => {
  const clock = newClock();
  const a = await chain(clock, { sendAhead: 16 * 1024 });
  // No long answer is kept at first (the test sees to that): every piece of one has it
  // made again. The node's clock is the test's: making an answer takes 15 ms of it, and
  // the node rests as long after each.
  const cache = a.peers.serveCache;
  const put = cache.put.bind(cache);
  let keeps = false;
  cache.put = (...x) => keeps && put(...x);
  let t = Date.now();
  a.peers.now = () => t;
  const long = blockWire(a, a.big);
  const wire = blockWire(a, 1);
  const [each, few] = [piecesOf(long).length, piecesOf(wire).length];
  assert.ok(each > 6 && few === 2, `${each} and ${few} pieces`);
  const serve = a.node.serve.bind(a.node);
  const made = [];
  a.node.serve = (h) => {
    made.push(h);
    t += 15;
    return serve(h);
  };
  const b = a.peers.serveBuilds;
  const waits = (n) => settled(() => b.queue.length === n, `${n} wait`);
  // The rest is over: the next making, and who waits after it.
  const next = async (n) => {
    const at = made.length;
    t += 100;
    await settled(() => made.length === at + 1, 'a making');
    await waits(n);
    return made[at];
  };
  const one = await rogue(a);
  const other = await rogue(a);
  // One peer asks for the long block: as many makings as it has pieces. The first is at
  // once; for the second it waits out the rest. Another peer asks for a block of two
  // pieces meanwhile, and waits behind it.
  one.send(blocksAsk(a.big));
  await waits(1);
  const base = other.frames.length;
  other.send(blocksAsk(1));
  await waits(2);
  assert.deepEqual(made, [a.big]);
  // While the node rests nothing is made, however long.
  await pause(60);
  assert.deepEqual(made, [a.big]);
  // The first has its turn, and waits again: behind the other now.
  assert.equal(await next(2), a.big);
  // The rest is over, and the first peer's socket is ready for more before the node has
  // looked at who waits: it does not go ahead of the other.
  t += 100;
  b.queue[1].link.resume();
  assert.deepEqual(made, [a.big, a.big]);
  await settled(() => made.length === 3, 'a making');
  assert.equal(made[2], 1);
  await waits(2);
  // Turn and turn about, until the short answer is whole.
  assert.deepEqual([await next(2), await next(1)], [a.big, 1]);
  await settled(() => whole(other.frames.slice(base))?.length === 1, 'the short answer');
  assert.deepEqual(whole(other.frames.slice(base)), [wire]);
  while (made.filter((h) => h === a.big).length < each) assert.equal(await next(made.filter((h) => h === a.big).length + 1 < each ? 1 : 0), a.big);
  assert.equal(made.length, each + few);

  // Two peers ask for the long block while the node rests, and it is kept this time. It
  // is made for the first; the second, at its turn, finds it kept and takes it from there.
  keeps = true;
  const [c, d] = [await rogue(a), await rogue(a)];
  const bases = [c.frames.length, d.frames.length];
  c.send(blocksAsk(a.big));
  await waits(1);
  d.send(blocksAsk(a.big));
  await waits(2);
  assert.equal(await next(1), a.big);
  t += 100;
  await settled(() => whole(c.frames.slice(bases[0]))?.length === 1 && whole(d.frames.slice(bases[1]))?.length === 1, 'both answers');
  assert.deepEqual([whole(c.frames.slice(bases[0])), whole(d.frames.slice(bases[1])), made.length, b.queue.length], [[long], [long], each + few + 1, 0]);
  assert.deepEqual([a.faults(), one.closed, other.closed, c.closed, d.closed], [[], null, null, null, null]);
});

test('what waits to be sent on a connection is what the node holds for it of what it serves: all of it counts, and the node never holds more than it may (C-867 item 5)', async () => {
  const clock = newClock();
  const a = await chain(clock, { sendAhead: 16 * 1024 });
  const long = blockWire(a, a.big);
  a.peers.limits.serveBytes = 4 * long.length;
  const room = a.peers.serveRoom;
  let peak = 0;
  const take = room.take.bind(room);
  room.take = (...x) => {
    take(...x);
    peak = Math.max(peak, room.used);
  };
  assert.deepEqual([inHand(a), queuedOf(a)], [0, 0]);
  // Two peers ask for the long block again and again and do not read: 16 KiB and more
  // waits for each, sealed, on its link. All of that is counted, to the byte, and nothing
  // is counted twice. (Before, one piece was counted for each, and the rest for no one.)
  const stalled = [];
  for (let i = 0; i < 2; i++) {
    const r = await rogue(a);
    stalled.push({ r, base: r.frames.length, asks: await stood(a, r) });
    assert.ok(queuedOf(a) >= (i + 1) * 16 * 1024, `${queuedOf(a)} waits`);
    assert.equal(inHand(a), queuedOf(a));
  }
  // They read: nothing waits, and nothing is held.
  for (const { r } of stalled) r.socket.resume();
  for (const { r, base, asks } of stalled) await settled(() => whole(r.frames.slice(base))?.length === asks, 'all answers');
  await settled(() => queuedOf(a) === 0, 'nothing waits');
  assert.deepEqual([inHand(a), a.faults(), stalled.map(({ r }) => r.closed)], [0, [], [null, null]]);
  assert.ok(peak <= 4 * long.length && peak >= long.length + 32 * 1024, `${peak} at most`);
});

test('a slow reader is not hung up on for what the node tells all its peers: past a bound that is not put in its queue, and it is told again when it reads (C-867 item 5)', async () => {
  const clock = newClock();
  // What a node tells all its peers waits for a connection up to 4 KiB (1 MiB by the
  // rule). All that waits for one, 32 KiB at most here: past that it is hung up on.
  assert.equal(PEER.relayQueueBytes, 1024 * 1024);
  const a = await chain(clock, { sendAhead: 16 * 1024, relayQueueBytes: 4 * 1024, sendQueueBytes: 32 * 1024 });
  const slow = await rogue(a);
  const reads = await rogue(a);
  const told = (r) => r.asked(T.compact).length;
  // One peer asks for the long block and stops reading: the answer waits in its queue.
  const base = slow.frames.length;
  const asks = await stood(a, slow);
  const link = [...a.peers.peers].find((p) => p.link.queued > 0).link;
  // It names a tip with more work than the node has: the node asks it for its headers.
  // That waits for it too, and is not of what the node tells all its peers.
  const stream = link.queued;
  slow.send({ t: T.tip, tip: Buffer.alloc(48, 5), height: a.node.height + 100, work: a.node.work * 2n });
  await settled(() => link.queued === stream + 1060, 'the asking waits');
  const before = [told(reads), link.queued, a.peers.stats.relayDropped];
  assert.equal(before[2], 0);
  // The node's chain grows by sixty blocks, and every peer is told each: some 50 KiB.
  // The peer that reads has them all. For the one that does not, 4 KiB of them wait and
  // the rest are not queued: it is not hung up on. (Before: `send_queue_full`.)
  for (let i = 0; i < 60; i++) {
    a.mine();
    await settled(() => told(reads) === before[0] + i + 1, 'the reader is told of each');
  }
  const sizes = reads.frames.filter((f, i) => reads.got[i].t === T.compact).slice(-60).map((f) => linkSealedBytes(f.length));
  assert.ok(sizes.reduce((n, x) => n + x, 0) > 40 * 1024 && sizes.every((x) => x === 1060), `${sizes[0]} bytes each`);
  assert.equal(slow.closed, null);
  // Four of them wait (with the fourth, 4 KiB waits), to the byte as they are sealed. What
  // waits of its answer, 16 KiB, and the node's asking are not counted with them.
  assert.equal(link.queued, before[1] + 4 * 1060);
  const dropped = a.peers.stats.relayDropped;
  assert.equal(dropped, 56);
  // It reads: its answers come whole, with what waited of the blocks told. Then it is
  // told where the node's chain ends now, once, so that it can ask for what it was not
  // told. (The peer that missed nothing is told no such thing.) It is told of the next
  // block as the others are.
  const tips = (r) => r.asked(T.tip);
  assert.deepEqual([tips(slow).length, tips(reads).length], [0, 0]);
  slow.socket.resume();
  await settled(() => whole(slow.frames.slice(base).filter((f, i) => ![T.compact, T.tip, T.getHeaders].includes(slow.got[base + i].t)))?.length === asks, 'all answers');
  assert.equal(told(slow), 60 - dropped);
  await settled(() => link.queued === 0 && tips(slow).length === 1, 'told the tip');
  await pause(60);
  assert.deepEqual([tips(slow), tips(reads).length, slow.got.at(-1).t], [[{ t: T.tip, tip: a.node.tip.id, height: a.node.height, work: a.node.work }], 0, T.tip]);
  a.mine();
  await settled(() => told(slow) === 61 - dropped && told(reads) === before[0] + 61, 'both are told');
  assert.deepEqual([a.peers.stats.relayDropped, a.faults(), slow.closed, reads.closed], [dropped, [], null, null]);

  // No room at all in what the node holds for its connections: what it tells them is not
  // queued, for any of them, and none is hung up on. Told of a block when there is room
  // again, each is then told the tip as well, for what it missed; with no room for that
  // either it is told later.
  const room = a.peers.limits.serveBytes;
  a.peers.limits.serveBytes = 0;
  a.mine();
  await pause(60);
  assert.deepEqual([a.peers.stats.relayDropped, told(reads), slow.closed, reads.closed], [dropped + 2, before[0] + 61, null, null]);
  a.peers.limits.serveBytes = room;
  a.mine();
  a.peers.limits.serveBytes = 0;
  await settled(() => a.peers.stats.relayDropped === dropped + 4 && told(reads) === before[0] + 62, 'told of the block, and not the tip');
  await pause(60);
  assert.deepEqual([tips(reads).length, tips(slow).length, slow.closed, reads.closed], [0, 1, null, null]);
  a.peers.limits.serveBytes = room;
  a.mine();
  await settled(() => tips(reads).length === 1 && tips(slow).length === 2, 'told the tip');
  assert.deepEqual([tips(reads)[0], a.peers.stats.relayDropped, a.faults(), slow.closed, reads.closed], [{ t: T.tip, tip: a.node.tip.id, height: a.node.height, work: a.node.work }, dropped + 4, [], null, null]);
});


// The test's clock: it goes as the real one does, and on by hand (`clock.on(ms)`). The
// node's timers and the links' are on it. `really(ms)`: that long by the real clock.
function heldClock(t) {
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() });
  let last = performance.now();
  let going = true;
  const run = () => {
    if (!going) return;
    const by = Math.floor(performance.now() - last);
    if (by > 0) {
      last += by;
      t.mock.timers.tick(by);
    }
    setImmediate(run);
  };
  run();
  return {
    on: (ms) => t.mock.timers.tick(ms),
    really: (ms) => new Promise((done) => {
      const end = performance.now() + ms;
      const go = () => (performance.now() >= end ? done() : setImmediate(go));
      go();
    }),
    stop: () => {
      going = false;
      t.mock.timers.reset();
    },
  };
}
const sip = (socket, bytes) => socket.read(bytes) ?? socket.read();
// The rogue's own side reads `bytes` and more from its socket ahead of its link, the long
// block asked for again and again: its link is given them later, only as the test says
// (`take(n)`: n bytes, in their order, as a read of n bytes gives them), and `free()` gives
// it the rest and lets it read the socket as before. Read ahead before an answer stands
// still (stood), so the reader takes in nothing more from the system after that, however
// many bytes its link is given: the system's buffers (whose sizes the system sets, and
// may grow as a reader takes bytes in) are as they were when it stood.
async function readAhead(a, r, bytes) {
  r.socket.pause();
  const [feed, ...others] = r.socket.listeners('data');
  assert.ok(feed && others.length === 0);
  r.socket.removeListener('data', feed);
  const hand = [];
  let held = 0;
  // (All that is read from the socket comes to the hand, in its order, whatever reads it:
  // `stood` too takes a little at times.)
  const hold = (b) => {
    hand.push(b);
    held += b.length;
  };
  r.socket.on('data', hold);
  const readIn = () => {
    while (r.socket.read() !== null);
  };
  const ask = { t: T.getBlocks, from: a.big, count: 1, bytes: 0 };
  const one = piecesOf(blockWire(a, a.big)).reduce((n, f) => n + f.length, 0);
  const made = madeOf([...a.peers.peers].find((p) => p.key === r.key));
  while (held < bytes) {
    const from = made.bytes;
    r.send(ask);
    await settled(() => {
      readIn();
      return made.bytes >= from + one;
    }, 'answered');
  }
  const give = (b) => feed.call(r.socket, b);
  return {
    take(n) {
      const part = [];
      for (let left = n; left > 0 && hand.length > 0;) {
        const b = hand[0];
        part.push(b.subarray(0, left));
        if (b.length <= left) hand.shift();
        else hand[0] = b.subarray(left);
        left -= part.at(-1).length;
      }
      const out = Buffer.concat(part);
      assert.equal(out.length, n);
      held -= n;
      give(out);
    },
    free() {
      r.socket.removeListener('data', hold);
      for (const b of hand.splice(0)) give(b);
      held = 0;
      r.socket.on('data', feed);
    },
  };
}

test('readAhead keeps the bytes a sip takes, and free gives the link the whole answer', async () => {
  const a = await chain(newClock());
  const r = await rogue(a);
  const base = r.frames.length;
  const hand = await readAhead(a, r, 64 * 1024);
  sip(r.socket, 1024);
  hand.free();
  r.socket.resume();
  await settled(() => whole(r.frames.slice(base))?.every((w) => w.equals(blockWire(a, a.big))), 'whole');
  assert.deepEqual([a.faults(), r.closed], [[], null]);
});

test('stood counts only its own connection\'s answer', async () => {
  const a = await chain(newClock());
  const r = await rogue(a);
  const o = await rogue(a);
  const ask = { t: T.getBlocks, from: 1, count: 16, bytes: PEER.askBytes };
  let stop = false;
  const asking = (async () => {
    while (!stop) {
      o.send(ask);
      o.frames.length = 0;
      o.got.length = 0;
      await pause(5);
    }
  })();
  try {
    await stood(a, r);
    const peer = [...a.peers.peers].find((p) => p.key === r.key);
    const one = piecesOf(blockWire(a, a.big)).reduce((n, f) => n + f.length, 0);
    assert.ok(peer.link.streaming && madeOf(peer).bytes % one > 0);
  } finally {
    stop = true;
    await asking;
  }
});

test('a peer that takes what it is sent, however slowly, is there: it is not asked whether it is, and not closed for saying nothing else; one that takes nothing and says nothing is closed (C-883 item 1)', async (t) => {
  // (The times a node has in use: asked after two minutes of nothing, closed a minute
  // after that; a reader says that bytes came every 30 seconds at most.)
  assert.deepEqual([PEER.idleMs, PEER.pingMs], [120_000, 60_000]);
  const clock = heldClock(t);
  try {
    const a = await chain(newClock());
    const closes = () => a.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
    const there = (r) => a.peers.list().some((p) => p.key === r.key);
    // A reader with more waiting for it than the system's buffers take: the rest waits on
    // the node's link to it. (Its own side has read ahead what it takes below, before the
    // answer stands still: what the system's buffers hold is theirs to say, and a reader
    // that took bytes in from the system as it went might let them grow and take all that
    // waits on the link; nothing would wait then, and the node would ask it whether it is
    // there, as it must, C-894 item 5. As it is, what waits stays waiting.)
    const r = await rogue(a);
    const hand = await readAhead(a, r, 213 * 1024);
    await stood(a, r);
    const link = [...a.peers.peers].find((p) => p.key === r.key).link;
    assert.ok(link.queued > 0);
    // A peer that takes nothing, and says nothing.
    const silent = await rogue(a);
    silent.socket.pause();
    // The reader takes 1 KiB a second, for three and a half minutes, and says nothing but
    // that bytes came. It is a peer all the while; the other is closed after three minutes.
    for (let s = 0; s < 210; s++) {
      clock.on(1000);
      hand.take(1024);
      await clock.really(2);
      assert.deepEqual([there(r), closes().filter(([key]) => key === r.key)], [true, []], `after ${s} s`);
    }
    assert.deepEqual([closes(), there(silent), a.faults()], [[[silent.key, 'dead']], false, []]);
    // The slow reading above was heard, and the peer was not asked.
    assert.equal(r.asked(T.ping).length, 0);
    assert.equal(there(r), true);
    // Bytes still queued, and a gap shorter than the idle time: the peer is
    // not asked and not closed. A peer that then takes nothing for the idle
    // time and the ping is freed even while bytes stay queued
    // (qr_peer_holdoff.test.js). It is not left for the stall time.
    await stood(a, r);
    assert.ok(link.queued > 0);
    clock.on(60_000);
    await clock.really(20);
    assert.deepEqual([there(r), r.asked(T.ping).length, closes().length, a.faults()], [true, 0, 1, []]);
  } finally {
    clock.stop();
  }
});

// The most this system may grow a TCP socket's buffers to, to send and to receive (the
// last of the three sizes in tcp_wmem and tcp_rmem), as `read` reads them. Off Linux there
// is no /proc: 64 MiB a side is taken then, above where the common systems' own tuning
// stops growing them (Linux out of the box 4 MiB to send and 6 MiB to receive, Windows
// 16 MiB to receive). Any other fault reading /proc is not passed over.
const TCP_MOST_ELSEWHERE = 64 * 1024 * 1024;
function tcpMost(read = readFileSync) {
  const most = (name) => {
    let line;
    try {
      line = read(`/proc/sys/net/ipv4/${name}`, 'utf8');
    } catch (e) {
      if (e.code === 'ENOENT') return TCP_MOST_ELSEWHERE;
      throw e;
    }
    return Number(line.trim().split(/\s+/)[2]);
  };
  return { send: most('tcp_wmem'), receive: most('tcp_rmem') };
}
// The limits for the slow reader of C-883 item 4. The host maximum is not a size this
// reader may hold: adding it to the send-ahead made a 128 MiB host hold 269484032 bytes
// ahead, and the test kept every frame. The link holds a fixed 2 MiB ahead, the node's
// own amount. What may wait above that, and the serve room, still move with the node's
// own headroom when the ahead is larger than the node's. `most` is still required, so a
// fault in reading it is still a fault.
const SLOW_SEND_AHEAD = 2 * 1024 * 1024;
const SLOW_SOCKET_CAP = 256 * 1024;
function slowLimits(most) {
  if (!Number.isSafeInteger(most.send) || most.send < 1 || !Number.isSafeInteger(most.receive) || most.receive < 1) throw new Error('slow_limits');
  const sendAhead = SLOW_SEND_AHEAD;
  const over = Math.max(0, sendAhead - PEER.sendAhead);
  return { sendAhead, socketCap: SLOW_SOCKET_CAP, sendQueueBytes: PEER.sendQueueBytes + over, serveBytes: PEER.serveBytes + 2 * over };
}

// Node's TCP handle cannot set a socket buffer. A child sets both buffers on a duplicate
// of this socket and closes only the duplicate. The kernel may report twice the value
// asked for. A miss throws socket_cap: the case does not go on with the host maximum.
function capTcp(sock, bytes) {
  const fd = sock._handle && sock._handle.fd;
  if (!Number.isInteger(fd) || fd < 0) throw new Error('socket_cap');
  const script = [
    'import socket, sys',
    'n = int(sys.argv[1])',
    's = socket.fromfd(3, socket.AF_INET, socket.SOCK_STREAM)',
    'try:',
    '    s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, n)',
    '    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, n)',
    '    snd = s.getsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF)',
    '    rcv = s.getsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF)',
    'finally:',
    '    s.close()',
    'if snd < n or rcv < n or snd > 4 * n or rcv > 4 * n:',
    '    raise SystemExit(1)',
  ].join('\n');
  let run;
  try {
    run = spawnSync('python3', ['-c', script, String(bytes)], { stdio: ['ignore', 'pipe', 'pipe', fd], timeout: 60_000 });
  } catch {
    throw new Error('socket_cap');
  }
  if (!run || run.status !== 0) throw new Error('socket_cap');
}

test('the slow reader of item 4 does not size its send-ahead from the host TCP maximum', () => {
  const big = 128 * 1024 * 1024;
  const files = {
    '/proc/sys/net/ipv4/tcp_wmem': `4096\t16384\t${big}\n`,
    '/proc/sys/net/ipv4/tcp_rmem': `4096\t131072\t${big}\n`,
  };
  const most = tcpMost((p) => files[p]);
  assert.deepEqual(most, { send: big, receive: big });
  const sized = slowLimits(most);
  assert.ok(sized.sendAhead <= 4 * 1024 * 1024, `ahead ${sized.sendAhead}`);
  assert.ok(sized.socketCap <= 1024 * 1024, `cap ${sized.socketCap}`);
});

test('a slow reader with no room left for it is not hung up on for what the node must say to it: a few short frames have a place of their own, and an answer of headers waits for room (C-883 item 4)', async () => {
  // (The place for short frames is 4 KiB here, 16 KiB in use: less than this chain's
  // headers take. The room for what the node serves is sized below.)
  // (What this case itself adds to the process is measured at its end: see there.)
  const rssBefore = process.memoryUsage().rss;
  const sized = slowLimits(tcpMost());
  const a = await chain(newClock(), { controlQueueBytes: 4096, serveBytes: sized.serveBytes });
  const closes = () => a.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  const there = (r) => a.peers.list().some((p) => p.key === r.key);
  const room = a.peers.limits.serveBytes;
  assert.equal(PEER.controlQueueBytes, 16 * 1024);
  // A reader with an answer standing on its link, and no room for more of what the node
  // serves (as when its own part of that is full).
  // (The link holds a fixed 2 MiB ahead. Both sockets are capped at 256 KiB before any of
  // the long answer is sent, under what the link holds ahead, so the kernel cannot take
  // the whole answer and some of it still waits on the link. The rogue counts chunk
  // frames and does not keep their bodies.)
  const ahead = sized.sendAhead;
  assert.equal(a.peers.serveRoom.place(a.peers.serveRoom.holder(), sized.sendQueueBytes, 1), 'own');
  const sizes = [a.peers.limits.sendAhead, a.peers.limits.sendQueueBytes];
  a.peers.limits.sendAhead = ahead;
  a.peers.limits.sendQueueBytes = sized.sendQueueBytes;
  const r = await rogue(a);
  r.keepCounts = true;
  [a.peers.limits.sendAhead, a.peers.limits.sendQueueBytes] = sizes;
  const capped = [...a.peers.peers].find((p) => p.key === r.key);
  capTcp(r.socket, sized.socketCap);
  capTcp(capped.socket, sized.socketCap);
  await stood(a, r);
  const peer = [...a.peers.peers].find((p) => p.key === r.key);
  assert.ok(peer.link.queued >= ahead);
  const headers = linkSealedBytes(peerFrame({ t: T.headers, from: 1, headers: a.node.headers(1, a.top) }).length);
  assert.ok(headers > 4096);
  // While there is room, an answer of headers waits on its link as any frame does.
  const waits = peer.link.queued;
  r.send({ t: T.getHeaders, locator: [] });
  await settled(() => peer.link.queued === waits + headers, 'queued');
  assert.equal(peer.controlQueued, 0);
  a.peers.limits.serveBytes = 0;
  // It asks whether the node is there, three times: the answers are short, and wait in
  // a place kept for such frames. It asks for headers: the answer is long, and waits for
  // room. It is a peer all the while.
  for (let i = 0; i < 3; i++) r.send({ t: T.ping });
  r.send({ t: T.getHeaders, locator: [] });
  await pause(150);
  assert.deepEqual([there(r), closes(), a.faults()], [true, [], []]);
  assert.deepEqual([peer.controlQueued, peer.link.queued], [3 * linkSealedBytes(1), waits + headers + 3 * linkSealedBytes(1)]);
  // It takes some of what waits, a little at a time, many times over, and there is still
  // no room: the answer of headers waits on, and is not made each time the socket takes
  // a part, to find that out (C-884 item 7: it was, headers read and written out and all).
  const headersMade = a.node.headers.bind(a.node);
  let builds = 0;
  a.node.headers = (...x) => {
    builds += 1;
    return headersMade(...x);
  };
  const given = a.peers.stats.bytesOut;
  const waited = peer.link.queued;
  // (How much the system takes once the reader takes again is the system's to say. Before,
  // the reader stopped at the first part taken and 256 KiB were waited for: with both
  // sockets capped at 256 KiB, Linux 7.0 took 217 KiB and stood. The reader goes on taking
  // a little at a time until 256 KiB have left the link.)
  for (let i = 0; i < 4000 && peer.link.queued > waited - 256 * 1024; i++) {
    sip(r.socket, 32 * 1024);
    await pause(2);
  }
  assert.ok(peer.link.queued <= waited - 256 * 1024, `many parts taken: ${waited - peer.link.queued}`);
  const parts = peer.link.queued;
  // (The socket took many parts, and some of the long answer still waits before the
  // answer of headers.)
  assert.ok(parts > headers + 64 * 1024 && peer.headersWait !== null, `${waited - parts} taken, ${parts} wait`);
  assert.deepEqual([builds, there(r), closes()], [0, true, []]);
  a.node.headers = headersMade;
  assert.equal(a.peers.stats.bytesOut, given);
  // There is room again, and it reads: all of it comes, the three answers, and the headers.
  a.peers.limits.serveBytes = room;
  r.socket.resume();
  await settled(() => r.asked(T.pong).length === 3 && r.asked(T.headers).length === 2, 'answered');
  assert.deepEqual([r.asked(T.headers).map((m) => m.headers.length), there(r), closes()], [[a.top, a.top], true, []]);
  // (The place is free again.)
  await settled(() => peer.link.queued === 0, 'all taken');
  assert.equal(peer.controlQueued, 0);
  // The place for short frames is small: a peer that asks and asks and reads nothing is
  // hung up on when it is full, as before.
  const e = await rogue(a);
  const s = await rogue(a);
  await stood(a, s);
  a.peers.limits.serveBytes = 0;
  for (let i = 0; i < 10; i++) s.send({ t: T.ping });
  await settled(() => closes().length === 1, 'hung up on');
  assert.deepEqual([closes(), a.faults()], [[[s.key, 'send_queue_full']], []]);
  // With nothing waiting for a peer and no room at all, an answer of headers has nothing
  // to wait for: it cannot be sent, and the link is ended, as before.
  e.send({ t: T.getHeaders, locator: [] });
  await settled(() => closes().length === 2, 'hung up on');
  assert.deepEqual([closes()[1], a.faults()], [[e.key, 'send_queue_full'], []]);
  a.peers.limits.serveBytes = room;
  r.frames.length = 0;
  r.got.length = 0;
  // This case holds little: a link 2 MiB ahead and sockets of 256 KiB, no frame bodies
  // kept. (Sized from the host maximum it held 269 MB ahead.) What it adds to the process
  // is measured, under 200 MiB; measured, it adds some 40 MiB. (Before, the whole process
  // was to be under 400 MiB at this point: that counts what every case before this one in
  // the file left, 550 MiB on Linux 7.0, whose buffers hand the readers before it more.)
  const grown = process.memoryUsage().rss - rssBefore;
  assert.ok(grown < 200 * 1024 * 1024, `rss grew by ${grown}`);
});

test('the sizes for the slow reader of item 4 ignore the host TCP maximum: the link holds a fixed 2 MiB ahead, the socket cap is 256 KiB, and that much has a place in the reader\'s own part of the serve room (C-883 item 4)', () => {
  const big = 128 * 1024 * 1024;
  const files = { '/proc/sys/net/ipv4/tcp_wmem': `4096\t16384\t${big}\n`, '/proc/sys/net/ipv4/tcp_rmem': `4096\t131072\t${big}\n` };
  const most = tcpMost((path) => files[path]);
  assert.deepEqual(most, { send: big, receive: big });
  for (const m of [most, tcpMost()]) {
    const sized = slowLimits(m);
    assert.equal(sized.sendAhead, 2 * 1024 * 1024);
    assert.equal(sized.socketCap, 256 * 1024);
    const room = new PeerRoom(() => sized.serveBytes);
    assert.equal(room.place(room.holder(), sized.sendQueueBytes, 1), 'own');
    assert.equal(sized.sendQueueBytes - sized.sendAhead, PEER.sendQueueBytes - PEER.sendAhead);
  }
  assert.ok(slowLimits(most).sendAhead < most.send + most.receive);
});

test('the sizes for the slow reader of item 4 hold off Linux: with no /proc, 64 MiB a side, and all of it has a place in the reader\'s own part of the serve room (C-883 item 4)', () => {
  const none = (path) => {
    throw Object.assign(new Error(`ENOENT: no such file or directory, open '${path}'`), { code: 'ENOENT' });
  };
  const most = tcpMost(none);
  assert.deepEqual(most, { send: 64 * 1024 * 1024, receive: 64 * 1024 * 1024 });
  const sized = slowLimits(most);
  assert.equal(sized.sendAhead, 2 * 1024 * 1024);
  assert.equal(sized.socketCap, 256 * 1024);
  assert.ok(sized.sendAhead < most.send + most.receive);
  const room = new PeerRoom(() => sized.serveBytes);
  assert.equal(room.place(room.holder(), sized.sendQueueBytes, 1), 'own');
  // Any other fault reading /proc is not passed over.
  assert.throws(() => tcpMost(() => {
    throw Object.assign(new Error('EACCES'), { code: 'EACCES' });
  }), { code: 'EACCES' });
});

test('one connection holds one long answer for itself, the one it read from last: a reader of one long block after another does not hold them all against the others (C-883 item 5)', async () => {
  const clock = newClock();
  const a = await node(clock, { limits: { chunkBytes: PIECE, sendAhead: 16 * 1024 } });
  // Three long blocks (four transactions each), and room to keep two of them.
  for (let i = 0; i < 3; i++) a.fund(4);
  a.mine();
  const heights = [];
  for (let h = 1; h <= a.node.height; h++) heights.push(h);
  const [x, y, z] = heights.sort((p, q) => blockWire(a, q).length - blockWire(a, p).length).slice(0, 3);
  assert.ok(blockWire(a, z).length > 8 * PIECE);
  a.peers.limits.serveBytes = 2 * (2 * blockWire(a, x).length + 2 * PIECE);
  assert.equal(PEER.serveHoldMs, 30_000);
  const serve = a.node.serve.bind(a.node);
  const wires = new Map([x, y, z].map((h) => [h, blockWire(a, h)]));
  const made = new Map();
  a.node.serve = (h) => {
    made.set(h, (made.get(h) ?? 0) + 1);
    return serve(h);
  };
  const madeOf = (h) => made.get(h) ?? 0;
  const kept = () => [x, y, z].filter((h) => [...a.peers.serveCache.kept.keys()].some((k) => k.startsWith(`block:${h}:`)));
  // One peer reads two long blocks, one after the other: each is made once and kept.
  const greedy = await rogue(a);
  assert.deepEqual(await answerTo(greedy, blocksAsk(x), 1), [wires.get(x)]);
  assert.deepEqual(await answerTo(greedy, blocksAsk(y), 1), [wires.get(y)]);
  assert.deepEqual([madeOf(x), madeOf(y), kept()], [1, 1, [x, y]]);
  // Another peer asks for the third, at once. The first peer's connection holds the
  // block it read from last, and not the one before: that one goes, and the third is
  // kept, and made once for the whole answer (not once for each of its pieces).
  const other = await rogue(a);
  assert.deepEqual(await answerTo(other, blocksAsk(z), 1), [wires.get(z)]);
  assert.deepEqual([madeOf(z), kept(), piecesOf(wires.get(z)).length > 8], [1, [y, z], true]);
  // The two are held now, one by each connection: a third peer's block is made for each
  // of its pieces, and neither is put out for it.
  const third = await rogue(a);
  assert.deepEqual(await answerTo(third, blocksAsk(x), 1), [wires.get(x)]);
  assert.deepEqual([madeOf(x), kept()], [1 + piecesOf(wires.get(x)).length, [y, z]]);
  // A connection that is gone holds nothing: the block the first peer read last goes for
  // the next that is asked for.
  greedy.socket.destroy();
  await settled(() => !a.peers.list().some((p) => p.key === greedy.key), 'left');
  const before = madeOf(x);
  assert.deepEqual(await answerTo(third, blocksAsk(x), 1), [wires.get(x)]);
  assert.deepEqual([madeOf(x) - before, kept(), a.faults()], [1, [x, z], []]);
});

test('a long answer is held for each connection that reads from it, whoever had it made: when that one has moved on, a later reader holds it still (C-883 item 5)', async () => {
  const clock = newClock();
  const a = await node(clock, { limits: { chunkBytes: PIECE, sendAhead: 16 * 1024 } });
  for (let i = 0; i < 3; i++) a.fund(4);
  a.mine();
  const heights = [];
  for (let h = 1; h <= a.node.height; h++) heights.push(h);
  const [x, y, z] = heights.sort((p, q) => blockWire(a, q).length - blockWire(a, p).length).slice(0, 3);
  a.peers.limits.serveBytes = 2 * (2 * blockWire(a, x).length + 2 * PIECE);
  const wires = new Map([x, y, z].map((h) => [h, blockWire(a, h)]));
  const serve = a.node.serve.bind(a.node);
  const made = new Map();
  a.node.serve = (h) => {
    made.set(h, (made.get(h) ?? 0) + 1);
    return serve(h);
  };
  const kept = () => [x, y, z].filter((h) => [...a.peers.serveCache.kept.keys()].some((k) => k.startsWith(`block:${h}:`)));
  // (The node's clock is the test's from here.)
  let t = Date.now();
  a.peers.now = () => t;
  // One peer has a long block made and reads it. Twenty-five seconds later another reads
  // the same block, from what is kept.
  const first = await rogue(a);
  assert.deepEqual(await answerTo(first, blocksAsk(x), 1), [wires.get(x)]);
  t += 25_000;
  const late = await rogue(a);
  assert.deepEqual(await answerTo(late, blocksAsk(x), 1), [wires.get(x)]);
  assert.deepEqual([made.get(x), kept()], [1, [x]]);
  // Ten seconds on, the first peer's 30 seconds are over, and the later reader's time is
  // not (with four connections each of these blocks is two shares of what is kept, so
  // one reader holds it for 15 seconds: C-884 item 3). A third peer reads another long
  // block, which is kept beside it; and then a fourth asks for a third: both are held,
  // neither is put out, and it is made for each of its pieces.
  t += 10_000;
  const third = await rogue(a);
  assert.deepEqual(await answerTo(third, blocksAsk(y), 1), [wires.get(y)]);
  assert.deepEqual([made.get(y), kept()], [1, [x, y]]);
  const fourth = await rogue(a);
  assert.deepEqual(await answerTo(fourth, blocksAsk(z), 1), [wires.get(z)]);
  assert.deepEqual([made.get(z), kept(), made.get(x), a.faults()], [piecesOf(wires.get(z)).length, [x, y], 1, []]);
});

// What a rogue's link gives its socket is held back; `give(n)` lets the next n bytes go.
function heldBack(r) {
  const direct = r.socket.write.bind(r.socket);
  let waiting = Buffer.alloc(0);
  r.socket.write = (bytes, done) => {
    waiting = Buffer.concat([waiting, bytes]);
    if (typeof done === 'function') done();
    return true;
  };
  return {
    left: () => waiting.length,
    give: (n = waiting.length) => {
      direct(waiting.subarray(0, n));
      waiting = waiting.subarray(n);
    },
  };
}

test('the bytes of a frame that is not whole yet are held for its connection in the room for what is put together, one connection\'s part of it at most: a peer that sends more of one frame than that is hung up on (C-883 item 6)', async () => {
  // (128 MiB, half of it in 32 parts: 2 MiB of one unfinished frame. A frame may be 16
  // MiB on the link, and no node sends one longer than 1 MiB and a little.)
  const part = PEER.joinBytes / 2 / PEER.maxPeers;
  assert.deepEqual([part, PEER.maxFrame, PEER.chunkBytes < part / 2], [2 * 1024 * 1024, 16 * 1024 * 1024, true]);
  const a = await node(newClock());
  const closes = () => a.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  const there = (r) => a.peers.list().some((p) => p.key === r.key);
  assert.equal(a.peers.joining, 0);
  // A frame comes in two halves: the first is held for the connection, less the 20 bytes
  // that say how long the frame is, until the frame is whole.
  const r = await rogue(a);
  const held = heldBack(r);
  r.send({ t: T.ping });
  assert.equal(held.left(), linkSealedBytes(1));
  held.give(800);
  await settled(() => a.peers.joining === 780, 'held');
  // Another connection's is held beside it.
  const s = await rogue(a);
  const other = heldBack(s);
  s.send({ t: T.ping });
  other.give(520);
  await settled(() => a.peers.joining === 780 + 500, 'both held');
  // The rest comes: the frame is whole, read and answered, and nothing is held for it.
  held.give();
  await settled(() => r.asked(T.pong).length === 1 && a.peers.joining === 500, 'answered');
  // A connection that goes holds nothing.
  s.socket.destroy();
  await settled(() => !there(s) && a.peers.joining === 0, 'left');
  // A longer frame, a little at a time: up to a connection's part it is held, and with
  // the next bytes the connection is hung up on. No fault: it may come again at once.
  const big = await rogue(a);
  const drip = heldBack(big);
  big.raw(Buffer.alloc(3 * 1024 * 1024));
  drip.give(part + 20);
  await settled(() => a.peers.joining === part, 'held');
  assert.deepEqual([there(big), closes().filter(([key]) => key === big.key)], [true, []]);
  drip.give(1);
  await settled(() => !there(big), 'hung up on');
  assert.deepEqual([closes().at(-1), a.peers.joining, a.faults(), there(r)], [[big.key, 'join_full'], 0, [], true]);
  const again = await back(a, big);
  assert.equal(again.closed, null);
});

test('a peer that is told to end the answer it is being sent is given no more of it: the answer ends with `gone` (C-883 item 8)', async () => {
  // (Little waits in the socket, so that a long answer is made as it is read.)
  const a = await chain(newClock(), { sendAhead: 2048 });
  assert.equal(T.cancel, 16);
  const serve = a.node.serve.bind(a.node);
  const made = [];
  a.node.serve = (h) => { made.push(h); return serve(h); };
  const r = await rogue(a);
  const blocks = () => r.frames.map((f) => wireDecode(f)).filter((m) => m.t === T.block || (m.t === T.chunk && m.at === 0)).length;
  // Told so with no answer on its way: nothing comes of it, and the next asking is
  // answered whole.
  r.send({ t: T.cancel });
  await pause(60);
  assert.deepEqual(await answerTo(r, blocksAsk(2), 1), [blockWire(a, 2)]);
  // Sixteen blocks asked for, and at once the word to end it: a block or two were on
  // their way, the rest are not made, and the answer ends with `gone`.
  const base = [blocks(), made.length];
  r.send(blocksAsk(1, 16, 16 * 1024 * 1024));
  r.send({ t: T.cancel });
  await settled(() => r.asked(T.gone).length === 1, 'ended');
  await pause(100);
  assert.ok(blocks() - base[0] < 8 && made.length - base[1] < 8, `${blocks() - base[0]} blocks came, ${made.length - base[1]} were made`);
  assert.deepEqual([r.asked(T.gone), a.faults(), r.closed], [[{ t: T.gone, what: T.getBlocks }], [], null]);
  // It is a peer as before: what it asks next is answered whole.
  assert.deepEqual(await answerTo(r, blocksAsk(3), 1), [blockWire(a, 3)]);
  assert.equal(r.asked(T.gone).length, 1);
});

test('peers that read nothing hold what waits for them in their own parts of the room, and of the shared half one piece each at most: a long answer for a peer that reads is still made once and kept (C-884 item 2)', async () => {
  const clock = newClock();
  const a = await node(clock, { limits: { chunkBytes: PIECE, sendAhead: 16 * 1024 } });
  for (let i = 0; i < 2; i++) a.fund(4);
  a.mine();
  const heights = [];
  for (let h = 1; h <= a.node.height; h++) heights.push(h);
  const [x, y] = heights.sort((p, q) => blockWire(a, q).length - blockWire(a, p).length).slice(0, 2);
  const [wx, wy] = [blockWire(a, x), blockWire(a, y)];
  assert.ok(wy.length > 8 * PIECE);
  const piece = linkSealedBytes(piecesOf(wx)[0].length);
  const headers = linkSealedBytes(peerFrame({ t: T.headers, from: 1, headers: a.node.headers(1, a.node.height) }).length);
  // The shared half of the room: the two long blocks, kept, and eight pieces more. An
  // answer of headers is longer than what is left of it beside the blocks.
  a.peers.limits.serveBytes = 2 * (wx.length + wy.length + 8 * PIECE);
  assert.ok(headers > 8 * PIECE);
  const serve = a.node.serve.bind(a.node);
  const made = new Map();
  a.node.serve = (h) => {
    made.set(h, (made.get(h) ?? 0) + 1);
    return serve(h);
  };
  const closes = () => a.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  // Four peers ask for the first long block again and again and read nothing, until an
  // answer stands on each link; then each asks for headers, six times over.
  const still = [];
  for (let i = 0; i < 4; i++) {
    const r = await rogue(a);
    await stood(a, r, x);
    still.push(r);
  }
  const reader = await rogue(a);
  for (const r of still) for (let i = 0; i < 6; i++) r.send({ t: T.getHeaders, locator: [] });
  await pause(200);
  // Of the shared half each holds one piece at most (before, the answers of headers
  // went there too, as many as it took to fill it).
  const peers = [...a.peers.peers].filter((p) => still.some((r) => r.key === p.key));
  assert.deepEqual([peers.length, peers.map((p) => p.serve.spare <= piece), closes(), a.faults()], [4, [true, true, true, true], [], []]);
  // So there is room to keep the other long block: the peer that reads is given it, made
  // once for the whole answer (before: once for each of its pieces, for it was not kept).
  assert.deepEqual(await answerTo(reader, blocksAsk(y), 1), [wy]);
  assert.deepEqual([made.get(y), [...a.peers.serveCache.kept.keys()].some((k) => k.startsWith(`block:${y}:`)), piecesOf(wy).length > 8], [1, true, true]);
  assert.ok(a.peers.serveRoom.spare <= a.peers.serveCache.bytes + 5 * piece, `${a.peers.serveRoom.spare} in the shared half, ${a.peers.serveCache.bytes} of it kept answers`);
  // The four read again: they are peers as before, each has its headers (the answer
  // waited for room), and nothing is left held.
  for (const r of still) r.socket.resume();
  await settled(() => still.every((r) => r.asked(T.headers).length >= 1), 'headers came', 10_000);
  await settled(() => inHand(a) === 0, 'nothing held', 10_000);
  assert.deepEqual([closes(), a.faults(), still.map((r) => r.closed)], [[], [], [null, null, null, null]]);
});

test('of the shared half of the room a connection has one frame of a long answer and no more, and nothing else that waits for it goes there: not a short answer, not what the node tells all (C-884 item 2)', async () => {
  const closes = (x) => x.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  // A node with eight peers, and a room so small that a connection's own part is less
  // than one piece: a long answer goes through the shared half, a piece at a time. (No
  // place for short frames here, so nothing of it can wait there.)
  const b = await chain(newClock(), { sendAhead: 16 * 1024, controlQueueBytes: 64 });
  const long = blockWire(b, b.big);
  const piece = linkSealedBytes(piecesOf(long)[0].length);
  const idle = [];
  for (let i = 0; i < 6; i++) idle.push(await rogue(b));
  const reader = await rogue(b);
  const still = await rogue(b);
  // (A connection's own part: a little more than half a piece. The shared half: eight
  // times that, room for four pieces.)
  const own = Math.floor(piece / 2) + 100;
  b.peers.limits.serveBytes = 16 * own;
  assert.ok(piece > own && 4 * piece < 8 * own, `a piece is ${piece}`);
  // A peer that reads is given the long block whole.
  assert.deepEqual(await answerTo(reader, blocksAsk(b.big), 1), [long]);
  // A peer that reads nothing has one piece waiting in the shared half, and no more,
  // though four would fit there and 16 KiB may wait on a link.
  await stood(b, still);
  const stillPeer = [...b.peers.peers].find((p) => p.key === still.key);
  assert.deepEqual([stillPeer.serve.spare, stillPeer.serve.own < own, stillPeer.link.queued, closes(b), b.faults()], [piece, true, stillPeer.serve.spare + stillPeer.serve.own, [], []]);
  // The reader is still given it whole meanwhile.
  assert.deepEqual(await answerTo(reader, blocksAsk(b.big), 1), [long]);
  still.socket.resume();
  await settled(() => stillPeer.link.queued === 0, 'all taken', 10_000);
  assert.deepEqual([closes(b), b.faults(), idle.every((r) => r.closed === null)], [[], [], true]);

  // A node with room, and a peer that reads nothing with pieces waiting in its own
  // part. Then its own part is full (the room is made so small that what waits there is
  // more than a connection's part, with eight connections), and the shared half has room.
  // (Four connections before: the long block of this chain is 69 KiB now, a quarter of the
  // half that keeps it is more than the 16 KiB and a piece that wait, and the part was not
  // full.)
  const a = await chain(newClock(), { sendAhead: 16 * 1024 });
  const r = await rogue(a);
  const other = await rogue(a);
  for (let i = 0; i < 6; i++) await rogue(a);
  await stood(a, r);
  const peer = [...a.peers.peers].find((p) => p.key === r.key);
  assert.deepEqual([peer.serve.spare, peer.serve.own > 16 * 1024], [0, true]);
  a.peers.limits.serveBytes = 2 * (a.peers.serveCache.bytes + 8192);
  assert.equal([...a.peers.peers].length, 8);
  assert.ok(a.peers.limits.serveBytes / 2 / 8 < peer.serve.own, `a part is ${a.peers.limits.serveBytes / 2 / 8}, ${peer.serve.own} wait`);
  assert.ok(a.peers.serveRoom.spareFor(4096), `own ${peer.serve.own}, used ${a.peers.serveRoom.used}, shared ${a.peers.serveRoom.spare}, of ${a.peers.limits.serveBytes}`);
  // It asks whether the node is there: the answer waits in the place for short frames,
  // not in the shared half.
  r.send({ t: T.ping });
  await settled(() => peer.controlQueued === linkSealedBytes(1), 'the answer waits');
  assert.equal(peer.serve.spare, 0);
  // The node has a new block, and tells its peers: for this one that is left out (it is
  // told when it reads), and nothing of it waits anywhere.
  const dropped = a.peers.stats.relayDropped;
  const waits = peer.link.queued;
  a.mine();
  await settled(() => other.asked(T.compact).length + other.asked(T.tip).length > 0, 'the other is told');
  await pause(60);
  assert.deepEqual([a.peers.stats.relayDropped > dropped, peer.serve.spare, peer.controlQueued, peer.link.queued, closes(a), a.faults()], [true, 0, linkSealedBytes(1), waits, [], []]);
});

test('a connection holds a long kept answer against the others for less time the longer it is than its share of what is kept: three connections that each read a different long block do not have a fourth peer\'s block made again for every piece for half a minute (C-884 item 3)', async () => {
  const clock = newClock();
  const a = await node(clock, { limits: { chunkBytes: PIECE, sendAhead: 16 * 1024 } });
  for (let i = 0; i < 4; i++) a.fund(4);
  a.mine();
  const heights = [];
  for (let h = 1; h <= a.node.height; h++) heights.push(h);
  const [x, y, z, w] = heights.sort((p, q) => blockWire(a, q).length - blockWire(a, p).length).slice(0, 4);
  const wires = new Map([x, y, z, w].map((h) => [h, blockWire(a, h)]));
  assert.ok(wires.get(w).length > 8 * PIECE);
  const pieces = (h) => piecesOf(wires.get(h)).length;
  // Room to keep three of the long blocks, and not four. Sixteen connections: a
  // connection's share of what is kept is a sixteenth of it, so each of these blocks is
  // more than five shares long, and is held for one reader for less than 6 of the 30
  // seconds by its length: so for the floor, 10 seconds (C-894 item 4).
  a.peers.limits.serveBytes = 2 * (3 * wires.get(x).length + 2 * PIECE);
  assert.equal(PEER.serveHoldMs, 30_000);
  const share = a.peers.limits.serveBytes / 2 / 16;
  const heldMs = (h) => 30_000 * share / wires.get(h).length;
  assert.ok(heldMs(z) > 5000 && heldMs(x) < 6000 && PEER.serveHoldFloorMs === 10_000);
  const serve = a.node.serve.bind(a.node);
  const made = new Map();
  a.node.serve = (h) => {
    made.set(h, (made.get(h) ?? 0) + 1);
    return serve(h);
  };
  const madeOf = (h) => made.get(h) ?? 0;
  const kept = () => [x, y, z, w].filter((h) => [...a.peers.serveCache.kept.keys()].some((k) => k.startsWith(`block:${h}:`)));
  for (let i = 0; i < 12; i++) await rogue(a, { from: `127.0.${70 + i}.1` });
  const three = [];
  for (let i = 0; i < 3; i++) three.push(await rogue(a, { from: `127.0.${90 + i}.1` }));
  const fourth = await rogue(a, { from: '127.0.99.1' });
  let t = Date.now();
  a.peers.now = () => t;
  // Three peers each read a long block, each a different one: the three are kept.
  for (const [i, h] of [x, y, z].entries()) assert.deepEqual(await answerTo(three[i], blocksAsk(h), 1), [wires.get(h)]);
  assert.deepEqual([[x, y, z].map(madeOf), kept()], [[1, 1, 1], [x, y, z]]);
  // A fourth peer asks for a fourth at once: the three are held, each for its reader, and
  // none is put out for it. Its block is given it all the same, made for each piece.
  assert.deepEqual(await answerTo(fourth, blocksAsk(w), 1), [wires.get(w)]);
  assert.deepEqual([madeOf(w), kept()], [pieces(w), [x, y, z]]);
  // Eleven seconds on. One of the three has read from its block again meanwhile; the
  // other two have not. Theirs are held no more (before: for 30 seconds from one piece
  // read, so three connections kept every other peer's long answer from being kept, at
  // the cost of a piece each half minute). The fourth peer's block is kept now, in place
  // of the one read from longest ago, and made once.
  t += 9500;
  assert.deepEqual(await answerTo(three[2], blocksAsk(z), 1), [wires.get(z)]);
  t += 1500;
  const before = madeOf(w);
  assert.deepEqual(await answerTo(fourth, blocksAsk(w), 1), [wires.get(w)]);
  assert.deepEqual([madeOf(w) - before, madeOf(z), kept(), a.faults()], [1, 1, [y, z, w], []]);
  // The first peer asks for its block again. Of the three kept, the one whose reader
  // went on reading is held still, and so is the one just read: the one not read from
  // for eleven seconds goes.
  const again = madeOf(x);
  assert.deepEqual(await answerTo(three[0], blocksAsk(x), 1), [wires.get(x)]);
  assert.deepEqual([madeOf(x) - again, kept(), a.faults()], [1, [x, z, w], []]);
});

test('a peer that stops taking anything is asked after two minutes and freed after three, with bytes on their way to it or not; a reader that takes them again in that time stays (C-894 item 5)', async (t) => {
  // (C-884 item 4 left a peer with bytes on their way to it alone for the link's stall
  // time, ten minutes, because what it was asked waits behind those bytes: a peer that
  // was gone held its place for eleven minutes. A reader says what came to it within the
  // link's `ackMs`, its last bytes too, so one that takes anything is heard of in time.)
  assert.deepEqual([PEER.idleMs, PEER.pingMs, PEER.sendStallMs], [120_000, 60_000, 600_000]);
  const clock = heldClock(t);
  try {
    const a = await chain(newClock());
    const closes = () => a.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
    const there = (r) => a.peers.list().some((p) => p.key === r.key);
    const linkOf = (r) => [...a.peers.peers].find((p) => p.key === r.key).link;
    // A reader stops reading, and an answer of headers is sent to it: the system's
    // buffers take it whole, so nothing waits on the node's link, and the reader has
    // not had it.
    const standing = async () => {
      const r = await rogue(a);
      r.socket.pause();
      const sent = a.peers.stats.framesOut;
      r.send({ t: T.getHeaders, locator: [] });
      await settled(() => a.peers.stats.framesOut > sent && linkOf(r).queued === 0, 'sent');
      assert.ok(linkOf(r).unread > 0);
      return r;
    };
    const r = await standing();
    // It stands still for two and a half minutes. After two it is asked whether it is
    // there (the question waits behind its answer), and it is not closed.
    for (let s = 0; s < 30; s++) {
      clock.on(5000);
      await clock.really(1);
      assert.deepEqual([there(r), closes()], [true, []], `after ${5 * (s + 1)} s`);
    }
    // It reads again: its answer comes, and the question. Its link says that the bytes
    // came, which is word of it: it is not closed when the minute is over.
    r.socket.resume();
    await settled(() => r.asked(T.headers).length === 1 && r.asked(T.ping).length === 1, 'read');
    r.socket.pause();
    clock.on(40_000);
    await clock.really(20);
    assert.deepEqual([there(r), closes(), linkOf(r).unread], [true, [], 0]);
    // Quiet from then on, it is asked again two minutes after that word, and closed a
    // minute later when nothing has come.
    clock.on(PEER.idleMs);
    await clock.really(20);
    assert.deepEqual([there(r), closes()], [true, []]);
    clock.on(PEER.pingMs + 1);
    await settled(() => closes().length === 1, 'closed');
    assert.deepEqual(closes(), [[r.key, 'dead']]);
    // A peer that never reads again, with bytes on their way to it: asked after two
    // minutes, and closed after three. (Before: after eleven.)
    const gone = await standing();
    for (let s = 0; s < 35; s++) {
      clock.on(5000);
      await clock.really(1);
    }
    assert.deepEqual([there(gone), closes().length, linkOf(gone).unread > 0], [true, 1, true]);
    clock.on(10_000);
    await settled(() => closes().length === 2, 'closed');
    assert.deepEqual([closes()[1], a.faults()], [[gone.key, 'dead'], []]);
  } finally {
    clock.stop();
  }
});

test('the link\'s word that bytes came is by itself word of a peer: a reader with nothing waiting on the node\'s link, taking what is on its way to it a few bytes every half minute, is never asked whether it is there and never closed (C-884 item 8)', async (t) => {
  assert.deepEqual([PEER.idleMs, PEER.pingMs, PEER.sendStallMs], [120_000, 60_000, 600_000]);
  const clock = heldClock(t);
  try {
    const a = await chain(newClock());
    const closes = () => a.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
    const there = (r) => a.peers.list().some((p) => p.key === r.key);
    // A reader stops reading, and an answer of headers is sent to it: the system's
    // buffers take it whole. Nothing waits on the node's link (so the rule for a peer
    // with something waiting does not hold it), and bytes are on their way. They are
    // taken below from what the reader's socket has read in: so all the node wrote has
    // come to it first. (That the node's socket took them is not that: in the turn of
    // the loop in which the node writes them, the reader's socket has not read yet. A
    // host that stood still while the node answered had the check of time run in that
    // same turn, the first take found nothing, the reader said nothing, and it was not
    // heard: 'after 0.5 min'.)
    const r = await rogue(a);
    const peer = [...a.peers.peers].find((p) => p.key === r.key);
    r.socket.pause();
    const sent = a.peers.stats.framesOut;
    r.send({ t: T.getHeaders, locator: [] });
    await settled(() => a.peers.stats.framesOut > sent && peer.link.queued === 0 && r.socket.bytesRead === peer.socket.bytesWritten, 'sent');
    const unread = peer.link.unread;
    assert.ok(unread > 4096);
    // It takes 16 bytes every half minute, for fourteen minutes, and says nothing but
    // that bytes came. That word is word of it each time: it is there, and is not asked.
    // (Without it nothing would have been heard of it for two minutes, and it would be
    // asked, and closed at three: C-894 item 5.)
    // (It said so each time: it was heard then, and what is on its way to it is less by
    // the 16 bytes it took. From the second time on: in the first half minute each side
    // also says that the other's words from before came, the request among them, whichever
    // of those were not said yet. Those words are bytes on their way as well, 1,060 each,
    // so what is on its way was more after the first time than before it in most runs,
    // and the check that it was less by the end failed.)
    let was = null;
    for (let s = 0; s < 28; s++) {
      // (What the node sent crosses a real socket: on a busy host it may not be at the
      // reader yet, and a read then takes nothing, so the reader has nothing to say.
      // It takes its 16 bytes once they are there. Its word that they came crosses the
      // socket the other way: wait for it to be heard, not a fixed time; a word that
      // never comes fails here.)
      await settled(() => r.socket.readableLength >= 16, `bytes at the reader after ${(s + 1) / 2} min`);
      clock.on(30_000);
      sip(r.socket, 16);
      await clock.really(3);
      await settled(() => a.peers.now() - peer.heard < 1000, `heard after ${(s + 1) / 2} min`);
      assert.deepEqual([there(r), closes(), peer.pinged, peer.link.queued], [true, [], null, 0], `after ${(s + 1) / 2} min`);
      const now = peer.link.unread;
      assert.deepEqual([s === 0 ? null : was - now, a.peers.now() - peer.heard < 1000], [s === 0 ? null : 16, true], `after ${(s + 1) / 2} min`);
      was = now;
    }
    assert.ok(was > 4096 - 28 * 16);
    assert.deepEqual([r.asked(T.headers).length, a.faults()], [0, []]);
  } finally {
    clock.stop();
  }
});

test('a slow reader that goes on taking pieces of a long block keeps it: with others asking for other long blocks all the while, its block is not made again for each piece (C-894 item 4)', async () => {
  // (Owner ruling, C-873: "Never hang up on a slow honest reader however slow"; and it
  // is not to pay for being slow either.) A long answer is held for its reader for less
  // time the longer it is than the reader's share of what is kept (C-884 item 3): one
  // sixteen shares long for under 2 of the 30 seconds. A reader that takes a piece
  // every 8 seconds had it put out between any two pieces when another long answer
  // wanted the room, and made again for the next piece, each time. An answer is now
  // held for no less than the floor, 10 seconds, from when it was last read from.
  const clock = newClock();
  const a = await node(clock, { limits: { chunkBytes: PIECE, sendAhead: 16 * 1024 } });
  for (let i = 0; i < 2; i++) a.fund(4);
  a.mine();
  const heights = [];
  for (let h = 1; h <= a.node.height; h++) heights.push(h);
  const [x, y] = heights.sort((p, q) => blockWire(a, q).length - blockWire(a, p).length).slice(0, 2);
  const wires = new Map([x, y].map((h) => [h, blockWire(a, h)]));
  assert.ok(wires.get(y).length > 8 * PIECE);
  // Room to keep one of the long blocks, and not two. Sixteen connections.
  a.peers.limits.serveBytes = 2 * (wires.get(x).length + 2 * PIECE);
  assert.deepEqual([PEER.serveHoldMs, PEER.serveHoldFloorMs], [30_000, 10_000]);
  const share = a.peers.limits.serveBytes / 2 / 16;
  assert.ok(30_000 * share / wires.get(y).length < 2500);
  const serve = a.node.serve.bind(a.node);
  const made = new Map();
  a.node.serve = (h) => {
    made.set(h, (made.get(h) ?? 0) + 1);
    return serve(h);
  };
  const madeOf = (h) => made.get(h) ?? 0;
  const pieces = (h) => piecesOf(wires.get(h)).length;
  const kept = () => [x, y].filter((h) => [...a.peers.serveCache.kept.keys()].some((k) => k.startsWith(`block:${h}:`)));
  for (let i = 0; i < 14; i++) await rogue(a, { from: `127.0.${70 + i}.1` });
  const slow = await rogue(a, { from: '127.0.90.1' });
  const other = await rogue(a, { from: '127.0.91.1' });
  let t = Date.now();
  a.peers.now = () => t;
  assert.deepEqual(await answerTo(slow, blocksAsk(x), 1), [wires.get(x)]);
  assert.deepEqual([madeOf(x), kept()], [1, [x]]);
  // Every 8 seconds the other peer asks for its block, and then the slow reader reads
  // from its own again. Its block is held all the while, and made once. (The other's
  // is given it all the same, made for each piece: there is room to keep one.)
  for (let round = 1; round <= 4; round++) {
    t += 8000;
    assert.deepEqual(await answerTo(other, blocksAsk(y), 1), [wires.get(y)]);
    assert.deepEqual(await answerTo(slow, blocksAsk(x), 1), [wires.get(x)]);
    assert.deepEqual([madeOf(x), madeOf(y), kept()], [1, round * pieces(y), [x]], `round ${round}`);
  }
  // A reader that has stopped holds its block for the 10 seconds and no longer.
  t += 9900;
  assert.deepEqual(await answerTo(other, blocksAsk(y), 1), [wires.get(y)]);
  assert.deepEqual([madeOf(y), kept()], [5 * pieces(y), [x]]);
  t += 200;
  assert.deepEqual(await answerTo(other, blocksAsk(y), 1), [wires.get(y)]);
  assert.deepEqual([madeOf(y), madeOf(x), kept(), a.faults()], [5 * pieces(y) + 1, 1, [y], []]);
});
