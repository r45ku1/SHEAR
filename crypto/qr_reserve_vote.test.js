// Private Reserve votes (docs/qr/QR-DESIGN.md section 25; whitepaper section 10, "The ballot").
// A vote spends the lock's leaf, shows a ballot tag the proof forces to be the one tag of that
// lock in that ballot, and puts the lock back, held until that ballot has closed (C-1223 P2).
// The chain keeps the ballot: the locks
// live while it is open, each tag's ballots, the result. A vote counts in the epoch it is cast
// in, unless it is cast inside that epoch's cutoff: then it counts for the next epoch
// (whitepaper 3.3.5 section 10; C-1014, C-1017). It names the epoch its ballot's result takes
// effect in.
// Driven through QLedger.applyBlock and QPayout.applyBlock; honest transactions come from the
// shared builder kit, each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { QPayout } from './qr/payout.js';
import { RESERVE_LOCK_UNITS, RESERVE_LOCK_VOTES, RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { RESERVE_REGTEST, RESERVE_TESTNET, RESERVE_MAINNET, BALLOTS_PER_LOCK } from './qr/reserve.js';
import { UNIT_HIDDEN, QRESERVE_CHOICES, QRESERVE_MODES, ballotTag, reserveTxDigest, encodeReserveCore, decodeReserveCore } from './qr/reserve_tx.js';
import {
  walletKeys, honestFunding, settleLedger, honestQLockTx, honestLockStates, honestQReserve, honestMinedShare,
  attackQTx, attackReserveWitness, attackReserveLeaf,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceReserveProof, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const [PI, S517] = RESERVE_LOCK_UNITS;
const NET = RESERVE_REGTEST;
const EPOCH = NET.epochBlocks;
const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = (extra = {}) => new QLedger({
  verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve,
  proofBytes: referenceProofBytes, book: BOOK, reserve: NET, ...extra,
});

// Alice holds `locks` locks of one unit, mined in epoch 0, and `coins` notes of 1 SHE to pay
// levies with. Olga holds coins to open epochs with: an epoch after the first starts with the
// first lock deposit after the one before it ended, so she deposits one lock of pi SHE each
// time (toEpoch). The ledger then stands just after block 1 of epoch `epoch`, whose ballot counts
// the locks live from the cutoff of the epoch before on, and the lock that opened it. With
// `payout`, blocks from here on go through QPayout.
function scene({ locks = 3, unit = 0, coins = 3, epoch = 1, extra, payout } = {}) {
  const ledger = newLedger(extra);
  const alice = walletKeys();
  const funded = honestFunding({ ledger, keys: alice, values: [30n * SHE, 30n * SHE, ...Array.from({ length: coins }, () => SHE)] });
  const olga = walletKeys();
  const openers = honestFunding({ ledger, keys: olga, values: [4n * SHE, 4n * SHE, 4n * SHE, 4n * SHE] });
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: funded.slice(0, 2), locks, unit, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const mined = ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  const of = (slots) => honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d, slots });
  const s = { ledger, alice, olga, openers, held: of(undefined), unused: of([15])[0], coins: funded.slice(2) };
  toEpoch(s, epoch);
  if (payout) s.payout = new QPayout({ ledger, hashBonusRho: payout.hashBonusRho });
  return s;
}
// One block, through the payout when the scene has one.
function apply(s, txs = [], newWork = 1_000n) {
  if (!s.payout) return s.ledger.applyBlock(txs);
  return s.payout.applyBlock(txs, { window: [honestMinedShare({ keys: s.alice, work: 10n }).entry], newWork, matured: [] });
}
function mineTo(s, height) {
  while (s.ledger.height < height) assert.equal(apply(s).ok, true);
}
// Mine the running epoch out and have Olga make the deposit that starts the next, up to epoch
// `epoch`. s.start: the height before that epoch's first block.
function toEpoch(s, epoch) {
  for (let at = s.ledger.reserveEpoch(); at.epoch < epoch || at.waiting; at = s.ledger.reserveEpoch()) {
    if (!at.waiting) {
      mineTo(s, at.start + EPOCH);
      continue;
    }
    s.start = s.ledger.height;
    const opener = honestQLockTx({ ledger: s.ledger, inputs: [s.openers.shift()], locks: 1, owner: s.olga.address(5).addr, changeAddr: s.olga.address(6).addr, fee: 100n });
    const r = apply(s, [opener.tx]);
    assert.equal(r.ok, true, r.reason);
  }
}
// The anchors catch up with the trees, one block at a time, so a payout sees every block.
function settle(s) {
  if (!s.payout) return settleLedger(s.ledger);
  const behind = () => {
    const a = s.ledger.newestAnchor();
    return a.size < s.ledger.tree.size || a.lockSize < s.ledger.lockTree.size;
  };
  while (behind()) assert.equal(apply(s).ok, true);
}
const vote = (s, lock, choice, coin, opts = {}) => honestQReserve({ ledger: s.ledger, mode: 'vote', lock, choice, input: coin, addr: s.alice.address(8).addr, fee: 100n, ...opts });
// Mine one ballot alone; returns its tag, the lock as it stands afterwards and the note that
// came back, both usable once anchored.
function cast(s, lock, choice, coin) {
  const b = vote(s, lock, choice, coin);
  const r = apply(s, [b.tx]);
  assert.equal(r.ok, true, r.reason);
  settle(s);
  return {
    ...b, r,
    lock: { ...b.next, index: r.lockPositions[0][0] },
    coin: { keys: s.alice, note: { ...b.note, d: s.alice.address(8).d }, index: r.positions[0][0] },
  };
}

for (const [unit, name] of [[0, 'pi SHE'], [1, '5.17 SHE']]) {
  test(`a lock of ${name} live in the epoch casts a ballot: one tag, one vote, the unit not shown`, () => {
    const s = scene({ locks: 3, unit });
    // The votes that can be cast: those of Alice's three locks, live from epoch 0's cutoff on
    // (one each of pi SHE, two each of 5.17 SHE), and the one of the pi SHE lock that opened
    // epoch 1.
    const live = unit === 1 ? 7n : 4n;
    assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live, up: 0, hold: 0, down: 0 });
    const leaves = s.ledger.lockTree.size;
    const b = vote(s, s.held[0], 'up', s.coins[0]);
    assert.equal(b.tx.mode, 'vote');
    assert.equal(b.tx.unit, UNIT_HIDDEN, 'a vote does not show the size of its lock');
    assert.equal(QRESERVE_CHOICES[b.tx.choice], 'up');
    assert.equal(b.tx.num, 2n, 'cast in epoch 1\'s window: the epoch its result takes effect in');
    assert.equal(b.mint, 0n, 'a vote mints nothing');
    assert.equal(b.note.value, SHE - 100n, 'the note that came in, less the levy');
    assert.ok(b.tx.tag.equals(ballotTag(s.alice.sk, s.held[0].lock.id, 2n)), 'the tag is fixed by the spend secret, the lock id and the number');
    assert.ok(decodeReserveCore(encodeReserveCore(b.tx)).tag.equals(b.tx.tag));
    const r = s.ledger.applyBlock([b.tx]);
    assert.equal(r.ok, true, r.reason);
    assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live, up: 1, hold: 0, down: 0 });
    assert.equal(s.ledger.liveLocks, 4n, 'Alice\'s three and the lock that opened the epoch');
    assert.equal(s.ledger.liveVotes, live);
    assert.equal(s.ledger.lockedRho(), 3n * RESERVE_LOCK_UNITS[unit] + PI);
    assert.equal(s.ledger.reserveMinted, 0n);
    assert.deepEqual(r.lockPositions[0], [leaves], 'the lock is put back as a fresh leaf');
    // The other two locks vote in one block.
    const two = [vote(s, s.held[1], 'down', s.coins[1]), vote(s, s.held[2], 'hold', s.coins[2])];
    assert.equal(s.ledger.applyBlock(two.map((v) => v.tx)).ok, true);
    assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live, up: 1, hold: 1, down: 1 });
  });
}

// Order C-1123 item 9, Owner ruling C-1125 (option B): pi SHE is one vote and 5.17 SHE is two,
// and a vote still shows nothing of its lock's size. A lock of 5.17 SHE has a second tag on
// each ballot, as hidden as the first, and each tag counts one vote.
test('a lock of 5.17 SHE has two tags on a ballot, each one vote; the two ballots look like any other and are not linked', () => {
  assert.deepEqual(RESERVE_LOCK_VOTES, [1n, 2n]);
  const s = scene({ locks: 2, unit: 1, coins: 4 });
  // Two votes for each of Alice's two locks and one for the pi SHE lock that opened the epoch.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 5n, up: 0, hold: 0, down: 0 });
  const id = s.held[0].lock.id;
  const first = cast(s, s.held[0], 'up', s.coins[0]);
  assert.ok(first.tx.tag.equals(ballotTag(s.alice.sk, id, 2n)));
  // The second tag, cast through the leaf the first ballot put back.
  const b = vote(s, first.lock, 'up', s.coins[1], { second: true });
  assert.ok(b.tx.tag.equals(ballotTag(s.alice.sk, id, 2n, true)), 'the second tag: the same secret, id and number under its own domain');
  assert.ok(!b.tx.tag.equals(first.tx.tag), 'the two tags of one lock are not the same');
  // It shows what any vote shows and no more: no unit, the same bytes in the same places.
  assert.equal(b.tx.unit, UNIT_HIDDEN);
  assert.equal(encodeReserveCore(b.tx).length, encodeReserveCore(first.tx).length);
  assert.deepEqual(Object.keys(b.tx).sort(), Object.keys(first.tx).sort());
  const r = apply(s, [b.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 5n, up: 2, hold: 0, down: 0 }, 'two votes of one lock');
  settle(s);
  // Each tag keeps its own last choice: the lock can split its two votes.
  const again = cast(s, { ...b.next, index: r.lockPositions[0][0] }, 'down', s.coins[2]);
  assert.ok(again.tx.tag.equals(first.tx.tag));
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 5n, up: 1, hold: 0, down: 1 });
  // In the next ballot both tags are new, and neither can be linked to this ballot's.
  assert.ok(!ballotTag(s.alice.sk, id, 3n, true).equals(ballotTag(s.alice.sk, id, 2n, true)));
  assert.ok(!ballotTag(s.alice.sk, id, 3n, true).equals(ballotTag(s.alice.sk, id, 3n)));
});

test('a ballot never holds more tags than votes: three locks of 5.17 SHE and one of pi SHE are seven', () => {
  const s = scene({ locks: 3, unit: 1, coins: 3 });
  assert.equal(s.ledger.liveVotes, 7n);
  assert.equal(s.ledger.liveLocks, 4n);
  // A lock made while the ballot is open adds its votes to it: two for a lock of 5.17 SHE.
  const [coin] = honestFunding({ ledger: s.ledger, keys: s.olga, values: [6n * SHE] });
  const more = honestQLockTx({ ledger: s.ledger, inputs: [coin], locks: 1, unit: 1, owner: s.olga.address(5).addr, changeAddr: s.olga.address(6).addr, fee: 100n });
  assert.equal(apply(s, [more.tx]).ok, true);
  assert.equal(s.ledger.ballotCount().live, 9n);
  assert.equal(s.ledger.liveVotes, 9n);
});

test('a lock never counts twice: every ballot of one lock in one epoch has the same tag, and the last one cast counts', () => {
  const s = scene({ locks: 3 });
  const first = cast(s, s.held[0], 'up', s.coins[0]);
  // The leaf the first ballot spent cannot vote again.
  assert.equal(s.ledger.applyBlock([vote(s, s.held[0], 'down', s.coins[1]).tx]).reason, 'lock_spent');
  // Through its new leaf the lock votes again: a new nullifier, the same tag.
  const second = cast(s, first.lock, 'down', first.coin);
  assert.ok(second.tx.tag.equals(first.tx.tag), 'one lock, one tag in an epoch');
  assert.ok(!second.tx.lockNf.equals(first.tx.lockNf), 'the two ballots show different nullifiers');
  // Alice's three and the lock that opened epoch 1 (3 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 0, hold: 0, down: 1 }, 'one vote, the last choice');
  // Another lock of the same wallet has another tag.
  const other = cast(s, s.held[1], 'down', s.coins[1]);
  assert.ok(!other.tx.tag.equals(first.tx.tag));
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 0, hold: 0, down: 2 });
  // In the next epoch the same lock has a tag that cannot be linked to this one.
  toEpoch(s, 2);
  // A new ballot: the four live when epoch 1's cutoff began, and the lock that opened epoch 2
  // (4 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 5n, up: 0, hold: 0, down: 0 }, 'a new ballot: the lock that opened epoch 1 is in it');
  assert.equal(s.ledger.ballotResult(1), 'down');
  const later = cast(s, second.lock, 'up', second.coin);
  assert.ok(!later.tx.tag.equals(first.tx.tag));
  assert.ok(later.tx.tag.equals(ballotTag(s.alice.sk, s.held[0].lock.id, 3n)), 'cast in epoch 2\'s window: number 3');
});

test('attack: a lock cannot vote under a second tag; the proof forces the tag of its own secret, id and number', () => {
  const s = scene({ locks: 2 });
  const mallory = walletKeys();
  const { tx, witness } = vote(s, s.held[0], 'up', s.coins[0]);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceReserveProof(witness, reserveTxDigest(bad, BOOK)));
  const reprove = (w) => attackQTx(tx, 'proof', () => referenceReserveProof(w, reserveTxDigest(tx, BOOK)));
  // Any other tag, with the proof made again for it.
  assert.equal(refused(attackQTx(tx, 'tag', flip)), 'reserve_proof:binding');
  assert.equal(refused(rebind(attackQTx(tx, 'tag', flip))), 'reserve_proof:ballot_tag');
  // The tag the lock has in another ballot, or the tag of another lock of the same wallet.
  assert.ok(ballotTag(s.alice.sk, s.held[0].lock.id, tx.num).equals(tx.tag), 'control: the honest tag');
  assert.equal(refused(rebind(attackQTx(tx, 'tag', () => ballotTag(s.alice.sk, s.held[0].lock.id, tx.num + 1n)))), 'reserve_proof:ballot_tag');
  assert.equal(refused(rebind(attackQTx(tx, 'tag', () => ballotTag(s.alice.sk, s.held[1].lock.id, tx.num)))), 'reserve_proof:ballot_tag');
  assert.equal(refused(rebind(attackQTx(tx, 'tag', () => ballotTag(mallory.sk, s.held[0].lock.id, tx.num)))), 'reserve_proof:ballot_tag');
  // The second tag is a lock of 5.17 SHE's alone: this lock is of pi SHE and has none.
  assert.equal(s.held[0].lock.value, PI);
  assert.ok(!ballotTag(s.alice.sk, s.held[0].lock.id, tx.num, true).equals(tx.tag), 'control: the second tag is another tag');
  assert.equal(refused(rebind(attackQTx(tx, 'tag', () => ballotTag(s.alice.sk, s.held[0].lock.id, tx.num, true)))), 'reserve_proof:ballot_tag');
  // A vote names the epoch its ballot's result takes effect in, one number only: in the window,
  // the one after its block's epoch (+ 1 is the cutoff's number, - 1 the epoch it is cast in).
  assert.equal(refused(attackQTx(tx, 'num', (n) => n + 1n)), 'reserve_epoch');
  assert.equal(refused(attackQTx(tx, 'num', (n) => n - 1n)), 'reserve_epoch');
  // The id is part of the leaf: a lock cannot vote as a lock with another id, or another key.
  const w = (side, field, f) => refused(reprove(attackReserveWitness(witness, side, field, f)));
  assert.equal(w('lock', 'id', flip), 'reserve_proof:lock_membership');
  assert.equal(w('lock', 'sk', () => mallory.sk), 'reserve_proof:lock_membership');
  // The leaf put back keeps the id, so the next ballot has the same tag: nothing else passes.
  const remade = (field, f) => refused(rebind(attackReserveLeaf(tx, witness, field, f)));
  assert.ok(attackReserveLeaf(tx, witness, 'next', (n) => n).newLeaf.equals(tx.newLeaf), 'control: unbroken, the kit makes the honest leaf');
  assert.equal(remade('id', flip), 'reserve_proof:lock_leaf', 'a new id would be a second vote');
  assert.equal(remade('value', () => S517), 'reserve_proof:lock_leaf');
  assert.equal(remade('addr', () => mallory.address(0).addr), 'reserve_proof:lock_leaf');
  assert.equal(remade('unlock', () => 0n), 'reserve_proof:lock_leaf');
  assert.equal(remade('next', (n) => n - 1n), 'reserve_proof:lock_leaf', 'a vote does not hand a claimed period back');
  assert.equal(remade('next', (n) => n + 1n), 'reserve_proof:lock_leaf');
  assert.equal(w('leaf', 'r', flip), 'reserve_proof:lock_leaf');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest ballot still passes');
  // Alice's two and the lock that opened epoch 1 (2 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 0, down: 0 });
});

test('each lock casts at most eight ballots in a ballot and the last one counts', () => {
  assert.equal(BALLOTS_PER_LOCK, 8);
  const s = scene({ locks: 2 });
  let at = { lock: s.held[0], coin: s.coins[0] };
  for (let k = 0; k < 7; k++) at = cast(s, at.lock, 'down', at.coin);
  at = cast(s, at.lock, 'up', at.coin);
  // Alice's two and the lock that opened epoch 1 (2 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 0, down: 0 }, 'the eighth counts');
  assert.equal(s.ledger.applyBlock([vote(s, at.lock, 'down', at.coin).tx]).reason, 'ballot_limit');
  assert.equal(cast(s, s.held[1], 'hold', s.coins[1]).r.ok, true, 'another lock is not held back by it');
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 1, down: 0 });
  // The limit is per ballot.
  toEpoch(s, 2);
  assert.equal(s.ledger.applyBlock([vote(s, at.lock, 'down', at.coin).tx]).ok, true);
});

test('a vote in the first 420 blocks of a regtest epoch counts for its ballot; one in its cutoff is taken and counts for the next epoch', () => {
  const s = scene({ locks: 3 });
  mineTo(s, s.start + NET.voteBlocks - 1);
  const last = vote(s, s.held[0], 'up', s.coins[0]);
  const early = vote(s, s.held[1], 'down', s.coins[1]);
  assert.equal(last.tx.num, 2n);
  assert.equal(s.ledger.applyBlock([last.tx]).ok, true, 'block 420 of the epoch is the last of the window');
  assert.equal(s.ledger.nextBallotCount(), null, 'no next ballot before the cutoff');
  // Block 421 is the first of the cutoff: a vote there counts for epoch 2's ballot and names 3.
  assert.equal(s.ledger.applyBlock([early.tx]).reason, 'reserve_epoch', 'the window\'s number, cast in the cutoff');
  const late = vote(s, s.held[1], 'down', s.coins[1]);
  assert.equal(late.tx.num, 3n, 'cast in epoch 1\'s cutoff: counts for epoch 2, takes effect in 3');
  assert.equal(s.ledger.applyBlock([late.tx]).ok, true);
  // Alice's three and the lock that opened epoch 1 (3 + 1): the cutoff vote is not in it.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 1, hold: 0, down: 0 });
  // Epoch 2's ballot: the four live when the cutoff began (4).
  assert.deepEqual(s.ledger.nextBallotCount(), { epoch: 2, live: 4n, up: 0, hold: 0, down: 1 });
  mineTo(s, s.start + EPOCH - 1);
  assert.equal(s.ledger.ballotResult(1), undefined, 'no result while the epoch runs');
  // Block 480, the last of the epoch: its vote counts for epoch 2 too; the block ends epoch 1.
  assert.equal(s.ledger.applyBlock([vote(s, s.held[2], 'up', s.coins[2]).tx]).ok, true, 'to the last block of the epoch');
  assert.equal(s.ledger.reserveEpoch().waiting, true);
  toEpoch(s, 2);
  assert.equal(s.ledger.ballotResult(1), 'up', 'epoch 1 counted only its window: one up');
  assert.equal(s.ledger.nextBallotCount(), null);
  // The cutoff's two votes stand in epoch 2's ballot: the four, and the lock that opened
  // epoch 2 (4 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 5n, up: 1, hold: 0, down: 1 });
  toEpoch(s, 3);
  assert.equal(s.ledger.ballotResult(2), 'hold', 'one up, one down: a tie holds');
});

// Alice makes `locks` locks in one block, from a note of 10 SHE: the states to act with.
function lockNow(s, locks, input) {
  const owner = s.alice.address(9);
  const built = honestQLockTx({ ledger: s.ledger, inputs: [input], locks, owner: owner.addr, changeAddr: s.alice.address(6).addr, fee: 100n });
  const mined = s.ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  return honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: s.alice, d: owner.d });
}

test('a lock made in an epoch votes in that epoch inside the window (C-1014), and the locks that may vote count it', () => {
  const s = scene({ locks: 2, coins: 4 });
  const [big] = honestFunding({ ledger: s.ledger, keys: s.alice, values: [10n * SHE] });
  // Two more locks are made inside epoch 1, inside its vote window.
  const late = lockNow(s, 2, big);
  settleLedger(s.ledger);
  assert.ok(s.ledger.height - s.start < NET.voteBlocks, 'still inside the vote window');
  // Its terms are as they were: it may be withdrawn from the next epoch on. Only its vote is earlier.
  assert.equal(late[0].lock.unlock, 2n);
  const r = s.ledger.applyBlock([vote(s, late[0], 'up', s.coins[0]).tx]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(cast(s, s.held[0], 'down', s.coins[1]).r.ok, true, 'a lock live at the start votes as before');
  // The locks live in epoch 1: Alice's two live at its start, the lock that opened it, and the
  // two made in it (2 + 1 + 2).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 5n, up: 1, hold: 0, down: 1 });
  toEpoch(s, 2);
  assert.equal(s.ledger.ballotResult(1), 'hold', 'one up, one down: a tie holds');
  // Epoch 2: the five live as it starts, and the lock that opened it (5 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 6n, up: 0, hold: 0, down: 0 });
  assert.equal(s.ledger.applyBlock([vote(s, late[1], 'up', s.coins[2]).tx]).ok, true);
});

test('a lock made in an epoch\'s cutoff votes in that cutoff, and its vote counts for the next epoch (C-1017)', () => {
  const s = scene({ locks: 1, coins: 2 });
  const [big] = honestFunding({ ledger: s.ledger, keys: s.alice, values: [10n * SHE] });
  mineTo(s, s.start + NET.voteBlocks);
  // Block 421, the first of the cutoff.
  const [cut] = lockNow(s, 1, big);
  assert.equal(cut.lock.unlock, 2n, 'its terms are as they were: withdrawn from epoch 2 on');
  settleLedger(s.ledger);
  assert.ok(s.ledger.height - s.start < EPOCH, 'still in epoch 1');
  const v = vote(s, cut, 'up', s.coins[0]);
  assert.equal(v.tx.num, 3n);
  const r = s.ledger.applyBlock([v.tx]);
  assert.equal(r.ok, true, r.reason);
  // Every lock live in epoch 1: Alice's one, the lock that opened it, the one made in the
  // cutoff (1 + 1 + 1). No vote in it.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 3n, up: 0, hold: 0, down: 0 });
  // Epoch 2's ballot: the two live when the cutoff began, and the one made in it (2 + 1).
  assert.deepEqual(s.ledger.nextBallotCount(), { epoch: 2, live: 3n, up: 1, hold: 0, down: 0 });
  toEpoch(s, 2);
  assert.equal(s.ledger.ballotResult(1), 'hold', 'no votes: it holds');
  // And the lock that opened epoch 2 (3 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 4n, up: 1, hold: 0, down: 0 });
  toEpoch(s, 3);
  assert.equal(s.ledger.ballotResult(2), 'up');
});

test('a tag\'s ballots in an epoch\'s cutoff and in the next epoch are one ballot\'s: eight together', () => {
  const s = scene({ locks: 2 });
  mineTo(s, s.start + NET.voteBlocks);
  let at = { lock: s.held[0], coin: s.coins[0] };
  for (let k = 0; k < 3; k++) {
    const b = vote(s, at.lock, 'down', at.coin);
    const r = s.ledger.applyBlock([b.tx]);
    assert.equal(r.ok, true, r.reason);
    assert.ok(s.ledger.height - s.start < EPOCH, 'cast in epoch 1\'s cutoff');
    settleLedger(s.ledger);
    at = { lock: { ...b.next, index: r.lockPositions[0][0] }, coin: { keys: s.alice, note: { ...b.note, d: s.alice.address(8).d }, index: r.positions[0][0] } };
  }
  toEpoch(s, 2);
  for (let k = 0; k < 4; k++) at = cast(s, at.lock, 'down', at.coin);
  at = cast(s, at.lock, 'up', at.coin);
  // The two live when epoch 1's cutoff began are Alice's two and the lock that opened epoch 1;
  // and the lock that opened epoch 2 (3 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 4n, up: 1, hold: 0, down: 0 }, 'the eighth, three in the cutoff and five since, counts');
  assert.equal(s.ledger.applyBlock([vote(s, at.lock, 'down', at.coin).tx]).reason, 'ballot_limit');
  assert.equal(cast(s, s.held[1], 'hold', s.coins[1]).r.ok, true, 'another lock is not held back by it');
});

test('a vote names the epoch its result takes effect in: the old form, naming the epoch it is cast in, is refused, and so is the cutoff\'s number in the window', () => {
  const s = scene({ locks: 1 });
  const { tx } = vote(s, s.held[0], 'up', s.coins[0]);
  assert.equal(tx.num, 2n, 'cast in epoch 1\'s window, its result takes effect in epoch 2');
  assert.equal(s.ledger.applyBlock([attackQTx(tx, 'num', () => 1n)]).reason, 'reserve_epoch');
  assert.equal(s.ledger.applyBlock([attackQTx(tx, 'num', () => 3n)]).reason, 'reserve_epoch');
  assert.equal(s.ledger.applyBlock([tx]).ok, true);
});

test('a withdrawn lock cannot vote; a lock that voted keeps its ballot, stays until the ballot has closed, and once withdrawn casts no other', () => {
  const s = scene({ locks: 3, coins: 4 });
  const act = (mode, lock, opts = {}) => honestQReserve({ ledger: s.ledger, mode, lock, addr: s.alice.address(7).addr, fee: 100n, ...opts });
  // Lock 0 is withdrawn, then tries to vote with the leaf it had.
  assert.equal(s.ledger.applyBlock([act('withdraw', s.held[0]).tx]).ok, true);
  assert.equal(s.ledger.applyBlock([vote(s, s.held[0], 'up', s.coins[0]).tx]).reason, 'lock_spent');
  settleLedger(s.ledger);
  for (let i = 0; i < 40; i++) s.ledger.applyBlock([]);
  assert.equal(s.ledger.applyBlock([vote(s, s.held[0], 'up', s.coins[0]).tx]).reason, 'lock_spent', 'with a fresh anchor too');
  // Alice's three and the lock that opened epoch 1 (3 + 1): the withdrawn lock was live in it.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 0, hold: 0, down: 0 }, 'no ballot of it was counted');
  // Lock 1 votes: the ballot stands, and the lock cannot leave while that ballot is open, not
  // through the leaf the ballot spent and not through its new leaf (C-1223 P2).
  const voted = cast(s, s.held[1], 'down', s.coins[1]);
  assert.equal(s.ledger.applyBlock([act('withdraw', s.held[1]).tx]).reason, 'lock_spent', 'not through the leaf the ballot spent');
  assert.equal(s.ledger.applyBlock([act('withdraw', voted.lock).tx]).reason, 'reserve_proof:lock_locked');
  assert.equal(s.ledger.applyBlock([vote(s, s.held[1], 'up', voted.coin).tx]).reason, 'lock_spent');
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 0, hold: 0, down: 1 });
  assert.equal(s.ledger.liveLocks, 3n, 'Alice\'s two left and the one that opened the epoch');
  // The next ballot counts the locks left when epoch 1's cutoff began (Alice's two and the lock
  // that opened epoch 1) and the lock that opened epoch 2 (3 + 1). The ballot of epoch 1 has
  // closed: the lock that voted in it leaves, and no leaf is left to vote with.
  toEpoch(s, 2);
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 4n, up: 0, hold: 0, down: 0 });
  assert.equal(s.ledger.applyBlock([act('withdraw', voted.lock).tx]).ok, true);
  assert.equal(s.ledger.applyBlock([vote(s, voted.lock, 'up', voted.coin).tx]).reason, 'lock_spent');
  assert.equal(s.ledger.applyBlock([vote(s, s.held[2], 'up', s.coins[2]).tx]).ok, true);
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 4n, up: 1, hold: 0, down: 0 });
});

test('a vote leaves the lock its periods: it still claims them in order, and is withdrawn once its ballot has closed', () => {
  const s = scene({ locks: 1, coins: 2 });
  const act = (mode, lock, opts = {}) => honestQReserve({ ledger: s.ledger, mode, lock, addr: s.alice.address(7).addr, fee: 100n, ...opts });
  const voted = cast(s, s.held[0], 'up', s.coins[0]);
  assert.equal(voted.lock.lock.next, s.held[0].lock.next, 'the next period to claim is unchanged');
  const c = act('claim', voted.lock);
  assert.equal(c.tx.num, 15n, 'the claim names the last period of the finished epoch');
  assert.equal(c.next.lock.next, s.held[0].lock.next + 1n, 'and takes the period the leaf names');
  const r = s.ledger.applyBlock([c.tx]);
  assert.equal(r.ok, true, r.reason);
  settleLedger(s.ledger);
  const claimed = { ...c.next, index: r.lockPositions[0][0] };
  const again = cast(s, claimed, 'hold', voted.coin);
  assert.ok(again.tx.tag.equals(voted.tx.tag), 'still the same lock to the ballot');
  // Alice's one and the lock that opened epoch 1 (1 + 1).
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 2n, up: 0, hold: 1, down: 0 });
  assert.equal(s.ledger.applyBlock([act('withdraw', again.lock).tx]).reason, 'reserve_proof:lock_locked', 'its ballot is still open');
  toEpoch(s, 2);
  assert.equal(s.ledger.applyBlock([act('withdraw', again.lock).tx]).ok, true);
});

test('attacks on the public vote and on its statement are refused for the exact reason', () => {
  const s = scene({ locks: 2 });
  const { tx, witness } = vote(s, s.held[0], 'up', s.coins[0]);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceReserveProof(witness, reserveTxDigest(bad, BOOK)));
  // A ballot changed on its way to a block is not the ballot the lock cast.
  assert.equal(refused(attackQTx(tx, 'choice', () => 3)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'newLeaf', flip)), 'reserve_proof:binding');
  assert.equal(refused(attackQTx(tx, 'choice', () => 0)), 'malformed:qr_reserve_ballot', 'a vote has a choice');
  assert.equal(refused(attackQTx(tx, 'choice', () => 4)), 'malformed:qr_reserve_ballot', 'up, hold or down, nothing else');
  assert.equal(refused(attackQTx(tx, 'tag', () => Buffer.alloc(48))), 'malformed:qr_reserve_ballot');
  assert.equal(refused(attackQTx(tx, 'newLeaf', () => Buffer.alloc(48))), 'malformed:qr_reserve_leaf', 'a vote must put the lock back');
  assert.equal(refused(attackQTx(tx, 'unit', () => 0)), 'malformed:qr_lock_unit', 'a vote never shows a unit');
  assert.equal(refused(attackQTx(tx, 'fee', () => 0n)), 'levy_floor', 'a vote pays the levy like every action');
  assert.equal(refused(rebind(attackQTx(tx, 'fee', (f) => f - 1n))), 'reserve_proof:balance');
  assert.equal(refused(rebind(attackQTx(tx, 'newLeaf', flip))), 'reserve_proof:lock_leaf');
  // A vote mints nothing: the note out cannot hold more than came in, less the levy.
  assert.equal(refused(vote(s, s.held[0], 'up', s.coins[0], { noteValue: SHE - 99n }).tx), 'reserve_proof:balance');
  // No note to pay the levy with: the kit cannot build it.
  assert.throws(() => vote(s, s.held[0], 'up', undefined), /qr_build_reserve_funds/);
  // An unused slot of the lock transaction holds 0 and has no vote.
  assert.equal(refused(vote(s, s.unused, 'up', s.coins[0]).tx), 'reserve_proof:lock_size');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest ballot still passes');
});

test('attack: the chain never counts more tags than the locks live in the epoch, even were a proof forged', () => {
  // A ledger whose Reserve verifier accepts anything stands in for a broken proof system: with a
  // sound one every tag is a lock of its own, so only a forged proof brings more tags than locks.
  // The chain's own count must still hold.
  const s = scene({ locks: 2, extra: { verifyReserve: () => ({ ok: true }) } });
  const [big] = honestFunding({ ledger: s.ledger, keys: s.alice, values: [10n * SHE] });
  const made = lockNow(s, 1, big);
  settleLedger(s.ledger);
  const a = cast(s, s.held[0], 'up', s.coins[0]);
  const b = cast(s, s.held[1], 'up', s.coins[1]);
  const c = cast(s, made[0], 'up', s.coins[2]);
  // The locks live in epoch 1: Alice's two live at its start, the lock that opened it, and the
  // one made in it (2 + 1 + 1). Three tags are cast; a fourth (forged) fills the count.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 3, hold: 0, down: 0 });
  const flipAt = (k) => (t) => { const x = Buffer.from(t); x[k] ^= 1; return x; };
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, a.lock, 'up', a.coin).tx, 'tag', flipAt(0))]).ok, true, 'a fourth tag: four locks');
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, b.lock, 'up', b.coin).tx, 'tag', flipAt(1))]).reason, 'ballot_over_locks', 'a fifth: more tags than locks');
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 4, hold: 0, down: 0 });
  // One tag appears once in a block.
  const again = vote(s, c.lock, 'down', c.coin).tx;
  const twin = attackQTx(vote(s, b.lock, 'down', b.coin).tx, 'tag', () => again.tag);
  assert.deepEqual(s.ledger.applyBlock([again, twin]), { ok: false, reason: 'ballot_repeat', index: 1 });
});

test('attack: the next epoch\'s ballot never counts more tags than its locks either, even were a proof forged', () => {
  // As above: only a forged proof brings more tags than locks.
  const s = scene({ locks: 2, extra: { verifyReserve: () => ({ ok: true }) } });
  const [big] = honestFunding({ ledger: s.ledger, keys: s.alice, values: [10n * SHE] });
  mineTo(s, s.start + NET.voteBlocks);
  const [made] = lockNow(s, 1, big);
  settleLedger(s.ledger);
  const three = [vote(s, s.held[0], 'up', s.coins[0]), vote(s, s.held[1], 'up', s.coins[1]), vote(s, made, 'up', s.coins[2])];
  const r = s.ledger.applyBlock(three.map((b) => b.tx));
  assert.equal(r.ok, true, r.reason);
  settleLedger(s.ledger);
  assert.ok(s.ledger.height - s.start < EPOCH, 'all in epoch 1\'s cutoff');
  const [a, b, c] = three.map((v, i) => ({ lock: { ...v.next, index: r.lockPositions[i][0] }, coin: { keys: s.alice, note: { ...v.note, d: s.alice.address(8).d }, index: r.positions[i][0] } }));
  // Epoch 2's ballot: Alice's two and the lock that opened epoch 1, live when the cutoff began,
  // and the one made in it (3 + 1). Three tags are cast; a fourth (forged) fills the count.
  assert.deepEqual(s.ledger.nextBallotCount(), { epoch: 2, live: 4n, up: 3, hold: 0, down: 0 });
  const flipAt = (k) => (t) => { const x = Buffer.from(t); x[k] ^= 1; return x; };
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, a.lock, 'up', a.coin).tx, 'tag', flipAt(0))]).ok, true, 'a fourth tag: four locks');
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, b.lock, 'up', b.coin).tx, 'tag', flipAt(1))]).reason, 'ballot_over_locks', 'a fifth: more tags than locks');
  // Once epoch 2 starts its own deposit counts too (4 + 1): one more tag, and no more.
  toEpoch(s, 2);
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 2, live: 5n, up: 4, hold: 0, down: 0 });
  settleLedger(s.ledger);
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, c.lock, 'up', c.coin).tx, 'tag', flipAt(2))]).ok, true, 'a fifth tag: five locks');
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, b.lock, 'up', b.coin).tx, 'tag', flipAt(3))]).reason, 'ballot_over_locks', 'a sixth: more tags than locks');
});

test('a passed ballot moves the hash bonus one step once its epoch has ended, and the block total pays the new rate', () => {
  // Alice's ten locks and the lock that opened epoch 1 (10 + 1). Three vote up.
  const s = scene({ locks: 10, coins: 4, payout: { hashBonusRho: 1n } });
  for (let i = 0; i < 3; i++) cast(s, s.held[i], 'up', s.coins[i]);
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 11n, up: 3, hold: 0, down: 0 });
  let r = apply(s);
  assert.equal(r.total.hashBonus, 1_000n, 'the rate holds for the whole epoch');
  while (!s.ledger.reserveEpoch().waiting) r = apply(s);
  assert.equal(r.total.hashBonus, 1_000n);
  r = apply(s);
  assert.equal(r.total.hashBonus, 2_000n, 'the first block after the epoch pays 2 rho per unit of work');
  assert.equal(s.payout.hashBonusRho, 2n);
  // No ballots in epoch 2: the rate holds at the next boundary.
  toEpoch(s, 3);
  assert.equal(s.ledger.ballotResult(2), 'hold');
  assert.equal(apply(s).total.hashBonus, 2_000n);
});

for (const [choice, bonus] of [['up', 3n], ['down', 1n], ['hold', 2n]]) {
  test(`no ballot result changes the Reserve rate: a ballot that ends ${choice} leaves the next epoch's rate as it was`, () => {
    // The rule that fixes the rate is watched: what it is asked with, and when.
    const asked = [];
    const rateRule = (...args) => { asked.push(args); return args[1] ?? args[2].initialRateBps; };
    const s = scene({ locks: 5, coins: 3, extra: { rateRule }, payout: { hashBonusRho: 2n } });
    for (let i = 0; i < 3; i++) cast(s, s.held[i], choice, s.coins[i]);
    const before = asked.length;
    while (!s.ledger.reserveEpoch().waiting) apply(s);
    assert.equal(s.ledger.ballotResult(1), choice, 'the ballot passed (three of the six locks, all one way)');
    apply(s);
    assert.equal(s.payout.hashBonusRho, bonus, 'the ballot moved the one thing it moves');
    // The rate of every epoch, the one after the ballot included, is the network's figure.
    assert.deepEqual([s.ledger.rateOf(0), s.ledger.rateOf(1), s.ledger.rateOf(2)], [281, 281, 281]);
    // The rule was asked once, with the epoch, the rate before and the network: no ballot,
    // no count, no result ever reaches it.
    assert.deepEqual(asked.slice(before), [[2, 281, NET]]);
    assert.deepEqual(asked.map((a) => a.length), asked.map(() => 3));
    // Starting the next epoch changes nothing either.
    toEpoch(s, 2);
    assert.equal(s.ledger.rateOf(2), 281);
    assert.equal(s.ledger.rateOf(3), undefined);
  });
}

test('the payout takes its epoch length from the ledger\'s Reserve clock and no clock of its own', () => {
  const s = scene({ locks: 1, coins: 0, payout: { hashBonusRho: 1n } });
  assert.equal(s.payout.epochBlocks, EPOCH);
  assert.throws(() => new QPayout({ ledger: s.ledger, epochBlocks: 40 }), /qr_payout/, 'no second clock');
  assert.equal(typeof s.payout.castBallot, 'undefined', 'a ballot reaches the count only as a proven vote in a block');
});

test('the first block of the cutoff bounds its votes by the next ballot, never by the full window ballot (round 12 P3-1)', () => {
  // A ledger whose Reserve verifier accepts anything stands in for a broken proof system, so a
  // forged tag can fill epoch 1's ballot; the cutoff's votes count for epoch 2's ballot all the same.
  const s = scene({ locks: 2, extra: { verifyReserve: () => ({ ok: true }) } });
  const [big] = honestFunding({ ledger: s.ledger, keys: s.alice, values: [10n * SHE] });
  const made = lockNow(s, 1, big);
  settleLedger(s.ledger);
  const a = cast(s, s.held[0], 'up', s.coins[0]);
  cast(s, s.held[1], 'up', s.coins[1]);
  const c = cast(s, made[0], 'up', s.coins[2]);
  const flipAt = (k) => (t) => { const x = Buffer.from(t); x[k] ^= 1; return x; };
  assert.equal(s.ledger.applyBlock([attackQTx(vote(s, a.lock, 'up', a.coin).tx, 'tag', flipAt(0))]).ok, true, 'a fourth tag fills it');
  // Alice's two, the lock that opened epoch 1 and the one made in it (2 + 1 + 1): four of four.
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 4, hold: 0, down: 0 });
  // The next block is the first of the cutoff: its ballot is not opened yet.
  mineTo(s, s.start + NET.voteBlocks);
  assert.equal(s.ledger.nextBallotCount(), null);
  const r = s.ledger.applyBlock([vote(s, c.lock, 'down', c.coin).tx]);
  assert.equal(r.ok, true, r.reason);
  // The four locks live when the cutoff began; the cutoff vote counts there, epoch 1's ballot stays.
  assert.deepEqual(s.ledger.nextBallotCount(), { epoch: 2, live: 4n, up: 0, hold: 0, down: 1 });
  assert.deepEqual(s.ledger.ballotCount(), { epoch: 1, live: 4n, up: 4, hold: 0, down: 0 });
});

test('a ledger dump without the next ballot does not load (round 12 P3-1/P3-2)', () => {
  const s = scene({ locks: 1 });
  const whole = s.ledger.dump();
  assert.doesNotThrow(() => newLedger().load({ ...whole }));
  const { ballotNext: _, ...without } = whole;
  assert.throws(() => newLedger().load(without), /qr_ledger_load/);
  assert.throws(() => newLedger().load({ ...whole, ballotNext: { epoch: 2, live: 1n, tags: [] } }), /qr_ledger_load/);
});

test('a network whose vote window and cutoff do not make its epoch is refused (round 12 O-2)', () => {
  // voteEpoch reads the window's end as the cutoff's start, on every network.
  for (const net of [RESERVE_REGTEST, RESERVE_TESTNET, RESERVE_MAINNET]) assert.equal(net.voteBlocks + net.cutoffBlocks, net.epochBlocks);
  assert.throws(() => newLedger({ reserve: { ...NET, voteBlocks: NET.voteBlocks - 1 } }), /qr_reserve_net/);
  assert.throws(() => newLedger({ reserve: { ...NET, cutoffBlocks: NET.cutoffBlocks + 1 } }), /qr_reserve_net/);
});

test('no comment of the Reserve vote path states the old rule (round 12 P3-1)', async () => {
  const { readFileSync } = await import('node:fs');
  const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
  // The old rule's words, also where a comment breaks them across lines.
  const OLD = /first votes in the next epoch|existed when the named epoch began|the vote(?:\s|\/\/)+window, the ballot/i;
  assert.match('whether the Reserve rules still take it (the epoch it must name, the vote\n  // window, the ballot counts)', OLD);
  for (const p of ['./qr/ledger.js', './qr/mempool.js', './qr/reserve.js', './qr/reserve_tx.js', './qr/tx_build.js', './native/qr/binius-spend/circuit.test.mjs', './native/qr/binius-spend/regtest_e2e.test.mjs']) {
    const text = read(p);
    assert.doesNotMatch(text, /snapshot/i, `${p}: the ballot counts the locks live while it is open, no snapshot`);
    assert.doesNotMatch(text, OLD, p);
    assert.doesNotMatch(text, /whitepaper 3\.3\.2/, `${p}: the paper is 3.3.5`);
  }
});

test('the Reserve clock moves between the next block and the block after at two blocks only: a vote at the first block of a cutoff, a vote and a withdrawal at the first block after an epoch ends; a claim never, nor anything while an epoch waits (round 13)', () => {
  const s = scene({ locks: 1 });
  const moves = () => QRESERVE_MODES.filter((m) => m !== null && s.ledger.reserveMoves(m));
  const at = (h) => {
    mineTo(s, h);
    return moves();
  };
  assert.deepEqual(at(s.start + 2), []);
  assert.deepEqual(at(s.start + NET.voteBlocks - 2), []);
  assert.deepEqual(at(s.start + NET.voteBlocks - 1), ['vote']);
  // The next block takes this vote; the block after next, the first of the cutoff, would not.
  const b = vote(s, s.held[0], 'up', s.coins[0]);
  assert.equal(s.ledger.checkBlock([b.tx]).ok, true, 'the next block takes it');
  assert.deepEqual(s.ledger.checkOffered(b.tx), { ok: false, reason: 'reserve_clock' });
  assert.deepEqual(at(s.start + NET.voteBlocks), []);
  assert.equal(s.ledger.checkOffered(vote(s, s.held[0], 'up', s.coins[0]).tx).ok, true, 'a cutoff vote is taken');
  assert.deepEqual(at(s.start + EPOCH - 2), []);
  assert.deepEqual(at(s.start + EPOCH - 1), ['withdraw', 'vote']);
  assert.deepEqual(at(s.start + EPOCH), []);
  assert.equal(s.ledger.reserveEpoch().waiting, true);
  assert.equal(s.ledger.reserveMoves('nothing'), false);
});

// Order C-1223 P2 (Owner ruling; Technical Paper section 10): a lock that has voted cannot be
// withdrawn until that ballot has closed. The leaf a vote puts back names the epoch the ballot's
// result takes effect in as its unlock epoch, so a unit cannot vote, leave, be locked again as a
// new lock and vote a second time on the same ballot.
test('a lock that has voted cannot be withdrawn until its ballot has closed: one unit never votes twice on a ballot (C-1223 P2)', () => {
  const s = scene({ locks: 2, coins: 3 });
  const act = (mode, lock, opts = {}) => honestQReserve({ ledger: s.ledger, mode, lock, addr: s.alice.address(7).addr, fee: 100n, ...opts });
  // Both locks were made in epoch 0 and unlocked when it ended: in epoch 1 either may leave.
  assert.equal(s.held[0].lock.unlock, 1n);
  const voted = cast(s, s.held[0], 'up', s.coins[0]);
  assert.equal(voted.tx.num, 2n, 'the ballot of epoch 1 takes effect in epoch 2');
  assert.equal(voted.lock.lock.unlock, 2n, 'the leaf a vote puts back unlocks in the epoch its ballot takes effect in');
  // The lock that voted cannot leave while the ballot is open: the unit has no way to a second lock.
  assert.equal(s.ledger.applyBlock([act('withdraw', voted.lock).tx]).reason, 'reserve_proof:lock_locked');
  // A lock that has not voted still leaves.
  assert.equal(s.ledger.applyBlock([act('withdraw', s.held[1]).tx]).ok, true);
  // The lock that voted still casts its ballot again (the same tag: the last one counts).
  const again = cast(s, voted.lock, 'down', voted.coin);
  assert.ok(again.tx.tag.equals(voted.tx.tag), 'still the same lock to the ballot');
  assert.equal(again.lock.lock.unlock, 2n);
  assert.equal(s.ledger.applyBlock([act('withdraw', again.lock).tx]).reason, 'reserve_proof:lock_locked');
  // The old form of the leaf, keeping the unlock epoch the lock had, is refused, proof made again.
  const { tx, witness } = vote(s, again.lock, 'hold', again.coin);
  const old = attackReserveLeaf(tx, witness, 'unlock', () => 1n);
  assert.ok(!old.newLeaf.equals(tx.newLeaf), 'control: the old form is another leaf');
  assert.equal(s.ledger.applyBlock([attackQTx(old, 'proof', () => referenceReserveProof(witness, reserveTxDigest(old, BOOK)))]).reason, 'reserve_proof:lock_leaf');
  assert.ok(attackReserveLeaf(tx, witness, 'unlock', (u) => u).newLeaf.equals(tx.newLeaf), 'control: unbroken, the kit makes the honest leaf');
  // Once the ballot has closed, in the epoch its result takes effect in, the lock leaves.
  toEpoch(s, 2);
  const out = s.ledger.applyBlock([act('withdraw', again.lock).tx]);
  assert.equal(out.ok, true, out.reason);
});

test('a vote in the cutoff counts for the next ballot and holds its lock until that ballot has closed (C-1223 P2)', () => {
  const s = scene({ locks: 1, coins: 2 });
  const act = (mode, lock, opts = {}) => honestQReserve({ ledger: s.ledger, mode, lock, addr: s.alice.address(7).addr, fee: 100n, ...opts });
  // Into epoch 1's cutoff: a vote there names epoch 3, the epoch the next ballot takes effect in.
  mineTo(s, s.start + NET.voteBlocks);
  const voted = cast(s, s.held[0], 'up', s.coins[0]);
  assert.equal(voted.tx.num, 3n);
  assert.equal(voted.lock.lock.unlock, 3n);
  toEpoch(s, 2);
  assert.equal(s.ledger.applyBlock([act('withdraw', voted.lock).tx]).reason, 'reserve_proof:lock_locked', 'its ballot, epoch 2\'s, is still open');
  toEpoch(s, 3);
  const out = s.ledger.applyBlock([act('withdraw', voted.lock).tx]);
  assert.equal(out.ok, true, out.reason);
});
