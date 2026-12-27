// The supply replay's answers, by the round-5 lanes: a broken block is the one the replay was
// handed, never one the chain holds by the time the replay answers; and an answer is never of
// a block the chain no longer holds.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

// A chain of six whose block 6, until `moved`, is block 5's bytes again (a block that breaks a
// rule); handing it to the replay moves the chain to its real block 6, as a reorg in the time
// the replay checks would.
async function movingChain() {
  const up = await peerNode(newClock());
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  const state = { moved: false, handed: 0 };
  const view = {
    network: node.network,
    block(h) {
      if (h === 6 && !state.moved) {
        state.handed += 1;
        const bytes = node.block(5);
        state.moved = true;
        return bytes;
      }
      return node.block(h);
    },
    at: (h) => node.at(h === 6 && !state.moved ? 5 : h),
    get height() { return 6; },
    get tip() { return node.tip; },
    ledger: node.ledger,
  };
  return { view, state, node };
}

test('a block that breaks a rule is the one handed over: a reorg while it is checked does not leave the replay stuck on the new block', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { view, state } = await movingChain();
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  try {
    await supply.tick();
    assert.equal(state.handed, 1, 'the broken block was handed over');
    // The chain no longer holds the broken block: the replay goes again and reaches the tip.
    for (let i = 0; i < 4 && supply.read().height < 6; i++) await supply.tick();
    const r = supply.read();
    assert.notEqual(r.status, 'mismatch', JSON.stringify({ status: r.status, at: r.at, height: r.height }));
    assert.equal(r.height, 6);
  } finally {
    supply.close();
  }
});

test('a mismatch is given only while the chain holds the block that broke the rule', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const up = await peerNode(newClock());
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  let moved = false;
  // Block 6 breaks a rule until `moved`; after it, the chain holds its real block 6, which no
  // tick has looked at yet (and so its tip is another).
  const view = {
    network: node.network,
    block: (h) => node.block(h === 6 && !moved ? 5 : h),
    at: (h) => node.at(h === 6 && !moved ? 5 : h),
    get height() { return 6; },
    get tip() { return moved ? node.tip : node.at(5); },
    ledger: node.ledger,
  };
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  try {
    await supply.tick();
    assert.equal(supply.read().status, 'mismatch');
    moved = true;
    // No tick since: the answer is not of a block the chain no longer holds.
    assert.notEqual(supply.read().status, 'mismatch');
  } finally {
    supply.close();
  }
});

test('a head the chain cannot read at the replay\'s own height is chain_unread, not fetch_failed', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const up = await peerNode(newClock());
  for (let i = 0; i < 4; i++) up.mine();
  const { node } = up;
  let unread = false;
  const view = {
    network: node.network,
    block: (h) => node.block(h),
    at: (h) => {
      if (unread && h === 3) throw new Error('read');
      return node.at(h);
    },
    get height() { return unread ? 4 : 3; },
    get tip() { return node.tip; },
    ledger: node.ledger,
  };
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  try {
    await supply.tick();
    assert.equal(supply.read().height, 3);
    unread = true;
    await supply.tick();
    assert.equal(supply.read().reason, 'chain_unread');
  } finally {
    supply.close();
  }
});
