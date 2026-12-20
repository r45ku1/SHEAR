import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

/// S4: R112's leak sweep (one shared shownFailure) did not see the lines
/// R01c added. Every R01c site that turns a caught failure into text a
/// user sees must name the failure, not the node, the dest or a path.

const _dest = 'ssa1r01cleakmarkerdest';

Future<({Object error, String base})> _droppedRead() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(server.close);
  server.listen((req) async {
    final socket = await req.response.detachSocket();
    await socket.close();
  });
  final base = 'http://127.0.0.1:${server.port}';
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  addTearDown(http.close);
  try {
    final req = await http.getUrl(Uri.parse('$base/block?wire=1&dest=$_dest'));
    await (await req.close()).drain<void>();
  } catch (e) {
    return (error: e, base: base);
  }
  fail('the dropped read answered');
}

/// The body scan throws the transport failure; everything else is the
/// shipped ledger.
class _ThrowingScan extends ShearLedger {
  _ThrowingScan(this.failure, {super.pool});

  final Object failure;

  @override
  Future<bool> scanVerifiedBodies({
    required String restFrame,
    String? paymentCode,
    SendPort? partials,
    int hostTip = 0,
    Future<Map<String, dynamic>?> Function(int height)? fetch,
    Future<List<({int height, Uint8List header})>> Function(int from, int to)? fetchHeaders,
    int? rounds,
  }) async {
    throw failure;
  }
}

void main() {
  test('S4: a collate whose body scan the node drops names the failure, not the node or the dest', () async {
    final dropped = await _droppedRead();
    final id = createIdentity();
    final pool = ShearPoolClient(baseUrl: dropped.base);
    addTearDown(pool.close);
    final ledger = _ThrowingScan(dropped.error, pool: pool)..bindIdentity(id);
    final saw = await ledger.collateSpendNotes(restFrame: id.address, paymentCode: id.paymentCode);
    expect(saw, isFalse);
    final shown = ledger.bodyScanError;
    expect(shown, blockReadFailure(dropped.error), reason: shown);
    expect(shown.contains(dropped.base), isFalse, reason: shown);
    expect(shown.contains('127.0.0.1'), isFalse, reason: shown);
    expect(shown.contains(_dest), isFalse, reason: shown);
    expect(shown.contains('://'), isFalse, reason: shown);
    expect(shown.contains('HttpException'), isFalse, reason: shown);
  });
}
