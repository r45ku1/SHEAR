// C-1099: every new-chain function is a tab. Spendable stays first.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr_shell.dart';
import 'package:shear_wallet/shear_coin_loader.dart';

void main() {
  test('every wallet function is a tab and Spendable is first', () {
    expect(kQrTabs, <String>[
      'Spendable',
      'Receive',
      'Mining',
      'Codes',
      'Closure',
    ]);
  });

  testWidgets('each function opens from the tab bar and Claimable stays under Spendable', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    final w = qrOpenWallet(
      seed: Uint8List(32),
      network: QrNetwork.regtest(genesisTimeMs: BigInt.zero),
      saved: null,
      nodes: () => const [],
      save: (_) async {},
      hash: (_) => Uint8List(32),
    );
    await tester.pumpWidget(MaterialApp(
      home: QrShell(wallet: w, cornerLabel: kQrRegtestLabel, version: 'test', startFollowing: false),
    ));

    final labels = tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)).map((d) => d.label).toList();
    expect(labels, kQrTabs);
    final page = find.byKey(const Key('qr-balance'));
    expect(
      tester.getTopLeft(find.descendant(of: page, matching: find.text('Claimable'))).dy,
      greaterThan(tester.getTopLeft(find.descendant(of: page, matching: find.text('Spendable'))).dy),
    );
    expect(find.byKey(const Key('qr-pay-code-text')), findsNothing);
    expect(find.byKey(const Key('qr-claim-tag-text')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Receive')));
    await tester.pump();
    expect(find.byType(ShearCoinLoader), findsOneWidget);
    expect(find.byKey(const Key('qr-pay-code-text')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Mining')));
    await tester.pump();
    expect(find.byType(ShearCoinLoader), findsOneWidget);
    expect(find.byKey(const Key('qr-claim-tag-text')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Codes')));
    await tester.pump();
    expect(find.text('Private codes'), findsOneWidget);
    expect(find.byKey(const Key('qr-import-shares')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Closure')));
    await tester.pump();
    expect(find.text('Private codes'), findsNothing);
    expect(find.byKey(const Key('qr-import-shares')), findsOneWidget);
    expect(find.byKey(const Key('qr-licences')), findsOneWidget);

    await tester.tap(find.byKey(const Key('qr-tab-Spendable')));
    await tester.pump();
    expect(find.byKey(const Key('qr-spendable')), findsOneWidget);
    expect(find.byKey(const Key('qr-claimable')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
