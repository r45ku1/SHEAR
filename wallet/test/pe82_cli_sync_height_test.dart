// PE-82: `shear sync` prints the sealed height its book holds (the verified
// tip), never the saved tipHeight (sealed + 1) as "the height". It prints
// the live tip only when this run read one from the node; otherwise it says
// the tip was not read.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';

Future<({String store, String pw})> _wallet() async {
  final dir = await Directory.systemTemp.createTemp('shear-pe82-cli-');
  addTearDown(() => dir.delete(recursive: true));
  final store = '${dir.path}/w.shewall';
  final pw = File('${dir.path}/pw')..writeAsStringSync('pe82-cli-password');
  final err = StringBuffer();
  final code = await runShearCli(
    ['create', '--store', store, '--password-file', pw.path],
    stdout: StringBuffer(),
    stderr: err,
    env: const {},
  );
  expect(code, 0, reason: '$err');
  return (store: store, pw: pw.path);
}

/// A node that answers /stats with [stats] and an empty history, and
/// serves no headers.
Future<HttpServer> _statsNode(Map<String, dynamic> stats) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    final path = req.uri.path;
    if (path == '/stats' || path == '/api/stats') {
      req.response.write(jsonEncode(stats));
    } else if (path.endsWith('/history')) {
      req.response.write(jsonEncode({'ok': true, 'txs': const []}));
    } else {
      req.response.statusCode = 404;
      req.response.write('{"ok":false}');
    }
    await req.response.close();
  });
  return server;
}

Future<({int code, String out, String err})> _sync(({String store, String pw}) w, String base, {bool json = false}) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await runShearCli(
    ['sync', '--store', w.store, '--password-file', w.pw, '--rpc', base, if (json) '--json'],
    stdout: out,
    stderr: err,
    env: const {},
  );
  return (code: code, out: out.toString(), err: err.toString());
}

void main() {
  test('PE-82: sync names the live tip it read this run, and no sealed height it has not verified', () async {
    final w = await _wallet();
    final server = await _statsNode({'ok': true, 'height': 5});
    final base = 'http://127.0.0.1:${server.port}';
    final plain = await _sync(w, base);
    expect(plain.code, 0, reason: '${plain.out}\n${plain.err}');
    expect(plain.out, contains('tip=5'), reason: plain.out);
    expect(plain.out, contains('sealed=$kCliSyncing'), reason: 'no header was verified: ${plain.out}');
    expect(plain.out, isNot(contains('height=')), reason: 'no saved tipHeight is printed as the height: ${plain.out}');
    final js = await _sync(w, base, json: true);
    final body = jsonDecode(js.out.trim().split('\n').last) as Map<String, dynamic>;
    expect(body['tip'], 5, reason: js.out);
    expect(body['sealed'], kCliSyncing, reason: js.out);
    expect(body.containsKey('height'), isFalse, reason: js.out);
  });

  test('PE-82: a node answer with no tip height prints that the tip was not read', () async {
    final w = await _wallet();
    final server = await _statsNode({'ok': true});
    final base = 'http://127.0.0.1:${server.port}';
    final plain = await _sync(w, base);
    expect(plain.code, 0, reason: '${plain.out}\n${plain.err}');
    expect(plain.out, contains('tip=not read'), reason: plain.out);
    final js = await _sync(w, base, json: true);
    final body = jsonDecode(js.out.trim().split('\n').last) as Map<String, dynamic>;
    expect(body['tip'], 'not read', reason: js.out);
  });

  test('PE-82: with a saved sealed height above the node, sync prints the sealed height it verified and the node tip', () async {
    final w = await _wallet();
    final tip = kTestBookPinHeight + 2;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip);
    final session = ShearSession(store: File(w.store));
    await session.loadOrCreate();
    final id = await session.unlock(File(w.pw).readAsStringSync());
    // The saved book: sealed 3 above this node's tip.
    session.rememberedSealedHeight = tip + 3;
    final bound = ShearLedger();
    bindCliLedger(bound, id, session);
    bound.syncDests(id.address, paymentCode: id.paymentCode);
    session.rememberedDests = bound.exportedDests();
    await session.persist();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      try {
        await req.drain<void>();
        if (await answerChainRead(chain, req)) return;
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path.endsWith('/history')) {
          req.response.write(jsonEncode({'ok': true, 'txs': const []}));
        } else {
          req.response.statusCode = 404;
          req.response.write('{"ok":false}');
        }
        await req.response.close();
      } catch (_) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
    debugCliCheckpoint = chain.pin;
    addTearDown(() => debugCliCheckpoint = null);
    final base = 'http://127.0.0.1:${server.port}';
    final js = await _sync(w, base, json: true);
    expect(js.code, 0, reason: js.err);
    final body = jsonDecode(js.out.trim().split('\n').last) as Map<String, dynamic>;
    expect(body['sealed'], tip, reason: 'the verified tip, not the saved one: ${js.out}');
    expect(body['tip'], tip, reason: js.out);
    expect(js.out, isNot(contains('${tip + 3}')), reason: js.out);
    expect(js.out, isNot(contains('${tip + 4}')), reason: js.out);
    final plain = await _sync(w, base);
    expect(plain.out, contains('sealed=$tip  tip=$tip'), reason: plain.out);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
