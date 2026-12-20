// e2e at 6c63179c, stage 6 (devnet-core c013-6c63-r46): the restored wallet
// painted Spendable 285.02692772331 on four notes and a send of 90% of it,
// 256.524234 SHE, was refused fee_short. The Send button sends the typed text
// as exact nanos (main.dart: parseSheDecimalToNanos(flowAmt.text)); the e2e
// driver sent the double alone. A double is planned only while it is an exact
// nanos count (shear_ledger _nanosFromAmountField), and 256.524234 * 1e11 is
// 25652423399999.996 in a double: the planner read the need as 0 and called
// it fee_short. The driver now sends what the Send button sends.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  // The stage-6 notes at sealed 456, in nanos.
  const notes = <int>[9593692677371, 6303000031653, 6303000031653, 6303000031654];

  Map<String, dynamic> plan({String? needNanos}) => selectSpendNotesWire({
        'notes': [
          for (final n in notes)
            {
              'address': 'e2e-home',
              'nanos': n,
              'height': 100,
              'verified': true,
              'sealed': true,
              'spent': false,
              'bodyProven': true,
            },
        ],
        if (needNanos != null) 'needNanos': needNanos,
        'allowBare': true,
        'bodyProof': false,
        'cap': kMaxInputsPerSend,
        'tip': 1000,
        'confs': 9,
        'holdNanos': '0',
        'dests': ['e2e-home'],
      });

  test('the typed 90% amount, sent as the Send button sends it, is planned in one batch', () {
    final wire = parseSheDecimalToNanos('256.524234');
    expect(wire, '25652423400000');
    final out = plan(needNanos: wire);
    expect(out['covered'], isTrue, reason: '$out');
    expect(out['shortFee'], isFalse);
  });

  test('the e2e driver sends the typed amount as exact nanos, as main.dart does', () {
    final src = File('bin/e2e_wallet.dart').readAsStringSync();
    final at = src.indexOf('Future<Map<String, dynamic>> _send(');
    expect(at, greaterThan(0));
    final body = src.substring(at, src.indexOf('\n  }\n', at));
    // The parse is typedSendNanos (parseSheDecimalToNanos on the trimmed text).
    expect(body, contains('typedSendNanos('), reason: 'the typed text is parsed to exact nanos');
    expect(RegExp(r'nanos:\s*typed,').hasMatch(body), isTrue, reason: 'the exact nanos reach submitContinuumSend');
    expect(body.contains('(cmd[\'she\'] as num).toDouble()'), isFalse, reason: 'no double-only amount');
  });

  test('round 21 CA P3-3: a typed amount is exact nanos or refused', () {
    expect(parseSheDecimalToNanos('256.524234'), '25652423400000');
    expect(parseSheDecimalToNanos(' 2.5 '), '250000000000');
    for (final bad in ['', 'abc', '1e-7', '-1', '0.000000000001']) {
      expect(parseSheDecimalToNanos(bad), isNull, reason: bad);
    }
    expect(typedSendNanos('256.524234'), BigInt.parse('25652423400000'));
    expect(typedSendNanos(' 2.5 '), BigInt.parse('250000000000'));
    for (final bad in ['', 'abc', '1e-7', '0', '0.0', '-1', '0.000000000001']) {
      expect(typedSendNanos(bad), isNull, reason: bad);
    }
  });

  test('round 21 CA P3-3: the e2e driver refuses text that is not an amount before it sends', () {
    final src = File('bin/e2e_wallet.dart').readAsStringSync();
    final at = src.indexOf('Future<Map<String, dynamic>> _send(');
    final body = src.substring(at, src.indexOf('\n  }\n', at));
    expect(RegExp(r"final typed = typedSendNanos\(cmd\['she'\]\.toString\(\)\);\s*if \(typed == null\) return \{'ok': false, 'error': 'bad_amount'").hasMatch(body), isTrue);
    expect(body.indexOf('typedSendNanos('), lessThan(body.indexOf('submitContinuumSend(')));
  });

  test('owner ruling 30 Nov 2026: the e2e driver prints every amount as integer-unit text, never through a double', () {
    final src = File('bin/e2e_wallet.dart').readAsStringSync();
    expect(src.contains('toDouble()'), isFalse, reason: 'no amount passes through a double');
    expect(RegExp(r'/\s*kUnitsPerShe').hasMatch(src), isFalse, reason: 'no amount is divided into SHE');
    expect(src.contains('_sheWire'), isFalse, reason: 'the SHE-number wire form is gone');
  });
}
