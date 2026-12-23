// R176 gate 1, on the QUILL rules (C-927): no aggregate (recursive) block proof until the
// recursion circuit's transcript and trees are SHA-384 (QR-DESIGN section 36). The lock is
// built, not the aggregate: the block-proof slot of the body root is zero, the header's eight
// reserved bytes are zero, no item may name an aggregate kind, and a node takes no verifier for
// one. Driven through QNode.acceptBlock, QNode.submitTx and the QNode constructor on a developer
// node, and through bodyRoot over a block as the node serves it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { bodyRoot, decodeHeader } from './qr/block.js';
import { shareTopTier, coinbaseDigest } from './qr/share_dag.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, attackQTx, attackDagWire, attackHeader,
} from './qr/dev_kit.js';

function scene() {
  const { node, clock } = devNode();
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 2) miner.mine();
  miner.settle();
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: node.ledger.blockBytesLimit() });
  return { node, clock, alice, miner, made };
}

test('attack: a block whose header sets a reserved byte is refused before anything else is read, and changes nothing', () => {
  const s = scene();
  const { node, made } = s;
  const height = node.height;
  for (let byte = 0; byte < 8; byte++) {
    const header = attackHeader(made.block.header, 'reserved', (r) => {
      const out = Buffer.from(r);
      out[byte] = 1;
      return out;
    });
    assert.deepEqual(node.acceptBlock(attackDagWire(made.block, 'header', () => header)), { ok: false, reason: 'malformed:qr_header_reserved', index: -1 });
    assert.equal(node.height, height);
  }
  assert.equal(node.acceptBlock(made.block).ok, true);
});

test('attack: a block that carries an aggregate proof is refused, and its body root holds no slot for one but zero', () => {
  const s = scene();
  const { node, made } = s;
  const height = node.height;
  for (const key of ['blockProof', 'aggregate']) {
    assert.deepEqual(node.acceptBlock({ ...made.block, [key]: Buffer.alloc(48, 1) }), { ok: false, reason: 'malformed:block', index: -1 }, key);
    assert.equal(node.height, height);
  }
  assert.equal(node.acceptBlock(made.block).ok, true);
  // The block as the node holds and serves it: its body root is made with the slot at zero, and
  // a body root with anything in the slot cannot be made at all.
  const served = node.serve(node.height);
  const state = { ...served.template, coinbase: coinbaseDigest(served.coinbase) };
  assert.ok(bodyRoot(served.body, state).equals(decodeHeader(node.headers(node.height, node.height)[0]).bodyRoot));
  assert.ok(bodyRoot(served.body, { ...state, blockProof: Buffer.alloc(48) }).equals(bodyRoot(served.body, state)), 'zero is the only slot');
  for (const at of [0, 47]) {
    const proof = Buffer.alloc(48);
    proof[at] = 1;
    assert.throws(() => bodyRoot(served.body, { ...state, blockProof: proof }), /qr_body_reserved/);
  }
});

test('attack: no item may name an aggregate kind, at the mempool or in a block', () => {
  const s = scene();
  const { node, miner, alice } = s;
  const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: alice.address(0).addr, fee: 1n });
  for (const name of ['aggregate', 'agg', 'blockProof', 'recursive']) {
    assert.deepEqual(node.submitTx(attackQTx(claim.tx, 'kind', () => name)), { ok: false, reason: 'tx_kind' });
  }
  assert.deepEqual(node.submitTx(claim.tx), { ok: true });
  // R163: a block names the claim first, so the block under attack holds it.
  miner.mine();
  const timeMs = node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: node.ledger.blockBytesLimit() });
  const at = made.txs.indexOf(claim.tx);
  const height = node.height;
  const block = attackDagWire(made.block, 'txs', (list) => list.map((tx, i) => (i === at ? attackQTx(tx, 'kind', () => 'aggregate') : tx)));
  assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'malformed:qr_tx_kind', index: -1 });
  assert.equal(node.height, height);
  assert.equal(node.acceptBlock(made.block).ok, true);
});

test('a node takes no verifier for an aggregate proof', () => {
  for (const name of ['verifyAggregate', 'verifyBlock', 'verifyRecursive']) {
    assert.throws(() => devNode({ verifiers: { [name]: () => ({ ok: true }) } }), /^Error: qr_node$/, name);
  }
  assert.ok(devNode().node, 'the five verifiers alone');
});
