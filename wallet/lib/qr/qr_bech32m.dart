// bech32m text for wallet-facing codes on the new chain (owner ruling C-1068), as
// crypto/qr/bech32m.js: she1 payment codes and shc1 claim tags. BIP-350's checksum over the whole
// string at any length; one case only (upper is the QR form); blank space round it dropped.
// Refusals name `what`: <what>_case, _prefix, _chars, _checksum, _padding.
import 'dart:typed_data';

import 'qr_suite.dart';

const String _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
const int _bech32m = 0x2bc830a3;
const List<int> _gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];

int _polymod(Iterable<int> values) {
  var chk = 1;
  for (final v in values) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if ((top >> i) & 1 == 1) chk ^= _gen[i];
    }
  }
  return chk;
}

List<int> _hrpExpand(String hrp) => [...hrp.codeUnits.map((c) => c >> 5), 0, ...hrp.codeUnits.map((c) => c & 31)];

List<int> _toWords(Uint8List bytes) {
  final out = <int>[];
  var acc = 0, bits = 0;
  for (final b in bytes) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.add((acc >> bits) & 31);
    }
    acc &= (1 << bits) - 1;
  }
  if (bits > 0) out.add((acc << (5 - bits)) & 31);
  return out;
}

Uint8List _fromWords(List<int> words, String what) {
  final out = BytesBuilder();
  var acc = 0, bits = 0;
  for (final w in words) {
    acc = (acc << 5) | w;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.addByte((acc >> bits) & 0xff);
    }
    acc &= (1 << bits) - 1;
  }
  if (bits >= 5 || acc != 0) throw QrError('${what}_padding');
  return out.toBytes();
}

String qrBech32mEncode(String hrp, Uint8List bytes) {
  final words = _toWords(bytes);
  final mod = _polymod([..._hrpExpand(hrp), ...words, 0, 0, 0, 0, 0, 0]) ^ _bech32m;
  final check = List<int>.generate(6, (i) => (mod >> (5 * (5 - i))) & 31);
  return '${hrp}1${[...words, ...check].map((w) => _charset[w]).join()}';
}

Uint8List qrBech32mDecode(String hrp, String text, String what) {
  final t = text.trim();
  if (t != t.toLowerCase() && t != t.toUpperCase()) throw QrError('${what}_case');
  final s = t.toLowerCase();
  final one = s.lastIndexOf('1');
  if (one < 1 || s.substring(0, one) != hrp) throw QrError('${what}_prefix');
  final words = s.substring(one + 1).split('').map(_charset.indexOf).toList();
  if (words.length < 6 || words.any((w) => w < 0)) throw QrError('${what}_chars');
  if (_polymod([..._hrpExpand(hrp), ...words]) != _bech32m) throw QrError('${what}_checksum');
  return _fromWords(words.sublist(0, words.length - 6), what);
}
