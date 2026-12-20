// Tests that import deleted pool modules cannot run. They are removed, not repaired.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const gone = [
  'pool/tests/test_pool_find_table.js',
  'pool/tests/test_warm_login_restamp_v12.js',
  'pool/tests/test_block_seek_plan_v12.js',
  'pool/tests/test_seal_error_label_v12.js',
  'sheark-miner/tests/c1120_support.mjs',
  'sheark-miner/tests/test_c1120_build_thread_priority_v12.js',
  'sheark-miner/tests/test_c1120_hash_priority_v12.js',
  'sheark-miner/tests/test_c1120_header_check_bench_v12.js',
  'sheark-miner/tests/test_c1120_share_latency_v12.js',
  'sheark-miner/tests/test_c1120_wallet_hash_buffer_v12.js',
];

test('pool tests that import deleted modules are removed', () => {
  for (const rel of gone) assert.equal(existsSync(join(repo, rel)), false, rel);
});
