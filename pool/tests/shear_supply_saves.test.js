// After a reorg the circulation replay goes on from a save at or below the fork, not from
// genesis (shear_supply_ring.js over crypto/qr/supply.js dump()): on the pool's thread and on
// the replay's own, and a save that is too large, refused or of a branch left is never used.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

// A chain of 40 on `a`, with `b` one short of it; then a heavier branch of b's takes a's tip.
async function forked() {
  const clock = newClock();
  const a = await peerNode(clock);
  const b = await peerNode(clock);
  for (let i = 0; i < 39; i++) {
    const made = a.mine();
    const r = b.peers.acceptBlock(made.block);
    assert.equal(r.ok, true, r.reason);
  }
  a.mine();
  return { a, b, clock };
}

async function reorgCase(spec) {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const { SUPPLY_SAVE_EVERY } = await import('../src/shear_supply_ring.js');
  const { a, b } = await forked();
  const supply = openShearSupply({ node: a.node, start: false, sliceMs: 600_000, ...(spec ? { spec: spec(a) } : {}) });
  try {
    for (let i = 0; i < 20 && supply.read().height < 40; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 40]);
    const before = supply.timing.blocks;
    // A heavier branch of two blocks on block 39 takes the tip.
    const b40 = b.mine();
    const b41 = b.mine();
    for (const made of [b40, b41]) a.peers.acceptBlock(made.block);
    assert.equal(a.node.height, 41);
    for (let i = 0; i < 20 && supply.read().height < 41; i++) await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height], ['verified', 41]);
    // From the save at 32 (the one at 40 is of the branch left): blocks 33 to 41.
    const again = supply.timing.blocks - before;
    assert.ok(again <= SUPPLY_SAVE_EVERY + 1, `the replay took ${again} blocks again`);
  } finally {
    supply.close();
    await closePeers();
  }
}

test('reorg_resumes_below_the_fork: after a one-block reorg the replay goes on from the newest save the chain still holds, not from genesis', async () => {
  await reorgCase(null);
});

test('reorg_resumes_below_the_fork on the replay\'s own thread: the thread keeps the saves and goes on from the one named', async () => {
  await reorgCase((a) => ({ kind: 'regtest', genesisTimeMs: a.node.network.genesis.timeMs }));
});

test('the saves: one made every so many blocks, the newest kept, none past the size bound, and a refused one never used', async () => {
  const { supplyRing } = await import('../src/shear_supply_ring.js');
  const fake = (height, tip, bytes = Buffer.alloc(10, height)) => ({ height, tip, broken: false, dump: () => bytes });
  const ring = supplyRing({ every: 4, kept: 2, maxBytes: 100 });
  for (const h of [1, 2, 3, 4, 5, 8, 12]) ring.after(fake(h, `t${h}`));
  assert.deepEqual(ring.list(), [{ height: 8, tip: 't8' }, { height: 12, tip: 't12' }]);
  // A replay a broken rule ended makes none.
  ring.after({ ...fake(16, 't16'), broken: true });
  assert.equal(ring.list().length, 2);
  // After a reorg the replay reaches 12 again on another branch: the save of the branch left goes.
  ring.after(fake(12, 'u12'));
  assert.deepEqual(ring.list(), [{ height: 8, tip: 't8' }, { height: 12, tip: 'u12' }]);
  // One past the bound: none is kept.
  ring.after(fake(16, 't16', Buffer.alloc(101)));
  assert.deepEqual(ring.list(), []);
  // A save that the replay refuses starts it from genesis, and none is kept.
  const { devNode } = await import('../../crypto/qr/dev_kit.js');
  const { node } = devNode();
  const bad = supplyRing({ every: 1, kept: 2, maxBytes: 100 });
  bad.after(fake(1, 'x1', Buffer.from('not a save')));
  const r = bad.start(node.network, 1, 'x1');
  assert.equal(r.height, 0);
  assert.deepEqual(bad.list(), []);
  // One not kept: from genesis.
  assert.equal(supplyRing().start(node.network, 8, 'nope').height, 0);
});
