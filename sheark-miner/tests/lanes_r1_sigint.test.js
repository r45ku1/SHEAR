// A second Ctrl+C puts the cursor back and the first one says it is stopping.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';

const MAIN = fileURLToPath(new URL('../quill/main.js', import.meta.url));
const PY = `
import os, pty, select, signal, sys, time
node, main = sys.argv[1], sys.argv[2]
rest = sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    os.execv(node, [node, main, *rest])
buf = b""
deadline = time.time() + 15
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready:
        try:
            buf += os.read(fd, 65536)
        except OSError:
            break
    if b"\\x1b[?25l" in buf:
        break
else:
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass
    sys.stdout.buffer.write(buf)
    raise SystemExit(2)
os.kill(pid, signal.SIGINT)
time.sleep(1)
try:
    os.kill(pid, signal.SIGINT)
except OSError:
    pass
end = time.time() + 5
while time.time() < end:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready:
        try:
            buf += os.read(fd, 65536)
        except OSError:
            break
    else:
        w, _ = os.waitpid(pid, os.WNOHANG)
        if w != 0:
            break
try:
    os.kill(pid, signal.SIGKILL)
except OSError:
    pass
try:
    os.waitpid(pid, 0)
except OSError:
    pass
sys.stdout.buffer.write(buf)
`;

test('Ctrl+C says stopping and puts the cursor back', { timeout: 30_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-stop-'));
  const py = join(dir, 'stop.py');
  writeFileSync(py, PY);
  const args = [
    process.execPath, MAIN,
    '--network', 'regtest',
    '--claim-key', encodeClaimTag(randomBytes(48)),
    '--node', '127.0.0.1:1',
    '--shares', join(dir, 'shares.jsonl'),
    '-t', '1',
  ];
  try {
    const out = await new Promise((resolve, reject) => {
      const child = spawn('python3', [py, ...args], { env: process.env });
      let text = '';
      let err = '';
      child.stdout.on('data', (d) => { text += d; });
      child.stderr.on('data', (d) => { err += d; });
      child.on('exit', (code) => {
        if (code !== 0) reject(new Error(`driver ${code}: ${err}`));
        else resolve(text);
      });
    });
    assert.ok(out.includes('stopping'), 'no stopping line');
    assert.ok(out.endsWith('\x1b[?25h') || out.replace(/\s+$/u, '').endsWith('\x1b[?25h'), 'cursor stays hidden');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
