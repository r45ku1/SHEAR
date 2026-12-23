// Round 2 of the review lanes on automatic coin control (21 Dec 2026). Each case is a finding of
// a lane, stated as the user would meet it, over the real QrWalletController and QrWalletSync
// with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and prover. Every
// case here builds with the code as the lanes read it, so each one that fails there fails on what
// the wallet does, not on a name it lacks (qr_coin_control_r2_api_test.dart holds those).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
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
import 'package:shear_wallet/shear_theme_prefs.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE
final BigInt _credit = BigInt.from(1000000000); // 0.01 SHE a share
BigInt _she(String text) => qrParseShe(text)!;

/// A stand-in node whose hand-ins fail as a link that closed under them does.
class _DropNode extends TestNode {
  _DropNode(super.chain);
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    asked.add(item);
    throw QrError('qr_wallet_closed');
  }
}

/// A link to the stand-in node that can be made to fail its next read as a dropped link does.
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

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrPayCode payeeOf(int seed) => qrMainPayCode(keysOf(seed + 1), addressIndex: 0);

  ({QrWalletKeys keys, TestChain chain, TestNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to, List<Map<String, Object?>> saves}) wallet(
    List<BigInt> coins, {
    required int seed,
    Object? saved,
    int Function(int max)? pick,
    int backgroundIdleRounds = qrBackgroundIdleRounds,
    Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
    TestNode Function(TestChain chain)? nodeOf,
  }) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final ch = testChainWith(keys, coins, others: [payee]);
    final node = nodeOf == null ? TestNode(ch) : nodeOf(ch);
    final saves = <Map<String, Object?>>[];
    final c = testController(testSync(keys), node,
        save: (s) async => saves.add(s), saved: saved, pick: pick, backgroundIdleRounds: backgroundIdleRounds, prove: prove);
    return (keys: keys, chain: ch, node: node, c: c, payee: payee, to: payeeOf(seed), saves: saves);
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    } on TimeoutException {
      return 'timeout';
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

  // ---- A. the send or lock a goal makes by itself, when it does not go (CA P2-2, FUX P2-1) ----

  test('a send the wallet makes by itself, only part of which the node took, says what went and to check History, never to try again', () async {
    final w = wallet(List.filled(3, _coin), seed: 0x21, saved: sendGoal(0x21, _she('0.8')));
    addTearDown(w.c.dispose);
    w.node.answerOf = (n) => n == 1 ? const QrSubmitAnswer(false, 'mempool_full') : null;
    await w.c.round();
    expect(w.node.handed.length, 1, reason: 'control: the node took one of the two transactions');
    expect(w.c.coinGoal, isNull);
    final line = qrCoinGoalLine(w.c)!;
    expect(line, isNot(contains('try again')));
    expect(line, isNot(contains('coins are safe')));
    expect(line, contains('Check History before you send the rest'));
    expect(line, contains('may still land'), reason: 'a node refused that part, and it has left the wallet');
    expect(line, isNot(contains('qr_')), reason: 'no raw reason code');
  });

  test('a send the wallet makes by itself that the node refuses whole is held, and not asked for again', () async {
    final w = wallet(List.filled(3, _coin), seed: 0x23, saved: sendGoal(0x23, _she('0.5')));
    addTearDown(w.c.dispose);
    w.node.answer = const QrSubmitAnswer(false, 'mempool_full');
    await w.c.round();
    expect(w.node.asked.length, 1, reason: 'control: one transaction, refused');
    expect(qrHoldLine(w.c), allOf(contains('mempool_full'), contains('may still land'), contains('do not ask for it again')));
    expect(qrCoinGoalLine(w.c), isNull, reason: 'said once');
    expect(w.c.spendable, _coin * BigInt.from(3 - w.c.handedTxs.single.spent.length));
  });

  test('a send the wallet makes by itself whose link drops under the hand-in may still land: check History, not try again', () async {
    final w = wallet(List.filled(3, _coin), seed: 0x25, saved: sendGoal(0x25, _she('0.5')), nodeOf: _DropNode.new);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(w.node.asked.length, 1, reason: 'control: it was handed in');
    final line = qrCoinGoalLine(w.c)!;
    expect(line, contains('may still land'));
    expect(line, contains('check History'));
    expect(line, isNot(contains('try again')));
    expect(line, isNot(contains('coins are safe')));
  });

  test('no line for a merging that stopped asks the user to try again', () {
    for (final reason in ['qr_coins_failed', 'qr_spend_note_held', 'qr_pay_partial:140000000000:qr_send_timeout', 'anything']) {
      expect(qrCoinFaultLine(reason), isNot(contains('try again')), reason: reason);
    }
  });

  // ---- B. the goal's end builds by itself and starts no goal (WH N-P2-2, VS N4, CA P3-1) ----

  test('a lock goal whose coin a send asks for while the goal is saved as done does not hang the wallet: the lock goes', () async {
    final coins = [_she('2'), _she('1.2'), _she('0.5'), _she('0.5'), _she('0.5')];
    final w = wallet(coins, seed: 0x27);
    await w.c.round();
    final goal = {
      'kind': 'lock',
      'need': (qrLockUnits[0] + testLevy).toString(),
      'fee': testLevy.toString(),
      'steps': 1,
      'step': 1,
      'locks': 1,
      'unit': 0,
      'waiting': <String>[],
      'unlock': w.c.sync.ledger.locks.nextLockUnlock,
    };
    w.c.dispose();
    late final QrWalletController c;
    var armed = true;
    final asked = <Future<String>>[];
    c = testController(testSync(w.keys), w.node, saved: goal, save: (state) async {
      // The save that writes the goal as done: a send of the user's comes in the middle of it.
      if (armed && !state.containsKey('coinGoal') && c.phase == QrWalletPhase.atTip) {
        armed = false;
        asked.add(refusal(c.send(to: w.to, amount: _she('1.1'), fee: testLevy, book: testBook, prove: testProve)));
      }
    });
    addTearDown(c.dispose);
    expect(await refusal(c.round().timeout(const Duration(seconds: 10))), 'done', reason: 'the round ends');
    expect(asked.length, 1, reason: 'control: the send was asked for in that save');
    expect(await refusal(asked.single.timeout(const Duration(seconds: 10))), isNot('timeout'), reason: 'and the send asked for meanwhile gets its answer');
    w.node.mine();
    await c.round().timeout(const Duration(seconds: 10));
    expect(c.sync.ledger.locks.live.length, 1, reason: 'the lock the user pressed is on the chain');
    // Coin work goes on: the wallet is not stuck behind its own guard.
    expect(await refusal(c.lock(locks: 1, unit: 1, fee: testLevy, book: testBook, prove: testProve).timeout(const Duration(seconds: 10))), isNot('timeout'));
  });

  // ---- C. a step is saved before its first proof (WH N-P2-1, CA P2-1) ----

  test('a copy of the wallet file made while a goal\'s merges are proved names their coins, and put back later it does not pay again', () async {
    final gate = Completer<void>();
    Future<Uint8List> gated(Map<String, Object?> inputs) async {
      await gate.future;
      return Uint8List(0);
    }

    final w = wallet(List.filled(20, _coin), seed: 0x29);
    await w.c.round();
    final three = testShe * BigInt.from(3);
    final paying = w.c.pay(to: w.to, amount: three, fee: testLevy, book: testBook, prove: gated);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // A block comes while the merges are proved: the round saves the wallet.
    w.chain.empty(w.chain.height + 1);
    await w.c.round();
    final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
    expect(w.node.asked, isEmpty, reason: 'control: no merge is handed in yet');
    expect(backup['waiting'], isNotEmpty, reason: 'the copy names the coins the step in progress makes');
    gate.complete();
    expect((await paying).merging, isTrue);
    for (var i = 0; i < 12 && w.c.coinGoal != null; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    await landAndAnchor(w.chain, w.node, w.c);
    expect(testHeld(w.payee), three, reason: 'control: the send went, once');
    w.c.dispose();
    // The copy is put back, after the send went.
    final again = testController(testSync(w.keys), w.node, saved: backup);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(testHeld(w.payee), three, reason: 'never paid twice');
    expect(again.coinGoal, isNull);
  });

  test('a lock goal whose app is closed while a later step\'s merges are proved goes on when opened again, to the lock', () async {
    final gate = Completer<void>();
    var proofs = 0;
    Future<Uint8List> prover(Map<String, Object?> inputs) async {
      proofs += 1;
      // The four merges of step 1 and the first of step 2 are proved; the next one never is.
      if (proofs > 5) await gate.future;
      return Uint8List(0);
    }

    final w = wallet(List.filled(10, _coin), seed: 0x2b, pick: (_) => 0);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: prover)), 'qr_lock_merging');
    expect(w.node.handed.length, 4, reason: 'control: step 1');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.node.handed, isEmpty, reason: 'control: the drawn wait');
    w.chain.empty(w.chain.height + 1);
    unawaited(w.c.round());
    await until(() => w.node.handed.length == 1);
    expect(w.node.handed.length, 1, reason: 'control: the first merge of step 2 is with the node, the second is being proved');
    final state = w.saves.last['coinGoal'];
    // The app is closed here. The merge the node took lands.
    w.c.dispose();
    w.node.mine();
    w.chain.empty(w.chain.height + qrAnchorMinDepth + qrAnchorStep);
    final c = testController(testSync(w.keys), w.node, saved: state, pick: (_) => 0);
    addTearDown(c.dispose);
    await c.round();
    expect(c.coinFault, isNot('qr_coins_moved'), reason: 'its own merge moved the coin: no other transaction did');
    expect(c.coinGoal, isNotNull, reason: 'the goal goes on');
    for (var i = 0; i < 16 && c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, c);
    }
    expect(c.coinFault, isNull);
    expect(c.sync.ledger.locks.live.length, 1, reason: 'the lock the user pressed, after the restart');
  });

  // ---- D. the goal's merged coins are kept for it through the drawn wait (VS N5, WH N-P3-5) ----

  test('a second Lock while a lock goal waits its drawn blocks is refused: the merged coins are kept for the goal, out of Spendable', () async {
    final w = wallet([_she('2'), _she('0.6'), _she('0.6')], seed: 0x2d, pick: (max) => max - 1);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging');
    expect(w.node.handed.length, 1, reason: 'control: one merge');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: an anchor holds the merged coin and the drawn wait runs');
    expect(w.node.handed, isEmpty);
    expect(w.c.spendable, _she('2'), reason: 'the merged coin is the goal\'s until its lock goes: not in Spendable');
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_coins_busy');
    expect(w.node.handed, isEmpty, reason: 'no second lock');
    for (var i = 0; i < 20 && w.c.coinGoal != null; i++) {
      w.chain.empty(w.chain.height + 1);
      await w.c.round();
    }
    w.node.mine();
    await w.c.round();
    expect(w.c.coinFault, isNull);
    expect(w.c.sync.ledger.locks.live.length, 1, reason: 'one lock, the goal\'s');
  });

  test('a second Send while the wallet merges for a send it makes by itself is refused, whatever its amount', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x2f, pick: (max) => max - 1);
    addTearDown(w.c.dispose);
    await w.c.round();
    final three = testShe * BigInt.from(3);
    expect((await w.c.pay(to: w.to, amount: three, fee: testLevy, book: testBook, prove: testProve)).merging, isTrue);
    await landAndAnchor(w.chain, w.node, w.c);
    expect(await refusal(w.c.pay(to: w.to, amount: _she('0.1'), fee: testLevy, book: testBook, prove: testProve)), 'qr_coins_busy');
    expect(w.node.handed, isEmpty);
    expect(qrSendFaultLine('qr_coins_busy'), kQrCoinsBusy);
  });

  test('a payment asked for again while its coins goal waits the drawn blocks does not spend the goal\'s coin: the goal ends without a fault', () async {
    final w = wallet([_she('0.6'), _she('0.6'), _she('0.6')], seed: 0x31, pick: (max) => max - 1);
    addTearDown(w.c.dispose);
    await w.c.round();
    Future<String> send() => refusal(w.c.send(to: w.to, amount: _she('1.5'), fee: testLevy, book: testBook, prove: testProve));
    expect(await send(), 'qr_spend_merging');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    expect(await send(), 'qr_spend_merging', reason: 'still merging: the wait is part of it');
    await w.c.round();
    expect(w.c.coinFault, isNull, reason: 'no "another transaction spent a merged coin" for the goal\'s own payment');
    for (var i = 0; i < 20 && w.c.coinGoal != null; i++) {
      w.chain.empty(w.chain.height + 1);
      await w.c.round();
    }
    expect(w.c.coinGoal, isNull);
    expect(w.c.coinFault, isNull);
    expect(await send(), 'done', reason: 'the payment goes once the merging is done');
  });

  // ---- E. what the parts of a split send pay is drawn (PA-6) ----

  test('the parts of a split send do not pay in the ratio of the sender\'s coins: what each pays is drawn', () {
    final coins = <QrCoin>[for (var i = 0; i < 4; i++) (position: i + 1, value: _coin)];
    final seen = <String>{};
    for (var i = 0; i < 40; i++) {
      final parts = qrSplitPay(coins, testShe, testLevy)!;
      expect(parts.length, 2);
      expect(parts.fold(BigInt.zero, (s, p) => s + p.amount), testShe, reason: 'the payee gets exactly what was typed');
      for (final p in parts) {
        expect(p.amount > BigInt.zero && p.change > BigInt.zero, isTrue, reason: 'part $p pays and leaves change');
        expect(p.amount + p.change + testLevy, _coin * BigInt.from(p.positions.length));
      }
      seen.add(parts.map((p) => p.amount).join(','));
    }
    // Paid in proportion, every send of 1 SHE from these coins was the same two amounts, 2 to 1:
    // the payee read the coin size off them.
    expect(seen.length, greaterThan(1));
  });

  // ---- F. the terms of the block a lock lands in (VS N1) ----

  test('a lock goal that finishes at the epoch\'s last-but-one tip does not hand in a lock that would open the next epoch', () async {
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x33);
    w.chain.empty(qrReserveRegtest.epochBlocks - 1);
    final c = testController(testSync(w.keys), w.node, saved: {
      'kind': 'lock',
      'need': (qrLockUnits[0] + testLevy).toString(),
      'fee': testLevy.toString(),
      'steps': 1,
      'step': 1,
      'locks': 1,
      'unit': 0,
      'waiting': <String>[],
      'unlock': 1,
    });
    addTearDown(c.dispose);
    w.c.dispose();
    await c.round();
    expect(c.sync.ledger.height, qrReserveRegtest.epochBlocks - 1, reason: 'control: the last-but-one tip of epoch 0');
    expect(w.node.handed, isEmpty, reason: 'it would land past the epoch\'s end and unlock an epoch later');
    expect(c.coinFault, 'qr_lock_terms_moved');
  });

  test('a lock whose terms move while its proof is built is not handed in, and its coins are free again', () async {
    final gate = Completer<void>();
    Future<Uint8List> gated(Map<String, Object?> inputs) async {
      await gate.future;
      return Uint8List(0);
    }

    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x61);
    addTearDown(w.c.dispose);
    w.chain.empty(qrReserveRegtest.epochBlocks - 2);
    await w.c.round();
    final locking = refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: gated));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // A block comes while the proof is built: a lock handed in now lands past the epoch's end.
    w.chain.empty(w.chain.height + 1);
    await w.c.round();
    gate.complete();
    expect(await locking, 'qr_lock_terms_moved');
    expect(w.node.asked, isEmpty);
    expect(w.c.spendable, two * BigInt.two, reason: 'its coins are free again');
    expect(qrVortexFaultLine('qr_lock_terms_moved'), contains('Nothing was locked'));
  });

  test('a merge plan over 20,000 coins takes well under a second, not seconds at every round of a goal', () {
    final coins = <QrCoin>[for (var i = 0; i < 20000; i++) (position: i, value: BigInt.from(1000000 + i))];
    final need = coins.skip(10).fold(BigInt.zero, (s, c) => s + c.value);
    final watch = Stopwatch()..start();
    final step = qrMergeStep(coins, need, BigInt.one, target: 2);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(step, isNotNull);
    expect(step!.pairs.length, greaterThan(9000), reason: 'control: nearly every coin is needed, the plan the old loop summed again for each');
  }, timeout: const Timeout(Duration(seconds: 120)));

  // ---- I. a dropped link dials the node held first (PA-11, PA-10) ----

  test('back at the front with public nodes, and after a dropped read, the wallet dials the node it held, not every node', () async {
    final keys = keysOf(0x35);
    final chain = testChainWith(keys, [_coin]);
    final node = TestNode(chain);
    const a = QrNodeAddress('node-a.example', 30604), b = QrNodeAddress('node-b.example', 30604);
    final dials = <QrNodeAddress>[];
    var aDown = true, drop = false;
    final c = QrWalletController(
      // A hash that meets any work: the wallet samples the work of a node not on its own
      // machine, and the stand-in chain made none.
      sync: QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook),
          genesis: testRegtest.genesis,
          hash: (_) => Uint8List(32)..[31] = 1,
          nowMs: () => testNow),
      nodes: () => [a, b],
      connect: (x) async {
        dials.add(x);
        if (x == a && aDown) throw const SocketException('refused');
        return _FaultLink(node, () {
          if (!drop) return false;
          drop = false;
          return true;
        });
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
    expect(dials, [b], reason: 'back at the front: only the node held is rung');
    // The link drops in the middle of a read.
    dials.clear();
    drop = true;
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(dials, [b], reason: 'a dropped link: the node held is dialled again, alone');
    expect(c.node, b);
  });

  // ---- J. a merge the node does not take (FUX P3-6, CA P3-3) ----

  test('a node that refuses the wallet\'s own merges is not asked, and no proof built, every round', () async {
    final w = wallet(List.filled(12, _coin), seed: 0x37, backgroundIdleRounds: 1, pick: (_) => 0);
    addTearDown(w.c.dispose);
    w.node.answer = const QrSubmitAnswer(false, 'wallet_submit_off');
    for (var i = 0; i < 10; i++) {
      await w.c.round();
    }
    expect(w.node.asked, isNotEmpty, reason: 'control: it tried');
    expect(w.node.asked.length, lessThanOrEqualTo(4), reason: 'each refusal doubles the quiet wait before the next try');
    expect(w.c.spendable, _coin * BigInt.from(12 - 2 * w.node.asked.length), reason: 'only what was handed in is held');
  });

  test('a goal step of which the node takes nothing ends the goal and says that the merge may still land', () async {
    final w = wallet(List.filled(10, _coin), seed: 0x39, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging');
    await landAndAnchor(w.chain, w.node, w.c);
    w.node.answer = const QrSubmitAnswer(false, 'mempool_full');
    final before = w.node.asked.length;
    for (var i = 0; i < 6; i++) {
      w.chain.empty(w.chain.height + 1);
      await w.c.round();
    }
    expect(w.node.asked.length, before + 1, reason: 'one refused merge, not one a round');
    expect(w.c.coinGoal, isNull);
    final line = qrCoinGoalLine(w.c)!;
    expect(line, allOf(contains('a node refused one merge'), contains('may still land'), contains('was not sent or locked')));
    expect(line, isNot(contains('try again')));
  });

  // ---- K. Stop merging stops the step in progress (CA P3-2) ----

  test('Stop merging during a step hands in no more merges, and the home card does not call the stopped merges the wallet\'s own', () async {
    final gate = Completer<void>();
    var proofs = 0;
    Future<Uint8List> prover(Map<String, Object?> inputs) async {
      proofs += 1;
      if (proofs > 1) await gate.future;
      return Uint8List(0);
    }

    final w = wallet(List.filled(10, _coin), seed: 0x3b);
    addTearDown(w.c.dispose);
    await w.c.round();
    final locking = refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: prover));
    await until(() => w.node.handed.length == 1);
    expect(w.node.handed.length, 1, reason: 'control: the first merge is with the node');
    await w.c.cancelCoinGoal();
    gate.complete();
    await locking;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(w.node.handed.length, 1, reason: 'the merges not handed in yet were let go');
    expect(w.c.spendable, _coin * BigInt.from(8), reason: 'their coins are free again: only the merge the node took holds two');
    // FUX P3-3: the merge on its way was the goal's, not one the wallet made by itself.
    expect(w.c.selfMerging, 0);
    expect(qrSelfMergeLine(w.c), isNull);
  });

  // ---- R. a step after merges no block took waits the drawn blocks too (PA-7) ----

  test('the step after a merge that never landed goes a drawn 1 to 16 blocks after its hold ends, not at a fixed distance', () async {
    final w = wallet(List.filled(10, _coin), seed: 0x3d, pick: (max) => 5, saved: {
      'kind': 'coins',
      'need': (testShe + testLevy).toString(),
      'fee': testLevy.toString(),
      'steps': 2,
      'step': 1,
      'waiting': ['ab' * 48],
      'nextAt': 41,
      // A file of before the anchor was kept: this is the height the step was made at and 40 blocks. It
      // is waited for up to 73 blocks past the last anchor with the root of its own: the coins of this
      // chain came after block 8, so block 81.
      'heldUntil': 26,
    });
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(w.node.handed, isEmpty, reason: 'control: the hold still runs at the tip 25');
    w.chain.empty(82);
    await w.c.round();
    expect(w.node.handed, isEmpty, reason: 'not in the first round after the hold ended');
    while (w.node.handed.isEmpty && w.chain.height < 115) {
      w.chain.empty(w.chain.height + 1);
      await w.c.round();
    }
    expect(w.c.sync.ledger.height, 82 + 1 + 5, reason: 'the drawn wait: 5 + 1 blocks on');
  });

  // ---- O, Q. what the screens say ----

  testWidgets('once the wallet has sent by itself, the Send form no longer says it will, and the goal line says it went', (tester) async {
    final w = wallet(List.filled(3, _coin), seed: 0x3f, saved: sendGoal(0x3f, _she('0.8')));
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    expect(w.node.handed.length, 2, reason: 'control: the wallet sent it by itself');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: w.c, book: testBook, prove: testProve)))));
    final line = tester.widget<Text>(find.byKey(const Key('coin-goal'))).data!;
    expect(line, contains('the wallet sent your send of ${sheText(_she('0.8'))} SHE by itself'));
    expect(find.byKey(const Key('coin-goal-stop')), findsNothing);
  });

  testWidgets('a send that needs merging first shows the merges and transactions its levies are for, not one levy', (tester) async {
    final w = wallet(List.filled(20, _coin), seed: 0x41);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: w.c, book: testBook, prove: testProve)))));
    await tester.enterText(find.byKey(const Key('flow-amount')), '3');
    await tester.pump();
    final levy = tester.widget<Text>(find.byKey(const Key('flow-send-levy'))).data!;
    expect(levy, isNot('Levy ${sheText(testLevy)} SHE'));
    expect(levy, 'Levy ${sheText(testLevy)} SHE a transaction: 1 merge first, then up to 4 transactions');
  });

  testWidgets('once the wallet has handed the lock in by itself, Vortex no longer says it will', (tester) async {
    final w = wallet([_she('2'), _she('0.6'), _she('0.6')], seed: 0x43, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: testBook, prove: testProve)))));
    await tester.ensureVisible(find.byKey(const Key('reserve-lock')));
    await tester.tap(find.byKey(const Key('reserve-lock')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('reserve-lock-status'))).data, kQrLockMerging, reason: 'control: merging first');
    await tester.runAsync(() async {
      await landAndAnchor(w.chain, w.node, w.c);
      for (var i = 0; i < 6 && w.c.coinGoal != null; i++) {
        w.chain.empty(w.chain.height + 1);
        await w.c.round();
      }
    });
    await tester.pump();
    expect(w.c.coinGoal, isNull, reason: 'control: the goal is over');
    expect(w.node.handed.length, 1, reason: 'control: the lock is with the node');
    expect(find.text(kQrLockMerging), findsNothing, reason: 'the wallet no longer "hands the lock in by itself": it has');
    expect(tester.widget<Text>(find.byKey(const Key('coin-goal'))).data, contains('handed your lock in by itself'));
  });

  // ---- G. the vote line at an epoch's end (VS N3, FUX P3-1) ----

  testWidgets('Vote: a fresh lock an anchor holds only after the epoch ends is not said to vote on a later ballot, nor in a count of blocks', (tester) async {
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x45);
    addTearDown(w.c.dispose);
    await tester.runAsync(() async {
      w.chain.empty(qrReserveRegtest.epochBlocks - 5);
      await w.c.round();
      await w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
      w.node.mine();
      await w.c.round();
    });
    expect(w.c.sync.ledger.height, qrReserveRegtest.epochBlocks - 4, reason: 'control: the lock is in block 476, the tip');
    expect(w.c.sync.ledger.locks.live.length, 1);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: testBook, prove: testProve)))));
    final line = tester.widget<Text>(find.byKey(const Key('reserve-vote-status'))).data!;
    expect(line, isNot(contains('later ballot')), reason: 'the ballot open now goes on in the next epoch');
    expect(line, isNot(startsWith('Your lock can vote in')), reason: 'no count of blocks: the next epoch waits for a lock');
    expect(line, 'Voting pauses when this epoch ends in 4 blocks. Your lock can vote once the next epoch starts with its first lock.');
  });

  // ---- S. rules no test pinned (mutants the lanes found alive) ----

  group('guards', () {
    test('a goal step builds and holds every pair before its first proof, and hands all four in (WH N-P3-3)', () async {
      final gate = Completer<void>();
      var proofs = 0;
      Future<Uint8List> prover(Map<String, Object?> inputs) async {
        proofs += 1;
        if (proofs == 1) await gate.future;
        return Uint8List(0);
      }

      // Ten coins of distinct values: a step of four pairs, the smallest first.
      final coins = [for (var i = 0; i < 10; i++) _coin + BigInt.from(i * 1000000)];
      final w = wallet(coins, seed: 0x47);
      addTearDown(w.c.dispose);
      await w.c.round();
      final locking = refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: prover));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();
      expect(await locking, 'qr_lock_merging');
      expect(w.node.handed.length, 4, reason: 'control: every pair is built and held before the first proof, so nothing can take one in between');
      expect(w.c.coinFault, isNull);
    });

    test('a send of four transactions past the node\'s burst: each one more waits as the node asks and then goes (CA P3-5)', () async {
      final keys = keysOf(0x63);
      final payee = testLedger(keysOf(0x64));
      final chain = testChainWith(keys, List.filled(10, _coin), others: [payee]);
      final node = TestNode(chain)
        ..burst = 2
        ..waits = 2;
      final c = QrWalletController(
        sync: testSync(keys),
        nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
        connect: (_) async => node,
        save: (_) async {},
        submitWait: Duration.zero,
      );
      addTearDown(c.dispose);
      await c.round();
      final paid = await c.pay(to: payeeOf(0x63), amount: _she('2.5'), fee: testLevy, book: testBook, prove: testProve);
      expect(paid.sent.length, 4, reason: 'control: four transactions');
      expect(node.handed.length, 4, reason: 'all four went');
      expect(node.asked.length, 2 + 3 + 3, reason: 'two in the burst, then two waits before each of the others');
      node.mine();
      expect(testHeld(payee), _she('2.5'));
    });

    test('a send from a second device of the same seed that spends the coins of one the node holds is refused, and its coins are free again once the chain shows that one (CA P3-5)', () async {
      final keys = keysOf(0x65);
      final chain = testChainWith(keys, List.filled(3, _coin));
      final node = TestNode(chain)..conflicts = true;
      final one = testController(testSync(keys), node), two = testController(testSync(keys), node);
      addTearDown(one.dispose);
      addTearDown(two.dispose);
      await one.round();
      await two.round();
      final to = payeeOf(0x65);
      expect(await refusal(one.pay(to: to, amount: _she('0.5'), fee: testLevy, book: testBook, prove: testProve)), 'done');
      expect(await refusal(two.pay(to: to, amount: _she('0.5'), fee: testLevy, book: testBook, prove: testProve)), 'qr_refused_held');
      expect(node.handed.length, 1);
      expect(two.handedTxs, hasLength(1));
      expect(two.spendable, lessThan(_coin * BigInt.from(3)));
      node.mine();
      await two.round();
      expect(two.handedTxs, isEmpty);
      expect(two.spendable, two.sync.ledger.spendable, reason: 'nothing of the refused send is held');
    });

    test('a goal that takes more steps than planned and two stops with qr_coins_stuck (CA P3-5)', () async {
      final w = wallet(List.filled(10, _coin), seed: 0x49, saved: {
        'kind': 'coins',
        'need': (testShe + testLevy).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 3,
        'waiting': <String>[],
      });
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(w.c.coinGoal, isNull);
      expect(w.c.coinFault, 'qr_coins_stuck');
      expect(w.node.asked, isEmpty);
    });

    test('a hand-in the node keeps asking to wait for is given up after submitTries more tries (CA P3-5)', () async {
      final keys = keysOf(0x4b);
      final chain = testChainWith(keys, List.filled(3, _coin));
      final node = TestNode(chain)..answer = const QrSubmitAnswer(false, 'wallet_submit_rate');
      final c = QrWalletController(
        sync: testSync(keys),
        nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
        connect: (_) async => node,
        save: (_) async {},
        submitWait: Duration.zero,
      );
      addTearDown(c.dispose);
      await c.round();
      expect(await refusal(c.pay(to: payeeOf(0x4b), amount: _she('0.5'), fee: testLevy, book: testBook, prove: testProve)), 'qr_refused_held');
      expect(node.asked.length, 1 + QrWalletController.submitTries);
    });

    test('the waits are drawn over their whole ranges: a step 1 to 16 blocks, a merge of the wallet\'s own from the idle rounds to twice that (PA-8, VS N8)', () async {
      final asked = <int>[];
      int pick(int max) {
        asked.add(max);
        return max - 1;
      }

      final w = wallet(List.filled(10, _coin), seed: 0x4d, pick: pick);
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging');
      await landAndAnchor(w.chain, w.node, w.c);
      expect(asked, [qrVoteSpreadBlocks], reason: 'the step\'s wait is drawn from 16');
      final seen = w.c.sync.ledger.height;
      while (w.node.handed.isEmpty && w.chain.height < seen + 30) {
        w.chain.empty(w.chain.height + 1);
        await w.c.round();
      }
      expect(w.c.sync.ledger.height, seen + 1 + (qrVoteSpreadBlocks - 1), reason: 'the longest wait: 16 blocks after the first it could');

      asked.clear();
      final own = wallet(List.filled(12, _coin), seed: 0x4f, backgroundIdleRounds: 3, pick: pick);
      addTearDown(own.c.dispose);
      for (var i = 0; i < 5; i++) {
        await own.c.round();
      }
      expect(asked, [3 + 1], reason: 'drawn once, from 0 to the idle rounds');
      expect(own.node.handed, isEmpty, reason: 'the longest wait is twice the idle rounds');
      await own.c.round();
      expect(own.node.handed.length, 1);
    });

    test('after a merge of the wallet\'s own lands, the next waits a fresh drawn quiet spell: never one a block (PA-9, CA P3-5)', () async {
      final asked = <int>[];
      final w = wallet(List.filled(14, _coin), seed: 0x51, backgroundIdleRounds: 2, pick: (max) {
        asked.add(max);
        return 1;
      });
      addTearDown(w.c.dispose);
      for (var i = 0; i < 3; i++) {
        await w.c.round();
      }
      expect(w.node.handed.length, 1, reason: 'control: the first merge, after 2 + 1 quiet rounds');
      w.node.mine();
      await w.c.round();
      expect(w.node.handed, isEmpty, reason: 'the round its block is read in: quiet for one round only');
      await w.c.round();
      expect(w.node.handed, isEmpty, reason: 'two quiet rounds: the drawn one more is still to come');
      await w.c.round();
      expect(w.node.handed.length, 1, reason: 'the next merge, a fresh 2 + 1 quiet rounds after the last');
      expect(asked.length, 2, reason: 'a wait drawn for each merge');
    });

    test('a lock goal read back without its unlock epoch is dropped (VS N8)', () {
      final w = wallet([_coin], seed: 0x53, saved: {
        'kind': 'lock',
        'need': (qrLockUnits[0] + testLevy).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'locks': 1,
        'unit': 0,
        'waiting': <String>[],
      });
      addTearDown(w.c.dispose);
      expect(w.c.coinGoal, isNull);
    });

    test('the unlock epoch of a lock that opens a waiting epoch is the one it gets (VS N7)', () async {
      final two = testShe * BigInt.two;
      final w = wallet([two, two], seed: 0x55);
      addTearDown(w.c.dispose);
      w.chain.empty(qrReserveRegtest.epochBlocks);
      await w.c.round();
      final locks = w.c.sync.ledger.locks;
      expect(locks.epoch.waiting, isTrue, reason: 'control: epoch 1 waits for its first lock');
      final want = locks.nextLockUnlock;
      expect(want, 2, reason: 'control');
      await w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
      w.node.mine();
      await w.c.round();
      expect(w.c.sync.ledger.locks.live.single.unlock, want);
    });

    test('claims taken and claims still being proved are both said, in one line (FUX P3-10)', () async {
      final keys = keysOf(0x57);
      final file = testShares(keys, 60, 0x64);
      final maker = testLedger(keys)..importMinedShares(file.text);
      final chain = TestChain([maker], testRegtest.genesis);
      chain.empty(9);
      chain.add(credits: [
        for (var i = 0; i < 60; i++) {'amount': _credit, 'commitment': file.cms[i]},
      ]);
      chain.empty(25);
      final sync = testSync(keys);
      sync.ledger.importMinedShares(file.text);
      final gate = Completer<void>();
      var proofs = 0;
      Future<Uint8List> prover(Map<String, Object?> inputs) async {
        proofs += 1;
        if (proofs > 1) await gate.future;
        return Uint8List(0);
      }

      final c = testController(sync, TestNode(chain));
      addTearDown(c.dispose);
      await c.round();
      final claiming = c.claimAll(fee: testLevy, book: testBook, prove: prover);
      await until(() => c.claimingNow > BigInt.zero && c.claimBuilding > BigInt.zero);
      expect(c.claimingNow > BigInt.zero && c.claimBuilding > BigInt.zero, isTrue, reason: 'control: one claim taken, one being proved');
      expect(qrClaimingLine(c), '${qrClaimedLine(c.claimingNow)} ${qrClaimBuildingLine(c.claimBuilding)}');
      gate.complete();
      await claiming;
    });

    test('two theme writes not waited for both land, and the last one is kept (WH N-P3-6)', () async {
      final dir = Directory.systemTemp.createTempSync('theme-two-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final prefs = ShearThemePrefs.beside(File('${dir.path}/session.json'));
      final first = prefs.writeDark(true), second = prefs.writeDark(false);
      await first;
      await second;
      expect(prefs.readDark(), isFalse);
      expect(dir.listSync().map((e) => e.uri.pathSegments.last).where((n) => n.endsWith('.tmp')), isEmpty);
    });
  });
}
