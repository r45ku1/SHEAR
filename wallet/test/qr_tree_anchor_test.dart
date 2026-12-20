// A note's path under an anchor: the tree as it was at an earlier size (crypto/vectors/
// qr_tree_anchor.mjs makes the vector with the chain's own tree). The wallet keeps the tree's
// frontier at each size an anchor may name and gives the root and the path at that size.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_tree.dart';

Uint8List _hex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String _str(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final v = jsonDecode(File('../crypto/vectors/qr_tree_anchor.json').readAsStringSync()) as Map<String, dynamic>;
  final leaves = [for (final s in v['leaves'] as List) _hex(s as String)];
  final marked = {for (final i in v['marked'] as List) i as int};
  final cases = (v['cases'] as List).cast<Map<String, dynamic>>();

  test('the root and a marked note\'s path at every earlier size match the chain\'s tree', () {
    final tree = QrNoteTree();
    final at = <int, QrTreeFrontier>{};
    for (var i = 0; i < leaves.length; i++) {
      tree.append(leaves[i], mark: marked.contains(i));
      at[tree.size] = tree.frontier();
    }
    expect(cases.length, 60);
    for (final c in cases) {
      final f = at[c['size'] as int]!;
      expect(_str(tree.rootAt(f)), c['root'], reason: 'root at ${c['size']}');
      final path = tree.pathAt(c['index'] as int, f);
      expect([for (final s in path) _str(s)], c['siblings'], reason: 'path of ${c['index']} at ${c['size']}');
    }
  });

  test('a frontier is saved and read back, and one that is not a frontier is refused', () {
    final tree = QrNoteTree();
    for (var i = 0; i < 13; i++) {
      tree.append(leaves[i], mark: i == 4);
    }
    final f = tree.frontier();
    final back = QrTreeFrontier.fromJson(jsonDecode(jsonEncode(f.toJson())));
    expect(back.size, 13);
    for (var i = 13; i < leaves.length; i++) {
      tree.append(leaves[i]);
    }
    final want = cases.firstWhere((c) => c['size'] == 13 && c['index'] == 4);
    expect([for (final s in tree.pathAt(4, back)) _str(s)], want['siblings']);
    expect(() => QrTreeFrontier.fromJson({'size': 13, 'left': []}), throwsA(anything));
    expect(() => tree.pathAt(40, back), throwsA(anything), reason: 'a note the anchor does not hold has no path under it');
    expect(() => tree.pathAt(5, back), throwsA(anything), reason: 'an unmarked note has no kept path');
  });
}
