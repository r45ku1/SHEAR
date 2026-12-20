// W33 (PA round 3 P3-2, wallet side): the miner stats commands send the
// tag, the delegation and the session. Over cleartext http they go only to
// this device; a pool off it must be https. The refusal comes first, before
// the wallet is opened or anything is sent.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';

void main() {
  test('W33: miner-stats and revoke-links refuse an http pool that is not on this device', () async {
    final dir = await Directory.systemTemp.createTemp('shear-w33-');
    addTearDown(() => dir.delete(recursive: true));
    for (final cmd in ['miner-stats', 'revoke-links']) {
      for (final (args, env) in [
        (['--pool', 'http://pool.shear.digital'], const <String, String>{}),
        (const <String>[], const {'SHEAR_POOL_HTTP': 'http://pool.shear.digital'}),
      ]) {
        final err = StringBuffer();
        final code = await runShearCli(
          [cmd, '--store', '${dir.path}/none.json', ...args],
          stdout: StringBuffer(),
          stderr: err,
          env: env,
        );
        expect(code, 2, reason: '$cmd $args $env: $err');
        expect(err.toString().trim(), 'pool_host_only', reason: '$cmd $args $env');
      }
    }
  });
}
