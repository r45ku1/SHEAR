// The main she1 Copy button copies the whole code and then says Copied.
// The test messenger answers Clipboard.setData. Without that answer the
// platform future never completes and the tap never returns.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_pay_code_copy.dart';

void main() {
  testWidgets('Copy puts the whole code on the clipboard and confirms Copied', (tester) async {
    const code = 'she1examplewholecode';
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: QrPayCodeCopyButton(code: code))));
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Copied'), findsNothing);
    expect(find.text('Copy the whole code'), findsNothing);

    await tester.tap(find.byKey(const Key('qr-pay-code-copy')));
    await tester.pump();

    expect(find.text('Copy'), findsNothing);
    expect(find.text('Copied'), findsWidgets);
    expect(copied, code);
    expect(find.text(code), findsNothing);
  });
}
