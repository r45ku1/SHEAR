// Shear pool login and the stratum connection. Login is the worker-name rule in crypto/qr.
// The first line is that object and nothing else. After that, the bytes are shares: each a
// 128-byte header and a 99-byte coinbase, which the pool admits in the connection's turns. A
// text line after login hangs the connection up and drops it from the live set.
//
// Addresses (Owner ruling C-1246 card Q1, and the Owner's cards R4-1 and R4-2). With `proxy`,
// the port is behind the TLS front, which reaches it from loopback and tells it each miner's
// address first: in the PROXY v1 line stock nginx sends (`proxy: 'v1'`, nginx
// `proxy_protocol on`), or in a PROXY v2 header (`proxy: 'v2'`). Each is read strictly, and a
// connection without a good one is hung up with no line. Else the address is the socket's own.
// An IPv4 address is one address, an IPv6 one its /48 (shear_fair.js addressKey). It is held in
// memory only, for the turns and the room, and is never logged or saved: for as long as the
// address has a connection, and ADDRESS_KEEP_MS after its last one goes, with the time of the
// last share the pool took from it.
//
// The port's room (shear_fair.js; Owner rulings C-1244 card P2 and C-1246 card Q2, and the
// Owner's cards R4-2, K5-2, K6-1, K7-1 and K7-3). It holds maxSockets connections. With it
// full, a new connection takes the place of a connection not logged in yet that has waited
// PENDING_KEEP_MS and is not one of a proven address's first PROVEN_PENDING_KEPT, one of the
// address with the most such connections not logged in (the oldest of them); with none such
// it is let in while fewer than pendingRoom (one in eight of the room) are not logged in, or
// none is, and refused past that. A login takes the place of a logged-in connection of the
// address that holds the most seats (the new login counted), so an address that holds seats
// gives up its own. Of addresses with as many, the one whose shares taken carried the least
// work over provenMs goes, then the one quiet longest: the one whose last share the pool took
// is oldest, or that never had one. Logging in again makes no address less quiet, and a frame
// the pool refused makes no one less quiet. Of the address's connections the oldest goes,
// whether or not a share of it waits (its shares already read are checked all the same). There
// is no timer on a quiet miner: it gives way only to a new login on a full port. A connection
// that has not logged in within loginMs is hung up; one whose login came in that time and is
// held (startStratum, behind) waits for its job past it.
//
// The shares a connection sends wait in the pool for its turns at the port's checking time
// (CheckTurns, by address; the addresses that are not proven share one group, the Owner's card
// K5-3, and the refused ones another; an address that is not proven, with WORK_STRIKES shares
// that failed their work within WORK_STRIKE_MS, is refused new connections for WORK_REFUSE_MS,
// the Owner's card K6-3); while one waits, or while its answers fill its part of the serving
// space (fairServeBytes), the pool does not read the connection, so what a miner sends is held
// by the miner's own socket and never thrown away (one that gave its place is answered nothing
// more, so its answers hold its reading no longer; what it has sent and the pool has not read
// when its second (HANG_MS) ends goes with it). A connection is hung up only for what no
// honest miner does: a text line after login, anything sent while its login is held, a login
// past its serving share, more shares at once than the cap allows in a second, or a share that
// fails its work (`share_work`, after its answer). A hung-up connection is closed within
// HANG_MS even if it does not read; nothing of it is kept, and it may connect again at once.
import net from 'node:net';
import { availableParallelism } from 'node:os';
import { performance } from 'node:perf_hooks';
import { HASH_AHEAD, HASH_ANEW } from '../../crypto/qr/ledger.js';
import { QHEADER_LEN } from '../../crypto/qr/block.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { decodeCoinbase, tierWork } from '../../crypto/qr/share_dag.js';
import { CheckTurns, SERVE_BUDGET, SHARES_PER_SECOND, SHARE_WIRE, addressKey, fairServeBytes, networkBlock, otherThreadMs } from './shear_fair.js';
import { JOB_TICK_MS, jobCache, selfHash } from './shear_job.js';

// How long a connection has to send its login line.
export const LOGIN_MS = 10_000;
// How long a login that comes while the pool is behind its linked node is held for the job of
// the block the pool is checking (startStratum, behind). A miner waits 20 s in all for the
// answer to its login, from the moment it dials, and dials again 5 s after a refusal
// (sheark-miner/quill/pool.js DIAL_MS and RETRY_MS, the same in every published miner): the
// hold leaves that wait five seconds for the dial and the way.
export const LOGIN_HOLD_MS = 15_000;
// How long at a time the thread answers held logins before it lets other work in (ms).
export const HOLD_SLICE_MS = 8;
// How long a connection that is hung up has to take what the pool still sends it.
export const HANG_MS = 1_000;
// The Owner's card K6-2: an address is proven for PROVEN_MS after a share the pool took from
// it, and its record (memory only, never logged or saved) is kept that long after its last
// connection goes; an address with no share taken in that time is kept ADDRESS_KEEP_MS after
// its last one goes (ShearK-Miner closes its connection and dials again for each job). The
// records of addresses with no connection are at most the port's room, the oldest unproven
// going first.
export const PROVEN_MS = 2 * 60 * 60 * 1000;
export const ADDRESS_KEEP_MS = 60_000;
// The Owner's cards K5-2 and K6-1: on a full port a connection that has not logged in gives its
// place to a newcomer only once it has waited this long, and never while it is one of a proven
// address's first PROVEN_PENDING_KEPT (K7-3);
// with none that may, the newcomer is let in while fewer than one in eight of the port's places
// are held by connections not logged in (its login then takes a seat as any login does), and
// refused past that.
export const PENDING_KEEP_MS = 2_000;
// The Owner's cards K5-3 and K6-3: an address with WORK_STRIKES shares that failed their work
// within WORK_STRIKE_MS is refused new connections for WORK_REFUSE_MS (memory only, never logged
// or saved), at most REFUSED_MAX addresses at once (the oldest go first); a proven address is
// never refused. The addresses that are not proven share one turn group.
export const WORK_STRIKES = 3;
export const WORK_STRIKE_MS = 600_000;
export const WORK_REFUSE_MS = 600_000;
export const REFUSED_MAX = 65_536;
// One address holds at most this many closed connections with shares waiting (the TLS front's
// limit on one address's connections, pool/deploy/nginx-stratum-tls.conf): no address fills the
// room the port keeps for them all.
export const GONE_PER_ADDRESS = 64;
// An address of the pool's own host (a front with no PROXY setting): never refused, since it
// stands for every miner behind that front.
const ownHost = (key) => key.startsWith('v4:127.') || key.startsWith('v4:0.') || key === 'v6:0:0:0';
// The turn groups of those addresses, and of the refused ones (their connections already open
// take their turns there, together, until they go): no address key is written so.
const UNPROVEN = '*unproven';
const REFUSED = '*refused';
// While a share the pool could not hash is its last word, its own hash is tried again this often.
export const HASH_RECHECK_MS = 10_000;
// The Owner's card K7-1: the work an address's shares carried, counted over provenMs (two
// hours) in this many steps (memory only, never logged or saved).
export const WORK_STEPS = 24;
// The Owner's card K7-3: a proven address keeps this many of its connections not logged in
// from giving way; the rest give way as any other's do.
export const PROVEN_PENDING_KEPT = 2;
// The Owner's card K8-4: a share that fails its work costs a proven address this many parts of
// its turns in all (its own check's among them), so its junk takes a quarter of the turns an
// honest address's shares do. It is never refused for it (K6-3).
export const PROVEN_JUNK_PARTS = 4;
// The Owner's card K8-1: before a check, the hashes of the shares that come next are made with
// its own, several at once on the hash's own threads (shear_hash.js shearHashBatchNow, the
// node's HASH_AHEAD; the addon holds four): at most the machine's cores less one, up to
// PORT_AHEAD_MAX. Each check then finds its hash made, and what the look ahead took is charged
// to the check it was made for.
export const PORT_AHEAD_MAX = 4;
export function portAheadWidth(cores) {
  return Math.max(1, Math.min(PORT_AHEAD_MAX, (Number.isInteger(cores) ? cores : 1) - 1));
}
// The pool's look ahead: of the shares given ({ header, coinbase, template }), those that pass
// all a share shows without its hash (the node's shareBefore) go to the node's several-core
// hash, where it has one and there are two or more. It decides nothing: each share is checked
// in its turn as it always was, and reads its hash from the hash itself. One that fails made
// nothing.
export function nodeAhead(node) {
  return (shares) => {
    const ahead = node?.dag?.shareHash?.[HASH_AHEAD];
    if (typeof ahead !== 'function' || !Array.isArray(shares)) return;
    // (A node whose hash is made anew for every check that keeps nothing, HASH_ANEW: a pool that
    // dials seeds, shear_boot.js poolShareHash. Its check of a miner's share reads no hash made
    // before, so one made ahead would be made twice: none is.)
    if (typeof node.dag.shareHash[HASH_ANEW] === 'function') return;
    const headers = [];
    for (const s of shares) {
      try {
        if (node.dag.shareBefore(s).ok) headers.push(s.header);
      } catch {
        // Its own check says what is wrong with it.
      }
    }
    if (headers.length < 2) return;
    try {
      ahead(headers);
    } catch {
      // Each is hashed by itself.
    }
  };
}

export function acceptLogin(msg) {
  return parseMinerLogin(msg);
}

// The PROXY v1 line stock nginx sends first (`proxy_protocol on`; the HAProxy PROXY protocol,
// version 1): `PROXY TCP4 <src> <dst> <sport> <dport>`, `PROXY TCP6 ...` or `PROXY UNKNOWN`,
// ended by CR LF, at most PROXY_V1_MAX bytes in all. Read strictly: single spaces, addresses of
// the named family, ports in plain digits up to 65535, printable text. Gives { need } while it
// is not whole, { ok: false } for anything else, or { ok: true, length, address } (null for
// UNKNOWN, the front's own).
export const PROXY_V1_MAX = 107;
const PROXY_V1_HEAD = Buffer.from('PROXY ');
const V4_PART = /^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$/;
const PORT_TEXT = /^(0|[1-9][0-9]{0,4})$/;
const isV4 = (a) => {
  const parts = a.split('.');
  return parts.length === 4 && parts.every((p) => V4_PART.test(p));
};
export function readProxyV1(buf) {
  const have = Math.min(buf.length, PROXY_V1_HEAD.length);
  if (!buf.subarray(0, have).equals(PROXY_V1_HEAD.subarray(0, have))) return { ok: false };
  const end = buf.subarray(0, PROXY_V1_MAX).indexOf('\r\n');
  if (end < 0) {
    const lf = buf.subarray(0, PROXY_V1_MAX).indexOf(0x0a);
    if (lf >= 0 || buf.length >= PROXY_V1_MAX) return { ok: false };
    return { need: buf.length + 1 };
  }
  const text = buf.subarray(0, end);
  for (const b of text) if (b < 0x20 || b > 0x7e) return { ok: false };
  const words = text.toString('latin1').split(' ');
  const length = end + 2;
  if (words[1] === 'UNKNOWN') return { ok: true, length, address: null };
  if (words.length !== 6 || !PORT_TEXT.test(words[4]) || !PORT_TEXT.test(words[5]) || Number(words[4]) > 65535 || Number(words[5]) > 65535) return { ok: false };
  const [, fam, src, dst] = words;
  if (fam === 'TCP4' && isV4(src) && isV4(dst)) return { ok: true, length, address: src };
  if (fam === 'TCP6' && net.isIPv6(src) && net.isIPv6(dst)) return { ok: true, length, address: src };
  return { ok: false };
}

// The PROXY v2 header the TLS front sends first (the HAProxy PROXY protocol, version 2): its
// 12-byte mark, version 2 with PROXY (a miner's connection, TCP over IPv4 or IPv6) or LOCAL
// (the front's own), and the length of what follows. Gives { need } while it is not whole,
// { ok: false } for anything else, or { ok: true, length, address } (null for LOCAL).
const PROXY_MARK = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
export const PROXY_MAX = 16 + 536;
export function readProxyV2(buf) {
  const have = Math.min(buf.length, PROXY_MARK.length);
  if (!buf.subarray(0, have).equals(PROXY_MARK.subarray(0, have))) return { ok: false };
  if (buf.length < 16) return { need: 16 };
  const verCmd = buf[12];
  const fam = buf[13];
  const len = buf.readUInt16BE(14);
  if (verCmd >> 4 !== 2 || 16 + len > PROXY_MAX) return { ok: false };
  if (buf.length < 16 + len) return { need: 16 + len };
  const body = buf.subarray(16, 16 + len);
  if (verCmd === 0x20) return { ok: true, length: 16 + len, address: null };
  if (verCmd !== 0x21) return { ok: false };
  if (fam === 0x11 && len >= 12) return { ok: true, length: 16 + len, address: [...body.subarray(0, 4)].join('.') };
  if (fam === 0x21 && len >= 36) {
    const words = [];
    for (let i = 0; i < 16; i += 2) words.push(body.readUInt16BE(i).toString(16));
    return { ok: true, length: 16 + len, address: words.join(':') };
  }
  return { ok: false };
}

// A line read in time that grows with its length: the chunks are kept as they come and only
// the newest is searched for the end of the line. push(chunk) gives null while there is no
// whole line, 'long' once there are more than max bytes before one, or { line, rest }.
export function lineReader(max) {
  const parts = [];
  let size = 0;
  return {
    push(chunk) {
      const nl = chunk.indexOf(0x0a);
      const limit = typeof max === 'function' ? max() : max;
      if (nl < 0) {
        parts.push(chunk);
        size += chunk.length;
        return size > limit ? 'long' : null;
      }
      if (size + nl > limit) return 'long';
      parts.push(chunk.subarray(0, nl));
      const line = Buffer.concat(parts, size + nl).toString('utf8');
      parts.length = 0;
      size = 0;
      return { line, rest: Buffer.from(chunk.subarray(nl + 1)) };
    },
  };
}

function writeLine(socket, obj, done) {
  socket.write(`${JSON.stringify(obj)}\n`, done);
}

// ready(): whether the pool may give work now (shear_boot.js: it has its Sentinel node and is
// not behind it). A worker that logs in while it may not is told `pool_syncing` and hung up on,
// unless its login is held (behind, below); it can dial again at once.
// behind(): whether the pool may give no work only because it is behind its node, with that
// node linked, and near it (shear_boot.js): it is checking a block the node has named, and
// will be level in the seconds that takes. A login that comes then is not hung up on: it is
// held, as a connection not logged in (it has their places on a full port and gives way as
// they do; no logged-in miner goes for it while it is held), and is given the job of the new
// tip when the pool may give work again. It is told `pool_syncing` after all when holdMs is
// over, or at once when behind() is no longer so and the pool still may give none (the node's
// link went).
// One that sends anything while it is held is hung up on. Held logins are answered oldest
// first, HOLD_SLICE_MS at a time. Without behind (the default) no login is held.
// stats: the pool's counts by worker name (shear_stats.js), or none. A worker is counted from
// the job it is given, under the name it logged in with and nothing else of its connection.
// box: the pool's pickup boxes (shear_box.js), or none. With them, the answer to a share the
// pool took carries a one-time token: the right to leave one sealed receipt for that share
// under the worker's name, which only the miner that sent the share is given.
// fee: the pool's fee, or none: { open(), drop(poolCommitment) } (shear_share.js). Every job
// names the fee and a pool commitment opened for that job alone (`feeBps`, `poolCommitment`;
// 0 and zeros where the pool takes none), and a share is taken only at that fee and under
// that commitment: the fee is the share's own choice, so the miner is told it before it mines.
const NO_POOL = Buffer.alloc(48);

// serveBudget: the serving space (shear_fair.js SERVE_BUDGET); maxSockets the room it gives.
// peerMs(): the time the pool's node has spent checking its own peers' frames in all (ms), to
// be taken out of the port's checking time; busyMs(): the thread's busy time in all (ms,
// shear_fair.js threadBusyMs), given in its place: then all the thread's time on other than
// the port's own checks is taken out (the peers' answers and the stats service too). jobs: the job cache (shear_job.js jobCache).
// proxy: false, or the port is behind the TLS front, which sends each connection's address
// first: 'v1' (the PROXY v1 line) or 'v2' (the PROXY v2 header).
// onHashFault(reason): a share the pool could not hash, checked twice: the pool's own fault, not
// its miner's. Said once, and again only after a hash has worked since. Until then a login is
// told `hash_fault` and given no job, and the pool tries its own hash (hashCheck, by default
// shear_job.js selfHash) every hashRecheckMs. goneRoom: the closed connections with shares
// waiting the port holds (maxSockets).
export function startStratum({ node, book = null, host = '127.0.0.1', port = 0, admit = null, ready = () => true, behind = () => false, holdMs = LOGIN_HOLD_MS, stats = null, box = null, fee = null, serveBudget = SERVE_BUDGET, maxSockets = Math.floor(serveBudget / SHARE_WIRE), loginMs = LOGIN_MS, peerMs = () => 0, busyMs = null, jobs = null, proxy = false, addressKeepMs = ADDRESS_KEEP_MS, pendingKeepMs = PENDING_KEEP_MS, pendingRoom = Math.floor(maxSockets / 8), provenMs = PROVEN_MS, refuseMs = WORK_REFUSE_MS, minuteMs = 60_000, strikeMs = WORK_STRIKE_MS, workStrikes = WORK_STRIKES, gonePerAddress = GONE_PER_ADDRESS, goneRoom = maxSockets, onHashFault = () => {}, hashCheck = () => selfHash(node), hashRecheckMs = HASH_RECHECK_MS, hashAhead = nodeAhead(node), aheadWidth = portAheadWidth(availableParallelism()), aheadNow = () => true } = {}) {
  if (!node) throw new Error('pool_node');
  if (!Number.isInteger(serveBudget) || serveBudget < SHARE_WIRE) throw new Error('pool_room');
  if (!Number.isInteger(maxSockets) || maxSockets < 1 || !Number.isInteger(loginMs) || loginMs < 1) throw new Error('pool_room');
  if (!Number.isInteger(pendingRoom) || pendingRoom < 0 || !(provenMs > 0) || !Number.isInteger(workStrikes) || workStrikes < 1) throw new Error('pool_room');
  if (!Number.isInteger(holdMs) || holdMs < 0) throw new Error('pool_room');
  if (typeof behind !== 'function') throw new Error('pool_hold');
  if (proxy !== false && proxy !== 'v1' && proxy !== 'v2') throw new Error('pool_proxy');
  const readProxy = proxy === 'v1' ? readProxyV1 : readProxyV2;
  const cache = jobs ?? jobCache(node);
  if (busyMs !== null && typeof busyMs !== 'function') throw new Error('pool_busy');
  let other = peerMs;
  const turns = new CheckTurns({ now: () => performance.now(), peerMs: () => other() });
  if (busyMs !== null) other = otherThreadMs(busyMs, turns);
  // Every connection the port holds, in the order they came; those not logged in yet; and those
  // hung up and not yet closed.
  const sockets = new Set();
  const pending = new Set();
  const hanging = new Set();
  // Logins held while the pool is behind its node (behind), in the order they came: each
  // connection -> { at, seat() }. They are among `pending` still.
  const heldLogins = new Map();
  // Connections that have gone with shares read and not yet checked, at most maxSockets: a
  // share a miner sent is checked though it gave up waiting for the answer.
  let goneWaiting = 0;
  // Those of each address (key -> the way to let each go), at most gonePerAddress.
  const goneBy = new Map();
  // Frames checked once already for a hash the pool could not make (shear_share.js pow_error),
  // and whether the pool has said so since a hash last worked.
  const powAgain = new WeakSet();
  // Frames whose hash a look ahead made, or tried to (K8-1).
  const aheadDone = new WeakSet();
  // A share hashed ahead in another's check: its part of that time (ms), billed when it comes.
  const aheadCost = new WeakMap();
  let hashSaid = false;
  // Connections behind the front still sending their headers.
  let inFlight = 0;
  const landed = (socket) => {
    if (!socket.inFlight) return;
    socket.inFlight = false;
    inFlight -= 1;
  };
  let closed = false;
  // How many addresses' work a full port's logins have summed (a count, for its cost).
  let workSums = 0;
  // Each address with a connection (or one closed with shares still waiting), or with one gone
  // in its time (provenMs for a proven one, addressKeepMs else): how many it has and the last
  // share the pool took from it (memory only). `idle` and `idleProven` hold those with none, in
  // the order their last one went.
  const addresses = new Map();
  const idle = new Map();
  const idleProven = new Map();
  // The connections of each address counted in it (open, or closed with shares waiting).
  const bySeat = new Map();
  // Whether the address had a share taken within provenMs.
  const provenKey = (key, now = performance.now()) => key !== null && now - (addresses.get(key)?.lastShare ?? -Infinity) < provenMs;
  // Each unproven address's shares that failed their work in the window: key -> times (memory
  // only), in the order of their last.
  const strikes = new Map();
  // Addresses refused for a share that failed its work: key -> until (memory only). Every one is
  // refused for as long, so they are in the order they end.
  const refused = new Map();
  // Refusals a share taken ends, at the next minute's start: key -> that start. A refusal ends
  // no sooner, so that one who shares the address and dials it again and again learns no more
  // than which minute a share was taken in: every other answer of the pool changes once a
  // minute. (Only one that would end later goes here, and each is set to the next minute's
  // start from now, so they are in the order they end.)
  const ending = new Map();
  const minuteStart = (now) => now - (Date.now() % minuteMs);
  const minuteEnd = (now) => minuteStart(now) + minuteMs;
  // Whether the address was proven at the start of this minute (a share taken within provenMs
  // before it): what a share that fails its work is judged by, so a proof is seen to begin and
  // end only at a minute's start, never at the second of a share.
  const provenAtMinute = (key, now) => {
    const a = addresses.get(key);
    if (!a) return false;
    const from = minuteStart(now);
    const t = a.lastShare <= from ? a.lastShare : a.before;
    return from - t < provenMs;
  };
  // A refusal; `soon`: one of an address that had a share taken in this minute, which ends at
  // the next minute's start (it is proven from then).
  const refuse = (key, soon = false) => {
    if (key === null || ownHost(key)) return;
    refused.delete(key);
    ending.delete(key);
    if (soon) ending.set(key, minuteEnd(performance.now()));
    else refused.set(key, performance.now() + refuseMs);
    while (refused.size > REFUSED_MAX) refused.delete(refused.keys().next().value);
    // Its connections already open, and the shares its closed ones sent, take their turns in the
    // refused group from now: a neighbour's honest shares are checked all the same.
    regroupSeat(key);
  };
  // A share of the address failed its work: its third in the window refuses it; one proven at
  // this minute's start, or one of the pool's own machine, never. A share taken counts its
  // failures of before no more only from then (they are not cleared at its second), and one
  // that had a share taken in this minute is refused only to the next minute's start.
  const failedWork = (key) => {
    if (key === null || ownHost(key)) return;
    const now = performance.now();
    if (provenAtMinute(key, now)) return;
    const times = (strikes.get(key) ?? []).filter((t) => now - t < strikeMs);
    strikes.delete(key);
    times.push(now);
    if (times.length >= workStrikes) {
      refuse(key, (addresses.get(key)?.lastShare ?? -Infinity) > minuteStart(now));
      return;
    }
    strikes.set(key, times);
    while (strikes.size > REFUSED_MAX) strikes.delete(strikes.keys().next().value);
  };
  // (A proven address is never refused: one proven while it was ends its refusal, at the
  // next minute's start.)
  const isRefused = (key) => {
    if (key === null) return false;
    const until = refused.get(key) ?? ending.get(key);
    return until !== undefined && performance.now() < until;
  };
  // A refusal that ends: the address's connections take their turns in its group as it is now.
  const sweep = (now) => {
    for (const map of [refused, ending]) {
      for (const [key, until] of map) {
        if (until > now) break;
        map.delete(key);
        regroupSeat(key);
      }
    }
    for (const [key, times] of strikes) {
      if (now - times[times.length - 1] < strikeMs) break;
      strikes.delete(key);
    }
    for (const [key, at] of idle) {
      if (now - at < addressKeepMs) break;
      idle.delete(key);
      addresses.delete(key);
    }
    for (const [key, at] of idleProven) {
      if (now - at < provenMs) break;
      idleProven.delete(key);
      addresses.delete(key);
    }
    while (idle.size + idleProven.size > maxSockets) {
      const from = idle.size > 0 ? idle : idleProven;
      const key = from.keys().next().value;
      from.delete(key);
      addresses.delete(key);
    }
  };
  // The held logins, oldest first: each is given its job once the pool may give work, told
  // `pool_syncing` once the pool is no longer just behind its node or its own time is over,
  // and held on otherwise. HOLD_SLICE_MS at a time: the rest in the thread's next turn, after
  // what else waits for it.
  let heldNext = null;
  const serveHeld = () => {
    if (heldLogins.size === 0 || heldNext !== null) return;
    const may = ready();
    const wait = !may && behind() === true;
    const now = performance.now();
    for (const [socket, h] of heldLogins) {
      // (Those after it came later.)
      if (wait && now - h.at < holdMs) return;
      if (performance.now() - now >= HOLD_SLICE_MS) {
        heldNext = setImmediate(() => {
          heldNext = null;
          // (The job of the tip as it is now, if it has moved again.)
          if (ready()) {
            try {
              cache.tick?.();
            } catch {
              // (As in the clock's turn.)
            }
          }
          serveHeld();
        });
        return;
      }
      heldLogins.delete(socket);
      if (may) h.seat();
      else {
        pending.delete(socket);
        writeLine(socket, { ok: false, reason: 'pool_syncing' });
        hangUp(socket);
      }
    }
  };
  // The pool's clock makes the job at a new tip or the minute's start (shear_job.js): no login
  // makes one.
  let hashTried = 0;
  const ticker = setInterval(() => {
    // No job while the pool may give none (it is not caught up with its node).
    if (ready()) {
      try {
        cache.tick?.();
      } catch {
        // (A job that throws is a refusal the cache holds.)
      }
    }
    // (After the job is made: a held login is given the new tip's.)
    serveHeld();
    if (hashSaid) {
      const now = performance.now();
      if (now - hashTried >= hashRecheckMs) {
        hashTried = now;
        let works = false;
        try {
          works = hashCheck() === true;
        } catch {
          works = false;
        }
        if (works) hashSaid = false;
      }
    }
  }, JOB_TICK_MS);
  ticker.unref?.();
  // And on a port no one joins, once a second at most: a record is held no longer than its time
  // and a second.
  const sweeper = setInterval(() => sweep(performance.now()), Math.max(10, Math.min(1_000, Math.floor(addressKeepMs / 60))));
  sweeper.unref?.();
  const seatIn = (socket) => {
    const key = socket.seatKey;
    if (key === null || socket.counted) return;
    socket.counted = true;
    idle.delete(key);
    idleProven.delete(key);
    let a = addresses.get(key);
    if (!a) {
      a = { n: 0, lastShare: -Infinity, before: -Infinity, work: [] };
      addresses.set(key, a);
    }
    a.n += 1;
    let set = bySeat.get(key);
    if (!set) bySeat.set(key, (set = new Set()));
    set.add(socket);
    sweep(performance.now());
  };
  const seatOut = (socket) => {
    if (!socket.counted) return;
    socket.counted = false;
    const set = bySeat.get(socket.seatKey);
    if (set) {
      set.delete(socket);
      if (set.size === 0) bySeat.delete(socket.seatKey);
    }
    const a = addresses.get(socket.seatKey);
    if (!a) return;
    a.n -= 1;
    if (a.n <= 0) {
      const now = performance.now();
      (provenKey(socket.seatKey, now) ? idleProven : idle).set(socket.seatKey, now);
      sweep(now);
    }
  };
  // When the pool last took a share from the connection's address (a connection with no
  // address is one of its own), -Infinity where it never did.
  const lastShare = (socket) => (socket.seatKey === null ? socket.ownShare : (addresses.get(socket.seatKey)?.lastShare ?? -Infinity));
  // The work of the shares taken from the connection's address (or from it, with none) over the
  // last provenMs, in WORK_STEPS steps: [step, work] pairs, the newest last.
  const workStep = provenMs / WORK_STEPS;
  const workHeld = (socket) => (socket.seatKey === null ? socket.ownWork : (addresses.get(socket.seatKey)?.work ?? null));
  const addWork = (steps, now, work) => {
    const at = Math.floor(now / workStep);
    while (steps.length > 0 && steps[0][0] <= at - WORK_STEPS) steps.shift();
    if (steps.length > 0 && steps[steps.length - 1][0] === at) steps[steps.length - 1][1] += work;
    else steps.push([at, work]);
  };
  const workOf = (socket, now) => {
    const steps = workHeld(socket);
    if (!steps) return 0n;
    const from = Math.floor(now / workStep) - WORK_STEPS;
    let sum = 0n;
    for (const [at, w] of steps) if (at > from) sum += w;
    return sum;
  };
  // Whether the connection's address had a share taken within provenMs.
  const proven = (socket, now = performance.now()) => now - lastShare(socket) < provenMs;
  // The turn group a connection's checks go by: its address's own once that has a share accepted
  // in the record, else the one group of all the addresses with none (null: one of its own).
  const groupOf = (socket) => (isRefused(socket.seatKey) ? REFUSED : proven(socket) ? socket.seatKey : UNPROVEN);
  // Inside the unproven group an address takes its turns in its network block's (the Owner's
  // card K7-2); elsewhere it is a block of its own.
  const blockOf = (socket, group) => (group === UNPROVEN ? (networkBlock(socket.seatKey) ?? undefined) : undefined);
  const placeTurn = (socket) => {
    const group = groupOf(socket);
    turns.regroup(socket.turn, group, socket.seatKey, blockOf(socket, group));
  };
  // Every connection of the address takes its turns in its group as it is now.
  const regroupSeat = (key) => {
    const set = key === null ? null : bySeat.get(key);
    if (!set) return;
    for (const s of set) if (s.turn && !s.turn.gone) placeTurn(s);
  };
  const tookShare = (socket, work = 0n) => {
    const now = performance.now();
    socket.ownShare = now;
    const a = socket.seatKey === null ? null : addresses.get(socket.seatKey);
    const was = a !== undefined && a !== null && now - a.lastShare < provenMs;
    if (a) {
      // (The newest share before this minute: the proof as it stood at the minute's start.)
      if (a.lastShare <= minuteStart(now)) a.before = a.lastShare;
      a.lastShare = now;
    }
    // Proven now: refused no more from the next minute's start (one that ends sooner by its
    // time ends then).
    if (socket.seatKey !== null) {
      const until = refused.get(socket.seatKey);
      const end = minuteEnd(now);
      if (until !== undefined && end < until) {
        refused.delete(socket.seatKey);
        ending.set(socket.seatKey, end);
      }
    }
    if (work > 0n) {
      if (a) addWork(a.work, now, work);
      else if (socket.seatKey === null) addWork((socket.ownWork ??= []), now, work);
    }
    if (socket.turn) placeTurn(socket);
    // An address just proven takes all its connections' turns in its own group.
    if (a && !was) regroupSeat(socket.seatKey);
  };
  // A share of a proven address failed its work: its group owes the parts past its own check's
  // (the Owner's card K8-4), kept by its address while it has no connection.
  const junk = (turn) => {
    const key = turn.group?.key;
    if (typeof key === 'string' && key !== UNPROVEN && key !== REFUSED && provenKey(key)) turns.owe(turn, PROVEN_JUNK_PARTS - 1);
  };
  // The connections not logged in that may give their place to a newcomer: those that have
  // waited pendingKeepMs, but a proven address's first PROVEN_PENDING_KEPT (the Owner's cards
  // K5-2 and K7-3). In the order they came.
  const givers = (now) => {
    const out = [];
    const kept = new Map();
    for (const s of pending) {
      // (One still sending its header is no place that may give way.)
      if (s.inFlight) continue;
      if (proven(s, now)) {
        const n = (kept.get(s.seatKey) ?? 0) + 1;
        kept.set(s.seatKey, n);
        if (n <= PROVEN_PENDING_KEPT) continue;
      }
      if (now - s.loginAt >= pendingKeepMs) out.push(s);
    }
    return out;
  };
  // A newcomer on a full port (the Owner's cards K5-2 and K6-1): of the connections not logged in
  // that may give their place, one of the address with the most of them gives way to it, the
  // oldest of those; with none that may, it may come while fewer than pendingRoom others are
  // not logged in, or none is. Whether it may come.
  const roomFor = (socket) => {
    const others = sockets.size - (sockets.has(socket) ? 1 : 0);
    if (others < maxSockets) return true;
    const now = performance.now();
    const counts = new Map();
    let waiting = 0;
    for (const s of pending) {
      if (s === socket) continue;
      waiting += 1;
      counts.set(s.seatKey ?? s, (counts.get(s.seatKey ?? s) ?? 0) + 1);
    }
    let out = null;
    let most = 0;
    for (const s of givers(now)) {
      if (s === socket) continue;
      const n = counts.get(s.seatKey ?? s);
      if (n > most) {
        out = s;
        most = n;
      }
    }
    if (out !== null) {
      hangUp(out, true);
      return true;
    }
    // (With none not logged in it comes: its login takes a seat.)
    if (waiting === 0 || waiting < pendingRoom) return true;
    // The places are shared by network block (the Owner's card K8-3): of the block that holds
    // the most, where that is more than an even share among the blocks there (the newcomer's
    // counted), the youngest gives way to a newcomer of another block.
    const blockOf_ = (s) => networkBlock(s.seatKey) ?? s;
    const mine = blockOf_(socket);
    const byBlock = new Map();
    const came = new Map();
    for (const s of pending) {
      if (s === socket || s.inFlight) continue;
      came.set(s, came.size);
      const b = blockOf_(s);
      let list = byBlock.get(b);
      if (!list) byBlock.set(b, (list = []));
      list.push(s);
    }
    // (A proven address's first two count here as any: the places are the blocks' to share.
    // Of blocks that hold as many, the one whose youngest came last.)
    let top = null;
    let held = 0;
    for (const [b, list] of byBlock) {
      held += list.length;
      if (top === null || list.length > top[1].length || (list.length === top[1].length && came.get(list.at(-1)) > came.get(top[1].at(-1)))) top = [b, list];
    }
    const blocks = byBlock.size + (byBlock.has(mine) ? 0 : 1);
    if (top === null || top[0] === mine || top[1].length * blocks <= held) return false;
    hangUp(top[1].at(-1), true);
    return true;
  };
  const cap = () => fairServeBytes(Math.max(1, sockets.size), serveBudget);

  // A connection hung up on for what it sent loses the shares it has waiting; one that gives
  // its place to another (`room`) keeps them: they are checked in its turns all the same.
  const hangUp = (socket, room = false) => {
    if (socket.hung) return;
    socket.hung = true;
    socket.refused = !room;
    sockets.delete(socket);
    pending.delete(socket);
    heldLogins.delete(socket);
    // One that gives its place is its address's still while its shares wait (finish).
    if (!room) seatOut(socket);
    if (socket.turn && !room) turns.leave(socket.turn);
    // One that gives its place is answered nothing more, so its unread answers hold it no
    // longer: its shares go on being checked in its turns.
    if (socket.turn && room) {
      turns.hold(socket.turn, false);
      pump();
    }
    if (room && !socket.destroyed) socket.readOn?.();
    if (socket.destroyed) return;
    hanging.add(socket);
    const timer = setTimeout(() => socket.destroy(), HANG_MS);
    timer.unref?.();
    socket.once('close', () => clearTimeout(timer));
    socket.end();
  };

  // One check at a time, each in its own turn of the event loop, so the port reads and serves
  // between them.
  let stepping = false;
  let waitTimer = null;
  const pump = () => {
    if (stepping || closed) return;
    stepping = true;
    setImmediate(step);
  };
  const step = () => {
    stepping = false;
    if (closed) return;
    if (waitTimer !== null) {
      clearTimeout(waitTimer);
      waitTimer = null;
    }
    const got = turns.next();
    if (got.turn) {
      got.turn.check();
      pump();
    } else if (got.waitMs !== undefined) {
      waitTimer = setTimeout(() => {
        waitTimer = null;
        pump();
      }, got.waitMs);
    }
  };

  const server = net.createServer((socket) => {
    socket.on('error', () => socket.destroy());
    if (closed) {
      socket.destroy();
      return;
    }
    // The address its turns and its room go by (memory only): the socket's own, or the one the
    // front names first.
    socket.seatKey = proxy ? null : addressKey(socket.remoteAddress);
    socket.counted = false;
    socket.ownShare = -Infinity;
    socket.loginAt = performance.now();
    if (isRefused(socket.seatKey)) {
      socket.destroy();
      return;
    }
    // Behind the front its address is known only from its header: there it is let in to send
    // it while the port may yet take it (one may give way, or there is room under the bound),
    // and takes its place once its header is read; here it takes it now.
    if (proxy) {
      if (sockets.size >= maxSockets) {
        const now = performance.now();
        // (One still sending its header is no place that may give way to the next.)
        const may = givers(now).length;
        // Those still sending their headers are fewer than the places they may yet have.
        if (inFlight >= may + Math.max(1, pendingRoom)) {
          socket.destroy();
          return;
        }
      }
      socket.inFlight = true;
      inFlight += 1;
    } else if (!roomFor(socket)) {
      socket.destroy();
      return;
    }
    sockets.add(socket);
    pending.add(socket);
    seatIn(socket);
    let buf = Buffer.alloc(0);
    let phase = proxy ? 'proxy' : 'login';
    const loginTimer = setTimeout(() => {
      if (phase !== 'open') hangUp(socket);
    }, loginMs);
    loginTimer.unref?.();
    let template = null;
    let block = null;
    let seat = null;
    let worker = null;
    // The fee of this connection's job: { feeBps, poolCommitment }.
    let due = null;
    // Whether that fee's commitment has paid its share: it pays one, and this connection has no
    // other job.
    let paid = false;
    // Whether a coinbase names that fee, unspent. On a pool with a fee, a share that does not is
    // not hashed ahead: its check refuses it before any hash (shear_share.js).
    const namesDue = (cb) => fee === null || (!paid && due !== null && cb.feeBps === due.feeBps && cb.poolCommitment.equals(due.poolCommitment));
    // The shares it sent that wait for its turns, and whether its answers fill its part.
    const frames = [];
    socket.hasShares = () => frames.length > 0;
    let blocked = false;
    // Gone (closed) with shares read and not yet checked; and whether it was let go of.
    let gone = false;
    let finished = false;
    const finish = () => {
      if (finished) return;
      finished = true;
      seatOut(socket);
      if (gone) {
        goneWaiting -= 1;
        const held = goneBy.get(socket.seatKey ?? socket);
        held?.delete(letGo);
        if (held && held.size === 0) goneBy.delete(socket.seatKey ?? socket);
      }
      if (turn !== null) turns.leave(turn);
      if (seat !== null) seat.close();
      // The job goes with its miner, and its fee with the job.
      if (fee !== null && due !== null) fee.drop(due.poolCommitment);
    };
    // A closed one let go of with its shares: one of the unproven address holding the most
    // closed connections, its place taken by a proven address's (the room for them full).
    const letGo = () => {
      frames.length = 0;
      finish();
    };
    // Its turn, made once its address is known: in its address's group, or in the group of all
    // the addresses with no share taken of late, by its address.
    let turn = null;
    const joinTurns = () => {
      const group = groupOf(socket);
      turn = turns.join(group, socket.seatKey, blockOf(socket, group));
      // Its next share, as a look ahead sees it (K8-1), or null where it has none to hash ahead.
      turn.peek = () => {
        const raw = frames[0];
        if (!raw || template === null) return null;
        try {
          const coinbase = decodeCoinbase(raw.subarray(QHEADER_LEN));
          if (!namesDue(coinbase)) return null;
          return { raw, share: { header: Buffer.from(raw.subarray(0, QHEADER_LEN)), coinbase, template } };
        } catch {
          return null;
        }
      };
      turn.check = checkOne;
      socket.turn = turn;
    };
    const reader = lineReader(() => cap());
    // What the pool said of a share, for its counts: the work is the share's own tier's.
    // The work a share taken carried: its own tier's.
    const shareWork = (result, coinbase) => {
      try {
        return result && result.ok && coinbase ? tierWork(coinbase.tier) : 0n;
      } catch {
        return 0n;
      }
    };
    const counted = (result, coinbase = null) => {
      // A share the pool could not hash twice is the pool's fault: not counted against its
      // miner; the pool says so once, until a hash works.
      if (result && result.reason === 'pow_error') {
        if (!hashSaid) {
          hashSaid = true;
          hashTried = performance.now();
          try {
            onHashFault('pow_error');
          } catch {
            // (Said: a hook that throws holds no share up.)
          }
        }
        return;
      }
      if (result && (result.ok || result.reason === 'share_work')) hashSaid = false;
      if (seat === null) return;
      seat.share(result, shareWork(result, coinbase));
    };
    // Read again once nothing of it waits. (One that gave its place is answered nothing more, so
    // its unread answers hold its reading no longer either: it is read on until it goes.)
    const reread = () => {
      if ((!socket.hung || gaveWay()) && frames.length === 0 && (!blocked || gaveWay())) socket.resume();
    };
    const answered = () => {
      if (!blocked || socket.hung || socket.writableLength > cap()) return;
      blocked = false;
      turns.hold(turn, false);
      reread();
      pump();
    };
    const answer = (obj) => {
      writeLine(socket, obj, answered);
      if (socket.writableLength > cap()) {
        blocked = true;
        turns.hold(turn, true);
      }
    };
    const checkOne = () => {
      const raw = frames.shift();
      const from = performance.now();
      let coinbase = null;
      let result;
      try {
        coinbase = decodeCoinbase(raw.subarray(QHEADER_LEN));
      } catch {
        coinbase = null;
      }
      // The hashes of the shares that come next are made with this one's (K8-1), each share's
      // part of that time billed to its own turn when it comes (this one's now). Not while the
      // supply replay hashes on the same threads: the look ahead would wait for it.
      let extra = aheadCost.get(raw) ?? 0;
      aheadCost.delete(raw);
      if (coinbase !== null && namesDue(coinbase) && aheadWidth > 1 && !aheadDone.has(raw) && aheadNow()) {
        const list = [{ header: Buffer.from(raw.subarray(0, QHEADER_LEN)), coinbase, template }];
        const raws = [raw];
        const done = (t) => {
          const p = t.peek?.();
          return !p || aheadDone.has(p.raw);
        };
        for (const t of turns.upcoming(turn, aheadWidth - 1, done)) {
          const next = t.peek();
          list.push(next.share);
          raws.push(next.raw);
        }
        if (list.length >= 2) {
          for (const r of raws) aheadDone.add(r);
          const h0 = performance.now();
          try {
            hashAhead(list);
          } catch {
            // Each is hashed by itself.
          }
          const each = (performance.now() - h0) / list.length;
          for (const r of raws) if (r !== raw) aheadCost.set(r, each);
          extra -= each * (list.length - 1);
        }
      }
      if (coinbase === null) {
        result = { ok: false, reason: 'malformed' };
      } else {
        try {
          result = admit({ header: Buffer.from(raw.subarray(0, QHEADER_LEN)), coinbase, template, block, fee: due });
        } catch {
          result = { ok: false, reason: 'malformed' };
        }
      }
      // A hash the pool itself could not make is its own fault: the share is checked once more,
      // in its next turn, before it is answered (ShearK-Miner offers no share twice).
      if (result && result.reason === 'pow_error' && !powAgain.has(raw)) {
        powAgain.add(raw);
        frames.unshift(raw);
      }
      if (frames[0] === raw) {
        turns.charge(turn, performance.now() - from + extra, true);
        return;
      }
      turns.charge(turn, performance.now() - from + extra, frames.length > 0);
      const after = performance.now();
      try {
        answerOne(raw, result, coinbase);
      } finally {
        // Its answer and its counts are its own too.
        turns.bill(turn, performance.now() - after);
      }
    };
    const answerOne = (raw, result, coinbase) => {
      if (result && result.ok) paid = true;
      // One that is going or has gone is answered nothing; its share counts, unless it was
      // hung up on for what it sent. A share that fails its work refuses its address from here
      // too.
      if (gone || socket.hung) {
        if (!socket.refused) {
          counted(result, coinbase);
          if (result && result.ok) tookShare(socket, shareWork(result, coinbase));
          if (result && result.reason === 'share_work') {
            socket.refused = true;
            frames.length = 0;
            junk(turn);
            turns.leave(turn);
            failedWork(socket.seatKey);
          }
        }
        if (gone && frames.length === 0) finish();
        // One that gave its place is read on until it goes.
        else if (!gone) reread();
        return;
      }
      counted(result, coinbase);
      if (result && result.ok) {
        tookShare(socket, shareWork(result, coinbase));
        answer(box !== null && worker !== null ? { ok: true, receipt: box.token(worker) } : { ok: true });
      } else answer({ ok: false, reason: (result && result.reason) || 'refused' });
      // A share that fails its work is no honest miner's: it is answered, then hung up on.
      if (result && result.reason === 'share_work') {
        junk(turn);
        failedWork(socket.seatKey);
        hangUp(socket);
        return;
      }
      reread();
    };
    if (!proxy) joinTurns();
    // A login on a full port: a logged-in connection of the address that holds the most seats
    // gives way; of addresses with as many, the one with the least work taken over provenMs
    // (the Owner's card K7-1), then the one whose last share the pool took is oldest; of its
    // connections, the oldest.
    const makeRoom = () => {
      if (sockets.size <= maxSockets) return;
      const now = performance.now();
      // Its own address's other logged-in connection of the same name with no share waiting goes
      // first, the oldest (the Owner's card K8-2: a rig's next login takes the seat of its last,
      // and never another rig's of that address).
      if (socket.seatKey !== null) {
        let own = null;
        for (const s of bySeat.get(socket.seatKey) ?? []) {
          if (s === socket || s.hung || pending.has(s) || !sockets.has(s) || s.hasShares() || s.loginName !== socket.loginName) continue;
          if (own === null || s.loginAt < own.loginAt) own = s;
        }
        if (own !== null) {
          hangUp(own, true);
          return;
        }
      }
      const seats = new Map();
      let most = 0;
      for (const s of sockets) {
        if (pending.has(s)) continue;
        const k = s.seatKey ?? s;
        const n = (seats.get(k) ?? 0) + 1;
        seats.set(k, n);
        if (n > most) most = n;
      }
      // (The work is summed only for the addresses that hold as many seats as the most.)
      const works = new Map();
      const workBy = (s) => {
        const k = s.seatKey ?? s;
        let w = works.get(k);
        if (w === undefined) {
          works.set(k, (w = workOf(s, now)));
          workSums += 1;
        }
        return w;
      };
      const better = (a, b) => {
        if (b === null) return true;
        const sa = seats.get(a.seatKey ?? a);
        const sb = seats.get(b.seatKey ?? b);
        if (sa !== sb) return sa > sb;
        const wa = workBy(a);
        const wb = workBy(b);
        if (wa !== wb) return wa < wb;
        const qa = lastShare(a);
        const qb = lastShare(b);
        if (qa !== qb) return qa < qb;
        return a.loginAt < b.loginAt;
      };
      let quiet = null;
      for (const s of sockets) {
        if (s === socket || pending.has(s) || seats.get(s.seatKey ?? s) < most) continue;
        if (better(s, quiet)) quiet = s;
      }
      if (quiet === null) for (const s of givers(now)) if (s !== socket) { quiet = s; break; }
      if (quiet !== null) hangUp(quiet, true);
    };
    // (A logged-in one that gave its place to another still has its shares read until it goes:
    // one sent before it saw the pool end is checked as those read before.)
    const gaveWay = () => socket.hung && !socket.refused && phase === 'open';
    // For hangUp, as it gives its place: with none of its shares waiting it is read again at
    // once (with some waiting, after the last of them is checked: answerOne).
    socket.readOn = () => reread();
    // Hung up on for what it sent: one that gave its place is as well, and its shares not
    // checked go with it (on its close it is let go of).
    const sentWrong = () => {
      if (!socket.hung) {
        hangUp(socket);
        return;
      }
      socket.refused = true;
      frames.length = 0;
      if (turn !== null) turns.leave(turn);
    };
    socket.on('data', (chunk) => {
      if (socket.hung && !gaveWay()) return;
      // A held login is waiting for its job: a miner sends nothing until it has one.
      if (phase === 'held') {
        hangUp(socket);
        return;
      }
      if (phase === 'proxy') {
        buf = buf.length === 0 ? chunk : Buffer.concat([buf, chunk]);
        const got = readProxy(buf);
        if (got.need !== undefined) return;
        landed(socket);
        if (!got.ok) {
          hangUp(socket);
          return;
        }
        socket.seatKey = got.address === null ? null : addressKey(got.address);
        if (isRefused(socket.seatKey) || !roomFor(socket)) {
          hangUp(socket);
          return;
        }
        seatIn(socket);
        joinTurns();
        chunk = Buffer.from(buf.subarray(got.length));
        buf = Buffer.alloc(0);
        phase = 'login';
        if (chunk.length === 0) return;
      }
      if (phase === 'login') {
        const got = reader.push(chunk);
        if (got === 'long') {
          hangUp(socket);
          return;
        }
        if (got === null) return;
        const line = got.line;
        buf = got.rest;
        let msg;
        try {
          msg = JSON.parse(line);
        } catch {
          hangUp(socket);
          return;
        }
        const login = acceptLogin(msg);
        if (!login.ok) {
          hangUp(socket);
          return;
        }
        clearTimeout(loginTimer);
        // The login's job, or the refusal it is hung up on with.
        const seatLogin = () => {
          phase = 'open';
          pending.delete(socket);
          // One of an address refused since it came is given no job.
          if (isRefused(socket.seatKey)) {
            hangUp(socket);
            return;
          }
          // While the pool cannot hash, a share sent it is work lost: no job is given.
          if (hashSaid) {
            writeLine(socket, { ok: false, reason: 'hash_fault' });
            hangUp(socket);
            return;
          }
          let made = null;
          try {
            made = cache.current();
          } catch {
            // (The chain could not be read: no job, and the pool goes on.)
            made = { ok: false, reason: 'chain_unread' };
          }
          if (!made.ok) {
            writeLine(socket, { ok: false, reason: made.reason });
            hangUp(socket);
            return;
          }
          let openedFee = null;
          try {
            openedFee = fee === null ? { ok: true, feeBps: 0, poolCommitment: NO_POOL } : fee.open();
          } catch {
            openedFee = null;
          }
          if (!openedFee || !openedFee.ok) {
            writeLine(socket, { ok: false, reason: (openedFee && openedFee.reason) || 'fee_unopened' });
            hangUp(socket);
            return;
          }
          due = { feeBps: openedFee.feeBps, poolCommitment: openedFee.poolCommitment };
          template = made.template;
          block = made.block;
          if (stats !== null) seat = stats.login(login.worker);
          worker = login.worker;
          socket.loginName = login.worker;
          answer({ ok: true, book, job: { ...made.job, feeBps: due.feeBps, poolCommitment: due.poolCommitment.toString('hex') }, figures: made.figures });
          makeRoom();
        };
        if (!ready()) {
          // Behind its linked node the pool is level again in the seconds a block's check takes:
          // the login is held for that block's job (behind, above).
          if (holdMs > 0 && buf.length === 0 && behind() === true) {
            phase = 'held';
            heldLogins.set(socket, { at: performance.now(), seat: seatLogin });
            return;
          }
          phase = 'open';
          pending.delete(socket);
          writeLine(socket, { ok: false, reason: 'pool_syncing' });
          hangUp(socket);
          return;
        }
        seatLogin();
      }
      else buf = buf.length === 0 ? chunk : Buffer.concat([buf, chunk]);
      if (phase !== 'open' || (socket.hung && !gaveWay())) return;
      if (!admit) {
        if (buf.length === 0 || buf.indexOf(0x0a) < 0) return;
        sentWrong();
        return;
      }
      const before = frames.length;
      const readFrom = performance.now();
      let at = 0;
      while (at < buf.length) {
        if (buf[at] === 0x7b) {
          sentWrong();
          return;
        }
        if (buf.length - at < SHARE_WIRE) break;
        frames.push(Buffer.from(buf.subarray(at, at + SHARE_WIRE)));
        at += SHARE_WIRE;
      }
      buf = at === 0 ? buf : Buffer.from(buf.subarray(at));
      // What reading its frames took is counted to its own group's turns.
      if (turn !== null) turns.bill(turn, performance.now() - readFrom);
      if (frames.length > SHARES_PER_SECOND) {
        if (!socket.hung) {
          hangUp(socket);
          return;
        }
        frames.length = SHARES_PER_SECOND;
      }
      if (frames.length > before) {
        socket.pause();
        // (An address whose last share taken is out of the record goes back among the unproven.)
        placeTurn(socket);
        turns.want(turn);
        pump();
      }
    });
    socket.on('close', () => {
      landed(socket);
      clearTimeout(loginTimer);
      sockets.delete(socket);
      pending.delete(socket);
      heldLogins.delete(socket);
      hanging.delete(socket);
      // Shares it sent that were read are checked in its turns (ShearK-Miner closes a seat it
      // gave up waiting on), unless it was hung up on for what it sent.
      const gkey = socket.seatKey ?? socket;
      const held = goneBy.get(gkey);
      // (The pool's own machine stands for every miner behind a front: only the port's room
      // holds it.)
      const own = typeof gkey === 'string' && ownHost(gkey);
      const ownRoom = own || (held?.size ?? 0) < gonePerAddress;
      // The room for them full, a proven address's shares take the place of the oldest closed
      // connection of the unproven address that holds the most, or with none, of the address
      // that holds more than it does and the most; where its own bound leaves it room (else
      // they would be let go after the other's had been).
      if (!closed && turn !== null && frames.length > 0 && !socket.refused && goneWaiting >= goneRoom && ownRoom && provenKey(socket.seatKey)) {
        let most = null;
        for (const [k, set] of goneBy) if (!provenKey(typeof k === 'string' ? k : null) && (most === null || set.size > most.size)) most = set;
        // With none of an unproven address there, of the address that holds the most but its own.
        if (most === null) for (const [k, set] of goneBy) if (k !== gkey && set.size > (held?.size ?? 0) && (most === null || set.size > most.size)) most = set;
        if (most !== null) most.values().next().value();
      }
      if (!closed && turn !== null && frames.length > 0 && !socket.refused && goneWaiting < goneRoom && ownRoom) {
        gone = true;
        goneWaiting += 1;
        if (held) held.add(letGo);
        else goneBy.set(gkey, new Set([letGo]));
        return;
      }
      finish();
    });
  });
  return new Promise((resolve, reject) => {
    const failed = (err) => {
      // A port that cannot listen leaves no clock running.
      closed = true;
      clearInterval(sweeper);
      clearInterval(ticker);
      reject(err);
    };
    server.once('error', failed);
    server.listen(port, host, () => {
      server.off('error', failed);
      server.on('error', () => {});
      resolve({
        port: server.address().port,
        book,
        maxSockets,
        // What the port holds now: its live connections, those hung up and not yet closed,
        // and the bytes of answers it holds for them all.
        room() {
          let queued = 0;
          for (const s of sockets) queued += s.writableLength;
          for (const s of hanging) queued += s.writableLength;
          return { live: sockets.size, hanging: hanging.size, queued };
        },
        // How many connections not logged in a full port takes past its room.
        pendingRoom,
        // How many logins it holds for the job of the block the pool is checking (a count).
        get held() {
          return heldLogins.size;
        },
        // How many addresses it holds a record of (a count: never which).
        get addressCount() {
          return addresses.size;
        },
        // How many addresses' work its logins on a full port have summed (a count).
        get workSums() {
          return workSums;
        },
        close() {
          closed = true;
          clearInterval(sweeper);
          clearInterval(ticker);
          if (waitTimer !== null) clearTimeout(waitTimer);
          if (heldNext !== null) clearImmediate(heldNext);
          heldNext = null;
          heldLogins.clear();
          for (const s of [...sockets, ...hanging]) s.destroy();
          return new Promise((done) => server.close(() => done()));
        },
      });
    });
  });
}
