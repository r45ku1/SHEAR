// LAG-6 stage 2 (hand-off): the UI adopt of a follow does work set by the
// block, not by how many notes the wallet holds. Short lane, no node.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';

/// A UI ledger holding [count] opened notes, adopting its own full export
/// (one follow with nothing new): the adopt keeps every note and matches each
/// to the worker's row with its commit.
Future<int> _adoptMatchSteps(int count) async {
  final id = createIdentity();
  final seed = seedOf(id);
  final ledger = ShearLedger()..bindIdentity(id);
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  for (var i = 0; i < count; i++) {
    ledger.rememberNote(sealedNoteOn(dest, seed, 200000000, height: 1 + i)..['bodyProven'] = true);
  }
  final tip = count + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  final wire = jsonEncode(ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true));
  final before = ledger.notes.length;
  debugAdoptMatchSteps = 0;
  await ledger.adoptCreditFollow(jsonDecode(wire) as Map<String, dynamic>);
  expect(ledger.notes.length, before, reason: 'the adopt keeps every note');
  return debugAdoptMatchSteps;
}

void main() {
  test('LAG-6 hand-off: a bound ledger does not derive its lock portal names again when it registers its names again', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.miningDest(id.address, paymentCode: id.paymentCode);
    debugLockPortalNameDerives = 0;
    final sw = Stopwatch()..start();
    // Each ask registers the wallet's names again (as every bind and every
    // new follow-worker ledger does).
    ledger.miningDest(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print('HANDOFF namesAgain derives=$debugLockPortalNameDerives ms=${sw.elapsedMilliseconds}');
    expect(debugLockPortalNameDerives, 0,
        reason: 'a portal dest20 and id are a pure function of the seed and index already derived');
  });

  test('LAG-6 hand-off: a bound ledger does not derive its mining dest again on a rebind or a later ask', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final first = ledger.miningDest(id.address, paymentCode: id.paymentCode);
    expect(first, isNotNull);
    debugMiningPayDerives = 0;
    final sw = Stopwatch()..start();
    ledger.bindIdentity(id);
    final again = ledger.miningDest(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print('HANDOFF miningDestAgain derives=$debugMiningPayDerives ms=${sw.elapsedMilliseconds}');
    expect(again, first, reason: 'the same mining dest');
    expect(debugMiningPayDerives, 0, reason: 'the dest is a pure function of the payment code and view key this ledger already derived it from');
  });

  test('LAG-6 hand-off: the adopt matches each kept note by one commit lookup, flat from 16 to 1000 notes', () async {
    for (final count in [16, 1000]) {
      final steps = await _adoptMatchSteps(count);
      // ignore: avoid_print
      print('HANDOFF notes=$count adoptMatchSteps=$steps perNote=${(steps / count).toStringAsFixed(2)}');
      expect(steps, lessThanOrEqualTo(count),
          reason: 'one lookup per kept note at $count notes, not a walk of the book per note');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
