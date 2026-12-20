import 'package:flutter_test/flutter_test.dart';

import '../bin/e2e_wallet.dart' as driver;

/// flutter_tester can compile this package. node/tests/e2e/net.js starts it
/// with SHEAR_E2E_CTL, SHEAR_E2E_RPC and SHEAR_E2E_MAGIC; it runs until the
/// harness says bye. It lives outside test/, so no wallet CI run picks it up.
void main() {
  test('e2e wallet driver', () async {
    await driver.main();
  }, timeout: Timeout.none);
}
