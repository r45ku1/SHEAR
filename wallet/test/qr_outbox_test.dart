// The outbox (Owner, 22 Dec 2026: a transaction still goes through when the wallet is closed). The bytes
// of a proved transaction are on disk before a node sees them, and the wallet hands the same bytes in
// again until the chain settles it. Each case is named for the rule it holds:
//   1 the bytes on disk   2 none handed in before that   3 at once when proved   4 handed in again
//   5 never proved anew while the first can land   6 closed while proving   7 holds   8 words
//   9 one node at a time   10 older wallet files
// A node's yes is never taken as proof: the stand-in node can forget what it took ([_Node.restart]).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrKindSpend;
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_claim_panel.dart';
import 'package:shear_wallet/qr/qr_coin_goal_line.dart' show kQrProofPhoneLine, qrProofPhoneLine;
import 'package:shear_wallet/qr/qr_hold.dart';
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_opening_coins.dart' show QrOpeningFate;
import 'package:shear_wallet/qr/qr_outbox.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode, qrEncodePayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show QrPrivateCodes, qrMainPayCode;
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_spend.dart' show qrBuildSpend;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError, qrHexOf;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel, kQrVortexRefused;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer, QrWalletSource;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show qrMinableMost, QrLedgerSnapshot, QrWalletLedger;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;
import 'package:shear_wallet/qr/qr_wire.dart' show qrWireEncode;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_units.dart' show sheText;

import 'support/qr_memory_outbox.dart';
import 'support/qr_test_chain.dart';

BigInt _she(String text) => qrParseShe(text)!;

/// A transaction as it is on the wire: two hand-ins are the same when these are.
String _bytes(Map<String, Object?> item) => qrHexOf(qrWireEncode(item));

/// A stand-in node. The answers to the hand-ins numbered in [lose] (from 0) never get back; it has those
/// transactions all the same, but for the ones numbered in [drops]. Bytes it holds already it takes again
/// with a yes, and holds once.
class _Node extends TestNode {
  _Node(super.chain, {this.lose = const {}, this.drops = const {}});
  Set<int> lose;
  Set<int> drops;

  /// The hand-ins numbered here are never answered: the wallet waits as long as it is ready to.
  Set<int> stuck = const {};

  /// Told of each hand-in after the node has it and before the wallet has the answer.
  void Function(int n)? reached;

  List<String> get askedBytes => [for (final item in asked) _bytes(item)];

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final n = asked.length;
    if (stuck.contains(n)) {
      asked.add(item);
      return Completer<QrSubmitAnswer>().future;
    }
    final known = handed.any((h) => _bytes(h) == _bytes(item));
    if (lose.contains(n)) {
      asked.add(item);
      if (!drops.contains(n) && !known) handed.add(item);
      reached?.call(n);
      throw QrError('qr_wallet_timeout');
    }
    if (known && (answerOf?.call(n) ?? answer).ok) {
      asked.add(item);
      reached?.call(n);
      return const QrSubmitAnswer(true, null);
    }
    final said = await super.submit(item);
    reached?.call(n);
    return said;
  }

  /// The newest block the wallet is shown; null is the tip. The node itself is at the tip all the while.
  int? shows;

  @override
  int get tip => switch (shows) { final int h when h < super.tip => h, _ => super.tip };

  /// The node starts again: what waited in its memory is gone.
  void restart() => handed.clear();
}

/// Told of each read, just before the bytes are given.
class _ReadBox extends MemoryOutbox {
  void Function()? onRead;

  @override
  Future<Uint8List?> read(String id, String hash) {
    onRead?.call();
    return super.read(id, hash);
  }
}

class _Rig {
  _Rig(this.seed, List<BigInt> coins, {Set<int> lose = const {}, Set<int> drops = const {}}) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final payeeKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed + 1);
    payee = testLedger(payeeKeys);
    to = qrMainPayCode(payeeKeys, addressIndex: 0);
    chain = testChainWith(keys, coins, others: [payee]);
    node = _Node(chain, lose: lose, drops: drops);
    dial = (_) => node;
    addTearDown(kill);
  }

  final int seed;
  late final QrWalletLedger payee;
  late final QrPayCode to;
  late final TestChain chain;
  late final _Node node;

  /// The byte store; null is a wallet with none, as before there was one.
  MemoryOutbox? box = MemoryOutbox();

  /// The nodes the wallet knows, and what answers at each.
  List<QrNodeAddress> addresses = const [QrNodeAddress('own', 30604, ownMachine: true)];
  late QrWalletSource Function(QrNodeAddress address) dial;

  /// Every state the wallet file was given, as it was then.
  final List<Map<String, Object?>> saves = [];
  bool saveFails = false;

  /// Whether a payment no node was given may still go; null is a wallet nobody told.
  bool? Function(String tx)? payable;
  void Function(Map<String, Object?> state)? saved;

  /// The wallet's clock.
  Duration now = Duration.zero;

  /// The time of day the wallet reads; null is the time of the newest block.
  BigInt? wall;

  /// Other chains a node of this rig serves: the clock is not behind the newest block of any.
  final List<TestChain> served = [];
  BigInt get _clock => [chain, ...served].map((c) => c.tipTime).reduce((a, b) => a > b ? a : b);

  /// How often a proof was asked for. Each proof is another: a transaction proved anew has other bytes.
  int proofs = 0;
  Completer<void>? gate;

  late QrWalletController c;
  bool _live = false;

  Future<Uint8List> prove(Map<String, Object?> inputs) async {
    final n = proofs += 1;
    await gate?.future;
    return Uint8List.fromList([n & 0xff, 0x51, 0x52]);
  }

  /// Opens the wallet: a new one, or on a wallet file.
  /// `why`: the reason that file is refused for, and the chain read again from its start.
  QrWalletController open([Map<String, Object?>? file, String? why]) {
    final w = qrOpenWallet(
      seed: Uint8List(32)..[0] = seed,
      network: testRegtest,
      saved: file == null ? null : jsonDecode(jsonEncode(file)) as Map<String, dynamic>,
      nodes: () => addresses,
      connect: (a) async => dial(a),
      save: (s) async {
        if (saveFails) throw StateError('disk_full');
        saves.add(jsonDecode(jsonEncode(s)) as Map<String, Object?>);
        saved?.call(saves.last);
      },
      hash: (_) => null,
      nowMs: () => wall ?? _clock,
      prove: prove,
      outbox: box,
      payable: payable,
      clock: () => now,
    );
    expect(w.startedAgain, why, reason: 'control: ${why == null ? 'the file was taken' : 'the file was refused'}');
    _live = true;
    return c = w.controller;
  }

  /// The wallet is gone, as when its process is killed: only the wallet file and the byte store stay.
  void kill() {
    if (!_live) return;
    _live = false;
    saved = null;
    c.dispose();
  }

  /// Killed now, and opened again on the last wallet file.
  QrWalletController again() {
    kill();
    return open(saves.last);
  }

  Future<void> round([Duration later = Duration.zero]) async {
    now += later;
    await c.round();
  }

  /// `n` blocks with nothing of this wallet's in them, and a round at each.
  Future<void> blocks(int n) async {
    for (var i = 0; i < n; i++) {
      chain.empty(chain.height + 1);
      await round(const Duration(seconds: 90));
    }
  }

  Future<void> mine() async {
    node.mine();
    await round(const Duration(seconds: 90));
  }

  /// Blocks without `t`, until no block can hold it any more.
  Future<void> lapse(QrHandedTx t) async {
    for (var i = 0; i < 200 && chain.height <= c.lastBlockOf(t).block; i++) {
      await blocks(1);
    }
    expect(c.sync.ledger.height, greaterThan(c.lastBlockOf(t).block), reason: 'control');
  }

  Future<void> until(bool Function() done) async {
    // For as long as the machine takes for it: only the limit of the test ends a wait in vain.
    final from = StackTrace.current;
    for (var i = 0; !done(); i++) {
      if (i == 4000) printOnFailure('a long wait at\n$from');
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  Future<String> pay(String amount) => outcome(c.pay(to: to, amount: _she(amount), fee: testLevy, book: testBook, prove: prove));

  /// All the wallet has, and what of it nothing on its way holds.
  BigInt get all => testHeld(c.sync.ledger);
  BigInt get free {
    final held = {for (final t in c.handedTxs) ...t.spent};
    return c.sync.ledger.notes.where((n) => n.spentAt == null && !held.contains(n.position)).fold(BigInt.zero, (s, n) => s + n.value);
  }

  /// The transactions the last wallet file names.
  List<Map<String, Object?>> get filed => [for (final t in saves.last['handed'] as List? ?? const []) (t as Map).cast<String, Object?>()];
}

Future<String> outcome(Future<Object?> f) async {
  try {
    await f;
  } on QrError catch (e) {
    return e.reason;
  }
  return 'done';
}

const _full = QrSubmitAnswer(false, 'mempool_full');
const _tick = Duration(seconds: 10);

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  final two = testShe * BigInt.two;
  final coins = [_she('4'), two];
  final four = [two, two, two, two];

  Future<_Rig> rig(int seed, List<BigInt> notes, {Set<int> lose = const {}, Set<int> drops = const {}, bool boxed = true}) async {
    final r = _Rig(seed, notes, lose: lose, drops: drops);
    if (!boxed) r.box = null;
    r.open();
    await r.round();
    expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
    return r;
  }

  // One lock of the wallet's under an anchor; its next hand-in is number 1.
  Future<_Rig> locked(int seed, {Set<int> lose = const {}, Set<int> drops = const {}, int unit = 0, bool boxed = true}) async {
    final r = await rig(seed, [_she('8'), two, two], lose: lose, drops: drops, boxed: boxed);
    expect(await outcome(r.c.lock(locks: 1, unit: unit, fee: testLevy, book: testBook, prove: r.prove)), 'done', reason: 'control');
    await r.mine();
    await r.blocks(24);
    expect(r.c.sync.ledger.locks.live, hasLength(1), reason: 'control');
    expect(r.c.handedTxs, isEmpty, reason: 'control');
    expect(r.node.asked, hasLength(1), reason: 'control');
    return r;
  }

  int lockOf(_Rig r) => r.c.sync.ledger.locks.live.single.position;

  Future<String> vote(_Rig r, String choice) =>
      outcome(r.c.vote(lock: lockOf(r), choice: choice, fee: testLevy, book: testBook, prove: r.prove));

  // The wallet with a lock of 5.17 SHE, one vote of which a block holds, while it proves the other by itself
  // and the prover is held. The answer: the round that waits for that proof.
  Future<({Future<void> over})> provesSecond(_Rig r) async {
    expect(await vote(r, 'up'), 'done', reason: 'control');
    await r.mine();
    expect(r.c.votesQueued, 1, reason: 'control');
    final proofs = r.proofs;
    r.gate = Completer<void>();
    var casting = Future<void>.value();
    for (var i = 0; i < 40 && r.proofs == proofs; i++) {
      r.chain.empty(r.chain.height + 1);
      var over = false;
      casting = r.round(const Duration(seconds: 90)).whenComplete(() => over = true);
      await r.until(() => over || r.proofs > proofs);
    }
    expect(r.proofs, proofs + 1, reason: 'control: the second vote is being proved');
    return (over: casting);
  }

  // A credit of 1 SHE of the wallet's in the next block.
  Future<void> credited(_Rig r) async {
    final file = testShares(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed), 1, 0x66);
    await r.c.importMinedShares(file.text);
    r.chain.maker.importMinedShares(file.text);
    r.chain.add(credits: [
      {'amount': testShe, 'commitment': file.cms.single},
    ]);
    await r.round();
    expect(r.c.claimNext, hasLength(1), reason: 'control');
  }

  group('a: closed at each point', () {
    test('rule 6: closed while a send is proved, nothing went, nothing is held, nothing is sent by itself, and the wallet says so until it is dismissed', () async {
      final r = await rig(0x10, coins);
      final all = r.c.spendable!;
      r.gate = Completer<void>();
      final paying = r.pay('1');
      await r.until(() => r.proofs == 1);
      expect(r.box!.files, isEmpty, reason: 'nothing is proved yet');
      final file = r.saves.last;
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await paying;
      expect(r.box!.files, isEmpty);
      final c = r.open(file);
      await r.round();
      await r.round(_tick);
      expect(r.node.asked, isEmpty);
      expect(r.proofs, 1, reason: 'not proved again by itself');
      expect(c.handedTxs, isEmpty);
      expect(c.spendable, all);
      expect(qrHoldLine(c), isNull);
      expect(qrUnfinishedLine(c), allOf(contains('a send of 1 SHE'), contains('not sent')));
      await c.dismissUnfinished();
      expect(qrUnfinishedLine(c), isNull);
      r.again();
      await r.round();
      expect(qrUnfinishedLine(r.c), isNull, reason: 'dismissed for good');
    });

    test('rule 6: the line of a send that was not finished goes when the user sends anew', () async {
      final r = await rig(0x12, coins);
      r.gate = Completer<void>();
      final paying = r.pay('1');
      await r.until(() => r.proofs == 1);
      final file = r.saves.last;
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await paying;
      r.open(file);
      await r.round();
      expect(qrUnfinishedLine(r.c), isNotNull, reason: 'control');
      expect(await r.pay('1'), 'done');
      expect(qrUnfinishedLine(r.c), isNull);
      await r.round();
      r.again();
      expect(qrUnfinishedLine(r.c), isNull);
    });

    test('rule 6: closed while a lock, a vote or a claim of mined credit is proved: said of each, and none goes by itself', () async {
      for (final (i, kind) in const ['lock', 'vote', 'mined'].indexed) {
        final r = await locked(0x14 + 2 * i);
        if (kind == 'mined') await credited(r);
        final asked = r.node.asked.length, before = r.proofs;
        r.gate = Completer<void>();
        final doing = outcome(switch (kind) {
          'lock' => r.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: r.prove),
          'vote' => r.c.vote(lock: lockOf(r), choice: 'hold', fee: testLevy, book: testBook, prove: r.prove),
          _ => r.c.claim(fee: testLevy, book: testBook, prove: r.prove),
        });
        await r.until(() => r.proofs == before + 1);
        final file = r.saves.last;
        r.kill();
        r.gate!.complete();
        r.gate = null;
        await doing;
        r.open(file);
        await r.round();
        await r.round(_tick);
        expect(r.node.asked, hasLength(asked), reason: kind);
        expect(r.proofs, before + 1, reason: kind);
        expect(r.c.handedTxs, isEmpty, reason: kind);
        expect(r.c.votesQueued, 0, reason: kind);
        final what = switch (kind) { 'lock' => 'a lock of', 'vote' => 'a vote', _ => 'a claim of' };
        expect(qrUnfinishedLine(r.c), allOf(contains(what), contains('not sent')), reason: kind);
      }
    });

    test('rule 4: closed after the bytes were saved and before the hand-in: the same bytes go at the next open, with no proof, and the line says it is being sent', () async {
      final r = await rig(0x20, coins);
      r.saved = (s) {
        if (s['handed'] != null) r.kill();
      };
      expect(await r.pay('1'), qrHandInKept);
      expect(r.node.asked, isEmpty, reason: 'control: closed before the hand-in');
      final made = qrHexOf(r.box!.written.single.bytes);
      final c = r.open(r.saves.last);
      expect(qrUnfinishedLine(c), isNull, reason: 'it was finished');
      expect(qrHoldLine(c), allOf(contains('being sent'), isNot(contains('did not answer'))));
      await r.round();
      expect(r.node.askedBytes, [made]);
      expect(r.proofs, 1);
      expect(c.waitingTxs, hasLength(1));
      expect(c.spendable, r.free);
      expect(c.spendable, lessThan(r.all));
      expect(qrHoldLine(c), isNull, reason: 'the node has it: it waits for its block');
      await r.mine();
      expect(testHeld(r.payee), testShe);
    });

    test('rules 3 and 4: closed between two parts of a send: every part was saved before the first went, and the parts follow in their order', () async {
      final r = await rig(0x22, four);
      final parts = r.c.payTxs(_she('7'), testLevy)!;
      expect(parts, greaterThan(1), reason: 'control');
      r.node.conflicts = true;
      var saved = -1;
      r.node.reached = (_) {
        saved = r.box!.files.length;
        r.kill();
      };
      expect(await r.pay('7'), qrHandInKept);
      r.node.reached = null;
      expect(saved, parts, reason: 'all of them on disk when the first was handed in');
      expect(r.filed, hasLength(parts));
      final made = [for (final w in r.box!.written) qrHexOf(w.bytes)];
      final c = r.open(r.saves.last);
      expect(c.handedTxs, hasLength(parts), reason: 'all of them hold their coins');
      expect(c.spendable, isNull);
      await r.round();
      expect(c.spendable, r.free);
      for (var i = 1; i < parts; i++) {
        await r.round(_tick);
      }
      expect(r.node.askedBytes, [made.first, ...made], reason: 'the first again, then the others in order');
      expect(r.proofs, parts);
      await r.mine();
      expect(testHeld(r.payee), _she('7'), reason: 'paid once and in full');
      expect(c.handedTxs, isEmpty);
    });

    test('rule 4: closed after a hand-in with no answer: the same bytes go at once at the next open, and none is proved', () async {
      final r = await rig(0x24, coins, lose: {0}, drops: {0});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      expect(r.c.unansweredTxs, hasLength(1));
      r.again();
      expect(r.c.handedTxs, hasLength(1));
      await r.round();
      expect(r.node.askedBytes, hasLength(2));
      expect(r.node.askedBytes.toSet(), hasLength(1));
      expect(r.proofs, 1);
      expect(r.c.spendable, r.free);
      expect(r.c.waitingTxs, hasLength(1));
      await r.mine();
      expect(testHeld(r.payee), testShe);
    });

    test('rule 4 and i: closed after a yes, and the node starts again without it: handed in again, but not before 6 blocks', () async {
      final r = await rig(0x26, coins);
      expect(await r.pay('1'), 'done');
      await r.round();
      r.node.restart();
      r.again();
      await r.round();
      await r.round(const Duration(minutes: 5));
      await r.blocks(qrAgainBlocks - 1);
      expect(r.node.asked, hasLength(1), reason: 'not before $qrAgainBlocks blocks');
      expect(r.c.handedTxs, hasLength(1));
      await r.blocks(1);
      expect(r.node.askedBytes, hasLength(2));
      expect(r.node.askedBytes.toSet(), hasLength(1));
      expect(r.proofs, 1);
      await r.mine();
      expect(testHeld(r.payee), testShe);
    });

    test('rule 5: a goal closed while its first merges are proved has nothing on its way: it goes on with new ones, and holds nothing in between', () async {
      final r = await rig(0x28, List.filled(20, testShe));
      final all = r.c.spendable!;
      r.gate = Completer<void>();
      final paying = r.pay('9');
      await r.until(() => r.proofs == 1);
      final file = r.saves.last;
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await paying;
      expect(r.node.asked, isEmpty, reason: 'control');
      final c = r.open(file);
      expect(c.handedTxs, isEmpty);
      expect(c.coinGoal, isNotNull);
      expect(c.coinGoal!.waiting, isEmpty);
      await r.round();
      expect(r.node.asked, isNotEmpty, reason: 'the merging goes on');
      expect(c.spendable, lessThan(all));
    });
  });

  group('a2: another choice pressed over a vote with no answer', () {
    for (final (i, (first, then)) in const [('up', 'down'), ('hold', 'up')].indexed) {
      test('CA-R16-F1 / VS-R16-1: $then pressed over $first with no answer, closed while it is proved: said not to be finished, and $first is not handed in as if it were the wish', () async {
        final r = await locked(0xda + 2 * i, lose: {1}, drops: {1});
        await vote(r, first);
        expect(r.node.asked, hasLength(2), reason: 'control');
        expect(r.c.votesUnanswered, 1, reason: 'control');
        final proofs = r.proofs;
        r.gate = Completer<void>();
        final voting = vote(r, then);
        await r.until(() => r.proofs == proofs + 1);
        await r.round();
        final file = r.saves.last;
        r.kill();
        r.gate!.complete();
        r.gate = null;
        await voting;
        r.open(file);
        await r.round();
        await r.round(_tick);
        await r.blocks(1);
        expect(qrUnfinishedLine(r.c), allOf(contains('a vote'), contains('not sent')));
        expect(r.node.asked, hasLength(2), reason: 'the choice pressed last is the wish, not the bytes on disk');
        expect(r.proofs, proofs + 1);
        // It may still land all the same: what it spends is held.
        expect(r.c.handedTxs, hasLength(1));
        expect(r.c.spendable, r.free);
        expect(r.free, lessThan(r.all));
        expect(qrHoldLine(r.c), allOf(contains('another choice'), contains('does not hand it in again'), contains('may still land')));
      });
    }

    test('CA-R16-F1: nor is it handed in again in the wallet that stays open, when the new vote could not be proved', () async {
      final r = await locked(0xde, lose: {1}, drops: {1});
      await vote(r, 'up');
      Future<Uint8List> fails(Map<String, Object?> inputs) async => throw QrError('qr_prover_failed');
      expect(await outcome(r.c.vote(lock: lockOf(r), choice: 'down', fee: testLevy, book: testBook, prove: fails)), 'qr_prover_failed');
      expect(r.c.handedTxs, hasLength(1), reason: 'control');
      await r.round(_tick);
      await r.blocks(2);
      expect(r.node.asked, hasLength(2));
      expect(r.c.spendable, r.free);
    });

    test('CA-R16-F1: a choice pressed while the wallet casts another vote by itself is in the wallet file at once, and is the one cast at the next open', () async {
      final r = await locked(0xe0, unit: 1);
      final casting = await provesSecond(r);
      expect(await vote(r, 'down'), 'done', reason: 'control: the press waits for the vote being cast');
      final file = r.saves.last;
      final votes = [for (final v in file['votes'] as List? ?? const []) (v as Map)['choice']];
      expect(votes, contains('down'));
      expect(votes, isNot(contains('up')));
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await casting.over;
      expect(r.node.asked, hasLength(2), reason: 'control: the vote being cast was not handed in');
      r.open(file);
      for (var i = 0; i < 120 && r.c.sync.ledger.locks.live.single.cast.any((x) => x != 3); i++) {
        await r.mine();
      }
      expect(r.c.sync.ledger.locks.live.single.cast, [3, 3], reason: 'down, with both tags');
    });
  });

  group('b: never paid twice', () {
    for (final (i, said) in const [null, 'mempool_conflict', 'double_spend'].indexed) {
      test('rules 4 and 7: opened twice, handed in again to a node that answers ${said ?? 'ok'}: one payment, and the bytes go', () async {
        final r = await rig(0x30 + 2 * i, coins, lose: {0});
        r.node.answerOf = (_) => said == null ? null : QrSubmitAnswer(false, said);
        expect(await r.pay('1'), 'qr_wallet_timeout');
        for (var n = 0; n < 2; n++) {
          r.again();
          await r.round();
          expect(r.c.handedTxs, hasLength(1), reason: 'the ledger decides, not the answer');
          expect(r.c.spendable, r.free);
          await r.round(_tick);
        }
        expect(r.node.asked.length, greaterThan(1), reason: 'control');
        expect(r.node.askedBytes.toSet(), hasLength(1));
        expect(r.proofs, 1);
        final t = r.c.handedTxs.single;
        await r.mine();
        expect(r.c.handedTxs, isEmpty);
        expect(testHeld(r.payee), testShe);
        final asked = r.node.asked.length;
        await r.lapse(t);
        expect(r.node.asked, hasLength(asked), reason: 'in a block: not handed in again');
        expect(testHeld(r.payee), testShe);
        expect(r.box!.files, isEmpty);
        expect(qrHoldLine(r.c), isNull);
        await r.round();
        expect(r.filed, isEmpty);
      });
    }

    test('rule 4: a node that says it has the coins spent already: the line says that, and never that the send went', () async {
      final r = await rig(0x36, coins);
      r.node.answerOf = (_) => const QrSubmitAnswer(false, 'double_spend');
      expect(await r.pay('1'), qrHandInKept);
      expect(r.c.unansweredTxs, hasLength(1));
      expect(r.c.waitingTxs, isEmpty);
      expect(qrHoldLine(r.c), allOf(contains('already has'), isNot(contains('did not answer'))));
    });
  });

  group('c: each stop', () {
    test('rule 4: a block holds it: the bytes stay until no other branch can matter, then go', () async {
      final r = await rig(0x40, coins);
      expect(await r.pay('1'), 'done');
      final t = r.c.handedTxs.single;
      await r.mine();
      expect(r.c.handedTxs, isEmpty);
      expect(r.box!.files, hasLength(1), reason: 'a change of branch can take the block back');
      await r.lapse(t);
      expect(r.box!.files, isEmpty);
      expect(r.node.asked, hasLength(1));
    });

    test('what the blocks say of a payment known by its opening alone: only at the tip, and of a coin that another branch takes away and brings back', () async {
      final r = await rig(0x44, [_she('8')]);
      final from = r.chain.height;
      final List<QrLedgerSnapshot> marks = [for (final l in r.chain.ledgers) l.snapshot(light: true)];
      expect(await r.pay('1'), 'done');
      await r.mine();
      await r.blocks(24);
      // A payment of the change.
      final top = qrBuildSpend(ledger: r.c.sync.ledger, to: r.to, amount: testShe, fee: testLevy, book: testBook);
      final receipt = {'value': testShe.toInt(), 'rho': qrHexOf(Uint8List.fromList(((top.circuit['rhos']! as List).first as List).cast<int>()))};
      expect(r.c.openingFate(receipt), QrOpeningFate.unspent);
      for (final (i, l) in r.chain.ledgers.indexed) {
        l.restore(marks[i]);
      }
      r.chain.blocks.removeRange(from, r.chain.blocks.length);
      r.chain.empty(from + 27);
      r.again();
      expect(r.c.openingFate(receipt), isNull, reason: 'not at the tip yet');
      await r.round(const Duration(seconds: 90));
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(r.c.openingFate(receipt), isNull, reason: 'its coin is not there');
      await r.blocks(qrAgainBlocks);
      await r.mine();
      expect(r.c.sync.ledger.notes.where((n) => n.spentAt == null), hasLength(1), reason: 'control');
      expect(r.c.openingFate(receipt), QrOpeningFate.unspent);
      final at = r.dial;
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      await r.round(const Duration(seconds: 90));
      expect(r.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
      expect(r.c.openingFate(receipt), isNull);
      r.dial = at;
    });

    test('rules 4 and 7: a change of branch takes its block back: it holds its coins again, and the same bytes go again', () async {
      final r = await rig(0x42, coins);
      expect(await r.pay('1'), 'done');
      final from = r.chain.height;
      final List<QrLedgerSnapshot> marks = [for (final l in r.chain.ledgers) l.snapshot(light: true)];
      await r.mine();
      expect(r.c.handedTxs, isEmpty, reason: 'control');
      for (final (i, l) in r.chain.ledgers.indexed) {
        l.restore(marks[i]);
      }
      r.chain.blocks.removeRange(from, r.chain.blocks.length);
      // The other branch has more work before the wallet asks: one of equal work is not followed, and the
      // only node would be put aside as faulty.
      r.chain.empty(from + 2);
      await r.round(const Duration(seconds: 90));
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(r.c.handedTxs, hasLength(1));
      expect(r.c.spendable, r.free);
      await r.blocks(qrAgainBlocks);
      expect(r.node.askedBytes, hasLength(2));
      expect(r.node.askedBytes.toSet(), hasLength(1));
      await r.mine();
      expect(testHeld(r.payee), testShe);
      expect(r.proofs, 1);
    });

    test('rule 4: another device spent its coin: it is over, said, and not handed in again', () async {
      final r = await rig(0x44, [_she('4')], lose: {0}, drops: {0});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      final file = r.saves.last, bytes = r.box!;
      final t = r.c.handedTxs.single;
      r.kill();
      // The other device: the same seed, its own file and its own byte store.
      r.box = MemoryOutbox();
      r.open();
      await r.round();
      expect(await r.pay('2'), 'done', reason: 'control');
      r.node.mine();
      r.kill();
      r.box = bytes;
      final asked = r.node.asked.length;
      r.open(file);
      await r.round();
      expect(r.c.handedTxs, isEmpty);
      expect(qrHoldLine(r.c), contains('Another transaction spent'));
      await r.lapse(t);
      expect(r.node.asked, hasLength(asked));
      expect(r.box!.files, isEmpty);
      expect(testHeld(r.payee), two);
    });

    test('rule 4: refused for good when it is handed in again: its coins stay held, and it is not handed in again, until no block can hold it', () async {
      final r = await rig(0x46, coins, lose: {0}, drops: {0});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      r.node.answerOf = (_) => const QrSubmitAnswer(false, 'spend_proof:refused');
      r.again();
      await r.round();
      expect(r.node.asked, hasLength(2));
      final t = r.c.handedTxs.single;
      expect(r.c.spendable, r.free);
      expect(r.free, lessThan(r.all));
      expect(r.box!.files.keys, [qrHexOf(t.digest)]);
      expect(qrHoldLine(r.c), allOf(contains('a send of 1 SHE'), contains('spend_proof:refused'), contains('may still land'), isNot(contains('not sent'))));
      await r.round(_tick);
      await r.blocks(7);
      expect(r.node.asked, hasLength(2));
      await r.lapse(t);
      expect(r.node.asked, hasLength(2));
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, r.all);
      expect(r.box!.files, isEmpty);
      expect(qrHoldLine(r.c), contains('not sent'));
    });

    test('rule 4: no node takes it until no block can hold it: tried once a block, then its coins are free, the bytes go, and the line is the one of before', () async {
      final r = await rig(0x4a, coins);
      r.node.answer = _full;
      expect(await r.pay('1'), qrHandInKept, reason: 'try later: kept');
      expect(qrHoldLine(r.c), allOf(contains('has not taken'), contains('by itself')));
      final t = r.c.handedTxs.single;
      await r.round(_tick);
      await r.round(_tick);
      expect(r.node.asked, hasLength(1), reason: 'not again at the same block');
      await r.blocks(1);
      expect(r.node.asked, hasLength(2));
      await r.lapse(t);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, r.all);
      expect(r.box!.files, isEmpty);
      expect(qrHoldLine(r.c), allOf(contains('none can any more'), contains('not sent')));
      final asked = r.node.asked.length;
      await r.blocks(2);
      expect(r.node.asked, hasLength(asked));
      expect(r.node.askedBytes.toSet(), hasLength(1));
    });

    test('rule 4: a node that does not know its anchor may be behind: it is kept and handed in again', () async {
      final r = await rig(0x4c, coins);
      r.node.answerOf = (n) => n == 0 ? const QrSubmitAnswer(false, 'anchor_unknown') : null;
      expect(await r.pay('1'), qrHandInKept);
      expect(r.c.handedTxs, hasLength(1));
      await r.blocks(1);
      expect(r.node.askedBytes.toSet(), hasLength(1));
      expect(r.node.asked, hasLength(2));
      expect(r.c.waitingTxs, hasLength(1));
    });
  });

  group('d: the pace', () {
    test('rule 4: at most one hand-in again in 10 s, the oldest first', () async {
      final r = await rig(0x50, four, lose: {0, 1}, drops: {0, 1});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      expect(await r.pay('1'), 'qr_wallet_timeout');
      final [first, second] = r.node.askedBytes;
      await r.round();
      expect(r.node.asked, hasLength(2));
      await r.round(_tick);
      expect(r.node.askedBytes.skip(2), [first]);
      await r.round();
      await r.round(const Duration(seconds: 9));
      expect(r.node.asked, hasLength(3));
      await r.round(const Duration(seconds: 1));
      expect(r.node.askedBytes.skip(2), [first, second]);
    });

    test('rule 4: a node that asks to wait is given longer each time', () async {
      final r = await rig(0x52, coins, lose: {0}, drops: {0});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      r.node.answer = const QrSubmitAnswer(false, 'wallet_submit_rate');
      await r.round(_tick);
      expect(r.node.asked, hasLength(2));
      await r.round(_tick);
      expect(r.node.asked, hasLength(2));
      await r.round(_tick);
      expect(r.node.asked, hasLength(3), reason: 'after 20 s');
      await r.round(const Duration(seconds: 30));
      expect(r.node.asked, hasLength(3));
      r.node.answer = const QrSubmitAnswer(true, null);
      await r.round(_tick);
      expect(r.node.asked, hasLength(4), reason: 'after 40 s');
      expect(r.c.waitingTxs, hasLength(1));
    });

    test('rule 4: never in front of a send the user is making', () async {
      final r = await rig(0x54, four, lose: {0}, drops: {0});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      r.gate = Completer<void>();
      final paying = r.pay('1');
      await r.until(() => r.proofs == 2);
      await r.round(const Duration(minutes: 1));
      expect(r.node.asked, hasLength(1), reason: 'the user\'s own comes first');
      r.gate!.complete();
      expect(await paying, 'done');
      await r.round(_tick);
      final asked = r.node.askedBytes;
      expect(asked, hasLength(3));
      expect(asked[1], isNot(asked[0]));
      expect(asked[2], asked[0]);
    });

    testWidgets('WH-R16-3 / CA-R16-F4: a send of the user\'s goes at once, though one handed in again waits for its answer; that one is tried again later', (t) async {
      late _Rig r;
      await t.runAsync(() async {
        r = await rig(0xe2, four, lose: {0}, drops: {0});
        expect(await r.pay('1'), 'qr_wallet_timeout', reason: 'control');
      });
      r.node.stuck = {1};
      unawaited(r.round(_tick));
      for (var i = 0; i < 100 && r.node.asked.length < 2; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(r.node.asked, hasLength(2), reason: 'control: handed in again, and not answered');
      String? done;
      unawaited(r.pay('1').then((said) => done = said));
      for (var i = 0; i < 100 && done == null; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final asked = r.node.askedBytes;
      expect(asked, hasLength(3), reason: 'within 10 s');
      expect(asked[1], asked[0]);
      expect(asked[2], isNot(asked[0]));
      expect(done, 'done');
      r.chain.empty(r.chain.height + 1);
      unawaited(r.round(const Duration(seconds: 90)));
      for (var i = 0; i < 100 && r.node.asked.length < 4; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(r.node.askedBytes.skip(3), [asked[0]]);
      expect(r.proofs, 2);
      r.kill();
      await t.pump(const Duration(minutes: 2));
    });

    test('rule 9: handed in again to the node that had it; to the one the wallet follows only after that one was gone for a while', () async {
      const one = QrNodeAddress('one', 1, ownMachine: true), other = QrNodeAddress('other', 2, ownMachine: true);
      final r = _Rig(0x56, coins, lose: {0}, drops: {0});
      final second = _Node(r.chain);
      var gone = false;
      r
        ..addresses = const [one]
        ..dial = (a) => a == other ? second : (gone ? throw const SocketException('gone') : r.node);
      r.open();
      await r.round();
      expect(await r.pay('1'), 'qr_wallet_timeout');
      await r.round();
      r.addresses = const [other, one];
      r.again();
      await r.round();
      expect(r.c.node, other, reason: 'control: another node is followed now');
      expect(second.asked, isEmpty);
      expect(r.node.asked, hasLength(2));
      r.node.restart();
      gone = true;
      await r.blocks(qrAgainBlocks);
      expect(second.asked, isEmpty, reason: 'the first may be back in a moment');
      await r.round(qrAgainAway);
      expect(second.askedBytes, [r.node.askedBytes.first]);
      expect(r.proofs, 1);
    });
  });

  group('e: the disk', () {
    test('rule 2: the bytes cannot be written: nothing is handed in, nothing is held, and the form says so', () async {
      final r = await rig(0x60, coins);
      final all = r.c.spendable!;
      r.box!.room = 0;
      final why = await r.pay('1');
      expect(why, 'qr_wallet_file');
      expect(qrSendFaultLine(why), allOf(contains('could not be written'), contains('Nothing was sent')));
      expect(r.node.asked, isEmpty);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, all);
      await r.round(_tick);
      expect(r.filed, isEmpty);
      expect(r.node.asked, isEmpty);
    });

    test('rule 2: room for the first part of a send only: no part is handed in, and no bytes stay', () async {
      final r = await rig(0x62, four);
      final all = r.c.spendable!;
      r.box!.room = 1;
      expect(await r.pay('7'), 'qr_wallet_file');
      expect(r.node.asked, isEmpty);
      expect(r.c.spendable, all);
      expect(r.box!.files, isEmpty);
    });

    test('rule 2: the wallet file cannot be written: nothing is handed in, nothing is held, and no bytes stay', () async {
      final r = await rig(0x64, coins);
      final all = r.c.spendable!;
      r.saveFails = true;
      expect(await r.pay('1'), 'qr_wallet_file');
      expect(r.node.asked, isEmpty);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, all);
      expect(r.box!.files, isEmpty);
    });

    test('rule 2: a claim says the same', () {
      expect(qrClaimFaultLine('qr_wallet_file'), allOf(contains('could not be written'), contains('Nothing was claimed')));
    });

    test('rule 1: damaged or missing bytes are none: not handed in, and the transaction is held as one with no answer', () async {
      for (final (i, missing) in const [false, true].indexed) {
        final r = await rig(0x66 + 2 * i, coins, lose: {0}, drops: {0});
        expect(await r.pay('1'), 'qr_wallet_timeout');
        r.kill();
        missing ? r.box!.files.clear() : r.box!.damage();
        r.open(r.saves.last);
        await r.round();
        await r.round(_tick);
        await r.blocks(8);
        expect(r.node.asked, hasLength(1), reason: 'missing: $missing');
        expect(r.c.handedTxs, hasLength(1));
        expect(r.c.spendable, r.free);
        expect(r.c.spendable, lessThan(r.all));
        expect(qrHoldLine(r.c), allOf(contains('did not answer'), contains('may still land'), isNot(contains('by itself'))));
        await r.lapse(r.c.handedTxs.single);
        expect(r.c.spendable, r.all);
      }
    });
  });

  group('f: the wallet proves nothing anew while the first can land', () {
    test('rule 5: a vote with no answer: the same bytes again; proved anew only when no block can hold them', () async {
      final r = await locked(0x70, lose: {1}, drops: {1});
      r.node.answerOf = (n) => n == 0 ? null : _full;
      final before = r.proofs;
      await outcome(r.c.vote(lock: lockOf(r), choice: 'hold', fee: testLevy, book: testBook, prove: r.prove));
      expect(r.proofs, before + 1, reason: 'control');
      expect(r.c.votesQueued, 1, reason: 'control');
      final t = r.c.handedTxs.single;
      await r.round(_tick);
      await r.blocks(3);
      expect(r.node.asked.length, greaterThan(2), reason: 'control');
      expect(r.node.askedBytes.skip(1).toSet(), hasLength(1));
      expect(r.proofs, before + 1);
      await r.lapse(t);
      r.node.answerOf = null;
      for (var i = 0; i < 40 && r.proofs == before + 1; i++) {
        await r.blocks(1);
      }
      expect(r.proofs, before + 2);
      for (var i = 0; i < 5 && r.c.waitingTxs.isEmpty; i++) {
        await r.blocks(1);
      }
      expect(r.proofs, before + 2);
      await r.mine();
      expect(r.c.sync.ledger.locks.live.single.cast.first, 2, reason: 'hold, once');
    });

    test('rule 5: a vote taken when it is handed in again is not cast a second time', () async {
      final r = await locked(0x72, lose: {1}, drops: {1});
      await outcome(r.c.vote(lock: lockOf(r), choice: 'up', fee: testLevy, book: testBook, prove: r.prove));
      final proofs = r.proofs;
      r.again();
      await r.round();
      await r.round(_tick);
      expect(r.node.asked, hasLength(3));
      expect(r.c.votesQueued, 0);
      expect(r.c.votesUnanswered, 0);
      expect(r.c.voteFaults, isEmpty);
      await r.mine();
      await r.blocks(3);
      expect(r.proofs, proofs);
      expect(r.c.sync.ledger.locks.live.single.cast.first, 1);
    });

    test('VS-R16-2: a vote made again and refused for good: both are held, and whichever lands is known', () async {
      final r = await locked(0xe4, lose: {1, 2}, drops: {2});
      await vote(r, 'hold');
      final first = r.c.handedTxs.single;
      await vote(r, 'hold');
      expect(r.node.asked, hasLength(3), reason: 'control');
      expect(r.node.askedBytes[2], isNot(r.node.askedBytes[1]), reason: 'control: proved anew');
      final again = r.c.handedTxs.single;
      r.node.answerOf = (n) => n == 3 ? const QrSubmitAnswer(false, 'reserve_proof:refused') : null;
      await r.round(_tick);
      expect(r.node.asked, hasLength(4), reason: 'control');
      void held() {
        expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), [qrHexOf(again.digest)]);
        expect(r.c.spendable, r.free);
        expect(r.free, lessThan(r.all));
        expect(qrHoldLine(r.c), contains('may still land'));
      }

      held();
      expect(r.c.lastBlockOf(r.c.handedTxs.single).block, greaterThanOrEqualTo(r.c.lastBlockOf(first).block));
      await r.round();
      r.again();
      await r.round();
      held();
      await r.mine();
      expect(r.c.sync.ledger.locks.live.single.cast.first, 2, reason: 'the first one lands');
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.voteFaults, isEmpty);
    });

    test('VS-R16-2: and once no block can hold either, everything is free', () async {
      final r = await locked(0xe6, lose: {1, 2}, drops: {1, 2});
      await vote(r, 'hold');
      final first = r.c.handedTxs.single;
      await vote(r, 'hold');
      r.node.answerOf = (n) => n == 3 ? const QrSubmitAnswer(false, 'reserve_proof:refused') : null;
      await r.round(_tick);
      expect(r.c.handedTxs, hasLength(1), reason: 'control');
      expect(r.c.lastBlockOf(r.c.handedTxs.single).block, greaterThanOrEqualTo(r.c.lastBlockOf(first).block));
      final again = r.c.handedTxs.single;
      await r.lapse(again);
      // The vote is still owed, and proved anew: nothing else is held.
      expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), isNot(anyOf(contains(qrHexOf(first.digest)), contains(qrHexOf(again.digest)))));
      expect(r.c.handedTxs.every((t) => t.at > r.c.lastBlockOf(again).block), isTrue);
      expect(r.c.spendable, r.free);
    });

    // Fails when _handedJson leaves out the hand-in before the one being proved.
    test('CA-R16-F5 / VS-R16-6: a vote made again, closed while it is proved: the first one is in the wallet file with its bytes, is held, and goes again', () async {
      final r = await locked(0xe8, lose: {1}, drops: {1});
      await vote(r, 'hold');
      final first = r.c.handedTxs.single, bytes = r.node.askedBytes.last;
      final proofs = r.proofs;
      r.gate = Completer<void>();
      final voting = vote(r, 'hold');
      await r.until(() => r.proofs == proofs + 1);
      await r.round();
      final filed = [for (final h in r.filed) if (h['kind'] == 'vote') h];
      expect(filed, hasLength(1));
      expect(filed.single['digest'], qrHexOf(first.digest));
      expect(filed.single['bytes'], isNotNull);
      final file = r.saves.last;
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await voting;
      r.open(file);
      await r.round();
      expect(r.c.handedTxs, hasLength(1));
      expect(r.c.spendable, r.free);
      expect(r.free, lessThan(r.all));
      expect(qrUnfinishedLine(r.c), isNull, reason: 'that same vote is still on its way');
      expect(r.node.asked, hasLength(3));
      expect(r.node.askedBytes.last, bytes);
    });

    test('rule 5: a merge of a goal with no answer: the same bytes again; the step is made anew only when no block can hold it', () async {
      final r = await rig(0x74, List.filled(20, testShe), lose: {0}, drops: {0});
      r.node.answerOf = (_) => _full;
      expect(await r.pay('9'), qrMergeUnanswered);
      expect(r.proofs, 1, reason: 'control');
      final t = r.c.handedTxs.single;
      await r.round(_tick);
      await r.blocks(3);
      expect(r.node.asked.length, greaterThan(2), reason: 'control');
      expect(r.node.askedBytes.toSet(), hasLength(1));
      expect(r.proofs, 1);
      await r.lapse(t);
      r.node.answerOf = null;
      for (var i = 0; i < 40 && r.proofs == 1; i++) {
        await r.blocks(1);
      }
      expect(r.proofs, greaterThan(1));
      expect(r.c.coinGoal, isNotNull);
    });

    test('rule 5: a claim the wallet makes by itself: its shares are held and the same bytes go; a new one only when no block can hold it', () async {
      final r = await rig(0x76, coins, lose: {0}, drops: {0});
      await credited(r);
      r.node.answerOf = (_) => _full;
      expect(await outcome(r.c.claim(fee: testLevy, book: testBook, prove: r.prove)), 'qr_wallet_timeout');
      final t = r.c.handedTxs.single;
      final auto = QrAutoClaim(controller: r.c, claim: () => r.c.claim(fee: testLevy, book: testBook, prove: r.prove), levy: testLevy)..set(true);
      addTearDown(auto.dispose);
      await r.round(_tick);
      // A credit of somebody else's: the claim tree moves on, so the claim's last block is fixed.
      r.chain.add(credits: [
        {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xe1},
      ]);
      await r.round(const Duration(seconds: 90));
      await r.blocks(3);
      expect(r.node.asked.length, greaterThan(2), reason: 'control');
      expect(r.node.askedBytes.toSet(), hasLength(1));
      expect(r.proofs, 1);
      expect(r.c.claimNext, isEmpty);
      await r.lapse(t);
      expect(r.box!.files.length, lessThan(2));
      expect(r.c.claimNext.isNotEmpty || r.proofs > 1, isTrue, reason: 'the shares are free for a new claim');
    });
  });

  group('g: a backup', () {
    test('rule 1: it names no bytes and no unfinished send, and a wallet restored from it hands nothing in', () async {
      final r = await rig(0x80, coins, lose: {0}, drops: {0});
      expect(await r.pay('1'), 'qr_wallet_timeout');
      await r.round();
      final dir = Directory.systemTemp.createTempSync('qr-outbox-backup-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final from = ShearSession(store: File('${dir.path}/a.json'))
        ..qrState = {
          ...r.saves.last,
          'unfinished': [
            {'kind': 'send', 'amount': '5', 'at': 1},
          ],
        };
      expect(((from.qrState!['handed'] as List).single as Map)['bytes'], isNotNull, reason: 'control');
      final backup = jsonDecode(jsonEncode(from.fluxBackup())) as Map<String, dynamic>;
      final told = jsonEncode(backup);
      for (final name in const ['"bytes"', '"node"', '"sent"', '"unfinished"']) {
        expect(told, isNot(contains(name)));
      }
      expect(((from.qrState!['handed'] as List).single as Map)['bytes'], isNotNull, reason: 'the open wallet keeps its own');
      final to = ShearSession(store: File('${dir.path}/b.json'))..applyFluxBackup(backup);
      r.kill();
      r.open(to.qrState!.cast<String, Object?>());
      await r.round();
      await r.round(_tick);
      await r.blocks(8);
      expect(r.node.asked, hasLength(1));
      expect(r.c.handedTxs, hasLength(1), reason: 'held as before: it may still land');
      expect(qrHoldLine(r.c), isNot(contains('by itself')));
    });

    test('rule 1: a backup of before this rule, or one made by hand, is stripped when it is read', () {
      final dir = Directory.systemTemp.createTempSync('qr-outbox-backup-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final s = ShearSession(store: File('${dir.path}/a.json'))
        ..applyFluxBackup({
          'v': 1,
          'qrState': {
            'handed': [
              {'kind': 'send', 'bytes': 'ab' * 32, 'node': 'n:1', 'sent': 1, 'okAt': 3},
              {'kind': 'merge', 'making': 1},
            ],
            'unfinished': const [],
          },
        });
      expect(s.qrState, {
        'handed': [
          {'kind': 'send'},
        ],
      });
    });
  });

  group('h: older wallet files', () {
    test('rule 10: a file of before the byte store: its open transaction is held and said as before, and not handed in', () async {
      final r = await rig(0x90, coins, lose: {0}, drops: {0}, boxed: false);
      expect(await r.pay('1'), 'qr_wallet_timeout');
      await r.round();
      expect(r.filed.single.keys.toSet().intersection(const {'bytes', 'node', 'sent', 'okAt', 'said', 'unlock', 'making'}), isEmpty, reason: 'control: the older form');
      final line = qrHoldLine(r.c);
      r.kill();
      r.box = MemoryOutbox();
      r.open(r.saves.last);
      await r.round();
      expect(qrHoldLine(r.c), line);
      await r.round(_tick);
      await r.blocks(8);
      expect(r.node.asked, hasLength(1));
      final t = r.c.handedTxs.single;
      await r.lapse(t);
      expect(r.c.spendable, r.all);
      expect(qrHoldLine(r.c), contains('none can any more'));
    });

    test('rule 10: a file of v11.2.1 opens as before', () async {
      final r = await rig(0x92, coins, boxed: false);
      await r.c.saveState();
      final file = {...r.saves.last}
        ..remove('handed')
        ..remove('shownTags');
      final all = r.c.spendable;
      r.kill();
      r.box = MemoryOutbox();
      r.open(file);
      await r.round();
      expect(r.c.spendable, all);
      expect(r.c.handedTxs, isEmpty);
      expect(qrHoldLine(r.c), isNull);
      expect(qrUnfinishedLine(r.c), isNull);
      expect(await r.pay('1'), 'done');
    });

    test('rule 1: bytes no transaction of the file names are cleared away at the tip', () async {
      final r = _Rig(0x94, coins);
      r.box!.files['ab' * 48] = Uint8List(3);
      r.open();
      await r.round();
      await r.round();
      expect(r.box!.files, isEmpty);
    });
  });

  group('i: a yes is no proof', () {
    test('rules 4 and 7: a node that says yes and never has it in a block: held all the while, handed in again every 6 blocks, then free', () async {
      final r = await rig(0xa0, coins);
      expect(await r.pay('1'), 'done');
      final t = r.c.handedTxs.single;
      while (r.chain.height < r.c.lastBlockOf(t).block) {
        final asked = r.node.asked.length, height = r.chain.height;
        r.node.restart();
        await r.blocks(qrAgainBlocks < r.c.lastBlockOf(t).block - height ? qrAgainBlocks : 1);
        expect(r.node.asked.length, lessThanOrEqualTo(asked + 1), reason: 'block ${r.chain.height}');
        if (r.chain.height > r.c.lastBlockOf(t).block) break;
        expect(r.c.handedTxs, hasLength(1), reason: 'block ${r.chain.height}');
        expect(r.c.spendable, r.free);
        expect(r.c.spendable, lessThan(r.all));
      }
      expect(r.node.asked.length, greaterThan(4));
      expect(r.node.askedBytes.toSet(), hasLength(1));
      expect(r.proofs, 1);
      await r.lapse(t);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, r.all);
      expect(testHeld(r.payee), BigInt.zero);
      expect(r.box!.files, isEmpty);
      expect(qrHoldLine(r.c), allOf(contains('No block took a send of 1 SHE'), contains('none can any more'), contains('not sent')));
    });

    // The node has the block and the wallet has not read it: the refusal says that something spent the coin,
    // not what.
    for (final (i, (kind, said)) in const [('send', 'double_spend'), ('vote', 'lock_spent'), ('mined', 'double_claim')].indexed) {
      test('rules 4 and 7: a $kind in a block the wallet has not read, handed in again and refused ($said): held until that block is read, then landed', () async {
        final first = kind == 'vote' ? 1 : 0;
        final r = kind == 'vote' ? await locked(0xc0 + 2 * i, lose: {first}) : await rig(0xc0 + 2 * i, coins, lose: {first});
        if (kind == 'mined') await credited(r);
        final proofs = r.proofs;
        final why = await switch (kind) {
          'send' => r.pay('1'),
          'vote' => outcome(r.c.vote(lock: lockOf(r), choice: 'up', fee: testLevy, book: testBook, prove: r.prove)),
          _ => outcome(r.c.claim(fee: testLevy, book: testBook, prove: r.prove)),
        };
        if (kind != 'vote') expect(why, 'qr_wallet_timeout', reason: 'control');
        final t = r.c.handedTxs.single;
        void held() {
          expect(r.c.handedTxs.map((h) => h.digest), [t.digest], reason: 'the ledger decides, not the answer');
          expect(r.c.spendable, r.free);
          if (kind != 'mined') expect(r.c.spendable, lessThan(r.all));
          expect(r.c.claimNext, isEmpty);
          expect(r.c.voteFaults, isEmpty);
          expect(qrUnfinishedLine(r.c), isNull);
          expect('${qrHoldLine(r.c)} ${qrClaimingLine(r.c)}', allOf(contains('may still land'), isNot(contains('refused')), isNot(contains('was not')), isNot(contains('free again'))));
        }

        held();
        r.node.shows = r.chain.height;
        r.node.mine();
        r.node.answerOf = (_) => QrSubmitAnswer(false, said);
        await r.round(_tick);
        expect(r.node.asked, hasLength(first + 2), reason: 'control: handed in again before the block is read');
        expect(r.node.askedBytes.skip(first).toSet(), hasLength(1));
        expect(r.c.sync.ledger.height, r.chain.height - 1, reason: 'control: that block is not read');
        held();
        await r.round(_tick);
        held();
        r.node.shows = null;
        await r.round(_tick);
        expect(r.c.sync.ledger.height, r.chain.height, reason: 'control');
        void landed() {
          expect(r.c.handedTxs, isEmpty);
          expect(r.c.claimNext, isEmpty);
          expect(r.c.voteFaults, isEmpty);
          expect(r.c.votesQueued, 0);
          expect(qrHoldLine(r.c), isNull);
          expect(qrClaimingLine(r.c), isNull);
          expect(qrUnfinishedLine(r.c), isNull);
          expect(r.node.asked, hasLength(first + 2));
          expect(r.proofs, proofs + 1);
        }

        landed();
        expect(r.box!.files.keys, contains(qrHexOf(t.digest)), reason: 'a change of branch can take the block back');
        if (kind == 'send') expect(testHeld(r.payee), testShe);
        if (kind == 'vote') expect(r.c.sync.ledger.locks.live.single.cast.first, 1);
        // Somebody else's credit moves the claim tree on, so a claim's last block is fixed.
        r.chain.add(credits: [
          {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xe2},
        ]);
        await r.round(const Duration(seconds: 90));
        await r.lapse(t);
        landed();
        expect(r.box!.files, isEmpty);
        await r.round();
        expect(r.filed, isEmpty);
      });
    }
  });

  group('j: a send of several transactions, refused for good at a later one', () {
    const floor = QrSubmitAnswer(false, 'levy_floor');

    // What the wallet says of a send of which one part went, and `no`, which a node refused.
    void cut(_Rig r, QrHandedTx no) {
      expect(qrHoldLine(r.c),
          allOf(startsWith('A node refused a part, ${sheText(no.amount)} SHE, of your send of 7 SHE (levy_floor).'), contains('may still land until block ${r.c.lastBlockOf(no).block}'), isNot(contains('not sent'))));
      expect(qrUnfinishedLine(r.c), isNull);
    }

    for (final (i, again) in const [false, true].indexed) {
      test('rule 4: ${again ? 'when it is handed in again' : 'at its first hand-in'}: what went is said, and that the other part may still land; both are held', () async {
        final r = await rig(0xc8 + 2 * i, four);
        expect(r.c.payTxs(_she('7'), testLevy), 2, reason: 'control');
        r.node.answerOf = (n) => n == (again ? 2 : 1) ? floor : (again && n == 1 ? _full : null);
        final why = await r.pay('7');
        final t = r.c.handedTxs.first, no = r.c.handedTxs.last;
        expect(no.digest, isNot(t.digest), reason: 'control');
        if (again) {
          expect(why, qrHandInKept);
          await r.blocks(1);
        } else {
          expect(why, 'qr_pay_partial:${t.amount}:qr_refused_held');
          expect(qrSendFaultLine(why), allOf(contains('Only ${sheText(t.amount)} SHE of it'), contains('may still land'), contains('nothing after it was sent')));
        }
        final asked = r.node.asked.length;
        void stands() {
          cut(r, no);
          expect(r.box!.files.keys, unorderedEquals([qrHexOf(t.digest), qrHexOf(no.digest)]));
          expect(r.c.spendable, BigInt.zero);
        }

        stands();
        await r.round();
        r.again();
        await r.round();
        stands();
        await r.round(_tick);
        expect(r.node.asked, hasLength(asked), reason: 'not handed in again');
        await r.mine();
        stands();
        expect(testHeld(r.payee), t.amount);
        await r.lapse(no);
        expect(qrHoldLine(r.c), allOf(startsWith('No block took a part, ${sheText(no.amount)} SHE, of your send of 7 SHE, and none can any more'), contains('not sent')));
        expect(r.c.spendable, r.all);
        expect(r.proofs, 2);
      });
    }

    // Closed as the first part went, before the wallet file had that it went.
    Future<_Rig> cutShort(int seed) async {
      final r = await rig(seed, four);
      r.node.reached = (_) => r.kill();
      expect(await r.pay('7'), qrHandInKept, reason: 'control');
      r.node.reached = null;
      expect(r.node.asked, hasLength(1), reason: 'control');
      r.node.answerOf = (n) => n == 1 ? floor : null;
      return r;
    }

    test('rules 4 and 7: the part a block holds is never said not to have gone, though the wallet was closed before it knew', () async {
      final r = await cutShort(0xcc);
      r.node.mine();
      r.open(r.saves.last);
      final t = r.c.handedTxs.first, no = r.c.handedTxs.last;
      await r.round();
      expect(r.node.asked, hasLength(2), reason: 'control: the other part went, and was refused');
      expect(testHeld(r.payee), t.amount, reason: 'control');
      cut(r, no);
      expect(r.c.handedTxs.map((h) => h.digest), [no.digest]);
    });

    test('rule 7: closed before the wallet file had what became of the first part, which is refused at the next open: the other part, of which it is not known whether a node has it, is held as well, and does not go by itself', () async {
      final r = await cutShort(0xce);
      r.node.restart();
      r.open(r.saves.last);
      final both = r.c.handedTxs;
      await r.round();
      expect(r.node.asked, hasLength(2), reason: 'control: the first part again, refused');
      expect(r.c.handedTxs.map((h) => h.digest), [for (final t in both) t.digest]);
      // FUX-R16-1 and FUX-R16-2.
      void stands() {
        expect(
            qrHoldLine(r.c),
            allOf(contains('levy_floor'), contains('a node refused an earlier part: the wallet does not hand it in again'), contains('may still land'), isNot(contains('did not answer')),
                isNot(contains('by itself')), isNot(contains('another choice')), isNot(contains('not sent'))));
        expect(r.c.handedTxs, hasLength(2));
        expect(r.c.spendable, r.free);
        expect(r.free, BigInt.zero);
        expect(r.box!.files, hasLength(2));
        expect(r.node.asked, hasLength(2));
      }

      stands();
      r.node.answerOf = null;
      await r.round(_tick);
      await r.blocks(qrAgainBlocks + 1);
      r.again();
      await r.round();
      stands();
      await r.lapse(both.last);
      await r.lapse(both.first);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, r.all);
      expect(qrHoldLine(r.c), contains('not sent'));
      expect(r.box!.files, isEmpty);
    });
  });

  group('k: Reserve', () {
    // The running epoch ends in 30 blocks: a lock asked for now would unlock with it.
    Future<_Rig> nearEnd(int seed, {Set<int> lose = const {}, Set<int> drops = const {}}) async {
      final r = await locked(seed, lose: lose, drops: drops);
      r.chain.empty(r.chain.height + r.c.sync.ledger.locks.epochBlocksLeft! - 30);
      await r.round(const Duration(hours: 12));
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(r.c.sync.ledger.locks.epochBlocksLeft, 30, reason: 'control');
      expect(r.c.handedTxs, isEmpty, reason: 'control');
      return r;
    }

    // That epoch is over, and the terms have moved.
    Future<void> pastEnd(_Rig r) async {
      final before = r.c.sync.ledger.locks.nextLockUnlock;
      r.chain.empty(r.chain.height + 30);
      await r.round(const Duration(minutes: 45));
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(r.c.sync.ledger.locks.nextLockUnlock, greaterThan(before), reason: 'control');
    }

    test('rule 4: a lock no node had when its terms moved is not made: its coins are free, its bytes go, and that is said', () async {
      final r = await nearEnd(0xd0);
      r.gate = Completer<void>();
      final proofs = r.proofs;
      final locking = outcome(r.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: r.prove));
      await r.until(() => r.proofs == proofs + 1);
      final dial = r.dial;
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      r.gate = null;
      expect(await locking, qrHandInKept);
      expect(r.node.asked, hasLength(1), reason: 'control: no node had it');
      expect(r.c.handedTxs, hasLength(1));
      expect(r.box!.files, hasLength(1));
      r.dial = dial;
      await pastEnd(r);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, r.all);
      expect(r.box!.files, isEmpty);
      expect(qrHoldLine(r.c), isNull);
      expect(qrUnfinishedLine(r.c), allOf(contains('the terms of a lock of'), contains('moved before a node had it'), contains('not sent')));
      await r.blocks(2);
      expect(r.node.asked, hasLength(1), reason: 'never on terms the user did not ask for');
      expect(r.c.sync.ledger.locks.live, hasLength(1));
    });

    test('rules 4 and 7: a lock a node may have when its terms moved: not handed in again, and held until no block can hold it', () async {
      final r = await nearEnd(0xd2, lose: {1}, drops: {1});
      expect(await outcome(r.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: r.prove)), 'qr_wallet_timeout');
      final t = r.c.handedTxs.single;
      await pastEnd(r);
      expect(r.c.handedTxs, hasLength(1));
      expect(r.c.spendable, r.free);
      expect(r.c.spendable, lessThan(r.all));
      expect(qrHoldLine(r.c), allOf(contains('its terms have moved'), contains('does not hand it in again'), contains('may still land')));
      expect(qrUnfinishedLine(r.c), isNull);
      await r.lapse(t);
      expect(r.node.asked, hasLength(2), reason: 'control and never again');
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, r.all);
      expect(r.box!.files, isEmpty);
      expect(qrHoldLine(r.c), allOf(contains('a lock of'), contains('none can any more')));
    });

    test('rule 6: closed while a stake claim is proved: said, nothing goes by itself, and it can be asked for again', () async {
      final r = await locked(0xd4);
      bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
      for (var i = 0; i < testRegtest.reserve.periodBlocks && !due(); i++) {
        await r.blocks(1);
      }
      expect(due(), isTrue, reason: 'control: a period has ended');
      Future<String> claim() => outcome(r.c.reserve(mode: 'claim', lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove));
      final all = r.c.spendable!, asked = r.node.asked.length, proofs = r.proofs;
      r.gate = Completer<void>();
      final claiming = claim();
      await r.until(() => r.proofs == proofs + 1);
      final file = r.saves.last;
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await claiming;
      r.open(file);
      await r.round();
      await r.round(_tick);
      expect(r.node.asked, hasLength(asked));
      expect(r.proofs, proofs + 1);
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.spendable, all);
      expect(qrUnfinishedLine(r.c), allOf(contains('a stake claim of'), contains('not sent')));
      expect(due(), isTrue, reason: 'nothing of it is lost');
      expect(await claim(), 'done');
      expect(qrUnfinishedLine(r.c), isNull);
      await r.mine();
      expect(due(), isFalse);
    });
  });

  test('VS-R16-6: a withdrawal closed after no answer goes again with the same bytes, once', () async {
    final r = await locked(0xea);
    bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
    bool closed() => r.c.sync.ledger.locks.live.single.unlock > r.c.sync.ledger.locks.nextEpoch;
    Future<String> act(String mode) => outcome(r.c.reserve(mode: mode, lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove));
    for (var i = 0; i < 80 && (due() || closed()); i++) {
      if (due()) {
        expect(await act('claim'), 'done', reason: 'control');
        r.node.mine();
      }
      r.chain.empty(r.chain.height + 17);
      await r.round(const Duration(minutes: 25));
    }
    expect(due() || closed(), isFalse, reason: 'control: it can be withdrawn');
    final n = r.node.asked.length;
    r.node
      ..lose = {n}
      ..drops = {n};
    expect(await act('withdraw'), 'qr_wallet_timeout', reason: 'control');
    final bytes = r.node.askedBytes.last, proofs = r.proofs;
    r.again();
    await r.round();
    expect(r.node.asked, hasLength(n + 2));
    expect(r.node.askedBytes.last, bytes);
    expect(r.proofs, proofs);
    await r.mine();
    expect(r.c.sync.ledger.locks.live, isEmpty);
    expect(r.c.handedTxs, isEmpty);
  });

  group('the Privacy VPN\'s payment', () {
    Future<String> top(_Rig r) =>
        outcome(r.c.send(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: r.prove, beforeHandIn: (_) async {}));

    test('rule 4: when it is kept the billing hears just that, and waits for it', () async {
      final r = await rig(0xb0, coins);
      r.node.answer = _full;
      expect(await top(r), qrHandInKept);
      expect(r.c.handedTxs, hasLength(1));
    });

    test('rule 2: when the bytes cannot be written the billing hears that nothing left the wallet, and nothing is kept', () async {
      final r = await rig(0xb2, coins);
      final all = r.c.spendable!;
      r.box!.room = 0;
      expect(await top(r), 'qr_send_no_node');
      expect(r.c.spendable, all);
      expect(r.node.asked, isEmpty);
      await r.round(_tick);
      expect(r.node.asked, isEmpty);
    });

    test('rule 4: kept, closed, and refused for good later: for the billing it is not over while it may land, and is once it can not', () async {
      final r = await rig(0xd6, coins);
      r.node.answer = _full;
      expect(await top(r), qrHandInKept);
      final tx = qrHexOf(r.c.handedTxs.single.digest);
      expect(r.c.paymentOver(tx), isFalse, reason: 'it may still land');
      r.node.answer = const QrSubmitAnswer(false, 'levy_floor');
      r.again();
      await r.round();
      expect(r.node.asked, hasLength(2), reason: 'control');
      void open() {
        expect(r.c.handedTxs, hasLength(1));
        expect(r.c.paymentOver(tx) || r.c.didNotGo(tx), isFalse);
        expect(r.c.paymentOpen, isTrue);
        expect(qrHoldLine(r.c), allOf(contains('of 1 SHE'), contains('levy_floor')));
      }

      open();
      r.again();
      await r.round();
      open();
      // The node had it all the same, and it lands: the chain has the last word.
      r.chain.add(items: [r.node.asked.first]);
      await r.round(const Duration(seconds: 90));
      expect(testHeld(r.payee), testShe, reason: 'control');
      expect(r.c.paymentOver(tx), isFalse);
      expect(r.c.paymentOpen, isFalse);
    });

    test('rule 6: closed after the billing kept it and before its bytes were on disk: at the next open the billing can learn that it did not go', () async {
      final r = await rig(0xd8, coins);
      late String tx;
      late Map<String, Object?> file;
      await outcome(r.c.send(
          to: r.to,
          amount: testShe,
          fee: testLevy,
          book: testBook,
          prove: r.prove,
          beforeHandIn: (_) async {
            tx = qrHexOf(r.c.handedTxs.single.digest);
            file = r.saves.last;
            r.kill();
          }));
      expect(r.node.asked, isEmpty, reason: 'control');
      r.open(file);
      await r.round();
      expect(r.c.handedTxs, isEmpty);
      expect(r.c.paymentOver(tx), isTrue);
      expect(qrUnfinishedLine(r.c), contains('a payment of 1 SHE'));
      await r.c.dismissUnfinished();
      r.again();
      await r.round();
      expect(r.c.paymentOver(tx), isTrue);
    });
  });

  group('the Privacy VPN\'s payment, round 16', () {
    Future<String> top(_Rig r) =>
        outcome(r.c.send(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: r.prove, beforeHandIn: (_) async {}));

    for (final (i, how) in const ['no answer', 'mempool_full'].indexed) {
      test('WH-R16-1 / CA-R16-F2 / PA-R16-3 / VS-R16-4: a payment that lapsed after $how is known to be over after the user\'s next send too, and after another start', () async {
        final r = await rig(0xec + 2 * i, four, lose: i == 0 ? {0} : const {}, drops: {0});
        r.node.answer = _full;
        await top(r);
        final t = r.c.handedTxs.single, tx = qrHexOf(t.digest);
        await r.lapse(t);
        expect(r.c.didNotGo(tx), isTrue, reason: 'control');
        r.node.answer = const QrSubmitAnswer(true, null);
        expect(await r.pay('1'), 'done');
        await r.blocks(1);
        expect(r.c.didNotGo(tx), isFalse, reason: 'control: its record is gone');
        expect(r.c.paymentOver(tx), isTrue);
        await r.round();
        r.again();
        await r.round();
        expect(r.c.paymentOver(tx), isTrue);
      });
    }

    test('FUX-R16-7: a payment a node refused is not over while a block can take it, and is once none can', () async {
      final r = await rig(0xf0, coins);
      r.node.answer = _full;
      expect(await top(r), qrHandInKept);
      final t = r.c.handedTxs.single, tx = qrHexOf(t.digest);
      r.node.answer = const QrSubmitAnswer(false, 'levy_floor');
      await r.blocks(1);
      expect(r.node.asked, hasLength(2), reason: 'control');
      expect(r.c.paymentOver(tx), isFalse);
      expect(r.c.paymentOpen, isTrue);
      await r.lapse(t);
      expect(r.c.didNotGo(tx) || r.c.paymentOver(tx), isTrue);
      expect(r.c.paymentOpen, isFalse);
    });

    test('FUX-R16-5: closed while such a payment or a claim of mined credit is proved: it is not said that nothing goes by itself, nor to ask for it', () async {
      for (final (i, kind) in const ['payment', 'mined'].indexed) {
        final r = await rig(0xf2 + 2 * i, coins);
        if (kind == 'mined') await credited(r);
        final proofs = r.proofs;
        r.gate = Completer<void>();
        final doing = kind == 'mined' ? outcome(r.c.claim(fee: testLevy, book: testBook, prove: r.prove)) : top(r);
        await r.until(() => r.proofs == proofs + 1);
        final file = r.saves.last;
        r.kill();
        r.gate!.complete();
        r.gate = null;
        await doing;
        r.open(file);
        await r.round();
        expect(qrUnfinishedLine(r.c),
            allOf(contains(kind == 'mined' ? 'a claim of' : 'a payment of'), contains('not sent'), contains('by itself'), isNot(contains('nothing is sent by itself')), isNot(contains('Ask for it again'))),
            reason: kind);
      }
    });
  });

  group('round 17', () {
    const refused = QrSubmitAnswer(false, 'reserve_proof:refused');
    Future<Uint8List> fails(Map<String, Object?> inputs) async => throw QrError('qr_prover_failed');
    Future<String> failing(_Rig r, String choice) =>
        outcome(r.c.vote(lock: lockOf(r), choice: choice, fee: testLevy, book: testBook, prove: fails));
    Iterable<QrHandedTx> votes(_Rig r) => r.c.handedTxs.where((t) => t.kind == 'vote');

    // Up got no answer, a vote for down could not be proved, and up is pressed again: closed while that is
    // proved, on the last wallet file, with no round in between.
    Future<void> upAgain(_Rig r) async {
      await vote(r, 'up');
      expect(await failing(r, 'down'), 'qr_prover_failed', reason: 'control');
      expect(r.node.asked, hasLength(2), reason: 'control');
      final proofs = r.proofs;
      r.gate = Completer<void>();
      final voting = vote(r, 'up');
      await r.until(() => r.proofs == proofs + 1);
      final file = r.saves.last;
      r.kill();
      r.gate!.complete();
      r.gate = null;
      await voting;
      r.open(file);
    }

    test('CA-R17-1 / VS-R17-2 / WH-R17-5: the first choice pressed again after another one, closed while it is proved: it is the wish again, and goes at the next open', () async {
      final r = await locked(0x02, lose: {1}, drops: {1});
      await upAgain(r);
      final first = r.node.askedBytes.last;
      expect(qrHoldLine(r.c), isNot(contains('another choice')));
      await r.round();
      await r.round(_tick);
      expect(r.node.askedBytes, hasLength(3));
      expect(r.node.askedBytes.last, first);
      expect(qrUnfinishedLine(r.c), isNull);
      await r.mine();
      expect(r.c.sync.ledger.locks.live.single.cast.first, 1);
    });

    test('CA-R17-1 / VS-R17-1: with a lock of two votes the second vote of that press is not lost either', () async {
      final r = await locked(0x04, lose: {1}, drops: {1}, unit: 1);
      await upAgain(r);
      for (var i = 0; i < 120 && r.c.sync.ledger.locks.live.single.cast.any((x) => x != 1); i++) {
        await r.mine();
      }
      expect(r.c.sync.ledger.locks.live.single.cast, [1, 1]);
      expect(r.c.votesQueued, 0);
    });

    // A vote for up that no node was given, for none could be reached as it was handed in, and that waits for
    // the pace: a send went just before it, with no answer.
    Future<_Rig> neverGiven(int seed, {Set<int> lose = const {}}) async {
      final r = await locked(seed, lose: {1, ...lose}, drops: {1, ...lose});
      expect(await r.pay('1'), 'qr_wallet_timeout', reason: 'control');
      await r.round();
      final proofs = r.proofs;
      r.gate = Completer<void>();
      final voting = vote(r, 'up');
      await r.until(() => r.proofs == proofs + 1);
      final dial = r.dial;
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      r.gate = null;
      await voting;
      r.dial = dial;
      await r.c.resume();
      expect(r.node.asked, hasLength(2), reason: 'control: no node was given the vote');
      expect(votes(r), hasLength(1), reason: 'control: it is kept');
      return r;
    }

    void nothingHeld(_Rig r) {
      expect(votes(r), isEmpty);
      expect(r.c.spendable, r.free);
      expect(qrHoldLine(r.c) ?? '', isNot(contains('a vote')));
      expect(r.c.voteFaults, isNot(contains('qr_vote_unanswered')));
    }

    // The vote a node refused is held up to its own last block, not that of the one no node was given.
    void refusedHeld(_Rig r) {
      final t = votes(r).single;
      expect(r.c.lastBlockOf(t), r.c.sync.ledger.lastMinable(t.hold));
      expect(r.c.spendable, r.free);
      expect(qrHoldLine(r.c), allOf(contains('node refused a vote'), contains('may still land')));
      expect(r.c.voteFaults, isEmpty);
    }

    test('WH-R17-3: another choice pressed over a vote no node was given: that one ends, and its coin and its lock are free, also when the new one can not be proved', () async {
      final r = await neverGiven(0x06);
      final gone = qrHexOf(votes(r).single.digest), files = r.box!.files.keys.toSet();
      expect(files, contains(gone), reason: 'control');
      expect(await failing(r, 'down'), 'qr_prover_failed');
      nothingHeld(r);
      await r.round(_tick);
      await r.round();
      nothingHeld(r);
      // The bytes of the send stay, and those of the lock in its block: another branch may need them.
      expect(r.box!.files.keys.toSet(), files.difference({gone}));
      expect(r.c.locksFree, hasLength(1));
    });

    test('WH-R17-2 / FUX-R17-3: nor does it lengthen the hold of the one pressed over it, refused for good', () async {
      final r = await neverGiven(0x08, lose: {2});
      await vote(r, 'down');
      expect(r.node.asked, hasLength(3), reason: 'control');
      expect(votes(r), hasLength(1), reason: 'control');
      r.node.answerOf = (n) => n == 4 ? refused : null;
      await r.round(_tick);
      await r.round(_tick);
      expect(r.node.asked, hasLength(5), reason: 'control: the send again, then the vote');
      refusedHeld(r);
    });

    test('FUX-R17-3: nor when the same choice was made again and is refused for good', () async {
      final r = await neverGiven(0x0a, lose: {2});
      await vote(r, 'up');
      expect(r.node.asked, hasLength(3), reason: 'control');
      expect(votes(r).single.notes, hasLength(2), reason: 'control: made again');
      r.node.answerOf = (n) => n == 4 ? refused : null;
      await r.round(_tick);
      await r.round(_tick);
      expect(r.node.asked, hasLength(5), reason: 'control');
      refusedHeld(r);
    });

    // Fails when what stands again may be one no node was given ([_handInBefore]).
    test('AC10-1: a vote no node was given, pressed again; another choice pressed while that is proved, and then no node reached: neither stands', () async {
      final r = await neverGiven(0xf4);
      final proofs = r.proofs;
      r.gate = Completer<void>();
      final voting = vote(r, 'up');
      await r.until(() => r.proofs == proofs + 1);
      expect(await failing(r, 'down'), 'done', reason: 'control: kept for after');
      final dial = r.dial;
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      r.gate = null;
      await voting;
      r.dial = dial;
      await r.c.resume();
      expect(r.node.asked, hasLength(2), reason: 'control: neither was handed in');
      nothingHeld(r);
      expect(r.c.locksFree, hasLength(1));
    });

    // Of what is said once the hold is over: the choice pressed last is the one that counts.
    // The wallet is closed while the node has not answered `voting` yet, and opened again: a refusal it is given
    // then is no answer to a press.
    Future<void> closedWaiting(_Rig r, Future<Object?> Function() voting) async {
      final n = r.node.asked.length;
      r.node
        ..lose = {n}
        ..drops = {n};
      final going = voting();
      await r.until(() => r.node.asked.length == n + 1);
      // As it was saved for the hand-in, before what became of it was said.
      final file = r.saves.lastWhere((s) => !jsonEncode(s['handed']).contains('"told":1'));
      r.kill();
      await going;
      r.node.answer = const QrSubmitAnswer(false, 'replace_limit');
      r.open(file);
      await r.round();
    }

    // No block takes what is held: the lines said from the first block after its last one, away from the tip too.
    Future<List<String>> linesAfter(_Rig r, QrWalletSource Function(QrNodeAddress address) dial) async {
      final last = r.c.lastBlockOf(votes(r).single).block, epoch = r.c.sync.ledger.locks.voteEpoch, lines = <String>[];
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.chain
        ..add(items: [testStrangerItem(r.chain.height + 1)])
        ..empty(r.chain.height + 100);
      r.node.answer = _full;
      r.c.addListener(() {
        if (r.c.sync.ledger.height > last) lines.add(qrHoldLine(r.c) ?? '');
      });
      r.dial = dial;
      await r.round();
      expect(r.c.sync.ledger.height, greaterThan(last), reason: 'control');
      expect(r.c.sync.ledger.locks.voteEpoch, epoch, reason: 'control: the ballot is open');
      return [...lines, qrHoldLine(r.c) ?? ''];
    }

    test('AC11-1: the choice pressed last stays with an earlier hand-in that stands again: once no block can take that one, nothing says that a vote was not cast', () async {
      final r = await neverGiven(0x3a);
      // Closed as it was saved before what became of it was said, and opened again: the send goes first.
      final file = r.saves.lastWhere((s) => (s['handed']! as List).any((h) => (h as Map)['kind'] == 'vote' && h['told'] == null)), dial = r.dial;
      r.kill();
      r.open(file);
      await r.round(_tick);
      final n = r.node.asked.length;
      expect(votes(r), hasLength(1), reason: 'control');
      // Pressed again: a node is given this one, and refuses it.
      r.node.answer = const QrSubmitAnswer(false, 'replace_limit');
      await vote(r, 'up');
      expect(r.node.asked, hasLength(n + 1), reason: 'control');
      // Then the other choice, which reaches no node: the one the node was given stands again.
      final proofs = r.proofs;
      r.gate = Completer<void>();
      final voting = vote(r, 'down');
      await r.until(() => r.proofs == proofs + 1);
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      r.gate = null;
      await voting;
      expect(r.node.asked, hasLength(n + 1), reason: 'control: no node was given it');
      expect(r.c.votesQueued, 1, reason: 'control');
      expect(await linesAfter(r, dial), everyElement(isNot(contains('No block took a vote'))));
    });

    test('AC11-2: of a lock with two votes, the choice pressed last is on the chain under the other vote: nothing says that a vote was not cast', () async {
      final r = await locked(0x3c, unit: 1);
      await vote(r, 'up');
      r.node.mine();
      // The wallet hands in the other vote by itself.
      await closedWaiting(r, () async {
        for (var n = 0; n < 40 && r.node.asked.length < 3; n++) {
          await r.blocks(1);
        }
      });
      await closedWaiting(r, () => vote(r, 'down'));
      expect(await failing(r, 'up'), 'qr_prover_failed', reason: 'control');
      expect(await linesAfter(r, r.dial), everyElement(isNot(contains('No block took a vote'))));
      expect(r.c.sync.ledger.locks.live.single.cast.where((c) => c == 1), hasLength(1), reason: 'control');
      expect(r.c.voteFaults, ['qr_vote_dropped'], reason: 'the other vote was not cast');
      // Whom it pays is kept with a send, and with nothing else that spends a note.
      final spends = r.c.sync.ledger.landings.where((l) => l.spent.isNotEmpty && l.kind != qrKindSpend);
      expect(spends, isNotEmpty, reason: 'control');
      expect(spends.where((l) => l.pays != null), isEmpty);
    });

    // Fails when only the tag of the last hand-in is looked at for the choice pressed last.
    test('AC12-2: of a lock with two votes, one is in a block; the other is made anew with another choice, taken and then refused; the first choice is pressed and not proved: nothing says that a vote was not cast', () async {
      final r = await locked(0x44, unit: 1);
      expect(await vote(r, 'up'), 'done', reason: 'control');
      r.node.mine();
      // The wallet hands in the other vote by itself.
      for (var n = 0; n < 40 && r.node.asked.length < 3; n++) {
        await r.blocks(1);
      }
      expect(r.node.asked, hasLength(3), reason: 'control');
      Future<void> refused(int asked) async {
        r.node
          ..restart()
          ..answer = const QrSubmitAnswer(false, 'levy_floor');
        await r.blocks(qrAgainBlocks);
        expect(r.node.asked, hasLength(asked), reason: 'control: handed in again, and refused');
        r.node.answer = const QrSubmitAnswer(true, null);
      }

      await refused(4);
      expect(await vote(r, 'down'), 'done', reason: 'control');
      expect(r.node.asked, hasLength(5), reason: 'control');
      await refused(6);
      expect(await failing(r, 'up'), 'qr_prover_failed', reason: 'control');
      expect(votes(r), hasLength(1), reason: 'control: what a node was given is held');
      expect(await linesAfter(r, r.dial), everyElement(isNot(contains('No block took a vote'))));
      expect(r.c.votesQueued, 0, reason: 'control');
      expect(r.c.sync.ledger.locks.live.single.cast.where((c) => c == 1), hasLength(1), reason: 'control');
    });

    // Of a hand-in that stands again no line says that it was not cast.
    test('AC12-1: a vote that was taken and then refused, pressed again; another choice pressed while that is proved, and no node reached: nothing says that the first was not cast', () async {
      final r = await locked(0x46), dial = r.dial;
      expect(await vote(r, 'up'), 'done', reason: 'control');
      r.node
        ..restart()
        ..answer = const QrSubmitAnswer(false, 'levy_floor');
      await r.blocks(qrAgainBlocks);
      expect(r.node.asked, hasLength(3), reason: 'control: handed in again, and refused');
      final proofs = r.proofs;
      r.gate = Completer<void>();
      final again = vote(r, 'up');
      await r.until(() => r.proofs == proofs + 1);
      final other = vote(r, 'down');
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      r.gate = null;
      await again;
      await other;
      expect(r.node.asked, hasLength(3), reason: 'control: no node was given that one');
      expect(await linesAfter(r, dial), everyElement(isNot(contains('No block took a vote'))));
    });

    // The wallet file has the hand-in, and not what was said of it: the line goes by the hand-in.
    test('closed while the node had not answered a vote, and opened again: once it can land no more it is made anew, or, when a press since could not be proved, said not to be cast', () async {
      for (final failed in [false, true]) {
        final r = await locked(failed ? 0x3e : 0x40);
        await closedWaiting(r, () => vote(r, 'up'));
        if (failed) {
          expect(await failing(r, 'down'), 'qr_prover_failed', reason: 'control');
          expect(r.c.voteFaults, ['qr_vote_dropped']);
        }
        expect(await linesAfter(r, r.dial), everyElement(isNot(contains('No block took a vote'))));
        // Not cast: to be asked for again, unless the wallet still looks after it and makes it anew.
        expect((r.c.votesQueued, r.c.voteFaults.join()), failed ? (0, 'qr_vote_dropped') : (1, ''));
        if (failed) {
          // Pressed again, and taken: opened again, nothing is said of the one before.
          r.node.answer = const QrSubmitAnswer(true, null);
          await vote(r, 'up');
          expect(r.c.voteFaults, isEmpty);
          final file = r.saves.last;
          r
            ..kill()
            ..open(file);
          await r.round();
          expect(r.c.voteFaults, isEmpty);
        }
        r.kill();
      }
    });

    test('closed while the node had not answered a vote, with another choice pressed meanwhile, and opened again: of the first it is not said that it was not cast', () async {
      final r = await locked(0x42), n = r.node.asked.length, proofs = r.proofs;
      r.node
        ..lose = {n}
        ..drops = {n};
      r.gate = Completer<void>();
      final going = vote(r, 'up');
      await r.until(() => r.proofs == proofs + 1);
      final other = vote(r, 'down');
      r.gate!.complete();
      r.gate = null;
      await r.until(() => r.node.asked.length == n + 1);
      Map<Object?, Object?>? saved(Map<String, Object?> s) => (s['handed']! as List).cast<Map>().where((h) => h['kind'] == 'vote' && h['making'] != 1).firstOrNull;
      final file = r.saves.lastWhere((s) => saved(s) != null && saved(s)!['told'] == null);
      expect(saved(file)!['wish'], 'down', reason: 'control');
      r.kill();
      await going;
      await other;
      r.node.answer = const QrSubmitAnswer(false, 'replace_limit');
      r.open(file);
      await r.round();
      await linesAfter(r, r.dial);
      expect(r.c.voteFaults, isEmpty);
    });

    // Fails when a hand-in kept beside another does not keep that it was refused.
    test('VS-U9-2: a vote refused beside one no node was given, which then ends: it is still said that a node refused it', () async {
      final r = await neverGiven(0xa8);
      r.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'replace_limit') : null;
      await vote(r, 'up');
      expect(r.node.asked, hasLength(3), reason: 'control');
      await failing(r, 'down');
      void stands() {
        expect(qrHoldLine(r.c), allOf(contains('node refused a vote (replace_limit)'), contains('may still land'), isNot(contains('did not answer for a vote'))));
        expect(votes(r), hasLength(1));
        expect(r.c.spendable, r.free);
        // AC12-1: the hand-in that stands again has the choice pressed since. Fails when that is not carried over.
        final file = r.saves.last['handed'] as List;
        expect(file.whereType<Map<Object?, Object?>>().where((h) => h['kind'] == 'vote').map((h) => (h['act'], h['wish'])), [('up:0', 'down')], reason: 'the choice pressed since');
        // The other choice, which could not be proved.
        expect(r.c.voteFaults, ['qr_vote_dropped']);
      }

      stands();
      r.again();
      await r.round();
      stands();
      // It lands: that the choice pressed last was not cast is said still, once.
      r.chain.add(items: [r.node.asked[2]]);
      await r.round(const Duration(seconds: 90));
      expect(r.c.sync.ledger.locks.live.single.cast.first, 1, reason: 'control');
      expect(votes(r), isEmpty);
      expect(qrHoldLine(r.c) ?? '', isNot(contains('a vote')));
      expect(r.c.voteFaults, ['qr_vote_dropped']);
    });

    // Fails when a stake claim made again and refused is said as not sent, or lets go of its lock.
    test('CA-R17-2: a stake claim made again and refused for good: both are held, and nothing says it was not sent', () async {
      final r = await locked(0x0c);
      bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
      for (var i = 0; i < 80 && !due(); i++) {
        r.chain.empty(r.chain.height + 17);
        await r.round(const Duration(minutes: 25));
      }
      expect(due(), isTrue, reason: 'control');
      Future<String> claim() => outcome(r.c.reserve(mode: 'claim', lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove));
      final n = r.node.asked.length;
      r.node
        ..lose = {n, n + 1}
        ..drops = {n + 1}
        ..answerOf = (i) => i == n + 2 ? refused : null;
      expect(await claim(), 'qr_wallet_timeout', reason: 'control');
      final first = qrHexOf(r.c.handedTxs.single.digest);
      expect(await claim(), 'qr_wallet_timeout', reason: 'control');
      final second = qrHexOf(r.c.handedTxs.single.digest);
      expect(second, isNot(first), reason: 'control');
      await r.round(_tick);
      expect(r.node.asked, hasLength(n + 3), reason: 'control');
      expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), [second]);
      expect(qrUnfinishedLine(r.c), isNull);
      await r.mine();
      expect(r.c.handedTxs, isEmpty, reason: 'it lands');
      expect(due(), isFalse);
      expect(qrUnfinishedLine(r.c), isNull);
    });

    // Fails when a refusal takes a vote off the queue.
    test('CA-R17-2 / VS-R17-4: a vote made again and refused for good with a lock of two votes: the other vote still follows, after another start too', () async {
      final r = await locked(0x0e, lose: {1, 2}, drops: {2}, unit: 1);
      await vote(r, 'hold');
      await vote(r, 'hold');
      r.node.answerOf = (n) => n == 3 ? refused : null;
      await r.round(_tick);
      expect(r.node.asked, hasLength(4), reason: 'control');
      expect(r.c.votesQueued, greaterThan(0));
      expect(r.c.voteFaults, isNot(contains('qr_vote_dropped')));
      await r.round();
      r.again();
      await r.round();
      expect(r.c.votesQueued, greaterThan(0));
      for (var i = 0; i < 60 && r.c.sync.ledger.locks.live.single.cast.any((x) => x != 2); i++) {
        await r.mine();
      }
      expect(r.c.sync.ledger.locks.live.single.cast, [2, 2]);
      expect(r.c.votesQueued, 0);
      expect(r.c.voteFaults, isEmpty);
    });

    Future<String> top(_Rig r) =>
        outcome(r.c.send(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: r.prove, beforeHandIn: (_) async {}));

    // Fails when paymentOver does not look at what is held.
    test('WH-R17-4: a payment known to be over that a change of branch holds again is not over', () async {
      final r = await rig(0x10, [_she('4'), ...four], lose: {0}, drops: {0});
      await top(r);
      final tx = qrHexOf(r.c.handedTxs.single.digest), file = r.saves.last, bytes = r.box!;
      final from = r.chain.height;
      final List<QrLedgerSnapshot> marks = [for (final l in r.chain.ledgers) l.snapshot(light: true)];
      r.kill();
      // Another device with the same seed spends the same coin.
      r.box = MemoryOutbox();
      r.open();
      await r.round();
      expect(await top(r), 'done', reason: 'control');
      r.node.mine();
      r.kill();
      r.box = bytes;
      r.open(file);
      await r.round();
      expect(r.c.didNotGo(tx), isTrue, reason: 'control: its coin is spent');
      expect(await r.pay('1'), 'done', reason: 'control: what became of it is read');
      expect(r.c.paymentOver(tx), isTrue, reason: 'control');
      r.node.restart();
      for (final (i, l) in r.chain.ledgers.indexed) {
        l.restore(marks[i]);
      }
      r.chain.blocks.removeRange(from, r.chain.blocks.length);
      r.chain.empty(from + 2);
      await r.round(const Duration(seconds: 90));
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), contains(tx));
      expect(r.c.paymentOver(tx), isFalse);
    });

    test('WH-R17-1 / PA-R17-1: a payment closed before its hand-in goes at the next open only when what it was made for still stands, and waits while that is not known', () async {
      for (final (i, still) in const [true, false].indexed) {
        final r = await rig(0x12 + 2 * i, coins);
        final all = r.c.spendable!;
        r.saved = (s) {
          if (s['handed'] != null) r.kill();
        };
        await top(r);
        expect(r.node.asked, isEmpty, reason: 'control: closed before the hand-in');
        expect(r.box!.files, hasLength(1), reason: 'control');
        bool? stands;
        r.payable = (_) => stands;
        r.open(r.saves.last);
        final tx = qrHexOf(r.c.handedTxs.single.digest);
        await r.round();
        expect(r.node.asked, isEmpty, reason: 'not known yet');
        expect(r.c.spendable, lessThan(all));
        stands = still;
        await r.round(_tick);
        expect(r.node.asked, hasLength(still ? 1 : 0));
        expect(r.c.spendable, still ? r.free : all);
        expect(r.c.handedTxs, hasLength(still ? 1 : 0));
        expect(r.box!.files, hasLength(still ? 1 : 0));
        expect(r.c.paymentOver(tx), !still);
        expect(qrUnfinishedLine(r.c), isNull);
        await r.round();
        r.payable = (_) => true;
        r.again();
        await r.round();
        expect(r.node.asked, hasLength(still ? 1 : 0), reason: 'nothing of it is left');
      }
    });

    test('WH-R17-1: rule 4 stands for a payment a node was given, or may have been: it goes again whatever was asked since', () async {
      for (final (i, how) in const ['mempool_full', 'closed at its hand-in'].indexed) {
        final r = await rig(0x16 + 2 * i, coins);
        r.payable = (_) => false;
        r.kill();
        r.open();
        await r.round();
        if (i == 0) {
          r.node.answer = _full;
        } else {
          r.node.reached = (_) => r.kill();
        }
        await top(r);
        expect(r.node.asked, hasLength(1), reason: 'control: $how');
        r.node
          ..answer = const QrSubmitAnswer(true, null)
          ..reached = null
          ..restart();
        if (i == 0) await r.round();
        r.again();
        await r.round();
        expect(r.node.askedBytes, hasLength(2), reason: how);
        expect(r.node.askedBytes.toSet(), hasLength(1), reason: how);
      }
    });

    test('WH-R17-1: when the wallet file can not say that a node may have the payment, it is not handed in, and nothing is held for it', () async {
      final r = await rig(0x1a, coins);
      final all = r.c.spendable!;
      r.saved = (s) {
        if (s['handed'] != null) r.saveFails = true;
      };
      expect(await top(r), 'qr_send_no_node');
      r
        ..saved = null
        ..saveFails = false;
      expect(r.node.asked, isEmpty);
      expect(r.c.spendable, all);
      expect(r.box!.files, isEmpty);
      await r.round(_tick);
      expect(r.node.asked, isEmpty);
    });

    test('FUX-R17-4: the node\'s reason is given of the part it refused alone; once no block can take them, that is said of both', () async {
      final r = await rig(0x1c, List.filled(6, two));
      expect(r.c.payTxs(_she('11'), testLevy), 3, reason: 'control');
      r.node
        ..lose = {2, for (var i = 4; i < 400; i++) i}
        ..drops = {2, for (var i = 4; i < 400; i++) i}
        ..answerOf = (n) => switch (n) { 1 => _full, 3 => const QrSubmitAnswer(false, 'levy_floor'), _ => null };
      expect(await r.pay('11'), qrHandInKept, reason: 'control');
      final parts = r.c.handedTxs;
      expect(parts, hasLength(3), reason: 'control');
      await r.round(_tick);
      expect(r.node.asked, hasLength(3), reason: 'control: the third part, with no answer');
      await r.blocks(1);
      expect(r.node.asked, hasLength(4), reason: 'control: the second one, refused');
      expect(r.c.handedTxs.map((t) => t.digest), [for (final t in parts) t.digest], reason: 'control');
      expect(qrHoldLine(r.c), contains('node refused a part, ${sheText(parts[1].amount)} SHE, of your send of 11 SHE (levy_floor)'));
      expect('levy_floor'.allMatches(qrHoldLine(r.c)!), hasLength(1));
      await r.mine();
      await r.lapse(parts[2]);
      await r.lapse(parts[1]);
      expect(
          qrHoldLine(r.c),
          allOf(contains(sheText(parts[1].amount)), contains(sheText(parts[2].amount)), contains('none can any more'), contains('not sent'), isNot(contains('levy_floor'))));
    });

    // The next hand-in the wallet makes by itself, proved behind the gate. The answer: the round that waits for it.
    Future<({Future<void> over})> provesNext(_Rig r) async {
      final proofs = r.proofs;
      r.gate = Completer<void>();
      var casting = Future<void>.value();
      for (var i = 0; i < 40 && r.proofs == proofs; i++) {
        r.chain.empty(r.chain.height + 1);
        var over = false;
        casting = r.round(const Duration(seconds: 90)).whenComplete(() => over = true);
        await r.until(() => over || r.proofs > proofs);
      }
      expect(r.proofs, proofs + 1, reason: 'control: it is being proved');
      return (over: casting);
    }

    // What is behind the gate finds no node when it is proved, and waits for the pace: a send with no answer
    // went just before it. `making` ends with it.
    Future<void> noNode(_Rig r, Future<void> making) async {
      final n = r.node.asked.length;
      r.node
        ..lose = {n}
        ..drops = {n};
      expect(await outcome(r.c.pay(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: (_) async => Uint8List(3))), 'qr_wallet_timeout',
          reason: 'control');
      final dial = r.dial;
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      r.gate = null;
      await making;
      r.dial = dial;
      await r.c.resume();
      expect(r.node.asked, hasLength(n + 1), reason: 'control: no node was given it');
    }

    // Fails when _keep does not end a vote that no node was given and that another choice was pressed over.
    test('WH-R18-3 / CA-R18-2: another choice pressed while a vote is proved, which then finds no node: that vote ends there, whatever becomes of the new one', () async {
      final r = await locked(0x2a, unit: 1);
      final casting = await provesSecond(r);
      final up = qrHexOf(votes(r).single.digest);
      expect(await failing(r, 'down'), 'done', reason: 'control: it waits for the one being proved');
      await noNode(r, casting.over);
      nothingHeld(r);
      await r.round(_tick);
      await r.round();
      nothingHeld(r);
      expect(r.box!.written.map((f) => f.id), contains(up), reason: 'control: it was proved, and its bytes written');
      expect(r.box!.files.keys, isNot(contains(up)));
      expect(r.c.locksFree, hasLength(1));
    });

    // Fails when _endUngiven leaves out the hand-in under one being proved, or keeps its lost-vote record.
    test('WH-R18-4 / CA-R18-5 / VS-R18-2: nor does one stand again that lies under the same vote being proved, when another choice is pressed and that proof fails', () async {
      final r = await neverGiven(0x2c);
      final first = qrHexOf(votes(r).single.digest);
      final proving = Completer<void>(), gate = Completer<void>();
      final again = outcome(r.c.vote(
          lock: lockOf(r),
          choice: 'up',
          fee: testLevy,
          book: testBook,
          prove: (_) async {
            proving.complete();
            await gate.future;
            throw QrError('qr_prover_failed');
          }));
      await proving.future;
      expect(await failing(r, 'down'), 'done', reason: 'control: it waits');
      gate.complete();
      expect(await again, 'qr_prover_failed', reason: 'control');
      nothingHeld(r);
      expect(r.c.locksFree, hasLength(1));
      await r.round(_tick);
      nothingHeld(r);
      expect(r.box!.files.keys, isNot(contains(first)));
    });

    // Fails when _drop does not take back what no node saw (_unshow).
    test('VS-R18-1: a vote no node was given leaves no mark beside its lock: the other vote owed goes alone, and is not given up as too late', () async {
      final r = await locked(0x2e, unit: 1);
      expect(await vote(r, 'up'), 'done', reason: 'control');
      await r.mine();
      expect(r.c.sync.ledger.locks.live.single.cast.where((x) => x == 1), hasLength(1), reason: 'control');
      await vote(r, 'down');
      expect(votes(r), isEmpty, reason: 'control: the new leaf waits for its anchor');
      final casting = await provesNext(r);
      await noNode(r, casting.over);
      expect(votes(r), hasLength(1), reason: 'control: it is kept');
      expect(await failing(r, 'hold'), 'qr_prover_failed', reason: 'control');
      nothingHeld(r);
      final locks = r.c.sync.ledger.locks;
      expect(r.c.votesAsked(locks.live.single, 'up'), 1);
      // Near the end of the ballot one vote can still be cast, two can not.
      final end = locks.lastVoteBlock(locks.voteEpoch!)!;
      var height = r.chain.height;
      while (qrVoteCanFollow(height, end)) {
        height += 1;
      }
      r.chain.empty(height);
      await r.round(const Duration(hours: 12));
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(r.c.sync.ledger.locks.live.single.cast.where((x) => x == 1), hasLength(1), reason: 'control: the same ballot');
      final asked = r.node.asked.length;
      await vote(r, 'up');
      expect(r.c.voteFaults, isNot(contains('qr_vote_too_late')));
      expect(r.node.asked.length, greaterThan(asked));
    });

    // Fails when _unshow takes back the mark of a vote that is still to be handed in.
    test('VS-R19-1: the mark of a vote that waits for its first hand-in stays when something else is dropped', () async {
      final r = await locked(0x3e, unit: 1);
      expect(await vote(r, 'up'), 'done', reason: 'control');
      await r.mine();
      await vote(r, 'down');
      final casting = await provesNext(r);
      await noNode(r, casting.over);
      expect(votes(r), hasLength(1), reason: 'control: it is kept');
      expect(await outcome(r.c.pay(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: fails)), 'qr_prover_failed', reason: 'control');
      expect(votes(r), hasLength(1), reason: 'control');
      // The node sees the vote, and refuses it.
      r.node.answerOf = (_) => refused;
      for (var i = 0; i < 4 && !(qrHoldLine(r.c) ?? '').contains('node refused a vote'); i++) {
        await r.round(_tick);
      }
      expect(qrHoldLine(r.c), contains('node refused a vote'), reason: 'control');
      expect(r.c.votesAsked(r.c.sync.ledger.locks.live.single, 'up'), 2, reason: 'the tag that node saw goes first beside that leaf');
    });

    // Fails when _endUngiven deletes the bytes before the wallet file has let the vote go.
    test('WH-R19-2: closed as the bytes of an ended vote are deleted: the wallet file names it no more, and the next open holds nothing', () async {
      final r = await neverGiven(0x40);
      final gone = qrHexOf(votes(r).single.digest);
      var closed = false;
      r.box!.onDelete = (id) {
        if (id != gone || closed) return;
        closed = true;
        r.kill();
      };
      await failing(r, 'down');
      await r.until(() => closed);
      r.box!.onDelete = null;
      r.open(r.saves.last);
      await r.round();
      expect(votes(r), isEmpty);
      expect(r.c.spendable, r.free);
      expect(r.c.locksFree, hasLength(1));
    });

    // Fails when the wallet file does not keep `ungiven` of an earlier hand-in.
    test('WH-R18-5: that no node was given the first vote is known after another start: it does not lengthen the hold of the second, refused', () async {
      final r = await neverGiven(0x30, lose: {2});
      await vote(r, 'up');
      expect(r.node.asked, hasLength(3), reason: 'control');
      r.node.answerOf = (n) => n == 4 ? refused : null;
      await r.c.resume();
      expect(r.node.asked, hasLength(3), reason: 'control: the pace');
      r.again();
      await r.round();
      await r.round(_tick);
      await r.round(_tick);
      expect(r.node.asked, hasLength(5), reason: 'control');
      refusedHeld(r);
    });

    bool saidGiven(Map<String, Object?> state) =>
        (state['handed'] as List? ?? const []).any((h) => h is Map && h['payment'] == 1 && h['bytes'] != null && h['ungiven'] != 1);

    // Fails when _sendAgain does not ask before the wallet file says that a node may have it.
    test('WH-R18-2: a payment withdrawn just before it is handed in at the next open: the wallet file never says that a node may have it', () async {
      final r = await rig(0x32, coins);
      final box = _ReadBox();
      r.kill();
      r.box = box;
      r.open();
      await r.round();
      final all = r.c.spendable!;
      r.saved = (s) {
        if (s['handed'] != null) r.kill();
      };
      await top(r);
      expect(r.node.asked, isEmpty, reason: 'control');
      var stands = true;
      r.payable = (_) => stands;
      box.onRead = () => stands = false;
      final from = r.saves.length;
      r.open(r.saves.last);
      await r.round();
      expect(stands, isFalse, reason: 'control: it was about to go');
      expect(r.saves.skip(from).any(saidGiven), isFalse);
      await r.round(_tick);
      expect(r.node.asked, isEmpty);
      expect(r.c.spendable, all);
      expect(box.files, isEmpty);
    });

    // Fails when _handInTo does not tell the wallet file first, on the link followed (one node) or on that of
    // the node it was made for (two).
    test('CA-R18-4 / WH-R18-6: a kept payment closed at its first hand-in at the next open: a node may have it, so it goes again whatever is asked, to that node', () async {
      const one = QrNodeAddress('one', 1, ownMachine: true), other = QrNodeAddress('other', 2, ownMachine: true);
      for (final (i, two) in const [false, true].indexed) {
        final r = _Rig(0x34 + 2 * i, coins);
        final second = _Node(r.chain);
        r
          ..addresses = const [one]
          ..dial = (a) => a == other ? second : r.node;
        r.open();
        await r.round();
        r.saved = (s) {
          if (s['handed'] != null) r.kill();
        };
        await top(r);
        expect(r.node.asked, isEmpty, reason: 'control: closed before the hand-in');
        r.payable = (_) => true;
        if (two) r.addresses = const [other, one];
        r.node.reached = (_) => r.kill();
        r.open(r.saves.last);
        final tx = qrHexOf(r.c.handedTxs.single.digest);
        await r.round();
        expect(r.node.asked, hasLength(1), reason: 'control: closed as the node has it');
        r.node
          ..reached = null
          ..restart();
        r.payable = (_) => false;
        r.again();
        await r.round();
        if (two) expect(r.c.node, other, reason: 'control');
        expect(r.node.askedBytes, hasLength(2));
        expect(r.node.askedBytes.toSet(), hasLength(1));
        expect(second.asked, isEmpty);
        expect(r.c.paymentOver(tx), isFalse);
        expect(r.c.spendable, r.free);
      }
    });

    // What a line says was not sent, and what the parts it lists come to.
    ({BigInt total, BigInt listed}) notSent(String line) {
      final m = RegExp(r'([0-9.]+) SHE was not sent(?:: (.*))?').firstMatch(line)!;
      final total = _she(m[1]!), list = m[2];
      return (
        total: total,
        listed: list == null ? total : RegExp(r'([0-9.]+) SHE \(').allMatches(list).fold(BigInt.zero, (s, p) => s + _she(p[1]!)),
      );
    }

    // The same after another start.
    Future<void> stays(_Rig r, String line) async {
      expect(qrHoldLine(r.c), line);
      await r.round();
      r.again();
      await r.round();
      expect(qrHoldLine(r.c), line);
    }

    const floor = QrSubmitAnswer(false, 'levy_floor'), proof = QrSubmitAnswer(false, 'spend_proof:refused');

    test('S1: a part refused at the form, one refused later and two never handed in: each is said as what it is, and together they are the whole', () async {
      for (final (i, went) in const [1, 2].indexed) {
        final r = await rig(0x3c + 2 * i, List.filled(8, two));
        expect(r.c.payTxs(_she('15'), testLevy), 4, reason: 'control');
        r.node.answerOf = (n) => n == went ? floor : (n == went + 1 ? proof : null);
        final parts = <QrHandedTx>[];
        r.node.reached = (n) {
          if (n == 0) parts.addAll(r.c.handedTxs);
        };
        expect(await r.pay('15'), startsWith('qr_pay_partial:'), reason: 'control');
        r.node.reached = null;
        expect(parts, hasLength(4), reason: 'control');
        r.node.restart();
        await r.blocks(qrAgainBlocks);
        expect(r.node.asked, hasLength(went + 2), reason: 'control: the first part refused');
        final never = parts.skip(went + 1).fold(BigInt.zero, (s, t) => s + t.amount), line = qrHoldLine(r.c)!;
        expect(notSent(line), (total: never, listed: never));
        for (final (part, why) in [(parts[0], 'spend_proof:refused'), (parts[went], 'levy_floor')]) {
          expect(line, contains('a node refused ${sheText(part.amount)} SHE ($why), which may still land until block ${r.c.lastBlockOf(part).block}'));
        }
        await stays(r, line);
        expect(r.c.unfinished, isEmpty);
        // None can land any more.
        for (final t in r.c.handedTxs) {
          await r.lapse(t);
        }
        expect(r.c.handedTxs, isEmpty);
        expect(r.c.spendable, r.all);
        expect(qrHoldLine(r.c), contains('none can any more'));
      }
    });
  });

  // What has left the wallet stays held until the chain settles it: a block shows it, or shows what spent its
  // coins, or no block can take it any more.
  group('never paid twice', () {
    const malformed = QrSubmitAnswer(false, 'malformed'), floor = QrSubmitAnswer(false, 'levy_floor');

    // A coin of `amount` comes in, and an anchor holds it.
    Future<void> comesIn(_Rig r, BigInt amount) async {
      final file = testShares(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed), 1, 0x67), maker = r.chain.maker..importMinedShares(file.text);
      final all = r.all;
      r.chain.add(credits: [
        {'amount': amount + testLevy, 'commitment': file.cms.single},
      ]);
      r.chain.add(items: [
        qrBuildClaim(ledger: maker, fee: testLevy, book: testBook, positions: [maker.claimableShares.last.position]).wireItem(Uint8List(0)),
      ]);
      await r.blocks(16);
      expect(r.all, all + amount, reason: 'control');
    }

    // `t` may still land: its coins are out of Spendable, and nothing says that it was not sent.
    void held(_Rig r, QrHandedTx t, String reason) {
      expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), contains(qrHexOf(t.digest)));
      expect(r.c.spendable, r.free);
      expect(r.c.unfinished, isEmpty);
      expect(r.c.lapsedTxs, isEmpty);
      expect('${qrHoldLine(r.c)} ${qrClaimingLine(r.c)}',
          allOf(contains('refused'), contains(reason), contains('may still land until block ${r.c.lastBlockOf(t).block}'), isNot(contains('was not')), isNot(contains('free again'))));
    }

    int landings(_Rig r, QrHandedTx t) =>
        r.c.sync.ledger.landings.where((l) => l.digest != null && qrHexOf(l.digest!) == qrHexOf(t.digest)).length;

    for (final (i, first) in const ['no answer', 'mempool_full'].indexed) {
      test('R1 / R5: a send of 4 SHE a node has ($first at its first hand-in), refused when it is handed in again: held, also after another start, until a block has it', () async {
        final r = await rig(0x50 + 2 * i, [_she('5'), _she('3')], lose: i == 0 ? {0} : const {});
        r.node.answer = _full;
        await r.pay('4');
        final t = r.c.handedTxs.single;
        // It is on its way to a block.
        if (i == 1) r.node.handed.add(r.node.asked.first);
        await comesIn(r, _she('4.5'));
        r.node.answer = malformed;
        final asked = r.node.asked.length;
        await r.blocks(1);
        expect(r.node.asked, hasLength(asked + 1), reason: 'control: handed in again');
        void stands() {
          held(r, t, 'malformed');
          expect(r.free, _she('7.5'));
          expect(qrHoldLine(r.c), contains('do not ask for it again'));
          expect(r.box!.files, contains(qrHexOf(t.digest)));
        }

        stands();
        await r.round(_tick);
        await r.blocks(8);
        expect(r.node.asked, hasLength(asked + 1), reason: 'a node that refused it is not asked again');
        stands();
        final before = qrHoldLine(r.c);
        r.again();
        await r.round();
        stands();
        expect(qrHoldLine(r.c), before);
        await r.mine();
        expect(testHeld(r.payee), _she('4'), reason: 'paid once');
        expect(landings(r, t), 1);
        expect(r.c.handedTxs, isEmpty);
        expect(qrHoldLine(r.c), isNull);
        expect(r.c.unfinished, isEmpty);
        expect(r.all, _she('8.5') - testLevy);
      });
    }

    for (final (i, lands) in const [false, true].indexed) {
      test('R2: refused for good at its first hand-in, once its bytes went out: held until ${lands ? 'a block has it' : 'no block can take it, then free and said not to be sent'}', () async {
        final r = await rig(0x54 + 2 * i, coins);
        final all = r.c.spendable!;
        r.node.answer = floor;
        expect(await r.pay('1'), isNot(startsWith('qr_send_refused')));
        final t = r.c.handedTxs.single;
        held(r, t, 'levy_floor');
        expect(r.c.spendable, lessThan(all));
        await r.blocks(3);
        r.again();
        await r.round();
        held(r, t, 'levy_floor');
        expect(r.node.asked, hasLength(1));
        if (lands) {
          r.chain.add(items: [r.node.asked.single]);
          await r.round(const Duration(seconds: 90));
          expect(testHeld(r.payee), testShe);
          expect(landings(r, t), 1);
          expect(qrHoldLine(r.c), isNull);
        } else {
          await r.lapse(t);
          expect(r.c.spendable, all);
          expect(r.box!.files, isEmpty);
          expect(qrHoldLine(r.c), allOf(contains('No block took a send of 1 SHE'), contains('not sent')));
        }
        expect(r.c.handedTxs, isEmpty);
        expect(r.c.unfinished, isEmpty);
      });
    }

    // The wallet when a `kind` can be asked for.
    Future<_Rig> readyFor(String kind, int seed) async {
      final r = switch (kind) {
        'vote' || 'claim' || 'withdraw' => await locked(seed),
        'merge' => await rig(seed, List.filled(9, testShe)),
        _ => await rig(seed, coins),
      };
      if (kind == 'mined') await credited(r);
      bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
      if (kind == 'claim' || kind == 'withdraw') {
        bool ready() => kind == 'claim' ? due() : !due() && r.c.sync.ledger.locks.live.single.unlock <= r.c.sync.ledger.locks.nextEpoch;
        for (var n = 0; n < 80 && !ready(); n++) {
          if (due()) {
            expect(await outcome(r.c.reserve(mode: 'claim', lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove)), 'done', reason: 'control');
            r.node.mine();
          }
          r.chain.empty(r.chain.height + 17);
          await r.round(const Duration(minutes: 25));
        }
        expect(ready(), isTrue, reason: 'control');
        // What the wallet merged by itself meanwhile lands first, and an anchor holds every coin.
        for (var n = 0; n < 20 && (r.c.handedTxs.isNotEmpty || r.c.spendable != r.all); n++) {
          r.node.mine();
          r.chain.empty(r.chain.height + 17);
          await r.round(const Duration(minutes: 25));
        }
        expect(r.c.handedTxs, isEmpty, reason: 'control');
        expect(r.c.spendable, r.all, reason: 'control');
        expect(ready(), isTrue, reason: 'control');
      }
      return r;
    }

    // Asks for it, the way a user or the wallet makes it.
    Future<String> ask(_Rig r, String kind) async {
      final asked = r.node.asked.length;
      return await switch (kind) {
        'lock' => outcome(r.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: r.prove)),
        'vote' => vote(r, 'up'),
        'mined' => outcome(r.c.claim(fee: testLevy, book: testBook, prove: r.prove)),
        // The wallet merges by itself once it was quiet.
        'merge' => () async {
            for (var n = 0; n < 200 && r.node.asked.length == asked; n++) {
              await r.round(_tick);
            }
            return 'done';
          }(),
        _ => outcome(r.c.reserve(mode: kind, lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove)),
      };
    }

    // Fails when a line of a hand-in does not go by where the record stands: at the tip and away from it, before
    // the wallet was closed and after it is opened again.
    const answers = <String, QrSubmitAnswer?>{
      'taken': QrSubmitAnswer(true, null),
      'not answered': null,
      'not taken yet': _full,
      'said to be spent already': QrSubmitAnswer(false, 'double_spend'),
      'refused': floor,
    };
    for (final (i, kind) in const ['send', 'split', 'lock', 'vote', 'mined', 'claim', 'withdraw', 'merge'].indexed) {
      for (final (j, MapEntry(key: how, value: said)) in answers.entries.indexed) {
        for (final lands in const [true, false]) {
          test('every line of a $kind, $how, goes once ${lands ? 'a block has it' : 'no block can take it'}', () async {
            final seed = 0x10 + 5 * i + j;
            final r = switch (kind) { 'send' => await rig(seed, coins), 'split' => await rig(seed, four), _ => await readyFor(kind, seed) };
            final asked = r.node.asked.length, last = asked + (kind == 'split' ? 1 : 0);
            if (said == null) {
              r.node
                ..lose = {last}
                ..drops = {last};
            } else {
              r.node.answerOf = (n) => n >= last ? said : null;
            }
            await switch (kind) { 'send' => r.pay('1'), 'split' => r.pay('4'), _ => ask(r, kind) };
            expect(r.node.asked, hasLength(last + 1), reason: 'control');
            final t = r.c.handedTxs.last, handed = r.node.asked.sublist(asked);
            String lines() => [qrHoldLine(r.c), qrClaimingLine(r.c), qrVotesBehind(r.c)?.line, qrCoinGoalLine(r.c)].nonNulls.join(' ');
            final open = RegExp(r'may still land|may land|refused|did not answer|already has|has not taken|no node has|hands? (it|them) in|waits for a block|waiting for a block|on its way', caseSensitive: false);
            Future<void> away() async {
              final dial = r.dial;
              r.dial = (_) => throw const SocketException('gone');
              await r.c.resume();
              await r.round();
              expect(r.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
              r.dial = dial;
            }

            // The four places a line is read in; the node takes nothing more meanwhile.
            Future<void> everywhere(void Function(String where) look) async {
              look('at the tip');
              await away();
              look('away from the tip');
              final dial = r.dial;
              r.dial = (_) => throw const SocketException('gone');
              r.again();
              await r.round();
              look('opened again, away from the tip');
              r.dial = dial;
              r.again();
              await r.round();
              expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
              look('opened again, at the tip');
            }

            if (how != 'taken') expect(lines(), matches(open), reason: 'control');
            if (lands) {
              // What the wallet makes by itself from here on, in that very round too, is taken.
              r.node.answerOf = null;
              r.chain.add(items: handed);
              await r.round(const Duration(seconds: 90));
              expect(r.c.sync.ledger.landings.where((l) => l.digest != null && qrHexOf(l.digest!) == qrHexOf(t.digest)), hasLength(1), reason: 'control');
            } else {
              if (kind == 'mined') {
                // Somebody else's credit moves the claim tree on, so a claim's last block is fixed.
                r.chain.add(credits: [
                  {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xe4},
                ]);
                await r.round(const Duration(seconds: 90));
              }
              // The wallet makes its own again: that one is not this one.
              r.node.answerOf = (_) => _full;
              await r.lapse(t);
            }
            // What the wallet makes by itself meanwhile lands first.
            r.node.answerOf = null;
            for (var n = 0; n < 60 && (r.c.handedTxs.isNotEmpty || r.c.votesQueued > 0); n++) {
              expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), isNot(contains(qrHexOf(t.digest))));
              await r.mine();
            }
            expect(r.c.handedTxs, isEmpty, reason: 'control');
            await everywhere((where) => expect(lines(), isNot(matches(open)), reason: where));
          });
        }
      }
    }

    // Fails when the stand-in node puts what a block has in the next block too, which no chain does.
    test('a withdraw a block has is in no block after it: the wallet opens again on its own file, and holds its coin once', () async {
      final r = await readyFor('withdraw', 0xc0);
      final asked = r.node.asked.length;
      expect(await ask(r, 'withdraw'), 'done', reason: 'control');
      final t = r.c.handedTxs.single;
      // A block of somebody else's has it; this node still has it in its memory.
      r.chain.add(items: [r.node.asked[asked]]);
      await r.round(const Duration(seconds: 90));
      expect(landings(r, t), 1, reason: 'control');
      await r.mine();
      r.again();
      await r.round();
      expect(r.c.phase, QrWalletPhase.atTip);
      expect(landings(r, t), 1);
      expect(r.c.sync.ledger.notesOf(qrHexOf(t.notes.single)), hasLength(1));
    });

    // Every other kind of transaction, by the way a user or the wallet makes it.
    for (final (i, kind) in const ['lock', 'vote', 'mined', 'claim', 'withdraw', 'merge'].indexed) {
      test('R2: a $kind refused for good at its first hand-in holds what it spends, after another start too, until no block can take it', () async {
        final r = await readyFor(kind, 0x58 + 2 * i);
        final all = r.c.spendable!, asked = r.node.asked.length;
        r.node.answer = floor;
        final why = await ask(r, kind);
        expect(r.node.asked, hasLength(asked + 1), reason: 'control');
        expect(why, isNot(contains('_refused:')));
        final t = r.c.handedTxs.single;
        expect(t.kind, kind, reason: 'control');
        void stands() {
          held(r, t, 'levy_floor');
          expect(r.c.claimNext, isEmpty);
          if (t.lock != null) expect(r.c.locksFree, isEmpty);
          if (t.spent.isNotEmpty) expect(r.c.spendable, lessThan(all));
        }

        stands();
        final proofs = r.proofs;
        await r.round(_tick);
        await r.blocks(4);
        r.again();
        await r.round();
        stands();
        expect(r.node.asked, hasLength(asked + 1));
        expect(r.proofs, proofs, reason: 'and none is made in its place');
        if (kind == 'mined') {
          // Somebody else's credit moves the claim tree on, so a claim's last block is fixed.
          r.chain.add(credits: [
            {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xe3},
          ]);
          await r.round(const Duration(seconds: 90));
        }
        await r.lapse(t);
        expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), isNot(contains(qrHexOf(t.digest))));
        expect(r.box!.files, isNot(contains(qrHexOf(t.digest))));
        if (kind == 'mined') expect(r.c.claimNext, hasLength(1));
      });
    }

    // Fails when a file of this chain that does not read takes with it what the wallet has on its way.
    for (final (i, kind) in const ['send', 'withdraw'].indexed) {
      for (final lands in const [true, false]) {
        test('a $kind on its way stays held when the rest of the wallet file does not read and the chain is read again: until ${lands ? 'a block has it, once' : 'no block can take it'}', () async {
          final seed = 0xc4 + 4 * i + (lands ? 0 : 2);
          final r = kind == 'send' ? await rig(seed, coins) : await readyFor(kind, seed);
          final asked = r.node.asked.length;
          r.node
            ..lose = {asked}
            ..drops = {asked};
          await (kind == 'send' ? r.pay('1') : ask(r, kind));
          final t = r.c.handedTxs.single, free = r.c.spendable, bytes = r.node.askedBytes.last;
          final file = r.saves.last, height = r.chain.height;
          r.kill();
          final ledger = {...file['ledger']! as Map<String, Object?>}..remove('lockBook');
          r.open({...file, 'ledger': ledger}, 'qr_state_shape');
          expect(r.c.sync.ledger.height, 0, reason: 'control: the chain is read again');
          void held(String where) {
            expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), contains(qrHexOf(t.digest)), reason: where);
            expect(r.box!.files, contains(qrHexOf(t.digest)), reason: where);
            if (t.lock != null) expect(r.c.locksFree, isEmpty, reason: where);
          }

          held('before a block is read');
          // Closed in the middle of the read, and opened on the file of then.
          for (final h in [16, height - 1]) {
            r.node.shows = h;
            await r.round();
            expect(r.c.sync.ledger.height, h, reason: 'control');
            held('read to block $h');
            await r.c.saveState();
            r.again();
            held('opened again at block $h');
          }
          r.node.shows = null;
          await r.round();
          held('at the tip');
          expect(r.c.handedTxs, hasLength(1), reason: 'what a block has is held no more');
          expect(r.c.spendable, free);
          expect(r.c.spendable, r.free);
          expect(r.node.askedBytes.last, bytes, reason: 'the same bytes go again');
          expect(r.proofs, kind == 'send' ? 1 : r.proofs, reason: 'and none is made in its place');
          if (lands) {
            await r.mine();
            expect(landings(r, t), 1);
            if (kind == 'send') expect(testHeld(r.payee), testShe);
          } else {
            r.node.handed.clear();
            r.node.answerOf = (_) => _full;
            await r.lapse(t);
            expect(landings(r, t), 0);
          }
          expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), isNot(contains(qrHexOf(t.digest))));
        });
      }
    }

    test('of a wallet file of another chain nothing on its way is kept, whatever else it is refused for', () async {
      final r = await rig(0xcc, coins, lose: {0});
      await r.pay('1');
      expect(r.c.handedTxs, hasLength(1), reason: 'control');
      final file = r.saves.last;
      r.kill();
      for (final (other, why) in [
        ({...file, 'genesisTimeMs': '1'}, 'qr_state_chain'),
        ({...file, 'chain': 'ab' * 48}, 'qr_state_chain'),
        ({...file, 'v': 2, 'genesisTimeMs': '1'}, 'qr_state_shape'),
        ({...file, 'v': 2, 'chain': 'ab' * 48}, 'qr_state_shape'),
      ]) {
        r.open(other, why);
        expect(r.c.handedTxs, isEmpty);
        expect(r.c.unfinished, isEmpty);
        r.kill();
      }
    });

    // The chain of `r` up to `height`, on a ledger of somebody else's: another chain can go on from there.
    TestChain copyOf(_Rig r, int height) {
      final reader = testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[31] = 0x99));
      final copy = TestChain([reader], r.chain.genesis);
      for (final b in r.chain.blocks.take(height)) {
        expect(reader.addBlock(copy.height + 1, b.header, b.served).ok, isTrue, reason: 'control');
        copy.blocks.add(b);
      }
      r.served.add(copy);
      return copy;
    }

    // A Reserve action that spends the same lock and names another coin.
    Map<String, Object?> otherNote(Map<String, Object?> item) {
      final core = Uint8List.fromList(item['core']! as Uint8List);
      core[4 + 3 * 48] ^= 1;
      return {...item, 'core': core};
    }

    // What the wallet has: every figure and the lock figures are made of it.
    String has(_Rig r) {
      final l = r.c.sync.ledger;
      return '${l.spendable} ${r.all} ${l.locked} ${l.notes.map((n) => '${n.position}:${n.spentAt}').toList()} ${l.locks.live.map((k) => k.position).toList()} '
          '${l.landings.map((x) => '${x.height}:${x.made}:${x.spent}').toList()} of all ${l.locks.ballotView.live}';
    }

    // Fails when the ledger takes a block that shows a nullifier twice, counts one again that an earlier block had, or
    // lets a node see by what it does whose that was.
    for (final (i, kind) in const ['send', 'lock', 'vote', 'mined', 'claim', 'withdraw', 'merge'].indexed) {
      for (final twice in const [false, true]) {
        test('a block with a $kind ${twice ? 'in it twice is not read: that node is left, another is followed' : 'that an earlier block has is read as any other wallet reads it, and nothing is counted again'}, and what is on its way stays held', () async {
          const one = QrNodeAddress('one', 1, ownMachine: true), other = QrNodeAddress('other', 2, ownMachine: true);
          final seed = 0x90 + 4 * i + (twice ? 2 : 0);
          final r = kind == 'send' ? await rig(seed, [_she('4'), two, two]) : await readyFor(kind, seed);
          final asked = r.node.asked.length;
          await (kind == 'send' ? r.pay('1') : ask(r, kind));
          final first = r.node.asked[asked];
          if (!twice) {
            r.chain.add(items: [first]);
            r.node.handed.clear();
            await r.round(const Duration(seconds: 90));
            await r.blocks(16);
            r.node.lose = {r.node.asked.length};
            await r.pay('1');
          }
          final onWay = [for (final t in r.c.handedTxs) qrHexOf(t.digest)];
          expect(onWay, isNotEmpty, reason: 'control');
          await r.c.saveState();
          final read = r.chain.height, before = has(r), own = before.substring(0, before.indexOf(' of all'));
          final false_ = copyOf(r, read)
            ..ruled = false
            ..add(items: [first, if (twice) const {'vote', 'claim', 'withdraw'}.contains(kind) ? otherNote(first) : first]);
          r.kill();
          final from = r.saves.length;
          final second = _Node(false_);
          r
            ..addresses = const [one, other]
            ..dial = (a) => a == one ? second : throw const SocketException('gone');
          r.open(r.saves.last);
          await r.round();
          expect(has(r), twice ? before : startsWith(own));
          if (!twice) {
            expect(r.c.node, one, reason: 'the node is not left');
            expect(r.c.phase, QrWalletPhase.atTip);
            expect(r.c.sync.ledger.height, read + 1);
            expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), onWay);
            await r.c.saveState();
            r.again();
            expect(has(r), startsWith(own), reason: 'the wallet file is taken');
            return;
          }
          expect(r.c.sync.ledger.height, read);
          expect(r.c.lastFault, 'scan_shape:qr_shown_again');
          // A wallet that has nothing in that block does the same.
          final stranger = testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[31] = 0x98));
          for (final (h, b) in false_.blocks.indexed) {
            expect(stranger.addBlock(h + 1, b.header, b.served).ok, h < read);
          }
          expect(r.c.phase, isNot(QrWalletPhase.atTip));
          expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), onWay);
          expect(r.saves.skip(from).map((s) => (s['ledger']! as Map)['height']), everyElement(read));
          r.chain.empty(read + 1);
          r.dial = (a) => a == one ? second : r.node;
          await r.round();
          expect(r.c.node, other);
          expect(r.c.phase, QrWalletPhase.atTip);
          expect(r.c.sync.ledger.height, read + 1);
          expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), onWay);
          await r.c.saveState();
          final now = has(r);
          r.addresses = const [other];
          r.again();
          expect(has(r), now);
          expect(r.c.handedTxs.map((t) => qrHexOf(t.digest)), onWay);
        });
      }
    }

    // Fails when what a block of the branch left has counts as spent on the branch gone over to.
    for (final (i, kind) in const ['send', 'lock', 'vote', 'mined', 'claim', 'withdraw', 'merge'].indexed) {
      test('a $kind that another branch has in a later block, and one more branch in an earlier one, is read in each, as a wallet made from the seed reads it', () async {
        final seed = 0xe0 + 2 * i;
        final r = kind == 'send' ? await rig(seed, coins) : await readyFor(kind, seed);
        final asked = r.node.asked.length;
        await (kind == 'send' ? r.pay('1') : ask(r, kind));
        final item = r.node.asked[asked], t = r.c.handedTxs.last;
        r.node.handed.clear();
        final fork = r.chain.height;
        for (final (at, more, stepMs) in const [(2, 3, 90000), (4, 6, 90001), (1, 9, 90002)]) {
          final branch = copyOf(r, fork);
          for (var n = 1; n <= more; n++) {
            branch.add(items: n == at ? [item] : const [], stepMs: stepMs);
          }
          final node = _Node(branch);
          r.dial = (_) => node;
          await r.c.resume();
          await r.round();
          expect(r.c.sync.ledger.height, fork + more, reason: 'control: ${r.c.lastFault}');
          expect(r.c.sync.ledger.landings.where((l) => l.digest != null && qrHexOf(l.digest!) == qrHexOf(t.digest)).map((l) => l.height), [fork + at]);
          await r.c.saveState();
          final figures = has(r);
          r.again();
          expect(has(r), figures);
          final fresh = testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed));
          for (final b in branch.blocks) {
            expect(fresh.addBlock(fresh.height + 1, b.header, b.served).ok, isTrue);
          }
          expect(testHeld(fresh), r.all);
          expect(fresh.locked, r.c.sync.ledger.locked);
          expect(fresh.spendable, r.c.sync.ledger.spendable);
        }
      });
    }

    // Fails when a record that is not as the wallet wrote it is believed in any part, or dropped without a word:
    // its coins free, or held for ever, and the billing's next payment let go.
    for (final (i, (what, broken)) in <(String, Object? Function(Map<String, Object?>))>[
      ('coins that do not read', (h) => {...h, 'spent': 'x'}),
      ('no coins', (h) => {...h}..remove('spent')),
      ('an empty list of coins', (h) => {...h, 'spent': <int>[]}),
      ('no coins and no height', (h) => {...h, 'at': null, 'hold': null}..remove('spent')),
      ('an unknown word for whether it is still made', (h) => {...h, 'spent': 'x', 'making': 'x'}),
      ('a word that it is still being made', (h) => {...h, 'making': 1}),
      ('a number in its place', (h) => 7),
      ('no checksum', (h) => {...h}..remove('sum')),
      ('another amount', (h) => {...h, 'amount': '1'}),
      ('a height that is far off', (h) => {...h, 'at': 1000000}),
      ('a hold from a block that is far off', (h) => {...h, 'hold': {...h['hold']! as Map, 'at': 1000000}}),
      ('a hold from a block below zero', (h) => {...h, 'hold': {'at': -5}}),
      ('an anchor that is far off', (h) => {...h, 'hold': {...h['hold']! as Map, 'anchor': 1000000}}),
      ('an anchor that is too low', (h) => {...h, 'hold': {...h['hold']! as Map, 'anchor': 0, 'size': 0}}),
      ('the hold of a claim', (h) => {...h, 'hold': {...h['hold']! as Map, 'claim': 1, 'size': 1000000}}),
      ('an epoch that is over', (h) => {...h, 'hold': {...h['hold']! as Map, 'voteIn': 0}}),
      ('a word in place of the whole list', (h) => null),
    ].indexed) {
      for (final lands in const [true, false]) {
        test('a record in the wallet file with $what: all the wallet had is held until ${lands ? 'a block has it, or it can be told no more' : 'no block can take it'}, and the wallet says so', () async {
          final r = await rig(0x60 + 4 * i + (lands ? 0 : 2), four);
          final asked = r.node.asked.length;
          r.node
            ..lose = {asked}
            ..drops = {asked};
          await r.pay('1');
          final t = r.c.handedTxs.single, file = r.saves.last;
          expect(r.c.spendable, greaterThan(BigInt.zero), reason: 'control');
          r.kill();
          final h = (file['handed']! as List).single as Map;
          final other = broken(h.cast<String, Object?>());
          r.open({...file, 'handed': other == null ? 'x' : [other]});
          Future<void> held(String where) async {
            expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
            expect(r.c.handedTxs, isEmpty, reason: 'control: $where');
            expect(r.c.spendable, BigInt.zero, reason: where);
            expect(r.c.paymentOpen, isTrue, reason: where);
            expect(await r.pay('1'), isNot('done'), reason: where);
            expect(qrHoldLine(r.c), allOf(contains('can not read its own record'), contains('nor what it spends')), reason: where);
          }

          await r.round();
          await held('opened again');
          final from = r.c.sync.ledger.height;
          await r.blocks(2);
          r.again();
          await r.round();
          await held('opened once more');
          if (lands) {
            r.chain.add(items: [r.node.asked[asked]]);
            await r.round(const Duration(seconds: 90));
            expect(landings(r, t), 1);
            // A record that still names the transaction: the block's word ends it at once.
            if (other is Map && other['digest'] == h['digest']) {
              expect(qrHoldLine(r.c), isNull);
              expect(r.c.paymentOpen, isFalse);
            } else {
              // What came in later is no part of what it may spend.
              await r.blocks(17);
              expect(r.c.spendable, t.change, reason: 'its change, which came in later, is free');
              expect(qrHoldLine(r.c), contains('nor what it spends'));
            }
          }
          for (var n = 0; n < 120 && qrHoldLine(r.c) != null; n++) {
            await r.blocks(1);
          }
          expect(r.c.sync.ledger.height, lessThanOrEqualTo(from + qrMinableMost + 1), reason: 'no longer than it has to be');
          expect(qrHoldLine(r.c), isNull);
          expect(r.c.paymentOpen, isFalse);
          // The change is as old as a coin has to be.
          await r.blocks(17);
          expect(r.c.spendable, r.free);
          expect(landings(r, t), lands ? 1 : 0);
          r.again();
          await r.round();
          expect(qrHoldLine(r.c), isNull);
          expect(await r.pay('1'), 'done');
        });
      }
    }

    // Fails when the time a record was found at is never put right.
    test('a clock that was ahead when a record was found not to read holds nothing longer once it is right', () async {
      final r = await rig(0xce, four);
      await r.pay('1');
      final file = r.saves.last;
      r.kill();
      r.wall = r.chain.tipTime + BigInt.from(365 * 86400000);
      r.open({...file, 'handed': [7]});
      await r.round();
      await r.blocks(1);
      expect(r.c.spendable, BigInt.zero);
      await r.c.saveState();
      r.wall = null;
      r.again();
      final from = r.chain.height;
      for (var n = 0; n < 120 && qrHoldLine(r.c) != null; n++) {
        await r.blocks(1);
      }
      expect(qrHoldLine(r.c), isNull);
      expect(r.chain.height, lessThanOrEqualTo(from + qrMinableMost + 2));
    });

    // Fails when the hold is counted anew from the anchors the ledger still has.
    test('a hold that is over stays over when the wallet comes back to a chain that has been quiet since', () async {
      final r = await rig(0xd0, four);
      await r.pay('1');
      final file = r.saves.last;
      r.kill();
      r.open({...file, 'handed': [7]});
      await r.round();
      await r.c.saveState();
      r.kill();
      for (var n = 0; n < 10; n++) {
        r.chain.add(items: [testStrangerItem(r.chain.height + 1)]);
      }
      r.chain.quiet = true;
      r.chain.empty(r.chain.height + 300);
      r.open(r.saves.last);
      await r.round();
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      expect(qrHoldLine(r.c), isNull);
      expect(r.c.spendable, r.free);
    });

    // Fails when the height of the wallet file counts as one the transaction was not built after.
    test('a wallet file of a lower height than a record in it that does not read: all is held until no block can take the payment', () async {
      final r = await rig(0xd2, four);
      await r.c.saveState();
      final early = r.saves.last;
      await r.blocks(90);
      final asked = r.node.asked.length;
      r.node
        ..lose = {asked}
        ..drops = {asked};
      await r.pay('1');
      final t = r.c.handedTxs.single, last = r.c.lastBlockOf(t).block, h = (r.saves.last['handed']! as List).single as Map;
      r.kill();
      r.wall = r.chain.tipTime + BigInt.one;
      r.open({...early, 'handed': [{...h, 'amount': 'x'}]});
      r.wall = null;
      await r.round();
      expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      while (r.chain.height < last) {
        expect(r.c.spendable, BigInt.zero, reason: 'at ${r.chain.height} of $last');
        expect(r.c.paymentOver(qrHexOf(t.digest)), isFalse);
        await r.blocks(1);
      }
      for (var n = 0; n < 40 && qrHoldLine(r.c) != null; n++) {
        await r.blocks(1);
      }
      expect(qrHoldLine(r.c), isNull);
    });

    test('a record with a value no wallet file can hold is one that does not read', () {
      expect(qrSealHolds({'sum': 'ab', 'amount': double.infinity}), isFalse);
      expect(qrSealHolds(qrSealed({'amount': '1'})), isTrue);
    });

    test('a lock and mined credit the wallet had are held too while a record does not say what it spends', () async {
      for (final (i, kind) in const ['withdraw', 'mined'].indexed) {
        final r = await readyFor(kind, 0xc4 + 2 * i);
        expect(kind == 'mined' ? r.c.claimNext : r.c.locksFree, isNotEmpty, reason: 'control');
        final lock = kind == 'mined' ? null : lockOf(r);
        // The two readings of the wallet file differ in this one record.
        await r.pay('1');
        final file = r.saves.last;
        r.kill();
        r.open({...file, 'handed': [7]});
        await r.round();
        expect(r.c.claimNext, isEmpty);
        expect(r.c.locksFree, isEmpty);
        if (lock != null) expect(await ask(r, kind), 'qr_reserve_on_the_way');
        // Somebody else's credit moves the claim tree on, so a claim's last block is fixed.
        r.chain.add(credits: [
          {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xe5},
        ]);
        for (var n = 0; n < 120 && qrHoldLine(r.c) != null; n++) {
          await r.blocks(1);
        }
        expect(qrHoldLine(r.c), isNull);
        expect(kind == 'mined' ? r.c.claimNext : r.c.locksFree, isNotEmpty);
      }
    });

    // Fails when the height of a node that is behind counts for a record that does not read.
    test('a wallet file and a record in it that do not read, and a node that is behind: all is held until no block can take the payment', () async {
      final r = await rig(0xcc, four);
      await r.blocks(30);
      final asked = r.node.asked.length;
      r.node
        ..lose = {asked}
        ..drops = {asked};
      await r.pay('1');
      final t = r.c.handedTxs.single, last = r.c.lastBlockOf(t).block, file = r.saves.last;
      r.kill();
      final h = ((file['handed']! as List).single as Map).cast<String, Object?>();
      r.wall = r.chain.tipTime + BigInt.one;
      r.open({...file, 'ledger': {...file['ledger']! as Map<String, Object?>}..remove('lockBook'), 'handed': [{...h, 'amount': 'x'}]}, 'qr_state_shape');
      r.wall = null;
      r.node.shows = r.chain.height - 16;
      await r.round();
      expect(r.c.sync.ledger.height, r.chain.height - 16, reason: 'control');
      expect(r.c.spendable, BigInt.zero);
      await r.c.saveState();
      r.again();
      r.node.shows = null;
      await r.round();
      while (r.chain.height < last) {
        await r.blocks(1);
        expect(r.c.spendable, BigInt.zero, reason: 'at ${r.chain.height} of $last');
        expect(qrHoldLine(r.c), contains('can not read its own record'));
      }
      for (var n = 0; n < 40 && qrHoldLine(r.c) != null; n++) {
        await r.blocks(1);
      }
      expect(qrHoldLine(r.c), isNull);
      expect(r.c.spendable, r.all);
      expect(r.c.paymentOver(qrHexOf(t.digest)), isTrue, reason: 'the billing is told');
    });

    test('R3: a send in two parts, the first out and refused when it is handed in again: held; the second, which no node was given, is cut and free', () async {
      final r = await rig(0x70, four, lose: {0});
      await r.pay('7');
      final parts = r.c.handedTxs;
      expect(parts, hasLength(2), reason: 'control');
      expect(r.node.asked, hasLength(1), reason: 'control: the second part never went');
      r.node.answer = floor;
      await r.round(_tick);
      expect(r.node.asked, hasLength(2), reason: 'control');
      void stands() {
        expect(r.c.handedTxs.map((t) => t.digest), [parts[0].digest]);
        expect(r.c.spendable, r.free);
        expect(r.free, two + two);
        expect(r.c.unfinished, isEmpty);
        expect(
            qrHoldLine(r.c),
            allOf(startsWith('Of your send of 7 SHE, a node refused ${sheText(parts[0].amount)} SHE (levy_floor), which may still land until block ${r.c.lastBlockOf(parts[0]).block}'),
                contains('${sheText(parts[1].amount)} SHE was not sent (it was not handed in)'), isNot(contains('hands it in again'))));
      }

      stands();
      await r.round(_tick);
      await r.blocks(2);
      r.again();
      await r.round();
      stands();
      expect(r.node.asked, hasLength(2));
      expect(r.box!.files.keys, [qrHexOf(parts[0].digest)]);
      await r.mine();
      expect(testHeld(r.payee), parts[0].amount);
      expect(qrHoldLine(r.c), 'Of your send of 7 SHE, ${sheText(parts[0].amount)} SHE is in a block; ${sheText(parts[1].amount)} SHE was not sent (it was not handed in).');
    });

    test('R3: a part refused at the first hand-in is held, the ones after it are cut', () async {
      for (final (i, went) in const [0, 1].indexed) {
        final r = await rig(0x72 + 2 * i, List.filled(6, two));
        expect(r.c.payTxs(_she('11'), testLevy), 3, reason: 'control');
        r.node.answerOf = (n) => n == went ? floor : null;
        final parts = <QrHandedTx>[];
        r.node.reached = (n) {
          if (n == 0) parts.addAll(r.c.handedTxs);
        };
        await r.pay('11');
        r.node.reached = null;
        expect(r.node.asked, hasLength(went + 1), reason: 'control');
        void stands() {
          expect(r.c.handedTxs.map((t) => t.digest), [for (final t in parts.take(went + 1)) t.digest]);
          expect(r.c.spendable, r.free);
          expect(r.free, two * BigInt.from(2 * (2 - went)));
          final cut = parts.skip(went + 1).fold(BigInt.zero, (s, t) => s + t.amount);
          expect(qrHoldLine(r.c), allOf(contains('a node refused ${sheText(parts[went].amount)} SHE (levy_floor)'), contains('may still land'), contains('${sheText(cut)} SHE was not sent')));
        }

        stands();
        r.again();
        await r.round();
        stands();
        r.chain.add(items: [for (final item in r.node.asked) item]);
        await r.round(const Duration(seconds: 90));
        expect(testHeld(r.payee), parts.take(went + 1).fold(BigInt.zero, (s, t) => s + t.amount));
      }
    });

    // Fails when _tellEnded leaves what was read.
    test('R3: of a send cut at a refused part, what was not sent is said until the user sends anew; the refused part until it is settled', () async {
      final r = await rig(0xba, List.filled(6, two));
      r.node.answerOf = (n) => n == 0 ? floor : null;
      await r.pay('11');
      final part = r.c.handedTxs.single;
      expect(qrHoldLine(r.c), allOf(contains('was not sent'), contains('may still land')), reason: 'control');
      expect(await r.pay('1'), 'done', reason: 'control');
      void stands() {
        expect(qrHoldLine(r.c), allOf(contains('A node refused'), contains('may still land until block ${r.c.lastBlockOf(part).block}'), isNot(contains('not sent'))));
        expect(r.c.spendable, r.free);
      }

      stands();
      r.again();
      await r.round();
      stands();
    });

    test('R3: of a send cut at a refused part, the part before it that a node has not taken yet is said to be that, and goes again by itself', () async {
      final r = await rig(0xbc, List.filled(6, two), lose: {0}, drops: {0});
      await r.pay('11');
      final parts = r.c.handedTxs;
      expect(parts, hasLength(3), reason: 'control');
      r.node.answerOf = (n) => n == 2 ? floor : _full;
      for (var i = 0; i < 4 && r.node.asked.length < 3; i++) {
        await r.round(_tick);
      }
      expect(r.node.asked, hasLength(3), reason: 'control: the first again, then the second, which is refused');
      expect(r.c.handedTxs.map((t) => t.digest), [for (final t in parts.take(2)) t.digest]);
      expect(qrHoldLine(r.c),
          allOf(contains('no node has taken ${sheText(parts[0].amount)} SHE yet, which may still land'), contains('(the wallet hands it in again by itself)'), contains('a node refused ${sheText(parts[1].amount)} SHE (levy_floor)'), isNot(contains('did not answer'))));
      expect(r.c.spendable, r.free);
    });

    test('a send that merges first: a merge a node refused is waited for, nothing else is merged or sent meanwhile', () async {
      final r = await rig(0x76, List.filled(10, testShe));
      r.node.answer = floor;
      expect(r.c.payTxs(_she('9.5'), testLevy), isNull, reason: 'control: it merges first');
      await r.pay('9.5');
      expect(r.node.asked, hasLength(1), reason: 'control');
      final merge = r.c.handedTxs.single;
      void stands() {
        expect(r.c.coinGoal, isNotNull);
        expect(r.c.handedTxs.map((t) => t.digest), [merge.digest]);
        expect(r.c.spendable, r.free);
        expect(qrCoinGoalLine(r.c), allOf(contains('refused'), contains('may still land'), isNot(contains('did not answer'))));
      }

      stands();
      await r.blocks(3);
      r.again();
      await r.round();
      stands();
      expect(r.node.asked, hasLength(1));
      // WH-U9-5 / FUX-U9-2: away from the tip too.
      final dial = r.dial;
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      await r.round();
      expect(r.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
      expect(qrCoinGoalLine(r.c), allOf(contains('A node refused its last step, and that may still land.'), isNot(contains('did not answer'))));
      r.dial = dial;
      await r.c.resume();
      await r.round();
      stands();
      r.node.answer = const QrSubmitAnswer(true, null);
      for (var i = 0; i < 400 && testHeld(r.payee) == BigInt.zero; i++) {
        await r.mine();
      }
      expect(testHeld(r.payee), _she('9.5'));
      for (var i = 0; i < 80; i++) {
        await r.mine();
      }
      expect(testHeld(r.payee), _she('9.5'));
      expect(r.c.coinGoal, isNull);
    });

    // Fail when the goal line away from the tip goes by another rule than at the tip.
    for (final (i, (lands, how, said)) in const [(false, 'refused', floor), (true, 'refused', floor), (false, 'not taken yet', _full), (true, 'not taken yet', _full), (false, 'not answered', null), (true, 'not answered', null)].indexed) {
      test('WH-U10-2 / FUX-U10-2: away from the tip, a merge $how that ${lands ? 'a block has' : 'no block can take any more'} is not said to be able to land, nor to have had no answer', () async {
        final r = await rig(0x90 + 2 * i, List.filled(10, testShe), lose: said == null ? {0} : const {}, drops: {0});
        if (said != null) r.node.answer = said;
        await r.pay('9.5');
        final merge = r.c.handedTxs.single;
        // Handed in again it is not taken either.
        r.node.answer = said ?? _full;
        Future<void> away() async {
          r.dial = (_) => throw const SocketException('gone');
          await r.c.resume();
          await r.round();
          expect(r.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
        }

        if (lands) {
          r.chain.add(items: [r.node.asked.first]);
          await r.round(const Duration(seconds: 90));
        } else {
          for (var n = 0; n < 200 && !r.c.coinStepLapsed; n++) {
            await r.blocks(1);
          }
          expect(r.c.coinStepLapsed, isTrue, reason: 'control');
          expect(r.c.sync.ledger.height, greaterThan(r.c.sync.ledger.lastMinable(merge.hold).block), reason: 'control');
        }
        expect(r.c.coinGoal, isNotNull, reason: 'control');
        expect(qrCoinGoalLine(r.c), allOf(isNot(contains('did not answer')), isNot(contains('may still land'))));
        await away();
        expect(qrCoinGoalLine(r.c), allOf(contains('Merging your coins for your send.'), isNot(contains('did not answer')), isNot(contains('may still land'))));
        r.again();
        await r.round();
        expect(r.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
        expect(qrCoinGoalLine(r.c), allOf(isNot(contains('did not answer')), isNot(contains('may still land'))), reason: 'opened again');
      });
    }

    // The goal line before a round is over: what the blocks read say counts, not the goal's next step.
    test('AC11-3: closed after the last block that could take a merge was read, before the goal\'s next step: away from the tip it is not said to be able to land', () async {
      final r = await rig(0x9c, List.filled(10, testShe), lose: {0}, drops: {0});
      await r.pay('9.5');
      final merge = r.c.handedTxs.single;
      r.node.answer = _full;
      Map<String, Object?>? file;
      r.saved = (s) {
        final goal = s['coinGoal'];
        if (goal is Map && goal['readyAt'] == null && r.c.sync.ledger.height > r.c.sync.ledger.lastMinable(merge.hold).block) file ??= s;
      };
      for (var n = 0; n < 200 && file == null; n++) {
        await r.blocks(1);
      }
      expect(file, isNotNull, reason: 'control');
      r.kill();
      r.dial = (_) => throw const SocketException('gone');
      r.open(file);
      await r.round();
      expect(r.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
      expect(qrCoinGoalLine(r.c), allOf(isNotNull, isNot(contains('did not answer')), isNot(contains('may still land'))));
    });

    test('AC11-3: a merge that lands on a longer branch: from the moment the block is read it is not said to be able to land', () async {
      final r = await rig(0x9e, List.filled(10, testShe), lose: {0}, drops: {0});
      await r.pay('9.5');
      final merge = r.c.handedTxs.single, tip = r.chain.height;
      r.node.answer = _full;
      await r.blocks(2);
      // The other branch: the same blocks up to the hand-in, then the merge, and one block more.
      final other = testChainWith(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed), List.filled(10, testShe), others: [testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed + 1))]);
      expect(other.height, tip, reason: 'control');
      other
        ..add(items: [r.node.asked.first], stepMs: 91000)
        ..empty(tip + 4);
      final node = _Node(other)..answer = _full, lines = <String>[];
      r.served.add(other);
      r.dial = (_) => node;
      r.c.addListener(() {
        if (r.c.sync.ledger.notesOf(qrHexOf(merge.notes.first)).isNotEmpty) lines.add(qrCoinGoalLine(r.c) ?? '');
      });
      await r.c.resume();
      await r.round(const Duration(minutes: 5));
      expect(r.c.sync.ledger.height, tip + 4, reason: 'control');
      expect(lines, isNotEmpty, reason: 'control');
      for (final line in lines) {
        expect(line, isNot(contains('may still land')));
      }
    });

    test('claim all: the second claim is refused: its shares are held, and no other claim takes them', () async {
      final r = await rig(0x78, coins);
      final file = testShares(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed), 27, 0x68);
      await r.c.importMinedShares(file.text);
      r.chain.maker.importMinedShares(file.text);
      r.chain.add(credits: [
        for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
      ]);
      await r.round();
      expect(r.c.claimNext, hasLength(26), reason: 'control');
      r.node.answerOf = (n) => n == 1 ? floor : null;
      expect(await outcome(r.c.claimAll(fee: testLevy, book: testBook, prove: r.prove)), 'done');
      expect(r.node.asked, hasLength(2), reason: 'control');
      expect(r.c.claimFault, isNotNull);
      expect(qrClaimRestLine(r.c.claimFault!), allOf(contains('may still land'), isNot(contains('could not be claimed'))));
      for (var i = 0; i < 2; i++) {
        expect(r.c.claimNext, isEmpty);
        expect(r.c.claimableLeft, BigInt.zero);
        held(r, r.c.handedTxs.last, 'levy_floor');
        r.again();
        await r.round();
      }
    });

    test('a node that refuses claims is not handed set after set by the claiming the wallet does itself', () async {
      final r = await rig(0x7a, coins);
      final file = testShares(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed), 104, 0x69);
      await r.c.importMinedShares(file.text);
      r.chain.maker.importMinedShares(file.text);
      r.chain.add(credits: [
        for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
      ]);
      r.node.answer = floor;
      final auto = QrAutoClaim(controller: r.c, levy: testLevy, claim: () => r.c.claim(fee: testLevy, book: testBook, prove: r.prove))..set(true);
      addTearDown(auto.dispose);
      await r.round();
      await r.until(() => r.node.asked.isNotEmpty);
      for (var i = 0; i < 5; i++) {
        await r.blocks(1);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(r.node.asked, hasLength(1));
      auto.dispose();
    });

    test('a vote pressed again and refused: the lock and its coin are held until neither hand-in can land, and whichever lands is known', () async {
      for (final (i, second) in const [false, true].indexed) {
        final r = await locked(0x7c + 2 * i, lose: {1}, drops: {1});
        await vote(r, 'up');
        final first = r.c.handedTxs.single;
        r.node.answer = _full;
        await r.blocks(9);
        final n = r.node.asked.length;
        r.node.answerOf = (k) => k == n ? floor : _full;
        await vote(r, 'up');
        expect(r.node.asked, hasLength(n + 1), reason: 'control');
        final last = r.c.lastBlockOf(r.c.handedTxs.single).block;
        if (second) {
          r.chain.add(items: [r.node.asked.last]);
          await r.round(const Duration(seconds: 90));
          expect(r.c.sync.ledger.locks.live.single.cast.first, 1);
          expect(r.c.handedTxs, isEmpty);
          expect(r.c.voteFaults, isEmpty);
          expect(qrHoldLine(r.c), isNull);
        } else {
          final end = r.c.sync.ledger.lastMinable(first.hold).block;
          expect(last, greaterThan(end), reason: 'the later one was made under a later anchor');
          r.chain.empty(end + 1);
          r.node.answerOf = (_) => _full;
          await r.round(const Duration(hours: 2));
          expect(r.c.handedTxs, hasLength(1));
          expect(r.c.locksFree, isEmpty);
          expect(r.c.spendable, r.free);
          r.again();
          await r.round();
          expect(r.c.handedTxs, hasLength(1), reason: 'after another start too');
        }
      }
    });

    // Fails when a vote made again and not taken lets go of its bytes, or when the queue looks at the standing
    // hand-in alone.
    for (final (i, (reason, boxed)) in const [('reserve_clock', true), ('wallet_submit_rate', true), ('wallet_submit_off', true), ('reserve_clock', false), ('wallet_submit_rate', false)].indexed) {
      test('CA9-1 / WH-U9-1: another choice pressed over a vote with no answer, and not taken ($reason${boxed ? '' : ', no byte store'}): it is held, and none is made in its place by itself', () async {
        final r = await locked(0x90 + 2 * i, lose: {1}, drops: {1}, boxed: boxed);
        await vote(r, 'up');
        r.node.answerOf = (n) => n == 2 ? QrSubmitAnswer(false, reason) : null;
        await vote(r, 'down');
        expect(r.node.asked, hasLength(3), reason: 'control');
        final proofs = r.proofs, t = r.c.handedTxs.single, down = r.node.askedBytes[2];
        expect(r.c.votesQueued, 1, reason: 'it is still looked after');
        await r.round(_tick);
        await r.round(_tick);
        r.again();
        await r.round();
        await r.blocks(2);
        expect(r.proofs, proofs);
        expect(r.node.askedBytes.skip(2).toSet(), {down});
        expect(r.c.handedTxs.map((h) => qrHexOf(h.digest)), [qrHexOf(t.digest)]);
        expect(r.c.spendable, r.free);
        expect(r.c.locksFree, isEmpty);
        if (boxed) {
          expect(r.node.asked.length, greaterThan(3), reason: 'the bytes go again');
          expect(r.box!.files, contains(qrHexOf(t.digest)));
          await r.mine();
        } else {
          expect(r.node.asked, hasLength(3), reason: 'nothing can go again');
          r.chain.add(items: [r.node.asked[2]]);
          await r.round(const Duration(seconds: 90));
        }
        expect(r.c.sync.ledger.locks.live.single.cast.first, 3, reason: 'down lands');
        expect(r.c.handedTxs, isEmpty);
        expect(r.c.voteFaults, isEmpty);
        expect(qrHoldLine(r.c), isNull);
      });
    }

    // Fails when a hand-in kept beside another does not say that it was made after it.
    for (final (i, lands) in const ['down', 'up'].indexed) {
      test('CA9-2 / WH-U9-2: a vote refused when it is handed in again, another choice pressed over it and refused: $lands lands, and ${i == 0 ? 'nothing says that the last vote was not cast' : 'it is said that the last vote was not cast'}', () async {
        final r = await locked(0x9a + 2 * i, drops: {1});
        expect(await vote(r, 'up'), 'done', reason: 'control');
        final up = r.node.asked.last;
        r.node
          ..restart()
          ..answer = floor;
        await r.blocks(qrAgainBlocks);
        expect(r.node.asked, hasLength(3), reason: 'control: handed in again');
        await vote(r, 'down');
        expect(r.node.asked, hasLength(4), reason: 'control');
        r.again();
        await r.round();
        // Nor when the wallet file does not name the choice pressed last: it is then that of the last hand-in.
        final file = jsonDecode(jsonEncode(r.saves.last)) as Map<String, Object?>;
        for (final h in file['handed'] as List) {
          (h as Map).remove('wish');
        }
        r
          ..kill()
          ..open(testSealed(file));
        await r.round();
        r.chain.add(items: [lands == 'down' ? r.node.asked.last : up]);
        await r.round(const Duration(seconds: 90));
        expect(r.c.sync.ledger.locks.live.single.cast.first, lands == 'down' ? 3 : 1, reason: 'control');
        expect(r.c.handedTxs, isEmpty);
        expect(qrHoldLine(r.c), lands == 'down' ? isNull : contains('your last vote was not cast'));
        expect(r.c.voteFaults, isEmpty);
      });
    }

    // Fail when the last vote is taken to be the last one that left the wallet, and not the one pressed last.
    for (final (i, what) in const ['its proof fails', 'no node is reached'].indexed) {
      test('WH-U10-1: up, then down, both refused, then up again, of which $what: once the first up is in a block nothing says that the last vote was not cast', () async {
        final r = await locked(0xe0 + 2 * i, drops: {1});
        expect(await vote(r, 'up'), 'done', reason: 'control');
        final up = r.node.asked.last;
        r.node
          ..restart()
          ..answer = floor;
        await r.blocks(qrAgainBlocks);
        await vote(r, 'down');
        expect(r.node.asked, hasLength(4), reason: 'control');
        if (i == 0) {
          await outcome(r.c.vote(lock: lockOf(r), choice: 'up', fee: testLevy, book: testBook, prove: (_) async => throw QrError('qr_prover_failed')));
        } else {
          final dial = r.dial, proofs = r.proofs;
          r.gate = Completer<void>();
          final voting = vote(r, 'up');
          await r.until(() => r.proofs == proofs + 1);
          r.dial = (_) => throw const SocketException('gone');
          await r.c.resume();
          r.gate!.complete();
          r.gate = null;
          await voting;
          r.dial = dial;
          await r.c.resume();
        }
        expect(r.node.asked, hasLength(4), reason: 'control: it never left the wallet');
        r.again();
        await r.round();
        r.chain.add(items: [up]);
        await r.round(const Duration(seconds: 90));
        expect(r.c.sync.ledger.locks.live.single.cast.first, 1, reason: 'control');
        expect(qrHoldLine(r.c) ?? '', isNot(contains('not cast')));
        expect(r.c.voteFaults, isEmpty);
      });
    }

    // Fails when what is said of the earlier vote does not look at the vote made since.
    test('CA10-1: an earlier vote lands, and the wallet casts the last choice by itself: nothing says that it was not cast, up to its block', () async {
      final r = await locked(0xe4, drops: {1});
      expect(await vote(r, 'up'), 'done', reason: 'control');
      final up = r.node.asked.last;
      r.node
        ..restart()
        ..answer = floor;
      await r.blocks(qrAgainBlocks);
      r.node.answer = const QrSubmitAnswer(false, 'mempool_conflict');
      await vote(r, 'down');
      r.chain.add(items: [up]);
      await r.round(const Duration(seconds: 90));
      expect(r.c.sync.ledger.locks.live.single.cast.first, 1, reason: 'control');
      r.node.answer = const QrSubmitAnswer(true, null);
      final asked = r.node.asked.length;
      for (var i = 0; i < 60 && r.node.asked.length == asked; i++) {
        await r.blocks(1);
        expect(qrHoldLine(r.c) ?? '', isNot(contains('not cast')));
      }
      expect(r.node.asked, hasLength(asked + 1), reason: 'control: a node has it');
      r.again();
      await r.round();
      expect(qrHoldLine(r.c), isNull);
      r.chain.add(items: [r.node.asked.last]);
      await r.round(const Duration(seconds: 90));
      expect(r.c.sync.ledger.locks.live.single.cast.first, 3, reason: 'control');
      expect(qrHoldLine(r.c), isNull);
    });

    // Fail when a node's word that it has an earlier vote outlives a later word of a node's.
    for (final (i, (said, line)) in const [('levy_floor', 'refused a vote (levy_floor)'), ('mempool_full', 'has not taken a vote yet')].indexed) {
      test('VS-U10-2: that the node has an earlier vote is not said any more once a node answers $said for it', () async {
        final r = await locked(0xe6 + 2 * i, lose: {1});
        await vote(r, 'up');
        r.node.answerOf = (n) => n == 2 ? const QrSubmitAnswer(false, 'mempool_conflict') : null;
        await vote(r, 'up');
        expect(qrVotesBehind(r.c)?.line, contains('already has an earlier vote'), reason: 'control');
        r.node
          ..restart()
          ..answerOf = null
          ..answer = QrSubmitAnswer(false, said);
        await r.blocks(qrAgainBlocks);
        void stands() {
          expect(qrHoldLine(r.c), contains(line));
          expect(qrVotesBehind(r.c), isNull);
          expect(r.c.spendable, r.free);
          expect(r.c.votesQueued, 1, reason: 'the wallet still looks after it');
          expect(r.c.voteFaults, isEmpty);
        }

        stands();
        r.again();
        await r.round();
        stands();
      });
    }

    // Of an action made again only the last hand-in keeps its bytes: the hold of the others is whole without.
    test('the bytes of a vote go once a later one is in its place: after another start it is held up to its last block, and is known when it lands', () async {
      final r = await locked(0x9e, lose: {1, 2}, drops: {1});
      await vote(r, 'up');
      final first = r.c.handedTxs.single;
      await vote(r, 'down');
      final second = r.c.handedTxs.single;
      expect(r.box!.files.keys, allOf(isNot(contains(qrHexOf(first.digest))), contains(qrHexOf(second.digest))));
      r.again();
      r.node.answer = _full;
      await r.round();
      expect(r.c.spendable, r.free);
      expect(r.c.locksFree, isEmpty);
      expect(r.c.lastBlockOf(r.c.handedTxs.single).block, greaterThanOrEqualTo(r.c.sync.ledger.lastMinable(first.hold).block));
      r.chain.add(items: [r.node.asked[1]]);
      await r.round(const Duration(seconds: 90));
      expect(r.c.sync.ledger.locks.live.single.cast.first, 1, reason: 'control: the first one lands');
      expect(r.c.handedTxs.where((t) => qrHexOf(t.digest) == qrHexOf(second.digest)), isEmpty);
    });

    // Fails when a part frees what a hand-in with no known end was given.
    test('AC-1: what ends the hand-in of a part of a send that is no word of a node\'s frees nothing either', () async {
      final r = await rig(0xa0, four);
      r.node.reached = (n) => n == 1 ? throw StateError('broken') : null;
      expect(await r.pay('7'), startsWith('qr_pay_partial:'));
      r.node.reached = null;
      expect(r.node.asked, hasLength(2), reason: 'control');
      expect(r.c.handedTxs, hasLength(2));
      expect(r.c.spendable, BigInt.zero);
      expect(r.free, BigInt.zero);
      expect(r.box!.files, hasLength(2));
      expect(qrHoldLine(r.c), contains('may still land'));
    });

    test('with no byte store a send a node did not take is held, and neither handed in nor made again', () async {
      final r = await rig(0xa2, coins, boxed: false);
      final all = r.c.spendable!;
      r.node.answer = _full;
      expect(await r.pay('1'), qrHandInRefused);
      final t = r.c.handedTxs.single;
      r.node.answer = const QrSubmitAnswer(true, null);
      await r.round(_tick);
      await r.blocks(qrAgainBlocks + 1);
      r.again();
      await r.round();
      held(r, t, 'mempool_full');
      expect(r.c.spendable, lessThan(all));
      expect(r.node.asked, hasLength(1));
      expect(r.proofs, 1);
      await r.lapse(t);
      expect(r.c.spendable, all);
    });

    // Fails when _refusedAgain leaves the news of the goal's end, or the step it says is on its way.
    test('AC-4: a send the wallet made after merging, taken and then refused when it is handed in again: it is not said any more that the node has it', () async {
      final r = await rig(0xa4, List.filled(10, testShe));
      await r.pay('9.5');
      for (var i = 0; i < 400 && r.c.coinDone == null; i++) {
        await r.mine();
      }
      expect(r.c.coinDone, startsWith('send:'), reason: 'control');
      r.node
        ..restart()
        ..answer = floor;
      await r.blocks(qrAgainBlocks);
      expect(qrHoldLine(r.c), contains('refused'), reason: 'control');
      expect(r.c.coinDone, isNull);
      expect(qrCoinGoalLine(r.c) ?? '', isNot(contains('The node has it')));
    });

    test('a send the wallet made after merging, taken, and not taken again by a node that has it no more: it is not said any more that the node has it', () async {
      final r = await rig(0xf6, List.filled(10, testShe));
      await r.pay('9.5');
      for (var i = 0; i < 400 && r.c.coinDone == null; i++) {
        await r.mine();
      }
      expect(qrCoinGoalLine(r.c), contains('The node has it'), reason: 'control');
      r.node
        ..restart()
        ..answer = _full;
      await r.blocks(qrAgainBlocks);
      expect(qrCoinGoalLine(r.c) ?? '', isNot(contains('The node has it')));
      expect(r.c.spendable, r.free);
    });

    test('AC-4: a merge of a goal, taken and then refused when it is handed in again: the goal line says that', () async {
      final r = await rig(0xa6, List.filled(10, testShe));
      await r.pay('9.5');
      expect(r.c.waitingTxs, isNotEmpty, reason: 'control');
      expect(qrCoinGoalLine(r.c), isNot(contains('refused')), reason: 'control');
      r.node
        ..restart()
        ..answer = floor;
      await r.blocks(qrAgainBlocks);
      expect(qrCoinGoalLine(r.c), allOf(contains('refused'), contains('may still land')));
    });

    test('restored from the seed while a refused send is held elsewhere: nothing untrue is said, and every figure is the chain\'s, before and after it lands', () async {
      final r = await rig(0x80, [_she('5'), _she('3')]);
      r.node.answer = floor;
      await r.pay('4');
      final t = r.c.handedTxs.single, file = r.saves.last, bytes = r.box!;
      BigInt chain() => testHeld(r.chain.maker);
      Future<void> reopen(Map<String, Object?>? saved, MemoryOutbox box) async {
        r.kill();
        r.box = box;
        r.open(saved);
        await r.round();
        expect(r.c.phase, QrWalletPhase.atTip, reason: 'control');
      }

      void nothingSaid() {
        expect(qrHoldLine(r.c), isNull);
        expect(qrUnfinishedLine(r.c), isNull);
        expect(qrCoinGoalLine(r.c), isNull);
        expect(r.c.lapsedTxs, isEmpty);
      }

      await reopen(null, MemoryOutbox());
      expect(r.c.handedTxs, isEmpty);
      nothingSaid();
      expect(r.c.spendable, chain());
      expect(r.all, chain());
      // A backup of the wallet file: the coins stay held, and nothing is handed in from it.
      await reopen(qrStateForBackup(file).cast<String, Object?>(), MemoryOutbox());
      held(r, t, 'levy_floor');
      await r.blocks(1);
      expect(r.node.asked, hasLength(1));
      r.chain.add(items: [r.node.asked.single]);
      await r.round(const Duration(seconds: 90));
      nothingSaid();
      expect(r.c.handedTxs, isEmpty);
      await reopen(null, MemoryOutbox());
      nothingSaid();
      await r.blocks(17);
      final seed = (spendable: r.c.spendable, all: r.all, landed: landings(r, t));
      expect(seed.spendable, chain());
      expect(seed, (spendable: _she('4') - testLevy, all: _she('4') - testLevy, landed: 1));
      await reopen(file, bytes);
      nothingSaid();
      expect((spendable: r.c.spendable, all: r.all, landed: landings(r, t)), seed);
      expect(testHeld(r.payee), _she('4'));
    });

    test('what no node was given is free at once, as before: a proof that fails, a word of the caller\'s, no link', () async {
      final r = await rig(0x82, coins);
      final all = r.c.spendable!;
      Future<void> free(String why, String expected) async {
        expect(why, expected);
        r.dial = (_) => r.node;
        await r.round();
        expect(r.c.handedTxs, isEmpty);
        expect(r.c.spendable, all);
        expect(r.box!.files, isEmpty);
      }

      await free(await outcome(r.c.pay(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed');
      await free(await outcome(r.c.send(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: r.prove, last: () => throw QrError('withdrawn'))), 'withdrawn');
      r.gate = Completer<void>();
      final paying = outcome(r.c.send(to: r.to, amount: testShe, fee: testLevy, book: testBook, prove: r.prove));
      r.dial = (_) => throw const SocketException('gone');
      await r.c.resume();
      r.gate!.complete();
      await free(await paying, 'qr_send_no_node');
      expect(r.node.asked, isEmpty);
    });

    test('what ends a hand-in that is no word of a node\'s frees nothing either', () async {
      final r = await rig(0x84, coins);
      r.node.reached = (_) => throw StateError('broken');
      try {
        await r.pay('1');
      } catch (_) {}
      r.node.reached = null;
      expect(r.node.asked, hasLength(1), reason: 'control');
      expect(r.c.handedTxs, hasLength(1));
      expect(r.c.spendable, r.free);
      expect(r.c.spendable, lessThan(r.all));
      expect(qrHoldLine(r.c), contains('may still land'));
    });
  });

  group('what the forms say of it', () {
    Future<void> show(WidgetTester t, Widget form) => t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: form))));

    String said(WidgetTester t, String key) {
      final found = find.byKey(Key(key));
      return t.any(found) ? t.widget<Text>(found).data ?? '' : '';
    }

    // Taps `key`, and waits for the hand-in `n` and for what the tap does to be over.
    Future<void> tap(WidgetTester t, _Rig r, String key, int n) async {
      Future<void> turn() async {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await t.pump(const Duration(milliseconds: 20));
      }

      await t.ensureVisible(find.byKey(Key(key)));
      await t.pump();
      await t.tap(find.byKey(Key(key)));
      while (r.node.asked.length <= n) {
        await turn();
      }
      expect(r.node.asked, hasLength(n + 1), reason: 'control');
      for (var i = 0; i < 20; i++) {
        await turn();
      }
    }

    testWidgets('FUX-R16-3: the Send form does not say that no node has taken it when the node says that it has one that spends the same', (t) async {
      late _Rig r;
      await t.runAsync(() async => r = await rig(0xf6, coins));
      r.node.answer = const QrSubmitAnswer(false, 'double_spend');
      await show(t, QrSendPanel(controller: r.c, book: testBook, prove: r.prove));
      await t.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(r.to));
      await t.enterText(find.byKey(const Key('flow-amount')), '1');
      await t.pump();
      await tap(t, r, 'flow-send', 0);
      expect(said(t, 'coin-hold'), contains('already has'), reason: 'control');
      expect(said(t, 'flow-send-result'), allOf(isNotEmpty, isNot(contains('No node has taken')), isNot(contains('hands it in again by itself'))));
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    // Fails when a line of a form does not go once a node has refused what it says the node has.
    testWidgets('AC-2 / FUX-U9-4: that the node has a send is not said any more once it is refused when it is handed in again', (t) async {
      late _Rig r;
      await t.runAsync(() async => r = await rig(0xaa, coins));
      await show(t, QrSendPanel(controller: r.c, book: testBook, prove: r.prove));
      await t.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(r.to));
      await t.enterText(find.byKey(const Key('flow-amount')), '1');
      await t.pump();
      await tap(t, r, 'flow-send', 0);
      expect(said(t, 'flow-send-result'), contains('The node has it'), reason: 'control');
      r.node
        ..restart()
        ..answer = const QrSubmitAnswer(false, 'levy_floor');
      await t.runAsync(() => r.blocks(qrAgainBlocks));
      await t.pump();
      expect(said(t, 'coin-hold'), contains('refused'));
      expect(said(t, 'flow-send-result'), isNot(contains('The node has it')));
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    testWidgets('AC-3: the Lock form says of a lock a node refused that it may still land, and not to ask for it again', (t) async {
      late _Rig r;
      await t.runAsync(() async => r = await rig(0xac, [_she('8')]));
      r.node.answer = const QrSubmitAnswer(false, 'levy_floor');
      await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
      await tap(t, r, 'reserve-lock', 0);
      expect(said(t, 'reserve-lock-status'), allOf(kQrVortexRefused, contains('may still land'), contains('Do not ask for it again')));
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    // Fails when a press of Vote says of every stop that nothing of it went.
    for (final (i, (reason, boxed)) in const [('malformed', true), ('replace_limit', true), ('wallet_submit_off', true), ('wallet_submit_off', false)].indexed) {
      testWidgets('VS-U9-1 / FUX-U9-1: a vote made again and not taken ($reason${boxed ? '' : ', no byte store'}) is not said not to be sent', (t) async {
        late _Rig r;
        await t.runAsync(() async {
          r = await locked(0xae + 2 * i, lose: {1}, drops: {1}, boxed: boxed);
          await vote(r, 'up');
        });
        r.node.answer = QrSubmitAnswer(false, reason);
        await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
        await tap(t, r, 'reserve-vote-submit', 2);
        expect(said(t, 'reserve-vote-status'), allOf(contains('may still land'), isNot(contains('not sent')), isNot(contains('Nothing was sent'))));
        await t.pumpWidget(const SizedBox());
        r.kill();
      });
    }

    // Fail when the fault of a press of Vote goes by another rule than that of a stake claim.
    for (final (i, (what, unit)) in const [('no block can take either any more', 0), ('the first is in a block', 0), ('the second is in a block', 0), ('the second is in a block, of a lock with two votes', 1)].indexed) {
      testWidgets('VS-U10-1 / FUX-U10-1: a vote made again and refused: that one of the two may still land is not said any more once $what', (t) async {
        late _Rig r;
        await t.runAsync(() async {
          r = await locked(0xd6 + 2 * i, lose: {1}, drops: {1}, unit: unit);
          await vote(r, 'up');
        });
        r.node.answer = const QrSubmitAnswer(false, 'malformed');
        await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
        await tap(t, r, 'reserve-vote-submit', 2);
        expect(said(t, 'reserve-vote-status'), contains('may still land'), reason: 'control');
        final first = r.c.handedTxs.single;
        Future<void> over() async {
          await t.pump();
          expect(r.c.sync.ledger.locks.voteEpoch, isNotNull, reason: 'control: the ballot is open');
          expect(said(t, 'reserve-vote-status'), isNot(contains('may still land')));
        }

        if (i == 0) {
          await t.runAsync(() => r.lapse(first));
        } else {
          await t.runAsync(() async {
            r.chain.add(items: [r.node.asked[i == 1 ? 1 : 2]]);
            await r.round(const Duration(seconds: 90));
          });
          await over();
          await t.runAsync(() => r.blocks(80));
        }
        await over();
        await t.pumpWidget(const SizedBox());
        r.kill();
      });
    }

    // Fails when the fault of a press of Vote is not over for good: another branch brings it back.
    testWidgets('VS-U10-1: what a press of Vote said of a hand-in that landed does not come back with a branch that does not have it', (t) async {
      late _Rig r;
      await t.runAsync(() async {
        r = await locked(0xe8, lose: {1}, drops: {1});
        await vote(r, 'up');
      });
      r.node.answer = const QrSubmitAnswer(false, 'malformed');
      await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
      await tap(t, r, 'reserve-vote-submit', 2);
      expect(said(t, 'reserve-vote-status'), contains('may still land'), reason: 'control');
      final before = r.chain.height;
      await t.runAsync(() async {
        r.chain.add(items: [r.node.asked[1]]);
        await r.round(const Duration(seconds: 90));
      });
      await t.pump();
      expect(r.c.sync.ledger.locks.live.single.cast.first, 1, reason: 'control: it is in a block');
      expect(said(t, 'reserve-vote-status'), isNot(contains('may still land')));
      final maker = testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[0] = r.seed)), other = TestChain([maker], r.chain.genesis, quiet: true);
      for (final b in r.chain.blocks.take(before)) {
        expect(maker.addBlock(other.height + 1, b.header, b.served).ok, isTrue, reason: 'control');
        other.blocks.add(b);
      }
      other.empty(before + 4);
      final node = _Node(other)..answer = _full;
      r.served.add(other);
      r.dial = (_) => node;
      await t.runAsync(() async {
        await r.c.resume();
        await r.round(const Duration(minutes: 5));
      });
      await t.pump();
      expect((r.c.sync.ledger.height, r.c.sync.ledger.locks.live.single.cast.first), (before + 4, 0), reason: 'control: that block is gone');
      expect(qrHoldLine(r.c), contains('may still land'), reason: 'control: it is said there');
      expect(said(t, 'reserve-vote-status'), isNot(contains('may still land')));
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    // Fails when a form goes by what a node said before.
    testWidgets('that the node has a send is not said any more once it has it no more and does not take it again', (t) async {
      late _Rig r;
      await t.runAsync(() async => r = await rig(0xde, coins));
      await show(t, QrSendPanel(controller: r.c, book: testBook, prove: r.prove));
      await t.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(r.to));
      await t.enterText(find.byKey(const Key('flow-amount')), '1');
      await t.pump();
      await tap(t, r, 'flow-send', 0);
      expect(said(t, 'flow-send-result'), contains('The node has it'), reason: 'control');
      r.node
        ..restart()
        ..answer = _full;
      await t.runAsync(() => r.blocks(qrAgainBlocks));
      await t.pump();
      expect(r.node.asked, hasLength(2), reason: 'control');
      expect(said(t, 'flow-send-result'), isNot(contains('The node has it')));
      expect(r.c.handedTxs, hasLength(1));
      expect(r.c.spendable, r.free);
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    // Fails when the line of a form does not know the record the refused hand-in is kept with.
    for (final (i, lands) in const ['the first', 'the second'].indexed) {
      testWidgets('WH-U9-3: a withdrawal made again and refused: that one of the two may still land is not said any more once $lands is in a block', (t) async {
        late _Rig r;
        await t.runAsync(() async {
          r = await locked(0xb6 + 2 * i);
          bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
          bool ready() => !due() && r.c.sync.ledger.locks.live.single.unlock <= r.c.sync.ledger.locks.nextEpoch;
          for (var n = 0; n < 80 && !ready(); n++) {
            if (due()) {
              expect(await outcome(r.c.reserve(mode: 'claim', lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove)), 'done', reason: 'control');
              r.node.mine();
            }
            r.chain.empty(r.chain.height + 17);
            await r.round(const Duration(minutes: 25));
          }
          expect(ready(), isTrue, reason: 'control');
        });
        final n = r.node.asked.length;
        r.node
          ..lose = {n}
          ..drops = {n};
        await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
        await tap(t, r, 'reserve-withdraw', n);
        r.node.answer = const QrSubmitAnswer(false, 'levy_floor');
        await tap(t, r, 'reserve-withdraw', n + 1);
        expect(said(t, 'reserve-withdraw-status'), contains('may still land'), reason: 'control');
        await t.runAsync(() async {
          await r.round();
          r.chain.add(items: [r.node.asked[n + i]]);
          await r.round(const Duration(seconds: 90));
        });
        await t.pump();
        expect(r.c.sync.ledger.locks.live, isEmpty, reason: 'control');
        expect(said(t, 'reserve-withdraw-status'), isNot(contains('may still land')));
        await t.pumpWidget(const SizedBox());
        r.kill();
      });
    }

    // The form, the hold line and the Vote tab go by one mark: that a node has the earlier one.
    for (final (i, (kind, what)) in const [('claim', 'a stake claim'), ('withdraw', 'a withdrawal')].indexed) {
      testWidgets('CA11-2 / VS-U11-1 / FUX-U11-1: once a node does not take the earlier $kind, the form does not say to wait for its block', (t) async {
        late _Rig r;
        await t.runAsync(() async {
          r = await locked(0x4a + 2 * i);
          bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
          bool ready() => kind == 'claim' ? due() : !due() && r.c.sync.ledger.locks.live.single.unlock <= r.c.sync.ledger.locks.nextEpoch;
          for (var n = 0; n < 80 && !ready(); n++) {
            if (due()) {
              expect(await outcome(r.c.reserve(mode: 'claim', lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove)), 'done', reason: 'control');
              r.node.mine();
            }
            r.chain.empty(r.chain.height + 17);
            await r.round(const Duration(minutes: 25));
          }
          expect(ready(), isTrue, reason: 'control');
        });
        final n = r.node.asked.length;
        r.node.lose = {n};
        await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
        await tap(t, r, 'reserve-$kind', n);
        r.node.answer = const QrSubmitAnswer(false, 'mempool_conflict');
        await tap(t, r, 'reserve-$kind', n + 1);
        expect(said(t, 'reserve-$kind-status'), contains('Wait until its block'), reason: 'control');
        r.node
          ..restart()
          ..answer = _full;
        await t.runAsync(() => r.blocks(qrAgainBlocks));
        await t.pump();
        expect(qrHoldLine(r.c), contains('has not taken $what yet'), reason: 'control');
        expect(said(t, 'reserve-$kind-status'), isNot(contains('Wait until its block')));
        await t.pumpWidget(const SizedBox());
        r.kill();
      });
    }

    testWidgets('FUX-R16-3: the Lock form does not say that it is handed in again once its terms have moved', (t) async {
      late _Rig r;
      await t.runAsync(() async {
        r = await locked(0xf8);
        r.chain.empty(r.chain.height + r.c.sync.ledger.locks.epochBlocksLeft! - 30);
        await r.round(const Duration(hours: 12));
        expect(r.c.sync.ledger.locks.epochBlocksLeft, 30, reason: 'control');
      });
      r.node.answer = _full;
      await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
      await tap(t, r, 'reserve-lock', 1);
      await t.runAsync(() async {
        // Handed in once more in between, so a node may have it when the terms move.
        await r.blocks(1);
        r.chain.empty(r.chain.height + 29);
        await r.round(const Duration(minutes: 45));
      });
      await t.pump();
      expect(said(t, 'coin-hold'), contains('does not hand it in again'), reason: 'control');
      expect(said(t, 'reserve-lock-status'), isNot(contains('hands it in again by itself')));
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    testWidgets('VS-R17-3 / FUX-R17-1: under Stake claim and Withdraw it is not said that a line below says how it stands: that line is above', (t) async {
      for (final (i, mode) in const ['claim', 'withdraw'].indexed) {
        late _Rig r;
        await t.runAsync(() async {
          r = await locked(0x1e + 2 * i);
          bool due() => r.c.sync.ledger.locks.claimDue(r.c.sync.ledger.locks.live.single);
          bool closed() => r.c.sync.ledger.locks.live.single.unlock > r.c.sync.ledger.locks.nextEpoch;
          bool ready() => mode == 'claim' ? due() : !due() && !closed();
          for (var i = 0; i < 80 && !ready(); i++) {
            if (due()) {
              expect(await outcome(r.c.reserve(mode: 'claim', lock: lockOf(r), fee: testLevy, book: testBook, prove: r.prove)), 'done', reason: 'control');
              r.node.mine();
            }
            r.chain.empty(r.chain.height + 17);
            await r.round(const Duration(minutes: 25));
          }
          expect(ready(), isTrue, reason: 'control');
        });
        r.node.answer = _full;
        await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
        await tap(t, r, 'reserve-$mode', r.node.asked.length);
        final status = find.byKey(Key('reserve-$mode-status')), hold = find.byKey(const Key('coin-hold'));
        expect(said(t, 'coin-hold'), contains(mode == 'claim' ? 'a stake claim' : 'a withdrawal'), reason: 'control');
        expect(t.getTopLeft(hold).dy, lessThan(t.getTopLeft(status).dy), reason: 'control');
        expect(t.getTopLeft(hold).dy, lessThan(t.getTopLeft(find.text('Stake claim').first).dy));
        expect(said(t, 'reserve-$mode-status'), allOf(contains('No node has said yes'), contains('above Stake claim'), isNot(contains('line below'))));
        await t.pumpWidget(const SizedBox());
        r.kill();
      }
    });

    testWidgets('FUX-R16-4: a vote no node has taken is not said to be sent with no answer', (t) async {
      late _Rig r;
      await t.runAsync(() async => r = await locked(0xfa));
      r.node.answer = _full;
      await show(t, QrVortexPanel(controller: r.c, book: testBook, prove: r.prove));
      await tap(t, r, 'reserve-vote-submit', 1);
      expect(said(t, 'coin-hold'), contains('has not taken'), reason: 'control');
      expect(said(t, 'reserve-vote-status'), allOf(contains('No node has said yes'), isNot(contains('did not answer')), isNot(contains('was sent'))));
      expect(said(t, 'reserve-vote-fault'), isEmpty);
      await t.pumpWidget(const SizedBox());
      r.kill();
    });

    test('FUX-R16-8: that swiping the wallet away stops it is not said of a vote the wallet proves by itself: it is cast after the next open', () async {
      final r = await locked(0xfc, unit: 1);
      final casting = await provesSecond(r);
      expect(r.c.handedTxs.where((h) => h.state == QrHandedState.building), hasLength(1), reason: 'control');
      expect(r.saves.last['unfinished'], isNull, reason: 'control');
      expect(qrProofPhoneLine(r.c), isNull);
      r.gate!.complete();
      r.gate = null;
      await casting.over;
      // Of a send the user asked for it is.
      r.gate = Completer<void>();
      final proofs = r.proofs, paying = r.pay('1');
      await r.until(() => r.proofs == proofs + 1);
      expect(qrProofPhoneLine(r.c), kQrProofPhoneLine);
      r.gate!.complete();
      r.gate = null;
      await paying;
    });
  });

  group('the user sees at open', () {
    final seed = Uint8List.fromList(List<int>.filled(32, 7));
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);

    // The app's chain at block 25, on which the wallet holds 5 SHE and 2 SHE, both Spendable.
    TestChain funded() {
      final notes = [_she('5'), two];
      final file = testShares(QrWalletKeys.fromSeed(seed), notes.length, 0x61);
      final maker = QrWalletLedger(keys: QrWalletKeys.fromSeed(seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: net.reserve, book: net.book)
        ..importMinedShares(file.text);
      final chain = TestChain([maker], net.genesis, quiet: true)..empty(9);
      chain.add(credits: [
        for (var i = 0; i < notes.length; i++) {'amount': notes[i] + kQrSendLevy, 'commitment': file.cms[i]},
      ]);
      chain.add(items: [
        for (var i = 0; i < notes.length; i++) qrBuildClaim(ledger: maker, fee: kQrSendLevy, book: net.book, positions: [i]).wireItem(Uint8List(0)),
      ]);
      return chain..empty(25);
    }

    Future<bool> until(WidgetTester t, bool Function() done) async {
      final from = StackTrace.current;
      for (var i = 0; !done(); i++) {
        if (i == 1500) printOnFailure('a long wait at\n$from');
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        expect(t.takeException(), isNull);
      }
      return true;
    }

    Future<void> tab(WidgetTester t, int i) async {
      await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(i));
      await t.pump();
    }

    Future<void> app(WidgetTester t, ShearSession session, _Node node, Future<Uint8List> Function(Map<String, Object?> inputs) prove) async {
      final now = net.genesis.timeMs + BigInt.from(86400000);
      await t.pumpWidget(ShearWalletApp(
        key: UniqueKey(),
        session: session,
        ledger: ShearLedger()..bindIdentity(session.identity!),
        startUnlocked: true,
        skipPoolSync: true,
        hostAndroid: true,
        newChain: true,
        qrConnect: (_) async => node,
        qrHash: (_) => Uint8List(32)..[31] = 1,
        qrNowMs: () => now,
        qrProve: prove,
      ));
      expect(await until(t, () => t.any(find.byType(NavigationBar))), isTrue, reason: 'control: the shell is drawn');
      await tab(t, 1);
      final press = find.byKey(const Key('flow-send'));
      expect(await until(t, () => t.any(press) && t.widget<FilledButton>(press).onPressed != null), isTrue, reason: 'control: at the tip');
    }

    // The app is closed, and the wallet is read from its file as another start would.
    Future<ShearSession> closed(WidgetTester t, File store) async {
      expect(await until(t, () => ShearSession.debugPersistIdle(store)), isTrue);
      await t.pumpWidget(const SizedBox.shrink());
      expect(await until(t, () => ShearSession.debugPersistIdle(store)), isTrue);
      final next = ShearSession(store: store);
      await t.runAsync(() async {
        await next.loadOrCreate();
        await next.unlock('test-pass-1');
      });
      return next;
    }

    Future<ShearSession> first(WidgetTester t) async {
      await t.binding.setSurfaceSize(const Size(1200, 2800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final dir = Directory.systemTemp.createTempSync('qr-outbox-app-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await t.runAsync(() async {
        await session.loadOrCreate();
        session.identity = createIdentity(seed);
        session.qrNodes = const ['devnode.example:30604'];
        await session.setPassword('test-pass-1');
      });
      return session;
    }

    Future<void> send(WidgetTester t) async {
      final to = qrEncodePayCode(qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x33), addressIndex: 0));
      await t.enterText(find.byKey(const Key('flow-to')), to);
      await t.enterText(find.byKey(const Key('flow-amount')), '1');
      await t.pump();
      await t.ensureVisible(find.byKey(const Key('flow-send')));
      await t.pump();
      await t.tap(find.byKey(const Key('flow-send')));
      await t.pump();
    }

    testWidgets('rule 6: a wallet closed while a send was proved says at open that it was not sent; Dismiss takes the line away for good', (t) async {
      final session = await first(t);
      final node = _Node(funded());
      final never = Completer<Uint8List>();
      var proofs = 0;
      Future<Uint8List> prove(Map<String, Object?> inputs) {
        proofs += 1;
        return never.future;
      }

      await app(t, session, node, prove);
      await send(t);
      expect(await until(t, () => proofs == 1), isTrue, reason: 'control');
      expect(find.textContaining('swipe'), findsWidgets, reason: 'rule 8: on a phone it says what closing does');
      var next = await closed(t, session.store);
      await app(t, next, node, prove);
      final line = find.byKey(const Key('coin-unfinished'));
      expect(line, findsOneWidget);
      expect(t.widget<Text>(line).data, allOf(contains('a send of 1 SHE'), contains('not sent')));
      expect(find.byKey(const Key('coin-hold')), findsNothing);
      await tab(t, 0);
      expect(find.byKey(const Key('coin-unfinished')), findsOneWidget, reason: 'on the first page too');
      await t.ensureVisible(find.byKey(const Key('coin-unfinished-dismiss')));
      await t.pump();
      await t.tap(find.byKey(const Key('coin-unfinished-dismiss')));
      expect(await until(t, () => !t.any(line)), isTrue);
      next = await closed(t, session.store);
      await app(t, next, node, prove);
      expect(line, findsNothing);
      expect(proofs, 1);
      expect(node.asked, isEmpty);
      await closed(t, session.store);
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('rule 4: a wallet closed after a hand-in with no answer hands the very same bytes in at the next open, from its own files', (t) async {
      final session = await first(t);
      final node = _Node(funded(), lose: {0}, drops: {0});
      var proofs = 0;
      Future<Uint8List> prove(Map<String, Object?> inputs) async => Uint8List.fromList([proofs += 1, 2, 3]);

      await app(t, session, node, prove);
      await send(t);
      expect(await until(t, () => node.asked.isNotEmpty), isTrue, reason: 'control');
      final next = await closed(t, session.store);
      await app(t, next, node, prove);
      expect(await until(t, () => node.asked.length > 1), isTrue);
      expect(node.askedBytes.toSet(), hasLength(1));
      expect(proofs, 1);
      expect(await until(t, () => !t.any(find.byKey(const Key('coin-hold')))), isTrue, reason: 'the node has it');
      expect(find.byKey(const Key('coin-unfinished')), findsNothing);
      await closed(t, session.store);
    }, timeout: const Timeout(Duration(minutes: 5)));

    // Fails when _qrAddNode does not call dialAnew: the wallet then waits out the dial of the first node.
    testWidgets('CA-R16-F6: a node added in the app while another does not open its link is dialled at once, and followed', (t) async {
      final session = await first(t);
      final node = _Node(funded());
      final dialled = <String>[];
      final now = net.genesis.timeMs + BigInt.from(86400000);
      await t.pumpWidget(ShearWalletApp(
        key: UniqueKey(),
        session: session,
        ledger: ShearLedger()..bindIdentity(session.identity!),
        startUnlocked: true,
        skipPoolSync: true,
        hostAndroid: true,
        newChain: true,
        qrConnect: (a) async {
          dialled.add(a.host);
          if (a.host != 'second.example') await Completer<void>().future;
          return node;
        },
        qrHash: (_) => Uint8List(32)..[31] = 1,
        qrNowMs: () => now,
        qrProve: (_) async => Uint8List(3),
      ));
      expect(await until(t, () => t.any(find.byType(NavigationBar)) && dialled.isNotEmpty), isTrue, reason: 'control');
      await tab(t, 5);
      final choice = find.byKey(const Key('qr-node-choice'));
      expect(await until(t, () => t.any(choice)), isTrue, reason: 'control');
      await t.ensureVisible(choice);
      await t.pump();
      await t.tap(choice);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(find.text('My own node').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.enterText(find.byKey(const Key('qr-node-field')), 'second.example:30604');
      // Just after another dial began, so that its wait is not over by itself in the next second.
      final before = dialled.length;
      expect(await until(t, () => dialled.length > before), isTrue, reason: 'control: dialled again');
      expect(dialled, isNot(contains('second.example')), reason: 'control');
      await t.ensureVisible(find.byKey(const Key('qr-node-add')));
      await t.pump();
      await t.tap(find.byKey(const Key('qr-node-add')));
      // At once: no time goes by on the wallet's clock meanwhile.
      while (dialled.last != 'second.example') {
        await t.pump();
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      await tab(t, 1);
      final press = find.byKey(const Key('flow-send'));
      expect(await until(t, () => t.any(press) && t.widget<FilledButton>(press).onPressed != null), isTrue, reason: 'it is followed, to the tip');
      await closed(t, session.store);
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('rule 1: the Closure page says that a wallet restored from a backup hands in nothing the old device had not finished', (t) async {
      final session = await first(t);
      await app(t, session, _Node(funded()), (_) async => Uint8List(3));
      await tab(t, 5);
      final line = find.byKey(const Key('closure-restore-unsent'));
      final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
      expect(await until(t, () => t.any(list)), isTrue, reason: 'control');
      for (var i = 0; i < 60 && !t.any(line); i++) {
        await t.drag(list, const Offset(0, -400));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(line, findsOneWidget);
      expect(t.widget<Text>(line).data, allOf(contains('restored from a backup'), contains('does not hand in again'), contains('Check History')));
      await closed(t, session.store);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
