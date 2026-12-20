import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart'
    show consolidateOutcome, flowPhaseLabel, spendableFigureText;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show kPoolFeeDest;

import 'support/she.dart';

/// Skeptic list for the shared inter-batch gap. Each point is killed here,
/// on the shipped helper, not by a reimplementation of the draw.
///
/// 1. 0 is still legal, or the draw is still uniform on 0..79.
/// 2. One shared draw is reused across batches.
/// 3. The waits are a fixed step.
/// 4. The gap is a per-wallet fingerprint.
/// 5. Only one call site was updated.
/// 6. The wait is skipped when batchCount >= 2, or a count below 2 waits.
/// 7. Spendable moved.
/// 8. The new bound is still a short cluster (a trivial step such as 81,
///    an 80 ms window shifted upward, or a pad that still fits inside one
///    target block).
///
/// A [Random] that returns 0 makes the old `nextInt(80)` gap 0. That failure
/// does not depend on a sample that happened to avoid 0. The largest legal
/// draw has to sit well above 80 ms, and the width of the support has to be
/// well above the old 80 ms window.

class _Draw implements Random {
  _Draw(this._pick);

  final int Function(int max) _pick;

  @override
  int nextInt(int max) => _pick(max);

  @override
  double nextDouble() => 0;

  @override
  bool nextBool() => false;
}

int _gapFrom(int draw, void Function(int max) onBound) {
  return multiBatchGapMs(_Draw((max) {
    onBound(max);
    return draw;
  }));
}

Map<String, dynamic> _bareNote(int i, BigInt units) => {
      'address': kPoolFeeDest,
      'nanos': units.toString(),
      'height': 1,
      'locked': false,
      'spent': false,
    };

void main() {
  tearDown(resetMultiBatchGapProbe);

  test('zero is illegal and the pad is not the old 0..79 ms draw', () {
    int? bound;
    final low = _gapFrom(0, (max) => bound = max);
    // Re-draw the top once the bound is known, so the largest legal nextInt
    // return is max-1 for whatever bound the helper asked.
    final top = _gapFrom(bound! - 1, (max) => bound = max);
    expect(
      low,
      greaterThan(79),
      reason: 'zero draw produced $low with nextInt bound $bound; '
          'old nextInt(80) is the 0..79 pad',
    );
    expect(
      low,
      greaterThanOrEqualTo(kTargetBlockIntervalMs),
      reason: 'zero draw produced $low with nextInt bound $bound; '
          'short of one target block',
    );
    expect(bound, greaterThanOrEqualTo(kTargetBlockIntervalMs));
    expect(low + bound!, greaterThanOrEqualTo(kTargetBlockIntervalMs * 2));
    expect(top, greaterThanOrEqualTo(kTargetBlockIntervalMs));
  });

  test('each wait draws again and the gaps are not a fixed step', () async {
    debugProbeMultiBatchGaps = true;
    const draws = <int>[0, 1, 2, 4, 9];
    var n = 0;
    final random = _Draw((max) {
      final draw = draws[n];
      n += 1;
      expect(draw, lessThan(max));
      return draw;
    });
    for (var i = 0; i < draws.length; i++) {
      await waitForNextBatchInSend(batchCount: 2, random: random);
    }
    final gaps = List<int>.from(debugMultiBatchGapsMs);
    expect(gaps, hasLength(draws.length));
    expect(n, draws.length);
    expect(gaps.toSet().length, draws.length);
    for (var i = 1; i < gaps.length; i++) {
      expect(gaps[i] - gaps[i - 1], draws[i] - draws[i - 1]);
    }
    expect(gaps.first, greaterThanOrEqualTo(kTargetBlockIntervalMs));
    final zeros = <int>[
      for (var i = 0; i < 4; i++) multiBatchGapMs(_Draw((max) => 0)),
    ];
    expect(zeros.toSet().length, 1);
    expect(zeros.first, gaps.first);
  });

  test('the same draw is the same gap for every wallet', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    final start = src.indexOf('int multiBatchGapMs');
    final end = src.indexOf('debugMultiBatchRandom');
    expect(start, greaterThan(0));
    expect(end, greaterThan(start));
    final body = src.substring(start, end);
    expect(body, isNot(contains('spendSeed')));
    expect(body, isNot(contains('address')));
    expect(body, isNot(contains('paymentCode')));
    final a = multiBatchGapMs(_Draw((max) => 5));
    final b = multiBatchGapMs(_Draw((max) => 5));
    expect(a, b);
    expect(a, greaterThanOrEqualTo(kTargetBlockIntervalMs));
  });

  test('batchCount below 2 does not wait and 2 or more waits once per call',
      () async {
    debugProbeMultiBatchGaps = true;
    var calls = 0;
    final random = _Draw((max) {
      calls += 1;
      return 0;
    });
    await waitForNextBatchInSend(batchCount: 0, random: random);
    await waitForNextBatchInSend(batchCount: 1, random: random);
    expect(debugMultiBatchGapsMs, isEmpty);
    expect(calls, 0);
    await waitForNextBatchInSend(batchCount: 2, random: random);
    await waitForNextBatchInSend(batchCount: 6, random: random);
    expect(debugMultiBatchGapsMs, hasLength(2));
    expect(calls, 2);
    expect(
      debugMultiBatchGapsMs.every((ms) => ms >= kTargetBlockIntervalMs),
      isTrue,
    );
  });

  test('both call sites use the shared wait and production delays by that draw',
      () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    const sendCall =
        'await waitForNextBatchInSend(batchCount: batches.length, batchesSent: sentTxs, progress: progress);';
    const consolidateCall =
        "await waitForNextBatchInSend(batchCount: 2, batchesSent: rounds, progress: progress, phase: 'merge-wait');";
    expect(src, contains(sendCall));
    expect(src, contains(consolidateCall));
    expect('waitForNextBatchInSend('.allMatches(src), hasLength(3));
    final sendAt = src.indexOf(sendCall);
    final forAt = src.lastIndexOf('for (var i = 0; i < batches.length; i++)', sendAt);
    expect(forAt, greaterThanOrEqualTo(0));
    expect(sendAt - forAt, inInclusiveRange(1, 4000));
    // The gap runs before a later batch only: N batches, N-1 gaps.
    final window = src.substring(forAt, sendAt + sendCall.length);
    expect(window, contains('if (i > 0) {'));
    final tail = src.substring(sendAt, src.indexOf('return last!;', sendAt));
    expect(tail, contains('sentTxs += 1'));
    final waitAt = src.indexOf('Future<void> waitForNextBatchInSend');
    expect(waitAt, greaterThan(0));
    final wait = src.substring(waitAt, src.indexOf('class ShearLedger'));
    // W13: a test-only override; production draws the gap.
    expect(wait, contains('final ms = debugMultiBatchGapMsOverride ?? multiBatchGapMs(rng);'));
    expect(wait, contains('Duration(milliseconds: ms)'));
    expect(wait, contains("Platform.environment['FLUTTER_TEST'] == 'true'"));
    expect(wait, isNot(contains('milliseconds: 40')));
    expect(wait.indexOf('multiBatchGapMs(rng)'),
        lessThan(wait.indexOf('Duration(milliseconds: ms)')));
  });

  test('Spendable is the pool a send can use, and every planned batch stays',
      () async {
    final notes = <Map<String, dynamic>>[
      for (var i = 0; i < 20; i++) _bareNote(i, she('0.99')),
    ];
    final input = <String, dynamic>{
      'notes': notes,
      'needNanos': she('10').toString(),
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
    expect(ledgerSrc, contains('BigInt spendableOwnedNanos(String restFrame, {String? paymentCode}) {'));
    expect(ledgerSrc, contains('_ownedFigureNanos = pool.freeSum;'));
    final mainSrc = File('lib/main.dart').readAsStringSync();
    expect(mainSrc, contains('final spend = ledger.spendableOwnedNanos('));
    expect(mainSrc, contains('_spendableFigureText(spendReady, spend)'));

    debugProbeMultiBatchGaps = true;
    final random = Random(1);
    for (var i = 0; i < batches.length; i++) {
      await waitForNextBatchInSend(batchCount: batches.length, random: random);
    }
    expect(debugMultiBatchGapsMs, hasLength(batches.length));
    expect(
      debugMultiBatchGapsMs.every((ms) => ms >= kTargetBlockIntervalMs),
      isTrue,
      reason: 'gap short of one target block: $debugMultiBatchGapsMs',
    );
    final again = selectSpendNotesWire(input);
    expect((again['batches'] as List).length, batches.length);
    expect(again['spendableNanos'], pool.freeSum.toString());
  });

  test('the gap reports a wait phase naming batch k of n and its length',
      () async {
    final p = SendProgress()..bump(phase: 'broadcast', done: 1, total: 1);
    String? phase;
    int? done, total, waitMs, gapMs;
    debugOnMultiBatchGap = (got, ms) async {
      phase = p.phase;
      done = p.done;
      total = p.total;
      waitMs = p.waitMs;
      gapMs = ms;
    };
    await waitForNextBatchInSend(
      batchCount: 3,
      batchesSent: 1,
      progress: p,
      random: _Draw((max) => 7),
    );
    expect(phase, 'wait', reason: 'the gap still shows phase $phase');
    expect(done, 1, reason: 'batches sent');
    expect(total, 3, reason: 'batches in this send');
    expect(waitMs, gapMs, reason: 'the wait the label names is the drawn gap');
    expect(flowPhaseLabel(p), isNot('Broadcasting…'));
  });

  test('the wait labels name the batches and the time left, in plain words', () {
    final send = SendProgress()
      ..bump(phase: 'wait', done: 1, total: 3)
      ..waitMs = 120000;
    expect(flowPhaseLabel(send), 'Sent batch 1 of 3. Next batch in about 2 min…');
    final longer = SendProgress()
      ..bump(phase: 'wait', done: 2, total: 3)
      ..waitMs = kMultiBatchGapExclusiveMs - 1;
    expect(flowPhaseLabel(longer), 'Sent batch 2 of 3. Next batch in about 3 min…');
    final merge = SendProgress()
      ..bump(phase: 'merge-wait', done: 1, total: 2)
      ..waitMs = kMultiBatchGapFloorMs;
    expect(flowPhaseLabel(merge), 'Merged round 1. Next round in about 2 min…');
    for (final p in [send, longer, merge]) {
      final shown = flowPhaseLabel(p);
      expect(shown, isNot(contains('Broadcasting')));
      expect(shown, isNot(contains('Building proof')));
    }
  });

  test('cancel during the gap ends the wait within one second', () async {
    debugMultiBatchGapRealWait = true;
    final p = SendProgress();
    final sw = Stopwatch();
    debugOnMultiBatchGap = (got, ms) async {
      expect(ms, greaterThanOrEqualTo(kMultiBatchGapFloorMs));
      Future<void>.delayed(const Duration(milliseconds: 200), () {
        sw.start();
        p.cancel();
      });
    };
    Object? err;
    final wait = waitForNextBatchInSend(
      batchCount: 2,
      batchesSent: 1,
      progress: p,
      random: _Draw((max) => 0),
    ).then<Object?>((_) => 'waited', onError: (Object e) => err = e);
    final first = await Future.any<Object?>([
      wait,
      Future<Object?>.delayed(const Duration(seconds: 2), () => 'still waiting'),
    ]);
    expect(first, isNot('still waiting'),
        reason: 'the gap ran on after Cancel (gap at least $kMultiBatchGapFloorMs ms)');
    expect(sw.elapsedMilliseconds, lessThan(1000));
    expect('$err', contains('send_cancelled'));
  });

  test('Consolidate now names a busy gate or an empty merge, never a success',
      () {
    final busy = consolidateOutcome(rounds: 0, busy: true);
    expect(busy.text, isNot('Consolidated'));
    expect(busy.ok, isFalse);
    expect(busy.text, 'The wallet is already merging or splitting coins. Try again when it ends.');
    final none = consolidateOutcome(rounds: 0, busy: false);
    expect(none.text, isNot('Consolidated'));
    expect(none.ok, isFalse);
    expect(none.text, 'Nothing to merge.');
    // U7: a run that left out a note another spend holds says so.
    final held = consolidateOutcome(rounds: 0, busy: false, held: true);
    expect(held.ok, isFalse);
    expect(held.text, 'A note is held by another spend in progress. Try again when it ends.');
    final merged = consolidateOutcome(rounds: 2, busy: false);
    expect(merged.text, 'Consolidated');
    expect(merged.ok, isTrue);
    final mainSrc = File('lib/main.dart').readAsStringSync();
    expect(mainSrc, contains('final busy = ledger.mergeBusy;'));
    expect(mainSrc, contains('final rounds = await ledger.consolidateSpendableNotes('));
    expect(mainSrc, contains('consolidateOutcome(rounds: rounds, busy: busy, held: ledger.mergeSkippedHeld)'));
    expect(mainSrc, isNot(contains("_flowSendAdvisory = 'Consolidated';")));
  });
}
