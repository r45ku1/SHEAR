// LAG-6 STEP A, second part: the per-block steps the first profile
// (follow_profile.dart) cannot see with empty blocks.
//
//   SHEAR_FLOW_OFF_UI=1 flutter test -j 1 -r expanded test/follow_profile_own.dart
//
// (1) A block that pays the wallet (two coinbase notes, as a mining wallet's
//     block does): the body scan with its own notes to open, against the
//     notes already held.
// (2) One background merge round with the prove off the caller isolate (the
//     GUI's and the e2e driver's configuration): how long the caller isolate
//     is held (selection, the FS-1 note set and tree, the post) against the
//     notes held, and the round's whole time.
// Not a suite file; it asserts nothing about time.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

Future<void> _own(int count) async {
  final dir = Directory.systemTemp.createTempSync('shear-profile-own-');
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
  // As every client that keeps a cursor: the checked-header store is bound
  // (follow_profile.dart does the same). Without it the cursor sat more than
  // 64 headers above the checked window at 100 and 400 notes, a state no
  // client reaches (LAG B, fe52c32).
  ledger.bindHeaderStore('${dir.path}/verified-headers.json');
  var tip = count + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  final chain = BodyChain(tip: ledger.bookTip);
  pool.bodyChain = chain;
  // The bound store rewinds the cursor to the checked headers: one read
  // brings headers and bodies to the tip first, as a client login does (a
  // bare header walk ahead of any body read ran past the kept window).
  await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: chain.tip);
  var aheadOpens = 0;

  final header = <int>[], body = <int>[], whole = <int>[], serial = <int>[], side = <int>[];
  for (var k = 0; k < 3; k++) {
    for (final target in [body, whole, serial, side]) {
      tip += 1;
      final vout = <Map<String, dynamic>>[];
      for (var j = 0; j < 2; j++) {
        var pot = nativeSealNote(100000000 + k * 10 + j, dest20: hash20FromAddress(dest)!, kind: 'pot');
        pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
        vout.add(compactSealedVout(pot)..remove('address'));
      }
      chain.addRow(tip, {'coinbase': true, 'vout': vout});
      final before = ledger.notes.length;
      final sw = Stopwatch()..start();
      if (identical(target, body)) {
        await ledger.catchUpVerifiedChain(tip, fetch: chain.fetch);
        header.add(sw.elapsedMicroseconds);
        sw.reset();
        await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: tip);
      } else if (identical(target, serial) || identical(target, side)) {
        // LAG-6 side-by-side: header and body in one follow, the header
        // hash inline (serial) or on the hash isolate beside the body.
        final on = identical(target, side);
        debugHeaderHashServiceInTests = on;
        ledger.headerHashService = on;
        sw.reset();
        final opensBefore = ledger.debugBodyAheadOpens;
        await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: tip);
        aheadOpens += ledger.debugBodyAheadOpens - opensBefore;
        ledger.headerHashService = false;
        debugHeaderHashServiceInTests = false;
      } else {
        await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
      }
      target.add(sw.elapsedMicroseconds);
      if (ledger.notes.length != before + 2 || ledger.bodyScanTo != tip) {
        throw StateError('the block at $tip did not open its two notes: ${ledger.notes.length - before} scan ${ledger.bodyScanTo} ${ledger.bodyScanError}');
      }
    }
  }
  String med(List<int> xs) => ((List<int>.from(xs)..sort())[xs.length ~/ 2] / 1000).toStringAsFixed(2);
  // ignore: avoid_print
  print('PROFILE notes=$count merges=0 step=headerCheck ms=${med(header)}');
  // ignore: avoid_print
  print('PROFILE notes=$count merges=0 step=bodyScanWith2OwnNotes ms=${med(body)}');
  // ignore: avoid_print
  print('PROFILE notes=$count merges=0 step=wholeFollowWith2OwnNotes(syncCredits) ms=${med(whole)}');
  // ignore: avoid_print
  print('PROFILE notes=$count merges=0 step=followHeader+BodyWith2OwnNotes(serial) ms=${med(serial)}');
  // ignore: avoid_print
  print('PROFILE notes=$count merges=0 step=followHeader+BodyWith2OwnNotes(sideBySide) ms=${med(side)} aheadOpens=$aheadOpens');

  // One background merge round, the prove off this isolate.
  ledger.autoConsolidate = true;
  var maxGapMs = 0;
  var last = DateTime.now();
  final ticker = Timer.periodic(const Duration(milliseconds: 10), (_) {
    final now = DateTime.now();
    final gap = now.difference(last).inMilliseconds;
    if (gap > maxGapMs) maxGapMs = gap;
    last = now;
  });
  final sw = Stopwatch()..start();
  ledger.startPayoutConsolidate(id.address, paymentCode: id.paymentCode);
  final startMs = sw.elapsedMilliseconds;
  final rounds = await ledger.finishPayoutConsolidate();
  final ms = sw.elapsedMilliseconds;
  await Future<void>.delayed(const Duration(milliseconds: 40));
  ticker.cancel();
  // ignore: avoid_print
  print('PROFILE notes=$count merges=$rounds step=mergeRound startCallMs=$startMs callerHeldMaxMs=$maxGapMs roundMs=$ms');
  dir.deleteSync(recursive: true);
}

void main() {
  test('LAG-6 profile: a block with own notes, and a merge round, against notes held', () async {
    await _own(16);
    await _own(100);
    await _own(400);
    await _own(1000);
  }, timeout: const Timeout(Duration(hours: 2)));
}
