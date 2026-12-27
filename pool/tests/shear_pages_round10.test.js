// The explorer page, by the round-10 lanes: an answer that says "ask later" (429 past a site
// limit, or 503 and explorer_busy) leaves the figures the page shows as they are, so two pages
// behind one address do not flicker to dashes; a page that cannot reach the pool at all still
// shows dashes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm, status } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const EXPLORER = join(repo, 'pool/public/explorer.html');
const T = Date.now() - 30_000;
const stats = { ok: true, book: 'shear-regtest-q1', height: 14, hashrate: 5_000_000, poolHashrate: 12_000, miners: 2, workerCount: 3, feeBps: 150, uptimeMs: 1000, lastFoundAt: T, nodesOnline: 1, recentBlocks: [] };
const circ = { ok: true, status: 'verified', height: 14, tipHeight: 14, circulating: '1234500000000', potEmitted: '0', hashBonusEmitted: '0', lockedShe: '0', lockedReturnAccrued: '0', lockedReturnMinted: '0', burned: '0' };
const recent = { ok: true, blocks: [{ height: 14, id: 'a1'.repeat(48), time: T }] };

async function shown(page) {
  await page.settle();
  return { circ: page.byId('ex-circulating').textContent, updated: page.byId('ex-updated').textContent, height: page.byId('ex-height')?.textContent };
}

test('ask_later_keeps_figures: a 429 or explorer_busy answer leaves the supply cards and the last block as they were', async () => {
  const page = pageVm(EXPLORER, { answers: { '/api/stats': stats, '/api/explorer/recent': recent, '/api/explorer/circulation': circ } });
  const first = await shown(page);
  assert.notEqual(first.circ, '—');
  assert.notEqual(first.updated, '—');
  for (const later of [status(429, { ok: false }), status(503, { ok: false, reason: 'explorer_busy' })]) {
    page.answers['/api/explorer/circulation'] = later;
    page.answers['/api/explorer/recent'] = later;
    page.answers['/api/stats'] = status(429, { ok: false });
    for (const i of page.intervals) i.fn();
    const after = await shown(page);
    assert.equal(after.circ, first.circ, 'the supply cards kept');
    assert.notEqual(after.updated, '—', 'the last block kept');
    assert.equal(after.height, first.height, 'the stats kept');
  }
  // A pool the page cannot reach: dashes, as before.
  page.answers['/api/explorer/circulation'] = new Error('offline');
  for (const i of page.intervals) i.fn();
  assert.equal((await shown(page)).circ, '—');
});
