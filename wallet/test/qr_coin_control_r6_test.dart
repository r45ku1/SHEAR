// Round 6 of the review lanes on automatic coin control and the stutter fixes (22 Dec 2026). Each
// case is a finding of a lane, stated as the user would meet it, over the real QrWalletController
// and QrWalletSync with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and
// prover. Every case here builds with the code as the lanes read it, so each one that fails there
// fails on what the wallet does, not on a name it lacks. The cases of the group `guards` pass there
// too: each holds a rule no test held, and names the change it fails on.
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

/// A stand-in node over a slow link: [onScan] runs, and is waited for, before each answer with
/// blocks.
class _SlowNode extends TestNode {
  _SlowNode(super.chain);
  Future<void> Function()? onScan;
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (onScan case final wait?) await wait();
    return super.scan(from);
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

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrPayCode payeeOf(int seed) => qrMainPayCode(keysOf(seed + 1), addressIndex: 0);

  ({QrWalletKeys keys, TestChain chain, N node, QrWalletController c, QrWalletLedger payee, QrPayCode to}) wallet<N extends TestNode>(
    List<BigInt> coins, {
    required int seed,
    required N Function(TestChain chain) nodeOf,
    Object? saved,
    Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
  }) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee]);
    final node = nodeOf(chain);
    final c = testController(testSync(keys), node, saved: saved, pick: (_) => 0, prove: prove);
    addTearDown(c.dispose);
    return (keys: keys, chain: chain, node: node, c: c, payee: payee, to: payeeOf(seed));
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

  Future<String> lockPi(QrWalletController c, {int locks = 1}) =>
      refusal(c.lock(locks: locks, unit: 0, fee: testLevy, book: testBook, prove: testProve));
  Future<QrPayResult> pay(QrWalletController c, QrPayCode to, BigInt amount) => c.pay(to: to, amount: amount, fee: testLevy, book: testBook, prove: testProve);
  Future<String> paying(QrWalletController c, QrPayCode to, BigInt amount) =>
      refusal(pay(c, to, amount).then((r) => r.merging ? throw QrError('merging') : r));
  Future<QrBuiltClaim> claim(QrWalletController c) => c.claim(fee: testLevy, book: testBook, prove: testProve);

  // A send of one transaction, as the Privacy VPN makes it.
  Future<String> single(QrWalletController c, QrPayCode to, BigInt amount) =>
      refusal(c.send(to: to, amount: amount, fee: testLevy, book: testBook, prove: testProve));

  final half = _she('0.5'), three = testShe * BigInt.from(3), five = testShe * BigInt.from(5);

  // Blocks go by until no goal is left.
  Future<void> toGoalEnd(TestChain chain, TestNode node, QrWalletController c) async {
    for (var i = 0; i < 16 && c.coinGoal != null; i++) {
      await landAndAnchor(chain, node, c);
    }
    expect(c.coinGoal, isNull, reason: 'control: the goal is over');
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

  // The next block credits the wallet of `keys` `n` shares of 1 SHE each.
  Future<void> creditShares(TestChain chain, QrWalletController c, QrWalletKeys keys, int n, int tag) async {
    final file = testShares(keys, n, tag);
    await c.importMinedShares(file.text);
    chain.add(credits: [
      for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
    ]);
  }

  // `look` runs in every turn of the event loop the follow gives while it reads blocks: between two
  // blocks (the turn the app gives, main.dart), or while an answer of the node is on its way.
  void watch(String how, QrWalletController c, _SlowNode node, void Function() look) {
    if (how == 'between blocks') {
      c.sync.breath = () async {
        await Future<void>.delayed(Duration.zero);
        look();
      };
    } else {
      node.onScan = () async {
        await Future<void>.delayed(Duration.zero);
        look();
        await Future<void>.delayed(Duration.zero);
      };
    }
  }

  // ---- A. a change of branch (CA-R6-F1, WH-R6-1) ----

  // Every figure and every offer that is the tip's.
  Map<String, Object?> figures(QrWalletController c) => {
        'spendable': c.spendable,
        'pending': c.pending,
        'anchoring': c.anchoring,
        'claimable': c.claimable,
        'claimableLeft': c.claimableLeft,
        'locked': c.locked,
        'payTxs': c.payTxs(BigInt.one, testLevy),
        'payMerges': c.payMerges(testShe, testLevy),
      };

  // The new branch is of `blocks` blocks from block 27. The first range is read in one go; the turns
  // between blocks are back in the second, which starts at block 33, while the follow is still the one
  // that took the ledger back (round 7: with a branch of 2 blocks there was no turn, and nothing was
  // looked at).
  for (final (how, blocks) in const [('between blocks', 12), ('while the node answers', 2)]) {
    test('CA-R6-F1 / WH-R6-1: in a change of branch no figure of the ledger taken back is given as the tip\'s, $how', () async {
      final w = wallet([testShe * BigInt.from(10), ...List.filled(20, _coin)], seed: 0x10, nodeOf: _SlowNode.new);
      await w.c.round();
      expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control');
      w.node.mine();
      w.chain.empty(27);
      final at = mark(w.chain);
      w.chain.empty(28);
      await w.c.round();
      // The Send form reads this at every draw.
      expect(w.c.payTxs(half, testLevy), 1, reason: 'control');
      expect(w.c.spendable, _she('7'), reason: 'control: the send is in block 26 and its change in no anchor yet');
      rebranch(w.chain, at, 27, blocks);
      final seen = <Map<String, Object?>>[];
      final offers = <int>[];
      final shown = <String>[];
      watch(how, w.c, w.node, () {
        seen.add(figures(w.c));
        offers.add(w.c.claimNext.length + w.c.locksFree.length);
        shown.add(qrSpendableFigure(w.c));
      });
      await w.c.round();
      expect(w.c.sync.ledger.height, 27 + blocks, reason: 'control: the wallet went over to the new branch');
      expect(seen, isNotEmpty, reason: 'control: the wallet was looked at on the way');
      for (final s in seen) {
        expect(s.values, everyElement(isNull), reason: '$s');
      }
      expect(offers, everyElement(0));
      expect(shown, everyElement(kQrSpendableSyncing));
      expect(w.c.phase, QrWalletPhase.atTip);
      expect(w.c.spendable, _she('7'));
      expect(w.c.sync.ledger.spendable, w.c.spendable, reason: 'the chain\'s own figure');
    });

    test('CA-R6-F1 / WH-R6-1: a claim on its way keeps its shares through a change of branch above it, though Claimable is read $how', () async {
      final keys = keysOf(0x12);
      final chain = testChainWith(keys, [_coin]);
      final node = _SlowNode(chain);
      final c = testController(testSync(keys), node);
      addTearDown(c.dispose);
      await creditShares(chain, c, keys, 1, 0x66);
      await c.round();
      await claim(c);
      expect(c.claimableLeft, BigInt.zero, reason: 'control: it is on its way');
      chain.empty(27);
      final at = mark(chain);
      chain.empty(28);
      await c.round();
      rebranch(chain, at, 27, blocks);
      var looks = 0;
      watch(how, c, node, () {
        looks += 1;
        c.claimableLeft;
        c.claimNext;
        c.waitingTxs;
      });
      await c.round();
      expect(c.sync.ledger.height, 27 + blocks, reason: 'control: the wallet went over to the new branch');
      expect(looks, greaterThan(0), reason: 'control: the wallet was looked at on the way');
      expect(c.claimable, testShe, reason: 'control: the claim is in no block');
      expect(c.claimableLeft, BigInt.zero, reason: 'the claim names a root both branches hold: it is still on its way');
      expect(c.claimNext, isEmpty, reason: 'the automatic claim makes no second one');
      expect(c.claimingNow, testShe - testLevy);
    });
  }

  test('CA-R6-F1 / WH-R6-1: the blocks of a change of branch are read without a turn between them', () async {
    final w = wallet([_coin], seed: 0x14, nodeOf: _SlowNode.new);
    var turns = 0;
    w.c.sync.breath = () async => turns += 1;
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    expect(turns, greaterThan(0), reason: 'control: a first read gives turns');
    turns = 0;
    rebranch(w.chain, at, 27, 2);
    await w.c.round();
    expect(w.c.sync.ledger.height, 29, reason: 'control');
    expect(turns, 0);
    // Forward again, the turns are back.
    w.chain.empty(33);
    await w.c.round();
    expect(turns, greaterThan(0));
  });

  test('CA-R6-F1: a vote on its way keeps its lock through a change of branch that goes back below the lock', () async {
    final w = wallet([_she('6'), _she('2'), _she('2')], seed: 0x16, nodeOf: _SlowNode.new);
    w.chain.empty(32);
    await w.c.round();
    expect(await lockPi(w.c), 'done', reason: 'control');
    w.node.mine();
    expect(w.chain.height, 33, reason: 'control: the lock is in block 33, and block 32 is a state to go back to');
    w.chain.empty(47);
    final at = mark(w.chain);
    w.chain.empty(50);
    await w.c.round();
    final live = w.c.sync.ledger.locks.live.single;
    expect(await w.c.vote(lock: live.position, choice: 'hold', fee: testLevy, book: testBook, prove: testProve), 1, reason: 'control');
    expect(w.c.locksFree, isEmpty, reason: 'control: the vote is with the node');
    rebranch(w.chain, at, 47, 4);
    watch('while the node answers', w.c, w.node, () {
      w.c.locksFree;
      w.c.waitingTxs;
    });
    await w.c.round();
    expect(w.c.sync.ledger.height, 51, reason: 'control: the wallet went over to the new branch');
    expect(w.c.sync.ledger.locks.live.single.position, live.position, reason: 'control: no block holds the vote');
    expect(w.c.locksFree, isEmpty, reason: 'the vote is still on its way');
    expect(w.c.waitingTxs, hasLength(1));
    expect(w.c.waitingLost, 0);
  });

  test('CA-R6-F1: nothing is built from a ledger taken back: a send, a lock and a claim are refused as not at the tip', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x18, nodeOf: _SlowNode.new);
    await w.c.round();
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    rebranch(w.chain, at, 27, 2);
    final said = <String>{};
    w.node.onScan = () async {
      said.addAll([await paying(w.c, w.to, three), await lockPi(w.c), await refusal(claim(w.c))]);
    };
    await w.c.round();
    expect(w.c.sync.ledger.height, 29, reason: 'control');
    expect(said, {'qr_send_not_at_tip', 'qr_lock_not_at_tip', 'qr_claim_not_at_tip'});
    expect(w.c.coinGoal, isNull);
    expect(w.node.asked, isEmpty);
  });

  test('CA-R6-F1: a send that waited for the wallet\'s own lock does not start its merging from a ledger taken back', () async {
    final gate = Completer<void>(), answer = Completer<void>();
    final two = testShe * BigInt.two;
    final w = wallet([two, two, ...List.filled(20, _coin)], seed: 0x1a, nodeOf: _SlowNode.new, saved: lockGoal(), prove: (_) async {
      await gate.future;
      throw QrError('qr_prover_failed');
    });
    final first = w.c.round();
    await until(() => w.c.coinEnding != null);
    expect(w.c.coinEnding, 'lock:1', reason: 'control: the wallet\'s own lock is being proved');
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    final asking = paying(w.c, w.to, _she('6.5'));
    rebranch(w.chain, at, 27, 2);
    var scans = 0;
    w.node.onScan = () {
      scans += 1;
      return answer.future;
    };
    final second = w.c.round();
    await until(() => scans > 0);
    expect(w.c.sync.ledger.height, 16, reason: 'control: the ledger is taken back');
    gate.complete();
    await first;
    expect(w.c.coinFault, 'qr_goal_failed:lock:qr_prover_failed', reason: 'control: the lock is over while the ledger is taken back');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    answer.complete();
    await second;
    expect(await asking, 'merging');
    expect(w.c.coinGoal?.from, 29, reason: 'its start is the tip');
  });

  test('CA-R6-F1: a first step whose merges are being built when the ledger is taken back is not built from it, and goes at the next round', () async {
    final w = wallet(List.filled(40, _coin), seed: 0x1c, nodeOf: _SlowNode.new);
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    rebranch(w.chain, at, 27, 2);
    final answer = Completer<void>();
    w.node.onScan = () => answer.future;
    final locking = lockPi(w.c, locks: 3);
    final round = w.c.round();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(w.c.sync.ledger.height, 16, reason: 'control: the ledger is taken back');
    expect(w.node.asked, isEmpty);
    answer.complete();
    expect(await locking, 'qr_lock_merging');
    await round;
    if (w.node.handed.isEmpty) await w.c.round();
    expect(w.c.coinFault, isNull);
    expect(w.c.coinGoal?.kind, 'lock', reason: 'the lock the user pressed is still to come');
    expect(w.node.handed, isNotEmpty, reason: 'its merges went from the tip');
  });

  // ---- B. a hand-in with no answer (VS-R6-1, VS-R6-2, VS-R6-3) ----

  for (final (i, fault) in <Object>[QrError('qr_wallet_timeout'), TimeoutException('no answer')].indexed) {
    test('VS-R6-1: a split send the wallet makes by itself whose second part got no answer (${fault is QrError ? 'the session\'s bound' : 'the wallet\'s'}) says what went', () async {
      final seed = 0x20 + 2 * i;
      final w = wallet(List.filled(3, _coin), seed: seed, saved: sendGoal(seed, _she('0.8')), nodeOf: (chain) => _LostAnswerNode(chain)
        ..loseAt = 1
        ..fault = fault);
      await w.c.round();
      expect(w.node.asked, hasLength(2), reason: 'control: two parts were handed in');
      expect(w.c.coinFault, startsWith('qr_goal_partial:'));
      final line = qrCoinGoalLine(w.c)!;
      expect(line, contains('went only in part'));
      expect(line, contains('the node did not answer in time'));
      expect(line, contains('may still land'));
    });
  }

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
  Future<void> pumpVortex(WidgetTester tester, QrWalletController c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: c, book: testBook, prove: testProve)))));

  testWidgets('VS-R6-2: a vote handed in with no answer is said to be one that may still land, not one that could not be sent', (tester) async {
    final w = wallet([_she('6'), _she('2'), _she('2')], seed: 0x24, nodeOf: _LostAnswerNode.new);
    await tester.runAsync(() async {
      await w.c.round();
      expect(await lockPi(w.c), 'done', reason: 'control');
      await landAndAnchor(w.chain, w.node, w.c);
    });
    w.node.loseAt = 1;
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 2);
    expect(w.node.asked, hasLength(2), reason: 'control: the vote was handed in');
    expect(w.c.votesQueued, 1, reason: 'control: the wallet still looks after it');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('No vote could be sent')));
    expect(said(tester, 'reserve-vote-status'), isNot(contains('waits for a coin')));
    expect(said(tester, 'reserve-vote-status'), contains('may still land'));
    // And when the page is opened again.
    await tester.pumpWidget(const SizedBox());
    await pumpVortex(tester, w.c);
    expect(said(tester, 'reserve-vote-status'), contains('may still land'));
    expect(said(tester, 'reserve-vote-status'), isNot(contains('waits for a coin')));
    // Once the chain holds it, nothing is left to say of it.
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(w.c.votesQueued, 0);
    expect(w.node.asked, hasLength(2), reason: 'it was not cast twice');
    await tester.pumpWidget(const SizedBox());
  });

  for (final keeps in const [true, false]) {
    final which = keeps ? 'landed' : 'never reached the node';
    test('VS-R6-3: a lock whose first merge got no answer is not said to be on its way, and goes by itself in the end (the merge $which)', () async {
      final w = wallet([_she('2'), _she('0.6'), _she('0.6')], seed: keeps ? 0x26 : 0x28, nodeOf: (chain) => _LostAnswerNode(chain, keeps: keeps)..loseAt = 0);
      await w.c.round();
      final reason = await lockPi(w.c);
      expect(w.node.asked, hasLength(1), reason: 'control: the merge was handed in, and nothing else');
      expect(qrVortexFaultLine(reason), contains('not sent or locked'));
      expect(qrVortexFaultLine(reason), contains('merging step'));
      expect(w.c.coinGoal?.kind, 'lock', reason: 'the merge may have landed: the lock the user pressed is still to come');
      expect(w.c.coinFault, isNull);
      for (var i = 0; i < 16 && w.c.sync.ledger.locks.live.isEmpty; i++) {
        await landAndAnchor(w.chain, w.node, w.c);
      }
      expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'locked, once');
      expect(w.c.coinGoal, isNull);
      expect(w.c.coinFault, isNull);
    });
  }

  test('VS-R6-3: a send whose first merge got no answer is not said to be on its way, and goes by itself, once', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x2a, nodeOf: (chain) => _LostAnswerNode(chain)..loseAt = 0);
    await w.c.round();
    final reason = await paying(w.c, w.to, three);
    expect(w.node.asked, hasLength(1), reason: 'control: the merge was handed in, and nothing else');
    expect(qrSendFaultLine(reason), contains('not sent or locked'));
    expect(qrSendFaultLine(reason), contains('merging step'));
    expect(await paying(w.c, w.to, three), 'qr_coins_busy', reason: 'pressed again, it is not made twice');
    await toGoalEnd(w.chain, w.node, w.c);
    await landAndAnchor(w.chain, w.node, w.c);
    expect(testHeld(w.payee), three);
  });

  test('VS-R6-3: a Privacy VPN payment whose first merge got no answer is still merging', () async {
    final w = wallet(List.filled(4, _coin), seed: 0x2c, nodeOf: (chain) => _LostAnswerNode(chain)..loseAt = 0);
    await w.c.round();
    expect(await single(w.c, w.to, _she('0.8')), 'qr_spend_merging');
    expect(w.c.coinGoal?.kind, 'coins');
  });

  testWidgets('VS-R6-3: what Vortex says of the merge with no answer is gone once its goal is over', (tester) async {
    final w = wallet([_she('2'), _she('0.6'), _she('0.6')], seed: 0x2e, nodeOf: (chain) => _LostAnswerNode(chain)..loseAt = 0);
    await tester.runAsync(() => w.c.round());
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-lock', () => w.node.asked.isNotEmpty);
    // Said once, by the goal line; the form says what it says of any lock that is merging (round 7,
    // FUX-r7-P3-1).
    expect(said(tester, 'reserve-lock-status'), kQrLockMerging);
    expect(said(tester, 'coin-goal'), contains('did not answer step 1 of 1'));
    await tester.runAsync(() => w.c.cancelCoinGoal());
    await tester.pump();
    expect(find.byKey(const Key('reserve-lock-status')), findsNothing);
    expect(find.byKey(const Key('coin-goal')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  // ---- C. the news of a merging for a payment (FUX-r6-P2-1) ----

  // A merging for a payment of 2 SHE whose second step the node refused.
  Future<({QrWalletKeys keys, TestChain chain, TestNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to})> stopped(int seed) async {
    final w = wallet(List.filled(12, _coin), seed: seed, nodeOf: TestNode.new);
    await w.c.round();
    expect(await single(w.c, w.to, _she('2')), 'qr_spend_merging', reason: 'control');
    expect(w.c.coinGoal!.steps, greaterThan(1), reason: 'control: a second step follows');
    w.node.answerOf = (_) => const QrSubmitAnswer(false, 'mempool_full');
    await toGoalEnd(w.chain, w.node, w.c);
    expect(w.c.coinFault, startsWith('qr_merge_failed:'), reason: 'control: the merging stopped');
    w.node.answerOf = null;
    return w;
  }

  test('FUX-r6-P2-1: trouble a merging for a payment had is no news once a later one for it is done', () async {
    final w = await stopped(0x30);
    expect(await single(w.c, w.to, _she('2')), 'qr_spend_merging', reason: 'control');
    await toGoalEnd(w.chain, w.node, w.c);
    expect(w.c.coinDone, 'coins', reason: 'control');
    expect(w.c.coinFault, isNull);
    expect(qrCoinGoalLine(w.c), contains('can go now'));
  });

  // ---- D. rules no test held: these pass on the code the lanes read, and fail when the rule goes ----

  group('guards', () {
    // Fails when send() no longer clears the fault of a 'coins' goal once the payment is built.
    test('the trouble a merging for a payment had is gone once that payment is built', () async {
      final w = await stopped(0x32);
      expect(await single(w.c, w.to, half), 'done', reason: 'control: two coins pay it');
      expect(w.c.coinFault, isNull);
      expect(qrCoinGoalLine(w.c), isNull);
    });

    // Fails when the end of a 'coins' goal sets coinDone whatever stands there (coinDone = 'coins').
    test('WH-R6-2: a merging for a Privacy VPN top-up that is done does not take the place of the line that the node has the user\'s own send', () async {
      final w = wallet(List.filled(12, _coin), seed: 0x34, saved: sendGoal(0x34, half), nodeOf: TestNode.new);
      await w.c.round();
      expect(w.c.coinDone, startsWith('send:'), reason: 'control: the wallet sent it');
      expect(w.node.handed, hasLength(1), reason: 'control');
      // No block takes that send.
      w.node.handed.clear();
      expect(await single(w.c, w.to, _she('0.8')), 'qr_spend_merging', reason: 'control');
      w.node.mine();
      await w.c.round();
      while (w.c.coinGoal != null && w.chain.height < 65) {
        w.chain.add();
        await w.c.round();
      }
      expect(w.c.coinGoal, isNull, reason: 'control: the merging is done');
      expect(w.c.coinFault, isNull, reason: 'control');
      expect(qrCoinGoalLine(w.c), contains('the wallet sent your send'));
    });

    // Fails when the own node held is taken back without the look at its height
    // (`mine.status.height >= sync.ledger.height || a == prefer`).
    test('PA-22: the own node the wallet holds, back with fewer blocks than the wallet has read, is not taken again', () async {
      const own = QrNodeAddress('own', 30604, ownMachine: true);
      const a = QrNodeAddress('node-a.example', 30604), b = QrNodeAddress('node-b.example', 30604);
      final keys = keysOf(0x36);
      final chain = testChainWith(keys, [_coin]);
      final public = TestNode(chain);
      var mine = public;
      var drop = false;
      final dials = <QrNodeAddress>[];
      final down = {own, a};
      final c = QrWalletController(
        sync: QrWalletSync(
            ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook),
            genesis: testRegtest.genesis,
            hash: (_) => Uint8List(32)..[31] = 1,
            nowMs: () => testNow),
        nodes: () => const [own, a, b],
        connect: (to) async {
          dials.add(to);
          if (down.contains(to)) throw const SocketException('refused');
          return _FaultLink(to == own ? mine : public, () {
            final now = drop;
            drop = false;
            return now;
          });
        },
        save: (_) async {},
        hold: true,
      );
      addTearDown(c.dispose);
      await c.round();
      expect(c.node, b, reason: 'control: the wallet holds b');
      down.clear();
      chain.empty(26);
      drop = true;
      await c.round();
      expect(c.node, own, reason: 'control: the wallet moved over to its own node');
      expect(c.sync.ledger.height, 26, reason: 'control');
      mine = TestNode(TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks.take(20)));
      dials.clear();
      chain.empty(27);
      drop = true;
      await c.round();
      expect(dials, contains(own), reason: 'control: its own node was asked first');
      expect(c.node, b);
      expect(c.phase, QrWalletPhase.atTip);
      expect(c.sync.ledger.height, chain.height, reason: 'an open, online wallet is at the tip');
      expect(dials, isNot(contains(a)), reason: 'no other public node learns the user\'s address');
    });
  });
}
