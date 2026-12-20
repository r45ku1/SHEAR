// LAG-6: the blind unwrap's shared point. The scan decoded the ephemeral key,
// multiplied it natively, then decoded and encoded the product again in Dart
// (four point conversions, about 32 ms per own note). The ephemeral key is
// still decoded by the same Dart code (so the same keys are refused, the same
// way), and the product's bytes are taken straight from the native multiply:
// two conversions. The bytes must be the same for every key, and an invalid
// key must fail exactly as before.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

Object? _outcome(Uint8List Function() f) {
  try {
    return f();
  } catch (e) {
    return 'threw ${e.runtimeType}';
  }
}

void main() {
  final rng = Random(11);
  Uint8List bytes(int n) => Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)));

  test('the shared point from the native multiply is the bytes the Element path gave, for valid keys', () {
    for (var i = 0; i < 48; i++) {
      final eph = mulGBytes(scalarBytes(randomScalar()));
      final x = randomScalar();
      expect(sharedPointBytes(eph, x), sharedPointBytesReference(eph, x), reason: 'key $i');
    }
  });

  test('an invalid ephemeral key has the same outcome on both paths', () {
    final invalid = <Uint8List>[
      Uint8List(32), // the identity encoding
      Uint8List.fromList(List<int>.filled(32, 0xff)), // not canonical
      Uint8List.fromList([1, ...List<int>.filled(31, 0)]), // negative
      Uint8List(31),
      Uint8List(33),
      // Hand-made strings in the classes RFC 9496 refuses (field element out
      // of range, negative, no square root); both paths see the same bytes.
      _hex('00ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff'),
      _hex('ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      _hex('f3ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      _hex('edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      _hex('0100000000000000000000000000000000000000000000000000000000000000'),
      _hex('01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      _hex('ed57ffd8c914fb201471d1c3d245ce3c746fcbe63a3679d51b6a516ebebe0e20'),
      _hex('c3aeb00b82dc74c21d8aabb26ecb8d7bc76a4f5e2fa6d3dbd3ed06b0aabc3b5e'),
      _hex('26948d35ca62e643e26a83177332e6b6afeb9d08e4268b650f1f5bbd8d81d371'),
      for (var i = 0; i < 24; i++) bytes(32),
    ];
    final x = randomScalar();
    for (final eph in invalid) {
      expect(_outcome(() => sharedPointBytes(eph, x)), _outcome(() => sharedPointBytesReference(eph, x)), reason: '$eph');
    }
  });

  test('unwrapBlind gives the same blind as the reference shared point', () {
    for (var i = 0; i < 16; i++) {
      final eph = mulGBytes(scalarBytes(randomScalar()));
      final x = randomScalar();
      final ct = scalarBytes(randomScalar());
      final extra = bytes(64);
      expect(unwrapBlind(eph, ct, x, extra), unwrapBlindWithShared(sharedPointBytesReference(eph, x), ct, extra), reason: 'case $i');
    }
  });

  // noteOpen (25 Nov): with libsodium loaded the shared point costs no Dart
  // point conversion (rEph is checked and multiplied natively); without it,
  // two (rEph decoded and encoded), not four.
  test('the shared point costs no Dart point conversion with libsodium, two without, not four', () {
    final eph = mulGBytes(scalarBytes(randomScalar()));
    final x = randomScalar();
    final before = debugPointCodecs;
    sharedPointBytes(eph, x);
    expect(debugPointCodecs - before, ristrettoNativeLoaded() ? 0 : 2);
  });
}

Uint8List _hex(String h) => Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
