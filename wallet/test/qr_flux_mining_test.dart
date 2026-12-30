// C-1110: the claim tag has a Copy control, and a restore reads the mined tick.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_claim_tag_text.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_share_pickup_flux.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'qr_pickup_fakes.dart';

const _pw = 'test-pass-1';

Uint8List get _seed => Uint8List.fromList(List<int>.filled(32, 7));

String get _tag => qrEncodeClaimTag(qrClaimKeyTag(qrClaimKeySecret(QrWalletKeys.fromSeed(_seed).sk)));

class _Tip0 implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async {
    final pin = qrPinnedGenesis['testnet'];
    return QrWalletStatus(0, 64, pin == null ? BigInt.zero : pin.timeMs);
  }

  @override
  Future<List<Uint8List>> headers(int from) async => [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];

  @override
  void close([String reason = 'done']) {}
}

Future<ShearSession> _pumpOpen(
  WidgetTester tester, {
  void Function(ShearSession s)? prepare,
  Future<QrMinerStatsAnswer> Function(Uri uri)? pickupFetch,
  bool hostAndroid = true,
  bool startUnlocked = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final dir = Directory.systemTemp.createTempSync('qr-flux-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(_seed);
    session.qrNodes = const ['devnode.example:30604'];
    prepare?.call(session);
    await session.setPassword(_pw);
    await session.persist();
  });
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: startUnlocked,
    skipPoolSync: true,
    hostAndroid: hostAndroid,
    newChain: true,
    qrConnect: (_) async => _Tip0(),
    qrHash: (_) => Uint8List(32),
    qrNowMs: () => BigInt.from(1),
    // Never the network: the pool's stats row is answered here.
    qrMinerStatsFetch: (_) async => const QrMinerStatsAnswer(404, {'ok': false, 'reason': 'unknown_miner'}),
    qrPickupFetch: pickupFetch ?? (_) async => const QrMinerStatsAnswer(503, null),
  ));
  return session;
}

Future<void> _waitFor(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    if (tester.any(target)) return;
  }
}

void main() {
  testWidgets('Flux copies the whole claim tag and hides Claim when nothing is claimable', (tester) async {
    await _pumpOpen(tester);
    await _waitFor(tester, find.byType(NavigationBar));
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(2));
    await tester.pump();
    await _waitFor(tester, find.byKey(const Key('qr-claim-tag-text')));
    expect(find.byKey(const Key('qr-claimable-flux')), findsOneWidget);
    expect(find.byKey(const Key('qr-claim')), findsNothing, reason: 'Claim stays off while Claimable is zero');
    final shown = tester.widget<SelectableText>(find.byKey(const Key('qr-claim-tag-text'))).data;
    expect(shown, _tag, reason: 'the screen holds the whole public claim tag');
    expect(find.byKey(const Key('qr-claim-tag-copy')), findsOneWidget);
    // Clipboard.setData never completes unless the test messenger answers it,
    // and then the tap never returns. Same answer as the she1 Copy test.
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
    final copy = find.byKey(const Key('qr-claim-tag-copy'));
    final scrollables = find.ancestor(of: copy, matching: find.byType(Scrollable)).evaluate().toList();
    expect(scrollables, isNotEmpty, reason: 'the claim tag sits in the Flow list');
    await tester.scrollUntilVisible(copy, 400, scrollable: find.byWidget(scrollables.first.widget));
    await tester.tap(copy);
    await tester.pump();
    expect(copied, _tag, reason: 'Copy puts the whole tag on the clipboard');
    expect(find.text('Copied'), findsWidgets);
  }, timeout: const Timeout(Duration(seconds: 90)));

  // Owner ruling C-1174: the miner leaves each share at the pool sealed to the wallet's pickup
  // key, and the open wallet picks it up by itself. No file is touched and no tab need be open.
  testWidgets('a share the miner left at the pool is picked up by the open wallet and saved, with no file touched', (tester) async {
    final keys = QrWalletKeys.fromSeed(_seed);
    final box = PickupBox('00000000000000e0');
    late PickupMiner miner;
    await tester.runAsync(() async {
      miner = PickupMiner(qrClaimKeyTag(qrClaimKeySecret(keys.sk)), qrPickupKeys(_seed), 1);
      await box.take(miner, 1);
    });
    final session = await _pumpOpen(
      tester,
      prepare: (s) {
        s.fluxWorkerTag = 'rig-01';
        s.poolAddress = 'https://pool.example';
        s.remoteWarningAck = true;
        s.fluxPoolAck = true;
        s.fluxMined = true;
      },
      pickupFetch: box.fetch,
    );
    await _waitFor(tester, find.byType(NavigationBar));
    // Still on the first tab: the wallet has asked for its own worker tag and nothing else.
    for (var i = 0; i < 80 && session.fluxPickup == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(session.fluxPickup, {'name': 'https://pool.example|rig-01', 'box': '00000000000000e0', 'next': 1}, reason: 'where the wallet stands in its box is kept');
    expect(box.asked.first.toString(), 'https://pool.example/api/miner/rig-01/receipts?after=0');
    expect(jsonEncode(session.qrState), contains(qrHexOf(miner.secrets.single)), reason: 'the share is in the saved wallet state');
    // And it is kept across a restart of the app: the wallet file holds the cursor.
    // (The save is in flight when the cursor is first seen: read the file until it holds it.)
    Map<String, dynamic>? kept;
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && kept == null; i++) {
        final again = ShearSession(store: session.store);
        await again.loadOrCreate();
        await again.unlock(_pw);
        kept = again.fluxPickup;
        if (kept == null) await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    expect(kept, session.fluxPickup);

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(2));
    await tester.pump();
    await _waitFor(tester, find.byKey(const Key('qr-pickup-note')));
    expect(tester.widget<Text>(find.byKey(const Key('qr-pickup-note'))).data, 'Picked up 1 share from the pool.');
    expect(find.byKey(const Key('qr-pickup-key-copy')), findsOneWidget);
    expect(find.byKey(const Key('qr-pickup-key-save')), findsOneWidget);
    // The pickup key sits with the claim tag and the worker tag, above My miner stats.
    final y = (String key) => tester.getTopLeft(find.byKey(Key(key))).dy;
    expect(y('qr-claim-tag-text') < y('qr-pickup-key-copy'), isTrue);
    expect(y('qr-pickup-key-copy') < y('qr-worker-tag'), isTrue);
    // Closing the wallet ends the pickup: nothing is left running.
    await tester.pumpWidget(const SizedBox());
    final asked = box.asked.length;
    await tester.pump(const Duration(minutes: 5));
    expect(box.asked.length, asked);
  }, timeout: const Timeout(Duration(seconds: 90)), skip: Platform.environment['SHEAR_QR_WALLET_LIB'] == null);

  // Owner ruling C-1205: "Has this wallet mined?" is asked on the first screen and kept as a
  // switch in Flux and Closure. Until the user says yes no pool is asked for shares; with the
  // yes the open wallet picks them up by itself. The same on the phone and on the desktop.
  for (final android in [true, false]) {
    final where = android ? 'Android' : 'desktop';

    testWidgets('$where: until the user says the wallet mined no pool is asked for shares; the Flux switch turns it on and off', (tester) async {
      final keys = QrWalletKeys.fromSeed(_seed);
      final box = PickupBox('00000000000000e1');
      await tester.runAsync(() async {
        await box.take(PickupMiner(qrClaimKeyTag(qrClaimKeySecret(keys.sk)), qrPickupKeys(_seed), 1), 1);
      });
      final session = await _pumpOpen(
        tester,
        hostAndroid: android,
        prepare: (s) {
          // All a pickup needs but the yes: a worker tag, a pool, the remote-node warning accepted.
          s.fluxWorkerTag = 'rig-01';
          s.poolAddress = 'https://pool.example';
          s.remoteWarningAck = true;
        },
        pickupFetch: box.fetch,
      );
      await _waitFor(tester, find.byType(NavigationBar));
      expect(session.fluxMined, isFalse, reason: 'no by default');
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(box.asked, isEmpty, reason: 'the pool was asked for shares without the yes');
      expect(session.fluxPickup, isNull);

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(2));
      await tester.pump();
      final flux = find.byKey(const Key('qr-flux-mined'));
      await _waitFor(tester, flux);
      expect(tester.widget<SwitchListTile>(flux).value, isFalse);
      expect(find.descendant(of: flux, matching: find.text(kQrMinedPrompt)), findsOneWidget);
      expect(find.byKey(const Key('qr-flux-mined-on')), findsNothing);
      await tester.ensureVisible(flux);
      await tester.pump();
      await tester.tap(find.descendant(of: flux, matching: find.byType(Switch)));
      // The yes to a public node (given above) is not a yes to a pool: the pool's own question
      // comes first, and says what a pool sees. A no leaves the switch off and asks nothing.
      await _waitFor(tester, find.byKey(const Key('flux-pool-consent')));
      expect(find.text(kPoolConsentWarning), findsOneWidget);
      await tester.tap(find.byKey(const Key('flux-pool-consent-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.fluxMined, isFalse);
      expect(session.fluxPoolAck, isFalse);
      expect(box.asked, isEmpty);
      await tester.tap(find.descendant(of: flux, matching: find.byType(Switch)));
      await _waitFor(tester, find.byKey(const Key('flux-pool-consent')));
      await tester.tap(find.byKey(const Key('flux-pool-consent-accept')));
      await tester.pump();
      expect(session.fluxPoolAck, isTrue);
      for (var i = 0; i < 80 && session.fluxPickup == null; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(session.fluxMined, isTrue);
      expect(box.asked, isNotEmpty, reason: 'with the yes the wallet picks its shares up by itself');
      expect(session.fluxPickup?['next'], 1);
      expect(find.byKey(const Key('qr-flux-mined-on')), findsOneWidget);
      // The answer is kept in the wallet file.
      bool? kept;
      for (var i = 0; i < 100 && kept != true; i++) {
        await tester.pump(const Duration(milliseconds: 50)); // the save goes on in the window's own time
        await tester.runAsync(() async {
          final again = ShearSession(store: session.store);
          await again.loadOrCreate();
          await again.unlock(_pw);
          kept = again.fluxMined;
          if (kept != true) await Future<void>.delayed(const Duration(milliseconds: 50));
        });
      }
      expect(kept, isTrue);

      // Off again: the pool is asked no more.
      await tester.tap(find.descendant(of: flux, matching: find.byType(Switch)));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      expect(session.fluxMined, isFalse);
      final asked = box.asked.length;
      await tester.pump(const Duration(minutes: 5));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      expect(box.asked.length, asked);
      await tester.pumpWidget(const SizedBox());
    }, timeout: const Timeout(Duration(seconds: 120)), skip: Platform.environment['SHEAR_QR_WALLET_LIB'] == null);

    // Owner ruling C-1243: a backup carries the mined answer and not the yes to a pool. The
    // restored device asks once, when the wallet opens: a yes starts the pickup, a no turns the
    // switch off, so the switch never says the wallet asks a pool while it does not.
    for (final yes in [true, false]) {
      testWidgets('$where: a wallet that mined and has no yes to a pool on this device is asked once on open (${yes ? 'yes' : 'no'})', (tester) async {
        final keys = QrWalletKeys.fromSeed(_seed);
        final box = PickupBox('00000000000000e3');
        await tester.runAsync(() async {
          await box.take(PickupMiner(qrClaimKeyTag(qrClaimKeySecret(keys.sk)), qrPickupKeys(_seed), 1), 1);
        });
        final session = await _pumpOpen(
          tester,
          hostAndroid: android,
          prepare: (s) {
            s.fluxWorkerTag = 'rig-01';
            s.poolAddress = 'https://pool.example';
            s.remoteWarningAck = true;
            s.fluxMined = true;
          },
          pickupFetch: box.fetch,
        );
        await _waitFor(tester, find.byKey(const Key('flux-pool-consent')));
        expect(find.text(kPoolConsentWarning), findsOneWidget);
        expect(box.asked, isEmpty, reason: 'nothing is asked before the yes');
        await tester.tap(find.byKey(Key(yes ? 'flux-pool-consent-accept' : 'flux-pool-consent-cancel')));
        await tester.pump();
        for (var i = 0; i < 80 && (yes ? session.fluxPickup == null : i < 20); i++) {
          await tester.pump(const Duration(milliseconds: 50));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        }
        expect(find.byKey(const Key('flux-pool-consent')), findsNothing, reason: 'asked once');
        expect(session.fluxPoolAck, yes);
        expect(session.fluxMined, yes, reason: 'a no turns the switch off');
        if (yes) {
          expect(box.asked, isNotEmpty);
          expect(session.fluxPickup?['next'], 1);
        } else {
          expect(box.asked, isEmpty);
        }
      }, timeout: const Timeout(Duration(seconds: 90)), skip: Platform.environment['SHEAR_QR_WALLET_LIB'] == null);
    }

    testWidgets('$where: a yes to "Has this wallet mined?" on the first screen turns the pickup on by itself', (tester) async {
      final keys = QrWalletKeys.fromSeed(_seed);
      final box = PickupBox('00000000000000e2');
      await tester.runAsync(() async {
        await box.take(PickupMiner(qrClaimKeyTag(qrClaimKeySecret(keys.sk)), qrPickupKeys(_seed), 1), 1);
      });
      final session = await _pumpOpen(
        tester,
        hostAndroid: android,
        startUnlocked: false,
        prepare: (s) {
          s.fluxWorkerTag = 'rig-01';
          s.poolAddress = 'https://pool.example';
          s.remoteWarningAck = true;
          s.fluxPoolAck = true;
        },
        pickupFetch: box.fetch,
      );
      final tick = find.byKey(const Key('restore-has-mined'));
      await _waitFor(tester, tick);
      expect(find.descendant(of: tick, matching: find.text('Has this wallet mined?')), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(tick).value, isFalse, reason: 'not ticked unless the user ticks it');
      await tester.ensureVisible(tick);
      await tester.tap(find.descendant(of: tick, matching: find.byType(Checkbox)));
      await tester.pump();
      await tester.enterText(find.byKey(const Key('lock-password')), _pw);
      await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
      await _waitFor(tester, find.byType(NavigationBar));
      for (var i = 0; i < 80 && session.fluxPickup == null; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(session.fluxMined, isTrue);
      expect(box.asked, isNotEmpty);
      expect(session.fluxPickup?['next'], 1);
      await tester.pumpWidget(const SizedBox());
    }, timeout: const Timeout(Duration(seconds: 120)), skip: Platform.environment['SHEAR_QR_WALLET_LIB'] == null);
  }
}
