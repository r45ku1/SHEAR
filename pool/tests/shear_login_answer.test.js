// The login of the miner port, and what a connection is sent: the answer to a login has the
// fields ok, book, job and figures and no other; a login is `{"worker": w}` and nothing beside
// it; and a connection is sent the answer to its login and one line for each share, and nothing
// it did not ask for, whatever becomes of the tip or the minute (a miner takes the next line
// after a share as that share's answer). And the counts of the port and of the whole pool's
// handle that go with them.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { devNode, devShareHash, honestNodeBlock } from '../../crypto/qr/dev_kit.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { blockWork, meetsWork, shareFloorTier, shareTopTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { rowsOf } from './support/kept_names.js';
import { shareBytes, shareOnly } from './support/stratum_rig.js';

// Longer than several turns of the pool's 50 ms clock: what would come has come.
const QUIET_MS = 500;
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(check, what, ms = 20_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await pause(5);
  }
}

// A connection on the miner port, with every byte it is sent: `text` holds the whole lines, as
// they came, and `bytes` counts all of them (a part of a line too). `first` is written on
// connect; with `hold` the connection reads nothing until it is resumed.
function open(port, first = null, { hold = false } = {}) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    const s = { sock, text: [], bytes: 0, closed: false };
    let parts = [];
    sock.on('data', (chunk) => {
      s.bytes += chunk.length;
      let from = 0;
      for (let nl = chunk.indexOf(0x0a, from); nl >= 0; nl = chunk.indexOf(0x0a, from)) {
        parts.push(chunk.subarray(from, nl));
        s.text.push(Buffer.concat(parts).toString('utf8'));
        parts = [];
        from = nl + 1;
      }
      if (from < chunk.length) parts.push(chunk.subarray(from));
    });
    sock.on('close', () => { s.closed = true; });
    sock.on('error', () => {});
    sock.once('error', reject);
    sock.once('connect', () => {
      if (hold) sock.pause();
      if (first !== null) sock.write(first);
      resolve(s);
    });
  });
}
const loginLine = (worker) => `${JSON.stringify({ worker })}\n`;
async function loggedIn(port, worker, head = Buffer.alloc(0)) {
  const s = await open(port, Buffer.concat([head, Buffer.from(loginLine(worker))]));
  await until(() => s.text.length > 0 || s.closed, `${worker} answered`);
  assert.equal(s.text.length, 1, `${worker} was answered`);
  s.login = JSON.parse(s.text[0]);
  assert.equal(s.login.ok, true, s.login.reason);
  return s;
}

// A developer-book node with its clock, and a block mined on it: the id of its new tip.
function chain() {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const mine = () => {
    const timeMs = node.tip.timeMs + 90_000n;
    if (timeMs > clock.ms) clock.ms = timeMs;
    const made = honestNodeBlock({ node, keys, timeMs, pool: true, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) });
    const r = node.acceptBlock(made.block);
    assert.equal(r.ok, true, r.reason);
    return Buffer.from(node.tip.id).toString('hex');
  };
  return { node, clock, mine };
}
const proxyV1 = (ip) => Buffer.from(`PROXY TCP4 ${ip} 127.0.0.1 40000 1111\r\n`);
const proxyV2 = (ip) => {
  const body = Buffer.concat([Buffer.from(ip.split('.').map(Number)), Buffer.from([127, 0, 0, 1]), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
  return Buffer.concat([Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a, 0x21, 0x11, 0x00, body.length]), body]);
};

async function poolRig() {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const dir = mkdtempSync(join(tmpdir(), 'shear-login-answer-'));
  const mined = (job) => () => mineShearShare({ job, tag, tier: shareFloorTier(job.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: () => {} });
  return {
    dir,
    share: (s) => shareBytes(shareOnly(mined(s.login.job), s.login.job.bits)),
    block: (s) => {
      let found;
      do found = mined(s.login.job)(); while (!meetsWork(devShareHash(found.header), blockWork(s.login.job.bits)));
      return shareBytes(found);
    },
  };
}

// Second fields a login may not have.
const SECOND = [{ tips: true }, { tips: false }, { tips: 1 }, { tips: 'true' }, { tips: null }, { tip: true }, { other: true }, { password: 'no' }, { tips: true, other: true }];

test('the login rule takes the worker name alone: a second field, whatever its name or value, is refused', () => {
  const plain = parseMinerLogin({ worker: 'rig-a' });
  assert.deepEqual(plain, { ok: true, worker: 'rig-a' });
  assert.deepEqual(Object.keys(plain), ['ok', 'worker']);
  for (const more of SECOND) {
    assert.deepEqual(parseMinerLogin({ worker: 'rig-a', ...more }), { ok: false, reason: 'login_extra_field' }, JSON.stringify(more));
    assert.deepEqual(parseMinerLogin({ ...more, worker: 'rig-a' }), { ok: false, reason: 'login_extra_field' }, JSON.stringify(more));
  }
});

test('on the port, a login with a second field is hung up on with no line', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = chain();
  const stratum = await startStratum({ node });
  const keep = [];
  try {
    for (const more of SECOND) {
      const line = JSON.stringify({ worker: 'rig-a', ...more });
      const s = await open(stratum.port, `${line}\n`);
      keep.push(s);
      await until(() => s.closed || s.bytes > 0, `hung up: ${line}`);
      assert.equal(s.bytes, 0, line);
      assert.equal(s.closed, true, line);
    }
    keep.push(await loggedIn(stratum.port, 'rig-a'));
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('the answer to a login is ok, book, job and figures, to the byte, on a pool with no fee and on one with a fee', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { makeJob } = await import('../src/shear_job.js');
  for (const [feeBps, commitment] of [[0, Buffer.alloc(48)], [100, Buffer.alloc(48, 0xa5)]]) {
    const { node } = chain();
    const fee = feeBps === 0 ? null : { open: () => ({ ok: true, feeBps, poolCommitment: commitment }), drop() {} };
    const stratum = await startStratum({ node, book: QR_REGTEST_NAME, fee });
    let s = null;
    try {
      const made = makeJob(node);
      s = await loggedIn(stratum.port, 'rig-a');
      assert.deepEqual(Object.keys(s.login), ['ok', 'book', 'job', 'figures'], `fee ${feeBps}`);
      const want = JSON.stringify({ ok: true, book: QR_REGTEST_NAME, job: { ...made.job, feeBps, poolCommitment: commitment.toString('hex') }, figures: made.figures });
      assert.equal(s.text[0], want, `fee ${feeBps}`);
      assert.equal(s.bytes, Buffer.byteLength(want) + 1, `fee ${feeBps}`);
    } finally {
      s?.sock.destroy();
      await stratum.close();
    }
  }
});

test('a text line after a login is hung up on with no line, one that names tips as any other', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { startStratum } = await import('../src/shear_login.js');
  for (const [name, up] of [['the port by itself', () => startStratum({ node: chain().node })], ['a whole pool', () => startShearPool({ book: QR_REGTEST_NAME })]]) {
    const live = await up();
    const keep = [];
    try {
      for (const line of ['{"tips":true}', '{"worker":"rig-a","tips":true}', '{"other":true}']) {
        const s = await loggedIn(live.port, 'rig-a');
        keep.push(s);
        const had = s.bytes;
        s.sock.write(`${line}\n`);
        await until(() => s.closed, `${name}: hung up: ${line}`);
        assert.equal(s.bytes, had, `${name}: ${line}`);
      }
    } finally {
      for (const s of keep) s.sock.destroy();
      await live.close();
    }
  }
});

test('a connection is sent no byte when the tip changes or the minute does, straight to the port and behind a front', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  for (const [proxy, head] of [[false, () => Buffer.alloc(0)], ['v1', proxyV1], ['v2', proxyV2]]) {
    const { node, clock, mine } = chain();
    const stratum = await startStratum({ node, proxy });
    const keep = [];
    try {
      for (let i = 0; i < 3; i++) keep.push(await loggedIn(stratum.port, `rig-${i}`, head(`198.51.100.${10 + i}`)));
      const had = keep.map((s) => s.bytes);
      mine();
      await pause(QUIET_MS);
      clock.ms += 60_000n;
      await pause(QUIET_MS);
      mine();
      mine();
      await pause(QUIET_MS);
      assert.deepEqual(keep.map((s) => s.bytes), had, `proxy ${proxy}`);
      assert.deepEqual(keep.map((s) => s.closed), [false, false, false], `proxy ${proxy}`);
      // Its next login has the job on the new tip.
      const next = await loggedIn(stratum.port, 'rig-0', head('198.51.100.10'));
      keep.push(next);
      assert.equal(next.login.job.prev, Buffer.from(node.tip.id).toString('hex'));
    } finally {
      for (const s of keep) s.sock.destroy();
      await stratum.close();
    }
  }
});

test('on a whole pool a miner is sent its login answer and one line for each share, and nothing for another\'s block', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const rig = await poolRig();
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const keep = [];
  try {
    const miner = await loggedIn(live.port, 'rig-a');
    const finder = await loggedIn(live.port, 'rig-b');
    keep.push(miner, finder);
    miner.sock.write(rig.share(miner));
    await until(() => miner.text.length > 1, 'the share answered');
    const height = live.node.height;
    finder.sock.write(rig.block(finder));
    await until(() => finder.text.length > 1, 'the block answered');
    assert.equal(live.node.height, height + 1);
    await pause(QUIET_MS);
    assert.equal(miner.text.length, 2, 'nothing for the new tip');
    // A share it found on the old parent is still taken, and its answer is the next line.
    miner.sock.write(rig.share(miner));
    await until(() => miner.text.length > 2, 'the share on the old parent answered');
    await pause(QUIET_MS);
    assert.deepEqual(miner.text.slice(1), ['{"ok":true}', '{"ok":true}']);
    assert.equal(miner.bytes, Buffer.byteLength(miner.text[0]) + 1 + 2 * 12, 'its login answer and its two answers, to the byte');
    assert.deepEqual(finder.text.slice(1), ['{"ok":true}']);
    // The next login's job is on the block found.
    const next = await loggedIn(live.port, 'rig-a');
    keep.push(next);
    assert.equal(next.login.job.prev, Buffer.from(live.node.tip.id).toString('hex'));
  } finally {
    for (const s of keep) s.sock.destroy();
    rmSync(rig.dir, { recursive: true, force: true });
    await live.close();
  }
});

test('on a whole pool with its stats, two miners with the same shares are counted the same, and neither the stats answer nor a log line holds a name', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const { inspect } = await import('node:util');
  const rig = await poolRig();
  let t = 1_800_000_000_000;
  const said = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: rig.dir, statsNow: () => t, log: (line) => said.push(line) });
  const keep = [];
  const shared = async (s) => {
    const had = s.text.length;
    s.sock.write(rig.share(s));
    await until(() => s.text.length > had, 'the share answered');
    assert.equal(JSON.parse(s.text[had]).ok, true, s.text[had]);
  };
  try {
    const one = await loggedIn(live.port, 'rig-a');
    const two = await loggedIn(live.port, 'rig-b');
    const finder = await loggedIn(live.port, 'rig-c');
    keep.push(one, two, finder);
    await shared(one);
    await shared(two);
    finder.sock.write(rig.block(finder));
    await until(() => finder.text.length > 1, 'the block answered');
    await shared(one);
    await shared(two);
    t += STATS_MINUTE_MS;
    assert.equal(live.stats.save(), true);
    const rows = rowsOf(live.stats);
    const { tag: tagA, ...a } = rows.get('rig-a');
    const { tag: tagB, ...b } = rows.get('rig-b');
    assert.deepEqual([tagA, tagB, a.accepted], ['rig-a', 'rig-b', 2]);
    assert.deepEqual(b, a);
    const res = await fetch(`http://127.0.0.1:${live.statsPort}/api/stats`);
    assert.equal(res.status, 200);
    assert.doesNotMatch(await res.text(), /rig-[abc]/);
    assert.doesNotMatch(inspect(said, { depth: 8, maxArrayLength: null, maxStringLength: null }), /rig-[abc]/);
  } finally {
    for (const s of keep) s.sock.destroy();
    await live.close();
    rmSync(rig.dir, { recursive: true, force: true });
  }
});

test('the whole pool\'s handle reads the count of the addresses held, and of the work summed for a login, as they are now', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { SERVE_BUDGET, SHARE_WIRE } = await import('../src/shear_fair.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, proxy: 'v2' });
  const keep = [];
  const from = async (ip, worker) => {
    const s = await open(live.port, Buffer.concat([proxyV2(ip), Buffer.from(loginLine(worker))]));
    keep.push(s);
    await until(() => s.text.length > 0 || s.closed, `${worker} answered`);
    return s;
  };
  try {
    assert.deepEqual([live.addressCount, live.workSums], [0, 0]);
    await from('198.51.100.10', 'rig-a');
    assert.equal(live.addressCount, 1);
    await from('198.51.100.11', 'rig-b');
    assert.equal(live.addressCount, 2);
    // A sum is made only where a login on a full port weighs the addresses that hold the most
    // seats: the port is filled, one seat an address, and one more logs in.
    const room = Math.floor(SERVE_BUDGET / SHARE_WIRE);
    for (let at = 2; at < room; at += 50) {
      await Promise.all(Array.from({ length: Math.min(50, room - at) }, (_, i) => from(`100.${64 + ((at + i) >> 16)}.${((at + i) >> 8) & 255}.${(at + i) & 255}`, 'rig-c')));
    }
    assert.deepEqual([live.room().live, live.addressCount, live.workSums], [room, room, 0]);
    await from('203.0.113.60', 'rig-d');
    assert.ok(live.workSums > 0, 'the sums made for the last login');
  } finally {
    for (const s of keep) s.sock.destroy();
    await live.close();
  }
});
