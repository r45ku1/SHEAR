// Round 21 lane Supply (S21-1), superseded by the owner cards of 30 Nov
// (FUX22-2 / S22-4: a round's reward is its pot and hash bonus only): a round
// made of pending receives adds no coinbase row, so no round row can show a
// unit it does not hold. The receive keeps its exact units, in the book that
// took it and in a follow worker that was handed that book.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

/// 100000 SHE and 1 unit: its double is exactly 100000.0 (the unit is lost),
/// so only the units themselves name it.
const _units = 10000000000000001;

ShearTx _heightless(String dest) => ShearTx(
      id: 'recv-big',
      from: 'someone',
      to: dest,
      units: BigInt.from(_units),
      kind: 'receive',
      confirmed: false,
    );

void _check(ShearLedger l, String dest) {
  l.confirmRound(address: dest, height: 10);
  expect([for (final t in l.debugPosted) if (t.kind == 'coinbase') t], isEmpty,
      reason: 'a round of pending receives made a coinbase row');
  final row = l.debugPosted.singleWhere((t) => t.kind == 'receive');
  expect(row.units, BigInt.from(_units));
  expect(sheTextOrUnknown(row.units), '100000.00000000001');
}

void main() {
  test('S21-1: a round of pending receives adds no row; the receive keeps its units', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ledger.mergeChainTx(_heightless(dest));
    _check(ledger, dest);
  });

  test('S21-1: the same in a follow worker handed the book', () {
    final id = createIdentity();
    final gui = ShearLedger()..bindIdentity(id);
    final dest = gui.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    gui.mergeChainTx(_heightless(dest));
    final spec = gui.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true);
    final worker = newFollowWorkerLedger(null)..bindIdentity(id);
    worker.installCreditFollow(spec);
    _check(worker, dest);
  });
}
