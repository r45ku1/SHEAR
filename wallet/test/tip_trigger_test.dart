// LAG-6 (owner rulings, 24 Nov 2026): an open, online wallet is always at the
// tip, and 3 s from a block landing is the hard cap. The waits the wallet
// itself chooses between a new tip and its follow must stay under that cap:
// the tip stream is opened again at once after a failure (it waited 8 s), and
// the notes read after a new tip never gives up while the wallet is behind
// (it stopped after four reads and left the rest to the 8 s tick).
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_tip_tick.dart';

void main() {
  test('LAG-6: no reconnect or kick wait reaches the 3 s cap, and neither ever gives up', () {
    expect(kTipFollowCap, const Duration(seconds: 3));
    expect(nodeTipReconnectDelay(0), Duration.zero, reason: 'the first retry is at once');
    for (var n = 0; n < 1000; n++) {
      expect(nodeTipReconnectDelay(n), lessThan(kTipFollowCap));
      expect(tipNoteKickDelay(n), lessThan(kTipFollowCap));
      expect(tipNoteKickDelay(n), greaterThan(Duration.zero));
    }
  });

  test('LAG-6: a tip stream that fails once is opened again at once: the next tip arrives within a second', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var hits = 0;
    final firstFail = Completer<DateTime>();
    server.listen((req) async {
      hits += 1;
      if (hits == 1) {
        req.response.statusCode = 503;
        await req.response.close();
        if (!firstFail.isCompleted) firstFail.complete(DateTime.now());
        return;
      }
      req.response.headers.contentType = ContentType('text', 'event-stream');
      // Unbuffered, as a node writes its event stream.
      req.response.bufferOutput = false;
      req.response.write('event: tip\ndata: {"height":77,"hash":"ab"}\n\n');
      await req.response.flush();
    });
    var stop = false;
    addTearDown(() => stop = true);
    final tip = Completer<DateTime>();
    unawaited(listenNodeTips(
      base: 'http://127.0.0.1:${server.port}',
      cancelled: () => stop,
      onTip: (h) {
        if (h == 77 && !tip.isCompleted) tip.complete(DateTime.now());
      },
    ));
    final failedAt = await firstFail.future.timeout(const Duration(seconds: 10));
    final gotAt = await tip.future.timeout(const Duration(seconds: 20));
    stop = true;
    expect(gotAt.difference(failedAt), lessThan(const Duration(seconds: 1)), reason: 'the stream is opened again at once after a failure');
  });

  test('LAG-6: the tip stream waits are bounded for every run of failures', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final at = <DateTime>[];
    server.listen((req) async {
      at.add(DateTime.now());
      req.response.statusCode = 503;
      await req.response.close();
    });
    var stop = false;
    unawaited(listenNodeTips(base: 'http://127.0.0.1:${server.port}', cancelled: () => stop, onTip: (_) {}));
    await Future<void>.delayed(const Duration(seconds: 6));
    stop = true;
    expect(at.length, greaterThanOrEqualTo(6), reason: 'it keeps trying: ${at.length} tries in 6 s');
    for (var i = 1; i < at.length; i++) {
      expect(at[i].difference(at[i - 1]), lessThan(kTipFollowCap), reason: 'try $i');
    }
  });

  test('LAG-6: the notes read after a new tip has no give-up count in the GUI', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(src.contains('_tipNoteKicks >= 4'), isFalse, reason: 'the kick never gives up while the wallet is open');
    expect(src.contains('Timer(tipNoteKickDelay(_tipNoteKicks)'), isTrue);
  });
}
