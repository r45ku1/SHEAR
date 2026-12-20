// A first password counts as set only when the wallet file was saved. A save
// that fails leaves the wallet as it was (no password set), so the screen
// stays on Set password and a second try can succeed.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'correct-horse-9';

void main() {
  test('a first password whose save fails is not set: the wallet stays unsealed', () async {
    final dir = Directory.systemTemp.createTempSync('shear-setpw-fail-');
    addTearDown(() => dir.deleteSync(recursive: true));
    // The store's folder cannot be made: a file stands where it would be.
    final block = File('${dir.path}/blocked')..writeAsStringSync('x');
    final s = ShearSession(store: File('${block.path}/Shear/session.json'));
    await s.loadOrCreate();
    final address = s.identity!.address;
    expect(s.needsPasswordSet, isTrue);

    Object? thrown;
    try {
      await s.setPassword(_pw, confirm: _pw);
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isNotNull, reason: 'the failed save is reported');
    expect(s.store.existsSync(), isFalse);
    expect(s.sealed, isFalse, reason: 'nothing was sealed on disk');
    expect(s.needsPasswordSet, isTrue);
    expect(s.needsUnlock, isFalse);
    expect(s.password, isNull);
    expect(s.identity!.address, address, reason: 'the identity is the one the wallet had');
  });

  test('after a failed save the same session sets its password once the file can be written', () async {
    final dir = Directory.systemTemp.createTempSync('shear-setpw-retry-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final block = File('${dir.path}/blocked')..writeAsStringSync('x');
    final s = ShearSession(store: File('${block.path}/session.json'));
    await s.loadOrCreate();
    final address = s.identity!.address;
    await expectLater(s.setPassword(_pw, confirm: _pw), throwsA(anything));
    expect(s.needsPasswordSet, isTrue);

    // The blocker goes; the folder can now be made.
    block.deleteSync();
    await s.setPassword(_pw, confirm: _pw);
    expect(s.sealed, isTrue);
    expect(s.password, _pw);
    expect(s.store.existsSync(), isTrue);

    final again = ShearSession(store: File(s.store.path));
    await again.loadOrCreate();
    expect(again.needsUnlock, isTrue);
    expect((await again.unlock(_pw)).address, address);
  });

  test('a first password whose save lands is set', () async {
    final dir = Directory.systemTemp.createTempSync('shear-setpw-ok-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = ShearSession(store: File('${dir.path}/session.json'));
    await s.loadOrCreate();
    await s.setPassword(_pw, confirm: _pw);
    expect(s.sealed, isTrue);
    expect(s.needsPasswordSet, isFalse);
    expect(s.password, _pw);
  });
}
