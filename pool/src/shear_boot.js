// Start the Shear pool on a lock book. The developer book runs an in-process node from
// crypto/qr: the developer node (reference proofs, a stand-in hash, a clock of its own) when no
// genesis time is named; given its Sentinel node and that chain's genesis time (regtestGenesis,
// the Sentinel's --regtest-genesis), a node of that developer chain, checked as a public book's
// is, in memory. shear-testnet-q1 runs an in-process node on the genesis date and pay code it
// is given, in memory, so it does not open a sentinel's chain folder; it must be given its
// Sentinel node, and does not start without one. shear-mainnet-q1 runs an in-process node on
// mainnet's pinned genesis (an empty ledger: no pay code, and no genesis of its own), behind
// its Sentinel node in the same way. A share that arrives on the login socket is
// admitted by this pool's desk into that node. The desk and the node's clock come back
// with it: a fee is opened on that same desk, and a later block can move time with the chain.
//
// A pool sits in front of a validating node (whitepaper section 8). Given its Sentinel node
// (`sentinel`: host and port of that node's peer port), the pool's own node dials it over the
// peer link, syncs its chain and follows its tip; the link is dialled again whenever it is
// down. A job is made only while the pool has that node and is not behind it. The pool is
// not consensus: its node checks every block it is given, and the Sentinel node owns the tip.
import { existsSync, mkdirSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { QNode } from '../../crypto/qr/node.js';
import { QPeers } from '../../crypto/qr/peer.js';
import { MemoryStore } from '../../crypto/qr/store.js';
import { decodePayCode } from '../../crypto/qr/pay_code.js';
import { QR_NETWORKS, QR_REGTEST_NAME, withGenesis, genesisTimeMs, pinnedGenesis, pinnedCheckpoint } from '../../crypto/qr/params.js';
import { genesisHeader, headerId, genesisBook, PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { blockWork } from '../../crypto/qr/share_dag.js';
import { RESERVE_TESTNET, RESERVE_MAINNET } from '../../crypto/qr/reserve.js';
import { biniusVerifiers } from '../../crypto/qr/binius.js';
import { shearHashPow } from '../../crypto/qr/pow.js';
import { setHashBackend } from '../../crypto/shear_hash.js';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { findVerifier } from '../../sentinel/src/verifier_place.js';
import { networkOf } from '../../sentinel/src/sentinel.js';
import { poolBookVerdict } from './shear_book.js';
import { startStratum } from './shear_login.js';
import { openShearShares, openFeeFolder } from './shear_share.js';
import { openShearStats } from './shear_stats.js';
import { startStatsHttp } from './shear_http.js';
import { openShearBox } from './shear_box.js';
import { openShearSupply } from './shear_supply.js';

function refuseUnready() {
  const err = new Error('book_unready');
  err.code = 'book_unready';
  throw err;
}

// How often the Sentinel node is dialled again while the pool has no link to it.
export const SENTINEL_REDIAL_MS = 20_000;

function sentinelOf(sentinel) {
  if (sentinel === null) return null;
  const ok = sentinel && typeof sentinel === 'object' && typeof sentinel.host === 'string' && sentinel.host !== ''
    && Number.isInteger(sentinel.port) && sentinel.port >= 1 && sentinel.port <= 65535;
  if (!ok) {
    const err = new Error('sentinel_refused');
    err.code = 'sentinel_refused';
    throw err;
  }
  return { host: sentinel.host, port: sentinel.port };
}

// The most seed nodes a pool is given.
export const POOL_SEEDS_MAX = 16;
function seedsOf(seeds, upstream) {
  const one = (s) => s && typeof s === 'object' && typeof s.host === 'string' && s.host !== '' && Number.isInteger(s.port) && s.port >= 1 && s.port <= 65535;
  // Seeds are more peers for the pool's node: a pool with no Sentinel node has no peer layer.
  if (!Array.isArray(seeds) || seeds.length > POOL_SEEDS_MAX || !seeds.every(one) || (seeds.length > 0 && upstream === null)) {
    const err = new Error('seeds_refused');
    err.code = 'seeds_refused';
    throw err;
  }
  // One peer for each address: a seed named twice, or one that is the Sentinel node, is dropped.
  const seen = new Set(upstream === null ? [] : [`${upstream.host}:${upstream.port}`]);
  const out = [];
  for (const s of seeds) {
    const key = `${s.host}:${s.port}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({ host: s.host, port: s.port });
  }
  return out;
}

// The proof verifier program: the Sentinel node's own rule (sentinel/src/verifier_place.js). The
// program SHEAR_QR_VERIFIER names, or none; with none named, the one beside the Sentinel program
// (sentinel/bin), then the source tree's build. Gives its path, or null.
export function verifierBin({ env = process.env, exists = existsSync } = {}) {
  return findVerifier({ named: env.SHEAR_QR_VERIFIER || null, exists });
}

// A public book refuses a clear-witness verifier (ledger.js). The work folder is private.
function openVerifier(verifyDir) {
  const bin = verifierBin();
  if (bin === null) {
    const err = new Error('verifier_missing');
    err.code = 'verifier_missing';
    throw err;
  }
  const fromEnv = process.env.SHEAR_VERIFY_DIR || '';
  const workDir = typeof verifyDir === 'string' && verifyDir !== ''
    ? verifyDir
    : (fromEnv !== '' ? fromEnv : mkdtempSync(join(tmpdir(), 'shear-pool-verify-')));
  return biniusVerifiers({ bin, workDir });
}

// The same genesis the sentinel opens: the network helpers, not a second header formula.
// (Exported for the supply replay's thread, shear_supply_worker.js, which builds the same.)
export function openTestnet(date, pay, verifyDir) {
  if (typeof date !== 'string' || date === '' || typeof pay !== 'string' || pay === '') refuseUnready();
  let net;
  try {
    decodePayCode(pay);
    net = { ...withGenesis(QR_NETWORKS.testnet, date), genesisPay: pay };
    genesisTimeMs(net);
  } catch {
    refuseUnready();
  }
  const header = genesisHeader(net);
  const genesis = { id: headerId(header), bits: net.genesisBits, timeMs: genesisTimeMs(net) };
  const book = genesisBook(net);
  const node = checkedNode({
    name: QR_NETWORKS.testnet.name,
    book,
    genesis,
    genesisPay: pay,
    reserve: RESERVE_TESTNET,
    minPrunedWork: BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(net.genesisBits),
  }, verifyDir);
  return { node, clock: null };
}

// The node of a chain behind a Sentinel node (testnet, or a real developer chain), in memory.
// RandomX light on the JIT, as the Sentinel node has it: the same digest as the interpreter,
// without a dataset, and fast enough to keep up with the node it follows. The built proof
// verifier. The wall clock: a header may run 15 seconds ahead of it and no further, so a clock
// that stood still would refuse every block made after the pool started.
function checkedNode({ name, book, genesis, genesisPay, reserve, minPrunedWork }, verifyDir) {
  setHashBackend('jit');
  const verifier = openVerifier(verifyDir);
  return new QNode({
    name,
    book,
    genesis,
    ...(genesisPay === undefined ? {} : { genesisPay }),
    reserve,
    verifiers: verifier.verifiers,
    proofBytes: verifier.proofBytes,
    proofWire: verifier.proofWire,
    shareHash: shearHashPow,
    now: () => BigInt(Date.now()),
    store: new MemoryStore(),
    minPrunedWork,
  });
}

// A developer chain that a Sentinel node runs (not the developer node): the chain that node
// opens for its --regtest-genesis (sentinel/src/sentinel.js networkOf), whose every block, share
// and proof is checked for real. `date`: that genesis time, YYYY-MM-DDTHH:MM:SSZ, which every node
// of the chain shares. (Exported for the supply replay's thread, as openTestnet is.)
export function openRegtest(date, verifyDir) {
  if (typeof date !== 'string' || date === '') refuseUnready();
  let chain;
  try {
    chain = networkOf({ network: 'regtest', book: QR_REGTEST_NAME, regtestGenesis: date });
  } catch {
    refuseUnready();
  }
  const node = checkedNode({ name: chain.name, book: chain.book, genesis: chain.genesis, reserve: chain.reserve, minPrunedWork: chain.minPrunedWork }, verifyDir);
  return { node, clock: null };
}

// Mainnet: the pinned genesis the Sentinel opens (params.js), and no other. Its ledger opens
// empty, so there is no pay code to give, and a start that names a genesis is refused. It
// follows no chain without mainnet's pinned block, and its floor for a body without its proofs
// is the network's, 1,001 blocks at the genesis bits, as the Sentinel's (security audit #2).
function openMainnet(date, pay, verifyDir) {
  if (date !== null || pay !== null) refuseUnready();
  const pin = pinnedGenesis('mainnet');
  const checkpoint = pinnedCheckpoint('mainnet');
  if (pin === null || checkpoint === null) refuseUnready();
  setHashBackend('jit');
  const verifier = openVerifier(verifyDir);
  const node = new QNode({
    name: pin.name,
    book: pin.book,
    genesis: { id: pin.id, bits: pin.bits, timeMs: pin.timeMs },
    reserve: RESERVE_MAINNET,
    verifiers: verifier.verifiers,
    proofBytes: verifier.proofBytes,
    proofWire: verifier.proofWire,
    shareHash: shearHashPow,
    now: () => BigInt(Date.now()),
    store: new MemoryStore(),
    // The network's floor (1,001 blocks at the genesis bits) beside the pin, as the Sentinel's.
    minPrunedWork: BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(pin.bits),
    checkpoint,
  });
  return { node, clock: null };
}

// clock: the developer book's node clock ({ ms }), for a test that moves time with a chain.
// regtestGenesis: the genesis time of the developer chain the pool's Sentinel node runs
// (YYYY-MM-DDTHH:MM:SSZ, as that node's --regtest-genesis), or null. Given, the developer book's
// pool opens a node of that chain (openRegtest) and not the developer node: it needs its
// Sentinel node, reads the wall clock (no `clock`), and is for the developer book only.
// redialMs: how often a Sentinel node that is not connected is dialled again.
// stats: { host, port }, where the read-only stats service listens (shear_http.js: this
// machine only), or null for none. The counts it reads are kept either way.
// seeds: [{ host, port }], peer ports of other public nodes (Owner GO C-1187). The pool's node
// dials them too, to hear blocks from them and to count them: the count of node peers at its
// tip (shear_http.js, nodesOnline) is then of the nodes it can reach. They are for that
// alone (C-1188). A seed is never a stem edge, so the shares the pool admits go on the stem
// to its Sentinel node only; and whether the pool gives work is judged against the Sentinel
// node alone, so a seed that is down, behind, or says it is ahead changes nothing of it.
// publicHost: the host the public reaches this pool at, which that service then states to a
// wallet that checks the pool (shear_http.js), or null.
export async function startShearPool({ book, host = '127.0.0.1', port = 0, dir = null, fee = null, genesis = null, genesisPay = null, verifyDir = null, sentinel = null, regtestGenesis = null, clock: devClock = null, redialMs = SENTINEL_REDIAL_MS, stats: statsListen = null, publicHost = null, seeds = [] } = {}) {
  const verdict = poolBookVerdict(book);
  if (!verdict.ok) {
    const err = new Error('book_refused');
    err.code = 'book_refused';
    throw err;
  }
  const upstream = sentinelOf(sentinel);
  const others = seedsOf(seeds, upstream);
  // A pool of a public book stands in front of a validating node. With none named it would
  // serve jobs on its own genesis for ever: it does not start.
  if (verdict.book !== QR_REGTEST_NAME && upstream === null) refuseUnready();
  // A developer chain's genesis time is for the developer book, which then stands in front of
  // its Sentinel node in the same way, on the wall clock.
  if (regtestGenesis !== null && (verdict.book !== QR_REGTEST_NAME || upstream === null || devClock !== null)) refuseUnready();
  const opened = verdict.book === QR_REGTEST_NAME
    ? (regtestGenesis !== null ? openRegtest(regtestGenesis, verifyDir) : devClock === null ? devNode() : devNode({ clock: devClock }))
    : verdict.book === QR_NETWORKS.testnet.name
      ? openTestnet(genesis, genesisPay, verifyDir)
      : verdict.book === QR_NETWORKS.mainnet.name
        ? openMainnet(genesis, genesisPay, verifyDir)
        : null;
  if (opened === null) refuseUnready();
  const { node, clock } = opened;
  // The link to the Sentinel node: the pool's node dials it, and has no peer port of its own.
  let peers = null;
  let redial = null;
  let closed = false;
  if (upstream !== null) {
    peers = new QPeers({ node });
    // Each one that is not connected is dialled (a dial under way is not made twice: QPeers.connect).
    const dial = () => {
      if (closed) return;
      const up = new Set(peers.list().map((p) => p.key));
      if (!up.has(`${upstream.host}:${upstream.port}`)) peers.connect(upstream.host, upstream.port).catch(() => null);
      for (const p of others) if (!up.has(`${p.host}:${p.port}`)) peers.connect(p.host, p.port, { stem: false }).catch(() => null);
    };
    dial();
    redial = setInterval(dial, redialMs);
    redial.unref?.();
  }
  // With a Sentinel node named, the pool gives work only while it has that node and its own
  // chain is not behind what the node has told it: not lower, and not of less work. A branch
  // of the same height can hold more work, and a job on the tip the node has left is lost work.
  const ready = () => {
    if (peers === null) return true;
    const key = `${upstream.host}:${upstream.port}`;
    const own = peers.list().find((p) => p.key === key);
    return own !== undefined && own.height <= node.height && own.work <= node.work;
  };
  // The node peers at the node's own tip: links of its peer layer (a pool has the one to its
  // Sentinel node), never miner connections.
  const nodesOnline = () => (peers === null ? 0 : peers.list().filter((p) => p.height === node.height && p.work === node.work).length);
  // The public supply figures are read over the stats service: a pool without it keeps none.
  // The replay behind them runs on a thread of its own, which builds the network as this one
  // did; its verifier works in a folder of its own, beside this thread's.
  let supply = null;
  let desk = null;
  const supplySpec = () => {
    if (verdict.book === QR_REGTEST_NAME && regtestGenesis === null) return { kind: 'regtest', genesisTimeMs: node.network.genesis.timeMs };
    const base = typeof verifyDir === 'string' && verifyDir !== '' ? verifyDir : (process.env.SHEAR_VERIFY_DIR || '');
    let own = null;
    if (base !== '') {
      own = join(base, 'supply');
      mkdirSync(own, { recursive: true, mode: 0o700 });
    }
    if (verdict.book === QR_REGTEST_NAME) return { kind: 'regtest-chain', regtestGenesis, verifyDir: own };
    return { kind: 'testnet', genesis, genesisPay, verifyDir: own };
  };
  const shut = async () => {
    closed = true;
    if (supply !== null) await supply.close();
    if (desk !== null) desk.close();
    if (redial !== null) clearInterval(redial);
    if (peers !== null) await peers.close();
    node.close();
  };
  desk = openShearShares({ node, dir, peers });
  // A pool with a fee opens it anew for every job (shear_login.js). It is opened once here
  // and closed again, so that a rate or a tag no fee can be opened with, or a pool with no
  // folder to keep its fee secrets in, stops as it starts and not at its first miner.
  let feeDesk = null;
  if (fee !== null) {
    let trial;
    try {
      trial = typeof dir === 'string' && dir !== '' ? desk.openFee({ tag: fee.tag, feeBps: fee.feeBps }) : { ok: false, reason: 'fee_unopened' };
    } catch {
      trial = { ok: false, reason: 'fee_refused' };
    }
    // The folder its fee secrets go to is its owner's alone, and there, before a miner is served.
    if (trial.ok) {
      try {
        openFeeFolder(dir);
      } catch {
        desk.dropFee(trial.poolCommitment);
        trial = { ok: false, reason: 'fee_folder' };
      }
    }
    if (!trial.ok) {
      await shut();
      const err = new Error(trial.reason || 'fee_refused');
      err.code = trial.reason || 'fee_refused';
      throw err;
    }
    desk.dropFee(trial.poolCommitment);
    feeDesk = { open: () => desk.openFee({ tag: fee.tag, feeBps: fee.feeBps }), drop: (c) => desk.dropFee(c) };
  }
  // What the pool has seen of each worker name. Its times are the wall clock's: they are
  // for one who reads them, not for the chain.
  const stats = openShearStats();
  // The pickup boxes (shear_box.js) are read and written over the stats service: a pool
  // without that service keeps none, and gives out no token for one.
  const box = statsListen !== null ? openShearBox() : null;
  let stratum;
  try {
    stratum = await startStratum({
      node,
      book: verdict.book,
      host,
      port,
      admit: (share) => desk.admit(share),
      ready,
      stats,
      box,
      fee: feeDesk,
    });
  } catch (err) {
    await shut();
    throw err;
  }
  let statsHttp = null;
  if (statsListen !== null) {
    try {
      const at = statsListen && typeof statsListen === 'object' ? statsListen : {};
      if (typeof node.network?.name === 'string') supply = openShearSupply({ node, ready, spec: supplySpec() });
      statsHttp = await startStatsHttp({ stats, node, book: verdict.book, host: at.host, port: at.port, publicHost, feeBps: fee === null ? 0 : fee.feeBps, box, nodesOnline, supply });
    } catch (err) {
      await stratum.close();
      await shut();
      throw err;
    }
  }
  return {
    book: verdict.book,
    node,
    clock,
    desk,
    peers,
    ready,
    // The fee every job of this pool names, or none.
    fee: fee === null ? null : { feeBps: fee.feeBps },
    stats,
    box,
    supply,
    statsPort: statsHttp === null ? null : statsHttp.port,
    ...stratum,
    async close() {
      try {
        if (statsHttp !== null) await statsHttp.close();
        await stratum.close();
      } finally {
        await shut();
      }
    },
  };
}
