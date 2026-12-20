import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/she.dart';

/// W8 (owner ruling B, 21 Nov): a receive under nine confirmations is in
/// owner history straight away, labelled "pending n/9" with its live count,
/// and reads "confirmed" only at exactly nine (whitepaper v3.0 section 2: "A
/// payment counts as Spendable once it has nine confirmations"). Pending
/// lists it until nine. `shear history --json` carries the count and
/// confirmed=false until nine.

const int _need = ShearLedger.spendableConfirmations;

ShearTx _receive(String dest, {int? height, required String id}) =>
    ShearTx(id: id, from: 'alice', to: dest, units: she('1.5'), kind: 'receive', height: height, confirmed: false);

String _title(ShearLedger ledger, String address, ShearTx t) => shearviewListTitle(
  t,
  confs: ledger.confirmationsOf(t.height ?? 0),
  outgoing: ledger.isOutgoingTx(address, t),
);

void main() {
  test('W8: the history label names the live count n/9 and reads confirmed only at nine', () {
    final row = _receive('ssa1dest', height: 40, id: 'r');
    final unmined = _receive('ssa1dest', id: 'u');
    expect(shearviewListTitle(unmined, confs: 0, outgoing: false), startsWith('pending 0/$_need '));
    for (var n = 1; n < _need; n++) {
      final t = shearviewListTitle(row, confs: n, outgoing: false);
      expect(t, contains('pending $n/$_need'), reason: '$n/9');
      expect(t, isNot(contains('confirmed')), reason: '$n/9');
    }
    final at9 = shearviewListTitle(row, confs: _need, outgoing: false);
    expect(at9, contains('confirmed'));
    expect(at9, isNot(contains('pending')));
    expect(shearviewListTitle(row, confs: _need + 5, outgoing: false), contains('confirmed'));
    // An outgoing send reads the same way.
    final send = ShearTx(id: 's', from: 'ssa1me', to: 'ssa1you', units: she('1'), kind: 'send', height: 40);
    expect(shearviewListTitle(send, confs: 3, outgoing: true), contains('pending 3/$_need'));
    expect(shearviewListTitle(send, confs: _need, outgoing: true), contains('confirmed'));
  });

  test('W8: a receive is in owner history at 0/9 and every count to 8/9, confirmed at exactly 9', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    const h = 40;
    ledger.settleTo(h - 1);
    ledger.mergeChainTx(_receive(dest, id: 'in-unmined'));
    final unmined = ledger.ownerHistory(id.address).where((t) => t.id == 'in-unmined');
    expect(unmined, hasLength(1), reason: 'in owner history at 0/9');
    expect(unmined.single.confirmed, isFalse);
    expect(_title(ledger, id.address, unmined.single), contains('pending 0/$_need'));
    expect(ledger.pendingTxs(id.address).any((t) => t.id == 'in-unmined'), isTrue);

    ledger.mergeChainTx(_receive(dest, height: h, id: 'in-w8'));
    for (var confs = 1; confs < _need; confs++) {
      ledger.settleTo(h + confs - 1);
      expect(ledger.confirmationsOf(h), confs);
      final row = ledger.ownerHistory(id.address).where((t) => t.id == 'in-w8');
      expect(row, hasLength(1), reason: '$confs/9 in owner history');
      expect(row.single.confirmed, isFalse, reason: '$confs/9');
      expect(_title(ledger, id.address, row.single), contains('pending $confs/$_need'));
      expect(ledger.shearviewTxs(id.address).any((t) => t.id == 'in-w8'), isTrue);
      expect(ledger.pendingTxs(id.address).any((t) => t.id == 'in-w8'), isTrue, reason: '$confs/9 Pending');
    }
    ledger.settleTo(h + _need - 1);
    final row = ledger.ownerHistory(id.address).where((t) => t.id == 'in-w8').single;
    expect(row.confirmed, isTrue);
    expect(_title(ledger, id.address, row), contains('confirmed'));
    expect(_title(ledger, id.address, row), isNot(contains('pending')));
    expect(ledger.pendingTxs(id.address).any((t) => t.id == 'in-w8'), isFalse);
  });

  test('W8: shear history --json carries the count and confirmed=false until nine', () async {
    final dir = await Directory.systemTemp.createTemp('shear-w8-cli-');
    addTearDown(() => dir.delete(recursive: true));
    final store = '${dir.path}/w.shewall';
    final pw = File('${dir.path}/pw')..writeAsStringSync('w8-cli-password');
    final err = StringBuffer();
    expect(
      await runShearCli(['create', '--store', store, '--password-file', pw.path],
          stdout: StringBuffer(), stderr: err, env: const {}),
      0,
      reason: '$err',
    );
    // X5 (FUX P3-2): history reads the node first and counts from the tip
    // that read verified (follows the X5 fix). The mined row is this
    // wallet's 1.5 SHE block reward at height h, served by a chain at [tip];
    // the case used to set the saved sealed height to [tip] instead.
    final session = ShearSession(store: File(store));
    await session.loadOrCreate();
    final id = await session.unlock('w8-cli-password');
    final book = ShearLedger();
    bindCliLedger(book, id, session);
    final dest = book.syncDests(id.address, paymentCode: id.paymentCode).first;
    final seed = book.spendSeed!;
    var pot = nativeSealNote(kUnitsPerShe * 3 ~/ 2, dest20: hash20FromAddress(dest)!, kind: 'pot');
    pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
    final row = compactSealedVout(pot)..remove('address');
    const h = kTestBookPinHeight + 1;
    Future<List<Map<String, dynamic>>> history(int tip) async {
      final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip);
      chain.addRow(h, {
        'coinbase': true,
        'vout': [row],
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        try {
          await req.drain<void>();
          if (await answerChainRead(chain, req)) return;
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path.endsWith('/history')) {
            req.response.write(jsonEncode({'ok': true, 'txs': const []}));
          } else {
            req.response.statusCode = 404;
            req.response.write('{"ok":false}');
          }
          await req.response.close();
        } catch (_) {
          try {
            req.response.statusCode = 500;
            await req.response.close();
          } catch (_) {}
        }
      });
      debugCliCheckpoint = chain.pin;
      addTearDown(() => debugCliCheckpoint = null);
      final out = StringBuffer();
      final e = StringBuffer();
      final code = await runShearCli(
          ['history', '--store', store, '--password-file', pw.path, '--rpc', 'http://127.0.0.1:${server.port}', '--json'],
          stdout: out, stderr: e, env: const {});
      expect(code, 0, reason: '$e');
      final body = jsonDecode(out.toString().trim().split('\n').last) as Map<String, dynamic>;
      return [for (final r in (body['txs'] as List).cast<Map<String, dynamic>>()) if (r['height'] == h) r];
    }

    var rows = await history(h + _need - 2);
    expect(rows, hasLength(1), reason: 'the read made one row for the mined reward');
    expect(rows.single['confirmations'], _need - 1);
    expect(rows.single['confirmed'], isFalse);
    rows = await history(h + _need - 1);
    expect(rows.single['confirmations'], _need);
    expect(rows.single['confirmed'], isTrue);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
