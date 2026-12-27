// What the pages that show the pool's totals make of them: the pool page, the explorer and
// SHEARMAP. The pool gives `poolHashrate`, `accepted`, `stale` and `refused` as null from its
// start to their first renewal, and where they have not been renewed for six hours
// (shear_stats.js): each is a dash then, never a zero, and never the network's `hashrate` under
// the pool's name. The answers of the pool as it was before (its totals always figures, and a list
// of the names connected) are painted too, with no name.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { pageVm } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const HOME = join(repo, 'pool/public/index.html');
const EXPLORER = join(repo, 'pool/public/explorer.html');
const T = 1_797_811_300_000;
const NETWORK = 5_000_000;
const TOTALS = { poolHashrate: 12_000, accepted: 41, stale: 2, refused: 3 };
const NONE = { poolHashrate: null, accepted: null, stale: null, refused: null };
const stats = (more) => ({ ok: true, book: 'shear-mainnet-q1', height: 13, hashrate: NETWORK, miners: 2, connections: 3, workerCount: 3, blocks: 4, feeBps: 100, uptimeMs: 1000, poolNow: T, lastFoundAt: null, recentBlocks: [], ...more });
// An answer without the four fields at all.
const LEFT_OUT = {};
// The pool as it was before.
const BEFORE = { ...TOTALS, poolHashrate: 12_345.678, connectedMiners: [{ tag: 'some-rig', connections: 1, hashrate: 777, accepted: 1013 }] };
const cells = (html) => [...html.matchAll(/<td>([^<]*)<\/td>/g)].map((m) => m[1]);
const textOf = (page) => [...page.els.values()].map((e) => `${e.textContent} ${e.innerHTML}`).join(' ') + ['#miners tbody', '#miner-rows tbody', '#recent-txs tbody', '#ex-txs tbody'].map((s) => page.body(s).innerHTML).join(' ');

test('the explorer: its Pool hashrate is the pool\'s own, a dash where the pool tells none and before the first answer', async () => {
  for (const [name, more, rate] of [
    ['none told', NONE, '—'],
    ['left out', LEFT_OUT, '—'],
    ['told', TOTALS, '12.00 kRho/s'],
    ['no work in six hours', { ...TOTALS, poolHashrate: 0 }, '0.0 Rho/s'],
    ['the pool before', BEFORE, '12.35 kRho/s'],
  ]) {
    const page = pageVm(EXPLORER, { answers: { '/api/stats': stats(more), '/api/explorer/recent': { ok: true, blocks: [] }, '/api/explorer/circulation': { ok: false } } });
    assert.equal(page.byId('ex-hashrate').textContent, '—', `${name}: before the first answer`);
    await page.settle();
    assert.equal(page.byId('ex-hashrate').textContent, rate, name);
    assert.equal(page.byId('ex-height').textContent, '13', name);
    assert.doesNotMatch(textOf(page), /NaN|undefined|\bnull\b|some-rig|1013/, name);
  }
});

// SHEARMAP's engine (the first part of its script: the feed and the readings; the drawings are
// the parts after it) as the page starts it, over a stand-in for the browser that gives it the
// page's readings and the answers of its feed.
async function shearmap(answer) {
  const script = readFileSync(join(repo, 'dag/shearmap/shearmap.js'), 'utf8');
  const html = readFileSync(join(repo, 'dag/shearmap/index.html'), 'utf8');
  const end = script.indexOf('\n})();\n');
  assert.ok(end > 0 && script.slice(0, end).includes('window.Shear = {'), 'the engine is the first part');
  const els = [...new Set([...html.matchAll(/data-f="(\w+)"/g)].map((m) => m[1]))].map((f) => ({ dataset: { f }, textContent: '' }));
  const document = { hidden: false, documentElement: { dataset: { theme: 'dark' } }, body: { append() {} }, addEventListener() {}, querySelector: () => null, querySelectorAll: (s) => (s === '[data-f]' ? els : []) };
  const answers = { '/api/mempool': { ok: true, tip: 13, pending: 0, nodesOnline: 1 }, '/api/stats': answer, '/api/explorer/circulation': { ok: true, noteCount: 5, height: 13 } };
  const ctx = {
    document, location: { search: '' }, matchMedia: () => ({ matches: false }), MutationObserver: class { observe() {} }, URLSearchParams, AbortController, performance, Intl, WeakMap,
    addEventListener() {}, setInterval: () => 1, clearInterval() {}, setTimeout: () => 1, clearTimeout() {},
    fetch: async (url) => ({ ok: true, status: 200, json: async () => JSON.parse(JSON.stringify(answers[new URL(url).pathname])) }),
  };
  ctx.window = ctx;
  vm.createContext(ctx);
  vm.runInContext(script.slice(0, end + 7), ctx);
  const shown = (f) => els.find((e) => e.dataset.f === f).textContent;
  ctx.Shear.start();
  const first = shown('hashrate');
  for (let i = 0; i < 20; i++) await new Promise((r) => setImmediate(r));
  assert.equal(shown('status'), 'Live');
  assert.equal(shown('height'), '13');
  return { first, rate: shown('hashrate'), all: els.map((e) => e.textContent).join(' ') };
}
