// LAG-6 side-by-side follow-up: the scan input of every block with outputs
// carries the lock-change scan end (lockChangeIndexEnd). It derived the lock
// portal id of every index from 0 past the floor (64 derivations, about
// 83 ms on the pool) at every block, though a derived id counts only when it
// is one of the chain's portal ids, and the derivation is a pure function of
// (seed, index). The end is the same; the work is not done again.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_pack.dart' show reservePortalIdFromSeed;

Uint8List _seed(int b) => Uint8List.fromList(List<int>.generate(32, (i) => (b * 31 + i * 7) & 0xff));

void main() {
  test('a wallet with no chain portal id derives no lock portal id to find its lock scan end', () {
    final before = debugLockScanDerivations;
    final end = lockChangeIndexEnd(spendSeed: _seed(1));
    expect(end, kLockIndexFloor, reason: 'no hit: the floor');
    expect(debugLockScanDerivations - before, 0, reason: 'no id can be a hit, so none is derived');
  });

  test('a lock portal id is derived once per seed and index; the end is the one the walk finds', () {
    final a = _seed(2), b = _seed(3);
    final idA60 = reservePortalIdFromSeed('', a, 60)!;
    final idA3 = reservePortalIdFromSeed('', a, 3)!;
    final known = {idA60, idA3};
    final first = debugLockScanDerivations;
    expect(lockChangeIndexEnd(spendSeed: a, portalIds: known), 60 + kLockIndexGap);
    final once = debugLockScanDerivations - first;
    expect(once, greaterThan(0));
    final second = debugLockScanDerivations;
    expect(lockChangeIndexEnd(spendSeed: a, portalIds: known), 60 + kLockIndexGap);
    expect(debugLockScanDerivations - second, 0, reason: 'the second walk derives nothing again');
    // Another seed: A's ids are not B's.
    expect(lockChangeIndexEnd(spendSeed: b, portalIds: known), kLockIndexFloor);
    // A note index past the floor still extends the walk.
    expect(lockChangeIndexEnd(spendSeed: b, portalIds: known, noteIndices: const [90]), 90 + kLockIndexGap);
    // A's id at 3 only: the floor holds.
    expect(lockChangeIndexEnd(spendSeed: a, portalIds: {idA3}), kLockIndexFloor);
  });
}
