// Every ask a wallet makes of a node has a time bound (WH P2-1, PROT P3-2 sweep): a node that
// stops in the middle of an answer, or never answers, does not hold the wallet behind the tip.
// A session (lib/qr/qr_wallet_client.dart QrWalletSession) waits at most qrWalletIdleTimeout for
// each frame of an answer: past it the ask ends with qr_wallet_timeout and the link is closed, so
// a late answer is never read as the answer to the next request. A slow node whose frames each
// come within the bound is read to the end, however long the whole answer takes.
//
// In fake time (testWidgets): the session's own timer is what is tested, with no wait.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

/// A stand-in link: what the wallet sent, the frames the test lets the node send, and how the
/// link was closed.
class _Wire implements QrWalletTransport {
  final StreamController<Uint8List> _in = StreamController<Uint8List>();
  final List<Uint8List> sent = [];
  String? closedWith;

  void answer(Map<String, Object?> msg) => _in.add(qrWireEncode(msg));

  @override
  Stream<Uint8List> get frames => _in.stream;
  @override
  void send(Uint8List frame) => sent.add(frame);
  @override
  void close(String reason) => closedWith ??= reason;
}

/// A stand-in link that also says when bytes came before a frame is whole (as the wallet's link
/// transport does, QrWalletLinkTransport).
class _BytesWire extends _Wire implements QrWalletBytesTransport {
  void Function()? _onBytes;
  @override
  set onBytes(void Function()? f) => _onBytes = f;
  void bytesCame() => _onBytes?.call();
}

/// How an ask ended: still open, its value, or its reason.
class _Ended {
  _Ended(Future<Object?> f) {
    f.then((v) => value = v, onError: (Object e) => reason = e is QrError ? e.reason : '$e');
  }
  Object? value;
  String? reason;
  bool get open => value == null && reason == null;
}

Map<String, Object?> _block(int height) => {'t': QrWalletMsg.scan, 'height': height, 'served': <String, Object?>{}};

// The node end for the live case: a responder of the regtest book (crypto/qr/link.js) on a port the
// system picks, whose socket takes each write 120 ms late, in parts of 4 KiB: a slow link. getScan
// from 1 is answered with one block of 48 KB of padding (about 1.4 s to come) and its end; getScan
// from 17 is not answered at all. It ends when its standard input closes.
const String _slowNode = r'''
import net from 'node:net';
import { pathToFileURL } from 'node:url';
const [link, wire, params] = process.argv.slice(1).map((p) => pathToFileURL(p).href);
const { linkOver } = await import(link);
const { wireEncode, wireDecode } = await import(wire);
const { QR_REGTEST_BOOK } = await import(params);
const server = net.createServer((socket) => {
  socket.on('error', () => {});
  const write = socket.write.bind(socket);
  socket.write = (chunk, ...rest) => {
    const done = rest.find((f) => typeof f === 'function');
    setTimeout(() => (socket.destroyed ? undefined : write(chunk, done)), 120);
    return true;
  };
  const l = linkOver(socket, {
    role: 'responder', book: QR_REGTEST_BOOK, sliceBytes: 4096,
    onFrame: (f) => {
      const m = wireDecode(f);
      if (m.t === 5 && m.from === 1) {
        l.send(wireEncode({ t: 6, height: 1, served: { pad: Buffer.alloc(48 * 1024, 7) } }));
        l.send(wireEncode({ t: 7, from: 1, count: 1 }));
      }
    },
  });
});
server.listen(0, '127.0.0.1', () => process.stdout.write(JSON.stringify({ port: server.address().port, book: QR_REGTEST_BOOK.toString('hex') }) + '\n'));
process.stdin.on('end', () => process.exit(0));
process.stdin.resume();
''';

final String? _node = Platform.environment['SHEAR_LINK_NODE'];

void main() {
  // PROT P3-1 (round 2), over a real link and socket: the session's bound is re-armed by the bytes
  // of a frame as they come, not only by whole frames.
  test('live: a frame that takes longer than the bound to come, its bytes coming all the while, is read; a node that then sends nothing is cut at the bound', () async {
    final root = Directory.current.parent.path;
    final p = await Process.start(_node!, ['--input-type=module', '-e', _slowNode, '$root/crypto/qr/link.js', '$root/crypto/qr/wire.js', '$root/crypto/qr/params.js']);
    final err = StringBuffer();
    p.stderr.transform(const SystemEncoding().decoder).listen(err.write);
    try {
      final ready = jsonDecode(await p.stdout.transform(const SystemEncoding().decoder).transform(const LineSplitter()).first.timeout(const Duration(seconds: 30), onTimeout: () => throw StateError('node end: $err'))) as Map<String, dynamic>;
      final book = qrHexBytes(ready['book'] as String);
      final t = await QrWalletLinkTransport.dial('127.0.0.1', ready['port'] as int, book: book);
      final s = QrWalletSession(t, idle: const Duration(milliseconds: 600));
      final clock = Stopwatch()..start();
      final blocks = await s.scan(1);
      expect(clock.elapsedMilliseconds, greaterThan(600), reason: 'control: the frame took longer than the bound to come');
      expect([for (final b in blocks) b.height], [1]);
      clock.reset();
      final quiet = await s.scan(17).then((_) => 'answered', onError: (Object e) => e is QrError ? e.reason : '$e');
      expect(quiet, 'qr_wallet_timeout');
      expect(clock.elapsedMilliseconds, lessThan(5000));
      s.close();
    } finally {
      await p.stdin.close();
      p.kill();
    }
  }, skip: _node == null || _node!.isEmpty ? 'SHEAR_LINK_NODE (the Node.js binary that runs the node end) is not set' : false, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('getHeaders: a node that never answers is cut at the bound with qr_wallet_timeout, and the link is closed', (tester) async {
    final w = _Wire();
    final s = QrWalletSession(w);
    final asked = _Ended(s.headers(1));
    await tester.pump(const Duration(seconds: 59));
    expect(asked.open, isTrue, reason: 'within the bound');
    await tester.pump(const Duration(seconds: 2));
    expect(asked.reason, 'qr_wallet_timeout');
    expect(w.closedWith, 'qr_wallet_timeout', reason: 'a late answer can never be read as the next one\'s');
    expect(await s.headers(1).then((_) => 'answered', onError: (Object e) => (e as QrError).reason), 'qr_wallet_closed');
  });

  testWidgets('getScan: a node that stops in the middle of a range is cut at the bound; one whose frames each come within it is read to the end', (tester) async {
    final w = _Wire();
    final s = QrWalletSession(w);
    final asked = _Ended(s.scan(1));
    await tester.pump();
    w.answer(_block(1));
    w.answer(_block(2));
    await tester.pump(const Duration(seconds: 59));
    expect(asked.open, isTrue, reason: 'within the bound of the last frame');
    await tester.pump(const Duration(seconds: 2));
    expect(asked.reason, 'qr_wallet_timeout');
    expect(w.closedWith, 'qr_wallet_timeout');

    // A slow node: a frame every 50 seconds, the whole range far past the bound.
    final slow = _Wire();
    final t = QrWalletSession(slow);
    final range = _Ended(t.scan(1));
    for (var h = 1; h <= 3; h++) {
      await tester.pump(const Duration(seconds: 50));
      slow.answer(_block(h));
    }
    await tester.pump(const Duration(seconds: 50));
    slow.answer({'t': QrWalletMsg.scanEnd, 'from': 1, 'count': 3});
    await tester.pump();
    expect(range.reason, isNull);
    expect((range.value as List<QrWalletBlock>).map((b) => b.height), [1, 2, 3]);
    expect(slow.closedWith, isNull, reason: 'a slow honest node is not cut off');
    t.close();
  });

  // PROT P3-1 (round 2): the bound is on progress, not on whole frames. A scan frame of a full
  // block is about 6.3 MB; on a link of 80 KB/s it takes about 79 s to come, its bytes all the
  // while: it is read. A node that sends nothing at all for the bound is still cut.
  testWidgets('a scan frame that comes slowly but steadily for more than the bound is read in full; silence for the bound still cuts', (tester) async {
    final w = _BytesWire();
    final s = QrWalletSession(w);
    final range = _Ended(s.scan(1));
    for (var t = 0; t < 80; t += 10) {
      await tester.pump(const Duration(seconds: 10));
      w.bytesCame();
    }
    w.answer(_block(1));
    w.answer({'t': QrWalletMsg.scanEnd, 'from': 1, 'count': 1});
    await tester.pump();
    expect(range.reason, isNull, reason: 'bytes came all the while: not cut');
    expect((range.value as List<QrWalletBlock>).map((b) => b.height), [1]);
    expect(w.closedWith, isNull);
    final quiet = _Ended(s.scan(17));
    await tester.pump(const Duration(seconds: 59));
    expect(quiet.open, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(quiet.reason, 'qr_wallet_timeout', reason: 'nothing for the bound: cut');
    expect(w.closedWith, 'qr_wallet_timeout');
  });

  testWidgets('no timer is left once an ask has its answer: the next ask has a bound of its own', (tester) async {
    final w = _Wire();
    final s = QrWalletSession(w);
    final first = _Ended(s.headers(1));
    await tester.pump(const Duration(seconds: 40));
    w.answer({'t': QrWalletMsg.headers, 'from': 1, 'headers': <Object?>[]});
    await tester.pump();
    expect(first.value, isEmpty);
    await tester.pump(const Duration(seconds: 40));
    expect(w.closedWith, isNull, reason: 'the answered ask left no bound running');
    final second = _Ended(s.headers(1));
    await tester.pump(const Duration(seconds: 59));
    expect(second.open, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(second.reason, 'qr_wallet_timeout');
  });
}
