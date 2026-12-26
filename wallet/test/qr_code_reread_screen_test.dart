// The private codes screen, and the chain read again (P0, 25 Dec 2026; Owner ruling of that day: every
// key is tried on every wallet, and the tick "I never made a private code" is gone). A wallet file of
// v11.3.0 opened by this wallet reads its chain again: the sum is hidden while that is done, and then it
// is the seed's own. On a wallet that did, a code entered or made reads nothing again and the sum stays.
// Through the real screen (lib/qr_private_codes_section.dart in lib/qr_shell.dart), the real wallet open
// and the real follow, against crypto/vectors/qr_wallet_notes.json (Alice is paid on her first private
// code) and the wallet files of v11.3.0 (test/fixtures, see test/qr_code_reread_test.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_tag_text.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart' show qrHexBytes;
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/qr_private_codes_section.dart' show kCreateAfterRestoreNote;
import 'package:shear_wallet/qr_shell.dart';
import 'package:shear_wallet/shear_coin_loader.dart';
import 'package:shear_wallet/shear_units.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource {
  /// The chain's start the node says (PL-11 B); the vector's unless a test gives another.
  BigInt? start;
  _Node(this.blocks) : tip = blocks.length;
  final List<Map<String, dynamic>> blocks;
  final int tip;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start ?? _start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null)];
  @override
  void close([String reason = 'done']) {}
}

late BigInt _start;

/// The same node, whose reads of blocks wait while [gate] is set: a read that takes its time.
class _Slow extends _Node {
  _Slow(super.blocks);
  Completer<void>? gate;

  /// The node does not serve the blocks up to here (one that joined the chain later).
  int lacks = 0;

  /// The first block of each range asked for, in order.
  final List<int> scans = [];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    scans.add(from);
    if (gate case final g?) await g.future;
    return [for (final b in await super.scan(from)) b.height <= lacks ? QrWalletBlock(b.height, null, 'scan_unchecked') : b];
  }
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  _start = BigInt.parse((v['genesis'] as Map)['timeMs'] as String);
  final net = QrNetwork.regtest(genesisTimeMs: _start);
  final wallets = v['wallets'] as Map;
  final seed = _b(wallets['alice']['seed']);
  BigInt last(String name) => BigInt.parse(((wallets[name]['view'] as Map)['spendable'] as List).last as String);
  final whole = last('alice');

  // Alice's wallet on the screen, opened from `saved` or restored from her seed; nothing is read yet.
  late _Slow node;
  Map<String, dynamic>? kept;
  Future<QrOpenWallet> shown(WidgetTester tester, Map<String, dynamic>? saved, {_Slow? public}) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    node = _Slow(blocks);
    kept = null;
    final w = qrOpenWallet(
      seed: seed,
      network: net,
      saved: saved,
      nodes: () => [
        QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true),
        if (public != null) QrNodeAddress('node.example', net.walletPort),
      ],
      save: (s) async => kept = jsonDecode(jsonEncode(s)) as Map<String, dynamic>,
      connect: (a) async => a.ownMachine ? node : public!,
      hash: _sha,
      nowMs: () => BigInt.parse('9000000000000'),
      restored: true,
    );
    await tester.pumpWidget(MaterialApp(home: QrShell(wallet: w, cornerLabel: kQrRegtestLabel, version: 'test', startFollowing: false)));
    return w;
  }

  Future<void> tab(WidgetTester tester, String name) async {
    await tester.tap(find.byKey(Key('qr-tab-$name')));
    await tester.pump();
  }

  String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

  // The private codes part: how many are made, no tick, and what a restored wallet can not know.
  Future<void> expectCodes(WidgetTester tester, int made) async {
    await tab(tester, 'Codes');
    expect(text(tester, 'closure-private-codes-count'), '$made of 8 made');
    expect(find.byKey(const Key('closure-private-codes-never-made')), findsNothing, reason: 'the tick is gone');
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(text(tester, 'closure-private-code-create-note'), kCreateAfterRestoreNote);
  }

  Future<void> expectWhole(WidgetTester tester, QrOpenWallet w) async {
    await tab(tester, 'Spendable');
    expect(w.controller.phase, QrWalletPhase.atTip);
    expect(text(tester, 'qr-spendable'), '${sheText(whole)} SHE', reason: 'what the chain says the seed holds');
    expect(find.textContaining('Checking older blocks again'), findsNothing);
    expect(find.textContaining('Checked to block ${blocks.length}'), findsOneWidget);
  }

  // Owner ruling H-2, 25 Dec 2026.
  testWidgets('the own node lacks the old blocks: the page asks, with a button; nothing is read from the public node before the press, and after it the sum is whole and the button is gone', (tester) async {
    final public = _Slow(blocks);
    final w = await shown(tester, jsonDecode(File('test/fixtures/qr_wallet_file_11_3_0_entered.json').readAsStringSync()) as Map<String, dynamic>, public: public);
    node.lacks = 60;
    final button = find.byKey(const Key('qr-ask-public-check'));
    await tab(tester, 'Spendable');
    expect(button, findsNothing, reason: 'not before the own node was asked');
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        await w.controller.round();
      }
    });
    await tester.pump();
    expect(text(tester, 'qr-follow'), kQrAskPublicCheck);
    expect(button, findsOneWidget);
    expect(find.descendant(of: button, matching: find.text(kQrAskPublicCheckButton)), findsOneWidget);
    expect(text(tester, 'qr-spendable'), kQrSpendableSyncing);
    expect(public.scans, isEmpty);

    await tester.runAsync(() async {
      await tester.tap(button);
      for (var i = 0; i < 100 && w.controller.phase != QrWalletPhase.atTip; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await w.controller.round();
    });
    await tester.pump();
    expect(public.scans.first, 1, reason: 'control: the old blocks came from the public node');
    await expectWhole(tester, w);
    expect(text(tester, 'qr-follow'), contains('the node on this machine'));
    expect(button, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null);

  test('the line while blocks are read: the chain, the reading again before it has begun, and once it has, with the block and the tip', () async {
    const rest = 'Nothing is lost: your sum shows, and you can send, when this is done.';
    QrOpenWallet open(Map<String, dynamic>? saved) {
      node = _Slow(blocks)..gate = Completer<void>();
      return qrOpenWallet(
        seed: seed,
        network: net,
        saved: saved,
        nodes: () => [QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true)],
        save: (_) async {},
        connect: (_) async => node,
        hash: _sha,
        nowMs: () => BigInt.parse('9000000000000'),
      );
    }

    // Until the first blocks are asked for; then `line`, and the round to its end.
    Future<void> expectReading(QrOpenWallet w, String line) async {
      final round = w.controller.round();
      for (var i = 0; i < 100 && node.scans.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(node.scans, [1], reason: 'control');
      expect(qrSyncingLine(w.controller), line);
      node.gate!.complete();
      node.gate = null;
      await round;
      expect(w.controller.phase, QrWalletPhase.atTip, reason: 'control');
      expect(w.controller.readingAgain, isFalse);
    }

    final tip = blocks.length;
    final fresh = open(null);
    expect(qrSyncingLine(fresh.controller), 'Checking the chain: block 0.');
    await expectReading(fresh, 'Checking the chain: block 0 of $tip.');

    final old = open(jsonDecode(File('test/fixtures/qr_wallet_file_11_3_0_entered.json').readAsStringSync()) as Map<String, dynamic>);
    expect(old.controller.sync.ledger.height, tip, reason: 'control: the ledger stands where the file left it');
    expect(qrSyncingLine(old.controller), 'Checking older blocks again. $rest', reason: 'no block is named');
    await expectReading(old, 'Checking older blocks again: block 0 of $tip. $rest');
  }, skip: skip);

  for (final state in ['restored', 'entered', 'made']) {
    testWidgets('a file of v11.3.0 ($state): no figure while the chain is read again, the wallet says so, then the sum is whole and the paid code is listed', (tester) async {
      final w = await shown(tester, jsonDecode(File('test/fixtures/qr_wallet_file_11_3_0_$state.json').readAsStringSync()) as Map<String, dynamic>);
      expect(w.startedAgain, isNull, reason: 'control: the file is taken');
      await expectCodes(tester, state == 'restored' ? 0 : 1);

      // The node takes its time over a read of blocks.
      node.gate = Completer<void>();
      late Future<void> round;
      await tester.runAsync(() async {
        round = w.controller.round();
        for (var i = 0; i < 100 && node.scans.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      expect(node.scans, [1], reason: 'control: read again from the first block');
      await tab(tester, 'Spendable');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip));
      expect(text(tester, 'qr-spendable'), kQrSpendableSyncing, reason: 'no figure while the chain is read again');
      expect(find.textContaining('Checking older blocks again'), findsOneWidget, reason: 'and the wallet says what it does');

      node.gate!.complete();
      node.gate = null;
      await tester.runAsync(() => round);
      await tester.pump();
      await expectWhole(tester, w);
      await expectCodes(tester, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: skip != null);
  }

  // A wallet restored from the seed, read to the tip: the code that was paid is listed by itself.
  Future<QrOpenWallet> restoredAtTip(WidgetTester tester) async {
    final w = await shown(tester, null);
    await expectCodes(tester, 0);
    await tester.runAsync(() => w.controller.round());
    await tester.pump();
    await expectWhole(tester, w);
    await expectCodes(tester, 1);
    expect(find.byKey(const Key('closure-private-code-1')), findsOneWidget);
    node.scans.clear();
    return w;
  }

  // Two of the codes are listed now, code 1 and `slot`: nothing was read again for it, the sum stands, and
  // the wallet file has it.
  Future<void> expectListed(WidgetTester tester, QrOpenWallet w, int slot) async {
    expect(w.controller.phase, QrWalletPhase.atTip, reason: 'the wallet stays at the tip');
    expect(w.controller.spendable, whole);
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        await w.controller.round();
      }
    });
    await tester.pump();
    expect(node.scans, isEmpty, reason: 'no block is asked for again');
    await expectWhole(tester, w);
    await expectCodes(tester, 2);
    expect(find.byKey(const Key('closure-private-code-1')), findsOneWidget);
    expect(find.byKey(Key('closure-private-code-$slot')), findsOneWidget);
    expect(find.text('Searched from block 0'), findsNWidgets(2));
    final saved = QrPrivateCodes.decode(qrHexBytes(kept!['codes']));
    expect(saved.list(w.keys).map((c) => c.slot), [1, slot]);
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('a restored wallet at the tip lists the code that was paid; another code entered reads nothing again and the sum stays', (tester) async {
    final w = await restoredAtTip(tester);
    await tester.enterText(find.byKey(const Key('closure-private-code-enter-field')), qrEncodePayCode(qrPrivatePayCode(QrWalletKeys.fromSeed(seed), 3)));
    await tester.tap(find.byKey(const Key('closure-private-code-enter')));
    await tester.pump();
    await expectListed(tester, w, 3);
  }, skip: skip != null);

  testWidgets('a restored wallet at the tip: Create gives code 2, not the paid code 1 again, reads nothing again and the sum stays', (tester) async {
    final w = await restoredAtTip(tester);
    await tester.tap(find.byKey(const Key('closure-private-code-create')));
    await tester.pump();
    await expectListed(tester, w, 2);
  }, skip: skip != null);
}
