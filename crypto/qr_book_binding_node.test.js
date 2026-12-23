// R77 (domain binding), on the QUILL rules (C-927), through QNode.submitTx and QNode.acceptBlock
// on a developer node. Every transaction digest carries the book id, which names one network
// and its genesis: H('book', name length, name, genesis). A proof made for a book whose name is
// a prefix of this network's, or a longer name, or this network's name over another genesis,
// is not valid here; the same spend made for this book is. The length byte keeps a name and
// the genesis apart, so no other pair gives the same id. (A ballot tag carries no book: it is
// inside a Reserve vote, whose digest binds the book, and a lock id is of one chain only.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { bookId, QR_REGTEST_NAME, QR_REGTEST_BOOK, QR_REGTEST } from './qr/params.js';
import { shareTopTier } from './qr/share_dag.js';
import { blockBody, tierRoots } from './qr/block.js';
import { walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQTx, attackDagWire, attackNodeBlock, referenceProofWire } from './qr/dev_kit.js';

function scene() {
  const { node, clock } = devNode();
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 2) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee: 1n });
  assert.deepEqual(node.submitTx(claim.tx), { ok: true });
  const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  miner.settle();
  const coin = { keys: alice, note: { ...claim.note, d: to.d }, index: miner.placed(mined, claim.tx).positions[0] };
  return { node, clock, alice, miner, coin };
}
const spendFor = (s, book) => honestQTx({
  ledger: s.node.ledger, book, inputs: [s.coin], fee: 100n,
  outputs: [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: s.alice.address(2).addr, value: s.coin.note.value - 1_100n }],
}).tx;

// Books that are not this network's: a prefix of its name, a longer name, its name over another
// genesis, and the public networks' names over its genesis.
const others = () => [
  bookId(QR_REGTEST_NAME.slice(0, -1), QR_REGTEST.genesisId),
  bookId(`${QR_REGTEST_NAME}0`, QR_REGTEST.genesisId),
  bookId(QR_REGTEST_NAME, createHash('sha384').update('another genesis').digest()),
  bookId('shear-testnet-q1', QR_REGTEST.genesisId),
  bookId('shear-mainnet-q1', QR_REGTEST.genesisId),
];

test('a spend made for any other book is refused at the mempool; the same spend for this book is taken', () => {
  const s = scene();
  const books = others();
  assert.equal(new Set([QR_REGTEST_BOOK, ...books].map((b) => b.toString('hex'))).size, books.length + 1, 'every book id differs');
  for (const book of books) assert.deepEqual(s.node.submitTx(spendFor(s, book)), { ok: false, reason: 'spend_proof:binding' });
  assert.equal(s.node.mempool.size, 0);
  assert.deepEqual(s.node.submitTx(spendFor(s, QR_REGTEST_BOOK)), { ok: true });
});

test('attack: a block carrying a spend made for another book is refused and changes nothing', () => {
  const s = scene();
  const { node } = s;
  const honest = spendFor(s, QR_REGTEST_BOOK);
  assert.deepEqual(node.submitTx(honest), { ok: true });
  // R163: a block names the spend first, so the block under attack holds it.
  s.miner.mine();
  const timeMs = node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: node.ledger.blockBytesLimit() });
  const at = made.txs.indexOf(honest);
  const height = node.height;
  for (const book of others()) {
    const block = attackDagWire(made.block, 'txs', (list) => list.map((tx, i) => (i === at ? spendFor(s, book) : tx)));
    // (Under the honest header it is not the header's: refused before a proof is checked.)
    assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'block_template', index: -1 });
    // And in a block really mined over that body, so that its header names it: the ledger says why.
    const roots = tierRoots(blockBody(block.txs, referenceProofWire));
    const mined = attackNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: node.ledger.blockBytesLimit() }, 'template', (t) => ({ ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof })).block;
    assert.deepEqual(node.acceptBlock(attackDagWire(mined, 'txs', () => block.txs)), { ok: false, reason: 'spend_proof:binding', index: at });
    assert.equal(node.height, height);
  }
  assert.equal(node.acceptBlock(made.block).ok, true);
});
