import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_shewall.dart';
import 'package:shear_wallet/shear_vortex.dart';

void main() {
  test('CLI help lists every GUI surface including sign, vote, vort1, rewards, Closure', () async {
    final out = StringBuffer();
    final code = await runShearCli(['help'], stdout: out, stderr: StringBuffer());
    expect(code, 0);
    final text = out.toString();
    for (final cmd in kCliRootCommands) {
      expect(text.contains(cmd), isTrue, reason: 'help missing $cmd');
    }
    expect(kCliGuiCoverage.keys.toSet().containsAll(kCliRootCommands), isTrue);
    expect(text, contains('sign'));
    expect(text, contains('vote'));
    expect(text, contains('vort1'));
    expect(text, contains('rewards'));
    expect(text, contains('backup'));
    expect(text, contains('restore'));
    expect(text, contains('shear-v1'));
    expect(text, contains('A send uses a live ADMITv3 proof'));
    expect(text.toLowerCase(), isNot(contains('sends off')));
    expect(text.toLowerCase(), isNot(contains('until it ships')));
    expect(text.toLowerCase(), isNot(contains('has not shipped')));
    expect(text.toLowerCase(), isNot(contains('off until')));
    expect(text, isNot(contains('ADMITv1')));
    expect(text, isNot(contains('ADMITv2')));
    expect(text.toLowerCase(), isNot(contains('bucketed')));
    final sign = StringBuffer();
    expect(await runShearCli(['sign', '--help'], stdout: sign, stderr: StringBuffer()), 0);
    expect(sign.toString(), contains('A send uses a live ADMITv3 proof'));
    expect(sign.toString().toLowerCase(), isNot(contains('off until')));
    final send = StringBuffer();
    expect(await runShearCli(['send', '--help'], stdout: send, stderr: StringBuffer()), 0);
    expect(send.toString(), contains('A send uses a live ADMITv3 proof'));
    final version = StringBuffer();
    expect(await runShearCli(['version'], stdout: version, stderr: StringBuffer()), 0);
    expect(version.toString(), contains('GUI+CLI\nA send uses a live ADMITv3 proof'));
    expect(version.toString().toLowerCase(), isNot(contains('sends off')));
  });

  test('CLI nested --help for sign / vortex / reserve / rewards', () async {
    for (final cmd in ['sign', 'vortex', 'reserve', 'rewards', 'backup', 'restore']) {
      final out = StringBuffer();
      final code = await runShearCli([cmd, '--help'], stdout: out, stderr: StringBuffer());
      expect(code, 0, reason: cmd);
      expect(out.toString(), contains(cmd));
    }
  });

  // Z14/Z15: the --dry-run help of send and sign says what a dry run does,
  // in the words its own line prints: a send, flow or lock dry run plans and
  // is not signed; a vote dry run is signed; none posts or saves.
  test('Z14/Z15: send and sign --dry-run help say what the dry run prints, and claim no signature a plan does not make',
      () async {
    Future<String> help(String cmd) async {
      final out = StringBuffer();
      expect(await runShearCli([cmd, '--help'], stdout: out, stderr: StringBuffer()), 0, reason: cmd);
      return out.toString();
    }

    final send = await help('send');
    expect(send, contains('  --dry-run              read and plan locally; not signed, not posted, nothing saved\n'));
    expect(send, contains('A send signs with the spend key (same as GUI Send); a dry run signs nothing.\n'));
    expect(send, isNot(contains('\nSigns with the spend key')));
    final sign = await help('sign');
    expect(
      sign,
      contains('  --dry-run   read and plan locally; flow and lock are not signed, a vote is signed; '
          'nothing is posted or saved\n'),
    );
    // The lines the dry runs print say the same.
    expect(cliDryRunPlannedLine('send'), 'dry run  send  (planned locally; not signed, not posted, nothing saved)');
    expect(cliDryRunPlannedLine('lock'), 'dry run  lock  (planned locally; not signed, not posted, nothing saved)');
    expect(cliDryRunLine('vote', 'leaf-vote-00'), 'dry run  vote  tx leaf-vote-00  (signed locally; not posted, nothing saved)');
  });

  test('CLI refuses shear-v1 (mainnet not cut)', () async {
    final err = StringBuffer();
    final code = await runShearCli(
      ['status', '--network', 'shear-v1'],
      stdout: StringBuffer(),
      stderr: err,
    );
    expect(code, 3);
    expect(err.toString(), contains('clock_wait'));
  });

  test('CLI create → dest → backup → restore uses the same shewall.bin as GUI', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final pwFile = File('${dir.path}/pw')..writeAsStringSync('correct-horse');
    final confirm = File('${dir.path}/pw2')..writeAsStringSync('correct-horse');
    final out = StringBuffer();
    var code = await runShearCli([
      'create',
      '--store',
      store.path,
      '--password-file',
      pwFile.path,
      '--confirm-file',
      confirm.path,
    ], stdout: out, stderr: StringBuffer());
    expect(code, 0, reason: out.toString());
    expect(out.toString(), contains('she1'));

    final destOut = StringBuffer();
    code = await runShearCli([
      'dest',
      '--store',
      store.path,
      '--password-file',
      pwFile.path,
    ], stdout: destOut, stderr: StringBuffer());
    expect(code, 0);
    final dest = destOut.toString().trim();
    expect(dest.startsWith('ssa1'), isTrue);

    final backup = File('${dir.path}/shewall.bin');
    final bakOut = StringBuffer();
    code = await runShearCli([
      'backup',
      '--store',
      store.path,
      '--password-file',
      pwFile.path,
      '--out',
      backup.path,
    ], stdout: bakOut, stderr: StringBuffer());
    expect(code, 0, reason: bakOut.toString());
    expect(backup.existsSync(), isTrue);
    final raw = backup.readAsBytesSync();
    expect(raw[0], isNot(0x7b), reason: 'shewall.bin must not be JSON');
    expect(String.fromCharCodes(raw.take(shewallEncKind.length)), shewallEncKind);

    // GUI import path opens the CLI backup.
    final guiLedger = ShearLedger();
    final imported = await importEncryptedShewall(
      src: backup,
      password: 'correct-horse',
      ledger: guiLedger,
    );
    expect(imported.paymentCode, startsWith('she1'));
    expect(kBookMagic, 'shear-testnet-v13');

    final store2 = File('${dir.path}/session2.json');
    final restOut = StringBuffer();
    code = await runShearCli([
      'restore',
      '--store',
      store2.path,
      '--file',
      backup.path,
      '--password-file',
      pwFile.path,
    ], stdout: restOut, stderr: StringBuffer());
    expect(code, 0, reason: restOut.toString());
    expect(restOut.toString(), contains(imported.paymentCode));

    final idOut = StringBuffer();
    code = await runShearCli([
      'id',
      '--store',
      store2.path,
      '--password-file',
      pwFile.path,
    ], stdout: idOut, stderr: StringBuffer());
    expect(code, 0);
    expect(idOut.toString().trim(), imported.paymentCode);
  });

  test('CLI dest prints homeDest twice for the same store', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-dest-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final pwFile = File('${dir.path}/pw')..writeAsStringSync('correct-horse');
    final confirm = File('${dir.path}/pw2')..writeAsStringSync('correct-horse');
    final created = StringBuffer();
    var code = await runShearCli([
      'create',
      '--store',
      store.path,
      '--password-file',
      pwFile.path,
      '--confirm-file',
      confirm.path,
    ], stdout: created, stderr: StringBuffer());
    expect(code, 0, reason: created.toString());

    Future<String> destOnce() async {
      final destOut = StringBuffer();
      final destCode = await runShearCli([
        'dest',
        '--store',
        store.path,
        '--password-file',
        pwFile.path,
      ], stdout: destOut, stderr: StringBuffer());
      expect(destCode, 0, reason: destOut.toString());
      return destOut.toString().trim();
    }

    final first = await destOnce();
    final second = await destOnce();
    expect(first.startsWith('ssa1'), isTrue);
    expect(second, first);

    final session = ShearSession(store: store);
    final id = await session.unlock('correct-horse');
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    // R01a D2 (Raskul: "Dedicated mining dest"): dest is the wallet's
    // one-time mining dest, never the home dest.
    final mining = ledger.miningDest(id.address, paymentCode: id.paymentCode);
    expect(first, mining);
    expect(first, isNot(home));

    final recOut = StringBuffer();
    code = await runShearCli([
      'receive',
      '--store',
      store.path,
      '--password-file',
      pwFile.path,
    ], stdout: recOut, stderr: StringBuffer());
    expect(code, 0, reason: recOut.toString());
    final received = recOut.toString().trim();
    expect(received.startsWith('ssa1'), isTrue);
    expect(received, isNot(home));
    // The CLI keeps the ephemeral key of its own stealth dest, so a restart
    // (or a backup) still holds it as the wallet's (PA routed: CLI path).
    final after = ShearSession(store: store);
    await after.unlock('correct-horse');
    expect(after.rememberedStealth.keys, contains(received));
    final reloaded = ShearLedger()..bindIdentity(id);
    reloaded.restoreStealthDests(after.rememberedStealth);
    expect(reloaded.moneyDests(id.address, paymentCode: id.paymentCode), contains(received));
    expect(await destOnce(), mining);
  });

  test('v1 shewall.bin still restores (Closure migrate) then reseals v2', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-v1-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final id = createIdentity();
    final ledger = ShearLedger();
    ledger.viewSecret = id.viewKey;
    final packed = exportShewall(identity: id, ledger: ledger, vortices: const [reserveVortice]);
    final v1 = await sealShewallBinPbkdf2(packed, 'correct-horse');
    expect(shewallNeedsMigrate(v1), isTrue);
    final src = File('${dir.path}/old.bin')..writeAsBytesSync(v1);

    final opened = await openShewallBin(v1, 'correct-horse');
    final restored = importShewall(opened, ShearLedger());
    expect(restored.paymentCode, id.paymentCode);

    final dest = File('${dir.path}/new.bin');
    await exportEncryptedShewall(
      identity: restored,
      ledger: ShearLedger(),
      password: 'correct-horse',
      dest: dest,
    );
    final v2 = dest.readAsBytesSync();
    expect(shewallNeedsMigrate(v2), isFalse);
    final again = await importEncryptedShewall(src: dest, password: 'correct-horse', ledger: ShearLedger());
    expect(again.paymentCode, id.paymentCode);

    final store = File('${dir.path}/s.json');
    final pw = File('${dir.path}/pw')..writeAsStringSync('correct-horse');
    final out = StringBuffer();
    final code = await runShearCli([
      'restore',
      '--store',
      store.path,
      '--file',
      src.path,
      '--password-file',
      pw.path,
    ], stdout: out, stderr: StringBuffer());
    expect(code, 0, reason: out.toString());
  });

  test('GUI exportEncryptedShewall file restores via CLI', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-gui-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final id = createIdentity();
    final ledger = ShearLedger();
    ledger.viewSecret = id.viewKey;
    final dest = File('${dir.path}/shewall.bin');
    await exportEncryptedShewall(
      identity: id,
      ledger: ledger,
      password: 'correct-horse',
      dest: dest,
      vortices: const [reserveVortice],
    );
    final store = File('${dir.path}/session.json');
    final pw = File('${dir.path}/pw')..writeAsStringSync('correct-horse');
    final out = StringBuffer();
    final code = await runShearCli([
      'restore',
      '--store',
      store.path,
      '--file',
      dest.path,
      '--password-file',
      pw.path,
    ], stdout: out, stderr: StringBuffer());
    expect(code, 0, reason: out.toString());
    expect(out.toString(), contains(id.paymentCode));
  });

  test('R9 (WH F-N37, CA R8-1, Supply S8-2): the CLI send hook writes its new stealth dests to the session before a post', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-send-keep-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final session = ShearSession(store: store);
    await session.loadOrCreate();
    final id = createIdentity();
    session.identity = id;
    await session.setPassword('correct-horse');
    final ledger = ShearLedger()..bindIdentity(id);
    wireCliStealthPersist(ledger, session);
    expect(ledger.durablePersist, isNotNull);
    final change = ledger.allocateChangeDest(id.address, from: ledger.homeDest(id.address, paymentCode: id.paymentCode), paymentCode: id.paymentCode);
    await ledger.durablePersist!();
    final again = ShearSession(store: store);
    await again.unlock('correct-horse');
    expect(again.rememberedStealth.keys, contains(change));
    expect(again.rememberedDests, contains(change));
  });

  test('R10 (Supply S9-1, WH F-N43, CA R9-2a): the CLI send wires the hook, and bind and restore carry the stealth map', () {
    final src = File('lib/shear_cli.dart').readAsStringSync();
    final send = src.indexOf('Future<int> _send(');
    expect(send, greaterThan(0));
    final bind = src.indexOf('_bindLedger(ledger, id, session);', send);
    // Z5: the hook is wired for a dry run too; a dry-run session writes
    // nothing (its one save guard), set before the session is opened.
    final dryGuard = src.indexOf('session.dryRun = dry;', send);
    final wire = src.indexOf('wireCliStealthPersist(ledger, session);', send);
    final post = src.indexOf('sendSpendableSum(', send);
    expect(dryGuard, greaterThan(send));
    expect(bind, greaterThan(dryGuard), reason: 'the dry-run guard is set before the session is bound');
    expect(wire, greaterThan(bind));
    expect(post, greaterThan(wire), reason: 'the hook is set before the send');
    final bindFn = src.substring(src.indexOf('void _bindLedger('), src.indexOf('String _voteChoice('));
    expect(bindFn, contains("'stealth': session.rememberedStealth"));
    expect(src, contains('session.rememberedStealth = ledger.exportStealthDests();'));
  });

  test('R11 (WH F-N45, sweep #5): receive and dest on a store that does not exist print no payable dest', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-nostore-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final pw = File('${dir.path}/pw.txt')..writeAsStringSync('correct-horse');
    for (final cmd in ['receive', 'dest']) {
      final out = StringBuffer();
      final code = await runShearCli([cmd, '--store', '${dir.path}/missing.json', '--password-file', pw.path], stdout: out, stderr: StringBuffer());
      expect(code, isNot(0), reason: cmd);
      expect(out.toString(), isNot(contains('ssa1')), reason: cmd);
    }
    // The receive path prints only after a durable write.
    final src = File('lib/shear_cli.dart').readAsStringSync();
    final recv = src.substring(src.indexOf('Future<int> _receive('), src.indexOf('Future<int> _send('));
    expect(recv.indexOf('await session.persistDurable();'), lessThan(recv.indexOf('out.writeln(')));
    expect(recv.indexOf('await session.persistDurable();'), greaterThan(0));
  });

  test('R11 (sweep #1): the GUI enters a new wallet only after the sealed session is written', () {
    final src = File('lib/main.dart').readAsStringSync();
    final fn = src.substring(src.indexOf('Future<void> _setPasswordNow(String pw, String confirm) async {'));
    final seal = fn.indexOf('await session.setPassword(pw, confirm: confirm);');
    final enter = fn.indexOf('await _enterWallet(pw);');
    expect(seal, greaterThan(0));
    expect(enter, greaterThan(seal));
  });

  test('R12 (WH-R11-1, WH-R11-2, CA-R11-2): create, password, restore and reset never replace a stored wallet or print an unsaved one', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-guard-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final pw = File('${dir.path}/pw.txt')..writeAsStringSync('correct-horse');
    final pw2 = File('${dir.path}/pw2.txt')..writeAsStringSync('battery-staple-9');
    final store = File('${dir.path}/session.json');
    Future<int> cli(List<String> args, [StringBuffer? out]) => runShearCli(args, stdout: out ?? StringBuffer(), stderr: StringBuffer());
    expect(await cli(['create', '--store', store.path, '--password-file', pw.path]), 0);
    final kept = store.readAsStringSync();
    // A second create on the same store.
    expect(await cli(['create', '--store', store.path, '--password-file', pw2.path]), isNot(0));
    expect(store.readAsStringSync(), kept);
    // A password change without the old password.
    expect(await cli(['password', '--store', store.path, '--password-file', pw2.path]), isNot(0));
    expect(store.readAsStringSync(), kept);
    // A restore onto the stored wallet.
    final backup = File('${dir.path}/b.bin');
    expect(await cli(['backup', '--store', store.path, '--password-file', pw.path, '--out', backup.path]), 0);
    expect(await cli(['restore', '--store', store.path, '--password-file', pw.path, '--file', backup.path]), isNot(0));
    expect(store.readAsStringSync(), kept);
    // A reset with no password prints no address it cannot save.
    final fresh = File('${dir.path}/fresh.json');
    final out = StringBuffer();
    final code = await runShearCli(['reset', '--store', fresh.path], stdout: out, stderr: StringBuffer(), env: const <String, String>{});
    expect(code, isNot(0));
    expect(out.toString(), isNot(contains('she1')));
    // The GUI import refuses a stored wallet too (no widget import fixture exists).
    final main = File('lib/main.dart').readAsStringSync();
    final imp = main.substring(main.indexOf('Future<void> _importShewall('));
    expect(imp.indexOf('session.hasStoredWallet'), greaterThan(0));
    expect(imp.indexOf('session.hasStoredWallet'), lessThan(imp.indexOf('importEncryptedShewall(')));
  });
}
