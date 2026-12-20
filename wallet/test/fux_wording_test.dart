import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('a pool withdraw with no memo is not labelled an automatic payout', () {
    final line = shearviewSnippet(ShearTx(
      id: 'pool-row',
      from: 'pool',
      to: 'dest',
      kind: 'pool-withdraw',
    ));
    expect(line, 'pool withdraw');
  });

  test('a known epoch with no figure does not say the chain is still syncing', () {
    expect(reserveMissingFigure(epochKnown: true), 'Waiting for the lock to be mined.');
    expect(
      reserveFigureLine('Locked return this epoch', epochKnown: true),
      'Locked return this epoch  Waiting for the lock to be mined.',
    );
  });

  test('an unread epoch still says it is waiting for sync', () {
    expect(reserveMissingFigure(epochKnown: false), kReserveWaitingForSync);
    expect(
      reserveFigureLine('Projected for this epoch', epochKnown: false),
      'Projected for this epoch  $kReserveWaitingForSync',
    );
  });

  test('a known figure keeps its detail', () {
    expect(
      reserveFigureLine(
        'Locked return',
        epochKnown: true,
        figureShe: '1.00',
        knownDetail: 'grows as each period completes',
      ),
      'Locked return  1.00 SHE  ·  grows as each period completes',
    );
  });

  test('the operator note does not say the pool auto-pays', () {
    final text = File('../docs/OPERATOR_NOTE_AUDIT.md').readAsStringSync();
    expect(text.contains('auto-pays'), isFalse);
    expect(text, contains('paid in the block coinbase'));
    final banned = RegExp(r'auto-?pay', caseSensitive: false);
    final hits = <String>[];
    for (final entity in Directory('../docs').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.md')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        // A name inside backticks is code, same as the fingerprint case.
        final prose = lines[i].replaceAll(RegExp(r'`[^`]*`'), '``');
        if (banned.hasMatch(prose)) hits.add('${entity.path}:${i + 1}');
      }
    }
    expect(hits, isEmpty);
  });
}
