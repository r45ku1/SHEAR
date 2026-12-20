// G21 restore wiring (R148 and R162 only).
//
// R148: restore keeps both answers on the device; an unknown birth starts
// the body scan at the chain start.
// R162 cases are added with those rows. No checkpoint fingerprint and no
// admit-set range.
//
// Loopback only. No node is started and nothing is mined or hashed.
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_light_sync.dart';

void main() {
  test('R148: an unknown birth starts the body scan at the chain start and keeps both answers locally', () {
    final ledger = ShearLedger()
      ..beginRestore(const RestoreAnswers(birthHeight: null, hasMined: true), random: Random(1));
    expect(ledger.restoreScanStart, kChainStartHeight);
    expect(ledger.bodyScanTo + 1, kChainStartHeight);
    expect(ledger.restoreAnswers, isNotNull);
    expect(ledger.restoreAnswers!.birthHeight, isNull);
    expect(ledger.restoreAnswers!.hasMined, isTrue, reason: 'the mined answer is stored on the device and does not start a search');
    final off = ShearLedger()
      ..beginRestore(const RestoreAnswers(birthHeight: null, hasMined: false), random: Random(1));
    expect(off.restoreScanStart, ledger.restoreScanStart);
    expect(off.bodyScanTo, ledger.bodyScanTo);
  });


  test('R162: a known birth puts the first body request below the birth height', () {
    for (var seed = 0; seed < 50; seed++) {
      final ledger = ShearLedger()
        ..beginRestore(const RestoreAnswers(birthHeight: 5000, hasMined: false), random: Random(seed));
      final first = ledger.bodyScanTo + 1;
      expect(first, ledger.restoreScanStart);
      expect(first, greaterThanOrEqualTo(kChainStartHeight));
      expect(first, lessThan(5000));
    }
  });

  test('R162: the start is drawn once; a resumed restore keeps it', () {
    const answers = RestoreAnswers(birthHeight: 400000, hasMined: false);
    final ledger = ShearLedger()..beginRestore(answers, random: Random(3));
    final start = ledger.restoreScanStart;
    ledger.beginRestore(answers, random: Random(4));
    expect(ledger.restoreScanStart, start, reason: 'a second call does not draw a new start');
    final resumed = ShearLedger()..resumeRestore(answers, scanStart: start);
    expect(resumed.restoreScanStart, start);
    expect(resumed.bodyScanTo + 1, start, reason: 'a resume never re-draws (intersection leak)');
  });

  test('R162: a different birth height draws a new start below the new birth', () {
    final ledger = ShearLedger()
      ..beginRestore(const RestoreAnswers(birthHeight: 400000, hasMined: false), random: Random(3));
    ledger.beginRestore(const RestoreAnswers(birthHeight: 900, hasMined: false), random: Random(5));
    expect(ledger.restoreScanStart, lessThan(900), reason: 'the user corrected the birth height');
    expect(ledger.restoreAnswers!.birthHeight, 900);
  });

  test('R162: heights below the start are not counted as scanned, in what the wallet saves', () {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..beginRestore(const RestoreAnswers(birthHeight: 5000, hasMined: false), random: Random(9));
    final start = ledger.restoreScanStart;
    expect(ledger.scanCoversFrom, start,
        reason: 'a birth height set too high must not make the wallet claim it looked below the start');
    // The follow state is what the session and the credit worker keep.
    final saved = jsonDecode(jsonEncode(ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)))
        as Map<String, dynamic>;
    expect(saved['scanCoversFrom'], start, reason: 'the saved state carries where the scan began');
    expect(saved['restoreScanStart'], start, reason: 'a resume reads the start back, never re-draws it');
  });

  test('WH-G21-2: a birth above the verified tip does not report Spendable ready', () {
    final ledger = ShearLedger()..settleTo(40);
    ledger.beginRestore(
      const RestoreAnswers(birthHeight: 500, hasMined: false),
      random: _HighestDraw(),
    );
    ledger.markSpendableReadForTest();
    // The start is drawn as asked. Before a scan boundary the figure is not
    // ready: the cursor at that start has read no block. A sealed height no
    // node answered places nothing (C-857).
    expect(ledger.spendableFigureReady(''), isFalse);
    expect(ledger.scanCoversFrom, 499);
    expect(ledger.placeRestoreAgainstLiveTip(), isFalse);
    expect(ledger.scanCoversFrom, 499);
    // The scan boundary: the node answers 40 and the book has reached it.
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 40), isTrue);
    expect(ledger.spendableFigureReady(''), isFalse);
    expect(ledger.scanCoversFrom, kChainStartHeight);
    expect(ledger.bodyScanTo, lessThan(ledger.bookTip));
    expect(ledger.coverageNotice, contains('above the verified tip'));
    expect(ledger.bodyScanError, isEmpty, reason: 'coverage is not a failed read');
  });

  test('WH-G21-2: a coverage start above 1 is named while the scan is short of the tip', () {
    final ledger = ShearLedger()..settleTo(400);
    ledger.beginRestore(
      const RestoreAnswers(birthHeight: 200, hasMined: false),
      random: _HighestDraw(),
    );
    expect(ledger.scanCoversFrom, greaterThan(1));
    expect(ledger.scanCoversFrom, lessThanOrEqualTo(ledger.bookTip));
    expect(ledger.coverageNotice, contains('${ledger.scanCoversFrom}'));
    expect(ledger.coverageStartNotice, ledger.coverageNotice);
    expect(ledger.bodyScanError, isEmpty, reason: 'coverage is not a failed read');
  });

  test('WH-G21-2: a birth entered before the tip arrives still scans from 1', () {
    final ledger = ShearLedger()
      ..beginRestore(
        const RestoreAnswers(birthHeight: 500, hasMined: false),
        random: _HighestDraw(),
      );
    ledger.settleTo(40);
    ledger.markSpendableReadForTest();
    expect(ledger.spendableFigureReady(''), isFalse);
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 40), isTrue);
    expect(ledger.spendableFigureReady(''), isFalse);
    expect(ledger.scanCoversFrom, kChainStartHeight);
    expect(ledger.coverageNotice, contains('above the verified tip'));
    expect(ledger.bodyScanError, isEmpty, reason: 'coverage is not a failed read');
  });

  // C-856 item 2: a restore is placed against the live tip, at a scan
  // boundary, never against a book tip the header walk has not finished.
  test('C-856: a birth above a partial book tip keeps its drawn start through header sync', () {
    // The book tip is 40 (the pin, a saved tip or a walk in progress). No
    // node has answered and nothing is sealed.
    final ledger = ShearLedger()..noteNodeCheckedTip(40);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _HighestDraw());
    expect(ledger.restoreScanStart, 499);
    expect(ledger.scanCoversFrom, 499, reason: 'a valid birth above a partial tip is not thrown away');
    // Every read of the gate leaves the restore where it is.
    ledger.markSpendableReadForTest();
    expect(ledger.spendableFigureReady(''), isFalse, reason: 'no block of this book was read');
    expect(ledger.chainRereadActive, isFalse);
    expect(ledger.restoreScanStart, 499);
    expect(ledger.bodyScanTo, 498);
    // The tip moving on does not place it either.
    ledger.noteNodeCheckedTip(60);
    expect(ledger.restoreScanStart, 499);
    // A scan boundary while the walk is short of the node's tip (600).
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 600), isFalse);
    expect(ledger.restoreScanStart, 499);
    expect(ledger.coverageNotice, 'scan coverage starts at 499');
    // The walk reaches the live tip: the birth is below it and stays.
    ledger.noteNodeCheckedTip(600);
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 600), isFalse);
    expect(ledger.restoreScanStart, 499);
    expect(ledger.scanCoversFrom, 499);
    expect(ledger.provenFrom, 499);
    expect(ledger.bodyScanTo, 498);
  });

  test('C-856: a birth above the live tip goes to height 1 only once the walk has reached that tip', () {
    final ledger = ShearLedger()..noteNodeCheckedTip(40);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _HighestDraw());
    // The node's tip is 300 and the walk is at 40: not decided yet.
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 300), isFalse);
    expect(ledger.restoreScanStart, 499);
    // The walk reaches 300. The birth is above the chain: scan from 1.
    ledger.noteNodeCheckedTip(300);
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 300), isTrue);
    expect(ledger.restoreScanStart, kChainStartHeight);
    expect(ledger.scanCoversFrom, kChainStartHeight);
    expect(ledger.provenFrom, kChainStartHeight);
    expect(ledger.bodyScanTo, 0);
    expect(ledger.coverageNotice, kBirthAboveTipNotice);
    // A second boundary moves nothing.
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 300), isFalse);
    expect(ledger.bodyScanTo, 0);
  });

  test('C-856: a start below the tip with a birth above it is pulled back at the boundary', () {
    final ledger = ShearLedger()..noteNodeCheckedTip(300);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: Random(1));
    final drawn = ledger.restoreScanStart;
    ledger.resumeRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), scanStart: 120);
    expect(drawn, lessThan(500));
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 300), isTrue);
    expect(ledger.scanCoversFrom, kChainStartHeight);
  });

  test('C-856: a worker scan the UI ledger adopts is a scan boundary, against the tip the node answered', () async {
    final id = createIdentity();
    // The worker holds the start, never the answers.
    final worker = ShearLedger()
      ..bindIdentity(id)
      ..followWorker = true
      ..noteNodeCheckedTip(300)
      ..resumeRestore(const RestoreAnswers(birthHeight: null, hasMined: false), scanStart: 120);
    final follow = jsonDecode(jsonEncode(worker.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)))
        as Map<String, dynamic>;
    expect(follow.containsKey('hostTip'), isFalse, reason: 'no node answered this follow');
    final ui = ShearLedger()
      ..bindIdentity(id)
      ..resumeRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), scanStart: 120);
    await ui.adoptCreditFollow(follow);
    expect(ui.bookTip, 300);
    expect(ui.scanCoversFrom, 120, reason: 'a tip no node answered places nothing');
    await ui.adoptCreditFollow({...follow, 'hostTip': 300});
    expect(ui.scanCoversFrom, kChainStartHeight, reason: 'the birth is above the tip the node answered');
    expect(ui.coverageNotice, kBirthAboveTipNotice);
  });

  // C-856 item 3: no draw is made for a birth above the tip.
  test('a birth above the book tip draws nothing and starts at the chain start', () {
    expect(lightScanStart(birthHeight: 500, random: _NoDraw(), bookTip: 40), kChainStartHeight);
    expect(lightScanStart(birthHeight: 4294967296, random: _NoDraw(), bookTip: 40), kChainStartHeight);
    // No tip known: the draw is made as before.
    expect(() => lightScanStart(birthHeight: 500, random: _NoDraw(), bookTip: 0), throwsStateError);
    expect(() => lightScanStart(birthHeight: 500, random: _NoDraw()), throwsStateError);
    // A birth at or below the tip is drawn.
    expect(() => lightScanStart(birthHeight: 40, random: _NoDraw(), bookTip: 40), throwsStateError);
    expect(lightScanStart(birthHeight: 40, random: Random(2), bookTip: 40), lessThan(40));
  });

  test('C-856: the largest birth height is 2^32', () {
    expect(kMaxBirthHeight, 4294967296);
  });

  // C-856 item 1: the coverage notice is its own line, never a saved scan error.
  test('a healthy birth-height restore names its coverage start and saves no scan error', () {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..settleTo(400);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 200, hasMined: false), random: _HighestDraw());
    expect(ledger.scanCoversFrom, 199);
    expect(ledger.coverageNotice, 'scan coverage starts at 199');
    expect(ledger.bodyScanError, isEmpty, reason: 'coverage is not a failed read');
    final saved = jsonDecode(jsonEncode(ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)))
        as Map<String, dynamic>;
    expect(saved.containsKey('bodyScanError'), isFalse, reason: 'no stale error string rides with a healthy restore');
    expect(saved['scanCoversFrom'], 199);
  });

  test('a full re-read clears the coverage notice', () async {
    final ledger = ShearLedger()..settleTo(400);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 200, hasMined: false), random: _HighestDraw());
    expect(ledger.coverageNotice, isNotEmpty);
    await ledger.dropChainFiguresForReread();
    expect(ledger.coverageNotice, isEmpty);
    expect(ledger.bodyScanError, isEmpty);
    expect(ledger.scanCoversFrom, kChainStartHeight);
  });

  test('a wallet that never restored has no coverage notice', () {
    final ledger = ShearLedger()..settleTo(400);
    expect(ledger.coverageNotice, isEmpty);
    expect(ledger.bodyScanError, isEmpty);
  });
}

class _HighestDraw implements Random {
  @override
  int nextInt(int max) => max <= 1 ? 0 : max - 1;

  @override
  double nextDouble() => 0;

  @override
  bool nextBool() => false;

}

/// A generator that must not be asked.
class _NoDraw implements Random {
  @override
  int nextInt(int max) => throw StateError('a draw was made');

  @override
  double nextDouble() => throw StateError('a draw was made');

  @override
  bool nextBool() => throw StateError('a draw was made');
}
