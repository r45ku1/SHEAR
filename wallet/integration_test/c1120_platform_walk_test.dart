// combined-1120 platform walk: the real app shell on the platform the test
// runs on (Linux desktop under Xvfb, an Android phone), with no live chain.
//
// Login (the real unlock screen) -> Continuum (Spendable first, then Pending,
// then the payment code) -> Flow -> Vortex -> Flux (stats rows, Copy
// certificate, Copy stats key, Revoke links; leaving the tab stops reads) ->
// Shearview (a receive at pending n/9, then confirmed at 9; History |
// Advanced / raw) -> Closure (link and sync status, remote-node consent line,
// Change password, backup and restore entries).
//
// The fixtures are those of test/tab_redraw_1120_test.dart,
// test/miner_stats_tab_test.dart and test/w8_history_pending_test.dart: a
// sealed session with one receive remembered, and an in-process pool for the
// Flux tab (support/miner_stats_pool.dart).
//
// Each check is recorded and the walk goes on, so one run reports every
// failing step; the test fails at the end if any check failed. One
// screenshot per tab: binding.takeScreenshot on Android (the driver saves
// them), a capture of the app's own layer on Linux (PNG files under
// C1120_SHOT_DIR), plus the X display through `import` or `xwd` when either
// is installed.
//
// Variant: --dart-define=C1120_BIO=device boots with the production
// DeviceBiometrics instead of the stub; with C1120_KEYRING=yes a Secret
// Service is expected (gnome-keyring in a dbus-run-session), otherwise none.
// On Linux it then checks no biometric unlock is offered, the boot time to the
// unlock screen, and that no password is remembered at all (W56: Linux cannot
// bind it to a biometric check), with or without a Secret Service.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/mine_view_key.dart';
import 'package:shear_wallet/miner_stats.dart';
import 'package:shear_wallet/miner_stats_tab.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_request_guard.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/miner_stats_pool.dart';

const _gatePassword = 'correct-horse';
const _newPassword = 'battery-staple-9';
const _txId = 'in-walk';
const _txHeight = 40;
const _need = ShearLedger.spendableConfirmations;
const _order = ['Continuum', 'Flow', 'Vortex', 'Flux', 'Shearview', 'Closure'];
const _shotDirDefine = String.fromEnvironment('C1120_SHOT_DIR');
const _deviceBio = String.fromEnvironment('C1120_BIO') == 'device';
const _keyringExpected = String.fromEnvironment('C1120_KEYRING') == 'yes';

final _shotKey = GlobalKey();
final _results = <String>[];
final _failures = <String>[];

void _check(String step, bool ok, [String detail = '']) {
  final line = '${ok ? 'PASS' : 'FAIL'} $step${detail.isEmpty ? '' : ' ($detail)'}';
  _results.add(line);
  if (!ok) _failures.add(line);
  // ignore: avoid_print
  print('C1120_WALK $line');
}

bool _has(Finder f) => f.evaluate().isNotEmpty;

/// Real-time pumps: the live binding runs the app's own timers and isolates.
Future<void> _settle(WidgetTester tester, [int ms = 600]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<bool> _waitFor(WidgetTester tester, Finder f, {int seconds = 30}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (_has(f)) return true;
  }
  return _has(f);
}

Future<void> _step(String name, Future<void> Function() body) async {
  try {
    await body();
  } catch (e, st) {
    final first = st.toString().split('\n').take(4).join(' | ');
    _check('$name: threw', false, '$e @ $first');
  }
}

String? get _shotDir {
  if (_shotDirDefine.isNotEmpty) return _shotDirDefine;
  final env = Platform.environment['C1120_SHOT_DIR'];
  return (env == null || env.isEmpty) ? null : env;
}

Future<void> _shot(IntegrationTestWidgetsFlutterBinding binding, WidgetTester tester, String name) async {
  await _settle(tester, 300);
  if (Platform.isAndroid) {
    try {
      await binding.takeScreenshot(name);
      _check('screenshot $name', true, 'driver');
    } catch (e) {
      _check('screenshot $name', false, '$e');
    }
    return;
  }
  final dir = _shotDir ?? '${Directory.systemTemp.path}/c1120-shots';
  Directory(dir).createSync(recursive: true);
  try {
    final boundary = _shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    _check('screenshot $name', true, 'app layer ${image.width}x${image.height}');
  } catch (e) {
    _check('screenshot $name', false, '$e');
  }
  if (Platform.isLinux && (Platform.environment['DISPLAY'] ?? '').isNotEmpty) {
    for (final (tool, args) in [
      ('import', ['-window', 'root', '$dir/$name.display.png']),
      ('xwd', ['-root', '-silent', '-out', '$dir/$name.display.xwd']),
    ]) {
      try {
        final r = await Process.run(tool, args);
        if (r.exitCode == 0) {
          // ignore: avoid_print
          print('C1120_WALK display capture $name via $tool');
          break;
        }
      } on ProcessException {
        // Not installed: the app-layer PNG above stands.
      }
    }
  }
}

Future<void> _goTab(WidgetTester tester, String label) async {
  await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf(label)));
  await _settle(tester);
}

ShearWalletAppState _state(WidgetTester tester) => tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));

Future<void> _tapKey(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key), skipOffstage: false);
  await tester.ensureVisible(f);
  await _settle(tester, 300);
  await tester.tap(f);
  await _settle(tester);
}

/// Types [text] into the field [f] and checks the field holds it. On the Linux
/// desktop shell a second enterText into the unlock field, after a refused
/// password, left the old text in place: the field had lost focus, so the
/// test text input reached no client. A tap focuses the field first, as a user
/// does, and the text is checked before the walk goes on.
Future<void> _type(WidgetTester tester, Finder f, String text, String what) async {
  final edit = find.descendant(of: f, matching: find.byType(EditableText), matchRoot: true).first;
  String now() => tester.widget<EditableText>(edit).controller.text;
  for (var attempt = 0; attempt < 2 && now() != text; attempt++) {
    await tester.tap(f);
    await _settle(tester, 300);
    await tester.enterText(f, text);
    await _settle(tester, 300);
  }
  _check('typed into $what', now() == text, 'length ${now().length}');
}

Future<void> _enterKey(WidgetTester tester, String key, String text) async {
  final f = find.byKey(Key(key), skipOffstage: false);
  await tester.ensureVisible(f);
  await _settle(tester, 200);
  await _type(tester, f, text, key);
}

Future<String?> _clip() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The integration binding leaves registerTestTextInput false
  // (integration_test.dart), so on a device tester.enterText can reach no
  // text-input client and leave the field empty (money-flow phone run, 5 Dec).
  // Register the test text input once for the whole run.
  binding.testTextInput.register();

  testWidgets('combined-1120 platform walk: login, Continuum, Flow, Vortex, Flux, Shearview, Closure', (tester) async {
    // ignore: avoid_print
    print('C1120_WALK platform=${Platform.operatingSystem} ${Platform.operatingSystemVersion}');

    // A sealed wallet with one receive remembered (W8 CLI fixture).
    final dir = Directory.systemTemp.createTempSync('shear-c1120-walk-');
    final store = File('${dir.path}/session.json');
    final seed = ShearSession(store: store);
    await seed.loadOrCreate();
    await seed.setPassword(_gatePassword);
    final ident = seed.identity!;
    final dest = (ShearLedger()..bindIdentity(ident)).homeDest(ident.address, paymentCode: ident.paymentCode);
    seed.rememberedDests = [dest];
    seed.rememberedTxs = [
      ShearTx(id: _txId, from: 'alice', to: dest, units: BigInt.parse(parseSheDecimalToNanos('1.5')!), kind: 'receive', height: _txHeight, confirmed: false)
          .toJson(),
    ];
    seed.rememberedSealedHeight = _txHeight + 3; // 4/9
    // The pool this wallet remembers (set under My pool): Flux reads it with no input.
    seed.poolAddress = 'https://pool.shear.digital';
    await seed.persist();

    WalkStatsPool? pool;
    debugMinerStatsPost = (c, route, body, {session}) {
      pool ??= WalkStatsPool(c.tag);
      return pool!.post(c, route, body, session: session);
    };

    final session = ShearSession(store: store);
    final ledger = ShearLedger();
    // C1120_BIO=device boots with the production biometrics (DeviceBiometrics),
    // as main() does.
    final ShearBiometrics bio = _deviceBio ? DeviceBiometrics() : const NoBiometrics();
    // ignore: avoid_print
    print('C1120_WALK biometrics=${_deviceBio ? 'device' : 'stub'} keyring=${_keyringExpected ? 'yes' : 'no'}');
    final boot = Stopwatch()..start();
    await tester.pumpWidget(RepaintBoundary(
      key: _shotKey,
      child: ShearWalletApp(
        session: session,
        ledger: ledger,
        biometrics: bio,
        skipPoolSync: true,
      ),
    ));
    if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
    final ready = await _waitFor(tester, find.text('Unlock'), seconds: 30);
    boot.stop();
    // ignore: avoid_print
    print('C1120_WALK boot to the unlock screen ${boot.elapsedMilliseconds} ms');
    _check('boot: the unlock screen within 20 s', ready && boot.elapsed < const Duration(seconds: 20),
        '${boot.elapsedMilliseconds} ms');
    await _settle(tester, 1500);

    // ---- Login.
    await _step('login', () async {
      _check('login: the unlock screen is shown', ready && _has(find.text('Unlock')));
      if (_deviceBio && Platform.isLinux) {
        _check('login: no biometric unlock offered on this desktop',
            !_has(find.byKey(const Key('unlock-biometrics'))));
      }
      await _shot(binding, tester, '00-login');
      await _type(tester, find.byType(TextField).first, 'wrong-password', 'the unlock field');
      await tester.tap(find.text('Unlock'));
      final wrong = await _waitFor(tester, find.text('Wrong password.'), seconds: 60);
      _check('login: a wrong password is refused', wrong);
      await _type(tester, find.byType(TextField).first, _gatePassword, 'the unlock field');
      await tester.tap(find.text('Unlock'));
      final shell = await _waitFor(tester, find.byType(NavigationBar), seconds: 90);
      _check('login: the right password opens the wallet shell', shell);
      if (!shell) {
        // Name the screen the unlock stopped on.
        // RichText: SheText renders no Text widget (6 Dec); every Text ends in one.
        final seen = tester
            .widgetList<RichText>(find.byType(RichText))
            .map((r) => r.text.toPlainText(includePlaceholders: false))
            .where((s) => s.trim().isNotEmpty)
            .take(40)
            .join(' | ');
        // ignore: avoid_print
        print('C1120_WALK NOTE login stuck on: $seen');
        await _shot(binding, tester, '00-login-stuck');
      }
      _check('login: the opened identity is the sealed one', session.identity?.address == ident.address);
    });
    if (!_has(find.byType(NavigationBar))) {
      fail('the wallet shell never opened: ${_failures.join('; ')}');
    }
    await _settle(tester, 1000);
    final firstTab = _state(tester).tab;
    // The seeded session carries no chain genesis, so unlock does not take its
    // remembered tip as read; the walk sets the tip the way a follow would.
    // ignore: avoid_print
    print('C1120_WALK NOTE after unlock: confirmations of the seeded receive '
        '${ledger.confirmationsOf(_txHeight)} (remembered tip ${_txHeight + 3}, no genesis seeded)');
    // X18 (CA P3-2, FUX P3-1): before the tip is set, W54 shows no count for
    // the receive, and nothing is painted: Spendable says syncing, and no
    // height shows as live on the bar.
    _check('W54: no confirmation count before the verified tip', ledger.shownConfirmations(_txHeight) == null,
        '${ledger.shownConfirmations(_txHeight)}');
    String spendNow() {
      final f = find.byKey(const Key('continuum-spendable'), skipOffstage: false);
      return _has(f) ? (tester.widget<Text>(f).data ?? '') : '<missing>';
    }

    _check('Continuum: Spendable says syncing before any read (nothing painted)', spendNow() == kSpendableSyncing,
        spendNow());
    _check('shell: no live height on the bar before a node answered',
        !_has(find.byKey(const Key('wallet-block-height'), skipOffstage: false)));
    ledger.settleTo(_txHeight + 3);
    await _goTab(tester, 'Flow');
    await _goTab(tester, 'Continuum');

    // ---- Continuum.
    await _step('Continuum', () async {
      final dests = tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)).toList();
      _check('shell: the bottom bar is the six tabs in order', '${dests.map((d) => d.label).toList()}' == '$_order',
          '${dests.map((d) => d.label).toList()}');
      _check('shell: Continuum is the first tab after login', firstTab == 0, 'tab $firstTab');
      // ignore: avoid_print
      print('C1120_WALK layout ${tester.view.physicalSize} dpr ${tester.view.devicePixelRatio}');
      _check('Continuum: the receive is at ${3 + 1}/$_need', ledger.confirmationsOf(_txHeight) == 4,
          'confirmations ${ledger.confirmationsOf(_txHeight)}');
      final spend = find.byKey(const Key('continuum-spendable'));
      final pend = find.byKey(const ValueKey('pending-row-$_txId'));
      final code = find.byKey(const Key('receive-she1-full'));
      _check('Continuum: Spendable shown', _has(spend));
      // X18: no read in the walk (no node), so the figure is still syncing.
      _check('Continuum: Spendable is syncing, never a figure from the saved book',
          _has(spend) && tester.widget<Text>(spend).data == kSpendableSyncing,
          _has(spend) ? '${tester.widget<Text>(spend).data}' : '<missing>');
      _check('Continuum: the pending row shown', _has(pend));
      _check('Continuum: the payment code shown', _has(code));
      if (_has(spend) && _has(pend) && _has(code)) {
        final ys = tester.getTopLeft(spend).dy;
        final yp = tester.getTopLeft(pend).dy;
        final yc = tester.getTopLeft(code).dy;
        _check('Continuum: Spendable above Pending', ys < yp, 'y $ys < $yp');
        _check('Continuum: Pending above the payment code', yp < yc, 'y $yp < $yc');
      }
      final bar = find.byType(AppBar);
      _check('Continuum: the top bar has no settings control',
          !_has(find.descendant(of: bar, matching: find.byIcon(Icons.settings))) &&
              !_has(find.descendant(of: bar, matching: find.byType(IconButton))));
      _check('Continuum: no Flux view before the Flux tab', !_has(find.byType(MinerStatsTab)) && pool == null);
      await _shot(binding, tester, '01-continuum');
    });

    // ---- Flow.
    await _step('Flow', () async {
      await _goTab(tester, 'Flow');
      _check('Flow: the tab is selected', _state(tester).tab == kTabs.indexOf('Flow'));
      for (final k in ['flow-send', 'flow-amount']) {
        _check('Flow: $k present', _has(find.byKey(Key(k), skipOffstage: false)));
      }
      _check('Flow: no exception on open', tester.takeException() == null);
      String feeNow() {
        final f = find.byKey(const Key('flow-send-fee'), skipOffstage: false);
        return _has(f) ? (tester.widget<Text>(f).data ?? '') : '<missing>';
      }

      // X18 (FUX P3-1): the levy line, exact. No read in the walk, so no
      // quote: 'Fee …' with no amount, and still 'Fee …' with one, since the
      // send gate plans nothing while Spendable says syncing.
      _check('Flow: the levy line waits for a quote with no amount', feeNow() == flowFeeLine(null), feeNow());
      await _enterKey(tester, 'flow-amount', '1');
      _check('Flow: the levy line still waits for a quote while Spendable says syncing',
          feeNow() == flowFeeLine(null) && feeNow() == 'Fee …', feeNow());
      await _enterKey(tester, 'flow-amount', '');
      await _shot(binding, tester, '02-flow');
    });

    // ---- Vortex.
    await _step('Vortex', () async {
      await _goTab(tester, 'Vortex');
      _check('Vortex: the tab is selected', _state(tester).tab == kTabs.indexOf('Vortex'));
      final chips = find.byType(ChoiceChip);
      _check('Vortex: the vortice chips are shown', _has(chips), '${chips.evaluate().length} chips');
      _check('Vortex: no exception on open', tester.takeException() == null);
      await _shot(binding, tester, '03-vortex');
      if (_has(chips)) {
        // The last chip adds a vortice: its page holds the deploy key field.
        await tester.ensureVisible(chips.last);
        await tester.tap(chips.last);
        await _settle(tester);
        _check('Vortex: the add chip shows the vortice key field',
            _has(find.byKey(const Key('vortice-key'), skipOffstage: false)));
        await _shot(binding, tester, '03-vortex-add');
        await tester.ensureVisible(chips.first);
        await tester.tap(chips.first);
        await _settle(tester);
      }
      // X18 (CA P3-2): Deposit is greyed while Spendable says syncing (no read
      // in the walk), never enabled on a figure from the saved book.
      final deposit = find.byKey(const Key('reserve-send'), skipOffstage: false);
      _check('Vortex: Spendable says syncing (no read)',
          !ledger.spendableFigureReady(ident.address, paymentCode: ident.paymentCode));
      _check('Vortex: the Deposit button is shown', _has(deposit));
      _check('Vortex: Deposit is greyed while Spendable says syncing',
          _has(deposit) && tester.widget<FilledButton>(deposit).onPressed == null,
          _has(deposit) ? 'onPressed ${tester.widget<FilledButton>(deposit).onPressed}' : '<missing>');
    });

    // ---- Flux.
    await _step('Flux', () async {
      await _goTab(tester, 'Flux');
      _check('Flux: the miner stats view is open', _has(find.byType(MinerStatsTab)));
      // W31: with no remote-node consent the tab sends nothing and asks first.
      final gate = find.byKey(const Key('miner-stats-consent'), skipOffstage: false);
      // X18 (CA P3-1): the seeded session has no remote consent, so the gate
      // must show (a W31 revert would skip it).
      _check('Flux: the consent gate is shown (no remote consent)', _has(gate));
      if (_has(gate)) {
        await _settle(tester, 1500);
        _check('Flux: before consent nothing is sent to the pool', pool == null || pool!.calls.isEmpty,
            '${pool?.calls}');
        _check('Flux: the remote-node warning is shown on the tab',
            _has(find.byKey(const Key('miner-stats-remote-warning'), skipOffstage: false)));
        await _shot(binding, tester, '04-flux-consent');
        await _tapKey(tester, 'miner-stats-consent');
        final dialog = await _waitFor(tester, find.byKey(const Key('remote-node-warning-accept')), seconds: 15);
        _check('Flux: Read my miner stats asks the remote-node warning', dialog);
        await _shot(binding, tester, '04-flux-warning');
        if (dialog) {
          await tester.tap(find.byKey(const Key('remote-node-warning-accept')));
          await _settle(tester);
        }
      }
      final rows = await _waitFor(tester, find.byKey(const Key('miner-stats-Hashrate')), seconds: 60);
      _check('Flux: the first read runs with no further input',
          rows && '${pool?.calls}' == '[$kMinerStatsChallengeRoute, $kMinerStatsSessionRoute, $kMinerStatsReadRoute]',
          '${pool?.calls}');
      _check('Flux: the pool saw no refused request', pool != null && pool!.refusals.isEmpty, '${pool?.refusals}');
      String txt(String k) {
        final f = find.byKey(Key(k), skipOffstage: false);
        return _has(f) ? (tester.widget<Text>(f).data ?? '') : '<missing>';
      }

      final tag = minerTagOfDest(ledger.miningDest(ident.address, paymentCode: ident.paymentCode)!);
      _check('Flux: Miner tag row', txt('miner-stats-Miner tag') == tag, txt('miner-stats-Miner tag'));
      _check('Flux: Hashrate row', txt('miner-stats-Hashrate') == '1.23 kR/s', txt('miner-stats-Hashrate'));
      _check('Flux: Accepted shares row', txt('miner-stats-Accepted shares') == '42', txt('miner-stats-Accepted shares'));
      _check('Flux: Hashes this round row', txt('miner-stats-Hashes this round') == '9000',
          txt('miner-stats-Hashes this round'));
      // W30: the pool keeps no miner money: no money row, never a painted 0.
      for (final money in ['Pending', 'Unconfirmed', 'Confirmed sent']) {
        _check('Flux: no $money money row', !_has(find.byKey(Key('miner-stats-$money'), skipOffstage: false)));
      }
      _check('Flux: worker row', _has(find.byKey(const Key('miner-stats-worker-rigphone'), skipOffstage: false)));
      await _shot(binding, tester, '04-flux');

      await Clipboard.setData(const ClipboardData(text: 'c1120-before'));
      await _tapKey(tester, 'copy-mine-base');
      final cert = await _clip();
      _check('Flux: Copy certificate puts the certificate on the clipboard',
          cert != null && cert.isNotEmpty && cert != 'c1120-before', 'length ${cert?.length}');
      await _tapKey(tester, 'copy-view-key');
      final key = await _clip();
      final want = miningViewKeyHex(ledger, kBookMagic, ident.address, paymentCode: ident.paymentCode);
      _check('Flux: Copy stats key copies the stats key', key == want, 'length ${key?.length}');
      if (key != null && key.length > 256) {
        _check('Flux: the view seed is never painted', !_has(find.textContaining(key.substring(256))));
      }
      await _tapKey(tester, 'miner-stats-revoke');
      final revoked = await _waitFor(tester, find.textContaining('Links revoked: 3'), seconds: 30);
      _check('Flux: Revoke links revokes', revoked);
      await _shot(binding, tester, '04-flux-after-actions');
      await Clipboard.setData(const ClipboardData(text: ''));

      // The open tab reads again on its cadence (the control for the next check).
      final before = pool?.calls.length ?? 0;
      await _settle(tester, kMinerStatsRefresh.inMilliseconds + 3000);
      final after = pool?.calls.length ?? 0;
      _check('Flux: the open tab reads again on its cadence', after > before,
          '${after - before} reads in ${kMinerStatsRefresh.inSeconds + 3}s');
    });

    // ---- Shearview (leaving Flux for it).
    await _step('Shearview', () async {
      final atLeave = pool?.calls.length ?? 0;
      await _goTab(tester, 'Shearview');
      _check('Flux: leaving the tab drops its view', !_has(find.byType(MinerStatsTab)));
      final row = find.byKey(const Key('shearview-row-$_txId'));
      _check('Shearview: the receive row is in history', _has(row));
      _check('Shearview: the row reads pending 4/$_need', _has(find.textContaining('pending 4/$_need')));
      await _shot(binding, tester, '05-shearview-pending');

      // The tip moves to the ninth confirmation.
      ledger.settleTo(_txHeight + _need - 1);
      await _goTab(tester, 'Continuum');
      _check('Continuum: the receive leaves Pending at $_need/$_need',
          !_has(find.byKey(const ValueKey('pending-row-$_txId'))));
      await _goTab(tester, 'Shearview');
      final rowText = _has(row)
          ? tester
              .widgetList<RichText>(find.descendant(of: row, matching: find.byType(RichText)))
              .map((r) => r.text.toPlainText(includePlaceholders: false))
              .join(' | ')
          : '<missing>';
      _check('Shearview: the row reads confirmed at $_need', rowText.contains('confirmed') && !rowText.contains('pending'),
          rowText);
      await _shot(binding, tester, '05-shearview-confirmed');

      _check('Shearview: History | Advanced / raw switch present',
          _has(find.byKey(const Key('shearview-mode-history'))) && _has(find.byKey(const Key('shearview-mode-raw'))));
      _check('Shearview: History shows no raw view', !_has(find.byKey(const Key('resistance-cli'))));
      await _tapKey(tester, 'shearview-mode-raw');
      _check('Shearview: Advanced / raw shows the raw view',
          _has(find.byKey(const Key('resistance-cli'))) && _has(find.byKey(const Key('resistance-sync-height'))));
      await _shot(binding, tester, '05-shearview-raw');
      await _tapKey(tester, 'shearview-mode-history');
      _check('Shearview: History again hides the raw view', !_has(find.byKey(const Key('resistance-cli'))));
      if (_has(row)) {
        await tester.tap(row);
        await _settle(tester);
        _check('Shearview: a row opens raw in place',
            _state(tester).tab == kTabs.indexOf('Shearview') && _has(find.byKey(const Key('resistance-cli'))));
      }

      // Nothing from Flux runs once it is left: wait past its cadence.
      await _settle(tester, kMinerStatsRefresh.inMilliseconds + 3000);
      _check('Flux: leaving the tab stops reads', (pool?.calls.length ?? 0) == atLeave,
          '${(pool?.calls.length ?? 0) - atLeave} reads after leaving');
    });

    // ---- Closure.
    await _step('Closure', () async {
      await _goTab(tester, 'Closure');
      _check('Closure: the tab is selected', _state(tester).tab == kTabs.indexOf('Closure'));
      for (final k in [
        'closure-link-status',
        'closure-sync-status',
        'closure-remote-consent',
        'settings-public-node',
        'settings-dark-mode',
        'closure-password-current',
        'closure-password-new',
        'closure-password-confirm',
        'closure-password-change',
        'export-shewall',
        'import-shewall',
        'view-key-import-open',
      ]) {
        _check('Closure: $k present', _has(find.byKey(Key(k), skipOffstage: false)));
      }
      String texts(String k) {
        final f = find.byKey(Key(k), skipOffstage: false);
        if (!_has(f)) return '<missing>';
        final own = tester.widget(f);
        final inner = tester
            .widgetList<RichText>(find.descendant(of: f, matching: find.byType(RichText), skipOffstage: false))
            .map((r) => r.text.toPlainText(includePlaceholders: false))
            .join(' ');
        return own is Text ? (own.data ?? own.textSpan?.toPlainText() ?? '') : inner;
      }

      final link = texts('closure-link-status');
      final sync = texts('closure-sync-status');
      final consent = texts('closure-remote-consent');
      // X18 (FUX P3-1): the exact lines a user sees, not just some text.
      _check('Closure: link is not connected (no node in the walk)', link == 'Link  not connected', link);
      _check('Closure: sync says syncing, never a saved height', sync == 'Sync  syncing (not live yet)', sync);
      _check('Closure: the remote-node warning reads accepted (accepted in Flux)',
          consent == 'Remote-node warning: accepted.', consent);
      await _shot(binding, tester, '06-closure');

      // Change password: the wrong current one changes nothing; the right one does.
      await _enterKey(tester, 'closure-password-current', 'wrong-one');
      await _enterKey(tester, 'closure-password-new', _newPassword);
      await _enterKey(tester, 'closure-password-confirm', _newPassword);
      await _tapKey(tester, 'closure-password-change');
      final err = await _waitFor(tester, find.byKey(const Key('closure-password-error'), skipOffstage: false), seconds: 60);
      _check('Closure: a wrong current password is refused', err && session.password == _gatePassword);
      await _enterKey(tester, 'closure-password-current', _gatePassword);
      await _enterKey(tester, 'closure-password-new', _newPassword);
      await _enterKey(tester, 'closure-password-confirm', _newPassword);
      await _tapKey(tester, 'closure-password-change');
      final end = DateTime.now().add(const Duration(seconds: 90));
      while (session.password != _newPassword && DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      _check('Closure: Change password takes the new password', session.password == _newPassword);
      // The session holds the new password before the reseal lands: setPassword
      // sets it, then awaits two Argon passes and the write. The app confirms
      // with its snack bar once the write is done; wait for that and for the
      // session file's write queue to drain before opening the file.
      final done = await _waitFor(tester, find.textContaining('Password changed.'), seconds: 90);
      final idleBy = DateTime.now().add(const Duration(seconds: 60));
      while (!ShearSession.debugPersistIdle(store) && DateTime.now().isBefore(idleBy)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      _check('Closure: the app confirms the reseal and its write finished',
          done && ShearSession.debugPersistIdle(store));
      final again = ShearSession(store: store);
      String? opened;
      try {
        await again.loadOrCreate();
        opened = (await again.unlock(_newPassword)).address;
      } catch (e) {
        opened = 'error: $e';
      }
      _check('Closure: the new password opens the stored wallet', opened == ident.address, opened.toString());
      await _shot(binding, tester, '06-closure-password-changed');
      if (_deviceBio && Platform.isLinux) {
        final sw = find.byKey(const Key('settings-biometrics'), skipOffstage: false);
        final tile = _has(sw) ? tester.widget<SwitchListTile>(sw) : null;
        _check('Closure: the biometrics switch is off and cannot be turned on on this desktop',
            tile != null && tile.onChanged == null && !tile.value, 'tile ${tile != null}');
        _check('Closure: biometrics stay off after unlock', !session.biometricsEnabled);
      }
    });

    // ---- Production biometrics store (C1120_BIO=device, Linux): W56, no
    // password is remembered on a desktop that cannot bind it to biometrics.
    if (_deviceBio && Platform.isLinux) {
      await _step('keyring', () async {
        final probe = 'c1120-keyring-probe-${DateTime.now().microsecondsSinceEpoch}';
        final sw = Stopwatch()..start();
        final avail = await bio.available;
        _check('keyring: no biometric sensor reported on this desktop', !avail, '${sw.elapsedMilliseconds} ms');
        final before = await bio.recalledPassword();
        _check('keyring: nothing remembered before', before == null);
        final kept = await bio.rememberPassword(probe);
        final back = await bio.recalledPassword();
        _check('keyring: no password is remembered on this desktop (no biometric binding)',
            !kept && back == null, 'kept $kept');
        sw.stop();
        _check('keyring: the probe answers within 10 s (no hang)', sw.elapsed < const Duration(seconds: 10),
            '${sw.elapsedMilliseconds} ms');
        // While it is remembered, the probe text must sit in no plain file the
        // app or the keyring wrote (the keyring file is encrypted).
        await _settle(tester, 1500);
        final roots = <String>{
          dir.path,
          Platform.environment['XDG_DATA_HOME'] ?? '${Platform.environment['HOME']}/.local/share',
          '${Platform.environment['XDG_CONFIG_HOME'] ?? '${Platform.environment['HOME']}/.config'}/shear_wallet',
        };
        final hits = <String>[];
        var scanned = 0;
        for (final r in roots) {
          final d = Directory(r);
          if (!d.existsSync()) continue;
          for (final e in d.listSync(recursive: true, followLinks: false)) {
            if (e is! File) continue;
            try {
              if (e.lengthSync() > 8 << 20) continue;
              scanned++;
              if (String.fromCharCodes(e.readAsBytesSync()).contains(probe)) hits.add(e.uri.pathSegments.last);
            } catch (_) {}
          }
        }
        _check('keyring: the probe is in no plain file ($scanned scanned)', hits.isEmpty, hits.join(','));
        await bio.forget();
        _check('keyring: forget leaves nothing remembered', await bio.recalledPassword() == null);
      });
    }

    debugMinerStatsPost = null;
    await tester.pumpWidget(const SizedBox());
    await _settle(tester, 500);
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
    final passed = _results.where((r) => r.startsWith('PASS')).length;
    // ignore: avoid_print
    print('C1120_WALK SUMMARY pass=$passed fail=${_failures.length} platform=${Platform.operatingSystem}');
    // Keep what takeScreenshot put in reportData ('screenshots'); the driver saves those.
    binding.reportData = <String, dynamic>{
      ...?binding.reportData,
      'c1120_walk': {'platform': Platform.operatingSystem, 'pass': passed, 'fail': _failures.length, 'results': _results},
    };
    expect(_failures, isEmpty, reason: _failures.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 15)));
}
