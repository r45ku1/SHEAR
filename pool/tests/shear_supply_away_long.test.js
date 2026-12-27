// A pool that was away for a long time catches up with blocks whose proofs the nodes have
// dropped (1,000 blocks down: Owner order C-1194, for nodes). Such a block has no proof to
// keep and none to check again. The pool's supply answer says so and loses no figure: every
// block is still replayed, the totals are those of the whole chain, and the answer names the
// blocks whose proofs were not checked. (The pool's own node drops none: shear_keep_proofs.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

test('blocks that came without their proofs: the supply answer is unproven, names them, and its figures are those of the whole chain', { timeout: 600_000 }, async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const far = PROOF_PRUNE_DEPTH + 8;
  // The same chain twice: one node keeps every proof, the other is a node of the release.
  const clock = newClock();
  const whole = await peerNode(clock, { node: { keepProofs: true } });
  const lean = await peerNode(clock);
  while (whole.node.height < far) {
    const r = lean.node.acceptBlock(whole.mine().block);
    assert.equal(r.ok, true, `block ${whole.node.height}: ${r.reason}`);
  }
  lean.node.pruneProofs();
  assert.notEqual(lean.node.block(1).body.proofRoot, undefined, 'control: block 1 came to hold no proof');
  assert.equal(whole.node.block(1).body.proofRoot, undefined, 'control: the keeping node holds it whole');
  const read = async (node) => {
    const supply = openShearSupply({ node, start: false, sliceMs: 600_000 });
    try {
      for (let i = 0; i < 50 && supply.read().height < far; i++) await supply.tick();
      return supply.read();
    } finally {
      supply.close();
    }
  };
  const full = await read(whole.node);
  const short = await read(lean.node);
  assert.deepEqual([full.status, full.height, full.proofsUnchecked], ['verified', far, []]);
  assert.deepEqual([short.status, short.height], ['unproven', far]);
  // The blocks named are the ones 1,000 or more below the tip, and no other.
  const dropped = lean.node.store.prunedTo();
  assert.ok(dropped >= 1 && dropped <= far - PROOF_PRUNE_DEPTH + 1, `pruned to ${dropped}`);
  assert.equal(short.proofsUnchecked.length, 1);
  assert.equal(short.proofsUnchecked[0][0], 1);
  assert.ok(short.proofsUnchecked[0][1] >= 1 && short.proofsUnchecked[0][1] < far - PROOF_PRUNE_DEPTH + 2, JSON.stringify(short.proofsUnchecked));
  // No figure is lost: every one equals that of the chain read with all its proofs.
  const figures = (r) => Object.fromEntries(Object.entries(r).filter(([k]) => !['status', 'reason', 'proofsChecked', 'proofsUnchecked'].includes(k)));
  assert.deepEqual(figures(short), figures(full));
});
