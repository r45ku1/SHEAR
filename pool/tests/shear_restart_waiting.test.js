// A pool started again, its miners all waiting at once: every connection is open, its address
// named, before the first login is sent. (In shear_restart.test.js each miner's login comes with
// its header, so few are waiting at any moment.)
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

async function until(check, what, ms = 60_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
}

for (const [count, where, ipOf] of [
  [2_000, 'from one address', () => '198.51.100.7'],
  [2_000, 'each from its own', (i) => `100.64.${i >> 8}.${i & 255}`],
]) {
  test(`${count} connections all open before the first login is sent, ${where}: each is given its job, none refused`, { timeout: 120_000 }, async () => {
    const dir = mkdtempSync(join(tmpdir(), 'shear-waiting-'));
    const live = await startShearPool({ book: QR_REGTEST_NAME, proxy: 'v1', dir, statsDir: dir, fee: { tag: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), feeBps: 100 } });
    const seats = [];
    try {
      for (let i = 0; i < count; i++) {
        const s = { sock: net.connect({ host: '127.0.0.1', port: live.port }), buf: '', closed: false };
        s.sock.on('data', (d) => { s.buf += d.toString('utf8'); });
        s.sock.on('close', () => { s.closed = true; });
        s.sock.on('error', () => {});
        s.sock.on('connect', () => s.sock.write(`PROXY TCP4 ${ipOf(i)} 127.0.0.1 40000 1111\r\n`));
        seats.push(s);
      }
      await until(() => live.room().live === count || seats.some((s) => s.closed), 'all let in');
      assert.equal(seats.filter((s) => s.closed).length, 0, 'none hung up on while it waits');
      seats.forEach((s, i) => s.sock.write(`${JSON.stringify({ worker: `rig-${i}` })}\n`));
      await until(() => seats.every((s) => s.closed || s.buf.includes('\n')), 'every login answered');
      assert.equal(seats.filter((s) => s.closed || JSON.parse(s.buf.split('\n')[0]).ok !== true).length, 0, 'none refused');
      assert.equal(live.room().live, count);
    } finally {
      for (const s of seats) s.sock.destroy();
      await live.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });
}
