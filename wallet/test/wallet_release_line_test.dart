// The line in Closure that names the wallet: the release's name and the build number, so a user can tell
// this wallet from an earlier one. The build number on screen is
// the one of wallet/pubspec.yaml, which is Android's versionCode (scripts/wallet_pin.sh): an update is
// installed over 11.3.0 (build 101) only with a higher one.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';

void main() {
  test('the wallet names its release and its build, and the build is the one of pubspec.yaml, above that of 11.3.0', () {
    final version = RegExp(r'^version: (\d+\.\d+\.\d+)\+(\d+)$', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync().replaceAll('\r', ''))!;
    expect(version.group(1), kWalletVersion);
    expect(int.parse(version.group(2)!), kWalletBuild);
    expect(kWalletBuild, greaterThan(102), reason: 'an update over the published 11.3.2');
    expect(kWalletRelease, '11.3.3');
    expect(kWalletVersion, kWalletRelease, reason: 'the title bar, the licences and the tip report show the full version too');
    expect(kWalletReleaseLine, 'Shear $kWalletRelease (build $kWalletBuild)');
    expect(File('lib/main.dart').readAsStringSync(), contains("SheText(kWalletReleaseLine, key: const Key('wallet-version'))"));
  });
}
