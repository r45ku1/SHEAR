// The pool's stats service: a small HTTP server. It answers from the pool's own counts
// (shear_stats.js), and for that it takes nothing in:
//   GET /api/stats          the pool as a whole: totals only, with no worker name and no figure
//                           of one in it. What moves with each share the pool is sent
//                           (`poolHashrate`, `accepted`, `stale`, `refused`) is renewed only
//                           at the quarter hours of the clock, as it stood then, with
//                           `poolHashrate` to two significant digits. Its
//                           `hashrate` is the network's, averaged over the
//                           chain's last 144 blocks (below)
//   GET /api/miner/<tag>    { ok, tag }: the name asked and no figure, for every name alike
//                           (Owner ruling FS-8): nothing is looked up, so a name the pool
//                           counts and one it has never seen get the same answer for the same
//                           work; 404 unknown_miner for text that is no worker name
// Everything else is refused: any other path (404) and any other method (405).
//
// Three more answers are counts and sums of the pool's node as it is now (Owner GO C-1185),
// with no worker name, address, transaction or peer in them:
//   GET /api/mempool               { ok, pending, tip, nodesOnline }: the transactions the
//                                  node holds that are in no block yet, the height of its
//                                  tip, and its node peers that are at that tip
//   GET /api/explorer/circulation  the public supply figures (shear_supply.js); the chain
//                                  reads of an answer not yet worked out take their time
//                                  from the explorer's budget, within one request's share
//                                  (below)
// and `nodesOnline` is in /api/stats too.
//
// The explorer's block answers are public facts of the node's chain, each block as its height,
// id and time and nothing else (Owner ruling C-1244 card P6):
//   GET /api/explorer/recent                         { ok, blocks }: the newest EXPLORER_RECENT
//   GET /api/explorer/search?height=<h>              { ok, blocks }: the block at that height
//   GET /api/explorer/search?id=<96 hex>             the block of that id, among the node's
//                                                    last ID_SEARCH_BLOCKS (its reorg window)
//   GET /api/explorer/search?from=<h>[&to=<h>]       the heights from..to (to the tip where no
//                                                    `to`), newest first, at most
//                                                    EXPLORER_RANGE_MAX of them
//   GET /api/explorer/search?to=<h>                  the EXPLORER_RANGE_MAX heights up to h (or
//                                                    to the tip), newest first
//   GET /api/explorer/block?id=<96 hex>[&height=<h>] { ok, block }, or 404 unknown_block: with
//                                                    a height, the block at that height where
//                                                    its id is that one, at any height
// A range, or the newest, that reaches one request's share of the explorer's budget
// (EXPLORER_REQUEST_MS) is answered with the blocks read so far, newest first, and
// `partial: true`.
// A height is plain digits; an id is lower-case hex. A query with any other name, a name given
// twice, or a value that is not of its form is refused (400, bad_query); one that names no
// block of the chain gives none. It counts links of the node's peer layer, never
// the miner connections; a pool that is given no count says null, not a number.
//
// A pool with pickup boxes (shear_box.js, Owner ruling C-1174) also keeps and gives out the
// sealed receipts a miner leaves for its wallet. This is the one place a request's body is
// read: at most 16 KiB of JSON, never logged, holding bytes the pool cannot open.
//   POST /api/miner/<tag>/receipts            { token, receipt, session? } -> { ok }
//   GET  /api/miner/<tag>/receipts?after=<n>  { ok, box, oldest, next, receipts, sessions }
//
// A pool that is given its public host also says which host it is:
//   POST /api/mineview/challenge    { ok, poolHost, poolFee }
// A wallet's "My pool" check posts there and takes the pool only when `poolHost` is the host
// the user set (wallet/lib/pool_self_check.dart). The answer is the same for every request:
// nothing of the request is read, so the tag a wallet sends is not kept and names no miner.
// No challenge is given out, and there is no session, stats read or revoke behind it.
//
// It listens on this machine only, and refuses to start on any other address: a web server
// in front of it (pool/deploy) is what the public reaches. It writes no log and reads no
// client address, no forwarded-address header and no cookie, so nothing here ties one who
// asks about a name to that name. A receipts path matches a name exactly as it is written, and
// a name with no receipts gets the same page whether the pool has seen it or not.
import http from 'node:http';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { BLOCK_INTERVAL_MS, MIN_BITS, MAX_BITS } from '../../crypto/qr/difficulty.js';
import { shareFloorTier } from '../../crypto/qr/share_dag.js';
import { PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES } from '../../crypto/qr/share_pickup.js';

import { REORG_MAX_DEPTH } from '../../crypto/qr/node.js';

const LOOPBACK = new Set(['127.0.0.1', '::1']);
const MINER = '/api/miner/';
const CHECK = '/api/mineview/challenge';
const RECEIPTS = '/receipts';
// The most a receipt upload may be: a session header in base64 is 6.5 KiB.
export const RECEIPT_BODY_MAX = 16 * 1024;
export const EXPLORER_RECENT = 10;
export const EXPLORER_RANGE_MAX = 100;
// How far back a block is found by its id alone: the node's index of its recent blocks.
export const ID_SEARCH_BLOCKS = REORG_MAX_DEPTH + 1;
// Every path the service answers (a path ending in / with what follows it): the web servers in
// front of it (pool/deploy, deploy/) hand it these and no other.
export const STATS_ROUTES = Object.freeze(['/api/stats', '/api/mempool', '/api/explorer/circulation', '/api/explorer/recent', '/api/explorer/search', '/api/explorer/block', '/api/miner/', '/api/mineview/challenge']);
// The explorer's reads of the chain are made on the thread that checks miners' shares: they
// take their time from a budget of their own, a twentieth of the thread with a burst of a
// quarter second, and past it the service answers explorer_busy (503) and reads nothing. A
// read that took longer than the budget held is owed for, but never more than one burst.
export const EXPLORER_MS_PER_SEC = 50;
export const EXPLORER_BURST_MS = 250;
// The most of that budget one request may take (and one read more): a tenth of what comes
// back each second. The site lets one address ask at most once a second for block answers,
// five at once (pool/deploy), so one address takes at most a tenth of what comes back, and the
// rest is left for every other viewer. A range or the newest blocks that reach it answer the blocks read so far, newest
// first, marked `partial`; a circulation answer that reaches it is explorer_busy (a supply
// answer is never given in part).
export const EXPLORER_REQUEST_MS = 5;
// The budget is spent: explorer_busy (503). This request has had its share (CUT).
const BUSY = Symbol('explorer_busy');
const CUT = Symbol('explorer_cut');
const HEIGHT_TEXT = /^(0|[1-9][0-9]{0,15})$/;
const ID_TEXT = /^[0-9a-f]{96}$/;

// The query of a request as name -> value, or null where a name is given twice or a part is
// not name=value.
function queryOf(url) {
  const at = url.indexOf('?');
  const out = new Map();
  if (at < 0 || at === url.length - 1) return out;
  for (const part of url.slice(at + 1).split('&')) {
    const eq = part.indexOf('=');
    if (eq < 1) return null;
    const name = part.slice(0, eq);
    if (out.has(name)) return null;
    out.set(name, part.slice(eq + 1));
  }
  return out;
}
const heightOf = (v) => (typeof v === 'string' && HEIGHT_TEXT.test(v) && Number.isSafeInteger(Number(v)) ? Number(v) : null);
function blockFact(node, height) {
  const b = node.at(height);
  return { height, id: Buffer.from(b.id).toString('hex'), time: Number(b.timeMs) };
}
// The block of this id on the node's chain, among those it keeps an index of, or null.
// fact(h): the block at a height, read within the explorer's budget. The block is read once:
// the read that checks its id is the answer.
function factOfId(node, id, fact) {
  const h = node.index.get(id);
  if (!Number.isSafeInteger(h) || h > node.height) return null;
  const b = fact(h);
  return b.id === id ? b : null;
}
// The blocks from height `top` down to `bottom`, newest first: { blocks, partial }. A request
// may take only so much of the explorer's budget (EXPLORER_REQUEST_MS): once that, or the
// budget itself, is spent after one block or more, the blocks read so far are the answer,
// marked partial. A read that fails, or a budget spent before any block, is thrown.
function factsDown(node, top, bottom, fact) {
  const blocks = [];
  for (let h = top; h >= bottom; h--) {
    try {
      blocks.push(fact(node, h));
    } catch (e) {
      if (blocks.length > 0 && (e === CUT || e === BUSY)) return { blocks, partial: true };
      throw e;
    }
  }
  return { blocks, partial: false };
}
// The blocks a search names, newest first ({ blocks, partial }), or null for a query that is
// no search.
function searchBlocks(node, q, blockFact) {
  const names = [...q.keys()].sort().join();
  const tip = node.height;
  if (names === 'height') {
    const h = heightOf(q.get('height'));
    if (h === null) return null;
    return { blocks: h <= tip ? [blockFact(node, h)] : [], partial: false };
  }
  if (names === 'id') {
    const id = q.get('id');
    if (!ID_TEXT.test(id)) return null;
    const b = factOfId(node, id, (x) => blockFact(node, x));
    return { blocks: b === null ? [] : [b], partial: false };
  }
  if (names === 'to') {
    const to = heightOf(q.get('to'));
    if (to === null) return null;
    const top = Math.min(to, tip);
    return factsDown(node, top, Math.max(0, top - EXPLORER_RANGE_MAX + 1), blockFact);
  }
  if (names === 'from' || names === 'from,to') {
    const from = heightOf(q.get('from'));
    const to = q.has('to') ? heightOf(q.get('to')) : from === null ? null : Math.min(Math.max(tip, from), from + EXPLORER_RANGE_MAX - 1);
    if (from === null || to === null || from > to || to - from + 1 > EXPLORER_RANGE_MAX) return null;
    return factsDown(node, Math.min(to, tip), from, blockFact);
  }
  return null;
}
const BASE64 = /^[A-Za-z0-9+/]*={0,2}$/;

// Exactly n bytes from their one base64 form, or null.
function base64Bytes(v, n) {
  if (typeof v !== 'string' || v.length !== Math.ceil(n / 3) * 4 || !BASE64.test(v)) return null;
  const b = Buffer.from(v, 'base64');
  return b.length === n && b.toString('base64') === v ? b : null;
}

// A request's body, up to max bytes; null for one that is longer.
function bodyOf(req, max) {
  return new Promise((resolve) => {
    const said = Number(req.headers['content-length']);
    if (Number.isFinite(said) && said > max) {
      req.resume();
      resolve(null);
      return;
    }
    const parts = [];
    let size = 0;
    let over = false;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > max) over = true;
      else parts.push(chunk);
    });
    req.on('end', () => resolve(over ? null : Buffer.concat(parts)));
    req.on('error', () => resolve(null));
  });
}

// The `after` of a receipts read: 0 when none is given, null for text that is no count.
function afterOf(url) {
  const at = url.indexOf('?');
  const raw = at < 0 ? null : new URLSearchParams(url.slice(at + 1)).get('after');
  if (raw === null) return 0;
  return /^(0|[1-9][0-9]{0,14})$/.test(raw) ? Number(raw) : null;
}
// The fees a pool can open (crypto/qr: 0, 0.5, 1, 1.5 or 2 percent), in basis points.
const FEES_BPS = new Set([0, 50, 100, 150, 200]);
const HOST_NAME = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$/;

// A pool's public host as a wallet names it: a lower-case host name, with `:port` only where
// the pool is not on the usual one. Returns the text, or null where it is no such name.
export function poolHostOf(raw) {
  if (typeof raw !== 'string' || raw.length < 1 || raw.length > 259) return null;
  const at = raw.lastIndexOf(':');
  const name = at < 0 ? raw : raw.slice(0, at);
  if (name.length > 253 || !HOST_NAME.test(name)) return null;
  if (at < 0) return raw;
  const digits = raw.slice(at + 1);
  if (!/^[0-9]{1,5}$/.test(digits)) return null;
  const port = Number(digits);
  return port >= 1 && port <= 65535 ? raw : null;
}
// The chain figures a pool page shows (Owner ruling C-1182), read from the pool's node as
// they are now. Bits are a base-2 logarithm of work with 16 fraction bits (share_dag.js):
// `bitsPacked` is the next block's header value and `bits` the same as a plain number. A
// share's work is 2 to its tier, so the share floor in bits is the floor tier. A figure the
// node does not give is null: it is never made up.
const BITS_ONE = 65_536;
function chainFigures(node) {
  let packed = null;
  try {
    const tip = node.dag.tip;
    const next = node.dag.bitsRule(tip, tip.timeMs + 1n);
    if (Number.isInteger(next)) packed = next;
  } catch {
    packed = null;
  }
  const bits = packed === null ? null : packed / BITS_ONE;
  return {
    bits,
    bitsPacked: packed,
    blockBits: bits,
    shareBits: packed === null ? null : shareFloorTier(packed),
    liveMinBits: MIN_BITS / BITS_ONE,
    maxBits: MAX_BITS / BITS_ONE,
    targetBlockIntervalMs: Number(BLOCK_INTERVAL_MS),
  };
}

// The network's hashrate as a pool page shows it (COS-88): the average over the chain's last
// 144 blocks, or over every block while the chain has fewer. It is the work of those blocks
// (a block's work is the hashes it is expected to cost) over the time they took: from the
// time of the block before the first of them (the genesis block's, for a chain of 144 or
// fewer) to the time of the tip. It is read from the chain alone, so it is the same for
// everyone and whoever found the blocks, it moves only when a block comes, and it does not
// fall to nothing between two shares. A chain with no block yet has no such figure: null,
// never a number. onFail(): told when a read of the chain failed (the figure is then null).
//
// A header's time is not the moment its block was found: this pool's jobs carry the start of
// their minute, or a millisecond after the block before (shear_job.js), so blocks found in one
// minute are stamped a millisecond apart. The span is therefore never shorter than
// NETWORK_RATE_MIN_SPAN_MS, ten such minutes, so that what a header's time is off by is a small
// part of it: where the last 144 blocks span less, the window takes in older blocks (twice as
// many each time) until it spans that much, and a chain whose every block from genesis spans
// less has no figure yet (null).
export const NETWORK_RATE_BLOCKS = 144;
export const NETWORK_RATE_MIN_SPAN_MS = 600_000;
export function networkRate(node, { blocks = NETWORK_RATE_BLOCKS, onFail = () => {} } = {}) {
  const none = { hashrate: null, windowMs: null, blocks: null };
  try {
    const height = node.height;
    if (!Number.isSafeInteger(height) || height < 1) return none;
    const end = node.tip.timeMs;
    const timeAt = (base) => (base === 0 ? node.genesis.timeMs : node.at(base).timeMs);
    let n = Math.min(blocks, height);
    let start = timeAt(height - n);
    while (Number(end - start) < NETWORK_RATE_MIN_SPAN_MS && n < height) {
      n = Math.min(n * 2, height);
      start = timeAt(height - n);
    }
    const base = height - n;
    const span = Number(end - start);
    if (span < NETWORK_RATE_MIN_SPAN_MS) return none;
    const before = base === 0 ? 0n : node.store.head(base).work;
    const work = node.work - before;
    if (typeof work !== 'bigint' || work < 0n) return none;
    return { hashrate: (Number(work) * 1000) / span, windowMs: span, blocks: n };
  } catch {
    onFail();
    return none;
  }
}

// The blocks the pool found, as a pool page lists them (Owner GO C-1190): each row of the
// pool's own list (shear_stats.js) with whether it is confirmed. A block is confirmed once
// it and eight blocks after it stand in the chain (Technical Paper section 2: nine
// confirmations, the block itself the first), and pending before; one the node cannot read
// is not called confirmed. A block the chain no longer holds at its height (another branch
// won) is no block of the chain and is left out. A row holds the block's id and height,
// two times and that status: nothing of who found it. onFail(): told when a read failed.
export const CONFIRMED_BLOCKS = 9;
export function recentBlocksOf(node, rows, onFail = () => {}) {
  const out = [];
  for (const row of rows) {
    if (row.height > node.height) continue;
    let held = null;
    try {
      held = node.store.head(row.height).id.toString('hex') === row.id;
    } catch {
      held = null;
      onFail();
    }
    if (held === false) continue;
    out.push({ id: row.id, height: row.height, foundAt: row.foundAt, foundInMs: row.foundInMs, status: held === true && node.height - row.height + 1 >= CONFIRMED_BLOCKS ? 'confirmed' : 'pending' });
  }
  return out;
}

// The pool's own hashrate as the public is told it: two significant digits, or null where the
// counts tell none (from a start to the first renewal, shear_stats.js publicTotals).
const twoDigits = (v) => (typeof v === 'number' && Number.isFinite(v) ? Number(v.toPrecision(2)) : null);
// For counts that keep no totals by the quarter hour: none is told, never the counts as they are.
const NO_TOTALS = Object.freeze({ hashrate: null, accepted: null, stale: null, refused: null });

// A request is one short line and a few headers. One that takes longer is dropped.
const REQUEST_MS = 10_000;

function send(res, code, body, more = {}) {
  const text = JSON.stringify(body);
  res.writeHead(code, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(text),
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    ...more,
  });
  res.end(text);
}

// The worker name a path asks for, or null where it names none.
function tagOf(path) {
  let tag;
  try {
    tag = decodeURIComponent(path.slice(MINER.length));
  } catch {
    return null;
  }
  return parseMinerLogin({ worker: tag }).ok ? tag : null;
}

// stats: openShearStats(). node: the pool's node, for the height and the book it is on.
// publicHost: the host the public reaches this pool at, or null for a pool that does not say.
// feeBps: the fee the pool opened, in basis points; 0 where it opened none.
// box: the pool's pickup boxes (shear_box.js), or null for a pool that keeps none.
// Returns { host, port, close() }.
// nodesOnline(): the node peers at the node's tip, or null for a pool that gives no count.
// supply: the public supply figures (shear_supply.js), or null for a pool that keeps none.
export function startStatsHttp({ stats, node, book = null, host = '127.0.0.1', port = 0, publicHost = null, feeBps = 0, box = null, nodesOnline = null, supply = null } = {}) {
  if (!stats || !node) throw new Error('stats_service');
  if (!LOOPBACK.has(host) || !Number.isInteger(port) || port < 0 || port > 65535) {
    const err = new Error('stats_refused');
    err.code = 'stats_refused';
    throw err;
  }
  if (publicHost !== null && (poolHostOf(publicHost) === null || !FEES_BPS.has(feeBps))) {
    const err = new Error('pool_host_refused');
    err.code = 'pool_host_refused';
    throw err;
  }
  const online = () => {
    const n = nodesOnline === null ? null : nodesOnline();
    return Number.isSafeInteger(n) && n >= 0 ? n : null;
  };
  const check = publicHost === null ? null : { ok: true, poolHost: publicHost, poolFee: `${feeBps / 100}%` };
  // A receipt left for a wallet, or the receipts a wallet asks for.
  const receipts = (req, res, path) => {
    const tag = tagOf(path.slice(0, -RECEIPTS.length));
    if (req.method !== 'GET' && req.method !== 'POST') {
      req.resume();
      send(res, 405, { ok: false, reason: 'method' }, { allow: 'GET, POST' });
      return;
    }
    if (tag === null) {
      req.resume();
      send(res, 404, { ok: false, reason: 'unknown_miner' });
      return;
    }
    if (req.method === 'GET') {
      req.resume();
      const after = afterOf(String(req.url || ''));
      if (after === null) send(res, 400, { ok: false, reason: 'receipt_form' });
      else send(res, 200, box.page(tag, after));
      return;
    }
    bodyOf(req, RECEIPT_BODY_MAX).then((body) => {
      if (body === null) {
        send(res, 413, { ok: false, reason: 'receipt_size' });
        return;
      }
      let msg = null;
      try {
        msg = JSON.parse(body.toString('utf8'));
      } catch {
        msg = null;
      }
      const form = msg !== null && typeof msg === 'object' && !Array.isArray(msg);
      const receipt = form ? base64Bytes(msg.receipt, PICKUP_RECEIPT_BYTES) : null;
      const session = form && msg.session !== undefined ? base64Bytes(msg.session, PICKUP_SESSION_BYTES) : null;
      if (receipt === null || (form && msg.session !== undefined && session === null)) {
        send(res, 400, { ok: false, reason: 'receipt_form' });
        return;
      }
      const put = box.put(tag, { token: msg.token, receipt, session });
      send(res, put.ok ? 200 : put.reason === 'receipt_full' ? 429 : 400, put);
    });
  };
  // The explorer's budget of chain reads (EXPLORER_MS_PER_SEC), and work within it: the
  // explorer's block reads, and the supply answer's reads where it has none worked out yet.
  const budget = { ms: EXPLORER_BURST_MS, at: performance.now() };
  const spend = (work) => {
    const from = performance.now();
    budget.ms = Math.min(EXPLORER_BURST_MS, budget.ms + ((from - budget.at) * EXPLORER_MS_PER_SEC) / 1000);
    budget.at = from;
    if (budget.ms <= 0) throw BUSY;
    try {
      return work();
    } finally {
      const now = performance.now();
      // No more than one burst is owed: one slow read (a disk that hangs) shuts the explorer
      // for EXPLORER_BURST_MS / EXPLORER_MS_PER_SEC seconds at most.
      budget.ms = Math.max(-EXPLORER_BURST_MS, budget.ms - (now - from));
      budget.at = now;
    }
  };
  // One request's chain reads: each within the budget, and none once this request has taken
  // EXPLORER_REQUEST_MS of it (CUT; the first read is always tried). share(read) runs one read.
  const shareFor = () => {
    let used = 0;
    let reads = 0;
    return (read) => {
      if (reads > 0 && used >= EXPLORER_REQUEST_MS) throw CUT;
      const from = performance.now();
      try {
        return spend(read);
      } finally {
        used += performance.now() - from;
        reads += 1;
      }
    };
  };
  // One request's block reads, within its share.
  const factsFor = () => {
    const share = shareFor();
    return (_node, h) => share(() => blockFact(node, h));
  };
  // The chain figures of /api/stats change only with the chain's tip and the pool's own list of
  // found blocks: they are read once for each, however many ask. Figures worked out from a
  // read that failed are not kept: the next ask reads again.
  let chainMemo = null;
  const chainPart = (rows) => {
    let key = null;
    try {
      key = `${node.height}:${Buffer.from(node.tip.id).toString('hex')}:${rows.map((r) => `${r.height}.${r.id}`).join(',')}`;
    } catch {
      key = null;
    }
    if (key !== null && chainMemo !== null && chainMemo.key === key) return chainMemo.part;
    let failed = false;
    const fail = () => {
      failed = true;
    };
    const net = networkRate(node, { onFail: fail });
    const part = { hashrate: net.hashrate, hashrateWindowMs: net.windowMs, hashrateBlocks: net.blocks, recentBlocks: recentBlocksOf(node, rows, fail), height: node.height, figures: chainFigures(node) };
    chainMemo = key === null || failed ? null : { key, part };
    return part;
  };
  const server = http.createServer((req, res) => {
    try {
      answerOf(req, res);
    } catch (e) {
      // A read past the explorer's budget (or past one request's share of it), or a chain the
      // node could not read (a store fault): said as such, and the pool goes on.
      if (!res.headersSent) send(res, 503, { ok: false, reason: e === BUSY || e === CUT ? 'explorer_busy' : 'chain_unread' });
      else res.destroy();
    }
  });
  const answerOf = (req, res) => {
    const asked = String(req.url || '').split('?')[0];
    // `<tag>/receipts` only: a worker may be named `receipts` (/api/miner/receipts is that name's path).
    if (box !== null && asked.startsWith(MINER) && asked.endsWith(RECEIPTS) && asked.length > MINER.length + RECEIPTS.length) {
      receipts(req, res, asked);
      return;
    }
    // Nothing any other request carries is read but its method, its path and, for the
    // explorer's block answers, its query.
    req.resume();
    if (check !== null && String(req.url || '').split('?')[0] === CHECK) {
      if (req.method !== 'POST') send(res, 405, { ok: false, reason: 'method' }, { allow: 'POST' });
      else send(res, 200, check);
      return;
    }
    if (req.method !== 'GET') {
      send(res, 405, { ok: false, reason: 'method' }, { allow: 'GET' });
      return;
    }
    const path = String(req.url || '').split('?')[0];
    if (path === '/api/stats') {
      const all = stats.pool();
      // `hashrate` is the network's (COS-88); what the pool's own rigs gave it in the last
      // six hours is `poolHashrate`; `feeBps` is the fee every job names (0: none).
      const told = stats.publicTotals?.() ?? NO_TOTALS;
      const chain = chainPart(all.recentBlocks);
      send(res, 200, { ...all, hashrate: chain.hashrate, hashrateWindowMs: chain.hashrateWindowMs, hashrateBlocks: chain.hashrateBlocks, poolHashrate: twoDigits(told.hashrate), accepted: told.accepted, stale: told.stale, refused: told.refused, feeBps, recentBlocks: chain.recentBlocks, book, height: chain.height, ...chain.figures, nodesOnline: online() });
      return;
    }
    if (path === '/api/mempool') {
      send(res, 200, { ok: true, pending: node.mempool.size, tip: node.height, nodesOnline: online() });
      return;
    }
    // (Each answer below reads blocks within its own share of the explorer's budget.)
    const fact = factsFor();
    if (path === '/api/explorer/recent') {
      const top = node.height;
      const got = factsDown(node, top, Math.max(0, top - EXPLORER_RECENT + 1), fact);
      send(res, 200, got.partial ? { ok: true, blocks: got.blocks, partial: true } : { ok: true, blocks: got.blocks });
      return;
    }
    if (path === '/api/explorer/search') {
      const q = queryOf(String(req.url || ''));
      const got = q === null || q.size === 0 ? null : searchBlocks(node, q, fact);
      if (got === null) send(res, 400, { ok: false, reason: 'bad_query' });
      else send(res, 200, got.partial ? { ok: true, blocks: got.blocks, partial: true } : { ok: true, blocks: got.blocks });
      return;
    }
    if (path === '/api/explorer/block') {
      const q = queryOf(String(req.url || ''));
      const names = q === null ? '' : [...q.keys()].sort().join();
      const id = names === 'id' || names === 'height,id' ? q.get('id') : undefined;
      const height = names === 'height,id' ? heightOf(q.get('height')) : undefined;
      if (typeof id !== 'string' || !ID_TEXT.test(id) || height === null) {
        send(res, 400, { ok: false, reason: 'bad_query' });
        return;
      }
      // With its height, at any height of the chain; by its id alone, among the recent ones.
      const found = height === undefined ? factOfId(node, id, (x) => fact(node, x)) : height <= node.height ? fact(node, height) : null;
      if (found === null || found.id !== id) send(res, 404, { ok: false, reason: 'unknown_block' });
      else send(res, 200, { ok: true, block: found });
      return;
    }
    if (supply !== null && path === '/api/explorer/circulation') {
      // The pool works the answer out itself, on a budget of its own, whenever the chain or
      // the replay moved (shear_supply.js): a viewer reads that answer, which costs nothing. Only
      // where none is worked out yet for the chain as it is now (a tip that came this moment,
      // or a chain that cannot be read, when no answer is kept) are the reads taken from the
      // explorer's budget, never from the pool's own: each read within this request's share,
      // as a block answer's are. An answer that needs more reads than the share holds is not
      // given in part: it is explorer_busy, and the pool's own answer follows within moments.
      send(res, 200, supply.read(shareFor()));
      return;
    }
    if (path.startsWith(MINER)) {
      // Every name alike: the name asked is said back, and nothing is looked up.
      const tag = tagOf(path);
      if (tag === null) send(res, 404, { ok: false, reason: 'unknown_miner' });
      else send(res, 200, { ok: true, tag });
      return;
    }
    send(res, 404, { ok: false, reason: 'not_found' });
  };
  server.requestTimeout = REQUEST_MS;
  server.headersTimeout = REQUEST_MS;
  server.keepAliveTimeout = REQUEST_MS;
  server.maxHeadersCount = 64;
  // A request that is no HTTP gets no answer worth a line.
  server.on('clientError', (_err, socket) => socket.destroy());
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => {
      server.off('error', reject);
      // A listener error costs the one connection, not the pool.
      server.on('error', () => {});
      resolve({
        host,
        port: server.address().port,
        close() {
          server.closeAllConnections?.();
          return new Promise((done) => server.close(() => done()));
        },
      });
    });
  });
}
