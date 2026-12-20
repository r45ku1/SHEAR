// Every password field has a show/hide toggle (lib/shear_password_field.dart). A field hidden for
// good (obscureText: true) is refused anywhere in lib/; the toggled field starts hidden and its eye
// shows the text and hides it again.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_password_field.dart';

void main() {
  test('no password field in lib/ is hidden without a toggle', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (RegExp(r'obscureText:\s*true\b').hasMatch(lines[i])) bad.add('${f.path}:${i + 1}');
      }
    }
    expect(bad, isEmpty, reason: 'use ShearPasswordField');
  });

  testWidgets('the field starts hidden; its eye shows the text and hides it again', (tester) async {
    final ctrl = TextEditingController(text: 'secret words');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ShearPasswordField(key: const Key('pw'), controller: ctrl, label: 'Wallet password'))));
    TextField field() => tester.widget<TextField>(find.byType(TextField));
    expect(field().obscureText, isTrue);
    expect(find.byTooltip('Show password'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('pw-eye')));
    await tester.pump();
    expect(field().obscureText, isFalse);
    expect(find.byTooltip('Hide password'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('pw-eye')));
    await tester.pump();
    expect(field().obscureText, isTrue);
  });
}
