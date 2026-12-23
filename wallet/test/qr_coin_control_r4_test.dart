// Round 4 of the review lanes on automatic coin control (21 Dec 2026). Each case is a finding of
// a lane, stated as the user would meet it, over the real QrWalletController and QrWalletSync
// with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and prover. Every
// case here builds with the code as the lanes read it, so each one that fails there fails on what
// the wallet does, not on a name it lacks. The cases of the group `guards` pass there too: each
// holds a rule no test held, and fails when the rule is taken out. So does one case outside it, of a
// lock still waiting for its block when a second lock starts merging: it passed on that code too.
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
import 'package:shear_wallet/qr/qr_waiting_table.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE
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

/// A stand-in node that takes the hand-in number [loseAt] (from 0), and whose link closes before
/// its answer gets back.
class _LostAnswerNode extends TestNode {
  _LostAnswerNode(super.chain);
  int? loseAt;
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final n = asked.length;
    final said = await super.submit(item);
    if (n == loseAt) throw QrError('qr_wallet_closed');
    return said;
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

  // ---- A. what was on its way when the goal started (CA P2-1, WH P2-1, VS W1, FUX P2-1) ----

  test('CA P2-1 / WH P2-1 / VS W1 / FUX P2-1: a send still waiting for its block when a second send starts merging does not end that merging', () async {
    final w = wallet([testShe * BigInt.from(10), ...List.filled(20, _coin)], seed: 0x44, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control: the coin of 10 SHE pays the first send');
    expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control: the second needs merging');
    // The next block holds the first send and the merge.
    w.node.mine();
    await w.c.round();
    expect(w.c.coinFault, isNull, reason: 'no other transaction spent a merged coin');
    expect(w.c.coinGoal, isNotNull);
    for (var i = 0; i < 6 && testHeld(w.payee) < five + three; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.c.coinFault, isNull);
    expect(testHeld(w.payee), five + three, reason: 'the send the wallet promised went, once');
  });

  test('CA P2-1 / WH P2-1 / VS W1 / FUX P2-1: a lock still waiting for its block when a second lock starts merging does not end that merging', () async {
    final w = wallet([qrLockUnits[0] + testLevy, ...smalls], seed: 0x46, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await lockPi(w.c), 'done', reason: 'control: the exact coin carries the first lock');
    expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control: the second needs merging');
    for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.length < 2; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
      expect(w.c.coinFault, isNull);
    }
    expect(w.c.sync.ledger.locks.live, hasLength(2), reason: 'the lock the wallet promised went');
  });

  test('CA P2-1 / WH P2-1 / VS W1 / FUX P2-1: a send still waiting for its block when a lock starts merging does not end that merging', () async {
    final w = wallet([_she('6'), ...smalls], seed: 0x48, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control: the coin of 6 SHE pays the send');
    expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control: the lock needs merging');
    for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
      expect(w.c.coinFault, isNull);
    }
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'the lock the wallet promised went');
    expect(testHeld(w.payee), five);
  });

  test('VS W1: a lock pressed while the wallet\'s own send is proved is not ended when that send lands', () async {
    final gate = Completer<void>();
    final w = wallet([_she('6'), ...smalls], seed: 0x4a, saved: sendGoal(0x4a, five), pick: (_) => 0, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    });
    addTearDown(w.c.dispose);
    final round = w.c.round();
    await until(() => w.c.coinEnding != null);
    expect(w.c.coinEnding, 'send:$five', reason: 'control: the wallet\'s own send is being proved');
    final locking = lockPi(w.c);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    gate.complete();
    await round;
    expect(await locking, 'qr_lock_merging', reason: 'control: the lock needs merging');
    for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
      expect(w.c.coinFault, isNull);
    }
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'the lock the wallet promised went');
    expect(testHeld(w.payee), five);
  });

  // ---- B. the line of how a goal ended (CA P2-2, WH P3-1) ----

  test('CA P2-2a / WH P3-1a: a Privacy VPN top-up does not take away the line that the wallet\'s own send may still land', () async {
    final w = wallet(List.filled(4, _coin), seed: 0x4c, saved: sendGoal(0x4c, half), nodeOf: _DropNode.new);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('may still land'), reason: 'control');
    expect(await topUp(w.c, w.to), 'qr_wallet_closed');
    expect(w.node.asked, hasLength(2), reason: 'control: the top-up was built and handed in');
    expect(qrCoinGoalLine(w.c), contains('may still land'), reason: 'the user has not answered it');
  });

  test('CA P2-2a / WH P3-1a: a Privacy VPN top-up does not take away the line that the wallet\'s own send was not handed in', () async {
    final w = wallet(List.filled(4, _coin), seed: 0x4e, saved: sendGoal(0x4e, half), prove: testProveBut({0}));
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'), reason: 'control');
    expect(await topUp(w.c, w.to), 'done');
    expect(w.node.handed, hasLength(1), reason: 'control: the top-up went');
    expect(w.c.coinFault, startsWith('qr_goal_failed:send'));
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'));
  });

  test('CA P2-2a / WH P3-1a: a Privacy VPN top-up does not take away the line that the node has the wallet\'s own send', () async {
    final w = wallet(List.filled(4, _coin), seed: 0x50, saved: sendGoal(0x50, half));
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('The node has it.'), reason: 'control');
    expect(await topUp(w.c, w.to), 'done');
    expect(qrCoinGoalLine(w.c), contains('The node has it.'), reason: 'no block holds it yet');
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
    test('CA P2-2b / WH P3-1b: that the wallet\'s own $kind was not handed in is still said when a $other was waiting to merge', () async {
      final seed = kind == 'send' ? 0x52 : 0x54;
      final gate = Completer<void>(), provesBut = testProveBut({0});
      final w = wallet(k.coins, seed: seed, saved: k.saved(seed), pick: (_) => 0, prove: (inputs) async {
        await gate.future;
        return provesBut(inputs);
      });
      addTearDown(w.c.dispose);
      final round = w.c.round();
      await until(() => w.c.coinEnding != null);
      expect(w.c.coinEnding, startsWith('$kind:'), reason: 'control: the wallet\'s own $kind is being proved');
      final asking = k.ask(w.c, w.to);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      await round;
      expect(await asking, isTrue, reason: 'control: the $other needs merging');
      expect(w.c.coinGoal?.kind, other, reason: 'control: and is merged for now');
      expect(w.c.coinFault, 'qr_goal_failed:$kind:qr_prover_exit');
      expect(qrCoinGoalLine(w.c), contains('your $kind was not handed in'), reason: 'the user is told, not only the controller');
    });
  }

  // ---- C. what counts as sent beside the goal (CA P3-5, WH P3-2, VS W2) ----

  // The wallet file is put back from a copy made after the send or lock beside the goal did not go.
  // The goal's own had gone since then from another coin, so only the amounts tell that it did.
  test('CA P3-5 / WH P3-2b / VS W2: a lock the node refused beside a send goal does not hide from a restored copy that the send went', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x56, pick: (_) => 0);
    await w.c.round();
    expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
    expect(w.node.handed, hasLength(1), reason: 'control: one merge');
    w.node.mine();
    mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the send waits its drawn blocks');
    w.node.answerOf = (n) => n == 1 ? const QrSubmitAnswer(false, 'mempool_full') : null;
    expect(await lockPi(w.c), 'qr_refused_held', reason: 'control: the node refused the lock');
    await w.c.round();
    final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
    for (var i = 0; i < 6 && w.c.coinGoal != null; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    await landAndAnchor(w.chain, w.node, w.c);
    expect(testHeld(w.payee), three, reason: 'control: the send went, once');
    w.c.dispose();
    final again = testController(testSync(w.keys), w.node, saved: backup, pick: (_) => 0);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(testHeld(w.payee), three, reason: 'never paid twice');
    expect(again.coinGoal, isNull);
  });

  test('CA P3-5 / WH P3-2b / VS W2: a send whose proof failed beside a lock goal does not hide from a restored copy that the lock went', () async {
    final w = wallet(smalls, seed: 0x58, pick: (_) => 0);
    await w.c.round();
    expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
    w.node.mine();
    mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the lock waits its drawn blocks');
    expect(await refusal(pay(w.c, w.to, five, prove: (_) async => throw QrError('qr_prover_exit'))), 'qr_prover_exit', reason: 'control: the send failed');
    await w.c.round();
    final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
    // The lock is made from the coin of 10 SHE and leaves the merged one alone.
    for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'control: the lock went, once');
    w.c.dispose();
    final again = testController(testSync(w.keys), w.node, saved: backup, pick: (_) => 0);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(again.sync.ledger.locks.live, hasLength(1), reason: 'never locked twice');
    expect(again.coinGoal, isNull);
  });

  test('VS W2: of a split send beside a lock goal only the part that went is counted, so a restored copy still sees that the lock went', () async {
    final w = wallet([_she('2'), _she('1'), _she('1'), _she('1'), _she('0.6'), _she('0.6')], seed: 0x5a, pick: (_) => 0);
    await w.c.round();
    expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
    expect(w.node.handed, hasLength(1), reason: 'control: one merge');
    w.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'mempool_full') : null;
    expect(await refusal(pay(w.c, w.to, _she('3.3'))), startsWith('qr_pay_partial:'), reason: 'control: one of its two transactions went');
    expect(w.node.asked, hasLength(3), reason: 'control');
    w.node.mine();
    mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the lock waits its drawn blocks');
    final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
    for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'control: the lock went, once');
    w.c.dispose();
    final again = testController(testSync(w.keys), w.node, saved: backup, pick: (_) => 0);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(again.sync.ledger.locks.live, hasLength(1), reason: 'never locked twice');
    expect(again.coinGoal, isNull);
  });

  test('WH P3-2a: a claim in the block that holds the goal\'s send does not hide from a restored copy that the send went', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x5c, pick: (_) => 0);
    await w.c.round();
    expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
    final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
    w.node.mine();
    mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
    for (var i = 0; i < 6 && w.c.coinGoal != null; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.node.handed, hasLength(1), reason: 'control: the goal\'s send is with the node');
    // The wallet mines: a claim of 4 SHE lands in the same block as the send.
    final claim = creditCoin(w.chain, w.keys, testShe * BigInt.from(4), tag: 0x63);
    w.node.handed.add(claim);
    await landAndAnchor(w.chain, w.node, w.c);
    expect(testHeld(w.payee), three, reason: 'control: the send went, once');
    w.c.dispose();
    final again = testController(testSync(w.keys), w.node, saved: backup, pick: (_) => 0);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(testHeld(w.payee), three, reason: 'never paid twice');
    expect(again.coinGoal, isNull);
  });

  // ---- D. what the lines say (CA P3-1, P3-2, P3-4, P3-7; VS W3; FUX P3-1, P3-2, P3-3) ----

  test('CA P3-2 / VS W3 / FUX P3-1: while a lock goal waits for a vote\'s change, its line says it waits and does not promise the next block', () async {
    final w = wallet([qrLockUnits[0] + testLevy, ...smalls], seed: 0x5e, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await lockPi(w.c), 'done', reason: 'control: the exact coin carries the first lock');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    final live = w.c.sync.ledger.locks.live.single;
    expect(await w.c.vote(lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: testProve), 1);
    // The drawn wait is over, but the vote holds the 2 SHE coin: with the node, then in a block.
    w.chain.empty(w.chain.height + 1);
    await w.c.round();
    for (var i = 0; i < 2; i++) {
      expect(w.c.coinGoal, isNotNull, reason: 'control: the goal waits for the change');
      expect(w.c.sync.ledger.height + 1, greaterThanOrEqualTo(w.c.coinGoal!.readyAt!), reason: 'control: not for its drawn blocks');
      final line = qrCoinGoalLine(w.c)!;
      expect(line, isNot(contains('in the next block')));
      // Loose: the exact wording is the fixer's.
      expect(line, contains('wait'));
      w.node.mine();
      await w.c.round();
    }
  });

  // One block that holds the lock goal's merged coin (1.2 SHE less a levy) and the change of a
  // send of 0.1 SHE made beside it (1.9 SHE less a levy).
  Future<({TestChain chain, QrWalletController c, String kept})> mixed(int seed) async {
    final w = wallet(smalls, seed: seed, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
    expect((await pay(w.c, w.to, _she('0.1'))).sent, hasLength(1), reason: 'control: the 2 SHE coin pays it');
    w.node.mine();
    await w.c.round();
    expect(w.c.coinKept, _she('1.2') - testLevy, reason: 'control');
    expect(w.c.sync.ledger.waitingByBlock.single.value, _she('3.1') - testLevy * BigInt.two, reason: 'control: one block holds both');
    return (chain: w.chain, c: w.c, kept: sheText(_she('1.2') - testLevy));
  }

  test('CA P3-1 / FUX P3-2: the Anchoring line of a block with kept and free coin says how much of it is kept, and counts the rest down to Spendable', () async {
    final m = await mixed(0x60);
    m.chain.empty(34);
    await m.c.round();
    expect(m.c.anchoring! > BigInt.zero, isTrue, reason: 'control: nine confirmations');
    final line = qrAnchoringLine(m.c)!;
    expect(line, contains('Spendable in'), reason: 'the change of the send is Spendable at that anchor');
    expect(line.toLowerCase(), contains('kept for the merging'));
    expect(line, contains('${m.kept} SHE'), reason: 'how much of it is kept');
  });

  testWidgets('CA P3-1 / FUX P3-2: the waiting table shows the kept and the free coin of one block apart', (tester) async {
    late final ({TestChain chain, QrWalletController c, String kept}) m;
    await tester.runAsync(() async => m = await mixed(0x62));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrWaitingTable(controller: m.c)))));
    final said = [
      for (final t in tester.widgetList<Text>(
          find.descendant(of: find.byType(QrWaitingTable), matching: find.byWidgetPredicate((w) => w is Text && w.data != null))))
        t.data!,
    ].join(' | ');
    expect(said, contains('Spendable in 14 blocks'), reason: 'the change of the send is not kept');
    expect(said.toLowerCase(), contains('kept for the merging'));
    expect(said, contains('${m.kept} SHE'), reason: 'how much of it is kept');
  });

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

  test('CA P3-4 / FUX P3-3a: a later step\'s merge that finds no network is not said to meet a node that takes no sends', () async {
    final w = cuttable(0x64, List.filled(10, _coin));
    var gate = Completer<void>()..complete();
    var proofs = 0;
    await w.c.round();
    expect(
        await lockPi(w.c, prove: (_) async {
          proofs += 1;
          await gate.future;
          return Uint8List(0);
        }),
        'qr_lock_merging');
    expect(w.node.handed, hasLength(4), reason: 'control: step 1');
    await landAndAnchor(w.node.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    w.node.chain.empty(w.node.chain.height + 2);
    gate = Completer<void>();
    final round = w.c.round();
    await until(() => proofs == 5);
    expect(proofs, 5, reason: 'control: the first merge of step 2 is being proved');
    w.cut();
    await w.c.resume();
    gate.complete();
    await round;
    expect(w.node.asked, hasLength(4), reason: 'control: no node was handed step 2');
    final line = qrCoinGoalLine(w.c)!;
    expect(line, isNot(contains('takes no sends')));
    expect(line, contains('no node could be reached'));
  });

  test('FUX P3-3a: a lock whose first merge finds no network is not said to meet a node that takes none', () async {
    final w = cuttable(0x66, List.filled(10, _coin));
    final gate = Completer<void>();
    var proofs = 0;
    await w.c.round();
    final locking = lockPi(w.c, prove: (_) async {
      proofs += 1;
      await gate.future;
      return Uint8List(0);
    });
    await until(() => proofs == 1);
    w.cut();
    await w.c.resume();
    gate.complete();
    final reason = await locking;
    expect(w.node.asked, isEmpty, reason: 'control: no node was handed anything');
    // What Vortex shows: the goal's line, or the form's own for the refusal of the tap.
    final line = qrCoinGoalLine(w.c) ?? qrVortexFaultLine(reason);
    expect(line, isNot(contains('does not take')));
    expect(line, isNot(contains('takes no sends')));
    expect(line, contains('o node could be reached'));
  });

  test('CA P3-4 / FUX P3-3b: the rest of a send the wallet makes by itself, its network gone after the first part, is not said to meet a node that takes no sends', () async {
    final w = cuttable(0x68, List.filled(3, _coin), saved: sendGoal(0x68, _she('0.8')));
    Future<void>? back;
    w.node.answerOf = (n) {
      if (n == 0) {
        // The app comes back to the front with no network while the first part is answered.
        w.cut();
        back = w.c.resume();
      }
      return null;
    };
    await w.c.round();
    await back;
    expect(w.node.handed, hasLength(1), reason: 'control: one of two parts went');
    expect(w.c.coinFault, startsWith('qr_goal_partial:'), reason: 'control');
    final line = qrCoinGoalLine(w.c)!;
    expect(line, isNot(contains('takes no sends')));
    expect(line, contains('no node could be reached'));
  });

  test('CA P3-4: the rest of a split send from the form, its network gone after the first part, is not said to meet a node that takes no sends', () async {
    final w = cuttable(0x6a, List.filled(3, _coin));
    await w.c.round();
    Future<void>? back;
    w.node.answerOf = (n) {
      if (n == 0) {
        w.cut();
        back = w.c.resume();
      }
      return null;
    };
    final reason = await refusal(pay(w.c, payeeOf(0x6a), _she('0.8')));
    await back;
    expect(w.node.handed, hasLength(1), reason: 'control: one of two parts went');
    expect(reason, startsWith('qr_pay_partial:'), reason: 'control');
    expect(qrSendFaultLine(reason), isNot(contains('takes no sends')));
    expect(qrSendFaultLine(reason), contains('no node could be reached'));
  });

  test('CA P3-7: a mined claim whose link drops under the hand-in may still land', () async {
    final keys = keysOf(0x6c);
    final chain = testChainWith(keys, [_coin]);
    final file = testShares(keys, 1, 0x65);
    final node = _DropNode(chain);
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await c.importMinedShares(file.text);
    chain.add(credits: [
      {'amount': testShe + testLevy, 'commitment': file.cms.single},
    ]);
    await c.round();
    final reason = await refusal(c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(node.asked, hasLength(1), reason: 'control: the claim was handed in');
    for (final r in {reason, 'qr_wallet_closed', 'qr_wallet_answer'}) {
      expect(qrClaimFaultLine(r), isNot(contains('Nothing was claimed')), reason: r);
      expect(qrClaimFaultLine(r), contains('may still land'), reason: r);
    }
    expect(qrClaimFaultLine('qr_send_no_node'), kQrClaimNodeTakesNone, reason: 'a node that takes none is still said so');
  });

  // ---- E. a proof of more than 40 blocks (CA P3-3, WH NIT-2, VS W-n1) ----

  test('CA P3-3: a vote proved for more than 40 blocks still holds its lock once the node has it', () async {
    final two = testShe * BigInt.two;
    final w = wallet([two, two, two], seed: 0x6e);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await lockPi(w.c), 'done');
    await landAndAnchor(w.chain, w.node, w.c);
    final live = w.c.sync.ledger.locks.live.single;
    expect(w.c.locksFree, hasLength(1), reason: 'control');
    final gate = Completer<void>();
    var proofs = 0;
    final voting = refusal(w.c.reserve(
        mode: 'vote',
        lock: live.position,
        choice: 'hold',
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          proofs += 1;
          await gate.future;
          return Uint8List(0);
        }));
    await until(() => proofs == 1);
    w.chain.empty(w.chain.height + 41);
    await w.c.round();
    gate.complete();
    expect(await voting, 'done');
    expect(w.c.handedTxs.map((t) => t.kind), ['vote'], reason: 'control: it waits for a block');
    expect(w.c.locksFree, isEmpty, reason: 'its lock is not offered again');
    expect(await refusal(w.c.reserve(mode: 'vote', lock: live.position, choice: 'up', fee: testLevy, book: testBook, prove: testProve)), 'qr_reserve_on_the_way');
  });

  test('CA P3-3: a mined claim proved for more than 40 blocks still holds its shares once the node has it', () async {
    final keys = keysOf(0x70);
    final chain = testChainWith(keys, [_coin]);
    final file = testShares(keys, 1, 0x66);
    final node = TestNode(chain);
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await c.importMinedShares(file.text);
    chain.add(credits: [
      {'amount': testShe + testLevy, 'commitment': file.cms.single},
    ]);
    await c.round();
    expect(c.claimableLeft, testShe + testLevy, reason: 'control');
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
    chain.empty(chain.height + 41);
    await c.round();
    gate.complete();
    expect(await claiming, 'done');
    expect(node.handed, hasLength(1), reason: 'control: the node has it');
    expect(c.claimableLeft, BigInt.zero, reason: 'the shares are not offered again');
    expect(c.claimNext, isEmpty, reason: 'nor claimed again by the automatic claim');
    expect(c.claimingNow, testShe, reason: 'and the claim is still said to wait for a block');
  });

  // ---- F. which node is dialled (PA-18) ----

  const own = QrNodeAddress('own', 30604, ownMachine: true);
  const a = QrNodeAddress('node-a.example', 30604), b = QrNodeAddress('node-b.example', 30604);

  // A wallet that holds the public node b at its tip, `own` and a down until now; then all three
  // are up, `own` serves the chain `ownChain` makes of the public one, and the link to b drops.
  Future<({TestChain chain, QrWalletController c, _Net net})> overOwn(int seed, TestChain Function(TestChain chain) ownChain) async {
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
    net.dials.clear();
    chain.empty(26);
    net.drop = true;
    await c.round();
    return (chain: chain, c: c, net: net);
  }

  test('PA-18: a dropped link does not go over to an own node that is behind the wallet', () async {
    final w = await overOwn(0x72, (chain) => TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks.take(20)));
    expect(w.c.node, b);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, w.chain.height, reason: 'an open, online wallet is at the tip');
    expect(w.net.dials, isNot(contains(a)), reason: 'only the node held is rung');
  });

  test('PA-18: an own node that stands on a block the chain has left does not make the wallet forget the node it held', () async {
    final w = await overOwn(0x74, (chain) {
      final last = chain.blocks.last;
      final header = Uint8List.fromList(last.header);
      final d = ByteData.sublistView(header);
      d.setUint64(100, d.getUint64(100, Endian.little) + 1, Endian.little);
      return TestChain(chain.ledgers, chain.genesis)
        ..blocks.addAll(chain.blocks.take(chain.height - 1))
        ..blocks.add((header: header, served: last.served));
    });
    expect(w.c.node, b);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, w.chain.height);
    expect(w.net.dials, isNot(contains(a)), reason: 'only the node held is rung');
  });

  // ---- G. rules no test held: these pass on the code the lanes read, and fail when the rule goes ----

  group('guards', () {
    test('CA P3-6 / WH P3-3 / VS W4: a send larger than the lock, made while the lock\'s coins merge, does not end the lock goal', () async {
      final w = wallet(smalls, seed: 0x76, pick: (_) => 0);
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
      w.node.mine();
      mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
      await landAndAnchor(w.chain, w.node, w.c);
      expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
      expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control: the 10 SHE coin pays it');
      w.node.mine();
      await w.c.round();
      expect(w.c.coinFault, isNull);
      for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.isEmpty; i++) {
        await landAndAnchor(w.chain, w.node, w.c);
      }
      expect(w.c.coinFault, isNull);
      expect(w.c.sync.ledger.locks.live, hasLength(1));
      expect(testHeld(w.payee), five);
    });

    test('CA P3-6 / WH P3-3 / VS W4: a lock larger than the send, made while a send goal waits, does not end the send goal', () async {
      final first = wallet([_she('2'), _she('1.2'), _she('2')], seed: 0x78);
      await first.c.round();
      final merged = first.c.sync.ledger.notes.singleWhere((n) => n.value == _she('1.2'));
      first.c.dispose();
      final c = testController(testSync(first.keys), first.node, saved: {
        ...sendGoal(0x78, testShe),
        'waiting': [qrHexOf(merged.cm)],
        'nextAt': 25,
        'heldUntil': 65,
        'readyAt': 30,
        'from': 25,
      });
      addTearDown(c.dispose);
      await c.round();
      expect(c.coinGoal, isNotNull, reason: 'control: the send waits its drawn blocks');
      expect(await lockPi(c), 'done');
      await landAndAnchor(first.chain, first.node, c);
      expect(c.sync.ledger.locks.live, hasLength(1), reason: 'control: the lock landed');
      expect(c.coinFault, isNull);
      first.node.mine();
      expect(testHeld(first.payee), testShe, reason: 'the send the wallet promised went');
    });

    test('CA P3-5: a send beside a lock goal whose answer was lost, and that landed, does not end the lock goal', () async {
      late final _LostAnswerNode node;
      final w = wallet(smalls, seed: 0x7a, pick: (_) => 0, nodeOf: (chain) => node = _LostAnswerNode(chain));
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
      node.mine();
      mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
      await landAndAnchor(w.chain, node, w.c);
      expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
      node.loseAt = 1;
      expect(await refusal(pay(w.c, w.to, five)), 'qr_wallet_closed', reason: 'control: no answer came back');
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

    test('CA P3-6: the merges of a step proved for more than 40 blocks are on their way again, their coins held, once the node has them', () async {
      final gate = Completer<void>();
      var proofs = 0;
      final w = wallet(List.filled(10, _coin), seed: 0x7c, pick: (_) => 0);
      addTearDown(w.c.dispose);
      await w.c.round();
      final locking = lockPi(w.c, prove: (_) async {
        proofs += 1;
        await gate.future;
        return Uint8List(0);
      });
      await until(() => proofs == 1);
      w.chain.empty(w.chain.height + 41);
      await w.c.round();
      gate.complete();
      expect(await locking, 'qr_lock_merging');
      expect(w.node.handed, hasLength(4), reason: 'control: step 1');
      expect(w.c.handedTxs, hasLength(4));
      expect(w.c.spendable, _coin * BigInt.two, reason: 'the coins of the four merges are out of Spendable');
    });

    test('CA P3-6 / VS W4: a lock goal short of coin, with coin always arriving, is given up after 65 blocks', () async {
      final w = wallet([testShe], seed: 0x7e, saved: lockGoal());
      addTearDown(w.c.dispose);
      // A claim of 0.01 SHE every two blocks: there is always one no anchor holds yet.
      // As long as a transaction of its own could hold its coins (qrMinableMost).
      for (var i = 0; i <= 32; i++) {
        mineCoin(w.chain, w.keys, _she('0.01'), tag: 0x70 + i);
        await w.c.round();
      }
      expect(w.c.coinGoal, isNotNull, reason: 'sixty-four blocks on it still waits');
      expect(w.c.coinFault, isNull);
      mineCoin(w.chain, w.keys, _she('0.01'), tag: 0x70 + 33);
      await w.c.round();
      expect(w.c.coinGoal, isNull);
      expect(w.c.coinFault, 'qr_coins_short');
    });

    test('CA P3-6 / WH P3-3: a save that fails at a later step leaves the goal where it stood, and the next round goes on', () async {
      var failing = true;
      final w = wallet(List.filled(10, _coin), seed: 0x80, pick: (_) => 0, onSave: (state) async {
        final goal = state['coinGoal'];
        if (!failing || goal is! Map || goal['step'] != 2) return;
        failing = false;
        throw const FileSystemException('no space left on the device');
      });
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
      await landAndAnchor(w.chain, w.node, w.c);
      final waiting = List.of(w.c.coinGoal!.waiting), spendable = w.c.spendable;
      expect(waiting, hasLength(4), reason: 'control: step 1');
      await landAndAnchor(w.chain, w.node, w.c);
      expect(failing, isFalse, reason: 'control: the save of step 2 failed');
      expect(w.node.handed, isEmpty, reason: 'nothing is handed in that the file does not know of');
      expect(w.c.coinGoal!.step, 1);
      expect(w.c.coinGoal!.waiting, waiting);
      expect(w.c.spendable, spendable);
      await w.c.round();
      expect(w.c.coinGoal!.step, 2);
      expect(w.node.handed, isNotEmpty, reason: 'step 2 goes');
      for (var i = 0; i < 16 && w.c.sync.ledger.locks.live.isEmpty; i++) {
        await landAndAnchor(w.chain, w.node, w.c);
      }
      expect(w.c.sync.ledger.locks.live, hasLength(1));
    });

    test('WH P3-3: a save that fails at the end of a send goal leaves its merged coin kept for it', () async {
      var failing = false;
      final w = wallet(List.filled(20, _coin), seed: 0x82, pick: (_) => 0, onSave: (state) async {
        if (!failing || state.containsKey('coinGoal')) return;
        failing = false;
        throw const FileSystemException('no space left on the device');
      });
      addTearDown(w.c.dispose);
      await w.c.round();
      expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
      await landAndAnchor(w.chain, w.node, w.c);
      final kept = w.c.coinKept, spendable = w.c.spendable;
      expect(kept, _coin * BigInt.two - testLevy, reason: 'control: the merged coin is kept');
      failing = true;
      await landAndAnchor(w.chain, w.node, w.c);
      expect(failing, isFalse, reason: 'control: the save of the goal as done failed');
      expect(w.node.handed, isEmpty);
      expect(w.c.coinGoal, isNotNull);
      expect(w.c.coinKept, kept);
      expect(w.c.spendable, spendable);
      await w.c.round();
      w.node.mine();
      expect(testHeld(w.payee), three, reason: 'the next round sends');
    });

    test('VS W4: a save that fails at the end of a lock goal strands no coin, and the next round locks', () async {
      final two = testShe * BigInt.two;
      var failing = true;
      final w = wallet([two, two], seed: 0x84, saved: lockGoal(), onSave: (state) async {
        if (!failing || state.containsKey('coinGoal')) return;
        failing = false;
        throw const FileSystemException('no space left on the device');
      });
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(failing, isFalse, reason: 'control: that save failed');
      expect(w.node.asked, isEmpty);
      expect(w.c.spendable, two * BigInt.two, reason: 'its coins are free');
      expect(w.c.coinGoal, isNotNull);
      await w.c.round();
      expect(w.node.handed, hasLength(1));
      w.node.mine();
      await w.c.round();
      expect(w.c.sync.ledger.locks.live, hasLength(1));
    });

    test('PA-19: coming back to the front is no quiet round: a resume starts no merge of the wallet\'s own', () async {
      final w = wallet(List.filled(12, _coin), seed: 0x86, backgroundIdleRounds: 2, pick: (_) => 0);
      addTearDown(w.c.dispose);
      for (var i = 0; i < 6; i++) {
        await w.c.resume();
      }
      expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(w.node.asked, isEmpty);
      await w.c.round();
      expect(w.node.asked, isEmpty, reason: 'the first quiet round');
      await w.c.round();
      expect(w.node.asked, hasLength(1), reason: 'control: the second merges');
    });

    test('PA-19: a round the clock did not ask for starts no merge, even when the quiet spell has run out', () async {
      final keys = keysOf(0x88);
      final chain = testChainWith(keys, List.filled(12, _coin));
      final file = testShares(keys, 1, 0x67);
      final node = TestNode(chain);
      final c = testController(testSync(keys), node, backgroundIdleRounds: 2, pick: (_) => 0);
      addTearDown(c.dispose);
      await c.importMinedShares(file.text);
      chain.add(credits: [
        {'amount': testShe + testLevy, 'commitment': file.cms.single},
      ]);
      await c.round();
      expect(await refusal(c.claim(fee: testLevy, book: testBook, prove: testProve)), 'done');
      for (var i = 0; i < 3; i++) {
        await c.round();
      }
      expect(node.asked, hasLength(1), reason: 'control: the claim on its way holds the merge back');
      node.mine();
      await c.round(timed: false);
      expect(c.handedTxs, isEmpty, reason: 'control: the claim landed');
      expect(node.asked, hasLength(1), reason: 'no merge at the moment the user comes back');
      await c.round();
      expect(node.asked, hasLength(2), reason: 'control: the clock\'s next round merges');
    });

    test('FUX P3-4: the Anchoring line of coin that is all kept for the merging says so, with its count', () async {
      final w = wallet(smalls, seed: 0x8a, pick: (_) => 0);
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await lockPi(w.c), 'qr_lock_merging', reason: 'control');
      w.node.mine();
      // Block 26 is held by the anchor after block 32, which a block may use from block 41.
      for (final (tip, count) in const [(34, '6 blocks'), (39, '1 block')]) {
        w.chain.empty(tip);
        await w.c.round();
        final line = qrAnchoringLine(w.c)!;
        expect(line, contains(sheText(_she('1.2') - testLevy)));
        expect(line, endsWith('Kept for the merging · ready in $count'));
        expect(line, isNot(contains('Spendable in')));
      }
    });
  });
}
