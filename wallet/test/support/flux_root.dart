// r46c CA P3-6: the wallet refuses an anchor row that names no root. A fake
// node therefore names, for each anchor row, the root of the tree over the
// leaves it serves, as the node does (the same tree the prover builds).

import 'dart:typed_data';

import 'package:shear_wallet/shear_fs1.dart';

Uint8List? _bytes32(Object? v) {
  if (v is Uint8List) return v.length == 32 ? v : null;
  if (v is List<int>) return v.length == 32 ? Uint8List.fromList(v) : null;
  if (v is! String || v.length != 64) return null;
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    final b = int.tryParse(v.substring(i * 2, i * 2 + 2), radix: 16);
    if (b == null) return null;
    out[i] = b;
  }
  return out;
}

final Map<String, String?> _rootCache = {};

/// The root over the first [n] leaves of the columns [pubs] and [commits]
/// (bytes or hex), 64 hex. Null when the columns do not hold [n] whole
/// leaves, or the prover library is not built on this host.
String? fluxRootHex(Object? pubs, Object? commits, Object? n) {
  if (pubs is! List || commits is! List || n is! int) return null;
  if (n < 1 || pubs.length < n || commits.length < n) return null;
  final notes = Uint8List(n * kFs1NoteBytes);
  for (var i = 0; i < n; i++) {
    final p = _bytes32(pubs[i]);
    final c = _bytes32(commits[i]);
    if (p == null || c == null) return null;
    notes.setRange(i * kFs1NoteBytes, i * kFs1NoteBytes + 32, p);
    notes.setRange(i * kFs1NoteBytes + 32, (i + 1) * kFs1NoteBytes, c);
  }
  final key = String.fromCharCodes(notes);
  return _rootCache.putIfAbsent(key, () {
    // r46e: this build is the stand-in node's, not the wallet's. A test that
    // counts the wallet's own tree appends (debugFs1TreeAppendThreads) must
    // not see it, or a wallet that appended nothing would still pass.
    final seen = debugFs1TreeAppendThreads;
    debugFs1TreeAppendThreads = null;
    try {
      return fs1RootHexOf(notes);
    } finally {
      debugFs1TreeAppendThreads = seen;
    }
  });
}

/// The anchor rows of [anchors], each with the root over the first `n`
/// leaves of [pubs] and [commits]. A row that already names a root keeps it
/// (a test's wrong root stays wrong); a row whose leaves are not served gets
/// none, and the wallet refuses it.
List<Object?> fluxAnchorsWithRoots(Object? anchors, Object? pubs, Object? commits) {
  if (anchors is! List) return const <Object?>[];
  return [
    for (final row in anchors)
      if (row is Map && !row.containsKey('jroot'))
        () {
          final root = fluxRootHex(pubs, commits, row['n']);
          return <String, dynamic>{
            for (final e in row.entries) e.key.toString(): e.value,
            if (root != null) 'jroot': root,
          };
        }()
      else
        row,
  ];
}

/// [flux] as a node serves it: every anchor row names the root of the leaves
/// this answer holds. For a fake whose answer is the whole set.
Map<String, dynamic> fluxWithRoots(Map<String, dynamic> flux) {
  if (flux['anchors'] is! List) return flux;
  return <String, dynamic>{
    ...flux,
    'anchors': fluxAnchorsWithRoots(flux['anchors'], flux['pubs'], flux['commits']),
  };
}
