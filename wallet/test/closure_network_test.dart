// The wallet's built-in node names its network (Raskul GO, PR 2). The node no
// longer defaults to testnet when SHEAR_NETWORK is unset, so the spawn
// environment must carry the wallet's own book, whatever the user's env says.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_identity.dart' show kBookMagic;

void main() {
  test('the built-in node is started on the wallet book', () {
    for (final mode in ClosureSendMode.values) {
      for (final android in [false, true]) {
        final env = closureSpawnEnv(mode, android: android, dataDir: '/tmp/shear-node');
        expect(env['SHEAR_NETWORK'], kBookMagic, reason: '$mode android=$android');
      }
    }
  });
}
