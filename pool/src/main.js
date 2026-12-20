// Shear pool process. Refuses any book that is not a lock book, and exits 2 on that refusal.
// With no SHEAR_NETWORK it is the mainnet pool (shear-mainnet-q1), which opens mainnet's pinned
// genesis and exits 2 until its Sentinel node is given. shear-testnet-q1 also exits 2 until its genesis time, its pay-code file and its Sentinel
// node (SHEAR_SENTINEL=host:port, that node's peer port) are given.
// shear-regtest-q1 runs the developer node on its own; with SHEAR_SENTINEL and
// SHEAR_REGTEST_GENESIS=<YYYY-MM-DDTHH:MM:SSZ> (the genesis time that Sentinel node was started
// with, its --regtest-genesis) it runs a node of that node's developer chain behind it.
// SHEAR_STATS=127.0.0.1:<port> starts the read-only stats service (shear_http.js).
// SHEAR_SEEDS=host:port,host:port names other public nodes the pool's node dials as peers.
// SHEAR_POOL_HOST=<host> is the host the public reaches this pool at; the stats service then
// states it to a wallet that checks the pool.
// SHEAR_FEE_BPS=<50|100|150|200> with SHEAR_FEE_TAG=<the owner's claim-key tag, 96 hex> and
// SHEAR_FEE_DIR=<folder> makes this a pool with a fee: every job names it, a miner opts in
// share by share (shear-k --max-fee), and the secret of each fee is one line of
// pool-fee-shares.ndjson in that folder, which the owner's wallet reads to claim it. Keep
// that folder as a wallet is kept: without a line, that share's fee is nobody's.
import { readFileSync, writeSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { startShearPool, POOL_SEEDS_MAX } from './shear_boot.js';
import { poolHostOf } from './shear_http.js';
import { QR_NETWORKS } from '../../crypto/qr/params.js';

// The book of a pool that is started with no network named: mainnet (Owner ruling D4).
export const DEFAULT_BOOK = QR_NETWORKS.mainnet.name;

function feeRequest() {
  const raw = process.env.SHEAR_FEE_BPS;
  if (raw === undefined || raw === '') return null;
  // One of the rates, as plain digits: `1e2` or ` 100` is a slip, not a setting. 0 is no fee.
  if (!/^(0|50|100|150|200)$/.test(raw)) {
    const err = new Error('fee_unopened');
    err.code = 'fee_unopened';
    throw err;
  }
  if (raw === '0') return null;
  const feeBps = Number(raw);
  const dir = process.env.SHEAR_FEE_DIR || '';
  const tagHex = process.env.SHEAR_FEE_TAG || '';
  const hexOk = /^[0-9a-fA-F]+$/.test(tagHex) && tagHex.length % 2 === 0 && tagHex.length > 0;
  if (!Number.isInteger(feeBps) || feeBps === 0 || !dir || !hexOk) {
    const err = new Error('fee_unopened');
    err.code = 'fee_unopened';
    throw err;
  }
  return { dir, tag: Buffer.from(tagHex, 'hex'), feeBps };
}

function unready() {
  const err = new Error('book_unready');
  err.code = 'book_unready';
  throw err;
}

// One pay-code line. The text is handed to the boot and is never printed.
function oneLine(text) {
  if (typeof text !== 'string') return null;
  let body = text;
  if (body.endsWith('\r\n')) body = body.slice(0, -2);
  else if (body.endsWith('\n')) body = body.slice(0, -1);
  if (body === '' || body.includes('\n') || body.includes('\r')) return null;
  return body;
}

function genesisRequest() {
  const date = process.env.SHEAR_GENESIS || '';
  const file = process.env.SHEAR_GENESIS_PAY_FILE || '';
  if (date === '' && file === '') return { genesis: null, genesisPay: null };
  if (date === '' || file === '') unready();
  let text;
  try {
    text = readFileSync(file, 'utf8');
  } catch {
    unready();
  }
  const pay = oneLine(text);
  if (pay === null) unready();
  return { genesis: date, genesisPay: pay };
}

// The pool's Sentinel node, as SHEAR_SENTINEL=host:port (that node's peer port). An IPv6
// address is written in brackets, [::1]:30303, and is taken without them: the brackets only
// mark where the port begins, and a connection is made to the address itself. Without them
// the port cannot be told from the address, and the text is refused. null where none is named.
export function sentinelAddress(raw) {
  return hostPort(raw, 'sentinel_refused');
}
// Where the read-only stats service listens, as SHEAR_STATS=127.0.0.1:8088. This machine
// only: a web server in front of it is what the public reaches (pool/deploy). Any other
// address is refused. null where none is named: the pool then has no such service.
export function statsAddress(raw) {
  const at = hostPort(raw, 'stats_refused');
  if (at !== null && at.host !== '127.0.0.1' && at.host !== '::1') {
    const err = new Error('stats_refused');
    err.code = 'stats_refused';
    throw err;
  }
  return at;
}
// The host the public reaches this pool at, as SHEAR_POOL_HOST=pool.example.org: a lower-case
// host name, with `:port` only where it is not the usual one. Any other text is refused.
// null where none is named: the pool then does not say which host it is.
export function poolHostName(raw) {
  if (raw === '') return null;
  const host = poolHostOf(raw);
  if (host === null) {
    const err = new Error('pool_host_refused');
    err.code = 'pool_host_refused';
    throw err;
  }
  return host;
}
function hostPort(raw, refused) {
  if (raw === '') return null;
  const at = raw.lastIndexOf(':');
  let host = at > 0 ? raw.slice(0, at) : '';
  if (host.startsWith('[') && host.endsWith(']')) host = host.slice(1, -1);
  else if (/[:[\]]/.test(host)) host = '';
  const port = at > 0 && /^[0-9]{1,5}$/.test(raw.slice(at + 1)) ? Number(raw.slice(at + 1)) : 0;
  if (host === '' || port < 1 || port > 65535) {
    const err = new Error(refused);
    err.code = refused;
    throw err;
  }
  return { host, port };
}
// The seed nodes, as SHEAR_SEEDS=host:port,host:port (each as SHEAR_SENTINEL is written): the
// peer ports of other public nodes. [] where none is named; any other text is refused.
// Spaces around an entry are dropped. A seed named twice, or one that is the Sentinel node
// (`sentinel`), is one peer: the repeat is left out.
export function seedAddresses(raw, sentinel = null) {
  if (raw === '') return [];
  const parts = raw.split(',').map((p) => p.trim());
  if (parts.length > POOL_SEEDS_MAX || parts.some((p) => p === '' || /\s/.test(p))) {
    const err = new Error('seeds_refused');
    err.code = 'seeds_refused';
    throw err;
  }
  const seen = new Set(sentinel === null ? [] : [`${sentinel.host}:${sentinel.port}`]);
  const out = [];
  for (const at of parts.map((p) => hostPort(p, 'seeds_refused'))) {
    const key = `${at.host}:${at.port}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(at);
  }
  return out;
}
function sentinelRequest() {
  return sentinelAddress(process.env.SHEAR_SENTINEL || '');
}

export async function startPoolProcess() {
  const book = process.env.SHEAR_NETWORK || DEFAULT_BOOK;
  const port = Number(process.env.SHEAR_STRATUM || 0);
  const requested = feeRequest();
  const genesis = genesisRequest();
  const sentinel = sentinelRequest();
  const seeds = seedAddresses(process.env.SHEAR_SEEDS || '', sentinel);
  const stats = statsAddress(process.env.SHEAR_STATS || '');
  const publicHost = poolHostName(process.env.SHEAR_POOL_HOST || '');
  return startShearPool({
    sentinel,
    seeds,
    stats,
    publicHost,
    book,
    port,
    dir: requested ? requested.dir : null,
    fee: requested ? { tag: requested.tag, feeBps: requested.feeBps } : null,
    genesis: genesis.genesis,
    genesisPay: genesis.genesisPay,
    regtestGenesis: process.env.SHEAR_REGTEST_GENESIS || null,
    verifyDir: process.env.SHEAR_VERIFY_DIR || null,
  });
}

const isMain = process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1]);
if (isMain) {
  startPoolProcess().then((live) => {
    writeSync(1, JSON.stringify({ event: 'listening', book: live.book, port: live.port, ...(live.statsPort === null ? {} : { stats: live.statsPort }) }) + '\n');
  }).catch((err) => {
    writeSync(2, `${err.code || 'boot_error'}\n`);
    process.exit(err.code === 'book_refused' || err.code === 'book_unready' ? 2 : 1);
  });
}
