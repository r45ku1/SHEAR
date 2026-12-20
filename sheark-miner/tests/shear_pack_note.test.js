// The pack note states the regtest stranger command. It does not name the retired public pool.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');

test('the pack notes and the linux pack check use the regtest command', () => {
  for (const rel of ['sheark-miner/pack/zip_unix.py', 'sheark-miner/pack/zip_windows.py', 'sheark-miner/tests/pack_linux.js']) {
    const text = read(rel);
    assert.equal(text.includes('pool.shear.digital'), false, rel);
    assert.equal(text.includes('SHEAR_NETWORK=shear-regtest-q1'), true, rel);
    assert.equal(text.includes('node pool/src/main.js') || text.includes('node pool\\/src\\/main\\.js'), true, rel);
  }
});
