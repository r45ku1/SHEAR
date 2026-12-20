// The launchpad is added under Vortex by its key, on the new chain (R167; R09 section 2.7, C-954):
// not in the wallet by default; the key names code this wallet ships, by its SHA-384 hash; a key
// for other code, or the v12 key that names an origin to download from, adds nothing; a kept
// launchpad whose code this wallet no longer ships is not shown.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_launchpad_code.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vortex.dart';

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

Future<void> _settle(WidgetTester t, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<ShearSession> _open(WidgetTester t, {List<Vortice> kept = const []}) async {
  await t.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => t.binding.setSurfaceSize(null));
  final dir = Directory.systemTemp.createTempSync('qr-launchpad-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await t.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    session.deployedVortices = kept;
    await session.setPassword(_pw);
    await session.persist();
  });
  await t.pumpWidget(ShearWalletApp(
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
  for (var i = 0; i < 40 && !t.any(find.byType(NavigationBar)); i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
  await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(3));
  await _settle(t);
  return session;
}

Future<void> _enterKey(WidgetTester t, String key) async {
  await t.tap(find.widgetWithText(ChoiceChip, 'Add new vortice'));
  await _settle(t);
  await t.enterText(find.byKey(const Key('vortice-key')), key);
  await _settle(t);
  // A whole key is taken as it is typed; the button is for a key typed some other way.
  final add = find.widgetWithText(FilledButton, 'Add vortice');
  if (t.any(add)) {
    await t.tap(add);
    await _settle(t);
  }
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null;

  testWidgets('not in the wallet by default; its key adds the launchpad tab, kept in the wallet file', (t) async {
    final session = await _open(t);
    expect(find.widgetWithText(ChoiceChip, 'Token launchpad'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'The Reserve'), findsOneWidget);
    await t.tap(find.widgetWithText(ChoiceChip, 'Add new vortice'));
    await _settle(t);
    expect(find.byKey(const Key('vortice-add-copy')), findsOneWidget);
    await _enterKey(t, kQrLaunchpadKey);
    expect(find.widgetWithText(ChoiceChip, 'Token launchpad'), findsOneWidget);
    expect(find.byKey(const Key('qr-launchpad-panel')), findsOneWidget);
    final kept = session.deployedVortices.where((v) => v.id == kQrLaunchpadProgram).single;
    expect(kept.bundle, kQrLaunchpadCodeHash);
    expect(kept.origin, isNull, reason: 'no origin: nothing to download from');
  }, skip: skip);

  testWidgets('a key for other code, an unknown program, or the v12 download key adds nothing', (t) async {
    final session = await _open(t);
    final k = qrVorticeKeyDecode(kQrLaunchpadKey);
    final tampered = qrVorticeKeyEncode(k.program, Uint8List.fromList(k.codeHash)..[0] ^= 0x80);
    for (final (key, line) in [
      (tampered, qrLaunchpadFaultLine('vortice_code')),
      (qrVorticeKeyEncode('shear-other-v1', k.codeHash), qrLaunchpadFaultLine('vortice_unknown')),
      ('vort1.eyJ2IjoxLCJpZCI6Inh5eiIsIm9yaWdpbiI6Imh0dHBzOi8vZXhhbXBsZS5vcmcifQ', qrLaunchpadFaultLine('vortice_old')),
    ]) {
      await _enterKey(t, key);
      expect(find.text(line), findsOneWidget, reason: key);
      expect(find.widgetWithText(ChoiceChip, 'Token launchpad'), findsNothing);
      ScaffoldMessenger.of(t.element(find.byType(NavigationBar))).clearSnackBars();
      await _settle(t);
    }
    expect(session.deployedVortices, isEmpty);
  }, skip: skip);

  testWidgets('a kept launchpad whose code this build does not ship is not shown', (t) async {
    await _open(t, kept: [Vortice(id: kQrLaunchpadProgram, name: 'Token launchpad', bundle: '00' * 48)]);
    expect(find.widgetWithText(ChoiceChip, 'Token launchpad'), findsNothing);
  }, skip: skip);

  testWidgets('a kept launchpad of the shipped code is shown again on the next start', (t) async {
    await _open(t, kept: [Vortice(id: kQrLaunchpadProgram, name: 'Token launchpad', bundle: kQrLaunchpadCodeHash)]);
    expect(find.widgetWithText(ChoiceChip, 'Token launchpad'), findsOneWidget);
  }, skip: skip);
}
