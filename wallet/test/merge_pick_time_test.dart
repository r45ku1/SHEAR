// One background merge-start at 1,000 notes. The printed selectPool and
// preSeal times are the measurement. This test does not expect a duration.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

void main() {
  tearDown(() {
    debugHeaderHashServiceInTests = false;
    debugFollowStepSink = null;
  });

  test('background merge start at 1000 notes records one index select and one preSeal', () async {
    final dir = Directory.systemTemp.createTempSync('shear-merge-time-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final id = createIdentity();
    final Uint8List seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    for (var i = 0; i < 40; i++) {
      final note = sealedNoteOn(dest, seed, kUnitsPerShe, height: 1)..['bodyProven'] = true;
      ledger.rememberNote(note);
      pool.addLive(note, 1);
    }
    for (var i = 0; i < 960; i++) {
      final note = sealedNoteOn(dest, seed, 3 * kUnitsPerShe, height: 1)..['bodyProven'] = true;
      ledger.rememberNote(note);
      pool.addLive(note, 1);
    }
    expect(ledger.notes.length, 1000);
    ledger.restoreSessionLockDebits([
      {
        'pk': dest,
        'nanos': '${5 * kUnitsPerShe ~/ 2}',
        'tags': <String>['cd' * 32],
        'commits': <String>[],
      },
    ]);
    ledger.pinTestBook();
    ledger.bindHeaderStore('${dir.path}/verified-headers.json');
    const height = 1;
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final tip = deep > ready ? deep : ready;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    debugHeaderHashServiceInTests = true;
    final chain = BodyChain(tip: ledger.bookTip);
    pool.bodyChain = chain;
    ledger.applyTipHeader(chain.headerAt(chain.tip), sealedHeight: chain.tip);
    ledger.debugFollowSpendable(id.address, paymentCode: id.paymentCode);
    expect(ledger.debugSpendableIndexValid, isTrue, reason: 'the follow built the index');

    final picks0 = debugMergeIndexPicks;
    final full0 = debugMergeFullPicks;
    final steps = <String, int>{};
    final calls = <String, int>{};
    debugFollowStepSink = (s, us, more) {
      steps[s] = (steps[s] ?? 0) + us;
      calls[s] = (calls[s] ?? 0) + 1;
    };
    ledger.startPayoutConsolidate(id.address, paymentCode: id.paymentCode);
    final rounds = await ledger.finishPayoutConsolidate();
    debugFollowStepSink = null;
    final sel = steps['merge.selectPool'];
    final pre = steps['merge.preSeal'];
    final sum = sel == null || pre == null ? -1 : sel + pre;
    final parts = [
      for (final e in steps.entries)
        if (e.key.startsWith('merge.')) '${e.key}=${e.value}',
    ].join(' ');
    // ignore: avoid_print
    print('MERGE_START_BG notes=1000 rounds=$rounds selectPoolUs=${sel ?? -1} '
        'preSealUs=${pre ?? -1} sumUs=$sum '
        'selCalls=${calls['merge.selectPool'] ?? 0} preCalls=${calls['merge.preSeal'] ?? 0} '
        'indexPicks=${debugMergeIndexPicks - picks0} fullPicks=${debugMergeFullPicks - full0} '
        'block=$debugMergeIndexBlockReason $parts');
    expect(rounds, 1, reason: 'one background round ran');
    expect(debugMergeIndexPicks - picks0, greaterThan(0), reason: 'the round read the index');
    expect(debugMergeFullPicks - full0, 0, reason: 'the round did not walk the full plan');
    expect(calls['merge.selectPool'], 1, reason: 'one select');
    expect(calls['merge.preSeal'], 1, reason: 'one preSeal');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
