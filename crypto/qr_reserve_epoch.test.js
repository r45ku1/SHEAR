// When a Reserve epoch begins (owner ruling C-836, C-838; docs/qr/QR-DESIGN.md section 25).
// Epoch 0 starts at block 0. Every later epoch starts with the block that holds the first lock
// deposit mined after the epoch before it ended; until then it waits: locks of ended epochs are
// withdrawn, ended periods are claimed, nothing accrues and no vote is open. The block pot keeps
// its own clock from genesis. Driven through QLedger.applyBlock and QPayout.applyBlock; honest
// transactions come from the shared builder kit.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { QPayout, potRho } from './qr/payout.js';
import { RESERVE_LOCK_UNITS, RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { RESERVE_REGTEST, RESERVE_PERIODS, lockTerms, periodReturnRho } from './qr/reserve.js';
import {
  walletKeys, honestFunding, settleLedger, honestQLockTx, honestLockStates, honestQReserve, honestMinedShare,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const [PI] = RESERVE_LOCK_UNITS;
const NET = RESERVE_REGTEST;
const EPOCH = NET.epochBlocks;
const PERIOD = EPOCH / RESERVE_PERIODS;
const newLedger = (extra = {}) => new QLedger({
  verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve,
  proofBytes: referenceProofBytes, book: BOOK, reserve: NET, ...extra,
});
function mineTo(s, height) {
  while (s.ledger.height < height) assert.equal(s.ledger.applyBlock([]).ok, true);
}

// One lock transaction of `who`, built on the ledger as it stands, and how to mine it alone.
function lockTx(s, who, coin, locks = 1) {
  const owner = who.address(5);
  const built = honestQLockTx({ ledger: s.ledger, inputs: [coin], locks, owner: owner.addr, changeAddr: who.address(6).addr, fee: 100n });
  const states = (r) => honestLockStates({ built, positions: r.lockPositions[0], terms: r.lockTerms, keys: who, d: owner.d });
  return { built, states };
}
function deposit(s, who, coin, locks = 1) {
  const made = lockTx(s, who, coin, locks);
  const r = s.ledger.applyBlock([made.built.tx]);
  assert.equal(r.ok, true, r.reason);
  return { r, held: made.states(r) };
}

// Alice holds `locks` locks made early in epoch 0 and, with `late`, one more made in its
// cutoff (held from period 1 of epoch 1). Bob holds coins to deposit with later. The ledger
// stands inside epoch 0.
function scene({ locks = 3, late = false, extra } = {}) {
  const ledger = newLedger(extra);
  const alice = walletKeys();
  const bob = walletKeys();
  const s = { ledger, alice, bob };
  const mine = honestFunding({ ledger, keys: alice, values: [30n * SHE, 4n * SHE, SHE, SHE, SHE, SHE] });
  s.bobCoins = honestFunding({ ledger, keys: bob, values: [4n * SHE, 4n * SHE, SHE, SHE] });
  s.coins = mine.slice(2);
  s.held = deposit(s, alice, mine[0], locks).held;
  if (late) {
    mineTo(s, EPOCH - NET.cutoffBlocks + 5);
    const d = deposit(s, alice, mine[1]);
    assert.deepEqual(d.r.lockTerms, { unlock: 1n, next: 16n }, 'made in the cutoff: held from period 1 of the next epoch');
    s.late = d.held[0];
  }
  settleLedger(ledger);
  return s;
}
const act = (s, who, mode, lock, opts = {}) => honestQReserve({ ledger: s.ledger, mode, lock, addr: who.address(7).addr, fee: 100n, ...opts });

test('the terms of a lock come from its epoch and its block in that epoch', () => {
  assert.deepEqual(lockTerms(0, 1, NET), { unlock: 1n, next: 0n });
  assert.deepEqual(lockTerms(0, 421, NET), { unlock: 1n, next: 16n });
  assert.deepEqual(lockTerms(1, 1, NET), { unlock: 2n, next: 16n }, 'the block that starts epoch 1 is in its grace window');
  assert.deepEqual(lockTerms(3, 11, NET), { unlock: 4n, next: 49n });
  assert.throws(() => lockTerms(1, 0, NET), /qr_reserve_height/);
  assert.throws(() => lockTerms(1, EPOCH + 1, NET), /qr_reserve_height/, 'an epoch has no block past its length');
  assert.throws(() => lockTerms(-1, 1, NET), /qr_reserve_epoch/);
});

test('epoch 0 starts at block 0 and runs one epoch length; then epoch 1 waits and no number of empty blocks starts it', () => {
  const s = { ledger: newLedger() };
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 0, start: 0, waiting: false });
  mineTo(s, EPOCH - 1);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 0, start: 0, waiting: false });
  mineTo(s, EPOCH);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start: null, waiting: true });
  assert.equal(s.ledger.nextEpoch(), 1);
  assert.equal(s.ledger.rateOf(1), 281, 'the rate of the epoch that waits is fixed as the one before ends');
  assert.equal(s.ledger.ballotResult(0), 'hold');
  mineTo(s, 3 * EPOCH + 5);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start: null, waiting: true }, 'no empty epoch rolls forward');
  assert.equal(s.ledger.rateOf(2), undefined);
  assert.equal(s.ledger.ballotResult(1), undefined);
});

test('a deposit inside a running epoch does not start the next; the first deposit after the end does, and its block is block 1', () => {
  const s = scene({ locks: 2 });
  // Alice's locks were made in epoch 0. Epoch 0 ends; they start nothing.
  mineTo(s, EPOCH + 37);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start: null, waiting: true });
  const first = deposit(s, s.bob, s.bobCoins[0]);
  const start = EPOCH + 37;
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start, waiting: false });
  assert.deepEqual(first.r.lockTerms, { unlock: 2n, next: 16n }, 'in the grace window: held from period 1');
  assert.equal(first.held[0].lock.unlock, 2n);
  // A second deposit, in block 11 of epoch 1, is past the grace window and starts nothing.
  mineTo(s, start + 10);
  const second = deposit(s, s.bob, s.bobCoins[1]);
  assert.deepEqual(second.r.lockTerms, { unlock: 2n, next: 17n });
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start, waiting: false });
  // Epoch 1 is one epoch length from its own start, not from genesis.
  mineTo(s, 2 * EPOCH);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start, waiting: false });
  assert.equal(s.ledger.rateOf(2), undefined);
  mineTo(s, start + EPOCH - 1);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start, waiting: false });
  mineTo(s, start + EPOCH);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 2, start: null, waiting: true });
  assert.equal(s.ledger.rateOf(2), 281);
  assert.equal(s.ledger.ballotResult(1), 'hold');
});

test('while the next epoch waits: ended periods are claimed and unlocked locks withdrawn, nothing accrues and no vote is open', () => {
  const s = scene({ locks: 3, late: true });
  mineTo(s, 2 * EPOCH + 100);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start: null, waiting: true });
  // No vote is taken: the rule names no epoch to cast in until the epoch starts. (The kit names
  // the waiting epoch's ballot, which takes effect in epoch 2.)
  const ballot = act(s, s.alice, 'vote', s.held[0], { choice: 'up', input: s.coins[0] });
  assert.equal(ballot.tx.num, 2n);
  assert.equal(s.ledger.applyBlock([ballot.tx]).reason, 'reserve_waiting');
  // A period of epoch 0 that ended is paid at epoch 0's rate.
  const claim = act(s, s.alice, 'claim', s.held[1]);
  assert.equal(claim.mint, periodReturnRho(PI, 281));
  assert.equal(s.ledger.applyBlock([claim.tx]).ok, true);
  // Period 1 of epoch 1 has not begun, however many blocks have passed: nothing accrues.
  const early = act(s, s.alice, 'claim', s.late);
  assert.equal(early.tx.num, 16n);
  assert.equal(s.ledger.applyBlock([early.tx]).reason, 'claim_early');
  // A lock of the ended epoch is unlocked and comes back.
  const out = act(s, s.alice, 'withdraw', s.held[0]);
  assert.equal(out.tx.num, 1n);
  assert.equal(s.ledger.applyBlock([out.tx]).ok, true);
  assert.equal(s.ledger.liveLocks, 3n);
  assert.equal(s.ledger.reserveMinted, periodReturnRho(PI, 281));
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start: null, waiting: true }, 'a withdrawal or a claim starts nothing');
});

test('the deposit starts the epoch: locks carried over count in its ballot and accrue from period 1; the deposit itself votes in it and unlocks an epoch later', () => {
  const s = scene({ locks: 4, late: true, extra: { rateRule: (epoch) => [281, 500][epoch] ?? 0 } });
  mineTo(s, EPOCH + 50);
  // One lock is withdrawn during the wait: it stays in the count of epoch 1's ballot, which
  // opened in epoch 0's cutoff while it was live, and is in no later one.
  assert.equal(s.ledger.applyBlock([act(s, s.alice, 'withdraw', s.held[2]).tx]).ok, true);
  settleLedger(s.ledger);
  // A vote in the very block that starts the epoch is refused: the epoch is open from the next.
  const opener = lockTx(s, s.bob, s.bobCoins[0]);
  const hasty = act(s, s.alice, 'vote', s.held[0], { choice: 'up', input: s.coins[0] });
  assert.deepEqual(s.ledger.applyBlock([opener.built.tx, hasty.tx]), { ok: false, reason: 'reserve_waiting', index: 1 });
  const start = s.ledger.height;
  const mined = s.ledger.applyBlock([opener.built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  const bobs = opener.states(mined)[0];
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 1, start, waiting: false });
  // Epoch 1's ballot: Alice's four early locks, live when epoch 0's cutoff began, her late one
  // made in it, and Bob's deposit (4 + 1 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 6n, up: 0, hold: 0, down: 0 });
  assert.equal(s.ledger.liveLocks, 5n);
  settleLedger(s.ledger);
  // A carried-over lock votes.
  const up = act(s, s.alice, 'vote', s.held[0], { choice: 'up', input: s.coins[0] });
  assert.equal(s.ledger.applyBlock([up.tx]).ok, true);
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 6n, up: 1, hold: 0, down: 0 });
  // The lock that started the epoch was made in it: no withdrawal in this epoch (it votes, below).
  assert.equal(bobs.lock.unlock, 2n);
  assert.equal(s.ledger.applyBlock([act(s, s.bob, 'withdraw', bobs).tx]).reason, 'reserve_proof:lock_locked');
  // Period 1 of epoch 1 ends one period after the start, and pays epoch 1's rate.
  mineTo(s, start + PERIOD - 1);
  assert.equal(s.ledger.applyBlock([act(s, s.alice, 'claim', s.late).tx]).reason, 'claim_early');
  mineTo(s, start + PERIOD);
  const paid = act(s, s.alice, 'claim', s.late);
  assert.equal(paid.tx.num, 16n);
  assert.equal(paid.mint, periodReturnRho(PI, 500));
  assert.equal(s.ledger.applyBlock([paid.tx]).ok, true);
  // Bob's lock, made in the grace window, is held from period 1 as well.
  const bobPaid = act(s, s.bob, 'claim', bobs);
  assert.equal(bobPaid.tx.num, 16n);
  const bobR = s.ledger.applyBlock([bobPaid.tx]);
  assert.equal(bobR.ok, true, bobR.reason);
  settleLedger(s.ledger);
  // And votes in the epoch it was made in (C-1014), through the leaf its claim put back.
  const bobVote = act(s, s.bob, 'vote', { ...bobPaid.next, index: bobR.lockPositions[0][0] }, { choice: 'down', input: s.bobCoins[2] });
  assert.equal(s.ledger.applyBlock([bobVote.tx]).ok, true);
  // The vote window is counted from the start of the epoch; a vote in the cutoff counts for the
  // next epoch.
  mineTo(s, start + NET.voteBlocks - 1);
  assert.equal(s.ledger.applyBlock([act(s, s.alice, 'vote', s.held[1], { choice: 'down', input: s.coins[1] }).tx]).ok, true, 'the last block of the window');
  const cutoffVote = act(s, s.alice, 'vote', s.held[3], { choice: 'down', input: s.coins[2] });
  assert.equal(cutoffVote.tx.num, 3n);
  assert.equal(s.ledger.applyBlock([cutoffVote.tx]).ok, true, 'the first block of the cutoff');
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 6n, up: 1, hold: 0, down: 2 });
  // Epoch 1 ends one epoch length after its start; in the wait Bob's lock is unlocked.
  mineTo(s, start + EPOCH - 1);
  assert.equal(s.ledger.applyBlock([act(s, s.bob, 'withdraw', bobs).tx]).reason, 'lock_spent', 'the leaf the claim spent');
  mineTo(s, start + EPOCH);
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 2, start: null, waiting: true });
  assert.equal(s.ledger.ballotResult(1), 'down', 'one up, two down: the cutoff vote is not in it');
  const again = lockTx(s, s.bob, s.bobCoins[1]);
  const r2 = s.ledger.applyBlock([again.built.tx]);
  assert.equal(r2.ok, true, r2.reason);
  assert.deepEqual(r2.lockTerms, { unlock: 3n, next: 32n });
  assert.deepEqual(s.ledger.reserveEpoch(), { epoch: 2, start: start + EPOCH, waiting: false });
  // Epoch 2's ballot: the five live when epoch 1's cutoff began (Alice's three early and her late
  // one, Bob's first) and Bob's new deposit (5 + 1); the cutoff vote stands in it.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 6n, up: 0, hold: 0, down: 1 }, 'Bob\'s first lock counts in the epoch after its own too');
});

test('the block pot keeps its own clock from genesis: it steps every epoch length in blocks while the Reserve epoch waits', () => {
  const ledger = newLedger();
  const payout = new QPayout({ ledger });
  const miner = walletKeys();
  const block = () => {
    const r = payout.applyBlock([], { window: [honestMinedShare({ keys: miner, work: 10n }).entry], newWork: 0n, matured: [] });
    assert.equal(r.ok, true, r.reason);
    return r.total.pot;
  };
  let pot;
  while (ledger.height < EPOCH) pot = block();
  assert.equal(pot, potRho(0));
  assert.equal(block(), potRho(1), 'block 1 of the second epoch length');
  while (ledger.height < 2 * EPOCH) pot = block();
  assert.equal(pot, potRho(1));
  assert.equal(block(), potRho(2));
  assert.deepEqual(ledger.reserveEpoch(), { epoch: 1, start: null, waiting: true }, 'the Reserve has not left its wait');
  assert.equal(payout.hashBonusRho, 1n, 'and the hash bonus has moved for no ballot that was not held');
});
