import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lock and send read the chain spendable', () {
    final gui = File('lib/main.dart').readAsStringSync();
    final reserve = File('lib/shear_reserve.dart').readAsStringSync();
    final ledger = File('lib/shear_ledger.dart').readAsStringSync();
    expect(gui.contains('paintedContinuumSpendableNanos'), isFalse);
    expect(reserve.contains('paintedContinuumSpendableNanos'), isFalse);
    expect(ledger.contains('paintedContinuumSpendableNanos'), isFalse);
    expect(
      gui.contains('final painted = ledger.spendableOwnedNanos('),
      isTrue,
    );
    expect(
      reserve.contains(
        'final painted = ledger.spendableOwnedNanos(restFrame, paymentCode: paymentCode);',
      ),
      isTrue,
    );
    expect(reserve.contains('haveNanos: painted,'), isTrue);
    expect(gui.contains('haveNanos: painted,'), isTrue);
  });
}
