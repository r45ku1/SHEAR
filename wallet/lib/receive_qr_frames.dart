// The animated receive QR (Owner C-1273). A whole she1 pay code is 3,802 characters; as one QR
// code it is version 40, 177 x 177 modules, too dense for a phone camera to read off a screen. The
// Receive screen shows it instead as a short loop of small QR codes, each holding one part of the
// code, and Scan puts the parts back together in any order (lib/receive_qr_scan.dart).
//
// Part text. Every character is in the QR alphanumeric set (0-9 A-Z space $ % * + - . / :), so
// each part is coded in alphanumeric mode, the largest modules for its length:
//
//   SHEQR:<i>/<n>:<T>:<F>:<chunk>
//
//   i      the part number, 1 to n, decimal, no leading zero
//   n      the number of parts, 2 to 99
//   T      the first 8 base32 characters (RFC 4648, A-Z 2-7) of SHA-256 over the whole code in
//          upper case. It binds every part to one code.
//   F      the first 4 base32 characters of SHA-256 over "SHEQR:<i>/<n>:<T>:<chunk>". A part with
//          any character changed is refused.
//   chunk  the next piece of the code in upper case (bech32 is one case only; upper case is its
//          QR form, lib/qr/qr_pay_code.dart)
//
// Every part is a version 11 QR code (61 x 61 modules, 69 with the quiet zone) at error
// correction M, which holds 366 alphanumeric characters. The header is at most 26 characters, so
// a chunk is at most 340, and the code is cut into n = ceil(length / 340) chunks of equal length
// (the last may be shorter). A whole pay code: 12 parts of 317 characters (the last 315), each
// part 342 to 344 characters.
//
// Reading (ReceiveQrAssembler): parts in any order; a repeat is not counted; a part whose F does
// not match is refused and nothing moves; a good part of another code (another T) starts the set
// again with that code, so the code in view is the one read and a result is never a mix of two.
// The whole code must match T and then the wallet's own pay code parser before it is given out.
// A QR code that holds a plain pay code, with no part header, is read as before.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:qr/qr.dart';

import 'qr/qr_pay_code.dart';
import 'shear_qr.dart';

const String kReceiveQrFramePrefix = 'SHEQR:';
const int kReceiveQrFrameVersion = 11;
const int kReceiveQrFrameEcl = QrErrorCorrectLevel.M;
const int kReceiveQrFrameModules = 4 * kReceiveQrFrameVersion + 17;

/// Alphanumeric characters a version 11 QR code at M holds (the QR package's tables:
/// test/receive_qr_frames_test.dart).
const int kReceiveQrFrameCapacity = 366;

/// "SHEQR:" + "99/99" + ":" + T (8) + ":" + F (4) + ":".
const int kReceiveQrFrameHeaderMax = 26;
const int kReceiveQrChunkMax = kReceiveQrFrameCapacity - kReceiveQrFrameHeaderMax;
const int kReceiveQrMaxParts = 99;

/// About 3.5 parts a second.
const Duration kReceiveQrFramePeriod = Duration(milliseconds: 285);

const String _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

String _b32Sha(String text, int n) {
  final h = sha256.convert(utf8.encode(text)).bytes;
  final out = StringBuffer();
  var acc = 0, bits = 0;
  for (final b in h) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5 && out.length < n) {
      bits -= 5;
      out.write(_b32[(acc >> bits) & 31]);
    }
    acc &= (1 << bits) - 1;
    if (out.length >= n) break;
  }
  return out.toString();
}

String _partSum(int i, int n, String t, String chunk) => _b32Sha('$kReceiveQrFramePrefix$i/$n:$t:$chunk', 4);

final RegExp _upperCode = RegExp(r'^[0-9A-Z]+$');
final RegExp _part = RegExp(r'^SHEQR:([1-9][0-9]?)/([1-9][0-9]?):([A-Z2-7]{8}):([A-Z2-7]{4}):([0-9A-Z]+)$');

/// The QR texts the Receive screen shows for [code], in order. A code that fits one part is one
/// plain QR text, the code as it is; a longer one is cut into parts (the format above).
List<String> receiveQrFrames(String code) {
  final text = code.trim();
  if (text.length <= kReceiveQrFrameCapacity) return [text];
  final upper = text.toUpperCase();
  if (!_upperCode.hasMatch(upper)) throw ArgumentError('receive_qr_not_alphanumeric');
  final n = (upper.length + kReceiveQrChunkMax - 1) ~/ kReceiveQrChunkMax;
  if (n > kReceiveQrMaxParts) throw ArgumentError('receive_qr_too_long');
  final size = (upper.length + n - 1) ~/ n;
  final t = _b32Sha(upper, 8);
  return [
    for (var i = 1; i <= n; i++)
      () {
        final chunk = upper.substring((i - 1) * size, i * size < upper.length ? i * size : upper.length);
        return '$kReceiveQrFramePrefix$i/$n:$t:${_partSum(i, n, t, chunk)}:$chunk';
      }(),
  ];
}

/// The QR code of one text from [receiveQrFrames]: a part is version 11 at M in alphanumeric
/// mode; a plain short code takes the smallest version that holds it, at M.
QrCode receiveQrFrameQr(String frame) {
  if (frame.startsWith(kReceiveQrFramePrefix)) {
    return QrCode(kReceiveQrFrameVersion, kReceiveQrFrameEcl)..addAlphaNumeric(frame);
  }
  return QrCode.fromData(data: frame, errorCorrectLevel: QrErrorCorrectLevel.M);
}

/// A pay code read whole from one QR code, or null: a she1 of this chain in either case (given
/// back in its own lower case form), or any code [parseReceiveQr] takes.
String? receiveQrAcceptCode(String raw) {
  var s = raw.trim();
  if (s.startsWith('shear:')) s = s.substring(6).trim();
  try {
    qrDecodePayCode(s);
    return s.toLowerCase();
  } catch (_) {
    // not a pay code of this chain
  }
  return parseReceiveQr(raw);
}

enum ReceiveQrStepKind {
  /// A new part of the code in view was counted.
  part,

  /// A part already counted.
  duplicate,

  /// A part that does not check (changed in transit, or a whole that does not match its parts).
  refused,

  /// Not a part and not a code the wallet pays.
  notOurs,

  /// The whole code: [ReceiveQrStep.code].
  done,
}

class ReceiveQrStep {
  const ReceiveQrStep(this.kind, {required this.have, this.total, this.code, this.restarted = false});
  final ReceiveQrStepKind kind;
  final int have;
  final int? total;
  final String? code;

  /// The part was of another code than the parts before it, so the set started again.
  final bool restarted;
}

/// "k / n", or null before the first part.
String? receiveQrProgressText(ReceiveQrStep step) => step.total == null ? null : '${step.have} / ${step.total}';

/// Puts the parts of an animated receive QR back together, in any order.
class ReceiveQrAssembler {
  String? _t;
  int? _n;
  final Map<int, String> _chunks = {};

  int get have => _chunks.length;
  int? get total => _n;

  void reset() {
    _t = null;
    _n = null;
    _chunks.clear();
  }

  ReceiveQrStep _step(ReceiveQrStepKind kind, {String? code, bool restarted = false}) =>
      ReceiveQrStep(kind, have: have, total: _n, code: code, restarted: restarted);

  ReceiveQrStep add(String? raw) {
    final text = (raw ?? '').trim();
    if (!text.startsWith(kReceiveQrFramePrefix)) {
      final code = receiveQrAcceptCode(text);
      return code == null ? _step(ReceiveQrStepKind.notOurs) : ReceiveQrStep(ReceiveQrStepKind.done, have: have, total: _n, code: code);
    }
    final m = _part.firstMatch(text);
    if (m == null) return _step(ReceiveQrStepKind.refused);
    final i = int.parse(m[1]!), n = int.parse(m[2]!);
    final t = m[3]!, f = m[4]!, chunk = m[5]!;
    if (n < 2 || i > n || f != _partSum(i, n, t, chunk)) return _step(ReceiveQrStepKind.refused);
    var restarted = false;
    if (_t != t || _n != n) {
      restarted = _t != null;
      reset();
      _t = t;
      _n = n;
    }
    final known = _chunks[i];
    if (known != null) return _step(known == chunk ? ReceiveQrStepKind.duplicate : ReceiveQrStepKind.refused);
    _chunks[i] = chunk;
    if (_chunks.length < n) return _step(ReceiveQrStepKind.part, restarted: restarted);
    final whole = [for (var k = 1; k <= n; k++) _chunks[k]!].join();
    final code = _b32Sha(whole, 8) == t ? receiveQrAcceptCode(whole) : null;
    if (code == null) {
      final total = _n;
      reset();
      return ReceiveQrStep(ReceiveQrStepKind.refused, have: 0, total: total);
    }
    return _step(ReceiveQrStepKind.done, code: code);
  }
}
