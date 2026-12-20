// W55 (Linux keyring walk): the wallet never reads the stored password from
// the OS keyring at start. A locked desktop keyring would prompt at every start
// for a feature that cannot run, and since W56 the remembered password sits
// behind an OS biometric check, so reading it at start would raise that prompt.
// Whether one is remembered comes from the session flag, and only counts when
// biometrics are available and turned on.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

class _CountingBiometrics implements ShearBiometrics {
  _CountingBiometrics({required this.canAuth});
  final bool canAuth;
  int reads = 0;
  int drops = 0;

  @override
  Future<bool> get available async => canAuth;

  @override
  Future<bool> authenticate({String reason = 'Unlock Shear'}) async => canAuth;

  @override
  Future<bool> rememberPassword(String password) async => false;

  @override
  Future<String?> recalledPassword({String reason = 'Unlock Shear'}) async {
    reads += 1;
    return null;
  }

  @override
  Future<void> forget() async {}

  @override
  Future<void> dropLegacy() async {
    drops += 1;
  }
}

void main() {
  for (final (canAuth, enabled, wantReads) in [(false, true, 0), (true, false, 0), (true, true, 0)]) {
    testWidgets('W55: at start the keyring is never read (biometrics available and on: a later prompt) '
        '(available: $canAuth, on: $enabled)', (tester) async {
      final dir = Directory.systemTemp.createTempSync('shear-w55-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final path = '${dir.path}/session.json';
      await tester.runAsync(() async {
        final s = ShearSession(store: File(path));
        await s.loadOrCreate();
        await s.setPassword('correct-horse');
        s.biometricsEnabled = enabled;
        await s.persist();
      });
      final session = ShearSession(store: File(path));
      await tester.runAsync(() => session.loadOrCreate());
      final bio = _CountingBiometrics(canAuth: canAuth);
      await tester.pumpWidget(ShearWalletApp(
        session: session,
        ledger: ShearLedger(),
        biometrics: bio,
        skipPoolSync: true,
      ));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(bio.reads, wantReads, reason: 'keyring reads at start');
      expect(bio.drops, 0, reason: 'keyring deletes at start (no pre-W56 session)');
      expect(find.byKey(const Key('unlock-biometrics')), canAuth && enabled ? findsOneWidget : findsNothing,
          reason: 'biometric unlock offered');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
