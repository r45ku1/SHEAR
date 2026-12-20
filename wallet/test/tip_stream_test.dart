// Owner GO by card (24 Nov 2026): the tip stream for Android and Connect
// bare. The wallet holds ONE `GET /events` connection (no query, no
// identifier) to the public node the user already consented to, as the
// desktop own-node wallet follows its local node; it polls about once a
// second only while that stream is down. The request guard's order stays
// (the remote warning first; a read path with an empty query; no wallet
// identifier anywhere) and nothing is sent on the stream.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_request_guard.dart';
import 'package:shear_wallet/shear_tip_tick.dart';

/// A node's `/events`: `down` answers 503; otherwise the stream is held open
/// and [send] writes one tip to every open stream.
class _Events {
  _Events._(this.server);
  final HttpServer server;
  bool down = false;
  final requests = <HttpRequest>[];
  final _open = <HttpResponse>[];

  static Future<_Events> start() async {
    final e = _Events._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    e.server.listen((req) async {
      e.requests.add(req);
      if (e.down) {
        req.response.statusCode = 503;
        await req.response.close();
        return;
      }
      req.response.headers.contentType = ContentType('text', 'event-stream');
      req.response.bufferOutput = false;
      req.response.write('\n');
      await req.response.flush();
      e._open.add(req.response);
    });
    return e;
  }

  String get base => 'http://127.0.0.1:${server.port}';
  int get open => _open.length;

  // A flush on a connection the wallet has already closed may never
  // complete (dart:io leaves it pending), so the fake host bounds its wait:
  // a test must fail on what the wallet did, never hang on the fake.
  Future<void> send(int height) async {
    for (final r in List.of(_open)) {
      try {
        r.write('event: tip\ndata: {"height":$height,"hash":"ab"}\n\n');
        await r.flush().timeout(const Duration(milliseconds: 500));
      } catch (_) {
        // The peer is gone: drop the connection so the host table shows it.
        _open.remove(r);
        try {
          final s = await r.detachSocket(writeHeaders: false).timeout(const Duration(milliseconds: 200));
          s.destroy();
        } catch (_) {}
      }
    }
  }

  Future<void> drop() async {
    for (final r in List.of(_open)) {
      try {
        // Bounded for the same reason as [send]: closing a response whose
        // peer is gone may never complete.
        await r.close().timeout(const Duration(milliseconds: 500));
      } catch (_) {}
    }
    _open.clear();
  }

  Future<void> close() => server.close(force: true);
}

/// A host on a raw socket that answers any request with an open event
/// stream and counts what it sees: connections made, and connections the
/// peer closed.
class _RawEvents {
  _RawEvents._(this.server);
  final ServerSocket server;
  int connections = 0;
  int closed = 0;
  final _live = <Socket>{};

  int get live => _live.length;

  static Future<_RawEvents> start() async {
    final e = _RawEvents._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    e.server.listen((s) {
      e.connections += 1;
      e._live.add(s);
      var answered = false;
      void gone() {
        if (e._live.remove(s)) e.closed += 1;
        s.destroy();
      }

      s.listen((_) {
        if (answered) return;
        answered = true;
        s.write('HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n1\r\n\n\r\n');
      }, onDone: gone, onError: (_) => gone());
    });
    return e;
  }

  String get base => 'http://127.0.0.1:${server.port}';

  Future<void> close() async {
    for (final s in List.of(_live)) {
      s.destroy();
    }
    await server.close();
  }
}

Future<void> _until(bool Function() ok, {Duration within = const Duration(seconds: 10)}) async {
  final sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed > within) throw TimeoutException('condition not met in $within');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('1: a wallet with no local node learns each tip from the stream within the bound, with no poll', () async {
    final node = await _Events.start();
    addTearDown(node.close);
    var stop = false;
    addTearDown(() => stop = true);
    final got = <int, DateTime>{};
    final watch = TipWatch(
      base: node.base,
      cancelled: () => stop,
      warned: true,
      allowPublic: () => true,
      readTip: () async => 100,
      onTip: (h) => got[h] = DateTime.now(),
    );
    unawaited(watch.run());
    await _until(() => watch.streamUp && node.open == 1);
    for (var h = 101; h <= 105; h++) {
      final sent = DateTime.now();
      await node.send(h);
      await _until(() => got.containsKey(h));
      expect(got[h]!.difference(sent), lessThan(const Duration(milliseconds: 500)), reason: 'tip $h reached the wallet at once');
      // Longer than the poll interval: a poll would have run by now.
      if (h == 103) await Future<void>.delayed(const Duration(milliseconds: 2500));
    }
    stop = true;
    expect(watch.polls, 0, reason: 'nothing is polled while the stream is up');
    expect(watch.catchUps, 1, reason: 'one catch-up read when the watch starts');
    expect(got.keys.first, 100, reason: 'the catch-up read gave the tip first');
    expect(node.requests, hasLength(1), reason: 'one connection');
  });

  test('2: the stream is refused before the remote warning, and never dials a public host without consent', () async {
    // A host off this device. Nothing is listening: a dial would not be seen
    // here, so the refusal reason is the proof that none was made.
    const base = 'http://tip-stream-host.invalid:18332';
    expect(hostClassOf(base), HostClass.publicSeed);
    Future<TipWatch> run({required bool warned, required bool consent}) async {
      var stop = false;
      final w = TipWatch(
        base: base,
        cancelled: () => stop,
        warned: warned,
        allowPublic: () => consent,
        readTip: () async => 0,
        onTip: (_) {},
        pollEvery: const Duration(milliseconds: 50),
      );
      final done = w.run();
      await _until(() => w.refused != null, within: const Duration(seconds: 5)).catchError((_) {});
      stop = true;
      await done.timeout(const Duration(seconds: 10), onTimeout: () {});
      return w;
    }

    expect((await run(warned: false, consent: true)).refused, 'remote_warning', reason: 'the remote warning comes first');
    expect((await run(warned: false, consent: false)).refused, 'remote_warning');
    expect((await run(warned: true, consent: false)).refused, 'public_consent', reason: 'no dial to a public host without consent');
    expect((await run(warned: true, consent: true)).refused, isNull, reason: 'warned and consented: the stream may dial');
  });

  test('3: stream down, the wallet polls about once a second; stream back, the poll stops; no gap reaches the cap', () async {
    final node = await _Events.start();
    addTearDown(node.close);
    node.down = true;
    var stop = false;
    addTearDown(() => stop = true);
    var tip = 200;
    final pollAt = <DateTime>[];
    final got = <int>[];
    final watch = TipWatch(
      base: node.base,
      cancelled: () => stop,
      warned: true,
      allowPublic: () => true,
      readTip: () async {
        pollAt.add(DateTime.now());
        return tip;
      },
      onTip: got.add,
    );
    unawaited(watch.run());
    await _until(() => pollAt.length >= 2);
    tip = 201;
    await _until(() => got.contains(201), within: const Duration(seconds: 3));
    await _until(() => pollAt.length >= 4);
    for (var i = 1; i < pollAt.length; i++) {
      expect(pollAt[i].difference(pollAt[i - 1]), lessThan(kTipFollowCap), reason: 'poll $i');
    }
    expect(kTipPollWhileStreamDown, lessThanOrEqualTo(const Duration(seconds: 1)));
    // The stream comes back: the wallet is on it within the reconnect wait
    // (a second at most) and stops polling.
    node.down = false;
    await _until(() => watch.streamUp, within: const Duration(seconds: 3));
    final pollsAtBack = watch.polls;
    await node.send(202);
    await _until(() => got.contains(202), within: const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(watch.polls, lessThanOrEqualTo(pollsAtBack + 1), reason: 'no poll once the stream is back');
    expect(got, [200, 201, 202], reason: 'each height once, in order');
    expect(watch.polls, greaterThanOrEqualTo(3), reason: 'it polled while the stream was down');
    // Down again: the poll resumes within the cap.
    node.down = true;
    await node.drop();
    final before = watch.polls;
    await _until(() => watch.polls > before + 1, within: kTipFollowCap);
    stop = true;
  });

  test('4: the stream request carries no query, no body and no wallet identifier; the guard refuses one that does', () async {
    final node = await _Events.start();
    addTearDown(node.close);
    var stop = false;
    const secret = 'ssa1qfixturewalletidentifier0000000000000000';
    final watch = TipWatch(
      base: node.base,
      cancelled: () => stop,
      warned: true,
      allowPublic: () => true,
      identifiers: () => const [secret],
      readTip: () async => 0,
      onTip: (_) {},
    );
    unawaited(watch.run());
    await _until(() => node.requests.isNotEmpty);
    stop = true;
    final req = node.requests.single;
    expect(req.method, 'GET');
    expect(req.uri.path, '/events');
    expect(req.uri.query, isEmpty);
    expect(req.contentLength, lessThanOrEqualTo(0), reason: 'nothing is sent on the stream');
    final sent = StringBuffer();
    req.headers.forEach((k, v) => sent.write('$k=${v.join(',')};'));
    expect('$sent'.contains(secret), isFalse);
    // The guard itself: the same route with a query, or naming the wallet, is refused.
    String? guard(String url, {Map<String, String>? headers}) => requestRefusal(
          method: 'GET',
          uri: Uri.parse(url),
          host: HostClass.publicSeed,
          identifiers: const [secret],
          remoteWarningSeen: true,
          headers: headers,
        );
    const host = 'https://tip-stream-host.invalid';
    expect(guard('$host/events'), isNull);
    expect(guard('$host/events?since=5'), 'query');
    expect(guard('$host/events', headers: {'x-wallet': secret}), 'identifier');
    expect(
      requestRefusal(method: 'GET', uri: Uri.parse('$host/events'), host: HostClass.publicSeed, identifiers: const [secret], remoteWarningSeen: false),
      'remote_warning',
    );
    expect(guard('$host/events').runtimeType, Null);
  });

  test('5: a closed stream leaves nothing running; a new watch reads the tip at once, then reopens the stream', () async {
    final node = await _Events.start();
    addTearDown(node.close);
    var reads = 0;
    final got = <int>[];
    TipWatch open(int tipNow) => TipWatch(
          base: node.base,
          cancelled: () => false,
          warned: true,
          allowPublic: () => true,
          readTip: () async {
            reads += 1;
            return tipNow;
          },
          onTip: got.add,
        );
    final first = open(300);
    final ran = first.run();
    await _until(() => first.streamUp && node.open == 1);
    // The watch is closed.
    first.close();
    expect(first.timerPending, isFalse, reason: 'close cancels the poll timer at once');
    await ran.timeout(const Duration(milliseconds: 300));
    expect(first.closed, isTrue);
    expect(first.streamUp, isFalse);
    expect(first.timerPending, isFalse, reason: 'no timer is left running');
    final readsAtClose = reads;
    // Blocks land while the app sleeps: nothing reaches it and it reads nothing.
    await node.send(301);
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(reads, readsAtClose, reason: 'no poll in the background');
    expect(got, [300], reason: 'no tip is taken in the background');
    // Resume: an immediate catch-up read, then the stream again.
    await node.drop();
    final resumedAt = DateTime.now();
    final second = open(305);
    unawaited(second.run());
    await _until(() => got.contains(305), within: const Duration(seconds: 1));
    expect(DateTime.now().difference(resumedAt), lessThan(const Duration(seconds: 1)), reason: 'the catch-up read is at once');
    await _until(() => second.streamUp && node.open == 1, within: kTipFollowCap);
    await node.send(306);
    await _until(() => got.contains(306), within: const Duration(seconds: 1));
    second.close();
  });

  // WH12-4: the open tip stream is a connection to the public host. When the
  // user withdraws the public-node consent it is closed at once, its poll
  // stops, and nothing reaches that host again from this watch.
  test('6: withdrawing the public-node consent closes the open stream at once; the host sees the close and no new request', () async {
    // A raw socket host: it sees the wallet's TCP close itself, at once,
    // not through an HTTP server's connection table.
    final node = await _RawEvents.start();
    addTearDown(node.close);
    // The fake host stands for a host off this device.
    TipWatch.debugOffDevice = (_) => true;
    addTearDown(() => TipWatch.debugOffDevice = null);
    var consent = true;
    var reads = 0;
    final got = <int>[];
    final w = TipWatch(
      base: node.base,
      cancelled: () => false,
      warned: true,
      allowPublic: () => consent,
      readTip: () async {
        reads += 1;
        return 400;
      },
      onTip: got.add,
    );
    final ran = w.run();
    await _until(() => w.streamUp && node.connections == 1);
    expect(node.live, 1, reason: 'the stream is one open connection');
    // Public node off.
    consent = false;
    expect(w.endOnConsentWithdrawn(), isTrue);
    expect(w.closed, isTrue);
    expect(w.streamUp, isFalse);
    expect(w.timerPending, isFalse, reason: 'the poll stops with the stream');
    await ran.timeout(const Duration(milliseconds: 300));
    // The host sees the connection closed within the bound.
    await _until(() => node.live == 0, within: const Duration(seconds: 2));
    expect(node.closed, 1, reason: 'the host sees the stream closed');
    final readsAtClose = reads;
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(node.connections, 1, reason: 'no new request reaches the host');
    expect(node.live, 0, reason: 'no connection is opened again');
    expect(reads, readsAtClose, reason: 'no tip read either');
    expect(got, [400]);
  });

  test('7: a watch on this device\'s own node is left running when the public-node consent is withdrawn', () async {
    final node = await _Events.start();
    addTearDown(node.close);
    final got = <int>[];
    final w = TipWatch(
      base: node.base,
      cancelled: () => false,
      warned: true,
      allowPublic: () => false,
      readTip: () async => 500,
      onTip: got.add,
    );
    unawaited(w.run());
    await _until(() => w.streamUp && node.open == 1);
    expect(w.offDevice, isFalse, reason: 'a loopback node is this device');
    expect(w.endOnConsentWithdrawn(), isFalse);
    expect(w.closed, isFalse);
    await node.send(501);
    await _until(() => got.contains(501), within: const Duration(seconds: 1));
    w.close();
  });

  test('turning Public node off ends the tip watch, and giving consent again starts it', () {
    final src = File('lib/main.dart').readAsStringSync();
    final at = src.indexOf('Future<void> _revokePublicConsent() async {');
    expect(at, greaterThan(0));
    final revoke = src.substring(at, src.indexOf('\n  }\n', at));
    expect(revoke, contains('ledger.pool?.stopPublicReads();'));
    expect(revoke, contains('if (_tipWatch?.endOnConsentWithdrawn() ?? false) {'), reason: 'the stream is closed with the consent');
    expect(revoke.indexOf('endOnConsentWithdrawn'), lessThan(revoke.indexOf('await session.persist()')),
        reason: 'closed at once, before the slow disk write');
    final on = src.indexOf('Future<void> _rememberPublicConsent() async {');
    final remember = src.substring(on, src.indexOf('\n  }\n', on));
    expect(remember, contains('if (_tipWatchEndedByConsent) {'));
    expect(remember, contains('_startAccrualTick(immediate: true)'), reason: 'the stream comes back with the consent');
  });

  test('no lifecycle state closes the tip stream or stops its tick (C-1175)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final at = src.indexOf('void didChangeAppLifecycleState(AppLifecycleState state) {');
    expect(at, greaterThan(0));
    final handler = src.substring(at, src.indexOf('\n  }\n', at));
    expect(handler.contains('_tipWatch'), isFalse);
    expect(handler.contains('_accrualTick'), isFalse);
  });

  test('the GUI starts the tip stream for Android and Connect bare on the consented read base', () {
    final src = File('lib/main.dart').readAsStringSync();
    final at = src.indexOf('TipWatch(');
    expect(at, greaterThan(0), reason: 'main.dart starts a TipWatch');
    final block = src.substring(src.lastIndexOf('if (_usesFlyclientTip) {', at), at + 700);
    expect(src.substring(at - 30, at), contains('_tipWatch = '), reason: 'the watch is kept so the lifecycle handler can close it');
    expect(block, contains('creditFollowReadBase(pool)'), reason: 'only the base the wallet already reads from');
    expect(block, contains('allowPublic: () => pool.publicConsent'));
    expect(block, contains('warned: pool.remoteWarningSeen'));
  });
}
