// The peer link: how two nodes talk so that no one who records the traffic can read it, now or
// with a quantum computer later (roadmap R164; rulings C-851 and C-852; QR-DESIGN section 33).
//
// - Key exchange: X25519 and HQC-1 together, with fresh keys for every connection. A node has
//   no long-term key: the link hides traffic from a listener, it does not prove who the peer
//   is. Whatever a peer sends is judged by the chain rules alone.
// - Keys: HKDF-SHA-384 over both shared secrets, salted with a hash of the whole handshake.
//   One key for each direction.
// - Frames: ChaCha20-Poly1305. A frame's length is sealed on its own, so the size of a frame
//   is known, and checked against the bound, before any of it is read. Counters never repeat;
//   keys are renewed after a set number of frames or bytes.
//
// LinkEnd is one end of a link as a machine that is fed bytes and gives bytes: it touches no
// socket. linkOver() runs one over a socket.
import { createHash, hkdfSync, createCipheriv, createDecipheriv, generateKeyPairSync, createPublicKey, diffieHellman, timingSafeEqual } from 'node:crypto';

import { HQC1, hqcKeygen, hqcEncaps, hqcDecaps } from './hqc.js';

const MAGIC = Buffer.from('QUILL-LINK', 'ascii');
const VERSION = 1;
const BOOK_BYTES = 48;
const X_BYTES = 32;
const TAG = 16;
const LEN = 4;
const SESSION = 48;
const HEAD = MAGIC.length + 2 + BOOK_BYTES;

// The smallest padded frame.
const MIN_BUCKET = 1024;
// The word that bytes came: its count is 8 bytes, and the sealed length before it has
// this bit set (no frame is as long as that).
const ACK = 8;
const ACK_MARK = 0x80000000;
// The padded size of a frame of n bytes. Every frame is sealed with zeros after it up to
// this size, so what crosses the wire has one of a few sizes and a frame's own size is not
// seen: 1,024 bytes for anything up to that, and above it four sizes to each doubling (a
// frame of more than 2^(k-1) and at most 2^k bytes goes up to the next multiple of 2^(k-3)).
// At most a quarter is added.
export function linkBucket(n) {
  if (!Number.isSafeInteger(n) || n < 0 || n > 2 ** 31) throw new Error('qr_link_frame_size');
  if (n <= MIN_BUCKET) return MIN_BUCKET;
  const step = 2 ** (32 - Math.clz32(n - 1) - 3);
  return Math.ceil(n / step) * step;
}
// How many bytes a frame of `n` bytes is on the link, sealed.
export const linkSealedBytes = (n) => LEN + 2 * TAG + linkBucket(n);

export const LINK = Object.freeze({
  magic: MAGIC,
  version: VERSION,
  x25519At: HEAD,
  // The largest frame (QR-DESIGN section 8: the peer frame is 16 MiB).
  maxFrame: 16 * 1024 * 1024,
  minBucket: MIN_BUCKET,
  // A sealed confirmation: the first thing each end sends under the new keys.
  confirmBytes: LEN + TAG + linkBucket(SESSION) + TAG,
  rekeyFrames: 2 ** 32,
  rekeyBytes: 2 ** 30,
  // The whole handshake is done in this time or the connection is dropped.
  handshakeMs: 10_000,
  // What waits to be sent is given to the socket in parts of this size, and while something
  // waits the socket takes a part within this time, or the reader says that bytes came to
  // it (below), or the link is ended: a peer that takes nothing at all. How slowly a peer
  // reads is not held against it.
  stallMs: 600_000,
  sliceBytes: 16 * 1024,
  // A reader says that bytes came to it, and how many it has had in all (C-883 item 2):
  // a word of its own kind, which is no frame and no message of its peer's (owner ruling, C-873: "add a small acknowledgement per slice or chunk so progress is
  // seen, and hang up only on a reader that takes nothing at all"). A sender sees its
  // socket take a part only in steps (the reader's system says there is room again when a
  // sixteenth or so of its buffer is free, up to 2 MiB), so a reader of a few KiB a second
  // looked for many minutes like one that reads nothing. It says so when bytes come
  // (whole frames, or parts of one), and no more often than this: twenty times within the
  // sender's wait. And it is believed no
  // more often than `ackPerSec` (and `ackBurst` at once): more is no honest reader, and
  // the link is ended (`ack_flood`). A word that says no more than the one before, or
  // more than the sender gave its socket, ends it too (`ack_false`).
  ackMs: 30_000,
  ackPerSec: 20,
  ackBurst: 100,
});
// The initiator's hello: magic, version, book, X25519 key, HQC-1 public key.
export const LINK_HELLO_BYTES = HEAD + X_BYTES + HQC1.publicKey;
// The responder's reply: magic, version, book, X25519 key, HQC-1 ciphertext.
export const LINK_REPLY_BYTES = HEAD + X_BYTES + HQC1.ciphertext;

const X25519_SPKI = Buffer.from('302a300506032b656e032100', 'hex');
const rawPublic = (key) => key.export({ type: 'spki', format: 'der' }).subarray(-X_BYTES);

// The X25519 shared secret with a peer's raw key. A key that gives no secret, or the all-zero
// one (a point of small order), is refused.
function x25519Shared(privateKey, peerRaw) {
  let secret;
  try {
    secret = diffieHellman({ privateKey, publicKey: createPublicKey({ key: Buffer.concat([X25519_SPKI, peerRaw]), format: 'der', type: 'spki' }) });
  } catch {
    throw new Error('qr_link_key');
  }
  if (secret.length !== X_BYTES || secret.every((b) => b === 0)) throw new Error('qr_link_key');
  return secret;
}

// The keys of a link from its two shared secrets and the hash of its handshake.
export function linkKeys({ x25519, hqc, transcript }) {
  const ok = (b, n) => Buffer.isBuffer(b) && b.length === n;
  if (!ok(x25519, X_BYTES) || !ok(hqc, HQC1.sharedSecret) || !ok(transcript, 48)) throw new Error('qr_link_keys');
  const both = Buffer.concat([x25519, hqc]);
  const okm = Buffer.from(hkdfSync('sha384', both, transcript, Buffer.from('QUILL link v1 keys', 'ascii'), 32 + 32 + SESSION));
  // Each key is its own bytes, so that it can be wiped when it is renewed; what they were
  // made from, and cut from, is wiped here.
  const keys = { toResponder: Buffer.from(okm.subarray(0, 32)), toInitiator: Buffer.from(okm.subarray(32, 64)), sessionId: Buffer.from(okm.subarray(64)) };
  both.fill(0);
  okm.fill(0);
  return keys;
}

// One direction of a link: a key and a counter that is used once.
class Lane {
  constructor(key, sessionId, { rekeyFrames, rekeyBytes }) {
    this.key = key;
    this.sessionId = sessionId;
    this.counter = 0n;
    this.rekeyFrames = rekeyFrames;
    this.rekeyBytes = rekeyBytes;
    this.frames = 0;
    this.bytes = 0;
    this.rekeys = 0;
    this.counting = false;
  }

  nonce() {
    const n = Buffer.alloc(12);
    n.writeBigUInt64BE(this.counter, 4);
    this.counter += 1n;
    return n;
  }

  seal(plain) {
    const c = createCipheriv('chacha20-poly1305', this.key, this.nonce(), { authTagLength: TAG });
    return Buffer.concat([c.update(plain), c.final(), c.getAuthTag()]);
  }

  open(sealed) {
    const d = createDecipheriv('chacha20-poly1305', this.key, this.nonce(), { authTagLength: TAG });
    d.setAuthTag(sealed.subarray(sealed.length - TAG));
    try {
      return Buffer.concat([d.update(sealed.subarray(0, sealed.length - TAG)), d.final()]);
    } catch {
      throw new Error('qr_link_auth');
    }
  }

  // A whole frame has passed in this direction: renew the key when its time has come. Both
  // ends count the same frames, so both renew at the same place.
  passed(bytes) {
    if (!this.counting) return;
    this.frames += 1;
    this.bytes += bytes;
    if (this.frames < this.rekeyFrames && this.bytes < this.rekeyBytes) return;
    const old = this.key;
    this.key = Buffer.from(hkdfSync('sha384', old, this.sessionId, Buffer.from('QUILL link v1 rekey', 'ascii'), 32));
    // The key that is done with is wiped: what it sealed stays sealed if this end is read later.
    old.fill(0);
    this.counter = 0n;
    this.frames = 0;
    this.bytes = 0;
    this.rekeys += 1;
  }
}

export class LinkEnd {
  #role;
  #book;
  #state;
  #buf = [];
  #held = 0;
  #x = null;
  #hqc = null;
  #hello = null;
  #out = null;
  #in = null;
  #session = null;
  #want = null;
  #ack = false;
  #opts;

  constructor({ role, book, maxFrame = LINK.maxFrame, rekeyFrames = LINK.rekeyFrames, rekeyBytes = LINK.rekeyBytes } = {}) {
    const count = (n, max) => Number.isSafeInteger(n) && n >= 1 && n <= max;
    if (role !== 'initiator' && role !== 'responder') throw new Error('qr_link');
    if (!Buffer.isBuffer(book) || book.length !== BOOK_BYTES) throw new Error('qr_link');
    if (!count(maxFrame, LINK.maxFrame) || !count(rekeyFrames, LINK.rekeyFrames) || !count(rekeyBytes, LINK.rekeyBytes)) throw new Error('qr_link');
    this.#role = role;
    this.#book = Buffer.from(book);
    this.maxFrame = maxFrame;
    this.#opts = { rekeyFrames, rekeyBytes };
    this.#state = role === 'initiator' ? 'new' : 'hello';
  }

  get open() {
    return this.#state === 'open';
  }

  get sessionId() {
    return this.#session ? Buffer.from(this.#session) : null;
  }

  // Unread bytes held.
  get pending() {
    return this.#held;
  }

  get rekeys() {
    return { out: this.#out?.rekeys ?? 0, in: this.#in?.rekeys ?? 0 };
  }

  #head() {
    const version = Buffer.alloc(2);
    version.writeUInt16BE(VERSION);
    return Buffer.concat([MAGIC, version, this.#book]);
  }

  // Refuse a hello or reply of another protocol, version or book, before any key work.
  #checkHead(bytes) {
    if (!bytes.subarray(0, MAGIC.length).equals(MAGIC)) throw new Error('qr_link_magic');
    if (bytes.readUInt16BE(MAGIC.length) !== VERSION) throw new Error('qr_link_version');
    if (!timingSafeEqual(bytes.subarray(MAGIC.length + 2, HEAD), this.#book)) throw new Error('qr_link_book');
  }

  // The initiator's first bytes.
  start() {
    if (this.#state !== 'new') throw new Error('qr_link_state');
    this.#x = generateKeyPairSync('x25519');
    this.#hqc = hqcKeygen();
    this.#hello = Buffer.concat([this.#head(), rawPublic(this.#x.publicKey), this.#hqc.publicKey]);
    this.#state = 'reply';
    return Buffer.from(this.#hello);
  }

  #keys(x25519, hqc, hello, reply) {
    const transcript = createHash('sha384').update('QUILL link v1 transcript', 'ascii').update(hello).update(reply).digest();
    const keys = linkKeys({ x25519, hqc, transcript });
    x25519.fill(0);
    hqc.fill(0);
    const mine = this.#role === 'initiator' ? keys.toResponder : keys.toInitiator;
    const theirs = this.#role === 'initiator' ? keys.toInitiator : keys.toResponder;
    this.#session = keys.sessionId;
    this.#out = new Lane(mine, keys.sessionId, this.#opts);
    this.#in = new Lane(theirs, keys.sessionId, this.#opts);
  }

  // The frame's length sealed, then the frame sealed with zeros after it up to its bucket.
  #sealFrame(payload, mark = 0) {
    const len = Buffer.alloc(LEN);
    len.writeUInt32BE((payload.length | mark) >>> 0);
    const padded = Buffer.alloc(linkBucket(payload.length));
    payload.copy(padded);
    const sealed = Buffer.concat([this.#out.seal(len), this.#out.seal(padded)]);
    this.#out.passed(padded.length);
    return sealed;
  }

  // A frame as the bytes to send.
  seal(payload) {
    if (this.#state !== 'open') throw new Error('qr_link_state');
    if (!Buffer.isBuffer(payload)) throw new Error('qr_link_frame');
    if (payload.length > this.maxFrame) throw new Error('qr_link_frame_size');
    return this.#sealFrame(payload);
  }

  // The word that bytes came to this end (C-873), with how many it has had from its
  // socket in all (C-883 item 2). It is no frame: the other end is given it apart.
  sealAck(count) {
    if (this.#state !== 'open') throw new Error('qr_link_state');
    if (!Number.isSafeInteger(count) || count < 0) throw new Error('qr_link_frame');
    const n = Buffer.alloc(ACK);
    n.writeBigUInt64BE(BigInt(count));
    return this.#sealFrame(n, ACK_MARK);
  }

  #take(n) {
    if (this.#held < n) return null;
    const all = this.#buf.length === 1 ? this.#buf[0] : Buffer.concat(this.#buf);
    const out = all.subarray(0, n);
    const rest = all.subarray(n);
    this.#buf = rest.length ? [rest] : [];
    this.#held = rest.length;
    return out;
  }

  // The next frame of the peer, or null when not all of it is here yet. The peer's word
  // that bytes came to it is given as { ack: count }.
  #frame() {
    if (this.#want === null) {
      const sealed = this.#take(LEN + TAG);
      if (!sealed) return null;
      const n = this.#in.open(sealed).readUInt32BE(0);
      this.#ack = n === (ACK | ACK_MARK) >>> 0;
      if (!this.#ack && n > this.maxFrame) throw new Error('qr_link_frame_size');
      this.#want = this.#ack ? ACK : n;
    }
    // The frame comes padded to its bucket; what follows it there is not looked at.
    const sealed = this.#take(linkBucket(this.#want) + TAG);
    if (!sealed) return null;
    const padded = this.#in.open(sealed);
    const payload = padded.subarray(0, this.#want);
    this.#want = null;
    this.#in.passed(padded.length);
    if (!this.#ack) return payload;
    // (A count past what an end can count to is more than any socket was given.)
    return { ack: Number(payload.readBigUInt64BE(0)) };
  }

  #confirmed() {
    const said = this.#frame();
    if (said === null) return false;
    if (said.length !== SESSION || !timingSafeEqual(said, this.#session)) throw new Error('qr_link_confirm');
    return true;
  }

  // Bytes from the peer. Gives what to send back, the frames that are now whole, and
  // the counts of the peer's words that bytes came to it:
  // { send: [bytes], frames: [bytes], acks: [count] }. Any fault throws and ends this end for good.
  // Frames that came whole before the fault, in the same bytes, are not lost with it:
  // they are given, with the fault as `fault` (the end is closed, and the next call
  // throws). What an end makes of a peer's bytes then does not depend on how they were
  // cut on the way.
  feed(bytes) {
    if (this.#state === 'closed') throw new Error('qr_link_closed');
    try {
      if (!Buffer.isBuffer(bytes)) throw new Error('qr_link_bytes');
      if (this.#state === 'new') throw new Error('qr_link_state');
      this.#buf.push(bytes);
      this.#held += bytes.length;
      const send = [];
      const frames = [];
      const acks = [];
      if (this.#state === 'hello') {
        // Nothing follows a hello until it is answered.
        if (this.#held > LINK_HELLO_BYTES) throw new Error('qr_link_hello');
        const hello = this.#take(LINK_HELLO_BYTES);
        if (!hello) return { send, frames, acks };
        this.#checkHead(hello);
        const x = generateKeyPairSync('x25519');
        const shared = x25519Shared(x.privateKey, hello.subarray(HEAD, HEAD + X_BYTES));
        const sent = hqcEncaps(Buffer.from(hello.subarray(HEAD + X_BYTES)));
        const reply = Buffer.concat([this.#head(), rawPublic(x.publicKey), sent.ciphertext]);
        this.#keys(shared, sent.secret, hello, reply);
        send.push(reply, this.#sealFrame(this.#session));
        this.#state = 'confirm';
      }
      if (this.#state === 'reply') {
        if (this.#held > LINK_REPLY_BYTES + LINK.confirmBytes) throw new Error('qr_link_hello');
        if (this.#in === null) {
          const reply = this.#take(LINK_REPLY_BYTES);
          if (!reply) return { send, frames, acks };
          this.#checkHead(reply);
          const shared = x25519Shared(this.#x.privateKey, reply.subarray(HEAD, HEAD + X_BYTES));
          const secret = hqcDecaps(this.#hqc.secretKey, Buffer.from(reply.subarray(HEAD + X_BYTES)));
          this.#hqc.secretKey.fill(0);
          this.#keys(shared, secret, this.#hello, reply);
          this.#x = null;
          this.#hqc = null;
          this.#hello = null;
        }
        if (!this.#confirmed()) return { send, frames, acks };
        send.push(this.#sealFrame(this.#session));
        this.#opened();
      } else if (this.#state === 'confirm') {
        if (this.#held > LINK.confirmBytes + LEN + TAG + linkBucket(this.maxFrame) + TAG) throw new Error('qr_link_hello');
        if (!this.#confirmed()) return { send, frames, acks };
        this.#opened();
      }
      if (this.#state === 'open') {
        try {
          for (let f = this.#frame(); f !== null; f = this.#frame()) {
            if (Buffer.isBuffer(f)) frames.push(f);
            else acks.push(f.ack);
          }
        } catch (e) {
          if (frames.length === 0) throw e;
          this.close();
          return { send, frames, acks, fault: e };
        }
      }
      return { send, frames, acks };
    } catch (e) {
      this.close();
      throw e;
    }
  }

  // The confirmations are not counted towards renewing the keys: the count starts here.
  #opened() {
    this.#state = 'open';
    this.#out.counting = true;
    this.#in.counting = true;
  }

  // End this end: it reads and seals nothing more, and its keys are wiped.
  close() {
    this.#state = 'closed';
    for (const lane of [this.#out, this.#in]) lane?.key.fill(0);
    this.#hqc?.secretKey.fill(0);
    this.#buf = [];
    this.#held = 0;
    this.#x = null;
    this.#hqc = null;
  }
}

// One end of a link on a socket. The handshake has `handshakeMs` in all, however the bytes
// come. Whatever ends the link (a fault in what the peer sent, the time running out, the peer
// going, too much waiting to be sent, or close() here) destroys the socket and is told once:
// onClose(reason). Frames are given to onFrame in order, after onOpen. onPart() says that
// bytes came which are part of a frame not yet whole (a peer that sends a long frame slowly
// is seen to be sending before the frame is there).
//   send(frame)  true when the frame was handed to the socket; false when the link is not open
//                or was just dropped because the peer does not read (`send_queue_full`).
//   stream(frames, onEnd)  a long answer: `frames` is an iterator, and a frame is taken from
//                it only while less than `sendAhead` bytes wait in the socket, so a frame is
//                made as the peer reads and a slow peer holds up its own answer and nothing
//                else. One at a time: false while another runs or the link is not open.
//                An iterator may give null when it has nothing to send just now: the
//                answer waits, and goes on at resume().
//                onEnd() when the last frame was handed over. An iterator that throws ends
//                the link (`send_fault`).
// `room`: where the link's owner counts the bytes that wait to be sent, all of them, as they
//                are sealed: take(bytes) when they begin to wait (false: there is no room, and
//                the link ends, `send_queue_full`), give(bytes) when the socket has taken
//                them. What still waits when the link ends is not given back: the owner
//                lets go of all it counted for the link then (onClose).
// Whatever waits to be sent (frames, and the frames of a long answer) is given to the socket
// `sliceBytes` at a time, each part when the socket has taken the one before. While something
// waits, the socket takes a part within `stallMs` or the link is ended (`send_stall`): the
// peer reads nothing at all. A peer that reads, however slowly, is not hung up on for it.
export function linkOver(socket, { role, book, maxFrame = LINK.maxFrame, rekeyFrames, rekeyBytes, handshakeMs = LINK.handshakeMs, maxQueued = 2 * LINK.maxFrame + 4096, sendAhead = 1024 * 1024, stallMs = LINK.stallMs, sliceBytes = LINK.sliceBytes, ackMs = LINK.ackMs, room = null, onOpen = () => {}, onFrame = () => {}, onPart = () => {}, onHeld = () => {}, onAck = () => {}, onClose = () => {} } = {}) {
  if (!Number.isSafeInteger(handshakeMs) || handshakeMs < 1 || !Number.isSafeInteger(maxQueued) || maxQueued < 1 || !Number.isSafeInteger(sendAhead) || sendAhead < 1) throw new Error('qr_link');
  if (!Number.isSafeInteger(stallMs) || stallMs < 1 || !Number.isSafeInteger(sliceBytes) || sliceBytes < 1) throw new Error('qr_link');
  const end = new LinkEnd({ role, book, maxFrame, ...(rekeyFrames === undefined ? {} : { rekeyFrames }), ...(rekeyBytes === undefined ? {} : { rekeyBytes }) });
  let closed = false;
  let told = false;
  let stream = null;
  // What waits to be sent, in order, and how many bytes that is; whether the socket has a
  // part of it now; and when the socket last took a part (or, with nothing waiting before,
  // when the first of it came to wait).
  const queue = [];
  let queued = 0;
  let busy = false;
  let moved = 0;
  let stall = null;
  let late = null;
  // The bytes that came from the socket, and the bytes given to it, in all; and how many
  // of those the peer has said came to it.
  let got = 0;
  let given = 0;
  let peerGot = 0;
  const close = (reason) => {
    if (closed) return;
    closed = true;
    stream = null;
    queue.length = 0;
    clearTimeout(timer);
    clearTimeout(stall);
    clearTimeout(late);
    end.close();
    socket.destroy();
    onClose(String(reason));
  };
  const faultName = (e) => (/^qr_link_[a-z_]+$/.test(e?.message) ? e.message : 'qr_link_fault');
  // When a wait of the link runs out, the verdict waits one turn of the loop (setImmediate:
  // Node reads its sockets, its poll, between its timers and its check), so that a host too
  // loaded to run the timer at its time reads what came in time before it judges. Once, with
  // no time added (PROT round 7, the stall finding: before, a host that stood still past a
  // wait ended a link whose bytes waited on its socket).
  const timer = setTimeout(() => setImmediate(() => {
    if (!told) close('handshake_timeout');
  }), handshakeMs);
  // A frame goes to the peer when it is made. Left to itself the system holds a short
  // write back until the one before it is confirmed, which a peer with nothing to send
  // puts off: a message behind a word that bytes came (below) waited 40 ms for it.
  socket.setNoDelay(true);
  socket.on('data', (bytes) => {
    if (closed) return;
    got += bytes.length;
    let out;
    try {
      out = end.feed(bytes);
    } catch (e) {
      close(faultName(e));
      return;
    }
    for (const b of out.send) write(b);
    if ((end.open || out.fault) && !told) {
      told = true;
      clearTimeout(timer);
      onOpen();
    }
    // How many bytes of a frame that is not whole yet this end holds now: told before
    // the frames that are whole are given, so that the owner counts no byte twice.
    if (told) onHeld(end.pending);
    for (const count of out.acks) {
      if (closed) return;
      acked(count);
    }
    let came = false;
    for (const f of out.frames) {
      if (closed) return;
      came = true;
      onFrame(f);
    }
    // Bytes of a frame that is not whole yet have come: the peer is sending.
    if (!closed && told && end.pending > 0) {
      came = true;
      onPart();
    }
    if (out.fault) return close(faultName(out.fault));
    if (!closed && told && came) ack();
    return undefined;
  });
  socket.on('error', () => close('peer_closed'));
  socket.on('end', () => close('peer_closed'));
  socket.on('close', () => close('peer_closed'));
  // The time by which the socket must have taken the part it has: `stallMs` from when it
  // last took one. Each part it takes renews that, so only a peer that reads nothing runs
  // out of it. (Judged one turn later, as the handshake is: a part taken or a word of the
  // reader read then renews the wait, `watch` again, and this one is no longer the wait.)
  const watch = () => {
    clearTimeout(stall);
    stall = null;
    if (closed || queued === 0) return;
    const mine = setTimeout(() => setImmediate(() => {
      if (stall === mine) close('send_stall');
    }), Math.max(0, moved + stallMs - Date.now()));
    stall = mine;
  };
  // The peer says that bytes came to it, and how many in all: while something waits to be
  // sent, that is a part taken, as far as the wait goes. The owner is told (`onAck`): it
  // is word of the peer. It is believed only when it says more than it said before, and
  // no more than this end has given its socket (C-883 item 2): bytes that came are what
  // it tells of, so a peer that takes nothing has nothing to say, and one that says the
  // same again, or what cannot be, is no reader: the link is ended (`ack_false`).
  let acks = { n: LINK.ackBurst, at: Date.now() };
  const acked = (count) => {
    const now = Date.now();
    acks = { n: Math.min(LINK.ackBurst, acks.n + Math.max(0, now - acks.at) * LINK.ackPerSec / 1000) - 1, at: now };
    if (acks.n < 0) return close('ack_flood');
    if (count <= peerGot || count > given) return close('ack_false');
    peerGot = count;
    onAck();
    if (closed || queued === 0) return undefined;
    moved = now;
    return watch();
  };
  // Say that bytes came, when that was not said for `ackMs`. (Bytes that come later say
  // it later: to a reader, however slow, they come all the while.) With no room for it
  // where the owner counts what waits, it is not said now. (To a peer that sends and
  // takes nothing these words are what waits, and the link ends as any does whose peer
  // takes nothing.)
  // What came within `ackMs` of the last such word is said when that time ends, if
  // nothing has come and said it by then (C-894 item 5: it was never said, so the last
  // bytes a reader took stayed on their way for good, as far as its peer could tell, and
  // a reader that had taken all it was sent looked like one that took nothing).
  // Only bytes that were not said yet are said: the word that waited has nothing to say
  // when later bytes were said in their own time, and the ones before with them (a count
  // said twice is no honest reader's to its peer, `ack_false`).
  let said = -Infinity;
  let saidGot = 0;
  const ack = () => {
    if (got === saidGot) return;
    const now = Date.now();
    if (now - said < ackMs) {
      // (A link that is closed has no such timer: `close` clears it.)
      late ??= setTimeout(() => {
        late = null;
        ack();
      }, said + ackMs - now);
      late.unref?.();
      return;
    }
    said = now;
    if (room && !room.take(linkSealedBytes(ACK))) return;
    saidGot = got;
    push(end.sealAck(got));
  };
  // Give the socket the next part of what waits. When it has taken it, the next follows, and
  // a long answer that waits for room goes on.
  const feed = () => {
    if (busy || closed || queue.length === 0) return;
    const part = queue[0].subarray(0, sliceBytes);
    if (part.length === queue[0].length) queue.shift();
    else queue[0] = queue[0].subarray(part.length);
    busy = true;
    given += part.length;
    socket.write(part, () => {
      busy = false;
      if (closed) return;
      queued -= part.length;
      if (room) room.give(part.length);
      moved = Date.now();
      feed();
      pump();
      watch();
    });
  };
  // Every byte of a link goes to the socket here, in its order.
  const write = (sealed) => {
    if (sealed.length === 0 || closed) return;
    // (With no room for it where the link's owner counts what waits, it cannot be sent, and
    // what is sealed after it could not be read without it: the link ends.)
    if (room && !room.take(sealed.length)) {
      close('send_queue_full');
      return;
    }
    push(sealed);
  };
  // (Its room is taken.)
  function push(sealed) {
    if (queued === 0) moved = Date.now();
    queue.push(sealed);
    queued += sealed.length;
    feed();
    watch();
  }
  if (role === 'initiator') write(end.start());
  function pump() {
    while (stream && !closed && queued < sendAhead) {
      const { frames, onEnd } = stream;
      let next;
      try {
        next = frames.next();
        // (null: the answer has nothing to send just now. It goes on at resume().)
        if (!next.done && next.value === null) return;
        if (!next.done) write(end.seal(next.value));
      } catch {
        close('send_fault');
        return;
      }
      // (Making a frame may itself have ended the link.)
      if (closed) return;
      if (next.done) {
        stream = null;
        onEnd();
      }
    }
  }
  return {
    stream(frames, onEnd = () => {}) {
      if (closed || !end.open || stream) return false;
      stream = { frames, onEnd };
      pump();
      watch();
      return true;
    },
    // A long answer that had nothing to send (its iterator gave null) goes on.
    resume() {
      pump();
      watch();
    },
    get streaming() {
      return stream !== null;
    },
    send(frame) {
      if (closed || !end.open) return false;
      const sealed = end.seal(frame);
      if (queued + sealed.length > maxQueued) {
        close('send_queue_full');
        return false;
      }
      write(sealed);
      return true;
    },
    close,
    get open() {
      return !closed && end.open;
    },
    get sessionId() {
      return end.sessionId;
    },
    // Bytes given to the socket that the peer has not said came: on their way, in the
    // systems' buffers, or come since it last said.
    get unread() {
      return given - peerGot;
    },
    get queued() {
      return queued;
    },
  };
}
