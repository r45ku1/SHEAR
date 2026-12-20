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

  test('the pictures are in the pack', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('    - $kMistyHarbourDark\n'));
    expect(pubspec, contains('    - $kMistyHarbourDarkLandscape\n'));
    expect(pubspec, contains('    - $kMistyHarbourLight\n'));
  });

  test('the wide dark background is the picture ordered for it', () {
    expect(_digest(kMistyHarbourDarkLandscape), '42b7430cdbc91a1b25c456d7420045b1cb88523231b4b7c67c2dcea74158bf47');
    expect(kMistyHarbourDarkLandscape, isNot(kMistyHarbourDark));
  });

  test('a dark window wider than it is tall draws the wide picture; every other window draws as before', () {
    // a desktop window and a phone on its side
    expect(mistyHarbourAssetFor(Brightness.dark, const Size(1280, 720)), kMistyHarbourDarkLandscape);
    expect(mistyHarbourAssetFor(Brightness.dark, const Size(915, 412)), kMistyHarbourDarkLandscape);
    // a phone upright, and a square window
    expect(mistyHarbourAssetFor(Brightness.dark, const Size(412, 915)), kMistyHarbourDark);
    expect(mistyHarbourAssetFor(Brightness.dark, const Size(800, 800)), kMistyHarbourDark);
    // the light theme has one picture at every shape
    expect(mistyHarbourAssetFor(Brightness.light, const Size(1280, 720)), kMistyHarbourLight);
    expect(mistyHarbourAssetFor(Brightness.light, const Size(412, 915)), kMistyHarbourLight);
  });

  test('both screens that draw the background ask by the shape of the window', () {
    for (final f in ['lib/main.dart', 'lib/qr_shell.dart']) {
      final src = File(f).readAsStringSync();
      expect(src, contains('mistyHarbourAssetFor('), reason: f);
      expect(src, isNot(contains('mistyHarbourAsset(')), reason: '$f draws by brightness alone');
    }
  });
}
