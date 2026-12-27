// The supply replay's answers, by the round-6 lanes: a head of the block that broke a rule
// that could not be read is the chain not read (chain_unread), never the chain leaving that
// block. The mismatch is kept, and the replay does not go again from genesis.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

// A chain of six whose block 6 is block 5's bytes again (a block that breaks a rule). A read
// of block 6's head throws while `failing` is above 0, once for each.
async function brokenChain() {
  const up = await peerNode(newClock());
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  const state = { failing: 0, failed: 0 };
  const view = {
    network: node.network,
    block: (h) => node.block(h === 6 ? 5 : h),
    at: (h) => {
      if (h === 6 && state.failing > 0) {
        state.failing -= 1;
        state.failed += 1;
        throw new Error('EMFILE');
      }
      return node.at(h === 6 ? 5 : h);
    },
    get height() { return 6; },
    get tip() { return node.at(5); },
    ledger: node.ledger,
  };
  return { view, state };
}

test('a head of the broken block that cannot be read is chain_unread and keeps the mismatch', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { view, state } = await brokenChain();

  // The tick: one block a tick, so a replay that went again from genesis would show.
  const supply = openShearSupply({ node: view, start: false, sliceMs: 0 });
  try {
    for (let i = 0; i < 10 && supply.read().status !== 'mismatch'; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().at], ['mismatch', 6]);
    state.failing = 1;
    await supply.tick();
    assert.equal(state.failed, 1, 'the tick read the broken block\'s head');
    const r = supply.read();
    assert.deepEqual([r.status, r.at, r.reason], ['mismatch', 6, undefined], JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
  } finally {
    supply.close();
  }

  // The answer: a read that failed is said as such, and not kept as the answer.
  const fresh = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  try {
    await fresh.tick();
    state.failing = 1;
    const failed = state.failed;
    const r = fresh.read();
    assert.equal(state.failed, failed + 1, 'the answer read the broken block\'s head');
    assert.deepEqual([r.status, r.reason], ['pending', 'chain_unread']);
    // The head can be read again: the mismatch is said again, with no tick between.
    assert.deepEqual([fresh.read().status, fresh.read().at], ['mismatch', 6]);
  } finally {
    fresh.close();
  }
});
