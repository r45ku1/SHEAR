// Spendable incremental: the follow keeps the Spendable figure from what each
// block changed. A note's spent mark and its spender hold (reservedBy) are
// written by sends, merges, holds and the spent mark, often long after the
// note was looked up, so the Spendable index can only see them if every
// write goes through the ledger's one writer of each (_setSpent,
// _setReservedBy), which tells the note book the row changed.
//
// This source-text pin makes a missed write impossible rather than unlikely:
// no file under lib/ writes either field in place except the writers
// themselves and the rows listed here, each with the reason it cannot hide a
// change from the index.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _write = RegExp(
  r"""\[\s*['"](spent|reservedBy)['"]\s*\]\s*(=(?!=)|\?\?=)"""
  r"""|\.remove\(\s*['"](spent|reservedBy)['"]\s*\)"""
  r"""|\.putIfAbsent\(\s*['"](spent|reservedBy)['"]"""
  r"""|\.update\(\s*['"](spent|reservedBy)['"]""",
);

/// file -> trimmed line (with its comment) -> why it may write in place.
/// Each listed line must occur exactly once: a copy of a writer line at
/// another site is a write the index cannot see.
const _allowed = <String, Map<String, String>>{
  'shear_ledger.dart': {
    "n['spent'] = spent; // the one spent writer": '_setSpent',
    "n.remove('reservedBy'); // the one hold writer": '_setReservedBy',
    "n['reservedBy'] = key; // the one hold writer": '_setReservedBy',
    "final bare = Map<String, dynamic>.from(n)..remove('reservedBy');": 'a copy, not a book row',
    "final bare = Map<String, dynamic>.from(spendNote!)..remove('reservedBy');": 'a copy, not a book row',
  },
};

void main() {
  test('Spendable incremental: no file under lib/ writes a spent mark or a spender hold in place but the routed writers', () {
    final lib = Directory('lib');
    expect(lib.existsSync(), isTrue, reason: 'run from wallet/');
    final found = <String>[];
    final used = <String, int>{};
    for (final f in lib.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final name = f.uri.pathSegments.last;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final code = line.split('//').first;
        if (!_write.hasMatch(code)) continue;
        final why = _allowed[name]?[line.trim()];
        if (why != null) {
          final k = '$name: ${line.trim()}';
          used[k] = (used[k] ?? 0) + 1;
          continue;
        }
        found.add('$name:${i + 1}: ${line.trim()}');
      }
    }
    expect(found, isEmpty, reason: 'route these through _setSpent / _setReservedBy:\n${found.join('\n')}');
    final listed = {for (final e in _allowed.entries) for (final l in e.value.keys) '${e.key}: $l'};
    expect(listed.difference(used.keys.toSet()), isEmpty, reason: 'allow-list rows no longer in the source: drop them');
    final twice = [for (final e in used.entries) if (e.value != 1) '${e.key} (${e.value} times)'];
    expect(twice, isEmpty, reason: 'an allowed line at more than one site:\n${twice.join('\n')}');
  });

  // Each way a book row reaches the Spendable index's re-read list is listed
  // here with the test that fails without it. A feed with no such test is
  // work per block that nothing needs: it is not added, or it is given a test.
  test('Spendable incremental: the note book tells the index of a changed row only through the listed feeds', () {
    const feeds = <String, (int, String)>{
      '_spendDirty.add(n);': (2, 'touch, called by the routed writers; and a new or replaced row (every test)'),
      '_notes.touch(row);': (1, 'a kept row overlaid in place on an installed book (adopt_sync_slice_test.dart)'),
      '_spendDirty.addAll(out);': (1, 'a lookup (cases: a held note proven in place by its commit)'),
      'if (was != spent) _notes.touch(n);': (1, 'the spent writer (cases: a legacy stuck note freed by the walk)'),
      'if (was != key) _notes.touch(n);': (1, 'the hold writer (GUI test: a hold released by the walk)'),
    };
    final feed = RegExp(r'_spendDirty\.(add|addAll)\(|(^|[^A-Za-z_])touch\(');
    final seen = <String, int>{};
    for (final line in File('lib/shear_ledger.dart').readAsLinesSync()) {
      final code = line.split('//').first;
      if (!feed.hasMatch(code) || code.contains('void touch(')) continue;
      seen[code.trim()] = (seen[code.trim()] ?? 0) + 1;
    }
    final want = {for (final e in feeds.entries) e.key: e.value.$1};
    expect(seen, want, reason: 'feeds of the Spendable re-read list differ from the tested ones');
  });
}
