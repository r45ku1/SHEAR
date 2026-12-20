// Owner ruling C-590 (30 Nov 2026): every SHE amount is carried as whole
// units from the chain to the screen, and no floating-point value holds one.
// A row saves its units as digits. A value that is not whole units (a JSON
// double, a decimal text) is never read as an amount: the row's units are
// then unknown, it shows no figure, and it adds nothing to a sum.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';

import 'support/she.dart';

void main() {
  test('a row carries whole units and saves them as digits, with no floating-point value', () {
    final big = BigInt.parse('10000000000000199');
    final row = ShearTx(
      id: 'r',
      from: 'a',
      to: 'b',
      kind: 'coinbase',
      height: 7,
      units: big,
      hashUnits: BigInt.from(4000),
      potUnits: she('1'),
    );
    final saved = jsonDecode(jsonEncode(row.toJson())) as Map<String, dynamic>;
    expect(saved['units'], '10000000000000199');
    expect(saved['hashUnits'], '4000');
    expect(saved['potUnits'], '100000000000');
    for (final gone in ['amount', 'amountNanos', 'hashAmount', 'pot']) {
      expect(saved.containsKey(gone), isFalse, reason: 'the row still saves $gone');
    }
    expect(saved.values.whereType<double>(), isEmpty, reason: 'a saved row holds a floating-point value');
    final back = ShearTx.fromJson(saved);
    expect(back.units, big);
    expect(back.hashUnits, BigInt.from(4000));
    expect(back.potUnits, she('1'));
    expect(back, row);
    expect(sheTextOrUnknown(back.units), '100000.00000000199');
  });

  test('a saved row that only has double amounts loads with unknown units and shows no figure', () {
    final old = <String, dynamic>{
      'id': 'old',
      'from': 'a',
      'to': 'b',
      'amount': 100000.00000000199,
      'kind': 'coinbase',
      'height': 5,
      'confirmed': true,
      'hashAmount': 0.00000004,
      'pot': 1.0,
    };
    final row = ShearTx.fromJson(old);
    expect(row.units, isNull);
    expect(row.hashUnits, isNull);
    expect(row.potUnits, isNull);
    expect(row.id, 'old');
    expect(row.height, 5);
    expect(sheTextOrUnknown(row.units), kSheUnknown);
    // A double with a whole value is still a double: it is never the units.
    expect(ShearTx.fromJson({...old, 'amount': 2.0}).units, isNull);
    expect(ShearTx.fromJson({...old, 'units': 150000000000.0}).units, isNull);
    expect(ShearTx.fromJson({...old, 'nanos': 150000000000.0}).units, isNull);
    // The same row with its units beside the old double takes the units.
    expect(ShearTx.fromJson({...old, 'units': '150000000000'}).units, she('1.5'));
    expect(ShearTx.fromJson({...old, 'nanos': 150000000000}).units, she('1.5'));
  });

  test('units are read from digits or a non-negative int, and from nothing else', () {
    expect(jsonUnits('150000000000'), she('1.5'));
    expect(jsonUnits(150000000000), she('1.5'));
    expect(jsonUnits(0), BigInt.zero);
    expect(jsonUnits('18446744073709551617'), BigInt.parse('18446744073709551617'));
    for (final bad in <Object?>[1.5, 2.0, -1, '-1', '1.5', '1e3', '', ' 1', '0x10', null, true, double.nan, double.infinity]) {
      expect(jsonUnits(bad), isNull, reason: 'read $bad as units');
    }
  });

  test('a row with unknown units adds nothing to Unconfirmed and leaves it with no figure', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ShearTx receive(String rowId, BigInt? units) =>
        ShearTx(id: rowId, from: 'someone', to: dest, units: units, kind: 'receive', confirmed: false);
    ledger.mergeChainTx(receive('known', she('1.5')));
    var sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
    expect(sum.exact, isTrue);
    expect(sum.units, she('1.5'));
    expect(formatSheSum(sum), '1.50000000000');
    ledger.mergeChainTx(receive('unknown', null));
    sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
    expect(sum.exact, isFalse, reason: 'a part with unknown units was counted as known');
    expect(sum.units, she('1.5'), reason: 'unknown units became a number in the sum');
    expect(formatSheSum(sum), kSheUnknown);
    final shown = [for (final t in ledger.debugPosted) if (t.kind == 'receive') sheTextOrUnknown(t.units)];
    expect(shown, unorderedEquals(['1.50000000000', kSheUnknown]));
  });

  // A receipt of 0 units is refused at credit, so 1 is the smallest real one.
  // Two things keep them apart: the receipt index never offers the pair, and
  // the money compare refuses it. The every-row scan has no index, so there
  // the compare alone decides; both ways are run.
  test('a receipt with unknown units never pairs with a real receipt of 1 to 1000 units', () {
    addTearDown(() => debugHistoryScanEveryRow = false);
    for (final scan in [(everyRow: false, small: 1), (everyRow: false, small: 500), (everyRow: false, small: 1000),
        (everyRow: true, small: 1), (everyRow: true, small: 500), (everyRow: true, small: 1000)]) {
      debugHistoryScanEveryRow = scan.everyRow;
      final small = scan.small;
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
      ShearTx receive(String rowId, BigInt? units) =>
          ShearTx(id: rowId, from: 'someone', to: dest, units: units, kind: 'receive', confirmed: false);
      ledger.mergeChainTx(receive('known', units(small)));
      ledger.mergeChainTx(receive('unknown', null));
      final rows = [for (final t in ledger.debugPosted) if (t.kind == 'receive') t];
      expect(rows, hasLength(2), reason: '$small units: the unknown row merged into the real one');
      expect([for (final t in rows) t.units], unorderedEquals([units(small), null]), reason: '$small units');
      final sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
      expect(sum.exact, isFalse, reason: '$small units: the unknown row was hidden');
    }
  });

  // S24-1: a block whose part has unknown units shows no figure in each fold.
  ShearTx mine(String d) => ShearTx(id: 'm5', from: 'coinbase', to: d, units: she('0.99'), kind: 'mine', height: 5);
  ShearTx hashNoUnits(String d) => ShearTx(id: 'h5', from: 'hash', to: d, kind: 'hash', height: 5);

  test('a folded block with a part of unknown units shows no figure', () {
    const d = 'ssa1foldtest';
    final r = rollupExplorerTxs([mine(d), hashNoUnits(d)]);
    final block = r.single;
    expect(block.kind, 'blockfound');
    expect(block.units, isNull);
    expect(block.hashUnits, isNull);
    expect(block.potUnits, isNull);
  });

  test('the owner history fold of a block with a part of unknown units shows no figure', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final d = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.debugReplacePosted([mine(d), hashNoUnits(d)]);
    final rows = ledger.shearviewTxs(id.address).where((t) => t.kind == 'blockfound' && t.height == 5).toList();
    expect(rows, hasLength(1));
    expect(rows.single.units, isNull);
    expect(rows.single.hashUnits, isNull);
  });

  test('a hash fold onto a block row with no units keeps no figure', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final d = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.mergeChainTx(ShearTx(id: 'blockfound:5:$d', from: 'coinbase', to: d, kind: 'blockfound', height: 5));
    ledger.mergeChainTx(ShearTx(id: 'h', from: 'hash', to: d, units: BigInt.from(7), kind: 'hash', height: 5));
    final row = ledger.debugPosted.singleWhere((t) => t.id == 'blockfound:5:$d');
    expect(row.units, isNull);
    expect(row.hashUnits, BigInt.from(7));
  });

  test('a scanned hash note folded onto a block row with no units keeps no figure', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final d = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final spend = ledger.spendSeed!;
    ledger.mergeChainTx(ShearTx(id: 'blockfound:5:$d', from: 'coinbase', to: d, kind: 'blockfound', height: 5));
    const hashUnits = 512;
    final sealed = nativeSealNote(hashUnits, dest20: hash20FromAddress(d)!, kind: 'hash');
    final note = attachAdmitPub(Map<String, dynamic>.from(sealed)..remove('admitPub'), spendSeed: spend);
    note['height'] = 5;
    ledger.ingestSealedVouts([note], spendSeed: spend, dest: d);
    final row = ledger.debugPosted.singleWhere((t) => t.id == 'blockfound:5:$d');
    expect(row.hashUnits, BigInt.from(hashUnits), reason: 'the hash note was not folded');
    expect(row.units, isNull);
  });

  test('a typed amount is parsed to exact units, or refused', () {
    expect(parseSheDecimalToNanos('100000.00000000199'), '10000000000000199');
    expect(parseSheDecimalToNanos('1.5'), '150000000000');
    expect(parseSheDecimalToNanos('1.500000000000'), '150000000000', reason: 'trailing zeros past the unit');
    for (final bad in ['1e3', '1.000000000001', '-1', '1,5', '', 'abc', '.5']) {
      expect(parseSheDecimalToNanos(bad), isNull, reason: 'parsed $bad');
    }
  });
}
