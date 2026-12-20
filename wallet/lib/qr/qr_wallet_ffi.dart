// The wallet's native library on the new chain (crypto/native/qr/wallet): note delivery keys,
// sealing and opening (owner ruling C-1069), and the primitives of the wallet's end of the peer
// link (qr_link.dart): X25519, HQC-1 and ChaCha20-Poly1305. A release build loads only the library bundled with
// it: Linux <exe>/lib/libshear_qr_wallet.so, Windows <exe>\shear_qr_wallet.dll, Android the
// packaged libshear_qr_wallet.so. A debug or test run may name another with SHEAR_QR_WALLET_LIB.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'qr_suite.dart';

typedef _KeysC = Int32 Function(Pointer<Uint8>, Uint32, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef QrDeliveryKeysFn = int Function(Pointer<Uint8>, int, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef _SealC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef QrNoteSealFn = int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef _OpenC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef QrNoteOpenFn = int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef _Ptr2C = Int32 Function(Pointer<Uint8>, Pointer<Uint8>);
typedef QrPtr2Fn = int Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _Ptr3C = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef QrPtr3Fn = int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef _AeadC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32, Pointer<Uint8>);
typedef QrAeadFn = int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>);

const bool _release = bool.fromEnvironment('dart.vm.product');

/// Where the bundled library sits for this operating system and executable folder.
String qrWalletBundledLibrary({required String operatingSystem, required String exeDir}) {
  switch (operatingSystem) {
    case 'windows':
      return '$exeDir\\shear_qr_wallet.dll';
    case 'android':
      return 'libshear_qr_wallet.so';
    default:
      return '$exeDir/lib/libshear_qr_wallet.so';
  }
}

class QrWalletLib {
  QrWalletLib._(DynamicLibrary lib)
      : deliveryKeys = lib.lookupFunction<_KeysC, QrDeliveryKeysFn>('shear_qr_delivery_keys'),
        seal = lib.lookupFunction<_SealC, QrNoteSealFn>('shear_qr_note_seal'),
        open = lib.lookupFunction<_OpenC, QrNoteOpenFn>('shear_qr_note_open'),
        x25519Public = lib.lookupFunction<_Ptr2C, QrPtr2Fn>('shear_qr_x25519_public'),
        x25519Shared = lib.lookupFunction<_Ptr3C, QrPtr3Fn>('shear_qr_x25519_shared'),
        hqcKeygen = lib.lookupFunction<_Ptr3C, QrPtr3Fn>('shear_hqc1_keygen'),
        hqcDecaps = lib.lookupFunction<_Ptr3C, QrPtr3Fn>('shear_hqc1_decaps'),
        aeadSeal = lib.lookupFunction<_AeadC, QrAeadFn>('shear_qr_aead_seal'),
        aeadOpen = lib.lookupFunction<_AeadC, QrAeadFn>('shear_qr_aead_open');

  final QrDeliveryKeysFn deliveryKeys;
  final QrNoteSealFn seal;
  final QrNoteOpenFn open;

  /// (secret 32, public 32): the X25519 public key.
  final QrPtr2Fn x25519Public;

  /// (secret 32, peer 32, shared 32): 1 when the secret is all zeros (a point of small order).
  final QrPtr3Fn x25519Shared;

  /// (seed 32, public 2241, secret 2321): an HQC-1 key pair.
  final QrPtr3Fn hqcKeygen;

  /// (secret 2321, ciphertext 4433, shared 32): the secret an HQC-1 ciphertext carries.
  final QrPtr3Fn hqcDecaps;

  /// (key 32, nonce 12, ad, adLen, plain, len, out len + 16): ChaCha20-Poly1305, the tag last.
  final QrAeadFn aeadSeal;

  /// (key 32, nonce 12, ad, adLen, sealed, len, out len - 16): 1 when the tag does not check.
  final QrAeadFn aeadOpen;

  static QrWalletLib? _one;
  static QrWalletLib get instance => _one ??= QrWalletLib._(qrWalletOpenLibrary());
}

/// The wallet's native library: the bundled one, or in a debug or test run the one
/// SHEAR_QR_WALLET_LIB names. Shared with the launchpad's binding (qr_launchpad.dart).
DynamicLibrary qrWalletOpenLibrary() {
  final env = Platform.environment['SHEAR_QR_WALLET_LIB'];
  if (!_release && env != null && env.isNotEmpty) {
    try {
      return DynamicLibrary.open(env);
    } catch (e) {
      throw QrError('qr_wallet_lib_load:$e');
    }
  }
  final path = qrWalletBundledLibrary(operatingSystem: Platform.operatingSystem, exeDir: File(Platform.resolvedExecutable).parent.path);
  try {
    return DynamicLibrary.open(path);
  } catch (e) {
    throw QrError('qr_wallet_lib_load:$e');
  }
}

/// Native buffers for one call: filled from Dart bytes, read back, and wiped before they are freed.
class QrNativeBuffers {
  final List<(Pointer<Uint8>, int)> _all = [];

  Pointer<Uint8> input(Uint8List bytes) {
    final p = calloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    p.asTypedList(bytes.length).setAll(0, bytes);
    _all.add((p, bytes.length));
    return p;
  }

  Pointer<Uint8> output(int length) {
    final p = calloc<Uint8>(length);
    _all.add((p, length));
    return p;
  }

  void free() {
    for (final (p, n) in _all) {
      p.asTypedList(n).fillRange(0, n, 0);
      calloc.free(p);
    }
    _all.clear();
  }
}
