// Round 1 of the review lanes (21 Dec 2026), the cases that need what round 1 adds: the lines the
// wallet says (exact text, for the Owner), resuming only after the app was away, the vote line as
// a function of what Vortex reads, and the lock terms a goal keeps. The behaviour cases are in
// qr_coin_control_r1_test.dart.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show lifecycleStep;
import 'package:shear_wallet/qr/qr_coin_plan.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_lock_book.dart' show QrOwnLock;
import 'package:shear_wallet/qr/qr_send_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_vortex_panel.dart';
import 'package:shear_wallet/qr/qr_waiting_table.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

final BigInt _coin = BigInt.from(35000000000); // 0.35 SHE

({List<QrOwnLock> claims, List<QrOwnLock> withdrawals, int claimFirst, List<({QrOwnLock lock, int tags})> votes, int queued, bool voteOpen, int live, int? voteIn, int voteInLocks}) _ready(
        {int queued = 0, int? voteIn, int voteInLocks = 0}) =>
    (claims: const [], withdrawals: const [], claimFirst: 0, votes: const [], queued: queued, voteOpen: true, live: 1, voteIn: voteIn, voteInLocks: voteInLocks);

void main() {
  group('resume only after the app was away (CA P2-1, FUX P2-1)', () {
    bool resumes(List<AppLifecycleState> states) {
      var away = false, resumed = false;
      for (final s in states) {
        final step = lifecycleStep(away, s);
        away = step.away;
        resumed = resumed || step.resume;
      }
      return resumed;
    }

    test('a desktop window that only lost focus and got it back does not resume', () {
      expect(resumes([AppLifecycleState.inactive, AppLifecycleState.resumed]), isFalse);
    });
    test('minimised (hidden) or behind the home screen (paused), then back: it resumes, once', () {
      expect(resumes([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]), isTrue);
      expect(resumes([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]), isTrue);
      final back = lifecycleStep(true, AppLifecycleState.resumed);
      expect(back.away, isFalse, reason: 'a second resumed after it does not resume again');
      expect(lifecycleStep(back.away, AppLifecycleState.resumed).resume, isFalse);
    });
    test('the app\'s handler takes the step', () {
      final src = File('lib/main.dart').readAsStringSync();
      final at = src.indexOf('void didChangeAppLifecycleState(AppLifecycleState state) {');
      final handler = src.substring(at, src.indexOf('\n  }\n', at));
      expect(handler, contains('final step = lifecycleStep(_wasAway, state);'));
      expect(handler, contains('if (!step.resume) return;'));
      expect(handler, contains('unawaited(_qr?.controller.resume());'));
    });
  });

  group('the vote line (VS F3, F4, FUX P3-1, P3-8)', () {
    test('no lock can vote and none waits for an anchor: "No lock of this wallet can vote now."', () {
      expect(qrVoteStatusLine(_ready()), kQrVoteNone);
      expect(kQrVoteNone, 'No lock of this wallet can vote now.');
    });
    test('votes the wallet casts by itself are said before a lock that waits for an anchor', () {
      expect(qrVoteStatusLine(_ready(queued: 2, voteIn: 5, voteInLocks: 1), closes: 100), qrVoteFollowLine(2));
    });
    test('a lock an anchor holds two blocks or more before the ballot closes: the exact blocks', () {
      // The node takes a vote only while two blocks of the ballot are left: 5 blocks on, of 7.
      expect(qrVoteStatusLine(_ready(voteIn: 5, voteInLocks: 1), closes: 7), 'Your lock can vote in 5 blocks (waiting for anchor confirmation).');
      expect(qrVoteStatusLine(_ready(voteIn: 5, voteInLocks: 1), closes: 6), isNot(startsWith('Your lock can vote in 5 blocks (')),
          reason: 'at the tip 5 blocks on, one block of 6 is left: the node refuses the vote');
      expect(qrVoteStatusLine(_ready(voteIn: 5, voteInLocks: 1)), 'Your lock can vote in 5 blocks (waiting for anchor confirmation).', reason: 'no ballot count known');
    });
    test('the ballot closes first, before the cutoff: the lock votes on the next ballot, which opens at once', () {
      expect(qrVoteWaitLine(14, 3, locks: 3, ends: 63), 'Your locks can vote in 14 blocks, on the next ballot.');
      expect(qrVoteWaitLine(2, 3, ends: 63), 'Your lock can vote in 3 blocks, on the next ballot.', reason: 'held before the ballot closes, but too late for it: from the cutoff');
      expect(qrVoteStatusLine(_ready(voteIn: 14, voteInLocks: 1), closes: 3, ends: 63), 'Your lock can vote in 14 blocks, on the next ballot.');
    });
    test('the epoch ends first: voting pauses, the ballot goes on in the next epoch, and no count is promised', () {
      const one = 'Voting pauses when this epoch ends in 4 blocks. Your lock can vote once the next epoch starts with its first lock.';
      expect(qrVoteWaitLine(12, 4, ends: 4), one);
      expect(qrVoteStatusLine(_ready(voteIn: 12, voteInLocks: 1), closes: 4, ends: 4), one);
      expect(qrVoteWaitLine(12, 4, locks: 2, ends: 4), 'Voting pauses when this epoch ends in 4 blocks. Your locks can vote once the next epoch starts with its first lock.');
      expect(qrVoteWaitLine(62, 3, ends: 63), startsWith('Voting pauses when this epoch ends in 63 blocks.'), reason: 'before the cutoff, held only at the epoch\'s last tip');
      expect(qrVoteWaitLine(12, 1, ends: 1), startsWith('Voting pauses when this epoch ends in 1 block.'));
      for (final line in [qrVoteWaitLine(12, 4, ends: 4), qrVoteWaitLine(14, 3, ends: 63)]) {
        expect(line, isNot(contains('later ballot')));
      }
    });
  });

  group('the lines of coin control (exact text)', () {
    test('the send form', () {
      expect(qrSendDoneLine(1, kQrSendLevy), kQrSendDone);
      final one = sheText(kQrSendLevy), three = sheText(kQrSendLevy * BigInt.from(3)), four = sheText(kQrSendLevy * BigInt.from(4));
      expect(qrSendDoneLine(3, kQrSendLevy),
          'Sent in 3 transactions, all for the next block: levies $three SHE in all. The node has them. Spendable changes when the chain shows them in a block.');
      expect(qrSendLevyLine(1, kQrSendLevy), 'Levy $one SHE');
      expect(qrSendLevyLine(4, kQrSendLevy), 'Levy $four SHE: 4 transactions of $one SHE each');
      expect(qrSendFaultLine('qr_spend_levies'), kQrSendShortLevies);
      expect(qrPayPartialLine(BigInt.from(40000000000), 'qr_send_timeout'),
          'Only ${sheText(BigInt.from(40000000000))} SHE of it surely went to the node. For the next part the node did not answer in time, so it may still land; nothing after it was sent. Check History and Spendable before you send the rest.');
    });
    test('the merging that stopped', () {
      expect(qrCoinFaultLine('qr_coins_moved'),
          'The merging stopped: another transaction spent a merged coin. Nothing more was sent by itself; check History before you send or lock again.');
      expect(qrCoinFaultLine('qr_lock_terms_moved'),
          'The merging stopped: a lock now would unlock in a later epoch than when you pressed Lock. Nothing was locked, and every merged coin stays yours: press Lock again to lock on the new terms.');
    });
    test('the claim being built', () {
      expect(qrClaimBuildingLine(BigInt.from(9999000)), 'Claiming ${sheText(BigInt.from(9999000))} SHE: building the proof on this device.');
    });
    test('the table stacks on a screen under 480 dp', () {
      expect(qrWaitingTableNarrow, 480);
    });
    test('what the coins reach merged down to a count', () {
      final coins = <QrCoin>[for (var i = 0; i < 10; i++) (position: i, value: _coin)];
      expect(qrMergeReach(coins, kQrSendLevy, target: 8), _coin * BigInt.from(10) - kQrSendLevy * BigInt.two);
      expect(qrMergeReach([...coins, (position: 99, value: BigInt.from(500))], kQrSendLevy, target: 8), _coin * BigInt.from(10) - kQrSendLevy * BigInt.two,
          reason: 'a coin worth no more than a levy is left out');
    });
  });

  group('over the wallet', () {
    setUpAll(() {
      expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
          reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
      qrWalletOpenLibrary();
    });

    test('the home card says why Spendable went down while the wallet merges by itself (FUX P2-2)', () async {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xd1);
      final chain = testChainWith(keys, List.filled(12, _coin));
      final node = TestNode(chain);
      // Quiet 1 round, and 1 more drawn: the merge goes in the second round, and the next one
      // not before two more quiet rounds.
      final c = testController(testSync(keys), node, backgroundIdleRounds: 1, pick: (max) => max - 1);
      addTearDown(c.dispose);
      await c.round();
      expect(node.handed, isEmpty);
      await c.round();
      expect(node.handed.length, 1, reason: 'control: one merge of its own');
      expect(qrSelfMergeLine(c),
          'The wallet is merging two of your coins into one, so later sends and locks take fewer transactions. Nothing leaves the wallet but the levy; the merged coin is Spendable once an anchor holds it.');
      node.mine();
      await c.round();
      expect(qrSelfMergeLine(c), isNull, reason: 'gone once the block holds it');
    });

    test('how many transactions the amount typed takes now', () async {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xd3);
      final chain = testChainWith(keys, List.filled(3, _coin));
      final c = testController(testSync(keys), TestNode(chain));
      addTearDown(c.dispose);
      await c.round();
      expect(c.payTxs(BigInt.from(30000000000), kQrSendLevy), 1);
      expect(c.payTxs(BigInt.from(80000000000), kQrSendLevy), 2);
      expect(c.payTxs(testShe * BigInt.two, kQrSendLevy), isNull, reason: 'more than the coins');
    });

    test('the unlock epoch a goal keeps is the one the lock gets when it lands', () async {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xd5);
      final chain = testChainWith(keys, [testShe * BigInt.two, testShe * BigInt.two]);
      final node = TestNode(chain);
      final c = testController(testSync(keys), node);
      addTearDown(c.dispose);
      await c.round();
      final before = c.sync.ledger.locks.nextLockUnlock;
      await c.lock(locks: 1, unit: 0, fee: kQrSendLevy, book: testBook, prove: testProve);
      node.mine();
      await c.round();
      expect(c.sync.ledger.locks.live.single.unlock, before);
    });

    test('the goal line says from which block the next step may go, and at which once its wait is drawn', () async {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0xd7);
      final chain = testChainWith(keys, List.filled(10, _coin));
      final node = TestNode(chain);
      final c = testController(testSync(keys), node, pick: (max) => 3);
      addTearDown(c.dispose);
      await c.round();
      try {
        await c.lock(locks: 1, unit: 0, fee: kQrSendLevy, book: testBook, prove: testProve);
      } on QrError catch (e) {
        expect(e.reason, 'qr_lock_merging');
      }
      expect(qrCoinGoalLine(c), contains(' from block ${c.coinGoal!.nextAt},'));
      node.mine();
      chain.empty(chain.height + qrAnchorMinDepth + qrAnchorStep);
      await c.round();
      final at = c.coinGoal!.readyAt!;
      expect(at, c.sync.ledger.height + 2 + 3);
      expect(qrCoinGoalLine(c), contains(' at block $at,'));
    });
  });
}
