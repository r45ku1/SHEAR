// C-1101: the new-chain Closure offers the same biometric unlock as the older
// Closure. Password stays the shewall.bin key, and every password field keeps
// its show/hide eye. The switch seals through the existing biometric store.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr_shell.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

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

Future<void> _settle(WidgetTester tester, [int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<ShearSession> _session(WidgetTester tester, {bool bio = false}) async {
  final dir = Directory.systemTemp.createTempSync('qr-bio-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    await session.setPassword(_pw);
    session.biometricsEnabled = bio;
    await session.persist();
  });
  return session;
}

void main() {
  testWidgets('new-chain Closure offers Unlock with biometrics and keeps the password eye', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = await _session(tester);
    final bio = MemoryBiometrics();
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      biometrics: bio,
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      qrConnect: (_) async => _Tip0(),
      qrHash: (_) => Uint8List(32),
      qrNowMs: () => BigInt.from(1),
    ));
    await _settle(tester, 30);
    expect(find.byType(QrShell), findsNothing, reason: 'the original tabs are the new-chain wallet');
    await tester.tap(find.byType(NavigationDestination).at(5));
    await _settle(tester);

    final sw = find.byKey(const Key('settings-biometrics'), skipOffstage: false);
    expect(sw, findsOneWidget, reason: 'Closure settings offer biometric unlock');
    expect(find.text('Unlock with biometrics', skipOffstage: false), findsOneWidget);
    expect(
      find.text('Password still encrypts shewall.bin. Biometrics only unlock this device.', skipOffstage: false),
      findsOneWidget,
    );
    expect(tester.widget<SwitchListTile>(sw).value, isFalse);
    expect(tester.widget<SwitchListTile>(sw).onChanged, isNotNull);

    final current = find.byKey(const Key('closure-password-current'), skipOffstage: false);
    expect(current, findsOneWidget);
    final eye = find.descendant(of: current, matching: find.byIcon(Icons.visibility));
    expect(eye, findsOneWidget, reason: 'the password field still has its show toggle');
    await tester.ensureVisible(eye);
    await tester.tap(eye);
    await tester.pump();
    expect(
      find.descendant(of: current, matching: find.byIcon(Icons.visibility_off)),
      findsOneWidget,
      reason: 'the eye hides the password again',
    );

    await tester.ensureVisible(sw);
    await tester.pump();
    await tester.tap(find.descendant(of: sw, matching: find.byType(Switch)));
    await tester.pump();
    expect(find.byKey(const Key('bio-seal')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('bio-seal-password')), _pw);
    await tester.tap(find.descendant(of: find.byKey(const Key('bio-seal')), matching: find.text('Seal')));
    var sealedOn = false;
    for (var i = 0; i < 30 && !sealedOn; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      sealedOn = tester.any(sw) && tester.widget<SwitchListTile>(sw).value;
    }
    expect(bio.stored, _pw, reason: 'the existing store holds the wallet password');
    expect(session.biometricsEnabled, isTrue);
    expect(sealedOn, isTrue, reason: 'the Closure switch shows biometric unlock on');

    await tester.ensureVisible(sw);
    await tester.tap(find.descendant(of: sw, matching: find.byType(Switch)));
    var sealedOff = false;
    for (var i = 0; i < 30 && !sealedOff; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      sealedOff = tester.any(sw) && tester.widget<SwitchListTile>(sw).value == false && bio.stored == null;
    }
    expect(bio.stored, isNull, reason: 'turning the switch off forgets the sealed password');
    expect(session.biometricsEnabled, isFalse);
    expect(sealedOff, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a sealed password unlocks the new-chain wallet from the lock screen', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = await _session(tester, bio: true);
    final bio = MemoryBiometrics()..stored = _pw;
    final appKey = GlobalKey<ShearWalletAppState>();
    await tester.pumpWidget(ShearWalletApp(
      key: appKey,
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      biometrics: bio,
      startUnlocked: false,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      qrConnect: (_) async => _Tip0(),
      qrHash: (_) => Uint8List(32),
      qrNowMs: () => BigInt.from(1),
    ));
    await _settle(tester, 8);
    expect(find.byKey(const Key('lock-password-eye')), findsOneWidget);
    expect(find.byKey(const Key('unlock-biometrics')), findsOneWidget);
    await tester.runAsync(() => appKey.currentState!.unlockBiometricsNow());
    await _settle(tester, 40);
    expect(find.byType(QrShell), findsNothing, reason: 'biometric unlock opens the new-chain wallet');
    expect(find.text('Continuum'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
