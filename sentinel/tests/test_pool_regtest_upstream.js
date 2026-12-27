// A pool of the developer book (shear-regtest-q1) in front of a Sentinel node of a real developer
// chain: the node opened as an operator opens it (its built proof verifier and ShearHash, on the
// genesis time its --regtest-genesis names), with blocks on it. Given that node and the chain's
// genesis time (regtestGenesis; the process reads it as SHEAR_REGTEST_GENESIS), the pool opens a
// node of that chain as the pool of a public book does: the built verifier, ShearHash, the wall
// clock. It comes level with the Sentinel node, counts it online at its tip, and gives a worker a
// job on that tip. A developer-book pool with no genesis time named stays the developer node (the
// other pool tests run on it).
//
// (This file is beside the Sentinel's tests and not in pool/tests: it starts a Sentinel node, and
// the pool's own tree, pool/tree/make_tree.py, holds no Sentinel. The launch gate's end-to-end
// test starts the pool process this way too, tests/launch_gate/launch_gate_e2e.test.js.)
//
// Needs the built natives, the proof verifier (SHEAR_QR_VERIFIER, else QUILL_BINIUS_BIN) and a work
// folder (QUILL_WORK_DIR), as the Sentinel's own tests. A run without them fails; it does not skip.
// The blocks are mined here with the builder kit at the developer chain's lowest target: a few
// dozen ShearHash light hashes in all, no dataset.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { QR_NETWORKS, QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { ASERT_HALFLIFE_MS } from '../../crypto/qr/difficulty.js';
import { honestNodeMiner, walletKeys } from '../../crypto/qr/tx_build.js';
import { sentinelConfig } from '../src/config.js';
import { startSentinel } from '../src/sentinel.js';
import { startShearPool } from '../../pool/src/shear_boot.js';
import { startPoolProcess } from '../../pool/src/main.js';

const BIN = process.env.SHEAR_QR_VERIFIER || process.env.QUILL_BINIUS_BIN || '';
const WORK = process.env.QUILL_WORK_DIR || '';
const HOUR = 3_600_000;
// The chain began twelve hours ago: its first block comes late and its target falls to the lowest.
const GENESIS = new Date(Date.now() - 12 * HOUR).toISOString().slice(0, 19) + 'Z';
const BLOCKS = 3;

let work = null;
let up = null;
test.before(async () => {
  assert.ok(BIN, 'SHEAR_QR_VERIFIER or QUILL_BINIUS_BIN must name the proof verifier program');
  assert.ok(WORK, 'QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  work = mkdtempSync(join(WORK, 'pool-regtest-upstream-'));
  const config = sentinelConfig([
    '--network', 'regtest', '--regtest-genesis', GENESIS, '--verifier', BIN, '--datadir', join(work, 'sentinel'),
    '--listen', '127.0.0.1:0', '--no-wallet-service', '--no-miner-service', '--own-peer', '127.0.0.1',
  ], { env: {} });
  const lines = [];
  up = await startSentinel(config, { log: (l) => lines.push(l) });
  up.lines = lines;
  // Blocks of the chain, made with the builder kit and taken by the Sentinel node itself.
  const miner = honestNodeMiner({ node: up.node, keys: walletKeys() });
  miner.mine({ timeMs: up.node.tip.timeMs + 2n * ASERT_HALFLIFE_MS + 90_000n });
  while (up.node.height < BLOCKS) miner.mine();
});
test.after(async () => {
  await up?.stop();
  if (work !== null) rmSync(work, { recursive: true, force: true });
});

const verifyDir = (name) => {
  const d = join(work, name);
  mkdirSync(d, { recursive: true, mode: 0o700 });
  return d;
};

async function until(what, check, ms = 120_000) {
  const end = Date.now() + ms;
  for (;;) {
    const r = await check();
    if (r) return r;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((done) => { setTimeout(done, 50); });
  }
}

// One worker login: the first line the pool answers.
function login(port) {
  return new Promise((resolve) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    let buf = '';
    const finish = (out) => {
      sock.removeAllListeners();
      sock.destroy();
      resolve(out);
    };
    sock.setTimeout(8000);
    sock.on('timeout', () => finish({ timeout: true, buf }));
    sock.on('error', (err) => finish({ error: err.code || 'error', buf }));
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      if (buf.includes('\n')) finish(JSON.parse(buf.slice(0, buf.indexOf('\n'))));
    });
    sock.on('close', () => finish({ closed: true, buf }));
    sock.on('connect', () => sock.write('{"worker":"rig-regtest"}\n'));
  });
}

async function mempoolOf(statsPort) {
  const res = await fetch(`http://127.0.0.1:${statsPort}/api/mempool`, { signal: AbortSignal.timeout(5000) });
  return res.json();
}

// The pool level with the Sentinel node: the same tip, counted online, a job on it.
async function levelWithUp(live, statsPort) {
  const H = up.node.height;
  assert.ok(H >= BLOCKS, `the Sentinel node is at block ${H}`);
  const tip = up.node.tip.id.toString('hex');
  await until(`the pool level with the Sentinel node at block ${H}`, () => live.ready() && live.node.height === H);
  assert.equal(live.node.tip.id.toString('hex'), tip, 'the pool\'s tip is the Sentinel node\'s');
  assert.equal(live.clock, null, 'the pool\'s node is on the wall clock, not a developer clock');
  const now = live.node.now();
  assert.equal(typeof now, 'bigint');
  assert.ok(now - BigInt(Date.now()) < 1000n && BigInt(Date.now()) - now < 1000n, 'it is the wall clock');
  let m = null;
  await until('the pool counting its Sentinel node online at its tip', async () => {
    m = await mempoolOf(statsPort);
    return m.nodesOnline === 1;
  }, 30_000).catch(() => null);
  assert.deepEqual(m, { ok: true, pending: 0, tip: H, nodesOnline: 1 });
  const said = await login(live.port);
  assert.equal(said.ok, true, `the worker is given a job, not ${JSON.stringify(said)}`);
  assert.equal(said.book, QR_REGTEST_NAME);
  assert.equal(said.job.prev, tip, 'the job is on the Sentinel node\'s tip');
  assert.equal(said.job.hash, undefined, 'the job is for ShearHash, not the developer stand-in');
  // The public supply figures: the replay's own thread builds this chain too (shear_supply_worker.js,
  // kind regtest-chain) and checks it to the tip.
  let c = null;
  await until('the supply replay at the tip', async () => {
    const res = await fetch(`http://127.0.0.1:${statsPort}/api/explorer/circulation`, { signal: AbortSignal.timeout(5000) });
    c = await res.json();
    return c.height === H && c.status !== 'pending';
  }, 120_000).catch(() => null);
  assert.equal(c?.status, 'verified', `the supply figures: ${JSON.stringify(c)}`);
  assert.equal(c.network, QR_REGTEST_NAME);
  assert.equal(c.tip, tip);
  assert.deepEqual(c.proofsUnchecked, []);
}

test('a developer-book pool given its Sentinel node and the chain\'s genesis time follows that chain and gives work on its tip', async () => {
  const live = await startShearPool({
    book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, regtestGenesis: GENESIS,
    verifyDir: verifyDir('pool-a-verify'), stats: { host: '127.0.0.1', port: 0 },
  });
  try {
    await levelWithUp(live, live.statsPort);
  } finally {
    await live.close();
  }
});

// A loopback port free now (the stats service takes no port 0 from the environment).
const freePort = () => new Promise((done, failed) => {
  const s = net.createServer();
  s.once('error', failed);
  s.listen(0, '127.0.0.1', () => {
    const { port } = s.address();
    s.close(() => done(port));
  });
});

test('the pool process reads the genesis time as SHEAR_REGTEST_GENESIS', async () => {
  const statsPort = await freePort();
  const env = {
    SHEAR_NETWORK: QR_REGTEST_NAME, SHEAR_SENTINEL: `127.0.0.1:${up.port}`, SHEAR_REGTEST_GENESIS: GENESIS, SHEAR_STRATUM: '0',
    SHEAR_STATS: `127.0.0.1:${statsPort}`, SHEAR_QR_VERIFIER: BIN, SHEAR_VERIFY_DIR: verifyDir('pool-b-verify'),
  };
  const before = Object.fromEntries(Object.keys(env).map((k) => [k, process.env[k]]));
  Object.assign(process.env, env);
  let live;
  try {
    live = await startPoolProcess();
  } finally {
    for (const [k, v] of Object.entries(before)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  }
  try {
    assert.equal(live.statsPort, statsPort);
    await levelWithUp(live, statsPort);
  } finally {
    await live.close();
  }
});

// A start that cannot be what it says is refused, and a pool that started anyway is closed.
async function refused(opts) {
  let live = null;
  try {
    live = await startShearPool(opts);
  } catch (e) {
    return e.code;
  }
  await live.close();
  return 'started';
}

test('a genesis time is for the developer book, in front of its Sentinel node, on the wall clock', async () => {
  const sentinel = { host: '127.0.0.1', port: up.port };
  const vd = verifyDir('pool-c-verify');
  // No Sentinel node: it would serve jobs on a chain of its own.
  assert.equal(await refused({ book: QR_REGTEST_NAME, regtestGenesis: GENESIS, verifyDir: vd }), 'book_unready');
  // Not a genesis time.
  for (const bad of ['', '2026-12-20', '2026-12-20T00:00:00', 'tomorrow']) {
    assert.equal(await refused({ book: QR_REGTEST_NAME, sentinel, regtestGenesis: bad, verifyDir: vd }), 'book_unready', JSON.stringify(bad));
  }
  // A developer clock with it: the chain's node reads the wall clock.
  assert.equal(await refused({ book: QR_REGTEST_NAME, sentinel, regtestGenesis: GENESIS, clock: { ms: 0n }, verifyDir: vd }), 'book_unready');
  // Mainnet takes none (as the Sentinel takes --regtest-genesis on regtest only).
  assert.equal(await refused({ book: QR_NETWORKS.mainnet.name, sentinel, regtestGenesis: GENESIS, verifyDir: vd }), 'book_unready');
});

test('a developer-book pool with no genesis time and no Sentinel node named is the developer node', async () => {
  const plain = await startShearPool({ book: QR_REGTEST_NAME });
  try {
    assert.notEqual(plain.clock, null, 'the developer node and its clock');
  } finally {
    await plain.close();
  }
});
