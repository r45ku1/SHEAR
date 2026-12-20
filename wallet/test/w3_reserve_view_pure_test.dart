// W3 (FUX r9 P2-F, combined-1120 round 11): the Reserve view gates its
// stake claim on the chain plan (vaultClaimPlan) and asks it on every build.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/verified_chain.dart';

void main() {
  // W3 (round 11): the Reserve view asks the chain plan on every build, so
  // the plan it reads must be a pure read: drawing the view never changes the
  // book (a page height the checked chain disproves is settled by the sync
  // and by the claim post, never by a frame).
  testWidgets('W3: drawing the Reserve view leaves the book as it is', (tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('p2f-gui-pure-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    final id = session.identity!;
    final seed = hexToBytes(id.seedHex);
    final ledger = ShearLedger()..bindIdentity(id);
    // A checked header at 11 (the fixture pin).
    final chain = VerifiedChain(pinHeight: 11);
    await tester.runAsync(() => chain.verify(ledger, 11));
    ledger.spendSeed = seed;
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(sealedNoteOn(home, seed, kUnitsPerShe, height: 11));
    // A row whose page height names a block hash the checked header 11 is not.
    final row = ledger.notes.last;
    row['height'] = 11;
    row['pageBlock'] = 'ab' * 32;
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Vortex'));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('reserve-yours-box')), findsOneWidget, reason: 'control: the Reserve view was drawn');
    expect(row['pageBlock'], 'ab' * 32, reason: 'a frame does not settle the book');
    expect(row['height'], 11, reason: 'a frame does not settle the book');
    // Control: the row is one a settle changes.
    ledger.settlePageHeights();
    expect(row['pageBlock'], '', reason: 'control: a settle reads this row');
    expect(row['height'], isNull, reason: 'control: the checked chain disproves this page height');
  });
}
