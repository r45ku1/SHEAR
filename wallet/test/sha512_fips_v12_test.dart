import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_hash_v3.dart' as v3;

/// R40: the wallet's pure-Dart SHA-512 (lib/shear_hash_v3.dart, the copy that
/// derives the RandomX key for shearHashV3) is FIPS 180-4 SHA-512, and the key
/// it derives is the one a standard SHA-512 gives. K[53] was mistyped there
/// (0x4ed8aa4ae256485b for 0x4ed8aa4ae3418acb) to match sheark-miner/src/sha512.c.
/// Every message runs all 80 rounds, so any input shows a wrong round constant.

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _ascii(String s) => Uint8List.fromList(s.codeUnits);

/// shear_key (sheark-miner/src/shear_hash.c) with package:crypto's SHA-512.
String _refKey(Uint8List h) {
  final b = BytesBuilder()
    ..add(_ascii('ShearHash-v3/key'))
    ..add(h.sublist(4, 36))
    ..add(h.sublist(68, 100))
    ..add(h.sublist(36, 68))
    ..add(h.sublist(108, 112));
  return _hex(crypto.sha512.convert(b.toBytes()).bytes.sublist(0, 32));
}

const _fips = <String, String>{
  '': 'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e',
  'abc': 'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
  'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq': '204a8fc6dda82f0a0ced7beb8e08a41657c16ef468b228a8279be331a703c33596fd15c13b1b07f9aa1d3bea57789ca031ad85c7a71dd70354ec631238ca3445',
  'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu': '8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909',
};
const _millionA = 'e718483d0ce769644e2e42c7bc15b4638e1f98b13b2044285632a803afa973ebde0ff244877ea60a4cb0432ce577c31beb009c5c2c49aa2e4eadb217ad8cc09b';

void main() {
  test('the Dart SHA-512 gives the FIPS 180-4 vectors and package:crypto at every padding boundary', () {
    for (final e in _fips.entries) {
      expect(_hex(crypto.sha512.convert(_ascii(e.key)).bytes), e.value, reason: 'vector table');
      expect(_hex(v3.shearSha512(_ascii(e.key))), e.value, reason: '"${e.key}"');
    }
    expect(_hex(v3.shearSha512(Uint8List(1000000)..fillRange(0, 1000000, 0x61))), _millionA);
    final rnd = math.Random(40);
    for (final n in [1, 55, 56, 63, 64, 100, 111, 112, 113, 127, 128, 129, 239, 240, 255, 256, 1000]) {
      final m = Uint8List.fromList(List<int>.generate(n, (_) => rnd.nextInt(256)));
      expect(_hex(v3.shearSha512(m)), _hex(crypto.sha512.convert(m).bytes), reason: 'len $n');
    }
    // The mistyped constant gave this for "abc"; it must never come back.
    expect(_hex(v3.shearSha512(_ascii('abc'))).substring(0, 8), isNot('2a0fbfd8'));
  });

  test('shearKeyV3 is the key a standard SHA-512 gives', () {
    final rnd = math.Random(53);
    final headers = <Uint8List>[Uint8List(128)..[0] = 1];
    for (var i = 0; i < 32; i++) {
      headers.add(Uint8List.fromList(List<int>.generate(128, (_) => rnd.nextInt(256))));
    }
    for (final h in headers) {
      expect(_hex(v3.shearKeyV3(h)), _refKey(h));
    }
  });
}
