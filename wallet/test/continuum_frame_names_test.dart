// C-705 (frame time, 7 Dec 2026). The Linux money-flow leg measured the
// Continuum tab's build at 45-50 ms a frame (p99 build 64-77 ms in follow and
// receive), and every ledger read the build times added up to about 8 ms of
// it. The rest was the mining-dest line: ledger.miningDest, which the
// Continuum calls on every build, re-registered every name of every dest and
// of every reserve portal with the node client (the LAG-6 full recompute, a
// destProofOpen walk per dest), on the UI isolate, so the cost grew with
// every coin the wallet holds.
//
// The names the request guard refuses must still be the full set, at once,
// whatever path adds an own dest: a receive or a hash credit added the dest
// and registered nothing; only that per-frame recompute, in the app alone,
// caught up later.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_ctf.dart' show debugDestDerives;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_ristretto.dart' show debugPointCodecs;
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

void _sameNames(ShearPoolClient pool, ShearLedger ledger, String when) {
  final want = ledger.walletIdentifiersForTest();
  expect(pool.identifiersForTest.toSet(), want.ids.toSet(), reason: 'the refused names are the full set $when');
  expect(pool.publishedForTest, want.published.map((e) => e.toLowerCase()).toSet(),
      reason: 'the published names are the full set $when');
}

void main() {
  for (final (name, size, android) in [('phone', const Size(390, 844), true), ('desktop', const Size(1280, 800), false)]) {
    testWidgets('$name: a Continuum build registers no wallet names, and the mining dest still shows', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('shear-frame-names-');
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        await session.setPassword('correct-horse');
      });
      addTearDown(() async {
        await tester.runAsync(() => sessionSavesLanded(session));
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final id = session.identity!;
      final ledger = ShearLedger()..bindIdentity(id);
      ledger.noteLiveHeight(30);
      ledger.settleTo(30);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote({...sealedNoteOn(home, seedOf(id), 3 * kUnitsPerShe), 'height': 9, 'verified': true});
      ledger.scanToTip();
      await tester.pumpWidget(ShearWalletApp(
        session: session,
        ledger: ledger,
        biometrics: const NoBiometrics(),
        startUnlocked: true,
        skipPoolSync: true,
        hostAndroid: android,
      ));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final shown = tester.widget<SelectableText>(find.byKey(const Key('continuum-ssa1'), skipOffstage: false)).data;
      expect(shown, ledger.miningDest(id.address, paymentCode: id.paymentCode));
      expect(shown, isNotEmpty);

      var builds = 0;
      debugFollowStepSink = (step, micros, more) {
        if (step == 'gui.build.tab.Continuum') builds += 1;
      };
      addTearDown(() => debugFollowStepSink = null);
      final full0 = debugFullNamesRecomputes;
      final code0 = debugPaymentCodeFullDerives;
      final own0 = debugOwnPaymentCodeDerives;
      // What the follow loop does at every tick: the app state rebuilds.
      final app = tester.state(find.byType(ShearWalletApp));
      for (var i = 0; i < 10; i++) {
        (app as dynamic).setState(() {});
        await tester.pump();
      }
      expect(builds, greaterThanOrEqualTo(10), reason: 'the Continuum tab rebuilt at every tick');
      expect(debugFullNamesRecomputes - full0, 0, reason: 'no full name recompute in a Continuum build');
      // The Receive ID line: the full she1 is an ed25519 and a Ristretto255
      // derivation in Dart, in the part of the Continuum build no read probe
      // timed (about 30 of 39 ms on the Linux leg, 7 Dec). It is the
      // identity's, derived once, not once per frame.
      expect(debugPaymentCodeFullDerives - code0, 0, reason: 'no she1 derivation in a Continuum build');
      // The ledger's own full she1 (miningDest and every send ask for it):
      // an X25519 scan key from the view key, about 0.8 ms a read on the
      // pool bench, the same at every read. Derived once per key set.
      expect(debugOwnPaymentCodeDerives - own0, 0, reason: 'no own-she1 derivation in a Continuum build');
      expect(tester.widget<SelectableText>(find.byKey(const Key('receive-she1-full'), skipOffstage: false)).data,
          id.paymentCodeFull);
      expect(tester.widget<SelectableText>(find.byKey(const Key('continuum-ssa1'), skipOffstage: false)).data, shown);
      await tester.pumpWidget(const SizedBox());
    });
  }

  // C-705, Windows leg at c092a542 (7 Dec): in the receive flow the Continuum
  // tab took 27 ms a build, 24 of them in five ledger reads (Spendable,
  // Unconfirmed, unmined change, Anchoring, pending rows) of 3 to 6 ms each.
  // Each read asks moneyDests, which for every own dest re-derived the vault
  // dest of every own dest and every indexed dest (SHA-256 and bech32 in
  // Dart): the work grows with the square of the dests a payout wallet holds.
  // A dest's vault dest and indexed dests are fixed by the keys: derived once,
  // and every figure is still read afresh at each build (C-519).
  for (final (name, size, android) in [('phone', const Size(390, 844), true), ('desktop', const Size(1280, 800), false)]) {
    testWidgets('$name: a Continuum build re-derives no own dest, and Spendable is unchanged', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('shear-frame-dests-');
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        await session.setPassword('correct-horse');
      });
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final id = session.identity!;
      final ledger = ShearLedger()..bindIdentity(id);
      ledger.noteLiveHeight(30);
      ledger.settleTo(30);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote({...sealedNoteOn(home, seedOf(id), 3 * kUnitsPerShe), 'height': 9, 'verified': true});
      // A payout wallet: coins on many own dests.
      for (var i = 0; i < 12; i++) {
        final d = ledger.newDest(id.address, paymentCode: id.paymentCode);
        ledger.rememberNote({...sealedNoteOn(d, seedOf(id), kUnitsPerShe ~/ 10), 'height': 9 + i, 'verified': true});
      }
      ledger.scanToTip();
      final spendable0 = ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
      await tester.pumpWidget(ShearWalletApp(
        session: session,
        ledger: ledger,
        biometrics: const NoBiometrics(),
        startUnlocked: true,
        skipPoolSync: true,
        hostAndroid: android,
      ));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      var builds = 0;
      debugFollowStepSink = (step, micros, more) {
        if (step == 'gui.build.tab.Continuum') builds += 1;
      };
      addTearDown(() => debugFollowStepSink = null);
      final derives0 = debugDestDerives;
      final app = tester.state(find.byType(ShearWalletApp));
      for (var i = 0; i < 10; i++) {
        (app as dynamic).setState(() {});
        await tester.pump();
      }
      expect(builds, greaterThanOrEqualTo(10), reason: 'the Continuum tab rebuilt at every tick');
      expect(debugDestDerives - derives0, 0, reason: 'no own dest re-derived in a Continuum build');
      expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), spendable0,
          reason: 'Spendable is read afresh and unchanged (C-519)');
      await tester.pumpWidget(const SizedBox());
    });
  }

  // The Flow tab's build checked the To field with isUnpayableSsa1 twice a
  // build: a bech32 decode and a Ristretto point decode in Dart each time.
  // The Windows money-flow leg (7 Dec) timed the tab at 39-75 ms a build
  // while its ledger calls took microseconds; the To field held the payee's
  // ssa1 in the sync, send and receive flows. A dest's payability is a pure
  // function of its text: decoded once, not once per frame.
  for (final (name, size, android) in [('phone', const Size(390, 844), true), ('desktop', const Size(1280, 800), false)]) {
    testWidgets('$name: a Flow build decodes no Ristretto point for the To field, and its warning still shows', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('shear-frame-flow-');
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        await session.setPassword('correct-horse');
      });
      // As the other Flow-tab tests: the tab offers a receive dest, whose
      // durable write starts in the test's fake-async zone, so a real-time
      // wait for the session's saves never ends (this case hung 10 min).
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final id = session.identity!;
      final ledger = ShearLedger()..bindIdentity(id);
      ledger.noteLiveHeight(30);
      ledger.settleTo(30);
      await tester.pumpWidget(ShearWalletApp(
        session: session,
        ledger: ledger,
        biometrics: const NoBiometrics(),
        startUnlocked: true,
        skipPoolSync: true,
        hostAndroid: android,
      ));
      await tester.pump();
      await tester.tap(find.text('Flow'));
      await tester.pump();
      final to = find.widgetWithText(TextField, 'To (she1, ssa1, or shear1)');
      final app = tester.state(find.byType(ShearWalletApp));

      final payable = silentPay(createIdentity().paymentCodeFull)!.dest;
      final short = encodeDestAddress(Uint8List.fromList(List.filled(20, 7)));
      final badPoint = encodeDestAddress(Uint8List.fromList(List.filled(20, 3)), Uint8List.fromList(List.filled(32, 1)));
      for (final (text, warned) in [(payable, false), (short, true), (badPoint, true), (payable, false)]) {
        await tester.enterText(to, text);
        await tester.pump();
        var builds = 0;
        debugFollowStepSink = (step, micros, more) {
          if (step == 'gui.build.tab.Flow') builds += 1;
        };
        final codecs0 = debugPointCodecs;
        for (var i = 0; i < 10; i++) {
          (app as dynamic).setState(() {});
          await tester.pump();
        }
        debugFollowStepSink = null;
        expect(builds, greaterThanOrEqualTo(10), reason: 'the Flow tab rebuilt at every tick');
        expect(debugPointCodecs - codecs0, 0, reason: 'no Ristretto decode in a Flow build ($text)');
        expect(find.byKey(const Key('flow-short-ssa1'), skipOffstage: false), warned ? findsOneWidget : findsNothing,
            reason: 'the short-ssa1 warning for $text');
        expect(isUnpayableSsa1(text), warned);
      }
      debugFollowStepSink = null;
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('a receive and a hash credit put their own dest\'s names in the refused set at once, with no full recompute', () {
    final id = createIdentity();
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:9');
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    _sameNames(pool, ledger, 'after the bind');
    final full0 = debugFullNamesRecomputes;

    final paid = silentPay(id.paymentCodeFull)!;
    ledger.creditReceive(
      to: paid.dest,
      units: BigInt.from(kUnitsPerShe),
      ephPub: paid.ephPub,
      paymentCode: id.paymentCode,
    );
    _sameNames(pool, ledger, 'after a receive on a new own dest');

    final hashed = silentPay(id.paymentCodeFull)!;
    ledger.creditHash(hashed.dest);
    _sameNames(pool, ledger, 'after a hash credit on a new own dest');

    ledger.miningDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberDest(silentPay(id.paymentCodeFull)!.dest);
    _sameNames(pool, ledger, 'after the mining dest and a remembered dest');
    expect(debugFullNamesRecomputes - full0, 0, reason: 'one new dest adds its own names only (LAG-6)');
  });
}
