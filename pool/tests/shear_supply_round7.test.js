// The supply replay's answers, by the round-7 lanes: a node ledger that disagrees with the
// replay at the tip is kept as a mismatch for as long as the chain holds that block, as a
// block that broke a rule is; a head that cannot be read after a reorg is chain_unread, never
// a branch left; and the circulation answer's chain reads take their time from the
// explorer's budget.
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

// A chain of `mined` blocks, shown to the replay up to `state.height`. A head read of a height
// in `state.unread` throws; `state.other` holds heights whose block is another (the head of
// block 1 in its place: the chain left the block that was there). `state.drift` is added to
// the node ledger's lockedShe.
async function chainView(mined) {
  const up = await peerNode(newClock());
  for (let i = 0; i < mined; i++) up.mine();
  const { node } = up;
  const state = { height: mined, unread: new Set(), other: new Set(), drift: 0n, readMs: 0, unreadMs: 0 };
  const view = {
    network: node.network,
    block: (h) => node.block(h),
    at: (h) => {
      if (state.unread.has(h)) {
        const from = performance.now();
        if (state.unreadMs > 0) busy(state.unreadMs);
        state.readMs += performance.now() - from;
        throw new Error('EIO');
      }
      return node.at(state.other.has(h) ? 1 : h);
    },
    get height() { return state.height; },
    get tip() { return view.at(state.height); },
    ledger: {
      lockedRho: () => node.ledger.lockedRho() + state.drift,
      get reserveMinted() { return node.ledger.reserveMinted; },
    },
  };
  return { view, state };
}

test('ledger_mismatch_kept_one_block_behind: a node ledger that disagrees at the tip is a mismatch for as long as the chain holds that block', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { view, state } = await chainView(6);
  state.height = 5;
  state.drift = 1n;
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  try {
    await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().at, supply.read().height], ['mismatch', 5, 5]);
    // Block 6 comes, and no tick has replayed it yet: the figures are not called verified.
    state.height = 6;
    let r = supply.read();
    assert.deepEqual([r.status, r.at, r.difference], ['mismatch', 5, null], JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
    // The replay reaches block 6, and the ledger agrees there: block 5 is still on the chain.
    // A head of block 5 that cannot be read is the chain not read, and the mismatch is kept.
    state.drift = 0n;
    await supply.tick();
    state.unread.add(5);
    r = supply.read();
    assert.deepEqual([r.status, r.reason], ['pending', 'chain_unread']);
    await supply.tick();
    state.unread.delete(5);
    r = supply.read();
    assert.deepEqual([r.status, r.at, r.height], ['mismatch', 5, 6]);
    // The chain leaves block 5 (a reorg: blocks 5 and 6 are others): the mismatch is gone.
    state.other.add(5);
    state.other.add(6);
    r = supply.read();
    assert.notEqual(r.status, 'mismatch', JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
  } finally {
    supply.close();
  }

  // Found by the tick alone, with no ask at the tip: the next ask, one block on, says it.
  const quiet = await chainView(6);
  quiet.state.height = 5;
  quiet.state.drift = 1n;
  const alone = openShearSupply({ node: quiet.view, start: false, sliceMs: 60_000 });
  try {
    await alone.tick();
    quiet.state.height = 6;
    const r = alone.read();
    assert.deepEqual([r.status, r.at], ['mismatch', 5], JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
  } finally {
    alone.close();
  }
});

test('held_fallback_unread_is_chain_unread: after a reorg, a held head that cannot be read is the chain not read, and that answer is not kept', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { view, state } = await chainView(6);
  // One block a tick, so the replay that goes again from genesis stays low.
  const supply = openShearSupply({ node: view, start: false, sliceMs: 0 });
  try {
    for (let i = 0; i < 10 && supply.read().height < 6; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 6]);
    // A reorg: the chain holds another block 6. The replay goes again from genesis.
    state.other.add(6);
    await supply.tick();
    // The newest held block the chain still holds is block 5, and its head cannot be read:
    // that is said, not taken as the chain leaving it.
    state.unread.add(5);
    const r = supply.read();
    assert.deepEqual([r.status, r.reason], ['pending', 'chain_unread'], JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
    // The head reads again: the answer of the failed read was not kept, and the figures of
    // block 5 are given while the replay goes.
    state.unread.delete(5);
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 5]);
  } finally {
    supply.close();
  }
});

test('circulation_reads_charge_explorer_budget: the circulation answer\'s chain reads take their time from the explorer\'s budget', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { startStatsHttp, EXPLORER_MS_PER_SEC, EXPLORER_BURST_MS } = await import('../src/shear_http.js');
  const { view, state } = await chainView(4);
  state.height = 3;
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  const stats = { pool: () => ({ ok: true, recentBlocks: [], hashrate: 0 }), miner: () => null };
  const http = await startStatsHttp({ stats, node: view, port: 0, supply });
  const get = async () => {
    const res = await fetch(`http://127.0.0.1:${http.port}/api/explorer/circulation`);
    return { status: res.status, json: await res.json() };
  };
  try {
    await supply.tick();
    assert.deepEqual([(await get()).status, (await get()).json.height], [200, 3]);
    // Block 4 comes, and the head of block 3 stalls 10 ms and then fails, at every read.
    state.height = 4;
    state.unread.add(3);
    state.unreadMs = 10;
    const from = performance.now();
    let refused = 0;
    let unread = 0;
    for (let i = 0; i < 100; i++) {
      const r = await get();
      if (r.status === 503) {
        assert.deepEqual(r.json, { ok: false, reason: 'explorer_busy' });
        refused += 1;
      } else {
        assert.equal(r.status, 200);
        assert.equal(r.json.reason, 'chain_unread');
        unread += 1;
      }
    }
    const took = (performance.now() - from) / 1000;
    assert.ok(unread > 0, 'the answer says the chain was not read');
    assert.ok(refused > 0, 'a flood of asks while the chain cannot be read is told the explorer is busy');
    // What the reads took is the budget at most, give or take one ask's reads.
    assert.ok(state.readMs <= EXPLORER_BURST_MS + EXPLORER_MS_PER_SEC * took + 20, `reads took ${state.readMs} ms in ${took} s`);
  } finally {
    await http.close();
    supply.close();
  }
});
