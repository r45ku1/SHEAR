// The sample launcher starts the pool from the repository, whether the script
// sits in sheark-miner/ or at the archive root.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, copyFileSync, mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const script = join(repo, 'sheark-miner/example.sh');

function runScript(path) {
  return spawnSync('sh', [path], { encoding: 'utf8', timeout: 20000, env: process.env });
}

test('the launcher runs from the archive root and from sheark-miner, and nowhere else', () => {
  const root = mkdtempSync(join(tmpdir(), 'shear-launch-'));
  const empty = mkdtempSync(join(tmpdir(), 'shear-launch-empty-'));
  try {
    mkdirSync(join(root, 'pool/src'), { recursive: true });
    mkdirSync(join(root, 'sheark-miner'), { recursive: true });
    writeFileSync(join(root, 'pool/src/main.js'), 'console.log(process.cwd());\nconsole.log(process.env.SHEAR_NETWORK);\n');
    for (const dest of [join(root, 'example.sh'), join(root, 'sheark-miner/example.sh')]) {
      copyFileSync(script, dest);
      chmodSync(dest, 0o755);
      const run = runScript(dest);
      assert.equal(run.status, 0, `${dest}\n${run.stdout}\n${run.stderr}`);
      const lines = run.stdout.trim().split('\n');
      assert.equal(lines[0], root);
      assert.equal(lines[1], 'shear-regtest-q1');
    }
    const lone = join(empty, 'example.sh');
    copyFileSync(script, lone);
    chmodSync(lone, 0o755);
    const missing = runScript(lone);
    assert.notEqual(missing.status, 0);
    assert.equal(missing.stdout.includes('shear-regtest-q1'), false);
  } finally {
    rmSync(root, { recursive: true, force: true });
    rmSync(empty, { recursive: true, force: true });
  }
});
