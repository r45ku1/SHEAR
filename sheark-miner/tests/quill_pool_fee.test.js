// ShearK-Miner and a pool's fee (Technical Paper section 5, Eq. 18b; section 8): a pool's fee
// is a share's own choice. The pool names its fee and a one-time pool commitment on each job;
// the miner puts them into its share only when the fee is within what it was told to allow
// (--max-fee; by default the most the chain lets any pool take, 2%), and otherwise stops and
// says why, having sent nothing. The miner always says what the pool takes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { minerConfig, MinerConfigError, USAGE } from '../quill/config.js';

const at = { platform: 'linux', env: {}, home: '/home/tester' };
const text = encodeClaimTag(randomBytes(48));
const ZERO48 = Buffer.alloc(48);
const FEE_FILE = 'pool-fee-shares.ndjson';

async function until(cond, ms = 60_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error('waited_too_long');
    await new Promise((r) => setTimeout(r, 20));
  }
}
const noShearHash = async () => {
  throw new Error('shearhash_asked');
};
const tagOf = () => claimKeyTag(claimKeySecret(walletKeys().sk, 0));

test('--max-fee is the most a pool may take of a share, in percent: 2 unless it is given, which every pool is within', () => {
  const base = ['--claim-key', text, '--pool', 'pool.example:443', '--worker', 'rig1'];
  assert.equal(minerConfig(base, at).maxFeeBps, 200);
  assert.match(USAGE, /default: 2\b/);
  for (const [given, bps] of [['0', 0], ['0.5', 50], ['1', 100], ['1.5', 150], ['2', 200]]) {
    assert.equal(minerConfig([...base, '--max-fee', given], at).maxFeeBps, bps, given);
  }
  const refused = (argv, why) => assert.throws(() => minerConfig(argv, at), (e) => e instanceof MinerConfigError && why.test(e.message), argv.join(' '));
  for (const given of ['3', '0.25', '1.0', '01', 'one', '100', '2.5', 'constructor', '1%', ' 1']) refused([...base, '--max-fee', given], /max fee/);
  // It is a pool's fee: a miner on its own node pays none.
  refused(['--claim-key', text, '--max-fee', '1'], /--pool/);
  assert.match(USAGE, /--max-fee <percent>/);
});

test('a pool that takes no fee says so on every job, and a miner at its default mines there', async () => {
  const { poolMiner, dialPool } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const events = [];
  // The coinbase of every share the pool took (a share that is a block leaves the node's
  // share pool at once, so they are counted here).
  const taken = [];
  const admit = live.desk.admit;
  live.desk.admit = (share) => {
    const r = admit(share);
    if (r && r.ok) taken.push(share.coinbase);
    return r;
  };
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book }),
    claimKey: tagOf(),
    keep: () => true,
    hashBatch: noShearHash,
    onEvent: (e) => events.push(e),
  });
  try {
    const seat = await dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book });
    assert.equal(seat.job.feeBps, 0);
    assert.ok(seat.job.poolCommitment.equals(ZERO48));
    seat.close();
    miner.start();
    await until(() => miner.stats.shares >= 2);
    await miner.stop();
    // The miner says what the pool takes, once, also when that is nothing.
    assert.deepEqual(events.filter((e) => e.type === 'fee'), [{ type: 'fee', feeBps: 0 }]);
    assert.equal(taken.length, miner.stats.shares);
    for (const coinbase of taken) {
      assert.equal(coinbase.feeBps, 0);
      assert.ok(coinbase.poolCommitment.equals(ZERO48));
    }
    assert.equal(live.stats.pool().refused, 0);
  } finally {
    miner.stop();
    await live.close();
  }
});

test('a miner at its default mines on a 1% pool: each share names the fee and a pool commitment of its own, and the pool keeps that fee\'s secret', async () => {
  const { poolMiner, dialPool } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const poolTag = tagOf();
  const tag = tagOf();
  const dir = mkdtempSync(join(tmpdir(), 'sheark-pool-fee-'));
  const live = await startShearPool({ book: QR_REGTEST_NAME, dir, fee: { tag: poolTag, feeBps: 100 } });
  // The coinbase of every share the pool took (a share that is a block leaves the node's
  // share pool at once, so they are counted here).
  const taken = [];
  const admit = live.desk.admit;
  live.desk.admit = (share) => {
    const r = admit(share);
    if (r && r.ok) taken.push(share.coinbase);
    return r;
  };
  const kept = [];
  const events = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book }),
    claimKey: tag,
    keep: (r) => kept.push(r),
    hashBatch: noShearHash,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until(() => miner.stats.shares >= 3);
    await miner.stop();
    assert.equal(miner.stats.refused, 0);
    assert.equal(live.stats.pool().refused, 0);
    // The miner is told the fee it pays, once.
    assert.deepEqual(events.filter((e) => e.type === 'fee'), [{ type: 'fee', feeBps: 100 }]);
    // The pool's fee secrets: one line for each share it took, in the form a wallet reads
    // (wallet/lib/qr/qr_mined_shares.dart), in a file only its owner reads.
    const file = join(dir, FEE_FILE);
    if (process.platform !== 'win32') assert.equal(statSync(file).mode & 0o777, 0o600);
    const all = readFileSync(file, 'utf8');
    assert.ok(all.endsWith('\n'));
    const lines = all.slice(0, -1).split('\n').map((l) => [l, JSON.parse(l)]);
    assert.equal(lines.length, miner.stats.shares);
    const feeOf = new Set();
    for (const [line, o] of lines) {
      assert.deepEqual(Object.keys(o), ['s', 'commitment']);
      assert.equal(line, JSON.stringify(o));
      assert.ok(shareCommit(poolTag, Buffer.from(o.s, 'hex')).equals(Buffer.from(o.commitment, 'hex')));
      assert.ok(!feeOf.has(o.commitment), 'one pool commitment, one share');
      feeOf.add(o.commitment);
    }
    // Every share the pool took pays the pool 1% under one of those commitments, and the
    // miner under its own.
    const mine = new Set(kept.map((r) => r.commitment.toString('hex')));
    assert.equal(taken.length, miner.stats.shares);
    for (const coinbase of taken) {
      assert.equal(coinbase.feeBps, 100);
      assert.ok(feeOf.delete(coinbase.poolCommitment.toString('hex')));
      assert.ok(mine.has(coinbase.commitment.toString('hex')));
    }
    // Nothing of a pool secret reaches the miner.
    const told = JSON.stringify(events, (_, v) => (typeof v === 'bigint' ? String(v) : v));
    for (const [, o] of lines) assert.ok(!told.includes(o.s));
  } finally {
    miner.stop();
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a miner does not mine on a pool whose fee is above what it allows: it stops, names the fee, and has sent no share', async () => {
  const { poolMiner, dialPool } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const dir = mkdtempSync(join(tmpdir(), 'sheark-pool-fee-'));
  const live = await startShearPool({ book: QR_REGTEST_NAME, dir, fee: { tag: tagOf(), feeBps: 100 } });
  const kept = [];
  const events = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-b', book: live.book, maxFeeBps: 0 }),
    claimKey: tagOf(),
    keep: (r) => kept.push(r),
    hashBatch: noShearHash,
    onEvent: (e) => events.push(e),
  });
  try {
    const dial = (maxFeeBps) => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-b', book: live.book, ...(maxFeeBps === null ? {} : { maxFeeBps }) });
    const above = (e) => e.message === 'pool_fee' && e.feeBps === 100;
    await assert.rejects(dial(0), above);
    await assert.rejects(dial(50), above);
    const { MAX_FEE_DEFAULT_BPS } = await import('../quill/pool.js');
    assert.equal(MAX_FEE_DEFAULT_BPS, 200);
    for (const allowed of [null, 100, 150, 200]) {
      const seat = await dial(allowed);
      assert.equal(seat.job.feeBps, 100);
      assert.equal(seat.job.poolCommitment.length, 48);
      assert.ok(!seat.job.poolCommitment.equals(ZERO48));
      seat.close();
    }
    miner.start();
    await until(() => events.some((e) => e.type === 'stopped'));
    await miner.stop();
    // It is not tried again: the fee is the pool's standing answer, and the owner's to allow.
    assert.deepEqual(events, [{ type: 'stopped', reason: 'pool_fee', feeBps: 100 }]);
    assert.equal(miner.running, false);
    assert.equal(miner.stats.dials, 1);
    assert.deepEqual(kept, []);
    assert.equal(live.stats.pool().accepted, 0);
    assert.equal(live.node.shares.all().length, 0);
    // A login that sent no share left nothing of a fee on the pool's disk.
    assert.equal(existsSync(join(dir, FEE_FILE)), false);
  } finally {
    miner.stop();
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a job that names a fee without a pool commitment, or a rate the chain has not, is no job', async () => {
  const { dialPool } = await import('../quill/pool.js');
  const net = await import('node:net');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  // A pool that answers a login with the honest pool's job, changed as told.
  let change = (job) => job;
  const honest = await dialPoolLine(net, live.port);
  const socks = new Set();
  const front = net.createServer((s) => {
    socks.add(s);
    s.once('data', () => s.write(`${JSON.stringify({ ...honest, job: change({ ...honest.job }) })}\n`));
    s.on('error', () => {});
  });
  await new Promise((r) => front.listen(0, '127.0.0.1', r));
  const dial = () => dialPool({ host: '127.0.0.1', port: front.address().port, worker: 'rig-c', book: live.book, maxFeeBps: 200 });
  try {
    const one = 'ab'.repeat(48);
    const cases = [
      (job) => ({ ...job, feeBps: 100, poolCommitment: '00'.repeat(48) }),
      (job) => ({ ...job, feeBps: 100, poolCommitment: undefined }),
      (job) => ({ ...job, feeBps: 0, poolCommitment: one }),
      (job) => ({ ...job, feeBps: 75, poolCommitment: one }),
      (job) => ({ ...job, feeBps: 250, poolCommitment: one }),
      (job) => ({ ...job, feeBps: '100', poolCommitment: one }),
      (job) => ({ ...job, feeBps: 100, poolCommitment: one.slice(2) }),
      (job) => ({ ...job, feeBps: -100, poolCommitment: one }),
    ];
    for (const [i, c] of cases.entries()) {
      change = c;
      await assert.rejects(dial(), /^Error: pool_job$/, `case ${i}`);
    }
    change = (job) => ({ ...job, feeBps: 200, poolCommitment: one });
    const seat = await dial();
    assert.equal(seat.job.feeBps, 200);
    assert.equal(seat.job.poolCommitment.toString('hex'), one);
    seat.close();
  } finally {
    // (A dial that was given a seat it should not have had leaves its socket open.)
    for (const s of socks) s.destroy();
    await new Promise((r) => front.close(r));
    await live.close();
  }
});

// The pool's own answer to a login, as it is on the wire.
function dialPoolLine(net, port) {
  return new Promise((resolve, reject) => {
    const s = net.connect(port, '127.0.0.1');
    let buf = '';
    s.on('error', reject);
    s.on('data', (c) => {
      buf += c.toString('utf8');
      const nl = buf.indexOf('\n');
      if (nl < 0) return;
      s.destroy();
      resolve(JSON.parse(buf.slice(0, nl)));
    });
    s.on('connect', () => s.write('{"worker":"rig-c"}\n'));
  });
}
