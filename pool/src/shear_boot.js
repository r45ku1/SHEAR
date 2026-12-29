// Start the Shear pool on a lock book: shear-mainnet-q1, or the developer book, which runs an
// in-process node from crypto/qr. shear-mainnet-q1 runs an in-process node on its pinned
// genesis (params.js pinnedGenesis: 17 bits, an empty ledger). No book takes a genesis date or
// a pay code; the developer book alone takes the genesis time of a developer chain its Sentinel
// node runs (`regtestGenesis`, openRegtest). The mainnet node keeps its chain on disk in its
// own work folder (`chain`), never in a sentinel's chain folder; it must be given its Sentinel
// node, and does not start without one. A share that arrives on the login socket is
// admitted by this pool's desk into that node. The desk and the node's clock come back
// with it: a fee is opened on that same desk, and a later block can move time with the chain.
//
// A pool sits in front of a validating node (whitepaper section 8). Given its Sentinel node
// (`sentinel`: host and port of that node's peer port), the pool's own node dials it over the
// peer link, syncs its chain and follows its tip; the link is dialled again whenever it is
// down. A job is made only while the pool has that node and is not behind it. The pool is
// not consensus: its node checks every block it is given, and the Sentinel node owns the tip.
import { randomInt } from 'node:crypto';
import { existsSync, lstatSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { performance } from 'node:perf_hooks';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QNode } from '../../crypto/qr/node.js';
import { QPeers, peerOnThisMachine } from '../../crypto/qr/peer.js';
import { DiskStore, MemoryStore } from '../../crypto/qr/store.js';
import { QR_NETWORKS, QR_REGTEST, QR_REGTEST_NAME, QR_REGTEST_BOOK, withGenesis, genesisTimeMs, pinnedGenesis, pinnedCheckpoint } from '../../crypto/qr/params.js';
import { PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { blockWork, SHARE_VALID_BLOCKS } from '../../crypto/qr/share_dag.js';
import { BLOCK_INTERVAL_MS } from '../../crypto/qr/difficulty.js';
import { RESERVE_MAINNET, RESERVE_REGTEST } from '../../crypto/qr/reserve.js';
import { biniusVerifiers, aheadThreads } from '../../crypto/qr/binius.js';
import { shearHashPow } from '../../crypto/qr/pow.js';
import { HASH_ANEW } from '../../crypto/qr/ledger.js';
import { noVerdict } from '../../crypto/qr/verdict.js';
import { hqcAvailable } from '../../crypto/qr/hqc.js';
import { setHashBackend, hashBackendKind } from '../../crypto/shear_hash.js';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { poolBookVerdict } from './shear_book.js';
import { startStratum } from './shear_login.js';
import { threadBusyMs } from './shear_fair.js';
import { openShearShares, openFeeFolder } from './shear_share.js';
import { openShearStats, STATS_FILE } from './shear_stats.js';
import { startStatsHttp } from './shear_http.js';
import { openShearBox } from './shear_box.js';
import { openShearSupply } from './shear_supply.js';
import { keepShares, readKeptShares, dropKeptShares } from './shear_kept.js';

function refuseUnready() {
  const err = new Error('book_unready');
  err.code = 'book_unready';
  throw err;
}

// Mainnet's genesis is pinned, and the developer book makes its own (or follows the developer
// chain named by `regtestGenesis`): a date or a pay code given to either would be another chain.
function refusePinned() {
  const err = new Error('genesis_pinned');
  err.code = 'genesis_pinned';
  throw err;
}

// How often the Sentinel node is dialled again while the pool has no link to it, and the first
// wait after its link goes (doubled at each failed dial up to the first).
export const SENTINEL_REDIAL_MS = 20_000;
export const SENTINEL_CHASE_MS = 1_000;
// How long a stop may take to open the shares the pool still holds and send them to its node
// (crypto/qr/peer.js close, openHeld). Under the stop time of the pool's service, 90 seconds
// (TimeoutStopSec in deploy/shear-pool.service): past it the rest is not sent. All of them are
// in the pool's folder before the first is told (shear_kept.js), sent or not.
export const STOP_HELD_MS = 60_000;
// How often shares kept at the last stop are tried again while the pool's node has not its chain yet.
const KEPT_AGAIN_MS = 250;
// A kept share the node gave no verdict on (the pool's own hash failed, the node took nothing
// just then) is tried again after this long, then after twice that, up to the second figure,
// until it has a verdict; a pool stopped before that keeps it.
export const KEPT_LATER_MS = 2_000;
export const KEPT_LATER_MOST_MS = 10_000;
// A kept share whose opening throws (a fault of the node's own: no verdict on the share) is
// tried again like one with no verdict until it has been tried for this long, by this
// machine's running clock, in throws that follow one another (an answer in between starts the
// time anew); the first try past it leaves the share (one the node has in the open already,
// told again after a lost link, is not left: it stays among the shares to tell). The time
// between two tries counts, but no more of it than the longest wait between two tries
// (KEPT_LATER_MOST_MS): where the pool was not level with its node and tried nothing for
// longer, or its list is so long that one pass takes longer, only that much is counted. It is
// the time eight blocks take at their set pace, twelve minutes: a share can count for eight
// blocks, which may come slower or faster than that. By the time, not by a count of tries: a
// link to the node above that goes sends the pool through its list at once, and a try before
// its wait is over must not use the share's time up.
export const KEPT_FAULT_MS = SHARE_VALID_BLOCKS * Number(BLOCK_INTERVAL_MS);
// How long after the last kept share was taken up the kept file is removed.
export const KEPT_DROP_MS = 30_000;
// How often the pool's totals are written to the pool's file, where it has one:
// at the start of each minute by the counts' own clock, and once more when the pool stops,
// each time with the counts as that minute began (shear_stats.js save), so that what two files
// hold tells no second within a minute at which a share was taken.
export const STATS_SAVE_MS = 60_000;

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

// The proof verifier program, by the one rule the Sentinel node has too
// (sentinel/src/verifier_place.js, whose answers the pool's test holds this to): the program
// SHEAR_QR_VERIFIER names is that program or none, never another in its place; with none
// named, the one beside the Sentinel program (sentinel/bin), then the one the source tree
// builds. (Written out here: what a pool pack carries is the pool's own folder and crypto/.)
export function verifierBin({ env = process.env, exists = existsSync } = {}) {
  const named = env.SHEAR_QR_VERIFIER || '';
  if (named !== '') {
    const bin = resolve(named);
    return exists(bin) ? bin : null;
  }
  const exe = process.platform === 'win32' ? '.exe' : '';
  const here = dirname(fileURLToPath(import.meta.url));
  const places = [
    join(here, '..', '..', 'sentinel', 'bin', `shear-qr-binius-spend${exe}`),
    join(here, '..', '..', 'crypto', 'native', 'qr', 'binius-spend', 'target', 'release', `shear-qr-binius-spend${exe}`),
  ];
  return places.find((p) => exists(p)) ?? null;
}

// The verifier's work folder: the one named (verifyDir, else SHEAR_VERIFY_DIR), or a new
// private one in the system's temp folder, which the pool removes when it closes (`made`).
function verifyFolder(verifyDir) {
  const fromEnv = process.env.SHEAR_VERIFY_DIR || '';
  const named = typeof verifyDir === 'string' && verifyDir !== '' ? verifyDir : fromEnv;
  if (named !== '') {
    // Named through a link, the folder could be another's: refused as one others can open.
    let link = false;
    try {
      link = lstatSync(named).isSymbolicLink();
    } catch {
      link = false;
    }
    if (link) refuseFolder();
    return { workDir: named, made: false };
  }
  return { workDir: mkdtempSync(join(tmpdir(), 'shear-pool-verify-')), made: true };
}

function refuseFolder() {
  const err = new Error('verify_dir_refused');
  err.code = 'verify_dir_refused';
  throw err;
}

// A folder of the pool's own inside its private work folder: made owner-only, and refused
// (verify_dir_refused) where it is a link (to a folder or to nothing), a file, or open to
// anyone else.
function ownFolder(dir) {
  try {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
  } catch {
    // (Something else is in its place: what it is is read below.)
  }
  let st = null;
  try {
    st = lstatSync(dir);
  } catch {
    st = null;
  }
  const uid = typeof process.getuid === 'function' ? process.getuid() : null;
  if (st === null || !st.isDirectory() || (process.platform !== 'win32' && ((st.mode & 0o077) !== 0 || (uid !== null && st.uid !== uid)))) refuseFolder();
  return dir;
}
const chainFolder = (workDir) => ownFolder(join(workDir, 'chain'));

// The threads the proofs of the blocks the pool's node takes are checked on, beside its own
// thread (binius.js `ahead`): four at most, and never more than a Sentinel node takes by itself on
// the same machine. The pool's port, its supply replay and the Sentinel node beside it keep the rest.
export const POOL_PROOF_THREADS = 4;
export const poolProofThreads = (cores) => Math.min(POOL_PROOF_THREADS, aheadThreads(cores));

// A public book refuses a clear-witness verifier (ledger.js). The work folder is private: one
// that anyone else can open is refused (verify_dir_refused), as is a pool with no verifier
// (verifier_missing).
function openVerifier(workDir) {
  const bin = verifierBin();
  if (bin === null) {
    const err = new Error('verifier_missing');
    err.code = 'verifier_missing';
    throw err;
  }
  try {
    return biniusVerifiers({ bin, workDir, threads: poolProofThreads() });
  } catch (cause) {
    if (cause?.message !== 'qr_binius_workdir') throw cause;
    const err = new Error('verify_dir_refused');
    err.code = 'verify_dir_refused';
    throw err;
  }
}

// The share hash of the pool's node (the Owner's card K8-1). A node checks the open copy of a
// share it held on its stem anew, at the cost a node that never saw it pays (HASH_ANEW, the
// Owner's rulings on stem timing), so that a peer cannot tell by the time that it held it. A
// pool that dials its Sentinel node alone has no such peer: the one it has is its owner's own,
// which sent it the copy. Its hash there has no way past what is kept, so the pool's own
// shares, hashed at the port, are not hashed again when their open copy comes back. A pool
// that dials seeds too (public nodes that could time it) keeps the hash made anew. Every
// other mark of the hash goes with it.
export function poolShareHash(seeds) {
  if (!Array.isArray(seeds) || seeds.length > 0) return shearHashPow;
  const f = (header) => shearHashPow(header);
  for (const mark of Object.getOwnPropertySymbols(shearHashPow)) if (mark !== HASH_ANEW) Object.defineProperty(f, mark, { value: shearHashPow[mark] });
  return f;
}

// What of the pool's built libraries is missing, as a line for its owner, or null when both load
// (the rule of the Sentinel node, sentinel/src/natives.js, which the pool's tree does not hold).
export function poolNativesMissing({ hashKind = hashBackendKind, hqc = hqcAvailable } = {}) {
  if (hashKind() !== 'native') return 'the ShearHash library (shearhash.node) is missing or did not load: this program is not complete';
  if (!hqc()) return 'the HQC library (shearhqc.node) is missing or did not load: this program is not complete';
  return null;
}

// The mainnet genesis, from its pin: the header is built from the pinned date and the day-0
// bits with no pay code (0 SHE, block.js), and its id must be the pinned id, or the pool does
// not start. (Exported for the supply replay's thread, shear_supply_worker.js, which builds the
// same.)
// seeds: the pool's seeds, for its share hash (poolShareHash); null keeps the hash made anew.
// hashKind, hqc: how the two libraries are looked at, for a test of one that does not load.
export function openMainnet(verifyDir, { onDisk = false, seeds = null, hashKind = hashBackendKind, hqc = hqcAvailable } = {}) {
  const folder = verifyFolder(verifyDir);
  try {
    return { ...openMainnetIn(folder.workDir, onDisk, seeds, { hashKind, hqc }), madeDir: folder.made ? folder.workDir : null, workDir: folder.workDir };
  } catch (err) {
    if (folder.made) rmSync(folder.workDir, { recursive: true, force: true });
    throw err;
  }
}

// What a node that checks a real chain needs before it is made: ShearHash on the JIT (RandomX
// light: the same digest as the interpreter, without a dataset), the two libraries loaded, and
// the built proof verifier in the work folder.
function checkedVerifier(workDir, natives) {
  setHashBackend('jit');
  // A pool whose hash or key exchange library does not load would listen, never link to its
  // node and give no work, with no word of why: it stops here and says so (natives_missing),
  // as the Sentinel node does.
  const missing = poolNativesMissing(natives);
  if (missing !== null) {
    const err = new Error('natives_missing');
    err.code = 'natives_missing';
    err.detail = missing;
    throw err;
  }
  return openVerifier(workDir);
}

// What a pool's node of a real chain is given so that its proofs are checked beside the pool's
// one thread, as a Sentinel node is given it (sentinel/src/sentinel.js): the proof of a payment
// its node is given is checked by the verifier program beside the thread (`later`: one at a time,
// two where the machine has the room), and so are the proofs of the blocks it takes on its tip
// (`ahead`, on poolProofThreads). The port, the stats service and the link to its Sentinel node
// are served meanwhile. With the checks ahead the node also makes the hashes of a sync beside
// the thread, on those same threads (`aheadThreads`): a block's seats four at a time, as the
// pool made them before. The pool's peer layer is asked for the rest (`allBeside`, below).
// Still checked on the thread, by the verifier that is waited for, each of them rare; the main
// ones:
// - the proofs of a branch that takes the place of blocks the node holds;
// - a proof of a block that the list check could not count (one it refuses, or every proof of a
//   list whose check failed), and one past the most a list holds (crypto/qr/node.js
//   PROOFS_AHEAD_MOST);
// - the proofs of a run of blocks with less work than the most this node has seen, for which
//   nothing is checked ahead (crypto/qr/node.js workAhead);
// - a Reserve action whose period or epoch begins inside the run of blocks being taken, which is
//   not on the list (crypto/qr/ledger.js proofCheck gives none for it then).
// And while the node takes a block whose proofs are checked, the pool is behind its Sentinel
// node: it makes no new job, and a worker that logs in then is held for the job of that block
// (ready() and behind() below, shear_login.js). Workers that are linked keep the job they have.
const offThread = (verifier) => ({ proofsAhead: verifier.ahead, aheadThreads: verifier.threads, proofLater: verifier.later });
// The verifier processes of one pool that can run at once, and the memory one may hold, for the
// service's memory sum (deploy/shear-pool.service): the list check of a block, two single
// checks, and the one the supply replay's thread waits for; about 1 GiB each where the proof is
// a batch of 8 (crypto/qr/binius.js), about a third of that for a plain payment. Estimated from
// the verifier's own figures, not measured on a pool.
export const POOL_VERIFIERS_AT_ONCE = 4;
export const POOL_VERIFIER_MIB = 1024;
// How many blocks behind its linked node the pool holds a login for the next job, at most.
export const HOLD_BLOCKS = 3;
// How long after it said that its seeds are ahead of its linked Sentinel node the pool says so
// again, while that lasts (`seeds_ahead`): an hour.
export const SEEDS_AGAIN_MS = 3_600_000;
// What the pool keeps of that verifier: the end of its checks beside the thread, for a stop, and
// the count of the verifier processes it started (on the thread and waited for, beside it for
// one proof, beside it for a list of them).
const checksOf = (verifier) => ({
  endChecks: () => verifier.close(),
  proofRuns: () => ({ thread: verifier.runs, beside: verifier.laterRuns, ahead: verifier.aheadRuns }),
});

// onDisk: the node keeps its chain in the work folder (`chain`), not in memory: the pool's own
// node does; the supply replay's thread, which takes only the network, does not.
function openMainnetIn(workDir, onDisk, seeds, natives) {
  // (The pinned genesis and the pinned block as the Sentinel of this release opens them,
  // sentinel/src/sentinel.js networkOf: the pool's node follows no chain without mainnet's
  // pinned block.)
  const pin = pinnedGenesis('mainnet');
  const checkpoint = pinnedCheckpoint('mainnet');
  if (pin === null || checkpoint === null) refuseUnready();
  const genesis = { id: pin.id, bits: pin.bits, timeMs: pin.timeMs };
  const verifier = checkedVerifier(workDir, natives);
  const node = new QNode({
    name: pin.name,
    book: pin.book,
    genesis,
    reserve: RESERVE_MAINNET,
    verifiers: verifier.verifiers,
    proofBytes: verifier.proofBytes,
    proofWire: verifier.proofWire,
    ...offThread(verifier),
    shareHash: poolShareHash(seeds),
    now: () => BigInt(Date.now()),
    store: onDisk ? new DiskStore({ dir: chainFolder(workDir) }) : new MemoryStore(),
    minPrunedWork: BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(pin.bits),
    checkpoint,
    // The pool's own node keeps every proof of its chain (crypto/qr/node.js keepProofs): its
    // public supply figures are checked from them, from the first block on.
    keepProofs: true,
  });
  return { node, clock: null, ...checksOf(verifier) };
}

// A developer chain that a Sentinel node runs (not the developer node): the chain that node
// opens for its --regtest-genesis (sentinel/src/sentinel.js networkOf: the developer book, its
// genesis id and lowest bits, that genesis time, the developer reserve), whose every block,
// share and proof is checked for real, with the built verifier and ShearHash, on the wall
// clock. `date`: that genesis time, YYYY-MM-DDTHH:MM:SSZ, which every node of the chain shares.
// The node is in memory: a developer chain is read again from its Sentinel node at each start.
// It keeps every proof, as the mainnet node does. (The launch gate's end-to-end test starts
// the pool process this way. Exported for the supply replay's thread.)
export function openRegtest(date, verifyDir, { hashKind = hashBackendKind, hqc = hqcAvailable } = {}) {
  if (typeof date !== 'string' || date === '') refuseUnready();
  let timeMs;
  try {
    timeMs = genesisTimeMs(withGenesis({ name: QR_REGTEST.name }, date));
  } catch {
    refuseUnready();
  }
  const folder = verifyFolder(verifyDir);
  try {
    const verifier = checkedVerifier(folder.workDir, { hashKind, hqc });
    const node = new QNode({
      name: QR_REGTEST.name,
      book: QR_REGTEST_BOOK,
      genesis: { id: QR_REGTEST.genesisId, bits: QR_REGTEST.genesisBits, timeMs },
      reserve: RESERVE_REGTEST,
      verifiers: verifier.verifiers,
      proofBytes: verifier.proofBytes,
      proofWire: verifier.proofWire,
      ...offThread(verifier),
      shareHash: shearHashPow,
      now: () => BigInt(Date.now()),
      store: new MemoryStore(),
      minPrunedWork: 0n,
      keepProofs: true,
    });
    return { node, clock: null, madeDir: folder.made ? folder.workDir : null, workDir: folder.workDir, ...checksOf(verifier) };
  } catch (err) {
    if (folder.made) rmSync(folder.workDir, { recursive: true, force: true });
    throw err;
  }
}

// clock: the developer book's node clock ({ ms }), for a test that moves time with a chain.
// regtestGenesis: the genesis time of the developer chain the pool's Sentinel node runs
// (YYYY-MM-DDTHH:MM:SSZ, as that node's --regtest-genesis), or null. Given, the developer book's
// pool opens a node of that chain (openRegtest) and not the developer node: it needs its
// Sentinel node, reads the wall clock (no `clock`), and is for the developer book only.
// seedsAgainMs: how long after the line `seeds_ahead` it is written again while it lasts
// (SEEDS_AGAIN_MS).
// redialMs: how often a Sentinel node or seed that is not connected is dialled again. The
// Sentinel node is also dialled again as soon as its link goes, and after that at growing
// waits from SENTINEL_CHASE_MS up to redialMs, so a node that restarts is followed at once.
// stats: { host, port }, where the read-only stats service listens (shear_http.js: this
// machine only), or null for none. The counts it reads are kept either way.
// seeds: [{ host, port }], peer ports of other public nodes (Owner GO C-1187). The pool's node
// dials them too, to count them and to tell them the pool's blocks: the count of node peers
// at its tip (shear_http.js, nodesOnline) is then of the nodes it can reach. They are for
// that alone (C-1188). Blocks are heard from them only while the link to the Sentinel node
// is down (Owner's ruling of 28 Dec 2026; crypto/qr/peer.js nodeAbove). A seed is never a
// stem edge, so the shares the pool admits go on the stem to its Sentinel node only; and
// whether the pool gives work is judged against the Sentinel node alone, so a seed that is
// down, behind, or says it is ahead changes nothing of it.
// publicHost: the host the public reaches this pool at, which that service then states to a
// wallet that checks the pool (shear_http.js), or null.
// statsDir: the folder the pool's totals (and no worker name) are kept in from one run to the next
// (shear_stats.js), or null for a pool that keeps them in memory only. It is the pool's
// owner's alone, as the fee folder is, and may be that folder.
// statsNow(): the clock of the counts (shear_stats.js), for a test that moves to the next
// minute, when the pool's counts are made again.
// log(line): told of what the pool's owner should read, each a plain object with an `event`
// (a block the node did not take; counts that could not be written), or null for no log.
export async function startShearPool({ book, host = '127.0.0.1', port = 0, proxy = false, dir = null, fee = null, genesis = null, genesisPay = null, verifyDir = null, sentinel = null, regtestGenesis = null, clock: devClock = null, redialMs = SENTINEL_REDIAL_MS, seedsAgainMs = SEEDS_AGAIN_MS, stats: statsListen = null, publicHost = null, seeds = [], statsDir = null, statsSaveMs = STATS_SAVE_MS, statsNow = () => Date.now(), log = null, keptDir = null, stopHeldMs = STOP_HELD_MS, keptDropMs = KEPT_DROP_MS, keptFaultMs = KEPT_FAULT_MS } = {}) {
  const verdict = poolBookVerdict(book);
  if (!verdict.ok) {
    const err = new Error('book_refused');
    err.code = 'book_refused';
    throw err;
  }
  if (genesis !== null || genesisPay !== null) refusePinned();
  const upstream = sentinelOf(sentinel);
  const others = seedsOf(seeds, upstream);
  // A pool of a public book stands in front of a validating node. With none named it would
  // serve jobs on its own genesis for ever: it does not start.
  if (verdict.book !== QR_REGTEST_NAME && upstream === null) refuseUnready();
  // A developer chain's genesis time is for the developer book, which then stands in front of
  // its Sentinel node in the same way, on the wall clock.
  if (regtestGenesis !== null && (verdict.book !== QR_REGTEST_NAME || upstream === null || devClock !== null)) refuseUnready();
  const mainnet = verdict.book === QR_NETWORKS.mainnet.name;
  const opened = verdict.book === QR_REGTEST_NAME
    ? (regtestGenesis !== null ? openRegtest(regtestGenesis, verifyDir) : devClock === null ? devNode({ keepProofs: true }) : devNode({ clock: devClock, keepProofs: true }))
    : mainnet
      ? openMainnet(verifyDir, { onDisk: true, seeds: others })
      : null;
  if (opened === null) refuseUnready();
  const { node, clock } = opened;
  const madeDir = opened.madeDir ?? null;
  // Ends the checks of proofs that run beside the thread (a developer node has none).
  const endChecks = opened.endChecks ?? (() => {});
  const proofRuns = opened.proofRuns ?? (() => null);
  // Where the shares held at a stop are kept for the next start (shear_kept.js): the folder
  // named, or mainnet's work folder, beside its chain, when that is one that stays.
  const keptIn = typeof keptDir === 'string' && keptDir !== '' ? keptDir : (mainnet && madeDir === null && typeof opened.workDir === 'string' ? opened.workDir : null);
  // The link to the Sentinel node: the pool's node dials it, and has no peer port of its own.
  let peers = null;
  let redial = null;
  let chase = null;
  let closed = false;
  // (Set by the take-up of kept shares below, for the link's own events.)
  let keptRetell = null;
  if (upstream !== null) {
    const upKey = `${upstream.host}:${upstream.port}`;
    // Each one that is not connected is dialled (a dial under way is not made twice: QPeers.connect).
    const dial = () => {
      if (closed) return;
      const up = new Set(peers.list().map((p) => p.key));
      if (!up.has(upKey)) peers.connect(upstream.host, upstream.port).catch(() => null);
      for (const p of others) if (!up.has(`${p.host}:${p.port}`)) peers.connect(p.host, p.port, { stem: false }).catch(() => null);
    };
    // At start, and when a link that opened goes: the node is dialled at doubling waits from
    // SENTINEL_CHASE_MS while they fit in the round, then at the round alone. A dial that fails
    // starts no chase of its own, so a port that will not take the pool is dialled no more
    // often than that.
    const chaseUp = (waitMs) => {
      if (closed || chase !== null) return;
      chase = setTimeout(() => {
        chase = null;
        if (closed || peers.list().some((p) => p.key === upKey)) return;
        peers.connect(upstream.host, upstream.port).catch(() => null);
        if (waitMs * 2 <= redialMs) chaseUp(waitMs * 2);
      }, waitMs);
      chase.unref?.();
    };
    // A link that opened (the node took the pool's greeting) and then went is dialled again at
    // once; one that never opened (nothing on the port, or something that hangs up at once)
    // only at the chase waits, so the pool never dials a port that will not take it as fast
    // as it can. And a node whose link goes within a round of its opening (one
    // that greets and then faults, or hangs up, each time) is not dialled at once: the wait
    // doubles with each such loss, from SENTINEL_CHASE_MS up to the round, so it is dialled at
    // the round's pace in the end, as a port that will not take the pool is.
    let opened = false;
    let openedAt = -Infinity;
    let lostSoon = 0;
    peers = new QPeers({
      node,
      // The pool's own node above it, on this machine, is not held off (crypto/qr/peer.js
      // unheld). A node above on another machine, and every seed, is held as any peer is.
      unheld: peerOnThisMachine(upstream.host) ? [upKey] : [],
      // While that node is linked the pool's node takes blocks from it alone: what a seed
      // names or gives changes nothing of the chain the pool gives work on (crypto/qr/peer.js
      // nodeAbove).
      nodeAbove: upKey,
      // No proof is waited for on the pool's thread where the node has the way beside it: a
      // payment a block names, and a block in short form that holds a payment the node lacks
      // (crypto/qr/peer.js allBeside).
      allBeside: true,
      onEvent: (e) => {
        if (!e || e.key !== upKey || closed) return;
        if (e.type === 'peer') {
          opened = true;
          openedAt = performance.now();
        }
        if (e.type !== 'closed' || !opened) return;
        opened = false;
        keptRetell?.();
        const now = performance.now();
        // (By how long the link lasted: one that held for a round was a node at work, and its
        // loss is the first again. A wait that grew is not begun anew by the round coming round.)
        const short = now - openedAt < Math.max(redialMs, SENTINEL_CHASE_MS);
        const nth = short ? lostSoon : 0;
        lostSoon = short ? lostSoon + 1 : 0;
        if (chase !== null) clearTimeout(chase);
        chase = null;
        if (nth === 0) {
          // (Out of the peer layer's own handling of the close.)
          setImmediate(() => {
            if (!closed) peers.connect(upstream.host, upstream.port).catch(() => null);
          });
          // A first loss starts the chase again from its first wait.
          chaseUp(Math.min(SENTINEL_CHASE_MS, redialMs));
        } else {
          chaseUp(Math.min(SENTINEL_CHASE_MS * 2 ** Math.min(nth, 20), redialMs));
        }
      },
    });
    dial();
    chaseUp(Math.min(SENTINEL_CHASE_MS, redialMs));
    redial = setInterval(dial, redialMs);
    redial.unref?.();
  }
  // With a Sentinel node named, the pool gives work only while it has that node and its own
  // chain is not behind what the node has told it: not lower, and not of less work. A branch
  // of the same height can hold more work, and a job on the tip the node has left is lost work.
  // (The linked Sentinel node's row among the node's peers, or undefined with the link gone;
  // and whether a row names more than the pool's node holds. One reading for the three below.)
  const upRow = () => peers.list().find((p) => p.key === `${upstream.host}:${upstream.port}`);
  const more = (own) => !(own.height <= node.height && own.work <= node.work);
  const ready = () => {
    if (peers === null) return true;
    const own = upRow();
    return own !== undefined && !more(own);
  };
  // Whether it may give none only because it is behind that node, linked, by HOLD_BLOCKS blocks
  // at most (or on a branch of less work at the node's height): it is most likely checking what
  // the node has named, and a login is held for the job that follows (shear_login.js, behind). A
  // pool further behind is catching up, which takes longer than a login is held.
  const behind = () => namedMore() && upRow().height - node.height <= HOLD_BLOCKS;
  // Whether the linked Sentinel node has named more than the pool's node holds: a block above
  // the pool's tip, or more work. Not so with the link gone, whatever was named before.
  const namedMore = () => {
    if (peers === null) return false;
    const own = upRow();
    return own !== undefined && more(own);
  };
  // The node peers at the node's own tip: links of its peer layer (a pool has the one to its
  // Sentinel node), never miner connections. A peer is at the tip when it named it, and also
  // when the pool's node gave it the block: a block that is given is not answered, so a pool
  // that finds the blocks itself would else read every node as one block behind (peer.js,
  // givenTip). A peer whose own word is of a longer chain or of more work is not at this tip.
  const nodesOnline = () => {
    if (peers === null) return 0;
    const given = new Set(peers.givenTip());
    return peers.list().filter((p) => (p.height === node.height && p.work === node.work) || (given.has(p.key) && p.height <= node.height && p.work <= node.work)).length;
  };
  // The public supply figures are read over the stats service: a pool without it keeps none.
  // The replay behind them runs on a thread of its own, which builds the network as this one
  // did; its verifier works in a folder of its own, beside this thread's.
  let supply = null;
  let desk = null;
  const supplySpec = () => {
    if (verdict.book === QR_REGTEST_NAME && regtestGenesis === null) return { kind: 'regtest', genesisTimeMs: node.network.genesis.timeMs };
    const base = typeof verifyDir === 'string' && verifyDir !== '' ? verifyDir : (process.env.SHEAR_VERIFY_DIR || madeDir || '');
    let own = null;
    if (base !== '') own = ownFolder(join(base, 'supply'));
    if (verdict.book === QR_REGTEST_NAME) return { kind: 'regtest-chain', regtestGenesis, verifyDir: own };
    return { kind: 'mainnet', verifyDir: own };
  };
  const say = (line) => {
    if (typeof log !== 'function') return;
    try {
      log(line);
    } catch {
      // (A log that cannot be written stops nothing.)
    }
  };
  // The pool stays with its linked Sentinel node whatever its seeds name. It says when a seed
  // names a height more than HOLD_BLOCKS above where that node is: once when it begins
  // (`blocks`: how many), and while a linked seed is still that far above, again each
  // seedsAgainMs with the count as it is then (a seed's height is its own word: a line written
  // once must not be the last word on a standstill that comes later). It says once that it is
  // over (`blocks` 0): when no linked seed is that far above AND the Sentinel node has named a
  // higher block than it did when a seed was last seen so. A seed's link going, a seed naming
  // less, a block the pool finds: none of these is an end, for the node may stand where it
  // stood. No address and no id is in the line.
  let seedsAhead = false;
  let seedsSaidAt = 0;
  // (The height the Sentinel node named when a seed was last seen that far above it.)
  let seedsNodeAt = 0;
  const seedsWatch = () => {
    if (closed || peers === null) return;
    const own = upRow();
    // (With the link gone nothing is judged: the line is about a node that is linked.)
    if (own === undefined) return;
    const seeds = peers.list().filter((p) => p.key !== own.key);
    // Where the Sentinel node is. Before the line is said: its own word, or the pool's height
    // where that is higher (a block the pool gave it is not answered, so its word is then of
    // an older block). Once it is said, its own word alone counts: not a block the pool finds.
    const at = seedsAhead ? own.height : Math.max(own.height, node.height);
    const most = Math.max(0, ...seeds.map((p) => p.height - at));
    if (most > HOLD_BLOCKS) {
      seedsNodeAt = own.height;
      if (seedsAhead && performance.now() - seedsSaidAt < seedsAgainMs) return;
      seedsAhead = true;
      seedsSaidAt = performance.now();
      say({ event: 'seeds_ahead', blocks: most });
      return;
    }
    if (!seedsAhead || own.height <= seedsNodeAt) return;
    seedsAhead = false;
    say({ event: 'seeds_ahead', blocks: 0 });
  };
  const seedsTimer = others.length > 0 ? setInterval(seedsWatch, redialMs) : null;
  seedsTimer?.unref?.();
  let stats = null;
  let saving = null;
  let unsavedSaid = false;
  const saveStats = () => {
    if (stats === null) return;
    const ok = stats.save();
    // Said once, and again only after a write went through and another failed.
    if (!ok && !unsavedSaid) say({ event: 'stats_unsaved' });
    unsavedSaid = !ok;
  };
  // The shares kept at the last stop (shear_kept.js) are taken into the open again, as they
  // were, and every node the pool is linked to is told of them as of any share in the open
  // (crypto/qr/peer.js openShare): the next block the pool puts together holds them, and so
  // does the next block of any other miner. One that is stale by now, or in a block already,
  // is refused as any such share is. Not before the pool is level with its node above: until
  // then its own node (which keeps no share on disk) may not know a share's parent, and no
  // node could be told. One share a turn: each is hashed again, about a quarter of a second
  // with the real hash, and miners are served between two of them. The file stays until the
  // last is taken up, and a pool stopped before that keeps what is left again.
  let keptBack = [];
  let keptTimer = null;
  if (keptIn !== null) {
    const was = readKeptShares(keptIn);
    if (was.fault !== null) say({ event: 'kept_shares_unread', reason: was.fault });
    // (A file set aside at a start before: read now, still not to be opened, or no list of shares.)
    if (was.aside !== undefined) say({ event: 'kept_shares_aside', state: was.aside });
    keptBack = was.shares;
    const kept = keptBack.length;
    let taken = 0;
    // No verdict: what the node's own rules call none (crypto/qr/verdict.js: the pool's own hash
    // or verifier failed, or the share's time is ahead of this machine's clock), or a node that
    // takes nothing just now.
    const later = (reason) => noVerdict(reason) || /^(node_halted|node_fault|closed)/.test(reason);
    // For how long the opening of a share has been tried and has thrown, since its last answer,
    // and when it last threw. A throw is the node's own fault or a thing it cannot read at all,
    // and tells nothing of the share: it stays in the list and is tried again until it has been
    // tried for [keptFaultMs]; what still throws then is left.
    const threw = new Map();
    const takeOne = (share) => {
      try {
        const r = peers !== null
          ? peers.openShare(share)
          : (typeof node.keeping === 'function' ? node.keeping(() => node.submitShare(share), (x) => x?.ok === true) : node.submitShare(share));
        // (An answer ends a run of throws: the next throw is the first of a new one.)
        threw.delete(share);
        if (r?.ok === true) return 'taken';
        return later(String(r?.reason ?? '')) ? 'later' : 'not';
      } catch {
        const now = performance.now();
        const was = threw.get(share);
        if (was === undefined) {
          threw.set(share, { last: now, tried: 0 });
          return keptFaultMs > 0 ? 'later' : 'not';
        }
        // (No more than the longest wait between two tries is counted for one: a longer time
        // than that the pool was not level, or was going through a long list, and tried nothing.)
        was.tried += Math.min(now - was.last, KEPT_LATER_MOST_MS);
        was.last = now;
        return was.tried < keptFaultMs ? 'later' : 'not';
      }
    };
    // The pace a node reads shares at (crypto/qr/peer.js heldPace, as at a stop): so many at
    // once, then one in so many ms. Told faster, a node keeps only so many unread and drops
    // the rest, and a share only this pool has would be told to no one.
    const pace = peers !== null && typeof peers.heldPace === 'function' ? peers.heldPace() : { first: Infinity, everyMs: 0 };
    let told = 0;
    let tries = 0;
    let said = false;
    // The shares taken into the open, for as long as the file is there: should the link to the
    // node above go before then, it is told of them again (it may not have read them all).
    let open = [];
    const done = () => {
      // (The file goes a while after the last was taken up: the peers are told of a share in
      // the open some seconds after it is opened, and a pool killed in between reads it again.)
      keptTimer = setTimeout(() => {
        keptTimer = null;
        if (closed) return;
        dropKeptShares(keptIn);
        open = [];
        keptRetell = null;
      }, keptDropMs);
      keptTimer.unref?.();
      if (!said) say({ event: 'kept_shares_taken', kept, taken });
      said = true;
    };
    let at = 0;
    const again = () => {
      keptTimer = null;
      if (closed) return;
      if (!ready()) {
        keptTimer = setTimeout(again, KEPT_AGAIN_MS);
        keptTimer.unref?.();
        return;
      }
      if (at >= keptBack.length) {
        // Once through. What got no verdict is gone through again until it has one: a share
        // that waits too long is stale, and that is a verdict. (As the miner port asks again
        // for as long as the pool's hash fails.)
        if (keptBack.length === 0) return done();
        tries += 1;
        at = 0;
        keptTimer = setTimeout(again, Math.min(KEPT_LATER_MS * tries, KEPT_LATER_MOST_MS));
        keptTimer.unref?.();
        return;
      }
      const share = keptBack[at];
      const how = takeOne(share);
      if (how === 'taken') taken += 1;
      if (how === 'later') at += 1;
      else {
        keptBack = keptBack.filter((x) => x !== share);
        if (how === 'taken' || retold.has(share)) open.push(share);
      }
      told += 1;
      keptTimer = setTimeout(again, told < pace.first ? 0 : pace.everyMs);
      keptTimer.unref?.();
    };
    // The link to the node above went while the file is still there: every share opened so far
    // goes through the list once more (openShare tells a peer that lacks it of a share that is
    // in the open here already), at the same pace, and the file's wait begins anew after it.
    const retold = new WeakSet();
    keptRetell = () => {
      if (closed || open.length === 0) return;
      for (const share of open) retold.add(share);
      // (After those not yet taken up: no node has those.)
      keptBack = [...keptBack, ...open];
      open = [];
      told = 0;
      if (keptTimer !== null) clearTimeout(keptTimer);
      keptTimer = setTimeout(again, KEPT_AGAIN_MS);
      keptTimer.unref?.();
    };
    if (kept > 0) {
      keptTimer = setTimeout(again, 0);
      keptTimer.unref?.();
    }
  }
  const shut = async () => {
    closed = true;
    if (saving !== null) clearTimeout(saving);
    if (keptTimer !== null) clearTimeout(keptTimer);
    saveStats();
    if (redial !== null) clearInterval(redial);
    if (seedsTimer !== null) clearInterval(seedsTimer);
    if (chase !== null) clearTimeout(chase);
    // What the pool holds of its miners' shares and no block holds yet is kept for the next
    // start: what is in the open at its node, what it holds alone (on its stem), and what was
    // kept before and not taken up yet. Once now, before anything is told, so that a stop cut
    // short (the service's stop time, a power cut) has them; and once after.
    const head = (x) => Buffer.from(x.header).toString('hex');
    const each = (lists) => {
      const have = new Set();
      return lists.flat().filter((x) => {
        const h = head(x);
        if (have.has(h)) return false;
        have.add(h);
        return true;
      });
    };
    const keep = (list) => {
      if (keptIn === null) return null;
      try {
        return keepShares(keptIn, list);
      } catch {
        return null;
      }
    };
    // (What no node was sent goes first in the file: the next start tells its node of those
    // before the others, which the node has. Each part in an order drawn anew.)
    const mixed = (list) => {
      const out = [...list];
      for (let i = out.length - 1; i > 0; i--) {
        const j = randomInt(i + 1);
        [out[i], out[j]] = [out[j], out[i]];
      }
      return out;
    };
    const alone = peers === null ? [] : [...peers.stem.values()].filter((s) => s.own && s.kind === 'share').map((s) => s.wire);
    const before = each([mixed(alone), mixed(keptBack), mixed(node.shares.all())]);
    const first = before.length > 0 ? keep(before) : 0;
    // (The supply thread and the fee desk are closed after that first write, and a fault of
    // either stops neither the keeping nor the telling: it ends the stop, once all is kept.)
    let stopFault = null;
    try {
      if (supply !== null) await supply.close();
    } catch (e) {
      stopFault = e;
    }
    try {
      if (desk !== null) desk.close();
    } catch (e) {
      stopFault ??= e;
    }
    // The shares the pool still holds alone are opened and its node is sent them, before the
    // links go (crypto/qr/peer.js close, openHeld: T-1).
    let unsent = [];
    let toldFault = false;
    if (peers !== null) {
      let told = null;
      try {
        told = await peers.close({ openHeld: true, mostMs: stopHeldMs });
      } catch {
        // (The telling failed: what was held alone is not known any more, and the file written
        // before the telling is what is kept.)
        toldFault = true;
      }
      unsent = told?.unsent ?? [];
      if (told && told.held > 0) say({ event: 'held_at_stop', held: told.held, sent: told.sent, refused: told.refused, unsent: unsent.length });
    }
    const after = each([mixed(unsent), mixed(keptBack), mixed(node.shares.all())]);
    // (A folder to keep them in was named and nothing could be written to it.)
    let unkept = false;
    if (toldFault) {
      if (first !== null && first > 0) say({ event: 'shares_kept', count: first });
      else if (before.length > 0) {
        say({ event: 'shares_unkept', count: before.length });
        unkept = keptIn !== null;
      }
    } else if (keptIn !== null) {
      // (With nothing left to keep, a file written before the telling goes: its shares are in a block.)
      if (after.length === 0) dropKeptShares(keptIn);
      const second = after.length > 0 ? keep(after) : 0;
      if (second !== null && second > 0) say({ event: 'shares_kept', count: second });
      // (The second write failed: the first, of the same shares or more, is what is kept.)
      else if (second === null && first !== null && first > 0) say({ event: 'shares_kept', count: first });
      else if (second === null) {
        say({ event: 'shares_unkept', count: after.length });
        unkept = true;
      }
    } else if (after.length > 0) say({ event: 'shares_unkept', count: after.length });
    // (The checks of proofs that still run beside the thread are given up: after the links are
    // closed, before the chain is, as a Sentinel node stops. The pool waits until their
    // verifier processes have gone and their work files with them.)
    await endChecks();
    node.close();
    if (madeDir !== null) rmSync(madeDir, { recursive: true, force: true });
    if (stopFault !== null) throw stopFault;
    // (Such a stop ends as one where a part failed: the pool process exits 1. A pool with no
    // folder that stays was to keep none, and ends clean.)
    if (unkept) throw new Error('shares_unkept');
  };
  // A start that is refused closes what it opened by the same stop. The refusal's own word is
  // what the start ends with (a refused setting exits 2 and the pool is left stopped): a fault
  // of the stop does not take its place. (Shares that could not be written are in the log by
  // then; a part that failed to close is said nowhere, and the process ends at once.)
  const shutRefused = () => shut().catch(() => null);
  desk = openShearShares({
    node, dir, peers, onRefused: (b) => say({ event: 'block_refused', ...b }), onFault: () => say({ event: 'fee_unsaved' }),
    // (With a Sentinel node above only: a pool alone has no block named to it. And only while
    // that node has named more than the pool holds: level with it, the Sentinel node takes the
    // worker's block.)
    checking: peers === null ? null : () => namedMore() && peers.checkingAhead(),
    onAside: (count) => say({ event: 'block_set_aside', count }),
  });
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
      await shutRefused();
      const err = new Error(trial.reason || 'fee_refused');
      err.code = trial.reason || 'fee_refused';
      throw err;
    }
    desk.dropFee(trial.poolCommitment);
    feeDesk = { open: () => desk.openFee({ tag: fee.tag, feeBps: fee.feeBps }), drop: (c) => desk.dropFee(c) };
  }
  // What the pool has seen of each worker name. Its times are the wall clock's: they are
  // for one who reads them, not for the chain.
  // A pool with a folder for them keeps the counts from one run to the next (COS-81).
  if (statsDir !== null) {
    try {
      openFeeFolder(statsDir);
    } catch {
      await shutRefused();
      const err = new Error('stats_folder');
      err.code = 'stats_folder';
      throw err;
    }
    stats = openShearStats({ now: statsNow, file: join(statsDir, STATS_FILE), chain: node.genesis.id.toString('hex') });
    // A file of the pool before, with worker names in it, is written again without them as it
    // is opened (shear_stats.js). Where that could not be done the pool says so, once: the names
    // go at the first save after a share.
    if (stats.fileFault !== null) say({ event: 'stats_file', state: stats.fileFault });
    if (!stats.unnamed && stats.fileFault !== 'unread') say({ event: 'stats_names_unwritten' });
    // At each start of a period of statsSaveMs on the counts' clock (each minute's start). A
    // timer that fires a hair before it (the two clocks differ) waits for it, once.
    const left = () => {
      const off = Number(statsNow()) % statsSaveMs;
      return Number.isFinite(off) && off >= 0 ? statsSaveMs - off : statsSaveMs;
    };
    const saveAt = (wait, early) => {
      saving = setTimeout(() => {
        if (closed) return;
        const due = left();
        if (!early && due < statsSaveMs / 2) {
          saveAt(Math.max(1, due), true);
          return;
        }
        saveStats();
        // (A clock that did not reach the minute's start waits for the next one.)
        const next = left();
        saveAt(Math.max(1, next < statsSaveMs / 2 ? next + statsSaveMs : next), false);
      }, wait);
      saving.unref?.();
    };
    saveAt(Math.max(1, left()), false);
  } else {
    stats = openShearStats({ now: statsNow });
  }
  // The pickup boxes (shear_box.js) are read and written over the stats service: a pool
  // without that service keeps none, and gives out no token for one.
  const box = statsListen !== null ? openShearBox({ now: statsNow }) : null;
  let stratum;
  try {
    stratum = await startStratum({
      node,
      book: verdict.book,
      host,
      port,
      admit: (share) => desk.admit(share),
      ready,
      behind,
      stats,
      box,
      fee: feeDesk,
      proxy,
      onHashFault: () => say({ event: 'hash_fault' }),
      // The node's own peers, their answers and the stats service take the same thread: the
      // port's checking time is less by all of it, its miners keeping their half.
      busyMs: threadBusyMs,
      // The look ahead hashes on the threads the supply replay's steps hash on: not while one
      // is on its way (a share's own hash takes no such turn). The hashes the pool's node makes
      // there for the blocks it takes are not waited for so: a check can wait for one batch of
      // them.
      aheadNow: () => supply === null || !supply.stepping,
    });
  } catch (err) {
    await shutRefused();
    throw err;
  }
  let statsHttp = null;
  if (statsListen !== null) {
    try {
      const at = statsListen && typeof statsListen === 'object' ? statsListen : {};
      supply = openShearSupply({ node, ready, spec: supplySpec(), onFault: () => say({ event: 'supply_unstarted' }) });
      statsHttp = await startStatsHttp({ stats, node, book: verdict.book, host: at.host, port: at.port, publicHost, feeBps: fee === null ? 0 : fee.feeBps, box, nodesOnline, supply });
    } catch (err) {
      await stratum.close();
      await shutRefused();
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
    // The verifier processes started so far, { thread, beside, ahead } (checksOf), or null for
    // a developer node, which has no verifier program.
    get proofRuns() {
      return proofRuns();
    },
    // The fee every job of this pool names, or none.
    fee: fee === null ? null : { feeBps: fee.feeBps },
    stats,
    box,
    supply,
    statsPort: statsHttp === null ? null : statsHttp.port,
    ...stratum,
    // The port's counts, read as they are now (the spread above copied each once, as it was
    // when the pool began).
    get addressCount() {
      return stratum.addressCount;
    },
    get workSums() {
      return stratum.workSums;
    },
    get held() {
      return stratum.held;
    },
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
