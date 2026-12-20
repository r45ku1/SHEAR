import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import '../bin/emit_heights.dart';
import 'support/sealed_book.dart';
import 'support/she.dart';

// R02 (CA F-1). The lock drivers sign a lock owner signature that names the
// lock epoch. A node fixture that names no epoch must stop the driver with a
// named error, not sign for epoch 0: a lock signed for the wrong epoch comes
// back from the node as `unsigned`, which points at the signature instead of
// the fixture.
void main() {
  test('a fixture that names no lock epoch is refused, not read as epoch 0', () {
    expect(
      () => fixtureLockEpoch(<String, Object?>{}),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('lockEpoch'))),
    );
    expect(
      () => fixtureLockEpoch(<String, Object?>{'lockEpoch': null}),
      throwsA(isA<StateError>()),
    );
    expect(
      () => fixtureLockEpoch(<String, Object?>{'lockEpoch': -1}),
      throwsA(isA<StateError>()),
    );
  });

  test('a fixture that names a lock epoch gives that epoch', () {
    expect(fixtureLockEpoch(<String, Object?>{'lockEpoch': 0}), 0);
    expect(fixtureLockEpoch(<String, Object?>{'lockEpoch': 3}), 3);
  });

  // node/tests/test_dart_withdraw_queue_v12.js: the receipt-spend and lock
  // drivers take the chain's facts from the fixture through applyChainHeights.
  // Since W4 (79ad393), W6 (3dc7897) and W20 (d18993c) a send or a lock plans
  // only after a read in this process whose scan reached the verified tip, so
  // the chain read a fixture stands for must leave exactly that, or every
  // driver spend fails (Bad state: no_note).
  test('the chain read a fixture stands for leaves a wallet that can plan: a read this process and the scan at the tip', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.spendSeed = seed;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const nanos = 2000000000;
    ledger.rememberNote(sealedNoteOn(dest, seed, nanos, height: 1));
    // Nine confirmations and in an anchor (fs1ReadyHeight), as the e2e notes are.
    final tip = fs1ReadyHeight(1)!;
    expect(tip, greaterThanOrEqualTo(ShearLedger.spendableConfirmations));
    expect(ledger.spendGateRefusal(she('1')), isNotNull, reason: 'before any read nothing plans');
    applyChainHeights(ledger, <String, Object?>{'tip': tip, 'heights': <String, Object?>{}});
    expect(ledger.bookTip, tip);
    expect(ledger.bodyScanTo, tip, reason: 'the scan reached the tip the fixture names, and no further');
    expect(ledger.spendGateRefusal(she('1')), isNull, reason: 'the send gate (W6/W12/W20) passes');
    // The note pick (W4) takes the Spendable pool rows only while the figure
    // is ready; those rows are the pool the figure sums.
    expect(ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode), isTrue);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.from(nanos));
  });
}
