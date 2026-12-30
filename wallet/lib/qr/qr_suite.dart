// The wallet core on the new chain: the hash suite (docs/qr/QR-DESIGN.md, sections 3 and 4), as
// crypto/qr/suite.js. One standard hash: SHA-384. A digest is SHA-384(domain byte || input); every
// domain has its own byte and a fixed input length, so two domains or two layouts never share a
// preimage. Checked byte for byte by test/qr_core_vector_test.dart against
// crypto/vectors/qr_wallet_core.json.
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha384;

const int qrDigestLen = 48;
const int qrSecretLen = 32;

/// A refusal of the wallet core, with the chain's reason text.
class QrError implements Exception {
  QrError(this.reason);
  final String reason;
  @override
  String toString() => 'QrError($reason)';
}

// domain -> (domain byte, input length in bytes; null = any length). The same table as
// crypto/qr/suite.js; the vector test fails when a domain is missing or differs.
const Map<String, (int, int?)> _spec = {
  'sk': (0x01, 32),
  'nk': (0x02, 48),
  'div': (0x03, 36),
  'addr': (0x04, 96),
  'cm': (0x05, 184),
  'nf': (0x06, 96),
  'rho': (0x07, 97),
  'node': (0x09, 96),
  'emptyLeaf': (0x0a, 0),
  'ct': (0x0b, 4873),
  'tx': (0x0c, 396),
  'book': (0x0d, null),
  'dummy': (0x0e, 97),
  'lockCm': (0x0f, 136),
  'lockRho': (0x10, 97),
  'lockTx': (0x11, 1118),
  'batch': (0x12, null),
  'asset': (0x13, null),
  'claimKey': (0x14, 52),
  'claimTag': (0x15, 48),
  'shareCm': (0x16, 80),
  'claimLeaf': (0x17, 56),
  'claimNf': (0x18, 80),
  'claimRho': (0x19, 1248),
  'claimTx': (0x1a, 1452),
  'bodyCore': (0x1b, null),
  'bodyCt': (0x1c, null),
  'bodyProof': (0x1d, null),
  'bodyNode': (0x1e, 96),
  'body': (0x1f, 560),
  'header': (0x20, 128),
  'lockLeaf': (0x21, 112),
  'lockNf': (0x22, 96),
  'rsvRho': (0x23, 97),
  'rsvTx': (0x24, 455),
  'ballotTag': (0x25, 104),
  'ballotTag2': (0x31, 104),
  'coinbase': (0x26, 99),
  'dag': (0x27, 96),
  'dagNode': (0x28, 96),
  'proofNode': (0x29, 96),
  'nextBody': (0x2a, null),
  'seats': (0x2b, null),
  // The genesis allocation note, one domain each, over the 2,370-byte pay code.
  'genesisRho': (0x2c, 2370),
  'genesisR': (0x2d, 2370),
  'genesisEph': (0x2e, 2370),
  'genesisM': (0x2f, 2370),
  'genesisSalt': (0x30, 2370),
  // A token's creator fingerprint (R09 section 2.4): secret 48, name length, name padded to 12.
  'tokenFp': (0x32, 61),
  // Wallet-only domains, 0xf0 and up (C-1068, C-1069): no chain rule or proof uses them.
  'noteKey': (0xf0, 32 + 32 + 32 + 4433 + 32 + 2241),
  'deliverX': (0xf1, 36),
  'deliverH': (0xf2, 36),
  'payFp': (0xf3, 2370),
  // The blinding a wallet gives a lock commitment of its own (lock.js lockBlind).
  'lockBlind': (0xf4, 96),
  // The token creator phrase (crypto/qr/token.js; the launchpad's Rust core computes them).
  'creatorSum': (0xf5, 32),
  'creatorKey': (0xf6, 32),
  'creatorStretch': (0xf7, 52),
  // The hash of a vortice's code as the wallet ships it (qr_launchpad.dart).
  'vortCode': (0xf8, null),
};

int qrDomainByte(String name) {
  final s = _spec[name];
  if (s == null) throw QrError('qr_domain:$name');
  return s.$1;
}

/// SHA-384(domain byte || parts...), refusing an input of the wrong length for its domain.
Uint8List qrH(String name, List<Uint8List> parts) {
  final s = _spec[name];
  if (s == null) throw QrError('qr_domain:$name');
  var len = 0;
  for (final p in parts) {
    len += p.length;
  }
  if (s.$2 != null && len != s.$2) throw QrError('qr_hash_len:$name:$len');
  final msg = Uint8List(1 + len);
  msg[0] = s.$1;
  var at = 1;
  for (final p in parts) {
    msg.setRange(at, at + p.length, p);
    at += p.length;
  }
  return Uint8List.fromList(sha384.convert(msg).bytes);
}

Uint8List qrNeed48(Uint8List b, String what) {
  if (b.length != qrDigestLen) throw QrError('qr_bytes48:$what');
  return b;
}

Uint8List qrNeed32(Uint8List b, String what) {
  if (b.length != qrSecretLen) throw QrError('qr_bytes32:$what');
  return b;
}

final BigInt qrU64Max = (BigInt.one << 64) - BigInt.one;

Uint8List qrU64le(BigInt v, [String what = 'u64']) {
  if (v.isNegative || v > qrU64Max) throw QrError('qr_u64:$what');
  final b = Uint8List(8);
  var x = v;
  for (var i = 0; i < 8; i++) {
    b[i] = (x & BigInt.from(0xff)).toInt();
    x >>= 8;
  }
  return b;
}

Uint8List qrU32le(int v, [String what = 'u32']) {
  if (v < 0 || v > 0xffffffff) throw QrError('qr_u32:$what');
  return Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);
}

/// Lower-case hex of bytes (the wallet file's form).
String qrHexOf(Uint8List b) {
  final out = Uint8List(2 * b.length);
  for (var i = 0; i < b.length; i++) {
    out[2 * i] = _digits.codeUnitAt(b[i] >> 4);
    out[2 * i + 1] = _digits.codeUnitAt(b[i] & 15);
  }
  return String.fromCharCodes(out);
}

const String _digits = '0123456789abcdef';

/// Bytes from the wallet file's hex, exactly `length` of them (any length when null); anything
/// else is refused as qr_state_shape.
Uint8List qrHexBytes(Object? hex, [int? length]) {
  if (hex is! String || hex.length.isOdd || (length != null && hex.length != 2 * length)) throw QrError('qr_state_shape');
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final hi = _nibble(hex.codeUnitAt(2 * i)), lo = _nibble(hex.codeUnitAt(2 * i + 1));
    if (hi < 0 || lo < 0) throw QrError('qr_state_shape');
    out[i] = hi << 4 | lo;
  }
  return out;
}

int _nibble(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
  return -1;
}
