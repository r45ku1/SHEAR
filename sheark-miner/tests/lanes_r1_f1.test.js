// One reading of free memory, taken before the dataset is built.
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
const PRELOAD = `import os from 'node:os';
let n = 0;
os.freemem = () => {
  n += 1;
  return (n === 1 ? 500 : 112) * 1024 * 1024;
};
os.availableParallelism = () => 8;
`;

test('F1 one reading of free memory keeps the whole rig', { timeout: 180_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-f1-'));
  const preload = join(dir, 'mem.mjs');
  writeFileSync(preload, PRELOAD);
  const env = { ...process.env };
  delete env.SHEAR_THREADS;
  const child = spawn(process.execPath, [
    '--import', preload, MAIN,
    '--network', 'regtest',
    '--claim-key', encodeClaimTag(randomBytes(48)),
    '--node', '127.0.0.1:1',
    '--shares', join(dir, 'shares.jsonl'),
    '--plain',
  ], { env });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  child.stderr.on('data', (d) => { out += d; });
  try {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(out || 'no whole-rig line')), 150_000);
      const check = () => {
        if (!out.includes('whole rig:')) return;
        clearTimeout(timer);
        resolve();
      };
      child.stdout.on('data', check);
      child.stderr.on('data', check);
      child.on('exit', check);
    });
    assert.match(out, /One miner uses your whole rig: 8 threads/);
  } finally {
    child.kill('SIGKILL');
    rmSync(dir, { recursive: true, force: true });
  }
});
