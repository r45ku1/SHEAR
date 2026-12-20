import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/pool_self_check.dart';
import 'package:shear_wallet/pool_setting.dart';
import 'package:shear_wallet/shear_request_guard.dart';

void main() {
  test('the check asks only the host set, with no path, query or dest of the typed address', () async {
    expect(myPoolBase('https://pool.example/secret?dest=ssa1leak'), isNull, reason: 'a path or query is not a pool address');
    final bases = <String>[];
    final bodies = <Map<String, dynamic>>[];
    final check = await loadPoolSelfCheck(
      poolAddress: 'https://pool.example',
      askRemoteConsent: () async => true,
      postFor: (base) {
        bases.add(base);
        return (MinerStatsConsent c, String route, Map<String, dynamic> body, {String? session}) async {
          bodies.add(body);
          return {'ok': true, 'challenge': 'ab' * 32, 'poolHost': 'pool.example', 'poolFee': '1%'};
        };
      },
    );
    expect(bases, ['https://pool.example']);
    expect(bodies.single.keys.toList(), ['tag']);
    expect(bodies.single.toString().contains('ssa1'), isFalse);
    expect(check.wording, 'Pool verified as pool.example. Pool fee 1%.');
    expect(check.fee, '1%');
  });

  testWidgets('My pool sends nothing until Check, then shows what the pool proved', (tester) async {
    final asked = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MyPoolSetting(
          initialAddress: '',
          askRemoteConsent: () async => true,
          postFor: (base) {
            asked.add(base);
            return (MinerStatsConsent c, String route, Map<String, dynamic> body, {String? session}) async =>
                {'ok': true, 'challenge': 'ab' * 32, 'poolHost': 'other.example', 'poolFee': '1%'};
          },
        ),
      ),
    ));
    expect(find.text('Pool not set'), findsOneWidget);
    expect(asked, isEmpty);

    await tester.enterText(find.byKey(const Key('my-pool-address')), 'https://pool.example');
    await tester.tap(find.byKey(const Key('my-pool-check')));
    await tester.pumpAndSettle();
    expect(asked, ['https://pool.example']);
    expect(find.text('This pool did not prove it is pool.example.'), findsOneWidget);
  });
}
