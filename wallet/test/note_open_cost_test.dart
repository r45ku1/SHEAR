// LAG-6: what opening one own note costs the follow. Measured on the pool
// (wallet/test/note_open_bench.dart, 24 Nov): about 225 ms per coinbase note,
// of which the value proof is 1 ms and the native range proof 9 ms. The rest
// was point decode and encode in Dart big-integer code (8 ms each way):
// the admit-key match built an Element and encoded it (17 ms, against 0.07 ms
// for the same bytes from the native multiply), and the FS-1 leaf predicate
// (42 ms) ran again at every hand of the note from scan to book.
//
// The saving changes no result: the same bytes are compared, and the leaf
// predicate is the same function, remembered per (admitPub, commit).
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

void main() {
  test('the admit key as bytes from the native multiply is the encoded Element, for every scalar tried', () {
    final rng = Random(7);
    for (var i = 0; i < 64; i++) {
      final seed = Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
      final nc = Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
      final c = Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
      for (final kind in const ['pot', 'send', 'pool-fee', 'coinbase', 'hash']) {
        final x = admitScalarFromSeed(seed, {'kind': kind, 'noteCommit': nc, 'commit': c});
        expect(admitPubBytes(x), pointBytes(admitPub(x)), reason: '$i $kind');
      }
    }
  });

  test('the remembered FS-1 leaf predicate answers as the predicate itself, for valid and invalid inputs', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final dest = (ShearLedger()..bindIdentity(id)).homeDest(id.address, paymentCode: id.paymentCode);
    final cases = <(Uint8List?, Uint8List?)>[
      (null, null),
      (Uint8List(32), Uint8List(32)), // the identity
      (Uint8List(31), Uint8List(32)),
      (Uint8List.fromList(List<int>.filled(32, 0xff)), Uint8List.fromList(List<int>.filled(32, 0xff))), // not canonical
    ];
    for (var i = 0; i < 6; i++) {
      var pot = nativeSealNote(1000 + i, dest20: hash20FromAddress(dest)!, kind: 'pot');
      pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
      final a = pot['admitPub'] as Uint8List;
      final c = pot['commit'] as Uint8List;
      cases.add((a, c));
      cases.add((a, Uint8List(32)));
      cases.add((Uint8List(32), c));
      cases.add((c, a));
    }
    for (final (a, c) in cases) {
      final want = noteIsFs1LeafUncached(a, c);
      expect(noteIsFs1Leaf(a, c), want);
      expect(noteIsFs1Leaf(a, c), want, reason: 'the remembered answer');
    }
  });

  test('LAG-6: a block of own notes is opened with one leaf evaluation per note, every note verified at its value', () async {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ledger.pinTestBook();
    var tip = ledger.bookTip;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    final chain = BodyChain(tip: tip);
    pool.bodyChain = chain;
    final values = <int>[100000001, 100000002, 100000003, 100000004];
    tip += 1;
    chain.addRow(tip, {
      'coinbase': true,
      'vout': [
        for (final v in values)
          compactSealedVout(attachAdmitPub(
            nativeSealNote(v, dest20: hash20FromAddress(dest)!, kind: 'pot'),
            admitBase: pointFrom(admitBaseBytes(seed)),
          ))
            ..remove('address'),
      ],
    });
    await ledger.catchUpVerifiedChain(tip, fetch: chain.fetch);
    final evals = debugFs1LeafEvals;
    final codecs = debugPointCodecs;
    final sw = Stopwatch()..start();
    await ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: tip);
    final ms = sw.elapsedMilliseconds;
    final opened = [for (final n in ledger.notes) if (n['height'] == tip) n];
    // Identical results: every note opened, verified, at its exact value.
    expect(opened, hasLength(values.length), reason: ledger.bodyScanError);
    expect([for (final n in opened) noteNanosExact(n)!.toInt()]..sort(), values);
    for (final n in opened) {
      expect(n['verified'], isTrue);
      expect(n['bodyProven'], isTrue);
    }
    final leafEvals = debugFs1LeafEvals - evals;
    final pointCodecs = debugPointCodecs - codecs;
    // ignore: avoid_print
    print('NOTE_OPEN notes=${values.length} ms=$ms perNoteMs=${(ms / values.length).toStringAsFixed(1)} leafEvals=$leafEvals pointCodecs=$pointCodecs');
    expect(leafEvals, values.length, reason: 'the leaf predicate is evaluated once per note, not at every hand of it');
    // Per note: the leaf predicate (admitPub and commit encoded back, Hp
    // decoded: three) and the blind unwrap (rEph decoded, the shared point
    // through the native multiply and encoded: four). Seven; the admit-key
    // match and every later hand of the note add none.
    expect(pointCodecs, lessThanOrEqualTo(7 * values.length), reason: 'no Element decode or encode beyond the leaf predicate and the blind unwrap: $pointCodecs');
    // noteOpen (owner target, 25 Nov): with libsodium loaded (every pack
    // that bundles it, and the pool) an own note opens with no Dart
    // big-integer point work at all: the leaf predicate and the blind
    // unwrap take their bytes from the native library.
    if (ristrettoNativeLoaded()) {
      expect(pointCodecs, 0, reason: 'no Dart point decode or encode while opening own notes: $pointCodecs');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
