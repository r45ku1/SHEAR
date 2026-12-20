// W6 (round-6 mutant v5c survived): _rewindBodyScan drops the vote census
// proven above the height it rewinds to. On most paths that lower the cursor
// a second drop follows (_adoptReorg -> _forgetAbove -> _dropChainDataAbove),
// so deleting the line in _rewindBodyScan changed nothing there. One path has
// no second drop: a body read whose header has left the checked window walks
// the headers again from the pin (_scanBodyRange -> _rebackfillFromPin ->
// _rewindBodyScan(pin), then _resetChainToPin), with no fork point adopted.
// Every census proven above the pin was proven against headers that reset
// dropped, so it must go with the cursor; with the line deleted it stayed,
// and a vote could plan against it until the re-walk reached it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/scanned_book.dart';

void main() {
  test('W6: a header-window reset rewinds the body cursor to the pin and drops the census proven above it', () async {
    const epoch = 3;
    const pinH = kTestBookPinHeight;
    const at = pinH + 2;
    // 20 blocks above the pin: the tip runs past the 16-header window.
    final chain = BodyChain.fromGenesis(pinHeight: pinH, tip: pinH + 20);
    chain.addRow(at, {
      'coinbase': true,
      'epochCensusCommit': [
        {'epoch': epoch, 'leafCount': 2, 'openHeight': at},
      ],
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (await answerChainRead(chain, req)) return;
      req.response.statusCode = 404;
      await req.response.close();
    });
    final dir = Directory.systemTemp.createTempSync('shear-w6-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = '${dir.path}/headers.json';
    final id = createIdentity();
    final base = 'http://127.0.0.1:${server.port}';
    final census = (epoch: epoch, leafCount: 2, openHeight: at);

    // Book A proves every body to the tip (the census among them) and saves
    // its header window.
    final poolA = ShearPoolClient(baseUrl: base);
    addTearDown(poolA.close);
    final a = ShearLedger(pool: poolA)
      ..followWorker = true
      ..bindIdentity(id);
    a.installCheckpoint(chain.pin, storePath: store);
    await a.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    expect(a.bodyScanTo, chain.tip, reason: a.spendableReadError);
    expect(a.epochCensus(epoch), census, reason: 'control: the scan proved the census');

    // Book B: the same wallet restored with its cursor at the census body
    // (the census proven there), while the saved window holds only the last
    // 16 headers. The next body it needs has no checked header.
    final poolB = ShearPoolClient(baseUrl: base);
    addTearDown(poolB.close);
    final b = ShearLedger(pool: poolB)..bindIdentity(id);
    b.installCheckpoint(chain.pin, storePath: store);
    b.noteLiveHeight(chain.tip);
    b.settleTo(chain.tip);
    b.restoreBodyScan(required: true, scanTo: at, leaves: a.exportProvenLeaves());
    expect(b.bodyScanTo, at);
    expect(b.epochCensus(epoch), census, reason: 'control: the restored cursor carries the census');
    final okB = await b.scanVerifiedBodies(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      hostTip: 0,
      rounds: 1,
      fetch: (h) => poolB.wireBlock(h),
    );
    expect(okB, isFalse);
    b.noteSpendableReadFailed();
    expect(b.spendableReadError, 'rechecking headers from the checkpoint');
    expect(b.bodyScanTo, pinH, reason: 'the body cursor goes back to the pin');
    expect(b.epochCensus(epoch), isNull, reason: 'a census proven against a dropped header is gone with the cursor');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
