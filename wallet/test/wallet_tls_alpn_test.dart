// C-1173: "Could not reach the pool" on My miner stats and on My pool > Check, with the pool up.
//
// The public hosts share port 443 between three services and tell them apart by the first bytes
// a client sends: no TLS is the wallet's node link, TLS that names a web protocol (ALPN h2 or
// http/1.1) is the web and the pool's HTTP API, and TLS that names none is the miners' stratum
// port. The wallet's HTTPS handshake named no protocol, so every HTTPS request it made to a
// public host was handed to the stratum port, which closed it: the wallet read that as no pool.
// (A browser and curl name a protocol, so the same URL answered them.)
//
// The wallet's one TLS handshake (walletConnectTask, used by every wallet HTTP client) now says
// what it speaks: http/1.1, and only that (the wallet's client speaks no h2).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/shear_public_confirm.dart';
import 'package:shear_wallet/shear_tip_tick.dart';

class _RealHttp extends HttpOverrides {}

/// A port that takes one connection, keeps what the client says first, and closes.
class _Hello {
  _Hello(this.server);
  final ServerSocket server;
  final Completer<Uint8List> first = Completer<Uint8List>();

  static Future<_Hello> start() async {
    final h = _Hello(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    h.server.listen((socket) {
      final got = BytesBuilder();
      Timer? quiet;
      socket.listen((chunk) {
        got.add(chunk);
        quiet?.cancel();
        quiet = Timer(const Duration(milliseconds: 300), () {
          if (!h.first.isCompleted) h.first.complete(got.toBytes());
          socket.destroy();
        });
      }, onError: (_) {}, cancelOnError: true);
    });
    return h;
  }

  Future<void> close() => server.close();
}

bool _has(Uint8List hay, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= hay.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

/// The protocols a TLS ClientHello names (its ALPN extension, type 16), in order; empty when it
/// names none. Null when the bytes are no ClientHello.
List<String>? _alpnOf(Uint8List b) {
  // record: type 22, version, length; handshake: type 1, length(3), version(2), random(32)
  if (b.length < 43 || b[0] != 22 || b[5] != 1) return null;
  var at = 5 + 4 + 2 + 32;
  at += 1 + b[at]; // session id
  at += 2 + ((b[at] << 8) | b[at + 1]); // cipher suites
  at += 1 + b[at]; // compression
  if (at + 2 > b.length) return const [];
  final end = at + 2 + ((b[at] << 8) | b[at + 1]);
  at += 2;
  while (at + 4 <= end && at + 4 <= b.length) {
    final type = (b[at] << 8) | b[at + 1];
    final len = (b[at + 2] << 8) | b[at + 3];
    at += 4;
    if (type == 16) {
      final names = <String>[];
      var p = at + 2;
      while (p < at + len) {
        final n = b[p];
        names.add(String.fromCharCodes(b.sublist(p + 1, p + 1 + n)));
        p += 1 + n;
      }
      return names;
    }
    at += len;
  }
  return const [];
}

void main() {
  late HttpOverrides? previous;
  late OwnNodeLookup lookup;
  late WalletConnect? connect;
  setUp(() {
    previous = HttpOverrides.current;
    HttpOverrides.global = _RealHttp();
    lookup = ownNodeLookup;
    connect = walletConnect;
    ownNodeLookup = (host) async => [InternetAddress.loopbackIPv4];
    armWalletConnect();
  });
  tearDown(() {
    HttpOverrides.global = previous;
    ownNodeLookup = lookup;
    walletConnect = connect;
  });

  test('the reader of a ClientHello tells one that names a protocol from one that names none', () async {
    // Checked against this SDK's own handshakes, so the tests below cannot pass on a misread.
    Future<List<String>?> offered(List<String>? protocols) async {
      final hello = await _Hello.start();
      unawaited(SecureSocket.connect('127.0.0.1', hello.server.port, supportedProtocols: protocols, timeout: const Duration(seconds: 5))
          .then<void>((s) => s.destroy(), onError: (_) {}));
      final bytes = await hello.first.future.timeout(const Duration(seconds: 5));
      await hello.close();
      return _alpnOf(bytes);
    }

    expect(await offered(null), isEmpty);
    expect(await offered(['http/1.1']), ['http/1.1']);
    expect(await offered(['h2', 'http/1.1']), ['h2', 'http/1.1']);
    expect(_alpnOf(Uint8List.fromList('GET / HTTP/1.1\r\n\r\n'.codeUnits + List.filled(40, 32))), isNull);
  });

  test('My miner stats: the wallet\'s HTTPS handshake names http/1.1, so a shared port hands it to the web side', () async {
    final hello = await _Hello.start();
    addTearDown(hello.close);
    final uri = qrMinerStatsUri('https://pool.example:${hello.server.port}', 'rig-01')!;
    // The port closes after the first bytes: the read fails, and what was said first is kept.
    await expectLater(qrMinerStatsFetch(uri), throwsA(anything));
    final bytes = await hello.first.future.timeout(const Duration(seconds: 5));
    final alpn = _alpnOf(bytes);
    expect(alpn, isNotNull, reason: 'a TLS ClientHello');
    expect(alpn, ['http/1.1'], reason: 'the protocol is named, and no other is offered');
    expect(_has(bytes, 'pool.example'.codeUnits), isTrue, reason: 'the server name is the pool\'s');
  });

  test('every wallet HTTP client goes through the one handshake: a pinned client names http/1.1 too', () async {
    final hello = await _Hello.start();
    addTearDown(hello.close);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    addTearDown(() => client.close(force: true));
    pinWalletHttp(client, allowPublic: () => true);
    expect(walletConnectPinned(client), isTrue);
    await expectLater(
      client.postUrl(Uri.parse('https://pool.example:${hello.server.port}/api/mineview/challenge')).then((r) => r.close()),
      throwsA(anything),
    );
    expect(_alpnOf(await hello.first.future.timeout(const Duration(seconds: 5))), ['http/1.1']);
  });

  test('a cleartext request to a host on this device is still cleartext: nothing is wrapped', () async {
    final hello = await _Hello.start();
    addTearDown(hello.close);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    addTearDown(() => client.close(force: true));
    pinWalletHttp(client, allowPublic: () => true);
    await expectLater(client.getUrl(Uri.parse('http://127.0.0.1:${hello.server.port}/x')).then((r) => r.close()), throwsA(anything));
    final bytes = await hello.first.future.timeout(const Duration(seconds: 5));
    expect(String.fromCharCodes(bytes.take(15)), 'GET /x HTTP/1.1');
  });
}
