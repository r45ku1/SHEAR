// Round 15 of the review lanes on what the wallet holds for a transaction it built (22 Dec 2026), after
// qr_hold_r14_test.dart, whose rig this is: the node put aside for a fault, the wait for a busy node, the
// ballot tag shown beside a lock and what it costs, and what is promised near the end of a ballot.
//
// The cases of the group `guards` hold a rule no test held, and name the change they fail on.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show QrPrivateCodes, qrMainPayCode;
import 'package:shear_wallet/qr/qr_reserve_build.dart' show qrReserveChoices;
import 'package:shear_wallet/qr/qr_send_panel.dart' show kQrSendLevy, qrParseShe;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer, QrWalletBlock, QrWalletSource;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrWalletLedger, qrAnchorMaxDepth, qrNewestAnchor;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress, QrWalletSync;
import 'package:shear_wallet/shear_units.dart' show sheText;

import 'support/qr_test_chain.dart';

BigInt _she(String text) => qrParseShe(text)!;

/// The last block that can hold a send, a lock, a merge or a Reserve action built at the height `built`,
/// by its anchor.
int _lastOf(int built) => qrNewestAnchor(built + 1)! + qrAnchorMaxDepth;

typedef _Prove = Future<Uint8List> Function(Map<String, Object?> inputs);

/// A stand-in node. The answers to its hand-ins numbered in [lose] (from 0) never get back; it has
/// those transactions all the same, but for the ones numbered in [drops].
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.lose = const {}, this.drops = const {}});
  final Set<int> lose;
  final Set<int> drops;

  /// How each link the wallet closed was closed, in order.
  final List<String> closed = [];

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final n = asked.length;
    if (!lose.contains(n)) return super.submit(item);
    answerOf?.call(n);
    asked.add(item);
    if (!drops.contains(n)) handed.add(item);
    throw QrError('qr_wallet_timeout');
  }

  @override
  void close([String reason = 'done']) => closed.add(reason);
}

/// What the wallet of a case stands on: no node can be dialled while it is [offline].
class _World {
  bool offline = false;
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

/// A public node, one of those a wallet of [public] may dial: each read fails with [fault] while it is set.
class _PublicNode extends _RigNode {
  _PublicNode(super.chain);
  Object? fault;

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (fault case final e?) throw e;
    return super.scan(from);
  }
}

/// A wallet as the app holds it, over public nodes: which are listed, which do not answer a dial, how long a
/// link takes to open (null: it never does), and every dial.
class _Public {
  _Public(this.chain, this.nodes) : _at = {for (final n in nodes) n: _PublicNode(chain)};
  final TestChain chain;
  final List<QrNodeAddress> nodes;
  final Map<QrNodeAddress, _PublicNode> _at;
  final Set<QrNodeAddress> down = {};
  final List<QrNodeAddress> dials = [];
  Duration? delay = Duration.zero;
  late final QrWalletController c;

  _PublicNode node(QrNodeAddress a) => _at.putIfAbsent(a, () => _PublicNode(chain));

  Future<QrWalletSource> connect(QrNodeAddress a) async {
    dials.add(a);
    final wait = delay;
    if (wait == null) return Completer<QrWalletSource>().future;
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    if (down.contains(a)) throw const SocketException('no route');
    return node(a);
  }
}

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);

  // A wallet with one coin of each of `coins`, all under an anchor at block 25; `pick` answers its draws.
  _Wallet wallet(List<BigInt> coins,
      {required int seed, Set<int> lose = const {}, Set<int> drops = const {}, int Function(int max)? pick}) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee]);
    final node = _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final world = _World();
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => world.offline ? throw const SocketException('no network') : node,
      save: (s) async {
        saves.add(s);
      },
      pick: pick ?? (_) => 0,
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    return (seed: seed, chain: chain, node: node, c: c, payee: payee, to: qrMainPayCode(keysOf(seed + 1), addressIndex: 0), saves: saves, world: world);
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'done';
  }

  int lockOf(QrWalletController c) => c.sync.ledger.locks.live.single.position;
  Future<String> act(_Wallet w, String mode, {_Prove prove = testProve}) =>
      refusal(w.c.reserve(mode: mode, lock: lockOf(w.c), fee: testLevy, book: testBook, prove: prove));
  Future<int> vote(_Wallet w, {String choice = 'hold', _Prove prove = testProve}) =>
      w.c.vote(lock: lockOf(w.c), choice: choice, fee: testLevy, book: testBook, prove: prove);

  // Empty blocks up to `height`, and a round of `c` (the wallet's own controller) there.
  Future<void> at(_Wallet w, int height, {QrWalletController? c}) async {
    w.chain.empty(height);
    await (c ?? w.c).round();
    expect((c ?? w.c).sync.ledger.height, height, reason: 'control');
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

  final two = testShe * BigInt.two;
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

  const full = QrSubmitAnswer(false, 'mempool_full'), conflict = QrSubmitAnswer(false, 'stem_conflict');

  // A prover that builds `n` proofs and none after.
  _Prove proofs(int n) {
    var calls = 0;
    return (_) async {
      calls += 1;
      if (calls > n) throw QrError('qr_prover_failed');
      return Uint8List(0);
    };
  }

  List<int> castOf(QrWalletController c) => c.sync.ledger.locks.live.single.cast;

  // Block after block, each with all the node has, and a round of `c` at each, until `done`.
  Future<void> mineUntil(_Wallet w, bool Function() done, {QrWalletController? c}) async {
    for (var i = 0; i < 100 && !done(); i++) {
      w.node.mine();
      await (c ?? w.c).round();
    }
    expect(done(), isTrue, reason: 'control: waited for');
  }

  // 48 bytes of the core of the hand-in `n`: the lock's tag is at 100, the ballot tag at 292.
  Uint8List part(_Wallet w, int n, int from) => (w.node.asked[n]['core'] as Uint8List).sublist(from, from + 48);
  void sameTags(_Wallet w, int n, int m) {
    expect(part(w, n, 100), part(w, m, 100), reason: 'control: the same lock tag');
    expect(part(w, n, 292), part(w, m, 292));
  }

  // The network goes, and the app comes back to the front: the wallet is off the tip.
  Future<void> offline(_Wallet w) async {
    w.world.offline = true;
    await w.c.resume();
    expect(w.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
  }

  bool pressable(WidgetTester tester, String key) => tester.widget<FilledButton>(find.byKey(Key(key))).onPressed != null;

  // A wallet of one coin of 1 SHE over the public nodes `nodes`. Its hash meets any work: the chain here made none.
  _Public public(int seed, List<QrNodeAddress> nodes) {
    final keys = keysOf(seed);
    final w = _Public(testChainWith(keys, [testShe]), List.of(nodes));
    w.c = QrWalletController(
      sync: QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook),
          genesis: testRegtest.genesis,
          hash: (_) => Uint8List(32)..[31] = 1,
          nowMs: () => testNow),
      nodes: () => w.nodes,
      connect: w.connect,
      save: (_) async {},
      hold: true,
    );
    return w;
  }

  // ---- B. the node put aside for a fault (CA-R15-F2, FUX-R15-4) ----

  const a = QrNodeAddress('shear.digital', 443), b = QrNodeAddress('second.example', 443);

  test('CA-R15-F2 / FUX-R15-4: the only node, put aside for one fault, is asked again by the next round; it is never said that no node answers', () async {
    final w = public(0x10, [a]);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    w.chain.empty(w.chain.height + 1);
    w.node(a).fault = QrError('scan_header');
    final before = w.dials.length;
    await w.c.round();
    expect(w.c.lastFault, isNotNull, reason: 'control: it was put aside');
    expect(w.dials, hasLength(before), reason: 'control: not dialled twice in one round');
    expect(w.c.phase, QrWalletPhase.syncing);
    expect(qrSpendableFigure(w.c), kQrSpendableSyncing);
    w.node(a).fault = null;
    await w.c.round();
    expect(w.dials, hasLength(before + 1));
    expect(w.c.phase, QrWalletPhase.atTip);
    // And once it does not answer, that is said.
    w.down.add(a);
    await w.c.resume();
    for (var i = 0; i < 3 && w.c.phase != QrWalletPhase.noNode; i++) {
      await w.c.round();
    }
    expect(w.c.phase, QrWalletPhase.noNode);
  });

  test('CA-R15-F2: a node put aside is passed over while another one answers, and dialled when that one is gone', () async {
    final w = public(0x12, [a, b]);
    await w.c.round();
    expect(w.c.node, a, reason: 'control');
    w.chain.empty(w.chain.height + 1);
    w.node(a).fault = QrError('scan_header');
    await w.c.round();
    expect(w.c.node, b, reason: 'control');
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    w.node(a).fault = null;
    w.dials.clear();
    w.chain.empty(w.chain.height + 1);
    await w.c.round();
    expect(w.dials, isEmpty);
    // The second one's link drops, and it is not there any more.
    w.node(b).fault = const SocketException('reset');
    w.down.add(b);
    w.chain.empty(w.chain.height + 1);
    await w.c.round();
    expect(w.dials, containsAllInOrder([b, a]));
    expect(w.c.node, a);
    expect(w.c.phase, QrWalletPhase.atTip);
  });

  test('CA-R15-F2: with every node aside, the one put aside longest ago is dialled', () async {
    final w = public(0x14, [a, b]);
    await w.c.round();
    expect(w.c.node, a, reason: 'control');
    w.chain.empty(w.chain.height + 1);
    w.node(a).fault = QrError('scan_header');
    w.node(b).fault = QrError('scan_header');
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'both answered');
    w.node(a).fault = null;
    w.node(b).fault = null;
    w.dials.clear();
    await w.c.round();
    expect(w.dials, [a]);
    expect(w.c.phase, QrWalletPhase.atTip);
  });

  // ---- I. a node that is busy when it is dialled (Owner decision, 22 Dec 2026) ----

  testWidgets('a node that takes 12 s to open its link is reached; until then the wallet is not connected and shows no figure', (tester) async {
    final w = public(0x16, [a]);
    w.delay = const Duration(seconds: 12);
    unawaited(w.c.round());
    await tester.pump(const Duration(seconds: 11));
    expect(w.dials, hasLength(1));
    expect(qrLinkWord(w.c.phase), 'not connected');
    expect(w.c.spendable, isNull);
    expect(qrSpendableFigure(w.c), isNot(contains('SHE')));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.dials, hasLength(1));
    w.c.dispose();
  });

  testWidgets('a node that never opens its link: the wallet says that no node answers, within a minute', (tester) async {
    final w = public(0x18, [a]);
    w.delay = null;
    unawaited(w.c.round());
    var waited = 0;
    for (; waited < 60 && w.c.phase != QrWalletPhase.noNode; waited++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(w.c.phase, QrWalletPhase.noNode);
    expect(waited, greaterThan(12), reason: 'control: it was given its time');
    expect(qrSpendableFigure(w.c), kQrSpendableNoNode);
    w.c.dispose();
  });

  testWidgets('closing the wallet ends the wait for a busy node at once, and its link is hung up when it opens', (tester) async {
    final w = public(0x1a, [a]);
    w.delay = const Duration(seconds: 12);
    var over = false;
    unawaited(w.c.round().whenComplete(() => over = true));
    await tester.pump(const Duration(seconds: 1));
    expect(over, isFalse, reason: 'control');
    w.c.dispose();
    await tester.pump();
    expect(over, isTrue);
    await tester.pump(const Duration(seconds: 12));
    expect(w.node(a).closed, isNotEmpty);
    expect(w.dials, hasLength(1));
  });

  testWidgets('choosing another node ends the wait for a busy one at once, and the chosen one is followed', (tester) async {
    final w = public(0x1c, [a]);
    w.delay = null;
    unawaited(w.c.round());
    await tester.pump(const Duration(seconds: 1));
    expect(w.dials, [a], reason: 'control');
    w.nodes.insert(0, b);
    w.delay = Duration.zero;
    w.c.dialAnew(b);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(w.dials, [a, b]);
    expect(w.c.node, b);
    expect(w.c.phase, QrWalletPhase.atTip);
    w.c.dispose();
  });

  testWidgets('a payment that waits for a busy node\'s link is handed in once', (tester) async {
    final w = public(0x1e, [a]);
    unawaited(w.c.round());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    final proof = Completer<Uint8List>();
    var sent = false;
    unawaited(w.c
        .send(to: qrMainPayCode(keysOf(0x1f), addressIndex: 0), amount: _she('0.5'), fee: testLevy, book: testBook, prove: (_) => proof.future)
        .then((_) => sent = true));
    await tester.pump(const Duration(milliseconds: 100));
    // The front again: the link is hung up, and the node takes its time to open a new one.
    w.delay = const Duration(seconds: 12);
    unawaited(w.c.resume());
    await tester.pump(const Duration(milliseconds: 100));
    proof.complete(Uint8List(0));
    await tester.pump(const Duration(seconds: 11));
    expect(w.node(a).asked, isEmpty, reason: 'control: the link is not open yet');
    for (var i = 0; i < 10 && !sent; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(sent, isTrue);
    await tester.pump(const Duration(seconds: 30));
    expect(w.node(a).asked, hasLength(1));
    w.c.dispose();
  });

  // ---- C. the ballot tag shown with a lock, when only the other one is owed (PA-R15-1) ----

  // A lock of 5.17 SHE that shows `choice` under one tag, and beside its new leaf that same tag again, with
  // another choice the node refused: hand-in 2.
  Future<void> shownAgain(_Wallet w, String choice, String other) async {
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 2 ? full : null;
    expect(await vote(w, choice: choice), 1, reason: 'control');
    final byte = qrReserveChoices.indexOf(choice);
    await mineUntil(w, () => castOf(w.c).contains(byte));
    await vote(w, choice: other, prove: proofs(1));
    await mineUntil(w, () => w.node.asked.length == 3);
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    for (var i = 0; i < 100 && w.c.handedTxs.isNotEmpty; i++) {
      await at(w, w.chain.height + 1);
    }
    expect(w.c.handedTxs, isEmpty, reason: 'control: it can land no more');
    expect(w.node.asked, hasLength(3), reason: 'control');
    expect(castOf(w.c), unorderedEquals([0, byte]), reason: 'control');
  }

  test('PA-R15-1: a lock shown with one tag is shown with that one again, also when only the other is owed: that one follows from the new leaf', () async {
    final w = wallet(voteCoins, seed: 0x30);
    await shownAgain(w, 'up', 'hold');
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    sameTags(w, 3, 2);
    expect(w.c.votesQueued, 1);
    await mineUntil(w, () => castOf(w.c).every((x) => x == 1));
    expect(w.node.asked, hasLength(5));
    expect(part(w, 4, 100), isNot(part(w, 3, 100)), reason: 'another leaf');
    expect(part(w, 4, 292), isNot(part(w, 3, 292)), reason: 'the other tag');
    expect(w.c.voteFaults, isEmpty);
  });

  testWidgets('PA-R15-1: the page says before the press what both votes cost', (tester) async {
    final w = wallet(voteCoins, seed: 0x32);
    await tester.runAsync(() => shownAgain(w, 'hold', 'up'));
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'reserve-vote-status'), contains('2 votes can be cast'));
    expect(said(tester, 'reserve-vote-levy'), contains('${sheText(kQrSendLevy * BigInt.two)} SHE'));
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 4);
    await tester.runAsync(() => mineUntil(w, () => castOf(w.c).every((x) => x == 2)));
    expect(w.node.asked, hasLength(5), reason: 'two votes, as said');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('PA-R15-1: with Spendable short of both, the page says so and no levy is spent on the first alone', (tester) async {
    // After the lock and its first vote: more than one levy, less than two.
    final w = wallet([_she('5.17') + testLevy + BigInt.from(2500)], seed: 0x34);
    await tester.runAsync(() => shownAgain(w, 'hold', 'up'));
    expect(w.c.spendable, allOf(greaterThanOrEqualTo(kQrSendLevy), lessThan(kQrSendLevy * BigInt.two)), reason: 'control');
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'reserve-vote-levy'), contains('Spendable does not cover'));
    await tap(tester, 'reserve-vote-submit', () => w.c.votesQueued == 2);
    await tester.runAsync(() => at(w, w.chain.height + 1));
    expect(w.node.asked, hasLength(3));
    await tester.pumpWidget(const SizedBox());
  });

  // ---- G. what is promised of a later cast (VS-R15-2, VS-R15-4, FUX-R15-1 to 3) ----

  testWidgets('VS-R15-2 / FUX-R15-3: once Vote is pressed to keep the choice shown, the earlier vote is no fault to press Vote for', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0x40, lose: {2}, drops: {2});
    await tester.runAsync(() async {
      await locked(w);
      expect(await vote(w), 1, reason: 'control');
      w.node.mine();
      await at(w, w.chain.height + 17);
      expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control: no answer');
      await w.c.round();
    });
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'reserve-vote-fault'), contains('press Vote again'), reason: 'control');
    await tap(tester, 'reserve-vote-submit', () => (said(tester, 'reserve-vote-status') ?? '').contains('casts your choice again'));
    expect(pressable(tester, 'reserve-vote-submit'), isFalse, reason: 'control');
    expect(said(tester, 'reserve-vote-fault'), isNull);
    expect(qrHoldLine(w.c), contains('may still land'), reason: 'that it may land is still said');
    await tester.pumpWidget(const SizedBox());
  });

  test('VS-R15-4: near the ballot\'s end no cast is promised for after the earlier vote lands: the ballot then shows that one\'s choice', () async {
    final w = wallet(voteCoins, seed: 0x42, lose: {1});
    await locked(w, height: 352, unit: 1);
    w.node.answerOf = (n) => n == 2 ? conflict : null;
    expect(await vote(w), 0, reason: 'control');
    await w.c.round();
    expect(qrVotesBehind(w.c)!.line, contains('once that one is in a block, or can land no more'), reason: 'control: there is time');
    await at(w, 411);
    expect(w.c.lastBlockOf(w.c.waitingTxs.single).block, _lastOf(352), reason: 'control');
    expect(w.c.votesQueued, greaterThan(0), reason: 'control');
    expect(qrVotesBehind(w.c)!.line, allOf(contains('while this ballot takes votes'), contains('the ballot shows its choice'), isNot(contains('once that one is in a block'))));
    w.node.mine();
    await w.c.round();
    await at(w, 421);
    expect(w.c.voteFaults, ['qr_vote_ballot_closed'], reason: 'control: the rest was not cast');
  });

  testWidgets('FUX-R15-1: nor is it when the choice the chain shows is only to be kept', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0x44, lose: {2}, drops: {2});
    await tester.runAsync(() async {
      await locked(w, height: 380);
      expect(await vote(w), 1, reason: 'control');
      w.node.mine();
      await at(w, 410);
      expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control: no answer');
      await w.c.round();
    });
    expect(w.c.votesQueued, 0, reason: 'control');
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'reserve-vote-status'),
        allOf(contains('The chain shows this choice'), contains('the ballot shows its choice'), isNot(contains('casts yours again')), isNot(contains('casts your choice again'))));
    await tap(tester, 'reserve-vote-submit', () => !pressable(tester, 'reserve-vote-submit'));
    expect(said(tester, 'reserve-vote-status'),
        allOf(contains('The chain shows this choice'), contains('the ballot shows its choice'), isNot(contains('casts your choice again'))));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R15-2: away from the tip no later cast is promised, and no block or minutes are named', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0x46, lose: {1}, drops: {1});
    await tester.runAsync(() async {
      await locked(w, height: 380);
      expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control');
      await w.c.round();
    });
    w.node.answerOf = (n) => n == 2 ? conflict : null;
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 3);
    expect(said(tester, 'reserve-vote-status'), contains('not cast in this ballot'), reason: 'control');
    await tester.runAsync(() => offline(w));
    await tester.pump();
    expect(said(tester, 'reserve-vote-status'),
        allOf(contains('already has an earlier vote'), isNot(contains('can land no more')), isNot(contains('by itself')), isNot(contains(' block ')), isNot(contains('minutes'))));
    await tester.pumpWidget(const SizedBox());
  });

  // ---- rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when a line ends only by the lock the refusal named (QrLineTxs.over without its `_named` part):
    // the claim the button built came 8 blocks after the first, so by its anchor the line would stay longer.
    testWidgets('VS-R15-3: that a block is waited for goes once neither stake claim can land any more', (tester) async {
      final w = wallet(lockCoins, seed: 0x50, lose: {1}, drops: {1});
      await tester.runAsync(() async {
        await locked(w, height: 72);
        expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
        await at(w, 80);
      });
      expect(_lastOf(80), greaterThan(_lastOf(72)), reason: 'control');
      await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
      w.node.answerOf = (n) => n == 2 ? conflict : null;
      await tap(tester, 'reserve-claim', () => w.node.asked.length == 3);
      expect(said(tester, 'reserve-claim-status'), contains('Wait until its block'), reason: 'control');
      await tester.runAsync(() => at(w, _lastOf(80)));
      await tester.pump();
      expect(said(tester, 'reserve-claim-status'), contains('Wait until its block'), reason: 'the one refused may land still');
      await tester.runAsync(() => at(w, _lastOf(80) + 1));
      await tester.pump();
      expect(said(tester, 'reserve-claim-status'), isNot(contains('Wait until its block')));
      await tester.pumpWidget(const SizedBox());
    });
  });
}
