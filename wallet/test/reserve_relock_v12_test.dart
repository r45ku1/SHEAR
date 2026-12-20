// Epoch-end relock (owner P1, 11 Dec 2026): "Lock full funds" relocks the
// matured vault funds. It withdraws the matured leaves and then locks again
// from those withdrawn coins only. Before this fix the button counted the
// vault position and called the ordinary Lock, which is funded from
// Spendable: the holder's free coins went into new locks and the matured
// coins stayed in the vault.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show ShearWalletApp;
import 'package:shear_wallet/reserve_relock.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_fs1.dart' show Fs1Native;
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show builtLockFeeNanos, postedKindFee;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_withdraw.dart';

import 'support/flux_root.dart';
import 'support/scanned_book.dart';
import 'support/sealed_book.dart';
import 'support/spend_chain.dart';

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

final _pi = BigInt.from(kPiSheNanos);

/// One π lock leaf of portal [portalId] (lock index 0), in epoch [epoch].
/// `nanos` is the leaf's principal as a lock row carries it, so the vault
/// position the old handler counted reads 2 π for two leaves.
Map<String, Object?> _leaf({required String portalId, required int epoch}) {
  final scalar = scalarBytes(randomScalar());
  final blind = scalarBytes(randomScalar());
  return {
    'kind': 'lock',
    'scalar': scalar,
    'blind': blind,
    'note': vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: 0),
    'unlock': 0,
    'amount': kPiSheNanos,
    'nanos': kPiSheNanos,
    'epochs': <int>[epoch],
    'withdrawPeriod': epoch,
    'portalId': portalId,
    'lockIndex': 0,
  };
}

class _RelockPool extends ShearPoolClient with ServesGenesisHeader {
  _RelockPool(this.flux, this.tranches)
      : super(
          baseUrl: 'http://127.0.0.1:9',
          http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
        );

  final Map<String, dynamic> flux;
  final Map<String, List<Map<String, Object?>>> tranches;
  final List<Map<String, dynamic>> posts = [];

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => fluxWithRoots(flux);

  @override
  Future<Map<String, dynamic>> reserveTrancheBook() async => {
        'ok': true,
        'tranches': [
          for (final entry in tranches.entries)
            for (final row in entry.value) {...row, 'portalId': entry.key},
        ],
      };

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    return {'ok': true, 'id': 'wd-relock'};
  }
}

class _Wallet {
  _Wallet(this.session, this.ledger, this.reserve, this.pool, this.dir, this.hostHex);
  final ShearSession session;
  final ShearLedger ledger;
  final ShearReserve reserve;
  final _RelockPool pool;
  final Directory dir;
  final String hostHex;

  String get planDir => '${dir.path}${Platform.pathSeparator}vote';
}

/// A wallet with two π leaves of one portal in [leafEpoch] (chain epoch 1,
/// its clock over) and a Spendable coin of 3 π: enough for the old handler
/// to fund two new locks from Spendable. [hostNanos]: that coin's units
/// instead; null: no Spendable coin at all.
Future<_Wallet> _open(WidgetTester tester, {required int leafEpoch, int? hostNanos = 3 * kPiSheNanos}) async {
  expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  late ShearSession session;
  final dir = Directory.systemTemp.createTempSync('shear-relock-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  await tester.runAsync(() async {
    session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('relock-pass-1');
    session.answerPublicNode();
    await session.persist();
  });
  final ident = session.identity!;
  final spend = hexToBytes(ident.seedHex);
  final portal = portalsFromSeed(spend, 1).first['portalId'] as String;
  final leaves = [_leaf(portalId: portal, epoch: leafEpoch), _leaf(portalId: portal, epoch: leafEpoch)];
  final host = hostNanos == null
      ? null
      : attachAdmitPub(
          sealCoinbaseNote(hostNanos, dest20: Uint8List(20)..[0] = 3, kind: 'pot'),
          spendSeed: spend,
        );
  final pool = _RelockPool({
    'pubs': [if (host != null) host['admitPub']],
    'commits': [if (host != null) host['commit']],
    'anchors': [
      if (host != null) {'height': 32, 'n': 1},
    ],
    'spendTags': <Object>[],
  }, {
    portal: [
      for (final leaf in leaves)
        {'commit': _hex((leaf['note'] as Uint8List).sublist(32, 64)), 'epoch': leafEpoch, 'remainMs': 0},
    ],
  });
  addTearDown(pool.close);
  final ledger = ShearLedger(pool: pool)..bindIdentity(ident);
  bindTestSpendChain(ledger);
  ledger.noteLiveHeight(40);
  ledger.settleTo(40);
  final home = ledger.homeDest(ident.address, paymentCode: ident.paymentCode);
  if (host != null) {
    host['height'] = 1;
    host['verified'] = true;
    host['address'] = home;
    host['dest'] = home;
    ledger.rememberNote(host);
  }
  for (final leaf in leaves) {
    ledger.rememberNote(Map<String, dynamic>.from(leaf));
  }
  ledger.scanToTip();
  final dest = vaultDest(ident.address, viewKey: ident.viewKey)!;
  final now = DateTime.now().millisecondsSinceEpoch;
  final reserve = ShearReserve()
    ..currentEpoch = 1
    ..epochStartMs = now - 4 * kReserveEpochMs;
  reserve.portal(dest)
    ..staked = 2 * kPiSheNanos
    ..joined = true;
  final w = _Wallet(session, ledger, reserve, pool, dir, host == null ? '' : _hex(host['commit'] as List<int>));
  await _pumpApp(tester, w);
  return w;
}

Future<void> _until(WidgetTester tester, bool Function() ok, String why) async {
  for (var i = 0; i < 300 && !ok(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
  expect(ok(), isTrue, reason: why);
}

Future<void> _pumpApp(WidgetTester tester, _Wallet w) async {
  await tester.pumpWidget(ShearWalletApp(
    session: w.session,
    ledger: w.ledger,
    reserve: w.reserve,
    startUnlocked: true,
    skipPoolSync: false,
  ));
  await tester.pump();
  await _until(tester, () => find.byType(NavigationBar).evaluate().isNotEmpty, 'no wallet');
  await tester.tap(find.text('Vortex'));
  await tester.pump();
  await tester.pump();
}

String _snacks(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.bySubtype<Text>()))
    .map((t) => t.data ?? '')
    .join(' | ');

/// The epoch-end choice: Lock again, the wallet password twice, Lock full funds.
Future<void> _pressLockFullFunds(WidgetTester tester) async {
  final again = find.byKey(const Key('reserve-epoch-end-lock'));
  await _until(tester, () => again.evaluate().isNotEmpty, 'no epoch-end choice');
  await tester.ensureVisible(again);
  await tester.tap(again);
  await tester.pump();
  await tester.enterText(find.byKey(const Key('reserve-epoch-end-pass-1')), 'relock-pass-1');
  await tester.enterText(find.byKey(const Key('reserve-epoch-end-pass-2')), 'relock-pass-1');
  await tester.pump();
  final confirm = find.byKey(const Key('reserve-epoch-end-lock-confirm'));
  await tester.ensureVisible(confirm);
  await tester.tap(confirm);
  await tester.pump();
  await _until(
    tester,
    () =>
        find.byKey(const Key('reserve-relock-sign')).evaluate().isNotEmpty ||
        find.byKey(const Key('reserve-sign')).evaluate().isNotEmpty ||
        _snacks(tester).isNotEmpty,
    'Lock full funds showed no dialog and no snack',
  );
}

Future<void> _close(WidgetTester tester, _Wallet w) async {
  w.ledger.pool?.close();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
}

void main() {
  testWidgets('Lock full funds withdraws the matured leaves, makes no Spendable-funded lock, and the relock survives a reload',
      (tester) async {
    final w = await _open(tester, leafEpoch: 0);
    final ident = w.session.identity!;
    expect(w.ledger.spendableOwnedNanos(ident.address, paymentCode: ident.paymentCode), greaterThan(BigInt.zero),
        reason: 'control: Spendable is not zero');
    expect(relockMaturedLeaves(w.ledger.pickableNotes, w.reserve.currentEpoch), 2, reason: 'control: two matured leaves');

    await _pressLockFullFunds(tester);
    // RED before the fix: the old handler opened the Spendable deposit dialog.
    expect(find.byKey(const Key('reserve-sign')), findsNothing, reason: 'no Spendable-funded lock is offered: ${_snacks(tester)}');
    expect(find.byKey(const Key('reserve-relock-sign')), findsOneWidget, reason: _snacks(tester));
    final copy = tester.widget<Text>(find.byKey(const Key('reserve-relock-sign-copy'))).data ?? '';
    expect(copy, contains('Withdraw 2 matured locks'));
    expect(copy, contains('lock again from the withdrawn coins only'));
    expect(copy, contains('Lock fee ${formatSheFromNanos(builtLockFeeNanos())} SHE each, from the withdrawn coins'));
    expect(copy, contains('Withdraw fee ${formatSheFromNanos(postedKindFee('withdraw', nanos: kPiSheNanos))} SHE each'));
    expect(copy, contains('cover 1 of 2 locks after the lock fees. The rest stays Spendable.'));

    await tester.tap(find.byKey(const Key('reserve-relock-sign-accept')));
    await tester.pump();
    await _until(tester, () => w.pool.posts.isNotEmpty || _snacks(tester).isNotEmpty, 'nothing posted and no snack');
    await _until(tester, () => w.pool.posts.isNotEmpty, 'the matured withdraw was not posted: ${_snacks(tester)}');
    expect(w.pool.posts.where((b) => b['kind'] == 'lock'), isEmpty, reason: 'no lock is posted from Spendable');
    expect(w.pool.posts.single['kind'], 'withdraw', reason: 'step 1 is the matured withdraw');
    expect(w.pool.posts.single['nanos'], 2 * kPiSheNanos, reason: 'both matured leaves are withdrawn');

    // The signed intent is on disk: the payout note of that withdraw and
    // nothing else is the relock's money.
    final payout = w.ledger.notes.where((n) => n['kind'] == 'withdraw' && n['payoutOf'] != null).single;
    final record = loadRelockRecord(w.planDir);
    expect(record, isNotNull, reason: 'the relock is saved');
    expect(record!.matured, 2);
    expect(record.locked, 0);
    expect(record.payouts.map((p) => p.commit), [_hex(payout['commit'] as List<int>)]);
    expect(record.payouts.single.nanos, 2 * kPiSheNanos);
    expect(record.changes, isEmpty);
    expect(record.payouts.map((p) => p.commit), isNot(contains(w.hostHex)), reason: 'the Spendable fee host is not relock money');
    final view = relockViewOf(record, w.ledger.notes, usable: w.ledger.usableNote, maturedNow: 0);
    expect(view.want, 1, reason: 'two withdrawn π cover one lock after the lock fees');
    expect(view.readyInputs, isEmpty, reason: 'the payout is not mined yet');
    expect(view.next, RelockStep.wait);
    await tester.pump();
    expect(find.byKey(const Key('reserve-relock-pending')), findsOneWidget);

    // A reload reads the relock back from disk; it is still pending and no
    // lock was posted in the meantime.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await _pumpApp(tester, w);
    await _until(tester, () => find.byKey(const Key('reserve-relock-pending')).evaluate().isNotEmpty,
        'the pending relock was lost across the reload');
    expect(tester.widget<Text>(find.byKey(const Key('reserve-relock-pending'))).data, contains('2 of 2 matured locks withdrawn, 0 locked again'));
    expect(w.pool.posts.where((b) => b['kind'] == 'lock'), isEmpty);
    await _close(tester, w);
  }, timeout: const Timeout(Duration(minutes: 8)));

  testWidgets('Lock full funds with nothing matured says so and does nothing', (tester) async {
    final w = await _open(tester, leafEpoch: 1);
    expect(relockMaturedLeaves(w.ledger.pickableNotes, w.reserve.currentEpoch), 0, reason: 'control: the leaves are in the current epoch');
    await _pressLockFullFunds(tester);
    // RED before the fix: the old handler counted the 2 π vault position and
    // opened the Spendable deposit dialog.
    expect(find.byKey(const Key('reserve-sign')), findsNothing);
    expect(find.byKey(const Key('reserve-relock-sign')), findsNothing);
    expect(_snacks(tester), contains(kRelockNoneMatured));
    expect(w.pool.posts, isEmpty, reason: 'nothing is posted');
    expect(loadRelockRecord(w.planDir), isNull, reason: 'nothing is saved');
    await _close(tester, w);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // Owner ruling (12 Dec): the relock's lock fee comes from the withdrawn
  // coins, the withdraw fee from Spendable. A book whose Spendable cannot pay
  // the first withdraw's fee is told so and keeps no relock: before this a
  // "Relock pending" was saved and retried the withdraw for ever.
  final withdrawFee = postedKindFee('withdraw', nanos: 2 * kPiSheNanos);
  for (final c in <({String name, int? host})>[
    (name: 'no Spendable note', host: null),
    // The post's own rule: the host's units must be above the fee.
    (name: 'a Spendable note of exactly the withdraw fee', host: withdrawFee),
  ]) {
    testWidgets('Lock full funds with ${c.name} for the withdraw fee says so and saves no relock', (tester) async {
      final w = await _open(tester, leafEpoch: 0, hostNanos: c.host);
      expect(relockMaturedLeaves(w.ledger.pickableNotes, w.reserve.currentEpoch), 2, reason: 'control: two matured leaves');
      await _pressLockFullFunds(tester);
      // Every fault is listed, so the red run names each one. Where the sign
      // dialog opens it is signed, as a user would, to show what is kept.
      final faults = <String>[];
      if (find.byKey(const Key('reserve-relock-sign')).evaluate().isNotEmpty) {
        faults.add('the relock sign dialog opened');
        await tester.tap(find.byKey(const Key('reserve-relock-sign-accept')));
        await tester.pump();
        await _until(tester, () => _snacks(tester).isNotEmpty, 'the signed relock showed no snack');
      }
      await tester.pump();
      if (!_snacks(tester).contains(kReserveWithdrawFeeShort)) faults.add('no withdraw fee line: ${_snacks(tester)}');
      if (loadRelockRecord(w.planDir) != null) faults.add('a relock record was saved');
      if (find.byKey(const Key('reserve-relock-pending')).evaluate().isNotEmpty) faults.add('Relock pending is shown');
      if (w.pool.posts.isNotEmpty) faults.add('${w.pool.posts.length} posts');
      expect(faults, isEmpty);
      await _close(tester, w);
    }, timeout: const Timeout(Duration(minutes: 8)));
  }

  test('the plan locks what the withdrawn coins cover after the lock fees, never more than the matured leaves', () {
    final levy = builtLockFeeNanos();
    final two = planRelock(matured: 2, proceeds: [_pi, _pi], levyPerLock: levy);
    expect(two.locks, 1, reason: 'two π pay one lock and its fee, not two');
    expect(two.remainderNanos, _pi - BigInt.from(levy), reason: 'the rest stays Spendable');
    final stubs = planRelock(
      matured: 2,
      proceeds: [_pi + BigInt.from(levy), _pi + BigInt.from(levy) + BigInt.one],
      levyPerLock: levy,
    );
    expect(stubs.locks, 2, reason: 'arrival stubs that pay both fees relock both leaves');
    expect(planRelock(matured: 1, proceeds: [_pi * BigInt.from(3)], levyPerLock: levy).locks, 1,
        reason: 'never more locks than matured leaves');
    expect(planRelock(matured: 1, proceeds: [_pi], levyPerLock: levy).locks, 0, reason: 'one π cannot pay a lock and its fee');
    expect(planRelock(matured: 0, proceeds: const [], levyPerLock: levy).locks, 0);
  });

  test('the next step looks only at the relock payouts and its own lock change', () {
    List<int> c(int b) => List<int>.filled(32, b);
    final record = RelockRecord(epoch: 1, matured: 2, payouts: [
      RelockPayout(tx: 'wd-a', commit: _hex(c(1)), nanos: 2 * kPiSheNanos, leaves: 2),
    ]);
    bool mined(Map<String, dynamic> n) => n['height'] is int && n['spent'] != true;
    final other = <String, dynamic>{'commit': c(9), 'nanos': 5 * kPiSheNanos, 'height': 1};
    final payout = <String, dynamic>{'commit': c(1), 'kind': 'withdraw', 'payoutOf': 'wd-a'};
    final waiting = relockViewOf(record, [other, payout], usable: mined, maturedNow: 0);
    expect(waiting.next, RelockStep.wait, reason: 'an unmined payout waits; the 5 π Spendable note is never used');
    expect(waiting.readyInputs, isEmpty);
    payout['height'] = 3;
    payout['verifiedNanos'] = 2 * kPiSheNanos;
    final ready = relockViewOf(record, [other, payout], usable: mined, maturedNow: 0);
    expect(ready.next, RelockStep.lock);
    expect(ready.readyInputs, [_hex(c(1))]);
    record.locked = 1;
    final done = relockViewOf(record, [other, payout], usable: mined, maturedNow: 0);
    expect(done.next, RelockStep.done, reason: 'the one lock two π pay is made');
    expect(relockDoneCopy(done), 'Relock done: 1 of 2 locks locked again. The rest stays Spendable.');
    // A withdraw the chain dropped takes its payout with it: withdraw again.
    final dropped = relockViewOf(RelockRecord(epoch: 1, matured: 2, payouts: record.payouts), [other], usable: mined, maturedNow: 2);
    expect(dropped.next, RelockStep.withdraw);
  });

  test('a saved relock reads back the same after a reload, and clears', () {
    final dir = Directory.systemTemp.createTempSync('shear-relock-file-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final planDir = '${dir.path}${Platform.pathSeparator}vote';
    final record = RelockRecord(
      epoch: 4,
      matured: 3,
      payouts: [RelockPayout(tx: 'wd-1', commit: 'ab' * 32, nanos: kPiSheNanos + 7, leaves: 1)],
      changes: ['cd' * 32],
      locked: 1,
    );
    saveRelockRecord(planDir, record);
    final back = loadRelockRecord(planDir);
    expect(back, isNotNull);
    expect(back!.toJson(), record.toJson());
    if (!Platform.isWindows) {
      expect(File(relockPath(planDir)).statSync().mode & 0x1ff, 0x180, reason: 'owner-only, as the vote plan');
    }
    clearRelockRecord(planDir);
    expect(loadRelockRecord(planDir), isNull);
    File(relockPath(planDir)).writeAsStringSync('{"kind":"relock","v":1,"matured":"2"}');
    expect(loadRelockRecord(planDir), isNull, reason: 'a malformed file is no relock');
  });

  // Written against the onlyInputs parameter postReserveDeposit needs (see
  // lib/reserve_relock.dart). Without it the pick takes the 3 π Spendable
  // note first in book order, and that note is no longer free.
  test('step 2 locks from the withdrawn coins only; every other Spendable note stays free', () async {
    final book = SealedBook.fund([3 * kPiSheNanos, 2 * kPiSheNanos]);
    addTearDown(book.pool.close);
    final ledger = book.ledger;
    ledger.bindChainGenesis(testGenesisHeaderHex());
    ledger.markSpendableReadForTest();
    ledger.scanToTip();
    final other = ledger.notes.firstWhere((n) => n['nanos'] == 3 * kPiSheNanos);
    final proceeds = ledger.notes.firstWhere((n) => n['nanos'] == 2 * kPiSheNanos);
    final otherHex = _hex(other['commit'] as List<int>);
    final proceedsHex = _hex(proceeds['commit'] as List<int>);
    final record = RelockRecord(epoch: 1, matured: 2, payouts: [
      RelockPayout(tx: 'wd-1', commit: proceedsHex, nanos: 2 * kPiSheNanos, leaves: 2),
    ]);
    final view = relockViewOf(record, ledger.notes, usable: ledger.usableNote, maturedNow: 0);
    expect(view.next, RelockStep.lock, reason: 'control: the withdrawn coins are confirmed');
    expect(view.readyInputs, [proceedsHex]);
    final reserve = ShearReserve()
      ..currentEpoch = 1
      ..epochStartMs = DateTime.now().millisecondsSinceEpoch - 60000;
    final result = await postRelockLock(
      ledger,
      reserve: reserve,
      record: record,
      view: view,
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      dest: vaultDest(book.id.address, viewKey: book.id.viewKey)!,
      depth: 0,
      spendSeed: book.seed,
      local: false,
      publicIpConsent: true,
    );
    expect(result.posted, isTrue, reason: result.remark);
    expect(book.pool.posts.single['kind'], 'lock');
    expect(record.locked, 1);
    final otherNow = ledger.notes.firstWhere((n) => n['commit'] is List<int> && _hex(n['commit'] as List<int>) == otherHex);
    expect(noteFree(otherNow), isTrue, reason: 'the Spendable note is neither an input nor a pad');
    final usedNow = ledger.notes.firstWhere((n) => n['commit'] is List<int> && _hex(n['commit'] as List<int>) == proceedsHex);
    expect(noteFree(usedNow), isFalse, reason: 'the withdrawn coins fund the lock');
    expect(record.changes, hasLength(1), reason: 'the lock change stays relock money');
    final after = relockViewOf(record, ledger.notes, usable: ledger.usableNote, maturedNow: 0);
    expect(after.readyInputs, isNot(contains(otherHex)));
    expect(after.next, RelockStep.done);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('onlyInputs: the lock takes the named note; a larger Spendable note is neither picked nor padded', () async {
    // Book order: the larger 5 π note first, so the unrestricted pick takes
    // it, and the 1 π note is a pad candidate.
    final book = _namedBook([5 * kPiSheNanos, 2 * kPiSheNanos, kPiSheNanos]);
    final ledger = book.ledger;
    Map<String, dynamic> row(int nanos) => ledger.notes.firstWhere((n) => n['nanos'] == nanos);
    String hexOf(Map<String, dynamic> n) => _hex(n['commit'] as List<int>);
    final big = hexOf(row(5 * kPiSheNanos));
    final named = hexOf(row(2 * kPiSheNanos));
    final small = hexOf(row(kPiSheNanos));
    final spendableBefore = book.spendableUnits;
    expect(ledger.lockFreeNanosOf([named]), BigInt.from(2 * kPiSheNanos), reason: 'the cover is the named note alone');
    final result = await _namedDeposit(book, [named]);
    expect(result.posted, isTrue, reason: result.remark);
    expect(book.pool.posts.single['kind'], 'lock');
    Map<String, dynamic> now(String hex) =>
        ledger.notes.firstWhere((n) => n['commit'] is List<int> && _hex(n['commit'] as List<int>) == hex);
    // RED before the fix: the pick took the 5 π note first in book order.
    expect(noteFree(now(big)), isTrue, reason: 'the larger Spendable note is not an input');
    expect(noteFree(now(small)), isTrue, reason: 'no Spendable note is a pad');
    expect(noteFree(now(named)), isFalse, reason: 'the named note funds the lock');
    expect(spendableBefore, 8 * kPiSheNanos, reason: 'control: the figure read before the lock');
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('onlyInputs short of cover: the shortfall sentence, nothing signed or posted', () async {
    final book = _namedBook([5 * kPiSheNanos, kPiSheNanos]);
    final ledger = book.ledger;
    final named = _hex(ledger.notes.firstWhere((n) => n['nanos'] == kPiSheNanos)['commit'] as List<int>);
    final need = BigInt.from(kPiSheNanos + builtLockFeeNanos() + 1);
    final result = await _namedDeposit(book, [named]);
    expect(result.posted, isFalse);
    // RED before the fix: the 5 π Spendable note covered the lock and it posted.
    expect(
      result.remark,
      lockFundingShortfall(LockFundingPlan(
        sources: const [],
        from: null,
        consolidate: false,
        haveNanos: BigInt.from(kPiSheNanos),
        needNanos: need,
      )),
    );
    expect(book.pool.posts, isEmpty, reason: 'nothing reaches the node');
    expect(ledger.notes.where((n) => n['kind'] == 'lock'), isEmpty, reason: 'nothing is signed');
    for (final n in ledger.notes) {
      expect(noteFree(n), isTrue, reason: 'no note is held or spent');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// A funded book that has read in this process, on the test chain.
SealedBook _namedBook(List<int> nanosEach) {
  final book = SealedBook.fund(nanosEach);
  addTearDown(book.pool.close);
  book.ledger.bindChainGenesis(testGenesisHeaderHex());
  book.ledger.markSpendableReadForTest();
  book.ledger.scanToTip();
  return book;
}

Future<ReserveDepositResult> _namedDeposit(SealedBook book, List<String> onlyInputs) => postReserveDeposit(
      ledger: book.ledger,
      reserve: ShearReserve()
        ..currentEpoch = 1
        ..epochStartMs = DateTime.now().millisecondsSinceEpoch - 60000,
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      dest: vaultDest(book.id.address, viewKey: book.id.viewKey)!,
      nanos: BigInt.from(kPiSheNanos),
      depth: 0,
      spendSeed: book.seed,
      local: false,
      publicIpConsent: true,
      onlyInputs: onlyInputs,
    );
