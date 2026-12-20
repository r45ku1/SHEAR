import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart' show kMagicMainnet;
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show lockTermOf, lockUnlockPeriod, vaultEpochBlocksFor;

void main() {
  test('mainnet epoch is 150 days and the cutoff is the last 28', () {
    expect(kReserveEpochDaysMainnet, 150);
    expect(kReserveJoinCutoffDaysMainnet, 28);
    expect(vaultEpochBlocksFor(kMagicMainnet), 144000);
  });

  test('a lock before day 122 keeps its locked return and a lock on day 122 earns in the next epoch', () {
    const bps = 281;
    final claim = stakeClaimNanos(bps: bps, magic: kMagicMainnet);
    expect(claim, isNotNull);
    const open = 122 * 960;
    // C-820 item 2: a lock in the cutoff is a lock of the next epoch. Its
    // leaf carries that epoch's unlock (32), not the old arrival period (13).
    expect(lockUnlockPeriod(open - 1, kMagicMainnet), 16);
    expect(lockUnlockPeriod(open, kMagicMainnet), 32);
    expect(lockTermOf(open, kMagicMainnet).late, isTrue);
    final early = lockedReturnForEpochNanos(
      epoch: 0,
      bps: bps,
      magic: kMagicMainnet,
      locks: [(height: open - 1, unlock: lockUnlockPeriod(open - 1, kMagicMainnet))],
    );
    final late = lockedReturnForEpochNanos(
      epoch: 0,
      bps: bps,
      magic: kMagicMainnet,
      locks: [(height: open, unlock: lockUnlockPeriod(open, kMagicMainnet))],
    );
    final lateNext = lockedReturnForEpochNanos(
      epoch: 1,
      bps: bps,
      magic: kMagicMainnet,
      locks: [(height: open, unlock: lockUnlockPeriod(open, kMagicMainnet))],
    );
    expect(early, greaterThan(claim! * 2));
    expect(late, 0, reason: 'nothing in the epoch it was mined in');
    expect(lateNext, claim * 16, reason: 'the sixteen periods of the next epoch');
  });
}
