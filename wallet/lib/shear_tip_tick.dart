import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'shear_json_bounds.dart';
import 'shear_request_guard.dart';

/// Installed by the consent library. Connects to the address just resolved
/// and keeps the URI host as SNI and the Host header.
///
/// [proxyHost] is the configured proxy. The pin connects to that proxy after
/// the same refusal checks. It does not dial the target directly instead.
typedef WalletConnect = Future<ConnectionTask<Socket>> Function(
  Uri uri, {
  required bool allowPublic,
  String? proxyHost,
  int? proxyPort,
});

WalletConnect? walletConnect;

/// [HttpClient.connectionFactory] is a setter only. This records each client
/// whose factory [pinWalletHttp] assigned.
final Expando<bool> _walletConnectPinned = Expando<bool>('walletConnectPinned');

/// True after [pinWalletHttp] installed the consent dial on [client].
bool walletConnectPinned(HttpClient client) => _walletConnectPinned[client] == true;

/// Per-launch secret for the sidecar RPC. Empty until that process is spawned.
/// Memory only. Never written to shewall.bin or session.json.
String? localRpcToken;

/// Port of the node that [localRpcToken] belongs to. Other loopback ports
/// do not receive the header.
int? localRpcPort;

/// Header the sidecar node requires when [localRpcToken] is set.
const kLocalRpcTokenHeader = 'X-Shear-Rpc-Token';

bool _loopbackRpcHost(String host) {
  final name = host.toLowerCase();
  return name == '127.0.0.1' || name == 'localhost' || name == '::1';
}

/// Loopback RPC on the configured node port only. Public hosts never receive the token.
void stampLocalRpc(HttpClientRequest req, Uri uri) {
  final token = localRpcToken;
  final port = localRpcPort;
  if (token == null || token.isEmpty || port == null) return;
  if (!_loopbackRpcHost(uri.host)) return;
  if (uri.port != port) return;
  req.headers.set(kLocalRpcTokenHeader, token);
}

/// Install the launch token for this isolate. [spec] drops the fields so a
/// later export cannot persist them.
void armLocalRpcFromSpec(Map<String, dynamic> spec) {
  final token = spec.remove('rpcToken')?.toString().trim() ?? '';
  final rawPort = spec.remove('rpcPort');
  final port = rawPort is num ? rawPort.toInt() : int.tryParse(rawPort?.toString() ?? '');
  if (token.isEmpty || port == null || port < 1 || port > 65535) {
    localRpcToken = null;
    localRpcPort = null;
    return;
  }
  localRpcToken = token;
  localRpcPort = port;
}

/// A separate CLI process has no UI isolate. The token stays in this process
/// when the environment names it. Nothing here writes the token to disk.
void armLocalRpcFromEnv(Map<String, String> env) {
  final token = (env['SHEAR_RPC_TOKEN'] ?? '').trim();
  final port = int.tryParse(env['SHEAR_RPC_PORT'] ?? '') ?? 18332;
  if (token.isEmpty || port < 1 || port > 65535) {
    localRpcToken = null;
    localRpcPort = null;
    return;
  }
  localRpcToken = token;
  localRpcPort = port;
}

/// Every wallet [HttpClient] dials through [walletConnect] when it is set.
void pinWalletHttp(HttpClient client, {required bool Function() allowPublic}) {
  final connect = walletConnect;
  if (connect == null) return;
  // SecureSocket.secure uses default validation. A callback must not weaken it.
  client.badCertificateCallback = null;
  client.connectionFactory = (uri, proxyHost, proxyPort) {
    return connect(
      uri,
      allowPublic: allowPublic(),
      proxyHost: proxyHost,
      proxyPort: proxyPort,
    );
  };
  _walletConnectPinned[client] = true;
}

/// Accrual-tick guard for Continuum tip polls.
///
/// [tipBusy] clears when the pass finishes. A timeout does not clear it
/// while that pass is still running, so the next tick cannot start a second
/// native hash.
const kWalletTipTimeout = Duration(seconds: 8);

/// Pre-login tip read. A host that accepts and never answers must not hold
/// the single pass.
const kPreloginPassTimeout = Duration(seconds: 8);

Future<void> runPreloginOnce({
  required Future<void> Function() work,
  Duration timeout = kPreloginPassTimeout,
}) {
  return work().timeout(timeout);
}
/// Connect Bare asks for the tip and any seals still missing, on this cadence.
const kWalletHotPoll = Duration(seconds: 8);
const kWalletIdlePoll = Duration(seconds: 8);
const kWalletVaultGap = Duration(seconds: 30);

bool walletPollIsHot({
  required bool tipMoved,
  required bool pendingReceive,
  required bool historyBehindTip,
}) =>
    tipMoved || pendingReceive || historyBehindTip;

bool walletShouldPoll({
  required DateTime lastPoll,
  required DateTime now,
  required bool hot,
}) {
  final gap = now.difference(lastPoll);
  if (hot) return !lastPoll.isAfter(now) && gap >= kWalletHotPoll;
  return gap >= kWalletIdlePoll;
}

Future<void> runTipAccrualTick({
  required bool busy,
  required void Function(bool) setBusy,
  required Future<void> Function() work,
  Duration timeout = kWalletTipTimeout,
}) async {
  if (busy) return;
  setBusy(true);
  var done = false;
  final job = work().whenComplete(() {
    done = true;
  });
  try {
    await job.timeout(timeout);
  } catch (_) {
    // Keep last good sealed tip. Next tick retries once this pass finishes.
  } finally {
    if (done) {
      setBusy(false);
    } else {
      unawaited(
        job.whenComplete(() {
          setBusy(false);
        }),
      );
    }
  }
}

/// The most text one pending node SSE frame may hold before the stream is
/// dropped. A tip frame (node rpc.js pushEvent: `event: tip`, `data:` height
/// and hash) is about 120 bytes; a reorg frame on the same stream lists every
/// dropped txid, so the cap leaves room for a deep reorg.
const kSseFrameMax = 1024 * 1024;

/// Height from one node SSE frame. Only a `tip` event counts.
int? nodeTipHeightFromSse(String frame) {
  var tip = false;
  int? height;
  for (final raw in frame.split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line.startsWith('event:')) {
      tip = line.substring('event:'.length).trim() == 'tip';
    } else if (tip && line.startsWith('data:')) {
      try {
        final data = line.substring('data:'.length).trim();
        if (!jsonNestingOk(data)) continue;
        final decoded = jsonDecode(data);
        if (decoded is Map) {
          final h = decoded['height'];
          if (h is num && h > 0) height = h.toInt();
        }
      } catch (_) {}
    }
  }
  return tip ? height : null;
}

/// LAG-6 (owner rulings, 24 Nov 2026): an open, online wallet is always at
/// the tip; 3 s from a block landing is the hard cap. No wait this wallet
/// chooses while it is online may reach that cap.
const kTipFollowCap = Duration(seconds: 3);

/// The wait before the tip stream is opened again after [failures] failures
/// in a row (a refused connect, a non-200, a stream that ended with no tip).
/// The first retry is at once; no wait is over a second.
Duration nodeTipReconnectDelay(int failures) {
  if (failures <= 0) return Duration.zero;
  if (failures == 1) return const Duration(milliseconds: 250);
  if (failures == 2) return const Duration(milliseconds: 500);
  return const Duration(seconds: 1);
}

/// The wait before the next notes read while the wallet's notes are still
/// behind its sealed tip after [kicks] reads. It never ends: an open wallet
/// keeps reading until it is at the tip.
Duration tipNoteKickDelay(int kicks) =>
    kicks < 4 ? const Duration(milliseconds: 400) : const Duration(seconds: 1);

/// Follow the node's `/events` stream. A dropped stream is opened again at
/// once, then after [nodeTipReconnectDelay].
///
/// Owner GO by card (24 Nov 2026): on Android and Connect bare the same
/// stream is held to the public node the user already consented to
/// ([allowPublic]; the remote warning seen, [warned]). The request is the
/// guarded `GET /events`: no query, no body, no wallet identifier
/// ([identifiers] are checked against it and never sent). A host off this
/// device is never dialled without that consent: [onRefused] names why and
/// the stream ends. [onStream] says when the stream is up and when it is
/// down, so a caller can poll only while it is down ([TipWatch]).
Future<void> listenNodeTips({
  required String base,
  required bool Function() cancelled,
  required void Function(int height) onTip,
  bool warned = false,
  bool Function()? allowPublic,
  Iterable<String> Function()? identifiers,
  void Function(bool up)? onStream,
  void Function(String reason)? onRefused,
  void Function(void Function() close)? onClient,
}) async {
  final root = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  final uri = Uri.parse('$root/events');
  final offDevice = remoteWarningNeeded(uri.toString());
  bool consented() => allowPublic?.call() ?? false;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  pinWalletHttp(client, allowPublic: consented);
  // The caller can close the connection at once (app in the background).
  onClient?.call(() => client.close(force: true));
  var failures = 0;
  try {
    while (!cancelled()) {
      try {
        final refusal = requestRefusal(
          method: 'GET',
          uri: uri,
          host: hostClassOf(uri.toString()),
          identifiers: identifiers?.call() ?? const <String>[],
          remoteWarningSeen: warned,
        );
        // The guard's order: the remote warning first, then the route and
        // the identifier check; then the consent to dial a public host.
        if (refusal != null) {
          onRefused?.call(refusal);
          break;
        }
        if (offDevice && !consented()) {
          onRefused?.call('public_consent');
          break;
        }
        final req = await client.getUrl(uri);
        stampLocalRpc(req, uri);
        req.followRedirects = false;
        req.maxRedirects = 0;
        req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
        // Round 46: a node that never answers the stream request is cut off.
        final res = await closeBounded(req);
        if (res.statusCode != 200) {
          // Not read (C-715): an endless error body must not hold the stream.
          await discardBody(res);
          await Future<void>.delayed(nodeTipReconnectDelay(failures++));
          continue;
        }
        onStream?.call(true);
        // Review lane, C-715 (7 Dec 2026): unbounded body read. One pending
        // frame is held, at most [kSseFrameMax]; only new text is scanned, so
        // a stream of tiny chunks costs no re-copy of what is held.
        final pending = StringBuffer();
        var pendingEndsNl = false;
        var sawTip = false;
        await for (final chunk in res.transform(utf8.decoder)) {
          if (cancelled()) break;
          var start = 0;
          for (var i = 0; i < chunk.length; i++) {
            if (chunk.codeUnitAt(i) != 0x0a) continue;
            final prevNl = i > start ? chunk.codeUnitAt(i - 1) == 0x0a : pendingEndsNl;
            if (!prevNl) continue;
            final whole = '$pending${chunk.substring(start, i + 1)}';
            final frame = whole.substring(0, whole.length - 2);
            pending.clear();
            pendingEndsNl = false;
            start = i + 1;
            final height = nodeTipHeightFromSse(frame);
            if (height != null) {
              sawTip = true;
              failures = 0;
              onTip(height);
            }
          }
          if (start < chunk.length) {
            pending.write(chunk.substring(start));
            pendingEndsNl = chunk.codeUnitAt(chunk.length - 1) == 0x0a;
          }
          // No blank line within the cap: drop the stream (a failure below).
          if (pending.length > kSseFrameMax) throw const HttpBodyTooLarge(kSseFrameMax);
        }
        // The stream ended. One that carried a tip is opened again at once;
        // one that carried none counts as a failure.
        onStream?.call(false);
        if (cancelled()) break;
        if (!sawTip) await Future<void>.delayed(nodeTipReconnectDelay(failures++));
      } catch (_) {
        onStream?.call(false);
        if (cancelled()) break;
        await Future<void>.delayed(nodeTipReconnectDelay(failures++));
      }
    }
  } finally {
    onStream?.call(false);
    client.close(force: true);
  }
}

/// The tip poll a wallet runs ONLY while its tip stream is down (owner GO,
/// 24 Nov 2026): about a second, never near the 3 s cap.
const kTipPollWhileStreamDown = Duration(seconds: 1);

/// One tip stream and its fallback, for a wallet whose node is not on this
/// device (Android, Connect bare). While the stream is up every tip comes
/// from it and nothing is polled. While it is down (not connected yet, a
/// failure, a refusal) [readTip] is asked every [pollEvery]; the stream
/// keeps reconnecting ([nodeTipReconnectDelay]) and the poll stops the moment
/// it is back. Each height is handed to [onTip] once, in rising order.
///
/// Foreground only (owner, 24 Nov 2026): [close] ends it at once when the app
/// goes to the background or the screen goes off: the connection is closed,
/// the poll timer is cancelled, nothing is left running. On resume the caller
/// starts a new watch, whose first act is one catch-up tip read, then the
/// stream.
class TipWatch {
  TipWatch({
    required this.base,
    required this.cancelled,
    required this.onTip,
    required this.readTip,
    this.warned = false,
    this.allowPublic,
    this.identifiers,
    this.pollEvery = kTipPollWhileStreamDown,
  });

  final String base;
  final bool Function() cancelled;
  final void Function(int height) onTip;
  final Future<int> Function() readTip;
  final bool warned;
  final bool Function()? allowPublic;
  final Iterable<String> Function()? identifiers;
  final Duration pollEvery;

  /// The stream is connected now.
  bool streamUp = false;

  /// Why the stream was refused before any dial, or null.
  String? refused;

  /// Tip reads made while the stream was down.
  int polls = 0;

  /// The catch-up read made when the watch starts (app open, resume).
  int catchUps = 0;
  int _last = 0;
  bool _closed = false;
  void Function()? _closeClient;
  Timer? _timer;
  Completer<void>? _wake;

  bool get closed => _closed;

  /// True while a poll timer is pending.
  bool get timerPending => _timer?.isActive ?? false;

  /// Ends the watch now: the stream's connection is closed, the poll timer
  /// is cancelled, and no read or timer is left behind.
  void close() {
    _closed = true;
    streamUp = false;
    _timer?.cancel();
    _timer = null;
    final wake = _wake;
    _wake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
    _closeClient?.call();
  }

  /// Tests: stands in for "this watch's host is off this device".
  static bool Function(String base)? debugOffDevice;

  /// The watch is held to a host off this device: the stream that needs the
  /// user's consent before it dials ([listenNodeTips]).
  bool get offDevice => (debugOffDevice ?? remoteWarningNeeded)(base);

  /// WH12-4: the user withdrew the public-node consent. A watch held to a
  /// host off this device ends now ([close]: the open connection is closed,
  /// the poll stops), so that host stops seeing this device at once. A watch
  /// on this device's own node is left running. Returns whether it ended; a
  /// new watch starts only once consent is given again.
  bool endOnConsentWithdrawn() {
    if (!offDevice) return false;
    close();
    return true;
  }

  bool _done() => _closed || cancelled();

  Future<void> _sleep(Duration d) {
    final c = Completer<void>();
    _wake = c;
    _timer = Timer(d, () {
      if (!c.isCompleted) c.complete();
    });
    return c.future;
  }

  void _tip(int height) {
    if (height <= _last) return;
    _last = height;
    onTip(height);
  }

  Future<void> run() async {
    // The catch-up read: where the node is now, before the stream says more.
    if (!_done()) {
      catchUps += 1;
      try {
        _tip(await readTip());
      } catch (_) {}
    }
    if (_done()) return;
    final stream = listenNodeTips(
      base: base,
      cancelled: _done,
      onTip: (h) {
        if (!_closed) _tip(h);
      },
      warned: warned,
      allowPublic: allowPublic,
      identifiers: identifiers,
      onStream: (up) => streamUp = up && !_closed,
      onRefused: (why) => refused = why,
      onClient: (close) => _closeClient = close,
    );
    while (!_done()) {
      await _sleep(pollEvery);
      if (_done()) break;
      if (streamUp) continue;
      polls += 1;
      try {
        _tip(await readTip());
      } catch (_) {}
    }
    await stream;
  }
}
