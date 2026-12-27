// The pool page and the explorer over the answers a pool gives itself (shear_http.js), with no
// other service between: its blocks are in `recentBlocks` and `blocks`, and its SHE figures in
// rho as decimal text. Nothing it does not tell is shown as nought.
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm, status } from './support/page_vm.mjs';

const pages = join(dirname(fileURLToPath(import.meta.url)), '../public');
const T = 1_797_811_300_000;
const TOP = 2621;
const idOf = (h) => h.toString(16).padStart(4, '0').repeat(24);
const stats = { ok: true, book: 'shear-mainnet-q1', height: TOP, poolHashrate: 51_000, nodesOnline: 2, connections: 3, miners: 1, blocks: 12, lastFoundAt: T, recentBlocks: Array.from({ length: 10 }, (_, i) => ({ id: idOf(TOP - i), height: TOP - i, foundAt: T - i * 120_000, foundInMs: 120_000, status: i < 8 ? 'pending' : 'confirmed' })) };
const circulation = { ok: true, network: 'shear-mainnet-q1', status: 'verified', height: TOP, tipHeight: TOP, circulating: '262114752658752', potEmitted: '262100000000000', hashBonusEmitted: '14752658752', lockedShe: '14070318530716', lockedReturnAccrued: '1000', lockedReturnMinted: '0' };
const block = (h) => ({ height: h, id: idOf(h), time: T - (TOP - h) * 120_000 });
const recent = { ok: true, blocks: [block(TOP), block(TOP - 1)] };
const answers = (more = {}) => ({ '/api/stats': stats, '/api/explorer/circulation': circulation, '/api/explorer/recent': recent, ...more });
const idsOf = (html) => [...html.matchAll(/(?:\/tx\/|\?block=)([0-9a-f]{96})(?:"|&amp;)/g)].map((m) => m[1]);
const tens = Array.from({ length: 10 }, (_, i) => idOf(TOP - i));
const explorer = (more, at) => pageVm(join(pages, 'explorer.html'), { answers: answers(more), ...at });

const CARDS = ['ex-circ-she', 'ex-circulating', 'ex-emitted', 'ex-reserve-vault', 'ex-avg-reward', 'ex-reserve-minted', 'ex-note-count'];
const send = async (p, fields) => {
  for (const f of ['q-height', 'q-id', 'q-from', 'q-to']) p.byId(f).value = fields[f] ?? '';
  p.byId('tx-search').listeners.submit({ preventDefault() {} });
  await p.settle();
};
const localTime = (ms) => {
  const d = new Date(ms);
  const two = (v) => String(v).padStart(2, '0');
  return `${two(d.getDate())}-${two(d.getMonth() + 1)}-${d.getFullYear()} : ${two(d.getHours())}:${two(d.getMinutes())}:${two(d.getSeconds())}`;
};
const view = (h) => `height  ${h}\nid      ${idOf(h)}\ntime    ${localTime(block(h).time)}`;

test('the explorer shows the pool\'s supply figures in SHE, to eight places and never rounded up, with the height they were checked to', async () => {
  const p = explorer();
  await p.settle();
  const at = (she) => `${she} SHE · verified at #2621`;
  assert.deepEqual(CARDS.map((id) => p.byId(id).textContent), [at('2621.14752658'), at('2621.14752658'), at('2621.14752658'), at('140.70318530'), at('1.00005628'), at('0.00000000'), '—']);
  assert.notEqual(p.byId('ex-updated').textContent, '—');
});

test('a supply figure the pool does not tell is a dash, never nought', async () => {
  for (const circ of [{ ...circulation, status: 'other' }, { ok: false }, status(503), { ok: true, status: 'verified' }]) {
    const p = explorer({ '/api/explorer/circulation': circ });
    await p.settle();
    for (const id of CARDS) assert.equal(p.byId(id).textContent, '—', id);
  }
});

test('the explorer\'s search lists the blocks the pool gives, and a search the pool refuses is no such search and no sign that it is away', async () => {
  const p = explorer({ '/api/explorer/search': (q) => (q.get('height') === '2600' ? { ok: true, blocks: [block(2600)] } : status(400)) });
  await p.settle();
  await send(p, { 'q-height': '2600' });
  assert.deepEqual(idsOf(p.body('#ex-txs tbody').innerHTML), [idOf(2600)]);
  assert.equal(p.byId('tx-status').textContent, '1 block(s) at height 2600');
  await send(p, { 'q-height': 'x' });
  for (let i = 0; i < 3; i++) {
    for (const t of p.intervals) t.fn();
    await p.settle();
  }
  assert.match(p.byId('live-pulse').textContent, /^live /);
  assert.equal(p.byId('tx-status').textContent, 'no such search');
});

test('an address /tx/<id> opens its block, asked for by its id alone; one that can be no block is unknown and is not asked for', async () => {
  const blocks = { '/api/explorer/block': (q) => (q.get('id') === idOf(2600) ? { ok: true, block: block(2600) } : status(404)) };
  const asks = (p) => p.asked.filter((a) => a.path === '/api/explorer/block').map((a) => a.query);
  const p = explorer(blocks, { pathname: `/tx/${idOf(2600)}` });
  await p.settle();
  assert.equal(p.byId('tx-cli').textContent, view(2600));
  assert.deepEqual(asks(p), [`id=${idOf(2600)}`]);
  const none = explorer(blocks, { pathname: `/tx/${idOf(1)}` });
  await none.settle();
  assert.equal(none.byId('tx-cli').textContent, 'unknown block');
  for (const pathname of ['/tx/abc', '/tx/%', `/tx/${idOf(2600)}00`]) {
    const bad = explorer(blocks, { pathname });
    await bad.settle();
    assert.equal(bad.byId('tx-cli').textContent, 'unknown block', pathname);
    assert.deepEqual(asks(bad), [], pathname);
  }
  // Any other address names no block.
  const plain = explorer(blocks, { pathname: '/explorer.html' });
  await plain.settle();
  assert.equal(plain.byId('tx-cli').textContent, 'select a confirmed block');
  assert.deepEqual(asks(plain), []);
});

test('the explorer\'s own links name a page the pool\'s site has, and open their block by its id and height', async () => {
  const p = explorer({ '/api/explorer/search': { ok: true, blocks: [block(100)] } });
  await p.settle();
  const href = () => /href="([^"]+)"/.exec(p.body('#ex-txs tbody').innerHTML)[1];
  assert.equal(href(), `/explorer.html?block=${idOf(TOP)}&amp;height=${TOP}`);
  // A block a search found, far below the last ones, has its height in its link too.
  await send(p, { 'q-height': '100' });
  assert.equal(href(), `/explorer.html?block=${idOf(100)}&amp;height=100`);
  const at = new URL(href().replaceAll('&amp;', '&'), 'https://pool.example');
  // (The service finds a block by its id alone only among the newest.)
  const one = explorer({ '/api/explorer/block': (q) => (q.get('id') === idOf(100) && q.get('height') === '100' ? { ok: true, block: block(100) } : status(404)) }, { pathname: at.pathname, search: at.search });
  await one.settle();
  assert.equal(one.byId('tx-cli').textContent, view(100));
});
