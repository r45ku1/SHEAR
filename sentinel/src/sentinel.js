// Shear Sentinel: a full node of the quantum-resistant chain as a program (whitepaper section
// 7). It opens the chain's own folder under the data folder, checks every block, share and
// proof itself (the real proof verifier and ShearHash: never a developer stand-in), listens for
// peers, keeps dialling the peers it was given, and mines alone when asked. It keeps the peers
// it found and is told of others by its peers (discovery.js), so it goes on with no seed.
//
// It has no bans: a peer that sends junk is hung up on and may come back (peer.js). It sends
// nothing to anyone but its peers, on the peer link: no reports, no update checks. It copies
// no chain folder and no tip from anywhere: a chain is synced from peers and checked.
import { walletService } from './wallet_service.js';
import { minerService } from './miner_service.js';
import { existsSync, mkdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { QNode } from '../../crypto/qr/node.js';
import { QPeers, PEER } from '../../crypto/qr/peer.js';
import { DiskStore } from '../../crypto/qr/store.js';
import { biniusVerifiers, sweepWork } from '../../crypto/qr/binius.js';
import { shearHashPow } from '../../crypto/qr/pow.js';
import { QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK, withGenesis, genesisTimeMs, pinnedGenesis, pinnedCheckpoint } from '../../crypto/qr/params.js';
import { genesisHeader, headerId, genesisBook, PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { blockWork } from '../../crypto/qr/share_dag.js';
import { RESERVE_REGTEST, RESERVE_TESTNET, RESERVE_MAINNET } from '../../crypto/qr/reserve.js';
import { shearHash, setHashBackend } from '../../crypto/shear_hash.js';
import { nativesMissing } from './natives.js';
import { soloMiner, sharesFile } from './solo.js';
import { seedsFrom, ownAddresses } from './seeds.js';
import { openDiscovery } from './discovery.js';
import { faultWords, listensWhere, networkLabel, placesLimits } from './config.js';

export { faultWords };
import { verifierPlaces, findVerifier } from './verifier_place.js';

export class SentinelStartError extends Error {}
const refuse = (text) => { throw new SentinelStartError(text); };

// How often a named peer that is not connected is dialled again. A steady pace: a peer that
// is down costs one attempt each time, and nobody is kept out for having been down.
export const REDIAL_MS = 20_000;
export const STATUS_MS = 60_000;
export const SHARES_FILE = 'solo-shares.jsonl';
const HERE = dirname(fileURLToPath(import.meta.url));

// The proof verifier program a config gives: the one rule the pool has too (verifier_place.js).
// The program --verifier names, or none; with none named, the one beside this program (a pack),
// then where a source tree builds it. Gives its path, or null.
export { verifierPlaces };
export function verifierOf(config, exists = existsSync) {
  return findVerifier({ named: config.verifier, exists });
}

// The most transactions the status reply names.
export const STATUS_WAITING_MAX = 10_000;

// A fault that ends the program, for its last lines: the fault in the words of `faultWords`
// (src/config.js), and where in the program it was, each place by its file's name and line with
// no folder above it. Whatever was thrown is told: a thing that cannot be read, as that.
export function faultText(e) {
  try {
    const places = typeof e?.stack === 'string' ? e.stack.split('\n').map((line) => {
      const at = /([^\\/():\s]+\.[A-Za-z]+:\d+:\d+)\)?\s*$/.exec(line);
      const by = /^\s+at (?:async )?([\w.#<>$]+) \(/.exec(line);
      return /^\s+at /.test(line) && at ? `    at ${by ? `${by[1]} ` : ''}(${at[1]})` : null;
    }).filter((line) => line !== null).slice(0, 16) : [];
    const kind = typeof e?.name === 'string' && /^[A-Za-z]{1,40}$/.test(e.name) ? e.name : 'Error';
    return [`${kind}: ${faultWords(String(e?.message ?? e))}`, ...places].join('\n');
  } catch {
    return 'Error: a fault that cannot be told';
  }
}

// How a running node stands, for the program that started it (bin/shear-sentinel.js, on the
// process channel that program made; nothing on the network can ask). `waiting`: the digests
// (hex) of the transactions the node holds in the open, most levy per byte first (the order a
// block takes them in), at most STATUS_WAITING_MAX. A transaction on the node's stem (peer.js)
// is not in its mempool, and is never named.
export function statusReply({ node, peers, miner }) {
  return {
    type: 'status',
    height: node.height,
    tip: node.tip.id.toString('hex'),
    peers: peers.list().length,
    halted: faultWords(node.halted),
    mined: miner ? { ...miner.stats } : null,
    waiting: node.mempool.byRate().slice(0, STATUS_WAITING_MAX).map((e) => e.id),
  };
}

// A peer that broke the protocol, as one log line: the reason it was hung up on (peer.js), and
// never the peer's address (a log names no host). Only the characters of a reason code are kept,
// at most 120 of them.
export function peerFaultLine(reason) {
  return `peer fault: ${String(reason).replace(/[^A-Za-z0-9_:-]/g, '?').slice(0, 120)}`;
}

// The node's own shares in its log: a count now and then, never one line for each, which would
// date every share. A line at every `every` shares, and at each tick (OWN_SHARES_MS) with any
// since the last line.
export const OWN_SHARES_LOGGED = 100;
export const OWN_SHARES_MS = 600_000;
export function ownShareLog(log, every = OWN_SHARES_LOGGED) {
  let count = 0;
  const tell = () => {
    if (count > 0) log(`own shares since the last count: ${count}`);
    count = 0;
  };
  return {
    share() {
      count += 1;
      if (count >= every) tell();
    },
    tick: tell,
  };
}

// Where the public hosts file (the seeds) is looked for: beside this program (a pack), then
// in a source tree.
export function seedFilePlaces(here = HERE) {
  return [join(here, '..', 'config', 'public_hosts.json'), join(here, '..', '..', 'config', 'public_hosts.json')];
}

// A public network on its pinned genesis (params.js), with the opening note where it has one.
function pinnedNetwork(config, reserve) {
  const pin = pinnedGenesis(config.network);
  if (pin === null) refuse(`the ${config.book} network is not open yet: its genesis is not set. Use --network regtest for a developer chain.`);
  return {
    name: pin.name,
    book: pin.book,
    genesis: { id: pin.id, bits: pin.bits, timeMs: pin.timeMs },
    ...(pin.note === null ? {} : { genesisNote: pin.note }),
    reserve,
    ...pinnedFloor(config.network, pin),
  };
}

// The floor for a body without its proofs, and the pinned block, of a public network: the work
// of 1,001 blocks at the genesis bits, and the block a network pins (params.js
// pinnedCheckpoint; security audit #2), whose chain alone it follows. The pin's own work is no
// floor: every chain long enough to give a body without its proofs holds the pin and so has that
// work (Owner card D1, option A).
function pinnedFloor(network, pin) {
  return { minPrunedWork: BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(pin.bits), checkpoint: pinnedCheckpoint(network) };
}

// The chain a config names: { name, book, genesis: { id, bits, timeMs }, reserve, minPrunedWork },
// with genesisNote (a pinned genesis) or genesisPay (a start that was given) where it has one.
export function networkOf(config) {
  if (config.network === 'testnet') {
    // The pruned-work floor is the work of 1,001 headers at the genesis bits: the prune depth,
    // plus the block a pruned body sits under.
    if (config.genesis == null && config.genesisPay == null) {
      // No start is given: the public testnet, on its pinned genesis (params.js). A node that
      // is started with no option at all is a node of it.
      return pinnedNetwork(config, RESERVE_TESTNET);
    }
    // A start that is given (--genesis with --genesis-pay-file): the header of that pay code.
    let net;
    try {
      net = { ...withGenesis(QR_NETWORKS.testnet, config.genesis), genesisPay: config.genesisPay };
      if (config.genesisPay == null) throw new Error('qr_genesis_unset');
      genesisTimeMs(net);
    } catch {
      refuse(`the ${config.book} network is not open yet: its genesis is not set. Use --network regtest for a developer chain.`);
    }
    const header = genesisHeader(net);
    return {
      name: QR_NETWORKS.testnet.name,
      book: genesisBook(net),
      genesis: { id: headerId(header), bits: net.genesisBits, timeMs: genesisTimeMs(net) },
      genesisPay: config.genesisPay,
      reserve: RESERVE_TESTNET,
      minPrunedWork: BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(net.genesisBits),
    };
  }
  // Mainnet: its pinned genesis and no other (params.js). It opens with no allocation, so it
  // has no opening note and takes no pay code.
  if (config.network === 'mainnet') return pinnedNetwork(config, RESERVE_MAINNET);
  if (config.network !== 'regtest') refuse(`the ${config.book} network is not open yet: its genesis is not set. Use --network regtest for a developer chain.`);
  let timeMs;
  try {
    timeMs = genesisTimeMs(withGenesis({ name: QR_REGTEST.name }, config.regtestGenesis));
  } catch {
    refuse(`--regtest-genesis "${config.regtestGenesis}" is not a UTC time written YYYY-MM-DDTHH:MM:SSZ (12 Dec 2026 or later)`);
  }
  return {
    name: QR_REGTEST.name,
    book: QR_REGTEST_BOOK,
    genesis: { id: QR_REGTEST.genesisId, bits: QR_REGTEST.genesisBits, timeMs },
    reserve: RESERVE_REGTEST,
    minPrunedWork: 0n,
  };
}

// Start a node. log(line): one line of plain text. Resolves to the running node:
// { node, peers, miner, port, config, stop() }.
export async function startSentinel(config, { log = () => {}, now = () => Date.now(), exists = existsSync } = {}) {
  // First of all: the proof files a killed run left behind are removed, whatever comes after.
  const verifyDir = join(config.chainDir, 'verify');
  sweepWork(verifyDir);
  const network = networkOf(config);
  const missing = nativesMissing();
  if (missing !== null) refuse(missing);
  // RandomX light: the same digest as the interpreter, without a dataset.
  setHashBackend('jit');
  const bin = verifierOf(config, exists);
  if (bin === null) refuse('the proof verifier program (shear-qr-binius-spend) was not found: name it with --verifier');
  let seeds = [];
  if (config.seeds) {
    const file = seedFilePlaces().find((p) => exists(p));
    if (file === undefined) refuse('the public hosts file (config/public_hosts.json) is missing: this program is not complete. Use --no-seeds with --peer to go without it.');
    try {
      seeds = seedsFrom(readFileSync(file, 'utf8'), config.network);
    } catch (e) {
      refuse(e.message);
    }
  }
  mkdirSync(config.chainDir, { recursive: true, mode: 0o700 });
  const own = ownAddresses();
  const discovery = openDiscovery({ config, seeds, own, now, log });
  const verifier = biniusVerifiers({ bin, workDir: verifyDir, ...(config.syncThreads ? { threads: config.syncThreads } : {}) });
  let node;
  try {
    node = new QNode({
      name: network.name,
      book: network.book,
      genesis: network.genesis,
      genesisPay: network.genesisPay ?? null,
      genesisNote: network.genesisNote ?? null,
      reserve: network.reserve,
      verifiers: verifier.verifiers,
      proofBytes: verifier.proofBytes,
      proofWire: verifier.proofWire,
      // The proofs of the blocks of a sync are checked off this program's one thread, several
      // at a time, by the same verifier program (binius.js `ahead`), and the hashes of its
      // headers and shares are made off it too: a node that catches up goes on serving its
      // wallets and peers meanwhile. Both on the same number of threads at most, which leaves
      // a core for this program and for what else the machine runs (a wallet beside it).
      proofsAhead: verifier.ahead,
      aheadThreads: verifier.threads,
      // So is the proof of what a wallet hands in (wallet_service.js).
      proofLater: verifier.later,
      shareHash: shearHashPow,
      now: () => BigInt(now()),
      store: new DiskStore({ dir: join(config.chainDir, 'chain') }),
      minPrunedWork: network.minPrunedWork,
      checkpoint: network.checkpoint ?? null,
    });
  } catch (e) {
    if (e?.message === 'qr_store_locked') refuse(`another program has the chain folder open: ${config.chainDir}`);
    throw e;
  }
  const peers = new QPeers({
    node, host: config.listen.host, port: config.listen.port, now, ownPeers: [...config.ownPeers],
    addrs: discovery.hooks, proxy: config.proxy, chosen: discovery.chosen, limits: placesLimits(config.places, PEER),
    onEvent: (e) => {
      if (e.type === 'fault') log(peerFaultLine(e.reason));
    },
  });
  let port;
  try {
    port = await peers.listen();
  } catch (e) {
    verifier.close();
    node.close();
    refuse(`cannot listen on ${config.listen.host}:${config.listen.port}: ${e?.code ?? e?.message ?? e}`);
  }
  discovery.start(peers, port);
  // The wallet service: where wallets read the chain from this node (src/wallet_service.js).
  let wallets = null;
  let walletPort = null;
  if (config.wallet !== null) {
    wallets = walletService({ node, peers, book: network.book, host: config.wallet.host, port: config.wallet.port });
    try {
      walletPort = await wallets.listen();
    } catch (e) {
      await peers.close();
      verifier.close();
      node.close();
      refuse(`cannot serve wallets on ${config.wallet.host}:${config.wallet.port}: ${e?.code ?? e?.message ?? e}`);
    }
  }
  // The miner service: where a miner program (ShearK-Miner) mines on this node
  // (src/miner_service.js). Its shares are hashed here with the node's own hash.
  let miners = null;
  let minerPort = null;
  if (config.miner !== null) {
    miners = minerService({ node, peers, book: network.book, hash: shearHash, host: config.miner.host, port: config.miner.port, now });
    try {
      minerPort = await miners.listen();
    } catch (e) {
      await wallets?.close();
      await peers.close();
      verifier.close();
      node.close();
      refuse(`cannot serve miners on ${config.miner.host}:${config.miner.port}: ${e?.code ?? e?.message ?? e}`);
    }
  }
  const label = networkLabel(config.network);
  if (label !== null) log(label);
  log(`node up: ${network.name}, height ${node.height}, listening on ${listensWhere(peers.server.address().address)}, port ${port}, ${walletPort === null ? 'no wallet service' : `wallets on ${listensWhere(wallets.address)}, port ${walletPort}`}, ${minerPort === null ? 'no miner service' : `miners on ${listensWhere(miners.address)}, port ${minerPort}`}, ${config.connect.length > 0 ? config.connect.length : config.peers.length} named peers, ${config.connect.length > 0 ? 0 : discovery.seeds} seeds, ${discovery.saved} saved peers`);

  // The peers the operator named: dialled now, and again whenever one is not connected. The
  // seeds: dialled now, and again while fewer peers this node dialled are up than it keeps
  // places for (C-1039, PL-1 B), and with them the peers the node kept and was told of
  // (discovery.js).
  let stopped = false;
  const dial = () => {
    if (!stopped) discovery.dial(PEER.outboundReserve);
  };
  dial();
  const redial = setInterval(dial, REDIAL_MS);
  const status = setInterval(() => {
    log(`height ${node.height}, peers ${peers.list().length}, waiting transactions ${node.mempool.entries.length}${peers.firstHopless() ? ', no node this one hands its payments to first is up: a payment handed in here waits up to a minute for one' : ''}${node.halted ? `, HALTED: ${faultWords(node.halted)}` : ''}${node.pruneFault ? `, proof pruning waits: ${faultWords(node.pruneFault)}` : ''}`);
  }, STATUS_MS);
  redial.unref?.();
  status.unref?.();

  let miner = null;
  let kept = null;
  const ownShares = ownShareLog(log);
  const sharesTick = config.solo ? setInterval(ownShares.tick, OWN_SHARES_MS) : null;
  sharesTick?.unref?.();
  if (config.solo) {
    kept = sharesFile(join(config.chainDir, SHARES_FILE));
    miner = soloMiner({
      node, peers, claimKey: config.claimKey, keep: kept.keep, hash: shearHash, now,
      onEvent: (e) => {
        if (e.type === 'block') log(`mined block ${e.height}`);
        else if (e.type === 'share') ownShares.share();
        else if (e.type === 'refused') log(`own ${e.what} refused: ${e.reason}`);
        else if (e.type === 'stopped') log(`mining stopped: ${faultWords(e.reason)}`);
      },
    });
    miner.start();
    log('mining alone on this node (no pool, no fee)');
  }

  return {
    node, peers, miner, port, walletPort, minerPort, config,
    async stop() {
      if (stopped) return;
      stopped = true;
      clearInterval(redial);
      clearInterval(status);
      clearInterval(sharesTick);
      miner?.stop();
      await miners?.close();
      await wallets?.close();
      discovery.stop();
      await peers.close();
      // (A check of proofs still running is given up: no verifier process outlives the node.)
      verifier.close();
      kept?.close();
      node.close();
      log('node stopped');
    },
  };
}
