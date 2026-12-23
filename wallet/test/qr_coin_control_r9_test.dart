// Round 9 of the review lanes on automatic coin control and the stutter fixes (22 Dec 2026). Each
// case is a finding of a lane, stated as the user would meet it, over the real QrWalletController
// and QrWalletSync with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and
// prover. Every case here builds with the code as the lanes read it, so each one that fails there
// fails on what the wallet does, not on a name it lacks. The cases of the group `guards` hold a rule
// no test held, and name the change they fail on. What needs a name this round adds is in
// qr_coin_control_r9_api_test.dart.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart' show qrVoteSecondFirst;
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

typedef _Prove = Future<Uint8List> Function(Map<String, Object?> inputs);

/// A stand-in node. The answers to its hand-ins numbered in [lose] (from 0) never get back; it has
/// those transactions all the same, but for the ones numbered in [drops]. [onScan] runs, and is
/// waited for, before each answer with the blocks from a height on; what it throws ends that read.
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.lose = const {}, this.drops = const {}});
  final Set<int> lose;
  final Set<int> drops;
  Future<void> Function(int from)? onScan;

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (onScan case final wait?) await wait(from);
    return super.scan(from);
  }

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final n = asked.length;
    if (!lose.contains(n)) return super.submit(item);
    asked.add(item);
    if (!drops.contains(n)) handed.add(item);
    throw QrError('qr_wallet_timeout');
  }
}

typedef _Wallet = ({
  QrWalletKeys keys,
  TestChain chain,
  _RigNode node,
  QrWalletController c,
  QrPayCode to,
  List<Map<String, Object?>> saves,
});

/// A wallet that hashes the work of headers, and finds each good.
QrWalletSync _hashing(QrWalletKeys keys) =>
    QrWalletSync(ledger: testLedger(keys), genesis: testRegtest.genesis, hash: (_) => Uint8List(32)..[31] = 1, nowMs: () => testNow);

/// The blocks of `chain` as they stand, served by a node of their own.
TestChain _copyOf(TestChain chain) => TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks);

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrPayCode payeeOf(int seed) => qrMainPayCode(keysOf(seed + 1), addressIndex: 0);

  // The controller over `sync` and one node of the user's own; `saves` gets the states written.
  QrWalletController over(QrWalletSync sync, Future<TestNode> Function() connect,
      {Object? saved, int Function(int max)? pick, List<Map<String, Object?>>? saves}) {
    final c = QrWalletController(
      sync: sync,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) => connect(),
      save: (s) async => saves?.add(s),
      pick: pick ?? (_) => 0,
      coinGoal: saved,
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    return c;
  }

  _Wallet wallet(List<BigInt> coins,
      {required int seed, Set<int> lose = const {}, Set<int> drops = const {}, Object? saved, int Function(int max)? pick}) {
    final keys = keysOf(seed);
    final chain = testChainWith(keys, coins);
    final node = _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final c = over(testSync(keys), () async => node, saved: saved, pick: pick, saves: saves);
    return (keys: keys, chain: chain, node: node, c: c, to: payeeOf(seed), saves: saves);
  }

  // What the wallet file holds, read back.
  Map<String, dynamic> file(_Wallet w) => jsonDecode(jsonEncode(w.saves.last)) as Map<String, dynamic>;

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

  // Another branch of the chain from its block now on ([rebranch]): what is kept for it here.
  List<QrLedgerSnapshot> mark(TestChain chain) => [for (final l in chain.ledgers) l.snapshot(light: true)];

  // The chain from block `fork` on is `blocks` blocks of another branch, its first with a credit of
  // somebody else's in it.
  void rebranch(TestChain chain, List<QrLedgerSnapshot> at, int fork, int blocks) {
    for (final (i, l) in chain.ledgers.indexed) {
      l.restore(at[i]);
    }
    chain.blocks.removeRange(fork, chain.blocks.length);
    chain.add(credits: [
      {
        'amount': BigInt.from(7),
        'commitment': Uint8List(48)
          ..[0] = 0xee
          ..[1] = 1,
      },
    ]);
    chain.empty(fork + blocks);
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

  Future<String> lockOf(QrWalletController c, {int unit = 0}) =>
      refusal(c.lock(locks: 1, unit: unit, fee: testLevy, book: testBook, prove: testProve));
  Future<QrPayResult> pay(QrWalletController c, QrPayCode to, BigInt amount) =>
      c.pay(to: to, amount: amount, fee: testLevy, book: testBook, prove: testProve);
  Future<int> vote(QrWalletController c, {String choice = 'hold', _Prove prove = testProve}) =>
      c.vote(lock: c.sync.ledger.locks.live.single.position, choice: choice, fee: testLevy, book: testBook, prove: prove);

  // A prover that builds the first proof and none after.
  _Prove oneProof() {
    var calls = 0;
    return (_) async {
      calls += 1;
      if (calls > 1) throw QrError('qr_prover_failed');
      return Uint8List(0);
    };
  }

  // A wallet whose lock of `unit` an anchor holds, its next hand-in the first vote.
  Future<void> locked(_Wallet w, {int unit = 0}) async {
    await w.c.round();
    expect(await lockOf(w.c, unit: unit), 'done', reason: 'control');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.node.asked, hasLength(1), reason: 'control');
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'control');
  }

  final half = _she('0.5'), three = testShe * BigInt.from(3);
  final lockCoins = [_she('2'), _she('0.6'), _she('0.6')], voteCoins = [_she('6'), _she('2'), _she('2')];

  // What the chain shows cast under the lock's two tags (2 is hold, 1 up).
  List<int> castOf(QrWalletController c) => c.sync.ledger.locks.live.single.cast;

  // Tap a control and wait until `done`, and for what it does to be over.
  Future<void> tap(WidgetTester tester, String key, bool Function() done) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pump();
    await tester.tap(find.byKey(Key(key)));
    // What a tap starts runs on the test's own clock, which stands still inside runAsync: a wait of the
    // wallet (between the merges it builds for a step of more than two, for the link) ends only when the
    // clock is moved on here.
    Future<void> turn() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 20));
    }

    for (var i = 0; i < 1000 && !done(); i++) {
      await turn();
    }
    expect(done(), isTrue, reason: 'control: what the tap was to do was done');
    for (var i = 0; i < 20; i++) {
      await turn();
    }
  }

  String? said(WidgetTester tester, String key) {
    final found = find.byKey(Key(key));
    return found.evaluate().isEmpty ? null : tester.widget<Text>(found).data;
  }

  Future<void> pumpVortex(WidgetTester tester, QrWalletController c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: c, book: testBook, prove: testProve)))));
  Future<void> pumpSend(WidgetTester tester, QrWalletController c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: c, book: testBook, prove: testProve)))));

  // ---- A. the known tip (CA-R9-F1, CA-R9-F2, WH-R9-1) ----

  // Three nodes that are not the user's own, so the wallet hashes the work of their headers. All are at
  // block 28 and read; then `a` is at 40 and drops its link at block 33, and `b` and `c` are at 36.
  Future<({TestChain chain, TestChain behind, _RigNode a, _RigNode b, QrWalletController c})> threeNodes(int seed) async {
    final keys = keysOf(seed);
    final chain = testChainWith(keys, [_coin])..empty(28);
    final behind = _copyOf(chain);
    final a = _RigNode(chain), b = _RigNode(behind), honest = _RigNode(behind);
    final at = {
      const QrNodeAddress('node-a.example', 30604): a,
      const QrNodeAddress('node-b.example', 30604): b,
      const QrNodeAddress('node-c.example', 30604): honest,
    };
    final c = QrWalletController(sync: _hashing(keys), nodes: () => at.keys.toList(), connect: (to) async => at[to]!, save: (_) async {});
    addTearDown(c.dispose);
    await c.round();
    expect(c.node?.host, 'node-a.example', reason: 'control');
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    chain.empty(40);
    behind.blocks.addAll(chain.blocks.sublist(28, 36));
    a.onScan = (from) async {
      if (from == 33) throw const SocketException('reset');
    };
    return (chain: chain, behind: behind, a: a, b: b, c: c);
  }

  for (final (i, why) in const ['scan_header', 'scan_unserved:pruned', 'sync_not_heavier'].indexed) {
    test('CA-R9-F1 / WH-R9-1: leaving one node ($why) does not forget the tip whose work another node served', () async {
      final w = await threeNodes(0x10 + 2 * i);
      w.b.onScan = (from) async {
        if (from == 33) throw QrError(why);
      };
      await w.c.round();
      expect(w.c.lastFault, why, reason: 'control: the second node was left');
      expect(w.c.node?.host, 'node-c.example', reason: 'control');
      expect(w.c.sync.ledger.height, 36, reason: 'control: the third was followed to its tip');
      expect(w.c.phase, QrWalletPhase.syncing, reason: 'the work up to block 40 was hashed and good');
      expect(w.c.spendable, isNull);
      w.behind.blocks.addAll(w.chain.blocks.sublist(36, 40));
      await w.c.round();
      expect(w.c.sync.ledger.height, 40, reason: 'control');
      expect(w.c.phase, QrWalletPhase.atTip);
      expect(w.c.spendable, _coin);
    });
  }

  test('CA-R9-F4: over on a heavier branch, a longer chain known from before does not hold the wallet below its tip', () async {
    final keys = keysOf(0x18);
    final chain = testChainWith(keys, [_coin])..empty(27);
    final at = mark(chain);
    chain.empty(28);
    final long = _copyOf(chain);
    final a = _RigNode(long), b = _RigNode(chain);
    const first = QrNodeAddress('node-a.example', 30604), other = QrNodeAddress('node-b.example', 30604);
    final c = QrWalletController(sync: _hashing(keys), nodes: () => const [first, other], connect: (to) async => to == first ? a : b, save: (_) async {});
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, first, reason: 'control');
    chain.empty(44);
    long.blocks.addAll(chain.blocks.sublist(28));
    rebranch(chain, at, 27, 13);
    var left = 0;
    a.onScan = (from) async {
      if (from != 33) return;
      left = c.sync.ledger.height;
      throw const SocketException('reset');
    };
    await c.round();
    expect(left, 32, reason: 'control: the first node\'s chain was read in part');
    expect(c.sync.ledger.height, 40, reason: 'control: the other node\'s branch, to its end');
    expect(c.phase, QrWalletPhase.atTip);
    expect(c.spendable, _coin);
  });

  // ---- B. the goal line gives no figure off the tip (CA-R9-F3, WH-R9-2, FUX-R9-2) ----

  void noFigure(String? line) {
    expect(line, contains('Merging your coins for your send'));
    expect(line, contains('once the wallet is at the tip'));
    for (final words in const ['of merged coin is kept', 'in about', 'in the next block', ' block ', ' SHE']) {
      expect(line, isNot(contains(words)));
    }
  }

  // A goal whose merged coin block 26 holds, the wallet at block 28.
  Future<_Wallet> merging(int seed) async {
    final w = wallet(List.filled(20, _coin), seed: seed);
    await w.c.round();
    expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
    w.node.mine();
    w.chain.empty(28);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), allOf(contains('of merged coin is kept'), contains('in about')), reason: 'control: at the tip it gives both');
    return w;
  }

  test('CA-R9-F3 / WH-R9-2 / FUX-R9-2: while the wallet reads a long way to the tip, the goal line gives no amount and no block', () async {
    final w = await merging(0x20);
    w.chain.empty(80);
    final seen = <({int height, QrWalletPhase phase, String? line})>[];
    w.node.onScan = (_) async => seen.add((height: w.c.sync.ledger.height, phase: w.c.phase, line: qrCoinGoalLine(w.c)));
    await w.c.round();
    expect(seen.first.height, 28, reason: 'control');
    expect([for (final s in seen) s.phase], everyElement(QrWalletPhase.syncing), reason: 'control');
    for (final s in seen) {
      noFigure(s.line);
    }
  });

  test('CA-R9-F3 / WH-R9-2 / FUX-R9-2: nor in a wallet just opened, before its first read and with no node', () async {
    final w = await merging(0x22);
    final saved = file(w);
    final c = over(
      QrWalletSync.resume(saved, keys: w.keys, genesis: testRegtest.genesis, hash: (_) => null, nowMs: () => testNow, book: testBook),
      () async => throw const SocketException('no network'),
      saved: saved['coinGoal'],
    );
    expect(c.coinKept, greaterThan(BigInt.zero), reason: 'control: the saved ledger holds the coin');
    expect(c.phase, QrWalletPhase.starting, reason: 'control');
    noFigure(qrCoinGoalLine(c));
    await c.round();
    expect(c.phase, QrWalletPhase.noNode, reason: 'control');
    noFigure(qrCoinGoalLine(c));
  });

  // ---- C. the goal line promises only what comes (WH-R9-3, FUX-R9-1, FUX-R9-3) ----

  test('WH-R9-3: after the last try the line does not say that the wallet makes the step again', () async {
    final w = wallet(lockCoins, seed: 0x30);
    await w.c.round();
    expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
    var reached = 0;
    for (var i = 0; i < 200 && w.c.coinGoal != null; i++) {
      w.node.handed.clear();
      w.chain.add();
      await w.c.round();
      if (w.c.coinGoal?.readyAt == null) continue;
      if (w.node.asked.length < 3) {
        expect(qrCoinGoalLine(w.c), contains('makes it again'), reason: 'control: tries are left');
        continue;
      }
      reached += 1;
      expect(qrCoinGoalLine(w.c), isNot(contains('makes it again')));
      expect(qrCoinGoalLine(w.c), isNot(contains('hands the lock in by itself')));
      expect(qrCoinGoalLine(w.c), contains('tries no further step'));
    }
    expect(reached, greaterThan(0), reason: 'control');
    expect(w.c.coinFault, 'qr_coins_stuck', reason: 'control: that is what came');
  });

  test('FUX-R9-1: once the user has spent what the lock needed, no block is promised for it, before the merged coin is ready or after', () async {
    final w = wallet(lockCoins, seed: 0x32);
    await w.c.round();
    expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('hands the lock in by itself from block'), reason: 'control: the coins cover it');
    expect((await pay(w.c, w.to, half)).sent, hasLength(1), reason: 'control');
    w.node.mine();
    await w.c.round();
    expect(w.c.coinGoal?.readyAt, isNull, reason: 'control: no anchor holds the merged coin yet');
    expect(qrCoinGoalLine(w.c), isNot(contains('hands the lock in by itself')));
    expect(qrCoinGoalLine(w.c), contains('do not cover'));
    w.chain.empty(w.chain.height + qrAnchorMinDepth + qrAnchorStep);
    await w.c.round();
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    expect(w.c.coinShortNow, isTrue, reason: 'control');
    expect(w.c.coinStepLapsed, isFalse, reason: 'control: the step landed');
    expect(qrCoinGoalLine(w.c), isNot(contains('hands the lock in by itself')));
    expect(qrCoinGoalLine(w.c), contains('do not cover'));
  });

  test('FUX-R9-3: of a step lost in part, the line says that a part holds and the rest is made again', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x34);
    await w.c.round();
    expect((await pay(w.c, w.to, _she('3.4'))).merging, isTrue, reason: 'control');
    expect(w.node.handed, hasLength(2), reason: 'control: a step of two merges');
    w.node.handed.removeLast();
    w.node.mine();
    w.chain.empty(w.c.coinGoal!.heldUntil! + 1);
    await w.c.round();
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the wait for the step is over');
    expect(w.c.coinKept, greaterThan(BigInt.zero), reason: 'control: one of them landed');
    expect(qrCoinGoalLine(w.c), isNot(contains('no block holds step')));
    expect(qrCoinGoalLine(w.c), contains('no block holds the rest'));
    expect(qrCoinGoalLine(w.c), contains('of merged coin is kept'));
    for (var i = 0; i < 3 && w.node.asked.length < 3; i++) {
      w.chain.add();
      await w.c.round();
    }
    expect(w.node.asked, hasLength(3), reason: 'the rest is made again, and no more');
  });

  // ---- D. votes (VS-R9-1, VS-R9-2) ----

  test('VS-R9-1: a choice pressed again is the last one: when the choice before it lands, it is said not to be cast', () async {
    final w = wallet(voteCoins, seed: 0x40, lose: {1, 2, 3}, drops: {1, 3});
    await locked(w);
    for (final choice in const ['hold', 'up', 'hold']) {
      expect(await vote(w.c, choice: choice, prove: oneProof()), 0, reason: 'control: no answer came back');
      await w.c.round();
      expect(w.c.votesQueued, 0, reason: 'control: $choice is given up');
    }
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c)[0], 1, reason: 'control: up landed');
    expect(w.c.voteFault, 'qr_vote_dropped');
  });

  test('VS-R9-2: a choice the user has replaced is not said to be given up while the new one is on its way', () async {
    var first = 0;
    final w = wallet(voteCoins, seed: 0x42, lose: {1}, drops: {1}, pick: (max) => max == 2 ? first : 0);
    await locked(w, unit: 1);
    await vote(w.c, prove: oneProof());
    await w.c.round();
    expect(w.c.votesQueued, 0, reason: 'control: hold is given up');
    first = 1;
    expect(await vote(w.c, choice: 'up'), 1, reason: 'control: under the tag hold showed, whatever the draw');
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c), unorderedEquals([1, 0]), reason: 'control');
    expect(w.c.votesQueued, 1, reason: 'control: up\'s other vote follows');
    expect(w.c.voteFault, isNull);
    for (var i = 0; i < 40 && w.c.votesQueued > 0; i++) {
      w.chain.add();
      await w.c.round();
      expect(w.c.voteFault, isNull, reason: 'block ${w.chain.height}');
    }
    expect(w.c.votesQueued, 0, reason: 'control: it is with the node');
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c), [1, 1], reason: 'control');
    expect(w.c.voteFault, isNull);
  });

  // ---- F. rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when a queued vote waits while an epoch waits for its first lock (_ballotClosed with
    // `locks.voteEpoch ?? locks.nextEpoch`): the drawn wait runs out in the pause, and the vote goes in
    // the first round of the new epoch.
    test('PA-R9-1 / VS-R9-3 / CA-R9-F4: a second vote that has not gone when the epoch ends is not cast, as the page says, and does not go in the next epoch', () async {
      final w = wallet(voteCoins, seed: 0x50, pick: (max) => max - 1);
      await locked(w, unit: 1);
      w.chain.empty(440);
      await w.c.round();
      expect(await vote(w.c), 1, reason: 'control');
      w.node.mine();
      w.chain.empty(466);
      await w.c.round();
      expect(w.c.votesQueued, 1, reason: 'control: its wait is drawn, to block 482');
      expect(w.node.asked, hasLength(2), reason: 'control');
      expect(qrVoteClosingLine(w.c.sync.ledger.locks.voteBlocksLeft, true), contains('A second vote that has not gone by then is not cast.'));
      w.chain.empty(490);
      await w.c.round();
      expect(w.c.sync.ledger.locks.voteEpoch, isNull, reason: 'control: the epoch waits for its first lock');
      expect(w.c.votesQueued, 0);
      expect(w.c.voteFault, 'qr_vote_ballot_closed');
      expect(await lockOf(w.c), 'done', reason: 'control');
      w.node.mine();
      await w.c.round();
      expect(w.c.sync.ledger.locks.voteEpoch, 1, reason: 'control: the next epoch runs');
      for (var i = 0; i < 20; i++) {
        w.chain.add();
        await w.c.round();
      }
      expect(w.node.asked, hasLength(3), reason: 'the lock, the first vote and the second lock: no vote more');
    });

    // Fails when _judgeLostVotes does not look at the lock's leaf (drop `v.sent && k.position != v.leaf`):
    // the vote with no answer would be said for ever to be one that may still land.
    test('CA-R9-F4 / VS-R9-4: a vote with no answer whose lock has acted since with its other tag can land no more', () async {
      final w = wallet(voteCoins, seed: 0x52, lose: {1}, drops: {1});
      await locked(w, unit: 1);
      await vote(w.c, prove: oneProof());
      await w.c.round();
      expect(w.c.voteFaults, contains('qr_vote_unanswered'), reason: 'control: hold is given up');
      final ledger = w.c.sync.ledger, k = ledger.locks.live.single;
      // The tag hold did not show.
      final second = !qrVoteSecondFirst(sk: ledger.keys.sk, nk: ledger.keys.nk, id: k.id, epoch: ledger.locks.voteEpoch! + 1);
      await w.c.reserve(
          mode: 'vote', lock: k.position, choice: 'up', second: second, fee: testLevy, book: testBook, prove: testProve);
      w.node.mine();
      await w.c.round();
      expect(castOf(w.c), second ? [0, 1] : [1, 0], reason: 'control');
      expect(w.c.voteFaults, ['qr_vote_dropped']);
    });

    // Fails when `remade` is not kept in the wallet file (QrCoinGoal.toJson or fromJson): the wallet
    // opened again would start the count at nothing, and make a fourth hand-in.
    test('CA-R9-F4 / WH-R9-4 / FUX-R9-4: the limit on making a step again holds over a wallet closed and opened between tries', () async {
      final w = wallet(lockCoins, seed: 0x54);
      await w.c.round();
      expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
      for (var i = 0; i < 100 && w.node.asked.length < 2; i++) {
        w.node.handed.clear();
        w.chain.add();
        await w.c.round();
      }
      expect(w.node.asked, hasLength(2), reason: 'control: made again once');
      final node = _RigNode(w.chain);
      final again = over(testSync(w.keys), () async => node, saved: file(w)['coinGoal']);
      expect(again.coinGoal, isNotNull, reason: 'control');
      for (var i = 0; i < 200 && again.coinGoal != null; i++) {
        node.handed.clear();
        w.chain.add();
        await again.round();
      }
      expect(node.asked, hasLength(1), reason: 'three hand-ins in all');
      expect(again.coinFault, 'qr_coins_stuck');
    });

    // Fails when only a step the node did not answer is said to have lapsed
    // (`coinStepLapsed && coinStepUnanswered` in qrCoinGoalLine).
    test('FUX-R9-4: a step the node took and no block held is said to be in no block, not to be on its way', () async {
      final w = wallet(lockCoins, seed: 0x56);
      await w.c.round();
      expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
      w.node.handed.clear();
      w.chain.empty(w.c.coinGoal!.heldUntil! + 1);
      await w.c.round();
      expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control');
      expect(qrCoinGoalLine(w.c), contains('no block holds step 1 of 1'));
      expect(qrCoinGoalLine(w.c), isNot(contains('is on its way')));
    });

    // Fails when the count of steps is the plan's whatever step was handed in (`of ${g.steps}` in place
    // of `of ${max(g.steps, g.step)}`).
    test('FUX-R9-4: a step past the plan that is on its way is not said to be step 2 of 1', () async {
      final w = wallet(List.filled(4, _coin), seed: 0x58, saved: {
        ...sendGoal(0x58, half),
        'step': 2,
        'waiting': ['ab' * 48],
        'nextAt': 41,
        'heldUntil': 65,
      });
      await w.c.round();
      expect(w.c.coinGoal?.waiting, hasLength(1), reason: 'control: the step is waited for');
      expect(qrCoinGoalLine(w.c), contains('step 2 of 2 is on its way'));
    });

    // Another merging, that the Privacy VPN starts by itself with the page open.
    Future<void> topUp(WidgetTester tester, _Wallet w) async {
      await tester.runAsync(() async {
        expect(await refusal(w.c.send(to: w.to, amount: _she('0.8'), fee: testLevy, book: testBook, prove: testProve)), 'qr_spend_merging', reason: 'control');
      });
      expect(w.c.coinGoal?.kind, 'coins', reason: 'control');
      await tester.pump();
    }

    // These two fail when the form neither forgets "still merging coins for an earlier send or lock" once
    // that goal is over (_changed) nor asks whose goal runs now (_lineOver, _lockLineOver).
    testWidgets('FUX-R9-4: "still merging for an earlier send or lock" does not come back on the Send form for another merging', (tester) async {
      final w = wallet(List.filled(20, _coin), seed: 0x5a);
      await tester.runAsync(() async {
        await w.c.round();
        expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
      });
      await pumpSend(tester, w.c);
      await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
      await tester.enterText(find.byKey(const Key('flow-amount')), '0.1');
      await tester.pump();
      await tap(tester, 'flow-send', () => said(tester, 'flow-send-result') == kQrCoinsBusy);
      await tester.runAsync(() => w.c.cancelCoinGoal());
      await tester.pump();
      expect(said(tester, 'flow-send-result'), isNull);
      await topUp(tester, w);
      expect(said(tester, 'flow-send-result'), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('FUX-R9-4: nor does it on Vortex', (tester) async {
      final w = wallet(List.filled(20, _coin), seed: 0x5c);
      await tester.runAsync(() async {
        await w.c.round();
        expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
      });
      await pumpVortex(tester, w.c);
      await tap(tester, 'reserve-lock', () => said(tester, 'reserve-lock-status') == kQrCoinsBusy);
      await tester.runAsync(() => w.c.cancelCoinGoal());
      await tester.pump();
      expect(said(tester, 'reserve-lock-status'), isNull);
      await topUp(tester, w);
      expect(said(tester, 'reserve-lock-status'), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
