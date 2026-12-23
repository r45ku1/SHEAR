// The exact countdown to Spendable and to a vote (Owner orders, 21 Dec 2026): what block h made is
// held once the anchor the next block may use (qrNewestAnchor) is at or past it. Checked here
// against that rule itself, for every block and tip near the edges of the cadence.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart' show qrSpendableInLine;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_waiting_table.dart';

void main() {
  test('blocks until held: the tip from which the next block may name an anchor that holds block h', () {
    bool held(int h, int tip) {
      final a = qrNewestAnchor(tip + 1);
      return a != null && a >= h;
    }

    for (var h = 1; h <= 80; h++) {
      var first = h;
      while (!held(h, first)) {
        first += 1;
      }
      // From h's own tip: 9 to 16 blocks of the chain (8 to 15 more after it).
      expect(first - h + 1, inInclusiveRange(qrAnchorMinDepth, qrAnchorMinDepth + qrAnchorStep - 1), reason: 'block $h');
      for (var tip = h; tip <= first + 3; tip++) {
        expect(qrBlocksUntilHeld(h, tip), tip >= first ? 0 : first - tip, reason: 'block $h at tip $tip');
      }
    }
    // The cases the screen tests use.
    expect(qrBlocksUntilHeld(26, 27), 13);
    expect(qrBlocksUntilHeld(27, 35), 5);
    expect(qrBlocksUntilHeld(49, 50), 14);
    expect(qrBlocksUntilHeld(32, 32), 8, reason: 'a block on the anchor itself waits only the 9 deep');
  });

  test('the lines of the countdown', () {
    expect(qrSpendableInLine(1), 'Spendable in 1 block');
    expect(qrSpendableInLine(13), 'Spendable in 13 blocks');
    expect(qrWaitingBlockLine(26, 2), 'block 26 · 2/9 confirmations');
    expect(qrWaitingBlockLine(26, 12), 'block 26 · 9/9 confirmations');
  });
}
