import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/mine_view_key.dart';

void main() {
  test('a miner stats signature names the pool host', () {
    final challenge = Uint8List(32);
    final bare = mineViewWalletMessage('session', 'shear-testnet-v12', 'fee', 'tag', challenge);
    final bound = mineViewWalletMessage(
      'session',
      'shear-testnet-v12',
      'fee',
      'tag',
      challenge,
      origin: 'pool.example',
    );
    expect(bound, isNot(bare), reason: 'the pool host is inside the signed bytes');
    expect(mineViewOrigin('https://Pool.Example'), 'pool.example');
    expect(mineViewOrigin('https://pool.example:8443/stats'), 'pool.example:8443');
  });
}
