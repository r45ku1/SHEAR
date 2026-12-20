// X1 (combined-1120 round 10, stage-7 e2e): a wallet that locked one pi leaf
// and had a period reward claim mined is backed up, then restored at the same
// height. The backup carries no notes: the restored book rebuilds them from
// the chain, its own vault lock note among them. That lock note is the stake
// the saved Reserve snapshot names, and a vault lock note is never in the send
// pool, so the restored wallet holds nothing more against its free notes: its
// Spendable is the original's, and both are what a send can use (the free
// notes and the mined reward; the locked pi leaf is not).
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

const int _rewardNanos = 551742209; // the stage-7 period 1 reward, 0.00551742209 SHE

void main() {
  test('X1 (r10): after a pi lock and a mined claim, a restored wallet shows the Spendable the original had, and a send can use exactly it', () {
    final id = createIdentity();
    final seed = seedOf(id);

    // The chain both books read. The original learns these notes as it posts
    // and syncs; the restored book learns the same notes from its rebuild.
    final poolA = SealedNotePool();
    final a = ShearLedger(pool: poolA)..bindIdentity(id);
    poolA.follow = a;
    a.spendSeed = seed;
    final from = a.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    // The lock's change (its inputs are spent: they left the book's pool).
    final change = sealedNoteOn(from, seed, 3 * kUnitsPerShe ~/ 10, height: height);
    // The vault lock note: pi, locked until its withdraw.
    final lock = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    // The mined period 1 reward claim.
    final reward = sealedNoteOn(from, seed, _rewardNanos, height: height)
      ..['kind'] = 'reward-claim'
      ..['claimPeriod'] = 1;
    final chainNotes = [free, change, lock, reward];
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;

    void sync(ShearLedger l, SealedNotePool p) {
      for (final n in chainNotes) {
        l.rememberNote(Map<String, dynamic>.from(n));
        p.addLive(n, height);
      }
      l.noteLiveHeight(at);
      l.settleTo(at);
      l.scanToTip();
      l.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    }

    sync(a, poolA);
    final dest = a.currentDest(id.address, paymentCode: id.paymentCode);
    final reserveA = ShearReserve();
    // The sync's portal step: the stake is this wallet's lock notes.
    ownPortalFigures(reserveA, a, dest);
    expect(reserveA.portal(dest).staked, kPiSheNanos, reason: 'control: the original stakes its pi lock note');

    // What the chain lets a send use: the free notes and the mined reward.
    final chainSpendable = BigInt.from(4 * kUnitsPerShe + 3 * kUnitsPerShe ~/ 10 + _rewardNanos);
    final shownA = a.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final planA = a.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    final spendA = a.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    final pendingA = a.pendingNanos(id.address, paymentCode: id.paymentCode);

    // The backup (the e2e driver's snapshot of the portal), then the restore
    // into a fresh book: the archive carries no notes.
    final pA = reserveA.portal(dest);
    final packed = exportShewall(
      identity: id,
      ledger: a,
      reserveSnapshot: {
        'dest': dest,
        'staked': pA.staked,
        'idle': pA.idle,
        'joined': pA.joined,
        'vote': pA.vote,
        'voteEpoch': pA.voteEpoch,
        'claimDue': vaultClaimPlan(a, seed: seed, dest: dest)?.period,
      },
    );
    final poolB = SealedNotePool();
    final b = ShearLedger(pool: poolB);
    poolB.follow = b;
    final reserveB = ShearReserve();
    final ident = importShewall(packed, b, reserve: reserveB);
    b.bindIdentity(ident);
    b.spendSeed = seed;
    // The rebuild from the chain at the same height, then the portal step.
    sync(b, poolB);
    ownPortalFigures(reserveB, b, dest);

    final shownB = b.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final planB = b.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    final spendB = b.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    final pendingB = b.pendingNanos(id.address, paymentCode: id.paymentCode);
    final pB = reserveB.portal(dest);
    // ignore: avoid_print
    print('X1r10 chain=$chainSpendable shownA=$shownA planA=$planA spendA=$spendA '
        'shownB=$shownB planB=$planB spendB=$spendB pendingA=$pendingA pendingB=$pendingB '
        'stakedA=${pA.staked} stakedB=${pB.staked} idleA=${pA.idle} idleB=${pB.idle}');
    expect(shownA, chainSpendable, reason: 'the original shows what the chain lets a send use');
    expect(planA, shownA, reason: 'the original planner draws the figure');
    expect(shownB, shownA, reason: 'the restored wallet shows the figure the original had');
    expect(planB, shownB, reason: 'a send from the restored wallet can use exactly the figure');
    expect(spendB, spendA, reason: 'the CLI/e2e Spendable read is the same on both');
    expect(pendingB, pendingA, reason: 'pending is the same on both');
    expect(pB.staked, pA.staked, reason: 'the Reserve card stake is the same on both');
    expect(pB.idle, pA.idle);
    expect(pB.nanos, pA.nanos);
  });

  // WH9-P3-1 (combined-1120 round 11): the GUI restore path. The restore
  // binds the saved stake to a book with no notes yet (it holds the stake and
  // records it); the follow worker rebuilds the book from the chain, and
  // adoptCreditFollow installs the worker's notes (the vault lock note among
  // them) and then the worker's hold. That install keeps the snapshot record,
  // so the next read holds only what the lock notes do not cover: nothing.
  test('X1 (r11): a restored wallet rebuilt through a credit follow shows the Spendable the original had, and a send can use exactly it', () async {
    final id = createIdentity();
    final seed = seedOf(id);
    final poolA = SealedNotePool();
    final a = ShearLedger(pool: poolA)..bindIdentity(id);
    poolA.follow = a;
    a.spendSeed = seed;
    final from = a.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    final change = sealedNoteOn(from, seed, 3 * kUnitsPerShe ~/ 10, height: height);
    final lock = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    final reward = sealedNoteOn(from, seed, _rewardNanos, height: height)
      ..['kind'] = 'reward-claim'
      ..['claimPeriod'] = 1;
    final chainNotes = [free, change, lock, reward];
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;

    void sync(ShearLedger l, SealedNotePool p) {
      for (final n in chainNotes) {
        l.rememberNote(Map<String, dynamic>.from(n));
        p.addLive(n, height);
      }
      l.noteLiveHeight(at);
      l.settleTo(at);
      l.scanToTip();
      l.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    }

    sync(a, poolA);
    final dest = a.currentDest(id.address, paymentCode: id.paymentCode);
    final reserveA = ShearReserve();
    ownPortalFigures(reserveA, a, dest);
    expect(reserveA.portal(dest).staked, kPiSheNanos, reason: 'control: the original stakes its pi lock note');
    final chainSpendable = BigInt.from(4 * kUnitsPerShe + 3 * kUnitsPerShe ~/ 10 + _rewardNanos);
    final shownA = a.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    expect(shownA, chainSpendable, reason: 'control: the original shows what the chain lets a send use');
    final pA = reserveA.portal(dest);
    final packed = exportShewall(
      identity: id,
      ledger: a,
      reserveSnapshot: {
        'dest': dest,
        'staked': pA.staked,
        'idle': pA.idle,
        'joined': pA.joined,
        'vote': pA.vote,
        'voteEpoch': pA.voteEpoch,
        'claimDue': vaultClaimPlan(a, seed: seed, dest: dest)?.period,
      },
    );

    // The restore into an empty book: the saved stake is held, and recorded.
    final poolB = SealedNotePool();
    final b = ShearLedger(pool: poolB);
    poolB.follow = b;
    final reserveB = ShearReserve();
    final ident = importShewall(packed, b, reserve: reserveB);
    b.bindIdentity(ident);
    b.spendSeed = seed;
    expect(_held(b, id), BigInt.from(kPiSheNanos), reason: 'control: the restore holds the saved stake before any note is known');

    // The follow worker (main.dart newFollowWorkerLedger) starts from the UI
    // book's spec, rebuilds from the chain, and the UI adopts its result.
    final poolW = SealedNotePool();
    final w = ShearLedger(pool: poolW)..followWorker = true;
    poolW.follow = w;
    w.installCreditFollow(b.creditFollowSpec(restFrame: id.address, paymentCode: id.paymentCode, full: true));
    sync(w, poolW);
    final out = w.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true);
    expect((out['reserveHeld'] as Map).values.map((v) => '$v').toList(), ['$kPiSheNanos'],
        reason: 'control: the worker carries the hold it was given back to the UI');
    await b.adoptCreditFollow(out);
    // The UI's own reads of the same chain (its header tip and live set).
    for (final n in chainNotes) {
      poolB.addLive(n, height);
    }
    b.noteLiveHeight(at);
    b.settleTo(at);
    expect(b.notes.where((n) => '${n['kind']}' == 'lock'), hasLength(1), reason: 'control: the follow installed the vault lock note');

    final shownB = b.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final planB = b.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    final heldB = _held(b, id);
    // ignore: avoid_print
    print('X1r11 chain=$chainSpendable shownA=$shownA shownB=$shownB planB=$planB heldB=$heldB');
    expect(shownB, shownA, reason: 'the wallet restored through the follow shows the figure the original had');
    expect(planB, shownB, reason: 'a send from it can use exactly the figure');
    expect(heldB, BigInt.zero, reason: 'the lock note covers the saved stake: nothing is held');
  });
}

/// The reserve hold [l] carries (every dest), as its follow export names it.
BigInt _held(ShearLedger l, ShearIdentity id) {
  final raw = l.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: false)['reserveHeld'];
  var sum = BigInt.zero;
  for (final v in (raw as Map).values) {
    sum += BigInt.parse('$v');
  }
  return sum;
}
