import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_request_guard.dart' show kRemoteNodeWarning;
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/she.dart';

/// R112 follow-on: `shear sync` reports a live sync only when the node
/// answered. A node that drops every request is a failed sync: a non-zero
/// exit and a fixed reason that names neither the node url nor its address.

Future<({String store, String pw})> _wallet() async {
  final dir = await Directory.systemTemp.createTemp('shear-r112-cli-');
  addTearDown(() => dir.delete(recursive: true));
  final store = '${dir.path}/w.shewall';
  final pw = File('${dir.path}/pw')..writeAsStringSync('r112-cli-password');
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

Future<HttpServer> _node({required bool answer}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((req) async {
    if (!answer) {
      final socket = await req.response.detachSocket();
      await socket.close();
      return;
    }
    req.response.headers.contentType = ContentType.json;
    final path = req.uri.path;
    if (path == '/stats' || path == '/api/stats') {
      req.response.write(jsonEncode({'ok': true, 'height': 5}));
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

Future<({int code, String out, String err})> _sync(
  ({String store, String pw}) w,
  String base, {
  bool json = false,
}) async {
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
  for (final json in [false, true]) {
    test('sync against a node that drops every request fails with a fixed reason (json: $json)', () async {
      final w = await _wallet();
      final server = await _node(answer: false);
      final base = 'http://127.0.0.1:${server.port}';
      final got = await _sync(w, base, json: json);
      final all = '${got.out}\n${got.err}';
      expect(got.code, isNot(0), reason: all);
      expect(all.contains('live=true'), isFalse, reason: all);
      expect(all.contains('"live":true'), isFalse, reason: all);
      expect(got.err, contains('sync failed: the node did not answer'));
      expect(all.contains('127.0.0.1'), isFalse, reason: all);
      expect(all.contains('://'), isFalse, reason: all);
      expect(all.contains(':${server.port}'), isFalse, reason: all);
    });
  }

  test('sync against a node that answers reports it live', () async {
    final w = await _wallet();
    final server = await _node(answer: true);
    final got = await _sync(w, 'http://127.0.0.1:${server.port}');
    expect(got.code, 0, reason: '${got.out}\n${got.err}');
    expect(got.out, contains('live=true'));
  });

  test('W5: status, balance and tx before any read print syncing, never a placeholder 0', () async {
    final w = await _wallet();
    for (final json in [true, false]) {
      for (final cmd in ['status', 'balance']) {
        final out = StringBuffer();
        final err = StringBuffer();
        final code = await runShearCli(
          [cmd, '--store', w.store, '--password-file', w.pw, if (json) '--json'],
          stdout: out,
          stderr: err,
          env: const {},
        );
        expect(code, 0, reason: '$cmd: $err');
        if (json) {
          final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
          expect(body['spendable'], 'syncing', reason: '$cmd --json: no read, no figure');
          expect(body['pending'], 'syncing', reason: '$cmd --json');
          // X5 (FUX P3-3): no height before a live read, as Closure says.
          if (cmd == 'status') expect(body['height'], 'syncing', reason: 'status --json: no read, no height');
        } else {
          expect(out.toString(), contains('spendable  syncing'), reason: cmd);
          expect(out.toString(), isNot(contains('spendable  0')), reason: cmd);
          if (cmd == 'status') expect(out.toString(), contains('height     syncing'), reason: '$out');
        }
      }
    }
  });

  test('W22: after a real read, status, balance and tx print the Spendable figure a send can use', () async {
    final w = await _wallet();
    final session = ShearSession(store: File(w.store));
    await session.loadOrCreate();
    final id = await session.unlock('r112-cli-password');
    final book = ShearLedger();
    bindCliLedger(book, id, session);
    final dest = book.syncDests(id.address, paymentCode: id.paymentCode).first;
    final seed = book.spendSeed!;
    // One 4 SHE block reward this wallet's seed admits (a sealed coinbase
    // output, as shear_wallet_test mines one), in a proven body above the
    // pin, at spend depth and anchor-ready.
    final v = 4 * kUnitsPerShe;
    var pot = nativeSealNote(v, dest20: hash20FromAddress(dest)!, kind: 'pot');
    pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
    final row = compactSealedVout(pot)..remove('address');
    final minedAt = kTestBookPinHeight + 1;
    final deep = minedAt + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(minedAt)! - 1;
    // A chain from its own genesis: a new CLI wallet scans from height 1.
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: deep > ready ? deep : ready);
    chain.addRow(minedAt, {
      'coinbase': true,
      'vout': [row],
    });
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
    final base = 'http://127.0.0.1:${server.port}';
    debugCliCheckpoint = chain.pin;
    addTearDown(() => debugCliCheckpoint = null);

    // What a send can use: a ledger bound as the CLI binds it, after a read
    // of the same node.
    final check = ShearLedger(pool: ShearPoolClient(baseUrl: base)..useOwnNode(base))..followWorker = true;
    bindCliLedger(check, id, session);
    await check.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    expect(check.spendableFigureReady(id.address, paymentCode: id.paymentCode), isTrue,
        reason: 'the read reached the tip: ${check.spendableReadError}');
    final usable = check.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    expect(usable, BigInt.from(v), reason: 'the note is Spendable and plannable');
    final figure = sheText(usable);

    Future<String> cli(List<String> args) async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runShearCli(
        [...args, '--store', w.store, '--password-file', w.pw, '--rpc', base],
        stdout: out,
        stderr: err,
        env: const {},
      );
      expect(code, 0, reason: '${args.first}: $err');
      return out.toString();
    }

    for (final cmd in ['status', 'balance']) {
      final body = jsonDecode((await cli([cmd, '--json'])).trim().split('\n').last) as Map<String, dynamic>;
      expect(body['spendable'], figure, reason: '$cmd --json after a read prints the figure');
      expect(body['pending'], '0', reason: '$cmd --json: nothing young');
      // X5 (FUX P3-3): after the read, status names the verified tip the GUI
      // shows, not one above it.
      if (cmd == 'status') expect(body['height'], check.bookTip, reason: 'status --json height after a read');
      expect(await cli([cmd]), contains('spendable  $figure SHE'), reason: cmd);
    }
    final synced = jsonDecode((await cli(['sync', '--json'])).trim().split('\n').last) as Map<String, dynamic>;
    expect(synced['spendable'], figure, reason: 'sync prints the figure its read gives');
    final syncPlain = await cli(['sync']);
    expect(syncPlain, contains('spendable  $figure SHE'));
    // X13 (FUX P3-10): the plain pending line of sync.
    expect(syncPlain, contains('pending    0 SHE'));
    final rows = check.shearviewTxs(id.address);
    expect(rows, isNotEmpty, reason: 'the read made a Shearview row for the mined note');
    expect(await cli(['tx', rows.first.id]), contains('spendable   $figure SHE'));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('X5 follow-up: one CLI read of a wallet with saved txs and a saved sealed height reaches the verified tip, and history counts from it', () async {
    final w = await _wallet();
    final session = ShearSession(store: File(w.store));
    await session.loadOrCreate();
    final id = await session.unlock('r112-cli-password');
    final book = ShearLedger();
    bindCliLedger(book, id, session);
    final home = book.homeDest(id.address, paymentCode: id.paymentCode);
    // More headers above the pin than the checked window holds: the walk
    // must not run past the bodies it has not read yet.
    final tip = kTestBookPinHeight + 30;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip);
    // The count comes from this chain row, four deep. The saved id is not it.
    final seed = book.spendSeed!;
    final v = 4 * kUnitsPerShe;
    var pot = nativeSealNote(v, dest20: hash20FromAddress(home)!, kind: 'pot');
    pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
    final mined = compactSealedVout(pot)..remove('address');
    chain.addRow(tip - 3, {
      'coinbase': true,
      'vout': [mined],
    });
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
    final base = 'http://127.0.0.1:${server.port}';
    debugCliCheckpoint = chain.pin;
    addTearDown(() => debugCliCheckpoint = null);
    // The platform walk's saved wallet: sealed at the tip, a receive 4 deep.
    session.rememberedSealedHeight = tip;
    session.rememberedTxs = [
      ShearTx(id: 'in-x5f', from: 'peer', to: home, units: she('1.5'), kind: 'receive', height: tip - 3, confirmed: false).toJson(),
    ];
    await session.persist();
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      ['history', '--store', w.store, '--password-file', w.pw, '--rpc', base, '--json'],
      stdout: out,
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    expect('$err', isNot(contains('syncing')), reason: 'one read reached the verified tip: $err');
    final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
    final row = (body['txs'] as List).cast<Map>().single;
    expect(row['id'], isNot('in-x5f'), reason: 'a saved tx is not the chain row');
    expect(row['height'], tip - 3);
    expect(row['confirmations'], 4, reason: 'counted from the verified tip the read reached');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('X5 follow-up: the login read (populateSpendableFromNode) of a fresh book reaches the verified tip in one read', () async {
    final tip = kTestBookPinHeight + 30;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      try {
        await req.drain<void>();
        if (await answerChainRead(chain, req)) return;
        req.response.statusCode = 404;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ok":false}');
        await req.response.close();
      } catch (_) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
    final base = 'http://127.0.0.1:${server.port}';
    final id = createIdentity();
    final ledger = ShearLedger(pool: ShearPoolClient(baseUrl: base)..useOwnNode(base))..bindIdentity(id);
    ledger.installCheckpoint(chain.pin);
    await ledger.populateSpendableFromNodeNanos(id.address, paymentCode: id.paymentCode);
    expect(ledger.spendableReadError, isEmpty, reason: 'the read did not stop short of the tip');
    expect(ledger.bookTip, tip, reason: 'one read verified the headers to the tip');
    expect(ledger.bodyScanTo, tip, reason: 'and proved every body to it');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('X5 follow-up: a CLI read that ends below the node tip (the walk needs more reads) says so on stderr', () async {
    final w = await _wallet();
    // The node names a tip whose top headers it does not serve yet (a node
    // still taking blocks): the read checks every header it is given and
    // ends below the tip. (LAG-1, 24 Nov: one read walks all the way to the
    // tip it was given, so the gap comes from the node, never from a cap.)
    // Every served header is hashed and checked in full (the interpreter
    // takes seconds each on the test host), so the gap is kept small: the
    // claim is where the read stops, not how far it walks.
    final tip = kTestBookPinHeight + 20;
    final served = kTestBookPinHeight + 6;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      try {
        await req.drain<void>();
        final q = req.uri.queryParameters;
        final asked = int.tryParse(q['height'] ?? q['from'] ?? '') ?? 0;
        if (req.uri.path.contains('header') && asked > served) {
          req.response.statusCode = 404;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"ok":false}');
          await req.response.close();
          return;
        }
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
    final base = 'http://127.0.0.1:${server.port}';
    debugCliCheckpoint = chain.pin;
    addTearDown(() => debugCliCheckpoint = null);
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      ['status', '--store', w.store, '--password-file', w.pw, '--rpc', base, '--json'],
      stdout: out,
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
    final reached = body['height'];
    expect(reached, isA<int>());
    expect(reached as int, served, reason: 'the read checks every header it is given and ends where the node stops serving them');
    // Old: nothing said. New: the read names where it stopped.
    expect('$err', contains('syncing: headers verified to $reached of $tip; read again to reach the tip'), reason: '$err');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W22: a read that fails prints syncing, never a figure or 0', () async {
    final w = await _wallet();
    final server = await _node(answer: false);
    debugCliCheckpoint = testBookPin();
    addTearDown(() => debugCliCheckpoint = null);
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      ['balance', '--store', w.store, '--password-file', w.pw, '--rpc', 'http://127.0.0.1:${server.port}', '--json'],
      stdout: out,
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
    expect(body['spendable'], 'syncing');
    expect(body['pending'], 'syncing');
    // X13 (FUX P3-10): stderr names why there is no figure, with no address.
    expect(err.toString(), contains('syncing: '), reason: '$err');
    expect(err.toString().contains('127.0.0.1'), isFalse, reason: '$err');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('X9 (VS NIT, W22 consent): status and balance do not contact a remote node without --public-ok, and say so',
      () async {
    final w = await _wallet();
    for (final cmd in ['status', 'balance']) {
      final out = StringBuffer();
      final err = StringBuffer();
      // A remote own node (a TEST-NET address): never contacted without consent.
      final code = await runShearCli(
        [cmd, '--store', w.store, '--password-file', w.pw, '--rpc', 'http://192.0.2.7:18443', '--json'],
        stdout: out,
        stderr: err,
        env: const {},
      );
      expect(code, 0, reason: '$cmd: $err');
      expect(err.toString(), contains('not read: a public node needs --public-ok. $kRemoteNodeWarning'), reason: '$cmd: $err');
      final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
      expect(body['spendable'], 'syncing', reason: cmd);
      expect(body['pending'], 'syncing', reason: cmd);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('Z7 (FUX P3-B): a node below the saved tip: the read reaches the node tip and prints no short-read line', () async {
    final w = await _wallet();
    final tip = kTestBookPinHeight + 2;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip);
    // The wallet saved a tip above this node's tip (another node, or this
    // one before it rewound).
    final session = ShearSession(store: File(w.store));
    await session.loadOrCreate();
    final id = await session.unlock(File(w.pw).readAsStringSync());
    session.rememberedSealedHeight = tip + 3;
    // A wallet that has used its dests: the saved archive (and its tip) is
    // what the CLI binds (a session with no dests binds no archive).
    final bound = ShearLedger();
    bindCliLedger(bound, id, session);
    bound.syncDests(id.address, paymentCode: id.paymentCode);
    session.rememberedDests = bound.exportedDests();
    expect(session.rememberedDests, isNotEmpty);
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
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      ['status', '--store', w.store, '--password-file', w.pw, '--rpc', 'http://127.0.0.1:${server.port}', '--json'],
      stdout: out,
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
    expect(body['height'], tip, reason: 'the read verified the headers to the node tip: $err');
    expect('$err', isNot(contains('read again')), reason: 'reading again cannot pass the node tip: $err');
    expect('$err', isNot(contains('of ${tip + 3}')), reason: 'the saved tip is not the node tip: $err');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('Z8 (FUX P3-C): a read that throws prints not read with a scrubbed reason, never the node address', () async {
    final w = await _wallet();
    final server = await _node(answer: true);
    debugCliCheckpoint = testBookPin();
    addTearDown(() => debugCliCheckpoint = null);
    debugCliReadFault = () async => throw const SocketException('Connection refused', address: null, port: 9100);
    addTearDown(() => debugCliReadFault = null);
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      ['balance', '--store', w.store, '--password-file', w.pw, '--rpc', 'http://127.0.0.1:${server.port}', '--json'],
      stdout: out,
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    expect('$err', contains('not read: $kFailNodeSilent'), reason: '$err');
    expect('$err', isNot(contains('127.0.0.1')), reason: '$err');
    expect('$err', isNot(contains('9100')), reason: '$err');
    expect('$err', isNot(contains('SocketException')), reason: '$err');
    final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
    expect(body['spendable'], 'syncing', reason: 'no read, no figure');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
