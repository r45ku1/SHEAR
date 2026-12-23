// The new-chain shell (lib/qr_shell.dart, PL-9 B): Spendable is the first thing on the first
// tab, a number only once the wallet checked the chain to the node's tip and then the chain's own
// figure; Flow is the coin loader until then, and then the wallet's own pay code and claim tag;
// Closure holds the private codes and licences; the corner names the network. Against
// crypto/vectors/qr_wallet_notes.json (Bob's notes on its chain).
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
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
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

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final bob = (v['wallets'] as Map)['bob'] as Map<String, dynamic>;
  final seed = _b(bob['seed']);
  final spendable = BigInt.parse(((bob['view'] as Map)['spendable'] as List).last as String);
  final net = QrNetwork.regtest(genesisTimeMs: BigInt.parse((v['genesis'] as Map)['timeMs'] as String));
  _start = net.genesis.timeMs;

  testWidgets('Spendable first; a number only at the tip, the chain\'s own; Flow loads until then; Closure; corner', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    final saves = <Map<String, Object?>>[];
    final w = qrOpenWallet(
      seed: seed,
      network: net,
      saved: null,
      nodes: () => [QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true)],
      save: (s) async => saves.add(s),
      connect: (_) async => _Node(blocks),
      hash: _sha,
      nowMs: () => BigInt.parse('9000000000000'),
    );
    await tester.pumpWidget(MaterialApp(home: QrShell(wallet: w, cornerLabel: kQrRegtestLabel, version: 'test', startFollowing: false)));

    expect(find.text(kQrRegtestLabel), findsOneWidget);
    // The first text under the corner is Spendable, and it is not a number yet.
    final first = tester.getTopLeft(find.descendant(of: find.byKey(const Key('qr-balance')), matching: find.text('Spendable')));
    for (final other in [find.byKey(const Key('qr-follow'))]) {
      expect(tester.getTopLeft(other).dy, greaterThan(first.dy));
    }
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, kQrSpendableSyncing);
    await tester.tap(find.byKey(const Key('qr-tab-Receive')));
    await tester.pump();
    expect(find.byType(ShearCoinLoader), findsOneWidget);
    expect(find.byKey(const Key('qr-pay-code-text')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Spendable')));
    await tester.runAsync(() => w.controller.round());
    await tester.pump();
    expect(w.controller.phase, QrWalletPhase.atTip);
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, '${sheText(spendable)} SHE');
    expect(
      tester.getTopLeft(find.descendant(of: find.byKey(const Key('qr-balance')), matching: find.text('Claimable'))).dy,
      greaterThan(tester.getTopLeft(find.descendant(of: find.byKey(const Key('qr-balance')), matching: find.text('Spendable'))).dy),
    );
    expect(tester.widget<Text>(find.byKey(const Key('qr-claimable'))).data, '${sheText(w.controller.sync.ledger.claimable)} SHE');
    expect(find.textContaining('Checked to block ${blocks.length}'), findsOneWidget);

    await tester.tap(find.byKey(const Key('qr-tab-Receive')));
    await tester.pump();
    expect(find.byType(ShearCoinLoader), findsNothing);
    final keys = QrWalletKeys.fromSeed(seed);
    final pay = tester.widget<SelectableText>(find.byKey(const Key('qr-pay-code-text'))).data!;
    expect(pay, 'Pay code ${qrPayCodeFingerprint(qrEncodePayCode(qrMainPayCode(keys, addressIndex: 0)))}');
    expect(find.byKey(const Key('qr-claim-tag-text')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Mining')));
    await tester.pump();
    final tag = tester.widget<SelectableText>(find.byKey(const Key('qr-claim-tag-text'))).data!;
    expect(tag, qrEncodeClaimTag(qrClaimKeyTag(qrClaimKeySecret(keys.sk))));
    expect(tag.startsWith('shc1'), isTrue);
    expect(find.byKey(const Key('qr-pay-code-text')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Codes')));
    await tester.pump();
    expect(find.text('Private codes'), findsOneWidget);
    expect(find.byKey(const Key('qr-import-shares')), findsNothing);

    await tester.tap(find.byKey(const Key('qr-tab-Closure')));
    await tester.pump();
    expect(find.text('Private codes'), findsNothing);
    expect(find.byKey(const Key('qr-import-shares')), findsOneWidget);
    expect(find.text('Import mined shares'), findsOneWidget);
    expect(find.byKey(const Key('qr-licences')), findsOneWidget);
    expect(find.textContaining('(this machine)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null);

  // Round 3, FUX P3-8c. A guard: it passes with the code the lane read, and fails when the shell
  // no longer shows the goal's line (Spendable went down and nothing says why).
  testWidgets('the shell says what the wallet is merging coins for', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saves = <Map<String, Object?>>[];
    QrOpenWallet open(Map<String, dynamic>? saved) => qrOpenWallet(
          seed: seed,
          network: net,
          saved: saved,
          nodes: () => [QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true)],
          save: (s) async => saves.add(s),
          connect: (_) async => _Node(blocks),
          hash: _sha,
          nowMs: () => BigInt.parse('9000000000000'),
        );
    final first = open(null);
    await tester.runAsync(() => first.controller.round());
    expect(saves, isNotEmpty, reason: 'control: the wallet was saved at the tip');
    first.controller.dispose();
    final state = jsonDecode(jsonEncode(saves.last)) as Map<String, dynamic>;
    final w = open({
      ...state,
      'coinGoal': {
        'kind': 'coins',
        'need': '1000000',
        'fee': '1000',
        'steps': 1,
        'step': 1,
        'waiting': ['ab' * 48],
        'nextAt': blocks.length + 10,
        'heldUntil': blocks.length + 40,
      },
    });
    addTearDown(w.controller.dispose);
    expect(w.startedAgain, isNull, reason: 'control: the saved state was opened');
    await tester.pumpWidget(MaterialApp(home: QrShell(wallet: w, cornerLabel: kQrRegtestLabel, version: 'test', startFollowing: false)));
    expect(find.byKey(const Key('qr-goal-merge')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('qr-goal-merge'))).data, startsWith('Merging your coins for this payment. It goes on by itself once the wallet is at the tip.'));
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: skip != null);

  // Fails when a file of this chain that does not check is said to be of another chain.
  testWidgets('a saved state that was not taken: the shell says why the chain is read from its start', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saves = <Map<String, Object?>>[];
    QrOpenWallet open(Map<String, dynamic>? saved) => qrOpenWallet(
          seed: seed,
          network: net,
          saved: saved,
          nodes: () => [QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true)],
          save: (s) async => saves.add(s),
          connect: (_) async => _Node(blocks),
          hash: _sha,
          nowMs: () => BigInt.parse('9000000000000'),
        );
    final first = open(null);
    await tester.runAsync(() => first.controller.round());
    first.controller.dispose();
    final state = jsonDecode(jsonEncode(saves.last)) as Map<String, dynamic>;
    for (final (change, line) in [
      ({'chain': 'ab' * 48}, 'The saved wallet state was of another chain, so this wallet reads this chain from its start.'),
      ({'ledger': 7}, 'The saved wallet state did not check, so this wallet reads this chain from its start.'),
    ]) {
      final w = open({...state, ...change});
      expect(w.startedAgain, isNotNull, reason: 'control');
      await tester.pumpWidget(MaterialApp(key: UniqueKey(), home: QrShell(wallet: w, cornerLabel: kQrRegtestLabel, version: 'test', startFollowing: false)));
      expect(tester.widget<Text>(find.byKey(const Key('qr-started-again'))).data, line);
      await tester.pumpWidget(const SizedBox.shrink());
      w.controller.dispose();
    }
  }, skip: skip != null);
}
