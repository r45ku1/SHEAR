// Round 11 of the review lanes on what the wallet holds for a transaction it built (22 Dec 2026). The
// Owner's decision: the coins, the lock and the shares of every transaction the wallet built stay held,
// out of Spendable, until that transaction can no longer be mined; until then it is said that it may
// still land, and only after that it was not sent, made or cast. One rule for all of them: a send, a part
// of a send, a merge, a lock, a vote, a stake claim, a withdrawal and a claim of mined credit.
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
import 'package:shear_wallet/qr/qr_coin_plan.dart' show qrBackgroundIdleRounds, qrPayMaxTxs;
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode, qrEncodePayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_send_panel.dart' show QrSendPanel, kQrSendDone, qrParseShe;
import 'package:shear_wallet/qr/qr_spend.dart' show qrBuildSpend;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel, kQrLockDone;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrLedgerSnapshot, QrWalletLedger, qrAnchorMaxDepth, qrAnchorMinDepth, qrAnchorStep, qrNewestAnchor;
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

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final n = asked.length;
    if (!lose.contains(n)) return super.submit(item);
    answerOf?.call(n);
    asked.add(item);
    if (!drops.contains(n)) handed.add(item);
    throw QrError('qr_wallet_timeout');
  }
}

/// What the wallet of a case stands on: whether there is a network, and whether its file takes a save.
class _World {
  bool online = true;
  bool fileHangs = false;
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

  // A wallet with one coin of each of `coins`, all under an anchor at block 25; `saved` is a coin goal
  // as a wallet file holds it.
  _Wallet wallet(List<BigInt> coins,
      {required int seed, Set<int> lose = const {}, Set<int> drops = const {}, Object? saved, int idle = qrBackgroundIdleRounds}) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee]);
    final node = _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final world = _World();
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [if (world.online) const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (s) async {
        if (world.fileHangs) await Completer<void>().future;
        saves.add(s);
      },
      coinGoal: saved,
      pick: (_) => 0,
      backgroundIdleRounds: idle,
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
  Future<String> lockPi(_Wallet w) => refusal(w.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve));
  int lockOf(QrWalletController c) => c.sync.ledger.locks.live.single.position;
  Future<String> act(_Wallet w, String mode, {_Prove prove = testProve}) => refusal(w.c.reserve(
      mode: mode, lock: lockOf(w.c), choice: mode == 'vote' ? 'up' : null, fee: testLevy, book: testBook, prove: prove));
  Future<int> vote(_Wallet w, {String choice = 'hold', _Prove prove = testProve}) =>
      w.c.vote(lock: lockOf(w.c), choice: choice, fee: testLevy, book: testBook, prove: prove);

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

  // A wallet whose one lock (of pi SHE) an anchor holds at block `height`; its next hand-in is number 1.
  Future<void> locked(_Wallet w, {int height = 50}) async {
    await w.c.round();
    expect(await lockPi(w), 'done', reason: 'control');
    w.node.mine();
    await at(w, height);
    expect(w.c.sync.ledger.locks.live, hasLength(1), reason: 'control');
    expect(w.c.handedTxs, isEmpty, reason: 'control');
  }

  // One more coin of `value` for the wallet, from a mined claim: two blocks.
  void mineCoin(_Wallet w, BigInt value) {
    final file = testShares(keysOf(w.seed), 1, 0x62);
    w.chain.maker.importMinedShares(file.text);
    w.chain.add(credits: [
      {'amount': value + testLevy, 'commitment': file.cms.single},
    ]);
    w.chain.add(items: [qrBuildClaim(ledger: w.chain.maker, fee: testLevy, book: testBook).wireItem(Uint8List(0))]);
  }

  // A credit of 1 SHE for the wallet in the next block, from a shares file.
  Future<void> credit(_Wallet w) async {
    final file = testShares(keysOf(w.seed), 1, 0x66);
    await w.c.importMinedShares(file.text);
    w.chain.add(credits: [
      {'amount': testShe, 'commitment': file.cms.single},
    ]);
    await w.c.round();
    expect(w.c.claimableLeft, testShe, reason: 'control');
  }

  // A stranger's credit in the next block: the claim tree is another one from there on.
  void strangerCredit(TestChain chain) => chain.add(credits: [
        {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xee},
      ]);

  Future<String> claim(QrWalletController c) => refusal(c.claim(fee: testLevy, book: testBook, prove: testProve));

  // Another branch of the chain from its block now on ([rebranch]): what is kept for it here.
  List<QrLedgerSnapshot> mark(TestChain chain) => [for (final l in chain.ledgers) l.snapshot(light: true)];

  // The chain from block `fork` on is another branch, up to block `height`: its first block holds `items`,
  // or a credit of somebody else's.
  void rebranch(TestChain chain, List<QrLedgerSnapshot> at, int fork, int height, {List<Map<String, Object?>> items = const []}) {
    for (final (i, l) in chain.ledgers.indexed) {
      l.restore(at[i]);
    }
    chain.blocks.removeRange(fork, chain.blocks.length);
    if (items.isEmpty) {
      strangerCredit(chain);
    } else {
      chain.add(items: items);
    }
    chain.empty(height);
  }

  // A 'send' goal as a wallet file holds it, its merging done: the next round sends it.
  Map<String, Object?> sendGoal(int seed, String amount) => {
        'kind': 'send',
        'need': (_she(amount) + testLevy * BigInt.from(qrPayMaxTxs)).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'amount': _she(amount).toString(),
        'to': qrEncodePayCode(qrMainPayCode(keysOf(seed + 1), addressIndex: 0)),
        'waiting': <String>[],
      };

  final two = testShe * BigInt.two;
  final coin = _she('0.35');
  const built = 25;
  final last = _lastOf(built);
  final lockCoins = [_she('4'), two];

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

  Future<void> sendForm(WidgetTester tester, _Wallet w, String amount) async {
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), amount);
    await tester.pump();
    await tap(tester, 'flow-send', () => w.node.asked.isNotEmpty);
  }

  // ---- A. a Reserve action or a mined claim with no answer (CA-R11-F1, WH-R11-1, VS-R11-1, PA-R11-1, FUX-R11-2) ----

  test('CA-R11-F1 / WH-R11-1 / VS-R11-1 / FUX-R11-2: the coin of a vote with no answer is out of Spendable up to its last block, and free the block after', () async {
    final w = wallet(lockCoins, seed: 0x10, lose: {1}, drops: {1});
    await locked(w);
    final before = w.c.spendable!;
    expect(await act(w, 'vote'), 'qr_wallet_timeout', reason: 'control');
    expect(w.c.spendable, two, reason: 'the vote carries the lock\'s change in');
    expect(before, greaterThan(two), reason: 'control');
    expect([for (final t in w.c.handedTxs) t.kind], ['vote']);
    expect(w.c.locksFree, isEmpty, reason: 'its lock is held as its coin is');
    await at(w, _lastOf(50));
    expect(w.c.spendable, two);
    expect(w.c.handedTxs, hasLength(1));
    await at(w, _lastOf(50) + 1);
    expect(w.c.spendable, before);
    expect(w.c.handedTxs, isEmpty);
    expect(w.c.locksFree, hasLength(1));
  });

  test('PA-R11-1: a send made after a vote got no answer is paid with another coin', () async {
    final w = wallet([_she('4'), _she('0.6'), two], seed: 0x12, lose: {1});
    await locked(w);
    List<int>? spent;
    expect(await act(w, 'vote', prove: (inputs) {
      spent = w.c.handedTxs.last.spent;
      return testProve(inputs);
    }), 'qr_wallet_timeout', reason: 'control');
    expect(spent, hasLength(1), reason: 'control');
    expect(await pay(w, '0.5'), 'done', reason: 'control');
    expect(w.c.handedTxs.last.kind, 'send', reason: 'control');
    expect(w.c.handedTxs.last.spent, isNot(contains(spent!.single)));
  });

  test('PA-R11-1: a vote with no answer is cast again with the coin it named first, though a smaller one is there by then', () async {
    final w = wallet(lockCoins, seed: 0x14, lose: {1}, drops: {1});
    await locked(w);
    List<int>? first;
    expect(await vote(w, prove: (inputs) {
      first ??= w.c.handedTxs.last.spent;
      return testProve(inputs);
    }), 0, reason: 'control: no answer came back');
    mineCoin(w, _she('0.1'));
    w.chain.empty(w.chain.height + qrAnchorMinDepth + qrAnchorStep);
    await w.c.round();
    expect(w.node.asked, hasLength(3), reason: 'control: the lock, the vote, and the vote again');
    final again = w.c.handedTxs.single;
    expect(again.kind, 'vote', reason: 'control');
    expect(again.spent, first);
    expect(w.c.sync.ledger.notes.where((n) => n.spentAt == null && n.value == _she('0.1')), hasLength(1), reason: 'control: a smaller coin is there');
  });

  test('CA-R11-F1: a vote with no answer whose next try cannot be proved is still held, and the vote that lands is known', () async {
    final w = wallet(lockCoins, seed: 0x16, lose: {1});
    await locked(w);
    var proofs = 0;
    await vote(w, prove: (_) async {
      proofs += 1;
      if (proofs > 1) throw QrError('qr_prover_failed');
      return Uint8List(0);
    });
    await w.c.round();
    expect(proofs, 2, reason: 'control: it was tried again');
    expect(w.c.handedTxs, hasLength(1));
    expect(w.c.spendable, two);
    w.node.mine();
    await w.c.round();
    expect(w.c.sync.ledger.locks.live.single.cast[0], 2, reason: 'control: the first hand-in landed');
    expect(w.c.handedTxs, isEmpty);
    expect(w.c.waitingLost, 0);
  });

  test('VS-R11-1: closed while the vote was with the node, the wallet opens with its coin and its lock held', () async {
    final w = wallet(lockCoins, seed: 0x18);
    await locked(w);
    Map<String, Object?>? file;
    w.node.answerOf = (_) {
      file = w.saves.last;
      return const QrSubmitAnswer(true, null);
    };
    expect(await act(w, 'vote'), 'done', reason: 'control');
    final c = reopen(w, file!);
    await at(w, 50, c: c);
    expect(c.spendable, two);
    expect(c.locksFree, isEmpty);
  });

  test('CA-R11-F1 / WH-R11-1 / FUX-R11-2: the shares of a mined claim with no answer are held up to its last block, and free the block after', () async {
    final w = wallet([two], seed: 0x1a, lose: {0}, drops: {0});
    await w.c.round();
    await credit(w);
    final made = w.chain.height;
    expect(await claim(w.c), 'qr_wallet_timeout', reason: 'control');
    expect(w.c.claimNext, isEmpty);
    expect(w.c.claimableLeft, BigInt.zero);
    expect(qrClaimingLine(w.c), contains('may still land'));
    strangerCredit(w.chain);
    await at(w, made + qrAnchorMaxDepth);
    expect(w.c.claimNext, isEmpty);
    await at(w, made + qrAnchorMaxDepth + 1);
    expect(w.c.claimableLeft, testShe);
    expect(qrClaimingLine(w.c), isNull);
  });

  // ---- B. what a change of branch or another transaction does (CA-R11-F2, WH-R11-2) ----

  test('CA-R11-F2: a send whose block a change of branch took back is held again, and waits for its block', () async {
    final w = wallet([two, two], seed: 0x20);
    await w.c.round();
    final from = mark(w.chain);
    expect(await pay(w, '0.5'), 'done', reason: 'control');
    w.node.mine();
    await w.c.round();
    expect(w.c.handedTxs, isEmpty, reason: 'control: it landed');
    rebranch(w.chain, from, built, 28);
    await w.c.round();
    expect(w.c.sync.ledger.height, 28, reason: 'control: the wallet went over to the new branch');
    expect(testHeld(w.payee), BigInt.zero, reason: 'control: which does not hold the send');
    expect(w.c.spendable, two);
    expect(w.c.waitingTxs, hasLength(1));
    await at(w, last + 1);
    expect(w.c.spendable, two + two);
  });

  test('WH-R11-2: once another transaction spent one of its two coins, a send is over at once: its other coin is free, and it is said that it was not sent', () async {
    final w = wallet([two, two], seed: 0x22);
    await w.c.round();
    expect(await pay(w, '3'), 'done', reason: 'control');
    final spent = w.c.handedTxs.single.spent;
    expect(spent, hasLength(2), reason: 'control');
    // The same seed on another device.
    final other = qrBuildSpend(ledger: w.chain.maker, to: w.to, amount: _she('0.5'), fee: testLevy, book: testBook, positions: [spent.first]);
    w.node.handed.clear();
    w.chain.add(items: [other.wireItem(Uint8List(0))]);
    await w.c.round();
    expect(w.c.waitingLost, 1, reason: 'control');
    expect(w.c.handedTxs, isEmpty, reason: 'control');
    expect(w.c.spendable, two);
    expect(qrHoldLine(w.c), allOf(contains('was not sent'), isNot(contains('may still land'))));
  });

  // ---- C. nothing is kept of what no node had (WH-R11-3), and the save does not hold a send up ----

  test('WH-R11-3: a send that reached no node is not in the wallet file any more when it is refused', () async {
    final w = wallet([two, two], seed: 0x24);
    await w.c.round();
    final gate = Completer<void>();
    var proofs = 0;
    final paying = pay(w, '0.5', prove: (_) async {
      proofs += 1;
      await gate.future;
      return Uint8List(0);
    });
    await until(() => proofs == 1);
    w.world.online = false;
    await w.c.resume();
    gate.complete();
    expect(await paying, 'qr_send_unreached', reason: 'control');
    expect(w.node.asked, isEmpty, reason: 'control');
    final c = reopen(w, w.saves.last);
    await at(w, built, c: c);
    expect(c.handedTxs, isEmpty);
    expect(c.spendable, two + two);
    expect(qrHoldLine(c), isNull);
  });

  test('the save before the hand-in does not hold a send up when the wallet file does not answer, and it is made again after', () async {
    final w = wallet([two, two], seed: 0x26);
    await w.c.round();
    w.world.fileHangs = true;
    expect(await pay(w, '0.5').timeout(const Duration(seconds: 9)), 'done');
    expect(w.node.handed, hasLength(1));
    w.world.fileHangs = false;
    await w.c.round();
    final c = reopen(w, w.saves.last);
    await at(w, built, c: c);
    expect(c.spendable, two);
    expect(c.handedTxs, hasLength(1));
  });

  // ---- D. votes, stake claims and withdrawals say until when (VS-R11-2), and end with their epoch (VS-R11-3) ----

  test('VS-R11-2: a vote with no answer that was given up is said to be one that may still land only while a block can take it', () async {
    final w = wallet([_she('6'), two, two], seed: 0x30, lose: {1}, drops: {1});
    await locked(w);
    var proofs = 0;
    await vote(w, prove: (_) async {
      proofs += 1;
      if (proofs > 1) throw QrError('qr_prover_failed');
      return Uint8List(0);
    });
    await w.c.round();
    expect(w.c.voteFault, 'qr_vote_unanswered', reason: 'control');
    expect(qrHoldLine(w.c), allOf(contains('a vote'), contains('may still land until block ${_lastOf(50)}'), contains('minutes')));
    await at(w, _lastOf(50));
    expect(w.c.voteFault, 'qr_vote_unanswered');
    await at(w, _lastOf(50) + 1);
    expect(w.c.voteFault, 'qr_vote_dropped', reason: 'it was not cast, and can be asked for again');
    expect(qrHoldLine(w.c), isNull, reason: 'that is said once');
    w.chain.empty(200);
    await w.c.round();
    expect(w.c.voteFault, isNot('qr_vote_unanswered'));
  });

  test('VS-R11-2: a vote the node took and no block brought is said not to be cast, once none can', () async {
    final w = wallet(lockCoins, seed: 0x32);
    await locked(w);
    expect(await vote(w), 1, reason: 'control');
    w.node.handed.clear();
    await at(w, _lastOf(50));
    expect(qrHoldLine(w.c), isNull);
    await at(w, _lastOf(50) + 1);
    expect(qrHoldLine(w.c), allOf(contains('a vote'), contains('was not cast')));
    // Until the user votes again.
    expect(await vote(w), 1, reason: 'control');
    expect(qrHoldLine(w.c), isNull);
  });

  test('VS-R11-2: a stake claim with no answer is held as a vote is, and says until when; it can be asked for again', () async {
    final w = wallet(lockCoins, seed: 0x34, lose: {1}, drops: {1});
    await locked(w, height: 72);
    expect(await act(w, 'claim'), 'qr_wallet_timeout', reason: 'control');
    expect(w.c.locksFree, isEmpty);
    expect(qrHoldLine(w.c), allOf(contains('a stake claim'), contains('may still land until block ${_lastOf(72)}')));
    expect(await act(w, 'vote'), 'qr_reserve_on_the_way', reason: 'nothing else is done with its lock');
    expect(await act(w, 'claim'), 'done');
    expect(w.c.handedTxs, hasLength(1), reason: 'the two spend the same lock: one of them at most can land');
  });

  // A record as the wallet file has it: a withdrawal needs an epoch that is over, with every claim made.
  test('VS-R11-2: a withdrawal with no answer says until when it may still land', () async {
    final w = wallet(lockCoins, seed: 0x36);
    await locked(w);
    expect(await act(w, 'vote'), 'done', reason: 'control');
    await w.c.saveState();
    final file = jsonDecode(jsonEncode(w.saves.last)) as Map<String, Object?>;
    ((file['handed'] as List).last as Map<String, Object?>)
      ..['kind'] = 'withdraw'
      ..['spent'] = <int>[]
      ..remove('waiting');
    final c = reopen(w, testSealed(file));
    await at(w, 50, c: c);
    expect(qrHoldLine(c), allOf(contains('a withdrawal'), contains('may still land until block ${_lastOf(50)}')));
  });

  test('VS-R11-3: a vote whose ballot is over is not on its way any more: its lock is free for the next ballot', () async {
    final w = wallet([_she('6'), two, two], seed: 0x38);
    await locked(w, height: 415);
    expect(await vote(w), 1, reason: 'control');
    w.node.handed.clear();
    await at(w, 420);
    expect(w.c.locksFree, isEmpty, reason: 'block 420 could hold it');
    await at(w, 425);
    expect(w.c.sync.ledger.locks.voteEpoch, 1, reason: 'control');
    expect(w.c.locksFree, hasLength(1));
    expect(w.c.handedTxs, isEmpty);
  });

  // ---- E. one true line for each transaction (FUX-R11-1, 3, 4) ----

  testWidgets('FUX-R11-1: once the part with no answer has landed, the form still says how much of a split send was not sent', (tester) async {
    final w = wallet(List.filled(6, coin), seed: 0x40, lose: {1});
    await tester.runAsync(() => w.c.round());
    await sendForm(tester, w, '2');
    expect(w.node.asked, hasLength(2), reason: 'control: the third part was not handed in');
    expect(said(tester, 'flow-send-result'), contains('nothing after it was sent'), reason: 'control');
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    final went = testHeld(w.payee);
    expect(went, allOf(greaterThan(BigInt.zero), lessThan(two)), reason: 'control');
    expect(find.textContaining('may still land'), findsNothing);
    expect(find.textContaining('was not sent'), findsWidgets);
    expect(said(tester, 'coin-hold'), contains('your send of 2 SHE'));
    // It stays, also past the last block of the parts, until the user sends again.
    await go(tester, w, last + 1);
    expect(find.textContaining('was not sent'), findsWidgets);
    await tester.runAsync(() async => expect(await pay(w, '0.1'), 'done', reason: 'control'));
    await tester.pump();
    expect(find.textContaining('was not sent'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R11-1: when the first part is the one with no answer, the form says that the rest was not sent', (tester) async {
    final w = wallet(List.filled(6, coin), seed: 0x42, lose: {0});
    await tester.runAsync(() => w.c.round());
    await sendForm(tester, w, '1.3');
    expect(w.node.asked, hasLength(1), reason: 'control');
    expect(find.textContaining('was not sent'), findsWidgets);
    expect(find.textContaining('may still land'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  test('FUX-R11-1: the wallet opened again still says which part of a split send went and which did not', () async {
    final w = wallet(List.filled(6, coin), seed: 0x44, lose: {1});
    await w.c.round();
    expect(await pay(w, '2'), startsWith('qr_pay_partial:'), reason: 'control');
    w.node.mine();
    await w.c.round();
    await w.c.saveState();
    final c = reopen(w, w.saves.last);
    await at(w, 27, c: c);
    expect(qrHoldLine(c), allOf(contains('your send of 2 SHE'), contains('was not sent'), isNot(contains('may still land'))));
  });

  testWidgets('FUX-R11-3: "Sent. The node has it." goes once no block can hold the send', (tester) async {
    final w = wallet([two, two], seed: 0x46);
    await tester.runAsync(() => w.c.round());
    await sendForm(tester, w, '0.5');
    expect(said(tester, 'flow-send-result'), kQrSendDone, reason: 'control');
    w.node.handed.clear();
    await go(tester, w, last);
    expect(said(tester, 'flow-send-result'), kQrSendDone, reason: 'it may still land');
    await go(tester, w, last + 1);
    expect(said(tester, 'coin-hold'), contains('was not sent'), reason: 'control');
    expect(find.textContaining('The node has it'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('FUX-R11-3: "Locked. The node has it." goes once no block can hold the lock', (tester) async {
    final w = wallet(lockCoins, seed: 0x48);
    await tester.runAsync(() => w.c.round());
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'reserve-lock', () => w.node.asked.isNotEmpty);
    expect(said(tester, 'reserve-lock-status'), kQrLockDone, reason: 'control');
    w.node.handed.clear();
    await go(tester, w, last + 1);
    expect(said(tester, 'coin-hold'), contains('was not made'), reason: 'control');
    expect(find.textContaining('The node has it'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test('FUX-R11-4: closed while it sent by itself and opened again, the wallet does not say that the send may have gone once it was not sent', () async {
    final w = wallet([two, two], seed: 0x4a, drops: {0}, saved: sendGoal(0x4a, '0.5'));
    Map<String, Object?>? file;
    w.node.answerOf = (_) {
      file = w.saves.last;
      return const QrSubmitAnswer(true, null);
    };
    await w.c.round();
    expect(file, isNotNull, reason: 'control: it was handed in');
    w.node.handed.clear();
    final c = reopen(w, file!);
    await at(w, 41, c: c);
    expect(qrCoinGoalLine(c), contains('may have gone'), reason: 'control');
    await at(w, last + 1, c: c);
    expect(qrHoldLine(c), contains('was not sent'), reason: 'control');
    expect(qrCoinGoalLine(c) ?? '', isNot(contains('may have gone')));
  });

  test('FUX-R11-4: nor once a block brought it', () async {
    final w = wallet([two, two], seed: 0x4c, saved: sendGoal(0x4c, '0.5'));
    Map<String, Object?>? file;
    w.node.answerOf = (_) {
      file = w.saves.last;
      return const QrSubmitAnswer(true, null);
    };
    await w.c.round();
    w.node.mine();
    final c = reopen(w, file!);
    await at(w, 26, c: c);
    expect(testHeld(w.payee), _she('0.5'), reason: 'control');
    expect(qrCoinGoalLine(c), isNull);
    expect(qrHoldLine(c), isNull);
  });

  // ---- F. the wallet's own merging (FUX-R11-5, FUX-R11-6) ----

  test('FUX-R11-5: a merge the node took that no block holds is not counted on once its block has gone by: no send or lock is promised for the next block', () async {
    final w = wallet([two, _she('0.6'), _she('0.6')], seed: 0x50);
    await w.c.round();
    expect(await lockPi(w), 'qr_lock_merging', reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('hands the lock in by itself from block 41'), reason: 'control: in time, it is');
    w.node.handed.clear();
    for (final height in [45, last]) {
      await at(w, height);
      expect(w.c.coinGoal?.readyAt, isNull, reason: 'control');
      expect(w.c.coinStepUnanswered, isFalse, reason: 'control');
      expect(qrCoinGoalLine(w.c), isNot(contains('in the next block')), reason: 'block $height');
      expect(qrCoinGoalLine(w.c), contains('no block holds step 1 of 1 yet'), reason: 'block $height');
    }
  });

  test('FUX-R11-6: a merge of the wallet\'s own with no answer: the home card says why Spendable is lower for as long, also after the wallet was opened again', () async {
    final w = wallet(List.filled(12, coin), seed: 0x52, lose: {0}, drops: {0}, idle: 1);
    for (var i = 0; i < 4 && w.node.asked.isEmpty; i++) {
      await w.c.round();
    }
    expect(w.c.handedTxs.single.kind, 'merge', reason: 'control');
    expect(w.c.spendable, coin * BigInt.from(10), reason: 'control');
    expect(qrSelfMergeLine(w.c), isNotNull);
    await w.c.saveState();
    final c = reopen(w, w.saves.last);
    await at(w, 40, c: c);
    expect(c.spendable, coin * BigInt.from(10), reason: 'control');
    expect(qrSelfMergeLine(c), isNotNull);
    await at(w, last + 1, c: c);
    expect(qrSelfMergeLine(c), isNull);
  });

  // ---- rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when a held vote's lock and coin cannot be used by its own next try (reserve() refusing it as
    // on its way): a wallet with one coin could then never cast it again.
    test('a wallet with one coin casts a vote with no answer again', () async {
      final w = wallet([_she('4')], seed: 0x60, lose: {1}, drops: {1});
      await locked(w);
      expect(await vote(w), 0, reason: 'control: no answer came back');
      await w.c.round();
      expect(w.node.asked, hasLength(3));
      expect(w.c.votesQueued, 0);
      w.node.mine();
      await w.c.round();
      expect(w.c.sync.ledger.locks.live.single.cast[0], 2);
    });

    // Fails when _sendLock hands the lock in without the save before it.
    test('CA-R11-F3 (a): closed while the node has a lock and has not answered yet, the wallet opens with its coins held', () async {
      final w = wallet(lockCoins, seed: 0x62);
      await w.c.round();
      Map<String, Object?>? file;
      w.node.answerOf = (_) {
        file = w.saves.last;
        return const QrSubmitAnswer(true, null);
      };
      expect(await lockPi(w), 'done', reason: 'control');
      final c = reopen(w, file!);
      await at(w, built, c: c);
      expect([for (final t in c.handedTxs) t.kind], ['lock']);
      expect(c.spendable, w.c.spendable);
      expect(c.spendable, lessThan(_she('6')), reason: 'control');
    });

    // Fails when _sendBuilt hands the parts in without the save before the first.
    test('CA-R11-F3 (a): closed while the node has the first part of a send, the wallet opens with the coins of every part held', () async {
      final w = wallet(List.filled(6, coin), seed: 0x64);
      await w.c.round();
      Map<String, Object?>? file;
      w.node.answerOf = (n) {
        if (n == 0) file = w.saves.last;
        return const QrSubmitAnswer(true, null);
      };
      expect(await pay(w, '1.3'), 'done', reason: 'control');
      expect(w.node.asked, hasLength(greaterThan(1)), reason: 'control');
      final c = reopen(w, file!);
      await at(w, built, c: c);
      expect(c.handedTxs, hasLength(w.node.asked.length));
      expect(c.spendable, w.c.spendable);
    });

    // Fails when the fault of a send that went in part goes on saying that its unanswered part may still
    // land (coinFault without its look at the 'qr_goal_partial:' part).
    test('CA-R11-F3 (b) / FUX-R11-7: a send the wallet made by itself, its second part lost: may still land up to its last block, and only then that no block took it', () async {
      final w = wallet(List.filled(3, coin), seed: 0x66, lose: {1}, drops: {1}, saved: sendGoal(0x66, '0.8'));
      await w.c.round();
      expect(w.node.asked, hasLength(2), reason: 'control');
      await at(w, last);
      expect(qrCoinGoalLine(w.c), contains('may still land'));
      await at(w, last + 1);
      expect(qrCoinGoalLine(w.c), allOf(contains('none can any more'), isNot(contains('may still land'))));
    });

    // Fails when the same is left out for 'qr_merge_failed:'.
    test('CA-R11-F3 (b) / FUX-R11-7: a later merging step with no answer: may still land up to its last block, and only then that no block took it', () async {
      final small = _she('0.3');
      final w = wallet([two, small, small, small, small], seed: 0x68, lose: {2}, drops: {2});
      await w.c.round();
      expect(await lockPi(w), 'qr_lock_merging', reason: 'control');
      expect(w.node.asked, hasLength(2), reason: 'control: two merges in the first step');
      w.node.mine();
      for (var i = 0; i < 40 && w.node.asked.length < 3; i++) {
        w.chain.add();
        await w.c.round();
      }
      expect(w.node.asked, hasLength(3), reason: 'control: one in the second');
      expect(w.c.coinFault, startsWith('qr_merge_failed:'), reason: 'control');
      final end = _lastOf(w.chain.height);
      await at(w, end);
      expect(qrCoinGoalLine(w.c), contains('may still land'));
      await at(w, end + 1);
      expect(qrCoinGoalLine(w.c), allOf(contains('none can any more'), isNot(contains('may still land'))));
    });

    // Fails when a send said not to be sent stays so whatever the chain shows (_look without its look at
    // the notes of a transaction whose last block has gone by).
    test('CA-R11-F3 (c): a send said not to be sent, that a change of branch brings all the same, is one that went', () async {
      final w = wallet([two, two], seed: 0x6a);
      await w.c.round();
      expect(await pay(w, '0.5'), 'done', reason: 'control');
      final item = w.node.handed.single;
      w.node.handed.clear();
      await at(w, last - 1);
      final from = mark(w.chain);
      await at(w, last + 1);
      expect(w.c.lapsedTxs, hasLength(1), reason: 'control');
      rebranch(w.chain, from, last - 1, last + 3, items: [item]);
      await w.c.round();
      expect(testHeld(w.payee), _she('0.5'), reason: 'control: it landed in block $last');
      expect(w.c.lapsedTxs, isEmpty);
      expect(qrHoldLine(w.c), isNull);
      expect(w.c.waitingLost, 0);
    });

    // Fails when a claim is held for 73 blocks past its own block whatever the claim tree does
    // (_lastUnderAnchors without its look at `changed`), and, opened again, when the saved hold does not
    // say that it is a claim's (QrAnchorHold.toJson without 'claim'). While no credit has come at all:
    // qr_hold_r12_test.dart, WH-R12-2.
    for (final (i, opened) in const [false, true].indexed) {
      test('WH-R11-4: while no credit comes the shares of a claim are held on${opened ? ', by a wallet opened again too' : ''}: up to 73 past the last block with its claim tree', () async {
        final w = wallet([two], seed: 0x6c + 2 * i);
        await w.c.round();
        await credit(w);
        final made = w.chain.height;
        expect(await claim(w.c), 'done', reason: 'control');
        w.node.handed.clear();
        await at(w, made + 1);
        await w.c.saveState();
        final c = opened ? reopen(w, w.saves.last) : w.c;
        w.chain.empty(made + 39);
        strangerCredit(w.chain);
        await at(w, made + 39 + qrAnchorMaxDepth, c: c);
        expect(c.claimableLeft, BigInt.zero);
        await at(w, made + 39 + qrAnchorMaxDepth + 1, c: c);
        expect(c.claimableLeft, testShe);
      });
    }

    // Fails when the mark of a replaced choice is not kept in the wallet file (_votesJson, or
    // _restoreLostVote).
    test('VS-R11-4: opened again, the wallet does not say that a choice the user replaced was not cast', () async {
      final w = wallet([_she('6'), two, two], seed: 0x70, lose: {2}, drops: {2});
      await locked(w);
      expect(await vote(w), 1, reason: 'control');
      w.node.mine();
      await at(w, w.chain.height + qrAnchorMinDepth + qrAnchorStep);
      expect(w.c.sync.ledger.locks.live.single.cast[0], 2, reason: 'control: hold is cast');
      var proofs = 0;
      expect(
          await vote(w, choice: 'up', prove: (_) async {
            proofs += 1;
            if (proofs > 1) throw QrError('qr_prover_failed');
            return Uint8List(0);
          }),
          0,
          reason: 'control: no answer');
      await w.c.round();
      expect(await vote(w), 0, reason: 'control: hold stands, there is nothing to cast');
      expect(w.c.voteFaults, isEmpty, reason: 'the wallet looks after hold: there is nothing to press for');
      expect(qrHoldLine(w.c), contains('may still land'), reason: 'control: up may');
      final c = reopen(w, w.saves.last);
      await at(w, 425, c: c);
      expect(c.sync.ledger.locks.live.single.cast[0], 2, reason: 'control');
      expect(c.voteFault, isNull);
    });
  });
}
