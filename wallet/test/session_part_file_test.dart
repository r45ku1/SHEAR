// The part file of a save (J8 of the 11.3.3 report): the whole wallet, sealed, written beside the wallet file and
// then moved over it. A program that ended in the middle left it there for good, readable by others on the
// computer. It is the owner's alone from before its first byte, and it is cleared once the wallet file beside it was
// opened with its password, never before (that file may be damaged, and the part the last whole copy there is), and
// never one of a wallet that is writing.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'part-file-pass-1';

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-part-file-');
    path = '${dir.path}/session.json';
  });
  tearDown(() {
    debugSessionWriteHook = null;
    debugSessionPersistWriteHook = null;
    dir.deleteSync(recursive: true);
  });
  File part(String name) => File('${dir.path}/$name')..writeAsStringSync('sealed');
  // As a save of this wallet leaves it.
  File ours(String name) => File(path).copySync('${dir.path}/$name');
  Future<ShearSession> made() async {
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    return s;
  }

  test('nobody else can read the part file, from before its first byte', () {
    int? mode, length;
    debugSessionWriteHook = () {
      final tmp = dir.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.tmp'));
      mode = FileStat.statSync(tmp.path).mode & 0x1ff;
      length = tmp.lengthSync();
    };
    writeSessionFile(path, {'kind': 'test'});
    expect(length, 0, reason: 'control: looked at before anything is in it');
    expect(mode, 0x180);
    expect(File(path).readAsStringSync(), '{"kind":"test"}');
  }, skip: Platform.isWindows ? 'the rights of the folder' : null);

  test('what a stopped save left is cleared once the wallet was opened, and nothing else is', () async {
    await made();
    final left = [ours('session.json.4242.123456.tmp'), ours('session.json.7.8.tmp')];
    final others = [
      for (final n in ['session.json.fork.7.8.tmp', 'session.json.tmp', 'session.json.1.2.tmp.old', 'other.json.1.2.tmp', 'session.json.1.x.tmp', 'xsession.json.1.2.tmp']) ours(n),
    ];
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    expect(left.where((f) => !f.existsSync()), isEmpty, reason: 'the start opens nothing');
    await s.unlock(_pw);
    expect(left.where((f) => f.existsSync()), isEmpty);
    expect(others.where((f) => !f.existsSync()), isEmpty);
    expect(s.identity, isNotNull);
  });

  for (final (what, put) in <(String, void Function(File))>[
    ('no wallet file', (_) {}),
    ('an empty wallet file', (f) => f.writeAsStringSync('')),
    ('a wallet file cut short', (f) => f.writeAsStringSync('{"kind":"${ShearLock.kind}","ct":"AAAA')),
  ]) {
    test('beside $what a part file stays: it may be the last copy there is', () async {
      put(File(path));
      final left = part('session.json.4242.123456.tmp');
      try {
        await ShearSession(store: File(path)).loadOrCreate();
      } on FormatException {
        // The file cut short is refused, as before.
      }
      expect(left.readAsStringSync(), 'sealed');
    });
  }

  test('the part file of a wallet that is writing stays, for another window on the same file too', () async {
    final a = await made();
    final at = Completer<void>(), go = Completer<void>();
    debugSessionPersistWriteHook = () async {
      at.complete();
      await go.future;
    };
    final saving = a.persist();
    await at.future;
    // A holds the lock and is about to write.
    final live = ours('session.json.$pid.99.tmp');
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    expect(live.existsSync(), isTrue, reason: 'it may be the one being written');
    await b.unlock(_pw);
    debugSessionPersistWriteHook = null;
    go.complete();
    await saving;
    final c = ShearSession(store: File(path));
    await c.loadOrCreate();
    await c.unlock(_pw);
    expect(live.existsSync(), isFalse, reason: 'nobody writes: it is a left-over');
  });

  test('a wallet that is closed can wait for what is being written', () async {
    final a = await made();
    final go = Completer<void>();
    debugSessionPersistWriteHook = () => go.future;
    unawaited(a.persist());
    var landed = false;
    final waiting = a.writesLanded().then((_) => landed = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(landed, isFalse);
    go.complete();
    await waiting;
    expect(ShearSession.debugPersistIdle(File(path)), isTrue);
    await a.writesLanded();
  });
}
