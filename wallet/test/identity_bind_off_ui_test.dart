// The key work of the old chain that an unlock needs (ShearLedger.bindIdentity) is done off the window's thread:
// the bind takes what was worked out for this very identity, and what it then holds is what it derives itself.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

List<Object?> _held(ShearLedger l, ShearIdentity id) => [
      l.spendPub,
      l.admitBase,
      l.spendSeed,
      l.viewSecret,
      l.miningDest(id.address, paymentCode: id.paymentCode),
      l.exportStealthDests(),
      l.exportedDests(),
      id.paymentCodeFull,
    ];

ShearIdentity _again(ShearIdentity id) => ShearIdentity.fromJson(id.toJson());

void main() {
  test('nothing is derived in the bind that follows, and it holds the same', () async {
    final id = createIdentity(), plain = _again(id);
    await prepareIdentityBind(id);
    int derived() => debugIdentityBindsDone + debugPaymentCodeFullDerives + debugOwnPaymentCodeDerives + debugLockPortalNameDerives + debugMiningPayDerives;
    final before = derived();
    final l = ShearLedger()..bindIdentity(id);
    final held = _held(l, id);
    expect(derived() - before, 0);
    // Only now, so that it leaves nothing for the bind above.
    expect(held, _held(ShearLedger()..bindIdentity(plain), plain));
    expect(held.where((v) => v == null), isEmpty, reason: 'control');
  });

  test('it is taken once, and never by another identity', () async {
    final id = createIdentity(), other = createIdentity();
    await prepareIdentityBind(id);
    var binds = debugIdentityBindsDone;
    final l = ShearLedger()..bindIdentity(other);
    expect(debugIdentityBindsDone - binds, 1);
    expect(_held(l, other), _held(ShearLedger()..bindIdentity(_again(other)), _again(other)));
    binds = debugIdentityBindsDone;
    ShearLedger().bindIdentity(id);
    expect(debugIdentityBindsDone - binds, 1, reason: 'the other bind let it go');
  });

  test('the app does it as the wallet is entered', () {
    final main = File('lib/main.dart').readAsStringSync();
    expect(main.indexOf('await prepareIdentityBind(entering);'), allOf(greaterThan(0), lessThan(main.indexOf('ledger.bindIdentity(entering);'))));
  });
}
