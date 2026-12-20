// A desktop wallet opens with nothing to set up (orders C-1142 and C-1157): the new chain's
// wallet library and the wallet's prover are inside the bundle the build makes, at the places
// the wallet looks for them (qr_wallet_ffi.dart, qr_prover.dart). This reads the two CMake
// files as text: each names both files, stops the configure with a plain line when one has not
// been built, and installs both into the bundle's library folder.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_prover.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart';

void main() {
  for (final platform in ['windows', 'linux']) {
    test('$platform: the wallet library and the prover are built into the bundle, where the wallet looks', () {
      final text = File('$platform/CMakeLists.txt').readAsStringSync();
      final sep = platform == 'windows' ? r'\' : '/';
      const exe = 'EXE';
      // Where the wallet looks, as a place under the folder of its executable.
      final library = qrWalletBundledLibrary(operatingSystem: platform, exeDir: exe);
      final prover = qrProverBundledPath(operatingSystem: platform, exeDir: exe);
      final inLib = platform == 'windows' ? '$exe$sep' : '$exe${sep}lib$sep';
      expect(library, startsWith(inLib));
      expect(prover, startsWith(inLib));
      // The bundle's library folder is that place.
      expect(text, contains(platform == 'windows' ? r'set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")' : r'set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")'));

      for (final (path, how) in [(library, 'FILES'), (prover, 'PROGRAMS')]) {
        final name = path.substring(inLib.length);
        // A variable is set to a built file of that name...
        final named = RegExp(r'set\((\w+) "[^"\n]*/' + RegExp.escape(name) + r'"\)').firstMatch(text);
        expect(named, isNotNull, reason: '$name is named');
        final v = named!.group(1)!;
        // ...the configure stops when it is not there (after the bundle prefix is chosen)...
        final checked = RegExp(r'foreach\(\w+ [^)]*"\$\{' + v + r'\}"[^)]*\)\s*if\(NOT EXISTS "\$\{\w+\}"\)\s*message\(FATAL_ERROR ').firstMatch(text);
        expect(checked, isNotNull, reason: 'a missing $name stops the configure');
        expect(checked!.start, greaterThan(text.indexOf('if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)')));
        // ...and it is installed into the bundle's library folder, the prover as a program.
        expect(text, contains('install($how "\${$v}" DESTINATION "\${INSTALL_BUNDLE_LIB_DIR}"'), reason: '$name is installed');
      }
    });
  }

  // A Windows machine that never installed the Visual C++ redistributable has no MSVCP140.dll
  // or VCRUNTIME140.dll. The wallet and its plugins carry that runtime inside themselves.
  test('windows: the C and C++ runtime is linked in, for the wallet and for the plugins\' own projects', () {
    final text = File('windows/CMakeLists.txt').readAsStringSync();
    final project = text.indexOf('project(shear_wallet');
    expect(project, greaterThan(0));
    for (final line in [
      'cmake_policy(SET CMP0091 NEW)',
      'set(CMAKE_POLICY_DEFAULT_CMP0091 NEW)',
      r'set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")',
    ]) {
      expect(text.indexOf(line), inInclusiveRange(0, project), reason: '$line, before the project is declared');
    }
    expect(text, isNot(contains('MultiThreadedDLL')));
  });

  // The CMake files stop a configure without the two natives, so each place that builds a
  // desktop wallet builds them first, through the one script.
  group('every desktop build makes the wallet library and the prover first', () {
    const script = 'crypto/native/qr/build-desktop-natives.sh';
    const sites = [
      ('../.github/workflows/wallet-windows.yml', 'flutter build windows --release'),
      ('../.github/workflows/wallet-release.yml', 'flutter build windows --release'),
      ('../.github/workflows/wallet-release.yml', 'flutter build linux --release'),
      ('../.github/workflows/wallet-linux.yml', 'flutter build linux --release'),
      ('pack/build_linux.sh', 'flutter build linux --release'),
      ('pack/pack_linux_de.sh', 'flutter build linux --release'),
      ('../scripts/packaging/build-inside.sh', 'flutter build linux --release'),
    ];
    for (final (file, build) in sites) {
      test('$file, before $build', () {
        final text = File(file).readAsStringSync();
        var from = 0, builds = 0;
        while (true) {
          final at = text.indexOf(build, from);
          if (at < 0) break;
          builds++;
          // The job (or script) that holds this build line runs the script above it.
          final job = text.lastIndexOf('\n    runs-on:', at);
          final call = text.lastIndexOf('/build-desktop-natives.sh', at);
          expect(call, greaterThan(job < 0 ? 0 : job), reason: '$file runs $script before "$build"');
          from = at + build.length;
        }
        expect(builds, greaterThan(0), reason: '$file builds the desktop wallet');
      });
    }

    test('the script fetches the pinned Binius64, builds both with the lock file, scans, checks and strips', () {
      final text = File('../$script').readAsStringSync();
      final order = [
        'binius-spend/fetch-binius64.sh',
        'cargo build --release --locked',
        'wallet/build.sh',
        'scripts/isa_scan.py" "\$BUILT_LIB" "\$BUILT_EXE"',
        'for f in "\$BUILT_LIB" "\$BUILT_EXE"; do',
        '--strip-all -o "\$f.stripped" "\$f"',
        'mv -f "\$f.stripped" "\$f"',
      ];
      var at = -1;
      for (final step in order) {
        final next = text.indexOf(step, at + 1);
        expect(next, greaterThan(at), reason: '$step, in order');
        at = next;
      }
      expect(text, contains('no-gcc-runtime "\$BUILT_LIB" "\$BUILT_EXE"'));
      expect(text, contains('no-mingw-runtime "\$BUILT_LIB" "\$BUILT_EXE"'));
      // A second run must not scan the files the first one stripped. Both are removed before the
      // build, and neither is ever stripped in place: cargo's own copy is the same file.
      expect(text, isNot(contains('--strip-all "\$BUILT_LIB"')));
      final removed = text.indexOf('rm -f "\$BUILT_LIB" "\$BUILT_EXE"');
      expect(removed, inExclusiveRange(0, text.indexOf('cargo build --release --locked')), reason: 'the two files are removed before they are built');
      // The scan reads function names, so nothing strips before it.
      expect(text, contains('unset CARGO_ENCODED_RUSTFLAGS CARGO_PROFILE_RELEASE_STRIP'));
    });

    test('the packaging image leaves the two stripped files out of its second scan and drops their build trees', () {
      final text = File('../scripts/packaging/build-inside.sh').readAsStringSync();
      expect(text, contains("! -name 'libshear_qr_wallet.so'"));
      expect(text, contains(r'"${SRC}/crypto/native/qr/wallet/target" "${SRC}/crypto/native/qr/binius-spend/target"'));
      expect(text, contains(r'"${SRC}/crypto/native/qr/binius64-s128"'));
    });
  });

  // Lanes C-1162, Codebase Auditor F2. A Windows zip is refused when the wallet library or the
  // prover is not in the bundle, or when either would load a MinGW runtime DLL that a clean
  // Windows machine does not have.
  test('windows zip: the wallet library and the prover are in it and import no MinGW runtime', () {
    final text = File('pack/zip_windows.py').readAsStringSync();
    expect(text, contains('QR_BINS = ("shear_qr_wallet.dll", "shear-qr-binius-spend.exe")'));
    final found = text.indexOf('qr_bins = [os.path.join(BUNDLE, n) for n in QR_BINS]');
    final checked = text.indexOf('release_notices.assert_no_mingw_runtime([sodium, *qr_bins])');
    final zipped = text.indexOf('with zipfile.ZipFile(out, "w"');
    expect(found, greaterThan(0));
    expect(checked, inExclusiveRange(found, zipped), reason: 'checked before the zip is written');
    expect(text.substring(found, checked), contains('sys.exit(f"missing {b}: run crypto/native/qr/build-desktop-natives.sh before flutter build windows")'));
    // And the written zip is read back for both, at its root beside shear_wallet.exe.
    expect(text.substring(zipped), contains('for n in QR_BINS:\n        if n not in names:\n            sys.exit(f"missing {n} at zip root")'));
  });
}
