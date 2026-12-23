// Round 9 of the review lanes (22 Dec 2026), the cases that need what round 9 adds: how far the work of
// a node's headers is known to be good (QrSyncResult.worked), and the clock a known tip ends by. The
// behaviour cases are in qr_coin_control_r9_test.dart.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

import 'support/qr_test_chain.dart';

/// A stand-in node whose link drops when the blocks from [dropAt] on are read.
class _DropNode extends TestNode {
  _DropNode(super.chain);
  int? dropAt;

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (from == dropAt) throw const SocketException('reset');
    return super.scan(from);
  }
}

/// The draw of the sample as the test names it: 0 has a header hashed, anything else leaves it out.
class _Draws implements Random {
  _Draws(this.next);
  final int Function() next;
  @override
  int nextInt(int max) => next();
  @override
  bool nextBool() => false;
  @override
  double nextDouble() => 0;
}

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  QrWalletKeys keysOf(int seed) => QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
  TestChain copyOf(TestChain chain) => TestChain(chain.ledgers, chain.genesis)..blocks.addAll(chain.blocks);

  // A wallet that hashes the work of headers, and finds each good.
  QrWalletSync hashing(QrWalletKeys keys) =>
      QrWalletSync(ledger: testLedger(keys), genesis: testRegtest.genesis, hash: (_) => Uint8List(32)..[31] = 1, nowMs: () => testNow);

  // Fails when the headers of a node that is not the user's own count without a hash, as those of the
  // user's own do (QrWalletSync, `work.trustsNode`).
  test('CA-R9-F2: a public node\'s headers whose work was never hashed are no known tip', () async {
    final keys = keysOf(0x10);
    final chain = testChainWith(keys, [testShe])..empty(28);
    // Its hash gives nothing: a header looked at would be refused.
    final sync = testSync(keys);
    expect((await sync.follow(TestNode(chain), work: QrWorkPolicy.trustedNode())).height, 28, reason: 'control');
    chain.empty(44);
    final r = await sync.follow(_DropNode(chain)..dropAt = 33, work: QrWorkPolicy.sample(tipHeight: 100000, random: _Draws(() => 1)));
    expect(r.reason, 'sync_node', reason: 'control: the headers to block 44 passed, none hashed');
    expect(r.worked, 0);
  });

  test('CA-R9-F2: of headers hashed in part, the known tip is the highest one hashed, not the last one served', () async {
    final keys = keysOf(0x12);
    final chain = testChainWith(keys, [testShe])..empty(28);
    final sync = hashing(keys);
    expect((await sync.follow(TestNode(chain), work: QrWorkPolicy.trustedNode())).height, 28, reason: 'control');
    chain.empty(44);
    // The draw takes each header it is asked for up to block 30, and none after.
    var draws = 0;
    final r = await sync.follow(_DropNode(chain)..dropAt = 33, work: QrWorkPolicy.sample(tipHeight: 100000, random: _Draws(() => draws++ < 2 ? 0 : 1)));
    expect(r.reason, 'sync_node', reason: 'control');
    expect(r.worked, 30);
  });

  test('CA-R9-F1: a known tip that no node serves again ends after ten minutes, and one served again does not', () async {
    final keys = keysOf(0x14);
    final chain = testChainWith(keys, [testShe])..empty(28);
    final chainB = copyOf(chain), chainC = copyOf(chain);
    final a = _DropNode(chain), b = _DropNode(chainB), last = _DropNode(chainC);
    final at = {
      const QrNodeAddress('node-a.example', 30604): a,
      const QrNodeAddress('node-b.example', 30604): b,
      const QrNodeAddress('node-c.example', 30604): last,
    };
    var now = Duration.zero;
    final c = QrWalletController(sync: hashing(keys), nodes: () => at.keys.toList(), connect: (to) async => at[to]!, save: (_) async {}, clock: () => now);
    addTearDown(c.dispose);
    await c.round();
    expect(c.node?.host, 'node-a.example', reason: 'control');
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    chain.empty(40);
    chainB.blocks.addAll(chain.blocks.sublist(28, 36));
    chainC.blocks.addAll(chain.blocks.sublist(28, 36));
    a.dropAt = 33;
    Future<void> at36(Duration when, QrWalletPhase phase, String host) async {
      now = when;
      await c.round();
      expect(c.sync.ledger.height, 36, reason: 'control: $when');
      expect(c.node?.host, host, reason: 'control: $when');
      expect(c.phase, phase, reason: '$when');
      expect(c.spendable, phase == QrWalletPhase.atTip ? testShe : isNull);
    }

    await at36(Duration.zero, QrWalletPhase.syncing, 'node-b.example');
    // The second node serves the headers to block 40 as well, and drops its link.
    chainB.blocks.addAll(chain.blocks.sublist(36, 40));
    b.dropAt = 33;
    await at36(const Duration(minutes: 9), QrWalletPhase.syncing, 'node-c.example');
    await at36(const Duration(minutes: 18, seconds: 59), QrWalletPhase.syncing, 'node-c.example');
    await at36(const Duration(minutes: 19), QrWalletPhase.atTip, 'node-c.example');
  });

  test('CA-R9-F1: the tip the user\'s own node served stands when its link drops and a public node, that is behind it, is followed to its end', () async {
    final keys = keysOf(0x16);
    final chain = testChainWith(keys, [testShe])..empty(28);
    final behind = copyOf(chain);
    final mine = _DropNode(chain), public = _DropNode(behind);
    const own = QrNodeAddress('own', 30604, ownMachine: true), other = QrNodeAddress('node-b.example', 30604);
    var now = Duration.zero;
    final c = QrWalletController(sync: hashing(keys), nodes: () => const [own, other], connect: (to) async => to == own ? mine : public, save: (_) async {}, clock: () => now);
    addTearDown(c.dispose);
    await c.round();
    expect(c.node, own, reason: 'control');
    expect(c.phase, QrWalletPhase.atTip, reason: 'control');
    chain.empty(40);
    behind.blocks.addAll(chain.blocks.sublist(28, 36));
    mine.dropAt = 33;
    await c.round();
    expect(c.node, other, reason: 'control');
    expect(c.sync.ledger.height, 36, reason: 'control: the public node was followed to its tip');
    expect(c.phase, QrWalletPhase.syncing);
    expect(c.spendable, isNull);
    now = const Duration(minutes: 10);
    await c.round();
    expect(c.sync.ledger.height, 36, reason: 'control');
    expect(c.phase, QrWalletPhase.atTip, reason: 'no node has served it for ten minutes');
    expect(c.spendable, testShe);
  });
}
