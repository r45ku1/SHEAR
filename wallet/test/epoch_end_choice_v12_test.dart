import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/reserve_epoch_end.dart';

void main() {
  testWidgets('the epoch-end screen asks and does not choose by itself', (tester) async {
    var locks = 0;
    var withdraws = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ReserveEpochEndChoice(
          walletPassword: 'test-pass-1',
          onLock: () => locks += 1,
          onWithdraw: () => withdraws += 1,
        ),
      ),
    ));
    expect(find.text('Lock full funds for another epoch?'), findsOneWidget);
    expect(find.text('Withdraw all?'), findsOneWidget);
    expect(find.textContaining('Nothing is locked unless you confirm'), findsOneWidget);
    expect(find.textContaining('Nothing is sent unless you confirm'), findsOneWidget);
    expect(locks, 0);
    expect(withdraws, 0);

    await tester.tap(find.byKey(const Key('reserve-epoch-end-lock')));
    await tester.pump();
    expect(locks, 0);
    await tester.enterText(find.byKey(const Key('reserve-epoch-end-pass-1')), 'test-pass-1');
    await tester.enterText(find.byKey(const Key('reserve-epoch-end-pass-2')), 'nope');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('reserve-epoch-end-lock-confirm'))).onPressed,
      isNull,
    );
    await tester.enterText(find.byKey(const Key('reserve-epoch-end-pass-2')), 'test-pass-1');
    await tester.pump();
    await tester.tap(find.byKey(const Key('reserve-epoch-end-lock-confirm')));
    await tester.pump();
    expect(locks, 1);
    expect(withdraws, 0);

    await tester.tap(find.byKey(const Key('reserve-epoch-end-withdraw')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('reserve-epoch-end-withdraw-pass')), 'test-pass-1');
    await tester.pump();
    expect(withdraws, 0);
    await tester.tap(find.byKey(const Key('reserve-epoch-end-withdraw-confirm')));
    await tester.pump();
    expect(withdraws, 1);
    expect(locks, 1);
  });
}
