// The wallet core on the new chain: the wallet's copy of the note tree (docs/qr/QR-DESIGN.md,
// section 4; crypto/qr/tree.js). The chain's tree is one append-only binary hash tree of depth 40
// of every note commitment. A wallet does not keep every node: it keeps the frontier (the last
// finished left node of each level), which gives the root after any number of appends, and, for
// each of its own notes (marked when appended), the path the spend proof needs, kept current as
// later notes arrive. Roots and paths are byte for byte the chain's (test/qr_core_vector_test.dart).
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha384;

import 'qr_suite.dart';

const int qrTreeDepth = 40;
const int qrGenerationDepth = 34;
const int qrGenerationNotes = 1 << qrGenerationDepth;
const int _capacity = 1 << qrTreeDepth;

final List<Uint8List> _empty = () {
  final e = <Uint8List>[qrH('emptyLeaf', const [])];
  for (var l = 1; l <= qrTreeDepth; l++) {
    e.add(qrH('node', [e[l - 1], e[l - 1]]));
  }
  return List<Uint8List>.unmodifiable(e);
}();

Uint8List qrEmptyRoot() => _empty[qrTreeDepth];

Uint8List _node(Uint8List a, Uint8List b) => qrH('node', [a, b]);

/// The generation (2^34 notes) that holds the note at `index`.
int qrGenerationOf(int index) {
  if (index < 0 || index >= _capacity) throw QrError('qr_tree_index');
  return index ~/ qrGenerationNotes;
}

/// The root a path leads to, as the spend proof checks it.
Uint8List qrPathRoot(Uint8List cm, int index, List<Uint8List> siblings) {
  qrNeed48(cm, 'cm');
  if (index < 0 || index >= _capacity) throw QrError('qr_tree_index');
  if (siblings.length != qrTreeDepth) throw QrError('qr_tree_path');
  var node = cm;
  for (var l = 0, i = index; l < qrTreeDepth; l++, i >>= 1) {
    final s = qrNeed48(siblings[l], 'sibling');
    node = i.isEven ? _node(node, s) : _node(s, node);
  }
  return node;
}

Uint8List _treeNode(List<Uint8List> leaves, int size, int level, int index, Map<int, Uint8List> memo) {
  final first = index << level;
  if (first >= size) return _empty[level];
  final key = (level << 40) + index;
  final hit = memo[key];
  if (hit != null) return hit;
  final Uint8List node;
  if (level == 0) {
    node = qrNeed48(leaves[index], 'cm');
  } else {
    node = _node(
      _treeNode(leaves, size, level - 1, index * 2, memo),
      _treeNode(leaves, size, level - 1, index * 2 + 1, memo),
    );
  }
  memo[key] = node;
  return node;
}

/// The root of the tree that holds only the first [size] leaves.
Uint8List qrTreeRootAt(List<Uint8List> leaves, int size) {
  if (size < 0 || size > leaves.length) throw QrError('qr_tree_size');
  if (size == 0) return qrEmptyRoot();
  return _treeNode(leaves, size, qrTreeDepth, 0, <int, Uint8List>{});
}

/// The siblings of [index] in the tree that holds only the first [size] leaves.
List<Uint8List> qrTreePathAt(List<Uint8List> leaves, int index, int size) {
  if (size < 0 || size > leaves.length) throw QrError('qr_tree_size');
  if (index < 0 || index >= size) throw QrError('qr_tree_index');
  final memo = <int, Uint8List>{};
  final siblings = <Uint8List>[];
  var at = index;
  for (var level = 0; level < qrTreeDepth; level++) {
    final sibling = at.isEven ? at + 1 : at - 1;
    siblings.add(_treeNode(leaves, size, level, sibling, memo));
    at >>= 1;
  }
  return siblings;
}

/// A saved state of the tree (size, frontier, paths), to go back to after a reorg.
class QrTreeSnapshot {
  QrTreeSnapshot._(this._size, this._left, this._marks);
  final int _size;
  final List<Uint8List?> _left;
  final Map<int, List<Uint8List?>> _marks;

  /// The wallet file's form: hex digests, null where a node is not known yet.
  Map<String, Object?> toJson() => {
        'size': _size,
        'left': [for (final x in _left) x == null ? null : qrHexOf(x)],
        'marks': {for (final e in _marks.entries) '${e.key}': [for (final x in e.value) x == null ? null : qrHexOf(x)]},
      };

  /// Read back from [toJson]; what is not that form is refused (qr_state_shape). The frontier a
  /// size needs is there; whether it is the chain's is for the next block's note root to show.
  factory QrTreeSnapshot.fromJson(Object? j) {
    if (j is! Map) throw QrError('qr_state_shape');
    final size = j['size'];
    final left = j['left'];
    final marks = j['marks'];
    if (size is! int || size < 0 || size > _capacity || left is! List || left.length != qrTreeDepth || marks is! Map) throw QrError('qr_state_shape');
    List<Uint8List?> nodes(List<Object?> list) => [for (final x in list) x == null ? null : qrHexBytes(x, 48)];
    final l = nodes(left);
    for (var k = 0; k < qrTreeDepth; k++) {
      if ((size >> k).isOdd && l[k] == null) throw QrError('qr_state_shape');
    }
    final m = <int, List<Uint8List?>>{};
    for (final e in marks.entries) {
      final at = int.tryParse('${e.key}');
      final v = e.value;
      if (at == null || at < 0 || at >= size || '$at' != e.key || v is! List || v.length != qrTreeDepth) throw QrError('qr_state_shape');
      m[at] = nodes(v);
    }
    return QrTreeSnapshot._(size, l, m);
  }
}

/// The tree's frontier at one size: the last finished node of even index at each level. With it
/// the root at that size, and a kept path as it was at that size, can be worked out later, when
/// the tree has grown. A spend proves its notes under an anchor, which is such an earlier size.
class QrTreeFrontier {
  QrTreeFrontier._(this.size, this._left);
  final int size;
  final List<Uint8List?> _left;

  Map<String, Object?> toJson() => {
        'size': size,
        'left': [for (final n in _left) n == null ? null : n.map((b) => b.toRadixString(16).padLeft(2, '0')).join()],
      };

  /// Read back from [toJson]. A frontier that cannot be one of a tree of that size is refused.
  factory QrTreeFrontier.fromJson(Object? j) {
    if (j is! Map) throw QrError('qr_state_shape');
    final size = j['size'];
    final left = j['left'];
    if (size is! int || size < 0 || size > _capacity || left is! List || left.length != qrTreeDepth) throw QrError('qr_state_shape');
    final out = List<Uint8List?>.filled(qrTreeDepth, null);
    for (var l = 0; l < qrTreeDepth; l++) {
      final s = left[l];
      if (s == null) {
        if ((size >> l).isOdd) throw QrError('qr_state_shape');
        continue;
      }
      if (s is! String || !RegExp(r'^[0-9a-f]{96}$').hasMatch(s)) throw QrError('qr_state_shape');
      out[l] = Uint8List.fromList([for (var i = 0; i < 96; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
    }
    return QrTreeFrontier._(size, out);
  }
}

class QrNoteTree {
  int _size = 0;
  // _left[l]: the last finished node of even index at level l.
  List<Uint8List?> _left = List<Uint8List?>.filled(qrTreeDepth, null);
  // For each marked position p: sibling l, once known. A left sibling (p >> l odd) is known when
  // p is appended; a right one when its subtree is full. A right sibling that is part filled or
  // empty is worked out from the frontier when the path is asked for.
  Map<int, List<Uint8List?>> _marks = {};

  int get size => _size;
  Iterable<int> get marked => _marks.keys;

  /// Append a commitment; with mark, keep its path. Returns its position.
  int append(Uint8List cm, {bool mark = false}) {
    qrNeed48(cm, 'cm');
    final index = _size;
    if (index >= _capacity) throw QrError('qr_tree_full');
    var node = Uint8List.fromList(cm);
    for (var l = 0; l < qrTreeDepth; l++) {
      final j = index >> l;
      // node is the finished node (l, j): it is the right sibling of a marked p with p >> l == j - 1.
      if (j.isOdd) {
        for (final e in _marks.entries) {
          if ((e.key >> l) == j - 1) e.value[l] = node;
        }
        node = _node(_left[l]!, node);
      } else {
        _left[l] = node;
        break;
      }
    }
    _size = index + 1;
    if (mark) {
      final sibs = List<Uint8List?>.filled(qrTreeDepth, null);
      for (var l = 0; l < qrTreeDepth; l++) {
        if ((index >> l).isOdd) sibs[l] = _left[l];
      }
      _marks[index] = sibs;
    }
    return index;
  }

  /// Stop keeping the path of a position (its note is spent).
  void unmark(int position) => _marks.remove(position);

  // acc[l]: the node (l, size >> l) of the tree as it is now; acc[40] is the root.
  List<Uint8List> _acc() => _accOf(_size, _left);

  // The same for the tree as it was at `size`, from its frontier then.
  static List<Uint8List> _accOf(int size, List<Uint8List?> left) {
    final acc = <Uint8List>[_empty[0]];
    for (var l = 0; l < qrTreeDepth; l++) {
      final j = size >> l;
      acc.add(j.isOdd ? _node(left[l]!, acc[l]) : _node(acc[l], _empty[l]));
    }
    return acc;
  }

  /// The frontier now: keep it to ask later for the root and paths at this size.
  QrTreeFrontier frontier() => QrTreeFrontier._(_size, List<Uint8List?>.of(_left));

  /// The root of the tree as it was at a kept frontier.
  Uint8List rootAt(QrTreeFrontier f) {
    if (f.size > _size) throw QrError('qr_tree_size');
    return _accOf(f.size, f._left)[qrTreeDepth];
  }

  /// The 40 siblings of a marked position in the tree as it was at a kept frontier.
  List<Uint8List> pathAt(int position, QrTreeFrontier f) {
    if (f.size > _size) throw QrError('qr_tree_size');
    if (position < 0 || position >= f.size) throw QrError('qr_tree_index');
    return _pathOf(position, f.size, _accOf(f.size, f._left));
  }

  Uint8List root() => _acc()[qrTreeDepth];

  /// The root with `more` appended. Changes nothing.
  Uint8List rootWith(List<Uint8List> more) {
    if (_size + more.length > _capacity) throw QrError('qr_tree_full');
    final copy = QrNoteTree()
      .._size = _size
      .._left = List<Uint8List?>.of(_left);
    for (final cm in more) {
      copy.append(cm);
    }
    return copy.root();
  }

  /// The 40 siblings of a marked position in the tree as it is now.
  List<Uint8List> path(int position) {
    return _pathOf(position, _size, _acc());
  }

  // A right sibling that was finished by `size` is the kept one (a node never changes once it
  // is finished); one that was part filled then is the frontier's node of that size.
  List<Uint8List> _pathOf(int position, int size, List<Uint8List> acc) {
    final sibs = _marks[position];
    if (sibs == null) throw QrError('qr_tree_unmarked');
    final out = <Uint8List>[];
    for (var l = 0; l < qrTreeDepth; l++) {
      final j = position >> l;
      if (j.isOdd) {
        out.add(sibs[l]!);
        continue;
      }
      final k = j + 1;
      if ((k << l) >= size) {
        out.add(_empty[l]);
      } else if (((k + 1) << l) <= size) {
        out.add(sibs[l]!);
      } else {
        out.add(acc[l]);
      }
    }
    return out;
  }

  QrTreeSnapshot snapshot() => QrTreeSnapshot._(_size, List<Uint8List?>.of(_left), {for (final e in _marks.entries) e.key: List<Uint8List?>.of(e.value)});

  void restore(QrTreeSnapshot s) {
    _size = s._size;
    _left = List<Uint8List?>.of(s._left);
    _marks = {for (final e in s._marks.entries) e.key: List<Uint8List?>.of(e.value)};
  }

  static const List<int> _magic = [0x51, 0x52, 0x54, 0x31]; // "QRT1"

  /// The tree as bytes for the wallet file: magic, size, frontier, marked paths, and a check.
  Uint8List encode() {
    final b = BytesBuilder();
    b.add(_magic);
    b.add(qrU64le(BigInt.from(_size)));
    void level(Uint8List? n) {
      if (n == null) {
        b.addByte(0);
      } else {
        b.addByte(1);
        b.add(n);
      }
    }

    _left.forEach(level);
    b.add(qrU32le(_marks.length));
    final positions = _marks.keys.toList()..sort();
    for (final p in positions) {
      b.add(qrU64le(BigInt.from(p)));
      _marks[p]!.forEach(level);
    }
    final body = b.toBytes();
    return Uint8List.fromList([...body, ...sha384.convert(body).bytes.sublist(0, 16)]);
  }

  static QrNoteTree decode(Uint8List bytes) {
    if (bytes.length < 4 + 8 + qrTreeDepth + 4 + 16) throw QrError('qr_tree_file');
    final body = bytes.sublist(0, bytes.length - 16);
    final check = sha384.convert(body).bytes.sublist(0, 16);
    for (var i = 0; i < 16; i++) {
      if (bytes[bytes.length - 16 + i] != check[i]) throw QrError('qr_tree_file');
    }
    for (var i = 0; i < 4; i++) {
      if (body[i] != _magic[i]) throw QrError('qr_tree_file');
    }
    final view = ByteData.sublistView(body);
    var at = 4;
    int u64() {
      if (at + 8 > body.length) throw QrError('qr_tree_file');
      final v = view.getUint64(at, Endian.little);
      at += 8;
      return v;
    }

    Uint8List? level() {
      if (at + 1 > body.length) throw QrError('qr_tree_file');
      final flag = body[at++];
      if (flag == 0) return null;
      if (flag != 1 || at + 48 > body.length) throw QrError('qr_tree_file');
      final n = Uint8List.fromList(body.sublist(at, at + 48));
      at += 48;
      return n;
    }

    final t = QrNoteTree();
    final size = u64();
    if (size < 0 || size > _capacity) throw QrError('qr_tree_file');
    t._size = size;
    t._left = [for (var l = 0; l < qrTreeDepth; l++) level()];
    for (var l = 0; l < qrTreeDepth; l++) {
      if ((size >> l).isOdd && t._left[l] == null) throw QrError('qr_tree_file');
    }
    if (at + 4 > body.length) throw QrError('qr_tree_file');
    final count = view.getUint32(at, Endian.little);
    at += 4;
    for (var i = 0; i < count; i++) {
      final p = u64();
      if (p < 0 || p >= size || t._marks.containsKey(p)) throw QrError('qr_tree_file');
      final sibs = [for (var l = 0; l < qrTreeDepth; l++) level()];
      for (var l = 0; l < qrTreeDepth; l++) {
        final j = p >> l;
        final need = j.isOdd || ((j + 2) << l) <= size;
        if (need && sibs[l] == null) throw QrError('qr_tree_file');
      }
      t._marks[p] = sibs;
    }
    if (at != body.length) throw QrError('qr_tree_file');
    return t;
  }
}
