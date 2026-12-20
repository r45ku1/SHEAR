// Add Node keeps the choice list and locks the custom field (C-1095).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_add_node.dart';
import 'package:shear_wallet/qr/qr_closest.dart';

void main() {
  test('the public list offers shear.digital on port 443', () {
    expect(qrPublicSentinelPort, 443);
    expect(qrPublicNodeChoices(), [
      'p2pa.shear.digital:443',
      'p2pb.shear.digital:443',
      'p2pc.shear.digital:443',
      'shear.digital:443',
      'My own node',
    ]);
  });

  testWidgets('the dropdown lists the four public nodes and My own node, and the field stays locked', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    String? selection;
    String? added;
    final own = TextEditingController(text: 'mine.example:30604');
    addTearDown(own.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => QrAddNodeFields(
            selection: selection,
            closest: 'shear.digital:443',
            ownNode: own,
            onSelection: (value) => setState(() => selection = value),
            onAdd: () => added = selection ?? 'shear.digital:443',
          ),
        ),
      ),
    ));
    expect(find.text('shear.digital:443'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('qr-node-field'))).enabled, isFalse);
    await tester.tap(find.byKey(const Key('qr-node-add')));
    await tester.pump();
    expect(added, 'shear.digital:443');

    await tester.tap(find.byKey(const Key('qr-node-choice')));
    await tester.pumpAndSettle();
    expect(find.text('p2pa.shear.digital:443'), findsWidgets);
    expect(find.text('p2pb.shear.digital:443'), findsWidgets);
    expect(find.text('p2pc.shear.digital:443'), findsWidgets);
    expect(find.text('My own node'), findsOneWidget);
    await tester.tap(find.text('My own node').last);
    await tester.pumpAndSettle();
    expect(selection, 'My own node');
    expect(tester.widget<TextField>(find.byKey(const Key('qr-node-field'))).enabled, isTrue);
  });
}
