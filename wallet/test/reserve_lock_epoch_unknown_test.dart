import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

import 'support/spend_chain.dart' show testGenesisHeaderHex;
import 'support/scanned_book.dart';

// R26. A reserve or Vault lock whose epoch is missing, or whose chain epoch
// has not synced, is not spendable and not claimable. The wallet does not
// invent an epoch for it. The status is pending, not a day, a remaining
// time, or a reward figure. Spendable stays the coins a send can use.
void main() {
  const tip = 40;
  const height = 20;
  const freeNanos = 3 * kUnitsPerShe;
  const now = 1700000000000;
  const unlockAt = now;

  test(
    'a Vault lock with no epoch stays out of Spendable, and Spendable matches a send',
    () {
      final book = _book();
      book.ledger.rememberNote(
        _coin(book.dest, nanos: freeNanos, height: height),
      );
      book.ledger.rememberNote(
        _vaultLock(book.dest, height: height, unlockAt: unlockAt),
      );
      _openClock(book.ledger, tip: tip, timeMs: unlockAt + 1000);

      final shown = book.ledger.displayedSpendableNanos(
        book.frame,
        paymentCode: book.code,
      );
      final planned = book.ledger.plannerSelectableNanos(
        book.frame,
        paymentCode: book.code,
      );
      expect(planned, shown, reason: 'Spendable stays what a send can use');
      expect(
        shown,
        BigInt.from(freeNanos),
        reason: 'a Vault lock with no epoch is not spendable',
      );
      final lock = book.ledger.notes.where((n) => n['kind'] == 'lock').single;
      expect(
        lock.containsKey('lockEpoch'),
        isFalse,
        reason: 'the wallet must not invent an epoch on the lock',
      );
      expect(
        lock.containsKey('epochs'),
        isFalse,
        reason: 'a missing epoch list stays missing',
      );
    },
  );

  test('an unsynced portal read does not make the lock claimable', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'claimable': 5000000000,
      'joined': true,
    });
    // r9 T8: the shown reward figures.
    expect(reserve.rewards(book.dest, now).accrued, isNull, reason: 'nothing is shown accrued');
    expect(reserve.rewards(book.dest, now).projected, isNull, reason: 'nothing is shown projected');
  });

  test(
    'an unsynced lock is pending, not an epoch number or a remaining time',
    () {
      final book = _book();
      final reserve = ShearReserve();
      reserve.applyRemotePortal(book.dest, {
        'dest': book.dest,
        'staked': kPiSheNanos,
        'joined': true,
      });
      final view = reserve.publicView(now);
      expect(
        view['currentEpoch'],
        'pending',
        reason: 'the epoch is pending, not a number',
      );
      expect(
        view['remainingMs'],
        'pending',
        reason: 'remaining time is pending, not a figure',
      );
    },
  );

  test(
    'a deposit while the epoch is unsynced does not build a claim on epoch 0',
    () {
      final book = _book();
      final reserve = ShearReserve();
      final err = reserve.deposit(dest: book.dest, nanos: 1 * kUnitsPerShe, nowMs: now);
      expect(err, isNull, reason: 'control: the reserve accepts this dest');
      final input = vaultRewardProveInput(
        magic: kBookMagic,
        reserve: reserve,
        dest: book.dest,
        payout: book.dest,
        seed: book.ledger.spendSeed!,
      );
      expect(
        input,
        isNull,
        reason:
            'an unsynced lock is not claimable and no epoch is invented for the proof',
      );
      expect(
        reserve.currentEpoch,
        0,
        reason: 'the deposit must not invent an epoch',
      );
      expect(
        reserve.uniqueEpochs,
        isEmpty,
        reason: 'an invented epoch is not recorded',
      );
    },
  );

  test('a deposit that reaches π while unsynced does not open epoch 1', () {
    final book = _book();
    final reserve = ShearReserve();
    // 4 SHE is past one π, so a joined portal would open an epoch if the
    // wallet treated "no clock" as the start of epoch 1.
    final err = reserve.deposit(dest: book.dest, nanos: 4 * kUnitsPerShe, nowMs: now);
    expect(err, isNull, reason: 'control: the reserve accepts this dest');
    expect(
      reserve.currentEpoch,
      0,
      reason: 'an unsynced deposit must not invent epoch 1',
    );
    expect(
      reserve.epochStartMs,
      0,
      reason: 'an unsynced deposit must not start an epoch clock',
    );
    expect(
      reserve.uniqueEpochs,
      isEmpty,
      reason: 'an invented epoch is not recorded',
    );
  });

  test('a portal read with no epoch index does not become epoch 1', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'joined': true,
      'epochStartMs': now,
    });
    expect(
      reserve.currentEpoch,
      0,
      reason: 'a start time with no epoch index must not become epoch 1',
    );
    expect(
      reserve.uniqueEpochs,
      isEmpty,
      reason: 'that index must not be recorded',
    );
  });

  test('an unsynced lock is not painted as day 1', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'joined': true,
    });
    expect(
      reserveDayOfEpoch(epochStartMs: reserve.epochStartMs, nowMs: now),
      isNot(1),
      reason: 'day 1 is an invented epoch day; an unknown epoch stays pending',
    );
  });

  test('an unsynced lock is not painted as a full epoch of time or reward', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'joined': true,
    });
    expect(
      reserve.remainingMs(now),
      isNot(kReserveEpochMs),
      reason: 'an unsynced epoch is not a full epoch of time',
    );
    expect(
      reserve.rewards(book.dest, now).projected,
      isNull,
      reason: 'no epoch: no projected reward figure',
    );
    expect(
      reserve.rewards(book.dest, now).accrued,
      isNull,
      reason: 'no epoch: no accrued reward figure',
    );
  });

  // R1 (owner GO 22 Nov "Hide roll now"): the wallet has no roll path; a
  // roll send refuses before anything is built, so it charges no levy.
  test('a partial epoch past the clock posts no roll and charges no levy', () async {
    final book = _book();
    final reserve = ShearReserve()..epochBps = 0;
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': 10,
      'epochStartMs': 1,
    });
    final now = 1 + kReserveEpochMs;
    final ledger = ShearLedger();
    final before = reserve.portal(book.dest).staked;
    Object? got;
    try {
      got = await ledger.send(
        from: book.dest,
        to: book.dest,
        nanos: BigInt.zero,
        kind: 'roll',
        programId: kReserveProgram,
        spendSeed: Uint8List(32),
        local: true,
      );
    } catch (e) {
      got = e;
    }
    expect(
      reserve.epochIsOver(now),
      isFalse,
      reason: 'a clock without an epoch index is not a finished epoch',
    );
    expect(got, isA<StateError>().having((e) => e.message, 'message', kReserveRollNotAvailable),
        reason: 'no roll is posted: $got');
    expect(
      ledger.transactions,
      isEmpty,
      reason: 'the Continuum levy is charged inside send, which refuses a roll first',
    );
    expect(reserve.currentEpoch, 0, reason: 'the roll must not invent an epoch');
    expect(reserve.portal(book.dest).staked, before, reason: 'the portal is not rolled');
  });

  test('a later portal read without an epoch does not take its reward figures', () {
    final book = _book();
    final reserve = ShearReserve();
    const start = 1700000000000;
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'currentEpoch': 1,
      'epochStartMs': start,
      'accrued': 1000,
      'claimable': 50,
    });
    // r46f (C-519): a node's accrued figure is never shown.
    expect(reserve.rewards(book.dest, start).accrued, isNull);
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'accrued': 9999,
      'claimable': 8888,
    });
    expect(reserve.currentEpoch, 1, reason: 'the saved epoch stays');
    expect(reserve.epochStartMs, start);
    expect(
      reserve.rewards(book.dest, start).accrued,
      isNot(9999),
      reason: 'an unsynced accrued figure is not accepted',
    );
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'currentEpoch': 0,
      'epochStartMs': 0,
      'accrued': 7777,
      'claimable': 6666,
    });
    expect(reserve.currentEpoch, 1, reason: 'a zeroed index does not clear the saved epoch');
    expect(reserve.epochStartMs, start);
    expect(reserve.rewards(book.dest, start).accrued, isNot(7777));
  });

  test('an unsynced lock is refused and is not posted as epoch 0', () async {
    final posts = <Map<String, dynamic>>[];
    final pool = _PostPool(posts);
    addTearDown(pool.close);
    final book = _book(pool);
    await expectLater(
      book.ledger.send(
        from: book.dest,
        to: book.dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        programId: kReserveProgram,
        local: false,
        spendSeed: book.ledger.spendSeed,
        allowPublicHttp: true,
        restFrame: book.frame,
        paymentCode: book.code,
      ),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', kErrLockEpochUnknown),
      ),
    );
    expect(posts, isEmpty, reason: 'epoch 0 is not posted for an unknown epoch');
  });

  test('an unsynced book-only lock is refused and is not signed for epoch 0', () async {
    // The owner signature covers the lock epoch (shear-lock-owner-v2). The
    // book-only path posts nothing, but it signs: an unknown epoch must stop
    // it the same way, not become a signature for epoch 0.
    final posts = <Map<String, dynamic>>[];
    final pool = _PostPool(posts);
    addTearDown(pool.close);
    final book = _book(pool);
    // Header 1 is known, so the chain check passes and only the unknown
    // epoch can stop the lock before a note is picked.
    expect(
      book.ledger.noteGenesisHeader(testGenesisHeaderHex()),
      isTrue,
      reason: 'control: the book knows header 1',
    );
    await expectLater(
      book.ledger.send(
        from: book.dest,
        to: book.dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        programId: kReserveProgram,
        local: true,
        spendSeed: book.ledger.spendSeed,
        restFrame: book.frame,
        paymentCode: book.code,
      ),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', kErrLockEpochUnknown),
      ),
    );
    expect(posts, isEmpty);
  });

  test('a funded book refused for an unknown epoch keeps Spendable and its notes as they were', () async {
    // WH P3-2: the refusal comes before any note is picked or marked, so a
    // book that could fund the lock shows the same Spendable afterwards, and
    // that figure is still what a send can use.
    final posts = <Map<String, dynamic>>[];
    final pool = _PostPool(posts);
    addTearDown(pool.close);
    final book = _book(pool);
    expect(book.ledger.noteGenesisHeader(testGenesisHeaderHex()), isTrue);
    book.ledger.rememberNote(_coin(book.dest, nanos: 5 * kUnitsPerShe, height: height));
    final shownBefore = book.ledger.displayedSpendableNanos(book.frame, paymentCode: book.code);
    final plannedBefore = book.ledger.plannerSelectableNanos(book.frame, paymentCode: book.code);
    expect(shownBefore, BigInt.from(5 * kUnitsPerShe), reason: 'control: the book can fund a π lock');
    expect(plannedBefore, shownBefore);
    final notesBefore = book.ledger.notes.map((n) => '${n['spent']}|${n['pending']}|${n['nanos']}').toList();
    for (final local in [true, false]) {
      await expectLater(
        book.ledger.send(
          from: book.dest,
          to: book.dest,
          nanos: BigInt.from(kPiSheNanos),
          kind: 'lock',
          programId: kReserveProgram,
          local: local,
          allowPublicHttp: true,
          spendSeed: book.ledger.spendSeed,
          restFrame: book.frame,
          paymentCode: book.code,
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'message', kErrLockEpochUnknown)),
      );
    }
    expect(posts, isEmpty);
    expect(book.ledger.displayedSpendableNanos(book.frame, paymentCode: book.code), shownBefore);
    expect(book.ledger.plannerSelectableNanos(book.frame, paymentCode: book.code), plannedBefore);
    expect(
      book.ledger.notes.map((n) => '${n['spent']}|${n['pending']}|${n['nanos']}').toList(),
      notesBefore,
      reason: 'no note was picked, spent or set pending',
    );
  });

  test('an explicit lock epoch 0 is not refused as unknown', () async {
    final posts = <Map<String, dynamic>>[];
    final pool = _PostPool(posts);
    addTearDown(pool.close);
    final book = _book(pool);
    try {
      await book.ledger.send(
        from: book.dest,
        to: book.dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        programId: kReserveProgram,
        local: false,
        spendSeed: book.ledger.spendSeed,
        allowPublicHttp: true,
        restFrame: book.frame,
        paymentCode: book.code,
        lockEpoch: 0,
      );
    } on StateError catch (e) {
      expect(e.message, isNot(kErrLockEpochUnknown));
      return;
    }
  });

  // Owner ruling 16 Nov 2026: epoch 0 is a real epoch (day 0 to day 4 on
  // testnet, day 0 to day 400 on mainnet). Unknown means no read has named
  // the epoch, never "the epoch is 0".
  test('a read that names epoch 0 with its clock is a known epoch 0', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'joined': true,
      'currentEpoch': 0,
      'epochStartMs': now,
      'accrued': 10,
      'claimable': 0,
    });
    expect(reserve.epochKnown, isTrue, reason: 'epoch 0 with a chain clock is known');
    expect(reserve.currentEpoch, 0);
    expect(reserve.publicView(now)['currentEpoch'], 0, reason: 'epoch 0 is shown, not pending');
    expect(reserve.uniqueEpochs.map((e) => e.epoch).toList(), [0], reason: 'epoch 0 is recorded');
    expect(reserve.rewards(book.dest, now).accrued, isNull, reason: 'a node figure is not shown (r46f, C-519)');
  });

  // Before the first qualifying deposit the vault's own clock is 0; the
  // node's read names the chain epoch from genesis instead (chainEpoch,
  // chainEpochStartMs), so the chain's first lock can be made.
  test('an unopened vault read that names the chain epoch from genesis is a known epoch', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'currentEpoch': 0,
      'epochStartMs': 0,
      'chainEpoch': 0,
      'chainEpochStartMs': now,
    });
    expect(reserve.epochKnown, isTrue, reason: 'the chain clock names epoch 0');
    expect(reserve.currentEpoch, 0);
    expect(reserve.epochStartMs, now);
    final none = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 0, 'epochStartMs': 0, 'chainEpoch': null, 'chainEpochStartMs': null});
    expect(none.epochKnown, isFalse, reason: 'no chain clock: still unknown');
    // An opened vault shows its own epoch; it can lag the chain by one epoch
    // (it rolls only once its bonus is enacted).
    final opened = ShearReserve()
      ..applyRemotePortal(book.dest, {
        'dest': book.dest,
        'currentEpoch': 0,
        'epochStartMs': now,
        'chainEpoch': 1,
        'chainEpochStartMs': now + kReserveEpochMs,
      });
    expect(opened.currentEpoch, 0, reason: 'the vault\'s own epoch is shown');
    expect(opened.epochStartMs, now);
  });

  // WH round 9 P2-1: consensus checks a lock's epoch and unlock against the
  // chain epoch from genesis (lockUnlockOf), not the vault's own epoch, which
  // can lag one epoch while its bonus is not enacted. A lock signs the chain
  // epoch whenever a read names it.
  test('a lagging vault read signs the chain epoch', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {
        'dest': book.dest,
        'currentEpoch': 0,
        'epochStartMs': now,
        'chainEpoch': 1,
        'chainEpochStartMs': now + kReserveEpochMs,
      });
    final clock = reserve.lockClockAt(now);
    expect(clock, isNotNull);
    expect(clock!.epoch, 1, reason: 'the chain epoch, not the lagging vault\'s 0');
    expect(clock.startMs, now + kReserveEpochMs);
    expect(clock.unlockAtMs, now + 2 * kReserveEpochMs);
    final plain = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 3, 'epochStartMs': now});
    expect(plain.lockClockAt(now)?.epoch, 3, reason: 'no chain clock read: the vault epoch');
    expect(ShearReserve().lockClockAt(now), isNull, reason: 'nothing read: no clock');
  });

  // CA round 10 P2-1 / WH r11 P1-1: a reloaded CLI session signs the chain
  // epoch because lockClockAt rolls the saved vault clock on to the lock's
  // time (vault epoch starts sit on chain epoch starts); a guard, not a red.
  test('a CLI snapshot of a lagging vault read signs the chain epoch after reload', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {
        'dest': book.dest,
        'currentEpoch': 0,
        'epochStartMs': now,
        'chainEpoch': 1,
        'chainEpochStartMs': now + kReserveEpochMs,
      });
    final back = ShearReserve()..applyLocalSnapshot(cliPortalSnapshot(reserve, book.dest, now, claimDue: null));
    expect(back.lockClockAt(now + kReserveEpochMs)?.epoch, 1);
    expect(back.lockClockAt(now + kReserveEpochMs)?.unlockAtMs, now + 2 * kReserveEpochMs);
  });

  // WH round 10 P3-2: a later read from a node that lags never moves the
  // chain epoch back (a lock would sign it and consensus refuse lock_unlock).
  test('a later read never moves the chain epoch backwards', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'chainEpoch': 1, 'chainEpochStartMs': now + kReserveEpochMs})
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'chainEpoch': 0, 'chainEpochStartMs': now});
    expect(reserve.chainEpoch, 1);
    expect(reserve.lockClockAt(now + kReserveEpochMs)?.epoch, 1);
  });

  // WH round 10 P3-3: consensus counts the chain epoch from the clock at the
  // lock (lockUnlockOf(state, nowMs)); a read from before an epoch boundary
  // must not sign the epoch that has ended.
  test('the lock clock moves on with time from the last read', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'chainEpoch': 0, 'chainEpochStartMs': now});
    final later = reserve.lockClockAt(now + kReserveEpochMs + kReserveEpochMs ~/ 2)!;
    expect(later.epoch, 1);
    expect(later.startMs, now + kReserveEpochMs);
    expect(later.unlockAtMs, now + 2 * kReserveEpochMs);
    expect(reserve.lockClockAt(now + 10)!.epoch, 0, reason: 'inside the epoch: unchanged');
    // WH r11 P3-3: the boundary instant is the next epoch, as consensus floors it.
    expect(reserve.lockClockAt(now + kReserveEpochMs)!.epoch, 1);
    expect(reserve.lockClockAt(now + kReserveEpochMs - 1)!.epoch, 0);
  });

  // WH r12 P2-1: a local join moves the vault clock to the local
  // time, off the chain's epoch grid; rolled forward it would sign an epoch
  // consensus refuses. Only a clock a node read named is signed, and a moved
  // clock is not saved as a read.
  test('a vault clock moved by a local join is not signed and not saved as read', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 1, 'epochStartMs': now, 'bonusEnacted': true});
    expect(reserve.lockClockAt(now)?.epoch, 1, reason: 'control: a read clock is signed');
    expect(reserve.deposit(dest: book.dest, nanos: 4 * kUnitsPerShe, nowMs: now + 1000), isNull);
    expect(reserve.currentEpoch, 2, reason: 'control: the local join stepped the epoch');
    expect(reserve.lockClockAt(now + 2000), isNull, reason: 'an off-grid local clock waits for a read');
    expect(cliPortalSnapshot(reserve, book.dest, now + 2000, claimDue: null).containsKey('currentEpoch'), isFalse);
  });

  // WH r13 P3-W13-1: a local join moves the clock locally; a full node read
  // puts it back on the grid and it is signed again. (r9 T6: the wallet has
  // no roll, so the local join is the clock mover here.)
  test('a local join marks the clock moved and a full read clears it', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 1, 'epochStartMs': now, 'bonusEnacted': true});
    expect(reserve.clockMovedLocally, isFalse, reason: 'control: a read clock');
    expect(reserve.deposit(dest: book.dest, nanos: 4 * kUnitsPerShe, nowMs: now + kReserveEpochMs + 5), isNull, reason: 'control: the join runs');
    expect(reserve.clockMovedLocally, isTrue);
    expect(reserve.lockClockAt(now + kReserveEpochMs + 10), isNull);
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 2, 'epochStartMs': now + kReserveEpochMs});
    expect(reserve.clockMovedLocally, isFalse);
    expect(reserve.lockClockAt(now + kReserveEpochMs + 10)?.epoch, 2);
  });

  // WH r14 P3-W14-1: after a local join steps the epoch the node may still
  // read the previous epoch; that lower epoch must not rewind the wallet and
  // end the epoch again. Only the same epoch's on-grid start replaces a
  // locally moved clock. (r9 T6: the wallet has no roll, so the local join
  // is the clock mover here.)
  test('a read naming a lower epoch does not rewind a locally moved clock', () {
    final book = _book();
    final reserve = ShearReserve()
      ..applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 1, 'epochStartMs': now, 'bonusEnacted': true});
    expect(reserve.deposit(dest: book.dest, nanos: 4 * kUnitsPerShe, nowMs: now + kReserveEpochMs + 5), isNull, reason: 'control: the join runs');
    expect(reserve.currentEpoch, 2);
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 1, 'epochStartMs': now});
    expect(reserve.currentEpoch, 2, reason: 'the node read lags the join: no rewind');
    expect(reserve.epochIsOver(now + kReserveEpochMs + 10), isFalse, reason: 'the epoch is not ended again');
  });

  // WH r11 P2-2: both lock paths sign the clock at the lock's own time.
  test('the lock paths pass the current time to lockClockAt', () {
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    final res = File('lib/shear_reserve.dart').readAsStringSync();
    expect(cli.contains('reserve.lockClockAt(now)'), isTrue);
    expect(cli.contains('final now = DateTime.now().millisecondsSinceEpoch;'), isTrue);
    expect(res.contains('reserve.lockClockAt(DateTime.now().millisecondsSinceEpoch)'), isTrue);
  });

  test('a later read never moves a known epoch backwards to 0', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'currentEpoch': 1,
      'epochStartMs': now,
    });
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'currentEpoch': 0,
      'epochStartMs': now - kReserveEpochMs,
    });
    expect(reserve.currentEpoch, 1);
    expect(reserve.epochStartMs, now);
  });

  test('a book-only lock in a known epoch 0 is not refused as unknown', () async {
    final posts = <Map<String, dynamic>>[];
    final pool = _PostPool(posts);
    addTearDown(pool.close);
    final book = _book(pool);
    expect(book.ledger.noteGenesisHeader(testGenesisHeaderHex()), isTrue);
    Object? thrown;
    try {
      await book.ledger.send(
        from: book.dest,
        to: book.dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        programId: kReserveProgram,
        local: true,
        spendSeed: book.ledger.spendSeed,
        restFrame: book.frame,
        paymentCode: book.code,
        currentEpoch: 0,
        epochStartMs: now,
      );
    } catch (e) {
      thrown = e;
    }
    // The book holds no coins, so the send must stop, and only later than
    // the epoch check: a StateError that is not the unknown-epoch refusal.
    expect(thrown, isA<StateError>(), reason: 'an unfunded lock cannot succeed');
    expect((thrown as StateError).message, isNot(kErrLockEpochUnknown));
    for (final p in posts) {
      expect(p['lockEpoch'], 0, reason: 'anything posted names epoch 0');
    }
  });

  // WH round 8 P1: the CLI saves its reserve in the session and reloads it as
  // a read; an epoch it never read must not come back as a known epoch 0.
  test('a snapshot of a clock-only reserve does not come back as a known epoch 0', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'joined': true,
      'epochStartMs': now,
    });
    expect(reserve.epochKnown, isFalse, reason: 'control: a clock alone is not known');
    final back = ShearReserve()..applyLocalSnapshot(cliPortalSnapshot(reserve, book.dest, now, claimDue: null));
    expect(back.epochKnown, isFalse, reason: 'the saved copy stays unknown');
    expect(back.publicView(now)['currentEpoch'], 'pending');
  });

  test('a snapshot of a known epoch 0 comes back as a known epoch 0', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'joined': true,
      'currentEpoch': 0,
      'epochStartMs': now,
    });
    final back = ShearReserve()..applyLocalSnapshot(cliPortalSnapshot(reserve, book.dest, now, claimDue: null));
    expect(back.epochKnown, isTrue);
    expect(back.currentEpoch, 0);
  });

  // WH round 8 P3: the partial-read guards, each killed by its own case.
  test('a zeroed read leaves nothing that a later clock alone turns into a known epoch', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 0, 'epochStartMs': 0});
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'epochStartMs': now});
    expect(reserve.epochKnown, isFalse);
  });

  test('a clock alone never moves a known epoch clock backwards', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 1, 'epochStartMs': now});
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'epochStartMs': now - 1000});
    expect(reserve.epochStartMs, now);
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'epochStartMs': now + kReserveEpochMs});
    expect(reserve.epochStartMs, now + kReserveEpochMs, reason: 'forwards is taken');
  });

  // VS round 8 P3-2: a stale full read of the same epoch must not pull its
  // clock back (that would end the epoch early and open a roll or withdraw).
  test('a full read of the same epoch never moves its clock backwards', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 0, 'epochStartMs': now});
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 0, 'epochStartMs': now - kReserveEpochMs});
    expect(reserve.epochStartMs, now);
    expect(reserve.epochIsOver(now + 1), isFalse, reason: 'the stale clock does not end epoch 0');
  });

  test('an index alone never moves a known epoch backwards, and forwards is taken', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 2, 'epochStartMs': now});
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 1});
    expect(reserve.currentEpoch, 2);
    reserve.applyRemotePortal(book.dest, {'dest': book.dest, 'currentEpoch': 3});
    expect(reserve.currentEpoch, 3);
  });

  test('json rewards are null while the epoch is unknown', () {
    final book = _book();
    final reserve = ShearReserve();
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'staked': kPiSheNanos,
      'claimable': 5000000000,
    });
    final body = reserveRewardsBody(reserve, book.dest, 1700000000000, claimDue: null);
    expect(body['accrued'], isNull);
    expect(body['projected'], isNull);
    // W4: no claimable figure; the due claim is the chain plan's, not the epoch's.
    expect(body.containsKey('claimable'), isFalse);
    expect(body['elapsedMs'], isNull);
    reserve.applyRemotePortal(book.dest, {
      'dest': book.dest,
      'currentEpoch': 1,
      'epochStartMs': 1,
      'accrued': 1000,
    });
    final known = reserveRewardsBody(reserve, book.dest, 1, claimDue: 1);
    // r46f (C-519): no ledger named, so no figure; never the node's 1000.
    expect(known['accrued'], isNull);
    expect(known['claimDue'], 1);
  });
}

class _Book {
  _Book(this.ledger, this.frame, this.code, this.dest);
  final ShearLedger ledger;
  final String frame;
  final String code;
  final String dest;
}

_Book _book([ShearPoolClient? pool]) {
  final id = createIdentity();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  ledger.noteLiveHeight(40);
  ledger.settleTo(40);
  // R01c: this book stands for a wallet whose scan reached the tip.
  ledger.scanToTip();
  return _Book(ledger, id.address, id.paymentCode, dest);
}

void _openClock(ShearLedger ledger, {required int tip, required int timeMs}) {
  final header = Uint8List(128);
  header[0] = 1;
  var ts = timeMs;
  for (var i = 0; i < 8; i++) {
    header[100 + i] = ts & 0xff;
    ts >>= 8;
  }
  ledger.applyTipHeader(header, sealedHeight: tip);
  ledger.settleTo(tip);
}

/// The sealed spend triple the note law reads. Not a stand-in for the ledger.
Map<String, dynamic> _coin(
  String dest, {
  required int nanos,
  required int height,
  int salt = 1,
}) {
  return {
    'address': dest,
    'dest': dest,
    'kind': 'pot',
    'commit': Uint8List.fromList(List<int>.filled(32, salt)),
    'noteCommit': Uint8List.fromList(List<int>.filled(32, salt + 1)),
    'r': Uint8List.fromList(List<int>.filled(32, salt + 2)),
    'nanos': nanos,
    'height': height,
    'verified': true,
    'spent': false,
  };
}

/// A Vault lock the wallet cannot place in an epoch: the epoch field is absent.
Map<String, dynamic> _vaultLock(
  String dest, {
  required int height,
  required int unlockAt,
}) {
  return {
    ..._coin(dest, nanos: kPiSheNanos, height: height, salt: 9),
    'kind': 'lock',
    'unlockAtMs': unlockAt,
    'portalId': 'ab' * 32,
    'lockIndex': 0,
    'vaultLock': true,
    'amount': kPiSheNanos,
  };
}

class _PostPool extends ShearPoolClient {
  _PostPool(this.posts)
    : super(
        baseUrl: 'http://127.0.0.1:9',
        http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
      );

  final List<Map<String, dynamic>> posts;

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    return {'ok': true};
  }
}
