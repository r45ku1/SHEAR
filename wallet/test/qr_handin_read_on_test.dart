// Level with the tip while a claim or a payment is handed in (step 6 of 11.3.3). The node checks the proof first and
// may take a minute to answer; all that time the wallet read no block. It now reads on over the link that asks the
// same node what waits for a block, which is open beside the other as long as the wallet is at the tip, and looks
// at once when the answer is here.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart' show QrWaitingAnswer, QrWaitingSource;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_test_chain.dart';

/// One link to the node: what is asked on it, and that nothing is asked on it before the answer to the ask before.
class _Link implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  _Link(this.net);
  final _Net net;
  final List<String> asks = [];
  bool open = true, _asked = false;

  Future<T> _ask<T>(String what, Future<T> Function() answer) async {
    if (!open) throw QrError('qr_wallet_closed');
    expect(_asked, isFalse, reason: '$what asked while an answer is out on this link');
    _asked = true;
    asks.add(what);
    try {
      return await answer();
    } finally {
      _asked = false;
    }
  }

  @override
  Future<QrWalletStatus> hello() => _ask('hello', net.node.hello);
  @override
  Future<List<Uint8List>> headers(int from) => _ask('headers $from', () => net.node.headers(from));
  @override
  Future<List<QrWalletBlock>> scan(int from) => _ask('scan $from', () async {
        if (net.failScan) throw QrError('qr_wallet_closed');
        return net.node.scan(from);
      });
  @override
  Future<QrWaitingAnswer> waiting() => _ask('waiting', () async => QrWaitingAnswer(net.node.tip, const []));
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => _ask('submit', () async {
        final said = await net.node.submit(item);
        await net.answers?.future;
        return said;
      });
  @override
  void close([String reason = 'done']) => open = false;
}

class _Net {
  _Net(this.node);
  final TestNode node;
  final List<_Link> links = [];

  /// The answer to a hand-in waits for it.
  Completer<void>? answers;
  bool failScan = false;
  List<_Link> get live => links.where((l) => l.open).toList();
}

typedef _Rig = ({TestChain chain, _Net net, QrWalletController c, QrWalletKeys keys});

void main() {
  setUpAll(() => expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull, reason: 'these cases do not skip without the wallet native library'));

  const look = Duration(milliseconds: 100);

  // A wallet with 60 shares to claim, at the tip and following by itself.
  Future<_Rig> rig({List<QrLedgerSnapshot>? at}) async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x73);
    final file = testShares(keys, 60, 0x64);
    final chain = TestChain([testLedger(keys)..importMinedShares(file.text)], testRegtest.genesis);
    chain.empty(9);
    chain.add(credits: [
      for (final cm in file.cms) {'amount': testShe, 'commitment': cm},
    ]);
    while (chain.height < 27) {
      chain.add();
      at?.add(chain.maker.snapshot());
    }
    final sync = testSync(keys)..ledger.importMinedShares(file.text);
    final net = _Net(TestNode(chain));
    final c = QrWalletController(
      sync: sync,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => (net.links..add(_Link(net))).last,
      save: (_) async {},
      voteBook: testBook,
      voteProve: testProve,
    );
    addTearDown(c.dispose);
    await c.round();
    await c.round();
    c.start(every: look);
    expect(c.phase, QrWalletPhase.atTip);
    expect(net.live, hasLength(2), reason: 'control: the wallet at the tip has two links to its node');
    return (chain: chain, net: net, c: c, keys: keys);
  }

  Future<void> until(bool Function() done, String what, {Duration most = const Duration(seconds: 5)}) async {
    final clock = Stopwatch()..start();
    while (!done() && clock.elapsed < most) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: '$what within $most');
  }

  // What the wallet holds is what one that reads the whole chain at once holds.
  Future<void> asFresh(_Rig r) async {
    final file = testShares(r.keys, 60, 0x64);
    final sync = testSync(r.keys)..ledger.importMinedShares(file.text);
    final fresh = testController(sync, TestNode(r.chain));
    await fresh.round();
    final a = r.c.sync.ledger, b = sync.ledger;
    expect(a.height, r.chain.height);
    expect(a.height, b.height);
    expect(a.tree.root(), b.tree.root());
    expect(a.claimTree.root(), b.claimTree.root());
    expect(testHeld(a), testHeld(b));
    expect(a.claimable, b.claimable);
    expect([for (final n in a.notes) (n.position, n.spentAt, n.value)], [for (final n in b.notes) (n.position, n.spentAt, n.value)]);
    for (final n in a.notes.where((n) => n.spentAt == null)) {
      expect(a.tree.path(n.position), b.tree.path(n.position));
    }
    fresh.dispose();
  }

  Future<Object?> outcome(Future<Object?> f) => f.then<Object?>((_) => null, onError: (Object e) => e is QrError ? e.reason : e);

  test('new blocks are read while the node takes its time over a claim, on the links the wallet had, with the asks it had', () async {
    final r = await rig();
    final links = r.net.links.toList();
    r.net.answers = Completer<void>();
    final claiming = r.c.claim(fee: testLevy, book: testBook, prove: testProve);
    await until(() => r.net.node.handed.isNotEmpty, 'handed in');
    final before = {for (final l in links) l: l.asks.length};
    for (var i = 0; i < 3; i++) {
      r.chain.add();
      await until(() => r.c.sync.ledger.height == r.chain.height, 'block ${r.chain.height}, the answer still out', most: const Duration(seconds: 2));
      expect(r.c.phase, QrWalletPhase.atTip);
    }
    expect(r.net.links, links, reason: 'no further link');
    expect(r.net.live, hasLength(2));
    final asked = {for (final l in links) for (final a in l.asks.skip(before[l]!)) a};
    expect(asked, {'hello', 'headers 17', 'scan 17'}, reason: 'the asks of every follow, of the same ranges');
    r.net.answers!.complete();
    await claiming;
    expect(r.c.handedTxs.single.state, isNot(QrHandedState.building));
    r.net.answers = null;
    r.net.node.mine();
    await until(() => r.c.sync.ledger.height == r.chain.height, 'the block with the claim');
    await asFresh(r);
  });

  test('the block that holds the claim is read before the node has answered: it counts once, and nothing is held for it', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final claiming = r.c.claim(fee: testLevy, book: testBook, prove: testProve);
    await until(() => r.net.node.handed.isNotEmpty, 'handed in');
    r.net.node.mine();
    await until(() => r.c.sync.ledger.height == r.chain.height, 'the block with the claim');
    expect(testHeld(r.c.sync.ledger), testShe * BigInt.from(26) - testLevy);
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
    expect(r.c.claimNext, hasLength(26), reason: 'the next ones');
    expect(r.c.claimableLeft, testShe * BigInt.from(34));
    await asFresh(r);
    expect(await r.c.claimAll(fee: testLevy, book: testBook, prove: testProve), hasLength(2));
    r.net.node.mine();
    await until(() => r.c.claimable == BigInt.zero, 'all claimed');
    await asFresh(r);
  });

  for (final (name, answer) in [
    ('takes it', const QrSubmitAnswer(true, null)),
    ('refuses it', const QrSubmitAnswer(false, 'anchor_unknown')),
  ]) {
    test('the chain moves to another branch while the node looks at a claim, and then it $name', () async {
      final at = <QrLedgerSnapshot>[];
      final r = await rig(at: at);
      r.net.node.answer = answer;
      r.net.answers = Completer<void>();
      final claiming = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
      await until(() => r.net.node.asked.isNotEmpty, 'handed in');
      // Blocks 26 and 27 are other ones, and there are two more.
      r.chain.maker.restore(at[25 - 11]);
      r.chain.blocks.length = 25;
      while (r.chain.height < 29) {
        r.chain.add(stepMs: 91000);
      }
      await until(() => r.c.sync.ledger.height == 29 && r.c.phase == QrWalletPhase.atTip, 'the other branch');
      await asFresh(r);
      r.net.answers!.complete();
      r.net.answers = null;
      expect(await claiming, answer.ok ? isNull : isNotNull);
      r.chain.add();
      await until(() => r.c.sync.ledger.height == 30, 'the next block');
      await asFresh(r);
      expect(r.c.claimable, testShe * BigInt.from(60));
    });
  }

  test('the read beside a hand-in breaks off: the hand-in goes on, no node is left for it, and the next look mends it', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final claiming = r.c.claim(fee: testLevy, book: testBook, prove: testProve);
    await until(() => r.net.node.handed.isNotEmpty, 'handed in');
    final before = r.c.sync.ledger.height;
    r.net.failScan = true;
    r.chain.add();
    await Future<void>.delayed(look * 4);
    expect(r.c.sync.ledger.height, before);
    expect(r.c.spendable, isNull, reason: 'a tip is known that was not read');
    r.net.failScan = false;
    await until(() => r.c.sync.ledger.height == r.chain.height && r.c.phase == QrWalletPhase.atTip, 'the tip, the answer still out');
    expect(r.net.live, hasLength(2), reason: 'the link that broke is closed, and one is dialled in its place');
    r.net.answers!.complete();
    r.net.answers = null;
    await claiming;
    await until(() => r.c.sync.ledger.height == r.chain.height && r.c.phase == QrWalletPhase.atTip, 'the tip');
    expect(r.c.lastFault, isNull);
    await asFresh(r);
  });

  test('a node that lists nothing that waits has one link: the wallet looks as soon as the answer is here', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x74);
    final chain = testChainWith(keys, [testShe * BigInt.from(3)]);
    final node = _SlowNode(chain);
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await c.round();
    const wide = Duration(seconds: 2);
    c.start(every: wide);
    final gate = node.gate = Completer<void>();
    final sending = c.send(to: qrMainPayCode(keys, addressIndex: 0), amount: testShe, fee: testLevy, book: testBook, prove: testProve);
    await until(() => node.asked.isNotEmpty, 'handed in');
    await Future<void>.delayed(wide + const Duration(milliseconds: 300)); // a look came by and could not read
    chain.add();
    gate.complete();
    await sending;
    await until(() => c.sync.ledger.height == chain.height, 'the block, long before the next look', most: const Duration(seconds: 1));
  });

  test('closed, or back at the front, in the middle of such a read: it ends, and nothing is read twice at once', () async {
    final r = await rig();
    r.net.answers = Completer<void>();
    final claiming = r.c.claim(fee: testLevy, book: testBook, prove: testProve);
    await until(() => r.net.node.handed.isNotEmpty, 'handed in');
    final gate = Completer<void>();
    r.net.node.scanGate = gate.future;
    r.chain.add();
    await until(() => r.net.live.any((l) => l.asks.last.startsWith('scan')), 'the read is out');
    final back = r.c.resume();
    r.net.answers!.complete();
    r.net.answers = null;
    gate.complete();
    r.net.node.scanGate = null;
    await claiming;
    await back;
    await until(() => r.c.sync.ledger.height == r.chain.height && r.c.phase == QrWalletPhase.atTip, 'the tip');
    await asFresh(r);
    r.net.answers = Completer<void>();
    final again = outcome(r.c.claim(fee: testLevy, book: testBook, prove: testProve));
    await until(() => r.net.node.asked.length == 2, 'handed in');
    r.c.stop();
    r.net.answers!.complete();
    await again;
  });
}

class _SlowNode extends TestNode {
  _SlowNode(super.chain);
  Completer<void>? gate;
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    final said = await super.submit(item);
    await gate?.future;
    return said;
  }
}
