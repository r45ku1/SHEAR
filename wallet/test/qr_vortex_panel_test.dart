// Vortex on the new chain (order C-1141: a wallet that cannot lock, vote and claim is not
// acceptable; no stubbed control). The open wallet builds a lock transaction or a lock's action,
// has it proved, and hands it to the node it follows; the Vortex panel does that and says what
// became of it. Over the shared vector chain (crypto/vectors/qr_wallet_lock.json), with a
// stand-in node and prover.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_hold.dart' show qrHandInRefused;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrSameBytes;
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.blocks, this.tip, this.start);
  final List<Map<String, dynamic>> blocks;
  int tip;
  final BigInt start;
  final List<Map<Object?, Object?>> handed = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);

  /// A node that takes a hand-in and never answers it.
  bool silent = false;
  int closed = 0;

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[h - 1]['served'])), null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(qrWireDecode(qrWireEncode(item)) as Map<Object?, Object?>);
    if (silent) return Completer<QrSubmitAnswer>().future;
    return answer;
  }

  @override
  void close([String reason = 'done']) => closed += 1;
}

// The mode byte of a Reserve core, and the lock count and unit of a lock core.
int _mode(Map<Object?, Object?> item) => (item['core'] as Uint8List)[4 + 7 * 48 + 16];
int _choice(Map<Object?, Object?> item) => (item['core'] as Uint8List)[4 + 7 * 48 + 18];

void main() {
  test('the lines of the lock form', () {
    expect(qrLockAmountLine(0), contains('3.14159265358 SHE'));
    expect(qrLockAmountLine(0), contains('1 vote'));
    expect(qrLockAmountLine(1), contains('Amount: 5.17\u03c3 SHE a lock'));
    // Owner wording (C-1171): the larger lock is the 5.17σ lock; its amount is 5.17 SHE.
    final panel = File('lib/qr/qr_vortex_panel.dart').readAsStringSync();
    final app = File('lib/main.dart').readAsStringSync() + File('lib/qr_shell.dart').readAsStringSync();
    expect(panel, contains("Text('π lock: 3.14159265358 SHE, 1 vote')"));
    expect(panel, contains("Text('5.17σ lock: 5.17 SHE, 2 votes')"));
    expect(panel, contains('A 5.17σ lock casts its second vote '));
    expect(app, contains('A lock is one whole unit: π SHE (3.14159265358) or 5.17σ (5.17 SHE). What you do not lock stays spendable.'));
    expect(app, contains('A π lock is one vote. A 5.17σ lock is two votes, cast by two hidden ballot tags.'));
    // No text on screen names the larger lock without its sign.
    for (final src in [panel, app]) {
      for (final old in ["'5.17 lock", 'A 5.17 SHE lock', 'A lock of 5.17 SHE casts', 'or 5.17 SHE.']) {
        expect(src.contains(old), isFalse, reason: old);
      }
    }
    expect(qrLockAmountLine(1), contains('2 votes'));
    expect(qrLockTotalLine(0, 0), 'Enter how many locks.');
    expect(qrLockTotalLine(0, 1), 'Total: 3.14159265358 SHE in 1 lock, 1 vote.');
    expect(qrLockTotalLine(1, 3), 'Total: 15.51000000000 SHE in 3 locks, 6 votes.');
    expect(qrLockTotalLine(0, 17), kQrLockTooMany);
    expect(qrVortexFaultLine('qr_lock_funds'), kQrLockNoFunds);
    expect(qrVortexFaultLine('qr_lock_many_notes'), kQrLockManyCoins);
    expect(qrVoteAnchorLine(5), 'Your lock can vote in 5 blocks (waiting for anchor confirmation).');
    expect(qrVoteAnchorLine(1), 'Your lock can vote in 1 block (waiting for anchor confirmation).');
    expect(qrVoteAnchorLine(9, locks: 2), 'Your locks can vote in 9 blocks (waiting for anchor confirmation).');
    expect(qrVortexFaultLine('qr_prover_failed'), kQrVortexProofFailed);
    expect(qrVortexFaultLine('qr_prover_missing'), kQrVortexNoProver);
    // An action made again that a node did not take, whatever it said: it has left the wallet.
    for (final said in ['lock_proof:binding', 'wallet_submit_off', 'wallet_submit_rate', 'reserve_clock']) {
      expect(qrVortexFaultLine('qr_reserve_refused:$said'), 'The node refused it ($said). It has left this wallet all the same: that one, or the one before it, may still land.');
    }
    expect(qrVortexFaultLine(qrHandInRefused), allOf(kQrVortexRefused, contains('may still land')));
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final book = qrHexBytes(v['book']);
  final fake = Uint8List.fromList(List<int>.filled(24, 7));
  Future<Uint8List> prove(Map<String, Object?> inputs) async => fake;

  ({QrWalletController c, _Node node}) open(int stage) {
    final node = _Node(blocks, stages[stage]['height'] as int, genesis.timeMs);
    final ledger = QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    final ctl = QrWalletController(
      sync: QrWalletSync(ledger: ledger, genesis: genesis, hash: _sha, nowMs: () => BigInt.parse('9000000000000')),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
    );
    return (c: ctl, node: node);
  }

  Future<void> toTip(QrWalletController c) async {
    for (var i = 0; i < 40 && c.phase != QrWalletPhase.atTip; i++) {
      await c.round();
    }
    expect(c.phase, QrWalletPhase.atTip);
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'done';
  }

  test('the wallet reads which of its ballot tags each lock has cast, and how, from the chain', () async {
    final w = open(3);
    await toTip(w.c);
    final ledger = w.c.sync.ledger;
    Map<String, List<int?>> votes() => {for (final l in ledger.locks.live) '${l.value}/${l.next}': [l.ballot, ...l.cast]};
    // At the end: the lock of pi SHE that voted is withdrawn; the lock of 5.17 SHE cast its
    // second tag, down, on the ballot whose votes name epoch 1; the lock that claimed cast none.
    expect(votes(), {
      '517000000000/2': [1, 0, 3],
      '314159265358/4': [null, 0, 0],
      // The lock made in the cutoff: first held for the next epoch's first period.
      '314159265358/16': [null, 0, 0],
    });
    final again = QrWalletLedger(keys: ledger.keys, codes: QrPrivateCodes.fresh(birth: 0))
      ..restore(QrLedgerSnapshot.fromJson(jsonDecode(jsonEncode(ledger.snapshot().toJson())), ledger.keys));
    expect({for (final l in again.locks.live) '${l.value}/${l.next}': [l.ballot, ...l.cast]}, votes());
    w.c.dispose();
  }, skip: skip);

  test('a lock transaction at the tip is built, proved and handed in; its coins are held from the next', () async {
    final w = open(0);
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: BigInt.from(1000), book: book, prove: prove)), 'qr_lock_not_at_tip');
    await toTip(w.c);
    final made = await w.c.lock(locks: 2, unit: 0, fee: BigInt.from(1000), book: book, prove: prove);
    expect(w.node.handed.single['kind'], 1);
    final core = w.node.handed.single['core'] as Uint8List;
    expect([core[core.length - 2], core[core.length - 1]], [2, 0]);
    // The second takes the other coin; a third has none left.
    final next = await w.c.lock(locks: 1, unit: 1, fee: BigInt.from(1000), book: book, prove: prove);
    expect(next.spent.single.position, isNot(made.spent.single.position));
    expect(await refusal(w.c.lock(locks: 1, unit: 0, fee: BigInt.from(1000), book: book, prove: prove)), 'qr_lock_funds');
    w.c.dispose();
  }, skip: skip);

  test('an action not proved frees its lock and its coin; a vote with no coin to pay its levy says so', () async {
    final w = open(1);
    await toTip(w.c);
    final lock = w.c.sync.ledger.locks.live.first.position;
    expect(await refusal(w.c.reserve(mode: 'vote', lock: lock, choice: 'up', fee: BigInt.from(1000), book: book, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed');
    await w.c.reserve(mode: 'vote', lock: lock, choice: 'up', fee: BigInt.from(1000), book: book, prove: prove);
    // The same lock is on its way: it takes nothing more until the chain shows its new leaf.
    expect(await refusal(w.c.reserve(mode: 'claim', lock: lock, fee: BigInt.from(1000), book: book, prove: prove)), 'qr_reserve_on_the_way');
    final others = [for (final l in w.c.sync.ledger.locks.live) if (l.position != lock) l.position];
    await w.c.reserve(mode: 'vote', lock: others[0], choice: 'up', fee: BigInt.from(1000), book: book, prove: prove);
    // Two coins, two votes: the third lock has no coin left to pay a vote's levy.
    expect(await refusal(w.c.reserve(mode: 'vote', lock: others[1], choice: 'up', fee: BigInt.from(1000), book: book, prove: prove)), 'qr_reserve_no_coin');
    // A claim is paid from what it mints.
    await w.c.reserve(mode: 'claim', lock: others[1], fee: BigInt.from(1000), book: book, prove: prove);
    expect(w.node.handed.map(_mode), [3, 3, 2]);
    w.c.dispose();
  }, skip: skip);

  Future<({QrWalletController c, _Node node})> pump(WidgetTester tester, int stage) async {
    final w = open(stage);
    addTearDown(w.c.dispose);
    await tester.runAsync(() => toTip(w.c));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: book, prove: prove)))));
    return w;
  }

  String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
  bool on(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(find.byKey(Key(key))).onPressed != null;
  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.tap(find.byKey(Key(key)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
  }

  testWidgets('with no wallet link the form is shown and nothing can be sent', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: null, book: book, prove: prove)))));
    expect(find.byKey(const Key('reserve-lock-tier')), findsOneWidget);
    expect(text(tester, 'reserve-lock-total'), 'Total: 3.14159265358 SHE in 1 lock, 1 vote.');
    for (final k in ['reserve-lock', 'reserve-claim', 'reserve-vote-submit', 'reserve-withdraw']) {
      expect(on(tester, k), isFalse, reason: k);
    }
    expect(text(tester, 'reserve-claim-status'), kQrVortexNotKnown);
  });

  // Owner order, 21 Dec 2026: a live lock that cannot vote only because no anchor holds it yet
  // says exactly when it can, not "No lock of this wallet can vote now." The locks of the vector
  // land in block 49; the first anchor that holds them is the tree after block 56, and a block
  // may name it from block 65 (9 deep): at tip 50 that is 14 more blocks.
  testWidgets('Vote: a fresh lock no anchor holds yet says the exact blocks until it can vote', (tester) async {
    final w = open(0);
    addTearDown(w.c.dispose);
    w.node.tip = 50;
    await tester.runAsync(() => toTip(w.c));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrVortexPanel(controller: w.c, book: book, prove: prove)))));
    expect(w.c.sync.ledger.locks.live, isNotEmpty, reason: 'control: the locks are the chain\'s');
    expect(text(tester, 'reserve-vote-status'), isNot(kQrVoteNone));
    // Three locks, all in block 49: they can vote from the same block.
    expect(text(tester, 'reserve-vote-status'), 'Your locks can vote in 14 blocks (waiting for anchor confirmation).');
    // One block on, one fewer.
    w.node.tip = 51;
    await tester.runAsync(w.c.round);
    await tester.pump();
    expect(text(tester, 'reserve-vote-status'), 'Your locks can vote in 13 blocks (waiting for anchor confirmation).');
    // Tip 64: the anchor after block 56 holds them, and the votes can be cast.
    w.node.tip = 64;
    await tester.runAsync(w.c.round);
    await tester.pump();
    expect(text(tester, 'reserve-vote-status'), isNot(contains('waiting for anchor')));
    expect(text(tester, 'reserve-vote-status'), endsWith('can be cast.'));
  }, skip: skip != null);

  testWidgets('Lock: the count typed is locked in one transaction and the panel says so', (tester) async {
    final w = await pump(tester, 0);
    expect(text(tester, 'reserve-locked'), 'Locked: 0 SHE in 0 locks');
    await tester.enterText(find.byKey(const Key('reserve-lock-sets')), '2');
    await tester.pump();
    expect(on(tester, 'reserve-lock'), isTrue);
    await tap(tester, 'reserve-lock');
    expect(w.node.handed.single['kind'], 1);
    expect(text(tester, 'reserve-lock-status'), kQrLockDone);
    // More than a coin pair covers is told plainly, and nothing is handed in.
    await tester.enterText(find.byKey(const Key('reserve-lock-sets')), '16');
    await tester.pump();
    await tap(tester, 'reserve-lock');
    expect(w.node.handed.length, 1);
    expect(text(tester, 'reserve-lock-status'), kQrLockNoFunds);
  }, skip: skip != null);

  testWidgets('Stake claim: every lock with an ended period claims it; Vote: one vote a lock while coins last; Withdraw waits for the epoch', (tester) async {
    final w = await pump(tester, 1);
    expect(text(tester, 'reserve-locked'), contains('11.45318530716 SHE'));
    expect(text(tester, 'reserve-claim-status'), '3 stake claims are ready.');
    expect(on(tester, 'reserve-withdraw'), isFalse);
    expect(text(tester, 'reserve-withdraw-status'), kQrWithdrawLocked);
    expect(on(tester, 'reserve-vote-submit'), isTrue);
    await tap(tester, 'reserve-claim');
    expect(w.node.handed.map(_mode), [2, 2, 2]);
    expect(text(tester, 'reserve-claim-status'), 'Sent 3 stake claims. Spendable grows when the chain shows them and an anchor holds them.');
    expect(on(tester, 'reserve-claim'), isFalse);
    // Every lock is on its way now: no vote until the chain shows the new leaves.
    expect(on(tester, 'reserve-vote-submit'), isFalse);
  }, skip: skip != null);

  // Lanes C-1161 item 5. A lock of 5.17 SHE has two ballot tags and a vote shows one, so it
  // casts two votes. Both come from one press of Vote: the wallet casts the second by itself.
  // Which tag goes first is known to the wallet's key alone, and how long after the first the
  // second follows is drawn, so the chain does not tell a lock's size by the order or the distance of its votes.
  testWidgets('Vote: one press takes every vote of every lock; those that cannot go yet follow by themselves', (tester) async {
    final w = await pump(tester, 1);
    expect(text(tester, 'reserve-vote-status'), '4 votes can be cast.', reason: 'two locks of pi SHE and the two tags of the lock of 5.17 SHE');
    await tap(tester, 'reserve-vote-submit');
    expect(w.node.handed.map(_mode), [3, 3], reason: 'two coins pay two levies');
    expect(w.node.handed.map(_choice), [2, 2], reason: 'hold is the choice shown first');
    expect(w.c.votesQueued, 2);
    expect(text(tester, 'reserve-vote-status'),
        'Sent 2 votes. 2 more follow by themselves while the wallet is open: each waits for a coin to pay its levy, or for the chain to hold the vote before it. A wallet closed before then casts them when it is opened again in the same epoch.');
    expect(on(tester, 'reserve-vote-submit'), isFalse, reason: 'nothing is left to ask for');
  }, skip: skip != null);

  // The tag a vote shows: the seventh digest of its core.
  Uint8List tagOf(Map<Object?, Object?> item) => Uint8List.sublistView(item['core'] as Uint8List, 4 + 6 * 48, 4 + 7 * 48);

  // One vote, down, with the lock of 5.17 SHE at stage 1, the wallet drawing `draws` in turn
  // (the wait). Then the chain goes on a block at a time; in it the lock's
  // second tag is cast, down, two blocks on. Returns which tag went first and the height at
  // which the wallet cast the other by itself (null if it never did).
  Future<({bool secondFirst, int? followedAt, int? drawnAt, _Node node, QrWalletController c, List<Uint8List> tags})> voteBig(List<int> draws) async {
    final left = List<int>.of(draws);
    final asked = <int>[];
    final node = _Node(blocks, stages[1]['height'] as int, genesis.timeMs);
    final ledger = QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    final ctl = QrWalletController(
      sync: QrWalletSync(ledger: ledger, genesis: genesis, hash: _sha, nowMs: () => BigInt.parse('9000000000000')),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
      pick: (max) {
        asked.add(max);
        return left.removeAt(0);
      },
    );
    await toTip(ctl);
    final big = ledger.locks.live.firstWhere((l) => l.value == qrLockUnits[1]);
    final ballot = ledger.locks.voteEpoch! + 1;
    final tags = [qrBallotTag(ledger.keys.sk, big.id, ballot), qrBallotTag(ledger.keys.sk, big.id, ballot, second: true)];
    expect(await ctl.vote(lock: big.position, choice: 'down', fee: BigInt.from(1000), book: book, prove: prove), 1, reason: 'one vote goes now');
    expect(node.handed.length, 1);
    expect(asked, isEmpty, reason: 'the order is not drawn');
    expect(ctl.votesQueued, 1, reason: 'the other tag is the wallet\'s to cast');
    final secondFirst = qrSameBytes(tagOf(node.handed[0]), tags[1]);
    expect(secondFirst || qrSameBytes(tagOf(node.handed[0]), tags[0]), isTrue);
    expect(secondFirst, qrVoteSecondFirst(sk: ledger.keys.sk, nk: ledger.keys.nk, id: big.id, epoch: ballot));
    int? followedAt, drawnAt;
    final end = node.tip + 60;
    for (var h = node.tip + 1; h <= end && followedAt == null; h++) {
      node.tip = h;
      await ctl.round();
      // The height at which the lock could act again, where the wait was drawn.
      if (asked.isNotEmpty) drawnAt ??= h;
      if (node.handed.length > 1) followedAt = h;
    }
    if (followedAt != null) expect(asked, [qrVoteSpreadBlocks], reason: 'the wait was drawn, in blocks');
    return (secondFirst: secondFirst, followedAt: followedAt, drawnAt: drawnAt, node: node, c: ctl, tags: tags);
  }

  test('a lock of 5.17 SHE: one vote casts both its tags, the second by the wallet itself once the chain holds the first', () async {
    final r = await voteBig([0]);
    expect(r.followedAt, isNotNull, reason: 'the other vote followed without a second press');
    expect(r.node.handed.length, 2);
    expect(_mode(r.node.handed[1]), 3);
    expect(_choice(r.node.handed[1]), 3, reason: 'the same choice, down');
    expect(qrSameBytes(tagOf(r.node.handed[1]), r.tags[0]), isTrue, reason: 'the tag not yet cast');
    expect(r.c.votesQueued, 0);
    expect(r.c.voteFault, isNull);
    // Nothing more follows.
    r.node.tip += 3;
    await r.c.round();
    expect(r.node.handed.length, 2);
    r.c.dispose();
  }, skip: skip);

  test('which tag goes first is the same each time, and how many blocks later the second follows is drawn', () async {
    final soon = await voteBig([0]);
    final later = await voteBig([5]);
    expect(later.secondFirst, soon.secondFirst);
    expect(later.followedAt, soon.followedAt! + 5, reason: 'the wait drawn is counted in blocks from when the lock can act again');
    // Lanes C-1162 (ME P3-1, PA P3-1). The wait is 1 to qrVoteSpreadBlocks blocks, never none:
    // the second vote never goes in the round in which the lock can first act again.
    expect(soon.followedAt, soon.drawnAt! + 1, reason: 'the smallest draw is one block');
    expect(later.followedAt, later.drawnAt! + 6);
    expect(qrVoteSpreadBlocks, greaterThanOrEqualTo(qrAnchorStep), reason: 'the wait can cross an anchor step');
    soon.c.dispose();
    later.c.dispose();
  }, skip: skip);

  // Lanes C-1162 (PA P3-1). The votes still to cast are in the wallet state, so a wallet closed
  // before its second vote went casts it after it is opened again: no second press, the same
  // choice, the tag not yet cast, and a wait drawn afresh.
  test('a queued second vote is saved with the wallet state and cast after the wallet is opened again', () async {
    final node = _Node(blocks, stages[1]['height'] as int, genesis.timeMs);
    QrWalletController make(List<int> draws, List<int> asked, void Function(Map<String, dynamic>) onSave, {Object? votes, Object? handed}) => QrWalletController(
          sync: QrWalletSync(
            ledger: QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0)),
            genesis: genesis,
            hash: _sha,
            nowMs: () => BigInt.parse('9000000000000'),
          ),
          nodes: () => [const QrNodeAddress('seed-a', 30604)],
          connect: (_) async => node,
          save: (state) async => onSave(jsonDecode(jsonEncode(state)) as Map<String, dynamic>),
          pick: (max) {
            asked.add(max);
            return draws.removeAt(0);
          },
          votes: votes,
          handed: handed,
          voteBook: book,
          voteProve: prove,
        );
    Map<String, dynamic>? file;
    final a = make([], [], (state) => file = state);
    await toTip(a);
    final big = a.sync.ledger.locks.live.firstWhere((l) => l.value == qrLockUnits[1]);
    final ballot = a.sync.ledger.locks.voteEpoch! + 1;
    final tags = [qrBallotTag(a.sync.ledger.keys.sk, big.id, ballot), qrBallotTag(a.sync.ledger.keys.sk, big.id, ballot, second: true)];
    expect(await a.vote(lock: big.position, choice: 'down', fee: BigInt.from(1000), book: book, prove: prove), 1);
    final secondFirst = qrSameBytes(tagOf(node.handed.single), tags[1]);
    expect(a.votesQueued, 1);
    expect(file!['votes'], [
      {'lock': qrHexOf(big.id), 'choice': 'down', 'tags': [secondFirst ? 0 : 1], 'ballot': ballot, 'epoch': a.sync.ledger.locks.nextEpoch, 'fee': '1000'},
    ], reason: 'what is left to cast, and nothing of when');
    expect(file!['ledger'], isNotNull, reason: 'the vote is saved with the wallet state, not in place of it');
    // The wallet is closed before the other vote goes.
    a.dispose();

    final asked = <int>[];
    Map<String, dynamic>? later;
    final b = make([0, 0, 0], asked, (state) => later = state, votes: file!['votes'], handed: file!['handed']);
    expect(b.votesQueued, 1, reason: 'read back before the wallet is at the tip');
    await toTip(b);
    expect(node.handed.length, 1, reason: 'the first vote is still on its way');
    final end = node.tip + 60;
    while (node.handed.length < 2 && node.tip < end) {
      node.tip += 1;
      await b.round();
    }
    expect(node.handed.length, 2, reason: 'cast without a press, once the wait drawn afresh had passed');
    expect(_mode(node.handed.last), 3);
    expect(_choice(node.handed.last), 3, reason: 'the same choice, down');
    expect(qrSameBytes(tagOf(node.handed.last), tags[0]), isTrue, reason: 'the tag not yet cast');
    expect(asked.toSet(), {qrVoteSpreadBlocks}, reason: 'only waits are drawn after the wallet is opened again, never the order');
    expect(b.votesQueued, 0);
    expect(b.voteFault, isNull);
    expect(later!.containsKey('votes'), isFalse, reason: 'nothing is left in the wallet state');
    b.dispose();
  }, skip: skip);

  // Lanes C-1162 (ME P3-1, PA nit-1). A vote the wallet was to cast by itself and gave up is
  // said in the panel, and so is a ballot that closes before a second vote can follow.
  test('the line for a ballot that closes soon, and the line for a vote given up', () {
    expect(qrVoteFollowBlocks, 1 + qrAnchorMinDepth + qrAnchorStep - 1 + qrVoteSpreadBlocks, reason: 'mined, under an anchor, then the longest wait');
    expect(qrVoteClosingLine(null, true), isNull, reason: 'no ballot is open');
    expect(qrVoteClosingLine(qrVoteFollowBlocks, true), isNull, reason: 'the second vote still has room');
    expect(qrVoteClosingLine(5, false), isNull, reason: 'no lock here has a second vote to follow');
    expect(qrVoteClosingLine(qrVoteFollowBlocks - 1, true), startsWith('Voting on this ballot stops in ${qrVoteFollowBlocks - 1} blocks.'));
    expect(qrVoteClosingLine(1, true), startsWith('Voting on this ballot stops in 1 block.'));
    expect(qrVoteClosingLine(1, true), contains('up to $qrVoteFollowBlocks blocks after its first'));
    expect(qrVoteFaultLine('qr_vote_ballot_closed'), kQrVoteBallotClosed);
    expect(qrVoteFaultLine('qr_prover_failed'), 'A vote this wallet was to cast by itself was given up. $kQrVortexProofFailed');
  });

  test('the lock book says how many blocks the open ballot still takes votes for', () async {
    final w = open(1);
    await toTip(w.c);
    final locks = w.c.sync.ledger.locks;
    final at = locks.height - locks.epoch.start!;
    expect(at, lessThan(qrReserveRegtest.voteBlocks));
    expect(locks.voteBlocksLeft, qrReserveRegtest.voteBlocks - at);
    w.c.dispose();
    // An epoch that waits for its first lock takes no vote.
    final ended = open(2);
    await toTip(ended.c);
    expect(ended.c.sync.ledger.locks.voteEpoch, isNull);
    expect(ended.c.sync.ledger.locks.voteBlocksLeft, isNull);
    ended.c.dispose();
  }, skip: skip);

  testWidgets('Vote: a vote the wallet gave up is said under the Vote button until the next press', (tester) async {
    final w = await pump(tester, 1);
    expect(find.byKey(const Key('reserve-vote-fault')), findsNothing);
    expect(find.byKey(const Key('reserve-vote-closing')), findsNothing, reason: 'the ballot is open for hundreds of blocks yet');
    // A vote queued for a ballot that has closed: the wallet drops it and says so.
    await tester.runAsync(() async {
      final big = w.c.sync.ledger.locks.live.firstWhere((l) => l.value == qrLockUnits[1]);
      await w.c.vote(lock: big.position, choice: 'down', fee: BigInt.from(1000), book: book, prove: prove);
      expect(w.c.votesQueued, 1);
      w.c.closeBallotForTest();
      await w.c.round();
    });
    await tester.pump();
    expect(w.c.votesQueued, 0);
    expect(w.c.voteFault, 'qr_vote_ballot_closed');
    expect(text(tester, 'reserve-vote-fault'), kQrVoteBallotClosed);
    await tap(tester, 'reserve-vote-submit');
    expect(find.byKey(const Key('reserve-vote-fault')), findsNothing, reason: 'a new press starts clean');
  }, skip: skip != null);

  // Lanes C-1161 item 4. A withdrawal ends a lock, and with it every locked return of an ended
  // period that was not claimed. The wallet offers a withdrawal only for a lock with none left.
  testWidgets('Withdraw: once the epoch has ended, only a lock with no ended period left to claim; the others claim first', (tester) async {
    final w = await pump(tester, 2);
    // Three locks of the first epoch have ended periods they did not claim; the lock made in
    // the cutoff has none.
    expect(text(tester, 'reserve-claim-status'), '3 stake claims are ready.');
    expect(text(tester, 'reserve-withdraw-status'), '1 lock can be withdrawn. 3 more have a stake claim to make first.');
    expect(text(tester, 'reserve-vote-status'), kQrVoteWaiting);
    expect(on(tester, 'reserve-vote-submit'), isFalse);
    await tap(tester, 'reserve-withdraw');
    expect(w.node.handed.map(_mode), [1], reason: 'one withdrawal, of the lock with nothing left to claim');
    expect(text(tester, 'reserve-withdraw-status'), 'Sent 1 withdrawal. Spendable grows when the chain shows them and an anchor holds them.');
  }, skip: skip != null);


  test('the wallet withdraws no lock that has an ended period left to claim', () async {
    final w = open(2);
    await toTip(w.c);
    final locks = w.c.sync.ledger.locks;
    final ready = qrVortexReady(w.c, 2);
    expect(ready.claims.length, 3);
    expect(ready.withdrawals.length, 1);
    expect(ready.claimFirst, 3);
    expect(ready.claims.any((l) => l.position == ready.withdrawals.single.position), isFalse);
    for (final l in ready.claims) {
      expect(locks.claimDue(l), isTrue);
      await expectLater(
        w.c.reserve(mode: 'withdraw', lock: l.position, fee: BigInt.from(1000), book: book, prove: prove),
        throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_reserve_claim_first')),
      );
    }
    expect(w.node.handed, isEmpty, reason: 'nothing was built or sent');
    expect(qrVortexFaultLine('qr_reserve_claim_first'), kQrWithdrawClaimFirst);
    expect(kQrWithdrawClaimFirst, isNot(contains(RegExp('interest|earn|yield|annual', caseSensitive: false))));
    w.c.dispose();
  }, skip: skip);

  // Lanes C-1161, P3. A node that has not answered a hand-in in time may still answer: on the
  // same link its late answer would be read as the answer to the wallet's next request.
  test('a node that does not answer a hand-in in time is hung up on, and the wallet dials again', () async {
    final w = open(1);
    await toTip(w.c);
    final lock = w.c.sync.ledger.locks.live.first.position;
    w.node.silent = true;
    await expectLater(
      w.c.reserve(mode: 'claim', lock: lock, fee: BigInt.from(1000), book: book, prove: prove, answerTimeout: const Duration(milliseconds: 60)),
      throwsA(isA<TimeoutException>()),
    );
    expect(w.node.closed, 1, reason: 'the link is closed');
    expect(w.c.locksFree.any((l) => l.position == lock), isFalse, reason: 'the claim may still land: its lock is held');
    w.node.silent = false;
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'the next round dials again');
    await w.c.reserve(mode: 'claim', lock: lock, fee: BigInt.from(1000), book: book, prove: prove);
    expect(w.node.handed.length, 2);
    w.c.dispose();
  }, skip: skip);
}
