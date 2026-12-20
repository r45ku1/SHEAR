// Shared vector: crypto/vectors/qr_wallet_core.json, made from crypto/qr by
// crypto/vectors/qr_wallet_core.mjs and checked by crypto/qr_wallet_core_vectors.test.js.
// The wallet core on the new chain makes the same bytes as the chain: every hash domain, the
// wallet keys, notes, nullifiers, claim keys and the note tree.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/qr_wallet_core.json', 'crypto/vectors/qr_wallet_core.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/qr_wallet_core.json not found');
}

Uint8List _b(Object? h) {
  final s = h as String;
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final v = _vector();

  test('every hash domain gives the chain\'s digest and refuses a wrong length', () {
    final suite = (v['suite'] as List).cast<Map<String, dynamic>>();
    expect(suite.length, greaterThan(60));
    for (final c in suite) {
      final name = c['name'] as String;
      expect(qrDomainByte(name), c['byte'], reason: name);
      expect(_h(qrH(name, [_b(c['input'])])), c['digest'], reason: name);
    }
    expect(() => qrH('sk', [Uint8List(31)]), throwsA(isA<QrError>()));
    expect(() => qrH('nope', [Uint8List(0)]), throwsA(isA<QrError>()));
  });

  test('wallet keys, addresses and claim keys from a seed', () {
    for (final w in (v['wallets'] as List).cast<Map<String, dynamic>>()) {
      final seed = _b(w['seed']);
      final keys = QrWalletKeys.fromSeed(seed);
      expect(_h(keys.sk), w['sk']);
      expect(_h(keys.nk), w['nk']);
      for (final a in (w['addresses'] as List).cast<Map<String, dynamic>>()) {
        final addr = keys.address(a['index'] as int);
        expect(_h(addr.d), a['d']);
        expect(_h(addr.addr), a['addr']);
      }
      for (final c in (w['claimKeys'] as List).cast<Map<String, dynamic>>()) {
        final cks = qrClaimKeySecret(keys.sk, c['index'] as int);
        expect(_h(cks), c['cks']);
        expect(_h(qrClaimKeyTag(cks)), c['tag']);
      }
    }
    expect(() => QrWalletKeys.fromSeed(Uint8List(31)), throwsA(isA<QrError>()));
  });

  test('asset tags, notes, nullifiers and output rho', () {
    final asset = v['asset'] as Map<String, dynamic>;
    expect(_h(qrSheAsset), asset['she']);
    for (final a in (asset['names'] as List).cast<Map<String, dynamic>>()) {
      expect(_h(qrAssetTag(a['name'] as String)), a['tag']);
    }
    expect(() => qrAssetTag(''), throwsA(isA<QrError>()));
    expect(() => qrAssetTag('a' * 65), throwsA(isA<QrError>()));
    final nk = QrWalletKeys.fromSeed(_b((v['wallets'] as List)[1]['seed'])).nk;
    for (final n in (v['notes'] as List).cast<Map<String, dynamic>>()) {
      final cm = qrNoteCommit(
        value: BigInt.parse(n['value'] as String),
        asset: _b(n['asset']),
        addr: _b(n['addr']),
        rho: _b(n['rho']),
        r: _b(n['r']),
      );
      expect(_h(cm), n['cm']);
      expect(_h(qrNullifier(nk, _b(n['rho']))), n['nf']);
    }
    expect(
      () => qrNoteCommit(value: BigInt.one << 64, asset: qrSheAsset, addr: Uint8List(48), rho: Uint8List(48), r: Uint8List(32)),
      throwsA(isA<QrError>()),
    );
    final notes = (v['notes'] as List).cast<Map<String, dynamic>>();
    for (final r in (v['rhos'] as List).cast<Map<String, dynamic>>()) {
      expect(_h(qrOutputRho(_b(notes[1]['nf']), _b(notes[2]['nf']), r['i'] as int)), r['rho']);
    }
    expect(() => qrOutputRho(Uint8List(48), Uint8List(48), 2), throwsA(isA<QrError>()));
  });

  test('share commitments, claim leaves, claim nullifiers and claim rho', () {
    final c = v['claims'] as Map<String, dynamic>;
    final cks = _b(c['cks']);
    final tag = _b(c['tag']);
    for (final s in (c['shares'] as List).cast<Map<String, dynamic>>()) {
      final commitment = qrShareCommit(tag, _b(s['s']));
      expect(_h(commitment), s['commitment']);
      expect(_h(qrClaimLeaf(commitment, BigInt.parse(s['amount'] as String))), s['leaf']);
      expect(_h(qrClaimNullifier(cks, _b(s['s']))), s['nf']);
    }
    final rho = c['claimRho'] as Map<String, dynamic>;
    expect(_h(qrClaimOutputRho((rho['nfs'] as List).map(_b).toList())), rho['rho']);
    expect(() => qrClaimOutputRho([Uint8List(48)]), throwsA(isA<QrError>()));
  });

  test('the note tree: every root, a root with more, paths, generations', () {
    final t = v['tree'] as Map<String, dynamic>;
    expect(qrTreeDepth, t['depth']);
    expect(_h(qrEmptyRoot()), t['empty']);
    final leaves = (t['leaves'] as List).map(_b).toList();
    final roots = (t['roots'] as List).cast<String>();
    final paths = (t['paths'] as List).cast<Map<String, dynamic>>();
    final marked = {for (final p in paths) p['index'] as int};
    final tree = QrNoteTree();
    expect(_h(tree.root()), roots[0]);
    for (var i = 0; i < leaves.length; i++) {
      expect(tree.append(leaves[i], mark: marked.contains(i)), i);
      expect(_h(tree.root()), roots[i + 1], reason: 'root after ${i + 1} leaves');
    }
    for (final p in paths) {
      final siblings = tree.path(p['index'] as int);
      expect(siblings.map(_h).toList(), (p['siblings'] as List).cast<String>(), reason: 'path of ${p['index']}');
      expect(_h(qrPathRoot(leaves[p['index'] as int], p['index'] as int, siblings)), roots.last);
    }
    expect(() => tree.path(3), throwsA(isA<QrError>()), reason: 'a leaf the wallet did not mark has no path');

    final rw = t['rootWith'] as Map<String, dynamic>;
    final part = QrNoteTree();
    for (final cm in leaves.take(rw['size'] as int)) {
      part.append(cm);
    }
    final before = _h(part.root());
    expect(_h(part.rootWith((rw['more'] as List).map(_b).toList())), rw['root']);
    expect(_h(part.root()), before, reason: 'rootWith changes nothing');

    for (final g in (t['generations'] as List).cast<Map<String, dynamic>>()) {
      expect(qrGenerationOf(g['index'] as int), g['generation']);
    }
  });

  test('a marked path made at an earlier size matches the chain\'s path at that size', () {
    final t = v['tree'] as Map<String, dynamic>;
    final leaves = (t['leaves'] as List).map(_b).toList();
    for (final p in (t['pastPaths'] as List).cast<Map<String, dynamic>>()) {
      final index = p['index'] as int;
      final tree = QrNoteTree();
      for (var i = 0; i < (p['size'] as int); i++) {
        tree.append(leaves[i], mark: i == index);
      }
      expect(tree.path(index).map(_h).toList(), (p['siblings'] as List).cast<String>());
    }
  });

  test('a snapshot taken before a block brings the tree and its paths back after a reorg', () {
    final leaves = ((v['tree'] as Map<String, dynamic>)['leaves'] as List).map(_b).toList();
    final roots = ((v['tree'] as Map<String, dynamic>)['roots'] as List).cast<String>();
    final tree = QrNoteTree();
    for (var i = 0; i < 40; i++) {
      tree.append(leaves[i], mark: i == 5);
    }
    final snap = tree.snapshot();
    final pathAt40 = tree.path(5).map(_h).toList();
    for (var i = 40; i < 70; i++) {
      tree.append(leaves[i], mark: i == 64);
    }
    tree.restore(snap);
    expect(tree.size, 40);
    expect(_h(tree.root()), roots[40]);
    expect(tree.path(5).map(_h).toList(), pathAt40);
    expect(() => tree.path(64), throwsA(isA<QrError>()));
    for (var i = 40; i < 70; i++) {
      tree.append(leaves[i]);
    }
    expect(_h(tree.root()), roots[70]);
  });

  test('a saved tree loads back to the same roots and paths', () {
    final leaves = ((v['tree'] as Map<String, dynamic>)['leaves'] as List).map(_b).toList();
    final tree = QrNoteTree();
    for (var i = 0; i < 50; i++) {
      tree.append(leaves[i], mark: i == 2 || i == 33);
    }
    final loaded = QrNoteTree.decode(tree.encode());
    expect(_h(loaded.root()), _h(tree.root()));
    expect(loaded.path(33).map(_h).toList(), tree.path(33).map(_h).toList());
    for (var i = 50; i < 70; i++) {
      tree.append(leaves[i]);
      loaded.append(leaves[i]);
    }
    expect(loaded.path(2).map(_h).toList(), tree.path(2).map(_h).toList());
    final bad = tree.encode()..[0] ^= 1;
    expect(() => QrNoteTree.decode(bad), throwsA(isA<QrError>()));
  });
}
