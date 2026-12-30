// The nodes of the claim tree the wallet keeps for its claims, when it goes back to a whole state: after a change of
// branch that failed. They are kept as far as both have the same credits, and not made again in one go: with 200,000
// credits that held the screen for 0.4 seconds. Of another branch none may stay.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_tree.dart' show QrTreeRuns;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

import 'support/qr_test_chain.dart';

Uint8List _cm(int n) => Uint8List(48)..buffer.asByteData().setUint32(0, n + 1);

void main() {
  final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x77);

  // A block with `count` credits, all of another miner.
  void credit(TestChain chain, int from, int count) => chain.add(credits: [
        for (var i = 0; i < count; i++) {'amount': testShe, 'commitment': _cm(from + i)},
      ]);

  Map<int, List<Uint8List>> paths(QrWalletLedger l) => l.claimAnchorPaths([for (var p = 0; p < l.claimTree.size; p += 37) p])!.paths;

  test('back from a branch: the nodes up to the shared block stay, the paths are those of a ledger that never left', () {
    final l = testLedger(keys);
    final chain = TestChain([l], testRegtest.genesis, quiet: true)..empty(9);
    credit(chain, 0, 1000);
    final shared = l.snapshot(light: true);
    credit(chain, 1000, 700);
    final whole = l.snapshot(), was = paths(l);
    expect(l.debugClaimRuns.size, 1700 ~/ QrTreeRuns.leaves * QrTreeRuns.leaves, reason: 'control');
    // The other branch: other credits from the fork on.
    l.restore(shared);
    chain.blocks.removeLast();
    credit(chain, 500000, 900);
    expect(l.debugClaimRuns.size, greaterThan(1000), reason: 'control: nodes of the other branch');
    // It failed.
    l.restore(whole);
    expect(l.debugClaimRuns.size, 1000 ~/ QrTreeRuns.leaves * QrTreeRuns.leaves);
    expect(paths(l), was);
  });

  test('to a state with none of its credits: nothing stays', () {
    final l = testLedger(keys);
    final empty = l.snapshot();
    final chain = TestChain([l], testRegtest.genesis, quiet: true)..empty(9);
    credit(chain, 0, 300);
    expect(l.debugClaimRuns.size, greaterThan(0), reason: 'control');
    l.restore(empty);
    expect(l.debugClaimRuns.size, 0);
  });

  test('200,000 credits: going back and taking the nodes up again stays well under a tenth of a second', () {
    final l = testLedger(keys);
    final chain = TestChain([l], testRegtest.genesis, quiet: true)..empty(9);
    for (var i = 0; i < 100; i++) {
      credit(chain, i * 2000, 2000);
    }
    final whole = l.snapshot();
    final times = [
      for (var i = 0; i < 5; i++)
        (Stopwatch()
              ..start()
              ..run(() {
                l.restore(whole);
                l.keepClaimRuns();
              }))
            .elapsedMilliseconds,
    ]..sort();
    expect(l.debugClaimRuns.size, 200000);
    expect(times[2], lessThan(60), reason: '$times ms');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

extension on Stopwatch {
  void run(void Function() work) {
    work();
    stop();
  }
}
