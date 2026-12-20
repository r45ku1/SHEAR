// The Privacy VPN vortice: Continuum's view of the Shear Privacy VPN app on this device.
//
// The tunnel never runs in the wallet (the guard in test/qr_guard_sites_test.dart stays):
// it runs in the separate Shear Privacy VPN app, and this vortice asks that app, over its
// loopback control API, what the tunnel is doing and to connect or disconnect it. The
// one connection this file opens goes to 127.0.0.1:47830 and nowhere else; it carries the
// pairing code the app shows, and nothing of the wallet. One country: Finland.
//
// Control API: GET /v1/status, POST /v1/connect {"country":"FI","killSwitch":bool},
// POST /v1/disconnect {} with Authorization: Bearer <pairing code>; GET /v1/hello needs no code.
// Billing (C-1241, qr_privacy_vpn_billing.dart): the status carries the node's bill; POST
// /v1/credit hands the app this wallet's bearer credit, POST /v1/receipt a payment's opening.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'qr_privacy_vpn_billing.dart';

/// The vortice's program id.
const String kQrPrivacyVpnProgram = 'shear-privacy-vpn-v1';
const String kQrPrivacyVpnName = 'Privacy VPN';

/// The app's control port, on the loopback address only.
const int kQrPrivacyVpnPort = 47830;
const String kQrPrivacyVpnAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const int kQrPrivacyVpnAnswerCap = 16384;

/// The pairing code in its kept form (24 characters, no dashes), or null when it is not one.
String? qrPrivacyVpnCode(String text) {
  final t = text.trim().toUpperCase().replaceAll('-', '').replaceAll(' ', '');
  if (t.length != 24) return null;
  for (final c in t.split('')) {
    if (!kQrPrivacyVpnAlphabet.contains(c)) return null;
  }
  return t;
}

/// What the app says about its tunnel.
class QrVpnStatus {
  const QrVpnStatus({
    required this.state,
    this.label = 'Finland',
    this.killSwitch = false,
    this.connectedFor = 0,
    this.error,
    this.dns = 'off',
    this.ipv6 = 'off',
    this.bill,
  });

  /// off, connecting, on, lost, error; and on this side also: noApp (nothing answers on the
  /// port), pairing (the app refused the code), unknown (not asked yet).
  final String state;
  final String label;
  final bool killSwitch;
  final int connectedFor;
  final String? error;
  final String dns;
  final String ipv6;

  /// The node's bill while the app knows it; null for a node that does not bill.
  final QrVpnBill? bill;

  bool get wanted => state == 'on' || state == 'connecting' || state == 'lost';

  static QrVpnStatus fromJson(Object? j) {
    if (j is! Map) return const QrVpnStatus(state: 'error', error: 'The app gave an answer this wallet does not read.');
    const states = {'off', 'connecting', 'on', 'lost', 'error'};
    final s = j['state'];
    return QrVpnStatus(
      state: s is String && states.contains(s) ? s : 'error',
      label: j['label'] == 'Finland' ? 'Finland' : 'Finland',
      killSwitch: j['killSwitch'] == true,
      connectedFor: j['connectedFor'] is int ? j['connectedFor'] as int : 0,
      error: j['error'] is String ? j['error'] as String : null,
      dns: j['dns'] == 'tunnel only' ? 'tunnel only' : 'off',
      ipv6: j['ipv6'] == 'blocked' ? 'blocked' : 'off',
      bill: QrVpnBill.fromJson(j['billing']),
    );
  }
}

typedef QrVpnDial = Future<Socket> Function();

/// The one dial: the loopback address, the app's port.
Future<Socket> qrPrivacyVpnDial() =>
    Socket.connect(InternetAddress.loopbackIPv4, kQrPrivacyVpnPort, timeout: const Duration(seconds: 2));

/// The app's loopback control API.
class QrPrivacyVpnLink {
  QrPrivacyVpnLink({QrVpnDial? dial}) : _dial = dial ?? qrPrivacyVpnDial;
  final QrVpnDial _dial;

  Future<({int code, Object? body})> _call(String method, String path, String? code, [Map<String, Object?>? body]) async {
    final Socket s;
    try {
      s = await _dial();
    } on SocketException {
      return (code: 0, body: null);
    } on TimeoutException {
      return (code: 0, body: null);
    }
    try {
      final raw = body == null ? null : utf8.encode(jsonEncode(body));
      final head = StringBuffer()
        ..write('$method $path HTTP/1.1\r\n')
        ..write('Host: 127.0.0.1:$kQrPrivacyVpnPort\r\n')
        ..write('Connection: close\r\n');
      if (code != null) head.write('Authorization: Bearer $code\r\n');
      if (raw != null) head.write('Content-Type: application/json\r\nContent-Length: ${raw.length}\r\n');
      head.write('\r\n');
      s.add(utf8.encode(head.toString()));
      if (raw != null) s.add(raw);
      await s.flush();
      final got = <int>[];
      await for (final chunk in s.timeout(const Duration(seconds: 15))) {
        got.addAll(chunk);
        if (got.length > kQrPrivacyVpnAnswerCap) return (code: -1, body: null);
      }
      return qrPrivacyVpnParse(got);
    } catch (_) {
      return (code: -1, body: null);
    } finally {
      s.destroy();
    }
  }

  /// Whether the Shear Privacy VPN app answers on this device.
  Future<bool> present() async {
    final r = await _call('GET', '/v1/hello', null);
    final b = r.body;
    return r.code == 200 && b is Map && b['app'] == 'shear-privacy-vpn';
  }

  QrVpnStatus _of(({int code, Object? body}) r) {
    if (r.code == 0) return const QrVpnStatus(state: 'noApp');
    if (r.code == 401) return const QrVpnStatus(state: 'pairing');
    if (r.code != 200) return const QrVpnStatus(state: 'error', error: 'The app did not answer as it should.');
    return QrVpnStatus.fromJson(r.body);
  }

  Future<QrVpnStatus> status(String code) async => _of(await _call('GET', '/v1/status', code));
  Future<QrVpnStatus> connect(String code, {required bool killSwitch}) async =>
      _of(await _call('POST', '/v1/connect', code, {'country': 'FI', 'killSwitch': killSwitch}));
  Future<QrVpnStatus> disconnect(String code) async => _of(await _call('POST', '/v1/disconnect', code, {}));

  /// Hands the app this wallet's bearer credit (the app keeps it in memory only) and the rate
  /// the user agreed to. The app needs the pairing code; nothing else of the wallet goes.
  Future<bool> credit(String code, String secret, BigInt? consentedRate) async {
    final r = await _call('POST', '/v1/credit', code, {'credit': secret, if (consentedRate != null) 'consentedRate': consentedRate.toInt()});
    return r.code == 200;
  }

  /// Hands the app a payment's opening; the answer is the node's: {state, bytesLeft, reason}.
  Future<Map<String, Object?>?> receipt(String code, Map<String, Object?> body) async {
    final r = await _call('POST', '/v1/receipt', code, body);
    final b = r.body;
    if (r.code != 200 || b is! Map || b['state'] is! String) return null;
    return Map<String, Object?>.from(b);
  }
}

/// An HTTP/1.1 answer: its status code and JSON body (-1 when it is not one).
({int code, Object? body}) qrPrivacyVpnParse(List<int> raw) {
  final text = utf8.decode(raw, allowMalformed: true);
  final cut = text.indexOf('\r\n\r\n');
  if (cut < 0) return (code: -1, body: null);
  final m = RegExp(r'^HTTP/1\.[01] (\d{3}) ').firstMatch(text);
  if (m == null) return (code: -1, body: null);
  Object? body;
  try {
    body = jsonDecode(text.substring(cut + 4));
  } catch (_) {
    body = null;
  }
  return (code: int.parse(m.group(1)!), body: body);
}

// ---- What the vortice says (the Restore Privacy app's words).

const String kQrVpnIntro =
    'Shear Privacy VPN sends this device\'s traffic through Finland. No account, no login, no logs. '
    'The tunnel runs in the Shear Privacy VPN app; this vortice shows it and switches it on and off.';
const String kQrVpnNoApp = 'The Shear Privacy VPN app is not running on this device. Open it (or install it), then come back.';
const String kQrVpnPairing = 'Paste the pairing code from the app: Settings, Pairing code for Continuum.';
const String kQrVpnPairingWrong = 'The app refused this pairing code. Copy it again from the app\'s Settings.';
const String kQrVpnCodeShape = 'A pairing code is 24 letters and digits, in six groups of four.';

String qrVpnTitle(QrVpnStatus s) {
  switch (s.state) {
    case 'on':
      return 'Connected — VPN active; IPv6 ISP path blocked';
    case 'connecting':
      return 'Connecting…';
    case 'lost':
      return s.killSwitch ? 'Reconnecting — traffic is blocked until the tunnel is back' : 'Reconnecting — traffic waits for the tunnel';
    case 'off':
      return 'Disconnected';
    case 'noApp':
      return 'App not running';
    case 'pairing':
      return 'Not paired';
    case 'unknown':
      return 'Asking the app…';
  }
  return 'Not connected';
}

String qrVpnLine(QrVpnStatus s) {
  switch (s.state) {
    case 'on':
      final m = s.connectedFor ~/ 60;
      return 'Exit: Finland · connected ${m == 0 ? '${s.connectedFor}s' : '${m}m'}';
    case 'connecting':
      return 'Reaching the Finland node…';
    case 'lost':
      return 'The link to Finland went quiet. The app is trying again.';
    case 'off':
      return 'Choose Connect to send your traffic through Finland.';
    case 'noApp':
      return kQrVpnNoApp;
    case 'pairing':
      return kQrVpnPairingWrong;
    case 'unknown':
      return '';
  }
  return s.error ?? 'Could not connect. Nothing was changed.';
}

String qrVpnPosture(QrVpnStatus s) {
  if (s.state != 'on') return 'Leak risk: Unprotected';
  return s.dns == 'tunnel only' && s.ipv6 == 'blocked' ? 'Leak risk: Minimal (this session)' : 'Leak risk: Partial';
}
