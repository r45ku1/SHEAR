import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

/// A throw from the Flow send must clear the latch. The next tap can send.
/// The Sign screen is what reaches the post. Reject is not this test.
void main() {
  testWidgets('a thrown Flow send clears the latch and can be tapped again', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dir = Directory.systemTemp.createTempSync('flow-latch-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    final ident = session.identity!;
    final pool = _QuietPool();
    addTearDown(pool.close);
    final ledger = _ThrowFundLedger(pool: pool)..bindIdentity(ident);
    ledger.viewSecret = ident.viewKey;
    // A real sealed 2 SHE note on a receive dest, mined 9 deep: the send
    // reaches funding, which throws. A bare round credit is never Spendable.
    final seed = seedOf(ident);
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(ident.address, paymentCode: ident.paymentCode);
    // anchor-ready depth (admit_v3 readyHeight; C-013): at 8 (a quantum boundary) 9 confirmations is ready.
    final note = sealedNoteOn(from, seed, 2 * kUnitsPerShe, height: 8);
    ledger.rememberNote(note);
    pool.addLive(note, 8);
    ledger.noteLiveHeight(8 + ShearLedger.spendableConfirmations);
    ledger.settleTo(8 + ShearLedger.spendableConfirmations);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(ident.address, paymentCode: ident.paymentCode);
    expect(
      ledger.spendableOwnedNanos(ident.address, paymentCode: ident.paymentCode),
      BigInt.from(2 * kUnitsPerShe),
    );
    final bobId = createIdentity();
    final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(bobId.address, paymentCode: bobId.paymentCode);

    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Flow'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'To (she1, ssa1, or shear1)'), bob);
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.2');
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.pump();
    await _untilFound(tester, find.byKey(const Key('reserve-unprivate-accept')));
    await tester.tap(find.byKey(const Key('reserve-unprivate-accept')));
    await tester.pump();
    await _passSendSign(tester);

    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    final deadline = DateTime.now().add(const Duration(seconds: 40));
    while (state.debugFlowSending && DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
    }
    expect(tester.takeException(), isNull);
    expect(state.debugFlowSending, isFalse);
    expect(tester.widget<FilledButton>(find.byKey(const Key('flow-send'))).onPressed, isNotNull);
    expect(find.byKey(const Key('flow-send-advisory')), findsOneWidget);
    expect(find.text(kErrSendGeneric), findsOneWidget);

    // The Sign route is still sliding off until the animation clock moves.
    await _untilHit(tester, find.byKey(const Key('flow-send')));
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.pump();
    await _passSendSign(tester);
    final again = DateTime.now().add(const Duration(seconds: 40));
    while (state.debugFlowSending && DateTime.now().isBefore(again)) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
    }
    expect(state.debugFlowSending, isFalse);
    expect(tester.takeException(), isNull);
    expect(ledger.throws, greaterThanOrEqualTo(2));
  });
}

Future<void> _untilFound(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }
}

/// The box is off, so each send asks, then Sign is what posts.
/// A dialog route stays in the overlay until its animation clock finishes.
/// The page can be built under that barrier. Tap only once the button is the hit.
Future<void> _passSendSign(WidgetTester tester) async {
  await _untilFound(tester, find.byKey(const Key('rbf-send-prompt')));
  expect(find.byKey(const Key('rbf-send-prompt')), findsOneWidget);
  await tester.tap(find.byKey(const Key('rbf-send-no')));
  await tester.pump();
  await _untilFound(tester, find.byKey(const Key('send-sign')));
  expect(find.byKey(const Key('send-sign')), findsOneWidget);
  final sign = find.byKey(const Key('send-sign-sign'));
  await _untilHit(tester, sign);
  await tester.tap(sign);
  await tester.pump();
}

/// Route transitions move the button. Tap only once its center is on screen and hit.
Future<void> _untilHit(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  String last = 'absent';
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    if (finder.evaluate().isEmpty) {
      last = 'absent';
      continue;
    }
    final box = tester.renderObject<RenderBox>(finder);
    if (!box.attached || !box.hasSize || box.size.isEmpty) {
      last = 'unlaid';
      continue;
    }
    final global = box.localToGlobal(box.size.center(Offset.zero));
    final view = tester.view.physicalSize / tester.view.devicePixelRatio;
    if (global.dx < 0 || global.dy < 0 || global.dx >= view.width || global.dy >= view.height) {
      last = 'off $global';
      continue;
    }
    final hit = HitTestResult();
    tester.binding.hitTest(hit, global);
    if (hit.path.any((HitTestEntry entry) => identical(entry.target, box))) return;
    final kinds = hit.path.take(4).map((HitTestEntry entry) => entry.target.runtimeType).join(', ');
    last = 'covered $global via $kinds';
  }
  fail('not hittable ($last)');
}

class _ThrowFundLedger extends ShearLedger {
  _ThrowFundLedger({super.pool});

  int throws = 0;

  @override
  BigInt? fundFromPaintedContinuumNanos(String restFrame, {String? paymentCode, required BigInt needNanos}) {
    throws += 1;
    throw StateError('fund_threw');
  }
}

class _QuietPool extends SealedNotePool {
  @override
  Future<Map<String, dynamic>> mempoolPressure() async => {'depth': 0};
}
