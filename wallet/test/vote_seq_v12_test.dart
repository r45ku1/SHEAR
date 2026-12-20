import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('a later vote uses the next sequence and the first vote stays 1', () {
    const dest = 'ssa1seq';
    final fresh = ShearReserve();
    expect(fresh.portal(dest).nextVoteSeq(0, epoch: fresh.currentEpoch), 1);

    final reserve = ShearReserve();
    final portal = reserve.portal(dest);
    portal.vote = 'hold';
    portal.voteEpoch = reserve.currentEpoch;
    expect(
      portal.nextVoteSeq(0, epoch: reserve.currentEpoch),
      2,
      reason: 'a posted vote is sequence 1, so the revision is 2',
    );
    portal.rememberVoteSeq(0, 2);
    expect(portal.nextVoteSeq(0, epoch: reserve.currentEpoch), 3);
    expect(portal.nextVoteSeq(1, epoch: reserve.currentEpoch), 2);
    portal.rememberVoteSeq(0, 8);
    expect(portal.nextVoteSeq(0, epoch: reserve.currentEpoch), isNull);
    expect(portal.voteRevisionOpen(reserve.currentEpoch), isFalse);

    final capped = ShearReserve();
    final one = capped.portal(dest);
    one.vote = 'hold';
    one.voteEpoch = capped.currentEpoch;
    one.rememberVoteSeq(0, 8);
    expect(one.nextVoteSeq(0, epoch: capped.currentEpoch), isNull);
    expect(one.voteRevisionOpen(capped.currentEpoch), isFalse);

    final raw = portal.voteSeqExport();
    final restored = ShearReserve().portal(dest);
    restored.vote = 'hold';
    restored.voteEpoch = reserve.currentEpoch;
    restored.readVoteSeq(raw);
    expect(restored.nextVoteSeq(0, epoch: reserve.currentEpoch), isNull);
    restored.clearVoteSeq();
    expect(restored.nextVoteSeq(0, epoch: reserve.currentEpoch), 2);
  });
}
