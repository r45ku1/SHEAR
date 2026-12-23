// Following a node must not hold the screen: header hashes run off the follow's isolate
// (QrWalletSync.hashOff, qr_hash_off_ui.dart), and the event loop gets a turn between two blocks.
//
// Red on the old code: A, B and D "between the blocks". The old code has no hashOff, so there this
// file does not even compile; with the field added but not used, those cases fail.
// Guards (what must stay as it was): C (the same refusals), D "one new block", E, and in B the
// halves without hashOff, which show that the measure sees a held event loop.
//
// The cases that follow a chain need the wallet native library (SHEAR_QR_WALLET_LIB).
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_hash_off_ui.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

import 'support/qr_test_chain.dart';

// The stand-in digest: the header's own, with leading zeros so that it meets the chain's work.
// Top-level, as is the slow one, because they cross to another isolate.
Uint8List? _digest(Uint8List header) =>
    Uint8List.fromList(c.sha256.convert(header).bytes)..fillRange(0, 16, 0);

const int _slowMs = 20;

// The same digest, holding its isolate for 20 ms first.
Uint8List? _slowDigest(Uint8List header) {
  final watch = Stopwatch()..start();
  while (watch.elapsedMilliseconds < _slowMs) {}
  return _digest(header);
}

// A digest that meets no work.
Uint8List _noWork() => Uint8List(32)..fillRange(0, 32, 0xff);

Uint8List? _neverHere(Uint8List header) => throw StateError('hashed on the isolate of the follow');

final QrWalletKeys _keys = QrWalletKeys.fromSeed(Uint8List(32)..fillRange(0, 32, 0x2b));

// One chain of 40 empty blocks for every case; a node serves as much of it as the case asks.
final TestChain _chain = TestChain([testLedger(_keys)], testRegtest.genesis)..empty(40);

// The chain's blocks are 90 s apart, so a header's time names its height.
int _heightOf(Uint8List header) => (qrDecodeHeader(header).timeMs - testStart).toInt() ~/ 90000;

class _Node extends TestNode {
  _Node(this.upTo, {this.badPrevAt}) : super(_chain);
  int upTo;

  /// The header at this height names another block before it.
  final int? badPrevAt;

  @override
  int get tip => upTo;

  @override
  Future<List<Uint8List>> headers(int from) async => [
        for (final h in await super.headers(from))
          if (_heightOf(h) == badPrevAt) (Uint8List.fromList(h)..[4] ^= 1) else h,
      ];
}

QrWalletSync _sync(Uint8List? Function(Uint8List header) hash, [Future<Uint8List?> Function(Uint8List header)? off]) =>
    QrWalletSync(ledger: testLedger(_keys), genesis: testRegtest.genesis, hash: hash, nowMs: () => testNow)
      ..hashOff = off
      ..breath = _breath;

// The turn of the event loop the app gives the follow between two blocks (main.dart).
Future<void> _breath() => Future<void>.delayed(Duration.zero);

// Draws given by the test: 0 (this header is in the sample) on the draws `picks` names, from 0.
class _Draws implements Random {
  _Draws(this.picks);
  final bool Function(int n) picks;
  int _n = 0;

  @override
  int nextInt(int max) => picks(_n++) ? 0 : 1;
  @override
  bool nextBool() => throw UnimplementedError();
  @override
  double nextDouble() => throw UnimplementedError();
}

// Counts the turns of the event loop with a zero timer that sets itself again. Zero timers run in
// the order they were set, so the count does not depend on the machine's speed.
class _Turns {
  _Turns([this.onTurn]) {
    _next();
  }
  final void Function()? onTurn;
  int count = 0;
  bool _on = true;

  void _next() => Timer(Duration.zero, () {
        if (!_on) return;
        count++;
        onTurn?.call();
        _next();
      });

  void stop() => _on = false;
}

// The longest wait between two ticks of a 5 ms timer, up to stop().
class _Gaps {
  _Gaps() {
    _timer = Timer.periodic(const Duration(milliseconds: 5), (_) => _mark());
  }
  late final Timer _timer;
  final Stopwatch _since = Stopwatch()..start();
  int longestMs = 0;

  void _mark() {
    longestMs = max(longestMs, _since.elapsedMilliseconds);
    _since.reset();
  }

  void stop() {
    if (!_timer.isActive) return;
    _mark();
    _timer.cancel();
  }
}

void main() {
  void needsLib() => expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
      reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');

  group('A:', () {
    setUpAll(needsLib);

    // Follows the 40 blocks twice, in place and with hashOff; the heights hashed, in order.
    Future<({List<int> inPlace, List<int> off})> both(QrWorkPolicy Function() work) async {
      final inPlace = <int>[], off = <int>[];
      final plain = _sync((h) {
        inPlace.add(_heightOf(h));
        return _digest(h);
      });
      final a = await plain.follow(_Node(40), work: work());
      expect(a.ok, isTrue, reason: a.reason);
      final moved = _sync(_neverHere, (h) async {
        off.add(_heightOf(h));
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return _digest(h);
      });
      final b = await moved.follow(_Node(40), work: work());
      expect(b.ok, isTrue, reason: b.reason);
      expect(moved.ledger.height, 40);
      return (inPlace: inPlace, off: off);
    }

    test('with hashOff the follow never hashes on its own isolate', () async {
      final got = await both(QrWorkPolicy.every);
      expect(got.inPlace, [for (var h = 1; h <= 40; h++) h]);
      expect(got.off, got.inPlace);
    });

    test('with hashOff a sampled follow hashes the same headers: each header is drawn once', () async {
      // Every third draw picks its header; the tip is far off, so none is hashed for being recent.
      final got = await both(() => QrWorkPolicy.sample(tipHeight: 1000, random: _Draws((n) => n % 3 == 2)));
      expect(got.inPlace, [for (var h = 3; h <= 40; h += 3) h]);
      expect(got.off, got.inPlace);
    });

    test('with hashOff a trusted node costs no hash', () async {
      final got = await both(QrWorkPolicy.trustedNode);
      expect(got.inPlace, isEmpty);
      expect(got.off, isEmpty);
    });
  });

  group('B:', () {
    setUpAll(needsLib);

    test('the event loop turns while headers are hashed', () async {
      final turns = _Turns();
      addTearDown(turns.stop);
      final at = <int>[];
      final sync = _sync(_neverHere, (h) async {
        at.add(turns.count);
        await Future<void>.delayed(Duration.zero);
        return _digest(h);
      });
      final r = await sync.follow(_Node(16), work: QrWorkPolicy.every());
      expect(r.ok, isTrue, reason: r.reason);
      expect(at, hasLength(16));
      for (var i = 1; i < at.length; i++) {
        expect(at[i], greaterThan(at[i - 1]), reason: 'no turn between hash $i and hash ${i + 1}');
      }

      // Hashed in place, a range gives no turn at all.
      final held = <int>[];
      final plain = _sync((h) {
        held.add(turns.count);
        return _digest(h);
      });
      expect((await plain.follow(_Node(16), work: QrWorkPolicy.every())).ok, isTrue);
      expect(held, hasLength(16));
      expect(held.toSet(), hasLength(1));
    });

    // The one case that reads the clock. The bounds are wide: 16 hashes of 20 ms hold the loop
    // for 320 ms or more in place, and off the isolate no single wait may reach 100 ms.
    test('a slow hash holds the event loop in place, and not when it runs on another isolate', () async {
      const n = 16;
      final inPlace = _Gaps();
      addTearDown(inPlace.stop);
      final a = await _sync(_slowDigest).follow(_Node(n), work: QrWorkPolicy.every());
      inPlace.stop();
      expect(a.ok, isTrue, reason: a.reason);
      expect(inPlace.longestMs, greaterThanOrEqualTo(n * _slowMs));

      final off = _Gaps();
      addTearDown(off.stop);
      var hashed = 0;
      final sync = _sync(_neverHere, (h) async {
        final d = await qrHashOffUiWith(_slowDigest, h);
        // Only the hashing is measured: the blocks of the range are read after its last hash.
        if (++hashed == n) off.stop();
        return d;
      });
      final b = await sync.follow(_Node(n), work: QrWorkPolicy.every());
      expect(b.ok, isTrue, reason: b.reason);
      expect(hashed, n);
      expect(off.longestMs, lessThan(100));
    });
  });

  group('C:', () {
    setUpAll(needsLib);

    // The hash of header 5 is `bad`: the reason is the same in place and off the isolate, the
    // check stops there, and nothing of the range is read.
    for (final (name, bad, reason) in [
      ('no hash', () => null, 'pow_error'),
      ('an all-zero hash', () => Uint8List(32), 'pow_error'),
      ('a hash that does not meet the work', _noWork, 'block_work'),
    ]) {
      test('$name is refused with $reason, with hashOff as without', () async {
        final seen = <int>[];
        Uint8List? answer(Uint8List h) {
          seen.add(_heightOf(h));
          return _heightOf(h) == 5 ? bad() : _digest(h);
        }

        for (final sync in [_sync(answer), _sync(_neverHere, (h) async => answer(h))]) {
          seen.clear();
          final r = await sync.follow(_Node(20), work: QrWorkPolicy.every());
          expect(r.ok, isFalse);
          expect(r.reason, reason);
          expect(seen, [1, 2, 3, 4, 5]);
          expect(sync.ledger.height, 0);
        }
      });
    }

    test('a sampled header without its work is refused with hashOff: its digest is judged, not drawn again', () async {
      for (final sync in [_sync((_) => _noWork()), _sync(_neverHere, (_) async => _noWork())]) {
        // Only the first draw picks its header.
        final r = await sync.follow(_Node(20), work: QrWorkPolicy.sample(tipHeight: 1000, random: _Draws((n) => n == 0)));
        expect(r.ok, isFalse);
        expect(r.reason, 'block_work');
        expect(sync.ledger.height, 0);
      }
    });

    test('a header with a wrong prev link is refused before its hash, which is never asked for', () async {
      final seen = <int>[];
      final sync = _sync(_neverHere, (h) async {
        seen.add(_heightOf(h));
        return _digest(h);
      });
      final r = await sync.follow(_Node(20, badPrevAt: 5), work: QrWorkPolicy.every());
      expect(r.ok, isFalse);
      expect(r.reason, 'header_prev');
      expect(seen, [1, 2, 3, 4]);
      expect(sync.ledger.height, 0);
    });
  });

  group('D:', () {
    setUpAll(needsLib);

    // The node is trusted here, so no hash plays a part.
    test('between the blocks of a range the event loop turns', () async {
      final sync = _sync(_neverHere);
      final heights = <int>{};
      final turns = _Turns(() => heights.add(sync.ledger.height));
      addTearDown(turns.stop);
      final r = await sync.follow(_Node(32), work: QrWorkPolicy.trustedNode());
      turns.stop();
      expect(r.ok, isTrue, reason: r.reason);
      expect(sync.ledger.height, 32);
      expect(heights.where((h) => h > 0 && h < 32).length, greaterThan(8), reason: 'heights seen: $heights');
    });

    test('one new block at the tip is read without a timer', () async {
      final sync = _sync(_neverHere);
      final node = _Node(20);
      expect((await sync.follow(node, work: QrWorkPolicy.trustedNode())).ok, isTrue);
      node.upTo = 21;
      var timers = 0;
      // The stand-in node sets no timer, so any timer set in this zone is the follow's own.
      final r = await runZoned(
        () => sync.follow(node, work: QrWorkPolicy.trustedNode()),
        zoneSpecification: ZoneSpecification(createTimer: (self, parent, zone, duration, f) {
          timers++;
          return parent.createTimer(zone, duration, f);
        }),
      );
      expect(r.ok, isTrue, reason: r.reason);
      expect(sync.ledger.height, 21);
      expect(timers, 0);
    });
  });

  group('E:', () {
    Uint8List header(int tag) => Uint8List(qrHeaderLen)..fillRange(0, qrHeaderLen, tag);

    test('a hash on another isolate is the same digest', () async {
      for (final tag in [1, 2, 3]) {
        expect(await qrHashOffUiWith(_digest, header(tag)), _digest(header(tag)));
      }
    });

    test('two hashes asked for at once complete in the order asked', () async {
      final order = <String>[];
      // The first is the slow one: run side by side, the second would be done before it.
      final first = qrHashOffUiWith(_slowDigest, header(1)).then((d) {
        order.add('first');
        return d;
      });
      final second = qrHashOffUiWith(_digest, header(2)).then((d) {
        order.add('second');
        return d;
      });
      expect(await Future.wait([first, second]), [_digest(header(1)), _digest(header(2))]);
      expect(order, ['first', 'second']);
    });
  });
}
