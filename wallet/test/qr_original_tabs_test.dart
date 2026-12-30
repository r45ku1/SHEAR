// The new-chain bar (Owner ruling C-1174, over C-1106 and C-1137 on Flux): six tabs in the order
// Continuum, Flow, Flux, Vortex, Shearview, Closure. Cypher is a section inside Flow. Flux is
// its own tab and holds everything of mining, Import mined shares included.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/miner_stats_tab.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr_private_codes_section.dart';
import 'package:shear_wallet/qr_shell.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_view_key_ui.dart';

const _pw = 'test-pass-1';

const _names = ['Continuum', 'Flow', 'Flux', 'Vortex', 'Shearview', 'Closure'];
const _symbols = ['∇·J = 0', 'J^μ', 'Φ', 'Ω^{μν}', 'S_{μν}', 'G_{μν}'];
const _tips = [
  'Spendable first, then Pending, then your payment code.',
  'Send and receive: pay a published payment code or an ssa1 dest.',
  'Mining: Claimable, Claim, mined shares, your claim tag, worker tag and miner stats.',
  'Contracts which are deployed into your wallet.',
  'Your own history, pending n/9 rows, and the Advanced / raw Tx detail.',
  'Settings: password, backup, restore, node connection, remote-node warning, link and sync.',
];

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

Future<void> _settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<ShearSession> _session(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('qr-tabs-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    await session.setPassword(_pw);
    await session.persist();
  });
  return session;
}

Future<void> _pumpOpen(WidgetTester tester, {required bool startUnlocked}) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final session = await _session(tester);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: startUnlocked,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => _Tip0(),
    qrHash: (_) => Uint8List(32),
    qrNowMs: () => BigInt.from(1),
  ));
}

Future<void> _waitForBar(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    if (tester.any(find.byType(NavigationBar))) return;
  }
}

Finder _dest(int i) => find.descendant(
      of: find.byType(NavigationBar),
      matching: find.byType(NavigationDestination),
    ).at(i);

void main() {
  testWidgets('the new-chain bar is six tabs: Flux is its own tab, between Flow and Vortex, and holds the share import', (tester) async {
    await _pumpOpen(tester, startUnlocked: true);
    await _waitForBar(tester);
    expect(find.byType(QrShell), findsNothing, reason: 'the stripped shell is not the wallet');
    expect(find.byType(NavigationBar), findsOneWidget);
    final dests = find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination));
    expect(dests, findsNWidgets(6));
    final labels = tester.widgetList<NavigationDestination>(dests).map((d) => d.label).toList();
    expect(labels, _names, reason: 'Continuum, Flow, Flux, Vortex, Shearview, Closure');
    expect(labels.contains('Cypher'), isFalse);
    for (var i = 0; i < _names.length; i++) {
      expect(find.descendant(of: _dest(i), matching: find.text(_symbols[i])), findsOneWidget, reason: _names[i]);
    }
    expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('|ψ⟩')), findsNothing);
    final messages = tester.widgetList<Tooltip>(find.descendant(of: find.byType(NavigationBar), matching: find.byType(Tooltip))).map((t) => t.message).toList();
    expect([for (final m in messages) if (_tips.contains(m)) m], _tips);
    expect(find.byKey(const Key('qr-corner')), findsOneWidget);

    expect(find.byKey(const Key('qr-spendable')), findsOneWidget, reason: 'Continuum shows Spendable first');
    expect(find.byKey(const Key('qr-claimable')), findsNothing, reason: 'Claimable stays off Continuum');
    expect(find.text('Claimable'), findsNothing, reason: 'Continuum does not name Claimable');
    expect(
      find.byKey(const Key('qr-pay-code-qr')).evaluate().isNotEmpty || find.byKey(const Key('qr-pay-code')).evaluate().isNotEmpty || find.byKey(const Key('qr-receive-loading')).evaluate().isNotEmpty,
      isTrue,
      reason: 'Continuum ends with the payment code',
    );

    await tester.tap(_dest(1));
    await _settle(tester);
    expect(find.text('Send & Receive  J^μ'), findsOneWidget);
    expect(find.text('Cypher  |ψ⟩'), findsOneWidget);
    expect(find.byType(QrPrivateCodesSection), findsOneWidget, reason: 'Cypher holds the private codes');
    // Nothing of mining is left in Flow.
    expect(find.text('Flux  Φ', skipOffstage: false), findsNothing);
    expect(find.byType(QrMinerStats, skipOffstage: false), findsNothing);
    expect(find.byKey(const Key('qr-claimable-flux'), skipOffstage: false), findsNothing);
    expect(find.text('Claimable', skipOffstage: false), findsNothing);
    expect(find.byKey(const Key('qr-claim-tag-text'), skipOffstage: false), findsNothing);
    expect(find.byKey(const Key('qr-worker-tag-new'), skipOffstage: false), findsNothing);
    // The send is the new chain's own (order C-1141): a she1 pay code, an amount, a Send button;
    // none of the old chain's send controls.
    expect(find.byKey(const Key('qr-send-panel'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(const Key('flow-to'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(const Key('flow-amount'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(const Key('flow-send'), skipOffstage: false), findsOneWidget);
    for (final old in ['flow-new-dest', 'flow-receive-dest', 'flow-consolidate', 'flow-levy']) {
      expect(find.byKey(Key(old), skipOffstage: false), findsNothing, reason: old);
    }

    // Flux: Claimable, Claim, Import mined shares, the claim tag, the worker tag, miner stats,
    // in that order down the page.
    await tester.tap(_dest(2));
    await _settle(tester);
    expect(find.text('Flux  Φ'), findsOneWidget);
    expect(find.text('Send & Receive  J^μ'), findsNothing);
    expect(find.byType(QrPrivateCodesSection), findsNothing, reason: 'Cypher stays in Flow');
    expect(find.text('Claimable'), findsOneWidget);
    expect(find.byKey(const Key('qr-claimable-flux')), findsOneWidget, reason: 'Claimable is in Flux');
    // The new chain's own stats panel (C-1159): the old chain's signed session tab is not shown.
    expect(find.byType(QrMinerStats, skipOffstage: false), findsOneWidget, reason: 'Flux holds miner stats');
    expect(find.byType(MinerStatsTab, skipOffstage: false), findsNothing);
    double top(String key) => tester.getTopLeft(find.byKey(Key(key), skipOffstage: false)).dy;
    final order = ['qr-claimable-flux', 'qr-flux-claim', 'qr-import-shares', 'qr-claim-tag-text', 'qr-worker-tag-new'];
    for (final key in order) {
      expect(find.byKey(Key(key), skipOffstage: false), findsOneWidget, reason: key);
    }
    for (var i = 1; i < order.length; i++) {
      expect(top(order[i]), greaterThan(top(order[i - 1])), reason: '${order[i]} is below ${order[i - 1]}');
    }
    expect(tester.getTopLeft(find.byType(QrMinerStats, skipOffstage: false)).dy, greaterThan(top('qr-worker-tag-new')));
    expect(find.text('Import mined shares', skipOffstage: false), findsOneWidget);

    await tester.tap(_dest(3));
    await _settle(tester);
    expect(find.text('Vortex  Ω^{μν}'), findsOneWidget);
    expect(find.text('The Reserve'), findsWidgets);

    await tester.tap(_dest(4));
    await _settle(tester);
    expect(find.byKey(const Key('shearview-mode-raw'), skipOffstage: false), findsOneWidget);

    await tester.tap(_dest(5));
    await _settle(tester);
    expect(find.text('Closure  G_{μν}'), findsOneWidget);
    expect(find.byType(QrPrivateCodesSection), findsNothing, reason: 'private codes stay on Flow');
    expect(find.byType(QrMinerStats, skipOffstage: false), findsNothing, reason: 'miner stats stay on Flux');
    await tester.ensureVisible(find.byKey(const Key('settings-biometrics'), skipOffstage: false));
    expect(find.byKey(const Key('settings-biometrics'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(const Key('qr-import-shares'), skipOffstage: false), findsNothing, reason: 'the share import is in Flux, not in Closure');
    expect(find.text('Import mined shares', skipOffstage: false), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('qr-node-choice'), skipOffstage: false));
    expect(find.byKey(const Key('qr-node-choice'), skipOffstage: false), findsOneWidget);
    expect(find.text('Shear 11.3.3 (build 103)', skipOffstage: false), findsOneWidget);
    // Owner ruling C-1245: on the new chain the wallet follows the public Sentinels from first
    // launch by design, so the old chain's two lines, which say no node is asked until a yes,
    // are not shown there.
    expect(find.byKey(const Key('settings-public-node'), skipOffstage: false), findsNothing);
    expect(find.byKey(const Key('closure-remote-consent'), skipOffstage: false), findsNothing);
    expect(find.textContaining('Remote-node warning', skipOffstage: false), findsNothing);
    // Nor what only the old chain's wallet has: its resend at a higher levy, its second reading of the chain, and
    // its view key, which sees nothing of the new chain.
    final offered = [
      for (final key in ['rbf-every-send', 'chain-reread', 'view-key-import-open'])
        if (tester.any(find.byKey(Key(key), skipOffstage: false))) key,
      if (tester.any(find.byType(ViewKeyExportPanel, skipOffstage: false))) 'the view key export',
    ];
    expect(offered, isEmpty, reason: 'each does nothing on the new chain');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('submitting the focused lock password opens the wallet', (tester) async {
    await _pumpOpen(tester, startUnlocked: false);
    await _settle(tester, 12);
    expect(find.byKey(const Key('lock-password')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('lock-password')), _pw);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    Object? blown;
    var opened = false;
    for (var i = 0; i < 400 && !opened; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      blown = tester.takeException();
      if (blown != null) break;
      opened = tester.any(find.byType(NavigationBar));
    }
    expect(blown, isNull, reason: 'leaving the lock gate while the password field is focused');
    expect(opened, isTrue);
    final labels = tester.widgetList<NavigationDestination>(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination))).map((d) => d.label).toList();
    expect(labels, _names);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
