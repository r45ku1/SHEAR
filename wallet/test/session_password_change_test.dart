// Changing the password of an opened wallet (Closure Change password, and
// `shear password --old-password-file`) reseals shewall on disk under the
// new password. The save after the change still opens the file on disk with
// the password that sealed it; the new one then opens the wallet and the old
// one does not.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_session.dart';

const _old = 'correct-horse';
const _new = 'battery-staple-9';

Future<String?> _opens(String path, String pw) async {
  final s = ShearSession(store: File(path));
  await s.loadOrCreate();
  try {
    return (await s.unlock(pw)).address;
  } on FormatException {
    return null;
  }
}

void main() {
  test('an opened wallet changes its password: the new one opens the file, the old one no longer does', () async {
    final dir = Directory.systemTemp.createTempSync('shear-pw-change-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_old);
    s.rememberedStealth = {...s.rememberedStealth, 'ssa1keep': 'k1'};
    await s.persist();
    final addr = s.identity!.address;

    await s.setPassword(_new, confirm: _new);
    expect(s.password, _new);
    expect(await _opens(path, _new), addr, reason: 'the file on disk is sealed with the new password');
    expect(await _opens(path, _old), isNull, reason: 'the old password no longer opens it');

    // A later save still lands and keeps what was on disk.
    s.rememberedStealth = {...s.rememberedStealth, 'ssa1later': 'k2'};
    await s.persist();
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock(_new);
    expect(again.rememberedStealth.keys, containsAll(['ssa1keep', 'ssa1later']));
  });

  test('shear password --old-password-file reseals the stored wallet under the new password', () async {
    final dir = Directory.systemTemp.createTempSync('shear-pw-change-cli-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_old);
    final addr = s.identity!.address;
    File('${dir.path}/old.txt').writeAsStringSync(_old);
    File('${dir.path}/new.txt').writeAsStringSync(_new);
    final err = StringBuffer();
    final code = await runShearCli([
      'password',
      '--store',
      path,
      '--old-password-file',
      '${dir.path}/old.txt',
      '--password-file',
      '${dir.path}/new.txt',
      '--confirm-file',
      '${dir.path}/new.txt',
    ], stdout: StringBuffer(), stderr: err);
    expect(code, 0, reason: err.toString());
    expect(await _opens(path, _new), addr);
    expect(await _opens(path, _old), isNull);
  });

  test('W21: a reseal that fails keeps disk and memory on the old password, including a save queued during it',
      () async {
    final dir = Directory.systemTemp.createTempSync('shear-pw-fail-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_old);
    final addr = s.identity!.address;
    var failNext = true;
    debugSessionPersistWriteHook = () async {
      if (!failNext) return;
      failNext = false;
      throw const FileSystemException('one failed write');
    };
    addTearDown(() => debugSessionPersistWriteHook = null);

    final change = s.setPassword(_new, confirm: _new);
    // The 15 s follow save lands while the change is still sealing.
    final queued = s.persist();
    await expectLater(change, throwsA(isA<FileSystemException>()), reason: 'the reseal save failed');
    await queued;
    expect(s.password, _old, reason: 'memory stays on the password the user was told is current');
    expect(await _opens(path, _old), addr, reason: 'the disk stays on the old password');
    expect(await _opens(path, _new), isNull, reason: 'the queued save did not seal with the new one');
    // Every later save still lands.
    s.rememberedStealth = {...s.rememberedStealth, 'ssa1after': 'k3'};
    await s.persist();
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock(_old);
    expect(again.rememberedStealth.keys, contains('ssa1after'));
  });

  test('X3 (WH4-P2-1): a reseal that fails keeps disk and memory on the old password when a save was queued before it',
      () async {
    final dir = Directory.systemTemp.createTempSync('shear-pw-before-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_old);
    final addr = s.identity!.address;
    // Write 1 (P0) is held at the hook; write 2 (P1, queued before the
    // change) passes; write 3 (the reseal) fails once.
    final hold = Completer<void>();
    var writes = 0;
    debugSessionPersistWriteHook = () async {
      writes += 1;
      if (writes == 1) await hold.future;
      if (writes == 3) throw const FileSystemException('the reseal write failed');
    };
    addTearDown(() => debugSessionPersistWriteHook = null);

    final p0 = s.persist();
    // P0 reaches the hook before anything else is queued.
    for (var i = 0; i < 6000 && writes < 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(writes, 1, reason: 'P0 is writing');
    final p1 = s.persist();
    final change = s.setPassword(_new, confirm: _new);
    hold.complete();
    await p0;
    await p1;
    await expectLater(change, throwsA(isA<FileSystemException>()), reason: 'the reseal save failed');
    expect(writes, 3);
    expect(s.password, _old, reason: 'memory stays on the password the user was told is current');
    expect(await _opens(path, _old), addr, reason: 'the save queued before the change sealed with the old password');
    expect(await _opens(path, _new), isNull, reason: 'nothing on disk is sealed with the new one');
    // Every later save still lands, under the old password.
    s.rememberedStealth = {...s.rememberedStealth, 'ssa1x3': 'k3'};
    await s.persist();
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock(_old);
    expect(again.rememberedStealth.keys, contains('ssa1x3'));
  });

  test('X3: a reseal that lands after a save queued before it leaves the disk and memory on the new password', () async {
    final dir = Directory.systemTemp.createTempSync('shear-pw-before-ok-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_old);
    final addr = s.identity!.address;
    final hold = Completer<void>();
    var writes = 0;
    debugSessionPersistWriteHook = () async {
      writes += 1;
      if (writes == 1) await hold.future;
    };
    addTearDown(() => debugSessionPersistWriteHook = null);
    final p0 = s.persist();
    for (var i = 0; i < 6000 && writes < 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final p1 = s.persist();
    final change = s.setPassword(_new, confirm: _new);
    final after = s.persist();
    hold.complete();
    await p0;
    await p1;
    await change;
    await after;
    expect(s.password, _new);
    expect(await _opens(path, _new), addr);
    expect(await _opens(path, _old), isNull);
  });
}
