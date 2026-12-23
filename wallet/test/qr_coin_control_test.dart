// Automatic coin control on mainnet (Owner report, 21 Dec 2026, heights 1041-1043): a pool miner's
// wallet holds many coins under 0.5 SHE, and every transaction spends at most two. Sending 1 SHE
// said "This amount needs more than two of your coins in one send. Send a smaller amount first."
// and one lock of pi SHE said "These locks would take more than two of your coins. Lock fewer at a
// time." The user must never have to merge coins by hand (Owner rulings of 21 Dec 2026):
//
// - a send two coins cannot pay goes in up to 4 transactions in the next block;
// - a lock (one transaction carries it whole) has the wallet merge coins two into one, as many at
//   once as the step needs, wait for an anchor to hold the merged coins, and go on by itself until
//   the lock is handed in;
// - a send the Privacy VPN makes (one transaction, controller.send) starts the merging and says so;
// - while open at the tip with more than 8 coins, the wallet merges its smallest by itself.
//
// Over the real QrWalletController, QrWalletSync, Send form and Vortex panel, with blocks the test
// makes (support/qr_test_chain.dart) and a stand-in node and prover.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_history.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  ({QrWalletKeys keys, TestChain chain, TestNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to}) wallet(int coins, {int seed = 0x31}) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final payeeKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed + 1);
    final payee = testLedger(payeeKeys);
    final chain = testChainWith(keys, List.filled(coins, _coin), others: [payee]);
    final node = TestNode(chain);
    return (keys: keys, chain: chain, node: node, c: testController(testSync(keys), node), payee: payee, to: qrMainPayCode(payeeKeys, addressIndex: 0));
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'done';
  }

  // The block takes what the node holds; then enough empty blocks for an anchor to hold it.
  Future<void> landAndAnchor(TestChain chain, TestNode node, QrWalletController c) async {
    node.mine();
    chain.empty(chain.height + qrAnchorMinDepth + qrAnchorStep);
    await c.round();
  }

  String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('Send 1 SHE from ten coins of 0.35 SHE: two transactions in the next block, the payee gets exactly 1 SHE', (tester) async {
    final w = wallet(10);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.spendable, _coin * BigInt.from(10));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: w.c, book: testBook, prove: testProve)))));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '1');
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
    expect(text(tester, 'flow-send-result'), isNot(kQrSendManyNotes));
    expect(text(tester, 'flow-send-result'), qrSendDoneLine(2, testLevy));
    expect(w.node.handed.length, 2, reason: 'two transactions, both for the next block: no wait');
    expect(w.node.handed.every((i) => i['kind'] == 0), isTrue);
    await tester.runAsync(() => landAndAnchor(w.chain, w.node, w.c));
    expect(testHeld(w.payee), testShe, reason: 'the payee gets exactly what was typed, in two notes');
    expect(testHeld(w.c.sync.ledger), _coin * BigInt.from(10) - testShe - testLevy * BigInt.two, reason: 'the wallet keeps the rest less two levies');
  });

  testWidgets('One lock of pi SHE from ten coins of 0.35 SHE: the wallet merges by itself, step by step, and then locks', (tester) async {
    final w = wallet(10, seed: 0x41);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: testBook, prove: testProve)))));
    expect(text(tester, 'reserve-lock-total'), 'Total: 3.14159265358 SHE in 1 lock, 1 vote.');
    await tester.ensureVisible(find.byKey(const Key('reserve-lock')));
    await tester.tap(find.byKey(const Key('reserve-lock')));
    // The step's merges are built two at a time with the screen let draw in between: the frames
    // in between are pumped here, as the app's own frames come.
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(text(tester, 'reserve-lock-status'), isNot(kQrLockManyCoins), reason: 'the live refusal');
    expect(text(tester, 'reserve-lock-status'), kQrLockMerging, reason: 'it says the coins are being merged for this lock');
    expect(text(tester, 'reserve-lock-status'), isNot(contains('Lock fewer')));
    // Nine coins make up pi SHE and the levies; nine coins come down to two in three steps of
    // 4, 2 and 1 merges, all in the next block each time. Each step goes a drawn 1 to 16 blocks
    // after an anchor holds the last one's coins (round 1, PA-1).
    expect(w.node.handed.length, 4, reason: 'the first step: four merges at once');
    final steps = <int>[w.node.handed.length];
    for (var i = 0; i < 12 && w.c.sync.ledger.locks.live.isEmpty; i++) {
      await tester.runAsync(() => landAndAnchor(w.chain, w.node, w.c));
      if (w.node.handed.isNotEmpty) steps.add(w.node.handed.length);
    }
    expect(steps, [4, 2, 1, 1], reason: 'three steps of merges, then the lock in one transaction');
    expect(w.c.sync.ledger.locks.live.length, 1, reason: 'the lock is the chain\'s');
    expect(w.c.sync.ledger.locks.live.single.value, qrLockUnits[0]);
    expect(testHeld(w.c.sync.ledger), _coin * BigInt.from(10) - qrLockUnits[0] - testLevy * BigInt.from(8), reason: '7 merges and the lock, one levy each');
  });

  test('A send of one transaction (the Privacy VPN pays this way) that two coins cannot pay starts the merging and says so', () async {
    final w = wallet(10, seed: 0x51);
    await w.c.round();
    final said = await refusal(w.c.send(to: w.to, amount: testShe, fee: testLevy, book: testBook, prove: testProve));
    expect(said, isNot('qr_spend_many_notes'));
    expect(said, 'qr_spend_merging');
    expect(w.node.handed, isNotEmpty, reason: 'the merges for it are on their way');
    await landAndAnchor(w.chain, w.node, w.c);
    // The merged coin is kept until the drawn blocks have passed (1 to 16): asked again before
    // that, the send still says the wallet is merging.
    for (var i = 0; i < 20 && w.c.coinGoal != null; i++) {
      w.chain.empty(w.chain.height + 1);
      await w.c.round();
    }
    expect(w.c.coinGoal, isNull);
    // Once merged, the same send goes as one transaction.
    w.node.handed.clear();
    final made = await w.c.send(to: w.to, amount: testShe, fee: testLevy, book: testBook, prove: testProve);
    expect(made.spent.length, lessThanOrEqualTo(2));
    expect(w.node.handed.length, 1);
    w.c.dispose();
  });

  test('Open at the tip with more than 8 coins, the wallet merges its smallest by itself; History says Coins merged', () async {
    final w = wallet(12, seed: 0x61);
    await w.c.round();
    expect(w.node.handed, isEmpty, reason: 'not the moment the wallet opens: the user may be about to send');
    // After a few quiet minutes at the tip (a round every 10 s; 5 to 10 minutes, drawn), it
    // merges by itself, one pair at a time.
    for (var i = 0; i < 70 && w.node.handed.isEmpty; i++) {
      await w.c.round();
    }
    expect(w.node.handed, isNotEmpty, reason: 'twelve coins: background merges');
    final merges = w.node.handed.length;
    expect(merges, 1, reason: 'one at a time, never a burst');
    // Never more than half the coins' value held at once.
    expect(w.c.spendable! * BigInt.two, greaterThanOrEqualTo(_coin * BigInt.from(12)));
    await landAndAnchor(w.chain, w.node, w.c);
    final rows = qrHistoryRows(w.c.sync.ledger);
    final merged = rows.where((r) => r.kind == 'Coins merged').toList();
    expect(merged.length, merges);
    expect(rows.where((r) => r.kind == kQrHistorySent), isEmpty, reason: 'a merge pays nobody: it is no Sent row');
    w.c.dispose();
  });

  test('The lock refusal never tells a user with one lock to lock fewer', () {
    expect(kQrLockManyCoins, isNot(contains('fewer')));
  });
}
