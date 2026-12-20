// Round 17 lanes (CA, FUX, Supply, VS, WH; owner card 29 Nov: close the SHE
// class): every figure a user sees is cut from exact units, and a figure
// that is not a whole count of units (an average) is cut, never rounded.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

String _src(String path) => File(path).readAsStringSync();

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
  test('FUX17-5: a figure that is not a whole count of units is cut, never rounded', () {
    // (300000000000 + 2999) / 3 = 100000000999.67 units: cut to ...999, not rounded up to ...1000.
    expect(avgBlockRewardLabel(potEmittedNanos: 300000000000, hashBonusEmittedNanos: 2999, height: 3), '1.00000000999 SHE');
    expect(sheText(BigInt.from(300000000000 + 2999) ~/ BigInt.from(3)), '1.00000000999');
    expect(sheText(BigInt.from(99999999999)), '0.99999999999', reason: 'a whole unit count stays that count');
  });

  test('S17-4 / CA-R17-2 / FUX17-3: a send above a safe double shows its exact units, never 0', () {
    final row = ShearTx(id: 'big', from: '', to: 'd', units: BigInt.parse('9007199254740993'), kind: 'send');
    expect(sheTextOrUnknown(row.units), '90071.99254740993');
    final round = ShearTx(id: 'r', from: '', to: 'd', units: BigInt.parse('10000000000000000'), kind: 'send');
    expect(sheTextOrUnknown(round.units), '100000');
    final unknown = ShearTx(id: 'u', from: '', to: 'd', kind: 'send');
    expect(sheTextOrUnknown(unknown.units), kSheUnknown, reason: 'a row with no units shows the dash, never 0');
  });

  test('no lib figure formats a nanos count through a double', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final src = f.readAsStringSync();
      for (final name in ['formatShe', 'sheText', 'sheTextOrUnknown', 'formatSheNanos']) {
        for (final c in _calls(src, name)) {
          if (c.contains('/ kUnitsPerShe') || c.contains("['cumulative']") || c.contains('toDouble()')) bad.add('${f.path}: $c');
        }
      }
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  test('VS17-1 / S17-1 / WH17-3: the lock notice keeps the portal total as units', () {
    final gui = _src('lib/main.dart');
    expect(gui.contains("'cumulative': p.nanos / kUnitsPerShe"), isFalse);
    expect(gui.contains("'cumulativeNanos': p.nanos,"), isTrue);
  });

  test('S17-2 / FUX17-4: the CLI payout figure is cut from its units', () {
    final cli = _src('lib/shear_cli.dart');
    expect(cli.contains("'payoutShe': formatShe("), isFalse);
    expect(cli.contains("'payoutShe': formatSheFromNanos("), isTrue);
  });

  test('S17-3: every Reserve history row that names an amount carries its units', () {
    final bare = [
      for (final c in _calls(_src('lib/shear_reserve.dart'), 'ShearTx'))
        if (c.contains('/ kUnitsPerShe') || c.contains('amount:') || !c.contains('units:')) c.split('\n').take(3).join(' '),
    ];
    expect(bare, isEmpty, reason: bare.join('\n'));
  });

  test('WH17-2 / FUX17-2 / S17-6: Pending and Unconfirmed show summed units', () {
    final gui = _src('lib/main.dart');
    expect(gui.contains("'Unconfirmed  \${formatShe(unconfirmed)} SHE'"), isFalse);
    expect(gui.contains("'Pending  \${formatShe(changePending)} SHE'"), isFalse);
    expect(gui.contains("'Unconfirmed  \${formatSheSum(unconfirmed)} SHE'"), isTrue,
        reason: 'CA-R22-1: the line is cut from its units, exact only when every part had known units');
    expect(gui.contains("'Pending  \${formatSheNanos(changePendingNanos)} SHE'"), isTrue);
    final cli = _src('lib/shear_cli.dart');
    expect(cli.contains('_cliFigure(ledger, id, _cliPendingShe(ledger, id))'), isFalse,
        reason: 'the CLI pending figure is a sum of doubles');
    expect(cli.contains('  return pending.exact ? formatSheSum(pending) : null;'), isTrue, reason: 'the CLI pending figure is not cut from its units');
    expect(cli.contains('    exact: unconfirmed.exact,\n'), isTrue,
        reason: 'FUX23-1: the CLI pending figure claims exact units it may not have');
  });

  test('WH17-1 / CA-R17-1 / FUX17-1: the Shearview transcript Spendable line is cut from units', () {
    final ctf = _src('lib/shear_ctf_cli.dart');
    expect(ctf.contains("'spendable   \${formatShe(spendableAfter)} SHE  (Continuum)'"), isFalse);
    expect(ctf.contains('spendableAfterNanos: '), isTrue);
  });

  test('CA-R17-4: the CLI Spendable line names the figure before it reads its units', () {
    final cli = _src('lib/shear_cli.dart');
    final at = cli.indexOf('String _cliSpendFigure(');
    final body = cli.substring(at, cli.indexOf('\n}\n', at));
    final refresh = body.indexOf('ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);');
    expect(refresh, greaterThan(0), reason: 'no spendableOwned call: the units are stale');
    expect(refresh, lessThan(body.indexOf('ledger.spendableFigureNanos')));
  });
}
