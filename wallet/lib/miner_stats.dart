import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'mine_view_key.dart';
import 'shear_identity.dart';
import 'shear_ledger.dart';
import 'shear_read_sync.dart';
import 'shear_request_guard.dart';

/// N5 (owner ruling, 21 Nov 2026): the wallet that owns the mining dest
/// reads that miner's own stats from the pool. One shared implementation for
/// the GUI tab (desktop and phone) and the CLI (miner-stats, revoke-links).
///
/// Opening asks the pool for a fresh challenge (POST /api/mineview/challenge
/// {tag}), signs it with the dest's view key under the wallet domain
/// (mine_view_key.dart signMineViewWallet, action "session") and posts the
/// answer with the delegation (/api/mineview/session). The pool gives a
/// 15-minute session, held here in memory only and sent only in the
/// x-shear-session header of /api/mineview/stats. The session is renewed with
/// a fresh signed answer before it lapses, while the tab is open. "Revoke
/// links" signs action "revoke" and drops every printed link of the tag.
/// Every request is the request guard's consented miner stats kind.

typedef MinerStatsPost = Future<Map<String, dynamic>> Function(
  MinerStatsConsent consent,
  String route,
  Map<String, dynamic> body, {
  String? session,
});

/// Renew the session when less than this is left of it.
const Duration kMinerStatsRenewBefore = Duration(minutes: 3);

/// The tab reads the stats on this cadence while it is open.
const Duration kMinerStatsRefresh = Duration(seconds: 15);

/// Tests set this to stand in for the pool on every new session.
@visibleForTesting
MinerStatsPost? debugMinerStatsPost;

/// The pool base [MinerStatsSession.forLedger] just chose. Tests read it.
@visibleForTesting
String? debugMinerStatsPoolBase;

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List? _unhex(String s) {
  if (s.length.isOdd || !RegExp(r'^[0-9a-f]*$').hasMatch(s)) return null;
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

/// Why a read or a revoke did not go through; its text names no key,
/// session, tag or host.
class MinerStatsFailure implements Exception {
  MinerStatsFailure(this.reason);
  final String reason;

  @override
  String toString() => 'MinerStatsFailure: $reason';
}

/// The failure reason when the pool does not name the host the wallet set.
const String kMinerStatsWrongPool = 'wrong_pool';

/// C-820 item 5 (owner ruling: the wallet must know for sure that the pool
/// offering the hook is the pool it is on). The host [poolBase] names, when a
/// pool's challenge [answer] names that same host as its configured public
/// host (poolHost); else null. The answer came over the guarded client to
/// [poolBase] (TLS for any host off this device), and the wallet signs only
/// this host, which the pool checks against its own configured host.
String? provenPoolHost(Map<String, dynamic> answer, String poolBase) {
  final want = mineViewOrigin(poolBase);
  if (want.isEmpty) return null;
  final named = answer['poolHost'];
  if (named is! String || named != want) return null;
  return want;
}

/// The guarded post of the wallet's miner stats kind to [poolBase]: the
/// request guard, the pinned dial and the bounded answer of
/// [ShearPoolClient.minerStatsPost]. Tests stand in with [debugMinerStatsPost].
MinerStatsPost minerStatsPostFor(ShearLedger ledger, String poolBase) {
  final stand = debugMinerStatsPost;
  if (stand != null) return stand;
  final client = ledger.minerStatsClient();
  return (c, route, body, {session}) => client.minerStatsPost(c, poolBase, route, body, session: session);
}

/// The pool for the wallet's miner stats: the wallet's own pool host when it
/// has one, else the public pool. [override] (the CLI --pool) must be a pool
/// host; anything else is refused by the request guard.
String minerStatsPoolBase(ShearLedger ledger, {String? override}) {
  final o = override?.trim() ?? '';
  if (o.isNotEmpty) return o;
  final base = ledger.pool?.baseUrl ?? '';
  if (isPoolLedgerHost(base)) return base;
  // No typed URL and no wallet pool: do not dial the public default.
  return '';
}

class MinerStatsSession {
  MinerStatsSession({
    required this.consent,
    required Uint8List statsKey,
    required this.book,
    required MinerStatsPost post,
    DateTime Function()? now,
    this.poolBase = '',
  })  : _deleg = Uint8List.fromList(statsKey.sublist(0, kMineViewDelegBytes)),
        _seed = Uint8List.fromList(statsKey.sublist(kMineViewDelegBytes)),
        _post = post,
        _now = now ?? DateTime.now {
    if (statsKey.length != kMineViewKeyBytes) throw ArgumentError('stats key');
  }

  /// The session of [ledger]'s mining dest for [consent], or null when the
  /// wallet has no mining dest or stats key (no spend seed or view key).
  static MinerStatsSession? forLedger(
    ShearLedger ledger,
    ShearIdentity ident,
    MinerStatsConsent consent, {
    String? poolBase,
    DateTime Function()? now,
  }) {
    final key = ledger.miningViewKey(ledger.bookMagic, ident.address, paymentCode: ident.paymentCode);
    if (key == null || key.length != kMineViewKeyBytes) return null;
    final base = minerStatsPoolBase(ledger, override: poolBase);
    if (base.isEmpty) return null;
    debugMinerStatsPoolBase = base;
    return MinerStatsSession(
      consent: consent,
      statsKey: key,
      book: ledger.bookMagic,
      post: minerStatsPostFor(ledger, base),
      now: now,
      poolBase: base,
    );
  }

  /// The miner tag of [ledger]'s mining dest, or null.
  static String? tagOf(ShearLedger ledger, ShearIdentity ident) {
    final dest = ledger.miningDest(ident.address, paymentCode: ident.paymentCode);
    return dest == null ? null : minerTagOfDest(dest);
  }

  final MinerStatsConsent consent;
  final String book;
  final String poolBase;
  final Uint8List _deleg;
  final Uint8List _seed;
  final MinerStatsPost _post;
  final DateTime Function() _now;
  String? _session;
  DateTime? _expires;

  String get tag => consent.tag;

  /// True while a session is held (for the tab's state line).
  bool get hasSession => _session != null;

  Future<({Uint8List challenge, String feeDest, String host})> _challenge() async {
    // No pool host, nothing to bind the answer to: nothing is sent.
    if (mineViewOrigin(poolBase).isEmpty) throw MinerStatsFailure(kMinerStatsWrongPool);
    final got = await _post(consent, kMinerStatsChallengeRoute, {'tag': tag});
    final ch = _unhex(got['challenge']?.toString() ?? '');
    if (got['ok'] != true || ch == null || ch.length != 32) throw MinerStatsFailure('no_challenge');
    // C-820 item 5: the pool must name the host the wallet set; another
    // host (a relay) or none gets no signed answer.
    final host = provenPoolHost(got, poolBase);
    if (host == null) throw MinerStatsFailure(kMinerStatsWrongPool);
    return (challenge: ch, feeDest: got['poolFeeDest']?.toString() ?? '', host: host);
  }

  Future<Map<String, dynamic>> _signed(String action, String route) async {
    final c = await _challenge();
    // Always the set pool's host, never an empty origin.
    final sig = signMineViewWallet(
      _seed,
      action,
      book,
      c.feeDest,
      tag,
      c.challenge,
      origin: c.host,
    );
    if (sig == null) throw MinerStatsFailure('sign');
    return _post(consent, route, {
      'tag': tag,
      'deleg': _hex(_deleg),
      'challenge': _hex(c.challenge),
      'sig': _hex(sig),
    });
  }

  Future<void> _open() async {
    _session = null;
    _expires = null;
    final got = await _signed(kMineViewActionSession, kMinerStatsSessionRoute);
    final s = got['session']?.toString() ?? '';
    final ms = (got['expiresInMs'] as num?)?.toInt() ?? 0;
    if (got['ok'] != true || !RegExp(r'^[0-9a-f]{64}$').hasMatch(s) || ms <= 0) {
      throw MinerStatsFailure('not_mining_here');
    }
    _session = s;
    // At most 15 minutes, whatever the pool says.
    final capped = ms > 15 * 60 * 1000 ? 15 * 60 * 1000 : ms;
    _expires = _now().add(Duration(milliseconds: capped));
  }

  bool get _renewDue {
    final e = _expires;
    return _session == null || e == null || !_now().isBefore(e.subtract(kMinerStatsRenewBefore));
  }

  /// That miner's stats. Opens or renews the session first when it is due.
  Future<Map<String, dynamic>> read() async {
    if (_renewDue) await _open();
    final got = await _post(consent, kMinerStatsReadRoute, {'tag': tag}, session: _session);
    if (got['ok'] != true || got['tag'] != tag) {
      // The pool dropped the session (a restart) or the miner is gone: the
      // next read signs a fresh one.
      _session = null;
      _expires = null;
      throw MinerStatsFailure('not_mining_here');
    }
    return got;
  }

  /// Revoke every printed link of this miner; the number revoked.
  Future<int> revokeLinks() async {
    final got = await _signed(kMineViewActionRevoke, kMinerStatsRevokeRoute);
    if (got['ok'] != true) throw MinerStatsFailure('revoke_refused');
    return (got['revoked'] as num?)?.toInt() ?? 0;
  }

  /// Forget the session (the tab closed).
  void close() {
    _session = null;
    _expires = null;
  }
}

/// One figure of the stats, as the tab and the CLI print it.
String minerStatsRate(Object? r) {
  final v = (r is num) ? r.toDouble() : double.tryParse('$r') ?? 0;
  if (v >= 1e6) return '${(v / 1e6).toStringAsFixed(2)} MR/s';
  if (v >= 1e3) return '${(v / 1e3).toStringAsFixed(2)} kR/s';
  return '${v.toStringAsFixed(1)} R/s';
}

/// The rows the tab and the plain CLI show, in order: (label, value).
///
/// W30 (Supply P1-1, CA P3-3): the pool keeps no miner money (whitepaper
/// v3.0: payouts and claims are private), so there is no Pending,
/// Unconfirmed or Confirmed sent row. A figure the answer does not carry
/// reads [kMinerStatsNotAvailable], never a placeholder 0 or "no".
List<(String, String)> minerStatsRows(Map<String, dynamic> s) {
  String n(Object? v) {
    if (v is num) return '${v.toInt()}';
    final i = v == null ? null : int.tryParse('$v');
    return i == null ? kMinerStatsNotAvailable : '$i';
  }

  final tag = s['tag'];
  final connected = s['connected'];
  final hashrate = s['hashrate'];
  return [
    ('Miner tag', tag == null || '$tag'.isEmpty ? kMinerStatsNotAvailable : '$tag'),
    ('Connected', connected is bool ? (connected ? 'yes' : 'no') : kMinerStatsNotAvailable),
    ('Hashrate', hashrate is num ? minerStatsRate(hashrate) : kMinerStatsNotAvailable),
    ('Accepted shares', n(s['accepted'])),
    ('Stale shares', n(s['stale'])),
    ('Hashes this round', n(s['roundHashes'])),
    ('Blocks found this session', n(s['blocksSession'])),
    ('CPU threads', n(s['threads'])),
  ];
}

/// W30: the answer keys the wallet shows (the rows and the workers). The CLI
/// JSON carries these only, so it never passes on a figure the tab does not show.
const List<String> kMinerStatsShownKeys = [
  'tag',
  'connected',
  'hashrate',
  'accepted',
  'stale',
  'roundHashes',
  'blocksSession',
  'threads',
  'workers',
];

/// Worker rows: (worker, client, hashrate, accepted).
List<(String, String, String, String)> minerStatsWorkers(Map<String, dynamic> s) {
  final list = s['workers'];
  if (list is! List) return const [];
  return [
    for (final w in list)
      if (w is Map)
        (
          '${w['worker'] ?? 'worker'}',
          [w['name'], w['version']].where((x) => x != null && '$x'.isNotEmpty).join(' '),
          minerStatsRate(w['hashrate']),
          '${(w['accepted'] is num) ? (w['accepted'] as num).toInt() : 0}',
        ),
  ];
}

/// W30: what a row shows for a figure the pool did not send.
const String kMinerStatsNotAvailable = 'not available';

/// W30: the stats the CLI prints as JSON.
Map<String, dynamic> minerStatsShown(Map<String, dynamic> s) => <String, dynamic>{
      for (final k in kMinerStatsShownKeys)
        if (s.containsKey(k)) k: s[k],
    };
