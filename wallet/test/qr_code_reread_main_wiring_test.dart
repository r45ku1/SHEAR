// The chain read again for the private codes, in the shipped app shell (lib/main.dart, which does not
// build QrShell: test/qr_code_reread_screen_test.dart covers that one). The app opens a wallet file of
// before every private code key was tried: Spendable shows no figure, the follow line says that older
// blocks are checked again, and at the end the whole sum shows. Then a private code is made in Flow,
// Cypher: it is in the wallet file, no block is read again and the figure stays. On the network a build
// joins, with a chain the test makes.
//
// The last case reads lib/main.dart as text: a test's own hash turns the helper isolates off, so the
// way the app gives to try the keys off the UI isolate is not used by the cases above.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart' show qrHexBytes;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrWalletBlock;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr_private_codes_section.dart' show kCreateAfterRestoreNote;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_units.dart' show sheText;

import 'support/qr_old_wallet_file.dart';
import 'support/qr_test_chain.dart';

final QrNetwork _net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
final BigInt _now = _net.genesis.timeMs + BigInt.from(86400000);

// A hash that meets any work: the stand-in node made no real work.
Uint8List _hash(Uint8List header) => Uint8List(32)..[31] = 1;

/// A node that says the first block of each range of blocks it was asked for, in order.
class _Node extends TestNode {
  _Node(super.chain);
  final List<int> scans = [];

  /// The node does not serve the blocks up to here (one that joined the chain later).
  int lacks = 0;
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    scans.add(from);
    return [for (final b in await super.scan(from)) b.height <= lacks ? QrWalletBlock(b.height, null, 'scan_unchecked') : b];
  }
}

final BigInt _paid = testShe * BigInt.from(7);

/// The app's chain at block 48: the wallet of `seed` claimed 5 SHE in block 11, and was paid 7 SHE on
/// its first private code in block 26. An anchor holds both. `whole`: what the seed holds.
({TestChain chain, BigInt whole}) _chain(Uint8List seed) {
  final keys = QrWalletKeys.fromSeed(seed), other = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e);
  final mine = testShares(keys, 1, 0x61), theirs = testShares(other, 1, 0x62);
  QrWalletLedger ledger(QrWalletKeys k) => QrWalletLedger(keys: k, codes: QrPrivateCodes.fresh(birth: 0), reserve: _net.reserve, book: _net.book);
  final a = ledger(keys)..importMinedShares(mine.text);
  final b = ledger(other)..importMinedShares(theirs.text);
  final chain = TestChain([a, b], _net.genesis, quiet: true)..empty(9);
  chain.add(credits: [
    {'amount': testShe * BigInt.from(5) + testLevy, 'commitment': mine.cms.single},
    {'amount': testShe * BigInt.from(50), 'commitment': theirs.cms.single},
  ]);
  chain.add(items: [
    for (final l in [a, b]) qrBuildClaim(ledger: l, fee: testLevy, book: _net.book).wireItem(Uint8List(0)),
  ]);
  chain.empty(25);
  chain.add(items: [
    qrBuildSpend(ledger: b, to: qrPrivatePayCode(keys, 1), amount: _paid, fee: testLevy, book: _net.book).wireItem(Uint8List(0)),
  ]);
  chain.empty(48);
  return (chain: chain, whole: testHeld(a));
}

Future<ShearSession> _session(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('qr-reread-main-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    await session.setPassword('test-pass-1');
    await session.persist();
  });
  return session;
}

/// Pump until [done], failing at the first exception a frame throws.
Future<bool> _pumpUntil(WidgetTester tester, bool Function() done, {int rounds = 600}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    final blown = tester.takeException();
    expect(blown, isNull, reason: 'a frame threw: $blown');
    if (done()) return true;
  }
  return done();
}

// The text of the line `key`; SheText is a Text.
String _text(WidgetTester tester, String key) {
  final found = find.byKey(Key(key));
  return found.evaluate().isEmpty ? '' : tester.widget<Text>(found).data ?? '';
}

Future<void> _tab(WidgetTester tester, String name) async {
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(kV13Tabs.indexOf(name)));
  await tester.pump();
}

// The wallet file as v11.3.0 left it for a restore from the seed with its tick on, at the tip of `node`:
// it lacks what the private code was paid.
Future<void> _oldFile(WidgetTester tester, ShearSession session, _Node node, BigInt whole) => tester.runAsync(() async {
    final w = qrOpenWallet(
      seed: session.identity!.seedBytes,
      network: _net,
      saved: null,
      nodes: () => [const QrNodeAddress('devnode.example', 30604)],
      connect: (_) async => node,
      save: (s) async => session.qrState = jsonDecode(jsonEncode(s)) as Map<String, dynamic>,
      hash: _hash,
      nowMs: () => _now,
      restored: true,
    );
    await w.controller.round();
    expect(w.controller.phase, QrWalletPhase.atTip, reason: 'control');
    expect(w.controller.spendable, whole, reason: 'control');
    await w.controller.saveState();
    w.controller.dispose();
    session.qrState = testUntriedFile(session.qrState!, ticked: true);
    final held = [for (final n in (session.qrState!['ledger'] as Map)['notes'] as List) BigInt.parse((n as Map)['value'] as String)];
    expect(held, [whole - _paid], reason: 'control: the file lacks what the private code was paid');
    await session.persist();
  });

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  testWidgets('the app opens a file whose blocks were not tried with every key: Spendable says syncing, the follow line says why, and the whole sum shows at the end; a code made then reads nothing again', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = await _session(tester);
    final seed = session.identity!.seedBytes;
    final made = _chain(seed);
    final node = _Node(made.chain);
    final tip = made.chain.height;

    await _oldFile(tester, session, node, made.whole);

    // The node takes its time over a read of blocks.
    final gate = Completer<void>();
    node
      ..scans.clear()
      ..scanGate = gate.future;
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      qrConnect: (_) async => node,
      qrHash: _hash,
      qrNowMs: () => _now,
      qrProve: (_) async => Uint8List(0),
    ));
    expect(await _pumpUntil(tester, () => node.scans.isNotEmpty), isTrue, reason: 'control: the blocks are asked for');
    await tester.pump();
    expect(node.scans.first, 1, reason: 'control: from the first block');
    expect(_text(tester, 'qr-spendable'), kQrSpendableSyncing, reason: 'no figure of a file that may lack a note');
    expect(_text(tester, 'qr-follow'), contains('Checking older blocks again'), reason: 'and the wallet says what it does');
    // Shearview: its list is empty because it is not read yet, and says that.
    await _tab(tester, 'Shearview');
    expect(_text(tester, 'shearview-empty'), startsWith('Checking older blocks again'));
    expect(find.textContaining('No landings yet'), findsNothing);
    await _tab(tester, 'Continuum');
    // So it stays while the blocks are waited for.
    await _pumpUntil(tester, () => false, rounds: 10);
    expect(_text(tester, 'qr-spendable'), kQrSpendableSyncing);
    expect(_text(tester, 'qr-follow'), contains('Checking older blocks again'));

    node.scanGate = null;
    gate.complete();
    expect(await _pumpUntil(tester, () => _text(tester, 'qr-follow').contains('Checked to block $tip,')), isTrue,
        reason: 'read again to the tip: ${_text(tester, 'qr-follow')}');
    expect(_text(tester, 'qr-spendable'), '${sheText(made.whole)} SHE', reason: 'what the chain says the seed holds');
    expect(find.textContaining('Checking older blocks again'), findsNothing);

    // Flow, Cypher: no tick any more; the code that was paid is listed, and Create gives the next one.
    await _tab(tester, 'Flow');
    final create = find.byKey(const Key('closure-private-code-create'));
    expect(await _pumpUntil(tester, () => tester.any(create)), isTrue, reason: 'control: the private codes are in Flow');
    expect(find.byKey(const Key('closure-private-codes-never-made')), findsNothing);
    expect(_text(tester, 'closure-private-code-create-note'), kCreateAfterRestoreNote);
    expect(_text(tester, 'closure-private-codes-count'), '1 of 8 made');
    List<int> saved() => [for (final c in QrPrivateCodes.decode(qrHexBytes(session.qrState!['codes'])).list(QrWalletKeys.fromSeed(seed))) c.slot];
    expect(await _pumpUntil(tester, () => session.qrState!['tried'] != null), isTrue, reason: 'control: the reading is in the wallet file');
    expect(saved(), [1], reason: 'control');
    node.scans.clear();
    await tester.ensureVisible(create);
    await tester.pump();
    await tester.tap(create);
    await tester.pump();
    expect(_text(tester, 'closure-private-codes-count'), '2 of 8 made');
    expect(await _pumpUntil(tester, () => saved().length == 2), isTrue, reason: 'the code is in the wallet file');
    expect(saved(), [1, 2]);
    await _tab(tester, 'Continuum');
    await _pumpUntil(tester, () => false, rounds: 10);
    expect(_text(tester, 'qr-spendable'), '${sheText(made.whole)} SHE', reason: 'the figure stays');
    expect(_text(tester, 'qr-follow'), contains('Checked to block $tip,'));
    expect(node.scans, isEmpty, reason: 'no block is read again for it');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null, timeout: const Timeout(Duration(minutes: 5)));

  // Grok G2-2: the file's rows are of a ledger that may lack a note. Before a node is reached the
  // reading has not begun and the old rows are still in the ledger: Shearview shows none of them.
  testWidgets('the app opens such a file and no node answers: Shearview shows no row and no amount of the old file, and says why; the rows show once the chain is read again', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = await _session(tester);
    final made = _chain(session.identity!.seedBytes);
    final node = _Node(made.chain);
    final tip = made.chain.height;
    await _oldFile(tester, session, node, made.whole);
    expect((session.qrState!['ledger'] as Map)['notes'], isNotEmpty, reason: 'control: the old file has a landing');

    var up = false, dials = 0;
    node.scans.clear();
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      qrConnect: (_) async {
        dials += 1;
        if (!up) throw const SocketException('refused');
        return node;
      },
      qrHash: _hash,
      qrNowMs: () => _now,
      qrProve: (_) async => Uint8List(0),
    ));
    expect(await _pumpUntil(tester, () => dials > 0), isTrue, reason: 'control: a node was dialled, in vain');
    await _pumpUntil(tester, () => false, rounds: 10);
    expect(node.scans, isEmpty, reason: 'control: nothing was read');
    expect(_text(tester, 'qr-spendable'), isNot(contains('SHE')), reason: 'control: no sum');
    await _tab(tester, 'Shearview');
    expect(find.byKey(const Key('shearview-history-row-0')), findsNothing, reason: 'no row of the old file');
    expect(find.textContaining(sheText(made.whole - _paid)), findsNothing, reason: 'no amount of the old file');
    expect(_text(tester, 'shearview-empty'), isNotEmpty, reason: 'the line in place of the list');
    expect(find.textContaining('No landings yet'), findsNothing);

    // A node answers: read again, and the rows are the chain's.
    up = true;
    await _tab(tester, 'Continuum');
    expect(await _pumpUntil(tester, () => _text(tester, 'qr-follow').contains('Checked to block $tip,')), isTrue,
        reason: 'read again to the tip: ${_text(tester, 'qr-follow')}');
    await _tab(tester, 'Shearview');
    expect(find.byKey(const Key('shearview-history-row-0')), findsOneWidget);
    expect(find.byKey(const Key('shearview-history-row-1')), findsOneWidget, reason: 'the payment to the private code is listed too');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null, timeout: const Timeout(Duration(minutes: 5)));

  // Owner ruling H-2, 25 Dec 2026.
  testWidgets('the app with a node on this machine that lacks the old blocks: the home page asks, no public node is dialled before the press, and after it the whole sum shows', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = await _session(tester);
    final made = _chain(session.identity!.seedBytes);
    final public = _Node(made.chain), own = _Node(made.chain)..lacks = 20;
    await _oldFile(tester, session, public, made.whole);
    public.scans.clear();
    var dials = 0;
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
      newChain: true,
      qrConnect: (a) async {
        if (a.ownMachine) return own;
        dials += 1;
        return public;
      },
      qrHash: _hash,
      qrNowMs: () => _now,
      qrProve: (_) async => Uint8List(0),
    ));
    final button = find.byKey(const Key('qr-ask-public-check'));
    expect(await _pumpUntil(tester, () => tester.any(button)), isTrue, reason: 'the home page asks: ${_text(tester, 'qr-follow')}');
    await _pumpUntil(tester, () => false, rounds: 20);
    expect(_text(tester, 'qr-follow'), kQrAskPublicCheck);
    expect(find.descendant(of: button, matching: find.text(kQrAskPublicCheckButton)), findsOneWidget);
    expect(_text(tester, 'qr-spendable'), kQrSpendableSyncing);
    expect(own.scans, contains(1), reason: 'control: the own node was asked');
    expect(dials, 0, reason: 'no public node is dialled before the press');

    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    expect(await _pumpUntil(tester, () => _text(tester, 'qr-follow').contains('the tip of the node on this machine')), isTrue, reason: _text(tester, 'qr-follow'));
    expect(public.scans.first, 1, reason: 'control: the old blocks came from the public node');
    expect(_text(tester, 'qr-spendable'), '${sheText(made.whole)} SHE');
    expect(button, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null, timeout: const Timeout(Duration(minutes: 5)));

  test('lib/main.dart gives the wallet the way to try its keys off the UI isolate, unless a test gives its own hash', () {
    final source = File('lib/main.dart').readAsStringSync();
    expect(source, contains('openOff: widget.qrHash == null ? qrOpenNotesOffUi : null,'));
  });

  // Both shells: the question is the follow line in every phase (a wallet opened again asks before its first
  // dial), and Shearview, which has no button, points to the page that has it.
  test('the question about the public node is the follow line before any phase is looked at, in both shells; Shearview points to the home page', () {
    final app = File('lib/main.dart').readAsStringSync(), shell = File('lib/qr_shell.dart').readAsStringSync();
    expect(app, matches(RegExp(r"if \(c\.askPublicCheck\) return c\.publicCheckQuestion;\s+// Said in every state: until the owner acts, this wallet is in no file\.\s+if \(c\.saveFault == kQrSaveMetOther\) return qrSaveFaultNote\(c\)\.trim\(\);\s+switch \(c\.phase\) \{")));
    expect(shell, matches(RegExp(r"if \(_c\.askPublicCheck\) return _c\.publicCheckQuestion;\s+// Said in every state: until the owner acts, this wallet is in no file\.\s+if \(_c\.saveFault == kQrSaveMetOther\) return qrSaveFaultNote\(_c\)\.trim\(\);\s+switch \(_c\.phase\) \{")));
    expect(app, contains("_qr!.controller.askPublicCheck ? 'The older blocks are not checked yet: see the home page.' : _qrFollowLine()"));
    expect(app, contains('const SheText(kQrAskPublicCheckButton)'));
  });
}
