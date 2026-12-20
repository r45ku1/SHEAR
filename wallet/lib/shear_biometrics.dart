import 'dart:io';

import 'package:biometric_storage/biometric_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// macOS Touch ID in a sandboxed app fails with biometricOnly + data-protection keychain.
AuthenticationOptions shearAuthOptions({bool macos = false}) {
  if (macos) {
    return const AuthenticationOptions(
      biometricOnly: false,
      stickyAuth: true,
      useErrorDialogs: true,
    );
  }
  return const AuthenticationOptions(biometricOnly: true, stickyAuth: true);
}

/// Optional convenience unlock. The wallet password remains the shewall.bin key.
///
/// W56: the remembered password is released only by a biometric check the OS
/// binds to it. Where the OS cannot bind it, nothing is offered or stored.
abstract class ShearBiometrics {
  /// True only where the OS can bind a remembered password to a biometric check.
  Future<bool> get available;

  /// A biometric check that releases nothing (a re-auth gate before export).
  Future<bool> authenticate({String reason = 'Unlock Shear'});

  /// Stores [password] behind the OS biometric binding. False when nothing was stored.
  Future<bool> rememberPassword(String password);

  /// Runs the OS biometric check and returns the password only when it passes.
  /// Null when the check fails or is cancelled, or nothing is stored.
  Future<String?> recalledPassword({String reason = 'Unlock Shear'});

  Future<void> forget();

  /// Deletes what builds before W56 kept in the plain secure store (a token and
  /// a wrap of the password next to it). Not migrated: the password is asked for.
  Future<void> dropLegacy();
}

class NoBiometrics implements ShearBiometrics {
  const NoBiometrics();

  @override
  Future<bool> get available async => false;

  @override
  Future<bool> authenticate({String reason = 'Unlock Shear'}) async => false;

  @override
  Future<bool> rememberPassword(String password) async => false;

  @override
  Future<String?> recalledPassword({String reason = 'Unlock Shear'}) async => null;

  @override
  Future<void> forget() async {}

  @override
  Future<void> dropLegacy() async {}
}

/// In-memory stand-in for tests. Production uses [DeviceBiometrics].
/// Like the OS-bound store, it releases the password only when the check passes.
class MemoryBiometrics implements ShearBiometrics {
  MemoryBiometrics({this.canAuth = true, this.passAuth = true});

  bool canAuth;
  bool passAuth;
  String? stored;

  @override
  Future<bool> get available async => canAuth;

  @override
  Future<bool> authenticate({String reason = 'Unlock Shear'}) async => passAuth;

  @override
  Future<bool> rememberPassword(String password) async {
    if (!canAuth) return false;
    stored = password;
    return true;
  }

  @override
  Future<String?> recalledPassword({String reason = 'Unlock Shear'}) async =>
      passAuth ? stored : null;

  @override
  Future<void> forget() async {
    stored = null;
  }

  @override
  Future<void> dropLegacy() async {}
}

/// Platforms where the OS binds a stored secret to a biometric check:
/// Android (a Keystore key that needs a strong biometric for every use,
/// opened through BiometricPrompt with a CryptoObject) and iOS (a Keychain
/// item with biometry-current-set access control). Linux and Windows have no
/// such binding, so nothing is offered or stored there.
/// X11 (FUX P3-8): macOS is left out until its build carries a
/// keychain-access-groups entitlement; without it the data-protection
/// keychain refuses the bound item, so the switch would never turn on.
const Set<TargetPlatform> kBiometricBindingPlatforms = {
  TargetPlatform.android,
  TargetPlatform.iOS,
};

/// The bound store: a biometric check on every read, biometrics only (no
/// device PIN fallback), no validity window, current enrolment only.
StorageFileInitOptions shearBoundStoreOptions() => StorageFileInitOptions(
      authenticationRequired: true,
      androidBiometricOnly: true,
      darwinBiometricOnly: true,
    );

PromptInfo _prompt(String reason) => PromptInfo(
      androidPromptInfo: AndroidPromptInfo(title: reason, negativeButton: 'Use password'),
      iosPromptInfo: IosPromptInfo(saveTitle: reason, accessTitle: reason),
      macOsPromptInfo: IosPromptInfo(saveTitle: reason, accessTitle: reason),
    );

class DeviceBiometrics implements ShearBiometrics {
  DeviceBiometrics({
    LocalAuthentication? auth,
    FlutterSecureStorage? legacyStore,
  })  : _auth = auth ?? LocalAuthentication(),
        _legacy = legacyStore ??
            const FlutterSecureStorage(
              mOptions: MacOsOptions(useDataProtectionKeyChain: false),
            );

  static const boundStoreName = 'shear_wallet_unlock';
  static const legacyKeys = ['shear.wallet.unlock', 'shear.wallet.wrap'];
  final LocalAuthentication _auth;
  final FlutterSecureStorage _legacy;
  Future<BiometricStorageFile>? _file;

  bool get _platformBinds =>
      !kIsWeb && kBiometricBindingPlatforms.contains(defaultTargetPlatform);

  Future<BiometricStorageFile> _bound() async {
    final pending = _file ??= BiometricStorage().getStorage(
      boundStoreName,
      options: shearBoundStoreOptions(),
      promptInfo: _prompt('Unlock Shear'),
    );
    try {
      return await pending;
    } catch (_) {
      if (identical(_file, pending)) _file = null;
      rethrow;
    }
  }

  @override
  Future<bool> get available async {
    if (!_platformBinds) return false;
    try {
      final r = await BiometricStorage().canAuthenticate(options: shearBoundStoreOptions());
      return r == CanAuthenticateResponse.success;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> authenticate({String reason = 'Unlock Shear'}) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        options: shearAuthOptions(macos: Platform.isMacOS),
      );
    } catch (_) {
      if (!Platform.isMacOS) return false;
      try {
        return await _auth.authenticate(
          localizedReason: reason,
          options: shearAuthOptions(macos: true),
        );
      } catch (_) {
        return false;
      }
    }
  }

  @override
  Future<bool> rememberPassword(String password) async {
    if (password.isEmpty || !await available) return false;
    try {
      final f = await _bound();
      await f.write(password, promptInfo: _prompt('Seal the wallet password'));
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> recalledPassword({String reason = 'Unlock Shear'}) async {
    if (!_platformBinds) return null;
    try {
      final f = await _bound();
      final v = await f.read(promptInfo: _prompt(reason));
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> forget() async {
    if (!_platformBinds) return;
    try {
      final f = await _bound();
      await f.delete();
    } catch (_) {}
  }

  @override
  Future<void> dropLegacy() async {
    for (final k in legacyKeys) {
      try {
        await _legacy.delete(key: k);
      } catch (_) {}
    }
  }
}
