// Round 1 of the review lanes on automatic coin control, one-tap claim, the home card and resume
// after idle (21 Dec 2026). Each case is a finding of a lane, stated as the user would meet it,
// over the real QrWalletController and QrWalletSync, the Send form and the home card table, with
// blocks the test makes (support/qr_test_chain.dart) and a stand-in node and prover. Every case
// here builds with the code as the lanes read it, so each one that fails there fails on what the
// wallet does, not on a name it lacks (qr_coin_control_r1_api_test.dart holds those).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_waiting_table.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_theme_prefs.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE
final BigInt _credit = BigInt.from(1000000000); // 0.01 SHE a share

/// A link to the stand-in node whose first hand-in waits for [gate]; a link hung up while it
/// waits fails it, as the wallet's client fails a request on a closed link.
class _GateLink implements QrWalletSource, QrWalletSubmitter {
  _GateLink(this.node, {this.gate});
  final TestNode node;
  final Completer<void>? gate;
  final Completer<void> _closed = Completer<void>();
  bool submitting = false;
  bool get isClosed => _closed.isCompleted;

  @override
  Future<QrWalletStatus> hello() => node.hello();
  @override
  Future<List<Uint8List>> headers(int from) => node.headers(from);
  @override
  Future<List<QrWalletBlock>> scan(int from) => node.scan(from);
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (isClosed) throw QrError('qr_wallet_closed');
    final g = gate;
    if (g != null && !g.isCompleted) {
      submitting = true;
      await Future.any([g.future, _closed.future]);
      submitting = false;
      if (isClosed) throw QrError('qr_wallet_closed');
    }
    return node.submit(item);
  }

  @override
  void close([String reason = 'done']) {
    if (!_closed.isCompleted) _closed.complete();
  }
}

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  ({QrWalletKeys keys, TestChain chain, TestNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to, List<Map<String, Object?>> saves}) wallet(
    List<BigInt> coins, {
    int seed = 0x31,
    Object? saved,
    int Function(int max)? pick,
    int backgroundIdleRounds = qrBackgroundIdleRounds,
    Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
    TestChain? chain,
  }) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final payeeKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed + 1);
    final payee = testLedger(payeeKeys);
    final ch = chain ?? testChainWith(keys, coins, others: [payee]);
    final node = TestNode(ch);
    final saves = <Map<String, Object?>>[];
    final c = testController(testSync(keys), node,
        save: (s) async => saves.add(s), saved: saved, pick: pick, backgroundIdleRounds: backgroundIdleRounds, prove: prove);
    return (keys: keys, chain: ch, node: node, c: c, payee: payee, to: qrMainPayCode(payeeKeys, addressIndex: 0), saves: saves);
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'done';
  }

  Future<void> landAndAnchor(TestChain chain, TestNode node, QrWalletController c) async {
    node.mine();
    chain.empty(chain.height + qrAnchorMinDepth + qrAnchorStep);
    await c.round();
  }

  Future<void> until(bool Function() done, {int rounds = 400}) async {
    for (var i = 0; i < rounds && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  // ---- resume (CA P2-1, WH P2-2, FUX P2-1, PA-3) ----

  test('back at the front while a split send waits for its answer: the send is not cut, both parts go, the link is hung up after', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x91);
    final payeeKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x92);
    final chain = testChainWith(keys, List.filled(3, _coin));
    final node = TestNode(chain);
    final gate = Completer<void>();
    final links = <_GateLink>[];
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async {
        final l = _GateLink(node, gate: links.isEmpty ? gate : null);
        links.add(l);
        return l;
      },
      save: (_) async {},
      hold: true,
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    // 0.8 SHE from three coins of 0.35 SHE: two transactions.
    final paying = c.pay(to: qrMainPayCode(payeeKeys, addressIndex: 0), amount: BigInt.from(80000000000), fee: testLevy, book: testBook, prove: testProve);
    await until(() => links.first.submitting);
    expect(links.first.submitting, isTrue, reason: 'control: the first part waits for its answer');
    final resumed = c.resume();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(links.first.isClosed, isFalse, reason: 'the link of a hand-in waiting for its answer is not hung up under it');
    gate.complete();
    final paid = await paying;
    await resumed;
    expect(paid.sent.length, 2, reason: 'both parts went');
    expect(node.handed.length, 2);
    expect(links.first.isClosed, isTrue, reason: 'hung up once its answer came');
    expect(c.phase, QrWalletPhase.atTip);
  });

  test('back at the front, the wallet dials the node it held first, alone, not every node', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x93);
    final chain = testChainWith(keys, [_coin]);
    final node = TestNode(chain);
    const a = QrNodeAddress('own-a', 30604, ownMachine: true), b = QrNodeAddress('own-b', 30605, ownMachine: true);
    final dials = <QrNodeAddress>[];
    var aDown = true;
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [a, b],
      connect: (x) async {
        dials.add(x);
        if (x == a && aDown) throw const SocketException('refused');
        return _GateLink(node);
      },
      save: (_) async {},
      hold: true,
    );
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, b, reason: 'control: the wallet holds b');
    aDown = false;
    dials.clear();
    await c.resume();
    expect(dials.first, b, reason: 'the node held before is dialled again first');
    expect(dials.contains(a), isFalse, reason: 'and no other node is rung while it answers');
    expect(c.node, b);
  });

  // ---- coin goals (WH P1-1, P2-3, CA P1-1, P1-2, P2-2, VS F1, F2, PA-1) ----

  test('a coin goal put back from a backup made before its send went does not pay again', () async {
    final w = wallet(List.filled(20, _coin), seed: 0xa1);
    await w.c.round();
    // 3 SHE needs nine coins: the wallet merges first, then sends it by itself.
    final paid = await w.c.pay(to: w.to, amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProve);
    expect(paid.merging, isTrue, reason: 'control: merging first');
    final backup = Map<String, Object?>.of(w.saves.last);
    expect(backup['coinGoal'], isNotNull, reason: 'control: the goal is in the state that was saved');
    for (var i = 0; i < 12 && w.c.coinGoal != null; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    await landAndAnchor(w.chain, w.node, w.c);
    expect(testHeld(w.payee), testShe * BigInt.from(3), reason: 'control: the send went, once');
    // The backup is put back on another device (same seed), after the send went.
    final again = testController(testSync(w.keys), w.node, saved: backup['coinGoal']);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(testHeld(w.payee), testShe * BigInt.from(3), reason: 'never paid twice');
    expect(again.coinGoal, isNull);
    w.c.dispose();
  });

  test('Stop merging on a goal read back from the wallet file is written at once', () async {
    final w = wallet(List.filled(10, _coin), seed: 0xa3, saved: {
      'kind': 'coins',
      'need': (testShe + testLevy).toString(),
      'fee': testLevy.toString(),
      'steps': 2,
      'step': 1,
      'waiting': <String>[],
    });
    expect(w.c.coinGoal, isNotNull, reason: 'control: the goal is read back');
    await w.c.cancelCoinGoal();
    expect(w.saves, isNotEmpty, reason: 'the stop is saved');
    expect(w.saves.last.containsKey('coinGoal'), isFalse);
    w.c.dispose();
  });

  test('a lock goal whose terms moved while it merged (the lock would unlock an epoch later) is not handed in', () async {
    final two = testShe * BigInt.two;
    for (final moved in [true, false]) {
      final w = wallet([two, two], seed: moved ? 0xa5 : 0xa7);
      await w.c.round();
      final locks = w.c.sync.ledger.locks;
      final e = locks.epoch;
      final unlockNow = qrLockTerms(e.epoch, locks.height + 1 - (e.waiting ? locks.height : e.start!), locks.net).unlock;
      final goal = {
        'kind': 'lock',
        'need': (qrLockUnits[0] + testLevy).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'locks': 1,
        'unit': 0,
        'waiting': <String>[],
        'unlock': moved ? unlockNow - 1 : unlockNow,
      };
      final c = testController(testSync(w.keys), w.node, saved: goal);
      await c.round();
      if (moved) {
        expect(w.node.handed, isEmpty, reason: 'not on terms other than those Lock was pressed on');
        expect(c.coinGoal, isNull);
        expect(c.coinFault, 'qr_lock_terms_moved');
      } else {
        expect(w.node.handed.length, 1, reason: 'control: on the same terms the lock goes');
      }
      c.dispose();
      w.c.dispose();
    }
  });

  test('a round that comes while the first merges of a lock are proved takes no second step: the lock goes on', () async {
    final gate = Completer<void>();
    Future<Uint8List> gated(Map<String, Object?> inputs) async {
      await gate.future;
      return Uint8List(0);
    }

    final w = wallet(List.filled(10, _coin), seed: 0xa9);
    await w.c.round();
    final locking = refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: gated));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await w.c.round();
    gate.complete();
    expect(await locking, 'qr_lock_merging');
    expect(w.c.coinFault, isNull, reason: 'the round did not give the goal up');
    expect(w.c.coinGoal, isNotNull, reason: 'the lock is still to be handed in by itself');
    expect(w.node.handed.length, 4, reason: 'one first step of four merges, no more');
    w.c.dispose();
  });

  test('a merge never spends a coin a transaction on its way holds', () async {
    final w = wallet([_coin, _coin], seed: 0xab);
    await w.c.round();
    final ledger = w.c.sync.ledger;
    final p = ledger.notes.first.position;
    final said = await refusal(Future(() => qrBuildSpend(
        ledger: ledger, to: w.to, amount: _coin - testLevy, fee: testLevy, book: testBook, positions: [p], exclude: {p})));
    expect(said, 'qr_spend_note_held');
    w.c.dispose();
  });

  test('the next step of a goal waits a drawn 1 to 16 blocks after an anchor holds the merged coins, not the first block it could', () async {
    final w = wallet(List.filled(10, _coin), seed: 0xad, pick: (max) => 5);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging');
    expect(w.node.handed.length, 4, reason: 'control: the first step');
    await landAndAnchor(w.chain, w.node, w.c);
    final seen = w.c.sync.ledger.height;
    expect(w.node.handed, isEmpty, reason: 'not in the round the merged coins can first be spent in');
    while (w.node.handed.isEmpty && w.chain.height < seen + 30) {
      w.chain.empty(w.chain.height + 1);
      await w.c.round();
    }
    expect(w.c.sync.ledger.height, seen + 1 + 5, reason: 'the drawn wait: 5 + 1 blocks on, landing 6 blocks after the first it could');
    w.c.dispose();
  });

  test('a goal read back from the wallet file goes on to its end: the lock is handed in after a restart', () async {
    final w = wallet(List.filled(10, _coin), seed: 0xaf);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging');
    final state = w.saves.last;
    w.c.dispose();
    // The app is closed and opened again: a new controller from the saved goal.
    final c = testController(testSync(w.keys), w.node, saved: state['coinGoal']);
    addTearDown(c.dispose);
    expect(c.coinGoal, isNotNull);
    for (var i = 0; i < 16 && c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, c);
    }
    expect(c.sync.ledger.locks.live.length, 1, reason: 'the lock the user pressed, after the restart');
  });

  test('a second send that needs merging while the wallet merges for another is refused with qr_coins_busy', () async {
    final w = wallet(List.filled(20, _coin), seed: 0xb1);
    await w.c.round();
    final first = await w.c.pay(to: w.to, amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProve);
    expect(first.merging, isTrue);
    expect(await refusal(w.c.pay(to: w.to, amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProve)), 'qr_coins_busy');
    w.c.dispose();
  });

  test('a split send the node takes only part of says what went', () async {
    final w = wallet(List.filled(3, _coin), seed: 0xb3);
    await w.c.round();
    w.node.answerOf = (n) => n == 1 ? const QrSubmitAnswer(false, 'mempool_full') : null;
    final said = await refusal(w.c.pay(to: w.to, amount: BigInt.from(80000000000), fee: testLevy, book: testBook, prove: testProve));
    expect(said, startsWith('qr_pay_partial:'));
    final sent = BigInt.parse(said.split(':')[1]);
    expect(sent > BigInt.zero && sent < BigInt.from(80000000000), isTrue);
    expect(said, endsWith(':qr_refused_held'));
    w.c.dispose();
  });

  test('a goal the coins no longer cover is given up with qr_coins_short, nothing sent', () async {
    final w = wallet(List.filled(4, _coin), seed: 0xb5, saved: {
      'kind': 'coins',
      'need': (testShe * BigInt.from(5)).toString(),
      'fee': testLevy.toString(),
      'steps': 2,
      'step': 1,
      'waiting': <String>[],
    });
    await w.c.round();
    expect(w.c.coinGoal, isNull);
    expect(w.c.coinFault, 'qr_coins_short');
    expect(w.node.handed, isEmpty);
    w.c.dispose();
  });

  // ---- split sends (PA-2, FUX P3-3, P3-4, CA P2-3) ----

  test('no part of a split send pays two of the sender\'s coins whole: each leaves change', () {
    final coins = <QrCoin>[
      (position: 1, value: BigInt.from(50000000000)),
      (position: 2, value: BigInt.from(40000000000)),
      (position: 3, value: BigInt.from(30000000000)),
    ];
    final parts = qrSplitPay(coins, testShe, testLevy)!;
    expect(parts.length, 2);
    expect(parts.fold(BigInt.zero, (s, p) => s + p.amount), testShe, reason: 'the payee gets exactly what was typed');
    for (final p in parts) {
      expect(p.change > BigInt.zero, isTrue, reason: 'part $p leaves change');
    }
    expect(parts.first.amount, isNot(BigInt.from(90000000000) - testLevy), reason: 'the live leak: 0.5 + 0.4 SHE less the levy');
  });

  testWidgets('a split send says it went in two transactions and what their levies came to', (tester) async {
    final w = wallet(List.filled(3, _coin), seed: 0xb7);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: w.c, book: testBook, prove: testProve)))));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.8');
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('flow-send-levy'))).data,
        'Levy ${sheText(testLevy * BigInt.two)} SHE: 2 transactions of ${sheText(testLevy)} SHE each');
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('flow-send-result'))).data,
        'Sent in 2 transactions, all for the next block: levies ${sheText(testLevy * BigInt.two)} SHE in all. The node has them. Spendable changes when the chain shows them in a block.');
  });

  testWidgets('Spendable that covers the amount and one levy but not the levies of its transactions says that, not "too small"', (tester) async {
    final w = wallet(List.filled(10, _coin), seed: 0xb9);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: w.c, book: testBook, prove: testProve)))));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '3.49999999');
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    final line = tester.widget<Text>(find.byKey(const Key('flow-send-result'))).data;
    expect(line, isNot(kQrSendManyNotes));
    expect(line, 'Not enough Spendable for this amount plus the levies of the transactions it takes. Send a little less.');
  });

  test('a split send only part of which went never says nothing more was sent: a part may still land', () {
    final line = qrSendFaultLine('qr_pay_partial:40000000000:qr_send_timeout');
    expect(line, isNot(contains('Nothing was sent')));
    expect(line, contains('may still land'));
    expect(line, contains('${sheText(BigInt.from(40000000000))} SHE'));
  });

  // ---- background merging (PA-4, PA-5, FUX P2-2) ----

  test('the wallet merges by itself one pair at a time, after a drawn number of quiet rounds, never a burst', () async {
    final w = wallet(List.filled(12, _coin), seed: 0xbb, backgroundIdleRounds: 3, pick: (max) => 2);
    for (var i = 0; i < 4; i++) {
      await w.c.round();
    }
    expect(w.node.handed, isEmpty, reason: 'the drawn wait: 3 + 2 quiet rounds');
    await w.c.round();
    expect(w.node.handed.length, 1, reason: 'one merge, not a burst of them');
    await w.c.round();
    expect(w.node.handed.length, 1, reason: 'the next waits for this one to land');
    w.c.dispose();
  });

  // ---- coin choice off the hot path (WH P3, FUX P3-6, CA P3) ----

  test('the coin choice of a wallet of 20,000 coins takes well under a second, not minutes', () {
    final coins = <QrCoin>[for (var i = 0; i < 20000; i++) (position: i, value: BigInt.from(1000000 + i))];
    final watch = Stopwatch()..start();
    // More than any two coins: every pair is looked at by a scan of all pairs.
    expect(qrChooseCoins(coins, BigInt.from(100000000)), isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('the coin choice is the pair of least sum that covers it, ties as a scan from the smallest coin takes them', () {
    var seed = 7;
    int next(int max) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % max;
    for (var round = 0; round < 300; round++) {
      final coins = <QrCoin>[for (var i = 0; i < 2 + next(14); i++) (position: 100 + i, value: BigInt.from(1 + next(20)))];
      final need = BigInt.from(1 + next(45));
      // The plain scan, as the choice was first written.
      final sorted = List<QrCoin>.of(coins)..sort((a, b) => a.value.compareTo(b.value));
      List<int>? want;
      final single = sorted.where((c) => c.value >= need);
      if (single.isNotEmpty) {
        want = [single.first.position];
      } else {
        BigInt? least;
        for (var i = 0; i < sorted.length; i++) {
          for (var j = i + 1; j < sorted.length; j++) {
            final sum = sorted[i].value + sorted[j].value;
            if (sum < need) continue;
            if (least == null || sum < least) {
              least = sum;
              want = [sorted[i].position, sorted[j].position];
            }
            break;
          }
        }
      }
      expect(qrChooseCoins(coins, need), want, reason: 'round $round: $coins for $need');
    }
  });

  test('a merge of the wallet\'s own has the levy of every send', () {
    expect(qrMergeLevy, kQrSendLevy);
  });

  // ---- claims (FUX P3-5, CA P2-2) ----

  ({TestChain chain, TestNode node, QrWalletController c}) miner(int shares, {Future<Uint8List> Function(Map<String, Object?> inputs)? prove}) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x73);
    final file = testShares(keys, shares, 0x64);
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
    return (chain: chain, node: node, c: testController(sync, node, prove: prove));
  }

  test('"Claimed" is said only once the node took the claim, not while its proof is built', () async {
    final gate = Completer<void>();
    Future<Uint8List> gated(Map<String, Object?> inputs) async {
      await gate.future;
      return Uint8List(0);
    }

    final w = miner(10);
    await w.c.round();
    final claiming = w.c.claim(fee: testLevy, book: testBook, prove: gated);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(w.c.claimingNow, BigInt.zero, reason: 'the proof is still being built: nothing is claimed yet');
    expect(qrClaimingLine(w.c) ?? '', isNot(startsWith('Claimed')));
    gate.complete();
    await claiming;
    expect(qrClaimingLine(w.c), startsWith('Claimed '));
    w.c.dispose();
  });

  test('claim all: a later claim the node refuses is said (claimFault); the ones taken stand', () async {
    final w = miner(60);
    await w.c.round();
    w.node.answerOf = (n) => n == 1 ? const QrSubmitAnswer(false, 'mempool_full') : null;
    final made = await w.c.claimAll(fee: testLevy, book: testBook, prove: testProve);
    expect(made.length, 1);
    expect(w.c.claimFault, 'qr_refused_held');
    w.c.dispose();
  });

  // J6 of the 11.3.3 report: the third proof of a run failed, and with it ended 36 claims that were still to come.
  test('claim all: a proof that can not be built ends its own claim alone; its shares stay claimable', () async {
    final w = miner(130);
    await w.c.round();
    final seen = <(int, int)>[];
    final made = await w.c.claimAll(fee: testLevy, book: testBook, prove: testProveBut({2}), onEach: (done, all) => seen.add((done, all)));
    expect(made, hasLength(4));
    expect(seen, [for (var i = 0; i < 5; i++) (i, 5)]);
    expect(w.node.handed, hasLength(4));
    expect({for (final m in made) for (final s in m.claimed) s.position}, hasLength(104), reason: 'no share twice');
    expect(w.c.claimFault, 'qr_prover_exit', reason: 'it is said');
    expect(w.c.claimNext, hasLength(26), reason: 'those of the claim that was not proved');
    final again = await w.c.claimAll(fee: testLevy, book: testBook, prove: testProve);
    expect(again, hasLength(1));
    expect(w.c.claimFault, isNull);
    w.node.mine();
    await w.c.round();
    expect(w.c.claimable, BigInt.zero);
    w.c.dispose();
  });

  test('claim all: the first proof can not be built: the others go; with a prover that never works it ends after three', () async {
    final w = miner(130);
    await w.c.round();
    expect(await w.c.claimAll(fee: testLevy, book: testBook, prove: testProveBut({0})), hasLength(4));
    w.c.dispose();
    final x = miner(130);
    await x.c.round();
    var tries = 0;
    await expectLater(
        x.c.claimAll(
            fee: testLevy,
            book: testBook,
            prove: (_) async {
              tries += 1;
              throw QrError('qr_prover_exit');
            }),
        throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_prover_exit')));
    expect(tries, kQrClaimProofFaults);
    expect(x.node.asked, isEmpty);
    expect(x.c.claimNext, hasLength(26));
    x.c.dispose();
  });

  test('claim all: Stop lets the claim in progress end as any other, and begins no more', () async {
    final w = miner(130);
    await w.c.round();
    w.c.stopClaims();
    expect(w.c.claimsStopping, isFalse, reason: 'control: no run to stop');
    final gates = <Completer<void>>[];
    final claiming = w.c.claimAll(
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          await (gates..add(Completer<void>())).last.future;
          return Uint8List(0);
        });
    Future<void> proving(int n) async {
      while (gates.length < n) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    await proving(1);
    gates[0].complete();
    await proving(2);
    w.c.stopClaims();
    expect(w.c.claimsStopping, isTrue);
    gates[1].complete();
    expect(await claiming, hasLength(2));
    expect(w.c.claimsStopping, isFalse);
    expect(w.c.claimFault, isNull, reason: 'stopped by the user is no fault');
    expect(gates, hasLength(2));
    expect(w.node.handed, hasLength(2), reason: 'the one in progress was handed in');
    expect(w.c.handedTxs.every((t) => t.state != QrHandedState.building), isTrue);
    expect(await w.c.claimAll(fee: testLevy, book: testBook, prove: testProve), hasLength(3), reason: 'the rest, when asked again');
    w.c.dispose();
  });

  // ---- the home card table (WH P3, FUX P3-2, P3-10, WH P3-5) ----

  // A send to the wallet itself in block `at` (at % 8 == 3), at the tip `at` + 8: nine
  // confirmations, no anchor yet. Its change is `change`.
  Future<({QrWalletController c, int at})> selfSent(BigInt amount, {int seed = 0xc1, bool toOther = false}) async {
    final w = wallet(List.filled(4, _coin), seed: seed);
    await w.c.round();
    while ((w.chain.height + 1) % 8 != 3) {
      w.chain.empty(w.chain.height + 1);
    }
    await w.c.round();
    await w.c.pay(to: toOther ? w.to : qrMainPayCode(w.keys, addressIndex: 0), amount: amount, fee: testLevy, book: testBook, prove: testProve);
    w.node.mine();
    final at = w.chain.height;
    w.chain.empty(at + 8);
    await w.c.round();
    return (c: w.c, at: at);
  }

  test('the Anchoring line counts down for a block with exactly nine confirmations', () async {
    final s = await selfSent(BigInt.from(20000000000));
    final rows = s.c.sync.ledger.waitingByBlock;
    expect(rows.single.confirmations, qrAnchorMinDepth, reason: 'control: exactly nine');
    expect(qrAnchoringLine(s.c), endsWith('Spendable in ${qrBlocksUntilHeld(s.at, s.at + 8)} blocks'));
    expect(qrBlocksUntilHeld(s.at, s.at + 8), 5);
    s.c.dispose();
  });

  test('a send that leaves no change draws no "0 SHE" row', () async {
    // Four coins of 0.35 SHE, 1.4 SHE less two levies to another wallet, in two transactions
    // that each spend two coins whole: the wallet's only new notes are change of no value.
    final s = await selfSent(_coin * BigInt.from(4) - testLevy * BigInt.two, seed: 0xc3, toOther: true);
    expect(s.c.sync.ledger.notes.where((n) => n.height == s.at && n.spentAt == null && n.value == BigInt.zero), isNotEmpty,
        reason: 'control: the change of no value is the chain\'s');
    final rows = s.c.sync.ledger.waitingByBlock;
    expect(rows.every((r) => r.value > BigInt.zero), isTrue, reason: 'no row of no value');
    s.c.dispose();
  });

  for (final width in [240.0, 300.0]) {
    testWidgets('on a narrow phone ($width dp for the table) nothing in the table wraps or is cut', (tester) async {
      final s = (await tester.runAsync(() => selfSent(BigInt.from(20000000000), seed: 0xc5)))!;
      addTearDown(s.c.dispose);
      // A phone held upright: a 360 dp screen (1080 x 2400 pixels at 3 to the dp).
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: width, child: QrWaitingTable(controller: s.c))))));
      // The test font draws every letter a full square, so lines are measured by the room each is
      // given, not by how a phone's font fills it: the countdown and the block line get the whole
      // width beside the ring (36), under the amount, and neither is cut short.
      final table = tester.getRect(find.byKey(const Key('qr-pending-table')));
      for (final key in ['qr-pending-amount-0', 'qr-pending-left-0', 'qr-pending-block-0']) {
        final r = tester.getRect(find.byKey(Key(key)));
        expect(r.left, table.left + 36, reason: '$key starts beside the ring');
        expect(r.right, lessThanOrEqualTo(table.right), reason: '$key stays inside');
        final p = tester.renderObject<RenderParagraph>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText)));
        expect(p.didExceedMaxLines, isFalse, reason: '$key is not cut');
        expect(p.constraints.maxWidth, greaterThanOrEqualTo(width - 36 - 0.5), reason: '$key has the whole width beside the ring');
      }
      expect(tester.getRect(find.byKey(const Key('qr-pending-left-0'))).top, greaterThanOrEqualTo(tester.getRect(find.byKey(const Key('qr-pending-amount-0'))).bottom),
          reason: 'the countdown under the amount');
    });
  }

  // ---- the theme file (WH P3, CA P3) ----

  test('quick theme toggles: every write lands, the last one is kept, and no temporary file is left', () async {
    final dir = Directory.systemTemp.createTempSync('theme-quick-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = File('${dir.path}/session.json');
    final prefs = ShearThemePrefs.beside(store);
    final writes = <Future<void>>[for (var i = 0; i < 20; i++) prefs.writeDark(i.isEven)];
    await Future.wait(writes);
    expect(prefs.readDark(), isFalse, reason: 'the last toggle asked for');
    expect(dir.listSync().map((e) => e.uri.pathSegments.last).where((n) => n.endsWith('.tmp')), isEmpty);
  });

  // ---- the backup (WH P1-1) ----

  test('a wallet backup (shewall.bin) carries no coin goal, and one read in has none', () {
    final s = ShearSession(store: File('${Directory.systemTemp.path}/never-written.json'));
    s.qrState = {
      'height': 3,
      'coinGoal': {'kind': 'send'},
    };
    final out = s.fluxBackup();
    expect((out['qrState'] as Map).containsKey('coinGoal'), isFalse);
    expect(s.qrState!.containsKey('coinGoal'), isTrue, reason: 'the wallet\'s own state keeps it');
    s.applyFluxBackup({
      'v': 1,
      'qrState': {
        'height': 4,
        'coinGoal': {'kind': 'send'},
      },
    });
    expect(s.qrState!.containsKey('coinGoal'), isFalse);
  });

  // Round 4: a backup written while the wallet makes its own send told the wallet it is put back
  // in, months later, that it was closed in the middle of that send.
  test('WH P3-4 / PA NIT-1: a wallet backup (shewall.bin) carries no mark of the send being made, and one read in has none', () {
    final s = ShearSession(store: File('${Directory.systemTemp.path}/never-written.json'));
    s.qrState = {'height': 3, 'coinEnding': 'send:1'};
    final out = s.fluxBackup();
    expect((out['qrState'] as Map)['height'], 3, reason: 'control: the state is in the backup');
    expect((out['qrState'] as Map).containsKey('coinEnding'), isFalse);
    expect(s.qrState!['coinEnding'], 'send:1', reason: 'the wallet\'s own state keeps it');
    s.applyFluxBackup({
      'v': 1,
      'qrState': {'height': 4, 'coinEnding': 'send:1'},
    });
    expect(s.qrState!['height'], 4, reason: 'control: the state was read in');
    expect(s.qrState!.containsKey('coinEnding'), isFalse);
  });
}
