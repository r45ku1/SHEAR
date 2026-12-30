// A press, and the app goes to the background at once: a phone that is locked, a window that is minimised. From then on
// nothing is drawn. The save of the press goes on to its end all the same, and the file holds what was pressed.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'qr_pickup_fakes.dart';

const _pw = 'test-pass-1';

Uint8List get _seed => Uint8List.fromList(List<int>.filled(32, 7));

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
  for (final android in [true, false]) {
    testWidgets('${android ? 'phone' : 'desktop'}: hidden right after the press, with no frame drawn any more, the press is in the file', (tester) async {
      final box = PickupBox('00000000000000e1');
      final session = await _pumpOpen(
        tester,
        hostAndroid: android,
        prepare: (s) {
          s.fluxWorkerTag = 'rig-01';
          s.poolAddress = 'https://pool.example';
          s.remoteWarningAck = true;
          s.fluxPoolAck = true;
        },
        pickupFetch: box.fetch,
      );
      await _waitFor(tester, find.byType(NavigationBar));
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(2));
      await tester.pump();
      final flux = find.byKey(const Key('qr-flux-mined'));
      await _waitFor(tester, flux);
      await tester.ensureVisible(flux);
      await tester.pump();
      Future<bool> inFile() async => (await tester.runAsync(() async {
            final again = ShearSession(store: session.store);
            await again.loadOrCreate();
            await again.unlock(_pw);
            return again.fluxMined;
          }))!;
      expect(await inFile(), isFalse, reason: 'control');

      final binding = tester.binding;
      addTearDown(() {
        for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
          binding.handleAppLifecycleStateChanged(s);
        }
      });
      await tester.tap(find.descendant(of: flux, matching: find.byType(Switch)));
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      expect(binding.framesEnabled, isFalse);
      var frames = 0;
      binding.addPersistentFrameCallback((_) => frames += 1);
      var kept = false;
      final sw = Stopwatch()..start();
      for (var i = 0; i < 100 && !kept; i++) {
        await binding.delayed(const Duration(milliseconds: 50)); // time goes on, nothing is drawn
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        kept = await inFile();
      }
      // ignore: avoid_print
      print('SAY in the file after ${sw.elapsedMilliseconds} ms, frames drawn: $frames');
      expect(session.fluxMined, isTrue, reason: 'the press was taken');
      expect(kept, isTrue);
      expect(frames, 0);
    });
  }
}
