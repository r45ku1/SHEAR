// A merge record must be on disk before its body leaves (WH F-N19, F-N25):
// the durable persist returns only once a write that holds the record is done,
// even when a newer persist supersedes it.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

void main() {
  test('a superseded persist still waits for a write that holds its state', () async {
    final dir = Directory.systemTemp.createTempSync('shear-persist-durable-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    session.rememberedMerges = [
      {'key': 'k1', 'state': 'posting', 'inputCommits': <String>['aa']},
    ];
    final durable = session.persistDurable();
    session.darkMode = !session.darkMode; // a later change, persisted on its own
    final later = session.persist();
    await durable;
    final again = ShearSession(store: session.store);
    await again.unlock('test-pass-1');
    expect(again.rememberedMerges.map((m) => m['key']), ['k1'], reason: 'on disk when the durable persist returned');
    await later;
  });

  test('a write that takes long lands before a newer one, and the file keeps the newer state', () async {
    final dir = Directory.systemTemp.createTempSync('shear-persist-late-');
    addTearDown(() {
      debugSessionPersistWriteHook = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    Future<Object?> onDisk() async {
      final s = ShearSession(store: session.store);
      await s.unlock('test-pass-1');
      return s.qrState?['n'];
    }

    final gates = [Completer<void>(), Completer<void>()];
    var begun = 0;
    debugSessionPersistWriteHook = () => gates[begun++].future;
    session.qrState = {'n': 1};
    final older = session.persist();
    while (begun == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    session.qrState = {'n': 2};
    final newer = session.persist();
    gates[1].complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(begun, 1, reason: 'the newer one waits');
    gates[0].complete();
    await older;
    await newer;
    debugSessionPersistWriteHook = null;
    expect(await onDisk(), 2);
  });

  test('WH F-N32 kill: a session that is not sealed refuses at once with session_locked, not after the 30 s wait', () async {
    final dir = Directory.systemTemp.createTempSync('shear-persist-locked-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    final clock = Stopwatch()..start();
    await expectLater(
      session.persistDurable(),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'session_locked')),
    );
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('R12 (CA-R11-1): a session write cut short leaves the last sealed session readable', () async {
    final dir = Directory.systemTemp.createTempSync('shear-session-cut-');
    addTearDown(() {
      debugSessionWriteHook = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final before = session.store.readAsStringSync();
    final who = session.identity!.paymentCode;
    // The writer itself (the session runs it off the UI isolate): a kill or a
    // full disk after the file is opened and before the bytes land.
    debugSessionWriteHook = () => throw const FileSystemException('disk full');
    expect(() => writeSessionFile(session.store.path, <String, dynamic>{'kind': 'cut'}), throwsA(isA<FileSystemException>()));
    debugSessionWriteHook = null;
    expect(session.store.readAsStringSync(), before, reason: 'the old sealed session is untouched');
    final again = ShearSession(store: session.store);
    expect((await again.unlock('test-pass-1')).paymentCode, who);
    expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty, reason: 'no temp file left');
  });

  test('R12 (WH-R11-1, CA-R11-2): setting a password never mints a new identity over a stored wallet', () async {
    final dir = Directory.systemTemp.createTempSync('shear-session-guard-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final first = ShearSession(store: File('${dir.path}/session.json'));
    await first.loadOrCreate();
    await first.setPassword('test-pass-1');
    final before = first.store.readAsStringSync();
    final other = ShearSession(store: first.store);
    await other.loadOrCreate();
    expect(other.hasStoredWallet, isTrue);
    await expectLater(other.setPassword('another-pass-2'), throwsA(isA<StateError>()));
    expect(first.store.readAsStringSync(), before);
  });

  // CA-R13-1: on Windows no file lock holds the seal, so a guarded save checks
  // the file again just before it writes. Another writer's save that lands
  // while this save seals is never written over.
  test('R13 (CA-R13-1): a guarded save refuses when another writer saved the file during its seal', () async {
    final dir = Directory.systemTemp.createTempSync('shear-session-late-guard-');
    addTearDown(() {
      debugSessionPersistWriteHook = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final mine = ShearSession(store: File('${dir.path}/session.json'));
    await mine.loadOrCreate();
    await mine.setPassword('test-pass-1');
    mine.refuseOtherWritersFromNow();
    // The other writer's save: the same wallet, one more stealth key.
    Directory('${dir.path}/other').createSync();
    final otherFile = mine.store.copySync('${dir.path}/other/session.json');
    final other = ShearSession(store: otherFile);
    await other.loadOrCreate();
    await other.unlock('test-pass-1');
    other.rememberedStealth = {...other.rememberedStealth, 'ssa1other': 'k-other'};
    await other.persist();
    final otherBytes = otherFile.readAsBytesSync();
    // It lands after this save's first guard check and its seal, before its write.
    var landed = 0;
    debugSessionPersistWriteHook = () async {
      if (landed++ == 0) mine.store.writeAsBytesSync(otherBytes, flush: true);
    };
    mine.rememberedStealth = {...mine.rememberedStealth, 'ssa1mine': 'k-mine'};
    Object? refused;
    try {
      await mine.persist();
    } catch (e) {
      refused = e;
    }
    debugSessionPersistWriteHook = null;
    expect(landed, 1, reason: 'the other save landed during this save');
    expect(refused, isA<StateError>(), reason: 'the save is refused: $refused');
    expect('$refused', contains(kErrSessionChanged), reason: 'and names why: $refused');
    expect(mine.store.readAsBytesSync(), otherBytes, reason: 'the other writer\'s save is on disk, not written over');
    final again = ShearSession(store: mine.store);
    await again.unlock('test-pass-1');
    expect(again.rememberedStealth.keys, contains('ssa1other'));
    expect(again.rememberedStealth.keys, isNot(contains('ssa1mine')));
  });
}
