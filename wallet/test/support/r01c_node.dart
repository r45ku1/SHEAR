// Test support for row R01c (wallet light mode scan).
//
// A real v12 node (fixtures/body_scan_node.mjs: the node's own template,
// append and RPC over a mined regtest chain), a recording proxy in front of
// it, and the list of everything that names a wallet. Loopback only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shear_wallet/shear_admit.dart' show admitBaseBytes;
import 'package:shear_wallet/shear_checkpoint.dart';
import 'package:shear_wallet/shear_ed25519.dart' show ed25519PublicFromSeed;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_pack.dart'
    show reservePortalDest20FromSeed, reservePortalIdFromDest20;

String hexOf(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List seedBytes(ShearIdentity id) => Uint8List.fromList([
      for (var i = 0; i < 32; i++)
        int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16),
    ]);

class R01cNode {
  R01cNode(this.proc, this.info);
  final Process proc;
  final Map<String, dynamic> info;

  int get port => (info['port'] as num).toInt();
  int get tip => (info['tip'] as num).toInt();
  String get base => 'http://127.0.0.1:$port';
  Map<String, dynamic>? get lock =>
      info['lock'] == null ? null : Map<String, dynamic>.from(info['lock'] as Map);

  CheckpointPin get pin {
    final p = info['pin'] as Map<String, dynamic>;
    return CheckpointPin(
      network: p['network'] as String,
      height: (p['height'] as num).toInt(),
      hashHex: p['hashHex'] as String,
      timeMs: (p['timeMs'] as num).toInt(),
      bits: (p['bits'] as num).toInt(),
      anchorHeight: (p['anchorHeight'] as num).toInt(),
      anchorTimeMs: (p['anchorTimeMs'] as num).toInt(),
      anchorBits: (p['anchorBits'] as num).toInt(),
      priorTimesMs: [
        for (final t in p['priorTimesMs'] as List) (t as num).toInt(),
      ],
    );
  }

  ({int height, int paidNanos})? get send {
    final raw = info['send'];
    if (raw is! Map) return null;
    return (
      height: (raw['height'] as num).toInt(),
      paidNanos: int.parse(raw['paidNanos'].toString()),
    );
  }

  /// The spend tags of the fixture's own send, as a posting wallet keeps them on its row.
  List<String> get sendSpendTags {
    final raw = info['send'];
    if (raw is! Map || raw['spendTags'] is! List) return const [];
    return [for (final t in raw['spendTags'] as List) t.toString()];
  }

  /// The fee the fixture's own send states (own-send, own-self-send).
  int? get sendFee {
    final raw = info['send'];
    if (raw is! Map || raw['fee'] == null) return null;
    return int.parse(raw['fee'].toString());
  }

  List<({int height, int paidNanos, String id})> get sends {
    final raw = info['sends'];
    if (raw is! List) return const [];
    return [
      for (final row in raw)
        if (row is Map)
          (
            height: (row['height'] as num).toInt(),
            paidNanos: int.parse(row['paidNanos'].toString()),
            id: row['id'].toString(),
          ),
    ];
  }

  ({int height, int nanos})? get incoming {
    final raw = info['incoming'];
    if (raw is! Map) return null;
    return (
      height: (raw['height'] as num).toInt(),
      nanos: int.parse(raw['nanos'].toString()),
    );
  }

  List<({int height, List<String> commits, int nanos})> get payments => [
        for (final raw in info['payments'] as List)
          (
            height: ((raw as Map)['height'] as num).toInt(),
            commits: [for (final c in raw['commits'] as List) c.toString()],
            nanos: int.parse(raw['nanos'].toString()),
          ),
      ];

  Future<void> stop() async {
    await proc.stdin.close();
    await proc.exitCode.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        proc.kill();
        return -1;
      },
    );
  }
}

/// Starts the fixture node. Its coinbase pays [dest] at three heights above
/// the pin; [seedHex] is the seed that opens them. [mode] is the fixture's
/// fifth argument (`own-lock` and friends), with the default pin and length.
Future<R01cNode> startR01cNode(String dest, String seedHex, {String? mode}) async {
  final proc = await Process.start('node', [
    'test/fixtures/body_scan_node.mjs',
    dest,
    seedHex,
    if (mode != null) ...['12', '12', mode],
  ]);
  final err = StringBuffer();
  proc.stderr.transform(utf8.decoder).listen(err.write);
  final first = Completer<String>();
  proc.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
    if (!first.isCompleted && line.trim().startsWith('{')) first.complete(line);
  });
  unawaited(proc.exitCode.then((code) {
    if (!first.isCompleted) {
      first.completeError(StateError('node exited $code: $err'));
    }
  }));
  final line = await first.future.timeout(const Duration(minutes: 8));
  return R01cNode(proc, jsonDecode(line) as Map<String, dynamic>);
}

/// One request as a node saw it.
class SeenRequest {
  SeenRequest(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String body;

  /// Everything a node could read from this request.
  String get text {
    final raw = uri.toString();
    String plain;
    try {
      plain = Uri.decodeFull(raw);
    } catch (_) {
      plain = raw;
    }
    return '$raw\n$plain\n${headers.entries.map((e) => '${e.key}: ${e.value}').join('\n')}\n$body'
        .toLowerCase();
  }

  @override
  String toString() => '$method ${uri.path}${uri.hasQuery ? '?<${uri.queryParameters.keys.join(',')}>' : ''}';
}

/// What a lying node answers on a route. Null forwards to the real node.
typedef LieFor = Map<String, dynamic>? Function(SeenRequest request);

/// A loopback proxy that records every request and forwards it to [target].
class RecordingProxy {
  RecordingProxy._(this._server, this.target, this._lie);
  final HttpServer _server;

  /// The node the proxy forwards to. A test may set it after the proxy is up.
  String target;
  final LieFor? _lie;
  final List<SeenRequest> seen = [];
  final HttpClient _out = HttpClient();

  String get base => 'http://127.0.0.1:${_server.port}';
  int get port => _server.port;

  /// [port] 0 picks a free port. A fixed port is retried for two minutes.
  static Future<RecordingProxy> start(String target, {int port = 0, LieFor? lie}) async {
    HttpServer? server;
    final until = DateTime.now().add(const Duration(minutes: 2));
    for (;;) {
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
        break;
      } on SocketException {
        if (port == 0 || DateTime.now().isAfter(until)) rethrow;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    final proxy = RecordingProxy._(server, target, lie);
    server.listen(proxy._serve);
    return proxy;
  }

  Future<void> _serve(HttpRequest req) async {
    final body = await utf8.decodeStream(req);
    final headers = <String, String>{};
    req.headers.forEach((k, v) => headers[k.toLowerCase()] = v.join(','));
    final one = SeenRequest(req.method, req.uri, headers, body);
    seen.add(one);
    try {
      final lie = _lie?.call(one);
      if (lie != null) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(lie));
        await req.response.close();
        return;
      }
      final to = Uri.parse('$target${req.uri.path}${req.uri.hasQuery ? '?${req.uri.query}' : ''}');
      final fwd = await _out.openUrl(req.method, to);
      fwd.followRedirects = false;
      headers.forEach((k, v) {
        if (k == 'host' || k == 'content-length' || k == 'connection') return;
        fwd.headers.set(k, v);
      });
      if (body.isNotEmpty) fwd.add(utf8.encode(body));
      final got = await fwd.close();
      req.response.statusCode = got.statusCode;
      final type = got.headers.contentType;
      if (type != null) req.response.headers.contentType = type;
      await req.response.addStream(got);
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = 502;
        await req.response.close();
      } catch (_) {}
    }
  }

  /// Heights of the block body requests, in the order they arrived.
  List<int> get blockHeights => [
        for (final r in seen)
          if (r.uri.path == '/block' && r.uri.queryParameters['height'] != null)
            int.parse(r.uri.queryParameters['height']!),
      ];

  Future<void> stop() async {
    _out.close(force: true);
    await _server.close(force: true);
  }
}

/// Everything that names this wallet: the identity address, the view key,
/// the short and the full payment code, the fixed spend key, the admit base,
/// every dest and its dest20, every dest opening, and the first sixteen
/// Reserve portals' dest20 and portal id. The seed is listed too: nothing
/// may ever carry it.
Map<String, String> walletIdentifiers(ShearIdentity id, ShearLedger ledger, {Iterable<String> also = const []}) {
  final out = <String, String>{
    'identity address': id.address,
    'view key': id.viewKey,
    'payment code': id.paymentCode,
    'full payment code': id.paymentCodeFull,
    'seed': id.seedHex,
  };
  final seed = seedBytes(id);
  out['fixed spend key'] = hexOf(ed25519PublicFromSeed(seed));
  out['admit base'] = hexOf(admitBaseBytes(seed));
  final view = ledger.viewSecret;
  if (view != null && view.isNotEmpty) out['view secret'] = view;
  final dests = <String>{
    ledger.homeDest(id.address, paymentCode: id.paymentCode),
    ...ledger.moneyDests(id.address, paymentCode: id.paymentCode),
    ...ledger.syncDests(id.address, paymentCode: id.paymentCode),
    ...also,
  };
  var n = 0;
  for (final d in dests) {
    if (d.isEmpty) continue;
    n += 1;
    out['dest $n'] = d;
    final d20 = hash20FromAddress(d);
    if (d20 != null && d20.length == 20) out['dest20 $n'] = hexOf(d20);
    final open = ledger.destProofOpen(d);
    if (open != null && open.isNotEmpty) out['opening $n'] = open;
  }
  for (var i = 0; i < 16; i++) {
    final p20 = reservePortalDest20FromSeed(seed, i);
    if (p20 == null) continue;
    out['portal dest20 $i'] = hexOf(p20);
    final pid = reservePortalIdFromDest20(p20);
    if (pid != null) out['portal id $i'] = pid;
  }
  out.removeWhere((_, v) => v.length < 16);
  return out;
}

/// Query names and headers that exist only to name a wallet to a node.
const _namingQuery = ['address', 'dest', 'open', 'viewKey', 'login', 'portal', 'portalId'];

final _hexValue = RegExp(r'^[0-9a-fA-F]+$');

/// The forms one identifier can take on the wire: as given, percent-encoded,
/// and for a hex value also base64, base64url and a JSON number array.
List<String> _formsOf(String value) {
  final forms = <String>{value.toLowerCase(), Uri.encodeQueryComponent(value).toLowerCase()};
  if (value.length.isEven && value.length >= 32 && _hexValue.hasMatch(value)) {
    final bytes = [
      for (var i = 0; i < value.length; i += 2) int.parse(value.substring(i, i + 2), radix: 16),
    ];
    // Compared against lower-cased text, so base64 is matched without case.
    forms.add(base64.encode(bytes).toLowerCase());
    forms.add(base64Url.encode(bytes).toLowerCase());
    forms.add(bytes.join(','));
  }
  return forms.toList();
}

/// Why [r] names the wallet, one line per reason. Empty when it does not.
/// A reason says which kind of identifier, never its value.
List<String> leaksOf(SeenRequest r, Map<String, String> identifiers) {
  final out = <String>[];
  final text = r.text;
  final squashed = text.replaceAll(RegExp(r'\s'), '');
  identifiers.forEach((what, value) {
    for (final form in _formsOf(value)) {
      if (text.contains(form) || squashed.contains(form)) {
        out.add('$r carries the $what');
        break;
      }
    }
  });
  for (final k in _namingQuery) {
    if (r.uri.queryParameters.containsKey(k)) out.add('$r has query $k');
  }
  if (r.headers.containsKey('x-shear-open')) out.add('$r has the X-Shear-Open header');
  return out;
}

List<String> leaksIn(Iterable<SeenRequest> seen, Map<String, String> identifiers) => [
      for (final r in seen) ...leaksOf(r, identifiers),
    ];
