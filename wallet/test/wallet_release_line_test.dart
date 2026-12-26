// The line in Closure that names the wallet: the release's name and the build number, so a user can tell
// this wallet from the one of 11.3.0, whose packs have the same file names. The build number on screen is
// the one of wallet/pubspec.yaml, which is Android's versionCode (scripts/wallet_pin.sh): an update is
// installed over 11.3.0 (build 101) only with a higher one.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';

void main() {
  test('the wallet names its release and its build, and the build is the one of pubspec.yaml, above that of 11.3.0', () {
    final version = RegExp(r'^version: (\d+\.\d+)\.0\+(\d+)$', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync().replaceAll('\r', ''))!;
    expect(version.group(1), kWalletVersion, reason: 'the short pin is unchanged');
    expect(int.parse(version.group(2)!), kWalletBuild);
    expect(kWalletBuild, greaterThan(101), reason: 'an update over the published 11.3.0');
    expect(kWalletRelease, '11.3.2');
    expect(kWalletRelease, startsWith('$kWalletVersion.'), reason: 'a release of this pin');
    expect(kWalletReleaseLine, 'Shear $kWalletRelease (build $kWalletBuild)');
    expect(File('lib/main.dart').readAsStringSync(), contains("SheText(kWalletReleaseLine, key: const Key('wallet-version'))"));
  });
}
