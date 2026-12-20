// Skeptic SPEND, 29 Nov (owner card: fix the class): the figures that hold
// exact units show them at every size, where a double cannot carry them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show kSpendableSyncing, spendableFigureText;
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

void main() {
  test('the Spendable line shows its exact units above what a double carries', () {
    // 70000 SHE and 200 units: a size where a double cannot name the units.
    final units = BigInt.from(70000) * BigInt.from(kUnitsPerShe) + BigInt.from(200);
    expect(
      spendableFigureText(sourceBlocked: false, ready: true, spendNanos: units),
      '70000.00000000200 SHE',
    );
    expect(spendableFigureText(sourceBlocked: false, ready: false, spendNanos: units), kSpendableSyncing);
    expect(spendableFigureText(sourceBlocked: false, ready: true, spendNanos: she('1.5')), '1.50000000000 SHE');
  });

  test('every unit shows: nothing is cut or rounded', () {
    expect(formatSheFromNanos(100000000699), '1.00000000699');
    expect(formatSheNanos(BigInt.from(100000000699)), '1.00000000699');
    expect(formatSheNanos(BigInt.from(100000000700)), '1.00000000700');
    expect(formatSheNanos(BigInt.zero), '0');
  });

  test('a count beyond a 64-bit integer stays the exact decimal', () {
    final big = BigInt.parse('123456789012345678901234567');
    expect(formatSheNanos(big), '1234567890123456.78901234567');
    expect(formatSheNanos(-big), '-1234567890123456.78901234567');
  });

  test('a history row shows its exact units, and no figure when they are unknown', () {
    ShearTx row(BigInt? units) => ShearTx(id: 'r', from: '', to: 'd', units: units, kind: 'send');
    final units = BigInt.from(70000) * BigInt.from(kUnitsPerShe) + BigInt.from(200);
    expect(sheTextOrUnknown(row(units).units), '70000.00000000200');
    expect(sheTextOrUnknown(row(BigInt.from(100000000700)).units), '1.00000000700');
    expect(sheTextOrUnknown(row(she('2.5')).units), '2.50000000000');
    // C-590: a row with no units shows no figure.
    expect(sheTextOrUnknown(row(null).units), kSheUnknown);
  });

  test('the GUI and CLI Spendable lines read the exact units', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(gui.contains('final spend = ledger.spendableOwnedNanos('), isTrue, reason: 'the GUI Spendable line has no units');
    expect(gui.contains('spendNanos: spend,'), isTrue, reason: 'the GUI Spendable line has no units');
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    expect(cli.contains('? formatSheNanos(ledger.spendableFigureNanos)'), isTrue, reason: 'the CLI Spendable line has no units');
    expect(RegExp(r'_cliFigure\([a-z]+, [a-z]+, ledger\.spendableOwned\(').hasMatch(cli), isFalse,
        reason: 'a CLI Spendable line still prints the double');
    expect(RegExp(r'format\w*\(\s*ledger\.spendableOwnedNanos\(').hasMatch(cli), isFalse,
        reason: 'a CLI Spendable line prints the units without the figure gate');
    expect(cli.contains('kUnitsPerShe'), isFalse, reason: 'a CLI figure is cut through a division');
  });
}
