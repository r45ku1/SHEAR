// Private codes (owner rulings PL-5 C and PL-8 C; the Closure "Private codes" part). A wallet's
// main she1 codes carry delivery key slot 0. It may make up to 8 private codes on purpose; slot k
// (1 to 8) has its own X25519 and HQC key pair (qrDeliveryKeys(seed, k)) and its own address
// (index qrPrivateCodeAddressBase + k), so no private code can be matched to the main code or to
// another. Each is fixed by the seed: making slot k again gives the same code, and entering a code
// is recognising one of the wallet's own eight.
//
// Every key the wallet holds is tried on every note of a block (only the wallet holds them), so
// each one costs restore time. Which keys are tried at a height:
//   - slot 0 always;
//   - a slot made here, from the block it was made in;
//   - a slot entered in Closure, from the wallet's birth (when it was made is not known);
//   - after a seed-only restore, every other slot from the wallet's birth too, unless the user
//     says "I never made a private code" (neverMade): a wrong tick hides coins until it is
//     unticked or the code is entered, and never loses them.
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;

import 'qr_keys.dart';
import 'qr_note_seal.dart';
import 'qr_pay_code.dart';
import 'qr_suite.dart';

const int qrPrivateCodeSlots = 8;

/// Address indexes 2^31 + k are slot k's; a wallet's other addresses count up from 0.
const int qrPrivateCodeAddressBase = 0x80000000;

/// A main she1 code: delivery slot 0 with one of the wallet's addresses.
QrPayCode qrMainPayCode(QrWalletKeys keys, {required int addressIndex}) {
  if (addressIndex < 0 || addressIndex >= qrPrivateCodeAddressBase) throw QrError('qr_private_code_index');
  return _code(keys, 0, keys.address(addressIndex));
}

/// Slot k's private code (1 to 8).
QrPayCode qrPrivatePayCode(QrWalletKeys keys, int slot) {
  if (slot < 1 || slot > qrPrivateCodeSlots) throw QrError('qr_private_code_slot');
  return _code(keys, slot, keys.address(qrPrivateCodeAddressBase + slot));
}

QrPayCode _code(QrWalletKeys keys, int slot, QrAddress a) {
  final k = qrDeliveryKeys(keys.seed, slot);
  try {
    return QrPayCode(addr: a.addr, d: a.d, xPublic: Uint8List.fromList(k.xPublic), hqcPublic: Uint8List.fromList(k.hqcPublic));
  } finally {
    k.wipe();
  }
}

class QrPrivateCode {
  QrPrivateCode._(this.slot, this.fromHeight, this.code) : text = qrEncodePayCode(code) {
    fingerprint = qrPayCodeFingerprint(text);
  }
  final int slot;

  /// The first block its key is tried on.
  final int fromHeight;
  final QrPayCode code;
  final String text;
  late final String fingerprint;
}

class QrPrivateCodes {
  QrPrivateCodes._(this.birth, this._restored, this._neverMade, Map<int, int> from) : _from = Map.of(from);

  /// A wallet made here: it knows every code it makes.
  factory QrPrivateCodes.fresh({required int birth}) => QrPrivateCodes._(_height(birth), false, false, const {});

  /// A wallet restored from its seed alone: it does not know which codes were made.
  factory QrPrivateCodes.restored({required int birth}) => QrPrivateCodes._(_height(birth), true, false, const {});

  /// The same record for another chain of the same wallet (its network started again): the
  /// codes are the seed's, so the made ones stay made, each tried from the wallet's first block.
  QrPrivateCodes onNewChain() => QrPrivateCodes._(birth, _restored, _neverMade, {for (final k in _from.keys) k: birth});

  /// The wallet's first block: no note of it is older.
  final int birth;
  final bool _restored;
  bool _neverMade;

  /// Slot -> the first block its key is tried on, for the slots made or entered.
  final Map<int, int> _from;

  /// Restored from the seed alone: the restore tick applies.
  bool get isRestored => _restored;

  /// The restore tick, "I never made a private code" (PL-8 C). A wallet made here knows its
  /// codes and reads it as true.
  bool get neverMade => !_restored || _neverMade;
  set neverMade(bool v) => _neverMade = v;

  /// The delivery key slots tried on the notes of the block at `height`, in order.
  List<int> scanSlots(int height) {
    if (height < birth) return const [];
    return [
      0,
      for (var k = 1; k <= qrPrivateCodeSlots; k++)
        if (_from.containsKey(k) ? _from[k]! <= height : !neverMade) k,
    ];
  }

  /// Make the next free slot's code, tried from `height` (the tip it was made at).
  QrPrivateCode make(QrWalletKeys keys, {required int height}) {
    _height(height);
    for (var k = 1; k <= qrPrivateCodeSlots; k++) {
      if (_from.containsKey(k)) continue;
      // Not tried before the block it was made in, nor before the wallet's birth.
      _from[k] = height < birth ? birth : height;
      return QrPrivateCode._(k, _from[k]!, qrPrivatePayCode(keys, k));
    }
    throw QrError('qr_private_codes_full');
  }

  /// Enter a private code this wallet made before (pasted or scanned): it is tried from the
  /// wallet's birth. The main code, or a code that is not one of this wallet's eight, is refused.
  QrPrivateCode enter(QrWalletKeys keys, String text) {
    final got = qrDecodePayCode(text);
    final main = qrDeliveryKeys(keys.seed, 0);
    try {
      if (_same(got.xPublic, main.xPublic) || _same(got.hqcPublic, main.hqcPublic)) throw QrError('qr_private_code_main');
    } finally {
      main.wipe();
    }
    for (var k = 1; k <= qrPrivateCodeSlots; k++) {
      final want = qrPrivatePayCode(keys, k);
      if (_same(got.xPublic, want.xPublic) && _same(got.hqcPublic, want.hqcPublic) && _same(got.addr, want.addr) && _same(got.d, want.d)) {
        final from = _from[k] == null ? birth : (_from[k]! < birth ? _from[k]! : birth);
        _from[k] = from;
        return QrPrivateCode._(k, from, want);
      }
    }
    throw QrError('qr_private_code_not_ours');
  }

  /// The codes made or entered, by slot.
  List<QrPrivateCode> list(QrWalletKeys keys) =>
      [for (final k in (_from.keys.toList()..sort())) QrPrivateCode._(k, _from[k]!, qrPrivatePayCode(keys, k))];

  // The wallet-file record: "QPC1", birth u64, flags u8 (1 restored, 2 never made), count u8, then
  // (slot u8, from u64) by slot, then the first 16 bytes of SHA-384 over all before.
  static const List<int> _magic = [0x51, 0x50, 0x43, 0x31];

  Uint8List encode() {
    final slots = _from.keys.toList()..sort();
    final b = BytesBuilder()
      ..add(_magic)
      ..add(_u64(birth))
      ..addByte((_restored ? 1 : 0) | (_neverMade ? 2 : 0))
      ..addByte(slots.length);
    for (final k in slots) {
      b
        ..addByte(k)
        ..add(_u64(_from[k]!));
    }
    final body = b.toBytes();
    return Uint8List.fromList([...body, ...c.sha384.convert(body).bytes.sublist(0, 16)]);
  }

  static QrPrivateCodes decode(Uint8List bytes) {
    if (bytes.length < 14 + 16) throw QrError('qr_private_codes_record');
    final body = bytes.sublist(0, bytes.length - 16);
    if (!_same(Uint8List.fromList(c.sha384.convert(body).bytes.sublist(0, 16)), bytes.sublist(bytes.length - 16))) throw QrError('qr_private_codes_record');
    for (var i = 0; i < 4; i++) {
      if (body[i] != _magic[i]) throw QrError('qr_private_codes_record');
    }
    final birth = _read64(body, 4);
    final flags = body[12];
    final count = body[13];
    if (flags > 3 || count > qrPrivateCodeSlots || body.length != 14 + 9 * count) throw QrError('qr_private_codes_record');
    final from = <int, int>{};
    var last = 0;
    for (var i = 0; i < count; i++) {
      final at = 14 + 9 * i;
      final k = body[at];
      if (k <= last || k > qrPrivateCodeSlots) throw QrError('qr_private_codes_record');
      from[k] = _read64(body, at + 1);
      last = k;
    }
    return QrPrivateCodes._(birth, flags & 1 == 1, flags & 2 == 2, from);
  }
}

int _height(int h) {
  if (h < 0) throw QrError('qr_private_codes_height');
  return h;
}

Uint8List _u64(int v) => Uint8List(8)..buffer.asByteData().setUint64(0, v, Endian.little);

int _read64(Uint8List b, int at) {
  final v = ByteData.sublistView(b, at, at + 8).getUint64(0, Endian.little);
  if (v < 0) throw QrError('qr_private_codes_record');
  return v;
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}
