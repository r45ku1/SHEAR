// LAG-6 STEP A (owner ruling, 24 Nov 2026): the profile of one follow for one
// new block, split by step, against the number of notes the wallet holds and
// the number of merge records it keeps. Not a suite file (no _test suffix):
//
//   flutter test -j 1 -r expanded test/follow_profile.dart
//
// It asserts nothing about time; it prints one `PROFILE` line per step and
// size. Short lane, no mining: a book of real sealed notes on the test book
// (support/sealed_book.dart) and real checked headers over each new body
// (support/scanned_book.dart BodyChain). Every step is timed through the
// ledger's public entry points, three new blocks each, the median printed.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart' show vaultClaimPlan;
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

int _median(List<int> xs) => (List<int>.from(xs)..sort())[xs.length ~/ 2];

Future<int> _us(Future<void> Function() f) async {
  final sw = Stopwatch()..start();
  await f();
  return sw.elapsedMicroseconds;
}

void _line(int notes, int merges, String step, List<int> us, [String extra = '']) {
  // ignore: avoid_print
  print('PROFILE notes=$notes merges=$merges step=$step ms=${(_median(us) / 1000).toStringAsFixed(2)}$extra');
}

Future<void> _profile(int count, List<int> mergeCounts) async {
  final dir = Directory.systemTemp.createTempSync('shear-profile-');
  // The GUI's sealed wallet file: the follow worker opens it, the UI writes it.
  final walletFile = ShearSession(store: File('${dir.path}/session.json'));
  await walletFile.loadOrCreate();
  await walletFile.setPassword('profile-pass-1');
  final id = walletFile.identity!;
  final seed = seedOf(id);
  final pool = SealedNotePool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
  final setup = Stopwatch()..start();
  for (var i = 0; i < count; i++) {
    final at = 1 + i <= top ? 1 + i : top;
    final note = sealedNoteOn(dest, seed, 200000000, height: at)..['bodyProven'] = true;
    ledger.rememberNote(note);
    pool.addLive(note, at);
  }
  ledger.pinTestBook();
  ledger.bindHeaderStore('${dir.path}/verified-headers.json');
  var tip = count + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  final chain = BodyChain(tip: ledger.bookTip);
  pool.bodyChain = chain;
  // ignore: avoid_print
  print('PROFILE notes=$count setupMs=${setup.elapsedMilliseconds} tip=${ledger.bookTip}');

  var merges = 0;
  for (final want in mergeCounts) {
    if (want > merges) {
      final sw = Stopwatch()..start();
      final made = await ledger.consolidateSpendableNotes(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: seed,
        allowPublicHttp: true,
        publicNode: false,
        maxRounds: want - merges,
      );
      merges += made;
      // ignore: avoid_print
      print('PROFILE notes=$count merges=$merges step=mergeRoundsMade rounds=$made totalMs=${sw.elapsedMilliseconds}');
    }
    final m = ledger.pendingMerges.length;
    final header = <int>[], body = <int>[], whole = <int>[], recheck = <int>[], spend = <int>[], pend = <int>[];
    final planner = <int>[], history = <int>[], export = <int>[], install = <int>[], adopt = <int>[], session = <int>[];
    final repost = <int>[], state = <int>[], serialFollow = <int>[], sideFollow = <int>[];
    final guiPersist = <int>[], guiOpen = <int>[], guiInstall = <int>[];
    var exportBytes = 0, sessionBytes = 0;
    for (var k = 0; k < 3; k++) {
      // One new block: its header, then its body.
      tip += 1;
      chain.extendTo(tip);
      header.add(await _us(() async {
        await ledger.catchUpVerifiedChain(tip, fetch: chain.fetch);
      }));
      body.add(await _us(() async {
        await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: tip);
      }));
      recheck.add(await _us(() async {
        ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
      }));
      spend.add(await _us(() async {
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
      }));
      pend.add(await _us(() async {
        ledger.pendingNanos(id.address, paymentCode: id.paymentCode);
      }));
      planner.add(await _us(() async {
        ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
      }));
      history.add(await _us(() async {
        try {
          await ledger.syncHistory(id.address);
        } catch (_) {}
      }));
      repost.add(await _us(() async {
        await ledger.repostPendingMerges();
      }));
      // The e2e driver's `state` reply, on the driver isolate (its figures
      // and its per-note loops), as wallet/bin/e2e_wallet.dart _state runs.
      state.add(await _us(() async {
        ledger.settlePageHeights();
        vaultClaimPlan(ledger, seed: seed, dest: dest);
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
        ledger.pendingNanos(id.address, paymentCode: id.paymentCode);
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
        ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
        var mature = 0;
        for (final n in ledger.notes) {
          if (ledger.usableNote(n) && (n['kind'] ?? '').toString() != 'lock') mature += 1;
        }
        ledger.vaultLeavesBefore(1 << 40);
        if (mature < 0) throw StateError('unreachable');
      }));
      // The GUI's isolate hand-off: what the worker's result carries, what
      // the worker installs, what the UI ledger adopts.
      late String wire;
      export.add(await _us(() async {
        wire = jsonEncode(ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true));
      }));
      exportBytes = wire.length;
      install.add(await _us(() async {
        newFollowWorkerLedger(pool).installCreditFollow(jsonDecode(wire) as Map<String, dynamic>);
      }));
      adopt.add(await _us(() async {
        await ledger.adoptCreditFollow(jsonDecode(wire) as Map<String, dynamic>);
      }));
      // The wallet file's note list, as the session writes it.
      late String file;
      session.add(await _us(() async {
        file = jsonEncode(ledger.exportNotesForSession());
      }));
      sessionBytes = file.length;
      // The GUI hand-off around each follow (main.dart _followCredits with
      // sessionPath): the UI writes the wallet file (_rememberLedger, then
      // session.persist), the worker opens it (_bookFromSession) and installs
      // that book on a new ledger (creditFollowWorker).
      guiPersist.add(await _us(() async {
        walletFile.rememberedNotes = ledger.exportNotesForSession();
        walletFile.rememberedTxs = [for (final t in ledger.transactions) t.toJson()];
        await walletFile.persist();
      }));
      late Map<String, dynamic> opened;
      guiOpen.add(await _us(() async {
        opened = await bookFromSessionForTest({'sessionPath': walletFile.store.path, 'sessionPassword': walletFile.password});
      }));
      guiInstall.add(await _us(() async {
        newFollowWorkerLedger(pool).installCreditFollow(opened);
      }));
      // One whole follow of one more block, as a non-worker ledger runs it
      // (tip read, headers, bodies, spent tags, history, re-posts).
      tip += 1;
      chain.extendTo(tip);
      whole.add(await _us(() async {
        await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
      }));
      // LAG-6 side-by-side: one new block, header and body in one follow,
      // with the header hash inline (serial) and on the hash isolate.
      for (final side in [false, true]) {
        tip += 1;
        chain.extendTo(tip);
        debugHeaderHashServiceInTests = side;
        ledger.headerHashService = side;
        (side ? sideFollow : serialFollow).add(await _us(() async {
          await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: tip);
        }));
        ledger.headerHashService = false;
        debugHeaderHashServiceInTests = false;
      }
    }
    final at = ' bookTip=${ledger.bookTip} scan=${ledger.bodyScanTo} tip=$tip';
    _line(count, m, 'headerCheck+headerStoreWrite', header);
    _line(count, m, 'bodyFetch+proof+noteScan+apply', body, at);
    _line(count, m, 'spendableRecheck', recheck);
    _line(count, m, 'spendableFigure', spend);
    _line(count, m, 'pendingFigure', pend);
    _line(count, m, 'plannerFigure', planner);
    _line(count, m, 'history', history);
    _line(count, m, 'mergeRepost+settle', repost);
    _line(count, m, 'driverStateReply', state);
    _line(count, m, 'handoffExport+encode', export, ' bytes=$exportBytes');
    _line(count, m, 'handoffWorkerInstall', install);
    _line(count, m, 'handoffUiAdopt', adopt);
    _line(count, m, 'walletFileNotesEncode', session, ' bytes=$sessionBytes');
    _line(count, m, 'guiRememberLedger+persist(argonOpen+argonSeal)', guiPersist);
    _line(count, m, 'guiWorkerSessionOpen(argon)', guiOpen);
    _line(count, m, 'guiWorkerInstall(newLedger+bind+book)', guiInstall);
    _line(count, m, 'wholeFollow(syncCredits)', whole, at);
    _line(count, m, 'followHeader+Body(serial)', serialFollow);
    _line(count, m, 'followHeader+Body(sideBySide)', sideFollow, ' bookTip=${ledger.bookTip} scan=${ledger.bodyScanTo}');
  }
  dir.deleteSync(recursive: true);
}

void main() {
  test('LAG-6 profile: one follow per new block, by step, notes and merge records', () async {
    await _profile(16, [0]);
    await _profile(100, [0]);
    await _profile(400, [0, 10]);
    await _profile(1000, [0, 10, 50]);
  }, timeout: const Timeout(Duration(hours: 3)));
}
