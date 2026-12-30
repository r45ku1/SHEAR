// Wallet files of before every private code key was tried on every block (v11.3.0), made from what the
// wallet of today writes: for tests of what such a file does when it is opened.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:shear_wallet/qr/qr_suite.dart' show qrHexBytes, qrHexOf;
import 'package:shear_wallet/qr/qr_tree.dart' show qrTreeDepth;

/// A record of private codes with the tick "I never made a private code" of an earlier wallet: `record`
/// with bit 2 of its flags set (qr_private_codes.dart: "QPC1", birth u64, flags u8, ...), checksum made anew.
Uint8List testTickedCodes(Uint8List record) {
  final body = Uint8List.fromList(record.sublist(0, record.length - 16));
  body[12] |= 2;
  return Uint8List.fromList([...body, ...c.sha384.convert(body).bytes.sublist(0, 16)]);
}

/// `state` as every wallet up to v11.3.2 wrote it: each kept state with its own copy of the notes, their paths
/// and the locks of its block.
Map<String, dynamic> testOldForm(Map<String, dynamic> state) {
  final file = jsonDecode(jsonEncode(state)) as Map<String, dynamic>;
  final ledger = file['ledger'] as Map;
  List<Map<String, dynamic>> listAt(Object? all, int height) => [
        for (final n in (all as List).cast<Map>())
          if ((n['height'] as int) <= height)
            {
              for (final e in n.entries)
                if (e.key != 'spentIn' || (n['spentAt'] as int) <= height) '${e.key}': e.key == 'spentAt' && e.value != null && (e.value as int) > height ? null : e.value,
            },
      ];
  Map<String, dynamic> pathsAt(Object? tree, int size) => {
        for (final e in ((tree as Map)['marks'] as Map).entries)
          if (int.parse(e.key as String) case final p when p < size)
            '$p': [for (var l = 0; l < qrTreeDepth; l++) (p >> l).isOdd || (((p >> l) + 2) << l) <= size ? (e.value as List)[l] : null],
      };
  for (final snap in (file['snaps'] as Map).values.cast<Map<String, dynamic>>()) {
    if (!snap.containsKey('noteCount')) continue;
    final height = snap['height'] as int, tree = snap['tree'] as Map, book = snap['lockBook'] as Map;
    snap
      ..remove('noteCount')
      ..['notes'] = listAt(ledger['notes'], height);
    tree['marks'] = pathsAt(ledger['tree'], tree['size'] as int);
    book
      ..remove('lockCount')
      ..['locks'] = listAt((ledger['lockBook'] as Map)['locks'], height);
    (book['tree'] as Map)['marks'] = pathsAt((ledger['lockBook'] as Map)['tree'], (book['tree'] as Map)['size'] as int);
  }
  return file;
}

/// `state` as a wallet of v11.3.0 leaves it that never tried its private code keys: no word on the keys
/// tried, and no note paid to a private code. `ticked`: with the tick in its record.
Map<String, dynamic> testUntriedFile(Map<String, dynamic> state, {bool ticked = false}) {
  final file = testOldForm(state)..remove('tried');
  final ledger = file['ledger'] as Map;
  final unseen = {
    for (final n in ledger['notes'] as List)
      if ((n as Map)['slot'] != 0) n['position'],
  };
  for (final state in [ledger, ...(file['snaps'] as Map).values.cast<Map>()]) {
    (state['notes'] as List).removeWhere((n) => unseen.contains((n as Map)['position']));
  }
  // Nor what the wallet says of the transactions that made or spent such a note.
  final landings = ledger['landings'] as List;
  for (final l in landings.cast<Map>()) {
    for (final part in ['made', 'spent']) {
      (l[part] as List).removeWhere(unseen.contains);
    }
  }
  landings.removeWhere((l) => ((l as Map)['made'] as List).isEmpty && (l['spent'] as List).isEmpty);
  if (ticked) file['codes'] = qrHexOf(testTickedCodes(qrHexBytes(file['codes'])));
  return file;
}
