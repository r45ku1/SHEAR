// While a password is being checked the lock screen says so at once, and a second press starts nothing: the check
// takes both ways of making the key when the password is wrong, which on a slow machine is well over a second.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_session.dart';

class _Session extends ShearSession {
  _Session(File store, {required this.first}) : super(store: store);
  final bool first;
  int asked = 0;
  Completer<void> gate = Completer<void>();
  @override
  bool get needsPasswordSet => first;
  @override
  bool get needsUnlock => !first;
  @override
  Future<ShearIdentity> unlock(String password) async {
    asked += 1;
    await gate.future;
    throw const FormatException('wrong_password');
  }

  @override
  Future<void> setPassword(String password, {String? confirm}) async {
    asked += 1;
    await gate.future;
    throw const FileSystemException('not saved');
  }
}

Future<_Session> _screen(WidgetTester t, {required bool first}) async {
  t.view.physicalSize = const Size(1200, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final dir = Directory.systemTemp.createTempSync('shear-checking-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final session = _Session(File('${dir.path}/session.json'), first: first);
  await t.pumpWidget(ShearWalletApp(session: session, skipPoolSync: true));
  for (var i = 0; i < 5; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
  await t.enterText(find.byKey(const Key('lock-password')), 'made-up-wallet-1');
  if (first) await t.enterText(find.byKey(const Key('lock-confirm')), 'made-up-wallet-1');
  return session;
}

void main() {
  for (final first in [false, true]) {
    final button = first ? 'Set password' : 'Unlock', working = first ? 'Setting the password...' : 'Checking...';
    testWidgets('$button: the screen says at once that it is at work, a second press starts nothing, and it comes back', (t) async {
      final s = await _screen(t, first: first);
      await t.tap(find.text(button));
      await t.pump();
      expect(s.asked, 1);
      expect(find.text(working), findsOneWidget);
      expect(find.text(button), findsNothing);

      // The button itself, the Enter key in the field, and an import beside it.
      await t.tap(find.text(working));
      await t.enterText(find.byKey(const Key('lock-password')), 'made-up-wallet-1');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(s.asked, 1);
      expect(t.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Import shewall.bin')).onPressed, isNull);

      s.gate.complete();
      await t.pump();
      await t.pump();
      expect(find.text(working), findsNothing);
      expect(find.textContaining(first ? 'No password was set' : 'Wrong password.'), findsOneWidget);

      // The next one goes, and the old answer does not stand beside it.
      s.gate = Completer<void>();
      await t.tap(find.text(button));
      await t.pump();
      expect(s.asked, 2);
      expect(find.byKey(const Key('lock-error')), findsNothing);
      s.gate.complete();
      await t.pump();
      await t.pump();
      await t.pumpWidget(const SizedBox());
    });
  }
}
