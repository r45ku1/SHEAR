// The peer link (roadmap R164; rulings C-851, C-852): X25519 plus HQC-1 with fresh keys for
// every connection, HKDF-SHA-384 over both secrets and the handshake, ChaCha20-Poly1305 in each
// direction. These tests drive the two ends of a link directly, byte for byte as a wire would.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';

import { LinkEnd, linkKeys, linkBucket, linkSealedBytes, LINK, LINK_HELLO_BYTES, LINK_REPLY_BYTES } from './qr/link.js';
import { QR_REGTEST_BOOK } from './qr/params.js';

const BOOK = QR_REGTEST_BOOK;

// Two ends and the wire between them. `wire` may change, drop or keep what passes.
function pair({ a = {}, b = {} } = {}) {
  const i = new LinkEnd({ role: 'initiator', book: BOOK, ...a });
  const r = new LinkEnd({ role: 'responder', book: BOOK, ...b });
  const seen = { toR: [], toI: [] };
  const got = { i: [], r: [] };
  // Carry bytes until neither end has more to say.
  const carry = (toR, toI = []) => {
    let forR = [...toR];
    let forI = [...toI];
    while (forR.length || forI.length) {
      const nextI = [];
      const nextR = [];
      for (const bytes of forR) {
        seen.toR.push(bytes);
        const out = r.feed(bytes);
        got.r.push(...out.frames);
        nextI.push(...out.send);
      }
      for (const bytes of forI) {
        seen.toI.push(bytes);
        const out = i.feed(bytes);
        got.i.push(...out.frames);
        nextR.push(...out.send);
      }
      forR = nextR;
      forI = nextI;
    }
  };
  return { i, r, seen, got, carry };
}
function opened(opts) {
  const p = pair(opts);
  p.carry([p.i.start()]);
  assert.deepEqual([p.i.open, p.r.open], [true, true]);
  return p;
}

test('two ends agree on a link and carry frames both ways, however the bytes are cut', () => {
  const p = pair();
  assert.deepEqual([p.i.open, p.r.open], [false, false]);
  const hello = p.i.start();
  assert.equal(hello.length, LINK_HELLO_BYTES);
  // Before the link is open nothing can be sent on it.
  assert.throws(() => p.i.seal(Buffer.from('early')), /^Error: qr_link_state$/);
  // The hello arrives one byte at a time.
  const back = [];
  for (const byte of hello) back.push(...p.r.feed(Buffer.from([byte])).send);
  assert.equal(p.r.open, false, 'the responder waits for the initiator to confirm');
  assert.equal(Buffer.concat(back).length, LINK_REPLY_BYTES + LINK.confirmBytes);
  p.carry([], back);
  assert.deepEqual([p.i.open, p.r.open], [true, true]);
  assert.ok(p.i.sessionId.equals(p.r.sessionId));
  assert.equal(p.i.sessionId.length, 48);

  const sent = [Buffer.alloc(0), Buffer.from('one'), randomBytes(70_000), Buffer.from('last')];
  // All frames in one run of bytes, cut at odd places.
  const run = Buffer.concat(sent.map((f) => p.i.seal(f)));
  for (let at = 0; at < run.length; at += 4099) p.carry([run.subarray(at, at + 4099)]);
  assert.deepEqual(p.got.r, sent);
  p.carry([], [p.r.seal(Buffer.from('and back'))]);
  assert.deepEqual(p.got.i, [Buffer.from('and back')]);
  // Each connection has its own keys: the same frame is other bytes on another link.
  const q = opened();
  assert.equal(q.i.sessionId.equals(p.i.sessionId), false);
  assert.equal(q.i.seal(Buffer.from('one')).equals(p.i.seal(Buffer.from('one'))), false);
});

test('what crosses the wire shows neither a frame nor its length, and the keys need both secrets', () => {
  const p = opened();
  const secret = Buffer.from('a transaction no one else should read '.repeat(8));
  const a = p.i.seal(secret);
  const b = p.i.seal(secret);
  // The same frame twice is not the same bytes, and neither holds the frame.
  assert.equal(a.equals(b), false);
  assert.equal(a.includes(secret.subarray(0, 16)), false);
  // A sealed frame is its length sealed (4 + 16 bytes), then the frame sealed with its
  // padding (its bucket + 16).
  assert.equal(a.length, 4 + 16 + linkBucket(secret.length) + 16);
  const len = Buffer.alloc(4);
  len.writeUInt32BE(secret.length);
  assert.equal(a.subarray(0, 4).equals(len), false);
  p.carry([a, b]);
  assert.deepEqual(p.got.r, [secret, secret]);

  // The two keys come from both shared secrets and the whole handshake: change any one of
  // the three and both keys are others.
  const x = randomBytes(32);
  const hqc = randomBytes(32);
  const transcript = randomBytes(48);
  const base = linkKeys({ x25519: x, hqc, transcript });
  assert.deepEqual([base.toResponder.length, base.toInitiator.length, base.sessionId.length], [32, 32, 48]);
  assert.equal(base.toResponder.equals(base.toInitiator), false);
  assert.deepEqual(linkKeys({ x25519: x, hqc, transcript }), base);
  for (const other of [{ x25519: randomBytes(32), hqc, transcript }, { x25519: x, hqc: randomBytes(32), transcript }, { x25519: x, hqc, transcript: randomBytes(48) }]) {
    const k = linkKeys(other);
    assert.equal(k.toResponder.equals(base.toResponder), false);
    assert.equal(k.toInitiator.equals(base.toInitiator), false);
    assert.equal(k.sessionId.equals(base.sessionId), false);
  }
  assert.throws(() => linkKeys({ x25519: x.subarray(1), hqc, transcript }), /^Error: qr_link_keys$/);
});

test('a handshake that was changed on the way opens no link', () => {
  // One bit anywhere in the hello: the two ends hold different keys, and the first sealed
  // bytes (the confirmation) do not check.
  for (const at of [LINK.x25519At, 70, 100, 1000, LINK_HELLO_BYTES - 1]) {
    const p = pair();
    const hello = Buffer.from(p.i.start());
    hello[at] ^= 1;
    const reply = Buffer.concat(p.r.feed(hello).send);
    assert.throws(() => p.i.feed(reply), /^Error: qr_link_auth$/, `hello byte ${at}`);
    assert.equal(p.i.open, false);
  }
  // Also a bit that changes neither secret: X25519 does not read the top bit of a key, so
  // the two ends still share both secrets. The keys come from the handshake as each end saw
  // it, so this opens no link either.
  for (const side of ['hello', 'reply']) {
    const p = pair();
    const hello = Buffer.from(p.i.start());
    if (side === 'hello') hello[LINK.x25519At + 31] ^= 0x80;
    const reply = Buffer.concat(p.r.feed(hello).send);
    if (side === 'reply') reply[LINK.x25519At + 31] ^= 0x80;
    assert.throws(() => p.i.feed(reply), /^Error: qr_link_auth$/, `top bit of the ${side} key`);
  }
  // One bit anywhere in the reply.
  for (const at of [LINK.x25519At, 70, 100, 3000, LINK_REPLY_BYTES - 1, LINK_REPLY_BYTES + 3]) {
    const p = pair();
    const reply = Buffer.concat(p.r.feed(p.i.start()).send);
    reply[at] ^= 1;
    assert.throws(() => p.i.feed(reply), /^Error: qr_link_auth$/, `reply byte ${at}`);
  }
  // The initiator's confirmation changed: the responder never opens.
  const p = pair();
  const reply = Buffer.concat(p.r.feed(p.i.start()).send);
  const confirm = Buffer.concat(p.i.feed(reply).send);
  assert.equal(confirm.length, LINK.confirmBytes);
  confirm[confirm.length - 1] ^= 1;
  assert.throws(() => p.r.feed(confirm), /^Error: qr_link_auth$/);
  assert.equal(p.r.open, false);
});

test('a hello of another protocol, version or book is refused before any key work', () => {
  const made = () => pair().i.start();
  const refused = (hello, reason, opts) => {
    const r = new LinkEnd({ role: 'responder', book: BOOK, ...opts });
    assert.throws(() => r.feed(hello), new RegExp(`^Error: ${reason}$`));
    // An end that has refused is done: it takes nothing more.
    assert.throws(() => r.feed(made()), /^Error: qr_link_closed$/);
  };
  const magic = made();
  magic[0] ^= 1;
  refused(magic, 'qr_link_magic');
  const version = made();
  version[LINK.magic.length + 1] ^= 1;
  refused(version, 'qr_link_version');
  refused(made(), 'qr_link_book', { book: Buffer.alloc(48, 9) });
  // The same for the reply, on the initiator's side.
  const other = { book: Buffer.alloc(48, 9) };
  const reply = Buffer.concat(new LinkEnd({ role: 'responder', ...other }).feed(new LinkEnd({ role: 'initiator', ...other }).start()).send);
  const j = new LinkEnd({ role: 'initiator', book: BOOK });
  j.start();
  assert.throws(() => j.feed(reply), /^Error: qr_link_book$/);
  // An X25519 key that gives the all-zero secret (a point of small order) is refused.
  const low = made();
  low.fill(0, LINK.x25519At, LINK.x25519At + 32);
  refused(low, 'qr_link_key');
  // Options that make no link.
  assert.throws(() => new LinkEnd({ role: 'neither', book: BOOK }), /^Error: qr_link$/);
  assert.throws(() => new LinkEnd({ role: 'initiator', book: Buffer.alloc(47) }), /^Error: qr_link$/);
  assert.throws(() => new LinkEnd({ role: 'responder', book: BOOK }).start(), /^Error: qr_link_state$/);
});

test('a frame that was changed, repeated, dropped or moved ends the link', () => {
  const cases = {
    'a bit in the sealed length': (f) => [[flip(f[0], 2), f[1]]],
    'a bit in the length tag': (f) => [[flip(f[0], 10), f[1]]],
    'a bit in the frame': (f) => [[flip(f[0], 30), f[1]]],
    'a bit in the frame tag': (f) => [[flip(f[0], f[0].length - 1), f[1]]],
    'a frame sent twice': (f) => [[f[0]], [f[0]]],
    'a frame dropped': (f) => [[f[1]]],
    'two frames the other way round': (f) => [[f[1], f[0]]],
  };
  function flip(bytes, at) {
    const out = Buffer.from(bytes);
    out[at] ^= 1;
    return out;
  }
  for (const [name, bend] of Object.entries(cases)) {
    const p = opened();
    const frames = [p.i.seal(Buffer.from('first frame, long enough')), p.i.seal(Buffer.from('second frame'))];
    assert.throws(() => {
      for (const step of bend(frames)) p.carry(step);
    }, /^Error: qr_link_auth$/, name);
    // The end that saw it is done, in both directions.
    assert.equal(p.r.open, false, name);
    assert.throws(() => p.r.feed(frames[1]), /^Error: qr_link_closed$/, name);
    assert.throws(() => p.r.seal(Buffer.from('x')), /^Error: qr_link_state$/, name);
  }
  // A frame from another link is no frame here.
  const p = opened();
  const q = opened();
  assert.throws(() => p.carry([q.i.seal(Buffer.from('from elsewhere'))]), /^Error: qr_link_auth$/);
  // Nor is an end's own frame sent back to it.
  const s = opened();
  assert.throws(() => s.carry([], [s.i.seal(Buffer.from('echo'))]), /^Error: qr_link_auth$/);
});

test('frames that came whole before the bytes that end a link are given, with the fault: how the bytes were cut on the way changes nothing', () => {
  // Two frames and then one above the receiver's bound, in one run of bytes.
  const p = opened({ a: { maxFrame: 5000 }, b: { maxFrame: 1000 } });
  const run = Buffer.concat([p.i.seal(Buffer.from('one')), p.i.seal(Buffer.from('two')), p.i.seal(Buffer.alloc(1001))]);
  const out = p.r.feed(run);
  assert.deepEqual([out.frames, out.fault?.message, p.r.open], [[Buffer.from('one'), Buffer.from('two')], 'qr_link_frame_size', false]);
  assert.throws(() => p.r.feed(Buffer.alloc(1)), /^Error: qr_link_closed$/);
  // With no frame before it, the fault is thrown, as ever.
  const q = opened({ a: { maxFrame: 5000 }, b: { maxFrame: 1000 } });
  assert.throws(() => q.r.feed(q.i.seal(Buffer.alloc(1001))), /^Error: qr_link_frame_size$/);
  // The same cut in two: the frames first, then the fault.
  const s = opened({ a: { maxFrame: 5000 }, b: { maxFrame: 1000 } });
  const cut = [Buffer.concat([s.i.seal(Buffer.from('one')), s.i.seal(Buffer.from('two'))]), s.i.seal(Buffer.alloc(1001))];
  assert.deepEqual([s.r.feed(cut[0]).frames, s.r.feed(cut[0].subarray(0, 0)).fault], [[Buffer.from('one'), Buffer.from('two')], undefined]);
  assert.throws(() => s.r.feed(cut[1]), /^Error: qr_link_frame_size$/);
});

test('a frame is at most the size the end allows, and the size is known before the frame is read', () => {
  assert.equal(LINK.maxFrame, 16 * 1024 * 1024);
  const p = opened({ a: { maxFrame: 5000 }, b: { maxFrame: 1000 } });
  // An end seals nothing above its own bound.
  assert.throws(() => p.i.seal(Buffer.alloc(5001)), /^Error: qr_link_frame_size$/);
  p.carry([p.i.seal(Buffer.alloc(1000, 7))]);
  assert.deepEqual(p.got.r, [Buffer.alloc(1000, 7)]);
  // One byte above the receiver's bound: refused when its length arrives (20 bytes), before
  // any of the frame is taken.
  const big = p.i.seal(Buffer.alloc(1001));
  assert.throws(() => p.r.feed(big.subarray(0, 20)), /^Error: qr_link_frame_size$/);
  assert.equal(p.r.open, false);
  assert.throws(() => new LinkEnd({ role: 'initiator', book: BOOK, maxFrame: LINK.maxFrame + 1 }), /^Error: qr_link$/);
  assert.throws(() => new LinkEnd({ role: 'initiator', book: BOOK, maxFrame: 0 }), /^Error: qr_link$/);
  // An end holds no more unread bytes than one sealed frame of its bound: what it is fed is
  // used or refused, never piled up.
  const q = opened({ b: { maxFrame: 1000 } });
  const whole = q.i.seal(Buffer.alloc(1000));
  q.r.feed(whole.subarray(0, whole.length - 1));
  assert.ok(q.r.pending <= 4 + 16 + linkBucket(1000) + 16);
  // More than a hello before the link is open is not a hello.
  const r = new LinkEnd({ role: 'responder', book: BOOK });
  assert.throws(() => r.feed(Buffer.alloc(LINK_HELLO_BYTES + 1)), /^Error: qr_link_hello$/);
});

test('the keys are renewed after a set number of frames or bytes, in step on both ends', () => {
  const p = opened({ a: { rekeyFrames: 3, rekeyBytes: 1 << 30 }, b: { rekeyFrames: 3, rekeyBytes: 1 << 30 } });
  assert.deepEqual([p.i.rekeys, p.r.rekeys], [{ out: 0, in: 0 }, { out: 0, in: 0 }]);
  const frames = Array.from({ length: 10 }, (_, n) => Buffer.from(`frame ${n}`));
  for (const f of frames) p.carry([p.i.seal(f)]);
  assert.deepEqual(p.got.r, frames);
  assert.deepEqual([p.i.rekeys, p.r.rekeys], [{ out: 3, in: 0 }, { out: 0, in: 3 }]);
  // The other direction is counted on its own.
  for (const f of frames.slice(0, 4)) p.carry([], [p.r.seal(f)]);
  assert.deepEqual(p.got.i, frames.slice(0, 4));
  assert.deepEqual([p.i.rekeys, p.r.rekeys], [{ out: 3, in: 1 }, { out: 1, in: 3 }]);
  // By bytes as well.
  const q = opened({ a: { rekeyBytes: 2000 }, b: { rekeyBytes: 2000 } });
  for (let n = 0; n < 5; n++) q.carry([q.i.seal(Buffer.alloc(600, n))]);
  assert.equal(q.got.r.length, 5);
  assert.deepEqual([q.i.rekeys.out, q.r.rekeys.in], [2, 2]);
  // Ends that do not renew in step do not understand each other once one has renewed.
  const s = opened({ a: { rekeyFrames: 2 }, b: { rekeyFrames: 5 } });
  s.carry([s.i.seal(Buffer.from('1')), s.i.seal(Buffer.from('2'))]);
  assert.throws(() => s.carry([s.i.seal(Buffer.from('3'))]), /^Error: qr_link_auth$/);
  // The defaults.
  assert.deepEqual([LINK.rekeyFrames, LINK.rekeyBytes], [2 ** 32, 2 ** 30]);
});

test('a sealed frame has one of a few sizes: frames are padded up to a bucket, so their own sizes do not cross the wire', () => {
  // Owner ruling in C-853: a watcher of the wire must not tell a transaction or a share from
  // its size, nor follow one from link to link by it.
  const wireOf = (n) => 4 + 16 + linkBucket(n) + 16;
  // Up to 1,024 bytes: one size. Above, four sizes to each doubling.
  const table = [[0, 1024], [1, 1024], [700, 1024], [1024, 1024], [1025, 1280], [1280, 1280], [1281, 1536], [2048, 2048], [2049, 2560], [373_000, 393_216], [392_000, 393_216], [393_217, 458_752], [2 ** 20, 2 ** 20], [2 ** 20 + 1, 2 ** 20 + 2 ** 18], [LINK.maxFrame, LINK.maxFrame]];
  for (const [n, bucket] of table) assert.equal(linkBucket(n), bucket, `bucket of ${n}`);
  const sizes = new Set();
  for (let n = 0; n <= LINK.maxFrame; n += n < 2 ** 17 ? 61 : 997) {
    const b = linkBucket(n);
    assert.ok(b >= n && b <= Math.max(1024, n + n / 4), `bucket of ${n}`);
    sizes.add(b);
  }
  sizes.add(linkBucket(LINK.maxFrame));
  assert.equal(sizes.size, 1 + 4 * 14);
  assert.throws(() => linkBucket(-1), /^Error: qr_link_frame_size$/);
  assert.throws(() => linkBucket(1.5), /^Error: qr_link_frame_size$/);
  // On the wire: frames of different sizes in one bucket are the same number of bytes, and
  // each comes out as it went in.
  const p = opened();
  const frames = [0, 1, 99, 700, 1024, 1025, 1100, 1280, 1281, 5000, 373_000, 392_000].map((n) => randomBytes(n));
  const sealed = frames.map((f) => p.i.seal(f));
  assert.deepEqual(sealed.map((s) => s.length), frames.map((f) => wireOf(f.length)));
  assert.deepEqual([...new Set(sealed.map((s) => s.length))], [wireOf(0), wireOf(1025), wireOf(1281), wireOf(5000), wireOf(373_000)]);
  // (Cut anywhere on the way, as bytes on a socket are.)
  const all = Buffer.concat(sealed);
  for (let at = 0; at < all.length; at += 70_001) p.carry([all.subarray(at, at + 70_001)]);
  assert.deepEqual(p.got.r, frames);
  // The first frames of a link, which confirm its keys, are padded like any other.
  assert.equal(LINK.confirmBytes, wireOf(48));
  // The keys are renewed by the bytes sent, padding and all, in step on both ends.
  const q = opened({ a: { rekeyBytes: 3000 }, b: { rekeyBytes: 3000 } });
  for (let n = 0; n < 6; n++) q.carry([q.i.seal(Buffer.alloc(10, n))]);
  assert.equal(q.got.r.length, 6);
  assert.deepEqual([q.i.rekeys.out, q.r.rekeys.in], [2, 2]);
  // A receiver's bound is on the frame: one at its bound is taken, padding and all, and it
  // holds no more unread bytes than that frame sealed.
  const s = opened({ b: { maxFrame: 1100 } });
  const most = s.i.seal(Buffer.alloc(1100, 3));
  s.r.feed(most.subarray(0, most.length - 1));
  assert.equal(s.r.pending, wireOf(1100) - 1 - 20);
  s.carry([most.subarray(most.length - 1)]);
  assert.deepEqual(s.got.r, [Buffer.alloc(1100, 3)]);
  assert.throws(() => s.r.feed(s.i.seal(Buffer.alloc(1101)).subarray(0, 20)), /^Error: qr_link_frame_size$/);
});

test('the word that bytes came is no frame: it carries a count, and an end gives it apart from the frames (C-883 item 2)', () => {
  const p = opened();
  // Among frames, in one run of bytes cut at odd places: the frames come as frames (an
  // empty one too), the counts apart, in their order.
  const run = Buffer.concat([p.i.seal(Buffer.from('one')), p.i.sealAck(7), p.i.seal(Buffer.alloc(0)), p.i.sealAck(2 ** 40), p.i.seal(Buffer.from('two'))]);
  const frames = [];
  const acks = [];
  for (let at = 0; at < run.length; at += 333) {
    const out = p.r.feed(run.subarray(at, at + 333));
    frames.push(...out.frames);
    acks.push(...out.acks);
  }
  assert.deepEqual([frames, acks], [[Buffer.from('one'), Buffer.alloc(0), Buffer.from('two')], [7, 2 ** 40]]);
  // It is as long on the wire as the shortest frame.
  assert.equal(p.i.sealAck(1).length, linkSealedBytes(0));
  // A count is a whole number an end can count to.
  for (const bad of [-1, 1.5, 2 ** 53, '7', null]) assert.throws(() => p.i.sealAck(bad), /qr_link_frame/);
});
