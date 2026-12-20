// The pool's stats service: a small HTTP server. It answers two questions from the pool's
// own counts (shear_stats.js), and for those it takes nothing in:
//   GET /api/stats          the pool as a whole; no worker name is in it (nor in its list of
//                           the blocks the pool found, `recentBlocks`)
//   GET /api/miner/<tag>    what the pool has seen of one worker name
// Everything else is refused: any other path (404) and any other method (405).
//
// Three more answers are counts and sums of the pool's node as it is now (Owner GO C-1185),
// with no worker name, address, transaction or peer in them:
//   GET /api/mempool               { ok, pending, tip, nodesOnline }: the transactions the
//                                  node holds that are in no block yet, the height of its
//                                  tip, and its node peers that are at that tip
//   GET /api/explorer/circulation  the public supply figures (shear_supply.js)
// and `nodesOnline` is in /api/stats too. It counts links of the node's peer layer, never
// the miner connections; a pool that is given no count says null, not a number.
//
// A pool with pickup boxes (shear_box.js, Owner ruling C-1174) also keeps and gives out the
// sealed receipts a miner leaves for its wallet. This is the one place a request's body is
// read: at most 16 KiB of JSON, never logged, holding bytes the pool cannot open.
//   POST /api/miner/<tag>/receipts            { token, receipt, session? } -> { ok, seq }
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
// asks about a name to that name. A name is matched exactly as it is written, and a name
// the pool has not seen, or text that is no worker name, gets the same answer.
import http from 'node:http';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { BLOCK_INTERVAL_MS, MIN_BITS, MAX_BITS } from '../../crypto/qr/difficulty.js';
import { shareFloorTier } from '../../crypto/qr/share_dag.js';
import { PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES } from '../../crypto/qr/share_pickup.js';

const LOOPBACK = new Set(['127.0.0.1', '::1']);
const MINER = '/api/miner/';
const CHECK = '/api/mineview/challenge';
const RECEIPTS = '/receipts';
// The most a receipt upload may be: a session header in base64 is 6.5 KiB.
export const RECEIPT_BODY_MAX = 16 * 1024;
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

// The blocks the pool found, as a pool page lists them (Owner GO C-1190): each row of the
// pool's own list (shear_stats.js) with whether it is confirmed. A block is confirmed once
// it and eight blocks after it stand in the chain (Technical Paper section 2: nine
// confirmations, the block itself the first), and pending before; one the node cannot read
// is not called confirmed. A block the chain no longer holds at its height (another branch
// won) is no block of the chain and is left out. A row holds the block's id and height,
// two times and that status: nothing of who found it.
export const CONFIRMED_BLOCKS = 9;
export function recentBlocksOf(node, rows) {
  const out = [];
  for (const row of rows) {
    if (row.height > node.height) continue;
    let held = null;
    try {
      held = node.store.head(row.height).id.toString('hex') === row.id;
    } catch {
      held = null;
    }
    if (held === false) continue;
    out.push({ id: row.id, height: row.height, foundAt: row.foundAt, foundInMs: row.foundInMs, status: held === true && node.height - row.height + 1 >= CONFIRMED_BLOCKS ? 'confirmed' : 'pending' });
  }
  return out;
}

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
  const server = http.createServer((req, res) => {
    const asked = String(req.url || '').split('?')[0];
    if (box !== null && asked.startsWith(MINER) && asked.endsWith(RECEIPTS)) {
      receipts(req, res, asked);
      return;
    }
    // Nothing any other request carries is read but its method and its path.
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
      send(res, 200, { ...all, recentBlocks: recentBlocksOf(node, all.recentBlocks), book, height: node.height, ...chainFigures(node), nodesOnline: online() });
      return;
    }
    if (path === '/api/mempool') {
      send(res, 200, { ok: true, pending: node.mempool.size, tip: node.height, nodesOnline: online() });
      return;
    }
    if (supply !== null && path === '/api/explorer/circulation') {
      send(res, 200, supply.read());
      return;
    }
    if (path.startsWith(MINER)) {
      const tag = tagOf(path);
      const row = tag === null ? null : stats.miner(tag);
      if (row === null) send(res, 404, { ok: false, reason: 'unknown_miner' });
      else send(res, 200, row);
      return;
    }
    send(res, 404, { ok: false, reason: 'not_found' });
  });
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
