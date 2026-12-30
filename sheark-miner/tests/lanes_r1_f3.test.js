// A given thread count stays on the fast way when the light way needs more memory.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chooseHashMode } from '../quill/hash_mode.js';

const MiB = 1024 * 1024;
const LIGHT = 'Not enough free memory for the fast mode, so this miner hashes the light way.';

test('F3 a given count keeps the fast way when the light way needs more', () => {
  const low = chooseHashMode(380 * MiB, { threads: 8, fixed: true });
  assert.equal(low.mode, 'jit-full');
  assert.equal(low.line.includes('\n'), false);
  assert.match(low.line, /memory is short/);
  const light = chooseHashMode(391 * MiB, { threads: 3, fixed: true });
  assert.equal(light.mode, 'jit');
  assert.equal(light.line, LIGHT);
});
