import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show spendableFigureText;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show kPoolFeeDest;

import 'support/she.dart';

/// True when [gaps] are not one constant, one shared draw, or an arithmetic
/// schedule. The send loop records one entry per batch through
/// [waitForNextBatchInSend].
bool multiBatchGapsUnlinkable(List<int> gaps) {
  if (gaps.length < 6) return false;
  if (gaps.toSet().length < 2) return false;
  final step = gaps[1] - gaps[0];
  for (var i = 2; i < gaps.length; i++) {
    if (gaps[i] - gaps[i - 1] != step) return true;
  }
  return false;
}

Map<String, dynamic> _bareNote(int i, String amount) => {
      'address': kPoolFeeDest,
      'nanos': '${she(amount)}',
      'height': 1,
      'locked': false,
      'spent': false,
    };

void main() {
  tearDown(resetMultiBatchGapProbe);

  test('batches of one multi-batch send are not spaced by one predictable gap', () async {
    debugProbeMultiBatchGaps = true;
    final random = Random(1);
    const batches = 6;
    for (var i = 0; i < batches; i++) {
      await waitForNextBatchInSend(batchCount: batches, random: random);
    }
    final gaps = List<int>.from(debugMultiBatchGapsMs);
    expect(gaps, hasLength(batches), reason: 'inter-batch gaps were $gaps');
    expect(
      gaps.every((ms) => ms > 79),
      isTrue,
      reason: 'old 0..79 pad was $gaps',
    );
    expect(
      gaps.every((ms) => ms >= kTargetBlockIntervalMs),
      isTrue,
      reason: 'gap short of one target block: $gaps',
    );
    expect(
      multiBatchGapsUnlinkable(gaps),
      isTrue,
      reason: 'inter-batch gaps were $gaps',
    );
  });

  test('the send loop waits with the same draw the probe records', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    const call =
        'await waitForNextBatchInSend(batchCount: batches.length, batchesSent: sentTxs, progress: progress);';
    final sendAt = src.indexOf(call);
    expect(sendAt, greaterThan(0));
    final forAt = src.lastIndexOf('for (var i = 0; i < batches.length; i++)', sendAt);
    expect(forAt, greaterThanOrEqualTo(0));
    expect(sendAt - forAt, inInclusiveRange(1, 4000));
    final window = src.substring(forAt, sendAt + call.length);
    expect(window, contains('if (i > 0) {'));
    expect(src.substring(sendAt, src.indexOf('return last!;', sendAt)), contains('sentTxs += 1'));
    expect(
      src,
      contains(
        "await waitForNextBatchInSend(batchCount: 2, batchesSent: rounds, progress: progress, phase: 'merge-wait');",
      ),
    );
    final waitAt = src.indexOf('Future<void> waitForNextBatchInSend');
    expect(waitAt, greaterThan(0));
    final wait = src.substring(waitAt, src.indexOf('class ShearLedger'));
    // W13: a test-only override; production draws the gap.
    expect(wait, contains('final ms = debugMultiBatchGapMsOverride ?? multiBatchGapMs(rng);'));
    expect(wait, contains('Duration(milliseconds: ms)'));
    expect(wait, isNot(contains('milliseconds: 40')));
  });

  test('a one-batch send does not take the inter-batch wait', () async {
    debugProbeMultiBatchGaps = true;
    await waitForNextBatchInSend(batchCount: 1, random: Random(1));
    expect(debugMultiBatchGapsMs, isEmpty);
  });

  test('Spendable is the pool a send can use, and every planned batch stays', () async {
    final notes = <Map<String, dynamic>>[
      for (var i = 0; i < 20; i++) _bareNote(i, '0.99'),
    ];
    final input = <String, dynamic>{
      'notes': notes,
      'needNanos': '${she('10')}',
      'tip': 40,
      'confs': 9,
      'allowBare': true,
      'holdNanos': '0',
    };
    final pool = poolSpendableNotes(input);
    final plan = selectSpendNotesWire(input);
    expect(plan['spendableNanos'], pool.freeSum.toString());
    expect(pool.freeSum, greaterThan(BigInt.zero));
    final batches = (plan['batches'] as List).cast<Map>();
    expect(plan['covered'], isTrue);
    expect(batches.length, greaterThan(1));
    var notesInBatches = 0;
    for (final batch in batches) {
      final rows = (batch['notes'] as List);
      expect(rows, isNotEmpty);
      notesInBatches += rows.length;
    }
    expect(notesInBatches, greaterThan(1));
    final shown = spendableFigureText(
      sourceBlocked: false,
      ready: true,
      spendNanos: pool.freeSum,
    );
    expect(shown, endsWith(' SHE'));
    expect(
      spendableFigureText(
        sourceBlocked: false,
        ready: false,
        spendNanos: pool.freeSum,
      ),
      isNot(contains('SHE')),
    );
    final ledgerSrc = File('lib/shear_ledger.dart').readAsStringSync();
    expect(
      ledgerSrc,
      contains(
        'final pool = poolSpendableNotes(_spendPlanInput(restFrame, paymentCode, BigInt.zero));',
      ),
    );
    final owned = ledgerSrc.substring(ledgerSrc.indexOf('BigInt spendableOwnedNanos(String restFrame'));
    expect(owned.substring(0, owned.indexOf('\n  }')), contains('return pool.freeSum;'));
    final mainSrc = File('lib/main.dart').readAsStringSync();
    expect(mainSrc, contains('final spend = ledger.spendableOwnedNanos('));
    expect(mainSrc, contains('_spendableFigureText(spendReady, spend)'));

    debugProbeMultiBatchGaps = true;
    final random = Random(1);
    for (var i = 0; i < batches.length; i++) {
      await waitForNextBatchInSend(batchCount: batches.length, random: random);
    }
    expect(debugMultiBatchGapsMs, hasLength(batches.length));
    final again = selectSpendNotesWire(input);
    expect((again['batches'] as List).length, batches.length);
    expect(again['spendableNanos'], pool.freeSum.toString());
  });
}
