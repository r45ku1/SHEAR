// Round 22 lane CA (CA-R22-1; owner card 29 Nov: close the SHE class): the
// Unconfirmed sum is exact only when every part had known units. A receive
// with no known units leaves it with no figure
// (owner ruling C-590: unknown units show a dash; WH23-1, CA-R23-1).
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

ShearTx _receive(String dest, {required String id, BigInt? units}) => ShearTx(
      id: id,
      from: 'someone',
      to: dest,
      units: units,
      kind: 'receive',
      confirmed: false,
    );

void main() {
  test('CA-R22-1: an Unconfirmed part with no known units: no figure is shown', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // A mempool pay whose units are not known: it adds nothing, and the sum
    // names no figure.
    ledger.mergeChainTx(_receive(dest, id: 'recv-pool'));
    final sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
    expect(sum.exact, isFalse);
    expect(formatSheSum(sum), kSheUnknown);
  });

  test('S23-2: an immature part with no known units: no figure is shown', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // An own-dest row at a height that is then dropped: bounceHeights adds an
    // immature entry for it, with no units.
    ledger.mergeChainTx(ShearTx(
        id: 'self-1', from: dest, to: dest, kind: 'send', height: 10, confirmed: false));
    ledger.bounceHeights([10]);
    final sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
    expect(sum.exact, isFalse, reason: 'an immature part with no known units was marked exact');
    expect(formatSheSum(sum), kSheUnknown);
  });

  test('CA-R22-1: every Unconfirmed part exact: the sum text is exact', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ledger.mergeChainTx(_receive(dest, id: 'recv-a', units: BigInt.parse('10000000000000007')));
    ledger.mergeChainTx(_receive(dest, id: 'recv-b', units: she('1.5')));
    final sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
    expect(sum.exact, isTrue);
    expect(sum.units, BigInt.parse('10000150000000007'));
    expect(formatSheSum(sum), '100001.50000000007');
  });
}
