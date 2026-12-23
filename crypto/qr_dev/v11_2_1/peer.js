// FIXTURE, not program code: crypto/qr/peer.js exactly as release v11.2.1 has it, kept so that a
// test can run a node of that release beside a node of this tree (crypto/qr_peer_v1121_compat.test.js).
// The one change is where its nine imports point (from './' to '../../qr/'); the test checks that
// nothing else differs, by the hash of the release's file. Never edit it and never import it
// from the program.
// Node to node (QR-DESIGN section 34): what peers say to each other over the link (link.js),
// and what a node does with it. Nodes own the tip: whatever a peer sends is judged by this
// node's own rules, and a peer that sends what no honest node would is hung up on. A node
// keeps no one out (owner ruling, C-861): the peer may come again at once. Nothing a peer
// sends reaches the node, or its store, before it has been read
// strictly (wire.js) and has the shape of its kind.
//
//   hello       first on a link, each way: version, genesis, the sender's tip, height and work
//   tip         the sender's tip moved
//   getHeaders  a locator (heights and ids of the asker's chain); answered by `headers`
//   getBlocks   heights of the answerer's chain, and how many bytes; answered by one `block`
//               each, as it holds it, up to the block that reaches the bytes
//   tx, share   a transaction or a share, in its stem phase or in the open
//   compact     a new block in short form: its header, and its shares, its seats and its
//               transactions by id (seats by id: C-1005, SY-28 A item 7)
//   getParts    the shares, seats and transactions of a short-form block the asker does not
//               hold, by their places in it; answered by `parts`, from the block the answerer sent
//   gone        the answerer no longer has what was asked for
//   chunk       a piece of a `block`, `parts` or `named` answer too long for one frame
//   getNamed    the transactions a block the asker took from this peer names for the next one
//               (R163), by their places in its list, that the asker does not hold (C-1003)
//   named       of those, each the answerer holds in the open, in place order
//   getHeld     asked once of a peer the asker is level with, when their link is new: what the
//               peer holds in the open, but for what the asker names as held already (C-1264)
//   held        those, best rate first, no more than a fresh block counts
//
// A transaction, and a node's own share, is first passed along a line of single peers (the
// stem), and only then told to every peer, so that the first node to tell it widely is not
// the node that made it. A block is never stemmed.
import net from 'node:net';
import { createHash, randomBytes, randomInt } from 'node:crypto';

import { linkOver, LINK, linkSealedBytes } from '../../qr/link.js';
import { wireEncode, wireDecode, wireSize } from '../../qr/wire.js';
import { headerId, blockBody, blockTxs, itemDigest, TEMPLATE_KEYS, MAX_NEXT_ITEMS, NEXT_DIGEST_BYTES } from '../../qr/block.js';
import { blockBytes } from '../../qr/ledger.js';
import { MAX_BLOCK_SHARES } from '../../qr/share_dag.js';
import { BLOCK_INTERVAL_MS } from '../../qr/difficulty.js';
import { REORG_MAX_DEPTH } from '../../qr/node.js';
import { replacementFault } from '../../qr/mempool.js';
import { MAX_FRESH_BLOCK_BYTES, DELIVERY_CT_BYTES, QR_REGTEST_BOOK, REPLACE_MAX } from '../../qr/params.js';

export const PEER_MSG = Object.freeze({ hello: 1, tip: 2, getHeaders: 3, headers: 4, getBlocks: 5, block: 6, tx: 7, share: 8, compact: 9, getParts: 10, parts: 11, gone: 12, chunk: 13, ping: 14, pong: 15, cancel: 16, getNamed: 17, named: 18, getHeld: 19, held: 20 });
const T = PEER_MSG;

// How long a `parts` answer may be: for so many shares, so many transactions and so many seats
// (shares too, each whole), the transactions being `bytes` long as a block counts them (core,
// ciphertexts and proof: all that a transaction carries). Around them is what the wire form
// adds: to the message, to a share (which is of a bounded size), and to a transaction of the
// most ciphertexts.
const COUNTED = new Set(['items', 'nullifiers', 'claimNullifiers', 'bytes']);
const PARTS_WRAP = wireSize({ t: T.parts, id: Buffer.alloc(48), shares: [], seats: [], ['txs']: [] });
const SHARE_WIRE_MAX = wireSize({
  header: Buffer.alloc(128),
  coinbase: { commitment: Buffer.alloc(48), tier: 0, feeBps: 0, poolCommitment: Buffer.alloc(48) },
  template: Object.fromEntries(TEMPLATE_KEYS.map((k) => [k, COUNTED.has(k) ? 2n ** 64n - 1n : Buffer.alloc(48)])),
});
// (The most ciphertexts a transaction has as a peer sends it: the bound the message's own
// shape sets, below. No transaction of today's kinds has more than two.)
const ITEM_CTS_MAX = 64;
const ITEM_WRAP = wireSize({ kind: 0, core: Buffer.alloc(0), cts: new Array(ITEM_CTS_MAX).fill(Buffer.alloc(0)), proof: Buffer.alloc(0) });
export function peerPartsMost(shares, txs, bytes, seats = 0) {
  return PARTS_WRAP + (shares + seats) * SHARE_WIRE_MAX + txs * ITEM_WRAP + bytes;
}
// How long a `named` answer may be, for so many places asked: each transaction with what the
// wire form adds to it, and all of them together no more bytes than a fresh block may count
// (what a list names is for one block; a node answers with no more than that, #namedOf).
const NAMED_WRAP = wireSize({ t: T.named, id: Buffer.alloc(48), ['txs']: [] });
export function peerNamedMost(n) {
  return NAMED_WRAP + n * ITEM_WRAP + MAX_FRESH_BLOCK_BYTES;
}
// How long a `held` answer may be: one frame (limits.chunkBytes), or one transaction alone
// when that is longer (#heldPick); never more than a fresh block may count, which is also all
// that one link is given in every answer together.
const HELD_WRAP = wireSize({ t: T.held, ['txs']: [] });
export function peerHeldMost() {
  return HELD_WRAP + MAX_NEXT_ITEMS * ITEM_WRAP + MAX_FRESH_BLOCK_BYTES;
}
// How long a block may be as a peer sends it, from its head alone (QNode.sizes): the same,
// with what is around a block (its coinbase and template, and the roots a body keeps in
// place of what it has dropped).
const BLOCK_WRAP = wireSize({
  t: T.block,
  height: Number.MAX_SAFE_INTEGER,
  coinbase: { commitment: Buffer.alloc(48), tier: 0, feeBps: 0, poolCommitment: Buffer.alloc(48) },
  template: Object.fromEntries(TEMPLATE_KEYS.map((k) => [k, COUNTED.has(k) ? 2n ** 64n - 1n : Buffer.alloc(48)])),
  shares: [],
  seats: [],
  next: [],
  body: { items: [], proofRoot: Buffer.alloc(48), deliveryRoot: Buffer.alloc(48) },
});
// The list of `next` digests a block names (R163), as the wire form carries it.
const nextWire = (next) => wireSize(new Array(next).fill(Buffer.alloc(48))) - wireSize([]);
// seats: how many shares the block seats for the next one (R163, SY-15 A), each whole.
export function peerBlockMost(shares, txs, bytes, next = 0, seats = 0) {
  return BLOCK_WRAP + (shares + seats) * SHARE_WIRE_MAX + txs * ITEM_WRAP + bytes + nextWire(next);
}
// The longest message there is: a block of the most bytes a fresh block may count (48 MiB),
// of the most shares, naming the longest list, with what the wire form adds. A transaction
// counts a whole ciphertext at the least, so a block of that many bytes has no more
// transactions than this, and no list names more (MAX_NEXT_ITEMS).
const MESSAGE_MOST = peerBlockMost(MAX_BLOCK_SHARES, Math.floor(MAX_FRESH_BLOCK_BYTES / DELIVERY_CT_BYTES), MAX_FRESH_BLOCK_BYTES, MAX_NEXT_ITEMS, MAX_BLOCK_SHARES);

export const PEER = Object.freeze({
  version: 3,
  // Does this node ask a peer it dialled for what the peer holds in the open (#askHeld; 1 or 0)? A
  // node always answers one that asks.
  askHeld: 1,
  // How many times at most a node asks one peer on one link for what it holds (#askHeld): a
  // frame each time, so about as many frames as a fresh block counts.
  heldRounds: 64,
  maxPeers: 32,
  // Of those places, this many are kept for the peers this node dials: peers that come take
  // the rest, one address group (an IPv4 /24, an IPv6 /64) at most so many of them, and one
  // address at most so many with sockets that have not greeted yet.
  outboundReserve: 8,
  inboundPerGroup: 8,
  unopenedPerHost: 4,
  maxHeaders: 2000,
  maxLocator: 64,
  // A chain has at most twice the blocks the time since genesis gives at one a block
  // interval, and this many more (two days' worth): no peer is asked for headers beyond that.
  headerSlack: 2880,
  maxBlocksAsk: 16,
  // The longest frame taken from a peer.
  maxFrame: LINK.maxFrame,
  // An answer comes in this time, or the peer is dropped; and so does each block of an
  // answer, and each piece of a block.
  requestMs: 30_000,
  // A peer that takes nothing of what waits to be sent to it for this long is hung up on
  // (LINK.stallMs: why it is long).
  sendStallMs: LINK.stallMs,
  // How long a peer that sent false data is refused. A dropped link is not
  // remembered (C-1076). This is the stall window a dropped link used to sit in.
  falseHoldMs: 10 * 60 * 1000,
  // A block or a parts answer longer than this is sent in pieces of this size (the last is
  // what is left), so that a block of the largest size crosses frames of 16 MiB and less, and
  // is put together again by the peer that asked. No answer is longer than maxMessage: the
  // largest block (48 MiB) with its shares, its seats, its next-body list and the encoding
  // around it, and nothing over (about 54.0 MiB; peerBlockMost).
  // (A piece and the few bytes around it fill a padded frame of the link of 1 MiB exactly.)
  chunkBytes: 1024 * 1024 - 1024,
  maxMessage: MESSAGE_MOST,
  // Of the peers that came, so many at a time are asked for the headers of a sync (every
  // peer the node dialled is); and while the blocks of a sync that have come and wait their
  // turn are more than so many bytes, only the stretch the node needs next is asked for.
  syncPeers: 4,
  // How long a sync waits for the other runs of headers it asked for, once it has one.
  syncGraceMs: 500,
  syncAheadBytes: 64 * 1024 * 1024,
  // The same blocks of a sync are asked of `syncSameAsk` peers at once. When none of them
  // has brought a whole piece or block for `syncSwapMs`, one more is asked as well, up to
  // `syncSameMost`; with that many, the one that brought least gives its place up.
  syncSameAsk: 3,
  syncSameMost: 6,
  syncSwapMs: 5000,
  // A stretch of a sync is slow when each peer asked for it has brought, since
  // its last whole block (over `syncPaceMs` at least), under one part in `syncSlowTimes`
  // of what another peer has brought its blocks at in this sync: then a free peer is
  // asked for it as well, without the wait, up to `syncSameMost`.
  syncSlowTimes: 4,
  syncPaceMs: 1000,
  // With no other peer's pace to measure by: when no peer asked for a stretch has
  // brought a whole block for this many times `syncSwapMs`, counted from when the last
  // of them was asked or brought one (not from its pieces), a free peer is asked as well.
  syncWholeTimes: 3,
  // A peer from which nothing at all has come for `idleMs` is asked whether it is there
  // (`ping`); when nothing at all comes for `pingMs` more, its link is closed (`dead`).
  idleMs: 120_000,
  pingMs: 60_000,
  // Blocks are asked for up to this many bytes at once: the peer stops after the block that
  // reaches it (so one block always comes).
  askBytes: 16 * 1024 * 1024,
  // What a node sends in answer to what a peer asks (blocks, parts, named and held
  // transactions) is paid from that connection's egress tokens (security audit #4): they
  // start empty, fill at the connection's rate, and hold at most `serveBurstBytes`. The
  // first frame of an answer goes at once and is owed for; the next waits until the owing
  // is paid. The peers that came share `serveInBytesPerSec` in equal parts, so more
  // connections from one place take no more of the node's uplink; a peer the node dialled
  // has `serveOutBytesPerSec` of its own; an own peer (the pool on this machine) is not paced.
  serveInBytesPerSec: 16 * 1024 * 1024,
  serveOutBytesPerSec: 16 * 1024 * 1024,
  serveBurstBytes: 16 * 1024 * 1024,
  // The tokens a new connection starts with: none, so that dialling again and again buys
  // nothing (a test harness that does not look at pacing starts its peers with many).
  serveStartBytes: 0,
  // A long answer is made a frame at a time, while less than this waits in the socket.
  sendAhead: 2 * 1024 * 1024,
  // What may wait unsent for one peer. A peer that lets more pile up does not read: it is
  // hung up on.
  sendQueueBytes: 2 * LINK.maxFrame + 4096,
  // Of what a node tells all its peers (a block, a transaction, a share, a tip), this much
  // waits for one connection: past it such a frame is not put in the connection's queue.
  // (With the pieces of a long answer that wait, `sendAhead` and one more, that is a
  // connection's own part of the serve room when the node has all its 32 connections.)
  relayQueueBytes: 1024 * 1024,
  // What a node must say to one peer (that it is there, what it asks for, the link's word
  // that bytes came) is short, and has a place of its own on each connection, this many
  // bytes, for when there is no room in what the node serves: a slow reader whose part of
  // that is full is not hung up on for it (C-883 item 4). A peer that lets this fill
  // too does not read.
  controlQueueBytes: 16 * 1024,
  // The parts a node has asked for, and the block it is putting together from pieces, may be
  // this many bytes over all its peers: half of it in equal parts, one for each connection,
  // and half spare (PeerRoom). With no room for what an answer may take, parts are not asked
  // for (the block comes by a sync). The one block of a sync is always taken.
  joinBytes: 128 * 1024 * 1024,
  // The node holds at most this many bytes of answers it is serving, over all its peers,
  // shared out in the same way: with no room for a message, the peer that asks is told
  // `gone`.
  serveBytes: 256 * 1024 * 1024,
  // A long answer kept to serve from is held for its readers this long after one last read
  // from it: until then it is not put out for another answer (ServeCache).
  serveHoldMs: 30_000,
  // And for no less than this, however long it is (ServeCache).
  serveHoldFloorMs: 10_000,
  // What one peer may send: frames and bytes a second, and how much at once.
  msgsPerSec: 200,
  msgBurst: 2000,
  bytesPerSec: 8 * 1024 * 1024,
  byteBurst: 3 * LINK.maxFrame,
  // A chain taken in place of the node's own is held whole first, and is not taken above this
  // many bytes.
  syncBufferBytes: 256 * 1024 * 1024,
  // Ids remembered for each peer, and transactions and shares remembered as seen.
  knownMax: 8000,
  seenMax: 8000,
  stemPoolMax: 2048,
  // Stems one peer may hand over: so many a second, and so many at once. The rest are not
  // read. And how long, and how many, stems this node refused are remembered as refused.
  stemsPerSec: 20,
  stemBurst: 200,
  stemRejectMs: 30_000,
  stemRejectMax: 4096,
  // A stem copy of what is held on the stem here is answered once for each address group
  // it comes from (an IPv4 /24, an IPv6 /48), whatever their number: the time for checks
  // bounds the work. A node remembers this many groups for one stem, the oldest forgotten
  // first, the group of the peer that gave it among them.
  heldGroupsMax: 64,
  // The time a node spends on the dear checks its peers ask of it (the proof or the hash of
  // a stem, of a transaction or a share in the open, of a block in short form, of the
  // headers of a sync), from all its peers together: so many ms of each second, and so many
  // at once. So much of it is kept for the peers the node dialled; the rest is for the peers
  // that came. Each connection has an equal part of its side's time, and past that what it
  // sends unasked is not read (#checkTimeLeft). A new connection starts owing the dearest
  // check made in the last one to two windows of this length.
  // The time is sized from what honest shares cost (owner rulings, C-874: "Size the
  // share-intake check budget from the measured single-share check cost times at least 2x
  // the 128-per-block rate, so every honest share is checked; junk still only gets each
  // connection's fair share"; C-882: "Adjust peers to fit the timings"; C-893: "resize the
  // budget to keep the 2x"). One share's check is a ShearHash with its own key set up, in
  // the open and on the stem alike (pow.js): 226 to 228 ms on the test host, taken as 230
  // (`shareCheckMs`). 128 floor shares a block (share_dag.js FLOOR_SHARES) of 90 seconds
  // is 1.42 shares a second; twice that, 2.84, needs 654 ms of checking in each second at
  // 230 ms a check, and the node has 684 (below). Half of the
  // time is kept for the peers the node dialled, and each side may use what the other
  // leaves unused (#checkTimeLeft), so the whole is there for honest shares whichever
  // side they come from. A side's time does not grow while a check is made from it
  // (#charge), so a side with r ms a second that is asked all the while gives
  // r / (1 + r / 1000) of checking a second: 520 gives 342, and the two sides 684. That is
  // twice the honest rate at 240 ms a check, a margin of 4% over the 230 (C-894 item 2:
  // sized at 220 with no margin it gave 1.93 times at the 228 measured; tested at 235).
  // (Since C-898 item 1 every share in the open is checked the way a stem is, anew: the
  // same one set-up and one hash. The cover the hash times once a minute, pow.js, is
  // 4 ms of a second more: twice the honest rate needs 658 ms of the 684.)
  // The open copy of a share a node holds on its stem costs it a second check (C-893). So
  // (owner ruling, C-896: "accept about 1x for nodes that check a held share twice and
  // document it; ordinary nodes keep 2x; revisit a second-thread checker before mainnet
  // only if load tests show late shares"):
  // - an ordinary node, which checks each share once, has twice the honest rate;
  // - a node that passes on every share of the network as a stem and is sent each in the
  //   open while it holds it checks each twice, and has about the honest rate once (the
  //   684 ms are the honest rate twice over at up to 240 ms a check; twice that would be
  //   1.3 seconds of hashing in each second, more than its one thread has). Past its
  //   time such a node reads later; it is never hung up on for it, and hangs up on no
  //   one for it;
  // - the checks are on the node's one thread. A second thread for them is to be looked
  //   at again before mainnet only if load tests show shares that come late.
  shareCheckMs: 230,
  checkMsPerSec: 1040,
  checkOutboundMsPerSec: 520,
  checkBurstMs: 2000,
  checkCostWindowMs: 60_000,
  // Of a connection's own part of that time, so much of each second (and no more than
  // half of the part) is for the header of a block in short form and for nothing else, and
  // so much at once: a peer whose shares took all its time for checks still has its next
  // block's header read (C-867 item 3). It is taken out of the part, not added to it.
  headCheckMsPerSec: 2,
  headCheckBurstMs: 200,
  // What came in the open from a connection with no time left for its check is kept, so
  // many of them and so many bytes for each connection, and read when there is time.
  unreadKeep: 64,
  unreadKeepBytes: 256 * 1024,
  // The stem phase, as the current node has it: an epoch's length and how much longer it may
  // be, how often an epoch opens the stems it is given, how many stem edges, the mean wait
  // before a stem not seen in the open is opened here, and the mean wait before something in
  // the open is told to each peer.
  epochMs: 600_000,
  epochJitterMs: 30_000,
  fluffProb: 0.2,
  stemEdges: 2,
  embargoMeanMs: 39_000,
  embargoMaxMs: 600_000,
  fluffMeanMs: 2500,
  fluffMaxMs: 15_000,
});

const hex = (b) => b.toString('hex');

// The address group of a peer: an IPv4 /24 or an IPv6 /64. One holder of many addresses in a
// group counts as one where a bound is set for each group.
export function peerNetGroup(addr) {
  return netGroup(addr, 4);
}
// The address group a stem copy counts for: an IPv4 /24 or an IPv6 /48 (what one site is
// commonly given), so that one site buys one check with one stem.
export function peerCopyGroup(addr) {
  return netGroup(addr, 3);
}
function netGroup(addr, words) {
  let a = String(addr ?? '').trim().toLowerCase();
  if (a.startsWith('::ffff:')) a = a.slice(7);
  const v4 = a.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}$/);
  if (v4) return `${v4[1]}.${v4[2]}.${v4[3]}.0/24`;
  if (!a.includes(':')) return a;
  const [plain] = a.split('%');
  const [head, tail = ''] = plain.split('::');
  const left = head ? head.split(':') : [];
  const right = plain.includes('::') && tail ? tail.split(':') : [];
  const fill = plain.includes('::') ? new Array(Math.max(0, 8 - left.length - right.length)).fill('0') : [];
  const parts = left.concat(fill, right).slice(0, words).map((x) => (parseInt(x || '0', 16) || 0).toString(16));
  while (parts.length < words) parts.push('0');
  return `${parts.join(':')}::/${16 * words}`;
}

// An address as it is compared: an IPv4 address that came over IPv6 is that IPv4 address.
const plainAddr = (host) => {
  const a = String(host ?? '').trim().toLowerCase();
  return a.startsWith('::ffff:') && net.isIPv4(a.slice(7)) ? a.slice(7) : a;
};
const loopback = (host) => host === '::1' || /^127\./.test(host) || /^::ffff:127\./.test(host);


// A space of so many bytes that a node's connections share: what it holds of the answers it
// is serving, or of what it has asked for in pieces. Half of the space is in equal parts,
// one for each connection, and what a connection holds within its part is taken while the
// whole has room. The other half is spare: it takes what is more than a part, while there
// is room in it. So a connection that holds much, or holds it long (a peer that reads
// slowly, or not at all), takes its own part and the spare, never the part of another.
// Nothing is ever taken past the whole (the parts are worked out as connections come and
// go, and would not add up to their half by themselves). `limit()` gives the bytes.
export class PeerRoom {
  constructor(limit) {
    this.limit = limit;
    // All that is held, and how much of it is held in the spare half.
    this.used = 0;
    this.spare = 0;
  }

  // What one connection holds: in its own part, and in the spare.
  holder() {
    return { own: 0, spare: 0 };
  }

  // Where `bytes` more would be held for the connection that holds `held`, one of `n`
  // connections: 'own', 'spare', or null when there is no room.
  place(held, bytes, n) {
    const limit = this.limit();
    if (this.used + bytes > limit) return null;
    const half = limit / 2;
    if (held.own + bytes <= half / Math.max(1, n)) return 'own';
    return this.spare + bytes <= half ? 'spare' : null;
  }

  // Is there room for `bytes` more in the spare half?
  spareFor(bytes) {
    const limit = this.limit();
    return this.used + bytes <= limit && this.spare + bytes <= limit / 2;
  }

  take(held, place, bytes) {
    held[place] += bytes;
    this.used += bytes;
    if (place === 'spare') this.spare += bytes;
  }

  give(held, place, bytes) {
    this.take(held, place, -bytes);
  }

  // The connection has ended, or holds nothing any more.
  drop(held) {
    this.give(held, 'own', held.own);
    this.give(held, 'spare', held.spare);
  }
}

// The long answers a node is serving, each made once and kept here as bytes while there is
// room: the connections that read one take it from here a piece at a time, so a connection
// holds a piece and never the answer. What is kept counts in the spare half of the serve
// space and never fills more than that. An answer that was read from within the last
// `holdMs` is held for its readers: it is not put out for another (C-867 item 4: readers of
// more long answers than there is room for would otherwise have each other's made again
// for every piece). A connection holds one answer so, the one it read from last, and
// none when it is gone (C-883 item 5: every answer a connection had read from within
// that time was held, so one reader of block after block held the whole of what is kept
// against the others, whose answers were then made again for every piece). An answer
// longer than the shares of its readers, taken together, is held for less time, as much
// less as it is longer, a share being what is kept in equal parts, one for each
// connection (C-884 item 3: a connection held one answer of any length for all of that
// time, so three that each read a piece of a different long block every half minute
// held the whole of what is kept, and every other peer's long answer was made again for
// each piece; now a connection must go on reading a long answer to hold it, twelve
// times as often for one twelve shares long). And for no less than `floorMs`, however
// long it is (C-894 item 4: a block of the greatest size was held for a reader for some
// 2.5 seconds, so a slow reader that took a piece less often had it put out between
// two pieces whenever another long answer wanted the room, and made again for each
// piece; within the floor a reader that goes on taking pieces keeps its answer, and
// one slower than that has it made again no more often than the floor is long).
// Of those that may go, the
// one used longest ago goes first; whoever still reads one that went has it made again
// (#serve).
export class ServeCache {
  constructor(room, { now = () => 0, holdMs = () => 0, floorMs = () => 0, parts = () => 1 } = {}) {
    this.room = room;
    this.held = room.holder();
    this.kept = new Map();
    // For each connection that reads: the answer it read from last, and when.
    this.readers = new Map();
    this.now = now;
    this.holdMs = holdMs;
    this.floorMs = floorMs;
    // How many connections share what is kept.
    this.parts = parts;
  }

  get bytes() {
    return this.held.spare;
  }

  // `who`: the connection that reads.
  get(key, who) {
    const e = this.kept.get(key);
    if (e === undefined) return null;
    this.kept.delete(key);
    this.kept.set(key, e);
    this.readers.set(who, { key, used: this.now() });
    return e.wire;
  }

  // The connection is gone: it holds nothing.
  drop(who) {
    this.readers.delete(who);
  }

  // Keep these bytes, making room among what is kept and may go. false: there is no room
  // for them, and nothing was put out.
  put(key, wire, who) {
    this.remove(key);
    const now = this.now();
    const hold = this.holdMs();
    const floor = this.floorMs();
    // For each answer: how many connections read it now, and when it was last read from.
    const read = new Map();
    for (const [reader, last] of this.readers) {
      if (now - last.used < hold) {
        const r = read.get(last.key) ?? { n: 0, used: -Infinity };
        read.set(last.key, { n: r.n + 1, used: Math.max(r.used, last.used) });
      } else this.readers.delete(reader);
    }
    // An answer no longer than the shares of its readers, taken together, is held for
    // all of `holdMs` after it was read from (a share: what is kept, in equal parts, one
    // for each connection). A longer one is held for as much less time as it is longer:
    // one twelve shares long that one connection reads, for a twelfth of the time. And
    // for no less than the floor.
    const share = this.room.limit() / 2 / Math.max(1, this.parts());
    const mayGo = [];
    let free = 0;
    for (const [k, e] of this.kept) {
      const r = read.get(k);
      // (Its readers read from it within `holdMs`, or they would not be counted: so a
      // shorter one is held for all of that.)
      if (r && now - r.used < Math.max(floor, hold * share * r.n / e.wire.length)) continue;
      mayGo.push(k);
      free += e.wire.length;
    }
    if (!this.room.spareFor(wire.length - free)) return false;
    for (const k of mayGo) {
      if (this.room.spareFor(wire.length)) break;
      this.remove(k);
    }
    this.kept.set(key, { wire });
    this.readers.set(who, { key, used: now });
    this.room.take(this.held, 'spare', wire.length);
    return true;
  }

  remove(key) {
    const e = this.kept.get(key);
    if (e === undefined) return;
    this.kept.delete(key);
    this.room.give(this.held, 'spare', e.wire.length);
  }
}

// The shape of each message: every key it has, and what each holds. Checked before anything
// else looks at a message.
const bytes = (n) => (v) => Buffer.isBuffer(v) && v.length === n;
const anyBytes = (v) => Buffer.isBuffer(v);
const uint = (max) => (v) => Number.isSafeInteger(v) && v >= 0 && v <= max;
const whole = (v) => typeof v === 'bigint' && v >= 0n;
const flag = (v) => v === true || v === false;
const list = (max, each) => (v) => Array.isArray(v) && v.length <= max && v.every(each);
// Places in a list, each once and in order.
const places = (max) => (v) => list(max, uint(max))(v) && v.every((x, i) => i === 0 || x > v[i - 1]);
const record = (v) => v !== null && typeof v === 'object' && !Array.isArray(v) && !Buffer.isBuffer(v);
const shaped = (shape) => (v) => record(v) && Object.keys(v).length === Object.keys(shape).length && Object.keys(shape).every((k) => Object.hasOwn(v, k) && shape[k](v[k]));
const only = (v, keys) => Object.keys(v).every((k) => keys.includes(k));
const HEIGHT = uint(2 ** 40);
const MANY = 1 << 20;
const item = (v) => record(v) && uint(8)(v.kind) && anyBytes(v.core) && list(ITEM_CTS_MAX, anyBytes)(v.cts) && only(v, ['kind', 'core', 'cts', 'proof']) && (v.proof === undefined || anyBytes(v.proof));
const share = shaped({ header: bytes(128), coinbase: record, template: record });
const body = (b) => record(b) && list(MANY, item)(b.items) && only(b, ['items', 'proofRoot']) && (b.proofRoot === undefined || bytes(48)(b.proofRoot));
const SHAPES = {
  [T.hello]: shaped({ t: uint(255), v: uint(65535), genesis: bytes(48), tip: bytes(48), height: HEIGHT, work: whole, port: uint(65535), nonce: bytes(8) }),
  [T.tip]: shaped({ t: uint(255), tip: bytes(48), height: HEIGHT, work: whole }),
  [T.getHeaders]: shaped({ t: uint(255), locator: list(PEER.maxLocator, shaped({ height: HEIGHT, id: bytes(48) })) }),
  [T.headers]: shaped({ t: uint(255), from: HEIGHT, headers: list(PEER.maxHeaders, bytes(128)) }),
  // (No more bytes than one honest ask: security audit #4.)
  [T.getBlocks]: shaped({ t: uint(255), from: HEIGHT, count: uint(PEER.maxBlocksAsk), bytes: uint(PEER.askBytes) }),
  [T.block]: shaped({ t: uint(255), height: HEIGHT, coinbase: record, template: record, shares: list(MAX_BLOCK_SHARES, share), seats: list(MAX_BLOCK_SHARES, share), next: list(MAX_NEXT_ITEMS, bytes(48)), body }),
  [T.tx]: shaped({ t: uint(255), item, stem: flag }),
  [T.share]: shaped({ t: uint(255), share, stem: flag }),
  [T.compact]: shaped({ t: uint(255), header: bytes(128), coinbase: record, template: record, shares: list(MAX_BLOCK_SHARES, bytes(48)), seats: list(MAX_BLOCK_SHARES, bytes(48)), txs: list(MANY, bytes(32)), next: list(MAX_NEXT_ITEMS, bytes(48)), height: HEIGHT, work: whole }),
  [T.getParts]: shaped({ t: uint(255), id: bytes(48), shares: places(MAX_BLOCK_SHARES), seats: places(MAX_BLOCK_SHARES), txs: places(MANY) }),
  [T.parts]: shaped({ t: uint(255), id: bytes(48), shares: list(MAX_BLOCK_SHARES, share), seats: list(MAX_BLOCK_SHARES, share), txs: list(MANY, item) }),
  [T.getNamed]: shaped({ t: uint(255), id: bytes(48), places: places(MAX_NEXT_ITEMS) }),
  [T.named]: shaped({ t: uint(255), id: bytes(48), txs: list(MAX_NEXT_ITEMS, item) }),
  [T.getHeld]: shaped({ t: uint(255), have: list(MAX_NEXT_ITEMS, bytes(48)) }),
  [T.held]: shaped({ t: uint(255), txs: list(MAX_NEXT_ITEMS, item) }),
  [T.gone]: shaped({ t: uint(255), what: uint(255) }),
  [T.chunk]: shaped({ t: uint(255), total: uint(2 ** 32), at: uint(2 ** 32), bytes: anyBytes }),
  [T.ping]: shaped({ t: uint(255) }),
  [T.pong]: shaped({ t: uint(255) }),
  [T.cancel]: shaped({ t: uint(255) }),
};

// Is this a message of the protocol, by its shape alone?
export function peerMessageShaped(msg) {
  return record(msg) && Number.isSafeInteger(msg.t) && Object.hasOwn(SHAPES, msg.t) && SHAPES[msg.t](msg);
}

// A refusal that is no verdict on what was sent, or that a race between honest nodes gives:
// the sender is not at fault. (A hash this node could not make is its own fault, for a seat as
// for a block: `seat:pow_error`, C-1005, SY-28 A item 6.)
const noVerdict = (reason) => typeof reason === 'string' && (/(^|:)pow_error$/.test(reason) || reason === 'node_halted' || /verifier_error$/.test(reason) || /no_verifier$/.test(reason) || /_time_ahead$/.test(reason));
// (proofs_pruned_early: a sync judges each block against the tip its headers were given for,
// and a block 999 below that tip must come whole. Every node drops the proofs of a block once
// it is 1,000 below its own tip, by itself (C-1194). So a peer whose tip moved on after the
// sync began sends such a block without its proofs, and is honest. The sync ends with no one
// at fault and begins again on the peer's headers as they are now: #failed, #syncEnd.)
const BLOCK_RACES = new Set(['block_known', 'block_known_bad', 'block_orphan', 'block_side_full', 'reorg_too_deep', 'pruned_work_floor', 'pruned_work_behind', 'proofs_pruned_early']);
// (A share's difficulty and its time against its parent's are the same for every node.)
const SHARE_FAULTS = new Set(['share_work', 'share_coinbase', 'share_tier', 'share_tier_high', 'share_floor', 'share_commitment', 'share_pool_commitment', 'share_time', 'share_bits']);
const txFault = (reason) => typeof reason === 'string' && !noVerdict(reason) && (/^malformed/.test(reason) || /_proof:/.test(reason));
const shareFault = (reason) => typeof reason === 'string' && (/^malformed/.test(reason) || SHARE_FAULTS.has(reason));
const blockFault = (reason) => typeof reason === 'string' && !noVerdict(reason) && !BLOCK_RACES.has(reason);

// A value as it goes on the wire: records without the keys that hold nothing.
function bare(v) {
  if (Array.isArray(v)) return v.map(bare);
  if (!record(v)) return v;
  return Object.fromEntries(Object.entries(v).filter(([, x]) => x !== undefined).map(([k, x]) => [k, bare(x)]));
}
// A message as the frame that carries it.
export const peerFrame = (msg) => wireEncode(bare(msg));
// The messages, as a node says them.
export const peerSay = Object.freeze({
  block: (height, served) => ({ t: T.block, height, coinbase: served.coinbase, template: served.template, shares: served.shares, seats: served.seats, next: served.next, body: served.body }),
  relay: (kind, wire, stem) => (kind === 'tx' ? { t: T.tx, item: wire, stem } : { t: T.share, share: wire, stem }),
  // (The seats of a short-form block by id, C-1005, SY-28 A item 7; a part's seats by place.)
  compact: (block, shares, seats, shorts, height, work) => ({ t: T.compact, header: block.header, coinbase: block.coinbase, template: block.template, shares, seats, ['txs']: shorts, next: block.next, height, work }),
  getParts: (id, shares, items, seats = []) => ({ t: T.getParts, id, shares, seats, ['txs']: items }),
  parts: (id, shares, items, seats = []) => ({ t: T.parts, id, shares, seats, ['txs']: items }),
  getNamed: (id, places) => ({ t: T.getNamed, id, places }),
  named: (id, items) => ({ t: T.named, id, ['txs']: items }),
  getHeld: (have) => ({ t: T.getHeld, have }),
  held: (items) => ({ t: T.held, ['txs']: items }),
});
// The id of a transaction or share between peers: the hash of all its bytes as sent, proof and
// ciphertexts included. A short-form block names its transactions by it, so a node that holds
// the same transaction under another proof does not take it for the block's.
// A message's bytes as the frames that carry it: itself, or (longer than a piece) its pieces.
export function* peerChunks(wire, chunkBytes) {
  if (wire.length <= chunkBytes) {
    yield wire;
    return;
  }
  for (let at = 0; at < wire.length; at += chunkBytes) yield peerFrame({ t: T.chunk, total: wire.length, at, bytes: wire.subarray(at, at + chunkBytes) });
}
export const peerId = (v) => createHash('sha256').update(peerFrame(v)).digest();
const wireId = (v) => hex(peerId(v));
// A whole block in short form, as its sender (at `height`, with `work`) tells it.
export function shortBlock(block, proofWire, height, work) {
  return peerSay.compact(block, block.shares.map((s) => headerId(s.header)), block.seats.map((s) => headerId(s.header)), blockBody(block.txs, proofWire).items.map(peerId), height, work);
}

class Remembered {
  constructor(max) {
    this.max = max;
    this.set = new Set();
  }

  has(k) {
    return this.set.has(k);
  }

  add(k) {
    if (this.set.has(k)) return;
    if (this.set.size >= this.max) this.set.delete(this.set.values().next().value);
    this.set.add(k);
  }

  clear() {
    this.set.clear();
  }
}

export class QPeers {
  // node: the QNode. host, port: where to listen (port 0: the system picks one).
  // now(): wall clock, ms. random(): a number in [0, 1), from the system unless given.
  // timers: { set(fn, ms), clear(handle) }. limits: any of PEER, for this node.
  // onEvent({ type, ... }): what happened, for logs and tests.
  // ownMachineGroups: whether peers on the node's own machine are each a group of their
  // own for the way a stem goes (#stemGroup). Off unless set: every peer has its address
  // group. Only a node of the developer network may set it (owner ruling, C-892).
  constructor({
    node, host = '127.0.0.1', port = 0, now = () => Date.now(), random = () => randomInt(2 ** 32) / 2 ** 32,
    timers = { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h) }, limits = {}, onEvent = () => {}, ownMachineGroups = false, ownPeers = [], ...other
  } = {}) {
    if (!node || typeof node.acceptBlock !== 'function' || Object.keys(other).length > 0) throw new Error('qr_peers');
    if (Object.keys(limits).some((k) => !Object.hasOwn(PEER, k) || typeof limits[k] !== 'number')) throw new Error('qr_peers');
    // The longest message has room in the spare half of what is served and of what is put
    // together: else a block of that length could never be served, or taken.
    const sized = { ...PEER, ...limits };
    if (sized.serveBytes / 2 < sized.maxMessage || sized.joinBytes / 2 < sized.maxMessage) throw new Error('qr_peers');
    // (Peers of this machine as groups of their own: on the developer network only.)
    if (ownMachineGroups !== false && !(ownMachineGroups === true && node.ledger?.book?.equals(QR_REGTEST_BOOK))) throw new Error('qr_peers');
    this.ownMachineGroups = ownMachineGroups;
    // The addresses this node's settings name as its own peers (a pool that dials its node
    // has no peer port: the node knows it by where it comes from). One place is kept for each
    // name (#place), and a connection in a kept place starts owing no check. A name is an
    // address and nothing more: whoever can come from it is taken for the peer it names (on
    // this machine: any program of the machine).
    if (!Array.isArray(ownPeers) || ownPeers.some((a) => typeof a !== 'string' || net.isIP(a) === 0) || ownPeers.length > sized.maxPeers - sized.outboundReserve) throw new Error('qr_peers');
    this.ownPeers = ownPeers.map(plainAddr);
    this.node = node;
    this.host = host;
    this.port = port;
    this.now = now;
    this.random = random;
    this.timers = timers;
    this.limits = { ...PEER, ...limits };
    this.onEvent = onEvent;
    this.peers = new Set();
    // The bytes of the answers in pieces being put together, and of the parts asked for.
    this.joinRoom = new PeerRoom(() => this.limits.joinBytes);
    this.server = null;
    this.sync = null;
    this.closed = false;
    // Transactions and shares seen, by the hash of their bytes: 'stem' or 'open'.
    this.seen = new Map();
    // What is in its stem phase here: id -> { kind, wire, value, keys, own, from (the
    // address group of the peer that gave it), edge, timer, sent, groups }. Held aside from the mempool and the share pool: nothing reads
    // it but the stem itself.
    this.stem = new Map();
    // The time left for checks (limits.checkMsPerSec) of the peers that came and of the
    // peers that were dialled, each side with when it was last added to (full at first), and
    // the dearest check made in this window of time and in the one before (#checkCost).
    this.checkTime = { in: { ms: Infinity, at: now() }, out: { ms: Infinity, at: now() }, cost: { at: now(), cur: 0, prev: 0 } };
    this.considerTimer = null;
    // The nullifiers the held transactions show, each with the id of the one that shows it.
    this.stemKeys = new Map();
    // The mempool's record of copies keeps the count of a send held here (C-934 item 4).
    if (node.mempool) node.mempool.stemKeys = this.stemKeys;
    // Stems refused a short while ago: id -> { reason, until, tip }.
    this.rejects = new Map();
    // Keys that sent false data, key -> until. A clean drop is not entered.
    this.falseUntil = new Map();
    this.epoch = null;
    // Timers of the stem and of what is told later, to be stopped with the node.
    this.waits = new Set();
    this.shortIds = new WeakMap();
    // Frames and bytes taken from peers and sent to them, as the link carries them.
    this.stats = { framesIn: 0, bytesIn: 0, framesOut: 0, bytesOut: 0, stemsUnread: 0, unread: 0, kept: 0, relayDropped: 0 };
    // The bytes of the answers being served now, over all peers.
    this.serveRoom = new PeerRoom(() => this.limits.serveBytes);
    this.serveCache = new ServeCache(this.serveRoom, { now: () => this.now(), holdMs: () => this.limits.serveHoldMs, floorMs: () => this.limits.serveHoldFloorMs, parts: () => this.#greeted() });
    // Making a long answer (reading a block and writing it out as bytes) takes the node's
    // one thread: after one that took so long, the next waits as long (`free`: when it may
    // begin), so at most half of the thread goes to it. `waiting`: the peers whose answer
    // waits for that.
    this.serveBuilds = { free: 0, queue: [], turn: null, timer: null };
  }

  // ---- connections -------------------------------------------------------------------------

  listen() {
    return new Promise((done, failed) => {
      this.server = net.createServer((socket) => this.#attach(socket, false, socket.remoteAddress ?? '', socket.remotePort ?? 0));
      this.server.once('error', failed);
      this.server.listen(this.port, this.host, () => {
        this.port = this.server.address().port;
        done(this.port);
      });
    });
  }

  // Dial a peer. Resolves to its key once hellos are exchanged, or to null.
  // stem: false for a peer that is dialled to be heard and counted only (a pool's seed
  // nodes, Owner GO C-1187): it is never a stem edge, so nothing in its stem phase here,
  // this node's own or passed on, goes to it. What is in the open it is told as any peer.
  connect(host, port, { stem = true } = {}) {
    const key = `${host}:${port}`;
    if (this.closed || this.peers.size >= this.limits.maxPeers - this.#keptFree() || [...this.peers].some((p) => p.key === key)) return Promise.resolve(null);
    return new Promise((done) => {
      const peer = this.#attach(net.connect(port, host), true, host, port);
      peer.noStem = stem !== true;
      if (peer.gone) done(null);
      else peer.waiting = done;
    });
  }

  list() {
    return [...this.peers].filter((p) => p.hello).map((p) => ({ key: p.key, outbound: p.outbound, height: p.tip.height, work: p.tip.work }));
  }

  // Whether the connection of this key has made up what it owed from its start
  // (#checkTimeLeft): until then what it sends to be checked waits or is not read. (For
  // those who watch a node, and for tests: nothing on the wire says it.)
  paidUp(key) {
    const peer = [...this.peers].find((p) => p.hello && p.key === key);
    if (peer === undefined) return false;
    this.#checkTimeLeft(peer);
    return !peer.checkTime.owes;
  }

  // Drop a peer by key, without keeping it out.
  disconnect(key) {
    for (const p of [...this.peers]) if (p.key === key) this.#drop(p, 'disconnect');
  }

  close() {
    this.closed = true;
    for (const p of [...this.peers]) this.#drop(p, 'closing');
    for (const timer of this.waits) this.timers.clear(timer);
    this.waits.clear();
    if (this.epoch) this.timers.clear(this.epoch.timer);
    this.stem.clear();
    this.stemKeys.clear();
    this.rejects.clear();
    this.falseUntil.clear();
    return new Promise((done) => {
      if (!this.server) return done();
      return this.server.close(() => done());
    });
  }

  #attach(socket, outbound, host, port) {
    // Where a peer that comes is put: in a place kept for it, among the others, or nowhere.
    const place = this.closed ? { refusal: 'closed', own: false } : outbound ? { refusal: null, own: false } : this.#place(host);
    const owed = place.own ? 0 : this.#checkCost();
    const peer = {
      own: place.own,
      // A mark for this connection alone, sent in its greeting: by the mark of a dial of its
      // own a node knows a connection to itself. Nothing in a greeting lasts beyond the
      // connection (C-852: a node has no identity).
      nonce: randomBytes(8),
      socket, outbound, host, port, key: outbound ? `${host}:${port}` : null, hello: null, tip: { id: null, height: 0, work: 0n },
      known: new Remembered(this.limits.knownMax), stuck: null, pace: { bytes: 0, ms: 0 }, pingOut: false, cancelled: false, piece: false, controlQueued: 0, headersWait: null, stemsWait: new Set(), serve: this.serveRoom.holder(), part: this.joinRoom.holder(), queue: [], relayQueued: 0, relaying: false, relayMissed: false, join: this.joinRoom.holder(), tokens: { msgs: this.limits.msgBurst, bytes: this.limits.byteBurst, stems: this.limits.stemBurst, at: this.now() }, egress: { bytes: this.limits.serveStartBytes, at: this.now(), timer: null }, checkTime: { ms: -owed, at: this.now(), owes: !place.own }, headTime: { ms: -Math.min(this.limits.headCheckBurstMs, owed), at: this.now() }, later: [], laterBytes: 0, laterTimer: null, asked: null, chunks: null, pending: null, waiting: null, behind: null, heard: this.now(), pinged: null, gone: false,
    };
    const refusal = place.refusal;
    if (refusal !== null || this.peers.size >= this.limits.maxPeers - (place.own ? 0 : this.#keptFree())) {
      if (refusal !== null && refusal !== 'closed') this.onEvent({ type: 'refused', reason: refusal });
      socket.on('error', () => {});
      socket.destroy();
      peer.gone = true;
      return peer;
    }
    this.peers.add(peer);
    peer.link = linkOver(socket, {
      role: outbound ? 'initiator' : 'responder',
      book: this.node.ledger.book,
      maxFrame: this.limits.maxFrame,
      maxQueued: this.limits.sendQueueBytes,
      room: { take: (bytes) => this.#queueTake(peer, bytes), give: (bytes) => this.#queueGive(peer, bytes) },
      sendAhead: this.limits.sendAhead,
      stallMs: this.limits.sendStallMs,
      onOpen: () => {
        // The port this node listens on is named only to a peer on this machine, where peers
        // are told apart by it; to any other it would say that, and where, the node listens.
        this.#send(peer, { t: T.hello, v: this.limits.version, genesis: this.node.genesis.id, tip: this.node.tip.id, height: this.node.height, work: this.node.work, port: loopback(peer.host) ? this.port : 0, nonce: peer.nonce });
        this.#expect(peer, 'hello');
      },
      onFrame: (frame) => this.#frame(peer, frame),
      // An answer is waited for while its bytes come (C-867 item 2: the same rule as for
      // what this node sends, link.js): each part of a frame that arrives gives the answer
      // its time anew, so a peer that sends, however slowly, is not hung up on, and one
      // that sends nothing for that time is. Whole frames that are no answer (a new tip,
      // say) give it none.
      onPart: () => {
        peer.heard = this.now();
        // (Bytes of a block of a sync: not progress, C-884 item 1, only a sign of which
        // peer is the stillest when one must give its place up.)
        const place = this.sync?.asks.get(peer);
        if (place) place.heard = peer.heard;
        if (peer.hello && peer.asked && !peer.gone) this.#within(peer, this.limits.requestMs);
      },
      onHeld: (bytes) => this.#partHeld(peer, bytes),
      onAck: () => {
        peer.heard = this.now();
      },
      onClose: (reason) => this.#closed(peer, reason),
    });
    return peer;
  }

  // May a peer that comes from this address have a place? null, or why not. The places not
  // kept for this node's own dials are shared so that no one address group takes them all,
  // and a socket costs its holder nothing until it has greeted: one address may hold only a
  // few such, and where every place is taken the oldest of them makes room for the newcomer.
  // A place is kept for each address the node's settings name as its own peer (ownPeers):
  // a peer from such an address takes one while one is free, or held by a socket of that
  // kind that has not greeted (the oldest goes), and is then no part of the count below, so
  // no other address, however many come from it, takes the place of the node's own peer.
  // With the kept places taken by peers that greeted, one more from a named address is a
  // peer like any other. Nothing is timed and no address is held off: a place is free the
  // moment its holder goes.
  #place(host) {
    const kept = [...this.peers].filter((p) => p.own);
    if (this.ownPeers.includes(plainAddr(host))) {
      if (kept.length < this.ownPeers.length) return { refusal: null, own: true };
      const quiet = kept.find((p) => !p.hello);
      if (quiet !== undefined) {
        this.#drop(quiet, 'room');
        return { refusal: null, own: true };
      }
    }
    return { refusal: this.#noPlace(host), own: false };
  }

  // The kept places no one holds: the node's dials and the peers that come leave them free.
  #keptFree() {
    let held = 0;
    for (const p of this.peers) if (p.own) held += 1;
    return this.ownPeers.length - held;
  }

  #noPlace(host) {
    const came = [...this.peers].filter((p) => !p.outbound && !p.own);
    const group = peerNetGroup(host);
    if (came.filter((p) => peerNetGroup(p.host) === group).length >= this.limits.inboundPerGroup) return 'group';
    const quiet = came.filter((p) => !p.hello);
    if (quiet.filter((p) => p.host === host).length >= this.limits.unopenedPerHost) return 'unopened';
    if (came.length < this.limits.maxPeers - this.limits.outboundReserve - this.ownPeers.length) return null;
    if (quiet.length === 0) return 'full';
    this.#drop(quiet[0], 'room');
    return null;
  }

  // `relay`: what the node tells all its peers, and none of them asked for. It is sent as
  // well as may be: with `relayQueueBytes` or more of such frames waiting for this connection (it
  // reads slowly, or not at all), or with no room for the frame in what the node holds for
  // its connections, it is not sent, and the connection stays (C-867 item 5: such frames
  // piled up to `send_queue_full`, and a slow reader was hung up on for them). A connection
  // that was not sent such a frame is told where the node's chain ends when its socket
  // next takes something (#queueGive; as such a frame itself), so it is never left behind
  // the node's tip for what it missed: it asks for the chain from there.
  #send(peer, msg, relay = false) {
    if (peer.gone) return false;
    const frame = peerFrame(msg);
    if (relay) {
      const sealed = linkSealedBytes(frame.length);
      // (Nor past the link's own bound on what may wait, where the link would be ended:
      // C-884 item 5, a stem did that to a slow edge.)
      if (peer.relayQueued >= this.limits.relayQueueBytes || peer.link.queued + sealed > this.limits.sendQueueBytes || this.#servePlace(peer, sealed, false) === null) {
        this.stats.relayDropped += 1;
        peer.relayMissed = true;
        return false;
      }
    }
    this.stats.framesOut += 1;
    this.stats.bytesOut += frame.length;
    peer.relaying = relay;
    const sent = peer.link.send(frame);
    peer.relaying = false;
    return sent;
  }

  // What waits on a connection's link to be sent is held for it of what the node serves:
  // every byte, as sealed, from when it is queued until the socket has taken it (C-867
  // item 5: only the one frame of a long answer was counted, and what waited behind it,
  // up to `sendQueueBytes` a connection, was not). In the connection's own part while it
  // has room there (#servePlace); with no room it is not queued (false).
  #queueTake(peer, bytes) {
    const place = this.#servePlace(peer, bytes, peer.piece);
    peer.piece = false;
    if (place === null) {
      // (No room: a short frame for this peer alone has the connection's place for those.)
      // (What is told to all does not come here: #send has not queued it.)
      if (peer.controlQueued + bytes > this.limits.controlQueueBytes) return false;
      peer.controlQueued += bytes;
      peer.queue.push({ place: null, bytes, relay: false });
      return true;
    }
    this.serveRoom.take(peer.serve, place, bytes);
    peer.queue.push({ place, bytes, relay: peer.relaying });
    if (peer.relaying) peer.relayQueued += bytes;
    return true;
  }

  // Where so many bytes more would wait for this connection, of what the node serves:
  // in the connection's own part, or null. The half that all share is for the long
  // answers that are kept to serve from, and of what waits on a link it takes one frame
  // of a long answer for each connection, never more, and nothing else (C-884 item 2:
  // all that waited on a link went there when its own part was full, up to
  // `sendQueueBytes` a connection, so a few peers that read nothing filled it, and no
  // long answer could be kept: each was made again for every piece).
  #servePlace(peer, bytes, piece) {
    const place = this.serveRoom.place(peer.serve, bytes, this.#greeted());
    if (place !== 'spare') return place;
    return piece && peer.serve.spare === 0 ? 'spare' : null;
  }

  // The socket took these bytes: the first that waited.
  #queueGive(peer, bytes) {
    for (let left = bytes; left > 0;) {
      const first = peer.queue[0];
      const n = Math.min(left, first.bytes);
      first.bytes -= n;
      left -= n;
      if (first.place === null) peer.controlQueued -= n;
      else this.serveRoom.give(peer.serve, first.place, n);
      if (first.relay) peer.relayQueued -= n;
      if (first.bytes === 0) peer.queue.shift();
    }
    // (An answer of headers that waited for room: made again when there is room for one
    // as long as it was, or nothing waits before it any more. C-884 item 7: it was made
    // again each time the socket took a part, headers read and written out and all, to
    // find there was still no room.)
    const waits = peer.headersWait;
    if (waits && (peer.queue.length === 0 || this.#servePlace(peer, waits.sealed, false) !== null)) {
      this.#later(() => {
        const asked = peer.headersWait;
        peer.headersWait = null;
        if (asked && !peer.gone) this.#onGetHeaders(peer, asked.msg);
      }, 0);
    }
    if (peer.stemsWait.size > 0) this.#later(() => !peer.gone && this.#stemsAgain(peer), 0);
    if (!peer.relayMissed) return;
    peer.relayMissed = false;
    // (Not from within the link's own handing of bytes to the socket.)
    this.#later(() => {
      if (peer.hello) this.#send(peer, { t: T.tip, tip: this.node.tip.id, height: this.node.height, work: this.node.work }, true);
    }, 0);
  }

  // A long answer to this peer (an iterator of messages): sent in pieces where it must be,
  // and each piece made only as the socket takes the one before. A peer asks one question
  // at a time, so at most one more answer waits behind the one being sent.
  // `what`: the question it answers. An answer has the time the link gives it to be read
  // (`send_stall`). What this connection holds of it at any time is one message no longer
  // than a piece, or one piece of a longer one: that counts against what the node serves at
  // once, in the connection's own part, and with no room for it the answer ends with `gone`.
  // `wires` gives each message as bytes, or as a function that makes it and says how long
  // it may be (`most`) and what it is (`key`): what the next one is, is known before it is
  // made, so an answer that is at its end ends as it is, and with no room no message is
  // made. A message longer than a piece is made once and kept (ServeCache) while there is
  // room; each connection that reads it takes its pieces from there, and has it made again
  // if it went meanwhile. The function gives null when the answer ends without a word (a
  // fault of the asker), and false when the node has the thing no more (`gone`).
  #serve(peer, wires, what) {
    if (peer.gone) return false;
    if (peer.link.streaming) {
      if (peer.behind) return this.#fault(peer, 'ask_overlap');
      peer.behind = { wires, what };
      return true;
    }
    const { stats, limits, serveCache } = this;
    const placeFor = (bytes) => this.#servePlace(peer, bytes, true);
    const turn = () => this.#buildTurn(peer);
    const build = (make) => this.#build(make);
    // Is there room for a frame of so many bytes in this connection's queue? While what
    // waits there already is in the way, the answer waits for the socket to take it; with
    // nothing there and still no room, there is none (false).
    const roomFor = function* roomFor(bytes) {
      while (placeFor(linkSealedBytes(bytes)) === null) {
        if (peer.link.queued === 0) return false;
        yield null;
      }
      return true;
    };
    // Until the connection owes no egress, the answer waits (a timer goes on with it).
    const egressWait = () => this.#egressWait(peer);
    const paid = function* paid() {
      while (egressWait()) yield null;
    };
    // One frame. It is held, as it waits in the queue, until the socket has taken it. It is
    // paid from the connection's egress tokens (security audit #4).
    const out = function* out(frame) {
      yield* paid();
      if (!(yield* roomFor(frame.length))) return false;
      peer.egress.bytes -= frame.length;
      stats.framesOut += 1;
      stats.bytesOut += frame.length;
      // (A frame of a long answer: the one kind that may wait in the shared half.)
      peer.piece = true;
      yield frame;
      return true;
    };
    const gone = function* gone() {
      const frame = peerFrame({ t: T.gone, what });
      stats.framesOut += 1;
      stats.bytesOut += frame.length;
      yield frame;
    };
    peer.cancelled = false;
    const frames = (function* framesOf() {
      let sent = 0;
      for (;;) {
        const next = wires.next(sent);
        if (next.done) return;
        const make = next.value;
        // (Not a function: the word that the answer ends here, `gone`.)
        if (typeof make !== 'function') {
          yield* gone();
          return;
        }
        // With no room even for a piece of it, it is not made.
        if (!(yield* roomFor(Math.min(make.most(), limits.chunkBytes)))) {
          yield* gone();
          return;
        }
        let total = null;
        for (let at = 0; total === null || at < total;) {
          // (Told to end it: C-883 item 8.)
          if (peer.cancelled) {
            yield* gone();
            return;
          }
          let wire = serveCache.get(make.key, peer);
          // (Its turn to have an answer made: see serveBuilds. While it waits for that,
          // another connection may have had the same answer made: it is taken from there.)
          while (wire === null && !turn()) {
            yield null;
            wire = serveCache.get(make.key, peer);
          }
          if (wire === null) {
            wire = build(make);
            if (wire === null) return;
            // Gone, or no longer what this connection has the first pieces of.
            if (wire === false || (total !== null && wire.length !== total)) {
              yield* gone();
              return;
            }
            if (wire.length <= limits.chunkBytes) {
              if (!(yield* out(wire))) yield* gone();
              total = wire.length;
              break;
            }
            // (Kept while there is room. With none, the pieces are cut from it as it is, and
            // it is made again for the next.)
            serveCache.put(make.key, wire, peer);
          }
          total = wire.length;
          const frame = peerFrame({ t: T.chunk, total, at, bytes: wire.subarray(at, at + limits.chunkBytes) });
          wire = null;
          if (!(yield* out(frame))) {
            yield* gone();
            return;
          }
          at += limits.chunkBytes;
        }
        sent = total;
      }
    })();
    return peer.link.stream(frames, () => {
      const next = peer.behind;
      peer.behind = null;
      if (next) this.#serve(peer, next.wires, next.what);
    });
  }

  // Does this connection still owe for what it was sent (security audit #4)? Its tokens fill
  // first, at its rate: a peer the node dialled at serveOutBytesPerSec; the peers that came,
  // own peers aside, at serveInBytesPerSec in equal parts among them. While it owes, a timer
  // goes on with its answer when it will owe nothing (one timer at a time). An own peer owes
  // nothing.
  #egressWait(peer) {
    if (peer.own || peer.gone) return false;
    const e = peer.egress;
    const { serveInBytesPerSec, serveOutBytesPerSec, serveBurstBytes } = this.limits;
    let rate = serveOutBytesPerSec;
    if (!peer.outbound) {
      let came = 0;
      for (const p of this.peers.values()) if (!p.outbound && !p.own && !p.gone) came += 1;
      rate = serveInBytesPerSec / Math.max(1, came);
    }
    const now = this.now();
    // (Time fills the tokens up to the burst; it never takes away what a connection has.)
    if (e.bytes < serveBurstBytes) e.bytes = Math.min(serveBurstBytes, e.bytes + (Math.max(0, now - e.at) * rate) / 1000);
    e.at = now;
    if (e.bytes >= 0) return false;
    if (e.timer === null) {
      e.timer = this.#later(() => {
        e.timer = null;
        if (!peer.gone) peer.link.resume();
      }, Math.max(1, Math.ceil((-e.bytes * 1000) / rate)));
    }
    return true;
  }

  // May an answer be made for this peer now? Not while the node is to rest from the last
  // one, and not ahead of a connection that waits: the connections that wait have their
  // turns in the order they came to wait, one making each (C-867 item 4: a connection that
  // has one answer after another made does not keep the others waiting). A connection
  // asks one thing at a time, so it waits for one making at most. The peer's answer waits
  // meanwhile, and goes on when its turn comes (#buildWake).
  #buildTurn(peer) {
    const b = this.serveBuilds;
    if (this.now() >= b.free && (b.turn === peer || b.queue.length === 0)) return true;
    if (!b.queue.includes(peer)) b.queue.push(peer);
    this.#buildWake();
    return false;
  }

  // When the rest is over, the connection that waited longest has its turn. One that does
  // not take it (its socket is not ready for more, or its answer was made for another
  // meanwhile and is kept) holds no one up: the next has the turn, and it waits again when
  // it needs a making.
  #buildWake() {
    const b = this.serveBuilds;
    if (b.timer !== null) return;
    b.timer = this.#later(() => {
      b.timer = null;
      while (b.queue.length > 0 && this.now() >= b.free) {
        const p = b.queue.shift();
        b.turn = p;
        // (For a connection that has ended this does nothing.)
        p.link.resume();
        b.turn = null;
      }
      if (b.queue.length > 0) this.#buildWake();
    }, Math.max(1, Math.ceil(b.free - this.now())));
  }

  #build(make) {
    const from = this.now();
    try {
      return make();
    } finally {
      const now = this.now();
      this.serveBuilds.free = now + Math.max(0, now - from);
    }
  }

  // The peer owes an answer of this kind: it comes in time, or the peer goes.
  #expect(peer, kind, more = {}) {
    if (peer.asked) this.timers.clear(peer.asked.timer);
    peer.chunks = null;
    peer.asked = { kind, ...more, timer: null };
    this.joinRoom.drop(peer.join);
    this.#within(peer, this.limits.requestMs);
  }

  // Room for a piece that came from this peer, of an answer being put together: in the
  // connection's own part of joinBytes, or in the spare. What has come is counted, piece by
  // piece, and nothing before it has come: a peer that sends nothing holds nothing. A piece
  // of a block a sync is taking comes first: with no room for it, the parts answers other
  // peers are in the middle of are let go (each comes to its end unread, and its block is
  // left to a sync), and then the blocks of the sync that are further on. null: no room.
  #joinPlace(peer, bytes) {
    const place = () => this.joinRoom.place(peer.join, bytes, this.#greeted());
    const asks = this.sync?.asks;
    const mine = asks?.get(peer);
    if (place() !== null || !mine) return place();
    const mid = [...this.peers].filter((p) => p !== peer && p.chunks && !p.chunks.dropped);
    // (Those that hold most of the spare first: an answer within its own part is in no one's way.)
    const parts = mid.filter((p) => p.asked?.kind === 'parts' || !asks.has(p)).sort((a, b) => b.join.spare - a.join.spare || b.chunks.at - a.chunks.at);
    // Then the blocks of the sync that come after this one, the last first: so the block the
    // node needs next always has room.
    const later = mid.filter((p) => asks.has(p) && asks.get(p).at > mine.at).sort((a, b) => asks.get(b).at - asks.get(a).at);
    for (const p of [...parts, ...later]) {
      this.#letGo(p);
      if (place() !== null) break;
    }
    return place();
  }

  // The bytes of a frame from this peer that is not whole yet, which its link holds: they
  // are held in the room for what is put together, for this connection, and are at most
  // one connection's part of it, apart from the pieces it is given room for (C-883 item
  // 6: a link holds up to the longest frame, 16 MiB, and a peer that sent one frame a few
  // bytes at a time held that outside all the node counts). No node sends a frame longer
  // than a piece (`chunkBytes`), half of that part: a peer that sends more of one frame
  // than the part is hung up on. No fault is held against it.
  #partHeld(peer, bytes) {
    this.joinRoom.give(peer.part, 'own', peer.part.own);
    if (bytes === 0 || peer.gone) return undefined;
    if (bytes > this.limits.joinBytes / 2 / this.limits.maxPeers) return this.#drop(peer, 'join_full');
    this.joinRoom.take(peer.part, 'own', bytes);
    return undefined;
  }

  // The answer this peer is in the middle of is held no more: its pieces still come, in
  // their order and time, and are not kept. No fault of the peer's.
  #letGo(peer) {
    peer.chunks.dropped = true;
    peer.chunks.parts = [];
    this.joinRoom.drop(peer.join);
    this.onEvent({ type: 'join_dropped', key: peer.key, kind: peer.asked.kind });
  }

  // How many connections share what a node holds for its peers: those that have greeted.
  #greeted() {
    let n = 0;
    for (const p of this.peers) if (p.hello) n += 1;
    return n;
  }

  // What the node holds of the answers it is serving, and of what it has asked for in pieces.
  get serving() {
    return this.serveRoom.used;
  }

  get joining() {
    return this.joinRoom.used;
  }

  // What the sync holds, over all its peers (bound: `syncBufferBytes`): the headers of
  // every run it has, whoever gave it (128 bytes each), and the blocks that wait, where
  // the chain is taken in place of the node's own.
  get syncHeld() {
    const s = this.sync;
    if (!s) return 0;
    const follows = s.phase === 'blocks';
    // (The run followed is held whether or not its peer is still there.)
    let held = follows ? s.run.length * 128 + s.held : 0;
    for (const head of s.heads.values()) if (!follows || head.run !== s.run) held += head.held;
    return held;
  }

  // The answer asked for, or its next part, comes within `ms` from now. When the time is out
  // the verdict waits one turn (a timer of 0 ms: Node's loop reads its sockets between one
  // timer and the next), so that a host too loaded to run the timer at its time reads what
  // came in time before it judges: a part of the answer read then gives it its time anew
  // (onPart, here) and the answer itself ends the wait, either of which clears this timer;
  // with nothing, the peer goes. One turn, once, with no time added: nothing but bytes of the
  // answer keeps an ask open (PROT round 7, the stall finding: before, a host that stood still
  // past the wait faulted and hung up on every peer whose answer waited on its socket).
  #within(peer, ms) {
    const { asked } = peer;
    if (asked.timer !== null) this.timers.clear(asked.timer);
    asked.timer = this.timers.set(() => {
      asked.timer = this.timers.set(() => {
        if (peer.asked === asked && !peer.gone) this.#fault(peer, `no_${asked.kind}`);
      }, 0);
    }, ms);
  }

  #answered(peer) {
    if (peer.asked) this.timers.clear(peer.asked.timer);
    peer.asked = null;
    peer.chunks = null;
    this.joinRoom.drop(peer.join);
  }

  // The link ended (for any reason, here or there).
  #closed(peer, reason) {
    if (peer.gone) return;
    peer.gone = true;
    this.peers.delete(peer);
    // What was being served to it is held no more.
    this.serveRoom.drop(peer.serve);
    this.serveCache.drop(peer);
    this.joinRoom.drop(peer.part);
    this.#answered(peer);
    peer.pending = null;
    peer.later = [];
    peer.laterBytes = 0;
    if (this.epoch) this.epoch.routes.delete(peer);
    // The stems it was the edge of have none now. They go to another after a wait, when there
    // is one (#retryHeld): this node's own and those passed on alike.
    let lost = false;
    for (const s of this.stem.values()) {
      if (s.edge !== peer) continue;
      s.edge = null;
      lost = true;
    }
    if (lost && !this.closed) this.#later(() => this.#retryHeld(), this.#wait(this.limits.fluffMeanMs, this.limits.fluffMaxMs));
    if (peer.waiting) peer.waiting(null);
    peer.waiting = null;
    this.onEvent({ type: 'closed', key: peer.key, reason });
    const s = this.sync;
    if (s) {
      // A peer of the sync went: what it was asked for is asked of another. Nothing is
      // remembered of it.
      s.heads.delete(peer);
      this.#unask(peer);
      s.on.delete(peer);
      s.entered.delete(peer);
      s.out.delete(peer);
      if (s.lead === peer) s.lead = null;
      this.#syncOn();
    }
  }

  #drop(peer, reason) {
    if (peer.gone) return;
    peer.link.close(reason);
  }

  // The peer sent what no honest node sends. This connection is hung up on, and that
  // peer is held off for limits.falseHoldMs (C-1076). A dropped link is not entered
  // here. There is no group ban and no strike list (C-861).
  #holdFalse(key) {
    if (typeof key !== 'string' || key.length === 0) return;
    const until = this.now() + this.limits.falseHoldMs;
    this.falseUntil.delete(key);
    this.falseUntil.set(key, until);
    const max = this.limits.maxPeers * 2;
    while (this.falseUntil.size > max) this.falseUntil.delete(this.falseUntil.keys().next().value);
  }

  #falseHeld(key) {
    const until = this.falseUntil.get(key);
    if (until === undefined) return false;
    if (until <= this.now()) {
      this.falseUntil.delete(key);
      return false;
    }
    return true;
  }

  #fault(peer, reason) {
    if (peer.gone) return;
    this.#holdFalse(peer.key);
    this.onEvent({ type: 'fault', key: peer.key, reason });
    peer.link.close(`fault:${reason}`);
  }

  // ---- frames ------------------------------------------------------------------------------

  #frame(peer, frame) {
    if (peer.gone) return undefined;
    this.stats.framesIn += 1;
    this.stats.bytesIn += frame.length;
    // What one peer may send in a stretch of time.
    const t = peer.tokens;
    const now = this.now();
    const dt = Math.max(0, now - t.at) / 1000;
    t.at = now;
    t.msgs = Math.min(this.limits.msgBurst, t.msgs + dt * this.limits.msgsPerSec) - 1;
    t.bytes = Math.min(this.limits.byteBurst, t.bytes + dt * this.limits.bytesPerSec);
    t.stems = Math.min(this.limits.stemBurst, t.stems + dt * this.limits.stemsPerSec);
    if (t.msgs < 0) return this.#fault(peer, 'rate');
    let msg;
    try {
      msg = wireDecode(frame);
    } catch {
      return this.#fault(peer, 'wire');
    }
    if (!peerMessageShaped(msg)) return this.#fault(peer, 'shape');
    if (!peer.hello && msg.t !== T.hello) return this.#fault(peer, 'before_hello');
    // Whatever a peer says is word of it (#alive), but for the answer that it is there
    // when no one asked: that is word of nothing (C-883 item 2).
    if (msg.t !== T.pong || peer.pingOut) peer.heard = now;
    if (msg.t === T.pong) peer.pingOut = false;
    // An answer this node asked for is bounded by the asking, and is not counted. Headers
    // are counted in bytes all the same: how many there are is the peer's to say.
    const answers = { [T.headers]: ['headers'], [T.block]: ['block'], [T.parts]: ['parts'], [T.named]: ['named'], [T.held]: ['held'], [T.chunk]: ['block', 'parts', 'named', 'held'] };
    const answer = Boolean(peer.asked) && Boolean(answers[msg.t]?.includes(peer.asked.kind));
    if (answer) t.msgs += 1;
    if (!answer || msg.t === T.headers) t.bytes -= frame.length;
    if (t.bytes < 0) return this.#fault(peer, 'rate');
    return this.#handle(peer, msg, frame.length);
  }

  // A message of the protocol, and how many bytes it was.
  #handle(peer, msg, size) {
    try {
      switch (msg.t) {
        case T.hello: return this.#onHello(peer, msg);
        case T.tip: return this.#onTip(peer, msg);
        case T.getHeaders: return this.#onGetHeaders(peer, msg);
        case T.headers: return this.#onHeaders(peer, msg);
        case T.getBlocks: return this.#onGetBlocks(peer, msg);
        case T.block: return this.#onBlock(peer, msg, size);
        case T.chunk: return this.#onChunk(peer, msg);
        case T.tx: return this.#onRelayed(peer, 'tx', msg.item, msg.stem);
        case T.share: return this.#onRelayed(peer, 'share', msg.share, msg.stem);
        case T.compact: return this.#onCompact(peer, msg);
        case T.getParts: return this.#onGetParts(peer, msg);
        case T.parts: return this.#onParts(peer, msg);
        case T.getNamed: return this.#onGetNamed(peer, msg);
        case T.named: return this.#onNamed(peer, msg);
        case T.getHeld: return this.#onGetHeld(peer, msg);
        case T.held: return this.#onHeld(peer, msg, size);
        // (Asked whether it is there, a node says so at once. The answer itself is
        // nothing more than word of the peer: #alive.)
        case T.ping: return void this.#send(peer, { t: T.pong });
        case T.pong: return undefined;
        // (The peer waits no more for the answer it is being sent: it ends before its
        // next piece, with `gone`. With no answer on its way the word is nothing, for it
        // may have crossed the answer's end: an answer begins with it unsaid, #serve.)
        case T.cancel:
          peer.cancelled = true;
          return undefined;
        default: return this.#onGone(peer);
      }
    } catch (e) {
      // A fault of this node while it handled a message is not laid on the peer.
      this.onEvent({ type: 'error', key: peer.key, reason: String(e?.message ?? e) });
      return this.#drop(peer, 'error');
    }
  }

  // A piece of a block, parts or named answer this node asked for. The pieces come in order,
  // each of the full size but the last, and are held only up to the size the first one named,
  // which is no more than any answer may have. The whole is then read as the one message it is.
  #onChunk(peer, msg) {
    const { asked } = peer;
    if (!asked || (asked.kind !== 'block' && asked.kind !== 'parts' && asked.kind !== 'named' && asked.kind !== 'held')) return this.#fault(peer, 'unasked_chunk');
    const { chunkBytes, maxMessage, requestMs } = this.limits;
    if (!peer.chunks) {
      // Parts, and named transactions, are no longer than the node allowed for when it asked
      // (#assemble, #askNamed).
      if (msg.total <= chunkBytes || msg.total > maxMessage || (asked.kind !== 'block' && msg.total > asked.most)) return this.#fault(peer, 'chunk');
      peer.chunks = { total: msg.total, at: 0, parts: [], dropped: false };
    }
    const c = peer.chunks;
    if (msg.total !== c.total || msg.at !== c.at || msg.bytes.length !== Math.min(chunkBytes, c.total - c.at)) return this.#fault(peer, 'chunk');
    // A whole piece of a block of a sync: something this peer has brought (#syncPiece).
    // Not the last piece of a message: with it the message is whole, and counts as what
    // it is when it has held as one (#blockCame), or not at all (C-894 item 7).
    const place = asked.kind === 'block' ? this.sync?.asks.get(peer) : null;
    if (place && c.at + msg.bytes.length < c.total) this.#syncPiece(place, msg.bytes.length);
    if (!c.dropped) {
      const place = this.#joinPlace(peer, msg.bytes.length);
      if (place === null) this.#letGo(peer);
      else {
        this.joinRoom.take(peer.join, place, msg.bytes.length);
        c.parts.push(msg.bytes);
      }
    }
    c.at += msg.bytes.length;
    if (c.at < c.total) {
      // The next piece has its time from now, and that time is renewed by every part of
      // it that arrives (onPart, where the link is made): a peer that sends, however
      // slowly, is not hung up on for it (owner ruling, C-861 and C-864: slow honest peers
      // are never penalised). Only one that sends no byte of an answer for that time is.
      // What a slow answer holds meanwhile is its connection's share of the room, and in a
      // sync another peer is asked for the same blocks (#pump).
      return this.#within(peer, requestMs);
    }
    peer.chunks = null;
    // (The pieces are one message now, or nothing: they are held as pieces no more.)
    this.joinRoom.drop(peer.join);
    if (c.dropped) {
      // An answer that had no room: it has come to its end unread. A block of a sync is
      // asked for again (the rest of what the peer was asked for still comes); the block
      // parts were of is left to a sync.
      if (asked.kind === 'block') return this.#blockCame(peer, c.total, null);
      this.#answered(peer);
      peer.pending = null;
      return this.#consider();
    }
    let whole;
    try {
      whole = wireDecode(Buffer.concat(c.parts, c.total));
    } catch {
      return this.#fault(peer, 'chunk');
    }
    if (!peerMessageShaped(whole) || (whole.t !== T.block && whole.t !== T.parts && whole.t !== T.named && whole.t !== T.held)) return this.#fault(peer, 'chunk');
    return this.#handle(peer, whole, c.total);
  }

  #onHello(peer, msg) {
    if (peer.hello || peer.asked?.kind !== 'hello') return this.#fault(peer, 'hello_twice');
    this.#answered(peer);
    // The mark of a dial this node has open: the dial reached the node itself. Both ends go.
    const own = [...this.peers].find((p) => p !== peer && p.outbound && p.nonce.equals(msg.nonce));
    if (own) {
      this.#drop(own, 'self');
      return this.#drop(peer, 'self');
    }
    // A peer that came from this machine is known by its address and the port it says it
    // listens on (nodes here are told apart by it; see the greeting above). Any other is
    // known by its address and the port its connection came from, which is new with each
    // connection, whatever port it names (C-867 item 8: a port named from afar was taken
    // at its word, so a peer could name another's and have that one closed in its place).
    // So several nodes behind one address are several peers, and a peer that comes again
    // is not taken for the connection it had before.
    if (peer.key === null) peer.key = msg.port !== 0 && loopback(peer.host) ? `${peer.host}:${msg.port}` : `${peer.host}/${peer.port}`;
    if (this.#falseHeld(peer.key)) return this.#drop(peer, 'false_data');
    if (msg.v !== this.limits.version) return this.#drop(peer, 'version');
    if (!msg.genesis.equals(this.node.genesis.id)) return this.#fault(peer, 'genesis');
    const old = [...this.peers].find((p) => p !== peer && p.hello && p.key === peer.key);
    if (old) {
      // The same peer twice (it names the port of a peer there is). A connection the node
      // dialled stays: it knows where its own dial went, and what comes naming that port is
      // closed. Of two that came, the newer is the peer and the older is closed: a peer
      // whose old link lingers here (its end gone, and the node has not seen it yet) comes
      // again at once (C-864 item 6).
      if (old.outbound || peer.outbound) return this.#drop(peer, 'duplicate');
      this.#drop(old, 'replaced');
    }
    peer.hello = msg;
    peer.tip = { id: msg.tip, height: msg.height, work: msg.work };
    peer.known.add(hex(msg.tip));
    this.#alive(peer);
    this.onEvent({ type: 'peer', key: peer.key, outbound: peer.outbound });
    if (peer.waiting) peer.waiting(peer.key);
    peer.waiting = null;
    if (peer.outbound && this.stem.size > 0) this.#later(() => this.#retryHeld(), this.#wait(this.limits.fluffMeanMs, this.limits.fluffMaxMs));
    return this.#consider();
  }

  // Is this peer still there? A link whose other end is gone with no word (its machine
  // off, its line cut) looks like a quiet peer for as long as the node sends it nothing,
  // and holds a place all the while (C-867 item 9). So a peer from which nothing at all
  // has come for limits.idleMs is asked (`ping`: a peer answers `pong` at once), and when
  // nothing at all comes in limits.pingMs more, its link is closed. No fault: it may come
  // again at once. Anything that comes from a peer is word of it, a part of a frame too,
  // and its link's word that bytes came to it (C-883 item 1: a peer that reads a long
  // answer says nothing else), so a peer that is there is never closed by this, however
  // slow or quiet.
  // Neither bytes still queued nor bytes already in flight keep the place (C-894 item 5,
  // C-1076). A peer that takes bytes is heard (onAck, onPart) and is not closed by this.
  // One that takes nothing for idleMs and pingMs is gone, even while bytes are queued.
  // No fault: it may come again at once.
  #alive(peer) {
    if (peer.gone) return;
    const { idleMs, pingMs } = this.limits;
    const now = this.now();
    let wait = idleMs - (now - peer.heard);
    if (wait <= 0) {
      // (Asked, and `pingMs` on nothing has come since: the link is closed, one turn later, as
      // an answer is judged (#within), once what came in time is read; once, with no time
      // added. With word of the peer by then it is looked at again as ever.)
      if (peer.pinged !== null && peer.heard < peer.pinged) {
        const { pinged } = peer;
        this.#later(() => {
          if (peer.gone) return;
          if (peer.heard < pinged) this.#drop(peer, 'dead');
          else this.#alive(peer);
        }, 0);
        return;
      }
      peer.pinged = now;
      peer.pingOut = true;
      this.#send(peer, { t: T.ping });
      wait = pingMs;
    }
    this.#later(() => this.#alive(peer), Math.max(1, Math.ceil(wait)));
  }

  #onTip(peer, msg) {
    peer.tip = { id: msg.tip, height: msg.height, work: msg.work };
    peer.known.add(hex(msg.tip));
    return this.#consider();
  }

  // Tell every peer where this node's chain now ends. (A peer the node is now level with, and
  // has not asked yet, is asked for what it holds in the open: #askHeld.)
  #announce() {
    for (const p of this.peers) if (p.hello) this.#send(p, { t: T.tip, tip: this.node.tip.id, height: this.node.height, work: this.node.work }, true);
    for (const p of [...this.peers]) this.#askHeld(p);
  }

  // ---- sync --------------------------------------------------------------------------------

  // A node takes a chain with more work than its own from the peers that have it, and no
  // one of them can make it wait (owner ruling, C-864: "sync peers should not stall").
  // First the headers: every peer the node dialled that names more work than it has is
  // asked for them at once, and of the peers that came, so many at a time
  // (limits.syncPeers). Of the whole runs of headers that hold, the node follows the one
  // with the most work: of those that have come when a short wait for the others is over,
  // and then any heavier one that comes after (#choose, #lead, #heavier; C-867 item 1: the
  // run that comes first does not bind a sync to its peer). Then the blocks: they are asked
  // of every peer that is known to be on that chain (the one that gave the headers, each
  // peer whose own run of headers is that chain as far as it goes, and each peer whose
  // named tip is on it), a stretch from each, and taken in their order as they come
  // (#pump, #take). A
  // peer with nothing new to ask for is asked for what another has not finished: so a peer
  // that is slow, or sends nothing, is not waited for while another can bring the same.
  // Nothing is remembered against a peer or an address for it.
  #consider() {
    if (this.closed || this.node.halted) return undefined;
    // What a sync asks comes first; then a peer that is free, and level with the node, is
    // asked for what it holds in the open (#askHeld).
    try {
      return this.#considerSync();
    } finally {
      if (!this.closed && !this.node.halted) for (const p of [...this.peers]) this.#askHeld(p);
    }
  }

  #considerSync() {
    if (this.sync) return this.sync.phase === 'headers' ? this.#race() : this.#pump();
    this.sync = {
      phase: 'headers', heads: new Map(), open: true, whole: false,
      lead: null, leadKey: null, claimed: 0n, tip: null, run: null, fork: null, mode: null, work: 0n,
      // The wait for the other runs once one has come: its timer, and whether it is over.
      grace: null, graceOver: false,
      // Blocks: `next` of the run's are taken; `have` holds those that came and wait their
      // turn, by their place in the run (`front`: the first place with none; `bytes`, what
      // they are as they came); `asks`, the stretch each peer is asked for now; `back`, the
      // stretches to ask for again; `top`, the first place never asked for.
      next: 0, front: 0, have: new Map(), bytes: 0, held: 0, asks: new Map(), back: [], top: 0, seq: 0,
      // The peers known to be on this chain, each with the last place it has; the peers
      // not asked again in this sync; and those that have been asked in it.
      on: new Map(), out: new Set(), entered: new Set(),
    };
    return this.#race();
  }

  // Look again when a peer that has no time now for the checks its chain needs has some.
  #lookAgain(wait) {
    if (wait === null || this.considerTimer !== null) return;
    this.considerTimer = this.#later(() => {
      this.considerTimer = null;
      this.#consider();
    }, Math.min(this.limits.requestMs, Math.max(20, Math.ceil(wait))));
  }

  // How long until this peer has time for a check again.
  #checkWait(peer) {
    const { rate } = this.#checkPart(peer);
    return rate > 0 ? -peer.checkTime.ms * 1000 / rate : this.limits.requestMs;
  }

  // The peers this node dialled come first, in the headers and in the blocks.
  #dialledFirst(a, b) {
    return Number(b.outbound) - Number(a.outbound);
  }

  // Ask the peers that name more work than the node has for their headers.
  #race() {
    const s = this.sync;
    let wait = null;
    if (s.open) {
      // (A peer whose run this sync has already is not asked for it again.)
      const named = [...this.peers].filter((p) => p.hello && !p.asked && !p.gone && !s.heads.has(p) && p.tip.work > this.node.work && p.stuck !== hex(p.tip.id));
      named.sort((a, b) => this.#dialledFirst(a, b) || (b.tip.work > a.tip.work ? 1 : b.tip.work < a.tip.work ? -1 : 0));
      let came = [...s.heads.keys()].filter((p) => !p.outbound).length;
      for (const p of named) {
        if (!p.outbound && came >= this.limits.syncPeers) continue;
        // A peer with no time left for the checks its chain needs is not asked yet.
        if (this.#checkTimeLeft(p) === null) {
          const ms = this.#checkWait(p);
          wait = wait === null ? ms : Math.min(wait, ms);
          continue;
        }
        if (!p.outbound) came += 1;
        const locator = this.#locator();
        s.heads.set(p, { claimed: p.tip.work, tip: hex(p.tip.id), run: null, fork: null, held: 0, base: 0n, work: 0n, done: false, led: false, locator });
        s.entered.add(p);
        this.#askHeaders(p, locator);
      }
    }
    if (s.heads.size === 0) {
      this.sync = null;
      // (The one peer asked for a whole chain is gone: look at the others afresh.)
      if (!s.open) return this.#consider();
      this.#lookAgain(wait);
      return undefined;
    }
    this.#lookAgain(wait);
    return this.#choose();
  }

  // Which run of headers the sync follows: of the whole runs it has, the one with the most
  // work, and of two with the same a dialled peer's. While other runs are awaited it waits
  // for them a short time (limits.syncGraceMs), so that the peer that answers first, with
  // however short a chain, is not the one a sync begins with when a better comes a moment
  // later. What comes after that is taken up when it comes (#heavier).
  #choose() {
    const s = this.sync;
    if (!s || s.phase !== 'headers') return undefined;
    let best = null;
    let awaited = 0;
    for (const [peer, head] of s.heads) {
      if (!head.done) awaited += 1;
      else if (best === null || head.work > best.head.work || (head.work === best.head.work && peer.outbound && !best.peer.outbound)) best = { peer, head };
    }
    if (best === null) return undefined;
    if (awaited > 0 && !s.graceOver) {
      if (s.grace === null) {
        s.grace = this.#later(() => {
          s.graceOver = true;
          if (this.sync === s) this.#choose();
        }, this.limits.syncGraceMs);
      }
      return undefined;
    }
    return this.#lead(best.peer, best.head);
  }

  // This node's chain, from its tip down: every height at first, then further and further
  // apart, and genesis last.
  #locator() {
    const out = [];
    let step = 1;
    for (let h = this.node.height; h >= 1 && out.length < this.limits.maxLocator - 1; h -= step) {
      out.push({ height: h, id: this.node.store.head(h).id });
      if (out.length >= 8) step *= 2;
    }
    out.push({ height: 0, id: this.node.genesis.id });
    return out;
  }

  #askHeaders(peer, locator) {
    this.#send(peer, { t: T.getHeaders, locator });
    this.#expect(peer, 'headers');
  }

  #idAt(height) {
    return height === 0 ? this.node.genesis.id : this.node.store.head(height).id;
  }

  #onGetHeaders(peer, msg) {
    // The highest place of the locator that is on this node's chain.
    let fork = 0;
    for (const at of msg.locator) {
      if (at.height <= this.node.height && at.height > fork && this.#idAt(at.height).equals(at.id)) fork = at.height;
    }
    const to = Math.min(this.node.height, fork + this.limits.maxHeaders);
    const answer = { t: T.headers, from: fork + 1, headers: fork < to ? this.node.headers(fork + 1, to) : [] };
    // With no room for the answer (the peer reads slowly, and what waits for it fills its
    // part of what the node serves), it waits: it is made again when the socket has taken
    // enough of what waits that there is room for it (#queueGive; its length is kept for
    // that). The last asking is the one answered. (C-883 item 4: the link was ended for it.)
    const sealed = linkSealedBytes(peerFrame(answer).length);
    // (With nothing waiting for the peer there is nothing to wait for: it is sent, to the
    // place for short frames if it is short.)
    if (peer.queue.length > 0 && this.#servePlace(peer, sealed, false) === null) {
      peer.headersWait = { msg, sealed };
      return undefined;
    }
    peer.headersWait = null;
    return this.#send(peer, answer);
  }

  // This peer's headers are followed no further. Where they ended with the node still short
  // of the work the peer named, and the peer not at fault, the peer is left alone until its
  // tip moves.
  #raceOut(peer, fault = null) {
    const s = this.sync;
    const head = s.heads.get(peer);
    s.heads.delete(peer);
    if (!fault && this.node.work < head.claimed) peer.stuck = head.tip;
    if (fault) this.#fault(peer, fault);
    return this.#consider();
  }

  #onHeaders(peer, msg) {
    if (peer.asked?.kind !== 'headers') return this.#fault(peer, 'unasked_headers');
    this.#answered(peer);
    const s = this.sync;
    const head = s?.heads.get(peer);
    // Headers the node waits for no more (the sync they were asked in is over): not read.
    if (!head) return this.#consider();
    const have = head.run ? head.run.length : 0;
    if (head.fork === null) {
      // The peer answered for the chain the node named when it asked. Where the node has
      // moved from the place the answer builds on since (it took another chain meanwhile),
      // the answer is of no use and no fault: the peer is asked again, from where the node
      // is now.
      const named = head.locator.find((at) => at.height === msg.from - 1);
      if (named && (named.height > this.node.height || !named.id.equals(this.#idAt(named.height)))) {
        head.locator = this.#locator();
        return this.#askHeaders(peer, head.locator);
      }
      if (msg.from < 1 || msg.from > this.node.height + 1) return this.#raceOut(peer, 'headers_from');
      head.fork = msg.from - 1;
      head.base = head.fork === 0 ? 0n : this.node.store.head(head.fork).work;
    } else if (msg.from !== head.fork + have + 1) return this.#raceOut(peer, 'headers_from');
    // No more headers than the height the peer named, nor than the clock allows a chain.
    const top = head.fork + have + msg.headers.length;
    const since = this.node.now() - this.node.genesis.timeMs;
    const ceiling = 2 * Number((since > 0n ? since : 0n) / BLOCK_INTERVAL_MS) + this.limits.headerSlack;
    if (top > peer.tip.height || top > ceiling) return this.#raceOut(peer, 'headers_too_many');
    // Each header is judged as it comes: it joins the one before (the first, this node's block
    // at the fork), has the difficulty the rule gives, and shows its work. None is held
    // without that, so what a peer makes this node hold costs it a block's work a header.
    // (The node hashes a header once, whoever sends it: QNode's memory of the work it saw.)
    const checked = this.#timed(peer, null, () => this.node.checkHeaders(msg.headers, head.run ?? head.fork));
    if (!checked.ok) {
      if (!noVerdict(checked.reason)) return this.#raceOut(peer, checked.reason);
      // Headers this node cannot judge yet (its clock, its hash): no fault of the peer's.
      this.onEvent({ type: 'sync', key: peer.key, ok: false, reason: checked.reason, mode: null, height: this.node.height });
      return this.#raceOut(peer);
    }
    head.run = checked.run;
    // What the sync holds is one total, over all its peers (C-867 item 5: each peer's run
    // was counted alone, so the node held as many times the bound as it had peers). The
    // run that would take it past the bound is let go; no fault of its peer.
    head.held += msg.headers.length * 128;
    if (this.syncHeld > this.limits.syncBufferBytes) {
      this.onEvent({ type: 'sync', key: peer.key, ok: false, reason: 'sync_too_large', mode: s.mode, height: this.node.height });
      return this.#raceOut(peer);
    }
    if (msg.headers.length === this.limits.maxHeaders) return this.#askHeaders(peer, [{ height: head.run.tip.height, id: head.run.tip.id }]);
    // A peer that named more work than this node has, and has no header to show for it.
    // (Unless the node came to that work another way while it asked.)
    if (head.run.length === 0) return this.#raceOut(peer, this.node.work >= head.claimed ? null : 'work_not_delivered');
    // The run is whole. With less work than the peer named it is no honest answer (a chain
    // only gains work): the peer is hung up on, and no block of the run is asked for.
    head.work = head.base + head.run.work;
    if (head.work < head.claimed) return this.#raceOut(peer, this.node.work >= head.claimed ? null : 'work_not_delivered');
    head.done = true;
    return s.phase === 'blocks' ? this.#heavier(peer, head) : this.#choose();
  }

  // A whole run came while the blocks of another are being taken. With more work, it is
  // the run the sync follows from here: the same chain further (what has come and what is
  // asked stays as it is), or another chain (the blocks begin again with it). With no more
  // work, its peer may bring blocks where its run is the chain followed (#pump).
  #heavier(peer, head) {
    const s = this.sync;
    if (head.work <= s.work) return this.#pump();
    const last = s.run.length - 1;
    if (head.fork !== s.fork || head.run.length <= last || !head.run.chain[last].id.equals(s.run.chain[last].id)) return this.#lead(peer, head);
    head.led = true;
    Object.assign(s, { lead: peer, leadKey: peer.key, claimed: head.claimed, tip: head.tip, run: head.run, work: head.work });
    return this.#pump();
  }

  // No peer can bring the next block of the run the sync follows (its peers went, or have
  // the blocks no more). Another whole run the sync has, of a chain with more work than the
  // node's, is followed in its place: the heaviest not yet tried (each run is followed
  // once in a sync, so this comes to an end). With none, the sync ends.
  #fallBack() {
    const s = this.sync;
    let best = null;
    for (const [peer, head] of s.heads) {
      if (!head.done || head.led || peer.gone || head.work <= this.node.work) continue;
      if (best === null || head.work > best.head.work || (head.work === best.head.work && peer.outbound && !best.peer.outbound)) best = { peer, head };
    }
    return best === null || s.whole ? this.#syncEnd() : this.#lead(best.peer, best.head);
  }

  // The sync follows this run of headers: its chain is the one whose blocks are asked for.
  // The other runs asked for are still read as they come.
  #lead(peer, head) {
    const s = this.sync;
    // (The node moved under the run since its first header was checked: begin afresh.)
    if (head.fork > this.node.height || !head.run.base.id.equals(this.#idAt(head.fork))) return this.#syncEnd();
    head.led = true;
    Object.assign(s, { phase: 'blocks', lead: peer, leadKey: peer.key, claimed: head.claimed, tip: head.tip, run: head.run, fork: head.fork, work: head.work });
    Object.assign(s, { held: 0, next: 0, front: 0, have: new Map(), bytes: 0, asks: new Map(), back: [], top: 0, on: new Map() });
    // How the chain is taken: on from the tip, as a branch the node may go over to, or (a
    // fork below what the node can go back to) whole, in place of its own.
    const depth = this.node.height - s.fork;
    s.mode = depth === 0 ? 'extend' : !s.whole && this.node.index.has(hex(this.#idAt(s.fork))) && depth <= REORG_MAX_DEPTH ? 'branch' : 'replace';
    if (s.mode === 'replace' && s.fork !== 0) return this.#whole();
    return this.#pump();
  }

  // Only a chain from genesis can take the place of the node's own: ask the peer whose
  // headers these are for all of it. (What other peers are still sending of the blocks
  // asked before is not read.)
  #whole() {
    const s = this.sync;
    const peer = s.lead;
    if (!peer || peer.gone || peer.asked) return this.#syncEnd();
    Object.assign(s, { phase: 'headers', open: false, whole: true, mode: 'replace', lead: null, asks: new Map(), have: new Map(), held: 0, back: [] });
    // (The other runs are of no use to a chain taken whole from one peer.)
    s.heads.clear();
    const locator = [{ height: 0, id: this.node.genesis.id }];
    s.heads.set(peer, { claimed: s.claimed, tip: s.tip, run: null, fork: null, held: 0, base: 0n, work: 0n, done: false, led: false, locator });
    return this.#askHeaders(peer, locator);
  }

  // The sync is over. Where it ended with the node still short of the work named, the peer
  // whose headers it followed (when not at fault) and the peers that had not what they were
  // asked for are left alone until their tips move.
  #syncEnd(fault = null) {
    const s = this.sync;
    this.sync = null;
    if (this.node.work < s.claimed) {
      if (s.lead && !fault) s.lead.stuck = s.tip;
      for (const p of s.out) if (!p.gone) p.stuck = hex(p.tip.id);
    }
    if (fault && s.lead) this.#fault(s.lead, fault);
    return this.#consider();
  }

  // A stretch of the run's blocks is asked of this peer no more: what is left of it is
  // asked again, of whoever is free.
  #unask(peer) {
    const s = this.sync;
    const a = s?.asks.get(peer);
    if (!a) return false;
    s.asks.delete(peer);
    if (a.at <= a.hi) s.back.push([a.at, a.hi]);
    return true;
  }

  // Ask for blocks: every peer that is on the chain and is asked nothing now, for a stretch.
  #pump() {
    const s = this.sync;
    const total = s.run.length;
    const { maxBlocksAsk, askBytes, syncAheadBytes } = this.limits;
    // Who is on this chain: the peer whose headers these are, to the end; a peer whose own
    // whole run of headers is this chain as far as the shorter of the two goes, to there; a
    // peer whose named tip is one of them, to there (and still, when its tip has moved on
    // since). What any of them sends is checked against these headers all the same.
    for (const p of this.peers) {
      // (Not a peer that had not what it was asked for, in this sync or in one before,
      // while its tip is the same.)
      if (!p.hello || p.gone || s.out.has(p) || !p.tip.id || p.stuck === hex(p.tip.id)) continue;
      const i = p.tip.height - s.fork - 1;
      const head = s.heads.get(p);
      const both = head?.done && head.fork === s.fork ? Math.min(head.run.length, total) - 1 : -1;
      if (p === s.lead) s.on.set(p, total - 1);
      else if (both >= 0 && head.run.chain[both].id.equals(s.run.chain[both].id)) s.on.set(p, Math.max(s.on.get(p) ?? -1, both));
      else if (i >= 0 && i < total && s.run.chain[i].id.equals(p.tip.id)) s.on.set(p, Math.max(s.on.get(p) ?? -1, i));
    }
    if (s.mode !== 'replace') s.front = s.next;
    while (s.have.has(s.front)) s.front += 1;
    const can = [...s.on.keys()].filter((p) => !p.gone && !s.out.has(p) && s.on.get(p) >= s.front);
    const free = can.filter((p) => !p.asked).sort((a, b) => this.#dialledFirst(a, b) || Number(b === s.lead) - Number(a === s.lead));
    let wait = null;
    for (const p of free) {
      // A peer that has given this sync nothing yet enters it only with time for a check
      // (what it sends that does not hold is charged to it: #failed).
      if (!s.entered.has(p) && this.#checkTimeLeft(p) === null) {
        const ms = this.#checkWait(p);
        wait = wait === null ? ms : Math.min(wait, ms);
        continue;
      }
      const last = s.on.get(p);
      let range = null;
      // What was asked before and did not come.
      s.back.sort((x, y) => x[0] - y[0]);
      for (let k = 0; k < s.back.length && range === null; k++) {
        const b = s.back[k];
        while (b[0] <= b[1] && (b[0] < s.next || s.have.has(b[0]))) b[0] += 1;
        if (b[0] > b[1]) {
          s.back.splice(k, 1);
          k -= 1;
        } else if (b[0] <= last) {
          range = [b[0], Math.min(b[1], last, b[0] + maxBlocksAsk - 1)];
          b[0] = range[1] + 1;
        }
      }
      // What was never asked: the next stretch, while no more waits its turn than may. (The
      // stretch the node needs next is always asked for.)
      if (range === null && s.top < total && s.top <= last && (s.top === s.front || s.bytes + s.asks.size * askBytes <= syncAheadBytes)) {
        range = [s.top, Math.min(s.top + maxBlocksAsk - 1, total - 1, last)];
        s.top = range[1] + 1;
      }
      // Nothing new: what another peer has not finished. Of those stretches, the one that
      // fewest peers were asked for a second time, and of those the one asked the longest
      // ago. Whichever peer brings a block first, it is taken. The same block is waited
      // for from `syncSameAsk` peers (C-867 item 7: every free peer was asked, so a node
      // with many peers asked for the same bytes as many times over). So that no such
      // number of peers holds a sync up, when none of them has brought a whole piece or
      // block for `syncSwapMs`, one more peer is asked as well, and none gives its place
      // up for that: `syncSameMost` at most. (C-884 item 1. Before, any byte was new
      // time, so three peers that sent a byte now and then held a stretch for good; and
      // before that a peer in the middle of a long block lost its place to the clock.)
      // With that many, and still no piece, the one that brought least gives its place to
      // the new peer. A peer gives its place up by being told to end its answer
      // (`cancel`), never by being hung up on, and may be asked again when it has.
      if (range === null) {
        const now = this.now();
        for (const slow of [...s.asks.values()].filter((a) => a.at <= last).sort((x, y) => x.again - y.again || x.seq - y.seq)) {
          let lo = slow.at;
          while (lo <= slow.hi && (lo < s.next || s.have.has(lo))) lo += 1;
          if (lo > Math.min(slow.hi, last)) continue;
          const same = [...s.asks].filter(([, a]) => a.at <= lo && lo <= a.hi);
          if (same.length >= this.limits.syncSameAsk) {
            const left = Math.max(...same.map(([, a]) => a.moved)) + this.limits.syncSwapMs - now;
            if (left > 0) {
              // A stretch that is slow beside what other peers bring (the one the node
              // needs next, or one it will need): this peer is asked as well without the
              // wait, six at most; no one gives its place up for that (C-894 item 8;
              // #syncSlow).
              const few = same.length < this.limits.syncSameMost;
              let slowIn = few ? this.#syncSlow(same, now) : null;
              // With no pace to measure by: no whole block from any of them for
              // `syncWholeTimes` the wait, counted from when the last of them was
              // asked or brought a block. Their pieces do not put that off: what is in
              // a piece of a message that is not whole cannot be checked, and a peer
              // that sent junk a piece at a time kept the stretch for as long as a
              // whole message is (C-897 item 2).
              if (few && slowIn === null) slowIn = Math.max(0, Math.max(...same.map(([, a]) => a.mark)) + this.limits.syncWholeTimes * this.limits.syncSwapMs - now);
              if (slowIn !== 0) {
                const ms = slowIn === null ? left : Math.min(left, slowIn);
                wait = wait === null ? ms : Math.min(wait, ms);
                continue;
              }
            } else if (same.length >= this.limits.syncSameMost) this.#syncCancel(this.#syncLeast(same));
          }
          slow.again += 1;
          range = [lo, Math.min(slow.hi, last)];
          break;
        }
      }
      if (range === null) continue;
      s.entered.add(p);
      const [lo, hi] = range;
      s.seq += 1;
      s.asks.set(p, { lo, hi, at: lo, seq: s.seq, again: 0, moved: this.now(), heard: this.now(), got: 0, mark: this.now(), part: 0 });
      const from = s.fork + lo + 1;
      this.#send(p, { t: T.getBlocks, from, count: hi - lo + 1, bytes: askBytes });
      this.#expect(p, 'block', { from, left: hi - lo + 1, bytes: askBytes });
    }
    // No peer is asked, and none that could be is there: the sync goes on with another run
    // it has, or ends where it is.
    if (s.asks.size === 0 && (can.length === 0 || (free.length > 0 && wait === null))) return this.#fallBack();
    this.#lookAgain(wait);
    return undefined;
  }

  #onGetBlocks(peer, msg) {
    if (msg.count < 1) return this.#fault(peer, 'shape');
    return this.#serve(peer, this.#blocksFor(msg), T.getBlocks);
  }

  // The blocks a peer asked for, each read from the store only when it is its turn to be
  // sent: up to the count, and no further than the block that reaches the bytes asked for.
  // A block that is not there, or that no longer builds on the one sent before it (the chain
  // moved meanwhile), ends the answer with `gone`.
  *#blocksFor({ from, count, bytes: budget }) {
    let sent = 0;
    let last = null;
    for (let h = from; h < from + count; h++) {
      const header = h >= 1 && h <= this.node.height ? this.node.headers(h, h)[0] : null;
      if (header === null || (last !== null && !header.subarray(4, 52).equals(last))) {
        yield null;
        return;
      }
      last = headerId(header);
      const id = last;
      // (Made again for a piece in the middle, it is this block still, or it is gone.)
      const make = () => (h <= this.node.height && this.#idAt(h).equals(id) ? peerFrame(peerSay.block(h, this.node.serve(h))) : false);
      const most = () => {
        if (h > this.node.height) return 0;
        const { shares, txs, bytes, next, seats } = this.node.sizes(h);
        return peerBlockMost(shares, txs, bytes, next, seats);
      };
      sent += yield Object.assign(make, { most, key: `block:${h}:${hex(id)}` });
      if (sent >= budget) return;
    }
  }

  // The peer no longer has what was asked (its chain moved): no fault, the asking ends. In
  // a sync the peer is asked no more, and another is asked for what it had not.
  #onGone(peer) {
    if (!peer.asked || (peer.asked.kind !== 'block' && peer.asked.kind !== 'parts' && peer.asked.kind !== 'named' && peer.asked.kind !== 'held')) return this.#fault(peer, 'unasked_gone');
    this.#answered(peer);
    peer.pending = null;
    if (!this.#unask(peer)) return this.#consider();
    this.sync.out.add(peer);
    return this.#syncOn();
  }

  // A whole piece of a block this peer was asked for in a sync has come, and has passed
  // the checks a piece has. That is something a peer has brought (C-884 item 1: not
  // bytes of a frame that is not whole, which cost a peer nothing to send for ever): its
  // place has new time, and it counts when the one that brought least is looked for. No
  // other peer gives its place up for it: what is in a piece cannot be checked until its
  // message is whole, and a piece of junk costs its sender nothing either (C-894 item 7:
  // before, the first piece of any message made the others give their places up, so a
  // peer that sent junk in whole pieces put honest peers out of a stretch; and the last
  // piece counted before the message it made was looked at).
  #syncPiece(a, bytes = 0) {
    a.moved = this.now();
    a.got += 1;
    a.part += bytes;
  }

  // Is the stretch these peers are asked for slow beside what other peers bring (C-894
  // item 8)? Owner: "sync peers should not stall". Before, a peer kept a stretch to
  // itself and two others for as long as one of them brought a piece every 5 seconds: a
  // megabyte in 5 seconds at best, whatever the node's other peers could do, so three
  // peers held a new node's sync to a crawl. The measure is what a peer brought: for a
  // peer of the stretch, the bytes of whole pieces since its last whole block (or since
  // it was asked), over that time; for the others, the bytes of the blocks of each that
  // this node took into its chain, over the time they took to come, the best of them.
  // (Only blocks that held: C-897 item 2. A block that had only come whole, and was
  // not checked yet or never would hold, was counted, so a peer that sent blocks no
  // honest node sends, as fast as its line went, set the pace the others were
  // measured by.) Returns 0 when
  // every peer of the stretch is under one part in `syncSlowTimes` of that; the ms until
  // that can be said, when one of them has had less than `syncPaceMs`, or until it is
  // looked at again, when it is not slow now; null when this node has taken no block of
  // another peer's to measure by.
  #syncSlow(same, now) {
    const { syncSlowTimes, syncPaceMs } = this.limits;
    let best = 0;
    for (const p of this.peers) {
      if (p.pace.bytes > 0 && !same.some(([q]) => q === p)) best = Math.max(best, p.pace.bytes / Math.max(1, p.pace.ms));
    }
    if (best === 0) return null;
    const least = Math.min(...same.map(([, a]) => now - a.mark));
    if (least < syncPaceMs) return syncPaceMs - least;
    return same.every(([, a]) => a.part / (now - a.mark) * syncSlowTimes < best) ? 0 : syncPaceMs;
  }

  // A whole block this peer was asked for in a sync has come (`i`: which block of the
  // run), a message that held as one. When more peers than `syncSameAsk` are waited for
  // that block, because none had brought anything (#pump), the others that brought
  // least give their places up now, and only now: one has brought a block.
  #syncMoved(peer, a, i) {
    const s = this.sync;
    this.#syncPiece(a);
    const others = [...s.asks].filter(([p, x]) => p !== peer && x.at <= i && i <= x.hi);
    while (others.length >= this.limits.syncSameAsk) {
      const least = this.#syncLeast(others);
      others.splice(others.findIndex(([p]) => p === least), 1);
      this.#syncCancel(least);
    }
  }

  // Of peers asked for the same blocks, the one that has brought least: the fewest whole
  // pieces and blocks, and of those the one from which no part of a frame that is not
  // whole yet has come for the longest (the stillest), and of those the one asked first
  // (they are held in the order they were asked).
  #syncLeast(same) {
    return same.reduce((x, y) => ((y[1].got - x[1].got || y[1].heard - x[1].heard) < 0 ? y : x))[0];
  }

  // A peer gives its place in a sync up: it is told to end its answer, so that what it
  // would still send, up to all the bytes asked for, does not come (C-883 item 8). It is
  // not hung up on, nothing is held against it, and when its answer has ended (`gone`, or
  // its last block) it may be asked again.
  #syncCancel(peer) {
    this.sync.asks.delete(peer);
    this.#send(peer, { t: T.cancel });
  }

  // A peer of the sync is asked no more: take what waits, and ask the others.
  #syncOn() {
    return this.sync.phase === 'headers' ? this.#race() : this.#take();
  }

  #onBlock(peer, msg, size) {
    if (peer.asked?.kind !== 'block' || msg.height !== peer.asked.from) return this.#fault(peer, 'unasked_block');
    return this.#blockCame(peer, size, { coinbase: msg.coinbase, template: msg.template, shares: msg.shares, seats: msg.seats, next: msg.next, body: msg.body });
  }

  // The next block of what this peer was asked for has come: `served`, or null when it had
  // no room and was not kept (#letGo).
  #blockCame(peer, size, served) {
    const asked = peer.asked;
    asked.from += 1;
    asked.left -= 1;
    asked.bytes -= size;
    // More blocks of this answer are to come: the next has its own time.
    const more = asked.left > 0 && asked.bytes > 0;
    if (more) this.#within(peer, this.limits.requestMs);
    else this.#answered(peer);
    const s = this.sync;
    const a = s?.asks.get(peer);
    // Blocks the node waits for no more (the sync they were asked in is over): not kept.
    if (!a) return more ? undefined : this.#consider();
    const i = a.at;
    // (A block that had no room and was not kept is a piece brought, no more: no other
    // peer gives its place up for it.)
    if (served === null) this.#syncPiece(a);
    else this.#syncMoved(peer, a, i);
    // (How long the block took to come: counted to its peer's pace when it has held, #take.)
    const ms = this.now() - a.mark;
    a.mark = this.now();
    a.part = 0;
    a.at += 1;
    if (served === null) s.back.push([i, i]);
    else if (i >= s.next && !s.have.has(i)) {
      s.have.set(i, { served, size, peer, ms });
      if (s.mode === 'replace') {
        s.held += size;
        // (A chain taken in place of the node's own is taken from the one peer whose run
        // it is: the sync holds no other run then.)
        if (this.syncHeld > this.limits.syncBufferBytes) {
          // More than this node will hold for one sync: it ends, and no peer is at fault.
          this.onEvent({ type: 'sync', key: s.leadKey, ok: false, reason: 'sync_too_large', mode: s.mode, height: this.node.height });
          return this.#syncEnd();
        }
      } else s.bytes += size;
    }
    if (!more) this.#unask(peer);
    // Blocks are taken a stretch at a time (a node that takes blocks keeps its state as it
    // was until they have held, and that is not done for each block): when a peer has
    // brought what it was asked for, or as many wait in order as one stretch is, or the last.
    if (more && s.mode !== 'replace') {
      let n = 0;
      while (s.have.has(s.next + n)) n += 1;
      if (n < this.limits.maxBlocksAsk && s.next + n < s.run.length) return undefined;
    }
    return this.#take();
  }

  // Blocks this node took into its chain: what their peer brings blocks at (#syncSlow).
  #syncPaced(taken) {
    for (const { peer, size, ms } of taken) {
      peer.pace.bytes += size;
      peer.pace.ms += ms;
    }
  }

  // Take the blocks that have come, in their order.
  #take() {
    const s = this.sync;
    const total = s.run.length;
    if (s.mode === 'replace') {
      while (s.have.has(s.front)) s.front += 1;
      if (s.front < total) return this.#pump();
      const from = this.now();
      const r = this.node.syncChain(s.run, (height) => s.have.get(height - 1).served);
      if (r.ok) {
        this.#syncPaced([...s.have.values()]);
        // The chain's top block, from the peer that gave it: what it names and this node
        // lacks is asked of that peer (#askNamed).
        const top = s.have.get(total - 1);
        this.#askNamed(top.peer, { header: s.run.headers[total - 1], next: top.served.next });
      }
      return this.#synced(r, r.ok ? null : s.have.get(r.height - 1)?.peer ?? null, this.now() - from);
    }
    // (The last block taken, its header and list, and the peer that gave it.)
    let last = null;
    while (s.have.has(s.next)) {
      const first = s.have.get(s.next);
      // The blocks next in order that one peer gave are taken together, all or none: what
      // does not hold is that peer's, and what another gave is not checked twice for it.
      const unit = [];
      for (let j = s.next; s.have.get(j)?.peer === first.peer && (s.mode === 'extend' || unit.length === 0); j++) unit.push(s.have.get(j));
      const from = this.now();
      let r = { ok: true };
      if (s.mode === 'extend') {
        // The node moved while it was asking (a block came another way): start again.
        if (this.node.height !== s.fork + s.next) return this.#syncEnd();
        const start = this.node.height;
        r = this.node.syncChain(s.run, (height) => unit[height - start - 1].served, { take: unit.length, skip: s.next });
      } else {
        // A branch: each block whole, to the node's own fork choice. A peer that keeps
        // these blocks without their proofs: they cannot be held as a branch, only taken
        // with the whole chain, in place of the node's own.
        const { served } = first;
        if (served.body.proofRoot !== undefined) return this.#whole();
        let block = null;
        try {
          block = { header: s.run.headers[s.next], coinbase: served.coinbase, template: served.template, shares: served.shares, seats: served.seats, txs: blockTxs(served.body, this.node.proofFromWire), next: served.next };
        } catch (e) {
          r = { ok: false, reason: `malformed:${e.message}` };
        }
        if (block) {
          const taken = this.node.acceptBlock(block);
          if (!taken.ok && taken.reason !== 'block_known') r = taken;
        }
      }
      for (let j = s.next; j < s.next + unit.length; j++) {
        s.bytes -= s.have.get(j).size;
        s.have.delete(j);
      }
      if (!r.ok) return this.#failed(r, first.peer, this.now() - from, [s.next, s.next + unit.length - 1]);
      this.#syncPaced(unit);
      s.next += unit.length;
      const end = s.next - 1;
      last = { peer: first.peer, block: { header: s.run.headers[end], next: unit.at(-1).served.next } };
    }
    if (s.next === total) {
      // The run's last block, from the peer that gave it (taken whole into a branch, or with
      // the chain it extends): what it names and this node lacks is asked of that peer
      // (#askNamed: only where it is the tip now). Not in the middle of a sync, whose peers
      // are asked for its blocks.
      if (last) this.#askNamed(last.peer, last.block);
      return this.#synced({ ok: true }, null, 0);
    }
    return this.#pump();
  }

  // Blocks a peer gave did not hold. Blocks no honest node sends for these headers: the peer
  // is hung up on, the time their check took is charged to its connection (so that the next
  // connection begins with that much to make up, #checkCost), and the blocks are asked of
  // another. Anything else (a race, or what this node cannot judge now) ends the sync, and
  // no one is at fault.
  #failed(r, giver, took, range) {
    const s = this.sync;
    this.onEvent({ type: 'sync', key: giver.key, ok: false, reason: r.reason, mode: s.mode, height: this.node.height });
    if (!blockFault(r.reason)) {
      // A block a peer pruned since the sync began. The time its check took is charged to the
      // peer all the same, and it is asked nothing more until its tip moves: the peer whose
      // headers these are, from the tip they were given for (#syncEnd), so that it is asked
      // again at once when it has already moved on; any other, from the tip it names now. A
      // peer that sends this with its tip where it was is so left alone, and cannot hold a
      // sync up by sending it again and again.
      if (r.reason === 'proofs_pruned_early') {
        this.#charge(giver, null, took);
        // From a peer whose headers these are not, the sync does not end: the peer whose
        // headers they are did nothing, and may hold the block whole. The block is asked of
        // another, and this peer of no more in this sync (as if it had said `gone`).
        if (giver !== s.lead) {
          s.back.push(range);
          s.out.add(giver);
          this.#unask(giver);
          return this.#pump();
        }
      }
      this.#announce();
      return this.#syncEnd();
    }
    s.back.push(range);
    s.out.add(giver);
    this.#unask(giver);
    this.#charge(giver, null, took);
    // A block that is not the block of its header, from a peer whose headers these are not:
    // an honest peer whose chain moved after it was known to be on this one sends that (a
    // node is asked for blocks by their heights). It is as if it had said `gone`: asked no
    // more in this sync, and not hung up on. The peer whose own headers these are answers
    // for them.
    if (giver !== s.lead && r.reason === 'share_coinbase') return this.#pump();
    if (s.lead === giver) s.lead = null;
    this.#fault(giver, `sync:${r.reason}`);
    // (Hanging up may have ended the sync already: the peer was the last one on the chain.)
    return this.sync === s ? this.#pump() : undefined;
  }

  // The last of the run's blocks was taken, or a chain taken whole did not hold.
  #synced(r, giver, took) {
    const s = this.sync;
    this.onEvent({ type: 'sync', key: giver?.key ?? s.leadKey, ok: r.ok, reason: r.reason, mode: s.mode, height: this.node.height });
    this.#announce();
    if (!r.ok) {
      if (r.reason === 'sync_not_heavier') return this.#syncEnd('work_not_delivered');
      if (giver && blockFault(r.reason)) {
        this.#charge(giver, null, took);
        if (giver !== s.lead) {
          this.#fault(giver, `sync:${r.reason}`);
          return this.sync === s ? this.#syncEnd() : undefined;
        }
        return this.#syncEnd(`sync:${r.reason}`);
      }
      return this.#syncEnd();
    }
    // Every block held up, and the node still has less work than the peer named.
    if (this.node.work < s.claimed) return this.#syncEnd('work_not_delivered');
    return this.#syncEnd();
  }

  // ---- blocks in short form ----------------------------------------------------------------

  // A block of this node's own miner: taken by the node, then told to every peer.
  acceptBlock(block) {
    const r = this.node.acceptBlock(block);
    if (r.ok) this.#tell(block, null, r);
    return r;
  }

  #shortOf(tx) {
    let id = this.shortIds.get(tx);
    if (!id) {
      id = wireId(blockBody([tx], this.node.proofWire).items[0]);
      this.shortIds.set(tx, id);
    }
    return id;
  }

  // Tell a block the node took to the peers that do not have it: in short form when it is the
  // node's new tip, else (the node went over to another branch) as the tip it led to.
  #tell(block, from, r) {
    if (r.side) return undefined;
    if (r.reorg) return this.#announce();
    const id = hex(headerId(block.header));
    const msg = shortBlock(block, this.node.proofWire, this.node.height, this.node.work);
    for (const p of this.peers) {
      if (!p.hello || p === from || p.known.has(id)) continue;
      p.known.add(id);
      this.#send(p, msg, true);
    }
    return undefined;
  }

  #onCompact(peer, msg) {
    let id;
    try {
      id = headerId(msg.header);
    } catch {
      // Bytes of a header's length that are no header.
      return this.#fault(peer, 'shape');
    }
    peer.known.add(hex(id));
    peer.tip = { id, height: msg.height, work: msg.work };
    // One thing at a time with each peer: what is passed over now is caught up by a sync.
    if (peer.pending || peer.asked) return undefined;
    // The header's work is checked from this peer's time. With none left the block is not
    // read; the tip it names is kept (above), and the node asks for the chain when the peer
    // has time again (#consider).
    // A connection has a small part of its time for this check alone ('head'), so that a
    // peer whose shares took all the rest still has its block read; past that, the time
    // for its other checks, or what is spare.
    this.#checkPart(peer);
    const left = peer.headTime.ms >= 0 ? 'head' : this.#checkTimeLeft(peer);
    if (left === null) {
      this.#unread(peer, 'compact');
      return this.#consider();
    }
    return this.#compactIn(peer, msg, id, left);
  }

  #compactIn(peer, msg, id, left) {
    // (The header's hash is the check a peer can ask for with nothing: it is what is
    // timed. A block behind a header that shows its work cost its sender that work.)
    const head = this.#timed(peer, left, () => this.node.checkHeader(msg.header));
    if (!head.ok) {
      // A block on a chain this node is not on: its sender may have more work to show.
      // So may one this node cannot judge just now: it is left to a sync, like every short
      // form the node does not act on.
      if (head.reason === 'block_orphan') return this.#consider();
      return blockFault(head.reason) ? this.#fault(peer, `block:${head.reason}`) : this.#consider();
    }
    if (head.known) return undefined;
    // The coinbase and the template are the ones the header names, before anything is asked
    // for by them: the template says how many bytes the block's transactions are.
    const named = this.node.templateFault(msg.header, msg.coinbase, msg.template);
    if (named !== null) return blockFault(named) ? this.#fault(peer, `block:${named}`) : this.#consider();
    // Put the block together from what this node holds in the open: its mempool and its share
    // pool. Never from anything still in its stem phase.
    const byShort = new Map(this.node.mempool.entries.map((e) => [this.#shortOf(e.tx), e.tx]));
    // A block commits the shares its parent seated: a node at that parent holds them whole.
    // The shares it seats for the next block come by id as well (C-1005, SY-28 A item 7), and
    // are looked for in the same places: most were told on their own, and are in the pool.
    const seated = new Map(this.node.seatList().map((w) => [hex(headerId(w.header)), w]));
    const held = (sid) => this.node.shares.get(sid) ?? seated.get(hex(sid)) ?? null;
    peer.pending = { id, msg, txs: msg.txs.map((short) => byShort.get(hex(short)) ?? null), shares: msg.shares.map(held), seats: msg.seats.map(held), asked: 0 };
    return this.#assemble(peer);
  }

  #assemble(peer) {
    const p = peer.pending;
    const want = { shares: [], seats: [], txs: [] };
    p.shares.forEach((s, i) => { if (s === null) want.shares.push(i); });
    p.seats.forEach((s, i) => { if (s === null) want.seats.push(i); });
    p.txs.forEach((tx, i) => { if (tx === null) want.txs.push(i); });
    if (want.shares.length || want.seats.length || want.txs.length) {
      // How long the answer may be: the header says how many bytes the block's transactions
      // are (its template, checked against it in #onCompact), and the node knows those it
      // holds. With no room for that much, the parts are not asked for: the block is left to
      // a sync, and the peer is not at fault.
      const held = blockBytes(p.txs.filter((tx) => tx !== null), this.node.ledger.proofBytes) ?? 0;
      // (The template counts the digests of the block's list too, C-1003: they are not parts.)
      // (A seat, like a share, is not counted in those bytes: each is at most a share's longest.)
      const most = peerPartsMost(want.shares.length, want.txs.length, Math.max(0, Number(p.msg.template.bytes) - NEXT_DIGEST_BYTES * p.msg.next.length - held), want.seats.length);
      // (Room for its first piece, that is: what comes is counted as it comes, #joinPlace.)
      if (this.joinRoom.place(peer.join, Math.min(most, this.limits.chunkBytes), this.#greeted()) === null) {
        peer.pending = null;
        return this.#consider();
      }
      this.#send(peer, peerSay.getParts(p.id, want.shares, want.txs, want.seats));
      this.#expect(peer, 'parts', { want, most });
      return undefined;
    }
    peer.pending = null;
    const block = { header: p.msg.header, coinbase: p.msg.coinbase, template: p.msg.template, shares: p.shares, seats: p.seats, txs: p.txs, next: p.msg.next };
    const r = this.node.acceptBlock(block);
    this.onEvent({ type: 'block', key: peer.key, ok: r.ok, reason: r.reason, asked: p.asked });
    if (r.ok) {
      this.#tell(block, peer, r);
      this.#askNamed(peer, block);
    } else if (blockFault(r.reason)) return this.#fault(peer, `block:${r.reason}`);
    return this.#consider();
  }

  // The answer is made when its turn comes, and the block is read then: while it waits behind
  // another answer nothing of the block is held for it.
  #onGetParts(peer, msg) {
    return this.#serve(peer, this.#partsFor(peer, msg), T.getParts);
  }

  *#partsFor(peer, msg) {
    // How long the answer may be: by the block's head, for the places asked for. (A block
    // this node has not is answered with `gone`, which is of no length to speak of.)
    const most = () => {
      const height = this.node.index.get(hex(msg.id));
      if (height === undefined || height < 1) return 0;
      const { bytes } = this.node.sizes(height);
      return peerPartsMost(msg.shares.length, msg.txs.length, bytes, msg.seats.length);
    };
    const places = createHash('sha256').update(peerFrame({ shares: msg.shares, seats: msg.seats, ['txs']: msg.txs })).digest('hex');
    yield Object.assign(() => this.#partsOf(peer, msg), { most, key: `parts:${hex(msg.id)}:${places}` });
  }

  #partsOf(peer, msg) {
    const height = this.node.index.get(hex(msg.id));
    const block = height === undefined || height < 1 ? null : this.node.block(height);
    if (block === null || block.body.proofRoot !== undefined) return false;
    // The places asked for are each asked once and in order (the message's shape), so the
    // answer is no longer than the block. A place the block has not is no honest asking:
    // the asker has the block's short form, from this node, and that names every place.
    if (msg.shares.some((i) => i >= block.shares.length) || msg.seats.some((i) => i >= block.seats.length) || msg.txs.some((i) => i >= block.body.items.length)) {
      this.#fault(peer, 'shape');
      return null;
    }
    // Its size is known before it is made: one longer than a message may be is not made.
    const answer = bare(peerSay.parts(msg.id, msg.shares.map((i) => block.shares[i]), msg.txs.map((i) => block.body.items[i]), msg.seats.map((i) => block.seats[i])));
    return wireSize(answer) > this.limits.maxMessage ? false : wireEncode(answer);
  }

  #onParts(peer, msg) {
    const p = peer.pending;
    const want = peer.asked?.kind === 'parts' ? peer.asked.want : null;
    if (!p || !want || !msg.id.equals(p.id) || msg.shares.length !== want.shares.length || msg.seats.length !== want.seats.length || msg.txs.length !== want.txs.length) return this.#fault(peer, 'unasked_parts');
    this.#answered(peer);
    p.asked += want.shares.length + want.seats.length + want.txs.length;
    try {
      want.shares.forEach((at, i) => {
        if (!headerId(msg.shares[i].header).equals(p.msg.shares[at])) throw new Error('part');
        p.shares[at] = msg.shares[i];
      });
      want.seats.forEach((at, i) => {
        if (!headerId(msg.seats[i].header).equals(p.msg.seats[at])) throw new Error('part');
        p.seats[at] = msg.seats[i];
      });
      want.txs.forEach((at, i) => {
        if (!peerId(msg.txs[i]).equals(p.msg.txs[at])) throw new Error('part');
        [p.txs[at]] = blockTxs({ items: [msg.txs[i]] }, this.node.proofFromWire);
      });
    } catch {
      return this.#fault(peer, 'parts');
    }
    return this.#assemble(peer);
  }

  // ---- the transactions a block names, by digest (R163, C-1003) ----------------------------
  //
  // A block names the transactions the next may hold a part of (its `next` list, by digest).
  // A node that took a block from a peer (in short form, whole, or as the last of a run of a
  // sync), and has it as its tip, asks that peer for those it does not hold in its mempool, by
  // their places in the list: what the block's sender holds in the open it gives, and what it
  // lacks it leaves out. What comes is taken as a transaction told in the open is (#openRead),
  // so the node's child can hold it. One thing at a time with each peer: a peer that is asked
  // something already is not asked, and nothing is put off for later. Nor is it asked with no
  // room for the answer's first piece. Not asking is never a fault of anyone's.
  // A transaction this node holds only on its stem counts as not held: it is asked for all
  // the same, as by a node that never saw it, so what this node asks shows nothing of what it
  // holds there (and the stem keeps no digests). The other side alike: a node answers only
  // from its mempool, never from its stem (#namedOf).
  // `block`: its header and its list ({ header, next }).
  #askNamed(peer, block) {
    if (peer.gone || !peer.hello || peer.asked || peer.pending || block.next.length === 0) return undefined;
    const id = headerId(block.header);
    if (this.node.height === 0 || !this.node.tip.id.equals(id)) return undefined;
    const held = new Set(this.node.mempool.entries.map((e) => e.id));
    const places = [];
    const want = [];
    block.next.forEach((d, i) => {
      const digest = hex(d);
      if (held.has(digest)) return;
      places.push(i);
      want.push(digest);
    });
    if (places.length === 0) return undefined;
    const most = peerNamedMost(places.length);
    if (this.joinRoom.place(peer.join, Math.min(most, this.limits.chunkBytes), this.#greeted()) === null) return undefined;
    this.#send(peer, peerSay.getNamed(id, places));
    this.#expect(peer, 'named', { want, id, most });
    return undefined;
  }

  // Answered when its turn comes, as parts are (#onGetParts).
  #onGetNamed(peer, msg) {
    return this.#serve(peer, this.#namedFor(peer, msg), T.getNamed);
  }

  *#namedFor(peer, msg) {
    const places = createHash('sha256').update(peerFrame({ places: msg.places })).digest('hex');
    // (What the answer holds is chosen once: an answer too long to be kept while its pieces
    // go is made again for each piece, and made of the mempool as it is then it could be
    // another answer, and the pieces of two are not one. PROT P1-1.)
    const chosen = { ids: null };
    yield Object.assign(() => this.#namedOf(peer, msg, chosen), { most: () => peerNamedMost(msg.places.length), key: `named:${hex(msg.id)}:${places}` });
  }

  // Of the places asked for, each transaction this node's mempool holds in the open (never
  // anything on its stem), in place order, as it goes on the wire; within what a fresh block
  // may count in all (peerNamedMost). A block this node has not: `gone`.
  #namedOf(peer, msg, chosen = { ids: null }) {
    const byId = new Map(this.node.mempool.entries.map((e) => [e.id, e]));
    if (chosen.ids === null) {
      const height = this.node.index.get(hex(msg.id));
      if (height === undefined || height < 1) return false;
      const { next } = this.node.store.head(height);
      // A place the list has not is no honest asking: the asker took the block from this node.
      if (msg.places.some((i) => i >= next.length)) {
        this.#fault(peer, 'shape');
        return null;
      }
      const ids = [];
      let bytes = 0;
      for (const i of msg.places) {
        const e = byId.get(hex(next[i]));
        if (e === undefined || bytes + e.bytes > MAX_FRESH_BLOCK_BYTES) continue;
        ids.push(e.id);
        bytes += e.bytes;
      }
      chosen.ids = ids;
    }
    const items = [];
    for (const id of chosen.ids) {
      const e = byId.get(id);
      // (One of them has left the mempool since: the answer is gone too.)
      if (e === undefined) return false;
      items.push(bare(blockBody([e.tx], this.node.proofWire).items[0]));
    }
    const answer = bare(peerSay.named(msg.id, items));
    return wireSize(answer) > this.limits.maxMessage ? false : wireEncode(answer);
  }

  // The answer: each transaction whole, and the one at a place asked for, in place order,
  // each place once (what the peer lacks it leaves out). Then each is taken as one told in
  // the open is.
  #onNamed(peer, msg) {
    const asked = peer.asked?.kind === 'named' ? peer.asked : null;
    if (!asked || !msg.id.equals(asked.id)) return this.#fault(peer, 'unasked_named');
    this.#answered(peer);
    const got = [];
    let at = 0;
    try {
      for (const wire of msg.txs) {
        const [value] = blockTxs({ items: [wire] }, this.node.proofFromWire);
        const digest = hex(itemDigest(value, this.node.ledger.book));
        while (at < asked.want.length && asked.want[at] !== digest) at += 1;
        if (at === asked.want.length) throw new Error('named');
        at += 1;
        got.push({ kind: 'tx', wire, value, id: wireId(wire) });
      }
    } catch {
      return this.#fault(peer, 'named');
    }
    for (const x of got) {
      if (peer.gone) break;
      this.#openRead(peer, x, true, true);
    }
    return this.#consider();
  }

  // ---- what a peer holds in the open, asked for when a link is new (C-1264) ------------------
  //
  // A transaction is told to the peers there are when it comes into the open, and the sender
  // of a block gives what the block names (above). Neither reaches a node that connects, or
  // comes back, after the telling and before a block names the transaction; and a node that
  // makes blocks names only what it holds. So a node asks a peer it dialled, when it is level
  // with it (the same tip), for what the peer holds in the open, and names the digests of what
  // it holds itself, the best of them by rate, as many as a list may name (and of what this
  // link has brought already). The answer is what the peer holds besides, best rate first, as
  // much as one frame holds (or one transaction alone, when that is longer): a short asking,
  // so what a sync or a block asks of the peer goes first between two. An answer with
  // something in it is asked after again, when the link has time for its checks
  // (#checkTimeLeft, as for a sync); an empty one ends it. A peer that is asked asks back, so
  // what the one that dialled holds goes the other way too. What comes is taken as a
  // transaction told in the open is.
  // Bounds: what a peer gives on one link, in all its answers, is no more bytes than a fresh
  // block may count, and an asking after its empty answer is a fault (held_twice); the asker
  // asks so many times at most on a link (limits.heldRounds), and an answer longer than one
  // frame with more than one transaction in it is a fault (held). The answer is chosen once
  // for its asking and made again only of the same transactions: an answer too long to be
  // kept while its pieces go is made for each piece (PROT P1-1). Never anything on a stem,
  // either way: the digests named and the answer are both of the mempool alone.
  #askHeld(peer) {
    if (this.closed || !this.limits.askHeld || peer.gone || !peer.hello || peer.heldDone || peer.asked || peer.pending) return undefined;
    if (!peer.outbound && !peer.heldOwed) return undefined;
    if (!peer.tip.id.equals(this.node.tip.id)) return undefined;
    // (No time left for the checks this link brings: asked when it has some.)
    if (this.#checkTimeLeft(peer) === null) return this.#lookAgain(this.#checkWait(peer));
    const most = peerHeldMost();
    if (this.joinRoom.place(peer.join, Math.min(most, this.limits.chunkBytes), this.#greeted()) === null) return undefined;
    const got = (peer.heldGot ??= new Set());
    const have = this.node.mempool.byRate().slice(0, MAX_NEXT_ITEMS).map((e) => e.id);
    const named = new Set(have);
    for (const d of got) {
      if (have.length === MAX_NEXT_ITEMS) break;
      if (!named.has(d)) {
        have.push(d);
        named.add(d);
      }
    }
    peer.heldRounds = (peer.heldRounds ?? 0) + 1;
    this.#send(peer, peerSay.getHeld(have.map((d) => Buffer.from(d, 'hex'))));
    this.#expect(peer, 'held', { have: named, most });
    return undefined;
  }

  // Answered when its turn comes, as parts are (#onGetParts).
  #onGetHeld(peer, msg) {
    const given = (peer.heldGiven ??= { bytes: 0, done: false });
    if (given.done) return this.#fault(peer, 'held_twice');
    peer.heldOwed = true;
    this.heldAsks = (this.heldAsks ?? 0) + 1;
    const key = `held:${this.heldAsks}`;
    const chosen = { ids: null };
    const wires = [Object.assign(() => this.#heldOf(chosen.ids ??= this.#heldPick(given, msg)), { most: () => peerHeldMost(), key })];
    const served = this.#serve(peer, wires[Symbol.iterator](), T.getHeld);
    this.#askHeld(peer);
    return served;
  }

  // What this node's mempool holds in the open (never anything on its stem) besides what the
  // asker names, best rate first: as much as one frame holds, or the first alone when it is
  // longer; and no more, with what this link was given before, than a fresh block may count.
  // Nothing: the link has been given all there is to give (an asking after that is a fault).
  #heldPick(given, msg) {
    const skip = new Set(msg.have.map(hex));
    const room = this.limits.chunkBytes - HELD_WRAP;
    const ids = [];
    let bytes = 0;
    let wire = 0;
    for (const e of this.node.mempool.byRate()) {
      if (skip.has(e.id)) continue;
      if (given.bytes + bytes + e.bytes > MAX_FRESH_BLOCK_BYTES) break;
      const size = e.bytes + ITEM_WRAP;
      if (ids.length > 0 && wire + size > room) break;
      ids.push(e.id);
      bytes += e.bytes;
      wire += size;
      if (wire > room) break;
    }
    given.bytes += bytes;
    if (ids.length === 0) given.done = true;
    return ids;
  }

  // The answer of these transactions, as it goes on the wire; gone (false) when one of them
  // is in the mempool no more.
  #heldOf(ids) {
    const byId = new Map(this.node.mempool.entries.map((e) => [e.id, e]));
    const items = [];
    for (const id of ids) {
      const e = byId.get(id);
      if (e === undefined) return false;
      items.push(bare(blockBody([e.tx], this.node.proofWire).items[0]));
    }
    const answer = bare(peerSay.held(items));
    return wireSize(answer) > this.limits.maxMessage ? false : wireEncode(answer);
  }

  // The answer: each transaction whole, none of them one the asking named, none twice, and
  // longer than one frame only when it is one transaction. Then each is taken as one told in
  // the open is. An empty answer ends the asking on this link.
  #onHeld(peer, msg, size) {
    const asked = peer.asked?.kind === 'held' ? peer.asked : null;
    if (!asked) return this.#fault(peer, 'unasked_held');
    this.#answered(peer);
    if (size > this.limits.chunkBytes && msg.txs.length > 1) return this.#fault(peer, 'held');
    const got = [];
    const seen = new Set();
    try {
      for (const wire of msg.txs) {
        const [value] = blockTxs({ items: [wire] }, this.node.proofFromWire);
        const digest = hex(itemDigest(value, this.node.ledger.book));
        if (asked.have.has(digest) || seen.has(digest)) throw new Error('held');
        seen.add(digest);
        got.push({ kind: 'tx', wire, value, id: wireId(wire) });
      }
    } catch {
      return this.#fault(peer, 'held');
    }
    const brought = (peer.heldGot ??= new Set());
    for (const d of seen) brought.add(d);
    if (got.length === 0 || peer.heldRounds >= this.limits.heldRounds) peer.heldDone = true;
    for (const x of got) {
      if (peer.gone) break;
      this.#openRead(peer, x, true, true);
    }
    return this.#consider();
  }

  // ---- transactions and shares: the stem, then the open -------------------------------------
  //
  // The rule of the current node (its Dandelion++ relay), kept as it is. Time is cut in epochs
  // of about ten minutes. For an epoch this node either passes on the stems it is given, or
  // (one epoch in five) opens them; what is its own always goes on the stem. A stem goes to one
  // of two peers this node dialled, each in a slot it keeps for the epoch; each peer it takes
  // stems from, and its own sends, use one slot for the whole epoch. Nothing on the wire counts
  // hops: a stem from the node that made it and a stem passed on are the same bytes. A stem not
  // seen in the open within its embargo (a random wait) is opened here.
  //
  // Under load (C-853 item 8): a peer may hand over only so many stems in a stretch of time; a
  // stem that spends what the mempool holds a spend of is refused before any proof is checked,
  // and one that spends what a held stem spends is checked and then not held; a stem refused
  // is not read again for a short while; a full pool makes room with the stems it was given
  // before its own; and held stems whose edge is gone go to another edge.

  // A transaction of this node's own wallet. It is checked, then starts its stem phase.
  submitTx(tx) {
    let it;
    try {
      it = bare(blockBody([tx], this.node.proofWire).items[0]);
    } catch (e) {
      return { ok: false, reason: `malformed:${e.message}` };
    }
    return this.#stemIn('tx', it, tx, null);
  }

  // A share of this node's own miner.
  submitShare(share) {
    if (!share || !share.coinbase) return { ok: false, reason: 'malformed:share' };
    const wire = bare(share);
    return this.#stemIn('share', wire, wire, null);
  }

  #check(kind, value) {
    if (this.node.halted) return { ok: false, reason: 'node_halted' };
    if (kind === 'tx') {
      const r = this.node.mempool.checkOffered(value);
      return r.ok ? { ok: true } : { ok: false, reason: r.reason };
    }
    // What the share pool holds is read where it is, not copied (a full pool shows some
    // 16,000 marks); the marks of the share itself are kept apart, and dropped.
    const own = new Set();
    const r = this.node.dag.checkShares([value], this.node.dag.tip.bits, { has: (m) => this.node.shares.marks.has(m), add: (m) => own.add(m) });
    return r.ok ? { ok: true } : { ok: false, reason: r.reason };
  }

  // A wait drawn from an exponential with this mean.
  #wait(meanMs, maxMs) {
    return meanMs <= 0 ? 0 : Math.min(maxMs, -Math.log(1 - Math.min(this.random(), 1 - 2 ** -48)) * meanMs);
  }

  #later(fn, ms) {
    const timer = this.timers.set(() => {
      this.waits.delete(timer);
      if (!this.closed) fn();
    }, ms);
    this.waits.add(timer);
    return timer;
  }

  #startEpoch() {
    if (this.epoch) this.timers.clear(this.epoch.timer);
    this.epoch = {
      opens: this.random() < this.limits.fluffProb,
      slots: new Array(this.limits.stemEdges).fill(null),
      self: Math.floor(this.random() * this.limits.stemEdges),
      routes: new Map(),
      timer: this.timers.set(() => {
        if (this.closed) return;
        this.#startEpoch();
        this.#retryHeld();
      }, this.limits.epochMs + this.random() * this.limits.epochJitterMs),
    };
    this.epoch.timer?.unref?.();
  }

  // Give each empty slot a dialled peer that is not an edge already.
  #fillSlots() {
    const live = [...this.peers].filter((p) => p.hello && !p.gone && p.outbound && !p.noStem);
    const { slots } = this.epoch;
    for (let i = 0; i < slots.length; i++) {
      if (slots[i] && !live.includes(slots[i])) slots[i] = null;
      const spare = live.filter((p) => !slots.includes(p));
      if (!slots[i] && spare.length > 0) slots[i] = spare[Math.floor(this.random() * spare.length)];
    }
  }

  // The slot for what came from this peer (null: this node's own). One source, one slot,
  // for the epoch.
  #slotFor(from) {
    if (!this.epoch) this.#startEpoch();
    const { slots, routes } = this.epoch;
    if (!from) return this.epoch.self;
    if (!routes.has(from)) routes.set(from, Math.floor(this.random() * slots.length));
    return routes.get(from);
  }

  // Whose a peer is, for the way a stem goes: its address group, whatever its address, a
  // peer on this machine too (owner ruling, C-892: "testnet and mainnet apply the full
  // group rule to every peer including proxied/Tor peers": peers that come through a
  // proxy or an onion service on the node's machine all have that machine's address,
  // and are one group). Only where `ownMachineGroups` is set, which a node of the
  // developer network alone may, is a peer on this machine a group of its own: the nodes
  // of a developer network on one machine are told apart by the ports they listen on,
  // as where a peer is given its name; all of them are of one address group, and a stem
  // from one of them would otherwise have no edge among the others.
  #stemGroup(peer) {
    return this.ownMachineGroups && loopback(peer.host) ? peer.key : peerCopyGroup(peer.host);
  }

  // The stem edge of a slot, or null when there is none: another slot's edge only while
  // its own is empty or is of the source's group. `from` is the peer that gave the stem,
  // or, for a stem held from before, the group of that peer (all that is kept of it), or
  // null for the node's own, or a Set of such groups (a held stem's `avoid`: the groups of
  // every peer that gave it a copy, C-934 item 1). No edge of those groups is its edge: one
  // rule, when a stem first goes on and when it goes on again (C-884 item 6: at first only
  // the giver itself was left out, so a stem could go to another connection of the one who
  // gave it).
  #edgeFor(from, slot = this.#slotFor(from)) {
    this.#fillSlots();
    const { slots } = this.epoch;
    const avoid = from instanceof Set ? from : new Set([from !== null && typeof from === 'object' ? this.#stemGroup(from) : from]);
    for (let i = 0; i < slots.length; i++) {
      const edge = slots[(slot + i) % slots.length];
      if (edge && !avoid.has(this.#stemGroup(edge))) return edge;
    }
    return null;
  }

  #remember(id, state) {
    if (!this.seen.has(id) && this.seen.size >= this.limits.seenMax) this.seen.delete(this.seen.keys().next().value);
    this.seen.set(id, state);
  }

  // What a transaction shows of the coins it spends: its public half. (None for a share,
  // or for a transaction too malformed to say: the check names that fault.)
  #shown(kind, value) {
    if (kind !== 'tx') return [];
    try {
      return this.node.ledger.shows(value);
    } catch {
      return [];
    }
  }

  // Into the stem. `from`: the peer that passed it on, or null for this node's own.
  #stemIn(kind, wire, value, from) {
    const fail = (reason) => ({ ok: false, reason });
    const id = wireId(wire);
    if (this.seen.has(id)) return fail('known');
    // A spend of a coin the mempool holds a spend of: refused from its public half, before
    // any proof is checked. (The mempool is what every node shows: nothing is told by it.)
    const keys = this.#shown(kind, value);
    // A valid replacement of a send the mempool holds (R99) is let through to its check: the
    // rule is the mempool's, from public halves alone, and it counts the copies.
    if (keys.some((k) => this.node.mempool.keys.has(k))) {
      const r = this.node.mempool.replaceable(value, keys);
      if (typeof r === 'string') return fail(r);
    }
    const checked = this.#check(kind, value);
    if (!checked.ok) return checked;
    // A spend of a coin a held stem spends: the first keeps it, as in the mempool, unless it is
    // a valid replacement of that stem (R99), which takes its place. This is found only after
    // the check, never in place of it. What a node holds on its stem is not to be told, and a
    // rival dropped unchecked would tell it: a prober that knows a transaction sends a rival
    // with no proof, and the node that does not drop that peer for it is a node that holds the
    // transaction.
    if (keys.some((k) => this.stemKeys.has(k))) return this.#replaceHeld(kind, wire, value, keys, id, from);
    // A copy past the third is refused whatever became of the copies before it (C-933 item
    // 4): the count is the mempool's, which counts the copies held here on the stem too.
    const replaced = this.node.mempool.copyNumber(value, keys);
    if (replaced > REPLACE_MAX) return fail('replace_limit');
    if (this.stem.size >= this.limits.stemPoolMax) {
      // Room is made with what was passed on, the oldest first, by opening it. Where all is
      // this node's own, a stem passed on is opened at once and one of its own takes the
      // place of the oldest: no peer makes a node open its own before their time.
      let out = null;
      for (const [k, s] of this.stem) {
        if (s.own) continue;
        out = k;
        break;
      }
      if (out === null && from) {
        this.onEvent({ type: 'stem', kind, id, own: false, to: null });
        return this.#openIn(kind, wire, value, null, id);
      }
      this.#open(out ?? this.stem.keys().next().value);
    }
    this.#remember(id, 'stem');
    // Held aside, out of the mempool and the share pool, until it is in the open. Of the
    // peer that gave it only its group is kept (`from`, #stemGroup; `own`: no one gave
    // it), not the connection: the stem never goes to an edge of it (#edgeFor). And a
    // copy from its address group is not answered: the group is not one of those that
    // are (#copier).
    const group = from === null ? null : peerCopyGroup(from.host);
    const held = { id, kind, wire, value, keys, replaced, own: from === null, from: from === null ? null : this.#stemGroup(from), avoid: new Set(from === null ? [] : [this.#stemGroup(from)]), slot: null, edge: null, timer: null, sent: new Set(), groups: new Remembered(this.limits.heldGroupsMax) };
    // The group that gave it has had its one answer: this check.
    if (group !== null) held.groups.add(group);
    this.stem.set(id, held);
    keys.forEach((k) => this.stemKeys.set(k, id));
    this.node.mempool.noteCopy(value, keys);
    this.rejects.delete(id);
    this.#route(id, from);
    return { ok: true };
  }

  // A held stem leaves the pool.
  #unhold(id) {
    const s = this.stem.get(id);
    this.timers.clear(s.timer);
    this.waits.delete(s.timer);
    this.stem.delete(id);
    s.keys.forEach((k) => this.stemKeys.delete(k));
    return s;
  }

  // A checked stem that spends what a held stem spends: a valid replacement of it (R99:
  // mempool.js replacementFault, the held copy's count carried) takes its place in the stem,
  // with the held copy's slot, edge, giver and embargo, so it goes the way the original went
  // and is opened when the original would have been; it is sent down that edge at once.
  // Anything else is refused, and the held copy stays. `from`: the peer that gave this copy,
  // or null for this node's own. Its group has had its answer, as the giver of any stem has
  // (#copier); and the copy never goes back to it (C-933 item 3): where the held edge is of
  // the giver's group, the copy goes to another edge, as a stem from that peer would, and
  // with none it waits here for its embargo.
  #replaceHeld(kind, wire, value, keys, id, from = null) {
    const ids = new Set(keys.map((k) => this.stemKeys.get(k)).filter((x) => x !== undefined));
    const s = ids.size === 1 ? this.stem.get([...ids][0]) : null;
    const number = this.node.mempool.copyNumber(value, keys);
    const fault = s ? replacementFault(value, keys, { tx: s.value, keys: s.keys, replaced: number - 1 }, this.node.ledger.book) : 'conflict';
    if (fault !== null) return { ok: false, reason: fault === 'conflict' ? 'stem_conflict' : fault };
    this.stem.delete(s.id);
    s.keys.forEach((k) => this.stemKeys.delete(k));
    Object.assign(s, { id, wire, value, keys, replaced: number, sent: new Set() });
    this.node.mempool.noteCopy(value, keys);
    this.#remember(id, 'stem');
    this.stem.set(id, s);
    keys.forEach((k) => this.stemKeys.set(k, id));
    this.rejects.delete(id);
    // The groups answered are those of this copy: it is a new transaction, which no group
    // has had an answer for but the one that gave it (C-934 item 2: the original's were
    // carried, so a copy from the original's giver went unread where any other node reads it).
    s.groups = new Remembered(this.limits.heldGroupsMax);
    if (from !== null) s.groups.add(peerCopyGroup(from.host));
    // Every group that gave the stem a copy is left out of where it goes, now and when its
    // edge goes (#retryHeld): an edge of one of them is given up for another, or for none,
    // and then the copy waits for its embargo (C-934 item 1).
    // (At most limits.heldGroupsMax groups are kept; this giver's is left out all the same.)
    if (from !== null && s.avoid.size < this.limits.heldGroupsMax) s.avoid.add(this.#stemGroup(from));
    const avoid = new Set(s.avoid);
    if (from !== null) avoid.add(this.#stemGroup(from));
    let edge = s.edge;
    if (edge && avoid.has(this.#stemGroup(edge))) {
      edge = this.#edgeFor(avoid, s.slot);
      s.edge = edge;
    }
    this.onEvent({ type: 'stem', kind, id, own: s.own, to: edge ? edge.key : null });
    if (edge) this.#stemSend(id, s, edge);
    return { ok: true };
  }

  // A stem this node refused is remembered for a short while with the reason, and answered
  // from that without being read again, whoever sends it. The reason was for the chain as it
  // stood: when the tip has moved it counts no more. What had no verdict is not remembered.
  #reject(id, reason) {
    if (noVerdict(reason)) return;
    if (!this.rejects.has(id) && this.rejects.size >= this.limits.stemRejectMax) this.rejects.delete(this.rejects.keys().next().value);
    this.rejects.delete(id);
    this.rejects.set(id, { reason, until: this.now() + this.limits.stemRejectMs, tip: this.node.tip.id });
  }

  #rejected(id) {
    const r = this.rejects.get(id);
    if (!r) return null;
    if (r.until > this.now() && r.tip.equals(this.node.tip.id)) return r.reason;
    this.rejects.delete(id);
    return null;
  }

  // May this peer's stem copy of a held stem be answered? Once for each address group, however
  // many peers and connections the group has, and for every group that comes (owner ruling,
  // C-864: "every node answers each group once"): the time for checks bounds the work, not
  // a count. The group that gave the node the stem has had its answer (#hold puts it in), so
  // a node that was given a stem and one whose own stem it is remember the same groups after
  // the same copies, and answer the same ones. No more than limits.heldGroupsMax groups are
  // remembered for a stem; the oldest is forgotten first, and would be answered once more.
  #copier(held, peer) {
    const group = peerCopyGroup(peer.host);
    if (held.groups.has(group)) return false;
    held.groups.add(group);
    return true;
  }

  // Is there time left for a check this peer asks of the node? A check is dear (a proof, or
  // a ShearHash, with its key set up for a stem), and the node does it on its one thread:
  // what its peers may make it spend is bounded here, for the stems it holds and the stems
  // it never saw alike, and for what comes in the open. The time is in two sides: the peers
  // the node dialled have limits.checkOutboundMsPerSec of each second, the peers that came
  // have the rest. Within a side each
  // connection has an equal part, its own: 'own' while it owes nothing of that. Past it,
  // what it sends is still read while half of what the side may spend at once is there
  // ('spare': what the others leave unused is not lost), once it has made up what it owed
  // from its start; and then while half of what the other side may spend at once is
  // there ('lent', taken from that side: C-874, the whole of the time is for honest
  // shares, whichever side they come from, and the other side keeps its own half and
  // each of its connections its own part; a side with no peer has no one to keep
  // anything for, and lends all it has, C-883 item 3: a node whose peers are all of one
  // kind has the whole of the time all the same); otherwise not (null). So a peer
  // that sends one thing after another takes no other peer's part.
  #checkPart(peer) {
    let dialled = 0;
    let came = 0;
    for (const p of this.peers) {
      if (!p.hello) continue;
      if (p.outbound) dialled += 1;
      else came += 1;
    }
    const all = this.limits.checkMsPerSec;
    const kept = Math.min(all, this.limits.checkOutboundMsPerSec);
    const rate = peer.outbound ? kept : all - kept;
    const most = this.limits.checkBurstMs * rate / all;
    const n = Math.max(1, peer.outbound ? dialled : came);
    const now = this.now();
    const add = (t, perSec, cap) => {
      t.ms = Math.min(cap, t.ms + Math.max(0, now - t.at) * perSec / 1000);
      t.at = now;
    };
    const side = this.checkTime[peer.outbound ? 'out' : 'in'];
    add(side, rate, most);
    // The other side: what it may spend at once, what it has, and what it keeps back
    // for its own peers (half; nothing when it has none).
    const other = this.checkTime[peer.outbound ? 'in' : 'out'];
    const otherMost = this.limits.checkBurstMs * (all - rate) / all;
    add(other, all - rate, otherMost);
    const otherKeeps = (peer.outbound ? came : dialled) === 0 ? 0 : otherMost / 2;
    // Of the connection's part, a little is for block headers alone (never more than half).
    const head = Math.min(this.limits.headCheckMsPerSec, rate / n / 2);
    add(peer.checkTime, rate / n - head, most / n);
    add(peer.headTime, head, this.limits.headCheckBurstMs);
    return { side, most, rate: rate / n - head, other, otherMost, otherKeeps };
  }

  // What a connection owes from its start (#checkCost) it makes up from its own part
  // alone: until it has, it has nothing of what is spare (C-867 item 6: a new connection
  // was read from the spare at once, whatever it owed, so coming again and again took all
  // that the others left unused).
  #checkTimeLeft(peer) {
    const { side, most, other, otherMost, otherKeeps } = this.#checkPart(peer);
    if (peer.checkTime.ms >= 0) {
      peer.checkTime.owes = false;
      return 'own';
    }
    if (peer.checkTime.owes) return null;
    if (side.ms >= most / 2 && most > 0) return 'spare';
    return other.ms >= otherKeeps && otherMost > 0 ? 'lent' : null;
  }

  // The dearest check made of late: in this window of time (limits.checkCostWindowMs) or in
  // the one before, and at most half of what may be spent at once. A new connection starts
  // owing it, so coming again and again buys no check. It is not the dearest of all time
  // (one slow check would be owed by every newcomer for good), and not an average (checks
  // that cost nothing, which any peer can have made, would bring an average down to
  // nothing, and the debt with it).
  #checkCost(took = 0) {
    const c = this.checkTime.cost;
    const windows = Math.floor(Math.max(0, this.now() - c.at) / this.limits.checkCostWindowMs);
    if (windows >= 1) {
      c.prev = windows === 1 ? c.cur : 0;
      c.cur = 0;
      c.at += windows * this.limits.checkCostWindowMs;
    }
    c.cur = Math.max(c.cur, took);
    return Math.min(this.limits.checkBurstMs / 2, Math.max(c.cur, c.prev));
  }

  // Make a check for this peer (`fn`) and take the time it took: from its side, and from the
  // peer's own part when it was read from that. What the node asked for itself (`left` is
  // null: the headers of a sync) is read whatever time is left, and taken from the peer's
  // part. Neither is ever owed more than what may be spent at once, so one long answer
  // does not shut a peer or a side out for long.
  #timed(peer, left, fn) {
    const from = this.now();
    try {
      return fn();
    } finally {
      this.#charge(peer, left, this.now() - from);
    }
  }

  // Take the time a check took from its side, and from the peer's own part.
  #charge(peer, left, ms) {
    // (The time a check takes adds nothing to the time left: not to its side's, and not
    // to that of the peer it was made for.)
    const now = this.now();
    const took = Math.max(0, ms);
    // (What was lent is taken from the side that lent it.)
    const side = this.checkTime[(left === 'lent') !== peer.outbound ? 'out' : 'in'];
    const floor = -this.limits.checkBurstMs;
    side.ms = Math.max(floor, side.ms - took);
    side.at = now;
    if (left === 'head') {
      // (A block header's check, from the part kept for those.)
      peer.headTime.ms = Math.max(-this.limits.headCheckBurstMs, peer.headTime.ms - took);
      peer.headTime.at = now;
    } else {
      if (left !== 'spare' && left !== 'lent') peer.checkTime.ms = Math.max(floor, peer.checkTime.ms - took);
      peer.checkTime.at = now;
    }
    this.#checkCost(took);
  }

  // What came unasked from a peer with no time left for the check it needs: not read. The
  // node counts it and says so to itself; the peer stays, and nothing is held against it.
  #unread(peer, what) {
    this.stats.unread += 1;
    this.onEvent({ type: 'unread', key: peer.key, what });
    return undefined;
  }

  // Check a stem of this peer (`fn`), every proof and hash made anew. (A share's hash made
  // anew costs what a share in the open costs, one key set-up and one hash, so the time
  // for checks, sized for that (limits.shareCheckMs), gives a node that is handed shares
  // as stems twice the honest rate as well: owner ruling, C-885; pow.js.)
  #stemCheck(peer, left, fn) {
    return this.#timed(peer, left, () => this.node.verifyAnew(fn));
  }

  // Send a held stem down its edge, or hold it. (What was passed on is held only where there
  // is an edge for it: #onRelayed opens the rest at once.)
  #route(id, from) {
    const s = this.stem.get(id);
    // The slot a stem is first sent by is kept with it: when its edge goes, it goes on by
    // that slot (C-883 item 7: a slot was drawn anew then, and a held stem left the path
    // its giver's stems take). It is kept from the first time only: a copy that goes
    // another peer's way goes by that peer's slot, and the stem's own stays what it was,
    // as the group it came from does (C-884 item 6: the copy's slot became the stem's,
    // so it went on again by one giver's slot and with the other's group left out).
    // No edge of a group that gave it a copy (s.avoid), nor of this giver's (C-935 item 1: a
    // copy went by its own giver's group alone, so it could go to the group of the first).
    const slot = this.#slotFor(from);
    if (s.slot === null) s.slot = slot;
    const avoid = new Set(s.avoid);
    if (from !== null) avoid.add(this.#stemGroup(from));
    const edge = this.#edgeFor(avoid, slot);
    if (edge) this.#toEdge(id, s, edge);
    else this.onEvent({ type: 'stem', kind: s.kind, id, own: s.own, to: null });
    // This node's own waits for an edge or for its embargo: it is never the first to tell it
    // widely by choice.
    if (!s.timer) s.timer = this.#later(() => this.#open(s.id), this.#wait(this.limits.embargoMeanMs, this.limits.embargoMaxMs));
  }

  // A peer is sent a stem once.
  #toEdge(id, s, edge) {
    s.edge = edge;
    this.onEvent({ type: 'stem', kind: s.kind, id, own: s.own, to: edge.key });
    this.#stemSend(id, s, edge);
  }

  // With no room for it on the edge's link now (the edge reads slowly), a stem waits for
  // that edge, here where it is held already, and is sent when the edge's socket next
  // takes something (C-884 item 5: it was left out as what a node tells all is, and
  // went nowhere until its embargo). The edge is not hung up on for it.
  #stemSend(id, s, edge) {
    if (s.sent.has(edge)) return;
    if (this.#send(edge, peerSay.relay(s.kind, s.wire, true), true)) s.sent.add(edge);
    else edge.stemsWait.add(id);
  }

  // The edge's socket took something: the stems that waited for room on its link are
  // sent now, those that have room; the rest wait on.
  #stemsAgain(edge) {
    const ids = [...edge.stemsWait];
    edge.stemsWait.clear();
    for (const id of ids) {
      const s = this.stem.get(id);
      if (s?.edge === edge) this.#stemSend(id, s, edge);
    }
  }

  // Held stems with no edge (there was none, or it is gone) go out when there is one: at a
  // new epoch, or some time after a peer was dialled (not in the greeting, which would name
  // them as held here) or an edge was lost. One rule for this node's own and for what it
  // passes on, whatever the epoch does with new stems: with no edge both wait for their
  // embargo. (Were those passed on opened when their edge goes, a peer that is the edge
  // could close its link and see which stems stay back: the node's own.)
  #retryHeld() {
    for (const [id, s] of this.stem) {
      if (s.edge) continue;
      if (!this.epoch) this.#startEpoch();
      const edge = this.#edgeFor(s.avoid, s.slot);
      if (edge) this.#toEdge(id, s, edge);
    }
  }

  // End a stem here: into the open.
  #open(id) {
    if (!this.stem.has(id)) return undefined;
    const s = this.#unhold(id);
    return this.#openIn(s.kind, s.wire, s.value, null, id);
  }

  // Take a transaction or share in the open and tell every peer but its sender, each after a
  // wait of its own. Every node does the same for its own and for others': nothing in what is
  // sent tells them apart.
  #openIn(kind, wire, value, from, id) {
    const r = kind === 'tx' ? this.node.submitTx(value) : this.node.submitShare(value);
    this.onEvent({ type: 'open', kind, id, ok: r.ok, reason: r.reason });
    // What the node holds in the open is remembered as seen, and no copy of it is looked at
    // again. What it could not take is not: it may be offered again, when the node can take
    // it. (Remembered, a peer could keep a transaction out of a node for good by sending it
    // too early.)
    if (r.ok || r.reason === 'share_known') this.#remember(id, 'open');
    else this.seen.delete(id);
    if (!r.ok) return r;
    // A copy of the send held here on its stem is held no more when this one, now in the
    // open, is a valid replacement of it (R99): its stem is over, and it is not opened after
    // this one. A copy this one does not replace (an older one, or one that pays no more:
    // C-933 item 2) stays held on its own embargo, and when that ends it is opened and
    // replaces this one in the mempool if it is a valid replacement of it.
    if (kind === 'tx') {
      const shown = this.#shown(kind, value);
      const others = new Set(shown.map((k) => this.stemKeys.get(k)).filter((other) => other !== undefined && other !== id));
      for (const other of others) {
        const s = this.stem.get(other);
        if (s && replacementFault(value, shown, { tx: s.value, keys: s.keys, replaced: this.node.mempool.copyNumber(value, shown) - 1 }, this.node.ledger.book) === null) this.#unhold(other);
      }
    }
    const msg = peerSay.relay(kind, wire, false);
    for (const p of this.peers) {
      if (!p.hello || p === from || p.known.has(id)) continue;
      p.known.add(id);
      const wait = this.#wait(this.limits.fluffMeanMs, this.limits.fluffMaxMs);
      if (wait === 0) this.#send(p, msg, true);
      else this.#later(() => this.#send(p, msg, true), wait);
    }
    return r;
  }

  #onRelayed(peer, kind, wire, stem) {
    const isFault = kind === 'tx' ? txFault : shareFault;
    if (stem) {
      // Above what one peer may hand over, a stem is not read. (Whoever holds it opens it
      // after its embargo.)
      if (peer.tokens.stems < 1) return undefined;
      peer.tokens.stems -= 1;
    }
    const id = wireId(wire);
    // What is in the open here is known to be: no copy of it is looked at again.
    if (this.seen.get(id) === 'open') {
      if (!stem) peer.known.add(id);
      return undefined;
    }
    if (stem) {
      const reason = this.#rejected(id);
      if (reason !== null) return isFault(reason) ? this.#fault(peer, `${kind}:${reason}`) : undefined;
    }
    let value = wire;
    if (kind === 'tx') {
      try {
        [value] = blockTxs({ items: [wire] }, this.node.proofFromWire);
      } catch {
        return this.#fault(peer, 'tx');
      }
    }
    if (stem) return this.#stemRead(peer, { kind, wire, value, id, stem: true }, true);
    return this.#openRead(peer, { kind, wire, value, id }, true);
  }

  // A stem from this peer. (`first`: it has just come. One that was kept (below) and for
  // which there is still no time stays where it is: null.)
  // (One that came into the open, or was refused, while it was kept is checked like any
  // stem when its turn comes, from this peer's time: the check finds what it is.)
  #stemRead(peer, x, first) {
    const { kind, wire, value, id } = x;
    const isFault = kind === 'tx' ? txFault : shareFault;
    if (!this.epoch) this.#startEpoch();
    // A stem copy of what is held on the stem here (a loop, a probe, a resend) is answered
    // as a new stem of it is by a node that does not hold it: read, checked once, and
    // passed on or opened. Dropped unread, the time this node took and what it did not
    // pass on would tell a prober that knows a transaction which nodes hold it, and so the
    // way back to its wallet. (The current node's rule; C-852, C-853 item 3.)
    // With no time left for checking this peer's stems, a stem is not read, held here or
    // not. The node says so (to itself: an event and a count), and the peer stays.
    // While the connection still owes what it started with (#checkTimeLeft), that is the
    // node's doing and not the peer's: the stem is kept, held here or not, as what comes
    // in the open is (#keep), and read when the connection has made that up. Its giver
    // gives it once: a node hands the stems that waited for an edge to the peer it has
    // just dialled, whose connection is new there. (C-873: dropped, each waited at its
    // giver for its embargo and was opened there.)
    const left = this.#checkTimeLeft(peer);
    if (left === null) {
      if (!first) return null;
      if (peer.checkTime.owes) return this.#keep(peer, x);
      return this.#stemUnread(peer, kind);
    }
    const held = this.stem.get(id);
    if (held && !this.#copier(held, peer)) return undefined;
    // Every check of a stem is made anew, of one this node never saw as well: a share's
    // hash then costs the same whatever was hashed before it (pow.js).
    let r;
    // A copy of a held stem, when a spend of its coin has come to the mempool since: the
    // mempool's rule for it is read from its public half, as a node that does not hold it
    // reads it (#stemIn). What that rule refuses is refused with no proof checked (C-867
    // item 10: the held one was checked in full first, a proof for every copy, and only a
    // node that held it did that). A valid replacement of the mempool's copy is checked
    // anew and goes the held way, as such a node checks it (C-933 item 1: refused unread
    // here, the time it did not take told that this node held it).
    const shown = held ? this.#shown(kind, value) : null;
    const refused = shown?.some((k) => this.node.mempool.keys.has(k)) ? this.node.mempool.replaceable(value, shown) : null;
    if (typeof refused === 'string') {
      r = this.#stemCheck(peer, left, () => ({ ok: false, reason: refused }));
    } else if (this.epoch.opens || !this.#edgeFor(peer)) {
      // What this node opens at once (an epoch that opens, or no edge for this peer) is
      // taken in the open in the first place: one check, whether it was held or not. It is
      // told to every peer, the one that gave it included.
      // A held one is verified anew: a verdict this node remembers would make it quicker
      // than a node that never saw the proof.
      this.onEvent({ type: 'stem', kind, id, own: false, to: null });
      r = this.#stemCheck(peer, left, () => (held ? this.#open(id) : this.#openIn(kind, wire, value, null, id)));
    } else if (held) {
      // Checked as a new stem is (anew), then it goes this peer's way (never back to it).
      r = this.#stemCheck(peer, left, () => this.#check(kind, value));
      if (r.ok) {
        // Its giver's group is one the stem leaves out from now on, when its edge goes too
        // (#retryHeld), as the group of a replacement's giver is (C-935 item 1). At most
        // limits.heldGroupsMax groups are kept; #route leaves this giver's out all the same.
        if (held.avoid.size < this.limits.heldGroupsMax) held.avoid.add(this.#stemGroup(peer));
        this.#route(id, peer);
      }
    } else r = this.#stemCheck(peer, left, () => this.#stemIn(kind, wire, value, peer));
    if (!r.ok) this.#reject(id, r.reason);
    return !r.ok && isFault(r.reason) ? this.#fault(peer, `${kind}:${r.reason}`) : undefined;
  }

  #stemUnread(peer, kind) {
    this.stats.stemsUnread += 1;
    this.onEvent({ type: 'stem_unread', key: peer.key, kind });
    return undefined;
  }

  // Something in the open from this peer. What a share shows without its hash is looked at
  // first, at no cost: one the node holds, one that is stale, one whose mark is taken or
  // whose fields are wrong needs no time, and takes no place among what waits. Then its
  // proof or its hash is checked from this peer's time, like a stem's. With none left it
  // is kept, in the order it came, and read when the peer has time (#readKept): a peer
  // that sent it will not be sent it by others, so dropped here it would come again only
  // in its block. (`first`: it has just come. A kept one for which there is still no time
  // stays where it is: null.) What this node asked for (`asked`: a `named` answer, #onNamed)
  // is read whatever time the peer has left, and the check is taken from the peer's part,
  // as the headers of a sync are: kept, it could be past what is kept and dropped, and it
  // is never asked for again (CA P3-4). The asking bounds it: one at a time, no more than a
  // fresh block counts, each at a place the block's list names.
  #openRead(peer, x, first, asked = false) {
    const { kind, wire, value, id } = x;
    if (this.seen.get(id) === 'open') return undefined;
    if (kind === 'share') {
      const early = this.node.shareBefore(value);
      if (!early.ok && early.reason !== 'node_halted') {
        peer.known.add(id);
        if (this.stem.has(id)) this.#unhold(id);
        this.onEvent({ type: 'open', kind, id, ok: false, reason: early.reason });
        if (early.reason === 'share_known') this.#remember(id, 'open');
        else this.seen.delete(id);
        return shareFault(early.reason) ? this.#fault(peer, `share:${early.reason}`) : undefined;
      }
    }
    const left = this.#checkTimeLeft(peer);
    if (left === null && !asked) return first ? this.#keep(peer, x) : null;
    peer.known.add(id);
    // If it was in its stem here, the stem is over. And it is checked anew then, every
    // proof and hash, as a stem copy of it is: this node has its hash and its proofs'
    // verdicts kept from the stem, and answered from those it would be sooner than a
    // node that never saw it, which would tell that it held it (owner ruling, C-893:
    // "while a share is held, its open copy is checked anew (no memo shortcut) so
    // holders time the same as non-holders"; a held transaction's proofs alike).
    // And what was not held is checked the same way, by every node (owner ruling, C-898:
    // "every node checks every share's open copy the same private way (anew with the
    // wait), so holders and non-holders time the same"). The two ways were not one cost:
    // made anew, a hash whose key is in place waits a set-up out, and the plain way does
    // not, and gives a hash it keeps at none; so a node that held a share was told from
    // one that did not wherever the share's key or hash was there already.
    if (this.stem.has(id)) this.#unhold(id);
    const r = this.#timed(peer, left, () => this.node.verifyAnew(() => this.#openIn(kind, wire, value, peer, id)));
    const isFault = kind === 'tx' ? txFault : shareFault;
    return !r.ok && isFault(r.reason) ? this.#fault(peer, `${kind}:${r.reason}`) : undefined;
  }

  // Keep what this peer sent in the open and there was no time to check: so many for a
  // connection, and so many bytes. Past that it is not read (and the peer is not taken to
  // know it: whoever has it may send it to the node again).
  // (A stem is kept the same way, and only while the connection owes what it started
  // with: #stemRead. The peer is not taken to know a stem, kept or read.)
  #keep(peer, x) {
    if (peer.later.some((y) => y.id === x.id && y.stem === x.stem)) return undefined;
    const size = wireSize(x.wire);
    if (peer.later.length >= this.limits.unreadKeep || peer.laterBytes + size > this.limits.unreadKeepBytes) return x.stem ? this.#stemUnread(peer, x.kind) : this.#unread(peer, x.kind);
    if (!x.stem) peer.known.add(x.id);
    peer.later.push({ ...x, size });
    peer.laterBytes += size;
    this.stats.kept += 1;
    this.onEvent({ type: 'kept', key: peer.key, what: x.kind });
    return this.#readLater(peer);
  }

  // Look at what is kept for this peer when it has time for a check again.
  #readLater(peer) {
    if (peer.gone || peer.laterTimer !== null || peer.later.length === 0) return undefined;
    peer.laterTimer = this.#later(() => {
      peer.laterTimer = null;
      this.#readKept(peer);
    }, Math.min(250, Math.max(20, Math.ceil(this.#checkWait(peer)))));
    return undefined;
  }

  #readKept(peer) {
    try {
      while (!peer.gone && peer.later.length > 0) {
        const x = peer.later[0];
        if ((x.stem ? this.#stemRead(peer, x, false) : this.#openRead(peer, x, false)) === null) break;
        const done = peer.later.shift();
        if (done) peer.laterBytes -= done.size;
      }
    } catch (e) {
      // A fault of this node while it read what it kept is not laid on the peer.
      this.onEvent({ type: 'error', key: peer.key, reason: String(e?.message ?? e) });
      return this.#drop(peer, 'error');
    }
    return this.#readLater(peer);
  }
}
