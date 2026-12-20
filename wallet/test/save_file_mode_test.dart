// combined-1120 save, owner card 25 Nov, part 4: a save starts no chmod
// subprocess (two per save before), and the session file's permissions are
// exactly what they were: 0600, also over a file that was wider, also through
// a symlinked session file.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'file-mode-pass-1';

int _mode(String path) => FileStat.statSync(path).mode & 0x1ff;

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-file-mode-');
    path = '${dir.path}/session.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('the save code starts no chmod subprocess', () {
    final src = File('lib/shear_session.dart').readAsStringSync();
    expect(RegExp(r'''Process\.(run|runSync|start)\(\s*['"]chmod''').hasMatch(src), isFalse,
        reason: 'each save started chmod as a subprocess (about 26 ms for the two)');
  });

  test('a saved session file is mode 0600, first save and every later one', () async {
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    expect(_mode(path), 0x180, reason: 'owner read and write only');
    for (var i = 0; i < 3; i++) {
      s.rememberedSealedHeight = i;
      await s.persist();
      expect(_mode(path), 0x180);
    }
    expect(Directory(dir.path).listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test('a save over a file that was group and world readable leaves it 0600', () async {
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    expect(Process.runSync('chmod', ['644', path]).exitCode, 0);
    expect(_mode(path), 0x1a4);
    await s.persist();
    expect(_mode(path), 0x180);
  });

  test('writeSessionFile alone sets 0600 on a new file whatever the umask gave the temp file', () {
    writeSessionFile(path, {'kind': 'test'});
    expect(_mode(path), 0x180);
    // The temp file a write starts from is made with the process umask (0644
    // here): without the mode set on it the file would be readable by others.
    final probe = File('${dir.path}/probe')..writeAsStringSync('x');
    expect(_mode(probe.path) & 0x3f, isNot(0), reason: 'this host makes new files wider than 0600');
  });

  test('a save through a symlinked session file leaves the target 0600', () async {
    final target = '${dir.path}/real/session.json';
    Directory('${dir.path}/real').createSync();
    final s0 = ShearSession(store: File(target));
    await s0.loadOrCreate();
    await s0.setPassword(_pw);
    Link(path).createSync(target);
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.unlock(_pw);
    Process.runSync('chmod', ['640', target]);
    await s.persist();
    expect(FileSystemEntity.isLinkSync(path), isTrue);
    expect(_mode(target), 0x180);
  });
}
