// The ballot counts on Vortex -> The Reserve (Owner order C-1270): the bar graph of the earlier
// wallet's Reserve screen (shear_reserve_towers.dart), back on the new chain. Every vote is
// public in its block: a Reserve transaction of mode vote shows its ballot tag and its choice,
// never its lock (crypto/qr/reserve_tx.js; the Technical Paper, section 11: live Reserve lock
// counts and weighted ballot totals are visible to everyone). So the wallet counts them as it
// reads each block, the way the chain does (crypto/qr/ledger.js commitBlock and ballotCount):
// each ballot tag once, with its last choice, on the ballot the vote counts for (the open one
// inside the vote window, the next epoch's inside the cutoff). Over the real ledger, sync and
// controller with blocks the test makes, the shared vector chain, and the graph alone.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_ballot_tally.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_lock_book.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_reserve_tally_graph.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_units.dart' show kSheUnknown;

// A short Reserve clock: 32-block epochs (16 periods of 2), votes open for the first 24 blocks,
// the last 8 are the cutoff.
const _net = QrReserveNet(epochBlocks: 32, graceBlocks: 2, cutoffBlocks: 8, voteBlocks: 24, rateBps: 281);
final BigInt _now = BigInt.parse('9000000000000');

const int _up = 1, _hold = 2, _down = 3;

// The items of a block, as a scan-only body has them. Every field the chain fixes by a proof is
// a made-up digest: the wallet reads what the block shows, and the chain has already judged it.
int _ids = 0;
Uint8List _d(int part, int id) => Uint8List(48)
  ..[0] = part
  ..[1] = id >> 8
  ..[2] = id & 0xff
  ..[47] = 0x5a;
Uint8List _ct(int id) => Uint8List(qrDeliveryCtBytes)..[0] = id & 0xff;
Uint8List _u64(int n) => (ByteData(8)..setUint64(0, n, Endian.little)).buffer.asUint8List();

/// A ballot tag of another wallet's lock: `who` tells them apart.
Uint8List _tag(int who) => Uint8List(48)
  ..[0] = 0x7a
  ..[1] = who
  ..[47] = 0x01;

/// A lock transaction of another wallet: `locks` locks of the unit (0 a π lock, 1 a 5.17σ lock).
Map<String, Object?> _lock({int locks = 1, int unit = 0}) {
  final id = ++_ids;
  final core = BytesBuilder()
    ..add('QLK1'.codeUnits)
    ..add(_d(1, id))
    ..add(_d(2, id))
    ..add(_d(3, id));
  for (var j = 0; j < qrLockSlotCount; j++) {
    core.add(_d(0x20 + j, id));
  }
  core
    ..add(_d(4, id))
    ..add(_u64(100))
    ..add([locks, unit]);
  return {'kind': qrKindLock, 'core': core.toBytes(), 'cts': [_ct(id), _ct(id + 1)]};
}

Map<String, Object?> _reserve(int mode, {required int unit, required Uint8List tag, required int choice, required int num}) {
  final id = ++_ids;
  final core = BytesBuilder()
    ..add('QRV1'.codeUnits)
    ..add(_d(5, id))
    ..add(_d(6, id))
    ..add(_d(7, id))
    ..add(_d(8, id))
    ..add(mode == 1 ? Uint8List(48) : _d(9, id))
    ..add(_d(10, id))
    ..add(tag)
    ..add(_u64(50))
    ..add(_u64(num))
    ..add([mode, unit, choice]);
  return {'kind': qrKindReserve, 'core': core.toBytes(), 'cts': [_ct(id)]};
}

/// A vote of another wallet's lock: its tag, its choice, and the number it names (the epoch its
/// ballot's result takes effect in: the epoch it counts for + 1).
Map<String, Object?> _vote(int who, int choice, int num) => _reserve(3, unit: 255, tag: _tag(who), choice: choice, num: num);

/// A withdrawal of another wallet's lock of `unit`.
Map<String, Object?> _withdraw(int unit, int num) => _reserve(1, unit: unit, tag: Uint8List(48), choice: 0, num: num);

/// The chain the stand-in node serves: blocks made on a ledger on the same Reserve clock (it holds
/// the note, claim and lock trees the next block's roots come from), and a way back to any height.
class _Chain {
  _Chain(this.maker, this.genesis) {
    _snaps[0] = maker.snapshot(light: true);
  }

  final QrWalletLedger maker;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];
  final Map<int, QrLedgerSnapshot> _snaps = {};

  int get height => blocks.length;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  /// The next block, with these items, on the schedule, linked to the tip. `mark` (its nonce)
  /// tells two branches apart.
  void add({List<Map<String, Object?>> items = const [], int mark = 0}) {
    final height = blocks.length + 1;
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final roots = qrTierRoots(items, null, empty);
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': maker.tree.rootWith([
        for (final t in qrPrunedTxNotes(items))
          for (final n in t) n.cm,
      ]),
      'claimRoot': maker.claimTree.rootWith(const []),
      'lockRoot': maker.locks.rootWith(maker.locks.plan(height, items, maker.keys)),
      'dagRoot': empty,
      'nextRoot': empty,
      'seatRoot': empty,
      'items': BigInt.from(items.length),
      'nullifiers': BigInt.zero,
      'claimNullifiers': BigInt.zero,
      'bytes': BigInt.zero,
    };
    final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
    final served = <String, Object>{
      'coinbase': coinbase,
      'template': template,
      'body': <String, Object>{'items': items, 'proofRoot': empty},
      'credits': const <Object>[],
    };
    final parent = _tip;
    final header = Uint8List(qrHeaderLen);
    final d = ByteData.sublistView(header);
    d.setUint32(0, qrHeaderVersion, Endian.little);
    header.setRange(4, 52, parent.id);
    header.setRange(52, 100, qrBodyRootFrom(template, qrCoinbaseDigest(coinbase)));
    d.setUint64(100, (parent.timeMs + BigInt.from(90000)).toInt(), Endian.little);
    d.setUint32(108, qrBitsAfter(genesis, parent), Endian.little);
    d.setUint64(112, mark, Endian.little);
    final got = maker.addBlock(height, header, served);
    expect(got.ok, isTrue, reason: 'block $height ${got.reason}');
    blocks.add((header: header, served: served));
    _snaps[height] = maker.snapshot(light: true);
  }

  /// Empty blocks up to `height`.
  void to(int height) {
    while (blocks.length < height) {
      add();
    }
  }

  /// The chain from here on is another branch: back to `height`.
  void back(int height) {
    maker.restore(_snaps[height]!);
    blocks.removeRange(height, blocks.length);
    _snaps.removeWhere((h, _) => h > height);
  }
}

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.chain, this.start);
  final _Chain chain;
  final BigInt start;

  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async => const QrSubmitAnswer(true, null);
  @override
  void close([String reason = 'done']) {}
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final start = BigInt.from(1797574232000);
  final genesis = QrChainPoint(id: Uint8List(48)..[0] = 0x47, height: 0, bits: qrMinBits, timeMs: start);

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  QrWalletLedger ledgerOf(QrWalletKeys keys) => QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: _net);
  QrWalletController controllerOf(QrWalletSync sync, _Node node) => QrWalletController(
        sync: sync,
        nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
        connect: (_) async => node,
        save: (_) async {},
      );

  ({QrWalletController c, _Chain chain, _Node node, QrWalletKeys keys}) open(int seed) {
    final keys = keysOf(seed);
    final chain = _Chain(ledgerOf(keys), genesis);
    final node = _Node(chain, start);
    final c = controllerOf(QrWalletSync(ledger: ledgerOf(keys), genesis: genesis, hash: (_) => null, nowMs: () => _now), node);
    return (c: c, chain: chain, node: node, keys: keys);
  }

  QrBallotView view(QrWalletController c) => c.sync.ledger.locks.ballotView;

  Future<void> show(WidgetTester tester, QrWalletController? c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrReserveTally(controller: c)))));
  Future<void> round(WidgetTester tester, QrWalletController c) async {
    await tester.runAsync(() => c.round());
    // One frame for the new counts, then the bars' move to their heights.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  String figure(WidgetTester tester, String option) => tester.widget<Text>(find.byKey(Key('reserve-tally-count-$option'))).data ?? '';
  List<String> figures(WidgetTester tester) => [for (final o in qrBallotOptions) figure(tester, o)];
  String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data ?? '';

  test('the ballot options are the chain choices in the order the vote control shows them', () {
    expect(qrBallotOptions, ['up', 'hold', 'down']);
  });

  testWidgets('(a) no votes on the ballot: the graph says so and no bar shows a figure', (tester) async {
    final w = open(51);
    // Three π locks and one 5.17σ lock of other wallets: a ballot five votes bound, no vote cast.
    w.chain.add(items: [_lock(locks: 3), _lock(unit: 1)]);
    w.chain.to(4);
    await show(tester, w.c);
    await round(tester, w.c);
    expect(w.c.phase, QrWalletPhase.atTip);
    final v = view(w.c);
    expect(v.epoch, 0);
    expect(v.read, isTrue);
    expect(v.counts, [0, 0, 0], reason: 'read from the start of the ballot: a known zero');
    expect(v.live, 5, reason: 'a π lock is one vote, a 5.17σ lock two');
    expect(find.byKey(const Key('reserve-tally-graph')), findsOneWidget);
    expect(find.byKey(const Key('reserve-tally-empty')), findsOneWidget);
    expect(text(tester, 'reserve-tally-empty'), kQrTallyEmpty);
    expect(find.byKey(const Key('reserve-tally-partial')), findsNothing);
    for (final o in qrBallotOptions) {
      expect(find.byKey(Key('reserve-tally-bar-$o')), findsOneWidget);
      final shown = [
        for (final t in tester.widgetList<Text>(find.descendant(of: find.byKey(Key('reserve-tally-bar-$o')), matching: find.byType(Text)))) t.data ?? '',
      ];
      expect(shown.any((s) => RegExp(r'\d').hasMatch(s)), isFalse, reason: 'bar $o shows no figure: $shown');
    }
    w.c.dispose();
  }, skip: skip != null);

  testWidgets('(b) votes of several wallets across the options: one bar an option, up, hold, down, each with the exact count; a tag counts once, with its last vote', (tester) async {
    final w = open(52);
    w.chain.add(items: [_lock(locks: 3), _lock(locks: 2, unit: 1)]);
    w.chain.add(items: [_vote(1, _up, 1), _vote(2, _hold, 1), _vote(3, _down, 1)]);
    // Tag 1 votes again: its last vote counts, and it is still one vote.
    w.chain.add(items: [_vote(4, _down, 1), _vote(5, _up, 1), _vote(1, _down, 1)]);
    await show(tester, w.c);
    await round(tester, w.c);
    expect(view(w.c).counts, [1, 1, 3]);
    expect(view(w.c).live, 7);
    expect(figures(tester), ['1', '1', '3']);
    final xs = [for (final o in qrBallotOptions) tester.getCenter(find.byKey(Key('reserve-tally-bar-$o'))).dx];
    expect(xs[0] < xs[1] && xs[1] < xs[2], isTrue, reason: 'up, hold, down from left to right: $xs');
    expect(text(tester, 'reserve-tally-cast'), '5 of 7 votes cast');
    expect(text(tester, 'reserve-tally-epoch'), 'Ballot of epoch 0');
    expect(find.byKey(const Key('reserve-tally-empty')), findsNothing);
    expect(find.byKey(const Key('reserve-tally-partial')), findsNothing);
    // The tallest bar is the option with the most votes.
    final up = tester.getSize(find.byKey(const Key('reserve-tally-fill-up'))).height;
    final down = tester.getSize(find.byKey(const Key('reserve-tally-fill-down'))).height;
    expect(down, greaterThan(up));
    w.c.dispose();
  }, skip: skip != null);

  testWidgets('(c) a new block with more votes: the bars move to the new counts', (tester) async {
    final w = open(53);
    w.chain.add(items: [_lock(locks: 3), _lock(locks: 2, unit: 1)]);
    w.chain.add(items: [_vote(1, _up, 1), _vote(2, _hold, 1), _vote(3, _down, 1)]);
    await show(tester, w.c);
    await round(tester, w.c);
    expect(figures(tester), ['1', '1', '1']);
    w.chain.add(items: [_vote(4, _up, 1), _vote(5, _up, 1), _vote(2, _down, 1)]);
    await round(tester, w.c);
    expect(view(w.c).height, 3);
    expect(view(w.c).counts, [3, 0, 2]);
    expect(figures(tester), ['3', '0', '2'], reason: 'a known zero is a zero once the ballot has votes');
    expect(text(tester, 'reserve-tally-cast'), '5 of 7 votes cast');
    w.chain.add(items: [_vote(6, _hold, 1), _vote(7, _hold, 1)]);
    await round(tester, w.c);
    expect(figures(tester), ['3', '2', '2']);
    expect(text(tester, 'reserve-tally-cast'), '7 of 7 votes cast');
    w.c.dispose();
  }, skip: skip != null);

  testWidgets('(d) the ballot of the next epoch starts from zero: cutoff votes count there, never on the closed ballot, and carry into that epoch', (tester) async {
    final w = open(54);
    w.chain.add(items: [_lock(locks: 2)]);
    w.chain.add(items: [_vote(1, _up, 1), _vote(2, _up, 1)]);
    w.chain.to(23);
    await show(tester, w.c);
    await round(tester, w.c);
    expect(view(w.c).epoch, 0);
    expect(figures(tester), ['2', '0', '0']);
    // Block 24 is the last of the vote window: from block 25 a vote counts for epoch 1.
    w.chain.to(24);
    await round(tester, w.c);
    expect(view(w.c).epoch, 1);
    expect(view(w.c).counts, [0, 0, 0]);
    expect(view(w.c).read, isTrue);
    expect(text(tester, 'reserve-tally-epoch'), 'Ballot of epoch 1');
    expect(find.byKey(const Key('reserve-tally-empty')), findsOneWidget, reason: 'the new ballot from zero');
    w.chain.add(items: [_vote(1, _hold, 2)]);
    await round(tester, w.c);
    expect(view(w.c).counts, [0, 1, 0]);
    expect(figures(tester), ['0', '1', '0']);
    // The epoch ends with block 32 and waits for a lock; block 33 starts epoch 1 with one.
    w.chain.to(32);
    await round(tester, w.c);
    expect(view(w.c).epoch, 1);
    expect(view(w.c).counts, [0, 1, 0]);
    w.chain.add(items: [_lock()]);
    w.chain.add(items: [_vote(3, _down, 2)]);
    await round(tester, w.c);
    expect(view(w.c).epoch, 1);
    expect(view(w.c).counts, [0, 1, 1]);
    expect(view(w.c).live, 3, reason: 'the two locks live when the cutoff opened the ballot, and the lock made since');
    expect(text(tester, 'reserve-tally-cast'), '2 of 3 votes cast');
    w.c.dispose();
  }, skip: skip != null);

  testWidgets('(e) a block with votes that another branch replaces: its votes leave the counts', (tester) async {
    final w = open(55);
    w.chain.add(items: [_lock(locks: 4)]);
    w.chain.add(items: [_vote(1, _up, 1), _vote(2, _up, 1)]);
    w.chain.add(items: [_vote(3, _down, 1), _vote(1, _hold, 1)]);
    await show(tester, w.c);
    await round(tester, w.c);
    expect(figures(tester), ['1', '1', '1']);
    // Block 3 is replaced: a heavier branch from block 2, whose block 3 holds another vote.
    w.chain.back(2);
    w.chain.add(items: [_vote(4, _hold, 1)], mark: 1);
    w.chain.add(mark: 1);
    await round(tester, w.c);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 4);
    expect(view(w.c).counts, [2, 1, 0]);
    expect(figures(tester), ['2', '1', '0']);
    // And a branch from block 1 that holds no vote at all.
    w.chain.back(1);
    for (var i = 0; i < 4; i++) {
      w.chain.add(mark: 2);
    }
    await round(tester, w.c);
    expect(w.c.sync.ledger.height, 5);
    expect(view(w.c).counts, [0, 0, 0]);
    expect(find.byKey(const Key('reserve-tally-empty')), findsOneWidget);
    w.c.dispose();
  }, skip: skip != null);

  testWidgets('(f) a wallet whose view of the ballot is partial says so and shows no figure: not at the tip yet, and a wallet file from before the counts were kept', (tester) async {
    final w = open(56);
    w.chain.add(items: [_lock(locks: 3)]);
    w.chain.add(items: [_vote(1, _up, 1), _vote(2, _down, 1)]);
    w.chain.to(5);
    // Not read to the tip yet.
    await show(tester, w.c);
    expect(w.c.phase, isNot(QrWalletPhase.atTip));
    expect(find.byKey(const Key('reserve-tally-partial')), findsOneWidget);
    expect(text(tester, 'reserve-tally-partial'), kQrTallyReading);
    expect(figures(tester), [kSheUnknown, kSheUnknown, kSheUnknown], reason: 'not known is a dash, never 0');
    expect(find.byKey(const Key('reserve-tally-empty')), findsNothing);
    await round(tester, w.c);
    expect(figures(tester), ['1', '0', '1']);
    // The same wallet from a file written before the counts were kept: it never read the votes
    // of blocks 1 to 5, so it shows none of this ballot's counts.
    final saved = jsonDecode(jsonEncode(w.c.sync.toJson())) as Map<String, dynamic>;
    void strip(Object? ledger) => ((ledger as Map)['lockBook'] as Map).remove('ballot');
    strip(saved['ledger']);
    for (final s in (saved['snaps'] as Map).values) {
      strip(s);
    }
    final resumed = QrWalletSync.resume(saved, keys: w.keys, genesis: genesis, hash: (_) => null, nowMs: () => _now, reserve: _net);
    final c2 = controllerOf(resumed, w.node);
    await show(tester, c2);
    await round(tester, c2);
    expect(c2.phase, QrWalletPhase.atTip);
    expect(view(c2).read, isFalse);
    expect(view(c2).counts, isNull);
    expect(text(tester, 'reserve-tally-partial'), kQrTallyNotRead);
    expect(figures(tester), [kSheUnknown, kSheUnknown, kSheUnknown]);
    expect(text(tester, 'reserve-tally-cast'), 'Votes cast: $kSheUnknown');
    // More votes on that ballot do not make it whole.
    w.chain.add(items: [_vote(3, _hold, 1)]);
    await round(tester, c2);
    expect(view(c2).counts, isNull);
    // The next ballot opens at the cutoff, and the wallet reads it from its start.
    w.chain.to(24);
    w.chain.add(items: [_vote(1, _up, 2)]);
    await round(tester, c2);
    expect(view(c2).epoch, 1);
    expect(view(c2).read, isTrue);
    expect(view(c2).counts, [1, 0, 0]);
    expect(view(c2).live, isNull, reason: 'how many locks are live was not read either');
    expect(figures(tester), ['1', '0', '0']);
    expect(text(tester, 'reserve-tally-cast'), '1 vote cast');
    expect(find.byKey(const Key('reserve-tally-partial')), findsNothing);
    w.c.dispose();
    c2.dispose();
  }, skip: skip != null);

  testWidgets('a wallet file keeps the counts: the wallet opened again shows them, and a branch that replaces a block after it opened takes its votes out', (tester) async {
    final w = open(57);
    w.chain.add(items: [_lock(locks: 5)]);
    w.chain.add(items: [_vote(1, _up, 1)]);
    w.chain.add(items: [_vote(2, _down, 1)]);
    w.chain.to(16);
    w.chain.add(items: [_vote(3, _hold, 1)]);
    w.chain.to(18);
    await round(tester, w.c);
    expect(view(w.c).counts, [1, 1, 1]);
    final saved = jsonDecode(jsonEncode(w.c.sync.toJson())) as Map<String, dynamic>;
    // The ledger's own state lists the votes.
    final ledgerBallot = ((saved['ledger'] as Map)['lockBook'] as Map)['ballot'] as Map;
    expect((ledgerBallot['open'] as Map)['votes'], hasLength(3));
    expect((((saved['snaps'] as Map)['16'] as Map)['lockBook'] as Map).containsKey('ballot'), isTrue);
    final resumed = QrWalletSync.resume(saved, keys: w.keys, genesis: genesis, hash: (_) => null, nowMs: () => _now, reserve: _net);
    final c2 = controllerOf(resumed, w.node);
    expect(view(c2).counts, [1, 1, 1]);
    expect(view(c2).read, isTrue);
    // Block 17 is replaced: the wallet goes back to its state at block 16 and reads the branch.
    w.chain.back(16);
    w.chain.add(items: [_vote(4, _up, 1)], mark: 1);
    w.chain.to(19);
    await show(tester, c2);
    await round(tester, c2);
    expect(c2.sync.ledger.height, 19);
    expect(view(c2).read, isTrue);
    expect(view(c2).counts, [2, 0, 1]);
    expect(figures(tester), ['2', '0', '1']);
    w.c.dispose();
    c2.dispose();
  }, skip: skip != null);

  test('the counts follow the chain rules, fed block by block to the lock book', () {
    final keys = keysOf(58);
    final book = QrLockBook(_net);
    void feed([List<Map<String, Object?>> items = const []]) => book.apply(book.plan(book.height + 1, items, keys));
    void feedTo(int h) {
      while (book.height < h) {
        feed();
      }
    }

    expect(book.ballotView.epoch, 0);
    expect(book.ballotView.counts, [0, 0, 0]);
    expect(book.ballotView.live, 0);
    feed([_lock(locks: 3), _lock(unit: 1)]);
    expect(book.ballotView.live, 5);
    feed([_vote(1, _up, 1), _vote(2, _hold, 1)]);
    final before = book.snapshot();
    feed([_vote(1, _down, 1)]);
    expect(book.ballotView.counts, [0, 1, 1], reason: 'the last vote of a tag counts');
    // A withdrawal: the ballot open keeps its bound (the locks live at any point it was open);
    // the next ballot opens on the locks live then.
    feed([_withdraw(0, 1)]);
    expect(book.ballotView.live, 5);
    // A state gone back to (a reorg) is the counts as they were.
    final after = book.snapshot();
    book.restore(before);
    expect(book.ballotView.counts, [1, 1, 0]);
    expect(book.ballotView.height, 2);
    book.restore(after);
    expect(book.ballotView.counts, [0, 1, 1]);
    feedTo(24);
    expect(book.ballotView.epoch, 1, reason: 'a vote in block 25 counts for epoch 1');
    expect(book.ballotView.counts, [0, 0, 0]);
    expect(book.ballotView.live, 4);
    feed([_vote(1, _up, 2)]);
    expect(book.ballotView.counts, [1, 0, 0]);
    feedTo(32);
    expect(book.nextEpoch, 1);
    expect(book.ballotView.epoch, 1);
    expect(book.ballotView.counts, [1, 0, 0]);
    feed([_lock(locks: 2)]);
    expect(book.ballotView.live, 6);
    feed([_vote(2, _down, 2), _vote(3, _down, 2)]);
    expect(book.ballotView.counts, [1, 0, 2]);
    // A vote that names another epoch than the one the wallet's clock counts it for: the clock is
    // not the chain's, and the counts are not shown.
    feed([_vote(4, _up, 9)]);
    expect(book.ballotView.read, isFalse);
    expect(book.ballotView.counts, isNull);
  }, skip: skip);

  test('the counts in a wallet file: a whole state lists the votes, a light one only how many, and an old file is not read until the next ballot', () {
    final keys = keysOf(59);
    final book = QrLockBook(_net);
    void feed(QrLockBook b, [List<Map<String, Object?>> items = const []]) => b.apply(b.plan(b.height + 1, items, keys));
    feed(book, [_lock(locks: 2)]);
    feed(book, [_vote(1, _up, 1), _vote(2, _down, 1)]);
    final early = book.snapshot(light: true);
    final earlyWhole = book.snapshot();
    feed(book, [_vote(3, _hold, 1)]);
    final whole = jsonDecode(jsonEncode(book.snapshot().toJson())) as Map<String, dynamic>;
    final short = jsonDecode(jsonEncode(early.toJson())) as Map<String, dynamic>;
    expect((((jsonDecode(jsonEncode(earlyWhole.toJson())) as Map)['ballot'] as Map)['open'] as Map)['votes'], hasLength(2));
    // Each form is written again as it was read, and a whole state made light is the light form.
    expect(jsonEncode(QrLockBookSnapshot.fromJson(whole, keys).toJson()), jsonEncode(whole));
    expect(jsonEncode(QrLockBookSnapshot.fromJson(short, keys).toJson()), jsonEncode(short));
    expect(jsonEncode(QrLockBookSnapshot.fromJson(jsonDecode(jsonEncode(earlyWhole.toJson())), keys).lighten().toJson()), jsonEncode(short));
    final wholeOpen = (whole['ballot'] as Map)['open'] as Map;
    expect((wholeOpen['votes'] as List).length, 3);
    expect(((short['ballot'] as Map)['open'] as Map)['n'], 2);
    expect(((short['ballot'] as Map)['open'] as Map).containsKey('votes'), isFalse);
    final loaded = QrLockBook(_net)..restore(QrLockBookSnapshot.fromJson(whole, keys));
    expect(loaded.ballotView.counts, [1, 1, 1]);
    expect(loaded.ballotView.live, 2);
    loaded.restore(QrLockBookSnapshot.fromJson(short, keys));
    expect(loaded.ballotView.height, 2);
    expect(loaded.ballotView.counts, [1, 0, 1]);
    expect(loaded.ballotView.read, isTrue);
    // A short state holds none of the locks: a book that has not read that block refuses it.
    expect(() => QrLockBook(_net).restore(QrLockBookSnapshot.fromJson(short, keys)), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_ledger_snapshot')));
    // One of an older file has its locks, and with no copy of its votes to take them from is not read.
    final oldShort = jsonDecode(jsonEncode(earlyWhole.lightBallots().toJson())) as Map<String, dynamic>;
    expect(oldShort.containsKey('locks'), isTrue);
    final bare = QrLockBook(_net)..restore(QrLockBookSnapshot.fromJson(oldShort, keys));
    expect(bare.ballotView.read, isFalse);
    expect(bare.ballotView.counts, isNull);
    // A file from before the counts were kept still loads, with this ballot not read.
    final old = jsonDecode(jsonEncode(whole)) as Map<String, dynamic>..remove('ballot');
    final o = QrLockBook(_net)..restore(QrLockBookSnapshot.fromJson(old, keys));
    expect(o.ballotView.read, isFalse);
    while (o.height < 24) {
      feed(o);
    }
    expect(o.ballotView.epoch, 1);
    expect(o.ballotView.read, isTrue);
    expect(o.ballotView.counts, [0, 0, 0]);
    expect(o.ballotView.live, isNull);
    feed(o, [_vote(9, _up, 2)]);
    expect(o.ballotView.counts, [1, 0, 0]);
    // What is not the form is refused.
    final bent = jsonDecode(jsonEncode(whole)) as Map<String, dynamic>;
    (((bent['ballot'] as Map)['open'] as Map)['votes'] as List)[0] = ['00', 1, 2];
    expect(() => QrLockBookSnapshot.fromJson(bent, keys), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')));
    final late = jsonDecode(jsonEncode(whole)) as Map<String, dynamic>;
    ((((late['ballot'] as Map)['open'] as Map)['votes'] as List)[0] as List)[2] = 99;
    expect(() => QrLockBookSnapshot.fromJson(late, keys), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')));
  }, skip: skip);

  test('a file from before the counts, saved at the first block of the cutoff, does not show that ballot; saved at the last block of the window, it reads it in full', () {
    final keys = keysOf(60);
    void feed(QrLockBook b, [List<Map<String, Object?>> items = const []]) => b.apply(b.plan(b.height + 1, items, keys));
    // The same lock book from a wallet file written before the counts were kept.
    QrLockBook old(QrLockBook b) {
      final j = jsonDecode(jsonEncode(b.snapshot().toJson())) as Map<String, dynamic>..remove('ballot');
      return QrLockBook(_net)..restore(QrLockBookSnapshot.fromJson(j, keys));
    }

    final book = QrLockBook(_net);
    feed(book, [_lock(locks: 2)]);
    while (book.height < 24) {
      feed(book);
    }
    // Saved at block 24, the last of the vote window: block 25, the first of the cutoff, opens
    // the next epoch's ballot, and this wallet reads it from its start.
    final at24 = old(book);
    expect(at24.ballotView.epoch, 1);
    expect(at24.ballotView.read, isTrue, reason: 'no vote of the next ballot can be in a file saved before its first block');
    feed(at24, [_vote(1, _up, 2)]);
    expect(at24.ballotView.epoch, 1);
    expect(at24.ballotView.read, isTrue);
    expect(at24.ballotView.counts, [1, 0, 0]);
    // Saved at block 25, the first of the cutoff, which holds a vote on that ballot: the file
    // never kept that vote, so the ballot shows no figure (never one short by that vote).
    feed(book, [_vote(1, _up, 2)]);
    final at25 = old(book);
    expect(at25.ballotView.epoch, 1);
    expect(at25.ballotView.read, isFalse);
    expect(at25.ballotView.counts, isNull);
    feed(at25);
    expect(at25.ballotView.epoch, 1);
    expect(at25.ballotView.read, isFalse, reason: 'the vote of block 25 is in no count: a dash, not [0, 0, 0]');
    expect(at25.ballotView.counts, isNull);
  }, skip: skip);

  test('a tag that votes eight times is one entry beyond the reorg depth: the file keeps its last choice there and every vote a reorg can reach, and still goes back exactly', () {
    // A long vote window, so eight votes far apart all count on one ballot.
    const long = QrReserveNet(epochBlocks: 16000, graceBlocks: 2, cutoffBlocks: 1000, voteBlocks: 15000, rateBps: 281);
    // The deepest state the wallet keeps to go back to (qr_wallet_sync.dart _keep).
    const reach = qrReorgMaxDepth + 2 * qrWalletRange;
    const apart = reach + qrWalletRange;
    final keys = keysOf(61);
    final book = QrLockBook(long);
    void feed(QrLockBook b, [List<Map<String, Object?>> items = const []]) => b.apply(b.plan(b.height + 1, items, keys));
    void feedTo(int h) {
      while (book.height < h) {
        feed(book);
      }
    }

    final choices = [_up, _hold, _down, _up, _hold, _down, _up, _down];
    feed(book, [_lock(locks: 2)]);
    final heights = <int>[];
    late QrLockBookSnapshot early, beforeLast;
    for (var i = 0; i < choices.length; i++) {
      feedTo(1 + i * apart);
      if (i == 1) early = book.snapshot(light: true);
      if (i == choices.length - 1) beforeLast = book.snapshot(light: true);
      feed(book, [_vote(1, choices[i], 1)]);
      heights.add(book.height);
    }
    expect(book.ballotView.epoch, 0);
    expect(book.ballotView.counts, [0, 0, 1], reason: 'the last choice of the tag counts, once');
    final whole = jsonDecode(jsonEncode(book.snapshot().toJson())) as Map<String, dynamic>;
    final votes = ((whole['ballot'] as Map)['open'] as Map)['votes'] as List;
    final within = heights.where((h) => h > book.height - reach).length;
    expect(within, 1);
    expect(votes.length, lessThanOrEqualTo(1 + within), reason: 'the votes kept: $votes');
    // A reorg inside the reach goes back exactly: to the block before the last vote.
    final after = book.snapshot();
    book.restore(beforeLast);
    expect(book.ballotView.read, isTrue);
    expect(book.ballotView.counts, [1, 0, 0], reason: 'the seventh vote, up');
    book.restore(after);
    expect(book.ballotView.counts, [0, 0, 1]);
    // A state older than every vote kept one by one is no count: a dash, never a wrong figure.
    // (The wallet keeps no state that deep: qr_wallet_sync.dart drops it.)
    final deep = QrLockBook(long)..restore(QrLockBookSnapshot.fromJson(whole, keys));
    deep.restore(early);
    expect(deep.ballotView.read, isFalse);
    expect(deep.ballotView.counts, isNull);
    // The file: written again as it was read; the wallet opened from it shows the same counts and
    // goes back exactly from a light state the file holds.
    expect(jsonEncode(QrLockBookSnapshot.fromJson(whole, keys).toJson()), jsonEncode(whole));
    final loaded = QrLockBook(long)..restore(QrLockBookSnapshot.fromJson(whole, keys));
    expect(loaded.ballotView.read, isTrue);
    expect(loaded.ballotView.counts, [0, 0, 1]);
    feed(loaded, [_vote(2, _hold, 1)]);
    expect(loaded.ballotView.counts, [0, 1, 1]);
    loaded.restore(QrLockBookSnapshot.fromJson(jsonDecode(jsonEncode(beforeLast.toJson())), keys));
    expect(loaded.ballotView.read, isTrue);
    expect(loaded.ballotView.counts, [1, 0, 0]);
    // What is not the form is refused: a tag listed twice among the votes kept one a tag.
    final open = (whole['ballot'] as Map)['open'] as Map;
    expect(open['floor'], heights[6], reason: 'the newest vote kept only as its tag\'s last choice');
    expect(open['cast'], 8, reason: 'how many votes the ballot had: a light state names how many it had then');
    {
      final twice = jsonDecode(jsonEncode(whole)) as Map<String, dynamic>;
      final o = (twice['ballot'] as Map)['open'] as Map;
      final first = (o['votes'] as List).first as List;
      (o['votes'] as List).insert(0, [first[0], 1, 2]);
      expect(() => QrLockBookSnapshot.fromJson(twice, keys), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')));
      final bare = jsonDecode(jsonEncode(whole)) as Map<String, dynamic>;
      ((bare['ballot'] as Map)['open'] as Map).remove('cast');
      expect(() => QrLockBookSnapshot.fromJson(bare, keys), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')));
    }
  }, skip: skip);

  test('the shared vector chain, made by the builder kit: a vote up and a vote down under two tags, on a ballot four votes bound; the next ballot opens at the cutoff', () {
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
    final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
    final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
    final r = v['reserve'] as Map<String, dynamic>;
    final net = QrReserveNet(
      epochBlocks: r['epochBlocks'] as int,
      graceBlocks: r['graceBlocks'] as int,
      cutoffBlocks: r['cutoffBlocks'] as int,
      voteBlocks: r['voteBlocks'] as int,
      rateBps: r['initialRateBps'] as int,
    );
    final ledger = QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0), reserve: net);
    void readTo(int height) {
      for (var h = ledger.height + 1; h <= height; h++) {
        final got = ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served'])));
        expect(got.reason, isNull, reason: 'block $h');
      }
    }

    // Before the locks are mined: no lock, no vote.
    readTo(stages[0]['height'] as int);
    expect(ledger.locks.ballotView.epoch, 0);
    expect(ledger.locks.ballotView.counts, [0, 0, 0]);
    expect(ledger.locks.ballotView.live, 0);
    // Two π locks and one 5.17σ lock; the two votes are built here and mined in one block after.
    readTo(stages[1]['height'] as int);
    expect(ledger.locks.live, hasLength(3));
    expect(ledger.locks.ballotView.counts, [0, 0, 0]);
    expect(ledger.locks.ballotView.live, 4);
    while (ledger.locks.ballotView.cast == 0) {
      readTo(ledger.height + 1);
    }
    expect(ledger.height, lessThanOrEqualTo(net.voteBlocks), reason: 'mined inside the vote window');
    expect(ledger.locks.ballotView.epoch, 0);
    expect(ledger.locks.ballotView.counts, [1, 0, 1]);
    expect(ledger.locks.ballotView.live, 4);
    // After the epoch: the next epoch's ballot, opened at the cutoff on the four votes live then,
    // with the π lock made inside the cutoff (the vector's late lock). A withdrawal after the
    // epoch leaves the bound as it is.
    readTo(stages[3]['height'] as int);
    expect(ledger.locks.ballotView.epoch, 1);
    expect(ledger.locks.ballotView.counts, [0, 0, 0]);
    expect(ledger.locks.ballotView.live, 5);
  }, skip: skip);

  testWidgets('the graph on a narrow phone: at the width the Reserve pane gives it on a 360 and a 320 screen, in light and dark, no frame throws in any state', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    final states = <String, (QrBallotView?, bool)>{
      'no wallet': (null, false),
      'syncing': (const QrBallotView(epoch: 3, height: 40, read: true, counts: [4, 0, 9], live: 20), false),
      'not read from its start': (const QrBallotView(epoch: 3, height: 40, read: false, counts: null, live: null), true),
      'at the tip, no votes': (const QrBallotView(epoch: 3, height: 40, read: true, counts: [0, 0, 0], live: 20), true),
      'at the tip with figures': (const QrBallotView(epoch: 3, height: 40, read: true, counts: [4, 0, 9], live: 20), true),
      'long figures': (const QrBallotView(epoch: 123456, height: 987654321, read: true, counts: [123456789, 987654321, 555555555], live: 2000000000), true),
    };
    for (final screen in [360.0, 320.0]) {
      tester.view.physicalSize = Size(screen, 640);
      for (final dark in [false, true]) {
        for (final e in states.entries) {
          // A fresh tree each time: a render object reports its overflow only once.
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            // The Vortex tab: a list padded 16 on each side, the graph the first item of the pane.
            home: Scaffold(body: ListView(padding: const EdgeInsets.all(16), children: [QrReserveTallyGraph(view: e.value.$1, atTip: e.value.$2)])),
          ));
          await tester.pump(const Duration(milliseconds: 300));
          final where = '${e.key} at $screen px, ${dark ? 'dark' : 'light'}';
          expect(tester.takeException(), isNull, reason: where);
          expect(tester.getSize(find.byKey(const Key('reserve-tally-graph'))).width, screen - 32, reason: where);
          expect(find.text('Ballot'), findsOneWidget, reason: where);
          expect(find.text('Hash bonus ±1 rho'), findsOneWidget, reason: where);
        }
      }
    }
  });

  testWidgets('the graph alone: a bar an option in a fixed order, a dash where a count is not known, no figure on an empty ballot', (tester) async {
    Future<void> graph(QrBallotView? v, {bool atTip = true}) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrReserveTallyGraph(view: v, atTip: atTip)))));
      await tester.pump(const Duration(milliseconds: 300));
    }

    await graph(const QrBallotView(epoch: 3, height: 40, read: true, counts: [4, 0, 9], live: 20));
    expect(figures(tester), ['4', '0', '9']);
    expect(text(tester, 'reserve-tally-cast'), '13 of 20 votes cast');
    expect(text(tester, 'reserve-tally-epoch'), 'Ballot of epoch 3');
    expect(find.byKey(const Key('reserve-tally-empty')), findsNothing);
    expect(find.byKey(const Key('reserve-tally-partial')), findsNothing);
    expect(find.byKey(const Key('reserve-tally-status')), findsOneWidget);
    final hold = tester.getSize(find.byKey(const Key('reserve-tally-fill-hold'))).height;
    final down = tester.getSize(find.byKey(const Key('reserve-tally-fill-down'))).height;
    expect(down, greaterThan(hold));
    await graph(const QrBallotView(epoch: 3, height: 40, read: true, counts: [0, 0, 0], live: 20));
    expect(find.byKey(const Key('reserve-tally-empty')), findsOneWidget);
    expect(figures(tester), ['', '', '']);
    expect(text(tester, 'reserve-tally-cast'), '0 of 20 votes cast');
    await graph(const QrBallotView(epoch: 3, height: 40, read: false, counts: null, live: null));
    expect(text(tester, 'reserve-tally-partial'), kQrTallyNotRead);
    expect(figures(tester), [kSheUnknown, kSheUnknown, kSheUnknown]);
    await graph(const QrBallotView(epoch: 3, height: 40, read: true, counts: [4, 0, 9], live: 20), atTip: false);
    expect(text(tester, 'reserve-tally-partial'), kQrTallyReading);
    expect(figures(tester), [kSheUnknown, kSheUnknown, kSheUnknown], reason: 'no figure is shown as final before the tip');
    expect(find.byKey(const Key('reserve-tally-empty')), findsNothing);
    await graph(null, atTip: false);
    expect(text(tester, 'reserve-tally-partial'), kQrTallyReading);
    expect(text(tester, 'reserve-tally-epoch'), 'Ballot of epoch $kSheUnknown');
    // Plain words only.
    final src = File('lib/qr/qr_reserve_tally_graph.dart').readAsStringSync() + File('lib/qr/qr_ballot_tally.dart').readAsStringSync();
    for (final word in ['QUILL', 'DEX', 'testnet', 'interest', 'earn', 'earns', 'yield', 'annual']) {
      expect(RegExp('\\b$word\\b', caseSensitive: word != 'DEX').hasMatch(src), isFalse, reason: word);
    }
  });
}
