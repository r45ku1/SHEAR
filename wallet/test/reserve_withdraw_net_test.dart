import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show spendableFigureText;
import 'package:shear_wallet/shear_ctf.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

/// The shipped lock-row replay is ShearReserve._replayLockPrincipal,
/// wallet/lib/shear_reserve.dart:1864. Spendable is the continuum bind
/// (spendableOwned, main.dart continuum-spendable). A send can use
/// plannerSelectableNanos. Neither read is an advisory balance.
void main() {
  test('lock then withdraw: replay leaves Spendable equal to what a send can use', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    _replay(book, stake, staleStake: false);

    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shownShe = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=live spendableNanos=$shown sendableNanos=$sendable '
      'spendableShe=$shownShe replay=wallet/lib/shear_reserve.dart:1864',
    );
    final freed = afterLock + BigInt.from(stake);
    expect(shown, sendable, reason: 'replay wallet/lib/shear_reserve.dart:1864');
    expect(sendable, freed);
    expect(shownShe, freed);
  });

  test('a remote stake that still names the lock does not beat the withdraw row', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    _replay(book, stake, staleStake: true);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shownShe = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=stale spendableNanos=$shown sendableNanos=$sendable '
      'spendableShe=$shownShe replay=wallet/lib/shear_reserve.dart:1864',
    );
    final freed = afterLock + BigInt.from(stake);
    expect(shown, sendable, reason: 'replay wallet/lib/shear_reserve.dart:1864');
    expect(sendable, freed);
    expect(shownShe, freed);
  });

  test('restart restores saved lock and withdraw rows and Spendable is not short', () {
    const stake = kUnitsPerShe;
    final source = _book();
    final afterLock = _holdLock(source, stake);
    final savedNotes = source.ledger.exportNotesForSession();
    final lock = _lockTx(source, stake);
    final withdraw = _withdrawTx(stake);
    source.ledger.mergeChainTx(lock);
    source.ledger.mergeChainTx(withdraw);

    final fresh = ShearLedger()..bindIdentity(source.id);
    applyUserArchive(fresh, {
      'txs': [lock.toJson(), withdraw.toJson()],
      'sealedHeight': 16,
    });
    fresh.restoreSealedTip(16);
    fresh.settleTo(16);
    fresh.restoreSessionNotes(
      savedNotes,
      covered: 16,
      paymentCode: source.id.paymentCode,
    );
    final reserve = ShearReserve();
    reserve.installRemembered(fresh, {
      'dest': source.vault,
      'staked': 0,
      'idle': 0,
      'locks': _rows(source, stake),
    });
    final home = fresh.homeDest(source.id.address, paymentCode: source.id.paymentCode);
    final shownShe = fresh.spendableOwnedNanos(
      source.id.address,
      paymentCode: source.id.paymentCode,
    );
    final shown = fresh.displayedSpendableNanos(
      source.id.address,
      paymentCode: source.id.paymentCode,
    );
    final sendable = fresh.plannerAtTip(
      source.id.address,
      paymentCode: source.id.paymentCode,
    );
    final figure = spendableFigureText(
      sourceBlocked: false,
      ready: true,
      spendNanos: shownShe,
    );
    final sendFigure = spendableFigureText(
      sourceBlocked: false,
      ready: true,
      spendNanos: sendable,
    );
    // ignore: avoid_print
    print(
      'R111 case=restart spendableNanos=$shown sendableNanos=$sendable '
      'spendableShe=$shownShe figure=$figure replay=wallet/lib/shear_reserve.dart:1864',
    );
    final freed = afterLock + BigInt.from(stake);
    expect(figure, sendFigure, reason: 'replay wallet/lib/shear_reserve.dart:1864');
    expect(shown, sendable);
    expect(sendable, freed);
    expect(fresh.usableSpendableNanos(home), freed);
  });

  test('reorg bounce then replay does not keep the withdrawn stake off Spendable', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    final lock = _lockTx(book, stake, height: 4);
    book.ledger.mergeChainTx(lock);
    book.ledger.mergeChainTx(_withdrawTx(stake, height: 5));
    book.ledger.bounceHeights([4]);
    _replay(book, stake, staleStake: false);

    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shownShe = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=reorg spendableNanos=$shown sendableNanos=$sendable '
      'spendableShe=$shownShe replay=wallet/lib/shear_reserve.dart:1864',
    );
    final freed = afterLock + BigInt.from(stake);
    expect(shown, sendable, reason: 'replay wallet/lib/shear_reserve.dart:1864');
    expect(sendable, freed);
    expect(shownShe, freed);
  });

  test('a remote stake with no withdraw row stays held off Spendable', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': stake,
      'idle': 0,
      'locks': [
        {
          'id': 'lock-1',
          'kind': 'lock',
          'dest': book.vault,
          'portalId': portalIdFromDest(book.vault),
          'nanos': stake,
        },
      ],
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=keep spendableNanos=$shown sendableNanos=$sendable '
      'replay=wallet/lib/shear_reserve.dart:1864',
    );
    expect(shown, sendable);
    expect(
      book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode),
      afterLock,
    );
  });

  test('a partial withdraw leaves the remainder held', () {
    const stake = kUnitsPerShe;
    final half = _book();
    final afterLock = _holdLock(half, stake);
    half.reserve.applyRemotePortal(half.vault, {
      'dest': half.vault,
      'staked': stake,
      'idle': 0,
      'locks': [
        {
          'id': 'lock-1',
          'kind': 'lock',
          'dest': half.vault,
          'portalId': portalIdFromDest(half.vault),
          'nanos': stake,
        },
        {'id': 'wd-half', 'kind': 'withdraw', 'nanos': stake ~/ 2},
      ],
    });
    half.ledger.setReserveHeldNanos(half.vault, half.reserve.portal(half.vault).nanos);
    final full = _book();
    _holdLock(full, stake);
    _replay(full, stake, staleStake: true);
    final halfShown = half.ledger.displayedSpendableNanos(
      half.id.address,
      paymentCode: half.id.paymentCode,
    );
    final halfSend = half.ledger.plannerAtTip(
      half.id.address,
      paymentCode: half.id.paymentCode,
    );
    final fullShown = full.ledger.displayedSpendableNanos(
      full.id.address,
      paymentCode: full.id.paymentCode,
    );
    final fullSend = full.ledger.plannerAtTip(
      full.id.address,
      paymentCode: full.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=partial halfNanos=$halfShown fullNanos=$fullShown '
      'replay=wallet/lib/shear_reserve.dart:1864',
    );
    expect(halfShown, halfSend);
    expect(fullShown, fullSend);
    expect(fullShown - halfShown, BigInt.from(stake ~/ 2));
    expect(halfShown > afterLock, isTrue);
  });

  test('a withdraw with no sealed payout does not invent coins', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final before = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    _holdLock(book, stake);
    _replay(book, stake, staleStake: false);
    final after = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=nopaint beforeShe=$before afterShe=$after '
      'spendableNanos=$shown sendableNanos=$sendable',
    );
    expect(shown, sendable);
    expect(after, before);
    expect(
      spendableFigureText(sourceBlocked: false, ready: true, spendNanos: after),
      spendableFigureText(
        sourceBlocked: false,
        ready: true,
        spendNanos: sendable,
      ),
    );
  });

  test('a bare lock row does not add a second principal', () {
    const stake = kUnitsPerShe;
    final one = _book();
    one.reserve.applyRemotePortal(one.vault, {
      'dest': one.vault,
      'staked': 0,
      'idle': 0,
      'locks': [
        {
          'id': 'lock-1',
          'kind': 'lock',
          'dest': one.vault,
          'portalId': portalIdFromDest(one.vault),
          'nanos': stake,
        },
      ],
    });
    one.ledger.setReserveHeldNanos(one.vault, one.reserve.portal(one.vault).nanos);
    final extra = _book();
    extra.reserve.applyRemotePortal(extra.vault, {
      'dest': extra.vault,
      'staked': 0,
      'idle': 0,
      'locks': [
        {
          'id': 'lock-1',
          'kind': 'lock',
          'dest': extra.vault,
          'portalId': portalIdFromDest(extra.vault),
          'nanos': stake,
        },
        {'id': 'bare-lock', 'kind': 'lock', 'nanos': stake},
      ],
    });
    extra.ledger.setReserveHeldNanos(
      extra.vault,
      extra.reserve.portal(extra.vault).nanos,
    );
    final a = one.ledger.spendableOwnedNanos(one.id.address, paymentCode: one.id.paymentCode);
    final b = extra.ledger.spendableOwnedNanos(
      extra.id.address,
      paymentCode: extra.id.paymentCode,
    );
    // ignore: avoid_print
    print('R111 case=barelock spendableShe=$a otherShe=$b');
    expect(a, b);
    expect(
      one.ledger.displayedSpendableNanos(one.id.address, paymentCode: one.id.paymentCode),
      one.ledger.plannerAtTip(one.id.address, paymentCode: one.id.paymentCode),
    );
  });

  test('a bounced lock that confirms again is held off Spendable', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.ledger.mergeChainTx(_lockTx(book, stake, height: 4));
    book.ledger.bounceHeights([4]);
    final released = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // W3: a history bounce never writes the hold (only the vault read does).
    expect(released, afterLock);
    book.ledger.settleTo(16);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=reconfirm spendableNanos=$shown sendableNanos=$sendable '
      'releasedShe=$released replay=wallet/lib/shear_ledger.dart:10442',
    );
    expect(shown, sendable);
    expect(
      book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode),
      afterLock,
      reason: 'settleTo reconfirmed the lock and left the old stake off the hold',
    );
  });

  test('W3: a bounced lock or withdraw row does not change Spendable; history never writes the hold', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    BigInt shown() => book.ledger.displayedSpendableNanos(book.id.address, paymentCode: book.id.paymentCode);
    BigInt sendable() => book.ledger.plannerAtTip(book.id.address, paymentCode: book.id.paymentCode);
    BigInt spend() => book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode);
    book.ledger.mergeChainTx(_lockTx(book, stake, height: 4));
    book.ledger.bounceHeights([4]);
    expect(shown(), sendable());
    expect(spend(), afterLock, reason: 'the stake is still locked: a history bounce does not free it');
    // A confirmed withdraw row larger than the lock, then a bounce at its height.
    book.ledger.mergeChainTx(_withdrawTx(stake + stake ~/ 20, height: 5, to: book.vault));
    book.ledger.settleTo(16);
    book.ledger.bounceHeights([5]);
    expect(shown(), sendable());
    expect(spend(), afterLock, reason: 'only the vault read writes the hold');
  });


  test('the book collector feeds an empty-to withdraw into the replay', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.ledger.mergeChainTx(_lockTx(book, stake));
    book.ledger.mergeChainTx(_withdrawTx(stake, to: book.vault));
    final rows = reserveLockRowsOf(book.ledger, book.vault);
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': stake,
      'idle': 0,
      'locks': rows,
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=collector spendableNanos=$shown sendableNanos=$sendable '
      'rows=${rows.length}',
    );
    final freed = afterLock + BigInt.from(stake);
    expect(shown, sendable);
    expect(sendable, freed);
  });

  test('a withdraw with no lock row leaves a newer remote principal held', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final remote = stake * 2;
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': remote,
      'idle': 0,
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final held = book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode);
    final heldSend = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': remote,
      'idle': 0,
      'locks': [
        {'id': 'wd-only', 'kind': 'withdraw', 'nanos': stake},
      ],
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=lone spendableNanos=$shown sendableNanos=$sendable '
      'heldNanos=$heldSend portal=${book.reserve.portal(book.vault).nanos}',
    );
    expect(shown, sendable);
    expect(sendable, heldSend, reason: 'a lone withdraw is not a stale lock row');
    expect(
      book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode),
      held,
      reason: 'a lone withdraw dropped a remote principal that has no lock row',
    );
  });

  test('an empty-to withdraw is not taken off a second lock dest', () {
    const one = kUnitsPerShe;
    const two = 2 * kUnitsPerShe;
    final book = _book();
    final otherId = createIdentity();
    final other = vaultDest(otherId.address, viewKey: otherId.viewKey);
    expect(other, isNotNull);
    final home = book.ledger.homeDest(book.id.address, paymentCode: book.id.paymentCode);
    book.ledger.mergeChainTx(ShearTx(
      id: 'lock-a',
      from: home,
      to: book.vault,
      units: BigInt.from(one),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    book.ledger.mergeChainTx(ShearTx(
      id: 'lock-b',
      from: home,
      to: other!,
      units: BigInt.from(two),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    book.ledger.setReserveHeldNanos(book.vault, one);
    book.ledger.setReserveHeldNanos(other!, two);
    final before = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.ledger.mergeChainTx(_withdrawTx(one, height: 5));
    final rowsB = reserveLockRowsOf(book.ledger, other);
    book.ledger.bounceHeights([5]);
    book.ledger.settleTo(16);
    final after = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=fanout spendableNanos=$shown sendableNanos=$after '
      'beforeNanos=$before rowsB=${rowsB.length}',
    );
    expect(rowsB.where((r) => r['kind'] == 'withdraw'), isEmpty);
    expect(shown, after);
    expect(after, before, reason: 'an empty-to withdraw was subtracted from the other lock');
  });

  test('bouncing an empty-to withdraw does not clear a hold that has no lock row', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.ledger.mergeChainTx(_withdrawTx(stake, height: 5));
    final held = book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode);
    final heldSend = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.ledger.bounceHeights([5]);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print('R111 case=unnamed spendableNanos=$shown sendableNanos=$sendable heldNanos=$heldSend');
    expect(shown, sendable);
    expect(sendable, heldSend);
    expect(
      book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode),
      held,
      reason: 'bounce cleared a hold the empty-to withdraw does not name',
    );
    expect(held, afterLock);
  });

  test('a reconfirmed lock whose to is a rest frame is held on its pay key', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final home = book.ledger.homeDest(book.id.address, paymentCode: book.id.paymentCode);
    expect(book.ledger.payKey(book.id.address), home);
    expect(book.ledger.payKey(book.id.address), isNot(book.id.address));
    book.ledger.setReserveHeldNanos(home, stake);
    final afterLock = book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode);
    book.ledger.mergeChainTx(ShearTx(
      id: 'lock-rest',
      from: home,
      to: book.id.address,
      units: BigInt.from(stake),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    book.ledger.bounceHeights([4]);
    final released = book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode);
    // W3: a history bounce never writes the hold (only the vault read does).
    expect(released, afterLock);
    book.ledger.settleTo(16);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=paykey spendableNanos=$shown sendableNanos=$sendable releasedShe=$released',
    );
    expect(shown, sendable);
    expect(
      book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode),
      afterLock,
      reason: 'settleTo reconfirmed the rest-frame lock and left it off the hold',
    );
  });

  test('a height-less withdraw is not incoming coins on top of Spendable', () {
    final book = _book();
    final opened = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    expect(
      book.ledger.unconfirmedIncomingNanos(book.id.address, paymentCode: book.id.paymentCode),
      BigInt.zero,
    );
    book.ledger.mergeChainTx(ShearTx(
      id: 'wd-open',
      from: '',
      to: '',
      units: she('1'),
      kind: 'withdraw',
    ));
    final incoming = book.ledger.unconfirmedIncomingNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print('R111 case=incoming incomingShe=$incoming spendableNanos=$shown openedNanos=$opened');
    expect(incoming, BigInt.zero, reason: 'the withdraw row was added to Unconfirmed');
    expect(shown, opened);
  });

  test('a lock notice does not put a withdrawn stake back', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.reserve.portal(book.vault).staked = stake;
    book.reserve.applyRemotePortal(
      book.vault,
      {
        'dest': book.vault,
        'staked': stake,
        'idle': 0,
        'locks': _rows(book, stake),
      },
      lockNotice: true,
    );
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=notice spendableNanos=$shown sendableNanos=$sendable '
      'portal=${book.reserve.portal(book.vault).nanos}',
    );
    final freed = afterLock + BigInt.from(stake);
    expect(shown, sendable);
    expect(book.reserve.portal(book.vault).nanos, 0);
    expect(sendable, freed, reason: 'the lock notice put the pre-withdraw stake back');
  });

  test('a lock notice keeps a stake the pool read has not caught', () {
    const stake = kUnitsPerShe;
    final book = _book();
    book.reserve.portal(book.vault).staked = stake;
    book.reserve.applyRemotePortal(
      book.vault,
      {
        'dest': book.vault,
        'staked': 0,
        'idle': 0,
      },
      lockNotice: true,
    );
    expect(book.reserve.portal(book.vault).nanos, stake);
  });

  test('R4 (X1 class): after a partial withdraw the first figure is what a send can use, the figure after the vault read', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    // 4 SHE of free notes and this wallet's two vault lock notes of pi (two
    // leaves). A vault lock note is out of the send pool already.
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    final leafA = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    final leafB = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    for (final n in [free, leafA, leafB]) {
      ledger.rememberNote(n);
      pool.addLive(n, height);
    }
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    final reserve = ShearReserve()
      ..epochRead = true
      ..currentEpoch = 1
      ..epochStartMs = 1700000000000;
    reserve.portal(vault).staked = kPiSheNanos * 2;
    ledger.clearSnapshotStakeHold(vault);
    final opened = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    // The post takes one matured leaf; the other stays locked.
    final beforeNanos = reserve.portal(vault).nanos;
    // r9 T8: the posted-withdraw settle, as _postPortalWithdraw runs it.
    reserve.settlePostedWithdraw(dest: vault, nowMs: reserve.epochStartMs + kReserveEpochMs);
    expect(reserve.portal(vault).nanos, 0);
    leafA['spent'] = true;
    bindPostedWithdrawHold(ledger, reserve, vault, beforeNanos: beforeNanos, postedNanos: kPiSheNanos);
    final first = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final firstPlan = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    expect(reserve.portal(vault).nanos, kPiSheNanos, reason: 'the other leaf stays locked');
    expect(firstPlan, first, reason: 'what a send can use is the figure');
    // The GUI vault read (main.dart _syncVaults) clears the snapshot hold.
    ledger.clearSnapshotStakeHold(vault);
    final read = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print('R4W case=partial opened=$opened first=$first read=$read');
    expect(first, read, reason: 'the first figure after a partial withdraw is the figure after the vault read');
    expect(ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode), first);
    expect(first, opened, reason: 'the locked leaf is a vault lock note, already out of the send pool: not held twice');
  });

  test('one matured leaf stays locked when the other leaf is withdrawn', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final openedNanos = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final opened = ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve()
      ..epochRead = true
      ..currentEpoch = 1
      ..epochStartMs = 1700000000000;
    final leaf = kPiSheNanos;
    reserve.portal(vault!).staked = leaf * 2;
    ledger.setReserveHeldNanos(vault, leaf * 2);
    final afterLock = ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    final beforeNanos = reserve.portal(vault).nanos;
    // r9 T8: the posted-withdraw settle, as _postPortalWithdraw runs it.
    reserve.settlePostedWithdraw(dest: vault, nowMs: reserve.epochStartMs + kReserveEpochMs);
    expect(reserve.portal(vault).nanos, 0);
    bindPostedWithdrawHold(
      ledger,
      reserve,
      vault,
      beforeNanos: beforeNanos,
      postedNanos: leaf,
    );
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final shownShe = ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=partialpost spendableNanos=$shown sendableNanos=$sendable '
      'spendableShe=$shownShe portal=${reserve.portal(vault).nanos}',
    );
    expect(shown, sendable);
    expect(reserve.portal(vault).nanos, leaf, reason: 'the unmatured leaf was cleared');
    expect(sendable, openedNanos - BigInt.from(leaf));
  });

  test('a posted withdraw releases the lock debit and keeps the levy', () async {
    final sealed = SealedBook.fund([5 * kUnitsPerShe]);
    final id = sealed.id;
    final ledger = sealed.ledger;
    final from = sealed.from;
    final openedNanos = ledger.plannerAtTip(
      id.address,
      paymentCode: id.paymentCode,
    );
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    const t0 = 1700000000000;
    final reserve = ShearReserve();
    reserve.applyRemotePortal(vault!, {
      'epochStartMs': t0,
      'currentEpoch': 1,
    });
    expect(
      reserve.deposit(dest: vault, nanos: kPiSheNanos, nowMs: t0, payout: from),
      isNull,
    );
    await ledger.send(
      from: from,
      to: vault,
      nanos: BigInt.from(kPiSheNanos),
      local: true,
      kind: 'lock',
      programId: kReserveProgram,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      spendSeed: sealed.seed,
      currentEpoch: reserve.currentEpoch,
    );
    final afterLockNanos = ledger.plannerAtTip(
      id.address,
      paymentCode: id.paymentCode,
    );
    expect(
      afterLockNanos < openedNanos,
      isTrue,
      reason: 'the lock debit did not hold the stake',
    );
    final beforeNanos = reserve.portal(vault).nanos;
    // r9 T8: the posted-withdraw settle, as _postPortalWithdraw runs it.
    reserve.settlePostedWithdraw(dest: vault, nowMs: t0 + kReserveEpochMs);
    expect(reserve.portal(vault).nanos, 0);
    bindPostedWithdrawHold(
      ledger,
      reserve,
      vault,
      beforeNanos: beforeNanos,
      postedNanos: beforeNanos,
    );
    final shown = ledger.displayedSpendableNanos(
      id.address,
      paymentCode: id.paymentCode,
    );
    final sendable = ledger.plannerAtTip(
      id.address,
      paymentCode: id.paymentCode,
    );
    final shownShe = ledger.spendableOwnedNanos(
      id.address,
      paymentCode: id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=debit spendableNanos=$shown sendableNanos=$sendable '
      'spendableShe=$shownShe afterLockNanos=$afterLockNanos '
      'openedNanos=$openedNanos',
    );
    expect(shown, sendable);
    expect(
      sendable - afterLockNanos,
      BigInt.from(beforeNanos),
      reason: 'the withdrawn stake is still a lock debit',
    );
    expect(
      sendable < openedNanos,
      isTrue,
      reason: 'the levy came back into Spendable',
    );
    expect(
      spendableFigureText(sourceBlocked: false, ready: true, spendNanos: shownShe),
      contains('SHE'),
    );
  });

  test('a withdraw row does not subtract the arrival stub from the other leaf', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final opened = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    final leaf = kPiSheNanos;
    const stub = 1000;
    ShearTx lock(String txId) => ShearTx(
          id: txId,
          from: '',
          to: vault!,
          units: BigInt.from(leaf),
          kind: 'lock',
          height: 4,
          confirmed: true,
        );
    ledger.mergeChainTx(lock('lock-a'));
    ledger.mergeChainTx(lock('lock-b'));
    ledger.mergeChainTx(ShearTx(
      id: 'wd-stub',
      from: '',
      to: vault!,
      units: BigInt.from(reserveWithdrawBookNanos(leaf, stub)),
      kind: 'withdraw',
      height: 5,
      confirmed: true,
    ));
    reserve.applyRemotePortal(vault, {
      'dest': vault,
      'staked': leaf,
      'idle': 0,
      'locks': reserveLockRowsOf(ledger, vault),
    });
    final portal = reserve.portal(vault).nanos;
    ledger.setReserveHeldNanos(vault, portal);
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=stub portal=$portal spendableNanos=$shown sendableNanos=$sendable openedNanos=$opened',
    );
    expect(shown, sendable);
    expect(portal, leaf, reason: 'the arrival stub came off the leaf that stays locked');
    expect(sendable, opened - BigInt.from(leaf));
  });

  test('bouncing a vault withdraw with no lock row keeps the hold', () {
    const stake = kUnitsPerShe;
    final book = _book();
    book.ledger.setReserveHeldNanos(book.vault, stake);
    final held = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.ledger.mergeChainTx(_withdrawTx(stake, height: 5, to: book.vault));
    book.ledger.bounceHeights([5]);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=bounce-nolock spendableNanos=$shown sendableNanos=$sendable heldNanos=$held',
    );
    expect(shown, sendable);
    expect(sendable, held, reason: 'a withdraw with no lock row cleared the hold');
  });

  test('a bounced withdraw does not erase a confirmed lock', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final opened = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.ledger.mergeChainTx(_lockTx(book, stake, height: 4));
    book.ledger.mergeChainTx(_withdrawTx(stake, height: 5, to: book.vault));
    book.ledger.bounceHeights([5]);
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': stake,
      'idle': 0,
      'locks': reserveLockRowsOf(book.ledger, book.vault),
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=bounce-wd portal=${book.reserve.portal(book.vault).nanos} '
      'spendableNanos=$shown sendableNanos=$sendable openedNanos=$opened',
    );
    expect(shown, sendable);
    expect(book.reserve.portal(book.vault).nanos, stake);
    expect(sendable, opened - BigInt.from(stake));
  });

  test('a height-less withdraw stays netted when its lock bounces', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.ledger.mergeChainTx(_lockTx(book, stake, height: 4));
    book.ledger.mergeChainTx(ShearTx(
      id: 'wd-local',
      from: '',
      to: book.vault,
      units: BigInt.from(stake),
      kind: 'withdraw',
    ));
    book.ledger.setReserveHeldNanos(book.vault, 0);
    final released = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final held = afterLock;
    book.ledger.bounceHeights([4]);
    book.ledger.settleTo(16);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final wd = book.ledger.transactions.where((t) => t.id == 'wd-local').single;
    // ignore: avoid_print
    print(
      'R111 case=heightless spendableNanos=$shown sendableNanos=$sendable '
      'releasedNanos=$released heldNanos=$held afterLockShe=$afterLock '
      'withdrawConfirmed=${wd.confirmed}',
    );
    expect(wd.confirmed, isTrue);
    expect(shown, sendable);
    expect(released > held, isTrue);
    expect(sendable, released);
  });

  test('a posted withdraw nets a mined lock when the remote stake is stale (S111-2)', () {
    const stake = kUnitsPerShe;
    final book = _book();
    final afterLock = _holdLock(book, stake);
    book.ledger.mergeChainTx(_lockTx(book, stake, height: 4));
    book.ledger.mergeChainTx(ShearTx(
      id: 'wd-unmined',
      from: '',
      to: book.vault,
      units: BigInt.from(stake),
      kind: 'withdraw',
    ));
    book.ledger.setReserveHeldNanos(book.vault, 0);
    final unheld = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final rows = reserveLockRowsOf(book.ledger, book.vault);
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': stake,
      'idle': 0,
      'locks': rows,
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final held = afterLock;
    // ignore: avoid_print
    print(
      'R111 case=s111-2 portal=${book.reserve.portal(book.vault).nanos} '
      'rows=${rows.length} spendableNanos=$shown sendableNanos=$sendable '
      'unheldNanos=$unheld heldNanos=$held collector=wallet/lib/shear_reserve.dart:1579',
    );
    expect(rows.any((row) => row['id'] == 'wd-unmined'), isTrue);
    expect(shown, sendable);
    expect(book.reserve.portal(book.vault).nanos, 0);
    expect(unheld > held, isTrue);
    expect(sendable, unheld, reason: 'a posted withdraw nets the mined lock');
  });

  test('a stale stake does not put a withdrawn unmined lock back (S111-3)', () async {
    final sealed = SealedBook.fund([5 * kUnitsPerShe]);
    final id = sealed.id;
    final ledger = sealed.ledger;
    final from = sealed.from;
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    const t0 = 1700000000000;
    final reserve = ShearReserve();
    reserve.applyRemotePortal(vault!, {
      'epochStartMs': t0,
      'currentEpoch': 1,
    });
    expect(
      reserve.deposit(dest: vault, nanos: kPiSheNanos, nowMs: t0, payout: from),
      isNull,
    );
    await ledger.send(
      from: from,
      to: vault,
      nanos: BigInt.from(kPiSheNanos),
      local: true,
      kind: 'lock',
      programId: kReserveProgram,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      spendSeed: sealed.seed,
      currentEpoch: reserve.currentEpoch,
    );
    final lockTx = ledger.transactions.where((t) => t.kind == 'lock').single;
    expect(lockTx.confirmed, isFalse, reason: 'the sealed lock is stored unconfirmed');
    expect(lockTx.height ?? 0, lessThan(1));
    final beforeNanos = reserve.portal(vault).nanos;
    // r9 T8: the posted-withdraw settle, as _postPortalWithdraw runs it.
    reserve.settlePostedWithdraw(dest: vault, nowMs: t0 + kReserveEpochMs);
    expect(reserve.portal(vault).nanos, 0);
    bindPostedWithdrawHold(
      ledger,
      reserve,
      vault,
      beforeNanos: beforeNanos,
      postedNanos: beforeNanos,
    );
    final released = ledger.plannerAtTip(
      id.address,
      paymentCode: id.paymentCode,
    );
    ledger.mergeChainTx(ShearTx(
      id: 'wd-unmined-lock',
      from: '',
      to: vault,
      units: BigInt.from(reserveWithdrawBookNanos(beforeNanos, 0)),
      kind: 'withdraw',
    ));
    reserve.applyRemotePortal(vault, {
      'dest': vault,
      'staked': beforeNanos,
      'idle': 0,
      'locks': reserveLockRowsOf(ledger, vault),
    });
    ledger.setReserveHeldNanos(vault, reserve.portal(vault).nanos);
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=s111-3 portal=${reserve.portal(vault).nanos} '
      'releasedNanos=$released spendableNanos=$shown sendableNanos=$sendable '
      'principal=$beforeNanos collector=wallet/lib/shear_reserve.dart:1579',
    );
    expect(shown, sendable);
    expect(sendable, released, reason: 'a stale stake put the withdrawn principal back on the hold');
  });


  test('a tip height on the unconfirmed lock does not restore the stake (S111-4)', () async {
    final book = await _unminedRelease();
    final tip = book.ledger.bookTip;
    book.ledger.confirmRound(address: book.from, pot: BigInt.zero, height: tip + 1);
    final lockTx = book.ledger.transactions.where((t) => t.kind == 'lock').single;
    expect(lockTx.confirmed, isFalse, reason: 'confirmRound left the lock unconfirmed');
    expect(lockTx.height, tip + 1);
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': book.principal,
      'idle': 0,
      'locks': reserveLockRowsOf(book.ledger, book.vault),
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=s111-4 portal=${book.reserve.portal(book.vault).nanos} '
      'releasedNanos=${book.released} spendableNanos=$shown sendableNanos=$sendable '
      'principal=${book.principal} tip=$tip',
    );
    expect(shown, sendable);
    expect(book.reserve.portal(book.vault).nanos, 0);
    expect(sendable, book.released, reason: 'a tip height put the withdrawn principal back');
  });

  test('nine confirmations do not drop the withdraw that released the lock (S111-4)', () async {
    final book = await _unminedRelease();
    if (book.ledger.bookTip < 16) book.ledger.settleTo(16);
    final tip = book.ledger.bookTip;
    expect(tip >= 9, isTrue);
    final released = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.ledger.confirmRound(address: book.from, pot: BigInt.zero, height: tip - 8);
    final lockTx = book.ledger.transactions.where((t) => t.kind == 'lock').single;
    final withdrawTx = book.ledger.transactions.where((t) => t.kind == 'withdraw').single;
    expect(lockTx.confirmed, isTrue, reason: 'the stamped lock did not reach 9 confirmations');
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': book.principal,
      'idle': 0,
      'locks': reserveLockRowsOf(book.ledger, book.vault),
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=s111-4deep portal=${book.reserve.portal(book.vault).nanos} '
      'releasedNanos=$released spendableNanos=$shown sendableNanos=$sendable '
      'lockHeight=${lockTx.height} withdrawHeight=${withdrawTx.height}',
    );
    expect(shown, sendable);
    expect(book.reserve.portal(book.vault).nanos, 0);
    expect(sendable, released, reason: 'confirming the lock dropped the withdraw and restored the stake');
  });


  test('nine confirmations of a lock that already has a height do not drop the withdraw (VS-1)', () async {
    final book = await _unminedRelease();
    if (book.ledger.bookTip < 16) book.ledger.settleTo(16);
    final tip = book.ledger.bookTip;
    final lock = book.ledger.transactions.where((t) => t.kind == 'lock').single;
    book.ledger.mergeChainTx(ShearTx(
      id: lock.id,
      from: lock.from,
      to: lock.to,
      units: lock.units,
      kind: 'lock',
      height: tip - 8,
      confirmed: false,
    ));
    book.ledger.confirmRound(address: book.from, pot: BigInt.zero, height: tip + 1);
    final lockTx = book.ledger.transactions.where((t) => t.kind == 'lock').single;
    final withdrawTx = book.ledger.transactions.where((t) => t.kind == 'withdraw').single;
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': book.principal,
      'idle': 0,
      'locks': reserveLockRowsOf(book.ledger, book.vault),
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=vs-1 portal=${book.reserve.portal(book.vault).nanos} '
      'lockConfirmed=${lockTx.confirmed} lockHeight=${lockTx.height} '
      'withdrawHeight=${withdrawTx.height} spendableNanos=$shown sendableNanos=$sendable',
    );
    expect(lockTx.confirmed, isTrue);
    expect(withdrawTx.height, isNull);
    expect(book.reserve.portal(book.vault).nanos, 0);
    expect(shown, sendable);
    expect(sendable, book.released);
  });

  test('confirmRound does not stamp an unmined withdraw onto a mined lock (VS-2)', () {
    const stake = kUnitsPerShe;
    final book = _book();
    if (book.ledger.bookTip < 16) book.ledger.settleTo(16);
    book.ledger.mergeChainTx(_lockTx(book, stake, height: 4));
    book.ledger.mergeChainTx(ShearTx(
      id: 'wd-unmined',
      from: '',
      to: book.vault,
      units: BigInt.from(stake),
      kind: 'withdraw',
    ));
    book.ledger.mergeChainTx(ShearTx(
      id: 'lock-new',
      from: '',
      to: book.vault,
      units: BigInt.from(stake),
      kind: 'lock',
      confirmed: false,
    ));
    final tip = book.ledger.bookTip;
    book.ledger.confirmRound(address: book.id.address, pot: BigInt.zero, height: tip + 1);
    final wd = book.ledger.transactions.where((t) => t.id == 'wd-unmined').single;
    book.ledger.setReserveHeldNanos(book.vault, 0);
    final unheld = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final rows = reserveLockRowsOf(book.ledger, book.vault);
    book.reserve.applyRemotePortal(book.vault, {
      'dest': book.vault,
      'staked': stake,
      'idle': 0,
      'locks': rows,
    });
    book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
    final shown = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final sendable = book.ledger.plannerAtTip(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    // ignore: avoid_print
    print(
      'R111 case=vs-2 withdrawHeight=${wd.height} '
      'portal=${book.reserve.portal(book.vault).nanos} '
      'spendableNanos=$shown sendableNanos=$sendable unheldNanos=$unheld',
    );
    expect(wd.height, isNull);
    expect(rows.any((row) => row['id'] == 'wd-unmined'), isTrue);
    expect(book.reserve.portal(book.vault).nanos, 0);
    expect(shown, sendable);
    expect(sendable, unheld);
  });

  test('a posted withdraw nets the mined leaf while a second lock is unconfirmed (S111-5)', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final opened = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    final leaf = kPiSheNanos;
    ledger.mergeChainTx(ShearTx(
      id: 'lock-mined',
      from: '',
      to: vault!,
      units: BigInt.from(leaf),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'wd-unmined',
      from: '',
      to: vault,
      units: BigInt.from(leaf),
      kind: 'withdraw',
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'lock-new',
      from: '',
      to: vault,
      units: BigInt.from(leaf),
      kind: 'lock',
      confirmed: false,
    ));
    if (ledger.bookTip < 16) ledger.settleTo(16);
    void replay() {
      reserve.applyRemotePortal(vault, {
        'dest': vault,
        'staked': leaf,
        'idle': 0,
        'locks': reserveLockRowsOf(ledger, vault),
      });
      ledger.setReserveHeldNanos(vault, reserve.portal(vault).nanos);
    }
    replay();
    final before = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final shownBefore = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    expect(reserve.portal(vault).nanos, 0);
    expect(before, opened);
    expect(shownBefore, before);
    ledger.confirmRound(address: id.address, pot: BigInt.zero, height: ledger.bookTip + 1);
    replay();
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=s111-5 portal=${reserve.portal(vault).nanos} '
      'beforeNanos=$before spendableNanos=$shown sendableNanos=$sendable openedNanos=$opened',
    );
    expect(reserve.portal(vault).nanos, 0);
    expect(shown, sendable);
    expect(sendable, before);
    expect(sendable, opened);
  });


  test('a later confirmation of the second lock holds that leaf (S111-6)', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final opened = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    final leaf = kPiSheNanos;
    ledger.mergeChainTx(ShearTx(
      id: 'lock-mined',
      from: '',
      to: vault!,
      units: BigInt.from(leaf),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'wd-unmined',
      from: '',
      to: vault,
      units: BigInt.from(leaf),
      kind: 'withdraw',
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'lock-new',
      from: '',
      to: vault,
      units: BigInt.from(leaf),
      kind: 'lock',
      confirmed: false,
    ));
    if (ledger.bookTip < 16) ledger.settleTo(16);
    void replay(int remote) {
      reserve.applyRemotePortal(vault, {
        'dest': vault,
        'staked': remote,
        'idle': 0,
        'locks': reserveLockRowsOf(ledger, vault),
      });
      ledger.setReserveHeldNanos(vault, reserve.portal(vault).nanos);
    }
    replay(0);
    final before = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final earlyRows = reserveLockRowsOf(ledger, vault);
    expect(earlyRows.any((row) => row['id'] == 'wd-unmined'), isTrue);
    expect(reserve.portal(vault).nanos, 0);
    expect(before, opened);
    ledger.confirmRound(address: id.address, pot: BigInt.zero, height: ledger.bookTip + 1);
    replay(0);
    expect(reserve.portal(vault).nanos, 0);
    final second = ledger.transactions.where((t) => t.id == 'lock-new').single;
    final h = second.height;
    expect(h, isNotNull);
    expect(second.confirmed, isFalse);
    final sendableMid = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    expect(sendableMid, before);
    ledger.settleTo(h! + ShearLedger.spendableConfirmations - 1);
    replay(0);
    final wd = ledger.transactions.where((t) => t.id == 'wd-unmined').single;
    final confirmed = ledger.transactions.where((t) => t.id == 'lock-new').single;
    final rows = reserveLockRowsOf(ledger, vault);
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final oneLeaf = opened - BigInt.from(leaf);
    // ignore: avoid_print
    print(
      'R111 case=s111-6 portal=${reserve.portal(vault).nanos} '
      'beforeNanos=$before spendableNanos=$shown sendableNanos=$sendable openedNanos=$opened '
      'oneLeafNanos=$oneLeaf lockConfirmed=${confirmed.confirmed} lockHeight=$h '
      'withdrawHeight=${wd.height} rows=${rows.length}',
    );
    expect(confirmed.confirmed, isTrue);
    expect(rows.any((row) => row['id'] == 'wd-unmined'), isTrue);
    expect(wd.height, isNull);
    expect(reserve.portal(vault).nanos, leaf);
    expect(shown, sendable);
    expect(sendable, oneLeaf);
    expect(sendable < before, isTrue);
  });


  test('a posted withdraw of the only mined lock stays netted on login (posted-login)', () {
    final id = createIdentity();
    final source = _openedBook(id, 4 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    const stake = kUnitsPerShe;
    source.mergeChainTx(ShearTx(
      id: 'lock-mined',
      from: '',
      to: vault!,
      units: BigInt.from(stake),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    source.mergeChainTx(ShearTx(
      id: 'wd-posted',
      from: '',
      to: vault,
      units: BigInt.from(stake),
      kind: 'withdraw',
    ));
    final fresh = ShearLedger()..bindIdentity(id);
    applyUserArchive(fresh, {
      'txs': [for (final t in source.transactions) t.toJson()],
      'sealedHeight': 16,
    });
    fresh.restoreSealedTip(16);
    fresh.settleTo(16);
    fresh.restoreSessionNotes(
      source.exportNotesForSession(),
      covered: 16,
      paymentCode: id.paymentCode,
    );
    final opened = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    reserve.installRemembered(fresh, {
      'dest': vault,
      'staked': 0,
      'idle': 0,
    });
    final shown = fresh.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=posted-login portal=${reserve.portal(vault).nanos} '
      'openedNanos=$opened spendableNanos=$shown sendableNanos=$sendable',
    );
    expect(shown, sendable);
    expect(reserve.portal(vault).nanos, 0);
    expect(sendable, opened);
    fresh.bounceHeights([4]);
    fresh.settleTo(16);
    reserve.installRemembered(fresh, {
      'dest': vault,
      'staked': 0,
      'idle': 0,
    });
    final afterBounce = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final afterShown = fresh.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=posted-reorg portal=${reserve.portal(vault).nanos} '
      'spendableNanos=$afterShown sendableNanos=$afterBounce',
    );
    expect(afterShown, afterBounce);
    expect(reserve.portal(vault).nanos, 0);
    expect(afterBounce, opened);
  });

  test('a posted withdraw: the restore holds the snapshot principal, never the history rows (posted-leaf, W26)', () {
    final id = createIdentity();
    final source = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    const leaf = kUnitsPerShe;
    source.mergeChainTx(ShearTx(
      id: 'lock-a',
      from: '',
      to: vault!,
      units: BigInt.from(leaf),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    source.mergeChainTx(ShearTx(
      id: 'lock-b',
      from: '',
      to: vault,
      units: BigInt.from(leaf),
      kind: 'lock',
      height: 5,
      confirmed: true,
    ));
    source.mergeChainTx(ShearTx(
      id: 'wd-posted',
      from: '',
      to: vault,
      units: BigInt.from(leaf),
      kind: 'withdraw',
    ));
    final fresh = ShearLedger()..bindIdentity(id);
    applyUserArchive(fresh, {
      'txs': [for (final t in source.transactions) t.toJson()],
      'sealedHeight': 16,
    });
    fresh.restoreSealedTip(16);
    fresh.settleTo(16);
    fresh.restoreSessionNotes(
      source.exportNotesForSession(),
      covered: 16,
      paymentCode: id.paymentCode,
    );
    final opened = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    reserve.installRemembered(fresh, {
      'dest': vault,
      'staked': 0,
      'idle': 0,
    });
    final shown = fresh.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=posted-leaf portal=${reserve.portal(vault).nanos} '
      'openedNanos=$opened spendableNanos=$shown sendableNanos=$sendable',
    );
    // W26 (Supply P3-1): the saved snapshot names no principal, and history
    // rows never write the hold. This book holds no lock note, so a live
    // vault read holds nothing either (it holds only lock notes a send could
    // still draw); X1: a restore holds only saved stake no lock note covers.
    expect(shown, sendable);
    expect(reserve.portal(vault).nanos, 0);
    expect(sendable, opened);
  });


  test('bouncing the later lock does not put the withdrawn leaf back (reorg-later)', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final opened = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    final withdrawn = 2 * kUnitsPerShe;
    final other = kUnitsPerShe;
    ledger.mergeChainTx(ShearTx(
      id: 'lock-withdrawn',
      from: '',
      to: vault!,
      units: BigInt.from(withdrawn),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'wd-posted',
      from: '',
      to: vault,
      units: BigInt.from(withdrawn),
      kind: 'withdraw',
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'lock-other',
      from: '',
      to: vault,
      units: BigInt.from(other),
      kind: 'lock',
      confirmed: false,
    ));
    if (ledger.bookTip < 16) ledger.settleTo(16);
    void replay() {
      reserve.applyRemotePortal(vault, {
        'dest': vault,
        'staked': 0,
        'idle': 0,
        'locks': reserveLockRowsOf(ledger, vault),
      });
      ledger.setReserveHeldNanos(vault, reserve.portal(vault).nanos);
    }

    ledger.confirmRound(address: id.address, pot: BigInt.zero, height: ledger.bookTip + 1);
    final second = ledger.transactions.where((t) => t.id == 'lock-other').single;
    final h = second.height;
    expect(h, isNotNull);
    ledger.settleTo(h! + ShearLedger.spendableConfirmations - 1);
    ledger.bounceHeights([h]);
    replay();
    final wd = ledger.transactions.where((t) => t.id == 'wd-posted').single;
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=reorg-later portal=${reserve.portal(vault).nanos} '
      'openedNanos=$opened spendableNanos=$shown sendableNanos=$sendable '
      'withdrawConfirmed=${wd.confirmed} withdrawHeight=${wd.height}',
    );
    expect(wd.confirmed, isTrue);
    expect(wd.height, isNull);
    expect(shown, sendable);
    expect(reserve.portal(vault).nanos, 0);
    expect(sendable, opened);
  });

  test('confirmRound does not stamp a posted withdraw after its lock bounces (reorg-stamp)', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final opened = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    final withdrawn = 2 * kUnitsPerShe;
    final other = kUnitsPerShe;
    ledger.mergeChainTx(ShearTx(
      id: 'lock-withdrawn',
      from: '',
      to: vault!,
      units: BigInt.from(withdrawn),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'wd-posted',
      from: '',
      to: vault,
      units: BigInt.from(withdrawn),
      kind: 'withdraw',
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'lock-other',
      from: '',
      to: vault,
      units: BigInt.from(other),
      kind: 'lock',
      confirmed: false,
    ));
    if (ledger.bookTip < 16) ledger.settleTo(16);
    ledger.bounceHeights([4]);
    ledger.confirmRound(address: id.address, pot: BigInt.zero, height: ledger.bookTip + 1);
    final second = ledger.transactions.where((t) => t.id == 'lock-other').single;
    final h = second.height;
    expect(h, isNotNull);
    ledger.bounceHeights([h!]);
    reserve.applyRemotePortal(vault, {
      'dest': vault,
      'staked': 0,
      'idle': 0,
      'locks': reserveLockRowsOf(ledger, vault),
    });
    ledger.setReserveHeldNanos(vault, reserve.portal(vault).nanos);
    final wd = ledger.transactions.where((t) => t.id == 'wd-posted').single;
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=reorg-stamp portal=${reserve.portal(vault).nanos} '
      'openedNanos=$opened spendableNanos=$shown sendableNanos=$sendable '
      'withdrawConfirmed=${wd.confirmed} withdrawHeight=${wd.height} laterHeight=$h',
    );
    expect(wd.confirmed, isTrue);
    expect(wd.height, isNull);
    expect(shown, sendable);
    expect(reserve.portal(vault).nanos, 0);
    expect(sendable, opened);
  });

  test('bouncing the withdrawn lock leaves the other leaf held (reorg-leaf)', () {
    final id = createIdentity();
    final ledger = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    final opened = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    final reserve = ShearReserve();
    final withdrawn = 2 * kUnitsPerShe;
    final other = kUnitsPerShe;
    ledger.mergeChainTx(ShearTx(
      id: 'lock-withdrawn',
      from: '',
      to: vault!,
      units: BigInt.from(withdrawn),
      kind: 'lock',
      height: 4,
      confirmed: true,
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'lock-other',
      from: '',
      to: vault,
      units: BigInt.from(other),
      kind: 'lock',
      height: 5,
      confirmed: true,
    ));
    ledger.mergeChainTx(ShearTx(
      id: 'wd-posted',
      from: '',
      to: vault,
      units: BigInt.from(withdrawn),
      kind: 'withdraw',
    ));
    if (ledger.bookTip < 16) ledger.settleTo(16);
    ledger.bounceHeights([4]);
    reserve.applyRemotePortal(vault, {
      'dest': vault,
      'staked': 0,
      'idle': 0,
      'locks': reserveLockRowsOf(ledger, vault),
    });
    ledger.setReserveHeldNanos(vault, reserve.portal(vault).nanos);
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print(
      'R111 case=reorg-leaf portal=${reserve.portal(vault).nanos} '
      'openedNanos=$opened spendableNanos=$shown sendableNanos=$sendable',
    );
    expect(shown, sendable);
    expect(reserve.portal(vault).nanos, other);
    expect(sendable, opened - BigInt.from(other));
  });

  test('W26: a restore never writes the hold from history rows', () {
    // Supply P3-1. The saved snapshot names the vault principal (2 pi). The
    // restored history holds a confirmed lock 2 pi, a confirmed withdraw
    // 2 pi and a re-stake lock 2 pi at 3/9. A replay of those rows nets 0;
    // the hold the figure reads must still be the snapshot's principal,
    // never a figure written from history.
    final id = createIdentity();
    final source = _openedBook(id, 8 * kUnitsPerShe);
    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    const twoPi = 2 * kPiSheNanos;
    final rows = [
      ShearTx(id: 'w26-lock', from: '', to: vault, units: BigInt.from(twoPi), kind: 'lock', height: 4, confirmed: true),
      ShearTx(id: 'w26-withdraw', from: '', to: vault, units: BigInt.from(twoPi), kind: 'withdraw', height: 6, confirmed: true),
      ShearTx(id: 'w26-restake', from: '', to: vault, units: BigInt.from(twoPi), kind: 'lock', height: 14, confirmed: false),
    ];
    final fresh = ShearLedger()..bindIdentity(id);
    applyUserArchive(fresh, {
      'txs': [for (final t in rows) t.toJson()],
      'sealedHeight': 16,
    });
    fresh.restoreSealedTip(16);
    fresh.settleTo(16);
    fresh.restoreSessionNotes(source.exportNotesForSession(), covered: 16, paymentCode: id.paymentCode);
    final opened = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    // The scenario: the history rows as the restore holds them.
    final held = {for (final t in fresh.transactions) t.id: t.confirmed};
    expect(held, {'w26-lock': true, 'w26-withdraw': true, 'w26-restake': false});
    expect(reserveLockRowsOf(fresh, vault).map((r) => r['id']), ['w26-lock', 'w26-withdraw'],
        reason: 'a replay of these rows nets the principal to 0');
    final reserve = ShearReserve();
    reserve.installRemembered(fresh, {'dest': vault, 'staked': twoPi, 'idle': 0});
    final shown = fresh.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final sendable = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
    expect(shown, opened - BigInt.from(twoPi), reason: 'the hold is the snapshot principal, not a replay of history rows');
    expect(sendable, shown);
    expect(reserve.portal(vault).nanos, twoPi, reason: 'the restored portal is the snapshot');
  });

  // Z4 (Supply r5 P3-1): the X1 rule (bindSnapshotStakeHold) lets only an
  // unspent, unreorged lock note of this book cover the saved stake. A lock
  // note a withdraw spent, or one a reorg dropped, is not the stake any
  // more: the whole snapshot stake stays held.
  test('X1: a spent or reorged lock note covers no stake on restore', () {
    const twoPi = 2 * kPiSheNanos;
    BigInt? coveredHold;
    for (final flag in <String?>[null, 'spent', 'reorged']) {
      final id = createIdentity();
      final fresh = _openedBook(id, 8 * kUnitsPerShe);
      final vault = vaultDest(id.address, viewKey: id.viewKey)!;
      final home = fresh.homeDest(id.address, paymentCode: id.paymentCode);
      fresh.rememberNote({
        'address': home,
        'dest': home,
        'kind': 'lock',
        'vaultLock': true,
        'commit': Uint8List.fromList(List<int>.filled(32, 0x5a)),
        'noteCommit': Uint8List.fromList(List<int>.filled(32, 0x5b)),
        'nanos': kPiSheNanos,
        'verifiedNanos': kPiSheNanos,
        'height': 2,
      });
      final lock = fresh.notes.firstWhere((n) => '${n['kind']}' == 'lock');
      if (flag != null) lock[flag] = true;
      final opened = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
      final reserve = ShearReserve();
      reserve.installRemembered(fresh, {'dest': vault, 'staked': twoPi, 'idle': 0});
      final shown = fresh.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
      final sendable = fresh.plannerAtTip(id.address, paymentCode: id.paymentCode);
      // ignore: avoid_print
      print('Z4 case=${flag ?? 'unspent'} opened=$opened shown=$shown sendable=$sendable');
      expect(sendable, shown, reason: 'what a send can use is the figure');
      if (flag == null) {
        // The control: an unspent lock note of pi covers pi of the stake, so
        // only the other pi is held (the note is seen by the rule).
        coveredHold = opened - shown;
        expect(coveredHold, BigInt.from(kPiSheNanos), reason: 'an unspent lock note covers its pi');
        continue;
      }
      expect(shown, opened - BigInt.from(twoPi), reason: 'a $flag lock note covers no stake: the whole snapshot stake stays held');
    }
    expect(coveredHold, isNotNull);
  });


}

class _Book {
  _Book(this.id, this.ledger, this.vault, this.reserve);
  final ShearIdentity id;
  final ShearLedger ledger;
  final String vault;
  final ShearReserve reserve;
}

class _Unmined {
  _Unmined(this.id, this.ledger, this.reserve, this.vault, this.from, this.principal, this.released);
  final ShearIdentity id;
  final ShearLedger ledger;
  final ShearReserve reserve;
  final String vault;
  final String from;
  final int principal;
  final BigInt released;
}

Future<_Unmined> _unminedRelease() async {
  final sealed = SealedBook.fund([5 * kUnitsPerShe]);
  final id = sealed.id;
  final ledger = sealed.ledger;
  final from = sealed.from;
  final vault = vaultDest(id.address, viewKey: id.viewKey);
  expect(vault, isNotNull);
  const t0 = 1700000000000;
  final reserve = ShearReserve();
  reserve.applyRemotePortal(vault!, {
    'epochStartMs': t0,
    'currentEpoch': 1,
  });
  expect(
    reserve.deposit(dest: vault, nanos: kPiSheNanos, nowMs: t0, payout: from),
    isNull,
  );
  await ledger.send(
    from: from,
    to: vault,
    nanos: BigInt.from(kPiSheNanos),
    local: true,
    kind: 'lock',
    programId: kReserveProgram,
    restFrame: id.address,
    paymentCode: id.paymentCode,
    spendSeed: sealed.seed,
    currentEpoch: reserve.currentEpoch,
  );
  final beforeNanos = reserve.portal(vault).nanos;
  // r9 T8: the posted-withdraw settle, as _postPortalWithdraw runs it.
  reserve.settlePostedWithdraw(dest: vault, nowMs: t0 + kReserveEpochMs);
  expect(reserve.portal(vault).nanos, 0);
  bindPostedWithdrawHold(
    ledger,
    reserve,
    vault,
    beforeNanos: beforeNanos,
    postedNanos: beforeNanos,
  );
  ledger.mergeChainTx(ShearTx(
    id: 'wd-unmined-lock',
    from: '',
    to: vault,
    units: BigInt.from(reserveWithdrawBookNanos(beforeNanos, 0)),
    kind: 'withdraw',
  ));
  final released = ledger.plannerAtTip(id.address, paymentCode: id.paymentCode);
  expect(released, BigInt.from(499999999900));
  return _Unmined(id, ledger, reserve, vault, from, beforeNanos, released);
}

_Book _book() {
  final id = createIdentity();
  final ledger = _openedBook(id, 4 * kUnitsPerShe);
  final vault = vaultDest(id.address, viewKey: id.viewKey);
  expect(vault, isNotNull);
  return _Book(id, ledger, vault!, ShearReserve());
}

BigInt _holdLock(_Book book, int stake) {
  book.reserve.applyRemotePortal(book.vault, {
    'dest': book.vault,
    'staked': stake,
    'idle': 0,
    'locks': [
      {
        'id': 'lock-1',
        'kind': 'lock',
        'dest': book.vault,
        'portalId': portalIdFromDest(book.vault),
        'nanos': stake,
      },
    ],
  });
  book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
  return book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode);
}

void _replay(_Book book, int stake, {required bool staleStake}) {
  book.reserve.applyRemotePortal(book.vault, {
    'dest': book.vault,
    'staked': staleStake ? stake : 0,
    'idle': 0,
    'locks': _rows(book, stake),
  });
  book.ledger.setReserveHeldNanos(book.vault, book.reserve.portal(book.vault).nanos);
}

List<Map<String, dynamic>> _rows(_Book book, int stake) => [
      {
        'id': 'lock-1',
        'kind': 'lock',
        'dest': book.vault,
        'portalId': portalIdFromDest(book.vault),
        'nanos': stake,
      },
      {
        'id': 'wd-1',
        'kind': 'withdraw',
        'nanos': stake,
      },
    ];

ShearTx _lockTx(_Book book, int stake, {int height = 2}) {
  final home = book.ledger.homeDest(book.id.address, paymentCode: book.id.paymentCode);
  return ShearTx(
    id: 'lock-1',
    from: home,
    to: book.vault,
    units: BigInt.from(stake),
    kind: 'lock',
    height: height,
    confirmed: true,
  );
}

ShearTx _withdrawTx(int stake, {int height = 3, String to = ''}) => ShearTx(
      id: 'wd-1',
      from: '',
      to: to,
      units: BigInt.from(stake),
      kind: 'withdraw',
      height: height,
      confirmed: true,
    );

ShearLedger _openedBook(ShearIdentity id, int noteNanos) {
  final ledger = ShearLedger()..bindIdentity(id);
  final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  final commit = Uint8List.fromList(List<int>.filled(32, noteNanos & 255));
  commit[1] = (noteNanos >> 8) & 255;
  final key = 'hold|$noteNanos';
  ledger.rememberNote({
    'address': home,
    'dest': home,
    'kind': 'pool-fee',
    'commit': commit,
    'noteCommit': Uint8List.fromList(List<int>.filled(32, 7)),
    'r': Uint8List.fromList(List<int>.filled(32, 8)),
    'height': 1,
    'verified': true,
    'proofChecked': true,
    'verifiedNanos': noteNanos,
    'proofKey': key,
  });
  ledger.restoreOpenedProofs([
    {'k': key, 'n': '$noteNanos'},
  ]);
  final saved = ledger.exportNotesForSession();
  final fresh = ShearLedger()..bindIdentity(id);
  fresh.restoreSealedTip(16);
  fresh.settleTo(16);
  fresh.restoreSessionNotes(saved, covered: 16, paymentCode: id.paymentCode);
  return fresh;
}

