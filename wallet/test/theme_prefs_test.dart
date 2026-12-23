// The dark/light choice is kept across a restart (Owner card, 21 Dec 2026: a small clear-text
// prefs file beside session.json, holding the theme only). It is read before the first frame,
// so a locked wallet opens in the user's theme; a toggle on the lock screen is kept, though the
// sealed session cannot be written then; and a wallet that kept its theme only inside the seal
// (before this file) gets it back once unlocked, and the file from then on.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_theme_prefs.dart';

const _pw = 'test-pass-1';

Future<Directory> _sealed(WidgetTester tester, {bool sealedDark = false}) async {
  final dir = Directory.systemTemp.createTempSync('theme-prefs-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  await tester.runAsync(() async {
    final s = ShearSession(store: File('${dir.path}/session.json'));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    s.darkMode = sealedDark;
    await s.persist();
  });
  return dir;
}

/// The app as a fresh start opens it: a new session object on the folder, still locked.
Future<ShearSession> _start(WidgetTester tester, Directory dir) async {
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() => session.loadOrCreate());
  expect(session.needsUnlock, isTrue, reason: 'control: the seal is locked');
  await tester.pumpWidget(ShearWalletApp(session: session, ledger: ShearLedger(), skipPoolSync: true));
  return session;
}

/// The app closed: its boot work done first, so no timer of it is left over.
Future<void> _close(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

ThemeMode _mode(WidgetTester tester) => tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode!;

File _prefs(Directory dir) => File('${dir.path}/$kShearThemePrefsName');

Future<void> _settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
}

void main() {
  test('the prefs file: clear text, the theme only, and anything else reads as no choice', () async {
    final dir = Directory.systemTemp.createTempSync('theme-prefs-file-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final prefs = ShearThemePrefs.beside(File('${dir.path}/session.json'));
    expect(prefs.file.path, '${dir.path}/$kShearThemePrefsName');
    expect(prefs.readDark(), isNull, reason: 'no file: no choice');
    await prefs.writeDark(true);
    expect(jsonDecode(prefs.file.readAsStringSync()), {'dark': true});
    expect(prefs.readDark(), isTrue);
    await prefs.writeDark(false);
    expect(prefs.readDark(), isFalse);
    for (final bad in ['', 'dark', '{"dark":"yes"}', '[true]', '{"dark":true,"seed":"00"}']) {
      prefs.file.writeAsStringSync(bad);
      expect(prefs.readDark(), isNull, reason: bad);
    }
  });

  testWidgets('a locked wallet opens in the saved theme from its first frame', (tester) async {
    final dir = await _sealed(tester);
    _prefs(dir).writeAsStringSync('{"dark":true}');
    await _start(tester, dir);
    expect(_mode(tester), ThemeMode.dark, reason: 'the first frame, before any unlock');
    await _close(tester);
  });

  testWidgets('a toggle on the lock screen is kept across a restart', (tester) async {
    final dir = await _sealed(tester);
    await _start(tester, dir);
    await tester.pump();
    expect(_mode(tester), ThemeMode.light);
    await tester.tap(find.widgetWithText(TextButton, 'Dark mode'));
    await _settle(tester, () => _prefs(dir).existsSync());
    expect(_mode(tester), ThemeMode.dark);
    expect(jsonDecode(_prefs(dir).readAsStringSync()), {'dark': true});
    // The app is closed and opened again.
    await _close(tester);
    await _start(tester, dir);
    expect(_mode(tester), ThemeMode.dark, reason: 'the restart keeps it');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Light mode'));
    await _settle(tester, () => _prefs(dir).readAsStringSync().contains('false'));
    expect(jsonDecode(_prefs(dir).readAsStringSync()), {'dark': false});
    await _close(tester);
    await _start(tester, dir);
    expect(_mode(tester), ThemeMode.light);
    await _close(tester);
  });

  testWidgets('a toggle on the lock screen stands at unlock: the seal\'s older choice does not take it back', (tester) async {
    final dir = await _sealed(tester, sealedDark: true);
    await _start(tester, dir);
    await tester.pump();
    // The user picks light on the lock screen (the seal still says dark).
    if (_mode(tester) != ThemeMode.dark) {
      await tester.tap(find.widgetWithText(TextButton, 'Dark mode'));
      await _settle(tester, () => _prefs(dir).existsSync());
    }
    await tester.tap(find.widgetWithText(TextButton, 'Light mode'));
    await _settle(tester, () => _prefs(dir).existsSync() && _prefs(dir).readAsStringSync().contains('false'));
    expect(_mode(tester), ThemeMode.light, reason: 'control');
    await tester.enterText(find.byKey(const Key('lock-password')), _pw);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await _settle(tester, () => !find.byKey(const Key('lock-password')).evaluate().isNotEmpty);
    expect(_mode(tester), ThemeMode.light, reason: 'the choice made on the lock screen');
    expect(jsonDecode(_prefs(dir).readAsStringSync()), {'dark': false});
    await _close(tester);
  });

  testWidgets('a wallet whose theme is only in its seal gets it back at unlock, and the file from then on', (tester) async {
    final dir = await _sealed(tester, sealedDark: true);
    await _start(tester, dir);
    await tester.pump();
    expect(_prefs(dir).existsSync(), isFalse, reason: 'control: an older wallet has no file');
    await tester.enterText(find.byKey(const Key('lock-password')), _pw);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await _settle(tester, () => _prefs(dir).existsSync());
    expect(_mode(tester), ThemeMode.dark);
    expect(jsonDecode(_prefs(dir).readAsStringSync()), {'dark': true});
    await _close(tester);
  });
}
