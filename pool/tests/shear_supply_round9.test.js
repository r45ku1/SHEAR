// The supply answer, by the round-9 lanes: after a second reorg the newest result of the
// replay that the chain still holds is given, though the replay reached that height before
// on a branch the chain left; and while the replay goes again after the chain left a block
// that broke a rule, the answer is never a mismatch without the block that broke it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

const hex = (b) => Buffer.from(b).toString('hex');

test('held_newest_on_chain_after_second_reorg: after a second reorg the replay\'s newest result the chain still holds is given', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  // Two chains from one genesis: a of three blocks, b of four.
  const a = await peerNode(newClock());
  for (let i = 0; i < 3; i++) a.mine();
  const b = await peerNode(newClock());
  for (let i = 0; i < 4; i++) b.mine();
  for (let h = 1; h <= 3; h++) assert.notEqual(hex(a.node.at(h).id), hex(b.node.at(h).id), `a and b differ at ${h}`);
  // The chain the replay is shown: a, then b, then b with another block 4 (the head of b's
  // block 1 in its place: the chain left b's block 4).
  const state = { on: a.node, height: 3, other4: false };
  const head = (h) => (h === 4 && state.other4 ? b.node.at(1) : state.on.at(h));
  const view = {
    network: a.node.network,
    block: (h) => state.on.block(h),
    at: head,
    get height() { return state.height; },
    get tip() { return head(state.height); },
    ledger: {
      lockedRho: () => state.on.ledger.lockedRho(),
      get reserveMinted() { return state.on.ledger.reserveMinted; },
    },
  };
  const supply = openShearSupply({ node: view, start: false, sliceMs: 0 });
  try {
    for (let i = 0; i < 20 && supply.read().height < 3; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 3]);
    // First reorg: b is the chain. The replay goes again from genesis and reaches b's tip.
    state.on = b.node;
    state.height = 4;
    for (let i = 0; i < 20 && !(supply.read().height === 4 && supply.read().status === 'verified'); i++) await supply.tick();
    let r = supply.read();
    assert.deepEqual([r.status, r.height, r.tip], ['verified', 4, hex(b.node.at(4).id)]);
    // Second reorg: b's block 4 is left. The replay goes again from genesis (one block a
    // tick), and the newest result the chain still holds is b's block 3, one short of the tip.
    state.other4 = true;
    await supply.tick();
    r = supply.read();
    assert.deepEqual([r.status, r.height, r.tip, r.tipHeight, r.difference], ['verified', 3, hex(b.node.at(3).id), 4, '0'], JSON.stringify({ status: r.status, reason: r.reason, height: r.height }));
  } finally {
    supply.close();
  }
});

test('left_broken_block_never_mismatch_without_at: while the replay goes again after the chain left the block that broke a rule, the answer is pending', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const up = await peerNode(newClock());
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  let moved = false;
  // Block 6 breaks a rule (it is block 5's bytes again) until `moved`; after it, the chain
  // holds its real block 6.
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
    assert.deepEqual([supply.read().status, supply.read().at], ['mismatch', 6]);
    moved = true;
    // The tick sees the chain left block 6 and starts the replay again; asked while that is
    // on its way, the answer is no mismatch with no block named, and no difference of "0".
    const going = supply.tick();
    const r = supply.read();
    assert.ok(r.status !== 'mismatch' || Number.isSafeInteger(r.at), JSON.stringify({ status: r.status, at: r.at, difference: r.difference }));
    assert.notEqual(r.difference, '0');
    assert.deepEqual([r.status, r.reason, r.difference], ['pending', 'branch_left', null]);
    await going;
    for (let i = 0; i < 4 && supply.read().height < 6; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 6]);
  } finally {
    supply.close();
  }
});
