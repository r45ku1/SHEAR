// Encrypted share pickup, the wallet's side (Owner ruling C-1174; the contract of 19 Dec in the
// channel; the miner and pool side is crypto/qr/share_pickup.js).
//
// A miner that runs away from the wallet seals a receipt of each accepted share to the wallet's
// pickup key and leaves it at the pool under its worker tag. The wallet reads the box, opens the
// receipts with its own key and imports the shares, so Claimable fills with no file copied by
// hand. The pool holds ciphertext only: never a share secret, a claim tag, a pickup key or a
// payment code. No consensus rule is touched, and nothing here is a new primitive: X25519, HQC-1
// and SHA-384 through the note seal the wallet already has, and ChaCha20-Poly1305.
//
// - The pickup key is one delivery key pair of the wallet's seed kept for this alone (index
//   0x504B5550). It is never in a payment code, so it links to none. Its text form is bech32m
//   with the prefix shp: version 1, the X25519 key (32), the HQC-1 key (2,241). The miner gets
//   this public key and no other.
// - A miner run has one session: a note sealed to the pickup key whose blinding field carries
//   the session key K, with value 0, the asset MARK, a zero diversifier and no memo. The session
//   id is the first 16 bytes of that ciphertext.
// - A receipt is sid (16) || seq (8, little-endian) || ChaCha20-Poly1305 under K of
//   secret (32) || commitment (48), with nonce 4 zero bytes || seq and the data sid || seq.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'qr_bech32m.dart';
import 'qr_block.dart' show qrSameBytes;
import 'qr_note_seal.dart';
import 'qr_suite.dart';

const int qrPickupKeyIndex = 0x504B5550;
const String qrPickupKeyHrp = 'shp';
const int qrPickupKeyVersion = 1;
const int qrPickupKeyBytes = 1 + 32 + 2241;
const int qrPickupSessionBytes = qrDeliveryCtBytes;
const int qrPickupSidBytes = 16;
const int qrPickupReceiptBytes = 16 + 8 + 32 + 48 + 16;

/// The asset a session header is sealed with: it says what the note is, and no coin has it.
final Uint8List qrPickupMark = Uint8List(48)..setAll(0, ascii.encode('shear-pickup-session-v1'));

/// The wallet's pickup key pair. The caller wipes it when the wallet locks.
QrDeliveryKeys qrPickupKeys(Uint8List seed) => qrDeliveryKeys(seed, qrPickupKeyIndex);

/// The public pickup key as the miner takes it (`--pickup-key`), 3,649 characters.
String qrPickupKeyText(QrDeliveryKeys keys) {
  if (keys.index != qrPickupKeyIndex) throw QrError('qr_pickup_key');
  return qrEncodePickupKey(keys.xPublic, keys.hqcPublic);
}

String qrEncodePickupKey(Uint8List xPublic, Uint8List hqcPublic) {
  if (xPublic.length != 32 || hqcPublic.length != 2241) throw QrError('qr_pickup_key');
  return qrBech32mEncode(qrPickupKeyHrp, Uint8List.fromList([qrPickupKeyVersion, ...xPublic, ...hqcPublic]));
}

({Uint8List xPublic, Uint8List hqcPublic}) qrDecodePickupKey(String text) {
  final bytes = qrBech32mDecode(qrPickupKeyHrp, text, 'qr_pickup_key');
  if (bytes.length != qrPickupKeyBytes) throw QrError('qr_pickup_key_length');
  if (bytes[0] != qrPickupKeyVersion) throw QrError('qr_pickup_key_version');
  return (xPublic: Uint8List.fromList(bytes.sublist(1, 33)), hqcPublic: Uint8List.fromList(bytes.sublist(33)));
}

bool _zero(Uint8List b) => b.every((x) => x == 0);

/// The session id of a header: its first 16 bytes.
Uint8List qrPickupSid(Uint8List header) {
  if (header.length != qrPickupSessionBytes) throw QrError('qr_pickup_session');
  return Uint8List.fromList(header.sublist(0, qrPickupSidBytes));
}

/// The session key a header carries, or null when the header is not a session sealed to this
/// wallet's pickup key: it does not open, or what opens is not a session (any value but 0, any
/// asset but MARK, a diversifier that is not zero, a memo).
Uint8List? qrPickupSessionKey(QrDeliveryKeys keys, Uint8List header) {
  if (keys.index != qrPickupKeyIndex || header.length != qrPickupSessionBytes) return null;
  final note = qrOpenNote(keys, header);
  if (note == null) return null;
  if (note.value != BigInt.zero || !qrSameBytes(note.asset, qrPickupMark) || !_zero(note.d) || note.memo.isNotEmpty) return null;
  return note.r;
}

Uint8List _seqLe(int seq) {
  if (seq < 0) throw QrError('qr_pickup_seq');
  return Uint8List(8)..buffer.asByteData().setUint64(0, seq, Endian.little);
}

/// One share a receipt carried.
class QrPickedShare {
  QrPickedShare(this.secret, this.commitment);
  final Uint8List secret;
  final Uint8List commitment;

  /// Zero the secret once the share has been handed on.
  void wipe() => secret.fillRange(0, secret.length, 0);
}

/// What opens a receipt's sealed body: the cipher of the contract. A test may stand in front of it.
typedef QrPickupOpen = Future<List<int>> Function(SecretBox box, {required SecretKey secretKey, required List<int> aad});

Future<List<int>> qrPickupOpenBody(SecretBox box, {required SecretKey secretKey, required List<int> aad}) =>
    Chacha20.poly1305Aead().decrypt(box, secretKey: secretKey, aad: aad);

/// Open one receipt with its session's key: the share, or null when the receipt is not in its
/// form, is not of this session, or was changed anywhere.
Future<QrPickedShare?> qrPickupOpenReceipt(Uint8List sessionKey, Uint8List sid, Uint8List receipt, {QrPickupOpen open = qrPickupOpenBody}) async {
  if (sessionKey.length != 32 || sid.length != qrPickupSidBytes || receipt.length != qrPickupReceiptBytes) return null;
  if (!qrSameBytes(Uint8List.sublistView(receipt, 0, 16), sid)) return null;
  final seq = Uint8List.sublistView(receipt, 16, 24);
  final box = SecretBox(
    receipt.sublist(24, 104),
    nonce: Uint8List(12)..setAll(4, seq),
    mac: Mac(receipt.sublist(104)),
  );
  List<int>? clear;
  try {
    clear = await open(box, secretKey: SecretKey(sessionKey), aad: receipt.sublist(0, 24));
    if (clear.length != 80) return null;
    // Straight into the share's own two buffers: no other copy of the secret is made.
    return QrPickedShare(Uint8List(32)..setRange(0, 32, clear), Uint8List(48)..setRange(0, 48, clear, 32));
  } on SecretBoxAuthenticationError {
    return null;
  } finally {
    // The opened body holds the share's secret: it is not left behind.
    clear?.fillRange(0, clear.length, 0);
  }
}

/// The miner's side, here for the known answers and the wallet's own tests: a session header to
/// a pickup key. `rand` fixes the seal's randomness for a known answer; a miner leaves it out.
Uint8List qrPickupSealSession({required Uint8List xPublic, required Uint8List hqcPublic, required Uint8List sessionKey, QrSealRandom? rand}) => qrSealNote(
      xPublic: xPublic,
      hqcPublic: hqcPublic,
      value: BigInt.zero,
      asset: qrPickupMark,
      d: Uint8List(48),
      r: qrNeed32(sessionKey, 'session_key'),
      rand: rand,
    );

/// The miner's side: the receipt of one share, number `seq` of its session.
Future<Uint8List> qrPickupSealReceipt({required Uint8List sessionKey, required Uint8List sid, required int seq, required Uint8List secret, required Uint8List commitment}) async {
  if (sessionKey.length != 32 || sid.length != qrPickupSidBytes || secret.length != 32 || commitment.length != 48) throw QrError('qr_pickup_receipt');
  final n = _seqLe(seq);
  final head = Uint8List.fromList([...sid, ...n]);
  final box = await Chacha20.poly1305Aead().encrypt(
    [...secret, ...commitment],
    secretKey: SecretKey(sessionKey),
    nonce: Uint8List(12)..setAll(4, n),
    aad: head,
  );
  return Uint8List.fromList([...head, ...box.cipherText, ...box.mac.bytes]);
}
