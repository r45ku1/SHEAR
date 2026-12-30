// A wallet file written before 11.3.3 holds every note, its path and every lock again in each of its about 65
// kept states (qr_wallet_ledger.dart, QrLedgerSnapshot). Read as they are, each of those copies is proved anew:
// 400 notes took 7 seconds to open, 2,000 took 35. Here, before anything is proved, a kept state whose copy says
// word for word what the file's own ledger says of that block gets the form without the copy. The ledger's words
// are proved when it is read, so nothing goes unproved. A state that says anything else is left as it is and is
// proved in full. Nothing of the wallet's keys is needed for it.
import 'qr_tree.dart' show qrTreeDepth;

/// `state` as the wallet file holds it, its kept states without what is word for word the ledger's.
Map<String, dynamic> qrLeanState(Map<String, dynamic> state) {
  final ledger = state['ledger'], snaps = state['snaps'];
  if (ledger is! Map || snaps is! Map) return state;
  final notes = _Own.of(ledger['notes'], ledger['tree']);
  final book = ledger['lockBook'];
  final locks = book is Map ? _Own.of(book['locks'], book['tree']) : null;
  if (notes == null || locks == null) return state;
  return {
    ...state,
    'snaps': {for (final e in snaps.entries) '${e.key}': _lean(e.value, notes, locks)},
  };
}

Object? _lean(Object? snap, _Own notes, _Own locks) {
  // Only a light one: a whole one holds the chain's lists as well, and is read as it is.
  if (snap is! Map || !snap.containsKey('creditCount') || snap.containsKey('noteCount')) return snap;
  final book = snap['lockBook'], height = snap['height'];
  if (book is! Map || book.containsKey('lockCount') || height is! int) return snap;
  if (!notes.says(snap['notes'], snap['tree'], height) || !locks.says(book['locks'], book['tree'], height)) return snap;
  Map<String, Object?> bare(Object? tree) => {...(tree as Map).cast<String, Object?>(), 'marks': const <String, Object?>{}};
  return <String, Object?>{
    for (final e in snap.entries)
      if (e.key == 'notes')
        'noteCount': (e.value as List).length
      else if (e.key == 'tree')
        'tree': bare(e.value)
      else if (e.key == 'lockBook')
        'lockBook': <String, Object?>{
          for (final b in book.entries)
            if (b.key == 'locks')
              'lockCount': (b.value as List).length
            else if (b.key == 'tree')
              'tree': bare(b.value)
            else
              '${b.key}': b.value,
        }
      else
        '${e.key}': e.value,
  };
}

// What the ledger of the file says of its notes (or its locks), and the paths it keeps.
class _Own {
  _Own(this.list, this.marks, this.size);
  final List<Map<Object?, Object?>> list;
  final Map<Object?, Object?> marks;
  final int size;

  static _Own? of(Object? list, Object? tree) {
    if (list is! List || tree is! Map || list.any((x) => x is! Map || x['height'] is! int || x['position'] is! int)) return null;
    final marks = tree['marks'], size = tree['size'];
    return marks is Map && size is int ? _Own(list.cast<Map<Object?, Object?>>(), marks, size) : null;
  }

  // Whether `then` and the paths of `tree` are, word for word, these up to block `height`: the first ones of the
  // list and all of that height, spent only where the spend is not above it, and for each unspent there the path
  // this one's gives at that size.
  bool says(Object? then, Object? tree, int height) {
    if (then is! List || tree is! Map) return false;
    final size = tree['size'], paths = tree['marks'];
    if (size is! int || size > this.size || paths is! Map || then.length > list.length) return false;
    if (then.length < list.length && (list[then.length]['height'] as int) <= height) return false;
    for (var i = 0; i < then.length; i++) {
      final a = list[i], b = then[i];
      if (b is! Map || (a['height'] as int) > height) return false;
      final at = a['spentAt'];
      final spent = at is int && at <= height;
      for (final k in {...a.keys, ...b.keys}) {
        if (k == 'spentAt' || k == 'spentIn') {
          if (b[k] != (spent ? a[k] : null)) return false;
        } else if (!_same(a[k], b[k])) {
          return false;
        }
      }
      if (!spent && !_path(a['position'] as int, paths, size)) return false;
    }
    return true;
  }

  // As QrNoteTree.cut has it: a left sibling is known from the start, a right one once the tree held it whole.
  bool _path(int position, Map<Object?, Object?> paths, int size) {
    final now = marks['$position'], then = paths['$position'];
    if (position >= size || now is! List || then is! List || now.length != qrTreeDepth || then.length != qrTreeDepth) return false;
    for (var l = 0; l < qrTreeDepth; l++) {
      final known = (position >> l).isOdd || (((position >> l) + 2) << l) <= size;
      if (then[l] != (known ? now[l] : null)) return false;
    }
    return true;
  }

  // A lock's `cast` is a list of two; everything else is one word.
  static bool _same(Object? a, Object? b) {
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
      return true;
    }
    return a == b;
  }
}
