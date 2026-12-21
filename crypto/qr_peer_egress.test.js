// What a node sends its peers costs the peer that asked for it (security audit #4). A peer that
// asks for blocks names how many bytes it wants: no more than one honest ask (PEER.askBytes),
// or it is not a message of the protocol. And every frame of a long answer (blocks, parts, the
// transactions a block names, what is held) is paid from that connection's egress tokens: they
// start empty and fill with time, so a peer that asks again and again is sent no more than its
// rate, however little it sends. The peers that came share one rate (serveInBytesPerSec) in
// equal parts, so more connections from one box do not take more of a seed's uplink; a peer
// the node dialled has a rate of its own (serveOutBytesPerSec); an own peer (the pool on this
// machine) is not paced. A new connection starts with no tokens (serveStartBytes), so that
// dialling again buys nothing. The time here is a clock the test moves (peerTime).
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { PEER, PEER_MSG as T, peerFrame, peerSay } from './qr/peer.js';
import { newClock, closePeers, peerNode as node, peerTime, timeTo, pause, settled, rogue, thrownOut, mark } from './qr_dev/peer_kit.js';

after(closePeers);
const PIECE = 512;
const RATE = 1024;
const blockWire = (x, h) => peerFrame(peerSay.block(h, x.node.serve(h)));

async function chain(opts) {
  const a = await node(newClock(), opts);
  a.fund(4);
  for (let i = 0; i < 2; i++) a.mine();
  let all = 0;
  for (let h = 1; h <= Math.min(16, a.node.height); h++) all += blockWire(a, h).length;
  assert.ok(a.node.height >= 16 && all > 8 * RATE, `a chain long enough to pace (${all} bytes)`);
  return Object.assign(a, { all });
}
const got = (r, base) => r.frames.slice(base).reduce((n, f) => n + f.length, 0);
const ask = { t: T.getBlocks, from: 1, count: 16, bytes: PEER.askBytes };
// Let the node and the wire settle with the clock standing still.
const still = () => pause(150);

test('a peer may ask for no more bytes of blocks than one honest ask', async () => {
  const a = await chain({ limits: { chunkBytes: PIECE } });
  const ok = await rogue(a);
  const base = ok.frames.length;
  ok.send({ ...ask, count: 1 });
  await settled(() => got(ok, base) > 0, 'one honest ask answered');
  assert.equal(ok.closed, null);
  const before = mark(a);
  const r = await rogue(a);
  r.send({ ...ask, bytes: PEER.askBytes + 1 });
  await thrownOut(a, r, 'shape', before);
  const huge = await rogue(a);
  huge.send({ ...ask, bytes: 2 ** 32 });
  await thrownOut(a, huge, 'shape', before);
});

test('a peer that came is sent no more than its egress rate: one frame, then the rest only as time passes', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: { chunkBytes: PIECE, serveInBytesPerSec: RATE, serveOutBytesPerSec: RATE, serveBurstBytes: RATE, serveStartBytes: 0 } });
  const r = await rogue(a);
  const base = r.frames.length;
  r.send(ask);
  await still();
  // The tokens start empty: one frame goes, and is owed for.
  const first = got(r, base);
  assert.ok(first > 0 && first <= PIECE + 256, `one frame at once (${first} bytes)`);
  // However long the wire waits, nothing more comes while the clock stands still.
  for (let i = 0; i < 5; i++) r.send({ t: T.ping });
  await still();
  assert.ok(got(r, base) <= PIECE + 256 + 5 * 64, `nothing more without time (${got(r, base)} bytes)`);
  // A second: about a second's rate more.
  await timeTo(time, time.ms + 1000, still);
  const second = got(r, base);
  assert.ok(second > first && second <= first + RATE + PIECE + 256, `a second's rate (${second - first} bytes)`);
  // In time the whole answer comes, at the rate.
  await timeTo(time, time.ms + Math.ceil((1000 * a.all) / RATE) + 2000, still);
  assert.ok(got(r, base) >= a.all, `the whole answer in time (${got(r, base)} of ${a.all})`);
  assert.equal(r.closed, null);
  assert.deepEqual(a.faults(), []);
});

test('the peers that came share one egress rate: two connections are sent no more than one would be', async () => {
  const time = peerTime();
  const a = await chain({ time, limits: { chunkBytes: PIECE, serveInBytesPerSec: RATE, serveOutBytesPerSec: 64 * RATE, serveBurstBytes: RATE, serveStartBytes: 0 } });
  const r1 = await rogue(a);
  const r2 = await rogue(a);
  const b1 = r1.frames.length;
  const b2 = r2.frames.length;
  r1.send(ask);
  r2.send(ask);
  await still();
  const start = got(r1, b1) + got(r2, b2);
  await timeTo(time, time.ms + 4000, still);
  const sent = got(r1, b1) + got(r2, b2) - start;
  assert.ok(sent > RATE && sent <= 4 * RATE + 2 * (PIECE + 256), `four seconds of one rate between them (${sent} bytes)`);
  // Each has its part.
  assert.ok(got(r1, b1) > PIECE && got(r2, b2) > PIECE, 'each is sent its share');
});

test('an own peer (the pool on this machine) is not paced', async () => {
  const time = peerTime();
  const a = await chain({ time, ownPeers: ['127.0.0.1'], limits: { chunkBytes: PIECE, serveInBytesPerSec: RATE, serveOutBytesPerSec: RATE, serveBurstBytes: RATE, serveStartBytes: 0 } });
  const r = await rogue(a);
  const base = r.frames.length;
  r.send(ask);
  await settled(() => got(r, base) >= a.all, 'the whole answer with the clock still');
  assert.equal(r.closed, null);
});

test('the shipped limits: one honest ask fits the burst, the peers that came share 16 MiB a second, and a connection starts with none', () => {
  assert.equal(PEER.serveBurstBytes, PEER.askBytes);
  assert.equal(PEER.serveInBytesPerSec, 16 * 1024 * 1024);
  assert.equal(PEER.serveOutBytesPerSec, 16 * 1024 * 1024);
  // A new connection starts with none: dialling again buys nothing.
  assert.equal(PEER.serveStartBytes, 0);
});
