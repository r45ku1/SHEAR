// The wallet's desktop builds install the app into its own build bundle: the
// CMake files set CMAKE_INSTALL_PREFIX to the bundle when the prefix is still
// CMake's default. That check (CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT) is
// true only on the first configure. Both files made it after steps that can
// stop a configure (Windows: the missing-libsodium.dll error, the Flutter and
// plugin subdirectories; Linux: GTK's pkg-config check and the same
// subdirectories). A first configure stopped there cached CMake's default
// prefix, and every later build installed into it: on the laptop (7 Dec 2026)
// the Windows money-flow build, retried once libsodium.dll was in place,
// failed writing C:/Program Files/shear_wallet; a build run as root on Linux
// would have written into /usr/local with no error at all.
//
// The prefix is now chosen before anything that can stop a configure.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The commands in [text] that can stop a configure before the prefix is set.
final _canStop = RegExp(
  r'^\s*(add_subdirectory|include|find_package|pkg_check_modules)\s*\(|FATAL_ERROR',
  multiLine: true,
);

void main() {
  for (final platform in ['windows', 'linux']) {
    test('$platform/CMakeLists.txt chooses the install prefix before anything that can stop a configure', () {
      final text = File('$platform/CMakeLists.txt').readAsStringSync();
      final prefix = text.indexOf('if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)');
      expect(prefix, greaterThan(0), reason: 'the bundle prefix default is still there');
      expect(
        RegExp(r'set\(CMAKE_INSTALL_PREFIX "\$\{BUILD_BUNDLE_DIR\}" CACHE PATH "\.\.\." FORCE\)')
            .hasMatch(text.substring(prefix)),
        isTrue,
        reason: 'it sets the bundle dir',
      );
      final bundle = text.indexOf('set(BUILD_BUNDLE_DIR ');
      expect(bundle, inInclusiveRange(0, prefix), reason: 'BUILD_BUNDLE_DIR is set before the prefix uses it');
      final before = _canStop.allMatches(text.substring(0, prefix)).map((m) => m.group(0)!.trim()).toList();
      expect(before, isEmpty, reason: 'a configure stopped by one of these caches CMake\'s default prefix');
      // Nothing installs anywhere else: every install() destination is under
      // the prefix (or the bundle's own data and lib dirs, which are).
      for (final m in RegExp(r'DESTINATION\s+"([^"]+)"').allMatches(text)) {
        expect(m.group(1)!, anyOf(startsWith(r'${CMAKE_INSTALL_PREFIX}'), startsWith(r'${INSTALL_BUNDLE_')),
            reason: 'install destination ${m.group(1)}');
      }
    });
  }
}
