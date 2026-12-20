import 'dart:convert';
import 'dart:math' show Random;
import 'dart:typed_data';

/// Where a wallet request is going. The warning gate looks at the URI, not
/// only this class: the pool ledger port on this device is [poolHost] and
/// still needs no warning.
enum HostClass { ownLocal, ownRemote, publicSeed, poolHost }

/// A request the guard refused. Callers that catch and walk errors rethrow
/// this before they try another host.
class RequestRefused implements Exception {
  RequestRefused(this.reason);
  final String reason;

  @override
  String toString() => 'RequestRefused: $reason';
}

const String kRemoteNodeWarning =
    'This node is not on this device. It sees your IP address, when you sync '
    'and each transaction you send through it. Reading your balance and '
    'history sends it nothing about your addresses or keys.';

const Set<String> _forbiddenKeys = {
  'from',
  'to',
  'open',
  'portalOpen',
  'viewKey',
  'address',
  'spendPub',
  'sig',
  'signature',
  'payoutPortalId',
};

/// W11 (design section 6): per transaction kind, the field names a post may
/// carry, each the set its builder posts today. A field outside its kind's
/// list is refused on the device; a kind with no list (the retired portal
/// vote, anything the wallet does not post) is refused whole.
///
/// r46f: the node sets a tx's label itself and keeps no posted id but a
/// withdraw's, which is signed (node/src/tx_label.js), so `id` is on the
/// withdraw list alone. Every Reserve field here is on its kind in the node
/// table (crypto/spend.js RESERVE_FIELD_KINDS): withdrawNonce is a withdraw's
/// only. wallet/test/request_guard_field_table_test.dart holds the lists to
/// that table.
const Map<String, Set<String>> _kindFields = {
  // walletSendBody's sealed send branch. No kind field is also a send.
  'send': {
    'kind', 'fee', 'memoCt', 'vin', 'vout', 'excess', 'admit_proof', 'admit_proofs',
    'spendTag', 'fs1', 'anchor', 'maxLevy',
  },
  // walletSendBody's lock branch and sealWalletLockTx. nanos is the pi leaf's 0.
  'lock': {
    'kind', 'programId', 'portalId', 'dest20', 'nanos', 'fee', 'vin', 'vout', 'excess',
    'admit_proof', 'admit_proofs', 'spendTag', 'fs1', 'anchor', 'lockAuth', 'ownerPub',
    'vaultLockNote', 'piProof',
  },
  // buildProvedWithdraw. nanos is the public principal the chain retires.
  'withdraw': {
    'kind', 'id', 'programId', 'nanos', 'portalId', 'dest20', 'anchor', 'fee', 'vin', 'vout',
    'fs1', 'excess', 'admit_proofs', 'withdrawNonce', 'ownerPub', 'rewardSig', 'retireProof',
    'principalProof', 'retireProofs', 'principalProofs',
  },
  // R1 (owner GO 22 Nov "Hide roll now"): no roll list. The wallet builds no
  // roll (kReserveRollNotAvailable), so a roll body is refused whole here.
  // _vaultPostBody (the reward claim). nanos is the public reward.
  'reward-claim': {
    'kind', 'programId', 'nanos', 'nullifier', 'vaultProof', 'rootEpoch', 'earnEpoch',
    'vout', 'fee',
  },
  // castLeafVote's body.
  'leaf-vote': {
    'kind', 'programId', 'voteProof', 'voteOutput', 'choice', 'voteSeq', 'voteParam', 'earnEpoch',
    'height', 'fee', 'anchor', 'fs1', 'excess', 'vin', 'admit_proofs', 'vout',
  },
};

/// The per-kind lists, for the test that holds them to the node table.
Map<String, Set<String>> debugKindFields() => _kindFields;

bool _kindFieldRefused(Map<dynamic, dynamic> body) {
  final raw = body['kind']?.toString() ?? '';
  final allowed = _kindFields[raw.isEmpty ? 'send' : raw];
  if (allowed == null) return true;
  for (final key in body.keys) {
    if (!allowed.contains(key.toString())) return true;
  }
  // R46E-VP-4: a send's levy ceiling is its fee, the same JSON value (5 and
  // '5' are two rows for one send); a send that states a fee states both.
  // Only the send list holds maxLevy, so no other kind carries it.
  if (raw.isEmpty || raw == 'send') {
    final fee = body['fee'];
    final max = body['maxLevy'];
    if (fee == null || max == null) return true;
    if (fee.runtimeType != max.runtimeType || fee != max) return true;
    if (fee is! int && fee is! String) return true;
    if (fee is String && !RegExp(r'^\d+$').hasMatch(fee)) return true;
  }
  final anchor = body['anchor'];
  if (body.containsKey('anchor') && anchor is! int) return true;
  return false;
}

const Set<String> _readPaths = {
  '/stats',
  '/api/stats',
  '/jroot',
  '/api/wallet/jroot',
  '/fluxset',
  '/api/wallet/fluxset',
  '/api/explorer/dag',
  '/api/mempoolPressure',
  '/events',
};

bool _loopback(String host) {
  final h = host.toLowerCase();
  return h == '127.0.0.1' || h == 'localhost' || h == '::1' || h == '[::1]';
}

/// Class of [url]. Loopback is this device. The pool ledger port on loopback
/// and the pool host name are [HostClass.poolHost]. An own node that is not
/// on this device is [HostClass.ownRemote]. Anything else is a public seed.
HostClass hostClassOf(String url, {bool ownNode = false}) {
  final uri = Uri.parse(url);
  if (_loopback(uri.host) && uri.hasPort && uri.port == 8088) {
    return HostClass.poolHost;
  }
  if (_loopback(uri.host)) return HostClass.ownLocal;
  if (uri.host.toLowerCase() == 'pool.shear.digital') return HostClass.poolHost;
  if (ownNode) return HostClass.ownRemote;
  return HostClass.publicSeed;
}

/// A pool URL typed on the miner stats tab. Empty is not a URL. https, or
/// http on a private host. No user, query, fragment, or path.
String? parseMinerPoolUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final u = Uri.tryParse(s);
  if (u == null || !u.hasScheme) return null;
  if (u.userInfo.isNotEmpty || u.hasQuery || u.hasFragment) return null;
  if (u.host.isEmpty) return null;
  if (u.path.isNotEmpty && u.path != '/') return null;
  final https = u.scheme == 'https';
  final httpOk = u.scheme == 'http' && _minerPoolHttpHost(u.host);
  if (!https && !httpOk) return null;
  final host = u.host.contains(':') ? '[${u.host}]' : u.host.toLowerCase();
  final port = u.hasPort ? ':${u.port}' : '';
  return '${u.scheme}://$host$port';
}

bool _minerPoolHttpHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h.endsWith('.localhost') || h.endsWith('.local')) return true;
  if (h == '::1') return true;
  final v4 = h.split('.');
  if (v4.length != 4) return false;
  final n = v4.map(int.tryParse).toList();
  if (n.any((x) => x == null || x < 0 || x > 255)) return false;
  final a = n[0]!;
  final b = n[1]!;
  if (a == 127 || a == 10) return true;
  if (a == 192 && b == 168) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  return false;
}

/// The host class of one miner-stats post to [poolBase]. A pool the user
/// typed is the pool host for these routes only. The public pool and the
/// pool on this device keep the ordinary class. A remote-treatment rewrite
/// is never treated as a chosen pool.
HostClass minerStatsHost(String poolBase, Uri target, {bool treatAsRemote = false, bool ownNode = false}) {
  final checked = treatAsRemote ? target.replace(host: 'node.example') : target;
  if (!treatAsRemote) {
    final parsed = parseMinerPoolUrl(poolBase);
    if (parsed != null && hostClassOf(parsed) != HostClass.poolHost) return HostClass.poolHost;
  }
  return hostClassOf(checked.toString(), ownNode: ownNode);
}

/// True when [url] is not on this device. The pool port on loopback is not.
bool remoteWarningNeeded(String url) => !_loopback(Uri.parse(url).host);

/// Shown wherever the wallet reads its own miner's stats (the miner stats
/// tab and the CLI miner-stats / revoke-links commands).
const String kMinerStatsPrivacyLine =
    'Opening this asks the pool for your miner\'s stats: the pool will see this '
    'device\'s IP address and that it holds this miner\'s key.';

/// The pool routes of a wallet's own miner stats (R01c section 6, owner
/// ruling 21 Nov 2026). These are the only requests that name the wallet's
/// mining tag and send its stats-key delegation to the pool; they need a
/// [MinerStatsConsent] and nothing else can make them.
const String kMinerStatsChallengeRoute = '/api/mineview/challenge';
const String kMinerStatsSessionRoute = '/api/mineview/session';
const String kMinerStatsReadRoute = '/api/mineview/stats';
const String kMinerStatsRevokeRoute = '/api/mineview/revoke';
const String kMinerStatsSessionHeader = 'x-shear-session';

/// The user's consent to name one miner tag to the pool: made only when the
/// miner stats tab is opened or a miner-stats / revoke-links command runs
/// (pinned by wallet/test/miner_stats_test.dart), never by a background
/// read.
class MinerStatsConsent {
  MinerStatsConsent._(this.tag, {this.challengeOnly = false});

  /// The user opened the miner stats tab, or ran the command, for [tag].
  factory MinerStatsConsent.userOpened(String tag) => MinerStatsConsent._(tag);

  /// C-820 item 5: the user tapped Check under "My pool". It asks the pool's
  /// challenge only, for a fresh random tag that names no miner of this
  /// wallet, to read the host the pool says it is. It opens no session,
  /// stats read or revoke.
  factory MinerStatsConsent.poolCheck() {
    final rng = Random.secure();
    final hex = List<String>.generate(4, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return MinerStatsConsent._('m$hex', challengeOnly: true);
  }

  final String tag;

  /// True for [MinerStatsConsent.poolCheck]: the challenge route only.
  final bool challengeOnly;
}

final RegExp _minerTag = RegExp(r'^m[0-9a-f]{8}$');

/// The consented miner stats kind: POST to the pool host, no query, the
/// exact body keys of the route with values of their exact shape, the tag
/// the consent names, and the session only in its header. The consent
/// stands for the remote warning: the tab and the commands say the pool
/// sees this device's address.
String? _minerStatsRefusal(
  String verb,
  String path,
  Uri uri,
  HostClass host,
  Map<String, String>? headers,
  String? body,
  MinerStatsConsent? consent,
) {
  if (consent == null) return 'consent';
  if (consent.challengeOnly && path != kMinerStatsChallengeRoute) return 'consent';
  if (verb != 'POST' || host != HostClass.poolHost) return 'pool_route';
  if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) return 'query';
  if (!_minerTag.hasMatch(consent.tag)) return 'consent';
  final parsed = body == null ? null : _tryJson(body);
  if (parsed is! Map) return 'field';
  final keys = parsed.keys.map((k) => k.toString()).toSet();
  final signed = path == kMinerStatsSessionRoute || path == kMinerStatsRevokeRoute;
  final want = signed ? const {'tag', 'deleg', 'challenge', 'sig'} : const {'tag'};
  if (keys.length != want.length || !keys.every(want.contains)) return 'field';
  if (parsed['tag'] != consent.tag) return 'consent';
  if (signed) {
    bool hex(Object? v, int n) => v is String && RegExp('^[0-9a-f]{$n}\$').hasMatch(v);
    if (!hex(parsed['deleg'], 256) || !hex(parsed['challenge'], 64) || !hex(parsed['sig'], 128)) {
      return 'field';
    }
  }
  final h = <String, String>{
    for (final e in (headers ?? const <String, String>{}).entries) e.key.toLowerCase(): e.value,
  };
  if (path == kMinerStatsReadRoute) {
    final s = h.remove(kMinerStatsSessionHeader);
    if (s == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(s)) return 'field';
  }
  if (h.isNotEmpty) return 'field';
  return null;
}

String? requestRefusal({
  required String method,
  required Uri uri,
  required HostClass host,
  required Iterable<String> identifiers,
  required bool remoteWarningSeen,
  Map<String, String>? headers,
  String? body,
  Iterable<String>? published,
  MinerStatsConsent? minerStats,
}) {
  final verb = method.toUpperCase();
  final path = uri.path.isEmpty ? '/' : uri.path;
  if (path.startsWith('/api/mineview/')) {
    const routes = {
      kMinerStatsChallengeRoute,
      kMinerStatsSessionRoute,
      kMinerStatsReadRoute,
      kMinerStatsRevokeRoute,
    };
    if (!routes.contains(path)) return 'route';
    return _minerStatsRefusal(verb, path, uri, host, headers, body, minerStats);
  }
  if (remoteWarningNeeded(uri.toString()) && !remoteWarningSeen) {
    return 'remote_warning';
  }
  final route = _routeRefusal(verb, path, uri.queryParameters, host);
  if (route != null) return route;
  if (body != null && body.isNotEmpty) {
    final parsed = _tryJson(body);
    if (parsed != null && _hasForbiddenKey(parsed)) return 'field';
    if (path == '/api/wallet/send' && parsed is Map && _kindFieldRefused(parsed)) return 'field';
  }
  final publishedSet = published == null
      ? null
      : <String>{for (final p in published) if (p.isNotEmpty) p.toLowerCase()};
  if (_carriesIdentifier(uri, headers, body, identifiers.toList(), path, publishedSet)) {
    return 'identifier';
  }
  return null;
}

/// W10 (design 5.3): the content check alone, for a request outside the
/// node routes (a vortice download): the remote warning, then no wallet
/// identifier anywhere in the URL. The route list does not apply to it, so
/// an unknown route never skips the identifier check.
String? contentRefusal({
  required Uri uri,
  required Iterable<String> identifiers,
  required bool remoteWarningSeen,
  Iterable<String>? published,
}) {
  if (remoteWarningNeeded(uri.toString()) && !remoteWarningSeen) {
    return 'remote_warning';
  }
  final path = uri.path.isEmpty ? '/' : uri.path;
  final publishedSet = published == null
      ? null
      : <String>{for (final p in published) if (p.isNotEmpty) p.toLowerCase()};
  if (_carriesIdentifier(uri, null, null, identifiers.toList(), path, publishedSet)) {
    return 'identifier';
  }
  return null;
}

String? _routeRefusal(
  String verb,
  String path,
  Map<String, String> query,
  HostClass host,
) {
  if (path == '/api/pool/pullPending') {
    if (verb != 'GET' || host != HostClass.poolHost) return 'pool_route';
    if (!_exactKeys(query, const {'login'}) || query['login']!.isEmpty) {
      return 'query';
    }
    return null;
  }
  if (path == '/api/pool/withdraw') {
    if (verb != 'POST' || host != HostClass.poolHost) return 'pool_route';
    if (query.isNotEmpty) return 'query';
    return null;
  }
  if (path == '/api/wallet/send') {
    if (verb != 'POST') return 'method';
    if (query.isNotEmpty) return 'query';
    return null;
  }
  if (verb != 'GET') return 'method';
  if (path == '/fluxset' || path == '/api/wallet/fluxset') {
    if (query.isEmpty) return null;
    final since = query['since'];
    if (query.length == 1 && since != null && since.isNotEmpty) return null;
    return 'query';
  }
  if (_readPaths.contains(path)) {
    return query.isEmpty ? null : 'query';
  }
  if (path == '/headers' || path == '/api/explorer/headers') {
    return _numericQuery(query, const {'from', 'to'});
  }
  if (path == '/header' || path == '/api/explorer/header') {
    return _numericQuery(query, const {'height'});
  }
  if (path == '/block') return _numericQuery(query, const {'height', 'wire'});
  if (path == '/blocks' || path == '/compactblocks') {
    return _numericQuery(query, const {'from', 'to'});
  }
  if (path == '/compactblock') return _numericQuery(query, const {'height'});
  if (path == '/api/vault/reserve') {
    if (query.length == 1 && query['view'] == 'tranches') return null;
    return 'query';
  }
  return 'route';
}

/// Every present key is in [allowed], every value is a number, and there is
/// no extra key. A missing key is the server's default.
String? _numericQuery(Map<String, String> query, Set<String> allowed) {
  if (query.isEmpty) return 'query';
  for (final e in query.entries) {
    if (!allowed.contains(e.key)) return 'query';
    if (!RegExp(r'^[0-9]+$').hasMatch(e.value)) return 'query';
  }
  return null;
}

bool _exactKeys(Map<String, String> query, Set<String> keys) =>
    query.keys.toSet().containsAll(keys) && query.keys.every(keys.contains);

Object? _tryJson(String body) {
  try {
    return jsonDecode(body);
  } catch (_) {
    return null;
  }
}

bool _hasForbiddenKey(Object? node) {
  if (node is Map) {
    for (final e in node.entries) {
      if (_forbiddenKeys.contains(e.key.toString())) return true;
      if (_hasForbiddenKey(e.value)) return true;
    }
  } else if (node is List) {
    for (final item in node) {
      if (_hasForbiddenKey(item)) return true;
    }
  }
  return false;
}

class _Ident {
  _Ident(this.raw, this.bytes, this.b64);
  final String raw;
  final Uint8List? bytes;
  final String? b64;
}

List<_Ident> _idents(List<String> raw) {
  final out = <_Ident>[];
  for (final id in raw) {
    Uint8List? bytes;
    String? b64;
    if (id.length.isEven && RegExp(r'^[0-9a-fA-F]+$').hasMatch(id) && id.isNotEmpty) {
      final b = Uint8List(id.length ~/ 2);
      var ok = true;
      for (var i = 0; i < b.length; i++) {
        final n = int.tryParse(id.substring(i * 2, i * 2 + 2), radix: 16);
        if (n == null) {
          ok = false;
          break;
        }
        b[i] = n;
      }
      if (ok) {
        bytes = b;
        b64 = base64.encode(b);
      }
    }
    out.add(_Ident(id, bytes, b64));
  }
  return out;
}

bool _carriesIdentifier(
  Uri uri,
  Map<String, String>? headers,
  String? body,
  List<String> rawIds,
  String path,
  Set<String>? published,
) {
  if (rawIds.isEmpty) return false;
  final ids = _idents(rawIds);
  final scannedUri = _uriForScan(uri, path);
  String decoded;
  try {
    decoded = Uri.decodeFull(scannedUri);
  } catch (_) {
    decoded = scannedUri;
  }
  final hay = StringBuffer()
    ..write(scannedUri)
    ..write('\n')
    ..write(decoded);
  if (headers != null) {
    for (final e in headers.entries) {
      hay
        ..write('\n')
        ..write(e.key)
        ..write('\n')
        ..write(e.value);
    }
  }
  if (_textHasId(hay.toString(), ids)) return true;
  if (body == null || body.isEmpty) return false;
  final parsed = _tryJson(body);
  if (parsed == null) return _textHasId(body, ids);
  final kind = parsed is Map ? parsed['kind']?.toString() : null;
  return _nodeHasId(
    parsed,
    ids,
    kind: kind,
    path: path,
    top: true,
    voutRow: false,
    published: published,
  );
}

/// The pool login query is the one URL value that may name the wallet.
String _uriForScan(Uri uri, String path) {
  if (path != '/api/pool/pullPending') return uri.toString();
  final q = Map<String, String>.from(uri.queryParameters)..remove('login');
  return uri.replace(queryParameters: q).toString();
}

bool _textHasId(String hay, List<_Ident> ids) {
  final lower = hay.toLowerCase();
  for (final id in ids) {
    if (id.raw.isNotEmpty && hay.contains(id.raw)) return true;
    if (id.bytes != null && lower.contains(id.raw.toLowerCase())) return true;
    if (id.b64 != null && id.b64!.isNotEmpty && hay.contains(id.b64!)) return true;
  }
  return false;
}

bool _nodeHasId(
  Object? node,
  List<_Ident> ids, {
  required String? kind,
  required String path,
  required bool top,
  required bool voutRow,
  Set<String>? published,
}) {
  if (node is Map) {
    for (final e in node.entries) {
      final key = e.key.toString();
      if (_wholeValueExempt(
        e.value,
        key,
        ids,
        kind: kind,
        path: path,
        top: top,
        voutRow: voutRow,
        published: published,
      )) {
        continue;
      }
      if (key == 'vout' && e.value is List) {
        for (final row in e.value as List) {
          if (_nodeHasId(
            row,
            ids,
            kind: kind,
            path: path,
            top: false,
            voutRow: true,
            published: published,
          )) {
            return true;
          }
        }
        continue;
      }
      if (_nodeHasId(
        e.value,
        ids,
        kind: kind,
        path: path,
        top: false,
        voutRow: false,
        published: published,
      )) {
        return true;
      }
    }
    return false;
  }
  if (node is List) {
    if (_bytesMatch(node, ids)) return true;
    for (final item in node) {
      if (_nodeHasId(
        item,
        ids,
        kind: kind,
        path: path,
        top: false,
        voutRow: false,
        published: published,
      )) {
        return true;
      }
    }
    return false;
  }
  if (node is String) return _textHasId(node, ids);
  return false;
}

/// A chain-published field may carry its own published value. A view key
/// placed in that field is still a wallet name. [published] null keeps the
/// untyped shape test (a 40-hex dest20, or a 64-hex portal id beside one).
bool _wholeValueExempt(
  Object? value,
  String key,
  List<_Ident> ids, {
  required String? kind,
  required String path,
  required bool top,
  required bool voutRow,
  required Set<String>? published,
}) {
  if (!_valueExempt(key, kind: kind, path: path, top: top, voutRow: voutRow)) {
    return false;
  }
  if (value is Map) return false;
  if (value is List && (value.isEmpty || value.any((x) => x is! int))) return false;
  if (top && key == 'login' && (path == '/api/pool/withdraw' || path == '/api/pool/pullPending')) {
    return true;
  }
  final text = _exemptText(value);
  if (text.isEmpty) return true;
  if (published != null) return published.contains(text.toLowerCase());
  final hex = RegExp(r'^[0-9a-fA-F]+$').hasMatch(text);
  if (key == 'dest20') return hex && text.length == 40;
  if (key == 'portalId' || key == 'ownerPub') {
    if (!(hex && text.length == 64)) return false;
    return ids.any((id) => RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(id.raw));
  }
  return true;
}

String _exemptText(Object? value) {
  if (value is String) return value;
  if (value is List && value.isNotEmpty && value.every((x) => x is int)) {
    final b = Uint8List.fromList(value.cast<int>());
    final out = StringBuffer();
    for (final byte in b) {
      out.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }
  return value?.toString() ?? '';
}

bool _valueExempt(
  String key, {
  required String? kind,
  required String path,
  required bool top,
  required bool voutRow,
}) {
  if (voutRow && key == 'dest20') return true;
  if (voutRow && key == 'portalId' && (kind == 'lock' || kind == 'withdraw')) {
    return true;
  }
  if (!top) return false;
  if (path == '/api/pool/withdraw' && key == 'login') return true;
  if (kind == 'lock' && (key == 'portalId' || key == 'dest20' || key == 'ownerPub')) {
    return true;
  }
  if (kind == 'withdraw' && (key == 'portalId' || key == 'dest20')) return true;
  return false;
}

bool _bytesMatch(List<dynamic> node, List<_Ident> ids) {
  if (node.isEmpty || node.any((x) => x is! int)) return false;
  final bytes = Uint8List.fromList(node.cast<int>());
  for (final id in ids) {
    final want = id.bytes;
    if (want == null || want.length != bytes.length) continue;
    var same = true;
    for (var i = 0; i < want.length; i++) {
      if (want[i] != bytes[i]) {
        same = false;
        break;
      }
    }
    if (same) return true;
  }
  return false;
}
