// The key of a wallet file and of its backup, made from the password: Argon2id with the settings below, the one
// place they stand. The bundled libsodium works it out where it is there, outside the managed memory: the Dart
// package leaves some 32 MB of small objects behind, and while the runtime moves those every thread of the app
// stands still, the screen's too. Both ways give the same key for the same password and salt
// (test/shear_password_key_test.dart), and none of it depends on that being so: a new key is worked out both ways
// before anything is sealed with it ([shearNewPasswordKey]), and a file the native key does not open is tried with
// the Dart one before the password is called wrong ([shearOpenWithPassword]).
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:meta/meta.dart';

import 'shear_sodium.dart' show ShearSodiumArgon;

const shewallArgonMemoryKib = 65536;
const shewallArgonIters = 3;
const shewallArgonParallel = 1;
const shewallArgonKeyLen = 32;

/// A new key that the two ways do not agree on: nothing is sealed with it.
const String kErrPasswordKey = 'password_key_mismatch';

/// Whether `e` is that failure.
bool passwordKeyDiffers(Object? e) => e is StateError && e.message == kErrPasswordKey;

/// What is said then, whatever was to be sealed.
const String kPasswordKeyText = 'This device could not work out the password key safely. Nothing was written. Try again.';

/// Tests only: stands in for libsodium in this isolate; an answer of null is a library that can not.
@visibleForTesting
Uint8List? Function(Uint8List password, Uint8List salt)? debugPasswordKeyNative;

/// [Isolate.run], where the tests' [debugPasswordKeyNative] goes along.
Future<T> shearKeyOff<T>(Future<T> Function() work) {
  final stand = debugPasswordKeyNative;
  if (stand == null) return Isolate.run(work);
  return Isolate.run(() {
    debugPasswordKeyNative = stand;
    return work();
  });
}

/// How often the Dart way has worked in this isolate. Tests read the change across a call.
int debugPasswordKeyDart = 0;

// The bytes the Dart package makes of a password (its deriveKeyFromPassword): no form of Unicode is put for another.
Uint8List _bytes(String password) => Uint8List.fromList(utf8.encode(password));

Uint8List? _native(String password, List<int> salt) {
  final pw = _bytes(password), s = Uint8List.fromList(salt);
  try {
    final stand = debugPasswordKeyNative;
    final key = stand != null
        ? stand(pw, s)
        : ShearSodiumArgon.tryLoad()?.key(pw, s, memoryKib: shewallArgonMemoryKib, iterations: shewallArgonIters, parallel: shewallArgonParallel, length: shewallArgonKeyLen);
    return key?.length == shewallArgonKeyLen ? key : null;
  } catch (_) {
    return null; // the Dart way does it
  } finally {
    pw.fillRange(0, pw.length, 0);
  }
}

/// The Dart way, as every wallet up to 11.3.2 has it.
Future<Uint8List> shearPasswordKeyDart(String password, List<int> salt) async {
  debugPasswordKeyDart++;
  final key = await Argon2id(
    parallelism: shewallArgonParallel,
    memory: shewallArgonMemoryKib,
    iterations: shewallArgonIters,
    hashLength: shewallArgonKeyLen,
  ).deriveKeyFromPassword(password: password, nonce: salt);
  return Uint8List.fromList(await key.extractBytes());
}

bool _same(Uint8List a, Uint8List b) {
  var diff = a.length ^ b.length;
  for (var i = 0; i < a.length && i < b.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// The key for something that is about to be sealed: worked out both ways. Throws [kErrPasswordKey] when they differ.
Future<Uint8List> shearNewPasswordKey(String password, List<int> salt) async {
  final native = _native(password, salt);
  final key = await shearPasswordKeyDart(password, salt);
  final same = native == null || _same(native, key);
  native?.fillRange(0, native.length, 0);
  if (same) return key;
  key.fillRange(0, key.length, 0);
  throw StateError(kErrPasswordKey);
}

/// What `open` gives with the key of `password` and `salt`. `open` throws [SecretBoxAuthenticationError] when the key
/// is not the one: that of the native way is then compared with the Dart one, and where they differ the Dart one is
/// tried. So a wrong password takes both ways, and no fault of the library is told as a wrong password. The bytes `open`
/// was given are wiped once it is over: it copies what it keeps.
Future<T> shearOpenWithPassword<T>(String password, List<int> salt, Future<T> Function(Uint8List key) open) async {
  final native = _native(password, salt);
  Uint8List? slow;
  try {
    if (native != null) {
      try {
        return await open(native);
      } on SecretBoxAuthenticationError {
        slow = await shearPasswordKeyDart(password, salt);
        if (_same(native, slow)) rethrow;
      }
    }
    return await open(slow ??= await shearPasswordKeyDart(password, salt));
  } finally {
    native?.fillRange(0, native.length, 0);
    slow?.fillRange(0, slow.length, 0);
  }
}
