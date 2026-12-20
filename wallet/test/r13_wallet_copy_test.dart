// R13 wallet copy. Spendable text must name ShearLedger.spendableConfirmations
// and an anchor (pending-list help; spendable_wording_anchor_test). The
// signed-pull case is gone with the pool pull (W14).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  final ui = File('lib/main.dart').readAsStringSync();

  test('consensus spendable stays 9; min_confirms 12 is third-party policy', () {
    expect(ShearLedger.spendableConfirmations, 9);
    expect(ShearLedger.minConfirms, 12);
  });

  test('empty-book honesty does not call coins spendable at 9 confirmations', () {
    expect(ui.contains('Spendable is coins with 9 confirmations'), isFalse);
    expect(
      ui.contains(
        r'Spendable is coins with ${ShearLedger.spendableConfirmations} confirmations once an anchor holds them, up to 7 blocks later.',
      ),
      isTrue,
    );
  });

  test('Shearview empty state does not call coins spendable after 9 confirmations', () {
    expect(ui.contains('Spendable after 9 confirmations'), isFalse);
    expect(
      ui.contains(
        r'Spendable once an anchor holds them, after ${ShearLedger.spendableConfirmations} confirmations, up to 7 blocks later.',
      ),
      isTrue,
    );
  });

  test('Flow receive help does not call Spendable ready after 9 confirms', () {
    expect(ui.contains('Spendable is node-verified notes after 9 confirms'), isFalse);
    expect(
      ui.contains(
        r'Spendable is node-verified notes once an anchor holds them, after ${ShearLedger.spendableConfirmations} confirmations.',
      ),
      isTrue,
    );
  });

  test('Flow pay help does not settle coins from 9 confirms alone', () {
    expect(ui.contains('Coins settle on destCommit after 9 confirms.'), isFalse);
    expect(
      ui.contains(
        r'Coins settle on destCommit after ${ShearLedger.spendableConfirmations} confirmations, and are spendable once an anchor holds them.',
      ),
      isTrue,
    );
  });

  // W14: sign pull is gone (no pool pull can land); w14_pool_pull_gone_test
  // pins the refusal.
}
