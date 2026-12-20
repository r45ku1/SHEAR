// Send all (owner card 26 Nov) on the send screen: the line reads
// "Send all  (X SHE after the fee)" with X the real planner's figure
// ([ShearLedger.sendAllQuote]), a tap puts that exact amount in the field,
// and when a block changes Spendable the line and the filled field follow.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

/// Lets the send-all plan (an Isolate.run) land and the screen repaint.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
  }
  await tester.pump();
}

void main() {
  testWidgets('Send all: the line names the planner\'s figure, a tap fills the exact amount, and a block moves both',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('shear-send-all-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('correct-horse');
    });
    final id = session.identity!;
    final ledger = ShearLedger()..bindIdentity(id);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      biometrics: const NoBiometrics(),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
    ));
    await _settle(tester);
    final flowTab = find.byType(NavigationDestination).at(kTabs.indexOf('Flow'));
    await tester.tap(flowTab);
    await _settle(tester);
    expect(find.byKey(const Key('flow-send-all')), findsNothing, reason: 'nothing Spendable: no send-all line');

    // Text the parser refuses shows no levy figure, as the fee line shows no
    // quote for it.
    String levyLine() => tester
            .widget<Text>(find.byWidgetPredicate((w) => w is Text && (w.data ?? '').startsWith('Flow levy')))
            .data ??
        '';
    final amountField = find.byKey(const Key('flow-amount'));
    await tester.ensureVisible(amountField);
    await tester.enterText(amountField, '1.2.3');
    await _settle(tester);
    expect(levyLine().contains(RegExp(r'\d')), isFalse, reason: 'refused text shows a levy figure: ${levyLine()}');
    expect(levyLine(), 'Flow levy … Hash bonuses stay on the found block.');
    expect(tester.widget<Text>(find.byKey(const Key('flow-send-fee'))).data, 'Fee …');
    await tester.enterText(amountField, '');
    await _settle(tester);
    // FUX25-2: an empty box is not refused text. The levy does not depend on
    // an amount, so it shows. C-708: it is the levy a one-coin send posts (its
    // 3+1 body as the chain weighs it), not the 100 floor no send pays now.
    expect(levyLine(), 'Flow levy 0.00000000143 SHE. Hash bonuses stay on the found block.',
        reason: 'the levy line shows what a one-coin send pays');

    // Sixteen real sealed notes reach Spendable.
    final seed = seedOf(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    await tester.runAsync(() async {
      for (var i = 0; i < 16; i++) {
        ledger.rememberNote(sealedNoteOn(dest, seed, kUnitsPerShe + i * 1234567, height: 1 + i % 8));
      }
      final tip = 16 + ShearLedger.spendableConfirmations;
      ledger.noteLiveHeight(tip);
      ledger.settleTo(tip);
      ledger.scanToTip();
      ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    });
    await tester.tap(flowTab);
    await _settle(tester);
    final q = (await tester.runAsync(() => ledger.sendAllQuote(id.address, paymentCode: id.paymentCode)))!;
    expect(q.payNanos + q.feeNanos, ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode));
    final line = find.byKey(const Key('flow-send-all'));
    expect(line, findsOneWidget, reason: 'a send-all line once Spendable is planned');
    final text = tester.widget<Text>(find.descendant(of: line, matching: find.bySubtype<Text>())).data;
    expect(text, 'Send all  (${formatSheFromNanos(q.payNanos.toInt())} SHE after the fee)');
    expect(text, sendAllLine(q.payNanos));

    await tester.ensureVisible(line);
    await tester.tap(line);
    await _settle(tester);
    final amount = find.byKey(const Key('flow-amount'));
    // Owner card 30 Nov: the field takes the full text its line shows.
    expect(tester.widget<TextField>(amount).controller!.text, sheText(q.payNanos),
        reason: 'the field holds the exact figure, to the nano');
    expect(text, 'Send all  (${tester.widget<TextField>(amount).controller!.text} SHE after the fee)',
        reason: 'the field and its line show the figure in one form');
    expect(parseSheDecimalToNanos(tester.widget<TextField>(amount).controller!.text), q.payNanos.toString());

    // A block: a new note is received and Spendable grows. The follow ends in
    // the Spendable read and a shell repaint (here the tab redraw).
    await tester.runAsync(() async {
      ledger.rememberNote(sealedNoteOn(dest, seed, 3 * kUnitsPerShe, height: 8));
      final tip = ledger.bookTip + 1;
      ledger.noteLiveHeight(tip);
      ledger.settleTo(tip);
      ledger.scanToTip();
      ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    });
    await tester.tap(flowTab);
    await _settle(tester);
    final q2 = (await tester.runAsync(() => ledger.sendAllQuote(id.address, paymentCode: id.paymentCode)))!;
    expect(q2.payNanos, greaterThan(q.payNanos), reason: 'the block raised Spendable');
    final text2 = tester.widget<Text>(find.descendant(of: line, matching: find.bySubtype<Text>())).data;
    expect(text2, sendAllLine(q2.payNanos), reason: 'the line follows the block');
    expect(tester.widget<TextField>(amount).controller!.text, sheText(q2.payNanos),
        reason: 'a field still holding the send-all figure follows it');
    await tester.pumpWidget(const SizedBox());
  });
}
