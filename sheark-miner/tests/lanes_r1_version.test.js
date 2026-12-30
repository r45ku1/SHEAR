// The version the miner prints is the one in its own package.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const MAIN = fileURLToPath(new URL('../quill/main.js', import.meta.url));

test('the miner names its own version', async () => {
  const pkg = JSON.parse(readFileSync(new URL('../quill/package.json', import.meta.url), 'utf8'));
  assert.equal(pkg.version, '11.3.4');
  const out = await new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [MAIN, '--version'], { env: process.env });
    let text = '';
    let err = '';
    child.stdout.on('data', (d) => { text += d; });
    child.stderr.on('data', (d) => { err += d; });
    child.on('exit', (code) => {
      if (code !== 0) reject(new Error(`version exit ${code}: ${err}`));
      else resolve(text.trim());
    });
  });
  assert.equal(out, 'shear-k 11.3.4');
});
