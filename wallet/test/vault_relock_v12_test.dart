import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('epoch-end relock counts the vault position, not the multiples box', () {
    expect(
      epochEndLockSets(portalNanos: kPiSheNanos * 2, typedSets: 1),
      2,
      reason: 'a two-pi vault locks twice, whatever the multiples box says',
    );
    expect(
      epochEndLockSets(portalNanos: kPiSheNanos - 1, typedSets: 4),
      0,
      reason: 'less than one pi is not a lock',
    );
    expect(epochEndLockSets(portalNanos: 0, typedSets: 3), 0);
  });
}
