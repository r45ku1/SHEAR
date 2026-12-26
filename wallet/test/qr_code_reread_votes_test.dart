// The chain read again for the wallet's private codes (qr_code_reread_test.dart) and what the wallet
// is still to do by itself. A lock of 5.17 SHE casts two votes from one press; the second waits in the
// wallet file for its turn. While the chain is read again the ledger has not reached the lock's block,
// so it says nothing of the lock: a vote still to cast stays, nothing is handed in from the queue, and
// at the tip the vote is cast once. The same for a merging goal and a lock on its way. The chain is read
// again for a wallet file of before every key was tried (no `tried` in it), found when the wallet opens.
// A ledger short of the lock while a vote is handed in is one of a move to another branch, read in part.
//
// Over the real qrOpenWallet, QrWalletController and QrWalletSync, on a chain the test makes and a
// stand-in node on the wallet's own machine whose link drops at a block the test names.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrKindReserve;
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_reserve.dart' show qrLockUnits;
import 'package:shear_wallet/qr/qr_suite.dart' show qrDigestLen;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrWalletBlock;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_test_chain.dart';

/// The first block of the range at which the link drops: the ledger then stands at block 16, and the
/// lock of these cases is in block 26.
const int _drop = 17;

class _Node extends TestNode {
  _Node(super.chain);

  /// When set, the chain the node has gone over to.
  TestChain? branch;
  @override
  TestChain get chain => branch ?? super.chain;

  /// When set, the link drops at the read of the range that starts here.
  int? dropAt;
  int drops = 0;

  /// The first block of each range asked for, in order.
  final List<int> scans = [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    scans.add(from);
    if (dropAt == from) {
      drops += 1;
      throw const SocketException('gone');
    }
    return super.scan(from);
  }

  /// The votes among everything the node was ever handed (crypto/qr reserve core: mode 3).
  int get votes => asked.where((item) {
        final core = item['core'] as Uint8List;
        return item['kind'] == qrKindReserve && core[4 + 7 * qrDigestLen + 16] == 3;
      }).length;
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  const long = Timeout(Duration(minutes: 5));

  final two = testShe * BigInt.two, eight = testShe * BigInt.from(8);
  Uint8List seedOf(int seed) => Uint8List(32)..[0] = seed;

  late List<Map<String, dynamic>> saves;
  setUp(() => saves = []);

  // The wallet of `seed` opened as the app opens it, from `saved` or as a new one.
  QrWalletController open(int seed, _Node node, {Map<String, dynamic>? saved}) {
    final w = qrOpenWallet(
      seed: seedOf(seed),
      network: testRegtest,
      saved: saved,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (s) async => saves.add(jsonDecode(jsonEncode(s)) as Map<String, dynamic>),
      hash: (_) => null,
      nowMs: () => testNow,
      hold: true,
      prove: testProve,
    );
    expect(w.startedAgain, isNull, reason: 'control: the file was taken');
    addTearDown(w.controller.dispose);
    return w.controller;
  }

  // What the wallet file holds now.
  Future<Map<String, dynamic>> file(QrWalletController c) async {
    await c.saveState();
    return saves.last;
  }

  Future<void> until(bool Function() done, String what) async {
    for (var i = 0; i < 1000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'control: waited for: $what');
  }

  // Rounds until the wallet stands at the tip of the chain.
  Future<void> atTip(QrWalletController c, _Node node) async {
    for (var i = 0; i < 100 && (i == 0 || c.phase != QrWalletPhase.atTip); i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 20));
      await c.round();
    }
    expect(c.phase, QrWalletPhase.atTip);
    expect(c.sync.ledger.height, node.chain.height);
  }

  // Block after block, each with all the node has, and a round at each, until `done`.
  Future<void> mineUntil(QrWalletController c, _Node node, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      node.mine();
      await c.round();
    }
    expect(done(), isTrue, reason: 'control: waited for');
  }

  // The wallet with one lock of 5.17 SHE in the next block (26), which an anchor holds at the tip, block 50.
  Future<void> locked(QrWalletController c, _Node node, {int tip = 50}) async {
    await atTip(c, node);
    await c.lock(locks: 1, unit: 1, fee: testLevy, book: testBook, prove: testProve);
    node.mine();
    node.chain.empty(tip);
    await atTip(c, node);
    expect(c.sync.ledger.locks.live.single.value, qrLockUnits[1], reason: 'control');
    expect(c.sync.ledger.locks.live.single.height, greaterThan(_drop), reason: 'control: the link drops below the block of the lock');
    expect(c.handedTxs, isEmpty, reason: 'control');
  }

  int lockOf(QrWalletController c) => c.sync.ledger.locks.live.single.position;
  List<int> castOf(QrWalletController c) => c.sync.ledger.locks.live.single.cast;

  // The first of the lock's two votes for `up` is in block 51; the second is still to be cast.
  Future<void> votedOnce(QrWalletController c, _Node node) async {
    expect(await c.vote(lock: lockOf(c), choice: 'up', fee: testLevy, book: testBook, prove: testProve), 1, reason: 'control');
    node.mine();
    await atTip(c, node);
    expect(castOf(c), unorderedEquals([0, 1]), reason: 'control: one of the two votes is on the chain');
    expect(c.votesQueued, 1, reason: 'control');
    expect(node.votes, 1, reason: 'control');
  }

  // The rest of it at the tip: the second vote is cast, once, for `up`, and nothing more follows.
  Future<void> expectCastOnce(QrWalletController c, _Node node) async {
    await mineUntil(c, node, () => castOf(c).every((x) => x == 1));
    expect(node.votes, 2, reason: 'each of the two votes was handed in once');
    expect(c.votesQueued, 0);
    expect(c.voteFaults, isEmpty);
    for (var i = 0; i < 20; i++) {
      node.mine();
      await c.round();
    }
    expect(node.votes, 2, reason: 'none is cast again');
    expect(castOf(c), [1, 1]);
  }

  test('a vote still to cast stays in the wallet file while the chain is read again below its lock, and is cast once at the tip', () async {
    final node = _Node(testChainWith(QrWalletKeys.fromSeed(seedOf(0x61)), [eight, two, two]));
    final first = open(0x61, node);
    await locked(first, node);
    await votedOnce(first, node);
    final before = await file(first);
    final vote = (before['votes'] as List).single as Map;
    expect(vote['choice'], 'up', reason: 'control');
    expect(vote['tags'], hasLength(1), reason: 'control: one vote still to cast');

    // The file as a wallet of before the reading again wrote it, opened; the link drops at block 17.
    node
      ..dropAt = _drop
      ..scans.clear();
    final asked = node.asked.length;
    final c = open(0x61, node, saved: {...before}..remove('tried'));
    expect(c.sync.ledger.codesWhole, isFalse, reason: 'control');
    for (var i = 0; i < 3; i++) {
      await c.round();
      expect(c.sync.ledger.height, _drop - 1, reason: 'control: read in part');
      expect(c.sync.ledger.locks.live, isEmpty, reason: 'control: the block of the lock is not read yet');
      expect(c.phase, isNot(QrWalletPhase.atTip));
      expect(c.votesQueued, 1);
      expect((await file(c))['votes'], before['votes'], reason: 'the vote stays as it was asked for');
    }
    expect(node.scans.first, 1, reason: 'control: read again from the first block');
    expect(node.drops, greaterThan(0), reason: 'control');
    expect(node.asked.length, asked, reason: 'nothing is handed in below the tip');
    expect(c.voteFaults, isEmpty, reason: 'and the vote is not said to be given up');

    // Closed there and opened again: the file of the reading in part holds the vote too.
    final again = open(0x61, node, saved: await file(c));
    expect(again.votesQueued, 1);
    expect(again.sync.ledger.height, _drop - 1, reason: 'control');

    // The link is back: read on to the tip.
    node.dropAt = null;
    await atTip(again, node);
    expect(again.votesQueued, 1);
    expect((await file(again))['votes'], before['votes'], reason: 'the same vote, for the same choice');
    expect(node.asked.length, asked, reason: 'its turn has not come: no anchor holds the new leaf of the lock');
    await expectCastOnce(again, node);
  }, skip: skip, timeout: long);

  // Fails without `if (phase != QrWalletPhase.atTip) return true;` in QrWalletController._owing: the
  // answer to the first vote is then judged against a ledger that has no such lock, and the second vote is
  // forgotten. (A vote can only be pressed at the tip, and a reading again begins when the wallet opens: a
  // move to a heavier branch, whose lock is in a later block, is what leaves the ledger short of the lock.)
  test('the node goes over to a branch while the first vote is proved, and the vote is taken with the branch read in part: the second vote stays, and is cast once', () async {
    final node = _Node(testChainWith(QrWalletKeys.fromSeed(seedOf(0x62)), [eight, two, two]));
    // Nobody else on either chain: the roots the vote is built under are the same on both.
    node.chain
      ..quiet = true
      ..empty(60);
    final fork = node.chain.height;
    final c = open(0x62, node);
    // The lock in block 61, the tip block 74.
    await locked(c, node, tip: 74);
    expect(c.sync.ledger.locks.live.single.height, 61, reason: 'control');
    final lockItem = node.asked.single;

    // The other branch: the same blocks up to the fork, the lock in block 90 (of the same Reserve
    // period as block 61, so its leaf is the same).
    final reader = testLedger(QrWalletKeys.fromSeed(seedOf(0x99)));
    final branch = TestChain([reader], node.chain.genesis, quiet: true);
    for (final b in node.chain.blocks.take(fork)) {
      expect(reader.addBlock(branch.height + 1, b.header, b.served).ok, isTrue, reason: 'control');
      branch.blocks.add(b);
    }
    branch
      ..empty(89)
      ..add(items: [lockItem])
      ..empty(106);

    // Vote is pressed; its first proof takes its time.
    final gate = Completer<void>();
    var proofs = 0;
    final pressed = c.vote(
      lock: lockOf(c),
      choice: 'up',
      fee: testLevy,
      book: testBook,
      prove: (_) async {
        proofs += 1;
        if (!gate.isCompleted) await gate.future;
        return Uint8List(0);
      },
    );
    await until(() => proofs == 1, 'the first proof');
    expect(node.votes, 0, reason: 'control');

    // The node goes over to the branch. Its first 80 blocks have more work than the chain the wallet had;
    // the link drops at block 81.
    node
      ..branch = branch
      ..dropAt = 81;
    await c.round();
    expect(node.drops, greaterThan(0), reason: 'control');
    expect(c.sync.ledger.height, 80, reason: 'control: the branch is read in part');
    expect(c.sync.ledger.locks.live, isEmpty, reason: 'control: the block of the lock is not read yet');
    expect(c.phase, isNot(QrWalletPhase.atTip));
    expect(node.votes, 0, reason: 'control');

    // The proof is done, and the node takes the vote the user pressed for.
    gate.complete();
    expect(await pressed, 1);
    expect(node.votes, 1, reason: 'control');
    expect(node.handed, hasLength(1), reason: 'control: the node took it');
    expect(c.sync.ledger.height, 80, reason: 'control: still read in part');
    expect(c.votesQueued, 1, reason: 'a ledger below the lock says nothing of the lock: the second vote stays, and the one just taken is not counted as one to come');
    final kept = (await file(c))['votes'] as List;
    expect((kept.single as Map)['choice'], 'up');
    expect((kept.single as Map)['tags'], hasLength(1));
    await c.round();
    expect(c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
    expect(c.votesQueued, 1);
    expect(node.votes, 1, reason: 'nothing is cast from the queue below the tip');

    node.dropAt = null;
    await atTip(c, node);
    expect(c.sync.ledger.locks.live.single.height, 90, reason: 'control');
    expect(c.votesQueued, 1, reason: 'the node has the first, the second is owed');
    expect(node.votes, 1);
    await expectCastOnce(c, node);
  }, skip: skip, timeout: long);

  // Fails when nothing is counted below the tip: the vote just taken is then still shown as one to come.
  test('the link drops at new blocks while the first vote is proved, the lock still in the ledger: once the vote is taken, one vote is shown as still to come, and it is cast once', () async {
    final node = _Node(testChainWith(QrWalletKeys.fromSeed(seedOf(0x64)), [eight, two, two]));
    node.chain
      ..quiet = true
      ..empty(60);
    final c = open(0x64, node);
    await locked(c, node, tip: 74);
    final gate = Completer<void>();
    var proofs = 0;
    final pressed = c.vote(
      lock: lockOf(c),
      choice: 'up',
      fee: testLevy,
      book: testBook,
      prove: (_) async {
        proofs += 1;
        if (!gate.isCompleted) await gate.future;
        return Uint8List(0);
      },
    );
    await until(() => proofs == 1, 'the first proof');
    // New blocks; the link drops in the middle of them.
    node.chain.empty(100);
    node.dropAt = 81;
    await c.round();
    expect(node.drops, greaterThan(0), reason: 'control');
    expect(c.sync.ledger.height, 80, reason: 'control: read in part');
    expect(c.sync.ledger.locks.live, hasLength(1), reason: 'control: the lock is in the ledger');
    expect(c.phase, isNot(QrWalletPhase.atTip));

    gate.complete();
    expect(await pressed, 1);
    expect(node.votes, 1, reason: 'control: the node took it');
    expect(c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
    expect(c.votesQueued, 1, reason: 'one of the two is with the node: one is still to come');

    node.dropAt = null;
    await atTip(c, node);
    expect(c.votesQueued, 1);
    await expectCastOnce(c, node);
  }, skip: skip, timeout: long);

  test('the chain read again in one go: the lock, the vote still to cast, a merging goal and a lock on its way are all as they were', () async {
    final node = _Node(testChainWith(QrWalletKeys.fromSeed(seedOf(0x63)), [eight, eight, two, two]));
    final first = open(0x63, node);
    await locked(first, node);
    await votedOnce(first, node);
    // A second lock, handed in, and the wallet closed before a block has it.
    await first.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
    expect(first.handedTxs.single.kind, 'lock', reason: 'control');
    final before = await file(first);
    final asked = node.asked.length;

    // And a goal in the file, as one is that waits for the coin of its last merge.
    final goal = <String, Object?>{
      'kind': 'lock',
      'need': (qrLockUnits[0] + testLevy).toString(),
      'fee': testLevy.toString(),
      'steps': 1,
      'step': 1,
      'locks': 1,
      'unit': 0,
      'waiting': ['ab' * 48],
      'heldUntil': node.chain.height + 40,
      'unlock': first.sync.ledger.locks.nextLockUnlock,
    };
    node.scans.clear();
    final c = open(0x63, node, saved: {...before, 'coinGoal': goal}..remove('tried'));
    expect(c.sync.ledger.codesWhole, isFalse, reason: 'control');
    expect(c.coinGoal, isNotNull, reason: 'control');
    await atTip(c, node);
    expect(node.scans.first, 1, reason: 'control: read again from the first block');
    expect(c.sync.ledger.codesWhole, isTrue);

    expect(c.sync.ledger.locks.live.single.toJson(), first.sync.ledger.locks.live.single.toJson(), reason: 'the lock is held as before');
    expect([c.locked, c.spendable, c.pending, c.anchoring], [first.locked, first.spendable, first.pending, first.anchoring]);
    final after = await file(c);
    expect(after['votes'], before['votes']);
    expect((after['coinGoal'] as Map)['kind'], 'lock');
    expect((after['coinGoal'] as Map)['waiting'], goal['waiting']);
    expect((after['coinGoal'] as Map)['need'], goal['need']);
    expect(c.coinFault, isNull);
    expect(c.handedTxs.single.kind, 'lock', reason: 'the second lock is still known to be on its way');
    expect(c.handedTxs.single.digest, first.handedTxs.single.digest);
    expect(node.asked.length, asked, reason: 'nothing was handed in, and nothing twice');

    // The next block has the second lock.
    node.mine();
    await atTip(c, node);
    expect(c.sync.ledger.locks.live, hasLength(2));
    expect(c.handedTxs, isEmpty);
    expect(c.votesQueued, 1);
  }, skip: skip, timeout: long);
}
