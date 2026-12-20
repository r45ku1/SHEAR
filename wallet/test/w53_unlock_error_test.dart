// W53 (platform walk): only an envelope that does not open (the password's
// MAC check) is a wrong password. A file that opens with the right password
// but whose content cannot be read is its own fixed, leak-free failure, and
// the file stays as it was.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'correct-horse';

void main() {
  test('W53: a session that opens but cannot be read is not a wrong password; the file is untouched', () async {
    final dir = Directory.systemTemp.createTempSync('shear-w53-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    // The right password opens this envelope; its content is not a session
    // this wallet can read (a count that is not a number).
    final plain = <String, dynamic>{...s.identity!.toJson(), 'destCount': 'not-a-number'};
    final sealedEnv = await sealSessionEnvelope(plain, _pw, false);
    File(path).writeAsStringSync(jsonEncode(sealedEnv['env']));
    final before = File(path).readAsBytesSync();

    Future<Object?> unlockWith(String pw) async {
      final again = ShearSession(store: File(path));
      await again.loadOrCreate();
      try {
        await again.unlock(pw);
        return null;
      } catch (e) {
        return e;
      }
    }

    final bad = await unlockWith(_pw);
    expect(bad, isA<FormatException>());
    expect((bad as FormatException).message, kErrSessionUnreadable, reason: 'the right password, unreadable content');
    expect(bad.message, isNot('wrong_password'));
    final wrong = await unlockWith('not-the-password');
    expect((wrong as FormatException).message, 'wrong_password', reason: 'the MAC check failed: a wrong password');
    expect(File(path).readAsBytesSync(), before, reason: 'the file stays as it was');
    expect(kSessionUnreadableText.contains(dir.path), isFalse);
  });

  test('W53: the lock screen shows the unreadable text, and "Wrong password." only for wrong_password', () {
    final src = File('lib/main.dart').readAsStringSync();
    final at = src.indexOf('id = await session.unlock(pw);');
    expect(at, greaterThan(0));
    final body = src.substring(at, src.indexOf('await _enterWallet(pw);', at));
    expect(body, contains('kErrSessionUnreadable'));
    expect(body, contains('kSessionUnreadableText'));
    expect(body, contains("msg == 'wrong_password'"), reason: 'Wrong password. only for the MAC failure');
  });
}
