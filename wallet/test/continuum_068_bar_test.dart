import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

/// Phone width. The top bar is the logo, the link, and the sealed height.
void main() {
  testWidgets('Android bar fits 360px and Closure has no node radios', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('c068-bar-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    final ledger = ShearLedger()..bindIdentity(session.identity!);
    ledger.restoreSealedTip(86);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
    ));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('wallet-connected')), findsOneWidget);
    expect(find.text('not connected'), findsOneWidget);
    // W46 (FUX P3-3, follows the W46 fix): no node answered, so the saved
    // height 86 is not shown as a live one.
    expect(find.byKey(const Key('wallet-block-height')), findsNothing);
    expect(find.text('height 86'), findsNothing);
    expect(find.textContaining('block height:'), findsNothing);
    expect(find.textContaining('synchronised'), findsNothing);
    expect(find.text('0.68'), findsNothing);
    expect(find.byKey(const Key('unlock-verifying')), findsNothing);
    expect(find.text('p2P Node'), findsNothing);
    expect(find.text('Full Node'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Closure'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Connect Bare'), findsOneWidget);
    expect(find.text('p2P Node'), findsNothing);
    expect(find.text('Full Node'), findsNothing);
    expect(
      find.text('This phone reads height and confirms coins. It does not start a node.'),
      findsOneWidget,
    );
    expect(find.text('Settings'), findsOneWidget);
    final dark = find.byKey(const Key('settings-dark-mode'));
    // Address lines are their own zero-range scrollables. The page list is the
    // one with AlwaysScrollableScrollPhysics.
    final closureScroll = find.descendant(
      of: find.byKey(PageStorageKey<String>('tab-${kTabs.indexOf('Closure')}')),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.physics is AlwaysScrollableScrollPhysics,
      ),
    );
    expect(closureScroll, findsOneWidget);
    final scrollState = tester.state<ScrollableState>(closureScroll);
    final box = tester.renderObject<RenderBox>(dark);
    final scrollBox = tester.renderObject<RenderBox>(closureScroll);
    final dy = box.localToGlobal(Offset.zero, ancestor: scrollBox).dy;
    final next = (scrollState.position.pixels + dy - 16)
        .clamp(0.0, scrollState.position.maxScrollExtent);
    scrollState.position.jumpTo(next);
    await tester.pump();
    final tileTop = tester.getTopLeft(dark).dy;
    expect(tileTop, greaterThan(56));
    expect(tileTop, lessThan(560));
    expect(dark, findsOneWidget);
    expect(find.text('Unlock with biometrics'), findsOneWidget);
    // Owner ruling 21 Nov: no settings control in the top bar; dark mode is here.
    expect(find.byKey(const Key('android-banner-theme')), findsNothing);
    expect(find.byTooltip('Dark mode'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(dark);
    await tester.pump();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);
    expect(find.byKey(const Key('wallet-connected')), findsOneWidget);
    expect(find.byKey(const Key('wallet-block-height')), findsNothing);
    expect(find.text('p2P Node'), findsNothing);
    expect(find.text('Full Node'), findsNothing);
    expect(find.byKey(const Key('android-top-banner')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('V1: a desktop bar shows no height before a node answered, and shows it once one did', (tester) async {
    final dir = Directory.systemTemp.createTempSync('c068-desk-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    // The own node: it answers every read once the test lets it.
    late HttpServer server;
    late ShearPoolClient client;
    late String base;
    await tester.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        await req.drain<void>();
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ok":true,"height":43}');
        await req.response.close();
      });
      base = 'http://127.0.0.1:${server.port}';
      client = ShearPoolClient(baseUrl: base);
    });
    addTearDown(() => server.close(force: true));
    final ledger = ShearLedger(pool: client)..bindIdentity(session.identity!);
    // The saved tip from the last session: not a live height.
    ledger.restoreSealedTip(43);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: false,
    ));
    await tester.pump();
    await tester.pump();
    // Same rule as the Android bar and Closure (W46): no node answered yet.
    expect(find.byKey(const Key('wallet-block-height')), findsNothing,
        reason: 'the desktop bar painted the saved height before a node answered');
    expect(
        find.descendant(of: find.byType(AppBar), matching: find.textContaining('43')), findsNothing);
    await tester.tap(find.text('Closure'));
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('closure-sync-status'), skipOffstage: false)).data,
        'Sync  syncing (not live yet)');
    expect(find.byKey(const Key('wallet-block-height')), findsNothing);

    // The own node answers a read in this process: the bar shows the height.
    await tester.runAsync(() async {
      client.useOwnNode(base);
      try {
        await client.stats();
      } on StateError {
        // Any answer, a refusal too, is the node answering (nodeLive).
      }
    });
    expect(client.nodeLive, isTrue);
    await tester.tap(find.text('Continuum'));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('wallet-block-height')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('wallet-block-height'))).data, contains('43'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
