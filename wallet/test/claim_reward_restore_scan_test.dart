import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_body_scan.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_vault_reward.dart' hide kPiSheNanos;

/// A claim pays its reward to a one-time output. The wallet that posts it
/// remembers the note, but a wallet restored from its backup or its seed has
/// only the chain to go on: the rescan must find that output from the seed
/// alone, or the reward drops out of Spendable after a restore (R01b e2e run
/// 15, stage 6).
void main() {
  test('a claim reward output is found by a scan that has only the seed', () {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final portal = portalsFromSeed(seed, 1).single;
    final dest = encodeDestAddress(portal['dest20'] as Uint8List);
    final reserve = ShearReserve();
    reserve.applyRemotePortal(dest, {'epochStartMs': 1, 'currentEpoch': 1});
    expect(reserve.deposit(dest: dest, nanos: kPiSheNanos, nowMs: 1), isNull);
    final input = vaultRewardProveInput(
      magic: kBookMagic,
      reserve: reserve,
      dest: dest,
      payout: id.address,
      seed: seed,
    );
    expect(input, isNotNull);
    // R98: the reward is wrapped to the lock payout role's own base.
    expect(input!['admitBase'], admitBaseBytesAt(seed, kAdmitIndexLockPayout));
    final proof = proveVaultLockRewardWire(input);
    final note = Map<String, dynamic>.from(proof['note'] as Map);
    // The output as the claim body posts it and a body scan reads it back.
    final out = attachAdmitPub(<String, dynamic>{
      'kind': 'reward-claim',
      'commit': note['commit'],
      'noteCommit': note['noteCommit'],
      'amtCt': note['amtCt'],
      'dest20': note['dest20'],
      'rangeProof': note['rangeProof'],
      if (note['rEph'] != null) 'rEph': note['rEph'],
      if (note['rCt'] != null) 'rCt': note['rCt'],
      if (note['admitPub'] != null) 'admitPub': note['admitPub'],
    });
    // The claim body as it is mined (shear_reserve.dart _vaultPostBody).
    final tx = <String, dynamic>{
      'kind': 'reward-claim',
      'id': 'claim-${proof['nullifier']}',
      'nullifier': proof['nullifier'],
      'rootEpoch': proof['rootEpoch'],
      'earnEpoch': proof['earnEpoch'],
      'vout': [out],
    };
    final rows = wireScanRows([tx], height: 266, blockHash: Uint8List(32));
    final found = scanSealedVouts({
      'vouts': rows,
      'dest': id.address,
      'dests': [id.address],
      'spendSeed': seed,
    });
    final notes = (found['notes'] as List).cast<Map>();
    expect(notes, hasLength(1), reason: 'the restored scan found the reward');
    expect(notes.single['verifiedNanos'], '${proof['nanos']}');
    // The restored note says which claim it is: its nullifier and period.
    expect(notes.single['claimNullifier'], proof['nullifier']);
    expect(notes.single['claimPeriod'], proof['earnEpoch']);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a restored wallet does not plan a claim for a period whose reward it already holds', () {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final owner = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, 314159265358, kReserveEpochMs);
    const period = 1;
    final proof = proveVaultLockRewardWire({
      'locks': [
        {'amount': 314159265358, 'scalar': owner, 'blind': blind, 'index': 0},
      ],
      'which': 0,
      'rootEpoch': period,
      'earnEpoch': period,
      'bps': ShearReserve().epochBps,
      'remainMs': kReserveEpochMs,
      'span': kReserveEpochMs,
      'payoutSeed': seed,
      'magic': kBookMagic,
      'admitBase': admitBaseBytes(seed),
    });
    final note = Map<String, dynamic>.from(proof['note'] as Map);
    final out = attachAdmitPub(<String, dynamic>{
      'kind': 'reward-claim',
      'commit': note['commit'],
      'noteCommit': note['noteCommit'],
      'amtCt': note['amtCt'],
      'dest20': note['dest20'],
      'rangeProof': note['rangeProof'],
      if (note['rEph'] != null) 'rEph': note['rEph'],
      if (note['rCt'] != null) 'rCt': note['rCt'],
      if (note['admitPub'] != null) 'admitPub': note['admitPub'],
    });
    final rows = wireScanRows([
      <String, dynamic>{
        'kind': 'reward-claim',
        'nullifier': proof['nullifier'],
        'rootEpoch': period,
        'earnEpoch': period,
        'vout': [out],
      },
    ], height: 260, blockHash: Uint8List(32));
    final found = scanSealedVouts({
      'vouts': rows,
      'dest': id.address,
      'dests': [id.address],
      'spendSeed': seed,
    });
    final ledger = ShearLedger();
    // The lock as a restored wallet holds it: the rescan does not bring back
    // the periods the wallet claimed before the restore.
    ledger.rememberNote(<String, dynamic>{
      'kind': 'lock',
      'note': Uint8List.fromList(List<int>.generate(64, (i) => i + 1)),
      'scalar': owner,
      'blind': blind,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 200 - i)),
      'height': 38,
      'unlock': consensusUnlockPeriod(0),
      'amount': 314159265358,
      'epochs': <int>[0],
    });
    for (final n in (found['notes'] as List)) {
      ledger.rememberNote(Map<String, dynamic>.from(n as Map));
    }
    final locks = vaultClaimLocks(ledger);
    expect(locks, hasLength(1));
    expect(locks.single.claimed, contains(period), reason: 'the held reward marks its period claimed');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
