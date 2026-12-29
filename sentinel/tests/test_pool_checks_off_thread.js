// A pool in front of its Sentinel node goes on with its work while the proof of a payment is
// checked: the totals are answered meanwhile, and a worker is given a job (while the pool is
// a block behind its Sentinel node, a worker that logs in is held for the job of that block,
// pool/tests/shear_login_hold.test.js, and so is answered when the check ends). The pool is started by its own start (startShearPool), on a developer chain
// its Sentinel node runs, as test_pool_regtest_upstream.js starts it.
//
// A payment's proof that is refused, and a payment's check that fails, leave the thread free as
// well; a verdict is remembered, so a block that holds a payment checked before has only its
// other proofs checked; and a pool stopped in the middle of a check leaves no verifier and no
// work file behind.
//
// The proof verifier here is a stand-in program that passes every proof, and can be made to take
// its time over one, to refuse it or to fail: how long a real check takes is not what is tested,
// only that the pool does not wait for it. Both nodes are given it, so the payments need no
// prover. (This file is beside the Sentinel's tests and not in pool/tests: it starts a Sentinel
// node.)
//
// Needs the built natives and a work folder (QUILL_WORK_DIR), as the Sentinel's own tests, and
// /bin/sh, which runs the stand-in: it does not run on Windows. A run without them fails; it
// does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { ASERT_HALFLIFE_MS } from '../../crypto/qr/difficulty.js';
import { blockWork, meetsWork, shareFloorTier } from '../../crypto/qr/share_dag.js';
import { honestNodeMiner, honestQClaim, honestQTx, walletKeys } from '../../crypto/qr/tx_build.js';
import { REFERENCE_CLAIM_PROOF_BYTES, REFERENCE_SPEND_PROOF_BYTES, devNode, devShareHash } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { sentinelConfig } from '../src/config.js';
import { startSentinel } from '../src/sentinel.js';
import { startShearPool } from '../../pool/src/shear_boot.js';
import { makeJob } from '../../pool/src/shear_job.js';
import { FEE_SHARES_FILE, openShearShares } from '../../pool/src/shear_share.js';
import { rig } from '../../pool/tests/support/stratum_rig.js';
import { mineShearShare } from '../../sheark-miner/shear_mine.mjs';

const WORK = process.env.QUILL_WORK_DIR || '';
const HOUR = 3_600_000;
// The chain began a day ago: its first block comes late and its target falls to the lowest.
const GENESIS = new Date(Date.now() - 24 * HOUR).toISOString().slice(0, 19) + 'Z';
// How long the stand-in takes over a proof while it is told to be slow, and the longest the
// pool's one thread may stand still meanwhile.
const SLOW_S = 6;
const STILL_MS = 2000;
// The notes of Alice's the payments below spend, one each.
const NOTES = 8;

// The stand-in verifier: every proof passes. It writes a line when it starts (with the number of
// proofs, for a list of them) and when it ends, and waits SLOW_S seconds between them while a
// file named `slow` is beside it. While a file `refuse` is beside it a single proof is refused,
// and while a file `fail` is, it ends with no verdict. (A proof the pool's supply replay checks,
// in a work folder of its own, `supply`, is never refused: the public supply figures are the
// same for the whole of this file.)
// (Its wait holds none of its own output open: ended in the middle of it, the stand-in is gone at
// once, as the verifier program is, which is one process.)
function standIn(dir) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const bin = join(dir, 'verifier');
  writeFileSync(bin, `#!/bin/sh
d=$(dirname "$0")
n=""
[ "$1" = verify-block ] && n=" $(grep -o '"inputs"' "$2" | wc -l | tr -d ' ')"
echo "start $1$n" >>"$d/log"
[ -e "$d/slow" ] && { sleep ${SLOW_S} >/dev/null 2>&1 & wait $!; }
echo "end $1" >>"$d/log"
[ -e "$d/fail" ] && exit 3
case "$1" in
  verify)
    case "$2" in
      */pool-verify/supply/*) ;;
      *) [ -e "$d/refuse" ] && { echo VERIFY_REFUSED; exit 1; } ;;
    esac
    echo VERIFY_OK ;;
  verify-block) echo "BLOCK_VERIFY_OK items=\${n# } all" ;;
  *) exit 2 ;;
esac
`, { mode: 0o700 });
  const lines = () => (existsSync(join(dir, 'log')) ? readFileSync(join(dir, 'log'), 'utf8').split('\n').filter(Boolean) : []);
  const set = (name) => (on) => (on ? writeFileSync(join(dir, name), '') : rmSync(join(dir, name), { force: true }));
  return {
    bin,
    lines,
    count: (word) => lines().filter((l) => l.startsWith(word)).length,
    slow: set('slow'),
    refuse: set('refuse'),
    fail: set('fail'),
    plain: () => ['slow', 'refuse', 'fail'].forEach((name) => rmSync(join(dir, name), { force: true })),
  };
}
// A proof of the size a real one has: the stand-in passes it.
const proofOf = (bytes) => () => Buffer.alloc(bytes, 7);

let work = null;
let up = null;
let live = null;
let poolVerifier = null;
let had;
// The lines of the pool's own log.
const said = [];
// How far the clock of the pool's counts is ahead of the wall clock (counts, below).
let statsAhead = 0;
let verifyDir = null;
const alice = walletKeys();
const coins = [];
let miner = null;

async function until(what, check, ms = 120_000) {
  const end = Date.now() + ms;
  for (;;) {
    const r = await check();
    if (r) return r;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((done) => { setTimeout(done, 25); });
  }
}

// One read of the pool's stats service: what it answered and how long that took.
// (Each on a link of its own, as a site in front of the pool reads it: a link kept from an
// earlier read may be one the service is just closing, having had no request on it for its time.)
function ask(path) {
  const from = Date.now();
  return new Promise((resolve, reject) => {
    const req = http.get({ host: '127.0.0.1', port: live.statsPort, path, agent: false, timeout: 30_000 }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (part) => { body += part; });
      res.on('end', () => {
        try {
          resolve({ said: JSON.parse(body), ms: Date.now() - from });
        } catch (e) {
          reject(e);
        }
      });
      res.on('error', reject);
    });
    req.on('timeout', () => req.destroy(new Error(`no answer to ${path} in 30 s`)));
    req.on('error', reject);
  });
}
// One worker login: the first line the pool answers, and how long that took.
function login() {
  const from = Date.now();
  return new Promise((resolve) => {
    const sock = net.connect({ host: '127.0.0.1', port: live.port });
    let buf = '';
    const finish = (said) => {
      sock.removeAllListeners();
      sock.destroy();
      resolve({ said, ms: Date.now() - from });
    };
    sock.setTimeout(30_000);
    sock.on('timeout', () => finish({ timeout: true }));
    sock.on('error', (err) => finish({ error: err.code || 'error' }));
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      if (buf.includes('\n')) finish(JSON.parse(buf.slice(0, buf.indexOf('\n'))));
    });
    sock.on('close', () => finish({ closed: true }));
    sock.on('connect', () => sock.write('{"worker":"rig-off-thread"}\n'));
  });
}
// The longest this program's one thread stood still since reset(): the pool, its Sentinel node
// and this test share it.
const thread = { last: 0, worst: 0, timer: null };
thread.reset = () => { [thread.last, thread.worst] = [Date.now(), 0]; };
thread.look = () => {
  const now = Date.now();
  thread.worst = Math.max(thread.worst, now - thread.last);
  thread.last = now;
};
// The pool's totals and a worker's login, asked for one after the other until `over` holds: the
// slowest answer of each. job: every login is given a job. `syncing`: how many were told
// `pool_syncing` instead; `late`: how many answers took STILL_MS or longer.
async function served(what, over, { job = true } = {}) {
  const slowest = { stats: 0, login: 0, asked: 0, syncing: 0, late: 0 };
  await until(what, async () => {
    const totals = await ask('/api/stats');
    assert.equal(totals.said.ok, true, JSON.stringify(totals.said));
    const worker = await login();
    // (A pool that is behind its node holds the login for the job of the block it is checking;
    // one that has lost its node for a moment says so at once and gives no job.)
    assert.ok(worker.said.ok === true || (!job && worker.said.reason === 'pool_syncing'), `a worker is answered, not ${JSON.stringify(worker.said)}`);
    if (worker.said.ok !== true) slowest.syncing += 1;
    if (worker.ms >= STILL_MS) slowest.late += 1;
    slowest.stats = Math.max(slowest.stats, totals.ms);
    slowest.login = Math.max(slowest.login, worker.ms);
    slowest.asked += 1;
    if (await over()) return true;
    await new Promise((done) => { setTimeout(done, 400); });
    return false;
  });
  return slowest;
}

test.before(async () => {
  assert.ok(WORK, 'QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  work = mkdtempSync(join(WORK, 'pool-off-thread-'));
  const upVerifier = standIn(join(work, 'verifier-up'));
  poolVerifier = standIn(join(work, 'verifier-pool'));
  const config = sentinelConfig([
    '--network', 'regtest', '--regtest-genesis', GENESIS, '--verifier', upVerifier.bin, '--datadir', join(work, 'sentinel'),
    '--listen', '127.0.0.1:0', '--no-wallet-service', '--no-miner-service', '--own-peer', '127.0.0.1',
  ], { env: {} });
  up = await startSentinel(config, { log: () => {} });
  // (A payment of the Sentinel node's own is opened at once here: when a node opens what it
  // holds on its stem is not what this file is about.)
  Object.assign(up.peers.limits, { embargoMeanMs: 1, embargoMaxMs: 50, fluffMeanMs: 0 });
  // Blocks of the chain, made with the builder kit and told by the Sentinel node, and notes of
  // Alice's to pay with.
  miner = honestNodeMiner({ node: up.node, keys: alice, accept: (block) => up.peers.acceptBlock(block) });
  miner.mine({ timeMs: up.node.tip.timeMs + 2n * ASERT_HALFLIFE_MS + 90_000n });
  while (miner.credits.length < NOTES) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claims = miner.credits.splice(0, NOTES).map((share) => honestQClaim({ ledger: up.node.ledger, shares: [share], addr, fee: 1n, prove: proofOf(REFERENCE_CLAIM_PROOF_BYTES) }));
  for (const c of claims) assert.deepEqual(up.node.submitTx(c.tx), { ok: true });
  const mined = miner.mineIn(claims.map((c) => c.tx), { limit: up.node.ledger.blockBytesLimit() });
  miner.settle();
  for (const c of claims) coins.push({ keys: alice, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] });
  // The pool, started by its own start, finds its verifier as an operator names it.
  had = process.env.SHEAR_QR_VERIFIER;
  process.env.SHEAR_QR_VERIFIER = poolVerifier.bin;
  verifyDir = join(work, 'pool-verify');
  mkdirSync(verifyDir, { recursive: true, mode: 0o700 });
  live = await startShearPool({
    book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, regtestGenesis: GENESIS,
    verifyDir, stats: { host: '127.0.0.1', port: 0 }, statsNow: () => Date.now() + statsAhead, log: (line) => said.push(line),
  });
  await until('the pool level with its Sentinel node', () => live.ready() && live.node.height === up.node.height);
  // (And its public supply figures at the tip: the thread that works them out checks every proof
  // of the chain too, and is to have done so before the stand-in is made slow.)
  await until('the supply figures at the tip', async () => {
    const c = (await ask('/api/explorer/circulation')).said;
    return c.height === up.node.height && c.status === 'verified';
  });
  thread.timer = setInterval(thread.look, 20);
});
test.after(async () => {
  clearInterval(thread.timer);
  poolVerifier?.plain();
  await live?.close();
  await up?.stop();
  if (had === undefined) delete process.env.SHEAR_QR_VERIFIER;
  else process.env.SHEAR_QR_VERIFIER = had;
  if (work !== null) rmSync(work, { recursive: true, force: true });
});

const payment = (coin) => honestQTx({
  ledger: up.node.ledger, inputs: [coin], fee: 100n, prove: proofOf(REFERENCE_SPEND_PROOF_BYTES),
  outputs: [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_100n }],
}).tx;

// Not still, and no verifier waited for on the pool's thread, since the pool began.
// held: the pool was behind its Sentinel node for a block's check meanwhile. A worker that
// logged in then was held for that block's job, so its answer came when the check ended, and
// none was told `pool_syncing` and left to dial again.
function free(slowest, { held = false } = {}) {
  assert.ok(slowest.stats < STILL_MS, `the totals were answered in ${slowest.stats} ms`);
  if (held) {
    console.log(`NOTE logins while the pool was behind for a block's check: ${slowest.asked} asked, slowest ${slowest.login} ms, ${slowest.late} of ${STILL_MS} ms or more, ${slowest.syncing} told pool_syncing`);
    assert.ok(slowest.login < SLOW_S * 1000 + STILL_MS, `a worker was answered in ${slowest.login} ms`);
    assert.equal(slowest.syncing, 0, 'a worker that logged in during the block\'s check was told pool_syncing');
    assert.ok(slowest.late >= 1, 'no login waited for the block\'s job: none was held');
  } else assert.ok(slowest.login < STILL_MS, `a worker was answered in ${slowest.login} ms`);
  assert.ok(thread.worst < STILL_MS, `the thread stood still for ${thread.worst} ms`);
  assert.equal(live.proofRuns?.thread, 0, 'no proof was checked on the pool\'s own thread');
}
// The pool's counts of shares taken and of blocks found, as they are now: they are made again
// each minute, so their clock is moved a minute on.
const counts = () => {
  statsAhead += 60_000;
  const { accepted, blocks } = live.stats.pool();
  return { accepted, blocks };
};
const pending = async () => (await ask('/api/mempool')).said.pending;
const level = () => until('the pool level with its Sentinel node', () => live.ready() && live.node.height === up.node.height && live.node.tip.id.equals(up.node.tip.id));

// The Sentinel node gives the pool a payment while the pool's verifier is slow: what the pool's
// thread did until that check ended.
// (job: every worker that logs in meanwhile is given a job.)
async function given(tx, { job = false } = {}) {
  // (No check of an earlier case is still on its way: a check that failed is made again.)
  await until('the verifier at rest', () => poolVerifier.count('start') === poolVerifier.count('end'));
  const [starts, ends, beside] = [poolVerifier.count('start'), poolVerifier.count('end'), live.proofRuns.beside];
  poolVerifier.slow(true);
  const from = Date.now();
  assert.equal(up.peers.submitTx(tx).ok, true);
  thread.reset();
  // (The supply replay's checks are in the same log: the payment's own is one beside the thread.)
  await until('the pool checking the proof of the payment', () => poolVerifier.count('start') > starts && live.proofRuns.beside > beside);
  // The check has only begun when the pool's thread is next free: it did not wait for it.
  assert.equal(poolVerifier.count('end'), ends, 'the pool\'s thread stood still until the proof was checked');
  const slowest = await served('the end of that check', () => poolVerifier.count('end') === poolVerifier.count('start'), { job });
  assert.ok(slowest.asked > 1 && Date.now() - from >= SLOW_S * 1000, 'the totals were asked for all the while the proof was checked');
  return slowest;
}

test('the pool answers its totals and gives a worker a job while the proof of a payment its Sentinel node gave it is checked', async () => {
  try {
    free(await given(payment(coins[0]), { job: true }));
    assert.ok(live.proofRuns.beside >= 1, 'the proof was checked beside the thread');
  } finally {
    poolVerifier.plain();
  }
});

test('and while the proofs of blocks that come together are checked', async () => {
  const tx = payment(coins[1]);
  const before = poolVerifier.lines().length;
  const runs = live.proofRuns;
  poolVerifier.slow(true);
  try {
    assert.deepEqual(up.node.submitTx(tx), { ok: true });
    const mined = miner.mineIn([tx], { limit: up.node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, 2, 'the block holds both payments');
    thread.reset();
    const slowest = await served('the pool at the block that holds them', () => live.node.height === up.node.height && live.node.tip.id.equals(up.node.tip.id), { job: false });
    free(slowest, { held: true });
    // One list, of the one proof the pool had no verdict on; and no single check. (The single
    // checks the stand-in also wrote down are those of the thread that works out the supply
    // figures, which checks every proof of a block again in its own time.)
    assert.deepEqual(poolVerifier.lines().slice(before).filter((l) => l.startsWith('start verify-block')), ['start verify-block 1']);
    assert.deepEqual(live.proofRuns, { thread: 0, beside: runs?.beside, ahead: (runs?.ahead ?? 0) + 1 });
    assert.equal(await pending(), 0);
  } finally {
    poolVerifier.plain();
  }
});

test('and while payments are checked that a block names and the pool asked for, and when the next block holds one it has not checked yet', async () => {
  await until('the verifier at rest', () => poolVerifier.count('start') === poolVerifier.count('end'));
  const txs = [payment(coins[2]), payment(coins[3])];
  const starts = poolVerifier.count('start');
  poolVerifier.slow(true);
  try {
    // Two payments given at once: the second waits for its check while the first is checked.
    for (const tx of txs) assert.equal(up.peers.submitTx(tx).ok, true);
    await until('both in the open at the Sentinel node', () => txs.every((tx) => up.node.mempool.entries.some((e) => e.tx === tx)));
    thread.reset();
    await until('the pool checking the first', () => poolVerifier.count('start') > starts);
    // ONE block, which names both. The pool takes it and asks its Sentinel node for them.
    // (Its mining is this test's own work, on the thread the pool shares with it here: the
    // watch begins anew when it is done. The pool does nothing meanwhile, and reads the block
    // only afterwards.)
    assert.ok(thread.worst < STILL_MS, `the thread stood still for ${thread.worst} ms before the block`);
    const naming = miner.mine();
    thread.reset();
    assert.deepEqual([naming.txs.length, naming.block.next.length], [0, 2]);
    const named = await served('the pool at the block that names them', () => live.node.height === up.node.height, { job: false });
    assert.equal(named.syncing, 0, 'a worker that logged in at the block that names them was told pool_syncing');
    // And the next block, which holds both, while the pool has not checked the second.
    assert.ok(thread.worst < STILL_MS, `the thread stood still for ${thread.worst} ms at the block that names them`);
    const holding = miner.mine();
    thread.reset();
    assert.equal(holding.txs.length, 2);
    const slowest = await served('the pool at the block that holds them, and its verifier at rest', () => live.node.height === up.node.height && live.node.tip.id.equals(up.node.tip.id) && poolVerifier.count('start') === poolVerifier.count('end'), { job: false });
    free(slowest, { held: true });
    assert.equal(await pending(), 0);
  } finally {
    poolVerifier.plain();
  }
  await level();
});

test('a block a worker finds while the pool checks the block its Sentinel node named is taken as a share; one found when the pool is level is the next block', async () => {
  await until('the verifier at rest', () => poolVerifier.count('start') === poolVerifier.count('end'));
  await level();
  const tx = payment(coins[7]);
  const socks = [];
  const dirs = [];
  const has = (node, found) => node.shares.all().some((s) => Buffer.from(s.header).equals(found.header));
  const aside = () => said.filter((l) => l.event === 'block_set_aside').length;
  // A share of the worker's that is a block by the chain's own hash (the rig's own block() goes
  // by the developer book's hash, which this chain does not use).
  const blockOf = (r) => {
    const from = Date.now();
    for (;;) {
      const found = r.share();
      if (meetsWork(live.node.dag.shareHash(found.header), blockWork(r.login.job.bits))) return found;
      assert.ok(Date.now() - from < 120_000, 'no share that is a block in two minutes');
    }
  };
  // The pool's check of the payment fails for now (nobody's fault, above), so the pool has no
  // verdict on it and the worker's block can be found in its own time.
  poolVerifier.fail(true);
  try {
    // (A block names what the next holds: the first of the two the pool takes at once.)
    assert.deepEqual(up.node.submitTx(tx), { ok: true });
    assert.equal(miner.mine().txs.includes(tx), false);
    await until('the pool at the block that names the payment', () => live.ready() && live.node.height === up.node.height);
    // A worker with the job on the pool's tip, and a share of its own that is a block.
    const a = await rig(live, { name: 'rig-block', socks, dirs });
    const found = blockOf(a);
    const tip = live.node.tip.id;
    assert.equal(a.login.job.prev, tip.toString('hex'));
    assert.equal(live.ready(), true);
    // The next block holds the payment, and its check takes SLOW_S seconds.
    poolVerifier.plain();
    poolVerifier.slow(true);
    assert.ok(miner.mine().txs.includes(tx), 'the block holds the payment');
    const named = up.node.tip.id;
    // (Whichever check it waits for: the block's list, or the one of the payment it asked for
    // when the block before named it. The block is not taken yet.)
    await until('the pool checking the block its node named', () => live.ready() === false && live.peers.checkingAhead() === true, 20_000);
    assert.ok(live.node.tip.id.equals(tip));
    const before = counts();
    // The worker's block, at the height of the block being checked.
    // (Answered as any share is: taken, with the receipt this pool gives.)
    const answer = await a.send(found);
    assert.deepEqual([answer.ok, Object.keys(answer).sort()], [true, ['ok', 'receipt']]);
    assert.ok(live.node.tip.id.equals(tip), 'the pool\'s tip is not the worker\'s block');
    assert.deepEqual([said.filter((l) => l.event === 'block_set_aside'), said.filter((l) => l.event === 'block_refused').length], [[{ event: 'block_set_aside', count: 1 }], 0]);
    // The pool's counts have one share more, and no block.
    assert.deepEqual(counts(), { accepted: before.accepted + 1, blocks: before.blocks });
    // (The pool passes it to its Sentinel node on the stem, as any share: that node opens it.)
    await until('the share in the open at the Sentinel node', () => has(up.node, found), 30_000);
    // The check ends and the pool is on its node's block.
    await until('the pool level with its Sentinel node', () => live.ready() && live.node.tip.id.equals(named) && up.node.tip.id.equals(named));
    assert.deepEqual(await a.send(found), { ok: false, reason: 'share_seen' });
  } finally {
    poolVerifier.plain();
    for (const s of socks.splice(0)) s.destroy();
    for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
  }
  try {
    // Level: a worker's block is the chain's next, as ever.
    await until('the verifier at rest', () => poolVerifier.count('start') === poolVerifier.count('end'));
    await level();
    const b = await rig(live, { name: 'rig-block-b', socks, dirs });
    const height = up.node.height;
    const next = blockOf(b);
    const before = counts();
    assert.equal((await b.send(next)).ok, true);
    assert.deepEqual(counts(), { accepted: before.accepted + 1, blocks: before.blocks + 1 });
    await until('the worker\'s block at the Sentinel node', () => up.node.height === height + 1 && up.node.tip.id.equals(live.node.tip.id) && live.node.height === height + 1);
    assert.equal(aside(), 1);
  } finally {
    for (const s of socks) s.destroy();
    for (const d of dirs) rmSync(d, { recursive: true, force: true });
  }
  await level();
});

test('a block set aside on a pool with a fee is taken as any share that pays it: its secret is kept, it is taken once, and it is no block', () => {
  // (The pool's share desk by itself, on a developer node: the word that a named block is being
  // checked is the test's.)
  const { node } = devNode();
  const made = makeJob(node);
  assert.equal(made.ok, true);
  const dir = mkdtempSync(join(work, 'fee-'));
  const minerDir = mkdtempSync(join(work, 'fee-miner-'));
  const tagOf = () => claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const told = [];
  const desk = openShearShares({ node, dir, checking: () => true, onAside: (n) => told.push(n) });
  try {
    const { ok, poolCommitment } = desk.openFee({ tag: tagOf(), feeBps: 100 });
    assert.equal(ok, true);
    const tag = tagOf();
    let found;
    do found = mineShearShare({ job: made.job, tag, tier: shareFloorTier(made.job.bits), feeBps: 100, poolCommitment, dir: minerDir, send: () => {} });
    while (!meetsWork(devShareHash(found.header), blockWork(made.job.bits)));
    const share = { header: found.header, coinbase: found.coinbase, template: made.template, block: made.block, fee: { feeBps: 100, poolCommitment } };
    const tip = node.tip.id;
    const result = desk.admit(share);
    assert.deepEqual([result.ok, result.block, told], [true, undefined, [1]]);
    assert.ok(node.tip.id.equals(tip), 'the tip is not the worker\'s block');
    assert.equal(node.shares.all().length, 1);
    const lines = readFileSync(join(dir, FEE_SHARES_FILE), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
    assert.deepEqual(lines.map((l) => l.commitment), [poolCommitment.toString('hex')]);
    // Its fee is closed: the same bytes again are refused, and are no second block set aside.
    assert.deepEqual(desk.admit(share), { ok: false, reason: 'pool_commitment' });
    assert.deepEqual(told, [1]);
  } finally {
    desk.close();
  }
});

test('a payment\'s check that fails leaves the thread free, takes nothing and is nobody\'s fault', async () => {
  poolVerifier.fail(true);
  try {
    free(await given(payment(coins[4])));
    assert.equal(await pending(), 0);
    assert.equal(live.ready(), true, 'the pool still has its Sentinel node');
  } finally {
    poolVerifier.plain();
  }
});

test('a proof that is refused leaves the thread free and takes nothing, and the pool finds its Sentinel node again', async () => {
  poolVerifier.refuse(true);
  try {
    free(await given(payment(coins[5])));
    assert.equal(await pending(), 0);
  } finally {
    poolVerifier.plain();
  }
  await level();
  const worker = await login();
  assert.equal(worker.said.ok, true, JSON.stringify(worker.said));
});

test('a pool stopped in the middle of a check leaves no verifier at work and no work file, and does not wait for the check', async () => {
  // (The supply figures at the tip first: the thread that works them out checks the proofs of
  // the blocks before, with the same stand-in, and a stop waits for a check of that thread.
  // This case is of a check of the pool's node.)
  await until('the supply figures at the tip', async () => {
    const c = (await ask('/api/explorer/circulation')).said;
    return c.height === live.node.height && c.status === 'verified';
  });
  await until('the verifier at rest', () => poolVerifier.count('start') === poolVerifier.count('end'));
  const [starts, ends] = [poolVerifier.count('start'), poolVerifier.count('end')];
  poolVerifier.slow(true);
  assert.equal(up.peers.submitTx(payment(coins[6])).ok, true);
  await until('the pool checking the proof of the payment', () => poolVerifier.count('start') > starts);
  const from = Date.now();
  const stopped = live;
  live = null;
  await stopped.close();
  const took = Date.now() - from;
  assert.ok(took < (SLOW_S - 2) * 1000, `the stop took ${took} ms`);
  assert.deepEqual(readdirSync(verifyDir).filter((f) => f.startsWith('verify')), []);
  // The stand-in was ended, not left to say its verdict: it never writes that it ended.
  await new Promise((done) => { setTimeout(done, (SLOW_S + 1) * 1000); });
  assert.equal(poolVerifier.count('end'), ends);
});
