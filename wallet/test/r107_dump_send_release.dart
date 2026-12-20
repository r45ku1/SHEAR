import 'dart:async';
import 'dart:io';

import 'package:shear_wallet/shear_ledger.dart';

/// Release and profile proof that a send post does not write SHEAR_DUMP_SEND.
///
/// Run this file as a compiled release or profile program. flutter test is a
/// debug process, so an assert in the send path still runs there.
Future<void> main() async {
  final dumpPath = Platform.environment['SHEAR_DUMP_SEND'] ?? '';
  if (dumpPath.isEmpty) {
    stderr.writeln('FAIL SHEAR_DUMP_SEND is unset');
    exit(2);
  }
  final dumpFile = File(dumpPath);
  if (dumpFile.existsSync()) dumpFile.deleteSync();

  final marker = 'r107-${DateTime.now().microsecondsSinceEpoch.toRadixString(16).padLeft(12, '0')}';
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final posted = Completer<List<int>>();
  String? seenPath;
  String? seenMethod;
  server.listen((HttpRequest req) async {
    final chunks = <int>[];
    await for (final chunk in req) {
      chunks.addAll(chunk);
    }
    seenPath = req.uri.path;
    seenMethod = req.method;
    req.response.statusCode = 200;
    req.response.headers.contentType = ContentType.json;
    req.response.write('{"ok":true}');
    await req.response.close();
    if (!posted.isCompleted) posted.complete(chunks);
  });

  final client = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}');
  Map<String, dynamic> reply;
  try {
    reply = await client
        .postRaw(<String, dynamic>{'memoCt': marker, 'fee': 5, 'maxLevy': 5})
        .timeout(const Duration(seconds: 15));
  } catch (e) {
    stderr.writeln('FAIL send post threw $e');
    exit(3);
  } finally {
    client.close();
    await server.close(force: true);
  }

  List<int> received;
  try {
    received = await posted.future.timeout(const Duration(seconds: 2));
  } catch (_) {
    stderr.writeln('FAIL receiver got no send body');
    exit(3);
  }
  final text = String.fromCharCodes(received);
  if (reply['ok'] != true ||
      seenMethod != 'POST' ||
      seenPath != '/api/wallet/send' ||
      !text.contains(marker)) {
    stderr.writeln(
      'FAIL receiver missed the posted send body method=$seenMethod path=$seenPath ok=${reply['ok']}',
    );
    exit(3);
  }
  stdout.writeln(
    'RECEIVER_OK bytes=${received.length} path=$seenPath marker_in_body=true',
  );

  if (dumpFile.existsSync()) {
    final dumped = dumpFile.readAsBytesSync();
    final same = _sameBytes(dumped, received);
    stderr.writeln(
      'FAIL SHEAR_DUMP_SEND path exists bytes_are_posted_body=$same dump_len=${dumped.length} posted_len=${received.length}',
    );
    exit(1);
  }
  stdout.writeln('PASS body delivered dump path absent');
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
