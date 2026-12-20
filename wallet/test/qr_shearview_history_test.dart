// Shearview History on the new chain (Owner report, 20 Dec): after mined claims landed, the tab
// still said "No landings yet." Every landing of this wallet's (a mined claim, a payment in, a
// send out once it is in a block) is a row with its height, kind, date, amount and snippet, built
// only from what the wallet read from blocks: a restore from the seed and the saved wallet opened
// again show the same rows, and a reorg that takes a landing away takes its row away. Tapping a
// row opens its Advanced / raw Tx detail, which names that transaction's digest and height. The
// empty-state text names no fixed pool fee percentage (the operator sets the pool fee).
//
// Over the real app on the network a build joins, with blocks the test makes on ledgers of the
// wallet's own seed and of another wallet's, served by a stand-in node.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart' show kQrSendLevy;
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/she_figure.dart';

const _pw = 'test-pass-1';

/// The chain the stand-in node serves: blocks made on ledgers that read every block (they hold
/// the note, claim and lock trees the next block's roots come from), and a way back to any height.
class _Chain {
  _Chain(this.ledgers, this.genesis) {
    _snaps[0] = [for (final l in ledgers) l.snapshot(light: true)];
  }

  final List<QrWalletLedger> ledgers;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];
  final Map<int, List<QrLedgerSnapshot>> _snaps = {};

  QrWalletLedger get maker => ledgers.first;
  int get height => blocks.length;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  /// The time of the block at `height`, as the screen writes a date.
  String dateAt(int height) =>
      DateTime.fromMillisecondsSinceEpoch(qrDecodeHeader(blocks[height - 1].header).timeMs.toInt(), isUtc: true).toIso8601String();

  /// The next block: these credits and these transaction items in it, on the schedule, its
  /// header linked to the tip. `mark` (its nonce) tells two branches apart.
  void add({List<Map<String, Object>> credits = const [], List<Map<String, Object?>> items = const [], int mark = 0}) {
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
    d.setUint64(112, mark, Endian.little);
    for (final l in ledgers) {
      final got = l.addBlock(height, header, served);
      expect(got.ok, isTrue, reason: 'block $height ${got.reason}');
    }
    blocks.add((header: header, served: served));
    _snaps[height] = [for (final l in ledgers) l.snapshot(light: true)];
  }

  void empty(int upTo, {int mark = 0}) {
    while (height < upTo) {
      add(mark: mark);
    }
  }

  /// The chain from here on is another branch: back to `height`.
  void back(int height) {
    for (var i = 0; i < ledgers.length; i++) {
      ledgers[i].restore(_snaps[height]![i]);
    }
    blocks.removeRange(height, blocks.length);
    _snaps.removeWhere((h, _) => h > height);
  }
}

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.chain);
  final _Chain chain;

  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  /// What the wallet handed in, in order.
  final List<Map<String, Object?>> handed = [];

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(item);
    return const QrSubmitAnswer(true, null);
  }
  @override
  void close([String reason = 'done']) {}
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

// A shares file of `n` shares of the wallet of `keys`: the text, and their commitments.
({String text, List<Uint8List> cms}) _shares(QrWalletKeys keys, int n, int tag) {
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  final cms = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = tag;
    cms.add(qrShareCommit(claimTag, secret));
    lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(cms.last)}));
  }
  return (text: lines.toString(), cms: cms);
}

final BigInt _she = BigInt.from(100000000000);
final BigInt _levy = BigInt.from(1000);
const _memo = 'thanks for the coffee';

/// The wallet of the app (the session's seed) and another wallet. Block 10 credits shares of
/// both; block 11 lands a claim of each; block 25 lands a payment of 7 SHE from the other wallet
/// to this one, with a memo; block 26 lands a send of 1 SHE from this wallet to the other; the
/// tip is block 28.
class _Story {
  _Story._(this.chain, this.claim, this.paid, this.sent);
  final _Chain chain;
  final QrBuiltClaim claim;
  final QrBuiltSpend paid;
  final QrBuiltSpend sent;

  static _Story make(Uint8List seed, QrNetwork net) {
    final keys = QrWalletKeys.fromSeed(seed);
    final other = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e);
    final mine = _shares(keys, 2, 0x61);
    final theirs = _shares(other, 2, 0x62);
    final a = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: net.reserve)..importMinedShares(mine.text);
    final b = QrWalletLedger(keys: other, codes: QrPrivateCodes.fresh(birth: 0), reserve: net.reserve)..importMinedShares(theirs.text);
    final chain = _Chain([a, b], net.genesis);
    chain.empty(9);
    chain.add(credits: [
      for (final cm in mine.cms) {'amount': BigInt.from(5) * _she, 'commitment': cm},
      for (final cm in theirs.cms) {'amount': BigInt.from(50) * _she, 'commitment': cm},
    ]);
    final claim = qrBuildClaim(ledger: a, fee: _levy, book: net.book);
    final theirClaim = qrBuildClaim(ledger: b, fee: _levy, book: net.book);
    chain.add(items: [claim.wireItem(Uint8List(0)), theirClaim.wireItem(Uint8List(0))]);
    chain.empty(24);
    final paid = qrBuildSpend(
      ledger: b,
      to: qrMainPayCode(keys, addressIndex: 0),
      amount: BigInt.from(7) * _she,
      fee: _levy,
      book: net.book,
      memo: Uint8List.fromList(utf8.encode(_memo)),
    );
    chain.add(items: [paid.wireItem(Uint8List(0))]);
    final sent = qrBuildSpend(ledger: a, to: qrMainPayCode(other, addressIndex: 0), amount: _she, fee: _levy, book: net.book);
    chain.add(items: [sent.wireItem(Uint8List(0))]);
    chain.empty(28);
    return _Story._(chain, claim, paid, sent);
  }
}

Future<ShearSession> _session(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('qr-history-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    await session.setPassword(_pw);
    await session.persist();
  });
  return session;
}

QrNetwork get _net => qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);

Future<void> _pumpApp(WidgetTester tester, ShearSession session, QrWalletSource Function() node) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final now = _net.genesis.timeMs + BigInt.from(86400000);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => node(),
    // A hash that meets any work: the stand-in node made no real work.
    qrHash: (_) => Uint8List(32)..[31] = 1,
    qrNowMs: () => now,
    // No proof is checked by the stand-in node.
    qrProve: (_) async => Uint8List(0),
  ));
}

/// Pump until [done], failing at the first exception a frame throws.
Future<bool> _pumpUntil(WidgetTester tester, bool Function() done, {int rounds = 400}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    final blown = tester.takeException();
    expect(blown, isNull, reason: 'a frame threw: $blown');
    if (done()) return true;
  }
  return done();
}

String _text(WidgetTester tester, Key key) {
  final f = find.byKey(key, skipOffstage: false);
  if (f.evaluate().isEmpty) return '';
  return [
    for (final w in tester.widgetList(find.descendant(of: f, matching: find.byWidgetPredicate((w) => w is Text || w is SelectableText), matchRoot: true, skipOffstage: false)))
      w is Text ? w.data ?? '' : (w as SelectableText).data ?? '',
  ].join(' | ');
}

Future<void> _atTip(WidgetTester tester, int height) async {
  final ok = await _pumpUntil(tester, () => _text(tester, const Key('qr-follow')).contains('Checked to block $height,'), rounds: 600);
  expect(ok, isTrue, reason: 'the wallet reads to block $height: ${_text(tester, const Key('qr-follow'))}');
}

Finder _dest(int i) => find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(i);

Key _row(int n) => Key('shearview-history-row-$n');

Future<void> _openShearview(WidgetTester tester) async {
  await tester.tap(_dest(4));
  await _pumpUntil(tester, () => false, rounds: 6);
}

List<String> _rows(WidgetTester tester) => [
      for (var n = 0; find.byKey(_row(n), skipOffstage: false).evaluate().isNotEmpty; n++) _text(tester, _row(n)),
    ];

void main() {
  final noLib = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  testWidgets('a landed mined claim, a payment in and a send out are each a Shearview History row with height, kind, date, amount and snippet', (tester) async {
    final session = await _session(tester);
    final s = _Story.make(session.identity!.seedBytes, _net);
    final node = _Node(s.chain);
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 28);
    await _openShearview(tester);
    expect(find.byKey(const Key('shearview-empty'), skipOffstage: false), findsNothing, reason: 'not "No landings yet." once claims have landed');
    final rows = _rows(tester);
    expect(rows.length, 3, reason: 'one row a landing, newest first: $rows');
    // The send out, once it is in a block: the amount that left for the other wallet.
    expect(rows[0], contains('h=26'));
    expect(rows[0], contains('Sent'));
    expect(rows[0], contains('${sheText(_she)} SHE'));
    expect(rows[0], contains(s.chain.dateAt(26)));
    expect(rows[0], contains('levy ${sheText(_levy)} SHE'));
    // The payment in: a private payment names no sender, so its kind stands in for "from".
    expect(rows[1], contains('h=25'));
    expect(rows[1], contains('Received'));
    expect(rows[1], contains('${sheText(BigInt.from(7) * _she)} SHE'));
    expect(rows[1], contains(s.chain.dateAt(25)));
    expect(rows[1], contains(_memo), reason: 'the snippet is the memo the payment carries');
    // The mined claim: what the claim made, exact to the unit.
    expect(rows[2], contains('h=11'));
    expect(rows[2], contains('Mined claim'));
    expect(rows[2], contains('${sheText(s.claim.value)} SHE'));
    expect(rows[2], contains(s.chain.dateAt(11)));
    for (final r in rows) {
      expect(r.contains(' 0 SHE'), isFalse, reason: 'no figure is painted as 0: $r');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);

  testWidgets('tapping a Shearview History row opens its Advanced / raw Tx detail with that transaction\'s digest and height', (tester) async {
    final session = await _session(tester);
    final s = _Story.make(session.identity!.seedBytes, _net);
    final node = _Node(s.chain);
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 28);
    await _openShearview(tester);
    expect(find.byKey(_row(0), skipOffstage: false), findsOneWidget);
    for (final (n, height, digest) in [(0, 26, s.sent.digest), (2, 11, s.claim.digest)]) {
      await tester.ensureVisible(find.byKey(_row(n), skipOffstage: false));
      await tester.tap(find.byKey(_row(n), skipOffstage: false));
      await _pumpUntil(tester, () => false, rounds: 4);
      expect(find.byKey(const Key('resistance-cli')), findsOneWidget, reason: 'the Advanced / raw view is open');
      final raw = tester.widget<SelectableSheText>(find.byKey(const Key('resistance-tx-header'))).data;
      expect(raw, contains(qrHexOf(digest)), reason: 'the raw detail names the transaction digest: $raw');
      expect(raw, matches(RegExp('height\\s+$height\\b')), reason: raw);
      expect(raw, contains(s.chain.dateAt(height)));
      await tester.tap(find.byKey(const Key('shearview-mode-history')));
      await _pumpUntil(tester, () => false, rounds: 4);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);

  testWidgets('the rows are the same after a restore from the seed and after the saved wallet is opened again; a saved wallet from before rows were kept still opens', (tester) async {
    final session = await _session(tester);
    final s = _Story.make(session.identity!.seedBytes, _net);
    final node = _Node(s.chain);
    // A restore from the seed: no saved state, every block read from the first.
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 28);
    await _openShearview(tester);
    final fresh = _rows(tester);
    expect(fresh.length, 3, reason: '$fresh');
    await tester.pumpWidget(const SizedBox.shrink());
    final saved = session.qrState;
    expect(saved, isNotNull, reason: 'control: the wallet saved its state');
    final text = jsonEncode(saved);

    // The saved wallet opened again.
    session.qrState = jsonDecode(text) as Map<String, dynamic>;
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 28);
    await _openShearview(tester);
    expect(_rows(tester), fresh, reason: 'the same rows from the saved state as from the chain read');
    await tester.pumpWidget(const SizedBox.shrink());

    // A wallet file written before the rows were kept: it still opens where it was (no read from
    // the first block), and every note it holds is a row; what it did not keep is a dash.
    final old = jsonDecode(text) as Map<String, dynamic>;
    (old['ledger'] as Map).remove('landings');
    session.qrState = old;
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 28);
    await _openShearview(tester);
    final rows = _rows(tester);
    expect(rows.length, 3, reason: 'the three notes the wallet holds: $rows');
    expect(rows[0], allOf(contains('h=26'), contains('—')));
    expect(rows[1], allOf(contains('h=25'), contains('${sheText(BigInt.from(7) * _she)} SHE')));
    expect(rows[2], allOf(contains('h=11'), contains('${sheText(s.claim.value)} SHE'), contains(s.chain.dateAt(11))));
    expect(rows.any((r) => r.contains('Mined claim')), isFalse, reason: 'a kind the file did not keep is not guessed');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);

  testWidgets('a reorg that takes a landing away takes its row away', (tester) async {
    final session = await _session(tester);
    final s = _Story.make(session.identity!.seedBytes, _net);
    final node = _Node(s.chain);
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 28);
    await _openShearview(tester);
    expect(_rows(tester).length, 3);
    // Blocks 25 to 28 are replaced by a heavier branch from block 24 that holds neither payment.
    s.chain.back(24);
    s.chain.empty(30, mark: 1);
    await tester.tap(_dest(0));
    await _atTip(tester, 30);
    await _openShearview(tester);
    final rows = _rows(tester);
    expect(rows.length, 1, reason: 'only the claim of block 11 is still on the chain: $rows');
    expect(rows.single, allOf(contains('h=11'), contains('Mined claim')));
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);

  testWidgets('a Vortex lock made in Vortex is a History row waiting for its block as soon as the node takes it, a tap opens the raw detail of what was handed in, and once mined the landed row takes its place', (tester) async {
    final session = await _session(tester);
    final s = _Story.make(session.identity!.seedBytes, _net);
    // An anchor holds the coins of blocks 25 and 26 from block 41 on.
    s.chain.empty(40);
    final node = _Node(s.chain);
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 40);
    // Two locks of pi SHE, from the Vortex tab.
    await tester.tap(_dest(3));
    await _pumpUntil(tester, () => false, rounds: 6);
    await tester.enterText(find.byKey(const Key('reserve-lock-sets')), '2');
    await _pumpUntil(tester, () => false, rounds: 2);
    await tester.ensureVisible(find.byKey(const Key('reserve-lock')));
    await tester.tap(find.byKey(const Key('reserve-lock')));
    final taken = await _pumpUntil(tester, () => _text(tester, const Key('reserve-lock-status')) == kQrLockDone);
    expect(taken, isTrue, reason: _text(tester, const Key('reserve-lock-status')));
    expect(node.handed.length, 1);
    final digest = qrHexOf(qrItemDigest(node.handed.single, _net.book));
    final locked = qrLockUnits[0] * BigInt.two;

    await _openShearview(tester);
    var rows = _rows(tester);
    expect(rows.length, 4, reason: 'the three landings and the lock waiting: $rows');
    expect(rows[0], allOf(contains('waiting for block'), contains('Vortex lock'), contains('${sheText(locked)} SHE'), isNot(contains('h='))), reason: 'what waits is on top');
    Future<String> raw(int n) async {
      await tester.ensureVisible(find.byKey(_row(n), skipOffstage: false));
      await tester.tap(find.byKey(_row(n), skipOffstage: false));
      await _pumpUntil(tester, () => false, rounds: 4);
      expect(find.byKey(const Key('resistance-cli')), findsOneWidget);
      final text = tester.widget<SelectableSheText>(find.byKey(const Key('resistance-tx-header'))).data;
      await tester.tap(find.byKey(const Key('shearview-mode-history')));
      await _pumpUntil(tester, () => false, rounds: 4);
      return text;
    }

    final waitRaw = await raw(0);
    expect(waitRaw, contains(digest), reason: 'the digest of what the wallet handed in: $waitRaw');
    expect(waitRaw, contains('status      waiting'));
    expect(waitRaw, contains('kind        Vortex lock'));
    expect(waitRaw, contains('note out    #'), reason: 'the notes it spends: $waitRaw');
    expect(waitRaw, contains('note in '), reason: 'the change it makes: $waitRaw');

    // Block 41 mines it.
    s.chain.add(items: [node.handed.single]);
    await tester.tap(_dest(0));
    await _atTip(tester, 41);
    await _openShearview(tester);
    rows = _rows(tester);
    expect(rows.length, 4, reason: 'the landed row in place of the waiting row, never both: $rows');
    expect(rows.where((r) => r.contains('waiting for block')), isEmpty, reason: '$rows');
    expect(rows[0], allOf(contains('h=41'), contains('Vortex lock'), contains('${sheText(locked)} SHE'), contains('levy ${sheText(kQrSendLevy)} SHE')));
    final landedRaw = await raw(0);
    expect(landedRaw, contains(digest), reason: 'the same transaction, now in its block');
    expect(landedRaw, matches(RegExp(r'height\s+41\b')));
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);

  testWidgets('an empty wallet shows the empty-state text, and it names no fixed pool fee percentage', (tester) async {
    final session = await _session(tester);
    final chain = _Chain([QrWalletLedger(keys: QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x33), codes: QrPrivateCodes.fresh(birth: 0), reserve: _net.reserve)], _net.genesis);
    final node = _Node(chain);
    await _pumpApp(tester, session, () => node);
    await _atTip(tester, 0);
    await _openShearview(tester);
    expect(find.byKey(_row(0), skipOffstage: false), findsNothing);
    final shown = _text(tester, const Key('shearview-empty'));
    expect(shown, startsWith('No landings yet.'));
    expect(shown, contains('pool fee'), reason: shown);
    expect(shown.contains('%'), isFalse, reason: 'the operator sets the pool fee: no fixed percentage: $shown');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);
}
