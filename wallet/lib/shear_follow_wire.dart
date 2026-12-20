// LAG-6 hand-off: what the UI ledger and its follow worker send each other
// for the note book and the history rows. Each side keeps the rows the other
// already holds, so a follow carries a row once and names it by its key
// after that. A row is named only while its content is the content the key
// was made from; a changed row is a new row. The proof bytes of a note
// (about 20 KB) travel once per process, under the hash of their bytes.
//
// No keys, no password and no file: memory of the two isolates only. Either
// side that cannot resolve a name, or whose digest of the rows differs from
// the sender's, drops this state, and the follow runs again the full way
// (the worker opens the wallet file, the whole book comes back).
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A name the receiver does not hold, or a row that is not what its key says.
class FollowWireMiss implements Exception {
  FollowWireMiss(this.what);
  final String what;
  @override
  String toString() => 'follow_wire_miss: $what';
}

class _HeldRow {
  _HeldRow(this.row, this.blobs, this.a, this.b);
  final Map<String, dynamic> row;
  final List<String> blobs;
  final int a;
  final int b;
}

class _RowMemo {
  _RowMemo(this.a, this.b, this.key);
  final int a;
  final int b;
  final String key;
}

/// Content walk of one row: two 64-bit lanes over every key and value, the
/// same on both isolates (no object hash codes).
class _Stamp {
  int a = 0x243F6A8885A308D3;
  int b = 0x13198A2E03707344;

  void mix(int x) {
    a = (a ^ x) * 0x100000001B3;
    a ^= a >>> 29;
    b = (b + x + 0x9E3779B97F4A7C15) * 0xBF58476D1CE4E5B9;
    b ^= b >>> 31;
  }

  void text(String s) {
    mix(s.length);
    for (var i = 0; i < s.length; i++) {
      mix(s.codeUnitAt(i));
    }
  }

  void value(Object? v) {
    if (v == null) {
      mix(1);
    } else if (v is bool) {
      mix(v ? 2 : 3);
    } else if (v is int) {
      mix(4);
      mix(v);
    } else if (v is double) {
      mix(5);
      text(v.toString());
    } else if (v is String) {
      mix(6);
      text(v);
    } else if (v is Uint8List) {
      bytes(v);
    } else if (v is Map) {
      final b64 = v.length == 1 ? v['__b64'] : null;
      if (b64 is String) {
        bytes(base64Decode(b64));
        return;
      }
      mix(8);
      mix(v.length);
      v.forEach((k, x) {
        text(k.toString());
        value(x);
      });
    } else if (v is Iterable) {
      mix(9);
      for (final x in v) {
        value(x);
      }
      mix(10);
    } else {
      mix(6);
      text(v.toString());
    }
  }

  void bytes(Uint8List v) {
    mix(7);
    mix(v.length);
    if (v.length >= FollowWire.kBlobMin) {
      text(FollowWire.blobKey(v));
    } else {
      for (var i = 0; i < v.length; i++) {
        mix(v[i]);
      }
    }
  }
}

class FollowWire {
  FollowWire(this.epoch);

  /// Byte fields at least this long travel once, under their hash.
  static const int kBlobMin = 96;

  /// Names the pairing of one UI ledger with the worker's kept state.
  final String epoch;

  /// The request and answer being exchanged now.
  int round = 0;

  final Map<String, _HeldRow> _rows = <String, _HeldRow>{};
  final Map<String, Uint8List> _blobs = <String, Uint8List>{};
  final Map<String, int> _rowUsed = <String, int>{};
  final Map<String, int> _blobUsed = <String, int>{};

  /// Rows of the last pack or unpack: carried in full, and named.
  int lastFull = 0;
  int lastNamed = 0;

  int get heldRows => _rows.length;
  int get heldBlobs => _blobs.length;

  static final Expando<String> _blobKeys = Expando<String>('followWireBlob');
  static final Expando<_RowMemo> _rowMemos = Expando<_RowMemo>('followWireRow');

  /// Tests: blob hashes made in this isolate (one per byte object).
  static int debugBlobHashes = 0;

  /// The hash of a long byte field, made once per byte object.
  static String blobKey(Uint8List v) {
    final have = _blobKeys[v];
    if (have != null) return have;
    debugBlobHashes += 1;
    final key = sha256.convert(v).toString();
    _blobKeys[v] = key;
    return key;
  }

  Object? _encode(Object? v, Map<String, String> newBlobs, List<String> blobs) {
    if (v == null || v is num || v is String || v is bool) return v;
    if (v is Uint8List) {
      if (v.length < kBlobMin) return <String, String>{'__b64': base64Encode(v)};
      final key = blobKey(v);
      blobs.add(key);
      _blobUsed[key] = round;
      if (!_blobs.containsKey(key)) {
        _blobs[key] = v;
        newBlobs[key] = base64Encode(v);
      }
      return <String, String>{'__blob': key};
    }
    if (v is Map) {
      final b64 = v.length == 1 ? v['__b64'] : null;
      if (b64 is String) return _encode(base64Decode(b64), newBlobs, blobs);
      return <String, Object?>{
        for (final e in v.entries) e.key.toString(): _encode(e.value, newBlobs, blobs),
      };
    }
    if (v is Iterable) {
      return <Object?>[for (final item in v) _encode(item, newBlobs, blobs)];
    }
    return v.toString();
  }

  Object? _decode(Object? v, List<String> blobs) {
    if (v is Map) {
      if (v.length == 1) {
        final b64 = v['__b64'];
        if (b64 is String) return base64Decode(b64);
        final key = v['__blob'];
        if (key is String) {
          final have = _blobs[key];
          if (have == null) throw FollowWireMiss('blob');
          blobs.add(key);
          _blobUsed[key] = round;
          return have;
        }
      }
      return <String, dynamic>{
        for (final e in v.entries) e.key.toString(): _decode(e.value, blobs),
      };
    }
    if (v is List) return <Object?>[for (final item in v) _decode(item, blobs)];
    return v;
  }

  void _touch(String key, _HeldRow held) {
    _rowUsed[key] = round;
    for (final b in held.blobs) {
      _blobUsed[b] = round;
    }
  }

  _HeldRow _hold(String key, Object? enc, List<String> blobs, int a, int b) {
    final plain = Map<String, dynamic>.from(_decode(enc, <String>[]) as Map);
    final held = _HeldRow(plain, blobs, a, b);
    _rows[key] = held;
    _touch(key, held);
    return held;
  }

  /// Packs [rows] for the other side: `rows` (a key, or a key with the row),
  /// `blobs` (byte fields it has not had), `digest` over every row's content
  /// as it is now. [owners], when given, are the objects each row is made
  /// from and never change (a history row): such a row is walked once.
  /// Without it each row map is its own owner and is walked at every pack,
  /// so a row changed in place is a new row.
  Map<String, dynamic> pack(List<Map<String, dynamic>> rows, {List<Object>? owners}) {
    final out = <Object?>[];
    final newBlobs = <String, String>{};
    final all = _Stamp();
    var full = 0, named = 0;
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final owner = owners == null ? row : owners[i];
      var memo = _rowMemos[owner];
      Object? enc;
      var blobs = <String>[];
      if (memo == null || owners == null) {
        final s = _Stamp()..value(row);
        if (memo == null || memo.a != s.a || memo.b != s.b) {
          enc = _encode(row, newBlobs, blobs);
          final key = sha256.convert(utf8.encode(jsonEncode(enc))).toString();
          memo = _RowMemo(s.a, s.b, key);
          _rowMemos[owner] = memo;
        }
      }
      final key = memo.key;
      final held = _rows[key];
      if (held == null) {
        if (enc == null) {
          blobs = <String>[];
          enc = _encode(row, newBlobs, blobs);
        }
        _hold(key, enc, blobs, memo.a, memo.b);
        out.add(<String, Object?>{'k': key, 'v': enc});
        full += 1;
      } else {
        _touch(key, held);
        out.add(key);
        named += 1;
      }
      all
        ..mix(memo.a)
        ..mix(memo.b);
    }
    lastFull = full;
    lastNamed = named;
    return <String, dynamic>{
      'rows': out,
      if (newBlobs.isNotEmpty) 'blobs': newBlobs,
      'digest': '${all.a.toRadixString(16)}.${all.b.toRadixString(16)}.${rows.length}',
    };
  }

  /// The rows a [pack] of the other side names, in its order. The maps are
  /// this side's kept copies: the caller copies before it changes one.
  List<Map<String, dynamic>> unpack(Object? packed) {
    if (packed is! Map) throw FollowWireMiss('shape');
    final blobs = packed['blobs'];
    if (blobs is Map) {
      for (final e in blobs.entries) {
        final key = e.key.toString();
        final bytes = base64Decode(e.value.toString());
        _blobKeys[bytes] = key;
        _blobs[key] = bytes;
        _blobUsed[key] = round;
      }
    }
    final rows = packed['rows'];
    if (rows is! List) throw FollowWireMiss('shape');
    final out = <Map<String, dynamic>>[];
    final all = _Stamp();
    var full = 0, named = 0;
    for (final item in rows) {
      _HeldRow? held;
      if (item is String) {
        held = _rows[item];
        if (held == null) throw FollowWireMiss('row');
        _touch(item, held);
        named += 1;
      } else if (item is Map) {
        final key = item['k']?.toString() ?? '';
        final enc = item['v'];
        if (key.isEmpty || enc is! Map) throw FollowWireMiss('shape');
        if (sha256.convert(utf8.encode(jsonEncode(enc))).toString() != key) throw FollowWireMiss('key');
        final used = <String>[];
        final plain = Map<String, dynamic>.from(_decode(enc, used) as Map);
        final s = _Stamp()..value(plain);
        held = _HeldRow(plain, used, s.a, s.b);
        _rows[key] = held;
        _touch(key, held);
        full += 1;
      } else {
        throw FollowWireMiss('shape');
      }
      all
        ..mix(held.a)
        ..mix(held.b);
      out.add(held.row);
    }
    final digest = '${all.a.toRadixString(16)}.${all.b.toRadixString(16)}.${out.length}';
    if (packed['digest'] != digest) throw FollowWireMiss('digest');
    lastFull = full;
    lastNamed = named;
    return out;
  }

  /// Both sides call this once the answer of [round] is through: rows and
  /// byte fields neither this round nor the one before named are dropped.
  void endRound() {
    final floor = round - 1;
    _rowUsed.removeWhere((key, at) {
      if (at >= floor) return false;
      _rows.remove(key);
      return true;
    });
    _blobUsed.removeWhere((key, at) {
      if (at >= floor) return false;
      _blobs.remove(key);
      return true;
    });
    round += 1;
  }

  /// Tests: this side comes to hold another row under one kept key, as a
  /// fault in this state would leave it.
  bool debugCorruptFirst(String field, Object? value) {
    for (final e in _rows.entries) {
      final held = e.value;
      if (!held.row.containsKey(field) || held.row[field] == value) continue;
      final row = Map<String, dynamic>.from(held.row)..[field] = value;
      final s = _Stamp()..value(row);
      _rows[e.key] = _HeldRow(row, held.blobs, s.a, s.b);
      return true;
    }
    return false;
  }
}
