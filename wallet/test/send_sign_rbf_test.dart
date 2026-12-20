// C-1085 and C-1086. The Closure tab has "RBF every send". A send asks
// when that box is off, then shows the Sign screen before anything is posted.
// Reject leaves the send unsent. Sign is what posts.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/she_figure.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

void main() {
  testWidgets('Closure offers RBF every send, off until the user turns it on', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('rbf-closure-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    expect(session.rbfEverySend, isFalse);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Closure')));
    await tester.pump();
    final box = find.byKey(const Key('rbf-every-send'));
    expect(box, findsOneWidget);
    expect(find.text('RBF every send'), findsOneWidget);
    final tile = tester.widget<SwitchListTile>(box);
    expect(tile.value, isFalse);
    await tester.ensureVisible(box);
    await tester.pump();
    await tester.tap(box);
    await tester.pump();
    expect(session.rbfEverySend, isTrue);
  });

  testWidgets('an unchecked RBF box asks, and Reject does not post the send', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('rbf-reject-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    expect(session.rbfEverySend, isFalse);
    final ident = session.identity!;
    final pool = _QuietPool();
    addTearDown(pool.close);
    final ledger = _ThrowFundLedger(pool: pool)..bindIdentity(ident);
    ledger.viewSecret = ident.viewKey;
    final seed = seedOf(ident);
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(ident.address, paymentCode: ident.paymentCode);
    final note = sealedNoteOn(from, seed, 2 * kUnitsPerShe, height: 8);
    ledger.rememberNote(note);
    pool.addLive(note, 8);
    ledger.noteLiveHeight(8 + ShearLedger.spendableConfirmations);
    ledger.settleTo(8 + ShearLedger.spendableConfirmations);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(ident.address, paymentCode: ident.paymentCode);
    final bobId = createIdentity();
    final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(bobId.address, paymentCode: bobId.paymentCode);
    final wire = parseSheDecimalToNanos('0.2');
    expect(wire, isNotNull);
    final asked = BigInt.parse(wire!);
    final quoted = await tester.runAsync(() {
      return ledger.quoteSendSign(
        restFrame: ident.address,
        paymentCode: ident.paymentCode,
        nanos: asked,
        to: bob,
        walletMayReplace: false,
      );
    });
    expect(quoted, isNotNull);
    expect(quoted!.amountNanos, asked);
    expect(quoted.feeNanos, greaterThan(BigInt.zero));
    expect(quoted.spendingNanos, asked + quoted.feeNanos);
    expect(quoted.inputs, isNotEmpty);
    expect(quoted.walletMayReplace, isFalse);

    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Flow')));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'To (she1, ssa1, or shear1)'), bob);
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.2');
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('reserve-unprivate-accept')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('rbf-send-prompt')), findsOneWidget);
    await tester.tap(find.byKey(const Key('rbf-send-no')));
    await tester.pump();
    await _untilFound(tester, find.byKey(const Key('send-sign')));
    expect(find.byKey(const Key('send-sign')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-to')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-amount')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-spending')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-fee')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-rate')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-inputs')), findsOneWidget);
    expect(find.byKey(const Key('send-sign-outputs')), findsOneWidget);
    expect(find.text('Reject'), findsOneWidget);
    expect(find.text('Sign'), findsOneWidget);
    expect(
      tester.widget<SheText>(find.byKey(const Key('send-sign-fee'))).data,
      contains(sheText(quoted.feeNanos)),
    );
    expect(
      tester.widget<SheText>(find.byKey(const Key('send-sign-rate'))).data,
      contains(quoted.feeRateText),
    );
    expect(
      tester.widget<SheText>(find.byKey(const Key('send-sign-spending'))).data,
      contains(sheText(quoted.spendingNanos)),
    );
    expect(
      tester.widget<SheText>(find.byKey(const Key('send-sign-to'))).data,
      contains(bob),
    );
    await tester.tap(find.byKey(const Key('send-sign-reject')));
    await tester.pump();
    await _untilGone(tester, find.byKey(const Key('send-sign')));
    expect(find.byKey(const Key('send-sign')), findsNothing);
    expect(ledger.throws, 0);
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    expect(state.debugFlowSending, isFalse);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _untilFound(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }
}

Future<void> _untilGone(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (finder.evaluate().isNotEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }
}

class _ThrowFundLedger extends ShearLedger {
  _ThrowFundLedger({super.pool});

  int throws = 0;

  @override
  BigInt? fundFromPaintedContinuumNanos(
    String restFrame, {
    String? paymentCode,
    required BigInt needNanos,
  }) {
    throws += 1;
    throw StateError('fund_threw');
  }
}

class _QuietPool extends SealedNotePool {
  @override
  Future<Map<String, dynamic>> mempoolPressure() async => {'depth': 0};
}
