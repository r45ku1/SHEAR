// Round 3 of the review lanes on automatic coin control (21 Dec 2026). Each case is a finding of
// a lane, stated as the user would meet it, over the real QrWalletController and QrWalletSync
// with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and prover. Every
// case here builds with the code as the lanes read it, so each one that fails there fails on what
// the wallet does, not on a name it lacks (qr_coin_control_r3_api_test.dart holds those). The
// cases of the group `guards` pass there too: each holds a rule no test held, and fails when the
// rule is taken out.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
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

/// A stand-in node that takes a hand-in and never answers it.
class _SilentNode extends TestNode {
  _SilentNode(super.chain);
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) {
    asked.add(item);
    return Completer<QrSubmitAnswer>().future;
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
  // it) or wait (a slow disk). `saves` holds the states in the order they were written.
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

  // A wallet over nodes that are not all on its own machine, its link held. The hash meets any
  // work: the wallet samples the work of a public node, and the stand-in chain made none.
  QrWalletController netWallet(QrWalletKeys keys, TestNode node, List<QrNodeAddress> nodes, _Net net) => QrWalletController(
        sync: QrWalletSync(
            ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook),
            genesis: testRegtest.genesis,
            hash: (_) => Uint8List(32)..[31] = 1,
            nowMs: () => testNow),
        nodes: () => nodes,
        connect: (to) => net.connect(to, node),
        save: (_) async {},
        hold: true,
      );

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

  // One more coin of `value` for the wallet of `keys`, from a mined claim: two blocks.
  void mineCoin(TestChain chain, QrWalletKeys keys, BigInt value, {int tag = 0x62}) {
    final file = testShares(keys, 1, tag);
    chain.maker.importMinedShares(file.text);
    chain.add(credits: [
      {'amount': value + testLevy, 'commitment': file.cms.single},
    ]);
    chain.add(items: [qrBuildClaim(ledger: chain.maker, fee: testLevy, book: testBook).wireItem(Uint8List(0))]);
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
  Map<String, Object?> lockGoal({int steps = 1, int unlock = 1}) => {
        'kind': 'lock',
        'need': (qrLockUnits[0] + testLevy).toString(),
        'fee': testLevy.toString(),
        'steps': steps,
        'step': 1,
        'locks': 1,
        'unit': 0,
        'waiting': <String>[],
        'unlock': unlock,
      };

  final half = _she('0.5');

  // The same case for a goal that sends 0.5 SHE and for one that locks pi SHE: coins that pay it
  // twice, the goal in the wallet file with its merging done, and the user asking for the same.
  final kinds = <String, ({List<BigInt> coins, Map<String, Object?> Function(int seed) saved, Future<Object?> Function(QrWalletController c, QrPayCode to) ask})>{
    'send': (
      coins: List.filled(4, _coin),
      saved: (seed) => sendGoal(seed, half),
      ask: (c, to) => c.pay(to: to, amount: half, fee: testLevy, book: testBook, prove: testProve),
    ),
    'lock': (
      coins: List.filled(4, testShe * BigInt.two),
      saved: (_) => lockGoal(),
      ask: (c, _) => c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve),
    ),
  };

  // ---- A. the lines of a goal's end (FUX P2-1, P2-2, P3-1, P3-4, P3-7; CA P2-1; VS V5; WH P3-6) ----

  for (final MapEntry(key: kind, value: k) in kinds.entries) {
    test('once the user has made the $kind again after the wallet\'s own could not be proved, the line that asks for it goes (FUX P2-1, CA P2-1)', () async {
      final seed = kind == 'send' ? 0x02 : 0x04;
      final w = wallet(k.coins, seed: seed, saved: k.saved(seed), prove: testProveBut({0}));
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(w.node.asked, isEmpty, reason: 'control: the wallet\'s own $kind did not go');
      expect(qrCoinGoalLine(w.c), contains('again'), reason: 'control: the line asks for it again');
      expect(await refusal(k.ask(w.c, w.to)), 'done');
      expect(w.node.handed.length, 1, reason: 'control: the user made it again and the node took it');
      expect(qrCoinGoalLine(w.c), isNull, reason: 'nothing asks for a second one');
    });

    test('while the wallet\'s own $kind is proved it says so, and a second $kind is refused (FUX P2-2, VS V5)', () async {
      final seed = kind == 'send' ? 0x06 : 0x08;
      final gate = Completer<void>();
      final w = wallet(k.coins, seed: seed, saved: k.saved(seed), prove: (_) async {
        await gate.future;
        return Uint8List(0);
      });
      addTearDown(w.c.dispose);
      final round = w.c.round();
      await until(() => w.c.coinGoal == null && w.c.handedTxs.isNotEmpty);
      expect(w.c.handedTxs, isNotEmpty, reason: 'control: the wallet\'s own $kind is built and being proved');
      expect(w.node.asked, isEmpty);
      expect(
          qrCoinGoalLine(w.c),
          kind == 'send'
              ? 'The merging is done: the wallet is sending your send of ${sheText(half)} SHE by itself now. Keep the wallet open until this line says the node has it.'
              : 'The merging is done: the wallet is handing your lock in by itself now. Keep the wallet open until this line says the node has it.');
      expect(await refusal(k.ask(w.c, w.to)), 'qr_coins_busy');
      gate.complete();
      await round;
      expect(w.node.handed.length, 1, reason: 'one $kind, not two');
      expect(qrCoinGoalLine(w.c), contains('The node has it.'));
    });

    test('the line that the node has the wallet\'s own $kind goes once a block holds it (FUX P3-1)', () async {
      final seed = kind == 'send' ? 0x0a : 0x0c;
      final w = wallet(k.coins, seed: seed, saved: k.saved(seed));
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(qrCoinGoalLine(w.c), contains('The node has it.'), reason: 'control');
      await w.c.round();
      expect(qrCoinGoalLine(w.c), contains('The node has it.'), reason: 'control: it stands until the block comes');
      w.node.mine();
      await w.c.round();
      expect(qrCoinGoalLine(w.c), isNull);
    });
  }

  test('while the merges of a step are proved, the line does not say the step is on its way (FUX P3-4)', () async {
    final gate = Completer<void>();
    var proofs = 0;
    final w = wallet(List.filled(20, _coin), seed: 0x0e);
    addTearDown(w.c.dispose);
    await w.c.round();
    final paying = w.c.pay(
        to: w.to,
        amount: testShe * BigInt.from(3),
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          proofs += 1;
          await gate.future;
          return Uint8List(0);
        });
    await until(() => proofs == 1);
    expect(w.node.asked, isEmpty, reason: 'control: no node has the merge');
    expect(qrCoinGoalLine(w.c), isNot(contains('is on its way')));
    expect(qrCoinGoalLine(w.c),
        'Merging your coins for your send of ${sheText(testShe * BigInt.from(3))} SHE: the merges of step 1 of 1 are being proved on this device. Keep the wallet open.');
    gate.complete();
    expect((await paying).merging, isTrue);
    expect(qrCoinGoalLine(w.c), contains('step 1 of 1 is on its way'));
  });

  test('a send the wallet makes by itself when no node can be reached is not said to meet a node that takes no sends (FUX P3-7)', () async {
    final gate = Completer<void>();
    final keys = keysOf(0x10);
    final node = TestNode(testChainWith(keys, List.filled(3, _coin)));
    var offline = false;
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => offline ? throw const SocketException('no network') : node,
      save: (_) async {},
      hold: true,
      coinGoal: sendGoal(0x10, half),
      voteBook: testBook,
      voteProve: (_) async {
        await gate.future;
        return Uint8List(0);
      },
    );
    addTearDown(c.dispose);
    final round = c.round();
    await until(() => c.coinGoal == null && c.handedTxs.isNotEmpty);
    // The network goes while the proof is built, and the app comes back to the front.
    offline = true;
    await c.resume();
    gate.complete();
    await round;
    expect(node.asked, isEmpty, reason: 'control: no node was handed anything');
    final line = qrCoinGoalLine(c)!;
    expect(line, contains('no node could be reached'));
    expect(line, isNot(contains('takes no sends')));
    expect(line, contains('Nothing of it went'));
  });

  test('the merged coin a goal keeps through the drawn wait is in the goal\'s line, with its amount (WH P3-6)', () async {
    final w = wallet([_she('2'), _she('0.6'), _she('0.6')], seed: 0x12, pick: (max) => max - 1);
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    expect(w.c.spendable, _she('2'), reason: 'control: the merged coin is not in Spendable');
    expect(qrCoinGoalLine(w.c), contains('${sheText(_she('1.2') - testLevy)} SHE of merged coin is kept for it, and is not in Spendable.'));
  });

  // ---- B. a wallet file that does not take a save (WH P2-1, P3-3; CA P3-1) ----

  test('a save that fails at a goal\'s end proves nothing and strands no coin: the next round sends (WH P2-1, CA P3-1)', () async {
    var failing = true;
    final w = wallet(List.filled(3, _coin), seed: 0x14, saved: sendGoal(0x14, _she('0.8')), onSave: (state) async {
      // The first state without the goal: the goal written as done.
      if (!failing || state.containsKey('coinGoal')) return;
      failing = false;
      throw const FileSystemException('no space left on the device');
    });
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(failing, isFalse, reason: 'control: that save failed');
    expect(w.node.asked, isEmpty, reason: 'nothing is handed in that the file does not know of');
    expect(w.c.spendable, _coin * BigInt.from(3), reason: 'its coins are free');
    expect(w.c.coinGoal, isNotNull, reason: 'the send the wallet promised is not dropped');
    await w.c.round();
    expect(w.node.handed.length, 2, reason: 'both transactions of the send go');
    w.node.mine();
    expect(testHeld(w.payee), _she('0.8'));
  });

  test('a save that fails at a goal\'s first step refuses the send and holds no coin (WH P2-1, CA P3-1)', () async {
    var failing = true;
    final w = wallet(List.filled(20, _coin), seed: 0x16, onSave: (state) async {
      if (!failing || !state.containsKey('coinGoal')) return;
      failing = false;
      throw const FileSystemException('no space left on the device');
    });
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(await refusal(w.c.pay(to: w.to, amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProve)), 'qr_wallet_file');
    expect(failing, isFalse, reason: 'control: that save failed');
    expect(w.node.asked, isEmpty);
    expect(w.c.coinGoal, isNull);
    expect(w.c.handedTxs, isEmpty);
    expect(w.c.spendable, _coin * BigInt.from(20));
  });

  test('Stop merging pressed while the goal\'s first save is still being written is in the wallet file at the end (WH P3-3)', () async {
    final disk = Completer<void>();
    var slow = true;
    final w = wallet(List.filled(20, _coin), seed: 0x18, onSave: (state) async {
      if (!slow || !state.containsKey('coinGoal')) return;
      slow = false;
      await disk.future;
    });
    addTearDown(w.c.dispose);
    await w.c.round();
    final paying = refusal(w.c.pay(to: w.to, amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProve));
    await until(() => !slow);
    expect(slow, isFalse, reason: 'control: the first save of the goal is on its way to the disk');
    await w.c.cancelCoinGoal();
    disk.complete();
    await paying;
    expect(w.c.coinGoal, isNull);
    expect(w.node.asked, isEmpty);
    expect(w.saves.any((s) => s.containsKey('coinGoal')), isTrue, reason: 'control: the slow save did land');
    expect(w.saves.last.containsKey('coinGoal'), isFalse, reason: 'a wallet opened from the file merges and pays nothing');
  });

  // ---- C. what a goal does over time (WH P2-2, P3-2; VS V3, V4, V6, V7; CA P2-3, P3-2, P3-4, P3-6) ----

  test('a wallet file put back from a copy made before the goal\'s send went does not pay again, though the send left the merged coin alone (WH P2-2)', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x1a, pick: (_) => 0);
    await w.c.round();
    final three = testShe * BigInt.from(3);
    expect((await w.c.pay(to: w.to, amount: three, fee: testLevy, book: testBook, prove: testProve)).merging, isTrue);
    final backup = Map<String, Object?>.of(w.saves.last['coinGoal'] as Map<String, Object?>);
    final merged = (backup['waiting'] as List).cast<String>();
    expect(merged, hasLength(1), reason: 'control: one merge');
    w.node.mine();
    // A coin of 10 SHE comes meanwhile: the send is made from that one.
    mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
    for (var i = 0; i < 6 && w.c.coinGoal != null; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    await landAndAnchor(w.chain, w.node, w.c);
    expect(testHeld(w.payee), three, reason: 'control: the send went, once');
    expect(w.c.sync.ledger.notes.where((n) => n.spentAt == null && merged.contains(qrHexOf(n.cm))), hasLength(1),
        reason: 'control: the merged coin was not spent, so it does not tell that the send went');
    w.c.dispose();
    final again = testController(testSync(w.keys), w.node, saved: backup);
    addTearDown(again.dispose);
    await again.round();
    for (var i = 0; i < 6; i++) {
      await landAndAnchor(w.chain, w.node, again);
    }
    expect(testHeld(w.payee), three, reason: 'never paid twice');
    expect(again.coinGoal, isNull);
    expect(again.coinFault, 'qr_coins_moved');
  });

  test('a lock whose terms move while its hand-in waits for a read of the chain is not handed in (WH P3-2, VS V4)', () async {
    final proof = Completer<void>(), read = Completer<void>();
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x1c);
    addTearDown(w.c.dispose);
    w.chain.empty(qrReserveRegtest.epochBlocks - 2);
    await w.c.round();
    final locking = refusal(w.c.lock(
        locks: 1,
        unit: 0,
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          await proof.future;
          return Uint8List(0);
        }));
    // The next block is being read when the proof is done: the hand-in waits for that read.
    w.chain.empty(w.chain.height + 1);
    w.node.scanGate = read.future;
    final round = w.c.round();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    proof.complete();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(w.c.sync.ledger.height, qrReserveRegtest.epochBlocks - 2, reason: 'control: the block is not read yet');
    expect(w.node.asked, isEmpty, reason: 'control: the hand-in waits for the link');
    read.complete();
    await round;
    expect(await locking, 'qr_lock_terms_moved');
    expect(w.node.asked, isEmpty);
    expect(w.c.spendable, two * BigInt.two, reason: 'its coins are free again');
  });

  test('a vote cast while a lock goal waits takes a coin of its own, and the goal waits for its change and locks (VS V3, V7; WH P3-5; CA P3-5)', () async {
    final w = wallet([qrLockUnits[0] + testLevy, _she('2'), _she('0.6'), _she('0.6')], seed: 0x1e, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    Future<String> lock() => refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve));
    expect(await lock(), 'done', reason: 'control: the exact coin carries the first lock');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(await lock(), 'qr_lock_merging');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    final merged = w.c.sync.ledger.notes.singleWhere((n) => qrHexOf(n.cm) == w.c.coinGoal!.waiting.single);
    final live = w.c.sync.ledger.locks.live.single;
    expect(await w.c.vote(lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: testProve), 1);
    // The smallest coin that pays a vote's levy is the merged one: it is the goal's.
    expect(w.c.handedTxs.last.spent, isNot(contains(merged.position)));
    expect(w.c.handedTxs.last.spent, hasLength(1), reason: 'control: the vote carries a coin in');
    w.chain.empty(w.chain.height + 1);
    await w.c.round();
    expect(w.c.coinFault, isNull, reason: 'the coins cover the lock once the vote\'s change is back');
    expect(w.c.coinGoal, isNotNull);
    for (var i = 0; i < 6 && w.c.sync.ledger.locks.live.length < 2; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.c.coinFault, isNull);
    expect(w.c.sync.ledger.locks.live.length, 2, reason: 'the second lock went');
  });

  test('a lock goal whose terms have moved pays for no more merges (VS V6)', () async {
    final w = wallet(List.filled(10, _coin), seed: 0x20, saved: lockGoal(steps: 3, unlock: 0));
    addTearDown(w.c.dispose);
    await w.c.round();
    expect(w.c.sync.ledger.locks.nextLockUnlock, 1, reason: 'control: a lock now unlocks one epoch later than asked');
    expect(w.node.asked, isEmpty, reason: 'no levy for a lock that will not be made');
    expect(w.c.coinGoal, isNull);
    expect(w.c.coinFault, 'qr_lock_terms_moved');
  });

  test('a step whose proofs take more than 40 blocks still ends in the lock (CA P2-3)', () async {
    final gate = Completer<void>();
    var proofs = 0;
    final w = wallet(List.filled(10, _coin), seed: 0x22, pick: (_) => 0);
    addTearDown(w.c.dispose);
    await w.c.round();
    final locking = refusal(w.c.lock(
        locks: 1,
        unit: 0,
        fee: testLevy,
        book: testBook,
        prove: (_) async {
          proofs += 1;
          await gate.future;
          return Uint8List(0);
        }));
    await until(() => proofs > 0);
    w.chain.empty(w.chain.height + 41);
    await w.c.round();
    gate.complete();
    expect(await locking, 'qr_lock_merging');
    expect(w.node.handed.length, 4, reason: 'control: step 1');
    await w.c.round();
    w.node.mine();
    await w.c.round();
    expect(w.c.coinFault, isNull, reason: 'the merges are in a block: they did land');
    expect(w.c.coinGoal, isNotNull);
    for (var i = 0; i < 16 && w.c.sync.ledger.locks.live.isEmpty; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.c.sync.ledger.locks.live.length, 1);
  });

  test('Stop merging stops a merge that waits for the node\'s pace (CA P3-2)', () async {
    final keys = keysOf(0x24);
    final node = TestNode(testChainWith(keys, List.filled(20, _coin)))..answerOf = (n) => n == 0 ? const QrSubmitAnswer(false, 'wallet_submit_rate') : null;
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (_) async {},
      submitWait: const Duration(milliseconds: 100),
    );
    addTearDown(c.dispose);
    await c.round();
    final paying = refusal(c.pay(to: payeeOf(0x24), amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProve));
    await until(() => node.asked.length == 1);
    expect(node.asked.length, 1, reason: 'control: the node asked to wait');
    await c.cancelCoinGoal();
    await paying;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(node.handed, isEmpty, reason: 'the merge was not handed in after Stop');
    expect(c.handedTxs, hasLength(1), reason: 'the node was given it once: it may still land');
    expect(c.spendable, _coin * BigInt.from(18));
  });

  test('a payment asked for again before its merges land is still merging, not short of funds (CA P3-4)', () async {
    final w = wallet([_she('0.6'), _she('0.6'), _she('0.6')], seed: 0x26);
    addTearDown(w.c.dispose);
    await w.c.round();
    Future<String> send() => refusal(w.c.send(to: w.to, amount: _she('1.5'), fee: testLevy, book: testBook, prove: testProve));
    expect(await send(), 'qr_spend_merging', reason: 'control: it needs merging');
    expect(w.node.handed.length, 1, reason: 'control: the merge is with the node, in no block');
    expect(await send(), 'qr_spend_merging');
    expect(w.node.handed.length, 1);
  });

  test('a step of many merges lets the screen draw between its builds (CA P3-6)', () async {
    final w = wallet(List.filled(40, _coin), seed: 0x28);
    addTearDown(w.c.dispose);
    await w.c.round();
    var turns = 0;
    int? atFirstProof;
    final clock = Timer.periodic(Duration.zero, (_) => turns++);
    addTearDown(clock.cancel);
    expect(
        await refusal(w.c.lock(
            locks: 3,
            unit: 0,
            fee: testLevy,
            book: testBook,
            prove: (_) async {
              atFirstProof ??= turns;
              return Uint8List(0);
            })),
        'qr_lock_merging');
    expect(w.node.handed.length, greaterThan(8), reason: 'control: a step of many merges');
    expect(atFirstProof, greaterThan(0), reason: 'other work of the app ran while the merges were built');
  });

  // ---- D. which node is dialled (PA-12, PA-13) ----

  const own = QrNodeAddress('own', 30604, ownMachine: true);
  const a = QrNodeAddress('node-a.example', 30604), b = QrNodeAddress('node-b.example', 30604);

  test('after a dropped link the wallet goes over to the user\'s own node, not back to the public one it held (PA-12)', () async {
    final keys = keysOf(0x2a);
    final node = TestNode(testChainWith(keys, [_coin]));
    final net = _Net()..down.add(own);
    final c = netWallet(keys, node, const [own, b], net);
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, b, reason: 'control: the user\'s own node was not up yet');
    net.down.clear();
    net.dials.clear();
    net.drop = true;
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(net.dials.first, own);
    expect(c.node, own);
  });

  test('after a spell with no network only the node held is rung, not every node (PA-13)', () async {
    final keys = keysOf(0x2c);
    final node = TestNode(testChainWith(keys, [_coin]));
    final net = _Net()..down.add(a);
    final c = netWallet(keys, node, const [a, b], net);
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, b, reason: 'control: the wallet holds b');
    net.down.addAll([a, b]);
    net.dials.clear();
    await c.resume();
    expect(net.dials, contains(b), reason: 'control: the node held was dialled, in vain');
    net.down.clear();
    net.dials.clear();
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(net.dials, [b], reason: 'the network is back: the node held, alone');
  });

  // ---- E. what the forms say (FUX P3-5, P3-6, P3-8; VS V8, V9) ----

  Future<void> pumpSend(WidgetTester tester, QrWalletController c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: c, book: testBook, prove: testProve)))));
  Future<void> pumpVortex(WidgetTester tester, QrWalletController c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: c, book: testBook, prove: testProve)))));
  String? textOf(WidgetTester tester, String key) {
    final found = find.byKey(Key(key));
    return found.evaluate().isEmpty ? null : tester.widget<Text>(found).data;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pump();
    await tester.tap(find.byKey(Key(key)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
  }

  Future<void> send(WidgetTester tester, QrPayCode to, String amount) async {
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(to));
    await tester.enterText(find.byKey(const Key('flow-amount')), amount);
    await tester.pump();
    await tap(tester, 'flow-send');
  }

  Future<void> toGoalEnd(WidgetTester tester, TestChain chain, TestNode node, QrWalletController c) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 10 && c.coinGoal != null; i++) {
        await landAndAnchor(chain, node, c);
      }
    });
    await tester.pump();
    expect(c.coinGoal, isNull, reason: 'control: the goal is over');
    expect(c.coinFault, isNull, reason: 'control: and it went');
  }

  testWidgets('a send whose amount leaves too little for its levies is shown one levy, and no merging is promised (FUX P3-5)', (tester) async {
    final w = wallet(List.filled(3, _coin), seed: 0x2e);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await pumpSend(tester, w.c);
    // 1.05 SHE in three coins, and one levy over: two transactions need two levies.
    await tester.enterText(find.byKey(const Key('flow-amount')), '1.04999999');
    await tester.pump();
    expect(w.c.spendable, _she('1.04999999') + testLevy, reason: 'control: Spendable covers the amount and one levy');
    expect(textOf(tester, 'flow-send-levy'), 'Levy ${sheText(testLevy)} SHE');
    await send(tester, w.to, '1.04999999');
    expect(textOf(tester, 'flow-send-result'), kQrSendShortLevies, reason: 'control: the tap refuses it');
  });

  testWidgets('"still merging coins for an earlier send" goes from the Send form once that send went (FUX P3-6)', (tester) async {
    final w = wallet(List.filled(20, _coin), seed: 0x30, pick: (max) => max - 1);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await pumpSend(tester, w.c);
    await send(tester, w.to, '3');
    expect(textOf(tester, 'flow-send-result'), kQrSendMergingFirst, reason: 'control: merging first');
    await tester.runAsync(() => landAndAnchor(w.chain, w.node, w.c));
    await tester.pump();
    await send(tester, w.to, '0.1');
    expect(textOf(tester, 'flow-send-result'), kQrCoinsBusy, reason: 'control: a second send waits');
    await toGoalEnd(tester, w.chain, w.node, w.c);
    expect(textOf(tester, 'flow-send-result'), isNull, reason: 'the wallet is merging nothing now');
  });

  testWidgets('"still merging coins for an earlier lock" goes from Vortex once that lock went (FUX P3-6)', (tester) async {
    final w = wallet([_she('2'), _she('0.6'), _she('0.6')], seed: 0x32, pick: (max) => max - 1);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-lock');
    expect(textOf(tester, 'reserve-lock-status'), kQrLockMerging, reason: 'control: merging first');
    await tester.runAsync(() => landAndAnchor(w.chain, w.node, w.c));
    await tester.pump();
    await tap(tester, 'reserve-lock');
    expect(textOf(tester, 'reserve-lock-status'), kQrCoinsBusy, reason: 'control: a second lock waits');
    await toGoalEnd(tester, w.chain, w.node, w.c);
    expect(textOf(tester, 'reserve-lock-status'), isNull);
  });

  testWidgets('a lock whose link drops under the hand-in is not said to be nothing sent (VS V9)', (tester) async {
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x34, nodeOf: _DropNode.new);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => w.c.round());
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-lock');
    expect(w.node.asked.length, 1, reason: 'control: it was handed in');
    final line = textOf(tester, 'reserve-lock-status')!;
    expect(line, isNot(contains('Nothing was sent')));
    expect(line, 'The link to the node dropped before it answered. It may still land: check History before you try again.');
  });

  // ---- F. rules no test pinned: these pass on the code the lanes read, and fail when the rule goes ----

  group('guards', () {
    testWidgets('"the wallet sends this by itself" goes from the Send form once it has (FUX P3-8a)', (tester) async {
      final w = wallet(List.filled(20, _coin), seed: 0x36, pick: (_) => 0);
      addTearDown(w.c.dispose);
      await tester.runAsync(() => w.c.round());
      await pumpSend(tester, w.c);
      await send(tester, w.to, '3');
      expect(textOf(tester, 'flow-send-result'), kQrSendMergingFirst, reason: 'control: the form holds the line');
      await toGoalEnd(tester, w.chain, w.node, w.c);
      expect(textOf(tester, 'flow-send-result'), isNull);
    });

    test('a lock asked for while a send goal waits leaves the goal\'s merged coin alone, and the send goes (VS V7, WH P3-5)', () async {
      final coins = [_she('2'), _she('1.2'), _she('2')];
      final first = wallet(coins, seed: 0x38);
      await first.c.round();
      final merged = first.c.sync.ledger.notes.singleWhere((n) => n.value == _she('1.2'));
      first.c.dispose();
      final c = testController(testSync(first.keys), first.node, saved: {
        ...sendGoal(0x38, testShe),
        'waiting': [qrHexOf(merged.cm)],
        'nextAt': 25,
        'heldUntil': 65,
        'readyAt': 30,
      });
      addTearDown(c.dispose);
      await c.round();
      expect(c.coinGoal, isNotNull, reason: 'control: the send waits its drawn blocks');
      // 2 and 1.2 SHE carry a lock of pi SHE with the least change, but the 1.2 is the goal's.
      await c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
      expect(c.handedTxs.last.spent, hasLength(2), reason: 'control');
      expect(c.handedTxs.last.spent, isNot(contains(merged.position)));
      await landAndAnchor(first.chain, first.node, c);
      expect(c.coinFault, isNull);
      expect(c.coinDone, 'send:$testShe', reason: 'the send the wallet promised went');
      first.node.mine();
      expect(testHeld(first.payee), testShe);
    });

    testWidgets('Vote: a lock whose vote this way has just landed is said to have no vote to cast, not to vote later (VS V2)', (tester) async {
      final two = testShe * BigInt.two;
      final w = wallet([two, two, two], seed: 0x3a);
      addTearDown(w.c.dispose);
      await tester.runAsync(() async {
        await w.c.round();
        await w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
        await landAndAnchor(w.chain, w.node, w.c);
        final live = w.c.sync.ledger.locks.live.single;
        expect(await w.c.vote(lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: testProve), 1);
        w.node.mine();
        await w.c.round();
      });
      // The panel opens on Hold: the lock's new leaf is held by no anchor yet and has voted so.
      await pumpVortex(tester, w.c);
      expect(textOf(tester, 'reserve-vote-status'), kQrVoteNone);
    });

    testWidgets('Vote: a fresh lock an anchor holds only after the ballot closes is said to vote on the next one, well before the epoch ends (VS V8)', (tester) async {
      final two = testShe * BigInt.two;
      final w = wallet([two, two], seed: 0x3c);
      addTearDown(w.c.dispose);
      await tester.runAsync(() async {
        w.chain.empty(409);
        await w.c.round();
        await w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
        w.node.mine();
        await w.c.round();
      });
      expect(w.c.sync.ledger.height, 410, reason: 'control: the lock is in block 410, the tip');
      await pumpVortex(tester, w.c);
      expect(textOf(tester, 'reserve-vote-status'), 'Your lock can vote in 14 blocks, on the next ballot.');
    });

    test('after a hand-in with no answer the node held is dialled first, alone (PA-17)', () async {
      final keys = keysOf(0x3e);
      final node = _SilentNode(testChainWith(keys, [_coin]));
      final net = _Net()..down.add(a);
      final c = netWallet(keys, node, const [a, b], net);
      addTearDown(c.dispose);
      await c.round();
      expect(c.node, b, reason: 'control: the wallet holds b');
      net.down.clear();
      net.dials.clear();
      expect(
          await refusal(c.pay(to: payeeOf(0x3e), amount: _she('0.1'), fee: testLevy, book: testBook, prove: testProve, answerTimeout: const Duration(milliseconds: 50))),
          'timeout');
      await c.round();
      expect(c.phase, QrWalletPhase.atTip);
      expect(net.dials, [b]);
    });

    test('a send whose goal ends in its first step is answered with how it ended, not with "merging" (CA P3-5)', () async {
      final gate = Completer<void>();
      var proofs = 0;
      final w = wallet(List.filled(12, _coin), seed: 0x40, backgroundIdleRounds: 0, pick: (_) => 0, prove: (_) async {
        proofs += 1;
        await gate.future;
        return Uint8List(0);
      });
      addTearDown(w.c.dispose);
      final round = w.c.round();
      await until(() => proofs == 1);
      expect(proofs, 1, reason: 'control: a merge of the wallet\'s own is being proved');
      final paying = refusal(w.c.pay(to: w.to, amount: testShe * BigInt.from(3), fee: testLevy, book: testBook, prove: testProveBut({0})));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      // Meanwhile an anchor holds a coin of 10 SHE: the send needs no merging any more.
      mineCoin(w.chain, w.keys, testShe * BigInt.from(10));
      w.chain.empty(w.chain.height + qrAnchorMinDepth + qrAnchorStep);
      await w.c.round();
      gate.complete();
      expect(await paying, 'qr_goal_failed:send:qr_prover_exit');
      await round;
      expect(w.node.asked.length, 1, reason: 'control: the wallet\'s own merge');
      expect(w.c.coinGoal, isNull);
    });

    test('a step that goes in part waits only for the merges handed in (CA P3-5)', () async {
      final w = wallet(List.filled(10, _coin), seed: 0x42, pick: (max) => max - 1);
      addTearDown(w.c.dispose);
      await w.c.round();
      expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProveBut({1}))), 'qr_lock_merging');
      expect(w.node.handed.length, 1);
      expect(w.c.coinGoal!.waiting, hasLength(1));
      await landAndAnchor(w.chain, w.node, w.c);
      expect(w.c.coinGoal!.readyAt, isNotNull, reason: 'the merge that went is ready: the next step is drawn, not held 40 blocks');
    });
  });
}
