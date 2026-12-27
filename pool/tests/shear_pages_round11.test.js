// The pool page and the explorer, by the round-11 lanes, over the answers of the pool's own
// service (shear_http.js): their lists hold the blocks the pool gives as its own and nothing a
// page adds, each with its own found-in time; a figure that is nought and one not given are told
// apart; and a pool that does not answer in time counts as one that could not be read.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm, status } from './support/page_vm.mjs';

const pages = join(dirname(fileURLToPath(import.meta.url)), '../public');
const HOME = join(pages, 'index.html');
const EXPLORER = join(pages, 'explorer.html');
const LISTS = [['index.html', '#recent-txs tbody'], ['explorer.html', '#ex-txs tbody']];
const T = 1_797_811_260_000;
const M = 60_000;
const LEDGER = 'shear-pool-find-ledger-v1';
const idOf = (h) => h.toString(16).padStart(4, '0').repeat(24);
const mine = (height, foundAt, foundInMs) => ({ id: idOf(height), height, foundAt, foundInMs, status: 'pending' });
const RHO = 100_000_000_000n;
const she = (n) => (BigInt(n) * RHO).toString();
const stats = (more = {}) => ({ ok: true, book: 'shear-mainnet-q1', height: 2621, poolHashrate: 51_000, nodesOnline: 2, connections: 3, miners: 1, blocks: 12, lastFoundAt: T, poolNow: T + M, recentBlocks: [], ...more });
const circ = (height, more = {}) => ({ ok: true, status: 'verified', height, tipHeight: height, circulating: she(height), potEmitted: she(height), hashBonusEmitted: '0', lockedShe: '0', lockedReturnAccrued: '0', lockedReturnMinted: '0', ...more });
const answers = (s, more = {}) => ({ '/api/stats': s, '/api/explorer/circulation': circ(2621), '/api/explorer/recent': { ok: true, blocks: [{ height: 2621, id: idOf(2621), time: T }] }, ...more });
const open = async (name, s, more, at) => {
  const p = pageVm(join(pages, name), { answers: answers(s, more), ...at });
  await p.settle();
  return p;
};
const tick = async (p, n = 1) => {
  for (let i = 0; i < n; i++) {
    for (const t of p.intervals) t.fn();
    await p.settle();
  }
};
const send = async (p, fields) => {
  for (const f of ['q-height', 'q-id', 'q-from', 'q-to']) p.byId(f).value = fields[f] ?? '';
  p.byId('tx-search').listeners.submit({ preventDefault() {} });
  await p.settle();
};
const rows = (html) => [...html.matchAll(/<tr>([\s\S]*?)<\/tr>/g)].map((m) => m[1]);
const ids = (html) => rows(html).map((r) => /(?:\/tx\/|\?block=)([0-9a-f]{96})/.exec(r)?.[1] ?? r);
const foundIn = (html) => rows(html).map((r) => /<td>([^<]*)<\/td>/.exec(r)?.[1]);
const words = (p) => [...p.els.values()].map((e) => e.textContent).join(' ');

test('a block a search found has no found-in time, whether or not the pool found it', async () => {
  const own = [mine(2621, T, 2 * M), mine(2620, T - 2 * M, 2 * M)];
  const p = await open('explorer.html', stats({ recentBlocks: own }), { '/api/explorer/search': (q) => ({ ok: true, blocks: [{ height: Number(q.get('height')), id: idOf(Number(q.get('height'))), time: T }] }) }, { kept: { [LEDGER]: JSON.stringify({ 1000: T - 90 * M, 2620: T - 2 * M }) } });
  for (const h of ['2621', '2620', '1500']) {
    await send(p, { 'q-height': h });
    const html = p.body('#ex-txs tbody').innerHTML;
    assert.deepEqual(ids(html), [idOf(Number(h))]);
    assert.deepEqual(foundIn(html), ['—'], h);
  }
});

test('a range the pool refuses is no such search and not a count of nought, and one it is too busy for is busy', async () => {
  for (const [answer, said] of [[status(400, { ok: false, reason: 'bad_query' }), 'no such search'], [status(503, { ok: false, reason: 'explorer_busy' }), 'busy · retrying']]) {
    const p = await open('explorer.html', stats(), { '/api/explorer/search': answer });
    await send(p, { 'q-from': '1', 'q-to': '500' });
    assert.equal(p.byId('tx-status').textContent, said);
    assert.doesNotMatch(p.byId('tx-status').textContent + p.body('#ex-txs tbody').innerHTML, /0 block|No pool blocks/);
  }
});

test('a range the pool gave a part of says so, and where to ask for the rest', async () => {
  const p = await open('explorer.html', stats(), { '/api/explorer/search': { ok: true, partial: true, blocks: [100, 99].map((h) => ({ height: h, id: idOf(h), time: T })) } });
  await send(p, { 'q-from': '1', 'q-to': '100' });
  assert.equal(p.byId('tx-status').textContent, '2 block(s) from 99 to 100 · pool busy: search to 98 for the rest');
});

test('height nought is a height: in the cards, in a row and in its link, and nothing is divided by it', async () => {
  const p = await open('explorer.html', stats({ height: 0, lastFoundAt: null }), { '/api/explorer/circulation': circ(0), '/api/explorer/search': { ok: true, blocks: [{ height: 0, id: idOf(1), time: T }] } });
  assert.equal(p.byId('ex-height').textContent, '0');
  assert.equal(p.byId('ex-circulating').textContent, '0.00000000 SHE · verified at #0');
  assert.equal(p.byId('ex-avg-reward').textContent, '—');
  await send(p, { 'q-height': '0' });
  assert.match(p.body('#ex-txs tbody').innerHTML, new RegExp(`^<tr><td class="mono">0</td><td class="mono"><a href="/explorer\\.html\\?block=${idOf(1)}&amp;height=0">`));
});

test('the average a block is of the supply answer\'s own height, whatever height the stats give', async () => {
  const p = await open('explorer.html', stats({ height: 10 }), { '/api/explorer/circulation': circ(20) });
  assert.equal(p.byId('ex-avg-reward').textContent, '1.00000000 SHE · verified at #20');
});

test('a figure the pool gives as null is a dash on the explorer, and one it gives as nought is nought', async () => {
  const nulls = { height: null, poolHashrate: null, nodesOnline: null };
  const p = await open('explorer.html', stats(nulls), { '/api/explorer/circulation': circ(2621, { circulating: null, potEmitted: null, lockedShe: null, lockedReturnMinted: null }) });
  for (const id of ['ex-height', 'ex-hashrate', 'ex-nodes-online', 'ex-circ-she', 'ex-circulating', 'ex-emitted', 'ex-avg-reward', 'ex-reserve-vault', 'ex-reserve-minted']) assert.equal(p.byId(id).textContent, '—', id);
  assert.equal(p.byId('live-pulse').textContent, 'live · shear-mainnet-q1 · height —');
  assert.doesNotMatch(words(p), /NaN|undefined|\bnull\b/);
  const zero = await open('explorer.html', stats({ poolHashrate: 0, nodesOnline: 0 }));
  assert.equal(zero.byId('ex-hashrate').textContent, '0.0 Rho/s');
  assert.equal(zero.byId('ex-nodes-online').textContent, '0');
});

test('figures whose proofs were not all checked again are shown, and say so', async () => {
  const p = await open('explorer.html', stats(), { '/api/explorer/circulation': circ(2621, { status: 'unproven' }) });
  assert.equal(p.byId('ex-circulating').textContent, '2621.00000000 SHE · unproven at #2621');
});

test('the explorer says it is offline at the second stats read in a row that brings none, also where the answer is to ask later', async () => {
  for (const later of [status(429), status(503, { ok: false, reason: 'explorer_busy' })]) {
    const p = await open('explorer.html', stats());
    const pulse = p.byId('live-pulse');
    for (let round = 0; round < 2; round++) {
      p.answers['/api/stats'] = later;
      await tick(p);
      assert.equal(pulse.textContent, 'live · shear-mainnet-q1 · height 2621', 'one such answer says nothing');
      await tick(p);
      assert.equal(pulse.textContent, 'offline · retrying');
      assert.equal(pulse.classList.contains('stale'), true);
      assert.equal(p.byId('ex-height').textContent, '2621', 'the last figures stay');
      p.answers['/api/stats'] = stats();
      await tick(p);
      assert.equal(pulse.textContent, 'live · shear-mainnet-q1 · height 2621');
      assert.equal(pulse.classList.contains('stale'), false);
    }
  }
});

test('answers to ask later that come after a newer read was painted do not say the pool is away', async () => {
  const p = await open('explorer.html', stats());
  const held = [];
  p.answers['/api/stats'] = () => new Promise((r) => { held.push(() => r(status(429))); });
  await tick(p, 2);
  p.answers['/api/stats'] = stats({ height: 2622 });
  await tick(p);
  assert.equal(held.length, 2);
  for (const give of held) give();
  await p.settle();
  assert.equal(p.byId('live-pulse').textContent, 'live · shear-mainnet-q1 · height 2622');
});

test('the explorer has a place for each figure its script paints, and names the book in one of them', async () => {
  const source = readFileSync(EXPLORER, 'utf8');
  const painted = new Set([...source.matchAll(/setText\('([^']+)'/g), ...source.matchAll(/getElementById\('([^']+)'\)/g), ...source.matchAll(/'(ex-[a-z-]+)': fig\(/g)].map((m) => m[1]));
  assert.ok(painted.size >= 15, [...painted].join());
  for (const id of painted) assert.equal(source.split(`id="${id}"`).length - 1, 1, id);
  const p = await open('explorer.html', stats());
  assert.equal(p.byId('ex-book').textContent, 'Shear mainnet');
});

test('the explorer calls SHE in locks what it is, with no word of a gain', () => {
  const html = readFileSync(EXPLORER, 'utf8');
  assert.match(html, /<div class="label">VAULT · SHE in locks<\/div><div class="value" id="ex-reserve-vault">/);
  assert.doesNotMatch(html, /accruing|interest|\bearn|\byield|annual|\bAPR\b|\bAPY\b/i);
});
