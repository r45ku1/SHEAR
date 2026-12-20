// noteOpen follow-up (25 Nov): every libsodium ristretto call checks its
// return code. crypto_scalarmult_ristretto255 and its base form returned
// -1 unread (shear_sodium.dart scalarmult and scalarmultBase): a point
// libsodium could not decode gave whatever the output buffer held, and only
// a Dart decode in front kept it out. A native multiply now refuses such a
// point itself, as the Dart decode does, and a product that is the identity
// is the all-zero encoding on both paths.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ristretto.dart';

Uint8List _hex(String h) => Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

/// RFC 9496 A.2 encodings (one of each class), and the generator with the
/// top bit set (RFC 9496: s < 2^255).
const _refused = <String>[
  '00ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
  'edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  '0100000000000000000000000000000000000000000000000000000000000000',
  'ed57ffd8c914fb201471d1c3d245ce3c746fcbe63a3679d51b6a516ebebe0e20',
  '26948d35ca62e643e26a83177332e6b6afeb9d08e4268b650f1f5bbd8d81d371',
  '3eb858e78f5a7254d8c9731174a94f76755fd3941c0ac93735c07ba14579630e',
  'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  'e2f2ae0a6abc4e71a884a961c500515f58e30b6aa582dd8db6a65945e08d2df6',
];

/// The group order l, little-endian: l·P is the identity for every P.
const _order = 'edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010';

void main() {
  test('a native multiply refuses a point libsodium cannot decode, as the Dart decode does', () {
    if (!ristrettoNativeLoaded()) return markTestSkipped('libsodium is not loaded here');
    final s = scalarBytes(hashToScalar([Uint8List.fromList([7])]));
    for (final h in _refused) {
      expect(() => pointFrom(_hex(h)), throwsA(anything), reason: 'the Dart decode refuses $h');
      expect(() => mulBytes(_hex(h), s), throwsA(anything), reason: 'the native multiply refuses $h');
    }
  });

  test('a product that is the identity is the all-zero encoding, natively and in Dart', () {
    final g = mulGBytes(scalarBytes(hashToScalar([Uint8List.fromList([1])])));
    expect(mulBytes(g, _hex(_order)), Uint8List(32));
    expect(mulGBytes(_hex(_order)), Uint8List(32));
    expect(pointBytes(mulEl(pointFrom(g), scalarZero())), Uint8List(32), reason: 'the Dart identity encoding');
  });
}
