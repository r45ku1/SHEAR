// Owner ruling C-1175 (19 Dec 2026): "Wallet should stay synced in the background, even when a
// user minimises it; the only time it should stop keeping up with the tip is when the user fully
// closes the wallet." This replaces the card of 24 Nov 2026, under which a phone stopped its
// follow in the background.
//
// - No lifecycle state stops, pauses or closes anything, on a desktop or on a phone.
// - Coming back to the front reads the chain at once (a system may have held the network back).
// - On Android the open wallet holds a foreground service of its own (plain Android, no added
//   dependency), so the system does not freeze the wallet while it is minimised. The service
//   ends with the wallet: when the app is closed, or its task is swiped away.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/follow_keeper.dart';
import 'package:shear_wallet/main.dart' show lifecycleReadsAtOnce;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String handlerOf(String src) {
    final at = src.indexOf('void didChangeAppLifecycleState(AppLifecycleState state) {');
    expect(at, greaterThan(0));
    return src.substring(at, src.indexOf('\n  }\n', at));
  }

  test('only coming back to the front does anything: it reads the chain at once', () {
    for (final state in AppLifecycleState.values) {
      expect(lifecycleReadsAtOnce(state), state == AppLifecycleState.resumed, reason: '$state');
    }
  });

  test('the lifecycle handler stops, pauses and closes nothing, on any platform', () {
    final src = File('lib/main.dart').readAsStringSync();
    final handler = handlerOf(src);
    // Back at the front from away (hidden or paused) only: a desktop window's focus alone does
    // not hang up the node link (round 1, CA P2-1); lifecycleStep is checked in
    // qr_coin_control_r1_api_test.dart.
    expect(handler, contains('final step = lifecycleStep(_wasAway, state);'));
    expect(handler, contains('if (!step.resume) return;'));
    for (final stop in ['.close()', '.cancel()', '.stop()', '.dispose()', '.release()', '= null', 'Paused', '_hostAndroid', 'Platform.']) {
      expect(handler.contains(stop), isFalse, reason: 'the handler has no "$stop"');
    }
    expect(handler, contains('unawaited(_qr?.controller.resume());'), reason: 'back in front: the follow resumes at once, nodes asked again (P4)');
    // The old rule and its flag are gone from the wallet, not only from the handler.
    expect(src.contains('lifecycleStopsFollow'), isFalse);
    expect(src.contains('_accrualPaused'), isFalse);
  });

  test('the wallet holds the keeper from the moment its follow starts until the app is closed', () {
    final src = File('lib/main.dart').readAsStringSync();
    final start = src.indexOf('w.controller.start();');
    expect(start, greaterThan(0));
    expect(src.substring(start, start + 200), contains('unawaited(_followKeeper.hold());'));
    // The app's own dispose: the one that lets go of the open wallet.
    final letGo = src.indexOf('    _qr?.controller.removeListener(_onQrWallet);\n    _qr?.controller.dispose();');
    expect(letGo, greaterThan(0));
    final dispose = src.lastIndexOf('  void dispose() {\n', letGo);
    expect(dispose, greaterThan(0));
    expect(src.substring(dispose, letGo).split('\n').length, lessThan(6), reason: 'the same function');
    expect(src.substring(dispose, src.indexOf('super.dispose();', dispose)), contains('unawaited(_followKeeper.release());'));
    expect('_followKeeper.release()'.allMatches(src).length, 1, reason: 'released when the app is closed, and nowhere else');
    expect(src, contains('late final FollowKeeper _followKeeper = FollowKeeper(phone: _hostAndroid);'));
  });

  group('the keeper', () {
    final calls = <String>[];
    void serve(Future<Object?> Function(MethodCall call)? handler) =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(FollowKeeper.channel, handler);
    setUp(() {
      calls.clear();
      serve((call) async {
        calls.add(call.method);
        return null;
      });
    });
    tearDown(() => serve(null));

    test('on a phone it asks the system to keep the wallet running, once, and lets go once', () async {
      final k = FollowKeeper(phone: true);
      expect(k.held, isFalse);
      await k.hold();
      expect(k.held, isTrue);
      await k.hold();
      expect(calls, ['hold']);
      await k.release();
      expect(k.held, isFalse);
      await k.release();
      expect(calls, ['hold', 'release']);
      // And it can be held again (the wallet opened anew).
      await k.hold();
      expect(calls, ['hold', 'release', 'hold']);
    });

    test('on a desktop it asks nothing: a desktop wallet keeps running by itself', () async {
      final k = FollowKeeper(phone: false);
      await k.hold();
      await k.release();
      expect(calls, isEmpty);
      expect(k.held, isFalse);
    });

    test('a system that does not answer or refuses does not stop the wallet; it is just not held', () async {
      serve(null); // no such channel (a phone shell under test, another system)
      final none = FollowKeeper(phone: true);
      await none.hold();
      expect(none.held, isFalse);
      await none.release();

      serve((call) async => throw PlatformException(code: 'refused'));
      final refused = FollowKeeper(phone: true);
      await refused.hold();
      expect(refused.held, isFalse);
      // It asks again the next time, since it is not held.
      serve((call) async {
        calls.add(call.method);
        return null;
      });
      await refused.hold();
      expect(refused.held, isTrue);
      expect(calls, ['hold']);
    });
  });

  group('Android', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    const dir = 'android/app/src/main/kotlin/com/shear/shear_wallet';

    test('the manifest declares the wallet\'s own foreground service, closed to other apps, ending with the task', () {
      final m = RegExp(r'<service\b[^>]*>').allMatches(manifest).map((x) => x.group(0)!).toList();
      expect(m.length, 1, reason: 'one service');
      final s = m.single;
      expect(s, contains('android:name=".FollowService"'));
      expect(s, contains('android:exported="false"'));
      expect(s, contains('android:stopWithTask="true"'));
      expect(s, contains('android:foregroundServiceType="specialUse"'));
      expect(manifest, contains('android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"'));
      for (final p in ['FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_SPECIAL_USE', 'POST_NOTIFICATIONS']) {
        expect(manifest, contains('<uses-permission android:name="android.permission.$p"/>'), reason: p);
      }
      // Nothing that starts the wallet by itself or keeps the phone awake.
      for (final p in ['RECEIVE_BOOT_COMPLETED', 'WAKE_LOCK', 'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS', 'SYSTEM_ALERT_WINDOW']) {
        expect(manifest.contains(p), isFalse, reason: p);
      }
      expect(manifest.contains('<receiver'), isFalse);
    });

    test('the service is plain Android, shows a notice with no figure in it, and is not started again by the system', () {
      final service = File('$dir/FollowService.kt').readAsStringSync();
      final imports = RegExp(r'^import (\S+)', multiLine: true).allMatches(service).map((x) => x.group(1)!).toList();
      expect(imports, isNotEmpty);
      for (final i in imports) {
        expect(i.startsWith('android.'), isTrue, reason: '$i: the Android platform only');
      }
      expect(service, contains('startForeground('));
      expect(service, contains('START_NOT_STICKY'));
      expect(service, contains('ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE'));
      expect(service, contains('PendingIntent.FLAG_IMMUTABLE'));
      expect(service, contains('"The open wallet is following the chain."'));
      for (final word in ['SHE', 'Spendable', 'shear1', 'block ']) {
        expect(RegExp('"[^"]*${RegExp.escape(word)}[^"]*"').hasMatch(service), isFalse, reason: 'no "$word" in a text of the notice');
      }
    });

    test('the activity answers the keeper\'s channel and ends the service when the app is closed', () {
      final activity = File('$dir/MainActivity.kt').readAsStringSync();
      expect(activity, contains('"${FollowKeeper.channel.name}"'));
      expect(activity, contains('"hold" ->'));
      expect(activity, contains('"release" ->'));
      expect(activity, contains('startForegroundService('));
      final destroy = activity.indexOf('override fun onDestroy()');
      expect(destroy, greaterThan(0));
      final body = activity.substring(destroy, activity.indexOf('\n    }\n', destroy));
      expect(body, contains('if (isFinishing)'));
      expect(body, contains('stopService('));
    });

    // Phone run, 22 Dec 2026: after the number pad closed, the page stayed cut at the keyboard's
    // height and the system bar covered the tab names until a restart. The Flutter view was left
    // with the insets of the open keyboard. This reads the source only: what the phone draws is
    // checked on a phone.
    test('the activity asks for the insets anew when an inset animation ends, after the Flutter view\'s own step', () {
      final activity = File('$dir/MainActivity.kt').readAsStringSync();
      final create = activity.indexOf('override fun onCreate(');
      expect(create, greaterThan(0));
      final made = activity.substring(create, activity.indexOf('\n    }\n', create));
      expect(made.indexOf('super.onCreate('), greaterThan(0));
      expect(made.indexOf('askInsetsAnewAfterKeyboard()'), greaterThan(made.indexOf('super.onCreate(')));
      final ask = activity.indexOf('private fun askInsetsAnewAfterKeyboard()');
      expect(ask, greaterThan(0));
      final body = activity.substring(ask, activity.indexOf('\n    }\n', ask));
      // The Flutter view sets its own callback on itself: this one sits on its parent and lets
      // the animation go on down to it.
      expect(body, contains('findViewById(android.R.id.content)'));
      expect(body, contains('DISPATCH_MODE_CONTINUE_ON_SUBTREE'));
      expect(body, isNot(contains('DISPATCH_MODE_STOP')));
      final end = body.indexOf('override fun onEnd(');
      expect(end, greaterThan(0));
      expect(body.substring(end), contains('content.post { content.requestApplyInsets() }'));
      // The callback is there only from Android 11: on Android 10 (the lowest the app runs on)
      // the activity must not touch it, and from Android 11 it must be set on the content view.
      const check = 'if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return';
      const set = 'content.setWindowInsetsAnimationCallback(';
      expect(body, contains(check));
      expect(body, contains(set));
      expect(body.indexOf(check), lessThan(body.indexOf('findViewById(android.R.id.content)')));
      expect(body.indexOf(check), lessThan(body.indexOf(set)));
      // Not asked when the animation is prepared. That was tried: on a phone that sends the
      // end report before the animation is prepared, the early ask makes the Flutter view
      // apply every frame of the keyboard going down to a page that is already whole, so the
      // page shrinks again and slides open. Asked only at the end, the view skips those frames.
      expect(body, isNot(contains('override fun onPrepare(')));
      expect('requestApplyInsets()'.allMatches(body).length, 1);
      // At the end of a keyboard animation the content view first hands down, at once, the
      // insets it was last given: the Flutter view's own end step comes after and then hands on
      // that fresh report, not the one it kept from when the keyboard came up. Only then the
      // posted ask. Only for the keyboard, and only what the listener remembered.
      const listen = 'content.setOnApplyWindowInsetsListener { view, insets ->';
      expect(body, contains(listen));
      final heard = body.substring(body.indexOf(listen), body.indexOf('}', body.indexOf(listen)));
      expect(heard, contains('last = insets'));
      expect(heard, contains('view.onApplyWindowInsets(insets)'));
      final ended = body.substring(end);
      const again = 'content.dispatchApplyWindowInsets(kept)';
      const ime = '(animation.typeMask and WindowInsets.Type.ime()) != 0';
      expect(ended, contains('val kept = last'));
      expect(ended, contains('kept != null && $ime'));
      expect(ended.indexOf(ime), lessThan(ended.indexOf(again)));
      expect(ended.indexOf(again), greaterThan(0));
      expect(ended.indexOf(again), lessThan(ended.indexOf('content.post {')));
      expect('dispatchApplyWindowInsets('.allMatches(body).length, 1);
      expect(ended, isNot(contains('post { content.dispatchApplyWindowInsets')));
      // The insets pass through unchanged while the animation runs.
      expect(body, contains('): WindowInsets = insets'));
    });
  });
}
