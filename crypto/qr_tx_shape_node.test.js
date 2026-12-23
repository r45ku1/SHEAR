// R68 (uniform transaction shape: output kinds and memos look alike), on the QUILL rules
// (C-927). A QUILL send has exactly two inputs and two outputs (rulings Q5, Q10.4). An output is
// a bare 48-byte note commitment with no kind of its own, and every note travels in one delivery
// ciphertext of one fixed length with its 256-byte memo slot always there (whitepaper section 3;
// QR-DESIGN section 20). There are no levy tiers (C-786; whitepaper line 83). So a payment, a
// send to oneself and a split are the same bytes in the same places on chain, and a send of any
// other shape is refused. Driven through QNode.submitTx, QNode.acceptBlock and QNode.serve on a
// developer node. (What the ciphertext holds is the wallet's delivery cipher, QUILL slice 6;
// the chain holds every ciphertext to the one length.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { DELIVERY_CT_BYTES, MEMO_SLOT_BYTES } from './qr/params.js';
import { QTX_CORE_LEN, QTX_INPUTS, QTX_OUTPUTS, decodeCore } from './qr/tx.js';
import { shareTopTier } from './qr/share_dag.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQTx, attackQTx, attackDagWire, REFERENCE_SPEND_PROOF_BYTES,
} from './qr/dev_kit.js';

function scene(n) {
  const { node, clock } = devNode();
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < n) miner.mine();
  miner.settle();
  const claims = miner.credits.splice(0, n).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr: alice.address(0).addr, fee: 1n }));
  for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
  const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  miner.settle();
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d: alice.address(0).d }, index: miner.placed(mined, c.tx).positions[0] }));
  return { node, clock, alice, bob, miner, coins };
}

const nodeState = (node) => ({ height: node.height, pool: node.mempool.size, state: node.ledger.state(), root: node.dag.root, paid: node.payout.paid });

// A block that holds what the node's mempool holds; the attacker then breaks one named thing of
// it. (R163: the miner's next block names them, and the block after it holds them.)
function blockOnTip(s) {
  assert.equal(s.miner.mine({ limit: s.node.ledger.blockBytesLimit() }).next.length, s.node.mempool.size);
  const timeMs = s.node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  return honestNodeBlock({ node: s.node, keys: s.alice, timeMs, tier: shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs)), limit: s.node.ledger.blockBytesLimit() });
}

test('a payment, a send to oneself and a split show the same public shape on chain', () => {
  const s = scene(3);
  const { node, alice, bob, miner } = s;
  const [a, b, c] = s.coins;
  const sends = [
    // A payment to bob, change back.
    honestQTx({ ledger: node.ledger, inputs: [a], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: a.note.value - 1_100n }] }),
    // Everything to oneself, at a higher levy.
    honestQTx({ ledger: node.ledger, inputs: [b], fee: 5_000n, outputs: [{ addr: alice.address(3).addr, value: b.note.value - 5_000n - 1n }, { addr: alice.address(4).addr, value: 1n }] }),
    // An even split to two payees.
    honestQTx({ ledger: node.ledger, inputs: [c], fee: 100n, outputs: [{ addr: bob.address(5).addr, value: (c.note.value - 100n) / 2n }, { addr: bob.address(6).addr, value: c.note.value - 100n - (c.note.value - 100n) / 2n }] }),
  ].map((built) => built.tx);
  for (const tx of sends) assert.deepEqual(node.submitTx(tx), { ok: true });
  const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  assert.equal(mined.txs.length, 3);

  // What any node serves of the block: one item per send, each the same parts of the same sizes.
  const { body } = node.serve(node.height);
  assert.equal(body.items.length, 3);
  // (A test kit proof's stand-in wire bytes are its clear witness written out, so their length
  // says nothing; a real proof has one size per shape. The chain counts every spend proof at
  // that size, below.)
  const shape = (item) => ({ keys: Object.keys(item), kind: item.kind, core: item.core.length, ctLengths: item.cts.map((ct) => ct.length) });
  const first = shape(body.items[0]);
  assert.deepEqual(first.ctLengths, [DELIVERY_CT_BYTES, DELIVERY_CT_BYTES], 'two ciphertexts, each the one length');
  assert.equal(first.core, QTX_CORE_LEN);
  for (const item of body.items) {
    assert.deepEqual(shape(item), first, 'every send is the same bytes in the same places');
    // The core names two nullifiers, two bare commitments and the levy: nothing per output.
    const core = decodeCore(item.core);
    assert.deepEqual(Object.keys(core), ['anchor', 'nfs', 'cms', 'fee']);
    assert.equal(core.nfs.length, QTX_INPUTS);
    assert.equal(core.cms.length, QTX_OUTPUTS);
    for (const cm of core.cms) assert.equal(cm.length, 48);
  }
  // The header-bound count of the block's bytes: three sends of one size each.
  assert.equal(node.sizes(node.height).bytes, 3 * (QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES + REFERENCE_SPEND_PROOF_BYTES));
  assert.ok(MEMO_SLOT_BYTES === 256 && DELIVERY_CT_BYTES > MEMO_SLOT_BYTES, 'the memo slot is inside every ciphertext');
});

test('attack: a send with one output or three is refused at the mempool and in a block', () => {
  const s = scene(1);
  const { node } = s;
  const [coin] = s.coins;
  const tx = honestQTx({ ledger: node.ledger, inputs: [coin], fee: 100n, outputs: [{ addr: s.bob.address(1).addr, value: 1_000n }, { addr: s.alice.address(2).addr, value: coin.note.value - 1_100n }] }).tx;
  const one = (list) => [list[0]];
  const three = (list) => [...list, list[0]];
  for (const f of [one, three]) {
    assert.deepEqual(node.submitTx(attackQTx(tx, 'cms', f)), { ok: false, reason: 'malformed:qr_tx_shape:cms' });
  }
  assert.equal(node.mempool.size, 0);
  assert.deepEqual(node.submitTx(tx), { ok: true });
  const made = blockOnTip(s);
  // (No body can be written with such a send: the block is refused before it is judged.)
  for (const f of [one, three]) {
    const before = nodeState(node);
    const block = attackDagWire(made.block, 'txs', (list) => list.map((item) => (item === tx ? attackQTx(item, 'cms', f) : item)));
    assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'malformed:qr_tx_shape:cms', index: -1 });
    assert.deepEqual(nodeState(node), before, 'a refused block changes nothing');
  }
  assert.equal(node.acceptBlock(made.block).ok, true);
});

test('attack: a send whose ciphertext is a byte short or long, or missing, is refused at the mempool and in a block', () => {
  const s = scene(1);
  const { node } = s;
  const [coin] = s.coins;
  const tx = honestQTx({ ledger: node.ledger, inputs: [coin], fee: 100n, outputs: [{ addr: s.bob.address(1).addr, value: 1_000n }, { addr: s.alice.address(2).addr, value: coin.note.value - 1_100n }] }).tx;
  const breaks = [
    [(list) => [list[0].subarray(0, DELIVERY_CT_BYTES - 1), list[1]], 'malformed:qr_tx_ct_len'],
    [(list) => [list[0], Buffer.concat([list[1], Buffer.alloc(1)])], 'malformed:qr_tx_ct_len'],
    [(list) => [list[0]], 'malformed:qr_tx_shape:cts'],
  ];
  for (const [f, reason] of breaks) assert.deepEqual(node.submitTx(attackQTx(tx, 'cts', f)), { ok: false, reason });
  assert.equal(node.mempool.size, 0);
  assert.deepEqual(node.submitTx(tx), { ok: true });
  const made = blockOnTip(s);
  // (Refused before the block is judged, as no body can be written with it: one reason for all.)
  for (const [f] of breaks) {
    const before = nodeState(node);
    const block = attackDagWire(made.block, 'txs', (list) => list.map((item) => (item === tx ? attackQTx(item, 'cts', f) : item)));
    assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'malformed:qr_body_cts', index: -1 });
    assert.deepEqual(nodeState(node), before, 'a refused block changes nothing');
  }
  assert.equal(node.acceptBlock(made.block).ok, true);
});
