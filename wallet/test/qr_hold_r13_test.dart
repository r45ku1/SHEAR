// Round 13 of the review lanes on what the wallet holds for a transaction it built (22 Dec 2026), after
// qr_hold_r12_test.dart, whose rig this is: the shares of a claim on a branch with another claim tree, the
// two ballot tags of a lock of 5.17 SHE, the user's last choice, and what the pages say of an earlier vote.
//
// Every case here builds with the code as the lanes read it, so each one that fails there fails on what the
// wallet does, not on a name it lacks. The cases of the group `guards` hold a rule no test held, and name
// the change they fail on.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart' show QrWaitingAnswer, QrWaitingSource;
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_send_panel.dart' show qrParseShe;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer, QrWalletSource;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrLedgerSnapshot, QrWalletLedger, qrAnchorMaxDepth, qrNewestAnchor;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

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

  int lockOf(QrWalletController c) => c.sync.ledger.locks.live.single.position;
  Future<String> act(_Wallet w, String mode, {_Prove prove = testProve}) =>
      refusal(w.c.reserve(mode: mode, lock: lockOf(w.c), fee: testLevy, book: testBook, prove: prove));
  Future<int> vote(_Wallet w, {String choice = 'hold', _Prove prove = testProve}) =>
      w.c.vote(lock: lockOf(w.c), choice: choice, fee: testLevy, book: testBook, prove: prove);
  Future<String> claim(QrWalletController c, {_Prove prove = testProve}) => refusal(c.claim(fee: testLevy, book: testBook, prove: prove));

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
  const built = 25;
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

  const full = QrSubmitAnswer(false, 'mempool_full');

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

  // ---- A, B. a claim of mined credit on a branch with another claim tree (CA-R13-F2, WH-R13-1) ----

  test('CA-R13-F2: on a heavier but shorter branch with another claim tree the shares are free at once', () async {
    final w = wallet([two], seed: 0x10);
    await w.c.round();
    final credit = await ownCredit(w);
    final from = mark(w.chain);
    w.chain.add(credits: [credit, foreign(0xe1)]);
    await at(w, 43);
    final mine = w.c.claimNext;
    expect(mine, hasLength(1), reason: 'control');
    expect(await claim(w.c), 'done', reason: 'control');
    back(w.chain, from, built);
    w.chain.add(credits: [credit, foreign(0xe2)], stepMs: 1);
    while (w.chain.height < 42) {
      w.chain.add(stepMs: 1);
    }
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    expect(w.c.sync.ledger.height, 42, reason: 'control: over on the shorter branch');
    expect(w.c.claimNext, mine);
  });

  test('WH-R13-1: shares let go on another branch are not held again by the same claim later', () async {
    final w = wallet([two], seed: 0x12);
    await w.c.round();
    final credit = await ownCredit(w);
    final from = mark(w.chain);
    w.chain.add(credits: [credit, foreign(0xe1)]);
    await at(w, 45);
    final mine = w.c.claimNext;
    expect(mine, hasLength(1), reason: 'control');
    expect(await claim(w.c), 'done', reason: 'control');
    back(w.chain, from, built);
    w.chain
      ..add(credits: [credit, foreign(0xe2)])
      ..add(credits: [foreign(0xe3)]);
    await at(w, 100);
    expect(w.c.claimNext, mine, reason: 'control');
    for (var height = 101; height <= 45 + qrAnchorMaxDepth + 1; height++) {
      await at(w, height);
      expect(w.c.claimNext, mine, reason: 'block $height');
    }
  });

  test('WH-R13-1: back on the branch it was built on, the claim holds its shares again and can land', () async {
    final w = wallet([two], seed: 0x14);
    await w.c.round();
    final credit = await ownCredit(w);
    final from = mark(w.chain);
    w.chain.add(credits: [credit, foreign(0xe1)]);
    await at(w, 28);
    final mine = w.c.claimNext;
    expect(await claim(w.c), 'done', reason: 'control');
    back(w.chain, from, built);
    final again = mark(w.chain);
    w.chain
      ..add(credits: [credit, foreign(0xe2)])
      ..add(credits: [foreign(0xe3)]);
    await at(w, 30);
    expect(w.c.claimNext, mine, reason: 'control: free on the other branch');
    back(w.chain, again, built);
    w.chain.add(credits: [credit, foreign(0xe1)]);
    await at(w, 32);
    expect(w.c.claimNext, isEmpty);
    w.node.mine();
    await w.c.round();
    expect(w.c.claimable, BigInt.zero, reason: 'it landed');
    expect(w.c.waitingLost, 0);
  });

  // ---- D. the order of a lock's two ballot tags (PA-R13-1) ----

  test('PA-R13-1: a 5.17 SHE lock whose vote the node refused shows the same ballot tag when it votes again', () async {
    var first = 0;
    final w = wallet(voteCoins, seed: 0x20, pick: (max) => max == 2 ? first : 0);
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 1 ? full : null;
    expect(await vote(w), 0, reason: 'control: refused');
    first = 1;
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    sameTags(w, 2, 1);
  });

  test('PA-R13-1: and when no block took the first in time', () async {
    var first = 0;
    final w = wallet(voteCoins, seed: 0x22, lose: {1}, drops: {1}, pick: (max) => max == 2 ? first : 0);
    await locked(w, unit: 1);
    await vote(w, prove: proofs(1));
    await w.c.round();
    await at(w, _lastOf(50) + 1);
    expect(w.c.handedTxs, isEmpty, reason: 'control');
    first = 1;
    expect(await vote(w), 1, reason: 'control');
    sameTags(w, 2, 1);
  });

  test('PA-R13-1: and from a wallet opened from its seed alone', () async {
    final w = wallet(voteCoins, seed: 0x24);
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 1 ? full : null;
    expect(await vote(w), 0, reason: 'control: refused');
    final c = testController(testSync(keysOf(w.seed)), w.node, pick: (_) => 1);
    addTearDown(c.dispose);
    await c.round();
    expect(await c.vote(lock: lockOf(c), choice: 'up', fee: testLevy, book: testBook, prove: testProve), 1, reason: 'control');
    sameTags(w, 2, 1);
  });

  test('PA-R13-1: a refused second vote and the choice pressed after it show the same ballot tag', () async {
    final w = wallet(voteCoins, seed: 0x26, pick: (_) => 0);
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 2 ? full : null;
    expect(await vote(w), 1, reason: 'control');
    await mineUntil(w, () => w.node.asked.length == 3);
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    sameTags(w, 3, 2);
  });

  // ---- E. the last choice, under both tags (VS-R13-2) ----

  test('VS-R13-2: when an earlier choice lands late over a tag that showed the last one, that tag is cast again', () async {
    final w = wallet(voteCoins, seed: 0x28, lose: {4}, drops: {4});
    await locked(w, unit: 1);
    expect(await vote(w), 1, reason: 'control');
    await mineUntil(w, () => castOf(w.c).every((x) => x == 2));
    await vote(w, choice: 'up', prove: proofs(2));
    await mineUntil(w, () => w.c.votesQueued == 0);
    expect(castOf(w.c), unorderedEquals([1, 2]), reason: 'control: up\'s other vote got no answer and is given up');
    expect(await vote(w), 0, reason: 'control: hold again');
    w.node.handed.add(w.node.asked[4]);
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c), [1, 1], reason: 'control: up\'s other vote landed after all');
    await mineUntil(w, () => castOf(w.c).every((x) => x == 2));
    expect(w.c.voteFaults, isEmpty);
    expect(qrHoldLine(w.c), isNull);
  });

  test('VS-R13-2: and for a lock of one tag that showed the last choice already', () async {
    final w = wallet([_she('6'), two, two], seed: 0x2a, lose: {2}, drops: {2});
    await locked(w);
    expect(await vote(w), 1, reason: 'control');
    w.node.mine();
    await at(w, w.chain.height + 17);
    expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control: no answer');
    await w.c.round();
    expect(await vote(w), 0, reason: 'control: hold stands');
    w.node.handed.add(w.node.asked[2]);
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c)[0], 1, reason: 'control: up landed after all');
    await mineUntil(w, () => castOf(w.c)[0] == 2);
  });

  // ---- F, I. what is said of a vote that an earlier one took the place of (VS-R13-1, FUX-R13-3) ----

  test('VS-R13-1: closed while the changed vote was proved again and then opened, the wallet casts it and never says to press Vote again', () async {
    final w = wallet([_she('6'), two, two], seed: 0x30, lose: {1});
    await locked(w);
    expect(await vote(w, choice: 'up'), 0, reason: 'control: no answer');
    Map<String, Object?>? file;
    await refusal(vote(w, choice: 'down', prove: (_) async {
      file = w.saves.last;
      throw QrError('qr_prover_failed');
    }));
    final c = reopen(w, file!);
    w.node.mine();
    await c.round();
    expect(castOf(c)[0], 1, reason: 'control: up landed');
    expect(c.votesQueued, 1, reason: 'control');
    expect(qrHoldLine(c) ?? '', isNot(contains('press Vote again')));
    await mineUntil(w, () => castOf(c)[0] == 3, c: c);
    expect(qrHoldLine(c), isNull);
    await at(w, 421, c: c);
    expect(qrHoldLine(c), isNull);
  });

  test('VS-R13-1: nor when the first vote\'s block is read while the second is proved, and that one gets no answer', () async {
    final w = wallet([_she('6'), two, two], seed: 0x32, lose: {1, 2}, drops: {2});
    await locked(w);
    expect(await vote(w, choice: 'up'), 0, reason: 'control: no answer');
    expect(
        await vote(w, choice: 'down', prove: (_) async {
          if (w.node.asked.length == 2 && w.node.handed.isNotEmpty) {
            w.node.mine();
            await w.c.round();
          }
          return Uint8List(0);
        }),
        0,
        reason: 'control: no answer either');
    expect(castOf(w.c)[0], 1, reason: 'control: up landed');
    expect(w.c.votesQueued, 1, reason: 'control');
    expect(qrHoldLine(w.c) ?? '', isNot(contains('press Vote again')));
    await mineUntil(w, () => castOf(w.c)[0] == 3);
    expect(qrHoldLine(w.c), isNull);
  });

  test('FUX-R13-3: once the ballot of a replaced vote has closed, it is not said to press Vote again', () async {
    final w = wallet([_she('6'), two, two], seed: 0x34, lose: {1});
    await locked(w);
    expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control');
    await w.c.round();
    expect(await vote(w, choice: 'down'), 1, reason: 'control');
    w.node.handed.removeLast();
    w.node.mine();
    await w.c.round();
    expect(qrHoldLine(w.c), contains('press Vote again while this ballot is open'), reason: 'control');
    await at(w, 421);
    expect(w.c.sync.ledger.locks.voteEpoch, 1, reason: 'control: the next ballot is open');
    expect(qrHoldLine(w.c), allOf(contains('was not cast'), isNot(contains('press Vote again'))));
  });

  // ---- G, H. after a refusal that names the first hand-in (VS-R13-3, FUX-R13-1, FUX-R13-2) ----

  testWidgets('VS-R13-3 / FUX-R13-1: of a vote the node refused for the first one, the page says that the node has that one, and until when it is waited for', (tester) async {
    final w = wallet(voteCoins, seed: 0x36, lose: {1});
    await tester.runAsync(() async {
      await locked(w, unit: 1);
      w.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'stem_conflict') : null;
      expect(await vote(w), 0, reason: 'control');
      await w.c.round();
    });
    expect(w.node.asked, hasLength(3), reason: 'control');
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'reserve-vote-status'),
        allOf(isNot(contains('did not answer')), isNot(contains('sends it again')), contains('already has an earlier vote'), contains('after block ${_lastOf(50)}')));
    expect(said(tester, 'reserve-vote-fault'), isNull);
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(w.c.votesQueued, 1, reason: 'control: the other vote follows');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('already has an earlier vote')));
    await tester.pumpWidget(const SizedBox());
  });

  test('VS-R13-3: nor is an earlier vote of another choice said to be one the node did not answer for, once it said it has it', () async {
    final w = wallet([_she('6'), two, two], seed: 0x38, lose: {1});
    await locked(w);
    expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control');
    await w.c.round();
    expect(w.c.voteFaults, ['qr_vote_unanswered'], reason: 'control');
    w.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'mempool_conflict') : null;
    expect(await vote(w, choice: 'down'), 0, reason: 'control');
    expect(w.c.votesQueued, 1);
    expect(w.c.voteFaults, isEmpty);
    await mineUntil(w, () => castOf(w.c)[0] == 3);
  });

  testWidgets('FUX-R13-2: that a block is waited for goes from under Stake claim once the first hand-in is in one', (tester) async {
    final w = wallet(lockCoins, seed: 0x3a, lose: {1});
    await tester.runAsync(() async {
      await locked(w, height: 72);
      expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
    });
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    w.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'stem_conflict') : null;
    await tap(tester, 'reserve-claim', () => w.node.asked.length == 3);
    expect(said(tester, 'reserve-claim-status'), contains('Wait until its block'), reason: 'control');
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(w.c.handedTxs, isEmpty, reason: 'control: it landed');
    expect(said(tester, 'reserve-claim-status'), isNot(contains('Wait until its block')));
    await tester.pumpWidget(const SizedBox());
  });

  // ---- rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when the kept roots are not read (claimRootAt null for any size but the tree's own), and, opened
    // again, when `treeNow` is left out of the wallet file (_handedJson).
    test('CA-R13-F1 / WH-R13-2: the shares stay free once the other branch has a later credit, also for a wallet opened again', () async {
      final w = wallet([two], seed: 0x40);
      await w.c.round();
      final credit = await ownCredit(w);
      final from = mark(w.chain);
      w.chain.add(credits: [credit, foreign(0xe1)]);
      await w.c.round();
      final mine = w.c.claimNext;
      expect(mine, hasLength(1), reason: 'control');
      expect(await claim(w.c), 'done', reason: 'control');
      back(w.chain, from, built);
      w.chain
        ..add(credits: [credit, foreign(0xe2)])
        ..add(credits: [foreign(0xe3)]);
      await at(w, 28);
      expect(w.c.claimNext, mine);
      await w.c.saveState();
      final c = reopen(w, w.saves.last);
      await at(w, 28, c: c);
      expect(c.claimNext, mine, reason: 'opened again');
    });

    // Fails when a branch with fewer credits than the claim's tree is not looked at (claimRootStands without
    // `size > _credits.length`).
    test('WH-R13-2: on a branch with fewer credits than the claim tree the claim names, the shares are free', () async {
      final w = wallet([two], seed: 0x42);
      await w.c.round();
      w.chain.add(credits: [await ownCredit(w)]);
      final from = mark(w.chain);
      final fork = w.chain.height;
      w.chain.add(credits: [foreign(0xe1)]);
      await w.c.round();
      final mine = w.c.claimNext;
      expect(mine, hasLength(1), reason: 'control');
      expect(await claim(w.c), 'done', reason: 'control');
      back(w.chain, from, fork);
      w.chain
        ..add(items: [testStrangerItem(fork + 1)])
        ..add();
      await w.c.round();
      expect(w.c.sync.ledger.height, fork + 2, reason: 'control: over on the other branch');
      expect(w.c.claimNext, mine);
    });

    // Fails when an earlier hand-in of the very same vote counts as another one (_TxTrace.otherLanded without
    // `h.act != act`).
    test('VS-R13-4: when the first of two hand-ins of the same vote lands, it was cast: nothing is said', () async {
      final w = wallet([_she('6'), two, two], seed: 0x44, lose: {1});
      await locked(w);
      expect(await vote(w), 0, reason: 'control');
      final txs = QrLineTxs(w.c, const {'vote'});
      await w.c.round();
      txs.done(w.c);
      expect(w.node.asked, hasLength(3), reason: 'control: the node took the second');
      w.node.handed.removeLast();
      w.node.mine();
      await w.c.round();
      expect(castOf(w.c)[0], 2, reason: 'control');
      expect(txs.notGone(w.c), isFalse);
      expect(w.c.lapsedTxs, isEmpty);
      expect(qrHoldLine(w.c), isNull);
    });

    // Fails when only a dial that took too long is hung up (_waitingLinkTo, `on TimeoutException`).
    test('CA-R13-F3 / PA-R13-2: the link to ask what waits on, open only after the wallet was closed, is hung up', () async {
      final keys = keysOf(0x46);
      final node = _ListingNode(testChainWith(keys, [two]));
      final late = Completer<QrWalletSource>();
      var dials = 0;
      final c = QrWalletController(
        sync: testSync(keys),
        nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
        connect: (_) {
          dials += 1;
          return dials == 1 ? Future<QrWalletSource>.value(node) : late.future;
        },
        save: (_) async {},
      );
      unawaited(c.round());
      await until(() => dials == 2);
      c.dispose();
      node.closed.clear();
      late.complete(node);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(node.closed, contains('late'));
    });

    // Fails when the look at whether the next step pays the goal goes by the block planned (_paysNext with
    // `_goal?.nextAt`).
    test('FUX-R13-4 (1): when the last merging step was mined late, the lock is still said to go by itself, from the block its coin can be spent in', () async {
      final w = wallet([two, _she('0.6'), _she('0.6')], seed: 0x48);
      await w.c.round();
      expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'qr_lock_merging', reason: 'control');
      expect(w.c.coinGoal?.steps, 1, reason: 'control');
      w.chain.empty(44);
      w.node.mine();
      await at(w, 45);
      expect(qrCoinGoalLine(w.c), contains('hands the lock in by itself from block 57'));
    });

    // Fails when a press that sent something keeps the word that nothing was (_each without `sent > 0`).
    testWidgets('FUX-R13-4 (2): when the second of two stake claims cannot be proved, "Nothing was sent" does not stand beside the first', (tester) async {
      final w = wallet([_she('8'), two], seed: 0x4a);
      await tester.runAsync(() async {
        await w.c.round();
        expect(await refusal(w.c.lock(locks: 2, unit: 0, fee: testLevy, book: testBook, prove: testProve)), 'done', reason: 'control');
        w.node.mine();
        await at(w, 72);
      });
      expect(w.c.sync.ledger.locks.live, hasLength(2), reason: 'control');
      await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: proofs(1)));
      await tap(tester, 'reserve-claim', () => (said(tester, 'reserve-claim-status') ?? '').contains('could not be built'));
      expect(said(tester, 'reserve-claim-status'), allOf(contains('Sent 1 stake claim.'), isNot(contains('Nothing was sent'))));
      await tester.pumpWidget(const SizedBox());
    });
  });
}
