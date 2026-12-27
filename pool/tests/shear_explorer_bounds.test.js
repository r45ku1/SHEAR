// The explorer's answers are read from the pool's node's chain on the thread that serves its
// miners. What a request costs that thread is bounded: the blocks a search reads take their
// time out of a budget of the explorer's own, and once that is spent the service says so
// (explorer_busy, 503) and reads nothing until it is back. A chain read that fails (a store
// that cannot be read) is answered as such (chain_unread, 503): it never ends the pool.
import test from 'node:test';
import assert from 'node:assert/strict';

const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end);
};
// A chain of `tip` blocks whose heads cost `ms` each to read; `fail(h)` throws for a height.
function chain({ tip = 500, ms = 0, fail = () => false } = {}) {
  const view = {
    reads: 0,
    readMs: 0,
    height: tip,
    index: new Map(),
    at(h) {
      if (fail(h)) throw new Error('EIO');
      const from = performance.now();
      if (ms > 0) busy(ms);
      view.reads += 1;
      view.readMs += performance.now() - from;
      return { id: Buffer.alloc(48, h % 256), timeMs: BigInt(1_797_811_200_000 + h * 90_000) };
    },
    mempool: { size: 0 },
  };
  return view;
}
const stats = { pool: () => ({ ok: true, recentBlocks: [], hashrate: 0 }), miner: () => null };
async function serve(node) {
  const { startStatsHttp } = await import('../src/shear_http.js');
  const http = await startStatsHttp({ stats, node, port: 0 });
  const get = async (path) => {
    const res = await fetch(`http://127.0.0.1:${http.port}${path}`);
    return { status: res.status, json: await res.json() };
  };
  return { http, get };
}

test('a chain read that fails is answered chain_unread, and the service goes on answering', async () => {
  const node = chain({ fail: (h) => h === 7 });
  const { http, get } = await serve(node);
  try {
    assert.deepEqual(await get('/api/explorer/search?height=7'), { status: 503, json: { ok: false, reason: 'chain_unread' } });
    assert.deepEqual(await get('/api/explorer/search?from=5&to=9'), { status: 503, json: { ok: false, reason: 'chain_unread' } });
    const id = Buffer.alloc(48, 7).toString('hex');
    assert.equal((await get(`/api/explorer/block?id=${id}&height=7`)).status, 503);
    assert.equal((await get('/api/explorer/search?height=8')).status, 200);
  } finally {
    await http.close();
  }
});

test('the explorer\'s reads take their time out of a budget of their own; past it the service is busy, not slower', async () => {
  const { EXPLORER_MS_PER_SEC, EXPLORER_BURST_MS } = await import('../src/shear_http.js');
  assert.ok(Number.isFinite(EXPLORER_MS_PER_SEC) && EXPLORER_MS_PER_SEC > 0 && EXPLORER_MS_PER_SEC <= 100, 'a tenth of the thread at most');
  assert.ok(Number.isFinite(EXPLORER_BURST_MS) && EXPLORER_BURST_MS >= EXPLORER_MS_PER_SEC);
  const node = chain({ ms: 2 });
  const { http, get } = await serve(node);
  try {
    const from = performance.now();
    let refused = 0;
    let to = 499;
    while (performance.now() - from < 1_000) {
      const r = await get(`/api/explorer/search?to=${to}`);
      if (r.status === 503) {
        assert.deepEqual(r.json, { ok: false, reason: 'explorer_busy' });
        refused += 1;
      } else assert.equal(r.status, 200);
      to = to > 100 ? to - 1 : 499;
    }
    const took = (performance.now() - from) / 1000;
    assert.ok(refused > 0, 'a flood of searches is told the explorer is busy');
    // What the reads took is the budget at most, give or take one read.
    assert.ok(node.readMs <= EXPLORER_BURST_MS + EXPLORER_MS_PER_SEC * took + 10, `reads took ${node.readMs} ms in ${took} s`);
  } finally {
    await http.close();
  }
});

test('the explorer\'s debt is held to one burst: one slow read shuts it for a few seconds at most', async () => {
  const { EXPLORER_MS_PER_SEC, EXPLORER_BURST_MS } = await import('../src/shear_http.js');
  // The first read of block 7's head stalls for two seconds (a disk that hangs).
  let slow = true;
  const node = chain();
  const at = node.at;
  node.at = (h) => {
    if (h === 7 && slow) {
      slow = false;
      busy(2_000);
    }
    return at(h);
  };
  const { http, get } = await serve(node);
  try {
    assert.equal((await get('/api/explorer/search?height=7')).status, 200);
    const from = performance.now();
    // Owed: no more than one burst, paid back at the budget's rate.
    const owed = (EXPLORER_BURST_MS / EXPLORER_MS_PER_SEC) * 1000;
    const r = await get('/api/explorer/search?height=8');
    assert.deepEqual(r, { status: 503, json: { ok: false, reason: 'explorer_busy' } }, 'the slow read was paid for');
    let open = null;
    while (performance.now() - from < owed + 3_000) {
      if ((await get('/api/explorer/recent')).status === 200) {
        open = performance.now() - from;
        break;
      }
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    assert.ok(open !== null && open <= owed + 1_000, `the explorer answered again after ${open} ms`);
  } finally {
    await http.close();
  }
});
