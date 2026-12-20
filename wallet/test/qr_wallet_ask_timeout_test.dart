// Every ask a wallet makes of a node has a time bound (WH P2-1, PROT P3-2 sweep): a node that
// stops in the middle of an answer, or never answers, does not hold the wallet behind the tip.
// A session (lib/qr/qr_wallet_client.dart QrWalletSession) waits at most qrWalletIdleTimeout for
// each frame of an answer: past it the ask ends with qr_wallet_timeout and the link is closed, so
// a late answer is never read as the answer to the next request. A slow node whose frames each
// come within the bound is read to the end, however long the whole answer takes.
//
// In fake time (testWidgets): the session's own timer is what is tested, with no wait.
import 'dart:async';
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

void main() {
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
