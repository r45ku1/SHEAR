// R97 (whitepaper section 2; owner rulings C-819, C-829): the block size rule at the entry a
// peer's block reaches, QNode.acceptBlock. Free up to the median of the last 100 block sizes,
// never below the 6 MiB floor; a block above the median pays pot x (excess / median)^2 out of
// its own total, released in equal whole-rho parts over the next 100 blocks, none burned; no
// block over twice the median or over the 48 MiB ceiling. The ledger and payout tests check the
// pieces; this file drives them through a developer node, the way every block arrives.
import test from 'node:test';
import assert from 'node:assert/strict';
import { SIZE_FLOOR_BYTES, MAX_FRESH_BLOCK_BYTES, DELIVERY_CT_BYTES } from './qr/params.js';
import { QTX_CORE_LEN } from './qr/tx.js';
import { blockBytes } from './qr/ledger.js';
import { sizeMedian } from './qr/payout.js';
import { shareTopTier } from './qr/share_dag.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQTx, referenceProofBytes, REFERENCE_SPEND_PROOF_BYTES,
} from './qr/dev_kit.js';

// Every plain spend is the same size: its core, two fixed-length ciphertexts and its proof.
const TX = QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES + REFERENCE_SPEND_PROOF_BYTES;
// The ruled numbers (C-829), written out here so the test does not take them from the code it
// checks: a 6 MiB floor, a penalty of pot x (excess / median)^2 in whole rho rounded down, and
// a release in equal whole-rho parts over 100 blocks with the remainder in the last.
const FLOOR = 6 * 1024 * 1024;
const RELEASE_BLOCKS = 100;
const ruledPenalty = (bytes, median, pot) => (pot * BigInt(bytes - median) ** 2n) / BigInt(median) ** 2n;
const ruledParts = (penalty) => {
  const parts = new Array(RELEASE_BLOCKS).fill(penalty / BigInt(RELEASE_BLOCKS));
  parts[RELEASE_BLOCKS - 1] += penalty % BigInt(RELEASE_BLOCKS);
  return parts;
};
// As many spends as twice the floor holds: the most a block on a young chain may carry.
const FIT = Math.floor((2 * FLOOR) / TX);

// A developer node whose miner (alice) holds `want` spendable coins. Coins come from claims, then
// each is split in two by a spend until there are enough; every block of the set-up stays at or
// under the median, so no set-up block pays a penalty.
function scene(want) {
  const { node, clock } = devNode({ mempoolBytes: MAX_FRESH_BLOCK_BYTES });
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  let next = 0;
  const coinOf = (note, addressIndex, index) => ({ keys: alice, note: { ...note, d: alice.address(addressIndex).d }, index });
  const mineAll = (built) => {
    for (const b of built) assert.deepEqual(node.submitTx(b.tx), { ok: true });
    const placed = new Map();
    while (node.mempool.size > 0) {
      const mined = miner.mine();
      assert.equal(mined.r.total.penalty, 0n, 'a set-up block stays at the median');
      for (const tx of mined.txs) placed.set(tx, miner.placed(mined, tx));
    }
    miner.settle();
    return built.map((b) => placed.get(b.tx));
  };
  while (miner.credits.length < 4) miner.mine();
  miner.settle();
  const claims = miner.credits.splice(0, 4).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr: alice.address(0).addr, fee: 1n }));
  let coins = mineAll(claims).map((at, i) => coinOf(claims[i].note, 0, at.positions[0]));
  while (coins.length < want) {
    const split = coins.map((coin) => {
      const a = (next += 1);
      const b = (next += 1);
      const half = (coin.note.value - 100n) / 2n;
      const built = honestQTx({
        ledger: node.ledger, inputs: [coin], fee: 100n,
        outputs: [{ addr: alice.address(a).addr, value: half }, { addr: alice.address(b).addr, value: coin.note.value - 100n - half }],
      });
      return { ...built, a, b };
    });
    coins = mineAll(split).flatMap((at, i) => [coinOf(split[i].notes[0], split[i].a, at.positions[0]), coinOf(split[i].notes[1], split[i].b, at.positions[1])]);
  }
  const spend = (coin) => honestQTx({
    ledger: node.ledger, inputs: [coin], fee: 100n,
    outputs: [{ addr: alice.address(9_000).addr, value: 1_000n }, { addr: alice.address(9_001).addr, value: coin.note.value - 1_100n }],
  }).tx;
  return { node, clock, alice, miner, coins, spend };
}

const nodeState = (node) => ({ height: node.height, pool: node.mempool.size, state: node.ledger.state(), root: node.dag.root, paid: node.payout.paid });

test('an honest block above the median pays its penalty out of its own total, and the next 100 blocks pay it back in full', () => {
  const s = scene(FIT);
  const { node, miner } = s;
  assert.equal(SIZE_FLOOR_BYTES, FLOOR);
  assert.equal(sizeMedian(node.ledger.sizes), FLOOR, 'a young chain: the median is the floor');
  assert.equal(node.ledger.blockBytesLimit(), 2 * FLOOR);
  for (const coin of s.coins.slice(0, FIT)) assert.deepEqual(node.submitTx(s.spend(coin)), { ok: true });

  // The miner asks for a block up to the limit, not only up to the median. R163: the limit
  // bounds the list its block names, and the block after it holds that list.
  const named = miner.mine({ limit: node.ledger.blockBytesLimit() });
  assert.equal(named.txs.length, 0);
  assert.equal(named.next.length, FIT);
  assert.equal(named.r.total.penalty, 0n);
  const paidBefore = node.payout.paid;
  // Its child holds the list within the room it is given (SY-27 A, C-1003): up to the limit.
  const big = miner.mine({ limit: node.ledger.blockBytesLimit() });
  assert.equal(big.r.ok, true);
  assert.equal(big.txs.length, FIT);
  const bytes = blockBytes(big.txs, referenceProofBytes);
  assert.ok(bytes > FLOOR && bytes <= 2 * FLOOR, 'above the median, inside twice it');
  const t = big.r.total;
  const penalty = ruledPenalty(bytes, FLOOR, t.pot);
  assert.ok(penalty > 0n && penalty < t.pot);
  assert.equal(t.penalty, penalty, 'the node took the penalty of the ruled formula');
  assert.equal(t.total, t.pot + t.hashBonus + t.levy - penalty + t.released, 'out of the block\'s own total');

  // The next 100 blocks each pay one part back; the block after them pays nothing back.
  const parts = ruledParts(penalty);
  assert.ok(penalty % BigInt(RELEASE_BLOCKS) > 0n, 'this penalty has a remainder, so the last part differs');
  let emitted = t.pot + t.hashBonus + t.levy;
  let released = 0n;
  for (let k = 1; k <= RELEASE_BLOCKS + 1; k++) {
    const r = miner.mine().r;
    assert.equal(r.total.penalty, 0n);
    assert.equal(r.total.released, k <= RELEASE_BLOCKS ? parts[k - 1] : 0n, `block ${k} after`);
    released += r.total.released;
    emitted += r.total.pot + r.total.hashBonus + r.total.levy;
  }
  assert.equal(released, penalty, 'every rho of the penalty came back');
  assert.equal(node.payout.paid - paidBefore, emitted, 'nothing was burned: the blocks paid the full emission');
});

test('attack: a block over twice the median reaches the node and is refused, changing nothing', () => {
  const s = scene(FIT + 1);
  const { node, clock, alice, miner } = s;
  for (const coin of s.coins.slice(0, FIT + 1)) assert.deepEqual(node.submitTx(s.spend(coin)), { ok: true });

  // The attack mark: the block maker's own size limit raised to the 48 MiB ceiling, so its
  // block carries every held spend. Its header, template and shares are made honestly for that
  // body, so the only rule it breaks is the size limit. R163: the maker's block before it names
  // every held spend (a list is not bound by size; a block that holds none is always valid,
  // C-859), and the node takes that block.
  const byMaker = () => {
    const timeMs = node.tip.timeMs + 90_000n;
    clock.ms = timeMs;
    node.ledger.blockBytesLimit = () => MAX_FRESH_BLOCK_BYTES;
    try {
      return honestNodeBlock({ node, keys: alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: MAX_FRESH_BLOCK_BYTES });
    } finally {
      delete node.ledger.blockBytesLimit;
    }
  };
  const naming = byMaker();
  assert.deepEqual([naming.txs.length, naming.next.length], [0, FIT + 1]);
  assert.equal(node.acceptBlock(naming.block).ok, true);
  const made = byMaker();
  assert.equal(made.txs.length, FIT + 1);
  const bytes = blockBytes(made.txs, referenceProofBytes);
  assert.ok(bytes > node.ledger.blockBytesLimit() && bytes < MAX_FRESH_BLOCK_BYTES, 'over twice the median, under the ceiling');

  const before = nodeState(node);
  assert.deepEqual(node.acceptBlock(made.block), { ok: false, reason: 'block_size_limit', index: -1 });
  assert.deepEqual(nodeState(node), before, 'a refused block changes nothing');

  // The honest miner's next block on the same tip is taken. Even asked for the whole 48 MiB, the
  // node's candidate holds no more than twice the median: the ledger drops what does not fit.
  // R163, SY-27 A: the list the tip named does not fit, so the honest block holds the part of
  // it that does, in the order named, and names the one left for the block after it.
  const honest = miner.mine({ limit: MAX_FRESH_BLOCK_BYTES });
  assert.equal(honest.r.ok, true);
  assert.deepEqual([honest.txs.length, honest.next.length], [FIT, 1]);
  const after = miner.mine({ limit: MAX_FRESH_BLOCK_BYTES });
  assert.equal(after.r.ok, true);
  assert.equal(after.txs.length, 1);
});

test('a miner asking for no limit builds a block of at most the median, which pays no penalty', () => {
  const s = scene(FIT);
  const { node, miner } = s;
  for (const coin of s.coins.slice(0, FIT)) assert.deepEqual(node.submitTx(s.spend(coin)), { ok: true });
  // R163: the limit bounds the list a block names; the block after it holds that list.
  const named = miner.mine();
  assert.equal(named.next.length, Math.floor(FLOOR / TX));
  const mined = miner.mine();
  assert.ok(blockBytes(mined.txs, referenceProofBytes) <= FLOOR);
  assert.equal(mined.txs.length, Math.floor(FLOOR / TX));
  assert.equal(mined.r.total.penalty, 0n);
});
