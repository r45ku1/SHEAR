// Round 10 of the review lanes on automatic coin control and the stutter fixes (22 Dec 2026). Each
// case is a finding of a lane, stated as the user would meet it, over the real QrWalletController
// and QrWalletSync with blocks the test makes (support/qr_test_chain.dart) and a stand-in node and
// prover. Every case here builds with the code as the lanes read it, so each one that fails there
// fails on what the wallet does, not on a name it lacks. The cases of the group `guards` hold a rule
// no test held, and name the change they fail on.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart' show qrParseShe;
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
/// Once [gone] it answers nothing.
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.lose = const {}, this.drops = const {}});
  final Set<int> lose;
  final Set<int> drops;
  Future<void> Function(int from)? onScan;
  bool gone = false;

  @override
  Future<QrWalletStatus> hello() async => gone ? throw const SocketException('reset') : await super.hello();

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

Uint8List _good(Uint8List header) => Uint8List(32)..[31] = 1;

/// A wallet that hashes the work of headers, and finds each good. Its clock stands at `now`.
QrWalletSync _hashing(QrWalletKeys keys, {BigInt? now, QrCheckpoint? checkpoint}) =>
    QrWalletSync(ledger: testLedger(keys), genesis: testRegtest.genesis, hash: _good, nowMs: () => now ?? testNow, checkpoint: checkpoint);

/// The time of the block at `height` of a test chain.
BigInt _timeOf(int height) => testStart + BigInt.from(90000 * height);

/// The blocks of `chain` as they stand, served by a node of their own.
TestChain _copyOf(TestChain chain) => TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks);

Future<void> _dropAt33(int from) async {
  if (from == 33) throw const SocketException('reset');
}

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrPayCode payeeOf(int seed) => qrMainPayCode(keysOf(seed + 1), addressIndex: 0);

  // The controller over a new ledger of `keys` and one node of the user's own; `saves` gets the states
  // written, `votes` and `saved` are the votes and the goal a wallet file holds.
  QrWalletController over(QrWalletKeys keys, TestNode node, {Object? saved, Object? votes, int Function(int max)? pick, List<Map<String, Object?>>? saves, Future<Uint8List> Function(Map<String, Object?> inputs)? prove}) {
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (s) async => saves?.add(s),
      pick: pick ?? (_) => 0,
      coinGoal: saved,
      votes: votes,
      voteBook: testBook,
      voteProve: prove ?? testProve,
    );
    addTearDown(c.dispose);
    return c;
  }

  _Wallet wallet(List<BigInt> coins,
      {required int seed, Set<int> lose = const {}, Set<int> drops = const {}, Object? saved, int Function(int max)? pick, Future<Uint8List> Function(Map<String, Object?> inputs)? prove}) {
    final keys = keysOf(seed);
    final chain = testChainWith(keys, coins);
    final node = _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final c = over(keys, node, saved: saved, pick: pick, saves: saves, prove: prove);
    return (keys: keys, chain: chain, node: node, c: c, to: payeeOf(seed), saves: saves);
  }

  // The votes the wallet file holds, read back.
  List<Map<String, dynamic>> votesIn(_Wallet w) => (jsonDecode(jsonEncode(w.saves.last['votes'])) as List).cast<Map<String, dynamic>>();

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

  // Block after block, each holding what the node took, until `done`.
  Future<void> mineUntil(_Wallet w, bool Function() done) async {
    for (var i = 0; i < 80 && !done(); i++) {
      w.node.mine();
      await w.c.round();
    }
    expect(done(), isTrue, reason: 'control');
  }

  // Another branch of the chain from its block now on ([rebranch]): what is kept for it here.
  List<QrLedgerSnapshot> mark(TestChain chain) => [for (final l in chain.ledgers) l.snapshot(light: true)];

  // The chain from block `fork` on is `blocks` blocks of another branch after its first, that first with
  // a credit of somebody else's in it.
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
      c.vote(lock: c.sync.ledger.locks.live.first.position, choice: choice, fee: testLevy, book: testBook, prove: prove);

  // A prover that builds the first `good` proofs and none after.
  _Prove proverOf(int good) {
    var calls = 0;
    return (_) async {
      calls += 1;
      if (calls > good) throw QrError('qr_prover_failed');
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

  final half = _she('0.5');
  final lockCoins = [_she('2'), _she('0.6'), _she('0.6')], voteCoins = [_she('6'), _she('2'), _she('2')];

  // What the chain shows cast under the lock's two tags (2 is hold, 1 up).
  List<int> castOf(QrWalletController c) => c.sync.ledger.locks.live.first.cast;

  // ---- A, B. the known tip (CA-R10-F1, WH-R10-1, CA-R10-F2) ----

  // Three nodes that are not the user's own, so the wallet hashes the work of their headers: `a` serves
  // `chain`, `b` and `last` serve `behind`. All are at block 28, and the wallet has read `a`.
  Future<({TestChain chain, TestChain behind, _RigNode a, _RigNode b, QrWalletController c})> threeNodes(int seed,
      {BigInt? now, Duration Function()? clock}) async {
    final keys = keysOf(seed);
    final chain = testChainWith(keys, [_coin])..empty(28);
    final behind = _copyOf(chain);
    final a = _RigNode(chain), b = _RigNode(behind), last = _RigNode(behind);
    final at = {
      const QrNodeAddress('node-a.example', 30604): a,
      const QrNodeAddress('node-b.example', 30604): b,
      const QrNodeAddress('node-c.example', 30604): last,
    };
    final c = QrWalletController(
        sync: _hashing(keys, now: now), nodes: () => at.keys.toList(), connect: (to) async => at[to]!, save: (_) async {}, clock: clock);
    addTearDown(c.dispose);
    await c.round();
    expect(c.node?.host, 'node-a.example', reason: 'control');
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    return (chain: chain, behind: behind, a: a, b: b, c: c);
  }

  test('CA-R10-F1 / WH-R10-1: headers hashed and good below one ahead of the wallet\'s clock are a known tip all the same', () async {
    final w = await threeNodes(0x10, now: _timeOf(39));
    w.chain.empty(40);
    w.behind.blocks.addAll(w.chain.blocks.sublist(28, 36));
    await w.c.round();
    expect(w.c.lastFault, 'block_time_ahead', reason: 'control: block 40 was refused');
    expect(w.c.sync.ledger.height, 36, reason: 'control: the next node was followed to its tip');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'the work up to block 39 was hashed and good');
    expect(w.c.spendable, isNull);
    w.behind.blocks.addAll(w.chain.blocks.sublist(36, 39));
    await w.c.round();
    expect(w.c.sync.ledger.height, 39, reason: 'control');
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.spendable, _coin);
  });

  test('CA-R10-F1 / WH-R10-1: a follow says how far the work was good when a later header of the same range is refused', () async {
    final keys = keysOf(0x12);
    final chain = testChainWith(keys, [testShe])..empty(28);
    final sync = _hashing(keys, now: _timeOf(39));
    expect((await sync.follow(TestNode(chain), work: QrWorkPolicy.trustedNode())).height, 28, reason: 'control');
    chain.empty(40);
    final r = await sync.follow(TestNode(chain), work: QrWorkPolicy.every());
    expect(r.reason, 'block_time_ahead', reason: 'control');
    expect(r.worked, 39);
  });

  test('CA-R10-F1: and when the hash of a later header of the same range throws', () async {
    final keys = keysOf(0x14);
    final chain = testChainWith(keys, [testShe])..empty(28);
    final sync = _hashing(keys);
    expect((await sync.follow(TestNode(chain), work: QrWorkPolicy.trustedNode())).height, 28, reason: 'control');
    chain.empty(40);
    var hashed = 0;
    sync.hashOff = (header) async {
      hashed += 1;
      if (hashed > 6) throw StateError('the hash stopped');
      return _good(header);
    };
    final r = await sync.follow(TestNode(chain), work: QrWorkPolicy.every());
    expect(r.reason, 'sync_node', reason: 'control');
    expect(hashed, 7, reason: 'control: blocks 29 to 34 were hashed, and block 35 was not');
    expect(r.worked, 34);
  });

  test('CA-R10-F2: the tip whose work was hashed stands when its node changes branch in the middle of the follow and is left for it', () async {
    final w = await threeNodes(0x16);
    w.chain.empty(33);
    final at = mark(w.chain);
    w.chain.empty(40);
    w.behind.blocks.addAll(w.chain.blocks.sublist(28, 36));
    var moved = false;
    w.a.onScan = (from) async {
      if (from != 33 || moved) return;
      moved = true;
      rebranch(w.chain, at, 33, 8);
    };
    await w.c.round();
    expect(w.c.lastFault, 'scan_header', reason: 'control: its blocks are not those of its headers');
    expect(w.c.sync.ledger.height, 36, reason: 'control');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'the work up to block 40 was hashed and good');
    expect(w.c.spendable, isNull);
  });

  // Node `a` at block 40 drops its link at block 33 at minute 0, and `b`, at block 36, is followed.
  Future<({TestChain chain, TestChain behind, _RigNode a, _RigNode b, QrWalletController c})> known40(int seed, Duration Function() clock) async {
    final w = await threeNodes(seed, clock: clock);
    w.chain.empty(40);
    w.behind.blocks.addAll(w.chain.blocks.sublist(28, 36));
    w.a.onScan = _dropAt33;
    await w.c.round();
    expect(w.c.node?.host, 'node-b.example', reason: 'control');
    expect(w.c.sync.ledger.height, 36, reason: 'control');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'control');
    return w;
  }

  // The wallet asks `a` once more: `b` is gone. Then the third node is followed to its tip.
  Future<void> askAgain(({TestChain chain, TestChain behind, _RigNode a, _RigNode b, QrWalletController c}) w) async {
    w.b.gone = true;
    w.c.forgetFaults();
    await w.c.round();
    expect(w.c.node?.host, 'node-c.example', reason: 'control');
  }

  test('CA-R10-F2: a lower tip served since holds for its own ten minutes, once those of the higher one are over', () async {
    var now = Duration.zero;
    final w = await known40(0x18, () => now);
    // It comes back two blocks lower, and drops its link again.
    w.chain.blocks.removeRange(38, 40);
    now = const Duration(minutes: 5);
    await askAgain(w);
    now = const Duration(minutes: 14, seconds: 59);
    await w.c.round();
    expect(w.c.sync.ledger.height, 36, reason: 'control');
    expect(w.c.phase, QrWalletPhase.syncing, reason: 'block 38 was served at minute 5');
    expect(w.c.spendable, isNull);
    now = const Duration(minutes: 15);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
  });

  // ---- C. a queued vote is of its epoch (VS-R10-2, PA-R10-1) ----

  // A wallet with a second vote queued in the last blocks of epoch 0, at block 466; its wait, once it is
  // drawn, is the longest.
  Future<_Wallet> queued(int seed) async {
    final w = wallet(voteCoins, seed: seed, pick: (max) => max - 1);
    await locked(w, unit: 1);
    w.chain.empty(440);
    await w.c.round();
    expect(await vote(w.c), 1, reason: 'control');
    w.node.mine();
    w.chain.empty(466);
    await w.c.round();
    expect(w.c.votesQueued, 1, reason: 'control: its wait is drawn, to block 482');
    expect(w.node.asked, hasLength(2), reason: 'control');
    expect(qrVoteClosingLine(w.c.sync.ledger.locks.voteBlocksLeft, true), contains('A second vote that has not gone by then is not cast.'), reason: 'control');
    return w;
  }

  // The epoch ends and a lock handed in before opens the next one, at block 481, with no round between.
  Future<void> pastThePause(_Wallet w) async {
    expect(await lockOf(w.c), 'done', reason: 'control');
    w.chain.empty(480);
    w.node.mine();
  }

  test('VS-R10-2 / PA-R10-1: a second vote is not cast in the next epoch when the wallet read the whole pause in one follow', () async {
    final w = await queued(0x20);
    await pastThePause(w);
    await w.c.round();
    expect(w.c.sync.ledger.locks.voteEpoch, 1, reason: 'control: the next epoch runs');
    expect(w.c.votesQueued, 0);
    expect(w.c.voteFault, 'qr_vote_ballot_closed');
    for (var i = 0; i < 20; i++) {
      w.chain.add();
      await w.c.round();
    }
    expect(w.node.asked, hasLength(3), reason: 'the lock, the first vote and the second lock: no vote more');
  });

  test('VS-R10-2 / PA-R10-1: nor by a wallet that was closed over the pause', () async {
    final w = await queued(0x22);
    final votes = votesIn(w);
    await pastThePause(w);
    final node = _RigNode(w.chain);
    final again = over(w.keys, node, votes: votes);
    expect(again.votesQueued, 1, reason: 'control: read back');
    for (var i = 0; i < 20; i++) {
      await again.round();
      w.chain.add();
    }
    expect(again.sync.ledger.locks.voteEpoch, 1, reason: 'control');
    expect(node.asked, isEmpty);
    expect(again.votesQueued, 0);
    expect(again.voteFault, 'qr_vote_ballot_closed');
  });

  test('VS-R10-2: a vote with no answer is not handed in again in the next epoch, and is said to be one that may still land, not one not cast', () async {
    final w = wallet(voteCoins, seed: 0x24, lose: {1}, drops: {1});
    await locked(w);
    w.chain.empty(466);
    await w.c.round();
    expect(await vote(w.c), 0, reason: 'control: no answer came back');
    expect(w.c.votesQueued, 1, reason: 'control');
    await pastThePause(w);
    await w.c.round();
    expect(w.c.sync.ledger.locks.voteEpoch, 1, reason: 'control');
    expect(w.node.asked, hasLength(3), reason: 'the lock, the vote and the second lock');
    expect(w.c.votesQueued, 0);
    expect(w.c.voteFaults, ['qr_vote_unanswered']);
  });

  // ---- D. a choice the user has replaced (VS-R10-1) ----

  // A lock of 5.17 SHE with hold cast under both tags; then up, cast under one of them, its other vote
  // handed in with no answer (the node does not have it) and given up.
  Future<_Wallet> upGivenUp(int seed, {Set<int> lose = const {4}}) async {
    final w = wallet(voteCoins, seed: seed, lose: lose, drops: {4});
    await locked(w, unit: 1);
    expect(await vote(w.c), 1, reason: 'control');
    await mineUntil(w, () => castOf(w.c)[0] == 2 && castOf(w.c)[1] == 2);
    await vote(w.c, choice: 'up', prove: proverOf(2));
    await mineUntil(w, () => w.c.votesQueued == 0);
    expect(castOf(w.c), unorderedEquals([1, 2]), reason: 'control');
    expect(w.c.voteFault, 'qr_vote_unanswered', reason: 'control');
    return w;
  }

  test('VS-R10-1: a choice the user has replaced is not said to be given up once the new one has landed under the lock\'s other tag', () async {
    final w = await upGivenUp(0x30);
    expect(await vote(w.c), 0, reason: 'hold again: its tag is not shown beside the other one, which may still land');
    expect(w.c.votesQueued, 2, reason: 'the tag shown beside this leaf goes again first (PA-R15-1)');
    await mineUntil(w, () => w.node.asked.length == 6);
    await mineUntil(w, () => castOf(w.c).every((x) => x == 2));
    expect(w.node.asked, hasLength(7), reason: 'control');
    expect(w.c.voteFault, isNull);
    w.chain.empty(425);
    await w.c.round();
    expect(w.c.voteFault, isNull);
  });

  test('VS-R10-1: nor is it said not to be cast at the ballot\'s close when the choice pressed since was on the chain already', () async {
    final w = wallet(voteCoins, seed: 0x32, lose: {2}, drops: {2});
    await locked(w);
    expect(await vote(w.c), 1, reason: 'control');
    await landAndAnchor(w.chain, w.node, w.c);
    expect(castOf(w.c)[0], 2, reason: 'control: hold is cast');
    expect(await vote(w.c, choice: 'up', prove: proverOf(1)), 0, reason: 'control: no answer');
    await w.c.round();
    expect(w.c.votesQueued, 0, reason: 'control: up is given up');
    expect(await vote(w.c), 0, reason: 'control: hold stands, there is nothing to cast');
    expect(w.c.voteFaults, isEmpty, reason: 'the wallet looks after hold: there is nothing to press for');
    expect(qrHoldLine(w.c), contains('may still land'), reason: 'control: up may');
    w.chain.empty(425);
    await w.c.round();
    expect(castOf(w.c)[0], 2, reason: 'control');
    expect(w.c.voteFault, isNull);
  });

  // ---- E. the goal line names a block only for what goes then (FUX-R10-1) ----

  test('FUX-R10-1: no block is promised for a lock that the coins cover but no two of them can carry', () async {
    final w = wallet([_she('2'), _she('0.8'), _she('0.6'), _she('0.6')], seed: 0x40);
    await w.c.round();
    expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
    expect(w.c.coinGoal?.steps, 1, reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('hands the lock in by itself from block'), reason: 'control: the merged coin and the 2 SHE carry it');
    expect((await pay(w.c, w.to, _she('0.7'))).sent, hasLength(1), reason: 'control: that took the 2 SHE');
    expect(qrCoinGoalLine(w.c), isNot(contains('hands the lock in by itself from block')));
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: the drawn wait runs');
    expect(w.c.coinShortNow, isFalse, reason: 'control: the coins cover it');
    expect(w.c.coinTriesOver, isFalse, reason: 'control');
    expect(qrCoinGoalLine(w.c), isNot(contains('hands the lock in by itself at block')));
    expect(qrCoinGoalLine(w.c), contains('goes on by itself'));
    w.chain.add();
    await w.c.round();
    expect(w.node.asked, hasLength(3), reason: 'control: another merge');
    expect(w.c.coinGoal?.step, 2, reason: 'control');
    expect(w.c.sync.ledger.locks.live, isEmpty, reason: 'control');
    expect(qrCoinGoalLine(w.c), contains('hands the lock in by itself from block'), reason: 'now two coins will carry it');
  });

  test('FUX-R10-1: nor for a send, of whose last step one merge of two could not be proved', () async {
    final w = wallet(List.filled(20, _coin), seed: 0x42);
    await w.c.round();
    expect((await w.c.pay(to: w.to, amount: _she('3.4'), fee: testLevy, book: testBook, prove: testProveBut({1}))).merging, isTrue, reason: 'control');
    expect(w.node.asked, hasLength(1), reason: 'control: one merge of the step went');
    expect(w.c.coinGoal?.steps, 1, reason: 'control');
    expect(qrCoinGoalLine(w.c), isNot(contains(' block ')));
    expect(qrCoinGoalLine(w.c), contains('goes on by itself'));
    await landAndAnchor(w.chain, w.node, w.c);
    expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control');
    expect(qrCoinGoalLine(w.c), isNot(contains(' block ')));
    w.chain.add();
    await w.c.round();
    expect(w.node.asked, hasLength(2), reason: 'control: another merge, not the send');
    expect(w.c.coinGoal?.step, 2, reason: 'control');
  });

  // ---- F. rules no test held: each names the change it fails on ----

  group('guards', () {
    // Fails when a tip served again does not count from then (_noteWork with
    // `_worked.putIfAbsent(r.worked, _clock)`).
    test('WH-R10-2 / CA-R10-F3 (c): a known tip served again holds for ten minutes from then', () async {
      var now = Duration.zero;
      final w = await known40(0x50, () => now);
      now = const Duration(minutes: 6);
      await askAgain(w);
      now = const Duration(minutes: 15, seconds: 59);
      await w.c.round();
      expect(w.c.sync.ledger.height, 36, reason: 'control');
      expect(w.c.phase, QrWalletPhase.syncing);
      expect(w.c.spendable, isNull);
      now = const Duration(minutes: 16);
      await w.c.round();
      expect(w.c.phase, QrWalletPhase.atTip);
    });

    // Fails when a lower tip served later takes the place of a higher one (_noteWork clears _worked
    // before every record).
    test('WH-R10-2 / CA-R10-F3 (c): a node that comes back lower does not take its higher tip away', () async {
      var now = Duration.zero;
      final w = await known40(0x52, () => now);
      w.chain.blocks.removeRange(38, 40);
      w.behind.blocks.addAll(w.chain.blocks.sublist(36, 38));
      now = const Duration(minutes: 5);
      await askAgain(w);
      expect(w.c.sync.ledger.height, 38, reason: 'control');
      expect(w.c.phase, QrWalletPhase.syncing, reason: 'block 40 was served five minutes ago');
      now = const Duration(minutes: 10);
      await w.c.round();
      expect(w.c.phase, QrWalletPhase.atTip);
    });

    // Fails when the records are cleared after the one of the branch gone over to is made, or that one
    // is not made (_noteWork).
    test('CA-R10-F3 (d): over on a heavier branch, what that branch is known to reach holds the wallet below its tip', () async {
      final keys = keysOf(0x54);
      final chain = testChainWith(keys, [_coin])..empty(27);
      final at = mark(chain);
      chain.empty(28);
      final a = _RigNode(_copyOf(chain)), b = _RigNode(chain), last = _RigNode(_copyOf(chain));
      final to = {
        const QrNodeAddress('node-a.example', 30604): a,
        const QrNodeAddress('node-b.example', 30604): b,
        const QrNodeAddress('node-c.example', 30604): last,
      };
      final c = QrWalletController(sync: _hashing(keys), nodes: () => to.keys.toList(), connect: (n) async => to[n]!, save: (_) async {});
      addTearDown(c.dispose);
      await c.round();
      expect(c.node?.host, 'node-a.example', reason: 'control');
      rebranch(chain, at, 27, 21);
      last.chain.blocks
        ..clear()
        ..addAll(chain.blocks.sublist(0, 40));
      a.gone = true;
      var left = 0;
      b.onScan = (from) async {
        if (from != 33) return;
        left = c.sync.ledger.height;
        throw const SocketException('reset');
      };
      await c.round();
      expect(left, 32, reason: 'control: the new branch was read past the old tip');
      expect(c.node?.host, 'node-c.example', reason: 'control');
      expect(c.sync.ledger.height, 40, reason: 'control: the same branch, to the end this node has');
      expect(c.phase, QrWalletPhase.syncing, reason: 'the work of that branch up to block 48 was hashed and good');
      expect(c.spendable, isNull);
    });

    // Fails when the work of a chain the release checkpoint refuses is reported (QrWalletSync._follow
    // without `_worked = 0`): the wallet never goes over to that chain, and would wait below it.
    test('CA-R10-F2: the work of a chain that is not the checkpoint\'s is no known tip above the wallet', () async {
      final keys = keysOf(0x56);
      final chain = testChainWith(keys, [testShe])..empty(28);
      final sync = _hashing(keys, checkpoint: (height: 40, id: Uint8List(48)));
      expect((await sync.follow(TestNode(chain), work: QrWorkPolicy.trustedNode())).height, 28, reason: 'control');
      chain.empty(44);
      final r = await sync.follow(TestNode(chain), work: QrWorkPolicy.every());
      expect(r.reason, 'qr_wallet_checkpoint', reason: 'control');
      expect(r.worked, lessThanOrEqualTo(r.height));
    });

    // Fails when a vote with no epoch is left out as no vote (_restoreVotes).
    test('VS-R10-2: a vote in a wallet file of before the epoch was kept is read and cast', () async {
      final w = wallet(voteCoins, seed: 0x58);
      await locked(w, unit: 1);
      expect(await vote(w.c), 1, reason: 'control');
      w.node.mine();
      final node = _RigNode(w.chain);
      final again = over(w.keys, node, votes: [for (final v in votesIn(w)) v..remove('epoch')]);
      expect(again.votesQueued, 1);
      for (var i = 0; i < 40 && node.asked.isEmpty; i++) {
        await again.round();
        w.chain.add();
      }
      expect(node.asked, hasLength(1));
      expect(again.voteFault, isNull);
    });

    // Fails when a later choice is looked for only among the queued votes (on the code of round 9,
    // _replaced without its second half; now, when vote() does not mark the records of the other choice).
    test('VS-R10-3: a replaced choice is not said to be given up when the newer one got no answer either', () async {
      // Hold goes under the tag up showed last and then under the other one: that hand-in gets no answer.
      final w = await upGivenUp(0x5a, lose: const {4, 6});
      expect(await vote(w.c, prove: proverOf(2)), 0, reason: 'control: hold again');
      await mineUntil(w, () => w.node.asked.length == 6);
      await mineUntil(w, () => w.node.asked.length == 7);
      expect(w.c.votesUnanswered, 1, reason: 'control: with no answer');
      await w.c.round();
      expect(w.c.votesQueued, 0, reason: 'control: given up');
      w.node.mine();
      await w.c.round();
      expect(castOf(w.c), [2, 2], reason: 'control: the node had it');
      expect(w.c.voteFault, isNull);
    });

    // Fails when the last try on its way is always taken to bring the goal there (coinTriesOver
    // `false` while no wait is drawn).
    test('CA-R10-F3 (a) / FUX-R10-2 (1): the last try on its way, after which the coins still cannot pay, promises no step after it', () async {
      final w = wallet(List.filled(12, _coin), seed: 0x5c, saved: {
        ...sendGoal(0x5c, _she('3.5')),
        'steps': 2,
        'step': 1,
        'remade': 3,
        'waiting': ['ab' * 48],
        'nextAt': 41,
        'heldUntil': 65,
      });
      await w.c.round();
      expect(w.c.coinGoal?.waiting, hasLength(1), reason: 'control: the step is waited for');
      expect(w.c.coinShortNow, isFalse, reason: 'control: the coins cover it');
      expect(qrCoinGoalLine(w.c), contains('tries no further step'));
      expect(qrCoinGoalLine(w.c), isNot(contains('The next step')));
      expect(qrCoinGoalLine(w.c), isNot(contains(' block ')));
    });

    // Fails when the last try is always the end (coinTriesOver without its look at the coins), while it
    // is on its way or once it has landed.
    test('CA-R10-F3 (b) / WH-R10-3 / FUX-R10-2 (2): the last try that brings the goal there is not said to be the end, and the lock goes', () async {
      final w = wallet(lockCoins, seed: 0x5e);
      await w.c.round();
      expect(await lockOf(w.c), 'qr_lock_merging', reason: 'control');
      for (var i = 0; i < 200 && w.node.asked.length < 3; i++) {
        w.node.handed.clear();
        w.chain.add();
        await w.c.round();
      }
      expect(w.node.asked, hasLength(3), reason: 'control: the step, and twice again');
      expect(w.c.coinGoal?.readyAt, isNull, reason: 'control: it is on its way');
      expect(qrCoinGoalLine(w.c), isNot(contains('tries no further step')));
      await landAndAnchor(w.chain, w.node, w.c);
      expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'control: it landed, and the drawn wait runs');
      expect(qrCoinGoalLine(w.c), isNot(contains('tries no further step')));
      expect(qrCoinGoalLine(w.c), contains('hands the lock in by itself'));
      w.chain.add();
      await w.c.round();
      expect(w.c.coinDone, 'lock:1');
      expect(w.node.asked, hasLength(4));
    });

    // Fails when the merging for a payment is named off the tip whatever stands before it
    // (qrCoinGoalLine without `_ when unnamed`).
    test('FUX-R10-2 (3): off the tip, beside the news of the user\'s own send, a merging for a payment is not "this payment"', () async {
      final w = wallet(List.filled(4, _coin), seed: 0x60, saved: sendGoal(0x60, half), prove: testProveBut({0}));
      await w.c.round();
      expect(qrCoinGoalLine(w.c), contains('your send was not handed in'), reason: 'control');
      expect(await refusal(w.c.send(to: w.to, amount: _she('0.8'), fee: testLevy, book: testBook, prove: testProve)), 'qr_spend_merging', reason: 'control');
      w.node.mine();
      await w.c.round();
      w.chain.empty(w.chain.height + 20);
      final seen = <({QrWalletPhase phase, String? line})>[];
      w.node.onScan = (_) async => seen.add((phase: w.c.phase, line: qrCoinGoalLine(w.c)));
      await w.c.round();
      expect(seen, isNotEmpty, reason: 'control');
      expect([for (final s in seen) s.phase], everyElement(QrWalletPhase.syncing), reason: 'control');
      expect([for (final s in seen) s.line], everyElement(allOf(contains('your send was not handed in'), contains('Another merging runs'), isNot(contains('this payment')))));
    });
  });
}
