// combined-1120 save, owner card 25 Nov "(a) slim + native cipher", part 2:
// the wallet file is sealed with AES-256-GCM from the bundled libsodium, behind
// the same envelope. The Dart cipher stays for a build or a CPU without it
// (libsodium has AES-256-GCM only with hardware AES). Either cipher opens
// what the other sealed, byte for byte; nonces stay random 96-bit values; a
// save never fails for the native cipher.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_state_text.dart' show QrStateText, qrJsonWithText;
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_sodium.dart';

const _pw = 'native-cipher-pass-1';

const _envelopeKeys = {
  'kind',
  'kdf',
  'cipher',
  'salt',
  'nonce',
  'mac',
  'ct',
  'argonMemoryKib',
  'argonIters',
  'argonParallel',
};

Map<String, dynamic> _plain(int notes) => {
      'address': 'she1test',
      'memo': 'café € \u{1F512}',
      'notes': [
        for (var i = 0; i < notes; i++)
          {'commit': {'__b64': base64Encode(List<int>.generate(32, (j) => (i + j) & 255))}, 'nanos': '$i'},
      ],
    };

Future<Map<String, dynamic>> _seal(String cipher, Map<String, dynamic> plain, ShearLockKey key) async {
  ShearLock.debugForceCipher = cipher;
  try {
    final env = await ShearLock.sealWith(plain, key);
    expect(ShearLock.debugLastSealCipher, cipher, reason: 'the seal ran the $cipher cipher');
    return env;
  } finally {
    ShearLock.debugForceCipher = null;
  }
}

Future<Map<String, dynamic>> _open(String cipher, Map<String, dynamic> env, String password, {ShearLockKey? key}) async {
  ShearLock.debugForceCipher = cipher;
  try {
    final opened = await ShearLock.openKeeping(env, password, key: key);
    expect(ShearLock.debugLastOpenCipher, cipher, reason: 'the open ran the $cipher cipher');
    return opened.plain;
  } finally {
    ShearLock.debugForceCipher = null;
  }
}

void main() {
  late ShearLockKey key;
  setUpAll(() async {
    key = await ShearLock.deriveKey(_pw);
  });
  tearDown(() => ShearLock.debugForceCipher = null);

  test('this host has the native cipher, and a seal uses it; the envelope has the same fields', () async {
    expect(ShearSodiumAesGcm.tryLoad(), isNotNull, reason: 'libsodium with hardware AES on the test host');
    expect(ShearLock.nativeCipherAvailable, isTrue);
    final env = await ShearLock.sealWith(_plain(3), key);
    expect(ShearLock.debugLastSealCipher, 'native', reason: 'a save seals with the bundled libsodium');
    expect(env.keys.toSet(), _envelopeKeys);
    expect(env['kind'], ShearLock.kind);
    expect(env['kdf'], ShearLock.kdfArgon2id);
    expect(env['cipher'], 'aes-256-gcm');
    expect(base64Decode(env['salt'] as String), key.salt);
    expect(base64Decode(env['nonce'] as String), hasLength(12));
    expect(base64Decode(env['mac'] as String), hasLength(16));
    final plainBytes = utf8.encode(jsonEncode(_plain(3)));
    expect(base64Decode(env['ct'] as String), hasLength(plainBytes.length), reason: 'GCM: the ciphertext is the plaintext length');
    final opened = await ShearLock.openKeeping(env, _pw, key: key);
    expect(ShearLock.debugLastOpenCipher, 'native');
    expect(jsonEncode(opened.plain), jsonEncode(_plain(3)));
  });

  test('sealed outside the heap it is the same envelope, and the file has the same bytes', () async {
    final dir = Directory.systemTemp.createTempSync('shear-seal-outside-');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final n in [0, 3, 2000]) {
      final state = QrStateText(['{"a":[', for (var i = 0; i < n; i++) '"${'$i'.padLeft(90, 'é')}",', '"\u{1F512}"]}']);
      final plain = {..._plain(n), 'qrState': state, 'last': null};
      final env = await ShearLock.sealWith(plain, key, outside: true);
      final ct = env['ct'] as ShearSealedBytes;
      expect(env.keys.toSet(), _envelopeKeys);
      final text = jsonEncode(env);
      final mark = writeSessionFile('${dir.path}/s$n.json', env);
      ct.free();
      final file = File('${dir.path}/s$n.json');
      expect(file.readAsStringSync(), text, reason: 'the file is jsonEncode of the envelope');
      expect(mark.length, file.lengthSync());
      expect(sessionFileIs(file, mark), isTrue);
      expect(mark.head.length, text.length < kSessionMarkBytes ? text.length : kSessionMarkBytes);
      for (final cipher in ['native', 'dart']) {
        expect(jsonEncode(await _open(cipher, jsonDecode(text) as Map<String, dynamic>, _pw, key: key)), jsonEncode(plain), reason: cipher);
      }
    }
  });

  test('without the native cipher a save asked for outside the heap is sealed as before', () async {
    ShearLock.debugForceCipher = 'dart';
    final env = await ShearLock.sealWith(_plain(3), key, outside: true);
    expect(env['ct'], isA<String>());
    expect(jsonEncode(await _open('dart', env, _pw, key: key)), jsonEncode(_plain(3)));
  });

  test('for one key and nonce the two ciphers give the same ciphertext and tag, byte for byte', () async {
    final native = ShearSodiumAesGcm.tryLoad()!;
    final wire = key.toWire();
    final raw = base64Decode(wire['key']!);
    for (final n in [0, 1, 15, 16, 17, 4096, 1 << 20]) {
      final plain = Uint8List.fromList(List<int>.generate(n, (i) => (i * 31 + 7) & 255));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => (n + i) & 255));
      final a = native.seal(plain, raw, nonce);
      final b = await AesGcm.with256bits().encrypt(plain, secretKey: key.secretKey, nonce: nonce);
      expect(a.cipherText, b.cipherText, reason: 'ciphertext, $n bytes');
      expect(a.tag, b.mac.bytes, reason: 'tag, $n bytes');
      expect(native.open(a.cipherText, a.tag, raw, nonce), plain);
    }
  });

  test('a native seal opens with the Dart cipher and a Dart seal opens with the native one (password alone, and the kept key)',
      () async {
    for (final notes in [0, 3, 2000]) {
      final plain = _plain(notes);
      final want = jsonEncode(plain);
      for (final pair in const [('native', 'dart'), ('dart', 'native'), ('native', 'native'), ('dart', 'dart')]) {
        final env = await _seal(pair.$1, plain, key);
        expect(env.keys.toSet(), _envelopeKeys);
        // The kept key: no derivation.
        final d0 = ShearLock.debugDerivations;
        expect(jsonEncode(await _open(pair.$2, env, _pw, key: key)), want, reason: '${pair.$1} seal, ${pair.$2} open, kept key');
        expect(ShearLock.debugDerivations - d0, 0);
      }
    }
    // The password alone (a derivation), across the ciphers.
    final plain = _plain(3);
    final n = await _seal('native', plain, key);
    expect(jsonEncode(await _open('dart', n, _pw)), jsonEncode(plain));
    final d = await _seal('dart', plain, key);
    expect(jsonEncode(await _open('native', d, _pw)), jsonEncode(plain));
  });

  test('under the kept key each seal has a fresh random 96-bit nonce: 300 seals, none twice, never the same ciphertext',
      () async {
    final plain = _plain(1);
    final nonces = <String>{};
    final cts = <String>{};
    for (var i = 0; i < 300; i++) {
      final env = await ShearLock.sealWith(plain, key);
      expect(ShearLock.debugLastSealCipher, 'native');
      expect(base64Decode(env['nonce'] as String), hasLength(12));
      nonces.add(env['nonce'] as String);
      cts.add(env['ct'] as String);
    }
    expect(nonces, hasLength(300), reason: 'a nonce was used twice under one key');
    expect(cts, hasLength(300));
    // Random, not a counter: the nonces differ in their first bytes too.
    expect({for (final n in nonces) base64Decode(n)[0]}.length, greaterThan(100));
    expect({for (final n in nonces) base64Decode(n)[11]}.length, greaterThan(100));
  });

  test('a changed byte, a changed tag or a wrong password does not open, under either cipher', () async {
    final env = await ShearLock.sealWith(_plain(3), key);
    Map<String, dynamic> flipped(String field) {
      final bytes = base64Decode(env[field] as String);
      bytes[bytes.length ~/ 2] ^= 1;
      return {...env, field: base64Encode(bytes)};
    }

    for (final cipher in const ['native', 'dart']) {
      for (final field in const ['ct', 'mac', 'nonce']) {
        await expectLater(_open(cipher, flipped(field), _pw, key: key), throwsA(isA<SecretBoxAuthenticationError>()),
            reason: '$cipher: a changed $field');
      }
      await expectLater(_open(cipher, env, 'not-the-password'), throwsA(isA<SecretBoxAuthenticationError>()),
          reason: '$cipher: a wrong password');
    }
    // The default path (native first) reports the same error.
    await expectLater(ShearLock.open(flipped('ct'), _pw), throwsA(isA<SecretBoxAuthenticationError>()));
  });

  test('without the native cipher a seal still lands (the Dart cipher), and the native side opens it', () async {
    final env = await _seal('dart', _plain(3), key);
    final opened = await ShearLock.openKeeping(env, _pw, key: key);
    expect(ShearLock.debugLastOpenCipher, 'native');
    expect(jsonEncode(opened.plain), jsonEncode(_plain(3)));
  });

  test('a session file a save wrote opens with the Dart cipher; a file the Dart cipher sealed unlocks and saves', () async {
    final dir = Directory.systemTemp.createTempSync('shear-native-cipher-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    final address = s.identity!.address;
    s.rememberedSealedHeight = 41;
    await s.persist();
    final stamp = debugSessionPersistStamp;
    expect(stamp, isNot(identityHashCode(Isolate.current).toString()), reason: 'the seal ran off this isolate');
    // What the save wrote (natively, in its own isolate) opens here with the Dart cipher and the password alone.
    final env = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
    expect(env.keys.toSet(), {..._envelopeKeys, 'biometricsBound'});
    final plain = await _open('dart', env, _pw);
    expect(plain['address'], address);
    expect(plain['sealedHeight'], 41);

    // The reverse: the same wallet sealed by the Dart cipher is a file the session unlocks, and saves over.
    final fileKey = ShearLockKey.fromWire(s.fileKeyForWorker)!;
    final dartEnv = await _seal('dart', {...plain, 'sealedHeight': 42}, fileKey);
    writeSessionFile(path, {...dartEnv, 'biometricsBound': false});
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock(_pw);
    expect(again.identity!.address, address);
    expect(again.rememberedSealedHeight, 42);
    again.rememberedSealedHeight = 43;
    await again.persist();
    final last = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
    expect((await _open('dart', last, _pw))['sealedHeight'], 43);
    expect((await _open('native', last, _pw))['sealedHeight'], 43);
  });

  group('a file read in pieces outside the heap', () {
    late Directory dir;
    late File file;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('shear-pieces-');
      file = File('${dir.path}/session.json');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<ShearSession> made(Map<String, String> stealth) async {
      final s = ShearSession(store: file);
      await s.loadOrCreate();
      await s.setPassword(_pw, confirm: _pw);
      s.rememberedStealth = stealth;
      await s.persist();
      return s;
    }

    // Contents of every length modulo 3, some far over one piece, with letters of several bytes across its ends.
    for (final n in [1, 2, 3, 40000]) {
      test('opens to what it holds: $n', () async {
        final stealth = {'ssa1$n': 'é\u{1F512}' * n};
        final first = await made(stealth);
        final again = ShearSession(store: file);
        expect(await again.loadOrCreate(), isNull);
        expect(again.sealed, isTrue);
        await expectLater(again.unlock('not this one'), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'wrong_password')));
        expect((await again.unlock(_pw)).seedBytes, first.identity!.seedBytes);
        expect(again.rememberedStealth, stealth);
      });
    }

    test('by the Dart cipher too, and in the forms no wallet writes', () async {
      final first = await made({'ssa1': 'é' * 50000});
      Future<void> opens(String as) async {
        final s = ShearSession(store: file);
        await s.loadOrCreate();
        expect(s.sealed, isTrue, reason: as);
        expect((await s.unlock(_pw)).seedBytes, first.identity!.seedBytes, reason: as);
        expect(s.rememberedStealth, first.rememberedStealth, reason: as);
      }

      final env = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(env));
      await opens('with spaces');
      file.writeAsStringSync(jsonEncode({'ct': env['ct'], ...env}));
      await opens('its content first');
      file.writeAsStringSync(jsonEncode(env).replaceAll('/', r'\/'));
      await opens('with escaped letters');
      file.writeAsStringSync(jsonEncode({...env, 'more': 'x' * 9000}));
      await opens('with a long field after');
      file.writeAsStringSync(jsonEncode(env));
      final read = await ShearLock.openKeeping(env, _pw);
      ShearLock.debugForceCipher = 'dart';
      expect(jsonEncode((await ShearLock.openKeeping(env, _pw)).plain), jsonEncode(read.plain));
    });

    test('a content with one byte changed, or cut short, is refused, and the file stays as it is', () async {
      await made({'ssa1': 'e' * 50000});
      final whole = file.readAsStringSync();
      final at = whole.indexOf('"ct":"') + 30000;
      for (final bad in [
        whole.replaceRange(at, at + 1, whole[at] == 'A' ? 'B' : 'A'),
        whole.replaceRange(at, at + 4, ''),
        whole.replaceRange(at, at + 1, ''),
        whole.replaceRange(at, at + 1, '*'),
        whole.substring(0, at),
      ]) {
        file.writeAsStringSync(bad);
        final s = ShearSession(store: file);
        Object? refused;
        try {
          await s.loadOrCreate();
          await s.unlock(_pw);
        } catch (e) {
          refused = e;
        }
        expect(refused, isA<FormatException>());
        expect(s.identity, isNull);
        expect(file.readAsStringSync(), bad);
      }
    });

    test('half of one save and half of the next is refused whole', () async {
      final s = await made({'ssa1': 'e' * 50000});
      final one = file.readAsStringSync();
      s.rememberedStealth = {'ssa1': 'f' * 50000};
      await s.persist();
      final two = file.readAsStringSync();
      expect(two.length, one.length);
      for (final mixed in [one.substring(0, 40000) + two.substring(40000), two.substring(0, 40000) + one.substring(40000)]) {
        file.writeAsStringSync(mixed);
        final again = ShearSession(store: file);
        await again.loadOrCreate();
        await expectLater(again.unlock(_pw), throwsA(isA<FormatException>()));
        expect(again.identity, isNull);
        expect(again.rememberedStealth, isEmpty);
        expect(file.readAsStringSync(), mixed);
      }
    });

    // `away`: how the file is not to be had; what it gives back puts it there again.
    final gone = <String, void Function() Function(File)>{
      'gone': (f) {
        final kept = f.renameSync('${f.path}.kept');
        return () => kept.renameSync(f.path);
      },
      'gone with its folder': (f) {
        final kept = f.parent.renameSync('${f.parent.path}-away');
        return () => kept.renameSync(f.parent.path);
      },
      'not to be opened': (f) {
        final kept = f.renameSync('${f.path}.kept');
        Directory(f.path).createSync();
        return () {
          Directory(f.path).deleteSync();
          kept.renameSync(f.path);
        };
      },
      'empty': (f) {
        final was = f.readAsBytesSync();
        f.writeAsBytesSync(const []);
        return () => f.writeAsBytesSync(was);
      },
    };
    for (final MapEntry(key: how, value: away) in gone.entries) {
      for (final lockedAgain in [false, true]) {
        test('a wallet file that is $how at the unlock is said to be away, and nothing takes its place${lockedAgain ? ', after a lock too' : ''}', () async {
          final first = await made({'ssa1': 'e'});
          final was = file.readAsBytesSync();
          final s = ShearSession(store: file);
          await s.loadOrCreate();
          if (lockedAgain) {
            await s.unlock(_pw);
            s.identity = null;
          }
          final back = away(file);
          Set<String> there() => {for (final e in dir.parent.listSync().where((e) => e.path.startsWith(dir.path))) e.path, if (dir.existsSync()) for (final e in dir.listSync()) e.path};
          final before = there();
          for (final pw in [_pw, 'not this one']) {
            await expectLater(s.unlock(pw), throwsA(isA<FormatException>().having((e) => e.message, 'message', kErrSessionFileAway)));
          }
          expect(s.needsUnlock, isTrue, reason: 'still the lock screen');
          expect(s.needsPasswordSet, isFalse, reason: 'never the screen of a new wallet');
          expect(s.hasStoredWallet, isTrue, reason: 'an import is refused');
          await expectLater(s.setPassword('another-one-1', confirm: 'another-one-1'), throwsA(isA<StateError>()));
          expect(there(), before, reason: 'nothing was written');
          back();
          expect((await s.unlock(_pw)).seedBytes, first.identity!.seedBytes);
          expect(file.readAsBytesSync(), was);
        });
      }
    }

    test('the lock screen says so, and never takes it for a wrong password', () {
      final src = File('lib/main.dart').readAsStringSync();
      final at = src.indexOf('id = await session.unlock(pw);');
      final body = src.substring(at, src.indexOf('await _enterWallet(pw);', at));
      expect(body, contains('if (sessionFileFaultText(msg) case final said?)'));
      expect(sessionFileFaultText(kErrSessionFileAway), kSessionFileAwayText);
      expect(kSessionFileAwayText, contains('cannot be found or read'));
    });
  });

  test('the key and the clear text outside the heap are wiped before their memory is given back, a failed seal too', () async {
    final plain = {..._plain(50), 'state': QrStateText(['{"a":"', 'b' * 5000, '"}'])};
    final seen = <(List<int>, List<int>)>[];
    ShearSodiumAesGcm.debugLetGo = (key, clear) => seen.add((key, clear));
    addTearDown(() {
      ShearSodiumAesGcm.debugLetGo = null;
      ShearSodiumAesGcm.debugSealFault = null;
    });
    bool zero(List<int> b) => b.every((x) => x == 0);

    final env = await ShearLock.sealWith(plain, key, outside: true);
    expect(seen, hasLength(1));
    expect(zero(seen.single.$1), isTrue);
    expect(latin1.decode(seen.single.$2).contains('b' * 20), isFalse, reason: 'sealed where it stood');
    seen.clear();
    final opened = await ShearLock.openKeeping(env, _pw, key: key);
    expect(jsonEncode(opened.plain), qrJson(plain));
    expect(seen, hasLength(1));
    expect(seen.single.$2.length, greaterThan(5000));
    expect(zero(seen.single.$1) && zero(seen.single.$2), isTrue);
    (env['ct'] as ShearSealedBytes).free();

    seen.clear();
    var reached = 0;
    ShearSodiumAesGcm.debugSealFault = () {
      reached++;
      throw StateError('cut off');
    };
    final other = await ShearLock.sealWith(plain, key, outside: true);
    expect(reached, 1);
    expect(other['ct'], isA<String>(), reason: 'the save goes on, sealed as before');
    expect(jsonEncode((await ShearLock.openKeeping(other, _pw, key: key)).plain), qrJson(plain));
    expect(seen.first.$2.length, greaterThan(5000));
    expect(zero(seen.first.$1) && zero(seen.first.$2), isTrue);
  });
}

String qrJson(Map<String, dynamic> plain) => qrJsonWithText(plain);
