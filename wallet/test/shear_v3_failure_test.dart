import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_v3_ffi.dart' show shearV3Backend, shearV3Native;

/// A hash that fails in libshear_v3 is no digest: the library returns a
/// non-zero status, and the binding must give null, never the output bytes
/// (a zero digest meets any target).
///
/// Run in the wallet suite (the release library, native/build-shear-v3.sh) it
/// checks the golden digest. The failure runs need SHEAR_V3_LIB pointing at a
/// libshear_v3 built with -DSHEAR_TEST_HOOKS, and one of:
/// - SHEAR_TEST_FAIL_HASH=1: shear_hash takes its -1 path (out zeroed);
/// - SHEAR_TEST_V3_STATUS_ONLY=1: the export returns a failed status with
///   non-zero bytes in out, so only the binding's status check stops them.
/// Each failure run first checks that that library is the one loaded and
/// that its seam fired, so a missing or wrong library cannot pass.

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _selftestHeader() => Uint8List(128)..[0] = 1;

void main() {
  test('a failed hash is null, never a digest; a good one is the golden digest', () {
    final env = Platform.environment;
    final forced = env['SHEAR_TEST_FAIL_HASH'] == '1';
    final statusOnly = env['SHEAR_TEST_V3_STATUS_ONLY'] == '1';
    if (!forced && !statusOnly) {
      final got = shearV3Native(_selftestHeader());
      expect(got, isNotNull, reason: 'build libshear_v3 first (native/build-shear-v3.sh)');
      expect(_hex(got!), 'e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4');
      return;
    }
    final path = env['SHEAR_V3_LIB'];
    expect(path, isNotNull, reason: 'a failure run needs SHEAR_V3_LIB (the hooks build)');
    expect(File(path!).existsSync(), isTrue, reason: 'SHEAR_V3_LIB $path does not exist');
    expect(shearV3Backend(), 'interpreter', reason: 'the binding did not load $path');
    final lib = DynamicLibrary.open(path);
    final fired = lib.lookupFunction<Int32 Function(), int Function()>(
        forced ? 'shear_test_forced_failures' : 'shear_v3_test_status_only_fired');
    final before = fired();
    final got = shearV3Native(_selftestHeader());
    expect(fired(), greaterThan(before), reason: 'the failure seam did not fire');
    expect(got, isNull, reason: 'a failed hash came back as ${got == null ? '' : _hex(got)}');
  });
}
