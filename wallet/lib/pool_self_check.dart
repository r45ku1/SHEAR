import 'mine_view_key.dart';
import 'miner_stats.dart';
import 'shear_request_guard.dart';

/// C-820 item 5 (owner ruling): "My pool" checks that the pool answering IS
/// the pool the user set. The pool's public answer carries no miner rows (a
/// privacy ruling), so nothing is matched against a list. The check asks the
/// pool's challenge through the guarded miner stats client (the request
/// guard, the pinned dial, TLS for any host off this device) for a random
/// tag that names no miner of this wallet, and takes the pool only when it
/// names the host the user set as its own (poolHost). The same answer gives
/// the pool fee.
class PoolSelfCheck {
  const PoolSelfCheck({required this.wording, this.fee, this.host});

  final String wording;

  /// The pool fee the verified pool states, or null.
  final String? fee;

  /// The host the pool proved it is, or null when it did not.
  final String? host;
}

const String kMyPoolNotSet = 'Pool not set';

/// The typed address is not a pool URL the guarded client may use.
const String kMyPoolBadAddress =
    'That is not a pool address this wallet can check: use https://<host>. Nothing was sent.';

/// The pool is off this device and the remote-node warning was not accepted.
const String kMyPoolNoConsent =
    'The pool is not on this device. Nothing was sent: the remote-node warning was not accepted.';

/// The request guard refused the check before it left.
const String kMyPoolRefused = 'Refused on this device. Nothing was sent.';

/// The check could not reach the pool.
const String kMyPoolUnreachable = 'Could not reach the pool. Nothing was signed.';

String myPoolDidNotProve(String host) => 'This pool did not prove it is $host.';

String myPoolVerified(String host, String? fee) =>
    'Pool verified as $host. ${fee == null ? 'Pool fee not published.' : 'Pool fee $fee.'}';

/// The pool URL of a typed address: no scheme reads as https; then the
/// miner stats rule (https, or http on a private host; no user, path, query).
String? myPoolBase(String poolAddress) {
  var s = poolAddress.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  return parseMinerPoolUrl(s);
}

/// The pool's answer read against the host the user set.
PoolSelfCheck poolSelfCheck({required String poolBase, required Map<String, dynamic> answer}) {
  final host = mineViewOrigin(poolBase);
  final proven = answer['ok'] == true ? provenPoolHost(answer, poolBase) : null;
  if (proven == null) return PoolSelfCheck(wording: myPoolDidNotProve(host));
  final raw = answer['poolFee'];
  final fee = raw is String && raw.trim().isNotEmpty ? raw.trim() : null;
  return PoolSelfCheck(wording: myPoolVerified(proven, fee), fee: fee, host: proven);
}

/// Check the pool at [poolAddress]. [postFor] gives the guarded miner stats
/// post to a pool URL (miner_stats.dart minerStatsPostFor). A pool off this
/// device is asked nothing until [askRemoteConsent] says the user accepted
/// the remote-node warning.
Future<PoolSelfCheck> loadPoolSelfCheck({
  required String poolAddress,
  required MinerStatsPost Function(String poolBase) postFor,
  Future<bool> Function()? askRemoteConsent,
}) async {
  if (poolAddress.trim().isEmpty) return const PoolSelfCheck(wording: kMyPoolNotSet);
  final base = myPoolBase(poolAddress);
  if (base == null || mineViewOrigin(base).isEmpty) return const PoolSelfCheck(wording: kMyPoolBadAddress);
  if (remoteWarningNeeded(base)) {
    var ok = false;
    try {
      ok = askRemoteConsent != null && await askRemoteConsent();
    } catch (_) {
      ok = false;
    }
    if (!ok) return const PoolSelfCheck(wording: kMyPoolNoConsent);
  }
  final consent = MinerStatsConsent.poolCheck();
  final Map<String, dynamic> got;
  try {
    got = await postFor(base)(consent, kMinerStatsChallengeRoute, {'tag': consent.tag});
  } on RequestRefused {
    return const PoolSelfCheck(wording: kMyPoolRefused);
  } catch (_) {
    return const PoolSelfCheck(wording: kMyPoolUnreachable);
  }
  return poolSelfCheck(poolBase: base, answer: got);
}
