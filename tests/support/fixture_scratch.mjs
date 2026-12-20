/**
 * Loaded first by every node script that the wallet's Dart tests start and that opens a store (PA6-1,
 * PA7-1; tests/test_seal_keys_scratch_guard.js). The shared test
 * scratch keeps the fixture's book.seal keys in a folder of its own (tests/support/temp_dirs.js),
 * removed when the process exits. The Dart tests stop a fixture with a signal, which skips the
 * exit hooks; here a signal ends the process through exit, so the folder goes with it.
 */
import './temp_dirs.js';

for (const [signal, code] of [['SIGTERM', 143], ['SIGINT', 130]]) {
  process.once(signal, () => process.exit(code));
}
