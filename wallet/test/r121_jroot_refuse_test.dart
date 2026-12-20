import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_read_sync.dart';

const zeroRoot = '0000000000000000000000000000000000000000000000000000000000000000';
const tipRoot = '1111111111111111111111111111111111111111111111111111111111111111';

void main() {
  test('a jroot refusal is never stored as a root', () async {
    final sync = await followRoots({
      '/jroot': refusal(),
      '/api/wallet/jroot': refusal(),
      '/fluxset': refusal(),
      '/api/wallet/fluxset': refusal(),
    });
    expect(sync.jrootHex, isNull);
    expect(sync.honest, isFalse);
  });

  test('a known empty-set root of 32 zero bytes is stored', () async {
    final sync = await followRoots({
      '/jroot': {'ok': true, 'jroot': zeroRoot},
    });
    expect(sync.jrootHex, zeroRoot);
  });

  // WH46-4: the root is read from the root routes only; a fluxset read is a
  // page of the note set, never a way to learn one root.
  test('a later known root is stored and a refusal is not', () async {
    final sync = await followRoots({
      '/jroot': refusal(),
      '/api/wallet/jroot': {'ok': true, 'jroot': tipRoot},
      '/fluxset': {
        'ok': true,
        'noteCount': 1,
        'pubs': [tipRoot],
        'commits': [tipRoot],
      },
    });
    expect(sync.jrootHex, tipRoot);
  });

  test('a root named only on a fluxset answer is not read as the root', () async {
    final sync = await followRoots({
      '/jroot': refusal(),
      '/api/wallet/jroot': refusal(),
      '/api/wallet/fluxset': {'ok': true, 'jroot': tipRoot},
      '/fluxset': {'ok': true, 'jroot': tipRoot},
    });
    expect(sync.jrootHex, isNull);
  });

  test('a fluxset with no root does not become 32 zero bytes', () async {
    final sync = await followRoots({
      '/jroot': refusal(),
      '/api/wallet/jroot': {'ok': false, 'reason': 'root_unknown'},
      '/fluxset': {
        'ok': true,
        'noteCount': 1,
        'pubs': [tipRoot],
        'commits': [tipRoot],
      },
      '/api/wallet/fluxset': {
        'ok': true,
        'noteCount': 1,
        'pubs': [tipRoot],
        'commits': [tipRoot],
      },
    });
    expect(sync.jrootHex, isNull);
    expect(sync.honest, isFalse);
  });
}

Map<String, dynamic> refusal() => {
      'ok': false,
      'reason': 'root_unknown',
      'jroot': zeroRoot,
    };

Future<ShearReadSync> followRoots(Map<String, Map<String, dynamic>> roots) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final path = req.uri.path;
    final Map<String, dynamic> body;
    var status = 200;
    if (path == '/stats' || path == '/api/stats') {
      body = {'magic': kBookMagic, 'height': 1, 'header': 'aa'};
    } else if (roots.containsKey(path)) {
      body = roots[path]!;
    } else {
      status = 404;
      body = {'ok': false};
    }
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    await req.response.close();
  });
  final sync = ShearReadSync(
    seeds: ['http://${server.address.host}:${server.port}'],
    jitter: Duration.zero,
  );
  try {
    await sync.followTip();
  } finally {
    await server.close(force: true);
  }
  return sync;
}
