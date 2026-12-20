// C-013 (r01b-green24-b2de3296): the session write queue is per session file.
//
// persist() queues writers so two sessions on one file never interleave
// (WH-R12-4). The queue was one static tail for the whole isolate, so a write
// that never finishes on one file held every other session's writes: a
// widget test that changed a setting persisted in the fake-async zone, that
// write never resumed, and the next test's setPassword waited on it until the
// 10-minute timeout (flow_public_consent, plate1_wallet, shear_wallet: the
// first leaf timed out and every later leaf failed "Reentrant runAsync").
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';

Directory _dir(String label) {
  final dir = Directory.systemTemp.createTempSync(label);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

void main() {
  testWidgets('a write left pending on one session file does not hold another session file',
      (tester) async {
    final a = ShearSession(store: File('${_dir('persist-queue-a-').path}/session.json'));
    await tester.runAsync(() async {
      await a.loadOrCreate();
      await a.setPassword('test-pass-1');
    });
    // Started in the fake-async zone and never pumped: its isolate hops do not
    // resume, as a settings tap's persist in a widget test.
    unawaited(a.persist());

    final b = ShearSession(store: File('${_dir('persist-queue-b-').path}/session.json'));
    final done = await tester.runAsync(() => Future.any<bool>([
          () async {
            await b.loadOrCreate();
            await b.setPassword('test-pass-1');
            return true;
          }(),
          Future<bool>.delayed(const Duration(seconds: 60), () => false),
        ]));
    expect(done, isTrue, reason: 'session b waited on session a\'s unrelated write');
    expect(b.sealed, isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('two spellings of one session file share one queue', (tester) async {
    final dir = _dir('persist-queue-same-');
    final a = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await a.loadOrCreate();
      await a.setPassword('test-pass-1');
    });
    final b = ShearSession(store: File('${dir.path}/./session.json'));
    final ok = await tester.runAsync(() => Future.any<bool>([
          () async {
            await b.loadOrCreate();
            await b.unlock('test-pass-1');
            await Future.wait([a.persist(), b.persist(), a.persist()]);
            return true;
          }(),
          Future<bool>.delayed(const Duration(seconds: 60), () => false),
        ]));
    expect(ok, isTrue, reason: 'writes to one file through two spellings finish');
  }, timeout: const Timeout(Duration(minutes: 3)));
  test('round 13 WH-R13-4: a symlinked session file and its target share one queue and lock key', () {
    final dir = Directory.systemTemp.createTempSync('persist-queue-link-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final real = File('${dir.path}/real/session.json')..createSync(recursive: true);
    final link = Link('${dir.path}/alias.json')..createSync(real.path);
    expect(ShearSession.debugQueueKeyOf(File(link.path)), ShearSession.debugQueueKeyOf(real),
        reason: 'two keys for one file would put two flocks of one isolate on it');
    expect(ShearSession.debugQueueKeyOf(File('${dir.path}/./real/../real/session.json')),
        ShearSession.debugQueueKeyOf(real));
  });

  test('round 15 CA P2-1 / WH-R15-2: a save through a symlinked session file keeps the link and lands in its target', () async {
    final dir = Directory.systemTemp.createTempSync('persist-queue-linkwrite-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final real = File('${dir.path}/real/session.json')..parent.createSync(recursive: true);
    final a = ShearSession(store: real);
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    final before = real.readAsStringSync();
    final link = Link('${dir.path}/alias.json')..createSync(real.path);
    final b = ShearSession(store: File(link.path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    b.darkMode = !b.darkMode;
    await b.persist();
    expect(FileSystemEntity.isLinkSync(link.path), isTrue, reason: 'the link is still a link');
    expect(real.readAsStringSync(), isNot(before), reason: 'the save landed in the target');
    expect(File(link.path).readAsStringSync(), real.readAsStringSync());
  });

  test('round 15 CA P3-3: a session file not made yet in a linked folder keys through the folder target', () {
    final dir = Directory.systemTemp.createTempSync('persist-queue-linkdir-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final realDir = Directory('${dir.path}/realdir')..createSync();
    final linkDir = Link('${dir.path}/linkdir')..createSync(realDir.path);
    expect(File('${realDir.path}/session.json').existsSync(), isFalse);
    expect(ShearSession.debugQueueKeyOf(File('${linkDir.path}/session.json')),
        ShearSession.debugQueueKeyOf(File('${realDir.path}/session.json')));
  });

  test('round 15 WH-R15-4 / CA P3-2: the key folds case only on case-blind platforms', () {
    expect(ShearSession.queueKeyFor('/A/Session.json', caseBlind: true), '/a/session.json');
    expect(ShearSession.queueKeyFor('/A/Session.json', caseBlind: false), '/A/Session.json');
    expect(ShearSession.debugQueueKeyCaseBlind, Platform.isWindows || Platform.isMacOS, reason: "Windows and macOS are case-blind by default; iOS and Linux are not");
  });

  test('round 17 WH-R17-1: the lock file sits beside the resolved session file, not beside the link', () async {
    if (Platform.isWindows) return; // no session lock file on Windows
    final dir = Directory.systemTemp.createTempSync('persist-queue-linklock-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final real = File('${dir.path}/real/session.json')..parent.createSync(recursive: true);
    final a = ShearSession(store: real);
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    final realLock = File('${real.path}.lock');
    if (realLock.existsSync()) realLock.deleteSync();
    final link = Link('${dir.path}/alias.json')..createSync(real.path);
    final b = ShearSession(store: File(link.path));
    await b.loadOrCreate();
    await b.unlock('test-pass-1');
    b.darkMode = !b.darkMode;
    await b.persist();
    expect(realLock.existsSync(), isTrue, reason: 'the save through the link locks the target');
    expect(File('${link.path}.lock').existsSync(), isFalse,
        reason: 'a lock beside the link is a second lock on one file');
  });

  test('round 17 WH-R17-2: the queue key takes the case-blind choice from Windows or macOS', () {
    final src = File('lib/shear_session.dart').readAsStringSync();
    expect(
      RegExp(r'static bool get debugQueueKeyCaseBlind => Platform\.isWindows \|\| Platform\.isMacOS;').hasMatch(src),
      isTrue,
      reason: 'Windows and macOS are case-blind by default; iOS and Linux are not',
    );
    expect(
      RegExp(r'_queueKey\(String path\) =>\s*queueKeyFor\(_resolvedSessionPath\(path\), caseBlind: debugQueueKeyCaseBlind\);')
          .hasMatch(src),
      isTrue,
      reason: 'the queue key uses the platform choice, not a constant',
    );
  });

  test('round 17 WH-R17-3: a first save through a link whose target is not made yet keeps the link', () async {
    final dir = Directory.systemTemp.createTempSync('persist-queue-dangling-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final realDir = Directory('${dir.path}/real')..createSync();
    final real = File('${realDir.path}/session.json');
    final link = Link('${dir.path}/alias.json')..createSync(real.path);
    expect(real.existsSync(), isFalse);
    expect(ShearSession.debugQueueKeyOf(File(link.path)), ShearSession.debugQueueKeyOf(real),
        reason: 'the link and its target not made yet are one file');
    final s = ShearSession(store: File(link.path));
    await s.loadOrCreate();
    await s.setPassword('test-pass-1');
    expect(FileSystemEntity.isLinkSync(link.path), isTrue, reason: 'the first save keeps the link');
    expect(real.existsSync(), isTrue, reason: 'the first save lands in the target');
    if (!Platform.isWindows) {
      expect(File('${link.path}.lock').existsSync(), isFalse);
      expect(File('${real.path}.lock').existsSync(), isTrue);
    }
  });

  test('round 17 WH-R17-3: a relative link target resolves from the link folder', () {
    final dir = Directory.systemTemp.createTempSync('persist-queue-dangling-rel-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Directory('${dir.path}/real').createSync();
    Directory('${dir.path}/sub').createSync();
    final link = Link('${dir.path}/sub/alias.json')..createSync('../real/session.json');
    expect(ShearSession.debugQueueKeyOf(File(link.path)),
        ShearSession.debugQueueKeyOf(File('${dir.path}/real/session.json')));
  });

  test('round 19 WH-R19-1: a .. after a linked folder is the folder the OS opens, before the file is made', () async {
    if (Platform.isWindows) return; // POSIX path semantics
    final dir = Directory.systemTemp.createTempSync('persist-queue-dotdot-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Directory('${dir.path}/data/wallet').createSync(recursive: true);
    Directory('${dir.path}/entry').createSync();
    Link('${dir.path}/entry/w').createSync('${dir.path}/data/wallet');
    final spelled = File('${dir.path}/entry/w/../session.json');
    final osFile = File('${dir.path}/data/session.json');
    expect(ShearSession.debugQueueKeyOf(spelled), ShearSession.debugQueueKeyOf(osFile),
        reason: 'w/.. is data/, as open(2) reads it');
    final s = ShearSession(store: spelled);
    await s.loadOrCreate();
    await s.setPassword('test-pass-1');
    expect(osFile.existsSync(), isTrue, reason: 'the first save lands where every later read looks');
    expect(File('${dir.path}/session.json').existsSync(), isFalse);
    expect(File('${dir.path}/entry/session.json').existsSync(), isFalse);
  });

  test('round 19 WH-R19-1: a relative link target is read from the real folder of the link', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-dotdot-rel-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Directory('${dir.path}/data/wallet').createSync(recursive: true);
    Directory('${dir.path}/data/real').createSync();
    Directory('${dir.path}/entry').createSync();
    Link('${dir.path}/entry/w').createSync('${dir.path}/data/wallet');
    Link('${dir.path}/data/wallet/alias.json').createSync('../real/session.json');
    expect(ShearSession.debugQueueKeyOf(File('${dir.path}/entry/w/alias.json')),
        ShearSession.debugQueueKeyOf(File('${dir.path}/data/real/session.json')));
  });

  test('round 19 WH-R19-2: a chain of links to a target not made yet is that target', () {
    final dir = Directory.systemTemp.createTempSync('persist-queue-chain-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Directory('${dir.path}/real').createSync();
    Link('${dir.path}/b.json').createSync('real/session.json');
    Link('${dir.path}/a.json').createSync('b.json');
    expect(ShearSession.debugQueueKeyOf(File('${dir.path}/a.json')),
        ShearSession.debugQueueKeyOf(File('${dir.path}/real/session.json')));
  });

  test('round 19 WH-R19-2: a link loop is refused, not saved over', () async {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-loop-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Link('${dir.path}/a.json').createSync('b.json');
    Link('${dir.path}/b.json').createSync('a.json');
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/a.json')), throwsStateError);
    final s = ShearSession(store: File('${dir.path}/a.json'));
    await expectLater(() async {
      await s.loadOrCreate();
      await s.setPassword('test-pass-1');
    }(), throwsA(anything));
    expect(FileSystemEntity.isLinkSync('${dir.path}/a.json'), isTrue, reason: 'the loop is left as it was');
    expect(FileSystemEntity.isLinkSync('${dir.path}/b.json'), isTrue);
  });

  test('round 19 CA P3-1: a link whose target folder is missing is refused, never saved over or made', () async {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-novol-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    // As an unmounted volume: the link points into a folder that is not there.
    final link = Link('${dir.path}/alias.json')..createSync('${dir.path}/vol/wallet/session.json');
    expect(() => ShearSession.debugQueueKeyOf(File(link.path)), throwsStateError);
    final s = ShearSession(store: File(link.path));
    await expectLater(() async {
      await s.loadOrCreate();
      await s.setPassword('test-pass-1');
    }(), throwsA(anything));
    expect(FileSystemEntity.isLinkSync(link.path), isTrue, reason: 'the link is not replaced');
    expect(Directory('${dir.path}/vol').existsSync(), isFalse, reason: 'the missing volume is not made on the parent disk');
  });

  test('round 19 CA P3-1: a folder behind a dangling linked folder is refused, not made', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-novol-dir-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Link('${dir.path}/dl').createSync('${dir.path}/gone');
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/dl/sub/session.json')), throwsStateError);
    expect(Directory('${dir.path}/gone').existsSync(), isFalse);
  });

  test('round 19 WH-R19-1 / CA P2-1: a .. after a linked folder into a folder not made yet is where the writer makes it', () async {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-dotdot-new-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Directory('${dir.path}/data/wallet').createSync(recursive: true);
    Directory('${dir.path}/entry').createSync();
    Link('${dir.path}/entry/w').createSync('${dir.path}/data/wallet');
    final spelled = File('${dir.path}/entry/w/../fresh/session.json');
    final osFile = File('${dir.path}/data/fresh/session.json');
    expect(osFile.parent.existsSync(), isFalse);
    expect(ShearSession.debugQueueKeyOf(spelled), osFile.path);
    final s = ShearSession(store: spelled);
    await s.loadOrCreate();
    await s.setPassword('test-pass-1');
    expect(osFile.existsSync(), isTrue);
    expect(Directory('${dir.path}/entry/fresh').existsSync(), isFalse);
  });

  test('round 19 CA P3-1: a plain session path in folders not made yet is made there (first run)', () async {
    final dir = Directory.systemTemp.createTempSync('persist-queue-fresh-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final f = File('${dir.path}/a/b/session.json');
    final s = ShearSession(store: f);
    await s.loadOrCreate();
    await s.setPassword('test-pass-1');
    expect(f.existsSync(), isTrue);
  });

  test('round 21 WH-R21-1: a .. under a folder not made yet is refused; a stored wallet is never saved over', () async {
    if (Platform.isWindows) return; // POSIX path semantics
    final dir = Directory.systemTemp.createTempSync('persist-queue-dotdot-missing-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final stored = File('${dir.path}/w/session.json')..parent.createSync(recursive: true);
    final a = ShearSession(store: stored);
    await a.loadOrCreate();
    await a.setPassword('test-pass-1');
    final before = stored.readAsStringSync();
    // open(2) of new/../w/session.json fails while new is missing, so this
    // session starts empty; it must not land on the wallet stored at w.
    final spelled = File('${dir.path}/new/../w/session.json');
    expect(spelled.existsSync(), isFalse, reason: 'the OS reaches no file through a missing folder');
    expect(() => ShearSession.debugQueueKeyOf(spelled), throwsStateError);
    final b = ShearSession(store: spelled);
    await expectLater(() async {
      await b.loadOrCreate();
      await b.setPassword('test-pass-2');
    }(), throwsA(anything));
    expect(stored.readAsStringSync(), before, reason: 'the stored wallet is untouched');
    expect(Directory('${dir.path}/new').existsSync(), isFalse);
  });

  Matcher refused(String reason) =>
      throwsA(isA<StateError>().having((e) => e.message, 'reason', reason));

  test('round 21 CA P2-1: a . among folders not made yet is refused too', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-dot-missing-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/new/./session.json')),
        refused('session_path_dot_segment'));
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/new/../session.json')),
        refused('session_path_dot_segment'));
    expect(Directory('${dir.path}/new').existsSync(), isFalse);
  });

  test('round 21 CA P3-1: 40 links are followed, as open(2) does; a 41st is refused', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-hops-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Directory('${dir.path}/real').createSync();
    // l0 -> l1 -> ... -> l{n-1} -> real/session.json (not made yet).
    String chain(String tag, int n) {
      Link('${dir.path}/$tag${n - 1}').createSync('real/session.json');
      for (var i = n - 2; i >= 0; i--) {
        Link('${dir.path}/$tag$i').createSync('$tag${i + 1}');
      }
      return '${dir.path}/${tag}0';
    }
    final forty = chain('a', 40);
    expect(ShearSession.debugQueueKeyOf(File(forty)),
        ShearSession.debugQueueKeyOf(File('${dir.path}/real/session.json')));
    final fortyOne = chain('b', 41);
    expect(() => ShearSession.debugQueueKeyOf(File(fortyOne)), refused('session_link_loop'));
  });

  test('round 21 CA P3-3: each refusal names its reason', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('persist-queue-reasons-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Link('${dir.path}/a.json').createSync('b.json');
    Link('${dir.path}/b.json').createSync('a.json');
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/a.json')), refused('session_link_loop'));
    Link('${dir.path}/novol.json').createSync('${dir.path}/vol/wallet/session.json');
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/novol.json')),
        refused('session_link_target_missing'));
    Link('${dir.path}/dl').createSync('${dir.path}/gone');
    expect(() => ShearSession.debugQueueKeyOf(File('${dir.path}/dl/sub/session.json')),
        refused('session_link_target_missing'));
  });
}
