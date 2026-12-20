// W56: the remembered password is released only by a biometric check the OS
// binds to it: on Android a Keystore key that needs a strong biometric for each
// use (BiometricPrompt with a CryptoObject), on iOS and macOS a Keychain item
// with biometry access control (current set). Nothing sits in the plain secure
// store. Where the OS cannot bind it (Linux, Windows, a device without strong
// biometrics) "remember password" is not offered and nothing is written. The
// token and XOR wrap older builds kept are deleted at start, not migrated, and
// the password is asked for again. A failed or cancelled check releases nothing.
//
// The OS side is the plugin's method channel ('biometric_storage'), answered
// here by [_Os]: it keeps what was written and hands it back only when its
// biometric check passes. The plain store is flutter_secure_storage's test
// platform, so every entry the wallet leaves there can be listed.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'correct-horse-battery';
const _boundChannel = MethodChannel('biometric_storage');
const _localAuthChannel = MethodChannel('plugins.flutter.io/local_auth');
const _oldTokenKey = 'shear.wallet.unlock';
const _oldWrapKey = 'shear.wallet.wrap';

/// The OS side of the biometric-bound store.
class _Os {
  String canAuth = 'Success';
  bool pass = true;
  final Map<String, String> items = {};
  final List<MethodCall> calls = [];
  Map<String, dynamic>? options;

  Future<Object?> handle(MethodCall c) async {
    calls.add(c);
    final a = c.arguments is Map ? (c.arguments as Map).cast<String, dynamic>() : <String, dynamic>{};
    switch (c.method) {
      case 'canAuthenticate':
        return canAuth;
      case 'init':
        options = (a['options'] as Map).cast<String, dynamic>();
        return true;
      case 'write':
        if (!pass) throw PlatformException(code: 'AuthError:UserCanceled', message: 'cancelled');
        items[a['name'] as String] = a['content'] as String;
        return null;
      case 'read':
        if (!pass) throw PlatformException(code: 'AuthError:UserCanceled', message: 'cancelled');
        return items[a['name'] as String];
      case 'delete':
        return items.remove(a['name'] as String) != null;
      case 'dispose':
        return true;
    }
    return null;
  }

  int count(String method) => calls.where((c) => c.method == method).length;
}

late _Os _os;

Future<Map<String, String>> _plain() => const FlutterSecureStorage(
      mOptions: MacOsOptions(useDataProtectionKeyChain: false),
    ).readAll();

/// The XOR wrap older builds stored next to its token.
String _oldWrap(String password, String token) {
  final out = StringBuffer();
  for (var i = 0; i < password.length; i++) {
    out.write(((password.codeUnitAt(i) ^ token.codeUnitAt(i % token.length)) & 0xff)
        .toRadixString(16)
        .padLeft(2, '0'));
  }
  return out.toString();
}

Future<ShearSession> _sealed(WidgetTester tester, String path, {bool bio = false}) async {
  final s = ShearSession(store: File(path));
  await tester.runAsync(() async {
    await s.loadOrCreate();
    await s.setPassword(_pw);
    s.biometricsEnabled = bio;
    await s.persist();
  });
  return s;
}

Future<void> _settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Directory _tmp() {
  final dir = Directory.systemTemp.createTempSync('shear-w56-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _os = _Os();
    FlutterSecureStorage.setMockInitialValues({});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_boundChannel, _os.handle);
    // The plain local_auth check always passes here: it gates nothing.
    m.setMockMethodCallHandler(
      _localAuthChannel,
      (c) async => c.method == 'getAvailableBiometrics' ? <String>['fingerprint'] : true,
    );
  });

  tearDown(() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_boundChannel, null);
    m.setMockMethodCallHandler(_localAuthChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('W56 (1): the biometrics source keeps no XOR wrap of the password', () {
    final src = File('lib/shear_biometrics.dart').readAsStringSync();
    expect(src.contains('_wrapSecret'), isFalse, reason: 'wrap helper');
    expect(src.contains('_unwrapSecret'), isFalse, reason: 'unwrap helper');
    expect(RegExp(r'[\w\])]\s*\^\s*[\w(]').hasMatch(src), isFalse, reason: 'an XOR in the biometrics code');
  });

  // X11: macOS is not a binding platform until its build carries a keychain
  // access group (follows the X11 fix; its not-offered case is in W56 (2)).
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('W56 (1): on ${platform.name} the password goes only to the OS-bound store, '
        'bound to a biometric check on every read', () async {
      debugDefaultTargetPlatformOverride = platform;
      final bio = DeviceBiometrics();
      expect(await bio.available, isTrue);
      await bio.rememberPassword(_pw);
      final plain = await _plain();
      expect(plain, isEmpty, reason: 'nothing in the plain secure store');
      expect(plain.values.any((v) => v.contains(_pw)), isFalse);
      expect(_os.items.values, contains(_pw), reason: 'kept behind the OS biometric check');
      final o = _os.options!;
      expect(o['authenticationRequired'], isTrue);
      expect(o['androidBiometricOnly'], isTrue, reason: 'Android: strong biometric, no PIN fallback');
      expect(o['darwinBiometricOnly'], isTrue, reason: 'iOS/macOS: biometry current set');
      expect(o['androidAuthenticationValidityDurationSeconds'], isNull,
          reason: 'Android: a check for every use (CryptoObject), no validity window');
      expect(o['darwinTouchIDAuthenticationAllowableReuseDurationSeconds'], isNull);
      expect(o['darwinTouchIDAuthenticationForceReuseContextDurationSeconds'], isNull);
    });
  }

  for (final (platform, canAuth) in [
    (TargetPlatform.linux, 'Success'),
    (TargetPlatform.windows, 'Success'),
    (TargetPlatform.android, 'ErrorNoBiometricEnrolled'),
    (TargetPlatform.android, 'ErrorNoHardware'),
    (TargetPlatform.android, 'ErrorHwUnavailable'),
    (TargetPlatform.iOS, 'ErrorPasscodeNotSet'),
    // X11 (FUX P3-8): the macOS build carries no keychain access group, so
    // the data-protection keychain refuses the bound item: not offered.
    (TargetPlatform.macOS, 'Success'),
  ]) {
    test('W56 (2): ${platform.name} with "$canAuth": remember is not offered and nothing is written', () async {
      debugDefaultTargetPlatformOverride = platform;
      _os.canAuth = canAuth;
      final bio = DeviceBiometrics();
      expect(await bio.available, isFalse);
      await bio.rememberPassword(_pw);
      expect(await _plain(), isEmpty, reason: 'plain secure store');
      expect(_os.count('write'), 0, reason: 'bound store writes');
      expect(_os.items, isEmpty);
    });
  }

  test('X11 (FUX P3-8): macOS is offered biometric unlock only when its build carries a keychain access group', () {
    final entitled = [
      File('macos/Runner/Release.entitlements').readAsStringSync(),
      File('macos/Runner/DebugProfile.entitlements').readAsStringSync(),
    ].every((e) => e.contains('keychain-access-groups'));
    expect(kBiometricBindingPlatforms.contains(TargetPlatform.macOS), entitled,
        reason: 'the data-protection keychain needs the access group to write the bound item');
  });

  testWidgets('W56 (2): without bindable biometrics the Closure switch cannot be turned on', (tester) async {
    _os.canAuth = 'ErrorNoBiometricEnrolled';
    final dir = _tmp();
    final session = await _sealed(tester, '${dir.path}/session.json');
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger(),
      biometrics: DeviceBiometrics(),
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await _settle(tester);
    await tester.tap(find.text('Closure'));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('settings-biometrics')));
    await tester.pump();
    final tile = tester.widget<SwitchListTile>(find.byKey(const Key('settings-biometrics')));
    expect(tile.onChanged, isNull, reason: 'switch offered');
    expect(tile.value, isFalse);
    expect(await tester.runAsync(_plain), isEmpty);
    expect(_os.count('write'), 0);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('X13 (FUX P3-6): a store the OS does not seal leaves biometrics off and says so', (tester) async {
    final dir = _tmp();
    final session = await _sealed(tester, '${dir.path}/session.json');
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger(),
      biometrics: _NoSeal(),
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await _settle(tester);
    await tester.tap(find.text('Closure'));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('settings-biometrics')));
    await tester.pump();
    final tile = tester.widget<SwitchListTile>(find.byKey(const Key('settings-biometrics')));
    expect((tile.subtitle! as Text).data, 'Password still encrypts shewall.bin. Biometrics only unlock this device.');
    await tester.tap(find.descendant(of: find.byKey(const Key('settings-biometrics')), matching: find.byType(Switch)));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('bio-seal-password')), _pw);
    await tester.tap(find.descendant(of: find.byKey(const Key('bio-seal')), matching: find.text('Seal')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Biometrics did not seal the password. Biometrics stay off.'), findsOneWidget);
    expect(session.biometricsEnabled, isFalse);
    expect(tester.widget<SwitchListTile>(find.byKey(const Key('settings-biometrics'))).value, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('W56 (3): the old token and wrap are deleted at start and the password is asked for',
      (tester) async {
    final dir = _tmp();
    final path = '${dir.path}/session.json';
    await _sealed(tester, path);
    // A session written by an older build: its biometrics flag was on.
    final env = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
    env.remove('biometricsBound');
    env['biometricsEnabled'] = true;
    File(path).writeAsStringSync(jsonEncode(env));
    const token = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
    FlutterSecureStorage.setMockInitialValues({
      _oldTokenKey: token,
      _oldWrapKey: _oldWrap(_pw, token),
    });
    final locked = ShearSession(store: File(path));
    await tester.runAsync(() => locked.loadOrCreate());
    await tester.pumpWidget(ShearWalletApp(
      session: locked,
      ledger: ShearLedger(),
      biometrics: DeviceBiometrics(),
      skipPoolSync: true,
    ));
    await _settle(tester);
    expect(find.text('Unlock'), findsOneWidget);
    final plain = await tester.runAsync(_plain);
    expect(plain!.containsKey(_oldTokenKey), isFalse, reason: 'old token');
    expect(plain.containsKey(_oldWrapKey), isFalse, reason: 'old wrap');
    expect(find.byKey(const Key('unlock-biometrics')), findsNothing,
        reason: 'the password is asked for, not biometrics');
    expect(locked.biometricsEnabled, isFalse);
    expect(_os.count('read'), 0, reason: 'nothing released at start');
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('W56 (4): a failed or cancelled biometric check releases nothing', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final bio = DeviceBiometrics();
    await bio.rememberPassword(_pw);
    _os.pass = false;
    expect(await bio.recalledPassword(), isNull, reason: 'check refused');
    _os.pass = true;
    expect(await bio.recalledPassword(), _pw, reason: 'check passed');
  });

  testWidgets('W56 (4): Unlock with biometrics stays locked when the OS check is refused',
      (tester) async {
    final dir = _tmp();
    final path = '${dir.path}/session.json';
    await _sealed(tester, path, bio: true);
    await tester.runAsync(() => DeviceBiometrics().rememberPassword(_pw));
    final locked = ShearSession(store: File(path));
    await tester.runAsync(() => locked.loadOrCreate());
    final appKey = GlobalKey<ShearWalletAppState>();
    await tester.pumpWidget(ShearWalletApp(
      key: appKey,
      session: locked,
      ledger: ShearLedger(),
      biometrics: DeviceBiometrics(),
      skipPoolSync: true,
    ));
    await _settle(tester);
    expect(find.text('Unlock'), findsOneWidget);
    _os.pass = false;
    await tester.runAsync(() => appKey.currentState!.unlockBiometricsNow());
    await _settle(tester, 4);
    expect(find.text('Spendable'), findsNothing, reason: 'unlocked without the OS check');
    expect(find.text('Biometrics failed. Use your password.'), findsOneWidget);
    _os.pass = true;
    await tester.runAsync(() => appKey.currentState!.unlockBiometricsNow());
    await _settle(tester, 10);
    expect(find.text('Spendable'), findsOneWidget, reason: 'the passed check unlocks');
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

/// A device whose biometrics are there but whose store does not seal.
class _NoSeal extends MemoryBiometrics {
  @override
  Future<bool> rememberPassword(String password) async => false;
}
