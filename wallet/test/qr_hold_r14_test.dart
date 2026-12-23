// Round 14 of the review lanes on what the wallet holds for a transaction it built (22 Dec 2026), after
// qr_hold_r13_test.dart, whose rig this is: what the page says and offers while an earlier vote, stake
// claim or withdrawal is with the node, and the ballot tag shown beside a lock.
//
// The cases of the group `guards` hold a rule no test held, and name the change they fail on.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_send_panel.dart' show qrParseShe;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel, qrVortexReady;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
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

  Future<void> mined(WidgetTester tester, _Wallet w) async {
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
  }

  // ---- A, E. the line of a vote that waits for an earlier one (CA-R14-F1, FUX-R14-1, FUX-R14-2) ----

  testWidgets('CA-R14-F1 / FUX-R14-1: away from the tip the line of an earlier vote names no block and no minutes', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0x10, lose: {1});
    await tester.runAsync(() async {
      await locked(w);
      expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control');
      await w.c.round();
    });
    w.node.answerOf = (n) => n == 2 ? conflict : null;
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 3);
    expect(said(tester, 'reserve-vote-status'), allOf(contains('already has an earlier vote'), contains('after block')), reason: 'control');
    await tester.runAsync(() => offline(w));
    await tester.pump();
    expect(said(tester, 'reserve-vote-status'), allOf(isNot(contains(' block ')), isNot(contains('minutes'))));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R14-2: no later cast is promised when the earlier vote can land up to the last block of the ballot', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0x12, lose: {1}, drops: {1});
    late int close;
    await tester.runAsync(() async {
      await locked(w, height: 380);
      close = w.c.sync.ledger.locks.lastVoteBlock(w.c.sync.ledger.locks.voteEpoch!)!;
      w.node.answerOf = (n) => n == 2 ? conflict : null;
      expect(await vote(w), 0, reason: 'control');
      await w.c.round();
    });
    expect(w.c.votesQueued, 1, reason: 'control');
    expect(w.c.lastBlockOf(w.c.waitingTxs.single).block, close, reason: 'control');
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'reserve-vote-status'),
        allOf(contains('already has an earlier vote'), isNot(contains('or can land no more')), contains('up to block $close'), contains('not cast in this ballot')));
    await tester.runAsync(() => at(w, close + 1));
    expect(w.c.voteFaults, ['qr_vote_ballot_closed'], reason: 'control: it was not cast');
    await tester.pumpWidget(const SizedBox());
  });

  // ---- B. going back to the choice the chain shows (CA-R14-F2, VS-R14-2) ----

  testWidgets('CA-R14-F2 / VS-R14-2: the choice the chain shows can be pressed while an earlier vote of another one may still land, and is cast again when that one lands', (tester) async {
    final w = wallet([_she('6'), two, two], seed: 0x14, lose: {2}, drops: {2});
    await tester.runAsync(() async {
      await locked(w);
      expect(await vote(w), 1, reason: 'control');
      w.node.mine();
      await at(w, w.chain.height + 17);
      expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control: no answer');
      await w.c.round();
    });
    expect(w.c.votesQueued, 0, reason: 'control: up is given up');
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    expect(pressable(tester, 'reserve-vote-submit'), isTrue);
    expect(said(tester, 'reserve-vote-status'), contains('Press Vote to keep'));
    await tap(tester, 'reserve-vote-submit', () => (said(tester, 'reserve-vote-status') ?? '').contains('casts your choice again'));
    expect(pressable(tester, 'reserve-vote-submit'), isFalse, reason: 'the wallet looks after it now');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('Sent')));
    await tester.runAsync(() async {
      w.node.handed.add(w.node.asked[2]);
      w.node.mine();
      await w.c.round();
      expect(castOf(w.c)[0], 1, reason: 'control: up landed after all');
      await mineUntil(w, () => castOf(w.c)[0] == 2);
    });
    await tester.pumpWidget(const SizedBox());
  });

  test('CA-R14-F2 / VS-R14-2: so it is while the wallet still tries to cast that other choice; the choice it tries is not asked for twice', () async {
    final w = wallet([_she('6'), two, two], seed: 0x16, lose: {2}, drops: {2});
    await locked(w);
    expect(await vote(w), 1, reason: 'control');
    w.node.mine();
    await at(w, w.chain.height + 17);
    expect(qrVortexReady(w.c, 2).votes, isEmpty, reason: 'control: hold stands, and nothing may land over it');
    expect(await vote(w, choice: 'up'), 0, reason: 'control: no answer');
    expect(w.c.votesQueued, 1, reason: 'control');
    expect(qrVortexReady(w.c, 1).votes, isEmpty);
    expect(qrVortexReady(w.c, 2).votes, hasLength(1));
  });

  // ---- C. two votes with no answer (VS-R14-1) ----

  test('VS-R14-1: a refusal that names an earlier vote settles every earlier hand-in of that lock: none is said to have no answer', () async {
    final w = wallet([_she('6'), two, two], seed: 0x18, lose: {1, 2}, drops: {2});
    await locked(w);
    expect(await vote(w, choice: 'up', prove: proofs(1)), 0, reason: 'control');
    await w.c.round();
    w.node.answerOf = (n) => n == 3 ? conflict : null;
    expect(await vote(w, choice: 'down'), 0, reason: 'control');
    await w.c.round();
    expect(w.node.asked, hasLength(4), reason: 'control');
    expect(w.c.votesQueued, 1, reason: 'control');
    expect(qrVotesBehind(w.c), isNotNull, reason: 'control');
    expect(w.c.voteFaults, isEmpty);
    await mineUntil(w, () => castOf(w.c)[0] == 3);
    expect(w.c.voteFaults, isEmpty);
  });

  // ---- D. the order of the two ballot tags with another choice under each (VS-R14-4, PA-R14-1) ----

  // A lock of 5.17 SHE with up cast under both tags, then down under one of them, and then up asked for again
  // under that one: hand-in 4.
  Future<void> upOverDown(_Wallet w, {_Prove prove = testProve}) async {
    await locked(w, unit: 1);
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    await mineUntil(w, () => castOf(w.c).every((x) => x == 1));
    await vote(w, choice: 'down');
    await mineUntil(w, () => castOf(w.c).contains(3));
    expect(castOf(w.c), unorderedEquals([1, 3]), reason: 'control');
    await vote(w, choice: 'up', prove: prove);
    await mineUntil(w, () => w.node.asked.length == 5);
  }

  test('VS-R14-4 / PA-R14-1: a choice pressed after a refused vote shows the ballot tag that one showed', () async {
    final w = wallet(voteCoins, seed: 0x1a);
    w.node.answerOf = (n) => n == 4 ? full : null;
    await upOverDown(w);
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    expect(await vote(w), 1, reason: 'control');
    sameTags(w, 5, 4);
  });

  test('VS-R14-4 / PA-R14-1: and after one that no block took', () async {
    final w = wallet(voteCoins, seed: 0x1c, lose: {4}, drops: {4});
    await upOverDown(w, prove: proofs(1));
    await w.c.round();
    expect(w.c.votesQueued, 0, reason: 'control: given up');
    for (var i = 0; i < 200 && w.c.handedTxs.isNotEmpty; i++) {
      await at(w, w.chain.height + 1);
    }
    expect(w.c.handedTxs, isEmpty, reason: 'control: it lapsed');
    expect(await vote(w), 1, reason: 'control');
    sameTags(w, 5, 4);
  });

  // A lock of 5.17 SHE with hold cast under the tag that goes first, and hold under the other one refused:
  // hand-in 2, the only one shown beside the lock's leaf now.
  Future<_Wallet> secondRefused(int seed) async {
    final w = wallet(voteCoins, seed: seed);
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 2 ? full : null;
    expect(await vote(w), 1, reason: 'control');
    await mineUntil(w, () => w.node.asked.length == 3);
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    expect(part(w, 2, 292), isNot(part(w, 1, 292)), reason: 'control: the other tag');
    return w;
  }

  // The lane's own control has up and hold on the chain here. Hold goes under the tag the key puts first,
  // for no tag was shown yet beside the leaf up made: the chain then shows hold alone.
  test('PA-R14-1: up, then hold, of which the second vote is refused, then down: the leaf is shown with the same ballot tag', () async {
    final w = wallet(voteCoins, seed: 0x28);
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 3 ? full : null;
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    await mineUntil(w, () => castOf(w.c).contains(1));
    await vote(w);
    await mineUntil(w, () => w.node.asked.length == 4);
    expect(castOf(w.c), contains(2), reason: 'control');
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    expect(await vote(w, choice: 'down'), 1, reason: 'control');
    sameTags(w, 4, 3);
  });

  test('PA-R14-1: and with up cast under both tags before', () async {
    final w = wallet(voteCoins, seed: 0x2a);
    await locked(w, unit: 1);
    w.node.answerOf = (n) => n == 4 ? full : null;
    expect(await vote(w, choice: 'up'), 1, reason: 'control');
    await mineUntil(w, () => castOf(w.c).every((x) => x == 1));
    await vote(w);
    await mineUntil(w, () => w.node.asked.length == 5);
    expect(castOf(w.c), unorderedEquals([1, 2]), reason: 'control');
    expect(qrHoldLine(w.c), contains('refused'), reason: 'control');
    expect(await vote(w, choice: 'down'), 1, reason: 'control');
    sameTags(w, 5, 4);
  });

  test('PA-R14-1: a wallet closed and opened again still knows the tag its lock was shown with; the file has it by what it holds of the lock already, until the ballot is over', () async {
    final w = await secondRefused(0x2c);
    final file = w.saves.last;
    final rho = w.c.sync.ledger.locks.live.single.toJson()['rho'];
    final shown = (file['shownTags'] as List).cast<Map<String, Object?>>();
    expect(shown.where((e) => e['leaf'] == rho), hasLength(1));
    for (final e in shown) {
      expect(e.keys, unorderedEquals(['leaf', 'ballot', 'second']));
    }
    expect(jsonEncode(file['ledger']), contains('$rho'), reason: 'control: the leaf is named by what the file has');
    final c = reopen(w, file);
    await c.round();
    expect(await c.vote(lock: lockOf(c), choice: 'up', fee: testLevy, book: testBook, prove: testProve), 1, reason: 'control');
    sameTags(w, 3, 2);
    await at(w, 421, c: c);
    await c.saveState();
    expect(w.saves.last['shownTags'], isNull);
  });

  test('PA-R14-1: opened from the seed alone, every wallet shows the tag its key puts first', () async {
    final w = await secondRefused(0x2e);
    w.node.answerOf = (n) => n > 2 ? full : null;
    for (var n = 3; n < 5; n++) {
      final c = testController(testSync(keysOf(w.seed)), w.node, pick: (_) => n - 3);
      addTearDown(c.dispose);
      await c.round();
      expect(await refusal(c.vote(lock: lockOf(c), choice: 'up', fee: testLevy, book: testBook, prove: testProve)), 'done', reason: 'control: refused');
      expect(part(w, n, 292), part(w, 1, 292));
    }
  });

  // ---- F. an earlier stake claim or withdrawal of another device (FUX-R14-3) ----

  // Go on until the wallet's one lock can be withdrawn: each ended period claimed, and its epoch over.
  Future<void> withdrawable(_Wallet w) async {
    await locked(w);
    bool due() => w.c.sync.ledger.locks.claimDue(w.c.sync.ledger.locks.live.single);
    bool closed() => w.c.sync.ledger.locks.live.single.unlock > w.c.sync.ledger.locks.nextEpoch;
    for (var i = 0; i < 80 && (due() || closed()); i++) {
      if (due()) {
        expect(await act(w, 'claim'), 'done', reason: 'control');
        w.node.mine();
      }
      await at(w, w.chain.height + 17);
    }
    expect(due() || closed(), isFalse, reason: 'control: it can be withdrawn');
  }

  for (final (i, mode) in const ['claim', 'withdraw'].indexed) {
    testWidgets('FUX-R14-3: that it may still land goes from under the button once the chain shows the $mode of another device', (tester) async {
      final w = wallet(lockCoins, seed: 0x20 + 2 * i);
      late int first;
      await tester.runAsync(() async {
        if (mode == 'claim') {
          await locked(w, height: 72);
        } else {
          await withdrawable(w);
        }
        final other = testController(testSync(keysOf(w.seed)), w.node);
        addTearDown(other.dispose);
        await other.round();
        first = w.node.asked.length;
        await other.reserve(mode: mode, lock: lockOf(other), fee: testLevy, book: testBook, prove: testProve);
      });
      w.node.answerOf = (n) => n == first + 1 ? conflict : null;
      await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
      await tap(tester, 'reserve-$mode', () => w.node.asked.length == first + 2);
      expect(said(tester, 'reserve-$mode-status'), contains('may still land'), reason: 'control');
      final leaf = lockOf(w.c);
      await tester.runAsync(() => at(w, w.chain.height + 1));
      await tester.pump();
      expect(said(tester, 'reserve-$mode-status'), contains('may still land'), reason: 'a block without it settles nothing');
      await mined(tester, w);
      expect(w.c.sync.ledger.locks.live.where((l) => l.position == leaf), isEmpty, reason: 'control: the chain shows it');
      expect(said(tester, 'reserve-$mode-status'), isNot(contains('may still land')));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('FUX-R14-3: and once no block can hold what the other device handed in', (tester) async {
    final w = wallet(lockCoins, seed: 0x24);
    await tester.runAsync(() async {
      await locked(w, height: 72);
      final other = testController(testSync(keysOf(w.seed)), w.node);
      addTearDown(other.dispose);
      await other.round();
      await other.reserve(mode: 'claim', lock: lockOf(other), fee: testLevy, book: testBook, prove: testProve);
    });
    w.node.answerOf = (n) => n == 2 ? conflict : null;
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'reserve-claim', () => w.node.asked.length == 3);
    await tester.runAsync(() => at(w, _lastOf(72)));
    await tester.pump();
    expect(said(tester, 'reserve-claim-status'), contains('may still land'), reason: 'control: the next block settles it');
    await tester.runAsync(() => at(w, _lastOf(72) + 1));
    await tester.pump();
    expect(said(tester, 'reserve-claim-status'), isNot(contains('may still land')));
    await tester.pumpWidget(const SizedBox());
  });

  // ---- rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when a wallet opened again does not name the sizes of its claims' trees (_restoreHanded without
    // _nameClaimSizes): the root that says the claim is dead is dropped, and its shares are held again.
    test('WH-R14-1 / CA-R14-F4 (b): shares let go on another branch are not held again by a wallet opened again', () async {
      final w = wallet([two], seed: 0x40);
      await w.c.round();
      final credit = await ownCredit(w);
      final from = mark(w.chain);
      w.chain.add(credits: [credit, foreign(0xe1)]);
      await at(w, 45);
      final claimed = w.c.sync.ledger.height;
      final mine = w.c.claimNext;
      expect(mine, hasLength(1), reason: 'control');
      expect(await claim(w.c), 'done', reason: 'control');
      back(w.chain, from, built);
      w.chain
        ..add(credits: [credit, foreign(0xe2)])
        ..add(credits: [foreign(0xe3)]);
      await at(w, 100);
      expect(w.c.claimNext, mine, reason: 'control');
      await w.c.saveState();
      final c = reopen(w, w.saves.last);
      for (var height = 101; height <= claimed + qrAnchorMaxDepth + 1; height++) {
        await at(w, height, c: c);
        expect(c.claimNext, mine, reason: 'block $height');
      }
    });

    // Fails when a queued vote that could not be built deletes whatever the queue holds of its lock
    // (_castQueued without the look at `identical(_votes[id], q)`).
    test('CA-R14-F4 (a): a vote that fails while another choice is pressed does not take that one with it', () async {
      final w = wallet([_she('6'), two, two], seed: 0x42);
      await locked(w);
      expect(
          await refusal(vote(w, prove: (_) async {
            await vote(w, choice: 'up');
            throw QrError('qr_prover_failed');
          })),
          'qr_prover_failed',
          reason: 'control');
      expect(w.c.votesQueued, 1);
      await mineUntil(w, () => castOf(w.c)[0] == 1);
    });

    // Fails when `named` is not written to the wallet file, or not read (_TxTrace._toJson, _fromJson).
    test('VS-R14-5 / CA-R14-F4 (c): a wallet opened again knows that the node has the first vote: the queued one waits behind it', () async {
      final w = wallet([_she('6'), two, two], seed: 0x44, lose: {1});
      await locked(w);
      w.node.answerOf = (n) => n == 2 ? conflict : null;
      expect(await vote(w), 0, reason: 'control');
      await w.c.round();
      expect(w.c.votesBehind, hasLength(1), reason: 'control');
      await w.c.saveState();
      final c = reopen(w, w.saves.last);
      await c.round();
      expect(c.votesQueued, 1);
      expect(c.votesBehind, hasLength(1));
      expect(c.voteFaults, isEmpty);
      expect(qrVotesBehind(c), isNotNull);
    });

    // Fails when an earlier hand-in of the very same vote counts as another one (_TxTrace.otherLanded without
    // `h.act != act`): "Sent 1 vote." would go though the vote landed.
    testWidgets('FUX-R14-4: what was said of a vote sent stands when its first hand-in is the one that lands', (tester) async {
      final w = wallet([_she('6'), two, two], seed: 0x46, lose: {1});
      await tester.runAsync(() async {
        await locked(w);
        expect(await vote(w, prove: proofs(1)), 0, reason: 'control');
        await w.c.round();
      });
      await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
      await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 3);
      expect(said(tester, 'reserve-vote-status'), contains('Sent 1 vote.'), reason: 'control');
      w.node.handed.removeLast();
      await mined(tester, w);
      expect(castOf(w.c)[0], 2, reason: 'control');
      expect(said(tester, 'reserve-vote-status'), contains('Sent 1 vote.'));
      await tester.pumpWidget(const SizedBox());
    });

    // Fails when the line ends only once the first hand-in has landed (QrLineTxs.over).
    testWidgets('VS-R14-6 / FUX-R14-5: that a block is waited for goes once no block can hold the first stake claim', (tester) async {
      final w = wallet(lockCoins, seed: 0x48, lose: {1}, drops: {1});
      await tester.runAsync(() async {
        await locked(w, height: 72);
        expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
      });
      await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
      w.node.answerOf = (n) => n == 2 ? conflict : null;
      await tap(tester, 'reserve-claim', () => w.node.asked.length == 3);
      expect(said(tester, 'reserve-claim-status'), contains('Wait until its block'), reason: 'control');
      await tester.runAsync(() => at(w, _lastOf(72) + 1));
      await tester.pump();
      expect(qrHoldLine(w.c), contains('none can any more'), reason: 'control');
      expect(said(tester, 'reserve-claim-status'), isNot(contains('Wait until its block')));
      await tester.pumpWidget(const SizedBox());
    });

    // Fails when the line of a withdrawal is not looked at again (_changed without _withdrawTxs).
    testWidgets('VS-R14-6: and from under Withdraw once the first withdrawal is in a block', (tester) async {
      // Which hand-in gets no answer is known once the lock can be withdrawn.
      final lose = <int>{};
      final w = wallet(lockCoins, seed: 0x4a, lose: lose);
      late int first;
      await tester.runAsync(() async {
        await withdrawable(w);
        first = w.node.asked.length;
        lose.add(first);
        expect(await act(w, 'withdraw'), 'qr_wallet_timeout', reason: 'control');
      });
      await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
      w.node.answerOf = (n) => n == first + 1 ? conflict : null;
      await tap(tester, 'reserve-withdraw', () => w.node.asked.length == first + 2);
      expect(said(tester, 'reserve-withdraw-status'), contains('Wait until its block'), reason: 'control');
      await mined(tester, w);
      expect(w.c.sync.ledger.locks.live, isEmpty, reason: 'control: it landed');
      expect(said(tester, 'reserve-withdraw-status'), isNot(contains('Wait until its block')));
      await tester.pumpWidget(const SizedBox());
    });
  });
}
