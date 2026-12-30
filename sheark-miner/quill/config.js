// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: the settings it is started with.
import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { homedir } from 'node:os';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { THREADS_MAX } from './machine.js';
import { QR_REGTEST_BOOK, pinnedGenesis } from '../../crypto/qr/params.js';
import { NETWORKS, DEFAULT_NETWORK, parseHostPort, parseClaimKey, defaultDatadir, SentinelConfigError } from '../../sentinel/src/config.js';

export class MinerConfigError extends Error {}
const bad = (text) => { throw new MinerConfigError(text); };
export const DEFAULT_WORKER = 'sheark';
export const SHARES_FILE = 'sheark-shares.jsonl';

const FLAGS = Object.freeze({ '--network': 'value', '--node': 'value', '--pool': 'value', '--tls': 'flag', '--pickup-key': 'value', '--pickup-key-file': 'value', '--pool-api': 'value', '--max-fee': 'value', '--claim-key': 'value', '--worker': 'value', '--shares': 'value', '--datadir': 'value', '--threads': 'value', '--plain': 'flag', '--help': 'flag', '--version': 'flag' });
const ALIASES = Object.freeze({ '-t': '--threads' });

export const USAGE = `ShearK-Miner: mining Shear's Quantum-Immune Ledger Locks on your own node, or on a pool.

  shear-k --claim-key <shc1...> [options]
  shear-k --claim-key <shc1...> --pool <host:port> --worker <name>

  --claim-key <shc1...>                 your wallet's mining tag (shc1, 87 characters): what you
                                        mine is claimed by that wallet, and by nobody else
  --network <testnet|mainnet|regtest>   the network (default: mainnet)
  --node <host:port>                    the node's miner port (default: this machine's node)
  --pool <host:port>                    mine on a pool's miner port instead of a node. The pool
                                        is given your worker name and nothing else of you
  --tls                                 with --pool: connect with TLS, the pool's certificate
                                        checked. Port 443 is always TLS
  --pickup-key <shp1...>                with --pool: your wallet's pickup key. Each share's
                                        secret is then also left at the pool, sealed so that
                                        only your wallet opens it, and your wallet fetches it
  --pickup-key-file <file>              the same key, read from a file
  --pool-api <https://host>             where the sealed secrets are left, if not the pool's host
  --max-fee <percent>                   with --pool: the most the pool may take of each share
                                        you find: 0, 0.5, 1, 1.5 or 2 (default: 2, the most
                                        any pool may take). The miner says what the pool
                                        takes; a pool that asks more is not mined on
  --worker <name>                       a name for this machine (default: sheark); never an address
  --shares <file>                       where each share's secret is kept (default: in your data
                                        folder). Your wallet reads it to claim; keep it safe
  --datadir <folder>                    your data folder, if not the usual one
  -t, --threads <n>                     hash threads, a whole number from 1 to
                                        ${THREADS_MAX}. Not given: one miner uses your
                                        whole rig. The fast way holds one 260 MiB
                                        dataset and one 128 MiB cache, plus 2 MiB
                                        a thread. The light way holds about 130 MiB
                                        a thread.
                                        SHEAR_THREADS=<n> sets the same count;
                                        the option wins
  --plain                               plain lines once a minute, instead of the live window
  --version, --help
`;

// The book of a network: what the link to a node checks in its handshake. The developer chain's,
// or a public network's pinned genesis (crypto/qr/params.js); null while it has none.
export function minerBook(network) {
  if (network === 'regtest') return QR_REGTEST_BOOK;
  return pinnedGenesis(network)?.book ?? null;
}

const LOOPBACK = new Set(['127.0.0.1', '[::1]', 'localhost']);
// --max-fee, as it is typed, and the rate it allows in basis points: the chain's own rates.
const MAX_FEES = new Map([['0', 0], ['0.5', 50], ['1', 100], ['1.5', 150], ['2', 200]]);
// A hash-thread count: a whole number from 1 to THREADS_MAX, written with no leading zero.
function threadCount(text, where) {
  if (typeof text !== 'string' || !/^[1-9][0-9]*$/.test(text) || Number(text) > THREADS_MAX) {
    bad(`${where}: give a whole number from 1 to ${THREADS_MAX}`);
  }
  return Number(text);
}
// A pool on this machine, as --pool names it.
const POOL_HERE = new Set(['127.0.0.1', '::1', '[::1]', 'localhost']);
// Where receipts are left: an https origin, or plain http on this machine alone. Returns
// the origin, or null for any other text.
export function pickupApi(text) {
  let url;
  try {
    url = new URL(text);
  } catch {
    return null;
  }
  if (url.username !== '' || url.password !== '' || url.search !== '' || url.hash !== '' || (url.pathname !== '/' && url.pathname !== '')) return null;
  if (url.protocol === 'https:') return url.origin;
  return url.protocol === 'http:' && LOOPBACK.has(url.hostname) ? url.origin : null;
}

// argv: the command line after the program. Returns the settings, or throws MinerConfigError.
export function minerConfig(argv, { platform = process.platform, env = process.env, home = homedir(), readFile = (p) => readFileSync(p, 'utf8') } = {}) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const [given, inline] = argv[i].split(/=(.*)/s, 2);
    const name = Object.hasOwn(ALIASES, given) ? ALIASES[given] : given;
    if (!Object.hasOwn(FLAGS, name)) bad(`unknown option "${argv[i]}"`);
    if (Object.hasOwn(args, name)) bad(`${name} is given twice`);
    if (FLAGS[name] === 'flag') {
      if (inline !== undefined) bad(`${name} takes no value`);
      args[name] = true;
      continue;
    }
    // The value: after '=', or the next word.
    const v = inline ?? argv[++i];
    if (v === undefined || (inline === undefined && v.startsWith('--'))) bad(`${name} needs a value`);
    args[name] = v;
  }
  if (args['--help'] || args['--version']) return { help: args['--help'] === true, version: args['--version'] === true };
  // The option wins over SHEAR_THREADS. Neither one leaves the count unset: the miner then uses the whole machine.
  let threads = null;
  if (args['--threads'] !== undefined) threads = threadCount(args['--threads'], 'threads');
  else if (typeof env.SHEAR_THREADS === 'string' && env.SHEAR_THREADS !== '') threads = threadCount(env.SHEAR_THREADS, 'SHEAR_THREADS');
  const network = args['--network'] ?? DEFAULT_NETWORK;
  if (!Object.hasOwn(NETWORKS, network)) bad(`network: "${network}" is not one of ${Object.keys(NETWORKS).join(', ')}`);
  const net = NETWORKS[network];
  let node;
  let claimKey;
  try {
    node = args['--node'] === undefined ? { host: '127.0.0.1', port: net.minerPort } : parseHostPort(args['--node'], 'node');
    if (args['--claim-key'] === undefined) bad('--claim-key is needed: the mining tag of the wallet that will claim what you mine');
    claimKey = parseClaimKey(args['--claim-key']);
  } catch (e) {
    if (e instanceof SentinelConfigError) bad(e.message);
    throw e;
  }
  if (node.port === 0) bad('node: no port');
  let pool = null;
  if (args['--pool'] !== undefined) {
    if (args['--node'] !== undefined) bad('--pool and --node: give one, a pool or a node');
    try {
      pool = parseHostPort(args['--pool'], 'pool');
    } catch (e) {
      if (e instanceof SentinelConfigError) bad(e.message);
      throw e;
    }
    if (pool.port === 0) bad('pool: no port');
    pool = { host: pool.host, port: pool.port, tls: args['--tls'] === true || pool.port === 443 };
  } else if (args['--tls'] === true) {
    bad('--tls is for mining on a pool: give --pool too');
  }
  // The pickup key is public: it seals, and opens nothing. It is checked whole when the
  // miner starts (main.js); here only that it is one text of the pickup form.
  let pickupKey = null;
  if (args['--pickup-key'] !== undefined && args['--pickup-key-file'] !== undefined) bad('--pickup-key and --pickup-key-file: give one');
  if (args['--pickup-key'] !== undefined) pickupKey = args['--pickup-key'].trim();
  if (args['--pickup-key-file'] !== undefined) {
    try {
      pickupKey = String(readFile(args['--pickup-key-file'])).trim();
    } catch {
      bad('--pickup-key-file: the file cannot be read');
    }
  }
  if (pickupKey !== null && pool === null) bad('--pickup-key is for mining on a pool: give --pool too');
  // The pool's answer to a share carries the one-time right to leave its receipt. On a plain
  // connection anyone on the path could read it and use it first.
  if (pickupKey !== null && !pool.tls && !POOL_HERE.has(pool.host)) bad('--pickup-key needs a TLS connection to the pool: use the pool\'s port 443, or --tls');
  if (pickupKey !== null && !/^(shp1[0-9a-z]+|SHP1[0-9A-Z]+)$/.test(pickupKey)) bad('pickup key: give the shp1 key your wallet shows for pickup, whole');
  if (args['--pool-api'] !== undefined && pickupKey === null) bad('--pool-api is for --pickup-key');
  let api = null;
  if (pickupKey !== null) {
    api = pickupApi(args['--pool-api'] ?? `https://${pool.host}`);
    if (api === null) bad('pool api: give the pool\'s web address, as https://host');
  }
  // A pool's fee is taken out of a share only where the share says so: the miner says so
  // for no more than its owner allowed. Unless told, that is the most the chain lets any
  // pool take (Owner ruling C-1197), so the miner works on every pool as it is; the fee
  // is told as mining starts, and --max-fee 0 or 1 sets a lower limit.
  let maxFeeBps = 200;
  if (args['--max-fee'] !== undefined) {
    if (pool === null) bad('--max-fee is for mining on a pool: give --pool too');
    if (!MAX_FEES.has(args['--max-fee'])) bad('max fee: give 0, 0.5, 1, 1.5 or 2, the percent of each share a pool may take');
    maxFeeBps = MAX_FEES.get(args['--max-fee']);
  }
  const worker = args['--worker'] ?? DEFAULT_WORKER;
  const login = parseMinerLogin({ worker });
  if (!login.ok) bad(`worker: "${worker}" is not a worker name (${login.reason}): letters, digits, - and _, at most 32, never an address or a key`);
  const datadir = resolve(args['--datadir'] ?? defaultDatadir(platform, env, home));
  const shares = resolve(args['--shares'] ?? join(datadir, net.book, SHARES_FILE));
  return Object.freeze({ network, book: net.book, node: Object.freeze(node), pool: pool === null ? null : Object.freeze(pool), pickupKey, pickupApi: api, maxFeeBps, claimKey, worker, shares, threads, plain: args['--plain'] === true, help: false, version: false });
}
