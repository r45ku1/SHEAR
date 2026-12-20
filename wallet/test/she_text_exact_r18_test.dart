// Round 18 lanes (Supply, WH, FUX; owner card 29 Nov: close the SHE class):
// the rows a figure is made of carry their exact units, so a row's text and
// every sum it is in are cut from them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';

void main() {
  test('S17-6 / S18-1 / FUX18-1: a received note\'s history row shows its exact units', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // 70000 SHE and 200 units: the double path shows 70000.000000001.
    const units = 7000000000000200;
    ledger.rememberNote(sealedNoteOn(dest, seedOf(id), units, height: 5));
    ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode);
    final rows = ledger.debugPosted.where((t) => t.to == dest && t.kind == 'receive').toList();
    expect(rows, hasLength(1), reason: 'the note has its history row');
    expect(rows.single.units, BigInt.from(units), reason: 'the note row carries no units');
    expect(sheTextOrUnknown(rows.single.units), '70000.00000000200');
  });

  test('S18-2 / WH18-1: the partial-send remark names the exact units asked', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    expect(src.contains('askedNanos: unitsOfShe(amount),'), isFalse, reason: 'the asked figure ignores the exact wire');
    expect(src.contains('askedNanos: nanos,'), isTrue);
  });

  test('WH18-2: a posted send row carries the units it paid', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    expect(src.contains('        units: payUnits,'), isTrue, reason: 'sendSpendableSum posted row');
    expect(src.contains("        units: sendKind == 'send' ? postedUnits : (raw.units ?? needNanos),"), isTrue,
        reason: '_sendOne posted row');
  });
}
