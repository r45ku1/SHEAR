// R01c test 7: ownership by key is exact (D5).
//
// scanSealedVouts decides which outputs of a block are this wallet's. With
// only the seed (no record of a one-time dest) it must still find an output
// keyed to this wallet, must never take another wallet's output, and must
// never count an output that carries this wallet's label under another key.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';

/// The output as a block row holds it: no label, no seed, no opened amount
/// and no clear blind (the wallet unwraps it from rEph and rCt with its base).
Map<String, dynamic> _chainRow(Map<String, dynamic> note) => Map<String, dynamic>.from(note)
  ..remove('address')
  ..remove('dest')
  ..remove('spendSeed')
  ..remove('verified')
  ..remove('nanos')
  ..remove('amount')
  ..remove('r');

List<Map> _scan(ShearIdentity id, String home, Uint8List seed, List<Map<String, dynamic>> rows) {
  final found = scanSealedVouts({
    'vouts': rows,
    'dest': home,
    'dests': [home],
    'spendSeed': seed,
  });
  return (found['notes'] as List).cast<Map>();
}

void main() {
  final id = createIdentity();
  final seed = seedOf(id);
  final ledger = ShearLedger()..bindIdentity(id);
  final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  final oneTime = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);

  final other = createIdentity();
  final otherSeed = seedOf(other);
  final otherLedger = ShearLedger()..bindIdentity(other);
  final otherHome = otherLedger.homeDest(other.address, paymentCode: other.paymentCode);
  final otherOneTime = otherLedger.allocateReceiveDest(other.address, paymentCode: other.paymentCode);

  test('the fixtures are two wallets, each with a home dest and a one-time dest', () {
    expect({home, oneTime, otherHome, otherOneTime}, hasLength(4));
    final row = _chainRow(sealedNoteOn(home, seed, 1));
    expect(row['rEph'], isNotNull, reason: 'the row carries the wrapped blind');
    expect(row['rCt'], isNotNull, reason: 'the row carries the wrapped blind');
    expect(row.containsKey('r'), isFalse);
  });

  test('an output on the home dest is found (label and key agree)', () {
    final notes = _scan(id, home, seed, [_chainRow(sealedNoteOn(home, seed, 700))]);
    expect(notes, hasLength(1));
    expect(noteNanosExact(notes.single), BigInt.from(700));
  });

  test('an output on a one-time dest is found from the seed alone', () {
    final row = _chainRow(sealedNoteOn(oneTime, seed, 900));
    final notes = _scan(id, home, seed, [row]);
    expect(notes, hasLength(1), reason: 'the key is ours; no record of the dest is needed');
    // A note found by key is kept under the home label, the one Spendable
    // and the send planner read.
    expect(notes.single['dest'], home);
    expect(notes.single['address'], home);
    expect(hexOfCommit(notes.single['commit']), hexOfCommit(row['commit']));
  });

  test("another wallet's outputs are never taken", () {
    final notes = _scan(id, home, seed, [
      _chainRow(sealedNoteOn(otherHome, otherSeed, 800)),
      _chainRow(sealedNoteOn(otherOneTime, otherSeed, 801)),
    ]);
    expect(notes, isEmpty);
  });

  test('our label under another key is not counted', () {
    // Anyone can pay a public dest; the label alone proves nothing. A row
    // that names our dest and is keyed to someone else cannot be spent by us.
    final notes = _scan(id, home, seed, [
      _chainRow(sealedNoteOn(home, otherSeed, 500)),
      _chainRow(sealedNoteOn(oneTime, otherSeed, 501)),
    ]);
    expect(notes, isEmpty);
  });

  test('one block with all four kinds of row yields exactly our two', () {
    final mineHome = _chainRow(sealedNoteOn(home, seed, 1));
    final mineOnce = _chainRow(sealedNoteOn(oneTime, seed, 2));
    final notes = _scan(id, home, seed, [
      _chainRow(sealedNoteOn(otherHome, otherSeed, 3)),
      mineHome,
      _chainRow(sealedNoteOn(home, otherSeed, 4)),
      mineOnce,
    ]);
    expect({for (final n in notes) hexOfCommit(n['commit'])}, {
      hexOfCommit(mineHome['commit']),
      hexOfCommit(mineOnce['commit']),
    });
  });
}

String hexOfCommit(Object? c) =>
    (c as List<int>).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
