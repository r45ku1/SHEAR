// A pool's fee on the miner port (Technical Paper section 5, Eq. 18b; section 8): the fee is
// per share and the share's own choice, so the pool names its fee on every job, with a pool
// commitment opened for that job alone, and takes a share only at that fee, under that
// commitment, once. The secret behind the commitment is what the pool's owner claims the fee
// with: it is on disk, owner-only, before the share is passed on, and only for a share that
// was worked for.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { shareFloorTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { shareOnly } from './support/stratum_rig.js';

const FEE_FILE = 'pool-fee-shares.ndjson';
const ZERO = Buffer.alloc(48);
const tagOf = () => claimKeyTag(claimKeySecret(walletKeys().sk, 0));

// The lines a socket is sent, one at a time.
function lines(sock) {
  let buf = '';
  const got = [];
  const waiting = [];
  sock.on('data', (chunk) => {
    buf += chunk.toString('utf8');
    for (let nl = buf.indexOf('\n'); nl >= 0; nl = buf.indexOf('\n')) {
      const line = JSON.parse(buf.slice(0, nl));
      buf = buf.slice(nl + 1);
      if (waiting.length > 0) waiting.shift()(line);
      else got.push(line);
    }
  });
  return () => new Promise((resolve, reject) => {
    if (got.length > 0) {
      resolve(got.shift());
      return;
    }
    const timer = setTimeout(() => reject(new Error('no_line')), 60_000);
    waiting.push((line) => {
      clearTimeout(timer);
      resolve(line);
    });
  });
}

async function login(port, worker) {
  const sock = net.connect({ host: '127.0.0.1', port });
  await new Promise((resolve, reject) => {
    sock.once('connect', resolve);
    sock.once('error', reject);
  });
  const next = lines(sock);
  sock.write(`${JSON.stringify({ worker })}\n`);
  const answer = await next();
  assert.equal(answer.ok, true, answer.reason);
  return { sock, next, job: answer.job };
}

// One share on a login's job, with the fee and pool commitment given; the pool's answer.
async function share(seat, { tag, minerDir, feeBps, poolCommitment }) {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const made = shareOnly(() => mineShearShare({ job: seat.job, tag, tier: shareFloorTier(seat.job.bits), feeBps, poolCommitment, dir: minerDir, send: () => {} }), seat.job.bits, (bytes) => seat.sock.write(bytes));
  return { made, reply: await seat.next() };
}

const feeLines = (dir) => (existsSync(join(dir, FEE_FILE)) ? readFileSync(join(dir, FEE_FILE), 'utf8').slice(0, -1).split('\n').map((l) => JSON.parse(l)) : []);

async function feePool(feeBps = 100) {
  const { startShearPool } = await import('../src/shear_boot.js');
  const dir = mkdtempSync(join(tmpdir(), 'shear-fee-job-'));
  const minerDir = mkdtempSync(join(tmpdir(), 'shear-fee-miner-'));
  const poolTag = tagOf();
  // The counts' own clock: the pool's counts are read as they stood when the minute began.
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  let t = 1_800_000_000_000;
  const live = await startShearPool({ book: QR_REGTEST_NAME, dir, fee: feeBps === 0 ? null : { tag: poolTag, feeBps }, statsNow: () => t });
  const seats = [];
  return {
    live, dir, minerDir, poolTag,
    // To the next minute, where what the last one changed is seen.
    nextMinute() {
      t += STATS_MINUTE_MS;
    },
    async login(worker) {
      const seat = await login(live.port, worker);
      seats.push(seat);
      return seat;
    },
    async close() {
      for (const s of seats) s.sock.destroy();
      await live.close();
      rmSync(dir, { recursive: true, force: true });
      rmSync(minerDir, { recursive: true, force: true });
    },
  };
}

test('every job of a pool with a fee names the fee and a pool commitment of its own, and a login that sends no share leaves nothing on disk', async () => {
  const pool = await feePool(100);
  try {
    assert.deepEqual(pool.live.fee, { feeBps: 100 });
    const seen = new Set();
    for (let i = 0; i < 6; i++) {
      const seat = await pool.login(`rig-${i}`);
      assert.equal(seat.job.feeBps, 100);
      assert.match(seat.job.poolCommitment, /^[0-9a-f]{96}$/);
      assert.notEqual(seat.job.poolCommitment, ZERO.toString('hex'));
      assert.ok(!seen.has(seat.job.poolCommitment), 'never the same twice');
      seen.add(seat.job.poolCommitment);
    }
    // No secret is on disk for a job no share came of.
    assert.deepEqual(readdirSync(pool.dir), []);
  } finally {
    await pool.close();
  }
  // A pool without a fee says so the same way.
  const free = await feePool(0);
  try {
    assert.equal(free.live.fee, null);
    const seat = await free.login('rig-free');
    assert.equal(seat.job.feeBps, 0);
    assert.equal(seat.job.poolCommitment, ZERO.toString('hex'));
  } finally {
    await free.close();
  }
});

test('a share is taken only at its job\'s own fee and under its job\'s own pool commitment, once', async () => {
  const pool = await feePool(100);
  const tag = tagOf();
  try {
    const a = await pool.login('rig-a');
    const b = await pool.login('rig-b');
    const own = Buffer.from(a.job.poolCommitment, 'hex');
    const others = Buffer.from(b.job.poolCommitment, 'hex');
    const send = (seat, feeBps, poolCommitment) => share(seat, { tag, minerDir: pool.minerDir, feeBps, poolCommitment });
    // No fee at all, and another rate than the pool's: not this pool's share.
    assert.deepEqual((await send(a, 0, ZERO)).reply, { ok: false, reason: 'pool_fee' });
    assert.deepEqual((await send(a, 50, own)).reply, { ok: false, reason: 'pool_fee' });
    assert.deepEqual((await send(a, 200, own)).reply, { ok: false, reason: 'pool_fee' });
    // The pool's fee under a commitment the pool never opened (the fee would be nobody's),
    // and under the one it opened for another job.
    assert.deepEqual((await send(a, 100, randomBytes(48))).reply, { ok: false, reason: 'pool_commitment' });
    assert.deepEqual((await send(a, 100, others)).reply, { ok: false, reason: 'pool_commitment' });
    assert.equal(pool.live.stats.pool().accepted, 0);
    assert.deepEqual(readdirSync(pool.dir), []);
    // The job's own.
    const taken = await send(a, 100, own);
    assert.equal(taken.reply.ok, true, taken.reply.reason);
    pool.nextMinute();
    assert.equal(pool.live.stats.pool().accepted, 1);
    // Its secret is the one line of the fee file, which only the owner reads.
    const kept = feeLines(pool.dir);
    assert.equal(kept.length, 1);
    assert.deepEqual(Object.keys(kept[0]), ['s', 'commitment']);
    assert.equal(kept[0].commitment, a.job.poolCommitment);
    assert.ok(shareCommit(pool.poolTag, Buffer.from(kept[0].s, 'hex')).equals(own));
    assert.equal(statSync(join(pool.dir, FEE_FILE)).mode & 0o777, 0o600);
    assert.deepEqual(readdirSync(pool.dir), [FEE_FILE]);
    // The same commitment again, on the same job and on a new one: taken once.
    assert.deepEqual((await send(a, 100, own)).reply, { ok: false, reason: 'pool_commitment' });
    const c = await pool.login('rig-c');
    assert.deepEqual((await send(c, 100, own)).reply, { ok: false, reason: 'pool_commitment' });
    // A job whose miner went away: its commitment is closed with it.
    // (Given to the desk itself, with no job to hold it to. While the job is open the desk
    // knows the commitment, and refuses this share for what it is: not the header's.)
    const stray = { header: taken.made.header, coinbase: { ...taken.made.coinbase, poolCommitment: others }, template: taken.made.template };
    const open = pool.live.desk.admit(stray);
    assert.equal(open.ok, false);
    assert.notEqual(open.reason, 'pool_commitment');
    b.sock.destroy();
    await new Promise((r) => setTimeout(r, 50));
    assert.deepEqual(pool.live.desk.admit(stray), { ok: false, reason: 'pool_commitment' });
    pool.nextMinute();
    assert.equal(pool.live.stats.pool().accepted, 1);
    assert.equal(feeLines(pool.dir).length, 1);
    const counts = pool.live.stats.pool();
    assert.deepEqual([counts.accepted, counts.refused], [1, 7]);
  } finally {
    await pool.close();
  }
});

test('a pool without a fee takes no share that names one', async () => {
  const pool = await feePool(0);
  try {
    const a = await pool.login('rig-a');
    const tag = tagOf();
    const named = await share(a, { tag, minerDir: pool.minerDir, feeBps: 100, poolCommitment: randomBytes(48) });
    assert.deepEqual(named.reply, { ok: false, reason: 'pool_fee' });
    const none = await share(a, { tag, minerDir: pool.minerDir, feeBps: 0, poolCommitment: ZERO });
    assert.equal(none.reply.ok, true, none.reply.reason);
  } finally {
    await pool.close();
  }
});

test('the fee a wallet is told when it checks the pool is the fee every job names', async () => {
  const http = await import('node:http');
  const { startShearPool } = await import('../src/shear_boot.js');
  const dir = mkdtempSync(join(tmpdir(), 'shear-fee-job-'));
  const ask = (port) => new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path: '/api/mineview/challenge', method: 'POST', agent: false }, (res) => {
      let text = '';
      res.setEncoding('utf8');
      res.on('data', (d) => { text += d; });
      res.on('end', () => resolve(JSON.parse(text)));
    });
    req.on('error', reject);
    req.end('{"tag":"m00000000"}');
  });
  try {
    for (const [feeBps, text] of [[100, '1%'], [50, '0.5%'], [0, '0%']]) {
      const live = await startShearPool({
        book: QR_REGTEST_NAME, dir, fee: feeBps === 0 ? null : { tag: tagOf(), feeBps },
        stats: { host: '127.0.0.1', port: 0 }, publicHost: 'pool.example.org',
      });
      try {
        assert.deepEqual(await ask(live.statsPort), { ok: true, poolHost: 'pool.example.org', poolFee: text });
        const seat = await login(live.port, 'rig-check');
        seat.sock.destroy();
        assert.equal(seat.job.feeBps, feeBps);
        assert.equal(`${seat.job.feeBps / 100}%`, text);
      } finally {
        await live.close();
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a pool told to take a fee it cannot take, or given no folder for its fee secrets, does not start', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const dir = mkdtempSync(join(tmpdir(), 'shear-fee-job-'));
  try {
    for (const feeBps of [1, 75, 250, 10_000, -100, 1.5]) {
      await assert.rejects(startShearPool({ book: QR_REGTEST_NAME, dir, fee: { tag: tagOf(), feeBps } }), (e) => e.code === 'fee_refused', String(feeBps));
    }
    await assert.rejects(startShearPool({ book: QR_REGTEST_NAME, dir, fee: { tag: Buffer.alloc(7), feeBps: 100 } }), (e) => e.code === 'fee_refused');
    await assert.rejects(startShearPool({ book: QR_REGTEST_NAME, fee: { tag: tagOf(), feeBps: 100 } }), (e) => e.code === 'fee_unopened');
    assert.deepEqual(readdirSync(dir), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a pool with a fee keeps its fee secrets in a folder of its owner alone, in a plain file of its own', { skip: process.platform === 'win32' }, async () => {
  const { chmodSync, mkdirSync, symlinkSync, writeFileSync } = await import('node:fs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const base = mkdtempSync(join(tmpdir(), 'shear-fee-folder-'));
  const minerDir = mkdtempSync(join(tmpdir(), 'shear-fee-miner-'));
  // The pool-wide counts are as they stood when the minute began: the test's clock steps.
  let t = Date.now();
  const start = (dir) => startShearPool({ book: QR_REGTEST_NAME, dir, fee: { tag: tagOf(), feeBps: 100 }, statsNow: () => t });
  const refusedFolder = (e) => e.code === 'fee_folder';
  try {
    // A folder that is not there is made, for its owner alone.
    const fresh = join(base, 'made', 'fee');
    const one = await start(fresh);
    await one.close();
    assert.equal(statSync(fresh).mode & 0o777, 0o700);
    // A folder others can read or enter, and a path that is no folder: the pool does not start.
    for (const mode of [0o750, 0o705, 0o701, 0o770]) {
      const loose = join(base, `loose-${mode.toString(8)}`);
      mkdirSync(loose);
      chmodSync(loose, mode);
      await assert.rejects(start(loose), refusedFolder, mode.toString(8));
      assert.deepEqual(readdirSync(loose), []);
    }
    const file = join(base, 'a-file');
    writeFileSync(file, '');
    await assert.rejects(start(file), refusedFolder);
    // A fee file that is a link to somewhere else is not written through: the share is the
    // miner's all the same (the fee is the operator's loss), and what the link points at is
    // untouched.
    const linked = join(base, 'linked');
    mkdirSync(linked, { mode: 0o700 });
    const target = join(base, 'target');
    writeFileSync(target, 'kept as it was\n');
    symlinkSync(target, join(linked, FEE_FILE));
    const live = await start(linked);
    try {
      const seat = await login(live.port, 'rig-link');
      const sent = await share(seat, { tag: tagOf(), minerDir, feeBps: 100, poolCommitment: Buffer.from(seat.job.poolCommitment, 'hex') });
      seat.sock.destroy();
      assert.deepEqual(sent.reply, { ok: true });
      t += 60_000;
      assert.equal(live.stats.pool().accepted, 1);
      assert.equal(readFileSync(target, 'utf8'), 'kept as it was\n');
    } finally {
      await live.close();
    }
  } finally {
    rmSync(base, { recursive: true, force: true });
    rmSync(minerDir, { recursive: true, force: true });
  }
});
