// The Owner's phone review (C-1128, C-1129): no step of login or of the dark mode switch may
// throw into the red error screen, the first-run screen has one short heading, and Continuum
// shows the she1 pay code in a copy box with its QR folded away until asked for.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr_shell.dart';
import 'package:shear_wallet/rest_frame_address.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'test-pass-1';

class _Tip0 implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(0, 64, BigInt.zero);

  @override
  Future<List<Uint8List>> headers(int from) async => [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];

  @override
  void close([String reason = 'done']) {}
}

/// Whether [_GenesisTip] is a node of the chain this build joins yet.
class _Switch {
  bool onChain = false;
}

/// A node at the genesis of the chain this build joins once [_Switch.onChain] is set: a wallet
/// that follows it is at the tip, at height 0. Until then it says another chain start, and the
/// wallet does not follow it.
class _GenesisTip implements QrWalletSource {
  _GenesisTip(this.on);
  final _Switch on;

  @override
  Future<QrWalletStatus> hello() async =>
      QrWalletStatus(0, 64, on.onChain ? qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).genesis.timeMs : BigInt.zero);

  @override
  Future<List<Uint8List>> headers(int from) async => [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];

  @override
  void close([String reason = 'done']) {}
}

Future<ShearSession> _session(WidgetTester tester, {required bool withPassword}) async {
  final dir = Directory.systemTemp.createTempSync('qr-review-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    if (withPassword) await session.setPassword(_pw);
    await session.persist();
  });
  return session;
}

Future<void> _pumpApp(
  WidgetTester tester, {
  required bool startUnlocked,
  bool withPassword = true,
  Size size = const Size(1200, 2800),
  bool hostAndroid = true,
  QrWalletSource Function()? source,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final session = await _session(tester, withPassword: withPassword);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: startUnlocked,
    skipPoolSync: true,
    hostAndroid: hostAndroid,
    newChain: true,
    qrConnect: (_) async => source?.call() ?? _Tip0(),
    qrHash: (_) => Uint8List(32),
    qrNowMs: () => BigInt.from(1),
  ));
}

/// Pump until [done], failing at the first exception a frame throws.
Future<bool> _pumpUntil(WidgetTester tester, bool Function() done, {int rounds = 400}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    final blown = tester.takeException();
    expect(blown, isNull, reason: 'a frame threw: $blown');
    expect(find.byType(ErrorWidget), findsNothing, reason: 'the red error screen was drawn');
    if (done()) return true;
  }
  return done();
}

Finder _dest(int i) => find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(i);

void main() {
  final noLib = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  testWidgets('the first run asks for a password under one short heading, with a show and hide control on each field', (tester) async {
    await _pumpApp(tester, startUnlocked: false, withPassword: false);
    await _pumpUntil(tester, () => tester.any(find.byKey(const Key('lock-password'))));
    expect(find.byKey(const Key('lock-heading')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('lock-heading'))).data, 'SET A PASSWORD, ANON.');
    expect(find.textContaining('It encrypts shewall.bin so you can restore'), findsNothing, reason: 'the long text above the fields is gone');
    expect(find.byKey(const Key('lock-backup-reminder')), findsOneWidget);
    expect(find.byKey(const Key('lock-password-eye')), findsOneWidget);
    expect(find.byKey(const Key('lock-confirm-eye')), findsOneWidget);
    EditableText field(String key) => tester.widget<EditableText>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(EditableText)));
    expect(field('lock-password').obscureText, isTrue);
    await tester.tap(find.byKey(const Key('lock-password-eye')));
    await tester.pump();
    expect(field('lock-password').obscureText, isFalse);
    expect(field('lock-confirm').obscureText, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a wrong password says so on the lock screen, the right one opens the wallet, and no frame throws', (tester) async {
    await _pumpApp(tester, startUnlocked: false);
    await _pumpUntil(tester, () => tester.any(find.byKey(const Key('lock-password'))));
    expect(find.byKey(const Key('lock-heading')), findsNothing, reason: 'the heading is for the first run only');

    await tester.enterText(find.byKey(const Key('lock-password')), 'not-the-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    expect(await _pumpUntil(tester, () => tester.any(find.byKey(const Key('lock-error')))), isTrue, reason: 'the refusal is shown');
    expect(find.text('Wrong password.'), findsOneWidget);
    expect(find.byKey(const Key('lock-password')), findsOneWidget, reason: 'still the lock screen');
    expect(find.byType(NavigationBar), findsNothing);

    await tester.enterText(find.byKey(const Key('lock-password')), _pw);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue, reason: 'the wallet opened');
    expect(find.byKey(const Key('lock-password')), findsNothing);

    // Continuum: Spendable first, then the pay code in its box; the QR is folded away.
    expect(find.byKey(const Key('qr-spendable')), findsOneWidget);
    expect(await _pumpUntil(tester, () => tester.any(find.byKey(const Key('qr-pay-code-box')))), isTrue, reason: 'the pay code box is shown');
    final shown = tester.widget<SelectableText>(find.byKey(const Key('qr-pay-code-box'))).data!;
    expect(shown.startsWith('she1'), isTrue, reason: 'the whole she1 pay code');
    expect(shown.length, greaterThan(40));
    expect(find.byKey(const Key('qr-pay-code-copy')), findsOneWidget);
    expect(find.byType(QrImageView), findsNothing, reason: 'the QR is hidden until asked for');
    expect(find.byKey(const Key('qr-pay-code-qr-fold')), findsOneWidget);
    expect(find.byType(AnimatedSize), findsWidgets);
    final box = tester.getTopLeft(find.byKey(const Key('qr-pay-code-box'))).dy;
    expect(box, lessThan(tester.getTopLeft(find.byKey(const Key('qr-pay-code-qr-toggle'))).dy), reason: 'the box is above the QR section');

    await tester.tap(find.byKey(const Key('qr-pay-code-qr-toggle')));
    await tester.pump();
    final folded = tester.getSize(find.byKey(const Key('qr-pay-code-qr-fold'))).height;
    await tester.pump(const Duration(milliseconds: 80));
    final rolling = tester.getSize(find.byKey(const Key('qr-pay-code-qr-fold'))).height;
    await _pumpUntil(tester, () => false, rounds: 12);
    final open = tester.getSize(find.byKey(const Key('qr-pay-code-qr-fold'))).height;
    expect(find.byType(QrImageView), findsOneWidget);
    expect(rolling, greaterThan(folded), reason: 'the QR rolls down');
    expect(rolling, lessThan(open), reason: 'over several frames, not at once');

    await tester.tap(find.byKey(const Key('qr-pay-code-qr-toggle')));
    await _pumpUntil(tester, () => false, rounds: 12);
    expect(find.byType(QrImageView), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: noLib != null);

  testWidgets('Flux has a Claim control and a hand-made worker tag; Vortex has one dropdown for both lock sizes and a Claim control', (tester) async {
    expect(kQrTestnetLabel, "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)");
    await _pumpApp(tester, startUnlocked: true);
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
    expect(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)), findsNWidgets(6), reason: 'Flux is its own tab (C-1174); Cypher stays inside Flow');

    await tester.tap(_dest(2));
    await _pumpUntil(tester, () => false, rounds: 6);
    expect(find.text('Flux  Φ'), findsOneWidget);
    final claim = find.byKey(const Key('qr-flux-claim'));
    expect(claim, findsOneWidget, reason: 'the Claim control is always shown');
    expect(find.byKey(const Key('qr-flux-claim-status')), findsOneWidget);
    // C-1237: an open wallet has its own tag from the start, made from its seed; a random one
    // can still be made, and is another each time.
    final shown = find.byKey(const Key('qr-worker-tag'));
    final own = tester.any(shown) ? tester.widget<SelectableText>(shown).data : null;
    await tester.ensureVisible(find.byKey(const Key('qr-worker-tag-new')));
    await tester.tap(find.byKey(const Key('qr-worker-tag-new')));
    await _pumpUntil(tester, () => tester.any(shown) && tester.widget<SelectableText>(shown).data != own, rounds: 40);
    final first = tester.widget<SelectableText>(find.byKey(const Key('qr-worker-tag'))).data!;
    expect(first, isNot(own));
    expect(RegExp(r'^[A-Za-z0-9_-]{20,}$').hasMatch(first), isTrue, reason: first);
    expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(first), isFalse);
    await tester.tap(find.byKey(const Key('qr-worker-tag-new')));
    await _pumpUntil(tester, () => tester.widget<SelectableText>(find.byKey(const Key('qr-worker-tag'))).data != first, rounds: 40);
    expect(tester.widget<SelectableText>(find.byKey(const Key('qr-worker-tag'))).data, isNot(first), reason: 'a new tag each time');

    await tester.tap(_dest(3));
    await _pumpUntil(tester, () => false, rounds: 6);
    final tier = find.byKey(const Key('reserve-lock-tier'));
    expect(tier, findsOneWidget);
    String text(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
    expect(text('reserve-amount'), contains('3.14159265358 SHE'));
    expect(text('reserve-amount'), contains('1 vote'));
    expect(text('reserve-lock-total'), 'Total: 3.14159265358 SHE in 1 lock, 1 vote.');
    expect(find.textContaining('Votes equal your locked'), findsNothing);
    expect(find.text('How many multiples of π'), findsNothing);
    await tester.ensureVisible(tier);
    await tester.tap(tier);
    await _pumpUntil(tester, () => false, rounds: 8);
    await tester.tap(find.text('5.17σ lock: 5.17 SHE, 2 votes').last);
    await _pumpUntil(tester, () => false, rounds: 8);
    expect(text('reserve-amount'), contains('Amount: 5.17σ SHE a lock'));
    expect(text('reserve-amount'), contains('2 votes'));
    await tester.enterText(find.byKey(const Key('reserve-lock-sets')), '3');
    await _pumpUntil(tester, () => false, rounds: 3);
    expect(text('reserve-lock-total'), 'Total: 15.51000000000 SHE in 3 locks, 6 votes.');
    // No label sits on another: the amount line ends above the count field.
    expect(tester.getBottomLeft(find.byKey(const Key('reserve-amount'))).dy, lessThan(tester.getTopLeft(find.byKey(const Key('reserve-lock-sets'))).dy));
    expect(find.byKey(const Key('reserve-claim')), findsOneWidget, reason: 'the stake claim control is always shown');
    expect(find.byKey(const Key('reserve-claim-status')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Owner ruling (claim timing): Flux says in plain words when the wallet claims by itself, and
  // that Claim works at any time. The numbers come from the rule (qr_claim_rule.dart).
  testWidgets('Flux says a full set of 26 shares is claimed at once, a smaller set at 28 hours, and Claim works at any time', (tester) async {
    await _pumpApp(tester, startUnlocked: true);
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
    await tester.tap(_dest(2));
    await _pumpUntil(tester, () => false, rounds: 6);
    expect(find.text('Flux  Φ'), findsOneWidget);
    final remark = find.byKey(const Key('flux-claim-remark'), skipOffstage: false);
    expect(remark, findsOneWidget);
    final said = tester.widget<Text>(remark).data!;
    for (final w in ['26', '28 hours', '1,120 blocks', 'Claim', 'automatically', 'any time']) {
      expect(said, contains(w), reason: said);
    }
    for (final w in ['QUILL', 'DEX', 'earn', 'yield', 'interest', '2026', '2027']) {
      expect(said, isNot(contains(w)), reason: said);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Owner ruling (backup copy): on the new chain the line under Export names what the backup
  // restores there (the wallet, its pay code, its Flux state), not the old chain's shear1 and dests.
  testWidgets('Closure on the new chain says the backup restores this wallet, its pay code and its Flux state; no shear1, no dests', (tester) async {
    await _pumpApp(tester, startUnlocked: true, size: const Size(412, 915));
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
    await tester.tap(_dest(5));
    await _pumpUntil(tester, () => false, rounds: 6);
    final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    final copy = find.textContaining('Password seals shewall.bin', skipOffstage: false);
    for (var i = 0; i < 60 && !tester.any(copy); i++) {
      final at = tester.state<ScrollableState>(list).position;
      if (at.pixels >= at.maxScrollExtent) break;
      await tester.drag(list, const Offset(0, -400));
      await _pumpUntil(tester, () => false, rounds: 2);
    }
    expect(copy, findsOneWidget, reason: 'the line under Export');
    final said = tester.widget<Text>(copy).data!;
    expect(said, isNot(contains('shear1')), reason: said);
    expect(said, isNot(contains('dests')), reason: said);
    expect(said, contains('pay code'), reason: said);
    expect(said, contains('Flux'), reason: said);
    expect(find.byKey(const Key('closure-export-copy'), skipOffstage: false), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // The old chain keeps its line under Export word for word (this file pumps only the new chain).
  test('the old chain keeps its Export line: this shear1, dests, and this wallet\'s transactions', () {
    final src = File('lib/main.dart').readAsStringSync();
    const old = "          'Password seals shewall.bin (AES-256-GCM). Export that file and the '\n"
        "          'same password restores this shear1, dests, and this wallet\\'s '\n"
        "          'transactions on another device.',\n";
    expect(src.split(old).length - 1, 1, reason: 'the old-chain sentence is in lib/main.dart once');
    final at = src.indexOf(old);
    final gate = src.lastIndexOf('if (widget.newChain)', at);
    expect(gate, greaterThan(0));
    final between = src.substring(gate, at);
    expect(between, contains("key: Key('closure-export-copy')"), reason: 'the new-chain line comes first');
    expect(between, contains('      else\n        const SheText(\n'), reason: 'the old sentence is the else of the new-chain gate');
  });

  testWidgets('a part of the screen that fails to build shows the fault line, not a page of code', (tester) async {
    final builder = ErrorWidget.builder;
    final onError = FlutterError.onError;
    installShearFaultScreen();
    final shown = ErrorWidget.builder(FlutterErrorDetails(exception: StateError('x')));
    ErrorWidget.builder = builder;
    FlutterError.onError = onError;
    await tester.pumpWidget(shown);
    expect(find.text('Biometric adherence is slavery, anon.'), findsOneWidget);
    expect(find.textContaining('StateError'), findsNothing);
  });

  testWidgets('Closure says the remote-node text once, and its field labels have room above them', (tester) async {
    await _pumpApp(tester, startUnlocked: true);
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
    await tester.tap(_dest(5));
    await _pumpUntil(tester, () => false, rounds: 6);
    final list = find.byType(Scrollable).first;
    var copies = 0;
    final seen = <int>{};
    // The list builds rows as they scroll in: walk it and count each copy once, by its element.
    for (var i = 0; i < 40; i++) {
      for (final e in find.textContaining('This node is not on this device', skipOffstage: false).evaluate()) {
        if (seen.add(identityHashCode(e))) copies += 1;
      }
      if (tester.any(find.byKey(const Key('my-pool-address')))) break;
      await tester.drag(list, const Offset(0, -500));
      await _pumpUntil(tester, () => false, rounds: 2);
    }
    expect(copies, 1, reason: 'the remote-node text is on Closure once');
    final pool = find.byKey(const Key('my-pool-address'));
    expect(pool, findsOneWidget);
    expect(tester.getTopLeft(pool).dy - tester.getBottomLeft(find.text('My pool')).dy, greaterThanOrEqualTo(12));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('no wallet of this build has a red corner flag: no TESTNET ribbon, no DEBUG one, on any screen it starts with (C-1248)', (tester) async {
    // The wallet as it starts: no ribbon of any kind.
    await _pumpApp(tester, startUnlocked: true);
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
    expect(find.byType(Banner), findsNothing, reason: 'no corner ribbon on the wallet');
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).debugShowCheckedModeBanner, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    // The one other screen a build can start with has none either (a test build would paint
    // the framework's own red DEBUG ribbon there unless it is turned off).
    await tester.pumpWidget(const CheckpointMissingApp());
    expect(find.byKey(const Key('checkpoint-missing')), findsOneWidget);
    expect(find.byType(Banner), findsNothing, reason: 'no corner ribbon on the checkpoint screen');
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).debugShowCheckedModeBanner, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    // And the program holds no corner ribbon to paint: not one Banner in its source, no
    // ribbon word, and every app shell turns the framework's ribbon off.
    final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList();
    expect(files.length, greaterThan(20));
    var shells = 0;
    for (final f in files) {
      final src = f.readAsStringSync();
      expect(RegExp(r'(?<![A-Za-z_])Banner\(').hasMatch(src), isFalse, reason: '${f.path} builds a corner ribbon');
      expect(src.contains('BannerLocation'), isFalse, reason: '${f.path} places a corner ribbon');
      expect(src.contains("'TESTNET'"), isFalse, reason: '${f.path} has the ribbon word');
      expect(src.contains('CheckedModeBanner('), isFalse, reason: '${f.path} builds the DEBUG ribbon');
      for (final m in RegExp(r'MaterialApp\(').allMatches(src)) {
        shells += 1;
        final head = src.substring(m.end, (m.end + 400).clamp(0, src.length));
        expect(head.contains('debugShowCheckedModeBanner: false'), isTrue, reason: '${f.path}: an app shell leaves the DEBUG ribbon on');
      }
    }
    expect(shells, greaterThanOrEqualTo(2));
  });

  // P2-3: on the new chain the sync line in Closure and the height in the top bar are the open
  // wallet's own, not the old chain's ledger (which never syncs there): syncing until the
  // wallet's follow reaches the node's tip, then the height it read there.
  for (final android in const [true, false]) {
    testWidgets('Closure sync line and top bar height follow the new-chain wallet: syncing off the tip, its own height at the tip (P2-3, ${android ? 'phone' : 'desktop'})', (tester) async {
      final on = _Switch();
      await _pumpApp(tester, startUnlocked: true, hostAndroid: android, source: () => _GenesisTip(on));
      expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
      String? text(String key) => tester.widget<Text>(find.byKey(Key(key), skipOffstage: false)).data;
      await tester.tap(_dest(5));
      await _pumpUntil(tester, () => false, rounds: 30);
      // No node of this chain answers: the wallet is not at the tip, and nothing says a height.
      expect(text('wallet-connected'), isNot('CONNECTED'));
      expect(text('closure-sync-status'), 'Sync  syncing (not live yet)');
      expect(find.byKey(const Key('wallet-block-height'), skipOffstage: false), findsNothing, reason: 'no height off the tip');
      // A node of this chain answers: the next round of the follow reaches its tip.
      on.onChain = true;
      expect(await _pumpUntil(tester, () => text('wallet-connected') == 'CONNECTED'), isTrue, reason: 'the wallet reached the tip');
      await _pumpUntil(tester, () => false, rounds: 2);
      final bar = android ? 'height 0' : 'block height: height 0';
      expect(find.byKey(const Key('wallet-block-height')), findsOneWidget, reason: 'the bar shows a height at the tip');
      expect(text('wallet-block-height'), bar, reason: 'the bar shows the height the wallet read');
      expect(text('closure-sync-status'), 'Sync  $bar', reason: 'Closure says the same live height');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  // P2-3, P3-3: Closure on the new chain holds none of the old chain's rows: no Send path block
  // (its paths, node field and Apply) and no shear1, she1 or ssa1 mailbox copy.
  testWidgets('Closure on the new chain has no old-chain Send path block and no shear1, she1 or ssa1 mailbox copy (P2-3, P3-3)', (tester) async {
    await _pumpApp(tester, startUnlocked: true, size: const Size(412, 915));
    expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
    await tester.tap(_dest(5));
    await _pumpUntil(tester, () => false, rounds: 6);
    expect(find.byKey(const Key('closure-link-status')), findsOneWidget);
    expect(find.byKey(const Key('closure-sync-status')), findsOneWidget);
    final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    const keys = [
      'closure-send-path',
      'closure-send-path-bare',
      'closure-send-path-local',
      'closure-send-path-full',
      'connect-own-node',
      'closure-apply',
      'closure-she1',
      'closure-she1-fingerprint',
    ];
    // The mailbox block's own copy. (The backup line under Export names shear1 too; it is not
    // part of this block.)
    const words = ['Send path', 'rest-frame', 'shear1 (rest-frame', 'ssa1 mailboxes', 'she1 (public receive ID)', 'Connect Bare'];
    final seen = <String>{};
    // The list builds rows as they scroll in: walk it to its end.
    for (var i = 0; i < 60; i++) {
      for (final k in keys) {
        if (tester.any(find.byKey(Key(k), skipOffstage: false))) seen.add(k);
      }
      for (final w in words) {
        if (tester.any(find.textContaining(w, skipOffstage: false))) seen.add(w);
      }
      if (tester.any(find.byType(RestFrameAddress, skipOffstage: false))) seen.add('RestFrameAddress');
      final at = tester.state<ScrollableState>(list).position;
      if (at.pixels >= at.maxScrollExtent) break;
      await tester.drag(list, const Offset(0, -500));
      await _pumpUntil(tester, () => false, rounds: 2);
    }
    expect(tester.state<ScrollableState>(list).position.pixels, greaterThan(0), reason: 'the walk went down the list');
    expect(seen, isEmpty, reason: 'old-chain rows on new-chain Closure');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // The old chain keeps both blocks as they were (this file pumps only the new chain; the old
  // chain's Closure is pumped in tab_redraw_1120_test and flow_public_consent_test).
  test('the old chain keeps its Send path block and its shear1, she1 and ssa1 mailbox copy on Closure, each behind the new-chain gate (P2-3, P3-3)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final start = src.indexOf('Widget _closure(BuildContext context, ShearIdentity ident)');
    expect(start, greaterThan(0));
    final end = src.indexOf("const SheText('Settings', style", start);
    expect(end, greaterThan(start));
    final closure = src.substring(start, end);
    expect(
      closure,
      contains("      if (!widget.newChain) ...[\n"
          "        const SizedBox(height: 8),\n"
          "        const SheText(\n"
          "          'This is your rest-frame shear1. It never goes on the book. '"),
      reason: 'the mailbox copy is gated to the old chain',
    );
    expect(
      closure,
      contains("      if (!widget.newChain) ...[\n"
          "        const SizedBox(height: 16),\n"
          "        SheText(\n"
          "          'Send path',\n"
          "          key: const Key('closure-send-path'),"),
      reason: 'the Send path block is gated to the old chain',
    );
    for (final k in ['closure-she1', 'closure-she1-fingerprint', 'closure-send-path-bare', 'closure-send-path-local', 'closure-send-path-full', 'connect-own-node', 'closure-apply']) {
      expect(closure, contains("Key('$k')"), reason: 'the old chain still builds $k');
    }
    expect(closure, contains('RestFrameAddress(address: ident.address)'));
  });

  // A phone screen: the Closure list builds its rows as they scroll into view.
  for (final size in const [Size(1200, 2800), Size(412, 915), Size(360, 640)]) {
    testWidgets('the dark mode switch in Closure changes the theme and no frame throws (${size.width.toInt()} x ${size.height.toInt()})', (tester) async {
      await _pumpApp(tester, startUnlocked: true, size: size);
      expect(await _pumpUntil(tester, () => tester.any(find.byType(NavigationBar))), isTrue);
      Brightness now() => Theme.of(tester.element(find.byType(NavigationBar))).brightness;
      final toggle = find.byKey(const Key('settings-dark-mode'));
      for (var tab = 0; tab < 6; tab++) {
        // The switch is in Closure; the theme then changes under every tab in turn.
        await tester.tap(_dest(5));
        await _pumpUntil(tester, () => false, rounds: 4);
        await tester.scrollUntilVisible(toggle, 200, scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first);
        await _pumpUntil(tester, () => false, rounds: 2);
        final before = now();
        await tester.tap(toggle);
        await _pumpUntil(tester, () => false, rounds: 6);
        expect(now(), isNot(before), reason: 'the theme changed');
        // Scroll through the whole tab in the new theme, then leave it.
        await tester.drag(find.byType(ListView).first, const Offset(0, -3000));
        await _pumpUntil(tester, () => false, rounds: 3);
        await tester.drag(find.byType(ListView).first, const Offset(0, 6000));
        await _pumpUntil(tester, () => false, rounds: 3);
        await tester.tap(_dest(tab));
        await _pumpUntil(tester, () => false, rounds: 6);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
