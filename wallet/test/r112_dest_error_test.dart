import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

const _dest = 'ssa1destreadmarker';

Future<HttpServer> _dropServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final socket = await req.response.detachSocket();
    await socket.close();
  });
  return server;
}

void _expectHidden(String error, String base) {
  expect(error, contains('Vault read failed'));
  expect(error.contains(base), isFalse, reason: error);
  expect(error.contains(_dest), isFalse, reason: error);
  expect(error.contains('127.0.0.1'), isFalse, reason: error);
}

void main() {
  test('a refused own-node dest read does not show the node or the dest', () async {
    const base = 'http://127.0.0.1:9';
    final dead = ShearPoolClient(
      baseUrl: base,
      http: HttpClient()..connectionTimeout = const Duration(milliseconds: 300),
    );
    addTearDown(dead.close);
    dead.useOwnNode(base);
    final failed = await readVaultPortal(dead, _dest);
    expect(failed.portal, isNull);
    // R01c: the pane reads the public tranche book, never a per-dest node
    // route, so the own-node failure names the read, not the node.
    expect(failed.error, startsWith('Vault read failed (the read did not answer)'));
    _expectHidden(failed.error, base);
  });

  test('a dropped own-node dest read does not show the node url or the dest', () async {
    final server = await _dropServer();
    addTearDown(server.close);
    final base = 'http://127.0.0.1:${server.port}';
    final client = ShearPoolClient(
      baseUrl: base,
      http: HttpClient()..connectionTimeout = const Duration(seconds: 2),
    );
    addTearDown(client.close);
    client.useOwnNode(base);
    final failed = await readVaultPortal(client, _dest);
    expect(failed.portal, isNull);
    // R01c: the pane reads the public tranche book, never a per-dest node
    // route, so the own-node failure names the read, not the node.
    expect(failed.error, startsWith('Vault read failed (the read did not answer)'));
    _expectHidden(failed.error, base);
  });

  test('a dropped portal dest read does not show the node url or the dest', () async {
    final server = await _dropServer();
    addTearDown(server.close);
    final base = 'http://127.0.0.1:${server.port}';
    final client = ShearPoolClient(
      baseUrl: base,
      http: HttpClient()..connectionTimeout = const Duration(seconds: 2),
    );
    addTearDown(client.close);
    final failed = await readVaultPortal(client, _dest);
    expect(failed.portal, isNull);
    _expectHidden(failed.error, base);
  });

  test('an html dest-read error still names the page and hides the node and the dest', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((req) async {
      req.response.statusCode = 502;
      req.response.headers.contentType = ContentType.html;
      req.response.write('<html><body>nope</body></html>');
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    final client = ShearPoolClient(
      baseUrl: base,
      http: HttpClient()..connectionTimeout = const Duration(seconds: 2),
    );
    addTearDown(client.close);
    final failed = await readVaultPortal(client, _dest);
    expect(failed.portal, isNull);
    expect(failed.error, contains('pool returned an error page (http_502)'));
    _expectHidden(failed.error, base);
  });
}
