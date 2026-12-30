// A run of claims belongs to the wallet, not to the page it was begun on: Stop is there as long as it is on, there is
// one at a time, and Stop holds the wallet's own claims back too, until Claim is pressed or the wallet opened again.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_claim_panel.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';

import 'support/qr_test_chain.dart';

void main() {
  setUpAll(() => expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull));

  ({TestChain chain, TestNode node, QrWalletController c}) miner(int shares) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x71);
    final file = testShares(keys, shares, 0x62);
    final chain = TestChain([testLedger(keys)..importMinedShares(file.text)], testRegtest.genesis)..empty(9);
    chain.add(credits: [
      for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
    ]);
    chain.empty(25);
    final node = TestNode(chain);
    final c = testController(testSync(keys)..ledger.importMinedShares(file.text), node);
    addTearDown(c.dispose);
    return (chain: chain, node: node, c: c);
  }

  final claim = find.byKey(const Key('qr-flux-claim')), stop = find.byKey(const Key('qr-flux-claim-stop'));
  Future<void> turn(WidgetTester t, [int ms = 200]) async {
    await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
    await t.pump();
  }

  // Proofs that wait, each for its own gate.
  ({Future<Uint8List> Function(Map<String, Object?>) prove, List<Completer<void>> gates}) gated() {
    final gates = <Completer<void>>[];
    return (
      prove: (_) async {
        final g = Completer<void>();
        gates.add(g);
        await g.future;
        return Uint8List(0);
      },
      gates: gates
    );
  }

  testWidgets('the page is left and entered again during a run: Stop is still there, and Claim is off', (t) async {
    final w = miner(60);
    await t.runAsync(w.c.round);
    final p = gated();
    Widget page() => MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: testBook, prove: p.prove)));
    await t.pumpWidget(page());
    await t.tap(claim);
    await turn(t);
    expect(stop, findsOneWidget, reason: 'control');
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(page());
    final there = t.any(stop), again = t.widget<FilledButton>(claim).onPressed != null;
    w.c.stopClaims();
    p.gates.first.complete();
    await turn(t);
    expect(there, isTrue, reason: 'the run goes on, and can be stopped');
    expect(again, isFalse, reason: 'no second run beside it');
  });

  test('a second run does not take back a Stop', () async {
    final w = miner(130);
    await w.c.round();
    final p = gated();
    final one = w.c.claimAll(fee: testLevy, book: testBook, prove: p.prove);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    w.c.stopClaims();
    final two = w.c.claimAll(fee: testLevy, book: testBook, prove: (_) async => throw StateError('no proof')).then<Object?>((v) => v, onError: (Object e) => e);
    await two;
    for (var i = 0; i < 10; i++) {
      for (final g in p.gates) {
        if (!g.isCompleted) g.complete();
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    expect(await one, hasLength(1), reason: 'told to stop in its first claim');
  });

  test('Stop holds the wallet\'s own claims back too', () async {
    final w = miner(130);
    await w.c.round();
    final p = gated();
    final auto = QrAutoClaim(controller: w.c, levy: testLevy, claim: () => w.c.claim(fee: testLevy, book: testBook, prove: p.prove));
    addTearDown(auto.dispose);
    final run = w.c.claimAll(fee: testLevy, book: testBook, prove: p.prove);
    auto.set(true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    w.c.stopClaims();
    final begun = p.gates.length;
    for (var i = 0; i < 20; i++) {
      for (final g in p.gates.toList()) {
        if (!g.isCompleted) g.complete();
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    await run;
    expect(p.gates.length, begun, reason: 'proofs begun after Stop was pressed');
  });

  testWidgets('"not every proof" is not said any more once nothing is left to claim', (t) async {
    final w = miner(60);
    await t.runAsync(w.c.round);
    var n = 0;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: testBook, prove: (_) async => n++ == 1 ? throw QrError('qr_prover_failed') : Uint8List(0)))));
    String line() => t.widget<Text>(find.byKey(const Key('qr-flux-claim-status'))).data!;
    await t.tap(claim);
    await turn(t, 600);
    expect(line(), contains(kQrClaimSomeUnproved), reason: 'control');
    // The wallet's own claim takes the rest.
    await t.runAsync(() async {
      while (w.c.claimNext.isNotEmpty) {
        await w.c.claim(fee: testLevy, book: testBook, prove: testProve);
      }
      w.node.mine();
      await w.c.round();
      await w.c.round();
    });
    await t.pump();
    expect(w.c.claimable, BigInt.zero, reason: 'control');
    expect(line(), kQrClaimNothing);
  });

  test('Claim ends the hold of the wallet\'s own claims, and so does a new opening', () async {
    final w = miner(130);
    await w.c.round();
    final p = gated();
    final run = w.c.claimAll(fee: testLevy, book: testBook, prove: p.prove);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    w.c.stopClaims();
    p.gates.first.complete();
    expect(await run, hasLength(1));
    expect(w.c.claimsHeld, isTrue);
    final auto = QrAutoClaim(controller: w.c, levy: testLevy, claim: () => w.c.claim(fee: testLevy, book: testBook, prove: testProve));
    addTearDown(auto.dispose);
    auto.set(true);
    w.node.mine();
    await w.c.round();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(auto.claims, 0, reason: 'held, also after a block and with the switch turned on again');
    final again = w.c.claimAll(fee: testLevy, book: testBook, prove: (_) async => throw QrError('qr_prover_failed'));
    await again.then<void>((_) {}, onError: (Object _) {});
    expect(w.c.claimsHeld, isFalse);
    for (var i = 0; i < 40 && auto.claims < 4; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(auto.claims, greaterThan(0), reason: 'the wallet claims by itself again');
    expect(jsonEncode(w.c.sync.toJson()), isNot(contains('claimsHeld')), reason: 'nothing of it is kept');
    expect(miner(26).c.claimsHeld, isFalse);
  });

  testWidgets('the line after Stop is there only for a wallet that claims by itself, and goes with the next Claim', (t) async {
    final w = miner(130);
    await t.runAsync(w.c.round);
    final p = gated();
    Widget page(bool own) => MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: testBook, prove: p.prove, own: own)));
    final held = find.byKey(const Key('qr-flux-claim-held'));
    await t.pumpWidget(page(true));
    expect(held, findsNothing);
    await t.tap(claim);
    await turn(t);
    await t.tap(stop);
    await t.pump();
    p.gates.last.complete();
    await turn(t);
    expect(t.widget<Text>(held).data, kQrClaimOwnHeld);
    await t.pumpWidget(page(false));
    expect(held, findsNothing, reason: 'the wallet claims nothing by itself');
    await t.pumpWidget(page(true));
    await t.tap(claim);
    await turn(t);
    expect(held, findsNothing);
    w.c.stopClaims();
    p.gates.last.complete();
    await turn(t);
  });

  testWidgets('a run whose page was left says on the page entered since how far it is, and what came of it', (t) async {
    final w = miner(60);
    await t.runAsync(w.c.round);
    final gates = <Completer<bool>>[];
    Future<Uint8List> prove(Map<String, Object?> _) async {
      final g = Completer<bool>();
      gates.add(g);
      return await g.future ? Uint8List(0) : throw QrError('qr_prover_failed');
    }

    Widget page() => MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: testBook, prove: prove)));
    String line() => t.widget<Text>(find.byKey(const Key('qr-flux-claim-status'))).data!;
    await t.pumpWidget(page());
    await t.tap(claim);
    await turn(t);
    await t.pumpWidget(const SizedBox());
    gates[0].complete(true);
    await turn(t);
    await t.pumpWidget(page());
    expect(line(), qrClaimProvingLine(1, 3));
    for (var i = 1; i < 3; i++) {
      gates[i].complete(false);
      await turn(t);
    }
    expect(stop, findsNothing);
    expect(line(), contains(kQrClaimSomeUnproved));
  });
}
