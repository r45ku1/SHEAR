// The key of a password, worked out by the bundled libsodium and by the Dart package every wallet up to 11.3.2 uses
// (lib/shear_password_key.dart): the same key, and no fault of the library locks a user out or seals under a key the
// password does not give again.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_password_key.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_shewall.dart';
import 'package:shear_wallet/shear_sodium.dart';

const _pw = 'a-password-1';
Uint8List? _wrong(Uint8List password, Uint8List salt) => Uint8List(32)..[0] = 1;
Uint8List? _none(Uint8List password, Uint8List salt) => null;
Uint8List? _breaks(Uint8List password, Uint8List salt) => throw StateError('library');

void main() {
  late Directory dir;
  late File file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-password-key-');
    file = File('${dir.path}/session.json');
  });
  tearDown(() {
    debugPasswordKeyNative = null;
    ShearSodiumArgon.debugLetGo = null;
    dir.deleteSync(recursive: true);
  });

  test('the settings, and that they stand in one place', () {
    expect((shewallArgonMemoryKib, shewallArgonIters, shewallArgonParallel, shewallArgonKeyLen), (65536, 3, 1, 32));
    final uses = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        if (RegExp(r'Argon2id\(|crypto_pwhash|shewallArgonIters = ').hasMatch(f.readAsStringSync())) f.uri.pathSegments.last,
    ]..sort();
    expect(uses, ['shear_password_key.dart', 'shear_sodium.dart']);
  });

  group('the library gives the key of the Dart package:', () {
    final r = Random(7);
    Uint8List salt() => Uint8List.fromList([for (var i = 0; i < 16; i++) r.nextInt(256)]);
    final cases = <String, String>{
      'empty': '',
      'one letter': 'a',
      'usual': 'correct horse battery',
      'spaces kept': '  lead and trail  ',
      'a zero in it': 'be\u0000fore',
      'long': 'long password ' * 400,
      'cyrillic': 'пароль-кошелька',
      'chinese': '钱包的密码',
      'a smile': 'smile\u{1F600}\u{1F468}\u200D\u{1F469}',
      'e and accent as one': 'caf\u00e9-passe',
      'e and accent as two': 'cafe\u0301-passe',
      'half a letter': 'x\ud83d y',
    };
    for (final MapEntry(key: name, value: pw) in cases.entries) {
      test(name, () async {
        final lib = ShearSodiumArgon.tryLoad();
        expect(lib, isNotNull, reason: 'this host has the library');
        for (final s in [salt(), if (name == 'usual') ...[Uint8List(16), Uint8List(16)..fillRange(0, 16, 255), salt(), salt()]]) {
          final native = lib!.key(utf8.encode(pw), s, memoryKib: shewallArgonMemoryKib, iterations: shewallArgonIters, parallel: shewallArgonParallel, length: shewallArgonKeyLen);
          expect(native, await shearPasswordKeyDart(pw, s));
        }
      });
    }
    test('an accent as one letter and as two is two passwords, as it was', () async {
      final s = salt();
      expect(await shearNewPasswordKey(cases['e and accent as one']!, s), isNot(await shearNewPasswordKey(cases['e and accent as two']!, s)));
    });
  });

  test('settings the library does not do are left to the Dart way, and too little memory is no key', () {
    final lib = ShearSodiumArgon.tryLoad()!;
    Uint8List? key({int parallel = 1, int salt = 16, int memoryKib = 65536}) => lib.key(utf8.encode(_pw), Uint8List(salt), memoryKib: memoryKib, iterations: 3, parallel: parallel, length: 32);
    expect(key(), isNotNull);
    expect(key(parallel: 2), isNull);
    expect(key(salt: 8), isNull);
    expect(key(memoryKib: 1), isNull);
    // More than any machine has: the library says no, and nothing ends.
    expect(key(memoryKib: 4 << 30), isNull);
  });

  test('the password and the key outside the heap are wiped before their memory is given back', () {
    final seen = <(List<int>, List<int>)>[];
    ShearSodiumArgon.debugLetGo = (password, key) => seen.add((password, key));
    ShearSodiumArgon.tryLoad()!.key(utf8.encode(_pw), Uint8List(16), memoryKib: 65536, iterations: 3, parallel: 1, length: 32);
    expect(seen.single.$1, List.filled(_pw.length, 0));
    expect(seen.single.$2, List.filled(32, 0));
  });

  group('a new password', () {
    Future<ShearSession> fresh() async {
      final s = ShearSession(store: file);
      await s.loadOrCreate();
      return s;
    }

    test('is not set when the two ways differ: nothing is written', () async {
      final s = await fresh();
      final id = s.identity!;
      debugPasswordKeyNative = _wrong;
      await expectLater(s.setPassword(_pw, confirm: _pw), throwsA(isA<StateError>().having((e) => e.message, 'message', kErrPasswordKey)));
      expect(file.existsSync(), isFalse);
      expect(s.needsPasswordSet, isTrue);
      expect(s.identity!.seedBytes, id.seedBytes);
      debugPasswordKeyNative = null;
      await s.setPassword(_pw, confirm: _pw);
      expect((await ShearSession(store: file).unlock(_pw)).seedBytes, id.seedBytes);
    });

    test('does not take the place of the old one when they differ', () async {
      final s = await fresh();
      await s.setPassword(_pw, confirm: _pw);
      final was = file.readAsBytesSync();
      debugPasswordKeyNative = _wrong;
      await expectLater(s.setPassword('another-one-1', confirm: 'another-one-1'), throwsA(isA<StateError>().having((e) => e.message, 'message', kErrPasswordKey)));
      expect(file.readAsBytesSync(), was);
      expect(s.password, _pw);
      await s.persist(); // the key kept since is the one that is used
      debugPasswordKeyNative = null;
      expect((await ShearSession(store: file).unlock(_pw)).seedBytes, s.identity!.seedBytes);
    });

    test('of a backup: none is made when they differ', () async {
      debugPasswordKeyNative = _wrong;
      await expectLater(sealShewallBin(Uint8List(100), _pw), throwsA(isA<StateError>().having((e) => e.message, 'message', kErrPasswordKey)));
    });

    for (final (how, stand) in [('is not there', _none), ('breaks', _breaks)]) {
      test('is set the Dart way when the library $how', () async {
        debugPasswordKeyNative = stand;
        final s = await fresh();
        await s.setPassword(_pw, confirm: _pw);
        expect((await ShearSession(store: file).unlock(_pw)).seedBytes, s.identity!.seedBytes);
        debugPasswordKeyNative = null;
        expect((await ShearSession(store: file).unlock(_pw)).seedBytes, s.identity!.seedBytes);
      });
    }
  });

  group('an unlock', () {
    late Uint8List seed;
    setUp(() async {
      final s = ShearSession(store: file);
      await s.loadOrCreate();
      await s.setPassword(_pw, confirm: _pw);
      seed = s.identity!.seedBytes;
    });

    test('goes by the library alone when that opens the file', () async {
      final env = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final before = debugPasswordKeyDart;
      expect(await ShearLock.open(env, _pw), isNotEmpty);
      expect(debugPasswordKeyDart, before);
    });

    for (final (how, stand) in [('answers wrongly', _wrong), ('is not there', _none), ('breaks', _breaks)]) {
      test('opens the file the Dart way when the library $how, and a wrong password stays one', () async {
        debugPasswordKeyNative = stand;
        final s = ShearSession(store: file);
        await expectLater(s.unlock('not this one'), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'wrong_password')));
        expect((await s.unlock(_pw)).seedBytes, seed);
        await s.persist();
        debugPasswordKeyNative = null;
        expect((await ShearSession(store: file).unlock(_pw)).seedBytes, seed, reason: 'what is saved after is under the right key');
      });
    }

    test('a wrong password is one with the library too, and takes both ways', () async {
      final env = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final before = debugPasswordKeyDart;
      await expectLater(ShearLock.open(env, 'not this one'), throwsA(isA<SecretBoxAuthenticationError>()));
      expect(debugPasswordKeyDart, before + 1);
      await expectLater(ShearSession(store: file).unlock('not this one'), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'wrong_password')));
    });
  });

  test('a backup opens either way, whichever way made it', () async {
    final clear = Uint8List.fromList(List.generate(500, (i) => i % 251));
    for (final made in [null, _none]) {
      debugPasswordKeyNative = made;
      final box = await sealShewallBin(clear, 'пароль-1');
      for (final opened in [null, _none, _wrong]) {
        debugPasswordKeyNative = opened;
        expect(await openShewallBin(box, 'пароль-1'), clear);
      }
      await expectLater(openShewallBin(box, 'other'), throwsA(isA<SecretBoxAuthenticationError>()));
    }
  });
}
