// The worker tag a wallet looks for its mined shares under (C-1237). Its default is made from
// the seed and the network's name by a one-way hash, so a new install or a restore on another
// device has the same tag and picks the shares up again with nothing to do. A miner that already
// runs under another tag is attached by pasting that tag. The pool sees the tag; it cannot go
// from it to the seed, and a pool of one network cannot match it with a pool of another.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show v13RandomWorkerTag;
import 'package:shear_wallet/qr/qr_share_pickup_flux.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_worker_tag.dart';

Uint8List _seed(int fill) => Uint8List.fromList(List.filled(32, fill));
const _net = 'shear-testnet-q1';

/// A source of numbers that first spells a tag no pool takes, then counts on.
class _Spelled implements math.Random {
  _Spelled(this._first);
  final List<int> _first;
  int _i = 0;
  @override
  int nextInt(int max) => _i < _first.length ? _first[_i++] : (_i++ * 7) % max;
  @override
  bool nextBool() => false;
  @override
  double nextDouble() => 0;
}

void main() {
  test('the default tag is made from the seed and the network: the same on every device, 24 pool characters', () {
    // SHA-384('shear worker tag v1' 00 network 00 counter seed), six bits of each of the first 24 bytes.
    expect(qrSeedWorkerTag(_seed(0x11), network: _net), 'eWuV7m0OxD2Dc4tjCKfhfvo-');
    expect(qrSeedWorkerTag(_seed(0x22), network: _net), '_e8sH-FMRPA6PeTp96kWU_nP');
    expect(qrSeedWorkerTag(_seed(0x11), network: 'shear-mainnet-q1'), 'sh8cPLr2vhNMWA3wlKvQb2ve', reason: 'another network, another tag');
    expect(qrSeedWorkerTag(_seed(0x22), network: 'shear-mainnet-q1'), 'GUFgCbJsX11oir8cZdcgoE5D');
    for (var fill = 0; fill < 64; fill++) {
      final tag = qrSeedWorkerTag(_seed(fill), network: _net);
      expect(tag, qrSeedWorkerTag(_seed(fill), network: _net), reason: 'the same seed gives the same tag');
      expect(RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(tag), isTrue, reason: tag);
      expect(qrWorkerTagOk(tag), isTrue, reason: 'a pool takes it');
    }
    expect({for (var fill = 0; fill < 64; fill++) qrSeedWorkerTag(_seed(fill), network: _net)}, hasLength(64), reason: 'another seed, another tag');
    expect(() => qrSeedWorkerTag(Uint8List(31), network: _net), throwsA(anything));
    expect(() => qrSeedWorkerTag(_seed(1), network: ''), throwsA(anything));
  });

  test('the tag the wallet uses: the one the user set, else the seed\'s own', () {
    final own = qrSeedWorkerTag(_seed(0x11), network: _net);
    expect(qrEffectiveWorkerTag(set: '', own: own), own);
    expect(qrEffectiveWorkerTag(set: 'A1H33P8sPH3mJUx-kyL42MMa', own: own), 'A1H33P8sPH3mJUx-kyL42MMa');
    expect(qrEffectiveWorkerTag(set: '', own: ''), '', reason: 'no wallet unlocked, no tag');
    expect(qrEffectiveWorkerTag(set: 'she1qxz768sal0h2n6', own: own), own, reason: 'a set text no pool takes is not used');
  });

  test('a random tag is always one a pool takes', () {
    // 'she1' in the alphabet: s=44 h=33 e=30 1=53. The first draw spells an address start.
    final tag = v13RandomWorkerTag(_Spelled([44, 33, 30, 53]));
    expect(qrWorkerTagOk(tag), isTrue, reason: tag);
    expect(tag, hasLength(24));
    expect(qrWorkerTagOk(v13RandomWorkerTag(math.Random.secure())), isTrue);
  });

  Future<void> pump(WidgetTester tester,
          {required String tag, required String ownTag, required List<String> sets, required List<String> calls, bool fail = false}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: QrWorkerTagSection(
                tag: tag,
                ownTag: ownTag,
                onSet: (t) async {
                  if (fail) throw StateError('session_locked');
                  sets.add(t);
                },
                onNew: () async => calls.add('new'),
                onOwn: () async => calls.add('own'),
              ),
            ),
          ),
        ),
      );

  testWidgets('a miner\'s existing tag is pasted and taken; a text no pool takes is refused', (tester) async {
    final sets = <String>[], calls = <String>[];
    final own = qrSeedWorkerTag(_seed(0x11), network: _net);
    await pump(tester, tag: own, ownTag: own, sets: sets, calls: calls);
    expect(tester.widget<SelectableText>(find.byKey(const Key('qr-worker-tag'))).data, own);
    expect(find.byKey(const Key('qr-worker-tag-own')), findsNothing, reason: 'the wallet is on its own tag already');
    expect(find.text(kQrWorkerTagOwn), findsOneWidget, reason: 'what the wallet\'s own tag is, and what a pool learns from it');
    expect(find.text(kQrWorkerTagSet), findsNothing);

    for (final bad in ['', 'she1qxz768sal0h2n6', 'has space', 'a' * 33, '0123456789abcdef0123456789abcdef', 'tag/..']) {
      await tester.enterText(find.byKey(const Key('qr-worker-tag-field')), bad);
      await tester.tap(find.byKey(const Key('qr-worker-tag-set')));
      await tester.pump();
      expect(sets, isEmpty, reason: 'refused: "$bad"');
      expect(tester.widget<Text>(find.byKey(const Key('qr-worker-tag-note'))).data, kQrWorkerTagRefused);
    }

    // Pasted with a stray space and a line end, as a copy from a terminal has them.
    await tester.enterText(find.byKey(const Key('qr-worker-tag-field')), ' A1H33P8sPH3mJUx-kyL42MMa\n');
    await tester.tap(find.byKey(const Key('qr-worker-tag-set')));
    await tester.pump();
    expect(sets, ['A1H33P8sPH3mJUx-kyL42MMa']);
    expect(find.byKey(const Key('qr-worker-tag-note')), findsNothing);
    expect(tester.widget<TextField>(find.byKey(const Key('qr-worker-tag-field'))).controller!.text, isEmpty);
  });

  testWidgets('a tag that could not be saved is said, and the text stays in the field', (tester) async {
    final sets = <String>[];
    final own = qrSeedWorkerTag(_seed(0x11), network: _net);
    await pump(tester, tag: own, ownTag: own, sets: sets, calls: [], fail: true);
    await tester.enterText(find.byKey(const Key('qr-worker-tag-field')), 'rig-01');
    await tester.tap(find.byKey(const Key('qr-worker-tag-set')));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'no failure is left unhandled');
    expect(tester.widget<Text>(find.byKey(const Key('qr-worker-tag-note'))).data, kQrWorkerTagNotSaved);
    expect(tester.widget<TextField>(find.byKey(const Key('qr-worker-tag-field'))).controller!.text, 'rig-01');
  });

  testWidgets('on another tag the wallet says so, offers its own tag back, and a new random one', (tester) async {
    final sets = <String>[], calls = <String>[];
    final own = qrSeedWorkerTag(_seed(0x11), network: _net);
    await pump(tester, tag: 'A1H33P8sPH3mJUx-kyL42MMa', ownTag: own, sets: sets, calls: calls);
    expect(tester.widget<SelectableText>(find.byKey(const Key('qr-worker-tag'))).data, 'A1H33P8sPH3mJUx-kyL42MMa');
    expect(find.text(kQrWorkerTagSet), findsOneWidget, reason: 'a set tag is not made from the seed, and the screen does not say it is');
    expect(find.text(kQrWorkerTagOwn), findsNothing);
    await tester.tap(find.byKey(const Key('qr-worker-tag-own')));
    await tester.tap(find.byKey(const Key('qr-worker-tag-new')));
    await tester.pump();
    expect(calls, ['own', 'new']);
    expect(sets, isEmpty);
  });

  testWidgets('with no wallet unlocked there is no tag and nothing to copy', (tester) async {
    await pump(tester, tag: '', ownTag: '', sets: [], calls: []);
    expect(find.byKey(const Key('qr-worker-tag')), findsNothing);
    expect(find.byKey(const Key('qr-worker-tag-copy')), findsNothing);
  });

  testWidgets('a yes that is taken back stops the miner stats', (tester) async {
    var asked = 0;
    Widget stats(bool yes) => MaterialApp(
          home: Scaffold(
            body: QrMinerStats(
              workerTag: 'rig-01',
              poolAddress: 'https://pool.example',
              remoteConsent: yes,
              askRemoteConsent: () async => false,
              fetch: (_) async {
                asked += 1;
                return const QrMinerStatsAnswer(404, null);
              },
            ),
          ),
        );
    await tester.pumpWidget(stats(true));
    await tester.pump();
    expect(asked, 1);
    await tester.pumpWidget(stats(false));
    await tester.pump();
    await tester.pump(const Duration(seconds: 40));
    expect(asked, 1, reason: 'no pool is asked once the yes is gone');
    expect(find.text(kQrMinerStatsConsent), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('what the screen says of the pickup is true whatever is set', () {
    expect(kQrPickupConsent, contains('mined'), reason: 'the pickup needs the mined answer and the yes to the pool, and says both');
    expect(kQrPickupConsent, contains('pool'));
    expect(kQrPickupConsent.contains('My miner stats'), isFalse);
  });

  test('what the screen says of the tag is true of it', () {
    expect(kQrWorkerTagOwn, contains('every install'), reason: 'the cost is said: a pool can tell the installs of one wallet are one');
    expect(kQrWorkerTagOwn, contains('random'));
    expect(kQrWorkerTagSet.contains('made from your seed'), isFalse);
    expect(kQrWorkerTagSet, contains('shewall.bin'));
    expect(kQrWorkerTagSet, contains('generated'), reason: 'a random tag is shown under this line too');
    expect(kQrWorkerTagSet.contains('by hand'), isFalse);
  });

  test('Flux asks the pool under that tag; the stats only for a wallet that mined or set a tag', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(RegExp(r'workerTag: _fluxTag,').allMatches(src).length, 1, reason: 'the pickup (it has its own yes: the wallet mined)');
    expect(RegExp(r'workerTag: _statsTag,').allMatches(src).length, 1, reason: 'the miner stats');
    expect(src.contains('workerTag: session.fluxWorkerTag'), isFalse);
    // A wallet that never mined and set no tag sends no tag to a pool: the seed's own tag is
    // there for every wallet, and the yes to a public node is not a yes to a pool.
    expect(src, contains("String get _statsTag => session.fluxMined || session.fluxWorkerTag.isNotEmpty ? _fluxTag : '';"));
    expect(src.contains('It is not made from this wallet'), isFalse, reason: 'the old line is no longer true');
    // A pool has its own yes: the yes to a public node says nothing of a worker tag.
    expect(src, contains('remoteConsent: session.fluxPoolAck,'));
    expect(src, contains('final mined = session.fluxMined && session.fluxPoolAck;'));
    expect(src, contains('if (on && !await _askFluxPoolConsent()) return;'));
    expect(kPoolConsentWarning, contains('worker tag'));
    expect(kPoolConsentWarning, contains('IP address'));
    // True of a pool on this device too, and of a pool set later: the yes is the device's.
    expect(kPoolConsentWarning, contains('that is not on this device'));
    expect(kPoolConsentWarning, contains('now or later'));
    expect(kPoolConsentTitle.contains('This pool'), isFalse);
    expect(kQrMinerStatsConsent, contains('that is not on this device'));
    // The own tag is worked out once for a wallet and a network, not on every frame.
    expect(RegExp(r'qrSeedWorkerTag\(').allMatches(src).length, 1);
    // A wallet that had to read its chain again (not for the genesis note) reads its box again.
    expect(src, contains("if (w.startedAgain != null && w.startedAgain != 'qr_state_genesis') session.fluxPickup = null;"));
  });
}
