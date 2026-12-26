// Note delivery on the new chain (owner ruling C-1069; crypto/qr/note_seal.js): a wallet's
// delivery keys of one index from its seed, sealing a note to its owner's keys, and opening a
// ciphertext with its own keys. The work runs in the wallet's native library (qr_wallet_ffi.dart);
// the shared vector holds it to the chain library's bytes.
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'qr_suite.dart';
import 'qr_wallet_ffi.dart';

const int qrDeliveryCtBytes = 32 + 4433 + 392 + 16;
const int qrMemoMax = 255;
const int _x = 32;
const int _hqcPublic = 2241;
const int _hqcSecret = 2321;
const int _plain = 8 + 48 + 48 + 32 + 256;

/// One index's delivery keys. The secrets are wiped with [wipe] when the wallet locks.
class QrDeliveryKeys {
  QrDeliveryKeys(this.index, this.xSecret, this.xPublic, this.hqcPublic, this.hqcSecret);
  final int index;
  final Uint8List xSecret;
  final Uint8List xPublic;
  final Uint8List hqcPublic;
  final Uint8List hqcSecret;

  void wipe() {
    xSecret.fillRange(0, xSecret.length, 0);
    hqcSecret.fillRange(0, hqcSecret.length, 0);
  }
}

/// The randomness of one seal: for the known-answer test only. A send leaves it out.
class QrSealRandom {
  QrSealRandom(this.eph, this.m, this.salt);
  final Uint8List eph;
  final Uint8List m;
  final Uint8List salt;
}

/// The fields of a note the wallet opened.
class QrOpenedNote {
  QrOpenedNote(this.value, this.asset, this.d, this.r, this.memo);
  final BigInt value;
  final Uint8List asset;
  final Uint8List d;
  final Uint8List r;
  final Uint8List memo;
}

QrDeliveryKeys qrDeliveryKeys(Uint8List seed, int index) {
  qrNeed32(seed, 'seed');
  qrU32le(index, 'delivery_index');
  final lib = QrWalletLib.instance;
  final b = QrNativeBuffers();
  try {
    final xs = b.output(_x), xp = b.output(_x), hp = b.output(_hqcPublic), hs = b.output(_hqcSecret);
    if (lib.deliveryKeys(b.input(seed), index, xs, xp, hp, hs) != 0) throw QrError('qr_delivery_keys');
    return QrDeliveryKeys(
      index,
      Uint8List.fromList(xs.asTypedList(_x)),
      Uint8List.fromList(xp.asTypedList(_x)),
      Uint8List.fromList(hp.asTypedList(_hqcPublic)),
      Uint8List.fromList(hs.asTypedList(_hqcSecret)),
    );
  } finally {
    b.free();
  }
}

Uint8List _bytes(Random rng, int n) => Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)));

/// Seal a note to an owner's keys (from its she1): value, asset, diversifier, blind and memo.
Uint8List qrSealNote({
  required Uint8List xPublic,
  required Uint8List hqcPublic,
  required BigInt value,
  required Uint8List asset,
  required Uint8List d,
  required Uint8List r,
  Uint8List? memo,
  QrSealRandom? rand,
}) {
  final text = memo ?? Uint8List(0);
  if (text.length > qrMemoMax) throw QrError('qr_memo_len');
  if (xPublic.length != _x || hqcPublic.length != _hqcPublic) throw QrError('qr_note_to');
  final plain = Uint8List(_plain)
    ..setAll(0, qrU64le(value, 'value'))
    ..setAll(8, qrNeed48(asset, 'asset'))
    ..setAll(56, qrNeed48(d, 'd'))
    ..setAll(104, qrNeed32(r, 'r'))
    ..[136] = text.length
    ..setAll(137, text);
  final rng = Random.secure();
  final eph = rand?.eph ?? _bytes(rng, 32);
  final m = rand?.m ?? _bytes(rng, 16);
  final salt = rand?.salt ?? _bytes(rng, 16);
  final b = QrNativeBuffers();
  try {
    final ct = b.output(qrDeliveryCtBytes);
    final rc = QrWalletLib.instance.seal(b.input(xPublic), b.input(hqcPublic), b.input(plain), b.input(eph), b.input(m), b.input(salt), ct);
    if (rc != 0) throw QrError('qr_note_seal');
    return Uint8List.fromList(ct.asTypedList(qrDeliveryCtBytes));
  } finally {
    b.free();
    plain.fillRange(0, plain.length, 0);
    if (rand == null) {
      eph.fillRange(0, eph.length, 0);
      m.fillRange(0, m.length, 0);
    }
  }
}

/// How many times a key was tried on a note on this isolate ([qrOpenNote]): a follow that tries
/// them off the UI isolate (qr_open_off_ui.dart) leaves it as it was.
int get qrNoteOpensOnThisIsolate => _opensHere;
int _opensHere = 0;

/// Open a ciphertext with one index's keys: the note, or null when it is not this wallet's, was
/// changed anywhere, or its memo slot is not in its one form.
QrOpenedNote? qrOpenNote(QrDeliveryKeys keys, Uint8List ct) {
  _opensHere++;
  if (ct.length != qrDeliveryCtBytes) return null;
  final b = QrNativeBuffers();
  try {
    final out = b.output(_plain);
    final rc = QrWalletLib.instance.open(b.input(keys.xSecret), b.input(keys.xPublic), b.input(keys.hqcPublic), b.input(keys.hqcSecret), b.input(ct), out);
    if (rc != 0) return null;
    final p = out.asTypedList(_plain);
    final value = ByteData.sublistView(p).getUint64(0, Endian.little);
    final len = p[136];
    return QrOpenedNote(
      BigInt.from(value).toUnsigned(64),
      Uint8List.fromList(p.sublist(8, 56)),
      Uint8List.fromList(p.sublist(56, 104)),
      Uint8List.fromList(p.sublist(104, 136)),
      Uint8List.fromList(p.sublist(137, 137 + len)),
    );
  } finally {
    b.free();
  }
}
