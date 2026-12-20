// W28 (Supply round 3 P3-3): the Spendable figure, the planner's max, the
// pool rows and every send read one gate. While the checkpoint walk below
// the pin runs, none of them is ready: Spendable says syncing and nothing is
// planned, so the figure never offers what a send then refuses.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/she.dart';

void main() {
  for (final proof in [false, true]) {
    test('W28: while the checkpoint walk runs, Spendable is not a figure and nothing is planned (body proof: $proof)',
        () async {
      final book = SealedBook.fund([2 * kUnitsPerShe]);
      addTearDown(book.pool.close);
      final l = book.ledger;
      final frame = book.id.address;
      final code = book.id.paymentCode;
      if (proof) {
        for (final n in l.notes) {
          n['bodyProven'] = true;
        }
        l.restoreBodyScan(required: true, scanTo: l.bookTip, leaves: const <String, List<String>>{});
      }
      expect(l.spendableFigureReady(frame, paymentCode: code), isTrue, reason: 'the book is read and at the tip');
      expect(l.plannerSelectableNanos(frame, paymentCode: code), greaterThan(BigInt.zero));

      l.debugBelowPinWalkForTest(3, 5);
      expect(l.spendableFigureReady(frame, paymentCode: code), isFalse,
          reason: 'the walk at 3/5: Spendable says syncing');
      expect(l.plannerSelectableNanos(frame, paymentCode: code), BigInt.zero, reason: 'Max offers nothing');
      await expectLater(
        l.sendSpendableSum(
          from: book.from,
          to: book.from,
          nanos: she('0.5'),
          restFrame: frame,
          paymentCode: code,
          spendSeed: book.seed,
          allowPublicHttp: true,
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'message', l.fundsRefusal(she('0.5')).message)),
      );
      expect(book.pool.posts, isEmpty);

      l.debugBelowPinWalkForTest(5, 5);
      expect(l.spendableFigureReady(frame, paymentCode: code), isTrue, reason: 'the walk is done');
    });
  }
}
