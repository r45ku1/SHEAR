import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/pool_self_check.dart';

void main() {
  test('an unset pool stays generic; the answer is read against the host set, never a miner list', () {
    final ok = poolSelfCheck(
      poolBase: 'https://pool.example',
      answer: {'ok': true, 'poolHost': 'pool.example', 'poolFee': '0.5%'},
    );
    expect(ok.fee, '0.5%');
    expect(ok.host, 'pool.example');
    expect(ok.wording, 'Pool verified as pool.example. Pool fee 0.5%.');

    final noFee = poolSelfCheck(poolBase: 'https://pool.example', answer: {'ok': true, 'poolHost': 'pool.example'});
    expect(noFee.wording, 'Pool verified as pool.example. Pool fee not published.');

    // A miner list in the answer proves nothing and is not read.
    final other = poolSelfCheck(
      poolBase: 'https://pool.example',
      answer: {
        'ok': true,
        'poolHost': 'relay.example',
        'poolFee': '0.5%',
        'miners': [
          {'dest': 'ssa1own', 'mining': true},
        ],
      },
    );
    expect(other.host, isNull);
    expect(other.fee, isNull);
    expect(other.wording, 'This pool did not prove it is pool.example.');
  });
}
