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
//   getAddrs    asked of a peer the asker dialled, and only of one whose greeting says it
//               speaks this (peerSpeaksAddrs): the addresses of other nodes; with the port the
//               asker listens on, where it tells one
//   addrs       a few addresses the answerer has itself dialled with success
//
// A transaction, and a node's own share, is first passed along a line of single peers (the
// stem), and only then told to every peer, so that the first node to tell it widely is not
// the node that made it. A block is never stemmed.
import net from 'node:net';
import { createHash, randomBytes, randomInt } from 'node:crypto';

import { linkOver, LINK, linkSealedBytes } from './link.js';
import { socksConnect } from './socks5.js';
import { wireEncode, wireDecode, wireSize } from './wire.js';
import { headerId, decodeHeader, blockBody, blockTxs, itemDigest, TEMPLATE_KEYS, MAX_NEXT_ITEMS, NEXT_DIGEST_BYTES, proofsPrunable } from './block.js';
import { blockBytes } from './ledger.js';
import { MAX_BLOCK_SHARES, HEADER_AHEAD_MS } from './share_dag.js';
import { BLOCK_INTERVAL_MS } from './difficulty.js';
import { REORG_MAX_DEPTH, SEATS_AHEAD_MOST } from './node.js';
import { Askers, SHOWN_MAX_MS, shownTo, shownWait } from './shown.js';
import { MAX_FRESH_BLOCK_BYTES, DELIVERY_CT_BYTES, QR_REGTEST_BOOK, REPLACE_MAX } from './params.js';

// What is said of a payment handed in whose proof is to be checked off the node's thread first
// (QPeers.submitTxLater); never an answer to anyone.
const CHECK_LATER = Symbol('check later');
// What the wait for a turn gives where, as it comes, no proof is needed (#inTurn).
const LOOK_AGAIN = Symbol('look again');
// And where it did not come by the time given.
const TOO_LATE = Symbol('too late');
// How often running a line of checks may be passed over before it is next; how soon half of a group's time is
// forgotten, and how many groups' times are kept; and what a payment's check is taken to cost while
// it runs, in ms.
const TURNS_PASSED = 10;
const TURNS_HALF_MS = 60_000;
const TURNS_GROUPS = 4096;
const TURN_MS = 2000;
// While shares wait for their check, no check of a payment's proof begins for so long after the last
// one ended, in ms.
const SHARES_FIRST_MS = 6000;
// How long a link stays at a close with openHeld after this node told a block (the pool's copy
// alone, pool/NODE-FILES.md): the peer may ask for a seat of it that it lacks.
const BLOCK_TOLD_STAY_MS = 2000;

export const PEER_MSG = Object.freeze({ hello: 1, tip: 2, getHeaders: 3, headers: 4, getBlocks: 5, block: 6, tx: 7, share: 8, compact: 9, getParts: 10, parts: 11, gone: 12, chunk: 13, ping: 14, pong: 15, cancel: 16, getNamed: 17, named: 18, getHeld: 19, held: 20, getAddrs: 21, addrs: 22 });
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
  // The addresses of other nodes (getAddrs, addrs), for a node that was given a book of them
  // (`addrs`, the constructor): an answer holds at most `addrsMost`; a peer the node dialled is
  // asked when their link is new and every `addrsAskMs` after; and a peer that asks again
  // sooner than `addrsEveryMs` after its last asking sends what no honest node sends.
  addrsMost: 24,
  addrsAskMs: 15 * 60_000,
  addrsEveryMs: 5 * 60_000,
  // A dial through a proxy (`proxy`, the constructor) has this long to be joined to the peer.
  proxyMs: 60_000,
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
  // The headers one peer that came to the node may state in a run (64 MiB of them).
  headersCame: 524_288,
  maxBlocksAsk: 16,
  // A node that checks proofs ahead (QNode.proofsAhead) takes the blocks of a sync this many at
  // a time, and lets whatever else waits on its one thread run before the next: its wallets
  // and peers are answered while it catches up.
  takeBlocks: 4,
  // And it looks at the work of the headers of a sync this many at a time at most, their hashes
  // made off its one thread first (QNode.hashesAhead): no more than this many are hashed
  // beside the first one that does not show its work.
  headersSlice: 32,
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
  // Blocks are short while a chain is young, and each one served is a read of the store: so
  // the blocks a peer asks for are paid in blocks as well, in the same way. The peers that
  // came share `serveInBlocksPerSec` in equal parts; a peer the node dialled has
  // `serveOutBlocksPerSec`; a connection holds at most `serveBurstBlocks` and starts with
  // `serveStartBlocks`; an own peer is not paced. The first block goes at once and is owed for.
  serveInBlocksPerSec: 1024,
  serveOutBlocksPerSec: 256,
  serveBurstBlocks: 16 * 16,
  serveStartBlocks: 0,
  // And one peer is served no more blocks than `blocksTimes` the chain as it is and
  // `blocksSpare` more in `blocksWindowMs` (what it has had is forgotten at that rate). A
  // sync takes the chain once, and a stretch a second time now and then. What a peer has
  // had is counted for its address group, in memory (#blocksLeft), so a peer from afar that
  // comes again on a new link comes with what the group had, until time has forgotten
  // enough: while the group has had more, an ask for blocks is answered `gone` and no fault
  // is laid (#onGetBlocks: the peer that asks need not be the one that had them). A peer of
  // this machine is counted by itself (peerBlocksGroup): the peers of an onion service all
  // come from this machine, and are not each other; one of them that asks for blocks when
  // it has had more is at fault (`blocks_much`) and hung up on. (The hold
  // of a fault, `falseHoldMs`, is by a peer's key, which for a peer that came from afar is new
  // with every link: it holds off a peer this node dialled and a peer of this machine.) No peer
  // is refused for good, no list of peers is kept, and nothing is counted but blocks sent.
  blocksTimes: 8,
  blocksSpare: 4096,
  blocksWindowMs: 6 * 60 * 60 * 1000,
  // Counts are kept for at most this many address groups: one more takes the place of one
  // that time has brought to nothing, or of the oldest.
  blocksGroups: 4096,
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
  // How long a payment handed in on a link waits for the check of its proof to begin. Past that it is
  // told to come later: the wallets wait a minute for an answer, and a check begun takes seconds.
  handInWaitMs: 40_000,
  // An early share is passed over for up to this much longer than it is early, drawn for each (#aheadOfTime).
  aheadMoreMs: 15_000,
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
  // 4 ms of a second more: twice the honest rate needs 658 ms of the 684. While the node
  // does a sync's work beside its thread each such check costs two set-ups and two hashes,
  // and the rate is about the honest one; pow.js hashAnew.)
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
  unreadKeepBytes: 4 * 1024 * 1024,
  // The stem phase, as the current node has it: an epoch's length and how much longer it may
  // be, how often the stems of one peer are opened for an epoch, how many stem edges, the mean wait
  // before a stem not seen in the open is opened here, and the mean wait before something in
  // the open is told to each peer.
  epochMs: 600_000,
  epochJitterMs: 30_000,
  fluffProb: 0.2,
  stemEdges: 2,
  embargoMeanMs: 39_000,
  embargoMaxMs: 600_000,
  // How long a payment of this node's own waits for a first hop, at a node for which a node was
  // chosen and none of them is up, before it goes as at a node for which none was (#ownWaits).
  ownHopWaitMs: 60_000,
  fluffMeanMs: 2500,
  fluffMaxMs: SHOWN_MAX_MS,
});

const hex = (b) => b.toString('hex');
// How long a node looks at the work of a sync's headers before whatever else waits on its one
// thread has its turn (#headersShow; one hash at least).
const HEADERS_TURN_MS = 50;

// The address group of a peer: an IPv4 /24 or an IPv6 /64. One holder of many addresses in a
// group counts as one where a bound is set for each group.
export function peerNetGroup(addr) {
  return netGroup(addr, 4);
}
// The address group of a peer for the way a stem goes: an IPv4 /24 or an IPv6 /48 (what one site
// is commonly given), so that no stem goes back to the site that gave it.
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
// Is this the address of a program on the node's own machine?
export const peerOnThisMachine = (host) => loopback(plainAddr(host));
// Whose waits an asker has (shown.js), on the peer port and the wallet port alike: its address
// group's; every link of this machine is one asker.
export const peerAskerGroup = (host) => (peerOnThisMachine(host) ? 'here' : peerCopyGroup(plainAddr(host)));

// An IP address as peers say it to each other: its 4 or 16 bytes. null: not an IP address
// in the plain forms (an IPv6 address with a dotted end is not taken).
export function peerAddrBytes(host) {
  const a = plainAddr(host);
  if (net.isIPv4(a)) return Buffer.from(a.split('.').map(Number));
  if (!net.isIPv6(a) || a.includes('.') || a.includes('%')) return null;
  const [head, tail] = a.split('::');
  const left = head ? head.split(':') : [];
  const right = tail ? tail.split(':') : [];
  const words = a.includes('::') ? [...left, ...new Array(8 - left.length - right.length).fill('0'), ...right] : left;
  if (words.length !== 8) return null;
  const out = Buffer.alloc(16);
  words.forEach((w, i) => out.writeUInt16BE(parseInt(w, 16), 2 * i));
  return out;
}
export function peerAddrText(bytes) {
  if (bytes.length === 4) return [...bytes].join('.');
  const words = [];
  for (let i = 0; i < 16; i += 2) words.push(bytes.readUInt16BE(i).toString(16));
  return words.join(':');
}

// Does a peer speak of other nodes' addresses (getAddrs, addrs)? Its greeting says so in the
// one place a node of the first release of this version reads as nothing: the last four
// bytes of the greeting's nonce, which such a node draws at random and only ever compares
// with the nonces of its own dials. A greeting has no other room (its shape is exact, and a
// peer of another version is dropped), and a message a node does not know ends the link as
// a fault: so a node asks only a peer whose nonce ends in the mark, and is never asked by one
// that does not know the question. A node that does not speak it never shows the mark (one
// random nonce in 2^32 would). The first four bytes stay random: they tell a node its own dial.
const ADDRS_MARK = createHash('sha256').update('shear peer addrs 1').digest().subarray(0, 4);
export function peerNonce(speaks, bytes = randomBytes(8)) {
  const nonce = Buffer.from(bytes);
  if (speaks) ADDRS_MARK.copy(nonce, 4);
  else if (nonce.subarray(4).equals(ADDRS_MARK)) nonce[7] ^= 1;
  return nonce;
}
export const peerSpeaksAddrs = (nonce) => Buffer.isBuffer(nonce) && nonce.length === 8 && nonce.subarray(4).equals(ADDRS_MARK);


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
  [T.getAddrs]: shaped({ t: uint(255), port: uint(65535) }),
  [T.addrs]: shaped({ t: uint(255), addrs: list(PEER.addrsMost, shaped({ a: (v) => Buffer.isBuffer(v) && (v.length === 4 || v.length === 16), port: (v) => uint(65535)(v) && v > 0 })) }),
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
const BLOCK_RACES = new Set(['block_known', 'block_known_bad', 'block_orphan', 'reorg_tried', 'block_side_full', 'reorg_too_deep', 'pruned_work_floor', 'pruned_work_behind', 'proofs_pruned_early']);
// (A share's difficulty and its time against its parent's are the same for every node.)
const SHARE_FAULTS = new Set(['share_work', 'share_coinbase', 'share_tier', 'share_tier_high', 'share_floor', 'share_commitment', 'share_pool_commitment', 'share_time', 'share_bits']);
const txFault = (reason) => typeof reason === 'string' && !noVerdict(reason) && (/^malformed/.test(reason) || /_proof:/.test(reason));
const shareFault = (reason) => typeof reason === 'string' && (/^malformed/.test(reason) || SHARE_FAULTS.has(reason));
// A share the chain (or the open share pool) has already, or that is too old for it (#stemOver).
const SHARE_OVER = new Set(['share_stale', 'share_known', 'share_repeat', 'share_commitment_seen', 'share_pool_commitment_seen']);
// A share or a seat of the block is dated ahead of the clock: no verdict, but the hashes made
// before it was come to are the giver's to make up. (Not the block's own time, which is
// read at no cost.)
const lateWork = (reason) => typeof reason === 'string' && /share_time_ahead$/.test(reason);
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
// Whose count of blocks a peer's are (limits.blocksTimes): its address group's (an IPv4 /24,
// an IPv6 /48) whatever port it names; and for a peer of this machine, its own (its key:
// the port it names, or with none the link it came on). Every peer that comes through an
// onion service, or a proxy, of this machine has this machine's address: counted together,
// one of them that took the most would have every other hung up on, and it alone would go
// free by naming a port. So each such link has its own count, and what holds it is the rate
// of blocks of its link.
export function peerBlocksGroup(host, namedPort, key) {
  return loopback(host) ? key : peerCopyGroup(plainAddr(host));
}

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

  delete(k) {
    this.set.delete(k);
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
  // addrs: the node's book of other nodes' addresses, as this layer uses it, or null for a
  // node that neither asks for addresses nor tells any (its greeting does not say it speaks
  // of them): { port(): the port this node tells a peer it dials that it listens on, 0 for
  // none; give(asker: { host, port }): [{ host, port }] for a peer that asks; heard([{ host,
  // port }], from): addresses a peer at address `from` told of }.
  // proxy: { host, port } of a SOCKS5 proxy every dial goes through (the peer's name is given
  // to the proxy as written, and is not looked up here), or null.
  // allBeside: off unless asked, and only a pool asks (pool/NODE-FILES.md). A node with the ways
  // to check proofs beside its thread (QNode.proofLater, proofsAhead) then waits for no proof on
  // its thread in two more places: a payment a block names and the node asked for (#onNamed) is
  // checked beside the thread as one told in the open is, and a block in short form of which
  // the node lacks a payment is left to a sync, whose proofs are checked as a list (#assemble).
  constructor({
    node, host = '127.0.0.1', port = 0, now = () => Date.now(), random = () => randomInt(2 ** 32) / 2 ** 32,
    timers = { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h) }, limits = {}, onEvent = () => {}, ownMachineGroups = false, ownPeers = [], addrs = null, proxy = null, chosen = false, unheld = [], allBeside = false, nodeAbove = null, ...other
  } = {}) {
    if (!node || typeof node.acceptBlock !== 'function' || Object.keys(other).length > 0) throw new Error('qr_peers');
    if (addrs !== null && (typeof addrs?.port !== 'function' || typeof addrs.give !== 'function' || typeof addrs.heard !== 'function')) throw new Error('qr_peers');
    if (proxy !== null && (typeof proxy?.host !== 'string' || !Number.isInteger(proxy.port) || proxy.port < 1 || proxy.port > 65535)) throw new Error('qr_peers');
    this.addrs = addrs;
    this.proxy = proxy === null ? null : { host: proxy.host, port: proxy.port };
    // The dials on their way through the proxy, by key: not yet connections.
    this.dialling = new Set();
    // Dials on their way through the proxy (each one's ending), and the addresses this node
    // dialled and found to be itself.
    this.proxyDials = new Set();
    this.clockAt = 0;
    this.looks = 0;
    this.clockBack = 0;
    this.own = new Set();
    // What each address group from afar has been sent in blocks (blocksTimes): group -> { used, at }.
    this.hadBy = new Map();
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
    // chosen: was a node chosen for this one to hand its own payments to (a seed that is not
    // itself, a peer the operator named)? true, false, or a function that says so now. Where one
    // was, a payment of this node's own goes to such a node first, and to no other until its
    // wait for one is over: #ownRule.
    this.chosen = typeof chosen === 'function' ? chosen : () => chosen === true;
    this.host = host;
    this.port = port;
    this.now = now;
    this.random = random;
    this.timers = timers;
    this.limits = { ...PEER, ...limits };
    this.onEvent = onEvent;
    this.peers = new Set();
    // The secrets the askers' waits are drawn from (shown.js; the wallet service uses the same).
    this.askers = new Askers();
    // The bytes of the answers in pieces being put together, and of the parts asked for.
    this.joinRoom = new PeerRoom(() => this.limits.joinBytes);
    this.server = null;
    this.sync = null;
    this.closed = false;
    this.closing = null;
    // The checks of payments' proofs that wait for their turn (#inTurn), by address
    // group, and how many run.
    this.turns = Object.fromEntries(['link', 'peer', 'stem'].map((what) => [what, { groups: new Map(), took: new Map(), passed: 0 }]));
    this.checking = 0;
    this.checkedAt = -Infinity;
    this.turnTimer = null;
    // Transactions and shares seen, by the hash of their bytes: 'stem' or 'open'. A copy of
    // what is seen is not read again, and a wallet that hands it in again is told the node
    // has it. So a transaction is seen only while the node holds it, on its stem or in its
    // mempool: one the mempool holds no more (out to make room, replaced, left out after a
    // reorg, mined) is seen no more (#out), and handed in again it is read again and taken
    // if the chain still takes it, or refused with the chain's own reason: a wallet is told ok
    // only for a send the node holds.
    this.seen = new Map();
    // The transactions in the open, by their digest: the hash of their bytes (`seen`'s key).
    this.opened = new Map();
    // What is in the open, by the hash of its bytes: the id of its entry in the pool that holds
    // it (a transaction's digest, a share's id, hex). Asked whether an entry is shown to a peer
    // before its bytes are read (#openShown). No more of them than are seen.
    this.openKeys = new Map();
    // Transactions peers sent in the open that the mempool had no room for (#noRoom), and
    // the count of transactions that have left the mempool.
    this.full = new Map();
    this.outs = 0;
    // Shares that came before their time (#aheadOfTime), by address group and header: until when each is
    // passed over, by the node's clock.
    this.ahead = new Map();
    if (this.node.mempool) this.node.mempool.onOut = (tx) => this.#out(tx);
    // What is in its stem phase here: id -> { kind, wire, value, keys, own (this node's or an
    // own peer's), from (the address group of the peer that gave it), avoid (the groups it does
    // not go to), slot, edge, timer, sent }. Held aside from the mempool and the
    // share pool: nothing reads it but the stem itself.
    this.stem = new Map();
    // The time left for checks (limits.checkMsPerSec) of the peers that came and of the
    // peers that were dialled, each side with when it was last added to (full at first), and
    // the dearest check made in this window of time and in the one before (#checkCost).
    this.checkTime = { in: { ms: Infinity, at: now() }, out: { ms: Infinity, at: now() }, cost: { at: now(), cur: 0, prev: 0 } };
    this.considerTimer = null;
    // The nullifiers the held transactions show, each with the ids (a set) of those that show
    // it. Several payments of one coin may be held, each a stem of its own; nothing here
    // compares one with another.
    this.stemKeys = new Map();
    // Stems refused a short while ago, by the address group that gave them and their id: { reason, until, tip }.
    this.rejects = new Map();
    // Keys that sent false data, key -> until. A clean drop is not entered.
    this.falseUntil = new Map();
    // The keys ('host:port') of peers that are not held off (#holdFalse): a pool's own node
    // above it, on its own machine.
    // The connection that was at fault is hung up on all the same. (Not in the node's own
    // release, v11.3.1: the pool's copy of this file has it.)
    // Only an address of this machine may be named ('host:port', its host a loopback address): a
    // node afar is held off as any peer is, whoever asks.
    const here = (k) => {
      if (typeof k !== 'string') return false;
      const at = k.lastIndexOf(':');
      const p = Number(k.slice(at + 1));
      return at > 0 && /^[0-9]{1,5}$/.test(k.slice(at + 1)) && p >= 1 && p <= 65535 && loopback(plainAddr(k.slice(0, at)));
    };
    if (!Array.isArray(unheld) || !unheld.every(here)) throw new Error('qr_peers');
    this.unheld = new Set(unheld);
    if (typeof allBeside !== 'boolean') throw new Error('qr_peers');
    this.allBeside = allBeside;
    // nodeAbove: the key ('host:port') of a pool's own node above it, or null; only a pool
    // names one (pool/NODE-FILES.md). While that node is linked, what another peer itself
    // names or gives is not taken: a sync is followed of that node alone (#othersLead, #race;
    // a block of its run may still be asked of another peer, #pump), and a block another
    // peer gives fresh is not read (#onCompact, #assemble). The pool gives work on the chain its own
    // node holds.
    if (nodeAbove !== null && (typeof nodeAbove !== 'string' || nodeAbove === '')) throw new Error('qr_peers');
    this.nodeAbove = nodeAbove;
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

  // Would a dial of the address be made now? Not by a closed node, one with no place free,
  // or to an address that is a peer or is being dialled already. (For the one that keeps
  // count of dials that failed: a dial that was never made did not fail.) look: for a look
  // (probe), which takes no place and is made at the address of a peer too (a peer that came
  // is known, on one machine, by the port it says it listens on, and the look is how the
  // node sees that it does): not while another look is on its way, wherever to, nor at an
  // address that is being dialled.
  mayDial(host, port, look = false) {
    const key = `${host}:${port}`;
    // (A look is never a peer and lasts a moment: one at a time is made whatever places are
    // taken, so that a node with no place free still sees the nodes it is told of.)
    if (look) return !(this.closed || this.looks > 0 || this.dialling.has(key));
    return !(this.closed || this.#taken() >= this.limits.maxPeers - this.#keptFree() || this.dialling.has(key) || [...this.peers].some((p) => p.key === key));
  }

  // The addresses this node dialled and found to be itself since this was last asked
  // ('host:port', at most 64): each is handed over once.
  selves() {
    const found = [...this.own];
    this.own.clear();
    return found;
  }

  // Dial a peer. Resolves to its key once hellos are exchanged, or to null.
  // stem: false for a peer that is dialled to be heard and counted only (a pool's seed
  // nodes, Owner GO C-1187): it is never a stem edge, so nothing in its stem phase here,
  // this node's own or passed on, goes to it. What is in the open it is told as any peer.
  // found: true for a peer this node knows only from peer exchange (sentinel/src/discovery.js):
  // nobody chose it. So is a seed at a node whose operator named a peer: the named ones alone
  // were chosen there. It is a stem edge for what others gave along the stem, and for this
  // node's own only where no node was chosen, or none that was came up in time (#ownRule).
  connect(host, port, { stem = true, found = false, unless = null } = {}) {
    if (!this.mayDial(host, port)) return Promise.resolve(null);
    return this.#dial(host, port, (socket, done) => {
      const peer = this.#attach(socket, true, host, port);
      peer.found = found === true;
      // (`unless`: a found peer that is a chosen one where its socket is joined to this
      // address. A seed dialled by its name is the node the release chose only at the address
      // the release ships: whatever else the name service names for it is a node that was
      // found, and no first hop of this node's own payments. Through a proxy, which looks the
      // name up itself, the address is not known here: found. Known before anything is sent.)
      if (peer.found && typeof unless === 'string' && this.proxy === null) {
        const joined = () => {
          if (typeof socket.remoteAddress === 'string' && plainAddr(socket.remoteAddress) === plainAddr(unless)) peer.found = false;
        };
        if (socket.connecting) socket.once('connect', joined);
        else joined();
      }
      peer.noStem = stem !== true;
      if (peer.gone) done(null);
      else peer.waiting = done;
    }, null);
  }

  // Is a node of this chain at the address? The address is dialled and greeted, and the link
  // is closed at once: it is never a peer (nothing is asked of it or told to it, and list()
  // does not name it). Resolves to true when its greeting is of this node's version and
  // genesis, to false when it is not or nothing answers, and to null when the look was not
  // made at all (another look on its way, the address being dialled, the node closed). For an
  // address this node was told of and has not dialled (the book's `heard`).
  probe(host, port) {
    if (!this.mayDial(host, port, true)) return Promise.resolve(null);
    this.looks += 1;
    const over = (v) => {
      this.looks -= 1;
      return v;
    };
    return this.#dial(host, port, (socket, done) => {
      const peer = this.#attach(socket, true, host, port, true);
      // (Refused a place as it came: the look was not made.)
      if (peer.gone) done(null);
      else peer.probe = done;
    }, false).then(over, (e) => {
      over();
      throw e;
    });
  }

  // A socket to the address, given to `attach` with the dial's own `done`: at once, or (with a
  // proxy) when the proxy has joined it to the peer. `none`: what a dial that came to nothing
  // resolves to.
  #dial(host, port, attach, none) {
    return new Promise((done) => {
      if (this.proxy === null) return attach(net.connect(port, host), done);
      const key = `${host}:${port}`;
      this.dialling.add(key);
      return socksConnect({ proxy: this.proxy, host, port, timeoutMs: this.limits.proxyMs, dials: this.proxyDials }).then((socket) => {
        this.dialling.delete(key);
        if (!this.closed) return attach(socket, done);
        socket.destroy();
        return done(none);
      }, () => {
        this.dialling.delete(key);
        done(none);
      });
    });
  }

  list() {
    return [...this.peers].filter((p) => p.hello).map((p) => ({ key: p.key, outbound: p.outbound, height: p.tip.height, work: p.tip.work }));
  }

  // Where the peers are, for the one that chooses whom to dial (the node's own program):
  // [{ key, outbound, host, listens }]. host: the peer's address. listens: where a peer that
  // came says it listens, as 'host:port', when it told this node (getAddrs); null otherwise.
  places() {
    // (addr: the address the socket of a dialled peer is joined to, when no proxy is between:
    // for a peer dialled by name, the address the name gave.)
    return [...this.peers].filter((p) => p.hello).map((p) => ({ key: p.key, outbound: p.outbound, host: plainAddr(p.host), listens: p.listens, addr: p.outbound && this.proxy === null && typeof p.socket.remoteAddress === 'string' ? plainAddr(p.socket.remoteAddress) : null }));
  }

  // The keys of the peers this node gave its tip to, for one who watches a node (a pool's
  // count of the nodes online). A block that is given is not answered, so such a peer's own
  // word of its tip (list) is still the block before. It is taken to have the block when it
  // was at the block before, by its own word or by this same reckoning, until its own word
  // says where it is (#tell). Nothing of a sync or of what is asked of a peer reads this.
  // (Not in the node's own release, v11.3.1: the pool's copy of this file has it, as the
  // pool's copy had before.)
  givenTip() {
    const id = this.node.tip.id;
    return [...this.peers].filter((p) => p.hello && p.given !== null && p.given.equals(id)).map((p) => p.key);
  }

  // Whether blocks that go on this node's tip have come from a peer and wait to be taken: their
  // proofs are being checked beside the thread (#proofsAhead), or they are taken a few at a
  // time (#rest). Read only: nothing of a sync or of what is asked of a peer reads it. (For a
  // pool, pool/NODE-FILES.md: a block a worker of the pool finds in those seconds is at a height the
  // chain has a block for already.)
  checkingAhead() {
    const s = this.sync;
    return Boolean(s && s.mode === 'extend' && (s.checking || s.resting) && this.node.height === s.fork + s.next);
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

  // Close the peer layer. Plainly, what is held on the stem is let go, as at any node: its stop
  // tells no peer what it held, and whoever else holds a stem opens it after its wait.
  // openHeld (a pool, for the shares of its own miners; never a node that holds payments of a
  // wallet): the shares of this node's own that it still holds are opened first and its peers are
  // told of them, and of every share in the open they still wait to be told of, and the close
  // waits until that is sent: a stop tells the shares still held before the links go. A peer
  // gives no word that it took a share, so they are told no faster than a node reads them
  // (#heldPace), and the links stay as long as its reading takes.
  // No longer than mostMs in all. Resolves, with openHeld, to { held, sent, refused, unsent }:
  // how many of its own it held, how many of those were sent, how many the open refused (stale by
  // then), and the shares, as handed in, that no peer was sent: the caller's to keep.
  // (What a peer gave this node on the stem is not opened: that is the giver's to open.)
  // (openHeld is not in the node's own release, v11.3.1: the pool's copy of this file has it.
  // The places where the pool's copy differs are listed in pool/NODE-FILES.md.)
  close({ openHeld = false, mostMs = 60_000 } = {}) {
    if (this.closing) return this.closing;
    if (!openHeld || this.closed) return this.#closeNow();
    this.closing = this.#sendHeld(mostMs).then((told) => this.#closeNow().then(() => told));
    return this.closing;
  }

  // How shares are told at a stop: so many at once, then one in so many ms. A node reads what
  // comes in the open from the time for checks of the connection's side, and keeps up to
  // limits.unreadKeep unread for a connection; past that it does not read. Half of what it
  // keeps is sent at once; then one share in the time one side alone gives a check
  // (limits: r ms a second give r / (1 + r / 1000) of checking), the smaller side's.
  #heldPace() {
    const { shareCheckMs, checkMsPerSec, checkOutboundMsPerSec, unreadKeep } = this.limits;
    const r = Math.max(1, Math.min(checkOutboundMsPerSec, checkMsPerSec - checkOutboundMsPerSec));
    return { first: Math.max(1, Math.floor(unreadKeep / 2)), everyMs: Math.ceil((shareCheckMs * (1000 + r)) / r) };
  }

  // The pace #heldPace gives, for a pool that tells its node at a start of the shares it kept
  // over its stop (openShare): { first, everyMs }.
  heldPace() {
    return this.#heldPace();
  }

  async #sendHeld(mostMs) {
    const end = this.now() + mostMs;
    const pause = (ms) => new Promise((done) => {
      const timer = this.timers.set(() => { this.waits.delete(timer); done(); }, ms);
      this.waits.add(timer);
    });
    // (The peers a stem may go to: one this node dialled to hear blocks from alone, `noStem`, is
    // told of a share as of any in the open, at the wait it is shown it by, and a stop waits for
    // none of them. Told at once and in order, such a peer would learn which shares are this
    // node's own.)
    const linked = () => [...this.peers].filter((p) => p.hello && !p.gone && !p.noStem);
    // A block this node told a moment ago: the peer may still ask for a part of it (a seat it
    // lacks), so the link stays that little while.
    const blockTold = async () => {
      const till = Math.min(end, (this.toldAt ?? -Infinity) + BLOCK_TOLD_STAY_MS);
      while (!this.closed && this.now() < till && linked().length > 0) await pause(50);
    };
    // (In an order drawn anew, not the order they were taken in: a peer that is told of them one
    // after another learns nothing of when each came to this node.)
    const own = [...this.stem.values()].filter((s) => s.own && s.kind === 'share');
    for (let i = own.length - 1; i > 0; i--) {
      const j = Math.floor(this.random() * (i + 1));
      [own[i], own[j]] = [own[j], own[i]];
    }
    const told = { held: own.length, sent: 0, refused: 0, unsent: [] };
    if (linked().length === 0) {
      told.unsent = own.map((s) => s.wire);
      this.onEvent({ type: 'held_sent', held: told.held, sent: 0, refused: 0, unsent: told.unsent.length });
      return told;
    }
    // Tell every linked peer of the share in the open under this key now, and surely: with no
    // room on a link it waits for room there (#tellsAgain), not for the wait the peer is shown it by.
    const tellNow = (key) => {
      let to = 0;
      for (const p of linked()) {
        const telling = p.tells.get(key);
        if (telling === undefined || telling.kind !== 'share') continue;
        const sure = { ...telling, sure: true };
        p.tells.set(key, sure);
        this.#tellNow(p, sure);
        to += 1;
      }
      return to;
    };
    // (With no link left nothing was taken by one.)
    const flushed = () => {
      const l = linked();
      return l.length > 0 && l.every((p) => p.tellsWait.size === 0 && p.link.queued === 0);
    };
    const { first, everyMs } = this.#heldPace();
    // First what is in the open here already and waits to be told (a share is shown to a peer
    // some seconds after it is opened, limits.fluffMeanMs), then this node's own held.
    const waiting = new Set();
    for (const p of linked()) for (const [key, t] of p.tells) if (t.kind === 'share') waiting.add(key);
    const turns = [...[...waiting].map((key) => ({ key })), ...own.map((s) => ({ s }))];
    if (turns.length === 0) {
      // (Nothing to tell: a link that takes nothing holds no stop.)
      await blockTold();
      this.onEvent({ type: 'held_sent', held: 0, sent: 0, refused: 0, unsent: 0 });
      return told;
    }
    const ownTold = [];
    const faulted = [];
    let n = 0;
    let through = 0;
    for (const turn of turns) {
      if (this.closed || this.now() >= end || linked().length === 0) break;
      if (n >= first) await pause(everyMs);
      if (this.closed) break;
      if (turn.key !== undefined) {
        if (tellNow(turn.key) > 0) n += 1;
        continue;
      }
      const { s } = turn;
      if (this.stem.get(s.id) !== s) {
        // (Opened meanwhile, by a peer's copy or its own wait: it is in the open, and told as such.)
        const key = this.openKeys.get(s.id);
        if (key !== undefined) tellNow(key);
        ownTold.push(s);
        n += 1;
        continue;
      }
      let r;
      try {
        r = this.#open(s.id);
      } catch (e) {
        this.onEvent({ type: 'error', reason: String(e?.message ?? e) });
        r = { ok: false, reason: 'node_fault' };
        // (This node's own fault, no verdict on the share: it is held no more and no peer was
        // told of it. It is given back, for the caller to keep.)
        faulted.push(s);
      }
      if (r?.ok) {
        const key = this.openKeys.get(s.id);
        if (key !== undefined) tellNow(key);
        ownTold.push(s);
        n += 1;
      }
      if (flushed()) through = ownTold.length;
    }
    // Until every link has taken what it was told; then for as long as the peer reads what it kept.
    while (!this.closed && this.now() < end && linked().length > 0 && !flushed()) await pause(20);
    if (flushed()) through = ownTold.length;
    // The peer keeps up to `first` of what it was told unread and reads one in everyMs: the link
    // stays that long. Where the time runs out or the link goes before, the last told count as
    // not sent, as many as the peer may not have read: the caller keeps them.
    const kept = Math.min(n, first);
    const from = this.now();
    const until = Math.min(end, from + kept * everyMs);
    while (n > 0 && !this.closed && this.now() < until && linked().length > 0) await pause(Math.min(50, everyMs));
    const unread = Math.max(0, kept - Math.floor((this.now() - from) / everyMs));
    told.sent = Math.max(0, through - unread);
    await blockTold();
    const done = new Set(ownTold.slice(0, told.sent));
    // (Given back: what is still held, what was told and may be unread, and what came into the
    // open by another way meanwhile, a peer's copy or its own wait, which no peer was told of at
    // once; and what this node failed to open by a fault of its own. What is left is what the
    // node's rules refused by then: stale.)
    told.unsent = own.filter((s) => !done.has(s) && (this.stem.get(s.id) === s || ownTold.includes(s) || faulted.includes(s) || this.openKeys.has(s.id))).map((s) => s.wire);
    told.refused = told.held - told.sent - told.unsent.length;
    this.onEvent({ type: 'held_sent', held: told.held, sent: told.sent, refused: told.refused, unsent: told.unsent.length });
    return told;
  }

  #closeNow() {
    this.closed = true;
    this.turnsOver();
    if (this.sync) this.#aheadEnd(this.sync);
    for (const cut of [...this.proxyDials]) cut();
    this.hadBy.clear();
    for (const p of [...this.peers]) this.#drop(p, 'closing');
    for (const timer of this.waits) this.timers.clear(timer);
    this.waits.clear();
    if (this.epoch) this.timers.clear(this.epoch.timer);
    this.stem.clear();
    this.stemKeys.clear();
    this.rejects.clear();
    this.ahead.clear();
    this.full.clear();
    this.falseUntil.clear();
    return new Promise((done) => {
      if (!this.server) return done();
      return this.server.close(() => done());
    });
  }

  #attach(socket, outbound, host, port, look = false) {
    // Where a peer that comes is put: in a place kept for it, among the others, or nowhere.
    const place = this.closed ? { refusal: 'closed', own: false } : outbound ? { refusal: null, own: false } : this.#place(host);
    const owed = place.own ? 0 : this.#checkCost();
    const peer = {
      own: place.own,
      // A mark for this connection alone, sent in its greeting: by the mark of a dial of its
      // own a node knows a connection to itself. Nothing in a greeting lasts beyond the
      // connection (C-852: a node has no identity).
      nonce: peerNonce(this.addrs !== null),
      probe: null, look: look === true, listens: null, addrsAsked: false, addrsGave: null,
      socket, outbound, host, port, key: outbound ? `${host}:${port}` : null, hello: null, tip: { id: null, height: 0, work: 0n }, given: null,
      known: new Remembered(this.limits.knownMax), stuck: null, pace: { bytes: 0, ms: 0 }, pingOut: false, cancelled: false, checking: false, piece: false, controlQueued: 0, headersWait: null, stemsWait: new Set(), tells: new Map(), tellsWait: new Set(), serve: this.serveRoom.holder(), part: this.joinRoom.holder(), queue: [], relayQueued: 0, relaying: false, relayMissed: false, join: this.joinRoom.holder(), tokens: { msgs: this.limits.msgBurst, bytes: this.limits.byteBurst, stems: this.limits.stemBurst, opens: this.limits.stemBurst, at: this.now() }, egress: { bytes: this.limits.serveStartBytes, at: this.now(), timer: null, blocks: this.limits.serveStartBlocks, blocksAt: this.now(), blocksTimer: null }, checkTime: { ms: -owed, at: this.now(), owes: !place.own }, headTime: { ms: -Math.min(this.limits.headCheckBurstMs, owed), at: this.now() }, later: [], laterBytes: 0, laterTimer: null, asked: null, chunks: null, pending: null, waiting: null, behind: null, heard: this.now(), pinged: null, gone: false,
    };
    const refusal = place.refusal;
    if (refusal !== null || (!look && this.#taken() >= this.limits.maxPeers - (place.own ? 0 : this.#keptFree()))) {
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
        this.#send(peer, { t: T.hello, v: this.limits.version, genesis: this.node.genesis.id, tip: this.node.tip.id, height: this.node.height, work: this.node.work, port: loopback(peer.host) && !look ? this.port : 0, nonce: peer.nonce });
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
        if (peer.hello && peer.asked && !peer.asked.checking && !peer.gone) this.#within(peer, this.limits.requestMs);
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

  // The places taken. A look is not a peer and takes none: the pool's kept place is its own
  // while a look is on its way.
  #taken() {
    let n = 0;
    for (const p of this.peers) if (!p.look) n += 1;
    return n;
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
    if (peer.tellsWait.size > 0) this.#later(() => !peer.gone && this.#tellsAgain(peer), 0);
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
    const blocksWait = () => this.#blocksWait(peer);
    const had = () => this.#blocksHad(peer);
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
        // A block is paid in blocks too: until the connection owes none, it waits.
        if (make.block) {
          while (blocksWait()) yield null;
          if (!peer.own) peer.egress.blocks -= 1;
          // (And it is one block more that its address group has had: blocksTimes.)
          had();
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

  // The same for the blocks a connection is sent (limits.serveInBlocksPerSec).
  #blocksWait(peer) {
    if (peer.own || peer.gone) return false;
    const e = peer.egress;
    const { serveInBlocksPerSec, serveOutBlocksPerSec, serveBurstBlocks } = this.limits;
    let rate = serveOutBlocksPerSec;
    if (!peer.outbound) {
      let came = 0;
      for (const p of this.peers.values()) if (!p.outbound && !p.own && !p.gone) came += 1;
      rate = serveInBlocksPerSec / Math.max(1, came);
    }
    const now = this.now();
    if (e.blocks < serveBurstBlocks) e.blocks = Math.min(serveBurstBlocks, e.blocks + (Math.max(0, now - e.blocksAt) * rate) / 1000);
    e.blocksAt = now;
    if (e.blocks >= 0) return false;
    if (e.blocksTimer === null) {
      e.blocksTimer = this.#later(() => {
        e.blocksTimer = null;
        if (!peer.gone) peer.link.resume();
      }, Math.max(1, Math.ceil((-e.blocks * 1000) / rate)));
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
  // every run it has, whoever gave it, from when they come and whether or not their work is
  // shown yet (128 bytes each), and the blocks that wait, where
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
    // (Hashes being made for headers it sent, #headersShow: given up with the ask.)
    const ahead = peer.asked?.ahead;
    if (ahead) {
      peer.asked.ahead = null;
      ahead.drop();
      // (What its work took so far is its own, at once: a peer that leaves and comes again
      // finds it counted.)
      const ms = peer.asked.spent?.() ?? 0;
      if (ms > 0) this.#charge(peer, null, ms);
    }
    peer.asked = null;
    peer.chunks = null;
    this.joinRoom.drop(peer.join);
  }

  // The link ended (for any reason, here or there).
  #closed(peer, reason) {
    if (peer.gone) return;
    peer.gone = true;
    this.peers.delete(peer);
    if (peer.addrsTimer) {
      this.timers.clear(peer.addrsTimer);
      this.waits.delete(peer.addrsTimer);
      peer.addrsTimer = null;
    }
    // What was being served to it is held no more.
    this.serveRoom.drop(peer.serve);
    this.serveCache.drop(peer);
    this.joinRoom.drop(peer.part);
    this.#answered(peer);
    peer.pending = null;
    peer.later = [];
    peer.laterBytes = 0;
    this.turnsOver();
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
    if (peer.probe) peer.probe(false);
    peer.probe = null;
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
    } else if (this.nodeAbove !== null && peer.key === this.nodeAbove) {
      // (A pool's node above went, with no sync on: the other peers may lead now, and one
      // that named more before is asked at once, not at its next word.)
      this.#consider();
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
    if (typeof key !== 'string' || key.length === 0 || this.unheld.has(key)) return;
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
    this.#steady();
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
    t.opens = Math.min(this.limits.stemBurst, t.opens + dt * this.limits.stemsPerSec);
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
        case T.getAddrs: return this.#onGetAddrs(peer, msg);
        case T.addrs: return this.#onAddrs(peer, msg);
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
      // (Known for its own: the one that picks addresses to dial is told, selves(). Only when
      // the greeting came in on a link that came: a dial to oneself comes in as well as goes
      // out, and whoever answers two dials can say the nonce of the first back on the second.)
      if (!peer.outbound) {
        this.own.delete(own.key);
        this.own.add(own.key);
        if (this.own.size > 64) this.own.delete(this.own.values().next().value);
      }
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
    if (peer.probe) {
      // A look at an address, and no more (probe): what its greeting says, and the link ends.
      const { probe } = peer;
      peer.probe = null;
      this.#drop(peer, 'probe');
      return probe(msg.v === this.limits.version && msg.genesis.equals(this.node.genesis.id));
    }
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
    peer.given = null;
    peer.known.add(hex(msg.tip));
    this.#alive(peer);
    this.onEvent({ type: 'peer', key: peer.key, outbound: peer.outbound });
    if (peer.waiting) peer.waiting(peer.key);
    peer.waiting = null;
    if (peer.outbound && this.stem.size > 0) this.#later(() => this.#retryHeld(), this.#wait(this.limits.fluffMeanMs, this.limits.fluffMaxMs));
    this.#askAddrs(peer);
    return this.#consider();
  }

  // ---- the addresses of other nodes ----------------------------------------------------

  // A peer this node dialled, whose greeting says it speaks of addresses, is asked for some:
  // now, and every `addrsAskMs` while the link lasts. Only such a peer: one that came may be
  // anyone, and what a node learns of the network it learns from where it chose to dial.
  #askAddrs(peer) {
    if (this.addrs === null || this.closed || peer.gone || !peer.outbound || !peerSpeaksAddrs(peer.hello.nonce)) return;
    peer.addrsAsked = true;
    const port = this.addrs.port();
    this.#send(peer, { t: T.getAddrs, port: Number.isInteger(port) && port > 0 && port <= 65535 ? port : 0 });
    peer.addrsTimer = this.#later(() => this.#askAddrs(peer), this.limits.addrsAskMs);
  }

  // The node's clock, less every step back it was seen to make (looked at with each frame
  // that comes, so a step is seen within the time between two frames).
  #steady() {
    const now = this.now();
    if (now < this.clockAt) this.clockBack += this.clockAt - now;
    this.clockAt = now;
    return now + this.clockBack;
  }

  // Asked by a peer that dialled this node. A node that does not speak of addresses never
  // said it does, and a node asks only one that came to it: any other asking is what no
  // honest node sends, and so is one that comes too soon after the last. The port the asker
  // names is where it says it listens, at the address it came from: the book hears of it
  // from the peer itself, and it is passed on to no one until this node has dialled it.
  #onGetAddrs(peer, msg) {
    if (this.addrs === null || peer.outbound) return this.#fault(peer, 'unasked_getAddrs');
    // (By a clock that does not go back: a wall clock that was set back is no fault of the peer's.)
    const now = this.#steady();
    if (peer.addrsGave !== null && now - peer.addrsGave < this.limits.addrsEveryMs) return this.#fault(peer, 'addrs_often');
    peer.addrsGave = now;
    const host = plainAddr(peer.host);
    if (msg.port !== 0) {
      peer.listens = `${host}:${msg.port}`;
      this.addrs.heard([{ host, port: msg.port }], host);
    }
    const most = Math.max(0, Math.min(this.limits.addrsMost, PEER.addrsMost));
    const out = [];
    for (const x of this.addrs.give({ host, port: msg.port })) {
      if (out.length >= most) break;
      const a = peerAddrBytes(x.host);
      if (a !== null && Number.isInteger(x.port) && x.port > 0 && x.port <= 65535) out.push({ a, port: x.port });
    }
    return void this.#send(peer, { t: T.addrs, addrs: out });
  }

  // The answer of a peer this node asked. Unasked, it is what no honest node sends.
  #onAddrs(peer, msg) {
    if (this.addrs === null || !peer.addrsAsked) return this.#fault(peer, 'unasked_addrs');
    peer.addrsAsked = false;
    this.addrs.heard(msg.addrs.map((x) => ({ host: peerAddrText(x.a), port: x.port })), plainAddr(peer.host));
    return undefined;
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
    peer.given = null;
    peer.known.add(hex(msg.tip));
    return this.#consider();
  }

  // Tell every peer where this node's chain now ends. (A peer the node is now level with, and
  // has not asked yet, is asked for what it holds in the open: #askHeld.)
  #announce() {
    for (const p of this.peers) if (p.hello) this.#send(p, { t: T.tip, tip: this.node.tip.id, height: this.node.height, work: this.node.work }, true);
    this.#stemOver();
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

  // A pool's own node above it (nodeAbove) is linked.
  #aboveLinked() {
    if (this.nodeAbove === null) return false;
    for (const p of this.peers) if (p.key === this.nodeAbove && p.hello && !p.gone) return true;
    return false;
  }

  // This sync is not one of the node above alone, while that node is linked: a peer beside it
  // was asked for its headers, or leads. (Never so on a node that names no node above. By the
  // leader's key: the node above may have gone and be linked anew while its blocks are checked.)
  #othersLead(s) {
    if (!this.#aboveLinked()) return false;
    if (s.phase === 'headers') return [...s.heads.keys()].some((p) => p.key !== this.nodeAbove);
    // (A run of the node above whose leader went: kept while its blocks are checked or taken,
    // which needs no peer. Past that it is asked of the node above anew, as that node is now:
    // its tip may be another, and the run would else be left to the seeds that are on it.)
    return s.leadKey !== this.nodeAbove || (s.lead === null && !s.checking && !s.resting);
  }

  #considerSync() {
    // (A pool's node, its node above linked: a sync begun with another peer ends here, with
    // what was being checked for it, and no one is at fault or passed over for it. The next
    // one asks the node above alone, #race.)
    if (this.sync && this.#othersLead(this.sync)) {
      const s = this.sync;
      this.sync = null;
      this.#aheadEnd(s);
    }
    // (A sync whose blocks wait for work ahead, while the node has moved another way: the work
    // is given up now, also where no further block of the sync is to come, #take.)
    if (this.sync && this.sync.phase !== 'headers' && this.#movedOn(this.sync)) return this.#syncEnd(null, true);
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
      // Proofs checked ahead of the blocks that wait (#proofsAhead): the check being made
      // now, or null, and what checks made before still hold for blocks not yet taken.
      // `resting`: set between two takes of a node that takes a few blocks at a time (#rest).
      checking: null, aheads: new Set(), resting: null,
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
      // (A pool's node asks its node above alone while that node is linked, nodeAbove.)
      const above = this.#aboveLinked();
      const named = [...this.peers].filter((p) => p.hello && !p.asked && !p.gone && !s.heads.has(p) && p.tip.work > this.node.work && p.stuck !== hex(p.tip.id) && (!above || p.key === this.nodeAbove));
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
        s.heads.set(p, { claimed: p.tip.work, tip: hex(p.tip.id), stated: null, run: null, fork: null, held: 0, base: 0n, work: 0n, done: false, led: false, locator });
        s.entered.add(p);
        this.#askHeaders(p, locator);
      }
    }
    if (s.heads.size === 0) {
      this.sync = null;
      this.#aheadEnd(s);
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
    // (Headers from a peer whose last are still being checked, #headersShow: not asked for.)
    if (peer.asked?.kind !== 'headers' || peer.asked.checking) return this.#fault(peer, 'unasked_headers');
    const s = this.sync;
    const head = s?.heads.get(peer);
    // Headers the node waits for no more (the sync they were asked in is over): not read.
    this.#answered(peer);
    if (!head) return this.#consider();
    return this.#headersRead(peer, msg, s, head);
  }

  // Is the block these headers go onto this node's no more (it took another chain since)?
  #headMoved({ base }) {
    return base.height > this.node.height || !base.id.equals(this.#idAt(base.height));
  }

  // Ask the peer for its headers from where the node is now: those it gave go onto a block
  // the node has left. No fault of the peer's.
  #askAnew(peer, head) {
    head.stated = null;
    head.latest = undefined;
    head.held = 0;
    head.fork = null;
    head.locator = this.#locator();
    return this.#askHeaders(peer, head.locator);
  }

  // The work of a whole run that states enough (`work`: with this node's chain up to the fork),
  // looked at a slice at a time, the heaviest headers first (QNode.showWork): the first header
  // that does not show its work ends it, and none after its slice is hashed. Only when all of
  // it is shown is there a run the sync can follow (`head.run`, `head.done`).
  // A node that does its dear work ahead has the hashes of each slice made off its one thread
  // first (QNode.hashesAhead). What is not made there is made on it, one at a time, and
  // whatever else waits runs after each HEADERS_TURN_MS of it.
  // While it goes on the peer counts as asked, with no time limit (its answer is here), so it
  // is asked nothing else. A sync that ended meanwhile, or let the run go, lets the check go,
  // and the peer can be asked again. The time it took, hashes and all, is the peer's. Several
  // peers' answers take their turns at the node's one queue of work ahead (QNode: #turn), and
  // headers that more than one of them sends are hashed once.
  #headersShow(peer, s, head, work) {
    const { stated } = head;
    const asked = { kind: 'headers', timer: null, checking: true, ahead: null, spent: null };
    peer.asked = asked;
    // The time this answer's own work took: from when each slice's hashes were begun (not from
    // when it came: it waits its turn behind other peers' work, which is not its own) until
    // they were checked. Charged to the peer, also when it leaves before the end.
    let worked = 0;
    let began = null;
    const spent = () => {
      const ms = worked + (began === null ? 0 : this.now() - began);
      worked = 0;
      began = null;
      return ms;
    };
    asked.spent = spent;
    // The first slice is one header, each one after it twice the last, up to `headersSlice`:
    // of headers that show no work the first is hashed and no other.
    let size = 1;
    const stale = () => this.closed || peer.gone || peer.asked !== asked || this.sync !== s || s.heads.get(peer) !== head;
    // The check is over: what it took is charged, and the peer's ask is ended.
    const end = (hashes = null) => {
      if (hashes && asked.ahead === hashes) {
        asked.ahead = null;
        hashes.drop();
      }
      const ms = spent();
      if (ms > 0) this.#charge(peer, null, ms);
      if (!this.closed && !peer.gone && peer.asked === asked) this.#answered(peer);
    };
    // Should it go on? If not it is ended here, with no fault. Let go: a peer that is still here
    // can be asked anew. Or the node took another chain, and what the headers go onto is its
    // block no more: the peer is asked again, from where the node is now (as #headersRead does
    // for an answer that comes after such a move). Or the node has come to as much work another
    // way: the run is of no use to it.
    const ended = (hashes) => {
      if (stale()) {
        const here = !this.closed && !peer.gone && peer.asked === asked;
        end(hashes);
        if (here) this.#consider();
        return true;
      }
      // A run with a header dated ahead of this node's clock ends with no verdict when all of
      // its work is shown (QNode.showWork). So once its first header has shown its work (one
      // that shows none is its peer's fault, whatever time it names) the run is followed no
      // further, and none of the rest is hashed for nothing.
      if (stated.shown > 0 && head.latest !== undefined && head.latest > this.node.now() + HEADER_AHEAD_MS) {
        end(hashes);
        this.#headersRefused(peer, 'block_time_ahead');
        return true;
      }
      const moved = this.#headMoved(stated);
      if (!moved && work > this.node.work) return false;
      end(hashes);
      if (moved) this.#askAnew(peer, head);
      else this.#raceOut(peer);
      return true;
    };
    const shown = (checked) => {
      // (The next slice after whatever else waits on the node's thread has run.)
      if (checked.ok && checked.run === null) return setImmediate(() => this.#own(peer, step));
      end();
      if (!checked.ok) return this.#headersRefused(peer, checked.reason);
      Object.assign(head, { stated: null, run: checked.run, work, done: true });
      return s.phase === 'blocks' ? this.#heavier(peer, head) : this.#choose();
    };
    // Look at the work of the next `count` headers, a turn of the thread at a time.
    const look = (count, hashes) => {
      if (began === null) began = this.now();
      const from = this.now();
      const had = stated.shown;
      const checked = this.node.showWork(stated, count, () => this.now() - from >= HEADERS_TURN_MS);
      worked += this.now() - began;
      began = null;
      const left = count - (stated.shown - had);
      if (checked.ok && checked.run === null && left > 0) {
        return setImmediate(() => this.#own(peer, () => (ended(hashes) ? undefined : look(left, hashes))));
      }
      if (hashes) {
        // (What no check asked for, the headers after one that did not hold, is kept no longer.)
        asked.ahead = null;
        hashes.drop();
      }
      return shown(checked);
    };
    const step = () => {
      if (ended(null)) return undefined;
      // (The first look is of one header, as the first slice is below.)
      if (!this.node.checksAhead) return look(stated.shown === 0 ? 1 : stated.length - stated.shown, null);
      const next = this.#timed(peer, null, () => this.node.unshown(stated, size));
      const hashes = this.node.hashesAhead(next, stated, () => {
        began = this.now();
      });
      asked.ahead = hashes;
      hashes.ready.then(() => this.#own(peer, () => {
        // (Let go meanwhile: a peer that went has had its hashes given up already, #closed.)
        if (ended(hashes)) return undefined;
        const count = size;
        size = Math.min(size * 2, this.limits.headersSlice);
        return look(count, hashes);
      }));
      return undefined;
    };
    return step();
  }

  // How high a chain that ends with this header may be by the time it names; null where it cannot be
  // read, or is none (#headersRead refuses it for that).
  #headersMost(header) {
    let timeMs;
    try {
      ({ timeMs } = decodeHeader(header));
    } catch {
      return null;
    }
    const since = timeMs - this.node.genesis.timeMs;
    return 2 * Number((since > 0n ? since : 0n) / BLOCK_INTERVAL_MS) + this.limits.headerSlack;
  }

  // An answer of headers, read. What a header shows without a hash is judged as it comes: it
  // joins the one before (the first, this node's block at the fork), has the difficulty the
  // rule gives, and leaves no pinned block. (Its time by this node's clock comes with its work.) The work its bits state is summed
  // (QNode.stateHeaders), and no hash of it is made before the run is whole and states as much
  // as its peer named, and more than this node has (#headersShow).
  #headersRead(peer, msg, s, head) {
    if (head.stated !== null && this.#headMoved(head.stated)) return this.#askAnew(peer, head);
    const have = head.stated === null ? 0 : head.stated.length;
    if (head.fork === null) {
      // The peer answered for the chain the node named when it asked. Where the node has
      // moved from the place the answer builds on since (it took another chain meanwhile),
      // the answer is of no use and no fault: the peer is asked again, from where the node
      // is now.
      const named = head.locator.find((at) => at.height === msg.from - 1);
      if (named && this.#headMoved({ base: named })) return this.#askAnew(peer, head);
      if (msg.from < 1 || msg.from > this.node.height + 1) return this.#raceOut(peer, 'headers_from');
      head.fork = msg.from - 1;
      head.base = head.fork === 0 ? 0n : this.node.store.head(head.fork).work;
    } else if (msg.from !== head.fork + have + 1) return this.#raceOut(peer, 'headers_from');
    // No more headers than the height the peer named, nor than their own times allow a chain: two
    // for each interval from the genesis to the last of them, and some to spare.
    const top = head.fork + have + msg.headers.length;
    const ceiling = this.#headersMost(msg.headers.at(-1));
    if (top > peer.tip.height || (ceiling !== null && top > ceiling)) return this.#raceOut(peer, 'headers_too_many');
    // Nor more than so many from a peer that came: what they name costs it nothing. That is no
    // fault of the peer's (an honest one answers a node that far behind with as many): its run is
    // followed no further, and it is left alone until its tip moves.
    if (!peer.outbound && have + msg.headers.length > this.limits.headersCame) return this.#raceOut(peer);
    // A run begins where it leaves this node's chain: the node's own blocks at its start, up to
    // the tip the node named when it asked, are no part of it. (Nor, while blocks are taken, any
    // above the place that run began: the runs of one chain begin at one place, #heavier.)
    const upTo = s.phase === 'blocks' ? Math.min(head.locator[0].height, s.fork) : head.locator[0].height;
    let { headers } = msg;
    const read = this.#timed(peer, null, () => {
      const own = have === 0 ? Math.min(this.node.ownFirst(headers, msg.from), upTo - head.fork) : 0;
      if (own > 0) {
        headers = headers.slice(own);
        head.stated = null;
        head.fork += own;
        head.base = this.node.store.head(head.fork).work;
      }
      return this.node.stateHeaders(headers, head.stated ?? head.fork);
    });
    if (!read.ok) return this.#headersRefused(peer, read.reason);
    head.stated = read.run;
    // (The latest time any of them names: #headersShow.)
    for (const h of headers) {
      const timeMs = h.readBigUInt64LE(100);
      if (head.latest === undefined || timeMs > head.latest) head.latest = timeMs;
    }
    // What the sync holds is one total, over all its peers (C-867 item 5: each peer's run
    // was counted alone, so the node held as many times the bound as it had peers).
    head.held += headers.length * 128;
    this.#heldWithin(s);
    if (s.heads.get(peer) !== head) return this.#consider();
    if (msg.headers.length === this.limits.maxHeaders) return this.#askMore(peer, s, head);
    // A peer that named more work than this node has, and has no header to show for it.
    // (Unless the node came to that work another way while it asked.)
    if (head.stated.length === 0) return this.#raceOut(peer, this.node.work >= head.claimed ? null : 'work_not_delivered');
    // The run is whole. With less work than the peer named it is no honest answer (a chain
    // only gains work): the peer is hung up on, and no block of the run is asked for.
    const work = head.base + head.stated.work;
    if (work < head.claimed) return this.#raceOut(peer, this.node.work >= head.claimed ? null : 'work_not_delivered');
    return this.#headersShow(peer, s, head, work);
  }

  // Ask a peer for the headers after those it gave. A peer that came is asked when it has time
  // for checks again (#checkTimeLeft), as for its first (#race); until then it counts as asked.
  #askMore(peer, s, head) {
    if (peer.outbound || this.#checkTimeLeft(peer) !== null) {
      const { height, id } = head.stated.tip;
      return this.#askHeaders(peer, [{ height, id }]);
    }
    const asked = { kind: 'headers', timer: null, checking: true, ahead: null, spent: null };
    peer.asked = asked;
    asked.timer = this.timers.set(() => {
      if (this.closed || peer.gone || peer.asked !== asked) return undefined;
      this.#answered(peer);
      return this.sync === s && s.heads.get(peer) === head ? this.#askMore(peer, s, head) : this.#consider();
    }, Math.min(1000, Math.max(20, Math.ceil(this.#checkWait(peer)))));
    return undefined;
  }

  // Headers that do not hold: their peer is at fault, unless it is this node that cannot judge
  // them yet (its clock, its hash).
  #headersRefused(peer, reason) {
    if (!noVerdict(reason)) return this.#raceOut(peer, reason);
    this.onEvent({ type: 'sync', key: peer.key, ok: false, reason, mode: null, height: this.node.height });
    return this.#raceOut(peer);
  }

  // Is what the sync holds within its bound? Where it is not, runs whose work is not shown are
  // let go until it is, and none that has shown its work: first the runs of peers that connected
  // to this node, then those of peers it dialled; of each, the longest first (of two as long,
  // the one of the peer asked last). No fault of the peer's: it is left alone until its tip
  // moves.
  #heldWithin(s) {
    while (this.syncHeld > this.limits.syncBufferBytes) {
      let out = null;
      for (const [peer, head] of s.heads) {
        if (head.done || head.held === 0) continue;
        if (out === null || (peer.outbound === out.peer.outbound ? head.held >= out.head.held : out.peer.outbound)) out = { peer, head };
      }
      if (out === null) return false;
      s.heads.delete(out.peer);
      if (this.node.work < out.head.claimed) out.peer.stuck = out.head.tip;
      this.onEvent({ type: 'sync', key: out.peer.key, ok: false, reason: 'sync_too_large', mode: s.mode, height: this.node.height });
    }
    return true;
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
    if (best === null || s.whole) return this.#syncEnd();
    // (It is asked for the blocks of its own run, whatever it was asked for before.)
    s.out.delete(best.peer);
    return this.#lead(best.peer, best.head);
  }

  // The sync follows this run of headers: its chain is the one whose blocks are asked for.
  // The other runs asked for are still read as they come.
  #lead(peer, head) {
    const s = this.sync;
    // (The node moved under the run since its first header was checked: begin afresh.)
    if (head.fork > this.node.height || !head.run.base.id.equals(this.#idAt(head.fork))) return this.#syncEnd();
    head.led = true;
    // (The hashes made ahead for the run given up are kept: its blocks may be given again,
    // and are then not hashed again.)
    this.#aheadEnd(s, true);
    Object.assign(s, { phase: 'blocks', lead: peer, leadKey: peer.key, claimed: head.claimed, tip: head.tip, run: head.run, fork: head.fork, work: head.work });
    Object.assign(s, { held: 0, next: 0, front: 0, have: new Map(), bytes: 0, asks: new Map(), back: [], top: 0, on: new Map() });
    // The blocks of the run the node has by now are not asked for (all of a chain that is taken
    // whole are).
    const own = s.whole ? 0 : this.node.ownFirst(head.run.headers, s.fork + 1);
    if (own === head.run.length) return this.#syncEnd();
    // How the chain is taken: on from the tip, as a branch the node may go over to, or (a
    // fork below what the node can go back to) whole, in place of its own.
    const at = s.fork + own;
    const depth = this.node.height - at;
    s.mode = depth === 0 ? 'extend' : !s.whole && this.node.index.has(hex(this.#idAt(at))) && depth <= REORG_MAX_DEPTH ? 'branch' : 'replace';
    if (s.mode === 'replace' && s.fork !== 0) return this.#whole();
    if (s.mode !== 'replace') Object.assign(s, { next: own, front: own, top: own });
    return this.#pump();
  }

  // Only a chain from genesis can take the place of the node's own: ask the peer whose
  // headers these are for all of it. (What other peers are still sending of the blocks
  // asked before is not read.)
  #whole() {
    const s = this.sync;
    const peer = s.lead;
    if (!peer || peer.gone || peer.asked) return this.#syncEnd();
    this.#aheadEnd(s);
    Object.assign(s, { phase: 'headers', open: false, whole: true, mode: 'replace', lead: null, asks: new Map(), have: new Map(), held: 0, back: [] });
    // (The other runs are of no use to a chain taken whole from one peer.)
    s.heads.clear();
    const locator = [{ height: 0, id: this.node.genesis.id }];
    s.heads.set(peer, { claimed: s.claimed, tip: s.tip, stated: null, run: null, fork: null, held: 0, base: 0n, work: 0n, done: false, led: false, locator });
    return this.#askHeaders(peer, locator);
  }

  // The sync is over. Where it ended with the node still short of the work named, the peer
  // whose headers it followed (when not at fault) and the peers that had not what they were
  // asked for are left alone until their tips move.
  // moved: the sync ends because this node moved another way (#movedOn). A pool's node above
  // is then not passed over for its tip: it is the one peer asked while it is linked
  // (nodeAbove), and its chain is asked for again at once.
  #syncEnd(fault = null, moved = false) {
    const s = this.sync;
    this.sync = null;
    this.#aheadEnd(s);
    if (this.node.work < s.claimed) {
      if (s.lead && !fault && !(moved && s.leadKey === this.nodeAbove)) s.lead.stuck = s.tip;
      // (A pool's node above is marked by the line before alone, at the run's tip: at a tip it
      // has named since, it is asked at once.)
      for (const p of s.out) if (!p.gone && p.key !== this.nodeAbove) p.stuck = hex(p.tip.id);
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
    // (A pool's node: a run that is the node above's no more is not asked on, #othersLead.)
    if (this.#othersLead(this.sync)) return this.#considerSync();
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
      // (While blocks that came wait to be taken, #proofsAhead and #rest, the node needs none
      // next: what waits is bounded then too.)
      if (range === null && s.top < total && s.top <= last && ((s.top === s.front && !s.checking && !s.resting) || s.bytes + s.asks.size * askBytes <= syncAheadBytes)) {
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
    // it has, or ends where it is. (Not while blocks that came are still to be taken:
    // #proofsAhead, #rest.)
    if (!s.checking && !s.resting && s.asks.size === 0 && (can.length === 0 || (free.length > 0 && wait === null))) return this.#fallBack();
    this.#lookAgain(wait);
    return undefined;
  }

  #onGetBlocks(peer, msg) {
    if (msg.count < 1) return this.#fault(peer, 'shape');
    // It has had more blocks than one connection is served in the time (limits.blocksTimes).
    // A peer of this machine is counted by itself, and is at fault. A peer from afar is
    // counted with its address group: the one that asks need not be the one that had them
    // (another node of a hosting range or behind one address, that is behind), so it is told
    // that there are none for it now, `gone`, as when a chain has moved, and no fault is laid.
    if (this.#blocksLeft(peer) < 0) return loopback(peer.host) ? this.#fault(peer, 'blocks_much') : this.#serve(peer, [null].values(), T.getBlocks);
    return this.#serve(peer, this.#blocksFor(msg), T.getBlocks);
  }

  // How many more blocks this peer may be sent before it has had too many: the most
  // (blocksTimes the chain as it is now, and blocksSpare) less what it was sent, which is
  // forgotten at the rate of the whole of it in blocksWindowMs. Below nothing: it has had
  // more. What was sent is counted for the peer's address group (an IPv4 /24, an IPv6 /48),
  // in memory: a peer from afar is known by the port its link came from, which is new each
  // time, so a count kept for the link alone would begin again with every new link. A peer
  // of this machine is counted by itself (peerBlocksGroup). It is a count of blocks sent and
  // nothing else: no peer is refused for it, and with time it is nothing. An own peer (the
  // pool on this machine) is not counted.
  #blocksLeft(peer) {
    if (peer.own) return Infinity;
    const most = this.limits.blocksTimes * this.node.height + this.limits.blocksSpare;
    return most - this.#hadOf(peer, most).used;
  }

  #hadOf(peer, most) {
    const group = peerBlocksGroup(peer.host, peer.hello ? peer.hello.port : 0, peer.key);
    const now = this.now();
    let h = this.hadBy.get(group);
    if (h === undefined) {
      // (Bounded: counts that time has brought to nothing go first, then the oldest.)
      if (this.hadBy.size >= this.limits.blocksGroups) {
        for (const [g, x] of this.hadBy) if (x.used - (Math.max(0, now - x.at) * most) / this.limits.blocksWindowMs <= 0) this.hadBy.delete(g);
        if (this.hadBy.size >= this.limits.blocksGroups) this.hadBy.delete(this.hadBy.keys().next().value);
      }
      h = { used: 0, at: now };
      this.hadBy.set(group, h);
    }
    h.used = Math.max(0, h.used - (Math.max(0, now - h.at) * most) / this.limits.blocksWindowMs);
    h.at = now;
    return h;
  }

  #blocksHad(peer) {
    if (peer.own) return;
    this.#hadOf(peer, this.limits.blocksTimes * this.node.height + this.limits.blocksSpare).used += 1;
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
      sent += yield Object.assign(make, { most, key: `block:${h}:${hex(id)}`, block: true });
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
        // it is. Runs of others that only state their work make room for it.)
        if (!this.#heldWithin(s)) {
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

  // The blocks of a sync that wait are held no more, or the sync is over: no check of their
  // proofs made ahead is waited for (it is given up, and its verifier process ended), what the
  // checks before it gave is let go of, and no take waits its turn.
  #aheadEnd(s, keep = false) {
    s.checking = null;
    s.resting = null;
    for (const handle of s.aheads) handle.drop(keep);
    s.aheads.clear();
  }

  // The proofs of blocks that wait their turn, checked ahead of the sync that takes them
  // (QNode.proofsAhead): off the node's one thread and many at a time, so that the node goes on
  // reading its peers, serving wallets and asking for the blocks after these while proofs are
  // checked, and takes the blocks without running the verifier for each proof in turn. One
  // check at a time, of one stretch at most. The blocks are taken when it ends (#take).
  #proofsAhead(s, unit, at) {
    // (Its time is counted from when the work begins: it waits its turn behind other work
    // ahead, a peer's headers being hashed, which is not this stretch's.)
    let from = null;
    let worked = 0;
    const token = {};
    s.checking = token;
    // (The reading of the blocks before any work begins is this stretch's too: of a block
    // the node remembers it refused, it is all the block costs.)
    const began = this.now();
    const handle = this.node.workAhead(s.run, at, unit.map((u) => u.served), () => {
      from = this.now();
    }, () => {
      if (from !== null) worked += this.now() - from;
      from = null;
    });
    // (Up to where its work began, if it began at once: from there it is counted above.)
    worked += (from ?? this.now()) - began;
    s.aheads.add(handle);
    handle.ready.then(() => this.#own(null, () => {
      // (The sync ended meanwhile, or holds these blocks no more: nothing waits.)
      if (this.sync !== s || s.checking !== token || this.closed) return handle.drop();
      s.checking = null;
      // (The time the check took: charged with the sync's own to a peer whose blocks do not
      // hold. `left`: how many of the blocks are still to be taken.)
      const ahead = { handle, ms: worked + (from === null ? 0 : this.now() - from), left: unit.length };
      for (const u of unit) u.ahead = ahead;
      return this.#take();
    }));
    // The blocks after these are asked for meanwhile.
    return this.#pump();
  }

  // More blocks wait in order, and the node has just taken some: the next are taken after
  // whatever else waits on the node's one thread has run (a wallet's question, a peer's).
  #rest(s) {
    const token = {};
    s.resting = token;
    setImmediate(() => this.#own(null, () => {
      if (this.sync !== s || s.resting !== token || this.closed) return;
      s.resting = null;
      this.#take();
    }));
    return this.#pump();
  }

  // A step of this node's own that runs later, outside the handling of a message (when work
  // done ahead has ended, between two takes): a fault of the node in it is an `error` event,
  // as in #handle, and the peer it was for, if any, is let go. It is never thrown where
  // nothing catches it.
  #own(peer, step) {
    try {
      return step();
    } catch (e) {
      this.onEvent({ type: 'error', key: peer?.key ?? null, reason: String(e?.message ?? e) });
      if (peer && !peer.gone) this.#drop(peer, 'error');
      return undefined;
    }
  }

  // The blocks of a sync that extends the node's chain wait (for work ahead, or between two
  // takes) and the node is no longer where the next of them goes: a block came another way.
  #movedOn(s) {
    return Boolean(s.checking || s.resting) && s.mode === 'extend' && this.node.height !== s.fork + s.next;
  }

  // Take the blocks that have come, in their order.
  #take() {
    const s = this.sync;
    // (A node that is closing takes nothing more and starts no check.)
    if (this.closed) return undefined;
    const total = s.run.length;
    // (The proofs of the blocks next in order are being checked ahead, or the node has just
    // taken some: they are taken when that ends, #proofsAhead, #rest.)
    // (Unless the node moved meanwhile, a block came another way: the work is given up now.)
    if (this.#movedOn(s)) return this.#syncEnd(null, true);
    if (s.checking || s.resting) return this.#pump();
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
      // (And of those only the ones whose proofs were checked ahead together, or not yet.)
      // A node that checks proofs ahead: of those, one stretch at most, checked ahead together
      // or not yet.
      const ahead = s.mode === 'extend' && this.node.checksAhead;
      for (let j = s.next; s.have.get(j)?.peer === first.peer && (s.mode === 'extend' || unit.length === 0) && (!ahead || (s.have.get(j).ahead === first.ahead && unit.length < this.limits.maxBlocksAsk)); j++) unit.push(s.have.get(j));
      // (How many places of the run this take answers for: the unit's, or all of a checked
      // stretch when it does not hold.)
      let gone = unit.length;
      let from = this.now();
      let r = { ok: true };
      if (s.mode === 'extend') {
        // The node moved while it was asking (a block came another way): start again.
        if (this.node.height !== s.fork + s.next) return this.#syncEnd(null, true);
        if (ahead) {
          // Their proofs are checked and the hashes of their seats made ahead first
          // (#proofsAhead), once.
          if (first.ahead === undefined) {
            // (No more blocks to a stretch than seat SEATS_AHEAD_MOST shares among them, one
            // block at least, whose seats are all made ahead: the hash of every seat is then
            // made ahead (where the node can make hashes ahead at all), and blocks whose seats show no work are refused before the seats of
            // the next stretch are hashed.)
            let seats = 0;
            let n = 0;
            for (; n < unit.length; n++) {
              const here = unit[n].served?.seats;
              seats += Array.isArray(here) ? here.length : 0;
              if (n > 0 && seats > SEATS_AHEAD_MOST) break;
            }
            unit.length = n;
            return this.#proofsAhead(s, unit, s.next);
          }
          // A few blocks at a time (#rest).
          unit.length = Math.min(unit.length, this.limits.takeBlocks);
          gone = unit.length;
        }
        const start = this.node.height;
        r = this.node.syncChain(s.run, (height) => unit[height - start - 1].served, { take: unit.length, skip: s.next });
        if (first.ahead) {
          first.ahead.left -= unit.length;
          if (!r.ok) {
            // The blocks checked with these are their giver's too, and are not taken.
            while (s.have.get(s.next + gone)?.ahead === first.ahead) gone += 1;
            // (The time their check took is the giver's.)
            from -= first.ahead.ms;
          }
          if (!r.ok || first.ahead.left <= 0) {
            // What no check of these blocks asked for is kept no longer, held or refused.
            first.ahead.handle.drop();
            s.aheads.delete(first.ahead.handle);
          }
        }
      } else {
        // A branch: each block whole, to the node's own fork choice. A block so far below the
        // top of the run that its proofs may be gone cannot be held as a branch where they
        // are, only taken with the whole chain, in place of the node's own: from the peer whose
        // headers these are. Any other block without its proofs is refused as in a chain that
        // extends the node's (proofs_pruned_early, #failed).
        const { served } = first;
        const bare = served.body.proofRoot !== undefined;
        if (bare && first.peer === s.lead && proofsPrunable(s.fork + s.next + 1, s.fork + total)) return this.#whole();
        let block = null;
        if (bare) r = { ok: false, reason: 'proofs_pruned_early' };
        else try {
          block = { header: s.run.headers[s.next], coinbase: served.coinbase, template: served.template, shares: served.shares, seats: served.seats, txs: blockTxs(served.body, this.node.proofFromWire), next: served.next };
        } catch (e) {
          r = { ok: false, reason: `malformed:${e.message}` };
        }
        if (block) {
          const taken = this.node.acceptBlock(block);
          if (!taken.ok && taken.reason !== 'block_known') r = taken;
        }
      }
      for (let j = s.next; j < s.next + gone; j++) {
        s.bytes -= s.have.get(j).size;
        s.have.delete(j);
      }
      if (!r.ok) return this.#failed(r, first.peer, this.now() - from, [s.next, s.next + gone - 1]);
      this.#syncPaced(unit);
      this.#stemOver();
      s.next += unit.length;
      const end = s.next - 1;
      last = { peer: first.peer, block: { header: s.run.headers[end], next: unit.at(-1).served.next } };
      if (ahead && s.next < total && s.have.has(s.next)) return this.#rest(s);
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
      // (So is the time of a block the clock refused, a share or a seat of it dated ahead:
      // no fault of the peer's is found, and the hashes it cost are its giver's to make up.)
      if (lateWork(r.reason)) this.#charge(giver, null, took);
      if (r.reason === 'proofs_pruned_early') {
        this.#charge(giver, null, took);
        // From a peer whose headers these are not, the sync does not end: the peer whose
        // headers they are did nothing, and may hold the block whole. The block is asked of
        // another, and this peer of no more in this sync (as if it had said `gone`).
        if (giver !== s.lead) {
          s.back.push(range);
          // (Nor are the other blocks of a branch it gave waited for.)
          if (s.mode === 'branch') {
            for (const [j, { peer, size }] of s.have) {
              if (peer !== giver) continue;
              s.have.delete(j);
              s.bytes -= size;
              s.back.push([j, j]);
            }
          }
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
    if (r.reorg) {
      this.toldAt = this.now();
      return this.#announce();
    }
    const tipId = headerId(block.header);
    const id = hex(tipId);
    const prev = decodeHeader(block.header).prev;
    const msg = shortBlock(block, this.node.proofWire, this.node.height, this.node.work);
    for (const p of this.peers) {
      if (!p.hello || p === from || p.known.has(id)) continue;
      p.known.add(id);
      // (For a close with openHeld alone: when this node last told a block.)
      this.toldAt = this.now();
      this.#send(p, msg, true);
      // (For givenTip alone: a peer that was at the block before this one is taken to have it.)
      const was = p.given ?? p.tip.id;
      p.given = was !== null && was.equals(prev) ? tipId : null;
    }
    this.#stemOver();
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
    peer.given = null;
    // (A pool's node, its node above linked, takes no block another peer gives of itself: it
    // is not read, and nothing is charged for it. The tip it names is kept, above. nodeAbove.)
    if (peer.key !== this.nodeAbove && this.#aboveLinked()) return undefined;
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
    // (A pool's node: a block another peer gave while the link to the node above was gone,
    // still being put together when that node is linked again, is not taken. No fault, and
    // the peer is free for the next thing. nodeAbove, #onCompact.)
    if (peer.key !== this.nodeAbove && this.#aboveLinked()) {
      peer.pending = null;
      return this.#consider();
    }
    const p = peer.pending;
    const want = { shares: [], seats: [], txs: [] };
    p.shares.forEach((s, i) => { if (s === null) want.shares.push(i); });
    p.seats.forEach((s, i) => { if (s === null) want.seats.push(i); });
    p.txs.forEach((tx, i) => { if (tx === null) want.txs.push(i); });
    // A node that waits for no proof on its thread (`allBeside`) and lacks a payment of the block
    // does not ask for it to take the block here: the block is left to a sync, which checks its
    // proofs as a list beside the thread (#take, #proofsAhead).
    if (want.txs.length > 0 && this.allBeside && this.node.checksAhead) {
      peer.pending = null;
      return this.#consider();
    }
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
    const from = this.now();
    // (Only a block on the node's tip: one on a branch may bring a whole branch to be
    // judged, most of it other peers' blocks.)
    const onTip = Buffer.isBuffer(block.header) && block.header.length >= 52 && block.header.subarray(4, 52).equals(this.node.tip.id);
    const r = this.node.acceptBlock(block);
    this.onEvent({ type: 'block', key: peer.key, ok: r.ok, reason: r.reason, asked: p.asked });
    if (r.ok) {
      this.#tell(block, peer, r);
      this.#askNamed(peer, block);
    } else {
      // The time a block that did not hold took is charged to its giver's connection, as a
      // sync's is (#failed), so that the next connection from there begins with that much
      // to make up (#checkCost): a block the clock refused too.
      // (Not a branch that was tried for this block and not taken: a branch may be most of
      // it other peers' blocks, owner ruling.)
      if (onTip && (blockFault(r.reason) || lateWork(r.reason))) this.#charge(peer, null, this.now() - from);
      if (blockFault(r.reason)) return this.#fault(peer, `block:${r.reason}`);
    }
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
  // from its mempool, never from its stem (#namedOf). And both sides keep to the asker's wait
  // (#seesOf): a transaction this node would not show the peer yet is asked for as one it does
  // not hold, and is left out of an answer; its telling comes to the peer in its own time.
  // `block`: its header and its list ({ header, next }).
  #askNamed(peer, block) {
    if (peer.gone || !peer.hello || peer.asked || peer.pending || block.next.length === 0) return undefined;
    // (A node that keeps what it asked for until its check, `allBeside`: not while some of an
    // earlier answer of this peer still waits. So one answer's worth at most waits for a peer:
    // no more than a fresh block counts, peerNamedMost.)
    if (peer.later.some((y) => y.sure === true)) return undefined;
    const id = headerId(block.header);
    if (this.node.height === 0 || !this.node.tip.id.equals(id)) return undefined;
    const held = new Set(this.node.mempool.shown(this.#seesOf(peer)).map((e) => e.id));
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
    // (An answer kept to serve from is one asker's, and only while the same is not shown to it,
    // and the same replaced copies are: another's waits are others, and its own end.)
    const sees = this.#seesOf(peer);
    const { mempool } = this.node;
    const shown = new Set(mempool.shown(sees).map((e) => e.id));
    const unshown = [...mempool.entries.filter((e) => !shown.has(e.id)), ...mempool.aside.filter((e) => shown.has(e.id))].map((e) => e.id).sort().join();
    const chosen = { ids: null };
    yield Object.assign(() => this.#namedOf(peer, msg, chosen), { most: () => peerNamedMost(msg.places.length), key: `named:${peerAskerGroup(peer.host)}:${hex(msg.id)}:${places}:${unshown}` });
  }

  // Of the places asked for, each transaction this node's mempool holds in the open (never
  // anything on its stem), in place order, as it goes on the wire; within what a fresh block
  // may count in all (peerNamedMost). A block this node has not: `gone`.
  #namedOf(peer, msg, chosen = { ids: null }) {
    const byId = this.#waitingById();
    if (chosen.ids === null) {
      const shown = new Set(this.node.mempool.shown(this.#seesOf(peer)).map((e) => e.id));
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
        if (e === undefined || !shown.has(e.id) || bytes + e.bytes > MAX_FRESH_BLOCK_BYTES) continue;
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
      // (A node that waits for no proof on its thread, `allBeside`: 'named', not true, #openRead.)
      this.#openRead(peer, x, true, this.allBeside ? 'named' : true);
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
  // Both are also only of what the peer's own wait is over for (#seesOf).
  // What an asker lacks and may not see yet it is told in the open when its wait is over
  // (#heldLater), whether it asks again or not.

  // Is an entry of the pools ({ id, since }) shown to this asker by now (shown.js)? As a rule
  // the pools answer by (QMempool.shown, SharePool.before). asker(): the secret of its address
  // group.
  #seesAs(asker) {
    return (e) => shownTo(asker(), e, Number(this.node.now()), this.limits);
  }

  #seesOf(peer) {
    return this.#seesAs(() => this.#askerOf(peer));
  }

  // Every transaction an answer may hold, by digest: those held, and the replaced copies kept
  // for the askers their replacement is not shown to yet (QMempool.shown).
  #waitingById() {
    const { mempool } = this.node;
    return new Map([...mempool.aside, ...mempool.entries].map((e) => [e.id, e]));
  }

  // In how many whole ms from now is `e` ({ id, since }) first shown to this peer (0: it is
  // now)? What tells a peer of an entry waits this long, so it is told at the moment every
  // link of its address group is shown the entry (#openIn, #heldLater).
  #shownIn(peer, e) {
    const wait = Math.ceil(shownWait(this.#askerOf(peer), e.id, this.limits));
    return Math.max(0, wait - (Number(this.node.now()) - e.since));
  }

  #askerOf(peer) {
    peer.asker ??= this.askers.of(this.#askerGroupOf(peer));
    return peer.asker;
  }

  #askerGroupOf(peer) {
    // (A peer dialled by name is of the place its name gave: the address its socket is joined
    // to, when no proxy is between, as places() reads it.)
    const named = peer.outbound && this.proxy === null && net.isIP(plainAddr(peer.host)) === 0;
    const joined = named && typeof peer.socket?.remoteAddress === 'string' && net.isIP(plainAddr(peer.socket.remoteAddress)) !== 0 ? peer.socket.remoteAddress : peer.host;
    return peerAskerGroup(joined);
  }

  // What this node remembers of something a peer gave it is remembered for that peer's address group: answered
  // from it, another could learn that this node, met at another of its addresses, is the one it was given to.
  #givenBy(peer, id) {
    return `${this.#askerGroupOf(peer)} ${id}`;
  }

  #askHeld(peer) {
    if (this.closed || !this.limits.askHeld || peer.gone || !peer.hello || peer.heldDone || peer.asked || peer.pending || peer.checking) return undefined;
    if (!peer.outbound && !peer.heldOwed) return undefined;
    if (!peer.tip.id.equals(this.node.tip.id)) return undefined;
    // (No time left for the checks this link brings: asked when it has some.)
    if (this.#checkTimeLeft(peer) === null) return this.#lookAgain(this.#checkWait(peer));
    const most = peerHeldMost();
    if (this.joinRoom.place(peer.join, Math.min(most, this.limits.chunkBytes), this.#greeted()) === null) return undefined;
    const got = (peer.heldGot ??= new Set());
    const have = this.node.mempool.byRate(this.#seesOf(peer)).slice(0, MAX_NEXT_ITEMS).map((e) => e.id);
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
    const given = (peer.heldGiven ??= { bytes: 0, done: false, later: new Map() });
    if (given.done) return this.#fault(peer, 'held_twice');
    peer.heldOwed = true;
    this.heldAsks = (this.heldAsks ?? 0) + 1;
    const key = `held:${this.heldAsks}`;
    const chosen = { ids: null };
    const wires = [Object.assign(() => this.#heldOf(chosen.ids ??= this.#heldPick(peer, given, msg)), { most: () => peerHeldMost(), key })];
    const served = this.#serve(peer, wires[Symbol.iterator](), T.getHeld);
    this.#askHeld(peer);
    return served;
  }

  // What this node's mempool holds in the open (never anything on its stem) besides what the
  // asker names, best rate first: as much as one frame holds, or the first alone when it is
  // longer; and no more, with what this link was given before, than a fresh block may count.
  // Nothing: the link has been given all there is to give (an asking after that is a fault).
  // What this peer's wait is not over for is left out as if it were not held, and told later
  // (#heldLater); its bytes count in what the link is given from then on.
  #heldPick(peer, given, msg) {
    const skip = new Set(msg.have.map(hex));
    const room = this.limits.chunkBytes - HELD_WRAP;
    const ids = [];
    let bytes = 0;
    let wire = 0;
    const { mempool } = this.node;
    const sees = this.#seesOf(peer);
    for (const e of mempool.byRate(sees)) {
      if (skip.has(e.id)) {
        this.#heldNow(peer, given, e);
        continue;
      }
      if (given.bytes + bytes + (given.later.has(e.id) ? 0 : e.bytes) > MAX_FRESH_BLOCK_BYTES) break;
      const size = e.bytes + ITEM_WRAP;
      if (ids.length > 0 && wire + size > room) break;
      this.#heldNow(peer, given, e);
      ids.push(e.id);
      bytes += e.bytes;
      wire += size;
      if (wire > room) break;
    }
    given.bytes += bytes;
    for (const e of mempool.entries.filter((x) => !sees(x))) {
      if (skip.has(e.id)) this.#heldNow(peer, given, e);
      else if (given.later.has(e.id) || given.bytes + e.bytes <= MAX_FRESH_BLOCK_BYTES) this.#heldLater(peer, given, e);
    }
    if (ids.length === 0) given.done = true;
    return ids;
  }

  // Tell this peer of `e` in the open when its wait for it is over, as the peers that were here
  // when it came into the open are told (#openIn): one that asks once, and is answered before
  // then, does not go without it. Not when the peer has it, or is to be told of it already. (No
  // other node may be there to tell it: with no room on its link then, it is told when there is.)
  #heldLater(peer, given, e) {
    const wire = blockBody([e.tx], this.node.proofWire).items[0];
    const id = this.opened.get(e.id) ?? wireId(wire);
    if (peer.known.has(id)) return;
    peer.known.add(id);
    given.later.set(e.id, e.bytes);
    given.bytes += e.bytes;
    const { tx } = e;
    this.#tellIn(peer, 'tx', e, { msg: () => peerSay.relay('tx', blockBody([tx], this.node.proofWire).items[0], false), sure: true, over: () => given.later.delete(e.id) });
  }

  // The peer has `e`, or is given it now: it is not told of it later.
  #heldNow(peer, given, e) {
    peer.tells.delete(e.id);
    if (given.later.delete(e.id)) given.bytes -= e.bytes;
  }

  // ---- telling a peer of an entry when its wait is over -------------------------------------
  //
  // `peer.tells`: what the peer is to be told of, by the entry's id, each the telling that
  // counts: it is of that taking of the entry (`since`) and no other. An entry put out and taken
  // again is told by its own later telling, and the one before it says nothing; nor does one of
  // an entry the pool has let go, or that the peer gave or was given meanwhile.

  // Tell this peer of the entry `e` of the pool of this kind when its wait for it is over. how:
  // { msg(): what is sent; sure: with no room on its link then, is it told once there is (else it
  // is not told, as with all a node tells its peers: #send); over(): called when it is done }.
  #tellIn(peer, kind, e, how) {
    const telling = { kind, key: e.id, since: e.since, ...how };
    peer.tells.set(e.id, telling);
    const wait = this.#shownIn(peer, e);
    if (wait === 0) this.#tellNow(peer, telling);
    else this.#later(() => this.#tellNow(peer, telling), wait);
  }

  #tellNow(peer, telling) {
    if (peer.gone || peer.tells.get(telling.key) !== telling) return;
    if (this.#stillWaits(peer, telling) && !this.#send(peer, telling.msg(), true) && telling.sure && !peer.gone) {
      peer.tellsWait.add(telling);
      return;
    }
    peer.tells.delete(telling.key);
    telling.over?.();
  }

  // The peer's socket took something: what waited for room on its link is told now.
  #tellsAgain(peer) {
    const waited = [...peer.tellsWait];
    peer.tellsWait.clear();
    for (const telling of waited) this.#tellNow(peer, telling);
  }

  // Does the pool hold what is to be told, since the same moment? Or, of a replaced copy, is it
  // what this peer is shown of its send still (QMempool.shown)?
  #stillWaits(peer, { kind, key, since }) {
    if (kind === 'share') return this.node.shares.held.get(key)?.since === since;
    const { mempool } = this.node;
    const same = (e) => e.id === key && e.since === since;
    if (mempool.entries.some(same)) return true;
    const sees = this.#seesOf(peer);
    return mempool.aside.some((e) => same(e) && !e.by.some((x) => sees(x)));
  }

  // The answer of these transactions, as it goes on the wire; gone (false) when one of them
  // is in the mempool no more.
  #heldOf(ids) {
    const byId = this.#waitingById();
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
      this.#openRead(peer, x, true, 'held');
    }
    return this.#consider();
  }

  // ---- transactions and shares: the stem, then the open -------------------------------------
  //
  // The rule of the current node (its Dandelion++ relay), kept as it is. Time is cut in epochs
  // of about ten minutes. A stem goes to one of two peers this node dialled, each in a slot it
  // keeps for the epoch; each peer it takes stems from, and its own sends, use one slot for the
  // whole epoch. For each peer that gives stems the node also draws, for the epoch, whether it
  // passes that peer's stems on or (one in five) opens them (drawn
  // for each source, not for the node, so what goes on to an edge is never the node's own
  // alone because of the draw). Its own are never opened by the epoch. Nothing on the wire counts
  // hops: a stem from the node that made it and a stem passed on are the same bytes. A stem not
  // seen in the open within its embargo (a random wait) is opened here.
  //
  // What an own peer gives (ownPeers: a pool beside its node) is this node's own for the way it
  // goes: the own slot, never opened by the epoch, and no more put out of a full pool than the
  // node's own is. Its check is that of any peer's stem.
  //
  // Every copy of a stem is read, whoever gives it and whatever is held:
  // it costs one check, of its giver's time, and is answered as at a node that never saw it.
  //
  // One rule for every node, whatever peers it has: its own go down the stem
  // at once, to the edge of its own slot, and wait here only where there is no edge, until one
  // comes or their embargo ends.
  //
  // What an asker is told, it is told as by a node that holds only what is shown to the asker by
  // now (shown.js): a payment or a share it hands in or gives, the same as one
  // in the open here or another of its coin, is read, checked once and answered as if what is
  // not shown to it yet were not here (`sees`, below). The mempool goes by all it holds, and
  // takes nothing twice. (A share told in the open is checked
  // once: the checks of one share, told by every peer, are to stay within checkMsPerSec.)
  //
  // Under load (C-853 item 8): a peer may hand over only so many stems in a stretch of time; a
  // stem that spends what the mempool holds a spend of is refused before any proof is checked,
  // unless it may replace it; a stem refused is not read again for a short while; a full pool
  // makes room with the stems it was given before its own; and held stems whose edge is gone
  // go to another edge.
  //
  // Payments on the stem do not compete. Each payment handed
  // in or given is a stem of its own, with its own slot, edge and embargo, whatever
  // else of the same coin is held, and is answered as at a node that holds nothing of that
  // coin. Which payment of a coin stands is decided in the open alone, by the mempool's rules,
  // when each is opened.

  // A transaction of this node's own wallet. It is checked, then starts its stem phase.
  // notTaken(digest, reason, by): called at most once, if it was answered ok, or was held on the
  // stem already, and the mempool then refuses it when its stem ends (#notTaken). asker: the
  // secret of the address group it was handed in from (shown.js), which is answered by what it is
  // shown; null for this node's own, which knows all of it.
  // told: the verdict on its proof, checked off this thread (submitTxLater); null: it is checked here.
  submitTx(tx, notTaken = null, asker = null, told = null) {
    let it;
    try {
      it = bare(blockBody([tx], this.node.proofWire).items[0]);
    } catch (e) {
      return { ok: false, reason: `malformed:${e.message}` };
    }
    return this.#stemIn('tx', it, tx, null, notTaken, asker === null ? null : this.#seesAs(() => asker), told);
  }

  // submitTx for an asker, with the check of the proof off the node's thread where the node has a way
  // for it (#inTurn): everything that needs no proof read is looked at now, and again once the
  // verdict is there, for the chain and the pools may have moved. link: the link it came on: { group,
  // refused, over() }: its address group, how many proofs of its were refused (counted here), and is
  // it closed? Gives submitTx's answer, or a promise of it. until: when it has waited long enough for its
  // turn (now(), ms); it is then answered `wallet_submit_rate` and nothing is looked at for it, so the
  // answer, and when it comes, are the same whatever the node holds.
  submitTxLater(tx, notTaken, asker, link = { group: 'here', refused: 0, over: () => false }, until = this.now() + this.limits.handInWaitMs) {
    const r = this.submitTx(tx, notTaken, asker, CHECK_LATER);
    if (r.reason !== CHECK_LATER) return r;
    const by = { ...link, idle: () => this.submitTx(tx, notTaken, asker, CHECK_LATER).reason !== CHECK_LATER };
    return this.#inTurn('link', by, tx, until).then((told) => {
      link.refused = Math.max(link.refused, by.refused);
      if (told === TOO_LATE) return { ok: false, reason: 'wallet_submit_rate' };
      // (Nor is it sent on once its link is closed: whoever handed it in has no answer, and
      // takes it for not sent.)
      if (told === null || this.closed || link.over()) return { ok: false, reason: 'node_closed' };
      return told === LOOK_AGAIN ? this.submitTxLater(tx, notTaken, asker, link, until) : this.submitTx(tx, notTaken, asker, told);
    });
  }

  // Is this checked off the node's thread? A payment is, wherever the node has a way to
  // (QNode.proofLater): handed in on a link, given by a peer along the stem or in the open, or at the
  // end of its stem. One way for all of them: which it was does not show in what the thread does.
  #beside(kind) {
    return kind === 'tx' && this.node.checksLater;
  }

  // Check the proof of a payment off the node's thread, in its turn: a promise, which never rejects,
  // of what QNode.withVerdict takes; of null where it is not wanted any more (`by.over()`); or of
  // LOOK_AGAIN where, as its turn comes, no proof is needed to answer it (`by.idle()`). A few run at
  // once (QNode.checksAtOnce). There are three lines: what links hand in, what peers give, and the
  // ends of stems. Whose turn it is of the lines with something in them is drawn, and one
  // passed over TURNS_PASSED times running is next. In a line it is that of the address group whose checks
  // took the least time of late, and in a group that of those with the fewest refused proofs, then
  // as they came: so nobody's checks wait for all of another's. until: out of the line then, and of
  // TOO_LATE, if its turn has not come (null: it waits as long as it takes).
  #inTurn(what, by, tx, until = null) {
    return new Promise((done) => {
      const { groups } = this.turns[what];
      if (!groups.has(by.group)) groups.set(by.group, []);
      const x = { by, tx, done, timer: null };
      groups.get(by.group).push(x);
      if (until !== null) {
        x.timer = this.#later(() => {
          x.timer = null;
          const kept = (groups.get(by.group) ?? []).filter((y) => y !== x);
          if (kept.length > 0) groups.set(by.group, kept);
          else groups.delete(by.group);
          done(TOO_LATE);
        }, Math.max(0, until - this.now()));
      }
      this.#nextTurn();
    });
  }

  // Out of the line with one: its time to wait is not counted any more.
  #outOfLine(x) {
    if (x.timer === null) return;
    this.timers.clear(x.timer);
    this.waits.delete(x.timer);
    x.timer = null;
  }

  #nextLine() {
    const lines = Object.values(this.turns).filter((l) => l.groups.size > 0);
    if (lines.length === 0) return null;
    const line = lines.find((l) => l.passed >= TURNS_PASSED) ?? lines[Math.floor(this.random() * lines.length)];
    for (const l of lines) l.passed = l === line ? 0 : l.passed + 1;
    return line;
  }

  // The ms of checks of late of this group in this line: half of it is forgotten every TURNS_HALF_MS.
  // add: ms more of them.
  #turnTime(line, group, add = 0) {
    const now = this.now();
    const had = line.took.get(group);
    const ms = Math.max(0, (had === undefined ? 0 : had.ms * 0.5 ** (Math.max(0, now - had.at) / TURNS_HALF_MS)) + add);
    if (add !== 0) {
      line.took.delete(group);
      if (ms >= 1) line.took.set(group, { ms, at: now });
      if (line.took.size > TURNS_GROUPS) line.took.delete(line.took.keys().next().value);
    }
    return ms;
  }

  // Do shares that wait for the time for their check come before the next payment's? A share's check
  // costs more while a verifier runs (pow.js hashAnew): so none is begun beside one that runs, nor
  // for SHARES_FIRST_MS after one, and then one is. (Not for a connection that owes what it started
  // with.)
  #sharesFirst() {
    if (!Object.values(this.turns).some((l) => l.groups.size > 0)) return false;
    const left = this.checkedAt + SHARES_FIRST_MS - this.now();
    if (this.checking === 0 && left <= 0) return false;
    if (![...this.peers].some((p) => !p.checkTime.owes && p.later.some((x) => x.kind === 'share'))) return false;
    if (this.checking === 0 && this.turnTimer === null) {
      this.turnTimer = this.#later(() => {
        this.turnTimer = null;
        this.#nextTurn();
      }, Math.min(250, left));
    }
    return true;
  }

  #nextTurn() {
    while (!this.closed && this.checking < (this.checking === 0 ? 1 : this.node.checksAtOnce())) {
      if (this.#sharesFirst()) return;
      const line = this.#nextLine();
      if (line === null) return;
      const { groups } = line;
      let [group, least] = [null, Infinity];
      for (const g of groups.keys()) {
        const ms = this.#turnTime(line, g);
        if (ms < least) [group, least] = [g, ms];
      }
      const list = groups.get(group);
      let at = 0;
      list.forEach((x, i) => { if (x.by.refused < list[at].by.refused) at = i; });
      const [x] = list.splice(at, 1);
      this.#outOfLine(x);
      const { by, tx, done } = x;
      groups.delete(group);
      if (list.length > 0) groups.set(group, list);
      // (A fault of the node as it looks is met by who waits, as it looks again.)
      let idle = true;
      try {
        idle = by.over() || by.idle();
      } catch (e) {
        this.onEvent({ type: 'error', reason: String(e?.message ?? e) });
      }
      if (idle) {
        done(by.over() ? null : LOOK_AGAIN);
        continue;
      }
      this.checking += 1;
      // (One that runs counts already, as long as a payment's takes.)
      const from = this.now();
      this.#turnTime(line, group, TURN_MS);
      this.node.proofLater(tx).then((told) => {
        this.checking -= 1;
        this.checkedAt = this.now();
        this.#turnTime(line, group, Math.max(0, this.now() - from) - TURN_MS);
        if (!told.verdict.ok && told.verdict.reason !== 'verifier_error') by.refused += 1;
        done(told);
        // (Once what was checked is taken or refused: whoever is next may need no check by then.)
        queueMicrotask(() => this.#nextTurn());
      });
    }
  }

  // Let go of the checks that wait for their turn and are not wanted any more (all of them once the
  // node is closed): with a link or a peer that is gone goes what it gave.
  turnsOver() {
    for (const { groups } of Object.values(this.turns)) {
      for (const [group, list] of [...groups]) {
        const [out, kept] = [[], []];
        for (const x of list) (this.closed || x.by.over() ? out : kept).push(x);
        if (kept.length > 0) groups.set(group, kept);
        else groups.delete(group);
        for (const x of out) {
          this.#outOfLine(x);
          x.done(null);
        }
      }
    }
  }

  // The answer to a payment that needs no check of its proof, by what its giver is shown (`sees`):
  // { ok: false, reason }; or null: its proof is what is left to check.
  #early(sees, value, id) {
    if (this.#knownTo(sees, 'tx', value, id)) return { ok: false, reason: 'known' };
    const reason = this.#refusedTo(sees, value, this.#shown('tx', value));
    if (reason !== null) return { ok: false, reason };
    const r = this.node.unproven(() => this.#check('tx', value, sees));
    return r.ok ? null : r;
  }

  // Check a payment this peer gave (`x`) off the thread, then go on with it (`then(told)`, told null
  // where it needs no check by now). One of a peer's is checked at a time: the others are kept, in
  // the order they came (#keep), and read when it is over. What a peer gave and still waits for its
  // turn is dropped with it; one that is being checked goes on. (`first`: as in #stemRead.)
  #checkBeside(peer, x, first, then) {
    if (peer.checking) return first ? this.#keep(peer, x) : null;
    peer.checking = true;
    const by = { group: this.#stemGroup(peer), refused: 0, over: () => peer.gone, idle: () => this.#early(this.#seesOf(peer), x.value, x.id) !== null };
    this.#inTurn('peer', by, x.value).then((told) => {
      peer.checking = false;
      if (told === null || this.closed) return;
      try {
        then(told === LOOK_AGAIN ? null : told);
        if (peer.gone) this.epoch?.routes.delete(peer);
      } catch (e) {
        // A fault of this node is not laid on the peer.
        this.onEvent({ type: 'error', key: peer.key, reason: String(e?.message ?? e) });
        this.#drop(peer, 'error');
      }
      if (peer.gone) return;
      this.#readKept(peer);
      // (What it holds in the open is asked for when all it gave is read.)
      this.#askHeld(peer);
    });
    return undefined;
  }


  // A share this node had before a stop (a pool's, kept over its stop: pool/src/shear_kept.js),
  // taken into the open here and told to every peer as any share in the open is, each at the
  // wait it is shown it by. A share goes on a stem once; one that was told at the stop, or
  // whose stem ended with the stop, has no stem to go on again. Checked and kept as every node
  // checks and keeps what is in the open.
  // (Not in the node's own release, v11.3.1: the pool's copy of this file has it, pool/NODE-FILES.md.)
  openShare(share) {
    if (this.closed || this.closing) return { ok: false, reason: 'closed' };
    if (!share || !share.coinbase) return { ok: false, reason: 'malformed:share' };
    const wire = bare(share);
    const id = wireId(wire);
    if (this.stem.has(id)) return this.#open(id);
    const r = this.ownCheck(() => this.#openIn('share', wire, wire, null, id, null));
    // One that is in the open here already (this node opened it, or passed it on): a peer linked since,
    // or again, was not told of it. It is told now, as of any open share.
    if (r?.ok !== true && r?.reason === 'share_known') {
      const key = this.openKeys.get(id);
      const held = key === undefined ? undefined : this.node.shares.held.get(key);
      if (held !== undefined) {
        const e = { id: key, since: held.since };
        const msg = peerSay.relay('share', wire, false);
        for (const p of this.peers) {
          if (!p.hello || p.known.has(id)) continue;
          p.known.add(id);
          this.#tellIn(p, 'share', e, { msg: () => msg, sure: false });
        }
      }
    }
    return r;
  }

  // A share of this node's own miner.
  submitShare(share) {
    if (!share || !share.coinbase) return { ok: false, reason: 'malformed:share' };
    const wire = bare(share);
    return this.#stemIn('share', wire, wire, null);
  }

  // sees: what the asker it is checked for is shown (null: everything).
  #check(kind, value, sees = null) {
    if (this.node.halted) return { ok: false, reason: 'node_halted' };
    if (kind === 'tx') {
      const r = this.node.mempool.checkOffered(value);
      return r.ok ? { ok: true } : { ok: false, reason: r.reason };
    }
    // What the share pool holds is read where it is, not copied (a full pool shows some
    // 16,000 marks); the marks of the share itself are kept apart, and dropped.
    const own = new Set();
    const marks = this.node.shares.marksTo(sees);
    const r = this.node.dag.checkShares([value], this.node.dag.tip.bits, { has: (m) => marks.has(m), add: (m) => own.add(m) }, null, true);
    return r.ok ? { ok: true } : { ok: false, reason: r.reason };
  }

  // The check of what is to be held on the stem, of a payment with the mempool's count of its
  // copies after it: a copy past the third replacement is refused, by the copies this node took
  // in the open and shows the asker, whatever became of them. (Asked of a copy of a held stem
  // too: it is answered as a new one.)
  #stemable(kind, value, keys, sees) {
    const r = this.#check(kind, value, sees);
    if (!r.ok || keys.length === 0 || this.node.mempool.copyNumber(value, keys, sees) <= REPLACE_MAX) return r;
    return { ok: false, reason: 'replace_limit' };
  }

  // Check what is handed in here (`fn`), with nothing kept of the check. What an asker hands in
  // (`sees`, submitTx) is checked anew, whatever verdict this node has from the open; this node's
  // own goes by what is kept.
  // told: the verdict on its proof (submitTx); CHECK_LATER: every rule but the proof is asked, and
  // that is the answer where the proof is what is left to check.
  #handInCheck(sees, fn, told) {
    if (sees === null) return this.ownCheck(() => this.node.unkept(fn));
    if (told === CHECK_LATER && this.node.checksLater) {
      const r = this.node.unproven(fn);
      // (The mempool's count of copies is answered after the check: #stemable.)
      return r.ok || r.reason === 'replace_limit' ? { ok: false, reason: CHECK_LATER } : r;
    }
    const anew = () => this.node.verifyAnew(fn, false);
    return this.ownCheck(() => (told === null || told === CHECK_LATER ? anew() : this.node.withVerdict(told, anew)));
  }

  // The mempool's rule for a payment that shows these keys, as its giver may be answered: the
  // reason it is refused before any proof is checked, or null.
  #refusedTo(sees, value, keys) {
    const { mempool } = this.node;
    if (keys.length === 0 || (!keys.some((k) => mempool.keys.has(k)) && (sees === null || mempool.aside.length === 0))) return null;
    const r = mempool.replaceable(value, keys, sees);
    return typeof r === 'string' ? r : null;
  }

  // Is what is in the open here under this hash of its bytes shown to the asker? (Yes, too, where
  // the pool holds no entry of it: then there is nothing its wait could be for.)
  #openShown(sees, id) {
    const key = sees === null ? undefined : this.openKeys.get(id);
    if (key === undefined) return true;
    const share = this.node.shares.held.get(key);
    const e = share ? { id: key, since: share.since } : this.node.mempool.entries.find((x) => x.id === key);
    return e === undefined || sees(e);
  }

  // Does this node hold these very bytes in the open, as far as the asker is shown?
  #knownTo(sees, kind, value, id) {
    if (this.#heldOpen(kind, value, id) || this.seen.get(id) === 'open') return this.#openShown(sees, id);
    // (Or the asker is shown a replaced copy still, and this is it.)
    if (sees === null || this.#shown(kind, value).length === 0) return false;
    const { aside } = this.node.mempool;
    if (aside.length === 0) return false;
    const digest = hex(itemDigest(value, this.node.ledger.book));
    return aside.some((e) => e.id === digest && sees(e) && !e.by.some((x) => sees(x)) && this.#sameProof(e.tx, value));
  }

  // What stands in the way of taking this in the open that the asker is not shown yet, so that it
  // must not be told by it: { check, r }: r, what comes of it; check: is it to be checked first,
  // as at a node where nothing stands in its way? null: nothing does, or nothing that is hidden.
  #hiddenBar(sees, kind, value) {
    if (sees === null) return null;
    if (kind === 'share') {
      const r = this.node.shareBefore(value);
      return r.ok || !this.node.shareBefore(value, sees).ok ? null : { check: true, r };
    }
    const keys = this.#shown(kind, value);
    if (keys.length === 0) return null;
    const { mempool } = this.node;
    const digest = hex(itemDigest(value, this.node.ledger.book));
    const same = mempool.entries.find((e) => e.id === digest && this.#sameProof(e.tx, value));
    if (same) return sees(same) ? null : { check: true, r: { ok: true } };
    const [here, there] = [this.#refusedTo(null, value, keys), this.#refusedTo(sees, value, keys)];
    if (there !== null) return here !== null ? null : { check: false, r: { ok: false, reason: there } };
    return here === null ? null : { check: true, r: { ok: false, reason: here } };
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
    // (self: the slot of the node's own. routes: peer -> { slot, opens }, #routeOf.)
    this.epoch = {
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

  // Was a node chosen for this one, and is none of them up by a dial of its own? (A payment
  // of its own waits for one, #ownWaits.)
  firstHopless() {
    return this.chosen() && this.#ownEdge(new Set()) === null;
  }

  // Is this stem a payment of this node's own at a node for which a node was chosen? Such a one
  // goes to a chosen node alone (#ownEdge), and is not opened by this node while it has none,
  // until its wait for one is over (#ownWaits). A share of this node's own is not under the rule: it names its miner's key in
  // any case, and goes as any stem does. Nor is a payment a peer gave a copy of (`s.avoid`):
  // another has it, and from then on it waits, moves and is opened as one passed on, so that
  // nothing this node does with it later tells the giver whose it is. Nor one whose wait for a
  // first hop ended with none (`s.unled`): it is this node's own as at a node for which no node
  // was chosen, from then on.
  #ownRule(s) {
    return s.kind === 'tx' && s.own && s.avoid.size === 0 && !s.unled && !this.#foundHas(s) && this.chosen();
  }

  // Is this stem this node's own, with no peer sent it, or a payment that no peer but a
  // chosen one was sent? Such a one takes
  // its place anew among the held at a peer's first copy (#stemRead): to the found peers it
  // was not held before. One a found peer was sent keeps its place, as one passed on does:
  // that peer knows the node held it, and the order in which held stems go on must not tell
  // that peer, or one that works with it, whose it is.
  // (Room on a full stem is made by another rule, #stemIn: there every stem of the node's own
  // that no peer gave a copy of is spared, sent or not. Were one that a found peer was sent
  // opened to make room, any peer could make this node show its own payments first by filling
  // its stem; as it is, that takes the found peer as well.)
  #ownKept(s) {
    return s.own && s.avoid.size === 0 && (s.sent.size === 0 || (s.kind === 'tx' && !this.#foundHas(s)));
  }

  // The first hop of this node's own payments: a peer it dialled that was chosen, not found
  // (a seed dialled by its name is found unless it is at the shipped address, `connect`),
  // and not of a group that gave the stem. One of them for the epoch, so that the node's own
  // take one path; when that one is gone or will not do (`not`: its link has no room for the
  // stem), another. null: none is up.
  #ownEdge(avoid, not = null) {
    const live = [...this.peers].filter((p) => p.hello && !p.gone && p.outbound && !p.noStem && !p.found && p !== not && !avoid.has(this.#stemGroup(p)));
    if (live.length === 0) return null;
    if (!this.epoch) this.#startEpoch();
    if (!live.includes(this.epoch.own)) this.epoch.own = live[Math.floor(this.random() * live.length)];
    return this.epoch.own;
  }

  // The edge of a stem: by the rule of this node's own where it holds, else by its slot.
  #edgeOf(s, avoid, slot) {
    return this.#ownRule(s) ? this.#ownEdge(avoid) : this.#edgeFor(avoid, slot);
  }

  // A payment of this node's own under the rule that has no first hop when it would be opened:
  // is it held on? Shown in the open here, it would be seen to come from this node first by
  // whoever is linked to it. So it goes to a chosen node that is up by now, with the wait of
  // one newly sent on; or it waits for one (#retryHeld gives it to one that comes up); and when
  // none came in `ownHopWaitMs` (counted from the hand-in, #route, or from here where a chosen
  // node was sent it and went: once, `s.went`) the rule is over for it: no payment stays behind
  // for want of a chosen node, or for one that comes and goes. It goes along the stem to a
  // peer the node found, by the node's own slot, with the wait of one newly sent on, as at a
  // node for which no node was chosen; and with no peer dialled at all it is opened, as
  // there. false: it is opened as any stem.
  #ownWaits(s) {
    if (this.stem.get(s.id) !== s) return false;
    // (It waited, and no node is chosen for this one any more, its only seed being found to be
    // itself: its wait is over.)
    if (this.#wasRuled(s) && !s.unled && s.avoid.size === 0 && !(s.edge && s.sent.has(s.edge)) && !this.chosen()) return this.#unled(s);
    // (An edge that was sent it: opened as any stem. One that was not sent it yet, its link
    // having no room, is no first hop so far: another chosen peer is, where one is up, and
    // else the payment waits for the send, #stemsAgain.)
    if (!this.#ownRule(s) || (s.edge && s.sent.has(s.edge))) return false;
    // (A chosen peer was sent it and is not its edge any more. The wait for a first hop is
    // counted once from here, whatever chosen peer comes and goes after: one that takes the
    // payment and closes its link each time would else be sent it anew with a new wait each
    // time, and the payment would stay behind for as long as that peer went on so.)
    if (s.sent.size > 0) {
      s.went ??= this.now();
      if (this.now() - s.went >= this.limits.ownHopWaitMs) return this.#unled(s);
    }
    const again = (ms) => { s.timer = this.#later(() => this.#embargoOver(s), ms); };
    const edge = this.#ownEdge(s.avoid, s.edge);
    // (One that no peer was sent keeps the start of its first wait, `s.began`: #toEdge ends
    // the wait also where the chosen peer's link then has no room, and a chosen peer that
    // keeps its link full, closes it and comes again would else start the wait anew each time.)
    s.hopless ??= (s.sent.size === 0 ? s.began : undefined) ?? this.now();
    s.began ??= s.hopless;
    // (Under the rule again: `given` is over, and a later time it is given counts anew.)
    s.given = false;
    if (edge) {
      // (#toEdge ends the wait for a first hop and sets the stem's wait anew. Where that
      // peer's link has no room either, the wait goes on from when it began: with every
      // chosen link full it ends as with none up.)
      const since = s.hopless;
      this.#toEdge(s.id, s, edge);
      if (s.sent.has(edge)) return true;
      s.hopless = since;
      if (this.now() - since < this.limits.ownHopWaitMs) return true;
    }
    const left = this.limits.ownHopWaitMs - (this.now() - s.hopless);
    if (left <= 0) return this.#unled(s);
    this.onEvent({ type: 'stem', kind: s.kind, id: s.id, own: true, to: null, waits: true });
    again(Math.min(left, Math.max(1_000, this.#wait(this.limits.embargoMeanMs, this.limits.embargoMaxMs))));
    return true;
  }

  // The stem waits or waited for a first hop, or went by the rule of the node's own to a chosen
  // peer (`ruled`, #toEdge) and to no other: at a node that then has no chosen node any more
  // it goes on as at the end of its wait (#ownWaits, #retryHeld), and is not opened here.
  #wasRuled(s) {
    return !this.#foundHas(s) && (s.hopless !== undefined || (s.ruled === true && s.avoid.size === 0));
  }

  // A peer that was not chosen was sent the stem: to such a peer it has its place among the
  // held from then, and keeps it.
  #foundHas(s) {
    return [...s.sent].some((p) => p.found);
  }

  // A stem of this node's own that no found peer was sent takes its place among the held as
  // one given now, when it first goes to a peer that was not chosen: to that peer it was not
  // held before, and the order in which held stems go on when an edge closes must not tell
  // that it was (#ownKept, #stemRead). (A chosen peer may have been sent it, and gone.)
  #heldAnew(s) {
    if (this.stem.get(s.id) !== s || !s.own || s.avoid.size > 0 || this.#foundHas(s)) return;
    this.stem.delete(s.id);
    this.stem.set(s.id, s);
  }

  // The wait of a payment of this node's own for a first hop is over with none (#ownWaits): it
  // goes on by the node's own slot. false: there is no edge for it, and it is opened.
  #unled(s) {
    s.unled = true;
    // (Counted as one that waited, whatever brought it here: #toEdge then sets its embargo
    // anew, so that it is opened here if the peer it goes to passes nothing on.)
    s.hopless ??= this.now();
    s.slot ??= this.#slotFor(null);
    this.#heldAnew(s);
    const next = this.#edgeFor(s.avoid, s.slot);
    if (next) this.#toEdge(s.id, s, next);
    else s.hopless = undefined;
    return next !== null;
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

  // The way of what came from this peer (null: this node's own), for the epoch: its slot, and
  // whether it is opened here in place of being sent on. Drawn for each peer when it first gives
  // a stem. This node's own, and what an own peer gives, have the own slot and are never opened
  // by the epoch.
  #routeOf(from) {
    if (!this.epoch) this.#startEpoch();
    const { slots, self, routes } = this.epoch;
    if (this.#isOwn(from)) return { slot: self, opens: false };
    if (!routes.has(from)) routes.set(from, { slot: Math.floor(this.random() * slots.length), opens: this.random() < this.limits.fluffProb });
    return routes.get(from);
  }

  #slotFor(from) {
    return this.#routeOf(from).slot;
  }

  // Is what this source gives this node's own, for the way it goes?
  #isOwn(from) {
    return from === null || from.own;
  }

  // The groups a stem from this source does not go to: its giver's. None for this node's own nor
  // for an own peer's (never an edge itself: own peers came, and edges are dialled).
  #avoidFor(from) {
    return this.#isOwn(from) ? [] : [this.#stemGroup(from)];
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
  // every peer that gave it a copy, C-935 item 1). No edge of those groups is its edge: one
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

  // The mempool holds a transaction no more: it is seen no more.
  #out(tx) {
    // (Room may have come with it: what was noted as finding none is read again, #noRoom.)
    this.outs += 1;
    const digest = itemDigest(tx, this.node.ledger.book).toString('hex');
    const id = this.opened.get(digest);
    if (id === undefined) return;
    this.opened.delete(digest);
    this.openKeys.delete(id);
    if (this.seen.get(id) === 'open') this.seen.delete(id);
    // (Nor is any peer taken to have it still: taken again, it is told again.)
    for (const p of this.peers) p.known?.delete(id);
  }

  // A transaction the mempool holds that is not among those seen: one a reorg gave back
  // from a block that was left (it was seen no more when it was mined). It is seen again.
  // Only the very bytes: the same transaction with its own proof. (A digest leaves the proof
  // out, and a copy with another proof is not what the node holds: it is refused as any
  // second spend of a coin the mempool holds a spend of, below.)
  #heldOpen(kind, value, id) {
    if (kind !== 'tx' || typeof this.node.mempool?.held !== 'function') return false;
    let digest;
    try {
      digest = itemDigest(value, this.node.ledger.book).toString('hex');
      const held = this.node.mempool.held(digest);
      if (held === null || !this.#sameProof(held, value)) return false;
    } catch {
      return false;
    }
    this.#remember(id, 'open');
    this.#opened(digest, id);
    return true;
  }

  // Two transactions of one digest: are their proofs the same bytes?
  #sameProof(x, y) {
    try {
      const a = this.node.proofWire(x.proof);
      const b = this.node.proofWire(y.proof);
      return Buffer.isBuffer(a) && Buffer.isBuffer(b) && a.equals(b);
    } catch {
      return false;
    }
  }

  // (The digest of a transaction in the open, for the day the mempool lets it go: #out. No
  // more of them than are seen.)
  #opened(digest, id) {
    this.opened.delete(digest);
    if (this.opened.size >= this.limits.seenMax) this.opened.delete(this.opened.keys().next().value);
    this.opened.set(digest, id);
    this.#openKey(id, digest);
  }

  // (The entry of what is in the open under this hash of its bytes: #openShown.)
  #openKey(id, key) {
    this.openKeys.delete(id);
    if (this.openKeys.size >= this.limits.seenMax) this.openKeys.delete(this.openKeys.keys().next().value);
    this.openKeys.set(id, key);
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
  // notTaken: whom to tell if it is refused when it is opened (submitTx), or null.
  // sees: what its giver is shown of the pools (#seesOf), or null for this node's own wallet and
  // miner. What is in the open here and not shown to it yet counts here as not held.
  // told: the verdict on the proof of what is handed in, where it was checked before (#handInCheck).
  #stemIn(kind, wire, value, from, notTaken = null, sees = from === null ? null : this.#seesOf(from), told = null) {
    const fail = (reason) => ({ ok: false, reason });
    const id = wireId(wire);
    // (A hand-in of this node's own, of bytes its stem holds, whoever gave them to the
    // stem: known, whatever the list of what was seen still says (it is bounded). The wallet
    // that hands its send in again while the stem holds it is told ok.)
    // (That hand-in is checked all the same, with nothing kept of the check: it costs what
    // it costs a node that does not hold the bytes.)
    // (After the mempool's rule below, which every node answers by, and before anything
    // else: `mine`.)
    const known = this.#knownTo(sees, kind, value, id);
    const mine = from === null && this.stem.has(id) && !known;
    if (!mine && (known || this.seen.get(id) === 'stem')) return fail('known');
    // A spend of a coin the mempool holds a spend of: refused from its public half, before
    // any proof is checked. (By what its giver is shown of the mempool: nothing is told by it.)
    // A valid replacement of a send the mempool holds (R99) is let through to its check: the
    // rule is the mempool's, from public halves alone, and it counts the copies.
    const keys = this.#shown(kind, value);
    const refused = this.#refusedTo(sees, value, keys);
    if (refused !== null) return fail(refused);
    if (mine) {
      const again = this.#handInCheck(sees, () => this.#stemable(kind, value, keys, sees), told);
      // (And it goes where a first hand-in goes at a node that never saw it: to the edge of
      // the node's own slot, or a chosen peer, whatever gave the held copy. An edge is sent a stem once,
      // #stemSend; the held stem keeps its slot, its edge and its embargo.)
      if (again.ok && this.stem.has(id)) {
        const s = this.stem.get(id);
        // (One that waits for a first hop at a node with no chosen node any more: its wait is
        // over here, #unled, so that the peer it goes to is its edge. Left with none, it would
        // go to a second found peer at the next look at the held stems, an epoch later.)
        // (By the own slot of now, the one a hand-in goes by. With no peer for it the wait
        // goes on: nobody is sent it, and a node chosen again in that time is its first hop.)
        if (s.own && !s.edge && !s.unled && s.avoid.size === 0 && !this.chosen() && !s.given && this.#wasRuled(s)) {
          s.slot = this.#slotFor(null);
          if (this.#edgeFor(s.avoid, s.slot)) this.#unled(s);
          // (Its place and its slot are those of one given now all the same, `given`: a
          // peer dialled later is sent it and one handed in after it in that order.)
          else { this.#heldAnew(s); s.given = true; }
        }
        // (A hand-in of this node's own goes by the rule of its own, whoever gave the held copy.)
        // (One whose wait for a first hop ended with none is sent to no other peer by a hand-in
        // while a node is chosen: it stays on the way it has. A found peer sent it then would
        // learn, with the one that has it, that it was handed in here before, as no other
        // hand-in at this node goes to a found peer; and a chosen peer given it now could
        // tell with the found one.)
        // (Not the edge the stem has, where the own slot leads to another by now, an epoch
        // later: a hand-in goes where a first one goes, whatever the node holds, so that one
        // who hands a payment in and holds that edge does not learn that it was handed in
        // here before.)
        const edge = s.kind === 'tx' && this.chosen() ? (s.unled ? null : this.#ownEdge(new Set())) : this.#edgeFor(new Set(), this.#slotFor(null));
        // (Each link that hands it in is told once if it is not taken. How many there are is
        // bounded by the counted checks the hand-ins cost while its embargo lasts.)
        if (notTaken !== null) s.notTaken.add(notTaken);
        // (Never to a group that gave this node a copy, `avoid`: a held stem does not go
        // back where it came from, on a hand-in either: that peer knows already that the node
        // holds it, and is told no more.)
        // (One of the node's own that no peer was sent yet and that has no edge, where no node
        // is chosen, or a share, which is not under the rule of the chosen: the peer it goes to is its edge, as for one first handed in now. Left
        // without, the next look at the held would send it to a second found peer.)
        if (edge && s.own && !s.edge && s.sent.size === 0 && s.avoid.size === 0 && (s.kind !== 'tx' || !this.chosen())) {
          s.slot = this.#slotFor(null);
          this.#toEdge(id, s, edge);
        } else if (edge && !s.avoid.has(this.#stemGroup(edge))) {
          this.onEvent({ type: 'stem', kind: s.kind, id, own: s.own, to: edge.key });
          // (With no room on that edge's link now it waits for it, as a first hand-in
          // does: #stemsAgain sends it to the edges kept here as well as to the stem's own.)
          (s.again ??= new Set()).add(edge);
          this.#stemSend(id, s, edge);
        }
      }
      return again.ok ? fail('known') : again;
    }
    // (This node's own is checked with nothing kept of the check, as a stem given by a peer
    // is, #stemCheck: what a node kept of a send that is on its stem would be its alone.)
    const checked = from === null ? this.#handInCheck(sees, () => this.#stemable(kind, value, keys, sees), told) : this.#stemable(kind, value, keys, sees);
    if (!checked.ok) return checked;
    // (Whatever else of its coin is held on the stem here, it is held as well, a stem of its
    // own: no stem is compared with another, and what is held is not to be told.)
    if (this.stem.size >= this.limits.stemPoolMax) {
      // Room is made with what was passed on, the oldest first, by opening it. Where all is
      // this node's own, a stem passed on is opened at once and one of its own takes the
      // place of the oldest: no other peer makes a node open its own before their time. (An own
      // peer's are the node's own here too; one a peer gave a copy of counts as passed on.)
      let out = null;
      for (const [k, s] of this.stem) {
        if (s.own && s.avoid.size === 0) continue;
        out = k;
        break;
      }
      if (out === null && !this.#isOwn(from)) {
        this.onEvent({ type: 'stem', kind, id, own: false, to: null });
        return this.#openIn(kind, wire, value, null, id, sees);
      }
      this.#open(out ?? this.stem.keys().next().value, null, null, true);
    }
    // (What is in the open here already, and its giver is not shown yet, goes along the stem as
    // it would from a node without it, until it is shown to all: #route, #open.)
    if (this.seen.get(id) !== 'open') this.#remember(id, 'stem');
    // Held aside, out of the mempool and the share pool, until it is in the open. Of the
    // peer that gave it only its group is kept (`from`, #stemGroup), not the connection: the
    // stem never goes to an edge of it (#edgeFor). Nothing is kept of who was answered: every
    // copy is read (#stemRead).
    const held = { id, kind, wire, value, keys, notTaken: new Set(notTaken === null ? [] : [notTaken]), own: this.#isOwn(from), from: from === null ? null : this.#stemGroup(from), avoid: new Set(this.#avoidFor(from)), slot: null, edge: null, timer: null, sent: new Set() };
    this.#hold(held);
    if (from !== null) this.rejects.delete(this.#givenBy(from, id));
    this.#route(id, from);
    return { ok: true };
  }

  // The node took a block: a held payment that shows a coin or a mark the chain now has as spent
  // (every one of that coin that is held), and a held share the chain has or that is too old for
  // it, are over. They are held no more: sent to no other edge, and not opened. (Read from
  // public halves and the chain alone, one look for each held share and each coin or mark a held
  // payment shows. A block that is left again gives back what it held: QNode.)
  #stemOver() {
    if (this.stem.size === 0 || this.node.halted) return;
    // (A read that fails here is no part of the block's taking: the stems stay held, and
    // are looked at again after the next block.)
    try {
      const { spent, claimed, lockSpent } = this.node.ledger;
      const seated = new Set(this.node.seatList().map((w) => hex(headerId(w.header))));
      const over = new Set();
      for (const [k, ids] of this.stemKeys) {
        if (spent.has(k) || claimed.has(k) || lockSpent.has(k)) ids.forEach((id) => over.add(id));
      }
      for (const [id, s] of this.stem) {
        if (s.kind === 'share' && (seated.has(hex(headerId(s.value.header))) || SHARE_OVER.has(this.node.shareBefore(s.value).reason))) over.add(id);
      }
      over.forEach((id) => this.#unhold(id));
    } catch {
      // held on
    }
  }

  // A stem in the pool, by its id and by the coins and marks it shows.
  #hold(s) {
    this.stem.set(s.id, s);
    for (const k of s.keys) {
      if (!this.stemKeys.has(k)) this.stemKeys.set(k, new Set());
      this.stemKeys.get(k).add(s.id);
    }
  }

  // A held stem leaves the pool. It is not seen as on the stem any more: what is seen as that
  // is held, whatever comes after (#openIn says what it is then).
  #unhold(id) {
    const s = this.stem.get(id);
    this.timers.clear(s.timer);
    this.waits.delete(s.timer);
    this.stem.delete(id);
    if (this.seen.get(id) === 'stem') this.seen.delete(id);
    for (const k of s.keys) {
      const ids = this.stemKeys.get(k);
      ids?.delete(id);
      if (ids?.size === 0) this.stemKeys.delete(k);
    }
    return s;
  }

  // The stem `s` has ended and the open did not take what it held (`r`): each wallet link that
  // handed it in here, and was answered ok, is told why (submitTx notTaken), and nobody else is. Not
  // told where the mempool holds that transaction already. With the reason go the entries in the
  // open that stood in its way ({ id, since } of each): the reason says that they are here.
  #notTaken(s, r) {
    if (r.ok || s.notTaken.size === 0) return;
    const digest = itemDigest(s.value, this.node.ledger.book);
    if (this.node.mempool.held(digest.toString('hex')) !== null) return;
    const by = this.node.mempool.against(s.keys);
    for (const tell of s.notTaken) {
      try {
        tell(digest, String(r.reason), by);
      } catch {
        // (A listener that fails changes nothing here.)
      }
    }
  }

  // A stem this node refused for a fault of its sender's (txFault, shareFault: a proof that does
  // not hold, a malformed item), which is the same at every node, is remembered for a short
  // while with the reason, and answered from that without being read again, whoever of the
  // sender's address group sends it (#givenBy).
  // The reason was for the chain as it stood: when the tip has moved it counts no more. Any
  // other refusal (no room, a coin spent in the open, a limit) is this node's own state: it is not
  // remembered (#stemRead), and the next copy is checked as at a node that never had one.
  #reject(peer, wireOf, reason) {
    if (noVerdict(reason)) return;
    const id = this.#givenBy(peer, wireOf);
    if (!this.rejects.has(id) && this.rejects.size >= this.limits.stemRejectMax) this.rejects.delete(this.rejects.keys().next().value);
    this.rejects.delete(id);
    this.rejects.set(id, { reason, until: this.now() + this.limits.stemRejectMs, tip: this.node.tip.id });
  }

  // A transaction a peer sent in the open and the mempool had no room for: remembered for as
  // long as a refused stem is, and no longer than the tip stands and nothing has left the
  // mempool. Room comes when something leaves it: with a block, or when a richer
  // transaction puts out more than it needs or a held one is replaced (`outs`). So each
  // transaction that leaves lets a noted one be checked once more: within the peers' check
  // time, as a first copy is. (One narrow case more gives room and is not looked for: a
  // transaction that comes in can free one the mempool kept for the next block, which a
  // richer one may then put out. A copy that comes after the 30 s is read as ever.) It is
  // remembered for the address group that gave it (#givenBy): another finds it as at a node
  // that never had it, or a node reached at two addresses would show that both are one.
  #noRoom(peer, wireOf) {
    const id = this.#givenBy(peer, wireOf);
    if (!this.full.has(id) && this.full.size >= this.limits.stemRejectMax) this.full.delete(this.full.keys().next().value);
    this.full.delete(id);
    this.full.set(id, { until: this.now() + this.limits.stemRejectMs, tip: this.node.tip.id, outs: this.outs });
  }

  // A share that showed its work and came before its time is remembered until its time comes, so many
  // at the most, by its header, and no copy of it that the same address group gives is read or kept until
  // then: the answer is the same for every copy, and its hash has been paid for once. And for a while more,
  // drawn at random: a copy that costs a hash the moment its time comes would tell the node's clock.
  #aheadOfTime(peer, share) {
    const id = this.#givenBy(peer, hex(headerId(share.header)));
    const now = this.node.now();
    if (this.ahead.size >= this.limits.stemRejectMax) for (const [k, until] of this.ahead) if (until <= now) this.ahead.delete(k);
    if (!this.ahead.has(id) && this.ahead.size >= this.limits.stemRejectMax) this.ahead.delete(this.ahead.keys().next().value);
    this.ahead.set(id, decodeHeader(share.header).timeMs - HEADER_AHEAD_MS + BigInt(Math.floor(this.random() * this.limits.aheadMoreMs)));
  }

  #aheadStill(peer, share) {
    if (this.ahead.size === 0) return false;
    let id;
    try {
      id = this.#givenBy(peer, hex(headerId(share.header)));
    } catch {
      // A header that does not read is no early one: what reads the share next says what is wrong with it.
      return false;
    }
    const until = this.ahead.get(id);
    if (until === undefined) return false;
    if (until > this.node.now()) return true;
    this.ahead.delete(id);
    return false;
  }

  #noRoomStill(peer, wireOf) {
    const id = this.#givenBy(peer, wireOf);
    const r = this.full.get(id);
    if (!r) return false;
    if (r.until > this.now() && r.outs === this.outs && r.tip.equals(this.node.tip.id)) return true;
    this.full.delete(id);
    return false;
  }

  #rejected(peer, wireOf) {
    const id = this.#givenBy(peer, wireOf);
    const r = this.rejects.get(id);
    if (!r) return null;
    if (r.until > this.now() && r.tip.equals(this.node.tip.id)) return r.reason;
    this.rejects.delete(id);
    return null;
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

  // Make a check of this node's own (`fn`): what its wallet or its miner hands in, or a stem that
  // is opened. It counts in what a new connection owes, as a check made for a peer does, and is
  // charged to no peer: what is owed does not tell whose the check was. (Not private: the miner
  // port hashes a share before it hands it in, sentinel/src/miner_service.js.)
  ownCheck(fn) {
    const from = this.now();
    try {
      return fn();
    } finally {
      this.#checkCost(Math.max(0, this.now() - from));
    }
  }

  // Make a check for this peer (`fn`) and take the time it took: from its side, and from the
  // peer's own part when it was read from that. What the node asked for itself (`left` is
  // null: the headers of a sync) is read whatever time is left, and taken from the peer's
  // part. Neither is ever owed more than what may be spent at once, so one long answer
  // does not shut a peer or a side out for long.
  #timed(peer, left, fn) {
    // (What it had made up by now counts first.)
    this.#checkPart(peer);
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
  // as stems twice the honest rate as well: owner ruling, C-885; pow.js. While the node does
  // a sync's work beside its thread such a hash, of a stem or of a share in the open, costs
  // two set-ups and two hashes, pow.js hashAnew, and the rate is about the honest one for as
  // long as that work runs.)
  // `keep`: whether what the check makes is kept (a verdict, a hash). Not for what stays on
  // the stem; only for what this check itself takes into the open.
  // told: the verdict on its proof, where it was checked before (#checkBeside).
  #stemCheck(peer, left, fn, keep = false, told = null) {
    return this.#timed(peer, left, () => this.#told(told, () => this.node.verifyAnew(fn, keep)));
  }

  #told(told, fn) {
    return told === null ? fn() : this.node.withVerdict(told, fn);
  }

  // Send a held stem down its edge, or hold it. (What was passed on is held only where there
  // is an edge for it: #stemRead opens the rest at once.)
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
    // (What goes by the rule of the node's own goes by no slot and keeps none: the first copy
    // a peer gives sets the slot, as for a stem that peer gave first.)
    const byRule = this.#isOwn(from) && s.kind === 'tx' && !s.unled && this.chosen();
    if (s.slot === null && !byRule) s.slot = slot;
    // (One that waited for a first hop, given again by the node's own pool where no node is
    // chosen any more: it goes to a found peer now, and takes its place as one given now.)
    if (this.#isOwn(from) && !this.chosen() && !s.given && this.#wasRuled(s) && s.avoid.size === 0) { this.#heldAnew(s); s.slot = slot; s.given = true; }
    const avoid = new Set([...s.avoid, ...this.#avoidFor(from)]);
    // (A copy a peer gave goes that peer's way, whoever's the held stem is: another has the
    // payment already, and the way a copy goes must not tell its giver whose it is.)
    // (What this node's own wallet or pool gives goes by the rule of its own, also where the
    // stem is held as a peer's.)
    // (One that went on after its wait stays on the way it has while a node is chosen, given
    // again by the node's own pool as handed in again, #stemIn: no other peer is sent it.)
    const stays = this.#isOwn(from) && s.kind === 'tx' && s.unled && this.chosen();
    const edge = byRule ? this.#ownEdge(avoid) : stays ? null : this.#edgeFor(avoid, slot);
    // (The wait of this node's own for a first hop is counted from here: #ownWaits.)
    const hopless = !edge && this.#ownRule(s);
    if (hopless) { s.hopless ??= this.now(); s.given = false; }
    if (edge && byRule && (s.avoid.size > 0 || this.#foundHas(s)) && s.edge !== edge) {
      // (A stem a peer gave a copy of stays on that peer's way, with an edge or waiting for
      // one: the chosen peer is sent it beside, as on a hand-in of a held stem, #stemIn.)
      this.onEvent({ type: 'stem', kind: s.kind, id, own: s.own, to: edge.key });
      (s.again ??= new Set()).add(edge);
      this.#stemSend(id, s, edge);
    } else if (edge) this.#toEdge(id, s, edge);
    else this.onEvent({ type: 'stem', kind: s.kind, id, own: s.own, to: null });
    // This node's own waits for an edge or for its embargo. (One that is in the open here
    // already is held no longer than until it is shown to all.)
    const e = this.#openEntry(id);
    const most = e === null ? this.limits.embargoMaxMs : Math.max(0, e.since + this.limits.fluffMaxMs - Number(this.node.now()));
    if (!s.timer) s.timer = this.#later(() => this.#embargoOver(s), Math.min(most, hopless ? this.limits.ownHopWaitMs : Infinity, this.#wait(this.limits.embargoMeanMs, this.limits.embargoMaxMs)));
  }

  // A peer is sent a stem once.
  #toEdge(id, s, edge) {
    // (Also one that was held before a node was chosen and goes to a chosen peer now: #wasRuled.)
    if (this.#ownRule(s)) { s.ruled = true; s.given = false; }
    s.edge = edge;
    // (A first hop that came while this node's own payment waited for one: it is held for it
    // as long as one newly sent on, and its wait for a first hop is over. #ownWaits.)
    if (s.hopless !== undefined) {
      s.hopless = undefined;
      this.timers.clear(s.timer);
      this.waits.delete(s.timer);
      s.timer = this.#later(() => this.#embargoOver(s), this.#wait(this.limits.embargoMeanMs, this.limits.embargoMaxMs));
    }
    // (What still waited for another edge's link waits no more, as when the stem's own edge
    // changes: #stemsAgain.)
    s.again = undefined;
    this.onEvent({ type: 'stem', kind: s.kind, id, own: s.own, to: edge.key });
    this.#stemSend(id, s, edge);
  }

  // With no room for it on the edge's link now (the edge reads slowly), a stem waits for
  // that edge, here where it is held already, and is sent when the edge's socket next
  // takes something (C-884 item 5: it was left out as what a node tells all is, and
  // went nowhere until its embargo). The edge is not hung up on for it.
  // (Nor is it sent what is in the open here and shown to it by now: it is told that so.)
  #stemSend(id, s, edge) {
    if (s.sent.has(edge)) return;
    const e = this.#openEntry(id);
    if (e !== null && this.#seesOf(edge)(e)) return;
    if (this.#send(edge, peerSay.relay(s.kind, s.wire, true), true)) s.sent.add(edge);
    else edge.stemsWait.add(id);
  }

  // The edge's socket took something: the stems that waited for room on its link are
  // sent now, those that have room; the rest wait on. (Not one that a peer of the edge's group
  // gave a copy of meanwhile, where it waited only for a copy's way.)
  #stemsAgain(edge) {
    const ids = [...edge.stemsWait];
    edge.stemsWait.clear();
    for (const id of ids) {
      const s = this.stem.get(id);
      if (s && (s.edge === edge || (s.again?.has(edge) && !s.avoid.has(this.#stemGroup(edge))))) this.#stemSend(id, s, edge);
    }
  }

  // Held stems with no edge (there was none, or it is gone) go out when there is one: at a
  // new epoch, or some time after a peer was dialled (not in the greeting, which would name
  // them as held here) or an edge was lost. One rule for this node's own and for what it
  // passes on, whatever the epoch does with new stems: with no edge both wait for their
  // embargo. (Were those passed on opened when their edge goes, a peer that is the edge
  // could close its link and see which stems stay back: the node's own.)
  #retryHeld() {
    // (One that waited for a first hop, at a node that has no chosen node any more, goes as at
    // the end of its wait: with its place among the held anew, and so after the others, that
    // the order in which they are sent is the order in which they are held.)
    const waited = (s) => this.#wasRuled(s) && !this.#ownRule(s) && !s.given;
    const send = (s) => {
      if (this.stem.get(s.id) !== s || s.edge) return;
      if (!this.epoch) this.#startEpoch();
      const edge = this.#edgeOf(s, s.avoid, s.slot ?? this.#slotFor(null));
      if (!edge) return;
      if (waited(s)) this.#heldAnew(s);
      this.#toEdge(s.id, s, edge);
    };
    const held = [...this.stem.values()].filter((s) => !s.edge);
    for (const s of held) if (!waited(s)) send(s);
    for (const s of held) if (waited(s)) send(s);
  }

  // A payment that was to be opened is refused by a rule that needs no proof (#early). Its stem here,
  // if there was one, is over all the same.
  #openRefused(id, early) {
    this.#ends(this.stem.has(id) ? this.#unhold(id) : null, () => early);
    this.onEvent({ type: 'open', kind: 'tx', id, ok: false, reason: early.reason });
    if (this.seen.get(id) !== 'open' && !this.stem.has(id)) this.seen.delete(id);
  }

  // The embargo of a held stem has ended: it is opened, a payment once its proof is checked off the
  // thread. It is held until then, and may be over before (opened by a peer's copy, or mined).
  #embargoOver(s) {
    const held = () => this.stem.get(s.id) === s;
    if (!held()) return undefined;
    if (this.#knownTo(null, s.kind, s.value, s.id)) return this.#open(s.id);
    if (this.#ownWaits(s)) return undefined;
    if (!this.#beside(s.kind)) return this.#open(s.id);
    // (Where the node itself fails here the stem is held on, for another wait.)
    const again = (e) => {
      this.onEvent({ type: 'error', reason: String(e?.message ?? e) });
      if (held() && !this.closed) s.timer = this.#later(() => this.#embargoOver(s), this.#wait(this.limits.embargoMeanMs, this.limits.embargoMaxMs));
    };
    let early;
    try {
      early = this.#early(null, s.value, s.id);
    } catch (e) {
      return again(e);
    }
    if (early !== null) return this.#openRefused(s.id, early);
    this.#inTurn('stem', { group: 'stem', refused: 0, over: () => !held(), idle: () => this.#early(null, s.value, s.id) !== null }, s.value).then((told) => {
      if (told === null || !held() || this.closed) return;
      // (The first hop may have gone while the proof was checked: asked again.)
      if (told === LOOK_AGAIN) this.#embargoOver(s);
      else if (!this.#ownWaits(s)) this.#open(s.id, null, told);
    }).catch(again);
    return undefined;
  }

  // End a stem here: into the open. sees: what the peer whose copy ends it is shown (#openIn).
  // told: the verdict on its proof, where it was checked before. room: its place is needed (#ends).
  #open(id, sees = null, told = null, room = false) {
    if (!this.stem.has(id)) return undefined;
    const s = this.#unhold(id);
    // (In the open here already: nothing is left to do.)
    if (sees === null && this.#knownTo(null, s.kind, s.value, id)) return { ok: true };
    return this.#ends(s, () => this.ownCheck(() => this.#told(told, () => this.#openIn(s.kind, s.wire, s.value, null, id, sees))), room);
  }

  // What became of the stem `s`, held no more, as it is opened (`fn`): told to the links that
  // handed it in (#notTaken), also where the node itself fails in the opening. But where no verdict on it
  // could be had (noVerdict) nothing became of it: it is held on, for another wait, whoever's copy or
  // whichever way ended it. room: not then, for its place is needed.
  #ends(s, fn, room = false) {
    let r = { ok: false, reason: 'node_fault' };
    try {
      r = fn();
      return r;
    } finally {
      if (s !== null && !room && !this.closed && !r.ok && noVerdict(r.reason)) this.#holdOn(s, r.reason);
      else if (s !== null) this.#notTaken(s, r);
    }
  }

  // Hold the stem `s` again, as it was.
  #holdOn(s, reason) {
    this.onEvent({ type: 'error', reason: String(reason) });
    if (this.seen.get(s.id) !== 'open') this.#remember(s.id, 'stem');
    this.#hold(s);
    s.timer = this.#later(() => this.#embargoOver(s), this.#wait(this.limits.embargoMeanMs, this.limits.embargoMaxMs));
  }

  // The entry of what is in the open here under this hash of its bytes ({ id, since }), or null.
  #openEntry(id) {
    if (this.seen.get(id) !== 'open') return null;
    const key = this.openKeys.get(id);
    const share = this.node.shares.held.get(key);
    if (share) return { id: key, since: share.since };
    return this.node.mempool.entries.find((x) => x.id === key) ?? null;
  }

  // Take a transaction or share in the open and tell every peer but its sender, each after the
  // wait of its address group. Every node does the same for its own and for others': nothing in
  // what is sent tells them apart.
  // sees: what the peer that gave it is shown of the pools, or null where none did. What stands
  // in its way here and is not shown to that peer yet is not to be told by the time it takes: it
  // is checked first, once, and then goes the way of what stands there (#hiddenBar).
  #openIn(kind, wire, value, from, id, sees = null) {
    const bar = this.#hiddenBar(sees, kind, value);
    if (bar !== null) {
      const checked = bar.check ? this.node.unkept(() => this.#check(kind, value, sees)) : { ok: true };
      const r = checked.ok ? bar.r : checked;
      if (!r.ok) this.onEvent({ type: 'open', kind, id, ok: false, reason: r.reason });
      return r;
    }
    // (What is taken into the open is checked and kept as every node keeps it, also inside
    // a stem's check, which keeps nothing; of what is not taken nothing is kept.)
    const r = this.node.keeping(() => (kind === 'tx' ? this.node.submitTx(value) : this.node.submitShare(value)), (res) => res?.ok === true);
    this.onEvent({ type: 'open', kind, id, ok: r.ok, reason: r.reason });
    // What the node holds in the open is remembered as seen, and no copy of it is looked at
    // again. What it could not take is not: it may be offered again, when the node can take
    // it. (Remembered, a peer could keep a transaction out of a node for good by sending it
    // too early.)
    if (r.ok || r.reason === 'share_known') this.#remember(id, 'open');
    else this.seen.delete(id);
    if (!r.ok) return r;
    // (The entry as the pool that took it holds it: its waits are drawn from the pool's id, as
    // for a list that is asked for, not from `id`, which is of the bytes on the wire.)
    let e;
    if (kind === 'tx') {
      const digest = itemDigest(value, this.node.ledger.book).toString('hex');
      this.#opened(digest, id);
      e = this.node.mempool.entries.find((x) => x.id === digest);
    } else {
      const key = hex(r.id);
      this.#openKey(id, key);
      e = { id: key, since: this.node.shares.held.get(key).since };
    }
    // (Another payment of the same coin that is held on the stem here stays held, on its own
    // embargo: when that ends it is opened, and the mempool's rules say which stands.)
    const msg = peerSay.relay(kind, wire, false);
    for (const p of this.peers) {
      if (!p.hello || p === from || p.known.has(id)) continue;
      p.known.add(id);
      // One place, one wait (#shownIn), whoever dialled: all the connections of an address
      // group are told together, at the moment its links are shown the entry when they ask.
      this.#tellIn(p, kind, e, { msg: () => msg, sure: false });
    }
    return r;
  }

  // This peer has these bytes: it is not told of them.
  #hasIt(peer, id) {
    peer.known.add(id);
    const key = this.openKeys.get(id);
    if (key !== undefined) peer.tells.delete(key);
  }

  #onRelayed(peer, kind, wire, stem) {
    const isFault = kind === 'tx' ? txFault : shareFault;
    if (stem) {
      // Above what one peer may hand over, a stem is not read. (Whoever holds it opens it
      // after its embargo.)
      if (peer.tokens.stems < 1) return undefined;
      peer.tokens.stems -= 1;
    } else if (this.#beside(kind)) {
      // (Payments in the open are counted the same way, by themselves: the time for checks is not
      // asked for them.)
      if (peer.tokens.opens < 1) return this.#unread(peer, kind);
      peer.tokens.opens -= 1;
    }
    const id = wireId(wire);
    // What is in the open here is known to be: no copy of it is looked at again. (Once it is
    // shown to this peer: until then a copy is read and checked as at a node without it, but
    // for a share told in the open, for its cost; see above.)
    if (this.seen.get(id) === 'open' && ((kind === 'share' && !stem) || this.#openShown(this.#seesOf(peer), id))) {
      if (!stem) this.#hasIt(peer, id);
      return undefined;
    }
    if (stem) {
      const reason = this.#rejected(peer, id);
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
  // told: the verdict on a payment's proof, checked off the thread (#checkBeside): its time is not
  // the thread's, and none of the time for checks is asked for it or taken.
  #stemRead(peer, x, first, told = null) {
    const { kind, wire, value, id } = x;
    const isFault = kind === 'tx' ? txFault : shareFault;
    if (!this.epoch) this.#startEpoch();
    if (kind === 'share' && this.#aheadStill(peer, value)) return undefined;
    // Every stem copy of what is held on the stem here (a loop, a resend) is answered as a new
    // stem of it is by a node that does not hold it: read, checked once, and passed on or
    // opened, whoever gives it and however often it came (C-852, C-853 item 3).
    // What is held
    // here, and who gave it, is not to be told. The time for checks bounds the work for a share, the
    // turns for a payment (#inTurn), and the stems one peer may hand over both (#onRelayed).
    // With no time left for checking this peer's stems, a stem is not read, held here or
    // not. The node says so (to itself: an event and a count), and the peer stays.
    // While the connection still owes what it started with (#checkTimeLeft), that is the
    // node's doing and not the peer's: the stem is kept, held here or not, as what comes
    // in the open is (#keep), and read when the connection has made that up. Its giver
    // gives it once: a node hands the stems that waited for an edge to the peer it has
    // just dialled, whose connection is new there. (C-873: dropped, each waited at its
    // giver for its embargo and was opened there.)
    const sees = this.#seesOf(peer);
    const beside = this.#beside(kind);
    // (What any rule but the proof refuses is answered with no proof checked.)
    // (One of a peer's at a time: the next is not looked at before.)
    if (beside && told === null) {
      if (peer.checking) return first ? this.#keep(peer, x) : null;
      const early = this.#early(sees, value, id);
      if (early === null) return this.#checkBeside(peer, x, first, (r) => this.#stemRead(peer, x, true, r));
      if (!isFault(early.reason)) return undefined;
      this.#reject(peer, id, early.reason);
      return this.#fault(peer, `${kind}:${early.reason}`);
    }
    const left = beside ? 'own' : this.#checkTimeLeft(peer);
    if (left === null) {
      if (!first) return null;
      if (peer.checkTime.owes) return this.#keep(peer, x);
      return this.#stemUnread(peer, kind);
    }
    const held = this.stem.get(id);
    const { opens } = this.#routeOf(peer);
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
    // (All of it by what this peer is shown of the mempool, `sees`, as in #stemIn.)
    const keys = held ? this.#shown(kind, value) : [];
    const refused = this.#refusedTo(sees, value, keys);
    if (refused !== null) {
      r = this.#stemCheck(peer, left, () => ({ ok: false, reason: refused }));
    } else if (opens || (!this.#isOwn(peer) && !this.#edgeFor(peer))) {
      // What this node opens at once (this peer's stems are opened for the epoch, or there is no
      // edge for them) is taken in the open in the first place: one check, whether it was held
      // or not. It is told to every peer, the one that gave it included. (An own peer's waits
      // for an edge or its embargo, as this node's own does.)
      // A held one is verified anew: a verdict this node remembers would make it quicker
      // than a node that never saw the proof.
      this.onEvent({ type: 'stem', kind, id, own: false, to: null });
      r = this.#stemCheck(peer, left, () => (held ? this.#open(id, sees) : this.#openIn(kind, wire, value, null, id, sees)), true, told);
    } else if (held) {
      // Checked as a new stem is (anew), then it goes this peer's way (never back to it).
      r = this.#stemCheck(peer, left, () => this.#stemable(kind, value, keys, sees), false, told);
      if (r.ok) {
        // Its giver's group is one the stem leaves out from now on, when its edge goes too
        // (#retryHeld; C-935 item 1). Every one is kept, as long as the stem is held: each cost
        // a check, and those are bounded.
        // (At a peer's first copy the stem takes its place among the held as one given now:
        // the order in which held stems go on, and make room, tells nothing of an earlier hold.)
        if (this.#ownKept(held) && !this.#isOwn(peer)) {
          this.stem.delete(id);
          this.stem.set(id, held);
        }
        for (const g of this.#avoidFor(peer)) held.avoid.add(g);
        this.#route(id, peer);
      }
    } else r = this.#stemCheck(peer, left, () => this.#stemIn(kind, wire, value, peer), false, told);
    if (!r.ok && isFault(r.reason)) this.#reject(peer, id, r.reason);
    if (r.reason === 'share_time_ahead') this.#aheadOfTime(peer, value);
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
  // told: as in #stemRead. (What a block waits for is checked here at once, unless the node waits for
  // no proof on its thread, `allBeside`; `asked` 'held', the
  // answer to getHeld, is not.)
  #openRead(peer, x, first, asked = false, told = null) {
    const { kind, wire, value, id } = x;
    // (sees: what this peer is shown of the pools: #openIn, #onRelayed.)
    const sees = this.#seesOf(peer);
    if (this.seen.get(id) === 'open' && (kind === 'share' || this.#openShown(sees, id))) return undefined;
    // A transaction a peer sent in the open that the mempool had no room for is not read
    // again for a short while from the same address group, asked for or not, while
    // the tip stands and nothing has left the mempool (#noRoom): the answer is the same for
    // every copy. Held on the stem here or not, the same, so that the time it takes says
    // nothing of what the node holds.
    if (kind === 'tx' && this.#noRoomStill(peer, id)) {
      peer.known.add(id);
      return undefined;
    }
    if (kind === 'share') {
      if (this.#aheadStill(peer, value)) {
        peer.known.add(id);
        return undefined;
      }
      const early = this.node.shareBefore(value, sees);
      if (!early.ok && early.reason !== 'node_halted') {
        peer.known.add(id);
        if (this.stem.has(id)) this.#unhold(id);
        this.onEvent({ type: 'open', kind, id, ok: false, reason: early.reason });
        if (early.reason === 'share_known') this.#remember(id, 'open');
        else this.seen.delete(id);
        return shareFault(early.reason) ? this.#fault(peer, `share:${early.reason}`) : undefined;
      }
    }
    // (`asked` 'named': a `named` answer at a node that waits for no proof on its thread,
    // `allBeside`. It is checked beside the thread in its turn, and kept until then whatever room
    // is left for what is kept: it is never asked for again. One answer's worth at most waits for
    // each peer, #askNamed.)
    const beside = this.#beside(kind) && asked !== true;
    if (beside && told === null) {
      if (peer.checking) return first ? this.#keep(peer, x, asked === 'named') : null;
      const early = this.#early(sees, value, id);
      this.#hasIt(peer, id);
      if (early === null) return this.#checkBeside(peer, x, first, (r) => this.#openRead(peer, x, true, asked, r));
      this.#openRefused(id, early);
      return txFault(early.reason) ? this.#fault(peer, `${kind}:${early.reason}`) : undefined;
    }
    const left = beside ? 'own' : this.#checkTimeLeft(peer);
    if (left === null && !asked) return first ? this.#keep(peer, x) : null;
    this.#hasIt(peer, id);
    // If it was in its stem here, the stem is over. And it is checked anew then, every
    // proof and hash, as a stem copy of it is: a node that answered sooner than one that
    // never saw it would tell that it held it (owner ruling, C-893:
    // "while a share is held, its open copy is checked anew (no memo shortcut) so
    // holders time the same as non-holders"; a held transaction's proofs alike).
    // And what was not held is checked the same way, by every node (owner ruling, C-898:
    // "every node checks every share's open copy the same private way (anew with the
    // wait), so holders and non-holders time the same"). The two ways were not one cost:
    // made anew, a hash whose key is in place waits a set-up out, and the plain way does
    // not, and gives a hash it keeps at none; so a node that held a share was told from
    // one that did not wherever the share's key or hash was there already.
    const s = this.stem.has(id) ? this.#unhold(id) : null;
    const r = this.#ends(s, () => this.#timed(peer, left, () => this.#told(told, () => this.node.verifyAnew(() => this.#openIn(kind, wire, value, peer, id, sees)))));
    if (kind === 'tx' && !r.ok && r.reason === 'mempool_full') this.#noRoom(peer, id);
    if (r.reason === 'share_time_ahead') this.#aheadOfTime(peer, value);
    const isFault = kind === 'tx' ? txFault : shareFault;
    return !r.ok && isFault(r.reason) ? this.#fault(peer, `${kind}:${r.reason}`) : undefined;
  }

  // Keep what this peer sent in the open and there was no time to check: so many for a
  // connection, and so many bytes. Past that it is not read (and the peer is not taken to
  // know it: whoever has it may send it to the node again).
  // (A stem is kept the same way, and only while the connection owes what it started
  // with: #stemRead. The peer is not taken to know a stem, kept or read.)
  // sure: kept whatever room is left (what this node asked for, #openRead 'named'), and it
  // takes none of that room: the room is for what a peer sends unasked, and what the node asked
  // for has its own bound (#askNamed).
  #keep(peer, x, sure = false) {
    if (peer.later.some((y) => y.id === x.id && y.stem === x.stem)) return undefined;
    const size = sure ? 0 : wireSize(x.wire);
    if (!sure && (peer.later.filter((y) => y.sure !== true).length >= this.limits.unreadKeep || peer.laterBytes + size > this.limits.unreadKeepBytes)) return x.stem ? this.#stemUnread(peer, x.kind) : this.#unread(peer, x.kind);
    if (!x.stem) peer.known.add(x.id);
    peer.later.push({ ...x, size, ...(sure ? { sure: true } : {}) });
    peer.laterBytes += size;
    this.stats.kept += 1;
    this.onEvent({ type: 'kept', key: peer.key, what: x.kind });
    return this.#readLater(peer);
  }

  // Look at what is kept for this peer when it has time for a check again.
  #readLater(peer) {
    if (peer.gone || peer.laterTimer !== null || this.#nextKept(peer) < 0) return undefined;
    peer.laterTimer = this.#later(() => {
      peer.laterTimer = null;
      this.#readKept(peer);
    }, Math.min(250, Math.max(20, Math.ceil(this.#checkWait(peer)))));
    return undefined;
  }

  // The place of the next that may be read of what is kept for this peer, or -1: the first, or the
  // first that is no payment while one of its payments is checked beside the thread (#checkBeside).
  #nextKept(peer) {
    return peer.checking && this.node.checksLater ? peer.later.findIndex((y) => y.kind !== 'tx') : (peer.later.length === 0 ? -1 : 0);
  }

  #readKept(peer) {
    try {
      for (let at = this.#nextKept(peer); !peer.gone && at >= 0; at = this.#nextKept(peer)) {
        const x = peer.later[at];
        if ((x.stem ? this.#stemRead(peer, x, false) : this.#openRead(peer, x, false)) === null) break;
        const [done] = peer.later.splice(at, 1);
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
