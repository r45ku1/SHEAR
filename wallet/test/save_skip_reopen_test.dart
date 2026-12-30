// combined-1120 save, owner card 25 Nov, part 3: a save does not open the
// disk copy again when the file on disk is the one this session last wrote.
// The open exists to join stealth dests another writer put in the file (a
// dest that exists only there must never be dropped), so: a file another
// process wrote is still opened and joined, a dest joined once stays in every
// later save, and a file of another identity still refuses the save.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'skip-reopen-pass-1';

Future<ShearSession> _unlocked(String path) async {
  final s = ShearSession(store: File(path));
  await s.loadOrCreate();
  await s.unlock(_pw);
  return s;
}

Future<Map<String, dynamic>> _onDisk(String path) async {
  final env = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
  return ShearLock.open(env, _pw);
}

Future<int> _opensOf(Future<void> Function() save) async {
  final before = debugSessionDiskCopyOpens;
  await save();
  return debugSessionDiskCopyOpens - before;
}

void main() {
  late Directory dir;
  late String path;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('shear-skip-reopen-');
    path = '${dir.path}/session.json';
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword(_pw);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('after its first save a session does not open its own file again: 0 opens over 6 block saves', () async {
    final s = await _unlocked(path);
    s.rememberedSealedHeight = 100;
    await s.persist();
    var opens = 0;
    for (var i = 1; i <= 6; i++) {
      s.rememberedSealedHeight = 100 + i;
      opens += await _opensOf(s.persist);
    }
    expect(opens, 0, reason: 'each save opened the file this session itself wrote');
    expect((await _onDisk(path))['sealedHeight'], 106);
  });

  test('nor does its first save open again the file it was opened from, unless another wallet wrote it meanwhile', () async {
    final s = await _unlocked(path);
    s.rememberedStealth = {'ssa1mine0': 'e0'};
    await s.persist();
    final again = await _unlocked(path);
    again.rememberedSealedHeight = 7;
    expect(await _opensOf(again.persist), 0, reason: 'the first save read and opened the whole file it was opened from');
    expect((await _onDisk(path))['stealth'], {'ssa1mine0': 'e0'});
    expect((await _onDisk(path))['sealedHeight'], 7);

    final late = await _unlocked(path), other = await _unlocked(path);
    other.rememberedStealth = {...other.rememberedStealth, 'ssa1other': 'eo'};
    await other.persist();
    expect(await _opensOf(late.persist), 1, reason: 'the file is not the one it was opened from');
    expect((await _onDisk(path))['stealth'], {'ssa1mine0': 'e0', 'ssa1other': 'eo'});
  });

  test('a file another process wrote is opened, its stealth dests are joined, and they stay in every later save',
      () async {
    final s = await _unlocked(path);
    s.rememberedStealth = {'ssa1mine0': 'e0'};
    await s.persist();
    expect(await _opensOf(s.persist), 0);

    // Another process (its own session object) saves a dest this one has never seen.
    final other = await _unlocked(path);
    other.rememberedStealth = {...other.rememberedStealth, 'ssa1other': 'eo'};
    await other.persist();

    s.rememberedStealth = {...s.rememberedStealth, 'ssa1mine1': 'e1'};
    expect(await _opensOf(s.persist), 1, reason: 'the file is not this session\'s write: it is opened');
    expect((await _onDisk(path))['stealth'], {'ssa1mine0': 'e0', 'ssa1other': 'eo', 'ssa1mine1': 'e1'});

    // The next saves skip the open; the dest that exists only on disk is still written.
    for (var i = 2; i < 5; i++) {
      s.rememberedStealth = {...s.rememberedStealth, 'ssa1mine$i': 'e$i'};
      expect(await _opensOf(s.persist), 0);
      final stealth = (await _onDisk(path))['stealth'] as Map;
      expect(stealth['ssa1other'], 'eo', reason: 'save $i dropped a dest that only the file held');
      expect(stealth['ssa1mine$i'], 'e$i');
    }
    expect(s.rememberedStealth.containsKey('ssa1other'), isFalse, reason: 'the session itself never learned it');
  });

  test('another writer\'s save of the same length is still seen: the file is opened, not taken for our own', () async {
    final s = await _unlocked(path);
    await s.persist();
    final length = File(path).lengthSync();
    // The same content sealed by another process: the same length, its own nonce and tag.
    final other = await _unlocked(path);
    await other.persist();
    expect(File(path).lengthSync(), length);
    expect(await _opensOf(s.persist), 1);
    expect(await _opensOf(s.persist), 0);
  });

  test('a save under another identity is refused even after this session wrote the file', () async {
    final s = await _unlocked(path);
    final address = s.identity!.address;
    await s.persist();
    await s.persist();
    final bytes = File(path).readAsBytesSync();
    s.identity = createIdentity();
    await expectLater(s.persist(), throwsA(isA<StateError>().having((e) => e.message, 'message', 'session_merge_refused')));
    expect(File(path).readAsBytesSync(), bytes, reason: 'the stored wallet is untouched');
    expect((await _onDisk(path))['address'], address);
  });

  test('a file removed or cut short under the session is not taken for its own write', () async {
    final s = await _unlocked(path);
    s.rememberedStealth = {'ssa1mine0': 'e0'};
    await s.persist();
    File(path).deleteSync();
    s.rememberedSealedHeight = 7;
    await s.persist();
    expect((await _onDisk(path))['sealedHeight'], 7);
    expect((await _onDisk(path))['stealth'], {'ssa1mine0': 'e0'});
  });
}
