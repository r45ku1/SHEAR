// Shear pool login and connections. The shipped path is pool/src. A worker name is the only
// login. Junk is a hang-up. Bans are gone.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { spawn } from 'node:child_process';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';

const here = dirname(fileURLToPath(import.meta.url));
const srcDir = join(here, '../src');
const repo = join(here, '../..');

function srcText() {
  return readdirSync(srcDir)
    .filter((name) => name.endsWith('.js'))
    .map((name) => readFileSync(join(srcDir, name), 'utf8'))
    .join('\n');
}

function once(port, line) {
  return new Promise((resolve) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    let buf = '';
    const finish = (out) => {
      sock.removeAllListeners();
      sock.destroy();
      resolve(out);
    };
    sock.setTimeout(4000);
    sock.on('timeout', () => finish({ timeout: true, buf }));
    sock.on('error', (err) => finish({ error: err.code || 'error', buf }));
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      if (buf.includes('\n')) finish({ buf });
    });
    sock.on('close', () => finish({ closed: true, buf }));
    sock.on('connect', () => sock.write(line));
  });
}

test('no dest, group, or timed ban implementation remains under pool/src', () => {
  const text = srcText();
  assert.equal(/BAN_TTL_MS|banInvalidKeys|DEST_BAN_MIN_ACCEPTS|loginBudgetPrefix/.test(text), false);
});

test('a bare worker name is accepted and address, key, signature, password, extra, prefix, and 32-hex logins are refused', async () => {
  const { acceptLogin, startStratum } = await import('../src/shear_login.js');
  const { devNode } = await import('../../crypto/qr/dev_kit.js');
  const { fairServeBytes } = await import('../src/shear_fair.js');
  assert.equal(acceptLogin({ worker: 'rig-a' }).ok, true);
  assert.equal(acceptLogin({ worker: 'A1_b-c' }).worker, 'A1_b-c');
  for (const msg of [
    { worker: 'rig-a', address: 'x' },
    { worker: 'rig-a', key: 'abcd' },
    { worker: 'rig-a', signature: 'abcd' },
    { worker: 'rig-a', password: 'no' },
    { worker: 'rig-a', extra: '1' },
    { worker: 'ssa1miner' },
    { worker: 'she1miner' },
    { worker: 'shear1miner' },
    { worker: '0123456789abcdef0123456789abcdef' },
  ]) {
    assert.equal(acceptLogin(msg).ok, false, JSON.stringify(msg));
  }
  assert.equal(fairServeBytes(1), fairServeBytes(2) * 2);

  const { node } = devNode();
  const stratum = await startStratum({ node, host: '127.0.0.1', port: 0 });
  try {
    const job = await once(stratum.port, '{"worker":"rig-a"}\n');
    assert.equal(job.buf.includes('\n'), true);
    const line = JSON.parse(job.buf.slice(0, job.buf.indexOf('\n')));
    assert.equal(line.ok, true);
    assert.ok(line.job && line.job.template && line.job.prev);

    for (const bad of [
      '{"worker":"ssa1miner"}\n',
      '{"worker":"rig-a","password":"no"}\n',
      '{"worker":"rig-a","key":"abcd"}\n',
      '{"worker":"rig-a","signature":"abcd"}\n',
      '{"worker":"0123456789abcdef0123456789abcdef"}\n',
      'this is junk\n',
    ]) {
      const hung = await once(stratum.port, bad);
      assert.equal(hung.buf.includes('"ok":true'), false, bad);
    }

    const again = await once(stratum.port, '{"worker":"rig-b"}\n');
    const againLine = JSON.parse(again.buf.slice(0, again.buf.indexOf('\n')));
    assert.equal(againLine.ok, true);

    const slow = await new Promise((resolve) => {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port }, () => {
        sock.write('{"worker":"slow-reader"}\n');
      });
      setTimeout(() => resolve(sock.destroyed), 500);
    });
    assert.equal(slow, false);
  } finally {
    await stratum.close();
  }
});

function spawnPool(book) {
  const child = spawn(process.execPath, ['pool/src/main.js'], {
    cwd: repo,
    env: { ...process.env, SHEAR_NETWORK: book, SHEAR_STRATUM: '0' },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let out = '';
  let err = '';
  child.stdout.on('data', (c) => { out += c.toString('utf8'); });
  child.stderr.on('data', (c) => { err += c.toString('utf8'); });
  return { child, text: () => out, err: () => err };
}

test('the lock book stays up twice and another book refuses to start', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const first = await startShearPool({ book: QR_REGTEST_NAME });
  const second = await startShearPool({ book: QR_REGTEST_NAME });
  try {
    for (const live of [first, second]) {
      const job = await once(live.port, '{"worker":"rig-a"}\n');
      const line = JSON.parse(job.buf.slice(0, job.buf.indexOf('\n')));
      assert.equal(line.ok, true);
      assert.equal(line.book, QR_REGTEST_NAME);
    }
    await assert.rejects(() => startShearPool({ book: 'shear-testnet-v12' }), (e) => e.code === 'book_refused');
  } finally {
    await first.close();
    await second.close();
  }

  const runs = [spawnPool(QR_REGTEST_NAME), spawnPool(QR_REGTEST_NAME)];
  try {
    for (const run of runs) {
      const line = await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error('boot_timeout')), 15000);
        const take = () => {
          const text = run.text();
          if (!text.includes('\n')) return false;
          clearTimeout(timer);
          resolve(JSON.parse(text.slice(0, text.indexOf('\n'))));
          return true;
        };
        if (take()) return;
        run.child.stdout.on('data', take);
        run.child.on('exit', (code) => {
          if (take()) return;
          clearTimeout(timer);
          reject(new Error(`boot_exit_${code}:${run.err()}`));
        });
      });
      assert.equal(line.event, 'listening');
      assert.equal(line.book, QR_REGTEST_NAME);
      const job = await once(line.port, '{"worker":"rig-a"}\n');
      assert.equal(JSON.parse(job.buf.slice(0, job.buf.indexOf('\n'))).ok, true);
    }
  } finally {
    for (const run of runs) run.child.kill('SIGTERM');
  }

  const refused = spawnPool('shear-testnet-v12');
  const code = await new Promise((resolve) => refused.child.on('exit', resolve));
  assert.equal(code, 2);
  assert.match(refused.err(), /book_refused/);
});

test('the Sentinel node is named as host:port, and an IPv6 address in brackets is taken without them', async () => {
  const { sentinelAddress } = await import('../src/main.js');
  assert.equal(sentinelAddress(''), null);
  assert.deepEqual(sentinelAddress('127.0.0.1:30303'), { host: '127.0.0.1', port: 30303 });
  assert.deepEqual(sentinelAddress('node.example:1'), { host: 'node.example', port: 1 });
  // The brackets are how the address is written beside a port; the address itself has none.
  assert.deepEqual(sentinelAddress('[::1]:30303'), { host: '::1', port: 30303 });
  assert.deepEqual(sentinelAddress('[fe80::1]:65535'), { host: 'fe80::1', port: 65535 });
  // No host, no port, a port out of range, an IPv6 address without its brackets (where
  // the port begins cannot be told), or a host with a space in it.
  for (const bad of ['[]:30303', '[::1]', '::1', '::1:30303', ':30303', 'host', 'host:', 'host:0', 'host:65536', 'host:x', '[::1:30303', '::1]:30303', ' host:30303', 'ho st:30303', 'host\t:30303', 'host :30303', '[::1 ]:30303']) {
    assert.throws(() => sentinelAddress(bad), (e) => e.code === 'sentinel_refused', bad);
  }
});
