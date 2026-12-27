// The round-8 lanes' findings at the pool's entry point.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');

test('started through a linked folder (an install folder that links to its version), the pool runs: a refused setting exits 2 and says why', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'pool-link-'));
  try {
    const link = join(dir, 'shear-pool');
    symlinkSync(repo, link, 'dir');
    const clean = { ...process.env };
    for (const k of ['SHEAR_NETWORK', 'SHEAR_GENESIS', 'SHEAR_GENESIS_PAY_FILE', 'SHEAR_STATS', 'SHEAR_SEEDS']) delete clean[k];
    const child = spawn(process.execPath, [join(link, 'pool/src/main.js')], { cwd: link, env: { ...clean, SHEAR_STRATUM: '0', SHEAR_SENTINEL: '127.0.0.1:1', SHEAR_NETWORK: 'no-such-book' }, stdio: ['ignore', 'pipe', 'pipe'] });
    let err = '';
    child.stderr.on('data', (c) => { err += c.toString('utf8'); });
    child.stdout.resume();
    const code = await new Promise((resolve) => child.on('exit', resolve));
    assert.equal(code, 2, `exit ${code}: ${err}`);
    assert.match(err, /book_refused/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
