// A lock is funded from at most kFs1InputMax notes. When Spendable covers
// the pi leaf and its levy, and the largest eight usable notes cover it too,
// the lock must post: the pick takes the largest free slices first, not the
// first eight rows of the book. (The real-path run that showed it:
// node/tests/real_path/money_scenarios.js, "a pi lock is posted and mined",
// refused with "insufficient" on a book of many small payouts.)
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show kLevyCapNanos;
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

typedef _Book = ({ShearLedger ledger, ShearIdentity id, Uint8List seed, SealedNotePool pool, String dest});

/// A book of real sealed notes, in this order, all spendable at the tip.
_Book _book(List<int> nanosEach) {
  final id = createIdentity();
  final seed = seedOf(id);
  final pool = SealedNotePool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  final count = nanosEach.length;
  final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
  expect(top, greaterThanOrEqualTo(1), reason: 'a book of at least one quantum');
  for (var i = 0; i < count; i++) {
    final at = 1 + i <= top ? 1 + i : top;
    final note = sealedNoteOn(dest, seed, nanosEach[i], height: at);
    ledger.rememberNote(note);
    pool.addLive(note, at);
  }
  final tip = count + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (ledger: ledger, id: id, seed: seed, pool: pool, dest: dest);
}

Future<Object?> _lock(_Book b) async {
  try {
    return await b.ledger.send(
      from: b.dest,
      to: b.dest,
      nanos: BigInt.from(kPiSheNanos),
      kind: 'lock',
      restFrame: b.id.address,
      paymentCode: b.id.paymentCode,
      spendSeed: b.seed,
      allowPublicHttp: true,
      lockEpoch: 0,
    );
  } catch (e) {
    return e;
  }
}

void main() {
  test('a lock picks the largest usable notes: small rows first on the book do not refuse it', () async {
    // Eight notes of 0.1 SHE lead the book; eight of 1 SHE follow. Spendable
    // is 8.8 SHE. The first eight rows hold 0.8 SHE, short of the pi leaf;
    // the largest eight hold 8 SHE.
    const small = kUnitsPerShe ~/ 10;
    final b = _book([for (var i = 0; i < 8; i++) small, for (var i = 0; i < 8; i++) kUnitsPerShe]);
    final spendable = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(spendable, BigInt.from(8 * small + 8 * kUnitsPerShe));
    expect(spendable > BigInt.from(kPiSheNanos + kUnitsPerShe), isTrue, reason: 'Spendable covers the leaf with room for the levy');
    final got = await _lock(b);
    expect(got, isA<ShearTx>(), reason: 'the lock posts from the largest notes: $got');
    final inputs = b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null).toList();
    expect(inputs.length, lessThanOrEqualTo(kFs1InputMax));
    expect(inputs, isNotEmpty);
    for (final n in inputs) {
      expect(noteNanosExact(n), BigInt.from(kUnitsPerShe), reason: 'a large note funds the lock, not a small one');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('a lock the largest eight notes cannot cover is refused, whatever Spendable says', () async {
    // Forty notes of 0.1 SHE: Spendable is 4 SHE, but no eight notes hold the leaf.
    const small = kUnitsPerShe ~/ 10;
    final b = _book([for (var i = 0; i < 40; i++) small]);
    final got = await _lock(b);
    expect(got, isA<StateError>(), reason: 'eight inputs cannot fund the leaf: $got');
    expect((got as StateError).message, 'insufficient', reason: 'the refusal names the shortfall, not a failed build');
    expect(b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null), isEmpty, reason: 'nothing is held after the refusal');
  }, timeout: const Timeout(Duration(minutes: 20)));

  // The cap is exactly kFs1InputMax: a lock that needs all eight posts with
  // eight, and one that would need a ninth is refused as a shortfall.
  test('a lock that needs exactly eight notes posts with eight inputs', () async {
    expect(kFs1InputMax, 8);
    // Eight notes that cover the leaf and the levy cap only together, behind
    // eight much smaller rows. Seven of them fall short.
    final each = (_lockNeed + kFs1InputMax - 1) ~/ kFs1InputMax;
    const small = kUnitsPerShe ~/ 1000;
    expect(each * (kFs1InputMax - 1) < _lockNeed, isTrue, reason: 'seven notes cannot fund the lock');
    expect(each * (kFs1InputMax - 1) + small * kFs1InputMax < _lockNeed, isTrue,
        reason: 'seven large notes and every small one cannot fund the lock');
    final b = _book([for (var i = 0; i < kFs1InputMax; i++) small, for (var i = 0; i < kFs1InputMax; i++) each]);
    final got = await _lock(b);
    expect(got, isA<ShearTx>(), reason: 'eight inputs fund the lock: $got');
    final inputs = b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null).toList();
    expect(inputs, hasLength(kFs1InputMax), reason: 'the lock posts with exactly eight inputs');
    for (final n in inputs) {
      expect(noteNanosExact(n), BigInt.from(each), reason: 'the eight larger notes fund the lock');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('a lock that would need a ninth note is refused as insufficient', () async {
    // Nine equal notes cover the leaf and the levy cap only together.
    const count = kFs1InputMax + 1;
    final each = (_lockNeed + count - 1) ~/ count;
    expect(each * count >= _lockNeed, isTrue, reason: 'nine notes would cover the lock');
    expect(each * kFs1InputMax < _lockNeed, isTrue, reason: 'eight notes do not');
    final b = _book([for (var i = 0; i < count; i++) each]);
    final spendable = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(spendable, BigInt.from(each * count), reason: 'Spendable holds all nine');
    final got = await _lock(b);
    expect(got, isA<StateError>(), reason: 'a lock never takes a ninth input: $got');
    expect((got as StateError).message, 'insufficient');
    expect(b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null), isEmpty, reason: 'nothing is held after the refusal');
    expect(b.pool.posts, isEmpty, reason: 'nothing was posted');
  }, timeout: const Timeout(Duration(minutes: 20)));
}

/// What the lock pick must hold in free notes: the pi leaf, the levy cap and one nano.
const int _lockNeed = kPiSheNanos + kLevyCapNanos + 1;
