import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ed25519.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_view_key.dart';
import 'package:shear_wallet/shear_view_key_ui.dart';

import 'support/she.dart';

void main() {
  test('view key export round-trips and is not a spend seed', () {
    final id = createIdentity();
    final log = ViewKeyLog();
    expect(exportViewKey(id, acknowledgeWarning: false, log: log), isNull);
    expect(log.text, contains('cannot spend'));
    expect(log.text.contains(id.viewKey), isFalse);
    expect(log.text.contains(id.seedHex), isFalse);

    final token = exportViewKey(id, acknowledgeWarning: true, log: log);
    expect(token, isNotNull);
    expect(token!.startsWith('svk1'), isTrue);
    expect(token.contains(id.viewKey), isFalse);
    expect(token.contains(id.seedHex), isFalse);

    final watch = importViewKey(token, log: log);
    expect(watch.viewKey, id.viewKey);
    expect(watch.address, id.address);
    expect(watch.paymentCode, isNot(contains(id.seedHex)));
    expect(watch.toString().contains(id.viewKey), isFalse);
    expect(log.text.contains(id.viewKey), isFalse);
    expect(log.text.contains(token), isFalse);
    expect(log.text.contains(id.seedHex), isFalse);
  });

  test('a view-only wallet cannot build a spend', () async {
    final id = createIdentity();
    final log = ViewKeyLog();
    final token = exportViewKey(id, acknowledgeWarning: true, log: log)!;
    final watch = importViewKey(token, log: log);
    final ledger = ShearLedger()..bindViewOnly(watch);
    expect(ledger.viewOnly, isTrue);
    expect(ledger.spendSeed, isNull);
    expect(
      () => ledger.spendFs1Notes(
        notes: const [],
        sealed: const [],
        fee: 1,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    final reserve = ShearReserve();
    expect(
      () => postMaturedWithdraws(
        ledger,
        reserve: reserve,
        dest: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        payout: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        nowMs: 1,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    // R1: the wallet has no roll path; a roll send is still refused as a
    // view-only spend first.
    expect(
      () => ledger.send(
        from: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        to: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        nanos: BigInt.zero,
        kind: 'roll',
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    expect(
      () => postReserveWithdraw(
        ledger,
        reserve: reserve,
        dest: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        payout: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        nowMs: 1,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    expect(
      () => postWalletRewardClaim(
        ledger,
        reserve: reserve,
        dest: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        payout: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        nowMs: 1,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    expect(
      () => castPlannedLeafVotes(
        ledger: ledger,
        reserve: reserve,
        planDir: '/tmp',
        dest: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        choice: 'hold',
        restFrame: id.address,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    await expectLater(
      ledger.sendSpendableSum(
        from: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        to: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        nanos: she('0.001'),
        local: true,
        restFrame: id.address,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    await expectLater(
      ledger.send(
        from: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        to: 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
        nanos: she('0.001'),
        local: true,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    expect(
      ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      BigInt.zero,
    );
    expect(log.text.contains(id.viewKey), isFalse);
    expect('${kErrViewOnly}'.contains(id.viewKey), isFalse);
  });

  test('audit received total matches the full wallet on a test chain', () {
    final id = createIdentity();
    final full = ShearLedger()..bindIdentity(id);
    final home = full.homeDest(id.address, paymentCode: id.paymentCode);
    final home20 = hash20FromAddress(home)!;
    final seed = full.spendSeed!;
    final stranger = createIdentity();
    final strangerLedger = ShearLedger()..bindIdentity(stranger);
    final strangerHome = strangerLedger.homeDest(
      stranger.address,
      paymentCode: stranger.paymentCode,
    );
    final stranger20 = hash20FromAddress(strangerHome)!;

    // R01c (docs/R01c-DESIGN.md 5.5): "One function decides 'is this output
    // mine by key', from the seed and the output as the chain holds it", and
    // "A note found only by key is kept under the home dest label". A
    // stranger's output is keyed to the stranger's seed, so [keySeed] is the
    // seed of the wallet the output pays.
    Map<String, dynamic> pot(Uint8List dest20, int nanos, {bool spentFlag = false, Uint8List? keySeed}) {
      final owner = keySeed ?? seed;
      // kind send keeps the public opening. pot/hash openings are dropped
      // unless a range proof is attached, which this chain does not carry.
      var n = sealCoinbaseNote(nanos, dest20: dest20, kind: 'send');
      n['admitPub'] = pointBytes(admitPub(admitScalarFromSeed(owner, {
        'kind': 'send',
        'noteCommit': n['noteCommit'],
        'commit': n['commit'],
      })));
      n = wrapNoteBlind(n, admitPub(admitBaseScalar(owner)));
      n.remove('r');
      n['dest20'] = dest20;
      n['height'] = 2;
      if (spentFlag) n['spent'] = true;
      return n;
    }

    final mineA = pot(home20, 250000000);
    final mineB = pot(home20, 100000000, spentFlag: true);
    final hidden = pot(home20, 50000000);
    hidden.remove('valueProof');
    hidden.remove('nanos');
    final foreign = pot(stranger20, 999, keySeed: strangerLedger.spendSeed!);
    final chain = ViewChain([
      ViewBlock(
        height: 2,
        vouts: [mineA, mineB, hidden, foreign],
        spendTags: ['ab' * 32],
      ),
    ]);

    final opened = (scanSealedVouts({
      'vouts': [mineA, mineB, hidden, foreign],
      'dests': [home],
      'dest': home,
      'spendSeed': seed,
    })['notes'] as List)
        .cast<Map>();
    var fullNanos = BigInt.zero;
    for (final note in opened) {
      final raw = note['verifiedNanos']?.toString();
      if (raw == null || raw.isEmpty) continue;
      fullNanos += BigInt.parse(raw);
    }
    expect(fullNanos, BigInt.from(350000000));

    final log = ViewKeyLog();
    final token = exportViewKey(id, acknowledgeWarning: true, log: log)!;
    final watch = importViewKey(token, log: log);
    log.line('crash ${id.viewKey} $token ${id.seedHex}');
    final audit = watch.audit(chain, log: log);
    expect(audit.receivedNanos, fullNanos);
    expect(audit.spendsNotice, kViewOnlySpendsNotice);
    expect(audit.spendsNotice.toLowerCase(), contains('cannot'));
    expect(audit.spendsNotice.toLowerCase(), contains('spend'));
    expect(audit.received, hasLength(3));
    expect(audit.received.where((r) => r.hidden).length, 1);
    expect(audit.spendTagsSeen, 1);
    expect(log.text.contains(id.viewKey), isFalse);
    expect(log.text.contains(token), isFalse);
    expect(log.text.contains(id.seedHex), isFalse);

    final watchLedger = ShearLedger()..bindViewOnly(watch);
    watchLedger.ingestChainTxs([
      {'height': 2, 'vout': chain.blocks.single.vouts},
    ]);
    expect(watchLedger.viewAudit, isNull);
    watchLedger.adoptBodyProvenViewRows([mineA]);
    expect(watchLedger.viewAudit?.receivedNanos, BigInt.from(250000000));
    watchLedger.adoptBodyProvenViewRows([mineA]);
    expect(watchLedger.viewAudit?.receivedNanos, BigInt.from(250000000));
    watchLedger.adoptBodyProvenViewRows([mineB, hidden, foreign]);
    expect(watchLedger.viewAudit?.receivedNanos, fullNanos);
    expect(watchLedger.viewOnly, isTrue);
    expect(
      watchLedger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      BigInt.zero,
    );
  });

  test('rebinding the same identity keeps the book, and a different wallet resets it', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.durablePersist = () async {};
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final receive = await ledger.allocateReceiveDestDurable(
      id.address,
      paymentCode: id.paymentCode,
    );
    final commit = Uint8List.fromList(List<int>.filled(32, 7));
    ledger.rememberNote({
      'kind': 'receive',
      'dest': home,
      'address': home,
      'commit': commit,
      'nanos': 180000000000,
      'verified': true,
      'height': 1,
    });
    ledger.mergeChainTx(ShearTx(
      id: 'land-1',
      from: 'coinbase',
      to: home,
      units: she('1.8'),
      kind: 'receive',
      height: 1,
      confirmed: false,
    ));
    ledger.bounceHeights([1]);
    ledger.settleTo(40);
    ledger.restoreSessionMerges([
      {'key': 'merge-1', 'state': 'posted', 'inputCommits': <String>[]},
    ]);
    final stealth = Map<String, String>.from(ledger.exportStealthDests());
    final dests = ledger.exportedDests().toSet();
    final notes = ledger.notes.length;
    final merges = ledger.pendingMerges.length;
    final spend = ledger.spendableNanos(home);
    final gen = ledger.debugStealthGen;
    final saved = ledger.debugStealthSavedGen;
    expect(stealth, isNotEmpty);
    expect(dests, contains(receive));
    expect(notes, greaterThan(0));
    expect(merges, 1);
    // W18: a history row with no note behind it is no figure and no gate.
    expect(spend, BigInt.zero);
    expect(gen, greaterThan(0));
    expect(saved, gen);
    ledger.mergeChainTx(ShearTx(
      id: 'send-pending',
      from: home,
      to: receive,
      units: she('0.2'),
      kind: 'send',
      confirmed: false,
    ));
    expect(ledger.pendingTxs(id.address).map((t) => t.id), contains('send-pending'));

    ledger.bindIdentity(id);
    expect(ledger.exportStealthDests(), stealth);
    expect(ledger.exportedDests().toSet(), dests);
    expect(ledger.notes, hasLength(notes));
    expect(ledger.pendingMerges, hasLength(merges));
    expect(ledger.spendableNanos(home), spend);
    expect(ledger.debugStealthGen, gen);
    expect(ledger.debugStealthSavedGen, saved);
    expect(ledger.spendSeed, isNotNull);
    expect(ledger.pendingTxs(id.address).map((t) => t.id), contains('send-pending'));

    final other = createIdentity();
    ledger.bindIdentity(other);
    expect(ledger.notes, isEmpty);
    expect(ledger.pendingMerges, isEmpty);
    // R01a D2: a bound wallet owns its mining dest from the bind on; nothing
    // of the first wallet's book stays.
    final otherMining = ledger.miningDest(other.address, paymentCode: other.paymentCode)!;
    expect(ledger.exportStealthDests().keys, [otherMining]);
    expect(ledger.exportedDests(), [otherMining]);
    expect(ledger.spendableNanos(home), BigInt.zero);
    expect(ledger.debugStealthGen, 1);
    expect(ledger.debugStealthSavedGen, 0);
    expect(ledger.viewOnly, isFalse);
    expect(ledger.spendSeed, isNotNull);
  });

  test('an empty-seed identity change drops the previous dest', () {
    final a = createIdentity();
    final maker = ShearLedger()..bindIdentity(a);
    final dest = maker.homeDest(a.address, paymentCode: a.paymentCode);
    final bareA = ShearIdentity(
      seedHex: '',
      address: a.address,
      viewKey: a.viewKey,
      paymentCode: a.paymentCode,
    );
    final ledger = ShearLedger()..bindIdentity(bareA);
    ledger.restoreDests([dest]);
    expect(ledger.exportedDests(), contains(dest));
    final b = createIdentity();
    ledger.bindIdentity(ShearIdentity(
      seedHex: '',
      address: b.address,
      viewKey: b.viewKey,
      paymentCode: b.paymentCode,
    ));
    expect(ledger.exportedDests(), isEmpty);
  });

  test('the view-key file is mode 0600 before the secret is written', () async {
    final dir = Directory.systemTemp.createTempSync('shear-view-mode-');
    addTearDown(() {
      debugViewKeyAtCreate = null;
      debugViewKeyBeforePublish = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final dest = File('${dir.path}/view.key');
    final secret = 'svk1-secret-not-yet';
    var saw = false;
    debugViewKeyAtCreate = (created, published) {
      saw = true;
      final mode = File(created).statSync().mode & 0x1ff;
      expect(mode, 0x180, reason: 'mode at creation, not after chmod');
      final folder = Directory(created).parent.statSync().mode & 0x1ff;
      expect(folder, 0x1c0, reason: 'private folder is 0700');
      expect(File(created).readAsStringSync().contains(secret), isFalse);
      expect(File(published).existsSync(), isFalse);
      expect(() => File(published).readAsStringSync(), throwsA(isA<FileSystemException>()));
    };
    debugViewKeyBeforePublish = (published) {
      File(published).writeAsStringSync('keep-me');
    };
    await expectLater(
      writePrivateText(dest.path, secret),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', 'view_key_exists')),
    );
    expect(saw, isTrue);
    expect(dest.readAsStringSync(), 'keep-me');
  });

  test('bindViewOnly drops the previous wallet and bindIdentity cannot restore it', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.creditReceive(to: home, units: she('1.5'));
    ledger.rememberNote({
      'kind': 'receive',
      'dest': home,
      'address': home,
      'nanos': 150000000000,
      'verified': true,
      'height': 2,
      'commit': Uint8List(32),
    });
    expect(ledger.notes, isNotEmpty);
    expect(ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode), greaterThan(BigInt.zero));
    final token = exportViewKey(id, acknowledgeWarning: true)!;
    final watch = importViewKey(token);
    ledger.bindViewOnly(watch);
    expect(ledger.viewOnly, isTrue);
    expect(ledger.spendSeed, isNull);
    expect(ledger.notes, isEmpty);
    expect(ledger.exportStealthDests(), isEmpty);
    expect(ledger.unconfirmedIncomingNanos(watch.address, paymentCode: watch.paymentCode), BigInt.zero);
    expect(ledger.spendableOwnedNanos(watch.address, paymentCode: watch.paymentCode), BigInt.zero);
    expect(ledger.viewAudit, isNull);
    expect(
      () => ledger.bindIdentity(id),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
    expect(ledger.viewOnly, isTrue);
    expect(ledger.spendSeed, isNull);
    expect(ledger.notes, isEmpty);
  });

  test('a posted send change is not received visible', () {
    final id = createIdentity();
    final full = ShearLedger()..bindIdentity(id);
    final home = full.homeDest(id.address, paymentCode: id.paymentCode);
    final home20 = hash20FromAddress(home)!;
    final seed = full.spendSeed!;
    final change = silentPay(id.paymentCodeFull)!;
    final change20 = hash20FromAddress(change.dest)!;
    // The posted body is compactSealedVout: kind send drops the value opening
    // and the address, and it does not carry ephPub. Same bytes sealFlowSpendVouts
    // hands to compactSealedVout.
    var changeNote = sealCoinbaseNote(4000, dest20: change20, kind: 'send');
    changeNote['dest20'] = change20;
    changeNote['address'] = change.dest;
    changeNote['ephPub'] = change.ephPub;
    final postedChange = compactSealedVout(changeNote);
    expect(postedChange.containsKey('address'), isFalse);
    expect(postedChange.containsKey('ephPub'), isFalse);
    expect(postedChange.containsKey('valueProof'), isFalse);
    final changeCommit = postedChange['commit'] as Uint8List;
    final changeBytes = changeCommit!;
    var incoming = sealCoinbaseNote(250000000, dest20: home20, kind: 'send');
    incoming['admitPub'] = pointBytes(admitPub(admitScalarFromSeed(seed, {
      'kind': 'send',
      'noteCommit': incoming['noteCommit'],
      'commit': incoming['commit'],
    })));
    incoming = wrapNoteBlind(incoming, admitPub(admitBaseScalar(seed)));
    incoming.remove('r');
    incoming['dest20'] = home20;
    final watch = importViewKey(exportViewKey(id, acknowledgeWarning: true)!);
    final audit = watch.audit(ViewChain([
      ViewBlock(height: 4, vouts: [postedChange, incoming], spendTags: ['ee' * 32]),
    ]));
    final changeHex = changeBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(audit.received.where((r) => r.commitHex == changeHex), isEmpty);
    expect(audit.received.where((r) => r.change), isEmpty);
    expect(audit.receivedNanos, BigInt.from(250000000));
    expect(kViewKeyWarning.toLowerCase(), contains('cannot see spends'));
  });

  test('view key source does not phone home', () {
    final src = File('lib/shear_view_key.dart').readAsStringSync();
    final ui = File('lib/shear_view_key_ui.dart').readAsStringSync();
    for (final text in [src, ui]) {
      expect(text.contains('http://'), isFalse);
      expect(text.contains('https://'), isFalse);
      expect(text.contains('viewKey='), isFalse);
    }
  });

  test('CLI export, audit, and watch-only send keep the key out of logs', () async {
    final dir = Directory.systemTemp.createTempSync('shear-view-key-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final pw = File('${dir.path}/pw')..writeAsStringSync('correct-horse');
    final confirm = File('${dir.path}/pw2')..writeAsStringSync('correct-horse');
    final err = StringBuffer();
    var out = StringBuffer();
    var code = await runShearCli([
      'create',
      '--store',
      store.path,
      '--password-file',
      pw.path,
      '--confirm-file',
      confirm.path,
    ], stdout: out, stderr: err);
    expect(code, 0, reason: err.toString());

    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'view-key',
      'export',
      '--store',
      store.path,
      '--password-file',
      pw.path,
    ], stdout: out, stderr: err);
    expect(code, 2);
    expect(err.toString(), contains(kViewKeyWarning));
    expect(out.toString(), isEmpty);

    final keyFile = File('${dir.path}/view.key');
    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'view-key',
      'export',
      '--acknowledge',
      '--out',
      keyFile.path,
      '--store',
      store.path,
      '--password-file',
      pw.path,
    ], stdout: out, stderr: err);
    expect(code, 0, reason: '${out}\n${err}');
    expect(err.toString(), contains(kViewKeyWarning));
    final token = keyFile.readAsStringSync().trim();
    expect(FileStat.statSync(keyFile.path).mode & 0x1ff, 0x180);
    expect(token.startsWith('svk1'), isTrue);
    expect(out.toString().contains(token), isFalse);
    expect(err.toString().contains(token), isFalse);

    final marker = File('${dir.path}/existing.key')..writeAsStringSync('keep-me');
    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'view-key',
      'export',
      '--acknowledge',
      '--out',
      marker.path,
      '--store',
      store.path,
      '--password-file',
      pw.path,
    ], stdout: out, stderr: err);
    expect(code, 2);
    expect(marker.readAsStringSync(), 'keep-me');
    expect(err.toString(), contains('view_key_exists'));
    expect(err.toString().contains(token), isFalse);

    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'view-key',
      'export',
      '--acknowledge',
      '--out',
      store.path,
      '--store',
      store.path,
      '--password-file',
      pw.path,
    ], stdout: out, stderr: err);
    expect(code, 2);
    expect(err.toString(), contains('view_key_store'));
    expect(File(store.path).readAsStringSync().contains(token), isFalse);

    final watchStore = File('${dir.path}/watch.json');
    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'view-key',
      'import',
      '--file',
      keyFile.path,
      '--store',
      watchStore.path,
    ], stdout: out, stderr: err);
    expect(code, 0, reason: '${out}\n${err}');
    expect(out.toString(), contains('cannot send'));
    expect(out.toString().contains(token), isFalse);
    expect(err.toString().contains(token), isFalse);

    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'send',
      '--store',
      watchStore.path,
      '--to',
      'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq',
      '--amount',
      '0.001',
    ], stdout: out, stderr: err);
    expect(code, 2);
    expect(err.toString(), contains(kErrViewOnly));
    expect(err.toString().contains(token), isFalse);
    expect(out.toString().contains(token), isFalse);

    for (final args in [
      ['sign', 'flow', '--to', 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq', '--amount', '0.001'],
      ['sign', 'pull', '--dest', 'ssa1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq', '--amount', '0.001'],
      ['reserve', 'lock', '--amount', '1'],
      ['reserve', 'vote', '--choice', 'hold'],
      ['rewards', '--claim'],
    ]) {
      out = StringBuffer();
      err.clear();
      code = await runShearCli([
        ...args,
        '--store',
        watchStore.path,
      ], stdout: out, stderr: err);
      expect(code, 2, reason: args.join(' '));
      expect(err.toString(), contains(kErrViewOnly), reason: args.join(' '));
      expect(err.toString().contains(token), isFalse, reason: args.join(' '));
    }

    final id = createIdentity();
    // The CLI wallet is the one that exported. Rebuild its chain from that
    // token so the audit command sees the same received sum.
    final watch = importViewKey(token);
    final home20 = hash20FromAddress(
      encodeDestAddress(destCommitFromSpendPub(watch.spendPub)),
    )!;
    var note = sealCoinbaseNote(250000000, dest20: home20, kind: 'pot');
    note['dest20'] = home20;
    note['height'] = 1;
    final chainFile = File('${dir.path}/chain.json');
    chainFile.writeAsStringSync(jsonEncode(viewChainToJson(ViewChain([
      ViewBlock(height: 1, vouts: [note], spendTags: ['cd' * 32]),
    ]))));
    out = StringBuffer();
    err.clear();
    code = await runShearCli([
      'audit',
      '--store',
      watchStore.path,
      '--chain',
      chainFile.path,
    ], stdout: out, stderr: err);
    expect(code, 0, reason: '${out}\n${err}');
    expect(out.toString(), contains('250000000'));
    expect(out.toString(), contains('cannot'));
    expect(out.toString().contains(token), isFalse);
    expect(out.toString().contains(watch.viewKey), isFalse);
    expect(err.toString().contains(token), isFalse);
    expect(err.toString().contains(watch.viewKey), isFalse);
    expect(id.address, isNotEmpty);
  });

  testWidgets('export warning is on screen before the key, and watch-only cannot send', (tester) async {
    String? minted;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ViewKeyExportPanel(
          warning: kViewKeyWarning,
          spendsNotice: kViewOnlySpendsNotice,
          onExport: () {
            minted = 'svk1example';
            return minted;
          },
        ),
      ),
    ));
    expect(find.text(kViewKeyWarning), findsOneWidget);
    expect(find.text('svk1example'), findsNothing);
    expect(tester.widget<FilledButton>(find.byKey(const Key('view-key-export'))).onPressed, isNull);
    await tester.tap(find.byKey(const Key('view-key-ack')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('view-key-export')));
    await tester.pump();
    expect(minted, 'svk1example');
    expect(find.text('svk1example'), findsOneWidget);
    expect(find.text(kViewOnlySpendsNotice), findsOneWidget);
    await tester.tap(find.byKey(const Key('view-key-hide')));
    await tester.pump();
    expect(find.text('svk1example'), findsNothing);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: ViewOnlyBanner()),
    ));
    expect(find.byKey(const Key('view-only-cannot-send')), findsOneWidget);
    expect(find.textContaining('cannot send'), findsOneWidget);
    expect(find.textContaining('cannot detect spends'), findsOneWidget);
  });

  testWidgets('watch import refuses a stored full wallet', (tester) async {
    final dir = Directory.systemTemp.createTempSync('shear-view-gui-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final session = ShearSession(store: store);
    final ident = createIdentity();
    session.identity = ident;
    await tester.runAsync(() async {
      await session.setPassword('correct-horse', confirm: 'correct-horse');
    });
    expect(session.hasStoredWallet, isTrue);
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    expect(state.unlocked, isTrue, reason: 'seed still ${state.id?.seedHex.isNotEmpty}');
    expect(state.id?.seedHex, ident.seedHex);
    state.tab = kTabs.indexOf('Closure');
    state.setState(() {});
    await tester.pump();
    final button = find.byKey(const Key('view-key-import-open'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(find.byKey(const Key('view-key-import-open')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('view-key-import-field')), 'svk1notarealkey');
    await tester.tap(find.byKey(const Key('view-key-import-go')));
    await tester.pump();
    expect(find.text('A full wallet is already stored here.'), findsOneWidget);
    expect(state.id?.seedHex, ident.seedHex);
    expect(state.ledger.viewOnly, isFalse);
    expect(state.ledger.spendSeed, isNotNull);
  });

  test('unlock after a watch session clears the view state and binds the seed', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.restoreDests([home]);
    ledger.bindViewOnly(importViewKey(exportViewKey(id, acknowledgeWarning: true)!));
    expect(ledger.viewOnly, isTrue);
    expect(ledger.spendSeed, isNull);
    expect(ledger.exportedDests(), isEmpty);
    ledger.prepareFullWalletUnlock();
    expect(ledger.viewOnly, isFalse);
    expect(ledger.spendSeed, isNull);
    expect(ledger.viewWallet, isNull);
    expect(ledger.viewAudit, isNull);
    ledger.bindIdentity(id);
    expect(ledger.viewOnly, isFalse);
    expect(ledger.spendSeed, isNotNull);
    expect(_bytesEq(ledger.spendSeed!, hexToBytes(id.seedHex)), isTrue);
    // R01a D2: the only dest after the unlock is the wallet's own mining dest.
    expect(ledger.exportedDests(), [ledger.miningDest(id.address, paymentCode: id.paymentCode)]);
  });

  test('adoptCreditFollow drops a follow for a different wallet', () async {
    final a = createIdentity();
    final ledger = ShearLedger()..bindIdentity(a);
    final home = ledger.homeDest(a.address, paymentCode: a.paymentCode);
    ledger.restoreDests([home]);
    final b = createIdentity();
    await ledger.adoptCreditFollow({
      'address': b.address,
      'seedHex': b.seedHex,
      'viewKey': b.viewKey,
      'paymentCode': b.paymentCode,
      'dests': <String>['not-ours'],
      'notes': <Object?>[],
      'txs': <Object?>[],
      'spentTags': <String>['cc'],
      'spentTagsFresh': true,
    });
    expect(_bytesEq(ledger.spendSeed!, hexToBytes(a.seedHex)), isTrue);
    expect(ledger.exportedDests(), contains(home));
    expect(ledger.exportedDests(), isNot(contains('not-ours')));
  });

  test('installCreditFollow seeds spent tags after the bind', () {
    final a = createIdentity();
    final b = createIdentity();
    final ledger = ShearLedger()..bindIdentity(a);
    ledger.installCreditFollow({
      'seedHex': b.seedHex,
      'address': b.address,
      'viewKey': b.viewKey,
      'paymentCode': b.paymentCode,
      'spentTags': <String>['aa'],
      'spentTagsFresh': true,
    });
    final spec = ledger.exportCreditFollow(restFrame: b.address, full: true);
    expect(spec['address'], b.address);
    expect(spec['spentTags'], contains('aa'));
  });

  test('view-only consolidate refuses before it spends', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.bindViewOnly(importViewKey(exportViewKey(id, acknowledgeWarning: true)!));
    expect(
      () => ledger.consolidateSpendableNotes(
        restFrame: id.address,
        spendSeed: Uint8List(32),
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrViewOnly)),
    );
  });

  test('a watch store from another network is refused', () async {
    final dir = Directory.systemTemp.createTempSync('shear-view-net-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final id = createIdentity();
    final token = exportViewKey(id, acknowledgeWarning: true)!;
    final path = '${dir.path}/watch.json';
    await writeViewOnlyStore(path, token);
    expect(readViewOnlyToken(path), token);
    final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    j['network'] = 'other-book';
    File(path).writeAsStringSync(jsonEncode(j));
    expect(readViewOnlyToken(path), isNull);
    expect(isViewOnlyStoreFile(path), isTrue);
  });

  test('export removes a stale private view-key folder and leaves the rest', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-sweep-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final stale = Directory(
      '${dir.path}/.shear-vk-4194302-${DateTime.now().microsecondsSinceEpoch - 61 * 1000000}',
    );
    stale.createSync();
    Process.runSync('chmod', ['700', stale.path]);
    File('${stale.path}/key').writeAsStringSync('leftover');
    final loose = Directory('${dir.path}/.shear-vk-open');
    loose.createSync();
    Process.runSync('chmod', ['755', loose.path]);
    File('${loose.path}/key').writeAsStringSync('keep');
    final foreign = Directory('${dir.path}/.shear-vk-extra');
    foreign.createSync();
    Process.runSync('chmod', ['700', foreign.path]);
    File('${foreign.path}/notes').writeAsStringSync('keep');
    final dest = File('${dir.path}/out.key');
    await writePrivateText(dest.path, 'svk1-sweep');
    expect(stale.existsSync(), isFalse);
    expect(File('${loose.path}/key').readAsStringSync(), 'keep');
    expect(File('${foreign.path}/notes').readAsStringSync(), 'keep');
    expect(dest.readAsStringSync(), 'svk1-sweep');
  });

  testWidgets('view-only disables consolidate and shewall export', (tester) async {
    final dir = Directory.systemTemp.createTempSync('shear-view-buttons-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final session = ShearSession(store: store);
    final ident = createIdentity();
    session.identity = ident;
    await tester.runAsync(() async {
      await session.setPassword('correct-horse', confirm: 'correct-horse');
    });
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    state.ledger.bindViewOnly(importViewKey(exportViewKey(ident, acknowledgeWarning: true)!));
    state.tab = kTabs.indexOf('Closure');
    state.setState(() {});
    await tester.pump();
    final export = find.text('Export shewall.bin');
    await tester.ensureVisible(export);
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Export shewall.bin')).onPressed,
      isNull,
    );
    state.tab = kTabs.indexOf('Flow');
    state.setState(() {});
    await tester.pump();
    final consolidate = tester.widget<OutlinedButton>(find.byKey(const Key('flow-consolidate')));
    expect(consolidate.onPressed, isNull);
  });

  testWidgets('the GUI refuses a CLI watch store', (tester) async {
    final dir = Directory.systemTemp.createTempSync('shear-view-cli-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final id = createIdentity();
    await tester.runAsync(() async {
      await writeViewOnlyStore(store.path, exportViewKey(id, acknowledgeWarning: true)!);
    });
    final before = store.readAsStringSync();
    final session = ShearSession(store: store);
    expect(isViewOnlyStoreFile(session.store.path), isTrue);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('watch-only view key'), findsOneWidget);
    expect(find.textContaining('cannot spend'), findsWidgets);
    expect(find.text('New password'), findsNothing);
    expect(session.identity, isNull);
    expect(store.readAsStringSync(), before);
  });

  testWidgets('the GUI refuses a watch store from another network', (tester) async {
    final dir = Directory.systemTemp.createTempSync('shear-view-foreign-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final id = createIdentity();
    await tester.runAsync(() async {
      await writeViewOnlyStore(store.path, exportViewKey(id, acknowledgeWarning: true)!);
    });
    final j = jsonDecode(store.readAsStringSync()) as Map<String, dynamic>;
    j['network'] = 'other-book';
    store.writeAsStringSync(jsonEncode(j));
    final before = store.readAsStringSync();
    expect(readViewOnlyToken(store.path), isNull);
    expect(isViewOnlyStoreFile(store.path), isTrue);
    final session = ShearSession(store: store);
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(kViewOnlyGuiRefusal), findsOneWidget);
    expect(find.text('New password'), findsNothing);
    expect(session.identity, isNull);
    expect(store.readAsStringSync(), before);
  });

  test('a second export does not sweep one this process is still writing', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-conc-');
    final held = Completer<void>();
    final release = Completer<void>();
    addTearDown(() {
      debugViewKeyHoldBeforePublish = null;
      if (!release.isCompleted) release.complete();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final destA = File('${dir.path}/a.key');
    final destB = File('${dir.path}/b.key');
    debugViewKeyHoldBeforePublish = (dest) async {
      if (dest != destA.path || held.isCompleted) return;
      held.complete();
      await release.future;
    };
    final pendingA = writePrivateText(destA.path, 'from-a');
    await held.future.timeout(const Duration(seconds: 10));
    await writePrivateText(destB.path, 'from-b');
    release.complete();
    await pendingA;
    expect(destA.readAsStringSync(), 'from-a');
    expect(destB.readAsStringSync(), 'from-b');
  });

  test('sweep removes a dead export and spares a live one and this process', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-owner-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    if (Platform.isLinux) {
      expect(Directory('/proc/1').existsSync(), isTrue);
    }
    final now = DateTime.now().microsecondsSinceEpoch;
    final ancient = now - 6 * 60 * 1000000;
    void own(String name) {
      final box = Directory('${dir.path}/$name');
      box.createSync();
      Process.runSync('chmod', ['700', box.path]);
      File('${box.path}/key').writeAsStringSync('temp');
    }
    own('.shear-vk-4194303-$now');
    own('.shear-vk-4194305-${now - 61 * 1000000}');
    final emptyOld = Directory('${dir.path}/.shear-vk-4194306-${now - 61 * 1000000}');
    emptyOld.createSync();
    Process.runSync('chmod', ['700', emptyOld.path]);
    own('.shear-vk-1-$now');
    own('.shear-vk-$pid-$ancient');
    own('.shear-vk-dead');
    await writePrivateText('${dir.path}/out.key', 'svk1-owner');
    expect(Directory('${dir.path}/.shear-vk-4194303-$now').existsSync(), isTrue);
    expect(Directory('${dir.path}/.shear-vk-4194305-${now - 61 * 1000000}').existsSync(), isFalse);
    expect(emptyOld.existsSync(), isFalse);
    expect(Directory('${dir.path}/.shear-vk-1-$now').existsSync(), isTrue);
    expect(Directory('${dir.path}/.shear-vk-$pid-$ancient').existsSync(), isTrue);
    expect(Directory('${dir.path}/.shear-vk-dead').existsSync(), isTrue);
    expect(File('${dir.path}/out.key').readAsStringSync(), 'svk1-owner');
  });

  test('a fresh dead-pid directory is spared', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-fresh-dead-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final now = DateTime.now().microsecondsSinceEpoch;
    final fresh = Directory('${dir.path}/.shear-vk-4194304-$now');
    fresh.createSync();
    Process.runSync('chmod', ['700', fresh.path]);
    File('${fresh.path}/key').writeAsStringSync('temp');
    await writePrivateText('${dir.path}/out.key', 'svk1-fresh');
    expect(fresh.existsSync(), isTrue);
    expect(File('${dir.path}/out.key').readAsStringSync(), 'svk1-fresh');
  });

  test('a plain temp write is not a protected owner-only DACL', () {
    final dir = Directory.systemTemp.createTempSync('shear-vk-plain-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final plain = File('${dir.path}/plain.key')..writeAsStringSync('svk1-plain');
    // icacls is not on this host. This is the /save text of that same write
    // into %TEMP%: inherited SYSTEM, Administrators, and BUILTIN\Users.
    const save = 'plain.key\nD:AI(A;ID;FA;;;SY)(A;ID;FA;;;BA)(A;ID;FA;;;BU)\n';
    print('plain file ${plain.path}');
    print(save);
    expect(protectedOwnerOnlyDaclError(save), isNotNull);
    expect(protectedOwnerOnlyDaclError('view.key\nD:P(A;;FA;;;OW)\n'), isNull);
    expect(protectedOwnerOnlyDaclError('view.key\nD:PAI(A;;FA;;;OW)\n'), isNull);
    expect(protectedOwnerOnlyDaclError('folder\nD:P(A;OICI;FA;;;OW)\n', folder: true), isNull);
    for (final bad in [
      'x\nD:PAI(A;ID;FA;;;OW)\n',
      'D:P(A;;FR;;;OW)',
      'D:P(A;ID;FA;;;OW)',
      'D:P(D;;FA;;;OW)',
    ]) {
      expect(protectedOwnerOnlyDaclError(bad), isNotNull, reason: bad);
      expect(protectedOwnerOnlyDaclError(bad, folder: true), isNotNull, reason: bad);
    }
  });

  test('a real link failure leaves an existing destination', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-real-link-');
    addTearDown(() {
      debugViewKeyBeforeLink = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final dest = File('${dir.path}/out.key');
    debugViewKeyBeforeLink = (to) {
      File(to).writeAsStringSync('kept-real');
    };
    await expectLater(
      writePrivateText(dest.path, 'svk1-real'),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', 'view_key_exists')),
    );
    expect(dest.readAsStringSync(), 'kept-real');
  });

  test('the rename fallback does not replace a destination that exists', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-real-ren-');
    addTearDown(() {
      debugViewKeyLinkErrno = null;
      debugViewKeyAllowRenameFallback = true;
      debugViewKeyBeforeRename = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final dest = File('${dir.path}/out.key');
    debugViewKeyLinkErrno = 95;
    debugViewKeyBeforeRename = (to) {
      File(to).writeAsStringSync('kept-rename');
    };
    await expectLater(
      writePrivateText(dest.path, 'svk1-ren'),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', 'view_key_exists')),
    );
    expect(dest.readAsStringSync(), 'kept-rename');
  });

  test('the creating umask is octal 077', () {
    expect(kViewKeyUmask, 0x3F);
    expect(kViewKeyDirMode, 0x1c0);
  });

  test('an existing private folder is refused', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-exists-');
    addTearDown(() {
      debugViewKeyBoxName = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    debugViewKeyBoxName = '.shear-vk-taken';
    final taken = Directory('${dir.path}/.shear-vk-taken');
    taken.createSync();
    Process.runSync('chmod', ['755', taken.path]);
    File('${taken.path}/keep').writeAsStringSync('x');
    final dest = File('${dir.path}/out.key');
    await expectLater(
      writePrivateText(dest.path, 'svk1-nope'),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', 'view_key_exists')),
    );
    expect(dest.existsSync(), isFalse);
    expect(File('${taken.path}/keep').readAsStringSync(), 'x');
  });

  test('a link error that is not EEXIST is not reported as view_key_exists', () async {
    final dir = Directory.systemTemp.createTempSync('shear-vk-link-');
    addTearDown(() {
      debugViewKeyLinkErrno = null;
      debugViewKeyAllowRenameFallback = true;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    debugViewKeyLinkErrno = 95;
    debugViewKeyAllowRenameFallback = false;
    final dest = File('${dir.path}/out.key');
    await expectLater(
      writePrivateText(dest.path, 'svk1-link'),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', 'view_key_link')),
    );
    expect(dest.existsSync(), isFalse);

    debugViewKeyLinkErrno = 17;
    await expectLater(
      writePrivateText(dest.path, 'svk1-link'),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', 'view_key_exists')),
    );
    expect(dest.existsSync(), isFalse);

    debugViewKeyLinkErrno = 95;
    debugViewKeyAllowRenameFallback = true;
    await writePrivateText(dest.path, 'svk1-link');
    expect(dest.readAsStringSync(), 'svk1-link');
  });
}

bool _bytesEq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
