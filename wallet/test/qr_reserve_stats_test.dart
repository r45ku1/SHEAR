// Live figures of the wallet's locks on Vortex -> The Reserve (Owner order C-1271): what is locked,
// in how many locks, the locked return building in the period that runs, the locked return of
// ended periods ready to claim, and the blocks (exact) and time (about, from the chain's 90 s
// target) to the end of the period and of the epoch. Every figure is worked out from the
// wallet's own lock book and the blocks it has read (C-519): a wallet that reads the chain again
// from its seed shows the same, and the figure ready to claim is what the stake claims the
// wallet builds now mint (qr_reserve_build.dart). Over the shared vector chain
// (crypto/vectors/qr_wallet_lock.json: the developer network's clock, 30-block periods) and
// blocks the test makes on top of it, with a stand-in node on the wallet's own machine.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_reserve_stats.dart';
import 'package:shear_wallet/qr/qr_reserve_stats_card.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/she_figure.dart';
import 'package:shear_wallet/shear_units.dart';

/// The chain the stand-in node serves: blocks of the vector chain as they are, empty blocks
/// made on top of them, and a way back to any height (qr_claim_reorg_release_test.dart).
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

  BigInt get tipMs => _tip.timeMs;

  void _put(Uint8List header, Object? served) {
    final got = maker.addBlock(blocks.length + 1, header, served);
    expect(got.ok, isTrue, reason: 'block ${blocks.length + 1} ${got.reason}');
    blocks.add((header: header, served: served));
    _snaps[blocks.length] = maker.snapshot(light: true);
  }

  void take(Map<String, dynamic> b) => _put(qrHexBytes(b['header']), qrWireDecode(qrHexBytes(b['served'])));

  /// The next block, with these items (none: an empty block); `mark` (its nonce) tells two
  /// branches apart.
  void add({int mark = 0, List<Map<String, Object?>> items = const []}) {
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
    _put(header, served);
  }

  void back(int height) {
    maker.restore(_snaps[height]!);
    blocks.removeRange(height, blocks.length);
    _snaps.removeWhere((h, _) => h > height);
  }
}

/// A lock transaction of another wallet (one lock of pi SHE): every field the chain fixes by a
/// proof is a made-up digest, as the wallet reads what the block shows (qr_reserve_tally_test).
Map<String, Object?> _otherLock(int id) {
  Uint8List d(int part) => Uint8List(48)
    ..[0] = part
    ..[1] = id
    ..[47] = 0x5a;
  final core = BytesBuilder()
    ..add('QLK1'.codeUnits)
    ..add(d(1))
    ..add(d(2))
    ..add(d(3));
  for (var j = 0; j < qrLockSlotCount; j++) {
    core.add(d(0x20 + j));
  }
  core
    ..add(d(4))
    ..add((ByteData(8)..setUint64(0, 100, Endian.little)).buffer.asUint8List())
    ..add([1, 0]);
  return {
    'kind': qrKindLock,
    'core': core.toBytes(),
    'cts': [Uint8List(qrDeliveryCtBytes)..[0] = id, Uint8List(qrDeliveryCtBytes)..[0] = id + 1],
  };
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

// The Owner's legal wording rule: the Reserve says stake claim and locked return, never how
// the return is set, and never these.
final _banned = RegExp(
    r'\b(rewards?|interest|earn(s|ed|ing|ings)?|yields?|apy|apr|annual(ly)?|rates?|bps|basis points?|per ?cent|savings|investment|quill|dex|testnet|launch(es|ed)?)\b|%',
    caseSensitive: false);

/// The quoted string literals on each code line of `file` (comment lines skipped).
List<String> _literals(String file) {
  final out = <String>[];
  final quoted = RegExp(r"'((?:[^'\\]|\\.)*)'|" r'"((?:[^"\\]|\\.)*)"');
  for (final raw in File(file).readAsLinesSync()) {
    final line = raw.trimLeft();
    if (line.startsWith('//')) continue;
    for (final m in quoted.allMatches(line)) {
      out.add(m.group(1) ?? m.group(2) ?? '');
    }
  }
  return out;
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final book = qrHexBytes(v['book']);
  final keys = QrWalletKeys.fromSeed(qrHexBytes(v['seed']));
  final pi = qrLockUnits[0], big = qrLockUnits[1];
  // One full period's locked return of each unit on this chain, as the builder mints it.
  final piPeriod = BigInt.from(551742209), bigPeriod = BigInt.from(907981250);
  BigInt n(int k) => BigInt.from(k);
  BigInt timeAt(int h) => qrDecodeHeader(qrHexBytes(blocks[h - 1]['header'])).timeMs;

  /// A wallet that reads the vector chain from its seed alone, up to `height`.
  QrWalletLedger read(int height) {
    final l = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0));
    for (var h = 1; h <= height; h++) {
      final got = l.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served'])));
      expect(got.ok, isTrue, reason: 'block $h ${got.reason}');
    }
    return l;
  }

  QrReserveStats stats(QrWalletLedger l) => qrReserveStats(l.locks, lastBlockMs: timeAt(l.height));

  /// What the stake claims of each lock built now mint, one after another: the builder's mint
  /// for its next claim, times the ended periods it has not claimed.
  BigInt builderMint(QrWalletLedger l, int position) =>
      qrBuildReserve(ledger: l, mode: 'claim', lock: position, fee: BigInt.from(100), book: book).mint;

  test('no lock: no figure', () {
    final l = read(48);
    final s = stats(l);
    expect(s.count, 0);
    expect(s.locked, BigInt.zero);
    expect(s.ready, BigInt.zero);
    expect(s.readyClaims, 0);
    expect(s.locks, isEmpty);
  }, skip: skip);

  test('locks in an open period: what is locked, and the locked return building where a lock is held for the period that runs', () {
    // Block 50 made two locks of pi SHE and one of 5.17 SHE in period 2 (blocks 31 to 60), past
    // the grace window: each is first held in full for period 3 (blocks 61 to 90).
    var s = stats(read(55));
    expect(s.count, 3);
    expect(s.locked, pi * n(2) + big);
    expect(s.waiting, isFalse);
    expect(s.period, 2);
    expect(s.periodEndsIn, 5, reason: 'blocks 56 to 60 are left of period 2');
    expect(s.epochEndsIn, 480 - 55);
    expect(s.building, BigInt.zero, reason: 'no lock is held for the whole of period 2: nothing builds there');
    expect(s.buildingLocks, 0);
    expect(s.ready, BigInt.zero);
    s = stats(read(70));
    expect(s.period, 3);
    expect(s.periodEndsIn, 20);
    expect(s.building, piPeriod * n(2) + bigPeriod);
    expect(s.buildingLocks, 3);
    expect(s.ready, BigInt.zero, reason: 'period 3 has not ended');
    expect(s.readyClaims, 0);
  }, skip: skip);

  test('an ended period: the locked return ready to claim is what the stake claims the builder makes now mint', () {
    // Block 104: period 3 has ended (block 90) and period 4 runs to block 120.
    var l = read(104);
    var s = stats(l);
    expect(s.periodEndsIn, 16);
    expect(s.readyClaims, 3);
    expect(s.ready, piPeriod * n(2) + bigPeriod);
    expect(s.building, piPeriod * n(2) + bigPeriod);
    for (final k in s.locks) {
      expect(k.readyPeriods, 1);
      expect(k.ready, builderMint(l, k.position), reason: 'lock ${k.position}');
    }
    // Block 120 ends period 4: two ended periods for the locks that claimed none, one for the
    // lock that claimed period 3 at block 106.
    l = read(120);
    s = stats(l);
    expect({for (final k in s.locks) k.position: k.readyPeriods}, {32: 2, 33: 2, 34: 1});
    for (final k in s.locks) {
      expect(k.ready, builderMint(l, k.position) * n(k.readyPeriods), reason: 'lock ${k.position}');
    }
    expect(s.ready, bigPeriod * n(2) + piPeriod * n(3));
    expect(s.readyClaims, 5);
    // Block 488: epoch 0 has ended and epoch 1 waits for its first lock. Every period of epoch 0
    // has ended; the lock made in the cutoff (35) is first held for epoch 1, which has not begun.
    l = read(488);
    s = stats(l);
    expect(s.waiting, isTrue);
    expect(s.building, isNull, reason: 'no period runs while an epoch waits');
    expect(s.periodEndsIn, isNull);
    expect(s.epochEndsIn, isNull);
    expect({for (final k in s.locks) k.position: k.readyPeriods}, {32: 14, 33: 14, 34: 13, 35: 0});
    for (final k in s.locks.where((k) => k.readyPeriods > 0)) {
      expect(k.ready, builderMint(l, k.position) * n(k.readyPeriods), reason: 'lock ${k.position}');
    }
    expect(s.ready, bigPeriod * n(14) + piPeriod * n(27));
  }, skip: skip);

  test('a lock with ended periods in two epochs: ready counts every period the stake claims in order would mint', () {
    // The vector chain to block 488 (epoch 0 has ended, epoch 1 waits), then blocks made here:
    // block 489 starts epoch 1 with a lock of another wallet, and the chain runs to block 579, so
    // three periods of epoch 1 have ended (blocks 489 to 578).
    final chain = _Chain(QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), genesis);
    for (var h = 1; h <= 488; h++) {
      chain.take(blocks[h - 1]);
    }
    chain.add(items: [_otherLock(1)]);
    while (chain.height < 579) {
      chain.add();
    }
    final l = chain.maker;
    expect(l.locks.epoch.waiting, isFalse);
    expect(l.locks.nextEpoch, 1);
    expect(l.locks.lastEndedPeriod(1), qrReservePeriods + 2);
    final s = qrReserveStats(l.locks);
    // Locks 32 and 33 claimed nothing: periods 2 to 15 of epoch 0, then the three ended in epoch
    // 1 (the claim of period 15 moves the lock's next period into epoch 1). Lock 34 claimed
    // period 3 at block 106. Lock 35, made in the cutoff, is first held for epoch 1.
    expect({for (final k in s.locks) k.position: k.readyPeriods}, {32: 17, 33: 17, 34: 16, 35: 3});
    expect(s.readyClaims, 53);
    var sum = BigInt.zero;
    for (final k in s.locks) {
      expect(k.ready, builderMint(l, k.position) * n(k.readyPeriods), reason: 'lock ${k.position}');
      sum += k.ready!;
    }
    expect(s.ready, sum);
    expect(s.ready, bigPeriod * n(17) + piPeriod * n(36));
  }, skip: skip);

  test('a wallet read again from its file shows the same figures', () {
    final l = read(120);
    final again = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0))
      ..restore(QrLedgerSnapshot.fromJson(jsonDecode(jsonEncode(l.snapshot().toJson())), keys));
    final a = stats(l), b = qrReserveStats(again.locks, lastBlockMs: timeAt(120));
    expect([b.count, b.locked, b.building, b.ready, b.readyClaims, b.periodEndsIn, b.epochEndsIn], [a.count, a.locked, a.building, a.ready, a.readyClaims, a.periodEndsIn, a.epochEndsIn]);
  }, skip: skip);

  test('time to a period end is about: the target block time from the last block, never below none', () {
    final last = BigInt.from(1800009360000);
    expect(qrReserveAboutMs(16, last, last + BigInt.from(30000)), 16 * 90000 - 30000);
    expect(qrReserveAboutMs(1, last, last + BigInt.from(200000)), 0);
    expect(qrAboutText(1410000), 'about 23 min 30 s');
    expect(qrAboutText(59000), 'about 59 s');
    expect(qrAboutText(2 * 3600000 + 5 * 60000 + 7000), 'about 2 h 05 min 07 s');
    expect(qrAboutText(9 * 86400000 + 8 * 3600000), 'about 9 d 08 h 00 min 00 s');
    expect(qrAboutText(0), 'about 0 s');
  });

  // The card on a wallet that follows the stand-in node; `now` is the wallet's clock.
  var now = BigInt.zero;
  ({QrWalletController c, _Chain chain}) open(int upTo) {
    final chain = _Chain(QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), genesis);
    for (var h = 1; h <= upTo; h++) {
      chain.take(blocks[h - 1]);
    }
    final node = _Node(chain, genesis.timeMs);
    final c = QrWalletController(
      sync: QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), genesis: genesis, hash: (_) => null, nowMs: () => now),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (_) async {},
    );
    now = chain.tipMs + BigInt.from(30000);
    return (c: c, chain: chain);
  }

  Future<void> toTip(WidgetTester tester, QrWalletController c) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await c.round();
        if (c.phase == QrWalletPhase.atTip && c.sync.ledger.height == c.nodeTip) break;
      }
    });
    expect(c.phase, QrWalletPhase.atTip);
    await tester.pump();
  }

  Future<void> show(WidgetTester tester, QrWalletController? c) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: QrReserveStatsCard(controller: c)))));

  String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
  // Every line of the card, its SheText lines included.
  List<String> shown(WidgetTester tester) => [
        for (final t in tester.widgetList<Text>(find.descendant(of: find.byKey(const Key('reserve-stats')), matching: find.byWidgetPredicate((w) => w is Text)))) t.data ?? '',
      ];

  testWidgets('the card: no wallet or not at the tip says so, with no figure', (tester) async {
    await show(tester, null);
    expect(find.byKey(const Key('reserve-stats')), findsOneWidget);
    expect(text(tester, 'reserve-stats-locked'), 'Locked: $kSheUnknown');
    expect(text(tester, 'reserve-stats-ready'), 'Return ready to claim: $kSheUnknown');
    expect(shown(tester).join(' '), contains('Not known until the wallet is at the tip.'));
    for (final t in shown(tester)) {
      expect(_banned.hasMatch(t), isFalse, reason: t);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the card: a wallet with no lock shows plain text and no figure', (tester) async {
    final w = open(48);
    addTearDown(w.c.dispose);
    await show(tester, w.c);
    expect(text(tester, 'reserve-stats-locked'), 'Locked: $kSheUnknown', reason: 'syncing: no figure yet');
    await toTip(tester, w.c);
    expect(shown(tester), contains('This wallet holds no lock.'));
    for (final k in ['reserve-stats-locked', 'reserve-stats-count', 'reserve-stats-building', 'reserve-stats-ready', 'reserve-stats-ends']) {
      expect(find.byKey(Key(k)), findsNothing, reason: k);
    }
    await tester.pumpWidget(const SizedBox());
  }, skip: skip != null);

  testWidgets('the card follows each new block and a reorg, and ticks the time left once a second between blocks', (tester) async {
    final w = open(104);
    addTearDown(w.c.dispose);
    await show(tester, w.c);
    await toTip(tester, w.c);
    final spendable = w.c.spendable;
    final four = sheText(piPeriod * n(2) + bigPeriod);
    expect(text(tester, 'reserve-stats-count'), 'Locks: 3');
    expect(text(tester, 'reserve-stats-locked'), 'Locked: ${sheText(pi * n(2) + big)} SHE');
    expect(text(tester, 'reserve-stats-building'), 'Return building this period: $four SHE');
    expect(text(tester, 'reserve-stats-ready'), 'Return ready to claim: $four SHE in 3 stake claims');
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 16 blocks, about 23 min 30 s');
    expect(text(tester, 'reserve-stats-epoch-ends'), 'Epoch ends in: 376 blocks, about 9 h 23 min 30 s');
    // Each SHE figure of the card is drawn as every SHE figure is (C-590: the last two decimals
    // small): SheText, under the same keys.
    for (final k in ['reserve-stats-locked', 'reserve-stats-building', 'reserve-stats-ready']) {
      expect(tester.widget(find.byKey(Key(k))), isA<SheText>(), reason: k);
    }
    expect(find.descendant(of: find.byKey(const Key('reserve-stats')), matching: find.byType(SheText)), findsNWidgets(3));
    // Between blocks the time left counts down once a second; the blocks left do not move.
    now += BigInt.from(1000);
    await tester.pump(const Duration(seconds: 1));
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 16 blocks, about 23 min 29 s');
    now += BigInt.from(1000);
    await tester.pump(const Duration(seconds: 1));
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 16 blocks, about 23 min 28 s');
    // Block 105 lands (nothing of this wallet's in it): one block fewer, the clock starts again
    // from the new block.
    w.chain.take(blocks[104]);
    now = w.chain.tipMs + BigInt.from(30000);
    await toTip(tester, w.c);
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 15 blocks, about 22 min 00 s');
    expect(text(tester, 'reserve-stats-ready'), 'Return ready to claim: $four SHE in 3 stake claims');
    // Block 106 holds the stake claim of period 3 of a lock of pi SHE (and two votes).
    w.chain.take(blocks[105]);
    now = w.chain.tipMs + BigInt.from(30000);
    await toTip(tester, w.c);
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 14 blocks, about 20 min 30 s');
    expect(text(tester, 'reserve-stats-ready'), 'Return ready to claim: ${sheText(piPeriod + bigPeriod)} SHE in 2 stake claims');
    expect(text(tester, 'reserve-stats-building'), 'Return building this period: $four SHE');
    expect(text(tester, 'reserve-stats-count'), 'Locks: 3');
    // A heavier branch from block 104 holds no claim: the figures go back to the chain's.
    w.chain.back(104);
    for (var i = 0; i < 3; i++) {
      w.chain.add(mark: 1);
    }
    now = w.chain.tipMs + BigInt.from(30000);
    await toTip(tester, w.c);
    expect(w.c.sync.ledger.height, 107);
    expect(text(tester, 'reserve-stats-ready'), 'Return ready to claim: $four SHE in 3 stake claims');
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 13 blocks, about 19 min 00 s');
    now += BigInt.from(1000);
    await tester.pump(const Duration(seconds: 1));
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: 13 blocks, about 18 min 59 s');
    // No figure here is part of Spendable, and the card changes none.
    expect(w.c.spendable, isNotNull);
    expect(spendable, isNotNull);
    for (final t in shown(tester)) {
      expect(_banned.hasMatch(t), isFalse, reason: t);
    }
    // Gone from the screen: its clock stops with it.
    await tester.pumpWidget(const SizedBox());
  }, skip: skip != null);

  testWidgets('the card while an epoch waits: no period runs, and what is ready to claim', (tester) async {
    final w = open(488);
    addTearDown(w.c.dispose);
    await show(tester, w.c);
    await toTip(tester, w.c);
    expect(text(tester, 'reserve-stats-count'), 'Locks: 4');
    expect(text(tester, 'reserve-stats-ready'), 'Return ready to claim: ${sheText(bigPeriod * n(14) + piPeriod * n(27))} SHE in 41 stake claims');
    expect(text(tester, 'reserve-stats-building'), 'Return building this period: none. No period runs until the next epoch starts with its first lock.');
    expect(text(tester, 'reserve-stats-ends'), 'Period ends in: no period runs now.');
    expect(tester.widget(find.byKey(const Key('reserve-stats-locked'))), isA<SheText>());
    expect(tester.widget(find.byKey(const Key('reserve-stats-ready'))), isA<SheText>());
    final before = text(tester, 'reserve-stats-ready');
    now += BigInt.from(5000);
    await tester.pump(const Duration(seconds: 5));
    expect(text(tester, 'reserve-stats-ready'), before);
    for (final t in shown(tester)) {
      expect(_banned.hasMatch(t), isFalse, reason: t);
    }
    await tester.pumpWidget(const SizedBox());
  }, skip: skip != null);

  test('wording: the card and its figures never say what the legal rule keeps out', () {
    for (final file in ['lib/qr/qr_reserve_stats_card.dart', 'lib/qr/qr_reserve_stats.dart']) {
      final hits = _literals(file).where(_banned.hasMatch).toList();
      expect(hits, isEmpty, reason: '$file: $hits');
    }
    final card = File('lib/qr/qr_reserve_stats_card.dart').readAsStringSync();
    for (final k in ['reserve-stats', 'reserve-stats-locked', 'reserve-stats-count', 'reserve-stats-building', 'reserve-stats-ready', 'reserve-stats-ends']) {
      expect(card, contains("Key('$k')"), reason: k);
    }
    // The card ticks with a timer of its own, which it stops when it goes.
    expect(card, contains('Timer.periodic(const Duration(seconds: 1)'));
    expect(card, contains('_tick?.cancel()'));
  });
}
