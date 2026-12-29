// Shear pool process. SHEAR_NETWORK names the book: shear-mainnet-q1 (the default), which
// starts on its pinned genesis, or the developer book, shear-regtest-q1, which makes its own.
// No book takes SHEAR_GENESIS or SHEAR_GENESIS_PAY_FILE (a genesis date, a pay-code file).
// Those two, and a book that is refused, are refused before any other setting is read.
// Every setting the pool's owner must fix (SETTING_REFUSALS) exits 2 and prints its reason,
// so the service is not started again for ever; anything else exits 1 (exitCodeOf).
// SHEAR_SENTINEL=host:port names the pool's Sentinel node (that node's peer port); unset, a
// mainnet pool's is 127.0.0.1:30303, a node on the same machine. The developer book needs none.
// SHEAR_REGTEST_GENESIS=<YYYY-MM-DDTHH:MM:SSZ> (the genesis time a developer chain's Sentinel node
// was started with, its --regtest-genesis) with SHEAR_SENTINEL: the developer book's pool then
// stands in front of that node, on its chain, and is not the developer node (shear_boot.js
// openRegtest). It is for the developer book alone: any other book with it does not start.
// SHEAR_STRATUM=<port> is the stratum port on loopback, in plain digits; unset or 0, the
// system chooses one. SHEAR_STRATUM_PROXY=v1 or v2: the port is behind the TLS front, which tells
// it each miner's address first, in the PROXY v1 line stock nginx sends (v1,
// pool/deploy/nginx-stratum-tls.conf) or in a PROXY v2 header (v2), for the turns and the room by
// address. The address is held in memory only, never logged or saved.
// SHEAR_STATS=127.0.0.1:<port> starts the read-only stats service (shear_http.js).
// SHEAR_SEEDS=host:port,host:port names other public nodes the pool's node dials as peers.
// SHEAR_POOL_HOST=<host> is the host the public reaches this pool at; the stats service then
// states it to a wallet that checks the pool.
// SHEAR_FEE_BPS=<50|100|150|200> with SHEAR_FEE_TAG=<the owner's claim-key tag, 96 hex> and
// SHEAR_FEE_DIR=<folder> makes this a pool with a fee: the pool's one rate, which every job
// names. ShearK-Miner takes a pool's rate up to 2 percent unless its owner sets it less, and
// gives no work to a pool that names more. The secret of each fee is one line of
// pool-fee-shares.ndjson in that folder, which the owner's wallet reads to claim it. Keep
// that folder as a wallet is kept: without a line, that share's fee is nobody's.
// SHEAR_STATS_DIR=<folder> keeps the pool's own totals (pool-miner-stats.json; no worker name
// is saved) from one run to the next; without it a pool with a fee keeps them in its fee
// folder, and a pool with neither keeps them in memory only. The folder is the pool's owner's alone.
// What the pool's owner should read is written to standard output, one JSON line each:
// {"event":"listening","book","port"[,"stats"]} once it serves miners;
// {"event":"block_refused","reason"} for a block the pool put together that its node did not
// take, with the node's own reason (no block id and no height: either picks out the share that
// goes on into the open); {"event":"stats_unsaved"} when the counts could not be written;
// {"event":"fee_unsaved"} when a fee secret could not be kept (the pool then opens no fee, and
// a miner that logs in is told `fee_unsaved`, until one can be kept again);
// {"event":"hash_fault"} when the pool could not hash a share twice (once, until its own hash
// works again: till then a login is told `hash_fault`); {"event":"supply_unstarted"} when the
// supply replay's thread could not start; at a stop {"event":"held_at_stop",...} and
// {"event":"shares_kept","count"} or {"event":"shares_unkept","count"} for the shares the pool
// still held; at a start {"event":"kept_shares_taken","kept","taken"} or
// {"event":"kept_shares_unread","reason"} for those kept at the last stop; and
// {"event":"stats_names_unwritten"} when a counts file with names could not be written anew, or
// {"event":"stats_file","state"} when the counts file found was not used;
// {"event":"kept_shares_aside","state"} for a kept file set aside at a start before;
// {"event":"block_set_aside","count"} for a worker's block taken as a share during a check;
// {"event":"seeds_ahead","blocks"} when a seed is more than 3 blocks above the linked
// Sentinel node, again each hour while a linked seed is still that far above, and once more,
// with 0, when that node has named a higher block and no linked seed is more than 3 above it.
// (pool/README.md says each in full.)
// SIGTERM or SIGINT closes the pool and exits 0, or 1 where a part of it failed to close or its
// shares could not be written to their folder; telling its node of the shares it holds may
// take up to a minute of that (shear_boot.js STOP_HELD_MS).
import { realpathSync, writeSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { startShearPool, POOL_SEEDS_MAX } from './shear_boot.js';
import { poolBookVerdict } from './shear_book.js';
import { poolHostOf } from './shear_http.js';
import { QR_NETWORKS } from '../../crypto/qr/params.js';

// The refusals of a setting the pool's owner must fix: the process exits 2 on each.
export const SETTING_REFUSALS = Object.freeze([
  'book_refused', 'book_unready', 'genesis_pinned', 'fee_unopened', 'fee_refused', 'fee_folder',
  'stats_folder', 'sentinel_refused', 'seeds_refused', 'stats_refused', 'pool_host_refused',
  'stratum_refused', 'stratum_proxy_refused', 'verifier_missing', 'verify_dir_refused', 'natives_missing',
]);

export function exitCodeOf(code) {
  return SETTING_REFUSALS.includes(code) ? 2 : 1;
}

function refused(code) {
  const err = new Error(code);
  err.code = code;
  return err;
}

// SHEAR_STRATUM: a port in plain digits (no sign, no leading zero, no space), or none (0).
export function stratumPort(raw) {
  if (raw === undefined || raw === '' || raw === '0') return 0;
  if (!/^[1-9][0-9]{0,4}$/.test(raw) || Number(raw) > 65535) throw refused('stratum_refused');
  return Number(raw);
}

// SHEAR_STRATUM_PROXY: v1 or v2, or unset.
export function stratumProxy(raw) {
  if (raw === undefined || raw === '') return false;
  if (raw === 'v1' || raw === 'v2') return raw;
  throw refused('stratum_proxy_refused');
}

// The peer port of a mainnet pool's Sentinel node where SHEAR_SENTINEL names none: a node on
// this machine at the mainnet peer port.
export const MAINNET_SENTINEL = Object.freeze({ host: '127.0.0.1', port: 30303 });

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

// No book takes SHEAR_GENESIS or a pay-code file: mainnet's genesis is pinned, and the
// developer book makes its own or is given a developer chain's time by SHEAR_REGTEST_GENESIS.
// Either one given is refused, and a pay-code file is not read.
function genesisRequest() {
  const date = process.env.SHEAR_GENESIS || '';
  const file = process.env.SHEAR_GENESIS_PAY_FILE || '';
  if (date === '' && file === '') return;
  const err = new Error('genesis_pinned');
  err.code = 'genesis_pinned';
  throw err;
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
  // (A host with a space in it is no host: it could only be dialled in vain.)
  if (host === '' || /\s/.test(host) || port < 1 || port > 65535) {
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
// The book and the Sentinel node the process starts with, from its settings (env): the book
// SHEAR_NETWORK names, or shear-mainnet-q1; the node SHEAR_SENTINEL names, or, on mainnet,
// MAINNET_SENTINEL. Any other book has no node it is not given.
export function poolSettings(env = process.env) {
  const book = env.SHEAR_NETWORK || QR_NETWORKS.mainnet.name;
  const named = sentinelAddress(env.SHEAR_SENTINEL || '');
  const sentinel = named !== null ? named : (book === QR_NETWORKS.mainnet.name ? { ...MAINNET_SENTINEL } : null);
  return { book, sentinel };
}

export async function startPoolProcess() {
  genesisRequest();
  if (!poolBookVerdict(process.env.SHEAR_NETWORK || QR_NETWORKS.mainnet.name).ok) throw refused('book_refused');
  const { book, sentinel } = poolSettings(process.env);
  const port = stratumPort(process.env.SHEAR_STRATUM);
  const proxy = stratumProxy(process.env.SHEAR_STRATUM_PROXY);
  const requested = feeRequest();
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
    proxy,
    dir: requested ? requested.dir : null,
    fee: requested ? { tag: requested.tag, feeBps: requested.feeBps } : null,
    regtestGenesis: process.env.SHEAR_REGTEST_GENESIS || null,
    verifyDir: process.env.SHEAR_VERIFY_DIR || null,
    statsDir: process.env.SHEAR_STATS_DIR || (requested ? requested.dir : null),
    log: (line) => writeSync(1, `${JSON.stringify(line)}\n`),
  });
}

// Run as the program (not imported): this file is the one named, by its real path, so a pool
// started through a linked install folder runs too.
const realOf = (file) => {
  try {
    return realpathSync(file);
  } catch {
    return path.resolve(file);
  }
};
const isMain = Boolean(process.argv[1]) && realOf(fileURLToPath(import.meta.url)) === realOf(process.argv[1]);
if (isMain) {
  // A stop (SIGTERM from the service manager, or SIGINT) closes the pool: its counts are
  // written, its links and ports closed, and a work folder it made is taken away; then it
  // exits 0, or 1 where a part of it failed to close or its shares could not be written to their
  // folder. A stop while it starts closes it once it has.
  let live = null;
  let stopping = false;
  const stop = () => {
    if (stopping) return;
    stopping = true;
    if (live !== null) live.close().then(() => process.exit(0), () => process.exit(1));
  };
  // Listened for for as long as the pool runs: a second stop while it closes is the same stop.
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
  startPoolProcess().then((up) => {
    live = up;
    if (stopping) {
      stopping = false;
      stop();
      return;
    }
    writeSync(1, JSON.stringify({ event: 'listening', book: up.book, port: up.port, ...(up.statsPort === null ? {} : { stats: up.statsPort }) }) + '\n');
  }).catch((err) => {
    writeSync(2, `${err.code || 'boot_error'}${err.code === 'natives_missing' && typeof err.detail === 'string' ? `: ${err.detail}` : ''}\n`);
    process.exit(exitCodeOf(err.code));
  });
}
