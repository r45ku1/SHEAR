// combined-1120 save, owner card 25 Nov, part 5: the save runs off the follow
// path. The isolate that follows the chain does not read or decode the
// session file for a save, and saves that queue up coalesce: only the newest
// state is written, the last state always lands, and a caller that awaits a
// save goes on only once a file holding its state is on disk.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'off-path-pass-1';
const _pw2 = 'off-path-pass-2';

Future<ShearSession> _unlocked(String path, [String pw = _pw]) async {
  final s = ShearSession(store: File(path));
  await s.loadOrCreate();
  await s.unlock(pw);
  return s;
}

/// The height the file on disk holds, opened with the session's kept key
/// (no derivation) or the password.
Future<int> _heightOnDisk(String path, ShearSession s, [String pw = _pw]) async {
  final env = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
  final opened = await ShearLock.openKeeping(env, pw, key: ShearLockKey.fromWire(s.fileKeyForWorker));
  return (opened.plain['sealedHeight'] as num).toInt();
}

void main() {
  late Directory dir;
  late String path;
  var writes = 0;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('shear-off-path-');
    path = '${dir.path}/session.json';
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword(_pw);
    writes = 0;
    debugSessionPersistWriteHook = () async => writes++;
  });
  tearDown(() {
    debugSessionPersistWriteHook = null;
    dir.deleteSync(recursive: true);
  });

  test('the disk copy is read and decoded off the calling isolate', () async {
    final s = await _unlocked(path);
    // Another writer saved the file, so this save has to read and open it.
    final other = await _unlocked(path);
    other.rememberedStealth = {'ssa1other': 'eo'};
    await other.persist();
    debugSessionDiskReadStamp = '';
    final opens = debugSessionDiskCopyOpens;
    await s.persist();
    expect(debugSessionDiskCopyOpens - opens, 1, reason: 'the file was read and opened for this save');
    expect(debugSessionDiskReadStamp, isNotEmpty);
    expect(debugSessionDiskReadStamp, isNot(identityHashCode(Isolate.current).toString()),
        reason: 'the save read and decoded the session file on the isolate that asked for it');
  });

  test('a burst of 10 block saves writes the newest state, not 10 files; every save returns with its state on disk',
      () async {
    final s = await _unlocked(path);
    final landed = <int, int>{};
    final all = <Future<void>>[];
    for (var i = 0; i < 10; i++) {
      s.rememberedSealedHeight = 100 + i;
      all.add(s.persist().then((_) async => landed[i] = await _heightOnDisk(path, s)));
    }
    await Future.wait(all);
    expect(writes, lessThanOrEqualTo(2), reason: 'ten block saves asked at once wrote $writes whole files');
    expect(await _heightOnDisk(path, s), 109, reason: 'the last state is on disk');
    for (var i = 0; i < 10; i++) {
      expect(landed[i], greaterThanOrEqualTo(100 + i), reason: 'save $i returned before a file held its state');
    }
  });

  test('saves asked while a write is in flight become one more write, and the last state lands', () async {
    final s = await _unlocked(path);
    final inFlight = Completer<void>();
    final release = Completer<void>();
    debugSessionPersistWriteHook = () async {
      writes++;
      if (writes == 1) {
        inFlight.complete();
        await release.future;
      }
    };
    s.rememberedSealedHeight = 200;
    final first = s.persist();
    await inFlight.future;
    final rest = <Future<void>>[];
    for (var i = 1; i < 10; i++) {
      s.rememberedSealedHeight = 200 + i;
      rest.add(s.persist());
    }
    release.complete();
    await first;
    expect(await _heightOnDisk(path, s), greaterThanOrEqualTo(200));
    await Future.wait(rest);
    expect(writes, 2, reason: 'nine saves queued behind one write were written as $writes files');
    expect(await _heightOnDisk(path, s), 209);
    expect(ShearSession.debugPersistIdle(File(path)), isTrue);
  });

  test('a save alone is written at once: nothing waits for a later one', () async {
    final s = await _unlocked(path);
    for (var i = 0; i < 4; i++) {
      s.rememberedSealedHeight = 300 + i;
      await s.persist();
      expect(await _heightOnDisk(path, s), 300 + i);
    }
    expect(writes, 4);
  });

  test('the durable save in a burst returns with its state on disk', () async {
    final s = await _unlocked(path);
    s.rememberedSealedHeight = 400;
    unawaited(s.persist());
    s.rememberedSealedHeight = 401;
    final durable = s.persistDurable().then((_) => _heightOnDisk(path, s));
    s.rememberedSealedHeight = 402;
    final last = s.persist();
    expect(await durable, greaterThanOrEqualTo(401));
    await last;
    expect(await _heightOnDisk(path, s), 402);
  });

  test('a write that fails fails the saves it carried, and the next save lands', () async {
    final s = await _unlocked(path);
    final before = await _heightOnDisk(path, s);
    debugSessionPersistWriteHook = () async {
      writes++;
      if (writes == 1) throw StateError('disk_full');
    };
    final errors = <int, Object>{};
    final all = <Future<void>>[];
    for (var i = 0; i < 5; i++) {
      s.rememberedSealedHeight = 500 + i;
      all.add(s.persist().then((_) {}, onError: (Object e) {
        errors[i] = e;
      }));
    }
    await Future.wait(all);
    expect(errors.keys.toSet(), {0, 1, 2, 3, 4}, reason: 'no save of the burst may report a state that is not on disk');
    expect(await _heightOnDisk(path, s), before, reason: 'the failed write left the old file whole');
    s.rememberedSealedHeight = 510;
    await s.persist();
    expect(await _heightOnDisk(path, s), 510);
  });

  test('a password change in a burst is its own write: saves around it land, the file opens with the new password',
      () async {
    final s = await _unlocked(path);
    s.rememberedSealedHeight = 600;
    final a = s.persist();
    s.rememberedSealedHeight = 601;
    final b = s.persist();
    final change = s.setPassword(_pw2, confirm: _pw2);
    s.rememberedSealedHeight = 602;
    final c = s.persist();
    s.rememberedSealedHeight = 603;
    final d = s.persist();
    await Future.wait([a, b, change, c, d]);
    expect(s.password, _pw2);
    expect(await _heightOnDisk(path, s, _pw2), 603);
    final again = await _unlocked(path, _pw2);
    expect(again.rememberedSealedHeight, 603);
    // A save ahead of a password change is never carried by a later one: the
    // two before it are each written, then the change, then one write for
    // the two after it.
    expect(writes, 4);
  });

  test('a save is never carried by a newer save asked in another zone: it is written in its own turn', () async {
    // A widget test asks saves from two zones: the real one (runAsync) and a
    // fake-async one that only moves when the test pumps it. A save awaited
    // in the first must not wait for a save whose zone is not running.
    final s = await _unlocked(path);
    final inFlight = Completer<void>();
    final release = Completer<void>();
    debugSessionPersistWriteHook = () async {
      writes++;
      if (writes == 1) {
        inFlight.complete();
        await release.future;
      }
    };
    s.rememberedSealedHeight = 700;
    final first = s.persist();
    await inFlight.future;
    s.rememberedSealedHeight = 701;
    final mine = s.persist();
    // A zone whose microtasks run only when the test runs them.
    final parked = <void Function()>[];
    Future<void>? theirs;
    runZoned(
      () {
        s.rememberedSealedHeight = 702;
        theirs = s.persist();
      },
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (self, parent, zone, f) => parked.add(zone.bindCallback(f)),
      ),
    );
    release.complete();
    await first;
    await mine.timeout(const Duration(seconds: 20),
        onTimeout: () => fail('the save waited for a newer save asked in a zone that is not running'));
    expect(await _heightOnDisk(path, s), greaterThanOrEqualTo(701));
    // Once the other zone runs, its save lands too: the last state is on disk.
    var done = false;
    unawaited(theirs!.then((_) => done = true));
    final until = DateTime.now().add(const Duration(seconds: 20));
    while (!done && DateTime.now().isBefore(until)) {
      while (parked.isNotEmpty) {
        parked.removeAt(0)();
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done, isTrue);
    expect(await _heightOnDisk(path, s), 702);
  });

  test('a session that has saved still unlocks again and can still be copied to the isolate that reads its file',
      () async {
    final s = await _unlocked(path);
    final address = s.identity!.address;
    for (var i = 0; i < 3; i++) {
      s.rememberedSealedHeight = 800 + i;
      unawaited(s.persist());
    }
    s.rememberedSealedHeight = 803;
    await s.persist();
    // Lock, then unlock, in one run of the app: the same session object
    // opens its file again.
    final id = await s.unlock(_pw).timeout(const Duration(seconds: 30));
    expect(id.address, address);
    expect(s.rememberedSealedHeight, 803);
    // loadOrCreate and unlock read the file in Isolate.run from closures that
    // reach the session, so the session object must stay sendable.
    expect(await Isolate.run(() => s.store.path), path);
    s.rememberedSealedHeight = 804;
    await s.persist();
    expect(await _heightOnDisk(path, s), 804);
  });

  test('two sessions on one file keep their turns: each one\'s newest state is written, neither is dropped', () async {
    final s1 = await _unlocked(path);
    final s2 = await _unlocked(path);
    final all = <Future<void>>[];
    for (var i = 0; i < 4; i++) {
      s1.rememberedStealth = {...s1.rememberedStealth, 'ssa1a$i': 'a$i'};
      all.add(s1.persist());
      s2.rememberedStealth = {...s2.rememberedStealth, 'ssa1b$i': 'b$i'};
      all.add(s2.persist());
    }
    await Future.wait(all);
    final env = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
    final stealth = (await ShearLock.open(env, _pw))['stealth'] as Map;
    expect(stealth.keys.toSet(), {for (var i = 0; i < 4; i++) ...['ssa1a$i', 'ssa1b$i']});
  });
}
