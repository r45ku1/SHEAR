// A period is claimed when its claim is MINED, not when a relay accepted it
// (Raskul, 4 Nov 2026, card C-008): a claim the seal escape drops, a reorg
// or a mempool eviction must not lose the period. While the claim is unmined
// the planner re-posts the identical body; once the reward note has a height
// the period is claimed; a reorg that takes the height away reopens it.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_light_sync.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_vault_reward.dart';

import 'support/sealed_book.dart';

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// One lock: pi in nanos (kPiSheNanos; both reserve and vault_reward export it).
const _pi = 314159265358;

class _ClockLedger extends ShearLedger {
  _ClockLedger(SealedNotePool pool, this.tip, this.genesis) : super(pool: pool);
  /// The checked tip's time: a test moves it as the chain would.
  int tip;
  final int genesis;
  @override
  int get tipTimeMs => tip;
  @override
  int get chainGenesisMs => genesis;
}

({ShearLedger ledger, ShearIdentity id, Uint8List seed, String dest, SealedNotePool pool, Uint8List leaf}) _wallet({
  ShearLedger Function(SealedNotePool pool)? make,
  int tip = kVaultPeriodBlocks + 40,
}) {
  final id = createIdentity();
  final seed = hexToBytes(id.seedHex);
  final pool = SealedNotePool();
  final ledger = (make?.call(pool) ?? ShearLedger(pool: pool))..bindIdentity(id);
  ledger.spendSeed = seed;
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  final leaf = _rememberLock(ledger, seed);
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  return (ledger: ledger, id: id, seed: seed, dest: dest, pool: pool, leaf: leaf);
}

/// The wallet's one lock, as a scan of block 38 leaves it on the book.
/// Returns the lock's leaf.
Uint8List _rememberLock(ShearLedger ledger, Uint8List seed) {
  final owner = vaultLockOwnerBytes(seed, 0);
  final blind = vaultLockBlindBytes(seed, 0, 314159265358, kReserveEpochMs);
  // The real leaf of this lock: the prover checks it against the frozen set.
  final unlock = consensusUnlockPeriod(0);
  final leaf = vaultLockLeafBytes(314159265358, owner, blind, unlock);
  ledger.rememberNodeChain(bodies: [
    {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
  ]);
  ledger.rememberNote(<String, dynamic>{
    'kind': 'lock',
    'note': leaf,
    'scalar': owner,
    'blind': blind,
    'commit': Uint8List.fromList(List<int>.generate(32, (i) => 150 - i)),
    'height': 38,
    'unlock': unlock,
    'amount': 314159265358,
    'epochs': <int>[0],
  });
  return leaf;
}

Iterable<Map<String, dynamic>> _claimNotes(ShearLedger l) =>
    l.notes.where((n) => (n['kind'] ?? '').toString() == 'reward-claim');

void main() {
  // U6 (CA r7 P3-2, FUX P3-B): a claim waiting for its slot block names that
  // block, never "the epoch is still open" (claims run per vault period inside
  // an epoch; the epoch is never their reason).
  test('U6: a claim before its slot block names that block, never an open epoch', () async {
    var w = _wallet(tip: kVaultPeriodBlocks);
    // A wallet whose period-1 slot is above the period start (24 slots).
    while (vaultClaimSlotHeight(w.seed, w.dest, 1) <= kVaultPeriodBlocks) {
      w = _wallet(tip: kVaultPeriodBlocks);
    }
    final slot = vaultClaimSlotHeight(w.seed, w.dest, 1);
    final got = await postReserveVaultClaim(w.ledger,
        reserve: ShearReserve(), dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(got, isNull, reason: 'the chain is below the slot');
    expect(w.pool.posts, isEmpty);
    final shown = reservePostWaitCopy(remark: w.ledger.reserveRemark, waitMs: w.ledger.reserveWaitMs, action: 'Claim');
    expect(shown, isNot(contains('epoch is still open')), reason: shown);
    // r9 T5 (FUX P3-E): nothing queues a claim for later, so the text tells
    // the user what to do, never that it is scheduled.
    expect(shown, isNot(contains('Scheduled')), reason: shown);
    expect(shown, 'Claim after block $slot.');
  });

  test('an accepted claim marks nothing until it is mined; meanwhile the identical body is re-posted', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final first = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(first, isNotNull, reason: 'the claim for period 1 posts');
    expect(w.pool.posts, hasLength(1));
    expect(_claimNotes(w.ledger), hasLength(1));
    final note = _claimNotes(w.ledger).single;
    expect(note['height'], isNull, reason: 'the reward is not mined yet');
    // Not claimed: the relay's ack is not the chain.
    final lock = vaultClaimLocks(w.ledger).single;
    expect(lock.claimed, isNot(contains(1)), reason: 'claimed only once mined');
    // The planner re-posts the identical body for the same period.
    final plan = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(plan, isNotNull);
    expect(plan!.period, 1);
    expect(plan.repost, isNotNull, reason: 'an unmined claim is re-posted, not re-proven');
    final again = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 2, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(again, isNotNull);
    expect(w.pool.posts, hasLength(2));
    expect(jsonEncode(w.pool.posts[1]), jsonEncode(w.pool.posts[0]), reason: 'the same signed body, byte for byte');
    expect(_claimNotes(w.ledger), hasLength(1), reason: 'a re-post adds no note');
    expect(again!.tx.id, first!.tx.id);
  }, timeout: const Timeout(Duration(minutes: 5)));

  // U4 (VS r7 P3-1): a local claim (the CLI dry run binds its claim post
  // local) never posts: with a claim posted and not mined, the planner's
  // re-post of the identical body does not go to the node.
  test('U4: a local claim with a posted, unmined claim re-posts nothing', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final first = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(first, isNotNull);
    expect(w.pool.posts, hasLength(1));
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)?.repost, isNotNull, reason: 'control: a re-post is planned');
    final dry = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 2, spendSeed: w.seed, local: true);
    expect(dry, isNotNull, reason: 'the local claim names the claim it would re-post');
    expect(w.pool.posts, hasLength(1), reason: 'a local claim posts nothing');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // r9 T3 (VS P3-1): a local claim of a fresh period (the CLI dry run binds
  // its claim post local) proves and names its claim, and posts nothing,
  // with a node bound.
  test('U4: a local fresh claim posts nothing', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    expect(w.ledger.pool, isNotNull, reason: 'control: a node is bound');
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)?.repost, isNull, reason: 'control: a fresh period');
    final dry = await postReserveVaultClaim(w.ledger,
        reserve: ShearReserve(), dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: true);
    expect(dry, isNotNull, reason: 'the local claim names the claim it proved');
    expect(w.pool.posts, isEmpty, reason: 'a local claim posts nothing');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // r9 T4 (VS P3-3): a node refusal is shown in the wallet's words: a fresh
  // claim the node refuses as proof_reuse says the leaf was already claimed,
  // never the raw code, and records no claim.
  test('T4: a fresh claim the node refuses as proof_reuse says the leaf was already claimed', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    w.pool.postRawAnswer = (body, nth) => {'ok': false, 'reason': 'proof_reuse'};
    final got = await postReserveVaultClaim(w.ledger,
        reserve: ShearReserve(), dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(got, isNull, reason: 'a refusal');
    expect(w.pool.posts, hasLength(1), reason: 'control: the claim reached the node');
    expect(w.ledger.reserveRemark, 'That leaf was already claimed.');
    expect(_claimNotes(w.ledger), isEmpty, reason: 'a refused claim records nothing');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // r9 T2 (VS P3-2, CA P3-2, Supply P3-B): a claim pays the period reward
  // only; the principal stays locked on chain whatever the local epoch clock
  // says, so the book keeps it and takes off only the reward it posted.
  test('T2: a claim after the epoch clock ended settles only the reward', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    const t0 = 1700000000000;
    final reserve = ShearReserve()
      ..currentEpoch = 1
      ..epochStartMs = t0;
    reserve.portal(w.dest)
      ..staked = _pi
      ..joined = true;
    reserve.totalLockedNanos = _pi;
    final got = await postReserveVaultClaim(w.ledger,
        reserve: reserve,
        dest: w.dest,
        payout: w.dest,
        nowMs: t0 + kReserveEpochMs + 5,
        spendSeed: w.seed,
        local: false,
        publicIpConsent: true);
    expect(got, isNotNull, reason: w.ledger.reserveRemark);
    expect(w.pool.posts, hasLength(1), reason: 'the node took the claim');
    final reward = _claimNotes(w.ledger).single['nanos'] as int;
    expect(reward, greaterThan(0));
    expect(got!.settled['principal'], 0, reason: 'a claim pays no principal: ${got.settled}');
    expect(got.settled['payout'], reward, reason: 'the posted reward: ${got.settled}');
    expect(reserve.portal(w.dest).nanos, _pi, reason: 'the principal stays locked on chain');
    expect(reserve.totalLockedNanos, _pi, reason: 'Overall keeps the locked principal');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a mined claim marks its period; a reorg that takes the height away reopens it', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    final note = _claimNotes(w.ledger).single;
    // The body scan finds the reward output in block 265.
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': kVaultPeriodBlocks + 25, 'bodyProven': true});
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(1), reason: 'mined: the period is claimed');
    final next = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(next == null || next.period > 1, isTrue, reason: 'the planner moves past a claimed period');
    expect(w.pool.posts, hasLength(1));
    // A reorg below the claim's height: the height goes, the period is open again.
    w.ledger.notes.firstWhere((n) => (n['kind'] ?? '').toString() == 'reward-claim').remove('height');
    expect(vaultClaimLocks(w.ledger).single.claimed, isNot(contains(1)));
    final reopened = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(reopened, isNotNull);
    expect(reopened!.period, 1);
    expect(reopened.repost, isNotNull);
  }, timeout: const Timeout(Duration(minutes: 5)));


  test('a reorg below a mined claim reopens its period through the ledger\'s own rewind', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    final note = _claimNotes(w.ledger).single;
    const minedAt = kVaultPeriodBlocks + 25;
    w.ledger.restoreBodyScan(required: false, scanTo: minedAt + 5);
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': minedAt, 'bodyProven': true});
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(1));
    // A heavier fork replaces the blocks from 260 on: the chain rolls back below the claim.
    w.ledger.rollBackChainForTest(minedAt - 5);
    expect(vaultClaimLocks(w.ledger).single.claimed, isNot(contains(1)), reason: 'the height is gone with the block');
    final reopened = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(reopened, isNotNull);
    expect(reopened!.period, 1);
    expect(reopened.repost, isNotNull, reason: 'the identical body goes again');
    // The re-scan finds the claim in the new chain: claimed again, nothing re-posted.
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': minedAt + 1, 'bodyProven': true});
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(1));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a re-post the node already holds (double_mint) is not a refusal', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    w.pool.postRawAnswer = (body, nth) => nth >= 2 ? {'ok': false, 'reason': 'double_mint'} : null;
    final first = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(first, isNotNull);
    final again = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 2, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(again, isNotNull, reason: 'the node holds the identical body: a healthy claim, not a refusal');
    expect(again!.tx.id, first!.tx.id);
    expect(w.ledger.reserveRemark, isEmpty, reason: 'no refusal is painted');
    expect(_claimNotes(w.ledger), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a claim posted with a prebuilt proof (the GUI button) still records its period', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final plan = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)!;
    final proved = proveVaultLockRewardWire(
        vaultClaimProveInput(w.ledger, plan, seed: w.seed, bps: reserve.epochBps, magic: w.ledger.bookMagic));
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, vaultProof: proved, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    final note = _claimNotes(w.ledger).single;
    expect(note['claimPeriod'], plan.period, reason: 'the period rides the note whoever built the proof');
    expect(vaultClaimLocks(w.ledger).single.unmined.keys, contains(plan.period));
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': kVaultPeriodBlocks + 25, 'bodyProven': true});
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(plan.period));
    final next = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(next == null || next.period != plan.period, isTrue, reason: 'the planner never claims it twice');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('an unmined claim is re-posted while the chain still admits it (two epochs past its own) and not after', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    // Period 1 is in epoch 0; the chain admits its claim while the current
    // epoch is at most 2 (crypto/reserve_vault.js vaultClaimRejected):
    // every block below period 48 (3 * 16).
    const lastAdmitted = 48 * kVaultPeriodBlocks - 1;
    w.ledger.noteLiveHeight(lastAdmitted);
    w.ledger.settleTo(lastAdmitted);
    final inWindow = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(inWindow, isNotNull, reason: 'the chain still admits the claim for period 1');
    expect(inWindow!.period, 1);
    expect(inWindow.repost, isNotNull);
    w.ledger.noteLiveHeight(lastAdmitted + 1);
    w.ledger.settleTo(lastAdmitted + 1);
    final past = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    // Y2 (CA P2-1): the lock's periods are 1..15 (unlock 16), all in epoch 0,
    // so at block 48*240 the chain refuses every one of them: nothing is
    // planned (period 2, never posted, is as closed as period 1).
    expect(past, isNull, reason: 'past the window every period of this epoch-0 lock is lost');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('Y2: a never-posted period past its claim window is skipped; the plan names the first period the chain admits', () {
    // Lock A at block 38 (epoch 0, unlock 16) was never claimed; lock B is
    // mined in period 48 (epoch 3). At sealed period 49 (epoch 3) the chain
    // refuses a claim for any period of epoch 0 (crypto/reserve_vault.js
    // vaultClaimRejected: now > epoch(P) + VAULT_CLAIM_WINDOW_EPOCHS).
    const lockBHeight = 48 * kVaultPeriodBlocks + 38;
    const sealed = 49 * kVaultPeriodBlocks + 118;
    final w = _wallet(tip: sealed);
    final ownerB = vaultLockOwnerBytes(w.seed, 1);
    final blindB = vaultLockBlindBytes(w.seed, 1, _pi, kReserveEpochMs);
    final unlockB = consensusUnlockPeriod(48 ~/ kVaultPeriodsPerEpoch);
    w.ledger.rememberNote(<String, dynamic>{
      'kind': 'lock',
      'note': vaultLockLeafBytes(_pi, ownerB, blindB, unlockB),
      'scalar': ownerB,
      'blind': blindB,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 90 + i)),
      'height': lockBHeight,
      'unlock': unlockB,
      'lockIndex': 1,
      'amount': _pi,
      'epochs': <int>[48 ~/ kVaultPeriodsPerEpoch],
    });
    expect(vaultClaimLocks(w.ledger), hasLength(2));
    for (var p = 1; p < 16; p++) {
      expect(vaultClaimWindowOpen(sealed, p), isFalse, reason: 'period $p is in epoch 0, three epochs back');
    }
    expect(vaultClaimWindowOpen(sealed, 49), isTrue);
    final plan = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(plan?.period, 49, reason: 'the chain refuses period 1 forever; lock B period 49 is due');
    expect(plan!.lock.lockIndex, 1);
    expect(plan.repost, isNull);
  });

  // Y5 (FUX P3-1, WH C2): a withdraw retires the leaf from the live root and
  // burns the claim nullifiers of the periods from the withdraw on
  // (crypto/reserve_vault.js leafEpochsToBurn); a period before the unlock
  // was frozen with the leaf in it and its nullifier is not burned, so the
  // chain still admits its claim inside the window. The wallet keeps it.
  test('Y5: a withdrawn lock keeps its due claim while the chain still admits it', () {
    const sealed = 16 * kVaultPeriodBlocks + 40;
    final w = _wallet(tip: sealed);
    final row = w.ledger.notes.firstWhere((n) => '${n['kind']}' == 'lock');
    w.ledger.rememberNote(<String, dynamic>{
      ...row,
      'claimedPeriods': <int>[for (var p = 1; p < 15; p++) p],
      'spent': true,
    });
    expect(w.ledger.notes.firstWhere((n) => '${n['kind']}' == 'lock')['spent'], isTrue, reason: 'control: the withdraw spent the lock');
    expect(vaultClaimWindowOpen(sealed, 15), isTrue, reason: 'control: epoch 1 <= epoch(15) + 2');
    final plan = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(plan?.period, 15, reason: 'the last period before the unlock is still due after the withdraw');
    // Past the window it is gone, withdrawn or not.
    w.ledger.noteLiveHeight(48 * kVaultPeriodBlocks);
    w.ledger.settleTo(48 * kVaultPeriodBlocks);
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest), isNull);
  });

  test('WH-G21-1: a Reserve claim stays unread while restore coverage starts above 1', () {
    final w = _wallet();
    const answers = RestoreAnswers(birthHeight: 100, hasMined: false);
    w.ledger.resumeRestore(answers, scanStart: 50);
    expect(w.ledger.scanCoversFrom, 50);
    expect(w.ledger.provenFrom, 50);
    w.ledger.restoreBodyScan(required: true, scanTo: kVaultPeriodBlocks, leaves: const {'whole': 1});
    expect(w.ledger.bodyScanTo, kVaultPeriodBlocks);
    final read = vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest);
    expect(read.plan, isNull);
    expect(read.known, isFalse);
  });

  // The paired control: the same wallet, the same scan and the same answers.
  // Only the coverage start differs, so the start is what holds the claim.
  test('WH-G21-1 control: the same restore with coverage from height 1 reads its Reserve claim', () {
    final w = _wallet();
    const answers = RestoreAnswers(birthHeight: 100, hasMined: false);
    w.ledger.resumeRestore(answers, scanStart: kChainStartHeight);
    expect(w.ledger.scanCoversFrom, 1);
    expect(w.ledger.provenFrom, 1);
    w.ledger.restoreBodyScan(required: true, scanTo: kVaultPeriodBlocks, leaves: const {'whole': 1});
    expect(w.ledger.bodyScanTo, kVaultPeriodBlocks);
    final read = vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest);
    expect(read.known, isTrue);
    expect(read.plan?.period, 1);
  });

  // C-856 (owner ruling, option A): a full re-read verifies the tip and every
  // block below it, so a restore that began at a birth height covers the
  // chain from height 1 again and its Reserve claim is read.
  test('C-856: a full re-read puts a birth-height restore back at height 1 and its Reserve claim is read', () async {
    final w = _wallet();
    const answers = RestoreAnswers(birthHeight: 100, hasMined: false);
    w.ledger.resumeRestore(answers, scanStart: 50);
    w.ledger.restoreBodyScan(required: true, scanTo: kVaultPeriodBlocks, leaves: const {'whole': 1});
    expect(w.ledger.provenFrom, 50);
    expect(vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest).known, isFalse, reason: 'control: held before the re-read');

    await w.ledger.dropChainFiguresForReread();
    expect(w.ledger.bodyScanTo, 0, reason: 'the next read starts at block 1');
    expect(w.ledger.provenFrom, kChainStartHeight);
    expect(w.ledger.scanCoversFrom, kChainStartHeight);
    expect(w.ledger.restoreScanStart, kChainStartHeight);
    expect(w.ledger.restoreAnswers?.birthHeight, 100, reason: 'the answers stay; only the coverage moves');
    expect(vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest).plan, isNull, reason: 'nothing is read yet');

    // The re-read finds the lock again and proves the bodies up to the period start.
    _rememberLock(w.ledger, w.seed);
    w.ledger.restoreBodyScan(required: true, scanTo: kVaultPeriodBlocks, leaves: const {'whole': 1});
    expect(w.ledger.bodyScanTo, kVaultPeriodBlocks);
    final read = vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest);
    expect(read.known, isTrue, reason: 'coverage includes the prefix again');
    expect(read.plan?.period, 1);
  });

  // A wallet that was never a restore has no restore start, before or after.
  test('C-856: a re-read of a wallet that never restored keeps coverage at height 1 and no restore start', () async {
    final w = _wallet();
    expect(w.ledger.provenFrom, 1);
    expect(w.ledger.hasRestoreScanStart, isFalse);
    await w.ledger.dropChainFiguresForReread();
    expect(w.ledger.provenFrom, 1);
    expect(w.ledger.hasRestoreScanStart, isFalse);
  });

  test('the planner waits while the body scan has not reached the period start', () {
    final w = _wallet();
    // The scan is behind block 240: the frozen set is not complete on this device yet.
    w.ledger.restoreBodyScan(required: false, scanTo: kVaultPeriodBlocks - 1);
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest), isNull, reason: 'a proof against a partial set would be refused');
    w.ledger.restoreBodyScan(required: false, scanTo: kVaultPeriodBlocks);
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)?.period, 1);
  });
  // Y8 (FUX P3-4, WH C1): while the body scan is behind the period start the
  // wallet cannot know whether a claim is due: that is unknown (not read),
  // never none (epoch-zero ruling: unknown = not read, never 0).
  test('Y8: the plan reads unknown, not none, while the body scan is behind the period start', () {
    final w = _wallet();
    w.ledger.restoreBodyScan(required: false, scanTo: kVaultPeriodBlocks - 1);
    final behind = vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest);
    expect(behind.plan, isNull);
    expect(behind.known, isFalse, reason: 'the frozen set is not read yet: unknown, never none');
    w.ledger.restoreBodyScan(required: false, scanTo: kVaultPeriodBlocks);
    final read = vaultClaimRead(w.ledger, seed: w.seed, dest: w.dest);
    expect(read.known, isTrue);
    expect(read.plan?.period, 1);
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)?.period, 1, reason: 'vaultClaimPlan is the plan of the read');
    // Sealed below the period start: nothing can be due, and that is known.
    final early = _wallet(tip: kVaultPeriodBlocks - 1);
    final none = vaultClaimRead(early.ledger, seed: early.seed, dest: early.dest);
    expect(none.plan, isNull);
    expect(none.known, isTrue, reason: 'no period has started: none due is known');
  });

  test('VS-R3-1: a reorg reopens a claim whose height came from a read page while the body scan lags', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    final note = _claimNotes(w.ledger).single;
    const minedAt = kVaultPeriodBlocks + 25;
    // The body scan lags (the e2e stage-5 shape); a read page gives the reward note its height.
    w.ledger.restoreBodyScan(required: false, scanTo: kVaultPeriodBlocks);
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': minedAt});
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(1));
    w.ledger.rollBackChainForTest(minedAt - 5);
    expect(_claimNotes(w.ledger).single['height'], isNull, reason: 'the block that carried the claim is gone, whatever the scan cursor');
    expect(vaultClaimLocks(w.ledger).single.claimed, isNot(contains(1)));
    // The fork point block itself stays: a claim mined at the fork point keeps its height.
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': minedAt - 5});
    w.ledger.rollBackChainForTest(minedAt - 5);
    expect(_claimNotes(w.ledger).single['height'], minedAt - 5, reason: 'the rewind keeps the block it rolls back to');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('CA R3-1: the Claim button builds its proof through the planner (the period and its frozen set)', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final plan = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)!;
    var proved = 0;
    final posted = await postWalletRewardClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true,
        prove: (input) async {
          proved += 1;
          // The chain reads earnEpoch as the period and verifies against that period's frozen root.
          expect(input['earnEpoch'], plan.period);
          expect(input['rootEpoch'], plan.period);
          final leaves = (input['leaves'] as List).cast<Uint8List>();
          expect(leaves.length, w.ledger.vaultLeavesBefore(plan.period * kVaultPeriodBlocks + 1).length);
          return proveVaultLockRewardWire(input);
        });
    expect(posted, isNotNull);
    expect(proved, 1, reason: 'the GUI hop runs the planner\'s proof once');
    expect(w.pool.posts.single['earnEpoch'], plan.period);
    expect(_claimNotes(w.ledger).single['claimPeriod'], plan.period);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('VS-R3-5: a re-post the node refuses for another reason is a refusal, painted and not counted', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    w.pool.postRawAnswer = (body, nth) => nth >= 2 ? {'ok': false, 'reason': 'stake_reward'} : null;
    final first = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(first, isNotNull);
    final again = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 2, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(again, isNull, reason: 'stake_reward is a refusal');
    expect(w.ledger.reserveRemark, isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('R112: a re-post the node refuses with a reason naming the dest or a path is painted without them', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    const path = '/var/lib/shear/r112pathmarker/blocks.db';
    final reason = 'claim refused for ${w.dest} at $path';
    w.pool.postRawAnswer = (body, nth) => nth >= 2 ? {'ok': false, 'reason': reason} : null;
    final first = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(first, isNotNull);
    final again = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 2, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(again, isNull, reason: 'a refusal');
    final shown = w.ledger.reserveRemark;
    expect(shown.contains(w.dest), isFalse, reason: shown);
    expect(shown.contains('r112pathmarker'), isFalse, reason: shown);
    expect(shown, 'the reason named a private detail');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('VS-R3-2: the re-post window counts epochs by sealed height, not by header time', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    const g = 1700000000000;
    // Few blocks, three epochs of time: the sealed height is still inside the window.
    final lateClock = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest, tipMs: g + 3 * kReserveEpochMs, genesisMs: g);
    expect(lateClock?.period, 1, reason: 'a late clock does not close a low height');
    expect(lateClock?.repost, isNotNull);
    // First height of epoch 3. The clock is one minute past genesis and does not choose the epoch.
    w.ledger.noteLiveHeight(48 * kVaultPeriodBlocks);
    w.ledger.settleTo(48 * kVaultPeriodBlocks);
    final stalled = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest, tipMs: g + 60000, genesisMs: g);
    expect(stalled == null || stalled.period != 1, isTrue, reason: 'epoch 3 refuses period 1 one minute past genesis');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('VS-R4-2: the planner follows the ledger sealed height; a header-clock move does not close the window', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    const g = 1700000000000;
    // The ledger clock is already three epochs past genesis. The height is not.
    final w = _wallet(make: (pool) => _ClockLedger(pool, g + 3 * kReserveEpochMs, g));
    final reserve = ShearReserve();
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)?.repost, isNotNull,
        reason: 'a late ledger clock does not close a low height');
    (w.ledger as _ClockLedger).tip = g + 60000;
    expect(vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest)?.period, 1,
        reason: 'moving the header clock does not change the plan');
    w.ledger.noteLiveHeight(48 * kVaultPeriodBlocks);
    w.ledger.settleTo(48 * kVaultPeriodBlocks);
    final plan = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(plan == null || plan.period != 1, isTrue, reason: 'sealed height of epoch 3: the chain no longer admits period 1');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('VS-R4-3: a confirmed reorg drops the old branch\'s frozen leaves above the fork point', () {
    final w = _wallet();
    final late = Uint8List.fromList(List<int>.generate(64, (i) => (i * 17 + 5) & 0xff));
    final atFork = Uint8List.fromList(List<int>.generate(64, (i) => (i * 19 + 7) & 0xff));
    w.ledger.rememberNodeChain(bodies: [
      {'height': kVaultPeriodBlocks + 5, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(atFork)}]},
      {'height': kVaultPeriodBlocks + 10, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(late)}]},
    ]);
    expect(w.ledger.vaultLeavesBefore(1 << 30).map(_hex), contains(_hex(late)));
    w.ledger.rollBackChainForTest(kVaultPeriodBlocks + 5);
    expect(w.ledger.vaultLeavesBefore(1 << 30).map(_hex), isNot(contains(_hex(late))), reason: 'the block that carried it is gone');
    expect(w.ledger.vaultLeavesBefore(1 << 30).map(_hex), contains(_hex(w.leaf)), reason: 'the lock below the fork point stays');
    expect(w.ledger.vaultLeavesBefore(1 << 30).map(_hex), contains(_hex(atFork)), reason: 'the fork-point block itself stays');
    expect(w.ledger.debugNodeBodyHeights, contains(kVaultPeriodBlocks + 5), reason: 'the fork-point body stays');
    expect(w.ledger.debugNodeBodyHeights, isNot(contains(kVaultPeriodBlocks + 10)));
  });

  test('VS-R5-2: a confirmed reorg drops the read sync\'s cached rows above the fork point', () {
    final pool = ShearPoolClient();
    final ledger = ShearLedger(pool: pool)..bindIdentity(createIdentity());
    pool.sync!.debugAddReadBlock({'height': 200});
    pool.sync!.debugAddReadBlock({'height': 300});
    ledger.rollBackChainForTest(250);
    expect(pool.sync!.debugCachedBlockHeights, [200]);
  });

  test('R9 (PROT P2-R8-1, VS-R8-1): with body proof on, a claim counts as mined only once its body is proven', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    debugBodyProofShipped = true;
    addTearDown(() => debugBodyProofShipped = false);
    final w = _wallet();
    expect(w.ledger.bodyProofRequired, isTrue);
    // The scan proved the chain to the tip, the lock leaf at 38 among its rows.
    w.ledger.restoreBodyScan(required: true, scanTo: kVaultPeriodBlocks + 40, leaves: {
      '38': [_hex(w.leaf)],
    });
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: ShearReserve(), dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
    final note = _claimNotes(w.ledger).single;
    const minedAt = kVaultPeriodBlocks + 25;
    // A read host names a height for the claim; no proven body holds it.
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': minedAt});
    expect(vaultClaimLocks(w.ledger).single.claimed, isNot(contains(1)), reason: 'a page height is not a mined claim');
    final again = vaultClaimPlan(w.ledger, seed: w.seed, dest: w.dest);
    expect(again?.period, 1);
    expect(again?.repost, isNotNull, reason: 'the identical body is still re-posted');
    // The body scan proves it.
    w.ledger.rememberNote(<String, dynamic>{'commit': note['commit'], 'height': minedAt, 'bodyProven': true});
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(1));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a lock that carries claimedPeriods from an older wallet keeps them', () {
    final w = _wallet();
    w.ledger.rememberNote(<String, dynamic>{
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 150 - i)),
      'claimedPeriods': <int>[1],
    });
    expect(vaultClaimLocks(w.ledger).single.claimed, contains(1));
  });

  test('C-012 VS-R12-1 claimBody is on the ledger before postRaw returns', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = _wallet();
    final reserve = ShearReserve();
    w.pool.postRawAnswer = (body, nth) {
      final staged = _claimNotes(w.ledger).where((n) => n['claimBody'] != null).toList();
      expect(staged, isNotEmpty, reason: 'claimBody is on the ledger before post returns');
      expect(jsonEncode(staged.single['claimBody']), jsonEncode(body));
      return {'ok': true};
    };
    final posted = await postReserveVaultClaim(w.ledger,
        reserve: reserve, dest: w.dest, payout: w.dest, nowMs: 1, spendSeed: w.seed, local: false, publicIpConsent: true);
    expect(posted, isNotNull);
  }, timeout: const Timeout(Duration(minutes: 5)));

}
