// The chain freezes a period's root AFTER applying the locks of its first
// block (crypto/reserve_vault.js snapshotPeriodRoot runs after this block's
// locks; vault_reward_fs1.test.js asserts a lock in block 240 is in
// epochStartRoots['1']). The wallet must read the same set: a lock mined in
// the period-start block is in that period's frozen set and claims from that
// period, or every claim for the period fails with a root mismatch (VS P1-1
// on R01b). A claim's one-time payout is keyed by its nullifier, so two
// periods never share a payout (PA P2-1), and a reward is never wrapped to a
// key the owner does not hold (WH F1).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart' show pointBytes, pointFrom;
import 'package:shear_wallet/shear_vault_reward.dart';

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('a lock mined in a period-start block is in that period\'s frozen set and claims from it', () {
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final owner = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, 314159265358, kReserveEpochMs);
    final leaf = Uint8List.fromList(List<int>.generate(64, (i) => (i * 7 + 3) & 0xff));
    final other = Uint8List.fromList(List<int>.generate(64, (i) => (i * 11 + 5) & 0xff));
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    // Block 240 is the first block of period 1. The chain includes its locks
    // in period 1's root; another wallet's lock sits in block 38.
    ledger.rememberNodeChain(bodies: [
      {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(other)}]},
      {'height': kVaultPeriodBlocks, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
    ]);
    ledger.rememberNote(<String, dynamic>{
      'kind': 'lock',
      'note': leaf,
      'scalar': owner,
      'blind': blind,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 200 - i)),
      'height': kVaultPeriodBlocks,
      'unlock': consensusUnlockPeriod(0),
      'amount': 314159265358,
      'epochs': <int>[0],
    });
    ledger.noteLiveHeight(kVaultPeriodBlocks + 40);
    ledger.settleTo(kVaultPeriodBlocks + 40);
    final plan = vaultClaimPlan(ledger, seed: seed, dest: dest);
    expect(plan, isNotNull, reason: 'the lock in block 240 claims period 1');
    expect(plan!.period, 1, reason: 'the first claimable period is the one whose root holds the leaf');
    final input = vaultClaimProveInput(ledger, plan, seed: seed, bps: ShearReserve().epochBps, magic: ledger.bookMagic);
    final leaves = (input['leaves'] as List).cast<Uint8List>();
    expect(leaves.length, 2, reason: 'the frozen set holds the block-38 and the block-240 leaves');
    expect(input['which'], 1);
    // A lock mined one block later belongs to the next period.
    final later = ShearLedger()..bindIdentity(id);
    later.rememberNodeChain(bodies: [
      {'height': kVaultPeriodBlocks + 1, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
    ]);
    later.rememberNote(<String, dynamic>{
      'kind': 'lock',
      'note': leaf,
      'scalar': owner,
      'blind': blind,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 100 + i)),
      'height': kVaultPeriodBlocks + 1,
      'unlock': consensusUnlockPeriod(0),
      'amount': 314159265358,
      'epochs': <int>[0],
    });
    later.noteLiveHeight(3 * kVaultPeriodBlocks);
    later.settleTo(3 * kVaultPeriodBlocks);
    expect(vaultClaimPlan(later, seed: seed, dest: dest)!.period, 2);
  });


  test('the frozen set for a period is every leaf up to and including its first block, and none after', () {
    final a = Uint8List.fromList(List<int>.generate(64, (i) => (i * 3 + 1) & 0xff));
    final b = Uint8List.fromList(List<int>.generate(64, (i) => (i * 5 + 2) & 0xff));
    final c = Uint8List.fromList(List<int>.generate(64, (i) => (i * 7 + 4) & 0xff));
    final ledger = ShearLedger()..bindIdentity(createIdentity());
    ledger.rememberNodeChain(bodies: [
      {'height': kVaultPeriodBlocks - 1, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(a)}]},
      {'height': kVaultPeriodBlocks, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(b)}]},
      {'height': kVaultPeriodBlocks + 1, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(c)}]},
    ]);
    final set1 = ledger.vaultLeavesBefore(kVaultPeriodBlocks + 1).map(_hex).toList();
    expect(set1, [_hex(a), _hex(b)], reason: 'block 240 is in period 1\'s root, block 241 is not');
    final set2 = ledger.vaultLeavesBefore(2 * kVaultPeriodBlocks + 1).map(_hex).toList();
    expect(set2, [_hex(a), _hex(b), _hex(c)]);
  });
  test('VS-R3-4: the planner proves against the period-start set: a leaf one block later is not in it', () {
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final owner = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, 314159265358, kReserveEpochMs);
    final leaf = Uint8List.fromList(List<int>.generate(64, (i) => (i * 7 + 3) & 0xff));
    final late = Uint8List.fromList(List<int>.generate(64, (i) => (i * 13 + 9) & 0xff));
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNodeChain(bodies: [
      {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
      {'height': kVaultPeriodBlocks + 1, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(late)}]},
    ]);
    ledger.rememberNote(<String, dynamic>{
      'kind': 'lock', 'note': leaf, 'scalar': owner, 'blind': blind,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 210 - i)), 'height': 38,
      'unlock': consensusUnlockPeriod(0), 'amount': 314159265358, 'epochs': <int>[0],
    });
    ledger.noteLiveHeight(kVaultPeriodBlocks + 40);
    ledger.settleTo(kVaultPeriodBlocks + 40);
    final plan = vaultClaimPlan(ledger, seed: seed, dest: dest)!;
    expect(plan.period, 1);
    final input = vaultClaimProveInput(ledger, plan, seed: seed, bps: ShearReserve().epochBps, magic: ledger.bookMagic);
    final leaves = (input['leaves'] as List).cast<Uint8List>().map(_hex).toList();
    expect(leaves, [_hex(leaf)], reason: 'the block-241 leaf is not in period 1\'s frozen root');
  });

  test('two periods never share a claim payout: the one-time dest is keyed by the nullifier', () {
    final seed = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
    final owner = vaultLockOwnerBytes(seed, 0);
    final n1 = vaultClaimNullifier(owner, 1);
    final n2 = vaultClaimNullifier(owner, 2);
    expect(_hex(n1), isNot(_hex(n2)));
    final d1 = claimPayoutDest20(seed, n1);
    final d2 = claimPayoutDest20(seed, n2);
    expect(d1.length, 20);
    expect(_hex(d1), isNot(_hex(d2)), reason: 'dropping the nullifier from the key would link every claim of one wallet');
    expect(_hex(claimPayoutDest20(seed, n1)), _hex(d1), reason: 'the same seed and nullifier find the output again');
    final otherSeed = Uint8List.fromList(List<int>.generate(32, (i) => 99 - i));
    expect(_hex(claimPayoutDest20(otherSeed, n1)), isNot(_hex(d1)));
  });

  test('a claim paid to a seed-found output is never wrapped to a key the owner does not hold', () {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final owner = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, 314159265358, kReserveEpochMs);
    Map<String, dynamic> input({Uint8List? admitBase, bool withBase = true}) => {
          'locks': [
            {'amount': 314159265358, 'scalar': owner, 'blind': blind, 'index': 0},
          ],
          'which': 0,
          'rootEpoch': 1,
          'earnEpoch': 1,
          'bps': ShearReserve().epochBps,
          'remainMs': kReserveEpochMs,
          'span': kReserveEpochMs,
          'payoutSeed': seed,
          'magic': kBookMagic,
          if (withBase) 'admitBase': admitBase ?? admitBaseBytes(seed),
        };
    final note = Map<String, dynamic>.from(proveVaultLockRewardWire(input())['note'] as Map);
    // R98: the claiming wallet builds the reward, so its key is not the
    // public delta from the base it is wrapped to.
    final base = pointFrom(admitBaseBytes(seed));
    expect(_hex(note['admitPub'] as Uint8List), isNot(_hex(pointBytes(admitPubFromBase(base, note)))));
    expect(ownAdmitScalar(seed, note), isNotNull, reason: 'the owner derives the x of its reward');
    // No base, or a malformed one: refuse, never a random wrap key (a burned reward).
    expect(() => proveVaultLockRewardWire(input(withBase: false)), throwsA(predicate((e) => '$e'.contains('unsigned'))));
    expect(() => proveVaultLockRewardWire(input(admitBase: Uint8List(31))), throwsA(predicate((e) => '$e'.contains('unsigned'))));
  });
}
