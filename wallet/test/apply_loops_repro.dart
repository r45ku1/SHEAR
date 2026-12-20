// LAG-6 reproduction of the follow.applyLoops spike (step-sink probe at
// aa7ae4c: 21 to 37 s at 300 to 400 notes held). Not a suite file:
//
//   flutter test -j 1 -r expanded test/apply_loops_repro.dart
//
// A wallet holding 320 notes posts one merge; the node mines it and serves
// it as a send. The follow of that block is timed step by step through the
// ledger's step sink. It prints REPRO lines and asserts nothing about time.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

void main() {
  test('repro: the follow of a block that holds the wallet own merge, 320 notes held', () async {
    const count = 320;
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
    for (var i = 0; i < count; i++) {
      final at = 1 + i <= top ? 1 + i : top;
      final note = sealedNoteOn(dest, seed, 200000000, height: at)..['bodyProven'] = true;
      ledger.rememberNote(note);
      pool.addLive(note, at);
    }
    ledger.pinTestBook();
    final tip = count + ShearLedger.spendableConfirmations;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final chain = BodyChain(tip: ledger.bookTip);
    pool.bodyChain = chain;
    // The book is set up at its tip with no checked header above the pin:
    // the first follow walks every header from the pin. Count that walk, then
    // measure the follow of the next block alone.
    final counts = <String, int>{};
    final steps = <String, int>{};
    debugFollowStepSink = (step, micros, more) {
      steps[step] = (steps[step] ?? 0) + micros;
      counts[step] = (counts[step] ?? 0) + 1;
    };
    addTearDown(() => debugFollowStepSink = null);
    // The book's body cursor is set at its tip (scanToTip) with no checked
    // header above the pin; a follow walks headers below the body cursor 32
    // a pass, two passes a follow (the scan loop ends when the checked chain
    // is not above the bodies). That walk is the fixture's set-up, not the
    // block under test: it is finished here, header by header, first.
    final warm = Stopwatch()..start();
    for (var pass = 0; pass < 32; pass++) {
      final before = counts['headerCheck'] ?? 0;
      await ledger.catchUpVerifiedChain(tip, fetch: chain.fetch);
      if ((counts['headerCheck'] ?? 0) == before) break;
    }
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print('REPRO warm-up followMs=${warm.elapsedMilliseconds} headerChecks=${counts['headerCheck'] ?? 0} '
        'headerCheckMs=${((steps['headerCheck'] ?? 0) / 1000).toStringAsFixed(1)} bookTip=${ledger.bookTip} pin=$kTestBookPinHeight');
    counts.clear();
    steps.clear();
    final rounds = await ledger.consolidateSpendableNotes(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      spendSeed: seed,
      allowPublicHttp: true,
      publicNode: false,
      maxRounds: 1,
    );
    expect(rounds, 1);
    // The merge record keeps the body it posted.
    final posted = Map<String, dynamic>.from(ledger.pendingMerges.single['body'] as Map);
    chain.addRow(tip + 1, <String, dynamic>{...nodeHeldRow(posted), 'kind': 'send'});
    counts.clear();
    steps.clear();
    final sw = Stopwatch()..start();
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    final ms = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print('REPRO notes=${ledger.notes.length} followMs=$ms applyLoopsMs=${((steps['applyLoops'] ?? 0) / 1000).toStringAsFixed(1)} '
        'bookTip=${ledger.bookTip} scan=${ledger.bodyScanTo} steps=${{for (final e in steps.entries) e.key: (e.value / 1000).toStringAsFixed(1)}} '
        'calls=$counts');
    expect(ledger.bodyScanTo, tip + 1, reason: ledger.bodyScanError);
  }, timeout: const Timeout(Duration(minutes: 40)));
}
