// Shared vector: crypto/vectors/mine_base_v1.json, checked by
// crypto/mine_base_vector.test.js. R01a: the wallet makes the same 128
// certificate bytes as the node code, from the same seed, for the one-time
// key and the spend key.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_mine_base.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/mine_base_v1.json', 'crypto/vectors/mine_base_v1.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/mine_base_v1.json not found');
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
  final name = vector['name'] as String;
  final seed = _bytes(vector['spendSeed'] as String);
  final shared = _bytes(vector['shared'] as String);
  final cases = (vector['cases'] as List).cast<Map<String, dynamic>>();

  test('the vector has both signers and the seed\'s own base', () {
    expect(cases.map((c) => c['signer']).toList(), ['one-time', 'spend']);
    expect(_hex(admitBaseBytes(seed)), vector['base']);
  });

  for (final c in cases) {
    test('${c['signer']}: the wallet signs these exact bytes and accepts them', () {
      final entry = mineBaseCertificate(
        spendSeed: seed,
        name: name,
        shared: c['signer'] == 'one-time' ? shared : null,
      );
      expect(entry, isNotNull);
      expect(_hex(entry!), c['entry']);
      expect(_hex(entry.sublist(0, 32)), c['ownerPub']);
      final got = verifyMineBaseCertificate(_bytes(c['entry'] as String), name);
      expect(got, isNotNull);
      expect(_hex(got!.dest20), c['dest20']);
      expect(_hex(got.base), vector['base']);
      expect(_hex(mineBaseMessage(name, got.dest20, got.base)!), c['message']);
      expect(verifyMineBaseCertificate(_bytes(c['entry'] as String), 'shear-testnet-v12'), isNull);
    });
  }
}
