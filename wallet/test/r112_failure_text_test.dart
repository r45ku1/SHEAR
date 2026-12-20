import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart' show ShearReserve, postReserveDeposit;
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

import 'support/sealed_book.dart';

/// R112 follow-on: every wallet surface that shows a caught failure (a pane
/// remark, the Spendable line, the local-node status, a snack bar)
/// names the failure without the node, host, port, URL, dest or file path
/// the raw exception text carries. Each case drives a real failure.

const _dest = 'ssa1failuretextmarkerdest';

Future<HttpServer> _dropServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final socket = await req.response.detachSocket();
    await socket.close();
  });
  return server;
}

/// A real transport failure: the node drops a read whose url names [_dest].
Future<({Object error, String base})> _droppedRead() async {
  final server = await _dropServer();
  addTearDown(server.close);
  final base = 'http://127.0.0.1:${server.port}';
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  addTearDown(http.close);
  try {
    final req = await http.getUrl(Uri.parse('$base/api/wallet/history?address=$_dest'));
    await (await req.close()).drain<void>();
  } catch (e) {
    return (error: e, base: base);
  }
  fail('the dropped read answered');
}

void _expectHidden(String shown, {required String base, String? also}) {
  expect(shown.contains(base), isFalse, reason: shown);
  expect(shown.contains('127.0.0.1'), isFalse, reason: shown);
  expect(shown.contains(_dest), isFalse, reason: shown);
  expect(shown.contains('://'), isFalse, reason: shown);
  expect(shown.contains('HttpException'), isFalse, reason: shown);
  if (also != null) expect(shown.contains(also), isFalse, reason: shown);
}

class _DroppingPool extends SealedNotePool {
  _DroppingPool(this.failure);

  final Object failure;

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    throw failure;
  }
}

void main() {
  test('a lock the node drops names the failure, not the node or the dest', () async {
    final dropped = await _droppedRead();
    expect('${dropped.error}', contains(_dest), reason: 'the raw text names the dest');
    final book = SealedBook.fund([10 * kUnitsPerShe], notePool: _DroppingPool(dropped.error));
    addTearDown(book.pool.close);
    final dest = vaultDest(book.id.address, viewKey: book.id.viewKey)!;
    final reserve = ShearReserve()
      ..applyRemotePortal(dest, {
        'dest': dest,
        'currentEpoch': 0,
        'epochStartMs': 0,
        'chainEpoch': 0,
        'chainEpochStartMs': DateTime.now().millisecondsSinceEpoch,
      });
    final r = await postReserveDeposit(
      ledger: book.ledger,
      reserve: reserve,
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      dest: dest,
      nanos: BigInt.from(kPiSheNanos),
      depth: 0,
      spendSeed: book.seed,
      local: false,
      publicIpConsent: true,
    );
    expect(r.posted, isFalse);
    expect(book.pool.posts, isNotEmpty, reason: 'the lock reached the dropping node');
    expect(r.remark, contains('the node did not answer'));
    _expectHidden(r.remark, base: dropped.base);
  });

  test('a vote the node drops names the failure, not the node or the dest', () async {
    final dropped = await _droppedRead();
    final shown = voteFailCopy(dropped.error);
    expect(shown, contains('the node did not answer'));
    _expectHidden(shown, base: dropped.base);
    // A vote reason the wallet named itself is shown as before.
    expect(voteFailCopy(StateError('vote_locked')), 'Vote already sealed for this epoch');
  });

  test('a block read the node drops shows on the Spendable line without the node or the dest', () async {
    final dropped = await _droppedRead();
    final shown = blockReadFailure(dropped.error);
    expect(shown, 'block read: the node did not answer');
    _expectHidden(shown, base: dropped.base);
  });

  test('a local node that cannot start names the failure, not the program path', () async {
    final dir = await Directory.systemTemp.createTemp('shear-r112-node-');
    addTearDown(() => dir.delete(recursive: true));
    final missing = '${dir.path}/r112pathmarker/shear-node';
    final side = ShearNodeSidecar(
      nodeBinary: missing,
      dataDir: dir.path,
      emptyDatadir: true,
      startProcess: (binary, env, args) async {
        // The program cannot start; it names a seal key folder of the test all the same (PA8-1).
        await Process.start(binary, args, environment: {...env, 'SHEAR_SEAL_KEY_DIR': '${dir.path}${Platform.pathSeparator}keys'});
      },
    );
    side.select(ClosureSendMode.localNode);
    final progress = await side.apply();
    expect(progress, startsWith('Local node did not start.'));
    expect(progress, contains('the program could not be started'));
    expect(progress.contains('r112pathmarker'), isFalse, reason: progress);
    expect(progress.contains(dir.path), isFalse, reason: progress);
    expect(progress.contains('ProcessException'), isFalse, reason: progress);
  });

  test('a snack bar reason from a prover that did not load hides the library path', () {
    const path = '/data/app/r112pathmarker/lib/arm64/libshear_admit.so';
    final err = StateError('admit_lib_load: $path: Invalid argument(s): Failed to load dynamic library');
    final shown = shownFailure(err.message);
    expect(shown.contains('r112pathmarker'), isFalse, reason: shown);
    expect(shown.contains('/data/app'), isFalse, reason: shown);
    expect(shown, 'the prover library could not be loaded');
    // A wallet reason with no private detail is shown as written.
    expect(shownFailure('fee_short'), 'fee_short');
    expect(shownFailure(kErrNoSealedNote), kErrNoSealedNote);
    expect(shownFailure('pool returned an error page (http_502)'), 'pool returned an error page (http_502)');
  });

  test('W9: an IPv6 literal and a host:port are hidden', () {
    expect(failureTextLeaks('peer [2001:db8::1]:9100 refused'), isTrue);
    expect(failureTextLeaks('peer 2001:db8::1 refused'), isTrue);
    expect(failureTextLeaks('seed.example.net:8443 refused'), isTrue);
    expect(failureTextLeaks('localhost:18332 refused'), isTrue);
    expect(shownFailure('peer [2001:db8::1]:9100 refused'), kFailNodeSilent);
    expect(shownFailure('seed.example.net:8443 refused'), kFailNodeSilent);
    // A reason the wallet wrote itself still shows as written.
    expect(shownFailure('fee_short'), 'fee_short');
    expect(shownFailure('waiting for header sync'), 'waiting for header sync');
  });

  test('W9: no snack bar in the app shows a caught error raw', () {
    final src = File('lib/main.dart').readAsStringSync();
    final raw = RegExp(r"""snack\(\s*'[^']*\$\{?e\}?[^']*'""").allMatches(src).map((m) => m.group(0)).toList();
    expect(raw, isEmpty, reason: 'a caught error goes through shownFailure: $raw');
  });

  test('X16 (CA P3-5): a single-label host:port and a bare host name are hidden', () {
    expect(failureTextLeaks('mynode:9100 refused'), isTrue);
    expect(failureTextLeaks('seed.example.net refused'), isTrue);
    expect(failureTextLeaks('connect to node-a.lan failed'), isTrue);
    expect(shownFailure('mynode:9100 refused'), kFailNodeSilent);
    expect(shownFailure('seed.example.net refused'), kFailNodeSilent);
    // Reasons the wallet writes itself, with a file name or a figure, still
    // show as written.
    for (final own in [
      'waiting for header sync',
      'fee_short',
      'Not enough Continuum spendable for vote tx fee 0.000001 SHE',
      'shewall.bin could not be sealed',
      'Vote already sealed for this epoch',
    ]) {
      expect(shownFailure(own), own, reason: own);
    }
  });

  test('Z9 (CA P3-2): a host-like token on any suffix is hidden; the wallet own texts are not', () {
    for (final raw in [
      'mynode.de refused',
      'box.internal:9100',
      'pool.xyz did not answer',
      'connect to my-node.example failed',
      'host node1.co.uk unreachable',
    ]) {
      expect(failureTextLeaks(raw), isTrue, reason: raw);
      expect(shownFailure(raw), kFailNodeSilent, reason: raw);
    }
    // Every reason the wallet writes itself (a StateError text, a kErr or
    // kFail constant) still shows as written.
    final own = <String>{
      'shewall.bin could not be sealed',
      'vote-plan.json could not be written',
      'e.g. a figure of 0.5 SHE',
    };
    final lit = RegExp(r"(?:StateError|FormatException)\(\s*'([^'$\\]*)'\s*\)|^const k(?:Err|Fail)\w*\s*=\s*'([^'$\\]*)';",
        multiLine: true);
    for (final f in Directory('lib').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final m in lit.allMatches(f.readAsStringSync())) {
        final t = m.group(1) ?? m.group(2)!;
        if (t.contains(' ')) own.add(t);
      }
    }
    expect(own.length, greaterThan(20));
    for (final t in own) {
      if (RegExp(r'://|SocketException|path =|admit_lib_load|node_start:|\bssa1|\bshe1').hasMatch(t)) continue;
      expect(failureTextLeaks(t), isFalse, reason: 'own text caught as a leak: $t');
      expect(shownFailure(t), t, reason: t);
    }
  });

  test('V7 (CA r6 P3-2): a host label with an underscore is hidden; the wallet own codes are not', () {
    for (final raw in [
      'shear_node:9100 refused',
      'my_node.lan did not answer',
      'connect to shear_node.internal:9100 failed',
    ]) {
      expect(failureTextLeaks(raw), isTrue, reason: raw);
      expect(shownFailure(raw), kFailNodeSilent, reason: raw);
    }
    for (final own in ['fee_short', 'not_voter', 'stake_reward']) {
      expect(failureTextLeaks(own), isFalse, reason: own);
      expect(shownFailure(own), own, reason: own);
    }
  });

  test('V8: a node reason naming a path or a dest keeps the private-detail text; only a host reads as the node not answering', () {
    const dest = 'ssa1qpzry9x8gf2tvdw0s3jn54khce6mua7l';
    for (final raw in [
      'claim refused for $dest at /var/lib/shear/r112pathmarker/blocks.db',
      'refused at /srv/shear/node/chain.db',
      'claim refused for $dest',
      r'refused at C:\shear\data\chain.db',
    ]) {
      expect(failureTextLeaks(raw), isTrue, reason: raw);
      expect(shownFailure(raw), kFailPrivateDetail, reason: raw);
    }
    // A host token, and a transport failure, still read as the node not answering.
    for (final raw in ['mynode.de refused', 'shear_node:9100 refused', 'SocketException: refused, path = /x/y']) {
      expect(shownFailure(raw), kFailNodeSilent, reason: raw);
    }
  });
}
