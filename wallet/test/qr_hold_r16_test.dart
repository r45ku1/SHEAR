// Round 16 of the review lanes on what the wallet holds for a transaction it built (22 Dec 2026), after
// qr_hold_r15_test.dart: the ballot tag shown again to make way for the other one, near the end of a ballot.
// The other findings of the round are held where their rigs are: qr_outbox_test.dart,
// qr_outbox_api_test.dart and qr_privacy_vpn_away_test.dart.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_reserve_build.dart' show qrReserveChoices;
import 'package:shear_wallet/qr/qr_send_panel.dart' show qrParseShe;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel, qrVoteFaultLine;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_test_chain.dart';

BigInt _she(String text) => qrParseShe(text)!;

typedef _Wallet = ({TestChain chain, TestNode node, QrWalletController c});

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  // A wallet with one coin of each of `coins`, all under an anchor at block 25; its waits are the shortest.
  _Wallet wallet(List<BigInt> coins, {required int seed}) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final chain = testChainWith(keys, coins);
    final node = TestNode(chain);
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (_) async {},
      pick: (_) => 0,
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    return (chain: chain, node: node, c: c);
  }

  Future<int> vote(_Wallet w, String choice, {Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve}) =>
      w.c.vote(lock: w.c.sync.ledger.locks.live.single.position, choice: choice, fee: testLevy, book: testBook, prove: prove);

  List<int> castOf(_Wallet w) => w.c.sync.ledger.locks.live.single.cast;

  Future<void> at(_Wallet w, int height) async {
    w.chain.empty(height);
    await w.c.round();
    expect(w.c.sync.ledger.height, height, reason: 'control');
  }

  Future<void> mineUntil(_Wallet w, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      w.node.mine();
      await w.c.round();
    }
    expect(done(), isTrue, reason: 'control: waited for');
  }

  // A lock of 5.17 SHE that shows `choice` under one tag, and beside its new leaf that same tag again, with
  // another choice the node refused: hand-in 2.
  Future<void> shownAgain(_Wallet w, String choice, String other) async {
    await w.c.round();
    await w.c.lock(locks: 1, unit: 1, fee: testLevy, book: testBook, prove: testProve);
    w.node.mine();
    await at(w, 50);
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'control');
    w.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'mempool_full') : null;
    expect(await vote(w, choice), 1, reason: 'control');
    final byte = qrReserveChoices.indexOf(choice);
    await mineUntil(w, () => castOf(w).contains(byte));
    // It is not proved a second time once it can land no more.
    await vote(w, other, prove: testProveBut({for (var i = 1; i < 99; i++) i}));
    await mineUntil(w, () => w.node.asked.length == 3);
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    for (var i = 0; i < 100 && w.c.handedTxs.isNotEmpty; i++) {
      await at(w, w.chain.height + 1);
    }
    expect(w.c.handedTxs, isEmpty, reason: 'control: it can land no more');
    expect(w.node.asked, hasLength(3), reason: 'control');
    expect(castOf(w), unorderedEquals([0, byte]), reason: 'control');
  }

  int endOf(_Wallet w) => w.c.sync.ledger.locks.lastVoteBlock(w.c.sync.ledger.locks.voteEpoch!)!;

  // The first height from which a second vote can not follow any more in this ballot.
  int lateIn(_Wallet w) {
    final end = endOf(w);
    var h = w.chain.height;
    while (qrVoteCanFollow(h, end)) {
      h += 1;
    }
    expect(h, lessThan(end - 2), reason: 'control: one vote could still be cast');
    return h;
  }

  final voteCoins = [_she('8'), testShe * BigInt.two, testShe * BigInt.two];

  String said(WidgetTester tester, String key) {
    final found = find.byKey(Key(key));
    return tester.any(found) ? tester.widget<Text>(found).data ?? '' : '';
  }

  test('VS-R16-3 / FUX-R16-6: the vote shown is not cast again when the other can no longer follow in this ballot: no levy is paid for nothing', () async {
    final w = wallet(voteCoins, seed: 0x10);
    await shownAgain(w, 'up', 'hold');
    final all = testHeld(w.c.sync.ledger);
    await at(w, lateIn(w));
    expect(w.c.votesAsked(w.c.sync.ledger.locks.live.single, 'up'), isNull);
    expect(await vote(w, 'up'), 0);
    expect(w.node.asked, hasLength(3));
    expect(w.c.votesQueued, 0);
    expect(w.c.voteFaults, ['qr_vote_too_late']);
    expect(qrVoteFaultLine('qr_vote_too_late'), contains('not cast in this ballot'));
    await at(w, w.chain.height + 1);
    expect(w.node.asked, hasLength(3));
    expect(testHeld(w.c.sync.ledger), all);
    // Another choice is not held back: each tag of it is owed.
    expect(w.c.votesAsked(w.c.sync.ledger.locks.live.single, 'down'), 2);
  });

  test('VS-R16-3: nor when it was asked for in time and could not go until then: that is said, and as closed once the ballot is', () async {
    // After the lock and its first vote: more than one levy, less than two.
    final w = wallet([_she('5.17') + testLevy + BigInt.from(2500)], seed: 0x12);
    await shownAgain(w, 'up', 'hold');
    expect(await vote(w, 'up'), 0, reason: 'control: no coin for both');
    expect(w.c.votesQueued, 2, reason: 'control');
    expect(w.c.voteFaults, isEmpty, reason: 'control');
    await at(w, lateIn(w));
    expect(w.c.votesQueued, 0);
    expect(w.c.voteFaults, ['qr_vote_too_late']);
    await at(w, endOf(w) + 1);
    expect(w.c.voteFaults, ['qr_vote_ballot_closed']);
    expect(w.node.asked, hasLength(3));
  });

  testWidgets('FUX-R17-2: the page says of which choice a vote was given up for being too late, whatever the box shows', (tester) async {
    final w = wallet([_she('5.17') + testLevy + BigInt.from(2500)], seed: 0x16);
    await tester.runAsync(() async {
      await shownAgain(w, 'up', 'hold');
      await vote(w, 'up');
      await at(w, lateIn(w));
    });
    expect(w.c.voteFaults, ['qr_vote_too_late'], reason: 'control');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: testBook, prove: testProve)))));
    // The box starts at Hold.
    expect(said(tester, 'reserve-vote-fault'), allOf(contains('for Up'), contains('not cast in this ballot'), isNot(contains('this choice'))));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('VS-R16-3 / FUX-R16-6: the page offers no vote then, and says that the other one is not cast in this ballot', (tester) async {
    final w = wallet(voteCoins, seed: 0x14);
    await tester.runAsync(() => shownAgain(w, 'hold', 'up'));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: testBook, prove: testProve)))));
    expect(said(tester, 'reserve-vote-status'), contains('2 votes can be cast'), reason: 'control');
    await tester.runAsync(() => at(w, lateIn(w)));
    await tester.pump();
    expect(said(tester, 'reserve-vote-status'), allOf(contains('not cast in this ballot'), isNot(contains('can be cast'))));
    expect(said(tester, 'reserve-vote-levy'), isEmpty);
    expect(tester.widget<FilledButton>(find.byKey(const Key('reserve-vote-submit'))).onPressed, isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
