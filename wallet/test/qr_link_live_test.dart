// The wallet's end of the peer link against a node's, live: a Node.js process runs link.js's
// responder (linkOver, test/support/qr_link_echo.mjs) on loopback, port chosen by the system, and
// the wallet dials it as the initiator. Frames go there and come back whole; a wrong book is
// refused, a peer that sends junk is hung up on, a peer that says nothing is dropped when the
// handshake time runs out, and nothing is left running. SHEAR_LINK_NODE names the Node.js binary
// (the pinned runtime, sentinel/pack/NODE-RUNTIME.json); the native library is SHEAR_QR_WALLET_LIB.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_link.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

final String? _node = Platform.environment['SHEAR_LINK_NODE'];

/// The Node side: its process, what it said, and the ports it listens on.
class _Peer {
  _Peer(this.process, this.ports, this.book, this.events, this.lines);
  final Process process;
  final Map<String, int> ports;
  final Uint8List book;
  final List<Map<String, dynamic>> events;
  final Stream<Map<String, dynamic>> lines;

  /// The first event (already seen or still to come) that matches, within [within].
  Future<Map<String, dynamic>> event(bool Function(Map<String, dynamic>) match, {Duration within = const Duration(seconds: 20)}) {
    for (final e in events) {
      if (match(e)) return Future.value(e);
    }
    return lines.firstWhere(match).timeout(within);
  }
}

Uint8List _hex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

Future<_Peer> _startPeer(String node) async {
  final script = ['test/support/qr_link_echo.mjs', 'wallet/test/support/qr_link_echo.mjs'].firstWhere((p) => File(p).existsSync());
  final p = await Process.start(node, [script]);
  final events = <Map<String, dynamic>>[];
  final lines = p.stdout.transform(utf8.decoder).transform(const LineSplitter()).map((l) => jsonDecode(l) as Map<String, dynamic>).asBroadcastStream();
  lines.listen(events.add);
  p.stderr.transform(utf8.decoder).listen((l) => stderr.write('[node] $l'));
  final ready = await lines.firstWhere((e) => e['ready'] == true).timeout(const Duration(seconds: 30));
  return _Peer(p, (ready['ports'] as Map).cast<String, int>(), _hex(ready['book'] as String), events, lines);
}

Future<void> _until(bool Function() done, {Duration within = const Duration(seconds: 20)}) async {
  final end = DateTime.now().add(within);
  while (!done()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('not within $within');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Matcher _refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

void main() {
  group('live link to a Node.js responder', () {
    _live();
  }, skip: _node == null || _node!.isEmpty ? 'SHEAR_LINK_NODE (the Node.js binary that runs the node end) is not set' : false);
}

void _live() {
  late _Peer peer;
  final links = <QrLink>[];

  setUpAll(() async {
    peer = await _startPeer(_node!);
  });

  tearDownAll(() async {
    for (final l in links) {
      l.close();
    }
    // The Node process ends when its standard input closes; it is stopped by its own handle
    // (this test started it) if it has not ended within the wait.
    final pid = peer.process.pid;
    await peer.process.stdin.close();
    final code = await peer.process.exitCode.timeout(const Duration(seconds: 10), onTimeout: () {
      peer.process.kill(ProcessSignal.sigkill);
      return peer.process.exitCode;
    });
    expect(code, 0, reason: 'the Node side ended on its own when its input closed');
    if (Platform.isLinux) expect(Directory('/proc/$pid').existsSync(), isFalse, reason: 'nothing left running');
    for (final l in links) {
      expect(l.isClosed, isTrue);
    }
  });

  test('frames of 0, 1, 1024, 1025 and 70000 bytes go to the node and come back whole; both ends say what came', () async {
    final got = <Uint8List>[];
    var acked = 0;
    final link = await QrLink.dial('127.0.0.1', peer.ports['echo']!, book: peer.book, onFrame: got.add, onAck: () => acked += 1);
    links.add(link);
    expect(link.isOpen, isTrue);
    expect(link.sessionId!.length, 48);
    await peer.event((e) => e['server'] == 'echo' && e['event'] == 'open');
    final rng = Random.secure();
    final sent = [for (final n in [0, 1, 1024, 1025, 70000]) Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)))];
    for (final f in sent) {
      expect(link.send(f), isTrue);
    }
    await _until(() => got.length == sent.length);
    for (var n = 0; n < sent.length; n++) {
      expect(got[n], sent[n], reason: 'frame of ${sent[n].length} bytes');
    }
    // The node said that bytes came to it, and believed this end's word that its frames came.
    await _until(() => acked > 0);
    expect(link.unread, lessThan(link.given));
    await peer.event((e) => e['server'] == 'echo' && e['event'] == 'ack');
    expect(peer.events.where((e) => e['server'] == 'echo' && e['event'] == 'frame').map((e) => e['bytes']).toList(), [0, 1, 1024, 1025, 70000]);
    link.close();
    expect(await link.closed, 'closed');
    expect(link.send(Uint8List(1)), isFalse);
    expect((await peer.event((e) => e['server'] == 'echo' && e['event'] == 'close'))['reason'], 'peer_closed');
  });

  test('a link of another book is refused by the node: the wallet\'s end is closed before it opens', () async {
    final before = peer.events.length;
    final other = Uint8List(48)..fillRange(0, 48, 9);
    await expectLater(QrLink.dial('127.0.0.1', peer.ports['echo']!, book: other), _refused('peer_closed'));
    final closed = await peer.event((e) => e['server'] == 'echo' && e['event'] == 'close' && peer.events.indexOf(e) >= before);
    expect(closed['reason'], 'qr_link_book');
  });

  test('a peer that answers the hello with junk is hung up on', () async {
    await expectLater(QrLink.dial('127.0.0.1', peer.ports['junkReply']!, book: peer.book), _refused('qr_link_magic'));
    await peer.event((e) => e['server'] == 'junkReply' && e['event'] == 'junk_sent');
    await peer.event((e) => e['server'] == 'junkReply' && e['event'] == 'socket_closed');
  });

  test('a peer that sends junk on an open link is hung up on', () async {
    final link = await QrLink.dial('127.0.0.1', peer.ports['junkFrame']!, book: peer.book);
    links.add(link);
    expect(await link.closed.timeout(const Duration(seconds: 20)), 'qr_link_auth');
    expect(link.isOpen, isFalse);
    expect((await peer.event((e) => e['server'] == 'junkFrame' && e['event'] == 'close'))['reason'], 'peer_closed');
  });

  test('a peer that says nothing is dropped when the handshake time runs out', () async {
    final t = Stopwatch()..start();
    await expectLater(QrLink.dial('127.0.0.1', peer.ports['silent']!, book: peer.book, handshake: const Duration(milliseconds: 400)), _refused('handshake_timeout'));
    expect(t.elapsedMilliseconds, greaterThanOrEqualTo(400));
    await peer.event((e) => e['server'] == 'silent' && e['event'] == 'socket_closed');
  });
}
