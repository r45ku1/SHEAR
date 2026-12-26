// Private codes (owner rulings PL-5 C, PL-8 C; the Closure "Private codes" part): up to 8 she1
// codes a wallet makes on purpose, each with its own delivery key pair and its own address, and
// which delivery keys the wallet tries on the notes of each block.
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

import 'support/qr_old_wallet_file.dart';

Uint8List _seed(int b) => Uint8List.fromList(List<int>.generate(32, (i) => (b + 13 * i) & 0xff));

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Matcher _refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final keys = QrWalletKeys.fromSeed(_seed(0x31));
  final other = QrWalletKeys.fromSeed(_seed(0x95));

  // What a wallet holds does not depend on what one device remembers of its codes (a backup
  // saved before a code was made, a second device of the same seed): every key is tried.
  test('a wallet tries its main key and all 8 private code keys from its birth, whether a code was made here or not', () {
    final codes = QrPrivateCodes.fresh(birth: 10);
    expect(codes.scanSlots(9), isEmpty, reason: 'no note of the wallet is older than its birth');
    expect(codes.scanSlots(10), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    expect(codes.scanSlots(5000), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    expect(codes.wanted, {1, 2, 3, 4, 5, 6, 7, 8});
    final one = codes.make(keys, height: 120);
    expect(one.slot, 1);
    expect(one.fromHeight, 10, reason: 'its key is tried from the birth, not from the block it was made in');
    expect(codes.scanSlots(119), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    final two = codes.make(keys, height: 300);
    expect(two.slot, 2);
    expect(codes.list(keys).map((c) => '${c.slot}@${c.fromHeight}'), ['1@10', '2@10']);
    expect(codes.scanSlots(10), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
  }, skip: skip);

  test('no more than 8, and each one is a code of its own: no key or address shared', () {
    final codes = QrPrivateCodes.fresh(birth: 0);
    final made = [for (var i = 0; i < qrPrivateCodeSlots; i++) codes.make(keys, height: 50 + i)];
    expect(made.map((c) => c.slot), [1, 2, 3, 4, 5, 6, 7, 8]);
    expect(() => codes.make(keys, height: 99), _refused('qr_private_codes_full'));
    final main = qrMainPayCode(keys, addressIndex: 0);
    final all = [main, ...made.map((c) => c.code)];
    for (final part in <Uint8List Function(QrPayCode)>[(c) => c.xPublic, (c) => c.hqcPublic, (c) => c.addr, (c) => c.d]) {
      expect(all.map((c) => _h(part(c))).toSet().length, all.length);
    }
    // Its keys are slot k's delivery keys, and its address is this wallet's.
    for (final c in made) {
      final k = qrDeliveryKeys(keys.seed, c.slot);
      expect(_h(c.code.xPublic), _h(k.xPublic));
      expect(_h(c.code.hqcPublic), _h(k.hqcPublic));
      expect(_h(c.code.addr), _h(qrOwnerTag(keys.nk, c.code.d)));
      expect(c.text, qrEncodePayCode(c.code));
      expect(c.fingerprint, qrPayCodeFingerprint(c.text));
      k.wipe();
    }
  }, skip: skip);

  test('a restored wallet tries all 9 keys from its birth', () {
    final codes = QrPrivateCodes.restored(birth: 40);
    expect(codes.isRestored, isTrue);
    expect(codes.wanted, {1, 2, 3, 4, 5, 6, 7, 8});
    expect(codes.scanSlots(39), isEmpty);
    expect(codes.scanSlots(40), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    expect(codes.scanSlots(9000), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
  }, skip: skip);

  // Owner, 25 Dec 2026: the tick "I never made a private code" is gone. A record that has it is
  // read as one without it.
  test('a record with an earlier wallet\'s tick reads as one without it: every key is tried, and the tick is not written again', () {
    // Restored (1) and ticked (2), born at 33, no code named.
    const body = [0x51, 0x50, 0x43, 0x31, 33, 0, 0, 0, 0, 0, 0, 0, 3, 0];
    final codes = QrPrivateCodes.decode(Uint8List.fromList([...body, ...c.sha384.convert(body).bytes.sublist(0, 16)]));
    expect(codes.birth, 33);
    expect(codes.isRestored, isTrue);
    expect(codes.wanted, {1, 2, 3, 4, 5, 6, 7, 8});
    expect(codes.scanSlots(33), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    expect(codes.list(keys), isEmpty);
    final written = codes.encode();
    expect(written[12], 1, reason: 'restored, and no tick');
    expect(written, QrPrivateCodes.restored(birth: 33).encode());
    expect(QrPrivateCodes.decode(written).scanSlots(33), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    // The tick in the record of a wallet made here did nothing before, and does nothing now.
    final fresh = QrPrivateCodes.decode(testTickedCodes(QrPrivateCodes.fresh(birth: 33).encode()));
    expect(fresh.wanted, {1, 2, 3, 4, 5, 6, 7, 8});
    expect(fresh.encode()[12], 0);
  }, skip: skip);

  test('a code a note was found for is listed as made, once, and Create gives the next free one', () {
    final codes = QrPrivateCodes.restored(birth: 7);
    expect(codes.list(keys), isEmpty);
    expect(codes.found(1), isTrue);
    expect(codes.list(keys).map((c) => '${c.slot}@${c.fromHeight}'), ['1@7']);
    expect(codes.list(keys).single.text, qrEncodePayCode(qrPrivatePayCode(keys, 1)));
    expect(codes.found(1), isFalse, reason: 'listed already');
    for (final k in [0, -1, 9, 100]) {
      expect(codes.found(k), isFalse, reason: 'slot $k is no private code');
    }
    expect(codes.list(keys).length, 1);
    expect(codes.found(3), isTrue);
    expect(codes.make(keys, height: 50).slot, 2, reason: 'the next free slot');
    expect(codes.make(keys, height: 50).slot, 4, reason: 'over the one found');
    expect(codes.found(4), isFalse, reason: 'made here');
    final back = QrPrivateCodes.decode(codes.encode());
    expect(back.list(keys).map((c) => '${c.slot}@${c.fromHeight}'), ['1@7', '2@7', '3@7', '4@7'], reason: 'the wallet file keeps them');
    expect(back.wanted, {1, 2, 3, 4, 5, 6, 7, 8}, reason: 'what is listed does not change what is tried');
  }, skip: skip);

  test('entering a code: this wallet\'s private code is taken and tried from the wallet\'s birth', () {
    final before = QrPrivateCodes.fresh(birth: 0);
    before.make(keys, height: 70);
    final two = before.make(keys, height: 80);
    final restored = QrPrivateCodes.restored(birth: 5);
    final entered = restored.enter(keys, two.text.toUpperCase());
    expect(entered.slot, 2);
    expect(entered.fromHeight, 5);
    expect(restored.scanSlots(5), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    // The same code twice is one entry.
    expect(restored.enter(keys, two.text).slot, 2);
    expect(restored.list(keys).length, 1);
    // Making a slot again after a restore gives the same code as before, never another one.
    final again = restored.make(keys, height: 400);
    expect(again.slot, 1);
    expect(again.text, before.list(keys).first.text);
    expect(again.fromHeight, 5, reason: 'tried from the birth, not from block 400');
    expect(restored.list(keys).map((c) => c.slot), [1, 2]);
    expect(restored.scanSlots(5), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
  }, skip: skip);

  test('a record of an earlier wallet may name a later block for a code: from here on it names the birth', () {
    // The record of v11.3.0: slot 1 made at block 500 on a wallet born at 33 (restored, ticked).
    final old = QrPrivateCodes.decode(Uint8List.fromList([
      0x51, 0x50, 0x43, 0x31, 33, 0, 0, 0, 0, 0, 0, 0, 3, 1, 1, 0xf4, 0x01, 0, 0, 0, 0, 0, 0, //
      ...c.sha384.convert([0x51, 0x50, 0x43, 0x31, 33, 0, 0, 0, 0, 0, 0, 0, 3, 1, 1, 0xf4, 0x01, 0, 0, 0, 0, 0, 0]).bytes.sublist(0, 16),
    ]));
    expect(old.wanted, {1, 2, 3, 4, 5, 6, 7, 8});
    expect(old.scanSlots(33), [0, 1, 2, 3, 4, 5, 6, 7, 8], reason: 'tried from the birth');
    expect(old.list(keys).single.fromHeight, 33);
    old.fromBirth();
    final back = QrPrivateCodes.decode(old.encode());
    expect(back.list(keys).map((c) => '${c.slot}@${c.fromHeight}'), ['1@33']);
  }, skip: skip);

  test('entering refuses the main code, another wallet\'s code, a changed address and junk', () {
    final codes = QrPrivateCodes.restored(birth: 0);
    expect(() => codes.enter(keys, qrEncodePayCode(qrMainPayCode(keys, addressIndex: 0))), _refused('qr_private_code_main'));
    expect(() => codes.enter(keys, qrEncodePayCode(qrMainPayCode(keys, addressIndex: 7))), _refused('qr_private_code_main'));
    final theirs = QrPrivateCodes.fresh(birth: 0).make(other, height: 1);
    expect(() => codes.enter(keys, theirs.text), _refused('qr_private_code_not_ours'));
    // Slot 1's keys with an address of another wallet: not this wallet's code.
    final mine = QrPrivateCodes.fresh(birth: 0).make(keys, height: 1).code;
    final foreign = other.address(3);
    final mixed = QrPayCode(addr: foreign.addr, d: foreign.d, xPublic: mine.xPublic, hqcPublic: mine.hqcPublic);
    expect(() => codes.enter(keys, qrEncodePayCode(mixed)), _refused('qr_private_code_not_ours'));
    // Slot 1's keys with another address of this wallet: not the code the wallet made.
    final own = keys.address(9);
    final moved = QrPayCode(addr: own.addr, d: own.d, xPublic: mine.xPublic, hqcPublic: mine.hqcPublic);
    expect(() => codes.enter(keys, qrEncodePayCode(moved)), _refused('qr_private_code_not_ours'));
    expect(() => codes.enter(keys, 'she1qqqq'), throwsA(isA<QrError>()));
    expect(codes.list(keys), isEmpty);
  }, skip: skip);

  test('the wallet file keeps the codes, the birth and that it was restored, and refuses a changed record', () {
    final codes = QrPrivateCodes.restored(birth: 33);
    codes.make(keys, height: 500);
    codes.enter(keys, QrPrivateCodes.fresh(birth: 0).make(keys, height: 1).text);
    final bytes = codes.encode();
    final back = QrPrivateCodes.decode(bytes);
    expect(back.birth, 33);
    expect(back.isRestored, isTrue);
    expect(back.scanSlots(600), codes.scanSlots(600));
    expect(back.list(keys).map((c) => '${c.slot}@${c.fromHeight}'), codes.list(keys).map((c) => '${c.slot}@${c.fromHeight}'));
    final fresh = QrPrivateCodes.decode(QrPrivateCodes.fresh(birth: 2).encode());
    expect(fresh.scanSlots(2), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    expect(fresh.isRestored, isFalse);
    for (var i = 0; i < bytes.length; i++) {
      final bent = Uint8List.fromList(bytes)..[i] ^= 1;
      expect(() => QrPrivateCodes.decode(bent), throwsA(isA<QrError>()), reason: 'byte $i');
    }
    expect(() => QrPrivateCodes.decode(bytes.sublist(0, bytes.length - 1)), throwsA(isA<QrError>()));
  }, skip: skip);
}
