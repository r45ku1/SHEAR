// Round 17 lanes (owner card 29 Nov: close the SHE class): the exact-unit
// paths the round adds, at a size where a double gets the text wrong.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf_cli.dart' show ctfTranscript;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart' show kPiSheNanos;

import 'support/she.dart';

/// 70000 SHE and 200 units: a size where a double cannot name the units.
final _big = BigInt.from(70000) * BigInt.from(kUnitsPerShe) + BigInt.from(200);

void main() {
  test('a sum of rows is the sum of their units, never a sum of doubles', () {
    ShearTx row(BigInt? rowUnits) =>
        ShearTx(id: 'r', from: '', to: 'd', units: rowUnits, kind: 'receive');
    var sum = BigInt.zero;
    var doubles = 0.0;
    for (var i = 0; i < 100; i++) {
      sum += row(she('0.1')).units!;
      doubles += 0.1;
    }
    expect(sum, BigInt.from(10) * BigInt.from(kUnitsPerShe));
    expect(formatSheNanos(sum), '10');
    expect(doubles == 10.0, isFalse, reason: 'the sum is one a double gets wrong');
    expect(row(_big).units, _big, reason: 'a row with its units adds them');
    expect(sheTextOrUnknown(row(_big).units), '70000.00000000200');
    expect(row(null).units, isNull, reason: 'a row with no units has no figure');
    expect(sheTextOrUnknown(row(null).units), kSheUnknown);
    expect(row(BigInt.parse('10000000000000000')).units, BigInt.parse('10000000000000000'));
    expect(parseSheDecimalToNanos('1.000000007'), '100000000700');
  });

  test('the Unconfirmed sum adds each incoming row by its units', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ledger.mergeChainTx(ShearTx(
      id: 'in-big',
      from: 'someone',
      to: dest,
      units: _big,
      kind: 'receive',
      height: 5,
      confirmed: true,
    ));
    final units = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode);
    expect(units, _big, reason: 'the incoming row was not summed by its units');
    expect(formatSheNanos(units), '70000.00000000200');
  });

  test('the lock refusal names the exact units it has', () {
    final text = lockFundingShortfall(LockFundingPlan(
      sources: const [],
      from: null,
      consolidate: false,
      haveNanos: _big,
      needNanos: _big + BigInt.one,
    ));
    expect(text, contains('have 70000.00000000200 SHE'));
    final plain = lockFundingShortfall(LockFundingPlan(
        sources: const [], from: null, consolidate: false, haveNanos: she('1'), needNanos: BigInt.from(kPiSheNanos)));
    expect(plain, contains('have 1 SHE'), reason: 'a whole figure shows no decimals');
    expect(plain, contains('need 3.14159265358 SHE'));
  });

  test('a partial send names the exact units sent and asked', () {
    expect(partialSendRemark(sentNanos: _big, askedNanos: _big * BigInt.two),
        equals('sent 70000.00000000200 SHE of 140000.00000000400 SHE - check Activity before you send again'));
    expect(partialSendRemark(sentNanos: she('1.5'), askedNanos: she('3')), equals('sent 1.50000000000 SHE of 3 SHE - check Activity before you send again'));
    expect(partialSendRemark(sentNanos: null, askedNanos: she('3')), startsWith('sent $kSheUnknown SHE of 3 SHE - '));
  });

  test('the Shearview transcript Spendable line is cut from its units', () {
    final id = createIdentity();
    final tx = ShearTx(id: 't', from: '', to: id.address, units: she('1'), kind: 'receive', height: 3);
    final text = ctfTranscript(identity: id, tx: tx, spendableAfterNanos: _big);
    expect(text, contains('spendable   70000.00000000200 SHE  (Continuum)'));
    expect(ctfTranscript(identity: id, tx: tx, spendableAfterNanos: null), contains('spendable   syncing'));
  });

  test('the transcript of a block with unknown units names no hash credit, never 0', () {
    final id = createIdentity();
    ShearTx block({BigInt? units, BigInt? hashUnits}) =>
        ShearTx(id: 'b', from: 'coinbase', to: id.address, units: units, hashUnits: hashUnits, kind: 'blockfound', height: 3);
    String line(ShearTx tx) => ctfTranscript(identity: id, tx: tx, spendableAfterNanos: _big)
        .split('\n')
        .singleWhere((l) => l.startsWith('hash credit '));
    expect(line(block()), 'hash credit $kSheUnknown SHE', reason: 'an unknown block showed a hash credit of 0');
    expect(line(block(units: she('1'))), 'hash credit 0 SHE', reason: 'a known block with no hash part has none');
    expect(line(block(units: she('1.00000004'), hashUnits: BigInt.from(4000))), 'hash credit 0.00000004000 SHE');
    expect(line(block(hashUnits: BigInt.from(4000))), 'hash credit 0.00000004000 SHE');
  });

  test('the GUI and Reserve lock refusals pass the units of the figure they read', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(gui.contains('final painted = ledger.spendableOwnedNanos('), isTrue);
    expect(gui.contains('haveNanos: painted,'), isTrue);
    final reserve = File('lib/shear_reserve.dart').readAsStringSync();
    expect(reserve.contains('final painted = ledger.spendableOwnedNanos(restFrame, paymentCode: paymentCode);'), isTrue);
    expect(reserve.contains('haveNanos: painted,'), isTrue);
    final ctf = File('lib/shear_ctf_cli.dart').readAsStringSync();
    expect(
        ctf.contains(
            'final after = ready ? ledger.spendableOwnedNanos(identity.address, paymentCode: identity.paymentCode) : null;'),
        isTrue);
    expect(ctf.contains('spendableAfterNanos: after,'), isTrue);
  });
}
