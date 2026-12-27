// The site templates, by the round-9 lanes: a path the pool answers is handed to it only with
// the methods it answers there; one explorer viewer
// takes about a tenth of the explorer's budget, and the explorer page still works at that
// limit; and the uncached paths have a ceiling for all viewers together, within the pool's
// own budgets.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const SITES = ['deploy/nginx-pool.shear.digital.conf', 'pool/deploy/nginx-mypool.site.conf'];
const CACHE = 'deploy/nginx-shear-stats-cache.conf';

// The locations of an nginx file, comments left out, with a block inside them (limit_except)
// kept in the body: { kind, path, body }.
function locations(conf) {
  const text = conf.replace(/#[^\n]*/g, '');
  const out = [];
  for (const m of text.matchAll(/^\s*location (?:(=|\^~|~\*?) )?("[^"]+"|\S+) \{/gm)) {
    let depth = 0;
    let at = m.index + m[0].length - 1;
    const start = at + 1;
    for (; at < text.length; at++) {
      if (text[at] === '{') depth++;
      else if (text[at] === '}' && --depth === 0) break;
    }
    out.push({ kind: m[1] ?? '', path: m[2], body: text.slice(start, at) });
  }
  return out;
}
const proxied = (conf) => locations(conf).filter((l) => /^\s*proxy_pass /m.test(l.body));
const cached = (l) => /^\s*proxy_cache\s+(?!off)/m.test(l.body);

// The zones of the shared file: name -> { key, rate (requests a second) }.
function zones() {
  const out = new Map();
  for (const m of read(CACHE).matchAll(/^limit_req_zone (\$\w+) zone=(\w+):\d+[km] rate=(\d+)r\/(s|m);$/gm)) {
    out.set(m[2], { key: m[1], rate: Number(m[3]) / (m[4] === 'm' ? 60 : 1) });
  }
  return out;
}
// The limits of a location: [{ zone, burst }], in order.
const limitsOf = (l) => [...l.body.matchAll(/^\s*limit_req zone=(\w+) burst=(\d+) nodelay;$/gm)].map((m) => ({ zone: m[1], burst: Number(m[2]) }));

test('prot_p2_3_methods: every path a site hands the pool takes only the methods the pool answers there', () => {
  // The stats service answers GET on its paths (HEAD rides with GET in
  // limit_except), and POST on /api/miner/<tag>/receipts and /api/mineview/challenge alone
  // (pool/src/shear_http.js): nginx turns every other method away itself.
  const want = new Map([
    ['/api/stats', 'GET'],
    ['/api/mempool', 'GET'],
    ['/api/explorer/circulation', 'GET'],
    ['/api/explorer/recent', 'GET'],
    ['/api/explorer/search', 'GET'],
    ['/api/explorer/block', 'GET'],
    ['/api/miner/', 'GET POST'],
    // (Round 10: a pickup box's receipts, with a ceiling of their own.)
    ['"^/api/miner/[^/]+/receipts$"', 'GET POST'],
    ['/api/mineview/challenge', 'POST'],
  ]);
  for (const rel of SITES) {
    const passed = proxied(read(rel));
    assert.equal(passed.length, want.size, rel);
    for (const l of passed) {
      const where = `${rel} ${l.path}`;
      assert.ok(want.has(l.path), where);
      const guard = [...l.body.matchAll(/^\s*limit_except ([A-Z ]+?) \{\s*deny all;\s*\}$/gm)];
      assert.equal(guard.length, 1, `${where}: one limit_except that denies all else`);
      assert.equal(guard[0][1].split(/\s+/).sort().join(' '), want.get(l.path), where);
    }
    // The cached path takes GET (and HEAD) only: the cache answers every one of them.
    const stats = passed.find((l) => l.path === '/api/stats');
    assert.ok(stats && cached(stats), `${rel}: /api/stats is cached`);
  }
});

test('explorer_viewer_tenth: one explorer viewer takes about a tenth of the explorer\'s budget, and the explorer page still works at that limit', async () => {
  const { EXPLORER_MS_PER_SEC, EXPLORER_BURST_MS, EXPLORER_REQUEST_MS } = await import('../src/shear_http.js');
  const all = zones();
  // The paths whose answers read blocks of the chain at each request (each at most one
  // request's share, EXPLORER_REQUEST_MS), and the circulation answer, which the pool works out
  // on its own budget (a read of it takes the explorer's only where none is worked out yet).
  const READS = ['/api/explorer/recent', '/api/explorer/search', '/api/explorer/block'];
  const CIRC = '/api/explorer/circulation';
  const zoneOf = new Map();
  for (const rel of SITES) {
    for (const l of proxied(read(rel)).filter((x) => x.path.startsWith('/api/explorer/'))) {
      const lim = limitsOf(l);
      assert.ok(lim.length >= 1, `${rel} ${l.path}: limit_req`);
      const z = all.get(lim[0].zone);
      assert.ok(z, `${rel} ${l.path}: zone ${lim[0].zone}`);
      // The first limit is the viewer's own (counted as the explorer counts a viewer).
      assert.equal(z.key, '$shear_explorer_key', `${rel} ${l.path}`);
      const seen = zoneOf.get(l.path);
      if (seen) assert.deepEqual(seen, lim[0], `${l.path}: both templates alike`);
      zoneOf.set(l.path, lim[0]);
    }
  }
  for (const p of [...READS, CIRC]) assert.ok(zoneOf.has(p), p);
  const reads = zoneOf.get(READS[0]);
  for (const p of READS) assert.deepEqual(zoneOf.get(p), reads, `${p} shares one zone with the other block reads`);
  const circ = zoneOf.get(CIRC);
  assert.notEqual(circ.zone, reads.zone, 'the circulation answer has a zone of its own');
  // One viewer at the limit of the block reads: a tenth of what comes back each second, and a
  // tenth of the burst at once.
  const r = all.get(reads.zone).rate;
  assert.ok(r * EXPLORER_REQUEST_MS <= EXPLORER_MS_PER_SEC / 10, `block reads: ${r} r/s x ${EXPLORER_REQUEST_MS} ms`);
  assert.ok((reads.burst + 1) * EXPLORER_REQUEST_MS <= EXPLORER_BURST_MS / 10, `block reads: burst ${reads.burst}`);
  // With the circulation answer too, where none is worked out yet: still about a tenth.
  const c = all.get(circ.zone).rate;
  assert.ok((r + c) * EXPLORER_REQUEST_MS <= (EXPLORER_MS_PER_SEC * 3) / 20, `all explorer paths: ${r + c} r/s`);
  assert.ok(c <= r / 2 && circ.burst <= reads.burst, `circulation: ${c} r/s, burst ${circ.burst}`);

  // The explorer page (pool/public/explorer.html): what one open page asks of each zone.
  const page = read('pool/public/explorer.html');
  const fnBody = (name) => {
    const at = page.indexOf(`async function ${name}(`);
    assert.ok(at >= 0, name);
    const next = page.indexOf('\n    async function ', at + 1);
    return page.slice(at, next < 0 ? undefined : next);
  };
  const asked = (text) => [...text.matchAll(/fetchJson\('(\/explorer\/[a-z]+)/g)].map((m) => `/api${m[1]}`);
  const load = asked(fnBody('loadRecent'));
  assert.deepEqual(load.sort(), [CIRC, '/api/explorer/recent'].sort(), 'loadRecent asks the circulation and the newest blocks');
  assert.deepEqual(asked(fnBody('searchFor')), ['/api/explorer/search']);
  assert.deepEqual(asked(fnBody('openBlock')), ['/api/explorer/block']);
  const tick = page.match(/setInterval\(function \(\) \{([\s\S]*?)\}, (\d+)\);/);
  assert.ok(tick && /loadRecent\(\)/.test(tick[1]) && /searchFor\(/.test(tick[1]), 'the page reads again on a timer');
  const every = Number(tick[2]) / 1000;
  const retry = page.match(/setTimeout\(function \(\) \{ loadRecent\(\)\.catch\(function \(\) \{\}\); \}, (\d+)\);/);
  assert.ok(retry && Number(retry[1]) < Number(tick[2]), 'a first read that fails is asked again once before the timer');
  const need = (zone, list) => list.filter((p) => zoneOf.get(p).zone === zone).length;
  for (const { zone, burst } of [reads, circ]) {
    // Each tick: loadRecent's paths, and the sent search again once its last asking is answered.
    const steady = need(zone, [...load, '/api/explorer/search']) / every;
    assert.ok(steady <= all.get(zone).rate, `${zone}: the page asks ${steady} a second`);
    // At open: loadRecent, its one retry, a block named in the page's address, and a search.
    const atOpen = need(zone, [...load, ...load, '/api/explorer/block', '/api/explorer/search']);
    assert.ok(atOpen <= burst + 1, `${zone}: the page asks ${atOpen} at once`);
  }
});

test('all_viewer_ceiling: the uncached paths have a ceiling for all viewers together, within the pool\'s own budgets', async () => {
  const { EXPLORER_MS_PER_SEC } = await import('../src/shear_http.js');
  const { PORT_CHECK_MS_PER_SEC, PORT_MINER_MS_PER_SEC } = await import('../src/shear_fair.js');
  // The thread time one answer of the stats service takes (an HTTP request read, a small JSON
  // answer written): well above what it is measured at (30-60 us), so the bound holds with room.
  const ANSWER_MS = 0.25;
  const all = zones();
  const ceilings = new Set();
  for (const rel of SITES) {
    for (const l of proxied(read(rel))) {
      const where = `${rel} ${l.path}`;
      const lim = limitsOf(l);
      if (cached(l)) {
        // The cache answers all but one read a second: a ceiling there would hold back the
        // pages it answers.
        assert.equal(lim.length, 1, where);
        continue;
      }
      assert.equal(lim.length, 2, `${where}: a viewer's limit and one for all viewers`);
      const z = all.get(lim[1].zone);
      assert.ok(z, `${where}: zone ${lim[1].zone}`);
      // A key that is the same for every request: one count for all viewers.
      assert.equal(z.key, '$server_name', `${where}: ${z.key}`);
      assert.ok(lim[1].burst >= 2 * z.rate && lim[1].burst <= 4 * z.rate, `${where}: burst ${lim[1].burst}`);
      assert.match(l.body, /^\s*limit_req_status 429;$/m, where);
      ceilings.add(lim[1].zone);
    }
  }
  assert.ok(ceilings.size >= 1);
  // Every ceiling's answers, and the explorer's reads, fit in half of what the port leaves the
  // thread above the miners' floor: the rest is the node's peers'.
  let ms = EXPLORER_MS_PER_SEC;
  for (const z of ceilings) ms += all.get(z).rate * ANSWER_MS;
  const room = (PORT_CHECK_MS_PER_SEC - PORT_MINER_MS_PER_SEC) / 2;
  assert.ok(ms <= room, `${ms} ms a second against ${room}`);
  // And a ceiling is no lower than many open pages need: an explorer page makes one and a half
  // reads a second. (A miner page makes none: miner_page_asks_nothing, below.)
  for (const z of ceilings) assert.ok(all.get(z).rate >= 75, `${z}: ${all.get(z).rate} r/s`);
});

test('the templates, the shared file and README.txt say the limits the zones hold', () => {
  const all = zones();
  const cache = read(CACHE).replace(/\s+/g, ' ');
  const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
  // No text left of the explorer's old five a second.
  for (const [rel, text] of [[CACHE, cache], ['pool/pack/README.txt', txt], ...SITES.map((rel) => [rel, read(rel).replace(/\s+/g, ' ')])]) {
    assert.doesNotMatch(text, /five a second|the explorer's five|twenty at once/, rel);
  }
  assert.equal(all.get('shear_explorer').rate, 1);
  assert.match(txt, /one a second for the explorer's block answers/);
  assert.match(txt, /for all viewers together/);
  assert.match(cache, /for all viewers together/);
});

// The miner page shows no figure of a name (Owner ruling FS-8), so it asks the stats service
// nothing: however many are open, they take none of the ceiling for all viewers.
test('miner_page_asks_nothing: a miner page has no read and no timer, and the templates say so', () => {
  const page = read('pool/public/miner.html');
  assert.doesNotMatch(page, /fetch\(|XMLHttpRequest|setInterval|setTimeout|\/api\//);
  for (const rel of SITES) {
    const text = read(rel).replace(/\n\s*#/g, ' ').replace(/\s+/g, ' ');
    assert.match(text, /The miner page, for any other tag \(a worker name\): the page asks the stats service nothing/, rel);
    assert.ok(proxied(read(rel)).some((l) => l.path === '/api/miner/'), `${rel} /api/miner/`);
  }
  assert.doesNotMatch(read(CACHE).replace(/\n\s*#/g, ' ').replace(/\s+/g, ' '), /miner page (reads|asks)|a miner page until/i);
});
