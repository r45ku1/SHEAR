import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('a ballot close is the first height of the next epoch', () {
    const open = 100;
    expect(
      voteCloseHeightOf(open),
      open + kReserveEpochDays * kVaultDayBlocks,
    );
    expect(voteCloseHeightOf(-1), isNull);
  });
}
