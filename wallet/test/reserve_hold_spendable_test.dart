import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

void main() {
  test('a confirmed 1 SHE reserve hold is not spendable, and a pending debit is not a second cut', () {
    final ledger = ShearLedger();
    final once = ledger.spendableAfterVaultHoldNanos(
      notesNanos: she('1.48'),
      pendingDebitNanos: BigInt.zero,
      vaultNanos: she('1'),
    );
    final both = ledger.spendableAfterVaultHoldNanos(
      notesNanos: she('1.48'),
      pendingDebitNanos: she('1'),
      vaultNanos: she('1'),
    );
    final none = ledger.spendableAfterVaultHoldNanos(
      notesNanos: she('1.48'),
      pendingDebitNanos: BigInt.zero,
      vaultNanos: BigInt.zero,
    );
    expect(once, she('0.48'));
    expect(both, she('0.48'));
    expect(none, she('1.48'));
  });

  test('vault principal comes off the opened fee notes once', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final vault = vaultDest(id.address, viewKey: id.viewKey);
    expect(vault, isNotNull);
    expect(vault, isNot(home));
    final commit = Uint8List.fromList(List<int>.filled(32, 4));
    ledger.rememberNote({
      'address': home,
      'dest': home,
      'kind': 'pool-fee',
      'commit': commit,
      'noteCommit': Uint8List.fromList(List<int>.filled(32, 5)),
      'r': Uint8List.fromList(List<int>.filled(32, 6)),
      'height': 1,
      'verified': true,
      'proofChecked': true,
      'verifiedNanos': 148000000000,
      'proofKey': 'aa|bb|cc',
    });
    ledger.restoreOpenedProofs([
      {'k': 'aa|bb|cc', 'n': 148000000000},
    ]);
    final saved = ledger.exportNotesForSession();
    final fresh = ShearLedger()..bindIdentity(id);
    // anchor-ready depth (admit_v3 readyHeight; C-013): the note at 1 is in an anchor from inclusion 17.
    fresh.restoreSealedTip(16);
    fresh.settleTo(16);
    fresh.restoreSessionNotes(saved, covered: 16, paymentCode: id.paymentCode);
    expect(
      fresh.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('1.48'),
    );
    fresh.setReserveHeldNanos(vault!, kUnitsPerShe);
    expect(
      fresh.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('0.48'),
    );
    fresh.setReserveHeldNanos(vault, kUnitsPerShe);
    expect(
      fresh.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('0.48'),
    );
    expect(fresh.usableSpendableNanos(home), she('0.48'));
  });
}
