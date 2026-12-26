// Wallet files of before every private code key was tried on every block (v11.3.0), made from what the
// wallet of today writes: for tests of what such a file does when it is opened.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:shear_wallet/qr/qr_suite.dart' show qrHexBytes, qrHexOf;

/// A record of private codes with the tick "I never made a private code" of an earlier wallet: `record`
/// with bit 2 of its flags set (qr_private_codes.dart: "QPC1", birth u64, flags u8, ...), checksum made anew.
Uint8List testTickedCodes(Uint8List record) {
  final body = Uint8List.fromList(record.sublist(0, record.length - 16));
  body[12] |= 2;
  return Uint8List.fromList([...body, ...c.sha384.convert(body).bytes.sublist(0, 16)]);
}

/// `state` as a wallet of v11.3.0 leaves it that never tried its private code keys: no word on the keys
/// tried, and no note paid to a private code. `ticked`: with the tick in its record.
Map<String, dynamic> testUntriedFile(Map<String, dynamic> state, {bool ticked = false}) {
  final file = jsonDecode(jsonEncode(state)) as Map<String, dynamic>..remove('tried');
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
