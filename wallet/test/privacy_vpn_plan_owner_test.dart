// The Privacy VPN vortice's billing plan is written by one process only: the one that holds
// the lock beside the wallet file. Every other save of the same
// file keeps the plan that is on disk, so a second window can neither pay nor wipe out a
// payment the first one has kept but the node has not counted yet.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';

/// The paying window, in its own isolate (its own save queue, as another process has): it
/// claims the plan, says so, then on "go" saves a new plan and says when it is on disk.
Future<void> _payingWindow(List<Object?> args) async {
  final out = args[0]! as SendPort;
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  final a = ShearSession(store: File(args[1]! as String));
  await a.loadOrCreate();
  await a.unlock(args[2]! as String);
  out.send(await a.claimPrivacyVpn());
  await inbox.first;
  await a.savePrivacyVpnPlan({'secret': 'cd' * 32, 'spent': '20', 'pending': {'value': 20}});
  out.send('saved');
  a.releasePrivacyVpn();
  inbox.close();
}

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

  test('a save by the other window never lands over a plan the paying window wrote meanwhile', () async {
    // The other window reads the plan on disk, then the paying window writes a new one, then
    // the other window writes: under the file lock the paying window waits for it, so the
    // file ends with the paying window's plan. Without the lock (as Windows had none) the
    // stale plan the other window read would land last.
    final path = '${_dir('vpn-plan-race-').path}/session.json';
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword('test-pass-1');
    expect(await first.claimPrivacyVpn(), isTrue);
    await first.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '10'});
    first.releasePrivacyVpn();
    final other = ShearSession(store: File(path));
    await other.loadOrCreate();
    await other.unlock('test-pass-1');

    final from = ReceivePort();
    addTearDown(from.close);
    final said = StreamIterator(from);
    await Isolate.spawn(_payingWindow, [from.sendPort, path, 'test-pass-1']);
    expect(await said.moveNext(), isTrue);
    final toPayer = said.current as SendPort;
    expect(await said.moveNext(), isTrue);
    expect(said.current, isTrue, reason: 'the paying window claims the plan');

    var once = true;
    debugSessionPersistWriteHook = () async {
      if (!once) return;
      once = false;
      toPayer.send('go'); // the paying window saves now, while this save is between its read and its write
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    };
    addTearDown(() => debugSessionPersistWriteHook = null);
    other.darkMode = !other.darkMode;
    await other.persistDurable();
    debugSessionPersistWriteHook = null;
    expect(await said.moveNext().timeout(const Duration(seconds: 90)), isTrue);
    expect(said.current, 'saved');

    final back = ShearSession(store: File(path));
    await back.loadOrCreate();
    await back.unlock('test-pass-1');
    expect(back.privacyVpnPlan?['secret'], 'cd' * 32, reason: 'the paying window\'s plan, not the stale one');
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a save asked while the claim is being written never writes its stale plan as the owner', () async {
    final path = '${_dir('vpn-plan-claim-').path}/session.json';
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword('test-pass-1');
    expect(await first.claimPrivacyVpn(), isTrue);
    await first.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '10', 'pending': {'value': 10}});
    first.releasePrivacyVpn();

    final w = ShearSession(store: File(path));
    await w.loadOrCreate();
    await w.unlock('test-pass-1');
    addTearDown(w.releasePrivacyVpn);
    w.privacyVpnPlan = {'secret': 'cd' * 32, 'spent': '0'}; // stale: what w held before it claimed

    // The claim's own write pauses just before it lands; meanwhile w asks another save.
    final paused = Completer<void>();
    final go = Completer<void>();
    var hooks = 0;
    debugSessionPersistWriteHook = () async {
      if (hooks++ == 0) {
        paused.complete();
        await go.future;
      }
    };
    addTearDown(() => debugSessionPersistWriteHook = null);
    final claimed = w.claimPrivacyVpn();
    await paused.future;
    w.darkMode = !w.darkMode;
    final other = w.persistDurable(); // its snapshot holds the stale plan
    go.complete();
    expect(await claimed, isTrue);
    await other;
    debugSessionPersistWriteHook = null;

    final read = ShearSession(store: File(path));
    await read.loadOrCreate();
    await read.unlock('test-pass-1');
    expect(read.privacyVpnPlan?['secret'], 'ab' * 32, reason: 'the stale plan never landed as the owner\'s');
    expect(read.privacyVpnPlan?['pending'], {'value': 10}, reason: 'the kept payment survives');
    expect(w.privacyVpnPlan?['secret'], 'ab' * 32, reason: 'the owner holds the plan it claimed');
    expect(read.darkMode, w.darkMode, reason: 'the other save\'s own change landed');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a plan whose write took it before the plan was let go is on disk and said saved', () async {
    final path = '${_dir('vpn-plan-late-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '10'});
    final paused = Completer<void>();
    final go = Completer<void>();
    debugSessionPersistWriteHook = () async {
      if (!paused.isCompleted) paused.complete();
      await go.future;
    };
    addTearDown(() => debugSessionPersistWriteHook = null);
    final saving = a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '30', 'pending': {'value': 20}});
    await paused.future; // sealed with this plan, not yet written
    a.releasePrivacyVpn();
    go.complete();
    await saving; // it landed: said saved, so its opening is handed in, never stranded
    debugSessionPersistWriteHook = null;
    final read = ShearSession(store: File(path));
    await read.loadOrCreate();
    await read.unlock('test-pass-1');
    expect(read.privacyVpnPlan?['spent'], '30');
    expect(read.privacyVpnPlan?['pending'], {'value': 20});
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a window that does not pay reads the plan on disk as it is now', () async {
    final path = '${_dir('vpn-plan-read-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '40'});
    expect(b.privacyVpnPlan?['spent'], isNot('40'), reason: 'b read the file before');
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '40');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a read while a save holds the lock waits for nothing and keeps the figures last seen', () async {
    final path = '${_dir('vpn-plan-busy-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '40'});
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '40');
    final inWrite = Completer<void>();
    final go = Completer<void>();
    final file = File(path);
    debugSessionPersistWriteHook = () async {
      // Mid-write, under the lock: the file torn for a while, as a replace seen half way is.
      final whole = file.readAsBytesSync();
      file.writeAsStringSync('{"kind":');
      if (!inWrite.isCompleted) inWrite.complete();
      await go.future;
      file.writeAsBytesSync(whole, flush: true);
    };
    addTearDown(() => debugSessionPersistWriteHook = null);
    final saving = a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '50'});
    await inWrite.future; // a's save holds the lock now, mid-write
    final clock = Stopwatch()..start();
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '40', reason: 'not read beside the write');
    expect(clock.elapsed, lessThan(const Duration(seconds: 2)), reason: 'the lock is only tried');
    go.complete();
    await saving;
    debugSessionPersistWriteHook = null;
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '50');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('figures read before this window paid are never shown again after it lets go', () async {
    final path = '${_dir('vpn-plan-stale-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    addTearDown(b.releasePrivacyVpn);
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '40'});
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '40'); // b, not paying, sees 40
    a.releasePrivacyVpn();
    expect(await b.claimPrivacyVpn(), isTrue);
    await b.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '60'}); // b pays: 60
    b.releasePrivacyVpn();
    expect(await a.claimPrivacyVpn(), isTrue);
    final inWrite = Completer<void>();
    final go = Completer<void>();
    debugSessionPersistWriteHook = () async {
      if (!inWrite.isCompleted) inWrite.complete();
      await go.future;
    };
    addTearDown(() => debugSessionPersistWriteHook = null);
    final saving = a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '70'});
    await inWrite.future; // the lock is busy for b's next read
    expect(await b.privacyVpnPlanOnDisk(), isNull, reason: 'never the 40 read before b paid 60: b keeps its own');
    go.complete();
    await saving;
    debugSessionPersistWriteHook = null;
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '70');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('figures still being read when this window forgets what it read are not shown', () async {
    final path = '${_dir('vpn-plan-late-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '40'});
    final late = b.privacyVpnPlanOnDisk(); // read off this isolate: no answer before the next turn
    b.releasePrivacyVpn(); // as after a time of paying
    expect(await late, isNull);
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '40', reason: 'asked anew, it is read anew');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a file that has not changed is not opened again; a save is opened once', () async {
    final path = '${_dir('vpn-plan-mark-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '40'});
    final o0 = ShearSession.debugPlanOnDiskOpens;
    for (var i = 0; i < 3; i++) {
      expect((await b.privacyVpnPlanOnDisk())?['spent'], '40');
    }
    expect(ShearSession.debugPlanOnDiskOpens, o0 + 1, reason: 'three polls of one file: one open');
    for (var i = 0; i < 3; i++) {
      // As a round of a window that does not pay goes: it tries the claim first, and fails.
      expect(await b.claimPrivacyVpn(), isFalse);
      expect((await b.privacyVpnPlanOnDisk())?['spent'], '40');
    }
    expect(ShearSession.debugPlanOnDiskOpens, o0 + 1, reason: 'a claim that fails forgets nothing: still one open');
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '50'});
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '50');
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '50');
    expect(ShearSession.debugPlanOnDiskOpens, o0 + 2, reason: 'one save: one more open');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a file sealed under another password is not opened, and nothing is derived for it', () async {
    final path = '${_dir('vpn-plan-repass-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '40'});
    expect((await b.privacyVpnPlanOnDisk())?['spent'], '40');
    await a.setPassword('test-pass-2'); // a new salt and key, in the paying window
    final d0 = ShearLock.debugDerivations;
    final o0 = ShearSession.debugPlanOnDiskOpens; // the open (and any derivation) runs off this isolate
    for (var i = 0; i < 3; i++) {
      expect(await b.privacyVpnPlanOnDisk(), isNull, reason: 'b cannot open it with its kept key');
    }
    expect(ShearLock.debugDerivations, d0, reason: 'no key is derived on a poll');
    expect(ShearSession.debugPlanOnDiskOpens, o0, reason: 'nothing is opened that the kept key does not open');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a plan whose write lands after the plan was let go is said not saved', () async {
    final path = '${_dir('vpn-plan-release-').path}/session.json';
    final a = ShearSession(store: File(path));
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    addTearDown(a.releasePrivacyVpn);
    expect(await a.claimPrivacyVpn(), isTrue);
    await a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '10'});
    // The save is asked as the owner, and the plan is let go before its turn comes: the
    // write keeps the disk's plan, and the caller is told the plan is not saved (so it never
    // hands in a payment whose opening is not kept).
    final saving = a.savePrivacyVpnPlan({'secret': 'ab' * 32, 'spent': '30', 'pending': {'value': 20}});
    a.releasePrivacyVpn(); // the tab closes while its save waits for its turn
    await expectLater(saving, throwsA(isA<StateError>()));
    final read = ShearSession(store: File(path));
    await read.loadOrCreate();
    await read.unlock('test-pass-1');
    expect(read.privacyVpnPlan?['spent'], '10', reason: 'the disk kept the plan the owner had saved');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
