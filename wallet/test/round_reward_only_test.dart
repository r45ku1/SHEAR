// FUX22-2 / S22-4 (owner cards 30 Nov: no row for no reward; a round's reward
// is its pot and hash bonus only): a pending receive has its own row, so a
// round never counts it again, in a coinbase row or in an immature entry.
// Unconfirmed after the round is what it was plus the round's reward.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

ShearTx _r(String dest, String id, int units) => ShearTx(
      id: id,
      from: 'someone',
      to: dest,
      units: BigInt.from(units),
      kind: 'receive',
      confirmed: false,
    );

void main() {
  late ShearIdentity id;
  late ShearLedger l;
  late String dest;
  setUp(() {
    id = createIdentity();
    l = ShearLedger()..bindIdentity(id);
    dest = l.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  });
  BigInt unconfirmed() => l.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode);
  List<ShearTx> coinbase() => [for (final t in l.debugPosted) if (t.kind == 'coinbase') t];

  test('a round of one receive and no reward: no row, Unconfirmed unchanged', () {
    l.mergeChainTx(_r(dest, 'r1', 150000000000));
    final before = unconfirmed();
    l.confirmRound(address: dest, height: 10);
    expect(coinbase(), isEmpty, reason: 'a round with no reward is not a coinbase');
    expect(unconfirmed(), before);
    expect(before, BigInt.from(150000000000));
  });

  test('a round of two receives and no reward: Unconfirmed unchanged', () {
    l.mergeChainTx(_r(dest, 'r1', 150000000000));
    l.mergeChainTx(_r(dest, 'r2', 225000000000));
    l.confirmRound(address: dest, height: 10);
    expect(coinbase(), isEmpty);
    expect(unconfirmed(), BigInt.from(375000000000), reason: 'the round counted the receives again');
  });

  test('a receive and a pot of 1: Unconfirmed is the receive plus the pot', () {
    l.mergeChainTx(_r(dest, 'r1', 150000000000));
    l.confirmRound(address: dest, height: 10, pot: she('1'));
    expect(coinbase().single.units, she('1'));
    expect(unconfirmed(), BigInt.from(250000000000), reason: 'the round counted the receive again');
  });

  test('a receive and a hash bonus: Unconfirmed is the receive plus the bonus', () {
    l.creditHash(dest, hashes: 1000);
    l.mergeChainTx(_r(dest, 'r1', 150000000000));
    l.confirmRound(address: dest, height: 10);
    expect(coinbase().single.units, BigInt.from(1000 * kHashBonusUnits));
    expect(unconfirmed(), BigInt.from(150000001000), reason: 'the round counted the receive again');
  });

  test('a reward alone is unchanged: pot 1, then a hash bonus', () {
    l.confirmRound(address: dest, height: 10, pot: she('1'));
    expect(unconfirmed(), BigInt.from(100000000000));
    l.creditHash(dest, hashes: 1000);
    l.confirmRound(address: dest, height: 11);
    expect(unconfirmed(), BigInt.from(100000001000));
    expect(coinbase(), hasLength(2));
  });

  test('S23-1 / CA-R23-2: a hash bonus on a rest frame counts once', () {
    l.creditHash(id.address, hashes: 1000);
    l.confirmRound(address: id.address, height: 10);
    expect(coinbase().single.units, BigInt.from(1000 * kHashBonusUnits), reason: 'the round read the hash row twice');
    expect(coinbase().single.hashUnits, BigInt.from(1000 * kHashBonusUnits));
    expect(unconfirmed(), BigInt.from(1000));
  });

  test('the receive row keeps its exact units through the round', () {
    l.mergeChainTx(_r(dest, 'r1', 10000000000000001));
    l.confirmRound(address: dest, height: 10);
    final row = l.debugPosted.singleWhere((t) => t.kind == 'receive');
    expect(row.height, 10);
    expect(row.units, BigInt.from(10000000000000001));
    expect(sheTextOrUnknown(row.units), '100000.00000000001');
  });
}
