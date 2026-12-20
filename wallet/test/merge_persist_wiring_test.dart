// WH F-N28 (M49, M50, M65, M79): the GUI wires the merge hooks. The posting
// hook copies the ledger into the session and waits for a durable write; the
// abort hook is set; the fork point settle uses the same durable write.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

void main() {
  testWidgets('the app sets the merge hooks; posting makes the ledger\'s records durable in the session', (tester) async {
    final dir = Directory.systemTemp.createTempSync('shear-merge-wiring-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() => session.loadOrCreate());
    final ledger = ShearLedger();
    await tester.pumpWidget(ShearWalletApp(session: session, ledger: ledger, skipPoolSync: true));
    await tester.pump();
    expect(ledger.onMergePosting, isNotNull, reason: 'M49');
    expect(ledger.onMergeAborted, isNotNull, reason: 'M79');
    expect(ledger.durablePersist, isNotNull);

    // Not sealed yet: a durable write cannot land, so the post must not go (M65).
    Object? refused;
    await tester.runAsync(() async {
      try {
        await ledger.onMergePosting!();
      } catch (e) {
        refused = e;
      }
    });
    expect(refused, isA<StateError>(), reason: 'persistDurable, not persist');

    // Sealed: the hook writes the ledger's records (M50: _rememberLedger first).
    final id = createIdentity();
    session.identity = id;
    await tester.runAsync(() => session.setPassword('test-pass-1'));
    ledger.restoreSessionMerges([
      {'key': 'k-wiring', 'state': 'posting', 'inputCommits': <String>[]},
    ]);
    ledger.bindIdentity(id);
    final own = ledger.newDest(id.address, paymentCode: id.paymentCode);
    ledger.restoreBodyScan(required: false, scanTo: 5, leaves: const <String, dynamic>{});
    await tester.runAsync(() => ledger.onMergePosting!());
    final again = ShearSession(store: session.store);
    await tester.runAsync(() => again.unlock('test-pass-1'));
    expect(again.rememberedMerges.map((m) => m['key']), contains('k-wiring'));
    // The save copies the stealth map and the proven leaf rows (WH F-N39 M84, M94).
    expect(again.rememberedStealth.keys, contains(own));
    expect(again.rememberedBodyLeaves, isNotNull);
  });

  test('the login restores the stealth map, the proven rows with the cursor, and applies a pending fork point (WH F-N39 M83 M93 M94, VS-R8-3)', () {
    // The login block of the app (no widget login fixture exists): each call in order.
    final src = File('lib/main.dart').readAsStringSync();
    final restoreDests = src.indexOf('ledger.restoreDests(session.rememberedDests);');
    expect(restoreDests, greaterThan(0));
    expect(src.indexOf('ledger.restoreStealthDests(session.rememberedStealth);', restoreDests), greaterThan(restoreDests));
    final scan = src.indexOf('ledger.restoreBodyScan(', restoreDests);
    expect(scan, greaterThan(restoreDests));
    final scanCall = src.substring(scan, src.indexOf(');', scan));
    expect(scanCall, contains('leaves: session.rememberedBodyLeaves'));
    expect(src.indexOf('ledger.applyPendingForkPoint();', scan), greaterThan(scan));
  });
}
