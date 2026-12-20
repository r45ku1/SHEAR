// LAG-6 merge start (owner rulings 24-25 Nov: the wallet's own work is
// milliseconds and flat; nothing holds the UI isolate past one 16 ms frame).
// A GUI merge round (the Merge button, ShearLedger.consolidateSpendableNotes)
// starts on the UI isolate. Up to the seal hop that isolate must not do work
// that grows with the book or with the number of inputs:
// - the held part of the inputs comes from one spend plan, not one plan per
//   input (each plan walks the whole book);
// - the change dest's silent pay (x25519 and point arithmetic in Dart) is
//   derived on another isolate for every round, as a background round does;
// - the steps the calling isolate runs before the seal hop (pool selection,
//   fee quote, the pre-seal build) stay under 16 ms at 100 and 400 notes.
// The seal and the prove themselves go to other isolates in production
// (SHEAR_FLOW_OFF_UI); under flutter test they run on the caller after the
// measured steps, so they are not part of these numbers.
//
// Ledger level, as the GUI calls it. Short lane, no mining: real sealed notes
// (support/sealed_book.dart).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

/// Takes a send's body as a node would and answers with its tx.
class _SendPool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];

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

const double _sliceMs = 16;

void main() {
  tearDown(() => debugFollowStepSink = null);

  for (final count in const [100, 400]) {
    test('LAG-6 merge start: one held plan, the change dest off the caller, under $_sliceMs ms before the seal at $count notes', () async {
      final dir = Directory.systemTemp.createTempSync('shear-merge-start-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final id = createIdentity();
      final Uint8List seed = seedOf(id);
      final pool = SealedNotePool();
      final ledger = ShearLedger(pool: pool)..bindIdentity(id);
      pool.follow = ledger;
      ledger.spendSeed = seed;
      ledger.autoConsolidate = false;
      final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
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
      // The genesis a spend is checked against, as after the wallet's first
      // send (flutter test hashes a header on the caller; production does not).
      await ledger.spendGenesisForSigning();

      final steps = <String, double>{};
      debugFollowStepSink = (s, us, more) => steps[s] = (steps[s] ?? 0) + us / 1000;
      final plans0 = debugHeldPlanBuilds;
      final dests0 = debugAllocateChangeDestCalls;
      final rounds = await ledger.consolidateSpendableNotes(
        restFrame: id.address, paymentCode: id.paymentCode, spendSeed: seed, allowPublicHttp: true, publicNode: false, maxRounds: 1);
      debugFollowStepSink = null;
      final plans = debugHeldPlanBuilds - plans0;
      final dests = debugAllocateChangeDestCalls - dests0;
      final inputs = (ledger.pendingMerges.first['inputCommits'] as List).length;
      final caller = (steps['merge.selectPool'] ?? 0) + (steps['merge.feeQuote'] ?? 0) + (steps['merge.preSeal'] ?? 0);
      final line = 'notes=$count rounds=$rounds inputs=$inputs heldPlans=$plans callerChangeDests=$dests '
          'callerMs=${caller.toStringAsFixed(1)} '
          '${[for (final e in steps.entries) if (e.key.startsWith('merge.')) '${e.key}=${e.value.toStringAsFixed(1)}'].join(' ')}';
      // ignore: avoid_print
      print('MERGE_START $line');
      expect(rounds, 1, reason: line);
      expect(inputs, greaterThan(2), reason: 'a round of several inputs: $line');
      expect(steps.containsKey('merge.preSeal'), isTrue, reason: line);
      expect(plans, 1, reason: 'the held part of every input from one spend plan: $line');
      expect(dests, 0, reason: 'the change dest is derived off the calling isolate: $line');
      expect(caller, lessThan(_sliceMs), reason: 'the calling isolate before the seal hop: $line');
    }, timeout: const Timeout(Duration(minutes: 20)));
  }

  // The held part read from that one plan still protects held inputs: a
  // restored stake snapshot holds pi across free notes (as in
  // x1_reserve_snapshot_hold_test Z13). A max local send (the GUI's
  // sendSpendableSum(local: true), the held batch) over them must return the
  // held part whole as change: without it the pay takes pi less the fee.
  test('LAG-6 merge start: the held part from the one plan keeps a held batch\'s hold as change', () async {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = _SendPool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    final stake = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    final frees = [for (var i = 0; i < 3; i++) sealedNoteOn(from, seed, 2 * kUnitsPerShe, height: height)];
    for (final n in [...frees, stake]) {
      ledger.rememberNote(n);
      pool.addLive(n, height);
    }
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    ShearReserve().installRemembered(ledger, {'dest': vault, 'staked': 2 * kPiSheNanos, 'idle': 0, 'joined': true});
    final shown = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    expect(shown, BigInt.from(6 * kUnitsPerShe) - BigInt.from(kPiSheNanos), reason: 'control: the hold is off the figure');
    final plans0 = debugHeldPlanBuilds;
    final payee = createIdentity();
    final to = (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
    await ledger.sendSpendableSum(
      from: from,
      to: to,
      nanos: shown,
      local: true,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      spendSeed: seed,
      allowPublicHttp: true,
    );
    final inputs = ledger.notes.where((n) => n['spent'] == true && n['kind'] != 'lock').length;
    final line = 'inputs=$inputs shown=$shown pay=$debugLastPayNanos fee=$debugLastFeeNanos change=$debugLastChangeNanos '
        'heldPlans=${debugHeldPlanBuilds - plans0} posts=${pool.sends.length}';
    // ignore: avoid_print
    print('MERGE_START_HELD $line');
    expect(inputs, greaterThanOrEqualTo(2), reason: 'a batch of held notes: $line');
    expect(debugLastChangeNanos, isNotNull, reason: line);
    var left = BigInt.zero;
    for (final n in ledger.notes) {
      if (n['spent'] == true || n['kind'] == 'lock') continue;
      left += BigInt.parse('${n['nanos']}');
    }
    final covered = left + debugLastChangeNanos!;
    expect(covered, greaterThanOrEqualTo(BigInt.from(kPiSheNanos)),
        reason: 'the hold stays covered: unspent held notes $left + change ${debugLastChangeNanos!}: $line');
    expect(debugLastPayNanos! + debugLastFeeNanos! + debugLastChangeNanos!, BigInt.from(inputs * 2 * kUnitsPerShe), reason: line);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
