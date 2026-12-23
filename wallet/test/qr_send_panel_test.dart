// The Send form on the new chain (order C-1141: a wallet that cannot send is not acceptable; no
// stubbed button). The form takes a pay code and an amount, has the wallet build and prove the
// send, hands it to the node, and says what became of it in plain words. Over the shared vector
// chain with a stand-in node and prover.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_hold.dart' show qrHandInRefused;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_units.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.blocks, this.tip, this.start);
  final List<Map<String, dynamic>> blocks;
  final int tip;
  final BigInt start;
  final List<Map<String, Object?>> handed = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[h - 1]['served'])), null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(item);
    return answer;
  }

  @override
  void close([String reason = 'done']) {}
}

void main() {
  test('an amount is read as whole units, never through a floating-point figure', () {
    expect(qrParseShe('1'), BigInt.from(10).pow(11));
    expect(qrParseShe(' 0.00000000001 '), BigInt.one);
    expect(qrParseShe('3.14159265358'), BigInt.parse('314159265358'));
    expect(qrParseShe('12.5'), BigInt.parse('1250000000000'));
    for (final bad in ['', '0', '0.0', '-1', '1.', '.5', '1e3', '1,5', '0.000000000001', '1 2', 'abc', '99999999999']) {
      expect(qrParseShe(bad), isNull, reason: bad);
    }
  });

  test('every refusal has its own plain line', () {
    expect(qrSendFaultLine('qr_spend_funds'), kQrSendShort);
    expect(qrSendFaultLine('qr_send_not_at_tip'), kQrSendNotAtTip);
    expect(qrSendFaultLine('qr_prover_missing'), kQrSendNoProver);
    expect(qrSendFaultLine('qr_prover_failed'), kQrSendProofFailed);
    // A link that dropped under the hand-in: the node may hold the send.
    expect(qrSendFaultLine('qr_wallet_closed'), kQrSendLinkDropped);
    expect(kQrSendLinkDropped, isNot(contains('Nothing was sent')));
    expect(qrSendFaultLine(qrHandInRefused), allOf(kQrSendRefused, contains('may still land')));
    expect(qrSendFaultLine('qr_spend_many_notes'), kQrSendManyNotes);
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_spend.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final book = qrHexBytes(v['book']);
  final t = v['to'] as Map<String, dynamic>;
  final to = QrPayCode(addr: qrHexBytes(t['addr']), d: qrHexBytes(t['d']), xPublic: qrHexBytes(t['xPublic']), hqcPublic: qrHexBytes(t['hqcPublic']));
  final fake = qrHexBytes(((v['spends'] as List).first as Map)['fakeProof']);

  Future<({QrWalletController c, _Node node, List<Map<String, Object?>> proved})> pump(WidgetTester tester, {bool atTip = true, Future<Uint8List> Function(Map<String, Object?>)? prove}) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final node = _Node(blocks, blocks.length, genesis.timeMs);
    final ctl = QrWalletController(
      sync: QrWalletSync(
        ledger: QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0)),
        genesis: genesis,
        hash: _sha,
        nowMs: () => BigInt.parse('9000000000000'),
      ),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
    );
    addTearDown(ctl.dispose);
    if (atTip) await tester.runAsync(ctl.round);
    final proved = <Map<String, Object?>>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: QrSendPanel(
            controller: ctl,
            book: book,
            prove: prove ??
                (inputs) async {
                  proved.add(inputs);
                  return fake;
                },
          ),
        ),
      ),
    ));
    return (c: ctl, node: node, proved: proved);
  }

  Future<void> tapSend(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('flow-send')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
  }

  String textOf(WidgetTester tester, String key) {
    final found = find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText));
    final rich = found.evaluate().isEmpty ? tester.widget<RichText>(find.byKey(Key(key))) : tester.widget<RichText>(found.first);
    return rich.text.toPlainText();
  }

  testWidgets('a pay code and an amount: the send is built, proved, handed in, and the form says so', (tester) async {
    final w = await pump(tester);
    expect(tester.widget<FilledButton>(find.byKey(const Key('flow-send'))).onPressed, isNotNull);
    expect(textOf(tester, 'flow-send-levy'), 'Levy ${sheText(kQrSendLevy)} SHE');
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.00001');
    await tester.pump();
    await tapSend(tester);
    expect(w.proved.length, 1);
    expect(w.node.handed.length, 1);
    expect((w.node.handed.single['proof'] as Uint8List).length, fake.length);
    expect(textOf(tester, 'flow-send-result'), kQrSendDone);
    expect(tester.widget<TextField>(find.byKey(const Key('flow-amount'))).controller!.text, isEmpty, reason: 'a second tap does not send it again');
  }, skip: skip != null);

  testWidgets('what is typed is checked before anything is built', (tester) async {
    final w = await pump(tester);
    await tester.enterText(find.byKey(const Key('flow-to')), 'she1notacode');
    await tester.enterText(find.byKey(const Key('flow-amount')), '1');
    await tester.pump();
    await tapSend(tester);
    expect(textOf(tester, 'flow-send-result'), kQrSendBadCode);
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '1.2.3');
    await tester.pump();
    await tapSend(tester);
    expect(textOf(tester, 'flow-send-result'), kQrSendBadAmount);
    await tester.enterText(find.byKey(const Key('flow-amount')), '99999999');
    await tester.pump();
    await tapSend(tester);
    expect(textOf(tester, 'flow-send-result'), kQrSendShort);
    expect(w.proved, isEmpty);
    expect(w.node.handed, isEmpty);
  }, skip: skip != null);

  testWidgets('a send a node refused is told plainly: it may still land', (tester) async {
    final w = await pump(tester);
    w.node.answer = const QrSubmitAnswer(false, 'wallet_submit_off');
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.00001');
    await tester.pump();
    await tapSend(tester);
    expect(textOf(tester, 'flow-send-result'), kQrSendRefused);
    expect(tester.widget<TextField>(find.byKey(const Key('flow-amount'))).controller!.text, isEmpty, reason: 'nothing is left to send');
  }, skip: skip != null);

  testWidgets('a failed proof is told plainly', (tester) async {
    final w = await pump(tester, prove: (_) async => throw QrError('qr_prover_failed'));
    await tester.enterText(find.byKey(const Key('flow-to')), qrEncodePayCode(to));
    await tester.enterText(find.byKey(const Key('flow-amount')), '0.00001');
    await tester.pump();
    await tapSend(tester);
    expect(textOf(tester, 'flow-send-result'), kQrSendProofFailed);
    expect(w.node.handed, isEmpty);
  }, skip: skip != null);

  testWidgets('before the wallet is at the tip the button is off and the form says why', (tester) async {
    await pump(tester, atTip: false);
    expect(tester.widget<FilledButton>(find.byKey(const Key('flow-send'))).onPressed, isNull);
    expect(textOf(tester, 'flow-send-result'), kQrSendNotAtTip);
  }, skip: skip != null);
}
