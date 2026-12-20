// W49 (fixed with W56 8db67ba at the same call site): after Change password the wallet stores the new password for
// biometric unlock. When that store fails, the stored secret is still the old
// password: it is cleared, biometric unlock is turned off, and the screen says
// so. Nothing fails silently.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

const _gatePassword = 'correct-horse';
const _newPassword = 'battery-staple-9';
const _bioOffCopy = 'Password changed. shewall.bin is sealed with the new one. Biometric unlock is off.';

/// A device store that holds the password until a write fails.
class _FailingStore extends MemoryBiometrics {
  bool failWrites = false;

  @override
  Future<bool> rememberPassword(String password) async {
    if (failWrites) throw StateError('keyring write failed');
    return super.rememberPassword(password);
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  testWidgets('W49: a failed biometric store after Change password clears the old secret, turns biometrics off and says so',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('shear-w49-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    final bio = _FailingStore();
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword(_gatePassword);
      await bio.rememberPassword(_gatePassword);
      session.biometricsEnabled = true;
      await session.persist();
    });
    final ledger = ShearLedger()..bindIdentity(session.identity!);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      biometrics: bio,
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
    ));
    await _settle(tester);
    await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Closure')));
    await _settle(tester);
    bool switchOn() => tester.widget<SwitchListTile>(find.byKey(const Key('settings-biometrics'), skipOffstage: false)).value;
    expect(switchOn(), isTrue, reason: 'biometric unlock is on with the old password stored');

    bio.failWrites = true;
    final st = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    await tester.enterText(find.byKey(const Key('closure-password-current'), skipOffstage: false), _gatePassword);
    await tester.enterText(find.byKey(const Key('closure-password-new'), skipOffstage: false), _newPassword);
    await tester.enterText(find.byKey(const Key('closure-password-confirm'), skipOffstage: false), _newPassword);
    await tester.runAsync(() => st.changePasswordNow());
    await _settle(tester);

    expect(session.password, _newPassword, reason: 'the password change itself went through');
    expect(bio.stored, isNull, reason: 'the old password is not left in the biometric store');
    expect(session.biometricsEnabled, isFalse, reason: 'biometric unlock cannot open the wallet now: it is off');
    expect(switchOn(), isFalse);
    expect(find.text(_bioOffCopy), findsOneWidget, reason: 'the screen says biometric unlock is off');
    final again = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() => again.loadOrCreate());
    expect(again.biometricsEnabled, isFalse, reason: 'the off switch is saved');
    await tester.pumpWidget(const SizedBox());
  });

  test('X10 (FUX P3-4): a CLI password change turns biometric unlock off and says so', () async {
    final dir = await Directory.systemTemp.createTemp('shear-x10-');
    addTearDown(() => dir.delete(recursive: true));
    final store = '${dir.path}/w.shewall';
    final oldPw = File('${dir.path}/old')..writeAsStringSync(_gatePassword);
    final newPw = File('${dir.path}/new')..writeAsStringSync(_newPassword);
    expect(
      await runShearCli(['create', '--store', store, '--password-file', oldPw.path],
          stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
      0,
    );
    // The GUI turned biometric unlock on: the OS-bound store holds the old
    // password, which the CLI cannot reach.
    final s = ShearSession(store: File(store));
    await s.loadOrCreate();
    await s.unlock(_gatePassword);
    s.biometricsEnabled = true;
    await s.persist();
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      ['password', '--store', store, '--old-password-file', oldPw.path, '--password-file', newPw.path],
      stdout: out,
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    expect(out.toString(), contains('Biometric unlock is off'), reason: '$out');
    final again = ShearSession(store: File(store));
    await again.loadOrCreate();
    expect(again.biometricsEnabled, isFalse, reason: 'the next GUI start offers no biometric unlock of the old password');
    await again.unlock(_newPassword);
    expect(again.biometricsEnabled, isFalse);
  });
}
