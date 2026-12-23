// Round 7 of the review lanes on automatic coin control and the stutter fixes (22 Dec 2026). Each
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
import 'package:shear_wallet/qr/qr_incoming_poll.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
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

/// A stand-in node. The answer to its hand-in number [loseAt] (from 0) never gets back; with
/// [keeps] it has that transaction all the same. [onScan] runs, and is waited for, before each
/// answer with the blocks from a height on; what it throws is a link that drops there.
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.keeps = true});
  final bool keeps;
  int? loseAt;
  Future<void> Function(int from)? onScan;

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (onScan case final wait?) await wait(from);
    return super.scan(from);
  }

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (asked.length != loseAt) return super.submit(item);
    asked.add(item);
    if (keeps) handed.add(item);
    throw QrError('qr_wallet_timeout');
  }
}

/// The same, and it lists what its open mempool holds ([open]): each item once on its link, as a node
/// does. The answer to the n-th ask waits for [gates][n].
class _MempoolNode extends _RigNode implements QrWaitingSource {
  _MempoolNode(super.chain, this.open);
  final List<Map<String, Object?>> open;
  final List<Completer<void>> gates = [Completer<void>(), Completer<void>()];
  int asks = 0;
  bool _sent = false;

  @override
  Future<QrWaitingAnswer> waiting() async {
    final n = asks++;
    if (n < gates.length) await gates[n].future;
    final items = [
      if (!_sent)
        for (final i in open) <String, Object?>{'kind': i['kind'], 'core': i['core'], 'cts': i['cts']},
    ];
    _sent = true;
    return QrWaitingAnswer(tip, items);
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

  // `hold`: the node is held and dialled again when its link drops, as the app does it. `saves` holds
  // the states written, in order.
  ({TestChain chain, _RigNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to, List<Map<String, Object?>> saves}) wallet(
    List<BigInt> coins, {
    required int seed,
    _RigNode Function(TestChain chain) nodeOf = _RigNode.new,
    Object? saved,
    bool hold = false,
    Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve,
  }) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee]);
    final node = nodeOf(chain);
    final saves = <Map<String, Object?>>[];
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (s) async => saves.add(s),
      hold: hold,
      pick: (_) => 0,
      coinGoal: saved,
      voteBook: testBook,
      voteProve: prove,
    );
    addTearDown(c.dispose);
    return (chain: chain, node: node, c: c, payee: payee, to: payeeOf(seed), saves: saves);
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

  Future<void> until(bool Function() done, {int rounds = 2000}) async {
    for (var i = 0; i < rounds && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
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

  Future<String> lockOf(QrWalletController c, {int unit = 0, Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve}) =>
      refusal(c.lock(locks: 1, unit: unit, fee: testLevy, book: testBook, prove: prove));
  Future<QrPayResult> pay(QrWalletController c, QrPayCode to, BigInt amount, {Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve}) =>
      c.pay(to: to, amount: amount, fee: testLevy, book: testBook, prove: prove);
  Future<int> voteHold(QrWalletController c, {Future<Uint8List> Function(Map<String, Object?> inputs) prove = testProve}) =>
      c.vote(lock: c.sync.ledger.locks.live.single.position, choice: 'hold', fee: testLevy, book: testBook, prove: prove);

  final half = _she('0.5'), three = testShe * BigInt.from(3), five = testShe * BigInt.from(5);
  final lockCoins = [_she('2'), _she('0.6'), _she('0.6')], voteCoins = [_she('6'), _she('2'), _she('2')];

  // ---- A. a change of branch whose link drops (CA-R7-F1, WH-R7-1) ----

  test('WH-R7-1 / CA-R7-F1: through the redial after a change of branch lost its link, no figure of the branch read in part is given as the tip\'s', () async {
    final w = wallet([testShe * BigInt.from(10), ...List.filled(20, _coin)], seed: 0x50, hold: true);
    QrWalletPhase? told;
    w.c.addListener(() => told = w.c.phase);
    await w.c.round();
    expect((await pay(w.c, w.to, five)).sent, hasLength(1), reason: 'control');
    final sent = w.node.handed.single;
    w.chain.empty(27);
    final at = mark(w.chain);
    w.node.mine();
    await w.c.round();
    expect(w.c.payTxs(half, testLevy), 1, reason: 'control: the Send form reads this, and the hold is let go');
    expect(w.c.spendable, _she('7'), reason: 'control: the send is in block 28 and its change in no anchor yet');
    // The new branch holds the same send in block 36.
    rebranch(w.chain, at, 27, 8);
    w.chain.add(items: [sent]);
    expect(w.chain.height, 36, reason: 'control');
    w.chain.empty(40);
    var reads = 0;
    final seen = <({int height, QrWalletPhase phase, BigInt? spendable, QrWalletPhase? told})>[];
    w.node.onScan = (from) async {
      if (from != 33) return;
      reads += 1;
      if (reads == 1) throw const SocketException('reset');
      seen.add((height: w.c.sync.ledger.height, phase: w.c.phase, spendable: w.c.spendable, told: told));
    };
    await w.c.round();
    expect(seen, hasLength(1), reason: 'control: the link dropped once, and the node was dialled again');
    expect(seen.single.height, 32, reason: 'control: the new branch is read in part');
    expect(seen.single.spendable, isNull);
    expect(seen.single.phase, QrWalletPhase.syncing);
    expect(seen.single.told, QrWalletPhase.syncing);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(told, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 40);
    expect(w.c.spendable, _she('7'));
  });

  test('CA-R7-F1: a change of branch that lost its link and put the ledger back leaves the wallet syncing until a follow reaches the tip', () async {
    final w = wallet([_coin], seed: 0x52, hold: true);
    QrWalletPhase? told;
    w.c.addListener(() => told = w.c.phase);
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    expect(w.c.spendable, _coin, reason: 'control');
    rebranch(w.chain, at, 27, 2);
    w.node.onScan = (_) async => throw const SocketException('reset');
    await w.c.round();
    expect(w.c.sync.ledger.height, 28, reason: 'control: the ledger is as it was');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'the node\'s chain is another one, and not read');
    expect(w.c.spendable, isNull);
    expect(told, w.c.phase);
    w.node.onScan = null;
    await w.c.round();
    expect(w.c.sync.ledger.height, 29);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(told, w.c.phase);
    expect(w.c.spendable, _coin);
  });

  test('CA-R7-F1: the screen is told at once that the ledger is taken back, before a block is read again', () async {
    final w = wallet([_coin], seed: 0x54);
    QrWalletPhase? told;
    w.c.addListener(() => told = w.c.phase);
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    expect(told, QrWalletPhase.atTip, reason: 'control');
    rebranch(w.chain, at, 27, 2);
    final seen = <QrWalletPhase?>[];
    w.node.onScan = (_) async => seen.add(told);
    await w.c.round();
    expect(seen, isNotEmpty, reason: 'control');
    expect(seen, everyElement(QrWalletPhase.syncing));
    expect(told, QrWalletPhase.atTip);
  });

  test('CA-R7-F1: a lock whose proof ends when only a part of another branch is read is not handed in on that part\'s clock', () async {
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x56, hold: true);
    w.chain.empty(27);
    final at = mark(w.chain);
    w.chain.empty(28);
    await w.c.round();
    final gate = Completer<void>();
    final locking = lockOf(w.c, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    });
    rebranch(w.chain, at, 27, 13);
    w.node.onScan = (from) async {
      if (from == 33) throw const SocketException('reset');
    };
    await w.c.round();
    expect(w.c.sync.ledger.height, 32, reason: 'control: the new branch is read in part');
    gate.complete();
    final reason = await locking;
    expect(reason, 'qr_lock_not_at_tip');
    expect(qrVortexFaultLine(reason), kQrVortexNotAtTip);
    expect(w.node.asked, isEmpty);
    // Its coins are free again at the tip.
    w.node.onScan = null;
    await w.c.round();
    expect(w.c.spendable, two + two);
  });

  // ---- B. the answer about waiting payments (CA-R7-F2) ----

  // The wallet of `payee` or of its payer opens at block 48, on a node whose open mempool holds a send
  // of 0.2 SHE between them, that spends a coin of block 34. The node's answer comes while the ledger
  // is taken back to block 32 for another branch. The result: the wallet at the new tip, the
  // next ask still out; `over` ends once that is answered ([_MempoolNode.gates] 1) too.
  Future<({QrWalletController c, _MempoolNode node, Future<void> over})> answeredInMove(int seed, {required bool payee}) async {
    final w = wallet([testShe], seed: seed);
    w.chain.empty(33);
    await w.c.round();
    expect((await pay(w.c, w.to, half)).sent, hasLength(1), reason: 'control');
    w.node.mine();
    w.chain.empty(47);
    final at = mark(w.chain);
    w.chain.empty(48);
    await w.c.round();
    expect((await pay(w.c, w.to, _she('0.2'))).sent, hasLength(1), reason: 'control: it spends the change of block 34');
    final node = _MempoolNode(w.chain, [w.node.handed.single]);
    final c = testController(testSync(keysOf(payee ? seed + 1 : seed)), node);
    addTearDown(c.dispose);
    final first = c.round();
    await until(() => node.asks == 1);
    expect(c.phase, QrWalletPhase.atTip, reason: 'control: the wallet is at the tip, and asks');
    expect(c.sync.ledger.height, 48, reason: 'control');
    rebranch(w.chain, at, 47, 2);
    int? answeredAt;
    node.onScan = (_) async {
      if (node.gates[0].isCompleted) return;
      answeredAt = c.sync.ledger.height;
      node.gates[0].complete();
      await until(() => c.incoming.tip != null);
    };
    final second = c.round();
    await until(() => node.asks == 2);
    expect(answeredAt, 32, reason: 'control: the answer came while the ledger was taken back');
    expect(c.incoming.tip, isNotNull, reason: 'control: and was read');
    expect(c.sync.ledger.height, 49, reason: 'control: the wallet went over to the new branch');
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    expect(node.asks, 2, reason: 'asked again at the tip');
    return (c: c, node: node, over: Future.wait([first, second]).then((_) {}));
  }

  test('CA-R7-F2: the change of the wallet\'s own send is not taken for a payment in by an answer that came in a change of branch', () async {
    final w = await answeredInMove(0x58, payee: false);
    expect(w.c.incomingWaiting, isEmpty);
    w.node.gates[1].complete();
    await w.over;
    expect(w.c.incomingWaiting, isEmpty);
  });

  // ---- C. a vote with no answer (CA-R7-F3, VS-R7-1, VS-R7-2, VS-R7-3, FUX-r7-P3-3) ----

  // A wallet whose lock of `unit` an anchor holds, its next hand-in the first vote.
  Future<void> locked(({TestChain chain, _RigNode node, QrWalletController c, QrWalletLedger payee, QrPayCode to, List<Map<String, Object?>> saves}) w, {int unit = 0}) async {
    await w.c.round();
    expect(await lockOf(w.c, unit: unit), 'done', reason: 'control');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.node.asked, hasLength(1), reason: 'control');
  }

  for (final keeps in const [true, false]) {
    test('CA-R7-F3 / VS-R7-1: a vote with no answer, its block${keeps ? '' : 's'} read after the ballot closed, is ${keeps ? 'cast' : 'said not to be cast when no block holds it'}', () async {
      final w = wallet(voteCoins, seed: keeps ? 0x5c : 0x5e, nodeOf: (chain) => _RigNode(chain, keeps: keeps));
      await locked(w);
      w.chain.empty(418);
      await w.c.round();
      w.node.loseAt = 1;
      expect(await voteHold(w.c), 0, reason: 'control: no answer came back');
      expect(w.c.votesQueued, 1, reason: 'control');
      w.node.mine();
      w.chain.empty(425);
      await w.c.round();
      expect(w.c.sync.ledger.locks.live.single.cast[0], keeps ? 2 : 0, reason: 'control: what the chain shows cast (2 is hold)');
      expect(w.c.votesQueued, 0);
      expect(w.c.voteFault, keeps ? isNull : 'qr_vote_ballot_closed');
    });

    test('VS-R7-2: a vote with no answer that is given up later is said to be one that may still land (it ${keeps ? 'lands' : 'never does'})', () async {
      final w = wallet(voteCoins, seed: keeps ? 0x60 : 0x62, nodeOf: (chain) => _RigNode(chain, keeps: keeps));
      await locked(w);
      w.node.loseAt = 1;
      var proofs = 0;
      await voteHold(w.c, prove: (_) async {
        proofs += 1;
        if (proofs > 1) throw QrError('qr_prover_failed');
        return Uint8List(0);
      });
      await w.c.round();
      expect(proofs, 2, reason: 'control: it was tried again');
      expect(w.node.asked, hasLength(2), reason: 'control: and not handed in again');
      expect(w.c.votesQueued, 0, reason: 'control: the wallet gave it up');
      expect(w.c.voteFault, isNotNull);
      expect(qrVoteFaultLine(w.c.voteFault!), isNot(contains('Nothing was sent')));
      expect(qrVoteFaultLine(w.c.voteFault!), contains('may still land'));
      if (keeps) {
        // The chain holds it: nothing is left to say of it.
        w.node.mine();
        await w.c.round();
        expect(w.c.voteFault, isNull);
      } else {
        // The ballot closed without it: it was not cast.
        w.chain.empty(425);
        await w.c.round();
        expect(w.c.voteFault, 'qr_vote_ballot_closed');
      }
    });
  }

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

  testWidgets('VS-R7-3 / FUX-r7-P3-3: with Vortex left open, "it may still land" goes once the chain holds the vote', (tester) async {
    final w = wallet(voteCoins, seed: 0x64);
    await tester.runAsync(() => locked(w));
    w.node.loseAt = 1;
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 2);
    expect(said(tester, 'reserve-vote-status'), contains('may still land'), reason: 'control');
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(w.c.votesQueued, 0, reason: 'control: the chain holds it');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('may still land')));
    expect(said(tester, 'reserve-vote-status'), isNot(contains('No vote could be sent')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('VS-R7-3 / FUX-r7-P3-3: with Vortex left open, a second vote that gets no answer later is said', (tester) async {
    final w = wallet(voteCoins, seed: 0x66);
    await tester.runAsync(() => locked(w, unit: 1));
    w.node.loseAt = 2;
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 2);
    expect(said(tester, 'reserve-vote-status'), startsWith('Sent 1 vote. 1 more follows'), reason: 'control');
    await tester.runAsync(() async {
      for (var i = 0; i < 6 && w.node.asked.length < 3; i++) {
        await landAndAnchor(w.chain, w.node, w.c);
      }
    });
    await tester.pump();
    expect(w.node.asked, hasLength(3), reason: 'control: the wallet handed the second in by itself');
    expect(w.c.votesQueued, 1, reason: 'control: and got no answer');
    expect(said(tester, 'reserve-vote-status'), contains('may still land'));
    await tester.pumpWidget(const SizedBox());
  });

  // ---- D. a first merging step with no answer (FUX-r7-P2-1, FUX-r7-P3-1, FUX-r7-P3-2) ----

  // Type a pay code and an amount and tap Send, and wait until the node was asked.
  Future<void> send(WidgetTester tester, _RigNode node, QrPayCode to, String amount) async {
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(to));
    await tester.enterText(find.byKey(const Key('flow-amount')), amount);
    await tester.enterText(find.byKey(const Key('flow-memo')), 'rent');
    await tester.pump();
    await tap(tester, 'flow-send', () => node.asked.isNotEmpty);
  }

  String typed(WidgetTester tester, String key) => tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

  testWidgets('FUX-r7-P2-1: a send whose first merge got no answer leaves no filled form that would pay a second time', (tester) async {
    final w = wallet(List.filled(20, _coin), seed: 0x68);
    w.node.loseAt = 0;
    await tester.runAsync(() => w.c.round());
    await pumpSend(tester, w.c);
    await send(tester, w.node, w.to, '3');
    expect(w.c.coinGoal?.kind, 'send', reason: 'control: the wallet sends it by itself');
    expect(typed(tester, 'flow-amount'), isEmpty);
    expect(typed(tester, 'flow-memo'), isEmpty);
    expect(said(tester, 'flow-send-result'), kQrSendMergingFirst, reason: 'as after any send that is merging');
    // That the step got no answer is said once, by the goal line.
    expect(find.textContaining('may still land'), findsOneWidget);
    expect(said(tester, 'coin-goal'), contains('may still land'));
    await tester.pumpWidget(const SizedBox());
  });

  test('FUX-r7-P3-1: a first merging step with no answer is not said to be on its way, and no block is promised for what follows', () async {
    final w = wallet(lockCoins, seed: 0x6a, nodeOf: (chain) => _RigNode(chain, keeps: false)..loseAt = 0);
    await w.c.round();
    await lockOf(w.c);
    expect(w.c.coinGoal?.kind, 'lock', reason: 'control');
    expect(qrCoinGoalLine(w.c), isNot(contains('is on its way')));
    expect(qrCoinGoalLine(w.c), contains('may still land'));
    // The same after the wallet was closed and opened again.
    final again = testController(testSync(keysOf(0x6a)), TestNode(w.chain), saved: w.saves.last['coinGoal'], pick: (_) => 0);
    addTearDown(again.dispose);
    await again.round();
    expect(again.coinGoal, isNotNull, reason: 'control');
    expect(qrCoinGoalLine(again), isNot(contains('is on its way')));
    expect(qrCoinGoalLine(again), contains('may still land'));
    // The block its coin could have been spent in goes by, with nothing mined.
    w.chain.empty(w.c.coinGoal!.nextAt! + 1);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), isNot(contains('in the next block')));
    expect(qrCoinGoalLine(w.c), isNot(contains('is on its way')));
    // The hold is over: the step is to be made again, and is; from then on it is on its way.
    w.chain.empty(w.c.coinGoal!.heldUntil! + 1);
    await w.c.round();
    expect(w.node.asked, hasLength(1), reason: 'control: the wait for the next try runs');
    expect(qrCoinGoalLine(w.c), contains('makes it again'));
    for (var i = 0; i < 4 && w.node.asked.length < 2; i++) {
      w.chain.add();
      await w.c.round();
    }
    expect(w.node.handed, hasLength(1), reason: 'control: the node took it this time');
    expect(qrCoinGoalLine(w.c), contains('is on its way'));
    expect(qrCoinGoalLine(w.c), isNot(contains('did not answer')));
  });

  for (final form in const ['Send', 'Vortex']) {
    testWidgets('FUX-r7-P3-2: that the first merge got no answer is not said on the $form form once that merge has landed', (tester) async {
      final lock = form == 'Vortex';
      final status = lock ? 'reserve-lock-status' : 'flow-send-result';
      final w = wallet(List.filled(lock ? 12 : 20, _coin), seed: lock ? 0x6c : 0x6e);
      w.node.loseAt = 0;
      await tester.runAsync(() => w.c.round());
      if (lock) {
        await pumpVortex(tester, w.c);
        await tap(tester, 'reserve-lock', () => w.node.asked.isNotEmpty);
      } else {
        await pumpSend(tester, w.c);
        await send(tester, w.node, w.to, '5.8');
      }
      expect(w.c.coinGoal!.steps, greaterThan(1), reason: 'control: more than one step');
      expect(said(tester, 'coin-goal'), contains('may still land'), reason: 'control');
      expect(find.textContaining('may still land'), findsOneWidget, reason: 'control');
      // Its block comes: the step has its answer.
      await tester.runAsync(() async {
        w.node.mine();
        await w.c.round();
      });
      await tester.pump();
      expect(find.textContaining('may still land'), findsNothing);
      expect(said(tester, 'coin-goal'), contains('is on its way'));
      await tester.runAsync(() async {
        for (var i = 0; i < 6 && (w.c.coinGoal?.step ?? 2) < 2; i++) {
          await landAndAnchor(w.chain, w.node, w.c);
        }
      });
      await tester.pump();
      expect(w.c.coinGoal?.step, 2, reason: 'control: the next step runs');
      expect(said(tester, status) ?? '', isNot(contains('may still land')));
      expect(find.textContaining('may still land'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  // ---- E. rules no test held: these pass on the code the lanes read, and fail when the rule goes ----

  group('guards', () {
    // Fails when an answer that is not judged is thrown away with what it listed (the link does not
    // send it again), so that the next ask at the tip has nothing to judge.
    test('CA-R7-F2: a payment in, listed by an answer that came in a change of branch, is shown once the tip was asked again', () async {
      final w = await answeredInMove(0x5a, payee: true);
      w.node.gates[1].complete();
      await w.over;
      expect([for (final i in w.c.incomingWaiting) i.amount], [_she('0.2')]);
    });

    // Fails when the record of the vote with no answer is not let go once that vote is handed in again
    // and taken (_castQueued, after reserve()).
    test('VS-R7-5: once a vote with no answer is handed in again, the second vote of the lock is not said to be one with no answer', () async {
      final w = wallet(voteCoins, seed: 0x70, nodeOf: (chain) => _RigNode(chain, keeps: false));
      await locked(w, unit: 1);
      w.node.loseAt = 1;
      expect(await voteHold(w.c), 0, reason: 'control');
      expect(w.c.votesUnanswered, 1, reason: 'control');
      await w.c.round();
      expect(w.node.handed, hasLength(1), reason: 'control: it is with the node now');
      expect(w.c.votesQueued, 1);
      expect(w.c.votesUnanswered, 0);
      // The record itself is gone: one that is kept is said here to be a vote that may still land.
      expect(w.c.voteFault, isNull);
    });

    // Fails when the record of the vote with no answer is not let go once the chain shows that vote cast
    // (_judgeLostVotes).
    test('VS-R7-5: once the chain holds a vote with no answer, the second vote of the lock is not said to be one with no answer', () async {
      final w = wallet(voteCoins, seed: 0x72);
      await locked(w, unit: 1);
      w.node.loseAt = 1;
      expect(await voteHold(w.c), 0, reason: 'control');
      expect(w.c.votesUnanswered, 1, reason: 'control');
      w.node.mine();
      await w.c.round();
      expect(w.c.votesQueued, 1);
      expect(w.c.votesUnanswered, 0);
      // The record itself is gone: one that is kept is said here to be a vote that may still land.
      expect(w.c.voteFault, isNull);
    });

    // Fails when _sendLock looks at the terms whatever the ledger is (`terms();` with no look before
    // it): at height 464 a lock unlocks an epoch earlier than at 479 and at 480.
    test('VS-R7-4 / WH-R7-2 / CA-R7-F4: a lock pressed just past an epoch\'s edge, its proof done while the ledger is taken back below it, goes', () async {
      final two = testShe * BigInt.two;
      final w = wallet([two, two], seed: 0x74);
      w.chain.empty(477);
      final at = mark(w.chain);
      w.chain.empty(479);
      await w.c.round();
      final unlock = w.c.sync.ledger.locks.nextLockUnlock;
      final gate = Completer<void>(), answer = Completer<void>();
      final locking = lockOf(w.c, prove: (_) async {
        await gate.future;
        return Uint8List(0);
      });
      rebranch(w.chain, at, 477, 3);
      var scans = 0;
      w.node.onScan = (_) {
        scans += 1;
        return answer.future;
      };
      final round = w.c.round();
      await until(() => scans > 0);
      expect(w.c.sync.ledger.height, 464, reason: 'control: the ledger is taken back');
      expect(w.c.sync.ledger.locks.nextLockUnlock, isNot(unlock), reason: 'control: below the edge the terms are others');
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      answer.complete();
      await round;
      expect(await locking, 'done');
      expect(w.c.sync.ledger.locks.nextLockUnlock, unlock, reason: 'control: at the new tip they are those pressed on');
      expect(w.node.asked, hasLength(1));
    });

    // Fails when a step's wait is set whatever the ledger is (_goalStep, nextAt at its end): counted from
    // height 16 it would be another block. How long it is held goes by its anchor, block 16, alone.
    test('WH-R7-2 / CA-R7-F4: a step that ends while the ledger is taken back keeps its waits as they were at the tip', () async {
      final w = wallet(List.filled(20, _coin), seed: 0x76);
      w.chain.empty(27);
      final at = mark(w.chain);
      w.chain.empty(28);
      await w.c.round();
      final gate = Completer<void>(), answer = Completer<void>();
      var proofs = 0;
      final paying = pay(w.c, w.to, _she('3.4'), prove: (_) async {
        proofs += 1;
        if (proofs == 1) return Uint8List(0);
        await gate.future;
        throw QrError('qr_prover_failed');
      });
      await until(() => proofs == 2);
      expect(w.node.asked, hasLength(1), reason: 'control: the node took the first merge, the second is being proved');
      rebranch(w.chain, at, 27, 2);
      var scans = 0;
      w.node.onScan = (_) {
        scans += 1;
        return answer.future;
      };
      final round = w.c.round();
      await until(() => scans > 0);
      expect(w.c.sync.ledger.height, 16, reason: 'control: the ledger is taken back');
      gate.complete();
      expect((await paying).merging, isTrue, reason: 'control: the step stands on the merge the node took');
      expect(w.c.sync.ledger.height, 16, reason: 'control: it ended while the ledger was taken back');
      expect(w.c.coinGoal?.heldUntil, 16 + qrAnchorMaxDepth);
      expect(w.c.coinGoal?.nextAt, 41);
      answer.complete();
      await round;
      expect(w.c.coinGoal?.heldUntil, 16 + qrAnchorMaxDepth);
    });

    // Fails when _startGoal does not look at the phase after its wait.
    test('WH-R7-2 / CA-R7-F4: a send that waited for the wallet\'s own lock starts no merging when the wallet has left the tip meanwhile', () async {
      final gate = Completer<void>(), answer = Completer<void>();
      final two = testShe * BigInt.two;
      final w = wallet([two, two, ...List.filled(20, _coin)], seed: 0x78, saved: {
        // A lock of pi SHE asked for in epoch 0, its merging done: the next round locks it.
        'kind': 'lock',
        'need': (BigInt.parse('314159265358') + testLevy).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'locks': 1,
        'unit': 0,
        'waiting': <String>[],
        'unlock': 1,
      }, prove: (_) async {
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
      final asking = refusal(pay(w.c, w.to, _she('6.5')));
      rebranch(w.chain, at, 27, 2);
      var scans = 0;
      w.node.onScan = (_) {
        scans += 1;
        return answer.future;
      };
      final second = w.c.round();
      await until(() => scans > 0);
      gate.complete();
      await first;
      expect(w.c.coinFault, 'qr_goal_failed:lock:qr_prover_failed', reason: 'control: the lock is over');
      // The node goes away in the middle of the change of branch.
      answer.completeError(const SocketException('gone'));
      await second;
      expect(await asking, 'qr_send_not_at_tip');
      expect(w.c.coinGoal, isNull);
      expect(w.node.asked, isEmpty);
    });

    // Fails when qrCoinGoalLine has no line of its own for a ledger taken back: it would then count
    // blocks and minutes, and what is kept, from that ledger.
    test('WH-R7-2 / CA-R7-F4: in a change of branch the goal line gives no kept amount and no count of blocks', () async {
      final w = wallet(List.filled(20, _coin), seed: 0x7a);
      await w.c.round();
      expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
      w.node.mine();
      w.chain.empty(27);
      final at = mark(w.chain);
      w.chain.empty(28);
      await w.c.round();
      expect(qrCoinGoalLine(w.c), allOf(contains('of merged coin is kept'), contains('in about')), reason: 'control: at the tip it gives both');
      rebranch(w.chain, at, 27, 2);
      final seen = <String?>[];
      w.node.onScan = (_) async => seen.add(qrCoinGoalLine(w.c));
      await w.c.round();
      expect(seen, isNotEmpty, reason: 'control');
      expect(seen, everyElement(contains('Merging your coins for your send')));
      for (final words in const ['in about', 'in the next block', 'of merged coin is kept']) {
        expect(seen, everyElement(isNot(contains(words))));
      }
    });

    // Fails when the Send form keeps its line about the merging once the goal is over (`over` in
    // QrSendPanel's build).
    testWidgets('CA-R7-F4: what the Send form says of a send whose first merge got no answer is gone once its goal is over', (tester) async {
      final w = wallet(List.filled(20, _coin), seed: 0x7c);
      w.node.loseAt = 0;
      await tester.runAsync(() => w.c.round());
      await pumpSend(tester, w.c);
      await send(tester, w.node, w.to, '3');
      expect(said(tester, 'flow-send-result'), isNotNull, reason: 'control');
      await tester.runAsync(() => w.c.cancelCoinGoal());
      await tester.pump();
      expect(said(tester, 'flow-send-result'), isNull);
      expect(find.byKey(const Key('coin-goal')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
