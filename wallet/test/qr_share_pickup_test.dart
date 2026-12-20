// Encrypted share pickup, the wallet's side (Owner ruling C-1174): the pickup key, a miner's
// session, and its receipts. The miner's side is written here from the contract and sealed with
// the wallet's own seal, so each check is of a whole trip: what a miner seals to the pickup key
// opens in the wallet that has that key, and in no other, and nothing changed on the way opens.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrSameBytes;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  Uint8List fill(int n, int v) => Uint8List(n)..fillRange(0, n, v);
  final seed = fill(32, 7);
  final otherSeed = fill(32, 8);
  final k = fill(32, 0x21);

  test('the mark is the contract\'s text, zero-padded to 48 bytes', () {
    expect(qrPickupMark.length, 48);
    expect(String.fromCharCodes(qrPickupMark.sublist(0, 23)), 'shear-pickup-session-v1');
    expect(qrPickupMark.sublist(23).every((b) => b == 0), isTrue);
    expect(qrPickupKeyIndex, 1347114320);
    expect(qrPickupReceiptBytes, 120);
    expect(qrPickupSessionBytes, 4873);
  });

  test('the pickup key is its own key pair: not the key of any payment code, and the same on every open', () {
    final pickup = qrPickupKeys(seed);
    final again = qrPickupKeys(seed);
    expect(pickup.index, qrPickupKeyIndex);
    expect(pickup.xPublic, again.xPublic);
    expect(pickup.hqcPublic, again.hqcPublic);
    for (final index in [0, 1, 2, 7]) {
      final pay = qrDeliveryKeys(seed, index);
      expect(qrSameBytes(pay.xPublic, pickup.xPublic), isFalse, reason: 'index $index');
      expect(qrSameBytes(pay.hqcPublic, pickup.hqcPublic), isFalse, reason: 'index $index');
    }
    expect(qrSameBytes(qrPickupKeys(otherSeed).xPublic, pickup.xPublic), isFalse);
    // A key pair of another index is not taken for the pickup key.
    expect(() => qrPickupKeyText(qrDeliveryKeys(seed, 0)), throwsA(isA<QrError>()));
  }, skip: skip);

  test('the text form: shp1, the public halves only, any changed character refused, and no payment code is one', () {
    final pickup = qrPickupKeys(seed);
    final text = qrPickupKeyText(pickup);
    expect(text.startsWith('shp1'), isTrue);
    expect(text.length, 3649);
    final back = qrDecodePickupKey(text);
    expect(back.xPublic, pickup.xPublic);
    expect(back.hqcPublic, pickup.hqcPublic);
    // No secret half is anywhere in it.
    final bytes = Uint8List.fromList([...back.xPublic, ...back.hqcPublic]);
    bool has(Uint8List hay, Uint8List needle) {
      for (var i = 0; i + needle.length <= hay.length; i++) {
        if (qrSameBytes(Uint8List.sublistView(hay, i, i + needle.length), needle)) return true;
      }
      return false;
    }

    expect(has(bytes, pickup.xSecret), isFalse);
    // An HQC-1 secret key is its public key followed by 80 secret bytes: none of those is in the text.
    expect(pickup.hqcSecret.sublist(0, 2241), pickup.hqcPublic);
    for (var at = 2241; at + 16 <= pickup.hqcSecret.length; at += 16) {
      expect(has(bytes, Uint8List.sublistView(pickup.hqcSecret, at, at + 16)), isFalse, reason: 'secret bytes at $at');
    }
    expect(has(bytes, seed), isFalse);

    final at = text.length ~/ 2;
    final changed = text.replaceRange(at, at + 1, text[at] == 'q' ? 'p' : 'q');
    expect(() => qrDecodePickupKey(changed), throwsA(isA<QrError>()));
    expect(() => qrDecodePickupKey(text.substring(0, text.length - 1)), throwsA(isA<QrError>()));
    expect(() => qrDecodePickupKey('she1${text.substring(4)}'), throwsA(isA<QrError>()));
    // A payment code is not a pickup key, and a pickup key is not a payment code.
    final keys = QrWalletKeys.fromSeed(seed);
    final a = keys.address(0);
    final d0 = qrDeliveryKeys(seed, 0);
    final payCode = qrEncodePayCode(QrPayCode(addr: a.addr, d: a.d, xPublic: d0.xPublic, hqcPublic: d0.hqcPublic));
    expect(() => qrDecodePickupKey(payCode), throwsA(isA<QrError>()));
    expect(() => qrDecodePayCode(text), throwsA(isA<QrError>()));
  }, skip: skip);

  test('a session sealed to the pickup key opens to its key in that wallet, and in no other', () {
    final pickup = qrPickupKeys(seed);
    final header = qrPickupSealSession(xPublic: pickup.xPublic, hqcPublic: pickup.hqcPublic, sessionKey: k);
    expect(header.length, qrPickupSessionBytes);
    expect(qrPickupSid(header), header.sublist(0, 16));
    expect(qrPickupSessionKey(pickup, header), k);
    expect(qrPickupSessionKey(qrPickupKeys(otherSeed), header), isNull);
    // The wallet's payment keys do not open it, and are not asked to.
    expect(qrPickupSessionKey(qrDeliveryKeys(seed, 0), header), isNull);
    // A header changed anywhere does not open.
    for (final at in [0, 15, 16, 2000, qrPickupSessionBytes - 1]) {
      final bad = Uint8List.fromList(header)..[at] ^= 1;
      expect(qrPickupSessionKey(pickup, bad), isNull, reason: 'byte $at');
    }
    expect(qrPickupSessionKey(pickup, Uint8List.fromList(header.sublist(1))), isNull);
  }, skip: skip);

  test('a note to the pickup key that is not a session is not taken for one', () {
    final pickup = qrPickupKeys(seed);
    Uint8List note({BigInt? value, Uint8List? asset, Uint8List? d, Uint8List? memo}) => qrSealNote(
          xPublic: pickup.xPublic,
          hqcPublic: pickup.hqcPublic,
          value: value ?? BigInt.zero,
          asset: asset ?? qrPickupMark,
          d: d ?? Uint8List(48),
          r: k,
          memo: memo,
        );
    expect(qrPickupSessionKey(pickup, note()), k, reason: 'the one form');
    expect(qrPickupSessionKey(pickup, note(value: BigInt.one)), isNull, reason: 'a value');
    expect(qrPickupSessionKey(pickup, note(asset: qrSheAsset)), isNull, reason: 'the SHE asset: a coin, not a session');
    expect(qrPickupSessionKey(pickup, note(asset: Uint8List.fromList(qrPickupMark)..[47] = 1)), isNull, reason: 'another mark');
    expect(qrPickupSessionKey(pickup, note(d: Uint8List(48)..[0] = 1)), isNull, reason: 'a diversifier');
    expect(qrPickupSessionKey(pickup, note(memo: Uint8List.fromList([1]))), isNull, reason: 'a memo');
  }, skip: skip);

  test('a receipt opens to its share under its session\'s key, and nothing changed opens', () async {
    final sid = fill(16, 0x5a);
    final secret = fill(32, 9);
    final tag = qrClaimKeyTag(qrClaimKeySecret(QrWalletKeys.fromSeed(seed).sk));
    final commitment = qrShareCommit(tag, secret);
    final receipt = await qrPickupSealReceipt(sessionKey: k, sid: sid, seq: 258, secret: secret, commitment: commitment);
    expect(receipt.length, qrPickupReceiptBytes);
    expect(receipt.sublist(0, 16), sid);
    expect(receipt.sublist(16, 24), [2, 1, 0, 0, 0, 0, 0, 0], reason: 'the number, little-endian');
    // Neither the secret nor the commitment is readable in it.
    expect(qrSameBytes(Uint8List.sublistView(receipt, 24, 56), secret), isFalse);
    expect(qrSameBytes(Uint8List.sublistView(receipt, 56, 104), commitment), isFalse);

    final got = await qrPickupOpenReceipt(k, sid, receipt);
    expect(got, isNotNull);
    expect(got!.secret, secret);
    expect(got.commitment, commitment);
    expect(qrShareCommit(tag, got.secret), got.commitment, reason: 'it is this wallet\'s share');

    // Another key, another session id, any changed byte (the id, the number, the body, the tag).
    expect(await qrPickupOpenReceipt(fill(32, 0x22), sid, receipt), isNull);
    expect(await qrPickupOpenReceipt(k, fill(16, 0x5b), receipt), isNull);
    for (final at in [0, 15, 16, 23, 24, 60, 103, 104, 119]) {
      final bad = Uint8List.fromList(receipt)..[at] ^= 1;
      expect(await qrPickupOpenReceipt(k, at < 16 ? Uint8List.fromList(bad.sublist(0, 16)) : sid, bad), isNull, reason: 'byte $at');
    }
    expect(await qrPickupOpenReceipt(k, sid, Uint8List.fromList(receipt.sublist(0, 119))), isNull);
    expect(await qrPickupOpenReceipt(k, sid, Uint8List.fromList([...receipt, 0])), isNull);
    // The same share under the next number is another ciphertext.
    final next = await qrPickupSealReceipt(sessionKey: k, sid: sid, seq: 259, secret: secret, commitment: commitment);
    expect(qrSameBytes(Uint8List.sublistView(next, 24), Uint8List.sublistView(receipt, 24)), isFalse);
  }, skip: skip);

  // The known answers the miner and pool side made (crypto/qr/share_pickup.js, by
  // crypto/vectors/qr_share_pickup.mjs): the wallet makes and opens the same bytes.
  test('the shared known answers: the same key, header and receipts, byte for byte', () async {
    final v = jsonDecode(File('../crypto/vectors/qr_share_pickup.json').readAsStringSync()) as Map<String, dynamic>;
    final vSeed = qrHexBytes(v['seed'] as String);
    expect(v['index'], qrPickupKeyIndex);
    expect(qrHexBytes(v['mark'] as String), qrPickupMark);
    final keys = qrPickupKeys(vSeed);
    expect(qrHexOf(keys.xPublic), v['xPublic']);
    expect(qrHexOf(keys.hqcPublic), v['hqcPublic']);
    expect(qrPickupKeyText(keys), v['pickupKey']);
    final decoded = qrDecodePickupKey(v['pickupKey'] as String);
    expect(decoded.xPublic, keys.xPublic);
    expect(decoded.hqcPublic, keys.hqcPublic);

    final rand = (v['rand'] as Map).cast<String, dynamic>();
    final key = qrHexBytes(rand['key'] as String);
    final header = qrHexBytes(v['header'] as String);
    expect(header.length, qrPickupSessionBytes);
    final sealed = qrPickupSealSession(
      xPublic: keys.xPublic,
      hqcPublic: keys.hqcPublic,
      sessionKey: key,
      rand: QrSealRandom(qrHexBytes(rand['eph'] as String), qrHexBytes(rand['m'] as String), qrHexBytes(rand['salt'] as String)),
    );
    expect(qrHexOf(sealed), v['header'], reason: 'the header the miner seals');
    final sid = qrPickupSid(header);
    expect(qrHexOf(sid), v['sid']);
    expect(qrPickupSessionKey(keys, header), key, reason: 'the wallet opens the miner\'s header to the session key');

    final tag = qrHexBytes(v['claimTag'] as String);
    final receipts = (v['receipts'] as List).cast<Map<String, dynamic>>();
    expect(receipts.length, 3);
    final seqs = <int>[];
    for (final r in receipts) {
      final seq = r['seq'] is String ? int.parse(r['seq'] as String) : r['seq'] as int;
      seqs.add(seq);
      final secret = qrHexBytes(r['s'] as String), commitment = qrHexBytes(r['commitment'] as String);
      final receipt = qrHexBytes(r['receipt'] as String);
      expect(qrHexOf(await qrPickupSealReceipt(sessionKey: key, sid: sid, seq: seq, secret: secret, commitment: commitment)), r['receipt'], reason: 'receipt $seq');
      final got = await qrPickupOpenReceipt(key, sid, receipt);
      expect(got, isNotNull, reason: 'receipt $seq opens');
      expect(got!.secret, secret);
      expect(got.commitment, commitment);
      expect(qrShareCommit(tag, got.secret), got.commitment, reason: 'the share is of the vector\'s claim tag');
    }
    expect(seqs, [0, 1, 4294967301], reason: 'a number past 32 bits is in the answers');
  }, skip: skip);
}
