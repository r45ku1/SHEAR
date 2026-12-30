// Another wallet's file comes to stand where this wallet's is kept, while a save of this one is being made: the drive
// or cloud folder that was away at the start is back. The save must never replace it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_view_key.dart' show debugViewKeyAllowRenameFallback, debugViewKeyLinkErrno, moveToEmptyPlace;

const _pw = 'the-old-one-1';

void main() {
  late Directory dir;
  late File file;
  late List<int> old;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('shear-other-file-');
    file = File('${dir.path}/session.json');
    final s = ShearSession(store: file);
    await s.loadOrCreate();
    await s.setPassword(_pw, confirm: _pw);
    old = file.readAsBytesSync();
    file.deleteSync();
  });
  tearDown(() {
    debugSessionPersistWriteHook = null;
    debugSessionLookHook = null;
    debugViewKeyLinkErrno = null;
    debugViewKeyAllowRenameFallback = true;
    dir.deleteSync(recursive: true);
  });

  void duringTheSave(void Function() then) => debugSessionPersistWriteHook = () async {
        debugSessionPersistWriteHook = null;
        then();
      };
  Future<Object?> refusal(Future<void> Function() save) async {
    try {
      await save();
      return null;
    } catch (e) {
      return e;
    }
  }

  List<String> parts() => [for (final f in dir.listSync()) if (f.path.endsWith('.tmp')) f.path];

  for (final pw in [_pw, 'another-one-1']) {
    final how = pw == _pw ? 'the same password' : 'another password';

    test('it comes back while the first save is made, $how: it stays as it is', () async {
      final s = ShearSession(store: file);
      final id = (await s.loadOrCreate())!;
      duringTheSave(() => file.writeAsBytesSync(old));
      final e = await refusal(() => s.setPassword(pw, confirm: pw));
      expect(file.readAsBytesSync(), old);
      expect(e, isA<StateError>().having((e) => e.message, 'message', kErrSessionOther));
      expect(sessionSaveMetOther(e), isTrue);
      expect(s.identity!.seedBytes, id.seedBytes, reason: 'the new wallet stays in memory');
      expect(parts(), isEmpty);
      // The next try finds it there, and is refused too.
      expect(sessionSaveMetOther(await refusal(() => s.setPassword(pw, confirm: pw))), isTrue);
      expect(file.readAsBytesSync(), old);
      expect((await ShearSession(store: file).unlock(_pw)).seedBytes, isNot(id.seedBytes));
    });

    for (final gone in [true, false]) {
      test('it comes back while a later save is made, $how, ${gone ? 'to an empty place' : 'over the file of this wallet'}: it stays as it is', () async {
        final s = ShearSession(store: file);
        final id = (await s.loadOrCreate())!;
        await s.setPassword(pw, confirm: pw);
        if (gone) file.deleteSync();
        duringTheSave(() => file.writeAsBytesSync(old));
        final e = await refusal(s.persist);
        expect(file.readAsBytesSync(), old);
        expect(e, isA<StateError>().having((e) => e.message, 'message', kErrSessionOther));
        expect(s.identity!.seedBytes, id.seedBytes);
        expect(s.password, pw, reason: 'the wallet stays open');
        expect(parts(), isEmpty);
        expect(sessionSaveMetOther(await refusal(s.persist)), isTrue);
        expect(file.readAsBytesSync(), old);
        // Moved away again: this wallet is saved.
        file.deleteSync();
        await s.persist();
        expect((await ShearSession(store: file).unlock(pw)).seedBytes, id.seedBytes);
      });
    }

    test('half of it comes back, $how: the save is refused and the half stays as it is', () async {
      final s = ShearSession(store: file);
      await s.loadOrCreate();
      await s.setPassword(pw, confirm: pw);
      final half = old.sublist(0, old.length ~/ 2);
      file.writeAsBytesSync(half);
      expect(await refusal(s.persist), isNotNull);
      expect(file.readAsBytesSync(), half);
      file.deleteSync();
      duringTheSave(() => file.writeAsBytesSync(half));
      expect(await refusal(s.persist), isNotNull);
      expect(file.readAsBytesSync(), half);
    });
  }

  for (final (how, errno) in [('the system links it', null), ('a disk that knows no links', 1)]) {
    test('to an empty place the file goes only when nothing is there: $how', () {
      debugViewKeyLinkErrno = errno;
      final from = File('${dir.path}/new')..writeAsStringSync('new');
      file.writeAsBytesSync(old);
      expect(moveToEmptyPlace(from.path, file.path), isFalse);
      expect(file.readAsBytesSync(), old);
      expect(from.readAsStringSync(), 'new');
      file.deleteSync();
      expect(moveToEmptyPlace(from.path, file.path), isTrue);
      expect(file.readAsStringSync(), 'new');
      expect(from.existsSync(), isFalse);
    });
  }

  test('a disk that knows no such move at all: the name is taken first, only if it is free', () {
    debugViewKeyLinkErrno = 1;
    debugViewKeyAllowRenameFallback = false;
    file.writeAsBytesSync(old);
    expect(() => writeSessionFile(file.path, {'kind': 'test'}, over: kNoSessionFile), throwsA(isA<StateError>().having((e) => e.message, 'message', kErrSessionOther)));
    expect(file.readAsBytesSync(), old);
    file.deleteSync();
    writeSessionFile(file.path, {'kind': 'test'}, over: kNoSessionFile);
    expect(file.readAsStringSync(), '{"kind":"test"}');
    expect(parts(), isEmpty);
  });

  test('stopped between taking the name and the move: the empty file is no hindrance, and the part beside it stays', () async {
    file.writeAsBytesSync([]);
    final part = File('${file.path}.4242.123456.tmp')..writeAsStringSync('sealed');
    final s = ShearSession(store: file);
    final id = (await s.loadOrCreate())!;
    expect(s.needsPasswordSet, isTrue);
    await s.setPassword(_pw, confirm: _pw);
    await s.persist();
    expect(part.readAsStringSync(), 'sealed');
    expect((await ShearSession(store: file).unlock(_pw)).seedBytes, id.seedBytes);
  });

  test('a refused wallet that is open can still be backed up, and the backup is that wallet', () async {
    final s = ShearSession(store: file);
    final id = (await s.loadOrCreate())!;
    await s.setPassword('another-one-1', confirm: 'another-one-1');
    s.qrState = {'v': 1, 'mark': 'mine'};
    duringTheSave(() => file.writeAsBytesSync(old));
    expect(sessionSaveMetOther(await refusal(s.persist)), isTrue);
    final to = File('${dir.path}/backup/shewall.bin')..parent.createSync();
    await exportEncryptedShewall(identity: s.identity!, ledger: ShearLedger(), password: s.password!, dest: to, flux: s.fluxBackup());
    Map<String, dynamic>? flux;
    final back = await importEncryptedShewall(src: to, password: 'another-one-1', ledger: ShearLedger(), onFlux: (f) => flux = f);
    expect(back.seedBytes, id.seedBytes);
    // Taken as the wallet's own import takes it.
    final restored = ShearSession(store: File('${dir.path}/restored/session.json'))..applyFluxBackup(flux!);
    expect(restored.qrState!['mark'], 'mine');
    expect(file.readAsBytesSync(), old);
  });

  test('before a password is set nothing speaks of a backup: there is none to make yet', () async {
    expect(kSessionOtherText.toLowerCase(), isNot(contains('backup')));
    final src = File('lib/main.dart').readAsStringSync();
    final at = src.indexOf('await session.setPassword(pw, confirm: confirm);');
    expect(src.substring(at, src.indexOf('await _enterWallet(pw);', at)).toLowerCase(), isNot(contains('backup')));
  });

  group('an ordinary save is never taken for that:', () {
    Future<ShearSession> open() async {
      final s = ShearSession(store: file);
      await s.loadOrCreate();
      await s.setPassword(_pw, confirm: _pw);
      return s;
    }

    test('saves close together, and from two windows', () async {
      final a = await open();
      await Future.wait([for (var i = 0; i < 6; i++) a.persist()]);
      final b = ShearSession(store: file);
      await b.unlock(_pw);
      await Future.wait([a.persist(), b.persist(), a.persist(), b.persist(), a.persistDurable(), b.persistDurable()]);
    });

    test('a lock during a save, and the unlock after it', () async {
      final a = await open();
      final saving = a.persist();
      a.identity = null;
      await saving;
      await a.unlock(_pw);
      await a.persist();
    });

    test('a password change between saves of the same window', () async {
      final a = await open();
      final all = [a.persist(), a.setPassword('another-one-1', confirm: 'another-one-1'), a.persist(), a.persist()];
      await Future.wait(all);
      await a.persist();
      expect((await ShearSession(store: file).unlock('another-one-1')).seedBytes, a.identity!.seedBytes);
    });

    test('a wallet restored from its backup', () async {
      final a = await open();
      final to = File('${dir.path}/backup/shewall.bin')..parent.createSync();
      await exportEncryptedShewall(identity: a.identity!, ledger: ShearLedger(), password: _pw, dest: to, flux: a.fluxBackup());
      file.deleteSync();
      final b = ShearSession(store: file);
      await b.loadOrCreate();
      b.identity = await importEncryptedShewall(src: to, password: _pw, ledger: ShearLedger());
      await b.setPassword(_pw, confirm: _pw);
      await b.persist();
      expect((await ShearSession(store: file).unlock(_pw)).seedBytes, a.identity!.seedBytes);
    });

    test('a program that touches the time of the file, also during the save', () async {
      final a = await open();
      file.setLastModifiedSync(DateTime.now().add(const Duration(hours: 1)));
      await a.persist();
      duringTheSave(() => file.setLastModifiedSync(DateTime(2020)));
      await a.persist();
    });

    test('the file goes away during a save: it is written anew', () async {
      final a = await open();
      duringTheSave(file.deleteSync);
      await a.persist();
      expect((await ShearSession(store: file).unlock(_pw)).seedBytes, a.identity!.seedBytes);
    });

    test('a program that holds the file for a moment: the save fails as the system says, and the next one lands', () {
      file.writeAsBytesSync(old);
      final mark = sessionFileMarkOf(file);
      debugSessionLookHook = () => throw const FileSystemException('held by another program');
      Object? e;
      try {
        writeSessionFile(file.path, {'kind': 'test'}, over: mark);
      } catch (x) {
        e = x;
      }
      expect(e, isA<FileSystemException>());
      expect(sessionSaveMetOther(e), isFalse);
      expect(file.readAsBytesSync(), old);
      expect(parts(), isEmpty);
      debugSessionLookHook = null;
      writeSessionFile(file.path, {'kind': 'test'}, over: mark);
      expect(file.readAsStringSync(), '{"kind":"test"}');
    });
  });

  test('what the user is told names no place on the disk', () {
    expect(kSessionOtherText, contains('was not touched'));
    expect(kSessionOtherText, contains('NOT saved'));
    expect(sessionSaveMetOther(const FileSystemException('no space left')), isFalse);
    expect(sessionSaveMetOther(StateError(kErrSessionChanged)), isFalse);
    final src = File('lib/main.dart').readAsStringSync();
    final at = src.indexOf('await session.setPassword(pw, confirm: confirm);');
    expect(src.substring(at, src.indexOf('await _enterWallet(pw);', at)), contains(r"? '$kSessionOtherText No password was set."));
    expect(src, contains(r"metOther ? '$kSessionOtherText Your backup file is as it was.'"), reason: 'an import says it too');
  });
}
