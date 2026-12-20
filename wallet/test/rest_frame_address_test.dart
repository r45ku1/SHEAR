// The rest-frame shear1 is read, never taken (Owner ruling C-1169): it cannot be highlighted,
// selected, copied or shared on any screen that shows it, and the wallet has no Copy or Share
// control and no clipboard write for it.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/rest_frame_address.dart';

const String _shear1 = 'shear1qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0jqgfzyvjz2f3';

void main() {
  testWidgets('shear1 is a plain text with selection turned off, not a SelectableText', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: RestFrameAddress(address: _shear1))));
    final shown = find.byKey(const Key('closure-shear1'));
    expect(shown, findsOneWidget);
    expect(tester.widget(shown), isA<Text>());
    expect(find.text(_shear1), findsOneWidget);
    expect(find.descendant(of: find.byType(RestFrameAddress), matching: find.byType(SelectableText)), findsNothing);
    expect(find.descendant(of: find.byType(RestFrameAddress), matching: find.byType(EditableText)), findsNothing);
    final off = tester.widget<SelectionContainer>(find.ancestor(of: shown, matching: find.byType(SelectionContainer)).first);
    expect(off.registrar, isNull, reason: 'SelectionContainer.disabled: no selection area takes the text in');
    expect(off.delegate, isNull);
    // No control beside it: nothing to tap that copies or shares.
    for (final type in [IconButton, TextButton, OutlinedButton, ElevatedButton, FilledButton, InkWell, GestureDetector]) {
      expect(find.descendant(of: find.byType(RestFrameAddress), matching: find.byType(type)), findsNothing, reason: '$type');
    }
  });

  testWidgets('under a selection area a long press or a drag over shear1 selects nothing and writes no clipboard', (tester) async {
    final copies = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copies.add((call.arguments as Map)['text'] as String?);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    SelectedContent? picked;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SelectionArea(
          onSelectionChanged: (c) => picked = c,
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('neighbour words', key: Key('neighbour')),
              RestFrameAddress(address: _shear1),
            ],
          ),
        ),
      ),
    ));

    // The control: the same long press on the text beside it does select, so the area is live.
    await tester.longPress(find.byKey(const Key('neighbour')));
    await tester.pumpAndSettle();
    expect(picked?.plainText ?? '', isNotEmpty, reason: 'the selection area selects its other text');

    // Clear it, then press and drag on the shear1.
    await tester.tapAt(tester.getBottomRight(find.byType(Scaffold)) - const Offset(10, 10));
    await tester.pumpAndSettle();
    picked = null;
    await tester.longPress(find.byKey(const Key('closure-shear1')));
    await tester.pumpAndSettle();
    expect(picked?.plainText ?? '', isEmpty, reason: 'a long press on shear1 selects nothing');
    final box = tester.getRect(find.byKey(const Key('closure-shear1')));
    final drag = await tester.startGesture(box.centerLeft + const Offset(4, 0));
    await tester.pump(const Duration(milliseconds: 600));
    await drag.moveTo(box.centerRight - const Offset(4, 0));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect((picked?.plainText ?? '').contains('shear1'), isFalse, reason: 'a drag over shear1 selects none of it');
    // No Copy or Share menu came up for it, and nothing was written to the clipboard.
    expect(find.text('Copy'), findsNothing);
    expect(find.text('Share'), findsNothing);
    expect(copies.where((t) => (t ?? '').contains('shear1')), isEmpty);
  });

  test('the wallet shows shear1 through this widget only, and never copies or shares it', () {
    final lib = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList();
    expect(lib.length, greaterThan(50));
    final keyed = <String>[];
    for (final f in lib) {
      final path = f.path.replaceAll('\\', '/');
      final text = f.readAsStringSync();
      if (text.contains("'closure-shear1'")) keyed.add(path);
      // The identity's address is never a selectable text, a clipboard write or a shared text.
      expect(RegExp(r'SelectableText(\.rich)?\(\s*[A-Za-z_.!]*\.address\b').hasMatch(text), isFalse, reason: '$path paints an address as SelectableText');
      expect(RegExp(r'ClipboardData\(\s*text:\s*[A-Za-z_.!]*\.address\b').hasMatch(text), isFalse, reason: '$path copies an address');
      expect(RegExp(r'Share\.share\w*\([^)]*\.address\b').hasMatch(text), isFalse, reason: '$path shares an address');
    }
    expect(keyed, ['lib/rest_frame_address.dart']);
    final main = File('lib/main.dart').readAsStringSync();
    expect('RestFrameAddress(address: ident.address)'.allMatches(main).length, 1);
    final widget = File('lib/rest_frame_address.dart').readAsStringSync();
    expect(widget.contains('SelectionContainer.disabled(child: Text(address'), isTrue);
    expect(widget.contains('Clipboard'), isFalse);
    expect(widget.contains("package:flutter/services.dart"), isFalse);
  });
}
