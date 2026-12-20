// R25 (Reserve check job), the ballot on the QUILL rules (C-927), as whitepaper section 10 and
// the settled owner rulings give it: C-792 (the hash bonus never falls below 1 rho; a vote that
// would take it below 1 is invalid) and C-799, C-801 to C-804 (up, down and stay; the choice with
// a unique larger count wins, even by one vote; any tie for first, or no votes, leaves the hash
// bonus unchanged; there is no quorum and no two-thirds bar). Driven on a developer node: every
// lock, deposit and vote goes in by QNode.submitTx as a proven transaction and every block by
// QNode.acceptBlock, over eight epochs of one chain.
import test from 'node:test';
import assert from 'node:assert/strict';
import { RESERVE_LOCK_UNITS, RHO_PER_SHE } from './qr/params.js';
import { tallyBallot, stepHashBonus } from './qr/reserve.js';
import { QPayout } from './qr/payout.js';
import { UNIT_HIDDEN } from './qr/reserve_tx.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQLockTx, honestLockStates, honestQReserve } from './qr/dev_kit.js';

const PI = RESERVE_LOCK_UNITS[0];
// Five locks vote; four more never do, so one vote is under a fifth of the ballot's locks.
const LOCKS = 5;
const QUIET = 4;

function scene() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  let at = 10;
  const fresh = () => alice.address((at += 1));
  const coinOf = (note, a, index) => ({ keys: alice, note: { ...note, d: a.d }, index });
  // Into the mempool, into the next block, and anchored.
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    // R163: the next block names them, and the block after it holds them.
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    miner.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };

  // Coins: fourteen claims of eight final shares each.
  while (miner.credits.length < 112) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claims = Array.from({ length: 14 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, to, claimed.at[i].positions[0]));
  for (const c of coins) assert.ok(c.note.value > PI + RHO_PER_SHE, 'each coin pays for a lock and more');

  // Epoch 0: alice locks LOCKS locks of pi SHE. They count in every later epoch's ballot.
  const owner = fresh();
  const changeTo = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: coins.splice(0, 2), locks: LOCKS, unit: 0, owner: owner.addr, changeAddr: changeTo.addr, fee: 100n });
  const locked = send(lockTx.tx);
  const locks = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  assert.equal(locks.length, LOCKS);
  const quiet = honestQLockTx({ ledger, inputs: coins.splice(0, 2), locks: QUIET, unit: 0, owner: fresh().addr, changeAddr: fresh().addr, fee: 100n });
  send(quiet.tx);
  assert.deepEqual(ledger.liveByUnit, [BigInt(LOCKS + QUIET), 0n]);
  // One coin per lock pays its votes' levies; the rest open the epochs.
  const levies = coins.splice(0, LOCKS);
  const openers = coins;
  return { node, ledger, alice, miner, fresh, coinOf, send, locks, levies, openers };
}

// Mine the running epoch out; the next one starts with the first lock deposit after it.
function nextEpoch(s) {
  while (!s.ledger.reserveEpoch().waiting) s.miner.mine();
  const i = s.openers.findIndex((c) => c.note.value >= PI + 100n);
  assert.ok(i >= 0, 'a coin to open the epoch with');
  const [coin] = s.openers.splice(i, 1);
  const owner = s.fresh();
  const changeTo = s.fresh();
  const opener = honestQLockTx({ ledger: s.ledger, inputs: [coin], locks: 1, unit: 0, owner: owner.addr, changeAddr: changeTo.addr, fee: 100n });
  const opened = s.send(opener.tx);
  s.openers.push(s.coinOf(opener.change, changeTo, opened.at[0].positions[0]));
  assert.equal(s.ledger.reserveEpoch().waiting, false);
  return s.ledger.reserveEpoch().epoch;
}

// Each named lock casts its choice, all in one block; each comes back for the next epoch.
function vote(s, choices) {
  const built = choices.map(([lock, choice]) => {
    const a = s.fresh();
    return { lock, a, b: honestQReserve({ ledger: s.ledger, mode: 'vote', lock: s.locks[lock], choice, input: s.levies[lock], addr: a.addr, fee: 100n }) };
  });
  const sent = s.send(...built.map((v) => v.b.tx));
  built.forEach(({ lock, a, b }, k) => {
    s.locks[lock] = { ...b.next, index: sent.at[k].lockPositions[0] };
    s.levies[lock] = s.coinOf(b.note, a, sent.at[k].positions[0]);
  });
}

test('the ballot follows the whitepaper and the settled rulings: unique lead wins, a tie holds, no quorum, no two-thirds bar, floor 1 rho', () => {
  const s = scene();
  assert.equal(s.node.payout.hashBonusRho, 1n, 'the hash bonus starts at 1 rho');
  const epochs = [
    // [the votes, the result, the hash bonus once that epoch has ended]
    [[[0, 'up']], 'up', 2n, 'one up vote of nine locks passes: no quorum'],
    [[], 'hold', 2n, 'no votes hold'],
    [[[0, 'up'], [1, 'up'], [2, 'up'], [3, 'down'], [4, 'down']], 'up', 3n, 'three up to two down passes: no two-thirds bar'],
    [[[0, 'up'], [1, 'up'], [2, 'down'], [3, 'down'], [4, 'hold']], 'hold', 3n, 'a tie for first holds'],
    [[[0, 'hold'], [1, 'hold'], [2, 'hold'], [3, 'up'], [4, 'up']], 'hold', 3n, 'stay with the most votes wins'],
    [[[0, 'down']], 'down', 2n, 'one down vote passes'],
    [[[0, 'down'], [1, 'down'], [2, 'down'], [3, 'down'], [4, 'down']], 'down', 1n, 'down to the floor'],
    [[[0, 'down'], [1, 'down'], [2, 'down'], [3, 'down'], [4, 'down']], 'down', 1n, 'a down step below 1 rho is not made'],
    [[[2, 'up']], 'up', 2n, 'and up again from the floor'],
  ];
  for (const [votes, result, bonus, why] of epochs) {
    const epoch = nextEpoch(s);
    if (votes.length) vote(s, votes);
    const count = s.ledger.ballotCount();
    assert.equal(count.epoch, epoch);
    assert.deepEqual([count.up, count.hold, count.down], ['up', 'hold', 'down'].map((c) => votes.filter(([, v]) => v === c).length), `${why}: every vote counted`);
    assert.ok(count.live >= BigInt(LOCKS + QUIET), 'the locks that did not vote count in the ballot too');
    while (!s.ledger.reserveEpoch().waiting) s.miner.mine();
    assert.equal(s.ledger.ballotResult(epoch), result, why);
    // The move is paid from the first block after the epoch ends, while the next waits.
    const r = s.miner.mine().r;
    assert.equal(s.node.payout.hashBonusRho, bonus, why);
    assert.ok(r.total.hashBonus % bonus === 0n, 'the block pays the new rate per unit of work');
  }
});

test('one vote per live lock of either unit, never weighted by its size: a lock of pi SHE up and a lock of 5.17 SHE down tie, and the ballot holds (SY-3 A, C-938)', () => {
  const s = scene();
  // Epoch 0: a lock of 5.17 SHE beside the locks of pi SHE, so it counts in epoch 1's ballot.
  const owner = s.fresh();
  const big = honestQLockTx({ ledger: s.ledger, inputs: s.openers.splice(0, 2), locks: 1, unit: 1, owner: owner.addr, changeAddr: s.fresh().addr, fee: 100n });
  const made = s.send(big.tx);
  const [held] = honestLockStates({ built: big, positions: made.at[0].lockPositions, terms: made.r.lockTerms, keys: s.alice, d: owner.d });
  assert.deepEqual(s.ledger.liveByUnit, [BigInt(LOCKS + QUIET), 1n]);
  const levy = s.openers.splice(0, 1)[0];
  const epoch = nextEpoch(s);
  // The lock of pi SHE votes up, the lock of 5.17 SHE down, each through the node.
  vote(s, [[0, 'up']]);
  const down = honestQReserve({ ledger: s.ledger, mode: 'vote', lock: held, choice: 'down', input: levy, addr: s.fresh().addr, fee: 100n });
  assert.equal(down.tx.unit, UNIT_HIDDEN, 'the vote does not show the size of its lock');
  s.send(down.tx);
  const count = s.ledger.ballotCount();
  assert.deepEqual([count.epoch, count.up, count.hold, count.down], [epoch, 1, 0, 1], 'one vote each');
  // Counted by value the larger lock would win; one vote a lock, it is a tie, and a tie holds.
  while (!s.ledger.reserveEpoch().waiting) s.miner.mine();
  assert.equal(s.ledger.ballotResult(epoch), 'hold');
  s.miner.mine();
  assert.equal(s.node.payout.hashBonusRho, 1n, 'no step');
});

test('a ballot count that is no whole number is refused as a count; a bigint and a safe integer are counts (C-934 item 5, C-933 item 7)', () => {
  for (const bad of [1.5, NaN, Infinity, -Infinity, '3', 2 ** 60, null, undefined]) {
    assert.throws(() => tallyBallot({ live: 10, up: bad, hold: 0, down: 0 }), { message: 'qr_ballot_count' }, `up ${String(bad)}`);
    assert.throws(() => tallyBallot({ live: bad, up: 0, hold: 0, down: 0 }), { message: 'qr_ballot_count' }, `live ${String(bad)}`);
  }
  assert.equal(tallyBallot({ live: 10n, up: 3n, hold: 1n, down: 2n }), 'up');
  assert.equal(tallyBallot({ live: 10, up: 3, hold: 1n, down: 2 }), 'up');
});

test('the tally and the step, case by case: three-way ties, two-way ties, the floor, and a count the locks cannot hold', () => {
  const t = (up, hold, down, live = 100) => tallyBallot({ live, up, hold, down });
  assert.equal(t(1, 0, 0), 'up', 'one vote of a hundred');
  assert.equal(t(0, 0, 1), 'down');
  assert.equal(t(0, 1, 0), 'hold');
  assert.equal(t(0, 0, 0), 'hold', 'no votes');
  assert.equal(t(0, 0, 0, 0), 'hold', 'no locks');
  assert.equal(t(4, 4, 4), 'hold', 'a three-way tie');
  assert.equal(t(5, 5, 1), 'hold', 'up tied with stay');
  assert.equal(t(1, 5, 5), 'hold', 'down tied with stay');
  assert.equal(t(5, 1, 5), 'hold', 'up tied with down');
  assert.equal(t(6, 5, 5), 'up', 'by one vote');
  assert.equal(t(5, 5, 6), 'down', 'by one vote');
  assert.equal(t(51, 0, 49), 'up', 'no two-thirds bar');
  assert.throws(() => t(4, 0, 0, 3), /qr_ballot_count/, 'more votes than locks');
  assert.throws(() => t(-1, 0, 0), /qr_ballot_count/);
  assert.equal(stepHashBonus(1n, 'down'), 1n, 'never below 1 rho');
  assert.equal(stepHashBonus(2n, 'down'), 1n);
  assert.equal(stepHashBonus(1n, 'up'), 2n);
  assert.equal(stepHashBonus(3n, 'hold'), 3n);
});

test('attack: a payout is never set up or restored with the hash bonus below 1 rho', () => {
  const { node } = devNode();
  assert.throws(() => new QPayout({ ledger: node.ledger, hashBonusRho: 0n }), /^Error: qr_payout$/);
  assert.equal(new QPayout({ ledger: node.ledger, hashBonusRho: 1n }).hashBonusRho, 1n);
  const saved = node.payout.dump();
  assert.throws(() => node.payout.load({ ...saved, hashBonusRho: 0n }), /qr_payout_load/);
  node.payout.load({ ...saved });
  assert.equal(node.payout.hashBonusRho, 1n);
});
