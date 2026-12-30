// A wallet file whose key settings were changed by somebody or something: it is not opened, or opened only with what the
// wallet itself would have used, never with weaker settings the file asks for; and it stays as it is.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'odd-settings-pass-1';

void main() {
  late Directory dir;
  late File file;
  late Map<String, dynamic> env;
  late List<int> seed;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('shear-odd-key-');
    file = File('${dir.path}/session.json');
    final s = ShearSession(store: file);
    await s.loadOrCreate();
    await s.setPassword(_pw);
    seed = s.identity!.seedBytes;
    env = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<String> opened(Map<String, dynamic> as) async {
    file.writeAsStringSync(jsonEncode(as), flush: true);
    final was = file.readAsBytesSync();
    final s = ShearSession(store: file);
    String said;
    try {
      await s.loadOrCreate();
      said = (await s.unlock(_pw)).seedBytes.toString() == seed.toString() ? 'opened' : 'another wallet';
    } on FormatException catch (e) {
      said = e.message;
    }
    expect(file.readAsBytesSync(), was, reason: 'the file stays as it is');
    if (said != 'opened') expect(s.identity, isNull);
    return said;
  }

  test('control: as it was saved it opens', () async => expect(await opened(env), 'opened'));

  for (final (what, change, want) in <(String, Map<String, dynamic>, String)>[
    ('a salt of 8 bytes', {'salt': base64Encode(List.filled(8, 7))}, 'wrong_password'),
    ('no salt', {'salt': ''}, 'wrong_password'),
    ('the old way of the key named', {'kdf': ShearLock.kdfLegacyPbkdf2}, 'wrong_password'),
    ('an unknown way of the key named', {'kdf': 'md5'}, kErrSessionUnreadable),
  ]) {
    test('$what: not opened', () async => expect(await opened({...env, ...change}), want));
  }

  test('memory, rounds and lanes the file asks for are not listened to', () async {
    for (final field in ['m', 't', 'p', 'memory', 'iterations', 'parallelism']) {
      expect(await opened({...env, field: 1}), 'opened', reason: field);
    }
  });
}
