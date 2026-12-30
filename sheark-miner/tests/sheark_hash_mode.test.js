// The miner starts in the fast mode. When free memory cannot hold the full dataset it
// starts in the light mode and says so in one line. The dataset size is the one in the
// hash library's configuration header. Nothing here hashes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { CACHE_BYTES, chooseHashMode, fastBytes, FULL_DATASET_BYTES, LIGHT_THREAD_BYTES, SCRATCH_BYTES } from '../quill/hash_mode.js';

const root = fileURLToPath(new URL('../../', import.meta.url));
const main = readFileSync(fileURLToPath(new URL('../quill/main.js', import.meta.url)), 'utf8');
const header = readFileSync(`${root}crypto/randomx/src/configuration.h`, 'utf8');
const LINE = 'Not enough free memory for the fast mode, so this miner hashes the light way.';
const SETTER = ['setHash', 'Backend'].join('');

test('the dataset size is the one the hash library was built with', () => {
  const base = Number(header.match(/RANDOMX_DATASET_BASE_SIZE\s+(\d+)/)[1]);
  const extra = Number(header.match(/RANDOMX_DATASET_EXTRA_SIZE\s+(\d+)/)[1]);
  const argon = Number(header.match(/RANDOMX_ARGON_MEMORY\s+(\d+)/)[1]);
  const scratch = Number(header.match(/RANDOMX_SCRATCHPAD_L3\s+(\d+)/)[1]);
  assert.equal(FULL_DATASET_BYTES, base + extra);
  assert.equal(CACHE_BYTES, argon * 1024);
  assert.equal(SCRATCH_BYTES, scratch);
  assert.equal(LIGHT_THREAD_BYTES, CACHE_BYTES + SCRATCH_BYTES);
});

test('enough free memory starts the fast mode and says nothing extra', () => {
  const choice = chooseHashMode(fastBytes(1));
  assert.equal(choice.mode, 'jit-full');
  assert.equal(choice.line, null);
  assert.equal(main.includes('fitPlan('), true);
  assert.equal(main.split('os.freemem()').length - 1, 1);
  assert.equal(main.includes(`${SETTER}(plan.mode)`), true);
  assert.equal(main.includes(`${SETTER}('jit')`), false);
  assert.equal(main.includes(`${SETTER}('jit-full')`), false);
});

test('too little free memory starts the light mode and says so in one line', () => {
  const choice = chooseHashMode(fastBytes(1) - 1);
  assert.equal(choice.mode, 'jit');
  assert.equal(choice.line, LINE);
  assert.equal(choice.line.includes('\n'), false);
  assert.equal(choice.line.includes('H/s'), false);
  assert.equal(chooseHashMode(0).mode, 'jit');
  assert.equal(chooseHashMode(Number.NaN).mode, 'jit');
});
