import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('the cutoff remark follows the sealed height', () {
    final width = kReserveEpochDays * kVaultDayBlocks;
    final cut = kReserveJoinCutoffDays * kVaultDayBlocks;
    final first = width - cut;
    final atCut = reserveHeightClock(first);
    expect(atCut.cutoff, isTrue);
    expect(atCut.daysLeft, kReserveJoinCutoffDays);
    expect(atCut.dayOfEpoch, (first ~/ kVaultDayBlocks) + 1);
    final before = reserveHeightClock(first - 1);
    expect(before.cutoff, isFalse);
    final open = reserveHeightClock(0);
    expect(open.cutoff, isFalse);
    expect(open.daysLeft, kReserveEpochDays);
    expect(open.dayOfEpoch, 1);
  });
}
