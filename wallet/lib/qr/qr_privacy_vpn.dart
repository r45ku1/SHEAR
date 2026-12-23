// The Privacy VPN vortice: Continuum's view of the Shear Privacy VPN app on this device.
//
// The tunnel never runs in the wallet (the guard in test/qr_guard_sites_test.dart stays):
// it runs in the separate Shear Privacy VPN app, and this vortice asks that app, over its
// loopback control API, what the tunnel is doing and to connect or disconnect it. The
// one connection this file opens goes to 127.0.0.1:47830 and nowhere else. One exit, shown as
// ShearVPN.
//
// Control API, api 2 (ShearPrivacyVPN docs/PROTOCOL.md): GET /v1/status, POST /v1/connect
// {"country":"FI","killSwitch":bool}, POST /v1/disconnect {}; GET /v1/hello needs no code.
// Billing (qr_privacy_vpn_billing.dart): the status carries the node's bill; POST /v1/credit
// hands the app this wallet's bearer credit, POST /v1/receipt a payment's opening.
//
// Any program can listen on that port while the app is not running, so the pairing code
// itself never crosses it: every call is signed with a key made from the code (X-Spv-Auth),
// nothing is taken from an answer unless it proves the app holds the code too (X-Spv-Proof),
// and the credit and an opening are sealed with that key. An answer that does not prove
// itself is "impostor": no status, no bill, nothing paid.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as c;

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

// ---- Control API v2: the key, the signature, the proof and the seal (as the app computes them).

/// The key both ends make from the pairing code (24 characters, as [qrPrivacyVpnCode] keeps it).
List<int> qrVpnControlKey(String code) =>
    c.Hmac(c.sha256, ascii.encode(code)).convert(ascii.encode('spv control v2')).bytes;

List<int> _mac(List<int> key, List<List<int>> parts) {
  final out = <int>[];
  for (var i = 0; i < parts.length; i++) {
    if (i > 0) out.add(10);
    out.addAll(parts[i]);
  }
  return c.Hmac(c.sha256, key).convert(out).bytes;
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

String qrVpnAuthHeader(List<int> key, String method, String path, int t, List<int> nonce, List<int> body) {
  final n = _hex(nonce);
  final m = _mac(key, [ascii.encode('req'), ascii.encode(method), ascii.encode(path), ascii.encode('$t'), ascii.encode(n), body]);
  return '$t.$n.${_hex(m)}';
}

String qrVpnProof(List<int> key, String nonce, int status, List<int> body) =>
    _hex(_mac(key, [ascii.encode('res'), ascii.encode(nonce), ascii.encode('$status'), body]));

/// [field] (hex) sealed for the call with [nonce] (hex) under [label].
String qrVpnSeal(List<int> key, String label, String nonce, String field) {
  final raw = [for (var i = 0; i < field.length; i += 2) int.parse(field.substring(i, i + 2), radix: 16)];
  final stream = <int>[];
  for (var i = 0; stream.length < raw.length; i++) {
    stream.addAll(_mac(key, [ascii.encode('seal'), ascii.encode(label), ascii.encode(nonce), ascii.encode('$i')]));
  }
  return _hex([for (var i = 0; i < raw.length; i++) raw[i] ^ stream[i]]);
}

bool _same(String a, String b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return d == 0;
}

/// What the app says about its tunnel.
class QrVpnStatus {
  const QrVpnStatus({
    required this.state,
    this.label = 'ShearVPN',
    this.killSwitch = false,
    this.connectedFor = 0,
    this.error,
    this.dns = 'off',
    this.ipv6 = 'off',
    this.bill,
  });

  /// off, connecting, on, lost, error; and on this side also: noApp (nothing answers on the
  /// port), pairing (the app refused the code), impostor (something answers that does not
  /// hold the code), unknown (not asked yet).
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
      label: 'ShearVPN',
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
  QrPrivacyVpnLink({QrVpnDial? dial, DateTime Function()? now, Random? random, this.callLimit = const Duration(seconds: 20)})
      : _dial = dial ?? qrPrivacyVpnDial,
        _clock = now ?? DateTime.now,
        _random = random ?? Random.secure();
  final QrVpnDial _dial;
  final DateTime Function() _clock;
  final Random _random;

  /// How long one call may take, its whole answer included (a disconnect, three times this).
  final Duration callLimit;

  final Set<Socket> _open = {};
  int _cancels = 0;

  /// Ends every call in flight (the wallet is closing). A later call dials as before.
  void cancel() {
    _cancels++;
    for (final s in _open.toList()) {
      s.destroy();
    }
  }

  /// code 0: nothing answered; -1: not an answer; -2: an answer that does not prove itself.
  /// [seal] names the body fields sealed for this call.
  /// [limit] bounds the whole answer, not only the gap between its bytes: a program that
  /// sends a byte now and then holds a call no longer than this.
  Future<({int code, Object? body})> _call(String method, String path, String? code,
      [Map<String, Object?>? body, Set<String> seal = const {}, Duration? limit]) async {
    final within = limit ?? callLimit;
    final Socket s;
    final cancels = _cancels;
    try {
      s = await _dial();
    } on SocketException {
      return (code: 0, body: null);
    } on TimeoutException {
      return (code: 0, body: null);
    }
    if (cancels != _cancels) {
      s.destroy();
      return (code: 0, body: null);
    }
    _open.add(s);
    try {
      final key = code == null ? null : qrVpnControlKey(code);
      final nonce = List<int>.generate(16, (_) => _random.nextInt(256));
      final n = _hex(nonce);
      final send = body == null ? null : {for (final e in body.entries) e.key: key != null && seal.contains(e.key) ? qrVpnSeal(key, e.key, n, e.value! as String) : e.value};
      final raw = send == null ? null : utf8.encode(jsonEncode(send));
      final head = StringBuffer()
        ..write('$method $path HTTP/1.1\r\n')
        ..write('Host: 127.0.0.1:$kQrPrivacyVpnPort\r\n')
        ..write('Connection: close\r\n');
      if (key != null) {
        final t = _clock().millisecondsSinceEpoch ~/ 1000;
        head.write('X-Spv-Auth: ${qrVpnAuthHeader(key, method, path, t, nonce, raw ?? const [])}\r\n');
      }
      if (raw != null) head.write('Content-Type: application/json\r\nContent-Length: ${raw.length}\r\n');
      head.write('\r\n');
      s.add(utf8.encode(head.toString()));
      if (raw != null) s.add(raw);
      await s.flush();
      final got = <int>[];
      var tooBig = false;
      await s.timeout(within).takeWhile((chunk) {
        got.addAll(chunk);
        tooBig = got.length > kQrPrivacyVpnAnswerCap;
        return !tooBig;
      }).drain<void>().timeout(within);
      if (tooBig) return (code: -1, body: null);
      final a = qrPrivacyVpnParse(got);
      if (key == null || a.code == 401 || a.code < 0) return (code: a.code, body: a.body);
      // Nothing is taken from an answer that does not prove the app holds the code. The app
      // itself refuses some calls before it can prove anything (busy, too large): an unproved
      // refusal is only "refused", and only an unproved yes is an impostor's.
      if (a.proof == null || !_same(a.proof!, qrVpnProof(key, n, a.code, a.raw))) return (code: a.code >= 400 ? -3 : -2, body: null);
      return (code: a.code, body: a.body);
    } catch (_) {
      return (code: -1, body: null);
    } finally {
      _open.remove(s);
      s.destroy();
    }
  }

  /// Whether the Shear Privacy VPN app (api 2) answers on this device. It proves nothing:
  /// it only tells "no app" from "not paired yet".
  Future<bool> present() async {
    final r = await _call('GET', '/v1/hello', null);
    final b = r.body;
    return r.code == 200 && b is Map && b['app'] == 'shear-privacy-vpn' && b['api'] == 2;
  }

  QrVpnStatus _of(({int code, Object? body}) r) {
    if (r.code == 0) return const QrVpnStatus(state: 'noApp');
    if (r.code == 401) return const QrVpnStatus(state: 'pairing');
    if (r.code == -2) return const QrVpnStatus(state: 'impostor');
    if (r.code == -3) return const QrVpnStatus(state: 'error', error: kQrVpnRefused);
    if (r.code != 200) return const QrVpnStatus(state: 'error', error: 'The app did not answer as it should.');
    return QrVpnStatus.fromJson(r.body);
  }

  Future<QrVpnStatus> status(String code) async => _of(await _call('GET', '/v1/status', code));
  Future<QrVpnStatus> connect(String code, {required bool killSwitch}) async =>
      _of(await _call('POST', '/v1/connect', code, {'country': 'FI', 'killSwitch': killSwitch}));
  // The app answers a disconnect once its tunnel is down, which can take it up to 45 s.
  Future<QrVpnStatus> disconnect(String code) async => _of(await _call('POST', '/v1/disconnect', code, {}, const {}, callLimit * 3));

  /// Hands the app this wallet's bearer credit, sealed (the app keeps it in memory only), and
  /// the rate the user agreed to. True only when the app proved it took it.
  Future<bool> credit(String code, String secret, BigInt? consentedRate) async {
    final r = await _call('POST', '/v1/credit', code, {'credit': secret, if (consentedRate != null) 'consentedRate': consentedRate.toInt()}, const {'credit'});
    return r.code == 200;
  }

  /// Hands the app a payment's opening, rho and r sealed; the answer is the node's: {state,
  /// bytesLeft, reason}, or null when the app did not prove it.
  Future<Map<String, Object?>?> receipt(String code, Map<String, Object?> body) async {
    final r = await _call('POST', '/v1/receipt', code, body, const {'rho', 'r'});
    final b = r.body;
    if (r.code != 200 || b is! Map || b['state'] is! String) return null;
    return Map<String, Object?>.from(b);
  }
}

/// An HTTP/1.1 answer: its status code (-1 when it is not one), JSON body, the body's bytes and
/// its X-Spv-Proof header (null when there is none, or more than one).
({int code, Object? body, List<int> raw, String? proof}) qrPrivacyVpnParse(List<int> raw) {
  var cut = -1;
  for (var i = 0; i + 3 < raw.length; i++) {
    if (raw[i] == 13 && raw[i + 1] == 10 && raw[i + 2] == 13 && raw[i + 3] == 10) {
      cut = i;
      break;
    }
  }
  if (cut < 0) return (code: -1, body: null, raw: const [], proof: null);
  final head = latin1.decode(raw.sublist(0, cut));
  final m = RegExp(r'^HTTP/1\.[01] (\d{3}) ').firstMatch(head);
  if (m == null) return (code: -1, body: null, raw: const [], proof: null);
  final bytes = raw.sublist(cut + 4);
  final proofs = [
    for (final line in head.split('\r\n').skip(1))
      if (line.toLowerCase().startsWith('x-spv-proof:')) line.substring(line.indexOf(':') + 1).trim(),
  ];
  Object? body;
  try {
    body = jsonDecode(utf8.decode(bytes));
  } catch (_) {
    body = null;
  }
  return (code: int.parse(m.group(1)!), body: body, raw: bytes, proof: proofs.length == 1 ? proofs.single : null);
}

// ---- What the vortice says (the Restore Privacy app's words).

const String kQrVpnIntro =
    'Shear Privacy VPN sends this device\'s traffic through ShearVPN. No account, no login, no logs. '
    'The tunnel runs in the Shear Privacy VPN app; this vortice shows it and switches it on and off.';
const String kQrVpnNoApp = 'The Shear Privacy VPN app is not running on this device. Open it (or install it), then come back.';
const String kQrVpnPairing = 'Paste the pairing code from the app: Settings, Pairing code for Continuum.';
const String kQrVpnPairingWrong =
    'The app, or a program on its port, did not accept this pairing code. Copy it again from the app\'s Settings.';
const String kQrVpnRefused = 'The app refused the request. Try again in a moment.';
const String kQrVpnCapShape = 'A monthly cap is an amount in SHE, up to 1,000,000.';
const String kQrVpnWhatTheNodeSees =
    'No account. While connected, the ShearVPN node sees this device\'s IP address, as any VPN server does, the amount '
    'of each payment and an anonymous credit. It never sees your wallet address or your other payments, and it can tell '
    'which sessions used one credit.';
const String kQrVpnCodeShape = 'A pairing code is 24 letters and digits, in six groups of four.';
const String kQrVpnImpostor =
    'Something that is not the Shear Privacy VPN app answers on its port, and it does not hold the pairing code. '
    'Nothing of the wallet went to it. Quit that program, then open the app.';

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
    case 'impostor':
      return 'Not the app';
    case 'unknown':
      return 'Asking the app…';
  }
  return 'Not connected';
}

String qrVpnLine(QrVpnStatus s) {
  switch (s.state) {
    case 'on':
      final m = s.connectedFor ~/ 60;
      return 'Exit: ShearVPN · connected ${m == 0 ? '${s.connectedFor}s' : '${m}m'}';
    case 'connecting':
      return 'Reaching the ShearVPN node…';
    case 'lost':
      return 'The link to ShearVPN went quiet. The app is trying again.';
    case 'off':
      return 'Choose Connect to send your traffic through ShearVPN.';
    case 'noApp':
      return kQrVpnNoApp;
    case 'pairing':
      return kQrVpnPairingWrong;
    case 'impostor':
      return kQrVpnImpostor;
    case 'unknown':
      return '';
  }
  return s.error ?? 'Could not connect. Nothing was changed.';
}

String qrVpnPosture(QrVpnStatus s) {
  if (s.state != 'on') return 'Leak risk: Unprotected';
  return s.dns == 'tunnel only' && s.ipv6 == 'blocked' ? 'Leak risk: Minimal (this session)' : 'Leak risk: Partial';
}
