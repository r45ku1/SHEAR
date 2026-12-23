// Round 2 of the review lanes on automatic coin control (21 Dec 2026): the cases that name
// something the round added (a draw for the split, the merges of a plan, the lines of a goal's
// end, the round a regained focus runs). With the code as the lanes read it this file does not
// build; qr_coin_control_r2_test.dart holds the cases that fail there on what the wallet does.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show lifecycleStep;
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE

void main() {
  group('the split of a send (PA-6)', () {
    // Coins of 0.5, 0.4 and 0.3 SHE pay 1 SHE in two transactions: (0.5, 0.4) and (0.3).
    final coins = <QrCoin>[
      (position: 1, value: BigInt.from(50000000000)),
      (position: 2, value: BigInt.from(40000000000)),
      (position: 3, value: BigInt.from(30000000000)),
    ];
    final cap0 = BigInt.from(90000000000) - testLevy, cap1 = BigInt.from(30000000000) - testLevy;
    final slack = cap0 + cap1 - testShe;

    test('the change of each part is drawn between one unit and all the part holds but one, leaving every later part room for the same', () {
      final asked = <BigInt>[];
      final least = qrSplitPay(coins, testShe, testLevy, draw: (max) {
        asked.add(max);
        return BigInt.zero;
      })!;
      // The least the first part can leave is one unit (the second part can take the rest of the
      // slack: it holds more), the most all the slack but the one unit the second part leaves.
      expect(slack < cap1, isTrue, reason: 'control');
      expect(least.first.change, BigInt.one);
      expect(least.last.change, slack - BigInt.one);
      final most = qrSplitPay(coins, testShe, testLevy, draw: (max) => max - BigInt.one)!;
      expect(most.first.change, slack - BigInt.one);
      expect(most.last.change, BigInt.one);
      expect(asked, [slack - BigInt.one], reason: 'one draw, over the whole range from 1 to the slack less 1, for a send of two parts');
      for (final parts in [least, most]) {
        expect(parts.fold(BigInt.zero, (s, p) => s + p.amount), testShe);
        expect(parts.every((p) => p.amount > BigInt.zero && p.change > BigInt.zero), isTrue);
      }
    });

    test('a draw outside its range, or no room for change in each part, leaves the parts as chosen: the send is still exact', () {
      final wild = qrSplitPay(coins, testShe, testLevy, draw: (max) => max)!;
      expect(wild.fold(BigInt.zero, (s, p) => s + p.amount), testShe);
      // No slack at all: 1.2 SHE less two levies from these coins.
      final all = qrSplitPay(coins, BigInt.from(120000000000) - testLevy * BigInt.two, testLevy)!;
      expect(all.every((p) => p.change == BigInt.zero), isTrue);
    });

    test('the wallet\'s own draw stays below its bound', () {
      for (final max in [BigInt.one, BigInt.two, BigInt.from(1000), BigInt.parse('340282366920938463463374607431768211456')]) {
        for (var i = 0; i < 50; i++) {
          final r = qrSecureBelow(max);
          expect(r >= BigInt.zero && r < max, isTrue);
        }
      }
    });
  });

  group('the plan of merges (FUX P3-4)', () {
    test('a merge step says how many merges the whole goal takes', () {
      final coins = <QrCoin>[for (var i = 0; i < 10; i++) (position: i, value: _coin)];
      // Pi SHE from ten coins of 0.35: nine coins down to two, seven merges, four of them now.
      final step = qrMergeStep(coins, qrLockUnits[0] + testLevy, testLevy, target: 2)!;
      expect(step.pairs.length, 4);
      expect(step.merges, 7);
      expect(step.steps, 3);
    });

    test('the levy line of a send that needs merging first', () {
      final one = sheText(kQrSendLevy);
      expect(qrSendLevyLine(null, kQrSendLevy, merges: 3), 'Levy $one SHE a transaction: 3 merges first, then up to 4 transactions');
      expect(qrSendLevyLine(null, kQrSendLevy, merges: 1), 'Levy $one SHE a transaction: 1 merge first, then up to 4 transactions');
      expect(qrSendLevyLine(null, kQrSendLevy), 'Levy $one SHE a transaction: your coins are merged first, then up to 4 transactions');
      expect(qrSendLevyLine(1, kQrSendLevy), 'Levy $one SHE');
    });
  });

  group('a window that regains focus (FUX P3-7)', () {
    test('never away: it reads at once, a round, and does not resume', () {
      final step = lifecycleStep(false, AppLifecycleState.resumed);
      expect(step.round, isTrue);
      expect(step.resume, isFalse);
    });
    test('back from away: it resumes (which runs the round itself), and nothing else runs a round', () {
      final back = lifecycleStep(true, AppLifecycleState.resumed);
      expect(back.resume, isTrue);
      expect(back.round, isFalse);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.detached]) {
        expect(lifecycleStep(false, s).round, isFalse, reason: '$s');
        expect(lifecycleStep(true, s).round, isFalse, reason: '$s');
      }
    });
    test('the app\'s handler runs the round on the link held, and not as one of the clock\'s (PA-16)', () {
      final src = File('lib/main.dart').readAsStringSync();
      final at = src.indexOf('void didChangeAppLifecycleState(AppLifecycleState state) {');
      final handler = src.substring(at, src.indexOf('\n  }\n', at));
      expect(handler, contains('if (step.round) unawaited(_qr?.controller.round(timed: false));'));
    });
  });

  group('the lines of a goal\'s end (exact text)', () {
    final amount = sheText(BigInt.from(75000000000));
    test('the send or lock the wallet made by itself went', () {
      expect(qrCoinDoneLine('send:75000000000'),
          'The merging is done and the wallet sent your send of $amount SHE by itself. The node has it. Spendable changes when the chain shows it in a block.');
      expect(qrCoinDoneLine('lock:1'), 'The merging is done and the wallet handed your lock in by itself. The node has it.');
      expect(qrCoinDoneLine('lock:3'), 'The merging is done and the wallet handed your locks in by itself. The node has it.');
      expect(qrCoinDoneLine('coins'), 'The merging is done: this payment can go now.');
    });
    test('it went in part', () {
      expect(qrCoinFaultLine('qr_goal_partial:75000000000:qr_send_timeout'), contains('For the next part the node did not answer in time, so it may still land; nothing after it was sent.'));
    });
    test('it was handed in and not answered', () {
      expect(qrCoinFaultLine('qr_goal_unknown:send'),
          'The merging is done and the wallet handed your send in, but the node did not answer. It may still land: check History before you send again.');
      expect(qrCoinFaultLine('qr_goal_unknown:lock'),
          'The merging is done and the wallet handed your lock in, but the node did not answer. It may still land: check History before you lock again.');
    });
    test('it was never handed in: nothing went, and the merged coins are ready', () {
      expect(qrCoinFaultLine('qr_goal_failed:send:qr_prover_exit'),
          'The merging is done, but your send was not handed in (the proof could not be built on this device). Nothing of it went. Your merged coins are ready: send it again from the Send form.');
      expect(qrCoinFaultLine('qr_goal_failed:lock:qr_lock_many_notes'), startsWith('The merging is done, but your lock was not handed in (it could not be built: qr_lock_many_notes). Nothing was locked.'));
    });
    test('why a hand-in did not go, in words', () {
      expect(qrHandInWhy('qr_send_timeout'), 'the node did not answer in time');
      expect(qrHandInWhy('qr_send_no_node'), 'the node takes no sends');
      expect(qrHandInWhy('qr_wallet_closed'), 'the link to the node dropped');
    });
    test('a lock whose terms moved under its proof', () {
      expect(qrVortexFaultLine('qr_lock_terms_moved'), kQrLockTermsMoved);
      expect(kQrLockTermsMoved,
          'Nothing was locked: while the proof was built the chain moved on, and a lock now would unlock in a later epoch than when you pressed Lock. Press Lock again to lock on the new terms.');
    });
    test('the vote lines', () {
      expect(qrVoteNextBallotLine(1), 'Your lock can vote in 1 block, on the next ballot.');
      expect(qrVotePausesLine(1, locks: 2), 'Voting pauses when this epoch ends in 1 block. Your locks can vote once the next epoch starts with its first lock.');
    });
  });

  group('over the wallet', () {
    setUpAll(() {
      expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
          reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
      qrWalletOpenLibrary();
    });

    test('how many merges a send that cannot go yet takes, and what the wallet says once it sent it by itself', () async {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xe1);
      final chain = testChainWith(keys, List.filled(20, _coin));
      final node = TestNode(chain);
      final c = testController(testSync(keys), node, pick: (_) => 0);
      addTearDown(c.dispose);
      await c.round();
      final three = testShe * BigInt.from(3);
      expect(c.payTxs(three, kQrSendLevy), isNull, reason: 'control: it needs merging first');
      expect(c.payMerges(three, kQrSendLevy), 1);
      expect(c.payMerges(testShe * BigInt.from(8), kQrSendLevy), isNull, reason: 'more than the coins: no plan');
      expect(c.coinDone, isNull);
      final to = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xe2), addressIndex: 0);
      expect((await c.pay(to: to, amount: three, fee: kQrSendLevy, book: testBook, prove: testProve)).merging, isTrue);
      for (var i = 0; i < 8 && c.coinGoal != null; i++) {
        node.mine();
        chain.empty(chain.height + 18);
        await c.round();
      }
      expect(c.coinGoal, isNull);
      expect(c.coinFault, isNull);
      expect(c.coinDone, 'send:$three');
      expect(qrCoinGoalLine(c), qrCoinDoneLine('send:$three'));
      // The next send the user asks for clears it.
      node.mine();
      chain.empty(chain.height + 18);
      await c.round();
      await c.pay(to: to, amount: BigInt.from(1000000), fee: kQrSendLevy, book: testBook, prove: testProve);
      expect(c.coinDone, isNull);
      expect(qrCoinGoalLine(c), isNull);
    });

    test('the blocks the running epoch has left', () async {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xe3);
      final chain = testChainWith(keys, [_coin]);
      final c = testController(testSync(keys), TestNode(chain));
      addTearDown(c.dispose);
      await c.round();
      final locks = c.sync.ledger.locks;
      expect(locks.epochBlocksLeft, qrReserveRegtest.epochBlocks - locks.height);
      chain.empty(qrReserveRegtest.epochBlocks);
      await c.round();
      expect(c.sync.ledger.locks.epochBlocksLeft, isNull, reason: 'the next epoch waits for its first lock');
    });
  });
}
