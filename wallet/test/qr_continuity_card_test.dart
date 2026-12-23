// The Block continuity card on the new chain (Owner report C-1277, 20 Dec, Windows Continuum,
// block 500): the card said "Height: 0" beside "Checked to block 500, the tip of the node
// followed.", and Hash bonus, VAULT and Extra minted as 0 SHE. Its rows came from the old
// chain's book, which never reads a block of the new chain.
//
// On the new chain every row of the card is the open wallet's own live figure or it is left out
// (qr_continuity_rows.dart): Height is the block the wallet read to, Reserve (this wallet) is
// what its live locks hold, exact to the unit, and the rows the wallet holds no chain-proven
// figure for (the hash bonus, the extra minted) are not shown at all, never as 0. VAULT is called
// Reserve on both chains. The FULL NODE badge at the top right keeps the card's padding from the
// window's edge and is never cut, at every desktop window width.
//
// The rows: over the shared vector chain (crypto/vectors/qr_wallet_lock.json: this wallet locks
// pi SHE twice and 5.17 SHE once, votes, claims and withdraws). The screen: the real app on the
// network a build joins, with blocks the test makes on a ledger of the wallet's own seed (a
// mined claim, then a lock of pi SHE, then one of 5.17 SHE), served by a stand-in node.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_continuity_rows.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/she_figure.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'test-pass-1';

/// The chain the stand-in node serves: blocks made on a ledger of the wallet's seed that reads
/// every block (it holds the note, claim and lock trees the next block's roots come from).
class _Chain {
  _Chain(this.maker, this.genesis);
  final QrWalletLedger maker;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];
  int get height => blocks.length;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  void add({List<Map<String, Object>> credits = const [], List<Map<String, Object?>> items = const []}) {
    final height = blocks.length + 1;
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final body = <Object?>[
      for (final w in items) <String, Object?>{'kind': w['kind'], 'core': w['core'], 'cts': w['cts']},
    ];
    final roots = qrTierRoots(body, null, empty);
    final notes = [for (final t in qrPrunedTxNotes(body)) for (final n in t) n.cm];
    final leaves = <Uint8List>[
      for (final c in credits) qrClaimLeaf(c['commitment'] as Uint8List, c['amount'] as BigInt),
    ];
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': maker.tree.rootWith(notes),
      'claimRoot': maker.claimTree.rootWith(leaves),
      'lockRoot': maker.locks.rootWith(maker.locks.plan(height, body, maker.keys)),
      'dagRoot': empty,
      'nextRoot': empty,
      'seatRoot': empty,
      'items': BigInt.from(body.length),
      'nullifiers': BigInt.zero,
      'claimNullifiers': BigInt.zero,
      'bytes': BigInt.zero,
    };
    final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
    final served = <String, Object>{
      'coinbase': coinbase,
      'template': template,
      'body': <String, Object>{'items': body, 'proofRoot': empty},
      'credits': credits,
    };
    final parent = _tip;
    final header = Uint8List(qrHeaderLen);
    final d = ByteData.sublistView(header);
    d.setUint32(0, qrHeaderVersion, Endian.little);
    header.setRange(4, 52, parent.id);
    header.setRange(52, 100, qrBodyRootFrom(template, qrCoinbaseDigest(coinbase)));
    d.setUint64(100, (parent.timeMs + BigInt.from(90000)).toInt(), Endian.little);
    d.setUint32(108, qrBitsAfter(genesis, parent), Endian.little);
    final got = maker.addBlock(height, header, served);
    expect(got.ok, isTrue, reason: 'block $height ${got.reason}');
    blocks.add((header: header, served: served));
  }

  void empty(int upTo) {
    while (height < upTo) {
      add();
    }
  }
}

class _ChainNode implements QrWalletSource {
  _ChainNode(this.chain);
  final _Chain chain;
  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  @override
  void close([String reason = 'done']) {}
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

final BigInt _she = BigInt.from(100000000000);
final BigInt _levy = BigInt.from(1000);

QrNetwork get _net => qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);

/// The wallet of `seed` on the network a build joins: block 10 credits two of its shares of
/// 5 SHE, block 11 lands their claim, block 25 a lock of pi SHE; the tip is block 28.
_Chain _story(Uint8List seed) {
  final keys = QrWalletKeys.fromSeed(seed);
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  final cms = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < 2; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = 0x61;
    cms.add(qrShareCommit(claimTag, secret));
    lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(cms.last)}));
  }
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: _net.reserve)..importMinedShares(lines.toString());
  final chain = _Chain(maker, _net.genesis);
  chain.empty(9);
  chain.add(credits: [
    for (final cm in cms) {'amount': BigInt.from(5) * _she, 'commitment': cm},
  ]);
  chain.add(items: [qrBuildClaim(ledger: maker, fee: _levy, book: _net.book).wireItem(Uint8List(0))]);
  chain.empty(24);
  chain.add(items: [qrBuildLock(ledger: maker, locks: 1, unit: 0, fee: _levy, book: _net.book).wireItem(Uint8List(0))]);
  chain.empty(28);
  return chain;
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
  final seed = qrHexBytes(v['seed']);
  final book = qrHexBytes(v['book']);

  QrWalletLedger fresh({Uint8List? of}) => QrWalletLedger(keys: QrWalletKeys.fromSeed(of ?? seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest, book: book);
  void readTo(QrWalletLedger ledger, int height) {
    for (var h = ledger.height + 1; h <= height; h++) {
      final r = ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served'])));
      expect(r.reason, isNull, reason: 'block $h');
    }
  }

  // What the vector says this wallet's live locks hold at a stage: the oracle, not the ledger.
  BigInt lockedAt(int height) => (stages.firstWhere((s) => s['height'] == height)['locks'] as List)
      .fold<BigInt>(BigInt.zero, (sum, l) => sum + BigInt.parse((l as Map)['value'] as String));

  String? valueOf(List<QrContinuityRow> rows, String key) => rows.firstWhere((r) => r.key == key).value;

  group('rows from the new-chain ledger', () {
    test('at the tip: Height is the block read, Reserve (this wallet) is its live locks exact to the unit, and the rows with no chain-proven figure are left out', () {
      final ledger = fresh();
      readTo(ledger, 104);
      expect(lockedAt(104), greaterThan(BigInt.zero), reason: 'the vector holds locks of this wallet at block 104');
      final rows = qrContinuityRows(ledger, phase: QrWalletPhase.atTip);
      expect(valueOf(rows, 'continuum-height'), '104');
      expect(valueOf(rows, 'continuum-vault'), '${sheText(lockedAt(104))} SHE');
      expect(valueOf(rows, 'continuum-vault'), '${sheText(ledger.locks.live.fold<BigInt>(BigInt.zero, (s, l) => s + l.value))} SHE', reason: 'the lock book total');
      expect(rows.firstWhere((r) => r.key == 'continuum-vault').label, 'Reserve (this wallet)');
      // DINS credits mix the pot, the hash bonus and the levies; the wallet holds no sum of the
      // chain's stake-claim mints: no figure, so no row.
      expect(valueOf(rows, 'continuum-hash-bonus'), isNull);
      expect(valueOf(rows, 'continuum-extra-minted'), isNull);
      final shown = qrContinuityShown(rows);
      expect([for (final r in shown) r.key], ['continuum-height', 'continuum-vault']);
      for (final r in shown) {
        expect(r.value, isNot('0'), reason: '$r');
        expect(r.value!.startsWith('0 '), isFalse, reason: '$r');
        expect(r.label, isNot('VAULT'));
      }
    }, skip: skip);

    test('the rows move as blocks land: a later block names its own height and the locks it leaves', () {
      final ledger = fresh();
      readTo(ledger, 104);
      final before = qrContinuityRows(ledger, phase: QrWalletPhase.atTip);
      readTo(ledger, 488);
      final after = qrContinuityRows(ledger, phase: QrWalletPhase.atTip);
      expect(valueOf(after, 'continuum-height'), '488');
      expect(valueOf(after, 'continuum-vault'), '${sheText(lockedAt(488))} SHE');
      expect(lockedAt(488), isNot(lockedAt(104)), reason: 'the vector locks once more by block 488');
      expect(valueOf(after, 'continuum-vault'), isNot(valueOf(before, 'continuum-vault')));
    }, skip: skip);

    test('unknown is a dash, never 0: no wallet open, no node answered, and the locks off the tip', () {
      for (final phase in [null, QrWalletPhase.starting, QrWalletPhase.noNode]) {
        final rows = qrContinuityShown(qrContinuityRows(null, phase: phase));
        expect([for (final r in rows) r.value], [kSheUnknown, kSheUnknown], reason: 'no wallet open, $phase');
      }
      final ledger = fresh();
      readTo(ledger, 104);
      for (final phase in [QrWalletPhase.starting, QrWalletPhase.noNode]) {
        final rows = qrContinuityRows(ledger, phase: phase);
        expect(valueOf(rows, 'continuum-height'), kSheUnknown, reason: 'a saved height is not a live one ($phase)');
        expect(valueOf(rows, 'continuum-vault'), kSheUnknown, reason: '$phase');
      }
      // Syncing with no node of the chain answered in this run: a saved height, not a live one.
      final rows = qrContinuityRows(ledger, phase: QrWalletPhase.syncing);
      expect(valueOf(rows, 'continuum-height'), kSheUnknown, reason: 'no node answered in this run');
      expect(valueOf(rows, 'continuum-vault'), kSheUnknown);
      // Syncing once a node of the chain has answered: the block read so far (as "Checking the
      // chain: block N" says), still no locks figure.
      final live = qrContinuityRows(ledger, phase: QrWalletPhase.syncing, nodeAnswered: true);
      expect(valueOf(live, 'continuum-height'), '104');
      expect(valueOf(live, 'continuum-vault'), kSheUnknown);
      for (final phase in [QrWalletPhase.starting, QrWalletPhase.noNode]) {
        expect(valueOf(qrContinuityRows(ledger, phase: phase, nodeAnswered: true), 'continuum-height'), kSheUnknown, reason: '$phase');
      }
      expect(qrContinuityRowsOf(null).map((r) => r.value).toList(), [kSheUnknown, kSheUnknown]);
    }, skip: skip);

    test('Height is a dash while syncing with no node answered: a wallet on hold whose only node never answers', () async {
      final g = v['genesis'] as Map<String, dynamic>;
      final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
      final ledger = fresh();
      final sync = QrWalletSync(ledger: ledger, genesis: genesis, hash: (_) => null, nowMs: () => genesis.timeMs);
      // The height a wallet file holds: read in an earlier run, not from a node of this run.
      readTo(ledger, 104);
      var dials = 0;
      final c = QrWalletController(
        sync: sync,
        nodes: () => [const QrNodeAddress('only', 30604)],
        connect: (_) async {
          dials += 1;
          throw const SocketException('no route');
        },
        save: (_) async {},
        hold: true,
        pickTimeout: const Duration(milliseconds: 50),
      );
      addTearDown(c.dispose);
      await c.round();
      expect(dials, greaterThan(0));
      expect(c.phase, QrWalletPhase.noNode, reason: 'nothing is read from any node, also when the app holds its node');
      expect(c.nodeTip, isNull, reason: 'no node answered');
      expect(c.sync.ledger.height, 104);
      final rows = qrContinuityRowsOf(c);
      expect(valueOf(rows, 'continuum-height'), kSheUnknown, reason: 'a saved height is not a live one (the top bar shows none either)');
      expect(valueOf(rows, 'continuum-vault'), kSheUnknown);
    }, skip: skip);

    test('a wallet with no locks at the tip shows its true none, read from the chain', () {
      final ledger = fresh(of: Uint8List(32)..[0] = 9);
      readTo(ledger, 104);
      final rows = qrContinuityRows(ledger, phase: QrWalletPhase.atTip);
      expect(valueOf(rows, 'continuum-height'), '104');
      expect(valueOf(rows, 'continuum-vault'), '${sheText(BigInt.zero)} SHE');
    }, skip: skip);

    test('no row of the card says earned, interest, yield, reward, annual or VAULT', () {
      final src = File('lib/qr/qr_continuity_rows.dart').readAsStringSync();
      final labels = RegExp(r"label: '([^']*)'").allMatches(src).map((m) => m.group(1)!).toList()
        ..add(kQrContinuityReserveLabel);
      expect(labels, containsAll(['Height', 'Hash bonus', 'Extra minted']));
      for (final l in labels) {
        expect(RegExp(r'earn|interest|yield|reward|annual|VAULT|QUILL|DEX|testnet', caseSensitive: false).hasMatch(l), isFalse, reason: l);
      }
    });
  });

  // The real app on the new chain, on a desktop.
  Future<ShearSession> session(WidgetTester tester) async {
    final dir = Directory.systemTemp.createTempSync('qr-continuity-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final s = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await s.loadOrCreate();
      s.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
      s.qrNodes = const ['devnode.example:30604'];
      s.closureSendMode = kClosureModeFull;
      await s.setPassword(_pw);
      await s.persist();
    });
    return s;
  }

  Future<void> pumpApp(WidgetTester tester, ShearSession s, QrWalletSource node, Size size) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = _net.genesis.timeMs + BigInt.from(86400000);
    await tester.pumpWidget(ShearWalletApp(
      session: s,
      ledger: ShearLedger()..bindIdentity(s.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
      newChain: true,
      qrConnect: (_) async => node,
      // A hash that meets any work: the stand-in node made no real work.
      qrHash: (_) => Uint8List(32)..[31] = 1,
      qrNowMs: () => now,
      qrProve: (_) async => Uint8List(0),
    ));
  }

  Future<bool> pumpUntil(WidgetTester tester, bool Function() done, {int rounds = 800}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      final blown = tester.takeException();
      expect(blown, isNull, reason: 'a frame threw: $blown');
      if (done()) return true;
    }
    return done();
  }

  String follow(WidgetTester tester) {
    final f = find.byKey(const Key('qr-follow'), skipOffstage: false);
    return f.evaluate().isEmpty ? '' : (tester.widget<Text>(f).data ?? '');
  }

  Future<void> atTip(WidgetTester tester, int height) async {
    final ok = await pumpUntil(tester, () => follow(tester).contains('Checked to block $height,'));
    expect(ok, isTrue, reason: 'the wallet reads to block $height: ${follow(tester)}');
  }

  // The card's table, label to value, in order.
  Map<String, String> card(WidgetTester tester) {
    final table = find.descendant(of: find.byKey(const Key('continuum-stats'), skipOffstage: false), matching: find.byType(Table), skipOffstage: false);
    expect(table, findsOneWidget, reason: 'the Block continuity card is on the desktop Continuum screen');
    final texts = [
      for (final w in tester.widgetList<SheText>(find.descendant(of: table, matching: find.byType(SheText), skipOffstage: false))) w.data ?? '',
    ];
    expect(texts.length.isEven, isTrue, reason: '$texts');
    return {for (var i = 0; i < texts.length; i += 2) texts[i]: texts[i + 1]};
  }

  testWidgets('the desktop Continuum card on the new chain: Height is the block "Checked to block" names, Reserve is this wallet\'s locks, no 0 painted, and both move as blocks land', (tester) async {
    final s = await session(tester);
    final chain = _story(s.identity!.seedBytes);
    await pumpApp(tester, s, _ChainNode(chain), const Size(1280, 1600));
    await atTip(tester, 28);
    var rows = card(tester);
    expect(chain.maker.locked, qrLockUnits[0], reason: 'control: one lock of pi SHE on the chain');
    expect(rows['Height'], '28', reason: 'beside "${follow(tester)}": $rows');
    expect(rows['Reserve (this wallet)'], '${sheText(qrLockUnits[0])} SHE', reason: '$rows');
    expect(rows.containsKey('VAULT'), isFalse, reason: '$rows');
    expect(rows.containsKey('Hash bonus'), isFalse, reason: 'no chain-proven figure: left out, never 0 ($rows)');
    expect(rows.containsKey('Extra minted'), isFalse, reason: 'no chain-proven figure: left out, never 0 ($rows)');
    for (final e in rows.entries) {
      expect(e.value == '0' || e.value.startsWith('0 ') || e.value.contains(' 0 SHE'), isFalse, reason: 'no figure painted as 0: $rows');
      expect(e.value.contains('earned') || e.key.contains('earned'), isFalse, reason: '$rows');
    }
    // A lock of 5.17 SHE lands, from the change of the first, and more blocks come: the card
    // follows them.
    chain.empty(41);
    chain.add(items: [qrBuildLock(ledger: chain.maker, locks: 1, unit: 1, fee: _levy, book: _net.book).wireItem(Uint8List(0))]);
    chain.empty(44);
    expect(chain.maker.locked, qrLockUnits[0] + qrLockUnits[1], reason: 'control');
    await atTip(tester, 44);
    rows = card(tester);
    expect(rows['Height'], '44', reason: '$rows');
    expect(rows['Reserve (this wallet)'], '${sheText(qrLockUnits[0] + qrLockUnits[1])} SHE', reason: '$rows');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null);

  // The FULL NODE badge sat under the old corner ribbon and showed "FULL NO". At every desktop
  // window width it keeps at least the card padding (16) from the window's right edge, and its
  // text is whole: laid out at its full width, on one line, inside the window. The app sets no
  // minimum window size; 720 is the narrowest the two-pane Continuum takes.
  for (final width in const [720.0, 1024.0, 1280.0, 1920.0]) {
    testWidgets('the FULL NODE badge is whole and 16 from the right edge at a ${width.toInt()} wide window', (tester) async {
      final s = await session(tester);
      final keys = QrWalletKeys.fromSeed(s.identity!.seedBytes);
      final chain = _Chain(QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: _net.reserve), _net.genesis)..empty(16);
      await pumpApp(tester, s, _ChainNode(chain), Size(width, 1000));
      await atTip(tester, 16);
      final chip = find.byKey(const Key('wallet-mode-full-node'));
      expect(chip, findsOneWidget);
      expect(tester.widget<SheText>(chip).data, 'FULL NODE');
      final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: chip, matching: find.byType(RichText)));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.width + 0.01, greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)), reason: 'the badge text is laid out whole, not cut');
      final rect = tester.getRect(chip);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(width - 16), reason: 'the badge keeps the card padding from the right edge: $rect');
      // Whatever the bar shows last at the right keeps that padding too.
      final height = find.byKey(const Key('wallet-block-height'));
      expect(height, findsOneWidget);
      expect(tester.getRect(height).right, lessThanOrEqualTo(width - 16), reason: '${tester.getRect(height)}');
      expect(tester.getRect(height).left, greaterThanOrEqualTo(rect.right), reason: 'the height sits right of the badge');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: skip != null);

    testWidgets('with no height in the bar (no node of this chain answers), the FULL NODE badge is the last item, whole and 16 from the right edge at a ${width.toInt()} wide window', (tester) async {
      final s = await session(tester);
      await pumpApp(tester, s, _OtherChain(), Size(width, 1000));
      final chip = find.byKey(const Key('wallet-mode-full-node'));
      expect(await pumpUntil(tester, () => tester.any(chip), rounds: 200), isTrue);
      await pumpUntil(tester, () => false, rounds: 20);
      expect(find.byKey(const Key('wallet-block-height')), findsNothing, reason: 'control: no live height, the badge is last');
      expect(tester.widget<SheText>(chip).data, 'FULL NODE');
      final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: chip, matching: find.byType(RichText)));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.width + 0.01, greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)), reason: 'the badge text is laid out whole, not cut');
      final rect = tester.getRect(chip);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(width - 16), reason: 'the badge keeps the card padding from the right edge: $rect');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: skip != null);
  }
}

/// A node of another chain (another start): the wallet does not follow it, so no height is live.
class _OtherChain implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(0, 64, BigInt.zero);
  @override
  Future<List<Uint8List>> headers(int from) async => [];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];
  @override
  void close([String reason = 'done']) {}
}
