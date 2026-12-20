// Y10 (round-12 fixer finding): a mined withdraw retires its leaf from the
// vault set. The chain freezes period P's root from the live leaves at block
// P*240: every lock up to that block, less every leaf retired in a block
// below it (crypto/reserve_vault.js: retireVaultLeaf marks the leaf,
// rebuildVaultLockRoot keeps only liveVaultNotes, and snapshotPeriodRoot runs
// before the block's own retire flush). A claim proves its leaf against the
// wallet's copy of that set (vaultLeavesBefore), so a retired leaf left in
// it names another root and every claim after any withdraw is refused.
// The retired leaf is public: bytes len-96..len-32 of each retire proof
// (crypto/vault_reward_fs1.js openLeafRetire).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart' show kVaultPeriodBlocks;

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Uint8List _leaf(int tag) => Uint8List.fromList(List<int>.generate(64, (i) => (tag * 31 + i * 7) & 0xff));

/// A retire proof of one row for [leaf]: unlock u64, n u32, one 168-byte
/// row, the 64-byte leaf, the 32-byte tx bind (openLeafRetire's layout).
Uint8List _retireProof(Uint8List leaf) {
  final out = BytesBuilder();
  out.add(Uint8List(8)..[0] = 16);
  out.add(Uint8List(4)..[0] = 1);
  out.add(Uint8List.fromList(List<int>.generate(168, (i) => (i * 13 + 5) & 0xff)));
  out.add(leaf);
  out.add(Uint8List.fromList(List<int>.generate(32, (i) => (i * 3 + 1) & 0xff)));
  return out.toBytes();
}

void main() {
  const p = kVaultPeriodBlocks;
  final a = _leaf(1);
  final b = _leaf(2);
  final c = _leaf(3);
  final d = _leaf(4);

  List<Map<String, dynamic>> bodies() => [
        {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(a)}]},
        {'height': 50, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(b)}]},
        {'height': 60, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(c)}]},
        {'height': 70, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(d)}]},
        // A withdraw below the period-1 start retires a.
        {'height': 100, 'txs': [{'kind': 'withdraw', 'retireProof': _hex(_retireProof(a))}]},
        // A withdraw in the period-1 start block itself: the root is frozen
        // before that block's retire flush, so c is still in period 1's set.
        {'height': p, 'txs': [{'kind': 'withdraw', 'retireProofs': [_hex(_retireProof(c))]}]},
      ];

  test('Y10: a leaf a mined withdraw retired below the period start is not in that period\'s frozen set', () {
    final ledger = ShearLedger()..bindIdentity(createIdentity());
    ledger.rememberNodeChain(bodies: bodies());
    String set(int period) => [for (final l in ledger.vaultLeavesBefore(period * p + 1)) _hex(l)].join(',');
    expect(set(1), [b, c, d].map(_hex).join(','), reason: 'a retired at 100 is gone; c retired in block 240 itself is still there');
    expect(set(2), [b, d].map(_hex).join(','), reason: 'by period 2 both are retired');
  });

  test('Y10: the retired leaves ride with the proven cursor through a follow', () {
    final ledger = ShearLedger()..bindIdentity(createIdentity());
    ledger.installCreditFollow(<String, dynamic>{
      'bodyScanTo': 3 * p,
      'provenLeaves': <String, Object>{
        '38': [_hex(a)],
        '50': [_hex(b)],
        '60': [_hex(c)],
        '70': [_hex(d)],
        'retire': <String, Object>{
          '100': [_hex(a)],
          '$p': [_hex(c)],
        },
      },
    });
    String set(int period) => [for (final l in ledger.vaultLeavesBefore(period * p + 1)) _hex(l)].join(',');
    expect(set(1), [b, c, d].map(_hex).join(','));
    expect(set(2), [b, d].map(_hex).join(','));
    final out = ledger.exportProvenLeaves();
    expect(out, isNotNull);
    expect(out!['retire'], isA<Map>(), reason: 'the retired leaves are saved with the cursor');
    expect((out['retire'] as Map)['100'], [_hex(a)]);
  });
}
