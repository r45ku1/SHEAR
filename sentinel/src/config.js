// Shear Sentinel: what a node is started with. The command line first, then the config file,
// then the defaults. Of the environment only the place of the default data folder is read
// (LOCALAPPDATA on Windows, XDG_DATA_HOME elsewhere, and the home folder), and nothing here
// opens a folder or a socket: sentinelConfig() gives a plain value or throws a SentinelConfigError that names
// what is wrong. An option this does not know is an error, never passed over.
import { homedir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { readFileSync } from 'node:fs';
import { isIP } from 'node:net';

import { QR_NETWORKS, QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { encodeClaimTag, decodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { decodePayCode } from '../../crypto/qr/pay_code.js';
import { DISCOVERY_FLAGS, DISCOVERY_FILE_KEYS, DISCOVERY_USAGE, checkDiscoveryFile, discoveryConfig } from './discovery_config.js';

export class SentinelConfigError extends Error {}
const bad = (text) => { throw new SentinelConfigError(text); };

// Where a socket of the node listens, in words for its first line: an operator sees whether
// it is this machine only (as with a proxy) or every address. `address` is the one the open
// socket has, not what was typed: an address can be written in many ways. In words and not as
// an address: where the node listens is not in its log, which may be shared.
export function listensWhere(address) {
  const a = String(address).toLowerCase().replace(/^::ffff:/, '');
  if (a === '0.0.0.0' || a === '::') return 'every address of this machine';
  if (a === '::1' || /^127\./.test(a)) return 'this machine only';
  return 'one address of this machine';
}

// Why a node halted, why its pruning waits or what went wrong on a link, in words for a line
// of the log and the status reply: the fault's code and the system's word for it, without the
// name of the file. The name holds the data folder, and with it the account of who runs the
// node, and this is the line an operator shows when asking for help. (From the first mark the system puts around a name to
// the last: a folder's own name may have that mark in it, and a rename names two files.)
export const faultWords = (reason) => (typeof reason === 'string' ? reason.replace(/'.*'/s, 'a file of the data folder') : reason ?? null);

// The networks a node can be of, by the word on the command line. The book name is the name
// of the chain's folder under the data folder, so two networks never share one.
export const NETWORKS = Object.freeze({
  testnet: Object.freeze({ book: QR_NETWORKS.testnet.name, port: 2690, host: '0.0.0.0', walletPort: 2974, minerPort: 30405 }),
  mainnet: Object.freeze({ book: QR_NETWORKS.mainnet.name, port: 30303, host: '0.0.0.0', walletPort: 44044, minerPort: 30505 }),
  regtest: Object.freeze({ book: QR_REGTEST_NAME, port: 30603, host: '127.0.0.1', walletPort: 30604, minerPort: 30605 }),
});
// The network of a node that is started with no option: mainnet (Owner ruling D4).
export const DEFAULT_NETWORK = 'mainnet';
// The corner label of the public testnet (Owner ruling C-1048), shown on the testnet only.
export const TESTNET_LABEL = "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)";
export const networkLabel = (network) => (network === 'testnet' ? TESTNET_LABEL : null);
// The most threads an operator may give a sync (binius.js BINIUS_AHEAD_THREADS_MAX).
export const MAX_SYNC_THREADS = 64;
// The places a node keeps for nodes that come to it: 24 unless its operator sets more (a seed,
// which every new node comes to first).
export const MIN_PLACES = 24;
export const MAX_PLACES = 120;
// The most peers an operator may name: the peer layer's own limit is 32.
export const MAX_NAMED_PEERS = 32;
// The most addresses an operator may name as the node's own peers: a place is kept for each.
export const MAX_OWN_PEERS = 8;

// The data folder when none is named: the user's own, by platform.
export function defaultDatadir(platform = process.platform, env = process.env, home = homedir()) {
  if (platform === 'win32') return join(env.LOCALAPPDATA || join(home, 'AppData', 'Local'), 'Shear');
  if (platform === 'darwin') return join(home, 'Library', 'Application Support', 'Shear');
  return join(env.XDG_DATA_HOME && isAbsolute(env.XDG_DATA_HOME) ? env.XDG_DATA_HOME : join(home, '.local', 'share'), 'shear');
}

// 'host:port' or '[v6]:port': { host, port }. A name is taken as written; it is looked up when
// it is dialled.
export function parseHostPort(text, what = 'address') {
  if (typeof text !== 'string') bad(`${what}: not text`);
  const m = /^\[([0-9a-fA-F:.]+)\]:(\d{1,5})$/.exec(text) || /^([A-Za-z0-9.-]{1,253}):(\d{1,5})$/.exec(text);
  if (!m) bad(`${what}: "${text}" is not host:port`);
  const port = Number(m[2]);
  if (port > 65535) bad(`${what}: port ${m[2]} is out of range`);
  return { host: m[1], port };
}

const FLAGS = Object.freeze({
  '--network': 'value', '--datadir': 'value', '--config': 'value', '--listen': 'value', '--peer': 'list', '--own-peer': 'list', '--solo': 'flag',
  '--no-seeds': 'flag', '--wallet-listen': 'value', '--no-wallet-service': 'flag', '--miner-listen': 'value', '--no-miner-service': 'flag', '--claim-key': 'value', '--verifier': 'value', '--sync-threads': 'value', '--places': 'value', '--regtest-genesis': 'value', '--genesis': 'value', '--genesis-pay-file': 'value', '--print-config': 'flag', '--help': 'flag', '--version': 'flag',
});
const FILE_KEYS = Object.freeze(['network', 'datadir', 'listen', 'peers', 'ownPeers', 'seeds', 'walletListen', 'walletService', 'minerListen', 'minerService', 'solo', 'claimKey', 'verifier', 'syncThreads', 'places', 'regtestGenesis', 'genesis', 'genesisPayFile']);

// The command line as given: { '--flag': value | true | [values] }.
export function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const [name, inline] = argv[i].split(/=(.*)/s, 2);
    // (The options of discovery_config.js are options like the rest.)
    const kind = Object.hasOwn(FLAGS, name) ? FLAGS[name] : Object.hasOwn(DISCOVERY_FLAGS, name) ? DISCOVERY_FLAGS[name] : bad(`unknown option "${argv[i]}"`);
    if (kind === 'flag') {
      if (inline !== undefined) bad(`${name} takes no value`);
      out[name] = true;
      continue;
    }
    const value = inline !== undefined ? inline : argv[++i];
    if (value === undefined || value === '') bad(`${name} needs a value`);
    if (kind === 'list') (out[name] ??= []).push(value);
    else if (Object.hasOwn(out, name)) bad(`${name} is given twice`);
    else out[name] = value;
  }
  return out;
}

// The config file: one JSON object with the keys of FILE_KEYS and no others.
export function parseConfigFile(text) {
  let v;
  try {
    v = JSON.parse(text);
  } catch {
    bad('config file: not JSON');
  }
  if (v === null || typeof v !== 'object' || Array.isArray(v)) bad('config file: not an object');
  for (const k of Object.keys(v)) if (!FILE_KEYS.includes(k) && !DISCOVERY_FILE_KEYS.includes(k)) bad(`config file: unknown key "${k}"`);
  checkDiscoveryFile(v, bad);
  if (v.peers !== undefined && (!Array.isArray(v.peers) || v.peers.some((p) => typeof p !== 'string'))) bad('config file: peers is not a list of host:port');
  if (v.solo !== undefined && typeof v.solo !== 'boolean') bad('config file: solo is not true or false');
  if (v.ownPeers !== undefined && (!Array.isArray(v.ownPeers) || v.ownPeers.some((p) => typeof p !== 'string'))) bad('config file: ownPeers is not a list of addresses');
  if (v.seeds !== undefined && typeof v.seeds !== 'boolean') bad('config file: seeds is not true or false');
  if (v.walletService !== undefined && typeof v.walletService !== 'boolean') bad('config file: walletService is not true or false');
  if (v.minerService !== undefined && typeof v.minerService !== 'boolean') bad('config file: minerService is not true or false');
  if (v.syncThreads !== undefined && !Number.isSafeInteger(v.syncThreads)) bad('config file: syncThreads is not a whole number');
  if (v.places !== undefined && typeof v.places !== 'number') bad('config file: places is not a whole number');
  for (const k of ['network', 'datadir', 'listen', 'walletListen', 'minerListen', 'claimKey', 'verifier', 'regtestGenesis', 'genesis', 'genesisPayFile']) {
    if (v[k] !== undefined && typeof v[k] !== 'string') bad(`config file: ${k} is not text`);
  }
  return v;
}

// The start-payment code, from the operator's file. One line. The text is kept for the node
// and is never printed: a wrong file is named, and the code itself is not.
function parseGenesisPay(text) {
  if (typeof text !== 'string') bad('genesis pay file: not text');
  let body = text;
  if (body.endsWith('\r\n')) body = body.slice(0, -2);
  else if (body.endsWith('\n')) body = body.slice(0, -1);
  if (body === '') bad('genesis pay file: empty');
  if (body.includes('\n') || body.includes('\r')) bad('genesis pay file: not a single line');
  try {
    decodePayCode(body);
  } catch {
    bad('genesis pay file: not a she1 pay code');
  }
  return body;
}

// A claim key as a miner's node holds it: the key's public tag, 48 bytes, given in the shc1 form
// the wallet shows (crypto/qr/claim_tag_text.js; R172). Its checksum refuses a mistyped tag. It
// is not a secret and it spends nothing: a share commits to it under a fresh secret, and only
// the wallet that holds the claim key's secret can claim the share's credit.
export function parseClaimKey(text) {
  try {
    return decodeClaimTag(text);
  } catch (e) {
    const why = String(e?.message ?? '');
    if (why === 'qr_claim_tag_checksum') bad('claim key: the checksum does not match: a character is mistyped. Copy the shc1 tag your wallet shows for mining again');
    if (why === 'qr_claim_tag_zero') bad('claim key: all zero');
    return bad('claim key: give the shc1 tag your wallet shows for mining (87 characters)');
  }
}

export function sentinelConfig(argv = [], { readFile = (p) => readFileSync(p, 'utf8'), platform = process.platform, env = process.env, home = homedir() } = {}) {
  const args = parseArgs(argv);
  let file = {};
  if (args['--config'] !== undefined) {
    let text;
    try {
      text = readFile(args['--config']);
    } catch {
      bad(`config file: cannot read "${args['--config']}"`);
    }
    file = parseConfigFile(text);
  }
  const network = args['--network'] ?? file.network ?? DEFAULT_NETWORK;
  if (!Object.hasOwn(NETWORKS, network)) bad(`network: "${network}" is not one of ${Object.keys(NETWORKS).join(', ')}`);
  const net = NETWORKS[network];
  const datadir = resolve(args['--datadir'] ?? file.datadir ?? defaultDatadir(platform, env, home));
  const listenText = args['--listen'] ?? file.listen;
  // A node behind a proxy (discovery_config.js) listens on this machine only unless it is told
  // where: a peer that came to it from the open network would be told its payments from the
  // address the proxy is there to keep to itself. (An onion service reaches it there.)
  const behindProxy = (args['--proxy'] ?? file.proxy) !== undefined;
  const listen = listenText === undefined ? { host: behindProxy ? '127.0.0.1' : net.host, port: net.port } : parseHostPort(listenText, 'listen');
  // The wallet service (src/wallet_service.js): on this machine only unless moved.
  const walletText = args['--wallet-listen'] ?? file.walletListen;
  const walletOff = args['--no-wallet-service'] === true || (args['--wallet-listen'] === undefined && file.walletService === false);
  if (args['--no-wallet-service'] === true && args['--wallet-listen'] !== undefined) bad('--wallet-listen is given with --no-wallet-service');
  const wallet = walletOff ? null : walletText === undefined ? { host: '127.0.0.1', port: net.walletPort } : parseHostPort(walletText, 'wallet-listen');
  // The miner service (src/miner_service.js): where a miner program (ShearK-Miner) mines on this
  // node. On this machine only unless moved.
  const minerText = args['--miner-listen'] ?? file.minerListen;
  const minerOff = args['--no-miner-service'] === true || (args['--miner-listen'] === undefined && file.minerService === false);
  if (args['--no-miner-service'] === true && args['--miner-listen'] !== undefined) bad('--miner-listen is given with --no-miner-service');
  const miner = minerOff ? null : minerText === undefined ? { host: '127.0.0.1', port: net.minerPort } : parseHostPort(minerText, 'miner-listen');
  const peers = [];
  // (--addnode is --peer by another name: both lists are the named peers.)
  for (const text of [...(args['--peer'] ?? []), ...(args['--addnode'] ?? []), ...(args['--peer'] || args['--addnode'] ? [] : file.peers ?? [])]) {
    const p = parseHostPort(text, 'peer');
    if (p.port === 0) bad(`peer: "${text}" has no port`);
    if (!peers.some((q) => q.host === p.host && q.port === p.port)) peers.push(p);
  }
  if (peers.length > MAX_NAMED_PEERS) bad(`peer: more than ${MAX_NAMED_PEERS} named`);
  // The node's own peers: addresses whose connections have a place kept for them, and are
  // read at once (the pool that mines on this node, on this machine: 127.0.0.1). An address,
  // never a name or a port: a peer that comes is known by where it comes from alone.
  const ownPeers = [];
  for (const text of [...(args['--own-peer'] ?? []), ...(args['--own-peer'] ? [] : file.ownPeers ?? [])]) {
    if (isIP(text) === 0 || text === '0.0.0.0' || /^[0:]+$/.test(text)) bad(`own-peer: "${text}" is not an address (give an IP address, with no port)`);
    if (!ownPeers.includes(text)) ownPeers.push(text);
  }
  if (ownPeers.length > MAX_OWN_PEERS) bad(`own-peer: more than ${MAX_OWN_PEERS} named`);
  const solo = args['--solo'] === true || file.solo === true;
  const claimText = args['--claim-key'] ?? file.claimKey;
  if (solo && claimText === undefined) bad('--solo needs --claim-key: the mining tag of the wallet that will claim what this node mines');
  if (!solo && claimText !== undefined) bad('--claim-key is given without --solo');
  const claimKey = claimText === undefined ? null : parseClaimKey(claimText);
  const regtestGenesis = args['--regtest-genesis'] ?? file.regtestGenesis ?? null;
  if (regtestGenesis !== null && network !== 'regtest') bad('--regtest-genesis is for the regtest network only');
  if (regtestGenesis === null && network === 'regtest') bad('regtest needs --regtest-genesis: the start time every node of your developer chain shares (YYYY-MM-DDTHH:MM:SSZ)');
  const genesis = args['--genesis'] ?? file.genesis ?? null;
  const payPath = args['--genesis-pay-file'] ?? file.genesisPayFile ?? null;
  if ((genesis !== null || payPath !== null) && network !== 'testnet') bad('--genesis is for the testnet network only');
  if (genesis !== null && payPath === null) bad('--genesis needs --genesis-pay-file');
  if (payPath !== null && genesis === null) bad('--genesis-pay-file needs --genesis');
  let genesisPay = null;
  if (payPath !== null) {
    let text;
    try {
      text = readFile(payPath);
    } catch {
      bad(`genesis pay file: cannot read "${payPath}"`);
    }
    genesisPay = parseGenesisPay(text);
  }
  const verifierText = args['--verifier'] ?? file.verifier;
  const threadsText = args['--sync-threads'];
  if (threadsText !== undefined && !/^[1-9]\d?$/.test(threadsText)) bad(`--sync-threads: "${threadsText}" is not a number from 1 to ${MAX_SYNC_THREADS}`);
  const syncThreads = threadsText !== undefined ? Number(threadsText) : file.syncThreads ?? null;
  if (syncThreads !== null && (syncThreads < 1 || syncThreads > MAX_SYNC_THREADS)) bad(`sync threads: ${syncThreads} is not a number from 1 to ${MAX_SYNC_THREADS}`);
  const placesText = args['--places'];
  if (placesText !== undefined && !/^[1-9]\d{1,2}$/.test(placesText)) bad(`--places: "${placesText}" is not a number from ${MIN_PLACES} to ${MAX_PLACES}`);
  const places = placesText !== undefined ? Number(placesText) : file.places ?? null;
  if (places !== null && (!Number.isSafeInteger(places) || places < MIN_PLACES || places > MAX_PLACES)) bad(`places: ${places} is not a number from ${MIN_PLACES} to ${MAX_PLACES}`);
  const discovery = discoveryConfig({ args, file, network, peers, listen, parseHostPort, bad });
  return Object.freeze({
    // How the node finds peers beyond the named ones and the shipped seeds (discovery_config.js).
    ...discovery,
    network,
    book: net.book,
    datadir,
    // The folder of this chain, and of nothing else.
    chainDir: join(datadir, net.book),
    listen: Object.freeze(listen),
    // Where wallets reach this node; null: no wallet service.
    wallet: wallet === null ? null : Object.freeze(wallet),
    // Where a miner program reaches this node; null: no miner service.
    miner: miner === null ? null : Object.freeze(miner),
    peers: Object.freeze(peers.map((p) => Object.freeze(p))),
    ownPeers: Object.freeze(ownPeers),
    // Whether the shipped seeds are dialled. A developer chain has none.
    seeds: network !== 'regtest' && args['--no-seeds'] !== true && file.seeds !== false,
    solo,
    claimKey,
    regtestGenesis,
    // The public testnet's start, and the pay code read from the operator's file. null until set.
    // The code is not part of this program.
    genesis,
    genesisPay,
    // The proof verifier program. null: the one that ships beside this program.
    verifier: verifierText === undefined ? null : resolve(verifierText),
    // The most threads the node checks the proofs and makes the hashes of a sync on, beside its
    // own. null: one less than the machine has cores, and at most 8.
    syncThreads,
    // The places for nodes that come to this one. null: 24.
    places,
    printConfig: args['--print-config'] === true,
    help: args['--help'] === true,
    version: args['--version'] === true,
  });
}

// The peer limits of a node that keeps `places` places for nodes that come (null: the default,
// nothing changed). base: the default limits (crypto/qr/peer.js, PEER). The places for the
// node's own dials stay what they are, and what the node may hold for its peers, of answers it
// serves and of what it puts together, grows with the places: a link's part of each is at
// least what it is by default, so a peer of a node with many places is served and read as one
// of any node is.
export function placesLimits(places, base) {
  if (places === null) return {};
  const maxPeers = places + base.outboundReserve;
  const grown = (bytes) => Math.ceil(bytes / base.maxPeers) * maxPeers;
  return { maxPeers, joinBytes: Math.max(base.joinBytes, grown(base.joinBytes)), serveBytes: Math.max(base.serveBytes, grown(base.serveBytes)) };
}

// What --print-config shows: the config as plain JSON.
export function configText(config) {
  const { claimKey, printConfig, help, version, genesisPay, ...rest } = config;
  return JSON.stringify({ ...rest, claimKey: claimKey === null ? null : encodeClaimTag(claimKey) }, null, 2);
}

export const USAGE = `Shear Sentinel: a full node of Shear's Quantum-Immune Ledger Locks.

  shear-sentinel [options]

  --network <testnet|mainnet|regtest>   the network (default: mainnet)
  --datadir <folder>                    where the chain is kept (default: your own data folder)
  --config <file>                       a JSON file with: network, datadir, listen, peers, ownPeers, seeds,
                                        walletListen, walletService, minerListen, minerService,
                                        solo, claimKey, verifier, syncThreads, places, regtestGenesis, genesis,
                                        genesisPayFile,
                                        seedNodes, connect, proxy, peerExchange, announce
  --listen <host:port>                  where other nodes reach this one (with --proxy: 127.0.0.1,
                                        this machine only, unless given)
  --peer <host:port>                    a node to connect to (may be given more than once)
  --own-peer <address>                  an address this node keeps a place for and reads at once:
                                        the pool that mines on it (127.0.0.1 for a pool on this
                                        machine; may be given more than once). Whoever can come
                                        from that address is trusted as that peer
  --no-seeds                            do not dial the public seeds that ship with this program
  --wallet-listen <host:port>           where wallets reach this node (default: this machine only)
  --no-wallet-service                   serve no wallet
  --miner-listen <host:port>            where a miner program (ShearK-Miner) mines on this node
                                        (default: this machine only)
  --no-miner-service                    serve no miner program
  --solo                                mine on this node, alone
  --claim-key <shc1...>                 with --solo: your wallet's mining tag (shc1, 87 characters)
  --regtest-genesis <UTC time>          regtest only: the chain's start, YYYY-MM-DDTHH:MM:SSZ
  --genesis <UTC time>                  testnet only: the chain's start, YYYY-MM-DDTHH:MM:SSZ
  --genesis-pay-file <file>             testnet only: the file that holds the start-payment code
  --verifier <file>                     the proof verifier program, if not the one shipped
  --sync-threads <1-64>                 the most threads used to catch up with the chain, beside the
                                        node's own (default: one less than the cores, at most 8)
  --places <24-120>                     how many nodes that come to this one it keeps places for
                                        (default: 24). For a seed, which new nodes come to first:
                                        with 120 the node may hold about 2 GiB for its peers
                                        (about 0.5 GiB with 24)
  --print-config                        show the settings and stop
  --version, --help

Finding peers when the shipped seeds are not enough, or are gone:

${DISCOVERY_USAGE}`;
