// A withdrawal ends a lock and gives up the return of an ended period the lock has not claimed; the chain does not
// refuse it for that. So the wallet looks right before it hands one in, and before it hands a kept one in again: a
// period may end while the proof is built, while another hand-in is waited for, or while no node is to be had.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrKindReserve;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_reserve.dart' show kQrWithdrawNotSent;
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_memory_outbox.dart';
import 'support/qr_test_chain.dart';
import 'support/two_link_net.dart';

int _mode(Object? item) => ((item! as Map)['core'] as Uint8List)[4 + 7 * qrDigestLen + 16];
bool _withdrawal(Object? item) => (item! as Map)['kind'] == qrKindReserve && _mode(item) == 1;

void main() {
  setUpAll(() => expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull));

  // A lock made in the cutoff of epoch 0, epoch 1 opened by a second one, and the chain one block before the end of
  // epoch 1's first period: the first lock can be withdrawn and nothing of it is due.
  Future<({TestChain chain, TwoLinkNet net, QrWalletController c, int lock, Duration Function() tick})> rig() async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x75);
    final chain = testChainWith(keys, List.filled(4, testShe * BigInt.from(4)));
    final net = TwoLinkNet(TestNode(chain));
    var now = Duration.zero;
    final c = QrWalletController(
      sync: testSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: net.connect,
      save: (_) async {},
      voteBook: testBook,
      voteProve: testProve,
      outbox: MemoryOutbox(),
      clock: () => now,
      backgroundIdleRounds: 1 << 30,
    );
    addTearDown(c.dispose);
    Future<void> at(int h) async {
      chain.empty(h);
      await c.round();
      expect(c.sync.ledger.height, h);
    }

    await at(430);
    await c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
    net.node.mine();
    await at(485);
    expect(c.sync.ledger.locks.epoch.waiting, isTrue, reason: 'control');
    await c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
    net.node.mine();
    final start = chain.height - 1;
    await at(start + 29);
    final locks = c.sync.ledger.locks;
    expect(locks.epoch.epoch, 1, reason: 'control');
    final k = locks.live.firstWhere((l) => l.unlock == 1);
    expect(locks.claimDue(k), isFalse, reason: 'control: nothing is due at the press');
    return (chain: chain, net: net, c: c, lock: k.position, tick: () => now += const Duration(minutes: 1));
  }

  Future<String> outcome(Future<Object?> f) => f.then((_) => 'went', onError: (Object e) => e is QrError ? e.reason : '$e');
  bool due(QrWalletController c, int lock) => c.sync.ledger.locks.live.any((l) => l.position == lock && c.sync.ledger.locks.claimDue(l));

  test('control: no period ends in between, the withdrawal goes', () async {
    final r = await rig();
    expect(await outcome(r.c.reserve(mode: 'withdraw', lock: r.lock, fee: testLevy, book: testBook, prove: testProve)), 'went');
    expect(r.net.node.asked.where(_withdrawal), hasLength(1));
  });

  test('a period ends while the proof is built: the withdrawal is not handed in, and its return can be claimed', () async {
    final r = await rig();
    final gate = Completer<void>();
    final out = outcome(r.c.reserve(mode: 'withdraw', lock: r.lock, fee: testLevy, book: testBook, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    }));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    r.chain.add();
    await r.c.round();
    expect(due(r.c, r.lock), isTrue, reason: 'control: the wallet has read the end of the period');
    gate.complete();
    expect(await out, 'qr_reserve_claim_first');
    expect(r.net.node.asked.where(_withdrawal), isEmpty);
  });

  test('a period ends while another hand-in waits for its answer', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final other = outcome(r.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve));
    for (var i = 0; i < 100 && r.net.node.asked.length < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(r.net.node.asked, hasLength(3), reason: 'control: the other one is with the node');
    final out = outcome(r.c.reserve(mode: 'withdraw', lock: r.lock, fee: testLevy, book: testBook, prove: testProve));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    r.chain.add();
    await r.c.round();
    expect(due(r.c, r.lock), isTrue, reason: 'control: read beside the other hand-in');
    r.net.answers!.complete();
    r.net.answers = null;
    await other;
    expect(await out, 'qr_reserve_claim_first');
    expect(r.net.node.asked.where(_withdrawal), isEmpty);
  });

  test('a withdrawal the node did not take, kept to be handed in again: not after a period has ended', () async {
    final r = await rig();
    r.net.node.answerOf = (_) => const QrSubmitAnswer(false, 'mempool_full');
    expect(await outcome(r.c.reserve(mode: 'withdraw', lock: r.lock, fee: testLevy, book: testBook, prove: testProve)), 'qr_kept');
    expect(r.net.node.asked.where(_withdrawal), hasLength(1));
    r.net.node.answerOf = null;
    r.chain.add();
    r.tick();
    await r.c.round();
    expect(due(r.c, r.lock), isTrue, reason: 'control');
    r.chain.add();
    r.tick();
    await r.c.round();
    expect(r.net.node.asked.where(_withdrawal), hasLength(1), reason: 'not handed in again');
    // A node has had it: it is not said that it was not sent.
    expect(qrHoldLine(r.c), contains('No node has said yes to'));
    expect('${qrHoldLine(r.c)} ${qrUnfinishedLine(r.c)}', isNot(contains('was not sent')));
  });

  test('the lock is free again after the look: its claim goes, and then the withdrawal', () async {
    final r = await rig();
    final gate = Completer<void>();
    final out = outcome(r.c.reserve(mode: 'withdraw', lock: r.lock, fee: testLevy, book: testBook, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    }));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    r.chain.add();
    await r.c.round();
    gate.complete();
    expect(await out, 'qr_reserve_claim_first');
    expect(await outcome(r.c.reserve(mode: 'claim', lock: r.lock, fee: testLevy, book: testBook, prove: testProve)), 'went');
    r.net.node.mine();
    r.chain.empty(r.chain.height + 20);
    await r.c.round();
    await r.c.round();
    final k = r.c.sync.ledger.locks.live.firstWhere((l) => l.unlock == 1);
    expect(due(r.c, k.position), isFalse, reason: 'control: claimed');
    expect(await outcome(r.c.reserve(mode: 'withdraw', lock: k.position, fee: testLevy, book: testBook, prove: testProve)), 'went');
  });

  test('a withdrawal no node was ever given is let go once a period has ended: the lock is free, and that is said', () async {
    final r = await rig();
    // The node goes while the proof is built.
    final gate = Completer<void>();
    final out = outcome(r.c.reserve(mode: 'withdraw', lock: r.lock, fee: testLevy, book: testBook, prove: (_) async {
      await gate.future;
      return Uint8List(0);
    }));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    r.net.away = true;
    for (final l in r.net.live) {
      l.close();
    }
    await r.c.round();
    gate.complete();
    expect(await out, 'qr_kept');
    expect(r.net.node.asked.where(_withdrawal), isEmpty, reason: 'control');
    expect(r.c.handedTxs, hasLength(1), reason: 'control: kept');
    r.chain.add();
    r.net.away = false;
    for (var i = 0; i < 4; i++) {
      r.tick();
      await r.c.round();
    }
    expect(due(r.c, r.lock), isTrue, reason: 'control');
    expect(r.net.node.asked.where(_withdrawal), isEmpty);
    expect(r.c.handedTxs, isEmpty);
    expect(qrUnfinishedLine(r.c), contains(kQrWithdrawNotSent));
    expect(await outcome(r.c.reserve(mode: 'claim', lock: r.lock, fee: testLevy, book: testBook, prove: testProve)), 'went');
  });
}
