// r46f ME46f-2 / VS46f-3: the integer rules under the projected figure
// (shear_reserve.dart stakeClaimNanos, arrivalPartNanos,
// lockedReturnForEpochNanos) against crypto/vault_accrual.js and the vector
// in specs/law.md.
//
// This file names functions the fix adds, so against the code before the fix
// it does not compile (a compile-fail red). The red by assertion is
// locked_return_projection_test.dart, through ShearReserve.rewards.
// Integer units only. Short lane; no mining.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_reserve.dart';

const int _bps = 281;

void main() {
  test('one stake claim, the 16 of an epoch and the arrival part are the law.md vector', () {
    for (final book in const [kBookMagic]) {
      expect(stakeClaimNanos(bps: _bps, magic: book), 551742209, reason: book);
      expect(arrivalPartNanos(lockHeight: 250, bps: _bps, magic: book), 496567988, reason: book);
      expect(
        lockedReturnForEpochNanos(epoch: 1, bps: _bps, magic: book, locks: const [(height: 3840, unlock: 32)]),
        8827875344,
        reason: '$book: 16 claims, never the whole-epoch floor 8827875356',
      );
    }
  });

  test('the arrival part is 0 on a period boundary and when the day boundary is the period end', () {
    expect(arrivalPartNanos(lockHeight: 1, bps: _bps, magic: kBookMagic), stakeClaimNanos(bps: _bps, magic: kBookMagic));
    expect(arrivalPartNanos(lockHeight: 80, bps: _bps, magic: kBookMagic), isNot(551742209));
    expect(arrivalPartNanos(lockHeight: 240, bps: _bps, magic: kBookMagic), 0);
    expect(arrivalPartNanos(lockHeight: 479, bps: _bps, magic: kBookMagic), 0);
    // An exact day boundary stays put (nextDayHeight): 264 to 480.
    expect(arrivalPartNanos(lockHeight: 264, bps: _bps, magic: kBookMagic), 496567988);
    // One day later: 288 to 480, 192 blocks, one floor.
    expect(
      arrivalPartNanos(lockHeight: 265, bps: _bps, magic: kBookMagic),
      (BigInt.from(kPiSheNanos) * BigInt.from(_bps) * BigInt.from(192) ~/ BigInt.from(38400000)).toInt(),
    );
  });

  test('mainnet takes its own epoch, period and day', () {
    // 144000 blocks an epoch, 9000 a period, a 960-block day.
    expect(
      stakeClaimNanos(bps: _bps, magic: kMagicMainnet),
      (BigInt.from(kPiSheNanos) * BigInt.from(_bps) * BigInt.from(9000) ~/ BigInt.from(1440000000)).toInt(),
    );
    // Height 250 is inside period 1's 1,920-block grace, so the arrival is the full period.
    expect(
      arrivalPartNanos(lockHeight: 250, bps: _bps, magic: kMagicMainnet),
      stakeClaimNanos(bps: _bps, magic: kMagicMainnet),
    );
    // The first block outside that window stays pro rata from its own height.
    expect(
      arrivalPartNanos(lockHeight: 1920, bps: _bps, magic: kMagicMainnet),
      (BigInt.from(kPiSheNanos) * BigInt.from(_bps) * BigInt.from(9000 - 1920) ~/ BigInt.from(1440000000)).toInt(),
    );
  });

  test('claims are bounded by the epoch, the lock block and the unlock period', () {
    const claim = 551742209;
    int? of(int epoch, int height, int unlock) => lockedReturnForEpochNanos(
          epoch: epoch,
          bps: _bps,
          magic: kBookMagic,
          locks: [(height: height, unlock: unlock)],
        );
    expect(of(0, 250, 16), 496567988 + 14 * claim);
    // The next epoch: no arrival part, and no claim past the unlock period.
    expect(of(1, 250, 16), 0);
    expect(of(1, 250, 32), 16 * claim);
    // Unlocks inside the epoch: only the periods before the unlock.
    expect(of(1, 250, 20), 4 * claim);
    // A lock mined after the epoch earns nothing in it.
    expect(of(0, 3840, 32), 0);
    // A lock in the block of a period start is in that period's root.
    expect(of(0, 240, 16), 15 * claim);
    expect(of(0, 241, 16), 14 * claim + arrivalPartNanos(lockHeight: 241, bps: _bps, magic: kBookMagic)!);
  });

  test('a rate of 0 pays 0, and an unknown input gives no figure', () {
    expect(lockedReturnForEpochNanos(epoch: 0, bps: 0, magic: kBookMagic, locks: const [(height: 250, unlock: 16)]), 0);
    expect(lockedReturnForEpochNanos(epoch: 0, bps: _bps, magic: kBookMagic, locks: const []), 0);
    expect(lockedReturnForEpochNanos(epoch: 0, bps: _bps, magic: '', locks: const [(height: 250, unlock: 16)]), isNull);
    expect(lockedReturnForEpochNanos(epoch: 0, bps: -1, magic: kBookMagic, locks: const [(height: 250, unlock: 16)]), isNull);
    expect(lockedReturnForEpochNanos(epoch: -1, bps: _bps, magic: kBookMagic, locks: const [(height: 250, unlock: 16)]), isNull);
    expect(lockedReturnForEpochNanos(epoch: 0, bps: _bps, magic: kBookMagic, locks: const [(height: 0, unlock: 16)]), isNull);
    expect(stakeClaimNanos(bps: _bps, magic: ''), isNull);
    expect(arrivalPartNanos(lockHeight: 250, bps: _bps, magic: ''), isNull);
  });
}
