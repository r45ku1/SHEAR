// LAG-6 in place (coordinator condition 7): the GUI's tip follow now runs on
// the UI ledger, so a user action can interleave with it at every await. A
// real send (picked notes, proofs, the post) started while an in-place
// follow waits on its header check: both land, the send's inputs stay out of
// what a send can use, and Spendable is exactly that.
//
// Ledger level, as the GUI calls it ([ShearLedger.followInPlace] and
// [ShearLedger.sendSpendableSum] on one ledger). Short lane, no mining: real
// sealed notes (support/sealed_book.dart) and real checked headers over each
// new body (support/scanned_book.dart BodyChain).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

class _SendPool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => servedFluxset();

  @override
  Future<Map<String, dynamic>> send({
    required String from,
    required String to,
    Map<String, dynamic>? memoCt,
    String? open,
    String? sig,
    String? portalOpen,
    String? kind,
    String? programId,
    String? choice,
    int? currentEpoch,
    int? epochStartMs,
    String? change,
    String? spendPub,
    String? ephPub,
    List<dynamic>? vin,
    List<dynamic>? vout,
    dynamic excess,
    Map<String, dynamic>? admitProof,
    List<Map<String, dynamic>>? admitProofs,
    String? spendTag,
    int? fee,
    int paintedOwedNanos = 0,
    bool legacyPoolSend = false,
    bool publicConsent = false,
    required String nanosWire,
    String? id,
    String? withdrawNonce,
    String? portalId,
    String? payoutPortalId,
    String? lockAuth,
    String? ownerPub,
    String? vaultLockNote,
    String? fs1,
    int? anchor,
  }) async {
    final body = walletSendBody(
      from: from, to: to, memoCt: memoCt, open: open, sig: sig, portalOpen: portalOpen, kind: kind,
      programId: programId, choice: choice, currentEpoch: currentEpoch, epochStartMs: epochStartMs, change: change,
      spendPub: spendPub, ephPub: ephPub, vin: vin, vout: vout, excess: excess, admitProof: admitProof,
      admitProofs: admitProofs, spendTag: spendTag, fee: fee, paintedOwedNanos: paintedOwedNanos, nanosWire: nanosWire,
      id: id, withdrawNonce: withdrawNonce, portalId: portalId, payoutPortalId: payoutPortalId, fs1: fs1, anchor: anchor,
      lockAuth: lockAuth, ownerPub: ownerPub, vaultLockNote: vaultLockNote,
    );
    sends.add(body);
    return {'ok': true, 'tx': {'id': 'tx-${sends.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

String _payee() {
  final payee = createIdentity();
  return (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
}

void main() {
  tearDown(() {
    debugHeaderHashSleepMs = 0;
    debugHeaderHashServiceInTests = false;
  });

  test('LAG-6 in place: a send started while an in-place follow waits on its header check; both land, Spendable is what a send can use', () async {
    final dir = Directory.systemTemp.createTempSync('shear-in-place-send-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final id = createIdentity();
    final Uint8List seed = seedOf(id);
    final pool = _SendPool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const count = 24;
    final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
    for (var i = 0; i < count; i++) {
      final at = 1 + i <= top ? 1 + i : top;
      final note = sealedNoteOn(dest, seed, kUnitsPerShe, height: at)..['bodyProven'] = true;
      ledger.rememberNote(note);
      pool.addLive(note, at);
    }
    ledger.pinTestBook();
    ledger.bindHeaderStore('${dir.path}/verified-headers.json');
    final tip0 = count + ShearLedger.spendableConfirmations;
    ledger.noteLiveHeight(tip0);
    ledger.settleTo(tip0);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final chain = BodyChain(tip: ledger.bookTip);
    pool.bodyChain = chain;
    debugHeaderHashServiceInTests = true;

    // The catch-up the worker does at unlock: the ledger walks its window
    // from the pin and reads the bodies to the tip.
    var h = chain.tip + 1;
    chain.extendTo(h);
    chain.bindClock(ledger);
    ledger.noteLiveHeight(h);
    for (var i = 0; i < 4 && (ledger.bookTip < h || ledger.bodyScanTo < h); i++) {
      await ledger.populateSpendableFromNodeNanos(id.address, paymentCode: id.paymentCode);
    }
    expect(ledger.bookTip, h, reason: ledger.headerSyncError);
    expect(ledger.bodyScanTo, h, reason: ledger.bodyScanError);

    // The next block's header check takes 1.5 s; the send starts inside it.
    debugHeaderHashSleepMs = 1500;
    h += 1;
    chain.extendTo(h);
    chain.bindClock(ledger);
    ledger.noteLiveHeight(h);
    final planner0 = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    final f0 = debugInPlaceFollows;
    var done = false;
    final follow = ledger.followInPlace(restFrame: id.address, paymentCode: id.paymentCode).whenComplete(() => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final sentInFlight = debugInPlaceFollows > f0 && !done;
    final amount = she('2.5');
    final tx = await ledger.sendSpendableSum(
      from: dest,
      to: _payee(),
      nanos: amount,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      spendSeed: seed,
      allowPublicHttp: true,
    );
    final inPlace = await follow;
    final planner = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final used = ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null).length;
    final line = 'sentInFlight=$sentInFlight inPlace=$inPlace tx=${tx.kind}/${tx.units} posts=${pool.sends.length} '
        'bookTip=${ledger.bookTip} scan=${ledger.bodyScanTo} planner $planner0 -> $planner shown=$shown used=$used';
    // ignore: avoid_print
    print('IN_PLACE_SEND $line');
    expect(sentInFlight, isTrue, reason: 'the send started while the in-place follow was out: $line');
    expect(inPlace, isTrue, reason: line);
    expect(debugLastFollowPath, 'inPlace', reason: line);
    expect(ledger.bookTip, h, reason: line);
    expect(ledger.bodyScanTo, h, reason: line);
    expect(pool.sends, hasLength(1), reason: line);
    // R46E-VP-4: the posted send states maxLevy, exactly its fee (an int).
    // Red before the fix, by assertion: the body had no maxLevy.
    expect(pool.sends.single['fee'], isA<int>());
    expect(pool.sends.single['maxLevy'], pool.sends.single['fee'], reason: 'maxLevy is the fee');
    expect(pool.sends.single['maxLevy'], isA<int>());
    expect(used, greaterThan(0), reason: 'the send\'s inputs are spent on the book: $line');
    expect(planner0 - planner, greaterThanOrEqualTo(amount),
        reason: 'what the send used stays out of what a send can use; the follow put none of it back: $line');
    expect(shown, planner, reason: 'Spendable is what a send can use: $line');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
