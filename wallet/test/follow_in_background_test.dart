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
    expect(handler, contains('if (!lifecycleReadsAtOnce(state)) return;'));
    for (final stop in ['.close()', '.cancel()', '.stop()', '.dispose()', '.release()', '= null', 'Paused', '_hostAndroid', 'Platform.']) {
      expect(handler.contains(stop), isFalse, reason: 'the handler has no "$stop"');
    }
    expect(handler, contains('unawaited(_qr?.controller.round());'), reason: 'back in front: one follow round at once');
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
  });
}
