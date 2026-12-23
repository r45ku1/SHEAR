// After an idle spell or a minimise the wallet takes up the follow again by itself (Owner brief,
// 21 Dec 2026, P4). The system may have dropped the link while the app slept: a link that drops
// is dialled again, not held against its node for ten minutes; coming back to the front asks
// every node again, ends a read stuck on a dead link, and follows at once; and the app waits as
// long for a node over the internet as the wallet's own dial does (qrPublicPickTimeout).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

import 'support/qr_test_chain.dart';

/// One link to the node: it serves the chain until it is dropped, or hangs when told to.
class _Link implements QrWalletSource, QrWalletSubmitter {
  _Link(this.node);
  final TestNode node;

  /// How a dropped link fails in a block read: as the wallet's client says a closed link failed.
  Object? dropped;

  /// While set, a read waits until the link is closed (a dead socket the system has not noticed).
  bool hang = false;
  final Completer<void> _closed = Completer<void>();
  bool get isClosed => _closed.isCompleted;

  Future<T> _read<T>(Future<T> Function() f) async {
    if (dropped case final e?) throw e;
    if (hang) {
      await _closed.future;
      throw QrError('qr_wallet_closed');
    }
    return f();
  }

  // A drop shows in the middle of a read (the block reads); the greeting of a round still gets
  // its answer, as a socket the system has not yet closed takes a short ask.
  @override
  Future<QrWalletStatus> hello() => hang ? _read(node.hello) : node.hello();
  @override
  Future<List<Uint8List>> headers(int from) => _read(() => node.headers(from));
  @override
  Future<List<QrWalletBlock>> scan(int from) => _read(() => node.scan(from));
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => _read(() => node.submit(item));
  @override
  void close([String reason = 'done']) {
    if (!_closed.isCompleted) _closed.complete();
  }
}

final _skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

({TestChain chain, QrWalletController c, List<_Link> links}) _open({bool hold = true}) {
  final keys = QrWalletKeys.fromSeed(Uint8List.fromList(List<int>.filled(32, 0x2b)));
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: testRegtest.reserve, book: testBook);
  final chain = TestChain([maker], testRegtest.genesis)..empty(12);
  final node = TestNode(chain);
  final links = <_Link>[];
  final c = QrWalletController(
    sync: testSync(keys),
    // The wallet's own node: the stand-in chain makes no real work (as testController's).
    nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
    connect: (_) async {
      final l = _Link(node);
      links.add(l);
      return l;
    },
    save: (_) async {},
    hold: hold,
  );
  addTearDown(c.dispose);
  return (chain: chain, c: c, links: links);
}

void main() {
  for (final (what, drop) in [
    ('the link closed', QrError('qr_wallet_closed')),
    ('the peer closed it', QrError('peer_closed')),
    ('the socket reset', const SocketException('Connection reset by peer')),
  ]) {
    test('a link that drops while the wallet sleeps ($what) is dialled again, and the follow goes on', () async {
      final w = _open();
      await w.c.round();
      expect(w.c.phase, QrWalletPhase.atTip);
      expect(w.links, hasLength(1));
      // Asleep: the system dropped the link, and the chain went on.
      w.links.single.dropped = drop;
      w.chain.empty(15);
      await w.c.round();
      expect(w.c.phase, QrWalletPhase.atTip, reason: 'back at the tip in the same round');
      expect(w.c.sync.ledger.height, 15);
      expect(w.links, hasLength(2), reason: 'one new dial');
      expect(w.c.node, isNotNull);
      expect(w.c.lastFault, isNull, reason: 'a dropped link is no fault of the node');
    }, skip: _skip);
  }

  test('coming back to the front ends a read stuck on a dead link and follows at once', () async {
    final w = _open();
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    // The link died silently while the app was minimised: a round in flight waits on it.
    w.links.single.hang = true;
    w.chain.empty(14);
    var stuckDone = false;
    unawaited(w.c.round().whenComplete(() => stuckDone = true));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stuckDone, isFalse, reason: 'control: the round is stuck on the dead link');
    await w.c.resume();
    expect(w.links.first.isClosed, isTrue, reason: 'the dead link is hung up');
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 14, reason: 'the follow reached the new tip');
    await Future<void>.delayed(Duration.zero);
    expect(stuckDone, isTrue);
  }, skip: _skip);

  test('coming back to the front asks a node left for a fault again', () async {
    final w = _open();
    await w.c.round();
    // A node that served a block it could not stand behind is left, for ten minutes.
    w.links.single.dropped = QrError('scan_header');
    w.chain.empty(14);
    await w.c.round();
    expect(w.c.lastFault, isNotNull, reason: 'control: the node was left');
    final dials = w.links.length;
    expect(w.c.sync.ledger.height, 12);
    await w.c.resume();
    expect(w.links.length, greaterThan(dials));
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 14);
  }, skip: _skip);

  test('the app waits for a node over the internet as long as the wallet\'s own dial does', () {
    final main = File('lib/main.dart').readAsStringSync();
    expect(qrPublicPickTimeout, const Duration(seconds: 25));
    // The app's own connect is a dial over the internet unless a test gives one.
    expect(main, contains('pickTimeout: widget.qrConnect == null ? qrPublicPickTimeout : null,'));
    expect(main, contains('QrWalletLinkTransport.dial(a.host, a.port, book: net.book, handshake: qrPublicPickTimeout)'));
    // And coming back to the front resumes the follow, not just one more round.
    expect(main, contains('unawaited(_qr?.controller.resume());'));
  });
}
