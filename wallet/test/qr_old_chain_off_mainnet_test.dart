// The mainnet app shows nothing of the old chain's wallet (Owner order of 21 Dec 2026, v11.3.0):
// Closure offers no old-chain view key (export or watch) and no old-chain reread, and before a
// node has answered Continuum says so under Spendable, with no text of the old ledger.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_view_key_ui.dart';

const _pw = 'test-pass-1';

class _Tip0 implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(0, 64, BigInt.zero);

  @override
  Future<List<Uint8List>> headers(int from) async => [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];

  @override
  void close([String reason = 'done']) {}
}

Future<void> _settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// The old ledger's rows of Continuum, by key.
const _oldRows = ['continuum-spendable', 'chain-reread-line', 'view-only-spends', 'continuum-spendable-error', 'continuum-coverage-notice', 'header-verify-progress', 'header-stall', 'continuum-unconfirmed', 'continuum-anchoring', 'continuum-funds-not-shown', 'continuum-in-reserve'];

/// Opens the mainnet app. `eachFrame` runs after every frame from the first one.
Future<void> _pumpOpen(WidgetTester tester, {void Function()? eachFrame}) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final dir = Directory.systemTemp.createTempSync('qr-oldoff-');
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
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => _Tip0(),
    qrHash: (_) => Uint8List(32),
    qrNowMs: () => BigInt.from(1),
  ));
  eachFrame?.call();
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    eachFrame?.call();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    if (tester.any(find.byType(NavigationBar)) && tester.any(find.byKey(const Key('qr-follow'), skipOffstage: false))) break;
  }
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    eachFrame?.call();
  }
}

Finder _dest(int i) => find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(i);

void main() {
  testWidgets('mainnet Closure offers no old-chain view key and no old-chain reread', (tester) async {
    await _pumpOpen(tester);
    await tester.tap(_dest(5));
    await _settle(tester);
    expect(find.text('Closure  G_{μν}'), findsOneWidget);
    expect(find.byKey(const Key('export-shewall'), skipOffstage: false), findsOneWidget, reason: 'the backup stays');
    expect(find.byKey(const Key('chain-reread'), skipOffstage: false), findsNothing);
    expect(find.text(kChainRereadLabel, skipOffstage: false), findsNothing);
    expect(find.byType(ViewKeyExportPanel, skipOffstage: false), findsNothing);
    expect(find.byKey(const Key('view-key-import-open'), skipOffstage: false), findsNothing);
    expect(find.text('View key', skipOffstage: false), findsNothing);
    expect(find.text('Watch a view key', skipOffstage: false), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // A guard: in this app the new wallet is opened before the first frame of Continuum is drawn,
  // so no frame of the old ledger's rows was seen before the gate either (red run of 21 Dec). The
  // gate keeps it so if the opening ever comes later.
  testWidgets('from its first frame mainnet Continuum shows no row of the old ledger: Spendable is the new wallet\'s or says it is syncing', (tester) async {
    var frames = 0;
    await _pumpOpen(tester, eachFrame: () {
      frames++;
      for (final k in _oldRows) {
        expect(find.byKey(Key(k), skipOffstage: false), findsNothing, reason: 'frame $frames: $k');
      }
      if (!tester.any(find.byType(NavigationBar))) return;
      final fig = find.byKey(const Key('qr-spendable'), skipOffstage: false);
      expect(fig, findsOneWidget, reason: 'frame $frames: a Spendable line of the new wallet');
      if (!tester.any(find.byKey(const Key('qr-follow'), skipOffstage: false))) {
        expect(tester.widget<Text>(fig).data, kQrSpendableSyncing, reason: 'frame $frames: before the wallet is open');
      }
    });
    expect(frames, greaterThan(3));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
