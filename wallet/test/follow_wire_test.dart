// LAG-6 hand-off: the rows the UI ledger and its follow worker name to each
// other (lib/shear_follow_wire.dart). What one side packs, the other unpacks
// to the same rows the full hand-off gives (encode, JSON, revive); a row
// travels once and is named after that; a row changed in place is a new row;
// its proof bytes travel once; a side that cannot stand on its kept rows
// says so (the follow then runs the full way) and never hands back a row
// that differs from the sender's.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_follow_wire.dart';
import 'package:shear_wallet/shear_ledger.dart';

Uint8List _bytes(int n, int seed) => Uint8List.fromList([for (var i = 0; i < n; i++) (i * 31 + seed * 7) & 0xff]);

Map<String, dynamic> _note(int i) => <String, dynamic>{
      'kind': 'send',
      'commit': _bytes(32, i),
      'rangeProof': _bytes(14433, i),
      'admitPub': _bytes(32, i + 1000),
      'dest': 'she1dest$i',
      'nanos': 200000000 + i,
      'amount': 2.0 + i / 8,
      'verified': true,
      'height': 1 + (i % 8),
      'spent': false,
      'nested': <String, dynamic>{
        'list': <Object?>[1, 'two', null, _bytes(8, i)],
      },
    };

/// The full hand-off's form of [rows]: encoded, through JSON, revived.
String _fullWay(List<Map<String, dynamic>> rows) => _canon(followReviveForTest(jsonDecode(jsonEncode(_enc(rows)))));

Object? _enc(Object? v) {
  if (v is Uint8List) return <String, String>{'__b64': base64Encode(v)};
  if (v is Map) return <String, Object?>{for (final e in v.entries) e.key.toString(): _enc(e.value)};
  if (v is List) return <Object?>[for (final x in v) _enc(x)];
  return v;
}

String _canon(Object? v) => jsonEncode(_enc(v));

/// One request leg: [from] packs, the pack crosses as JSON, [to] unpacks.
List<Map<String, dynamic>> _cross(FollowWire from, FollowWire to, List<Map<String, dynamic>> rows) =>
    to.unpack(jsonDecode(jsonEncode(from.pack(rows))));

void main() {
  test('LAG-6 hand-off: revived bytes stay bytes', () {
    final row = <String, dynamic>{'commit': _bytes(32, 1), 'proof': _bytes(14433, 1)};
    final again = followReviveForTest(row) as Map;
    expect(again['commit'], isA<Uint8List>());
    expect(again['proof'], isA<Uint8List>(), reason: 'a list of 14433 numbers is walked value by value at every later step');
    expect(again['proof'], row['proof']);
    expect(identical(again, row), isFalse, reason: 'the row map is still a copy');
  });

  test('LAG-6 hand-off: named rows are the rows the full hand-off gives; a row travels once, its proof bytes once', () {
    final ui = FollowWire('e'), worker = FollowWire('e');
    final rows = [for (var i = 0; i < 40; i++) _note(i)];
    final first = ui.pack(rows);
    final wire1 = jsonEncode(first);
    final got = worker.unpack(jsonDecode(wire1));
    expect(_canon(got), _fullWay(rows));
    expect(ui.lastFull, 40);
    expect(worker.lastFull, 40);
    ui.endRound();
    worker.endRound();

    // The same book again: every row is named, nothing is carried.
    final second = jsonEncode(ui.pack(rows));
    expect(ui.lastFull, 0);
    expect(ui.lastNamed, 40);
    expect(second.length, lessThan(40 * 80 + 200), reason: 'a named row is its key');
    expect(_canon(worker.unpack(jsonDecode(second))), _fullWay(rows));
    ui.endRound();
    worker.endRound();

    // A row changed in place is a new row; its proof bytes do not travel again.
    rows[7]['spent'] = true;
    rows[7]['spendTag'] = 'ab' * 32;
    final third = ui.pack(rows);
    expect(ui.lastFull, 1);
    expect(ui.lastNamed, 39);
    expect(third.containsKey('blobs'), isFalse, reason: 'the proof bytes are held under their hash');
    final got3 = worker.unpack(jsonDecode(jsonEncode(third)));
    expect(got3[7]['spent'], isTrue);
    expect(_canon(got3), _fullWay(rows));
    ui.endRound();
    worker.endRound();

    // The answer leg uses the same kept rows: the worker names what the UI sent.
    final back = _cross(worker, ui, [for (final r in got3) Map<String, dynamic>.from(r)]);
    expect(worker.lastFull, 0);
    expect(_canon(back), _fullWay(rows));

    // A row removed, another added, the order changed.
    final next = [rows[3], _note(99), ...rows.sublist(10, 20)];
    expect(_canon(_cross(ui, worker, next)), _fullWay(next));
    expect(ui.lastFull, 1);
  });

  test('LAG-6 hand-off: rows neither side named for two rounds are dropped on both, and travel again in full', () {
    final ui = FollowWire('e'), worker = FollowWire('e');
    final rows = [for (var i = 0; i < 6; i++) _note(i)];
    _cross(ui, worker, rows);
    ui.endRound();
    worker.endRound();
    final few = rows.sublist(0, 2);
    for (var round = 0; round < 3; round++) {
      expect(_canon(_cross(ui, worker, few)), _fullWay(few));
      ui.endRound();
      worker.endRound();
    }
    expect(ui.heldRows, 2);
    expect(worker.heldRows, 2);
    expect(ui.heldBlobs, 2);
    expect(worker.heldBlobs, 2);
    final packed = ui.pack(rows);
    expect(ui.lastFull, 4);
    expect((packed['blobs'] as Map).length, 4, reason: 'dropped proof bytes travel again');
    expect(_canon(worker.unpack(jsonDecode(jsonEncode(packed)))), _fullWay(rows));
  });

  test('LAG-6 hand-off: a name the receiver does not hold, a row that is not its key, and kept rows that differ are refused', () {
    final rows = [for (var i = 0; i < 5; i++) _note(i)];
    // The receiver lost its kept rows (a new worker).
    final ui = FollowWire('e'), worker = FollowWire('e');
    _cross(ui, worker, rows);
    final named = jsonDecode(jsonEncode(ui.pack(rows)));
    expect(() => FollowWire('e').unpack(named), throwsA(isA<FollowWireMiss>()));

    // A carried row whose content is not what its key was made from.
    final ui2 = FollowWire('e');
    final packed = jsonDecode(jsonEncode(ui2.pack(rows))) as Map<String, dynamic>;
    ((packed['rows'] as List).first as Map)['v']['nanos'] = 1;
    expect(() => FollowWire('e').unpack(packed), throwsA(isA<FollowWireMiss>()));

    // The two sides hold different rows under one key: the digest of the
    // sender's rows as they are now is not the receiver's.
    expect(worker.debugCorruptFirst('spent', true), isTrue);
    expect(() => worker.unpack(named), throwsA(predicate((e) => e is FollowWireMiss && e.what == 'digest')));
  });
}
