// The wire form a node sends values in (docs/qr/QR-DESIGN.md section 34), read as
// crypto/qr/wire.js reads it: one form for each value, read strictly. Bytes that are not exactly
// what a node would have written for some value are refused (`qr_wire`); nothing is guessed.
// Not a consensus encoding: no hash covers it. Checked against the chain by
// test/qr_scan_vector_test.dart (crypto/vectors/qr_scan.json).
//
//   0x00 null   0x01 false   0x02 true
//   0x03 a number: 8 bytes, big-endian, at most 2^53 - 1                         -> int
//   0x04 a whole number: 1 length byte (0 to 32), then that many bytes, big-endian,
//        no leading zero                                                         -> BigInt
//   0x05 bytes: 4 length bytes, then the bytes                                   -> Uint8List
//   0x06 a list: 4 count bytes, then the values                                  -> List<Object?>
//   0x07 a record: 1 count byte, then for each key, in ascending order and none twice, 1 length
//        byte, the key (1 to 32 of a-z A-Z 0-9), and its value                   -> Map<String, Object?>
import 'dart:typed_data';

import 'qr_suite.dart';

const int qrWireMaxDepth = 8;
const int qrWireMaxValues = 1 << 20;
const int qrWireMaxWhole = 32;

final RegExp _key = RegExp(r'^[a-zA-Z0-9]{1,32}$');
const int _maxSafeHigh = 0x1fffff; // 2^53 - 1 is 0x1fffff_ffffffff.

/// Read one value from its wire bytes; refuses (QrError('qr_wire')) bytes that are not exactly
/// one value in its one form, with nothing after it.
Object? qrWireDecode(Uint8List bytes, {int maxValues = qrWireMaxValues}) {
  var at = 0;
  var values = 0;
  Never bad() => throw QrError('qr_wire');
  int need(int n) {
    if (at + n > bytes.length) bad();
    at += n;
    return at - n;
  }

  int u32(int from) => (bytes[from] << 24) | (bytes[from + 1] << 16) | (bytes[from + 2] << 8) | bytes[from + 3];

  Object? read(int depth) {
    values += 1;
    if (values > maxValues) bad();
    final tag = bytes[need(1)];
    switch (tag) {
      case 0x00:
        return null;
      case 0x01:
        return false;
      case 0x02:
        return true;
      case 0x03:
        final from = need(8);
        final high = u32(from);
        if (high > _maxSafeHigh) bad();
        return high * 0x100000000 + u32(from + 4);
      case 0x04:
        final len = bytes[need(1)];
        if (len > qrWireMaxWhole) bad();
        final from = need(len);
        if (len > 0 && bytes[from] == 0) bad();
        var n = BigInt.zero;
        for (var i = from; i < from + len; i++) {
          n = (n << 8) | BigInt.from(bytes[i]);
        }
        return n;
      case 0x05:
        final len = u32(need(4));
        final from = need(len);
        return Uint8List.fromList(bytes.sublist(from, from + len));
      case 0x06:
        if (depth >= qrWireMaxDepth) bad();
        final count = u32(need(4));
        // Every value is at least one byte: a count above what is left is not there.
        if (count > bytes.length - at) bad();
        final list = <Object?>[];
        for (var i = 0; i < count; i++) {
          list.add(read(depth + 1));
        }
        return list;
      case 0x07:
        if (depth >= qrWireMaxDepth) bad();
        final count = bytes[need(1)];
        final record = <String, Object?>{};
        var last = '';
        for (var i = 0; i < count; i++) {
          final len = bytes[need(1)];
          final from = need(len);
          final key = String.fromCharCodes(bytes, from, from + len);
          if (!_key.hasMatch(key) || (i > 0 && key.compareTo(last) <= 0)) bad();
          last = key;
          record[key] = read(depth + 1);
        }
        return record;
      default:
        bad();
    }
  }

  final value = read(0);
  if (at != bytes.length) bad();
  return value;
}

/// Write one value in its one wire form, as crypto/qr/wire.js writes it: null, bool, int (0 to
/// 2^53 - 1), BigInt (0 to 2^256 - 1), Uint8List, List and `Map<String, Object?>` (keys of 1 to 32
/// of a-z A-Z 0-9, written in ascending order), nested at most [qrWireMaxDepth] deep. Anything
/// else is refused (QrError('qr_wire_value')).
Uint8List qrWireEncode(Object? value) {
  final out = BytesBuilder(copy: false);
  Never bad() => throw QrError('qr_wire_value');
  void u32(int n) => out.add([(n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff]);
  final maxWhole = (BigInt.one << (8 * qrWireMaxWhole)) - BigInt.one;
  final maxSafe = (1 << 53) - 1;

  void write(Object? v, int depth) {
    if (v == null) return out.addByte(0x00);
    if (v == false) return out.addByte(0x01);
    if (v == true) return out.addByte(0x02);
    if (v is int) {
      if (v < 0 || v > maxSafe) bad();
      out.addByte(0x03);
      u32(v ~/ 0x100000000);
      u32(v % 0x100000000);
      return;
    }
    if (v is BigInt) {
      if (v.isNegative || v > maxWhole) bad();
      final bytes = <int>[];
      for (var n = v; n > BigInt.zero; n >>= 8) {
        bytes.insert(0, (n & BigInt.from(0xff)).toInt());
      }
      out
        ..addByte(0x04)
        ..addByte(bytes.length)
        ..add(bytes);
      return;
    }
    if (v is Uint8List) {
      out.addByte(0x05);
      u32(v.length);
      out.add(v);
      return;
    }
    if (depth >= qrWireMaxDepth) bad();
    if (v is List) {
      out.addByte(0x06);
      u32(v.length);
      for (final x in v) {
        write(x, depth + 1);
      }
      return;
    }
    if (v is Map) {
      final keys = v.keys.toList();
      if (keys.length > 255 || keys.any((k) => k is! String || !_key.hasMatch(k))) bad();
      final sorted = [for (final k in keys) k as String]..sort();
      out
        ..addByte(0x07)
        ..addByte(sorted.length);
      for (final k in sorted) {
        out
          ..addByte(k.length)
          ..add(k.codeUnits);
        write(v[k], depth + 1);
      }
      return;
    }
    bad();
  }

  write(value, 0);
  return out.toBytes();
}
