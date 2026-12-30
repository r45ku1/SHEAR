// Ctrl+C on a pool waits for the share's answer and its receipt, and does not hang.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import http from 'node:http';
import net from 'node:net';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { pickupKeys, encodePickupKey } from '../../crypto/qr/share_pickup.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { makeJob } from '../../pool/src/shear_job.js';

const MAIN = fileURLToPath(new URL('../quill/main.js', import.meta.url));
const RECEIPT = 'ab'.repeat(16);

function listen(server) {
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve(server.address().port));
  });
}

async function stubPool({ hang, delayMs }) {
  const { node } = devNode();
  const made = makeJob(node);
  if (!made.ok) throw new Error('no job');
  const jobLine = `${JSON.stringify({ ok: true, book: QR_REGTEST_NAME, job: made.job })}\n`;
  let shares = 0;
  const server = net.createServer((socket) => {
    let buf = Buffer.alloc(0);
    let logged = false;
    let seen = false;
    socket.on('data', (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      if (!logged) {
        const nl = buf.indexOf(0x0a);
        if (nl < 0) return;
        buf = buf.subarray(nl + 1);
        logged = true;
        socket.write(jobLine);
      }
      if (logged && !seen && buf.length > 0) {
        seen = true;
        shares += 1;
        if (!hang) {
          setTimeout(() => {
            if (socket.destroyed) return;
            socket.write(`${JSON.stringify({ ok: true, receipt: RECEIPT })}\n`);
            socket.end();
            server.close();
          }, delayMs);
        }
      }
    });
  });
  const port = await listen(server);
  return { server, port, shares: () => shares };
}

async function stubBox() {
  const posts = [];
  let allow = true;
  let delayMs = 0;
  const server = http.createServer((req, res) => {
    req.on('data', () => {});
    req.on('end', () => {
      if (!allow) {
        posts.push(false);
        res.writeHead(503, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: false, reason: 'busy' }));
        return;
      }
      const timer = setTimeout(() => {
        if (res.writableEnded || res.destroyed) return;
        posts.push(true);
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: true }));
      }, delayMs);
      res.on('close', () => clearTimeout(timer));
    });
  });
  const port = await listen(server);
  return {
    server, port, posts,
    setAllow(v) { allow = v; },
    setDelay(ms) { delayMs = ms; },
  };
}

function runMiner({ poolPort, apiPort, shares, signal, plain }) {
  const key = encodeClaimTag(randomBytes(48));
  const pickup = encodePickupKey(pickupKeys(randomBytes(32)));
  const args = [
    MAIN,
    '--network', 'regtest',
    '--claim-key', key,
    '--pool', `127.0.0.1:${poolPort}`,
    '--worker', 'rig-a',
    '--pickup-key', pickup,
    '--pool-api', `http://127.0.0.1:${apiPort}`,
    '--shares', shares,
    '--threads', '1',
  ];
  if (plain) args.push('--plain');
  const child = spawn(process.execPath, args, { env: process.env });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  child.stderr.on('data', (d) => { out += d; });
  const exited = new Promise((resolve) => {
    child.on('exit', (code) => resolve(code));
  });
  return {
    child,
    exited,
    text: () => out,
    stop() { child.kill(signal); },
  };
}

async function until(what, fn, ms) {
  const end = Date.now() + ms;
  for (;;) {
    if (fn()) return;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 20));
  }
}

test('F2 a share sent just before Ctrl+C still leaves its receipt', { timeout: 180_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-f2a-'));
  const pool = await stubPool({ hang: false, delayMs: 300 });
  const box = await stubBox();
  const miner = runMiner({ poolPort: pool.port, apiPort: box.port, shares: join(dir, 'shares.jsonl'), signal: 'SIGINT', plain: true });
  try {
    await until('the share', () => pool.shares() >= 1, 150_000);
    await new Promise((r) => setTimeout(r, 50));
    miner.stop();
    const code = await Promise.race([
      miner.exited,
      new Promise((resolve) => setTimeout(() => resolve('hung'), 20_000)),
    ]);
    assert.equal(code, 0);
    assert.match(miner.text(), /stopping/);
    assert.ok(box.posts.includes(true), `receipts ${box.posts.length}`);
    assert.equal(miner.text().includes('shares are in the shares file'), false);
  } finally {
    miner.child.kill('SIGKILL');
    pool.server.close();
    box.server.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('F2 a receipt the box refused is left once Ctrl+C asks again', { timeout: 180_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-f2b-'));
  const pool = await stubPool({ hang: false, delayMs: 300 });
  const box = await stubBox();
  box.setAllow(false);
  const miner = runMiner({ poolPort: pool.port, apiPort: box.port, shares: join(dir, 'shares.jsonl'), signal: 'SIGTERM', plain: true });
  try {
    await until('the refused receipt', () => box.posts.includes(false), 150_000);
    await new Promise((r) => setTimeout(r, 50));
    box.setDelay(800);
    box.setAllow(true);
    miner.stop();
    const code = await Promise.race([
      miner.exited,
      new Promise((resolve) => setTimeout(() => resolve('hung'), 20_000)),
    ]);
    assert.equal(code, 0);
    assert.match(miner.text(), /stopping/);
    assert.ok(box.posts.includes(true), `receipts ${box.posts.join(',')}`);
  } finally {
    miner.child.kill('SIGKILL');
    pool.server.close();
    box.server.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('F2 a pool that never answers ends, and names the shares file', { timeout: 180_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-f2c-'));
  const pool = await stubPool({ hang: true, delayMs: 0 });
  const box = await stubBox();
  const miner = runMiner({ poolPort: pool.port, apiPort: box.port, shares: join(dir, 'shares.jsonl'), signal: 'SIGINT', plain: true });
  try {
    await until('the share', () => pool.shares() >= 1, 150_000);
    miner.stop();
    const began = Date.now();
    const code = await Promise.race([
      miner.exited,
      new Promise((resolve) => setTimeout(() => resolve('hung'), 25_000)),
    ]);
    assert.equal(code, 0);
    assert.ok(Date.now() - began < 20_000, 'the stop hung');
    assert.match(miner.text(), /stopping/);
    assert.match(miner.text(), /shares are in the shares file/);
  } finally {
    miner.child.kill('SIGKILL');
    pool.server.close();
    box.server.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('F2 the first Ctrl+C puts the cursor back at once', { timeout: 180_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-f2d-'));
  const pool = await stubPool({ hang: false, delayMs: 300 });
  const box = await stubBox();
  const flag = join(dir, 'go');
  const py = join(dir, 'stop.py');
  const key = encodeClaimTag(randomBytes(48));
  const pickup = encodePickupKey(pickupKeys(randomBytes(32)));
  writeFileSync(py, `import os, pty, select, signal, sys, time
node, main, flag = sys.argv[1], sys.argv[2], sys.argv[3]
rest = sys.argv[4:]
pid, fd = pty.fork()
if pid == 0:
    os.execv(node, [node, main, *rest])
buf = b""
sent = False
sig_at = None
cursor_at = None
status = None
deadline = time.time() + 150
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.05)
    if ready:
        try:
            buf += os.read(fd, 65536)
        except OSError:
            break
    if (not sent) and os.path.exists(flag):
        time.sleep(0.05)
        sig_at = time.time()
        os.kill(pid, signal.SIGINT)
        sent = True
    if sent and cursor_at is None and b"\\x1b[?25h" in buf:
        cursor_at = time.time()
    if sent:
        w, st = os.waitpid(pid, os.WNOHANG)
        if w != 0:
            status = st
            break
if status is None:
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass
    try:
        w, status = os.waitpid(pid, 0)
    except OSError:
        status = 1 << 8
end = time.time() + 1
while time.time() < end:
    ready, _, _ = select.select([fd], [], [], 0.05)
    if not ready:
        break
    try:
        buf += os.read(fd, 65536)
    except OSError:
        break
ms = -1 if cursor_at is None or sig_at is None else int((cursor_at - sig_at) * 1000)
code = status >> 8
sys.stdout.buffer.write(b"CURSOR_MS %d\\nMINER_CODE %d\\n" % (ms, code))
sys.stdout.buffer.write(buf)
`);
  const child = spawn('python3', [
    py, process.execPath, MAIN, flag,
    '--network', 'regtest',
    '--claim-key', key,
    '--pool', `127.0.0.1:${pool.port}`,
    '--worker', 'rig-a',
    '--pickup-key', pickup,
    '--pool-api', `http://127.0.0.1:${box.port}`,
    '--shares', join(dir, 'shares.jsonl'),
    '--threads', '1',
  ], { env: process.env });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  child.stderr.on('data', (d) => { out += d; });
  try {
    await until('the share', () => pool.shares() >= 1, 150_000);
    writeFileSync(flag, 'go');
    const code = await Promise.race([
      new Promise((resolve) => child.on('exit', resolve)),
      new Promise((resolve) => setTimeout(() => resolve('hung'), 30_000)),
    ]);
    assert.equal(code, 0, out);
    const ms = Number(out.match(/CURSOR_MS (-?\d+)/)?.[1]);
    const minerCode = Number(out.match(/MINER_CODE (-?\d+)/)?.[1]);
    assert.equal(minerCode, 0, out);
    assert.ok(ms >= 0 && ms < 200, `cursor ${ms}`);
    assert.match(out, /stopping/);
    assert.ok(box.posts.includes(true), 'no receipt');
  } finally {
    child.kill('SIGKILL');
    pool.server.close();
    box.server.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
