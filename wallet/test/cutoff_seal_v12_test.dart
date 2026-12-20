import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart' show kPiSheNanos;
import 'package:shear_wallet/shear_vault_reward.dart' show lockUnlockPeriod, vaultEpochBlocksFor, voteProposalId;
import 'package:shear_wallet/shear_withdraw.dart' show vaultLeafEpochOf, vaultLeafNote;

import 'support/spend_chain.dart';

Uint8List _seedOf(String seedHex) {
  final seed = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    seed[i] = int.parse(seedHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return seed;
}

Uint8List _noteOf(Map<String, dynamic> built) {
  final hex = built['vaultLockNote'] as String;
  final note = Uint8List(64);
  for (var i = 0; i < 64; i++) {
    note[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return note;
}

Map<String, dynamic> _lockAt(int height, {int? unlockAtMs, int? genesisMs}) {
  final id = createIdentity();
  final payer = createIdentity();
  return sealSignReserveWire(<String, dynamic>{
    'to': id.address,
    'from': payer.address,
    'kind': 'lock',
    'nanos': kPiSheNanos,
    'spendSeed': _seedOf(id.seedHex),
    'lockIndex': 0,
    'lockEpoch': 0,
    'lockHeight': height,
    if (unlockAtMs != null) 'unlockAtMs': unlockAtMs,
    if (genesisMs != null) 'genesisMs': genesisMs,
    'magic': kMagicMainnet,
    'genesis': kTestSpendGenesis,
    'vouts': <Map<String, dynamic>>[
      {'address': id.address, 'nanos': kPiSheNanos, 'kind': 'lock'},
    ],
  });
}

typedef LockStamp = ({int epoch, int end});

Map _lockVout(Map<String, dynamic> built) =>
    (built['vouts'] as List).cast<Map>().firstWhere((o) => (o['kind'] ?? '').toString() == 'lock');

void main() {
  test('a mainnet lock sealed on day 122 carries the next epoch\'s unlock', () {
    const open = 122 * 960;
    final late = _lockAt(open);
    final early = _lockAt(open - 1);
    // C-820 item 2: a cutoff lock is a lock of the next epoch. The old
    // arrival-period unlock (13) is gone: no withdraw search found it.
    final lateUnlock = lockUnlockPeriod(open, kMagicMainnet);
    final earlyUnlock = lockUnlockPeriod(open - 1, kMagicMainnet);
    expect(lateUnlock, 32);
    expect(earlyUnlock, 16);
    expect(late['lockUnlock'], lateUnlock);
    expect(early['lockUnlock'], earlyUnlock);

    final lateNote = _noteOf(late);
    final earlyNote = _noteOf(early);
    expect(
      lateNote,
      vaultLeafNote(
        amount: kPiSheNanos,
        scalar: late['lockScalar'] as List<int>,
        blind: late['lockBlind'] as List<int>,
        unlock: lateUnlock,
      ),
    );
    expect(
      lateNote,
      isNot(vaultLeafNote(
        amount: kPiSheNanos,
        scalar: late['lockScalar'] as List<int>,
        blind: late['lockBlind'] as List<int>,
        unlock: earlyUnlock,
      )),
    );
    expect(
      earlyNote,
      vaultLeafNote(
        amount: kPiSheNanos,
        scalar: early['lockScalar'] as List<int>,
        blind: early['lockBlind'] as List<int>,
        unlock: earlyUnlock,
      ),
    );
    // The withdraw leaf search finds the sealed cutoff leaf at epoch 1.
    expect(
      vaultLeafEpochOf(
        leaf: lateNote,
        amount: kPiSheNanos,
        scalar: late['lockScalar'] as List<int>,
        blind: late['lockBlind'] as List<int>,
        epochEnd: 1024,
      ),
      1,
    );
  });

  test('a cutoff lock stamps the end of the next epoch, a lock before it the end of its own', () {
    const open = 122 * 960;
    const genesisMs = 1700000000000;
    final spanMs = vaultEpochBlocksFor(kMagicMainnet) * 90000;
    // The stamp is on the genesis grid (lockUnlockOf), whatever end the caller names.
    LockStamp stamp(int height) {
      final out = _lockVout(_lockAt(height, unlockAtMs: 1, genesisMs: genesisMs));
      return (epoch: out['lockEpoch'] as int, end: out['unlockAtMs'] as int);
    }

    expect(stamp(open - 1), (epoch: 0, end: genesisMs + spanMs));
    expect(stamp(open), (epoch: 0, end: genesisMs + 2 * spanMs), reason: 'the signed epoch is the block\'s');
    expect(stamp(144000), (epoch: 1, end: genesisMs + 2 * spanMs));
  });

  test('a mint-rate proposal is not a vote', () {
    expect(voteProposalId(0, 'rr'), isNull);
    expect(voteProposalId(0, 'hb'), isNotNull);
  });
}
