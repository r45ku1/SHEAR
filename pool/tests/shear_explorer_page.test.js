// The explorer page as it runs (support/page_vm.mjs). It says the book the pool serves and no
// other; a figure the pool gave none of is a dash, never a zero; its list of the pool's
// blocks is the pool's own recentBlocks and nothing it made up; its search and its block
// view read the pool's block-only answers (Owner ruling C-1244 card P6); the supply cards are
// painted from the audit's answer each time, whatever became of the stats read, with the
// height they were checked to, and an older answer is never painted over a newer one; and a
// page that could not load at first keeps trying.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm, status } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const HTML = join(repo, 'pool/public/explorer.html');
const source = readFileSync(HTML, 'utf8');
const A = 'a1'.repeat(48);
const B = 'b2'.repeat(48);
const C = 'c3'.repeat(48);
const T = 1_797_811_300_000;
const RHO = 100_000_000_000n;
const she = (n) => (BigInt(n) * RHO).toString();

const stats = (more = {}) => ({ ok: true, book: 'shear-regtest-q1', height: 13, hashrate: 1500, nodesOnline: 2, lastFoundAt: T, recentBlocks: [], ...more });
const circ = (height, more = {}) => ({ ok: true, status: 'verified', height, tipHeight: height, circulating: she(height), potEmitted: she(height), hashBonusEmitted: '0', lockedShe: '0', lockedReturnAccrued: '0', lockedReturnMinted: '0', burned: '0', ...more });
const recent = { ok: true, blocks: [{ height: 13, id: C, time: T }] };
const rowsOf = (html) => [...html.matchAll(/<tr><td class="mono">([^<]*)<\/td>/g)].map((m) => m[1]);

test('the page names the book the pool serves, and a figure the pool gave none of is a dash', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats({ nodesOnline: null, hashrate: null }), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.match(page.byId('live-pulse').textContent, /shear-regtest-q1/);
  assert.doesNotMatch(page.byId('live-pulse').textContent, /mainnet/);
  assert.equal(page.byId('ex-nodes-online').textContent, '—');
  assert.equal(page.byId('ex-hashrate').textContent, '—');
});

test('the list of the pool\'s blocks is its recentBlocks, and nothing the page made up', async () => {
  const found = [
    { id: A, height: 12, foundAt: T - 60_000, foundInMs: 90_000, status: 'pending' },
    { id: B, height: 10, foundAt: T - 240_000, foundInMs: null, status: 'confirmed' },
  ];
  // The tip (13) is another miner's: the pool's lastFoundAt is of 12.
  const page = pageVm(HTML, { answers: { '/api/stats': stats({ recentBlocks: found, lastFoundAt: T - 60_000 }), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['12', '10']);
  assert.match(page.body('#ex-txs tbody').innerHTML, /1m 30s/);
  for (const gone of ['recentTxs', 'localStorage', 'FIND_LEDGER']) assert.equal(source.includes(gone), false, gone);
});

test('the search and the block view read the pool\'s block-only answers', async () => {
  const page = pageVm(HTML, {
    pathname: '/explorer.html',
    search: `?block=${A}&height=12`,
    answers: {
      '/api/stats': stats(),
      '/api/explorer/recent': recent,
      '/api/explorer/circulation': circ(13),
      '/api/explorer/block': (q) => (q.get('id') === A && q.get('height') === '12' ? { ok: true, block: { height: 12, id: A, time: T - 60_000 } } : undefined),
      '/api/explorer/search': (q) => (q.get('height') === '12' ? { ok: true, blocks: [{ height: 12, id: A, time: T - 60_000 }] } : { ok: true, blocks: [] }),
    },
  });
  await page.settle();
  const cli = page.byId('tx-cli').textContent;
  assert.match(cli, /12/);
  assert.match(cli, new RegExp(A));
  page.byId('q-height').value = '12';
  await page.ctx.runSearch();
  await page.settle();
  assert.ok(page.asked.some((a) => a.path === '/api/explorer/search' && a.query === 'height=12'), JSON.stringify(page.asked));
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['12']);
  assert.equal(page.byId('tx-status').textContent, '1 block(s) at height 12');
});

test('the supply cards are painted from the audit each time, whatever became of the stats read', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.equal(page.byId('ex-circulating').textContent, '13.00000000 SHE · verified at #13');
  // The pool cannot be read at all: no figure is left standing.
  page.answers['/api/stats'] = new Error('down');
  page.answers['/api/explorer/circulation'] = new Error('down');
  await page.ctx.loadRecent().catch(() => {});
  await page.settle();
  assert.equal(page.byId('ex-circulating').textContent, '—');
  // The stats read fails, the audit answers: its figures are painted.
  page.answers['/api/explorer/circulation'] = circ(14);
  await page.ctx.loadRecent().catch(() => {});
  await page.settle();
  assert.equal(page.byId('ex-circulating').textContent, '14.00000000 SHE · verified at #14');
});

test('an older answer is never painted over a newer one', async () => {
  let release = null;
  let n = 0;
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  page.answers['/api/explorer/circulation'] = () => {
    n += 1;
    if (n === 1) return new Promise((r) => { release = () => r(circ(20)); });
    return circ(21);
  };
  const slow = page.ctx.loadRecent();
  await page.settle();
  await page.ctx.loadRecent();
  await page.settle();
  assert.equal(page.byId('ex-circulating').textContent, '21.00000000 SHE · verified at #21');
  release();
  await slow;
  await page.settle();
  assert.equal(page.byId('ex-circulating').textContent, '21.00000000 SHE · verified at #21');
});

test('an older answer of the stats or of the newest block is never painted over a newer one', async () => {
  // (A header time ahead of this clock reads 00:00:00, one long past does not.)
  const newest = (time) => ({ ok: true, blocks: [{ height: 13, id: C, time }] });
  for (const [path, id, older, newer, want] of [
    ['/api/stats', 'ex-height', stats({ height: 20 }), stats({ height: 21 }), '21'],
    ['/api/explorer/recent', 'ex-updated', newest(1_000), newest(Date.now() + 3_600_000), '00:00:00'],
  ]) {
    const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
    await page.settle();
    let release = null;
    page.answers[path] = () => (release === null ? new Promise((r) => { release = () => r(older); }) : newer);
    const slow = page.ctx.loadRecent();
    await page.settle();
    await page.ctx.loadRecent();
    await page.settle();
    assert.equal(page.byId(id).textContent, want, path);
    release();
    await slow;
    await page.settle();
    assert.equal(page.byId(id).textContent, want, `${path}: the older answer came last`);
  }
});

test('the rows of a search stay while the stats cannot be read and the search asked again has no answer yet', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/search': { ok: true, blocks: [{ height: 12, id: A, time: T }] } } });
  await page.settle();
  page.byId('q-height').value = '12';
  await page.ctx.runSearch();
  await page.settle();
  page.answers['/api/stats'] = new Error('down');
  page.answers['/api/explorer/search'] = () => new Promise(() => {});
  for (const i of page.intervals) i.fn();
  await page.settle();
  assert.equal(page.byId('live-pulse').textContent, 'offline · retrying');
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['12']);
});

test('a page that could not load at first keeps trying', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': new Error('down'), '/api/explorer/circulation': new Error('down') } });
  await page.settle();
  for (const t of page.timeouts.splice(0)) if (t.ms > 1000) t.fn();
  await page.settle();
  page.answers['/api/stats'] = stats({ height: 7 });
  page.answers['/api/explorer/recent'] = recent;
  page.answers['/api/explorer/circulation'] = circ(7);
  assert.ok(page.intervals.length > 0);
  for (const i of page.intervals) i.fn();
  await page.settle();
  assert.equal(page.byId('ex-height').textContent, '7');
});

test('the page says what its figures are: SHE in locks, rounded down to eight places', () => {
  assert.doesNotMatch(source, /accruing BPS/);
  assert.match(source, /VAULT · SHE in locks/);
  assert.match(source, /rounded down to eight places/);
});

test('the pool pages take their styles and scripts from their own host or the site\'s', () => {
  for (const rel of ['index.html', 'explorer.html', 'miner.html']) {
    const page = readFileSync(join(repo, 'pool/public', rel), 'utf8');
    const named = [...page.matchAll(/<link [^>]*href="([^"]+)"/g), ...page.matchAll(/<script [^>]*src="([^"]+)"/g)].map((m) => m[1]);
    assert.ok(named.length > 0, rel);
    for (const url of named) {
      if (url.startsWith('https://shear.digital/')) continue;
      assert.match(url, /^\/(?!\/)/, `${rel}: ${url}`);
      // (The font sheet is on the host and not in pool/public.)
      if (url !== '/fonts/greatvibes/great-vibes.css') assert.ok(existsSync(join(repo, 'pool/public', url.split('?')[0])), `${rel}: ${url} is not in pool/public`);
    }
  }
});

test('the pulse is painted from the stats as soon as they come, before a slow audit answers', async () => {
  const page = pageVm(HTML, {
    answers: {
      '/api/stats': stats(),
      '/api/explorer/recent': recent,
      '/api/explorer/circulation': () => new Promise(() => {}),
    },
  });
  await page.settle();
  assert.match(page.byId('live-pulse').textContent, /^live · shear-regtest-q1 · height 13$/);
  assert.equal(page.byId('ex-height').textContent, '13');
});

test('the pulse says offline when the stats cannot be read, and live again when they can', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': new Error('down'), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.equal(page.byId('live-pulse').textContent, 'offline · retrying');
  // A part that answers is painted all the same.
  assert.equal(page.byId('ex-circulating').textContent, '13.00000000 SHE · verified at #13');
  page.answers['/api/stats'] = stats();
  for (const i of page.intervals) i.fn();
  await page.settle();
  assert.match(page.byId('live-pulse').textContent, /^live · /);
});

test('every card the pool gave no figure for is a dash: before the first answer, and after a read that failed', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': new Error('down'), '/api/explorer/recent': new Error('down'), '/api/explorer/circulation': new Error('down') } });
  for (const id of ['ex-height', 'ex-hashrate', 'ex-nodes-online', 'ex-updated']) assert.equal(page.byId(id).textContent, '—', `${id} before any answer`);
  assert.doesNotMatch(page.byId('live-pulse').textContent, /^live/);
  await page.settle();
  for (const id of ['ex-height', 'ex-hashrate', 'ex-nodes-online']) assert.equal(page.byId(id).textContent, '—', id);
  page.answers['/api/stats'] = stats({ poolHashrate: 2000 });
  await page.ctx.loadRecent().catch(() => {});
  await page.settle();
  assert.equal(page.byId('ex-height').textContent, '13');
  page.answers['/api/stats'] = new Error('down');
  await page.ctx.loadRecent().catch(() => {});
  await page.settle();
  for (const id of ['ex-height', 'ex-hashrate', 'ex-nodes-online']) assert.equal(page.byId(id).textContent, '—', `${id} after a failed read`);
});

test('the Pool hashrate card is the pool\'s own rate, and rates are written with SI prefixes', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats({ hashrate: 5_000_000, poolHashrate: 12_000 }), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.equal(page.byId('ex-hashrate').textContent, '12.00 kRho/s');
  assert.equal(page.ctx.fmtRate(5_000_000), '5.00 MRho/s');
  assert.equal(page.ctx.fmtRate(7e9), '7.00 GRho/s');
});

test('the genesis block is confirmed in a list of the chain\'s blocks', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/search': { ok: true, blocks: [{ height: 0, id: A, time: T }] } } });
  await page.settle();
  page.byId('q-height').value = '0';
  await page.ctx.runSearch();
  await page.settle();
  assert.match(page.body('#ex-txs tbody').innerHTML, /<td class="mono">0<\/td>[\s\S]*confirmed/);
  assert.doesNotMatch(page.body('#ex-txs tbody').innerHTML, /pending/);
});

test('a search answer that comes late is not painted over a newer search, nor over Clear', async () => {
  const held = [];
  const page = pageVm(HTML, {
    answers: {
      '/api/stats': stats(),
      '/api/explorer/recent': recent,
      '/api/explorer/circulation': circ(13),
      '/api/explorer/search': (q) => new Promise((r) => { held.push({ q: q.toString(), give: () => r({ ok: true, blocks: [{ height: Number(q.get('height')), id: A, time: T }] }) }); }),
    },
  });
  await page.settle();
  page.byId('q-height').value = '5';
  const five = page.ctx.runSearch();
  await page.settle();
  page.byId('q-height').value = '6';
  const six = page.ctx.runSearch();
  await page.settle();
  held[1].give();
  await six;
  held[0].give();
  await five;
  await page.settle();
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['6']);
  // A search in flight when the form is cleared paints nothing.
  page.byId('q-height').value = '7';
  const seven = page.ctx.runSearch();
  await page.settle();
  page.byId('q-height').value = '';
  page.byId('search-reset').listeners.click();
  await page.settle();
  held[2].give();
  await seven;
  await page.settle();
  assert.equal(page.byId('tx-status').textContent, '');
  assert.doesNotMatch(page.body('#ex-txs tbody').innerHTML, /<td class="mono">7<\/td>/);
});

test('a broken supply rule names the block that broke it', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(41, { status: 'mismatch', at: 42 }) } });
  await page.settle();
  assert.equal(page.byId('ex-circulating').textContent, '41.00000000 SHE · mismatch at #42 (checked to #41)');
});

test('the page names the book from the stats alone, and says nothing of a network before it is read', async () => {
  const page = pageVm(HTML, { answers: { '/api/stats': new Error('down') } });
  await page.settle();
  for (const [id, el] of page.els) assert.doesNotMatch(String(el.textContent), /mainnet/, `${id} before any answer`);
  page.answers['/api/stats'] = stats();
  page.answers['/api/explorer/recent'] = recent;
  page.answers['/api/explorer/circulation'] = circ(13);
  await page.ctx.loadRecent();
  await page.settle();
  for (const [id, el] of page.els) assert.doesNotMatch(String(el.textContent), /mainnet/, id);
  assert.equal(page.byId('ex-book').textContent, 'Shear regtest');
  page.answers['/api/stats'] = stats({ book: 'shear-mainnet-q1' });
  await page.ctx.loadRecent();
  await page.settle();
  assert.equal(page.byId('ex-book').textContent, 'Shear mainnet');
});

test('a block view that cannot reach the pool says so and asks again; only the pool\'s 404 is an unknown block', async () => {
  const page = pageVm(HTML, { pathname: '/explorer.html', search: `?block=${A}&height=12`, answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/block': new Error('down') } });
  await page.settle();
  assert.equal(page.byId('tx-cli').textContent, 'offline · retrying');
  page.answers['/api/explorer/block'] = { ok: true, block: { height: 12, id: A, time: T } };
  for (const t of page.timeouts.splice(0)) t.fn();
  for (const i of page.intervals) i.fn();
  await page.settle();
  assert.match(page.byId('tx-cli').textContent, /^height {2}12\n/);
  const gone = pageVm(HTML, { pathname: '/explorer.html', search: `?block=${B}&height=3`, answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await gone.settle();
  assert.equal(gone.byId('tx-cli').textContent, 'unknown block');
});

test('each card and list says what it holds', async () => {
  assert.match(source, /<div class="label">Average pot and hash bonus a block<\/div><div class="value" id="ex-avg-reward">/);
  assert.match(source, /<div class="label">Pot and hash bonus emitted<\/div><div class="value" id="ex-emitted">/);
  assert.doesNotMatch(source, /Confirmed blocks only/);
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/search': { ok: true, blocks: [{ height: 5, id: A, time: T }] } } });
  await page.settle();
  assert.match(page.byId('ex-list-note').textContent, /^Blocks this pool found/);
  page.byId('q-height').value = '5';
  await page.ctx.runSearch();
  await page.settle();
  assert.doesNotMatch(page.byId('ex-list-note').textContent, /this pool found/);
  assert.match(page.byId('ex-list-note').textContent, /^Blocks of the chain/);
});

test('a block link opens the explorer on that block, by its height and id', async () => {
  const found = [{ id: A, height: 12, foundAt: T, foundInMs: null, status: 'pending' }];
  const page = pageVm(HTML, { answers: { '/api/stats': stats({ recentBlocks: found }), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
  await page.settle();
  assert.match(page.body('#ex-txs tbody').innerHTML, new RegExp(`<a href="/explorer\\.html\\?block=${A}&amp;height=12">`));
  assert.doesNotMatch(source, /href=[^>]*\/tx\//);
});

test('the page asks the pool nothing but the question: no cache-busting name in any query', async () => {
  const page = pageVm(HTML, { pathname: '/explorer.html', search: `?block=${A}&height=12`, answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/block': { ok: true, block: { height: 12, id: A, time: T } } } });
  await page.settle();
  assert.ok(page.asked.length >= 4);
  for (const a of page.asked) assert.doesNotMatch(a.query, /(^|&)_=/, `${a.path}?${a.query}`);
});

test('a block view: a 400 or a 404 is an unknown block, asked once; a 429 is busy, and a failed fetch or a 5xx offline, and both are asked again', async () => {
  for (const [name, answer, word, again] of [
    ['a 400', status(400), 'unknown block', 0],
    ['a 404', status(404), 'unknown block', 0],
    // (The site's limit on explorer requests: the pool is there, and asked again later.)
    ['a 429', status(429), 'busy · retrying', 1],
    ['a 503', status(503), 'offline · retrying', 1],
    ['a 500', status(500), 'offline · retrying', 1],
    ['a failed fetch', new Error('down'), 'offline · retrying', 1],
  ]) {
    const page = pageVm(HTML, { pathname: '/explorer.html', search: `?block=${A}&height=12`, answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/block': answer } });
    await page.settle();
    assert.equal(page.byId('tx-cli').textContent, word, name);
    // The block view's own retry is the one timer of two seconds.
    assert.equal(page.timeouts.filter((t) => t.ms === 2000).length, again, `${name}: asked again`);
  }
});

test('the timed refresh runs again only the search the viewer sent, never text typed and not sent', async () => {
  const page = pageVm(HTML, {
    answers: {
      '/api/stats': stats({ recentBlocks: [{ id: B, height: 10, foundAt: T, foundInMs: 90_000, status: 'pending' }] }),
      '/api/explorer/recent': recent,
      '/api/explorer/circulation': circ(13),
      '/api/explorer/search': (q) => ({ ok: true, blocks: [{ height: Number(q.get('height')), id: A, time: T }] }),
    },
  });
  await page.settle();
  const searches = () => page.asked.filter((a) => a.path === '/api/explorer/search').map((a) => a.query);
  const refresh = async () => {
    for (const i of page.intervals) if (i.ms === 2000) i.fn();
    await page.settle();
  };
  // Typed and not sent: the refresh reads the pool's own blocks and asks no search.
  page.byId('q-height').value = '5';
  await refresh();
  assert.deepEqual(searches(), []);
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['10']);
  // Sent: the refresh asks that search again, whatever is typed after it.
  page.byId('tx-search').listeners.submit({ preventDefault() {} });
  await page.settle();
  page.byId('q-height').value = '6';
  await refresh();
  assert.deepEqual(searches(), ['height=5', 'height=5']);
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['5']);
  assert.equal(page.byId('tx-status').textContent, '1 block(s) at height 5');
  // Cleared: the refresh reads the pool's own blocks again.
  page.byId('search-reset').listeners.click();
  await page.settle();
  await refresh();
  assert.deepEqual(searches(), ['height=5', 'height=5']);
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['10']);
});

test('a range search the pool cut short says so, and names where the rest begins', async () => {
  const blocks = [99, 98, 97].map((h) => ({ height: h, id: A, time: T }));
  const page = pageVm(HTML, { answers: { '/api/stats': stats(), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13), '/api/explorer/search': { ok: true, blocks, partial: true } } });
  await page.settle();
  page.byId('q-from').value = '0';
  page.byId('q-to').value = '99';
  await page.ctx.runSearch();
  await page.settle();
  assert.equal(page.byId('tx-status').textContent, '3 block(s) from 97 to 99 · pool busy: search to 96 for the rest');
  assert.deepEqual(rowsOf(page.body('#ex-txs tbody').innerHTML), ['99', '98', '97']);
});

test('a page whose first read and its one early retry fail asks again on its timer, and is filled when the pool answers', async () => {
  let up = false;
  const loose = [];
  const onLoose = (e) => loose.push(e);
  process.on('unhandledRejection', onLoose);
  try {
    const page = pageVm(HTML, { answers: { '/api/stats': () => (up ? stats() : new Error('down')), '/api/explorer/recent': recent, '/api/explorer/circulation': circ(13) } });
    await page.settle();
    assert.equal(page.byId('live-pulse').textContent, 'offline · retrying');
    for (const t of page.timeouts.splice(0)) t.fn();
    await page.settle();
    assert.deepEqual(loose, [], 'the retry that fails is caught');
    for (const i of page.intervals) i.fn();
    await page.settle();
    up = true;
    for (const i of page.intervals) i.fn();
    await page.settle();
    assert.equal(page.byId('ex-height').textContent, '13');
    assert.equal(page.byId('live-pulse').classList.contains('stale'), false);
    assert.deepEqual(loose, []);
  } finally {
    process.off('unhandledRejection', onLoose);
  }
});

const ticks = async (page, n) => {
  for (let i = 0; i < n; i++) {
    for (const t of page.intervals) t.fn();
    await page.settle();
  }
};
const send = async (page, height) => {
  page.byId('q-height').value = height;
  page.byId('tx-search').listeners.submit({ preventDefault() {} });
  await page.settle();
};
const found12 = { ok: true, blocks: [{ height: 12, id: A, time: T }] };
const own = [13, 11].map((height) => ({ height, id: B, foundAt: T, foundInMs: 60_000, status: 'pending' }));

test('a sent search is not painted over by the list of the newest blocks: not when the pool comes back, nor on the timer after it', async () => {
  let up = false;
  const or = (v) => () => (up ? v : new Error('down'));
  const page = pageVm(HTML, { answers: { '/api/stats': or(stats({ recentBlocks: own })), '/api/explorer/recent': or(recent), '/api/explorer/circulation': or(circ(13)), '/api/explorer/search': or(found12) } });
  await page.settle();
  await send(page, '12');
  const painted = [];
  const body = page.body('#ex-txs tbody');
  let html = body.innerHTML;
  Object.defineProperty(body, 'innerHTML', { get: () => html, set: (v) => { html = v; painted.push(rowsOf(v)); } });
  up = true;
  await ticks(page, 3);
  assert.equal(page.byId('ex-height').textContent, '13', 'the cards are filled');
  assert.ok(painted.length >= 2);
  for (const rows of painted) assert.deepEqual(rows, ['12']);
  page.byId('search-reset').listeners.click();
  await page.settle();
  assert.equal(page.byId('q-height').value, '');
  assert.deepEqual(painted.at(-1), ['13', '11'], 'with the search taken back the newest blocks are back');
});

test('the explorer says it is offline when its reads fail, with a search or without, and live again after', async () => {
  for (const height of ['', '12']) {
    let up = true;
    const or = (v) => () => (up ? v : new Error('down'));
    const page = pageVm(HTML, { answers: { '/api/stats': or(stats()), '/api/explorer/recent': or(recent), '/api/explorer/circulation': or(circ(13)), '/api/explorer/search': or(found12) } });
    await page.settle();
    if (height) await send(page, height);
    const pulse = page.byId('live-pulse');
    for (let round = 0; round < 2; round++) {
      up = false;
      await ticks(page, 2);
      assert.equal(pulse.textContent, 'offline · retrying');
      assert.equal(pulse.classList.contains('stale'), true);
      up = true;
      await ticks(page, 1);
      assert.equal(pulse.textContent, 'live · shear-regtest-q1 · height 13');
      assert.equal(pulse.classList.contains('stale'), false);
    }
  }
});

test('a search sent, sent empty or taken back while the pool is away leaves no fault uncaught', async () => {
  const loose = [];
  const onLoose = (e) => loose.push(e);
  process.on('unhandledRejection', onLoose);
  try {
    const page = pageVm(HTML, { answers: {} });
    await page.settle();
    await send(page, '12');
    await send(page, '');
    page.byId('search-reset').listeners.click();
    await page.settle();
    assert.deepEqual(loose, []);
  } finally {
    process.off('unhandledRejection', onLoose);
  }
});
