// One tap on Claim claims all of Claimable (Owner report, 21 Dec 2026: each tap claimed only a
// piece, so a pool miner had to tap again and again and could not tell whether it went). A
// claim carries at most 26 shares (crypto/qr/dins.js CLAIM_SLOTS), and claims chain freely: each
// may name any of the last 73 claim roots (crypto/qr/ledger.js freshHeights), so one tap builds,
// proves and hands in as many as Claimable needs, all for the next block. Owner ruling of 21 Dec
// 2026: the Claimable figure drops at once by the claims on their way (as Spendable does for
// sends, C-1223 P8), a line says "Claimed X SHE, waiting for a block", and Pending stays the
// chain's (C-519): it shows the claimed coins when their block comes.
//
// Over the real QrWalletController and QrWalletSync and the Claim control, with blocks the test
// makes (support/qr_test_chain.dart) and a stand-in node and prover.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrKindClaim;
import 'package:shear_wallet/qr/qr_claim_panel.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _credit = BigInt.from(1000000000); // 0.01 SHE a share

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  ({TestChain chain, TestNode node, QrWalletController c}) miner(int shares) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x71);
    final file = testShares(keys, shares, 0x62);
    final maker = testLedger(keys)..importMinedShares(file.text);
    final chain = TestChain([maker], testRegtest.genesis);
    chain.empty(9);
    chain.add(credits: [
      for (var i = 0; i < shares; i++) {'amount': _credit, 'commitment': file.cms[i]},
    ]);
    chain.empty(25);
    final sync = testSync(keys);
    sync.ledger.importMinedShares(file.text);
    final node = TestNode(chain);
    return (chain: chain, node: node, c: testController(sync, node));
  }

  String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('60 shares: one tap hands in every claim (26 + 26 + 8) for the next block; Claimable drops at once and the line says so', (tester) async {
    final w = miner(60);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    final all = _credit * BigInt.from(60);
    expect(w.c.claimable, all, reason: 'control');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: testBook, prove: testProve))));
    await tester.tap(find.byKey(const Key('qr-flux-claim')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
    expect(w.node.handed.length, 3, reason: 'one tap: every claim Claimable needs');
    expect(w.node.handed.every((i) => i['kind'] == qrKindClaim), isTrue, reason: 'claims');
    final claimed = all - testLevy * BigInt.from(3);
    expect(text(tester, 'qr-flux-claim-status'), 'Claimed ${sheText(claimed)} SHE, waiting for a block.');
    expect(qrClaimableFigure(w.c), '0 SHE', reason: 'Claimable drops at once by the claims on their way');
    expect(w.c.claimable, all, reason: 'the chain\'s own figure is unchanged until the block');
    expect(w.c.pending, BigInt.zero, reason: 'Pending stays the chain\'s (C-519)');
    expect(tester.widget<FilledButton>(find.byKey(const Key('qr-flux-claim'))).onPressed, isNull, reason: 'nothing left to claim');
    // The block comes: the chain moves the claimed coins to Pending, and Claimable is 0 by itself.
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    expect(w.c.claimable, BigInt.zero);
    expect(w.c.pending, claimed);
    expect(qrClaimableFigure(w.c), '0 SHE');
  });

  testWidgets('a claim the node asks to wait for is tried again by itself after the wait, not given up', (tester) async {
    final w = miner(30);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    w.node.answerOf = (n) => n == 1 ? const QrSubmitAnswerWait() : null;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: testBook, prove: testProve))));
    await tester.tap(find.byKey(const Key('qr-flux-claim')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    expect(w.node.asked.length, 2, reason: 'control: the second was asked and told to wait');
    // The node lets a link hand in one more every 10 s once its burst is used.
    await tester.pump(const Duration(seconds: 11));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(w.node.handed.length, 2, reason: '26 + 4 shares, the second after the wait');
    expect(text(tester, 'qr-flux-claim-status'), startsWith('Claimed '));
  });
}

/// The node's answer when a link's hand-ins come too fast (sentinel/src/wallet_service.js).
class QrSubmitAnswerWait extends QrSubmitAnswer {
  const QrSubmitAnswerWait() : super(false, 'wallet_submit_rate');
}
