// Round 20 lanes (VS, FUX, WH; owner card 29 Nov: close the SHE class): a row
// keeps its exact units through the GUI's restore of a saved book and through
// the pending receive credit, and every row built anywhere in lib names its
// units field (owner ruling C-590: a row carries its units, or none is known).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/she.dart';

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

/// The row builders that name no units field, each with why. Every row now
/// carries its units or none (null: no figure, a dash), so the list is empty:
/// a new builder without a units field is not here, so it fails the pin.
const _noUnits = <String, String>{};

/// A `units:` argument, not `hashUnits:` or `potUnits:`.
final _unitsArg = RegExp(r'(^|[^A-Za-z0-9_])units:');

void main() {
  test('VS20-1 / FUX20-1 / WH20-1: a saved row keeps its exact units through the GUI restore', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const big = '9007199254740993'; // above a safe double
    final saved = ShearTx(id: 'send:big', from: dest, to: 'payee', units: BigInt.parse(big), kind: 'send', height: 7);
    final merged = ShearTx(id: 'merge:1', from: dest, to: dest, units: she('1.5'), kind: 'send', height: 8, merge: true);
    await applyUserArchiveOffUi(ledger, {
      'txs': [saved.toJson(), merged.toJson()],
      'dests': [dest],
    });
    final row = ledger.debugPosted.singleWhere((t) => t.id == 'send:big');
    expect(row.units, BigInt.parse(big), reason: 'the restore dropped the row\'s units');
    expect(sheTextOrUnknown(row.units), '90071.99254740993');
    expect(ledger.debugPosted.singleWhere((t) => t.id == 'merge:1').merge, isTrue,
        reason: 'S20-2: the restore dropped the merge flag');
  });

  test('S20-1: a posted send row names what was paid, at any size, never the asked figure', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    expect(src.contains("echoed['amount'] = _sheOfExactNanos(payUnits.toString()) ?? payShe;"), isFalse);
    expect(src.contains('final postedShe = _sheOfExactNanos(split.pay.toString()) ?? amount;'), isFalse);
    expect(src.contains('? (_sheOfExactNanos(payUnits.toString()) ?? amount)'), isFalse);
    // The double path is gone: each row is built from the units paid.
    expect(src.contains('_sheOfExactNanos('), isFalse);
    expect(src.contains("echoed['amount'] ="), isFalse);
    expect(src.contains('// S20-1 / WH18-2: the posted row carries the exact units it paid.'), isTrue);
    expect(src.contains('      units: split.pay,'), isTrue);
    expect(src.contains("final postedUnits = sendKind == 'send' ? payUnits : nanos;"), isTrue);
    expect(src.contains("units: sendKind == 'send' ? payUnits : nanos, // S20-1: a dry run names what would be paid"), isTrue);
  });

  test('the pending receive credit keeps the units of the row that brought it', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const units = 7000000000000200;
    ledger.mergeChainTx(ShearTx(
      id: 'recv-1',
      from: 'someone',
      to: dest,
      units: BigInt.from(units),
      kind: 'receive',
      confirmed: false,
    ));
    final rows = ledger.debugPosted.where((t) => t.kind == 'receive' && (t.units ?? BigInt.zero) > BigInt.zero).toList();
    expect(rows, hasLength(1));
    expect(rows.single.units, BigInt.from(units), reason: 'the pending credit dropped the row\'s units');
    expect(sheTextOrUnknown(rows.single.units), '70000.00000000200');
  });

  test('FUX20-2: every row built in lib names its units, or is a named builder with none', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final c in _calls(f.readAsStringSync(), 'ShearTx')) {
        if (c.startsWith('ShearTx({') || c.startsWith(r'ShearTx($')) continue; // the constructor and toString
        if (_unitsArg.hasMatch(c)) continue;
        if (_noUnits.keys.any(c.contains)) continue;
        bad.add('${f.path}: ${c.split('\n').take(5).join(' ').replaceAll(RegExp(r'\s+'), ' ')}');
      }
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
