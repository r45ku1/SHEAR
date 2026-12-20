// Private stake claims and the Reserve rate (docs/qr/QR-DESIGN.md section 25; whitepaper section
// 10). A claim spends the lock's leaf, mints the locked return of one ended period at the rate
// fixed for that period's epoch, and puts the lock back as a fresh leaf that names the next
// period. Driven through QLedger.applyBlock; honest transactions come from the shared builder
// kit, each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_LOCK_UNITS, RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { RESERVE_REGTEST, RESERVE_TESTNET, RESERVE_MAINNET, RESERVE_PERIODS, RESERVE_RATE_GENESIS_BPS, RESERVE_RATE_MAX_BPS, reserveRateRule, periodReturnRho } from './qr/reserve.js';
import { reserveTxDigest, encodeReserveCore, decodeReserveCore } from './qr/reserve_tx.js';
import { bundledEpochBps } from './reserve_oracle.js';
import {
  walletKeys, honestFunding, settleLedger, honestQTx, honestQLockTx, honestLockStates, honestQReserve, attackQTx, attackReserveWitness, attackReserveLeaf,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceReserveProof, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const [PI, S517] = RESERVE_LOCK_UNITS;
const NET = RESERVE_REGTEST;
const PERIOD = NET.epochBlocks / RESERVE_PERIODS;
const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = (extra = {}) => new QLedger({
  verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve,
  proofBytes: referenceProofBytes, book: BOOK, reserve: NET, ...extra,
});

// Alice holds `locks` locks of one unit, mined in epoch 0. The ledger then stands at the last
// block of the first period the locks are held for, so that period can be claimed.
function scene({ locks = 2, unit = 0, extra, periods = 1 } = {}) {
  const ledger = newLedger(extra);
  const alice = walletKeys();
  const coins = honestFunding({ ledger, keys: alice, values: [30n * SHE, 30n * SHE, 5n * SHE, 4n * SHE, 4n * SHE] });
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: coins.slice(0, 2), locks, unit, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const mined = ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  const held = honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d });
  const first = held[0].lock.next;
  const s = { ledger, alice, coins, held, first, spare: coins[2], openers: coins.slice(3) };
  mineTo(s, (Number(first) + periods) * PERIOD);
  return s;
}
function mineTo(s, height) {
  while (s.ledger.height < height) assert.equal(s.ledger.applyBlock([]).ok, true);
}
// An epoch after the first starts with the first lock deposit after the one before it ended:
// one more lock of pi SHE, to another address. Returns the height before the epoch's first block.
function openEpoch(s) {
  assert.equal(s.ledger.reserveEpoch().waiting, true);
  const opener = honestQLockTx({ ledger: s.ledger, inputs: [s.openers.shift()], locks: 1, owner: s.alice.address(9).addr, changeAddr: s.alice.address(6).addr, fee: 100n });
  const r = s.ledger.applyBlock([opener.tx]);
  assert.equal(r.ok, true, r.reason);
  return s.ledger.height - 1;
}
const act = (s, mode, held, opts = {}) => honestQReserve({ ledger: s.ledger, mode, lock: held, addr: s.alice.address(7).addr, fee: 100n, ...opts });
const claim = (s, held, opts) => act(s, 'claim', held, opts);
// Mine one claim and return the lock as it stands afterwards, usable once anchored.
function mineClaim(s, held, opts) {
  const c = claim(s, held, opts);
  const r = s.ledger.applyBlock([c.tx]);
  assert.equal(r.ok, true, r.reason);
  settleLedger(s.ledger);
  return { ...c, r, lock: { ...c.next, index: r.lockPositions[0][0] } };
}

test('the Reserve rate is the genesis figure of the attested bundle, and one full period returns a sixteenth of the epoch rate', () => {
  assert.equal(RESERVE_RATE_GENESIS_BPS, 281);
  assert.equal(RESERVE_RATE_GENESIS_BPS, bundledEpochBps(), 'the same figure the Reserve specs attest');
  assert.equal(RESERVE_RATE_MAX_BPS, 10_000);
  assert.equal(reserveRateRule(0, null, NET), 281);
  assert.equal(reserveRateRule(7, 281, NET), 281);
  // floor(unit * rate / (10,000 * 16)) rho.
  assert.equal(periodReturnRho(PI, 281), 551_742_209n);
  assert.equal(periodReturnRho(S517, 281), 907_981_250n);
  assert.equal(periodReturnRho(PI, 0), 0n);
  assert.equal(periodReturnRho(PI, 10_000), PI / 16n);
  for (const bad of [-1, 10_001, 2.5, '281', undefined, null]) assert.throws(() => periodReturnRho(PI, bad), /qr_reserve_rate/);
  assert.throws(() => periodReturnRho(5n * SHE, 281), /qr_lock_unit/, 'only a lock unit has a return');
});

for (const [unit, size, name] of [[0, PI, 'pi SHE'], [1, S517, '5.17 SHE']]) {
  test(`a lock of ${name} claims the return of a full period it was held for: a note of the fixed amount, and the lock stays live`, () => {
    const s = scene({ locks: 2, unit });
    const notes = s.ledger.tree.size;
    const leaves = s.ledger.lockTree.size;
    const c = claim(s, s.held[0]);
    assert.equal(c.tx.mode, 'claim');
    assert.equal(c.tx.unit, unit);
    assert.equal(c.tx.num, s.first, 'the first full period the lock was held for');
    assert.equal(c.mint, periodReturnRho(size, 281));
    assert.equal(c.note.value, c.mint - 100n, 'the return, less the fee');
    assert.ok(decodeReserveCore(encodeReserveCore(c.tx)).newLeaf.equals(c.tx.newLeaf));
    const r = s.ledger.applyBlock([c.tx]);
    assert.equal(r.ok, true, r.reason);
    assert.equal(s.ledger.reserveMinted, c.mint, 'the public sum of locked return minted');
    assert.equal(s.ledger.liveLocks, 2n);
    assert.equal(s.ledger.lockedRho(), 2n * size);
    assert.equal(s.ledger.tree.size, notes + 1);
    assert.equal(s.ledger.lockTree.size, leaves + 1, 'the lock is put back as a fresh leaf');
    assert.deepEqual(r.lockPositions[0], [leaves]);
    // The note is money like any other.
    settleLedger(s.ledger);
    const spend = honestQTx({
      ledger: s.ledger,
      inputs: [{ keys: s.alice, note: { ...c.note, d: s.alice.address(7).d }, index: r.positions[0][0] }],
      outputs: [{ addr: walletKeys().address(0).addr, value: c.mint - 300n }, { addr: s.alice.address(1).addr, value: 100n }],
      fee: 100n,
    });
    assert.equal(s.ledger.applyBlock([spend.tx]).ok, true);
  });
}

test('a lock claims its periods in order, one each, and its other locks claim the same amounts on their own', () => {
  const s = scene({ locks: 2, periods: 3 });
  let lock = s.held[0];
  for (let k = 0n; k < 3n; k++) {
    const done = mineClaim(s, lock);
    assert.ok(done.tx.num >= s.first + 2n && done.tx.num >= s.first + k, 'the last ended period, not the lock\'s own');
    assert.equal(done.mint, 551_742_209n);
    assert.equal(done.lock.lock.next, s.first + k + 1n);
    assert.ok(done.lock.lock.id.equals(s.held[0].lock.id), 'the same lock');
    assert.ok(!done.lock.lock.rho.equals(lock.lock.rho), 'under a fresh commitment');
    lock = done.lock;
  }
  assert.equal(s.ledger.reserveMinted, 3n * 551_742_209n);
  // The second lock was never touched: it claims the same three periods.
  let other = s.held[1];
  for (let k = 0n; k < 3n; k++) other = mineClaim(s, other).lock;
  assert.equal(s.ledger.reserveMinted, 6n * 551_742_209n);
  assert.equal(s.ledger.liveLocks, 2n);
});

test('a claim shows the last period that had ended when it was made, never the lock\'s own period', () => {
  // Review finding P2-5 (ruling C-841): a claim that showed its own period let a run of
  // catch-up claims count back to the block the lock was made in.
  const s = scene({ locks: 2, periods: 4 });
  const last = s.first + 3n;
  assert.equal(s.ledger.lastEndedPeriod(0), last);
  assert.equal(s.ledger.lastEndedPeriod(1), null, 'no period of an epoch that has not begun has ended');
  // Both locks claim their first period in one block: the two claims show the same number,
  // and it is not the period either of them takes.
  const pair = s.held.map((held) => claim(s, held));
  assert.deepEqual(pair.map((c) => c.tx.num), [last, last]);
  assert.notEqual(pair[0].tx.num, s.held[0].lock.next);
  const both = s.ledger.applyBlock(pair.map((c) => c.tx));
  assert.equal(both.ok, true, both.reason);
  settleLedger(s.ledger);
  // Lock 0 catches up. Each claim shows the last period ended when it is made, whichever
  // period it takes; each is paid one period's return and moves the leaf on by one.
  let lock = { ...pair[0].next, index: both.lockPositions[0][0] };
  let claims = 2n;
  while (lock.lock.next <= s.ledger.lastEndedPeriod(0)) {
    const c = claim(s, lock);
    assert.equal(c.tx.num, s.ledger.lastEndedPeriod(0));
    assert.equal(c.mint, 551_742_209n);
    assert.equal(c.next.lock.next, lock.lock.next + 1n);
    const r = s.ledger.applyBlock([c.tx]);
    assert.equal(r.ok, true, r.reason);
    claims += 1n;
    lock = { ...c.next, index: r.lockPositions[0][0] };
    settleLedger(s.ledger);
  }
  assert.ok(claims >= 5n);
  assert.equal(s.ledger.reserveMinted, claims * 551_742_209n);
  // Caught up: the lock's next period has not ended, and showing an ended one does not help.
  const ended = s.ledger.lastEndedPeriod(0);
  assert.equal(lock.lock.next, ended + 1n);
  assert.equal(s.ledger.applyBlock([claim(s, lock).tx]).reason, 'claim_early');
  assert.equal(s.ledger.applyBlock([claim(s, lock, { num: ended }).tx]).reason, 'reserve_proof:claim_period');
});

test('attack: the number a claim shows must be an ended period of the same epoch as the lock\'s own, not before it', () => {
  const s = scene({ locks: 1, periods: 2, extra: { rateRule: (epoch) => [281, 500][epoch] ?? 0 } });
  const lock = s.held[0];
  // An earlier ended period than the lock's own: the lock was not held for it.
  assert.equal(s.ledger.applyBlock([claim(s, lock, { num: s.first - 1n }).tx]).reason, 'reserve_proof:claim_period');
  // A period that has not ended.
  assert.equal(s.ledger.applyBlock([claim(s, lock, { num: s.first + 2n }).tx]).reason, 'claim_early');
  // An ended period of the next epoch: a period of epoch 0 is not paid at epoch 1's rate.
  mineTo(s, NET.epochBlocks);
  assert.equal(s.ledger.lastEndedPeriod(0), 15n);
  mineTo(s, openEpoch(s) + PERIOD);
  assert.equal(s.ledger.lastEndedPeriod(1), 16n);
  const cross = claim(s, lock, { num: 16n });
  assert.equal(cross.mint, periodReturnRho(PI, 500));
  assert.equal(s.ledger.applyBlock([cross.tx]).reason, 'reserve_proof:claim_period');
  // The honest claim of a period of a finished epoch shows that epoch's last period.
  const fair = claim(s, lock);
  assert.equal(fair.tx.num, 15n);
  assert.equal(fair.mint, periodReturnRho(PI, 281));
  assert.equal(s.ledger.applyBlock([fair.tx]).ok, true);
  assert.equal(s.ledger.reserveMinted, periodReturnRho(PI, 281));
});

test('a period cannot be claimed twice: not with the leaf already spent, not with the new leaf', () => {
  const s = scene({ locks: 1, periods: 2 });
  const first = claim(s, s.held[0]);
  const again = claim(s, s.held[0]);
  assert.deepEqual(s.ledger.applyBlock([first.tx, again.tx]), { ok: false, reason: 'lock_spent', index: 1 });
  const done = mineClaim(s, s.held[0]);
  assert.equal(s.ledger.applyBlock([again.tx]).reason, 'lock_spent');
  assert.equal(s.ledger.applyBlock([claim(s, s.held[0]).tx]).reason, 'lock_spent', 'a fresh proof for the spent leaf');
  // The new leaf names the next period; the period just claimed is behind it.
  const repeat = claim(s, done.lock, { num: s.first });
  assert.equal(s.ledger.applyBlock([repeat.tx]).reason, 'reserve_proof:claim_period');
  assert.equal(s.ledger.reserveMinted, 551_742_209n, 'minted once');
  // The next period is claimed once, as usual.
  assert.equal(s.ledger.applyBlock([claim(s, done.lock).tx]).ok, true);
});

test('only a full period that has ended is claimed: not the running one, not one before the lock was held, none skipped', () => {
  const s = scene({ locks: 1, periods: 1 });
  const lock = s.held[0];
  // The ledger stands at the last block of period `first`; the next period has only begun.
  assert.equal(s.ledger.applyBlock([claim(s, lock, { num: s.first + 1n }).tx]).reason, 'claim_early');
  // The period the lock was made in is not a full period held.
  assert.equal(s.ledger.applyBlock([claim(s, lock, { num: s.first - 1n }).tx]).reason, 'reserve_proof:claim_period');
  // One block before the period ends it cannot be claimed yet.
  const t = scene({ locks: 1, periods: 0 });
  mineTo(t, (Number(t.first) + 1) * PERIOD - 1);
  assert.equal(t.ledger.applyBlock([claim(t, t.held[0]).tx]).reason, 'claim_early');
  mineTo(t, (Number(t.first) + 1) * PERIOD);
  assert.equal(t.ledger.applyBlock([claim(t, t.held[0]).tx]).ok, true);
  // Two periods have ended: the claim shows the later one and still takes the lock's first
  // (nothing is skipped): the leaf put back names the second.
  const u = scene({ locks: 1, periods: 2 });
  const taken = claim(u, u.held[0]);
  assert.equal(taken.tx.num, u.first + 1n);
  assert.equal(taken.next.lock.next, u.first + 1n);
  assert.equal(u.ledger.applyBlock([taken.tx]).ok, true);
  assert.equal(u.ledger.reserveMinted, 551_742_209n, 'one period paid, not two');
});

test('the initial Reserve rate is a setting of each network: the placeholder 281 on all three, and a ledger starts from its own network\'s', () => {
  // Ruling C-836: 281 is a placeholder; the mainnet figure is decided nearer launch.
  for (const net of [RESERVE_REGTEST, RESERVE_TESTNET, RESERVE_MAINNET]) assert.equal(net.initialRateBps, 281);
  assert.equal(reserveRateRule(0, null, { ...NET, initialRateBps: 300 }), 300);
  assert.equal(reserveRateRule(3, 281, { ...NET, initialRateBps: 300 }), 281, 'after epoch 0 the rate is carried forward');
  // A network with another setting: epoch 0 has that rate, it carries forward, claims pay it.
  const s = scene({ locks: 1, extra: { reserve: { ...NET, initialRateBps: 300 } } });
  assert.equal(s.ledger.rateOf(0), 300);
  const c = claim(s, s.held[0]);
  assert.equal(c.mint, periodReturnRho(PI, 300));
  assert.equal(s.ledger.applyBlock([c.tx]).ok, true);
  assert.equal(s.ledger.reserveMinted, periodReturnRho(PI, 300));
  mineTo(s, NET.epochBlocks);
  assert.equal(s.ledger.rateOf(1), 300);
  // A network must name its rate, inside 0 to 10,000 basis points.
  const { initialRateBps, ...bare } = NET;
  assert.equal(initialRateBps, 281);
  for (const bad of [bare, { ...bare, initialRateBps: -1 }, { ...bare, initialRateBps: 10_001 }, { ...bare, initialRateBps: 2.5 }, { ...bare, initialRateBps: '281' }]) {
    assert.throws(() => newLedger({ reserve: bad }), /qr_reserve_net/);
  }
});

test('a withdrawn lock cannot claim, and a lock that claimed is withdrawn through its new leaf only', () => {
  const s = scene({ locks: 2, periods: 1 });
  mineTo(s, NET.epochBlocks);
  // Lock 0 is withdrawn with a period still unclaimed: that return is gone with it.
  const w = act(s, 'withdraw', s.held[0]);
  assert.equal(s.ledger.applyBlock([w.tx]).ok, true);
  assert.equal(s.ledger.applyBlock([claim(s, s.held[0]).tx]).reason, 'lock_spent');
  settleLedger(s.ledger);
  for (let i = 0; i < 100; i++) s.ledger.applyBlock([]);
  assert.equal(s.ledger.applyBlock([claim(s, s.held[0]).tx]).reason, 'lock_spent', 'with a fresh anchor too');
  assert.equal(s.ledger.reserveMinted, 0n);
  // Lock 1 claims, then is withdrawn: the leaf the claim spent cannot be withdrawn as well.
  const done = mineClaim(s, s.held[1]);
  assert.equal(s.ledger.applyBlock([act(s, 'withdraw', s.held[1]).tx]).reason, 'lock_spent');
  assert.equal(s.ledger.applyBlock([act(s, 'withdraw', done.lock).tx]).ok, true);
  assert.equal(s.ledger.liveLocks, 0n);
  // And once withdrawn, its new leaf claims nothing more.
  assert.equal(s.ledger.applyBlock([claim(s, done.lock).tx]).reason, 'lock_spent');
});

test('the rate is fixed by rule as each epoch begins and a claim is paid at the rate of its period\'s epoch', () => {
  const seen = [];
  const rule = (epoch, prev) => { seen.push([epoch, prev]); return [281, 500][epoch] ?? 0; };
  const s = scene({ locks: 3, extra: { rateRule: rule } });
  assert.deepEqual(seen, [[0, null]], 'epoch 0 is fixed when the ledger starts');
  assert.equal(s.ledger.rateOf(0), 281);
  assert.equal(s.ledger.rateOf(1), undefined, 'the next epoch has no rate yet: unknown is not 0');
  mineTo(s, NET.epochBlocks - 1);
  assert.equal(s.ledger.rateOf(1), undefined);
  mineTo(s, NET.epochBlocks);
  assert.deepEqual(seen, [[0, null], [1, 281]], 'fixed as the last block of the epoch before is applied, once');
  assert.equal(s.ledger.rateOf(1), 500);
  // Period 16 is the first period of epoch 1, which starts with the first deposit after epoch 0.
  // In epoch 1, a period of epoch 0 still pays epoch 0's rate.
  const start1 = openEpoch(s);
  mineTo(s, start1 + PERIOD);
  const old = claim(s, s.held[0]);
  assert.equal(old.tx.num, 15n, 'a claim in a finished epoch shows that epoch\'s last period');
  assert.equal(old.mint, periodReturnRho(PI, 281));
  assert.equal(s.ledger.applyBlock([old.tx]).ok, true);
  // Walk lock 1 up to period 16: every period of epoch 0 at 281, period 16 at 500.
  let lock = s.held[1];
  for (let p = s.first; p <= 16n; p++) {
    const done = mineClaim(s, lock);
    assert.equal(done.mint, periodReturnRho(PI, p < 16n ? 281 : 500), `period ${p}`);
    lock = done.lock;
  }
  assert.deepEqual(seen, [[0, null], [1, 281]], 'claims do not consult the rule');
  // The rate holds for the whole epoch and the rule is asked once more as epoch 1 ends.
  mineTo(s, start1 + NET.epochBlocks - 1);
  assert.deepEqual(seen, [[0, null], [1, 281]]);
  mineTo(s, start1 + NET.epochBlocks);
  assert.deepEqual(seen, [[0, null], [1, 281], [2, 500]]);
  mineTo(s, openEpoch(s) + PERIOD);
  assert.deepEqual(seen, [[0, null], [1, 281], [2, 500]], 'starting an epoch does not consult the rule again');
  assert.equal(s.ledger.rateOf(1), 500);
  assert.equal(s.ledger.rateOf(2), 0);
  // A rate of 0 mints nothing: the claim needs a note of the wallet to pay its fee.
  let third = s.held[2];
  while (third.lock.next < 32n) third = mineClaim(s, third).lock;
  assert.throws(() => claim(s, third), /qr_build_reserve_funds/);
  const free = claim(s, third, { input: s.spare });
  assert.equal(free.mint, 0n);
  assert.equal(free.note.value, 5n * SHE - 100n);
  assert.equal(s.ledger.applyBlock([free.tx]).ok, true);
});

test('attack: no claim is paid above the fixed rate, at another unit, or at a rate the rule did not give', () => {
  const s = scene({ locks: 1 });
  const fair = periodReturnRho(PI, 281);
  // The note out holds one rho more than the return less the fee.
  assert.equal(s.ledger.applyBlock([claim(s, s.held[0], { noteValue: fair - 99n }).tx]).reason, 'reserve_proof:balance');
  // The wallet works from a rate of its own: the chain mints by its rate, not by the wallet's.
  const own = claim(s, s.held[0], { mint: periodReturnRho(PI, 10_000) });
  assert.equal(s.ledger.applyBlock([own.tx]).reason, 'reserve_proof:balance');
  // A lock of pi SHE claims the return of a lock of 5.17 SHE.
  const big = claim(s, s.held[0], { unit: 1 });
  assert.equal(big.mint, periodReturnRho(S517, 281));
  assert.equal(s.ledger.applyBlock([big.tx]).reason, 'reserve_proof:lock_unit');
  // A rule that gives no rate, or one outside 0 to 10,000 basis points, is no rule.
  for (const bad of [-1, 10_001, 1.5, '281', undefined, null]) assert.throws(() => newLedger({ rateRule: () => bad }), /qr_reserve_rate/);
  assert.throws(() => newLedger({ rateRule: 281 }), /qr_reserve_rate/);
  // There is nothing to set: the rate of an epoch that is fixed cannot be changed from outside.
  assert.equal(s.ledger.rateOf(0), 281);
  assert.equal(typeof s.ledger.setRate, 'undefined');
  assert.ok(Object.isFrozen(s.ledger.rates) || !('rates' in s.ledger), 'the fixed rates are not a field anyone can write');
  assert.equal(s.ledger.applyBlock([claim(s, s.held[0]).tx]).ok, true, 'the honest claim still passes');
  assert.equal(s.ledger.reserveMinted, fair);
});

test('attacks on the public claim and on its statement are refused for the exact reason', () => {
  const s = scene({ locks: 2 });
  const mallory = walletKeys();
  const { tx, witness } = claim(s, s.held[0]);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceReserveProof(witness, reserveTxDigest(bad, BOOK)));
  const reprove = (w) => attackQTx(tx, 'proof', () => referenceReserveProof(w, reserveTxDigest(tx, BOOK)));
  assert.equal(refused(attackQTx(tx, 'newLeaf', flip)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'num', (n) => n - 1n)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'newLeaf', () => Buffer.alloc(48))), 'malformed:qr_reserve_leaf', 'a claim must put the lock back');
  assert.equal(refused(attackQTx(tx, 'tag', flip)), 'malformed:qr_reserve_ballot');
  assert.equal(refused(attackQTx(tx, 'choice', () => 1)), 'malformed:qr_reserve_ballot');
  assert.equal(refused(attackQTx(tx, 'unit', () => 255)), 'malformed:qr_lock_unit');
  assert.equal(refused(attackQTx(tx, 'mode', () => 'withdraw')), 'malformed:qr_reserve_leaf', 'a claim is not a withdrawal');
  assert.equal(refused(rebind(attackQTx(tx, 'newLeaf', flip))), 'reserve_proof:lock_leaf');

  // The leaf put back must be the same lock: same value, same owner, same id, same unlock epoch,
  // and the next period, no other. Each is tried with the leaf and the proof made again.
  const remade = (field, f) => rebind(attackReserveLeaf(tx, witness, field, f));
  assert.ok(attackReserveLeaf(tx, witness, 'next', (n) => n).newLeaf.equals(tx.newLeaf), 'control: unbroken, the kit makes the honest leaf');
  assert.equal(refused(remade('value', () => S517)), 'reserve_proof:lock_leaf', 'a lock of pi SHE put back as 5.17 SHE');
  assert.equal(refused(remade('addr', () => mallory.address(0).addr)), 'reserve_proof:lock_leaf');
  assert.equal(refused(remade('id', flip)), 'reserve_proof:lock_leaf', 'a new identity would be a second vote');
  assert.equal(refused(remade('unlock', () => 0n)), 'reserve_proof:lock_leaf');
  assert.equal(refused(remade('next', (n) => n - 1n)), 'reserve_proof:lock_leaf', 'the same period could be claimed again');
  assert.equal(refused(remade('next', (n) => n - 2n)), 'reserve_proof:lock_leaf');
  assert.equal(refused(remade('next', (n) => n + 1n)), 'reserve_proof:lock_leaf', 'a period skipped');

  // Secret side.
  const w = (side, field, f) => refused(reprove(attackReserveWitness(witness, side, field, f)));
  assert.equal(w('leaf', 'r', flip), 'reserve_proof:lock_leaf');
  assert.equal(w('lock', 'next', (n) => n + 1n), 'reserve_proof:lock_membership');
  assert.equal(w('lock', 'sk', () => mallory.sk), 'reserve_proof:lock_membership');
  assert.equal(w('out', 'value', (v) => v + 1n), 'reserve_proof:output_commit');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});
