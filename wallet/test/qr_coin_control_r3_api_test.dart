// Round 3 of the review lanes on automatic coin control (21 Dec 2026): the cases that name
// something the round added (the send or lock a goal is making right now, what a goal keeps, a
// round the clock did not ask for, the lines of these), and the exact text of the lines. With the
// code as the lanes read it this file does not build; qr_coin_control_r3_test.dart holds the cases
// that fail there on what the wallet does.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE

void main() {
  final amount = sheText(BigInt.from(75000000000));

  group('the lines (exact text)', () {
    test('a form says of a goal that ended inside the tap what the goal line says, never that nothing was sent (FUX P3-2, WH P3-1, CA P2-2)', () {
      for (final reason in [
        'qr_goal_unknown:send',
        'qr_goal_partial:75000000000:qr_send_timeout',
        'qr_goal_failed:send:qr_prover_exit',
        'qr_goal_closed:send:75000000000',
        'qr_merge_failed:qr_prover_exit',
        'qr_coins_short',
        'qr_coins_stuck',
        'qr_coins_moved',
      ]) {
        expect(qrIsCoinFault(reason), isTrue, reason: reason);
        expect(qrSendFaultLine(reason), qrCoinFaultLine(reason), reason: reason);
        expect(qrSendFaultLine(reason), isNot(contains('Nothing was sent')), reason: reason);
      }
      for (final reason in ['qr_goal_unknown:lock', 'qr_goal_failed:lock:qr_prover_exit', 'qr_merge_failed:unknown', 'qr_coins_moved']) {
        expect(qrVortexFaultLine(reason), qrCoinFaultLine(reason), reason: reason);
        expect(qrVortexFaultLine(reason), isNot(contains('Nothing was sent')), reason: reason);
      }
      expect(qrSendFaultLine('qr_goal_unknown:send'), contains('It may still land: check History'));
      expect(qrVortexFaultLine('qr_goal_unknown:lock'), contains('It may still land: check History'));
      // A refusal of the form's own keeps the form's words.
      for (final reason in ['qr_spend_funds', 'qr_lock_funds', 'qr_lock_terms_moved', 'qr_coins_busy']) {
        expect(qrIsCoinFault(reason), isFalse, reason: reason);
      }
    });

    test('why a hand-in did not go: no node reached, and a fault of the device (FUX P3-7)', () {
      expect(qrHandInWhy('qr_send_unreached'), 'no node could be reached');
      expect(qrHandInWhy('unknown'), 'it failed on this device');
      expect(qrHandInWhy('qr_send_failed'), 'it failed on this device');
      expect(qrHandInWhy('qr_wallet_file'), 'the wallet file could not be written');
      expect(qrHandInWhy('qr_send_no_node'), 'the node takes no sends');
      expect(kQrNoNodeReached, 'No node could be reached, so nothing was sent. Try again once the wallet is back at the tip.');
      expect(qrSendFaultLine('qr_send_unreached'), kQrNoNodeReached);
      expect(qrVortexFaultLine('qr_send_unreached'), kQrNoNodeReached);
    });

    test('CA9-3: no reason says of what a node refused that nothing of it went', () {
      final source = File('lib/qr/qr_wallet_controller.dart').readAsStringSync();
      for (final gone in ['qr_claim_refused:<the node', 'qr_lock_refused:<the node', 'qr_goal_refused:']) {
        expect(source, isNot(contains(gone)));
      }
      final from = source.indexOf('String qrHandInWhy('), words = source.substring(from, source.indexOf('\n}\n', from));
      for (final gone in ['_refused:', 'wallet_submit_', 'the node refused it']) {
        expect(words, isNot(contains(gone)), reason: 'CA10-2');
      }
    });

    test('a link that dropped under a hand-in from Vortex may still land; a node that takes none is still said so (VS V9)', () {
      for (final reason in ['qr_wallet_closed', 'qr_wallet_answer']) {
        expect(qrVortexFaultLine(reason), 'The link to the node dropped before it answered. It may still land: check History before you try again.', reason: reason);
      }
      expect(qrVortexFaultLine('qr_send_no_node'), kQrVortexNodeTakesNone);
    });

    test('the wallet is making the send or lock right now (FUX P2-2, VS V5)', () {
      expect(qrCoinEndingLine('send:75000000000'),
          'The merging is done: the wallet is sending your send of $amount SHE by itself now. Keep the wallet open until this line says the node has it.');
      expect(qrCoinEndingLine('lock:1'), 'The merging is done: the wallet is handing your lock in by itself now. Keep the wallet open until this line says the node has it.');
      expect(qrCoinEndingLine('lock:3'), 'The merging is done: the wallet is handing your locks in by itself now. Keep the wallet open until this line says the node has it.');
    });

    test('the wallet was closed while it was making it (FUX P3-3, WH P3-4, CA P3-3)', () {
      expect(qrCoinFaultLine('qr_goal_closed:send:75000000000'),
          'The wallet was closed while it was sending your send by itself after merging. It was not made again when the wallet opened. It may have gone: check History before you send again.');
      expect(qrCoinFaultLine('qr_goal_closed:lock:1'),
          'The wallet was closed while it was handing your lock in by itself after merging. It was not made again when the wallet opened. It may have gone: check History before you lock again.');
    });

    test('the countdown of a coin kept for the merging (FUX P2-3)', () {
      expect(qrKeptInLine(1), 'Kept for the merging · ready in 1 block');
      expect(qrKeptInLine(13), 'Kept for the merging · ready in 13 blocks');
    });
  });

  group('the split of a send', () {
    // 2.5 SHE from ten coins of 0.35 SHE: four transactions of two coins each.
    final coins = <QrCoin>[for (var i = 0; i < 10; i++) (position: i, value: _coin)];
    final pays = BigInt.from(250000000000);
    final slack = (_coin * BigInt.two - testLevy) * BigInt.from(4) - pays;

    test('the slack is dealt evenly over the parts: no part leaves less change than another on average (PA-14)', () {
      const runs = 2000;
      final sums = List.filled(4, BigInt.zero);
      for (var i = 0; i < runs; i++) {
        final parts = qrSplitPay(coins, pays, testLevy)!;
        expect(parts.length, 4, reason: 'control');
        expect(parts.fold(BigInt.zero, (s, p) => s + p.amount), pays);
        for (var j = 0; j < 4; j++) {
          expect(parts[j].amount > BigInt.zero && parts[j].change > BigInt.zero, isTrue);
          sums[j] += parts[j].change;
        }
      }
      for (var j = 0; j < 4; j++) {
        expect(sums[j].toDouble() / runs / slack.toDouble(), inInclusiveRange(0.2, 0.3), reason: 'part $j');
      }
    });

    // Two guards: they pass with the code as the lanes read it too, and fail when the rule goes.
    test('guard: the wallet\'s own draw covers its whole range (PA-15)', () {
      final half = BigInt.one << 99;
      final drawn = [for (var i = 0; i < 64; i++) qrSecureBelow(half * BigInt.two)];
      expect(drawn.any((r) => r >= half), isTrue);
      expect(drawn.any((r) => r < half), isTrue);
    });

    test('guard: at the end of every draw each of four parts still leaves change (PA-15)', () {
      final parts = qrSplitPay(coins, pays, testLevy, draw: (max) => max - BigInt.one)!;
      expect(parts.length, 4, reason: 'control');
      expect(parts.fold(BigInt.zero, (s, p) => s + p.amount), pays);
      for (final p in parts) {
        expect(p.change >= BigInt.one, isTrue, reason: 'a part that pays two coins whole tells their sum');
        expect(p.amount > BigInt.zero, isTrue);
      }
    });
  });

  group('over the wallet', () {
    setUpAll(() {
      expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
          reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
      qrWalletOpenLibrary();
    });

    QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);

    // The controller over a wallet state's goal and ending, as qr_open_wallet.dart gives them.
    QrWalletController open(QrWalletKeys keys, TestNode node, {Object? goal, Object? ending, List<Map<String, Object?>>? saves, Future<Uint8List> Function(Map<String, Object?> inputs)? prove}) =>
        QrWalletController(
          sync: testSync(keys),
          nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
          connect: (_) async => node,
          save: (s) async => saves?.add(s),
          coinGoal: goal,
          coinEnding: ending,
          voteBook: testBook,
          voteProve: prove ?? testProve,
        );

    Future<void> until(bool Function() done, {int rounds = 400}) async {
      for (var i = 0; i < rounds && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    final half = BigInt.from(50000000000);
    // Goals as the wallet file holds them, their merging done. The goal is made in the test: a pay
    // code needs the native library.
    final kinds = <String, ({List<BigInt> coins, String ending, Map<String, Object?> Function() goal})>{
      'send': (
        coins: List.filled(3, _coin),
        ending: 'send:$half',
        goal: () => {
          'kind': 'send',
          'need': (half + testLevy * BigInt.from(qrPayMaxTxs)).toString(),
          'fee': testLevy.toString(),
          'steps': 1,
          'step': 1,
          'amount': half.toString(),
          'to': qrEncodePayCode(qrMainPayCode(keysOf(0xe6), addressIndex: 0)),
          'waiting': <String>[],
        },
      ),
      'lock': (
        coins: List.filled(2, testShe * BigInt.two),
        ending: 'lock:1',
        goal: () => {
          'kind': 'lock',
          'need': (qrLockUnits[0] + testLevy).toString(),
          'fee': testLevy.toString(),
          'steps': 1,
          'step': 1,
          'locks': 1,
          'unit': 0,
          'waiting': <String>[],
          'unlock': 1,
        },
      ),
    };

    for (final MapEntry(key: kind, value: k) in kinds.entries) {
      test('a wallet closed while its own $kind is proved says so when opened again, and does not make it (FUX P3-3, WH P3-4, CA P3-3)', () async {
        final gate = Completer<void>();
        final keys = keysOf(kind == 'send' ? 0xe5 : 0xe7);
        final node = TestNode(testChainWith(keys, k.coins));
        final saves = <Map<String, Object?>>[];
        final first = open(keys, node, goal: k.goal(), saves: saves, prove: (_) async {
          await gate.future;
          return Uint8List(0);
        });
        unawaited(first.round());
        await until(() => first.coinGoal == null && first.handedTxs.isNotEmpty);
        expect(first.coinEnding, k.ending);
        await until(() => saves.last.containsKey('coinEnding'));
        final state = saves.last;
        expect(state['coinEnding'], k.ending, reason: 'the wallet file says what is being made');
        expect(state.containsKey('coinGoal'), isFalse, reason: 'and holds no goal: it is never made twice');
        // Closed here: the proof never ends.
        first.dispose();
        final again = open(keys, node, goal: state['coinGoal'], ending: state['coinEnding'], saves: saves);
        addTearDown(again.dispose);
        expect(again.coinFault, 'qr_goal_closed:${k.ending}');
        await again.round();
        await again.round();
        expect(node.asked, isEmpty, reason: 'not made again by itself');
        expect(again.coinEnding, isNull);
        expect(qrCoinGoalLine(again), qrCoinFaultLine('qr_goal_closed:${k.ending}'));
        expect(qrCoinGoalLine(again), contains('check History'));
        expect(saves.last.containsKey('coinEnding'), isFalse);
      });
    }

    test('the wallet file no longer says a send is being made once the node has it', () async {
      final keys = keysOf(0xe9);
      final node = TestNode(testChainWith(keys, kinds['send']!.coins));
      final saves = <Map<String, Object?>>[];
      final c = open(keys, node, goal: kinds['send']!.goal(), saves: saves);
      addTearDown(c.dispose);
      await c.round();
      expect(node.handed.length, 1, reason: 'control');
      expect(saves.any((s) => s['coinEnding'] == 'send:$half'), isTrue, reason: 'control: it was written before the proof');
      expect(c.coinEnding, isNull);
      expect(saves.last.containsKey('coinEnding'), isFalse);
    });

    test('a coin ending that is not one is not read from a wallet file', () {
      final keys = keysOf(0xeb);
      final node = TestNode(testChainWith(keys, [_coin]));
      for (final odd in <Object?>[7, '', 'send:', 'send:-1', 'coins:1', 'lock:1x', <String>[]]) {
        final c = open(keys, node, ending: odd);
        expect(c.coinFault, isNull, reason: '$odd');
        expect(qrCoinGoalLine(c), isNull, reason: '$odd');
        c.dispose();
      }
    });

    test('what a goal keeps, and the block it waits in, are known from the block that holds the merged coin (FUX P2-3, WH P3-6)', () async {
      final keys = keysOf(0xed);
      final chain = testChainWith(keys, [testShe * BigInt.two, BigInt.from(60000000000), BigInt.from(60000000000)]);
      final node = TestNode(chain);
      final c = open(keys, node);
      addTearDown(c.dispose);
      await c.round();
      await expectLater(c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_lock_merging')));
      expect(c.coinProving, isFalse);
      expect(c.coinKept, BigInt.zero, reason: 'the merge is in no block yet');
      expect(c.coinKeptBlocks, isEmpty);
      node.mine();
      await c.round();
      expect(c.coinKept, BigInt.from(120000000000) - testLevy);
      expect(c.coinKeptBlocks, {26});
      await c.cancelCoinGoal();
      expect(c.coinKept, BigInt.zero, reason: 'stopped: the coin is the user\'s to spend again');
      expect(c.coinKeptBlocks, isEmpty);
    });

    test('a round the clock did not ask for is no quiet round, and starts no merge of the wallet\'s own (PA-16)', () async {
      final keys = keysOf(0xef);
      final node = TestNode(testChainWith(keys, List.filled(12, _coin)));
      final c = testController(testSync(keys), node, backgroundIdleRounds: 2, pick: (_) => 0);
      addTearDown(c.dispose);
      for (var i = 0; i < 6; i++) {
        await c.round(timed: false);
      }
      expect(node.asked, isEmpty);
      await c.round();
      expect(node.asked, isEmpty, reason: 'the first quiet round');
      await c.round(timed: false);
      await c.round(timed: false);
      expect(node.asked, isEmpty);
      await c.round();
      expect(node.asked.length, 1, reason: 'the second: its own merge goes in a round of the clock');
    });
  });
}
