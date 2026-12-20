import 'package:flutter_test/flutter_test.dart';

import '../bin/e2e_cli.dart' as driver;

/// flutter_tester can compile this package. node/tests/e2e/cli_wallet.mjs
/// starts it with SHEAR_E2E_CTL (and SHEAR_E2E_CHECKPOINT on leg 2); it runs
/// until the harness says bye. It lives outside test/, so no wallet CI run
/// picks it up.
void main() {
  test('e2e CLI driver', () async {
    await driver.main();
  }, timeout: Timeout.none);
}
