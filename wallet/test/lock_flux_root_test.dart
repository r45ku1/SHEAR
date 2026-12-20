// r46b WH46b-4: a lock proves its inputs over the node's note set. When the
// leaves the wallet holds do not give the root the anchor row names (a node
// fault, a paging fault), the lock must refuse with the note-set copy and
// post nothing, as a send does (fluxset_pages_test). Only the send path had
// a test: dropping `'fluxJroot': anchor.jroot` from the lock's seal spec in
// _sendSealedLock left every test green, and such a lock was proved over a
// set that is not the anchor's and posted.
//
// Passes at the code before round 46b; kills that mutant. Runs the lock seal
// (FS-1 prover, range proofs): pool host.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

/// The live set, with an anchor root no set of these leaves gives.
class _WrongRootPool extends SealedNotePool {
  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async {
    final page = servedFluxset();
    return {
      ...page,
      'anchors': [
        for (final row in page['anchors'] as List) {...Map<String, dynamic>.from(row as Map), 'jroot': '11' * 32},
      ],
    };
  }
}

void main() {
  test('a lock over leaves whose root is not the anchor\'s refuses with the note-set copy and posts nothing', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = _WrongRootPool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // Eight notes of 1 SHE: they cover the pi leaf and its levy.
    const count = 8;
    final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
    for (var i = 0; i < count; i++) {
      final at = 1 + i <= top ? 1 + i : top;
      final note = sealedNoteOn(dest, seed, kUnitsPerShe, height: at);
      ledger.rememberNote(note);
      pool.addLive(note, at);
    }
    final tip = count + ShearLedger.spendableConfirmations;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    expect(ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode) > BigInt.from(kPiSheNanos), isTrue,
        reason: 'setup: Spendable covers the leaf');
    Object? got;
    try {
      got = await ledger.send(
        from: dest,
        to: dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: Uint8List.fromList(seed),
        allowPublicHttp: true,
        lockEpoch: 0,
      );
    } catch (e) {
      got = e;
    }
    expect(got, isA<StateError>().having((e) => e.message, 'message', kErrNoteSetMissing),
        reason: 'a lock was proved over leaves whose root is not the anchor\'s: $got');
    expect(pool.posts, isEmpty, reason: 'the lock was posted');
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('a lock whose leaves give the anchor root is posted', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const count = 8;
    final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
    for (var i = 0; i < count; i++) {
      final at = 1 + i <= top ? 1 + i : top;
      final note = sealedNoteOn(dest, seed, kUnitsPerShe, height: at);
      ledger.rememberNote(note);
      pool.addLive(note, at);
    }
    final tip = count + ShearLedger.spendableConfirmations;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    Object? got;
    try {
      got = await ledger.send(
        from: dest,
        to: dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: Uint8List.fromList(seed),
        allowPublicHttp: true,
        lockEpoch: 0,
      );
    } catch (e) {
      got = e;
    }
    expect(got, isNot(isA<StateError>()), reason: 'a lock over the anchor root was refused: $got');
    expect(pool.posts, isNotEmpty, reason: 'the lock seal was not given the anchor root, so nothing was posted');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
