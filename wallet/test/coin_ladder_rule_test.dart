// Coin ladder (owner decision, 6 Dec 2026; C-706/C-706a): the wallet keeps
// its balance as coins that roughly halve in size, so most payments fit two
// coins and leave little change (least_change_pick_test). No amount floor:
// "The only floor should be if a user does not have enough SHE to pay the
// levy." The depth is relative, so small holders get the same shape as large
// ones; a background cut only halves a coin whose cut levy is at most 0.1% of
// it. These are the rules: how many coins a balance holds, which coin is cut
// next, and when the background merge may run without undoing the ladder.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

/// Cuts the coin [ladderCutIndex] names in half until it names none (the
/// levy of each cut is left out: the shape is what is checked).
List<BigInt> _settle(List<BigInt> coins) {
  final out = List<BigInt>.of(coins);
  for (var i = 0; i < 200; i++) {
    final at = ladderCutIndex(out);
    if (at == null) return out..sort((a, b) => b.compareTo(a));
    final c = out.removeAt(at);
    final half = c ~/ BigInt.two;
    out.addAll([half, c - half]);
  }
  fail('the ladder never settled: $out');
}

void main() {
  final cutMin = ladderCutMin();
  final cutLevy = BigInt.from(estimateSendLevyUnits(inputs: 2));

  test('no amount floor: a cut only needs its levy to be at most 0.1% of the coin', () {
    expect(cutMin, cutLevy * BigInt.from(1000));
    expect(cutMin < she('0.00001'), isTrue, reason: 'far under any holding the owner named (0.01 SHE)');
  });

  test('small holders get the full ladder: 0.01 SHE holds the same shape as 1,000,000 SHE', () {
    final full = kLadderDepth + 1;
    expect(ladderCoinCount(she('0.01')), full);
    // 0.001 SHE: the last two cuts would halve coins under the cut minimum, so
    // its ladder stops two steps sooner. Shallower, never refused.
    expect(ladderCoinCount(she('0.001')), full - 2);
    expect(ladderCoinCount(she('34.65')), full);
    expect(ladderCoinCount(she('1000000')), full);
    // Below that, the ladder only gets shallower; it never refuses or hides a coin.
    expect(ladderCoinCount(cutMin * BigInt.from(8)), 5);
    expect(ladderCoinCount(cutMin), 2);
    expect(ladderCoinCount(cutMin - BigInt.one), 1, reason: 'a coin whose cut would cost more than 0.1% is not cut');
    expect(ladderCoinCount(BigInt.one), 1);
  });

  test('one coin settles into the halving ladder: B/2, B/4, ... with the last two equal', () {
    for (final b in [she('0.01'), she('0.001'), she('1'), she('34.65'), she('1000000'), cutMin * BigInt.from(8)]) {
      final got = _settle([b]);
      expect(got.fold<BigInt>(BigInt.zero, (s, c) => s + c), b, reason: 'nothing lost in the cuts');
      expect(got.length, ladderCoinCount(b), reason: '$b');
      expect((got[got.length - 1] * BigInt.from(100) ~/ got[got.length - 2]).toInt(), inInclusiveRange(99, 101),
          reason: '$b: the last two are equal ($got)');
      for (var i = 0; i + 2 < got.length; i++) {
        final ratio = (got[i] * BigInt.from(100) ~/ got[i + 1]).toInt();
        expect(ratio, inInclusiveRange(190, 210), reason: '$b: each coin about twice the next ($got)');
      }
      expect(got[got.length - 2] * BigInt.two >= cutMin, isTrue, reason: '$b: the last cut halved a coin of at least the cut minimum');
    }
  });

  test('a coin under the cut minimum is never cut, whatever the wallet holds', () {
    expect(ladderCutIndex([cutMin - BigInt.one]), isNull);
    expect(ladderCutIndex([BigInt.from(1000)]), isNull);
    expect(ladderCutIndex([BigInt.from(1000), BigInt.from(10)]), isNull);
  });

  test('a coin far larger than the rest is cut first: what a small payment would otherwise spend whole', () {
    // After a payment: one big coin and small change.
    final coins = [she('0.3'), she('17'), she('0.27')];
    expect(coins[ladderCutIndex(coins)!], she('17'));
  });

  test('a ladder in shape is left alone', () {
    for (final b in [she('0.01'), she('34.65')]) {
      expect(ladderCutIndex(_settle([b])), isNull, reason: '$b');
    }
  });

  test('no cut while the wallet holds the ladder count plus two, which is where the merge starts', () {
    final b = she('34.65');
    final n = ladderCoinCount(b) + 2;
    final many = [for (var i = 0; i < n; i++) b ~/ BigInt.from(n)];
    expect(ladderCutIndex(many), isNull);
    expect(ladderMergeAbove(b), n);
    expect(ladderMergeAbove(BigInt.from(1000)), kConsolidateAboveCount,
        reason: 'a balance the ladder does not cut keeps the merge cap of 8');
  });

  // C-717 (owner, 7 Dec 2026, option A): a coin too small to split (under
  // ladderCutMin) is not a ladder coin when the wallet decides to stop
  // splitting or to start merging. Dust can neither block a cut nor pass for
  // a ladder step; the merge still gathers it.
  test('coins too small to split do not count toward the line where cuts stop', () {
    final dust = cutMin - BigInt.one;
    final coins = [she('0.3'), she('17'), she('0.27')];
    final b = coins.fold<BigInt>(BigInt.zero, (s, c) => s + c);
    final many = [...coins, for (var i = 0; i < ladderCoinCount(b) + 2; i++) dust];
    expect(coins[ladderCutIndex(coins)!], she('17'));
    final at = ladderCutIndex(many);
    expect(at, isNotNull, reason: 'dust coins do not stop the cut');
    expect(many[at!], she('17'));
  });

  test('coins too small to split do not pass for ladder steps', () {
    final dust = cutMin - BigInt.one;
    final b = she('34.65');
    // A ladder three coins short of its count, padded to its count with dust:
    // still short, so its smallest real coin is cut, never a dust coin.
    final settled = _settle([b]);
    final short = settled.sublist(0, settled.length - 3);
    final padded = [...short, for (var i = 0; i < 3; i++) dust];
    final at = ladderCutIndex(padded);
    expect(at, isNotNull);
    expect(padded[at!] >= cutMin, isTrue, reason: 'the cut is a real coin');
  });

  test('the merge line counts ladder coins only: each coin too small to split moves it up by one', () {
    final dust = cutMin - BigInt.one;
    final ladder = [for (var k = 0; k < 10; k++) she('256') >> k];
    final balance = ladder.fold<BigInt>(BigInt.zero, (s, c) => s + c);
    expect(ladderMergeLine(ladder), ladderMergeAbove(balance));
    for (final k in [1, 5, 20]) {
      final withDust = [...ladder, for (var i = 0; i < k; i++) dust];
      final sum = withDust.fold<BigInt>(BigInt.zero, (s, c) => s + c);
      expect(ladderMergeLine(withDust), ladderMergeAbove(sum) + k, reason: '$k dust coins');
    }
  });
}
