import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// libsodium ristretto255 (prove hot path). Falls back to Dart if missing.
final class ShearSodium {
  ShearSodium._(this._lib)
      : _init = _lib.lookupFunction<Int32 Function(), int Function()>('sodium_init'),
        _scmul = _lib.lookupFunction<
            Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>),
            int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>)>('crypto_scalarmult_ristretto255'),
        _scbase = _lib.lookupFunction<
            Int32 Function(Pointer<Uint8>, Pointer<Uint8>),
            int Function(Pointer<Uint8>, Pointer<Uint8>)>('crypto_scalarmult_ristretto255_base'),
        _add = _lib.lookupFunction<
            Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>),
            int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>)>('crypto_core_ristretto255_add'),
        _sub = _lib.lookupFunction<
            Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>),
            int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>)>('crypto_core_ristretto255_sub'),
        _fromHash = _lib.lookupFunction<
            Int32 Function(Pointer<Uint8>, Pointer<Uint8>),
            int Function(Pointer<Uint8>, Pointer<Uint8>)>('crypto_core_ristretto255_from_hash'),
        _valid = _lib.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>(
            'crypto_core_ristretto255_is_valid_point');

  final DynamicLibrary _lib;
  final int Function() _init;
  final int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>) _scmul;
  final int Function(Pointer<Uint8>, Pointer<Uint8>) _scbase;
  final int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>) _add;
  final int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>) _sub;
  final int Function(Pointer<Uint8>, Pointer<Uint8>) _fromHash;
  final int Function(Pointer<Uint8>) _valid;

  static ShearSodium? tryLoad() {
    // iOS links libsodium into the app. process() sees that static image.
    if (Platform.isIOS) {
      for (final opener in <DynamicLibrary Function()>[
        DynamicLibrary.process,
        DynamicLibrary.executable,
      ]) {
        try {
          final s = ShearSodium._(opener());
          s._init();
          return s;
        } catch (_) {}
      }
    }
    for (final name in _libNames()) {
      try {
        final lib = DynamicLibrary.open(name);
        final s = ShearSodium._(lib);
        s._init();
        return s;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  static List<String> _libNames() {
    String? exe;
    try {
      exe = File(Platform.resolvedExecutable).parent.path;
    } catch (_) {}
    // Tests run in flutter_tester, not beside a shipped library: a debug
    // build may name one. Profile and release open only libNamesFor's.
    const debug = !bool.fromEnvironment('dart.vm.product') && !bool.fromEnvironment('dart.vm.profile');
    final env = debug ? Platform.environment['SHEAR_SODIUM_LIB'] : null;
    return [
      if (env != null && env.isNotEmpty) env,
      ...libNamesFor(operatingSystem: Platform.operatingSystem, exeDir: exe),
    ];
  }

  /// The paths [tryLoad] opens, in order, on [operatingSystem]
  /// (Platform.operatingSystem's spelling) for an executable in [exeDir]
  /// (null when it cannot be read).
  static List<String> libNamesFor({required String operatingSystem, required String? exeDir}) {
    final out = <String>[];
    final isAndroid = operatingSystem == 'android';
    final isMacOS = operatingSystem == 'macos';
    final isLinux = operatingSystem == 'linux';
    // Android jniLibs soname. The loader resolves libsodium.so from the APK.
    if (isAndroid) out.add('libsodium.so');
    final exe = exeDir;
    if (exe != null) {
      if (operatingSystem == 'windows') {
        // The pinned build the Windows zip ships beside shear_wallet.exe,
        // by full path only: a bare name would load whatever libsodium.dll
        // the DLL search order finds first (the current folder, PATH).
        final sep = exe.contains('\\') ? '\\' : '/';
        final dir = exe.endsWith(sep) ? exe.substring(0, exe.length - 1) : exe;
        out.add('$dir${sep}libsodium.dll');
      } else if (isMacOS) {
        out.addAll([
          '$exe/../Frameworks/libsodium.26.dylib',
          '$exe/../Frameworks/libsodium.dylib',
          '$exe/libsodium.26.dylib',
          '$exe/libsodium.dylib',
        ]);
      } else if (isLinux) {
        out.addAll([
          '$exe/lib/libsodium.so.26',
          '$exe/lib/libsodium.so.23',
          '$exe/libsodium.so.26',
          '$exe/libsodium.so.23',
          '$exe/libsodium.so',
        ]);
      }
    }
    if (isMacOS) {
      out.addAll([
        'libsodium.26.dylib',
        'libsodium.dylib',
        '/opt/homebrew/lib/libsodium.dylib',
        '/usr/local/lib/libsodium.dylib',
      ]);
    } else if (isLinux) {
      out.addAll([
        'libsodium.so.26',
        'libsodium.so.23',
        'libsodium.so',
        '/usr/lib/x86_64-linux-gnu/libsodium.so.23',
        '/usr/lib/x86_64-linux-gnu/libsodium.so.26',
        '/usr/local/lib/libsodium.so',
      ]);
    }
    return out;
  }

  /// n·p. A point that is not a canonical encoding is refused here (as the
  /// Dart decode refuses it): libsodium returns -1 for a point it cannot
  /// decode and ignores the top bit RFC 9496 refuses (s < 2^255). For a
  /// valid point libsodium's -1 means the product is the identity, whose
  /// encoding is all zeros.
  Uint8List scalarmult(Uint8List n, Uint8List p) {
    if (n.length != 32 || p.length != 32) throw ArgumentError('ristretto');
    if (_isZero(n) || _isZero(p)) return Uint8List(32);
    if (p[31] & 0x80 != 0 || !isValidPoint(p)) throw ArgumentError('ristretto: not a canonical encoding');
    var rc = 0;
    final out = _call32((q, nn, pp) {
      _load(nn, n);
      _load(pp, p);
      rc = _scmul(q, nn, pp);
    });
    return rc == 0 ? out : Uint8List(32);
  }

  /// n·G. libsodium returns -1 only when the product is the identity
  /// (n a multiple of the group order): the all-zero encoding.
  Uint8List scalarmultBase(Uint8List n) {
    if (n.length != 32) throw ArgumentError('scalar');
    if (_isZero(n)) return Uint8List(32);
    var rc = 0;
    final out = _call32((q, nn, _) {
      _load(nn, n);
      rc = _scbase(q, nn);
    });
    return rc == 0 ? out : Uint8List(32);
  }

  Uint8List add(Uint8List a, Uint8List b) {
    if (a.length != 32 || b.length != 32) throw ArgumentError('ristretto');
    if (_isZero(a)) return Uint8List.fromList(b);
    if (_isZero(b)) return Uint8List.fromList(a);
    return _call32((r, p, q) {
      _load(p, a);
      _load(q, b);
      final rc = _add(r, p, q);
      if (rc != 0) throw StateError('ristretto_add');
    });
  }

  Uint8List sub(Uint8List a, Uint8List b) {
    if (a.length != 32 || b.length != 32) throw ArgumentError('ristretto');
    if (_isZero(b)) return Uint8List.fromList(a);
    return _call32((r, p, q) {
      _load(p, a);
      _load(q, b);
      final rc = _sub(r, p, q);
      if (rc != 0) throw StateError('ristretto_sub');
    });
  }

  /// [p] is a canonical ristretto255 encoding (the identity's included):
  /// libsodium's crypto_core_ristretto255_is_valid_point.
  bool isValidPoint(Uint8List p) {
    if (p.length != 32) return false;
    final q = malloc<Uint8>(32);
    try {
      for (var i = 0; i < 32; i++) {
        q[i] = p[i];
      }
      return _valid(q) == 1;
    } finally {
      malloc.free(q);
    }
  }

  Uint8List fromHash(Uint8List h64) {
    if (h64.length != 64) throw ArgumentError('hash64');
    final p = malloc<Uint8>(32);
    final h = malloc<Uint8>(64);
    try {
      for (var i = 0; i < 64; i++) {
        h[i] = h64[i];
      }
      final rc = _fromHash(p, h);
      if (rc != 0) throw StateError('ristretto_from_hash');
      return Uint8List.fromList(p.asTypedList(32));
    } finally {
      malloc.free(p);
      malloc.free(h);
    }
  }

  Uint8List _call32(void Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>) fn) {
    final a = malloc<Uint8>(32);
    final b = malloc<Uint8>(32);
    final c = malloc<Uint8>(32);
    try {
      fn(a, b, c);
      return Uint8List.fromList(a.asTypedList(32));
    } finally {
      malloc.free(a);
      malloc.free(b);
      malloc.free(c);
    }
  }

  static void _load(Pointer<Uint8> p, Uint8List b) {
    for (var i = 0; i < 32; i++) {
      p[i] = b[i];
    }
  }

  static bool _isZero(Uint8List b) {
    var acc = 0;
    for (final x in b) {
      acc |= x;
    }
    return acc == 0;
  }
}

typedef _AeadEncC = Int32 Function(
  Pointer<Uint8> c,
  Pointer<Uint8> mac,
  Pointer<Uint64> macLen,
  Pointer<Uint8> m,
  Uint64 mLen,
  Pointer<Uint8> ad,
  Uint64 adLen,
  Pointer<Uint8> nsec,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);
typedef _AeadEncD = int Function(
  Pointer<Uint8> c,
  Pointer<Uint8> mac,
  Pointer<Uint64> macLen,
  Pointer<Uint8> m,
  int mLen,
  Pointer<Uint8> ad,
  int adLen,
  Pointer<Uint8> nsec,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);
typedef _AeadDecC = Int32 Function(
  Pointer<Uint8> m,
  Pointer<Uint8> nsec,
  Pointer<Uint8> c,
  Uint64 cLen,
  Pointer<Uint8> mac,
  Pointer<Uint8> ad,
  Uint64 adLen,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);
typedef _AeadDecD = int Function(
  Pointer<Uint8> m,
  Pointer<Uint8> nsec,
  Pointer<Uint8> c,
  int cLen,
  Pointer<Uint8> mac,
  Pointer<Uint8> ad,
  int adLen,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);

/// libsodium AES-256-GCM with a detached tag, for the wallet-file envelope
/// (shear_lock.dart). It is the cipher the Dart package runs: 256-bit key,
/// 96-bit nonce, 128-bit tag, no associated data, so either side opens what
/// the other sealed. libsodium has it only on a CPU with hardware AES
/// (crypto_aead_aes256gcm_is_available): [tryLoad] is null without it, or
/// without libsodium, and the caller keeps the Dart cipher.
/// Sealed bytes outside the Dart heap. The wallet file of a chain with 200,000 credits is about 50 MB. Each copy of
/// it on the heap, in whatever isolate, made the runtime clear its memory, and every isolate of the app stands still
/// for the end of that, the screen's too: up to 90 ms, three times in each save.
///
/// Sent to another isolate it is the address alone; whoever made it calls [free], once, when nothing reads it.
final class ShearSealedBytes {
  ShearSealedBytes._(this._at, this.length);

  /// Room for `length` bytes, to be read into.
  factory ShearSealedBytes.room(int length) => ShearSealedBytes._(malloc<Uint8>(length == 0 ? 1 : length).address, length);

  final int _at;
  final int length;

  Uint8List get bytes => Pointer<Uint8>.fromAddress(_at).asTypedList(length);

  /// The bytes whose base64 text (ASCII) stands from `from` to `to` here, put at the start of the same room: from
  /// then on the one given back stands for it, and is the one to free. Null, with nothing changed that matters to
  /// a caller who then reads the text another way, when it is not base64 as the wallet writes it.
  ShearSealedBytes? unbase64(int from, int to) {
    if ((to - from) % 4 != 0) return null;
    final b = bytes;
    var end = to;
    while (end > from && to - end < 2 && b[end - 1] == 0x3d) {
      end--;
    }
    var at = 0, have = 0, bits = 0;
    for (var i = from; i < end; i++) {
      final v = _base64Of[b[i]];
      if (v < 0) return null;
      have = (have << 6 | v) & 0xffff;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        b[at++] = have >> bits & 0xff;
      }
    }
    if (have & ((1 << bits) - 1) != 0) return null;
    return ShearSealedBytes._(_at, at);
  }

  static final Int8List _base64Of = () {
    const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    final of = Int8List(256)..fillRange(0, 256, -1);
    for (var i = 0; i < 64; i++) {
      of[letters.codeUnitAt(i)] = i;
    }
    return of;
  }();

  /// The base64 text of [bytes], as ASCII, in pieces.
  Iterable<Uint8List> base64Pieces() sync* {
    const step = 3 << 13;
    for (var at = 0; at < length; at += step) {
      yield ascii.encode(base64Encode(Uint8List.sublistView(bytes, at, at + step < length ? at + step : length)));
    }
  }

  /// What jsonEncode asks for: the same text in one piece.
  String toJson() => base64Encode(bytes);

  void free() => malloc.free(Pointer<Uint8>.fromAddress(_at));
}

final class ShearSodiumAesGcm {
  ShearSodiumAesGcm._(this._enc, this._dec);

  static const keyBytes = 32;
  static const nonceBytes = 12;
  static const tagBytes = 16;

  final _AeadEncD _enc;
  final _AeadDecD _dec;

  /// Tests: called with the text of a seal in place, before it is sealed; what it throws fails that seal.
  static void Function()? debugSealFault;

  /// Tests: the bytes of a key, and those of a clear text, as they are when their memory is given back.
  static void Function(List<int> key, List<int> clear)? debugLetGo;

  static bool _tried = false;
  static ShearSodiumAesGcm? _loaded;

  /// Looked up once per isolate.
  static ShearSodiumAesGcm? tryLoad() {
    if (_tried) return _loaded;
    _tried = true;
    try {
      final lib = ShearSodium.tryLoad()?._lib;
      if (lib == null) return null;
      final available = lib.lookupFunction<Int32 Function(), int Function()>(
          'crypto_aead_aes256gcm_is_available');
      if (available() != 1) return null;
      _loaded = ShearSodiumAesGcm._(
        lib.lookupFunction<_AeadEncC, _AeadEncD>('crypto_aead_aes256gcm_encrypt_detached'),
        lib.lookupFunction<_AeadDecC, _AeadDecD>('crypto_aead_aes256gcm_decrypt_detached'),
      );
    } catch (_) {
      _loaded = null;
    }
    return _loaded;
  }

  /// Ciphertext (the length of [plain]) and its 16-byte tag.
  ({Uint8List cipherText, Uint8List tag}) seal(Uint8List plain, Uint8List key, Uint8List nonce) {
    if (key.length != keyBytes || nonce.length != nonceBytes) throw ArgumentError('aes256gcm');
    final n = plain.length;
    final m = malloc<Uint8>(n == 0 ? 1 : n);
    final c = malloc<Uint8>(n == 0 ? 1 : n);
    final mac = malloc<Uint8>(tagBytes);
    final macLen = malloc<Uint64>();
    final k = malloc<Uint8>(keyBytes);
    final np = malloc<Uint8>(nonceBytes);
    try {
      m.asTypedList(n).setAll(0, plain);
      k.asTypedList(keyBytes).setAll(0, key);
      np.asTypedList(nonceBytes).setAll(0, nonce);
      macLen.value = 0;
      final rc = _enc(c, mac, macLen, m, n, nullptr, 0, nullptr, np, k);
      if (rc != 0 || macLen.value != tagBytes) throw StateError('aes256gcm_seal');
      return (
        cipherText: Uint8List.fromList(c.asTypedList(n)),
        tag: Uint8List.fromList(mac.asTypedList(tagBytes)),
      );
    } finally {
      k.asTypedList(keyBytes).fillRange(0, keyBytes, 0);
      m.asTypedList(n).fillRange(0, n, 0);
      malloc.free(m);
      malloc.free(c);
      malloc.free(mac);
      malloc.free(macLen);
      malloc.free(k);
      malloc.free(np);
    }
  }

  /// [seal] of the UTF-8 of `pieces`, which are put together and sealed in place outside the Dart heap.
  ({ShearSealedBytes cipherText, Uint8List tag}) sealText(List<String> pieces, Uint8List key, Uint8List nonce) {
    if (key.length != keyBytes || nonce.length != nonceBytes) throw ArgumentError('aes256gcm');
    var n = 0;
    for (final piece in pieces) {
      n += _plainAscii(piece) ? piece.length : utf8.encode(piece).length;
    }
    final m = malloc<Uint8>(n == 0 ? 1 : n);
    final mac = malloc<Uint8>(tagBytes);
    final macLen = malloc<Uint64>();
    final k = malloc<Uint8>(keyBytes);
    final np = malloc<Uint8>(nonceBytes);
    var sealed = false;
    try {
      final to = m.asTypedList(n);
      var at = 0;
      for (final piece in pieces) {
        if (_plainAscii(piece)) {
          for (var i = 0; i < piece.length; i++) {
            to[at++] = piece.codeUnitAt(i);
          }
        } else {
          final bytes = utf8.encode(piece);
          to.setAll(at, bytes);
          at += bytes.length;
        }
      }
      k.asTypedList(keyBytes).setAll(0, key);
      np.asTypedList(nonceBytes).setAll(0, nonce);
      macLen.value = 0;
      debugSealFault?.call();
      final rc = _enc(m, mac, macLen, m, n, nullptr, 0, nullptr, np, k);
      if (rc != 0 || macLen.value != tagBytes) throw StateError('aes256gcm_seal');
      sealed = true;
      return (cipherText: ShearSealedBytes._(m.address, n), tag: Uint8List.fromList(mac.asTypedList(tagBytes)));
    } finally {
      k.asTypedList(keyBytes).fillRange(0, keyBytes, 0);
      if (!sealed) m.asTypedList(n).fillRange(0, n, 0);
      debugLetGo?.call(List.of(k.asTypedList(keyBytes)), List.of(m.asTypedList(n)));
      if (!sealed) malloc.free(m);
      malloc.free(mac);
      malloc.free(macLen);
      malloc.free(k);
      malloc.free(np);
    }
  }

  /// What `read` makes of the plaintext, which stands outside the Dart heap for that long and is wiped after; null
  /// when the tag does not verify. `cipherText` stays as it is.
  T? openOutside<T extends Object>(ShearSealedBytes cipherText, Uint8List tag, Uint8List key, Uint8List nonce, T Function(Uint8List clear) read) {
    if (key.length != keyBytes || nonce.length != nonceBytes || tag.length != tagBytes) return null;
    final n = cipherText.length;
    final m = malloc<Uint8>(n == 0 ? 1 : n);
    final mac = malloc<Uint8>(tagBytes);
    final k = malloc<Uint8>(keyBytes);
    final np = malloc<Uint8>(nonceBytes);
    var opened = false;
    try {
      mac.asTypedList(tagBytes).setAll(0, tag);
      k.asTypedList(keyBytes).setAll(0, key);
      np.asTypedList(nonceBytes).setAll(0, nonce);
      if (_dec(m, nullptr, Pointer<Uint8>.fromAddress(cipherText._at), n, mac, nullptr, 0, np, k) != 0) return null;
      opened = true;
      return read(m.asTypedList(n));
    } finally {
      k.asTypedList(keyBytes).fillRange(0, keyBytes, 0);
      if (opened) m.asTypedList(n).fillRange(0, n, 0);
      debugLetGo?.call(List.of(k.asTypedList(keyBytes)), opened ? List.of(m.asTypedList(n)) : const []);
      malloc.free(m);
      malloc.free(mac);
      malloc.free(k);
      malloc.free(np);
    }
  }

  static bool _plainAscii(String s) {
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) >= 0x80) return false;
    }
    return true;
  }

  /// The plaintext, or null when the tag does not verify (a wrong key, or
  /// bytes that were changed).
  Uint8List? open(Uint8List cipherText, Uint8List tag, Uint8List key, Uint8List nonce) {
    if (key.length != keyBytes || nonce.length != nonceBytes || tag.length != tagBytes) return null;
    final n = cipherText.length;
    final m = malloc<Uint8>(n == 0 ? 1 : n);
    final c = malloc<Uint8>(n == 0 ? 1 : n);
    final mac = malloc<Uint8>(tagBytes);
    final k = malloc<Uint8>(keyBytes);
    final np = malloc<Uint8>(nonceBytes);
    try {
      c.asTypedList(n).setAll(0, cipherText);
      mac.asTypedList(tagBytes).setAll(0, tag);
      k.asTypedList(keyBytes).setAll(0, key);
      np.asTypedList(nonceBytes).setAll(0, nonce);
      final rc = _dec(m, nullptr, c, n, mac, nullptr, 0, np, k);
      if (rc != 0) return null;
      return Uint8List.fromList(m.asTypedList(n));
    } finally {
      k.asTypedList(keyBytes).fillRange(0, keyBytes, 0);
      m.asTypedList(n).fillRange(0, n, 0);
      malloc.free(m);
      malloc.free(c);
      malloc.free(mac);
      malloc.free(k);
      malloc.free(np);
    }
  }
}

typedef _PwC = Int32 Function(Pointer<Uint8>, Uint64, Pointer<Uint8>, Uint64, Pointer<Uint8>, Uint64, Size, Int32);
typedef _PwD = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int, int, int);

/// libsodium's Argon2id (crypto_pwhash, version 1.3). Its work memory is its own, outside the Dart heap; the library
/// gives it back to the system when it is done.
class ShearSodiumArgon {
  ShearSodiumArgon._(this._pwhash);
  final int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int, int, int) _pwhash;

  static const saltBytes = 16;
  static const _argon2id13 = 2;

  static bool _tried = false;
  static ShearSodiumArgon? _loaded;

  /// Tests only: what the password's and the key's own bytes are once they are given back.
  static void Function(List<int> password, List<int> key)? debugLetGo;

  /// Looked up once per isolate; null when this build has no library, or one without it.
  static ShearSodiumArgon? tryLoad() {
    if (_tried) return _loaded;
    _tried = true;
    try {
      final lib = ShearSodium.tryLoad()?._lib;
      if (lib != null) _loaded = ShearSodiumArgon._(lib.lookupFunction<_PwC, _PwD>('crypto_pwhash'));
    } catch (_) {
      _loaded = null;
    }
    return _loaded;
  }

  /// The key; null when the library does not do these settings, or has not the memory for them.
  Uint8List? key(Uint8List password, Uint8List salt, {required int memoryKib, required int iterations, required int parallel, required int length}) {
    if (parallel != 1 || salt.length != saltBytes) return null;
    final n = password.length;
    final out = malloc<Uint8>(length);
    final pw = malloc<Uint8>(n == 0 ? 1 : n);
    final s = malloc<Uint8>(saltBytes);
    try {
      pw.asTypedList(n).setAll(0, password);
      s.asTypedList(saltBytes).setAll(0, salt);
      if (_pwhash(out, length, pw, n, s, iterations, memoryKib * 1024, _argon2id13) != 0) return null;
      return Uint8List.fromList(out.asTypedList(length));
    } finally {
      pw.asTypedList(n).fillRange(0, n, 0);
      out.asTypedList(length).fillRange(0, length, 0);
      debugLetGo?.call(List.of(pw.asTypedList(n)), List.of(out.asTypedList(length)));
      malloc.free(out);
      malloc.free(pw);
      malloc.free(s);
    }
  }
}
