// Round 5 of the review lanes on automatic coin control (21 Dec 2026). Each case is a finding of
// a lane, stated as the user would meet it, over the real QrWalletController and QrWalletSync
// with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and prover. Every
// case here builds with the code as the lanes read it, so each one that fails there fails on what
// the wallet does, not on a name it lacks. The cases of the group `guards` pass there too: each
// holds a rule no test held, and fails when the rule is taken out.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_claim_panel.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_pay.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE
BigInt _she(String text) => qrParseShe(text)!;

/// A stand-in node whose answer to the hand-in number [loseAt] (from 0) never gets back: the wallet
/// sees [fault] in its place. With [keeps] the node has the transaction all the same.
class _LostAnswerNode extends TestNode {
  _LostAnswerNode(super.chain, {this.keeps = true});
  final bool keeps;
  int? loseAt;
  Object fault = QrError('qr_wallet_timeout');
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (asked.length != loseAt) return super.submit(item);
    asked.add(item);
    if (keeps) handed.add(item);
    throw fault;
  }
}

/// A link to a stand-in node that can be made to fail its next read as a dropped link does.
class _FaultLink implements QrWalletSource, QrWalletSubmitter {
  _FaultLink(this.node, this.fails);
  final TestNode node;
  final bool Function() fails;

  @override
  Future<QrWalletStatus> hello() async {
    if (fails()) throw const SocketException('reset');
    return node.hello();
  }

  @override
  Future<List<Uint8List>> headers(int from) => node.headers(from);
  @override
  Future<List<QrWalletBlock>> scan(int from) => node.scan(from);
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => node.submit(item);
  @override
  void close([String reason = 'done']) {}
}

/// A network the test switches: which nodes are down, and whether the link drops at its next read.
class _Net {
  final List<QrNodeAddress> dials = [];
  final Set<QrNodeAddress> down = {};
  bool drop = false;

  Future<QrWalletSource> connect(QrNodeAddress to, TestNode node) async {
    dials.add(to);
    if (down.contains(to)) throw const SocketException('refused');
    return _FaultLink(node, () {
      if (!drop) return false;
      drop = false;
      return true;
    });
  }
}

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrPayCode payeeOf(int seed) => qrMainPayCode(keysOf(seed + 1), addressIndex: 0);

  // `onSave` runs before a state counts as written: it may throw (a wallet file that does not take
  // it). `saves` holds the states in the order they were written.
  ({QrWalletKeys keys, TestChain chain, TestNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to, List<Map<String, Object?>> saves}) wallet(
    List<BigInt> coins, {
    required int seed,
    Object? saved,
    int Function(int max)? pick,
    int backgroundIdleRounds = qrBackgroundIdleRounds,
    Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
    TestNode Function(TestChain chain)? nodeOf,
    Future<void> Function(Map<String, Object?> state)? onSave,
  }) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final ch = testChainWith(keys, coins, others: [payee]);
    final node = nodeOf == null ? TestNode(ch) : nodeOf(ch);
    final saves = <Map<String, Object?>>[];
    final c = testController(testSync(keys), node, save: (s) async {
      if (onSave != null) await onSave(s);
      saves.add(s);
    }, saved: saved, pick: pick, backgroundIdleRounds: backgroundIdleRounds, prove: prove);
    return (keys: keys, chain: ch, node: node, c: c, payee: payee, to: payeeOf(seed), saves: saves);
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    } on TimeoutException {
      return 'timeout';
    } on FileSystemException {
      return 'a raw file fault';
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

  // The next block credits the wallet of `keys` one share of `value` and its claim levy; the item
  // of its claim is the answer, in no block yet.
  Map<String, Object?> creditCoin(TestChain chain, QrWalletKeys keys, BigInt value, {int tag = 0x62}) {
    final file = testShares(keys, 1, tag);
    chain.maker.importMinedShares(file.text);
    chain.add(credits: [
      {'amount': value + testLevy, 'commitment': file.cms.single},
    ]);
    return qrBuildClaim(ledger: chain.maker, fee: testLevy, book: testBook).wireItem(Uint8List(0));
  }

  // One more coin of `value` for the wallet of `keys`, from a mined claim: two blocks.
  void mineCoin(TestChain chain, QrWalletKeys keys, BigInt value, {int tag = 0x62}) {
    final claim = creditCoin(chain, keys, value, tag: tag);
    chain.add(items: [claim]);
  }

  // A 'send' goal as the wallet file holds it, its merging done: the next round sends it.
  Map<String, Object?> sendGoal(int seed, BigInt amount) => {
        'kind': 'send',
        'need': (amount + testLevy * BigInt.from(qrPayMaxTxs)).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'amount': amount.toString(),
        'to': qrEncodePayCode(payeeOf(seed)),
        'waiting': <String>[],
      };

  // The same for a lock of pi SHE asked for in epoch 0 (it unlocks at epoch 1).
  Map<String, Object?> lockGoal() => {
        'kind': 'lock',
        'need': (qrLockUnits[0] + testLevy).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'locks': 1,
        'unit': 0,
        'waiting': <String>[],
        'unlock': 1,
      };

  Future<String> lockPi(QrWalletController c, {Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve}) =>
      refusal(c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: prove));
  Future<QrPayResult> pay(QrWalletController c, QrPayCode to, BigInt amount, {Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve}) =>
      c.pay(to: to, amount: amount, fee: testLevy, book: testBook, prove: prove);
  // The Privacy VPN's automatic top-up, as its billing makes it: no tap of the user's.
  Future<String> topUp(QrWalletController c, QrPayCode to) => refusal(
      qrVpnPay(controller: c, book: testBook, prove: testProve, payCode: qrEncodePayCode(to), amount: _she('0.1'), beforeHandIn: (_) async {}));

  final half = _she('0.5'), three = testShe * BigInt.from(3), five = testShe * BigInt.from(5);
  final smalls = [_she('2'), _she('0.6'), _she('0.6')];

  // A send of one transaction, as the Privacy VPN makes it.
  Future<String> single(QrWalletController c, QrPayCode to, BigInt amount) =>
      refusal(c.send(to: to, amount: amount, fee: testLevy, book: testBook, prove: testProve));

  // Blocks go by until no goal is left.
  Future<void> toGoalEnd(TestChain chain, TestNode node, QrWalletController c) async {
    for (var i = 0; i < 16 && c.coinGoal != null; i++) {
      await landAndAnchor(chain, node, c);
    }
    expect(c.coinGoal, isNull, reason: 'control: the goal is over');
  }

  // The next block credits the wallet of `keys` `n` shares of 1 SHE each.
  Future<void> creditShares(TestChain chain, QrWalletController c, QrWalletKeys keys, int n, int tag) async {
    final file = testShares(keys, n, tag);
    await c.importMinedShares(file.text);
    chain.add(credits: [
      for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
    ]);
  }

  // ---- A. a hand-in with no answer (CA-R5-F1, WH-P2-1, VS-R5-V1, VS-R5-V2, FUX-r5-P3-2) ----

  test('CA-R5-F1 / WH-P2-1 / VS-R5-V1: no form says nothing went of a hand-in the node did not answer', () {
    final lines = <String, String Function(String reason)>{'Send': qrSendFaultLine, 'Vortex': qrVortexFaultLine, 'Claim': qrClaimFaultLine};
    for (final MapEntry(key: form, value: line) in lines.entries) {
      for (final reason in const ['qr_wallet_timeout', 'qr_wallet_answer', 'qr_wallet_closed', 'peer_closed', 'qr_send_timeout', 'qr_claim_timeout']) {
        expect(line(reason), isNot(contains('Nothing was')), reason: '$form $reason');
        expect(line(reason), isNot(contains('could not be built')), reason: '$form $reason');
        expect(line(reason), contains('may still land'), reason: '$form $reason');
      }
      expect(line('qr_prover_timeout'), contains('Nothing was'), reason: '$form: a proof that failed was never handed in');
    }
  });

  for (final reason in const ['qr_wallet_timeout', 'qr_wallet_answer']) {
    test('CA-R5-F1 / WH-P2-1 / VS-R5-V1: a send beside a lock goal that ended with $reason, and that landed, does not end the lock goal', () async {
      late final _LostAnswerNode node;
      final w = wallet(smalls, seed: 0x10, pick: (_) => 0, nodeOf: (chain) => node = _LostAnswerNode(chain)..fault = QrError(reason));
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
      node.mine();
      mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
      await landAndAnchor(w.chain, node, w.c);
      expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
      node.loseAt = 1;
      expect(await refusal(pay(w.c, w.to, five)), reason, reason: 'control: no answer came back');
      expect(node.handed, hasLength(1), reason: 'control: but the node has it');
      node.mine();
      await w.c.round();
      expect(testHeld(w.payee), five, reason: 'control: it landed');
      expect(w.c.coinFault, isNull);
      for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.isEmpty; i++) {
        await landAndAnchor(w.chain, node, w.c);
      }
      expect(w.c.coinFault, isNull);
      expect(w.c.sync.ledger.locks.live, hasLength(1));
    });
  }

  // A 'send' goal waiting its drawn blocks, and a lock larger than it whose answer is lost; the
  // lock lands.
  Future<void> lostLock(int seed, String reason) async {
    late final _LostAnswerNode node;
    final first = wallet([_she('2'), _she('1.2'), _she('2')], seed: seed, nodeOf: (chain) => node = _LostAnswerNode(chain)..fault = QrError(reason));
    await first.c.round();
    final merged = first.c.sync.ledger.notes.singleWhere((n) => n.value == _she('1.2'));
    first.c.dispose();
    final c = testController(testSync(first.keys), node, saved: {
      ...sendGoal(seed, testShe),
      'waiting': [qrHexOf(merged.cm)],
      'nextAt': 25,
      'heldUntil': 65,
      'readyAt': 30,
      'from': 25,
    });
    addTearDown(c.dispose);
    await c.round();
    expect(c.coinGoal, isNotNull, reason: 'control: the send waits its drawn blocks');
    node.loseAt = 0;
    expect(await lockPi(c), reason, reason: 'control: no answer came back');
    expect(node.handed, hasLength(1), reason: 'control: but the node has it');
    await landAndAnchor(first.chain, node, c);
    expect(c.sync.ledger.locks.live, hasLength(1), reason: 'control: the lock landed');
    expect(c.coinFault, isNull);
    node.mine();
    expect(testHeld(first.payee), testShe, reason: 'the send the wallet promised went');
  }

  for (final (i, reason) in const ['qr_wallet_timeout', 'qr_wallet_answer'].indexed) {
    test('VS-R5-V1 / V6: a lock beside a send goal that ended with $reason, and that landed, does not end the send goal', () => lostLock(0x12 + 2 * i, reason));
  }

  test('VS-R5-V2: a vote the node did not answer waits and is cast again, and the second vote of the lock is not lost', () async {
    late final _LostAnswerNode node;
    final w = wallet([_she('6'), _she('2'), _she('2')], seed: 0x16, pick: (_) => 0, nodeOf: (chain) => node = _LostAnswerNode(chain, keeps: false));
    addTearDown(w.c.dispose);
    await w.c.round();
    await w.c.lock(locks: 1, unit: 1, fee: testLevy, book: testBook, prove: testProve);
    await landAndAnchor(w.chain, node, w.c);
    final live = w.c.sync.ledger.locks.live.single;
    node.loseAt = 1;
    expect(await w.c.vote(lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: testProve), 0);
    expect(node.asked, hasLength(2), reason: 'control: the lock, and the vote that got no answer');
    expect(w.c.votesQueued, 2);
    await w.c.round();
    expect(node.handed, hasLength(1), reason: 'the vote is cast again');
    expect(w.c.votesQueued, 1);
  });

  test('FUX-r5-P3-2: a later claim of one tap whose answer times out is said to be one that may still land', () async {
    final keys = keysOf(0x18);
    final chain = testChainWith(keys, [_coin]);
    final node = _LostAnswerNode(chain)
      ..loseAt = 1
      ..fault = TimeoutException('no answer');
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await creditShares(chain, c, keys, 60, 0x62);
    await c.round();
    expect(await c.claimAll(fee: testLevy, book: testBook, prove: testProve), hasLength(1), reason: 'control: the first was taken');
    expect(node.asked, hasLength(2), reason: 'control: the second was handed in');
    expect(qrClaimFaultLine(c.claimFault!), kQrClaimNoAnswer);
    expect(qrClaimFaultLine(c.claimFault!), isNot(contains('Nothing was claimed')));
  });

  // Tap a control and wait until `done`, and for what it does to be over.
  Future<void> tap(WidgetTester tester, String key, bool Function() done) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pump();
    await tester.tap(find.byKey(Key(key)));
    await tester.runAsync(() async {
      await until(done, rounds: 2000);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  String said(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('CA-R5-F1: a lock whose socket breaks under the hand-in is not said to be nothing sent', (tester) async {
    late final _LostAnswerNode node;
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x1a, nodeOf: (chain) => node = _LostAnswerNode(chain)
      ..loseAt = 0
      ..fault = const SocketException('reset'));
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: testBook, prove: testProve)))));
    await tap(tester, 'reserve-lock', () => node.asked.isNotEmpty);
    expect(node.asked, hasLength(1), reason: 'control: it was handed in');
    expect(said(tester, 'reserve-lock-status'), isNot(contains('Nothing was')));
    expect(said(tester, 'reserve-lock-status'), contains('may still land'));
  });

  testWidgets('FUX-r5-P3-2: the Claim control does not say that a claim handed in with no answer could not be claimed', (tester) async {
    final keys = keysOf(0x1c);
    final chain = testChainWith(keys, [_coin]);
    final node = _LostAnswerNode(chain)
      ..loseAt = 1
      ..fault = TimeoutException('no answer');
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await creditShares(chain, c, keys, 30, 0x62);
      await c.round();
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrClaimPanel(controller: c, book: testBook, prove: testProve)))));
    await tap(tester, 'qr-flux-claim', () => node.asked.length == 2);
    expect(node.asked, hasLength(2), reason: 'control: both claims were handed in');
    expect(said(tester, 'qr-flux-claim-status'), contains('may still land'));
    expect(said(tester, 'qr-flux-claim-status'), isNot(contains('could not be claimed')));
    expect(said(tester, 'qr-flux-claim-status'), isNot(contains('Nothing was claimed')));
  });

  // ---- B. what an ended goal leaves (CA-R5-F2, WH-P3-1, VS-R5-V5, FUX-r5-P3-1, FUX-r5-P2-1) ----

  // The fault first, then what went well since.
  void bothSaid(QrWalletController c, String fault, String done) {
    final line = qrCoinGoalLine(c)!;
    expect(line, contains(fault), reason: 'the user has not answered it');
    expect(line, contains(done));
    expect(line.indexOf(fault), lessThan(line.indexOf(done)), reason: 'the fault first');
  }

  test('CA-R5-F2: the merging for a Privacy VPN top-up does not take away the line that the wallet\'s own send was not handed in', () async {
    final w = wallet(List.filled(4, _coin), seed: 0x1e, saved: sendGoal(0x1e, half), pick: (_) => 0, prove: testProveBut({0}));
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'), reason: 'control');
    expect(await single(w.c, w.to, _she('0.8')), 'qr_spend_merging', reason: 'control: three coins pay it, two do not');
    await toGoalEnd(w.chain, w.node, w.c);
    expect(w.c.coinDone, 'coins', reason: 'control: the merging is done');
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'));
    // "This payment" would read as the user's send (FUX-r6-P2-1).
    expect(qrCoinGoalLine(w.c), isNot(contains('can go now')));
    expect(await single(w.c, w.to, _she('0.8')), 'done');
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'));
    expect(qrCoinGoalLine(w.c), isNot(contains('can go now')), reason: 'the payment has gone');
  });

  test('WH-P3-1: the merging for a Privacy VPN top-up does not take away the line that the wallet\'s own send may still land', () async {
    late final _LostAnswerNode node;
    final w = wallet(List.filled(12, _coin),
        seed: 0x20, saved: sendGoal(0x20, half), pick: (_) => 0, nodeOf: (chain) => node = _LostAnswerNode(chain, keeps: false)
          ..loseAt = 0
          ..fault = QrError('qr_wallet_closed'));
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(node.asked, hasLength(1), reason: 'control: it was handed in');
    expect(qrCoinGoalLine(w.c), contains('may still land'), reason: 'control');
    expect(await single(w.c, w.to, _she('0.8')), 'qr_spend_merging', reason: 'control');
    // FUX-r7-P3-4: nor while that merging runs.
    expect(qrCoinGoalLine(w.c), contains('may still land'));
    expect(qrCoinGoalLine(w.c), isNot(contains('this payment')));
    expect(qrCoinGoalLine(w.c), isNot(contains('The payment can go')));
    await toGoalEnd(w.chain, node, w.c);
    expect(w.c.coinDone, 'coins', reason: 'control: the merging is done');
    expect(qrCoinGoalLine(w.c), contains('may still land'));
    expect(qrCoinGoalLine(w.c), isNot(contains('this payment can go now')), reason: 'FUX-r6-P2-1: the user\'s send, that may still land, is the only payment named');
  });

  test('CA-R5-F2: a merging for a Privacy VPN top-up that stops does not put its own line in place of the one about the user\'s send', () async {
    final w = wallet(List.filled(12, _coin), seed: 0x22, saved: sendGoal(0x22, half), pick: (_) => 0, prove: testProveBut({0}));
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'), reason: 'control');
    expect(await single(w.c, w.to, _she('2')), 'qr_spend_merging', reason: 'control');
    expect(w.c.coinGoal!.steps, greaterThan(1), reason: 'control: a second step follows');
    w.node.answerOf = (_) => const QrSubmitAnswer(false, 'mempool_full');
    await toGoalEnd(w.chain, w.node, w.c);
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'));
  });

  // The wallet makes its own send (or lock) at a goal's end; the user asks for the other kind,
  // which needs merging and so waits for it; the node refuses the wallet's own.
  final crossed = <String, ({List<BigInt> coins, Map<String, Object?> Function(int seed) saved, Future<bool> Function(QrWalletController c, QrPayCode to) ask})>{
    'send': (
      coins: List.filled(12, _coin),
      saved: (seed) => sendGoal(seed, half),
      ask: (c, _) async => await lockPi(c) == 'qr_lock_merging',
    ),
    'lock': (
      coins: [testShe * BigInt.two, testShe * BigInt.two, ...List.filled(20, _coin)],
      saved: (_) => lockGoal(),
      // More than four transactions pay even once the refused lock's two coins are free again.
      ask: (c, to) async => (await pay(c, to, _she('6.5'))).merging,
    ),
  };
  for (final MapEntry(key: kind, value: k) in crossed.entries) {
    final other = kind == 'send' ? 'lock' : 'send';
    test('VS-R5-V5 / FUX-r5-P3-1: that the wallet\'s own $kind was not handed in is still said once the $other that waited behind it has gone', () async {
      final seed = kind == 'send' ? 0x24 : 0x26;
      final gate = Completer<void>(), provesBut = testProveBut({0});
      final w = wallet(k.coins, seed: seed, saved: k.saved(seed), pick: (_) => 0, prove: (inputs) async {
        await gate.future;
        return provesBut(inputs);
      });
      addTearDown(w.c.dispose);
      final round = w.c.round();
      await until(() => w.c.coinEnding != null);
      final asking = k.ask(w.c, w.to);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      await round;
      expect(await asking, isTrue, reason: 'control: the $other needs merging');
      expect(qrCoinGoalLine(w.c), contains('your $kind was not handed in'), reason: 'control');
      await toGoalEnd(w.chain, w.node, w.c);
      expect(w.c.coinDone, startsWith('$other:'), reason: 'control: the $other went');
      bothSaid(w.c, 'your $kind was not handed in', other == 'lock' ? 'handed your lock in by itself' : 'the wallet sent your send');
    });
  }

  test('FUX-r5-P2-1: "this payment can go now" is gone once the Privacy VPN top-up it speaks of has gone', () async {
    final w = wallet(List.filled(4, _she('0.04')), seed: 0x28, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await topUp(w.c, w.to), 'qr_spend_merging', reason: 'control');
    await toGoalEnd(w.chain, w.node, w.c);
    expect(w.c.coinDone, 'coins', reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('can go now'), reason: 'control');
    expect(await topUp(w.c, w.to), 'done');
    expect(qrCoinGoalLine(w.c), isNull, reason: 'it has gone');
    w.node.mine();
    await w.c.round();
    expect(qrCoinGoalLine(w.c), isNull);
  });

  // ---- C. whose fault answers a form (CA-R5-F6, FUX-r5-P3-3) ----

  for (final MapEntry(key: kind, value: k) in crossed.entries) {
    final other = kind == 'send' ? 'lock' : 'send';
    test('CA-R5-F6 / FUX-r5-P3-3: a $other stopped in its first merge is not answered with the failure of the wallet\'s own $kind', () async {
      final seed = kind == 'send' ? 0x2a : 0x2c;
      final gate = Completer<void>(), second = Completer<void>();
      final w = wallet(k.coins, seed: seed, saved: k.saved(seed), pick: (_) => 0, prove: (_) async {
        await gate.future;
        throw QrError('qr_prover_exit');
      });
      addTearDown(w.c.dispose);
      final round = w.c.round();
      await until(() => w.c.coinEnding != null);
      Future<Uint8List> gated(Map<String, Object?> _) async {
        await second.future;
        return Uint8List(0);
      }

      final asking = other == 'lock'
          ? lockPi(w.c, prove: gated)
          : refusal(pay(w.c, w.to, _she('6.5'), prove: gated).then((r) => r.merging ? throw QrError('merging') : r));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      await round;
      await until(() => w.c.coinProving);
      expect(w.c.coinProving, isTrue, reason: 'control: the first merge is being proved');
      expect(w.c.coinFault, 'qr_goal_failed:$kind:qr_prover_exit', reason: 'control');
      await w.c.cancelCoinGoal();
      second.complete();
      expect(await asking, other == 'lock' ? 'qr_lock_merging' : 'merging');
      expect(w.node.asked, isEmpty, reason: 'control: no merge was handed in');
      expect(qrCoinGoalLine(w.c), contains('your $kind was not handed in'), reason: 'and that is still said, once, by the goal line');
    });
  }

  // ---- D. the start of a goal (CA-R5-F5, VS-R5-V3, WH-P3-2) ----

  test('CA-R5-F5: a send that lands while the next one waits for the wallet\'s own lock does not end that next one', () async {
    final gate = Completer<void>();
    final w = wallet([_she('2'), _she('2'), _she('2.6'), _she('2.6'), ...List.filled(20, _coin)], seed: 0x2e, saved: lockGoal(), pick: (_) => 0, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    });
    addTearDown(w.c.dispose);
    final round = w.c.round();
    await until(() => w.c.coinEnding != null);
    expect(w.c.coinEnding, 'lock:1', reason: 'control: the wallet\'s own lock is being proved');
    expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control: the first send goes at once');
    final next = refusal(pay(w.c, w.to, three).then((r) => r.merging ? throw QrError('merging') : r));
    w.node.mine();
    await w.c.round();
    expect(testHeld(w.payee), five, reason: 'control: the first send landed in the wait');
    gate.complete();
    expect(await next, 'merging');
    await round;
    expect(w.c.coinFault, isNull);
    expect(w.c.coinGoal?.kind, 'send');
  });

  test('VS-R5-V3: a send that lands while a lock waits for a merge of the wallet\'s own does not end that lock', () async {
    final gate = Completer<void>();
    final w = wallet([_she('6'), _she('2'), ...List.filled(12, _coin)], seed: 0x30, backgroundIdleRounds: 1, pick: (_) => 0, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    });
    addTearDown(w.c.dispose);
    final round = w.c.round();
    await until(() => w.c.selfMerging == 1);
    expect(w.c.selfMerging, 1, reason: 'control: a merge of the wallet\'s own is being proved');
    expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control');
    final locking = lockPi(w.c);
    w.node.mine();
    await w.c.round();
    expect(testHeld(w.payee), five, reason: 'control: the send landed in the wait');
    gate.complete();
    expect(await locking, 'qr_lock_merging');
    await round;
    expect(w.c.coinFault, isNull);
    expect(w.c.coinGoal?.kind, 'lock');
  });

  test('WH-P3-2: a send that landed before the goal began, mined again higher after a change of branch, does not end the goal', () async {
    final w = wallet([testShe * BigInt.from(10), ...List.filled(20, _coin)], seed: 0x32, pick: (_) => 0);
    addTearDown(w.c.dispose);
    final before = [for (final l in w.chain.ledgers) l.snapshot(light: true)];
    await w.c.round();
    expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control');
    final sent = w.node.handed.single;
    w.node.mine();
    await w.c.round();
    expect(w.c.handedTxs, isEmpty, reason: 'control: it is in block 26');
    expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
    // Another branch from block 25: an empty block 26, and the send in block 27.
    for (final (i, l) in w.chain.ledgers.indexed) {
      l.restore(before[i]);
    }
    w.chain.blocks.removeRange(25, w.chain.blocks.length);
    w.chain.add();
    w.chain.add(items: [sent]);
    await w.c.round();
    expect(w.c.sync.ledger.height, 27, reason: 'control: the wallet follows the new branch');
    expect(testHeld(w.payee), five, reason: 'control: which holds the send, once');
    expect(w.c.coinFault, isNull, reason: 'no other transaction spent a merged coin');
    expect(w.c.coinGoal, isNotNull, reason: 'the send the wallet promised is still to go');
  });

  // ---- E. the shares of a claim being proved (CA-R5-F3, WH-P3-3) ----

  test('CA-R5-F3 / WH-P3-3: a claim proved for more than 40 blocks keeps its shares though Claimable is read meanwhile', () async {
    final keys = keysOf(0x34);
    final chain = testChainWith(keys, [_coin]);
    final node = TestNode(chain);
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await creditShares(chain, c, keys, 1, 0x66);
    await c.round();
    expect(c.claimableLeft, testShe, reason: 'control');
    final gate = Completer<void>();
    var proofs = 0;
    final claiming = refusal(c.claim(
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          proofs += 1;
          await gate.future;
          return Uint8List(0);
        }));
    await until(() => proofs == 1);
    final made = chain.height;
    chain.add(credits: [
      {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xee},
    ]);
    chain.empty(made + 41);
    await c.round();
    expect(c.claimableLeft, BigInt.zero, reason: 'the claim is still being proved');
    expect(c.claimNext, isEmpty, reason: 'the automatic claim makes no second one');
    expect(c.claimBuilding, testShe - testLevy, reason: 'and the wallet still says so');
    gate.complete();
    expect(await claiming, 'done');
    expect(node.handed, hasLength(1), reason: 'control: the node has it');
    expect(c.claimableLeft, BigInt.zero);
    expect(c.claimNext, isEmpty);
    expect(c.claimingNow, testShe - testLevy);
    // The hold runs up to the last block that can hold the claim, 73 past the one it was built on, and ends.
    // A stranger's credit meanwhile: the claim tree is another one from the block after the build on.
    chain.empty(made + qrAnchorMaxDepth);
    await c.round();
    expect(c.claimableLeft, BigInt.zero);
    chain.empty(chain.height + 1);
    await c.round();
    expect(c.claimableLeft, testShe, reason: 'no block took it: its share is free again');
  });

  // ---- F. which node is dialled (PA-20, PA-21, CA-R5-F4) ----

  const own = QrNodeAddress('own', 30604, ownMachine: true);
  const a = QrNodeAddress('node-a.example', 30604), b = QrNodeAddress('node-b.example', 30604);

  // A wallet that holds the public node b at its tip, `own` and a down until now; then all three
  // are up but `alsoDown`, `own` serves the chain `ownChain` makes of the public one, and the link to
  // b drops.
  Future<({TestChain chain, QrWalletController c, _Net net})> overOwn(int seed, TestChain Function(TestChain chain) ownChain, {QrNodeAddress? alsoDown}) async {
    final keys = keysOf(seed);
    final chain = testChainWith(keys, [_coin]);
    final public = TestNode(chain), mine = TestNode(ownChain(chain));
    final net = _Net()..down.addAll([own, a]);
    final c = QrWalletController(
      sync: QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook),
          genesis: testRegtest.genesis,
          hash: (_) => Uint8List(32)..[31] = 1,
          nowMs: () => testNow),
      nodes: () => const [own, a, b],
      connect: (to) => net.connect(to, to == own ? mine : public),
      save: (_) async {},
      hold: true,
    );
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, b, reason: 'control: the wallet holds b');
    expect(c.sync.ledger.height, 25, reason: 'control: at its tip');
    net.down.clear();
    if (alsoDown != null) net.down.add(alsoDown);
    net.dials.clear();
    chain.empty(26);
    net.drop = true;
    await c.round();
    return (chain: chain, c: c, net: net);
  }

  test('PA-20: with the node it held gone, the wallet does not go over to an own node that is behind it', () async {
    final w = await overOwn(0x36, (chain) => TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks.take(20)), alsoDown: b);
    expect(w.net.dials, contains(b), reason: 'control: the node held was asked, in vain');
    expect(w.c.node, a);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, w.chain.height, reason: 'an open, online wallet is at the tip');
  });

  test('PA-21 / CA-R5-F4: when the own node the wallet moved to goes away, only the public node it held before is rung', () async {
    final w = await overOwn(0x38, (chain) => chain);
    expect(w.c.node, own, reason: 'control: the wallet moved over to its own node');
    w.net.down.add(own);
    w.net.dials.clear();
    w.net.drop = true;
    await w.c.round();
    expect(w.c.node, b);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.net.dials, isNot(contains(a)), reason: 'no other public node learns the user\'s address');
  });

  // ---- G. no node reached (VS-R5-V4, FUX-r5-P3-2) ----

  // A wallet over one node, its link held, with a network that can go.
  ({TestNode node, QrWalletController c, void Function() cut}) cuttable(int seed, List<BigInt> coins, {Object? saved}) {
    final keys = keysOf(seed);
    final node = TestNode(testChainWith(keys, coins));
    var offline = false;
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => offline ? throw const SocketException('no network') : node,
      save: (_) async {},
      hold: true,
      pick: (_) => 0,
      coinGoal: saved,
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    return (node: node, c: c, cut: () => offline = true);
  }

  // A proof that ends once the network is gone, and what the hand-in after it is refused with.
  Future<String> withNoNetwork(({TestNode node, QrWalletController c, void Function() cut}) w,
      Future<String> Function(Future<Uint8List> Function(Map<String, Object?> inputs) prove) act) async {
    final gate = Completer<void>();
    var proofs = 0;
    final asked = w.node.asked.length;
    final acting = act((_) async {
      proofs += 1;
      await gate.future;
      return Uint8List(0);
    });
    await until(() => proofs == 1);
    w.cut();
    await w.c.resume();
    gate.complete();
    final reason = await acting;
    expect(w.node.asked, hasLength(asked), reason: 'control: no node was handed anything');
    return reason;
  }

  test('VS-R5-V4: a lock that needs no merging and finds no network is not said to meet a node that takes none', () async {
    final two = testShe * BigInt.two;
    final w = cuttable(0x3a, [two, two]);
    await w.c.round();
    final reason = await withNoNetwork(w, (prove) => lockPi(w.c, prove: prove));
    expect(qrVortexFaultLine(reason), contains('o node could be reached'));
  });

  test('VS-R5-V4: a vote, a stake claim or a withdrawal that finds no network is not said to meet a node that takes none', () async {
    final two = testShe * BigInt.two;
    final w = cuttable(0x3c, [two, two, two]);
    await w.c.round();
    expect(await lockPi(w.c), 'done');
    await landAndAnchor(w.node.chain, w.node, w.c);
    final live = w.c.sync.ledger.locks.live.single;
    // The three go the same way (QrWalletController.reserve); a fresh lock can vote.
    final reason = await withNoNetwork(
        w, (prove) => refusal(w.c.reserve(mode: 'vote', lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: prove)));
    expect(qrVortexFaultLine(reason), contains('o node could be reached'));
  });

  test('VS-R5-V4: a send of one transaction that finds no network is not said to meet a node that takes no sends', () async {
    final w = cuttable(0x40, [testShe]);
    await w.c.round();
    final reason = await withNoNetwork(w, (prove) => refusal(pay(w.c, payeeOf(0x40), half, prove: prove)));
    expect(qrSendFaultLine(reason), contains('o node could be reached'));
  });

  test('FUX-r5-P3-2: a later claim of one tap that finds no network is not said to meet a node that takes no claims', () async {
    final w = cuttable(0x42, [_coin]);
    await creditShares(w.node.chain, w.c, keysOf(0x42), 60, 0x62);
    await w.c.round();
    final gate = Completer<void>();
    var proofs = 0;
    final claiming = w.c.claimAll(
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          proofs += 1;
          if (proofs == 2) await gate.future;
          return Uint8List(0);
        });
    await until(() => proofs == 2);
    w.cut();
    await w.c.resume();
    gate.complete();
    expect(await claiming, hasLength(1), reason: 'control: the node took the first');
    expect(w.node.asked, hasLength(1), reason: 'control: and was handed no other');
    final line = qrClaimFaultLine(w.c.claimFault!);
    expect(line, isNot(contains('does not take claims')));
    expect(line, contains('o node could be reached'));
  });

  // ---- H. rules no test held: these pass on the code the lanes read, and fail when the rule goes ----

  group('guards', () {
    test('VS-R5-V4: a vote pressed that finds no network waits, and is not given up', () async {
      final two = testShe * BigInt.two;
      final w = cuttable(0x3e, [two, two, two]);
      await w.c.round();
      expect(await lockPi(w.c), 'done');
      await landAndAnchor(w.node.chain, w.node, w.c);
      final live = w.c.sync.ledger.locks.live.single;
      expect(await withNoNetwork(w, (prove) => refusal(w.c.vote(lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: prove))), 'done');
      expect(w.c.votesQueued, 1);
    });

    test('VS-R5-V6: a lock beside a send goal whose link closed, and that landed, does not end the send goal', () => lostLock(0x44, 'qr_wallet_closed'));

    test('the Privacy VPN\'s payment that finds no network keeps the reason its billing takes the spend back on', () async {
      final w = cuttable(0x46, [testShe]);
      await w.c.round();
      final reason = await withNoNetwork(
          w, (prove) => refusal(w.c.send(to: payeeOf(0x46), amount: half, fee: testLevy, book: testBook, prove: prove)));
      expect(reason, 'qr_send_no_node');
    });

    test('a goal still ends when the chain shows that a transaction this wallet does not know took its amount after it began', () async {
      final w = wallet(List.filled(20, _coin), seed: 0x48, pick: (_) => 0);
      addTearDown(w.c.dispose);
      await w.c.round();
      expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
      final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
      await toGoalEnd(w.chain, w.node, w.c);
      await landAndAnchor(w.chain, w.node, w.c);
      expect(testHeld(w.payee), three, reason: 'control: the send went, once');
      final again = testController(testSync(w.keys), w.node, saved: backup, pick: (_) => 0);
      addTearDown(again.dispose);
      await again.round();
      expect(again.coinGoal, isNull);
      expect(again.coinFault, 'qr_coins_moved');
      expect(w.node.handed, isEmpty, reason: 'never paid twice');
    });
  });
}
