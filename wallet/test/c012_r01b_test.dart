// C-012 R01b red tests. Each one fails on the pre-fix tree.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

String _hex(Uint8List b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('C-012 PA-P3-3 rememberedStealth is dest -> ephPub hex', () {
    final sessionSrc = File('lib/shear_session.dart').readAsStringSync();
    final ledgerSrc = File('lib/shear_ledger.dart').readAsStringSync();
    expect(sessionSrc, contains('dest -> ephPub hex'));
    expect(ledgerSrc, contains('dest -> ephPub hex'));
  });

  test('C-012 WH-R12-3 directory fsync runs after writeSessionFile renames', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('c012-dirsync-');
    addTearDown(() {
      debugSessionDirFsyncHook = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final path = '${dir.path}/session.json';
    var ran = false;
    debugSessionDirFsyncHook = () {
      ran = true;
      expect(File(path).existsSync(), isTrue, reason: 'fsync is after the rename');
    };
    writeSessionFile(path, <String, dynamic>{'kind': 'c012'});
    expect(ran, isTrue, reason: 'the directory fsync hook ran');
  });

  test('C-012 PA-P3-2 fork files are mode 600', () {
    if (Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('c012-fork-mode-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final header = '${dir.path}/verified-headers.json';
    writeForkPoint(header, 1, 10, writer: 'ui');
    clearForkPoint(header, 1);
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.fork'))
        .toList();
    expect(files, isNotEmpty);
    for (final f in files) {
      expect(f.statSync().mode & 63, 0, reason: '${f.path} mode & 077');
    }
  });

  test('C-012 PA-P3-1 refuse lines do not print the wallet directory', () async {
    final dir = Directory.systemTemp.createTempSync('c012-cli-refuse-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final pw = File('${dir.path}/pw')..writeAsStringSync('correct-horse');
    final confirm = File('${dir.path}/pw2')..writeAsStringSync('correct-horse');
    final created = await runShearCli([
      'create',
      '--store',
      store.path,
      '--password-file',
      pw.path,
      '--confirm-file',
      confirm.path,
    ], stdout: StringBuffer(), stderr: StringBuffer());
    expect(created, 0);
    final err = StringBuffer();
    final again = await runShearCli([
      'create',
      '--store',
      store.path,
      '--password-file',
      pw.path,
      '--confirm-file',
      confirm.path,
    ], stdout: StringBuffer(), stderr: err);
    expect(again, 2);
    expect(err.toString(), contains('wallet_already_stored'));
    expect(err.toString().contains(dir.path), isFalse, reason: 'no absolute wallet dir');
    final restoreErr = StringBuffer();
    final shewall = File('${dir.path}/shewall.bin');
    final restored = await runShearCli([
      'restore',
      '--store',
      store.path,
      '--file',
      shewall.path,
      '--password-file',
      pw.path,
    ], stdout: StringBuffer(), stderr: restoreErr);
    expect(restored, 2);
    expect(restoreErr.toString(), contains('wallet_already_stored'));
    expect(restoreErr.toString().contains(dir.path), isFalse);
  });

  test('C-012 WH-R12-4 two writers do not drop each other stealth keys', () async {
    final dir = Directory.systemTemp.createTempSync('c012-two-writers-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    const aaa = 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq';
    const bbb = 'ssa1rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr';
    const ccc = 'ssa1ssssssssssssssssssssssssssssssssssssssssssssssssssssssssss';
    const ephA = '11';
    const ephB = '22';
    const ephC = '33';
    final a = ShearSession(store: File('${dir.path}/session.json'));
    await a.loadOrCreate();
    await a.setPassword('correct-horse');
    a.rememberedStealth = {aaa: ephA * 32};
    await a.persist();
    final b = ShearSession(store: a.store);
    await b.unlock('correct-horse');
    b.rememberedStealth = {bbb: ephB * 32};
    a.rememberedStealth = {ccc: ephC * 32};
    await Future.wait([a.persist(), b.persist()]);
    final again = ShearSession(store: a.store);
    await again.unlock('correct-horse');
    expect(again.rememberedStealth[aaa], ephA * 32, reason: 'the key already on disk survives');
    expect(again.rememberedStealth[bbb], ephB * 32, reason: 'the second writer key survives');
    expect(again.rememberedStealth[ccc], ephC * 32, reason: 'the first writer key survives');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('C-012 WH-R12-1 import puts a non-derived stealth key on disk before follow', (tester) async {
    final dir = Directory.systemTemp.createTempSync('c012-import-key-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final id = createIdentity();
    final srcLedger = ShearLedger()..bindIdentity(id);
    final pay = silentPay(id.paymentCodeFull);
    expect(pay, isNotNull, reason: 'full scan||spend||B yields a stealth dest');
    final home = srcLedger.homeDest(id.address, paymentCode: id.paymentCode);
    expect(pay!.dest, isNot(home), reason: 'the dest is not the indexed home dest');
    srcLedger.restoreStealthDests({pay.dest: _hex(pay.ephPub)});
    expect(srcLedger.exportStealthDests()[pay.dest], _hex(pay.ephPub), reason: 'the backup ledger holds the key');
    final shewall = await tester.runAsync(() => exportEncryptedShewall(
      identity: id,
      ledger: srcLedger,
      password: 'correct-horse',
      dest: File('${dir.path}/shewall.bin'),
    ));
    expect(shewall, isNotNull);
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() => session.loadOrCreate());
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger(),
      skipPoolSync: true,
      importSrc: () => shewall!,
    ));
    await tester.pump();
    expect(find.text('Import shewall.bin'), findsWidgets);
    await tester.enterText(find.byType(TextField).first, 'correct-horse');
    await tester.pump();
    // Argon2id does not finish on the fake clock. importShewallNow is the Import button.
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    await tester.runAsync(() => state.importShewallNow());
    await tester.pump();
    final again = ShearSession(store: session.store);
    final opened = await tester.runAsync(() => again.unlock('correct-horse'));
    expect(opened!.paymentCode, id.paymentCode);
    expect(again.rememberedStealth[pay.dest], _hex(pay.ephPub), reason: 'reopen from disk, before follow, has the key');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('C-012 WH-R12-2 unlocked import is refused and session.json is unchanged', (tester) async {
    final dir = Directory.systemTemp.createTempSync('c012-import-refuse-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final kept = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() => kept.loadOrCreate());
    await tester.runAsync(() => kept.setPassword('correct-horse'));
    final otherId = createIdentity();
    final otherLedger = ShearLedger()..bindIdentity(otherId);
    final foreign = await tester.runAsync(() => exportEncryptedShewall(
      identity: otherId,
      ledger: otherLedger,
      password: 'correct-horse',
      dest: File('${dir.path}/other.bin'),
    ));
    expect(foreign, isNotNull);
    final shown = ShearSession(store: kept.store);
    await tester.runAsync(() => shown.loadOrCreate());
    await tester.pumpWidget(ShearWalletApp(
      session: shown,
      ledger: ShearLedger(),
      skipPoolSync: true,
      importSrc: () => foreign!,
    ));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'correct-horse');
    await tester.pump();
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    // Argon2id does not finish on the fake clock. unlockNow is the Unlock button.
    await tester.runAsync(() => state.unlockNow());
    await tester.pump();
    expect(state.unlocked, isTrue, reason: 'the stored wallet is unlocked before import');
    final before = kept.store.readAsBytesSync();
    await tester.runAsync(() => state.importShewallNow());
    await tester.pump();
    expect(find.textContaining('replace'), findsNothing);
    expect(find.textContaining('Replace'), findsNothing);
    expect(kept.store.readAsBytesSync(), before, reason: 'session.json byte-identical');
    expect(find.textContaining('already stored'), findsWidgets);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
