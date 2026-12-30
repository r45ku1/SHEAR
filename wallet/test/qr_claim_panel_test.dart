// Claiming mined credit from the open wallet (order C-1141: a wallet that cannot claim is not
// acceptable; no stubbed button). The wallet builds the claim from its own credited shares, has
// it proved, and hands it to the node it follows; the Claim button under Flux does that and says
// what became of it. Over the shared vector chain (crypto/vectors/qr_wallet_claim.json), with a
// stand-in node and prover: what reaches the node is the vector's wire item, byte for byte.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_hold.dart' show qrHandInRefused;
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_claim_panel.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.blocks, this.tip, this.start);
  final List<Map<String, dynamic>> blocks;
  int tip;
  final BigInt start;
  final List<Uint8List> handed = [];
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
    handed.add(qrWireEncode(item));
    return answer;
  }

  @override
  void close([String reason = 'done']) {}
}

void main() {
  test('what the Claim control says before, and for each refusal', () {
    expect(qrClaimStatusLine(null), kQrClaimNotKnown);
    expect(qrClaimStatusLine(BigInt.zero), kQrClaimNothing);
    expect(qrClaimStatusLine(BigInt.from(5)), kQrClaimReady);
    expect(qrClaimFaultLine('qr_claim_none'), kQrClaimNothing);
    expect(qrClaimFaultLine('qr_claim_not_at_tip'), kQrClaimNotAtTip);
    expect(qrClaimFaultLine('qr_claim_funds'), kQrClaimTooSmall);
    expect(qrClaimFaultLine('qr_prover_missing'), kQrClaimNoProver);
    expect(qrClaimFaultLine('qr_prover_failed'), kQrClaimProofFailed);
    // A link that dropped under the hand-in is not a node that takes none: the claim may land.
    expect(qrClaimFaultLine('qr_wallet_closed'), kQrClaimLinkDropped);
    expect(qrClaimFaultLine('qr_wallet_answer'), kQrClaimLinkDropped);
    expect(qrClaimFaultLine(qrHandInRefused), allOf(kQrClaimRefused, contains('may still land')));
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_claim.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = [...(v['blocks'] as List).cast<Map<String, dynamic>>(), ...(v['after'] as List).cast<Map<String, dynamic>>()];
  final before = (v['blocks'] as List).length;
  final claims = (v['claims'] as List).cast<Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final book = qrHexBytes(v['book']);
  final one = claims[0];
  final fake = qrHexBytes(one['fakeProof']);
  final seal = one['seal'] as Map<String, dynamic>;
  final random = QrClaimRandom(blind: qrHexBytes(one['blind']), seal: QrSealRandom(qrHexBytes(seal['eph']), qrHexBytes(seal['m']), qrHexBytes(seal['salt'])));

  ({QrWalletController c, _Node node}) open({bool shares = true}) {
    final node = _Node(blocks, before, genesis.timeMs);
    final ledger = QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    if (shares) ledger.importMinedShares(v['sharesText'] as String);
    final ctl = QrWalletController(
      sync: QrWalletSync(ledger: ledger, genesis: genesis, hash: _sha, nowMs: () => BigInt.parse('9000000000000')),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
    );
    return (c: ctl, node: node);
  }

  Future<Uint8List> prove(Map<String, Object?> inputs) async => fake;

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'claimed';
  }

  test('a claim at the tip is built, proved and handed to the node: the node gets the vector\'s item', () async {
    final w = open();
    await w.c.round();
    expect(w.c.claimable, BigInt.parse(v['claimable'] as String));
    final made = await w.c.claim(fee: BigInt.parse(one['fee'] as String), book: book, prove: prove, positions: (one['positions'] as List).cast<int>(), random: random);
    expect(qrHexOf(w.node.handed.single), one['item']);
    expect(made.value, BigInt.parse(one['value'] as String));
    // The chain's figure does not move until the chain says so (C-519).
    expect(w.c.claimable, BigInt.parse(v['claimable'] as String));
    // The share of a claim on its way is not claimed again: the next claim takes the others, and
    // a third has none left.
    final next = await w.c.claim(fee: BigInt.from(10), book: book, prove: prove);
    expect(next.claimed.map((s) => s.position), isNot(contains((one['positions'] as List).single)));
    expect(next.claimed.length, w.c.sync.ledger.claimableShares.length - 1);
    expect(await refusal(w.c.claim(fee: BigInt.from(10), book: book, prove: prove)), 'qr_claim_none');
    expect(w.node.handed.length, 2);
    // The block with the first claim comes: its credit is collected, its note is the wallet's.
    w.node.tip = blocks.length;
    await w.c.round();
    expect(w.c.sync.ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
    w.c.dispose();
  }, skip: skip);

  test('a refused claim is told with the node\'s reason and its shares are held; those of one not proved are free; no claim before the tip', () async {
    final w = open();
    expect(await refusal(w.c.claim(fee: BigInt.from(10), book: book, prove: prove)), 'qr_claim_not_at_tip');
    await w.c.round();
    expect(await refusal(w.c.claim(fee: BigInt.from(10), book: book, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed');
    w.node.answer = const QrSubmitAnswer(false, 'claim_proof:binding');
    expect(await refusal(w.c.claim(fee: BigInt.from(10), book: book, prove: prove, positions: [w.c.claimNext.first])), 'qr_refused_held');
    expect(qrClaimingLine(w.c), allOf(contains('claim_proof:binding'), contains('may still land')));
    w.node.answer = const QrSubmitAnswer(true, null);
    final again = await w.c.claim(fee: BigInt.from(10), book: book, prove: prove);
    expect(again.claimed.length, w.c.sync.ledger.claimableShares.length - 1);
    w.c.dispose();
  }, skip: skip);

  Future<({QrWalletController c, _Node node})> pump(WidgetTester tester, {bool atTip = true, bool shares = true}) async {
    final w = open(shares: shares);
    addTearDown(w.c.dispose);
    if (atTip) await tester.runAsync(w.c.round);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: QrClaimPanel(controller: w.c, book: book, prove: prove))));
    return w;
  }

  String status(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('qr-flux-claim-status'))).data!;
  bool enabled(WidgetTester tester) => tester.widget<FilledButton>(find.byKey(const Key('qr-flux-claim'))).onPressed != null;
  Future<void> tapClaim(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('qr-flux-claim')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
  }

  testWidgets('with credit to claim the button is on; a tap claims it and the panel says so', (tester) async {
    final w = await pump(tester);
    expect(enabled(tester), isTrue);
    expect(status(tester), kQrClaimReady);
    await tapClaim(tester);
    expect(w.node.handed.length, 1);
    // Owner ruling, 21 Dec 2026: the line says what the claim brings while it waits for its block.
    expect(status(tester), qrClaimingLine(w.c));
    expect(status(tester), startsWith('Claimed '));
    expect(status(tester), endsWith(' SHE, waiting for a block.'));
    expect(enabled(tester), isFalse, reason: 'every share is on its way: nothing is left to claim until the chain moves');
  }, skip: skip != null);

  testWidgets('while the claims are made there is a Stop button, which says what it does and then goes', (tester) async {
    final w = open();
    addTearDown(w.c.dispose);
    await tester.runAsync(w.c.round);
    final gate = Completer<void>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: QrClaimPanel(
                controller: w.c,
                book: book,
                prove: (_) async {
                  await gate.future;
                  return fake;
                }))));
    final stop = find.byKey(const Key('qr-flux-claim-stop'));
    expect(stop, findsNothing);
    await tapClaim(tester);
    expect(tester.widget<TextButton>(stop).onPressed, isNotNull);
    await tester.tap(stop);
    await tester.pump();
    expect(status(tester), endsWith(kQrClaimStopping));
    expect(tester.widget<TextButton>(stop).onPressed, isNull);
    expect(w.node.handed, isEmpty, reason: 'control: still being proved');
    gate.complete();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(stop, findsNothing);
    expect(w.node.handed, hasLength(1));
    expect(status(tester), startsWith('Claimed '));
  }, skip: skip != null);

  testWidgets('the button is always shown, and off with its reason when there is nothing to claim or the wallet is not at the tip', (tester) async {
    await pump(tester, shares: false);
    expect(enabled(tester), isFalse);
    expect(status(tester), kQrClaimNothing);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, atTip: false);
    expect(enabled(tester), isFalse);
    expect(status(tester), kQrClaimNotKnown);
  }, skip: skip != null);

  testWidgets('a node that takes no sends after a claim left the wallet: it is said that it may still land, and what it claims is held', (tester) async {
    final w = await pump(tester);
    w.node.answer = const QrSubmitAnswer(false, 'wallet_submit_off');
    await tapClaim(tester);
    expect(status(tester), contains('may still land'));
    expect(enabled(tester), isFalse);
  }, skip: skip != null);
}
