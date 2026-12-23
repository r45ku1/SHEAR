// Round 12 of the review lanes on what the wallet holds for a transaction it built (22 Dec 2026), after
// qr_hold_r11_test.dart: a closed wallet dials nothing, a try made again of a Reserve action, a claim of
// mined credit over a change of branch, and what the pages say of each.
//
// Over the real QrWalletController and QrWalletSync, with blocks the test makes
// (support/qr_test_chain.dart) and a stand-in node and prover. Every case here builds with the code as
// the lanes read it, so each one that fails there fails on what the wallet does, not on a name it lacks.
// The cases of the group `guards` hold a rule no test held, and name the change they fail on.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart' show qrBuildClaim;
import 'package:shear_wallet/qr/qr_claim_panel.dart' show QrClaimPanel;
import 'package:shear_wallet/qr/qr_incoming_poll.dart' show QrWaitingAnswer, QrWaitingSource;
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode, qrEncodePayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_reserve_build.dart' show qrBuildReserve;
import 'package:shear_wallet/qr/qr_send_panel.dart' show QrSendPanel, qrParseShe;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel, qrVortexFaultLine;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer, QrWalletSource;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrAnchorHold, QrLedgerSnapshot, QrWalletLedger, qrAnchorMaxDepth, qrNewestAnchor;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress, QrWalletSync;
import 'package:shear_wallet/shear_units.dart' show sheText;

import 'support/qr_test_chain.dart';

BigInt _she(String text) => qrParseShe(text)!;

/// The last block that can hold a send, a lock, a merge or a Reserve action built at the height `built`,
/// by its anchor.
int _lastOf(int built) => qrNewestAnchor(built + 1)! + qrAnchorMaxDepth;

typedef _Prove = Future<Uint8List> Function(Map<String, Object?> inputs);

/// A stand-in node. The answers to its hand-ins numbered in [lose] (from 0) never get back; it has
/// those transactions all the same, but for the ones numbered in [drops]. One numbered in [slow] is
/// taken, and answered once that is completed.
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.lose = const {}, this.drops = const {}});
  final Set<int> lose;
  final Set<int> drops;
  final Map<int, Completer<void>> slow = {};

  /// How each link the wallet closed was closed, in order.
  final List<String> closed = [];

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final n = asked.length;
    if (slow[n] case final gate?) {
      asked.add(item);
      handed.add(item);
      await gate.future;
      return const QrSubmitAnswer(true, null);
    }
    if (!lose.contains(n)) return super.submit(item);
    answerOf?.call(n);
    asked.add(item);
    if (!drops.contains(n)) handed.add(item);
    throw QrError('qr_wallet_timeout');
  }

  @override
  void close([String reason = 'done']) => closed.add(reason);
}

/// A stand-in node that also lists what waits in its mempool: [open], each item once.
class _ListingNode extends _RigNode implements QrWaitingSource {
  _ListingNode(super.chain, {super.lose, super.drops});
  final List<Map<String, Object?>> open = [];
  int _told = 0;

  @override
  Future<QrWaitingAnswer> waiting() async {
    final fresh = [
      for (final item in open.skip(_told)) <String, Object?>{'kind': item['kind'], 'core': item['core'], 'cts': item['cts']},
    ];
    _told = open.length;
    return QrWaitingAnswer(tip, fresh);
  }
}

/// What the wallet of a case stands on: a save of its file waits for [gate] while there is one.
class _World {
  Completer<void>? gate;
  int saving = 0;
}

/// The nodes a wallet can dial, and each dial it made. While [hangs] a dial opens only with [late].
class _Net {
  _Net(this.nodes);
  List<QrNodeAddress> nodes;
  bool hangs = false;
  final Completer<QrWalletSource> late = Completer<QrWalletSource>();
  final List<QrNodeAddress> dialled = [];
}

typedef _Wallet = ({
  int seed,
  TestChain chain,
  _RigNode node,
  QrWalletController c,
  QrWalletLedger payee,
  QrPayCode to,
  List<Map<String, Object?>> saves,
  _World world,
});

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);

  // A wallet with one coin of each of `coins`, all under an anchor at block 25; `pick` answers its draws.
  _Wallet wallet(List<BigInt> coins,
      {required int seed, Set<int> lose = const {}, Set<int> drops = const {}, int Function(int max)? pick, bool listing = false}) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee]);
    final node = listing ? _ListingNode(chain, lose: lose, drops: drops) : _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final world = _World();
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (s) async {
        world.saving += 1;
        if (world.gate case final gate?) await gate.future;
        saves.add(s);
      },
      pick: pick ?? (_) => 0,
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    return (seed: seed, chain: chain, node: node, c: c, payee: payee, to: qrMainPayCode(keysOf(seed + 1), addressIndex: 0), saves: saves, world: world);
  }

  // The wallet as its file has it: closed, and opened again on the same chain.
  QrWalletController reopen(_Wallet w, Map<String, Object?> file) {
    final open = qrOpenWallet(
      seed: Uint8List(32)..[0] = w.seed,
      network: testRegtest,
      saved: jsonDecode(jsonEncode(file)) as Map<String, dynamic>,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => w.node,
      save: (s) async => w.saves.add(s),
      hash: (_) => null,
      nowMs: () => testNow,
      prove: testProve,
    );
    expect(open.startedAgain, isNull, reason: 'control: the file was taken');
    addTearDown(open.controller.dispose);
    return open.controller;
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'done';
  }

  Future<String> pay(_Wallet w, String amount, {_Prove prove = testProve}) =>
      refusal(w.c.pay(to: w.to, amount: _she(amount), fee: testLevy, book: testBook, prove: prove));
  int lockOf(QrWalletController c) => c.sync.ledger.locks.live.single.position;
  Future<String> act(_Wallet w, String mode, {_Prove prove = testProve}) =>
      refusal(w.c.reserve(mode: mode, lock: lockOf(w.c), fee: testLevy, book: testBook, prove: prove));
  Future<int> vote(_Wallet w, {String choice = 'hold', _Prove prove = testProve}) =>
      w.c.vote(lock: lockOf(w.c), choice: choice, fee: testLevy, book: testBook, prove: prove);
  Future<String> claim(QrWalletController c, {_Prove prove = testProve}) => refusal(c.claim(fee: testLevy, book: testBook, prove: prove));

  // A prover that builds one proof and none after.
  _Prove oneProof() {
    var calls = 0;
    return (_) async {
      calls += 1;
      if (calls > 1) throw QrError('qr_prover_failed');
      return Uint8List(0);
    };
  }

  // Empty blocks up to `height`, and a round of `c` (the wallet's own controller) there.
  Future<void> at(_Wallet w, int height, {QrWalletController? c}) async {
    w.chain.empty(height);
    await (c ?? w.c).round();
    expect((c ?? w.c).sync.ledger.height, height, reason: 'control');
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 2000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: 'control: waited for');
  }

  // A wallet whose one lock of `unit` an anchor holds at block `height`; its next hand-in is number 1.
  Future<void> locked(_Wallet w, {int height = 50, int unit = 0}) async {
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: unit, fee: testLevy, book: testBook, prove: testProve)), 'done', reason: 'control');
    w.node.mine();
    await at(w, height);
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'control');
    expect(w.c.handedTxs, isEmpty, reason: 'control');
  }

  // Somebody else's credit of 1 SHE; `mark` tells one from another.
  Map<String, Object> foreign(int mark) => {'amount': testShe, 'commitment': Uint8List(48)..[0] = mark};

  // A credit of 1 SHE for the wallet, from a shares file it and the chain's maker read.
  Future<Map<String, Object>> ownCredit(_Wallet w) async {
    final file = testShares(keysOf(w.seed), 1, 0x66);
    await w.c.importMinedShares(file.text);
    w.chain.maker.importMinedShares(file.text);
    return {'amount': testShe, 'commitment': file.cms.single};
  }

  // Another branch of the chain from its block now on ([back]): what is kept for it here.
  List<QrLedgerSnapshot> mark(TestChain chain) => [for (final l in chain.ledgers) l.snapshot(light: true)];

  // The chain goes back to block `fork`, where `at` was kept.
  void back(TestChain chain, List<QrLedgerSnapshot> at, int fork) {
    for (final (i, l) in chain.ledgers.indexed) {
      l.restore(at[i]);
    }
    chain.blocks.removeRange(fork, chain.blocks.length);
  }

  final two = testShe * BigInt.two;
  final coin = _she('0.35');
  const built = 25;
  final last = _lastOf(built);
  final lockCoins = [_she('4'), two], voteCoins = [_she('8'), two, two];

  // Tap a control and wait until `done`, and for what it does to be over. A hand-in comes after a save of
  // the wallet file, so it is waited for with turns of real time.
  Future<void> tap(WidgetTester tester, String key, bool Function() done) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pump();
    await tester.tap(find.byKey(Key(key)));
    // What a tap starts runs on the test's own clock, which stands still inside runAsync: a wait of the
    // wallet ends only when the clock is moved on here.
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

  Future<void> pump(WidgetTester tester, Widget form) => tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: form))));

  Future<void> go(WidgetTester tester, _Wallet w, int height) async {
    await tester.runAsync(() => at(w, height));
    await tester.pump();
  }

  Future<void> sendForm(WidgetTester tester, _Wallet w, String amount, {required int asks}) async {
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), amount);
    await tester.pump();
    await tap(tester, 'flow-send', () => w.node.asked.length == asks);
  }

  String typed(WidgetTester tester, String key) => tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

  const full = QrSubmitAnswer(false, 'mempool_full');

  // ---- A. a closed wallet dials nothing (CA-R12-F1, PA-R12-1) ----

  group('CA-R12-F1 / PA-R12-1: a wallet closed while it dials', () {
    const own = QrNodeAddress('own', 30604, ownMachine: true);
    const a = QrNodeAddress('node-a.example', 30604), b = QrNodeAddress('node-b.example', 30604), other = QrNodeAddress('node-c.example', 30604);

    // A wallet over `net`, whose nodes all serve the one chain. The headers' work of a public node is
    // hashed, and found good. Each case closes it itself.
    ({QrWalletController c, _RigNode node}) over(_Net net, int seed) {
      final keys = keysOf(seed);
      final node = _RigNode(testChainWith(keys, [two, two]));
      final c = QrWalletController(
        sync: QrWalletSync(ledger: testLedger(keys), genesis: testRegtest.genesis, hash: (_) => Uint8List(32)..[31] = 1, nowMs: () => testNow),
        nodes: () => net.nodes,
        connect: (to) {
          net.dialled.add(to);
          return net.hangs ? net.late.future : Future<QrWalletSource>.value(node);
        },
        save: (_) async {},
      );
      return (c: c, node: node);
    }

    Future<void> close(_Net net, ({QrWalletController c, _RigNode node}) w) async {
      net.dialled.clear();
      w.c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(net.dialled, isEmpty);
    }

    test('the node it held: no other is dialled, and the link that opens late is hung up', () async {
      final net = _Net(const [a, b, other]);
      final w = over(net, 0x90);
      await w.c.round();
      expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
      final held = w.c.node!;
      net.hangs = true;
      net.dialled.clear();
      unawaited(w.c.resume());
      await until(() => net.dialled.isNotEmpty);
      expect(net.dialled, [held], reason: 'control');
      await close(net, w);
      w.node.closed.clear();
      net.late.complete(w.node);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(w.node.closed, contains('late'));
      expect(net.dialled, isEmpty);
    });

    test('its own node: no public one is dialled', () async {
      final net = _Net(const [own, a, b])..hangs = true;
      final w = over(net, 0x92);
      unawaited(w.c.round());
      await until(() => net.dialled.isNotEmpty);
      expect(net.dialled, const [own], reason: 'control');
      await close(net, w);
    });

    test('for a hand-in: no other node is dialled, and nothing is handed in', () async {
      final net = _Net(const [own, a, b]);
      final w = over(net, 0x94);
      await w.c.round();
      expect(w.c.node, own, reason: 'control');
      final gate = Completer<void>();
      var proofs = 0;
      final paying = refusal(w.c.pay(
          to: qrMainPayCode(keysOf(0x95), addressIndex: 0),
          amount: _she('0.5'),
          fee: testLevy,
          book: testBook,
          prove: (_) async {
            proofs += 1;
            await gate.future;
            return Uint8List(0);
          }));
      await until(() => proofs == 1);
      net.nodes = const [];
      await w.c.resume();
      expect(w.c.phase, QrWalletPhase.noNode, reason: 'control: the link is gone');
      net
        ..nodes = const [own, a, b]
        ..hangs = true
        ..dialled.clear();
      gate.complete();
      await until(() => net.dialled.isNotEmpty);
      expect(net.dialled, const [own], reason: 'control: the hand-in dials');
      await close(net, w);
      expect(await paying, isNot('done'));
      expect(w.node.asked, isEmpty);
    });
  });

  // ---- B. a node that has the first hand-in refuses the second (VS-R12-1) ----

  for (final (i, why) in const ['mempool_conflict', 'stem_conflict', 'replace_named', 'lock_spent', 'double_spend'].indexed) {
    test('VS-R12-1: a vote cast again that the node refuses with $why is with the node or in a block already: it and the lock\'s second vote stay queued', () async {
      final w = wallet(voteCoins, seed: 0x98 + 2 * i, lose: {1});
      await locked(w, unit: 1);
      w.node.answerOf = (n) => n == 2 ? QrSubmitAnswer(false, why) : null;
      expect(await vote(w), 0, reason: 'control: no answer came back');
      await w.c.round();
      expect(w.node.asked, hasLength(3), reason: 'control: it was cast again');
      expect(w.c.votesQueued, 2);
      expect(w.c.voteFaults, isEmpty);
      expect(w.c.handedTxs, hasLength(1), reason: 'the first hand-in is held');
      await w.c.round();
      expect(w.node.asked, hasLength(3), reason: 'it is with the node: not proved and handed in at every round');
      w.node.mine();
      await w.c.round();
      expect(w.c.sync.ledger.locks.live.single.cast, unorderedEquals([0, 2]), reason: 'the first hand-in landed');
      expect(w.c.votesQueued, 1);
      for (var n = 0; n < 40 && w.c.votesQueued > 0; n++) {
        w.chain.add();
        await w.c.round();
      }
      expect(w.node.asked, hasLength(4), reason: 'the second vote follows by itself');
      expect(w.c.voteFaults, isEmpty);
    });
  }

  test('VS-R12-1: a stake claim made again that the node refuses for the first one is held as with the node, and the page says why', () async {
    final w = wallet(lockCoins, seed: 0xa2, lose: {1});
    await locked(w, height: 72);
    expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
    w.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'stem_conflict') : null;
    final why = await act(w, 'claim');
    expect(why, 'qr_reserve_refused:stem_conflict', reason: 'control');
    expect(w.c.waitingTxs, hasLength(1));
    expect(w.c.locksFree, isEmpty);
    expect(qrVortexFaultLine(why), allOf(contains('already'), isNot(contains('stem_conflict'))));
    w.node.mine();
    await w.c.round();
    expect(w.c.handedTxs, isEmpty, reason: 'it landed');
    expect(w.c.waitingLost, 0);
  });

  // ---- C, D. what an earlier hand-in was, and its ballot tag (VS-R12-2, PA-R12-2) ----

  for (final (i, opened) in const [false, true].indexed) {
    test('VS-R12-2: when an earlier vote with another choice lands, the last one is said not to be cast${opened ? ', by a wallet opened again too' : ''}', () async {
      final w = wallet([_she('6'), two, two], seed: 0xa4 + 2 * i, lose: {1});
      await locked(w);
      expect(await vote(w, choice: 'up', prove: oneProof()), 0, reason: 'control');
      await w.c.round();
      expect(w.c.voteFaults, ['qr_vote_unanswered'], reason: 'control: up is given up');
      expect(await vote(w, choice: 'down'), 1, reason: 'control');
      await w.c.saveState();
      final c = opened ? reopen(w, w.saves.last) : w.c;
      w.node.handed.removeLast();
      w.node.mine();
      await c.round();
      expect(c.sync.ledger.locks.live.single.cast[0], 1, reason: 'control: up landed');
      expect(qrHoldLine(c), contains('was not cast'));
      expect(c.handedTxs, isEmpty);
      expect(c.waitingLost, 0, reason: 'nobody else spent the lock');
    });
  }

  testWidgets('VS-R12-2: and "Sent 1 vote." goes', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0xa8, lose: {1});
    await tester.runAsync(() async {
      await locked(w);
      expect(await vote(w, choice: 'up', prove: oneProof()), 0, reason: 'control');
      await w.c.round();
    });
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 3);
    expect(said(tester, 'reserve-vote-status'), contains('Sent 1 vote.'), reason: 'control: hold');
    await tester.runAsync(() async {
      w.node.handed.removeLast();
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(find.textContaining('Sent 1 vote.'), findsNothing);
    expect(find.textContaining('was not cast'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('PA-R12-2: a vote of a 5.17 SHE lock asked for again shows the ballot tag it showed first', () async {
    var first = 0;
    final w = wallet(voteCoins, seed: 0xaa, lose: {1}, drops: {1}, pick: (max) => max == 2 ? first : 0);
    await locked(w, unit: 1);
    await vote(w, prove: oneProof());
    await w.c.round();
    expect(w.c.voteFault, 'qr_vote_unanswered', reason: 'control');
    first = 1;
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    Uint8List part(int n, int from) => (w.node.asked[n]['core'] as Uint8List).sublist(from, from + 48);
    expect(part(2, 100), part(1, 100), reason: 'control: the same lock tag');
    expect(part(2, 292), part(1, 292));
    expect(w.c.votesQueued, 1, reason: 'the other tag follows');
  });

  // ---- E. a claim of mined credit over a change of branch (WH-R12-1) ----

  test('WH-R12-1: the shares of a claim stay held on a branch that has the root the claim names', () async {
    final w = wallet([two], seed: 0xac);
    await w.c.round();
    final credit = await ownCredit(w);
    final from = mark(w.chain);
    w.chain.add(credits: [credit]);
    await w.c.round();
    final root = w.c.sync.ledger.claimTree.root();
    expect(await claim(w.c), 'done', reason: 'control');
    back(w.chain, from, built);
    w.chain.add(credits: [credit], items: [testStrangerItem(built + 1)]);
    w.chain.empty(28);
    await w.c.round();
    expect(w.c.sync.ledger.height, 28, reason: 'control: over on the new branch');
    expect(w.c.sync.ledger.claimTree.root(), root, reason: 'control: which has that root');
    expect(w.c.claimNext, isEmpty);
    expect(w.c.claimableLeft, BigInt.zero);
    w.node.mine();
    await w.c.round();
    expect(w.c.claimable, BigInt.zero, reason: 'control: it landed there');
    expect(w.c.handedTxs, isEmpty);
    expect(w.c.waitingLost, 0);
  });

  test('WH-R12-1: a claim proved over a change of branch and then taken by the node has its record', () async {
    final w = wallet([two], seed: 0xae);
    await w.c.round();
    final credit = await ownCredit(w);
    final from = mark(w.chain);
    w.chain.add(credits: [credit]);
    await w.c.round();
    final gate = Completer<void>();
    var proofs = 0;
    final claiming = claim(w.c, prove: (_) async {
      proofs += 1;
      await gate.future;
      return Uint8List(0);
    });
    await until(() => proofs == 1);
    back(w.chain, from, built);
    w.chain.add(credits: [credit], items: [testStrangerItem(built + 1)]);
    w.chain.empty(28);
    await w.c.round();
    gate.complete();
    expect(await claiming, 'done', reason: 'control');
    expect(w.c.waitingTxs, hasLength(1));
    expect(w.c.claimNext, isEmpty);
  });

  // ---- F. a save that lands late (CA-R12-F2) ----

  test('CA-R12-F2: what changed while a slow save ran is saved again, though that save lands after its wait', () async {
    final w = wallet([two, two], seed: 0xb0, lose: {1});
    await w.c.round();
    final answer = w.node.slow[0] = Completer<void>();
    final first = pay(w, '0.5');
    await until(() => w.node.asked.length == 1);
    final gate = w.world.gate = Completer<void>();
    w.world.saving = 0;
    final second = pay(w, '0.5');
    await until(() => w.world.saving == 1);
    answer.complete();
    expect(await first, 'done', reason: 'control: the node took the first while that save ran');
    expect(await second, 'qr_wallet_timeout', reason: 'control');
    w.world.gate = null;
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await w.c.round();
    final handed = (w.saves.last['handed'] as List).cast<Map<String, Object?>>();
    expect(handed, hasLength(2), reason: 'control');
    expect(handed.first['waiting'], 1);
  });

  // ---- G. one true line (VS-R12-3, VS-R12-4, FUX-R12-1 to FUX-R12-6) ----

  test('VS-R12-3: in the last block of its ballot a vote with no answer may still land, and is not said not to be cast; the block after it is', () async {
    final w = wallet([_she('6'), two, two], seed: 0xb2, lose: {1}, drops: {1});
    await locked(w, height: 415);
    expect(await vote(w), 0, reason: 'control');
    await at(w, 420);
    expect(qrHoldLine(w.c), contains('may still land'));
    expect(w.c.voteFaults, ['qr_vote_unanswered']);
    await at(w, 421);
    expect(qrHoldLine(w.c), isNull);
    expect(w.c.voteFaults, ['qr_vote_ballot_closed']);
  });

  testWidgets('VS-R12-4 / FUX-R12-2: a stake claim asked for again that cannot be proved does not say that nothing was sent: the first may still land', (tester) async {
    final w = wallet(lockCoins, seed: 0xb4, lose: {1}, drops: {1});
    await tester.runAsync(() async {
      await locked(w, height: 72);
      expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
    });
    var proofs = 0;
    await pump(
        tester,
        QrVortexPanel(
            controller: w.c,
            book: testBook,
            prove: (_) async {
              proofs += 1;
              throw QrError('qr_prover_failed');
            }));
    await tap(tester, 'reserve-claim', () => proofs == 1);
    expect(said(tester, 'coin-hold'), allOf(contains('a stake claim'), contains('may still land')), reason: 'control');
    expect(said(tester, 'reserve-claim-status'), contains('could not be built'), reason: 'control');
    expect(find.textContaining('Nothing was sent'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R12-1: after the node refused a part of a split send, that part is said to be one that may still land', (tester) async {
    final w = wallet(List.filled(6, coin), seed: 0xb6);
    w.node.answerOf = (n) => n == 1 ? full : null;
    await tester.runAsync(() => w.c.round());
    await sendForm(tester, w, '2', asks: 2);
    expect(w.c.unansweredTxs, hasLength(1));
    expect(said(tester, 'coin-hold'), allOf(contains('a node refused'), contains('may still land')));
    expect(qrCoinFaultLine('qr_goal_partial:75000000000:qr_refused_held'), allOf(contains('A node refused the next part'), contains('Check History'), contains('may still land')));
    await tester.pumpWidget(const SizedBox());
  });

  for (final (i, kind) in const ['vote', 'claim'].indexed) {
    test('FUX-R12-3: while a $kind with no answer is made again, it is still said until when the first may land', () async {
      final w = wallet(lockCoins, seed: 0xb8 + 2 * i, lose: {1}, drops: {1});
      await locked(w, height: kind == 'claim' ? 72 : 50);
      final first = 'may still land until block ${_lastOf(kind == 'claim' ? 72 : 50)}';
      final lines = <String?>[];
      Future<Uint8List> prove(Map<String, Object?> inputs) async {
        lines.add(qrHoldLine(w.c));
        return Uint8List(0);
      }

      if (kind == 'vote') {
        expect(await vote(w, prove: prove), 0, reason: 'control');
        expect(qrHoldLine(w.c), contains(first), reason: 'control');
        await w.c.round();
      } else {
        expect(await act(w, kind, prove: prove), 'qr_wallet_timeout', reason: 'control');
        expect(qrHoldLine(w.c), contains(first), reason: 'control');
        expect(await act(w, kind, prove: prove), 'done', reason: 'control');
      }
      expect(lines, hasLength(2), reason: 'control');
      expect(lines.last, contains(first));
      expect(qrHoldLine(w.c), isNull, reason: 'the node has the second');
    });
  }

  test('FUX-R12-4: a merging step mined late names the block its coins can be spent in, not the next one', () async {
    final small = _she('0.3');
    final w = wallet([two, small, small, small, small], seed: 0xbc);
    await w.c.round();
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging', reason: 'control');
    expect(w.c.coinGoal?.steps, 2, reason: 'control');
    w.chain.empty(44);
    w.node.mine();
    for (final height in [45, 50, 55]) {
      await at(w, height);
      expect(w.c.coinStepLate, isFalse, reason: 'control');
      expect(w.c.coinGoal?.readyAt, isNull, reason: 'control');
      expect(qrCoinGoalLine(w.c), isNot(contains('in the next block')), reason: 'block $height');
      expect(qrCoinGoalLine(w.c), contains('from block 57'), reason: 'block $height');
    }
  });

  testWidgets('FUX-R12-5: a later claim of one tap with no answer is said once under Claim', (tester) async {
    final w = wallet([coin], seed: 0xbe, lose: {1});
    await tester.runAsync(() async {
      await w.c.round();
      final file = testShares(keysOf(w.seed), 30, 0x62);
      await w.c.importMinedShares(file.text);
      w.chain.add(credits: [
        for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
      ]);
      await w.c.round();
    });
    await pump(tester, QrClaimPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'qr-flux-claim', () => w.node.asked.length == 2);
    final line = said(tester, 'qr-flux-claim-status')!;
    expect('may still land'.allMatches(line), hasLength(1), reason: line);
    expect(line, contains('Claimed'), reason: 'the first is with the node');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R12-6: after a split send of which a part went, the form is left with what was not handed in, never with the part a node refused', (tester) async {
    final w = wallet(List.filled(10, coin), seed: 0xc0);
    w.node.answerOf = (n) => n == 1 ? full : null;
    await tester.runAsync(() => w.c.round());
    await sendForm(tester, w, '2', asks: 2);
    expect(said(tester, 'flow-send-result'), contains('went to the node'), reason: 'control');
    expect(w.c.handedTxs, hasLength(2));
    final rest = two - w.c.handedTxs.fold(BigInt.zero, (s, t) => s + t.amount);
    expect(qrParseShe(typed(tester, 'flow-amount')), rest);
    expect(said(tester, 'flow-send-result'), contains('${sheText(rest)} SHE'), reason: 'the line says what the form now holds');
    await tap(tester, 'flow-send', () => w.node.asked.length > 2);
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    expect(testHeld(w.payee) + w.c.unansweredTxs.single.amount, two);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R12-6: and so when the node did not answer for a part: the form holds only what was surely not sent', (tester) async {
    final w = wallet(List.filled(6, coin), seed: 0xc2, lose: {1});
    await tester.runAsync(() => w.c.round());
    await sendForm(tester, w, '2', asks: 2);
    final went = w.c.handedTxs.fold(BigInt.zero, (s, t) => s + t.amount);
    expect(w.c.handedTxs, hasLength(2), reason: 'control');
    expect(went, lessThan(two), reason: 'control: a third part was not handed in');
    expect(qrParseShe(typed(tester, 'flow-amount')), two - went);
    await tester.pumpWidget(const SizedBox());
  });

  // ---- rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when a hold's `withdrawIn` ends nothing (QrWalletLedger.lastMinable without that arm), when
    // QrLockBook.lastBlockOf is one block off, or when a withdrawal's hold does not name its epoch
    // (spendHold).
    test('CA-R12-F3 (a) / WH-R12-4 / VS-R12-5: a withdrawal is held up to the last block of the epoch it names, and free the block after', () async {
      final w = wallet(lockCoins, seed: 0xd0);
      await locked(w, height: 470);
      expect(await act(w, 'claim'), 'done', reason: 'control');
      w.node.handed.clear();
      await w.c.saveState();
      final file = jsonDecode(jsonEncode(w.saves.last)) as Map<String, Object?>;
      // A withdrawal's record as the wallet file has it.
      final record = (file['handed'] as List).last as Map<String, Object?>;
      record
        ..['kind'] = 'withdraw'
        ..remove('waiting');
      (record['hold'] as Map<String, Object?>)['withdrawIn'] = 0;
      final c = reopen(w, testSealed(file));
      await at(w, 478, c: c);
      final ledger = c.sync.ledger;
      expect(ledger.lastMinable(const QrAnchorHold(at: 478, anchor: 464, withdrawIn: 0)), (block: 480, settled: true));
      expect(ledger.spendHold(mode: 'withdraw').withdrawIn, ledger.locks.nextEpoch);
      await at(w, 480, c: c);
      expect(c.handedTxs, hasLength(1));
      await at(w, 481, c: c);
      expect(c.handedTxs, isEmpty);
      expect(qrHoldLine(c), allOf(contains('a withdrawal'), contains('was not made')));
    });

    // Fails when _look does not look at the lock of a record.
    test('CA-R12-F3 (b): a stake claim whose lock another transaction spent is over at once', () async {
      final w = wallet(lockCoins, seed: 0xd2, lose: {1}, drops: {1});
      await locked(w, height: 72);
      expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
      // The same seed on another device.
      final other = qrBuildReserve(ledger: w.chain.maker, mode: 'claim', lock: lockOf(w.c), fee: testLevy, book: testBook);
      w.chain.add(items: [other.wireItem(Uint8List(0))]);
      await w.c.round();
      expect(w.c.handedTxs, isEmpty);
      expect(w.c.waitingLost, 1);
    });

    // Fails when _look does not look at the shares of a record.
    test('CA-R12-F3 (b): a claim of mined credit whose shares another claim took is over at once', () async {
      final w = wallet([two], seed: 0xd4, lose: {0}, drops: {0});
      await w.c.round();
      w.chain.add(credits: [await ownCredit(w)]);
      await w.c.round();
      expect(await claim(w.c), 'qr_wallet_timeout', reason: 'control');
      w.chain.add(items: [qrBuildClaim(ledger: w.chain.maker, fee: testLevy, book: testBook).wireItem(Uint8List(0))]);
      await w.c.round();
      expect(w.c.handedTxs, isEmpty);
      expect(w.c.waitingLost, 1);
    });

    // Fails when _askWaiting names only the last hand-in of an action as the wallet's own (without
    // _trace.also). Looked at once the second is in a block: until then the lock they both spend tells it.
    test('CA-R12-F3 (c): the first hand-in of a stake claim, still listed by a node once the second landed, is no payment in', () async {
      final w = wallet(lockCoins, seed: 0xd6, lose: {1}, listing: true);
      await locked(w, height: 72);
      expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
      expect(await act(w, 'claim'), 'done', reason: 'control');
      final first = w.node.handed.removeAt(0);
      w.node.mine();
      (w.node as _ListingNode).open.add(first);
      await w.c.round();
      expect(w.c.handedTxs, isEmpty, reason: 'control: the second landed');
      expect(w.c.incoming.opened, greaterThan(0), reason: 'control: the first was read from what waits');
      expect(w.c.incomingWaiting, isEmpty);
    });

    // Fails when a claim is held for 73 blocks past its own block while the claim tree stands still
    // (_lastUnderAnchors, `changed == null ? anchor`).
    test('WH-R12-2: with no credit at all the shares of a claim are held past 73 blocks, and up to 73 past the last block with its claim tree', () async {
      final w = wallet([two], seed: 0xd8);
      await w.c.round();
      w.chain.add(credits: [await ownCredit(w)]);
      await w.c.round();
      final made = w.chain.height;
      expect(await claim(w.c), 'done', reason: 'control');
      w.node.handed.clear();
      final late = made + qrAnchorMaxDepth + 1;
      await at(w, late);
      expect(w.c.claimableLeft, BigInt.zero);
      w.chain.add(credits: [foreign(0xee)]);
      await at(w, late + qrAnchorMaxDepth);
      expect(w.c.claimableLeft, BigInt.zero);
      await at(w, late + qrAnchorMaxDepth + 1);
      expect(w.c.claimableLeft, testShe);
    });

    // Fails when the record of an action made again has only its own note (reserve, `notes: [cm]`).
    test('WH-R12-3: when the first of two hand-ins of a stake claim lands, it was made: nothing is lost and nothing is said', () async {
      final w = wallet(lockCoins, seed: 0xda, lose: {1});
      await locked(w, height: 72);
      expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
      expect(await act(w, 'claim'), 'done', reason: 'control');
      w.node.handed.removeLast();
      w.node.mine();
      await w.c.round();
      expect(w.c.waitingLost, 0);
      expect(w.c.handedTxs, isEmpty);
      expect(qrHoldLine(w.c), isNull);
    });

    // Fails when a claim's record goes by the height it was built at only (_look without its look at the
    // root of the claim tree): the shares would be held for 73 blocks of a claim no block can take.
    test('WH-R12-1: on a branch with another claim tree the shares are free at once, also while the claim is proved', () async {
      for (final (i, proving) in const [false, true].indexed) {
        final w = wallet([two], seed: 0xdc + 2 * i);
        await w.c.round();
        final credit = await ownCredit(w);
        final from = mark(w.chain);
        w.chain.add(credits: [credit, foreign(0xe1)]);
        await w.c.round();
        final mine = w.c.claimNext;
        expect(mine, hasLength(1), reason: 'control: the one share of this wallet, at its place among the credits');
        final gate = Completer<void>();
        final claiming = claim(w.c, prove: (_) async {
          if (proving) await gate.future;
          return Uint8List(0);
        });
        if (!proving) expect(await claiming, 'done', reason: 'control');
        expect(w.c.claimNext, isEmpty, reason: 'control');
        back(w.chain, from, built);
        w.chain.add(credits: [credit, foreign(0xe2)]);
        w.chain.empty(28);
        await w.c.round();
        expect(w.c.claimNext, mine, reason: proving ? 'proving' : 'handed in');
        gate.complete();
        await claiming;
        // The wallet closed and opened again knows it too (fails when the root is left out of the file).
        await w.c.saveState();
        final c = reopen(w, w.saves.last);
        await at(w, 28, c: c);
        expect(c.claimNext, mine, reason: 'opened again');
      }
    });

    // Fails when a vote with no answer is judged by its ballot alone (_judgeLostVotes, `_ballotClosed`
    // with no look at its hold): in the pause no ballot is open.
    test('VS-R12-5: a vote with no answer for the next epoch is not said not to be cast in the pause before that epoch begins', () async {
      final w = wallet([_she('6'), two, two], seed: 0xe0, lose: {1}, drops: {1});
      await locked(w, height: 466);
      expect(await vote(w), 0, reason: 'control');
      await at(w, 485);
      expect(w.c.sync.ledger.locks.voteEpoch, isNull, reason: 'control: the epoch waits for its first lock');
      expect(w.c.voteFaults, ['qr_vote_unanswered']);
    });

    // Fails when QrClaimPanel does not let its line go (_changed without its look at QrLineTxs.over).
    testWidgets('FUX-R12-7 (1): the Claim line ends once the claim with no answer is in a block', (tester) async {
      final w = wallet([two], seed: 0xe2, lose: {0});
      await tester.runAsync(() async {
        await w.c.round();
        w.chain.add(credits: [await ownCredit(w)]);
        await w.c.round();
      });
      await pump(tester, QrClaimPanel(controller: w.c, book: testBook, prove: testProve));
      await tap(tester, 'qr-flux-claim', () => w.node.asked.isNotEmpty);
      expect(said(tester, 'qr-flux-claim-status'), contains('may still land'), reason: 'control');
      await tester.runAsync(() async {
        w.node.mine();
        await w.c.round();
      });
      await tester.pump();
      expect(said(tester, 'qr-flux-claim-status'), isNot(contains('may still land')));
      await tester.pumpWidget(const SizedBox());
    });

    // Fail when the Vortex page keeps the line of a stake claim (_lineOver(_claimTxs) in _changed) or of a
    // press of Vote (_votedLine without QrLineTxs.notGone) that did not go.
    for (final (i, kind) in const ['claim', 'vote'].indexed) {
      testWidgets('FUX-R12-7 (${i + 2}): "Sent 1 ..." of a $kind goes once no block can hold it', (tester) async {
        final w = wallet(lockCoins, seed: 0xe4 + 2 * i);
        final height = kind == 'claim' ? 72 : 50;
        await tester.runAsync(() => locked(w, height: height));
        await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
        await tap(tester, kind == 'claim' ? 'reserve-claim' : 'reserve-vote-submit', () => w.node.asked.length == 2);
        expect(find.textContaining('Sent 1 '), findsOneWidget, reason: 'control');
        w.node.handed.clear();
        await go(tester, w, _lastOf(height) + 1);
        expect(said(tester, 'coin-hold'), contains(kind == 'claim' ? 'was not made' : 'was not cast'), reason: 'control');
        expect(find.textContaining('Sent 1 '), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }

    // Fails when the line of a send cut short names another amount than what went and what did not
    // (_cutSendLine), or does not follow what becomes of the part that went.
    testWidgets('FUX-R12-7 (4): the line of a send cut short names what waits for a block and what was not sent, exactly', (tester) async {
      final w = wallet(List.filled(6, coin), seed: 0xe8);
      w.node.answerOf = (n) => n == 1 ? full : null;
      await tester.runAsync(() => w.c.round());
      await sendForm(tester, w, '2', asks: 2);
      final went = w.c.handedTxs.first.amount, no = w.c.handedTxs.last;
      expect(
          said(tester, 'coin-hold'),
          allOf(startsWith('Of your send of 2 SHE, ${sheText(went)} SHE waits for a block; a node refused ${sheText(no.amount)} SHE (mempool_full), which may still land until block ${w.c.lastBlockOf(no).block}'),
              contains('${sheText(two - went - no.amount)} SHE was not sent')));
      w.node.handed.clear();
      await go(tester, w, last + 1);
      expect(said(tester, 'coin-hold'), 'No block took any of your send of 2 SHE, and none can any more: it was not sent. Its coins are free again.');
      await tester.pumpWidget(const SizedBox());
    });
  });
}
