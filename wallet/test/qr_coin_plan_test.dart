// The coin plan (lib/qr/qr_coin_plan.dart) from places and values only: how a send is split, how
// a lock's coins are merged step by step, and what the wallet merges by itself.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';

final BigInt she = BigInt.from(100000000000);
final BigInt levy = BigInt.from(1000);
final BigInt coin = BigInt.from(35000000000); // 0.35 SHE
final BigInt pi = BigInt.parse('314159265358');

List<QrCoin> coins(List<BigInt> values) => [for (var i = 0; i < values.length; i++) (position: 100 + i, value: values[i])];

BigInt paid(List<QrPayPart> parts) => parts.fold(BigInt.zero, (s, p) => s + p.amount);

void main() {
  test('two coins that pay it: one transaction, the least change, as before', () {
    final c = coins([coin, coin, BigInt.from(20000000000)]);
    final parts = qrSplitPay(c, BigInt.from(60000000000), levy)!;
    expect(parts.length, 1);
    expect(parts.single.positions.toSet(), {100, 101});
    expect(parts.single.change, coin * BigInt.two - BigInt.from(60000000000) - levy);
  });

  test('1 SHE from ten coins of 0.35 SHE: two transactions, paying exactly 1 SHE, every coin spent once', () {
    final parts = qrSplitPay(coins(List.filled(10, coin)), she, levy)!;
    expect(parts.length, 2);
    expect(paid(parts), she);
    expect(parts.first.positions.length, 2);
    expect(parts.last.positions.length, 1, reason: 'the rest fits one coin');
    // What each pays is in proportion to what it can pay (round 1, PA-2): both leave change, so
    // the payee never learns the sum of two of the sender's coins.
    expect(parts.first.change > BigInt.zero, isTrue);
    expect(parts.last.change > BigInt.zero, isTrue);
    for (final p in parts) {
      expect(p.amount + p.change + levy, coin * BigInt.from(p.positions.length), reason: 'each spends its coins: pay, change and levy');
    }
    final used = [for (final p in parts) ...p.positions];
    expect(used.toSet().length, used.length);
  });

  test('the most a split can pay is the eight largest coins less four levies; one unit more is not split', () {
    final c = coins(List.filled(12, coin));
    final most = coin * BigInt.from(8) - levy * BigInt.from(4);
    final parts = qrSplitPay(c, most, levy)!;
    expect(parts.length, 4);
    expect(paid(parts), most);
    expect(qrSplitPay(c, most + BigInt.one, levy), isNull);
  });

  test('a lock of pi SHE from ten coins of 0.35 SHE: nine coins, three steps of 4, 2 and 1 merges', () {
    var c = coins(List.filled(10, coin));
    final need = pi + levy;
    final first = qrMergeStep(c, need, levy, target: 2)!;
    expect(first.pairs.length, 4);
    expect(first.steps, 3);
    // Each step's merges land; the next step plans from the coins then.
    var next = 1000;
    final counts = [first.pairs.length];
    var step = first;
    while (step.pairs.isNotEmpty) {
      final merged = {for (final p in step.pairs) ...p};
      final values = {for (final x in c) x.position: x.value};
      c = [
        for (final x in c) if (!merged.contains(x.position)) x,
        for (final p in step.pairs) (position: next++, value: values[p[0]]! + values[p[1]]! - levy),
      ];
      step = qrMergeStep(c, need, levy, target: 2)!;
      if (step.pairs.isNotEmpty) counts.add(step.pairs.length);
    }
    expect(counts, [4, 2, 1]);
    expect(step.steps, 0);
    final two = (List.of(c)..sort((a, b) => b.value.compareTo(a.value))).take(2);
    expect(two.fold(BigInt.zero, (s, x) => s + x.value) >= need, isTrue, reason: 'two coins now carry the lock');
  });

  test('coins that cannot cover the goal, or are worth no more than a levy, are never merged', () {
    expect(qrMergeStep(coins(List.filled(8, coin)), pi + levy, levy, target: 2), isNull, reason: '2.8 SHE is not pi SHE');
    expect(qrMergeStep(coins(List.filled(5000, levy)), BigInt.from(1000000), levy, target: 2), isNull, reason: 'dust');
    // Levies of more than a thousandth of what is locked: refused rather than paid.
    expect(qrMergeStep(coins(List.filled(3000, BigInt.from(2000))), BigInt.from(2000000), levy, target: 2), isNull);
  });

  test('background merging: nothing at 8 coins or fewer; past that the smallest pairs, never more than half the value', () {
    expect(qrBackgroundMerges(coins(List.filled(8, coin)), levy), isEmpty);
    final nine = qrBackgroundMerges(coins([...List.filled(8, she), coin]), levy);
    expect(nine.length, 1, reason: 'nine coins: one merge brings them to eight');
    expect(nine.single, contains(108), reason: 'the small coin and the next smallest');
    final mixed = coins([coin, coin, coin, coin, she, she, she, she, she, she]);
    final m = qrBackgroundMerges(mixed, levy);
    expect(m.length, 2);
    expect({for (final p in m) ...p}, {100, 101, 102, 103}, reason: 'the four small coins');
    final equal = qrBackgroundMerges(coins(List.filled(12, coin)), levy);
    expect(equal.length, 3, reason: 'four pairs would hold two thirds of the value');
  });

  test('a merge whose levy is more than a thousandth of what it merges is not made by itself', () {
    expect(qrBackgroundMerges(coins(List.filled(12, BigInt.from(400000))), levy), isEmpty);
  });

  test('a coin made at a block is spendable from the anchor after it', () {
    expect(qrSpendableFrom(1042), 1048 + 9);
    expect(qrSpendableFrom(1048), 1048 + 9);
    expect(qrSpendableFrom(1049), 1056 + 9);
  });
}
