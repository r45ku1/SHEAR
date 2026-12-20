// My miner stats on the new chain (C-1159). The new chain's pool tells what it has seen of one
// worker tag at GET /api/miner/<tag> (pool/src/shear_http.js); it has no challenge, session or
// stats-key route. The wallet asks for its own worker tag and shows the pool's row. Nothing is
// asked before the wallet has a worker tag, a pool address and the user's yes to the pool seeing
// this device's address.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';

const _tag = 'A1b2C3d4E5f6G7h8I9j0K_-z';
const _row = <String, dynamic>{
  'ok': true,
  'tag': _tag,
  'connected': true,
  'connections': 2,
  'hashrate': 1234.5,
  'accepted': 77,
  'stale': 3,
  'refused': 1,
  'blocks': 4,
  'blocksSession': 4,
  'firstSeen': 1,
  'lastSeen': 2,
  'since': 0,
};

void main() {
  test('the wallet asks the pool for its own worker tag at the new chain\'s route, and for nothing else', () {
    expect(qrMinerStatsUri('pool.shear.digital', _tag).toString(), 'https://pool.shear.digital/api/miner/$_tag');
    expect(qrMinerStatsUri('https://pool.example:8443/', _tag).toString(), 'https://pool.example:8443/api/miner/$_tag');
    expect(qrMinerStatsUri('http://127.0.0.1:3000', _tag).toString(), 'http://127.0.0.1:3000/api/miner/$_tag');
    // Plain http to a public host, a path, a query, a tag that is not a worker tag: no request.
    expect(qrMinerStatsUri('http://pool.shear.digital', _tag), isNull);
    expect(qrMinerStatsUri('https://pool.shear.digital/x', _tag), isNull);
    expect(qrMinerStatsUri('https://pool.shear.digital?a=1', _tag), isNull);
    expect(qrMinerStatsUri('', _tag), isNull);
    // What the pool takes as a worker name (crypto/qr/miner_login.js): never an address, never key-like.
    for (final bad in ['', '$_tag/..', 'she1qqqqqqqqqqqqqqqqqqqqqqq', 'a b', '${_tag}x' * 4, '0123456789abcdef0123456789ABCDEF']) {
      expect(qrMinerStatsUri('pool.shear.digital', bad), isNull, reason: bad);
    }
  });

  test('on the public testnet a wallet with no pool set asks the public pool; a pool the user set always wins', () {
    expect(qrEffectivePool('', publicNetwork: true), 'https://pool.shear.digital');
    expect(qrEffectivePool('  ', publicNetwork: true), 'https://pool.shear.digital');
    expect(qrEffectivePool('my.pool.example', publicNetwork: true), 'my.pool.example');
    expect(qrEffectivePool('', publicNetwork: false), '');
  });

  test('the rows are the pool\'s own figures; a figure the pool did not send reads not available', () {
    expect(qrMinerStatsRows(_row), [
      ('Worker tag', _tag),
      ('Connected', 'yes'),
      ('Miners connected', '2'),
      ('Hashrate', '1.23 kR/s'),
      ('Accepted shares', '77'),
      ('Stale shares', '3'),
      ('Refused shares', '1'),
      ('Blocks found', '4'),
    ]);
    final thin = qrMinerStatsRows(const {'ok': true, 'tag': _tag, 'connected': false});
    expect(thin[1], ('Connected', 'no'));
    expect(thin[3], ('Hashrate', kQrMinerStatsNotAvailable));
    expect(thin[4], ('Accepted shares', kQrMinerStatsNotAvailable));
  });

  Future<List<Uri>> pump(
    WidgetTester tester, {
    String tag = _tag,
    String pool = 'pool.shear.digital',
    bool consent = true,
    Future<bool> Function()? ask,
    required Future<QrMinerStatsAnswer> Function(Uri uri) fetch,
  }) async {
    final asked = <Uri>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: QrMinerStats(
            workerTag: tag,
            poolAddress: pool,
            remoteConsent: consent,
            askRemoteConsent: ask,
            fetch: (uri) {
              asked.add(uri);
              return fetch(uri);
            },
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    return asked;
  }

  String state(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('qr-miner-stats-state'))).data!;

  testWidgets('with a worker tag and a pool the panel shows the pool\'s row, and reads it again on its own', (tester) async {
    final asked = await pump(tester, fetch: (_) async => const QrMinerStatsAnswer(200, _row));
    expect(asked.single.toString(), 'https://pool.shear.digital/api/miner/$_tag');
    expect(state(tester), kQrMinerStatsLive);
    expect(tester.widget<Text>(find.byKey(const Key('qr-miner-stats-Accepted shares'))).data, '77');
    expect(tester.widget<Text>(find.byKey(const Key('qr-miner-stats-Hashrate'))).data, '1.23 kR/s');
    await tester.pump(kQrMinerStatsRefresh);
    await tester.pump();
    expect(asked.length, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(kQrMinerStatsRefresh * 3);
    expect(asked.length, 2, reason: 'nothing is read once the panel is gone');
  });

  testWidgets('a tag the pool has not seen, a pool that does not answer, and an answer for another tag each have a plain line', (tester) async {
    await pump(tester, fetch: (_) async => const QrMinerStatsAnswer(404, {'ok': false, 'reason': 'unknown_miner'}));
    expect(state(tester), kQrMinerStatsUnknown);
    expect(find.byKey(const Key('qr-miner-stats-Accepted shares')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, fetch: (_) async => throw TimeoutException('no answer'));
    expect(state(tester), kQrMinerStatsNoPoolAnswer);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, fetch: (_) async => const QrMinerStatsAnswer(200, {'ok': true, 'tag': 'someone-else', 'accepted': 5}));
    expect(state(tester), kQrMinerStatsNoPoolAnswer, reason: 'a row for another tag is not shown as this wallet\'s');
    expect(find.byKey(const Key('qr-miner-stats-Accepted shares')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, fetch: (_) async => const QrMinerStatsAnswer(502, null));
    expect(state(tester), kQrMinerStatsNoPoolAnswer);
  });

  testWidgets('nothing is asked without a worker tag, a pool address, or the user\'s yes', (tester) async {
    var asked = await pump(tester, tag: '', fetch: (_) async => const QrMinerStatsAnswer(200, _row));
    expect(asked, isEmpty);
    expect(state(tester), kQrMinerStatsNoTag);
    await tester.pumpWidget(const SizedBox());
    asked = await pump(tester, pool: '', fetch: (_) async => const QrMinerStatsAnswer(200, _row));
    expect(asked, isEmpty);
    expect(state(tester), kQrMinerStatsNoPool);
    await tester.pumpWidget(const SizedBox());
    asked = await pump(tester, pool: 'http://pool.shear.digital', fetch: (_) async => const QrMinerStatsAnswer(200, _row));
    expect(asked, isEmpty);
    expect(state(tester), kQrMinerStatsBadPool);
    await tester.pumpWidget(const SizedBox());
    var yes = false;
    asked = await pump(tester, consent: false, ask: () async => yes, fetch: (_) async => const QrMinerStatsAnswer(200, _row));
    expect(asked, isEmpty);
    expect(state(tester), kQrMinerStatsConsent);
    await tester.tap(find.byKey(const Key('qr-miner-stats-consent')));
    await tester.pump();
    await tester.pump();
    expect(asked, isEmpty, reason: 'the user said no');
    yes = true;
    await tester.tap(find.byKey(const Key('qr-miner-stats-consent')));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(asked.length, 1);
    expect(state(tester), kQrMinerStatsLive);
  });

  // Lanes C-1161, nit. Each change of what is asked starts anew: an answer to an earlier
  // question is dropped, and it does not hold back the read for the new one.
  testWidgets('a slow answer for a tag the panel no longer shows never paints over the newer one', (tester) async {
    final other = '${_tag.substring(0, _tag.length - 1)}${_tag.endsWith('a') ? 'b' : 'a'}';
    final slow = Completer<QrMinerStatsAnswer>();
    Future<QrMinerStatsAnswer> fetch(Uri uri) => uri.path.endsWith(other) ? slow.future : Future.value(const QrMinerStatsAnswer(200, _row));
    await pump(tester, tag: other, fetch: fetch);
    expect(state(tester), kQrMinerStatsOpening);
    final asked = await pump(tester, tag: _tag, fetch: fetch);
    expect(asked.length, 1, reason: 'the new tag is asked for at once, not after the slow answer');
    expect(state(tester), kQrMinerStatsLive);
    slow.complete(QrMinerStatsAnswer(200, {'ok': true, 'tag': other, 'accepted': 1}));
    await tester.pump();
    await tester.pump();
    expect(state(tester), kQrMinerStatsLive, reason: 'the old answer is dropped');
  });
}
