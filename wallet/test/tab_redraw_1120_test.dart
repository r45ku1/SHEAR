// Tab redraw (owner ruling, 21 Nov 2026), one Flutter codebase for every GUI
// wallet: Continuum, Flow, Vortex, Flux, Shearview, Closure.
//
// - Continuum is the first screen: Spendable first, then Pending, then the
//   payment code.
// - Resistance is no longer a tab: Shearview holds the wallet's own history
//   and an "Advanced / raw" view that shows what Resistance showed.
// - Closure is the settings tab. The top bar has no settings control; dark
//   mode, password, backup, restore, node connection, the remote-node warning
//   and consent, and link and sync status all sit in Closure.
// - The CLI help maps each command to a tab that exists.
// Each widget case runs on the phone shell and on the desktop shell.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/miner_stats_tab.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/she.dart';

const _gatePassword = 'correct-horse';
const _newPassword = 'battery-staple-9';
const _phone = Size(390, 844);
const _desktop = Size(1280, 800);
const _order = ['Continuum', 'Flow', 'Vortex', 'Flux', 'Shearview', 'Closure'];

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

class _Wallet {
  _Wallet(this.session, this.ledger, this.dir);
  final ShearSession session;
  final ShearLedger ledger;
  final Directory dir;
}

/// An unlocked wallet with one receive at 0/9 so Continuum and Shearview
/// both have a pending row.
Future<_Wallet> _open(WidgetTester tester,
    {required bool android,
    void Function(ShearLedger ledger, ShearIdentity id)? book,
    ShearPoolClient? pool,
    String ownNodeUrl = ''}) async {
  final dir = Directory.systemTemp.createTempSync('shear-tab-redraw-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    await session.setPassword(_gatePassword);
  });
  if (ownNodeUrl.isNotEmpty) session.ownNodeUrl = ownNodeUrl;
  final id = session.identity!;
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  ledger.settleTo(39);
  ledger.mergeChainTx(ShearTx(
    id: 'in-redraw',
    from: 'alice',
    to: dest,
    units: she('1.5'),
    kind: 'receive',
    confirmed: false,
  ));
  book?.call(ledger, id);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger,
    biometrics: const NoBiometrics(),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: android,
  ));
  await _settle(tester);
  return _Wallet(session, ledger, dir);
}

Future<void> _goTab(WidgetTester tester, String label) async {
  await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf(label)));
  await _settle(tester);
}

ShearWalletAppState _state(WidgetTester tester) =>
    tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));

void main() {
  test('the tab order is Continuum, Flow, Vortex, Flux, Shearview, Closure; Resistance is not a tab', () {
    expect(kTabs, _order);
    expect(kTabs.contains('Resistance'), isFalse);
    expect(kSymbols.length, kTabs.length);
    expect(kExplains.length, kTabs.length);
    expect(kMinerStatsTabLabel, 'Flux', reason: 'Flux is the on-screen label only');
    expect(kExplains[kTabs.indexOf('Continuum')], contains('Spendable'));
    expect(kExplains[kTabs.indexOf('Shearview')], contains('Advanced / raw'));
    expect(kExplains[kTabs.indexOf('Closure')], contains('Settings'));
  });

  test('one layout for every platform: one NavigationBar, no rail, no platform branch picks the tabs', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(RegExp(r'NavigationBar\(').allMatches(src).length, 1);
    expect(src.contains('NavigationRail'), isFalse);
    expect(src.contains('Drawer('), isFalse);
    // The code name of the Flux tab stays distinct from its label and from /fluxset.
    expect(src.contains('MinerStatsTab('), isTrue);
    expect(File('lib/miner_stats_tab.dart').readAsStringSync().contains('class MinerStatsTab'), isTrue);
  });

  test('CLI help maps every command to a tab that exists; none names Resistance', () async {
    for (final e in kCliGuiCoverage.entries) {
      expect(e.value.contains('Resistance'), isFalse, reason: e.key);
    }
    expect(kCliGuiCoverage['tx'], startsWith('Shearview'));
    expect(kCliGuiCoverage['history'], startsWith('Shearview'));
    expect(kCliGuiCoverage['password'], startsWith('Closure'));
    expect(kCliGuiCoverage['sync'], startsWith('Closure'));
    expect(kCliGuiCoverage['miner-stats'], startsWith('Flux'));
    expect(kCliHelp.contains('Resistance'), isFalse);
    final out = StringBuffer();
    expect(await runShearCli(['tx', '--help'], stdout: out, stderr: StringBuffer()), 0);
    expect(out.toString().contains('Resistance'), isFalse);
    expect(out.toString(), contains('Advanced / raw'));
  });

  for (final (name, size, android) in [('phone', _phone, true), ('desktop', _desktop, false)]) {
    testWidgets('$name: the bottom bar is the six tabs in order', (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      final dests = tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)).toList();
      expect(dests.map((d) => d.label).toList(), _order);
      expect(_state(tester).tab, 0, reason: 'Continuum is the first tab after login');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: Continuum shows Spendable first, then Pending, then the payment code', (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      final spend = find.byKey(const Key('continuum-spendable'));
      final pend = find.byKey(const ValueKey('pending-row-in-redraw'));
      final code = find.byKey(const Key('receive-she1-full'));
      expect(spend, findsOneWidget);
      expect(pend, findsOneWidget);
      expect(code, findsOneWidget);
      final ySpend = tester.getTopLeft(spend).dy;
      final yPend = tester.getTopLeft(pend).dy;
      final yCode = tester.getTopLeft(code).dy;
      expect(ySpend < yPend, isTrue, reason: 'Spendable above Pending');
      expect(yPend < yCode, isTrue, reason: 'Pending above the payment code');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: the top bar has no settings control; Closure holds every setting', (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      final bar = find.byType(AppBar);
      expect(bar, findsOneWidget);
      for (final t in [IconButton, PopupMenuButton, TextButton, OutlinedButton, FilledButton, Switch, Checkbox]) {
        expect(find.descendant(of: bar, matching: find.byType(t)), findsNothing, reason: '$t in the top bar');
      }
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.dark_mode)), findsNothing);
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.light_mode)), findsNothing);
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.settings)), findsNothing);

      await _goTab(tester, 'Closure');
      for (final k in [
        'closure-link-status',
        'closure-sync-status',
        'closure-remote-consent',
        'settings-public-node',
        'closure-send-path-bare',
        'closure-apply',
        'settings-dark-mode',
        'closure-password-current',
        'closure-password-new',
        'closure-password-confirm',
        'closure-password-change',
        'export-shewall',
        'import-shewall',
        'view-key-import-open',
      ]) {
        expect(find.byKey(Key(k), skipOffstage: false), findsOneWidget, reason: k);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: Shearview holds the history and an Advanced / raw view; a row opens raw in place', (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      expect(find.widgetWithText(NavigationDestination, 'Resistance'), findsNothing);
      await _goTab(tester, 'Shearview');
      expect(find.byKey(const Key('shearview-search')), findsOneWidget);
      expect(find.byKey(const Key('shearview-row-in-redraw')), findsOneWidget);
      expect(find.textContaining('pending 0/'), findsWidgets);
      expect(find.byKey(const Key('resistance-cli')), findsNothing);
      expect(find.byKey(const Key('shearview-mode-raw')), findsOneWidget);

      await tester.tap(find.byKey(const Key('shearview-mode-raw')));
      await _settle(tester);
      expect(find.byKey(const Key('resistance-cli')), findsOneWidget);
      expect(find.byKey(const Key('resistance-start')), findsOneWidget);
      expect(find.byKey(const Key('resistance-stop')), findsOneWidget);
      expect(find.byKey(const Key('resistance-sync-height')), findsOneWidget);
      expect(find.textContaining('Advanced / raw'), findsWidgets);
      expect(find.textContaining('Resistance  η'), findsNothing);
      expect(_state(tester).tab, kTabs.indexOf('Shearview'));

      await tester.tap(find.byKey(const Key('shearview-mode-history')));
      await _settle(tester);
      expect(find.byKey(const Key('resistance-cli')), findsNothing);
      await tester.tap(find.byKey(const Key('shearview-row-in-redraw')));
      await _settle(tester);
      expect(_state(tester).tab, kTabs.indexOf('Shearview'), reason: 'a row opens raw on Shearview, not another tab');
      expect(find.byKey(const Key('resistance-cli')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: Flux stays a distinct code name and leaving a tab drops its view', (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      await _goTab(tester, 'Shearview');
      await tester.tap(find.byKey(const Key('shearview-mode-raw')));
      await _settle(tester);
      expect(find.byKey(const Key('resistance-cli')), findsOneWidget);
      await _goTab(tester, 'Continuum');
      expect(find.byKey(const Key('resistance-cli')), findsNothing);
      expect(find.byType(MinerStatsTab), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: W24: before a read, Pending and Unconfirmed are not painted from the saved book', (tester) async {
      _size(tester, size);
      final w = await _open(tester, android: android, book: (ledger, id) {
        // A saved book: own change of 3 SHE not yet mined, no read this process.
        final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
        ledger.rememberNote(sealedNoteOn(home, seedOf(id), 3 * kUnitsPerShe));
      });
      final ident = w.session.identity!;
      final st = (ledger: w.ledger);
      expect(st.ledger.unminedChangeNanos(ident.address, paymentCode: ident.paymentCode), greaterThan(BigInt.zero),
          reason: 'the saved book holds unmined change');
      expect(st.ledger.spendableFigureReady(ident.address, paymentCode: ident.paymentCode), isFalse);
      expect(find.byKey(const Key('continuum-pending-change')), findsNothing, reason: 'no Pending figure before a read');
      expect(find.byKey(const Key('continuum-unconfirmed')), findsNothing, reason: 'no Unconfirmed figure before a read');
      expect(find.textContaining('Pending  3'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: W25/W45: Closure says syncing until a live height, and names the remote-node consent state',
        (tester) async {
      _size(tester, size);
      final w = await _open(tester, android: android, book: (ledger, id) {
        // A restored book with a saved height, and no node answered yet.
        ledger.restoreSealedTip(1234);
      });
      await _goTab(tester, 'Closure');
      Text text(String k) => tester.widget<Text>(find.byKey(Key(k), skipOffstage: false));
      expect(text('closure-sync-status').data, 'Sync  syncing (not live yet)',
          reason: 'a saved height is not a live one');
      expect(text('closure-remote-consent').data, startsWith('Remote-node warning: not accepted.'));
      w.session.remoteWarningAck = true;
      await _goTab(tester, 'Continuum');
      await _goTab(tester, 'Closure');
      await _settle(tester);
      expect(text('closure-remote-consent').data, 'Remote-node warning: accepted.');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: X8 (VS P3-2): once the own node answers, Closure and the phone bar show the live height',
        (tester) async {
      _size(tester, size);
      // The own node: it answers every read until it is shut.
      late HttpServer server;
      late ShearPoolClient client;
      late String base;
      await tester.runAsync(() async {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"ok":true,"height":1240}');
          await req.response.close();
        });
        base = 'http://127.0.0.1:${server.port}';
        client = ShearPoolClient(baseUrl: base);
      });
      addTearDown(() => server.close(force: true));
      final w = await _open(tester, android: android, pool: client, book: (ledger, id) => ledger.restoreSealedTip(1240));
      // The wallet's own node (as Closure's node field binds it) answers a read.
      await tester.runAsync(() async {
        client.useOwnNode(base);
        try {
          await client.stats();
        } on StateError {
          // Any answer, a refusal too, is the node answering (nodeLive).
        }
      });
      expect(client.nodeLive, isTrue, reason: 'the own node answered a read in this process');
      await _goTab(tester, 'Continuum');
      await _goTab(tester, 'Closure');
      Text text(String k) => tester.widget<Text>(find.byKey(Key(k), skipOffstage: false));
      final live = text('closure-sync-status').data!;
      expect(live, isNot(contains('syncing')), reason: live);
      if (android) {
        expect(live, 'Sync  height 1240');
        expect(tester.widget<Text>(find.byKey(const Key('wallet-block-height'))).data, 'height 1240');
      } else {
        expect(live, startsWith('Sync  '));
        expect(live, contains('1240'), reason: live);
      }
      // The not-live side (no answer yet, a failed sample) is pinned by the
      // W25/W45 and W46 cases above.
      expect(w.ledger.pool, same(client));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: X13 (FUX P3-6/P3-10): the Closure header, link prefix, dark-mode and biometrics subtitles are pinned',
        (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      await _goTab(tester, 'Closure');
      expect(find.text('Settings. Every wallet setting is here; the top bar only shows status.', skipOffstage: false),
          findsOneWidget);
      Text text(String k) => tester.widget<Text>(find.byKey(Key(k), skipOffstage: false));
      expect(text('closure-link-status').data, 'Link  not connected', reason: 'no node in this process');
      final dark = tester.widget<SwitchListTile>(find.byKey(const Key('settings-dark-mode'), skipOffstage: false));
      expect((dark.subtitle! as Text).data,
          'Dark mode is set here only. The bar shows the logo, the link, and the block height.');
      final bio = tester.widget<SwitchListTile>(find.byKey(const Key('settings-biometrics'), skipOffstage: false));
      expect((bio.subtitle! as Text).data, 'Not on this device: it cannot keep the password behind a biometric check.',
          reason: 'no OS binding here (NoBiometrics)');
      expect(bio.onChanged, isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: X13 (FUX P3-7): W54 in the GUI: a mined Shearview row says syncing until the verified tip reaches the saved tip',
        (tester) async {
      _size(tester, size);
      final w = await _open(tester, android: android, book: (ledger, id) {
        final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
        ledger.restoreSealedTip(60);
        ledger.mergeChainTx(ShearTx(id: 'in-w54-gui', from: 'alice', to: home, units: she('2'), kind: 'receive', height: 25, confirmed: true));
      });
      expect(w.ledger.bookTip, lessThan(60));
      await _goTab(tester, 'Shearview');
      final row = find.textContaining('h=25', skipOffstage: false);
      expect(row, findsWidgets);
      for (final t in tester.widgetList<Text>(row)) {
        expect(t.data, contains('syncing'), reason: '${t.data}');
        expect(t.data, isNot(contains('/9')), reason: '${t.data}');
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: X13 (FUX P3-10): Flux before consent shows its state line', (tester) async {
      _size(tester, size);
      await _open(tester, android: android);
      await _goTab(tester, 'Flux');
      expect(find.text(kMinerStatsConsentState, skipOffstage: false), findsOneWidget);
      expect(kMinerStatsConsentState,
          'The pool is not on this device. Nothing is sent to it until you accept the remote-node warning.');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: W37/W50: typing an amount before the first read shows no levy quote and throws nothing',
        (tester) async {
      _size(tester, size);
      final w = await _open(tester, android: android);
      final ident = w.session.identity!;
      expect(w.ledger.spendableFigureReady(ident.address, paymentCode: ident.paymentCode), isFalse);
      await _goTab(tester, 'Flow');
      await tester.ensureVisible(find.byKey(const Key('flow-amount')));
      await tester.enterText(find.byKey(const Key('flow-amount')), '1');
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'the not-ready refusal is not thrown at the screen');
      expect(find.text('Fee …'), findsOneWidget, reason: 'no levy figure before a read');
      expect(find.textContaining(RegExp(r'^Fee \d')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: W46: the top bar shows no saved height as live', (tester) async {
      _size(tester, size);
      await _open(tester, android: android, book: (ledger, id) => ledger.restoreSealedTip(1234));
      expect(find.text('height 1234'), findsNothing, reason: 'no node answered: the saved height is not live');
      // The desktop bar may name the saved height only as not live.
      for (final t in tester.widgetList<Text>(find.descendant(of: find.byType(AppBar), matching: find.textContaining('1234')))) {
        expect(t.data, contains('no live node'), reason: 'a saved height shown as live: ${t.data}');
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('X13 (FUX P3-10): the Continuum Reserve line names Vortex, never Resistance', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(src, contains("'Locked in The Reserve (Vortex). Not Continuum spendable.'"));
    expect(src.contains('Resistance portal'), isFalse);
  });

  test('W52: every tab symbol and tooltip is pinned to its tab', () {
    expect(kSymbols, ['∇·J = 0', 'J^μ', 'Ω^{μν}', 'Φ', 'S_{μν}', 'G_{μν}']);
    expect(kExplains, [
      'Spendable first, then Pending, then your payment code.',
      'Send and receive: pay a published payment code or an ssa1 dest.',
      'Contracts which are deployed into your wallet.',
      'Your own miner: hashrate, workers and shares, read from the pool.',
      'Your own history, pending n/9 rows, and the Advanced / raw Tx detail.',
      'Settings: password, backup, restore, node connection, remote-node warning, link and sync.',
    ]);
  });

  test('W51: the root help says the password can be changed, as the CLI-to-tab map does', () {
    final line = kCliHelp.split('\n').firstWhere((l) => l.trimLeft().startsWith('password '));
    expect(line, contains('change'));
    expect(kCliGuiCoverage['password'], 'Closure — set / change password');
  });

  testWidgets('Closure changes the password only with the current one, and the new one opens the wallet', (tester) async {
    _size(tester, _desktop);
    final w = await _open(tester, android: false);
    await _goTab(tester, 'Closure');
    final st = _state(tester);
    await tester.enterText(find.byKey(const Key('closure-password-current'), skipOffstage: false), 'wrong-one');
    await tester.enterText(find.byKey(const Key('closure-password-new'), skipOffstage: false), _newPassword);
    await tester.enterText(find.byKey(const Key('closure-password-confirm'), skipOffstage: false), _newPassword);
    await tester.runAsync(() => (st as dynamic).changePasswordNow() as Future<void>);
    await _settle(tester);
    expect(w.session.password, _gatePassword, reason: 'a wrong current password changes nothing');
    expect(find.byKey(const Key('closure-password-error'), skipOffstage: false), findsOneWidget);

    await tester.enterText(find.byKey(const Key('closure-password-current'), skipOffstage: false), _gatePassword);
    await tester.runAsync(() => (st as dynamic).changePasswordNow() as Future<void>);
    await _settle(tester);
    expect(w.session.password, _newPassword);
    final again = ShearSession(store: File('${w.dir.path}/session.json'));
    String? opened;
    await tester.runAsync(() async {
      await again.loadOrCreate();
      opened = (await again.unlock(_newPassword)).address;
    });
    expect(opened, w.session.identity?.address);
    await tester.pumpWidget(const SizedBox());
  });
}
