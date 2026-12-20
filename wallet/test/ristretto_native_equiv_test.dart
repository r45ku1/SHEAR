// noteOpen (25 Nov): the own-note open takes its point checks from libsodium
// (canonical encoding, hash-to-group) instead of the Dart big-integer field.
// Nothing may classify differently: every input gets the verdict and the
// bytes the Dart code gives. Vectors: RFC 9496 appendix A (A.2 invalid
// encodings, A.3 hash-to-group from 64-byte uniform strings, the generator
// encoding), as the ristretto255 Dart package's own tests carry them, plus
// random, identity, non-canonical and wrong-length inputs.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha512;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

Uint8List _hex(String h) => Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
String _str(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// RFC 9496 A.2: encodings every decoder must refuse.
const _rfcInvalid = <String>[
  '00ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
  'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  'f3ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  'edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  '0100000000000000000000000000000000000000000000000000000000000000',
  '01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  'ed57ffd8c914fb201471d1c3d245ce3c746fcbe63a3679d51b6a516ebebe0e20',
  'c34c4e1826e5d403b78e246e88aa051c36ccf0aafebffe137d148a2bf9104562',
  'c940e5a4404157cfb1628b108db051a8d439e1a421394ec4ebccb9ec92a8ac78',
  '47cfc5497c53dc8e61c91d17fd626ffb1c49e2bca94eed052281b510b1117a24',
  'f1c6165d33367351b0da8f6e4511010c68174a03b6581212c71c0e1d026c3c72',
  '87260f7a2f12495118360f02c26a470f450dadf34a413d21042b43b9d93e1309',
  '26948d35ca62e643e26a83177332e6b6afeb9d08e4268b650f1f5bbd8d81d371',
  '4eac077a713c57b4f4397629a4145982c661f48044dd3f96427d40b147d9742f',
  'de6a7b00deadc788eb6b6c8d20c0ae96c2f2019078fa604fee5b87d6e989ad7b',
  'bcab477be20861e01e4a0e295284146a510150d9817763caf1a6f4b422d67042',
  '2a292df7e32cababbd9de088d1d1abec9fc0440f637ed2fba145094dc14bea08',
  'f4a9e534fc0d216c44b218fa0c42d99635a0127ee2e53c712f70609649fdff22',
  '8268436f8c4126196cf64b3c7ddbda90746a378625f9813dd9b8457077256731',
  '2810e5cbc2cc4d4eece54f61c6f69758e289aa7ab440b3cbeaa21995c2f4232b',
  '3eb858e78f5a7254d8c9731174a94f76755fd3941c0ac93735c07ba14579630e',
  'a45fdc55c76448c049a1ab33f17023edfb2be3581e9c7aade8a6125215e04220',
  'd483fe813c6ba647ebbfd3ec41adca1c6130c2beeee9d9bf065c8d151c5f396e',
  '8a2e1d30050198c65a54483123960ccc38aef6848e1ec8f5f780e8523769ba32',
  '32888462f8b486c68ad7dd9610be5192bbeaf3b443951ac1a8118419d9fa097b',
  '227142501b9d4355ccba290404bde41575b037693cef1f438c47f8fbf35d1165',
  '5c37cc491da847cfeb9281d407efc41e15144c876e0170b499a96a22ed31e01e',
  '445425117cb8c90edcbc7c1cc0e74f747f2c1efa5630a967c64f287792a48a4b',
  'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
];

/// RFC 9496 A.3: SHA-512 of each label, mapped to the group.
const _rfcHashLabels = <String>[
  'Ristretto is traditionally a short shot of espresso coffee',
  'made with the normal amount of ground coffee but extracted with',
  'about half the amount of water in the same amount of time',
  'by using a finer grind.',
  'This produces a concentrated shot of coffee per volume.',
  'Just pulling a normal shot short will produce a weaker shot',
  'and is not a Ristretto as some believe.',
];
const _rfcHashElements = <String>[
  '3066f82a1a747d45120d1740f14358531a8f04bbffe6a819f86dfe50f44a0a46',
  'f26e5b6f7d362d2d2a94c5d0e7602cb4773c95a2e5c31a64f133189fa76ed61b',
  '006ccd2a9e6867e6a2c5cea83d3302cc9de128dd2a9a57dd8ee7b9d7ffe02826',
  'f8f0c87cf237953c5890aec3998169005dae3eca1fbb04548c635953c817f92a',
  'ae81e7dedf20a497e10c304a765c1767a42d6e06029758d2d7e8ef7cc4c41179',
  'e2705652ff9f5e44d3e841bf1c251cf7dddb77d140870d1ab2ed64f1a9ce8628',
  '80bd07262511cdde4863f8a7434cef696750681cb9510eea557088f76d9e5065',
];
const _rfcGenerator = 'e2f2ae0a6abc4e71a884a961c500515f58e30b6aa582dd8db6a65945e08d2d76';

/// The Dart decode's verdict: a canonical encoding, or not.
bool _dartValid(Uint8List raw) {
  try {
    final p = Element.newElement();
    p.setCanonicalBytes(raw);
    return true;
  } catch (_) {
    return false;
  }
}

Uint8List _dartFromHash(Uint8List h64) {
  final p = Element.newElement();
  p.fromUniformBytes(h64);
  return Uint8List.fromList(p.encode());
}

void main() {
  final native = ristrettoNativeLoaded();
  final rng = Random(9496);
  Uint8List rand(int n) => Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)));

  // Every input the classification cases try: RFC 9496 invalid encodings,
  // the generator and its multiples (canonical encodings), the identity,
  // random strings, valid points with the sign bit or a field overflow
  // forced (non-canonical), and wrong lengths.
  final inputs = <Uint8List>[
    for (final h in _rfcInvalid) _hex(h),
    _hex(_rfcGenerator),
    Uint8List(32),
    for (var k = 1; k <= 16; k++) mulGBytes(scalarBytes(hashToScalar([Uint8List.fromList([k])]))),
    for (var i = 0; i < 1500; i++) rand(32),
  ];
  for (var i = 0; i < 200; i++) {
    final p = mulGBytes(scalarBytes(hashToScalar([rand(32)])));
    inputs.add(p);
    inputs.add(Uint8List.fromList(p)..[31] |= 0x80);
    inputs.add(Uint8List.fromList(p)..[0] ^= 1);
    final big = BigInt.parse(_str(Uint8List.fromList(p.reversed.toList())), radix: 16) +
        (BigInt.two.pow(255) - BigInt.from(19));
    if (big < BigInt.two.pow(256)) {
      final le = Uint8List(32);
      var v = big;
      for (var j = 0; j < 32; j++) {
        le[j] = (v & BigInt.from(0xff)).toInt();
        v >>= 8;
      }
      inputs.add(le);
    }
  }

  test('libsodium classifies every encoding as the Dart decode does (RFC 9496 A.2, multiples, identity, random, non-canonical)', () {
    if (!native) return markTestSkipped('libsodium is not loaded here');
    expect(nativeValidPoint(_hex(_rfcGenerator)), isTrue, reason: 'the RFC 9496 generator encoding');
    // libsodium's own check ignores bit 255; RFC 9496 (s < 2^255) and the
    // Dart decode refuse it: the generator with the top bit set.
    final top = _hex(_rfcGenerator)..[31] |= 0x80;
    expect(_dartValid(top), isFalse);
    expect(nativeValidPoint(top), isFalse, reason: 'a top-bit encoding is not canonical');
    expect(canonicalNonIdentityBytes(top), isFalse);
    expect(() => sharedPointBytes(top, hashToScalar([top])), throwsArgumentError);
    for (final h in _rfcInvalid) {
      expect(nativeValidPoint(_hex(h)), isFalse, reason: 'RFC 9496 A.2 refuses $h');
      expect(_dartValid(_hex(h)), isFalse, reason: 'RFC 9496 A.2 refuses $h');
    }
    var valid = 0;
    for (final raw in inputs) {
      final dart = _dartValid(raw);
      expect(nativeValidPoint(raw), dart, reason: 'the same verdict for ${_str(raw)}');
      expect(canonicalNonIdentityBytes(raw), canonicalNonIdentity(raw) != null, reason: 'the same leaf verdict for ${_str(raw)}');
      if (dart) valid++;
    }
    expect(valid, greaterThan(200), reason: 'canonical encodings are among the inputs');
    for (final raw in [Uint8List(31), Uint8List(33), Uint8List(0)]) {
      expect(canonicalNonIdentityBytes(raw), isFalse);
      expect(canonicalNonIdentity(raw), isNull);
    }
  });

  test('libsodium from_hash is the Dart hash-to-group: RFC 9496 A.3 and the leaf predicate\'s own expand_message bytes', () {
    if (!native) return markTestSkipped('libsodium is not loaded here');
    for (var i = 0; i < _rfcHashLabels.length; i++) {
      final h = Uint8List.fromList(sha512.convert(utf8.encode(_rfcHashLabels[i])).bytes);
      expect(_str(fromHashBytes(h)), _rfcHashElements[i], reason: 'RFC 9496 A.3 #$i, libsodium');
      expect(_str(_dartFromHash(h)), _rfcHashElements[i], reason: 'RFC 9496 A.3 #$i, Dart');
    }
    // The bytes the leaf predicate hashes: expand_message over admitPub.
    for (var i = 0; i < 300; i++) {
      final admitPub = i.isEven ? mulGBytes(scalarBytes(hashToScalar([rand(32)]))) : rand(32);
      final xmd = expandMessageXmd(admitPub, admitHpDst, 64);
      expect(hpBytes(admitPub), _dartFromHash(xmd), reason: 'Hp of ${_str(admitPub)}');
    }
  });

  test('the leaf predicate on bytes answers as the Dart leaf predicate, and the shared point as the Dart unwrap', () {
    final pubs = [for (final raw in inputs.take(400)) raw, for (var i = 0; i < 100; i++) mulGBytes(scalarBytes(hashToScalar([rand(32)])))];
    for (var i = 0; i < pubs.length; i++) {
      final a = pubs[i];
      final c = pubs[(i * 7 + 3) % pubs.length];
      expect(noteIsFs1LeafUncached(a, c), noteIsFs1LeafReference(a, c), reason: '${_str(a)} ${_str(c)}');
    }
    for (var i = 0; i < 150; i++) {
      final x = hashToScalar([rand(32)]);
      final rEph = i == 0 ? Uint8List(32) : inputs[(i * 13) % inputs.length];
      Object? want;
      Object? got;
      try {
        want = _str(sharedPointBytesReference(rEph, x));
      } catch (e) {
        want = 'refused';
      }
      try {
        got = _str(sharedPointBytes(rEph, x));
      } catch (e) {
        got = 'refused';
      }
      expect(got, want, reason: 'rEph ${_str(rEph)}');
    }
  });
}
