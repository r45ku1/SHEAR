// The block lists on the pool's pages (support/page_vm.mjs), highest first, and drawn again when a
// new block comes: the explorer's are the ten highest of the blocks the stats service serves
// (`recentBlocks`, shear_http.js) and nothing else; the pool page's "last 10 blocks" are drawn
// from the same, or from a list of blocks named `recentTxs` where the answer holds that instead.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const EXPLORER = join(repo, 'pool/public/explorer.html');
const POOL = join(repo, 'pool/public/index.html');
const T = 1_797_811_300_000;
const idOf = (h) => h.toString(16).padStart(2, '0').repeat(48);
// Twelve blocks the pool found, heights 1 to 12, given out of order.
const found = (top) => Array.from({ length: 12 }, (_, i) => top - i)
  .map((h) => ({ id: idOf(h), height: h, kind: 'block', poolFound: true, at: T - (top - h) * 60_000, foundAt: T - (top - h) * 60_000, foundInMs: 60_000, status: top - h + 1 >= 9 ? 'confirmed' : 'pending' }))
  .sort((x, y) => (x.height % 5) - (y.height % 5) || x.height - y.height);
const stats = (top) => ({ ok: true, book: 'shear-regtest-q1', height: top, hashrate: 1500, poolHashrate: 1500, nodesOnline: 1, miners: 1, workerCount: 1, feeBps: 0, uptimeMs: 1000, lastFoundAt: T, recentTxs: found(top) });
const range = (hi, n) => Array.from({ length: n }, (_, i) => idOf(hi - i));
const idsOf = (html) => [...html.matchAll(/(?:\/tx\/|\?block=)([0-9a-f]{96})">/g)].map((m) => m[1]);
const served = (top) => {
  const { recentTxs, ...rest } = stats(top);
  return { ...rest, recentBlocks: recentTxs.map(({ kind, poolFound, at, ...b }) => b) };
};
const heightsOf = (html) => [...html.matchAll(/height=(\d+)">/g)].map((m) => m[1]);
const heights = (hi) => Array.from({ length: 10 }, (_, i) => String(hi - i));

test('the explorer lists the ten highest of the blocks the stats serve, highest first, and draws them again when a block comes', async () => {
  const page = pageVm(EXPLORER, { answers: { '/api/stats': served(12), '/api/explorer/recent': { ok: true, blocks: [{ height: 12, id: idOf(12), time: T }] }, '/api/explorer/circulation': { ok: false } } });
  await page.settle();
  assert.deepEqual(heightsOf(page.body('#ex-txs tbody').innerHTML), heights(12));
  page.answers['/api/stats'] = served(13);
  page.answers['/api/explorer/recent'] = { ok: true, blocks: [{ height: 13, id: idOf(13), time: T + 60_000 }] };
  for (const i of page.intervals) if (i.ms === 2000) i.fn();
  await page.settle();
  assert.deepEqual(heightsOf(page.body('#ex-txs tbody').innerHTML), heights(13));
});

test('the explorer reads no list the stats service does not serve', () => {
  const source = readFileSync(EXPLORER, 'utf8');
  assert.equal(source.includes('recentTxs'), false);
  assert.match(source, /recentBlocks/);
});
