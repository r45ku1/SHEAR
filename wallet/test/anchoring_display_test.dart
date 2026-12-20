// Anchoring on the Continuum (owner card, 6 Dec 2026; wallet display only).
//
// A coin is Spendable once a send can prove it: 9 confirmations on an
// anchor, and anchors are every 8 blocks (crypto/admit_v3.js readyHeight), so
// 9 to 16 blocks. The pending row dropped at 9 confirmations while the coin
// stayed on the Unconfirmed line for up to 7 more blocks, so for those blocks
// nothing on screen said why (owner, watching the Windows money-flow run).
//
// The card: the row stays past 9 and reads "Anchoring <amount> SHE · n
// blocks" with the exact blocks left; it drops on the same paint that adds
// the coin to Spendable. A line "Anchoring x SHE" holds those coins, and
// Unconfirmed holds only coins under 9 confirmations. Every coin is on
// exactly one line at every tip.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

Uint8List _seedOf(ShearIdentity id) => Uint8List.fromList([
      for (var i = 0; i < 32; i++) int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16),
    ]);

void main() {
  const nanos = 300000000000; // 3 SHE

  Map<String, dynamic> sealedOn(String dest, Uint8List seed, int height) {
    final note = hiddenChangeNote(
      nanos,
      hash20FromAddress(dest)!,
      spendSeed: seed,
      admitBase: admitPub(admitBaseScalar(seed)),
    );
    expect(note, isNotNull, reason: 'a real sealed note');
    return {
      ...note!,
      'address': dest,
      'dest': dest,
      'kind': 'send',
      'nanos': nanos,
      'spendSeed': seed,
      'verified': true,
      'height': height,
    };
  }

  ShearLedger ledgerAt(ShearIdentity id, int tip) {
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    return ledger;
  }

  int spendableUnits(ShearLedger ledger, ShearIdentity id) {
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode).toInt();
  }

  // A coin minted at 9 is ready at inclusion 25 (tip 24): 9 confirmations at
  // tip 17, then 7 blocks until the anchor at 16 is 9 deep.
  const minted = 9;
  const readyTip = 24;

  test('blocks left to the anchor: none under 9 confirmations, the exact count from 9 on, none once Spendable', () {
    final id = createIdentity();
    for (var tip = 10; tip <= 26; tip++) {
      final ledger = ledgerAt(id, tip);
      final confs = tip - minted + 1;
      final want = confs < ShearLedger.spendableConfirmations || tip >= readyTip ? null : readyTip - tip;
      expect(ledger.anchoringBlocksLeft(minted), want, reason: 'tip $tip ($confs confirmations)');
    }
  });

  test('a coin coming back is listed from 1 confirmation until Spendable, never dropped while anchoring', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (var tip = 10; tip <= 26; tip++) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(sealedOn(home, seed, minted));
      final listed = ledger.pendingTxs(id.address).where((t) => t.height == minted && t.units == BigInt.from(nanos));
      final spendable = spendableUnits(ledger, id);
      expect(listed.isNotEmpty, spendable == 0, reason: 'tip $tip: listed exactly while not Spendable (Spendable $spendable)');
    }
  });

  test('every coin is on exactly one line: Unconfirmed under 9, Anchoring from 9, then Spendable', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (var tip = 10; tip <= 26; tip++) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(sealedOn(home, seed, minted));
      final confs = tip - minted + 1;
      final spendable = spendableUnits(ledger, id);
      final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
      final anchoring = ledger.anchoringIncomingSum(id.address, paymentCode: id.paymentCode).units.toInt();
      final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
      expect(spendable + unconfirmed + anchoring + pendingLine, nanos,
          reason: 'tip $tip: once (Spendable $spendable, Unconfirmed $unconfirmed, Anchoring $anchoring, Pending $pendingLine)');
      if (confs < ShearLedger.spendableConfirmations) {
        expect(unconfirmed, nanos, reason: 'tip $tip: $confs confirmations is Unconfirmed');
      } else if (tip < readyTip) {
        expect(anchoring, nanos, reason: 'tip $tip: 9 deep, no anchor yet: Anchoring');
        expect(unconfirmed, 0, reason: 'tip $tip: Unconfirmed is under 9 confirmations only');
      } else {
        expect(spendable, nanos, reason: 'tip $tip: anchored');
      }
    }
  });

  test('the row line and the help text are the card\'s words', () {
    // The figure is the wallet's one SHE text, as on every other pending row.
    final three = sheText(BigInt.from(nanos));
    expect(anchoringRowText(BigInt.from(nanos), 3), 'Anchoring  $three SHE · 3 blocks');
    expect(anchoringRowText(BigInt.from(nanos), 1), 'Anchoring  $three SHE · 1 block');
    expect(anchoringRowText(null, 2), 'Anchoring  — SHE · 2 blocks');
    expect(
      kAnchoringHelp,
      'Anchoring: your coin is joining the shared set that ADMITv3 proves against, so when you spend it, '
      'it hides among every other coin. A payment is fully received once anchored: 9 confirmations, '
      'then up to 7 blocks until the next anchor (16 at most).',
    );
  });
}
