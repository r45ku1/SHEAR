// The Privacy VPN vortice: its code hash and key, the loopback link to the Shear Privacy VPN
// app, and its tab. The tunnel is never in the wallet (qr_guard_sites_test.dart).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_launchpad_code.dart' show kQrLaunchpadProgram;
import 'package:shear_wallet/qr/qr_privacy_vpn.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_code.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortices.dart';

const _code = 'ABCDEFGHJKLMNPQRSTUVWXYZ';

List<(String, Uint8List)> _files({String Function(String)? change}) => [
      for (final f in kQrPrivacyVpnFiles)
        (f, Uint8List.fromList(utf8.encode(change == null ? File('../$f').readAsStringSync() : change(File('../$f').readAsStringSync())))),
    ];

/// A stand-in for the app's control API, on a loopback port the test picks.
class FakeApp {
  late final ServerSocket server;
  final requests = <String>[];
  String state = 'off';
  bool killSwitch = false;
  String code = _code;

  Future<void> start() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((s) async {
      final buf = <int>[];
      await for (final chunk in s) {
        buf.addAll(chunk);
        final text = utf8.decode(buf, allowMalformed: true);
        final cut = text.indexOf('\r\n\r\n');
        if (cut < 0) continue;
        final len = int.tryParse(RegExp(r'Content-Length: (\d+)').firstMatch(text)?.group(1) ?? '0') ?? 0;
        if (buf.length < cut + 4 + len) continue;
        requests.add(text);
        s.add(utf8.encode(_answer(text)));
        await s.flush();
        await s.close();
        break;
      }
    });
  }

  String _answer(String req) {
    String reply(int c, Object body) {
      final b = jsonEncode(body);
      return 'HTTP/1.1 $c X\r\nContent-Type: application/json\r\nContent-Length: ${utf8.encode(b).length}\r\n\r\n$b';
    }

    final line = req.split('\r\n').first;
    if (line.startsWith('GET /v1/hello ')) return reply(200, {'app': 'shear-privacy-vpn', 'api': 1});
    if (!req.contains('Authorization: Bearer $code\r\n')) return reply(401, {'error': 'pairing'});
    if (line.startsWith('POST /v1/connect ')) {
      killSwitch = req.contains('"killSwitch":true');
      state = 'on';
    } else if (line.startsWith('POST /v1/disconnect ')) {
      state = 'off';
    }
    return reply(200, {
      'state': state,
      'country': 'FI',
      'label': 'Finland',
      'killSwitch': killSwitch,
      'connectedFor': 5,
      'error': null,
      'dns': state == 'on' ? 'tunnel only' : 'off',
      'ipv6': state == 'on' ? 'blocked' : 'off',
    });
  }

  QrPrivacyVpnLink link() => QrPrivacyVpnLink(dial: () => Socket.connect(InternetAddress.loopbackIPv4, server.port));
}

/// The app as the tab sees it, in memory (the socket path is covered by the link tests).
class MemoryLink extends QrPrivacyVpnLink {
  String state = 'off';
  bool killSwitch = false;
  final calls = <String>[];

  QrVpnStatus _now() => QrVpnStatus(
        state: state,
        killSwitch: killSwitch,
        connectedFor: 5,
        dns: state == 'on' ? 'tunnel only' : 'off',
        ipv6: state == 'on' ? 'blocked' : 'off',
      );

  @override
  Future<bool> present() async => true;
  @override
  Future<QrVpnStatus> status(String code) async {
    calls.add('status');
    return code == _code ? _now() : const QrVpnStatus(state: 'pairing');
  }

  @override
  Future<QrVpnStatus> connect(String code, {required bool killSwitch}) async {
    calls.add('connect $killSwitch');
    state = 'on';
    this.killSwitch = killSwitch;
    return _now();
  }

  @override
  Future<QrVpnStatus> disconnect(String code) async {
    calls.add('disconnect');
    state = 'off';
    return _now();
  }
}

void main() {
  group('code and key', () {
    test('the shipped hash is the hash of the vortice files as they are', () {
      expect(kQrPrivacyVpnFiles, ['wallet/lib/qr/qr_privacy_vpn.dart', 'wallet/lib/qr/qr_privacy_vpn_panel.dart', 'wallet/lib/qr/qr_privacy_vpn_billing.dart']);
      expect(qrHexOf(qrVorticeCodeHash(kQrPrivacyVpnProgram, _files())), kQrPrivacyVpnCodeHash);
    });

    test('the vort1 key adds the Privacy VPN, and a Windows checkout gives the same hash', () {
      expect(kQrPrivacyVpnKey, startsWith('vort1'));
      final k = qrVorticeKeyDecode(kQrPrivacyVpnKey);
      expect(k.program, kQrPrivacyVpnProgram);
      expect(qrHexOf(k.codeHash), kQrPrivacyVpnCodeHash);
      final v = qrVorticeAdmit(kQrPrivacyVpnKey, shipped: kQrWalletVortices);
      // The launchpad's own list (part of its hashed code) is not changed by this vortice.
      expect(kQrShippedVortices.map((e) => e.program), [kQrLaunchpadProgram]);
      expect((v.program, v.name, v.mintsShe), (kQrPrivacyVpnProgram, kQrPrivacyVpnName, false));
      final crlf = _files(change: (s) => s.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n'));
      expect(qrHexOf(qrVorticeCodeHash(kQrPrivacyVpnProgram, crlf)), kQrPrivacyVpnCodeHash);
    });

    test('changed code is another hash, so the old key no longer adds it', () {
      final changed = _files(change: (s) => s.replaceFirst('47830', '47831'));
      final h = qrHexOf(qrVorticeCodeHash(kQrPrivacyVpnProgram, changed));
      expect(h, isNot(kQrPrivacyVpnCodeHash));
      final other = QrShippedVortice(program: kQrPrivacyVpnProgram, name: kQrPrivacyVpnName, codeHash: h, mintsShe: false);
      expect(() => qrVorticeAdmit(kQrPrivacyVpnKey, shipped: [other]),
          throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'vortice_code')));
    });
  });

  group('pairing code', () {
    test('24 characters of the app alphabet, dashes and case ignored', () {
      expect(qrPrivacyVpnCode('abcd-efgh-jklm-npqr-stuv-wxyz'), _code);
      expect(qrPrivacyVpnCode('ABCD-EFGH-JKLM-NPQR-STUV-WXY'), isNull);
      expect(qrPrivacyVpnCode('ABCD-EFGH-JKLM-NPQR-STUV-WXY0'), isNull); // 0 is not in the alphabet
      expect(qrPrivacyVpnCode(''), isNull);
    });
  });

  group('link', () {
    test('the only dial is the loopback address and the app port', () {
      final src = File('lib/qr/qr_privacy_vpn.dart').readAsStringSync();
      expect(RegExp(r'Socket\.connect\(').allMatches(src), hasLength(1));
      expect(src, contains('Socket.connect(InternetAddress.loopbackIPv4, kQrPrivacyVpnPort'));
      expect(kQrPrivacyVpnPort, 47830);
      expect(src.contains('HttpClient('), isFalse);
    });

    test('status, connect, disconnect; the code goes as a bearer and nothing of the wallet goes', () async {
      final app = FakeApp();
      await app.start();
      addTearDown(app.server.close);
      final link = app.link();
      expect(await link.present(), isTrue);
      expect((await link.status(_code)).state, 'off');
      final on = await link.connect(_code, killSwitch: true);
      expect((on.state, on.killSwitch, on.dns, on.ipv6), ('on', true, 'tunnel only', 'blocked'));
      expect((await link.disconnect(_code)).state, 'off');
      expect(app.requests[0], startsWith('GET /v1/hello HTTP/1.1\r\nHost: 127.0.0.1:47830\r\n'));
      expect(app.requests[0].contains('Authorization'), isFalse);
      expect(app.requests[2], contains('{"country":"FI","killSwitch":true}'));
      for (final r in app.requests) {
        expect(RegExp(r'shear1|she1|ssa1|shewall').hasMatch(r), isFalse);
      }
    });

    test('a wrong code is "pairing", no app is "noApp", never connected', () async {
      final app = FakeApp();
      await app.start();
      addTearDown(app.server.close);
      expect((await app.link().status('ZZZZZZZZZZZZZZZZZZZZZZZZ')).state, 'pairing');
      final none = QrPrivacyVpnLink(dial: () => throw const SocketException('refused'));
      expect((await none.status(_code)).state, 'noApp');
      expect(await none.present(), isFalse);
    });

    test('an odd answer is an error, never a state it did not say', () {
      expect(QrVpnStatus.fromJson({'state': 'pwned'}).state, 'error');
      expect(QrVpnStatus.fromJson('x').state, 'error');
      expect(qrPrivacyVpnParse(utf8.encode('garbage')).code, -1);
      final p = qrPrivacyVpnParse(utf8.encode('HTTP/1.1 200 OK\r\n\r\n{"state":"on"}'));
      expect((p.code, (p.body as Map)['state']), (200, 'on'));
    });
  });

  group('tab', () {
    testWidgets('pair, connect, see the leak posture, disconnect', (t) async {
      final link = MemoryLink();
      String? saved;
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: QrPrivacyVpnPanel(code: '', saveCode: (c) async => saved = c, link: link, poll: const Duration(hours: 1)),
          ),
        ),
      ));
      await t.pump();
      expect(find.text('Not paired'), findsOneWidget);
      expect(find.text('Finland'), findsOneWidget);
      // The code field is hidden until shown.
      final field = find.byKey(const Key('vpn-code'));
      expect(t.widget<TextField>(field).obscureText, isTrue);
      await t.tap(find.byKey(const Key('vpn-code-toggle')));
      await t.pump();
      expect(t.widget<TextField>(field).obscureText, isFalse);
      // A wrong code is refused and not kept.
      await t.enterText(field, 'ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ');
      await t.tap(find.byKey(const Key('vpn-code-use')));
      await t.pump();
      expect(find.text(kQrVpnPairingWrong), findsWidgets);
      expect(saved, isNull);
      await t.enterText(field, 'abcd-efgh-jklm-npqr-stuv-wxyz');
      await t.tap(find.byKey(const Key('vpn-code-use')));
      await t.pump();
      expect(saved, _code);
      expect(find.text('Disconnected'), findsOneWidget);
      await t.tap(find.byKey(const Key('vpn-kill-switch')));
      await t.pump();
      await t.tap(find.byKey(const Key('vpn-connect')));
      await t.pump();
      expect(link.calls.last, 'connect true');
      expect(find.text('Connected — VPN active; IPv6 ISP path blocked'), findsOneWidget);
      expect(find.text('Leak risk: Minimal (this session)'), findsOneWidget);
      expect(find.text('Disconnect'), findsOneWidget);
      await t.tap(find.byKey(const Key('vpn-connect')));
      await t.pump();
      expect(find.text('Disconnected'), findsOneWidget);
      await t.tap(find.byKey(const Key('vpn-code-forget')));
      await t.pump();
      expect(saved, '');
    });

    testWidgets('a code of the wrong shape is refused without asking the app', (t) async {
      final dials = <int>[];
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: QrPrivacyVpnPanel(
              code: '',
              saveCode: (_) async {},
              link: QrPrivacyVpnLink(dial: () {
                dials.add(1);
                throw const SocketException('none');
              }),
              poll: const Duration(hours: 1),
            ),
          ),
        ),
      ));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump();
      expect(find.text('App not running'), findsOneWidget);
      final before = dials.length;
      await t.enterText(find.byKey(const Key('vpn-code')), 'short');
      await t.tap(find.byKey(const Key('vpn-code-use')));
      await t.pump();
      expect(find.text(kQrVpnCodeShape), findsOneWidget);
      expect(dials.length, before);
    });
  });
}
