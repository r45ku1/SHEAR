import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shear_wallet/shear_cli.dart';

import 'e2e_wallet.dart' show pinFromJson;

/// The real CLI (runShearCli, the whole path `bin/shear.dart` runs), driven
/// one command line at a time for the money-flow matrix
/// (node/tests/e2e/cli_wallet.mjs). The harness listens on SHEAR_E2E_CTL
/// (host:port); this program connects and answers each `{"argv":[...]}`
/// line with one line `E2E {"code":..,"out":..,"err":..}`.
///
/// Leg 2 runs a private chain on the real testnet book, mined from genesis
/// in the test, so the release checkpoint cannot name it: SHEAR_E2E_CHECKPOINT
/// (the harness's pin for that chain, JSON) goes in through the CLI's own
/// test seam ([debugCliCheckpoint]), as the wallet's CLI tests do. Nothing
/// else differs from `shear <argv>`.
///
/// Run by wallet/e2e/e2e_cli_test.dart under `flutter test`.
Future<void> main() async {
  final env = Platform.environment;
  final ctl = env['SHEAR_E2E_CTL'] ?? '';
  final at = ctl.lastIndexOf(':');
  if (at <= 0) throw StateError('e2e_cli needs SHEAR_E2E_CTL');
  debugCliCheckpoint = pinFromJson(env['SHEAR_E2E_CHECKPOINT']);
  // The CLI reads only the variables a user's shell would hand it.
  final cliEnv = <String, String>{
    for (final k in const ['SHEAR_NETWORK', 'SHEAR_WALLET_PASSWORD'])
      if (env[k] != null) k: env[k]!,
  };
  final sock = await Socket.connect(ctl.substring(0, at), int.parse(ctl.substring(at + 1)));
  try {
    await for (final line in utf8.decoder.bind(sock).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      Map<String, dynamic> reply;
      try {
        final cmd = Map<String, dynamic>.from(jsonDecode(line) as Map);
        if (cmd['bye'] == true) {
          sock.write('E2E ${jsonEncode({'ok': true, 'bye': true})}\n');
          await sock.flush();
          break;
        }
        final argv = [for (final a in (cmd['argv'] as List)) '$a'];
        final out = StringBuffer();
        final err = StringBuffer();
        final sw = Stopwatch()..start();
        final code = await runShearCli(argv, stdout: out, stderr: err, env: cliEnv);
        reply = {'ok': true, 'code': code, 'out': '$out', 'err': '$err', 'ms': sw.elapsedMilliseconds};
      } catch (e) {
        reply = {'ok': false, 'error': e.toString()};
      }
      sock.write('E2E ${jsonEncode(reply)}\n');
      await sock.flush();
    }
  } finally {
    await sock.close();
  }
}
