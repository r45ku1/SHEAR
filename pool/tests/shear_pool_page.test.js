// The pool's home page as it is served and as it runs (support/page_vm.mjs). Its figures are the
// pool's own answer: the book it names is the stats' book, and a figure the pool gave none of is
// a dash. Its rate and its totals are in shear_page_rates.test.js, its list of blocks in
// shear_explorer_last_blocks.test.js.
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const HTML = join(repo, 'pool/public/index.html');
const T = 1_797_811_300_000;
const stats = (more = {}) => ({ ok: true, book: 'shear-regtest-q1', height: 13, hashrate: 5_000_000, poolHashrate: 12_000, miners: 2, connections: 3, workerCount: 3, feeBps: 150, uptimeMs: 1000, lastFoundAt: T, recentBlocks: [], ...more });

test('the pool page asks the pool for its stats and for nothing else', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats() } });
  await page.settle();
  assert.ok(page.asked.length >= 1);
  for (const a of page.asked) assert.equal(a.path, '/api/stats');
});
