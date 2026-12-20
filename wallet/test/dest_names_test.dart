// LAG-6 spend worker: a background merge round held the caller isolate for
// about 170 ms registering this wallet's names with its node client after
// taking one new change dest: _registerWalletNames recomputes every name of
// every dest and of every reserve portal. One new dest adds its own names
// only. The names the request guard refuses must be exactly the full set.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  test('LAG-6: new change dests register their own names, and the set equals a full recompute', () {
    final id = createIdentity();
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:9');
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    final full0 = debugFullNamesRecomputes;
    for (var i = 0; i < 6; i++) {
      ledger.allocateChangeDest(id.address, paymentCode: id.paymentCode);
    }
    expect(debugFullNamesRecomputes - full0, 0, reason: 'no full recompute per new dest');
    final want = ledger.walletIdentifiersForTest();
    expect(pool.identifiersForTest.toSet(), want.ids.toSet(), reason: 'the refused names are the full set');
    expect(pool.publishedForTest, want.published.map((e) => e.toLowerCase()).toSet());
  });
}
