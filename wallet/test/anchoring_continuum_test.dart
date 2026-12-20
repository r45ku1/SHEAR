// Anchoring as painted on the Continuum (owner card, 6 Dec 2026), on the
// phone shell and the desktop shell: one coin of 3 SHE minted at 9, read at
// each tip. Under 9 confirmations it is Unconfirmed; from 9 until its anchor
// (tip 24) its row reads "Anchoring 3 SHE · n blocks" and the Anchoring line
// holds it, with the help text; at 24 the row and the line are gone and the
// coin is Spendable. The ledger figures are anchoring_display_test.dart.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

Future<(ShearLedger, String)> _open(WidgetTester tester, Size size, {required bool android, required int tip}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('shear-anchoring-');
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    await session.setPassword('correct-horse');
  });
  addTearDown(() async {
    await tester.runAsync(() => sessionSavesLanded(session));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final id = session.identity!;
  final ledger = ShearLedger()..bindIdentity(id);
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  ledger.rememberNote({...sealedNoteOn(home, seedOf(id), 3 * kUnitsPerShe), 'height': 9, 'verified': true});
  ledger.scanToTip();
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger,
    biometrics: const NoBiometrics(),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: android,
  ));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  return (ledger, id.address);
}

Finder _anchoringRows() => find.byWidgetPredicate(
      (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('anchoring-row-'),
      skipOffstage: false,
    );

String _text(WidgetTester tester, Finder f) => tester.widget<Text>(f).data ?? '';

void main() {
  for (final (name, size, android) in [('phone', _phone, true), ('desktop', _desktop, false)]) {
    testWidgets('$name: under 9 confirmations the coin is Unconfirmed, with no Anchoring row or line', (tester) async {
      await _open(tester, size, android: android, tip: 12);
      expect(find.byKey(const Key('continuum-unconfirmed'), skipOffstage: false), findsOneWidget);
      expect(find.byKey(const Key('continuum-anchoring'), skipOffstage: false), findsNothing);
      expect(_anchoringRows(), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (tip, left) in [(17, 7), (20, 4), (23, 1)]) {
      testWidgets('$name: tip $tip, 9 deep with no anchor: the row reads Anchoring with $left left, and the line and help show', (tester) async {
        await _open(tester, size, android: android, tip: tip);
        final rows = _anchoringRows();
        expect(rows, findsOneWidget, reason: 'the row stays past 9 confirmations');
        final three = sheText(BigInt.from(3 * kUnitsPerShe));
        expect(_text(tester, rows), 'Anchoring  $three SHE · $left ${left == 1 ? 'block' : 'blocks'}');
        final line = find.byKey(const Key('continuum-anchoring'), skipOffstage: false);
        expect(line, findsOneWidget);
        expect(_text(tester, line), 'Anchoring  $three SHE');
        expect(find.byKey(const Key('continuum-anchoring-help'), skipOffstage: false), findsOneWidget);
        expect(find.byKey(const Key('continuum-unconfirmed'), skipOffstage: false), findsNothing,
            reason: 'Unconfirmed is under 9 confirmations only');
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('$name: tip 24, anchored: no row, no Anchoring line, and the coin is Spendable', (tester) async {
      final (ledger, address) = await _open(tester, size, android: android, tip: 24);
      expect(_anchoringRows(), findsNothing);
      expect(find.byKey(const Key('continuum-anchoring'), skipOffstage: false), findsNothing);
      expect(find.byKey(const Key('continuum-unconfirmed'), skipOffstage: false), findsNothing);
      expect(ledger.pendingTxs(address).where((t) => t.height == 9), isEmpty);
      final spend = tester.widget<Text>(find.byKey(const Key('continuum-spendable'), skipOffstage: false));
      expect(spend.data, contains(sheText(BigInt.from(3 * kUnitsPerShe))));
      await tester.pumpWidget(const SizedBox());
    });
  }
}
