// The read beside a hand-in, where it goes wrong or goes far: what the screen shows meanwhile, what a hand-in that
// waits is judged on, a run of claims, and a link that goes silent.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrKindLock;
import 'package:shear_wallet/qr/qr_claim_panel.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrWalletBlock;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_test_chain.dart';
import 'support/two_link_net.dart';

typedef _Rig = ({TestChain chain, TwoLinkNet net, QrWalletController c});

void main() {
  setUpAll(() => expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull));

  // 60 shares to claim, and notes for a lock; at the tip and following by itself.
  Future<_Rig> rig({int height = 27, bool follow = true, List<QrNodeAddress> more = const []}) async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x73);
    final chain = testChainWith(keys, List.filled(2, testShe * BigInt.from(4)));
    final file = testShares(keys, 60, 0x64);
    chain.maker.importMinedShares(file.text);
    chain.add(credits: [
      for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
    ]);
    chain.empty(height);
    final net = TwoLinkNet(TestNode(chain));
    final c = QrWalletController(
      sync: testSync(keys)..ledger.importMinedShares(file.text),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true), ...more],
      connect: net.connect,
      save: (_) async {},
      voteBook: testBook,
      voteProve: testProve,
      backgroundIdleRounds: 1 << 30,
    );
    addTearDown(c.dispose);
    await c.round();
    await c.round();
    if (follow) c.start(every: const Duration(milliseconds: 100));
    expect(c.phase, QrWalletPhase.atTip);
    expect(net.live, hasLength(2), reason: 'control');
    return (chain: chain, net: net, c: c);
  }

  Future<bool> until(bool Function() done, {Duration most = const Duration(seconds: 5)}) async {
    final clock = Stopwatch()..start();
    while (!done() && clock.elapsed < most) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return done();
  }

  Future<String> outcome(Future<Object?> f) => f.then((v) => v is List ? 'went ${v.length}' : 'went', onError: (Object e) => e is QrError ? e.reason : '$e');

  test('more than 16 blocks behind beside a hand-in: no sum and syncing until the tip is read', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.handed.isNotEmpty), isTrue, reason: 'control');
    final shown = <String>[];
    var looks = 0;
    r.c.addListener(() {
      final h = r.c.sync.ledger.height;
      if (h >= r.chain.height) return;
      looks += 1;
      if (r.c.phase != QrWalletPhase.syncing || r.c.spendable != null || r.c.claimable != null || r.c.locked != null) shown.add('$h of ${r.chain.height}');
    });
    r.chain.empty(r.chain.height + 40);
    expect(await until(() => r.c.sync.ledger.height == r.chain.height && r.c.phase == QrWalletPhase.atTip), isTrue, reason: 'control');
    expect(looks, greaterThan(0), reason: 'control: the screen was told on the way');
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
    expect(shown, isEmpty, reason: 'sums shown as the tip\'s at these heights');
  });

  test('the read beside a hand-in breaks off: the run of claims goes on, or says why it ended', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final run = outcome(r.c.claimAll(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.handed.isNotEmpty), isTrue, reason: 'control');
    r.net.failScan = true;
    r.chain.add();
    expect(await until(() => r.c.phase == QrWalletPhase.syncing), isTrue, reason: 'control: the read broke off');
    r.net.answers!.complete();
    r.net.answers = null;
    unawaited(Future<void>.delayed(const Duration(milliseconds: 300), () => r.net.failScan = false));
    final said = await run;
    expect(said == 'went 3' || r.c.claimFault != null, isTrue, reason: '$said of 3, and claimFault is ${r.c.claimFault}');
  });

  test('a lock that waits behind another hand-in is judged once the blocks being read beside it are read', () async {
    final r = await rig(height: 477);
    final terms = r.c.sync.ledger.locks.nextLockUnlock;
    r.net.answers = Completer<void>();
    final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.asked.isNotEmpty), isTrue, reason: 'control');
    final locking = outcome(r.c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final gate = Completer<void>();
    r.net.node.scanGate = gate.future;
    r.chain.add();
    r.chain.add();
    expect(await until(() => r.net.live.any((l) => l.asks.last.startsWith('scan'))), isTrue, reason: 'control: the read is out');
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final early = r.net.node.asked.where((i) => i['kind'] == qrKindLock).length;
    gate.complete();
    r.net.node.scanGate = null;
    final said = await locking;
    await until(() => r.c.sync.ledger.height == r.chain.height);
    expect(r.c.sync.ledger.locks.nextLockUnlock, isNot(terms), reason: 'control: the terms have moved');
    expect(early, 0, reason: 'handed in while the blocks that move its terms were being read');
    expect(said, 'qr_lock_terms_moved');
  });

  test('the second link goes silent: once the hand-in is answered the wallet reads on over the first', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.asked.isNotEmpty), isTrue, reason: 'control');
    final second = r.net.live.firstWhere((l) => l.asks.last != 'submit')..silent = true;
    final before = second.asks.length;
    expect(await until(() => second.asks.length > before), isTrue, reason: 'control: asked on it, and no answer');
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
    r.chain.add();
    expect(await until(() => r.c.sync.ledger.height == r.chain.height, most: const Duration(seconds: 5)), isTrue, reason: 'the block, 50 looks later');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a slow link that still answers is not cut off', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.asked.isNotEmpty), isTrue, reason: 'control');
    final links = r.net.links.length;
    // Each answer takes most of the time a link may be still, and there are more than two of them.
    r.net.slow = QrWalletController.besideStill * 0.7;
    r.chain.empty(r.chain.height + 40);
    expect(await until(() => r.net.live.any((l) => l.asks.last.startsWith('headers'))), isTrue, reason: 'control: the read is out');
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
    expect(await until(() => r.c.sync.ledger.height == r.chain.height, most: const Duration(seconds: 40)), isTrue);
    expect(r.net.links, hasLength(links), reason: 'no link was closed and dialled again');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the tip is not reached again in time: the run of claims ends, and says that the rest was not claimed', () async {
    QrWalletController.claimTipWait = const Duration(milliseconds: 400);
    addTearDown(() => QrWalletController.claimTipWait = const Duration(minutes: 1));
    final r = await rig();
    r.net.answers = Completer<void>();
    final run = outcome(r.c.claimAll(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.handed.isNotEmpty), isTrue, reason: 'control');
    r.net.failScan = true;
    r.chain.add();
    expect(await until(() => r.c.phase == QrWalletPhase.syncing), isTrue, reason: 'control');
    r.net.answers!.complete();
    r.net.answers = null;
    expect(await run, 'went 1');
    expect(r.c.claimFault, qrClaimBehind);
    expect(qrClaimRestLine(qrClaimBehind), kQrClaimFellBehind);
    expect(r.c.claimsRunning, isFalse);
  });

  test('Stop ends a run that waits for the tip', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final run = outcome(r.c.claimAll(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.handed.isNotEmpty), isTrue, reason: 'control');
    r.net.failScan = true;
    r.chain.add();
    expect(await until(() => r.c.phase == QrWalletPhase.syncing), isTrue, reason: 'control');
    r.net.answers!.complete();
    r.net.answers = null;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    r.c.stopClaims();
    expect(await run.timeout(const Duration(seconds: 2)), 'went 1');
    expect(r.c.claimFault, isNull);
  });

  test('an ask of what waits is still out: nothing else is asked on that link', () async {
    final r = await rig();
    r.net.waitingGate = Completer<void>();
    r.chain.add();
    bool stuck() => r.net.live.any((l) => l.asks.last == 'waiting') && r.c.sync.ledger.height == r.chain.height;
    expect(await until(stuck), isTrue, reason: 'control: the ask is out');
    final link = r.net.live.firstWhere((l) => l.asks.last == 'waiting'), asked = link.asks.length;
    r.net.answers = Completer<void>();
    final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.asked.isNotEmpty), isTrue, reason: 'control');
    r.chain.add();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(link.asks, hasLength(asked));
    expect(link.open, isTrue);
    r.net.waitingGate!.complete();
    r.net.waitingGate = null;
    expect(await until(() => r.c.sync.ledger.height == r.chain.height), isTrue, reason: 'and then the block is read on it');
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
  });

  test('a link dialled anew during a hand-in goes to the node that has it, and to no other of the list', () async {
    final r = await rig(more: const [QrNodeAddress('other.example', 30604), QrNodeAddress('third.example', 30604)]);
    r.net.answers = Completer<void>();
    final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    expect(await until(() => r.net.node.asked.isNotEmpty), isTrue, reason: 'control');
    final before = r.net.dialled.length;
    r.net.failScan = true;
    r.chain.add();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    r.net.failScan = false;
    expect(await until(() => r.c.sync.ledger.height == r.chain.height), isTrue, reason: 'control');
    final again = r.net.dialled.skip(before).cast<QrNodeAddress>().toList();
    expect(again, isNotEmpty, reason: 'control: the link was dialled anew');
    expect({for (final a in again) a.host}, {'own'});
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
  });

  for (final (what, forge) in <(String, void Function(TwoLinkNet, int))>[
    // The parent the header names, one byte of it.
    ('a header that does not follow on the one before', (net, h) => net.forgeHeaders = (from, all) => [
          for (final (i, x) in all.indexed) from + i == h ? (Uint8List.fromList(x)..[4] ^= 1) : x,
        ]),
    // A credit more than the header says.
    ('a block that is not the one its header names', (net, h) => net.forgeBlocks = (from, all) => [
          for (final b in all)
            b.height == h
                ? QrWalletBlock(h, <String, Object?>{
                    ...(b.served! as Map).cast<String, Object?>(),
                    'credits': [{'amount': testShe, 'commitment': Uint8List(48)}],
                  }, b.reason)
                : b,
        ]),
  ]) {
    test('$what, on the second link: refused, the figures stay, the link is closed', () async {
      final r = await rig();
      r.net.answers = Completer<void>();
      final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
      expect(await until(() => r.net.node.asked.isNotEmpty), isTrue, reason: 'control');
      final l = r.c.sync.ledger, height = l.height, held = testHeld(l), claimable = l.claimable;
      final second = r.net.live.firstWhere((x) => x.asks.last != 'submit');
      forge(r.net, height + 1);
      r.chain.add();
      expect(await until(() => !second.open), isTrue);
      expect(l.height, height);
      expect((testHeld(l), l.claimable), (held, claimable));
      expect(r.c.spendable, isNull, reason: 'the node tells of a block the wallet has not');
      r.net
        ..forgeHeaders = null
        ..forgeBlocks = null;
      expect(await until(() => l.height == r.chain.height && r.c.phase == QrWalletPhase.atTip), isTrue, reason: 'control: the honest block is read');
      r.net.answers!.complete();
      r.net.answers = null;
      await claiming;
    });
  }
}
