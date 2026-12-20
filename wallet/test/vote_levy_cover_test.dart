import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_reserve.dart';

import 'support/sealed_book.dart';

void main() {
  final levies = <int>{
    0,
    1,
    kLevyFloorUnits - 1,
    kLevyFloorUnits,
    kLevyFloorUnits + 1,
    2047,
    2048,
    2049,
    10000,
    100000,
    kLevyCapNanos - 1,
    kLevyCapNanos,
    kLevyCapNanos + 1,
  };
  for (var shift = 1; shift <= 20; shift++) {
    levies.add(1 << shift);
  }

  test('any levy is covered at equality and refused one nano short', () {
    for (final levy in levies) {
      final need = BigInt.from(levy);
      expect(spendableCoversLevyNanos(need, levy), isTrue, reason: 'equal $levy');
      expect(spendableCoversLevyNanos(need + BigInt.one, levy), isTrue, reason: 'one over $levy');
      if (levy == 0) {
        expect(spendableCoversLevyNanos(BigInt.from(-1), levy), isFalse);
        continue;
      }
      final oneNanoShort = need - BigInt.one;
      expect(spendableCoversLevyNanos(oneNanoShort, levy), isFalse, reason: 'nano $levy');
      expect(spendableCoversLevyNanos(BigInt.zero, levy), isFalse, reason: 'empty $levy');
    }
    expect(spendableCoversLevyNanos(BigInt.one, -1), isFalse);
    expect(spendableCoversLevyNanos(BigInt.one, -100000), isFalse);
    expect(spendableCoversLevyNanos(BigInt.from(-1), kLevyFloorUnits), isFalse);
  });

  test('a second claim while a submit is held does not start another post', () {
    expect(claimSingleSubmit(held: false), isTrue);
    for (var extra = 0; extra < 1000; extra++) {
      expect(claimSingleSubmit(held: true), isFalse, reason: 'extra $extra');
    }
    expect(claimSingleSubmit(held: false), isTrue);
  });

  test('the vote screen and the vote command share the levy cover', () async {
    final voteL = estimateSendLevyUnits(inputs: 1, outputs: 1);
    final need = BigInt.from(voteL);
    // Spendable is real sealed notes mined deep enough, never a backup or
    // remembered figure (Gate 3, 25 Oct). A note is whole protocol units, so
    // the boundary is one unit: a note one unit short of the vote levy is
    // refused by the command, a note of exactly the levy covers it. The
    // unit boundary is spendableCoversLevyNanos itself, in the first test.
    final id = createIdentity();
    final seed = seedOf(id);
    final dest = vaultDest(id.address, viewKey: id.viewKey)!;
    final reserve = ShearReserve();
    reserve.portal(dest).staked = kPiSheNanos;
    ShearLedger bookOf(int units) {
      final ledger = ShearLedger()..bindIdentity(id);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(sealedNoteOn(home, seed, units, height: 1));
      // anchor-ready depth (admit_v3 readyHeight; C-013): a note at 1 or 2 is in an anchor from inclusion 17.
      ledger.noteLiveHeight(16);
      ledger.settleTo(16);
      ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        BigInt.from(units),
      );
      return ledger;
    }

    final short = await castPlannedLeafVotes(
      ledger: bookOf(voteL - 1),
      reserve: reserve,
      planDir: '',
      restFrame: id.address,
      paymentCode: id.paymentCode,
      dest: dest,
      choice: kVoteHold,
      local: true,
    );
    expect(short.enacted, isFalse);
    expect(short.remark, contains('Not enough Continuum spendable for vote tx fee'));

    // Current law: a book that covers the levy and has no census fails closed
    // as not_voter. It does not fall through to a portal vote.
    final exact = await castPlannedLeafVotes(
      ledger: bookOf(voteL),
      reserve: reserve,
      planDir: '',
      restFrame: id.address,
      paymentCode: id.paymentCode,
      dest: dest,
      choice: kVoteHold,
      local: true,
    );
    expect(exact.remark, isNot(contains('Not enough Continuum spendable for vote tx fee')));
    expect(exact.remark, 'You’re not eligible to vote from this portal this epoch');
    expect(need, BigInt.from(voteL));

    final reserveSrc = File('lib/shear_reserve.dart').readAsStringSync();
    final commandStart = reserveSrc.indexOf('Future<ReserveVoteResult> castPlannedLeafVotes');
    final commandEnd = reserveSrc.indexOf('class ReserveVoteTower');
    final command = reserveSrc.substring(commandStart, commandEnd);
    expect(command, contains('spendableCoversLevyNanos('));
    // The one-output vote quote, no memo slot, at the mempool depth: the
    // command and the vote screen (main.dart) quote it the same way.
    expect(command, contains('estimateSendLevyUnits(inputs: 1, outputs: 1, memo: false, depth: voteDepth)'));
    expect(File('lib/main.dart').readAsStringSync(),
        contains('var voteL = estimateSendLevyUnits(inputs: 1, outputs: 1, memo: false, depth: depth);'));
    expect(command.contains('+ 1e-12 < needShe'), isFalse);
    expect(command, isNot(contains('needShe')));
    expect(command, isNot(contains('kUnitsPerShe')));
    expect(command.contains("contains('insufficient')"), isFalse);

    final main = File('lib/main.dart').readAsStringSync();
    final voteStart = main.indexOf('Future<void> _reserveVote(');
    final voteEnd = main.indexOf('List<Widget> _reservePane(');
    final vote = main.substring(voteStart, voteEnd);
    expect(vote, contains('spendableCoversLevyNanos('));
    expect(vote.contains('< voteL / kUnitsPerShe'), isFalse);
    expect(vote, isNot(contains('kUnitsPerShe')));
    expect(vote, isNot(contains('double')));
    expect(vote, contains('claimSingleSubmit(held: _reserveVoteBusy)'));
    expect(main, contains('claimSingleSubmit(held: _flowSending)'));
  });
}
