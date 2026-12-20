// C-546 F6. A body-proven note is saved slim: the range proof is dropped and
// the flag stays. The one rewind that clears the flag and keeps the height is
// a body read whose header has left the checked window
// (_scanBodyRange -> _rebackfillFromPin -> _rewindBodyScan(pin)). That scan
// turns body-proof mode on, so the same book already excludes the note.
// The file it writes is opened by a book that has not scanned. With the flag
// false, the height kept and the proof gone, that note must not count toward
// Spendable until a fresh body check sets the flag again.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

void main() {
  test('a rewound slim note does not count toward Spendable while body-proof mode is off', () async {
    const pinH = kTestBookPinHeight;
    const at = pinH + 2;
    // 20 blocks above the pin: the tip runs past the 16-header window.
    final chain = BodyChain.fromGenesis(pinHeight: pinH, tip: pinH + 20);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (await answerChainRead(chain, req)) return;
      req.response.statusCode = 404;
      await req.response.close();
    });
    final dir = Directory.systemTemp.createTempSync('shear-f6-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = '${dir.path}/headers.json';
    final base = 'http://127.0.0.1:${server.port}';

    final id = createIdentity();
    final seed = seedOf(id);
    final probe = ShearLedger()..bindIdentity(id);
    final dest = probe.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    final dests = probe.exportedDests();
    final stealth = probe.exportStealthDests();
    final full = sealedNoteOn(dest, seed, kUnitsPerShe, height: at)..['bodyProven'] = true;
    expect(full.containsKey('rangeProof'), isTrue, reason: 'the proven note still holds the proof this save drops');

    final hold = ShearLedger()..bindIdentity(id);
    hold.spendSeed = seed;
    hold.restoreDests(dests);
    hold.restoreStealthDests(stealth);
    hold.rememberNote(Map<String, dynamic>.from(full));
    final slim = hold.exportNotesForSession();
    expect(slim, hasLength(1));
    expect(slim.single['bodyProven'], isTrue);
    expect(slim.single.containsKey('rangeProof'), isFalse, reason: 'a body-proven note is saved without its range proof');
    expect(slim.single['height'], at);

    // Book A proves the headers and saves the window the rewind reads.
    final poolA = ShearPoolClient(baseUrl: base);
    addTearDown(poolA.close);
    final a = ShearLedger(pool: poolA)
      ..followWorker = true
      ..bindIdentity(id);
    a.installCheckpoint(chain.pin, storePath: store);
    await a.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    expect(a.bodyScanTo, chain.tip, reason: a.bodyScanError);
    final leaves = a.exportProvenLeaves();
    expect(leaves, isNotNull, reason: 'the proven cursor is what the rewind restores');

    // Book B holds the slim row, mode off, and has not rewound.
    final poolB = ShearPoolClient(baseUrl: base);
    addTearDown(poolB.close);
    final b = ShearLedger(pool: poolB)..bindIdentity(id);
    b.spendSeed = seed;
    b.restoreDests(dests);
    b.restoreStealthDests(stealth);
    b.installCheckpoint(chain.pin, storePath: store);
    b.noteLiveHeight(chain.tip);
    b.settleTo(chain.tip);
    b.restoreSessionNotes(slim, paymentCode: id.paymentCode);
    expect(b.bodyProofRequired, isFalse);
    final control = b.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    expect(control, BigInt.from(kUnitsPerShe), reason: 'a body-proven slim note counts before the rewind');

    b.restoreBodyScan(required: false, scanTo: at, leaves: leaves);
    expect(b.bodyScanTo, at);
    expect(b.bodyProofRequired, isFalse, reason: 'restoring the cursor does not turn body-proof mode on');
    final ok = await b.scanVerifiedBodies(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      hostTip: 0,
      rounds: 1,
      fetch: (h) => poolB.wireBlock(h),
    );
    expect(ok, isFalse);
    expect(b.bodyScanError, 'rechecking headers from the checkpoint');
    expect(b.bodyScanTo, pinH, reason: 'the body cursor goes back to the pin');
    expect(b.bodyProofRequired, isTrue, reason: 'the scan turns mode on, so this book is not the red');
    final rewound = b.exportNotesForSession();
    expect(rewound, hasLength(1));
    expect(rewound.single['height'], at, reason: 'the rewind keeps the height');
    expect(rewound.single['bodyProven'], isFalse, reason: 'the rewind clears the flag');
    expect(rewound.single.containsKey('rangeProof'), isFalse, reason: 'the proof stays dropped');

    // Book C is the next open of that file. It has not scanned, so mode is off.
    final c = ShearLedger()..bindIdentity(id);
    c.spendSeed = seed;
    c.restoreDests(dests);
    c.restoreStealthDests(stealth);
    c.noteLiveHeight(chain.tip);
    c.settleTo(chain.tip);
    c.restoreSessionNotes(rewound, paymentCode: id.paymentCode);
    expect(c.bodyProofRequired, isFalse);
    final again = c.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    expect(again, BigInt.zero, reason: 'a rewound slim note is not Spendable until a fresh body check');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
