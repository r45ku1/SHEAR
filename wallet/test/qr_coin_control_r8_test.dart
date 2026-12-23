// Round 8 of the review lanes on automatic coin control and the stutter fixes (22 Dec 2026). Each
// case is a finding of a lane, stated as the user would meet it, over the real QrWalletController
// and QrWalletSync with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and
// prover. Every case here builds with the code as the lanes read it, so each one that fails there
// fails on what the wallet does, not on a name it lacks. The cases of the group `guards` pass there
// too: each holds a rule no test held, and names the change it fails on.
import 'dart:async';
import 'dart:convert';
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

typedef _Prove = Future<Uint8List> Function(Map<String, Object?> inputs);

/// A stand-in node. The answers to its hand-ins numbered in [lose] (from 0) never get back; it has
/// those transactions all the same, but for the ones numbered in [drops]. [onHeaders] and [onScan]
/// run, and are waited for, before each answer with the headers or the blocks from a height on; what
/// they throw is a link that drops there.
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.lose = const {}, this.drops = const {}});
  Set<int> lose;
  Set<int> drops;
  Future<void> Function(int from)? onHeaders;
  Future<void> Function(int from)? onScan;

  @override
  Future<List<Uint8List>> headers(int from) async {
    if (onHeaders case final wait?) await wait(from);
    return super.headers(from);
  }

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
  QrWalletLedger payee,
  QrPayCode to,
  List<Map<String, Object?>> saves,
});

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrPayCode payeeOf(int seed) => qrMainPayCode(keysOf(seed + 1), addressIndex: 0);

  // `hold`: the node is held and dialled again when its link drops, as the app does it. `saves` holds
  // the states written, in order; `onSave` runs before each, and what it throws is a file that does
  // not take that save.
  _Wallet wallet(
    List<BigInt> coins, {
    required int seed,
    Set<int> lose = const {},
    Set<int> drops = const {},
    Object? saved,
    bool hold = false,
    int Function(int max)? pick,
    _Prove prove = testProve,
    void Function(Map<String, Object?> state)? onSave,
  }) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee]);
    final node = _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (s) async {
        onSave?.call(s);
        saves.add(s);
      },
      hold: hold,
      pick: pick ?? (_) => 0,
      coinGoal: saved,
      voteBook: testBook,
      voteProve: prove,
    );
    addTearDown(c.dispose);
    return (keys: keys, chain: chain, node: node, c: c, payee: payee, to: payeeOf(seed), saves: saves);
  }

  // The wallet of `w` closed and opened again on its last saved votes, over a node with the same
  // chain; `prove` is what it proves with.
  QrWalletController reopened(_Wallet w, _Prove prove) {
    final c = QrWalletController(
      sync: testSync(w.keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => TestNode(w.chain),
      save: (_) async {},
      pick: (_) => 0,
      votes: jsonDecode(jsonEncode(w.saves.last['votes'])),
      voteBook: testBook,
      voteProve: prove,
    );
    addTearDown(c.dispose);
    return c;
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

  // One more coin of `value` for the wallet of `keys`, from a mined claim: two blocks.
  void mineCoin(TestChain chain, QrWalletKeys keys, BigInt value) {
    final file = testShares(keys, 1, 0x62);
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

  Future<String> lockOf(QrWalletController c, {int unit = 0, int locks = 1, _Prove prove = testProve}) =>
      refusal(c.lock(locks: locks, unit: unit, fee: testLevy, book: testBook, prove: prove));
  Future<QrPayResult> pay(QrWalletController c, QrPayCode to, BigInt amount, {_Prove prove = testProve}) =>
      c.pay(to: to, amount: amount, fee: testLevy, book: testBook, prove: prove);

  // A send of one transaction, as the Privacy VPN makes it.
  Future<String> single(QrWalletController c, QrPayCode to, BigInt amount) =>
      refusal(c.send(to: to, amount: amount, fee: testLevy, book: testBook, prove: testProve));
  Future<int> vote(QrWalletController c, {String choice = 'hold', int? lock, _Prove prove = testProve}) =>
      c.vote(lock: lock ?? c.sync.ledger.locks.live.single.position, choice: choice, fee: testLevy, book: testBook, prove: prove);

  // A prover that builds the first `good` proofs and none after.
  ({_Prove prove, int Function() calls}) proverOf(int good) {
    var calls = 0;
    return (
      prove: (_) async {
        calls += 1;
        if (calls > good) throw QrError('qr_prover_failed');
        return Uint8List(0);
      },
      calls: () => calls,
    );
  }

  // A wallet whose locks of `unit` an anchor holds, its next hand-in the first vote.
  Future<void> locked(_Wallet w, {int unit = 0, int locks = 1}) async {
    await w.c.round();
    expect(await lockOf(w.c, unit: unit, locks: locks), 'done', reason: 'control');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.node.asked, hasLength(1), reason: 'control');
    expect(w.c.sync.ledger.locks.live, hasLength(locks), reason: 'control');
  }

  final half = _she('0.5'), three = testShe * BigInt.from(3);
  final lockCoins = [_she('2'), _she('0.6'), _she('0.6')], voteCoins = [_she('6'), _she('2'), _she('2')];

  // What the chain shows cast under a lock's two tags (2 is hold, 1 up).
  List<int> castOf(QrWalletController c, [int i = 0]) => c.sync.ledger.locks.live[i].cast;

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

  Future<void> pumpVortex(WidgetTester tester, QrWalletController c, {_Prove prove = testProve}) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: c, book: testBook, prove: prove)))));
  Future<void> pumpSend(WidgetTester tester, QrWalletController c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrSendPanel(controller: c, book: testBook, prove: testProve)))));

  // ---- A. at the tip only on the tip (CA-R8-F1) ----

  Future<void> dropAt33(int from) async {
    if (from == 33) throw const SocketException('reset');
  }

  test('CA-R8-F1: a catch-up of a few blocks whose link dropped between two ranges leaves the wallet syncing, not at the tip', () async {
    final w = wallet([_coin], seed: 0x10, hold: true);
    QrWalletPhase? told;
    w.c.addListener(() => told = w.c.phase);
    w.chain.empty(28);
    await w.c.round();
    expect(w.c.spendable, _coin, reason: 'control');
    w.chain.empty(40);
    w.node.onScan = dropAt33;
    await w.c.round();
    expect(w.c.sync.ledger.height, 32, reason: 'control: read in part');
    expect(w.c.nodeTip, 40, reason: 'control: the wallet knows of the tip');
    expect(w.c.phase, isNot(QrWalletPhase.atTip));
    expect(w.c.spendable, isNull);
    expect(qrSpendableFigure(w.c), kQrSpendableSyncing);
    expect(told, w.c.phase, reason: 'the screen was told');
    // It stays so for as long as no follow gets there.
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.syncing);
    w.node.onScan = null;
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(told, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 40);
    expect(w.c.spendable, _coin);
  });

  test('CA-R8-F1: a node that told of a new tip and dropped before its headers came leaves the wallet syncing', () async {
    final w = wallet([_coin], seed: 0x12, hold: true);
    w.chain.empty(28);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    w.chain.empty(30);
    w.node.onHeaders = (_) async => throw const SocketException('reset');
    await w.c.round();
    expect(w.c.sync.ledger.height, 28, reason: 'control: nothing was read');
    expect(w.c.phase, QrWalletPhase.syncing);
    expect(w.c.spendable, isNull);
    w.node.onHeaders = null;
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
  });

  // A wallet with two nodes, both at block 28 and read; then `a` is at 40 and `b` at 36.
  Future<({TestChain chain, _RigNode a, TestChain behind, QrWalletController c})> twoNodes(int seed) async {
    final keys = keysOf(seed);
    final chain = testChainWith(keys, [_coin])..empty(28);
    final a = _RigNode(chain);
    final behind = TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks);
    final b = TestNode(behind);
    const own = QrNodeAddress('own-a', 30604, ownMachine: true), other = QrNodeAddress('own-b', 30604, ownMachine: true);
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => const [own, other],
      connect: (to) async => to == own ? a : b,
      save: (_) async {},
    );
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, own, reason: 'control');
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    chain.empty(40);
    behind.blocks.addAll(chain.blocks.sublist(28, 36));
    return (chain: chain, a: a, behind: behind, c: c);
  }

  test('CA-R8-F1: the tip whose headers the wallet has checked stands when another node, that is behind it, is followed to its end', () async {
    final w = await twoNodes(0x14);
    w.a.onScan = dropAt33;
    await w.c.round();
    expect(w.c.sync.ledger.height, 36, reason: 'control: the other node was followed to its tip');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'block 40 is known');
    expect(w.c.spendable, isNull);
    w.behind.blocks.addAll(w.chain.blocks.sublist(36, 40));
    await w.c.round();
    expect(w.c.sync.ledger.height, 40, reason: 'control');
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.spendable, _coin);
  });

  // Until round 10 this case expected the tip of the next node: a fault took a node's known tip away.
  // It does so no more (CA-R10-F2): an honest node that changes branch in the middle of a follow is left
  // for the same reason, and the user's own node, as both are here, is trusted for the work.
  test('CA-R8-F1 / CA-R10-F2: the tip of a node left for a fault still holds the wallet below it', () async {
    final w = await twoNodes(0x16);
    w.a.onScan = (from) async {
      if (from == 33) throw QrError('scan_header');
    };
    await w.c.round();
    expect(w.c.lastFault, 'scan_header', reason: 'control: that node was left');
    expect(w.c.sync.ledger.height, 36, reason: 'control');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'the headers up to block 40 held');
    expect(w.c.spendable, isNull);
    w.behind.blocks.addAll(w.chain.blocks.sublist(36, 40));
    await w.c.round();
    expect(w.c.sync.ledger.height, 40, reason: 'control');
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.spendable, _coin);
  });

  test('CA-R8-F1: a lock whose proof ends when a catch-up is read in part is not handed in on that part\'s clock', () async {
    final two = testShe * BigInt.two;
    final w = wallet([two, two], seed: 0x18, hold: true);
    w.chain.empty(28);
    await w.c.round();
    final gate = Completer<void>();
    final locking = lockOf(w.c, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    });
    w.chain.empty(40);
    w.node.onScan = dropAt33;
    await w.c.round();
    expect(w.c.sync.ledger.height, 32, reason: 'control');
    gate.complete();
    expect(await locking, 'qr_lock_not_at_tip');
    expect(w.node.asked, isEmpty);
    w.node.onScan = null;
    await w.c.round();
    expect(w.c.spendable, two + two, reason: 'its coins are free again');
  });

  test('CA-R8-F1: a wallet that lost its network in a catch-up refuses at once and waits for nothing', () async {
    final keys = keysOf(0x1a);
    final chain = testChainWith(keys, List.filled(20, _coin))..empty(28);
    final node = _RigNode(chain);
    var offline = false;
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => offline ? throw const SocketException('no network') : node,
      save: (_) async {},
      hold: true,
    );
    addTearDown(c.dispose);
    await c.round();
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    chain.empty(40);
    node.onScan = (from) async {
      if (from != 33) return;
      offline = true;
      throw const SocketException('reset');
    };
    await c.round();
    expect(c.phase, QrWalletPhase.syncing);
    const soon = Duration(seconds: 5);
    expect(await refusal(pay(c, payeeOf(0x1a), three)).timeout(soon), 'qr_send_not_at_tip');
    expect(await single(c, payeeOf(0x1a), half).timeout(soon), 'qr_send_not_at_tip');
    expect(await lockOf(c).timeout(soon), 'qr_lock_not_at_tip');
    await c.resume().timeout(soon);
    expect(c.phase, QrWalletPhase.noNode, reason: 'no node answered at all');
    // The network is back.
    offline = false;
    node.onScan = null;
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
  });

  // ---- B. votes with no answer (CA-R8-F2, CA-R8-F3, VS-R8-1 to VS-R8-4) ----

  test('CA-R8-F2: a vote with no answer is still one that may land when it is pressed again and that try fails', () async {
    final w = wallet(voteCoins, seed: 0x20, lose: {1});
    await locked(w);
    final p = proverOf(1);
    await vote(w.c, prove: p.prove);
    await w.c.round();
    expect(p.calls(), 2, reason: 'control: tried again');
    expect(w.c.voteFault, 'qr_vote_unanswered', reason: 'control');
    expect(await refusal(vote(w.c, prove: p.prove)), 'qr_prover_failed', reason: 'control');
    expect(w.c.voteFault, 'qr_vote_unanswered');
    // And it lands.
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c)[0], 2, reason: 'control');
    expect(w.c.voteFault, isNull);
  });

  testWidgets('CA-R8-F2: the page does not say that nothing was sent of a vote whose first hand-in may land, nor once it has', (tester) async {
    final w = wallet(voteCoins, seed: 0x22, lose: {1});
    await tester.runAsync(() => locked(w));
    final p = proverOf(1);
    await pumpVortex(tester, w.c, prove: p.prove);
    await tap(tester, 'reserve-vote-submit', () => w.node.asked.length == 2);
    await tester.runAsync(() => w.c.round());
    await tester.pump();
    expect(said(tester, 'reserve-vote-fault'), contains('may still land'), reason: 'control: the wallet gave it up');
    await tap(tester, 'reserve-vote-submit', () => p.calls() == 3);
    expect(said(tester, 'reserve-vote-status'), contains('could not be built'), reason: 'control: the press failed, and that is said');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('Nothing was sent')));
    expect(said(tester, 'reserve-vote-fault'), contains('may still land'));
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(castOf(w.c)[0], 2, reason: 'control: the first hand-in landed');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('Nothing was sent')));
    expect(said(tester, 'reserve-vote-status'), isNot(contains('could not be built')), reason: 'the vote that press asked for is cast');
    expect(said(tester, 'reserve-vote-fault'), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('CA-R8-F2: a wallet closed after a vote got no answer still says it may land when it gives it up, and when it is opened once more', () async {
    final w = wallet(voteCoins, seed: 0x24, lose: {1}, drops: {1});
    await locked(w);
    expect(await vote(w.c), 0, reason: 'control: no answer came back');
    final again = reopened(w, (_) async => throw QrError('qr_prover_failed'));
    expect(again.votesQueued, 1, reason: 'control');
    for (var i = 0; i < 6 && again.votesQueued > 0; i++) {
      await again.round();
      w.chain.add();
    }
    expect(again.votesQueued, 0, reason: 'control: it was given up');
    expect(again.voteFault, 'qr_vote_unanswered');
    // Given up, then closed and opened: the same, until the ballot closes without it.
    expect(await refusal(vote(w.c, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed', reason: 'control');
    final third = reopened(w, testProve);
    await third.round();
    expect(third.votesQueued, 0, reason: 'control: nothing is left to cast');
    expect(third.voteFault, 'qr_vote_unanswered');
    w.chain.empty(425);
    await third.round();
    expect(third.voteFault, 'qr_vote_ballot_closed');
  });

  test('CA-R8-F3 / VS-R8-2: of two locks\' votes given up with no answer, the one that never lands is said not to be cast', () async {
    final w = wallet(voteCoins, seed: 0x26, lose: {1, 2}, drops: {1});
    await locked(w, locks: 2);
    final p = proverOf(2);
    for (final position in [for (final l in w.c.sync.ledger.locks.live) l.position]) {
      expect(await vote(w.c, lock: position, prove: p.prove), 0, reason: 'control: no answer came back');
    }
    await w.c.round();
    expect(w.c.votesQueued, 0, reason: 'control: both given up');
    w.node.mine();
    await w.c.round();
    expect({castOf(w.c)[0], castOf(w.c, 1)[0]}, {0, 2}, reason: 'control: one landed');
    expect(w.c.voteFault, 'qr_vote_unanswered', reason: 'the other may still land');
    w.chain.empty(425);
    await w.c.round();
    expect(w.c.voteFault, 'qr_vote_ballot_closed');
  });

  test('VS-R8-1: the second vote of a lock, given up with the first, is said not to be cast once the first has landed', () async {
    final w = wallet(voteCoins, seed: 0x28, lose: {1});
    await locked(w, unit: 1);
    await vote(w.c, prove: proverOf(1).prove);
    await w.c.round();
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c), unorderedEquals([0, 2]), reason: 'control: one of the two is cast');
    expect(w.c.votesQueued, 0, reason: 'control');
    expect(w.c.voteFault, isNotNull);
    expect(qrVoteFaultLine(w.c.voteFault!), contains('was not cast'));
    expect(qrVoteFaultLine(w.c.voteFault!), contains('Press Vote again'));
    w.chain.empty(425);
    await w.c.round();
    expect(w.c.voteFault, 'qr_vote_ballot_closed');
  });

  test('VS-R8-1 / VS-R8-4: the lock\'s second tag, when it goes first, is the one looked at; pressed again, the other is cast and nothing is left to say', () async {
    // The wallet's key fixes the order: the first seed from here whose lock shows its second tag first.
    late _Wallet w;
    for (var seed = 0x90;; seed += 2) {
      w = wallet(voteCoins, seed: seed, lose: {1});
      await locked(w, unit: 1);
      final ledger = w.c.sync.ledger, id = ledger.locks.live.single.id;
      if (qrVoteSecondFirst(sk: ledger.keys.sk, nk: ledger.keys.nk, id: id, epoch: ledger.locks.voteEpoch! + 1)) break;
    }
    await vote(w.c, prove: proverOf(1).prove);
    await w.c.round();
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c), [0, 2], reason: 'control: the second tag is cast');
    expect(w.c.voteFault, isNotNull);
    expect(w.c.voteFault, isNot('qr_vote_unanswered'), reason: 'that one has landed');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(await vote(w.c), 1, reason: 'control: the other goes');
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c), [2, 2], reason: 'control');
    expect(w.c.voteFault, isNull);
    w.chain.empty(425);
    await w.c.round();
    expect(w.c.voteFault, isNull);
  });

  test('VS-R8-4: when the first of two hand-ins with no answer lands, the later choice is said not to be cast', () async {
    final w = wallet(voteCoins, seed: 0x2c, lose: {1, 2}, drops: {2});
    await locked(w);
    await vote(w.c, prove: proverOf(1).prove);
    await w.c.round();
    expect(w.c.votesQueued, 0, reason: 'control: hold is given up');
    expect(await vote(w.c, choice: 'up', prove: proverOf(1).prove), 0, reason: 'control: no answer either');
    await w.c.round();
    expect(w.c.votesQueued, 0, reason: 'control: up is given up');
    expect(w.c.voteFault, 'qr_vote_unanswered');
    w.node.mine();
    await w.c.round();
    expect(castOf(w.c)[0], 2, reason: 'control: hold landed');
    expect(w.c.voteFault, isNotNull);
    expect(qrVoteFaultLine(w.c.voteFault!), contains('was not cast'));
    expect(qrVoteFaultLine(w.c.voteFault!), isNot(contains('may still land')), reason: 'hold spent what it would have spent');
  });

  testWidgets('VS-R8-3: after a press on two locks, what is over goes and what still holds stays', (tester) async {
    final w = wallet(voteCoins, seed: 0x2e, lose: {1});
    await tester.runAsync(() => locked(w, locks: 2));
    final p = proverOf(1);
    await pumpVortex(tester, w.c, prove: p.prove);
    await tap(tester, 'reserve-vote-submit', () => p.calls() == 2);
    expect(said(tester, 'reserve-vote-status'), contains('may still land'), reason: 'control: the first lock\'s vote');
    expect(said(tester, 'reserve-vote-status'), contains('could not be built'), reason: 'control: the second\'s');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('Nothing was sent')), reason: 'one was');
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect({castOf(w.c)[0], castOf(w.c, 1)[0]}, {0, 2}, reason: 'control: one lock\'s vote is on the chain');
    expect(w.c.votesUnanswered, 0, reason: 'control');
    expect(said(tester, 'reserve-vote-status'), isNot(contains('Nothing was sent')));
    expect(said(tester, 'reserve-vote-status'), isNot(contains('may still land')));
    expect(said(tester, 'reserve-vote-status'), contains('could not be built'), reason: 'the second lock\'s vote is still not cast');
    await tester.pumpWidget(const SizedBox());
  });

  // ---- C. the goal line says what is so now (CA-R8-F4, WH-R8-1, FUX-r8-P3-1, FUX-r8-P3-3) ----

  test('CA-R8-F4: when the coins fall short and the goal waits for the wallet\'s own coin, no step is promised in a few blocks', () async {
    final w = wallet(lockCoins, seed: 0x30, lose: {0}, drops: {0});
    await w.c.round();
    await lockOf(w.c);
    w.chain.empty(w.c.coinGoal!.heldUntil! - 1);
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('did not answer'), reason: 'control: the hold still runs');
    expect((await pay(w.c, w.to, half)).sent, hasLength(1), reason: 'control');
    w.node.mine();
    await w.c.round();
    for (var i = 0; i < 6 && !w.c.coinWaitsForCoin; i++) {
      w.chain.add();
      await w.c.round();
      expect(qrCoinGoalLine(w.c), isNot(contains('makes it again')), reason: 'block ${w.chain.height}');
    }
    expect(w.c.coinWaitsForCoin, isTrue, reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('waiting for coin of your own'));
    expect(qrCoinGoalLine(w.c), isNot(contains('makes it again')));
  });

  test('CA-R8-F4: when the coins fall short and none is on its way, no step is promised either', () async {
    final w = wallet(lockCoins, seed: 0x32, lose: {0}, drops: {0});
    await w.c.round();
    await lockOf(w.c);
    expect((await pay(w.c, w.to, half)).sent, hasLength(1), reason: 'control');
    await landAndAnchor(w.chain, w.node, w.c);
    w.chain.empty(w.c.coinGoal!.heldUntil! + 1);
    await w.c.round();
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the hold is over, and the drawn wait runs');
    expect(qrCoinGoalLine(w.c), contains('no node said yes'));
    expect(qrCoinGoalLine(w.c), isNot(contains('makes it again')));
    expect(qrCoinGoalLine(w.c), contains('do not cover'));
  });

  // A merging for a payment of 2 SHE whose second step the node refused.
  Future<_Wallet> stopped(int seed) async {
    final w = wallet(List.filled(12, _coin), seed: seed);
    await w.c.round();
    expect(await single(w.c, w.to, _she('2')), 'qr_spend_merging', reason: 'control');
    expect(w.c.coinGoal!.steps, greaterThan(1), reason: 'control: a second step follows');
    w.node.answerOf = (_) => const QrSubmitAnswer(false, 'mempool_full');
    for (var i = 0; i < 16 && w.c.coinGoal != null; i++) {
      await landAndAnchor(w.chain, w.node, w.c);
    }
    expect(w.c.coinFault, startsWith('qr_merge_failed:'), reason: 'control: the merging stopped');
    w.node.answerOf = null;
    return w;
  }

  test('WH-R8-1 / FUX-r8-P3-1: while a new merging for a payment runs, it is said, with what it keeps, and not that the one before it stopped', () async {
    final w = await stopped(0x34);
    expect(await single(w.c, w.to, _she('2')), 'qr_spend_merging', reason: 'control');
    expect(w.c.coinGoal, isNotNull, reason: 'control: it runs');
    expect(qrCoinGoalLine(w.c), isNot(contains('The merging stopped')));
    expect(qrCoinGoalLine(w.c), contains('Merging your coins'));
    expect(qrCoinGoalLine(w.c), contains('Keep the wallet open'));
    w.node.mine();
    await w.c.round();
    expect(w.c.coinKept, greaterThan(BigInt.zero), reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('of merged coin is kept'));
    expect(qrCoinGoalLine(w.c), contains('not in Spendable'));
    // Called off, the older trouble does not come back.
    await w.c.cancelCoinGoal();
    expect(qrCoinGoalLine(w.c), isNull);
  });

  test('WH-R8-1: beside the news of the user\'s own send, the coin a merging for a payment keeps is said all the same', () async {
    final w = wallet(List.filled(4, _coin), seed: 0x36, saved: sendGoal(0x36, half), prove: testProveBut({0}));
    await w.c.round();
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'), reason: 'control');
    expect(await single(w.c, w.to, _she('0.8')), 'qr_spend_merging', reason: 'control');
    w.node.mine();
    await w.c.round();
    final kept = w.c.coinKept;
    expect(kept, greaterThan(BigInt.zero), reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('your send was not handed in'));
    expect(qrCoinGoalLine(w.c), contains('of merged coin is kept'));
    expect(qrCoinGoalLine(w.c), contains('not in Spendable'));
    expect(qrCoinGoalLine(w.c), isNot(contains('this payment')), reason: 'it would read as the user\'s send');
  });

  test('FUX-r8-P3-3: a step made again is the same step: the line never counts past the plan', () async {
    // The node takes every merge and no block ever holds one.
    final w = wallet(lockCoins, seed: 0x38);
    await w.c.round();
    expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
    final lines = <String>{};
    w.c.addListener(() {
      if (w.c.coinGoal != null) lines.add(qrCoinGoalLine(w.c)!);
    });
    for (var i = 0; i < 200 && w.c.coinGoal != null; i++) {
      w.node.handed.clear();
      w.chain.add();
      await w.c.round();
      if (w.node.asked.length == 2) expect(qrCoinGoalLine(w.c) ?? '', contains('step 1 of 1'));
    }
    expect(w.node.asked, hasLength(3), reason: 'the step, and twice again: no more than two over the plan');
    expect(w.c.coinFault, 'qr_coins_stuck');
    expect(lines, isNotEmpty, reason: 'control');
    expect(lines, everyElement(contains('step 1 of 1')));
  });

  test('FUX-r8-P3-3: a goal in a wallet file whose count is past its plan is not said so', () async {
    final c = testController(testSync(keysOf(0x3a)), TestNode(testChainWith(keysOf(0x3a), [_coin])),
        saved: {...sendGoal(0x3a, half), 'step': 2});
    addTearDown(c.dispose);
    expect(c.coinGoal, isNotNull, reason: 'control');
    expect(qrCoinGoalLine(c), contains('Merging your coins'), reason: 'control');
    expect(qrCoinGoalLine(c), isNot(contains('of 1')));
  });

  // ---- D. a form's line goes with its own goal (FUX-r8-P3-2) ----

  // Another merging, that the Privacy VPN starts by itself with the page open.
  Future<void> topUp(WidgetTester tester, _Wallet w, BigInt amount) async {
    await tester.runAsync(() async {
      expect(await single(w.c, w.to, amount), 'qr_spend_merging', reason: 'control');
    });
    expect(w.c.coinGoal?.kind, 'coins', reason: 'control');
    await tester.pump();
  }

  testWidgets('FUX-r8-P3-2: "the wallet sends this by itself" does not come back on the Send form for another merging', (tester) async {
    final w = wallet(List.filled(20, _coin), seed: 0x3c, lose: {0});
    await tester.runAsync(() => w.c.round());
    await pumpSend(tester, w.c);
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '3');
    await tester.pump();
    await tap(tester, 'flow-send', () => w.node.asked.isNotEmpty);
    expect(said(tester, 'flow-send-result'), kQrSendMergingFirst, reason: 'control');
    await tester.runAsync(() => w.c.cancelCoinGoal());
    await tester.pump();
    expect(said(tester, 'flow-send-result'), isNull, reason: 'control');
    await topUp(tester, w, _she('0.8'));
    expect(said(tester, 'flow-send-result'), isNull);
    expect(said(tester, 'coin-goal'), contains('Merging your coins for this payment'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-r8-P3-2: nor does "the wallet hands the lock in by itself" on Vortex', (tester) async {
    final w = wallet(List.filled(20, _coin), seed: 0x3e, lose: {0});
    await tester.runAsync(() => w.c.round());
    await pumpVortex(tester, w.c);
    await tap(tester, 'reserve-lock', () => w.node.asked.isNotEmpty);
    expect(said(tester, 'reserve-lock-status'), kQrLockMerging, reason: 'control');
    await tester.runAsync(() => w.c.cancelCoinGoal());
    await tester.pump();
    expect(said(tester, 'reserve-lock-status'), isNull, reason: 'control');
    await topUp(tester, w, _she('0.8'));
    expect(said(tester, 'reserve-lock-status'), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  // ---- E. rules no test held: these pass on the code the lanes read, and fail when the rule goes ----

  group('guards', () {
    // Fails when a record of a vote with no answer is not let go once another vote stands in its place
    // (_judgeLostVotes, the look at `was`).
    test('VS-R8-4: a vote with no answer that a later press replaced is not said to be uncast when the ballot closes', () async {
      final w = wallet(voteCoins, seed: 0x40, lose: {1}, drops: {1});
      await locked(w);
      await vote(w.c, prove: proverOf(1).prove);
      await w.c.round();
      expect(w.c.voteFault, 'qr_vote_unanswered', reason: 'control: hold is given up');
      expect(await vote(w.c, choice: 'up'), 1, reason: 'control');
      w.node.mine();
      await w.c.round();
      expect(castOf(w.c)[0], 1, reason: 'control: up is cast');
      w.chain.empty(425);
      await w.c.round();
      expect(w.c.voteFault, isNull);
    });

    // Fails when qrCoinGoalLine asks whether a follow has taken the ledger back (c.sync.woundBack) in
    // place of whether the ledger is a tip's: that follow is over here.
    test('CA-R8-F5 / WH-R8-2: after a change of branch lost its link, the goal line gives no kept amount and no count of blocks', () async {
      final w = wallet(List.filled(20, _coin), seed: 0x42, hold: true);
      await w.c.round();
      expect((await pay(w.c, w.to, three)).merging, isTrue, reason: 'control');
      w.node.mine();
      w.chain.empty(27);
      final at = mark(w.chain);
      w.chain.empty(28);
      await w.c.round();
      expect(qrCoinGoalLine(w.c), allOf(contains('of merged coin is kept'), contains('in about')), reason: 'control: at the tip it gives both');
      rebranch(w.chain, at, 27, 13);
      w.node.onScan = dropAt33;
      await w.c.round();
      expect(w.c.sync.ledger.height, 32, reason: 'control: the new branch is read in part');
      expect(w.c.phase, QrWalletPhase.syncing, reason: 'control');
      expect(qrCoinGoalLine(w.c), contains('Merging your coins for your send'));
      for (final words in const ['in about', 'in the next block', 'of merged coin is kept']) {
        expect(qrCoinGoalLine(w.c), isNot(contains(words)));
      }
    });

    // Fails when that branch of the line always says that the step is on its way.
    test('CA-R8-F5 / FUX-r8-P3-4: in a change of branch, and after it lost its link, a step with no answer is still said to have none', () async {
      final w = wallet(List.filled(20, _coin), seed: 0x44, hold: true, lose: {0}, drops: {0});
      w.chain.empty(27);
      final at = mark(w.chain);
      w.chain.empty(28);
      await w.c.round();
      expect(await refusal(pay(w.c, w.to, three)), qrMergeUnanswered, reason: 'control');
      rebranch(w.chain, at, 27, 13);
      final seen = <String?>[];
      w.node.onScan = (from) async {
        seen.add(qrCoinGoalLine(w.c));
        await dropAt33(from);
      };
      await w.c.round();
      expect(w.c.sync.ledger.height, 32, reason: 'control');
      seen.add(qrCoinGoalLine(w.c));
      expect(seen, hasLength(greaterThan(1)), reason: 'control');
      expect(seen, everyElement(allOf(contains('did not answer'), contains('may still land'))));
      expect(seen, everyElement(isNot(contains('is on its way'))));
    });

    // Fails when a step's wait (nextAt) is set while the ledger is another branch read in part and the follow
    // is over (_goalStep, sync.woundBack in place of _branchUnread). How long it is held goes by its anchor, block 16, alone.
    test('WH-R8-2: a step that ends after a change of branch lost its link keeps its waits as they were at the tip', () async {
      final w = wallet(List.filled(20, _coin), seed: 0x46, hold: true);
      w.chain.empty(27);
      final at = mark(w.chain);
      w.chain.empty(28);
      await w.c.round();
      final gate = Completer<void>();
      var proofs = 0;
      final paying = pay(w.c, w.to, _she('3.4'), prove: (_) async {
        proofs += 1;
        if (proofs == 1) return Uint8List(0);
        await gate.future;
        throw QrError('qr_prover_failed');
      });
      await until(() => proofs == 2);
      expect(w.node.asked, hasLength(1), reason: 'control: the node took the first merge, the second is being proved');
      rebranch(w.chain, at, 27, 13);
      w.node.onScan = dropAt33;
      await w.c.round();
      expect(w.c.sync.ledger.height, 32, reason: 'control: the new branch is read in part, and the follow is over');
      gate.complete();
      expect((await paying).merging, isTrue, reason: 'control: the step stands on the merge the node took');
      expect(w.c.coinGoal?.heldUntil, 16 + qrAnchorMaxDepth);
      expect(w.c.coinGoal?.nextAt, 41);
    });

    // Fails when `unanswered` is not put back once the wallet file refused the step made again
    // (_goalStep, g.unanswered = before.unanswered).
    test('CA-R8-F5 / FUX-r8-P3-4: when the file does not take the step made again, the step before it is still one with no answer', () async {
      var failing = false, failed = false;
      final w = wallet(lockCoins, seed: 0x48, lose: {0}, drops: {0}, onSave: (state) {
        final goal = state['coinGoal'];
        if (!failing || goal is! Map || goal['unanswered'] != null) return;
        failing = false;
        failed = true;
        throw const FileSystemException('no space left on the device');
      });
      await w.c.round();
      await lockOf(w.c);
      w.chain.empty(w.c.coinGoal!.heldUntil! + 1);
      await w.c.round();
      failing = true;
      for (var i = 0; i < 6 && !failed; i++) {
        w.chain.add();
        await w.c.round();
      }
      expect(failed, isTrue, reason: 'control: the save of the step made again failed');
      expect(w.node.asked, hasLength(1), reason: 'control: nothing more was handed in');
      expect(qrCoinGoalLine(w.c), contains('no node said yes'));
      expect(qrCoinGoalLine(w.c), isNot(contains('is on its way')));
    });

    // Fails when qrHandInWhy has no words for it.
    test('CA-R8-F5: that a lock was not handed in because the wallet was not at the tip is said in words', () {
      expect(qrHandInWhy('qr_lock_not_at_tip'), contains('still reading the chain'));
    });

    // Fails when _votedLine keeps "No vote could be sent yet" whatever the wallet has cast since
    // (drop `c.votesQueued != v.queued`).
    testWidgets('FUX-r8-P3-4: with Vortex left open, "no vote could be sent yet" goes once the wallet has cast it', (tester) async {
      final w = wallet([qrLockUnits[0] + testLevy], seed: 0x4a);
      await tester.runAsync(() => locked(w));
      await pumpVortex(tester, w.c);
      await tap(tester, 'reserve-vote-submit', () => w.c.votesQueued == 1);
      expect(said(tester, 'reserve-vote-status'), contains('No vote could be sent yet'), reason: 'control: no coin pays the levy');
      await tester.runAsync(() async {
        mineCoin(w.chain, w.keys, testShe);
        for (var i = 0; i < 6 && w.c.votesQueued > 0; i++) {
          await landAndAnchor(w.chain, w.node, w.c);
        }
      });
      await tester.pump();
      expect(w.c.votesQueued, 0, reason: 'control: the wallet cast it');
      expect(said(tester, 'reserve-vote-status'), isNot(contains('Sent 0 votes')));
      expect(said(tester, 'reserve-vote-status'), isNot(contains('No vote could be sent yet')));
      await tester.pumpWidget(const SizedBox());
    });
  });
}
