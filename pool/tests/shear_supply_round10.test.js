// The supply answer, by the round-10 lanes: a branch the chain has left is answered
// branch_left even while the replay is stuck (its figures are of no chain the node holds); a
// pool behind its node says pool_behind first; and the service says when its replay is hashing.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

// A chain the replay is shown: `state.on`'s blocks to `state.height`; a block above `state.fail`
// cannot be read; the node's ledger is told to lie while `state.lie`.
function shownChain(state) {
  return {
    get network() { return state.on.network; },
    block: (h) => {
      if (h > state.fail) throw new Error('fetch');
      return state.on.block(h);
    },
    at: (h) => state.on.at(h),
    get height() { return state.height; },
    get tip() { return state.on.at(state.height); },
    ledger: {
      lockedRho: () => state.on.ledger.lockedRho() + (state.lie ? 1n : 0n),
      get reserveMinted() { return state.on.ledger.reserveMinted; },
    },
  };
}

test('stuck_on_a_left_branch_says_branch_left: while the replay cannot read its next block, a branch the chain left is branch_left, not the stuck reason with its figures', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const a = await peerNode(newClock());
  for (let i = 0; i < 4; i++) a.mine();
  const b = await peerNode(newClock());
  for (let i = 0; i < 4; i++) b.mine();
  const state = { on: a.node, height: 3, fail: Infinity, lie: false };
  const supply = openShearSupply({ node: shownChain(state), start: false, sliceMs: 60_000 });
  try {
    await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 3]);
    // Block 4 comes and cannot be read: the replay is stuck at 3.
    state.height = 4;
    state.fail = 3;
    await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().reason, supply.read().height], ['pending', 'fetch_failed', 3]);
    // The chain takes b: a's block 3 is left. Asked before the next tick, the figures are of
    // a branch the node no longer holds.
    state.on = b.node;
    const r = supply.read();
    assert.deepEqual([r.status, r.reason, r.difference], ['pending', 'branch_left', null], JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
  } finally {
    supply.close();
  }
});

test('pool_behind_said_first: a pool behind its node says pool_behind, though the replay was stuck before', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const a = await peerNode(newClock());
  for (let i = 0; i < 3; i++) a.mine();
  const state = { on: a.node, height: 3, fail: 1, lie: false };
  let caught = true;
  const supply = openShearSupply({ node: shownChain(state), ready: () => caught, start: false, sliceMs: 60_000 });
  try {
    await supply.tick();
    assert.equal(supply.read().reason, 'fetch_failed');
    caught = false;
    assert.equal(supply.read().reason, 'pool_behind');
  } finally {
    supply.close();
  }
});

test('stepping_while_a_step_is_on_its_way: the supply service says when its replay is hashing a block, for the port\'s look ahead', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const a = await peerNode(newClock());
  for (let i = 0; i < 3; i++) a.mine();
  const supply = openShearSupply({ node: a.node, start: false, sliceMs: 60_000, spec: { kind: 'regtest', genesisTimeMs: a.node.network.genesis.timeMs } });
  try {
    assert.equal(supply.stepping, false);
    const going = supply.tick();
    let seen = false;
    for (let i = 0; i < 2000 && !seen; i++) {
      seen = supply.stepping;
      if (!seen) await new Promise((r) => setImmediate(r));
    }
    assert.equal(seen, true, 'stepping while a step is on its way');
    await going;
    assert.equal(supply.stepping, false);
    assert.equal(supply.read().height, 3);
  } finally {
    supply.close();
  }
});
