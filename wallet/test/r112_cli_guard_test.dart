import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';

/// R112 follow-on: the CLI's last-resort handler prints a failure without
/// the node url, the dest or a path the thrown text carries.

const _dest = 'ssa1cliguardmarkerdest00';

Future<Object> _droppedRead() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((req) async {
    final socket = await req.response.detachSocket();
    await socket.close();
  });
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  addTearDown(http.close);
  try {
    final req = await http.getUrl(Uri.parse('http://127.0.0.1:${server.port}/api/wallet/history?address=$_dest'));
    await (await req.close()).drain<void>();
  } catch (e) {
    return e;
  }
  fail('the dropped read answered');
}

Future<({int code, String err})> _guard(Object thrown) async {
  final err = StringBuffer();
  final code = await guardShearCli(() async => throw thrown, err);
  return (code: code, err: err.toString());
}

void _expectHidden(String shown) {
  expect(shown.contains(_dest), isFalse, reason: shown);
  expect(shown.contains('://'), isFalse, reason: shown);
  expect(shown.contains('127.0.0.1'), isFalse, reason: shown);
  expect(shown.contains('192.0.2.7'), isFalse, reason: shown);
  expect(shown.contains('r112pathmarker'), isFalse, reason: shown);
}

void main() {
  test('a dropped node read thrown out of a command prints the failure, not the url or the dest', () async {
    final got = await _guard(await _droppedRead());
    expect(got.code, 1);
    expect(got.err.trim(), kFailNodeSilent);
    _expectHidden(got.err);
  });

  test('a node reason naming the dest, a url and a path prints a fixed reason', () async {
    final got = await _guard(StateError('refused for $_dest by http://192.0.2.7:8545 at /var/lib/r112pathmarker/db'));
    expect(got.code, 1);
    expect(got.err.trim(), kFailNodeSilent);
    _expectHidden(got.err);
  });

  test('a format error naming a path prints a fixed reason; a plain one is shown as written', () async {
    final got = await _guard(const FormatException('cannot read /home/user/r112pathmarker/w.shewall'));
    expect(got.code, 2);
    expect(got.err.trim(), kFailPrivateDetail);
    _expectHidden(got.err);
    final plain = await _guard(const FormatException('need --password-file or SHEAR_WALLET_PASSWORD'));
    expect(plain.err.trim(), 'need --password-file or SHEAR_WALLET_PASSWORD');
  });

  // V10 (FUX r6 P3-3): a StateError prints its message only, never Dart's
  // 'Bad state: ' prefix (the GUI shows the message without it too).
  test('a wallet reason is shown as written, without the Bad state prefix', () async {
    final got = await _guard(StateError('Waiting for sync.'));
    expect(got.code, 1);
    expect(got.err, 'Waiting for sync.\n');
    final sync = await _guard(StateError(kErrHeaderSync));
    expect(sync.err, '$kErrHeaderSync\n');
    final short = await _guard(StateError('insufficient'));
    expect(short.err, 'insufficient\n');
    for (final e in [got.err, sync.err, short.err]) {
      expect(e, isNot(contains('Bad state')), reason: e);
    }
    // A StateError naming a host is still hidden.
    final host = await _guard(StateError('mynode.de refused'));
    expect(host.err.trim(), kFailNodeSilent);
  });
}
