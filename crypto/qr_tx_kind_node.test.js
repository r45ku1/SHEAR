// R43 (kind check across every output), on the QUILL rules. A QUILL output is a bare note
// commitment with no kind of its own; what a block item is comes from the transaction's kind, one
// of a closed set (a plain spend names none: lock, batch, claim, reserve). The ledger checks that
// by name for every item, and for every spend inside a batch, before it counts a byte or reads a
// proof, so a kind outside the set is refused as such (`tx_kind`) at the mempool. In a block it is
// refused before that: no body can be written with such an item, so the block is not its header's
// (`malformed:qr_tx_kind`). It never rides along unchecked. Driven through QNode.submitTx and
// QNode.acceptBlock on a developer node.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLOCK_KIND } from './qr/lock.js';
import { shareTopTier } from './qr/share_dag.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQTx, honestQBatch, attackQTx, attackDagWire,
} from './qr/dev_kit.js';

function scene() {
  const { node, clock } = devNode();
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 4) miner.mine();
  miner.settle();
  const credits = miner.credits.splice(0, 4);
  const claim = (i) => honestQClaim({ ledger: node.ledger, shares: [credits[i]], addr: alice.address(0).addr, fee: 1n });
  // Two claimed coins, anchored, for the batch case.
  const built = [claim(0), claim(1)];
  for (const c of built) assert.deepEqual(node.submitTx(c.tx), { ok: true });
  const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  miner.settle();
  const coins = built.map((c) => ({ keys: alice, note: { ...c.note, d: alice.address(0).d }, index: miner.placed(mined, c.tx).positions[0] }));
  const spendOf = (coin) => ({
    inputs: [coin], fee: 100n,
    outputs: [{ addr: alice.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_100n }],
  });
  return { node, clock, alice, miner, claim: () => claim(2), coins, spendOf };
}

const nodeState = (node) => ({ height: node.height, pool: node.mempool.size, state: node.ledger.state(), root: node.dag.root, paid: node.payout.paid });

test('attack: a transaction whose kind is outside the closed set is refused by name at the mempool', () => {
  const s = scene();
  const { tx } = s.claim();
  for (const kind of ['mint', 'spend', 'coinbase', 'Claim', '', 7]) {
    assert.deepEqual(s.node.submitTx(attackQTx(tx, 'kind', () => kind)), { ok: false, reason: 'tx_kind' }, `kind ${JSON.stringify(kind)}`);
  }
  assert.equal(s.node.mempool.size, 0);
  assert.deepEqual(s.node.submitTx(tx), { ok: true }, 'the honest claim is taken');
});

test('attack: a batch with a kind on one of its spends is refused by name at the mempool', () => {
  const s = scene();
  const { batch } = honestQBatch({ ledger: s.node.ledger, spends: s.coins.map(s.spendOf) });
  const marked = attackQTx(batch, 'txs', (list) => list.map((one, i) => (i === 1 ? { ...one, kind: QLOCK_KIND } : one)));
  assert.deepEqual(s.node.submitTx(marked), { ok: false, reason: 'tx_kind' });
  assert.equal(s.node.mempool.size, 0);
  assert.deepEqual(s.node.submitTx(batch), { ok: true }, 'the honest batch is taken');
});

test('attack: a block carrying an item of an unknown kind is refused for the kind before it is judged, and changes nothing', () => {
  const s = scene();
  const { node, clock, alice, miner } = s;
  const spend = honestQTx({ ledger: node.ledger, ...s.spendOf(s.coins[0]) }).tx;
  const { tx: claim } = s.claim();
  assert.deepEqual(node.submitTx(spend), { ok: true });
  assert.deepEqual(node.submitTx(claim), { ok: true });
  // R163: the next block names the two, and the block after it, built here, holds them.
  assert.equal(miner.mine({ limit: node.ledger.blockBytesLimit() }).next.length, 2);
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: node.ledger.blockBytesLimit() });
  const at = made.txs.indexOf(claim);
  assert.ok(at >= 0);
  // The block maker swaps in a copy of the claim whose kind names no transaction kind.
  const block = attackDagWire(made.block, 'txs', (list) => list.map((one, i) => (i === at ? attackQTx(one, 'kind', () => 'mint') : one)));
  const before = nodeState(node);
  assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'malformed:qr_tx_kind', index: -1 });
  assert.deepEqual(nodeState(node), before, 'a refused block changes nothing');
  assert.equal(node.acceptBlock(made.block).ok, true, 'the honest block is taken');
  assert.equal(miner.mine().r.ok, true);
});
