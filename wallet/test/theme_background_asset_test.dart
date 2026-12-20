// The background pictures of the wallet: the dark theme draws the picture named here by its
// digest, and the light theme keeps the one it had. One file each, the same on every platform.
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_theme.dart';

String _digest(String path) => sha256.convert(File(path).readAsBytesSync()).toString();

void main() {
  test('the dark theme draws the dark picture, the light theme the light one', () {
    expect(mistyHarbourAsset(Brightness.dark), kMistyHarbourDark);
    expect(mistyHarbourAsset(Brightness.light), kMistyHarbourLight);
    expect(kMistyHarbourDark, isNot(kMistyHarbourLight));
  });

  test('the dark background is the picture ordered for it', () {
    expect(_digest(kMistyHarbourDark), 'ce3876d29937713ac4384ce9731fd607bf3d135ffb886849ef778243aff50c59');
  });

  test('the light background is the one it was', () {
    expect(_digest(kMistyHarbourLight), 'b76edb19ef13f330e6ede2de5b170081aa8fd45f6c7d5ae13422c086884eb053');
  });

  test('both pictures are in the pack', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('    - $kMistyHarbourDark\n'));
    expect(pubspec, contains('    - $kMistyHarbourLight\n'));
  });
}
