// The shared vector of the peer link (crypto/qr/link.js, QR-DESIGN section 33), for the wallet's
// end of the link (wallet/lib/qr/qr_link.dart). Checked against link.js by
// crypto/qr_link_vectors.test.js, and against the Dart port by wallet/test/qr_link_vector_test.dart.
//
// The pure parts as link.js computes them: the padding buckets, the sealed sizes and the keys from
// given secrets and a given handshake hash. The rest of a link (the hello and reply, the
// confirmations, sealed frames and acks, counters and renewed keys) is only reachable through
// LinkEnd, which draws its own randomness: X25519 keys from generateKeyPairSync and HQC-1 seeds,
// messages and salts from randomBytes. For the vector those two are given fixed values for the
// time two LinkEnds talk in memory (node:module syncBuiltinESMExports, so link.js and hqc.js take
// them as they are written, unchanged), and every byte that crosses between the ends is recorded
// with the randomness that made it. The Dart initiator given the same randomness must send the
// same bytes and read the responder's.
// Run it to write the file again after a change: node crypto/vectors/qr_link.mjs
import fs from 'node:fs';
import path from 'node:path';
import { createRequire, syncBuiltinESMExports } from 'node:module';
import { fileURLToPath } from 'node:url';

import { LinkEnd, linkBucket, linkSealedBytes, linkKeys, LINK, LINK_HELLO_BYTES, LINK_REPLY_BYTES } from '../qr/link.js';
import { HQC1, hqcKeygenFrom, hqcDecaps } from '../qr/hqc.js';
import { QR_REGTEST_BOOK } from '../qr/params.js';

const nodeCrypto = createRequire(import.meta.url)('node:crypto');
const { createHash, createPrivateKey, createPublicKey, diffieHellman } = nodeCrypto;

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const sha384 = (b) => createHash('sha384').update(b).digest('hex');
// Bytes on the wire: in full when short, else their length and SHA-384.
const wire = (b) => (b.length <= 4096 ? { hex: hex(b) } : { length: b.length, sha384: sha384(b) });

const PKCS8_X25519 = Buffer.from('302e020100300506032b656e04220420', 'hex');
const SPKI_X25519 = Buffer.from('302a300506032b656e032100', 'hex');
const xPrivate = (secret) => createPrivateKey({ key: Buffer.concat([PKCS8_X25519, secret]), format: 'der', type: 'pkcs8' });
const xPublic = (secret) => createPublicKey(xPrivate(secret)).export({ type: 'spki', format: 'der' }).subarray(-32);

// Run `fn` while generateKeyPairSync('x25519') gives the X25519 secrets of `xs` in order and
// randomBytes gives the buffers of `bytes` in order. Every one is used, and nothing else is drawn.
function withRandom({ xs, bytes }, fn) {
  const saved = { generateKeyPairSync: nodeCrypto.generateKeyPairSync, randomBytes: nodeCrypto.randomBytes };
  const xq = [...xs];
  const bq = [...bytes];
  nodeCrypto.generateKeyPairSync = (type) => {
    if (type !== 'x25519' || xq.length === 0) throw new Error('vector: unexpected key pair');
    const privateKey = xPrivate(xq.shift());
    return { privateKey, publicKey: createPublicKey(privateKey) };
  };
  nodeCrypto.randomBytes = (n) => {
    if (bq.length === 0 || bq[0].length !== n) throw new Error(`vector: unexpected randomBytes(${n})`);
    return Buffer.from(bq.shift());
  };
  syncBuiltinESMExports();
  try {
    const out = fn();
    if (xq.length || bq.length) throw new Error('vector: randomness left over');
    return out;
  } finally {
    Object.assign(nodeCrypto, saved);
    syncBuiltinESMExports();
  }
}

const transcriptOf = (hello, reply) => createHash('sha384').update('QUILL link v1 transcript', 'ascii').update(hello).update(reply).digest();

// One link between two LinkEnds in memory, from fixed randomness. `steps`: what each end seals
// once the link is open, in order: { by, frame: [size, seed] } or { by, ack: count }.
function session({ name, seed, initiator = {}, responder = {}, steps }) {
  const random = {
    initiator: { xSecret: run(32, seed), hqcSeed: run(32, seed + 1) },
    responder: { xSecret: run(32, seed + 2), m: run(16, seed + 3), salt: run(16, seed + 4) },
  };
  const play = () => withRandom({
    xs: [random.initiator.xSecret, random.responder.xSecret],
    bytes: [random.initiator.hqcSeed, random.responder.m, random.responder.salt],
  }, () => {
    const i = new LinkEnd({ role: 'initiator', book: QR_REGTEST_BOOK, ...initiator });
    const r = new LinkEnd({ role: 'responder', book: QR_REGTEST_BOOK, ...responder });
    const hello = i.start();
    const back = r.feed(hello);
    const replyAndConfirm = Buffer.concat(back.send);
    const toI = i.feed(replyAndConfirm);
    const confirm = Buffer.concat(toI.send);
    const last = r.feed(confirm);
    if (!i.open || !r.open || last.send.length || last.frames.length || toI.frames.length) throw new Error('vector: the link did not open');
    const out = steps.map((s) => {
      const from = s.by === 'initiator' ? i : r;
      const to = s.by === 'initiator' ? r : i;
      const payload = s.frame ? run(...s.frame) : null;
      const sealed = payload ? from.seal(payload) : from.sealAck(s.ack);
      const got = to.feed(sealed);
      if (payload ? !(got.frames.length === 1 && got.frames[0].equals(payload) && got.acks.length === 0) : !(got.frames.length === 0 && got.acks.length === 1 && got.acks[0] === s.ack)) throw new Error('vector: a step did not come through');
      return { ...s, wire: wire(sealed), rekeys: { initiator: i.rekeys, responder: r.rekeys } };
    });
    return { i, r, hello, replyAndConfirm, confirm, out };
  });
  const a = play();
  // The same randomness makes the same link: what is recorded is all that made it.
  const b = play();
  if (!a.hello.equals(b.hello) || !a.replyAndConfirm.equals(b.replyAndConfirm) || !a.confirm.equals(b.confirm) || JSON.stringify(a.out) !== JSON.stringify(b.out)) throw new Error('vector: not reproducible');
  if (a.hello.length !== LINK_HELLO_BYTES || a.replyAndConfirm.length !== LINK_REPLY_BYTES + LINK.confirmBytes || a.confirm.length !== LINK.confirmBytes) throw new Error('vector: sizes');

  // The handshake's parts, from the randomness: the layouts, both secrets, the handshake hash and
  // the keys, which must be the keys the two ends hold.
  const reply = a.replyAndConfirm.subarray(0, LINK_REPLY_BYTES);
  const ihqc = hqcKeygenFrom(random.initiator.hqcSeed);
  const sharedX = diffieHellman({ privateKey: xPrivate(random.initiator.xSecret), publicKey: createPublicKey({ key: Buffer.concat([SPKI_X25519, reply.subarray(LINK.x25519At, LINK.x25519At + 32)]), format: 'der', type: 'spki' }) });
  const sharedHqc = hqcDecaps(ihqc.secretKey, Buffer.from(reply.subarray(LINK.x25519At + 32)));
  const transcript = transcriptOf(a.hello, reply);
  const keys = linkKeys({ x25519: Buffer.from(sharedX), hqc: Buffer.from(sharedHqc), transcript });
  if (!keys.sessionId.equals(a.i.sessionId) || !keys.sessionId.equals(a.r.sessionId)) throw new Error('vector: keys');
  const head = Buffer.concat([LINK.magic, Buffer.from([0, LINK.version]), QR_REGTEST_BOOK]);
  if (!a.hello.equals(Buffer.concat([head, xPublic(random.initiator.xSecret), ihqc.publicKey]))) throw new Error('vector: hello layout');
  if (!reply.subarray(0, LINK.x25519At + 32).equals(Buffer.concat([head, xPublic(random.responder.xSecret)]))) throw new Error('vector: reply layout');

  return {
    name,
    initiator,
    responder,
    random: {
      initiator: { xSecret: hex(random.initiator.xSecret), hqcSeed: hex(random.initiator.hqcSeed) },
      responder: { xSecret: hex(random.responder.xSecret), m: hex(random.responder.m), salt: hex(random.responder.salt) },
    },
    hello: hex(a.hello),
    replyAndConfirm: hex(a.replyAndConfirm),
    confirm: hex(a.confirm),
    parts: {
      initiatorXPublic: hex(xPublic(random.initiator.xSecret)),
      initiatorHqcPublicSha384: sha384(ihqc.publicKey),
      responderXPublic: hex(xPublic(random.responder.xSecret)),
      sharedX: hex(sharedX),
      sharedHqc: hex(sharedHqc),
      transcript: hex(transcript),
      toResponder: hex(keys.toResponder),
      toInitiator: hex(keys.toInitiator),
      sessionId: hex(keys.sessionId),
    },
    steps: a.out,
    rekeys: { initiator: a.i.rekeys, responder: a.r.rekeys },
  };
}

// What a fresh initiator of the first session (the same randomness) makes of a reply that was
// changed on the way, or of frames above its bound: the reason link.js gives.
function refusals(first) {
  const random = first.random;
  const replyAndConfirm = Buffer.from(first.replyAndConfirm, 'hex');
  const initiatorOf = (opts, fn) => withRandom({ xs: [Buffer.from(random.initiator.xSecret, 'hex')], bytes: [Buffer.from(random.initiator.hqcSeed, 'hex')] }, () => {
    const i = new LinkEnd({ role: 'initiator', book: QR_REGTEST_BOOK, ...opts });
    i.start();
    return fn(i);
  });
  const reason = (fn) => {
    try {
      fn();
    } catch (e) {
      return e.message;
    }
    throw new Error('vector: no refusal');
  };
  const x = LINK.x25519At;
  const cases = [
    { name: 'magic', flip: [0, 1] },
    { name: 'version', flip: [LINK.magic.length + 1, 1] },
    { name: 'book', flip: [LINK.magic.length + 2 + 47, 0x80] },
    { name: 'x25519 key all zero', zero: [x, x + 32] },
    { name: 'x25519 key of order 8', set: [x, 'e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800'] },
    { name: 'x25519 key, the top bit no secret reads', flip: [x + 31, 0x80] },
    { name: 'x25519 key, one bit', flip: [x, 1] },
    { name: 'HQC-1 ciphertext', flip: [x + 32 + 1000, 4] },
    { name: 'last byte of the reply', flip: [LINK_REPLY_BYTES - 1, 1] },
    { name: 'confirmation length', flip: [LINK_REPLY_BYTES + 3, 1] },
    { name: 'confirmation tag', flip: [replyAndConfirm.length - 1, 1] },
    { name: 'a byte more than a reply and its confirmation', append: '00' },
  ];
  const bent = cases.map((c) => {
    const b = Buffer.from(replyAndConfirm);
    if (c.flip) b[c.flip[0]] ^= c.flip[1];
    if (c.zero) b.fill(0, c.zero[0], c.zero[1]);
    if (c.set) Buffer.from(c.set[1], 'hex').copy(b, c.set[0]);
    const fed = c.append ? Buffer.concat([b, Buffer.from(c.append, 'hex')]) : b;
    return { ...c, reason: initiatorOf({}, (i) => reason(() => i.feed(fed))) };
  });
  // The responder's frames of the first session, to an initiator whose bound is below the
  // largest: the frames before it come, with the fault.
  const fromR = Buffer.concat(first.steps.filter((s) => s.by === 'responder').map((s) => Buffer.from(s.wire.hex, 'hex')));
  const bound = initiatorOf({ maxFrame: 1000 }, (i) => {
    i.feed(replyAndConfirm);
    const out = i.feed(fromR);
    return { maxFrame: 1000, frames: out.frames.map(hex), acks: out.acks, fault: out.fault?.message ?? null };
  });
  return { bent, bound };
}

export function qrLinkVectors() {
  const sizes = new Set([0, 1, 2, 7, 48, 100, 700, 1023, 1024, 1025, 1100, 1279, 1280, 1281, 1535, 1536, 1537, 2047, 2048, 2049, 4095, 4096, 4097, 5000, 65535, 65536, 65537, 70000, 373000, 392000, 393216, 393217, 2 ** 20 - 1, 2 ** 20, 2 ** 20 + 1, LINK.maxFrame - 1, LINK.maxFrame, LINK.maxFrame + 1, 2 ** 30 + 1, 2 ** 31 - 1, 2 ** 31]);
  for (let k = 11; k <= 31; k++) for (const d of [-1, 0, 1]) sizes.add(2 ** k + d);
  const buckets = [...sizes].filter((n) => n <= 2 ** 31).sort((a, b) => a - b).map((n) => [n, linkBucket(n), linkSealedBytes(n)]);
  const badSizes = [-1, 2 ** 31 + 1, 2 ** 32];
  for (const n of badSizes) {
    try {
      linkBucket(n);
      throw new Error('vector: bucket refused nothing');
    } catch (e) {
      if (e.message !== 'qr_link_frame_size') throw e;
    }
  }

  const keys = [0, 1, 2].map((i) => {
    const x25519 = run(32, 0x10 + i);
    const hqc = run(32, 0x30 + i);
    const transcript = run(48, 0x50 + i);
    const k = linkKeys({ x25519, hqc, transcript });
    return { x25519: hex(x25519), hqc: hex(hqc), transcript: hex(transcript), toResponder: hex(k.toResponder), toInitiator: hex(k.toInitiator), sessionId: hex(k.sessionId) };
  });

  const sessions = [
    session({
      name: 'frames and acks both ways',
      seed: 0x21,
      steps: [
        { by: 'initiator', frame: [0, 1] },
        { by: 'initiator', frame: [1, 2] },
        { by: 'initiator', frame: [1024, 3] },
        { by: 'initiator', frame: [1025, 4] },
        { by: 'initiator', frame: [70000, 5] },
        { by: 'initiator', ack: 12345 },
        { by: 'responder', frame: [0, 6] },
        { by: 'responder', frame: [3, 7] },
        { by: 'responder', ack: 7 },
        { by: 'responder', frame: [1100, 8] },
        { by: 'responder', ack: 2 ** 40 },
        { by: 'initiator', frame: [48, 9] },
      ],
    }),
    session({
      name: 'keys renewed after three frames',
      seed: 0x61,
      initiator: { rekeyFrames: 3 },
      responder: { rekeyFrames: 3 },
      steps: [
        ...Array.from({ length: 7 }, (_, n) => ({ by: 'initiator', frame: [10 + n, 0x70 + n] })),
        ...Array.from({ length: 4 }, (_, n) => ({ by: 'responder', frame: [20 + n, 0x80 + n] })),
        { by: 'responder', ack: 99 },
        { by: 'initiator', ack: 100 },
      ],
    }),
    session({
      name: 'keys renewed after 2500 bytes',
      seed: 0x91,
      initiator: { rekeyBytes: 2500 },
      responder: { rekeyBytes: 2500 },
      steps: [
        ...Array.from({ length: 5 }, (_, n) => ({ by: 'initiator', frame: [1500, 0xa0 + n] })),
        ...Array.from({ length: 3 }, (_, n) => ({ by: 'responder', frame: [1300 + n, 0xb0 + n] })),
      ],
    }),
  ];

  return {
    about: 'Shared vector of the peer link (crypto/qr/link.js, QR-DESIGN section 33): made by crypto/vectors/qr_link.mjs from link.js, checked by crypto/qr_link_vectors.test.js and wallet/test/qr_link_vector_test.dart. A payload [n, s] is n bytes, byte i = (s + 13 i) & 0xff. Wire bytes over 4096 are given by length and SHA-384.',
    book: hex(QR_REGTEST_BOOK),
    link: {
      magic: hex(LINK.magic), version: LINK.version, x25519At: LINK.x25519At, helloBytes: LINK_HELLO_BYTES, replyBytes: LINK_REPLY_BYTES,
      confirmBytes: LINK.confirmBytes, maxFrame: LINK.maxFrame, minBucket: LINK.minBucket, rekeyFrames: LINK.rekeyFrames, rekeyBytes: LINK.rekeyBytes,
      handshakeMs: LINK.handshakeMs, ackMs: LINK.ackMs, ackPerSec: LINK.ackPerSec, ackBurst: LINK.ackBurst, hqcPublicKey: HQC1.publicKey, hqcCiphertext: HQC1.ciphertext,
    },
    buckets,
    badSizes,
    keys,
    sessions,
    ...refusals(sessions[0]),
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_link.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrLinkVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
