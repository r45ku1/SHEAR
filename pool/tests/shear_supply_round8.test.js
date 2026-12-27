// The supply answer, by the round-8 lanes: the circulation answer is worked out by the pool
// itself, on a budget of its own, whenever the chain or the replay moved, so a viewer who spends
// the explorer's budget cannot keep it from being worked out. And the explorer says that a
// found-in time runs from minute mark to minute mark.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');

test.afterEach(async () => {
  await closePeers();
});

const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end);
};

// A chain of `mined` blocks, shown up to `state.height`. A head read of a height in
// `state.slow` stalls `state.slowMs` once.
async function chainView(mined) {
  const up = await peerNode(newClock());
  for (let i = 0; i < mined; i++) up.mine();
  const { node } = up;
  const state = { height: mined, slow: new Set(), slowMs: 0 };
  const view = {
    network: node.network,
    index: new Map(),
    mempool: { size: 0 },
    block: (h) => node.block(h),
    at: (h) => {
      if (state.slow.has(h)) {
        state.slow.delete(h);
        busy(state.slowMs);
      }
      return node.at(h);
    },
    get height() { return state.height; },
    get tip() { return node.at(state.height); },
    ledger: {
      lockedRho: () => node.ledger.lockedRho(),
      get reserveMinted() { return node.ledger.reserveMinted; },
    },
  };
  return { view, state };
}

test('circulation_worked_out_by_the_pool: a viewer who spent the explorer\'s budget does not keep the circulation answer from being worked out after a tip', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { startStatsHttp, EXPLORER_BURST_MS } = await import('../src/shear_http.js');
  const { view, state } = await chainView(4);
  state.height = 3;
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  const stats = { pool: () => ({ ok: true, recentBlocks: [], hashrate: 0 }), miner: () => null };
  const http = await startStatsHttp({ stats, node: view, port: 0, supply });
  const get = async (path) => {
    const res = await fetch(`http://127.0.0.1:${http.port}${path}`);
    return { status: res.status, json: await res.json() };
  };
  try {
    await supply.tick();
    const first = await get('/api/explorer/circulation');
    assert.deepEqual([first.status, first.json.status, first.json.height], [200, 'verified', 3]);
    // One viewer's read stalls past the explorer's whole burst: the explorer is busy.
    state.slow.add(2);
    state.slowMs = 2 * EXPLORER_BURST_MS;
    assert.equal((await get('/api/explorer/search?height=2')).status, 200);
    assert.deepEqual(await get('/api/explorer/search?height=1'), { status: 503, json: { ok: false, reason: 'explorer_busy' } });
    // Block 4 comes and the pool replays it; the pool looks (as its timer does) and works the
    // answer out itself.
    state.height = 4;
    await supply.tick();
    supply.refresh?.();
    // The explorer's own answers are still busy: the viewer's reads were paid for.
    assert.equal((await get('/api/explorer/search?height=1')).status, 503);
    const r = await get('/api/explorer/circulation');
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual([r.json.status, r.json.height, r.json.tipHeight], ['verified', 4, 4]);
  } finally {
    await http.close();
    supply.close();
  }
});

test('circulation_worked_out_on_a_timer: the pool works the answer out by itself when the chain or the pool moves, with no viewer and no block replayed', async () => {
  const { openShearSupply, SUPPLY_ANSWER_EVERY_MS } = await import('../src/shear_supply.js');
  const { view, state } = await chainView(3);
  let caught = true;
  const supply = openShearSupply({ node: view, ready: () => caught, start: true, idleMs: 50, answerEveryMs: 20 });
  // Read with a spend that refuses any work: only an answer the pool worked out is given.
  const refuse = () => {
    throw new Error('no_budget');
  };
  const until = async (check) => {
    const from = Date.now();
    for (;;) {
      try {
        if (check()) return;
      } catch {
        // (Not worked out yet.)
      }
      if (Date.now() - from > 10_000) return;
      await new Promise((r) => setTimeout(r, 10));
    }
  };
  try {
    await until(() => supply.read(refuse).height === 3);
    assert.deepEqual([supply.read(refuse).status, supply.read(refuse).height], ['verified', 3]);
    // The pool falls behind its node: the replay takes no slice, and the answer is worked out
    // by the pool alone.
    caught = false;
    await until(() => supply.read(refuse).reason === 'pool_behind');
    const r = supply.read(refuse);
    assert.deepEqual([r.status, r.reason, r.height], ['pending', 'pool_behind', 3]);
    // (A pool looks a few times a second.)
    assert.ok(Number.isInteger(SUPPLY_ANSWER_EVERY_MS) && SUPPLY_ANSWER_EVERY_MS > 0 && SUPPLY_ANSWER_EVERY_MS <= 1_000);
  } finally {
    supply.close();
  }
});

test('found_in_whole_minutes: the explorer says a found-in time runs from minute marks, not from the moment of a find', () => {
  const explorer = readFileSync(join(repo, 'pool/public/explorer.html'), 'utf8');
  const note = explorer.match(/const RECENT_NOTE = '([^']*)'/)?.[1];
  const listNote = explorer.match(/<p class="label" id="ex-list-note">([^<]*)<\/p>/)?.[1];
  assert.equal(note, listNote);
  assert.match(String(note), /Found in is counted in whole minutes/);
  assert.doesNotMatch(note, /wall-clock/);
});
