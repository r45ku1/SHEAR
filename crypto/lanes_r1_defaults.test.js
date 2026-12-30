// Pool and Sentinel stay on four threads and the light way when nothing is set.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

function text(rel) {
  return readFileSync(fileURLToPath(new URL(rel, import.meta.url)), 'utf8');
}

test('pool and sentinel keep four light threads when nothing is set', () => {
  const boot = text('../pool/src/shear_boot.js');
  const sentinel = text('../sentinel/src/sentinel.js');
  const hash = text('./native/shearhash.c');
  assert.match(boot, /setHashBackend\('jit'\)/);
  assert.equal(boot.includes('jit-full'), false);
  assert.equal(boot.includes('setHashWorkers'), false);
  assert.match(sentinel, /setHashBackend\('jit'\)/);
  assert.equal(sentinel.includes('jit-full'), false);
  assert.equal(sentinel.includes('setHashWorkers'), false);
  assert.match(hash, /SHEAR_HASH_WORKERS_DEFAULT 4/);
});
