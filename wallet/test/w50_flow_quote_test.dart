// W50: the Flow levy quote hides only the not-ready refusal of the send gate.
// Any other fault while quoting is not swallowed: it reaches the error
// handler, and the levy line never keeps the last amount's fee (no stale
// figure for the new amount).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

/// A ledger whose send gate is open and whose quote answers once, then
/// faults with a StateError that is not the gate's refusal.
class _QuoteLedger extends ShearLedger {
  bool fault = false;

  @override
  StateError? spendGateRefusal(BigInt nanos) => null;

  @override
  Future<int> quoteSendLevyUnits({
    required String restFrame,
    String? paymentCode,
    required BigInt nanos,
    bool memo = false,
  }) async {
    if (fault) throw StateError('quote_fault');
    return 123456;
  }

  @override
  Future<String?> quoteConfirmRecipientShe({
    required String restFrame,
    String? paymentCode,
    required BigInt nanos,
    bool memo = false,
  }) async =>
      fault ? throw StateError('quote_fault') : '1';
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  testWidgets('W50: a quote fault that is not the gate refusal is not swallowed, and the old fee is not left up',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('shear-w50-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('correct-horse');
    });
    final ledger = _QuoteLedger()..bindIdentity(session.identity!);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      biometrics: const NoBiometrics(),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
    ));
    await _settle(tester);
    await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Flow')));
    await _settle(tester);
    final amount = find.byKey(const Key('flow-amount'));
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '1');
    await _settle(tester);
    expect(find.textContaining(RegExp(r'^Fee \d')), findsOneWidget, reason: 'the open gate quotes a levy');
    expect(tester.takeException(), isNull);

    // The same quote the amount field runs, now faulting.
    ledger.fault = true;
    final st = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    // Follows X14: the fault is not swallowed: it is named on the levy line
    // (it was rethrown into the field's unawaited future, where no one saw it).
    await st.refreshFlowFeeNow();
    await _settle(tester);
    expect(find.textContaining(RegExp(r'^Fee \d')), findsNothing, reason: 'the fee of the last quote is not left up');
    expect(find.text('Fee not available: quote_fault'), findsOneWidget, reason: 'a quote fault that is not the gate refusal is not swallowed');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('X14 (FUX P3-9): after a quote fault that is not the gate, the levy line names the failure and nothing is thrown',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('shear-x14-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('correct-horse');
    });
    final ledger = _QuoteLedger()..bindIdentity(session.identity!);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      biometrics: const NoBiometrics(),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
    ));
    await _settle(tester);
    await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Flow')));
    await _settle(tester);
    final amount = find.byKey(const Key('flow-amount'));
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '1');
    await _settle(tester);
    expect(find.textContaining(RegExp(r'^Fee \d')), findsOneWidget);
    // The user types a new amount and the quote faults (not the gate).
    ledger.fault = true;
    await tester.enterText(amount, '2');
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'the fault is handled, not left in an unawaited future');
    final line = tester.widget<Text>(find.byKey(const Key('flow-send-fee'))).data;
    expect(line, 'Fee not available: quote_fault', reason: 'the line names the failure');
    expect(find.text('Fee …'), findsNothing, reason: 'no quote looks in progress');
    // The next amount quotes again once the fault is gone.
    ledger.fault = false;
    await tester.enterText(amount, '3');
    await _settle(tester);
    expect(find.textContaining(RegExp(r'^Fee \d')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
