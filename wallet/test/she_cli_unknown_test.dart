// Owner ruling C-590 and the CLI card of 30 Nov 2026 (confirmed in C-593):
// where the GUI shows the long dash for a figure with unknown units, the CLI
// text prints a plain hyphen and --json gives null. 'syncing' stays only for
// a wallet that has not read the chain yet. FUX23-1: the CLI pending figure
// never claims exact units it does not have.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  final known = (units: BigInt.parse('10000150000000007'), exact: true);
  // A sum with a part that had no known units (a guess from a double).
  final guessed = (units: BigInt.parse('10000000000000008'), exact: false);

  test('a pending sum with unknown units is no figure: null, never its guessed digits', () {
    expect(cliPendingFigure(guessed, ready: true), isNull);
    expect(cliPendingFigure(known, ready: true), '100001.50000000007');
    expect(cliPendingFigure((units: BigInt.zero, exact: true), ready: true), '0');
  });

  test('before a read the word is syncing, known units or not', () {
    expect(cliPendingFigure(known, ready: false), kCliSyncing);
    expect(cliPendingFigure(guessed, ready: false), kCliSyncing);
    expect(kCliSyncing, 'syncing');
  });

  test('the text output prints a plain hyphen for no figure, and plain full digits for a figure', () {
    expect(cliFigureText(cliPendingFigure(guessed, ready: true)), '-');
    expect(kCliUnknown, '-');
    expect(kCliUnknown.codeUnits, [0x2d], reason: 'a plain ASCII hyphen, which every terminal draws');
    expect(cliFigureText(cliPendingFigure(known, ready: true)), '100001.50000000007 SHE');
    expect(cliFigureText(kCliSyncing), 'syncing');
    expect(cliFigureText('3.14159265358'), '3.14159265358 SHE');
    expect(cliFigureText('100000'), '100000 SHE');
  });

  test('--json gives null for no figure, and the long dash never reaches the CLI', () {
    final body = jsonDecode(jsonEncode({'ok': true, 'pending': cliPendingFigure(guessed, ready: true)})) as Map;
    expect(body.containsKey('pending'), isTrue);
    expect(body['pending'], isNull);
    for (final sum in [known, guessed]) {
      for (final ready in [true, false]) {
        final figure = cliPendingFigure(sum, ready: ready);
        expect(cliFigureText(figure).contains(kSheUnknown), isFalse);
        expect(jsonEncode({'pending': figure}).contains(kSheUnknown), isFalse);
      }
    }
  });

  test('every command that prints the pending figure reads it through these two functions', () {
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    expect(RegExp(r'final pend = _cliPendFigure\(ledger, id\);').allMatches(cli), hasLength(4));
    expect(RegExp(r"'pending': pend[,}]").allMatches(cli), hasLength(4));
    expect(RegExp(r"pending    \$\{cliFigureText\(pend\)\}").allMatches(cli), hasLength(4));
    expect(cli.contains('return cliPendingFigure(pending, ready: ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode));'),
        isTrue);
    expect(cli.contains('formatShe('), isFalse, reason: 'the CLI formats no figure from a double');
  });
}
