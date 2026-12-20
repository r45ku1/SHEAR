// Skeptic SPEND, 29 Nov (owner card: fix the class), then owner ruling C-590
// and its layout card (30 Nov): a SHE figure shows its exact units, all
// eleven decimals when it has a fraction, nothing cut or rounded. The figure
// once went from exact nanos to a double (whole + frac / 10^11) and the
// double was truncated, which could drop one unit: 100000000700 units showed
// as 1.000000006 SHE. C-548: the Spendable shown equals a fresh sum of the
// node-proven set, to the unit. C-590: no double carries a figure; its text
// is sheText of its units, and a figure with unknown units shows the dash.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

/// The text of [units]: whole SHE, and all eleven decimals when there is a
/// fraction (written here without the lib's own formatter).
String exact(int units) {
  final neg = units < 0;
  final v = neg ? -units : units;
  final whole = v ~/ kUnitsPerShe;
  final frac = v % kUnitsPerShe;
  final body = frac == 0 ? '$whole' : '$whole.${frac.toString().padLeft(11, '0')}';
  return neg ? '-$body' : body;
}

void main() {
  test('the skeptic\'s figures show their exact units', () {
    expect(formatSheFromNanos(100000000700), '1.00000000700');
    expect(sheText(BigInt.from(100000000700)), '1.00000000700');
    expect(formatSheFromNanos(1500), '0.00000001500');
    expect(sheText(BigInt.from(1500)), '0.00000001500');
    expect(formatSheFromNanos(200000000300), '2.00000000300');
    expect(sheText(BigInt.from(10000000000700)), '100.00000000700');
    // Every unit shows: the 99 past the ninth digit is not cut.
    expect(formatSheFromNanos(100000000699), '1.00000000699');
    expect(sheText(BigInt.from(100000000699)), '1.00000000699');
  });

  test('every unit step above one SHE shows its own text', () {
    final wrong = <int>[];
    for (var k = 1; k < 100000; k++) {
      final units = kUnitsPerShe + k * 100 + k % 100;
      if (formatSheFromNanos(units) != exact(units) || sheText(BigInt.from(units)) != exact(units)) wrong.add(k);
    }
    expect(wrong, isEmpty, reason: '${wrong.length} of 99999 figures show a unit they do not hold, first ${wrong.take(5)}');
  });

  test('figures up to 16384 SHE show their exact units', () {
    final wrong = <int>[];
    var units = 7;
    for (var i = 0; i < 200000; i++) {
      units = (units * 1103515245 + 12345) % (16384 * kUnitsPerShe);
      if (formatSheFromNanos(units) != exact(units) ||
          sheText(BigInt.from(units)) != exact(units) ||
          sheTextOrUnknown(BigInt.from(units)) != exact(units)) {
        wrong.add(units);
      }
    }
    expect(wrong, isEmpty, reason: 'first ${wrong.take(3)}');
  });

  test('WH23-1 / CA-R23-1: a figure with no known units shows no figure; known units show at any size', () {
    // The cut of these figures' doubles showed 100000.000000002 and
    // 100000.000000001, a ninth-digit step the wallet does not hold.
    expect(sheTextOrUnknown(null), kSheUnknown);
    // From 16384 SHE up the units show every one, as below.
    expect(sheTextOrUnknown(BigInt.from(10000000000000199)), '100000.00000000199');
    expect(sheTextOrUnknown(BigInt.from(10000000000000099)), '100000.00000000099');
    expect(sheText(she('100000')), '100000');
    expect(sheText(she('16384')), '16384');
    expect(sheText(-she('70000.5')), '-70000.50000000000');
    expect(sheText(she('16383.99999999999')), '16383.99999999999');
    // The same figures as integer counts show every one.
    expect(formatSheFromNanos(10000000000000199), '100000.00000000199');
    expect(formatSheFromNanos(10000000000000099), '100000.00000000099');
    expect(formatSheFromNanos(10000000000000000), '100000');
  });

  test('the text keeps its rules', () {
    expect(sheText(she('1')), '1');
    expect(sheText(BigInt.zero), '0');
    expect(formatSheFromNanos(0), '0');
    expect(sheText(she('0.00000001')), '0.00000001000');
    expect(sheText(BigInt.from(kHashBonusUnits)), '0.00000000001', reason: 'one unit is never shown as 0');
    expect(formatSheFromNanos(99), '0.00000000099');
    expect(sheText(-she('2.5')), '-2.50000000000');
    expect(formatSheFromNanos(-100000000700), '-1.00000000700');
    expect(formatSheFromNanos(-1), '-0.00000000001');
    expect(sheText(she('15')), '15');
    expect(formatHashBonusShe(0), '0');
    expect(formatHashBonusShe(4000), '0.00000004000');
    expect(formatHashBonusShe(-5), '0');
    // A count above a safe double stays the exact decimal (continuum_072).
    expect(formatSheFromNanos(9007199254740993), '90071.99254740993');
  });
}
