// The explorer and the pool's home page as they run (support/page_vm.mjs), on what the pool's
// answers hold when the pool is busy, slow, down or behind: a sent search does not freeze the
// live parts of the explorer, a search the pool could not answer is not said to be no search,
// a slow search answer is painted, a pending supply figure says why, a failed stats read
// leaves no book or block list standing as if live, and the home page takes a worker name for
// its command only where the pool's own rule takes it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { pageVm, status } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const EXPLORER = join(repo, 'pool/public/explorer.html');
const HOME = join(repo, 'pool/public/index.html');
const A = 'a1'.repeat(48);
const B = 'b2'.repeat(48);
const T = 1_797_811_300_000;
const RHO = 100_000_000_000n;
const she = (n) => (BigInt(n) * RHO).toString();

const stats = (more = {}) => ({ ok: true, book: 'shear-regtest-q1', height: 13, hashrate: 1500, poolHashrate: 1500, nodesOnline: 2, lastFoundAt: T, recentBlocks: [], ...more });
const circ = (height, more = {}) => ({ ok: true, status: 'verified', height, tipHeight: height, circulating: she(height), potEmitted: she(height), hashBonusEmitted: '0', lockedShe: '0', lockedReturnAccrued: '0', lockedReturnMinted: '0', burned: '0', ...more });
const recent = (h) => ({ ok: true, blocks: [{ height: h, id: B, time: T }] });
// [height, status] of each row of the explorer's table.
const rowsOf = (html) => [...html.matchAll(/<tr><td class="mono">([^<]*)<\/td><td class="mono">[\s\S]*?<\/td><td>[^<]*<\/td><td>([^<]*)<\/td>/g)].map((m) => [m[1], m[2]]);
const range = (from, to) => {
  const out = [];
  for (let h = to; h >= from; h--) out.push({ height: h, id: A, time: T });
  return out;
};
const refresh = async (page) => {
  for (const i of page.intervals) if (i.ms === 2000) i.fn();
  await page.settle();
};
const send = async (page, field, value) => {
  page.byId(field).value = value;
  page.byId('tx-search').listeners.submit({ preventDefault() {} });
  await page.settle();
};

test('the timed refresh reads stats, the newest block and the audit while a search is sent, and scores its rows against the tip as it is now', async () => {
  const page = pageVm(EXPLORER, {
    answers: {
      '/api/stats': stats({ height: 13 }),
      '/api/explorer/recent': recent(13),
      '/api/explorer/circulation': circ(13),
      '/api/explorer/search': (q) => ({ ok: true, blocks: range(Number(q.get('from')), Number(q.get('to'))) }),
    },
  });
  await page.settle();
  page.byId('q-from').value = '5';
  await send(page, 'q-to', '8');
  // Rows 6, 7 and 8 have fewer than nine confirmations at tip 13.
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), [['8', '(pending)'], ['7', '(pending)'], ['6', '(pending)'], ['5', 'confirmed']]);
  const from = page.asked.length;
  // The chain goes on to 15.
  page.answers['/api/stats'] = stats({ height: 15 });
  page.answers['/api/explorer/recent'] = recent(15);
  page.answers['/api/explorer/circulation'] = circ(15);
  for (let i = 0; i < 3; i++) await refresh(page);
  const since = page.asked.slice(from).map((a) => a.path);
  for (const path of ['/api/stats', '/api/explorer/circulation', '/api/explorer/recent']) assert.ok(since.includes(path), `${path} asked while a search is sent: ${since}`);
  assert.equal(page.byId('ex-height').textContent, '15');
  assert.equal(page.byId('ex-circulating').textContent, '15.00000000 SHE · verified at #15');
  assert.match(page.byId('live-pulse').textContent, /height 15$/);
  // At tip 15, row 7 has nine confirmations.
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), [['8', '(pending)'], ['7', 'confirmed'], ['6', 'confirmed'], ['5', 'confirmed']]);
  // The pool goes down: the page says so, search or no search.
  page.answers['/api/stats'] = new Error('down');
  await refresh(page);
  assert.equal(page.byId('live-pulse').textContent, 'offline · retrying');
});

test('a search the pool could not answer says busy or offline and is asked again; only a refused one is no such search', async () => {
  for (const [name, answer, word, again] of [
    ['a 400', status(400, { ok: false, reason: 'bad_query' }), 'no such search', null],
    ['a 429', status(429), 'busy · retrying', true],
    // A pool past its explorer budget is busy; any other 5xx is a pool that cannot answer yet.
    ['a 503 explorer_busy', status(503, { ok: false, reason: 'explorer_busy' }), 'busy · retrying', true],
    ['a 503 chain_unread', status(503, { ok: false, reason: 'chain_unread' }), 'offline · retrying', true],
    ['a 502 with no body', status(502, null), 'offline · retrying', true],
    ['a failed fetch', new Error('down'), 'offline · retrying', true],
  ]) {
    const page = pageVm(EXPLORER, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent(13), '/api/explorer/circulation': circ(13), '/api/explorer/search': answer } });
    await page.settle();
    await send(page, 'q-height', '5');
    assert.equal(page.byId('tx-status').textContent, word, name);
    if (again) {
      // The table holds no row, and does not say the pool has found no blocks.
      assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), [], name);
      assert.doesNotMatch(page.body('#ex-txs tbody').innerHTML, /No pool blocks yet/, name);
      // The next refresh asks again, and paints the answer that comes.
      page.answers['/api/explorer/search'] = { ok: true, blocks: [{ height: 5, id: A, time: T }] };
      await refresh(page);
      assert.equal(page.byId('tx-status').textContent, '1 block(s) at height 5', `${name}: asked again`);
    }
  }
});

test('a search answer slower than the refresh is painted: no new asking of it goes out while one is out', async () => {
  const held = [];
  const page = pageVm(EXPLORER, {
    answers: {
      '/api/stats': stats(),
      '/api/explorer/recent': recent(13),
      '/api/explorer/circulation': circ(13),
      '/api/explorer/search': () => new Promise((r) => { held.push(() => r({ ok: true, blocks: [{ height: 5, id: A, time: T }] })); }),
    },
  });
  await page.settle();
  await send(page, 'q-height', '5');
  // The answer takes longer than the two-second refresh, several times over.
  for (let i = 0; i < 3; i++) await refresh(page);
  assert.equal(page.asked.filter((a) => a.path === '/api/explorer/search').length, 1);
  held[0]();
  await page.settle();
  assert.equal(page.byId('tx-status').textContent, '1 block(s) at height 5');
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), [['5', 'confirmed']]);
  // Its answer in, the refresh asks it again.
  await refresh(page);
  assert.equal(page.asked.filter((a) => a.path === '/api/explorer/search').length, 2);
});

test('a pending supply figure says why, in plain words: a figure of a branch the chain has left is not shown as the chain\'s', async () => {
  for (const [reason, words] of [
    ['branch_left', 'branch left'],
    ['pool_behind', 'pool behind'],
    ['replay_behind', 'replay behind'],
    ['chain_unread', 'chain not read'],
    ['fetch_failed', 'next block not fetched'],
    ['no_block', 'no next block'],
    ['lean_body', 'block came without its body'],
    ['no_verdict', 'block not judged'],
  ]) {
    const page = pageVm(EXPLORER, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent(13), '/api/explorer/circulation': circ(120, { status: 'pending', reason }) } });
    await page.settle();
    assert.equal(page.byId('ex-circulating').textContent, `120.00000000 SHE · pending at #120 (${words})`, reason);
  }
  // A word the page does not know adds nothing; a verified figure has no reason.
  const odd = pageVm(EXPLORER, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent(13), '/api/explorer/circulation': circ(120, { status: 'pending', reason: 'toString' }) } });
  await odd.settle();
  assert.equal(odd.byId('ex-circulating').textContent, '120.00000000 SHE · pending at #120');
});

test('after a failed stats read the explorer names no book and lists no block as if live, and paints them again when it can read', async () => {
  const found = [{ id: A, height: 12, foundAt: T, foundInMs: 90_000, status: 'confirmed' }];
  const page = pageVm(EXPLORER, { answers: { '/api/stats': stats({ book: 'shear-mainnet-q1', recentBlocks: found }), '/api/explorer/recent': recent(13), '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.equal(page.byId('ex-book').textContent, 'Shear mainnet');
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), [['12', 'confirmed']]);
  page.answers['/api/stats'] = new Error('down');
  await refresh(page);
  assert.equal(page.byId('ex-book').textContent, '—');
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), []);
  assert.doesNotMatch(page.body('#ex-txs tbody').innerHTML, /confirmed|No pool blocks yet/);
  assert.match(page.body('#ex-txs tbody').innerHTML, /offline · retrying/);
  page.answers['/api/stats'] = stats({ book: 'shear-mainnet-q1', recentBlocks: found });
  await refresh(page);
  assert.equal(page.byId('ex-book').textContent, 'Shear mainnet');
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), [['12', 'confirmed']]);
});
