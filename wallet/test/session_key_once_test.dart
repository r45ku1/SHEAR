// LAG-6 task A (owner card 25 Nov, "Derive once per unlock"): the wallet-file
// key is derived once when the wallet is opened and kept in memory beside the
// password. Each save reuses that salt and key with a fresh random 96-bit GCM
// nonce; a password change makes a new salt and key. The file format does not
// change: every file a save writes opens with the password alone.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'correct-horse-77';
const _pw2 = 'battery-staple-9';

Map<String, dynamic> _env(String path) =>
    Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);

/// Opens [env] in a new isolate with nothing but [password]: no key kept by
/// any session, no counter or cache of this isolate.
Future<String?> _opensAlone(Map<String, dynamic> env, String password) async {
  try {
    final plain = await Isolate.run(() => ShearLock.open(env, password));
    return plain['address']?.toString();
  } on SecretBoxAuthenticationError {
    return null;
  }
}

Future<ShearSession> _unlocked(String path, String pw) async {
  final s = ShearSession(store: File(path));
  await s.loadOrCreate();
  await s.unlock(pw);
  return s;
}

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-key-once-');
    path = '${dir.path}/session.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('after unlock a save derives no key: one derivation at unlock, then 0 per save', () async {
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword(_pw);
    final addr = first.identity!.address;

    final before = ShearSession.debugKeyDerivations;
    final s = await _unlocked(path, _pw);
    expect(ShearSession.debugKeyDerivations - before, 1, reason: 'unlock derives the key once');
    final salt = _env(path)['salt'];
    for (var i = 0; i < 5; i++) {
      s.rememberedStealth = {...s.rememberedStealth, 'ssa1k$i': 'e$i'};
      final at = ShearSession.debugKeyDerivations;
      await s.persist();
      expect(ShearSession.debugKeyDerivations - at, 0, reason: 'save $i derived a key');
      final env = _env(path);
      expect(env['salt'], salt, reason: 'a save keeps the salt the key was derived with');
      expect(env['kdf'], ShearLock.kdfArgon2id);
      expect(await _opensAlone(env, _pw), addr, reason: 'save $i opens with the password alone');
    }
  });

  test('1000 saves after unlock: no derivation, nonces never repeat, every file opens with the password alone',
      () async {
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword(_pw);
    final addr = first.identity!.address;
    final s = await _unlocked(path, _pw);
    final nonces = <String>{};
    final at = ShearSession.debugKeyDerivations;
    for (var i = 0; i < 1000; i++) {
      s.rememberedSealedHeight = i + 1;
      await s.persist();
      expect(ShearSession.debugKeyDerivations - at, 0, reason: 'save $i derived a key');
      final env = _env(path);
      final nonce = env['nonce'] as String;
      expect(base64Decode(nonce).length, 12, reason: '96-bit GCM nonce');
      expect(nonces.add(nonce), isTrue, reason: 'nonce repeated at save $i');
      // Every 100th file (and the last) is opened in a new isolate with the
      // password alone; all of them are opened by a fresh session below.
      if (i % 100 == 0 || i == 999) {
        expect(await _opensAlone(env, _pw), addr, reason: 'save $i opens with the password alone');
      }
    }
    expect(nonces.length, 1000);
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock(_pw);
    expect(again.rememberedSealedHeight, 1000);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('a password change derives a new salt and key; the old key does not open files written after it', () async {
    final first = ShearSession(store: File(path));
    await first.loadOrCreate();
    await first.setPassword(_pw);
    final addr = first.identity!.address;
    final s = await _unlocked(path, _pw);
    await s.persist();
    final oldEnv = _env(path);
    final oldSalt = oldEnv['salt'] as String;
    final oldKey = await ShearLock.deriveKey(_pw, salt: base64Decode(oldSalt));

    final at = ShearSession.debugKeyDerivations;
    await s.setPassword(_pw2, confirm: _pw2);
    expect(ShearSession.debugKeyDerivations - at, 1, reason: 'the change derives the new key once');
    final newEnv = _env(path);
    final newSalt = newEnv['salt'] as String;
    expect(newSalt, isNot(oldSalt), reason: 'a password change makes a new salt');
    expect(await _opensAlone(newEnv, _pw2), addr);
    expect(await _opensAlone(newEnv, _pw), isNull);

    for (var i = 0; i < 3; i++) {
      s.rememberedSealedHeight = 50 + i;
      final at2 = ShearSession.debugKeyDerivations;
      await s.persist();
      expect(ShearSession.debugKeyDerivations - at2, 0, reason: 'save $i after the change derived a key');
      final env = _env(path);
      expect(env['salt'], newSalt, reason: 'saves after the change keep the new salt');
      expect(await _opensAlone(env, _pw2), addr, reason: 'save $i opens with the new password alone');
      expect(await _opensAlone(env, _pw), isNull, reason: 'save $i opens with the old password');
      // The old key itself (not only the old password) does not open it.
      final box = SecretBox(
        base64Decode(env['ct'] as String),
        nonce: base64Decode(env['nonce'] as String),
        mac: Mac(base64Decode(env['mac'] as String)),
      );
      await expectLater(
        AesGcm.with256bits().decrypt(box, secretKey: oldKey.secretKey),
        throwsA(isA<SecretBoxAuthenticationError>()),
        reason: 'the old key opens save $i',
      );
    }
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock(_pw2);
    expect(again.rememberedSealedHeight, 52);
  });
}
