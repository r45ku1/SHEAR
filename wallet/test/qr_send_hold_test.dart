// How long the wallet holds the coins of a transaction it built and handed in when no block brings
// it (Owner decision, 22 Dec 2026, option A). A block takes such a transaction until its anchor is
// too deep: the anchor's height and qrAnchorMaxDepth (crypto/qr/ledger.js anchorHeights). Built at
// height 25 it names the anchor after block 16, so block 89 is the last that can hold it. Until then
// its coins stay out of Spendable and the wallet says that it may still land; only after that are
// they free, and only then is it said that it was not sent.
//
// An anchor is known by its root: while the chain adds no note the later anchors have the same one, and
// the transaction can be mined for longer. The chain of these cases has a stranger's transaction at
// every anchor height, but where a case makes a quiet one (f). The holds are in the wallet file (g).
//
// Over the real QrWalletController and QrWalletSync, with blocks the test makes
// (support/qr_test_chain.dart) and a stand-in node and prover. Every case here builds with the code of
// before the change, so each one that fails there fails on what the wallet does, not on a name it
// lacks. The cases of the group `guards` name the change each fails on.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart' show qrPayMaxTxs;
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode, qrEncodePayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_send_panel.dart' show QrSendPanel, qrParseShe, qrSendFaultLine;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show QrVortexPanel;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrWalletLedger, qrAnchorMaxDepth, qrNewestAnchor;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_test_chain.dart';

BigInt _she(String text) => qrParseShe(text)!;

/// The last block that can hold a send, a lock or a merge built at the height `built`, by the chain's
/// own rule: the newest anchor the block after it may use, and the deepest an anchor may lie.
int _lastOf(int built) => qrNewestAnchor(built + 1)! + qrAnchorMaxDepth;

typedef _Prove = Future<Uint8List> Function(Map<String, Object?> inputs);

/// A stand-in node. The answers to its hand-ins numbered in [lose] (from 0) never get back; it has
/// those transactions all the same, but for the ones numbered in [drops]. When [gone] is set the link
/// drops at the next read of headers.
class _RigNode extends TestNode {
  _RigNode(super.chain, {this.lose = const {}, this.drops = const {}});
  final Set<int> lose;
  final Set<int> drops;
  bool gone = false;

  @override
  Future<List<Uint8List>> headers(int from) async => gone ? throw const SocketException('reset') : await super.headers(from);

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

  // A wallet with one coin of each of `coins`, all under an anchor at block 25; `saved` is a coin goal
  // as a wallet file holds it.
  _Wallet wallet(List<BigInt> coins, {required int seed, Set<int> lose = const {}, Set<int> drops = const {}, Object? saved, _Prove prove = testProve, bool quiet = false}) {
    final keys = keysOf(seed);
    final payee = testLedger(keysOf(seed + 1));
    final chain = testChainWith(keys, coins, others: [payee], quiet: quiet);
    final node = _RigNode(chain, lose: lose, drops: drops);
    final saves = <Map<String, Object?>>[];
    final c = testController(testSync(keys), node, save: (s) async => saves.add(s), saved: saved, pick: (_) => 0, prove: prove);
    addTearDown(c.dispose);
    return (chain: chain, node: node, c: c, payee: payee, to: qrMainPayCode(keysOf(seed + 1), addressIndex: 0), saves: saves);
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

  // Empty blocks up to `height`, and a round there.
  Future<void> at(_Wallet w, int height) async {
    w.chain.empty(height);
    await w.c.round();
    expect(w.c.sync.ledger.height, height, reason: 'control');
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 2000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: 'control: waited for');
  }

  final two = testShe * BigInt.two;
  const built = 25;
  final last = _lastOf(built);

  // A 'send' goal as a wallet file holds it, its merging done: the next round sends it.
  Map<String, Object?> sendGoal(int seed, BigInt amount) => {
        'kind': 'send',
        'need': (amount + testLevy * BigInt.from(qrPayMaxTxs)).toString(),
        'fee': testLevy.toString(),
        'steps': 1,
        'step': 1,
        'amount': amount.toString(),
        'to': qrEncodePayCode(qrMainPayCode(keysOf(seed + 1), addressIndex: 0)),
        'waiting': <String>[],
      };

  test('control: a send built at height 25 can be mined up to block 89', () => expect(last, 89));

  // ---- (a) the coins are held until the last block that can hold it ----

  for (final (i, answered) in const [false, true].indexed) {
    final how = answered ? 'the node took and no block brings' : 'got no answer';
    test('(a) the coins of a send that $how stay out of Spendable up to its last block, and are free the block after', () async {
      final w = wallet([two, two], seed: 0x10 + 2 * i, lose: answered ? const {} : {0}, drops: {0});
      await w.c.round();
      expect(w.c.spendable, two + two, reason: 'control');
      expect(await pay(w, '0.5'), answered ? 'done' : 'qr_wallet_timeout', reason: 'control');
      expect(w.c.spendable, two, reason: 'at once');
      for (final height in [built + 40, built + 41, last - 1, last]) {
        await at(w, height);
        expect(w.c.spendable, two, reason: 'block $height: a block may still hold it, or has just been read');
        expect(w.c.handedTxs, hasLength(1), reason: 'block $height');
      }
      await at(w, last + 1);
      expect(w.c.spendable, two + two);
      expect(w.c.handedTxs, isEmpty);
    });
  }

  test('(a) a second send while the first may still land is paid with other coins, or not at all', () async {
    final w = wallet([two, two], seed: 0x14, lose: {0}, drops: {0});
    await w.c.round();
    expect(await pay(w, '0.5'), 'qr_wallet_timeout', reason: 'control');
    final first = w.c.handedTxs.map((t) => t.spent).toList();
    expect(first, hasLength(1));
    await at(w, built + 41);
    expect(await pay(w, '3'), 'qr_spend_funds', reason: 'two of the four SHE are not there to spend');
    expect(await pay(w, '0.5'), 'done');
    expect(w.c.handedTxs, hasLength(2));
    expect(w.c.handedTxs.last.spent, isNot(contains(first.single.single)));
  });

  // ---- (b) mined at the last block ----

  for (final (i, answered) in const [false, true].indexed) {
    test('(b) mined in its last block, a send that ${answered ? 'the node took' : 'got no answer'} is a send that went: counted once, and never said not to be sent', () async {
      final w = wallet([two, two], seed: 0x16 + 2 * i, lose: answered ? const {} : {0});
      await w.c.round();
      expect(await pay(w, '0.5'), answered ? 'done' : 'qr_wallet_timeout', reason: 'control');
      expect(w.node.handed, hasLength(1), reason: 'control: the node has it');
      await at(w, last - 1);
      expect(w.c.spendable, two, reason: 'not free one block before it lands');
      w.node.mine();
      await w.c.round();
      expect(w.c.sync.ledger.height, last, reason: 'control');
      expect(testHeld(w.payee), _she('0.5'), reason: 'the payee has it, once');
      final left = two + two - _she('0.5') - testLevy;
      expect(testHeld(w.c.sync.ledger), left);
      expect(w.c.spendable, two);
      expect(w.c.pending, left - two, reason: 'the change is the chain\'s, and counted there only');
      expect(w.c.pendingChange, BigInt.zero);
      expect(w.c.handedTxs, isEmpty);
      expect(w.c.waitingLost, 0);
      // An anchor holds the change: Spendable is what a fresh restore of the seed shows.
      await at(w, last + 17);
      expect(w.c.spendable, left);
      expect(w.c.spendable, w.c.sync.ledger.spendable);
    });
  }

  // ---- (c) what the form says ----

  // Tap a control and wait until `done`, and for what it does to be over (as in round 8).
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

  testWidgets('(c) the Send form says until when a send with no answer may still land, and that it was not sent only after that', (tester) async {
    final w = wallet([two, two], seed: 0x20, lose: {0}, drops: {0});
    await tester.runAsync(() => w.c.round());
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.5');
    await tester.pump();
    await tap(tester, 'flow-send', () => w.node.asked.isNotEmpty);
    expect(said(tester, 'flow-send-result'), contains('may still land'));
    final line = said(tester, 'coin-hold');
    expect(line, contains('may still land'));
    expect(line, contains('0.5'));
    expect(line, contains('block $last'));
    expect(line, contains('about ${((last - built) * 3 + 1) ~/ 2} minutes'));
    expect(tester.widget<TextField>(find.byKey(const Key('flow-amount'))).controller!.text, isEmpty,
        reason: 'no filled form that would pay a second time, from other coins');
    for (final height in [built + 41, last]) {
      await go(tester, w, height);
      expect(said(tester, 'coin-hold'), contains('may still land'), reason: 'block $height');
      expect(find.textContaining('was not sent'), findsNothing, reason: 'block $height');
    }
    await go(tester, w, last + 1);
    expect(said(tester, 'coin-hold'), contains('was not sent'));
    expect(find.textContaining('may still land'), findsNothing);
    // It is news until the user sends again.
    await tester.runAsync(() async => expect(await pay(w, '0.5'), 'done', reason: 'control'));
    await tester.pump();
    expect(said(tester, 'coin-hold'), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('(c) a send the node took and no block brought is said not to be sent once no block can hold it, and not before', (tester) async {
    final w = wallet([two, two], seed: 0x22);
    await tester.runAsync(() async {
      await w.c.round();
      expect(await pay(w, '0.5'), 'done', reason: 'control');
    });
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    await go(tester, w, last);
    expect(find.textContaining('was not sent'), findsNothing);
    await go(tester, w, last + 1);
    expect(said(tester, 'coin-hold'), contains('was not sent'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('(c) once it has landed nothing is said to be on its way or not to be sent', (tester) async {
    final w = wallet([two, two], seed: 0x24, lose: {0});
    await tester.runAsync(() => w.c.round());
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(w.to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.5');
    await tester.pump();
    await tap(tester, 'flow-send', () => w.node.asked.isNotEmpty);
    expect(said(tester, 'coin-hold'), contains('may still land'), reason: 'control');
    await tester.runAsync(() async {
      w.node.mine();
      await w.c.round();
    });
    await tester.pump();
    expect(said(tester, 'coin-hold'), isNull);
    expect(find.textContaining('may still land'), findsNothing);
    await go(tester, w, last + 1);
    expect(find.textContaining('was not sent'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('(c) away from the tip the line gives no amount, no block and no minutes', (tester) async {
    final w = wallet([two, two], seed: 0x26, lose: {0}, drops: {0});
    await tester.runAsync(() async {
      await w.c.round();
      await pay(w, '0.5');
    });
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    expect(said(tester, 'coin-hold'), contains('block $last'), reason: 'control: at the tip it does');
    w.node.gone = true;
    w.chain.empty(28);
    await tester.runAsync(() => w.c.round());
    await tester.pump();
    expect(w.c.phase, isNot(QrWalletPhase.atTip), reason: 'control');
    final line = said(tester, 'coin-hold');
    expect(line, contains('may still land'));
    for (final words in const [' SHE', 'block 8', 'minutes']) {
      expect(line, isNot(contains(words)));
    }
    await tester.pumpWidget(const SizedBox());
  });

  test('(c) the send the wallet makes by itself after merging: may still land until its last block, and only then that nothing of it went', () async {
    final w = wallet([two, two], seed: 0x28, lose: {0}, drops: {0}, saved: sendGoal(0x28, _she('0.5')));
    await w.c.round();
    expect(w.node.asked, hasLength(1), reason: 'control: it was handed in');
    for (final height in [built + 41, last]) {
      await at(w, height);
      expect(qrCoinGoalLine(w.c), contains('may still land'), reason: 'block $height');
      expect(w.c.spendable, two, reason: 'block $height');
    }
    await at(w, last + 1);
    expect(qrCoinGoalLine(w.c), isNot(contains('may still land')));
    expect(qrCoinGoalLine(w.c), contains('Nothing of it went'));
    expect(w.c.spendable, two + two);
  });

  test('(c) a part or a merge with no answer is said to be one that may still land, never one that was not sent', () {
    for (final line in [qrSendFaultLine('qr_pay_partial:40000000000:qr_send_timeout'), qrCoinFaultLine('qr_goal_partial:40000000000:qr_send_timeout')]) {
      expect(line, contains('may still land'));
      expect(line, isNot(contains('rest was not sent')));
      expect(line, contains('nothing after it was sent'));
    }
    final merge = qrCoinFaultLine('qr_merge_failed:qr_wallet_timeout');
    expect(merge, contains('may still land'));
    expect(merge, isNot(contains('did not go')));
    expect(merge, contains('what you asked for was not sent or locked'));
  });

  // ---- (d) a lock and a merge ----

  testWidgets('(d) a lock with no answer: held up to its last block, and said not to be made only after it', (tester) async {
    final four = two + two;
    final w = wallet([four, two], seed: 0x30, lose: {0}, drops: {0});
    await tester.runAsync(() => w.c.round());
    await pump(tester, QrVortexPanel(controller: w.c, book: testBook, prove: testProve));
    await tap(tester, 'reserve-lock', () => w.node.asked.isNotEmpty);
    expect(said(tester, 'coin-hold'), allOf(contains('may still land'), contains('lock'), contains('block $last')));
    for (final height in [built + 41, last]) {
      await go(tester, w, height);
      expect(w.c.spendable, two, reason: 'block $height');
      expect(find.textContaining('was not made'), findsNothing, reason: 'block $height');
    }
    await go(tester, w, last + 1);
    expect(w.c.spendable, four + two);
    expect(said(tester, 'coin-hold'), contains('was not made'));
    expect(find.textContaining('may still land'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (i, answered) in const [false, true].indexed) {
    test('(d) a merging step that ${answered ? 'the node took' : 'got no answer'} is waited for up to its last block, its coins held, and made again only after it', () async {
      final small = _she('0.6');
      final w = wallet([two, small, small], seed: 0x32 + 2 * i, lose: answered ? const {} : {0}, drops: {0});
      await w.c.round();
      await lockPi(w);
      expect(w.node.asked, hasLength(1), reason: 'control: one merge');
      w.node.handed.clear();
      expect(w.c.coinGoal?.heldUntil, last);
      for (final height in [built + 41, last]) {
        await at(w, height);
        expect(w.c.spendable, two, reason: 'block $height: the two small coins are the merge\'s');
        expect(w.c.coinGoal?.readyAt, isNull, reason: 'block $height: the step is still waited for');
      }
      await at(w, last + 1);
      expect(w.c.coinGoal?.readyAt, isNotNull, reason: 'it can land no more');
      expect(w.c.spendable, two + small + small);
      for (var h = last + 2; h < last + 6 && w.node.asked.length < 2; h++) {
        await at(w, h);
      }
      expect(w.node.asked, hasLength(2), reason: 'made again');
    });
  }

  // ---- (e) a wallet file of before the anchor was kept ----

  test('(e) a step in a wallet file with no anchor is waited for the longest it can take, not 40 blocks from when it was made', () async {
    // As the wallet of before wrote it for a step made at height 25: that height and 40.
    final old = {
      ...sendGoal(0x36, _she('0.5')),
      'waiting': ['ab' * 48],
      'nextAt': 41,
      'heldUntil': built + 40,
    };
    // Whatever the anchor was, no block past the height it was made at and 65 can hold it.
    const safe = built + 65;
    for (var h = built; h < built + 8; h++) {
      expect(_lastOf(h), lessThanOrEqualTo(h + 65), reason: 'control: made at $h');
    }
    final w = wallet([two, two], seed: 0x36, saved: old);
    await w.c.round();
    for (final height in [built + 41, safe]) {
      await at(w, height);
      expect(w.c.coinGoal?.readyAt, isNull, reason: 'block $height: that step may still land');
      expect(w.node.asked, isEmpty, reason: 'block $height');
    }
    await at(w, safe + 1);
    expect(w.c.coinGoal?.readyAt, isNotNull);
    // Read, written and read again, it is the same block.
    final once = QrCoinGoal.fromJson(jsonDecode(jsonEncode(old)))!;
    final twice = QrCoinGoal.fromJson(jsonDecode(jsonEncode(once.toJson())))!;
    expect([once.heldUntil, twice.heldUntil], [safe, safe]);
  });

  // ---- (f) a quiet chain: the anchor is known by its root, not by its height ----

  // Up to `height`, a stranger's note in block `noteAt` and in no other.
  Future<void> quietTo(_Wallet w, int height, {required int noteAt}) async {
    if (w.chain.height < noteAt && noteAt <= height) {
      w.chain.empty(noteAt - 1);
      w.chain.add(items: [testStrangerItem(noteAt)]);
    }
    await at(w, height);
  }

  // Fails when the hold ends 73 blocks past the anchor's own height, and (the second) when it takes in
  // an anchor with another root: a note in block 48 is in the anchor of 48, one in block 49 is not.
  for (final (i, (note, ends)) in const [(48, 40 + 73), (49, 48 + 73)].indexed) {
    test('(f) on a chain that adds no note until block $note a send with no answer is held up to block $ends, and said not to be sent only after it', () async {
      final w = wallet([two, two], seed: 0x50 + 2 * i, lose: {0}, drops: {0}, quiet: true);
      await w.c.round();
      expect(await pay(w, '0.5'), 'qr_wallet_timeout', reason: 'control');
      for (final height in [last + 1, ends]) {
        await quietTo(w, height, noteAt: note);
        expect(w.c.spendable, two, reason: 'block $height');
        expect(w.c.handedTxs, hasLength(1), reason: 'block $height');
      }
      await quietTo(w, ends + 1, noteAt: note);
      expect(w.c.spendable, two + two);
      expect(w.c.handedTxs, isEmpty);
    });
  }

  testWidgets('(f) the Send form says that it may still land for as long, and that it may be longer while no note is added', (tester) async {
    final w = wallet([two, two], seed: 0x54, lose: {0}, drops: {0}, quiet: true);
    await tester.runAsync(() async {
      await w.c.round();
      await pay(w, '0.5');
    });
    await pump(tester, QrSendPanel(controller: w.c, book: testBook, prove: testProve));
    // The anchor of block 24 has the same root.
    expect(said(tester, 'coin-hold'), allOf(contains('may still land'), contains('block 97'), contains('or later')));
    await tester.runAsync(() => quietTo(w, last + 1, noteAt: 48));
    await tester.pump();
    expect(said(tester, 'coin-hold'), allOf(contains('may still land'), contains('block 113'), isNot(contains('or later'))));
    expect(find.textContaining('was not sent'), findsNothing);
    await tester.runAsync(() => quietTo(w, 114, noteAt: 48));
    await tester.pump();
    expect(said(tester, 'coin-hold'), contains('was not sent'));
    await tester.pumpWidget(const SizedBox());
  });

  test('(f) mined more than 73 blocks past its own anchor, it is a send that went', () async {
    final w = wallet([two, two], seed: 0x56, lose: {0}, quiet: true);
    await w.c.round();
    expect(await pay(w, '0.5'), 'qr_wallet_timeout', reason: 'control');
    await quietTo(w, 112, noteAt: 48);
    expect(w.c.spendable, two);
    w.node.mine();
    await w.c.round();
    expect(w.c.sync.ledger.height, 113, reason: 'control');
    expect(testHeld(w.payee), _she('0.5'));
    expect(testHeld(w.c.sync.ledger), two + two - _she('0.5') - testLevy);
    expect(w.c.handedTxs, isEmpty);
    expect(w.c.waitingLost, 0);
    expect(w.c.spendable, two);
  });

  test('(f) a merging step on a quiet chain is waited for as long', () async {
    final small = _she('0.6');
    final w = wallet([two, small, small], seed: 0x58, lose: {0}, drops: {0}, quiet: true);
    await w.c.round();
    await lockPi(w);
    for (final height in [last + 1, 113]) {
      await quietTo(w, height, noteAt: 48);
      expect(w.c.coinGoal?.readyAt, isNull, reason: 'block $height');
      expect(w.c.coinGoal?.heldUntil, 113, reason: 'block $height');
      expect(w.c.spendable, two, reason: 'block $height');
    }
    await quietTo(w, 114, noteAt: 48);
    expect(w.c.coinGoal?.readyAt, isNotNull);
  });

  // A vote names a root of the note tree and one of the lock tree, and a block takes it while it knows
  // both. Fails when the hold of a lock goes by the lock tree alone (nobody locks here, so its root
  // stays), and when it takes the later of the two.
  test('(f) a vote is held while both its anchors can be named: the note tree changes, the lock tree does not', () async {
    final w = wallet([_she('4'), two], seed: 0x5a);
    await w.c.round();
    expect(await lockPi(w), 'done', reason: 'control');
    w.node.mine();
    w.node.handed.clear();
    await at(w, 50);
    final lock = w.c.locksFree.single.position;
    await w.c.reserve(mode: 'vote', lock: lock, choice: 'up', fee: testLevy, book: testBook, prove: testProve);
    await at(w, _lastOf(50));
    expect(w.c.locksFree, isEmpty);
    expect(w.c.handedTxs, hasLength(1));
    await at(w, _lastOf(50) + 1);
    expect(w.c.locksFree.single.position, lock);
    expect(w.c.handedTxs, isEmpty);
  });

  // ---- (g) the wallet closed and opened again inside the hold ----

  // The wallet as its file has it: closed, and opened again on the same chain.
  QrWalletController reopen(_Wallet w, int seed, Map<String, Object?> file) {
    final open = qrOpenWallet(
      seed: Uint8List(32)..[0] = seed,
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

  Future<void> on(_Wallet w, QrWalletController c, int height) async {
    w.chain.empty(height);
    await c.round();
    expect(c.sync.ledger.height, height, reason: 'control');
  }

  for (final (i, answered) in const [false, true].indexed) {
    test('(g) a send that ${answered ? 'the node took' : 'got no answer'}: its coins are held after the wallet was closed and opened again, up to the same block', () async {
      final seed = 0x60 + 2 * i;
      final w = wallet([two, two], seed: seed, lose: answered ? const {} : {0}, drops: {0});
      await w.c.round();
      expect(await pay(w, '0.5'), answered ? 'done' : 'qr_wallet_timeout', reason: 'control');
      await at(w, 40);
      final c = reopen(w, seed, w.saves.last);
      for (final height in [40, built + 41, last]) {
        await on(w, c, height);
        expect(c.spendable, two, reason: 'block $height');
        expect(c.handedTxs, hasLength(1), reason: 'block $height');
        expect(c.waitingTxs, hasLength(answered ? 1 : 0), reason: 'block $height');
      }
      await on(w, c, last + 1);
      expect(c.spendable, two + two);
      expect(c.handedTxs, isEmpty);
    });
  }

  testWidgets('(g) opened again, the wallet still says that the send may still land, and only after its last block that it was not sent', (tester) async {
    final w = wallet([two, two], seed: 0x64, lose: {0}, drops: {0});
    late QrWalletController c;
    await tester.runAsync(() async {
      await w.c.round();
      await pay(w, '0.5');
      await at(w, 40);
      c = reopen(w, 0x64, w.saves.last);
      await on(w, c, 41);
    });
    await pump(tester, QrSendPanel(controller: c, book: testBook, prove: testProve));
    expect(said(tester, 'coin-hold'), allOf(contains('may still land'), contains('0.5'), contains('block $last')));
    await tester.runAsync(() => on(w, c, last + 1));
    await tester.pump();
    expect(said(tester, 'coin-hold'), contains('was not sent'));
    await tester.pumpWidget(const SizedBox());
  });

  // Fails when the file is written only once the node has answered.
  test('(g) closed while the node has the send and has not answered yet, the wallet opens with its coins held', () async {
    final w = wallet([two, two], seed: 0x66);
    await w.c.round();
    Map<String, Object?>? file;
    w.node.answerOf = (_) {
      file = w.saves.last;
      return const QrSubmitAnswer(true, null);
    };
    expect(await pay(w, '0.5'), 'done', reason: 'control');
    final c = reopen(w, 0x66, file!);
    await on(w, c, built);
    expect(c.spendable, two);
    expect(c.handedTxs, hasLength(1));
  });

  test('(g) a send that landed while the wallet was closed is a send that went, counted once', () async {
    final w = wallet([two, two], seed: 0x68, lose: {0});
    await w.c.round();
    expect(await pay(w, '0.5'), 'qr_wallet_timeout', reason: 'control');
    final file = w.saves.last;
    w.node.mine();
    final c = reopen(w, 0x68, file);
    await on(w, c, built + 1);
    expect(c.handedTxs, isEmpty);
    expect(c.waitingLost, 0);
    expect(c.spendable, two);
    expect(testHeld(c.sync.ledger), two + two - _she('0.5') - testLevy);
  });

  test('(g) a send the node refused is held after the wallet was opened again too', () async {
    final w = wallet([two, two], seed: 0x6a);
    await w.c.round();
    w.node.answer = const QrSubmitAnswer(false, 'mempool_full');
    expect(await pay(w, '0.5'), 'qr_refused_held', reason: 'control');
    await w.c.round();
    final c = reopen(w, 0x6a, w.saves.last);
    await on(w, c, built);
    expect(c.spendable, two);
    expect(qrHoldLine(c), allOf(contains('mempool_full'), contains('may still land')));
    await on(w, c, last + 1);
    expect(c.spendable, two + two);
    expect(c.handedTxs, isEmpty);
  });

  test('(g) a lock on its way and the shares of a claim on its way are held after the wallet was opened again', () async {
    final w = wallet([_she('4'), two], seed: 0x6c);
    final file = testShares(keysOf(0x6c), 1, 0x66);
    await w.c.importMinedShares(file.text);
    w.chain.add(credits: [
      {'amount': testShe, 'commitment': file.cms.single},
    ]);
    await w.c.round();
    expect(await lockPi(w), 'done', reason: 'control');
    w.node.mine();
    w.node.handed.clear();
    await at(w, 50);
    await w.c.reserve(mode: 'vote', lock: w.c.locksFree.single.position, choice: 'up', fee: testLevy, book: testBook, prove: testProve);
    await w.c.claim(fee: testLevy, book: testBook, prove: testProve);
    expect([w.c.locksFree, w.c.claimNext], everyElement(isEmpty), reason: 'control');
    final spendable = w.c.spendable;
    final c = reopen(w, 0x6c, w.saves.last);
    await on(w, c, 51);
    expect(c.locksFree, isEmpty);
    expect(c.claimNext, isEmpty);
    expect(c.claimingNow, testShe - testLevy);
    expect(c.spendable, spendable);
  });

  // A record with no anchor in it: the longest a transaction built at that height can take.
  test('(g) a hold in the wallet file with no anchor runs to the safe bound', () async {
    final w = wallet([two, two], seed: 0x6e, lose: {0}, drops: {0});
    await w.c.round();
    expect(await pay(w, '0.5'), 'qr_wallet_timeout', reason: 'control');
    final file = jsonDecode(jsonEncode(w.saves.last)) as Map<String, Object?>;
    final record = (file['handed'] as List).single as Map<String, Object?>;
    record['hold'] = {'at': built};
    final c = reopen(w, 0x6e, testSealed(file));
    await on(w, c, built + 65);
    expect(c.spendable, two);
    await on(w, c, built + 66);
    expect(c.spendable, two + two);
  });

  // ---- rules that hold the change in place ----

  group('guards', () {
    // Fails with the flat 40 put back, with the hold one block short (anchor + 72) or one long (the
    // hold ends at `height > last + 1`), and with one length for all (built + 65, or built + 58): the
    // anchor of a send made at 31 is that of one made at 25, and the one made at 32 has the next.
    for (final (i, (made, ends)) in const [(31, 89), (32, 97)].indexed) {
      test('the hold of a send made at height $made goes by its own anchor: up to block $ends', () async {
        final w = wallet([two, two], seed: 0x40 + 2 * i);
        await at(w, made);
        expect(_lastOf(made), ends, reason: 'control');
        expect(await pay(w, '0.5'), 'done', reason: 'control');
        await at(w, ends);
        expect(w.c.spendable, two);
        await at(w, ends + 1);
        expect(w.c.spendable, two + two);
      });
    }

    // Fails when the hold counts from when the node took it (_taken setting it anew): the anchor is
    // that of the build, however long the proof took.
    test('a proof of many blocks does not make the hold longer', () async {
      final w = wallet([two, two], seed: 0x44);
      await w.c.round();
      final gate = Completer<void>();
      var proofs = 0;
      final paying = pay(w, '0.5', prove: (_) async {
        proofs += 1;
        await gate.future;
        return Uint8List(0);
      });
      await until(() => proofs == 1);
      await at(w, built + 30);
      gate.complete();
      expect(await paying, 'done');
      await at(w, last);
      expect(w.c.spendable, two);
      await at(w, last + 1);
      expect(w.c.spendable, two + two);
    });

    // Fails when every hand-in that did not go is held (_drop without its look at qrMayHaveLanded).
    test('the coins of a send whose proof failed are free at once', () async {
      final w = wallet([two, two], seed: 0x46);
      await w.c.round();
      // A proof that ran out of time was never handed in, whatever its error looks like.
      await expectLater(
          w.c.pay(to: w.to, amount: _she('0.5'), fee: testLevy, book: testBook, prove: (_) async => throw TimeoutException('the prover')), throwsA(isA<TimeoutException>()));
      expect(w.c.spendable, two + two);
      expect(w.c.handedTxs, isEmpty);
    });

    // Fails when the parts after the one with no answer are held with it (_sendBuilt giving `why` to
    // the rest): they were never handed in.
    test('of a send in parts, only the parts that were handed in are held', () async {
      final coin = _she('0.35');
      final w = wallet(List.filled(6, coin), seed: 0x48, lose: {0}, drops: {0});
      await w.c.round();
      expect(w.c.payTxs(_she('1.3'), testLevy), greaterThan(1), reason: 'control');
      expect(await pay(w, '1.3'), 'qr_wallet_timeout', reason: 'control');
      expect(w.node.asked, hasLength(1), reason: 'control');
      expect(w.c.handedTxs, hasLength(1));
      expect(w.c.spendable, coin * BigInt.from(6 - w.c.handedTxs.single.spent.length));
    });

    // Fails when a claim is held for a note's anchor (its own is the tree after the block it was made
    // on, crypto/qr/ledger.js freshHeights) or for 40 blocks.
    test('the shares of a claim the node took are held up to the last block that can hold it: 73 past the one it was made on', () async {
      final keys = keysOf(0x4a);
      final chain = testChainWith(keys, [two]);
      final file = testShares(keys, 1, 0x66);
      final node = TestNode(chain);
      final c = testController(testSync(keys), node);
      addTearDown(c.dispose);
      await c.importMinedShares(file.text);
      chain.add(credits: [
        {'amount': testShe, 'commitment': file.cms.single},
      ]);
      await c.round();
      final made = chain.height;
      expect(await refusal(c.claim(fee: testLevy, book: testBook, prove: testProve)), 'done', reason: 'control');
      // A stranger's credit in the next block: the claim tree is another one from there on.
      chain.add(credits: [
        {'amount': testShe, 'commitment': Uint8List(48)..[0] = 0xee},
      ]);
      chain.empty(made + qrAnchorMaxDepth);
      await c.round();
      expect(c.claimableLeft, BigInt.zero);
      expect(c.claimingNow, testShe - testLevy);
      chain.empty(made + qrAnchorMaxDepth + 1);
      await c.round();
      expect(c.claimableLeft, testShe);
      expect(c.claimingNow, BigInt.zero);
    });

    // Fails when a step's anchor is not kept in the wallet file (QrCoinGoal.toJson or fromJson): the
    // wallet opened again would then take it for a file of before, and wait to block 90.
    test('a step in the wallet file is waited for by its own anchor when the wallet is opened again', () async {
      final small = _she('0.6');
      final w = wallet([two, small, small], seed: 0x4c);
      await w.c.round();
      await lockPi(w);
      final goal = QrCoinGoal.fromJson(jsonDecode(jsonEncode(w.saves.last['coinGoal'])))!;
      expect(goal.waiting, hasLength(1), reason: 'control');
      expect(goal.heldUntil, last);
    });
  });
}
