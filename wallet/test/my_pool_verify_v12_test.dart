// C-820 item 5 (owner ruling): "The wallet needs to know for sure that the
// pool offering the hook IS the pool they are on."
//
// My pool asks the pool's challenge through the wallet's guarded miner stats
// client and takes the pool only when it names the host the user set
// (poolHost). The miner stats session signs only that host and refuses a pool
// that names another. Nothing is matched against a public miner list (the
// pool's public answer has none).
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/mine_view_key.dart';
import 'package:shear_wallet/miner_stats.dart';
import 'package:shear_wallet/pool_self_check.dart';
import 'package:shear_wallet/pool_setting.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_request_guard.dart';

const _set = 'https://pool.example';
const _host = 'pool.example';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

/// A pool on the other end of the guarded post. [names] is the host its
/// challenge says it is (null: it says none). Every request is checked by
/// the request guard as the real client does before it dials.
class _Pool {
  _Pool({this.names = _host, this.tag});
  final String? names;
  final String? tag;
  final bases = <String>[];
  final calls = <(String, Map<String, dynamic>, MinerStatsConsent)>[];
  final _ch = <String>{};
  final _rng = Random.secure();
  String? signedFor;

  MinerStatsPost postFor(String base) {
    bases.add(base);
    return (consent, route, body, {session}) async {
      final target = Uri.parse('$base$route');
      final refused = requestRefusal(
        method: 'POST',
        uri: target,
        host: minerStatsHost(base, target),
        identifiers: const [],
        remoteWarningSeen: false,
        body: jsonEncode(body),
        headers: session == null ? null : {kMinerStatsSessionHeader: session},
        minerStats: consent,
      );
      if (refused != null) throw RequestRefused(refused);
      calls.add((route, body, consent));
      if (route == kMinerStatsChallengeRoute) {
        final c = _hex(List<int>.generate(32, (_) => _rng.nextInt(256)));
        _ch.add(c);
        return {
          'ok': true,
          'challenge': c,
          'poolFeeDest': 'ssa1fee',
          'poolFee': '1%',
          if (names != null) 'poolHost': names,
        };
      }
      if (route == kMinerStatsReadRoute) {
        return {'ok': true, 'tag': tag, 'connected': true};
      }
      final ch = body['challenge'] as String;
      if (!_ch.remove(ch)) return {'ok': false, 'reason': 'private'};
      final d = verifyMineViewDelegation(_unhex(body['deleg'] as String), kBookMagic);
      final sig = _unhex(body['sig'] as String);
      if (d != null &&
          verifyMineViewWallet(d.viewPub, sig, kMineViewActionSession, kBookMagic, 'ssa1fee', body['tag'] as String,
              _unhex(ch), origin: _host)) {
        signedFor = _host;
        return {'ok': true, 'session': 'cd' * 32, 'expiresInMs': 900000};
      }
      if (d != null &&
          verifyMineViewWallet(d.viewPub, sig, kMineViewActionSession, kBookMagic, 'ssa1fee', body['tag'] as String,
              _unhex(ch))) {
        signedFor = '';
      }
      return {'ok': false, 'reason': 'private'};
    };
  }
}

Future<bool> _yes() async => true;

void main() {
  group('My pool proves the pool is the host the user set', () {
    test('a pool whose challenge names another host did not prove it', () async {
      final pool = _Pool(names: 'relay.example');
      final got = await loadPoolSelfCheck(poolAddress: _set, postFor: pool.postFor, askRemoteConsent: _yes);
      expect(got.wording, 'This pool did not prove it is pool.example.');
      expect(got.host, isNull);
      expect(got.fee, isNull, reason: 'no fee is shown for a pool that did not prove itself');
    });

    test('a pool that names no host did not prove it; a refused challenge neither', () async {
      final silent = _Pool(names: null);
      expect((await loadPoolSelfCheck(poolAddress: _set, postFor: silent.postFor, askRemoteConsent: _yes)).wording,
          'This pool did not prove it is pool.example.');
      Future<Map<String, dynamic>> closed(MinerStatsConsent c, String r, Map<String, dynamic> b, {String? session}) async =>
          {'ok': false, 'reason': 'private'};
      expect((await loadPoolSelfCheck(poolAddress: _set, postFor: (_) => closed, askRemoteConsent: _yes)).wording,
          'This pool did not prove it is pool.example.');
    });

    test('a pool that names the configured host is verified, with its fee', () async {
      final pool = _Pool();
      final got = await loadPoolSelfCheck(poolAddress: 'Pool.Example', postFor: pool.postFor, askRemoteConsent: _yes);
      expect(got.wording, 'Pool verified as pool.example. Pool fee 1%.');
      expect(got.host, _host);
      expect(got.fee, '1%');
      expect(pool.bases, [_set], reason: 'no scheme reads as https; only the configured host is asked');
    });

    test('the check is one guarded challenge for a random tag: no dest, no wallet tag, no session', () async {
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.miningDest(id.address, paymentCode: id.paymentCode)!;
      final pool = _Pool();
      await loadPoolSelfCheck(poolAddress: _set, postFor: pool.postFor, askRemoteConsent: _yes);
      expect(pool.calls.map((c) => c.$1).toList(), [kMinerStatsChallengeRoute]);
      final sent = pool.calls.single;
      expect(sent.$2.keys.toList(), ['tag']);
      expect(sent.$2['tag'], matches(RegExp(r'^m[0-9a-f]{8}$')));
      expect(sent.$2['tag'], isNot(minerTagOfDest(dest)));
      expect(jsonEncode(sent.$2).contains(dest), isFalse);
      // The check's consent opens the challenge only.
      final c = sent.$3;
      for (final route in [kMinerStatsSessionRoute, kMinerStatsRevokeRoute]) {
        expect(
          requestRefusal(
            method: 'POST',
            uri: Uri.parse('$_set$route'),
            host: HostClass.poolHost,
            identifiers: const [],
            remoteWarningSeen: true,
            body: jsonEncode({'tag': c.tag, 'deleg': 'ab' * 128, 'challenge': 'cd' * 32, 'sig': 'ef' * 64}),
            minerStats: c,
          ),
          'consent',
          reason: route,
        );
      }
      expect(
        requestRefusal(
          method: 'POST',
          uri: Uri.parse('$_set$kMinerStatsReadRoute'),
          host: HostClass.poolHost,
          identifiers: const [],
          remoteWarningSeen: true,
          body: jsonEncode({'tag': c.tag}),
          headers: {kMinerStatsSessionHeader: '0' * 64},
          minerStats: c,
        ),
        'consent',
      );
    });

    test('a public answer with no miners list never reads "not in the public list"', () async {
      // What /api/pool/public answers now: { ok, poolFee } and no miner rows.
      Future<Map<String, dynamic>> publicOnly(MinerStatsConsent c, String r, Map<String, dynamic> b,
              {String? session}) async =>
          {'ok': true, 'poolFee': '1%'};
      final got = await loadPoolSelfCheck(poolAddress: _set, postFor: (_) => publicOnly, askRemoteConsent: _yes);
      expect(got.wording.contains('public list'), isFalse, reason: got.wording);
      expect(got.wording, 'This pool did not prove it is pool.example.');
    });

    test('a cleartext public address or a declined remote warning sends nothing', () async {
      final pool = _Pool();
      final clear = await loadPoolSelfCheck(poolAddress: 'http://pool.example', postFor: pool.postFor, askRemoteConsent: _yes);
      expect(clear.wording, kMyPoolBadAddress);
      final declined =
          await loadPoolSelfCheck(poolAddress: _set, postFor: pool.postFor, askRemoteConsent: () async => false);
      expect(declined.wording, kMyPoolNoConsent);
      final unasked = await loadPoolSelfCheck(poolAddress: _set, postFor: pool.postFor);
      expect(unasked.wording, kMyPoolNoConsent);
      expect(pool.bases, isEmpty);
      expect(pool.calls, isEmpty);
    });

    testWidgets('My pool shows not set, then verified or not proved; it keeps its keys', (tester) async {
      var names = 'relay.example';
      final pools = <_Pool>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MyPoolSetting(
            initialAddress: '',
            askRemoteConsent: _yes,
            postFor: (base) {
              final p = _Pool(names: names);
              pools.add(p);
              return p.postFor(base);
            },
          ),
        ),
      ));
      expect(find.text('Pool not set'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('my-pool-address')), _set);
      await tester.tap(find.byKey(const Key('my-pool-check')));
      await tester.pumpAndSettle();
      expect(find.text('This pool did not prove it is pool.example.'), findsOneWidget);
      names = _host;
      await tester.tap(find.byKey(const Key('my-pool-check')));
      await tester.pumpAndSettle();
      expect(find.text('Pool verified as pool.example. Pool fee 1%.'), findsOneWidget);
      expect(find.byKey(const Key('my-pool-status')), findsOneWidget);
      expect(find.textContaining('public list'), findsNothing);
      expect(pools.expand((p) => p.calls).map((c) => c.$1).toSet(), {kMinerStatsChallengeRoute});
    });
  });

  group('the miner stats session signs only the host the user set', () {
    ({ShearLedger ledger, ShearIdentity id, String tag, Uint8List key}) wallet() {
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final tag = minerTagOfDest(ledger.miningDest(id.address, paymentCode: id.paymentCode)!);
      final key = ledger.miningViewKey(kBookMagic, id.address, paymentCode: id.paymentCode)!;
      return (ledger: ledger, id: id, tag: tag, key: key);
    }

    test('a pool that names another host gets no signed answer', () async {
      final w = wallet();
      final pool = _Pool(names: 'relay.example', tag: w.tag);
      final s = MinerStatsSession(
        consent: MinerStatsConsent.userOpened(w.tag),
        statsKey: w.key,
        book: kBookMagic,
        post: pool.postFor(_set),
        poolBase: _set,
      );
      await expectLater(
        s.read(),
        throwsA(isA<MinerStatsFailure>().having((e) => e.reason, 'reason', kMinerStatsWrongPool)),
      );
      expect(pool.calls.map((c) => c.$1).toList(), [kMinerStatsChallengeRoute], reason: 'nothing signed is sent');
    });

    test('a pool that names the set host gets an answer bound to that host', () async {
      final w = wallet();
      final pool = _Pool(tag: w.tag);
      final s = MinerStatsSession(
        consent: MinerStatsConsent.userOpened(w.tag),
        statsKey: w.key,
        book: kBookMagic,
        post: pool.postFor(_set),
        poolBase: _set,
      );
      final got = await s.read();
      expect(got['tag'], w.tag);
      expect(pool.signedFor, _host);
    });

    test('with no pool host the session sends nothing and never signs an empty host', () async {
      final w = wallet();
      final pool = _Pool(tag: w.tag);
      final s = MinerStatsSession(
        consent: MinerStatsConsent.userOpened(w.tag),
        statsKey: w.key,
        book: kBookMagic,
        post: pool.postFor(_set),
      );
      await expectLater(
        s.read(),
        throwsA(isA<MinerStatsFailure>().having((e) => e.reason, 'reason', kMinerStatsWrongPool)),
      );
      expect(pool.calls, isEmpty);
      expect(pool.signedFor, isNull);
    });

    test('the signed host follows the pool rule: lowercase, IPv6 in brackets, port only when not the default', () {
      expect(mineViewOrigin('https://Pool.Example:443'), 'pool.example');
      expect(mineViewOrigin('https://pool.example:8443'), 'pool.example:8443');
      expect(mineViewOrigin('http://127.0.0.1:8088'), '127.0.0.1:8088');
      expect(mineViewOrigin('http://[::1]:8088'), '[::1]:8088');
      expect(provenPoolHost({'poolHost': '[::1]:8088'}, 'http://[::1]:8088'), '[::1]:8088');
      expect(provenPoolHost({'poolHost': '::1:8088'}, 'http://[::1]:8088'), isNull);
    });
  });
}
