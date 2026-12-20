// Shared vector: crypto/vectors/admit_key_v2.json, checked by
// crypto/admit_key_v2.test.js. R98: the wallet derives the same per-index
// admit bases and the same secret-delta keys as the JS code.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_ristretto.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/admit_key_v2.json', 'crypto/vectors/admit_key_v2.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/admit_key_v2.json not found');
}

Uint8List _bytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final vector = _vector();
  final seed = _bytes(vector['spendSeed'] as String);

  test('per-index bases', () {
    expect(_hex(admitBaseBytes(seed)), vector['legacyBase']);
    for (final b in (vector['bases'] as List).cast<Map<String, dynamic>>()) {
      expect(_hex(admitBaseBytesAt(seed, b['index'] as int)), b['base'], reason: 'index ${b['index']}');
    }
  });

  for (final c in (vector['cases'] as List).cast<Map<String, dynamic>>()) {
    test('secret delta, index ${c['index']}, kind ${c['kind']}', () {
      final note = <String, dynamic>{
        'kind': c['kind'],
        'noteCommit': _bytes(c['noteCommit'] as String),
        'commit': _bytes(c['commit'] as String),
      };
      expect(_hex(scalarBytes(admitDeltaV2(_bytes(c['shared'] as String), note))), c['delta2']);
      final x = ownAdmitScalar(seed, {
        ...note,
        'admitPub': _bytes(c['admitPub'] as String),
        'rEph': _bytes(c['rEph'] as String),
      }, receiveEnd: 2);
      expect(x, isNotNull);
      expect(_hex(scalarBytes(x!)), c['x']);
    });
  }
}
