// Send speed budget (Raskul, 1 Nov 2026): tap to broadcast in 10 s or less on a
// mid-range desktop, for a normal send of a few notes and for a send of 90% of
// Spendable held in ~250 small coinbase notes. Spendable stays what a send can
// use now; it is never painted.
//
// These are the plan-level checks on the selector the Send button uses
// (submitContinuumSend -> sendSpendableSum -> selectSpendNotesWire), costed at
// the measured proof time. The multi-process e2e (test_r01b_claim_e2e_v12.js
// stage 6) measures the same two sends end to end.
//
// r46c WH46c-5: the background merge stops at the ladder's line
// (ladderMergeLine, Jacob's Ladder C-708/C-717), not at one send's worth of
// coins, so the 90% send of a settled book needs more than one tx. C-744
// (owner, 8 Dec 2026): the 10 s budget holds per tx for such a send; the
// normal send keeps the one budget.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show kPoolFeeDest;

import 'support/she.dart';

/// Tap to broadcast, user-facing.
const int kTapToBroadcastBudgetMs = 10000;

Map<String, dynamic> _coinbase(int i, BigInt units) => {
      'address': kPoolFeeDest,
      'nanos': units.toString(),
      'height': 1 + i,
      'locked': false,
      'spent': false,
    };

/// Proofs the Send button's plan posts, and their measured prove time.
/// [most] is the inputs of its largest tx.
({int proofs, int txs, int most, int proveMs, bool covered}) _plan(List<Map<String, dynamic>> notes, BigInt needNanos) {
  final plan = selectSpendNotesWire({
    'notes': notes,
    'needNanos': needNanos.toString(),
    'tip': notes.length + 400,
    'confs': 9,
    'allowBare': true,
    'memo': false,
    'holdNanos': '0',
  });
  final batches = (plan['batches'] as List? ?? const []).cast<Map>();
  final proofs = batches.fold<int>(0, (s, b) => s + (b['notes'] as List).length);
  final most = batches.fold<int>(0, (s, b) => (b['notes'] as List).length > s ? (b['notes'] as List).length : s);
  return (
    proofs: proofs,
    txs: batches.length,
    most: most,
    proveMs: proofs * kMeasuredProveMs,
    covered: plan['covered'] == true,
  );
}

void main() {
  test('a normal send of a few notes fits the tap-to-broadcast budget', () {
    final notes = [for (var i = 0; i < 12; i++) _coinbase(i, she('0.99'))];
    final got = _plan(notes, she('2.5'));
    expect(got.covered, isTrue);
    expect(got.proofs, lessThanOrEqualTo(kMaxInputsPerSend));
    expect(got.txs, 1, reason: 'the normal send is one tx, on the one budget: $got');
    expect(got.proveMs, lessThanOrEqualTo(kTapToBroadcastBudgetMs), reason: '$got');
  });

  test('90% of a Spendable once held in 250 small coinbase notes fits the per-tx budget after the background merges', () {
    // 250 small notes straight from the pool: a send of 90% proves them all
    // while the user waits. That is why the own-node wallet merges them in the
    // background as they mature (R59, docs/design/WALLET_SEND_MERGE.md).
    final small = [for (var i = 0; i < 250; i++) _coinbase(i, she('0.99'))];
    final slow = _plan(small, she('222.75'));
    expect(slow.covered, isTrue, reason: 'Spendable is what a send can use');
    expect(slow.proveMs, greaterThan(kTapToBroadcastBudgetMs), reason: 'unmerged, the 90% send cannot meet the budget: $slow');
    // After the merges the wallet holds as many coins as the line the
    // background merge stops at (backgroundMergeLine is ladderMergeLine of
    // the wallet's coins), the same sum (less the merge fees, which a merge
    // keeps small next to the prove time). The line is above one send's
    // worth: the merge never merges the ladder away.
    final balance = she('247.5');
    final line = ladderMergeAbove(balance);
    expect(line, kLadderDepth + 3, reason: 'the merge line for $balance units');
    expect(line, greaterThan(kMaxInputsPerSend));
    final merged = [for (var i = 0; i < line; i++) _coinbase(i, balance ~/ BigInt.from(line))];
    final coins = [for (final n in merged) BigInt.parse(n['nanos'] as String)];
    expect(ladderMergeLine(coins), line, reason: 'setup: the book is settled, exactly on its merge line');
    expect(ladderMergeLine([...coins, coins.first]), lessThan(coins.length + 1),
        reason: 'setup: one coin more and the merge would run');
    final fast = _plan(merged, she('222.75'));
    expect(fast.covered, isTrue, reason: 'Spendable is what a send can use');
    // The settled book's 90% send takes more coins than one tx holds.
    expect(fast.proofs, greaterThan(kMaxInputsPerSend), reason: '$fast');
    // C-744: it posts exactly the txs its inputs need, none over one tx's
    // inputs, and each tx has the 10 s budget.
    expect(fast.txs, (fast.proofs + kMaxInputsPerSend - 1) ~/ kMaxInputsPerSend, reason: '$fast');
    expect(fast.most, lessThanOrEqualTo(kMaxInputsPerSend), reason: '$fast');
    expect(fast.most * kMeasuredProveMs, lessThanOrEqualTo(kTapToBroadcastBudgetMs), reason: '$fast');
    expect(fast.proveMs, lessThanOrEqualTo(kTapToBroadcastBudgetMs * fast.txs), reason: '$fast');
  });
}
