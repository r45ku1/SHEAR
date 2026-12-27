// The miner port's checking time (shear_fair.js CheckTurns, Owner ruling C-1244 card P1): the
// pool checks shares on the thread that serves every miner, out of one budget for the port,
// and the connections with a share waiting take turns at it. A connection that asks for more
// than its turns give is not hung up: what it sent waits, and is checked in its turns, while
// the others are checked in theirs. One that sends more share attempts at once than the cap
// allows in a second is hung up; it may connect again at once. A miner that sends its shares
// as it finds them is never near either.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { shareFloorTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { shareBytes } from './support/stratum_rig.js';

function open(port) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    const s = { sock, lines: [], closed: false, buf: '' };
    sock.on('data', (chunk) => {
      s.buf += chunk.toString('utf8');
      for (let nl = s.buf.indexOf('\n'); nl >= 0; nl = s.buf.indexOf('\n')) {
        s.lines.push(JSON.parse(s.buf.slice(0, nl)));
        s.buf = s.buf.slice(nl + 1);
      }
    });
    sock.on('close', () => { s.closed = true; });
    sock.on('error', () => {});
    sock.once('connect', () => resolve(s));
    sock.once('error', reject);
  });
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(check, what, ms = 8_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await pause(5);
  }
}
async function loggedIn(port, worker) {
  const s = await open(port);
  s.sock.write(`${JSON.stringify({ worker })}\n`);
  await until(() => s.lines.length > 0 || s.closed, `${worker} answered`);
  assert.equal(s.lines[0] && s.lines[0].ok, true, worker);
  return s;
}
const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end);
};

// One share's bytes, mined on the job the port gave (on the developer book a share costs
// nothing): the stand-in desk below reads none of it, but the port decodes its coinbase.
async function oneShare(job) {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'shear-budget-'));
  try {
    const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
    return shareBytes(mineShearShare({ job, tag, tier: shareFloorTier(job.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: () => {} }));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

async function port({ checkMs = 0 } = {}) {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const seen = { n: 0 };
  const stratum = await startStratum({
    node,
    admit: () => {
      seen.n += 1;
      if (checkMs > 0) busy(checkMs);
      return { ok: false, reason: 'nonce_seen' };
    },
  });
  return { stratum, seen };
}

test('a connection that asks for more than its turns give waits, is never hung up, and the others are checked in their turns', async () => {
  const { stratum, seen } = await port({ checkMs: 100 });
  const keep = [];
  try {
    for (const w of ['rig-a', 'rig-b']) keep.push(await loggedIn(stratum.port, w));
    const greedy = await loggedIn(stratum.port, 'rig-greedy');
    const steady = await loggedIn(stratum.port, 'rig-steady');
    keep.push(greedy, steady);
    const bytes = await oneShare(greedy.lines[0].job);
    greedy.sock.write(Buffer.concat(Array.from({ length: 12 }, () => bytes)));
    await until(() => greedy.lines.length >= 2, 'the first answer of the greedy connection');
    const greedyBefore = greedy.lines.length - 1;
    steady.sock.write(bytes);
    await until(() => steady.lines.length === 2, 'the steady connection answered in its turn');
    // The steady one waited for no more than a turn of the greedy one's.
    assert.ok(greedy.lines.length - 1 - greedyBefore <= 2, `greedy answered ${greedy.lines.length - 1 - greedyBefore} while the steady one waited`);
    await until(() => greedy.lines.length === 13, 'every share of the greedy connection checked', 20_000);
    assert.equal(greedy.closed, false);
    assert.equal(seen.n, 13);
    for (const s of keep) assert.equal(s.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a connection that sends its shares as it finds them keeps its connection', async () => {
  const { stratum, seen } = await port({ checkMs: 100 });
  const keep = [];
  try {
    for (const w of ['rig-a', 'rig-b', 'rig-c']) keep.push(await loggedIn(stratum.port, w));
    const steady = await loggedIn(stratum.port, 'rig-steady');
    keep.push(steady);
    const bytes = await oneShare(steady.lines[0].job);
    for (let i = 0; i < 5; i++) {
      steady.sock.write(bytes);
      await until(() => steady.lines.length === i + 2, `answer ${i + 1}`);
      await pause(400);
    }
    assert.equal(steady.closed, false);
    assert.equal(seen.n, 5);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a connection that sends more share attempts at once than the cap allows in a second is hung up, and one at it is not', async () => {
  const { SHARES_PER_SECOND } = await import('../src/shear_fair.js');
  assert.ok(Number.isInteger(SHARES_PER_SECOND) && SHARES_PER_SECOND >= 8);
  const { stratum, seen } = await port();
  const keep = [];
  try {
    const under = await loggedIn(stratum.port, 'rig-under');
    keep.push(under);
    const bytes = await oneShare(under.lines[0].job);
    under.sock.write(Buffer.concat(Array.from({ length: SHARES_PER_SECOND }, () => bytes)));
    await until(() => under.lines.length === SHARES_PER_SECOND + 1, 'every share under the cap answered');
    await pause(100);
    assert.equal(under.closed, false);
    under.sock.destroy();
    await pause(50);

    const over = await loggedIn(stratum.port, 'rig-over');
    keep.push(over);
    const before = seen.n;
    over.sock.write(Buffer.concat(Array.from({ length: SHARES_PER_SECOND * 3 }, () => bytes)));
    await until(() => over.closed, 'the connection over the cap hung up');
    assert.ok(over.lines.length - 1 <= SHARES_PER_SECOND, `answered ${over.lines.length - 1}`);
    assert.ok(seen.n - before <= SHARES_PER_SECOND, `checked ${seen.n - before}`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a share the port has read is checked even when its miner has gone before its turn', async () => {
  const { stratum, seen } = await port({ checkMs: 150 });
  const keep = [];
  try {
    // Four connections of one address, each with shares waiting: a fifth's share waits for
    // its turn behind one check of each.
    const greedy = [];
    for (let i = 0; i < 4; i++) greedy.push(await loggedIn(stratum.port, `rig-greedy-${i}`));
    keep.push(...greedy);
    const leaver = await loggedIn(stratum.port, 'rig-leaver');
    const bytes = await oneShare(greedy[0].lines[0].job);
    for (const g of greedy) g.sock.write(Buffer.concat(Array.from({ length: 3 }, () => bytes)));
    await until(() => greedy[0].lines.length >= 2, 'the greedy connections are being checked');
    // The leaver's share is read, then it goes (ShearK-Miner closes a seat it gave up on).
    await new Promise((done) => { leaver.sock.write(bytes, () => { leaver.sock.destroy(); done(); }); });
    await until(() => greedy.every((g) => g.lines.length === 4), 'every share of the greedy connections checked', 20_000);
    await until(() => seen.n === 13, 'the share of the miner that went is checked too', 5_000);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
