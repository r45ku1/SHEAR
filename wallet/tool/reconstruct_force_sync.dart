import 'dart:io';

import 'package:shear_wallet/shear_ledger.dart';

/// Live hasher sync through shipped [ShearLedger.syncCreditsNanos].
/// The figure is the scan. A node balance is not read.
Future<void> main(List<String> args) async {
  const dest =
      'ssa1q4ws2yd6xsedd7q0drkeup2c9wvan4xmps3zcglnz65nqvakrngcyv6xuylekk0rza8uusg9uzfdcktz6a5hq94gmp5';
  final base = args.isNotEmpty ? args[0] : 'http://127.0.0.1:8088';
  final http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 20);
  final pool = ShearPoolClient(baseUrl: base, http: http);
  final ledger = ShearLedger(pool: pool);
  stdout.writeln('source=syncCredits');
  stdout.writeln('base=$base');
  try {
    await ledger.syncCreditsNanos(dest);
  } catch (e) {
    stderr.writeln('FAIL syncCredits $e');
    exitCode = 1;
    http.close(force: true);
    return;
  }
  final wrote = sheText(ledger.spendableNanos(dest));
  final owedShown = sheTextOrUnknown(ledger.owedTowardPiNanos(dest));
  stdout.writeln('spendable=$wrote owedShown=$owedShown');
  stdout.writeln('syncCredits wrote the scan; a node balance is not the figure');
  http.close(force: true);
}
