// LAG-6 micro-benchmark: what opening one own note costs. Not a suite file:
//
//   flutter test -j 1 -r expanded test/note_open_bench.dart
//
// It prints BENCH lines and asserts nothing about time: whether ristretto is
// native (libsodium) or the Dart big-integer field, the time of one
// value-proof check (verifyValueUnits), how many checks one opened coinbase
// note costs through the ledger's own scan, and the whole scan time per note
// (so the part that is not the value check is visible).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote, nativeVerifyRanges;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

void main() {
  test('bench: one value-proof check, and one own note opened by the scan', () async {
    // ignore: avoid_print
    print('BENCH ristrettoNative=${ristrettoNativeLoaded()}');
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);

    Map<String, dynamic> pot(int v) {
      var p = nativeSealNote(v, dest20: hash20FromAddress(dest)!, kind: 'pot');
      p = attachAdmitPub(p, admitBase: pointFrom(admitBaseBytes(seed)));
      return p;
    }

    // One value-proof check, alone.
    final one = pot(123456789);
    final commit = one['commit'] as Uint8List;
    final proof = one['valueProof'] as Map;
    final v = BigInt.from(123456789);
    expect(verifyValueUnits(commit, v, proof), isTrue);
    final sw = Stopwatch()..start();
    const n = 50;
    for (var i = 0; i < n; i++) {
      verifyValueUnits(commit, v, proof);
    }
    // ignore: avoid_print
    print('BENCH verifyValueUnits perCallMs=${(sw.elapsedMicroseconds / n / 1000).toStringAsFixed(3)} calls=$n');
    final wrong = BigInt.from(123456788);
    sw.reset();
    for (var i = 0; i < n; i++) {
      verifyValueUnits(commit, wrong, proof);
    }
    // ignore: avoid_print
    print('BENCH verifyValueUnits(wrong value) perCallMs=${(sw.elapsedMicroseconds / n / 1000).toStringAsFixed(3)}');

    // One range-proof check (the native BP+ verify), alone.
    final range = one['rangeProof'];
    if (range is Uint8List) {
      final ok = nativeVerifyRanges([commit], [range]);
      sw.reset();
      const m = 10;
      for (var i = 0; i < m; i++) {
        nativeVerifyRanges([commit], [range]);
      }
      // ignore: avoid_print
      print('BENCH nativeVerifyRanges ok=$ok perProofMs=${(sw.elapsedMicroseconds / m / 1000).toStringAsFixed(2)} proofBytes=${range.length}');
      // Four in one call: is the cost per proof, or per call?
      sw.reset();
      nativeVerifyRanges([commit, commit, commit, commit], [range, range, range, range]);
      // ignore: avoid_print
      print('BENCH nativeVerifyRanges four-in-one-call ms=${(sw.elapsedMicroseconds / 1000).toStringAsFixed(2)}');
    } else {
      // ignore: avoid_print
      print('BENCH no rangeProof bytes on the sealed note: ${range.runtimeType}');
    }
    // The point and hash steps the scan runs per output.
    void bench(String name, int reps, void Function() f) {
      f();
      final t = Stopwatch()..start();
      for (var i = 0; i < reps; i++) {
        f();
      }
      // ignore: avoid_print
      print('BENCH step=$name perCallMs=${(t.elapsedMicroseconds / reps / 1000).toStringAsFixed(3)}');
    }

    final nc = one['noteCommit'] as Uint8List;
    final admit = one['admitPub'] as Uint8List;
    final x = admitScalarFromSeed(seed, {'kind': 'pot', 'noteCommit': nc, 'commit': commit});
    final d20 = hash20FromAddress(dest)!;
    bench('admitScalarFromSeed', 20, () => admitScalarFromSeed(seed, {'kind': 'pot', 'noteCommit': nc, 'commit': commit}));
    bench('pointBytes(admitPub(x)) [the scan form]', 20, () => pointBytes(admitPub(x)));
    bench('mulGBytes(scalarBytes(x)) [bytes only]', 20, () => mulGBytes(scalarBytes(x)));
    bench('pointFrom(bytes) [decode]', 20, () => pointFrom(admit));
    final el = pointFrom(admit);
    bench('pointBytes(element) [encode]', 20, () => pointBytes(el));
    bench('canonicalNonIdentity', 20, () => canonicalNonIdentity(admit));
    bench('noteIsFs1Leaf', 20, () => noteIsFs1Leaf(admit, commit));
    bench('noteCommitOfDest20', 20, () => noteCommitOfDest20(d20));
    bench('hash20FromAddress', 20, () => hash20FromAddress(dest));
    // ignore: avoid_print
    print('BENCH identical mulGBytes==pointBytes(admitPub) ${noteBytesEq(mulGBytes(scalarBytes(x)), pointBytes(admitPub(x)))}');
    // One own coinbase note opened by the ledger's scan of a proven body.
    ledger.pinTestBook();
    var tip = ledger.bookTip;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    final chain = BodyChain(tip: tip);
    pool.bodyChain = chain;
    debugVerifyValueTiming = true;
    addTearDown(() {
      debugVerifyValueTiming = false;
      debugFollowStepSink = null;
    });
    final steps = <String, int>{};
    debugFollowStepSink = (step, micros, more) {
      steps[step] = (steps[step] ?? 0) + micros;
      if (step == 'noteOpen') {
        // ignore: avoid_print
        print('BENCH noteOpen ms=${(micros / 1000).toStringAsFixed(1)} $more');
      }
    };
    for (final notesInBlock in [1, 2, 4]) {
      tip += 1;
      chain.addRow(tip, {
        'coinbase': true,
        'vout': [for (var j = 0; j < notesInBlock; j++) compactSealedVout(pot(1000000 + tip * 10 + j))..remove('address')],
      });
      steps.clear();
      final calls0 = debugVerifyValueCalls;
      final us0 = debugVerifyValueMicros;
      final before = ledger.notes.length;
      final t = Stopwatch()..start();
      await ledger.catchUpVerifiedChain(tip, fetch: chain.fetch);
      final headerMs = t.elapsedMicroseconds / 1000;
      t.reset();
      await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: tip);
      final scanMs = t.elapsedMicroseconds / 1000;
      final opened = ledger.notes.length - before;
      expect(opened, notesInBlock, reason: ledger.bodyScanError);
      // ignore: avoid_print
      print('BENCH block notes=$notesInBlock headerMs=${headerMs.toStringAsFixed(1)} scanMs=${scanMs.toStringAsFixed(1)} '
          'perNoteMs=${(scanMs / notesInBlock).toStringAsFixed(1)} valueChecks=${debugVerifyValueCalls - calls0} '
          'valueCheckMs=${((debugVerifyValueMicros - us0) / 1000).toStringAsFixed(1)} '
          'steps=${{for (final e in steps.entries) e.key: (e.value / 1000).toStringAsFixed(1)}}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
