// Round 19 lanes (FUX, Supply; owner card 29 Nov: close the SHE class): a
// row rebuilt from other rows, and every row a send posts, keeps the exact
// units its amount was made from.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';

/// The text of each `name(` call in [src], up to its matching parenthesis.
List<String> _calls(String src, String name) {
  final out = <String>[];
  var i = src.indexOf('$name(');
  while (i >= 0) {
    var depth = 0;
    var j = i + name.length;
    for (; j < src.length; j++) {
      if (src[j] == '(') depth++;
      if (src[j] == ')' && --depth == 0) break;
    }
    out.add(src.substring(i, j + 1));
    i = src.indexOf('$name(', j);
  }
  return out;
}

void main() {
  test('FUX19-1: a coin\'s receipt rows merged into one keep the coin\'s units', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // 70000 SHE and 200 units: the double path shows 70000.000000001.
    const units = 7000000000000200;
    ledger.rememberNote(sealedNoteOn(dest, seedOf(id), units, height: 5));
    ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode);
    // The chain's receive row for the same coin, with the same units.
    ledger.mergeChainTx(ShearTx(
      id: 'chain-receive-1',
      from: 'someone',
      to: dest,
      units: BigInt.from(units),
      kind: 'receive',
      height: 5,
      confirmed: true,
    ));
    ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode);
    final rows = ledger.debugPosted.where((t) => t.to == dest && (t.units ?? BigInt.zero) > BigInt.zero).toList();
    expect(rows, hasLength(1), reason: 'the two receipts of one coin are one row');
    expect(rows.single.units, BigInt.from(units), reason: 'the merged row dropped the coin\'s units');
    expect(sheTextOrUnknown(rows.single.units), '70000.00000000200');
  });

  test('S19-1 and the copies: no ledger row made from units or from a row\'s amount drops the units', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    // A row's figure is its units: no ShearTx call names a double amount, makes
    // its units from a double, or copies a double from another row.
    final made = RegExp(r'\bamount:|/ kUnitsPerShe|\.toDouble\(\)|\.amount\b');
    final calls = _calls(src, 'ShearTx');
    expect(calls.where((c) => c.contains('units:')), isNotEmpty, reason: 'ledger rows carry units');
    final bad = <String>[];
    for (final c in calls) {
      if (!made.hasMatch(c)) continue;
      bad.add(c.split('\n').take(5).join(' ').replaceAll(RegExp(r'\s+'), ' '));
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
