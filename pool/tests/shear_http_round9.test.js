// The stats service, by the round-9 lanes: a block found by its id alone is read once, so a
// slow head does not cut its own answer; a circulation answer worked out on the explorer's
// budget takes no more of it than one request's share (and one read more); and the network
// hashrate of /api/stats is not made from blocks stamped a moment apart.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end);
};
const ID = (h) => Buffer.alloc(48, h % 256);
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

test('id_lookup_reads_once: a block found by its id alone is read once, and a head that takes past one request\'s share is still answered', async () => {
  const { EXPLORER_REQUEST_MS } = await import('../src/shear_http.js');
  const time = (h) => BigInt(1_797_811_200_000 + h * 90_000);
  const node = {
    reads: 0,
    height: 20,
    index: new Map([[ID(20).toString('hex'), 20], [ID(7).toString('hex'), 7]]),
    at(h) {
      node.reads += 1;
      // Each head read takes past one request's share of the explorer's budget.
      busy(EXPLORER_REQUEST_MS + 1);
      return { id: ID(h), timeMs: time(h) };
    },
    get tip() {
      return { id: ID(20), timeMs: time(20) };
    },
    mempool: { size: 0 },
  };
  const { http, get } = await serve({ node });
  try {
    for (const h of [20, 7]) {
      const id = ID(h).toString('hex');
      const block = { height: h, id, time: Number(time(h)) };
      node.reads = 0;
      const s = await get(`/api/explorer/search?id=${id}`);
      assert.deepEqual(s, { status: 200, json: { ok: true, blocks: [block] } });
      assert.equal(node.reads, 1, 'one read for a search by id');
      node.reads = 0;
      const b = await get(`/api/explorer/block?id=${id}`);
      assert.deepEqual(b, { status: 200, json: { ok: true, block } });
      assert.equal(node.reads, 1, 'one read for a block by its id alone');
    }
    // An id the index holds at a height whose block is another is no block of the chain.
    node.index.set(ID(9).toString('hex'), 8);
    assert.deepEqual((await get(`/api/explorer/search?id=${ID(9).toString('hex')}`)).json, { ok: true, blocks: [] });
    assert.equal((await get(`/api/explorer/block?id=${ID(9).toString('hex')}`)).status, 404);
  } finally {
    await http.close();
  }
});

// A chain of `mined` blocks; heights in `state.other` hold another block (the head of block
// 1 in its place: the chain left the block that was there). A head read costs `state.readMs`
// and is counted.
async function chainView(mined) {
  const up = await peerNode(newClock());
  for (let i = 0; i < mined; i++) up.mine();
  const { node } = up;
  const state = { height: mined, other: new Set(), readMs: 0, reads: 0 };
  const head = (h) => node.at(state.other.has(h) ? 1 : h);
  const view = {
    network: node.network,
    index: new Map(),
    mempool: { size: 0 },
    block: (h) => node.block(h),
    at: (h) => {
      state.reads += 1;
      if (state.readMs > 0) busy(state.readMs);
      return head(h);
    },
    get height() { return state.height; },
    // (The tip is held by the node, not read from its store.)
    get tip() { return head(state.height); },
    ledger: {
      lockedRho: () => node.ledger.lockedRho(),
      get reserveMinted() { return node.ledger.reserveMinted; },
    },
  };
  return { view, state };
}

test('circulation_one_request_share: a circulation answer worked out on the explorer\'s budget reads no more than one request\'s share of it, and one read more', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { EXPLORER_REQUEST_MS } = await import('../src/shear_http.js');
  const { view, state } = await chainView(12);
  // One block a tick, so the replay that goes again from genesis stays low.
  const supply = openShearSupply({ node: view, start: false, sliceMs: 0 });
  const { http, get } = await serve({ node: view, supply });
  try {
    for (let i = 0; i < 40 && supply.read().height < 12; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 12]);
    // A reorg that leaves blocks 3 to 12: the replay goes again from genesis, and the newest
    // held block the chain still holds is block 2, ten held heads down.
    for (let h = 3; h <= 12; h++) state.other.add(h);
    await supply.tick();
    const readMs = 2;
    state.readMs = readMs;
    state.reads = 0;
    const r = await get('/api/explorer/circulation');
    const most = Math.ceil(EXPLORER_REQUEST_MS / readMs) + 1;
    assert.ok(state.reads <= most, `one circulation request read ${state.reads} heads (${state.reads * readMs} ms); one request's share is ${EXPLORER_REQUEST_MS} ms and one read more`);
    // Never a figure worked out from part of the reads: the explorer is busy.
    assert.deepEqual(r, { status: 503, json: { ok: false, reason: 'explorer_busy' } });
    // The pool works it out on its own budget, and the viewer reads that.
    supply.refresh();
    state.reads = 0;
    const after = await get('/api/explorer/circulation');
    assert.equal(after.status, 200);
    assert.deepEqual([after.json.status, after.json.reason, after.json.height, after.json.tipHeight], ['pending', 'replay_behind', 2, 12]);
    assert.equal(state.reads, 0, 'the answer worked out is read at no cost');
  } finally {
    await http.close();
    supply.close();
  }
});

// A chain as the network rate reads it: block h at times[h - 1] with `work` each.
function rateChain(genesisMs, times, work = 131_072n) {
  const node = {
    genesis: { timeMs: BigInt(genesisMs) },
    get height() { return times.length; },
    get work() { return BigInt(times.length) * work; },
    get tip() { return times.length === 0 ? node.genesis : { timeMs: BigInt(times[times.length - 1]) }; },
    at(h) {
      if (h < 1 || h > times.length) throw new Error('qr_node_height');
      return { id: ID(h), timeMs: BigInt(times[h - 1]) };
    },
    store: {
      head(h) {
        if (h < 1 || h > times.length) throw new Error('qr_store_height');
        return { id: ID(h), work: BigInt(h) * work };
      },
    },
    mempool: { size: 0 },
    dag: { tip: { timeMs: BigInt(genesisMs) }, bitsRule: () => 17 * 65_536 },
  };
  return node;
}

test('network_rate_blocks_stamped_close: blocks stamped a millisecond apart in the genesis minute give no network hashrate', async () => {
  const { networkRate, NETWORK_RATE_MIN_SPAN_MS } = await import('../src/shear_http.js');
  const G = 1_797_811_200_000;
  // Two blocks found 40 s and 80 s after genesis, both stamped in the genesis minute.
  const node = rateChain(G, [G + 1, G + 2]);
  assert.deepEqual(networkRate(node), { hashrate: null, windowMs: null, blocks: null });
  const { http, get } = await serve({ node });
  try {
    const s = await get('/api/stats');
    assert.deepEqual([s.json.hashrate, s.json.hashrateWindowMs, s.json.hashrateBlocks], [null, null, null]);
  } finally {
    await http.close();
  }
  // Once the chain's header times span the least window, the figure is the work over it.
  assert.ok(Number.isSafeInteger(NETWORK_RATE_MIN_SPAN_MS) && NETWORK_RATE_MIN_SPAN_MS >= 10 * 60_000);
  const later = rateChain(G, [G + 1, G + 2, G + NETWORK_RATE_MIN_SPAN_MS]);
  assert.deepEqual(networkRate(later), { hashrate: (3 * 131_072 * 1000) / NETWORK_RATE_MIN_SPAN_MS, windowMs: NETWORK_RATE_MIN_SPAN_MS, blocks: 3 });
});

test('network_rate_window_widened: where the last 144 blocks span less than the least window, the window takes in older blocks until it spans it', async () => {
  const { networkRate, NETWORK_RATE_MIN_SPAN_MS } = await import('../src/shear_http.js');
  const G = 1_797_811_200_000;
  // 300 blocks 90 s apart, then 200 a second apart (a burst the difficulty has not met yet).
  const times = [];
  for (let h = 1; h <= 300; h++) times.push(G + h * 90_000);
  for (let h = 1; h <= 200; h++) times.push(G + 300 * 90_000 + h * 1000);
  const node = rateChain(G, times, 1000n);
  const r = networkRate(node);
  assert.ok(r.windowMs >= NETWORK_RATE_MIN_SPAN_MS, `the window spans ${r.windowMs} ms`);
  assert.ok(r.blocks > 144 && r.blocks <= 500, `${r.blocks} blocks`);
  const base = 500 - r.blocks;
  assert.equal(r.windowMs, times[499] - times[base - 1]);
  assert.equal(r.hashrate, (r.blocks * 1000 * 1000) / r.windowMs);
  // A chain that spans more than the least window over its last 144 blocks is read as it was.
  const steady = rateChain(G, times.slice(0, 300), 1000n);
  assert.deepEqual(networkRate(steady), { hashrate: (144 * 1000 * 1000) / (144 * 90_000), windowMs: 144 * 90_000, blocks: 144 });
});
