// The shipped build after login on the new chain (ShearWalletApp newChain): a phone runs no node,
// so with no node named it asks for one and keeps nothing that is not host:port; with one named
// it asks that node only, and while the node does not answer it shows no Spendable figure.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

void main() {
  Future<ShearSession> sessionOf(WidgetTester tester, {List<String> nodes = const []}) async {
    final dir = Directory.systemTemp.createTempSync('qr-app-join-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
      session.qrNodes = nodes;
      await session.setPassword('test-pass-1');
    });
    return session;
  }

  Future<void> settle(WidgetTester tester, [int rounds = 20]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Future<void> open(WidgetTester tester, ShearSession session, List<String> asked) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      qrConnect: (a) async {
        asked.add('${a.host}:${a.port}');
        throw const SocketException('refused');
      },
      qrHash: (_) => Uint8List(32),
      qrNowMs: () => BigInt.from(1),
    ));
  }

  testWidgets('with no node named a phone on the public testnet asks Shear\'s public Sentinel, and keeps no text that is not host:port', (tester) async {
    final session = await sessionOf(tester);
    final asked = <String>[];
    await open(tester, session, asked);
    for (var i = 0; i < 60 && !(tester.any(find.byType(NavigationBar)) && asked.isNotEmpty); i++) {
      await settle(tester, 1);
    }
    // C-1136: the phone follows the chain from first launch, with no node typed in.
    expect(find.byType(NavigationBar), findsOneWidget);
    const public = {'shear.digital:443'};
    expect(asked, isNotEmpty);
    expect(public.containsAll(asked.toSet()), isTrue, reason: 'only the public Sentinel is asked: $asked');
    expect(session.qrNodes, isEmpty, reason: 'the public list is not written into the user\'s own nodes');
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(5));
    await settle(tester);
    await tester.ensureVisible(find.byKey(const Key('qr-node-choice')));
    await settle(tester, 2);

    await tester.tap(find.byKey(const Key('qr-node-choice')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('My own node').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('qr-node-field'))).enabled, isTrue);

    await tester.enterText(find.byKey(const Key('qr-node-field')), 'nowhere');
    await tester.tap(find.byKey(const Key('qr-node-add')));
    await settle(tester);
    expect(find.textContaining('A node is host:port'), findsOneWidget);
    expect(session.qrNodes, isEmpty);
    expect(find.byKey(const Key('qr-spendable')), findsNothing);

    await tester.enterText(find.byKey(const Key('qr-node-field')), 'devnode.example:30604');
    await tester.tap(find.byKey(const Key('qr-node-add')));
    await settle(tester);
    expect(session.qrNodes, ['devnode.example:30604']);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a window that is closed waits for the save that is out', (tester) async {
    final session = await sessionOf(tester);
    await open(tester, session, []);
    await settle(tester, 3);
    final go = Completer<void>();
    debugSessionPersistWriteHook = () => go.future;
    addTearDown(() => debugSessionPersistWriteHook = null);
    ui.AppExitResponse? said;
    await tester.runAsync(() async {
      unawaited(session.persist());
      unawaited(tester.binding.handleRequestAppExit().then((r) => said = r));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    expect(said, isNull, reason: 'the save is still out');
    go.complete();
    await settle(tester);
    expect(said, ui.AppExitResponse.exit);
    expect(ShearSession.debugPersistIdle(session.store), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a phone asks the node it was given first, then the public Sentinel, and shows no Spendable figure while none answers', (tester) async {
    final session = await sessionOf(tester, nodes: const ['devnode.example:30604']);
    final asked = <String>[];
    await open(tester, session, asked);
    for (var i = 0; i < 60 && !(tester.any(find.byType(NavigationBar)) && asked.isNotEmpty); i++) {
      await settle(tester, 1);
    }
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(asked, isNotEmpty);
    expect(asked.first, 'devnode.example:30604', reason: 'the node the user named is asked first');
    expect(asked.toSet().difference({'devnode.example:30604', 'shear.digital:443'}), isEmpty, reason: 'then only the public Sentinel');
    await settle(tester);
    // Spendable is first, and it is a figure only at a node's tip: here no node answers.
    final spendable = find.byKey(const Key('qr-spendable'));
    expect(spendable, findsOneWidget);
    final shown = find.descendant(of: spendable, matching: find.byType(RichText), matchRoot: true);
    final text = tester.widgetList<RichText>(shown).map((w) => w.text.toPlainText()).join();
    expect([kQrSpendableNoNode, kQrSpendableSyncing], contains(text));
    expect(text.contains(RegExp(r'[0-9]')), isFalse, reason: 'no figure is shown that the chain has not given');
    expect(text.contains('SHE'), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });
}
