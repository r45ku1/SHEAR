// W4 (round-6 fixer): when the node's note set does not hold the note a
// spend needs, the refusal says so in plain words. A vote fee proof that
// fails there showed the bare code ('no_note', 'fluxset', 'fs1_anchor').
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

const _noteSetMissing = "The node's note set does not hold this note yet. Try again once the node has synced.";

void main() {
  test('W4: a vote whose fee note the node note set does not hold names that, never a bare code', () {
    for (final code in const ['no_note', 'fluxset', 'fs1_anchor']) {
      expect(voteFailCopy(StateError(code)), _noteSetMissing, reason: code);
    }
    expect(voteFailCopy(StateError(_noteSetMissing)), _noteSetMissing);
  });

  // W1: a withdraw whose FS-1 proof fails names why (its remark), never
  // nothing and never a bare code.
  test('W1: a failed withdraw proof is named in plain words', () {
    for (final code in const ['no_note', 'fs1_anchor', _noteSetMissing]) {
      expect(withdrawProofFailCopy(StateError(code)), _noteSetMissing, reason: code);
    }
    expect(withdrawProofFailCopy(StateError('send_timeout')), 'Send did not reach the node — try again');
    expect(withdrawProofFailCopy(StateError('pool returned an error page (http_502)')), 'pool returned HTML');
    expect(withdrawProofFailCopy(StateError('fs1_prove')), 'fs1_prove', reason: 'any other reason as the wallet wrote it');
  });
}
