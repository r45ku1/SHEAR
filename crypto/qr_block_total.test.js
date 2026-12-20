// The block total and its size penalty terms (whitepaper sections 2, 5 and 6). Each block pays
// its whole total (pot, hash bonus and levy, less its own size penalty, plus its share of earlier
// penalties being released) across the credited work at one rate per unit of work. No part of the
// total goes to the finder alone: a participant's share earns pot and levy as well as the hash
// bonus (owner ruling of 12 Dec 2026). A size penalty is never burned.
// Driven through QPayout.applyBlock, the entry a block's payout reaches.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger, blockBytes } from './qr/ledger.js';
import { QTX_CORE_LEN } from './qr/tx.js';
import {
  QPayout, potRho, sizeMedian, sizePenalty, releaseParts, creditByWork,
  POT_START_RHO, POT_STEP_RHO, POT_FLOOR_RHO, SIZE_FLOOR_BYTES, SIZE_MEDIAN_BLOCKS, PENALTY_RELEASE_BLOCKS, POOL_FEE_MAX_BPS,
} from './qr/payout.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE, DELIVERY_CT_BYTES } from './qr/params.js';
import {
  walletKeys, honestFunding, settleLedger, honestQTx, honestQClaim, honestMinedShare, attackPay,
  referenceVerifySpend, referenceVerifyClaim, referenceProofBytes, REFERENCE_SPEND_PROOF_BYTES,
} from './qr/dev_kit.js';

// 48-block epochs: the payout reads the ledger's Reserve clock.
const EPOCH_BLOCKS = 48;
const NET = { epochBlocks: EPOCH_BLOCKS, graceBlocks: 1, cutoffBlocks: 6, voteBlocks: 42, initialRateBps: 281 };
const MIB = 1024 * 1024;

function scene({ hashBonusRho = 1n, fund = [] } = {}) {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: NET });
  const alice = walletKeys();
  const bob = walletKeys();
  const coins = fund.length ? honestFunding({ ledger, keys: alice, values: fund }) : [];
  const payout = new QPayout({ ledger, hashBonusRho });
  return { ledger, payout, alice, bob, coins };
}

// A block found by alice (work 1,000) with bob's participant share (work 3,000) in the window.
function twoMiners(s, more = {}) {
  const finder = honestMinedShare({ keys: s.alice, work: 1_000n });
  const part = honestMinedShare({ keys: s.bob, work: 3_000n });
  return { finder, part, pay: { window: [part.entry, finder.entry], newWork: 0n, matured: [], ...more } };
}

const spend = (s, coin, fee = 100n) => honestQTx({
  ledger: s.ledger, inputs: [coin], fee,
  outputs: [{ addr: s.alice.address(1).addr, value: 400n }, { addr: s.alice.address(2).addr, value: coin.note.value - 400n - fee }],
}).tx;
// Every plain spend is the same size (fixed-length ciphertexts), so a block's size is a count.
const TX = QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES + REFERENCE_SPEND_PROOF_BYTES;

test('the pot starts at 1 SHE, falls 0.01 SHE each epoch and stays at 0.20 SHE from epoch 80', () => {
  assert.equal(POT_START_RHO, RHO_PER_SHE);
  assert.equal(POT_STEP_RHO, RHO_PER_SHE / 100n);
  assert.equal(POT_FLOOR_RHO, RHO_PER_SHE / 5n);
  assert.equal(potRho(0), 100_000_000_000n);
  assert.equal(potRho(1), 99_000_000_000n);
  assert.equal(potRho(79), 21_000_000_000n);
  assert.equal(potRho(80), 20_000_000_000n);
  assert.equal(potRho(81), 20_000_000_000n);
  assert.equal(potRho(5_000), 20_000_000_000n);
  assert.throws(() => potRho(-1), /qr_epoch/);
  assert.throws(() => potRho(1.5), /qr_epoch/);
  // The epoch is read from the height: blocks 1 to 40 are epoch 0 on this test ledger.
  const s = scene();
  assert.equal(s.payout.potAt(1), potRho(0));
  assert.equal(s.payout.potAt(EPOCH_BLOCKS), potRho(0));
  assert.equal(s.payout.potAt(EPOCH_BLOCKS + 1), potRho(1));
});

test('a block pays its whole total by work at one rate: a participant earns pot and levy, not only hash bonus', () => {
  const s = scene({ hashBonusRho: 1n, fund: [10_000n] });
  const tx = spend(s, s.coins[0], 777n);
  const { finder, part, pay } = twoMiners(s, { newWork: 4_000n });
  const r = s.payout.applyBlock([tx], pay);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual(r.total, { pot: RHO_PER_SHE, hashBonus: 4_000n, levy: 777n, penalty: 0n, released: 0n, total: RHO_PER_SHE + 4_777n });
  // One rate per unit of work: the participant did 3/4 of the work and takes 3/4 of everything.
  const total = RHO_PER_SHE + 4_777n;
  const partPaid = s.payout.accrued(part.entry.commitment);
  const finderPaid = s.payout.accrued(finder.entry.commitment);
  assert.equal(partPaid + finderPaid, total, 'the block pays out exactly its total');
  assert.equal(partPaid, (total * 3n) / 4n);
  assert.ok(partPaid > 3_000n, 'more than its hash bonus alone');
  assert.ok(partPaid >= (RHO_PER_SHE * 3n) / 4n, 'its share of the pot');
});

test('attack: a block cannot name its own amounts, pay the finder alone a part, or pay nobody', () => {
  const s = scene();
  const { finder, part, pay } = twoMiners(s);
  const refused = (p) => s.payout.applyBlock([], p).reason;
  // The pay statement is the work window, the new work and the matured shares: no amounts.
  assert.equal(refused(attackPay(pay, 'credits', () => [finder.entry])), 'malformed:pay');
  assert.equal(refused(attackPay(pay, 'finderPot', () => RHO_PER_SHE)), 'malformed:pay');
  assert.equal(refused(attackPay(pay, 'window', (w) => w.map((e) => ({ ...e, amount: 5n })))), 'malformed:pay_share');
  assert.equal(refused(attackPay(pay, 'window', () => [])), 'pay_window');
  assert.equal(refused(attackPay(pay, 'window', (w) => [w[0], w[0]])), 'pay_share_repeat');
  assert.equal(refused(attackPay(pay, 'window', (w) => [{ ...w[0], work: 0n }, w[1]])), 'malformed:pay_share');
  assert.equal(refused(attackPay(pay, 'newWork', () => -1n)), 'malformed:pay');
  assert.equal(refused(undefined), 'malformed:pay');
  assert.equal(s.ledger.height, 0, 'a refused block changes nothing');
  assert.equal(s.payout.accrued(part.entry.commitment), 0n);
  assert.equal(s.payout.applyBlock([], pay).ok, true);
});

test('credit by work pays every rho of an odd total, in window order', () => {
  const s = scene();
  const shares = [7n, 1n, 13n, 2n].map((work) => honestMinedShare({ keys: s.alice, work }).entry);
  const paid = creditByWork(1_000_003n, shares);
  assert.equal(paid.reduce((a, c) => a + c.amount, 0n), 1_000_003n);
  // Each share's credit is within one rho of its exact part.
  paid.forEach((c, i) => {
    const exact = (1_000_003n * shares[i].work) / 23n;
    assert.ok(c.amount === exact || c.amount === exact + 1n, `share ${i}`);
    assert.ok(c.commitment.equals(shares[i].commitment));
  });
  assert.deepEqual(creditByWork(1_000_003n, shares), paid, 'the same on every node');
});

test('a share that pays a pool fee splits its credit with the pool: at most 2%, never added on top', () => {
  const s = scene();
  const pool = walletKeys();
  const solo = honestMinedShare({ keys: s.alice, work: 1_000n });
  const pooled = honestMinedShare({ keys: s.bob, work: 1_000n, feeBps: 200, poolKeys: pool });
  assert.equal(POOL_FEE_MAX_BPS, 200);
  const r = s.payout.applyBlock([], { window: [pooled.entry, solo.entry], newWork: 0n, matured: [] });
  assert.equal(r.ok, true, r.reason);
  const half = RHO_PER_SHE / 2n;
  assert.equal(s.payout.accrued(solo.entry.commitment), half);
  assert.equal(s.payout.accrued(pooled.entry.poolCommitment), half / 50n);
  assert.equal(s.payout.accrued(pooled.entry.commitment), half - half / 50n);
  const t = scene();
  const over = honestMinedShare({ keys: t.bob, work: 1_000n, feeBps: 200, poolKeys: pool });
  const refused = (f, g) => t.payout.applyBlock([], attackPay({ window: [over.entry], newWork: 0n, matured: [] }, 'window', (w) => [{ ...w[0], [f]: g(w[0][f]) }])).reason;
  assert.equal(refused('feeBps', () => 201), 'pay_fee_rate');
  assert.equal(refused('feeBps', () => 0), 'malformed:pay_share', 'a fee commitment with no fee');
  assert.equal(refused('poolCommitment', () => undefined), 'malformed:pay_share', 'a fee with no pool commitment');
});

test('attack: a pool commitment that collides stops no block; that fee is not paid and stays with the share', () => {
  // The window comes from the share DAG: a block cannot leave a share out. A miner picks its
  // share's pool commitment freely, so a colliding one must never make every block invalid
  // (review finding, Mining Economics P2-4).
  const pool = walletKeys();
  const half = RHO_PER_SHE / 2n;
  const pooledShare = (s) => honestMinedShare({ keys: s.bob, work: 1_000n, feeBps: 200, poolKeys: pool });
  const run = (s, window, matured = []) => {
    const r = s.payout.applyBlock([], { window, newWork: 0n, matured });
    assert.equal(r.ok, true, r.reason);
    return r;
  };
  const aim = (entry, at) => attackPay(entry, 'poolCommitment', () => at);

  // Aimed at its own commitment, the share keeps its whole credit.
  let s = scene();
  let solo = honestMinedShare({ keys: s.alice, work: 1_000n });
  let bad = pooledShare(s).entry;
  run(s, [aim(bad, bad.commitment), solo.entry]);
  assert.equal(s.payout.accrued(bad.commitment), half);
  assert.equal(s.payout.accrued(solo.entry.commitment), half);

  // Another share's commitment, whichever comes first in the window: the other share is paid
  // its own credit and not a rho more.
  for (const first of [true, false]) {
    s = scene();
    solo = honestMinedShare({ keys: s.alice, work: 1_000n });
    bad = aim(pooledShare(s).entry, solo.entry.commitment);
    run(s, first ? [bad, solo.entry] : [solo.entry, bad]);
    assert.equal(s.payout.accrued(solo.entry.commitment), half);
    assert.equal(s.payout.accrued(bad.commitment), half);
    assert.equal(s.payout.paid, RHO_PER_SHE);
  }

  // Two shares name one pool commitment. The first pays its fee there, the second keeps its own.
  s = scene();
  const one = pooledShare(s).entry;
  const two = aim(pooledShare(s).entry, one.poolCommitment);
  run(s, [one, two]);
  assert.equal(s.payout.accrued(one.poolCommitment), half / 50n);
  assert.equal(s.payout.accrued(one.commitment), half - half / 50n);
  assert.equal(s.payout.accrued(two.commitment), half);

  // A commitment that matures in this block, or matured before: nothing more is ever paid to it.
  s = scene();
  const old = honestMinedShare({ keys: s.alice, work: 1_000n });
  const keep = honestMinedShare({ keys: s.alice, work: 1_000n });
  run(s, [old.entry, keep.entry]);
  const now = aim(pooledShare(s).entry, old.entry.commitment);
  const r = run(s, [keep.entry, now], [old.entry.commitment]);
  assert.equal(r.credits.length, 1, 'the matured share enters the claim tree once');
  assert.equal(s.ledger.credited, half);
  assert.equal(s.payout.accrued(old.entry.commitment), 0n);
  assert.equal(s.payout.accrued(now.commitment), half);
  const later = aim(pooledShare(s).entry, old.entry.commitment);
  run(s, [keep.entry, later]);
  assert.equal(s.payout.accrued(old.entry.commitment), 0n);
  assert.equal(s.payout.accrued(later.commitment), half);
  assert.equal(s.payout.paid, 3n * RHO_PER_SHE);

  // A share listed twice is still no window, and a matured share is still never paid again.
  const refused = (window) => s.payout.applyBlock([], { window, newWork: 0n, matured: [] }).reason;
  assert.equal(refused([keep.entry, keep.entry]), 'pay_share_repeat');
  assert.equal(refused([keep.entry, old.entry]), 'pay_share_matured');
});

test('the size median is the middle of the last 100 block sizes and never below the working floor', () => {
  assert.equal(SIZE_MEDIAN_BLOCKS, 100);
  assert.equal(SIZE_FLOOR_BYTES, 6 * MIB);
  assert.equal(sizeMedian([]), SIZE_FLOOR_BYTES);
  assert.equal(sizeMedian(new Array(100).fill(400_000)), SIZE_FLOOR_BYTES);
  assert.equal(sizeMedian([...new Array(49).fill(0), ...new Array(51).fill(10 * MIB)]), 10 * MIB);
  assert.equal(sizeMedian([...new Array(51).fill(0), ...new Array(49).fill(10 * MIB)]), SIZE_FLOOR_BYTES);
  // Only the last 100 count; a short history counts the missing blocks as empty.
  assert.equal(sizeMedian([...new Array(500).fill(40 * MIB), ...new Array(100).fill(8 * MIB)]), 8 * MIB);
  assert.equal(sizeMedian(new Array(40).fill(40 * MIB)), SIZE_FLOOR_BYTES);
  assert.equal(sizeMedian(new Array(100).fill(47 * MIB)), 47 * MIB);
});

test('the size penalty is 0 up to the median and rises with the square of the excess, to the whole pot at twice the median', () => {
  const pot = RHO_PER_SHE;
  const M = 6 * MIB;
  assert.equal(sizePenalty({ bytes: 0, median: M, pot }), 0n);
  assert.equal(sizePenalty({ bytes: M, median: M, pot }), 0n);
  assert.equal(sizePenalty({ bytes: M + M / 2, median: M, pot }), pot / 4n);
  assert.equal(sizePenalty({ bytes: 2 * M, median: M, pot }), pot);
  assert.equal(sizePenalty({ bytes: M + 1, median: M, pot }), 0n, 'whole rho, rounded down');
  assert.equal(sizePenalty({ bytes: 2 * M + 1, median: M, pot }), null, 'over twice the median: no such block');
});

test('a penalty is released in equal whole-rho parts over 100 blocks, the remainder in the last', () => {
  assert.equal(PENALTY_RELEASE_BLOCKS, 100);
  const parts = releaseParts(25_000_000_033n);
  assert.equal(parts.length, 100);
  assert.equal(parts.reduce((a, b) => a + b, 0n), 25_000_000_033n);
  assert.deepEqual([...new Set(parts.slice(0, 99))], [250_000_000n]);
  assert.equal(parts[99], 250_000_033n);
  assert.deepEqual(releaseParts(0n), new Array(100).fill(0n));
  assert.equal(releaseParts(7n)[99], 7n);
});

test('an oversized block pays its penalty out of its own total, and the next 100 blocks pay it back in full', () => {
  const s = scene({ fund: new Array(25).fill(10_000n) });
  // 25 spends: about 9 MiB, between the 6 MiB floor and twice it.
  const big = s.coins.map((coin) => spend(s, coin));
  const bytes = blockBytes(big, referenceProofBytes);
  assert.equal(bytes, 25 * TX);
  assert.ok(bytes > SIZE_FLOOR_BYTES && bytes < 2 * SIZE_FLOOR_BYTES);
  const miner = () => honestMinedShare({ keys: s.bob, work: 10n }).entry;
  const first = s.payout.applyBlock(big, { window: [miner()], newWork: 0n, matured: [] });
  assert.equal(first.ok, true, first.reason);
  const pot = s.payout.potAt(s.ledger.height);
  const penalty = sizePenalty({ bytes, median: SIZE_FLOOR_BYTES, pot });
  assert.ok(penalty > 0n && penalty < pot);
  assert.deepEqual(first.total, { pot, hashBonus: 0n, levy: 2_500n, penalty, released: 0n, total: pot - penalty + 2_500n });
  const parts = releaseParts(penalty);
  let paid = first.total.total;
  let minted = pot;
  let released = 0n;
  for (let k = 1; k <= PENALTY_RELEASE_BLOCKS + 1; k++) {
    const r = s.payout.applyBlock([], { window: [miner()], newWork: 0n, matured: [] });
    assert.equal(r.ok, true, r.reason);
    assert.equal(r.total.penalty, 0n);
    assert.equal(r.total.released, k <= PENALTY_RELEASE_BLOCKS ? parts[k - 1] : 0n, `block ${k}`);
    assert.equal(r.total.total, r.total.pot + r.total.released);
    paid += r.total.total;
    minted += r.total.pot;
    released += r.total.released;
  }
  assert.equal(released, penalty, 'never burned');
  assert.equal(paid, minted + 2_500n, 'miners receive the full emission and the levy');
  assert.equal(s.payout.paid, paid);
});

test('attack: a block over twice the median is refused; one just inside pays nearly its whole pot', () => {
  // The most spends inside twice the 6 MiB floor. (The 48 MiB ceiling: qr_block_bytes.test.js.)
  const fit = Math.floor((2 * SIZE_FLOOR_BYTES) / TX);
  const s = scene({ fund: new Array(fit + 1).fill(10_000n) });
  const txs = s.coins.map((coin) => spend(s, coin));
  const entry = () => honestMinedShare({ keys: s.bob, work: 10n }).entry;
  assert.ok(blockBytes(txs, referenceProofBytes) > 2 * SIZE_FLOOR_BYTES);
  assert.deepEqual(s.payout.applyBlock(txs, { window: [entry()], newWork: 0n, matured: [] }), { ok: false, reason: 'block_size_limit', index: -1 });
  // The ledger keeps the same limit by itself (review finding PROT-QD-1): a block that reaches it
  // without the payout is refused for the same reason, and nothing changes.
  assert.equal(s.ledger.blockBytesLimit(), 2 * SIZE_FLOOR_BYTES);
  const size = s.ledger.tree.size;
  assert.deepEqual(s.ledger.checkBlock(txs), { ok: false, reason: 'block_size_limit', index: -1 });
  assert.deepEqual(s.ledger.applyBlock(txs), { ok: false, reason: 'block_size_limit', index: -1 });
  assert.equal(s.ledger.tree.size, size);
  assert.equal(s.ledger.checkBlock(txs.slice(1)).ok, true, 'one spend fewer is inside the limit for both');
  const r = s.payout.applyBlock(txs.slice(1), { window: [entry()], newWork: 0n, matured: [] });
  assert.equal(r.ok, true, r.reason);
  assert.equal(r.total.penalty, sizePenalty({ bytes: fit * TX, median: SIZE_FLOOR_BYTES, pot: r.total.pot }));
  assert.ok(r.total.penalty > (r.total.pot * 9n) / 10n && r.total.penalty <= r.total.pot);
  assert.equal(r.total.total, r.total.pot - r.total.penalty + r.total.levy);
});

test('a share that has left the window matures: its whole accrued credit enters the claim tree once and is claimed', () => {
  const s = scene();
  const { finder, part, pay } = twoMiners(s);
  assert.equal(s.payout.applyBlock([], pay).ok, true);
  assert.equal(s.payout.applyBlock([], pay).ok, true, 'a share is paid by every block whose window holds it');
  const owed = s.payout.accrued(part.entry.commitment);
  assert.equal(owed, (RHO_PER_SHE * 3n) / 2n);
  const next = honestMinedShare({ keys: s.alice, work: 50n });
  const still = { window: [finder.entry, next.entry], newWork: 0n, matured: [part.entry.commitment] };
  // Attacks first, each from the honest statement with one field broken.
  const refused = (p) => s.payout.applyBlock([], p).reason;
  assert.equal(refused(attackPay(still, 'matured', (m) => [...m, finder.entry.commitment])), 'pay_matured_in_window');
  assert.equal(refused(attackPay(still, 'matured', (m) => [...m, m[0]])), 'pay_matured_repeat');
  assert.equal(refused(attackPay(still, 'matured', () => [honestMinedShare({ keys: s.bob, work: 1n }).entry.commitment])), 'pay_matured_unknown');
  const r = s.payout.applyBlock([], still);
  assert.equal(r.ok, true, r.reason);
  assert.equal(s.payout.accrued(part.entry.commitment), 0n);
  assert.equal(s.ledger.credited, owed);
  // Once matured a share is never paid or matured again.
  assert.equal(refused(attackPay(still, 'window', (w) => [...w, part.entry])), 'pay_share_matured');
  assert.equal(refused(still), 'pay_matured_unknown');
  // Bob claims exactly what the blocks paid his share, less the levy.
  settleLedger(s.ledger);
  const { tx, note } = honestQClaim({ ledger: s.ledger, shares: [{ share: { ...part.share, amount: owed }, index: r.credits[0] }], addr: s.bob.address(0).addr, fee: 5n });
  assert.equal(s.ledger.applyBlock([tx]).ok, true);
  assert.equal(note.value, owed - 5n);
});
