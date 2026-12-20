// The Sentinel node's wallet service: how a wallet reads the chain from a node (R158, R161).
//
// A wallet dials the node's wallet port over the link nodes use with each other
// (crypto/qr/link.js: X25519 and HQC-1, the book checked in the handshake). It asks in fixed-size
// ranges that start at a multiple of WALLET_RANGE from height 1: headers, and scan-only bodies
// (QNode.serveScan: cores and delivery ciphertexts, proofs dropped and their root kept, and the
// block's DINS credits, the same list to every wallet, which the claim root binds). The node
// learns which ranges a wallet read, never which block or note in them matters to it; the wallet
// checks every body against its header itself (crypto/qr/scan.js).
//
// Requests and answers are wire records (crypto/qr/wire.js) with a kind `t`:
//   hello { v }               -> status { height, range, start } (start: the chain's genesis time;
//                                every regtest chain has the same genesis id, PL-11 B)
//   getHeaders { from }       -> headers { from, headers } (up to WALLET_RANGE, fewer at the tip)
//   getScan { from }          -> scan { height, served } for each block of the range, in order
//                                (scan { height, reason } for one it cannot serve, the reason
//                                as bytes), then scanEnd { from, count }
//   getWaiting {}             -> waiting { tip, items } for each page, then waitingEnd { tip,
//                                count, gone }: what the open mempool holds that this link was
//                                not sent yet, and what it was sent that is gone (C-1275, below)
// A request is answered in full before the next; two may wait. A connection that sends bytes
// that are not a request, an unknown or malformed request, an unaligned range, or a third waiting
// request is hung up on. Nothing is held against it: it can dial again at once. A scan range is
// sent as the wallet reads it (the link's flow control), so a slow honest reader is never cut
// off for being slow. Past `maxConnections`, or past WALLET_PER_ADDRESS from one remote address, a
// new connection is closed at once; a link that completes no request for WALLET_IDLE_MS is closed.
import net from 'node:net';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { blockTxs, blockBody, MAX_NEXT_ITEMS } from '../../crypto/qr/block.js';
import { MAX_FRESH_BLOCK_BYTES } from '../../crypto/qr/params.js';

export const WALLET_MSG = Object.freeze({ hello: 1, status: 2, getHeaders: 3, headers: 4, getScan: 5, scan: 6, scanEnd: 7, submit: 8, submitted: 9, getWaiting: 10, waiting: 11, waitingEnd: 12 });
// What waits for a block (Owner order C-1275): getWaiting asks what the node's open mempool
// holds, and a wallet finds a payment to itself there before any block holds it, by trial
// decryption on its own side, as it reads a block. The request names nothing (no key, no tag, no
// address, no height), and the answer is the same to every wallet that asks at the same moment:
// the transactions best rate first (QMempool.byRate, the order a block takes them in), each in
// the wire form a block body carries it in with its proof dropped ({ kind, core, cts }: what a
// scan-only body serves, no more), within what one fresh block can hold: MAX_FRESH_BLOCK_BYTES
// of transactions by their block bytes (one that does not fit is passed over, as a block's
// builder passes it over) and MAX_NEXT_ITEMS of them. A transaction still on this node's stem
// (crypto/qr/peer.js) is not in the mempool and is in no answer. The answer goes in pages
// (waiting { tip, items }, each within `pageBytes`, well inside a frame of the link), sent as
// the wallet reads them, then waitingEnd { tip, count }; `tip` is the node's height when it
// was asked. Nothing is drawn from the node's own wallet or from who asks.
// On one link each transaction is sent once (PROT P2-1): the connection keeps the digests it was
// sent, in the order sent, and no more of them than an answer lists (what is still listed, and
// nothing else). An answer lists only what is listed now and the link was not sent yet, and its
// end names, in `gone` (the digests, in the order they were sent), what the link was sent that
// is listed no more (mined, dropped, or passed over now). A link on which nothing changed is sent
// the end alone: { tip, count: 0, gone: [] }, one short frame. The request still names nothing,
// and what a link is sent is drawn from the mempool and that link's own asks alone: two links of
// the same asks at the same moments are sent the same bytes, and a fresh link is sent all of it.
export const WALLET_WAITING = Object.freeze({ items: MAX_NEXT_ITEMS, bytes: MAX_FRESH_BLOCK_BYTES, pageBytes: 4 * 1024 * 1024 });
// The bytes an item adds to a page past its core and ciphertexts (keys, lengths, tags).
const ITEM_WIRE_MORE = 64;
const NO_PROOF = Buffer.alloc(0);
// Handing in a transaction: submit { item } -> submitted { ok } or { ok: false, reason }. The
// item is a transaction's wire form (crypto/qr/block.js blockBody: kind, core, cts, proof), the
// same one nodes pass to each other. The node checks it as it checks a send of its own wallet
// and starts it on its stem (crypto/qr/peer.js submitTx), so the node a wallet hands its send to
// is not shown to the network as the place it came from. A send the node already has is
// answered ok like a new one: the answer tells nothing of what the node holds. A refused send
// is answered with its reason and the connection goes on; a frame that is not one item, or is
// longer than a send may be, is hung up on like any other junk.
// The largest submit frame: more than any one transaction a block can hold.
export const WALLET_SUBMIT_MAX = 2 * 1024 * 1024;
// What handing in costs the node is a proof check, and only that is counted. A send that is not
// a transaction, or that breaks a rule its public half shows (every rule of the next block but
// the proof), is refused with that reason before anything is counted: junk costs its sender's
// bytes and nobody's turn. A send that is left to check is paid for from one of two counts:
// - the connection's own share. It is empty when the connection opens and fills with time, one
//   send every `allEveryMs` for each connection then open (so all the shares together fill by
//   one send every `allEveryMs`, however many connections there are), `burst` at the most. No
//   other connection can take from it: a wallet that keeps its connection is never starved.
// - when that is empty, the count all connections share (`allBurst`, then one every
//   `allEveryMs`), of which one connection takes `burst` and then one every `everyMs`. It lets
//   a wallet that has just connected send at once; connections that come and go can empty it,
//   and then a wallet waits for its own share and no longer.
// With neither, the wallet is told to wait (reason wallet_submit_rate) and no proof is read.
// Nothing is held against a connection, and none is refused for what another did.
export const WALLET_SUBMIT = Object.freeze({ burst: 4, everyMs: 10_000, allBurst: 64, allEveryMs: 500 });
const ITEM_CTS_MAX = 64;
const REASON_MAX = 96;
export const WALLET_RANGE = 16;
// The most wallet links a node serves at once (PROT P2-1, round 2): a wallet at the tip keeps two
// to the node it follows (its follow and its waiting link), so this is 64 such wallets. What one
// link can hold, by the bounds of this file and the link's: an answer is made a frame at a time
// only while less than `sendAhead` (1 MiB) waits to be sent, so what waits is at most that and
// one frame (a page of WALLET_WAITING.pageBytes, 4 MiB, or a block's scan-only body, within the
// link's LINK.maxFrame, 16 MiB); one frame of the wallet not yet whole (within LINK.maxFrame; a
// request is at most WALLET_SUBMIT_MAX, 2 MiB, and anything longer is hung up on once whole); and
// the digests it was sent of what waits (at most MAX_NEXT_ITEMS of 96 hex characters, about
// 1.5 MiB). An honest link holds about 1 MiB and a frame, at most about 1 + 16 + 16 + 1.5 =
// 34.5 MiB at the worst; 128 links at the worst about 4.3 GiB, as 64 were about 2.2 GiB. No bound
// of one link is changed by the count.
export const WALLET_MAX_CONNECTIONS = 128;
// A link that has completed no request for this long, with none in hand, is closed by the node
// (PROT P2-2, round 2). A wallet asks on each of its links every round (10 s at the tip: hello on
// its follow, getWaiting on its waiting link), so 120 s is twelve rounds; a wallet that was
// stopped longer (put to sleep by its system) dials again, as after any dropped link. A link that
// never completes its handshake is closed sooner, by the link itself (LINK.handshakeMs, 10 s).
export const WALLET_IDLE_MS = 120_000;
// The most links one remote address holds at once (an IPv4 address; an IPv6 address's /64, which
// one host is given): one host cannot take every place. Loopback (a pool or a desktop wallet beside
// its own node) is not counted by address.
export const WALLET_PER_ADDRESS = 16;
const WAITING_MAX = 2;
// The largest request: a few small fields. Anything longer is not a request.
const REQUEST_MAX = 256;
const W = WALLET_MSG;

// What a remote address counts as for WALLET_PER_ADDRESS: the IPv4 address, or the first 64 bits
// of an IPv6 one; null for loopback, which is not counted.
export function walletAddressKey(address) {
  let a = String(address ?? '').toLowerCase().split('%')[0];
  if (a.startsWith('::ffff:') && net.isIPv4(a.slice(7))) a = a.slice(7);
  if (net.isIPv4(a)) return a.startsWith('127.') ? null : a;
  if (!net.isIPv6(a)) return a;
  if (a === '::1') return null;
  const [head, tail] = a.includes('::') ? a.split('::') : [a, null];
  const groups = (s) => (s ? s.split(':').flatMap((g) => (g.includes('.') ? ['0', '0'] : [g])) : []);
  const h = groups(head);
  const t = tail === null ? [] : groups(tail);
  const all = tail === null ? h : [...h, ...Array(Math.max(0, 8 - h.length - t.length)).fill('0'), ...t];
  return `${all.slice(0, 4).map((g) => parseInt(g, 16).toString(16)).join(':')}::/64`;
}

const aligned = (from) => Number.isSafeInteger(from) && from >= 1 && (from - 1) % WALLET_RANGE === 0;

// One wire item: a kind, a core, a short list of ciphertexts and a proof, and nothing else.
function itemShaped(v) {
  if (v === null || typeof v !== 'object' || Array.isArray(v) || Buffer.isBuffer(v)) return false;
  if (Object.keys(v).sort().join(',') !== 'core,cts,kind,proof') return false;
  return Number.isInteger(v.kind) && v.kind >= 0 && v.kind <= 255 && Buffer.isBuffer(v.core) && Buffer.isBuffer(v.proof)
    && Array.isArray(v.cts) && v.cts.length <= ITEM_CTS_MAX && v.cts.every((c) => Buffer.isBuffer(c));
}

// A count of things allowed in a stretch of time: `start` at first, then one more every
// `everyMs()` (asked each time it fills, so it may change), `burst` at the most.
function allowance(burst, everyMs, now, start = burst) {
  let left = start;
  let at = now();
  const fill = () => {
    const t = now();
    if (t > at) left = Math.min(burst, left + (t - at) / everyMs());
    at = t;
  };
  return {
    fill,
    has: () => {
      fill();
      return left >= 1;
    },
    take: () => {
      left -= 1;
    },
  };
}

// A request as the wallet must send it, or null.
export function walletRequest(frame) {
  if (frame.length > WALLET_SUBMIT_MAX) return null;
  const long = frame.length > REQUEST_MAX;
  let msg;
  try {
    msg = wireDecode(frame, { maxValues: long ? ITEM_CTS_MAX + 16 : 8 });
  } catch {
    return null;
  }
  if (msg === null || typeof msg !== 'object' || Array.isArray(msg) || Buffer.isBuffer(msg)) return null;
  const keys = Object.keys(msg).sort().join(',');
  if (msg.t === W.submit && keys === 'item,t' && itemShaped(msg.item)) return msg;
  // Only a submit is long.
  if (long) return null;
  if (msg.t === W.hello && keys === 't,v' && msg.v === 1) return msg;
  if (msg.t === W.getWaiting && keys === 't') return msg;
  if ((msg.t === W.getHeaders || msg.t === W.getScan) && keys === 'from,t' && aligned(msg.from)) return msg;
  return null;
}

function* scanFrames(node, from, last) {
  for (let at = from; at <= last; at++) {
    const served = node.serveScan(at);
    yield wireEncode(served.ok
      ? { t: W.scan, height: at, served: { coinbase: served.coinbase, template: served.template, body: served.body, credits: served.credits } }
      // The wire has no text: a reason goes as its bytes.
      : { t: W.scan, height: at, reason: Buffer.from(served.reason, 'latin1') });
  }
  yield wireEncode({ t: W.scanEnd, from, count: Math.max(0, last - from + 1) });
}

// What the open mempool holds as getWaiting lists it (WALLET_WAITING), chosen when asked: best
// rate first, within a fresh block's bytes and items.
function waitingEntries(node, limits) {
  const out = [];
  let bytes = 0;
  for (const e of node.mempool.byRate()) {
    if (out.length >= limits.items) break;
    if (bytes + e.bytes > limits.bytes) continue;
    out.push(e);
    bytes += e.bytes;
  }
  return out;
}

// The pages of a getWaiting answer, each made as the wallet reads it, then the end. `sent`: the
// digests (hex) the link was sent before, in the order sent; brought up to date as the answer is
// made (an entry is in it once its page is made).
function* waitingFrames(node, limits, sent) {
  const tip = node.height;
  const entries = waitingEntries(node, limits);
  const listed = new Set(entries.map((e) => e.id));
  const gone = [...sent].filter((id) => !listed.has(id));
  for (const id of gone) sent.delete(id);
  let page = [];
  let size = 0;
  let count = 0;
  for (const e of entries) {
    if (sent.has(e.id)) continue;
    let item;
    try {
      const { kind, core, cts } = blockBody([e.tx], () => NO_PROOF).items[0];
      item = { kind, core, cts };
    } catch {
      continue;
    }
    const n = item.core.length + item.cts.reduce((s, c) => s + c.length, 0) + ITEM_WIRE_MORE;
    if (page.length > 0 && size + n > limits.pageBytes) {
      yield wireEncode({ t: W.waiting, tip, items: page });
      page = [];
      size = 0;
    }
    page.push(item);
    sent.add(e.id);
    size += n;
    count += 1;
  }
  if (page.length > 0) yield wireEncode({ t: W.waiting, tip, items: page });
  yield wireEncode({ t: W.waitingEnd, tip, count, gone: gone.map((id) => Buffer.from(id, 'hex')) });
}

// The frames that answer a request (as walletRequest gives it), in order: one for hello and
// getHeaders, one for each block of a scan range and then its end, the pages of what waits and
// then its end. Made as they are read. waiting: the bounds of a getWaiting answer; sent: what
// the link asking was sent of what waits (a fresh link's when not given).
export function* walletAnswer(node, msg, waiting = WALLET_WAITING, sent = new Set()) {
  if (msg.t === W.getWaiting) {
    yield* waitingFrames(node, waiting, sent);
    return;
  }
  const height = node.height;
  if (msg.t === W.hello) {
    yield wireEncode({ t: W.status, height, range: WALLET_RANGE, start: BigInt(node.network.genesis.timeMs) });
    return;
  }
  const last = Math.min(height, msg.from + WALLET_RANGE - 1);
  if (msg.t === W.getHeaders) {
    yield wireEncode({ t: W.headers, from: msg.from, headers: msg.from <= last ? node.headers(msg.from, last) : [] });
    return;
  }
  yield* scanFrames(node, msg.from, last);
}

// sendAhead: how far a scan range may run ahead of what the wallet has read (the link's default
// unless given; a test makes it small so that a range waits on the reader).
// peers: the node's peer layer (crypto/qr/peer.js QPeers), which takes the sends wallets hand in;
// without it the service reads the chain to wallets and takes none. now(): the time in ms.
// idleMs: WALLET_IDLE_MS unless given (a test makes it short); perAddress: WALLET_PER_ADDRESS;
// remoteOf(socket): the remote address of a connection (a test names its own).
export function walletService({ node, book, peers = null, host = '127.0.0.1', port, maxConnections = WALLET_MAX_CONNECTIONS, idleMs = WALLET_IDLE_MS, perAddress = WALLET_PER_ADDRESS, remoteOf = (socket) => socket.remoteAddress, sendAhead, now = Date.now, log = () => {} }) {
  if (!node || !Buffer.isBuffer(book) || (peers !== null && typeof peers?.submitTx !== 'function') || typeof now !== 'function') throw new Error('sentinel_wallet_service');
  if (!Number.isSafeInteger(idleMs) || idleMs < 1 || !Number.isSafeInteger(perAddress) || perAddress < 1 || typeof remoteOf !== 'function') throw new Error('sentinel_wallet_service');
  const open = new Set();
  // The links open from each remote address (walletAddressKey), loopback not counted.
  const byAddress = new Map();
  let server = null;
  const allMay = allowance(WALLET_SUBMIT.allBurst, () => WALLET_SUBMIT.allEveryMs, now);
  // A connection's own share fills by one send in the time every open connection gets one. It
  // is brought up to date before the number of connections changes.
  const shareEveryMs = () => WALLET_SUBMIT.allEveryMs * Math.max(1, open.size);
  const settle = () => {
    for (const c of open) c.own.fill();
  };

  // What the node says of a send handed in on `conn`.
  function handIn(conn, item) {
    const fail = (reason) => ({ ok: false, reason: String(reason).startsWith('malformed') ? 'malformed' : String(reason) });
    if (peers === null) return fail('wallet_submit_off');
    if (node.halted) return fail('node_halted');
    // Before anything is counted: is it a transaction, and does it keep every rule of the next
    // block that needs no proof read (QLedger.checkBlock, held)? The reasons are the chain's
    // own, from its public state; nothing of what the node holds is in them.
    let tx;
    try {
      [tx] = blockTxs({ items: [item] }, node.proofFromWire);
      const rules = node.ledger.checkBlock([tx], null, 0, true);
      if (!rules.ok) return fail(rules.reason);
    } catch {
      return fail('malformed');
    }
    // The proof check is what costs: from the connection's own share, or from what all share.
    if (conn.own.has()) conn.own.take();
    else if (conn.may.has() && allMay.has()) {
      conn.may.take();
      allMay.take();
    } else return fail('wallet_submit_rate');
    let r;
    try {
      r = peers.submitTx(tx);
    } catch {
      return fail('malformed');
    }
    if (r.ok || r.reason === 'known') return { ok: true };
    return fail(r.reason);
  }
  const submitted = (r) => wireEncode(r.ok ? { t: W.submitted, ok: true } : { t: W.submitted, ok: false, reason: Buffer.from(r.reason.slice(0, REASON_MAX), 'latin1') });

  function serveOne(socket) {
    socket.on('error', () => {});
    let from;
    try {
      from = walletAddressKey(remoteOf(socket));
    } catch {
      from = '';
    }
    if (open.size >= maxConnections || (from !== null && (byAddress.get(from) ?? 0) >= perAddress)) {
      socket.destroy();
      return;
    }
    if (from !== null) byAddress.set(from, (byAddress.get(from) ?? 0) + 1);
    const conn = {
      socket, link: null, queue: [], busy: false, closed: false, idle: null,
      // What waits that this link was sent (waitingFrames): digests, at most an answer's items.
      sent: new Set(),
      may: allowance(WALLET_SUBMIT.burst, () => WALLET_SUBMIT.everyMs, now),
      own: allowance(WALLET_SUBMIT.burst, shareEveryMs, now, 0),
    };
    settle();
    open.add(conn);
    const hangUp = (reason = 'wallet_request') => (conn.link ? conn.link.close(reason) : socket.destroy());
    // The idle bound: from the open (the link's own handshake bound comes first) and from each
    // request completed; none runs while a request is in hand. It keeps nothing alive.
    const idleFrom = () => {
      clearTimeout(conn.idle);
      conn.idle = null;
      if (conn.closed || conn.busy) return;
      conn.idle = setTimeout(() => {
        conn.idle = null;
        if (!conn.closed && !conn.busy) hangUp('wallet_idle');
      }, idleMs);
      conn.idle.unref?.();
    };

    function answer(msg) {
      if (msg.t === W.submit) {
        conn.link.send(submitted(handIn(conn, msg.item)));
        return done();
      }
      if (msg.t !== W.getScan && msg.t !== W.getWaiting) {
        for (const frame of walletAnswer(node, msg)) conn.link.send(frame);
        return done();
      }
      // A scan range, or what waits: one frame for each block or page, made only when the link
      // has room for it.
      if (!conn.link.stream(walletAnswer(node, msg, WALLET_WAITING, conn.sent), () => done())) hangUp();
      return undefined;
    }

    function done() {
      conn.busy = false;
      if (conn.queue.length && !conn.closed) {
        conn.busy = true;
        answer(conn.queue.shift());
      }
      if (!conn.busy) idleFrom();
    }

    conn.link = linkOver(socket, {
      role: 'responder',
      book,
      ...(sendAhead === undefined ? {} : { sendAhead }),
      onFrame: (frame) => {
        const msg = walletRequest(frame);
        if (!msg || (conn.busy && conn.queue.length >= WAITING_MAX - 1)) {
          hangUp();
          return;
        }
        if (conn.busy) conn.queue.push(msg);
        else {
          conn.busy = true;
          clearTimeout(conn.idle);
          conn.idle = null;
          answer(msg);
        }
      },
      onClose: () => {
        conn.closed = true;
        clearTimeout(conn.idle);
        conn.idle = null;
        conn.queue.length = 0;
        conn.sent.clear();
        settle();
        open.delete(conn);
        if (from !== null) {
          const left = (byAddress.get(from) ?? 1) - 1;
          if (left > 0) byAddress.set(from, left);
          else byAddress.delete(from);
        }
      },
    });
    idleFrom();
  }

  return {
    listen() {
      return new Promise((resolve, reject) => {
        server = net.createServer(serveOne);
        server.once('error', reject);
        server.listen(port, host, () => {
          server.off('error', reject);
          const at = server.address().port;
          log(`wallet service on ${host}:${at}`);
          resolve(at);
        });
      });
    },
    get connections() {
      return open.size;
    },
    close() {
      for (const c of open) (c.link ? c.link.close('wallet_service_closed') : c.socket.destroy());
      open.clear();
      return new Promise((resolve) => (server ? server.close(() => resolve()) : resolve()));
    },
  };
}
