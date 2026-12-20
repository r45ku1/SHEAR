import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_request_guard.dart';

/// R112 follow-on: an own node is live while it answers. A read it does not
/// answer clears live; the next read it answers sets it again.

void main() {
  test('an own node that stops answering is not live until it answers again', () async {
    var answer = true;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (!answer) {
        final socket = await req.response.detachSocket();
        await socket.close();
        return;
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'ok': true, 'height': 7}));
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    final client = ShearPoolClient(
      // The wallet app's client: no fixed base; reads go to the own node.
      http: HttpClient()..connectionTimeout = const Duration(seconds: 2),
    );
    addTearDown(client.close);
    client.useOwnNode(base);

    await client.stats();
    expect(client.nodeLive, isTrue, reason: 'the node answered');

    answer = false;
    await expectLater(client.stats(), throwsA(anything));
    expect(client.nodeLive, isFalse, reason: 'the last read was not answered');

    answer = true;
    await client.stats();
    expect(client.nodeLive, isTrue, reason: 'the node answered again');
  });

  test('CA-R13-7: a post the request guard refuses before it is sent is no answer from the own node', () async {
    final client = ShearPoolClient(
      http: HttpClient()..connectionTimeout = const Duration(seconds: 2),
    );
    addTearDown(client.close);
    client.useOwnNode('http://127.0.0.1:9');
    // A node off this device whose warning was not seen: the guard refuses
    // the post here, and no byte reaches the node.
    client.debugTreatHostAsRemote = true;
    client.remoteWarningSeen = false;
    await expectLater(client.postRaw({'vin': <dynamic>[], 'vout': <dynamic>[]}), throwsA(isA<RequestRefused>()));
    expect(client.nodeLive, isFalse, reason: 'nothing was sent, so nothing answered: the node is not live');
  });

  test('W13 P3-5: an own node is not live before its first answer', () async {
    final client = ShearPoolClient(
      http: HttpClient()..connectionTimeout = const Duration(seconds: 2),
    );
    addTearDown(client.close);
    client.useOwnNode('http://127.0.0.1:9');
    expect(client.nodeLive, isFalse, reason: 'no answer yet: the link word, sync word and honesty line read not live');
  });
}
