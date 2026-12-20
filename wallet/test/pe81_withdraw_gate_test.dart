// PE-81: the Withdraw control and its handler ask one question, "may a
// withdraw be posted". The node (crypto/reserve_vault.js withdraw and
// verifyReservePayout, arrivalEpochOpen) takes a withdraw once a lock's
// epoch is behind the chain epoch, even while a newer epoch is open. So a
// lock whose epoch ended is offered Withdraw and the tap opens the sign
// dialog, never an "epoch still open" refusal; and where the handler would
// refuse, no Withdraw is shown.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show consensusUnlockPeriod, vaultLockBlindBytes, vaultLockLeafBytes, vaultLockOwnerBytes;

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Future<void> _until(WidgetTester tester, bool Function() ok, String why, {int tries = 160}) async {
  for (var i = 0; i < tries && !ok(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
  expect(ok(), isTrue, reason: why);
}

/// One mined pi lock whose leaf carries [epochs], the node reading chain
/// epoch [chainEpoch] ([epochOver]: its clock is past the epoch length),
/// sealed at [tip] (below the period-1 start by default, so no claim is due).
Future<({ShearLedger ledger, ShearReserve reserve, VaultClaimPlan? plan, int now})> _open(
  WidgetTester tester, {
  required List<int> epochs,
  int chainEpoch = 1,
  bool epochOver = false,
  int tip = kVaultPeriodBlocks - 40,
}) async {
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('pe81-withdraw-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    session.answerPublicNode();
    await session.persist();
  });
  final id = session.identity!;
  final seed = hexToBytes(id.seedHex);
  final pool = SealedNotePool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  final owner = vaultLockOwnerBytes(seed, 0);
  final blind = vaultLockBlindBytes(seed, 0, kPiSheNanos, kReserveEpochMs);
  final unlock = consensusUnlockPeriod(0);
  final leaf = vaultLockLeafBytes(kPiSheNanos, owner, blind, unlock);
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
    'amount': kPiSheNanos,
    'epochs': epochs,
  });
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  final dest = vaultDest(id.address, viewKey: id.viewKey)!;
  final plan = vaultClaimPlan(ledger, seed: seed, dest: dest);
  final now = DateTime.now().millisecondsSinceEpoch;
  final reserve = ShearReserve();
  reserve.applyRemotePortal(dest, {
    'chainEpoch': chainEpoch,
    'chainEpochStartMs': epochOver ? now - kReserveEpochMs - 60000 : now - 60000,
    'accrued': 0,
    'projected': 0,
    'staked': 0,
    'idle': 0,
    'elapsedMs': 60000,
  });
  ownPortalFigures(reserve, ledger, dest);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger,
    reserve: reserve,
    startUnlocked: true,
    skipPoolSync: false,
  ));
  await tester.pump();
  await _until(tester, () => find.byType(NavigationBar).evaluate().isNotEmpty, 'no wallet');
  await tester.tap(find.text('Vortex'));
  await tester.pump();
  await tester.pump();
  return (ledger: ledger, reserve: reserve, plan: plan, now: now);
}

Future<void> _close(WidgetTester tester, ShearLedger ledger) async {
  ledger.pool?.close();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
}

String _snacks(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.bySubtype<Text>()))
    .map((t) => t.data ?? '')
    .join(' | ');

/// Taps Withdraw, enters the wallet password once, and waits for the sign dialog or a snack bar.
Future<void> _tapWithdraw(WidgetTester tester) async {
  final withdraw = find.byKey(const Key('reserve-withdraw'));
  await tester.ensureVisible(withdraw);
  await _until(tester, () => tester.widget<FilledButton>(withdraw).onPressed != null, 'the Withdraw control is not ready');
  await tester.tap(withdraw);
  await tester.pump();
  await _until(
    tester,
    () => find.byKey(const Key('reserve-withdraw-pass')).evaluate().isNotEmpty
        || find.byKey(const Key('reserve-withdraw-sign')).evaluate().isNotEmpty
        || _snacks(tester).isNotEmpty,
    'the tap showed neither the password nor the dialog nor a snack',
  );
  if (find.byKey(const Key('reserve-withdraw-pass')).evaluate().isNotEmpty) {
    await tester.enterText(find.byKey(const Key('reserve-withdraw-pass')), 'test-pass-1');
    await tester.pump();
    await tester.tap(find.byKey(const Key('reserve-withdraw-pass-confirm')));
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const Key('reserve-withdraw-sign')).evaluate().isNotEmpty || _snacks(tester).isNotEmpty,
      'the password did not open the sign dialog or a snack',
    );
  }
}

void main() {
  testWidgets('PE-81: a lock whose epoch ended, in a new open epoch, is offered Withdraw and the tap opens the sign dialog', (tester) async {
    final w = await _open(tester, epochs: const [0], chainEpoch: 1);
    expect(w.plan, isNull, reason: 'control: no claim is due');
    expect(w.reserve.epochIsOver(w.now), isFalse, reason: 'control: the current epoch is open');
    expect(reserveLeafEpochEnded(w.ledger.notes, w.reserve.currentEpoch), isTrue, reason: 'control: the leaf epoch is over');
    expect(find.byKey(const Key('reserve-withdraw')), findsOneWidget, reason: 'the chain takes this withdraw, so it is offered');
    expect(find.text('Lock full funds for another epoch?'), findsOneWidget);
    expect(find.text('Withdraw all?'), findsOneWidget);
    await _tapWithdraw(tester);
    final shown = _snacks(tester);
    expect(shown, isNot(contains('epoch is still open')), reason: 'the offered withdraw is not refused: $shown');
    expect(find.text('Sign Reserve withdraw'), findsOneWidget, reason: 'the tap opens the sign dialog: $shown');
    await tester.tap(find.byKey(const Key('reserve-withdraw-sign-cancel')));
    await tester.pump();
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  testWidgets('PE-81 reverse: a lock in the current open epoch shows no Withdraw', (tester) async {
    final w = await _open(tester, epochs: const [1], chainEpoch: 1);
    expect(w.plan, isNull, reason: 'control: no claim is due');
    expect(w.reserve.epochIsOver(w.now), isFalse);
    expect(reserveLeafEpochEnded(w.ledger.notes, w.reserve.currentEpoch), isFalse);
    expect(reserveWithdrawOpen(w.reserve, w.ledger.notes, nowMs: w.now), isFalse, reason: 'the handler would refuse this withdraw');
    expect(find.byKey(const Key('reserve-withdraw')), findsNothing, reason: 'nothing the handler refuses is offered');
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  testWidgets('PE-81: the current epoch over by its clock offers Withdraw and the tap opens the sign dialog', (tester) async {
    final w = await _open(tester, epochs: const [1], chainEpoch: 1, epochOver: true);
    expect(w.plan, isNull, reason: 'control: no claim is due');
    expect(w.reserve.epochIsOver(w.now), isTrue, reason: 'control: the epoch reads over');
    expect(find.byKey(const Key('reserve-withdraw')), findsOneWidget);
    await _tapWithdraw(tester);
    expect(find.text('Sign Reserve withdraw'), findsOneWidget, reason: _snacks(tester));
    await tester.tap(find.byKey(const Key('reserve-withdraw-sign-cancel')));
    await tester.pump();
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // r46b VS46-5 (carried from round 46): the handler keeps its own refusal
  // (main.dart _reserveWithdraw, the PE-81 guard). The book can change
  // between the paint and the tap (a reorg drops the ended lock and the lock
  // sits in the open epoch): the tap then refuses with the epoch-open line
  // and opens no sign dialog. Without the guard it opened the sign dialog
  // and went on to post a withdraw on an open lock.
  testWidgets('PE-81: a lock no longer withdrawable at the tap is refused by the handler with the epoch-open line',
      (tester) async {
    final w = await _open(tester, epochs: const [0], chainEpoch: 1);
    expect(w.plan, isNull, reason: 'control: no claim is due');
    final withdraw = find.byKey(const Key('reserve-withdraw'));
    expect(withdraw, findsOneWidget, reason: 'control: the ended lock is offered Withdraw');
    await tester.ensureVisible(withdraw);
    await _until(tester, () => tester.widget<FilledButton>(withdraw).onPressed != null, 'the Withdraw control is not ready');
    // The control as painted; the book changes before the tap, with no
    // repaint in between.
    final tap = tester.widget<FilledButton>(withdraw).onPressed!;
    for (final n in w.ledger.notes) {
      if ((n['kind'] ?? '') == 'lock' && n['epochs'] is List) n['epochs'] = <int>[1];
    }
    expect(reserveWithdrawOpen(w.reserve, w.ledger.notes, nowMs: DateTime.now().millisecondsSinceEpoch), isFalse,
        reason: 'control: the handler\'s predicate now refuses');
    tap();
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const Key('reserve-withdraw-sign')).evaluate().isNotEmpty || _snacks(tester).isNotEmpty,
      'the tap showed neither the dialog nor a snack',
    );
    final shown = _snacks(tester);
    final dialog = find.byKey(const Key('reserve-withdraw-sign')).evaluate().isNotEmpty;
    if (dialog) {
      await tester.tap(find.byKey(const Key('reserve-withdraw-sign-cancel')));
      await tester.pump();
    }
    expect(dialog, isFalse, reason: 'the handler opened the sign dialog for a lock in the open epoch: $shown');
    expect(shown, contains(reserveEpochStillOpenCopy()), reason: 'the refusal names the open epoch');
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('PE-81: one predicate; open when a lock epoch is behind the chain epoch or the epoch clock is over', () {
    final seed = Uint8List.fromList(List<int>.filled(32, 7));
    final owner = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, kPiSheNanos, kReserveEpochMs);
    final unlock = consensusUnlockPeriod(0);
    List<Map<String, dynamic>> lock(int epoch) => [
          <String, dynamic>{
            'kind': 'lock',
            'note': vaultLockLeafBytes(kPiSheNanos, owner, blind, unlock),
            'scalar': owner,
            'blind': blind,
            'height': 38,
            'unlock': unlock,
            'amount': kPiSheNanos,
            'epochs': <int>[epoch],
          },
        ];
    final r = ShearReserve();
    final now = DateTime.now().millisecondsSinceEpoch;
    r.applyRemotePortal('', {'chainEpoch': 2, 'chainEpochStartMs': now - 60000});
    expect(r.currentEpoch, 2, reason: 'control');
    expect(reserveWithdrawOpen(r, lock(1), nowMs: now), isTrue, reason: 'epoch 1 ended, epoch 2 open');
    expect(reserveWithdrawOpen(r, lock(2), nowMs: now), isFalse, reason: 'the lock epoch is open');
    expect(reserveWithdrawOpen(r, const [], nowMs: now), isFalse, reason: 'no lock');
    expect(reserveWithdrawOpen(r, lock(2), nowMs: now + kReserveEpochMs), isTrue, reason: 'the epoch clock is over');
    expect(reserveWithdrawOpen(r, const [], nowMs: now + kReserveEpochMs), isFalse, reason: 'over, nothing locked');
    expect(reserveWithdrawOpen(r, const [], nowMs: now + kReserveEpochMs, lockedNanos: kPiSheNanos), isTrue,
        reason: 'over, with a portal balance');
  });
}
