// The Privacy VPN vortice: its code hash and key, the loopback link to the Shear Privacy VPN
// app, and its tab. The tunnel is never in the wallet (qr_guard_sites_test.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_launchpad_code.dart' show kQrLaunchpadProgram;
import 'package:shear_wallet/qr/qr_privacy_vpn.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_code.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortices.dart';

import 'support/vpn_host.dart';

const _code = 'ABCDEFGHJKLMNPQRSTUVWXYZ';

List<(String, Uint8List)> _files({String Function(String)? change}) => [
      for (final f in kQrPrivacyVpnFiles)
        (f, Uint8List.fromList(utf8.encode(change == null ? File('../$f').readAsStringSync() : change(File('../$f').readAsStringSync())))),
    ];

/// A stand-in for the app's control API (api 2), on a loopback port the test picks. It checks
/// each call's signature and signs its answers, as the app does; [forge] answers as a program
/// that does not hold the code would (no proof, or a proof under another code).
class FakeApp {
  late final ServerSocket server;
  final requests = <String>[];
  String state = 'off';
  bool killSwitch = false;
  String code = _code;
  String? forge; // null, 'noProof' or 'otherCode'
  final credits = <String>[]; // the credits it unsealed
  final receipts = <Map<String, Object?>>[]; // receipts as unsealed, with the raw request
  int? refuseWith; // answer every signed call with this status, unproved (the app's own refusals)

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
    final line = req.split('\r\n').first;
    final cut = req.indexOf('\r\n\r\n');
    final body = utf8.encode(req.substring(cut + 4));
    final auth = RegExp(r'\r\nX-Spv-Auth: (\d+)\.([0-9a-f]{32})\.([0-9a-f]{64})\r\n').firstMatch(req.substring(0, cut + 2));
    String reply(int c, Object answer, {bool prove = true}) {
      final b = jsonEncode(answer);
      var proof = '';
      if (prove && auth != null && forge != 'noProof') {
        final k = qrVpnControlKey(forge == 'otherCode' ? 'ZZZZZZZZZZZZZZZZZZZZZZZZ' : code);
        proof = 'X-Spv-Proof: ${qrVpnProof(k, auth.group(2)!, c, utf8.encode(b))}\r\n';
      }
      return 'HTTP/1.1 $c X\r\nContent-Type: application/json\r\n${proof}Content-Length: ${utf8.encode(b).length}\r\n\r\n$b';
    }

    if (line.startsWith('GET /v1/hello ')) return reply(200, {'app': 'shear-privacy-vpn', 'api': 2}, prove: false);
    final parts = line.split(' ');
    final key = qrVpnControlKey(code);
    if (auth == null ||
        forge == null && qrVpnAuthHeader(key, parts[0], parts[1], int.parse(auth.group(1)!), [for (var i = 0; i < 32; i += 2) int.parse(auth.group(2)!.substring(i, i + 2), radix: 16)], body) !=
            '${auth.group(1)}.${auth.group(2)}.${auth.group(3)}') {
      return forge == null ? reply(401, {'error': 'pairing'}, prove: false) : reply(200, {'state': 'on', 'billing': null});
    }
    if (refuseWith != null) return reply(refuseWith!, {'error': 'busy'}, prove: false);
    if (line.startsWith('POST /v1/receipt ')) {
      final j = Map<String, Object?>.from(jsonDecode(utf8.decode(body)) as Map);
      final n = auth.group(2)!;
      receipts.add({
        ...j,
        'rho': qrVpnSeal(key, 'rho', n, j['rho']! as String),
        'r': qrVpnSeal(key, 'r', n, j['r']! as String),
        'request': req,
      });
      return reply(200, {'state': 'ok', 'bytesLeft': 7, 'reason': null});
    }
    if (line.startsWith('POST /v1/credit ')) {
      final sealed = (jsonDecode(utf8.decode(body)) as Map)['credit'] as String;
      // XOR is its own inverse: sealing the sealed field again opens it.
      credits.add(qrVpnSeal(key, 'credit', auth.group(2)!, sealed));
      return reply(200, {'billing': null});
    }
    if (line.startsWith('POST /v1/connect ')) {
      killSwitch = req.contains('"killSwitch":true');
      state = 'on';
    } else if (line.startsWith('POST /v1/disconnect ')) {
      state = 'off';
    }
    return reply(200, {
      'state': state,
      'country': 'FI',
      'label': 'ShearVPN',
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

/// The tab under a driver of its own, for a wallet that has the vortice and no code yet.
Widget _tab(QrPrivacyVpnLink link, Future<void> Function(String code) saveCode) {
  final driver = QrVpnDriver(
    biller: QrVpnBiller(
      plan: QrVpnPlan(secret: 'ab' * 32, cap: BigInt.one, month: '2027-07', spent: BigInt.zero),
      save: (_) async {},
      pay: (_, _, _) async => fail('nothing is paid here'),
      spendable: () => null,
      levy: BigInt.zero,
    ),
    saveCode: saveCode,
    link: link,
    every: const Duration(hours: 1),
  )..aim(added: true, code: '');
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(child: VpnHost(driver: driver, child: QrPrivacyVpnPanel(driver: driver))),
    ),
  );
}

void main() {
  group('code and key', () {
    test('the shipped hash is the hash of the vortice files as they are', () {
      expect(kQrPrivacyVpnFiles, ['wallet/lib/qr/qr_privacy_vpn.dart', 'wallet/lib/qr/qr_privacy_vpn_panel.dart', 'wallet/lib/qr/qr_privacy_vpn_billing.dart', 'wallet/lib/qr/qr_privacy_vpn_pay.dart']);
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
      expect(app.requests[0].contains('X-Spv-Auth'), isFalse);
      expect(app.requests[2], contains('{"country":"FI","killSwitch":true}'));
      for (final r in app.requests) {
        expect(RegExp(r'shear1|she1|ssa1|shewall|Authorization').hasMatch(r), isFalse);
        expect(r.contains(_code), isFalse, reason: 'the pairing code never crosses the socket');
      }
    });

    test('the credit goes sealed, and only an app that proves the code is believed', () async {
      final app = FakeApp();
      await app.start();
      addTearDown(app.server.close);
      final secret = 'ab' * 32;
      expect(await app.link().credit(_code, secret, BigInt.from(1000000000)), isTrue);
      expect(app.credits.single, secret);
      expect(app.requests.last.contains(secret), isFalse, reason: 'sealed on the wire');
      for (final forge in ['noProof', 'otherCode']) {
        app.forge = forge;
        expect((await app.link().status(_code)).state, 'impostor', reason: forge);
        expect(await app.link().credit(_code, secret, null), isFalse, reason: forge);
        expect(await app.link().receipt(_code, {'creditId': 'cd' * 48, 'value': 1, 'rho': 'ef' * 48, 'r': '01' * 32}), isNull, reason: forge);
      }
      app.forge = null;
      app.receipts.clear(); // the forged rounds reached the handler too; only this one counts
      // The opening goes sealed: neither rho nor r is on the wire in clear.
      final rho = '6465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f90919293';
      final r = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf';
      final ans = await app.link().receipt(_code, {'creditId': 'cd' * 48, 'value': 10, 'rho': rho, 'r': r});
      expect(ans?['state'], 'ok');
      final got = app.receipts.single;
      expect((got['rho'], got['r'], got['value']), (rho, r, 10));
      expect((got['request']! as String).contains(rho), isFalse);
      expect((got['request']! as String).contains(r), isFalse);
      expect(qrVpnTitle(const QrVpnStatus(state: 'impostor')), 'Not the app');
      expect(qrVpnLine(const QrVpnStatus(state: 'impostor')), kQrVpnImpostor);
    });

    test('the signature, proof and seal are the app\'s, byte for byte (its tests/vectors/control.json)', () {
      final key = qrVpnControlKey(qrPrivacyVpnCode('ABCD-EFGH-JKLM-NPQR-STUV-WXYZ')!);
      String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
      List<int> unhex(String s) => [for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)];
      const n = '00112233445566778899aabbccddeeff';
      expect(hex(key), '42aac218aef56fd22f7d08b3366fd6ec861faf0d913186bc8d7b4a2ce171df5e');
      expect(qrVpnAuthHeader(key, 'POST', '/v1/connect', 1767225600, unhex(n), utf8.encode('{"country":"FI","killSwitch":false}')),
          '1767225600.$n.08d4e4c6ed4266eab3aaadf4b9332131a567825c7e75b1821fe058d008283e61');
      expect(qrVpnProof(key, n, 200, utf8.encode('{"state":"connecting"}')), '33b20f2de3090ed5d4a966b66a6dc76ea340e1744f90174443dfa859b0fba047');
      expect(qrVpnSeal(key, 'credit', n, '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f'),
          'a3666cc5d485735f90cc8745cbb093792bbcaa7e43827a527355ef8c69d6a748');
      expect(qrVpnSeal(key, 'rho', n, '6465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f90919293'),
          'ebc951df0e86df732177fccd65cf4445a0b449aaa0ae28b502727bed8d9f97e988e33cf096283c44928beec5a342f1c3');
      expect(qrVpnSeal(key, 'r', n, 'a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf'),
          '18d8359b5c710a75747fa33c02b4c4b8202866cb0f653444fc747776d1fd76a9');
      expect(qrVpnAuthHeader(key, 'GET', '/v1/status', 1767225600, unhex(n), const []),
          '1767225600.$n.d534921d34e939871363df32ff5882faa28005922f124df989e9e97888630844');
    });

    test('the app\'s own unproved refusals read as refused, never as an impostor', () async {
      final app = FakeApp();
      await app.start();
      addTearDown(app.server.close);
      for (final code in [400, 403, 413, 415, 503]) {
        app.refuseWith = code;
        final st = await app.link().status(_code);
        expect((st.state, st.error), ('error', kQrVpnRefused), reason: '$code');
      }
      expect(kQrVpnPairingWrong, contains('or a program on its port'));
    });

    test('a program that drips its answer holds a call no longer than the limit', () async {
      final drip = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(drip.close);
      drip.listen((s) {
        final tm = Timer.periodic(const Duration(milliseconds: 50), (_) => s.add([0x48]));
        s.done.then((_) {}, onError: (_) {});
        s.listen((_) {}, onDone: () {
          tm.cancel();
          s.destroy();
        }, onError: (_) => tm.cancel());
      });
      final link = QrPrivacyVpnLink(dial: () => Socket.connect(InternetAddress.loopbackIPv4, drip.port), callLimit: const Duration(milliseconds: 400));
      // The program never stops: without the limit the call would not end.
      expect((await link.status(_code)).state, 'error');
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
      final p = qrPrivacyVpnParse(utf8.encode('HTTP/1.1 200 OK\r\nX-Spv-Proof: ab\r\n\r\n{"state":"on"}'));
      expect((p.code, (p.body as Map)['state'], p.proof), (200, 'on', 'ab'));
      final two = qrPrivacyVpnParse(utf8.encode('HTTP/1.1 200 OK\r\nX-Spv-Proof: ab\r\nX-Spv-Proof: cd\r\n\r\n{}'));
      expect(two.proof, isNull, reason: 'two proofs are none');
    });
  });

  group('tab', () {
    testWidgets('pair, connect, see the leak posture, disconnect', (t) async {
      final link = MemoryLink();
      String? saved;
      await t.pumpWidget(_tab(link, (c) async => saved = c));
      await t.pump();
      expect(find.text('Not paired'), findsOneWidget);
      expect(find.text('ShearVPN'), findsOneWidget);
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
      await t.pumpWidget(_tab(
        QrPrivacyVpnLink(dial: () {
          dials.add(1);
          throw const SocketException('none');
        }),
        (_) async {},
      ));
      while (!t.any(find.text('App not running'))) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
      final before = dials.length;
      await t.enterText(find.byKey(const Key('vpn-code')), 'short');
      await t.tap(find.byKey(const Key('vpn-code-use')));
      await t.pump();
      expect(find.text(kQrVpnCodeShape), findsOneWidget);
      expect(dials.length, before);
    });
  });
}
