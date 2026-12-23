// What is drawn again when the open wallet changes, on the real app (lib/main.dart) on the new
// chain. The app around the page (MaterialApp and all it holds) is not built again for a change
// the wallet tells of, nor for the one-second tick of Flux: only the page is. Nothing shown is
// ever older than the wallet's state: the figures change in the next frame, and the sums the
// ledger keeps between two draws are the ones a ledger that never kept any works out.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_hash_off_ui.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_waiting_table.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

const _pw = 'test-pass-1';

/// A node whose chain is at its start.
class _Tip0 implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(0, 64, qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).genesis.timeMs);

  @override
  Future<List<Uint8List>> headers(int from) async => [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];

  @override
  void close([String reason = 'done']) {}
}

Future<void> _pumpApp(WidgetTester tester, {bool startUnlocked = true, bool mined = false, bool ownHash = false}) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final dir = Directory.systemTemp.createTempSync('qr-rebuild-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    if (mined) {
      session.fluxWorkerTag = 'rig-01';
      session.poolAddress = 'https://pool.example';
      session.fluxMined = true;
      session.fluxPoolAck = true;
    }
    await session.setPassword(_pw);
    await session.persist();
  });
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: startUnlocked,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => _Tip0(),
    qrHash: ownHash ? null : (_) => Uint8List(32),
    qrNowMs: () => qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).genesis.timeMs + BigInt.from(86400000),
    // Never the network.
    qrMinerStatsFetch: (_) async => const QrMinerStatsAnswer(404, {'ok': false, 'reason': 'unknown_miner'}),
    qrPickupFetch: (_) async => const QrMinerStatsAnswer(503, null),
  ));
}

Future<void> _waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 600 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    final blown = tester.takeException();
    expect(blown, isNull, reason: 'a frame threw: $blown');
  }
  expect(done(), isTrue, reason: 'waited for in vain');
}

/// The open wallet's controller, once it is at the tip, with whatever the app still does on
/// opening done.
Future<QrWalletController> _atTip(WidgetTester tester) async {
  await _waitFor(tester, () => tester.any(find.byType(QrWaitingTable)));
  final c = tester.widget<QrWaitingTable>(find.byType(QrWaitingTable)).controller;
  await _waitFor(tester, () => c.phase == QrWalletPhase.atTip);
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  return c;
}

MaterialApp _app(WidgetTester tester) => tester.widget<MaterialApp>(find.byType(MaterialApp));

String? _text(WidgetTester tester, String key) {
  final f = find.byKey(Key(key));
  return tester.any(f) ? tester.widget<Text>(f).data : null;
}

/// A coin of `value` in the block at the tip, as the ledger holds one.
QrOwnNote _coin(int position, BigInt value) => QrOwnNote(
      height: 0,
      position: position,
      cm: Uint8List(48)..[0] = position + 1,
      value: value,
      asset: qrSheAsset,
      d: Uint8List(48),
      r: Uint8List(32),
      rho: Uint8List(48),
      nf: Uint8List(48)..[0] = position + 1,
      slot: 0,
      memo: Uint8List(0),
    );

/// Every sum of `l` a screen reads, as text.
String _sums(QrWalletLedger l) => [
      l.spendable,
      l.spendableLess({for (final n in l.notes.take(1)) n.position}),
      l.anchoring,
      l.pending,
      l.claimable,
      [for (final s in l.claimableShares) '${s.position}:${s.amount}@${s.height}'],
      l.pendingByBlock,
      l.waitingByBlock,
      l.spentPlaces.toList()..sort(),
      [for (final n in l.notes) l.notesOf(qrHexOfNote(n)).length],
    ].join(' | ');

String qrHexOfNote(QrOwnNote n) => n.cm.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final noLib = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  testWidgets('a change of the open wallet draws the page again and not the app around it, and the figures are the new ones in the next frame', (tester) async {
    await _pumpApp(tester);
    final c = await _atTip(tester);
    final app = _app(tester);
    final figure = tester.widget(find.byKey(const Key('qr-spendable')));
    expect(_text(tester, 'qr-pending'), isNull, reason: 'control: nothing is pending yet');

    // A coin comes in, and another: each time the page has the new figure in the next frame.
    var sum = BigInt.zero;
    for (var i = 0; i < 2; i++) {
      final value = BigInt.from(700000000000 + i);
      sum += value;
      c.sync.ledger.notes.add(_coin(i, value));
      c.sync.ledger.revision++;
      c.notifyListeners();
      await tester.pump();
      expect(_text(tester, 'qr-pending'), 'Pending  ${sheText(sum)} SHE', reason: 'the figure is the wallet\'s state of now');
      expect(_text(tester, 'qr-pending-amount-0'), '${sheText(sum)} SHE');
    }
    expect(identical(tester.widget(find.byKey(const Key('qr-spendable'))), figure), isFalse, reason: 'control: the page was drawn again');
    expect(identical(_app(tester), app), isTrue, reason: 'the whole app was built again for a change of the wallet');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // A guard: it fails when the app (lib/main.dart) no longer gives hashOff or breath to the wallet.
  testWidgets('CA-R6-F2 / FUX-r6-P3-1: the app\'s own wallet hashes off the screen\'s isolate and lets the screen draw between blocks', (tester) async {
    await _pumpApp(tester, ownHash: true);
    final c = await _atTip(tester);
    expect(c.sync.hashOff, qrHashOffUi);
    expect(c.sync.breath, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('while Flux is live its page is drawn again each second, and nothing around it is', (tester) async {
    await _pumpApp(tester, mined: true);
    await _atTip(tester);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(2));
    await tester.pump();
    await _waitFor(tester, () => tester.any(find.byKey(const Key('qr-flux-mined-on'))));
    final app = _app(tester);
    final claimable = find.byKey(const Key('qr-claimable-flux'));
    for (var second = 1; second <= 3; second++) {
      final before = tester.widget(claimable);
      await tester.pump(const Duration(seconds: 1));
      expect(identical(tester.widget(claimable), before), isFalse, reason: 'second $second: Flux was not drawn again');
      expect(identical(_app(tester), app), isTrue, reason: 'second $second: the whole app was built again');
    }
    // Off Flux the tick is over.
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(0));
    await tester.pump();
    expect(claimable, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the lock gate, the open wallet and the theme still follow the app\'s own state', (tester) async {
    await _pumpApp(tester, startUnlocked: false);
    await _waitFor(tester, () => tester.any(find.byKey(const Key('lock-password'))));
    expect(find.byType(NavigationBar), findsNothing);
    await tester.enterText(find.byKey(const Key('lock-password')), _pw);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await _waitFor(tester, () => tester.any(find.byType(NavigationBar)));
    expect(find.byKey(const Key('lock-password')), findsNothing);
    final c = await _atTip(tester);
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    // Locked again: the gate is back, and a change of the wallet behind it does not open it.
    state.unlocked = false;
    // ignore: invalid_use_of_protected_member
    state.setState(() {});
    await tester.pump();
    expect(find.byKey(const Key('lock-password')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    c.notifyListeners();
    await tester.pump();
    expect(find.byKey(const Key('lock-password')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // A guard: the sums the ledger keeps are let go at each block, each state gone back to and
  // each shares file, so they are always those of a ledger that has just been opened there.
  test('the kept sums are the ones a ledger opened at the same state works out, at every block, after a way back and after a shares file', () {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x2d);
    final chain = testChainWith(keys, [BigInt.from(3) * testShe, BigInt.from(5) * testShe]);
    final file = testShares(keys, 2, 0x61);
    final ledger = testLedger(keys);
    QrWalletLedger opened() => testLedger(keys)..restore(ledger.snapshot());
    final seen = <String>{};
    void check(String at) {
      final now = _sums(ledger);
      expect(now, _sums(opened()), reason: at);
      expect(_sums(ledger), now, reason: '$at, read twice');
      seen.add(now);
    }

    QrLedgerSnapshot? early;
    for (final (i, b) in chain.blocks.indexed) {
      // The shares come in after the block that credits them.
      if (i == 10) {
        check('before the shares file');
        expect(ledger.claimable, BigInt.zero);
        ledger.importMinedShares(file.text);
        expect(ledger.claimable, greaterThan(BigInt.zero), reason: 'the shares count as soon as they are in');
        check('after the shares file');
        early = ledger.snapshot(light: true);
      }
      expect(ledger.addBlock(i + 1, b.header, b.served).ok, isTrue);
      check('block ${i + 1}');
    }
    expect(seen.length, greaterThan(5), reason: 'control: the sums did move');
    final before = ledger.claimable;
    ledger.restore(early!);
    expect(ledger.claimable, isNot(before), reason: 'the claims are not landed there');
    check('back at block 10');
  }, skip: noLib);
}
