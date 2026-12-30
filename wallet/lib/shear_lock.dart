import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'qr/qr_state_cut.dart' show qrJsonOfBytes;
import 'qr/qr_state_text.dart' show qrJsonPieces, qrJsonWithText;
import 'shear_password_key.dart';
import 'shear_sodium.dart' show ShearSealedBytes, ShearSodiumAesGcm;

/// A wallet-file key: the KDF output for one password and one salt.
///
/// Owner card (25 Nov, "Derive once per unlock"): the key is derived once when
/// the wallet is opened and kept in memory next to the password. Each save
/// seals with this salt and key and a fresh random 96-bit GCM nonce; a
/// password change derives a new salt and key. Never logged, never written.
class ShearLockKey {
  ShearLockKey._(this.kdf, this.salt, List<int> bytes)
      : _bytes = Uint8List.fromList(bytes);

  /// [ShearLock.kdfArgon2id] or [ShearLock.kdfLegacyPbkdf2].
  final String kdf;
  final Uint8List salt;
  final Uint8List _bytes;

  SecretKey get secretKey => SecretKeyData(_bytes);

  /// Whether this key is the one [env] was sealed with: same KDF and salt.
  /// (The KDF parameters are the build's constants for either KDF.)
  bool opens(Map<String, dynamic> env) {
    final raw = env['salt'];
    if (raw is! String) return false;
    if (ShearLock._kdfOf(env) != kdf) return false;
    final Uint8List s;
    try {
      s = base64Decode(raw);
    } on FormatException {
      return false;
    }
    if (s.length != salt.length) return false;
    var diff = 0;
    for (var i = 0; i < s.length; i++) {
      diff |= s[i] ^ salt[i];
    }
    return diff == 0;
  }

  /// For an isolate hop or a worker spec (memory only, never a file or a log).
  Map<String, String> toWire() => {
        'kdf': kdf,
        'salt': base64Encode(salt),
        'key': base64Encode(_bytes),
      };

  static ShearLockKey? fromWire(Object? raw) {
    if (raw is! Map) return null;
    final kdf = raw['kdf'];
    final salt = raw['salt'];
    final key = raw['key'];
    if (kdf is! String || salt is! String || key is! String) return null;
    if (kdf != ShearLock.kdfArgon2id && kdf != ShearLock.kdfLegacyPbkdf2) return null;
    try {
      final k = base64Decode(key);
      if (k.length != 32) return null;
      return ShearLockKey._(kdf, base64Decode(salt), k);
    } on FormatException {
      return null;
    }
  }
}

/// Password-encrypted JSON envelope for shewall.bin / session.
class ShearLock {
  static const kind = 'shear-shewall-v1-enc';
  static const kdfArgon2id = 'argon2id-shewall';
  static const kdfLegacyPbkdf2 = 'pbkdf2-sha256-100000';
  static final _aes = AesGcm.with256bits();

  /// Key derivations (Argon2id or the legacy PBKDF2) run in this isolate.
  /// Tests and the follow profile read the change across a call.
  static int debugDerivations = 0;

  /// Which AES-256-GCM made the last seal and the last open in this isolate:
  /// 'native' (the bundled libsodium) or 'dart' (the Dart package). The
  /// envelope is the same bytes either way.
  static String debugLastSealCipher = '';
  static String debugLastOpenCipher = '';

  /// Tests: 'dart' or 'native' forces that cipher in this isolate; null (the
  /// default) uses the native one where it is present.
  static String? debugForceCipher;

  /// Whether this process has the native cipher: libsodium loaded and a CPU
  /// with hardware AES. Without it every seal and open runs the Dart cipher.
  static bool get nativeCipherAvailable => ShearSodiumAesGcm.tryLoad() != null;

  static Pbkdf2 _pbkdf2() => Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: 100000,
        bits: 256,
      );

  /// The KDF an envelope names; 'argon2id' is the same derivation as
  /// [kdfArgon2id]; no name is the legacy PBKDF2.
  static String _kdfOf(Map<String, dynamic> env) {
    final kdf = (env['kdf'] as String?) ?? kdfLegacyPbkdf2;
    if (kdf == kdfArgon2id || kdf == 'argon2id') return kdfArgon2id;
    if (kdf == kdfLegacyPbkdf2) return kdfLegacyPbkdf2;
    throw const FormatException('unknown_kdf');
  }

  /// A new key for [password], with a new random 16-byte salt (first save, password change): worked out both ways
  /// ([shearNewPasswordKey]).
  static Future<ShearLockKey> deriveKey(String password, {Uint8List? salt}) async {
    final s = salt ?? _rand(16);
    debugDerivations++;
    return ShearLockKey._(kdfArgon2id, s, await shearNewPasswordKey(password, s));
  }

  /// Seals with a new salt and key derived from [password].
  static Future<Map<String, dynamic>> seal(
    Map<String, dynamic> plain,
    String password,
  ) async =>
      sealWith(plain, await deriveKey(password));

  /// Seals with [key] (an Argon2id key) and a fresh random 96-bit nonce. The
  /// envelope is the same as [seal] writes: the password alone opens it.
  ///
  /// `outside`: its content ('ct') is a [ShearSealedBytes] where this build and CPU have the native cipher,
  /// and the caller frees it.
  static Future<Map<String, dynamic>> sealWith(
    Map<String, dynamic> plain,
    ShearLockKey key, {
    bool outside = false,
  }) async {
    if (outside) {
      if (_sealOutside(plain, key) case final box?) return _envelopeOf(key, box.nonce, box.tag, box.ct);
    }
    final box = await _sealRaw(Uint8List.fromList(utf8.encode(qrJsonWithText(plain))), key);
    return _envelopeOf(key, box.nonce, box.tag, base64Encode(box.ct));
  }

  static ({Uint8List nonce, ShearSealedBytes ct, Uint8List tag})? _sealOutside(Map<String, dynamic> plain, ShearLockKey key) {
    if (key.kdf != kdfArgon2id) throw StateError('seal_needs_argon2id_key');
    final native = _native();
    if (native == null) return null;
    final nonce = _rand(12);
    try {
      final box = native.sealText(qrJsonPieces(plain), key._bytes, nonce);
      debugLastSealCipher = 'native';
      return (nonce: nonce, ct: box.cipherText, tag: box.tag);
    } catch (_) {
      // A save never fails for the native cipher: the Dart one seals.
      if (debugForceCipher == 'native') rethrow;
      return null;
    }
  }

  static Map<String, dynamic> _envelopeOf(ShearLockKey key, Uint8List nonce, Uint8List tag, Object ct) => {
      'kind': kind,
      'kdf': kdfArgon2id,
      'cipher': 'aes-256-gcm',
      'salt': base64Encode(key.salt),
      'nonce': base64Encode(nonce),
      'mac': base64Encode(tag),
      'ct': ct,
      'argonMemoryKib': shewallArgonMemoryKib,
      'argonIters': shewallArgonIters,
      'argonParallel': shewallArgonParallel,
    };

  /// Seals raw bytes as [sealWith] seals a JSON content. `head` is the
  /// envelope without its content, which is `ct`: bytes, not text.
  static Future<({Map<String, dynamic> head, Uint8List ct})> sealBytes(
    Uint8List clear,
    ShearLockKey key,
  ) async {
    final box = await _sealRaw(clear, key);
    return (
      head: <String, dynamic>{
        'kind': kind,
        'kdf': kdfArgon2id,
        'cipher': 'aes-256-gcm',
        'salt': base64Encode(key.salt),
        'nonce': base64Encode(box.nonce),
        'mac': base64Encode(box.tag),
      },
      ct: box.ct,
    );
  }

  /// Opens what [sealBytes] made with [key]; throws when it does not verify.
  static Future<Uint8List> openBytes(
    Map<String, dynamic> head,
    Uint8List ct,
    ShearLockKey key,
  ) async {
    if (head['kind'] != kind || !key.opens(head)) {
      throw const FormatException('sealed with another key');
    }
    final clear = await _openRaw(ct, base64Decode(head['nonce'] as String), Mac(base64Decode(head['mac'] as String)), key);
    return clear is Uint8List ? clear : Uint8List.fromList(clear);
  }

  static Future<({Uint8List nonce, Uint8List ct, Uint8List tag})> _sealRaw(
    Uint8List clear,
    ShearLockKey key,
  ) async {
    if (key.kdf != kdfArgon2id) throw StateError('seal_needs_argon2id_key');
    final nonce = _rand(12);
    Uint8List? ct;
    Uint8List? tag;
    final native = _native();
    if (native != null) {
      try {
        final box = native.seal(clear, key._bytes, nonce);
        ct = box.cipherText;
        tag = box.tag;
        debugLastSealCipher = 'native';
      } catch (_) {
        // A save never fails for the native cipher: the Dart one seals.
        if (debugForceCipher == 'native') rethrow;
      }
    }
    if (ct == null || tag == null) {
      final box = await _aes.encrypt(clear, secretKey: key.secretKey, nonce: nonce);
      ct = Uint8List.fromList(box.cipherText);
      tag = Uint8List.fromList(box.mac.bytes);
      debugLastSealCipher = 'dart';
    }
    return (nonce: nonce, ct: ct, tag: tag);
  }

  static Future<Map<String, dynamic>> open(
    Map<String, dynamic> env,
    String password,
  ) async =>
      (await openKeeping(env, password)).plain;

  /// Opens [env]. [key] is used when it is the key [env] was sealed with
  /// (same KDF and salt); otherwise the key is derived from [password]. The
  /// key that opened it is returned beside the content. `read`: tried first on a content opened outside the Dart
  /// heap; null from it means that the content is read as it always is.
  static Future<({Map<String, dynamic> plain, ShearLockKey key})> openKeeping(
    Map<String, dynamic> env,
    String password, {
    ShearLockKey? key,
    Map<String, dynamic>? Function(Uint8List clear)? read,
  }) async {
    if (env['kind'] != kind) {
      throw const FormatException('not an encrypted shewall');
    }
    final salt = base64Decode(env['salt'] as String);
    final nonce = base64Decode(env['nonce'] as String);
    final mac = Mac(base64Decode(env['mac'] as String));
    // A [ShearSealedBytes] where the file was read outside the Dart heap: opened and read there too.
    final outside = env['ct'];
    final ct = outside is ShearSealedBytes ? outside.bytes : base64Decode(outside as String);
    final kdf = _kdfOf(env);
    Future<({Map<String, dynamic> plain, ShearLockKey key})> open(ShearLockKey use) async {
      if (outside is ShearSealedBytes && nonce.length == 12 && mac.bytes.length == 16) {
        final plain = _native()?.openOutside(outside, Uint8List.fromList(mac.bytes), use._bytes, nonce, (clear) => read?.call(clear) ?? qrJsonOfBytes(clear) as Map<String, dynamic>);
        if (plain != null) {
          debugLastOpenCipher = 'native';
          return (plain: plain, key: use);
        }
      }
      final clear = await _openRaw(ct, nonce, mac, use);
      return (plain: jsonDecode(utf8.decode(clear)) as Map<String, dynamic>, key: use);
    }

    if (key != null && key.opens(env)) return open(key);
    debugDerivations++;
    ShearLockKey of(List<int> bytes) => ShearLockKey._(kdf, Uint8List.fromList(salt), bytes);
    if (kdf == kdfArgon2id) return shearOpenWithPassword(password, salt, (bytes) => open(of(bytes)));
    final made = await _pbkdf2().deriveKeyFromPassword(password: password, nonce: salt);
    return open(of(await made.extractBytes()));
  }

  static Future<List<int>> _openRaw(Uint8List ct, Uint8List nonce, Mac mac, ShearLockKey use) async {
    List<int>? clear;
    final native = _native();
    if (native != null && nonce.length == 12 && mac.bytes.length == 16) {
      try {
        clear = native.open(ct, Uint8List.fromList(mac.bytes), use._bytes, nonce);
      } catch (_) {
        clear = null;
      }
      if (clear != null) {
        debugLastOpenCipher = 'native';
      } else if (debugForceCipher == 'native') {
        throw SecretBoxAuthenticationError();
      }
    }
    if (clear == null) {
      // The Dart cipher decides a tag that does not verify (a wrong
      // password): the native one only ever speeds up an open that does.
      clear = await _aes.decrypt(
        SecretBox(ct, nonce: nonce, mac: mac),
        secretKey: use.secretKey,
      );
      debugLastOpenCipher = 'dart';
    }
    return clear;
  }

  /// The native cipher, or null: this build or CPU has none, or a test
  /// forced the Dart one.
  static ShearSodiumAesGcm? _native() {
    if (debugForceCipher == 'dart') return null;
    final native = ShearSodiumAesGcm.tryLoad();
    if (native == null && debugForceCipher == 'native') throw StateError('native_cipher_unavailable');
    return native;
  }

  static Uint8List _rand(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));
  }
}
