// A pool that starts again: the miners of the run before, all of them hung up on in one moment,
// log in again at once. None is refused, each has its job, and all hold a seat together, from
// one address or from as many addresses as miners.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { startShearPool } from '../src/shear_boot.js';

const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(check, what, ms = 60_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await pause(5);
  }
}

// A miner's connection behind a front that names its address: `line` holds the pool's answer to
// its login, `closed` that the pool or the miner ended it.
function dial(port, ip, login) {
  const sock = net.connect({ host: '127.0.0.1', port });
  const s = { sock, line: null, closed: false };
  let buf = '';
  sock.on('data', (chunk) => {
    if (s.line !== null) return;
    buf += chunk.toString('utf8');
    const nl = buf.indexOf('\n');
    if (nl >= 0) s.line = JSON.parse(buf.slice(0, nl));
  });
  sock.on('close', () => { s.closed = true; });
  sock.on('error', () => {});
  sock.on('connect', () => sock.write(`PROXY TCP4 ${ip} 127.0.0.1 40000 1111\r\n${JSON.stringify(login)}\n`));
  return s;
}

const CROWDS = [
  [254, 'from one address', () => '198.51.100.7'],
  [254, 'each from its own', (i) => `100.64.${i >> 8}.${i & 255}`],
  [2_000, 'from one address', () => '198.51.100.7'],
  [2_000, 'each from its own', (i) => `100.64.${i >> 8}.${i & 255}`],
];
for (const [count, where, ipOf] of CROWDS) {
  test(`a pool with a fee started again seats ${count} miners logging in at once ${where}, none refused`, { timeout: 180_000 }, async () => {
    const dir = mkdtempSync(join(tmpdir(), 'shear-restart-'));
    const fee = { tag: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), feeBps: 100 };
    const start = (port) => startShearPool({ book: QR_REGTEST_NAME, port, proxy: 'v1', dir, statsDir: dir, fee });
    let live = null;
    let seats = [];
    const allIn = async () => {
      seats = Array.from({ length: count }, (_, i) => dial(live.port, ipOf(i), { worker: `rig-${i}` }));
      await until(() => seats.every((s) => s.line !== null || s.closed), 'every login answered');
      assert.deepEqual(seats.filter((s) => s.line?.ok !== true || !s.line.job).map((s) => s.line?.reason ?? 'closed'), [], 'none refused');
      assert.equal(new Set(seats.map((s) => s.line.job.poolCommitment)).size, count, 'each has a fee of its own');
      // All at once, and still there a while after.
      await pause(300);
      assert.equal(seats.filter((s) => s.closed).length, 0, 'no seat was taken from one by another');
      assert.equal(live.room().live, count);
    };
    try {
      live = await start(0);
      const { port } = live;
      await allIn();
      await live.close();
      live = null;
      await until(() => seats.every((s) => s.closed), 'all hung up');
      live = await start(port);
      assert.equal(live.port, port);
      await allIn();
    } finally {
      for (const s of seats) s.sock.destroy();
      if (live !== null) await live.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });
}
