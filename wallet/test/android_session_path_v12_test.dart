// The Android session file sits in the sandbox of the app that is installed:
// a build with an id suffix keeps its own file and never names the release
// install's folder.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

List<int> _cmdline(String name) => [...utf8.encode(name), 0, 0, 0];

void main() {
  const release = 'com.shear.shear_wallet';
  const releasePath = '/data/user/0/com.shear.shear_wallet/files/Shear/session.json';

  test('the release install keeps its exact session path', () {
    expect(ShearSession.androidPackageOf(_cmdline(release)), release);
    expect(ShearSession.androidStorePath(release), releasePath);
  });

  test('a build with an id suffix resolves to its own sandbox, not the release one', () {
    const id = 'com.shear.shear_wallet.mhtest';
    final package = ShearSession.androidPackageOf(_cmdline(id));
    expect(package, id);
    final path = ShearSession.androidStorePath(package);
    expect(path, '/data/user/0/$id/files/Shear/session.json');
    expect(path.contains('/$release/'), isFalse);
  });

  test('a process name with a service part gives the package alone', () {
    expect(
      ShearSession.androidPackageOf(_cmdline('com.shear.shear_wallet.mhtest:follow')),
      'com.shear.shear_wallet.mhtest',
    );
  });

  test('a cmdline that is no package name gives none, and the path falls back to the release id', () {
    for (final bad in ['', 'app_process', '../../etc', 'com.shear/../x', 'com..shear', '/system/bin/sh']) {
      expect(ShearSession.androidPackageOf(_cmdline(bad)), isNull, reason: bad);
    }
    expect(ShearSession.androidPackageOf(const []), isNull);
    expect(ShearSession.androidStorePath(null), releasePath);
  });
}
