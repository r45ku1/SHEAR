// C-812a: a pool URL on My miner stats. The signed session and the consent
// gate stay. Nothing is sent before the remote-host warning is accepted.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/miner_stats.dart';
import 'package:shear_wallet/miner_stats_tab.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_request_guard.dart';
import 'package:shear_wallet/shear_read_sync.dart';

void main() {
  tearDown(() {
    debugMinerStatsPost = null;
    debugMinerStatsPoolBase = null;
  });

  test('a typed pool url is the miner stats host and a public cleartext url is not', () {
    expect(parseMinerPoolUrl('https://pool.example'), 'https://pool.example');
    expect(parseMinerPoolUrl('https://pool.example/'), 'https://pool.example');
    expect(parseMinerPoolUrl('http://10.1.2.3:8088'), 'http://10.1.2.3:8088');
    expect(parseMinerPoolUrl(''), isNull);
    expect(parseMinerPoolUrl('http://pool.example'), isNull);
    expect(parseMinerPoolUrl('https://user@pool.example'), isNull);
    expect(parseMinerPoolUrl('https://pool.example/api'), isNull);
    const base = 'https://pool.example';
    final uri = Uri.parse('$base$kMinerStatsChallengeRoute');
    const tag = 'm1234abcd';
    final consent = MinerStatsConsent.userOpened(tag);
    expect(minerStatsHost(base, uri), HostClass.poolHost);
    expect(
      requestRefusal(
        method: 'POST',
        uri: uri,
        host: minerStatsHost(base, uri),
        identifiers: const [],
        remoteWarningSeen: false,
        body: jsonEncode({'tag': tag}),
        minerStats: consent,
      ),
      isNull,
    );
    expect(
      requestRefusal(
        method: 'POST',
        uri: uri,
        host: hostClassOf(uri.toString()),
        identifiers: const [],
        remoteWarningSeen: false,
        body: jsonEncode({'tag': tag}),
        minerStats: consent,
      ),
      'pool_route',
    );
  });

  testWidgets('a typed pool url is where the signed session goes, and nothing is sent before consent', (tester) async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seen = <String>[];
    debugMinerStatsPost = (consent, route, body, {session}) async {
      final base = debugMinerStatsPoolBase;
      final target = Uri.parse('$base$route');
      final refused = requestRefusal(
        method: 'POST',
        uri: target,
        host: minerStatsHost(base!, target),
        identifiers: const [],
        remoteWarningSeen: false,
        body: jsonEncode(body),
        headers: session == null ? null : {kMinerStatsSessionHeader: session},
        minerStats: consent,
      );
      expect(refused, isNull, reason: route);
      seen.add(route);
      if (route == kMinerStatsChallengeRoute) {
        // C-820 item 5: the pool names the host the wallet set.
        return {'ok': true, 'challenge': 'ab' * 32, 'poolFeeDest': 'ssa1fee', 'poolHost': 'pool.example'};
      }
      if (route == kMinerStatsSessionRoute) {
        return {'ok': true, 'session': 'cd' * 32, 'expiresInMs': 900000};
      }
      return {'ok': true, 'tag': consent.tag, 'connected': true};
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MinerStatsTab(
          ledger: ledger,
          ident: id,
          remoteConsent: false,
          askRemoteConsent: () async => true,
        ),
      ),
    ));
    expect(find.byKey(const Key('miner-stats-pool')), findsOneWidget);
    expect(find.byKey(const Key('miner-stats-consent')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('miner-stats-pool')), 'https://pool.example');
    expect(seen, isEmpty);
    await tester.tap(find.byKey(const Key('miner-stats-consent')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(debugMinerStatsPoolBase, 'https://pool.example');
    expect(seen, [kMinerStatsChallengeRoute, kMinerStatsSessionRoute, kMinerStatsReadRoute]);
  });

  testWidgets('a pool url that is not a url sends nothing', (tester) async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    var posts = 0;
    debugMinerStatsPost = (consent, route, body, {session}) async {
      posts += 1;
      return {'ok': false};
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MinerStatsTab(
          ledger: ledger,
          ident: id,
          remoteConsent: false,
          askRemoteConsent: () async => true,
        ),
      ),
    ));
    await tester.enterText(find.byKey(const Key('miner-stats-pool')), 'not a url');
    await tester.tap(find.byKey(const Key('miner-stats-consent')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(posts, 0);
    expect(find.text(kMinerStatsPoolUrlState), findsOneWidget);
  });

  test('miner stats do not dial the public pool when no pool url is set', () {
    final ledger = ShearLedger();
    expect(minerStatsPoolBase(ledger), isNot(kPublicPoolHttp));
    expect(minerStatsPoolBase(ledger), isEmpty);
  });

  testWidgets('opening miner stats with no pool url sends nothing', (tester) async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    var posts = 0;
    debugMinerStatsPost = (consent, route, body, {session}) async {
      posts += 1;
      return {'ok': false};
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MinerStatsTab(
          ledger: ledger,
          ident: id,
          remoteConsent: true,
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(posts, 0);
    expect(debugMinerStatsPoolBase, isNot(kPublicPoolHttp));
    expect(find.text(kMinerStatsNeedPoolState), findsOneWidget);
  });
}
