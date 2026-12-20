import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';
import 'support/she.dart';

/// W18 (WH note; owner condition: Spendable equals what a send can use, one
/// source): the per-dest figure the send gates read ([ShearLedger.spendableNanos])
/// is the Spendable pool on that dest. History rows, a bounce, a settle and a
/// remembered figure never make one.

const int _nanos = 200000000;

({ShearLedger ledger, ShearIdentity id, String dest}) _book(int count) {
  final id = createIdentity();
  final seed = seedOf(id);
  final ledger = ShearLedger()..bindIdentity(id);
  ledger.spendSeed = seed;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  for (var i = 0; i < count; i++) {
    ledger.rememberNote(sealedNoteOn(dest, seed, _nanos, height: 8)..['bodyProven'] = true);
  }
  ledger.pinTestBook();
  final tip = 8 + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (ledger: ledger, id: id, dest: dest);
}

void main() {
  test('W18: a history row, a bounce and a settle never make a per-dest figure with no note behind it', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.mergeChainTx(
      ShearTx(id: 'r', from: 'alice', to: dest, units: she('3'), kind: 'receive', height: 16, confirmed: false),
    );
    ledger.bounceHeights([16]);
    ledger.settleTo(40);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.spendableNanos(dest), BigInt.zero, reason: 'no note, no coin: the send gate reads the pool');
    expect(ledger.spendableNanos(id.address), BigInt.zero);
    ledger.rememberSpendable(dest, she('5'));
    expect(ledger.spendableNanos(dest), BigInt.zero, reason: 'a remembered figure is advisory, never a gate');
  });

  test('W18: spendable(dest) is the Spendable pool on that dest, and the rest frame is the figure', () {
    final b = _book(3);
    final shown = b.ledger.spendableOwnedNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(shown, BigInt.from(3 * _nanos));
    expect(b.ledger.spendableNanos(b.dest), shown);
    expect(b.ledger.spendableNanos(b.id.address), shown);
    // A history row on the dest moves neither.
    b.ledger.mergeChainTx(
      ShearTx(id: 'h', from: 'alice', to: b.dest, units: she('7'), kind: 'receive', height: 9, confirmed: false),
    );
    b.ledger.bounceHeights([9]);
    b.ledger.settleTo(b.ledger.bookTip + 1);
    b.ledger.scanToTip();
    expect(b.ledger.spendableNanos(b.dest), b.ledger.spendableOwnedNanos(b.id.address, paymentCode: b.id.paymentCode));
    expect(b.ledger.spendableNanos(b.dest), shown);
  });
}
