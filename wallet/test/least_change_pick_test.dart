// Least change (owner decision, 6 Dec 2026, combined-1120): a send's change
// is a new coin that waits 9 to 16 blocks before it can be spent, so the
// coins a send spends must leave the least change any choice allows. The
// planner took the largest note first and padded with the largest notes left:
// on the 6 Dec Windows run a 0.1 SHE send left 8.81 SHE waiting.
//
// The rule:
// - the input count stays a wallet_pad count (walletPadCount: 2, 4 or 8 when
//   that many are held), so privacy is unchanged;
// - the smallest count that can cover the payment goes first (each input is
//   about 1.25 s of proving on a phone);
// - within that count, the coins whose total lands closest above payment +
//   levy (no change on an exact match);
// - a bigger count only when the smaller one leaves more than a quarter of
//   the payment as change and the bigger one at least halves it;
// - change smaller than the send (owner card, 7 Dec 2026): when a count
//   leaves change at least the payment and a bigger one leaves less than the
//   payment, the bigger one is taken. So whenever any send the wallet may make
//   (a wallet_pad count) leaves change smaller than the payment, the send
//   leaves change smaller than the payment.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show kPoolFeeDest;

import 'support/she.dart';

Map<String, dynamic> _row(BigInt nanos) => {
      'address': kPoolFeeDest,
      'nanos': '$nanos',
      'height': 1,
      'locked': false,
      'spent': false,
    };

Map<String, dynamic> _plan(List<BigInt> notes, BigInt pay) => selectSpendNotesWire({
      'notes': [for (final n in notes) _row(n)],
      'needNanos': '$pay',
      'tip': 40,
      'confs': 9,
      'allowBare': true,
      'holdNanos': '0',
    });

List<BigInt> _picked(Map<String, dynamic> plan) {
  final batches = (plan['batches'] as List).cast<Map>();
  expect(batches, hasLength(1), reason: 'one send covers it');
  return [for (final n in (batches.single['notes'] as List).cast<Map>()) BigInt.parse('${n['nanos']}')];
}

// C-708: a send posts 3 hidden outputs and the decoy; the planner prices that.
BigInt _levy(int inputs) => BigInt.from(estimateSendLevyUnits(inputs: inputs, outputs: kFlowSendOutputs));

/// Every way to pick [m] of [notes]: the least total at or above [pay] + levy.
BigInt? _bestOf(List<BigInt> notes, int m, BigInt pay) {
  final want = pay + _levy(m);
  BigInt? best;
  void walk(int from, int left, BigInt sum) {
    if (left == 0) {
      if (sum >= want && (best == null || sum < best!)) best = sum;
      return;
    }
    for (var i = from; i <= notes.length - left; i++) {
      walk(i + 1, left - 1, sum + notes[i]);
    }
  }

  walk(0, m, BigInt.zero);
  return best;
}

/// The counts wallet_pad accepts as a send's final count when [held] are held.
List<int> _counts(int held) => [
      for (var m = 1; m <= 8 && m <= held; m++)
        if (walletPadCount(m, held) == m) m,
    ];

/// The rule above, by brute force: the change the planner must leave, or
/// null when no single send covers [pay].
BigInt? _wantChange(List<BigInt> notes, BigInt pay) {
  BigInt? change;
  int? count;
  for (final m in _counts(notes.length)) {
    final best = _bestOf(notes, m, pay);
    if (best == null) continue;
    final c = best - pay - _levy(m);
    if (change == null) {
      change = c;
      count = m;
      continue;
    }
    if ((change >= pay && c < pay) || (change * BigInt.from(4) > pay && c * BigInt.two <= change)) {
      change = c;
      count = m;
    }
  }
  return count == null ? null : change;
}

/// The least change any single send may leave (any wallet_pad count), or null.
BigInt? _leastAnyChange(List<BigInt> notes, BigInt pay) {
  BigInt? least;
  for (final m in _counts(notes.length)) {
    final best = _bestOf(notes, m, pay);
    if (best == null) continue;
    final c = best - pay - _levy(m);
    if (least == null || c < least) least = c;
  }
  return least;
}

void main() {
  test('the 6 Dec case: a 0.1 SHE send spends the small coins, not the 8.91 SHE one', () {
    final notes = [she('8.91'), she('17.33'), she('0.54'), she('0.27'), she('0.27'), she('2.17')];
    final pay = she('0.1');
    final picked = _picked(_plan(notes, pay));
    expect(picked, hasLength(2), reason: 'wallet_pad: two inputs when two or more are held');
    final sum = picked.fold(BigInt.zero, (a, b) => a + b);
    expect(sum, she('0.54'), reason: 'the two 0.27 SHE coins: change 0.44 SHE less the levy, not 8.81');
  });

  test('an exact match leaves no change', () {
    final pay = she('1') - _levy(2);
    final picked = _picked(_plan([she('5'), she('0.4'), she('0.6'), she('3')], pay));
    expect(picked.fold(BigInt.zero, (a, b) => a + b), pay + _levy(2), reason: '0.4 + 0.6 is the payment and its levy');
  });

  test('a payment one coin cannot cover takes the pair that lands closest above it', () {
    final notes = [she('10'), she('6'), she('4.5'), she('3'), she('1')];
    final picked = _picked(_plan(notes, she('7')));
    expect(picked.fold(BigInt.zero, (a, b) => a + b), she('7.5'), reason: '4.5 + 3, not 10 + 6');
  });

  test('a bigger count only when the smaller leaves over a quarter of the payment and the bigger halves it', () {
    // Two coins: best is 8 + 1 = 9 for a 4.9 payment (change ~4.1, over a quarter).
    // Four coins: 1 + 1 + 1 + 2 = 5 (change ~0.1): taken.
    final big = [she('8'), she('1'), she('1'), she('1'), she('2')];
    final pickedBig = _picked(_plan(big, she('4.9')));
    expect(pickedBig, hasLength(4));
    // A 7.5 payment from the same coins: 8 + 1 = 9 leaves ~1.5, under a quarter
    // of 7.5, so the fast two-coin send stays.
    expect(_picked(_plan(big, she('7.5'))), hasLength(2));
  });

  test('on many random books the change is the least the rule allows, and the count is a wallet_pad count', () {
    var seed = 12345;
    int next(int bound) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed % bound;
    }

    var checked = 0;
    for (var round = 0; round < 300; round++) {
      final n = 1 + next(10);
      final notes = [for (var i = 0; i < n; i++) BigInt.from(1 + next(5000)) * BigInt.from(10000000)];
      final total = notes.fold(BigInt.zero, (a, b) => a + b);
      final pay = BigInt.from(1 + next(total.toInt() ~/ 2 + 1));
      final want = _wantChange(notes, pay);
      if (want == null) continue; // more than one send: the batch path, not this rule
      checked++;
      final plan = _plan(notes, pay);
      expect(plan['covered'], isTrue, reason: 'round $round');
      final picked = _picked(plan);
      expect(_counts(n), contains(picked.length), reason: 'round $round: wallet_pad count');
      final sum = picked.fold(BigInt.zero, (a, b) => a + b);
      final change = sum - pay - _levy(picked.length);
      expect(change, want, reason: 'round $round: notes $notes pay $pay picked $picked');
    }
    expect(checked, greaterThan(200), reason: 'the rounds mostly fit one send');
  });

  // Owner card, 7 Dec 2026: change smaller than the send whenever any send the
  // wallet may make allows it.
  test('change smaller than the send: a bigger count that leaves less change than the payment is taken', () {
    // Two coins: least is 24 + 4.9 = 28.9 for a 10 payment (change ~18.9, over
    // the payment). Four coins: 4 x 4.9 = 19.6 (change ~9.6, under the
    // payment, but not half of 18.9): taken.
    final notes = [she('24'), she('4.9'), she('4.9'), she('4.9'), she('4.9')];
    final pay = she('10');
    final picked = _picked(_plan(notes, pay));
    final change = picked.fold(BigInt.zero, (a, b) => a + b) - pay - _levy(picked.length);
    expect(change < pay, isTrue, reason: 'picked $picked leaves $change, not under the payment');
    expect(picked, hasLength(4));
  });

  // Round 46 (WH46-5): the random books never land change exactly on the
  // payment, so `c < pay` -> `c <= pay` and `change >= pay` -> `change > pay`
  // both lived. Two books built from the levy put each boundary exactly: one
  // big coin and four small ones (with 5 coins the wallet_pad counts are 2, 4
  // and 5). The pair is the big coin and the least small; the four are the
  // small ones.
  ({List<BigInt> notes, BigInt change2, BigInt change4}) boundaryBook(BigInt pay, BigInt change2, BigInt change4) {
    final s4 = pay + _levy(4) + change4;
    final s = s4 ~/ BigInt.from(4);
    final smalls = [s, s, s, s4 - s * BigInt.from(3)];
    final big = pay + _levy(2) + change2 - s;
    expect(big > smalls.last, isTrue, reason: 'setup: one big coin');
    expect(smalls[2] + smalls[3] < pay + _levy(2), isTrue, reason: 'setup: no pair of small coins covers the payment');
    return (notes: [big, ...smalls], change2: change2, change4: change4);
  }

  test('change exactly the payment is not smaller than the send: the 2-coin send stays', () {
    final pay = she('10');
    // The pair leaves 1.5 x the payment; the four small coins leave exactly the
    // payment: not under it, and not half of 15. The rule keeps the pair.
    final b = boundaryBook(pay, she('15'), pay);
    final picked = _picked(_plan(b.notes, pay));
    final change = picked.fold(BigInt.zero, (a, x) => a + x) - pay - _levy(picked.length);
    expect(picked, hasLength(2), reason: 'change equal to the payment is not "smaller than the send"; picked $picked');
    expect(change, b.change2);
  });

  test('a send whose change is exactly the payment moves to a count that leaves less', () {
    final pay = she('10');
    // The pair leaves exactly the payment (not smaller than the send); the four
    // small coins leave 0.75 x it (under the payment, not half of it). The rule
    // takes the four.
    final b = boundaryBook(pay, pay, she('7.5'));
    final picked = _picked(_plan(b.notes, pay));
    final change = picked.fold(BigInt.zero, (a, x) => a + x) - pay - _levy(picked.length);
    expect(picked, hasLength(4), reason: 'change equal to the payment is not smaller than the send; picked $picked');
    expect(change, b.change4);
  });

  test('on many random books: when any send leaves change under the payment, the picked one does', () {
    var seed = 777;
    int next(int bound) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed % bound;
    }

    var possible = 0;
    for (var round = 0; round < 400; round++) {
      final n = 2 + next(9);
      final step = BigInt.from(10000000);
      final notes = [for (var i = 0; i < n; i++) BigInt.from(1 + next(5000)) * step];
      final total = notes.fold(BigInt.zero, (a, b) => a + b);
      // The payment on the coins' own scale (a draw past 2^31 units would
      // leave every payment far under every coin).
      final pay = BigInt.from(1 + next((total ~/ step).toInt() ~/ 2 + 1)) * step + BigInt.from(next(10000000));
      final least = _leastAnyChange(notes, pay);
      if (least == null || least >= pay) continue;
      possible++;
      final picked = _picked(_plan(notes, pay));
      final change = picked.fold(BigInt.zero, (a, b) => a + b) - pay - _levy(picked.length);
      expect(change < pay, isTrue, reason: 'round $round: notes $notes pay $pay picked $picked leaves $change');
    }
    expect(possible, greaterThan(200), reason: 'most rounds allow change under the payment');
  });
}
