// A pool that answers the Flux tab (miner stats) in process, for the
// combined-1120 platform walk. The minimum of the _Pool in
// test/miner_stats_tab_test.dart: each wallet answer is checked against the
// request guard and the signed view delegation, as the real pool does.
// Refusals are recorded instead of failing in place, so the walk can report
// them with the step that hit them.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:shear_wallet/mine_view_key.dart';
import 'package:shear_wallet/miner_stats.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_request_guard.dart';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _unhex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

class WalkStatsPool {
  WalkStatsPool(this.tag);
  final String tag;
  final calls = <String>[];
  final refusals = <String>[];
  final _ch = <String>{};
  final _sessions = <String>{};
  final _rng = Random.secure();
  String _rand() => _hex(List<int>.generate(32, (_) => _rng.nextInt(256)));

  /// The host of the pool URL the session was opened for.
  String get _host => mineViewOrigin(debugMinerStatsPoolBase ?? '');

  Future<Map<String, dynamic>> post(MinerStatsConsent consent, String route, Map<String, dynamic> body,
      {String? session}) async {
    final refused = requestRefusal(
      method: 'POST',
      uri: Uri.parse('https://pool.shear.digital$route'),
      host: HostClass.poolHost,
      identifiers: const [],
      remoteWarningSeen: false,
      body: jsonEncode(body),
      headers: session == null ? null : {kMinerStatsSessionHeader: session},
      minerStats: consent,
    );
    if (refused != null) refusals.add('$route: $refused');
    calls.add(route);
    if (route == kMinerStatsChallengeRoute) {
      final c = _rand();
      _ch.add(c);
      // C-820 item 5: the pool names the host the wallet set.
      return {'ok': true, 'challenge': c, 'poolFeeDest': 'ssa1fee', 'poolHost': _host};
    }
    if (route == kMinerStatsReadRoute) {
      if (!_sessions.contains(session) || body['tag'] != tag) return {'ok': false, 'reason': 'private'};
      return {
        'ok': true,
        'tag': tag,
        'connected': true,
        'hashrate': 1234.0,
        'accepted': 42,
        'stale': 1,
        'roundHashes': 9000,
        'blocksSession': 2,
        'threads': 6,
        'pendingDisplay': '0.125',
        'unconfirmedDisplay': '0.5',
        'confirmedDisplay': '3.25',
        'workers': [
          {'worker': 'rigphone', 'name': 'ShearK-Miner', 'version': '1.2', 'hashrate': 1234.0, 'accepted': 42},
        ],
      };
    }
    final ch = body['challenge'] as String;
    if (!_ch.remove(ch)) return {'ok': false, 'reason': 'private'};
    final d = verifyMineViewDelegation(_unhex(body['deleg'] as String), kBookMagic);
    final action = route == kMinerStatsSessionRoute ? kMineViewActionSession : kMineViewActionRevoke;
    if (d == null ||
        !verifyMineViewWallet(d.viewPub, _unhex(body['sig'] as String), action, kBookMagic, 'ssa1fee', tag, _unhex(ch),
            origin: _host)) {
      refusals.add('$route: wallet signature did not verify');
      return {'ok': false, 'reason': 'private'};
    }
    if (action == kMineViewActionRevoke) return {'ok': true, 'revoked': 3};
    final s = _rand();
    _sessions.add(s);
    return {'ok': true, 'session': s, 'expiresInMs': 900000};
  }
}
