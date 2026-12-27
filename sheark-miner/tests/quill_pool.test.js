// ShearK-Miner on a pool (quill/pool.js, `shear-k --pool`): it logs in on the pool's miner
// port under its worker name, mines the job it is given, and keeps each share's secret as one
// line of the shares file the wallet reads, on disk before the share is sent.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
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

async function until(cond, ms = 60_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error('waited_too_long');
    await new Promise((r) => setTimeout(r, 20));
  }
}
// The developer book's jobs are hashed by its own hash: the ShearHash way is never asked.
const noShearHash = async () => {
  throw new Error('shearhash_asked');
};

test('--pool names the pool the miner logs in on; it is not given together with --node', () => {
  const c = minerConfig(['--claim-key', text, '--pool', 'pool.example:3334', '--worker', 'rig-7'], at);
  assert.deepEqual(c.pool, { host: 'pool.example', port: 3334, tls: false });
  assert.equal(c.worker, 'rig-7');
  assert.equal(minerConfig(['--claim-key', text], at).pool, null);
  const refused = (argv, why) => assert.throws(() => minerConfig(argv, at), (e) => e instanceof MinerConfigError && why.test(e.message));
  refused(['--claim-key', text, '--pool', 'pool.example:3334', '--node', '127.0.0.1:30405'], /--pool/);
  refused(['--claim-key', text, '--pool', 'pool.example'], /pool/);
  refused(['--claim-key', text, '--pool', 'pool.example:0'], /pool/);
  assert.match(USAGE, /--pool <host:port>/);
});

test('the miner mines on a pool: every share is taken, and its secret is one line the wallet reads', async () => {
  const { poolMiner, dialPool, poolSharesFile } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  // The pool's counts and boxes are read as the minute began: the test holds the pool's clock and reads in the minute after.
  const { STATS_MINUTE_MS } = await import('../../pool/src/shear_stats.js');
  let t = 1_800_000_000_000;
  const live = await startShearPool({ book: QR_REGTEST_NAME, statsNow: () => t });
  const dir = mkdtempSync(join(tmpdir(), 'sheark-pool-'));
  const file = join(dir, 'shares.ndjson');
  const kept = poolSharesFile(file);
  // What was on disk each time a share was taken: the line was there first.
  const onDisk = [];
  const events = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book }),
    claimKey: tag,
    keep: kept.keep,
    hashBatch: noShearHash,
    onEvent: (e) => {
      events.push(e);
      if (e.type === 'share') onDisk.push(readFileSync(file, 'utf8'));
    },
  });
  try {
    miner.start();
    await until(() => miner.stats.shares >= 3);
    // A share on its way when the miner is stopped is still answered and counted.
    await miner.stop();
    const all = readFileSync(file, 'utf8');
    assert.ok(all.endsWith('\n'));
    const lines = all.slice(0, -1).split('\n');
    assert.ok(lines.length >= 3);
    const seen = new Set();
    for (const line of lines) {
      const o = JSON.parse(line);
      // The wallet's short form (wallet/lib/qr/qr_mined_shares.dart): these two keys alone.
      assert.deepEqual(Object.keys(o), ['s', 'commitment']);
      assert.match(o.s, /^[0-9a-f]{64}$/);
      assert.match(o.commitment, /^[0-9a-f]{96}$/);
      assert.ok(shareCommit(tag, Buffer.from(o.s, 'hex')).equals(Buffer.from(o.commitment, 'hex')));
      assert.ok(!seen.has(o.s), 'one secret, one share');
      seen.add(o.s);
      assert.equal(line, JSON.stringify(o));
    }
    onDisk.forEach((was, i) => assert.ok(was.split('\n').length - 1 >= i + 1, 'the line is on disk before the share is told'));
    t += STATS_MINUTE_MS;
    const pool = live.stats.pool();
    assert.equal(pool.accepted, miner.stats.shares);
    assert.equal(pool.refused, 0);
    assert.equal(miner.stats.refused, 0);
    assert.ok(!events.some((e) => e.type === 'stopped' || e.type === 'refused'));
    // Nothing of the claim key or a secret is in an event.
    assert.ok(!JSON.stringify(events, (_, v) => (typeof v === 'bigint' ? String(v) : v)).includes(tag.toString('hex')));
  } finally {
    miner.stop();
    kept.close();
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a secret that cannot be kept stops the miner, and the share is never sent', async () => {
  const { poolMiner, dialPool } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const events = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-b', book: live.book }),
    claimKey: tag,
    keep: () => {
      throw new Error('disk_full');
    },
    hashBatch: noShearHash,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until(() => events.some((e) => e.type === 'stopped'));
    assert.equal(events.find((e) => e.type === 'stopped').reason, 'disk_full');
    assert.equal(miner.running, false);
    assert.equal(miner.stats.shares, 0);
    assert.equal(live.stats.pool().accepted, 0);
    assert.equal(live.node.shares.size, 0);
  } finally {
    miner.stop();
    await live.close();
  }
});

test('a pool of another book, and a pool that is not there, give no job', async () => {
  const { dialPool, poolMiner } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  try {
    await assert.rejects(dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-c', book: 'shear-testnet-q1' }), /pool_book/);
    await assert.rejects(dialPool({ host: '127.0.0.1', port: live.port, worker: 'she1notaworker', book: live.book }), /pool_/);
  } finally {
    await live.close();
  }
  // The pool is gone: the miner says so and dials again; it does not stop.
  const events = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-c', book: live.book, timeoutMs: 2_000 }),
    claimKey: randomBytes(48),
    keep: () => true,
    hashBatch: noShearHash,
    retryMs: 50,
    onEvent: (e) => events.push(e),
  });
  miner.start();
  await until(() => events.filter((e) => e.type === 'unreached').length >= 2);
  assert.equal(miner.running, true);
  miner.stop();
  assert.ok(!events.some((e) => e.type === 'stopped'));
});

test('the shares file is owner-only even where it was there with looser rights, and a new one is synced into its folder', async () => {
  const { poolSharesFile } = await import('../quill/pool.js');
  const dir = mkdtempSync(join(tmpdir(), 'sheark-file-'));
  const unix = process.platform !== 'win32';
  try {
    // A file left from before with rights for others: the rights are set, not assumed.
    const old = join(dir, 'old.ndjson');
    writeFileSync(old, '');
    chmodSync(old, 0o644);
    const synced = [];
    const a = poolSharesFile(old, { syncDir: (d) => synced.push(d) });
    a.close();
    if (unix) assert.equal(statSync(old).mode & 0o777, 0o600);
    assert.deepEqual(synced, [], 'a file that was there is in its folder already');
    // A new file: its folder is synced once, so the name itself is on disk.
    const fresh = join(dir, 'new.ndjson');
    const b = poolSharesFile(fresh, { syncDir: (d) => synced.push(d) });
    b.keep({ s: randomBytes(32), commitment: randomBytes(48) });
    b.keep({ s: randomBytes(32), commitment: randomBytes(48) });
    b.close();
    if (unix) {
      assert.equal(statSync(fresh).mode & 0o777, 0o600);
      assert.deepEqual(synced, [dir]);
    }
    // The folder sync the miner really uses works on a real folder.
    const c = poolSharesFile(join(dir, 'third.ndjson'));
    c.keep({ s: randomBytes(32), commitment: randomBytes(48) });
    c.close();
    assert.equal(readFileSync(join(dir, 'third.ndjson'), 'utf8').split('\n').length, 2);
    // A folder that cannot be synced is a fault told at the start, with the file closed.
    assert.throws(() => poolSharesFile(join(dir, 'fourth.ndjson'), { syncDir: () => { throw new Error('EIO'); } }), unix ? /EIO/ : /./);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
