import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('two whole pi sets fit when spendable covers both fees', () {
    const depth = 0;
    final fee = builtLockFeeNanos();
    expect(fee, kLevyCapNanos);
    final unit = kPiSheNanos + fee + 1;
    final spendable = BigInt.from(unit * 2);
    expect(reserveLockSetsCap(spendableNanos: spendable, depth: depth), 2);
    expect(
      reserveLockSetsCap(spendableNanos: spendable - BigInt.one, depth: depth),
      1,
    );
    expect(
      reserveLockSetsCap(spendableNanos: BigInt.from(unit) - BigInt.one, depth: depth),
      0,
    );
  });

  test('a full mempool does not change the lock fee the seal pays', () {
    const quietDepth = 0;
    const busyDepth = 2048;
    final unit = kPiSheNanos + builtLockFeeNanos() + 1;
    final spendable = BigInt.from(unit * 2);
    final quiet = reserveLockSetsCap(spendableNanos: spendable, depth: quietDepth);
    final busy = reserveLockSetsCap(spendableNanos: spendable, depth: busyDepth);
    expect(quiet, 2);
    expect(busy, quiet);
  });

  test('a count past 16 is one pi per transaction and drops none', () {
    final batches = reserveLockBatches(20);
    expect(batches.fold<int>(0, (a, b) => a + b), 20);
    expect(batches.every((n) => n >= 1 && n <= 16), isTrue);
    expect(batches, List<int>.filled(20, 1));
    expect(reserveLockSetsRemark(sets: 5, cap: 1), 'Spendable covers x1, not x5.');
    expect(reserveLockSetsRemark(sets: 2, cap: 2), isNull);
  });

  test('the lock cap reserves the fee the production seal pays', () {
    // sealWalletLockTx pays kLevyCapNanos when the post passes no fee.
    // _sendSealedLock also keeps one nano so the change output is not zero.
    // A spendable that covers only the weight floor does not fund that lock.
    final floorOnly = BigInt.from(kPiSheNanos + kLevyFloorUnits);
    expect(
      reserveLockSetsCap(spendableNanos: floorOnly, depth: 0),
      0,
      reason: 'a floor quote funds a lock the seal cannot pay',
    );
    final one = BigInt.from(kPiSheNanos + kLevyCapNanos + 1);
    expect(reserveLockSetsCap(spendableNanos: one, depth: 0), 1);
    expect(reserveLockSetsCap(spendableNanos: one - BigInt.one, depth: 0), 0);
    expect(
      reserveLockSetsCap(spendableNanos: one, depth: 2048),
      1,
      reason: 'the seal fee stays the cap when the mempool is full',
    );
  });
}
