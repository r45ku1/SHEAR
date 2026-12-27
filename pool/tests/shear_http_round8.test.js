// The stats service, by the round-8 lanes: one request takes at most a share of the explorer's
// budget, so one viewer's range searches leave every other viewer answered; the /api/stats
// chain figures worked out from a read that failed are not kept; and a worker named
// `receipts` reads its own counts on a pool with pickup boxes.
import test from 'node:test';
import assert from 'node:assert/strict';

// The explorer's budget is kept by performance.now(). The two tests of one request's share move
// that clock by hand, by exactly what each read is said to take, so what a read costs is the same
// on a machine with other work: moved(t) starts it, busy(ms) moves it. It moves by nothing else,
// so nothing of the budget comes back between two requests.
let hand = null;
const moved = (t) => {
  hand = performance.now();
  t.mock.method(performance, 'now', () => hand);
};
const busy = (ms) => {
  hand += ms;
};
const ID = (h) => Buffer.alloc(48, h % 256);
// A chain of `tip` blocks whose heads cost `ms` each to read.
function chain({ tip = 500, ms = 0 } = {}) {
  const view = {
    reads: 0,
    height: tip,
    index: new Map(),
    at(h) {
      if (ms > 0) busy(ms);
      view.reads += 1;
      return { id: ID(h), timeMs: BigInt(1_797_811_200_000 + h * 90_000) };
    },
    get tip() {
      return { id: ID(view.height), timeMs: BigInt(1_797_811_200_000 + view.height * 90_000) };
    },
    mempool: { size: 0 },
  };
  return view;
}
const plainStats = { pool: () => ({ ok: true, recentBlocks: [], hashrate: 0 }), miner: () => null };
async function serve(opts) {
  const { startStatsHttp } = await import('../src/shear_http.js');
  const http = await startStatsHttp({ stats: plainStats, port: 0, ...opts });
  const get = async (path) => {
    const res = await fetch(`http://127.0.0.1:${http.port}${path}`);
    return { status: res.status, json: await res.json() };
  };
  return { http, get };
}

test('one_request_share: one viewer\'s range searches, five a second and more, leave the other viewers and the circulation answer answered', async (t) => {
  moved(t);
  const { EXPLORER_REQUEST_MS, EXPLORER_MS_PER_SEC, EXPLORER_BURST_MS, EXPLORER_RANGE_MAX } = await import('../src/shear_http.js');
  const node = chain({ ms: 0.3 });
  // A supply answer worked out once for each tip, within the explorer's budget.
  let seen = -1;
  let memo = null;
  const supply = {
    read(spend) {
      if (seen === node.height) return memo;
      return spend(() => {
        busy(0.3);
        seen = node.height;
        memo = { ok: true, tipHeight: node.height };
        return memo;
      });
    },
  };
  const { http, get } = await serve({ node, supply });
  try {
    for (let i = 0; i < 25; i++) {
      const r = await get('/api/explorer/search?from=0&to=99');
      assert.equal(r.status, 200, `search ${i}: ${JSON.stringify(r.json)}`);
      const hs = r.json.blocks.map((b) => b.height);
      // Newest first, from the top of the range, with no gap; cut short and said so.
      assert.ok(hs.length >= 1 && hs.length < EXPLORER_RANGE_MAX, `search ${i} read ${hs.length}`);
      assert.deepEqual(hs, hs.map((_, j) => 99 - j));
      assert.equal(r.json.partial, true);
    }
    // Another viewer is answered.
    assert.deepEqual((await get('/api/explorer/search?height=5')).json, { ok: true, blocks: [{ height: 5, id: ID(5).toString('hex'), time: 1_797_811_200_000 + 5 * 90_000 }] });
    // A tip comes: the circulation answer is worked out again, and answered.
    node.height = 501;
    const c = await get('/api/explorer/circulation');
    assert.deepEqual([c.status, c.json.tipHeight], [200, 501]);
    // A search that fits in one request's share is whole, with no mark.
    assert.deepEqual(Object.keys((await get('/api/explorer/search?from=3&to=4')).json), ['ok', 'blocks']);
    // The site lets one address ask 5 times a second: it takes at most half the budget's refill.
    assert.ok(Number.isFinite(EXPLORER_REQUEST_MS) && EXPLORER_REQUEST_MS > 0);
    assert.ok(5 * EXPLORER_REQUEST_MS <= EXPLORER_MS_PER_SEC / 2, 'one address at the site\'s limit takes half the refill at most');
    assert.ok(20 * EXPLORER_REQUEST_MS < EXPLORER_BURST_MS, 'the site\'s burst of 20 leaves some of the explorer\'s burst');
  } finally {
    await http.close();
  }
});

test('one_request_share_recent: the newest blocks are cut short in the same way, and a block by its id alone is read once, so a read past the share is still answered', async (t) => {
  moved(t);
  const node = chain({ ms: 3 });
  const { http, get } = await serve({ node });
  try {
    const r = await get('/api/explorer/recent');
    assert.equal(r.status, 200);
    assert.equal(r.json.partial, true);
    assert.deepEqual(r.json.blocks.map((b) => b.height), [500, 499]);
    // By its id alone a block is read once (round 9): a read past the share is still answered.
    node.index.set(ID(7).toString('hex'), 7);
    node.at = ((at) => (h) => {
      if (h === 7) busy(6);
      return at(h);
    })(node.at);
    const b = await get(`/api/explorer/block?id=${ID(7).toString('hex')}`);
    assert.deepEqual(b, { status: 200, json: { ok: true, block: { height: 7, id: ID(7).toString('hex'), time: 1_797_811_200_000 + 7 * 90_000 } } });
  } finally {
    await http.close();
  }
});

// A node for /api/stats: its store's head of `failAt` throws once.
function statsNode({ failAt = null } = {}) {
  const at = (h) => ({ id: ID(h), timeMs: BigInt(1_797_811_200_000 + h * 90_000), work: BigInt(h) * 1000n });
  let failed = false;
  const node = {
    heads: 0,
    height: 20,
    work: 20_000n,
    genesis: { timeMs: 1_797_811_200_000n },
    get tip() {
      return at(20);
    },
    at,
    store: {
      head(h) {
        node.heads += 1;
        if (h === failAt && !failed) {
          failed = true;
          throw new Error('EIO');
        }
        return at(h);
      },
    },
    dag: { tip: { timeMs: at(20).timeMs }, bitsRule: () => 20 * 65_536 },
    mempool: { size: 0 },
  };
  return node;
}

test('stats_memo_not_after_a_failed_read: a /api/stats answer worked out from a head read that failed is not kept', async () => {
  const node = statsNode({ failAt: 5 });
  const row = { id: ID(5).toString('hex'), height: 5, foundAt: 1_797_811_200_000, foundInMs: null };
  const stats = { pool: () => ({ ok: true, recentBlocks: [row], hashrate: 0 }), miner: () => null };
  const { http, get } = await serve({ node, stats });
  try {
    const first = await get('/api/stats');
    assert.deepEqual(first.json.recentBlocks.map((b) => b.status), ['pending'], 'the failed read is not called confirmed');
    // No new tip: the read is made again, and the block is confirmed.
    const second = await get('/api/stats');
    assert.deepEqual(second.json.recentBlocks.map((b) => b.status), ['confirmed']);
    // Figures from reads that went through are kept: a third ask reads nothing.
    const heads = node.heads;
    assert.deepEqual((await get('/api/stats')).json.recentBlocks.map((b) => b.status), ['confirmed']);
    assert.equal(node.heads, heads);
  } finally {
    await http.close();
  }
});

test('stats_memo_rate_not_after_a_failed_read: a hashrate that could not be read is read again at the next ask', async () => {
  // A chain of 200: the rate's window starts at the head of block 56, which fails once.
  const node = statsNode({ failAt: 56 });
  node.height = 200;
  node.work = 200_000n;
  Object.defineProperty(node, 'tip', { get: () => node.at(200) });
  const { http, get } = await serve({ node });
  try {
    assert.equal((await get('/api/stats')).json.hashrate, null);
    assert.equal(typeof (await get('/api/stats')).json.hashrate, 'number');
  } finally {
    await http.close();
  }
});

test('receipts_named_worker: a worker named receipts is a name as any, on a pool with pickup boxes', async () => {
  const { openShearStats } = await import('../src/shear_stats.js');
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at });
  const conn = stats.login('receipts');
  conn.share({ ok: true }, 1024n);
  at += 60_000;
  const pages = [];
  const box = {
    page(tag, after) {
      pages.push([tag, after]);
      return { ok: true, box: 'none', oldest: 0, next: 0, receipts: [], sessions: [] };
    },
    put: () => ({ ok: true }),
  };
  const { http, get } = await serve({ node: chain({ tip: 3 }), stats, box });
  try {
    const r = await get('/api/miner/receipts');
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json, { ok: true, tag: 'receipts' });
    assert.deepEqual(pages, []);
    // Its receipts are at <tag>/receipts, as any name's are.
    assert.equal((await get('/api/miner/receipts/receipts')).status, 200);
    assert.deepEqual(pages, [['receipts', 0]]);
  } finally {
    await http.close();
  }
});
