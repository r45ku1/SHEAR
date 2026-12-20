// The Linux money-flow leg pins libshear_admit.so by SHA-256 (a profile app
// loads the bundled lib only when its hash is compiled in). The flutter build
// then runs the wallet's CMake step, which builds the lib again through
// crypto/native/build-linux-admit-so.sh --locked. The runner pinned a plain
// `cargo build --release` instead: other RUSTFLAGS (no static-libgcc shim),
// other bytes, so the bundled lib failed its pin and every range check was
// refused (pool leg, 7 Dec 2026). The runner must build the lib the way the
// CMake step does, so that step finds it fresh and the pinned bytes ship.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final runner = File('integration_test/run_money_flow_linux.sh').readAsStringSync();
  final cmake = File('linux/CMakeLists.txt').readAsStringSync();
  final code = runner.split('\n').where((l) => !l.trimLeft().startsWith('#')).join('\n');

  test('the CMake step builds the lib through the build script, locked', () {
    expect(cmake, contains('crypto/native/build-linux-admit-so.sh" --locked'));
  });

  test('the runner builds the pinned lib with that same script and flag', () {
    expect(code, contains('crypto/native/build-linux-admit-so.sh --locked'));
    expect(RegExp(r'^\s*(if !\s*)?cargo build', multiLine: true).hasMatch(code), isFalse,
        reason: 'a plain cargo build makes other bytes than the CMake step ships');
  });

  test('sibling: the Windows runner builds the DLL the way the Windows CMake step does', () {
    final winCmake = File('windows/CMakeLists.txt').readAsStringSync();
    final winRunner = File('integration_test/run_money_flow_windows.ps1')
        .readAsStringSync()
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('#'))
        .join('\n');
    expect(winCmake, contains(r'COMMAND cargo build --release --manifest-path "${SHEAR_ADMIT_DIR}/Cargo.toml"'));
    expect(winRunner, contains("& cargo build --release --manifest-path (Join-Path \$admitDir 'Cargo.toml')"));
  });

  test('the runner pins the file that script builds', () {
    expect(code, contains('ADMIT_SO=../crypto/native/admit/target/release/libshear_admit.so'));
    expect(code, contains(r'sha256sum "$ADMIT_SO"'));
  });
}
