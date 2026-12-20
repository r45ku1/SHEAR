// Shared vector: crypto/vectors/qr_note_seal.json, made from crypto/qr/note_seal.js and
// crypto/qr/pay_code.js (owner rulings C-1068, C-1069) and checked there by
// crypto/qr_note_seal_vectors.test.js. The wallet makes the same delivery keys, seals the same
// bytes from the same randomness, opens only what is its own, and reads and writes the same she1.
// The sealing runs in the wallet's native library (crypto/native/qr/wallet); a test run names it
// with SHEAR_QR_WALLET_LIB.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_tag_text.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/qr_note_seal.json', 'crypto/vectors/qr_note_seal.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/qr_note_seal.json not found');
}

Uint8List _b(Object? h) {
  final s = h as String;
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final v = _vector();
  final keyRows = (v['keys'] as List).cast<Map<String, dynamic>>();
  QrDeliveryKeys keysOf(int i) => qrDeliveryKeys(_b(keyRows[i]['seed']), keyRows[i]['index'] as int);

  test('delivery keys from the seed and index are the chain library\'s', () {
    for (final k in keyRows) {
      final got = qrDeliveryKeys(_b(k['seed']), k['index'] as int);
      expect(_h(got.xSecret), k['xSecret']);
      expect(_h(got.xPublic), k['xPublic']);
      expect(_h(got.hqcPublic), k['hqcPublic']);
      expect(_h(got.hqcSecret), k['hqcSecret']);
    }
    expect(() => qrDeliveryKeys(Uint8List(31), 0), throwsA(isA<QrError>()));
  });

  test('the same note and randomness seal to the same bytes, and the owner opens them', () {
    for (final s in (v['seals'] as List).cast<Map<String, dynamic>>()) {
      final to = keysOf(s['to'] as int);
      final ct = qrSealNote(
        xPublic: to.xPublic,
        hqcPublic: to.hqcPublic,
        value: BigInt.parse(s['value'] as String),
        asset: _b(s['asset']),
        d: _b(s['d']),
        r: _b(s['r']),
        memo: _b(s['memo']),
        rand: QrSealRandom(_b(s['eph']), _b(s['m']), _b(s['salt'])),
      );
      expect(ct.length, qrDeliveryCtBytes);
      expect(_h(ct), s['ct']);
      final got = qrOpenNote(to, ct)!;
      expect(got.value.toString(), s['value']);
      expect(_h(got.asset), s['asset']);
      expect(_h(got.d), s['d']);
      expect(_h(got.r), s['r']);
      expect(_h(got.memo), s['memo']);
    }
  });

  test('a fresh seal draws its own randomness and still opens', () {
    final to = keysOf(0);
    final a = qrSealNote(xPublic: to.xPublic, hqcPublic: to.hqcPublic, value: BigInt.from(7), asset: qrSheAsset, d: Uint8List(48), r: Uint8List(32));
    final b = qrSealNote(xPublic: to.xPublic, hqcPublic: to.hqcPublic, value: BigInt.from(7), asset: qrSheAsset, d: Uint8List(48), r: Uint8List(32));
    expect(_h(a.sublist(0, 32)) == _h(b.sublist(0, 32)), isFalse);
    expect(qrOpenNote(to, a)!.value, BigInt.from(7));
    expect(qrOpenNote(to, b)!.value, BigInt.from(7));
    expect(
      () => qrSealNote(xPublic: to.xPublic, hqcPublic: to.hqcPublic, value: BigInt.one, asset: qrSheAsset, d: Uint8List(48), r: Uint8List(32), memo: Uint8List(256)),
      throwsA(isA<QrError>()),
    );
  });

  test('another wallet or index, a changed byte, a bent memo slot or a wrong length opens nothing', () {
    final seals = (v['seals'] as List).cast<Map<String, dynamic>>();
    for (final s in seals) {
      final ct = _b(s['ct']);
      for (final i in (v['strangers'] as List).cast<int>()) {
        expect(qrOpenNote(keysOf(i), ct), isNull);
      }
      for (final at in [0, 100, 32 + 4433 + 3, 32 + 4433 + 200, ct.length - 1]) {
        final bad = Uint8List.fromList(ct)..[at] ^= 1;
        expect(qrOpenNote(keysOf(0), bad), isNull, reason: 'byte $at');
      }
      expect(qrOpenNote(keysOf(0), ct.sublist(1)), isNull);
    }
    for (final ct in (v['bent'] as List)) {
      expect(qrOpenNote(keysOf(0), _b(ct)), isNull);
    }
  });

  test('she1: the same text, QR form and fingerprint; it decodes to its parts', () {
    for (final c in (v['codes'] as List).cast<Map<String, dynamic>>()) {
      final k = qrDeliveryKeys(_b(c['seed']), 0);
      final text = qrEncodePayCode(QrPayCode(addr: _b(c['addr']), d: _b(c['d']), xPublic: k.xPublic, hqcPublic: k.hqcPublic));
      expect(text, c['text']);
      expect(text.length, 3802);
      expect(qrPayCodeQrText(text), c['qr']);
      expect(qrPayCodeFingerprint(text), c['fingerprint']);
      expect(qrPayCodeFingerprint(c['qr'] as String), c['fingerprint']);
      final back = qrDecodePayCode(c['qr'] as String);
      expect(_h(back.addr), c['addr']);
      expect(_h(back.d), c['d']);
      expect(_h(back.hqcPublic), _h(k.hqcPublic));
    }
  });

  test('she1: any one changed character, another prefix, mixed case or a cut code is refused', () {
    const charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
    final text = ((v['codes'] as List).first as Map<String, dynamic>)['text'] as String;
    for (var i = 4; i < text.length; i++) {
      final other = charset[(charset.indexOf(text[i]) + 1 + (i % 31)) % 32];
      final bad = text.substring(0, i) + other + text.substring(i + 1);
      expect(() => qrDecodePayCode(bad), throwsA(isA<QrError>()), reason: 'place $i');
    }
    expect(() => qrDecodePayCode('shear1${text.substring(4)}'), throwsA(isA<QrError>()));
    expect(() => qrDecodePayCode('ssa1${text.substring(4)}'), throwsA(isA<QrError>()));
    expect(() => qrDecodePayCode(text.substring(0, 100) + text.substring(100).toUpperCase()), throwsA(isA<QrError>()));
    expect(() => qrDecodePayCode(text.substring(0, text.length - 1)), throwsA(isA<QrError>()));
    expect(qrDecodePayCode('  $text\n').d.length, 48);
  });

  test('shc1 claim tags: the same text from the same wallet; a mistyped one is refused (R172)', () {
    const charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
    for (final c in (v['claimTags'] as List).cast<Map<String, dynamic>>()) {
      final keys = QrWalletKeys.fromSeed(_b(c['seed']));
      final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk, c['index'] as int));
      expect(_h(tag), c['tag']);
      final text = qrEncodeClaimTag(tag);
      expect(text, c['text']);
      expect(text.length, 87);
      expect(_h(qrDecodeClaimTag((c['text'] as String).toUpperCase())), c['tag']);
      for (var i = 4; i < text.length; i++) {
        final bad = text.substring(0, i) + charset[(charset.indexOf(text[i]) + 1 + (i % 31)) % 32] + text.substring(i + 1);
        expect(() => qrDecodeClaimTag(bad), throwsA(isA<QrError>()), reason: 'place $i');
      }
      expect(() => qrDecodeClaimTag('she1${text.substring(4)}'), throwsA(isA<QrError>()));
    }
    expect(() => qrEncodeClaimTag(Uint8List(48)), throwsA(isA<QrError>()));
  });
}
