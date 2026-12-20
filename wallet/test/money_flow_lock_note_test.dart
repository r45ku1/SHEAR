// Money-flow round 2 (5 Dec 2026): a vault-locked coin is never a coin a send
// can draw, in every reader. The Spendable figure reads the note law through
// the Spendable pool; the send gates (fundsRefusal, the bare-note pick, the
// driver's usable count) read it through ShearLedger.usableNote. Both must
// refuse a mature lock note, so a lock read as a plain coin in only one of
// them is caught here (mutant note-is-spendable-ignores-locks).
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

void main() {
  test('a mature vault-lock coin is not usable, not Spendable, and a send against it is no shortfall', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    final lock = sealedNoteOn(dest, seed, 3 * kUnitsPerShe, height: kFs1AnchorQuantum)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    ledger.rememberNote(lock);
    final tip = kFs1AnchorQuantum + ShearLedger.spendableConfirmations;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);

    final held = ledger.notes.singleWhere((n) => n['kind'] == 'lock');
    expect(isVaultLockNote(held), isTrue);
    expect(ledger.usableNote(held), isFalse, reason: 'a vault lock is not a coin a send can draw');
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero,
        reason: 'the locked coin stays out of Spendable');
    expect(ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    // No free coin at all: the refusal names no sealed note, never a shortfall against a lock.
    expect(ledger.fundsRefusal(BigInt.one).message, kErrNoSealedNote);
    expect(ledger.fundsRefusal(BigInt.from(kUnitsPerShe)).message, kErrNoSealedNote);
  });
}
