import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

import 'support/sealed_book.dart';
import 'support/spend_chain.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

/// R133. An online sealed lock must record the same session debit the local
/// book path records, so Spendable no longer includes that lock amount.
///
/// Skeptics this file has to kill:
/// 1. The debit is still skipped on the online path.
/// 2. Spendable still includes the lock after a successful post.
/// 3. A local lock is debited twice.
/// 4. A failed post still debits.
/// 5. The debit does not survive the reload the local path already uses.
/// 6. A confirmed vault hold and the pending debit are both subtracted.
void main() {
  test('a successful online sealed lock debits Spendable once', () async {
    // R100 pads a sealed lock to the fs1 input count: one 4 SHE note goes
    // into the lock as a pad, the other 4 SHE note stays free.
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    final debit = _lockDebitNanos();
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    final before = shown();
    final beforePlan = planned();
    expect(before, beforePlan, reason: 'before the lock, a send matches the figure');
    expect(book.pool.posts, isEmpty);

    await _onlineLock(book);

    expect(book.pool.posts, hasLength(1), reason: 'the online path posted one sealed lock');
    expect(book.pool.posts.single['kind'], 'lock');
    expect(book.ledger.lastSealedLock, isNotNull);
    final after = shown();
    // The posted inputs are marked spent and the change has no height, so
    // the in-session figure drops the whole funding note. The other note
    // stays. A second peel of the lock amount would paint it.
    final funding = BigInt.from(9 * kUnitsPerShe);
    expect((book.pool.posts.single['vin'] as List).length, 2, reason: 'R100 pads the lock to two real inputs');
    expect(before - after, funding, reason: 'the funding note or its pad stays in Spendable');
    final fee = BigInt.from((book.pool.posts.single['fee'] as num).toInt());
    expect(
      book.ledger.pendingNanos(frame, paymentCode: code),
      funding - BigInt.from(kPiSheNanos) - fee,
      reason: 'the pad comes back as unmined change in Pending',
    );
    expect(after, BigInt.from(4 * kUnitsPerShe), reason: 'the other note was peeled');
    expect(beforePlan - planned(), funding, reason: 'a send no longer matches the figure');
    expect(planned(), after, reason: 'Spendable and a send disagree');

    // The spent flag is the only thing keeping the funding note out. When
    // that flag is cleared, the session debit has to exclude the lock once.
    // The other note stays in the figure. A fresh book cannot see this
    // receive dest (its shared secret is not in the follow), so this is the
    // same ledger.
    for (final n in book.ledger.notes) {
      if (n['spent'] == true && n['kind'] != 'lock') n['spent'] = false;
    }
    expect(before - shown(), debit, reason: 'Spendable still includes the lock amount');
    expect(beforePlan - planned(), debit, reason: 'a send still includes the lock amount');
    expect(
      book.ledger.exportLockDebitRows(),
      hasLength(1),
      reason: 'the online path recorded no session debit',
    );

    final posted = <String>{
      for (final c in (book.ledger.exportLockDebitRows().single['commits'] as List)) c.toString(),
    };
    expect(posted, hasLength(2));
    for (final n in book.ledger.notes) {
      if (n['kind'] != 'lock' && posted.contains(_hexOf(n['commit']))) n['spent'] = true;
    }
    expect(shown(), after, reason: 'marking the funding note and its pad spent peels the other note');
    expect(planned(), after, reason: 'a send peels the other note');

    final spec = book.ledger.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: true,
    );
    final kept = ShearLedger()..bindIdentity(book.id);
    kept.restoreSessionLockDebits(spec['lockDebitRows']);
    expect(kept.exportLockDebitRows(), hasLength(1), reason: 'reload drops the debit the local path already keeps');

    // This lock's confirmed portal principal is pi; the levy is paid, not
    // locked. A principal of pi + levy is this portal plus a levy-sized
    // other portal, and only that levy stays held.
    final levy = BigInt.from(levyNanos(kPiSheNanos));
    book.ledger.setReserveHeldUnits(book.from, BigInt.from(kPiSheNanos));
    expect(shown(), after, reason: 'a confirmed vault hold and the pending debit are both subtracted');
    expect(planned(), after, reason: 'a send subtracts the vault hold and the pending debit');
    book.ledger.setReserveHeldUnits(book.from, debit);
    expect(shown(), after - levy, reason: 'the levy above this portal was released');
    expect(planned(), after - levy, reason: 'a send releases the levy above this portal');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('R100 x R133: the spare note pads the lock, its value waits in Pending, Spendable is the planner', () async {
    final book = _onlineBook();
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    final before = shown();
    expect(before, BigInt.from(9 * kUnitsPerShe));
    await _onlineLock(book);
    expect((book.pool.posts.single['vin'] as List).length, 2, reason: 'the 4 SHE note is the pad');
    expect(shown(), BigInt.zero, reason: 'no free note is left');
    expect(planned(), shown(), reason: 'Spendable and a send disagree');
    final fee = BigInt.from((book.pool.posts.single['fee'] as num).toInt());
    expect(
      book.ledger.pendingNanos(frame, paymentCode: code),
      before - BigInt.from(kPiSheNanos) - fee,
      reason: 'the pad value is unmined change in Pending until it is mined',
    );
    expect(book.ledger.exportLockDebitRows(), hasLength(1));
    // Nothing is free, so a second lock is truly short.
    await expectLater(
      _onlineLock(book),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'insufficient')),
    );
    expect(book.pool.posts, hasLength(1));
    expect(book.ledger.exportLockDebitRows(), hasLength(1));
    expect(planned(), shown());
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a refused online sealed lock records no debit', () async {
    final book = _onlineBook();
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    final before = shown();
    book.pool.postRawAnswer = (_, __) => {'ok': false, 'reason': 'levy'};
    await expectLater(
      _onlineLock(book),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'levy')),
    );
    expect(book.pool.posts, hasLength(1), reason: 'the body was posted');
    expect(shown(), before, reason: 'a failed post still debits Spendable');
    expect(book.ledger.exportLockDebitRows(), isEmpty);
    expect(book.ledger.plannerSelectableNanos(frame, paymentCode: code), before);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a local book lock is still one debit', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    // R01c: the scan has reached the tip, as on a logged-in wallet.
    live.scanToTip();
    live.rememberNote(_coin(dest, nanos: 5 * kUnitsPerShe, salt: 5, tag: 'aa' * 32));
    live.rememberNote(_coin(dest, nanos: 4 * kUnitsPerShe, salt: 9, tag: 'bb' * 32));
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    BigInt shown() => live.displayedSpendableNanos(frame, paymentCode: code);
    final before = shown();
    await live.send(
      from: dest,
      to: dest,
      nanos: BigInt.from(kPiSheNanos),
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(before - shown(), _lockDebitNanos(), reason: 'a local lock is debited twice');
    expect(live.exportLockDebitRows(), hasLength(1));
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      shown(),
      reason: 'a local lock splits the figure from a send',
    );
  });

  test('a prior portal below the debit stays held', () async {
    final oneShe = BigInt.from(kUnitsPerShe);
    final pi = BigInt.from(kPiSheNanos);
    final book = _onlineBook();
    addTearDown(book.pool.close);
    book.ledger.setReserveHeldUnits(book.from, oneShe);
    await _onlineLock(book);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    final left = BigInt.from(4 * kUnitsPerShe);
    expect(
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      left - oneShe,
      reason: 'a smaller prior portal was dropped',
    );
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      left - oneShe,
      reason: 'a send drops a smaller prior portal',
    );

    final other = _onlineBook();
    addTearDown(other.pool.close);
    other.ledger.setReserveHeldUnits(other.from, pi);
    await _onlineLock(other);
    expect(
      other.ledger.displayedSpendableNanos(other.id.address, paymentCode: other.id.paymentCode),
      left - pi,
      reason: 'a prior pi portal was dropped',
    );
    expect(
      other.ledger.plannerSelectableNanos(other.id.address, paymentCode: other.id.paymentCode),
      left - pi,
      reason: 'a send drops a prior pi portal',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a vault-dest portal of this lock is not peeled again', () async {
    final prior = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(prior.pool.close);
    final priorVault = vaultDest(prior.id.address, viewKey: prior.id.viewKey);
    expect(priorVault, isNotNull);
    expect(priorVault, isNot(prior.from));
    prior.ledger.setReserveHeldUnits(priorVault!, BigInt.from(kUnitsPerShe));
    await _onlineLock(prior);
    final priorFrame = prior.id.address;
    final priorCode = prior.id.paymentCode;
    final priorLeft = BigInt.from(4 * kUnitsPerShe) - BigInt.from(kUnitsPerShe);
    expect(
      prior.ledger.displayedSpendableNanos(priorFrame, paymentCode: priorCode),
      priorLeft,
      reason: 'a prior vault portal was dropped',
    );
    expect(
      prior.ledger.plannerSelectableNanos(priorFrame, paymentCode: priorCode),
      priorLeft,
      reason: 'a send drops a prior vault portal',
    );

    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    await _onlineLock(book);
    final after = book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    expect(after, BigInt.from(4 * kUnitsPerShe));
    final vault = vaultDest(frame, viewKey: book.id.viewKey);
    expect(vault, isNotNull);
    expect(vault, isNot(book.from));
    // The lock's portal principal is pi. The levy is paid, not locked, so a
    // principal of pi + levy is this portal plus a levy-sized other portal.
    final levy = BigInt.from(levyNanos(kPiSheNanos));
    book.ledger.setReserveHeldUnits(vault!, _lockDebitNanos());
    expect(
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      after - levy,
      reason: 'the levy above this portal was released',
    );
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      after - levy,
      reason: 'a send releases the levy above this portal',
    );
    book.ledger.setReserveHeldUnits(vault, BigInt.from(kPiSheNanos));
    expect(
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      after,
      reason: 'a vault principal of pi is peeled off the other note',
    );
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      after,
      reason: 'a send peels a vault principal of pi off the other note',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a sibling spend tag does not drop the sealed debit', () async {
    final book = _onlineBook();
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    final debit = _lockDebitNanos();
    const tag = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
    for (final n in book.ledger.notes) {
      if (n['nanos'] == 4 * kUnitsPerShe) n['spendTag'] = tag;
    }
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    await _onlineLock(book);
    for (final n in book.ledger.notes) {
      if (n['spent'] == true && n['kind'] != 'lock') n['spent'] = false;
    }
    final spec = book.ledger.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: true,
    );
    spec['spentTags'] = <String>[tag];
    spec['spentTagsFresh'] = true;
    book.ledger.installCreditFollow(spec);
    // The sibling tag is in the fresh spent set, so that note is not in the
    // gross. The funding note is unspent. The debit still has to come off it.
    final fundingBack = BigInt.from(5 * kUnitsPerShe) - debit;
    expect(shown(), fundingBack, reason: 'a sibling spent tag drops the lock debit');
    expect(planned(), fundingBack, reason: 'a send drops the lock debit with the sibling tag');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a dropped funding note does not peel the other note', () async {
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    await _onlineLock(book);
    final after = book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    expect(after, BigInt.from(4 * kUnitsPerShe));
    final rows = book.ledger.exportLockDebitRows();
    final drop = <String>{
      for (final c in (rows.single['commits'] as List)) c.toString(),
    };
    final spec = book.ledger.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: true,
    );
    spec['removedCommits'] = drop.toList();
    spec['notes'] = <Object?>[
      for (final raw in (spec['notes'] as List))
        if (raw is! Map || !drop.contains(_b64Hex(raw['commit']))) raw,
    ];
    await book.ledger.adoptCreditFollow(spec);
    expect(
      book.ledger.notes.where((n) => n['nanos'] == 5 * kUnitsPerShe && n['kind'] != 'lock'),
      isEmpty,
      reason: 'the funding note is still on the book',
    );
    expect(
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      after,
      reason: 'a dropped funding note peels the other note',
    );
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      after,
      reason: 'a send peels the other note after the funding note is dropped',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('growth past the sealed lock portal stays held', () async {
    final oneShe = BigInt.from(kUnitsPerShe);
    final pi = BigInt.from(kPiSheNanos);
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    await _onlineLock(book);
    final after = shown();
    expect(after, BigInt.from(4 * kUnitsPerShe));
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    // This lock's portal (pi) plus another 1 SHE portal on the same key.
    book.ledger.setReserveHeldUnits(vault, pi + oneShe);
    expect(shown(), after - oneShe, reason: 'another portal on the lock key was released');
    expect(planned(), after - oneShe, reason: 'a send uses another portal on the lock key');
    // Two pi portals and only one sealed lock: the second one is held.
    book.ledger.setReserveHeldUnits(vault, pi + pi);
    expect(shown(), after - pi, reason: 'a second pi portal was taken for this one lock');
    expect(planned(), after - pi, reason: 'a send uses a second pi portal');
    // The debit plus 1 SHE: the levy is not locked, so it is held with the 1 SHE.
    final levy = BigInt.from(levyNanos(kPiSheNanos));
    book.ledger.setReserveHeldUnits(vault, _lockDebitNanos() + oneShe);
    expect(shown(), after - oneShe - levy, reason: 'growth past the debit was released');
    expect(planned(), after - oneShe - levy, reason: 'a send uses growth past the debit');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a second sealed lock keeps a principal set between the two locks', () async {
    final oneShe = BigInt.from(kUnitsPerShe);
    final pi = BigInt.from(kPiSheNanos);
    final book = _onlineBook(const [5 * kUnitsPerShe, 5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    await _onlineLock(book);
    // A real stake that is not a portal of either lock.
    book.ledger.setReserveHeldUnits(vault, oneShe);
    await _onlineLock(book);
    expect(book.pool.posts, hasLength(2));
    expect(book.ledger.exportLockDebitRows(), hasLength(2));
    final left = BigInt.from(4 * kUnitsPerShe);
    expect(_minedFree(book), left, reason: 'each lock took its funding note and a pad (R100)');
    // One lock portal seen, then both.
    book.ledger.setReserveHeldUnits(vault, oneShe + pi);
    expect(shown(), left - oneShe, reason: 'the stake set between the locks was released');
    expect(planned(), left - oneShe, reason: 'a send uses the stake set between the locks');
    book.ledger.setReserveHeldUnits(vault, oneShe + pi + pi);
    expect(shown(), left - oneShe, reason: 'the stake is not held once both portals land');
    expect(planned(), left - oneShe, reason: 'a send disagrees once both portals land');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a second sealed lock after a full withdraw is not peeled again', () async {
    final book = _onlineBook(const [5 * kUnitsPerShe, 5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    book.ledger.setReserveHeldUnits(vault, BigInt.from(5 * kUnitsPerShe));
    await _onlineLock(book);
    // The whole vault is withdrawn.
    book.ledger.setReserveHeldUnits(vault, BigInt.zero);
    await _onlineLock(book);
    expect(book.pool.posts, hasLength(2));
    final left = BigInt.from(4 * kUnitsPerShe);
    expect(_minedFree(book), left, reason: 'each lock took its funding note and a pad (R100)');
    // The second lock's portal confirms.
    book.ledger.setReserveHeldUnits(vault, BigInt.from(kPiSheNanos));
    expect(
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      left,
      reason: 'the second lock is debited twice',
    );
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      left,
      reason: 'a send debits the second lock twice',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a fall after a seen lock portal keeps the stake held', () async {
    final oneShe = BigInt.from(kUnitsPerShe);
    final pi = BigInt.from(kPiSheNanos);
    final book = _onlineBook(const [5 * kUnitsPerShe, 5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    book.ledger.setReserveHeldUnits(vault, oneShe);
    await _onlineLock(book);
    // The first lock's portal lands; the second lock sees it in its snapshot.
    book.ledger.setReserveHeldUnits(vault, oneShe + pi);
    await _onlineLock(book);
    // Pi leaves the vault. Which coins left is not known, so it comes off
    // the lock portal and the 1 SHE stake stays held: the figure errs low.
    book.ledger.setReserveHeldUnits(vault, oneShe);
    final left = BigInt.from(4 * kUnitsPerShe);
    expect(_minedFree(book), left);
    expect(
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      left - oneShe,
      reason: 'a fall released the stake',
    );
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      left - oneShe,
      reason: 'a send uses the stake after a fall',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a stake on another reserve key is not taken for the lock portal', () async {
    final book = _onlineBook(const [5 * kUnitsPerShe, 9 * kUnitsPerShe, 9 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    await _onlineLock(book);
    final left = BigInt.from(9 * kUnitsPerShe);
    expect(shown(), left);
    // A reserve key of this wallet (its home dest) that is neither the
    // lock's dest nor the vault dest, and was not in the lock's snapshot.
    final other = book.ledger.homeDest(frame, paymentCode: code);
    expect(other, isNot(book.from));
    expect(other, isNot(vaultDest(frame, viewKey: book.id.viewKey)));
    final stake = BigInt.from(5 * kUnitsPerShe);
    book.ledger.setReserveHeldUnits(other, stake);
    expect(shown(), left - stake, reason: 'a stake on another key was taken for the lock portal');
    expect(planned(), left - stake, reason: 'a send uses a stake on another key');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W2: a stake withdraw does not turn a sealed lock portal into a held stake', () async {
    final pi = BigInt.from(kPiSheNanos);
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    final key = book.ledger.homeDest(frame, paymentCode: code);
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    expect(key, isNot(vault));
    // A prior stake of 2 pi on reserve key K, then a sealed lock (snapshot {K: 2 pi}).
    book.ledger.setReserveHeldUnits(key, pi + pi);
    await _onlineLock(book);
    // The lock's portal confirms on the vault dest.
    book.ledger.setReserveHeldUnits(vault, pi);
    // The stake on K matures and is withdrawn.
    book.ledger.releaseReservePrincipalDebit(pi + pi);
    book.ledger.setReserveHeldUnits(key, BigInt.zero);
    // Every mined note the lock did not spend (its funding note, and a pad if it took one).
    final left = _minedFree(book);
    expect(left, greaterThan(BigInt.zero));
    expect(shown(), left, reason: 'the sealed lock portal is not a stake: its coins already left the book');
    expect(planned(), left, reason: 'a send can use every free note');
  }, timeout: const Timeout(Duration(minutes: 5)));


  test('a restored sealed row with no valid snapshot does not release principal', () async {
    final book = _onlineBook();
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    book.ledger.setReserveHeldUnits(vault, BigInt.from(4 * kUnitsPerShe));
    await _onlineLock(book);
    final before = shown();
    expect(before, BigInt.zero, reason: 'the 4 SHE stake holds the other note');
    expect(planned(), before);
    final rows = book.ledger.exportLockDebitRows();
    expect(rows, hasLength(1));
    for (final snap in <Object?>[null, <String, String>{vault: 'x'}]) {
      final row = Map<String, dynamic>.from(rows.single as Map);
      row.remove('reserveSnap');
      if (snap == null) {
        row['reserveAt'] = (4 * kUnitsPerShe).toString();
      } else {
        row['reserveSnap'] = snap;
      }
      book.ledger.restoreSessionLockDebits(<Object?>[row]);
      expect(book.ledger.exportLockDebitRows(), hasLength(1), reason: 'snap=$snap');
      expect(shown(), before, reason: 'a row without a valid snapshot released principal (snap=$snap)');
      expect(planned(), before, reason: 'a send uses principal released by a row without a snapshot (snap=$snap)');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a pending local lock does not peel a recorded sealed portal', () async {
    final oneShe = BigInt.from(kUnitsPerShe);
    final pi = BigInt.from(kPiSheNanos);
    final book = _onlineBook(const [5 * kUnitsPerShe, 5 * kUnitsPerShe, 5 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => book.ledger.plannerSelectableNanos(frame, paymentCode: code);
    final vault = vaultDest(frame, viewKey: book.id.viewKey)!;
    book.ledger.setReserveHeldUnits(vault, oneShe);
    await _onlineLock(book);
    // The sealed lock's portal confirms on the same key.
    book.ledger.setReserveHeldUnits(vault, oneShe + pi);
    final five = BigInt.from(5 * kUnitsPerShe);
    expect(shown(), five - oneShe);
    expect(planned(), five - oneShe);
    // A local book lock: its input stays in the gross, held by its debit.
    await book.ledger.send(
      from: book.from,
      to: book.from,
      nanos: BigInt.from(kPiSheNanos),
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(book.ledger.exportLockDebitRows(), hasLength(2));
    // The pending debit and the 1 SHE stake are the larger-of hold. The
    // sealed portal's pi already left with its spent note.
    final truth = five - _lockDebitNanos();
    expect(shown(), truth, reason: 'the sealed portal was peeled while a local debit is pending');
    expect(planned(), truth, reason: 'a send peels the sealed portal while a local debit is pending');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a sealed lock cannot fund from held notes', () async {
    final book = _onlineBook();
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    // 9 SHE gross, 6 SHE held: 3 SHE is free, less than pi + levy.
    book.ledger.setReserveHeldUnits(book.from, BigInt.from(6 * kUnitsPerShe));
    final free = book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    expect(free, BigInt.from(3 * kUnitsPerShe));
    expect(free < _lockDebitNanos(), isTrue);
    await expectLater(
      _onlineLock(book),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'insufficient')),
    );
    expect(book.pool.posts, isEmpty, reason: 'a lock was funded from notes Spendable holds back');
    expect(book.ledger.exportLockDebitRows(), isEmpty);
    expect(book.ledger.displayedSpendableNanos(frame, paymentCode: code), free);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('S1: a partially released sealed lock row keeps its commits, snapshot and portal keys', () async {
    // BASE-FIX (R111) releases a withdrawn stake from the session rows; R133
    // gave a sealed row inputCommits, reserveSnap and portalKeys. A partial
    // release must lower the amount and keep the rest of the row, or the row
    // turns into a local-path debit and peels Spendable a second time.
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, kUnitsPerShe]);
    addTearDown(book.pool.close);
    await _onlineLock(book);
    _expectFigureIsTruth(book, 'after the lock');
    final before = book.ledger.exportLockDebitRows().single;
    expect((before['commits'] as List), isNotEmpty, reason: 'a sealed row names its posted inputs');
    expect(before['reserveSnap'], isNotNull, reason: 'a sealed row has its snapshot');
    expect((before['portalKeys'] as List?) ?? const [], isNotEmpty, reason: 'a sealed row has its portal keys');
    final release = BigInt.from(kUnitsPerShe);
    book.ledger.releaseReservePrincipalDebit(release);
    final after = book.ledger.exportLockDebitRows().single;
    // W2: the lock's coins already left the book (a realized row): a stake
    // withdraw never takes from its debit, so its portal is never a stake.
    expect(BigInt.parse(after['nanos'] as String), BigInt.parse(before['nanos'] as String));
    expect(after['commits'], before['commits'], reason: 'the release dropped the posted inputs');
    expect(after['reserveSnap'], before['reserveSnap'], reason: 'the release dropped the snapshot');
    expect(after['portalKeys'], before['portalKeys'], reason: 'the release dropped the portal keys');
    expect(after['tags'], before['tags']);
    _expectFigureIsTruth(book, 'after a partial release');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W29 (S1b): a partial release of an unrealized sealed row keeps its commits, snapshot and portal keys', () async {
    // Supply P3-4. S1's row is realized (its coins left the book), so W2
    // skips it and S1 holds for any release code. Here a reorg puts the
    // lock's inputs back on the book unspent: the row is a live hold again,
    // and a partial withdraw releases part of it. Only the amount may change.
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    await _onlineLock(book);
    final sealed = book.ledger.exportLockDebitRows().single;
    final commits = (sealed['commits'] as List).cast<String>();
    expect(commits, isNotEmpty, reason: 'a sealed row names its posted inputs');
    expect(sealed['reserveSnap'], isNotNull);
    expect((sealed['portalKeys'] as List?) ?? const [], isNotEmpty);
    String hexOf(Object? c) {
      if (c is List<int>) return c.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
      return _b64Hex(c);
    }
    // The reorg: the inputs are back, unspent.
    var back = 0;
    for (final n in book.ledger.notes) {
      if (commits.contains(hexOf(n['commit']))) {
        n['spent'] = false;
        back += 1;
      }
    }
    expect(back, commits.length, reason: 'every posted input is on the book again');
    book.ledger.restoreSessionLockDebits(book.ledger.exportLockDebitRows());
    final before = book.ledger.exportLockDebitRows().single;
    final half = BigInt.from(kPiSheNanos ~/ 2);
    book.ledger.releaseReservePrincipalDebit(half);
    final after = book.ledger.exportLockDebitRows().single;
    expect(BigInt.parse(after['nanos'] as String), BigInt.parse(before['nanos'] as String) - half,
        reason: 'an unrealized row releases the withdrawn part');
    expect(after['commits'], before['commits'], reason: 'the release dropped the posted inputs');
    expect(after['reserveSnap'], before['reserveSnap'], reason: 'the release dropped the snapshot');
    expect(after['portalKeys'], before['portalKeys'], reason: 'the release dropped the portal keys');
    expect(after['tags'], before['tags']);
    expect(
      book.ledger.plannerSelectableNanos(frame, paymentCode: code),
      book.ledger.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'Spendable and a send agree after the release',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a padded send after a sealed lock and a sealed lock after a padded send keep Spendable == planner',
      () async {
    // Lock, then send. The send is one note of pay; R100 pads it with a
    // second real note when one is held.
    final a = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, kUnitsPerShe, kUnitsPerShe], _SendingPool());
    addTearDown(a.pool.close);
    await _onlineLock(a);
    _expectFigureIsTruth(a, 'after the lock');
    await _onlineSend(a, she('0.3'));
    expect(a.pool.posts, hasLength(2));
    expect(a.pool.posts.last['kind'], isNot('lock'));
    expect((a.pool.posts.last['vin'] as List).length, 2, reason: 'R100 pads the one-note send to two real inputs');
    _expectFigureIsTruth(a, 'lock then send');
    expect(a.ledger.exportLockDebitRows(), hasLength(1));

    // Send, then lock from a note mined after the send.
    final b = _onlineBook(const [4 * kUnitsPerShe, kUnitsPerShe], _SendingPool());
    addTearDown(b.pool.close);
    await _onlineSend(b, she('0.3'));
    expect((b.pool.posts.last['vin'] as List).length, 2, reason: 'R100 pads the one-note send to two real inputs');
    _expectFigureIsTruth(b, 'after the send');
    final late = sealedNoteOn(b.from, b.seed, 5 * kUnitsPerShe, height: 1);
    b.ledger.rememberNote(late);
    b.pool.addLive(late, 1);
    b.ledger.recheckRestFrameSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    _expectFigureIsTruth(b, 'after the new note');
    await _onlineLock(b);
    expect(b.pool.posts, hasLength(2));
    expect(b.pool.posts.last['kind'], 'lock');
    _expectFigureIsTruth(b, 'send then lock');
    expect(b.ledger.exportLockDebitRows(), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 10)));

  // U3 (WH7-P3-3): a sealed lock is a spender. It holds its inputs and pads
  // from its pick until its post ends, as every other spender does (V2): while
  // the lock is in flight, Spendable leaves them out and no other spender can
  // take them; the hold ends with the post.
  test('U3: a sealed lock holds its inputs from its pick until its post ends', () async {
    final book = _onlineBook(const [5 * kUnitsPerShe, 4 * kUnitsPerShe, 4 * kUnitsPerShe]);
    addTearDown(book.pool.close);
    final frame = book.id.address;
    final code = book.id.paymentCode;
    BigInt shown() => book.ledger.displayedSpendableNanos(frame, paymentCode: code);
    final before = shown();
    final heldAtPost = <String, String?>{};
    BigInt? shownAtPost;
    book.pool.postRawAnswer = (body, nth) {
      for (final n in book.ledger.notes) {
        if ((n['kind'] ?? '') == 'lock') continue;
        heldAtPost[_hexOf(n['commit'])] = n['reservedBy']?.toString();
      }
      shownAtPost = shown();
      return null;
    };
    await _onlineLock(book);
    expect(book.pool.posts, hasLength(1), reason: 'the lock posted');
    final taken = [
      for (final n in book.ledger.notes)
        if (n['spent'] == true && (n['kind'] ?? '') != 'lock') n,
    ];
    expect(taken, hasLength(2), reason: 'the funding note and its pad');
    var takenNanos = BigInt.zero;
    for (final n in taken) {
      final hex = _hexOf(n['commit']);
      expect(heldAtPost[hex], startsWith('send-hold:lock:'), reason: 'input $hex is held by the lock while it posts');
      takenNanos += BigInt.from(n['nanos'] as int);
    }
    expect(shownAtPost, before - takenNanos, reason: 'Spendable leaves out the in-flight inputs');
    for (final n in book.ledger.notes) {
      expect(n['reservedBy']?.toString() ?? '', isNot(startsWith('send-hold:lock:')), reason: 'the hold ends with the post');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// Mined, unspent, non-lock notes: what a send can use with no hold. Change
/// a send or a lock just made has no height and is not in it.
BigInt _minedFree(SealedBook book) {
  var sum = BigInt.zero;
  for (final n in book.ledger.notes) {
    if (n['spent'] == true) continue;
    if (n['height'] is! num) continue;
    if ((n['kind'] ?? '').toString() == 'lock' || n['vaultLock'] == true) continue;
    final v = n['nanos'];
    if (v is int) sum += BigInt.from(v);
  }
  return sum;
}

/// No reserve principal is set, so Spendable is the mined free notes, and
/// a send can use exactly that: no double debit and nothing missed.
void _expectFigureIsTruth(SealedBook book, String when) {
  final frame = book.id.address;
  final code = book.id.paymentCode;
  final shown = book.ledger.displayedSpendableNanos(frame, paymentCode: code);
  expect(shown, _minedFree(book), reason: '$when: Spendable is not the free notes');
  expect(
    book.ledger.plannerSelectableNanos(frame, paymentCode: code),
    shown,
    reason: '$when: Spendable and a send disagree',
  );
}

Future<void> _onlineSend(SealedBook book, BigInt amount) async {
  final other = createIdentity();
  final payee = (ShearLedger()..bindIdentity(other)).homeDest(
    other.address,
    paymentCode: other.paymentCode,
  );
  await book.ledger.sendSpendableSum(
    from: book.from,
    to: payee,
    nanos: amount,
    restFrame: book.id.address,
    paymentCode: book.id.paymentCode,
    spendSeed: book.seed,
    allowPublicHttp: true,
  );
}

String _b64Hex(Object? v) {
  if (v is! Map) return '';
  final raw = v['__b64'];
  if (raw is! String) return '';
  final bytes = base64Decode(raw);
  return bytes.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
}

BigInt _lockDebitNanos() =>
    BigInt.from(kPiSheNanos) + BigInt.from(levyNanos(kPiSheNanos));

/// [SealedNotePool] that also takes a wallet send and records its body (vin,
/// vout, fee) with the lock posts, as the node's send endpoint would.
class _SendingPool extends SealedNotePool {
  @override
  Future<Map<String, dynamic>> mempoolPressure() async => {'depth': 0};

  @override
  Future<Map<String, dynamic>> send({
    required String from,
    required String to,
    Map<String, dynamic>? memoCt,
    String? open,
    String? sig,
    String? portalOpen,
    String? kind,
    String? programId,
    String? choice,
    int? currentEpoch,
    int? epochStartMs,
    String? change,
    String? spendPub,
    String? ephPub,
    List<dynamic>? vin,
    List<dynamic>? vout,
    dynamic excess,
    Map<String, dynamic>? admitProof,
    List<Map<String, dynamic>>? admitProofs,
    String? spendTag,
    int? fee,
    int paintedOwedNanos = 0,
    bool legacyPoolSend = false,
    bool publicConsent = false,
    required String nanosWire,
    String? id,
    String? withdrawNonce,
    String? portalId,
    String? payoutPortalId,
    String? lockAuth,
    String? ownerPub,
    String? vaultLockNote,
    String? fs1,
    int? anchor,
  }) async {
    final body = walletSendBody(
      from: from,
      to: to,
      memoCt: memoCt,
      open: open,
      sig: sig,
      portalOpen: portalOpen,
      kind: kind,
      programId: programId,
      choice: choice,
      currentEpoch: currentEpoch,
      epochStartMs: epochStartMs,
      change: change,
      spendPub: spendPub,
      ephPub: ephPub,
      vin: vin,
      vout: vout,
      excess: excess,
      admitProof: admitProof,
      admitProofs: admitProofs,
      spendTag: spendTag,
      fee: fee,
      paintedOwedNanos: paintedOwedNanos,
      nanosWire: nanosWire,
      id: id,
      withdrawNonce: withdrawNonce,
      portalId: portalId,
      payoutPortalId: payoutPortalId,
      fs1: fs1,
      anchor: anchor,
      lockAuth: lockAuth,
      ownerPub: ownerPub,
      vaultLockNote: vaultLockNote,
    );
    posts.add(body);
    return {
      'ok': true,
      'tx': {'id': 'send-${posts.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'},
    };
  }
}

SealedBook _onlineBook([
  List<int> nanosEach = const [5 * kUnitsPerShe, 4 * kUnitsPerShe],
  SealedNotePool? notePool,
]) {
  final book = SealedBook.fund(nanosEach, notePool: notePool);
  book.ledger.bindChainGenesis(testGenesisHeaderHex());
  return book;
}

Future<void> _onlineLock(SealedBook book) {
  return book.ledger.send(
    from: book.from,
    to: book.from,
    nanos: BigInt.from(kPiSheNanos),
    kind: 'lock',
    lockEpoch: 0,
    restFrame: book.id.address,
    paymentCode: book.id.paymentCode,
    spendSeed: book.seed,
    allowPublicHttp: true,
  );
}

Map<String, dynamic> _coin(
  String dest, {
  required int nanos,
  required int salt,
  required String tag,
}) {
  return {
    'address': dest,
    'dest': dest,
    'kind': 'pot',
    'commit': List<int>.filled(32, salt),
    'noteCommit': List<int>.filled(32, salt + 1),
    'r': List<int>.filled(32, salt + 2),
    'nanos': nanos,
    'height': 1,
    'verified': true,
    'spent': false,
    'spendTag': tag,
  };
}

String _hexOf(Object? raw) {
  if (raw is List) return raw.map((e) => (e as int).toRadixString(16).padLeft(2, '0')).join();
  return raw?.toString() ?? '';
}
