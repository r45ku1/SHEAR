// she1 on the new chain (owner ruling C-1068; R174; the wallet side of R172; crypto/qr/pay_code.js):
// the whole payment code, version 1, owner tag (48), diversifier (48), X25519 key (32) and HQC-1
// key (2,241), in bech32m form with the prefix she: 3,802 characters. Copied, pasted and scanned,
// never typed. Any one changed character is refused. The QR form is the code in upper case; the
// fingerprint shown beside it is a hash of the whole code.
import 'dart:typed_data';

import 'package:qr/qr.dart';

import 'qr_bech32m.dart';
import 'qr_suite.dart';

const int qrPayCodeVersion = 1;
const String qrPayCodeHrp = 'she';
const List<(String, int)> _parts = [('addr', 48), ('d', 48), ('xPublic', 32), ('hqcPublic', 2241)];
const int qrPayCodeBytes = 1 + 48 + 48 + 32 + 2241;
class QrPayCode {
  QrPayCode({required this.addr, required this.d, required this.xPublic, required this.hqcPublic});
  final Uint8List addr;
  final Uint8List d;
  final Uint8List xPublic;
  final Uint8List hqcPublic;
}

String qrEncodePayCode(QrPayCode c) {
  final values = {'addr': c.addr, 'd': c.d, 'xPublic': c.xPublic, 'hqcPublic': c.hqcPublic};
  final b = BytesBuilder()..addByte(qrPayCodeVersion);
  for (final (name, len) in _parts) {
    final p = values[name]!;
    if (p.length != len) throw QrError('qr_pay_code_part:$name');
    b.add(p);
  }
  return qrBech32mEncode(qrPayCodeHrp, b.toBytes());
}

Uint8List _codeBytes(String text) {
  final bytes = qrBech32mDecode(qrPayCodeHrp, text, 'qr_pay_code');
  if (bytes.length != qrPayCodeBytes) throw QrError('qr_pay_code_length');
  if (bytes[0] != qrPayCodeVersion) throw QrError('qr_pay_code_version');
  return bytes;
}

QrPayCode qrDecodePayCode(String text) {
  final bytes = _codeBytes(text);
  var at = 1;
  Uint8List take(int n) => Uint8List.fromList(bytes.sublist(at, at += n));
  return QrPayCode(addr: take(48), d: take(48), xPublic: take(32), hqcPublic: take(2241));
}

/// The QR form: the same code in upper case (QR alphanumeric mode).
String qrPayCodeQrText(String text) {
  _codeBytes(text);
  return text.trim().toUpperCase();
}

/// Twenty hex digits in five groups of four, over every byte of the code.
String qrPayCodeFingerprint(String text) {
  final fp = qrH('payFp', [_codeBytes(text)]).sublist(0, 10).map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  return [for (var i = 0; i < 20; i += 4) fp.substring(i, i + 4)].join(' ');
}

/// A whole she1 as one QR code (C-1068): upper case in the QR alphanumeric mode, version 40 with
/// the lowest error correction (about 20,930 of its 23,648 data bits). In byte mode, the default
/// of the QR packages, it does not fit any QR code.
QrCode qrPayCodeQr(String text) => QrCode(40, QrErrorCorrectLevel.L)..addAlphaNumeric(qrPayCodeQrText(text));
