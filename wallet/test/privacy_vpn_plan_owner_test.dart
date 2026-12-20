// The Privacy VPN vortice's billing plan is written by one process only (wallet lane, round 2,
// MEDIUM-4): the one that holds the lock beside the wallet file. Every other save of the same
// file keeps the plan that is on disk, so a second window can neither pay nor wipe out a
// payment the first one has kept but the node has not counted yet.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

Directory _dir(String label) {
  final dir = Directory.systemTemp.createTempSync(label);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

void main() {
  test('one owner at a time, and a save that does not own the plan keeps the one on disk', () async {
    final path = '${_dir('vpn-plan-owner-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    addTearDown(b.releasePrivacyVpn);

    expect(await a.claimPrivacyVpn(), isTrue);
    expect(await b.claimPrivacyVpn(), isFalse, reason: 'another holder of the file pays');
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '10', 'pending': {'value': 10}});

    b.privacyVpnPlan = {'secret': 'cd' * 32, 'spent': '0'}; // stale: what b loaded or made up
    b.darkMode = !b.darkMode; // an unrelated change b saves
    await b.persistDurable();
    expect(b.privacyVpnPlan?['secret'], 'ab' * 32, reason: 'b now holds the plan on disk');

    final c = ShearSession(store: File(path));
    await c.loadOrCreate();
    await c.unlock('test-pass-1');
    expect(c.privacyVpnPlan?['secret'], 'ab' * 32);
    expect(c.privacyVpnPlan?['pending'], {'value': 10}, reason: 'the kept payment survives the other save');
    expect(c.darkMode, b.darkMode, reason: 'b\'s own change was saved');

    // Once a lets go, b can own it, and starts from the plan on disk.
    a.releasePrivacyVpn();
    a.privacyVpnPlan = {'secret': 'ef' * 32};
    expect(await b.claimPrivacyVpn(), isTrue);
    expect(b.privacyVpnPlan?['secret'], 'ab' * 32);
    await a.persistDurable();
    final d = ShearSession(store: File(path));
    await d.loadOrCreate();
    await d.unlock('test-pass-1');
    expect(d.privacyVpnPlan?['secret'], 'ab' * 32, reason: 'a no longer owns it: its save kept the disk copy');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a plan that is not saved leaves the session as it was, and only the owner may save one', () async {
    final path = '${_dir('vpn-plan-save-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await expectLater(a.savePrivacyVpnPlan({'secret': 'ab' * 32}), throwsA(isA<StateError>()));
    expect(a.privacyVpnPlan, isNull, reason: 'not the owner: nothing changed');
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32});
    debugSessionPersistWriteHook = () async => throw StateError('disk full');
    addTearDown(() => debugSessionPersistWriteHook = null);
    await expectLater(a.savePrivacyVpnPlan({'secret': 'cd' * 32}), throwsA(isA<StateError>()));
    debugSessionPersistWriteHook = null;
    expect(a.privacyVpnPlan?['secret'], 'ab' * 32, reason: 'the write failed, so the field is as it was');
    a.darkMode = !a.darkMode;
    await a.persistDurable(); // a later unrelated save does not write the plan that never was
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    expect(b.privacyVpnPlan?['secret'], 'ab' * 32);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
