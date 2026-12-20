// My miner stats on the new chain (C-1159). The new chain's pool tells what it has seen of one
// worker tag at GET /api/miner/<tag> (pool/src/shear_http.js): no challenge, no session, no
// stats key. The wallet asks for its own worker tag (lib/qr/qr_worker_tag.dart: a name that is
// no wallet key, pay code or claim tag) and shows the pool's row. The pool sees this device's address, so
// nothing is asked before the user has said yes to that. The request carries nothing but the
// path: no cookie, no header of the wallet's own, no body.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'qr_worker_tag_rule.dart';

export 'qr_worker_tag_rule.dart';

import '../shear_read_sync.dart' show kPublicPoolHttp;
import '../shear_request_guard.dart' show parseMinerPoolUrl;
import '../shear_tip_tick.dart' show pinWalletHttp;

/// The panel reads the stats on this cadence while it is shown.
const Duration kQrMinerStatsRefresh = Duration(seconds: 15);

const String kQrMinerStatsNotAvailable = 'not available';
const String kQrMinerStatsLive = 'What the pool has seen of your worker tag.';
const String kQrMinerStatsOpening = 'Asking the pool.';
const String kQrMinerStatsNoTag = 'Say that this wallet mined, or set your miner\'s worker tag, both above. Until then no pool is asked.';
const String kQrMinerStatsNoPool = 'Set your pool under Closure, My pool.';
const String kQrMinerStatsBadPool = 'The pool address under Closure, My pool is not a pool URL. Nothing was sent.';
const String kQrMinerStatsUnknown = 'The pool has not seen this worker tag yet. Start your miner with it.';
const String kQrMinerStatsNoPoolAnswer = 'Could not reach the pool.';
const String kQrMinerStatsConsent = 'A pool that is not on this device will see this device\'s address. Nothing is sent until you say yes.';

/// A pool's answer: the HTTP status and the JSON object it sent, if it sent one.
class QrMinerStatsAnswer {
  const QrMinerStatsAnswer(this.status, this.body);
  final int status;
  final Map<String, dynamic>? body;
}

/// Where the wallet asks for `tag` at the pool the user set: https, or http on this device or a
/// private host; no path, query or user. Null when the address is no pool URL or the tag is no
/// worker tag: then nothing is asked.
Uri? qrMinerStatsUri(String poolAddress, String tag) {
  if (!qrWorkerTagOk(tag)) return null;
  var s = poolAddress.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  final base = parseMinerPoolUrl(s);
  if (base == null) return null;
  return Uri.parse('$base/api/miner/$tag');
}

/// The pool the stats are asked of: the one the user set under My pool; with none set, the
/// public pool on a public network (mainnet or the testnet), and none on a developer chain.
String qrEffectivePool(String set, {required bool publicNetwork}) => set.trim().isNotEmpty ? set : (publicNetwork ? kPublicPoolHttp : '');

String _rate(num v) {
  if (v >= 1e6) return '${(v / 1e6).toStringAsFixed(2)} MR/s';
  if (v >= 1e3) return '${(v / 1e3).toStringAsFixed(2)} kR/s';
  return '${v.toStringAsFixed(1)} R/s';
}

/// The rows the panel shows, in order: (label, value). A figure the answer does not carry reads
/// [kQrMinerStatsNotAvailable], never a placeholder.
List<(String, String)> qrMinerStatsRows(Map<String, dynamic> s) {
  String n(Object? v) => v is int && v >= 0 ? '$v' : kQrMinerStatsNotAvailable;
  final tag = s['tag'];
  final connected = s['connected'];
  final hashrate = s['hashrate'];
  return [
    ('Worker tag', tag is String && tag.isNotEmpty ? tag : kQrMinerStatsNotAvailable),
    ('Connected', connected is bool ? (connected ? 'yes' : 'no') : kQrMinerStatsNotAvailable),
    ('Miners connected', n(s['connections'])),
    ('Hashrate', hashrate is num && hashrate >= 0 ? _rate(hashrate) : kQrMinerStatsNotAvailable),
    ('Accepted shares', n(s['accepted'])),
    ('Stale shares', n(s['stale'])),
    ('Refused shares', n(s['refused'])),
    ('Blocks found', n(s['blocks'])),
  ];
}

/// One GET to the pool on the wallet's pinned dial: no redirect, a bounded wait and a bounded
/// answer.
Future<QrMinerStatsAnswer> qrMinerStatsFetch(Uri uri, {int most = 16 * 1024}) async {
  const wait = Duration(seconds: 10);
  final client = HttpClient()..connectionTimeout = wait;
  pinWalletHttp(client, allowPublic: () => true);
  try {
    final req = await client.getUrl(uri).timeout(wait);
    req.followRedirects = false;
    req.maxRedirects = 0;
    req.persistentConnection = false;
    final res = await req.close().timeout(wait);
    final bytes = <int>[];
    await for (final chunk in res.timeout(wait)) {
      bytes.addAll(chunk);
      if (bytes.length > most) throw const FormatException('long');
    }
    Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      parsed = null;
    }
    return QrMinerStatsAnswer(res.statusCode, parsed is Map ? parsed.cast<String, dynamic>() : null);
  } finally {
    client.close(force: true);
  }
}

class QrMinerStats extends StatefulWidget {
  const QrMinerStats({
    super.key,
    required this.workerTag,
    required this.poolAddress,
    required this.remoteConsent,
    this.askRemoteConsent,
    this.fetch = qrMinerStatsFetch,
  });

  /// The wallet's worker tag (Flux), or empty when it has none yet.
  final String workerTag;

  /// The pool the user set under My pool, or empty.
  final String poolAddress;

  /// The user has said yes to hosts off this device seeing this device's address.
  final bool remoteConsent;

  /// Asks for that yes; true when given.
  final Future<bool> Function()? askRemoteConsent;
  final Future<QrMinerStatsAnswer> Function(Uri uri) fetch;

  @override
  State<QrMinerStats> createState() => _QrMinerStatsState();
}

class _QrMinerStatsState extends State<QrMinerStats> {
  Timer? _timer;
  Map<String, dynamic>? _stats;
  String _state = kQrMinerStatsOpening;
  bool _consented = false;
  // Grows each time what is asked changes; the read in flight, by the question it is for.
  int _gen = 0;
  int? _reading;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _consented = widget.remoteConsent;
    _start();
  }

  @override
  void didUpdateWidget(QrMinerStats old) {
    super.didUpdateWidget(old);
    if (old.workerTag != widget.workerTag || old.poolAddress != widget.poolAddress || old.remoteConsent != widget.remoteConsent) {
      if (widget.remoteConsent) _consented = true;
      // A yes taken back stops the asking.
      if (old.remoteConsent && !widget.remoteConsent) _consented = false;
      _start();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _start() {
    _gen += 1;
    _timer?.cancel();
    _timer = null;
    _stats = null;
    if (widget.workerTag.isEmpty) {
      _state = kQrMinerStatsNoTag;
      return;
    }
    if (widget.poolAddress.trim().isEmpty) {
      _state = kQrMinerStatsNoPool;
      return;
    }
    final uri = qrMinerStatsUri(widget.poolAddress, widget.workerTag);
    if (uri == null) {
      _state = kQrMinerStatsBadPool;
      return;
    }
    if (!_consented) {
      _state = kQrMinerStatsConsent;
      return;
    }
    _state = kQrMinerStatsOpening;
    unawaited(_read(uri));
    _timer = Timer.periodic(kQrMinerStatsRefresh, (_) => unawaited(_read(uri)));
  }

  Future<void> _read(Uri uri) async {
    // What is asked may change while an answer is on its way (_start): each read belongs to
    // the question it was made for, and an answer to an earlier one is dropped.
    final gen = _gen;
    if (_reading == gen) return;
    _reading = gen;
    String state;
    Map<String, dynamic>? stats;
    try {
      final got = await widget.fetch(uri);
      final body = got.body;
      if (got.status == 200 && body != null && body['ok'] == true && body['tag'] == widget.workerTag) {
        stats = body;
        state = kQrMinerStatsLive;
      } else if (got.status == 404 && body != null && body['reason'] == 'unknown_miner') {
        state = kQrMinerStatsUnknown;
      } else {
        state = kQrMinerStatsNoPoolAnswer;
      }
    } catch (_) {
      state = kQrMinerStatsNoPoolAnswer;
    } finally {
      if (_reading == gen) _reading = null;
    }
    if (!mounted || gen != _gen) return;
    setState(() {
      _state = state;
      _stats = stats;
    });
  }

  Future<void> _ask() async {
    final ask = widget.askRemoteConsent;
    if (ask == null || _asking) return;
    setState(() => _asking = true);
    var ok = false;
    try {
      ok = await ask();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _asking = false;
      if (ok) {
        _consented = true;
        _start();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final stats = _stats;
    return Column(
      key: const Key('qr-miner-stats'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('My miner stats', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text(_state, key: const Key('qr-miner-stats-state')),
        if (_state == kQrMinerStatsConsent && widget.askRemoteConsent != null) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key('qr-miner-stats-consent'),
            onPressed: _asking ? null : () => unawaited(_ask()),
            child: const Text('Ask the pool'),
          ),
        ],
        if (stats != null) ...[
          const SizedBox(height: 8),
          for (final (label, value) in qrMinerStatsRows(stats))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(label),
                  const SizedBox(width: 12),
                  Flexible(child: Text(value, key: Key('qr-miner-stats-$label'), textAlign: TextAlign.right)),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
