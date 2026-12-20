// W54 (platform walk): a restored wallet knows its saved sealed height before
// its verified header tip catches up to it. Until then a history row's
// confirmation count would come from a tip below the saved one, a wrong n/9.
// Nothing is painted: no count until the verified tip reaches the saved tip,
// then the true one.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ctf_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/she.dart';

void main() {
  test('W54: before the verified tip reaches the saved tip a row shows no count, then the right n/9', () {
    final id = createIdentity();
    final l = ShearLedger()..bindIdentity(id);
    l.pinTestBook();
    l.restoreSealedTip(30);
    expect(l.bookTip, lessThan(30), reason: 'the saved headers are not adopted yet');
    final home = l.homeDest(id.address, paymentCode: id.paymentCode);
    final row = ShearTx(id: 'in-w54', from: 'peer', to: home, units: she('1'), kind: 'receive', height: kTestBookPinHeight, confirmed: false);
    expect(l.shownConfirmations(row.height!), isNull, reason: 'no count from a tip below the saved one');
    final early = shearviewListTitle(row, confs: 0, outgoing: false, depthUnknown: true);
    expect(early, isNot(contains('/9')), reason: early);
    expect(early, isNot(contains('confirmed')), reason: early);
    expect(early, contains('syncing'), reason: early);

    l.noteLiveHeight(30);
    l.settleTo(30);
    expect(l.bookTip, 30);
    final n = l.shownConfirmations(row.height!);
    expect(n, 30 - kTestBookPinHeight + 1);
    expect(shearviewListTitle(row, confs: n!, outgoing: false), contains('confirmed'));
    final young = ShearTx(id: 'in-w54b', from: 'peer', to: home, units: she('1'), kind: 'receive', height: 27, confirmed: false);
    expect(shearviewListTitle(young, confs: l.shownConfirmations(27)!, outgoing: false), contains('pending 4/9'));
  });

  test('W54: a restored session keeps every row height; Continuum shows no count until the verified tip reaches the saved tip', () {
    // A wallet saved at tip 30 with rows mined at the pin height, 25, 28 and
    // 29, and one sent row in no block yet.
    final id = createIdentity();
    final src = ShearLedger()..bindIdentity(id);
    src.pinTestBook();
    final home = src.homeDest(id.address, paymentCode: id.paymentCode);
    src.noteLiveHeight(30);
    src.settleTo(30);
    final mined = [kTestBookPinHeight, 25, 28, 29];
    for (final h in mined) {
      src.mergeChainTx(ShearTx(id: 'in-$h', from: 'peer', to: home, units: she('1'), kind: 'receive', height: h, confirmed: 30 - h + 1 >= 9));
    }
    src.mergeChainTx(ShearTx(id: 'out-w54', from: home, to: 'peer', units: she('1'), kind: 'send', confirmed: false));
    final l = ShearLedger()..bindIdentity(id);
    l.pinTestBook();
    applyUserArchive(l, ledgerUserArchive(src));
    // A first header read that has not reached the saved tip.
    l.noteLiveHeight(kTestBookPinHeight + 2);
    l.settleTo(kTestBookPinHeight + 2);
    expect(l.bookTip, lessThan(30));
    for (final h in mined) {
      final row = l.transactions.firstWhere((t) => t.id == 'in-$h');
      expect(row.height, h, reason: 'the restore kept the height of in-$h');
      expect(l.confirmationCountHidden(h), isTrue, reason: 'Continuum: no count for h=$h from a tip below the saved one');
      final title = shearviewListTitle(row, confs: l.shownConfirmations(h) ?? 0, outgoing: false, depthUnknown: l.shownConfirmations(h) == null);
      expect(title, isNot(contains('/9')), reason: title);
    }
    // The row in no block yet has 0 of the 9 (owner ruling B), nothing else.
    final out = l.transactions.firstWhere((t) => t.id == 'out-w54');
    expect(out.height, isNull);
    expect(l.confirmationCountHidden(out.height ?? 0), isFalse);
    expect(l.confirmationsOf(out.height ?? 0), 0);
    // The verified tip reaches the saved tip: the true counts.
    l.noteLiveHeight(30);
    l.settleTo(30);
    expect(l.confirmationCountHidden(25), isFalse);
    expect(l.confirmationsOf(25), 6);
  });

  test('X5 (VS P3-1): a node tip above the verified tip hides no count; only the saved tip of a restore does', () {
    final id = createIdentity();
    final l = ShearLedger()..bindIdentity(id);
    l.pinTestBook();
    l.noteLiveHeight(30);
    l.settleTo(30);
    expect(l.bookTip, 30);
    // A node (or a /stats read) names a tip no verified header backs.
    l.noteLiveHeight(1000000);
    expect(l.bookTip, 30);
    expect(l.shownConfirmations(25), 6, reason: 'the count from the verified tip, a lower bound');
    expect(l.shownConfirmations(20), 11);
    expect(l.confirmationCountHidden(20), isFalse, reason: 'a deep row keeps its count on Continuum');
  });

  test('X5 (WH4-P3-1, Supply P3-1): Advanced / raw shows no count while the verified tip is below the saved tip', () {
    final id = createIdentity();
    final l = ShearLedger()..bindIdentity(id);
    l.pinTestBook();
    l.restoreSealedTip(30);
    l.noteLiveHeight(kTestBookPinHeight + 2);
    l.settleTo(kTestBookPinHeight + 2);
    expect(l.bookTip, lessThan(30));
    final home = l.homeDest(id.address, paymentCode: id.paymentCode);
    final row = ShearTx(id: 'in-x5', from: 'peer', to: home, units: she('1'), kind: 'receive', height: 25, confirmed: true);
    final count = RegExp(r'confs\s+\d');
    final header = shearviewRawHeader(l, row);
    expect(count.hasMatch(header), isFalse, reason: header);
    expect(header, contains('confs       syncing'), reason: header);
    expect(header, contains('status      syncing'), reason: header);
    final transcript = shearviewTranscript(l, id, row);
    expect(count.hasMatch(transcript), isFalse, reason: transcript);
    // The verified tip reaches the saved tip: the true count.
    l.noteLiveHeight(30);
    l.settleTo(30);
    expect(shearviewRawHeader(l, row), contains('confs       6'));
    expect(shearviewTranscript(l, id, row), contains('confs       6'));
  });

  test('X5 (FUX P3-2): `shear history` shows no count while the verified tip is below the saved tip, as Shearview does',
      () async {
    final dir = await Directory.systemTemp.createTemp('shear-x5-hist-');
    addTearDown(() => dir.delete(recursive: true));
    final store = '${dir.path}/w.shewall';
    final pw = File('${dir.path}/pw')..writeAsStringSync('x5-cli-password');
    expect(
      await runShearCli(['create', '--store', store, '--password-file', pw.path],
          stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
      0,
    );
    final session = ShearSession(store: File(store));
    await session.loadOrCreate();
    final id = await session.unlock('x5-cli-password');
    final book = ShearLedger();
    bindCliLedger(book, id, session);
    final home = book.homeDest(id.address, paymentCode: id.paymentCode);
    // The platform walk's saved wallet: sealed at 43, a receive at 40, and
    // no node answers this run.
    session.rememberedSealedHeight = 43;
    session.rememberedTxs = [
      ShearTx(id: 'in-walk', from: 'peer', to: home, units: she('1.5'), kind: 'receive', height: 40, confirmed: false).toJson(),
      ShearTx(id: 'in-0', from: 'alice', to: home, units: she('1.5'), kind: 'receive', confirmed: false).toJson(),
    ];
    await session.persist();
    final idle = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final rpc = 'http://127.0.0.1:${idle.port}';
    await idle.close();
    final opened = ShearSession(store: File(store));
    await opened.loadOrCreate();
    await opened.unlock('x5-cli-password');
    expect(
      opened.rememberedTxs.map((row) => row['id']).toList(),
      contains('in-walk'),
      reason: 'history opens this file',
    );
    // The first command saves the emptied book before the refused read.
    // The next command has no chain rows, so it does not start another reread.
    var openedOnce = false;
    for (final json in [true, false]) {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runShearCli(
        ['history', '--store', store, '--password-file', pw.path, '--rpc', rpc, if (json) '--json'],
        stdout: out,
        stderr: err,
        env: const {},
      );
      expect(code, 0, reason: '$err');
      if (!openedOnce) {
        expect('$err', contains(kChainRereadLine), reason: 'an unstamped file is read again err=$err out=$out');
        openedOnce = true;
      } else {
        expect('$err', isNot(contains(kChainRereadLine)), reason: 'the emptied book is not read again err=$err out=$out');
      }
      if (json) {
        final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
        final ids = [for (final r in (body['txs'] as List).cast<Map>()) '${r['id']}'];
        expect(ids, isNot(contains('in-walk')), reason: 'a saved row is not history');
        expect(ids, isNot(contains('in-0')));
      } else {
        expect(out.toString(), isNot(contains('in-walk')), reason: '$out');
        expect(out.toString(), isNot(contains('4/9')), reason: '$out');
        expect(out.toString(), isNot(contains('0/9')), reason: '$out');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('Z6 (VS P3-2): the saved restore tip is the verified tip, never a node tip, so a restart keeps the counts', () {
    final id = createIdentity();
    final a = ShearLedger()..bindIdentity(id);
    a.pinTestBook();
    a.noteLiveHeight(30);
    a.settleTo(30);
    expect(a.bookTip, 30);
    // A node (or a /stats read, or a Flyclient sample) names a tip no
    // verified header backs.
    a.noteLiveHeight(1000000);
    expect(a.bookTip, 30);
    final archive = ledgerUserArchive(a);
    expect(archive['sealedHeight'], 30, reason: 'the archive saves the verified tip');
    final b = ShearLedger()..bindIdentity(id);
    b.pinTestBook();
    applyUserArchive(b, archive);
    b.noteLiveHeight(30);
    b.settleTo(30);
    expect(b.bookTip, 30);
    expect(b.shownConfirmations(25), 6, reason: 'one lying tip before a restart hides no count after it');
    // The GUI saves the same restore tip (main.dart login import and
    // _rememberLedger), never the unverified sealed height.
    final gui = File('lib/main.dart').readAsStringSync();
    expect(gui, isNot(contains('rememberedSealedHeight = ledger.sealedHeight')));
    expect(RegExp(r'rememberedSealedHeight = ledger\.savedRestoreTip;').allMatches(gui).length, 2);
  });
}
